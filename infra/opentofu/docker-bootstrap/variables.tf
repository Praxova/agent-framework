# ─────────────────────────────────────────────────────────────────
# Docker Bootstrap — Variables
# ─────────────────────────────────────────────────────────────────

# ── SSH Connection ──────────────────────────────────────────────
variable "docker_host_ip" {
  description = "IP address of the Ubuntu Docker host VM"
  type        = string
  default     = "10.0.0.51"
}

variable "docker_host_user" {
  description = "SSH username for the Docker host"
  type        = string
  default     = "packer"
}

variable "docker_host_password" {
  description = "SSH password for the Docker host"
  type        = string
  sensitive   = true
}

# ── Portal Authentication ───────────────────────────────────────
variable "portal_admin_user" {
  description = "Admin portal username"
  type        = string
  default     = "admin"
}

variable "portal_admin_password" {
  description = "Admin portal password"
  type        = string
  sensitive   = true
}

# ── Bootstrap Targets ───────────────────────────────────────────
variable "agent_name" {
  description = "Name of the Praxova agent to create/bootstrap; must equal AGENT_NAME in docker-compose.yml (an agent key works only for its own agent)"
  type        = string
  default     = "helpdesk-01"
}

variable "agent_display_name" {
  description = "Display name for the agent in the portal UI"
  type        = string
  default     = "Helpdesk Agent"
}

# ── LLM model (exactly one of url / local path) ─────────────────
variable "llm_model_url" {
  description = "GGUF model URL; docker01 downloads it into the LLM volume. Set this OR llm_model_local_path."
  type        = string
  default     = null
}

variable "llm_model_local_path" {
  description = "GGUF model file on the machine running tofu (\"~\" is expanded); copied to docker01. Set this OR llm_model_url."
  type        = string
  default     = null
}

variable "llm_model_sha256" {
  description = "Optional sha256 of the GGUF; verified on docker01 after transfer/download (mismatch fails)."
  type        = string
  default     = null
}

# ── Stack Paths ─────────────────────────────────────────────────
variable "remote_stack_dir" {
  description = "Directory on the remote host where the Docker stack lives"
  type        = string
  default     = "/opt/praxova"
}

variable "portal_http_url" {
  description = "HTTP URL for the portal, as seen from inside the Docker host (trust bundle only)"
  type        = string
  default     = "http://localhost:5000"
}

variable "portal_https_url" {
  description = "HTTPS URL for the portal API, as seen from inside the Docker host (validated against the portal CA; the portal certificate covers localhost)"
  type        = string
  default     = "https://localhost:5001"
}

# ── Trigger ─────────────────────────────────────────────────────
variable "deployment_tag" {
  description = <<-EOD
    Release tag of the currently deployed stack.
    Changing this value triggers a re-run of the bootstrap provisioner.
    Set to the same tag you passed to deploy-containers.sh.
  EOD
  type        = string
  default     = "dev"
}

# ── Tool server configuration (toolserver.tf) ───────────────────
variable "toolserver_configure_enabled" {
  description = "Configure the tool server on TOOL01 (portal registration, TLS cert, mTLS trust). Needs the root OpenTofu state (TOOL01 built, MSI installed) and the portal up and unsealed."
  type        = bool
  default     = true
}

variable "tool01_admin_password" {
  description = "TOOL01 local Administrator password (the root configuration's windows_admin_password), used over SSH"
  type        = string
  sensitive   = true
}

variable "toolserver_name" {
  description = "Name of the tool server in the portal"
  type        = string
  default     = "tool01"
}

variable "toolserver_ca_fingerprint" {
  description = "Optional SHA-256 fingerprint (hex) the portal CA must match before TOOL01 trusts it. Empty = trust on first use."
  type        = string
  default     = ""
}

# ── Portal configuration (portal.tf) ────────────────────────────
variable "portal_configure_enabled" {
  description = "Configure the portal through its API after the bootstrap (service accounts, credentials, agent assignment, capability mappings, connectivity tests)"
  type        = bool
  default     = true
}

variable "agent_compose_service" {
  description = "docker compose service of the agent (restarted after its accounts are assigned)"
  type        = string
  default     = "agent-helpdesk-01"
}

variable "agent_assignment_group" {
  description = "ServiceNow assignment group the agent polls: the exact group name in ServiceNow (portal_configure checks it exists). The portal seeds helpdesk-01 with \"Helpdesk\"; the docs and test-ticket scripts use \"Help Desk\"."
  type        = string
  default     = "Help Desk"
}

variable "llm_account_name" {
  description = "Name of the LLM service account (provider llm-llamacpp, no credentials)"
  type        = string
  default     = "local-llm"
}

variable "llm_base_url" {
  description = "llama.cpp server URL as the portal and agent containers see it"
  type        = string
  default     = "https://llm:8443/v1"
}

variable "llm_model" {
  description = "Model name the llm container serves (its llama-server --alias, LLM_MODEL_ALIAS)"
  type        = string
  default     = "local"
}

variable "servicenow_account_name" {
  description = "Name of the ServiceNow service account (Basic auth, credentials stored encrypted in the portal)"
  type        = string
  default     = "servicenow"
}

variable "servicenow_instance_url" {
  description = "ServiceNow instance URL, e.g. https://dev12345.service-now.com"
  type        = string

  validation {
    condition     = can(regex("^https://", var.servicenow_instance_url))
    error_message = "servicenow_instance_url must start with https://."
  }
}

variable "servicenow_username" {
  description = "ServiceNow integration user for Basic auth (e.g. praxova-integration; see docs/DEPLOYMENT.md 5.3)"
  type        = string
  sensitive   = true
}

variable "servicenow_password" {
  description = "Password of servicenow_username; stored in the portal's encrypted credential store"
  type        = string
  sensitive   = true
}

variable "ad_service_account_name" {
  description = "sAMAccountName of the AD account the tool server uses (it must already exist in AD)"
  type        = string
  default     = "svc-praxova"
}

variable "ad_service_account_password" {
  description = "Password of ad_service_account_name; stored in the portal's encrypted credential store and fetched by the tool server"
  type        = string
  sensitive   = true
}

variable "toolserver_capabilities" {
  description = "Capabilities mapped on the tool server to the AD account. Each must exist in the portal and in the tool server's CapabilityEndpointMap."
  type        = list(string)
  default = [
    "ad-password-reset",
    "ad-group-add",
    "ad-group-remove",
    "ntfs-permission-grant",
    "ntfs-permission-revoke",
  ]
}
