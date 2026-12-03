# ============================================================================
# Variables — Horizon API Tool Server (VM 203)
# ============================================================================
# This server acts as an intermediary between the Praxova Agent Framework and
# the Omnissa Horizon environment. The Praxova agent sends API calls to this
# server, which in turn executes Horizon operations (reset sessions,
# check pool status, etc.) via the Horizon REST API.
#
# Standalone — does NOT require DC01 or domain join.
# Clones from the Ubuntu Docker template (VM 9010) via cloud-init.
#
# Note: VM 202 is reserved for the Windows build server.
# ============================================================================

variable "horizon_tool_vm_id" {
  description = "VM ID for the Horizon API tool server"
  type        = number
  default     = 203
}

variable "horizon_tool_ip" {
  description = "Static IP for the Horizon API tool server"
  type        = string
  default     = "10.0.0.203"
}

variable "horizon_tool_hostname" {
  description = "Hostname for the Horizon API tool server"
  type        = string
  default     = "horizon-tool01"
}

variable "proxmox_host_ip" {
  description = "Proxmox host IP for direct SSH commands (bypasses API timeouts)"
  type        = string
  default     = "10.0.0.2"
}
