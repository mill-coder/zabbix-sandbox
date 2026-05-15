#!/usr/bin/env bash
set -euo pipefail

# ---------------------------------------------------------------------------
# prune.sh — Stop and remove all Zabbix sandbox containers and volumes
# ---------------------------------------------------------------------------

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
INSTALL_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
COMPOSE_FILE="$INSTALL_DIR/compose.yaml"
ENV_FILE="$SCRIPT_DIR/.env"

log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }

log "Pruning Zabbix sandbox (all profiles)..."
cd "$INSTALL_DIR"
podman-compose \
    -f "$COMPOSE_FILE" \
    --env-file "$ENV_FILE" \
    --profile web \
    --profile proxy \
    --profile agents \
    down -v --remove-orphans 2>&1 | sed 's/^/  /'

log "Prune complete."
