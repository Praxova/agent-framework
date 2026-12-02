# ============================================================================
# Variables — Horizon Connection Server (VM 204)
# ============================================================================
# Windows Server 2022 domain-joined to montanifarms.com.
# Runs the Omnissa Horizon Connection Server service.
#
# Follows the TOOL01 pattern: clone from WS2022 template (VM 9000),
# three-phase setup (rename/re-IP/domain join), then app install.
#
# Note: VM 202 reserved for Windows build server, VM 203 is horizon-tool01.
# ============================================================================

variable "horizon_cs_vm_id" {
  description = "VM ID for the Horizon Connection Server"
  type        = number
  default     = 204
}

variable "horizon_cs_ip" {
  description = "Static IP for the Horizon Connection Server"
  type        = string
  default     = "10.0.0.204"
}

variable "horizon_cs_hostname" {
  description = "Hostname for the Horizon Connection Server (max 15 chars for NetBIOS)"
  type        = string
  default     = "HORIZON-CS01"
}

variable "horizon_cs_installer_path" {
  description = "Local path to the Horizon Connection Server installer EXE"
  type        = string
  default     = "/home/alton/packer-lab/iso/Horizon/Omnissa-Horizon-Connection-Server-x86_64-2506-8.16.0-16594022598.exe"
}

variable "horizon_cs_recovery_password" {
  description = "Data Recovery password for Horizon Connection Server (used to backup/restore LDAP config)"
  type        = string
  sensitive   = true
}
