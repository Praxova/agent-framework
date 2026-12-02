# ============================================================================
# Packer — Windows Server 2022 Core Template for Proxmox
# ============================================================================
# Builds a golden base image: patched, VirtIO drivers, QEMU agent, WinRM ready
# Usage: packer build -var "proxmox_token=YOUR-TOKEN" .
# ============================================================================

packer {
  required_plugins {
    proxmox = {
      version = ">= 1.2.0"
      source  = "github.com/hashicorp/proxmox"
    }
    windows-update = {
      version = ">= 0.16.0"
      source  = "github.com/rgl/windows-update"
    }
  }
}

# ============================================================================
# Source — Proxmox ISO Builder
# ============================================================================

source "proxmox-iso" "ws2022-core" {
  # --- Proxmox Connection ---
  proxmox_url              = var.proxmox_url
  username                 = var.proxmox_username
  token                    = var.proxmox_token
  node                     = var.proxmox_node
  insecure_skip_tls_verify = var.proxmox_skip_tls

  # --- VM Settings ---
  vm_id                = var.vm_id
  vm_name              = var.template_name
  template_description = var.template_description
  qemu_agent           = true

  # --- Hardware ---
  cores  = var.vm_cores
  memory = var.vm_memory

  scsi_controller = "virtio-scsi-single"

  disks {
    type         = "scsi"
    disk_size    = var.vm_disk_size
    storage_pool = var.storage_pool
    format       = "raw"
  }

  network_adapters {
    model    = "e1000"
    bridge   = var.bridge
    firewall = false
  }

  # --- Boot ISO (Windows Server 2022) ---
  boot_iso {
    iso_file = var.windows_iso
  }

  # --- VirtIO drivers ISO (sata1 — installed by provisioner after boot) ---
  additional_iso_files {
    type     = "sata"
    index    = 1
    iso_file = var.virtio_iso
    unmount  = true
  }

  # --- Autounattend + scripts (pre-built ISO, ide0 for Windows PE visibility) ---
  additional_iso_files {
    type     = "ide"
    index    = 0
    iso_file = var.answer_iso
    unmount  = true
  }

  # --- Communicator (WinRM) ---
  communicator   = "winrm"
  winrm_username = var.winrm_username
  winrm_password = var.winrm_password
  winrm_timeout  = "30m"
  winrm_insecure = true
  winrm_use_ssl  = false
  winrm_host     = var.build_ip

  # --- Boot ---
  boot      = "order=ide2;scsi0;net0"
  boot_wait = "5s"
  boot_command = [
    "<spacebar><spacebar>"
  ]
}

# ============================================================================
# Build — Provisioners
# ============================================================================

build {
  name    = "ws2022-core"
  sources = ["source.proxmox-iso.ws2022-core"]

  # Step 1: Install VirtIO guest agent + drivers
  provisioner "powershell" {
    script = "${path.root}/scripts/install-virtio-guest-agent.ps1"
  }

  # Step 2: Windows Updates (this takes a while)
  provisioner "windows-update" {
    search_criteria = "IsInstalled=0"
    filters = [
      "exclude:$_.Title -like '*Preview*'",
      "include:$true",
    ]
    update_limit = 25
  }

  # Reboot after updates
  provisioner "windows-restart" {
    restart_timeout = "30m"
  }

  # Second pass of updates (some updates unlock others)
  provisioner "windows-update" {
    search_criteria = "IsInstalled=0"
    filters = [
      "exclude:$_.Title -like '*Preview*'",
      "include:$true",
    ]
    update_limit = 25
  }

  provisioner "windows-restart" {
    restart_timeout = "30m"
  }

  # Step 3: Cleanup and generalize
  provisioner "powershell" {
    script = "${path.root}/scripts/cleanup.ps1"
  }
}
