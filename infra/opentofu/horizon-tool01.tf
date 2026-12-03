# ============================================================================
# HORIZON-TOOL01 — Horizon API Intermediary (VM 203)
# ============================================================================
# Clones the Packer-built Ubuntu 24.04 template (9010) and configures a
# static IP via cloud-init. This server acts as a bridge between the
# Praxova Agent Framework and the Omnissa Horizon REST API, allowing the agent
# to perform helpdesk operations (reset sessions, check pool status, etc.).
#
# Pattern: Clone via provider, then configure cloud-init and start via
# direct SSH to Proxmox host. This bypasses the provider's HTTP API for
# LVM-heavy operations (cloud-init drive create/delete) which time out
# on pia-dev due to slow LVM thin pool I/O vs. pvedaemon's HTTP timeout.
#
# Dependencies: None (standalone — does not require DC01 or DOCKER01)
#
# Rebuild just this VM:
#   tofu destroy -target=null_resource.horizon_tool01_ssh_ready -auto-approve
#   tofu destroy -target=time_sleep.horizon_tool01_boot_wait -auto-approve
#   tofu destroy -target=null_resource.horizon_tool01_cloudinit -auto-approve
#   tofu destroy -target=proxmox_virtual_environment_vm.horizon_tool01 -auto-approve
#   tofu apply -auto-approve
# ============================================================================

# --- Clone from Packer Ubuntu template ---
# NOTE: No initialization {} block here — cloud-init is configured via
# direct SSH to Proxmox in the next resource. This avoids the provider's
# cloud-init drive manipulation which triggers HTTP 596 timeouts on pia-dev.
resource "proxmox_virtual_environment_vm" "horizon_tool01" {
  name        = var.horizon_tool_hostname
  node_name   = var.proxmox_node
  vm_id       = var.horizon_tool_vm_id
  description = "Horizon API Tool Server — Praxova Agent Framework intermediary"
  tags        = ["ubuntu", "horizon", "praxova"]

  clone {
    vm_id = var.docker_template_vm_id
    full  = true
  }

  # --- CPU ---
  cpu {
    cores   = 2
    sockets = 1
    type    = "host"
  }

  # --- Memory ---
  memory {
    dedicated = 4096
  }

  # --- QEMU Guest Agent ---
  # Disabled during creation to avoid provider waiting for agent response.
  # The agent is baked into the template and will run once the VM boots.
  agent {
    enabled = false
  }

  # Don't start — the cloudinit null_resource handles start after configuring IP
  on_boot = true
  started = false

  timeout_clone    = 600
  timeout_create   = 600
  timeout_start_vm = 600

  lifecycle {
    ignore_changes = [
      description,
      tags,
      started,
    ]
  }
}

# --- Configure cloud-init and start VM via direct SSH to Proxmox ---
# The bpg/proxmox provider's cloud-init drive manipulation (delete + recreate)
# triggers HTTP 596 timeouts because the LVM thin pool on pia-dev is slower
# than pvedaemon's HTTP response timeout. Running qm set/start directly on the
# host avoids this entirely — the commands complete fine, they just take longer
# than the API allows.
resource "null_resource" "horizon_tool01_cloudinit" {
  depends_on = [proxmox_virtual_environment_vm.horizon_tool01]

  triggers = {
    vm_id = proxmox_virtual_environment_vm.horizon_tool01.vm_id
  }

  # Cloud-init drive already exists on ide0 (inherited from template).
  # We only need to configure it — not create a new one.
  provisioner "local-exec" {
    command = <<-EOT
      ssh -o StrictHostKeyChecking=no -o BatchMode=yes root@${var.proxmox_host_ip} \
        "qm set ${var.horizon_tool_vm_id} \
          -ciuser packer \
          -cipassword ${var.docker_host_password} \
          -ipconfig0 gw=${var.network_gateway},ip=${var.horizon_tool_ip}/${var.network_prefix} \
          -nameserver '${var.network_dns} ${var.fallback_dns}' && \
        qm start ${var.horizon_tool_vm_id}"
    EOT
  }
}

# --- Wait for cloud-init to finish and VM to settle ---
resource "time_sleep" "horizon_tool01_boot_wait" {
  depends_on      = [null_resource.horizon_tool01_cloudinit]
  create_duration = "60s"
}

# --- Verify SSH connectivity ---
resource "null_resource" "horizon_tool01_ssh_ready" {
  depends_on = [time_sleep.horizon_tool01_boot_wait]

  triggers = {
    vm_id    = proxmox_virtual_environment_vm.horizon_tool01.vm_id
    mac_addr = proxmox_virtual_environment_vm.horizon_tool01.mac_addresses[0]
  }

  # --- Clear stale known_hosts entry ---
  provisioner "local-exec" {
    command = "ssh-keyscan -H ${var.horizon_tool_ip} >> /dev/null 2>&1; ssh-keygen -R ${var.horizon_tool_ip} || true"
  }

  connection {
    type     = "ssh"
    host     = var.horizon_tool_ip
    user     = "packer"
    password = var.docker_host_password
    timeout  = "5m"
    host_key = null
  }

  # Confirm we're on the right host with the right IP
  provisioner "remote-exec" {
    inline = [
      "echo '=== horizon-tool01 SSH ready ==='",
      "hostname",
      "ip addr show | grep 'inet ' | grep -v 127.0.0.1",
      "echo '=== horizon-tool01 is healthy ==='"
    ]
  }

  # Install SSH key for non-interactive access (same pattern as docker01)
  provisioner "remote-exec" {
    inline = [
      "mkdir -p ~/.ssh && chmod 700 ~/.ssh",
      "echo '${var.docker_ssh_public_key}' >> ~/.ssh/authorized_keys",
      "chmod 600 ~/.ssh/authorized_keys",
      "echo 'SSH key installed for passwordless access'"
    ]
  }
}
