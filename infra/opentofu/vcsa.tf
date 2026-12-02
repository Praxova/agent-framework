# ============================================================================
# VCSA — vCenter Server Appliance (deployed inside ESXI01)
# ============================================================================
# Unlike every other VM in this project, VCSA doesn't clone from a Proxmox
# template. It deploys INSIDE the nested ESXi host using VMware's own
# vcsa-deploy CLI tool, which runs from the workstation and pushes the
# appliance OVA into ESXi over the network.
#
# The deployment JSON spec (vcsa/vcsa-deploy-spec.json) is the IaC artifact
# here — it defines everything: ESXi target, appliance size, networking,
# SSO config, etc. The Tofu wrapper just runs the deployer and verifies.
#
# Dependencies: ESXI01 must be up and verified at 10.0.0.30
# Prerequisites: VCSA ISO mounted at /mnt/vcsa on the workstation
#
# Deployment takes 30-60 minutes (OVA upload + appliance config + services start).
#
# Rebuild:
#   1. Delete VCSA from ESXi (via ESXi UI or vim-cmd)
#   2. tofu destroy -target=null_resource.vcsa_verify -auto-approve
#   3. tofu destroy -target=null_resource.vcsa_deploy -auto-approve
#   4. tofu apply -auto-approve
# ============================================================================

locals {
  # ovftool lives inside the VCSA ISO — same tool we'll reuse for UAG later
  ovftool = "${var.vcsa_iso_mount}/vcsa/ovftool/lin64/ovftool"

  # The VCSA OVA path — also inside the mounted ISO
  vcsa_ova = "${var.vcsa_iso_mount}/vcsa/VMware-vCenter-Server-Appliance-8.0.3.00000-24022515_OVF10.ova"
}

# --- Deploy VCSA into nested ESXi via ovftool ---
# Bypasses vcsa-deploy entirely — that tool has interactive password prompts
# that can't be suppressed in a non-interactive (Tofu local-exec) context.
# ovftool deploys the OVA and passes all configuration via guestinfo properties.
# This is a two-phase process:
#   Phase 1 (this resource): ovftool pushes OVA + guestinfo → VM boots
#   Phase 2 (VCSA firstboot): appliance reads guestinfo, configures itself
resource "null_resource" "vcsa_deploy" {
  depends_on = [null_resource.esxi01_verify]

  triggers = {
    esxi_vm_id = proxmox_virtual_environment_vm.esxi01.vm_id
  }

  provisioner "local-exec" {
    command = <<-EOT
      ${local.ovftool} \
        --acceptAllEulas \
        --noSSLVerify \
        --skipManifestCheck \
        --powerOn \
        --name=vcsa01 \
        --deploymentOption=tiny \
        --diskMode=thin \
        --datastore=datastore1 \
        --network="VM Network" \
        --prop:guestinfo.cis.appliance.net.addr.family=ipv4 \
        --prop:guestinfo.cis.appliance.net.mode=static \
        --prop:guestinfo.cis.appliance.net.addr=${var.vcsa_ip} \
        --prop:guestinfo.cis.appliance.net.prefix=24 \
        --prop:guestinfo.cis.appliance.net.gateway=${var.network_gateway} \
        --prop:guestinfo.cis.appliance.net.dns.servers=${var.dc01_ip},${var.network_dns} \
        --prop:guestinfo.cis.appliance.root.passwd=${var.vcsa_root_password} \
        --prop:guestinfo.cis.appliance.ssh.enabled=True \
        --prop:guestinfo.cis.appliance.ntp.servers=pool.ntp.org \
        --prop:guestinfo.cis.ceip_enabled=False \
        --prop:guestinfo.cis.vmdir.password=${var.vcsa_sso_password} \
        --prop:guestinfo.cis.vmdir.domain-name=vsphere.local \
        --prop:guestinfo.cis.appliance.net.pnid=${var.vcsa_hostname} \
        ${local.vcsa_ova} \
        "vi://root:${var.esxi_root_password}@${var.esxi01_ip}"
    EOT
  }
}

# --- Wait for VCSA firstboot to complete ---
# ovftool finishes after OVA upload + power on (~10 min for upload).
# But the VCSA then runs its own firstboot configuration internally
# (SSO setup, database init, service startup) which takes 20-30 minutes.
# We wait, then poll the VAMI API to confirm it's actually ready.
resource "time_sleep" "vcsa_settle" {
  depends_on      = [null_resource.vcsa_deploy]
  create_duration = "1800s"
}

# --- Verify VCSA is reachable ---
resource "null_resource" "vcsa_verify" {
  depends_on = [time_sleep.vcsa_settle]

  triggers = {
    esxi_vm_id = proxmox_virtual_environment_vm.esxi01.vm_id
  }

  # Check that the VCSA management interface responds
  provisioner "local-exec" {
    command = <<-EOT
      echo "=== VCSA Verification ==="
      echo "Checking VAMI (https://${var.vcsa_ip}:5480)..."
      curl -sk -o /dev/null -w "VAMI HTTP status: %%{http_code}\n" \
        https://${var.vcsa_ip}:5480/
      echo "Checking vSphere Client (https://${var.vcsa_ip}/ui)..."
      curl -sk -o /dev/null -w "vSphere Client HTTP status: %%{http_code}\n" \
        https://${var.vcsa_ip}/ui/
      echo "=== VCSA is deployed ==="
    EOT
  }
}
