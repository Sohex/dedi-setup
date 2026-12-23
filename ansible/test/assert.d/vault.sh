#!/usr/bin/env bash
# Vault stack checks.
check "vault user lingers"        'loginctl show-user vault -p Linger 2>/dev/null | grep -q Linger=yes'
check "vault slice present"       'test -f /etc/systemd/user/stack-vault.slice'
check "vault pod active"          "$(user_systemctl vault vault-pod.service)"
check "vaultwarden active"        "$(user_systemctl vault vaultwarden.service)"
check "vault litestream active"   "$(user_systemctl vault litestream.service)"
check "vault env rendered 0600"   'sudo stat -c "%a %U" /srv/vault/vault.env | grep -q "600 vault"'
check "vaultwarden reachable"     "curl -fsS -m 5 -o /dev/null http://127.0.0.1:${VAULT_PORT:-8222}/alive"
