# Rebrand plan: Lucid IT Agent → Praxova Agent Framework

Inventory taken on `pre-rebrand` (2026-12-03). Counts exclude `docs/prompts/` and `docs/archive/` (historical, untouched).
Total before: **2,420** case-insensitive `lucid` hits in 472 tracked files (including those two folders), 405 tracked paths with `lucid` in the name, plus the intermediate brand (`IT Agent`, `it-agent`, `your-org`).

Rules are applied in this order (first match wins for overlapping patterns). Runtime impact: **Y** = changes something visible to a running deployment.

| # | Category | Old | New | Files | Runtime | Notes |
|---|---|---|---|---|---|---|
| 1 | Local clone path in docs/scripts | `~/Documents/lucid-it-agent` | `~/projects/praxova-agent-framework` | ~8 | N | examples only |
| 2 | Installer output | `LucidToolServer.Installer.msi` | `PraxovaToolServer.msi` | few | Y | name the OpenTofu variable already expects |
| 3 | Python dist | `lucid-it-agent` (pyproject) | `praxova-agent` | 9 | N | re-run `pip install -e` |
| 4 | Python tool-server dist | `lucid-tool-server` | `praxova-tool-server` | 2 | N | |
| 5 | .NET admin namespaces, projects, folders, sln | `LucidAdmin.{Core,Infrastructure,Web}[.Tests]`, `LucidAdmin.sln` | `Praxova.Admin.*`, `Praxova.Admin.sln` | 331 | Y | assembly names, `Praxova.Admin.Web.dll`, embedded resource names, Auth cookie `LucidAdmin.Auth` → `Praxova.Admin.Auth` |
| 6 | Standalone `LucidAdmin` | JWT issuer/audience, appsettings values, AD role groups `LucidAdmin-{Admins,Operators,Viewers}` | `PraxovaAdmin`, `PraxovaAdmin-{Admins,Operators,Viewers}` | 9 | **Y** | existing JWTs/cookies invalid; AD groups must be renamed or recreated |
| 7 | EF context | `LucidDbContext`, `LucidDbContextModelSnapshot` | `PraxovaDbContext`, `PraxovaDbContextModelSnapshot` | 59 | N | table names and migration IDs unchanged, so existing DBs keep working |
| 8 | .NET tool server | `LucidToolServer[.Tests|.Installer|.Bundle]`, `LucidToolServer.sln` | `Praxova.ToolServer.*`, `Praxova.ToolServer.sln` | 58 | Y | `Praxova.ToolServer.exe` |
| 9 | Tool server standalone | service name/paths/event log/registry `LucidToolServer` | `PraxovaToolServer` | 10 | **Y** | new service; old one must be removed (see runbook). WiX UpgradeCode GUID unchanged |
| 10 | Env vars | `LUCID_*` (e.g. `LUCID_API_KEY`, `LUCID_AGENT_NAME`, `LUCID_ADMIN_URL`) | `PRAXOVA_*` | 28 | **Y** | `.env` on the docker host must be updated |
| 11 | Hyphenated runtime ids | `lucid-net`, `lucid-agent[-01]`, `lucid-tools`, `lucid-admin.db`, `lucid-admin-dev.db`, `lucid-agent` CLI, log paths `/var/log/lucid-agent` | `praxova-*` | 28 | **Y** | DB file name, network name, default agent name |
| 12 | Product name | `Lucid IT Agent`, `Lucid Admin Portal`, `Lucid` | `Praxova Agent Framework`, `Praxova Admin Portal`, `Praxova` | ~50 | N | UI strings, docs |
| 13 | AD test objects | `LucidTest`, `LucidTestShare`, `svc-lucid-*`, `Lucid-IT-Test` | `PraxovaTest`, `PraxovaTestShare`, `svc-praxova-*`, `Praxova-IT-Test` | ~8 | Y (lab AD) | test objects must be recreated |
| 14 | Intermediate brand | `Praxova IT Agent`, `Praxova IT Agent Tool Server` | `Praxova Agent Framework`, `Praxova Tool Server` | 58 | N | proposed shortening for the tool server |
| 15 | Intermediate repo name | `it-agent`, `praxova-it-agent`, `Praxova/it-agent`, `your-org/praxova-it-agent` | `agent-framework`, `praxova-agent-framework`, `Praxova/agent-framework` | ~25 | N | |
| 16 | Brand assets | `it-agent-icon*.png`, `it-agent-favicon.ico` | `agent-framework-icon*`, `agent-framework-favicon.ico` | 1 tracked | N | `git mv` + references |
| 17 | Other files | `test_data_generator/lucid_test_data_generator.html` | `praxova_test_data_generator.html` | 1 | N | |

Phases / commits: 1 admin portal · 2 tool server + installer · 3 Python · 4 runtime and deployment surface (compose, Makefile, scripts, packaging, infra, env-setup, config, workflows) · 5 docs, README, ROADMAP (not `CLAUDE.md`, not `docs/prompts`, not `docs/archive`) · 6 verification.

## Kept deliberately
- `docs/prompts/`, `docs/archive/`, `docs/rebrand/`: historical or this rebrand's own records.
- README "Formerly Lucid IT Agent" note.
- ADR text that describes history gets a note "originally named Lucid IT Agent"; current-system names are updated.
- WiX `UpgradeCode` GUID, Visual Studio project GUIDs, EF migration IDs and table names.
- `CLAUDE.md` (gitignored; rewritten by Prompt C).

## Open ambiguity decisions
- Persisted data: no value is migrated in place. The SQLite DB is carried over by renaming the file/volume path in the connection string; envelope-encrypted secrets are keyed by the unseal passphrase (`PRAXOVA_UNSEAL_PASSPHRASE`) and not by product name, so they survive. See `REDEPLOY-AFTER-RENAME.md`.
