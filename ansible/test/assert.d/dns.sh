#!/usr/bin/env bash
# DNS stack checks.
check "blocky container running"  "$(user_podman_ps dns)"' | grep -q blocky'
check "port 53 listening"         'ss -lunp 2>/dev/null | grep -q ":53 "'
check "blocky resolves a name"    'dig +time=3 +tries=1 @127.0.0.1 futro.dev +short >/dev/null'
check "blocky resolves v6"        'dig +time=3 +tries=1 -6 @::1 futro.dev +short >/dev/null'
check "blocky split-horizon"      '[ "$(dig +short @127.0.0.1 foo.int.futro.dev)" = "127.0.0.1" ]'
check "host resolved independent" 'systemctl is-active systemd-resolved'
