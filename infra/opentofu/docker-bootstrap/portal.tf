# =============================================================================
# Portal configuration through the portal API (no UI steps after a rebuild)
# =============================================================================
#
# The portal database lives in docker01's praxova-admin-data volume, so a rebuilt
# docker01 starts with a new database. Two steps configure it, both on docker01
# over SSH and both idempotent (objects are found by name, then created or updated):
#
#   portal_admin_password  replaces the seeded admin/admin with portal_admin_password
#                          (POST /api/auth/change-password). Runs first: the agent
#                          bootstrap and the tool-server step log in with that password.
#   portal_configure       service accounts (LLM, ServiceNow, AD) with their credentials
#                          in the portal's encrypted store, the agent's accounts and
#                          assignment group, the tool server's capability mappings,
#                          connectivity tests, and an agent restart. Runs last.
#
# Secrets travel in a JSON file inside a mode-700 directory in /dev/shm (tmpfs) on
# docker01 that the scripts delete when they exit; requests are built from it by jq and
# sent on stdin, never on a command line. Nothing secret is stored in triggers (state).
#
# tfvars are the source of truth: each run re-enables these service accounts and
# mappings, rewrites their credentials and replaces a mapping that points at another
# account. portal_configure re-runs only when its triggers change (deployment_tag, a
# re-run docker_bootstrap or toolserver_configure, its settings or scripts), so a
# containment change made in the portal (an account disabled, a password rotated there)
# is undone by such an apply: mirror it in tfvars first.
# =============================================================================

locals {
  portal_scripts = "${path.module}/scripts"

  # tmpfs: the secrets never reach a disk, even if a run dies before its cleanup trap.
  portal_admin_dir     = "/dev/shm/praxova-portal-admin"
  portal_configure_dir = "/dev/shm/praxova-portal-configure"

  # Non-secret settings: a change re-runs portal_configure.
  portal_settings = {
    agent_name              = var.agent_name
    agent_service           = var.agent_compose_service
    assignment_group        = var.agent_assignment_group
    llm_account_name        = var.llm_account_name
    llm_base_url            = var.llm_base_url
    llm_model               = var.llm_model
    servicenow_account_name = var.servicenow_account_name
    servicenow_instance_url = var.servicenow_instance_url
    ad_enabled              = var.toolserver_configure_enabled
    ad_account_name         = var.ad_service_account_name
    ad_domain               = try(local.lab.ad_domain, "")
    toolserver_name         = var.toolserver_name
    capabilities            = var.toolserver_capabilities
    stack_dir               = var.remote_stack_dir
    portal_http_url         = var.portal_http_url
    portal_https_url        = var.portal_https_url
    portal_admin_user       = var.portal_admin_user
  }
}

resource "null_resource" "portal_admin_password" {
  triggers = {
    deployment_tag = var.deployment_tag
    portal_host    = var.docker_host_ip
    admin_user     = var.portal_admin_user
    scripts        = md5(join("", [for f in ["portal-common.sh", "portal-admin.sh"] : filemd5("${local.portal_scripts}/${f}")]))
  }

  connection {
    type     = "ssh"
    host     = local.ssh_host
    user     = local.ssh_user
    password = var.docker_host_password
    timeout  = "10m"
  }

  # mkdir fails if the directory exists and is not ours (after removing our leftovers).
  provisioner "remote-exec" {
    inline = ["rm -rf ${local.portal_admin_dir} && mkdir -m 700 ${local.portal_admin_dir}"]
  }

  provisioner "file" {
    content = jsonencode({
      portal_http_url       = var.portal_http_url
      portal_https_url      = var.portal_https_url
      portal_admin_user     = var.portal_admin_user
      portal_admin_password = var.portal_admin_password
    })
    destination = "${local.portal_admin_dir}/config.json"
  }

  provisioner "file" {
    source      = "${local.portal_scripts}/portal-common.sh"
    destination = "${local.portal_admin_dir}/portal-common.sh"
  }

  provisioner "file" {
    source      = "${local.portal_scripts}/portal-admin.sh"
    destination = "${local.portal_admin_dir}/portal-admin.sh"
  }

  provisioner "remote-exec" {
    inline = ["bash ${local.portal_admin_dir}/portal-admin.sh ${local.portal_admin_dir}"]
  }
}

resource "null_resource" "portal_configure" {
  count = var.portal_configure_enabled ? 1 : 0

  triggers = {
    deployment_tag = var.deployment_tag
    portal_host    = var.docker_host_ip
    # A re-run agent bootstrap or tool-server registration (which can drop the
    # tool server's mappings) re-runs this step.
    docker_bootstrap     = null_resource.docker_bootstrap.id
    toolserver_configure = try(null_resource.toolserver_configure[0].id, "")
    settings             = sha256(jsonencode(local.portal_settings))
    scripts              = md5(join("", [for f in ["portal-common.sh", "configure-portal.sh"] : filemd5("${local.portal_scripts}/${f}")]))
  }

  depends_on = [null_resource.docker_bootstrap, null_resource.toolserver_configure]

  connection {
    type     = "ssh"
    host     = local.ssh_host
    user     = local.ssh_user
    password = var.docker_host_password
    timeout  = "10m"
  }

  provisioner "remote-exec" {
    inline = ["rm -rf ${local.portal_configure_dir} && mkdir -m 700 ${local.portal_configure_dir}"]
  }

  provisioner "file" {
    content = jsonencode(merge(local.portal_settings, {
      portal_admin_password = var.portal_admin_password
      servicenow_username   = var.servicenow_username
      servicenow_password   = var.servicenow_password
      ad_password           = var.toolserver_configure_enabled ? var.ad_service_account_password : ""
    }))
    destination = "${local.portal_configure_dir}/config.json"
  }

  provisioner "file" {
    source      = "${local.portal_scripts}/portal-common.sh"
    destination = "${local.portal_configure_dir}/portal-common.sh"
  }

  provisioner "file" {
    source      = "${local.portal_scripts}/configure-portal.sh"
    destination = "${local.portal_configure_dir}/configure-portal.sh"
  }

  provisioner "remote-exec" {
    inline = ["bash ${local.portal_configure_dir}/configure-portal.sh ${local.portal_configure_dir}"]
  }
}
