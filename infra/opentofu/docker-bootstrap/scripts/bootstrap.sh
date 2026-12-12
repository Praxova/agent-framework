#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────
# Praxova Docker Bootstrap Script
# Runs on the remote Docker host after containers are deployed.
#
# Sources /tmp/praxova-bootstrap.env for configuration (written
# by the Tofu file provisioner before this script is uploaded).
#
# Sequence:
#   1. Wait for portal health
#   2. Provision GGUF model (URL download or uploaded file)
#   3. Authenticate → JWT
#   4. Ensure agent entity exists (create if 404)
#   5. Create API key for agent
#   6. Write API key to /opt/praxova/.env
#   7. Restart agent container
#   8. Verify all containers running
#   9. Cleanup sensitive config file
# ─────────────────────────────────────────────────────────────────
set -euo pipefail

# ── Load config written by Tofu ──────────────────────────────────
ENV_CONFIG="/tmp/praxova-bootstrap.env"
if [[ ! -f "$ENV_CONFIG" ]]; then
  echo "ERROR: Missing bootstrap config at $ENV_CONFIG"
  exit 1
fi
# shellcheck source=/dev/null
source "$ENV_CONFIG"

# ── Helpers ─────────────────────────────────────────────────────
log() { echo "[$(date '+%H:%M:%S')] $*"; }

require_cmd() {
  command -v "$1" > /dev/null 2>&1 || {
    log "ERROR: Required command '$1' not found"
    exit 1
  }
}

require_cmd curl
require_cmd jq
require_cmd docker

log "═══════════════════════════════════════════════════════════════"
log "  Praxova Bootstrap"
log "  Agent : ${AGENT_NAME}"
log "  Model : ${MODEL_STAGED:-$MODEL_URL}"
log "  Stack : ${STACK_DIR}"
log "═══════════════════════════════════════════════════════════════"

# ── Step 1: Wait for portal health ──────────────────────────────
# Only the trust bundle is served over plain HTTP; in Production every other
# HTTP request gets a 307 to HTTPS (which `curl -sf` would treat as success
# with an empty body). Fetch the CA over HTTP, then use HTTPS, validated
# against that CA, for everything else.
PORTAL_CA="$(mktemp /tmp/praxova-portal-ca.XXXXXX)"
trap 'rm -f "$PORTAL_CA"' EXIT
PCURL=(curl -sf --cacert "$PORTAL_CA")
log "Waiting for admin portal..."
ATTEMPTS=30
for i in $(seq 1 $ATTEMPTS); do
  if curl -sf "${PORTAL_HTTP_URL}/api/pki/trust-bundle" -o "$PORTAL_CA" 2>/dev/null &&
     grep -q "BEGIN CERTIFICATE" "$PORTAL_CA" &&
     "${PCURL[@]}" "${PORTAL_HTTPS_URL}/api/health/" > /dev/null 2>&1; then
    log "Portal healthy (attempt ${i}/${ATTEMPTS})"
    break
  fi
  if [[ $i -eq $ATTEMPTS ]]; then
    log "ERROR: Portal did not become healthy after $((ATTEMPTS * 10))s"
    log "Check: cd ${STACK_DIR} && docker compose logs admin-portal"
    exit 1
  fi
  log "  Not ready yet... (${i}/${ATTEMPTS}, retrying in 10s)"
  sleep 10
done

# ── Step 2: Provision GGUF model ─────────────────────────────────
# Shared with `make pull-model`; idempotent (skips if the right file is there).
log "Provisioning LLM model into the praxova-llm-models volume"
PROVISION="/tmp/praxova-provision-model.sh"
[[ -f "$PROVISION" ]] || { log "ERROR: missing $PROVISION"; exit 1; }
PROVISION_OUT=$(MODEL_URL="${MODEL_URL:-}" MODEL_STAGED="${MODEL_STAGED:-}" \
  MODEL_SHA256="${MODEL_SHA256:-}" STACK_DIR="${STACK_DIR}" bash "$PROVISION" | tee /dev/stderr) || {
  log "ERROR: model provisioning failed"
  exit 1
}
if grep -q "^RESULT=installed" <<<"$PROVISION_OUT"; then
  log "  Model installed; restarting LLM server to load it"
  (cd "${STACK_DIR}" && docker compose restart llm)
else
  log "  Model already present"
fi
if [[ -n "${MODEL_STAGED:-}" ]]; then
  rm -rf "$(dirname "$MODEL_STAGED")"
fi
cd "${STACK_DIR}"

# ── Step 3: Authenticate → JWT ───────────────────────────────────
log "Authenticating to portal as '${PORTAL_ADMIN_USER}'..."
AUTH_BODY=$(jq -n --arg u "$PORTAL_ADMIN_USER" --arg p "$PORTAL_ADMIN_PASS" '{username: $u, password: $p}')
AUTH_RESPONSE=$("${PCURL[@]}" "${PORTAL_HTTPS_URL}/api/auth/login" \
  -H "Content-Type: application/json" -d "$AUTH_BODY" 2>&1) || {
  log "ERROR: Login as '${PORTAL_ADMIN_USER}' failed."
  # A new portal database starts with admin/admin (password change forced in the UI).
  # Probe it only to give a precise message; its token is never used.
  if [[ "$PORTAL_ADMIN_USER" == "admin" ]] &&
     "${PCURL[@]}" "${PORTAL_HTTPS_URL}/api/auth/login" -H "Content-Type: application/json" \
       -d '{"username":"admin","password":"admin"}' > /dev/null 2>&1; then
    log "  This portal still has the default admin password (new database)."
    log "  Log in at https://<docker-host>:5001 as admin/admin and set the password to"
    log "  portal_admin_password from the docker-bootstrap tfvars, then re-run."
  else
    log "  Check portal_admin_user/portal_admin_password in the docker-bootstrap tfvars."
  fi
  exit 1
}

TOKEN=$(echo "$AUTH_RESPONSE" | jq -r '.token // empty')
if [[ -z "$TOKEN" ]]; then
  log "ERROR: No token in auth response. Wrong password?"
  log "Response: $AUTH_RESPONSE"
  exit 1
fi
log "  Authentication successful"

# ── Step 4: Ensure agent entity exists ──────────────────────────
log "Looking up agent '${AGENT_NAME}' in portal..."
AGENT_RESPONSE=$("${PCURL[@]}" "${PORTAL_HTTPS_URL}/api/agents/name/${AGENT_NAME}" \
  -H "Authorization: Bearer ${TOKEN}" 2>&1)
AGENT_HTTP_STATUS=$?

AGENT_ID=$(echo "$AGENT_RESPONSE" | jq -r '.id // empty' 2>/dev/null)

if [[ -n "$AGENT_ID" ]]; then
  log "  Agent found: ${AGENT_ID}"
else
  log "  Agent not found — creating '${AGENT_NAME}'..."
  # The agents API uses snake_case (CreateAgentRequest: display_name).
  CREATE_BODY=$(jq -n --arg n "$AGENT_NAME" --arg d "$AGENT_DISPLAY_NAME" \
    '{name: $n, display_name: $d, description: "Auto-created by Praxova bootstrap"}')
  CREATE_RESPONSE=$("${PCURL[@]}" "${PORTAL_HTTPS_URL}/api/agents" \
    -H "Authorization: Bearer ${TOKEN}" \
    -H "Content-Type: application/json" \
    -d "$CREATE_BODY" 2>&1) || {
    log "ERROR: Agent creation request failed"
    log "Response: $CREATE_RESPONSE"
    exit 1
  }

  AGENT_ID=$(echo "$CREATE_RESPONSE" | jq -r '.id // empty')
  if [[ -z "$AGENT_ID" ]]; then
    log "ERROR: Agent creation response missing ID"
    log "Response: $CREATE_RESPONSE"
    exit 1
  fi
  log "  Agent created: ${AGENT_ID}"
fi

# ── Step 5: Create API key ───────────────────────────────────────
log "Creating API key for agent '${AGENT_NAME}'..."
KEY_RESPONSE=$("${PCURL[@]}" \
  -X POST "${PORTAL_HTTPS_URL}/api/v1/api-keys/agent/${AGENT_ID}" \
  -H "Authorization: Bearer ${TOKEN}" \
  -H "Content-Type: application/json" \
  -d "{
        \"name\": \"bootstrap-$(date +%Y%m%d)\",
        \"description\": \"Auto-generated by Praxova bootstrap script\"
      }" 2>&1) || {
  log "ERROR: API key creation request failed"
  log "Response: $KEY_RESPONSE"
  exit 1
}

PRAXOVA_API_KEY=$(echo "$KEY_RESPONSE" | jq -r '.plaintextKey // empty')
if [[ -z "$PRAXOVA_API_KEY" ]]; then
  log "ERROR: API key response missing plaintextKey"
  log "Response: $KEY_RESPONSE"
  exit 1
fi

KEY_PREFIX=$(echo "$KEY_RESPONSE" | jq -r '.key.keyPrefix // "???"')
log "  Key created (prefix: ${KEY_PREFIX})"
log "  This is the only time the full key will be available."
log "  The key may read the service accounts assigned to '${AGENT_NAME}'. If none are assigned"
log "  yet, assign the LLM and ServiceNow accounts in the portal (Agents → Edit); the key"
log "  picks them up when the agent is saved. Keys never read AD, Linux or cloud accounts."

# ── Step 6: Write API key to .env ───────────────────────────────
ENV_FILE="${STACK_DIR}/.env"
log "Writing PRAXOVA_API_KEY to ${ENV_FILE}..."

if [[ ! -f "$ENV_FILE" ]]; then
  log "ERROR: .env not found at ${ENV_FILE}"
  log "Was the stack deployed? Run scripts/deploy-containers.sh first."
  exit 1
fi

# Remove any existing PRAXOVA_API_KEY line, then append the new one.
# Handles both first-run (no key) and re-bootstrap (stale key) cases.
if grep -q "^PRAXOVA_API_KEY=" "$ENV_FILE" 2>/dev/null; then
  sed -i "s|^PRAXOVA_API_KEY=.*|PRAXOVA_API_KEY=${PRAXOVA_API_KEY}|" "$ENV_FILE"
  log "  Updated existing PRAXOVA_API_KEY entry"
else
  # If the file does not end in a newline, `>>` would glue the key onto the last
  # variable's value (changing that variable and leaving the key unset).
  if [[ -s "$ENV_FILE" && -n "$(tail -c1 "$ENV_FILE")" ]]; then
    echo >> "$ENV_FILE"
  fi
  echo "PRAXOVA_API_KEY=${PRAXOVA_API_KEY}" >> "$ENV_FILE"
  log "  Appended PRAXOVA_API_KEY to .env"
fi

# ── Step 7: Recreate containers that use the key ────────────────
# `docker compose restart` keeps a container's old environment; `up -d`
# re-reads .env and recreates the agent and the LLM server (the LLM server
# needs the key to get its TLS certificate from the portal CA).
log "Recreating containers to pick up the new key..."
cd "${STACK_DIR}"
docker compose up -d
log "  Containers recreated"

# Give it a moment to come up before the health check
sleep 5

# ── Step 8: Verify stack health ──────────────────────────────────
log "Verifying container stack..."
UNHEALTHY=0
while IFS= read -r line; do
  # docker compose ps --format table emits:
  #   NAME   IMAGE   COMMAND   SERVICE   STATUS   PORTS
  STATUS=$(echo "$line" | awk '{print $5}')
  NAME=$(echo "$line" | awk '{print $1}')
  if [[ "$STATUS" != "Up" && "$STATUS" != "running" && ! "$STATUS" =~ ^Up ]]; then
    log "  WARNING: ${NAME} — status: ${STATUS}"
    UNHEALTHY=$((UNHEALTHY + 1))
  else
    log "  OK: ${NAME} (${STATUS})"
  fi
done < <(docker compose ps --format table 2>/dev/null | tail -n +2)

if [[ $UNHEALTHY -gt 0 ]]; then
  log "WARNING: ${UNHEALTHY} container(s) not in expected state."
  log "Check: cd ${STACK_DIR} && docker compose logs"
else
  log "All containers healthy"
fi

# ── Step 9: Cleanup ──────────────────────────────────────────────
log "Cleaning up sensitive bootstrap config..."
rm -f /tmp/praxova-bootstrap.env
rm -f /tmp/praxova-bootstrap.sh /tmp/praxova-provision-model.sh

log "═══════════════════════════════════════════════════════════════"
log "  Bootstrap complete!"
log ""
log "  Agent   : ${AGENT_NAME} (${AGENT_ID})"
log "  Key     : ${KEY_PREFIX}..."
log "  Stack   : ${STACK_DIR}"
log ""
log "  Portal  : ${PORTAL_HTTPS_URL}"
log "═══════════════════════════════════════════════════════════════"
