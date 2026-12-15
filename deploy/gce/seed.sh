#!/usr/bin/env bash
# Runs on the GCE VM (as root). Copies scraped JSON into the app container
# and upserts it into PostgreSQL.
# Usage: seed.sh /path/to/json-dir
set -euo pipefail

APP_DIR=/opt/modulego
DATA_DIR="${1:?usage: seed.sh /path/to/json-dir}"
COMPOSE=(docker compose -f "$APP_DIR/docker-compose.gce.yml")

cd "$APP_DIR"
APP_ID="$("${COMPOSE[@]}" ps -q app)"
[ -n "$APP_ID" ] || { echo "App container is not running"; exit 1; }

docker cp "$DATA_DIR/." "$APP_ID":/srv/app/static/local-data/data/
"${COMPOSE[@]}" exec -T app python seed_db.py
"${COMPOSE[@]}" restart app
echo "Seed complete."
