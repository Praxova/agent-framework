#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────
# Praxova — Deploy Containers to Remote Docker Host
# Transfers image tarballs and starts the stack via SSH.
# ─────────────────────────────────────────────────────────────────
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
ARTIFACTS_DIR="${PROJECT_ROOT}/build/artifacts"
REMOTE_DIR="/opt/praxova"

# Defaults
SKIP_LLM=false

usage() {
    cat <<EOF
Usage: $(basename "$0") [OPTIONS] DOCKER_HOST RELEASE_TAG [ENV_FILE]

Deploy Praxova containers to a remote Docker host.

Arguments:
  DOCKER_HOST    SSH target (e.g., deploy@192.168.1.100)
  RELEASE_TAG    Release tag to deploy
  ENV_FILE       Path to .env file (default: .env in project root)

Options:
  --skip-llm     Skip deploying LLM server image tarball
  -h, --help     Show this help message

Prerequisites:
  - SSH key-based auth configured for the deploy user
  - Docker and docker compose installed on remote host
  - NVIDIA Container Toolkit installed for GPU support
EOF
    exit 0
}

# Parse options
while [[ $# -gt 0 ]]; do
    case $1 in
        --skip-llm) SKIP_LLM=true; shift ;;
        -h|--help) usage ;;
        -*) echo "ERROR: Unknown option: $1" >&2; exit 1 ;;
        *) break ;;
    esac
done

DOCKER_HOST="${1:?ERROR: Missing DOCKER_HOST argument. Run with --help for usage.}"
RELEASE_TAG="${2:?ERROR: Missing RELEASE_TAG argument. Run with --help for usage.}"
ENV_FILE="${3:-${PROJECT_ROOT}/.env}"

# ── Validate local artifacts ─────────────────────────────────────
ADMIN_TAR="${ARTIFACTS_DIR}/praxova-admin-${RELEASE_TAG}.tar"
AGENT_TAR="${ARTIFACTS_DIR}/praxova-agent-${RELEASE_TAG}.tar"
LLM_TAR="${ARTIFACTS_DIR}/praxova-llm-${RELEASE_TAG}.tar"

for f in "$ADMIN_TAR" "$AGENT_TAR"; do
    if [[ ! -f "$f" ]]; then
        echo "ERROR: Missing artifact: $f" >&2
        echo "Run: scripts/build-containers.sh ${RELEASE_TAG}" >&2
        exit 1
    fi
done

if [[ ! -f "$ENV_FILE" ]]; then
    echo "ERROR: .env file not found: ${ENV_FILE}" >&2
    exit 1
fi

echo "═══════════════════════════════════════════════════════════════"
echo "  Praxova Container Deploy"
echo "  Host:    ${DOCKER_HOST}"
echo "  Tag:     ${RELEASE_TAG}"
echo "  Env:     ${ENV_FILE}"
echo "  Remote:  ${REMOTE_DIR}"
echo "═══════════════════════════════════════════════════════════════"

# ── Prepare remote host ──────────────────────────────────────────
echo ""
echo "── Preparing remote host ──────────────────────────────────────"
ssh "$DOCKER_HOST" "sudo mkdir -p ${REMOTE_DIR} && sudo chown \$(whoami): ${REMOTE_DIR}"

# ── Transfer artifacts ───────────────────────────────────────────
echo ""
echo "── Transferring artifacts ─────────────────────────────────────"

echo "  Syncing admin image..."
rsync -ahP "$ADMIN_TAR" "${DOCKER_HOST}:${REMOTE_DIR}/"

echo "  Syncing agent image..."
rsync -ahP "$AGENT_TAR" "${DOCKER_HOST}:${REMOTE_DIR}/"

if [[ "$SKIP_LLM" != "true" ]] && [[ -f "$LLM_TAR" ]]; then
    echo "  Syncing LLM server image (large — rsync provides resume support)..."
    rsync -ahP "$LLM_TAR" "${DOCKER_HOST}:${REMOTE_DIR}/"
fi

echo "  Copying docker-compose.yml..."
rsync -ahP "${PROJECT_ROOT}/docker-compose.yml" "${DOCKER_HOST}:${REMOTE_DIR}/"

echo "  Copying .env file..."
# PRAXOVA_API_KEY on the host is written by docker-bootstrap (bootstrap.sh) for the
# portal it bootstrapped; a key from this workstation's .env would belong to another
# (or an older) portal database. Keep the host's key when it has one.
rsync -ahP "$ENV_FILE" "${DOCKER_HOST}:${REMOTE_DIR}/.env.incoming"
ssh "$DOCKER_HOST" bash -s -- "$REMOTE_DIR" <<'MERGE_ENV'
set -euo pipefail
cd "$1"
umask 077
if [[ -f .env ]] && key_line=$(grep -m1 '^PRAXOVA_API_KEY=.' .env); then
    grep -v '^PRAXOVA_API_KEY=' .env.incoming > .env.new || true
    printf '%s\n' "$key_line" >> .env.new
    echo "  Kept the host's PRAXOVA_API_KEY (written by docker-bootstrap)"
else
    # sed '$a\' adds a final newline when it is missing, so a later append
    # (bootstrap.sh) starts on its own line.
    sed -e '$a\' .env.incoming > .env.new
fi
mv .env.new .env
rm -f .env.incoming
chmod 600 .env
MERGE_ENV

# ── Load images and deploy on remote ─────────────────────────────
echo ""
echo "── Loading images on remote ───────────────────────────────────"

ssh "$DOCKER_HOST" bash <<REMOTE
set -euo pipefail
cd ${REMOTE_DIR}

echo "  Loading praxova-admin:${RELEASE_TAG}..."
docker load -i praxova-admin-${RELEASE_TAG}.tar

echo "  Loading praxova-agent:${RELEASE_TAG}..."
docker load -i praxova-agent-${RELEASE_TAG}.tar

if [[ -f praxova-llm-${RELEASE_TAG}.tar ]]; then
    echo "  Loading praxova-llm:${RELEASE_TAG}..."
    docker load -i praxova-llm-${RELEASE_TAG}.tar
fi

echo ""
echo "── Stopping existing stack ────────────────────────────────────"
docker compose down --timeout 30 2>/dev/null || true

# A network left by an older compose file carries a different
# com.docker.compose.network label (before the rename its key was lucid-net),
# and compose then refuses to start ("has incorrect label"). Remove it once
# nothing is attached; compose re-creates it with the right labels.
if docker network inspect praxova-network >/dev/null 2>&1; then
    net_label=\$(docker network inspect -f '{{index .Labels "com.docker.compose.network"}}' praxova-network)
    if [[ "\$net_label" != "praxova-net" ]]; then
        attached=\$(docker network inspect -f '{{range .Containers}}{{.Name}} {{end}}' praxova-network)
        if [[ -n "\$attached" ]]; then
            echo "ERROR: network praxova-network has compose label '\$net_label' (expected praxova-net)" >&2
            echo "  and is still used by: \$attached" >&2
            echo "  Stop those containers (docker stop <name>), then re-run the deploy." >&2
            exit 1
        fi
        echo "  Removing stale network praxova-network (compose label '\$net_label')"
        docker network rm praxova-network >/dev/null
    fi
fi

echo ""
echo "── Starting stack ─────────────────────────────────────────────"
docker compose up -d --no-build

echo ""
echo "── Container status ───────────────────────────────────────────"
docker compose ps
REMOTE

# ── Health check ─────────────────────────────────────────────────
echo ""
echo "── Health check ───────────────────────────────────────────────"

MAX_WAIT=60
INTERVAL=5
ELAPSED=0

while [[ $ELAPSED -lt $MAX_WAIT ]]; do
    if ssh "$DOCKER_HOST" "curl -sf http://localhost:5000/api/health/" > /dev/null 2>&1; then
        echo "  Admin portal is healthy!"
        echo ""
        echo "═══════════════════════════════════════════════════════════════"
        echo "  Deploy complete: praxova ${RELEASE_TAG} → ${DOCKER_HOST}"
        echo "═══════════════════════════════════════════════════════════════"
        exit 0
    fi
    ELAPSED=$((ELAPSED + INTERVAL))
    echo "  Waiting for portal... (${ELAPSED}/${MAX_WAIT}s)"
    sleep "$INTERVAL"
done

echo "ERROR: Admin portal health check failed after ${MAX_WAIT}s" >&2
echo "  Dumping recent portal logs:" >&2
ssh "$DOCKER_HOST" "cd ${REMOTE_DIR} && docker compose logs --tail=20 admin-portal" 2>/dev/null || true
# 3 = the stack started but the portal is not healthy yet (the Makefile warns);
# any other non-zero exit means the deploy itself failed.
exit 3
