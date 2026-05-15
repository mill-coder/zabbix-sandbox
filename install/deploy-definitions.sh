#!/usr/bin/env bash
set -euo pipefail

# ---------------------------------------------------------------------------
# deploy-definitions.sh
#
# Reads JSON definition files from $DEFS_DIR and pushes them to the Zabbix
# API as upserts (create-if-missing, update-if-present). Idempotent.
#
# Layout under $DEFS_DIR:
#   <module>/<resource>/*.json
# Where <module> is one of {server,web,agent,proxy} (mounted by compose) and
# <resource> is one of:
#   hostgroup, mediatype, usergroup, user, host
# Each .json file holds the `params` payload for the corresponding
# Zabbix `<resource>.create` JSON-RPC method.
#
# The deploy order is fixed (host groups -> media types -> user groups
# -> users -> hosts) to satisfy referential dependencies.
# ---------------------------------------------------------------------------

ZBX_API_URL="${ZBX_API_URL:?ZBX_API_URL is required}"
ZBX_ADMIN_USER="${ZBX_ADMIN_USER:-Admin}"
ZBX_ADMIN_PASSWORD="${ZBX_ADMIN_PASSWORD:-zabbix}"
ZBX_ADMIN_NEW_PASSWORD="${ZBX_ADMIN_NEW_PASSWORD:-}"
DEPLOY_DEFINITIONS="${DEPLOY_DEFINITIONS:-true}"
DEFS_DIR="${DEFS_DIR:-/definitions}"
WAIT_TIMEOUT="${WAIT_TIMEOUT:-180}"

log()  { printf '[deploy-definitions] %s\n' "$*"; }
warn() { printf '[deploy-definitions] WARN: %s\n' "$*" >&2; }
die()  { printf '[deploy-definitions] ERROR: %s\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------------------
# Wait for API. Two stages: HTTP responds (apiinfo.version) -> DB-backed call
# succeeds. Without the second stage we race against zabbix-server's initial
# schema import, which the web tier doesn't gate on.
# ---------------------------------------------------------------------------
log "Waiting for Zabbix API at ${ZBX_API_URL} (timeout ${WAIT_TIMEOUT}s)..."
elapsed=0
api_http_ready=false
db_ready=false
while [ "${elapsed}" -lt "${WAIT_TIMEOUT}" ]; do
  resp=$(curl -fsS "${ZBX_API_URL}" -H 'Content-Type: application/json-rpc' \
        --data '{"jsonrpc":"2.0","method":"apiinfo.version","params":{},"id":1}' \
        2>/dev/null || true)
  if echo "${resp}" | jq -e '.result' >/dev/null 2>&1; then
    [ "${api_http_ready}" = "false" ] && log "  Zabbix API HTTP layer up (version=$(echo "${resp}"|jq -r .result))."
    api_http_ready=true
    # Probe a DB-backed call. user.checkAuthentication with a junk token returns
    # a clean error when DB is reachable; if the DB is missing it returns
    # "Error connecting to database".
    db_resp=$(curl -fsS "${ZBX_API_URL}" -H 'Content-Type: application/json-rpc' \
          --data '{"jsonrpc":"2.0","method":"user.checkAuthentication","params":{"sessionid":"probe"},"id":1}' \
          2>/dev/null || true)
    if ! echo "${db_resp}" | jq -e '.error.data | tostring | contains("connecting to database")' >/dev/null 2>&1; then
      log "  Zabbix DB-backed API ready."
      db_ready=true
      break
    fi
  fi
  sleep 3
  elapsed=$((elapsed + 3))
done
[ "${db_ready}" = "true" ] || die "Zabbix API/DB not ready after ${WAIT_TIMEOUT}s"

# ---------------------------------------------------------------------------
# JSON-RPC helper
#   api_call <method> <params-json>  -> emits the `result` field on stdout
# ---------------------------------------------------------------------------
AUTH=""
RPC_ID=0
# api_call <method> <params-json> [quiet]
#   quiet=quiet -> on API error, return non-zero instead of dying (callers
#                  that want to retry, e.g. login fallback).
api_call() {
  local method="$1" params="$2" quiet="${3:-}"
  RPC_ID=$((RPC_ID + 1))
  local req
  if [ -n "${AUTH}" ] && [ "${method}" != "user.login" ] && [ "${method}" != "apiinfo.version" ]; then
    req=$(jq -n --arg m "${method}" --argjson p "${params}" --arg a "${AUTH}" --argjson id "${RPC_ID}" \
      '{jsonrpc:"2.0",method:$m,params:$p,id:$id,auth:$a}')
  else
    req=$(jq -n --arg m "${method}" --argjson p "${params}" --argjson id "${RPC_ID}" \
      '{jsonrpc:"2.0",method:$m,params:$p,id:$id}')
  fi
  local resp
  resp=$(curl -fsS -H 'Content-Type: application/json-rpc' --data "${req}" "${ZBX_API_URL}")
  if echo "${resp}" | jq -e '.error' >/dev/null 2>&1; then
    [ "${quiet}" = "quiet" ] && return 1
    local err
    err=$(echo "${resp}" | jq -c '.error')
    die "API call ${method} failed: ${err} -- request: ${req}"
  fi
  echo "${resp}" | jq '.result'
}

# ---------------------------------------------------------------------------
# Login
# ---------------------------------------------------------------------------
login() {
  local user="$1" password="$2"
  local res
  res=$(api_call user.login "$(jq -n --arg u "${user}" --arg p "${password}" \
        '{username:$u, password:$p}')" quiet) || return 1
  AUTH=$(echo "${res}" | tr -d '"')
  [ -n "${AUTH}" ] && [ "${AUTH}" != "null" ]
}

log "Authenticating as ${ZBX_ADMIN_USER}..."
on_original_password=true
if ! login "${ZBX_ADMIN_USER}" "${ZBX_ADMIN_PASSWORD}"; then
  on_original_password=false
  if [ -n "${ZBX_ADMIN_NEW_PASSWORD}" ] && login "${ZBX_ADMIN_USER}" "${ZBX_ADMIN_NEW_PASSWORD}"; then
    log "Already logged in with rotated password."
  else
    die "Could not authenticate with either current or rotated admin password."
  fi
fi

# ---------------------------------------------------------------------------
# Rotate the default admin password (only when still on the factory default)
# ---------------------------------------------------------------------------
if [ "${on_original_password}" = "true" ] \
   && [ -n "${ZBX_ADMIN_NEW_PASSWORD}" ] \
   && [ "${ZBX_ADMIN_PASSWORD}" != "${ZBX_ADMIN_NEW_PASSWORD}" ]; then
    log "Rotating admin password..."
    admin_id=$(api_call user.get "$(jq -n --arg u "${ZBX_ADMIN_USER}" \
                '{filter:{username:[$u]}, output:["userid"]}')" | jq -r '.[0].userid')
    if [ -n "${admin_id}" ] && [ "${admin_id}" != "null" ]; then
      # Zabbix 7.0 requires the current password when rotating your own.
      api_call user.update "$(jq -n --arg id "${admin_id}" --arg p "${ZBX_ADMIN_NEW_PASSWORD}" --arg cp "${ZBX_ADMIN_PASSWORD}" \
        '{userid:$id, current_passwd:$cp, passwd:$p}')" >/dev/null
      # Re-authenticate with the new password
      AUTH=""
      login "${ZBX_ADMIN_USER}" "${ZBX_ADMIN_NEW_PASSWORD}" || die "Re-login after rotation failed."
      log "Admin password rotated."
    fi
fi

# ---------------------------------------------------------------------------
# Resource upsert
# ---------------------------------------------------------------------------
# Per resource: <method-prefix> <unique-field> <id-field>
declare -A KEY_FIELD=(
  [hostgroup]=name
  [mediatype]=name
  [usergroup]=name
  [user]=username
  [proxy]=name
  [host]=host
)
declare -A ID_FIELD=(
  [hostgroup]=groupid
  [mediatype]=mediatypeid
  [usergroup]=usrgrpid
  [user]=userid
  [proxy]=proxyid
  [host]=hostid
)

# ---------------------------------------------------------------------------
# Reference resolution
#
# Definition files reference other resources by *name* (portable, human-
# readable). Before sending the payload to Zabbix, we replace those names
# with the numeric ids the API expects.
#
# Supported reference fields (stripped from payload after resolution):
#   _usrgrps_names    -> usrgrps:    [{usrgrpid: <id>}, ...]    (user)
#   _role_name        -> roleid:     <id>                       (user)
#   _groups_names     -> groups:     [{groupid: <id>}, ...]     (host)
#   _templates_names  -> templates:  [{templateid: <id>}, ...]  (host)
# ---------------------------------------------------------------------------
resolve_id() {
  local method="$1" name_field="$2" id_field="$3" name="$4"
  local res
  res=$(api_call "${method}" \
    "$(jq -n --arg k "${name_field}" --arg v "${name}" --arg id "${id_field}" \
        '{filter:{($k):[$v]}, output:[$id]}')")
  echo "${res}" | jq -r --arg id "${id_field}" '.[0][$id] // empty'
}

resolve_names_to_ids() {
  local names_json="$1" method="$2" name_field="$3" id_field="$4"
  local out='[]' n id
  while IFS= read -r n; do
    [ -z "${n}" ] && continue
    id=$(resolve_id "${method}" "${name_field}" "${id_field}" "${n}")
    [ -z "${id}" ] && die "Could not resolve ${method} '${n}' (no such ${id_field})"
    out=$(echo "${out}" | jq --arg id "${id}" --arg idf "${id_field}" '. + [{($idf): $id}]')
  done < <(echo "${names_json}" | jq -r '.[]')
  echo "${out}"
}

resolve_payload_refs() {
  local payload="$1" id

  # _usrgrps_names -> usrgrps
  if echo "${payload}" | jq -e 'has("_usrgrps_names")' >/dev/null; then
    local names usrgrps
    names=$(echo "${payload}" | jq -c '._usrgrps_names')
    usrgrps=$(resolve_names_to_ids "${names}" usergroup.get name usrgrpid)
    payload=$(echo "${payload}" | jq --argjson v "${usrgrps}" 'del(._usrgrps_names) | .usrgrps=$v')
  fi

  # _role_name -> roleid
  if echo "${payload}" | jq -e 'has("_role_name")' >/dev/null; then
    local rname rid
    rname=$(echo "${payload}" | jq -r '._role_name')
    rid=$(resolve_id role.get name roleid "${rname}")
    [ -z "${rid}" ] && die "Could not resolve role '${rname}'"
    payload=$(echo "${payload}" | jq --arg v "${rid}" 'del(._role_name) | .roleid=$v')
  fi

  # _groups_names -> groups
  if echo "${payload}" | jq -e 'has("_groups_names")' >/dev/null; then
    local names groups
    names=$(echo "${payload}" | jq -c '._groups_names')
    groups=$(resolve_names_to_ids "${names}" hostgroup.get name groupid)
    payload=$(echo "${payload}" | jq --argjson v "${groups}" 'del(._groups_names) | .groups=$v')
  fi

  # _hostgroup_rights_by_name -> hostgroup_rights (usergroup permissions)
  # Input shape: [{name: "...", permission: 2|3}]
  if echo "${payload}" | jq -e 'has("_hostgroup_rights_by_name")' >/dev/null; then
    local rights='[]' n p id
    while IFS= read -r entry; do
      n=$(echo "${entry}" | jq -r '.name')
      p=$(echo "${entry}" | jq -r '.permission')
      id=$(resolve_id hostgroup.get name groupid "${n}")
      [ -z "${id}" ] && die "Could not resolve hostgroup '${n}'"
      rights=$(echo "${rights}" | jq --arg id "${id}" --arg p "${p}" '. + [{id: $id, permission: ($p|tonumber)}]')
    done < <(echo "${payload}" | jq -c '._hostgroup_rights_by_name[]')
    payload=$(echo "${payload}" | jq --argjson v "${rights}" 'del(._hostgroup_rights_by_name) | .hostgroup_rights=$v')
  fi

  # _templates_names -> templates
  if echo "${payload}" | jq -e 'has("_templates_names")' >/dev/null; then
    local names tpls
    names=$(echo "${payload}" | jq -c '._templates_names')
    tpls=$(resolve_names_to_ids "${names}" template.get host templateid)
    payload=$(echo "${payload}" | jq --argjson v "${tpls}" 'del(._templates_names) | .templates=$v')
  fi

  echo "${payload}"
}

upsert_resource() {
  local resource="$1" file="$2"
  local key_field="${KEY_FIELD[${resource}]}" id_field="${ID_FIELD[${resource}]}"
  local payload key existing existing_id

  payload=$(cat "${file}")
  payload=$(resolve_payload_refs "${payload}")
  key=$(echo "${payload}" | jq -r --arg k "${key_field}" '.[$k] // empty')
  if [ -z "${key}" ]; then
    warn "Skipping ${file} — missing required field '${key_field}'"
    return
  fi

  existing=$(api_call "${resource}.get" \
    "$(jq -n --arg k "${key_field}" --arg v "${key}" --arg id "${id_field}" \
        '{filter:{($k):[$v]}, output:[$id]}')")
  existing_id=$(echo "${existing}" | jq -r --arg id "${id_field}" '.[0][$id] // empty')

  if [ -n "${existing_id}" ]; then
    log "  update ${resource} '${key}' (${id_field}=${existing_id})"
    payload=$(echo "${payload}" | jq --arg id "${existing_id}" --arg idf "${id_field}" '. + {($idf): $id}')
    # host.update treats interfaces as a full replacement and requires existing
    # interfaceids — out of scope for this sandbox. Drop interfaces on update.
    if [ "${resource}" = "host" ]; then
      payload=$(echo "${payload}" | jq 'del(.interfaces)')
    fi
    api_call "${resource}.update" "${payload}" >/dev/null
  else
    log "  create ${resource} '${key}'"
    api_call "${resource}.create" "${payload}" >/dev/null
  fi
}

deploy_resource_type() {
  local resource="$1"
  local found=0
  while IFS= read -r -d '' f; do
    found=1
    upsert_resource "${resource}" "${f}"
  done < <(find "${DEFS_DIR}" -type f -path "*/${resource}/*.json" -print0 2>/dev/null | sort -z)
  [ "${found}" -eq 0 ] && log "  (no ${resource} definitions found)"
  return 0
}

# ---------------------------------------------------------------------------
# Run deployment
# ---------------------------------------------------------------------------
if [ "${DEPLOY_DEFINITIONS}" != "true" ]; then
  log "DEPLOY_DEFINITIONS=${DEPLOY_DEFINITIONS} — skipping definitions deployment."
  exit 0
fi

[ -d "${DEFS_DIR}" ] || die "DEFS_DIR=${DEFS_DIR} does not exist"

# Order matters: dependencies before dependents.
for resource in hostgroup mediatype usergroup user proxy host; do
  log "Deploying ${resource} definitions..."
  deploy_resource_type "${resource}"
done

log "All definitions deployed."
