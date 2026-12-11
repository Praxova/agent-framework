# ============================================================================
# HORIZON-CS01 — Horizon Connection Server (VM 204)
# ============================================================================
# Windows Server 2022 domain-joined to montanifarms.com. Runs the Omnissa
# Horizon Connection Server, which provides the REST API, broker, and
# management plane for the Horizon environment.
#
# Pattern: Same as tool01.tf — clone WS2022 template, three-phase domain
# join via setup-member.ps1, then application install in a separate resource.
#
# Dependencies: DC01 must be promoted and healthy before this VM starts
# domain join. That is guaranteed transitively: this VM depends_on
# client02_verify, the last link of the chain below.
#
# SERIALIZED: every fresh Windows clone boots on the same bootstrap IP
# (var.template_ip = Packer clone_bootstrap_ip), so the clones are chained
# DC01 -> TOOL01 -> CLIENT01 -> CLIENT02 -> HORIZON-CS01. Don't remove the
# depends_on.
#
# Rebuild just this VM:
#   tofu destroy -target=null_resource.horizon_cs01_install -auto-approve
#   tofu destroy -target=null_resource.horizon_cs01_verify -auto-approve
#   tofu destroy -target=time_sleep.horizon_cs01_join_wait -auto-approve
#   tofu destroy -target=null_resource.horizon_cs01_setup -auto-approve
#   tofu destroy -target=time_sleep.horizon_cs01_boot_wait -auto-approve
#   tofu destroy -target=proxmox_virtual_environment_vm.horizon_cs01 -auto-approve
#   tofu apply -auto-approve
# ============================================================================

# --- Clone from Packer WS2022 template ---
# IMPORTANT: Only one Windows clone can use 10.0.0.90 at a time.
# Chain: DC01 → TOOL01 → CLIENT01 → CLIENT02 → HORIZON-CS01
resource "proxmox_virtual_environment_vm" "horizon_cs01" {
  depends_on = [null_resource.client02_verify]

  name      = var.horizon_cs_hostname
  node_name = var.proxmox_node
  vm_id     = var.horizon_cs_vm_id

  description = "Horizon Connection Server — ${var.ad_domain} domain member"
  tags        = ["windows", "horizon", "connection-server"]

  clone {
    vm_id = var.template_vm_id
    full  = true
  }

  # --- CPU ---
  cpu {
    cores   = 4
    sockets = 1
    type    = "host"
  }

  # --- Memory ---
  # Omnissa recommends minimum 10GB for Connection Server.
  # 12GB gives headroom for AD + Connection Server + Event DB.
  memory {
    dedicated = 12288
  }

  # --- Agent ---
  agent {
    enabled = false
  }

  on_boot = true
  started = true

  lifecycle {
    ignore_changes = [
      description,
      tags,
    ]
  }
}

# --- Wait for OOBE to complete ---
# Clone boots to 10.0.0.90 (sysprep answer file). sshd needs time to come up.
resource "time_sleep" "horizon_cs01_boot_wait" {
  depends_on      = [proxmox_virtual_environment_vm.horizon_cs01]
  create_duration = "180s"
}

# --- Phase 1: Connect to .90 and set up domain join ---
resource "null_resource" "horizon_cs01_setup" {
  depends_on = [time_sleep.horizon_cs01_boot_wait]

  triggers = {
    vm_id    = proxmox_virtual_environment_vm.horizon_cs01.vm_id
    mac_addr = proxmox_virtual_environment_vm.horizon_cs01.mac_addresses[0]
  }

  connection {
    type            = "ssh"
    target_platform = "windows" # sshd default shell is cmd.exe; remote-exec runs a .cmd script
    host            = var.template_ip
    user            = "Administrator"
    password        = var.windows_admin_password
    timeout         = "10m"
  }

  # Wait for SSH to answer; create C:\setup (scp needs the directory to exist)
  provisioner "remote-exec" {
    inline = [
      "powershell.exe -Command \"New-Item -Path C:\\setup -ItemType Directory -Force | Out-Null; Write-Host 'SSH connected to clone at ${var.template_ip}'\""
    ]
  }

  # Copy the domain join script (same parameterized script as tool01)
  provisioner "file" {
    source      = "${path.module}/scripts/setup-member.ps1"
    destination = "C:/setup/setup-member.ps1"
  }

  # Parameters go in a file, not on the command line (see windows-provisioning.tf)
  provisioner "file" {
    content = jsonencode({
      NewIP         = var.horizon_cs_ip
      Prefix        = var.network_prefix
      Gateway       = var.network_gateway
      DNSIP         = var.dc01_ip
      Domain        = var.ad_domain
      AdminPassword = var.windows_admin_password
      NewHostname   = var.horizon_cs_hostname
    })
    destination = "C:/setup/setup-params.json"
  }

  # Run Phase 1: create scheduled task for IP change + domain join
  provisioner "remote-exec" {
    inline = [format(local.windows_setup_command, "setup-member.ps1")]
  }
}

# --- Wait for three-phase domain join to complete ---
# Phase 2a: rename + re-IP → reboot
# Phase 2b: domain join → reboot
# 420s (7 min) accommodates the two-reboot cycle. Connection Server VMs
# with 12GB RAM can be slower through OOBE than lighter member servers.
resource "time_sleep" "horizon_cs01_join_wait" {
  depends_on      = [null_resource.horizon_cs01_setup]
  create_duration = "420s"
}

# --- Verify domain join on final IP ---
resource "null_resource" "horizon_cs01_verify" {
  depends_on = [time_sleep.horizon_cs01_join_wait]

  triggers = {
    vm_id    = proxmox_virtual_environment_vm.horizon_cs01.vm_id
    mac_addr = proxmox_virtual_environment_vm.horizon_cs01.mac_addresses[0]
  }

  connection {
    type            = "ssh"
    target_platform = "windows" # sshd default shell is cmd.exe; remote-exec runs a .cmd script
    host            = var.horizon_cs_ip
    user            = "Administrator"
    password        = var.windows_admin_password
    timeout         = "15m"
  }

  # Fails unless the join really happened (see windows-provisioning.tf).
  # First wait on DC01 for this build's join and the reboot after it, then check the member.
  provisioner "remote-exec" {
    connection {
      type            = "ssh"
      target_platform = "windows"
      host            = var.dc01_ip
      user            = "Administrator"
      password        = var.windows_admin_password
      timeout         = "10m"
    }
    inline = [format(local.windows_wait_for_member_join, var.horizon_cs_hostname, var.horizon_cs_ip)]
  }

  provisioner "remote-exec" {
    inline = [format(local.windows_member_verify, var.horizon_cs_hostname, var.ad_domain)]
  }
}

# --- Horizon Connection Server Installation ---
# Copies the installer from the workstation and runs a silent install.
# VDM_SERVER_INSTANCE_TYPE=1 = Standard (first) Connection Server
# VDM_INITIAL_ADMIN_SID=S-1-5-32-544 = Local Administrators group gets Horizon admin
# FWCHOICE=1 = Auto-configure Windows Firewall rules
#
# NOTE: The installer is ~370MB; it is copied over SMB (below).
# The install itself takes another 3-5 minutes.
resource "null_resource" "horizon_cs01_install" {
  depends_on = [null_resource.horizon_cs01_verify]

  triggers = {
    vm_id    = proxmox_virtual_environment_vm.horizon_cs01.vm_id
    mac_addr = proxmox_virtual_environment_vm.horizon_cs01.mac_addresses[0]
  }

  connection {
    type            = "ssh"
    target_platform = "windows" # sshd default shell is cmd.exe; remote-exec runs a .cmd script
    host            = var.horizon_cs_ip
    user            = "Administrator"
    password        = var.windows_admin_password
    timeout         = "20m"
  }

  # Copy installer via SMB (smbclient): the old WinRM file provisioner was
  # unusably slow for ~370MB, and SMB still copies it in under a minute.
  provisioner "local-exec" {
    command = <<-EOT
      smbclient //${var.horizon_cs_ip}/C$ \
        -U 'Administrator%${var.windows_admin_password}' \
        -c "cd setup; put ${var.horizon_cs_installer_path} HorizonConnectionServer.exe"
    EOT
  }

  # Silent install — standard (first) Connection Server
  provisioner "remote-exec" {
    inline = [
      "powershell.exe -Command \"Write-Host 'Installing Horizon Connection Server (this takes several minutes)...'\"",
      "powershell.exe -Command \"$proc = Start-Process -FilePath 'C:\\setup\\HorizonConnectionServer.exe' -ArgumentList '/s /v\"/qn VDM_SERVER_INSTANCE_TYPE=1 VDM_INITIAL_ADMIN_SID=S-1-5-32-544 VDM_SERVER_RECOVERY_PWD=${var.horizon_cs_recovery_password} FWCHOICE=1\"' -Wait -PassThru -NoNewWindow; if ($proc.ExitCode -ne 0) { Write-Host 'INSTALL FAILED - Exit code:' $proc.ExitCode; exit 1 } else { Write-Host 'Horizon Connection Server installed successfully.' }\"",
    ]
  }

  # Verify the Horizon services are running
  provisioner "remote-exec" {
    inline = [
      "powershell.exe -Command \"Write-Host '=== Verifying Horizon Services ==='; $services = @('wsbroker', 'wstomcat'); foreach ($svc in $services) { $s = Get-Service -Name $svc -ErrorAction SilentlyContinue; if (-not $s) { Write-Host \\\"WARNING: Service $svc not found\\\"; } elseif ($s.Status -ne 'Running') { Write-Host \\\"WARNING: $svc status: $($s.Status)\\\"; } else { Write-Host \\\"OK: $svc is running\\\"; } }; Write-Host '=== Horizon CS01 install complete ==='\""
    ]
  }
}
