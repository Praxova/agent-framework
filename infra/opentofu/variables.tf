# ============================================================================
# Variables — Proxmox Connection
# ============================================================================

variable "proxmox_url" {
  description = "Proxmox VE API URL"
  type        = string
  default     = "https://10.0.0.2:8006"
}

variable "proxmox_api_token" {
  description = "Proxmox API token in format: user@realm!tokenid=secret"
  type        = string
  sensitive   = true
}

variable "proxmox_node" {
  description = "Proxmox node name"
  type        = string
  default     = "pia-dev"
}

# ============================================================================
# Variables — Packer Templates
# ============================================================================

variable "template_vm_id" {
  description = "VM ID of the Packer-built Server 2022 template"
  type        = number
  default     = 9000
}

variable "win11_template_vm_id" {
  description = "VM ID of the Packer-built Windows 11 template"
  type        = number
  default     = 9001
}

# template_ip MUST equal Packer clone_bootstrap_ip in BOTH Windows templates
# (infra/packer/windows-server-2022/variables.pkr.hcl and
# infra/packer/windows-11/windows-11.pkr.hcl): that value is baked into each
# template's sysprep answer file, and every fresh clone boots on it. Because all
# Windows clones share this one address, they must be created one at a time
# (see the depends_on chain DC01 -> TOOL01 -> CLIENT01 -> CLIENT02 -> HORIZON-CS01).
variable "template_ip" {
  description = "IP every fresh Windows clone boots with (initial WinRM connection). Must equal Packer clone_bootstrap_ip."
  type        = string
  default     = "10.0.0.90"
}

# ============================================================================
# Variables — Windows Credentials
# ============================================================================

# windows_admin_password MUST equal Packer winrm_password in BOTH Windows
# templates: Packer renders winrm_password into the sysprep answer file as the
# clones' Administrator password, and OpenTofu connects with this value.
variable "windows_admin_password" {
  description = "Administrator password of fresh Windows clones. Must equal Packer winrm_password (WS2022 and Windows 11 templates)."
  type        = string
  sensitive   = true
}

variable "dsrm_password" {
  description = "Directory Services Restore Mode password for AD DS"
  type        = string
  sensitive   = true
}

# ============================================================================
# Variables — Network
# ============================================================================

variable "network_bridge" {
  description = "Proxmox network bridge"
  type        = string
  default     = "vmbr0"
}

variable "network_gateway" {
  description = "Default gateway for VMs"
  type        = string
  default     = "10.0.0.1"
}

variable "network_prefix" {
  description = "Network prefix length (e.g. 24 for /24)"
  type        = number
  default     = 24
}

# ============================================================================
# Variables — VM IP Assignments
# ============================================================================

variable "dc01_ip" {
  description = "Domain Controller IP"
  type        = string
  default     = "10.0.0.200"
}

variable "tool01_ip" {
  description = "Tool Server IP"
  type        = string
  default     = "10.0.0.201"
}

variable "client01_ip" {
  description = "Client workstation 01 IP (employee desktop for demo)"
  type        = string
  default     = "10.0.0.210"
}

variable "client02_ip" {
  description = "Client workstation 02 IP (manager desktop for demo)"
  type        = string
  default     = "10.0.0.211"
}

# ============================================================================
# Variables — AD Domain
# ============================================================================

variable "ad_domain" {
  description = "Active Directory domain name"
  type        = string
  default     = "montanifarms.com"
}

variable "ad_netbios" {
  description = "Active Directory NetBIOS name"
  type        = string
  default     = "MONTANIFARMS"
}

variable "fallback_dns" {
  description = "Secondary/fallback DNS server handed to cloned VMs"
  type        = string
  default     = "8.8.8.8"
}

variable "network_dns" {
  description = "Primary DNS server handed to cloned VMs (the gateway in the reference lab)"
  type        = string
  default     = "10.0.0.1"
}
