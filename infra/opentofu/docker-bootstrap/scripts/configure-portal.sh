#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────
# Configure a portal database for the lab, as the portal admin, through the
# portal API. Run by null_resource.portal_configure (portal.tf) on the Docker
# host after the agent bootstrap and the tool-server configuration.
# Idempotent: every object is found by name and created or updated.
#
#   1. LLM service account (llm-llamacpp, no credentials), enabled
#   2. ServiceNow service account (basic-auth), enabled; username/password
#      stored in the portal's encrypted credential store (ADR-015)
#   3. Agent: assign both accounts and the assignment group (the agent's API
#      keys follow: AgentRepository.UpdateAsync updates their allowed accounts)
#   4. AD service account (windows-ad, traditional), password stored the same
#      way, and capability mappings tool server -> AD account (the tool server's
#      ad-credentials fetch needs one)                 [if ad_enabled]
#   5. Connectivity tests: LLM (waits for the model to load), ServiceNow, AD;
#      and the assignment group must exist in ServiceNow (exact name)
#   6. Restart the agent so it reloads its configuration
#
# Fails (non-zero) if the LLM or ServiceNow test fails or the group is
# missing. The AD test is
# reported only: it needs DC01 LDAPS, which this bootstrap does not manage.
#
# Usage: configure-portal.sh WORK_DIR   (WORK_DIR holds config.json, mode 700)
# ─────────────────────────────────────────────────────────────────
set -euo pipefail

WORK_DIR="${1:?usage: configure-portal.sh WORK_DIR}"
trap 'rm -rf "$WORK_DIR"' EXIT
# shellcheck source=portal-common.sh
source "$(dirname "$0")/portal-common.sh"

AGENT_NAME="$(cfg agent_name)"
LLM_ACCOUNT="$(cfg llm_account_name)"
SNOW_ACCOUNT="$(cfg servicenow_account_name)"
AD_ENABLED="$(jq -r '.ad_enabled' "$CONFIG")"
AD_ACCOUNT="$(cfg ad_account_name)"
TOOLSERVER_NAME="$(cfg toolserver_name)"

log "═══════════════════════════════════════════════════════════════"
log "  Praxova portal configuration"
log "  Agent    : ${AGENT_NAME} (group: $(cfg assignment_group))"
log "  Accounts : ${LLM_ACCOUNT}, ${SNOW_ACCOUNT}$([[ "$AD_ENABLED" == "true" ]] && echo ", ${AD_ACCOUNT} -> ${TOOLSERVER_NAME}")"
log "═══════════════════════════════════════════════════════════════"

portal_wait 30
portal_login '.portal_admin_password' ||
  die "Login as '$(cfg portal_admin_user)' failed; null_resource.portal_admin_password should have set portal_admin_password"
log "Authenticated as '$(cfg portal_admin_user)'"

# ── Helpers ──────────────────────────────────────────────────────

# account_info NAME — "ID PROVIDER/TYPE" of the service account called NAME, or empty
account_info() {
  local code
  code=$(api GET /api/v1/service-accounts/)
  [[ "$code" == "200" ]] || die "Listing service accounts failed (HTTP ${code}): $(api_error)"
  jq -r --arg n "$1" '.[] | select(.name == $n) | "\(.id) \(.provider)/\(.account_type)"' "$RESP" | head -n1
}

# ensure_account NAME PROVIDER ACCOUNT_TYPE STORAGE CONFIG_JQ
# Creates or updates the account (enabled). CONFIG_JQ builds its configuration
# object from CONFIG. STORAGE: 0 = none, 1 = database. Prints the id.
ensure_account() {
  local name=$1 provider=$2 type=$3 storage=$4 config_jq=$5 info id code
  info=$(account_info "$name")
  id=${info%% *}
  if [[ -z "$info" ]]; then
    code=$(api POST /api/v1/service-accounts/ \
      "{name: \$n, display_name: \$n, provider: \$p, account_type: \$t,
        configuration: (${config_jq} | tojson), credential_storage: (\$s | tonumber)}" \
      --arg n "$name" --arg p "$provider" --arg t "$type" --arg s "$storage")
    [[ "$code" == "201" ]] || die "Creating service account '${name}' failed (HTTP ${code}): $(api_error)"
    id=$(jq -r '.id' "$RESP")
    log "  Created service account '${name}' (${provider}/${type})"
  else
    # Provider and account type cannot be changed through the API
    [[ "${info#* }" == "${provider}/${type}" ]] ||
      die "Service account '${name}' exists as ${info#* }, expected ${provider}/${type}; delete or rename it in the portal"
    code=$(api PUT "/api/v1/service-accounts/${id}" \
      "{configuration: (${config_jq} | tojson), credential_storage: (\$s | tonumber), is_enabled: true}" \
      --arg s "$storage")
    [[ "$code" == "200" ]] || die "Updating service account '${name}' failed (HTTP ${code}): $(api_error)"
    log "  Updated service account '${name}' (enabled)"
  fi
  echo "$id"
}

# store_credentials ID NAME CREDENTIALS_JQ — encrypted in the portal database
store_credentials() {
  local code
  code=$(api PUT "/api/v1/service-accounts/$1/credentials" "{credentials: ($3)}")
  [[ "$code" == "200" ]] || die "Storing credentials for '$2' failed (HTTP ${code}): $(api_error)"
  log "  Stored credentials for '$2' in the portal's encrypted store"
}

# test_account ID NAME — prints the lower-case status; logs the message
test_account() {
  local code status
  code=$(api POST "/api/v1/service-accounts/$1/test-connectivity")
  if [[ "$code" != "200" ]]; then
    log "  Test for '$2' failed to run (HTTP ${code}): $(api_error)"
    echo "error"
    return
  fi
  status=$(jq -r '.status | ascii_downcase' "$RESP")
  log "  Test '$2': ${status} — $(jq -r '.message' "$RESP")"
  echo "$status"
}

# ── 1. LLM service account ───────────────────────────────────────
log "LLM service account '${LLM_ACCOUNT}'"
LLM_ID=$(ensure_account "$LLM_ACCOUNT" llm-llamacpp local 0 \
  '{base_url: .llm_base_url, model: .llm_model, temperature: "0.1"}')

# ── 2. ServiceNow service account ────────────────────────────────
log "ServiceNow service account '${SNOW_ACCOUNT}'"
SNOW_ID=$(ensure_account "$SNOW_ACCOUNT" servicenow basic-auth 1 \
  '{InstanceUrl: .servicenow_instance_url, Username: .servicenow_username}')
store_credentials "$SNOW_ID" "$SNOW_ACCOUNT" \
  '{username: .servicenow_username, password: .servicenow_password}'

# ── 3. Agent assignment ──────────────────────────────────────────
log "Agent '${AGENT_NAME}'"
code=$(api GET "/api/agents/name/${AGENT_NAME}")
[[ "$code" == "200" ]] || die "Agent '${AGENT_NAME}' not found (HTTP ${code}); null_resource.docker_bootstrap creates it"
AGENT_ID=$(jq -r '.id' "$RESP")
# PUT always sets workflow_definition_id, so send the current one back
WORKFLOW_ID=$(jq -r '.workflow_definition_id // empty' "$RESP")
code=$(api PUT "/api/agents/${AGENT_ID}" \
  '{llm_service_account_id: $llm, servicenow_account_id: $snow, assignment_group: .assignment_group,
    workflow_definition_id: (if $wf == "" then null else $wf end), is_enabled: true}' \
  --arg llm "$LLM_ID" --arg snow "$SNOW_ID" --arg wf "$WORKFLOW_ID")
[[ "$code" == "200" ]] || die "Updating agent '${AGENT_NAME}' failed (HTTP ${code}): $(api_error)"
log "  Assigned '${LLM_ACCOUNT}', '${SNOW_ACCOUNT}' and group '$(cfg assignment_group)' (agent keys follow)"
[[ -n "$WORKFLOW_ID" ]] || log "  WARNING: the agent has no workflow assigned (Agents → Edit in the portal)"

# ── 4. AD service account and capability mappings ────────────────
AD_ID=""
if [[ "$AD_ENABLED" == "true" ]]; then
  log "AD service account '${AD_ACCOUNT}'"
  AD_ID=$(ensure_account "$AD_ACCOUNT" windows-ad traditional 1 \
    '{Domain: .ad_domain, SamAccountName: .ad_account_name}')
  store_credentials "$AD_ID" "$AD_ACCOUNT" '{username: .ad_account_name, password: .ad_password}'

  log "Capability mappings on tool server '${TOOLSERVER_NAME}'"
  code=$(api GET "/api/tool-servers/name/${TOOLSERVER_NAME}")
  [[ "$code" == "200" ]] ||
    die "Tool server '${TOOLSERVER_NAME}' not registered (HTTP ${code}); null_resource.toolserver_configure registers it"
  TS_ID=$(jq -r '.id' "$RESP")

  code=$(api GET "/api/capability-mappings/tool-server/${TS_ID}")
  [[ "$code" == "200" ]] || die "Listing capability mappings failed (HTTP ${code}): $(api_error)"
  cp "$RESP" "${WORK_DIR}/mappings.json"

  for capability in $(jq -r '.capabilities[]' "$CONFIG"); do
    existing=$(jq -r --arg c "$capability" '.[] | select(.capability_id == $c) | "\(.id) \(.service_account_id)"' \
      "${WORK_DIR}/mappings.json" | head -n1)
    mapping_id=${existing%% *}
    mapping_account=${existing#* }
    if [[ -n "$existing" && "$mapping_account" != "$AD_ID" ]]; then
      # A mapping's account cannot be changed in place
      code=$(api DELETE "/api/capability-mappings/${mapping_id}")
      [[ "$code" == "204" ]] || die "Removing mapping '${capability}' (other account) failed (HTTP ${code}): $(api_error)"
      log "  Removed '${capability}' mapping to another account"
      existing=""
    fi
    if [[ -z "$existing" ]]; then
      code=$(api POST /api/capability-mappings/ \
        '{service_account_id: $sa, tool_server_id: $ts, capability_id: $c}' \
        --arg sa "$AD_ID" --arg ts "$TS_ID" --arg c "$capability")
      [[ "$code" == "201" ]] || die "Mapping '${capability}' failed (HTTP ${code}): $(api_error)"
      log "  Mapped '${capability}' -> '${AD_ACCOUNT}'"
    else
      code=$(api PUT "/api/capability-mappings/${mapping_id}" '{is_enabled: true}')
      [[ "$code" == "200" ]] || die "Enabling mapping '${capability}' failed (HTTP ${code}): $(api_error)"
      log "  '${capability}' already mapped (enabled)"
    fi
  done
else
  log "AD service account and capability mappings skipped (ad_enabled = false)"
fi

# ── 5. Connectivity tests ────────────────────────────────────────
log "Connectivity tests"
FAILED=()
# The LLM server may still be loading the model after the bootstrap recreated it
LLM_STATUS=""
LLM_ATTEMPTS="$(cfg llm_test_attempts)"
LLM_ATTEMPTS="${LLM_ATTEMPTS:-60}"
for i in $(seq 1 "$LLM_ATTEMPTS"); do
  LLM_STATUS=$(test_account "$LLM_ID" "$LLM_ACCOUNT")
  [[ "$LLM_STATUS" == "healthy" ]] && break
  [[ "$i" -lt "$LLM_ATTEMPTS" ]] || break
  log "  LLM not ready yet (${i}/${LLM_ATTEMPTS}), retrying in 10s"
  sleep 10
done
[[ "$LLM_STATUS" == "healthy" ]] || FAILED+=("$LLM_ACCOUNT")

SNOW_STATUS=$(test_account "$SNOW_ID" "$SNOW_ACCOUNT")
[[ "$SNOW_STATUS" == "healthy" ]] || FAILED+=("$SNOW_ACCOUNT")

# The agent polls tickets assigned to this group; a name that does not match a
# ServiceNow group (e.g. "Helpdesk" vs "Help Desk") means it never sees a ticket.
GROUP="$(cfg assignment_group)"
if [[ "$SNOW_STATUS" == "healthy" ]]; then
  # Basic-auth user:password in a curl config file inside WORK_DIR, never on a command line
  jq -r '"user = " + ((.servicenow_username + ":" + .servicenow_password) | @json)' "$CONFIG" \
    > "${WORK_DIR}/servicenow.curlrc"
  GROUP_URL="$(cfg servicenow_instance_url)/api/now/table/sys_user_group?sysparm_fields=name&sysparm_limit=1&sysparm_query=$(jq -rn --arg g "$GROUP" '"name=" + $g | @uri')"
  code=$(curl -sS -K "${WORK_DIR}/servicenow.curlrc" -H 'Accept: application/json' \
    -o "$RESP" -w '%{http_code}' "$GROUP_URL" || true)
  rm -f "${WORK_DIR}/servicenow.curlrc"
  if [[ "$code" == "200" ]] && [[ "$(jq '.result | length' "$RESP" 2> /dev/null)" == "1" ]]; then
    log "  ServiceNow assignment group '${GROUP}' exists"
  elif [[ "$code" == "200" ]]; then
    log "  ServiceNow has no group named '${GROUP}' (exact name; set agent_assignment_group)"
    FAILED+=("assignment group '${GROUP}'")
  else
    log "  WARNING: could not look up group '${GROUP}' in ServiceNow (HTTP ${code}); check it exists"
  fi
fi

if [[ -n "$AD_ID" ]]; then
  AD_STATUS=$(test_account "$AD_ID" "$AD_ACCOUNT")
  [[ "$AD_STATUS" == "healthy" ]] ||
    log "  WARNING: AD test not healthy. The tool server needs LDAPS to DC01 (docs/DEPLOYMENT.md, AD connectivity troubleshooting)."
fi

# ── 6. Restart the agent ─────────────────────────────────────────
# It read its configuration at startup, before the accounts were assigned.
STACK_DIR="$(cfg stack_dir)"
AGENT_SERVICE="$(cfg agent_service)"
log "Restarting ${AGENT_SERVICE} to load the new configuration"
(cd "$STACK_DIR" && docker compose restart "$AGENT_SERVICE")

log "═══════════════════════════════════════════════════════════════"
if [[ ${#FAILED[@]} -gt 0 ]]; then
  die "Connectivity test failed for: ${FAILED[*]}. Everything else is configured; fix the cause and re-run (tofu apply -replace=null_resource.portal_configure)."
fi
log "  Portal configured: agent '${AGENT_NAME}' has its LLM and ServiceNow accounts"
log "  Check: cd ${STACK_DIR} && docker compose logs -f ${AGENT_SERVICE}"
log "═══════════════════════════════════════════════════════════════"
