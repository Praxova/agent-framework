# ============================================================================
# ESXi 8.0 — Variable Overrides
# ============================================================================
# These override defaults in the main template.
# Credentials are in credentials.auto.pkrvars.hcl (gitignored).
# ============================================================================

vm_id      = 9020
vm_name    = "esxi-8-template"
iso_file   = "local:iso/VMware-VMvisor-Installer-8.0U3-24022510.x86_64.iso"
vm_storage = "local-lvm"
disk_size  = "200G"
cores      = 2
memory     = 8192
bridge     = "vmbr0"
build_ip   = "10.0.0.55"
