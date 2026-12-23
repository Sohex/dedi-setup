#!/usr/bin/env bash
# Forge stack checks.
check "forge user lingers"        'loginctl show-user forge -p Linger 2>/dev/null | grep -q Linger=yes'
check "forge slice present"       'test -f /etc/systemd/user/stack-forge.slice'
check "forgejo active"            "$(user_systemctl forge forgejo.service)"
check "forge env rendered 0600"   'sudo stat -c "%a %U" /srv/forge/forge.env | grep -q "600 forge"'
check "forge data subuid-owned"   'sudo stat -c "%u" /srv/forge/data | grep -qx 1800999'
check "forgejo healthz up"        "curl -fsS -m 5 -o /dev/null http://127.0.0.1:${FORGE_HTTP_PORT:-3300}/api/healthz"
check "forgejo ssh listening"     'ss -tln | grep -q ":2222 "'
check "forgejo served by proxy"   "curl -kfsS -m 8 --resolve git.int.futro.dev:443:127.0.0.1 https://git.int.futro.dev/api/healthz -o /dev/null"
