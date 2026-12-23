#!/usr/bin/env bash
# Shared QEMU helpers for the provisioning VM tests. Sourced by run-install-vm.sh and
# boot-installed-vm.sh. Portable across Ubuntu/Debian, Arch/Manjaro, Fedora.
# Overridable env: OVMF_CODE, OVMF_VARS, VM_MEM.
VM_MEM="${VM_MEM:-4096}"

_find_fw() { local p; for p in "$@"; do [ -f "$p" ] && { echo "$p"; return 0; }; done; return 1; }

OVMF_CODE="${OVMF_CODE:-$(_find_fw \
  /usr/share/OVMF/OVMF_CODE_4M.fd \
  /usr/share/OVMF/OVMF_CODE.fd \
  /usr/share/edk2/x64/OVMF_CODE.4m.fd \
  /usr/share/edk2-ovmf/x64/OVMF_CODE.fd \
  /usr/share/edk2/ovmf/OVMF_CODE.fd || true)}"
OVMF_VARS_SRC="${OVMF_VARS:-$(_find_fw \
  /usr/share/OVMF/OVMF_VARS_4M.fd \
  /usr/share/OVMF/OVMF_VARS.fd \
  /usr/share/edk2/x64/OVMF_VARS.4m.fd \
  /usr/share/edk2-ovmf/x64/OVMF_VARS.fd \
  /usr/share/edk2/ovmf/OVMF_VARS.fd || true)}"

[ -n "$OVMF_CODE" ]     || { echo "OVMF_CODE firmware not found; install ovmf/edk2-ovmf or set OVMF_CODE=" >&2; exit 1; }
[ -n "$OVMF_VARS_SRC" ] || { echo "OVMF_VARS firmware not found; set OVMF_VARS=" >&2; exit 1; }

# Accelerate only when the host arch matches the x86_64 guest (cross-arch /dev/kvm does NOT help).
ACCEL=()
if [ "$(uname -m)" = "x86_64" ] && [ -e /dev/kvm ]; then
  ACCEL=(-enable-kvm -cpu host)
else
  echo "NOTE: no same-arch KVM ($(uname -m)); using slow TCG emulation." >&2
fi

# Create a writable OVMF_VARS copy so UEFI NVRAM (the installed boot entry) persists.
ovmf_vars_writable() { cp -n "$OVMF_VARS_SRC" "$1" 2>/dev/null || true; echo "$1"; }
