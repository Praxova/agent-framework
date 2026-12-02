#!/bin/bash
# Render http/ks.cfg.tpl (injecting the build-time root password) and build the
# kickstart ISO that the Packer template mounts. Optionally uploads it to Proxmox.
#
#   ROOT_PASSWORD='<BUILD_ROOT_PASSWORD>' ./build-ks-iso.sh
#   ROOT_PASSWORD='...' PROXMOX_HOST=root@10.0.0.2 ./build-ks-iso.sh   # also upload
#
# ROOT_PASSWORD must equal root_password in credentials.auto.pkrvars.hcl.
set -euo pipefail
: "${ROOT_PASSWORD:?Set ROOT_PASSWORD (must match root_password in credentials.auto.pkrvars.hcl)}"
DIR="$(cd "$(dirname "$0")" && pwd)"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
# Use awk (not sed) so special characters in the password are not interpreted.
awk -v pw="$ROOT_PASSWORD" 'BEGIN { gsub(/&/, "\\\\&", pw) } { gsub(/__ROOT_PASSWORD__/, pw); print }' "$DIR/http/ks.cfg.tpl" > "$WORK/ks.cfg"
genisoimage -quiet -o "$DIR/esxi-ks.iso" -V KSCD -J -R "$WORK/ks.cfg"
echo "Built $DIR/esxi-ks.iso"
if [ -n "${PROXMOX_HOST:-}" ]; then
  scp "$DIR/esxi-ks.iso" "${PROXMOX_HOST}:${PROXMOX_ISO_DIR:-/var/lib/vz/template/iso}/"
fi
