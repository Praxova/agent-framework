# ============================================================================
# Praxova Lab Infrastructure — OpenTofu + Proxmox
# ============================================================================
# Full rebuild:  tofu destroy -auto-approve && tofu apply -auto-approve
#
# Architecture:
#   Template 9000 (Packer Win2022) → dc01   (10.0.0.200) — AD DS + DNS
#   Template 9000 (Packer Win2022) → tool01 (10.0.0.201) — Domain member
#   docker01 (10.0.0.51)            — Docker host: portal, agent, llama.cpp LLM (docker01.tf)
#
# Build order: dc01 → (verify AD) → tool01 → (verify join)
# Only one Windows clone builds at a time (they share .90 on first boot)
# ============================================================================

# OpenTofu version pin. The language block (OpenTofu 1.12+) is enforced; 1.13 ignores
# terraform.required_version in .tf files, treating that as a Terraform constraint.
# < 1.13: OpenTofu 1.13 quotes remote-exec's script path POSIX-style
# ('C:/windows/temp/terraform_N.cmd', from opentofu/opentofu#4330) even with
# target_platform = "windows", and cmd.exe cannot run it ("''C:' is not
# recognized"), so every Windows provisioner fails. 1.12.x runs it unquoted.
# Raise this once a 1.13+ release quotes for Windows. Tested with 1.12.13.
language {
  compatible_with {
    opentofu = ">= 1.12.0, < 1.13.0"
  }
}

terraform {
  required_version = ">= 1.12.0"

  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = "~> 0.74"
    }
    time = {
      source  = "hashicorp/time"
      version = "~> 0.12"
    }
  }
}

provider "proxmox" {
  endpoint  = var.proxmox_url
  api_token = var.proxmox_api_token

  # Self-signed cert on fresh Proxmox install
  insecure = true

  ssh {
    agent = true
  }
}


