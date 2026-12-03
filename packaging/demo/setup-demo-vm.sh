#!/usr/bin/env bash
# =============================================================================
# Praxova Agent Framework — Demo VM Setup
# =============================================================================
# Run this on a fresh Ubuntu 24.04 LTS Server VM after the OS install completes
# and you've logged in as your sudo user.
#
# Usage:
#   sudo ./setup-demo-vm.sh
#
# Or with passwordless sudo configured:
#   ./setup-demo-vm.sh
#
# Optional environment variables:
#   TIMEZONE            Default: America/New_York
#   ALLOW_PORTAL_HTTP   "true" to open UFW for port 5000 (HTTP). Default: false.
#                       Port 5001 (HTTPS) is always opened.
# =============================================================================
set -euo pipefail

TIMEZONE="${TIMEZONE:-America/New_York}"
ALLOW_PORTAL_HTTP="${ALLOW_PORTAL_HTTP:-false}"

# -----------------------------------------------------------------------------
# Helpers
# -----------------------------------------------------------------------------
log()   { printf '\n\033[1;36m== %s ==\033[0m\n' "$*"; }
info()  { printf '   %s\n' "$*"; }
warn()  { printf '\033[1;33m   ! %s\033[0m\n' "$*"; }
fail()  { printf '\033[1;31m!! %s\033[0m\n' "$*" >&2; exit 1; }

require_root() {
    if [[ $EUID -ne 0 ]]; then
        fail "This script must run as root. Re-run with sudo: sudo $0"
    fi
}

# Best-effort: figure out the *invoking* user so we can add them to the docker
# group, even when running under sudo.
detect_target_user() {
    if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
        echo "${SUDO_USER}"
    elif [[ -n "${USER:-}" && "${USER}" != "root" ]]; then
        echo "${USER}"
    else
        # Fallback: the first non-system user with a home directory
        getent passwd | awk -F: '$3>=1000 && $3<65534 {print $1; exit}'
    fi
}

# -----------------------------------------------------------------------------
# Pre-flight: must be Ubuntu 24.04
# -----------------------------------------------------------------------------
require_root

log "Pre-flight: verifying Ubuntu 24.04"

if [[ ! -f /etc/os-release ]]; then
    fail "Cannot read /etc/os-release — not a recognizable Linux distribution."
fi

# shellcheck disable=SC1091
source /etc/os-release

if [[ "${ID:-}" != "ubuntu" ]]; then
    fail "This script supports Ubuntu only. Detected: ${ID:-unknown}"
fi

if [[ "${VERSION_ID:-}" != "24.04" ]]; then
    fail "This script requires Ubuntu 24.04 LTS. Detected: ${VERSION_ID:-unknown}"
fi

info "OS: ${PRETTY_NAME}"

TARGET_USER="$(detect_target_user)"
if [[ -z "${TARGET_USER}" ]]; then
    fail "Could not determine the target user for docker group membership. \
Re-run with: sudo -u <username> ... or set SUDO_USER explicitly."
fi
info "Target user (docker group): ${TARGET_USER}"

# -----------------------------------------------------------------------------
# 1. System update
# -----------------------------------------------------------------------------
log "Step 1/8: apt update + upgrade"

export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get upgrade -y -o Dpkg::Options::=--force-confold

# -----------------------------------------------------------------------------
# 2. Base packages
# -----------------------------------------------------------------------------
log "Step 2/8: installing base packages"

apt-get install -y --no-install-recommends \
    git \
    curl \
    jq \
    openssh-server \
    ca-certificates \
    htop \
    unzip \
    ufw

systemctl enable --now ssh

# -----------------------------------------------------------------------------
# 3. Docker Engine
# -----------------------------------------------------------------------------
log "Step 3/8: installing Docker Engine"

if command -v docker >/dev/null 2>&1; then
    info "Docker already installed: $(docker --version)"
else
    info "Running get.docker.com installer..."
    curl -fsSL https://get.docker.com -o /tmp/get-docker.sh
    sh /tmp/get-docker.sh
    rm -f /tmp/get-docker.sh
    info "Installed: $(docker --version)"
fi

systemctl enable --now docker

# -----------------------------------------------------------------------------
# 4. Docker Compose plugin
# -----------------------------------------------------------------------------
log "Step 4/8: verifying docker compose plugin"

if docker compose version >/dev/null 2>&1; then
    info "Compose plugin: $(docker compose version --short)"
else
    info "Compose plugin not found — installing docker-compose-plugin"
    apt-get install -y --no-install-recommends docker-compose-plugin
    info "Compose plugin: $(docker compose version --short)"
fi

# -----------------------------------------------------------------------------
# 5. Add target user to docker group
# -----------------------------------------------------------------------------
log "Step 5/8: adding ${TARGET_USER} to docker group"

if id -nG "${TARGET_USER}" | tr ' ' '\n' | grep -qx docker; then
    info "${TARGET_USER} is already in the docker group."
else
    usermod -aG docker "${TARGET_USER}"
    warn "${TARGET_USER} was added to the docker group. They must log out and \
back in (or run 'newgrp docker') before running 'docker' without sudo."
fi

# -----------------------------------------------------------------------------
# 6. Firewall
# -----------------------------------------------------------------------------
log "Step 6/8: configuring UFW"

ufw --force reset >/dev/null

# Sane defaults
ufw default deny incoming
ufw default allow outgoing

# SSH is always required
ufw allow 22/tcp comment 'SSH'

# Portal HTTPS (browser → portal)
ufw allow 5001/tcp comment 'Praxova portal HTTPS'

# Portal HTTP — used by the agent container's CA bootstrap script. It's
# only routed *within* the Docker network by default. Opening it externally
# is a trade-off: lower friction for testing curl health endpoints from a
# laptop, but exposes the unencrypted /api/pki/trust-bundle. Default off.
if [[ "${ALLOW_PORTAL_HTTP}" == "true" ]]; then
    ufw allow 5000/tcp comment 'Praxova portal HTTP (CA bootstrap, INSECURE EXTERNAL)'
    warn "Port 5000/tcp opened externally. /api/pki/trust-bundle is served \
unencrypted on this port. For demo only — do NOT do this in production."
else
    info "Skipping external port 5000 (HTTP). Containers can still reach it \
internally via the Docker network."
    info "If you need to curl the HTTP health endpoint from your laptop, \
re-run with: ALLOW_PORTAL_HTTP=true sudo ./setup-demo-vm.sh"
fi

ufw --force enable
ufw status verbose

# -----------------------------------------------------------------------------
# 7. Timezone
# -----------------------------------------------------------------------------
log "Step 7/8: setting timezone to ${TIMEZONE}"

if timedatectl set-timezone "${TIMEZONE}"; then
    info "Timezone: $(timedatectl show --property=Timezone --value)"
else
    warn "Could not set timezone to ${TIMEZONE}. Current: \
$(timedatectl show --property=Timezone --value)"
fi

# -----------------------------------------------------------------------------
# 8. Done
# -----------------------------------------------------------------------------
log "Step 8/8: setup complete"

cat <<EOF

══════════════════════════════════════════════════════════════════════════════
  Praxova demo VM is ready.

  Next:

    1. If ${TARGET_USER} was just added to the docker group, log out and
       back in so the membership takes effect:

         exit
         ssh ${TARGET_USER}@\$(hostname -I | awk '{print \$1}')

    2. Continue at "Phase 4: Deploy the stack" in the runbook:

         /home/alton/projects/praxova-agent-framework/docs/demo/vmware-handbuild-runbook.md

       Quick recap:

         git clone <repo-url> ~/praxova-agent-framework
         cd ~/praxova-agent-framework
         cp packaging/demo/.env.demo.example .env
         chmod 600 .env
         \$EDITOR .env                          # fill in placeholders
         scripts/build-containers.sh           # ~10–15 min for first build
         docker compose up -d
         docker compose ps                     # wait for "healthy"

══════════════════════════════════════════════════════════════════════════════
EOF
