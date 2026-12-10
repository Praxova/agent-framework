# ============================================================================
# Packer — Windows Server 2022 Core Template for Proxmox
# ============================================================================
# Builds a golden base image: patched, VirtIO drivers, QEMU agent, WinRM ready,
# generalized with sysprep (fresh SID per clone; clones boot on
# clone_bootstrap_ip, not on the build IP).
# Usage: packer build -var "proxmox_token=YOUR-TOKEN" .
# ============================================================================

# The password is written into the sysprep answer file; escape XML special characters.
local "winrm_password_xml" {
  expression = replace(replace(replace(var.winrm_password, "&", "&amp;"), "<", "&lt;"), ">", "&gt;")
  sensitive  = true
}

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

  # --- VirtIO drivers ISO (ide3, same layout as the working Windows 11 template) ---
  # WinPE loads vioscsi from it (autounattend DriverPaths) so Setup can see the
  # SCSI disk; install-virtio-guest-agent.ps1 installs the rest after boot.
  # It was on sata1, where WinPE did not pick up the driver and Setup failed
  # with "could not apply the unattend answer file's <DiskConfiguration>".
  additional_iso_files {
    type     = "ide"
    index    = 3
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

  # Step 3: OpenSSH Server, so OpenTofu (1.13+, no WinRM provisioners) can reach
  # the clones over SSH. After the last restart on purpose: sshd is set to
  # Automatic but never started here, so no host keys are baked into the template.
  provisioner "powershell" {
    script = "${path.root}/../shared/install-openssh-server.ps1"
    # Add-WindowsCapability downloads from Windows Update, which refuses a remote
    # WinRM session ("Access is denied"). elevated_* makes Packer run the script
    # through a scheduled task as a local logon instead.
    elevated_user     = var.winrm_username
    elevated_password = var.winrm_password
  }

  # Step 4: Upload the post-clone answer file, then clean up and sysprep.
  # The file provisioner renders sysprep-unattend.pkrtpl.xml and uploads it to
  # C:\Windows\Temp\. sysprep.ps1 moves it to C:\Windows\Panther\unattend.xml
  # before cleaning Temp, then starts sysprep /generalize /oobe /shutdown in a
  # scheduled task and returns (sysprep's network reset cuts off WinRM, so it
  # cannot be waited on over WinRM). The shell-local step polls the Proxmox API
  # until sysprep has powered the VM off; the builder then converts it to
  # template var.vm_id. Every clone boots into OOBE with this answer file and
  # comes up on clone_bootstrap_ip with WinRM enabled (see variables.pkr.hcl for
  # the values that must match OpenTofu).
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
    script = "${path.root}/scripts/sysprep.ps1"
    # sysprep.ps1 empties C:\Windows\Temp, which deletes the env-vars file
    # Packer's own cleanup command loads, so that cleanup would fail (harmlessly)
    # with "packer-ps-env-vars-....ps1 is not recognized". Nothing is left to clean.
    skip_clean = true
  }

  # Runs on the Packer host: wait until sysprep powers the VM off. The token is
  # passed in the environment and sent as a header, never printed.
  provisioner "shell-local" {
    execute_command = ["/bin/bash", "-c", "{{.Vars}} /bin/bash {{.Script}}"]
    script          = "${path.root}/../shared/wait-for-vm-stopped.sh"
    env = {
      PROXMOX_URL          = var.proxmox_url
      PROXMOX_TOKEN_ID     = var.proxmox_username
      PROXMOX_TOKEN_SECRET = var.proxmox_token
      PROXMOX_NODE         = var.proxmox_node
      PROXMOX_SKIP_TLS     = var.proxmox_skip_tls ? "true" : "false"
      VM_ID                = "${var.vm_id}"
    }
  }
}
