#!/usr/bin/env bash
# Exercise stack checks.
check "exercise user lingers"    'loginctl show-user exercise -p Linger 2>/dev/null | grep -q Linger=yes'
check "exercise slice present"   'test -f /etc/systemd/user/stack-exercise.slice'
check "exercise active"          "$(user_systemctl exercise exercise.service)"
check "exercise reachable"       "curl -fsS -m 5 -o /dev/null http://127.0.0.1:${EXERCISE_PORT:-5000}/health"
