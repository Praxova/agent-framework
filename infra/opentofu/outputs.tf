# ============================================================================
# Outputs
# ============================================================================

output "dc01_vm_id" {
  description = "DC01 VM ID"
  value       = proxmox_virtual_environment_vm.dc01.vm_id
}

output "tool01_vm_id" {
  description = "Tool01 VM ID"
  value       = proxmox_virtual_environment_vm.tool01.vm_id
}

output "docker01_vm_id" {
  description = "Docker01 VM ID"
  value       = proxmox_virtual_environment_vm.docker01.vm_id
}

output "horizon_tool01_vm_id" {
  description = "Horizon Tool Server VM ID"
  value       = proxmox_virtual_environment_vm.horizon_tool01.vm_id
}

output "horizon_cs01_vm_id" {
  description = "Horizon Connection Server VM ID"
  value       = proxmox_virtual_environment_vm.horizon_cs01.vm_id
}

output "esxi01_vm_id" {
  description = "Nested ESXi Host VM ID"
  value       = proxmox_virtual_environment_vm.esxi01.vm_id
}

output "environment_summary" {
  description = "Lab environment summary"
  value       = <<-EOT
    
    ═══════════════════════════════════════════════════════════════
    Praxova Lab Environment — Deployment Complete
    ═══════════════════════════════════════════════════════════════
    
    Domain:        ${var.ad_domain}
    NetBIOS:       ${var.ad_netbios}
    
    DC01:          ${var.dc01_ip}  (VM ${proxmox_virtual_environment_vm.dc01.vm_id})
                   AD DS + DNS
    
    TOOL01:        ${var.tool01_ip}  (VM ${proxmox_virtual_environment_vm.tool01.vm_id})
                   Domain member — Praxova Tool Server
    
    DOCKER01:      ${var.docker01_ip}  (VM ${proxmox_virtual_environment_vm.docker01.vm_id})
                   Docker host — admin portal, agent, LLM
    
    HORIZON-TOOL01: ${var.horizon_tool_ip}  (VM ${proxmox_virtual_environment_vm.horizon_tool01.vm_id})
                   Horizon API intermediary
    
    HORIZON-CS01:  ${var.horizon_cs_ip}  (VM ${proxmox_virtual_environment_vm.horizon_cs01.vm_id})
                   Horizon Connection Server (${var.ad_domain})
    
    ESXI01:        ${var.esxi01_ip}  (VM ${proxmox_virtual_environment_vm.esxi01.vm_id})
                   Nested ESXi 8.0U3 — vSphere host for Horizon
    
    VCSA01:        ${var.vcsa_ip}  (inside ESXI01)
                   vCenter Server 8.0.3 — https://${var.vcsa_ip}/ui
    
    Next step:     cd /home/alton/projects/praxova-agent-framework && make deploy-only
    Bootstrap:     cd infra/opentofu/docker-bootstrap && tofu apply
    
    ═══════════════════════════════════════════════════════════════
    Credentials:   Administrator / (see terraform.tfvars)
    Proxmox:       ${var.proxmox_url}
    ═══════════════════════════════════════════════════════════════
  EOT
}
