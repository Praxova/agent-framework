# variables.pkr.hcl
# ==================
# Variable declarations for Windows 11 VDI gold image on vSphere.
#
# Secrets go in credentials.auto.pkrvars.hcl (gitignored, auto-loaded).
# Environment-specific overrides go in vsphere.pkrvars.hcl or inline -var flags.

# ─── vCenter Connection ──────────────────────────────────────────────────────

variable "vcenter_server" {
  type        = string
  description = "vCenter FQDN or IP — e.g. 10.0.0.31"
}

variable "vcenter_username" {
  type        = string
  description = "vCenter SSO username — e.g. administrator@vsphere.local"
}

variable "vcenter_password" {
  type        = string
  description = "vCenter SSO password"
  sensitive   = true
}

# ─── vSphere Placement ──────────────────────────────────────────────────────
# CHECK THESE IN YOUR VCENTER UI:
#   1. Log into https://10.0.0.31
#   2. Datacenter: Top-level item in the inventory tree
#   3. Cluster: Under the datacenter (if you created one during VCSA setup)
#   4. Datastore: Click ESXi host → Storage tab
#   5. Network: Click ESXi host → Networking tab → port group name

variable "vcenter_datacenter" {
  type        = string
  default     = "Datacenter"
  description = "vCenter datacenter name — check Inventory tree in vSphere Client"
}

variable "vcenter_cluster" {
  type        = string
  default     = ""
  description = "vCenter cluster name — leave empty if using host directly"
}

variable "esxi_host" {
  type        = string
  default     = "10.0.0.30"
  description = "ESXi host IP or FQDN — required if cluster is empty"
}

variable "vcenter_datastore" {
  type        = string
  default     = "datastore1"
  description = "Datastore name on the ESXi host — check Storage tab in vSphere Client"
}

variable "vm_network" {
  type        = string
  default     = "VM Network"
  description = "Port group name — check Networking tab on ESXi host in vSphere Client"
}

variable "vm_folder" {
  type        = string
  default     = ""
  description = "VM folder in vCenter (optional — leave empty for datacenter root)"
}

variable "resource_pool" {
  type        = string
  default     = ""
  description = "Resource pool name (optional — leave empty for cluster/host root)"
}

# ─── VM Hardware ─────────────────────────────────────────────────────────────

variable "vm_name" {
  type        = string
  default     = "win11-vdi-template"
  description = "VM name in vCenter inventory (becomes the template name)"
}

variable "cores" {
  type        = number
  default     = 2
  description = "vCPU count — 2 is fine for build; Horizon pool settings override at clone time"
}

variable "memory" {
  type        = number
  default     = 4096
  description = "RAM in MB — 4096 meets Win11 minimum; pool settings override at clone time"
}

variable "disk_size" {
  type        = number
  default     = 61440
  description = "OS disk in MB — 60GB (61440 MB). Thin provisioned, actual usage much less."
}

# ─── ISO Paths ───────────────────────────────────────────────────────────────
# Format: "[datastore_name] path/to/file.iso"
# Upload ISOs to the datastore via vSphere Client UI or govc before building.

variable "win11_iso_path" {
  type        = string
  default     = "[datastore1] ISO/Windows11_EnterpriseEval.iso"
  description = "Datastore path to Windows 11 Enterprise ISO — format: [datastore] path/file.iso"
}

# ─── Credentials ─────────────────────────────────────────────────────────────

variable "winrm_password" {
  type        = string
  description = "Administrator password during Packer build (rendered into autounattend.pkrtpl.xml)"
  sensitive   = true
}

# ─── Horizon Agent ───────────────────────────────────────────────────────────

variable "horizon_agent_path" {
  type        = string
  default     = "installers/Omnissa-Horizon-Agent-x86_64-2506-8.16.1-18796009963.exe"
  description = "Local path to the Horizon Agent installer EXE (filename used for HTTP download URL)"
}

variable "workstation_ip" {
  type        = string
  default     = "10.0.0.1"
  description = "IP of workstation running the HTTP server for large file transfers (python3 -m http.server 8080)"
}

variable "build_ip" {
  type        = string
  default     = "10.0.0.250"
  description = "Static build-time IP set by autounattend FirstLogonCommands; Packer connects here via WinRM (reference-lab layout)"
}
