---
paths:
  - "infra/**"
---
# Infra rules (Packer + OpenTofu, Proxmox lab)

- **Never run `tofu apply`, `tofu destroy`, `packer build`, or `pveum`/`qm` changes.** The live lab is managed by this workstation's *local* OpenTofu state (sensitive, not backed up by git). Allowed: `tofu fmt`, `tofu validate`, `tofu plan -input=false -lock=false`, `packer fmt`, `packer validate`. The `/tofu-plan-check` skill wraps this. (`permissions.deny` and the Bash hook enforce it.)
- **Known pre-existing plan drift** (do not "fix" by applying): VM `on_boot`/`started` differ from live, docker01 `hostpci` (raw id vs `nvidia` mapping), tainted `null_resource.docker_bootstrap`. Details and options: `docs/rebrand/REDEPLOY-AFTER-RENAME.md` §5. A plan showing anything *else* is new and must be reported.
- **Secrets:** real values live only in ignored files: `terraform.tfvars` (root and `docker-bootstrap/`, `backup/`) and `credentials.auto.pkrvars.hcl` per Packer template. Every one has a tracked `.example` twin listing every variable with placeholders; update the twin whenever you add a variable. Do not read these files into the terminal (the hook blocks `cat`/`grep`); use `tofu plan`, which reads them without printing.
- Secret variables: `sensitive = true` and **no `default`**. Lab-specific values (IPs, node, storage, bridge, domain) are variables with a description; defaults describe the reference lab (`10.0.0.0/24`, `montanifarms.com`, Proxmox `10.0.0.2`).
- `.terraform.lock.hcl` is tracked; `*.tfstate*`, `.terraform/`, ISOs, `output-*/` are ignored. If you add a provider run `tofu init` (never `-upgrade` without being asked) and commit the lock file.
- Windows templates: `autounattend.pkrtpl.xml` is rendered by `build-answer-iso.sh` (awk, `WINRM_PASSWORD` required, no default) into a pre-built ISO, **not** `cd_content` (WinPE cannot reliably find it). The post-clone `sysprep-unattend.pkrtpl.xml` (WS2022 and Windows 11) is rendered by `templatefile()` in a Packer `file` provisioner; its bootstrap network is `clone_bootstrap_*` variables, and `clone_bootstrap_ip`/`winrm_password` must equal OpenTofu `template_ip`/`windows_admin_password`. Windows clones share that one bootstrap IP, so keep the OpenTofu `depends_on` chain (DC01 → TOOL01 → CLIENT01 → CLIENT02 → HORIZON-CS01). `w11_vsphere` is the exception and uses `templatefile()` into `floppy_content`. ESXi kickstart is `ks.cfg.tpl` + `build-ks-iso.sh`. Superseded variants live in `infra/archive/`.
- Run `tofu fmt -check -recursive` / `packer fmt -check` before committing HCL.
