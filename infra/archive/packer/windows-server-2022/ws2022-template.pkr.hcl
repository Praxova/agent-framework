packer {
  required_plugins {
    proxmox = {
      version = ">= 1.1.0"
      source  = "github.com/hashicorp/proxmox"
    }
  }
}

# ──────────────────────────────────────────────
# Variables
# ──────────────────────────────────────────────

variable "proxmox_url" {
  type    = string
  default = "https://10.0.0.2:8006/api2/json"
}

variable "proxmox_token_id" {
  type = string
}

variable "proxmox_token_secret" {
  type      = string
  sensitive = true
}

variable "iso_file" {
  type    = string
  default = "local:iso/SERVER_EVAL_x64FRE_en-us.iso"
}

variable "vm_id" {
  type    = number
  default = 9000
}

variable "vm_name" {
  type    = string
  default = "ws2022-template"
}

variable "vm_memory" {
  type    = number
  default = 8192
}

variable "vm_cores" {
  type    = number
  default = 4
}

variable "disk_size" {
  type    = string
  default = "60G"
}

variable "winrm_username" {
  type    = string
  default = "Administrator"
}

variable "winrm_password" {
  type      = string
  sensitive = true
  }

# ──────────────────────────────────────────────
# Source: Proxmox ISO Builder
# ──────────────────────────────────────────────

source "proxmox-iso" "ws2022" {
  # Proxmox connection
  proxmox_url              = var.proxmox_url
  username                 = var.proxmox_token_id
  token                    = var.proxmox_token_secret
  insecure_skip_tls_verify = true
  node                     = "pia-dev"

  # VM settings
  vm_id                = var.vm_id
  vm_name              = var.vm_name
  template_description = "Windows Server 2022 Standard - Built by Packer on ${timestamp()}"

  # Hardware - matches our tested manual config
  os           = "win10"
  bios         = "seabios"
  cpu_type     = "host"
  cores        = var.vm_cores
  memory       = var.vm_memory
  machine      = "pc"

  # IDE disk - VirtIO/SCSI had driver issues
  disks {
    type              = "ide"
    disk_size         = var.disk_size
    storage_pool      = "local-lvm"
    format            = "raw"
  }

  # e1000 NIC - Windows has native drivers (no VirtIO driver needed)
  network_adapters {
    model    = "e1000"
    bridge   = "vmbr0"
    firewall = false
  }

  # Boot ISOs
  iso_file = var.iso_file

  # Packer builds this ISO on the fly from our local autounattend.xml
  additional_iso_files {
    cd_files = [
      "./autounattend.xml"
    ]
    cd_label         = "OEMDRV"
    iso_storage_pool = "local"
    unmount          = true
  }
    additional_iso_files {
    device           = "sata0"
    iso_file         = "local:iso/virtio-win-0.1.285.iso"
    unmount          = true
  }

  # Boot config
  boot      = "order=ide2"
  boot_wait = "5s"

  # WinRM communicator - matches what autounattend.xml configured
  communicator   = "winrm"
  winrm_username = var.winrm_username
  winrm_password = var.winrm_password
  winrm_timeout  = "60m"
  winrm_insecure = true
  winrm_use_ssl  = false
  winrm_host     = "10.0.0.90"

  # Convert to template when done
  template_name = var.vm_name
}

# ──────────────────────────────────────────────
# Build
# ──────────────────────────────────────────────

build {
  sources = ["source.proxmox-iso.ws2022"]

  # Basic validation that we're connected and the OS is right
  provisioner "powershell" {
    inline = [
      "Write-Host '=== Packer Connected ==='",
      "Write-Host \"Computer: $env:COMPUTERNAME\"",
      "Write-Host \"OS: $((Get-ComputerInfo).WindowsProductName)\"",
      "Write-Host \"WinRM: $(Get-Service WinRM | Select -Expand Status)\"",
      "Write-Host '=== Build will continue with provisioners ==='"
    ]
  }
  # Install VirtIO drivers + QEMU Guest Agent
  provisioner "powershell" {
    script = "./scripts/install-virtio.ps1"
  }
  # Placeholder for future provisioners:
  # - Install VirtIO drivers
  # - Install QEMU Guest Agent
  # - Windows Update
  # - Install base apps (Chocolatey, Chrome, etc.)
  # - Sysprep
  
   # Copy sysprep answer file
  provisioner "file" {
    source      = "sysprep-unattend.xml"
    destination = "C:\\Windows\\Temp\\sysprep-unattend.xml"
  }

  # Run sysprep as final step — template will be generalized
  provisioner "powershell" {
    inline = [
      "Write-Host 'Running Sysprep...'",
      "& C:\\Windows\\System32\\Sysprep\\sysprep.exe /generalize /oobe /shutdown /unattend:C:\\Windows\\Temp\\sysprep-unattend.xml",
      "Start-Sleep -Seconds 30"
    ]
  } 
  
}
