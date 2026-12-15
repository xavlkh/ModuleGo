#!/usr/bin/env bash
# Runs on the GCE VM (as root). Pulls the built image and restarts the app.
# Usage: deploy.sh <image-ref> <commit-sha>
set -euo pipefail

APP_DIR=/opt/modulego
COMPOSE_FILE="$APP_DIR/docker-compose.gce.yml"
IMAGE="${1:-ghcr.io/xavlkh/modulego:latest}"
COMMIT="${2:-}"

cd "$APP_DIR"
[ -f .env ] || { echo "Missing $APP_DIR/.env (run deploy/gce/startup.sh first)"; exit 1; }
[ -f "$COMPOSE_FILE" ] || { echo "Missing $COMPOSE_FILE"; exit 1; }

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
chmod 600 .env

echo "Pulling $IMAGE"
docker compose -f "$COMPOSE_FILE" pull app

echo "Starting containers"
docker compose -f "$COMPOSE_FILE" up -d --remove-orphans

echo "Waiting for app health check..."
for attempt in $(seq 1 40); do
  # /api/reviews is backed by PostgreSQL, so this catches a missing/broken schema
  # as well as a dead web process.
  if curl -fsS --max-time 5 http://localhost/ > /dev/null \
    && curl -fsS --max-time 5 http://localhost/api/reviews > /dev/null; then
    echo "ModuleGo is healthy."
    docker compose -f "$COMPOSE_FILE" ps
    exit 0
  fi
  sleep 3
done

echo "App did not become healthy in time. Recent logs:"
docker compose -f "$COMPOSE_FILE" logs --tail=80 app || true
docker compose -f "$COMPOSE_FILE" logs --tail=40 postgres || true
exit 1
