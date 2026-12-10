# ─── CLIENT02 ────────────────────────────────────────────────────────────────
# SERIALIZED: depends on client01_verify so only one clone is on the bootstrap
# IP (var.template_ip = Packer clone_bootstrap_ip) at a time.
# Chain: DC01 -> TOOL01 -> CLIENT01 -> CLIENT02 -> HORIZON-CS01.

resource "proxmox_virtual_environment_vm" "client02" {
  depends_on = [null_resource.client01_verify]

  name      = "client02"
  node_name = var.proxmox_node
  vm_id     = 211

  description = "Win11 Manager Desktop - ${var.ad_domain}"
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

resource "time_sleep" "client02_boot_wait" {
  depends_on      = [proxmox_virtual_environment_vm.client02]
  create_duration = "180s"
}

resource "null_resource" "client02_setup" {
  depends_on = [time_sleep.client02_boot_wait]

  triggers = {
    vm_id    = proxmox_virtual_environment_vm.client02.vm_id
    mac_addr = proxmox_virtual_environment_vm.client02.mac_addresses[0]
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
      "powershell.exe -Command \"New-Item -Path C:\\setup -ItemType Directory -Force | Out-Null; Write-Host 'SSH connected to client02 clone at ${var.template_ip}'\""
    ]
  }

  provisioner "file" {
    source      = "${path.module}/scripts/setup-member.ps1"
    destination = "C:/setup/setup-member.ps1"
  }

  provisioner "remote-exec" {
    inline = [
      "powershell.exe -ExecutionPolicy Bypass -Command \"& { $params = @{ NewIP='${var.client02_ip}'; Prefix='${var.network_prefix}'; Gateway='${var.network_gateway}'; DNSIP='${var.dc01_ip}'; Domain='${var.ad_domain}'; AdminPassword='${var.windows_admin_password}'; NewHostname='CLIENT02' }; & C:\\setup\\setup-member.ps1 @params }\""
    ]
  }
}

resource "time_sleep" "client02_join_wait" {
  depends_on      = [null_resource.client02_setup]
  create_duration = "360s" # two reboots: rename + domain join
}

resource "null_resource" "client02_verify" {
  depends_on = [time_sleep.client02_join_wait]

  triggers = {
    vm_id    = proxmox_virtual_environment_vm.client02.vm_id
    mac_addr = proxmox_virtual_environment_vm.client02.mac_addresses[0]
  }

  connection {
    type            = "ssh"
    target_platform = "windows" # sshd default shell is cmd.exe; remote-exec runs a .cmd script
    host            = var.client02_ip
    user            = "Administrator"
    password        = var.windows_admin_password
    timeout         = "15m"
  }

  provisioner "remote-exec" {
    inline = [
      "powershell.exe -Command \"Write-Host '=== CLIENT02 Verification ==='; Write-Host ('Hostname: ' + $env:COMPUTERNAME); Write-Host ('IP: ' + (Get-NetIPAddress -AddressFamily IPv4 -InterfaceAlias 'Ethernet*' -ErrorAction SilentlyContinue).IPAddress); Write-Host ('Domain: ' + (Get-WmiObject Win32_ComputerSystem).Domain); Write-Host '=== CLIENT02 is healthy ==='\""
    ]
  }
}
