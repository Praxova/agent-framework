# ============================================================================
# ubuntu-docker-host.pkrvars.hcl — Variable Values
# ============================================================================
# Non-secret settings only. Proxmox connection details and the API token live in
# credentials.auto.pkrvars.hcl (gitignored; see the .example file).
# ============================================================================


# VM template settings
vm_id      = 9010
vm_name    = "ubuntu-docker-template"
iso_file   = "local:iso/ubuntu-24.04.4-live-server-amd64.iso"
vm_storage = "local-lvm"
disk_size  = "60G"
cores      = 4
memory     = 16384


