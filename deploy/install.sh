#!/usr/bin/env bash
# SevakTV installer for a fresh Ubuntu or Debian VPS.
#
#   curl -fsSL https://raw.githubusercontent.com/patheysevak15-oss/Channels/main/deploy/install.sh | sudo bash -s -- sevaktv.com
#
# The argument is your domain. Leave it out to use the server's IP address
# over plain http (fine for a first test). What it does:
#   - installs Node.js 22, Caddy (web server with automatic https) and git
#   - downloads SevakTV to /opt/sevaktv and runs it as a background service
#   - sets up Caddy for your domain (and www.), with https certificates
#   - opens only ports 22 (SSH), 80 and 443 in the firewall
#   - asks for an access password (recommended; Enter to skip)
# Running it again updates SevakTV and keeps your data and password.
set -euo pipefail

DOMAIN="${1:-}"
REPO="https://github.com/patheysevak15-oss/Channels.git"
APP=/opt/sevaktv
ENV_FILE=/etc/sevaktv.env

say() { printf '\n\033[1;33m==> %s\033[0m\n' "$*"; }
die() { printf '\n\033[1;31mError: %s\033[0m\n' "$*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "Run this as root (put sudo in front)."
command -v apt-get >/dev/null || die "This installer needs Ubuntu or Debian."
if [ -n "$DOMAIN" ] && ! [[ "$DOMAIN" =~ ^[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]]; then
  die "\"$DOMAIN\" doesn't look like a domain. Use e.g. sevaktv.com"
fi
export DEBIAN_FRONTEND=noninteractive

say "Installing system packages"
apt-get update -qq
apt-get install -y -qq curl git ca-certificates gnupg debian-keyring debian-archive-keyring apt-transport-https ufw >/dev/null

if ! command -v node >/dev/null || [ "$(node -p 'process.versions.node.split(".")[0]')" -lt 18 ]; then
  say "Installing Node.js 22"
  curl -fsSL https://deb.nodesource.com/setup_22.x | bash - >/dev/null
  apt-get install -y -qq nodejs >/dev/null
fi

if ! command -v caddy >/dev/null; then
  say "Installing Caddy"
  curl -fsSL https://dl.cloudsmith.io/public/caddy/stable/gpg.key | gpg --dearmor --yes -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
  curl -fsSL https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt > /etc/apt/sources.list.d/caddy-stable.list
  apt-get update -qq
  apt-get install -y -qq caddy >/dev/null
fi

say "Downloading SevakTV"
id sevaktv >/dev/null 2>&1 || useradd --system --home "$APP" --shell /usr/sbin/nologin sevaktv
if [ -d "$APP/.git" ]; then
  # The folder belongs to the sevaktv user, so tell git it's safe to update.
  git -c safe.directory="$APP" -C "$APP" fetch -q --depth 1 origin main
  git -c safe.directory="$APP" -C "$APP" reset -q --hard origin/main   # data/ isn't in git and is kept
else
  git clone -q --depth 1 "$REPO" "$APP"
fi
mkdir -p "$APP/data"
chown -R sevaktv:sevaktv "$APP"
chmod 700 "$APP/data"

if [ ! -f "$ENV_FILE" ]; then
  say "Access password"
  echo "Anyone who knows your address could otherwise use SevakTV."
  PASS=""
  if [ -r /dev/tty ]; then
    read -r -s -p "Choose a password (Enter to skip): " PASS </dev/tty || true
    echo
  fi
  umask 077
  echo "# SevakTV settings. After a change: systemctl restart sevaktv" > "$ENV_FILE"
  if [ -n "$PASS" ]; then
    echo "SEVAK_PASSWORD=$PASS" >> "$ENV_FILE"
    echo "Password set."
  else
    echo "No password. Add one later: echo 'SEVAK_PASSWORD=yourpassword' >> $ENV_FILE && systemctl restart sevaktv"
  fi
  umask 022
fi

say "Starting SevakTV as a service"
cat > /etc/systemd/system/sevaktv.service <<EOF
[Unit]
Description=SevakTV
After=network-online.target
Wants=network-online.target

[Service]
User=sevaktv
WorkingDirectory=$APP
Environment=HOST=127.0.0.1
Environment=PORT=8080
EnvironmentFile=-$ENV_FILE
ExecStart=$(command -v node) $APP/server.js
Restart=always
RestartSec=3
NoNewPrivileges=true
ProtectSystem=full
ProtectHome=true
ReadWritePaths=$APP/data
PrivateTmp=true

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable -q sevaktv
systemctl restart sevaktv

say "Setting up the web server"
if [ -n "$DOMAIN" ]; then
  SITES="$DOMAIN"
  case "$DOMAIN" in www.*) ;; *) SITES="$DOMAIN, www.$DOMAIN" ;; esac
else
  SITES=":80"
fi
cat > /etc/caddy/Caddyfile <<EOF
# SevakTV. Caddy gets https certificates for the domain automatically.
$SITES {
	reverse_proxy 127.0.0.1:8080 {
		# Send video to the viewer as it arrives, without buffering.
		flush_interval -1
	}
}
EOF
caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null 2>&1 || die "The Caddy setup didn't validate. Run: caddy validate --config /etc/caddy/Caddyfile"
systemctl enable -q caddy
systemctl restart caddy

say "Firewall"
ufw allow OpenSSH >/dev/null
ufw allow 80/tcp >/dev/null
ufw allow 443/tcp >/dev/null
ufw --force enable >/dev/null
echo "Open: SSH (22), http (80), https (443)."

sleep 2
if curl -fsS -m 5 http://127.0.0.1:8080/api/status >/dev/null; then
  STATUS="running"
else
  STATUS="NOT answering (see: journalctl -u sevaktv -n 50)"
fi
IP="$(curl -fsS -m 5 https://api.ipify.org 2>/dev/null || hostname -I | awk '{print $1}')"

say "Done. SevakTV is $STATUS."
if [ -n "$DOMAIN" ]; then
  cat <<EOF
Open: https://$DOMAIN

If it doesn't load yet, point your domain at this server:
  A record   $DOMAIN      ->  $IP
  A record   www.$DOMAIN  ->  $IP
Caddy gets the https certificate by itself within a minute of the DNS working.
EOF
else
  echo "Open: http://$IP   (run again with your domain for https: ... | sudo bash -s -- yourdomain.com)"
fi
cat <<EOF

Useful commands:
  Update SevakTV:   run this installer again (data and password are kept)
  See the log:      journalctl -u sevaktv -f
  Restart:          systemctl restart sevaktv
  Settings file:    $ENV_FILE
  Your data:        $APP/data   (back it up: device MACs and subtitle key)
EOF
