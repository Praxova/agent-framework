# ============================================================================
# Nested ESXi 8.0 — Packer Template for Proxmox
# ============================================================================
# Builds an ESXi 8.0U3 template for nested virtualization on Proxmox.
# The resulting template is cloned by OpenTofu to create the lab ESXi host
# that runs vCenter + Horizon desktop VMs.
#
# KEY DIFFERENCES FROM WINDOWS/UBUNTU TEMPLATES:
#   - Kickstart (ks.cfg) instead of autounattend.xml or cloud-init
#   - SATA disk — ESXi has no VirtIO storage drivers
#   - vmxnet3 NIC — ESXi 8.0 dropped e1000; vmxnet3 + CSO disable works
#   - SSH communicator — ESXi has built-in SSH (enabled in kickstart)
#   - No cloud-init drive — ESXi doesn't support cloud-init
#   - CPU must be "host" to expose VMX flags for nested virtualization
#
# Usage:
#   packer init .
#   packer validate -var-file="esxi-8.pkrvars.hcl" .
#   packer build -var-file="esxi-8.pkrvars.hcl" .
# ============================================================================

packer {
  required_plugins {
    proxmox = {
      version = ">= 1.2.2"
      source  = "github.com/hashicorp/proxmox"
    }
  }
}

# ============================================================================
# Variables
# ============================================================================

variable "proxmox_url" {
  type        = string
  description = "Proxmox API URL (e.g. https://10.0.0.2:8006/api2/json)"
}

variable "proxmox_token_id" {
  type        = string
  description = "Proxmox API token ID (e.g. tofu@pve!automation)"
}

variable "proxmox_token_secret" {
  type        = string
  sensitive   = true
  description = "Proxmox API token secret"
}

variable "proxmox_node" {
  type        = string
  default     = "pve"
  description = "Proxmox node name that builds the template"
}

variable "proxmox_skip_tls" {
  type    = bool
  default = true
}

variable "vm_id" {
  type    = number
  default = 9020
}

variable "vm_name" {
  type    = string
  default = "esxi-8-template"
}

variable "iso_file" {
  type    = string
  default = "local:iso/VMware-VMvisor-Installer-8.0U3-24022510.x86_64.iso"
}

variable "vm_storage" {
  type    = string
  default = "local-lvm"
}

# Disk sized for template only. OpenTofu clone can resize if needed.
# 200GB is the target for the deployed host (VCSA + desktop VMs).
variable "disk_size" {
  type    = string
  default = "200G"
}

# Build-time resources. The deployed clone (VM 300) will get 32GB/8 cores
# via OpenTofu. Template only needs enough to install.
variable "cores" {
  type    = number
  default = 2
}

variable "memory" {
  type    = number
  default = 8192
}

variable "bridge" {
  type    = string
  default = "vmbr0"
}

# Build IP — must match the --ip value in ks.cfg.tpl. Must not conflict with other build VMs.
variable "build_ip" {
  type        = string
  default     = "10.0.0.55"
  description = "Static build-time IP of the ESXi VM (reference-lab layout); must match ks.cfg.tpl"
}

variable "root_password" {
  type        = string
  sensitive   = true
  description = "Temporary ESXi root password used only during the build. Must match the password baked into the kickstart ISO by build-ks-iso.sh."
}

variable "iso_storage_pool" {
  type        = string
  default     = "local"
  description = "Proxmox storage pool holding ISO images (the kickstart ISO is read from here)"
}

variable "ks_iso_file" {
  type        = string
  default     = "local:iso/esxi-ks.iso"
  description = "Proxmox path of the pre-built kickstart ISO (see build-ks-iso.sh)"
}

# ============================================================================
# Source — Proxmox ISO Builder (ESXi)
# ============================================================================

source "proxmox-iso" "esxi" {
  # --- Proxmox connection ---
  proxmox_url              = var.proxmox_url
  username                 = var.proxmox_token_id
  token                    = var.proxmox_token_secret
  node                     = var.proxmox_node
  insecure_skip_tls_verify = var.proxmox_skip_tls

  # --- VM identity ---
  vm_id                = var.vm_id
  vm_name              = var.vm_name
  template_description = "ESXi 8.0U3 nested host for Horizon lab. Packer ${timestamp()}"

  # --- Hardware ---
  # os = "other" because ESXi isn't Linux or Windows — Proxmox needs this
  # to avoid injecting incompatible device drivers.
  os      = "other"
  bios    = "seabios"
  machine = "q35"
  cores   = var.cores
  memory  = var.memory

  # cpu_type = "host" is CRITICAL for nested virtualization.
  # This passes through the physical CPU's VMX/SVM flags so ESXi can
  # run VMs inside itself. Without this, any attempt to power on a VM
  # inside ESXi will fail with "hardware virtualization not available."
  cpu_type = "host"

  # --- Disk ---
  # SATA, not VirtIO/SCSI — ESXi doesn't ship with VirtIO drivers.
  # ESXi has native AHCI/SATA support. It will create a VMFS datastore
  # on this disk automatically during install.
  disks {
    storage_pool = var.vm_storage
    disk_size    = var.disk_size
    type         = "sata"
    format       = "raw"
  }

  # --- Network ---
  # vmxnet3 — ESXi 8.0 DROPPED the legacy e1000 driver entirely.
  # e1000 will show "No Network Adapters" during install.
  # Proxmox can emulate vmxnet3, which ESXi 8 recognizes natively.
  # NOTE: After install, CSO (checksum offload) must be disabled on vmnic0
  # or networking may be unreliable. This is handled in the %firstboot
  # section of the kickstart.
  network_adapters {
    model    = "vmxnet3"
    bridge   = var.bridge
    firewall = false
  }

  # --- No cloud-init ---
  # ESXi doesn't support cloud-init. IP configuration is handled by the
  # kickstart during install, and changed post-clone via esxcli over SSH.

  # --- Boot ISO ---
  iso_file = var.iso_file

  # --- Kickstart delivery via pre-built CD-ROM ---
  # ESXi needs network to fetch a kickstart via HTTP, but there's no DHCP
  # on 10.0.0.0/24 (all static IPs). The Packer cd_files approach also
  # fails due to API upload permissions. Solution: pre-build the ISO with
  # genisoimage and upload to Proxmox, same pattern as ws2022-autounattend.iso.
  #
  # To rebuild:  ROOT_PASSWORD='<BUILD_ROOT_PASSWORD>' ./build-ks-iso.sh
  additional_iso_files {
    type             = "sata"
    index            = 1
    iso_storage_pool = var.iso_storage_pool
    iso_file         = var.ks_iso_file
    unmount          = true
  }

  # --- Boot command ---
  # ESXi's bootloader shows a menu with a countdown timer.
  # Shift+O opens the boot options editor where we append the kickstart URL.
  boot = "order=sata0;ide2;sata1"
  # ESXi 8 boot menu countdown is ~5 seconds. Keystrokes must arrive
  # DURING the countdown, not after. 3s gives the bootloader time to
  # render but catches it before the countdown expires.
  boot_wait = "3s"

  boot_command = [
    # ESXi 8 uses the SYSLINUX bootloader — Tab edits boot options
    # (NOT Shift+O, which was the legacy ESXi bootloader).
    "<tab>",
    # Append kickstart source pointing to the CD-ROM
    # ks=cdrom:/KS.CFG searches all mounted CD-ROMs for the file.
    " ks=cdrom:/KS.CFG",
    # Boot with the modified options
    "<enter>"
  ]

  # --- SSH communicator ---
  # ESXi has a built-in SSH server (enabled in %firstboot of the kickstart).
  # After install + reboot, ESXi comes up at the build IP and Packer connects.
  communicator           = "ssh"
  ssh_host               = var.build_ip
  ssh_username           = "root"
  ssh_password           = var.root_password
  ssh_timeout            = "20m"
  ssh_handshake_attempts = 30
}

# ============================================================================
# Build
# ============================================================================

build {
  name    = "esxi-8"
  sources = ["source.proxmox-iso.esxi"]

  # --- Verify ESXi installed correctly ---
  provisioner "shell" {
    inline = [
      "echo '=== ESXi Build Verification ==='",
      "vmware -v",
      "esxcli system hostname get",
      "esxcli network ip interface ipv4 get",
      "esxcli storage filesystem list",
      "echo '=== ESXi verification complete ==='"
    ]
  }

  # --- Configure NTP (optional but recommended for vCenter) ---
  provisioner "shell" {
    inline = [
      "echo '=== Configuring NTP ==='",
      "esxcli system ntp set --server=pool.ntp.org",
      "esxcli system ntp set --enabled=true",
      "echo 'NTP configured.'"
    ]
  }
}
