#!/usr/bin/env bash
# Runs BEFORE `terraform init`/`plan` on PR code.
# `terraform plan` executes code: a `data "external"` block runs any program, and
# `init` downloads whatever providers/modules the code asks for. So PR code (from
# a person or an AI agent) is checked before it ever runs with AWS credentials.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fail=0

# 1. Nothing that runs local programs at plan time.
if grep -rnE 'data\s+"external"|provisioner\s+"local-exec"|provider\s+"(external|local|http)"' \
     --include='*.tf' "$root/modules" "$root/stacks"; then
  echo "::error::external/local-exec/local/http providers are not allowed" >&2
  fail=1
fi

# 2. Providers only from an allowlist.
allowed='^(hashicorp/aws)$'
while read -r src; do
  if [[ ! "$src" =~ $allowed ]]; then
    echo "::error::provider source not allowed: $src" >&2
    fail=1
  fi
done < <(grep -rhoE 'source\s*=\s*"[a-z0-9-]+/[a-z0-9-]+"' --include='*.tf' "$root/modules" "$root/stacks" \
         | sed -E 's/.*"(.*)"/\1/' | sort -u)

# 3. Modules only from this repo (relative paths). No registry / git modules.
if grep -rnE '^\s*source\s*=\s*"[^.]' --include='*.tf' "$root/modules" "$root/stacks" \
     | grep -vE 'source\s*=\s*"[a-z0-9-]+/[a-z0-9-]+"'; then
  echo "::error::modules must be local (source = \"../...\")" >&2
  fail=1
fi

exit "$fail"
