#!/usr/bin/env bash
set -euo pipefail

# ---------------------------------------------------------------------------
# start-mini.sh — Postgres + Zabbix server only (no web, no agents, no proxy)
# ---------------------------------------------------------------------------

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
INSTALL_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
COMPOSE_FILE="$INSTALL_DIR/compose.yaml"
ENV_FILE="$SCRIPT_DIR/.env"

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
step() { printf '\033[1;32m-->\033[0m %s\n' "$*"; }

log "Starting minimal Zabbix stack (Postgres + zabbix-server)"
log "  Compose file: $COMPOSE_FILE"
log "  Env file:     $ENV_FILE"

set -a
# shellcheck source=.env
source "$ENV_FILE"
set +a

step "Starting containers..."
cd "$INSTALL_DIR"
podman-compose \
    -f "$COMPOSE_FILE" \
    --env-file "$ENV_FILE" \
    up -d 2>&1 | sed 's/^/  /'

log "Minimal stack ready."
log "  Postgres:      localhost:${POSTGRES_PORT:-5432}"
log "  Zabbix server: localhost:${ZABBIX_SERVER_PORT:-10051}"
