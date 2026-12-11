# Cold-start deployment gaps

<!-- Source: Prompt F cold-start readiness pass (2026-12-05), plus the WS2022 sysprep finding from planning. Work these down in the deployment phase. Delete items as they are fixed. -->

**Fixed (2026-12-11):** the WS2022 sysprep blocker. Both Windows templates now sysprep and ship `sshd`; OpenTofu is pinned to 1.12.x and provisions the clones over SSH. TOOL01, CLIENT01 and CLIENT02 were rebuilt from them with `tofu`, and each changed IP, renamed, joined `montanifarms.com` and passed its verify step unattended. DC01 and HORIZON-CS01 have not been rebuilt this way yet. The fixes are in the git history (`git log -- infra/opentofu`).

**Goal:** a fresh Claude Code session with no context of this project (isolated config dir, fresh clone, a separate target environment, and only an operator inputs file) deploys the whole framework from the repo docs with no intervention.

## Blockers

1. **Tool-server portal settings are undocumented:** Portal URL, tool-server ID, API key (ADR-016 says it was removed; reconcile), SelfUrl, and the domain in `appsettings.json`. A newcomer cannot reach `adConnected: true`.
2. **Tool-server artifact is ambiguous.**
   - There are three install artifacts (zip, MSI, Setup EXE).
   - The build process isn't documented: the Windows build host (build01) and WiX.
   - It's unclear whether `install-service.ps1` ships in the zip.
   - `tool01_deploy_toolserver` (MSI install over SSH) first ran on the lab 2026-12-11 and failed with 1603. `build/artifacts/PraxovaToolServer.msi` dated from 2026-02-24 and held a framework-dependent .NET 8 build: the WiX project harvested the project's build output, not the self-contained publish the build scripts make. Fixed in the repo (the MSI now packages `publish/win-service` and refuses a framework-dependent one; `build-toolserver.sh` fails if the MSI copy-back fails; the deploy step prints the MSI's real error). The MSI rebuild then failed on build01 with NETSDK1045: build01 had only the .NET 8 SDK, and the code targets `net10.0` (the February MSI predates the move to .NET 10). After installing the .NET 10 SDK on build01, the rebuilt MSI installed on TOOL01 through `tool01_deploy_toolserver` and the service runs (LocalSystem, HTTP only: no TLS certificates yet).
3. **No LDAPS certificate step for DC01.** Infra never creates `svc-praxova`, and the docs use three different names for that account.

## Defaults tied to Alton's workstation or lab

4. `/home/alton/...` paths remain in the DEV and WIN runbooks.
5. `toolserver_msi_path` defaults to a path on Alton's workstation, and the plan fails if it's missing.
6. Hardcoded values: `extra_hosts: tool01.montanifarms.com` in compose, the SelfUrl default, and the Makefile's `HOST=packer@10.0.0.51`.
7. ISO filenames have no download source or checksum.

## Ordering and checks

8. After the API key is set, `llm` needs a restart too. DEPLOYMENT.md is fixed; the other docs still say only the agent.
9. `make pull-model` needs `/opt/praxova` to exist, and only `make deploy` creates it.
10. The `-target` flow needs placeholder passwords for unrelated ESXi, vCenter and Horizon variables.
11. Verification is missing for:
    - the image build;
    - the model install;
    - the browser CA trust import;
    - service-account tests;
    - the end-to-end ticket, whose success criteria are undefined.
12. The mTLS agent-certificate bootstrap isn't described.
13. Three deployment paths (manual, `make deploy`, OpenTofu bootstrap) are never reconciled. The GPU is described as both optional and required.
14. The Packer and OpenTofu node-name defaults differ (`pve` vs `pia-dev`).
15. Tool versions disagree across three docs.
16. It's unverified whether password SSH works on clones, given `harden.sh` and the bootstrap's password connection. Moving to key auth is planned.

## Also open

- `make env-check` doesn't enforce the unseal passphrase (`REQUIRED_ENV_KEYS` is empty).
- Can `docker compose` read `/etc/praxova/unseal.env` as non-root? The directory is root-only (mode 700).
- ARCHITECTURE.md says the tool-server host is configured in the portal, but compose and the `appsettings.json` defaults hardcode it.
- `pyyaml` is an unused dependency.
- docker-bootstrap model upload: the OpenTofu `file` provisioner can't resume an interrupted copy. Key auth would allow rsync.
