# ============================================================================
# Variables — Nested ESXi Host (VM 300)
# ============================================================================
# Nested ESXi 8.0U3 host for the Horizon lab vSphere environment.
# Runs vCenter + Horizon desktop VMs inside it.
#
# 300 range = vSphere infrastructure (separate from 200s Praxova infra)
# ============================================================================

variable "esxi_template_vm_id" {
  description = "VM ID of the Packer-built ESXi 8 template"
  type        = number
  default     = 9020
}

variable "esxi01_vm_id" {
  description = "VM ID for the nested ESXi host"
  type        = number
  default     = 300
}

variable "esxi01_ip" {
  description = "Static IP for the nested ESXi host"
  type        = string
  default     = "10.0.0.30"
}

variable "esxi01_hostname" {
  description = "Hostname for the nested ESXi host"
  type        = string
  default     = "esxi01"
}

variable "esxi_build_ip" {
  description = "IP baked into the ESXi template (used for initial SSH connection after clone)"
  type        = string
  default     = "10.0.0.55"
}

variable "esxi_root_password" {
  description = "Root password for ESXi (must match what was set during manual install)"
  type        = string
  sensitive   = true
}
