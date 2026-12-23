#!/usr/bin/env bash
# Base-role checks (base, notify, btrfs, convergence, secrets, hardening, tailscale,
# podman, devtools, backups). Sourced by assert-host.sh unless ASSERT_BASE=0.

check "chrony active"          'systemctl is-active chrony'
check "zram swap present"      'swapon --show=NAME --noheadings | grep -q zram'
check "swappiness raised"      'test "$(cat /proc/sys/vm/swappiness)" -ge 100'
check "journald cap set"       'grep -rq "^SystemMaxUse=" /etc/systemd/journald.conf.d/'
check "unattended-upgrades on" 'systemctl is-enabled unattended-upgrades'
check "needrestart auto"       'grep -q "^\$nrconf{restart} = .a.;" /etc/needrestart/needrestart.conf'

check "notify-ntfy installed"  'test -x /usr/local/sbin/notify-ntfy'

check "btrfs-snap installed"     'test -x /usr/local/sbin/btrfs-snap'
check "scheduled-snap timer on"  'systemctl is-enabled btrfs-snap.timer'
check "a scheduled snapshot exists" 'sudo btrfs subvolume list / | grep -q "@.scheduled\."'
check "scrub timer on"           'systemctl is-enabled btrfs-scrub.timer'

check "ansible installed on box" 'command -v ansible-pull'
check "pull-run wrapper"         'test -x /usr/local/sbin/ansible-pull-run'
check "pull timer enabled"       'systemctl is-enabled ansible-pull.timer'
check "deploy key dir 0700"      'sudo stat -c %a /etc/ansible/keys | grep -q 700'
check "pull service has OnFailure" 'grep -q "OnFailure=notify-fail@" /etc/systemd/system/ansible-pull.service'

check "age key present 0600"   'sudo stat -c %a /etc/ansible/age/box.key | grep -q 600'

check "sshd no root login"     'sudo sshd -T | grep -q "^permitrootlogin no"'
check "sshd no password auth"  'sudo sshd -T | grep -q "^passwordauthentication no"'
check "nftables enabled"       'systemctl is-enabled nftables'
check "default-deny input"     'sudo nft list chain inet filter input | grep -q "policy drop"'
check "ssh restricted by source" 'sudo nft list ruleset | grep -qE "saddr .* tcp dport 22 accept"'
check "guarded-apply installed" 'test -x /usr/local/sbin/nft-apply-guarded'

check "tailscaled enabled"     'systemctl is-enabled tailscaled'
check "tailscale cli present"  'command -v tailscale'

check "podman installed"         'command -v podman'
check "media group exists"       'getent group media'
check "edge user lingers"        'loginctl show-user edge -p Linger 2>/dev/null | grep -q Linger=yes'
check "edge subuid sized"        'grep -q "^edge:1300000:65536" /etc/subuid'
check "@containers mounted"      'findmnt -no OPTIONS /mnt/containers | grep -q "subvol=/@containers"'
check "edge graphroot relocated" "sudo grep -q '/mnt/containers/edge/storage' /home/edge/.config/containers/storage.conf"
check "stack slice present"      'test -f /etc/systemd/user/stack-edge.slice'

check "mosh installed"           'command -v mosh-server'
check "tmux installed"           'command -v tmux'
check "gh installed"             'command -v gh'
check "node installed"           'command -v node'
check "npm installed"            'command -v npm'
check "rustup installed"         'command -v rustup'
check "uv installed"             'command -v uv'
check "build tools installed"    'command -v gcc && command -v make && command -v pkg-config'
check "python dev tools installed" 'command -v pipx && python3 -m venv --help'
check "cfutro git dir"           'test "$(stat -c "%U:%G:%a" /home/cfutro/git)" = "cfutro:cfutro:755"'
check "rust stable installed"    'rustup toolchain list | grep -q "^stable"'
check "rust nightly installed"   'rustup toolchain list | grep -q "^nightly"'
check "rust stable default"      'rustup default | grep -q "^stable"'
check "sops installed"           'sops --version | grep -q "^sops 3\.13\.1"'
check "age-plugin-yubikey installed" 'command -v age-plugin-yubikey'
check "mosh tailnet firewall"    'sudo nft list ruleset | grep -q "ip saddr 100.64.0.0/10 udp dport 60000-61000 accept"'
check "public 443 accepted in firewall" 'sudo nft list ruleset | grep -q "tcp dport 443 accept"'
check "convergence repo dir" 'sudo test -d /var/lib/ansible/repo'

check "restic installed"          'command -v restic'
check "autorestic installed"      'test -x /usr/local/bin/autorestic'
check "sqlite3 installed"         'command -v sqlite3'
check "vps-backup script present" 'sudo test -x /usr/local/sbin/vps-backup'  # 0750 root:root — plain test -x can never pass
check "autorestic config 0600"    'sudo stat -c "%a" /etc/autorestic/.autorestic.yml | grep -q 600'
check "backups env 0600"          'sudo stat -c "%a %U" /etc/backups/backups.env | grep -q "600 root"'
check "daily backup timer on"     'systemctl is-enabled vps-backup.timer'
check "restic-check timer on"     'systemctl is-enabled restic-check.timer'
check "backup-test timer on"      'systemctl is-enabled vps-backup-test.timer'
check "backup svc has OnFailure"  'grep -q "OnFailure=notify-fail@" /etc/systemd/system/vps-backup.service'
