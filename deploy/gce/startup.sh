#!/usr/bin/env bash
# GCE startup script: prepares the always-free e2-micro VM for ModuleGo.
# Safe to run on every boot (idempotent).
set -euo pipefail

LOG=/var/log/modulego-startup.log
exec >>"$LOG" 2>&1
echo "[modulego] startup script $(date -Is)"

# 2 GB swap — e2-micro has only 1 GB RAM
if ! swapon --show | grep -q '/swapfile'; then
  if [ ! -f /swapfile ]; then
    fallocate -l 2G /swapfile || dd if=/dev/zero of=/swapfile bs=1M count=2048 status=none
    chmod 600 /swapfile
  fi
  mkswap /swapfile
  swapon /swapfile
  grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi

# Docker Engine + Compose plugin (Debian 12)
if ! command -v docker >/dev/null 2>&1; then
  export DEBIAN_FRONTEND=noninteractive
  apt-get update
  apt-get install -y ca-certificates curl gnupg
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
  . /etc/os-release
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian ${VERSION_CODENAME} stable" \
    > /etc/apt/sources.list.d/docker.list
  apt-get update
  apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
fi
systemctl enable --now docker

APP_DIR=/opt/modulego
mkdir -p "$APP_DIR"

# Generate .env once with strong random secrets; deploys reuse it.
if [ ! -f "$APP_DIR/.env" ]; then
  FLASK_SECRET="$(head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n')"
  DB_PASSWORD="$(head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n')"
  cat > "$APP_DIR/.env" <<EOF
FLASK_SECRET_KEY=${FLASK_SECRET}
GEMINI_API_KEY=
POSTGRES_USER=modulego
POSTGRES_PASSWORD=${DB_PASSWORD}
POSTGRES_DB=modulego
WEB_CONCURRENCY=1
SESSION_COOKIE_SECURE=true
EOF
  chmod 600 "$APP_DIR/.env"
fi

# Keep logs from filling the 30 GB free disk.
mkdir -p /etc/systemd/journald.conf.d
cat > /etc/systemd/journald.conf.d/size.conf <<'EOF'
[Journal]
SystemMaxUse=500M
EOF
systemctl restart systemd-journald || true

echo "[modulego] startup complete; /opt/modulego is ready"
