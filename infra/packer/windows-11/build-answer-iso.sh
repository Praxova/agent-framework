#!/usr/bin/env bash
# build-answer-iso.sh
# ====================
# Builds the win11-autounattend.iso and uploads it to Proxmox.
# This mirrors the WS2022 build-answer-iso.sh but targets the Windows 11
# autounattend.xml (UEFI layout, Win11 Pro image index).
#
# Usage:
#   ./build-answer-iso.sh
#   BUILD_IP=10.0.0.91 WINRM_PASSWORD='<BUILD_ADMIN_PASSWORD>' ./build-answer-iso.sh
#
# Prerequisites:
#   - genisoimage installed (sudo apt install genisoimage)
#   - SSH key access to Proxmox host
#   - SCP access to root@10.0.0.2

set -euo pipefail

# ── Configuration ────────────────────────────────────────────────────────────

BUILD_IP="${BUILD_IP:-10.0.0.90}"
# No default: must equal winrm_password in credentials.auto.pkrvars.hcl
: "${WINRM_PASSWORD:?Set WINRM_PASSWORD (must match winrm_password in credentials.auto.pkrvars.hcl)}"
PROXMOX_HOST="${PROXMOX_HOST:-10.0.0.2}"
PROXMOX_ISO_PATH="${PROXMOX_ISO_PATH:-/var/lib/vz/template/iso}"
ISO_NAME="win11-autounattend.iso"
WORK_DIR="$(mktemp -d)"

echo "=== Building Windows 11 autounattend ISO ==="
echo "  Build IP:       ${BUILD_IP}"
echo "  Proxmox Host:   ${PROXMOX_HOST}"
echo "  Output ISO:     ${ISO_NAME}"
echo ""

# ── Step 1: Render autounattend.xml with build-time variables ────────────────

echo "[1/4] Rendering autounattend.xml..."
awk -v pw="${WINRM_PASSWORD}" -v ip="${BUILD_IP}" '
  function esc(x) { gsub(/&/, "\\\\&", x); return x }
  BEGIN { pw = esc(pw) }
  { gsub(/\$\{winrm_password\}/, pw); gsub(/\$\{build_ip\}/, ip); print }
' autounattend.pkrtpl.xml > "${WORK_DIR}/autounattend.xml"

echo "      Build IP substituted: ${BUILD_IP}"
echo "      Password substituted: (hidden)"

# ── Step 2: Copy helper scripts into the ISO staging directory ───────────────
# These scripts are referenced by FirstLogonCommands in autounattend.xml.
# They land on drive E: (the autounattend ISO drive) during WinPE.

echo "[2/4] Staging ISO contents..."
cp scripts/enable-winrm.ps1 "${WORK_DIR}/enable-winrm.ps1"

# The VirtIO guest agent script is NOT needed here — it runs as a Packer provisioner.
# Only enable-winrm.ps1 is called from autounattend FirstLogonCommands.

echo "      autounattend.xml"
echo "      enable-winrm.ps1"

# ── Step 3: Build the ISO ────────────────────────────────────────────────────
# Volume label MUST be OEMDRV — Windows PE looks for this label to auto-load
# the answer file. Any other label requires manual F6 driver loading.
#
# -J  = Joliet extensions (Windows-readable long filenames)
# -r  = Rock Ridge extensions (Linux-readable)
# -l  = Allow 31-char filenames
# -V  = Volume label (must be OEMDRV for auto-detection)

echo "[3/4] Building ISO with genisoimage..."
genisoimage \
  -J \
  -r \
  -l \
  -V "OEMDRV" \
  -o "${ISO_NAME}" \
  "${WORK_DIR}/"

ISO_SIZE=$(du -sh "${ISO_NAME}" | cut -f1)
echo "      Built: ${ISO_NAME} (${ISO_SIZE})"

# ── Step 4: Upload to Proxmox ─────────────────────────────────────────────────

echo "[4/4] Uploading to Proxmox (root@${PROXMOX_HOST})..."
scp "${ISO_NAME}" "root@${PROXMOX_HOST}:${PROXMOX_ISO_PATH}/${ISO_NAME}"
echo "      Uploaded: ${PROXMOX_ISO_PATH}/${ISO_NAME}"

# ── Cleanup ──────────────────────────────────────────────────────────────────

rm -rf "${WORK_DIR}"
echo ""
echo "=== Done ==="
echo ""
echo "Next steps:"
echo "  1. Verify ISO is visible in Proxmox: local:iso/${ISO_NAME}"
echo "  2. Update credentials.auto.pkrvars.hcl if BUILD_IP or password changed"
echo "  3. Run: packer init . && packer build ."
