# Site-specific values

This repo is public and mostly agnostic. Everything a fork must change
falls into three layers. Nothing in git is a secret: secrets live in
1Password and reach the cluster through ESO, Spacelift contexts, and
plan-time `op` reads.

## 1. Values committed in git

Every committed site value carries a `site-specific:` marker comment.
Find them all with:

```sh
grep -rn "site-specific:" --include="*.yaml" --include="*.tf" --include="*.hujson" .
```

| Value | Where | Meaning |
|---|---|---|
| `argocd.tail34eda.ts.net` | `kubernetes/bootstrap/argocd/argocd-cm-oidc.yaml` (`url`) | ArgoCD UI tailnet name (tailscale ingress) |
| `*.tail34eda.ts.net` | `kubernetes/apps/*/*/config.yaml` (`url`) | App UI tailnet hostnames; the ApplicationSet turns them into ArgoCD launch-icon links |
| `profilarr.tail34eda.ts.net` | `kubernetes/apps/media/profilarr/values.yaml` (`ORIGIN`) | External URL that profilarr compares with the browser origin on each save |
| `10.16.10.100:/volume1/media` | `kubernetes/apps/media/*/media-pv.yaml` | NFS export holding the media library (one PV pair per consuming app) |
| `10.16.10.100:/volume1/birdnet` | `kubernetes/apps/utility/birdnet-go/birdnet-pv.yaml` | NFS export holding the bird clip library |
| `birds.nate.cx` | `kubernetes/apps/utility/birdnet-go/values.yaml` (`ingress.public`) | Public hostname; the cloudflare-tunnel controller reads it to make the route and DNS |
| `nateflix.nate.cx` | `kubernetes/apps/media/seerr/values.yaml` (`ingress.public`) | Public hostname for seerr; cloudflare-tunnel controller route and DNS |
| `nateflix.media` | `kubernetes/apps/media/seerr/values.yaml` (`ingress.public`) | Old public hostname for seerr, until the domain ends on 2027-03-04 |
| `nateflix.media`, `nate.cx`, `birds.nate.cx`, `nateflix.nate.cx` | `infra/stacks/cloudflare/edge-protection.tf` | Zone/host names the login rate limits and bot fight mode attach to, and the redirect from the old seerr hostname |
| `argocd-webhook.nate.cx` | `kubernetes/bootstrap/argocd/webhook-ingress.yaml` | Public GitHub webhook host for argocd-server; cloudflare-tunnel route and DNS |
| `argocd-appset-webhook.nate.cx` | `kubernetes/bootstrap/argocd/webhook-ingress.yaml` | Public GitHub webhook host for the applicationset controller |
| `10.16.10.55` | `kubernetes/apps/infra/monitoring/values.yaml` (`extraConfig`) | PVE host LAN address (pve-exporter scrape target) |
| `10.16.101.224/27` | `kubernetes/apps/network/cilium/lb-ipam.yaml` | Service VIP pool on the node VLAN, above the DHCP scope |
| `10.16.101.225` | `kubernetes/apps/media/plex/values.yaml` | Pinned plex VIP from the pool (LB annotation) |
| R2 endpoint | `kubernetes/apps/storage/velero/values.yaml` (`s3Url`) | Account-scoped R2 S3 endpoint for velero backups |
| `network_bridge: vmbr0`, `vlan: 101` | `infra/stacks/cluster/machine-classes.tf` | PVE bridge and VLAN id the cluster VMs attach to |
| `storage_selector: name == "zpool"` | `infra/stacks/cluster/machine-classes.tf` | CEL selector naming the PVE datastore for VM disks |
| `xe.force_probe=a780` | `infra/stacks/cluster/machine-classes.tf` | PCI device id of the host iGPU (xe driver probe) |
| `mapping: vGPU` | `infra/stacks/cluster/machine-classes.tf` | Name of the hand-made Proxmox PCI resource mapping |

These values stay in git because ArgoCD and Omni render only committed
manifests. Everything terraform-applied arrives as TF_VAR_* instead
(Omni domain, k8s VLAN CIDR).

## 2. Values in `.example` files

`omni/omni.env.example` is a template; the real file is generated
(op inject) and never committed.

## 3. Values outside git

- 1Password `homelab` vault items: see docs/BOOTSTRAP.md for the full
  item list. The `spacelift-site` item holds every non-secret site
  value the admin stack fans out as TF_VAR_* (addresses, names, the
  SSH public key); the stack's only env var is OP_SERVICE_ACCOUNT_TOKEN.
- Tailscale admin console: only the root tailscale-terraform OAuth
  client (a client cannot create itself). Every other client is minted
  by infra/stacks/tailscale/oauth-clients.tf; scope and tag changes
  there are plan/apply.
- Cloudflare console: API tokens only (a token cannot create itself);
  DNS records and the R2 bucket live in infra/stacks/cloudflare.
- Proxmox console: the "vGPU" PCI resource mapping (iGPU SR-IOV virtual
  functions) that the worker machine class references.
