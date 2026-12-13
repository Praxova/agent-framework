# Same OpenTofu pin as the root configuration (see ../main.tf): toolserver.tf runs
# Windows remote-exec over SSH, which OpenTofu 1.13 breaks.
language {
  compatible_with {
    opentofu = ">= 1.12.0, < 1.13.0"
  }
}

terraform {
  required_providers {
    null = {
      source  = "hashicorp/null"
      version = "~> 3.0"
    }
  }
  required_version = ">= 1.12.0"
}

# No cloud provider needed — this config manages post-deploy bootstrapping
# on an already-running Docker host (and TOOL01) via SSH.
#
# The Docker host VM (VM 110) must already be:
#   - Cloned from template 9010 (manual step)
#   - Running at the configured IP
#   - Containers deployed via scripts/deploy-containers.sh
#
# This config handles everything after that:
#   - Portal admin password: replaces the seeded admin/admin (portal.tf)
#   - GGUF model provisioning (llama.cpp LLM volume)
#   - Agent entity creation in the portal
#   - API key generation and injection into .env
#   - Agent container restart
#   - Tool server configuration on TOOL01 (toolserver.tf): portal registration,
#     TLS certificate, mTLS trust, operation-token key, appsettings.json
#   - Portal configuration (portal.tf): LLM, ServiceNow and AD service accounts
#     with stored credentials, the agent's accounts and assignment group,
#     capability mappings, connectivity tests
