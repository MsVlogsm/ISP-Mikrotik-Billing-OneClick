#!/usr/bin/env bash
set -Eeuo pipefail

INSTALLER_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SOURCE_REPO="https://github.com/MsVlogsm/ISP-Mikrotik-Billing.git"
SOURCE_REF="${SOURCE_REF:-main}"
APP_DIR="${APP_DIR:-/var/www/isp-billing}"
APP_USER="${APP_USER:-www-data}"
DOMAIN="${DOMAIN:-}"
BILLING_PORT="${BILLING_PORT:-8081}"
PORTAL_PORT="${PORTAL_PORT:-8082}"
TLS_ENABLED="${TLS_ENABLED:-}"
TLS_EMAIL="${TLS_EMAIL:-}"
REVERB_SERVER_PORT="${REVERB_SERVER_PORT:-8080}"
DB_NAME="${DB_NAME:-isp_billing}"
DB_USER="${DB_USER:-isp_billing}"
PHP_VERSION="8.5"
NODE_MAJOR="22"

log(){ printf '\n[ONE-CLICK] %s\n' "$*"; }
die(){ echo "ERROR: $*" >&2; exit 1; }
trap 'die "Installation failed at line $LINENO. Check the output above."' ERR

[[ $EUID -eq 0 ]] || die "Run as root: sudo bash install.sh"

. /etc/os-release
[[ "${ID:-}" == "ubuntu" ]] || die "Ubuntu LTS is required. Detected: ${PRETTY_NAME:-unknown}"
case "${VERSION_ID:-}" in 22.04|24.04) ;; *) die "Supported Ubuntu versions: 22.04 and 24.04 LTS." ;; esac

[[ "$APP_DIR" == /* && "$APP_DIR" != "/" && "$APP_DIR" != "/var" && "$APP_DIR" != "/var/www" ]] || die "APP_DIR must be a dedicated absolute application directory."
[[ "$DB_NAME" =~ ^[A-Za-z0-9_]{1,64}$ ]] || die "DB_NAME may contain only letters, numbers, and underscores (max 64 characters)."
[[ "$DB_USER" =~ ^[A-Za-z0-9_]{1,32}$ ]] || die "DB_USER may contain only letters, numbers, and underscores (max 32 characters)."
[[ "$APP_USER" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || die "APP_USER must be a valid Linux account name."

valid_port() {
  [[ "$1" =~ ^[0-9]{1,5}$ ]] || return 1
  local port=$((10#$1))
  (( port >= 1024 && port <= 65535 ))
}
valid_port "$BILLING_PORT" || die "BILLING_PORT must be between 1024 and 65535."
valid_port "$PORTAL_PORT" || die "PORTAL_PORT must be between 1024 and 65535."
valid_port "$REVERB_SERVER_PORT" || die "REVERB_SERVER_PORT must be between 1024 and 65535."
BILLING_PORT=$((10#$BILLING_PORT))
PORTAL_PORT=$((10#$PORTAL_PORT))
REVERB_SERVER_PORT=$((10#$REVERB_SERVER_PORT))
(( BILLING_PORT != PORTAL_PORT )) || die "Billing and portal ports must be different."
(( REVERB_SERVER_PORT != BILLING_PORT && REVERB_SERVER_PORT != PORTAL_PORT )) || die "Reverb must use a different port from the local health ports."

valid_domain() {
  local host="$1"
  [[ "$host" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$ ]] &&
    [[ "$host" != *..* && "$host" != *.-* && "$host" != *-.* ]]
}
if [[ -n "$DOMAIN" ]]; then
  valid_domain "$DOMAIN" || die "DOMAIN must be a valid DNS name or IP address."
fi

if [[ "${ONECLICK_SOURCE_READY:-0}" != "1" ]]; then
  log "Preparing application directory from canonical source"
  mkdir -p "$(dirname "$APP_DIR")"
  if [[ -d "$APP_DIR" && -n "$(ls -A "$APP_DIR" 2>/dev/null || true)" ]]; then
    die "$APP_DIR already exists. Set APP_DIR to another path or remove the old deployment first."
  fi
  apt-get update
  apt-get install -y git curl ca-certificates
  git clone --depth 1 --single-branch --branch "$SOURCE_REF" "$SOURCE_REPO" "$APP_DIR"
  SOURCE_COMMIT="$(git -C "$APP_DIR" rev-parse HEAD)"
  log "Checked out canonical source $SOURCE_REPO@$SOURCE_REF ($SOURCE_COMMIT)"
  exec env ONECLICK_SOURCE_READY=1 APP_DIR="$APP_DIR" APP_USER="$APP_USER" DOMAIN="$DOMAIN" BILLING_PORT="$BILLING_PORT" PORTAL_PORT="$PORTAL_PORT" TLS_ENABLED="$TLS_ENABLED" TLS_EMAIL="$TLS_EMAIL" REVERB_SERVER_PORT="$REVERB_SERVER_PORT" DB_NAME="$DB_NAME" DB_USER="$DB_USER" SOURCE_REPO="$SOURCE_REPO" SOURCE_REF="$SOURCE_REF" bash "$INSTALLER_DIR/install.sh"
fi

[[ ! -f "$APP_DIR/.env" ]] || die "An existing .env was found in $APP_DIR. This installer is for fresh installations only; it will not reconfigure an existing deployment."

log "Installing OS packages"
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y software-properties-common ca-certificates curl git unzip nginx supervisor dirmngr apt-transport-https \
  build-essential pkg-config libzip-dev libpng-dev libjpeg-dev libfreetype6-dev libonig-dev libxml2-dev libcurl4-openssl-dev \
  iproute2 iptables ipset snmp logrotate certbot

log "Installing MariaDB 10.11 from the official repository"
MARIADB_REPO_SETUP="/tmp/mariadb_repo_setup"
curl -fsSL https://r.mariadb.com/downloads/mariadb_repo_setup -o "$MARIADB_REPO_SETUP"
printf '%s  %s\n' '8481e29c97100ed53465c0444e35eba044085dd7cea9c20f2484d12e73528d16' "$MARIADB_REPO_SETUP" | sha256sum --check --status || die "MariaDB repository setup script checksum verification failed."
chmod 700 "$MARIADB_REPO_SETUP"
"$MARIADB_REPO_SETUP" --mariadb-server-version="mariadb-10.11"
rm -f "$MARIADB_REPO_SETUP"
apt-get update
apt-get install -y mariadb-server mariadb-client

PHP_BIN="$(command -v php${PHP_VERSION} || true)"
if [[ -z "$PHP_BIN" ]]; then
  log "Adding maintained PHP repository"
  curl -fsSL https://packages.sury.org/php/README.txt | bash
  apt-get install -y php${PHP_VERSION} php${PHP_VERSION}-cli php${PHP_VERSION}-fpm php${PHP_VERSION}-common php${PHP_VERSION}-mysql php${PHP_VERSION}-mbstring php${PHP_VERSION}-xml php${PHP_VERSION}-curl php${PHP_VERSION}-zip php${PHP_VERSION}-gd php${PHP_VERSION}-bcmath php${PHP_VERSION}-intl php${PHP_VERSION}-snmp
  PHP_BIN="$(command -v php${PHP_VERSION})"
else
  apt-get install -y php${PHP_VERSION}-cli php${PHP_VERSION}-fpm php${PHP_VERSION}-common php${PHP_VERSION}-mysql php${PHP_VERSION}-mbstring php${PHP_VERSION}-xml php${PHP_VERSION}-curl php${PHP_VERSION}-zip php${PHP_VERSION}-gd php${PHP_VERSION}-bcmath php${PHP_VERSION}-intl php${PHP_VERSION}-snmp
fi

PHP_VERSION_ACTUAL="$($PHP_BIN -r 'echo PHP_VERSION;')"
update-alternatives --install /usr/bin/php php "$PHP_BIN" 85 >/dev/null
update-alternatives --set php "$PHP_BIN" >/dev/null
php -r 'exit(version_compare(PHP_VERSION, "8.5.0", ">=") ? 0 : 1);' || die "PHP 8.5+ is required; detected $PHP_VERSION_ACTUAL"

log "Installing Composer"
if ! command -v composer >/dev/null 2>&1; then
  curl -fsSL https://getcomposer.org/installer -o /tmp/composer-setup.php
  php /tmp/composer-setup.php --install-dir=/usr/local/bin --filename=composer
  rm -f /tmp/composer-setup.php
fi

log "Installing Node.js ${NODE_MAJOR}.x"
if ! command -v node >/dev/null 2>&1 || [[ "$(node -p 'process.versions.node.split(".")[0]')" -lt "$NODE_MAJOR" ]]; then
  curl -fsSL https://deb.nodesource.com/setup_${NODE_MAJOR}.x | bash -
  apt-get install -y nodejs
fi

log "Enabling services"
systemctl enable --now mariadb nginx "php${PHP_VERSION}-fpm" supervisor
DB_SERVER_VERSION="$(mysql --batch --skip-column-names -e "SELECT SUBSTRING_INDEX(VERSION(), '-', 1)")"
[[ "$DB_SERVER_VERSION" == 10.11.* ]] || die "MariaDB 10.11 is required; detected $DB_SERVER_VERSION"
log "MariaDB server version: $DB_SERVER_VERSION"

# Generate a fixed-length password without a pipe that can SIGPIPE under pipefail.
rand_secret(){ "$PHP_BIN" -r 'echo bin2hex(random_bytes(24));'; }
DB_PASSWORD="$(rand_secret)"
REVERB_APP_ID="$("$PHP_BIN" -r 'echo random_int(100000, 999999);')"
REVERB_APP_KEY="$(rand_secret)"
REVERB_APP_SECRET="$(rand_secret)"
MFS_SMS_TOKEN="$(rand_secret)"

read -r -p "Company / application name [X-Link LTD]: " APP_NAME_INPUT || true
APP_NAME_INPUT="${APP_NAME_INPUT:-X-Link LTD}"
read -r -p "Primary domain (required): " DOMAIN_INPUT || true
DOMAIN_INPUT="${DOMAIN_INPUT:-$DOMAIN}"
[[ -n "$DOMAIN_INPUT" ]] || die "A domain name or server hostname is required."
valid_domain "$DOMAIN_INPUT" || die "Enter a valid domain name or IP address (letters, numbers, dots, and hyphens only)."
DOMAIN="$DOMAIN_INPUT"

if [[ -z "$TLS_ENABLED" ]]; then
  read -r -p "Enable HTTPS with Let's Encrypt? [Y/n]: " TLS_CHOICE || true
  TLS_CHOICE="${TLS_CHOICE:-Y}"
  case "$TLS_CHOICE" in
    [Yy]|[Yy][Ee][Ss]) TLS_ENABLED=1 ;;
    [Nn]|[Nn][Oo]) TLS_ENABLED=0 ;;
    *) die "Choose Y or N for HTTPS." ;;
  esac
fi
[[ "$TLS_ENABLED" == "0" || "$TLS_ENABLED" == "1" ]] || die "TLS_ENABLED must be 1 (HTTPS) or 0 (HTTP)."
if [[ "$TLS_ENABLED" == "1" ]]; then
  if [[ -z "$TLS_EMAIL" ]]; then
    read -r -p "Let's Encrypt email address: " TLS_EMAIL || true
  fi
  "$PHP_BIN" -r 'exit(filter_var($argv[1], FILTER_VALIDATE_EMAIL) ? 0 : 1);' "$TLS_EMAIL" || die "A valid email address is required for HTTPS certificate registration."
fi

LIVEKIT_URL_INPUT=""
LIVEKIT_API_KEY_INPUT=""
LIVEKIT_API_SECRET_INPUT=""
read -r -p "LiveKit WebSocket URL (leave blank to configure voice later): " LIVEKIT_URL_INPUT || true
if [[ -n "$LIVEKIT_URL_INPUT" ]]; then
  [[ "$LIVEKIT_URL_INPUT" == wss://* ]] || die "LiveKit URL must start with wss://."
  read -r -p "LiveKit API key: " LIVEKIT_API_KEY_INPUT || true
  read -r -s -p "LiveKit API secret: " LIVEKIT_API_SECRET_INPUT; echo
  [[ -n "$LIVEKIT_API_KEY_INPUT" && -n "$LIVEKIT_API_SECRET_INPUT" ]] || die "LiveKit API key and secret are both required when a LiveKit URL is provided."
fi

FIREBASE_SERVICE_ACCOUNT_FILE=""
read -r -p "Firebase service-account JSON path (optional, for push notifications): " FIREBASE_SERVICE_ACCOUNT_FILE || true
if [[ -n "$FIREBASE_SERVICE_ACCOUNT_FILE" ]]; then
  [[ -f "$FIREBASE_SERVICE_ACCOUNT_FILE" ]] || die "Firebase service-account JSON file was not found."
  FIREBASE_SERVICE_ACCOUNT_FILE="$(realpath -- "$FIREBASE_SERVICE_ACCOUNT_FILE")"
fi

read -r -p "Super Admin name [X-Link Super Admin]: " ADMIN_NAME || true
ADMIN_NAME="${ADMIN_NAME:-X-Link Super Admin}"
read -r -p "Super Admin email [admin@example.com]: " ADMIN_EMAIL || true
ADMIN_EMAIL="${ADMIN_EMAIL:-admin@example.com}"
"$PHP_BIN" -r 'exit(filter_var($argv[1], FILTER_VALIDATE_EMAIL) ? 0 : 1);' "$ADMIN_EMAIL" || die "Enter a valid Super Admin email address."
read -r -s -p "Super Admin password (min 12 chars): " ADMIN_PASSWORD; echo
[[ ${#ADMIN_PASSWORD} -ge 12 ]] || die "Admin password must be at least 12 characters."

log "Checking that the database and dedicated user are new"
DB_EXISTS="$(mysql --batch --skip-column-names -e "SELECT COUNT(*) FROM information_schema.SCHEMATA WHERE SCHEMA_NAME='${DB_NAME}'")"
[[ "$DB_EXISTS" == "0" ]] || die "Database ${DB_NAME} already exists. Choose a new DB_NAME to protect existing data."
DB_USER_EXISTS="$(mysql --batch --skip-column-names -e "SELECT COUNT(*) FROM mysql.user WHERE User='${DB_USER}' AND Host='127.0.0.1'")"
[[ "$DB_USER_EXISTS" == "0" ]] || die "Database user ${DB_USER}@127.0.0.1 already exists. Choose a new DB_USER."

log "Creating database and dedicated database user"
mysql <<SQL
CREATE DATABASE IF NOT EXISTS \`${DB_NAME}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS '${DB_USER}'@'127.0.0.1' IDENTIFIED BY '${DB_PASSWORD}';
ALTER USER '${DB_USER}'@'127.0.0.1' IDENTIFIED BY '${DB_PASSWORD}';
GRANT ALL PRIVILEGES ON \`${DB_NAME}\`.* TO '${DB_USER}'@'127.0.0.1';
FLUSH PRIVILEGES;
SQL

log "Preparing application"
cd "$APP_DIR"
chown -R root:root "$APP_DIR"
chmod +x artisan

if [[ ! -f .env ]]; then cp .env.example .env; fi

set_env(){
  local key="$1" value="$2"
  value="${value//\/\\}"
  value="${value//&/\&}"
  value="${value//|/\|}"
  if grep -qE "^${key}=" .env; then
    sed -i "s|^${key}=.*|${key}=${value}|" .env
  else
    printf '\n%s=%s\n' "$key" "$value" >> .env
  fi
}

set_env_quoted(){
  local key="$1" raw="$2" quoted
  quoted="$("$PHP_BIN" -r '$v=$argv[1]; $v=str_replace("\\", "\\\\", $v); $v=str_replace("\"", "\\\"", $v); $v=str_replace(["\r", "\n"], ["\\r", "\\n"], $v); echo "\"{$v}\"";' "$raw")"
  set_env "$key" "$quoted"
}

set_env_quoted APP_NAME "$APP_NAME_INPUT"
set_env APP_ENV production
set_env APP_DEBUG false
if [[ "$TLS_ENABLED" == "1" ]]; then
  PUBLIC_SCHEME=https
  PUBLIC_WS_SCHEME=wss
  PUBLIC_PORT=443
else
  PUBLIC_SCHEME=http
  PUBLIC_WS_SCHEME=ws
  PUBLIC_PORT=80
fi
set_env APP_URL "${PUBLIC_SCHEME}://${DOMAIN}"
set_env APP_TIMEZONE Asia/Dhaka
set_env DB_CONNECTION mysql
set_env DB_HOST 127.0.0.1
set_env DB_PORT 3306
set_env DB_DATABASE "$DB_NAME"
set_env DB_USERNAME "$DB_USER"
set_env DB_PASSWORD "$DB_PASSWORD"
set_env SESSION_DRIVER database
set_env SESSION_DOMAIN ".${DOMAIN}"
set_env SESSION_COOKIE billing_session
set_env QUEUE_CONNECTION database
set_env BROADCAST_CONNECTION reverb
set_env REVERB_APP_ID "$REVERB_APP_ID"
set_env REVERB_APP_KEY "$REVERB_APP_KEY"
set_env REVERB_APP_SECRET "$REVERB_APP_SECRET"
set_env REVERB_HOST "$DOMAIN"
set_env REVERB_PORT "$PUBLIC_PORT"
set_env REVERB_SCHEME "$PUBLIC_SCHEME"
set_env REVERB_SERVER_HOST 127.0.0.1
set_env REVERB_SERVER_PORT "$REVERB_SERVER_PORT"
set_env REVERB_ALLOWED_ORIGINS "$DOMAIN,portal.$DOMAIN"
set_env VITE_REVERB_APP_KEY "$REVERB_APP_KEY"
set_env VITE_REVERB_HOST "$DOMAIN"
set_env VITE_REVERB_PORT "$PUBLIC_PORT"
set_env VITE_REVERB_SCHEME "$PUBLIC_SCHEME"
set_env MFS_SMS_TOKEN "$MFS_SMS_TOKEN"
set_env_quoted LIVEKIT_URL "$LIVEKIT_URL_INPUT"
set_env_quoted LIVEKIT_API_KEY "$LIVEKIT_API_KEY_INPUT"
set_env_quoted LIVEKIT_API_SECRET "$LIVEKIT_API_SECRET_INPUT"
if [[ -n "$FIREBASE_SERVICE_ACCOUNT_FILE" ]]; then
  FIREBASE_PROJECT_ID="$("$PHP_BIN" -r '$d=json_decode(file_get_contents($argv[1]),true,512,JSON_THROW_ON_ERROR); echo $d["project_id"] ?? "";' "$FIREBASE_SERVICE_ACCOUNT_FILE")"
  FIREBASE_CLIENT_EMAIL="$("$PHP_BIN" -r '$d=json_decode(file_get_contents($argv[1]),true,512,JSON_THROW_ON_ERROR); echo $d["client_email"] ?? "";' "$FIREBASE_SERVICE_ACCOUNT_FILE")"
  FIREBASE_PRIVATE_KEY="$("$PHP_BIN" -r '$d=json_decode(file_get_contents($argv[1]),true,512,JSON_THROW_ON_ERROR); echo $d["private_key"] ?? "";' "$FIREBASE_SERVICE_ACCOUNT_FILE")"
  [[ -n "$FIREBASE_PROJECT_ID" && -n "$FIREBASE_CLIENT_EMAIL" && -n "$FIREBASE_PRIVATE_KEY" ]] || die "Firebase service-account JSON is missing project_id, client_email, or private_key."
  set_env FIREBASE_PROJECT_ID "$FIREBASE_PROJECT_ID"
  set_env_quoted FIREBASE_CLIENT_EMAIL "$FIREBASE_CLIENT_EMAIL"
  set_env_quoted FIREBASE_PRIVATE_KEY "$FIREBASE_PRIVATE_KEY"
fi
set_env_quoted SUPER_ADMIN_NAME "$ADMIN_NAME"
set_env SUPER_ADMIN_EMAIL "$ADMIN_EMAIL"
set_env_quoted SUPER_ADMIN_PASSWORD "$ADMIN_PASSWORD"
set_env SANCTUM_STATEFUL_DOMAINS "${DOMAIN},portal.${DOMAIN},${DOMAIN}:${BILLING_PORT},${DOMAIN}:${PORTAL_PORT},localhost,127.0.0.1"
set_env TRUSTED_PROXIES "127.0.0.1"
chown root:"$APP_USER" .env
chmod 640 .env

log "Installing frontend dependencies and building assets"
npm ci --no-audit --no-fund
npm run build

log "Installing PHP dependencies"
COMPOSER_ALLOW_SUPERUSER=1 composer install --no-dev --optimize-autoloader --no-interaction
COMPOSER_ALLOW_SUPERUSER=1 composer check-platform-reqs --no-dev

log "Generating application key"
php artisan key:generate --force --no-interaction

log "Preparing storage and database"
php artisan storage:link || true
php artisan migrate --force --seed
php artisan optimize:clear
php artisan config:cache
php artisan route:cache
php artisan view:cache

# Laravel exposes /up only when health routing is registered. Fail closed if the app cannot boot.
php artisan about >/dev/null

log "Setting runtime permissions"
chown -R "$APP_USER":"$APP_USER" storage bootstrap/cache
chmod -R ug+rwX storage bootstrap/cache

log "Configuring production Nginx virtual host"
mkdir -p /var/www/letsencrypt/.well-known/acme-challenge
cat > /etc/nginx/conf.d/isp-billing-websocket-map.conf <<'MAP'
map $http_upgrade $connection_upgrade {
    default upgrade;
    '' close;
}
MAP

if [[ "$TLS_ENABLED" == "1" ]]; then
  cat > /etc/nginx/sites-available/isp-billing <<NGINX
server {
    listen 80;
    server_name $DOMAIN;
    location ^~ /.well-known/acme-challenge/ {
        root /var/www/letsencrypt;
        try_files \$uri =404;
    }
    location / { return 404; }
}
NGINX
  ln -sfn /etc/nginx/sites-available/isp-billing /etc/nginx/sites-enabled/isp-billing
  rm -f /etc/nginx/sites-enabled/default
  nginx -t
  systemctl reload nginx
  certbot certonly --webroot --webroot-path /var/www/letsencrypt --domain "$DOMAIN" --email "$TLS_EMAIL" --agree-tos --non-interactive --keep-until-expiring
  install -d -m 755 /etc/letsencrypt/renewal-hooks/deploy
  cat > /etc/letsencrypt/renewal-hooks/deploy/reload-nginx <<'HOOK'
#!/usr/bin/env bash
systemctl reload nginx
HOOK
  chmod 755 /etc/letsencrypt/renewal-hooks/deploy/reload-nginx
  systemctl enable --now certbot.timer
fi

if [[ "$TLS_ENABLED" == "1" ]]; then
  cat > /etc/nginx/sites-available/isp-billing <<NGINX
server {
    listen 80;
    server_name $DOMAIN;
    location ^~ /.well-known/acme-challenge/ {
        root /var/www/letsencrypt;
        try_files \$uri =404;
    }
    location / { return 301 https://\$host\$request_uri; }
}
NGINX
  PUBLIC_LISTEN="443 ssl http2"
  SSL_CONFIG="ssl_certificate /etc/letsencrypt/live/$DOMAIN/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/$DOMAIN/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;"
else
  PUBLIC_LISTEN="80"
  SSL_CONFIG=""
  : > /etc/nginx/sites-available/isp-billing
fi

cat >> /etc/nginx/sites-available/isp-billing <<NGINX
server {
    listen $PUBLIC_LISTEN;
    server_name $DOMAIN;
    root $APP_DIR/public;
    index index.php;
    client_max_body_size 50M;
    $SSL_CONFIG
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header X-Content-Type-Options "nosniff" always;
    location / { try_files \$uri \$uri/ /index.php?\$query_string; }
    location ^~ /app/ {
        proxy_pass http://127.0.0.1:$REVERB_SERVER_PORT;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \$connection_upgrade;
        proxy_set_header Host \$host;
        proxy_read_timeout 65s;
    }
    location ^~ /apps/ {
        proxy_pass http://127.0.0.1:$REVERB_SERVER_PORT;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \$connection_upgrade;
        proxy_set_header Host \$host;
        proxy_read_timeout 65s;
    }
    location ~ ^/index\.php(/|$) {
        include snippets/fastcgi-php.conf;
        fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name;
        fastcgi_param HTTPS \$https if_not_empty;
        fastcgi_param HTTP_X_FORWARDED_PROTO \$scheme;
        fastcgi_pass unix:/run/php/php$PHP_VERSION-fpm.sock;
    }
    location ~ \.php$ { return 404; }
    location ~ /\.(?!well-known).* { deny all; }
}
server {
    listen 127.0.0.1:$BILLING_PORT;
    server_name $DOMAIN;
    root $APP_DIR/public;
    index index.php;
    location / { try_files \$uri \$uri/ /index.php?\$query_string; }
    location ~ ^/index\.php(/|$) {
        include snippets/fastcgi-php.conf;
        fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name;
        fastcgi_pass unix:/run/php/php$PHP_VERSION-fpm.sock;
    }
    location ~ \.php$ { return 404; }
}
server {
    listen 127.0.0.1:$PORTAL_PORT;
    server_name $DOMAIN;
    root $APP_DIR/public;
    index index.php;
    location / { try_files \$uri \$uri/ /index.php?\$query_string; }
    location ~ ^/index\.php(/|$) {
        include snippets/fastcgi-php.conf;
        fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name;
        fastcgi_pass unix:/run/php/php$PHP_VERSION-fpm.sock;
    }
    location ~ \.php$ { return 404; }
}
NGINX
ln -sfn /etc/nginx/sites-available/isp-billing /etc/nginx/sites-enabled/isp-billing
rm -f /etc/nginx/sites-enabled/default
nginx -t
systemctl reload nginx

log "Configuring queue worker"
cat > /etc/systemd/system/isp-billing-worker.service <<SERVICE
[Unit]
Description=ISP Billing Laravel Queue Worker
After=network.target mariadb.service

[Service]
Type=simple
User=www-data
Group=www-data
WorkingDirectory=${APP_DIR}
ExecStart=/usr/bin/php${PHP_VERSION} artisan queue:work --sleep=3 --tries=3 --timeout=120
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
SERVICE

log "Configuring Laravel scheduler"
cat > /etc/systemd/system/isp-billing-scheduler.service <<SERVICE
[Unit]
Description=ISP Billing Laravel Scheduler
After=network.target mariadb.service

[Service]
Type=simple
User=www-data
Group=www-data
WorkingDirectory=${APP_DIR}
ExecStart=/usr/bin/php${PHP_VERSION} artisan schedule:work
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
SERVICE

log "Configuring Laravel Reverb"
cat > /etc/systemd/system/isp-billing-reverb.service <<SERVICE
[Unit]
Description=ISP Billing Laravel Reverb WebSocket Server
After=network.target mariadb.service nginx.service

[Service]
Type=simple
User=www-data
Group=www-data
WorkingDirectory=${APP_DIR}
ExecStart=/usr/bin/php${PHP_VERSION} artisan reverb:start --host=127.0.0.1 --port=${REVERB_SERVER_PORT}
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
SERVICE

systemctl daemon-reload
systemctl enable --now isp-billing-worker.service isp-billing-scheduler.service isp-billing-reverb.service

log "Running health checks"
systemctl is-active --quiet mariadb || die "MariaDB is not active"
systemctl is-active --quiet nginx || die "Nginx is not active"
systemctl is-active --quiet "php${PHP_VERSION}-fpm" || die "PHP-FPM is not active"
systemctl is-active --quiet isp-billing-worker.service || die "Queue worker is not active"
systemctl is-active --quiet isp-billing-scheduler.service || die "Scheduler is not active"
systemctl is-active --quiet isp-billing-reverb.service || die "Reverb WebSocket service is not active"
curl -fsS "http://127.0.0.1:${BILLING_PORT}/up" >/dev/null || die "Billing health endpoint failed"
curl -fsS "http://127.0.0.1:${PORTAL_PORT}/up" >/dev/null || die "Portal health endpoint failed"

cat > /root/isp-billing-install-summary.txt <<SUMMARY
ISP Billing One-Click Installation
===================================
App directory: ${APP_DIR}
Domain: ${DOMAIN}
Billing URL: ${PUBLIC_SCHEME}://${DOMAIN}
Client Portal URL: ${PUBLIC_SCHEME}://${DOMAIN}
Local health ports: 127.0.0.1:${BILLING_PORT}, 127.0.0.1:${PORTAL_PORT}
HTTPS: ${TLS_ENABLED}
Reverb WebSocket: ${PUBLIC_WS_SCHEME}://${DOMAIN}/app
LiveKit: ${LIVEKIT_URL_INPUT:-not configured}
Database: ${DB_NAME}
Database user: ${DB_USER}
Database password: ${DB_PASSWORD}
Super Admin email: ${ADMIN_EMAIL}

Production safety:
- This installer configures the application server only.
- It does not provision MikroTik/OLT devices, change customer network configuration, or reboot network equipment.
- Router/device credentials remain application configuration and are not generated by this installer.
- Reverb WebSocket service is enabled and reverse-proxied through the public Nginx virtual host.
- LiveKit and Firebase push are enabled only when their provider credentials are supplied during installation.
SUMMARY
chmod 600 /root/isp-billing-install-summary.txt

log "INSTALLATION COMPLETE"
echo "Billing: http://${DOMAIN}:${BILLING_PORT}"
echo "Portal : http://${DOMAIN}:${PORTAL_PORT}"
echo "Credentials saved to /root/isp-billing-install-summary.txt"
