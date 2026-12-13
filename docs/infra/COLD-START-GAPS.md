# Cold-start deployment gaps

<!-- Source: Prompt F cold-start readiness pass (2026-12-05), plus the WS2022 sysprep finding from planning. Work these down in the deployment phase. Delete items as they are fixed. -->

**Fixed (2026-12-11):** the WS2022 sysprep blocker. Both Windows templates now sysprep and ship `sshd`; OpenTofu is pinned to 1.12.x and provisions the clones over SSH. TOOL01, CLIENT01 and CLIENT02 were rebuilt from them with `tofu`, and each changed IP, renamed, joined `montanifarms.com` and passed its verify step unattended. DC01 and HORIZON-CS01 have not been rebuilt this way yet. The fixes are in the git history (`git log -- infra/opentofu`).

**Fixed (2026-12-12), found starting the lab portal on a new database:**
- The portal crash-looped when its data volume held a certificate file its database had no record of; it now issues a new certificate.
- `bootstrap.sh` talked plain HTTP to an API that redirects to HTTPS, and sent `displayName` instead of `display_name`. It now uses HTTPS, validated against the portal CA, and the right field.
- `agent_name` defaulted to `test-agent` (compose runs `helpdesk-01`, so a 403 `agent_mismatch`); the default is now `helpdesk-01`.
- `bootstrap.sh` restarted only the agent, which kept its old environment; it now recreates the agent and the LLM server (`up -d`).
- The LLM server kept a certificate from an older CA, and corrupted every issued PEM because it did not decode the JSON escape `\u002B` (an escaped `+`). Both are fixed in its entrypoint.
- `make deploy` overwrote the host's bootstrap-written `PRAXOVA_API_KEY` with the workstation's; it now keeps the host's.
- When the host's stack env file had no final newline, `bootstrap.sh` appended `PRAXOVA_API_KEY` onto the last variable's line, so the key stayed unset. Both the bootstrap and `make deploy` now make sure the file ends with a newline.
- The LLM image pinned llama.cpp `b4677` (early 2025), which cannot load newer architectures such as `qwen35` (Qwen3.5); the server exited with `unknown model architecture`. It now builds v1.1.1, and the build fails if `llama-server` has no OpenSSL (no HTTPS).
- The portal image had no `_framework/blazor.web.js` since the .NET 10 retarget: the SDK adds the package that holds it only when it sees `.razor` files at restore time, and the Dockerfile restores with just the `.csproj` files. Pages rendered but nothing on them was interactive. The project now sets `RequiresAspNetWebAssets`, and the image build fails without the file.
- The portal's cookie-encryption (data-protection) keys lived in the container and were lost on every recreate, signing everyone out; they now persist in the data volume. The Agents page had no `[Authorize]` and rendered for signed-out visitors; a test now requires every page to declare `[Authorize]` or `[AllowAnonymous]`.

**Fixed (2026-12-13), portal configuration after a rebuild:** a new portal database no longer needs the portal UI. `infra/opentofu/docker-bootstrap/portal.tf` sets the admin password (`null_resource.portal_admin_password`, through the new `POST /api/auth/change-password`) before the agent and tool-server steps log in, then (`null_resource.portal_configure`) creates or updates the `local-llm` and `servicenow` service accounts (ServiceNow credentials from the new sensitive tfvars, stored in the portal's encrypted store), assigns them and the assignment group to `helpdesk-01` (its API keys follow), registers `svc-praxova` as the AD service account with its password, maps the tool server's capabilities to it (so `ad-credentials` no longer returns 404 `NoAdMapping`), runs each account's connectivity test and restarts the agent. Admin users may now store credentials through `PUT /api/v1/service-accounts/{id}/credentials` (reading them stays API-key-only). The tool-server step (old item 1) has run on the lab: `toolserver_configure` applied and `tofu plan` shows no changes.

**Goal:** a fresh Claude Code session with no context of this project (isolated config dir, fresh clone, a separate target environment, and only an operator inputs file) deploys the whole framework from the repo docs with no intervention.

## Blockers

2. **Tool-server artifact is ambiguous.**
   - There are three install artifacts (zip, MSI, Setup EXE).
   - The build process isn't documented: the Windows build host (build01) and WiX.
   - It's unclear whether `install-service.ps1` ships in the zip.
   - `tool01_deploy_toolserver` (MSI install over SSH) first ran on the lab 2026-12-11 and failed with 1603. `build/artifacts/PraxovaToolServer.msi` dated from 2026-02-24 and held a framework-dependent .NET 8 build: the WiX project harvested the project's build output, not the self-contained publish the build scripts make. Fixed in the repo (the MSI now packages `publish/win-service` and refuses a framework-dependent one; `build-toolserver.sh` fails if the MSI copy-back fails; the deploy step prints the MSI's real error). The MSI rebuild then failed on build01 with NETSDK1045: build01 had only the .NET 8 SDK, and the code targets `net10.0` (the February MSI predates the move to .NET 10). After installing the .NET 10 SDK on build01, the rebuilt MSI installed on TOOL01 through `tool01_deploy_toolserver` and the service runs (LocalSystem, HTTP only: no TLS certificates yet; `toolserver_configure` now provides them, see item 1).
3. **No LDAPS certificate step for DC01.** Infra never creates `svc-praxova` in AD (the docker-bootstrap only registers it in the portal, with the password from `ad_service_account_password`), and the docs use three different names for that account. Until DC01 serves LDAPS, `portal_configure` reports the AD connectivity test as a warning.

## Defaults tied to Alton's workstation or lab

4. `/home/alton/...` paths remain in the DEV and WIN runbooks.
5. `toolserver_msi_path` defaults to a path on Alton's workstation, and the plan fails if it's missing.
6. Hardcoded values: `extra_hosts: tool01.montanifarms.com` in compose, the SelfUrl default, and the Makefile's `HOST=packer@10.0.0.51`.
7. ISO filenames have no download source or checksum.

## Ordering and checks

8. After the API key is set, `llm` needs it too, and a `restart` does not re-read `.env` (`up -d` does). `bootstrap.sh` and DEPLOYMENT.md §7 now recreate both; check the other docs.
9. `make pull-model` needs `/opt/praxova` to exist, and only `make deploy` creates it.
10. The `-target` flow needs placeholder passwords for unrelated ESXi, vCenter and Horizon variables.
11. Verification is missing for:
    - the image build;
    - the model install;
    - the browser CA trust import;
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
- The tool-server TLS certificate is not auto-renewed (ADR-014 promises renewal); until then, re-run `configure-toolserver.ps1` / `toolserver_configure` before it expires (365 days).
- The portal certificate has no SAN for the Docker host's name or IP; `configure-toolserver.ps1` and the tool server's portal client validate only the chain to the Praxova CA, not the host name.
- The assignment group name disagrees: the portal seeds `helpdesk-01` with `Helpdesk` (`WorkflowSeeder.cs`), the docs and test-ticket scripts use `Help Desk`, and the lab's real ServiceNow group name is not recorded in the repo. `agent_assignment_group` (default `Help Desk`) sets it, and `portal_configure` fails if ServiceNow has no group with that exact name.
- The agent's workflow is not set by the bootstrap: a new database links `helpdesk-01` to the seeded `customer-it-dispatch` workflow, and `portal_configure` keeps whatever is assigned (it warns if none).
- `ad-computer-lookup` (used by the agent's software-install path) is not in the tool server's `CapabilityEndpointMap`, so it is not in the default `toolserver_capabilities`; the DEPLOYMENT.md table listed `ad-account-unlock`, which the portal does not define (it has `ad-user-unlock`). See the capability-routing drift note in CLAUDE.md.
