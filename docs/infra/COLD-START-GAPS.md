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

**Goal:** a fresh Claude Code session with no context of this project (isolated config dir, fresh clone, a separate target environment, and only an operator inputs file) deploys the whole framework from the repo docs with no intervention.

## Blockers

1. **Tool-server portal settings (addressed, pending a lab run):** `tool-server/dotnet/scripts/configure-toolserver.ps1` (run by `infra/opentofu/docker-bootstrap/toolserver.tf` on TOOL01) registers the tool server, creates its portal API key, issues its TLS cert and writes Portal URL, tool-server ID, API key, SelfUrl and the domain into `appsettings.json`. ADR-016 now notes that the tool server's own key to the portal is separate from the removed agent → tool-server key. Documented in `docs/DEPLOYMENT.md` §6.2 and the Windows infra runbook §3. Not yet run against the lab; `adConnected: true` also needs item 3.
2. **Tool-server artifact is ambiguous.**
   - There are three install artifacts (zip, MSI, Setup EXE).
   - The build process isn't documented: the Windows build host (build01) and WiX.
   - It's unclear whether `install-service.ps1` ships in the zip.
   - `tool01_deploy_toolserver` (MSI install over SSH) first ran on the lab 2026-12-11 and failed with 1603. `build/artifacts/PraxovaToolServer.msi` dated from 2026-02-24 and held a framework-dependent .NET 8 build: the WiX project harvested the project's build output, not the self-contained publish the build scripts make. Fixed in the repo (the MSI now packages `publish/win-service` and refuses a framework-dependent one; `build-toolserver.sh` fails if the MSI copy-back fails; the deploy step prints the MSI's real error). The MSI rebuild then failed on build01 with NETSDK1045: build01 had only the .NET 8 SDK, and the code targets `net10.0` (the February MSI predates the move to .NET 10). After installing the .NET 10 SDK on build01, the rebuilt MSI installed on TOOL01 through `tool01_deploy_toolserver` and the service runs (LocalSystem, HTTP only: no TLS certificates yet; `toolserver_configure` now provides them, see item 1).
3. **No LDAPS certificate step for DC01.** Infra never creates `svc-praxova`, and the docs use three different names for that account.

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
- The tool-server TLS certificate is not auto-renewed (ADR-014 promises renewal); until then, re-run `configure-toolserver.ps1` / `toolserver_configure` before it expires (365 days).
- The portal certificate has no SAN for the Docker host's name or IP; `configure-toolserver.ps1` and the tool server's portal client validate only the chain to the Praxova CA, not the host name.
- A new portal database starts with `admin`/`admin` (password change forced in the UI). Setting it to `portal_admin_password` is a manual step before docker-bootstrap; `bootstrap.sh` detects the default password and says so. There is no API to change it.
- `svc-praxova`, the capability mappings and DC01 LDAPS are still manual; until a mapping with an AD service account exists, the tool server's `ad-credentials` fetch returns 404 `NoAdMapping`.
