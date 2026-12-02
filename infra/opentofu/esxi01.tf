# ============================================================================
# ESXI01 — Nested ESXi Host (VM 300)
# ============================================================================
# Clones the manually-built ESXi 8.0U3 template (VM 9020) and reconfigures
# the IP from the build address (10.0.0.55) to the final address (10.0.0.30).
#
# ESXi has no cloud-init — IP is changed post-boot via esxcli over SSH.
# No domain join, no scheduled tasks. Simple clone → boot → reconfigure.
#
# Uses started=false + qm start via SSH to avoid the LVM thin pool race
# condition that causes "VM already running" errors on pia-dev.
#
# Dependencies: None (standalone)
#
# Rebuild just this VM:
#   tofu destroy -target=null_resource.esxi01_verify -auto-approve
#   tofu destroy -target=time_sleep.esxi01_reip_wait -auto-approve
#   tofu destroy -target=null_resource.esxi01_reip -auto-approve
#   tofu destroy -target=null_resource.esxi01_configure -auto-approve
#   tofu destroy -target=time_sleep.esxi01_boot_wait -auto-approve
#   tofu destroy -target=null_resource.esxi01_start -auto-approve
#   tofu destroy -target=proxmox_virtual_environment_vm.esxi01 -auto-approve
#   tofu apply -auto-approve
# ============================================================================

# --- Clone from ESXi template ---
resource "proxmox_virtual_environment_vm" "esxi01" {
  name        = var.esxi01_hostname
  node_name   = var.proxmox_node
  vm_id       = var.esxi01_vm_id
  description = "Nested ESXi 8.0U3 — Horizon lab vSphere host"
  tags        = ["esxi", "vsphere", "horizon"]

  clone {
    vm_id = var.esxi_template_vm_id
    full  = true
  }

  # --- CPU ---
  # "host" passes through VMX flags for nested virtualization.
  # 8 cores gives VCSA + desktop VMs enough headroom.
  cpu {
    cores   = 8
    sockets = 1
    type    = "host"
  }

  # --- Memory ---
  # 32GB: VCSA needs ~14GB, remaining for desktop VMs.
  memory {
    dedicated = 32768
  }

  # --- No QEMU Guest Agent (ESXi doesn't support it) ---
  agent {
    enabled = false
  }

  # Don't start — qm start via local-exec avoids the LVM race condition
  on_boot = true
  started = false

  timeout_clone  = 600
  timeout_create = 600

  lifecycle {
    ignore_changes = [
      description,
      tags,
      started,
    ]
  }
}

# --- Start the VM via direct SSH to Proxmox ---
resource "null_resource" "esxi01_start" {
  depends_on = [proxmox_virtual_environment_vm.esxi01]

  triggers = {
    vm_id = proxmox_virtual_environment_vm.esxi01.vm_id
  }

  provisioner "local-exec" {
    command = "ssh -o StrictHostKeyChecking=no -o BatchMode=yes root@${var.proxmox_host_ip} 'qm start ${var.esxi01_vm_id}'"
  }
}

# --- Wait for ESXi to boot ---
# ESXi boot is slower than Linux — VMFS initialization, services startup, etc.
resource "time_sleep" "esxi01_boot_wait" {
  depends_on      = [null_resource.esxi01_start]
  create_duration = "120s"
}

# --- Reconfigure ESXi: change IP from build address to final address ---
# ESXi has no cloud-init. The template boots with 10.0.0.55 (baked in during
# manual install). We SSH to that IP and reconfigure via esxcli.
resource "null_resource" "esxi01_configure" {
  depends_on = [time_sleep.esxi01_boot_wait]

  triggers = {
    vm_id = proxmox_virtual_environment_vm.esxi01.vm_id
  }

  # Clear stale known_hosts for both the build IP and the final IP
  provisioner "local-exec" {
    command = <<-EOT
      ssh-keygen -R ${var.esxi_build_ip} 2>/dev/null || true
      ssh-keygen -R ${var.esxi01_ip} 2>/dev/null || true
    EOT
  }

  connection {
    type     = "ssh"
    host     = var.esxi_build_ip
    user     = "root"
    password = var.esxi_root_password
    timeout  = "5m"
    host_key = null
  }

  # Set hostname first (doesn't disrupt the connection)
  provisioner "remote-exec" {
    inline = [
      "esxcli system hostname set --host=${var.esxi01_hostname}",
      "echo 'Hostname set to ${var.esxi01_hostname}'"
    ]
  }
}

# --- Change IP address ---
# This is a separate resource because changing the IP drops the SSH connection
# immediately. We use local-exec with ssh so the command fires and we don't
# wait for a response that will never come.
resource "null_resource" "esxi01_reip" {
  depends_on = [null_resource.esxi01_configure]

  triggers = {
    vm_id = proxmox_virtual_environment_vm.esxi01.vm_id
  }

  provisioner "local-exec" {
    command = <<-EOT
      ssh -o StrictHostKeyChecking=no -o ConnectTimeout=10 \
        root@${var.esxi_build_ip} \
        "esxcli network ip interface ipv4 set -i vmk0 -I ${var.esxi01_ip} -N 255.255.255.0 -t static; \
         esxcli network ip route ipv4 add -n default -g ${var.network_gateway}" \
        || true
    EOT
  }
}

# --- Wait for ESXi to be reachable at new IP ---
resource "time_sleep" "esxi01_reip_wait" {
  depends_on      = [null_resource.esxi01_reip]
  create_duration = "30s"
}

# --- Verify ESXi at final IP ---
resource "null_resource" "esxi01_verify" {
  depends_on = [time_sleep.esxi01_reip_wait]

  triggers = {
    vm_id = proxmox_virtual_environment_vm.esxi01.vm_id
  }

  provisioner "local-exec" {
    command = "ssh-keygen -R ${var.esxi01_ip} 2>/dev/null || true"
  }

  connection {
    type     = "ssh"
    host     = var.esxi01_ip
    user     = "root"
    password = var.esxi_root_password
    timeout  = "5m"
    host_key = null
  }

  provisioner "remote-exec" {
    inline = [
      "echo '=== ESXI01 Verification ==='",
      "vmware -v",
      "esxcli system hostname get",
      "esxcli network ip interface ipv4 get",
      "echo '=== ESXI01 is healthy ==='",
    ]
  }
}
