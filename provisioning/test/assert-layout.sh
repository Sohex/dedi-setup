#!/usr/bin/env bash
# Assert the installed box matches the "Option B" layout: mdadm RAID1 btrfs
# OS/state mirror on md0, a SEPARATE btrfs /data spanning both disks
# (data=single, metadata=raid1), replicated ESPs, and unattended degraded boot.
#
# Usage:
#   HOST=203.0.113.10 assert-layout.sh          # target host IP
#   PORT=2222 HOST=localhost assert-layout.sh   # e.g. a forwarded VM
#   assert-layout.sh --post-converge            # ALSO assert hardening (sshd password-auth off)
# Connection is via SSH key (no agent needed). The box's host key changes on
# reboot, so host-key checking is intentionally disabled here.
set -uo pipefail

HOST="${HOST:-203.0.113.10}"
PORT="${PORT:-22}"
LOGIN_USER="${LOGIN_USER:-cfutro}"
SSH_KEY="${SSH_KEY:-$HOME/.ssh/id_ed25519}"
POST_CONVERGE=0
[ "${1:-}" = "--post-converge" ] && POST_CONVERGE=1

S() { ssh -p "$PORT" -i "$SSH_KEY" -o BatchMode=yes -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null -o ConnectTimeout=10 "$LOGIN_USER@$HOST" "$@"; }

fail=0
check() { if S "$2" >/dev/null 2>&1; then echo "PASS: $1"; else echo "FAIL: $1" >&2; fail=1; fi; }

echo "### asserting layout on $LOGIN_USER@$HOST:$PORT"

# --- OS/state mirror: btrfs @-layout on the mdadm RAID1 (md0) ---
check "root btrfs on mdadm (md*)"   'findmnt -no SOURCE / | grep -q "^/dev/md"'
check "/ on subvol=@"               'findmnt -no OPTIONS / | grep -qE "subvol=/@(,|$)"'
check "zstd compression on /"       'findmnt -no OPTIONS / | grep -q "compress=zstd"'
check "/home on @home"              'findmnt -no OPTIONS /home | grep -q "subvol=/@home"'
check "/home/cfutro owned by cfutro" '[ "$(stat -c %U /home/cfutro)" = cfutro ]'
check "/srv on @srv"                'findmnt -no OPTIONS /srv | grep -q "subvol=/@srv"'
check "/var/log on @log"            'findmnt -no OPTIONS /var/log | grep -q "subvol=/@log"'
check "/.snapshots on @snapshots"   'findmnt -no OPTIONS /.snapshots | grep -q "subvol=/@snapshots"'
check "@containers exists"          'sudo btrfs subvolume list / | grep -qw @containers'

# --- mdadm health: RAID1, both members present [UU], degraded-boot armed ---
check "md is raid1"                 'grep -q "raid1" /proc/mdstat'
check "md fully mirrored [UU]"      'grep -q "\[UU\]" /proc/mdstat'
check "mdadm.conf has ARRAY"        'grep -q "^ARRAY" /etc/mdadm/mdadm.conf'
check "BOOT_DEGRADED=true"          'grep -qx "BOOT_DEGRADED=true" /etc/initramfs-tools/conf.d/mdadm'

# --- /data: SEPARATE btrfs spanning BOTH disks, data=single + metadata=raid1 ---
check "/data on @data"              'findmnt -no OPTIONS /data | grep -q "subvol=/@data"'
check "/data NOT on the md mirror"  'findmnt -no SOURCE /data | grep -qE "^/dev/sd"'
check "/data spans 2 devices"       'sudo btrfs filesystem show /data | grep -q "Total devices 2"'
check "/data data=single"           'sudo btrfs filesystem df /data | grep -qE "^Data, single"'
check "/data metadata=raid1"        'sudo btrfs filesystem df /data | grep -qE "^Metadata, RAID1"'
check "/data nofail in fstab"       'grep -E "subvol=@data" /etc/fstab | grep -q nofail'
check "/data NOT degraded in fstab" '! grep -E "subvol=@data" /etc/fstab | grep -q degraded'

# --- Bootloader redundancy: an ESP (vfat) on BOTH disks (UEFI) ---
check "/boot/efi mounted vfat"      'findmnt -no FSTYPE /boot/efi | grep -q vfat'
check "ESP on disk1 (sda1) vfat"    'lsblk -rno FSTYPE /dev/sda1 | grep -q vfat'
check "ESP on disk2 (sdb1) vfat"    'lsblk -rno FSTYPE /dev/sdb1 | grep -q vfat'

# --- Network: legacy NIC name so netplan's eth0 binds (else no DHCP -> unreachable) ---
check "net.ifnames=0 on cmdline"    'grep -q "net.ifnames=0" /proc/cmdline'
check "primary NIC is eth0, up"     'ip -br link show eth0 | grep -qw UP'

# --- Base userland the bootstrap/converge depends on ---
check "python3 present"             'command -v python3'
check "break-glass user exists"     'id breakglass'

# --- Hardening (only true AFTER converge; gated) ---
if [ "$POST_CONVERGE" -eq 1 ]; then
  check "ssh password auth off"     'sudo sshd -T | grep -q "^passwordauthentication no"'
fi

if [ "$fail" -eq 0 ]; then
  echo "ALL LAYOUT CHECKS PASSED"
else
  echo "LAYOUT CHECKS FAILED" >&2
  exit 1
fi
