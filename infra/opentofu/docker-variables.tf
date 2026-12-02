
# ============================================================================
# Variables — Docker Host (VM 110)
# ============================================================================

variable "docker_template_vm_id" {
  description = "VM ID of the Packer-built Ubuntu Docker host template"
  type        = number
  default     = 9010
}

variable "docker01_ip" {
  description = "Docker host static IP address"
  type        = string
  default     = "10.0.0.51"
}

variable "docker_host_password" {
  description = "SSH password for the packer user on the Docker host"
  type        = string
  sensitive   = true
}

variable "docker_ssh_public_key" {
  description = <<-EOD
    Your workstation's SSH public key (~/.ssh/id_ed25519.pub).
    Injected into the packer user's authorized_keys during provisioning so that
    'make deploy-only' can rsync image tarballs non-interactively.
    Get it with: cat ~/.ssh/id_ed25519.pub
  EOD
  type        = string
  sensitive   = false
}
