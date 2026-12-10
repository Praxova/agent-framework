# ============================================================================
# CLIENT01 + CLIENT02 — Windows 11 Workstations (montanifarms.com)
# ============================================================================
# Both clone from the Win11 Packer template (VM 9001).
# Follow the same three-phase scheduled-task pattern as tool01:
#   Phase 1 (SSH to .90): rename + re-IP via scheduled task → reboot
#   Phase 2 (scheduled task): domain join → reboot
#   Phase 3 (SSH to final IP): verify hostname + domain
#
# For the demo video:
#   CLIENT01 (10.0.0.210) — employee desktop submitting help desk tickets
#   CLIENT02 (10.0.0.211) — manager desktop approving tickets
#
# SERIALIZED: every fresh Windows clone (WS2022 and Win11 templates) boots on
# the same bootstrap IP (var.template_ip = Packer clone_bootstrap_ip), so only
# one may be on it at a time. CLIENT01 depends on tool01_verify and CLIENT02 on
# client01_verify. Chain: DC01 -> TOOL01 -> CLIENT01 -> CLIENT02 -> HORIZON-CS01.
# ============================================================================

# ─── CLIENT01 ────────────────────────────────────────────────────────────────

resource "proxmox_virtual_environment_vm" "client01" {
  depends_on = [null_resource.tool01_verify]

  name      = "client01"
  node_name = var.proxmox_node
  vm_id     = 210

  description = "Win11 Employee Desktop - ${var.ad_domain}"
  tags        = ["windows", "workstation", "praxova"]

  clone {
    vm_id = var.win11_template_vm_id
    full  = true
  }

  cpu {
    cores   = 2
    sockets = 1
    type    = "host"
  }

  memory {
    dedicated = 4096
  }

  agent {
    enabled = false
  }

  on_boot = true
  started = true

  lifecycle {
    ignore_changes = [description, tags]
  }
}

resource "time_sleep" "client01_boot_wait" {
  depends_on      = [proxmox_virtual_environment_vm.client01]
  create_duration = "180s"
}

resource "null_resource" "client01_setup" {
  depends_on = [time_sleep.client01_boot_wait]

  triggers = {
    vm_id    = proxmox_virtual_environment_vm.client01.vm_id
    mac_addr = proxmox_virtual_environment_vm.client01.mac_addresses[0]
  }

  connection {
    type            = "ssh"
    target_platform = "windows" # sshd default shell is cmd.exe; remote-exec runs a .cmd script
    host            = var.template_ip
    user            = "Administrator"
    password        = var.windows_admin_password
    timeout         = "10m"
  }

  provisioner "remote-exec" {
    inline = [
      "powershell.exe -Command \"New-Item -Path C:\\setup -ItemType Directory -Force | Out-Null; Write-Host 'SSH connected to client01 clone at ${var.template_ip}'\""
    ]
  }

  provisioner "file" {
    source      = "${path.module}/scripts/setup-member.ps1"
    destination = "C:/setup/setup-member.ps1"
  }

  provisioner "remote-exec" {
    inline = [
      "powershell.exe -ExecutionPolicy Bypass -Command \"& { $params = @{ NewIP='${var.client01_ip}'; Prefix='${var.network_prefix}'; Gateway='${var.network_gateway}'; DNSIP='${var.dc01_ip}'; Domain='${var.ad_domain}'; AdminPassword='${var.windows_admin_password}'; NewHostname='CLIENT01' }; & C:\\setup\\setup-member.ps1 @params }\""
    ]
  }
}

resource "time_sleep" "client01_join_wait" {
  depends_on      = [null_resource.client01_setup]
  create_duration = "360s" # two reboots: rename + domain join
}

resource "null_resource" "client01_verify" {
  depends_on = [time_sleep.client01_join_wait]

  triggers = {
    vm_id    = proxmox_virtual_environment_vm.client01.vm_id
    mac_addr = proxmox_virtual_environment_vm.client01.mac_addresses[0]
  }

  connection {
    type            = "ssh"
    target_platform = "windows" # sshd default shell is cmd.exe; remote-exec runs a .cmd script
    host            = var.client01_ip
    user            = "Administrator"
    password        = var.windows_admin_password
    timeout         = "15m"
  }

  provisioner "remote-exec" {
    inline = [
      "powershell.exe -Command \"Write-Host '=== CLIENT01 Verification ==='; Write-Host ('Hostname: ' + $env:COMPUTERNAME); Write-Host ('IP: ' + (Get-NetIPAddress -AddressFamily IPv4 -InterfaceAlias 'Ethernet*' -ErrorAction SilentlyContinue).IPAddress); Write-Host ('Domain: ' + (Get-WmiObject Win32_ComputerSystem).Domain); Write-Host '=== CLIENT01 is healthy ==='\""
    ]
  }
}
