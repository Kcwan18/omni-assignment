#!/usr/bin/env bash
# Offline check of every stack: formatting + `terraform validate`.
# No AWS credentials and no state needed (-backend=false).
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

terraform fmt -check -recursive -diff "$root"

for dir in "$root"/stacks/*/; do
  stack="$(basename "$dir")"
  [[ "$stack" == "_shared" ]] && continue
  echo "== $stack"
  (
    cd "$dir"
    terraform init -backend=false -input=false >/dev/null
    terraform validate
  )
done
