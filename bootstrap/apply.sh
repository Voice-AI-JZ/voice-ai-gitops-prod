#!/usr/bin/env bash
# Apply the Argo CD AppProjects, the locked default project and the root Application of this repository. The root
# Application then creates the Applications in bootstrap/applications from main and keeps them in sync. Run by an
# administrator on the admin host (kubectl context of the PRODUCTION cluster), once per cluster and whenever a
# bootstrap/*.yaml file changes:
#   bootstrap/apply.sh
# Shows a server-side diff first and asks for confirmation.
set -euo pipefail

(($# == 0)) || { echo "usage: apply.sh (no arguments; the repository URL is in the manifests)" >&2; exit 2; }
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Projects first: the root Application is refused while its project does not exist.
manifests=()
for file in "$here"/*project*.yaml "$here"/root-application.yaml; do manifests+=(-f "$file"); done

# --force-conflicts: argocd-server creates the "default" project at its first start and owns the fields locked here.
echo "Context: $(kubectl config current-context)"
kubectl diff --server-side --force-conflicts "${manifests[@]}" || true
read -r -p "Apply these Argo CD projects and the root application? [y/N] " answer
[[ "$answer" == y || "$answer" == Y ]] || { echo "aborted"; exit 1; }
kubectl apply --server-side --force-conflicts "${manifests[@]}"
