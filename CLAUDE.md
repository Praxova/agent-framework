# Praxova Agent Framework

<!-- Maintainer notes (stripped before the model sees them):
     Keep this file under 200 lines. Domain detail belongs in .claude/rules/*.md (path-scoped),
     not here. Every fact below was checked against the code on 2026-12-03; re-check before editing. -->

Praxova is an AI-assisted IT helpdesk automation platform (Apache 2.0, public repo `Praxova/agent-framework`,
formerly "Lucid IT Agent"). A Python/Griptape **agent** polls ServiceNow, classifies tickets with an LLM, runs
configurable workflows, and calls privileged operations on a Windows **tool server** (Active Directory, NTFS).
A Blazor Server **admin portal** holds configuration, secrets, approvals and the audit log.

**Security stance: the agent is the least-trusted component.** It holds no production credentials (the tool
server and portal do), authenticates to the tool server with an mTLS client certificate plus short-lived,
scoped operation tokens issued by the portal, destructive actions can require human approval, and every
action is written to a hash-chained audit log. Do not change code in a way that gives the agent more power.

## Repo map

- `admin/dotnet/` – admin portal (Blazor Server + minimal-API REST, EF Core, SQLite/SQL Server). `Praxova.Admin.{Core,Infrastructure,Web}` + tests
- `tool-server/dotnet/` – Windows tool server (.NET 10 service) + WiX installer/bundle. `Praxova.ToolServer*`
- `tool-server/python/` – small FastAPI tool server (dev/legacy); `connectors/` – ServiceNow helpers
- `agent/` – Python agent: `runtime/` (workflow engine, executors, triggers), `classifier/`, `routing/`, `drivers/`, `tools/`, `cert_agent/`
- `docker/` + `docker-compose.yml` – llama.cpp LLM server image, cert tool server, helpers
- `infra/` – Packer templates + OpenTofu for the Proxmox lab (**plan only**; see `.claude/rules/infra.md`)
- `env-setup/` – PowerShell for the AD/ServiceNow test environment; `scripts/`, `packaging/`, `Makefile` – build/deploy
- `docs/` – `README.md` (index), `ARCHITECTURE.md`, `adr/`, `prompts/` (historical build prompts), `rebrand/`, `user-guide/`
- `.claude/` – shared Claude Code rules, hooks, skills, agents

## Commands (run from repo root; they all work today)

```bash
# .NET (SDK 10; targets net10.0)
(cd admin/dotnet && dotnet build Praxova.Admin.sln && dotnet test Praxova.Admin.sln)
(cd tool-server/dotnet && dotnet test tests/Praxova.ToolServer.Tests)   # the .sln also holds WiX projects; WiX builds only on Windows

# Python (one root venv; Python >= 3.10, containers use 3.12)
python3 -m venv .venv && .venv/bin/pip install -e "agent[dev]" -e tool-server/python
(cd agent && ../.venv/bin/python -m pytest)
(cd tool-server/python && ../../.venv/bin/python -m pytest)

# Stack and checks
docker compose config -q                      # validate; `docker compose up -d` needs a real .env (see .env.example)
docker compose --profile cert config -q       # cert agent + cert tool server are behind the `cert` profile
gitleaks detect --no-git -c .gitleaks.toml --redact   # secret scan (also runs as a pre-commit hook and in CI)
pre-commit install                            # once per clone
```

Baseline results are in `docs/rebrand/BASELINE-TESTS.md` (admin 11, tool server 23, agent 88 passed + 8 skipped,
Python tool server 66). Use the `/verify` skill to run everything. `make local-*` wraps compose; `make deploy*`,
`make ship`, `make full` push to the lab Docker host – ask first.

## Non-negotiable rules

1. **ADR before code** for any architectural change (new component, trust boundary, data model, protocol).
   Next number = highest in `docs/adr/` + 1, skipping the never-used 007, 008 and 017; use `/new-adr <title>`.
2. **Never log or print secrets.** In C# wrap them in `SecretString` (`Praxova.Admin.Core/Security`); do not
   `ToString()`/interpolate raw secrets into logs, exceptions or API responses.
3. **New credentials go through the secrets service** (`CredentialService` / ADR-015 envelope encryption), never
   `appsettings*.json`, env defaults, or code. Tool-server AD credentials are fetched from the portal.
4. **Do not weaken mTLS, operation-token validation, or approval gates** (e.g. skipping cert validation,
   widening `CapabilityEndpointMap`, auto-approving, bypassing `AuditChainService`). Changes there need an ADR and review.
5. **No secrets in tracked files.** The gitleaks pre-commit hook must pass; never use `--no-verify`. Real values live in
   ignored files (`.env`, `terraform.tfvars`, `credentials.auto.pkrvars.hcl`) with `.example` twins.
6. **Update docs in the same change** when behavior, ports, env vars or commands change (`docs/ARCHITECTURE.md`, ADR status, `docs/README.md`).
7. Conventional commits (`feat:`, `fix:`, `refactor:`, `docs:`, `chore:`, `security:`). Do not push, force-push or
   rewrite history unless the user explicitly says so.

## Gotchas that have cost time

- **Audit the code before trusting a doc.** `ARCHITECTURE.md` once documented a `WorkflowExecution` entity and a
  `PendingApproval` entity that do not exist (approvals are `ApprovalRequest`; `WorkflowExecution` is planned in
  ADR-019). It also cited a never-written ADR-007. When a doc and the code disagree, the code wins; fix the doc.
- **LLM provider ids are a contract** (`contracts/llm-provider-ids.json`): portal and agent factory must match; a
  .NET test and a pytest enforce it. Change all three together. llama.cpp (`llm-llamacpp`, TLS at `https://llm:8443/v1`)
  is the default; `llm-ollama`/`llm-local`/`llm-bedrock` are gone. The agent runs through `agent/src/agent/runtime/`.
- **Ports:** portal 5000 (HTTP, bootstrap) and 5001 (HTTPS); LLM 8443; tool server 8443 (on the Windows host,
  `tool01.montanifarms.com`, configurable in the portal); cert tool server 8444. Not 443.
- **The portal starts sealed unless `PRAXOVA_UNSEAL_PASSPHRASE` is set; the variable is required** (`.env`, or
  `/etc/praxova/unseal.env` in production; `openssl rand -base64 32`). Manual fallback: POST `/api/v1/system/unseal`.
  While sealed, credential reads and JWT key access fail (health says `degraded`/`secretsStore: sealed`). Agent API key is `PRAXOVA_API_KEY` (`prx_...`).
- **TD-011:** portal "Trust This Certificate" for LDAPS does not take effect for the connection test (trust store /
  leaf-vs-CA issue). Tool-server LDAPS and AD login still work. See `docs/TECHNICAL_DEBT.md`.
- **AD password reset** uses `DirectoryEntry.Invoke("SetPassword")` with explicit credentials; `UserPrincipal.SetPassword()`
  fails through COM interop. Don't "simplify" it back.
- **`docker-compose.override.yml` is auto-loaded** (gitignored dev override: mounts `agent/src`, sets Development env).
  `.env` is required (`required: true`). The admin DB lives in volume `praxova-admin-data` as `praxova-admin.db`.
- **Tool-server capability routing is split across four places** (portal provider, tool-server endpoint + `CapabilityEndpointMap`,
  agent `execute.py` map, tests) and has drifted (e.g. `ad-account-unlock` is mapped in the tool server only). Use `/add-capability`.
- **Windows-only pieces** (WiX MSI, tool server runtime, `*.ps1`, `env-setup/`) cannot be built or run on this Linux
  workstation; say so instead of claiming they were tested. `SYSLIB0057` (X509Certificate2) warnings are known.
- **`tofu plan` shows pre-existing drift** (VM `on_boot`/`started`, tainted `docker_bootstrap`; docker01 `hostpci` was resolved 2026-12-11);
  see `docs/rebrand/REDEPLOY-AFTER-RENAME.md` §5. Never `tofu apply`/`packer build` from here.
- **Formatting is enforced:** `ruff format`/`ruff check` (root `ruff.toml`) for Python, `dotnet format whitespace` + `.editorconfig` for C#. Pre-commit and CI (`lint.yml`) check both; a hook formats edited `.py` files. Format baselines are listed in `.git-blame-ignore-revs`.

## Pointers (read on demand, do not paste)

- Architecture: `docs/ARCHITECTURE.md`; decisions: `docs/adr/`; index and statuses: `docs/README.md`
- Deploy/rename runbook and OpenTofu drift: `docs/rebrand/REDEPLOY-AFTER-RENAME.md`
- Debt list: `docs/TECHNICAL_DEBT.md`; user docs: `docs/user-guide/`
- `docs/prompts/` holds the self-contained prompts the maintainer writes in Claude Desktop and runs here. They are
  historical records: do not edit them (except to scrub a leaked secret). When asked to "execute" one, follow it exactly
  and report against its checklist.
- Path-scoped rules load automatically from `.claude/rules/`; `security.md` always applies.
