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

# winrm_password is also rendered into sysprep-unattend.pkrtpl.xml, so it is the
# Administrator password every clone starts with. It MUST equal OpenTofu
# windows_admin_password (infra/opentofu/variables.tf), which OpenTofu uses to
# connect to fresh clones.
variable "winrm_password" {
  type        = string
  sensitive   = true
  description = "Administrator password for the build and for fresh clones. Must equal WINRM_PASSWORD given to build-answer-iso.sh and OpenTofu windows_admin_password."
}

# ============================================================================
# Variables — Build Network (temporary, only used during Packer build)
# ============================================================================

# The build VM's network is baked into the answer ISO by build-answer-iso.sh
# (BUILD_IP, BUILD_PREFIX, BUILD_GATEWAY, BUILD_DNS; DNS defaults to 8.8.8.8 so
# Windows Update works without DNS in the lab). Packer only needs the IP, to
# reach WinRM, so that is the only build-network variable here.

variable "build_ip" {
  description = "Static IP the answer ISO gives the build VM; Packer connects WinRM here. Must equal BUILD_IP given to build-answer-iso.sh."
  type        = string
  default     = "10.0.0.250"
}

# ============================================================================
# Variables — Post-clone bootstrap network (baked into sysprep-unattend.xml)
# ============================================================================
# Every clone of this template boots on these values until OpenTofu's setup
# scripts move it to its final IP. They are separate from build_ip above.
#
# MUST MATCH OpenTofu (infra/opentofu/variables.tf):
#   clone_bootstrap_ip  == template_ip   (OpenTofu connects here first)
#   winrm_password      == windows_admin_password
# The Windows 11 template (infra/packer/windows-11) has the same variables and
# must use the same clone_bootstrap_ip, because OpenTofu has one template_ip.
# Clones must be created one at a time (OpenTofu chains them with depends_on).

variable "clone_bootstrap_ip" {
  description = "Static IP every clone takes on first boot (OOBE). Must equal OpenTofu template_ip."
  type        = string
  default     = "10.0.0.90"
}

variable "clone_bootstrap_prefix" {
  description = "Prefix length for clone_bootstrap_ip (e.g. 24 for /24)"
  type        = number
  default     = 24
}

variable "clone_bootstrap_gateway" {
  description = "Default gateway for clones on the bootstrap IP"
  type        = string
  default     = "10.0.0.1"
}

variable "clone_bootstrap_dns" {
  description = "DNS server for clones on the bootstrap IP"
  type        = string
  default     = "8.8.8.8"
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
