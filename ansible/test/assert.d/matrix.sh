#!/usr/bin/env bash
# Matrix (continuwuity) stack checks.
check "matrix user lingers"   'loginctl show-user matrix -p Linger 2>/dev/null | grep -q Linger=yes'
check "matrix slice present"  'test -f /etc/systemd/user/stack-matrix.slice'
check "matrix active"         "$(user_systemctl matrix matrix.service)"
check "matrix reachable"      "curl -fsS -m 5 -o /dev/null http://127.0.0.1:${MATRIX_PORT:-8008}/_matrix/client/versions"
