#!/usr/bin/env bash
# ============================================================================
# wait-for-vm-stopped.sh: Packer shell-local provisioner (runs on the Packer
# host, not in the guest) for the Windows templates.
# ============================================================================
# The last guest provisioner (scripts/sysprep.ps1) starts sysprep
# /generalize /oobe /shutdown in a scheduled task and returns, because
# /generalize resets the network and cuts off WinRM. This script then polls the
# Proxmox API until the VM is stopped, so Packer only converts it to a template
# after sysprep has finished and powered it off. The builder's own
# "Stopping VM" step is a no-op on a stopped VM.
#
# Environment (set by the template's shell-local "env" block):
#   PROXMOX_URL           e.g. https://10.0.0.2:8006/api2/json
#   PROXMOX_TOKEN_ID      e.g. packer@pve!packer-token (Packer proxmox_username)
#   PROXMOX_TOKEN_SECRET  Packer proxmox_token (never printed)
#   PROXMOX_NODE          Proxmox node name
#   PROXMOX_SKIP_TLS      "true" to skip TLS verification (self-signed lab cert)
#   VM_ID                 the build VM's id
#   WAIT_TIMEOUT_SECONDS  optional, default 1800
#
# If it times out, sysprep most likely failed and the VM is still on: open its
# console and read C:\Windows\System32\Sysprep\Panther\setuperr.log.
# ============================================================================
set -euo pipefail

: "${PROXMOX_URL:?PROXMOX_URL is required}"
: "${PROXMOX_TOKEN_ID:?PROXMOX_TOKEN_ID is required}"
: "${PROXMOX_TOKEN_SECRET:?PROXMOX_TOKEN_SECRET is required}"
: "${PROXMOX_NODE:?PROXMOX_NODE is required}"
: "${VM_ID:?VM_ID is required}"

timeout="${WAIT_TIMEOUT_SECONDS:-1800}"
interval=15
url="${PROXMOX_URL%/}/nodes/${PROXMOX_NODE}/qemu/${VM_ID}/status/current"

curl_opts=(--silent --show-error --fail --max-time 20)
if [ "${PROXMOX_SKIP_TLS:-false}" = "true" ]; then
  curl_opts+=(--insecure)
fi

# The token goes in a header read from a file descriptor, so it is not on any
# command line (printf is a shell builtin).
query_status() {
  curl "${curl_opts[@]}" \
    -H @<(printf 'Authorization: PVEAPIToken=%s=%s\n' "${PROXMOX_TOKEN_ID}" "${PROXMOX_TOKEN_SECRET}") \
    "${url}"
}

echo "Waiting for VM ${VM_ID} to power off after sysprep (timeout ${timeout}s)..."
elapsed=0
api_ok=false
while :; do
  if body="$(query_status 2>/dev/null)"; then
    api_ok=true
    if printf '%s' "${body}" | grep -Eq '"status" *: *"stopped"'; then
      echo "VM ${VM_ID} is stopped after ${elapsed}s: sysprep finished."
      exit 0
    fi
  else
    api_ok=false
    echo "  Proxmox API query failed; retrying."
  fi

  if [ "${elapsed}" -ge "${timeout}" ]; then
    if [ "${api_ok}" = "true" ]; then
      echo "ERROR: VM ${VM_ID} still running after ${timeout}s. Sysprep probably failed;" >&2
      echo "       check C:\\Windows\\System32\\Sysprep\\Panther\\setuperr.log on its console." >&2
    else
      echo "ERROR: could not read VM ${VM_ID}'s status from ${url} (reachability, TLS or" >&2
      echo "       token permissions; VM.Audit is needed)." >&2
    fi
    exit 1
  fi

  sleep "${interval}"
  elapsed=$((elapsed + interval))
done
