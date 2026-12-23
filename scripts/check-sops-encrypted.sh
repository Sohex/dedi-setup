#!/usr/bin/env bash
# Fails if any passed file under secrets/ is not SOPS-encrypted.
set -euo pipefail

status=0
for f in "$@"; do
  if [[ ! -f "$f" ]]; then
    continue
  fi
  if ! grep -q 'ENC\[AES256_GCM' "$f" || ! grep -Eq '^sops:' "$f"; then
    echo "ERROR: $f is not SOPS-encrypted (missing ENC[AES256_GCM payload or sops: metadata)" >&2
    status=1
  fi
done
exit "$status"
