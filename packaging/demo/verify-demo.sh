#!/usr/bin/env bash
# =============================================================================
# Praxova Agent Framework — Pre-Demo Readiness Check
# =============================================================================
# Run this from the project root on the demo VM. No side effects — it just
# reads state and reports.
#
# Usage:
#   ./packaging/demo/verify-demo.sh
#
# Exit code 0 if all checks pass, 1 otherwise.
#
# Configuration (env vars or .env in cwd):
#   PORTAL_URL              Default: https://localhost:5001
#   PORTAL_HTTP_URL         Default: http://localhost:5000
#   ADMIN_USERNAME          Default: admin
#   ADMIN_PASSWORD          Required for any check that needs a JWT.
#                           Falls back to PRAXOVA_ADMIN_PASSWORD if set.
#   AGENT_NAME              Default: helpdesk-01
#   TOOL_SERVER_URL         Optional. Skips the tool-server check if unset.
#   SERVICENOW_INSTANCE     Default: https://dev341394.service-now.com
#   SERVICENOW_USERNAME     Default: admin
#   SERVICENOW_PASSWORD     Required for the ServiceNow check.
#   LLM_URL                 Default: https://localhost:8443
# =============================================================================
set -uo pipefail

# Best-effort load of .env so we pick up SERVICENOW_PASSWORD without exporting
if [[ -f .env ]]; then
    set -a
    # shellcheck disable=SC1091
    source .env
    set +a
fi

PORTAL_URL="${PORTAL_URL:-https://localhost:5001}"
PORTAL_HTTP_URL="${PORTAL_HTTP_URL:-http://localhost:5000}"
ADMIN_USERNAME="${ADMIN_USERNAME:-admin}"
ADMIN_PASSWORD="${ADMIN_PASSWORD:-${PRAXOVA_ADMIN_PASSWORD:-}}"
AGENT_NAME="${AGENT_NAME:-helpdesk-01}"
TOOL_SERVER_URL="${TOOL_SERVER_URL:-}"
SERVICENOW_INSTANCE="${SERVICENOW_INSTANCE:-${PRAXOVA_SERVICENOW_INSTANCE:-https://dev341394.service-now.com}}"
SERVICENOW_USERNAME="${SERVICENOW_USERNAME:-${PRAXOVA_SERVICENOW_USERNAME:-admin}}"
SERVICENOW_PASSWORD="${SERVICENOW_PASSWORD:-${PRAXOVA_SERVICENOW_PASSWORD:-}}"
LLM_URL="${LLM_URL:-https://localhost:8443}"

PASS=0
FAIL=0
SKIP=0

# -----------------------------------------------------------------------------
# Output helpers
# -----------------------------------------------------------------------------
ok()    { printf '  \033[1;32m✅\033[0m %s\n' "$*"; PASS=$((PASS+1)); }
ko()    { printf '  \033[1;31m❌\033[0m %s\n' "$*"; FAIL=$((FAIL+1)); }
skip()  { printf '  \033[1;33m–\033[0m  %s (skipped: %s)\n' "$1" "$2"; SKIP=$((SKIP+1)); }
section() { printf '\n\033[1;36m== %s ==\033[0m\n' "$*"; }

# -----------------------------------------------------------------------------
# Required tools
# -----------------------------------------------------------------------------
for cmd in docker curl jq; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        printf '\n\033[1;31m!!\033[0m Required command not found: %s\n' "$cmd" >&2
        exit 1
    fi
done

# -----------------------------------------------------------------------------
# 1. docker compose ps — every service running and healthy
# -----------------------------------------------------------------------------
section "1. Docker services"

if ! docker compose ps --format json >/dev/null 2>&1; then
    ko "docker compose ps failed (run from the project root, not elsewhere)"
else
    # Streaming JSON: one object per line.
    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        name=$(echo "$line"   | jq -r '.Name // .Service // "unknown"')
        state=$(echo "$line"  | jq -r '.State // "unknown"')
        health=$(echo "$line" | jq -r '.Health // "n/a"')

        if [[ "$state" == "running" && ( "$health" == "healthy" || "$health" == "n/a" || "$health" == "" ) ]]; then
            ok "${name} (state=${state}, health=${health})"
        else
            ko "${name} (state=${state}, health=${health})"
        fi
    done < <(docker compose ps --format json 2>/dev/null)
fi

# -----------------------------------------------------------------------------
# 2. Portal HTTPS responds 200 on /api/health/
# -----------------------------------------------------------------------------
section "2. Portal HTTPS health"

http_code=$(curl -sk -o /tmp/portal-health.$$ -w '%{http_code}' \
    "${PORTAL_URL}/api/health/" 2>/dev/null || echo "000")
if [[ "$http_code" == "200" ]]; then
    summary=$(jq -r '.status // "no status field"' /tmp/portal-health.$$ 2>/dev/null || echo "unparseable")
    ok "${PORTAL_URL}/api/health/ → 200 (${summary})"
else
    ko "${PORTAL_URL}/api/health/ → HTTP ${http_code}"
fi
rm -f /tmp/portal-health.$$

# -----------------------------------------------------------------------------
# Acquire a JWT for the authenticated checks below
# -----------------------------------------------------------------------------
JWT=""
if [[ -n "$ADMIN_PASSWORD" ]]; then
    login_resp=$(curl -sk -w '\n%{http_code}' \
        -X POST "${PORTAL_URL}/api/auth/login" \
        -H 'Content-Type: application/json' \
        -d "{\"username\":\"${ADMIN_USERNAME}\",\"password\":\"${ADMIN_PASSWORD}\"}" 2>/dev/null || echo "000")
    login_code=$(echo "$login_resp" | tail -n1)
    login_body=$(echo "$login_resp" | sed '$d')
    if [[ "$login_code" == "200" ]]; then
        JWT=$(echo "$login_body" | jq -r '.token // empty')
    fi
fi

# -----------------------------------------------------------------------------
# 3. Agent heartbeat is recent (< 60s)
# -----------------------------------------------------------------------------
section "3. Agent heartbeat"

if [[ -z "$JWT" ]]; then
    skip "Agent '${AGENT_NAME}' heartbeat" "ADMIN_PASSWORD not set or login failed"
else
    agent_json=$(curl -sk -H "Authorization: Bearer ${JWT}" \
        "${PORTAL_URL}/api/agents/by-name/${AGENT_NAME}" 2>/dev/null || echo "")

    if [[ -z "$agent_json" ]] || ! echo "$agent_json" | jq empty 2>/dev/null; then
        ko "Agent '${AGENT_NAME}' lookup failed (no JSON response)"
    else
        last_hb=$(echo "$agent_json" | jq -r '.lastHeartbeat // .last_heartbeat // empty')
        if [[ -z "$last_hb" ]]; then
            ko "Agent '${AGENT_NAME}' has never sent a heartbeat"
        else
            # Compute seconds since heartbeat. Tolerant of both ISO formats.
            now_epoch=$(date -u +%s)
            hb_epoch=$(date -u -d "$last_hb" +%s 2>/dev/null || echo 0)
            if [[ "$hb_epoch" -eq 0 ]]; then
                ko "Agent '${AGENT_NAME}' heartbeat timestamp unparseable: ${last_hb}"
            else
                age=$((now_epoch - hb_epoch))
                if [[ $age -le 60 ]]; then
                    ok "Agent '${AGENT_NAME}' heartbeat ${age}s ago"
                else
                    ko "Agent '${AGENT_NAME}' heartbeat is stale: ${age}s ago (threshold: 60s)"
                fi
            fi
        fi
    fi
fi

# -----------------------------------------------------------------------------
# 4. ServiceNow API reachable
# -----------------------------------------------------------------------------
section "4. ServiceNow connectivity"

if [[ -z "$SERVICENOW_PASSWORD" ]]; then
    skip "ServiceNow ${SERVICENOW_INSTANCE}" "SERVICENOW_PASSWORD not set"
else
    snow_code=$(curl -s -o /dev/null -w '%{http_code}' \
        -u "${SERVICENOW_USERNAME}:${SERVICENOW_PASSWORD}" \
        "${SERVICENOW_INSTANCE}/api/now/table/incident?sysparm_limit=1" 2>/dev/null || echo "000")
    case "$snow_code" in
        200)  ok  "ServiceNow ${SERVICENOW_INSTANCE} → 200 (auth OK, can read incidents)" ;;
        401)  ko  "ServiceNow ${SERVICENOW_INSTANCE} → 401 (bad password for ${SERVICENOW_USERNAME})" ;;
        000)  ko  "ServiceNow ${SERVICENOW_INSTANCE} → unreachable (DNS or network)" ;;
        *)    ko  "ServiceNow ${SERVICENOW_INSTANCE} → HTTP ${snow_code}" ;;
    esac
fi

# -----------------------------------------------------------------------------
# 5. LLM service responds
# -----------------------------------------------------------------------------
section "5. LLM service"

# llama.cpp container exposes /health (no auth, self-signed cert)
llm_code=$(curl -sk -o /tmp/llm-health.$$ -w '%{http_code}' \
    "${LLM_URL}/health" 2>/dev/null || echo "000")
if [[ "$llm_code" == "200" ]]; then
    body=$(cat /tmp/llm-health.$$ 2>/dev/null)
    ok "${LLM_URL}/health → 200 (${body:0:80})"
elif [[ "$llm_code" == "503" ]]; then
    ko "${LLM_URL}/health → 503 (model still loading? wait and retry)"
else
    ko "${LLM_URL}/health → HTTP ${llm_code}"
fi
rm -f /tmp/llm-health.$$

# -----------------------------------------------------------------------------
# 6. Tool server reachable (if configured)
# -----------------------------------------------------------------------------
section "6. Tool server"

if [[ -z "$TOOL_SERVER_URL" ]]; then
    skip "Tool server" "TOOL_SERVER_URL not set (classification-only demo mode)"
else
    ts_code=$(curl -sk -o /dev/null -w '%{http_code}' \
        "${TOOL_SERVER_URL}/api/v1/health" 2>/dev/null || echo "000")
    case "$ts_code" in
        200)  ok  "${TOOL_SERVER_URL}/api/v1/health → 200" ;;
        000)  ko  "${TOOL_SERVER_URL}/api/v1/health → unreachable" ;;
        *)    ko  "${TOOL_SERVER_URL}/api/v1/health → HTTP ${ts_code}" ;;
    esac
fi

# -----------------------------------------------------------------------------
# 7. At least one workflow definition exists
# -----------------------------------------------------------------------------
section "7. Workflow definitions"

if [[ -z "$JWT" ]]; then
    skip "Workflow definitions" "ADMIN_PASSWORD not set or login failed"
else
    wf_json=$(curl -sk -H "Authorization: Bearer ${JWT}" \
        "${PORTAL_URL}/api/workflows" 2>/dev/null || echo "[]")
    if echo "$wf_json" | jq empty 2>/dev/null; then
        count=$(echo "$wf_json" | jq 'length' 2>/dev/null || echo 0)
        if [[ "$count" -gt 0 ]]; then
            ok "Found ${count} workflow definition(s)"
        else
            ko "No workflow definitions exist (re-seed: docker compose down -v && docker compose up -d)"
        fi
    else
        ko "Workflow API returned non-JSON"
    fi
fi

# -----------------------------------------------------------------------------
# 8. At least one agent registered and healthy
# -----------------------------------------------------------------------------
section "8. Agents registered"

if [[ -z "$JWT" ]]; then
    skip "Agent registration" "ADMIN_PASSWORD not set or login failed"
else
    agents_json=$(curl -sk -H "Authorization: Bearer ${JWT}" \
        "${PORTAL_URL}/api/agents" 2>/dev/null || echo "[]")
    if echo "$agents_json" | jq empty 2>/dev/null; then
        agent_count=$(echo "$agents_json" | jq 'length' 2>/dev/null || echo 0)
        if [[ "$agent_count" -gt 0 ]]; then
            healthy_count=$(echo "$agents_json" | jq '[.[] | select(.status == "Healthy" or .status == "healthy")] | length' 2>/dev/null || echo 0)
            if [[ "$healthy_count" -gt 0 ]]; then
                ok "${healthy_count}/${agent_count} agent(s) reporting healthy"
            else
                ko "${agent_count} agent(s) registered but none reporting healthy"
            fi
        else
            ko "No agents registered in the portal"
        fi
    else
        ko "Agent API returned non-JSON"
    fi
fi

# -----------------------------------------------------------------------------
# 9. Recent ERROR lines in agent log
# -----------------------------------------------------------------------------
section "9. Recent agent errors"

agent_container="praxova-agent-helpdesk-01"
if ! docker ps --format '{{.Names}}' | grep -qx "${agent_container}"; then
    skip "Agent error scan" "Container ${agent_container} not running"
else
    err_count=$(docker logs --since 5m "${agent_container}" 2>&1 \
        | grep -cE '\b(ERROR|CRITICAL|FATAL)\b' || true)
    if [[ "$err_count" -eq 0 ]]; then
        ok "No ERROR/CRITICAL/FATAL lines in last 5 min"
    else
        ko "${err_count} ERROR/CRITICAL/FATAL line(s) in last 5 min"
        printf '\n   Last 10 problematic lines:\n'
        docker logs --since 5m "${agent_container}" 2>&1 \
            | grep -E '\b(ERROR|CRITICAL|FATAL)\b' \
            | tail -n 10 \
            | sed 's/^/     /'
    fi
fi

# -----------------------------------------------------------------------------
# Summary
# -----------------------------------------------------------------------------
printf '\n\033[1;36m== Summary ==\033[0m\n'
printf '   Passed:  %d\n' "$PASS"
printf '   Failed:  %d\n' "$FAIL"
printf '   Skipped: %d\n' "$SKIP"

if [[ "$FAIL" -eq 0 ]]; then
    printf '\n\033[1;32mDEMO READY ✅\033[0m\n\n'
    exit 0
else
    printf '\n\033[1;31mNOT READY — %d check(s) failed.\033[0m See "If things break" \
in the runbook.\n\n' "$FAIL"
    exit 1
fi
