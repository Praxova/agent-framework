# infra/archive

Superseded infrastructure code, kept for reference only. Nothing here is used by any build or deploy.

- `packer/`: earlier Packer template variants (see the files for details).
- `opentofu-dc01-only/` (was `infra/opentofu/backup/`): an early copy of the OpenTofu configuration that
  managed only the DC01 VM (`dc01.tf`, `main.tf`, `outputs.tf`, `variables.tf`). It was never initialized (no
  provider lock or state) and cannot be validated as is. Its content was superseded by the root
  `infra/opentofu` configuration (DC01 plus TOOL01, docker01, clients, ESXi and Horizon). The gitignored
  local variables file that sat next to it moved with the directory. Do not run anything from here.
