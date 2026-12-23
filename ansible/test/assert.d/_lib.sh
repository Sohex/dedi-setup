#!/usr/bin/env bash
# Shared helpers for assert.d fragments. Sourced by assert-host.sh AFTER it sets PORT,
# SSH_KEY, and fail=0. Each fragment calls check/user_* only.
S() {
  local args=(-F /dev/null -p "$PORT" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=10)
  [ -n "$SSH_KEY" ] && args+=(-i "$SSH_KEY")
  ssh "${args[@]}" cfutro@localhost "$@"
}

check() { if S "$2" >/dev/null 2>&1; then echo "PASS: $1"; else echo "FAIL: $1" >&2; fail=1; fi; }
user_systemctl() {
  local user="$1"
  local unit="$2"
  echo "uid=\$(id -u $user); sudo -u $user env XDG_RUNTIME_DIR=/run/user/\$uid DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/\$uid/bus systemctl --user is-active $unit"
}
user_systemctl_show() {
  local user="$1"
  local unit="$2"
  local prop="$3"
  echo "uid=\$(id -u $user); sudo -u $user env XDG_RUNTIME_DIR=/run/user/\$uid DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/\$uid/bus systemctl --user show $unit -p $prop --value"
}
user_podman_ps() {
  local user="$1"
  echo "cd / && uid=\$(id -u $user); sudo -u $user env XDG_RUNTIME_DIR=/run/user/\$uid podman ps --format '{{.Names}}'"
}
