# ============================================================================
# Variables — vCenter Server Appliance (VCSA)
# ============================================================================
# VCSA deploys INSIDE the nested ESXi host (VM 300), not on Proxmox.
# The vcsa-deploy CLI runs from the workstation and pushes the OVA
# into ESXi over the network.
#
# 30s range = vSphere infrastructure (ESXi at .30, vCenter at .31)
# ============================================================================

variable "vcsa_ip" {
  description = "Static IP for the vCenter Server Appliance"
  type        = string
  default     = "10.0.0.31"
}

variable "vcsa_hostname" {
  description = "FQDN for the vCenter Server Appliance"
  type        = string
  default     = "vcsa01.montanifarms.com"
}

variable "vcsa_root_password" {
  description = "Root password for the VCSA appliance OS"
  type        = string
  sensitive   = true
}

variable "vcsa_sso_password" {
  description = "SSO administrator@vsphere.local password"
  type        = string
  sensitive   = true
}

variable "vcsa_iso_mount" {
  description = "Mount point for the VCSA ISO on the workstation"
  type        = string
  default     = "/mnt/vcsa"
}

variable "vcsa_deploy_spec" {
  description = "Path to the VCSA deployment JSON spec"
  type        = string
  default     = ""
}
