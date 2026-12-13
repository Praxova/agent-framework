output "bootstrap_summary" {
  description = "Bootstrap run summary"
  value       = <<-EOT

    ═══════════════════════════════════════════════════════════════
      Praxova Bootstrap Complete
    ═══════════════════════════════════════════════════════════════
      Docker Host : ${var.docker_host_user}@${var.docker_host_ip}
      Stack Dir   : ${var.remote_stack_dir}
      Agent       : ${var.agent_name}
      LLM Model   : ${local.model_source}
      Deploy Tag  : ${var.deployment_tag}

      The PRAXOVA_API_KEY has been written to ${var.remote_stack_dir}/.env
      on the remote host and the agent has been restarted.
      Portal configured: ${var.portal_configure_enabled ? "${var.llm_account_name}, ${var.servicenow_account_name}${var.toolserver_configure_enabled ? ", ${var.ad_service_account_name} + capability mappings on ${var.toolserver_name}" : ""}; group ${var.agent_assignment_group}" : "skipped (portal_configure_enabled = false)"}

      To verify:
        ssh ${var.docker_host_user}@${var.docker_host_ip} \\
          "cd ${var.remote_stack_dir} && docker compose ps"

      Portal UI:
        http://${var.docker_host_ip}:5000
        https://${var.docker_host_ip}:5001
    ═══════════════════════════════════════════════════════════════
  EOT
}
