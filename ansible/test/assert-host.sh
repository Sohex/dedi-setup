#!/usr/bin/env bash
# Assert converged host state over SSH by sourcing assert.d/ fragments.
# Usage: assert-host.sh [ssh_port] [stack ...] (default 2222; runs base + all stacks)
# Env:
#   SSH_KEY       optional identity file (else ssh-agent)
#   ASSERT_ONLY   space/comma list of stacks to check (default: all). e.g. ASSERT_ONLY=observ
#   ASSERT_BASE   1 (default) to include base-role checks; 0 to skip them (scoped runs)
set -euo pipefail
PORT=2222
case "${1:-}" in
  ''|*[!0-9]*) ;;
  *)
    PORT="$1"
    shift
    ;;
esac
SSH_KEY="${SSH_KEY:-}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
dir="$here/assert.d"

ALL_STACKS="dns edge proxy downloads media vault observ cicd forge renovate exercise matrix"
positional_only="$*"
only="${ASSERT_ONLY:-${positional_only}}"
only="${only//,/ }"
stacks="${only:-$ALL_STACKS}"

fail=0
. "$dir/_lib.sh"

source_fragment() {
  local frag="$1"
  [ -f "$dir/$frag.sh" ] || { echo "missing assert fragment: $frag" >&2; exit 2; }
  . "$dir/$frag.sh"
}

if [ "${ASSERT_BASE:-1}" != "0" ]; then
  source_fragment 00-base
fi

for stack in $stacks; do
  case "$stack" in
    dns|edge|proxy|downloads|media|vault|observ|cicd|forge|renovate|exercise|matrix)
      source_fragment "$stack"
      ;;
    *)
      echo "unknown ASSERT_ONLY stack: $stack" >&2
      exit 2
      ;;
  esac
done

if [ "$fail" -eq 0 ]; then echo "ALL HOST CHECKS PASSED"; else echo "HOST CHECKS FAILED" >&2; exit 1; fi
