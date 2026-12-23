#!/usr/bin/env bash
# Observ stack checks.
# observ metrics pipeline (Vector → VictoriaMetrics → Perses + vmalert → ntfy shim)
check "observ vector active"       "$(user_systemctl observ vector.service)"
check "observ victoriametrics active" "$(user_systemctl observ victoriametrics.service)"
check "observ perses active"       "$(user_systemctl observ perses.service)"
check "observ vmalert active"      "$(user_systemctl observ vmalert.service)"
check "observ vmalert-ntfy active" "$(user_systemctl observ vmalert-ntfy.service)"
check "VM healthy"                 'curl -fsS -m 5 http://127.0.0.1:8428/health'
check "VM ingesting series"        'curl -fsS -m 5 "http://127.0.0.1:8428/api/v1/query?query=up" | grep -q "\"result\":\["'
check "perses served by proxy"     "curl -kfsS -m 8 --resolve metrics.int.futro.dev:443:127.0.0.1 https://metrics.int.futro.dev/api/v1/health -o /dev/null"
# NOTE: the Perses JS-MIME (nosniff) check lives in assert.d/proxy.sh — it validates the
# proxy's Content-Type override, so it must run under `converge-test-stack STACK=proxy`.
check "netdata fully removed"      '! sudo test -f /home/observ/.config/containers/systemd/netdata.container'

# --- futro.dev site metrics (Vector RED pipeline + GoAccess analytics) ---
# Seed a synthetic apex log line: the VM can't serve futro.dev over TLS (fake deSEC token,
# no internal-TLS branch on edge), so there is no live traffic. Written as `edge` into the
# setgid shared dir → inherits group caddylog; chmod to the 0640 Caddy uses. This is the
# deterministic input that proves the cross-stack read + the JSON log-format parse.
check "seed synthetic apex log" 'sudo -u edge tee -a /srv/caddy-logs/futro.dev.log >/dev/null <<EOF
{"ts":1717804800.123,"request":{"client_ip":"203.0.113.7","proto":"HTTP/2.0","method":"GET","host":"futro.dev","uri":"/","headers":{"User-Agent":["Mozilla/5.0"],"Referer":["https://example.com/"]}},"duration":0.012,"size":2048,"status":200}
EOF
sudo chmod 0640 /srv/caddy-logs/futro.dev.log'

# The seed created the file; now its perms must match what Caddy would produce (640 caddylog).
check "apex log perms"          'sudo stat -c "%a %G" /srv/caddy-logs/futro.dev.log | grep -qx "640 caddylog"'

check "observ goaccess timer active"  "$(user_systemctl observ goaccess.timer)"

# Force the oneshot now rather than waiting for the 5-min timer, so the report exists to assert.
check "goaccess oneshot runs"   'cd / && uid=$(id -u observ); sudo -u observ env XDG_RUNTIME_DIR=/run/user/$uid DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$uid/bus systemctl --user start goaccess.service'

check "observ goaccess-web active"     "$(user_systemctl observ goaccess-web.service)"

# Vector tails the seeded line → log_to_metric → VM. Poll up to 60s for the counter to land.
check "futro RED series in VM"  'ok=0; for i in $(seq 1 12); do curl -fsS -m 5 "http://127.0.0.1:8428/api/v1/query?query=futro_requests_total" | grep -q "\"__name__\":\"futro_requests_total\"" && { ok=1; break; }; sleep 5; done; [ "$ok" = 1 ]'

# Histogram buckets must exist (proves the distribution + sink buckets wiring); percentile
# *accuracy* is not asserted — one seeded sample only proves the series shape.
check "futro latency buckets in VM" 'curl -fsS -m 5 "http://127.0.0.1:8428/api/v1/query?query=futro_request_duration_seconds_bucket" | grep -q "\"__name__\":\"futro_request_duration_seconds_bucket\""'

# vmalert must have parsed + loaded the site-futro alert group (rules load regardless of data).
check "vmalert loaded futro rules" 'curl -fsS -m 5 http://127.0.0.1:8880/api/v1/rules | grep -q "FutroHigh5xx"'

# GoAccess must have generated a non-empty report and SWS must serve it 200 (not the cold 404).
check "goaccess report generated" 'sudo test -s /srv/observ/goaccess/html/index.html'
check "goaccess report served"     'curl -fsS -m 8 http://127.0.0.1:7890/ -o /dev/null'
