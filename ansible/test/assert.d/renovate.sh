#!/usr/bin/env bash
# Renovate stack checks.
check "renovate user lingers"    'loginctl show-user renovate -p Linger 2>/dev/null | grep -q Linger=yes'
check "renovate slice present"   'test -f /etc/systemd/user/stack-renovate.slice'
check "renovate timer active"    "$(user_systemctl renovate renovate.timer)"
check "renovate env rendered 0600" 'sudo stat -c "%a %U" /srv/renovate/renovate.env | grep -q "600 renovate"'
