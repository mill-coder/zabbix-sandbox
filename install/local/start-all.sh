#!/usr/bin/env bash
set -euo pipefail

# ---------------------------------------------------------------------------
# start-all.sh — Full Zabbix stack: server + web + proxy + 2 agents
# ---------------------------------------------------------------------------

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
INSTALL_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
COMPOSE_FILE="$INSTALL_DIR/compose.yaml"
ENV_FILE="$SCRIPT_DIR/.env"

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
step() { printf '\033[1;32m-->\033[0m %s\n' "$*"; }

log "Starting full Zabbix stack (server + web + proxy + agents)"

set -a
# shellcheck source=.env
source "$ENV_FILE"
set +a

step "Starting containers..."
cd "$INSTALL_DIR"
podman-compose \
    -f "$COMPOSE_FILE" \
    --env-file "$ENV_FILE" \
    --profile web \
    --profile proxy \
    --profile agents \
    up -d 2>&1 | sed 's/^/  /'

log "Full stack ready."
log "  Web UI:        http://localhost:${ZABBIX_WEB_PORT:-8080}"
log "  Default login: ${ZABBIX_ADMIN_USER:-Admin} / ${ZABBIX_ADMIN_NEW_PASSWORD:-${ZABBIX_ADMIN_PASSWORD:-zabbix}}"
log "  Server:        localhost:${ZABBIX_SERVER_PORT:-10051}"
log "  Proxy:         localhost:${ZABBIX_PROXY_PORT:-10061}"
