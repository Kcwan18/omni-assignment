#!/usr/bin/env bash
# Copy the shared provider/backend header into every stack (bootstrap has its own).
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
for dir in "$root"/stacks/*/; do
  stack="$(basename "$dir")"
  [[ "$stack" == "_shared" || "$stack" == "bootstrap" ]] && continue
  cp "$root/stacks/_shared/providers.tf" "$dir/providers.tf"
done
echo "synced"
