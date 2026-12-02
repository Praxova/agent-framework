# ============================================================================
# Variables — Proxmox Connection
# ============================================================================

variable "proxmox_url" {
  type        = string
  default     = "https://10.0.0.2:8006/api2/json"
  description = "Proxmox API URL (default is the reference-lab address)"
}

variable "proxmox_username" {
  type        = string
  default     = "packer@pve!packer-token"
  description = "Proxmox API token ID (user@realm!tokenname)"
}

variable "proxmox_token" {
  type        = string
  sensitive   = true
  description = "Proxmox API token secret"
}

variable "proxmox_node" {
  type        = string
  default     = "pve"
  description = "Proxmox node that builds the template"
}

variable "proxmox_skip_tls" {
  type    = bool
  default = true
}

# ============================================================================
# Variables — ISO Files
# ============================================================================

variable "windows_iso" {
  type    = string
  default = "local:iso/SERVER_EVAL_x64FRE_en-us.iso"
}

variable "virtio_iso" {
  type    = string
  default = "local:iso/virtio-win-0.1.285.iso"
}

# ============================================================================
# Variables — VM Build Settings
# ============================================================================

variable "vm_id" {
  type    = number
  default = 9000
}

variable "template_name" {
  type    = string
  default = "ws2022-core-template"
}

variable "template_description" {
  type    = string
  default = "Windows Server 2022 Core - Base Template (Packer built)"
}

variable "vm_cores" {
  type    = number
  default = 4
}

variable "vm_memory" {
  type    = number
  default = 8192
}

variable "vm_disk_size" {
  type    = string
  default = "60G"
}

# ============================================================================
# Variables — WinRM (build-time only)
# ============================================================================

variable "winrm_username" {
  type    = string
  default = "Administrator"
}

variable "winrm_password" {
  type        = string
  sensitive   = true
  description = "Administrator password used during the build. Must equal WINRM_PASSWORD given to build-answer-iso.sh."
}

# ============================================================================
# Variables — Build Network (temporary, only used during Packer build)
# ============================================================================

variable "build_ip" {
  description = "Static IP assigned to build VM so Packer can find it (no guest agent yet)"
  type        = string
  default     = "10.0.0.250"
}

variable "build_gateway" {
  description = "Gateway for build VM"
  type        = string
  default     = "10.0.0.1"
}

variable "build_netmask" {
  description = "Subnet mask for build VM"
  type        = string
  default     = "255.255.255.0"
}

# ============================================================================
# Variables — Proxmox placement
# ============================================================================

variable "storage_pool" {
  type        = string
  default     = "local-lvm"
  description = "Proxmox storage pool for the VM disk"
}

variable "bridge" {
  type        = string
  default     = "vmbr0"
  description = "Proxmox network bridge for the build VM"
}

variable "answer_iso" {
  type        = string
  default     = "local:iso/ws2022-autounattend.iso"
  description = "Proxmox path of the answer-file ISO uploaded by build-answer-iso.sh"
}
