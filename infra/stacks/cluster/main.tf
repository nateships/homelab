locals {
  # renovate: datasource=github-releases depName=kubernetes/kubernetes extractVersion=^v(?<version>.+)$
  kubernetes_version = "1.37.4"
  # renovate: datasource=github-releases depName=siderolabs/talos extractVersion=^v(?<version>.+)$
  talos_version = "1.15.0"
}

data "onepassword_vault" "homelab" {
  name = "homelab"
}

data "onepassword_item" "omni" {
  vault = data.onepassword_vault.homelab.uuid
  title = "omni-service-account"
}

provider "onepassword" {}

provider "omni" {
  # Must match op://homelab/omni/domain. The provider needs the value
  # at plan time, so it arrives as a TF_VAR.
  endpoint            = "https://${var.omni_domain}"
  service_account_key = data.onepassword_item.omni.password
}

resource "omni_cluster" "homelab" {
  name               = "homelab"
  kubernetes_version = local.kubernetes_version
  talos_version      = local.talos_version

  # Format and defaults of the generated machine configs. A Talos upgrade
  # does not change it. The config patches below must use the same format.
  # Contract 1.14 and later include the weekly filesystem trim, which
  # returns unused blocks of the thin VM disks to the PVE zpool.
  talos_config_contract = "v1.15"

  # Omni does a dry run of the new configs and applies nothing. Remove
  # this line to apply them.
  locked = true

  # etcd is ~50 MB per snapshot; four a day is plenty for a homelab
  # whose state is otherwise in git.
  backup_interval = "6h"

  # Backups start when the cluster is Ready; the target must exist first.
  depends_on = [omni_etcd_backup_s3_config.r2]

  lifecycle {
    # Guard: autodeploy applies unreviewed. Delete this line first to
    # destroy or replace on purpose.
    prevent_destroy = true
  }
}

resource "omni_machine_set" "control_planes" {
  cluster = omni_cluster.homelab.name
  role    = "controlplane"

  machine_class = {
    name = omni_machine_class.control_plane.name
    size = 3
  }

  lifecycle {
    # Guard: autodeploy applies unreviewed. Delete this line first to
    # destroy or replace on purpose.
    prevent_destroy = true
  }
}

resource "omni_machine_set" "workers" {
  cluster = omni_cluster.homelab.name
  role    = "workers"

  update_strategy = {
    type            = "Rolling"
    max_parallelism = 1
  }

  machine_class = {
    name = omni_machine_class.worker.name
    size = 3
  }

  lifecycle {
    # Guard: autodeploy applies unreviewed. Delete this line first to
    # destroy or replace on purpose.
    prevent_destroy = true
  }
}

# Cilium comes via ArgoCD; disable the default CNI and kube-proxy. Talos
# accepts these documents only on control plane machines.
resource "omni_config_patch" "disable_default_cni" {
  name    = "disable-default-cni"
  cluster = omni_cluster.homelab.name

  selector = {
    machine_set = omni_machine_set.control_planes.id
  }

  data = <<-EOT
    apiVersion: v1alpha1
    kind: KubeFlannelCNIConfig
    $patch: delete
    ---
    apiVersion: v1alpha1
    kind: KubeProxyConfig
    enabled: false
  EOT
}

# Contract 1.14 and later turn on workload isolation, which moves all pods
# into a separate PID and mount namespace at the next reboot. Keep it off
# until it is tested with the GPU and host-PID workloads.
resource "omni_config_patch" "workload_isolation" {
  name    = "workload-isolation"
  cluster = omni_cluster.homelab.name

  data = yamlencode({
    apiVersion        = "v1alpha1"
    kind              = "SecurityProfileConfig"
    workloadIsolation = false
  })
}

resource "omni_config_patch" "worker_labels" {
  name    = "worker-labels"
  cluster = omni_cluster.homelab.name

  selector = {
    machine_set = omni_machine_set.workers.id
  }

  # Workers can only self-set kubelet-allowlisted labels; the earlier
  # node-role label never applied. The topology labels are allowlisted;
  # the CSI plugin requires them (region matches the plugin config,
  # zone is the PVE node name).
  data = yamlencode({
    apiVersion = "v1alpha1"
    kind       = "KubeNodeConfig"
    labels = {
      "topology.kubernetes.io/region" = "homelab"
      "topology.kubernetes.io/zone"   = var.proxmox_node
      # Monitoring dashboards expect a machine size on every node.
      "node.kubernetes.io/instance-type" = "proxmox-vm"
    }
  })
}

resource "omni_config_patch" "control_plane_labels" {
  name    = "control-plane-labels"
  cluster = omni_cluster.homelab.name

  selector = {
    machine_set = omni_machine_set.control_planes.id
  }

  data = yamlencode({
    apiVersion = "v1alpha1"
    kind       = "KubeNodeConfig"
    labels = {
      "node.kubernetes.io/instance-type" = "proxmox-vm"
    }
  })
}

# Cilium bootstrap: the cluster ships no CNI, and ArgoCD pods cannot
# start without one. Omni applies this render one time; ArgoCD
# (kubernetes/apps/network/cilium) then owns upgrades. The render uses the same
# values.yaml as the Application. Keep this version equal to the app's
# chart version (Renovate groups the two pins).
data "helm_template" "cilium_bootstrap" {
  name       = "cilium"
  repository = "https://helm.cilium.io"
  chart      = "cilium"
  # renovate: datasource=helm registryUrl=https://helm.cilium.io depName=cilium
  version      = "1.20.6"
  namespace    = "kube-system"
  kube_version = local.kubernetes_version
  values       = [file("${path.module}/../../../kubernetes/apps/network/cilium/values.yaml")]

  lifecycle {
    # Helm-generated TLS material must never reach the Omni manifest.
    postcondition {
      condition     = !strcontains(self.manifest, "kind: Secret")
      error_message = "Rendered Cilium bootstrap manifest contains a Secret."
    }
  }
}

resource "omni_kubernetes_manifest" "cilium_bootstrap" {
  name    = "cilium-bootstrap"
  cluster = omni_cluster.homelab.name
  mode    = "one-time"

  data = data.helm_template.cilium_bootstrap.manifest
}

resource "omni_machine_extensions" "all" {
  cluster = omni_cluster.homelab.name

  extensions = [
    # Proxmox guest IP reporting and clean shutdown.
    "siderolabs/qemu-guest-agent",
  ]
}

# The machine-set list is the full set for the workers; only they carry
# the iGPU virtual functions (machine class pci_devices).
resource "omni_machine_extensions" "workers" {
  cluster = omni_cluster.homelab.name

  selector = {
    machine_set = omni_machine_set.workers.id
  }

  extensions = [
    "siderolabs/qemu-guest-agent",
    # xe drives the iGPU virtual functions. Mainline i915 cannot drive
    # Raptor Lake VFs. Do not add microcode extensions: the PVE host
    # loads microcode.
    "siderolabs/xe",
  ]
}
