#!/usr/bin/env bash
# Boot the installed disk pair (no ISO) and forward SSH to localhost:${SSH_PORT:-2222}.
# Usage: boot-installed-vm.sh <disk1.qcow2> [disk2.qcow2 ...]
# Disks attach via virtio-scsi so the guest sees /dev/sda, /dev/sdb — matching the
# OVH Option-B layout, install.sh defaults, and assert-layout.sh device checks.
# Reuses <disk1>.vars.fd if present (else a fresh OVMF_VARS copy: the firmware then
# boots the \EFI\BOOT\BOOTX64.EFI removable fallback that install.sh writes).
set -euo pipefail
source "$(dirname "$0")/vm-common.sh"
[ $# -ge 1 ] || { echo "usage: $0 <disk1.qcow2> [disk2.qcow2 ...]" >&2; exit 2; }
SSH_PORT="${SSH_PORT:-2222}"
VARS="${1%.qcow2}.vars.fd"
[ -f "$VARS" ] || VARS=$(ovmf_vars_writable "$VARS")
# cache=unsafe: guest flushes are ignored (host page cache absorbs them). Fine here —
# these disks are disposable test artifacts; a host crash just means a fresh run. Without
# it, fsync-heavy guest work (dpkg, container-layer extraction) crawls on the HDDs.
disk_args=(-device "virtio-scsi-pci,id=scsi0")
i=0
for d in "$@"; do
  disk_args+=(-drive "file=$d,if=none,id=hd$i,format=qcow2,cache=unsafe" -device "scsi-hd,drive=hd$i,bus=scsi0.0")
  i=$((i + 1))
done
exec qemu-system-x86_64 "${ACCEL[@]}" -m "$VM_MEM" -smp 2 \
  -drive if=pflash,format=raw,readonly=on,file="$OVMF_CODE" \
  -drive if=pflash,format=raw,file="$VARS" \
  "${disk_args[@]}" \
  -netdev user,id=n0,hostfwd=tcp:127.0.0.1:"$SSH_PORT"-:22 -device virtio-net,netdev=n0 \
  -nographic -serial mon:stdio
