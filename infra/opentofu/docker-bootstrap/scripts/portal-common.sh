#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────
# Helpers for the portal API, sourced by portal-admin.sh and
# configure-portal.sh on the Docker host.
#
# The caller sets WORK_DIR: a directory only this user can read (OpenTofu
# creates it with mode 700) that holds CONFIG, the JSON file OpenTofu wrote
# (secrets included). Request bodies are built by jq straight from CONFIG
# and sent on stdin, and the bearer token is read from a header file, so no
# secret ever appears on a command line (visible in `ps`) or in the log.
# ─────────────────────────────────────────────────────────────────

CONFIG="${WORK_DIR}/config.json"
CA="${WORK_DIR}/portal-ca.pem"
RESP="${WORK_DIR}/response.json"
AUTH_HDR="${WORK_DIR}/auth.header"

# Log to stderr: functions return values on stdout through $(...)
log() { echo "[$(date '+%H:%M:%S')] $*" >&2; }
die() {
  log "ERROR: $*"
  exit 1
}

for cmd in curl jq; do
  command -v "$cmd" > /dev/null 2>&1 || die "Required command '$cmd' not found"
done
[[ -f "$CONFIG" ]] || die "Missing config at $CONFIG"

# cfg KEY — a non-secret config value
cfg() { jq -r --arg k "$1" '.[$k] // empty' "$CONFIG"; }

PORTAL_HTTP_URL="$(cfg portal_http_url)"
PORTAL_HTTPS_URL="$(cfg portal_https_url)"
echo "Accept: application/json" > "$AUTH_HDR"

# api METHOD PATH [JQ_FILTER [JQ_OPTIONS...]]
# Prints the HTTP status (curl prints 000 if the request failed); the body is in $RESP.
# With JQ_FILTER the request body is `jq -c JQ_OPTIONS JQ_FILTER CONFIG`.
api() {
  local method=$1 path=$2
  shift 2
  local args=(-sS --cacert "$CA" -o "$RESP" -w '%{http_code}' -X "$method"
    -H "@${AUTH_HDR}" "${PORTAL_HTTPS_URL}${path}")
  if [[ $# -gt 0 ]]; then
    local filter=$1
    shift
    jq -c "$@" "$filter" "$CONFIG" |
      curl "${args[@]}" -H 'Content-Type: application/json' --data-binary @- || true
  else
    curl "${args[@]}" || true
  fi
}

# Error text from the last response (portal error bodies carry no secrets)
api_error() { jq -c '.error // .errors // .message // .' "$RESP" 2> /dev/null || head -c 500 "$RESP"; }

# The trust bundle is the only thing served over plain HTTP; everything else
# goes to HTTPS validated against it (Production redirects HTTP to HTTPS).
portal_wait() {
  local attempts=${1:-30}
  log "Waiting for the admin portal..."
  for i in $(seq 1 "$attempts"); do
    if curl -sf "${PORTAL_HTTP_URL}/api/pki/trust-bundle" -o "$CA" 2> /dev/null &&
      grep -q "BEGIN CERTIFICATE" "$CA" &&
      curl -sf --cacert "$CA" "${PORTAL_HTTPS_URL}/api/health/" > /dev/null 2>&1; then
      log "  Portal healthy (attempt ${i}/${attempts})"
      return 0
    fi
    log "  Not ready yet (${i}/${attempts}), retrying in 10s"
    sleep 10
  done
  die "Portal did not become healthy after $((attempts * 10))s (check: docker compose logs admin-portal)"
}

# portal_login PASSWORD_JQ_EXPR — log in as .portal_admin_user; the password is
# a jq expression over CONFIG (e.g. '.portal_admin_password' or '"admin"').
# Returns non-zero on a failed login; never prints the token.
portal_login() {
  local code
  code=$(api POST /api/auth/login "{username: .portal_admin_user, password: ($1)}")
  if [[ "$code" != "200" ]]; then
    : > "$RESP"
    return 1
  fi
  printf 'Authorization: Bearer %s\n' "$(jq -r '.token // empty' "$RESP")" > "$AUTH_HDR"
  : > "$RESP"
  grep -q 'Bearer .' "$AUTH_HDR"
}
