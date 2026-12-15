#!/usr/bin/env bash
# Runs on the GCE VM (as root). Pulls the built image and restarts the app.
# Usage: deploy.sh <image-ref> <commit-sha>
set -euo pipefail

APP_DIR=/opt/modulego
COMPOSE_FILE="$APP_DIR/docker-compose.gce.yml"
CADDYFILE="$APP_DIR/Caddyfile"
MONITORING_DIR="$APP_DIR/monitoring"
IMAGE="${1:-ghcr.io/xavlkh/modulego:latest}"
COMMIT="${2:-}"

cd "$APP_DIR"
[ -f .env ] || { echo "Missing $APP_DIR/.env (run deploy/gce/startup.sh first)"; exit 1; }
[ -f "$COMPOSE_FILE" ] || { echo "Missing $COMPOSE_FILE"; exit 1; }
[ -f "$CADDYFILE" ] || { echo "Missing $CADDYFILE"; exit 1; }
[ -d "$MONITORING_DIR" ] || { echo "Missing $MONITORING_DIR"; exit 1; }

set_env() {
  local key="$1" value="$2"
  if grep -q "^${key}=" .env; then
    sed -i "s|^${key}=.*|${key}=${value}|" .env
  else
    printf '%s=%s\n' "$key" "$value" >> .env
  fi
}

# Persist so a VM reboot brings back the exact same image.
set_env GHCR_IMAGE "$IMAGE"
set_env COMMIT_HASH "$COMMIT"
set_env SESSION_COOKIE_SECURE true
chmod 600 .env

echo "Pulling $IMAGE"
docker compose -f "$COMPOSE_FILE" pull app caddy

echo "Starting containers"
docker compose -f "$COMPOSE_FILE" up -d --remove-orphans

# Route to local Caddy and validate the public certificate/hostnames; --resolve
# avoids relying on hairpin NAT. /api/reviews is backed by PostgreSQL, so this
# catches a missing/broken schema as well as a dead web process.
check_app() {
  curl -fsS --max-time 5 --resolve mg.xavlee.com:443:127.0.0.1 https://mg.xavlee.com/ > /dev/null \
    && curl -fsS --max-time 5 --resolve mg.xavlee.com:443:127.0.0.1 https://mg.xavlee.com/api/reviews > /dev/null
}

check_grafana() {
  curl -fsS --max-time 5 --resolve status.mg.xavlee.com:443:127.0.0.1 https://status.mg.xavlee.com/api/health > /dev/null
}

wait_healthy() {
  local label="$1" attempts="$2" check="$3"
  echo "Waiting for $label..."
  for attempt in $(seq 1 "$attempts"); do
    if $check; then
      echo "$label is healthy."
      return 0
    fi
    sleep 3
  done
  echo "$label did not become healthy in time."
  return 1
}

if ! wait_healthy "ModuleGo" 60 check_app; then
  echo "Recent logs:"
  docker compose -f "$COMPOSE_FILE" logs --tail=60 caddy || true
  docker compose -f "$COMPOSE_FILE" logs --tail=80 app || true
  docker compose -f "$COMPOSE_FILE" logs --tail=40 postgres || true
  exit 1
fi

# Grafana's first boot runs SQLite migrations; on the shared-core e2-micro that
# can take several minutes, so allow a much longer window than for the app.
if ! wait_healthy "Grafana" 240 check_grafana; then
  echo "Recent logs:"
  docker compose -f "$COMPOSE_FILE" logs --tail=60 caddy || true
  docker compose -f "$COMPOSE_FILE" logs --tail=60 grafana || true
  docker compose -f "$COMPOSE_FILE" logs --tail=40 prometheus || true
  exit 1
fi

docker compose -f "$COMPOSE_FILE" ps
exit 0
