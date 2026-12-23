#!/usr/bin/env bash
# Private ingress checks.
check "proxy user lingers"                 'loginctl show-user proxy -p Linger 2>/dev/null | grep -q Linger=yes'
check "private caddy active"               "$(user_systemctl proxy caddy.service)"
check "private caddy bound to listen ip"   "ss -ltn | grep -q '127.0.0.1:443'"
check "lldap served by private caddy"      "curl -kfsS --resolve lldap.int.futro.dev:443:127.0.0.1 https://lldap.int.futro.dev/ -o /dev/null"
# Perses JS served with a JS MIME (not text/plain) so the proxy's nosniff doesn't block the bundle.
check "perses js served as javascript" '
  base="https://metrics.int.futro.dev"; r="--resolve metrics.int.futro.dev:443:127.0.0.1"
  # filename-only match (no leading slash captured), tolerant of any bundle name, not just main.*
  js=$(curl -kfsS -m 8 $r "$base/" | grep -oE "[A-Za-z0-9_.-]+\.js" | head -1)
  [ -n "$js" ] || exit 1
  curl -kfsSI -m 8 $r "$base/$js" | tr -d "\r" | grep -i "^content-type:" | grep -iq javascript
'
