# Redeploy after the Lucid → Praxova rename

The rename is a clean break: there are no aliases or fallbacks for the old names. This runbook lists every runtime-visible change, what survives, and the order to redeploy. Rollback point: git tag `pre-rebrand`.

> Docker image, container and volume names were already `praxova-*` before this rename (`praxova-admin:latest`, `praxova-agent:latest`, `praxova-admin-data`, ...), as were the Windows service name `PraxovaToolServer`, the install directory `Praxova\ToolServer` and the Event Log source. Those do **not** change.

## 1. Runtime-visible changes (old → new)

| Area | Old | New |
|---|---|---|
| Env var | `LUCID_API_KEY` | `PRAXOVA_API_KEY` (compose, `.env`, agent and llm entrypoints, `docker-bootstrap` writes it) |
| Env var | `LUCID_AGENT_NAME`, `LUCID_ADMIN_URL` | `PRAXOVA_AGENT_NAME`, `PRAXOVA_ADMIN_URL` |
| Env var | `LUCID_SERVICENOW_INSTANCE/_USERNAME/_PASSWORD` (demo scripts), `LUCID_SVC_PASSWORD` (UI example text) | `PRAXOVA_SERVICENOW_*`, `PRAXOVA_SVC_PASSWORD` |
| Compose network | `lucid-net` | `praxova-net` |
| SQLite DB (container) | `/app/data/lucid-admin.db` | `/app/data/praxova-admin.db` (volume `praxova-admin-data`) |
| SQLite DB (dev) | `lucid-admin-dev.db` | `praxova-admin-dev.db` |
| Serilog file | `logs/lucid-admin-.log` | `logs/praxova-admin-.log` |
| Admin assembly | `LucidAdmin.Web.dll` | `Praxova.Admin.Web.dll` (entrypoint updated) |
| Auth cookie | `LucidAdmin.Auth` | `Praxova.Admin.Auth` |
| JWT issuer / audience defaults | `LucidAdmin` | `PraxovaAdmin` (`Jwt:Issuer`, `Jwt:Audience`; override in config to keep old values) |
| AD role groups (LDAP auth) | `LucidAdmin-Admins`, `-Operators`, `-Viewers` | `PraxovaAdmin-Admins`, `-Operators`, `-Viewers` |
| Python dists / CLI | `lucid-it-agent`, `lucid-tool-server`, `lucid-agent` | `praxova-agent`, `praxova-tool-server`, `praxova-agent` |
| Default agent name (code default) | `lucid-agent-01` | `praxova-agent-01` (compose sets `AGENT_NAME` explicitly: `helpdesk-01`, `cert-agent-01`, unchanged) |
| Log paths in `config/*.yaml.example` | `/var/log/lucid-agent/` | `/var/log/praxova-agent/` |
| Tool server executable | `LucidToolServer.exe` | `Praxova.ToolServer.exe` |
| MSI file | `LucidToolServer.Installer.msi` (in `build/artifacts/`) | `PraxovaToolServer.msi` |
| Lab AD test objects (`env-setup/`) | OU `LucidTest`, share `LucidTestShare`, groups `LucidTest-*`, user `svc-lucid-agent`, OU `Lucid-IT-Test` | `PraxovaTest`, `PraxovaTestShare`, `PraxovaTest-*`, `svc-praxova-agent`, `Praxova-IT-Test` |
| Ubuntu template dir | `/opt/praxova/it-agent` | `/opt/praxova/agent-framework` (only matters for newly built templates) |
| Makefile banner | `lucid-it-agent pipeline` | `praxova-agent-framework pipeline` |

Unchanged on purpose: WiX `UpgradeCode` (`84ACB1D3-9291-4DD4-9676-550584B7A4CD`), Visual Studio project GUIDs, EF Core table names and migration IDs, service name `PraxovaToolServer`.

## 2. Data survival

| Item | Survives? | What to do |
|---|---|---|
| SQLite DB contents (agents, workflows, rulesets, users, audit, API keys, encrypted secrets) | **Yes**, if the file is carried over | Table names and migration IDs did not change, so the new `PraxovaDbContext` opens the old schema. Copy `lucid-admin.db` to `praxova-admin.db` inside the `praxova-admin-data` volume (see 3.1). Without this the portal starts with an empty new DB. |
| Envelope-encrypted secrets (ADR-015) | **Yes** | KEK comes from `PRAXOVA_UNSEAL_PASSPHRASE` (unchanged; the portal reads the unseal passphrase from this variable or via `POST /api/v1/system/unseal`) and DEKs live in the DB. No product name feeds the key derivation. Unseal with the same master key. |
| Internal CA, portal and agent certs under `/app/data/certs` (ADR-014) | **Yes** | Files live in the same volume; subject names were not changed, so issued mTLS certificates remain valid. |
| API keys (hashed in DB) | **Yes** | The `PRAXOVA_API_KEY` in `.env` must hold the same key value; only the variable name changed. Rename it in `.env`. |
| Browser sessions (cookie) | No | Cookie name changed, users sign in again. |
| Issued JWTs (default 60 min lifetime) | No | Issuer/audience changed; clients re-authenticate. To avoid even that, set `Jwt__Issuer` / `Jwt__Audience` to `LucidAdmin` in the environment. |
| Data Protection keys | n/a | The portal does not persist a Data Protection key ring or set an application name; the cookie ticket is not reused across restarts of the container today. |
| AD-group based roles | **Needs action** | Create (or rename) the AD groups `PraxovaAdmin-Admins`, `-Operators`, `-Viewers` and re-add members, or set the group names in the portal AD settings. Until then LDAP users get the default role or are denied. Local `admin` login is unaffected. |
| Agent registrations / ServiceNow settings in the DB | **Yes** | Stored by name in the DB; agent names in compose are unchanged. |
| Tool server config (`appsettings.json`, `certs/`) | **Yes** | Same install directory; back it up first anyway (see 3.3). |
| Lab AD test objects named `Lucid*` | No | Re-run `env-setup/dc/Setup-TestEnvironment.ps1` (creates the `Praxova*` objects) and clean the old ones. |
| LLM volumes, model files (`praxova-llm-models`, `praxova-llm-certs`) | **Yes** | Unchanged names. (The old `praxova-ollama-models` volume is unused; remove it when you no longer need a rollback.) |

## 3. Ordered redeploy

Do the **OpenTofu pre-flight (section 5)** before any `tofu apply`. Steps below do not need `tofu apply`.

### 3.1 Docker host (admin portal, agent, LLM)

1. Back up: `docker run --rm -v praxova-admin-data:/d -v "$PWD":/b alpine tar czf /b/admin-data-pre-rebrand.tgz -C /d .`
2. Update the repo on the host: `git fetch && git checkout <rebrand commit>` (or copy the new tree), then update `.env`: rename `LUCID_API_KEY` → `PRAXOVA_API_KEY` (same value) and any other `LUCID_*` variable you set.
3. Build and load images as you normally do (`make` targets; this runbook does not build anything).
   Then make sure the LLM volume has a GGUF model (section 9): `make pull-model LLM_MODEL_PATH=…` or `LLM_MODEL_URL=…`, or let the OpenTofu bootstrap do it.
4. Carry the DB over with a **copy** (keeps rollback possible):
   `docker run --rm -v praxova-admin-data:/d alpine sh -c 'cp /d/lucid-admin.db /d/praxova-admin.db'` (also copy `lucid-admin.db-wal`/`-shm` if present, after stopping the portal).
5. `docker compose down`, then `docker compose up -d`. The Docker network keeps its name `praxova-network`, but one created before the rename carries the compose label `lucid-net`, `down` does not remove it, and `up` then fails with "has incorrect label". `scripts/deploy-containers.sh` (2026-12-12) removes such a network when nothing is attached; by hand: `docker network rm praxova-network` after `down`.
6. Unseal the portal with the same passphrase. `PRAXOVA_UNSEAL_PASSPHRASE` is **required** in `.env` (or `/etc/praxova/unseal.env`); without it the portal starts sealed (the unseal API is only a manual fallback). Verify: sign in, secrets decrypt (open a service account), `/api/health/` is healthy, agents show as registered.
7. Agent and LLM containers pick up `PRAXOVA_API_KEY`; confirm the agent cert bootstrap log line no longer says "Skipping agent client cert bootstrap".
8. Create the `PraxovaAdmin-*` AD groups (section 2) and test an LDAP login.
9. After a few days: delete `lucid-admin.db*` from the volume.

### 3.2 Workstation / Python
`python3 -m venv .venv && .venv/bin/pip install -e agent -e tool-server/python` (old dists `lucid-it-agent`/`lucid-tool-server` must be uninstalled: `pip uninstall lucid-it-agent lucid-tool-server`).

### 3.3 TOOL01 (Windows tool server)
The MSI keeps the same UpgradeCode, product install directory and service name, so a normal **major upgrade** replaces the old product; `AllowSameVersionUpgrades` is enabled.

1. On TOOL01, back up `C:\Program Files\Praxova\ToolServer\appsettings.json` and the `certs\` folder (the MSI does not own user-added certs).
2. Build the MSI on build01 (`make build-toolserver-msi` / `scripts/build-toolserver.sh --msi`; output `PraxovaToolServer.msi`). **Not verified on Linux: WiX only runs on Windows. Please build and test it there.**
3. Install: `msiexec /i PraxovaToolServer.msi /qn /l*v install.log` (the OpenTofu `tool01-deploy.tf` already uses this exact name).
4. Check `Get-Service PraxovaToolServer` points at `...\Praxova.ToolServer.exe` and is running. If the upgrade does not remove the old product (Programs and Features still lists a second entry, or `LucidToolServer.exe` remains), uninstall the old one first: `msiexec /x {old product code} /qn` (or `sc.exe stop PraxovaToolServer; sc.exe delete PraxovaToolServer` and delete the old exe), then install the new MSI.
5. Restore `appsettings.json` / `certs\` if they were overwritten. mTLS certs are unchanged, so no cert re-bootstrap is needed unless the cert files were lost.
6. From the agent, run a capability call (for example `ad-password-reset` against a test user) to confirm mTLS and AD access.

## 4. Rollback
- Code: `git checkout pre-rebrand` (local tag, not pushed).
- Images: previous image tars are in `build/artifacts/` (`praxova-admin-<sha>.tar`, `praxova-llm-<sha>.tar`; older builds also have `ollama-latest.tar`); `docker load -i` the previous one.
- DB: the old `lucid-admin.db` is still in the volume (step 3.1.4 copies rather than renames); restore the old `.env` variable names and compose file.
- Tool server: the old MSI is `build/artifacts/LucidToolServer.Installer.msi`; uninstall the new product and reinstall it.

## 5. Existing OpenTofu drift: deal with this BEFORE any `tofu apply`

As of 2026-12-02 `tofu plan` (in `infra/opentofu` and `infra/opentofu/docker-bootstrap`) shows drift that **predates the rebrand**: the `.tf` files are unchanged from the original infra repo (only secret defaults, DNS/datastore variables and examples changed in the hygiene work), and the live VMs were modified in Proxmox outside OpenTofu. Nothing in the rebrand touches infrastructure resources. Decide, per item, whether the `.tf` or the live state is the desired state. This section is documentation only; do not run commands that change anything while deciding.

1. **`on_boot` false → true on all 8 VMs, and `started` false → true on client01, client02, horizon_cs01 and tool01.** Applying would enable autostart everywhere and **power on VMs that are currently off**. Either edit the `.tf` (`on_boot = false`, `started = false`) to match reality, or accept the change deliberately.
2. **docker01 `hostpci`.** The live VM uses a raw PCI device id `0000:09:00`; `docker01.tf` uses the resource mapping named by `docker_gpu_mapping` (Datacenter > Resource Mappings > PCI). The OpenTofu API token cannot make this switch itself: Proxmox refuses with `only root can set 'hostpci0' config for non-mapped devices` (replacing a raw-id device needs `root@pam`). Seen on 2026-12-09. On 2026-12-11 it turned out the node has two Titan Xp cards and that reseating them during the workstation reinstall moved their PCI addresses: mapping `nvidia` points at `0000:43:00`, the other card, and a new mapping `nvidia2` points at `0000:09:00.0`, the card docker01 uses. `docker_gpu_mapping` therefore defaults to `nvidia2`. Make the change once as `root@pam`, with docker01 shut down: `qm set 110 --hostpci0 mapping=nvidia2,pcie=1` on the node (or the UI: docker01 > Hardware > PCI Device > Mapped Device `nvidia2`, PCI-Express on, Primary GPU off), then start it and check `nvidia-smi` inside. The plan then stops showing it. **Resolved 2026-12-11:** docker01 is on `nvidia2`, and `tofu plan` no longer lists docker01.
3. **`null_resource.docker_bootstrap` in `docker-bootstrap/` is tainted** (an earlier apply failed partway) because the old script ran `docker compose exec ollama ollama pull`, and there is no `ollama` service any more (fixed in section 9; the replacement now needs a model source). `tofu apply` would destroy and recreate it, re-running the bootstrap provisioners against docker01 (creating the admin API key, rewriting `PRAXOVA_API_KEY` in `.env`, etc.). Options: (a) re-run intentionally as part of this redeploy, after backing up `.env` and the portal DB; or (b) if the bootstrap is known to be complete, `tofu untaint null_resource.docker_bootstrap` so the plan is clean. Note the bootstrap script now writes `PRAXOVA_API_KEY`.

After resolving these, `tofu plan` should show no resource changes (output-text diffs are fine).

## 6. .NET 10 retarget (same release as the rename)
- Admin portal and tool server now target `net10.0`; Microsoft packages (EF Core, JwtBearer, WindowsServices, DirectoryServices) are on 10.0.15.
- `admin/dotnet/Dockerfile` uses `mcr.microsoft.com/dotnet/{sdk,aspnet}:10.0`, so the admin image **must be rebuilt** and pulled/loaded on the docker host (the Docker build was not run here). The tool-server Dockerfile (Windows containers, not used by the current deployment) uses `10.0-windowsservercore-ltsc2022`.
- The tool-server MSI payload is a self-contained `win-x64` publish, so TOOL01 needs no separate .NET runtime install. The build host (build01) needs the .NET 10 SDK instead of .NET 8.
- Build warnings: `SYSLIB0057` (obsolete `X509Certificate2` constructors) was cleaned up in Cleanup D, see §8.

## 7. LLM provider ids (Cleanup D)

Portal and agent now share one list, `contracts/llm-provider-ids.json`, enforced by `ProviderContractTests` (.NET) and `agent/tests/test_llm_provider_contract.py`.

| Id | Status |
|---|---|
| `llm-llamacpp` | Canonical for the default stack (llama.cpp over TLS). Base URL **must end in `/v1`**, e.g. `https://llm:8443/v1`. |
| `llm-openai`, `llm-anthropic`, `llm-azure-openai` | Unchanged. |
| `llm-ollama` | **Removed** (no TLS). Not selectable in the portal; the agent raises an explicit error naming `llm-llamacpp`. |
| `llm-bedrock` | **Not selectable** (`IsImplemented=false`): the agent never had a Bedrock driver. |
| `llm-local` | Gone. It was an early alias for llama.cpp in the legacy pipeline factory and the portal never emitted it. |

Also changed: the agent image installed only the `drivers-prompt-ollama` extra, so `llm-llamacpp` (OpenAI client) could fail with a missing dependency. `agent/requirements.txt` and `pyproject.toml` now install `griptape[drivers-prompt-anthropic]` (the OpenAI client is a core Griptape dependency). **Rebuild the agent image.**

**Data step: check existing LLM service accounts before redeploying.** The user guide used to tell people to create the llama.cpp account with provider `llm-ollama` and endpoint `https://llm:8443`; such a row will not work after this change. On start the portal logs one `Error` per LLM account whose provider is no longer supported (look for "no longer supported" in the admin-portal log). Fix it in the portal UI if the edit form opens; otherwise in the DB (stop the portal first, back up `praxova-admin.db`):

```sql
-- list affected rows
SELECT Id, Name, Provider, ConfigurationJson FROM ServiceAccounts WHERE Provider IN ('llm-ollama','llm-bedrock');
-- then, per row, set Provider='llm-llamacpp' and make ConfigurationJson contain base_url ending in /v1
```
Verify the column names against your DB (`.schema ServiceAccounts`) first. There is no automatic migration, because Ollama rows may point at plain-HTTP servers that cannot simply be re-labelled.

## 8. SYSLIB0057 cleanup (Cleanup D)
Five obsolete `X509Certificate2` byte/path constructor calls were replaced (portal build 112 → 109 warnings, tool server 193 → 191; `new X509Certificate2(X509Certificate)` is not obsolete and was left alone). DER from a PEM body now uses `X509CertificateLoader.LoadCertificate` (`InternalPkiService`, `TrustedCertificateStore` ×2); the tool-server CA uses `X509Certificate2.CreateFromPem(File.ReadAllText(...))`; the PEM→PFX re-export for Kestrel uses `X509CertificateLoader.LoadPkcs12(bytes, null)` with default key-storage flags (same as before). **Verify on TOOL01 after installing the new MSI** that HTTPS on 8443 starts and an mTLS call succeeds (Windows key-storage behavior cannot be tested on Linux).

## 9. Ollama sweep (Prompt E): model provisioning and removed code

- **`ollama_model` is gone** from `infra/opentofu/docker-bootstrap` (variables, env, outputs, examples). The bootstrap now provisions the GGUF model into the `praxova-llm-models` volume (`/models/model.gguf`) from **either**:
  - `llm_model_local_path`: a file on the machine running `tofu` (`~` expanded), copied to docker01 with the ssh `file` provisioner. Recommended when you already have the model or rebuild often;
  - `llm_model_url`: downloaded on docker01.

  **Exactly one is required** (lifecycle preconditions fail the plan naming both variables; a missing local file fails too). `llm_model_sha256` is optional and verified on docker01 (mismatch fails the bootstrap). Triggers use the source string and sha only, never a hash of the model.
- A copied file lands in `/var/tmp/praxova-model/` on docker01, then `scripts/provision-model.sh` moves it into the volume (skipped if the volume already has the file with the right sha256/size) and restarts the `llm` container if it installed a new file. The staging directory is deleted afterwards.
- The upload resource re-runs only when its source, sha or `deployment_tag` changes. After rebuilding docker01 with unchanged variables, change `deployment_tag` or force both resources (`-replace=null_resource.llm_model_upload -replace=null_resource.docker_bootstrap`); otherwise the bootstrap fails at the model step with the file missing.
- The bootstrap connection is password-based, so the file provisioner is used (not resumable). With key auth, `rsync --partial` would be faster for rebuilds; `make pull-model LLM_MODEL_PATH=…` already uses rsync over your SSH key.
- **`make pull-model`** accepts exactly one of `LLM_MODEL_URL` / `LLM_MODEL_PATH` (plus optional `LLM_MODEL_SHA256`) and runs the same `scripts/provision-model.sh`.
- The unused `ollama_ip` variable was removed from the root and `backup/` OpenTofu configs; if your real `terraform.tfvars` sets it, tofu prints an "undeclared variable" warning: delete the line. Likewise delete `ollama_model` from `docker-bootstrap/terraform.tfvars`.
- Packer `ubuntu-docker-host`: no more `/opt/praxova/{ollama,…}` or `ollama-models` directories, and `rsync` is installed. Existing templates are unaffected.
- The legacy `agent.pipeline`, `agent.main` and `agent.drivers` were deleted (the deployed agent runs `agent.runtime.cli`), together with `config/agent.yaml.example`, which no code read.
