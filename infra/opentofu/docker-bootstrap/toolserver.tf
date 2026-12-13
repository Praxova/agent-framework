# =============================================================================
# Tool server configuration on TOOL01
# =============================================================================
#
# Runs tool-server/dotnet/scripts/configure-toolserver.ps1 ON TOOL01 over SSH. As
# the portal admin, the script registers the tool server in the portal, creates its
# API key, has the portal CA issue its TLS certificate, exports the operation-token
# signing key, writes appsettings.json and restarts the service. It then requires
# HTTPS health, a portal heartbeat and a green Test Connectivity.
#
# Prerequisites: the root configuration (../) has built TOOL01 and installed the
# MSI (tool01_deploy_toolserver), and the portal stack is up and unsealed. The
# script waits up to 5 minutes for the portal's trust bundle.
#
# TOOL01's IP, FQDN, domain and instance id come from the root configuration's
# outputs (its local state, read through terraform_remote_state).
#
# No depends_on null_resource.docker_bootstrap: the two are independent (the
# portal is already running), and a dependency would make
# `-target=null_resource.toolserver_configure` re-run the agent bootstrap too.
# It depends only on null_resource.portal_admin_password (portal.tf), which sets
# the admin password it logs in with; that step is quick and idempotent.
# null_resource.portal_configure runs after it and adds the capability mappings.
#
# Re-runs when TOOL01 is re-cloned (tool01_instance_id), when deployment_tag
# changes (a redeployed portal may have a new CA) or when the script changes.
# =============================================================================

data "terraform_remote_state" "lab" {
  count   = var.toolserver_configure_enabled ? 1 : 0
  backend = "local"
  config = {
    path = "${path.module}/../terraform.tfstate"
  }
}

locals {
  toolserver_script = "${path.module}/../../../tool-server/dotnet/scripts/configure-toolserver.ps1"
  # one() gives null when the step is disabled; the resource then has count 0 and never reads it.
  # (A conditional with {} fails: OpenTofu needs both branches to have the same object type.)
  lab = one(data.terraform_remote_state.lab[*].outputs)
}

resource "null_resource" "toolserver_configure" {
  count = var.toolserver_configure_enabled ? 1 : 0

  triggers = {
    tool01_instance_id = local.lab.tool01_instance_id
    deployment_tag     = var.deployment_tag
    script             = filemd5(local.toolserver_script)
    toolserver_name    = var.toolserver_name
    portal_host        = var.docker_host_ip
  }

  depends_on = [null_resource.portal_admin_password]

  connection {
    type            = "ssh"
    target_platform = "windows" # sshd default shell is cmd.exe; remote-exec runs a .cmd script
    host            = local.lab.tool01_ip
    user            = "Administrator"
    password        = var.tool01_admin_password
    timeout         = "5m"
  }

  provisioner "remote-exec" {
    inline = [
      "powershell.exe -NonInteractive -Command \"New-Item -Path C:\\setup -ItemType Directory -Force | Out-Null\""
    ]
  }

  provisioner "file" {
    source      = local.toolserver_script
    destination = "C:/setup/configure-toolserver.ps1"
  }

  # Parameters, the portal admin password included, travel in a file the script
  # deletes once read: never on the remote-exec command line (a .cmd file where
  # '%' and quotes break, and a sensitive value there hides all of the output).
  provisioner "file" {
    content = jsonencode({
      PortalHost     = var.docker_host_ip
      AdminUser      = var.portal_admin_user
      AdminPassword  = var.portal_admin_password
      ToolServerName = var.toolserver_name
      Fqdn           = local.lab.tool01_fqdn
      IpAddress      = local.lab.tool01_ip
      Domain         = local.lab.ad_domain
      CaFingerprint  = var.toolserver_ca_fingerprint
    })
    destination = "C:/setup/toolserver-config-params.json"
  }

  provisioner "remote-exec" {
    inline = [
      "powershell.exe -NonInteractive -ExecutionPolicy Bypass -File C:\\setup\\configure-toolserver.ps1 -ParamsFile C:\\setup\\toolserver-config-params.json",
    ]
  }
}
