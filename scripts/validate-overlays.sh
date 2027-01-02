#!/usr/bin/env bash

set -euo pipefail

roots=(apps argocd kargo platform)
mapfile -d '' packages < <(
  find "${roots[@]}" -type f -name kustomization.yaml -print0 | sort -z
)

if (( ${#packages[@]} == 0 )); then
  echo "No Kustomize packages found." >&2
  exit 1
fi

work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT

for kustomization in "${packages[@]}"; do
  package_dir="$(dirname "$kustomization")"
  output_file="$work_dir/$(echo "$package_dir" | tr '/' '_').yaml"

  echo "Rendering $package_dir"
  kubectl kustomize "$package_dir" > "$output_file"

  if [[ ! -s "$output_file" ]]; then
    echo "Rendered output is empty: $package_dir" >&2
    exit 1
  fi

  if grep -Eq '^[[:space:]]*kind:[[:space:]]*Secret[[:space:]]*$' "$output_file"; then
    echo "Plain Kubernetes Secret rendered by $package_dir." >&2
    echo "Store only secret references in Git; create secret values outside the repository." >&2
    exit 1
  fi

  if [[ "$package_dir" == */overlays/* ]] &&
    grep -Eq '^[[:space:]]*image:[[:space:]]*[^[:space:]]*:latest([[:space:]]|$)' "$output_file"; then
    echo "Mutable :latest image found in deployable overlay $package_dir." >&2
    exit 1
  fi
done

echo "Validated ${#packages[@]} Kustomize package(s)."

# Exercise the exact immutable image substitution used by StackCash promotion.
# Use a temporary Kustomization so the checked-out overlays stay unchanged.
stackcash_check() {
  local env="$1" host="$2" overlay="$work_dir/stackcash-$1"
  local image="ghcr.io/taku10/stackcash" digest output
  digest="sha256:$(printf '%064d' 1)"
  mkdir -p "$overlay"
  cp -R apps/stackcash "$overlay/app"
  cat > "$overlay/kustomization.yaml" <<YAML
resources:
  - app/overlays/$env
images:
  - name: $image
    digest: $digest
YAML
  output="$(kubectl kustomize "$overlay")"
  [[ "$(grep -Fc "image: $image@$digest" <<<"$output")" == 2 ]]
  [[ "$(grep -c "^  namespace: $env$" <<<"$output")" == 5 ]]
  grep -Fq "host: $host" <<<"$output"
  grep -Fq "secretName: stackcash-$env-tls" <<<"$output"
  grep -Fq 'argocd.argoproj.io/hook: PreSync' <<<"$output"
  local app="argocd/stackcash/stackcash-$env.yaml"
  grep -Fqx "    targetRevision: stage/stackcash/$env" "$app"
  grep -Fqx "    kargo.akuity.io/authorized-stage: stackcash:$env" "$app"
  grep -Fqx "    namespace: $env" "$app"
}

stackcash_check nonprod stackcash-nonprod.takunda.cloud
stackcash_check prod stackcash.takunda.cloud
# Reject additional production sources or automation, including wildcard policies.
diff -u <(sed -n '/^  promotionPolicies:/,$p' kargo/stackcash/project-config.yaml) - <<'YAML'
  promotionPolicies:
    - stageSelector:
        name: nonprod
      autoPromotionEnabled: true
YAML
diff -u <(sed -n '/^  requestedFreight:/,/^  promotionTemplate:/p' kargo/stackcash/stage-prod.yaml) - <<'YAML'
  requestedFreight:
    - origin:
        kind: Warehouse
        name: stackcash
      sources:
        stages:
          - nonprod
        requiredSoakTime: 5m0s
  promotionTemplate:
YAML
echo "StackCash promotion checks passed."
