#!/usr/bin/env bash
# Shared throwaway-secret generation for the converge-test harnesses.
# gen_test_secrets <workdir> <age_pubkey_file>  -> writes <workdir>/<stack>.sops.yaml
# Reused by converge-test.sh (full) and converge-test-stack.sh (scoped). Values are random
# throwaways; converge only renders env/config from them (no external service is contacted).
gen_test_secrets() {
  local WORKDIR="$1" pub="$2"
  local recipients; recipients="$(cat "$pub")"
  local _enc=(sops --config /dev/null --encrypt --input-type yaml --output-type yaml /dev/stdin)

  local DESEC_TOKEN="test-token"
  local LLDAP_PASSWORD; LLDAP_PASSWORD="$(openssl rand -base64 36)"
  SOPS_AGE_RECIPIENTS="$recipients" "${_enc[@]}" >"$WORKDIR/edge.sops.yaml" <<EOF
DESEC_TOKEN: "$DESEC_TOKEN"
LLDAP_JWT_SECRET: "$(openssl rand -hex 32)"
LLDAP_KEY_SEED: "$(openssl rand -hex 32)"
LLDAP_LDAP_USER_PASS: "$LLDAP_PASSWORD"
LLDAP_BOOTSTRAP_CFUTRO_PASSWORD: "$(openssl rand -base64 36)"
AUTHELIA_AUTHENTICATION_BACKEND_LDAP_PASSWORD: "$LLDAP_PASSWORD"
AUTHELIA_SESSION_SECRET: "$(openssl rand -hex 32)"
AUTHELIA_STORAGE_ENCRYPTION_KEY: "$(openssl rand -hex 32)"
AUTHELIA_IDENTITY_VALIDATION_RESET_PASSWORD_JWT_SECRET: "$(openssl rand -hex 32)"
AUTHELIA_IDENTITY_PROVIDERS_OIDC_HMAC_SECRET: "$(openssl rand -hex 32)"
OIDC_ISSUER_KEY_B64: "$(openssl genrsa 4096 2>/dev/null | base64 -w0)"
OIDC_JELLYFIN_CLIENT_SECRET_HASH: "REPLACE_WITH_PBKDF2_SHA512_HASH"
SITE_DEPLOY_NTFY_TOKEN: "tk_test$(openssl rand -hex 8)"
EOF

  SOPS_AGE_RECIPIENTS="$recipients" "${_enc[@]}" >"$WORKDIR/observ.sops.yaml" <<EOF
NTFY_TOPIC: "test-$(openssl rand -hex 8)"
NTFY_PASSWORD: "$(openssl rand -hex 16)"
NTFY_TOKEN: "tk_$(openssl rand -hex 16)"
GRAFITO_AUTH_PASS: "$(openssl rand -hex 16)"
EOF
  SOPS_AGE_RECIPIENTS="$recipients" "${_enc[@]}" >"$WORKDIR/renovate.sops.yaml" <<EOF
RENOVATE_TOKEN: "test-$(openssl rand -hex 16)"
GITHUB_COM_TOKEN: "test-$(openssl rand -hex 16)"
DOCKER_HUB_TOKEN: "test-$(openssl rand -hex 16)"
EOF
  SOPS_AGE_RECIPIENTS="$recipients" "${_enc[@]}" >"$WORKDIR/dockerhub.sops.yaml" <<EOF
DOCKER_HUB_TOKEN: "test-$(openssl rand -hex 16)"
EOF
  SOPS_AGE_RECIPIENTS="$recipients" "${_enc[@]}" >"$WORKDIR/vault.sops.yaml" <<EOF
ADMIN_TOKEN: "$(openssl rand -hex 32)"
LITESTREAM_ACCESS_KEY_ID: "test-$(openssl rand -hex 8)"
LITESTREAM_SECRET_ACCESS_KEY: "test-$(openssl rand -hex 16)"
EOF
  SOPS_AGE_RECIPIENTS="$recipients" "${_enc[@]}" >"$WORKDIR/backups.sops.yaml" <<EOF
RESTIC_PASSWORD: "$(openssl rand -hex 16)"
WASABI_ACCESS_KEY_ID: "test-$(openssl rand -hex 8)"
WASABI_SECRET_ACCESS_KEY: "test-$(openssl rand -hex 16)"
HC_BACKUP_URL: "http://127.0.0.1:1/ping"
EOF
  SOPS_AGE_RECIPIENTS="$recipients" "${_enc[@]}" >"$WORKDIR/forge.sops.yaml" <<EOF
FORGEJO_ADMIN_PASSWORD: "test-$(openssl rand -hex 16)"
EOF
  SOPS_AGE_RECIPIENTS="$recipients" "${_enc[@]}" >"$WORKDIR/cicd.sops.yaml" <<EOF
RUNNER_UUID: "00000000-0000-0000-0000-000000000000"
RUNNER_TOKEN: "$(openssl rand -hex 20)"
EOF
  SOPS_AGE_RECIPIENTS="$recipients" "${_enc[@]}" >"$WORKDIR/matrix.sops.yaml" <<EOF
CONTINUWUITY_EMERGENCY_PASSWORD: test-emergency-password
EOF
  SOPS_AGE_RECIPIENTS="$recipients" "${_enc[@]}" >"$WORKDIR/koito.sops.yaml" <<EOF
KOITO_DEFAULT_USERNAME: "test-user"
KOITO_DEFAULT_PASSWORD: "$(openssl rand -hex 16)"
KOITO_SUBSONIC_PARAMS: "u=test&p=test"
EOF
}
