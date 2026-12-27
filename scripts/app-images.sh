#!/usr/bin/env bash
# Print the container images of one app, rendered as ArgoCD renders it.
# Usage: app-images.sh kubernetes/apps/<category>/<app>
set -euo pipefail
manifests=$(kubectl kustomize --enable-helm "$1")
# "- image:" too: image is often the first key of a container.
grep -oE '^[[:space:]]*(-[[:space:]]+)?image:[[:space:]]*["'\'']?[^"'\''[:space:]]+' <<<"$manifests" \
  | sed -E 's/.*image:[[:space:]]*["'\'']?//' | sort -u || true
