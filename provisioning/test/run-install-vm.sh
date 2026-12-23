#!/usr/bin/env bash
# Run the unattended install in QEMU. Usage: run-install-vm.sh <remastered.iso> [disk.qcow2]
# Prereqs: qemu-system-x86, qemu-utils, OVMF firmware (ovmf / edk2-ovmf).
# On a non-x86_64 host (e.g. aarch64 Pinebook) this runs under slow TCG emulation; set VM_MEM=2048.
set -euo pipefail
source "$(dirname "$0")/vm-common.sh"
ISO="$1"; DISK="${2:-/tmp/vps-test.qcow2}"
VARS=$(ovmf_vars_writable "${DISK%.qcow2}.vars.fd")
qemu-img create -f qcow2 "$DISK" 30G
qemu-system-x86_64 "${ACCEL[@]}" -m "$VM_MEM" -smp 2 \
  -drive if=pflash,format=raw,readonly=on,file="$OVMF_CODE" \
  -drive if=pflash,format=raw,file="$VARS" \
  -drive file="$DISK",if=virtio,format=qcow2 \
  -cdrom "$ISO" -boot d \
  -nographic -serial mon:stdio \
  -no-reboot
echo "Install VM exited."
