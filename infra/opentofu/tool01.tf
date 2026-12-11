# ============================================================================
# TOOL01 — Member Server (montanifarms.com)
# ============================================================================
# Same two-phase approach as DC01.
# depends_on dc01_verify so we know AD is ready before attempting join.
#
# SERIALIZED: every fresh Windows clone boots on the same bootstrap IP
# (var.template_ip = Packer clone_bootstrap_ip). dc01_verify also guarantees
# DC01 has left that IP. Chain: DC01 -> TOOL01 -> CLIENT01 -> CLIENT02 ->
# HORIZON-CS01. Don't remove the depends_on.
# ============================================================================

# --- Clone from Packer template ---
resource "proxmox_virtual_environment_vm" "tool01" {
  depends_on = [null_resource.dc01_verify]

  name      = "tool01"
  node_name = var.proxmox_node
  vm_id     = 201

  description = "Tool Server - ${var.ad_domain} domain member"
  tags        = ["windows", "member-server", "praxova"]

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
  memory {
    dedicated = 8192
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

resource "time_sleep" "tool01_boot_wait" {
  depends_on      = [proxmox_virtual_environment_vm.tool01]
  create_duration = "180s"
}

# --- Phase 1: Connect to .90 and set up domain join ---
resource "null_resource" "tool01_setup" {
  depends_on = [time_sleep.tool01_boot_wait]

  triggers = {
    vm_id = proxmox_virtual_environment_vm.tool01.vm_id
    # MAC address changes on every new clone, so this forces setup to re-run
    # whenever the VM is recreated — even if the vm_id stays the same (201).
    mac_addr = proxmox_virtual_environment_vm.tool01.mac_addresses[0]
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

  # Copy the domain join script
  provisioner "file" {
    source      = "${path.module}/scripts/setup-member.ps1"
    destination = "C:/setup/setup-member.ps1"
  }

  # Parameters go in a file, not on the command line (see windows-provisioning.tf)
  provisioner "file" {
    content = jsonencode({
      NewIP         = var.tool01_ip
      Prefix        = var.network_prefix
      Gateway       = var.network_gateway
      DNSIP         = var.dc01_ip
      Domain        = var.ad_domain
      AdminPassword = var.windows_admin_password
      NewHostname   = "TOOL01"
    })
    destination = "C:/setup/setup-params.json"
  }

  # Run Phase 1: create scheduled task for IP change + domain join
  provisioner "remote-exec" {
    inline = [format(local.windows_setup_command, "setup-member.ps1")]
  }
}

resource "time_sleep" "tool01_join_wait" {
  depends_on      = [null_resource.tool01_setup]
  create_duration = "180s"
}

# --- Phase 3: Verify tool01 is domain-joined on new IP ---
resource "null_resource" "tool01_verify" {
  depends_on = [time_sleep.tool01_join_wait]

  triggers = {
    vm_id    = proxmox_virtual_environment_vm.tool01.vm_id
    mac_addr = proxmox_virtual_environment_vm.tool01.mac_addresses[0]
  }

  connection {
    type            = "ssh"
    target_platform = "windows" # sshd default shell is cmd.exe; remote-exec runs a .cmd script
    host            = var.tool01_ip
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
    inline = [format(local.windows_wait_for_member_join, "TOOL01", var.tool01_ip)]
  }

  provisioner "remote-exec" {
    inline = [format(local.windows_member_verify, "TOOL01", var.ad_domain)]
  }

}
