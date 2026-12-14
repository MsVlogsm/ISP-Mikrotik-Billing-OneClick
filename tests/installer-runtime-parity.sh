#!/usr/bin/env bash
set -Eeuo pipefail

INSTALLER="${1:-../install.sh}"
[[ -f "$INSTALLER" ]] || { echo "Installer not found: $INSTALLER" >&2; exit 1; }

assert_contains() {
  local expected="$1"
  grep -Fq -- "$expected" "$INSTALLER" || {
    printf 'Missing installer requirement: %s\n' "$expected" >&2
    exit 1
  }
}

assert_contains 'PHP_VERSION="8.5"'
assert_contains 'NODE_MAJOR="22"'
assert_contains '--mariadb-server-version="mariadb-10.11"'
assert_contains 'MariaDB 10.11 is required'
assert_contains 'mariadb_repo_setup'
assert_contains 'DOMAIN="${DOMAIN:-}"'
assert_contains 'Primary domain (required):'
assert_contains 'set_env BROADCAST_CONNECTION reverb'
assert_contains 'set_env VITE_REVERB_APP_KEY "$REVERB_APP_KEY"'
assert_contains 'artisan reverb:start --host=127.0.0.1'
assert_contains 'isp-billing-reverb.service'
assert_contains 'certbot certonly --webroot'
assert_contains 'PUBLIC_LISTEN="443 ssl http2"'
assert_contains 'proxy_pass http://127.0.0.1:$REVERB_SERVER_PORT'
assert_contains 'set_env MFS_SMS_TOKEN "$MFS_SMS_TOKEN"'
assert_contains 'set_env SANCTUM_STATEFUL_DOMAINS'
assert_contains 'php artisan migrate --force --seed'
assert_contains 'artisan queue:work'
assert_contains 'artisan schedule:work'
assert_contains 'curl -fsS "http://127.0.0.1:${BILLING_PORT}/up"'
assert_contains 'curl -fsS "http://127.0.0.1:${PORTAL_PORT}/up"'

if grep -Fq 'mfs_webhook_secure_secret_token' "$INSTALLER"; then
  echo "Installer must not retain the example MFS webhook token." >&2
  exit 1
fi

echo "PASS: OneClick runtime configuration matches the Production PHP/Laravel/WebSocket baseline."
