# ============================================================================
# ESXi 8.0 Kickstart — Unattended Install for Packer
# ============================================================================
# This is the ESXi equivalent of autounattend.xml. The ESXi installer fetches
# this file via Packer's built-in HTTP server during boot (ks= boot option).
#
# Key differences from Windows/Ubuntu:
#   - No partitioning config needed — ESXi manages its own VMFS layout
#   - Network is configured inline (no separate answer file)
#   - Post-install customization happens in %firstboot (runs once after reboot)
#   - SSH must be explicitly enabled (disabled by default in ESXi)
# ============================================================================

# Accept the VMware EULA
vmaccepteula

# Set root password (used by Packer SSH communicator to connect after install)
rootpw __ROOT_PASSWORD__

# Install to the first disk, overwriting any existing VMFS
# ESXi handles its own partitioning — you don't specify partitions like Windows
install --firstdisk --overwritevmfs

# Network config — static IP so Packer knows where to SSH after install
# This IP is only used during the Packer build. The deployed clone will
# get a new IP via esxcli in the OpenTofu config.
network --bootproto=static --device=vmnic0 --ip=10.0.0.55 --netmask=255.255.255.0 --gateway=10.0.0.1 --nameserver=10.0.0.1 --hostname=esxi-template

# Reboot after install (Packer waits for SSH to come back up)
reboot

# ============================================================================
# %firstboot — Runs once on the first boot after installation
# ============================================================================
# This is where we enable SSH and configure ESXi for template use.
# Think of it like Windows FirstLogonCommands but for ESXi.
# ============================================================================
%firstboot --interpreter=busybox

# --- Enable and start SSH ---
# ESXi disables SSH by default (security). We need it for:
#   1. Packer to connect and run provisioners
#   2. OpenTofu to configure the deployed clone (IP change, etc.)
vim-cmd hostsvc/enable_ssh
vim-cmd hostsvc/start_ssh

# --- Suppress the SSH warning in vSphere Client ---
# Without this, vSphere shows a yellow "SSH is enabled" banner.
# In a lab/automation context, SSH is expected — suppress the noise.
esxcli system settings advanced set -o /UserVars/SuppressShellWarning -i 1

# --- Enable ESXi Shell (local console access) ---
# Useful for troubleshooting if SSH isn't working.
vim-cmd hostsvc/enable_esx_shell
vim-cmd hostsvc/start_esx_shell

# --- Disable Checksum Offload (CSO) on vmnic0 ---
# Known issue with Proxmox's vmxnet3 emulation: ESXi's checksum offload
# doesn't work correctly, causing dropped packets and connectivity issues.
# Disabling CSO forces ESXi to compute checksums in software, which is
# slightly slower but 100% reliable in nested environments.
localcli network nic cso set -e 0 -n vmnic0

# --- Open firewall for outbound HTTP/HTTPS ---
# Needed so ESXi can talk to vCenter, download VIBs, etc.
esxcli network firewall ruleset set -e true -r httpClient
