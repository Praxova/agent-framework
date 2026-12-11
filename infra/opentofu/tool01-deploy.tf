# =============================================================================
# Tool Server MSI Deployment
# =============================================================================
#
# This file handles copying and installing the PraxovaToolServer MSI onto
# TOOL01 after it's domain-joined. It's intentionally separate from tool01.tf
# so the VM lifecycle and the application lifecycle are independent.
#
# KEY CONCEPT: Separation of concerns
#   tool01.tf        = "make me a domain-joined Windows server"
#   tool01-deploy.tf = "install the application on that server"
#
# This means you can rebuild the app (tofu apply) without rebuilding the VM,
# OR rebuild the VM and the app redeploys automatically via triggers.
# =============================================================================


# =============================================================================
# LOCALS — Computed Values
# =============================================================================
#
# 'locals' is where you put logic that computes values from your variables.
# Think of it as a scratchpad where you assemble complex strings, do
# conditional logic, or derive values — keeping your resources clean.
#
# WHY NOT just inline this in the resource?
#   1. Readability — the msiexec command is complex; building it in pieces
#      is easier to understand and debug
#   2. Reuse — if you had multiple resources that needed the same computed
#      value, locals avoids duplication
#   3. Testability — you can output locals to verify them: tofu plan shows
#      computed values in the resource attributes
# =============================================================================

locals {
  toolserver_msi_path = var.toolserver_msi_path

  # ---------------------------------------------------------------------------
  # MSI properties
  # ---------------------------------------------------------------------------
  # Uploaded as C:\setup\toolserver-params.json and turned into msiexec
  # arguments by scripts/install-toolserver.ps1, which skips empty values so
  # the MSI keeps its compiled-in defaults. They travel in a file, not on the
  # remote-exec command line, because that line is a .cmd batch file (cmd.exe
  # eats '%' and quotes break it) and because referencing the sensitive
  # service-account password there makes OpenTofu suppress ALL of the step's
  # output, including the install errors.
  toolserver_msi_properties = {
    SERVICE_ACCOUNT          = var.toolserver_service_account != "LocalSystem" ? var.toolserver_service_account : ""
    SERVICE_ACCOUNT_PASSWORD = var.toolserver_service_password
    CERT_PATH                = var.toolserver_cert_path
    CERT_KEY_PATH            = var.toolserver_cert_key_path
    DOMAIN_NAME              = var.toolserver_domain_name
    HTTPS_PORT               = var.toolserver_https_port != 8443 ? tostring(var.toolserver_https_port) : ""
    HTTP_PORT                = var.toolserver_http_port != 8080 ? tostring(var.toolserver_http_port) : ""
  }
}


# =============================================================================
# NULL_RESOURCE — The Deployment Action
# =============================================================================
#
# WHAT IS A null_resource?
#   It's a resource that doesn't create any infrastructure. It exists solely
#   to run provisioners (file copies, remote commands). Think of it as a
#   "run this script" resource.
#
# WHY null_resource INSTEAD OF a provisioner block inside the VM resource?
#   Provisioners inside a resource (like your proxmox_virtual_environment_vm)
#   only run when that resource is CREATED. They won't re-run when you change
#   the MSI. A null_resource with triggers gives you independent control over
#   when the deployment runs.
#
# HOW DO TRIGGERS WORK?
#   The 'triggers' map stores key-value pairs in Tofu's state. On each
#   'tofu apply', Tofu compares the current trigger values to what's in
#   state. If ANY value changed, Tofu destroys and recreates the resource,
#   which re-runs all provisioners.
#
#   This is the mechanism that makes "just push the new MSI" work:
#     - You run 'make build' → new MSI with different file hash
#     - You run 'tofu apply' → filemd5() returns new hash → trigger changed
#     - Tofu re-runs the file copy + install → new version deployed
#     - Total time: ~60 seconds instead of 8 minutes for a full VM rebuild
# =============================================================================

resource "null_resource" "tool01_deploy_toolserver" {
  # 'count' is the standard Tofu way to conditionally create a resource.
  # count = 1 means "create it", count = 0 means "skip it entirely".
  # This is controlled by the toolserver_deploy_enabled variable, which
  # lets you do infra-only iterations without touching the app layer.
  count = var.toolserver_deploy_enabled ? 1 : 0

  triggers = {
    # --- Trigger 1: MSI content changed ---
    # filemd5() computes the MD5 hash of the local file. If you rebuild
    # the MSI and even one byte changes, this hash changes, and Tofu
    # knows to redeploy.
    msi_hash = filemd5(local.toolserver_msi_path)

    # --- Trigger 2: VM was rebuilt ---
    # mac_addr changes on every new clone, ensuring redeploy even when
    # vm_id stays the same (201). vm_id alone is not sufficient.
    vm_id    = proxmox_virtual_environment_vm.tool01.vm_id
    mac_addr = proxmox_virtual_environment_vm.tool01.mac_addresses[0]

    # --- Trigger 3: Install parameters changed ---
    # If you change the service account, ports, cert paths, etc., the
    # MSI needs to be reinstalled with the new properties. Hashing the
    # properties catches any parameter change.
    install_params = md5(jsonencode(local.toolserver_msi_properties))

    # --- Trigger 4: install script changed ---
    install_script = filemd5("${path.module}/scripts/install-toolserver.ps1")
  }

  # --- Dependency chain ---
  # depends_on is explicit ordering. This resource won't even START until
  # tool01_verify has succeeded, which means:
  #   VM exists → domain joined → verified → THEN deploy the app
  #
  # This is critical because your MSI needs service accounts and AD
  # resources that only exist after domain join.
  depends_on = [null_resource.tool01_verify]

  # --- Connection block ---
  # Tells Tofu HOW to talk to the target machine. This is used by both
  # the 'file' and 'remote-exec' provisioners below.
  connection {
    type            = "ssh"
    target_platform = "windows" # sshd default shell is cmd.exe; remote-exec runs a .cmd script
    host            = var.tool01_ip
    user            = "Administrator"
    password        = var.windows_admin_password
    timeout         = "5m"
  }

  # --- Provisioner 1: Ensure setup directory exists ---
  provisioner "remote-exec" {
    inline = [
      "powershell.exe -Command \"New-Item -Path C:\\setup -ItemType Directory -Force | Out-Null\""
    ]
  }

  # --- Provisioner 2: Copy the MSI ---
  # The 'file' provisioner copies a local file to the remote machine over
  # the SSH connection (scp). This is how the artifact gets from your Linux
  # workstation onto the Windows server.
  provisioner "file" {
    source      = local.toolserver_msi_path
    destination = "C:/setup/PraxovaToolServer.msi"
  }

  # --- Provisioner 3: Upload the install script and its parameters ---
  provisioner "file" {
    source      = "${path.module}/scripts/install-toolserver.ps1"
    destination = "C:/setup/install-toolserver.ps1"
  }

  provisioner "file" {
    content     = jsonencode(local.toolserver_msi_properties)
    destination = "C:/setup/toolserver-params.json"
  }

  # --- Provisioner 4: Install the MSI and check the service ---
  # install-toolserver.ps1 deletes the params file once read, runs msiexec
  # with a verbose log (C:\setup\toolserver-install.log), prints the log lines
  # that explain a failure, and exits 1 unless the service ends up running.
  provisioner "remote-exec" {
    inline = [
      "powershell.exe -NonInteractive -ExecutionPolicy Bypass -File C:\\setup\\install-toolserver.ps1",
    ]
  }
}
