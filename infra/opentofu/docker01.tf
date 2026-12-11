# ============================================================================
# DOCKER01 — Ubuntu Docker Host (VM 110)
# ============================================================================
# Clones the Packer-built Ubuntu 24.04 template (9010) and configures
# a static IP via cloud-init. Unlike the Windows VMs, there are no scheduled
# task phases — cloud-init handles IP/hostname on first boot directly.
#
# After VM is up, a local-exec provisioner calls deploy-containers.sh to
# rsync image tarballs and start the Praxova stack.
#
# Dependencies: None (docker01 stands alone — it does NOT require DC01)
#
# Rebuild just this VM (review `tofu plan` first; never a bare `tofu destroy`, which hits every VM in
# this state, including the domain controller). See docs/infra/PRAXOVA-WINDOWS-INFRA-RUNBOOK.md:
#   tofu plan  -replace=proxmox_virtual_environment_vm.docker01
#   tofu apply -replace=proxmox_virtual_environment_vm.docker01
# ============================================================================

# --- Clone from Packer Ubuntu template ---
resource "proxmox_virtual_environment_vm" "docker01" {
  name        = "docker01"
  node_name   = var.proxmox_node
  vm_id       = 110
  description = "Docker Host — Praxova container stack (admin portal, agent, LLM)"
  tags        = ["ubuntu", "docker", "praxova"]

  clone {
    vm_id = var.docker_template_vm_id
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
    dedicated = 16384
  }

  # --- QEMU Guest Agent (baked into the Ubuntu template) ---
  agent {
    enabled = true
  }

  # --- Cloud-init: set static IP and hostname ---
  # The Packer template was built with cloud-init drive support (cloud_init = true).
  # On clone, Proxmox injects this config into the cloud-init drive and it applies
  # on first boot — no scheduled tasks or WinRM needed.
  initialization {
    dns {
      servers = [var.network_dns, var.fallback_dns]
    }

    ip_config {
      ipv4 {
        address = "${var.docker01_ip}/${var.network_prefix}"
        gateway = var.network_gateway
      }
    }

    # Reinjects the packer user credentials (same as what's baked in the template)
    # Needed because cloud-init resets user config on first clone boot.
    user_account {
      username = "packer"
      password = var.docker_host_password
    }
  }

  # --- NVIDIA GPU Passthrough ---
  # Uses the Proxmox PCI resource mapping var.docker_gpu_mapping (Datacenter > Resource Mappings
  # > PCI), which must exist and point at your GPU. Find it with `lspci -nn | grep -i nvidia` on
  # the node. Reference lab: two Titan Xp cards; docker01 uses nvidia2 (0000:09:00.0), and
  # nvidia is the other card (0000:43:00). PCI addresses can change when cards are reseated,
  # so check the mapping's status in the UI after hardware work.
  # See docs/infra/PRAXOVA-DEV-ENVIRONMENT-RUNBOOK.md Section 8.
  # Host prerequisites:
  #   /etc/default/grub: GRUB_CMDLINE_LINUX_DEFAULT="quiet amd_iommu=on iommu=pt"
  #   /etc/modules: vfio vfio_iommu_type1 vfio_pci vfio_virqfd
  #   Then: update-grub && update-initramfs -u && reboot
  hostpci {
    device  = "hostpci0"
    mapping = var.docker_gpu_mapping # Datacenter → Resource Mappings → PCI
    pcie    = true                   # PCIe mode required for NVIDIA
    rombar  = true
    xvga    = false # don't use as primary display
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

# --- Wait for cloud-init to finish and VM to settle ---
# Ubuntu + cloud-init is much faster than Windows OOBE.
# 60s is usually sufficient; increase to 90s if cloud-init is slow.
resource "time_sleep" "docker01_boot_wait" {
  depends_on      = [proxmox_virtual_environment_vm.docker01]
  create_duration = "60s"
}

# --- Verify SSH connectivity ---
# Confirms cloud-init finished and the VM is reachable at its final IP
# before we try to run the container deploy script.
resource "null_resource" "docker01_ssh_ready" {
  depends_on = [time_sleep.docker01_boot_wait]

  triggers = {
    vm_id    = proxmox_virtual_environment_vm.docker01.vm_id
    mac_addr = proxmox_virtual_environment_vm.docker01.mac_addresses[0]
  }

  # --- Step 0 (local): Clear stale known_hosts entry ---
  # Every new clone generates fresh SSH host keys. Without this, SSH refuses
  # to connect with "REMOTE HOST IDENTIFICATION HAS CHANGED" because the
  # workstation's known_hosts still has the previous VM's fingerprint.
  # This runs on the workstation BEFORE Tofu attempts the SSH connection.
  provisioner "local-exec" {
    command = "ssh-keyscan -H ${var.docker01_ip} >> /dev/null 2>&1; ssh-keygen -R ${var.docker01_ip} || true"
  }

  connection {
    type     = "ssh"
    host     = var.docker01_ip
    user     = "packer"
    password = var.docker_host_password
    timeout  = "5m"
    # New clones have fresh host keys not yet in known_hosts.
    # The local-exec above clears any stale entry; this suppresses the
    # interactive prompt for the new fingerprint.
    host_key = null
  }

  # Confirm we're on the right host with the right IP
  provisioner "remote-exec" {
    inline = [
      "echo '=== docker01 SSH ready ==='",
      "hostname",
      "ip addr show | grep 'inet ' | grep -v 127.0.0.1",
      "docker --version",
      "echo '=== docker01 is healthy ==='"
    ]
  }

  # Set up SSH key auth so deploy-containers.sh (which uses rsync + ssh)
  # can run non-interactively. We inject the workstation's public key here.
  provisioner "remote-exec" {
    inline = [
      "mkdir -p ~/.ssh && chmod 700 ~/.ssh",
      "echo '${var.docker_ssh_public_key}' >> ~/.ssh/authorized_keys",
      "chmod 600 ~/.ssh/authorized_keys",
      "echo 'SSH key installed for passwordless deploy'"
    ]
  }
}

# --- Container Deploy Note ---
# Tofu stops here. Container deployment is handled by the Makefile,
# which derives the release tag from git at runtime (git describe --tags --always).
# Tofu doesn't know that tag, so it can't call deploy-containers.sh correctly.
#
# After 'tofu apply' completes (SSH key is in authorized_keys):
#
#   cd <repo root>
#   make deploy-only          # deploy existing tarballs (build first if needed)
#   make deploy               # build + deploy in one shot
#   make ship                 # build (skip LLM) + deploy (skip LLM) — daily workflow
#
# To also re-run the bootstrap (GGUF model provisioning, agent registration, API key):
#   cd infra/opentofu/docker-bootstrap && tofu apply
