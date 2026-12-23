#!/usr/bin/env bash
# Rung 1 static validation for ONE stack - seconds, no VM, no secrets, no network.
#   scoped lint (ansible-lint + yamllint) -> render templates -> podman quadlet -dryrun
# Usage: scripts/validate-stack.sh <stack>   (or STACK=<stack> scripts/validate-stack.sh)
# Validates KEY/SYNTAX correctness only - NOT image existence or runtime viability.
set -euo pipefail
export ANSIBLE_LOCAL_TEMP="${ANSIBLE_LOCAL_TEMP:-/tmp/.ansible}"
export ANSIBLE_REMOTE_TMP="${ANSIBLE_REMOTE_TMP:-/tmp/.ansible/tmp}"
mkdir -p "$ANSIBLE_LOCAL_TEMP"
mkdir -p "$ANSIBLE_REMOTE_TMP"

stack="${1:-${STACK:-}}"
[ -n "$stack" ] || { echo "usage: $0 <stack>  (e.g. $0 dns)" >&2; exit 2; }

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/.." && pwd)"
cd "$repo"
[ -d "stacks/$stack" ] || { echo "no such stack: stacks/$stack" >&2; exit 2; }

echo "=== lint stacks/$stack ==="
if command -v yamllint >/dev/null 2>&1 && command -v ansible-lint >/dev/null 2>&1; then
  yamllint -c .yamllint "stacks/$stack"
  ansible-lint "stacks/$stack"
else
  # Standalone linters aren't installed on the box — this repo lints via pre-commit's
  # pinned hook environments (only `pre-commit` is on PATH). Run just those two hooks,
  # scoped to the stack's files (tracked or not; --files ignores git staging state).
  mapfile -t _files < <(find "stacks/$stack" -type f)
  pre-commit run yamllint --files "${_files[@]}"
  pre-commit run ansible-lint --files "${_files[@]}"
fi

echo "=== render stacks/$stack ==="
dest="$(mktemp -d /tmp/validate-stack.XXXXXX)"
trap 'rm -rf "$dest"' EXIT
stub="ansible/test/validate-vars/$stack.yml"
stub_arg=()
[ -f "$stub" ] && stub_arg=(-e "@$stub")
ansible-playbook ansible/test/render-stack.yml \
  -e "_render_stack=$stack" -e "_render_dest=$dest" "${stub_arg[@]}"

echo "=== quadlet dry-run ==="
quadlet_bin="/usr/libexec/podman/quadlet"
[ -x "$quadlet_bin" ] || quadlet_bin="/usr/lib/systemd/system-generators/podman-system-generator"
[ -x "$quadlet_bin" ] || { echo "podman quadlet generator not found" >&2; exit 1; }
out="$(QUADLET_UNIT_DIRS="$dest/quadlet" "$quadlet_bin" -dryrun 2>&1)" || {
  echo "$out" >&2
  echo "QUADLET VALIDATION FAILED" >&2
  exit 1
}
echo "$out"
if echo "$out" | grep -qiE 'encountered some errors|converting .* failed'; then
  echo "QUADLET VALIDATION FAILED (error text in output)" >&2
  exit 1
fi

# Adapt any rendered Caddyfile so a syntax/matcher error can't pass static validation (the
# #102 bug was a matcher directive on the same line as '{', which `caddy adapt` rejects).
# Vanilla caddy lacks the deSEC DNS module, so neutralize the `tls { dns desec {...} }` block
# to `tls internal` first (we validate routing/matcher syntax, not the TLS issuer). Runs only
# if a `caddy` binary is on PATH; otherwise skip — CI always runs this (see ci.yml).
caddyfile="$dest/config/caddy/Caddyfile"
if [ -f "$caddyfile" ]; then
  echo "=== caddy adapt ($stack Caddyfile) ==="
  if command -v caddy >/dev/null 2>&1; then
    adapt_cf="$dest/caddy-adapt.Caddyfile"
    cp "$caddyfile" "$adapt_cf"
    perl -0777 -pi -e 's/\{env\.[A-Z_]+\}/REDACTED/g; s/tls\s*\{\s*dns desec\s*\{[^}]*\}\s*propagation_delay\s+\S+\s*\}/tls internal/g' "$adapt_cf"
    if caddy adapt --config "$adapt_cf" --adapter caddyfile >/dev/null; then
      echo "caddy adapt OK"
    else
      echo "CADDY ADAPT FAILED for $stack — Caddyfile has a syntax error" >&2
      exit 1
    fi
  else
    echo "SKIP caddy adapt: no 'caddy' on PATH (CI validates this — .github/workflows/ci.yml)" >&2
  fi
fi

echo "VALIDATE-STACK OK: $stack"
