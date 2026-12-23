#!/usr/bin/env bash
# CICD stack checks.
check "cicd user lingers"        'loginctl show-user cicd -p Linger 2>/dev/null | grep -q Linger=yes'
check "cicd slice present"       'test -f /etc/systemd/user/stack-cicd.slice'
check "zot active"               "$(user_systemctl cicd zot.service)"
check "zot config rendered 0600" 'sudo stat -c "%a %U" /srv/cicd/zot-config/config.json | grep -q "600 cicd"'
check "zot creds rendered 0600"  'sudo stat -c "%a %U" /srv/cicd/zot-config/credentials.json | grep -q "600 cicd"'
check "zot blob store owned"     'sudo stat -c "%U" /srv/cicd/zot | grep -q cicd'
check "zot registry v2 up"       "curl -fsS -m 5 -o /dev/null http://127.0.0.1:${CICD_ZOT_PORT:-5050}/v2/"
check "zot served by proxy"      "curl -kfsS -m 8 --resolve registry.int.futro.dev:443:127.0.0.1 https://registry.int.futro.dev/v2/ -o /dev/null"

# --- cicd runner (VM creds are fake: assert converged + supervised, not connected) ---
check "cicd podman socket active" "$(user_systemctl cicd podman.socket)"
check "runner config rendered 0600" 'sudo stat -c "%a %U" /srv/cicd/runner-config/config.yml | grep -q "600 cicd"'
check "runner unit enabled"       'cd / && uid=$(id -u cicd); sudo -u cicd env XDG_RUNTIME_DIR=/run/user/$uid DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$uid/bus systemctl --user is-enabled runner.service'
check "cicd slice cap applied"    'uid=$(id -u cicd); grep -qvx max /sys/fs/cgroup/user.slice/user-$uid.slice/user@$uid.service/stack.slice/stack-cicd.slice/memory.max'
