#!/usr/bin/env bash
# OVH rescue-mode installer for the `vps` box.
# Run as root INSIDE OVH rescue. Builds the Option-B layout (mdadm RAID1 + btrfs OS/state
# mirror and a separate btrfs /data span) and a bootable Ubuntu 26.04 (resolute), then hands
# off to bootstrap.yml (push, one-time).
#
# Required env:  ADMIN_PUBKEY="ssh-ed25519 AAAA... cfutro@host"
# Optional env:  DISK1 DISK2 FW MIRROR_SIZE UBUNTU_RELEASE UBUNTU_MIRROR NIC HOSTNAME_
#                BREAKGLASS_HASH  (openssl passwd -6 '<pw>'; if unset, set it post-install)
#                IP6_ADDR IP6_GW  (static IPv6 + off-link gateway from rescue recon)
set -euxo pipefail

DISK1="${DISK1:-/dev/sda}"
DISK2="${DISK2:-/dev/sdb}"
MIRROR_SIZE="${MIRROR_SIZE:-256G}"
UBUNTU_RELEASE="${UBUNTU_RELEASE:-resolute}"      # 26.04 LTS
UBUNTU_MIRROR="${UBUNTU_MIRROR:-http://archive.ubuntu.com/ubuntu}"
NIC="${NIC:-eth0}"
HOSTNAME_="${HOSTNAME_:-dedi}"
: "${ADMIN_PUBKEY:?set ADMIN_PUBKEY to the admin SSH public key}"
if [ -z "${FW:-}" ]; then [ -d /sys/firmware/efi ] && FW=uefi || FW=bios; fi

echo "### Installing: FW=$FW DISK1=$DISK1 DISK2=$DISK2 MIRROR=$MIRROR_SIZE RELEASE=$UBUNTU_RELEASE"

# --- 0) Tear down any prior attempt (idempotent re-runs under rescue) ---
# The rescue auto-reassembles a previous attempt's array (often as md127), which holds the
# member partitions busy and makes mdadm --create / sgdisk fail. Stop ALL arrays (retry against
# the udev re-assembly race), then zero superblocks on every member + wipe disk signatures.
# Unmount everything under /mnt,/mnt2,/mnt3 deepest-first and LAZILY. A prior run's rbind of
# /sys and /run, plus systemd-resolved's stub-resolv.conf tmpfs, leave nested mounts that defeat
# `umount -R` (it aborts on the file-path mount), keeping md0's members busy.
for _i in 1 2 3 4 5; do
  _mps=$(findmnt -rno TARGET 2>/dev/null | grep -E '^/mnt[23]?(/|$)' | awk '{print length, $0}' | sort -rn | cut -d' ' -f2-) || true
  [ -z "$_mps" ] && break
  while IFS= read -r _mp; do [ -n "$_mp" ] && umount -l "$_mp" 2>/dev/null; done <<< "$_mps"
  sleep 1
done
for _try in 1 2 3 4 5; do
  mdadm --stop --scan 2>/dev/null || true
  for md in /dev/md[0-9]*; do [ -b "$md" ] && mdadm --stop "$md" 2>/dev/null || true; done
  grep -q '^md' /proc/mdstat || break
  sleep 1
done
for p in "${DISK1}1" "${DISK1}2" "${DISK1}3" "${DISK2}1" "${DISK2}2" "${DISK2}3"; do
  [ -b "$p" ] && mdadm --zero-superblock "$p" 2>/dev/null || true
done
wipefs -a "$DISK1" "$DISK2" 2>/dev/null || true
partprobe "$DISK1" "$DISK2" 2>/dev/null || true; sleep 1

# --- 1) Identical GPT partition table on both disks ---
for d in "$DISK1" "$DISK2"; do
  sgdisk --zap-all "$d"
  if [ "$FW" = uefi ]; then
    sgdisk -n1:0:+512M -t1:ef00 -c1:esp      "$d"   # ESP (replicated on both disks)
  else
    sgdisk -n1:0:+2M   -t1:ef02 -c1:biosgrub "$d"   # BIOS boot
  fi
  sgdisk -n2:0:+"$MIRROR_SIZE" -t2:fd00 -c2:osmirror "$d"   # mdadm RAID1 member
  sgdisk -n3:0:0               -t3:8300 -c3:dataspan "$d"   # /data span member
done
partprobe "$DISK1" "$DISK2"; sleep 2

# --- 2) OS/state mirror: mdadm RAID1 + btrfs ---
mdadm --create /dev/md0 --level=1 --raid-devices=2 --metadata=1.2 \
  --homehost="$HOSTNAME_" --name=osmirror --run "${DISK1}2" "${DISK2}2"
mkfs.btrfs -f -L os /dev/md0

# --- 3) /data span: btrfs across partition-3 of both disks (single data, raid1 metadata) ---
mkfs.btrfs -f -L data -d single -m raid1 "${DISK1}3" "${DISK2}3"

OS_UUID=$(blkid -s UUID -o value /dev/md0)
DATA_UUID=$(blkid -s UUID -o value "${DISK1}3")
echo "### OS_UUID=$OS_UUID  DATA_UUID=$DATA_UUID"

# --- 4) Subvolumes. OS subvols on md0; @data on the SEPARATE data fs ---
mount /dev/md0 /mnt
for sv in @ @home @srv @log @snapshots @containers; do btrfs subvolume create "/mnt/$sv"; done
umount /mnt

mkdir -p /mnt2
mount "${DISK1}3" /mnt2            # any member opens the whole data fs
btrfs subvolume create /mnt2/@data
umount /mnt2

# --- 5) Mount the @ tree for debootstrap ---
mount -o subvol=@,noatime,compress=zstd:1 /dev/md0 /mnt
mkdir -p /mnt/{home,srv,var/log,.snapshots,data,boot}
mount -o subvol=@home,noatime,compress=zstd:1  /dev/md0 /mnt/home
mount -o subvol=@srv,noatime,compress=zstd:1   /dev/md0 /mnt/srv
mount -o subvol=@log,noatime,compress=zstd:1   /dev/md0 /mnt/var/log
mount -o subvol=@snapshots,noatime             /dev/md0 /mnt/.snapshots
mount -o subvol=@data,noatime,compress=zstd:1  "${DISK1}3" /mnt/data
if [ "$FW" = uefi ]; then
  mkfs.fat -F32 "${DISK1}1"; mkfs.fat -F32 "${DISK2}1"
  mkdir -p /mnt/boot/efi; mount "${DISK1}1" /mnt/boot/efi
fi

# --- 6) Base system ---
# The OVH rescue is Debian; its debootstrap predates Ubuntu 26.04 and ships no Ubuntu archive
# keyring. Install the keyring (validates resolute via the 2018 signing key) and fall back to
# the generic Ubuntu 'gutsy' script when the release-specific script is absent.
apt-get update && apt-get install -y debootstrap ubuntu-keyring || apt-get install -y debootstrap
DEBOOTSTRAP_SCRIPT="/usr/share/debootstrap/scripts/$UBUNTU_RELEASE"
[ -e "$DEBOOTSTRAP_SCRIPT" ] || DEBOOTSTRAP_SCRIPT="/usr/share/debootstrap/scripts/gutsy"
KEYRING="/usr/share/keyrings/ubuntu-archive-keyring.gpg"; [ -e "$KEYRING" ] || KEYRING=""
debootstrap --arch=amd64 ${KEYRING:+--keyring="$KEYRING"} \
  "$UBUNTU_RELEASE" /mnt "$UBUNTU_MIRROR" "$DEBOOTSTRAP_SCRIPT"

# fstab — written AFTER debootstrap creates /etc. Two UUIDs; /data nofail and NOT degraded (§3.3).
{
  echo "UUID=$OS_UUID   /           btrfs subvol=@,noatime,compress=zstd:1 0 1"
  echo "UUID=$OS_UUID   /home       btrfs subvol=@home,noatime,compress=zstd:1 0 0"
  echo "UUID=$OS_UUID   /srv        btrfs subvol=@srv,noatime,compress=zstd:1 0 0"
  echo "UUID=$OS_UUID   /var/log    btrfs subvol=@log,noatime,compress=zstd:1 0 0"
  echo "UUID=$OS_UUID   /.snapshots btrfs subvol=@snapshots,noatime 0 0"
  echo "UUID=$DATA_UUID /data       btrfs subvol=@data,noatime,compress=zstd:1,nofail 0 0"
  [ "$FW" = uefi ] && echo "UUID=$(blkid -s UUID -o value ${DISK1}1) /boot/efi vfat umask=0077 0 1"
} > /mnt/etc/fstab

# DNS for the chroot apt. The debootstrap base ships systemd-resolved + libnss-systemd, so
# nsswitch 'hosts:' uses 'resolve' (nss-resolve), which returns "Temporary failure" inside the
# chroot (resolved isn't running) and short-circuits before 'dns' — breaking ALL resolution.
# Fix: (1) a real resolv.conf (not a dangling stub symlink), and (2) pin the apt mirror in
# /etc/hosts. 'files' is always first in nsswitch, so the mirror resolves before 'resolve' is
# ever consulted, with no dependency on the resolver.
rm -f /mnt/etc/resolv.conf
printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' > /mnt/etc/resolv.conf
MIRROR_HOST=$(printf '%s' "$UBUNTU_MIRROR" | awk -F/ '{print $3}')
MIRROR_IPS=$(getent ahostsv4 "$MIRROR_HOST" 2>/dev/null | awk '{print $1}' | sort -u) || true
for ip in $MIRROR_IPS; do echo "$ip $MIRROR_HOST" >> /mnt/etc/hosts; done

for m in dev dev/pts proc sys run; do mount --rbind "/$m" "/mnt/$m"; done

# --- 7) chroot configuration ---
# Heredoc is QUOTED ('CHROOT') so nothing expands at write time — critical because the
# break-glass $6$ hash would otherwise be re-expanded ($6/$salt -> empty) and corrupt the
# password. Values are passed through the chroot env at invocation instead.
cat > /mnt/root/chroot-setup.sh <<'CHROOT'
#!/usr/bin/env bash
set -euxo pipefail
export DEBIAN_FRONTEND=noninteractive
echo "$HOSTNAME_" > /etc/hostname
cat > /etc/apt/sources.list <<SRC
deb $UBUNTU_MIRROR $UBUNTU_RELEASE main restricted universe multiverse
deb $UBUNTU_MIRROR ${UBUNTU_RELEASE}-updates main restricted universe multiverse
deb $UBUNTU_MIRROR ${UBUNTU_RELEASE}-security main restricted universe multiverse
SRC
apt-get update
apt-get install -y linux-image-generic mdadm btrfs-progs openssh-server \
  python3 sudo netplan.io chrony ca-certificates curl

# mdadm: persist the array + boot degraded unattended (spec §3.2).
mdadm --detail --scan >> /etc/mdadm/mdadm.conf
echo 'BOOT_DEGRADED=true' > /etc/initramfs-tools/conf.d/mdadm

# GRUB cmdline: force @ root + OVH serial console (SoL) + legacy NIC names.
# net.ifnames=0/biosdevname=0 keep the primary NIC named eth0 (matching the netplan below and
# OVH's own rescue convention). WITHOUT this, the installed Ubuntu uses predictable names
# (eno1 here, per `udevadm test-builtin net_id`) while the netplan targets eth0 -> no DHCP ->
# the box boots with NO network and is unreachable over SSH. (OVH rescue itself sets net.ifnames=0.)
sed -i 's#^GRUB_CMDLINE_LINUX=.*#GRUB_CMDLINE_LINUX="console=tty1 console=ttyS0,115200 rootflags=subvol=@ net.ifnames=0 biosdevname=0"#' /etc/default/grub
echo 'GRUB_TERMINAL="console serial"' >> /etc/default/grub
echo 'GRUB_SERIAL_COMMAND="serial --speed=115200 --unit=0 --word=8 --parity=no --stop=1"' >> /etc/default/grub
if [ "$FW" = uefi ]; then apt-get install -y grub-efi-amd64 efibootmgr; else apt-get install -y grub-pc; fi
update-initramfs -u -k all

# Admin user (bootstrap.yml connects as this user; needs python3 + NOPASSWD sudo for
# unattended Ansible bootstrap/convergence. Hardening restricts SSH to key-only over Tailscale).
useradd -m -s /bin/bash -G sudo cfutro
install -d -m700 -o cfutro -g cfutro /home/cfutro/.ssh
echo "$ADMIN_PUBKEY" > /home/cfutro/.ssh/authorized_keys
chown cfutro:cfutro /home/cfutro/.ssh/authorized_keys; chmod 600 /home/cfutro/.ssh/authorized_keys
echo 'cfutro ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/90-cfutro; chmod 440 /etc/sudoers.d/90-cfutro

# Break-glass console account (spec §16): sudo, password login, no SSH key.
useradd -m -s /bin/bash -G sudo breakglass
if [ -n "${BREAKGLASS_HASH:-}" ]; then echo "breakglass:${BREAKGLASS_HASH}" | chpasswd -e; fi

# SSH + serial getty (SoL) enabled at boot. SYSTEMD_OFFLINE=1 forces filesystem-only enable
# (the rescue's /run is bind-mounted in, so systemctl would otherwise target the rescue's systemd).
SYSTEMD_OFFLINE=1 systemctl enable ssh serial-getty@ttyS0.service
CHROOT
chmod +x /mnt/root/chroot-setup.sh
FW="$FW" UBUNTU_RELEASE="$UBUNTU_RELEASE" UBUNTU_MIRROR="$UBUNTU_MIRROR" \
  HOSTNAME_="$HOSTNAME_" ADMIN_PUBKEY="$ADMIN_PUBKEY" BREAKGLASS_HASH="${BREAKGLASS_HASH:-}" \
  chroot /mnt /root/chroot-setup.sh

# --- 8) Bootloader on BOTH disks so either can boot a degraded array (spec §3.3) ---
if [ "$FW" = uefi ]; then
  # Normal install to \EFI\ubuntu, AND a --removable install to \EFI\BOOT\BOOTX64.EFI.
  # The removable path is essential here: the OVH rescue has no efivars, so NVRAM boot entries
  # can't be written at install time — firmware must fall back to \EFI\BOOT\BOOTX64.EFI. This
  # also gives true dual-disk boot (firmware finds \EFI\BOOT on whichever disk survives).
  chroot /mnt grub-install --target=x86_64-efi --efi-directory=/boot/efi --bootloader-id=ubuntu --recheck
  chroot /mnt grub-install --target=x86_64-efi --efi-directory=/boot/efi --removable --recheck
  # The image the --removable install drops at \EFI\BOOT\BOOTX64.EFI lacks mdraid1x
  # (verified by inspecting the built image), so the fallback loader cannot read /boot
  # on btrfs-on-md0 and lands in a grub> shell — i.e. the exact disk-death path it
  # exists for is broken. Overwrite it with the image the normal install just built,
  # which embeds the detected disk stack (mdraid1x, diskfilter, btrfs).
  cp /mnt/boot/efi/EFI/ubuntu/grubx64.efi /mnt/boot/efi/EFI/BOOT/BOOTX64.EFI
  chroot /mnt update-grub
  # Clone the populated ESP to disk2 (both carry \EFI\ubuntu and \EFI\BOOT\BOOTX64.EFI).
  umount /mnt/boot/efi
  dd if="${DISK1}1" of="${DISK2}1" bs=1M status=progress
  mount "${DISK1}1" /mnt/boot/efi
  # NVRAM entries are best-effort (no efivars in rescue); the removable path is what actually boots.
  chroot /mnt efibootmgr -c -d "$DISK1" -p 1 -L "ubuntu"       -l '\EFI\ubuntu\grubx64.efi' 2>/dev/null || true
  chroot /mnt efibootmgr -c -d "$DISK2" -p 1 -L "ubuntu-disk2" -l '\EFI\ubuntu\grubx64.efi' 2>/dev/null || true
else
  chroot /mnt grub-install --target=i386-pc --recheck "$DISK1"
  chroot /mnt grub-install --target=i386-pc --recheck "$DISK2"
  chroot /mnt update-grub
fi

# --- 9) Make @ the default subvolume (belt-and-suspenders with rootflags) ---
mkdir -p /mnt3; mount /dev/md0 /mnt3
AT_ID=$(btrfs subvolume list /mnt3 | awk '$NF=="@"{print $2; exit}')
btrfs subvolume set-default "$AT_ID" /mnt3
umount /mnt3

# --- 10) Network: DHCPv4 + static IPv6 (off-link gateway, on-link route) ---
{
  echo "network:"
  echo "  version: 2"
  echo "  ethernets:"
  echo "    ${NIC}:"
  echo "      dhcp4: true"
  if [ -n "${IP6_ADDR:-}" ]; then
    echo "      addresses: [${IP6_ADDR}]"
    echo "      routes:"
    echo "        - to: default"
    echo "          via: ${IP6_GW}"
    echo "          on-link: true"
    echo "      nameservers:"
    echo "        addresses: [1.1.1.1, 8.8.8.8]"
  fi
} > /mnt/etc/netplan/00-installer-config.yaml
chmod 600 /mnt/etc/netplan/00-installer-config.yaml

# --- 11) Finish ---
# Leave a static resolv.conf for first boot (systemd-resolved/Blocky take over at converge),
# and drop the temporary apt-mirror /etc/hosts pin so the installed system resolves it normally.
rm -f /mnt/etc/resolv.conf
printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' > /mnt/etc/resolv.conf
sed -i "/[[:space:]]${MIRROR_HOST}\$/d" /mnt/etc/hosts 2>/dev/null || true
sync
umount -R /mnt 2>/dev/null || umount -Rl /mnt 2>/dev/null || true
echo "### DONE. Disable rescue in the OVH manager, then reboot into the installed system."
