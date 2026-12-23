#!/usr/bin/env bash
# Edge stack checks.
check "edge redis active"       "$(user_systemctl edge redis.service)"
check "edge lldap active"       "$(user_systemctl edge lldap.service)"
check "edge lldap bootstrap ran" "$(user_systemctl_show edge lldap-bootstrap.service Result)"' | grep -q "^success$"'
check "edge authelia active"    "$(user_systemctl edge authelia.service)"
check "edge caddy active"       "$(user_systemctl edge caddy.service)"
check "crowdsec active"         'systemctl is-active crowdsec.service'
check "crowdsec bouncer active" 'systemctl is-active crowdsec-firewall-bouncer.service'
check "crowdsec nftables hooked" 'sudo nft list ruleset | grep -q crowdsec'
check "caddy public ports listening" "ss -ltn | grep -Eq ':(80|443)[[:space:]]'"
check "private listener scoped in VM" "ss -ltn | grep -q '127.0.0.1:443'"
check "authelia healthy inside edge network" 'cd / && uid=$(id -u edge); sudo -u edge env XDG_RUNTIME_DIR=/run/user/$uid podman exec systemd-authelia /app/healthcheck.sh'

# --- personal site (VM: no registry image, no ntfy user — units supervised, not serving) ---
check "site unit generated"       'cd / && uid=$(id -u edge); sudo -u edge env XDG_RUNTIME_DIR=/run/user/$uid DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$uid/bus systemctl --user is-enabled site.service'
check "site listener enabled"     'cd / && uid=$(id -u edge); sudo -u edge env XDG_RUNTIME_DIR=/run/user/$uid DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$uid/bus systemctl --user is-enabled site-deploy.service'
check "apex vhost rendered"       'sudo grep -qE "^futro\.dev \{" /srv/edge/caddy/Caddyfile'
check "www redirect rendered"     'sudo grep -q "www.futro.dev" /srv/edge/caddy/Caddyfile'
check "deploy script rendered"    'sudo test -f /srv/edge/site-deploy/deploy.sh'

# Discovery needs the public Host + https proto: Authelia 4.39 derives the effective issuer
# from them and 400s a bare-HTTP localhost probe ("no session cookie configuration matches").
check "authelia oidc metadata"    'cd / && uid=$(id -u edge); for i in 1 2 3 4 5 6; do sudo -u edge env XDG_RUNTIME_DIR=/run/user/$uid podman exec systemd-authelia wget --header "Host: auth.futro.dev" --header "X-Forwarded-Proto: https" -q -O /dev/null http://localhost:9091/.well-known/openid-configuration && exit 0; sleep 5; done; exit 1'

# --- futro.dev shared access log dir (read cross-stack by observ via the caddylog group) ---
check "caddy-logs dir setgid+group" 'sudo stat -c "%a %G" /srv/caddy-logs | grep -qx "2750 caddylog"'

# --- restart cap + lldap data-dir subuid ownership (supervision/lldap hardening) ---
check "edge restart-cap drop-in present" 'sudo test -f /home/edge/.config/systemd/user/lldap-bootstrap.service.d/10-restart-cap.conf'
check "edge restart-cap burst applied" "$(user_systemctl_show edge lldap-bootstrap.service StartLimitBurst)"' | grep -qx 5'
check "edge lldap data owned by subuid" 'sudo stat -c %u /srv/edge/lldap/data | grep -qx 1300999'
