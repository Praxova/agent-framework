# ─────────────────────────────────────────────────────────────────
# Docker Bootstrap — Main Provisioner
# ─────────────────────────────────────────────────────────────────
#
# Bootstraps the Praxova stack after containers are deployed.
# Runs on every apply when deployment_tag changes.
#
# Sequence:
#   1. Write bootstrap config to remote (env vars for the script)
#   2. Upload bootstrap script
#   3. Execute: wait → provision GGUF model → create agent → create key → restart
#
# Model provisioning (llama.cpp LLM server): exactly one source is required.
#   llm_model_local_path  file on THIS machine, copied to the Docker host
#                         (null_resource.llm_model_upload, ssh file provisioner)
#   llm_model_url         downloaded on the Docker host by provision-model.sh
# Either way scripts/provision-model.sh (shared with `make pull-model`) places
# the file at /models/model.gguf in the praxova-llm-models volume, skips the
# work if the right file is already there, and verifies llm_model_sha256 if set.

locals {
  ssh_host = var.docker_host_ip
  ssh_user = var.docker_host_user

  # Expanded here so "~/models/x.gguf" works in tfvars. Never hash the model
  # (multi-GB): triggers use the source string + optional sha256 only.
  model_local_path = var.llm_model_local_path == null ? "" : pathexpand(var.llm_model_local_path)
  model_url        = var.llm_model_url == null ? "" : var.llm_model_url
  model_sha256     = var.llm_model_sha256 == null ? "" : var.llm_model_sha256
  model_use_local  = local.model_local_path != ""
  model_source     = local.model_use_local ? "file:${local.model_local_path}" : "url:${local.model_url}"

  # Host-side staging for a copied model (provision-model.sh moves it into the volume).
  model_stage_dir  = "/var/tmp/praxova-model"
  model_stage_file = "/var/tmp/praxova-model/model.gguf"
}

# ── Local model upload (only when llm_model_local_path is set) ──
# The bootstrap connection is password-based, so this uses the ssh `file`
# provisioner (not resumable, no partial skip). With key auth, rsync --partial
# would be faster on rebuilds. Re-runs only when the source/sha/tag changes;
# after rebuilding the VM, change deployment_tag or run an apply with
# -replace=null_resource.llm_model_upload -replace=null_resource.docker_bootstrap.
resource "null_resource" "llm_model_upload" {
  count = local.model_use_local ? 1 : 0

  triggers = {
    source         = local.model_source
    sha256         = local.model_sha256
    deployment_tag = var.deployment_tag
  }

  # Same checks as docker_bootstrap, so nothing is copied when both are set.
  lifecycle {
    precondition {
      condition     = (var.llm_model_url != null) != (var.llm_model_local_path != null)
      error_message = "Set exactly one of llm_model_url or llm_model_local_path (got both)."
    }
    precondition {
      condition     = fileexists(local.model_local_path)
      error_message = "llm_model_local_path does not exist on this machine: ${local.model_local_path}"
    }
  }

  connection {
    type     = "ssh"
    host     = local.ssh_host
    user     = local.ssh_user
    password = var.docker_host_password
    timeout  = "10m"
  }

  provisioner "remote-exec" {
    inline = ["mkdir -p ${local.model_stage_dir}"]
  }

  provisioner "file" {
    source      = local.model_local_path
    destination = local.model_stage_file
  }
}

resource "null_resource" "docker_bootstrap" {
  # Re-run bootstrap whenever the deployment tag changes.
  # To force a re-run without changing the tag, use:
  #   tofu taint null_resource.docker_bootstrap
  triggers = {
    deployment_tag = var.deployment_tag
    model_source   = local.model_source
    model_sha256   = local.model_sha256
  }

  # Exactly one model source, and a local file must exist. Checked at plan/apply
  # time, before anything is copied or run.
  lifecycle {
    precondition {
      condition     = (var.llm_model_url != null) != (var.llm_model_local_path != null)
      error_message = "Set exactly one of llm_model_url or llm_model_local_path (got ${var.llm_model_url != null && var.llm_model_local_path != null ? "both" : "neither"})."
    }
    precondition {
      condition     = var.llm_model_local_path == null || fileexists(local.model_local_path)
      error_message = "llm_model_local_path does not exist on this machine: ${local.model_local_path}"
    }
  }

  # portal_admin_password (portal.tf) first: this step logs in with that password.
  depends_on = [null_resource.llm_model_upload, null_resource.portal_admin_password]

  connection {
    type     = "ssh"
    host     = local.ssh_host
    user     = local.ssh_user
    password = var.docker_host_password
    timeout  = "10m"
  }

  # ── Step 1: Write config for bootstrap script ────────────────
  # Writes a sourceable env file with all Tofu variables.
  # Sensitive values go here — cleaned up at end of bootstrap.sh.
  provisioner "file" {
    content     = <<-EOT
      PORTAL_HTTP_URL="${var.portal_http_url}"
      PORTAL_HTTPS_URL="${var.portal_https_url}"
      PORTAL_ADMIN_USER="${var.portal_admin_user}"
      PORTAL_ADMIN_PASS="${var.portal_admin_password}"
      AGENT_NAME="${var.agent_name}"
      AGENT_DISPLAY_NAME="${var.agent_display_name}"
      MODEL_URL="${local.model_url}"
      MODEL_STAGED="${local.model_use_local ? local.model_stage_file : ""}"
      MODEL_SHA256="${local.model_sha256}"
      STACK_DIR="${var.remote_stack_dir}"
    EOT
    destination = "/tmp/praxova-bootstrap.env"
  }

  # ── Step 2: Upload bootstrap script ─────────────────────────
  provisioner "file" {
    source      = "${path.module}/scripts/bootstrap.sh"
    destination = "/tmp/praxova-bootstrap.sh"
  }

  # ── Step 2b: Upload the shared model provisioning script ────
  provisioner "file" {
    source      = "${path.module}/../../../scripts/provision-model.sh"
    destination = "/tmp/praxova-provision-model.sh"
  }

  # ── Step 3: Execute ─────────────────────────────────────────
  provisioner "remote-exec" {
    inline = [
      "chmod +x /tmp/praxova-bootstrap.sh",
      "bash /tmp/praxova-bootstrap.sh"
    ]
  }
}
