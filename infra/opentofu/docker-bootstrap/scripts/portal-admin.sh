#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────
# Replace the seeded admin/admin with portal_admin_password.
# Run by null_resource.portal_admin_password (portal.tf) on the Docker host,
# before the agent bootstrap and the tool-server configuration log in.
#
#   - login with portal_admin_password works -> nothing to do
#   - login as admin/admin works             -> POST /api/auth/change-password
#   - neither                                -> fail (wrong tfvars password)
#
# Usage: portal-admin.sh WORK_DIR   (WORK_DIR holds config.json, mode 700)
# ─────────────────────────────────────────────────────────────────
set -euo pipefail

WORK_DIR="${1:?usage: portal-admin.sh WORK_DIR}"
trap 'rm -rf "$WORK_DIR"' EXIT
# shellcheck source=portal-common.sh
source "$(dirname "$0")/portal-common.sh"

ADMIN_USER="$(cfg portal_admin_user)"
portal_wait 60

if portal_login '.portal_admin_password'; then
  log "Portal password for '${ADMIN_USER}' is already set; nothing to change"
  exit 0
fi

if [[ "$ADMIN_USER" != "admin" ]]; then
  die "Login as '${ADMIN_USER}' failed. Only the seeded 'admin' user can be set up automatically; check portal_admin_user/portal_admin_password."
fi

if ! portal_login '"admin"'; then
  die "Login as 'admin' failed with portal_admin_password and with the default password. Check portal_admin_password in the docker-bootstrap tfvars (or reset the admin password in the portal)."
fi

log "Portal still has the default admin password (new database); setting portal_admin_password"
code=$(api POST /api/auth/change-password '{current_password: "admin", new_password: .portal_admin_password}')
if [[ "$code" != "204" ]]; then
  die "Password change refused (HTTP ${code}): $(api_error). The password policy needs 12+ characters, 3 of upper/lower/digit/symbol, and not the word 'admin'."
fi

portal_login '.portal_admin_password' || die "Password was changed but login with it failed"
log "  Admin password set (audited as PasswordChanged in the portal audit log)"
