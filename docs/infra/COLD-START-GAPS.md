# Cold-start deployment gaps

<!-- Source: Prompt F cold-start readiness pass (2026-12-05), plus the WS2022 sysprep finding from planning. Work these down in the deployment phase. Delete items as they are fixed. -->

**Goal:** a fresh Claude Code session with no context of this project (isolated config dir, fresh clone, a separate target environment, and only an operator inputs file) deploys the whole framework from the repo docs with no intervention.

## Blockers

1. **WS2022 template is never sysprepped.** *Code fix landed (Prompt G); live verification pending.* Delete this item once a rebuilt template has been cloned successfully.
   - Was: the build set a temporary `build_ip` (`10.0.0.250`) and never ran sysprep, so clones kept the build IP (OpenTofu stalled at `dc01_setup` on `template_ip` `10.0.0.90`) and probably shared one machine SID.
   - Now: `infra/packer/windows-server-2022` has `sysprep-unattend.pkrtpl.xml` and `scripts/sysprep.ps1` (replaces `cleanup.ps1`); clones boot on `clone_bootstrap_ip`. Both Windows templates take the bootstrap network as Packer variables, and in both, sysprep runs `/shutdown` from a scheduled task while a `shell-local` step waits for the VM to stop through the Proxmox API (waiting over WinRM fails: `/generalize` removes the build IP mid-run). The first lab build got through Setup, Windows Update and cleanup, and failed exactly there.
   - Done on the lab (2026-12-09): check 1. The WS2022 build ran sysprep, the VM powered itself off and became template 9000.
   - Done on the lab (2026-12-09): check 3. TOOL01 was cloned from the new template, and its machine SID differs from the DC01 domain SID.
   - Then `tofu apply` stopped at `tool01_setup`: OpenTofu 1.13 dropped WinRM provisioners. The `.tf` files now connect over SSH, and both Windows templates install the OpenSSH Server (`infra/packer/shared/install-openssh-server.ps1`). On the lab (2026-12-10) SSH login worked, but 1.13's `remote-exec` quotes the script path for a POSIX shell and `cmd.exe` cannot run it, so OpenTofu is pinned to `< 1.13.0` (use 1.12.13).
   - Done on the lab (2026-12-11): WS2022 template rebuilt with `sshd`, OpenTofu 1.12.13, TOOL01 recreated; `tool01_setup` ran over SSH, and TOOL01 moved to `.201` as `TOOL01` and joined the domain. Three bugs turned up and are fixed in the repo: `tool01.tf` never passed `NewHostname` (Phase 1 failed, yet remote-exec reported success); the join failed because the domain Administrator password predated the current `windows_admin_password` (Alton aligned them); `tool01_verify` passed without checking the join. Setup parameters now travel in an uploaded JSON file instead of the `.cmd` command line, and the member verify steps fail unless the join happened.
   - Second TOOL01 rebuild (2026-12-11, `sshd` now on DC01): setup and join worked, but `tool01_verify` failed with `Domain: WORKGROUP`. The computer object from the previous TOOL01 was still in AD, so the "account exists" wait passed at once and the check ran before Phase 2b. The wait now requires the account's `pwdLastSet` to change and then follows the member's reboot on port 22.
   - Pending on the lab: a TOOL01 rebuild with the new wait passing; `tool01_deploy_toolserver` over SSH; rebuild the Windows 11 template before relying on CLIENT01/02.
2. **Tool-server portal settings are undocumented:** Portal URL, tool-server ID, API key (ADR-016 says it was removed; reconcile), SelfUrl, and the domain in `appsettings.json`. A newcomer cannot reach `adConnected: true`.
3. **Tool-server artifact is ambiguous.**
   - There are three install artifacts (zip, MSI, Setup EXE).
   - The build process isn't documented: the Windows build host (build01) and WiX.
   - It's unclear whether `install-service.ps1` ships in the zip.
4. **No LDAPS certificate step for DC01.** Infra never creates `svc-praxova`, and the docs use three different names for that account.

## Defaults tied to Alton's workstation or lab

5. `/home/alton/...` paths remain in the DEV and WIN runbooks.
6. `toolserver_msi_path` defaults to a path on Alton's workstation, and the plan fails if it's missing.
7. Hardcoded values: `extra_hosts: tool01.montanifarms.com` in compose, the SelfUrl default, and the Makefile's `HOST=packer@10.0.0.51`.
8. ISO filenames have no download source or checksum.

## Ordering and checks

9. After the API key is set, `llm` needs a restart too. DEPLOYMENT.md is fixed; the other docs still say only the agent.
10. `make pull-model` needs `/opt/praxova` to exist, and only `make deploy` creates it.
11. The `-target` flow needs placeholder passwords for unrelated ESXi, vCenter and Horizon variables.
12. Verification is missing for:
    - the image build;
    - the model install;
    - the browser CA trust import;
    - service-account tests;
    - the end-to-end ticket, whose success criteria are undefined.
13. The mTLS agent-certificate bootstrap isn't described.
14. Three deployment paths (manual, `make deploy`, OpenTofu bootstrap) are never reconciled. The GPU is described as both optional and required.
15. The Packer and OpenTofu node-name defaults differ (`pve` vs `pia-dev`).
16. Tool versions disagree across three docs.
17. It's unverified whether password SSH works on clones, given `harden.sh` and the bootstrap's password connection. Moving to key auth is planned.

## Also open

- `make env-check` doesn't enforce the unseal passphrase (`REQUIRED_ENV_KEYS` is empty).
- Can `docker compose` read `/etc/praxova/unseal.env` as non-root? The directory is root-only (mode 700).
- ARCHITECTURE.md says the tool-server host is configured in the portal, but compose and the `appsettings.json` defaults hardcode it.
- `pyyaml` is an unused dependency.
- docker-bootstrap model upload: the OpenTofu `file` provisioner can't resume an interrupted copy. Key auth would allow rsync.
