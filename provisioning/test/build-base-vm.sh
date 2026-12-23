#!/usr/bin/env bash
# Build the two-disk converge-test base image by running the REAL OVH rescue
# installer (provisioning/ovh/install.sh) inside a throwaway "rescue" VM — an
# Ubuntu cloud image standing in for OVH rescue mode. The target disks attach
# via virtio-scsi so the guest sees /dev/sda + /dev/sdb, exactly like the
# install.sh defaults and assert-layout.sh expectations.
#
# Produces (in <main checkout>/test-vm/, gitignored):
#   vps-base-1.qcow2 / vps-base-2.qcow2   installed Option-B disk pair (sda/sdb)
#   vps-base-1.vars.fd                    fresh OVMF NVRAM (boots the \EFI\BOOT fallback)
#   test_id_ed25519(.pub)                 throwaway admin key baked into the image
#
# Env:
#   CLOUD_IMG    Ubuntu cloud image path (downloaded into test-vm/ if absent)
#   DISK_SIZE    each target disk (default 30G, sparse)
#   MIRROR_SIZE  md0 mirror partition size (default 22G; remainder is the /data span)
#   SSH_PORT     host port forwarded to the VM's sshd (default 2223 — 2222 is converge-test's)
#   VM_MEM       rescue VM RAM MB (default 3072)
#   KEEP_RESCUE_ON_FAIL  keep the rescue VM running for inspection (default off)
set -euo pipefail

self="$(readlink -f "${BASH_SOURCE[0]}")"
if ! id -nG 2>/dev/null | tr ' ' '\n' | grep -qx kvm; then
  exec sg kvm -c "bash $(printf '%q' "$self") $(printf '%q ' "$@")"
fi

here="$(cd "$(dirname "$self")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
export VM_MEM="${VM_MEM:-3072}"
source "$here/vm-common.sh"

# Multi-GB images live in <main checkout>/test-vm (gitignored); resolve via the
# shared git common dir so this also works from a linked worktree.
vm_common="$(cd "$here" && git rev-parse --git-common-dir 2>/dev/null || true)"
if [ -n "$vm_common" ]; then
  vm_dir="$(cd "$here" && cd "$vm_common/.." && pwd)/test-vm"
else
  vm_dir="$repo/test-vm"
fi
mkdir -p "$vm_dir"

DISK_SIZE="${DISK_SIZE:-30G}"
MIRROR_SIZE="${MIRROR_SIZE:-22G}"
SSH_PORT="${SSH_PORT:-2223}"
CLOUD_IMG="${CLOUD_IMG:-$vm_dir/resolute-server-cloudimg-amd64.img}"
CLOUD_IMG_URL="https://cloud-images.ubuntu.com/resolute/current/resolute-server-cloudimg-amd64.img"
SSH_KEY="$vm_dir/test_id_ed25519"
BASE1="$vm_dir/vps-base-1.qcow2"
BASE2="$vm_dir/vps-base-2.qcow2"

[ -f "$SSH_KEY" ] || ssh-keygen -t ed25519 -N '' -C test-vm -f "$SSH_KEY" >/dev/null
[ -f "$CLOUD_IMG" ] || curl -fSL --retry 3 -o "$CLOUD_IMG" "$CLOUD_IMG_URL"

work="$vm_dir/build"
mkdir -p "$work"
rescue_overlay="$work/rescue.qcow2"
rescue_vars="$work/rescue.vars.fd"
seed_iso="$work/seed.iso"
VM_PID=""
cleanup() {
  rc=$?
  if [ "$rc" -ne 0 ] && [ "${KEEP_RESCUE_ON_FAIL:-}" = "1" ]; then
    echo "KEEP_RESCUE_ON_FAIL=1: rescue VM left running (pid ${VM_PID:-unknown}); ssh -p $SSH_PORT rescue@localhost" >&2
    exit "$rc"
  fi
  [ -n "$VM_PID" ] && kill "$VM_PID" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT
ssh_opts=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null)

# NoCloud seed: a passwordless-sudo rescue user keyed to the throwaway key.
cat > "$work/user-data" <<EOF
#cloud-config
users:
  - name: rescue
    sudo: ALL=(ALL) NOPASSWD:ALL
    shell: /bin/bash
    ssh_authorized_keys:
      - $(cat "$SSH_KEY.pub")
ssh_pwauth: false
EOF
printf 'instance-id: rescue-vm\nlocal-hostname: rescue\n' > "$work/meta-data"
xorriso -as mkisofs -V cidata -J -r -o "$seed_iso" "$work/user-data" "$work/meta-data" >/dev/null 2>&1

# Fresh blank target disks + a CoW throwaway of the cloud image as the rescue root (vda).
rm -f "$BASE1" "$BASE2" "${BASE1%.qcow2}.vars.fd"
qemu-img create -f qcow2 "$BASE1" "$DISK_SIZE" >/dev/null
qemu-img create -f qcow2 "$BASE2" "$DISK_SIZE" >/dev/null
qemu-img create -f qcow2 -F qcow2 -b "$CLOUD_IMG" "$rescue_overlay" 10G >/dev/null
cp "$OVMF_VARS_SRC" "$rescue_vars"

echo "=== booting rescue VM ==="
qemu-system-x86_64 "${ACCEL[@]}" -m "$VM_MEM" -smp 2 \
  -drive if=pflash,format=raw,readonly=on,file="$OVMF_CODE" \
  -drive if=pflash,format=raw,file="$rescue_vars" \
  -drive file="$rescue_overlay",if=virtio,format=qcow2,cache=unsafe \
  -drive file="$seed_iso",media=cdrom \
  -device virtio-scsi-pci,id=scsi0 \
  -drive file="$BASE1",if=none,id=hd0,format=qcow2,cache=unsafe \
  -device scsi-hd,drive=hd0,bus=scsi0.0 \
  -drive file="$BASE2",if=none,id=hd1,format=qcow2,cache=unsafe \
  -device scsi-hd,drive=hd1,bus=scsi0.0 \
  -netdev user,id=n0,hostfwd=tcp:127.0.0.1:"$SSH_PORT"-:22 -device virtio-net,netdev=n0 \
  -nographic >"$work/rescue.log" 2>&1 &
VM_PID=$!

ok=0
for _ in $(seq 1 60); do
  ssh -p "$SSH_PORT" -i "$SSH_KEY" "${ssh_opts[@]}" -o ConnectTimeout=3 \
    rescue@localhost true 2>/dev/null && { ok=1; break; }
  sleep 5
done
[ "$ok" = 1 ] || { echo "rescue VM SSH never came up" >&2; tail -30 "$work/rescue.log" >&2; exit 1; }

echo "=== running install.sh in rescue (debootstrap takes a while) ==="
# OVH rescue ships these; the cloud image does not. install.sh apt-installs
# debootstrap + ubuntu-keyring itself.
ssh -p "$SSH_PORT" -i "$SSH_KEY" "${ssh_opts[@]}" rescue@localhost \
  'sudo apt-get update -q && sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q gdisk mdadm btrfs-progs dosfstools parted'
scp -P "$SSH_PORT" -i "$SSH_KEY" "${ssh_opts[@]}" "$repo/provisioning/ovh/install.sh" rescue@localhost:/tmp/install.sh
ssh -p "$SSH_PORT" -i "$SSH_KEY" "${ssh_opts[@]}" rescue@localhost \
  "sudo env ADMIN_PUBKEY='$(cat "$SSH_KEY.pub")' DISK1=/dev/sda DISK2=/dev/sdb \
     MIRROR_SIZE='$MIRROR_SIZE' FW=uefi HOSTNAME_=dedi bash /tmp/install.sh"

ssh -p "$SSH_PORT" -i "$SSH_KEY" "${ssh_opts[@]}" rescue@localhost 'sudo poweroff' || true
wait "$VM_PID" 2>/dev/null || true
VM_PID=""

# Fresh NVRAM for the installed pair: no boot entries on purpose — the firmware
# falls back to \EFI\BOOT\BOOTX64.EFI, the same path a swapped/replacement disk
# relies on (install.sh's --removable grub install).
cp "$OVMF_VARS_SRC" "${BASE1%.qcow2}.vars.fd"

echo "=== verify: boot the installed pair + assert layout ==="
"$here/boot-installed-vm.sh" "$BASE1" "$BASE2" >"$work/verify.log" 2>&1 &
VM_PID=$!
ok=0
for _ in $(seq 1 60); do
  ssh -p 2222 -i "$SSH_KEY" "${ssh_opts[@]}" -o ConnectTimeout=3 \
    cfutro@localhost true 2>/dev/null && { ok=1; break; }
  sleep 5
done
[ "$ok" = 1 ] || { echo "installed VM SSH never came up" >&2; tail -30 "$work/verify.log" >&2; exit 1; }
HOST=localhost PORT=2222 SSH_KEY="$SSH_KEY" "$here/assert-layout.sh"
ssh -p 2222 -i "$SSH_KEY" "${ssh_opts[@]}" cfutro@localhost 'sudo poweroff' || true
wait "$VM_PID" 2>/dev/null || true
VM_PID=""

# Re-sparsify: the mdadm initial resync writes the full mirror partition to disk 2,
# inflating its qcow2 to the partition size even though it is mostly zeros.
echo "=== sparsifying base images ==="
for d in "$BASE1" "$BASE2"; do
  qemu-img convert -O qcow2 "$d" "$d.sparse" && mv "$d.sparse" "$d"
done

echo "BASE IMAGE BUILT: $BASE1 + $BASE2"
