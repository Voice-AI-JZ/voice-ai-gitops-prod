#!/usr/bin/env bash
# Validate this GitOps repository (CI on every pull request and push; runnable locally):
#   1. releasectl check: every environment points at a recorded, untouched release (chart snapshot + digests)
#   2. every environment with a release renders with its values (helm lint + helm template)
#   3. the Argo CD bootstrap manifests keep their limits (root Application, projects, one Application per environment)
#   4. kubeconform (strict, CRD schemas) on the rendered manifests and on the Argo CD bootstrap manifests
#   5. Checkov on the rendered manifests
# Requires python3 and helm; kubeconform and checkov are used when installed (CI installs both).
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
KUBERNETES_VERSION="${KUBERNETES_VERSION:-1.33.0}"
CRD_SCHEMAS='https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'

python3 scripts/releasectl.py check

rendered=0
for dir in environments/*/; do
  env="$(basename "$dir")"
  if [[ ! -f "$dir/release.values.yaml" ]]; then
    echo "== $env: no release deployed yet (skipped)"
    continue
  fi
  echo "== $env: helm lint + template"
  helm lint "$dir/chart" -f "$dir/values.yaml" -f "$dir/release.values.yaml" --quiet
  helm template voiceai "$dir/chart" --namespace "$env" -f "$dir/values.yaml" -f "$dir/release.values.yaml" > "$out/$env.yaml"
  grep -q "^  name: voiceai-api$" "$out/$env.yaml" || { echo "$env: rendered output has no API Deployment" >&2; exit 1; }
  rendered=$((rendered + 1))
done

# The root Application applies bootstrap/applications from main without an administrator. Only Applications of the
# restricted project may be in there, and the root and its project (applied by an administrator) must stay narrow.
echo "== Argo CD bootstrap manifests"
fail() { echo "$1" >&2; exit 1; }
has() { grep -qxF -- "$2" "$1" || fail "$1: expected the line '$2'"; }
has_not() { ! grep -qE -- "$2" "$1" || fail "$1: $3"; }
name_of() { sed -n 's/^  name: //p' "$1"; }

project="$(name_of bootstrap/project-voiceai-*.yaml)"
root_app=bootstrap/root-application.yaml
root_project=bootstrap/root-project.yaml
repo_url="$(sed -n 's/^    repoURL: //p' "$root_app")"
if [[ -n "${GITHUB_REPOSITORY:-}" && "$repo_url" != "https://github.com/${GITHUB_REPOSITORY}.git" ]]; then
  fail "$root_app: repoURL is $repo_url, this repository is $GITHUB_REPOSITORY (change it in every bootstrap manifest)"
fi
for file in bootstrap/project-voiceai-*.yaml "$root_project"; do
  [[ "$(sed -n '/^  sourceRepos:/,/^  [a-z]/s/^    - //p' "$file")" == "$repo_url" ]] || fail "$file: sourceRepos must be only $repo_url"
  has "$file" "  clusterResourceWhitelist: []"
done

has "$root_project" "  name: ${project}-root"
[[ "$(grep -oE '\{(group|server): .*\}' "$root_project")" == "{server: https://kubernetes.default.svc, namespace: argocd}
{group: argoproj.io, kind: Application}" ]] || fail "$root_project: may allow only Application objects in the argocd namespace"
has "$root_app" "  name: ${project}-root"
has "$root_app" "  project: ${project}-root"
has "$root_app" "    targetRevision: main"
has "$root_app" "    path: bootstrap/applications"
has "$root_app" "      prune: false"
has_not "$root_app" '^  finalizers:' "no finalizer: deleting the root must not delete the Applications"

unexpected="$(find bootstrap/applications -mindepth 1 ! -name 'voiceai-*.yaml')"
[[ -z "$unexpected" ]] || fail "only voiceai-<env>.yaml files belong in bootstrap/applications: $unexpected"
for app in bootstrap/applications/*.yaml; do
  name="$(basename "$app" .yaml)"
  env="${name#voiceai-}"
  [[ -d "environments/$env" ]] || fail "$app: there is no environments/$env"
  [[ "$(grep -cE '^kind:' "$app")" == 1 ]] || fail "$app: exactly one object per file"
  has "$app" "kind: Application"
  has "$app" "  name: $name"
  has "$app" "  namespace: argocd"
  has "$app" "  project: $project"
  has "$app" "    repoURL: $repo_url"
  has "$app" "    targetRevision: main"
  has "$app" "    path: environments/$env/chart"
  has "$app" "    namespace: $env"
  has_not "$app" '^  finalizers:' "no finalizer: deleting an Application must not delete the environment"
done
for dir in environments/*/; do
  [[ -f "bootstrap/applications/voiceai-$(basename "$dir").yaml" ]] || fail "$dir has no Application in bootstrap/applications"
done

manifests=(bootstrap/*.yaml bootstrap/applications/*.yaml)
if ((rendered > 0)); then manifests+=("$out"/*.yaml); fi
if command -v kubeconform >/dev/null 2>&1; then
  echo "== kubeconform"
  kubeconform -strict -summary -kubernetes-version "$KUBERNETES_VERSION" \
    -schema-location default -schema-location "$CRD_SCHEMAS" "${manifests[@]}"
else
  echo "WARNING: kubeconform not installed; schema validation skipped" >&2
fi
if ((rendered > 0)) && command -v checkov >/dev/null 2>&1; then
  echo "== checkov"
  for file in "$out"/*.yaml; do checkov -f "$file" --framework kubernetes --compact --quiet; done
fi

echo "GitOps repository valid ($rendered environment(s) rendered)"
