#!/usr/bin/env bash
# Boot a fresh CoW copy of the two-disk base VM (built by build-base-vm.sh from the real
# OVH install.sh), assert the Option-B layout, converge with Ansible, assert, check idempotence.
# Self-re-execs under the kvm group (this box's login session predates `usermod -aG kvm`).
#
# Env:
#   BASE_DISK   pristine installed disk-1 qcow2 (default <repo>/test-vm/vps-base-1.qcow2, gitignored)
#   BASE_DISK2  pristine installed disk-2 qcow2 (default sibling vps-base-2.qcow2)
#   SSH_KEY     private key whose pubkey was baked into the VM (default the test-vm throwaway)
#   DEPLOY_KEY  throwaway deploy key for bootstrap (auto-generated if unset)
#   WORKDIR     overlay/log scratch on REAL disk (default <repo>/test-vm/cvt). The pristine
#               bases are additionally COPIED to a tmpfs dir so guest READS come from RAM
#               (no host-HDD iowait); guest WRITES land in the on-disk overlays, because a
#               full converge writes >8G and the 50%-of-RAM tmpfs cannot hold copies+growth
#               (observed: tmpfs fill -> guest I/O errors mid-converge).
#   VM_MEM      guest RAM MB (default 3072)
#   KEEP_VM_ON_FAIL keep the VM/overlay for inspection when the harness fails (default false)
#   SAVE_CHECKPOINT=1  after bootstrap succeeds, save a resumable disk checkpoint
#               (test-vm/checkpoints/bootstrap/, ~few GB of deltas) and continue the run
#   SAVE_CHECKPOINT=converged  after the first converge+assert, save the converged
#               checkpoint (test-vm/checkpoints/converged/) plus the exact throwaway
#               secrets that produced it; used by converge-test-stack.sh
#   RESUME=bootstrap   start from that bootstrap checkpoint, skipping boot-assert + bootstrap
#               (~15 min). Safe because converge is idempotent — a stale checkpoint still
#               converges to the branch's current state. Re-run a full SAVE_CHECKPOINT run
#               when the bootstrap layer itself changes (the checkpoint meta records the rev).
set -euo pipefail

self="$(readlink -f "${BASH_SOURCE[0]}")"
if ! id -nG 2>/dev/null | tr ' ' '\n' | grep -qx kvm; then
  exec sg kvm -c "bash $(printf '%q' "$self") $(printf '%q ' "$@")"
fi

here="$(cd "$(dirname "$self")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
export VM_MEM="${VM_MEM:-3072}"
# The multi-GB VM images live in <main checkout>/test-vm (gitignored). Resolve it via the shared
# git common dir so this also works from a linked worktree; fall back to this checkout if git is
# absent.
vm_common="$(cd "$here" && git rev-parse --git-common-dir 2>/dev/null || true)"
if [ -n "$vm_common" ]; then
  vm_dir="$(cd "$here" && cd "$vm_common/.." && pwd)/test-vm"
else
  vm_dir="$repo/test-vm"
fi
BASE_DISK="${BASE_DISK:-$vm_dir/vps-base-1.qcow2}"
BASE_DISK2="${BASE_DISK2:-${BASE_DISK%-1.qcow2}-2.qcow2}"
SSH_KEY="${SSH_KEY:-$vm_dir/test_id_ed25519}"
WORKDIR="${WORKDIR:-}"
DEPLOY_KEY="${DEPLOY_KEY:-}"
for d in "$BASE_DISK" "$BASE_DISK2"; do
  [ -f "$d" ] || { echo "base disk not found: $d (run provisioning/test/build-base-vm.sh)" >&2; exit 1; }
done

# Hybrid scratch: base copies on tmpfs (reads from RAM), CoW overlays on real disk
# (writes are mostly-sequential qcow2 appends, which HDDs handle fine). Booting the
# overlays keeps the pristine bases untouched.
WORKDIR="${WORKDIR:-$vm_dir/cvt}"
mkdir -p "$WORKDIR"
tmpdir=$(mktemp -d /tmp/converge-test.XXXXXX)
base1_ram="$tmpdir/base-1.qcow2"
base2_ram="$tmpdir/base-2.qcow2"
overlay="$WORKDIR/test-1.qcow2"
overlay2="$WORKDIR/test-2.qcow2"
vars="$WORKDIR/test-1.vars.fd"
mid1="$WORKDIR/ckpt-1.qcow2"
mid2="$WORKDIR/ckpt-2.qcow2"
CHECKPOINT_DIR="$vm_dir/checkpoints/bootstrap"
CONVERGED_DIR="$vm_dir/checkpoints/converged"
RESUME="${RESUME:-}"
SAVE_CHECKPOINT="${SAVE_CHECKPOINT:-}"
VM_PID=""
cleanup() {
  rc=$?
  if [ "$rc" -ne 0 ] && [ "${KEEP_VM_ON_FAIL:-}" = "1" ]; then
    echo "KEEP_VM_ON_FAIL=1: VM left running (pid ${VM_PID:-unknown}); overlays: $overlay $overlay2; tmpfs bases: $tmpdir (do not delete while the VM runs)" >&2
    exit "$rc"
  fi
  [ -n "$VM_PID" ] && kill "$VM_PID" 2>/dev/null || true
  rm -rf "$tmpdir"
  rm -f "$overlay" "$overlay2" "$vars" "$mid1" "$mid2"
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
  # Wait for SSH (up to ~5 min).
  local ok=0
  for _ in $(seq 1 60); do
    ssh -p 2222 -i "$SSH_KEY" "${ssh_opts[@]}" -o ConnectTimeout=3 \
      cfutro@localhost true 2>/dev/null && { ok=1; break; }
    sleep 5
  done
  [ "$ok" = 1 ] || { echo "VM SSH never came up" >&2; tail -30 "$WORKDIR/vm.log" >&2; exit 1; }
}

shutdown_vm() {
  ssh -p 2222 -i "$SSH_KEY" "${ssh_opts[@]}" cfutro@localhost 'sudo poweroff' 2>/dev/null || true
  wait "$VM_PID" 2>/dev/null || true
  VM_PID=""
}

# Run overlays: fresh CoW on the tmpfs bases, or — when resuming — on a copy of the
# bootstrap checkpoint deltas, rebased (-u: pointer-only; contents are identical) from
# the canonical base paths onto this run's tmpfs copies.
rm -f "$overlay" "$overlay2" "$mid1" "$mid2"
if [ "$RESUME" = bootstrap ]; then
  [ -f "$CHECKPOINT_DIR/disk-1.qcow2" ] || { echo "no bootstrap checkpoint — run once with SAVE_CHECKPOINT=1 first" >&2; exit 1; }
  echo "=== resuming from bootstrap checkpoint ($(cat "$CHECKPOINT_DIR/meta" 2>/dev/null || echo 'no meta')) ==="
  cp --sparse=always "$CHECKPOINT_DIR/disk-1.qcow2" "$mid1"
  cp --sparse=always "$CHECKPOINT_DIR/disk-2.qcow2" "$mid2"
  qemu-img rebase -u -F qcow2 -b "$base1_ram" "$mid1"
  qemu-img rebase -u -F qcow2 -b "$base2_ram" "$mid2"
  qemu-img create -f qcow2 -F qcow2 -b "$mid1" "$overlay" >/dev/null
  qemu-img create -f qcow2 -F qcow2 -b "$mid2" "$overlay2" >/dev/null
else
  qemu-img create -f qcow2 -F qcow2 -b "$base1_ram" "$overlay" >/dev/null
  qemu-img create -f qcow2 -F qcow2 -b "$base2_ram" "$overlay2" >/dev/null
fi

echo "=== booting VM ==="
boot_vm

if [ "$RESUME" != bootstrap ]; then
  echo "=== assert layout (pre-bootstrap) ==="
  HOST=localhost PORT=2222 SSH_KEY="$SSH_KEY" "$here/assert-layout.sh"
fi

if [ -z "$DEPLOY_KEY" ]; then
  DEPLOY_KEY="$WORKDIR/deploy_key"
  [ -f "$DEPLOY_KEY" ] || ssh-keygen -t ed25519 -N '' -f "$DEPLOY_KEY" >/dev/null
fi

cd "$repo"
test_age_key="$WORKDIR/test-age.key"
test_age_pub="$WORKDIR/test-age.pub"
if [ ! -f "$test_age_key" ]; then
  age-keygen -o "$test_age_key" >/dev/null
fi
age-keygen -y "$test_age_key" >"$test_age_pub"
# shellcheck source=provisioning/test/test-secrets.sh
source "$here/test-secrets.sh"
gen_test_secrets "$WORKDIR" "$test_age_pub"
edge_secrets="$WORKDIR/edge.sops.yaml"
observ_secrets="$WORKDIR/observ.sops.yaml"
renovate_secrets="$WORKDIR/renovate.sops.yaml"
dockerhub_secrets="$WORKDIR/dockerhub.sops.yaml"
vault_secrets="$WORKDIR/vault.sops.yaml"
backups_secrets="$WORKDIR/backups.sops.yaml"
forge_secrets="$WORKDIR/forge.sops.yaml"
cicd_secrets="$WORKDIR/cicd.sops.yaml"
matrix_secrets="$WORKDIR/matrix.sops.yaml"
koito_secrets="$WORKDIR/koito.sops.yaml"

scp -P 2222 -i "$SSH_KEY" "${ssh_opts[@]}" "$test_age_key" cfutro@localhost:/tmp/test-age.key
ssh -p 2222 -i "$SSH_KEY" "${ssh_opts[@]}" cfutro@localhost 'sudo install -d -m 0700 -o root -g root /etc/ansible/age && sudo install -m 0600 -o root -g root /tmp/test-age.key /etc/ansible/age/box.key && rm -f /tmp/test-age.key'
export SOPS_AGE_KEY_FILE="$test_age_key"

# Use the real inventory (so `hosts: dedi` matches) but override the connection to the
# forwarded local port. Extra-vars outrank inventory vars, so ansible_host/ansible_port win.
common=(-i ansible/inventory/hosts.yml -l dedi
  --private-key "$SSH_KEY"
  -e ansible_host=localhost
  -e ansible_port=2222
  -e target_is_test_vm=true
  -e blocky_listen_ip=127.0.0.1
  -e edge_secrets_file="$edge_secrets"
  -e edge_public_bind_ip=127.0.0.2
  -e edge_private_bind_ip=127.0.0.1
  -e media_public_bind_ip=127.0.0.1
  -e observ_secrets_file="$observ_secrets"
  -e renovate_secrets_file="$renovate_secrets"
  -e dockerhub_secrets_file="$dockerhub_secrets"
  -e backups_secrets_file="$backups_secrets"
  -e vault_secrets_file="$vault_secrets"
  -e forge_secrets_file="$forge_secrets"
  -e cicd_secrets_file="$cicd_secrets"
  -e matrix_secrets_file="$matrix_secrets"
  -e koito_secrets_file="$koito_secrets"
  -e matrix_public_bind_ip=127.0.0.1)
export ANSIBLE_HOST_KEY_CHECKING=False
# ansible-core 2.21 + Python 3.14 argparse regression in the ssh plugin's tty detection
# trips over ControlPersist -o options; keep the ssh arg set minimal for the test harness.
export ANSIBLE_SSH_ARGS=""

if [ "$RESUME" = bootstrap ]; then
  echo "=== bootstrap skipped (resumed from checkpoint) ==="
else
  echo "=== bootstrap ==="
  ansible-playbook ansible/playbooks/bootstrap.yml "${common[@]}" -e "deploy_key_path=$DEPLOY_KEY"
  if [ "$SAVE_CHECKPOINT" = 1 ]; then
    # Save the post-bootstrap deltas (overlays only, not the bases), re-pointed at the
    # canonical on-disk base paths so the checkpoint outlives this run's tmpfs dir.
    echo "=== saving bootstrap checkpoint ==="
    shutdown_vm
    mkdir -p "$CHECKPOINT_DIR"
    cp --sparse=always "$overlay" "$CHECKPOINT_DIR/disk-1.qcow2"
    cp --sparse=always "$overlay2" "$CHECKPOINT_DIR/disk-2.qcow2"
    qemu-img rebase -u -F qcow2 -b "$BASE_DISK" "$CHECKPOINT_DIR/disk-1.qcow2"
    qemu-img rebase -u -F qcow2 -b "$BASE_DISK2" "$CHECKPOINT_DIR/disk-2.qcow2"
    echo "rev=$(git -C "$repo" rev-parse --short HEAD 2>/dev/null || echo unknown) saved=$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$CHECKPOINT_DIR/meta"
    echo "=== rebooting to continue ==="
    boot_vm
  fi
fi
echo "=== converge (1st) ==="
ansible-playbook ansible/playbooks/site.yml "${common[@]}"
echo "=== assert ==="
ssh -i "$SSH_KEY" -p 2222 "${ssh_opts[@]}" cfutro@localhost 'command -v dig >/dev/null || sudo apt-get install -y -q dnsutils' 2>/dev/null
SSH_KEY="$SSH_KEY" "$repo/ansible/test/assert-host.sh" 2222
if [ "$SAVE_CHECKPOINT" = converged ]; then
  echo "=== saving converged checkpoint ==="
  shutdown_vm
  mkdir -p "$CONVERGED_DIR/secrets"
  cp --sparse=always "$overlay"  "$CONVERGED_DIR/disk-1.qcow2"
  cp --sparse=always "$overlay2" "$CONVERGED_DIR/disk-2.qcow2"
  # SAFE rebase (no -u): the copied overlay only holds the 1st-converge deltas and still
  # backs onto the bootstrap layer ($mid1, when this run resumed from a bootstrap
  # checkpoint). A safe rebase reads that chain and copies the differing blocks into
  # disk-N so it becomes a self-contained delta over BASE_DISK. An unsafe (-u) rebase
  # would only rewrite the backing pointer and silently drop the bootstrap layer.
  qemu-img rebase -F qcow2 -b "$BASE_DISK"  "$CONVERGED_DIR/disk-1.qcow2"
  qemu-img rebase -F qcow2 -b "$BASE_DISK2" "$CONVERGED_DIR/disk-2.qcow2"
  # Stash the exact secrets that converged this snapshot so a scoped resume renders
  # identical env files (otherwise scoped idempotence falsely reports changed).
  cp "$test_age_key" "$test_age_pub" "$CONVERGED_DIR/secrets/"
  cp "$WORKDIR"/*.sops.yaml "$CONVERGED_DIR/secrets/"
  echo "rev=$(git -C "$repo" rev-parse --short HEAD 2>/dev/null || echo unknown) saved=$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$CONVERGED_DIR/meta"
  echo "=== rebooting to continue ==="
  boot_vm
fi
echo "=== converge (2nd, idempotence) ==="
ansible-playbook ansible/playbooks/site.yml "${common[@]}" | tee "$WORKDIR/run2.log"
if grep -qE 'changed=[1-9]' "$WORKDIR/run2.log"; then echo "NOT IDEMPOTENT" >&2; exit 1; fi
echo "CONVERGE-TEST OK"
