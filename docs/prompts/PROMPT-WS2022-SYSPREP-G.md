# Prompt G — Sysprep the Windows Server 2022 Packer template

> Deployment phase, item 1 of `docs/infra/COLD-START-GAPS.md` (Blocker 1).
> Independent of the deployment-architecture ADR; safe to run now.

## Context

The WS2022 Packer template (`infra/packer/windows-server-2022/`) is never generalized:

- The build sets a temporary static IP via `autounattend.pkrtpl.xml` (`build_ip`, default `10.0.0.250`).
- The last provisioner, `scripts/cleanup.ps1`, prints "Ready for sysprep" but no sysprep runs.
- Clones therefore boot with the build IP and the template's machine SID. OpenTofu (`infra/opentofu/dc01.tf`, `tool01.tf`) connects to `var.template_ip` (default `10.0.0.90`) and stalls at `dc01_setup`. DC01 and TOOL01 clones likely share a machine SID.

The Windows 11 template already does this correctly. Mirror it:

- `infra/packer/windows-11/sysprep-unattend.pkrtpl.xml`: oobeSystem answer file (Administrator password, AutoLogon, FirstLogonCommands: Private profile, firewall, static IP `.90`, WinRM).
- `infra/packer/windows-11/scripts/sysprep.ps1`: copies the answer file to `C:\Windows\Panther\unattend.xml` *before* cleaning `C:\Windows\Temp`, then runs `sysprep /generalize /oobe /shutdown /unattend:...`.
- `infra/packer/windows-11/windows-11.pkr.hcl` steps 7: `file` provisioner (rendered with `templatefile`) then the `powershell` provisioner.

Read all of those files, plus the WS2022 `windows-server-2022.pkr.hcl`, `variables.pkr.hcl`, `autounattend.pkrtpl.xml`, `scripts/cleanup.ps1`, and the OpenTofu `dc01.tf`, `tool01.tf`, `client01.tf`, `variables.tf` before changing anything. Audit first; don't assume this prompt describes the code exactly.

## Goals

1. **WS2022 template is generalized.** Add `infra/packer/windows-server-2022/sysprep-unattend.pkrtpl.xml` and `scripts/sysprep.ps1` modelled on the Windows 11 versions. Fold the useful parts of `cleanup.ps1` (temp, WU cache, event logs, Packer artifacts, `Optimize-Volume`) into `sysprep.ps1` in the safe order (answer file rescued first), and delete `cleanup.ps1` if nothing else references it. Wire the `file` + `powershell` provisioners into the WS2022 build the same way Windows 11 does, so Packer converts the VM to a template after sysprep shuts it down.
   - The template is **Server Core**. Remove any oobeSystem settings that don't apply to Server (e.g. consumer `HideOnlineAccountScreens`/wireless items) rather than copying them blindly; keep the answer file valid for `amd64` Server 2022.
   - Check how the Windows 11 build handles the WinRM connection dropping when sysprep shuts down, and do the same. If the Windows 11 build only works by luck, fix both.
2. **No hardcoded network values in either answer file.** The post-clone IP, prefix length, gateway and DNS server become Packer variables for both WS2022 and Windows 11, passed through `templatefile`:
   - `clone_bootstrap_ip` (default `10.0.0.90`), `clone_bootstrap_prefix` (default `24`), `clone_bootstrap_gateway` (default `10.0.0.1`), `clone_bootstrap_dns` (default `10.0.0.1`). Use these names unless the existing code has an established convention; if you pick other names, use the same names in both templates.
   - Today's values stay as defaults. A later "site config" prompt will feed these from one operator file, so keep them as plain variables with descriptions, nothing clever.
   - Add a comment in each `variables` block and in OpenTofu `variables.tf` (`template_ip`) stating that `clone_bootstrap_ip` (Packer) and `template_ip` (OpenTofu) must match. Same for the post-clone Administrator password: Windows 11 renders `var.winrm_password`, while OpenTofu connects with `var.windows_admin_password`. Document which Packer variable must equal which OpenTofu variable; don't rename variables in this prompt.
3. **Clones still serialize.** All clones boot on the same bootstrap IP, which only works because OpenTofu chains them (`tool01` depends on `dc01_verify`, `client01` on `tool01_verify`). Confirm that chain still holds for every Windows clone in `infra/opentofu/` (including the Horizon ones) and add a short comment at the top of each affected `.tf` explaining why it must stay serialized. Don't restructure it.
4. **Docs.** Update `docs/infra/PRAXOVA-WINDOWS-INFRA-RUNBOOK.md` (and `infra/packer` READMEs if present) so the WS2022 template section describes: build IP vs post-clone bootstrap IP, sysprep, and the Packer↔OpenTofu values that must match. In `docs/infra/COLD-START-GAPS.md`, change Blocker 1 to say the code fix landed and live verification is pending (don't delete it until a rebuilt template has been cloned successfully).

## Out of scope

- cloudbase-init / per-clone IP injection from the hypervisor (being decided in the deployment-architecture ADR).
- Moving from WinRM to OpenSSH, renaming variables, the site config file, the Horizon/ESXi/vCenter modules beyond the serialization comment.
- Running `packer build` or `tofu apply`. Alton runs the long builds against the lab.

## Verification (you run)

```bash
cd infra/packer/windows-server-2022 && packer init . && packer fmt -check . && packer validate -var-file=credentials.auto.pkrvars.hcl.example .
cd ../windows-11 && packer init . && packer fmt -check . && packer validate -var-file=credentials.auto.pkrvars.hcl.example .
cd ../../opentofu && tofu fmt -check
```

If `validate` needs values the example var files lack, pass dummy `-var` values rather than reading the real `credentials*.hcl` files. Also render both answer-file templates with dummy values (e.g. a throwaway `packer console` or a small script) and confirm they are well-formed XML.

Run the repo's pre-commit hooks and gitleaks on the staged changes.

## Verification (Alton runs on the lab, after commit)

1. `packer build` the WS2022 template; confirm the VM shuts down by itself after sysprep and becomes template 9000.
2. Clone it once manually (or via the DC01 OpenTofu target) and confirm WinRM answers on the bootstrap IP within the `dc01_setup` timeout.
3. After DC01 and TOOL01 are both up, confirm the SIDs differ: on DC01 `(Get-ADDomain).DomainSID.Value`; on TOOL01 the local machine SID, e.g. `(Get-LocalUser -Name Administrator).SID.AccountDomainSid.Value`. They must not be equal.

Put these three steps in the runbook, and print them at the end of your summary.

## Commit

One commit, conventional style, e.g. `fix(infra): sysprep the WS2022 template; parameterize post-clone bootstrap network`. Don't push.
