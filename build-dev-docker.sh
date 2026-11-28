#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

MICROSERVICES=(
  authorization-server
  billing
  billing-scheduler
  gateway-admin
  gateway-ecommerce
  ordering
  product-catalog
  service-registry
)

failed=()
succeeded=()

build_image() {
  local label="$1"
  local dir="$2"
  local image="$3"

  echo "===> Building: $label -> $image"
  if (cd "$dir" && ./gradlew bootJar && docker build -t "$image" .); then
    succeeded+=("$label")
    echo "✓ $label"
  else
    failed+=("$label")
    echo "✗ FAILED: $label"
  fi
  echo ""
}

echo "========================================="
echo "Building Docker images for apps"
echo "========================================="
if (cd "$REPO_ROOT/apps/admin" && docker build -t algashop/algashop-admin:dev .); then
  succeeded+=("apps/admin")
  echo "✓ apps/admin"
else
  failed+=("apps/admin")
  echo "✗ FAILED: apps/admin"
fi
echo ""

build_image "apps/ecommerce" "$REPO_ROOT/apps/ecommerce" "algashop/algashop-ecommerce:dev"

echo "========================================="
echo "Building Docker images for microservices"
echo "========================================="
for module in "${MICROSERVICES[@]}"; do
  build_image "$module" "$REPO_ROOT/microservices/$module" "algashop/${module}:dev"
done

echo "========================================="
echo "Build Summary"
echo "========================================="
echo "Succeeded (${#succeeded[@]}): ${succeeded[*]:-none}"
echo "Failed    (${#failed[@]}):    ${failed[*]:-none}"

[[ ${#failed[@]} -eq 0 ]]
