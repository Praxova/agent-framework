# windows-11.pkr.hcl
# ===================
# Packer template for Windows 11 Pro gold image on Proxmox
#
# Key differences from windows-server-2022.pkr.hcl:
#   - machine_type = "q35"  (required for TPM 2.0 emulation)
#   - UEFI firmware (OVMF) instead of SeaBIOS
#   - tpm_device block for emulated TPM 2.0
#   - EFI disk for OVMF NVRAM storage
#   - SCSI disk with VirtIO-SCSI controller (IDE is unreliable with OVMF)
#   - Template VM ID: 9001 (WS2022 template is 9000)
#
# Build:
#   packer init .
#   packer validate .
#   packer build .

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

# ─── Variables ────────────────────────────────────────────────────────────────
# Secrets come from credentials.auto.pkrvars.hcl (gitignored).
# Non-secret overrides can go in win11.pkrvars.hcl.

variable "proxmox_url" {
  type        = string
  description = "Proxmox API URL — e.g. https://10.0.0.2:8006/api2/json"
}

variable "proxmox_username" {
  type        = string
  description = "Proxmox API token ID — e.g. tofu@pve!automation"
}

variable "proxmox_token" {
  type        = string
  description = "Proxmox API token secret (UUID)"
  sensitive   = true
}

variable "proxmox_node" {
  type        = string
  default     = "pve"
  description = "Proxmox node name where the template will be built"
}

# winrm_password is also rendered into sysprep-unattend.pkrtpl.xml, so it is the
# Administrator password every clone starts with. It MUST equal OpenTofu
# windows_admin_password (infra/opentofu/variables.tf).
variable "winrm_password" {
  type        = string
  description = "Administrator password for the build (baked into autounattend ISO) and for fresh clones. Must equal OpenTofu windows_admin_password."
  sensitive   = true
}

variable "win11_iso_file" {
  type        = string
  default     = "local:iso/Win11_24H2_English_x64.iso"
  description = "Proxmox datastore path to the Windows 11 ISO"
}

variable "virtio_iso_file" {
  type        = string
  default     = "local:iso/virtio-win-0.1.285.iso"
  description = "Proxmox datastore path to the VirtIO drivers ISO"
}

variable "autounattend_iso_file" {
  type        = string
  default     = "local:iso/win11-autounattend.iso"
  description = "Proxmox datastore path to the pre-built autounattend ISO"
}

variable "vm_id" {
  type        = number
  default     = 9001
  description = "Proxmox VM ID for the Windows 11 template (WS2022 uses 9000)"
}

variable "disk_size" {
  type        = string
  default     = "60G"
  description = "OS disk size — 60G is sufficient for Win11 + Chocolatey + future agent installs"
}

variable "memory" {
  type        = number
  default     = 4096
  description = "RAM in MB for the build VM (Windows 11 minimum is 4GB)"
}

variable "cores" {
  type        = number
  default     = 2
  description = "vCPU cores for the build VM"
}

variable "build_ip" {
  type        = string
  default     = "10.0.0.90"
  description = "Static IP set by autounattend — Packer connects here via WinRM"
}

# ─── Post-clone bootstrap network (baked into sysprep-unattend.xml) ──────────
# Every clone of this template boots on these values until OpenTofu's
# setup-member.ps1 moves it to its final IP.
#
# MUST MATCH OpenTofu (infra/opentofu/variables.tf):
#   clone_bootstrap_ip  == template_ip   (OpenTofu connects here first)
#   winrm_password      == windows_admin_password
# The WS2022 template (infra/packer/windows-server-2022) has the same variables
# and must use the same clone_bootstrap_ip, because OpenTofu has one template_ip.
# Note: build_ip above defaults to the same address, so don't build this template
# while a fresh clone is still on the bootstrap IP.

variable "clone_bootstrap_ip" {
  type        = string
  default     = "10.0.0.90"
  description = "Static IP every clone takes on first boot (OOBE). Must equal OpenTofu template_ip."
}

variable "clone_bootstrap_prefix" {
  type        = number
  default     = 24
  description = "Prefix length for clone_bootstrap_ip (e.g. 24 for /24)"
}

variable "clone_bootstrap_gateway" {
  type        = string
  default     = "10.0.0.1"
  description = "Default gateway for clones on the bootstrap IP"
}

variable "clone_bootstrap_dns" {
  type        = string
  default     = "8.8.8.8"
  description = "DNS server for clones on the bootstrap IP"
}

# The password is written into the sysprep answer file; escape XML special characters.
local "winrm_password_xml" {
  expression = replace(replace(replace(var.winrm_password, "&", "&amp;"), "<", "&lt;"), ">", "&gt;")
  sensitive  = true
}

variable "bridge" {
  type        = string
  default     = "vmbr0"
  description = "Proxmox network bridge for the build VM"
}

variable "iso_storage_pool" {
  type        = string
  default     = "local"
  description = "Proxmox storage pool holding ISO images"
}

variable "storage_pool" {
  type        = string
  default     = "local-lvm"
  description = "Proxmox storage pool for VM disk and TPM state"
}

# ─── Source ───────────────────────────────────────────────────────────────────

source "proxmox-iso" "windows-11" {

  # Proxmox connection
  proxmox_url              = var.proxmox_url
  username                 = var.proxmox_username
  token                    = var.proxmox_token
  node                     = var.proxmox_node
  insecure_skip_tls_verify = true
  task_timeout             = "5m" # TPM + EFI dual storage allocation can be slow

  # Template metadata
  vm_id                = var.vm_id
  vm_name              = "win11-template"
  template_description = "Windows 11 Pro gold image — built by Packer on ${formatdate("YYYY-MM-DD", timestamp())}. Chocolatey pre-installed. Domain-join ready."

  # ── Machine type ──
  # q35 for Win11 compatibility. No vTPM during build — Horizon adds it at pool
  # creation for instant clones. SeaBIOS avoids OVMF boot-order issues entirely.
  machine = "q35"

  # ── CPU ──
  cpu_type = "host"
  cores    = var.cores

  # ── Memory ──
  memory = var.memory

  # ── OS disk ──
  # VirtIO-SCSI is preferred with UEFI/q35. We use scsi0 + virtio-scsi-pci controller.
  # This is different from WS2022 which uses ide0 (SeaBIOS doesn't need the controller shim).
  # VirtIO storage drivers are installed by install-virtio.ps1 after first boot.
  disks {
    disk_size    = var.disk_size
    storage_pool = var.storage_pool
    type         = "scsi"
    format       = "raw"
  }

  # ── SCSI controller ──
  scsi_controller = "virtio-scsi-single"

  # ── Network ──
  # e1000 has native Windows drivers — no VirtIO network driver needed at install time.
  # VirtIO network drivers are installed post-boot by install-virtio.ps1.
  network_adapters {
    model  = "e1000"
    bridge = var.bridge
  }

  # ── Boot ISO (Windows 11) ──
  # No type/index — plugin defaults to ide2, exactly like the working WS2022 template.
  boot_iso {
    iso_file         = var.win11_iso_file
    iso_storage_pool = var.iso_storage_pool
    unmount          = true
  }

  # ── Additional ISOs ──
  # VirtIO on ide3 (NOT sata) — OVMF probes all SATA devices before the boot
  # order takes effect, causing boot failures if VirtIO ISO is on sata1.
  # IDE devices are only tried in the explicit boot order, so ide3 is safe.
  additional_iso_files {
    iso_file         = var.virtio_iso_file
    iso_storage_pool = var.iso_storage_pool
    unmount          = true
    type             = "ide"
    index            = 3
  }

  # Autounattend on ide0 — low drive letter so WinPE reliably finds it
  additional_iso_files {
    iso_file         = var.autounattend_iso_file
    iso_storage_pool = var.iso_storage_pool
    unmount          = true
    type             = "ide"
    index            = 0
  }

  # ── Boot configuration ──
  boot         = "order=ide2;scsi0;net0"
  boot_command = ["<spacebar><spacebar>"]
  boot_wait    = "5s"

  # ── WinRM communicator ──
  # Packer uses WinRM (not SSH) for Windows. The autounattend FirstLogonCommands
  # configure WinRM and set the static build IP before Packer attempts to connect.
  communicator   = "winrm"
  winrm_username = "Administrator"
  winrm_password = var.winrm_password
  winrm_host     = var.build_ip
  winrm_use_ssl  = false
  winrm_insecure = true
  winrm_timeout  = "60m" # Windows 11 OOBE + first boot can be slow

  # ── Template conversion ──
  # Sysprep powers the VM off; after the last provisioner (shell-local wait for
  # "stopped") the Proxmox plugin converts it to a template.
  # OpenTofu clones this template for CLIENT01 and CLIENT02.
  template_name = "win11-template"
}

# ─── Build ────────────────────────────────────────────────────────────────────

build {
  name    = "windows-11-gold-image"
  sources = ["source.proxmox-iso.windows-11"]

  # ── Step 1: Verify WinRM connectivity ──
  # Runs immediately after Packer connects. Confirms OS identity and WinRM health.
  provisioner "powershell" {
    inline = [
      "Write-Host '=== Packer connected to Windows 11 build VM ==='",
      "Write-Host \"OS: $((Get-WmiObject Win32_OperatingSystem).Caption)\"",
      "Write-Host \"Build IP: $((Get-NetIPAddress -AddressFamily IPv4 | Where-Object {$_.IPAddress -ne '127.0.0.1'}).IPAddress)\"",
      "Write-Host 'WinRM: OK'",
    ]
  }

  # ── Step 2: Install VirtIO drivers ──
  # Installs VirtIO storage + network drivers and the QEMU Guest Agent.
  # The guest-tools.exe installer on the VirtIO ISO handles all drivers in one shot.
  # After this runs, the VM is ready for VirtIO disk/NIC on future boots.
  provisioner "powershell" {
    script = "scripts/install-virtio.ps1"
  }

  # ── Step 3: Windows Update (Pass 1) ──
  # The windows-update plugin handles update download, install, and reboot automatically.
  # Two passes catch updates that unlock additional updates (common with Win11 feature updates).
  provisioner "windows-update" {
    search_criteria = "IsInstalled=0"
    filters = [
      "exclude:$_.Title -like '*Preview*'",
      "include:$true",
    ]
    update_limit = 25
  }

  # ── Reboot after first update pass ──
  provisioner "windows-restart" {
    restart_timeout = "15m"
  }

  # ── Step 4: Windows Update (Pass 2) ──
  provisioner "windows-update" {
    search_criteria = "IsInstalled=0"
    filters = [
      "exclude:$_.Title -like '*Preview*'",
      "include:$true",
    ]
    update_limit = 25
  }

  provisioner "windows-restart" {
    restart_timeout = "15m"
  }

  # ── Step 5: Install Chocolatey ──
  # Installs Chocolatey package manager. The Praxova agent uses Chocolatey to install
  # applications on demand — no apps are pre-installed in the gold image.
  provisioner "powershell" {
    script = "scripts/install-chocolatey.ps1"
  }

  # ── Step 6: Disable Windows 11 consumer features ──
  # Removes bloatware, disables telemetry, and configures settings appropriate
  # for a managed enterprise/lab client. Does NOT remove Microsoft Store.
  provisioner "powershell" {
    script = "scripts/configure-win11.ps1"
  }

  # ── Step 6b: OpenSSH Server ──
  # OpenTofu 1.13+ has no WinRM provisioners, so it reaches the clones over SSH.
  # No restart follows, so sshd (Automatic) never starts in the build VM and no
  # host keys are baked into the template.
  provisioner "powershell" {
    script = "${path.root}/../shared/install-openssh-server.ps1"
    # Add-WindowsCapability downloads from Windows Update, which refuses a remote
    # WinRM session ("Access is denied"). elevated_* makes Packer run the script
    # through a scheduled task as a local logon instead.
    elevated_user     = "Administrator"
    elevated_password = var.winrm_password
  }

  # ── Step 7: Upload sysprep answer file, then run sysprep ──
  # The file provisioner uploads sysprep-unattend.xml to C:\Windows\Temp\.
  # The sysprep.ps1 script then copies it to C:\Windows\Panther\unattend.xml,
  # cleans up, then starts sysprep /generalize /oobe /shutdown in a scheduled
  # task and returns (sysprep's network reset cuts off WinRM, so it cannot be
  # waited on over WinRM). The shell-local step polls the Proxmox API until
  # sysprep has powered the VM off; the plugin then converts it to a template. When OpenTofu clones the template, the clone boots into OOBE and
  # consumes sysprep-unattend.xml: it sets clone_bootstrap_ip and enables WinRM.
  provisioner "file" {
    content = templatefile("${path.root}/sysprep-unattend.pkrtpl.xml", {
      winrm_password          = local.winrm_password_xml
      clone_bootstrap_ip      = var.clone_bootstrap_ip
      clone_bootstrap_prefix  = var.clone_bootstrap_prefix
      clone_bootstrap_gateway = var.clone_bootstrap_gateway
      clone_bootstrap_dns     = var.clone_bootstrap_dns
    })
    destination = "C:\\Windows\\Temp\\sysprep-unattend.xml"
  }

  provisioner "powershell" {
    script = "scripts/sysprep.ps1"
    # sysprep.ps1 empties C:\Windows\Temp, which deletes the env-vars file
    # Packer's own cleanup command loads, so that cleanup would fail (harmlessly)
    # with "packer-ps-env-vars-....ps1 is not recognized". Nothing is left to clean.
    skip_clean = true
  }

  # Runs on the Packer host: wait until sysprep powers the VM off. The token is
  # passed in the environment and sent as a header, never printed. TLS
  # verification is skipped to match insecure_skip_tls_verify above.
  provisioner "shell-local" {
    execute_command = ["/bin/bash", "-c", "{{.Vars}} /bin/bash {{.Script}}"]
    script          = "${path.root}/../shared/wait-for-vm-stopped.sh"
    env = {
      PROXMOX_URL          = var.proxmox_url
      PROXMOX_TOKEN_ID     = var.proxmox_username
      PROXMOX_TOKEN_SECRET = var.proxmox_token
      PROXMOX_NODE         = var.proxmox_node
      PROXMOX_SKIP_TLS     = "true"
      VM_ID                = "${var.vm_id}"
    }
  }

  post-processor "manifest" {
    output     = "packer-manifest.json"
    strip_path = true
  }
}
