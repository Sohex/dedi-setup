#!/usr/bin/env bash
# Rung 2: converge ONE stack against the pre-converged "golden" checkpoint, then check
# scoped idempotence + scoped asserts. Minutes, not the full harness's tens of minutes.
# Prereq: a converged checkpoint exists (build with:
#   RESUME=bootstrap SAVE_CHECKPOINT=converged make converge-test).
# Usage: STACK=observ provisioning/test/converge-test-stack.sh
# Self-re-execs under the kvm group like converge-test.sh.
set -euo pipefail

STACK="${STACK:-}"
[ -n "$STACK" ] || { echo "set STACK=<name> (e.g. STACK=observ)" >&2; exit 2; }

self="$(readlink -f "${BASH_SOURCE[0]}")"
if ! id -nG 2>/dev/null | tr ' ' '\n' | grep -qx kvm; then
  exec sg kvm -c "STACK=$(printf '%q' "$STACK") bash $(printf '%q' "$self")"
fi

here="$(cd "$(dirname "$self")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
export VM_MEM="${VM_MEM:-3072}"
vm_common="$(cd "$here" && git rev-parse --git-common-dir 2>/dev/null || true)"
if [ -n "$vm_common" ]; then
  vm_dir="$(cd "$here" && cd "$vm_common/.." && pwd)/test-vm"
else
  vm_dir="$repo/test-vm"
fi
BASE_DISK="${BASE_DISK:-$vm_dir/vps-base-1.qcow2}"
BASE_DISK2="${BASE_DISK2:-${BASE_DISK%-1.qcow2}-2.qcow2}"
SSH_KEY="${SSH_KEY:-$vm_dir/test_id_ed25519}"
CONVERGED_DIR="$vm_dir/checkpoints/converged"
[ -f "$CONVERGED_DIR/disk-1.qcow2" ] || { echo "no converged checkpoint — run: RESUME=bootstrap SAVE_CHECKPOINT=converged make converge-test" >&2; exit 1; }
for d in "$BASE_DISK" "$BASE_DISK2"; do
  [ -f "$d" ] || { echo "base disk not found: $d" >&2; exit 1; }
done

WORKDIR="${WORKDIR:-$vm_dir/cvt-stack}"
mkdir -p "$WORKDIR"
tmpdir=$(mktemp -d /tmp/converge-test-stack.XXXXXX)
base1_ram="$tmpdir/base-1.qcow2"
base2_ram="$tmpdir/base-2.qcow2"
overlay="$WORKDIR/test-1.qcow2"
overlay2="$WORKDIR/test-2.qcow2"
vars="$WORKDIR/test-1.vars.fd"
mid1="$WORKDIR/ckpt-1.qcow2"
mid2="$WORKDIR/ckpt-2.qcow2"
VM_PID=""
cleanup() {
  rc=$?
  if [ "$rc" -ne 0 ] && [ "${KEEP_VM_ON_FAIL:-}" = "1" ]; then
    echo "KEEP_VM_ON_FAIL=1: VM left (pid ${VM_PID:-?}); overlays: $overlay $overlay2; tmpfs: $tmpdir" >&2
    exit "$rc"
  fi
  [ -n "$VM_PID" ] && kill "$VM_PID" 2>/dev/null || true
  rm -rf "$tmpdir"; rm -f "$overlay" "$overlay2" "$vars" "$mid1" "$mid2"
}
trap cleanup EXIT
ssh_opts=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null)

avail_kb=$(df --output=avail /tmp | tail -1 | tr -dc 0-9)
[ "$avail_kb" -ge 7000000 ] || { echo "need ~7G free on /tmp for the base copies (have $((avail_kb / 1024 / 1024))G)" >&2; exit 1; }

echo "=== copying base disks to tmpfs ($tmpdir) ==="
cp --sparse=always "$BASE_DISK" "$base1_ram"
cp --sparse=always "$BASE_DISK2" "$base2_ram"
cp "${BASE_DISK%.qcow2}.vars.fd" "$vars"

boot_vm() {
  "$here/boot-installed-vm.sh" "$overlay" "$overlay2" >"$WORKDIR/vm.log" 2>&1 &
  VM_PID=$!
  local ok=0
  for _ in $(seq 1 60); do
    ssh -p 2222 -i "$SSH_KEY" "${ssh_opts[@]}" -o ConnectTimeout=3 cfutro@localhost true 2>/dev/null && { ok=1; break; }
    sleep 5
  done
  [ "$ok" = 1 ] || { echo "VM SSH never came up" >&2; tail -30 "$WORKDIR/vm.log" >&2; exit 1; }
}

echo "=== restoring converged checkpoint ($(cat "$CONVERGED_DIR/meta" 2>/dev/null || echo 'no meta')) ==="
rm -f "$overlay" "$overlay2" "$mid1" "$mid2"
cp --sparse=always "$CONVERGED_DIR/disk-1.qcow2" "$mid1"
cp --sparse=always "$CONVERGED_DIR/disk-2.qcow2" "$mid2"
qemu-img rebase -u -F qcow2 -b "$base1_ram" "$mid1"
qemu-img rebase -u -F qcow2 -b "$base2_ram" "$mid2"
qemu-img create -f qcow2 -F qcow2 -b "$mid1" "$overlay" >/dev/null
qemu-img create -f qcow2 -F qcow2 -b "$mid2" "$overlay2" >/dev/null

echo "=== booting VM ==="
boot_vm

# Reuse the stashed secrets (NOT regenerated) so env files render identically.
cd "$repo"
test_age_key="$CONVERGED_DIR/secrets/test-age.key"
[ -f "$test_age_key" ] || { echo "stashed secrets missing from checkpoint" >&2; exit 1; }
export SOPS_AGE_KEY_FILE="$test_age_key"
sec="$CONVERGED_DIR/secrets"

common=(-i ansible/inventory/hosts.yml -l dedi
  --private-key "$SSH_KEY"
  -e ansible_host=localhost
  -e ansible_port=2222
  -e target_is_test_vm=true
  -e blocky_listen_ip=127.0.0.1
  -e edge_secrets_file="$sec/edge.sops.yaml"
  -e edge_public_bind_ip=127.0.0.2
  -e edge_private_bind_ip=127.0.0.1
  -e media_public_bind_ip=127.0.0.1
  -e observ_secrets_file="$sec/observ.sops.yaml"
  -e renovate_secrets_file="$sec/renovate.sops.yaml"
  -e dockerhub_secrets_file="$sec/dockerhub.sops.yaml"
  -e backups_secrets_file="$sec/backups.sops.yaml"
  -e vault_secrets_file="$sec/vault.sops.yaml"
  -e forge_secrets_file="$sec/forge.sops.yaml"
  -e cicd_secrets_file="$sec/cicd.sops.yaml"
  -e matrix_secrets_file="$sec/matrix.sops.yaml"
  -e koito_secrets_file="$sec/koito.sops.yaml"
  -e matrix_public_bind_ip=127.0.0.1)
export ANSIBLE_HOST_KEY_CHECKING=False
export ANSIBLE_SSH_ARGS=""

echo "=== scoped converge (1st): --tags $STACK ==="
ansible-playbook ansible/playbooks/site.yml "${common[@]}" --tags "$STACK"

# Containers with health-starts (e.g. jellyfin) take a minute or two to reach
# "active" after a fresh-boot converge. The full converge-test never races this (it asserts
# a stack long after starting it), but a scoped converge asserts immediately. So retry the
# whole scoped assert until it's green or the timeout elapses — a genuinely-broken stack
# never goes green and still fails after the retries (~4 min). This mirrors the existing
# retry pattern in the assert checks themselves (ntfy `until`, authelia 6x).
echo "=== scoped assert: $STACK (retry up to ~240s for slow health-starts) ==="
ssh -i "$SSH_KEY" -p 2222 "${ssh_opts[@]}" cfutro@localhost 'command -v dig >/dev/null || sudo apt-get install -y -q dnsutils' 2>/dev/null
asserted=0
for i in $(seq 1 16); do
  if ASSERT_ONLY="$STACK" ASSERT_BASE=0 SSH_KEY="$SSH_KEY" "$repo/ansible/test/assert-host.sh" 2222; then asserted=1; break; fi
  echo "--- $STACK asserts not green yet (attempt $i/16); containers may still be health-starting, retry in 15s ---"
  sleep 15
done
[ "$asserted" = 1 ] || { echo "SCOPED ASSERT FAILED ($STACK) after retries" >&2; exit 1; }

echo "=== scoped converge (2nd, idempotence): --tags $STACK ==="
ansible-playbook ansible/playbooks/site.yml "${common[@]}" --tags "$STACK" | tee "$WORKDIR/run2.log"
if grep -qE 'changed=[1-9]' "$WORKDIR/run2.log"; then echo "NOT IDEMPOTENT ($STACK)" >&2; exit 1; fi
echo "CONVERGE-TEST-STACK OK: $STACK"
