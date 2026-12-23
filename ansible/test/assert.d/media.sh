#!/usr/bin/env bash
# Media stack checks.
check "media data tree group-writable"    'sudo stat -c "%G %a" /data/media | grep -q "^media 2775$"'
check "media user lingers"        'loginctl show-user media -p Linger 2>/dev/null | grep -q Linger=yes'
check "media in media group"      'id -nG media | tr " " "\n" | grep -qx media'
check "media jellyfin active"     "$(user_systemctl media jellyfin.service)"
check "media navidrome active"    "$(user_systemctl media navidrome.service)"
check "jellyfin ui on public bind" "ss -ltn | grep -q '127.0.0.1:8096'"
check "musefs binary executable"   'test -x /usr/local/bin/musefs'
check "musefs state dir exists"    'sudo test -d /srv/media/musefs'
check "musefs store setgid+group-writable" 'sudo stat -c "%G %a" /srv/media/musefs | grep -qx "media 2770"'
check "musefs db group-writable (if present)" '! sudo test -e /srv/media/musefs/library.db || sudo stat -c "%G %a" /srv/media/musefs/library.db | grep -qx "media 664"'
check "musefs-scan timer enabled"  "uid=\$(id -u media); sudo -u media env XDG_RUNTIME_DIR=/run/user/\$uid DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/\$uid/bus systemctl --user is-enabled musefs-scan.timer"
check "musefs-scan path enabled"   "uid=\$(id -u media); sudo -u media env XDG_RUNTIME_DIR=/run/user/\$uid DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/\$uid/bus systemctl --user is-enabled musefs-scan.path"
# FUSE-gated: musefs.service and mountpoint only meaningful when /dev/fuse is present
check "musefs service active (fuse-gated)" \
  '[ ! -e /dev/fuse ] && { echo "SKIP: no /dev/fuse in this environment"; exit 0; }; '"$(user_systemctl media musefs.service)"
check "musefs mountpoint live (fuse-gated)" \
  '[ ! -e /dev/fuse ] && { echo "SKIP: no /dev/fuse in this environment"; exit 0; }; mountpoint -q /home/media/musefs-mnt'
