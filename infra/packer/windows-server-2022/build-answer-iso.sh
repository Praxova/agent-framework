#!/bin/bash
# Build the answer file ISO for Windows unattended install
# This replaces Packer's cd_content which Windows PE can't reliably find
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="/tmp/packer-answer-iso"
ISO_NAME="ws2022-autounattend.iso"
PROXMOX_HOST="${PROXMOX_HOST:-root@10.0.0.2}"   # reference-lab Proxmox host; override for yours
PROXMOX_ISO_DIR="${PROXMOX_ISO_DIR:-/var/lib/vz/template/iso}"

# Build-time network for the template VM, baked into the answer ISO. Packer only
# needs the IP (build_ip in variables.pkr.hcl, which must equal BUILD_IP); the
# prefix, gateway and DNS exist only here.
# WINRM_PASSWORD has no default: it must equal winrm_password in credentials.auto.pkrvars.hcl.
: "${WINRM_PASSWORD:?Set WINRM_PASSWORD (must match winrm_password in credentials.auto.pkrvars.hcl)}"
BUILD_IP="${BUILD_IP:-10.0.0.250}"
BUILD_PREFIX="${BUILD_PREFIX:-24}"
BUILD_GATEWAY="${BUILD_GATEWAY:-10.0.0.1}"
# Public resolver by default, so Windows Update works without DNS in the lab.
BUILD_DNS="${BUILD_DNS:-8.8.8.8}"
if [ -n "${BUILD_NETMASK:-}" ]; then
  echo "WARNING: BUILD_NETMASK is ignored; set BUILD_PREFIX (e.g. 24) instead." >&2
fi

echo "==> Building answer file ISO..."
echo "    WinRM Password: ****"
echo "    Build IP: ${BUILD_IP}/${BUILD_PREFIX}"
echo "    Gateway:  ${BUILD_GATEWAY}"
echo "    DNS:      ${BUILD_DNS}"

# Clean and create staging directory
rm -rf "${BUILD_DIR}"
mkdir -p "${BUILD_DIR}"

# Render autounattend.pkrtpl.xml (replace ${...} placeholders). awk is used so special
# characters in the password (& \\ |) are not interpreted.
awk -v pw="${WINRM_PASSWORD}" -v ip="${BUILD_IP}" -v px="${BUILD_PREFIX}" -v gw="${BUILD_GATEWAY}" -v dns="${BUILD_DNS}" '
  function esc(x) { gsub(/&/, "\\\\&", x); return x }
  BEGIN { pw = esc(pw) }
  { gsub(/\$\{winrm_password\}/, pw); gsub(/\$\{build_ip\}/, ip); gsub(/\$\{build_prefix\}/, px); gsub(/\$\{build_gateway\}/, gw); gsub(/\$\{build_dns\}/, dns); print }
' "${SCRIPT_DIR}/autounattend.pkrtpl.xml" > "${BUILD_DIR}/autounattend.xml"

# Copy scripts
cp "${SCRIPT_DIR}/scripts/enable-winrm.ps1" "${BUILD_DIR}/"
cp "${SCRIPT_DIR}/scripts/install-virtio-guest-agent.ps1" "${BUILD_DIR}/"

echo "==> ISO contents:"
ls -la "${BUILD_DIR}/"

# Build ISO (Joliet for Windows compatibility, Rock Ridge for good measure)
genisoimage \
  -o "/tmp/${ISO_NAME}" \
  -joliet \
  -rock \
  -volid "OEMDRV" \
  "${BUILD_DIR}/"

echo "==> ISO created: /tmp/${ISO_NAME} ($(du -h /tmp/${ISO_NAME} | cut -f1))"

# Upload to Proxmox
echo "==> Uploading to Proxmox..."
scp "/tmp/${ISO_NAME}" "${PROXMOX_HOST}:${PROXMOX_ISO_DIR}/${ISO_NAME}"

echo "==> Verifying on Proxmox..."
ssh "${PROXMOX_HOST}" "ls -la ${PROXMOX_ISO_DIR}/${ISO_NAME}"

echo ""
echo "==> Done! ISO uploaded to Proxmox as: local:iso/${ISO_NAME}"
echo "    You can now run: packer build ."
