# PROMPT — Rebrand B: Lucid → Praxova (everything), repo → Praxova/agent-framework

## Context

- The product has been renamed from **"Lucid IT Agent"** to **"Praxova Agent Framework"** (short form: "Praxova").
- The GitHub repo is being renamed from `Praxova/it-agent` to **`Praxova/agent-framework`**. Alton does the rename himself. GitHub redirects the old URL, but code and docs should use the new one.
- Prompt A (repo hygiene) is complete: `infra/`, `env-setup/` and `docs/` are tracked, and gitleaks runs as a pre-commit hook.
- **Decision: rename EVERYTHING, including runtime identifiers.** Breaking the running lab is accepted, and Alton will redeploy. Make a **clean break with no backward-compatibility shims or aliases**, but document every runtime-visible rename in the redeploy runbook (below).
- Scale as of 2026-12-01: about 1,874 case-insensitive "lucid" occurrences in 416 tracked files, and 10 .NET projects (`LucidAdmin.*`, `LucidToolServer*`).

## Naming map

Apply this consistently. If something doesn't fit, propose an alternative in the plan.

| Area | Old | New |
|---|---|---|
| Product name | Lucid IT Agent / Lucid | Praxova Agent Framework / Praxova |
| .NET admin | `LucidAdmin.{Core,Infrastructure,Web}` (+ `.Tests`), `LucidAdmin.sln` | `Praxova.Admin.{Core,Infrastructure,Web}` (+ `.Tests`), `Praxova.Admin.sln` |
| .NET tool server | `LucidToolServer` (+ `.Tests`), `LucidToolServer.sln` | `Praxova.ToolServer` (+ `.Tests`), `Praxova.ToolServer.sln` |
| Installer | `LucidToolServer.Installer`, `LucidToolServer.Installer.msi` | `Praxova.ToolServer.Installer`, output `PraxovaToolServer.msi` (already the name the OpenTofu variable expects) |
| Python dist | `lucid-it-agent` (`agent/pyproject.toml`) | `praxova-agent` |
| Env vars | `LUCID_*` | `PRAXOVA_*` |
| GitHub URLs | `github.com/Praxova/it-agent` | `github.com/Praxova/agent-framework` |

For .NET this covers namespaces, folder and file names, csproj names, `AssemblyName`/`RootNamespace`, `InternalsVisibleTo`, `using` statements, Razor `@namespace`/`@using`, `_Imports.razor`, and sln project paths.

Also rename every runtime identifier containing lucid:
- Docker image, compose project, service, container, volume and network names, and labels.
- appsettings section names and options classes.
- Auth/cookie scheme names and the ASP.NET Data Protection application name.
- SQLite/DB file names, and log file names (`lucid-admin-*.log` → `praxova-admin-*.log`).
- Metrics and OpenTelemetry service names.
- Windows service name and display name, Windows Event Log source, registry keys, install directories.
- Certificate subject/CN/SAN names.
- systemd units, cloud-init, and the Makefile banner and targets.

**WiX/MSI:** change the product name and manufacturer to Praxova. **Keep the existing UpgradeCode GUID unchanged**, and record that in the runbook.

**Do not change:**
- `docs/prompts/` and `docs/archive/`, which are historical records.
- Git history.
- Historical statements in ADRs. Update product names where an ADR describes the current system, but keep history accurate ("originally named Lucid IT Agent").

Add a one-line **"Formerly Lucid IT Agent"** note to the README so people searching the old name can find the project.

## Process

Before Phase 1, create a local lightweight tag `pre-rebrand` on the starting commit. Don't push it.

**Phase 0 — Inventory (no commits yet).**
- Run `git grep -in lucid` and group the hits by the categories above, plus file and directory names (`git ls-files | grep -i lucid`).
- Also check: `.sln` project paths, `launchSettings.json`, Dockerfiles, `.wxs`, PowerShell, workflows, infra templates/cloud-init, `.env.example`, `.gitleaks.toml`.
- Write `docs/rebrand/RENAME-PLAN.md` as a table with columns: category, old, new, file count, runtime impact (Y/N), notes.
- Then continue. **Only stop** if something is truly ambiguous, for example a persisted value whose rename would destroy data with no clear migration path.

**Phase 1 — .NET admin portal.** Use `git mv` for folders and files first, then edit contents. `dotnet build` and `dotnet test` must pass. Commit.

**Phase 2 — .NET tool server + installer.** Build and test. If the WiX installer can't build on Linux, validate the `.wxs` XML and list the installer build for Alton to verify on Windows. Commit.

**Phase 3 — Python agent and Python tool server code.**
- No `.venv` exists since the workstation rebuild. Create `.venv` at the repo root, install the packages in editable mode, and run pytest.
- Rename any `lucid*` import packages or modules you find.
- Commit.

**Phase 4 — Runtime and deployment surface.** Covers Docker/compose, env vars, `.env.example`, the Makefile, `scripts/`, `packaging/`, infra templates and scripts, and the GitHub workflows.
- `docker compose config` must validate.
- **Don't build images or deploy.**
- Commit.

**Phase 5 — Docs, README, CLAUDE.md.** Product names and URLs only. Content corrections are out of scope; the Claude config overhaul is Prompt C. Commit.

**Phase 6 — Verify.**
- `git grep -in lucid` should only return `docs/prompts/`, `docs/archive/`, the README "formerly" note, `docs/rebrand/`, and deliberately kept items. List each remaining hit with a justification.
- Run the full build and tests again.
- `gitleaks detect --no-git` must be clean.

## Redeploy runbook

Write `docs/rebrand/REDEPLOY-AFTER-RENAME.md`. It must include:

- **Every runtime-visible change** as old → new: env vars, image names, compose volumes, DB and log files, service names, install paths, registry and event-log names.
- **Data survival, stated explicitly.** Will existing encrypted secrets (envelope encryption, ADR-015), Data Protection keys/cookies, the SQLite DB and issued mTLS certificates still be usable after the rename? Say what carries over, how to carry it over (for example, rename the volume or DB file), and what must be re-entered or re-bootstrapped.
- **Ordered redeploy steps** for:
  - the Docker host: admin portal, agent, LLM;
  - TOOL01: does the MSI upgrade remove the old `LucidToolServer` service? If not, give the uninstall steps. Then install the new MSI and redo the cert/mTLS bootstrap if needed.
- **Rollback:** the `pre-rebrand` tag and the previous image tars in `build/artifacts/`.

## Rules

- No push, no force push, no history rewrite.
- Don't touch the running lab: no ssh, no deploys, no `tofu apply`.
- Never print secrets.
- Commit once per phase. If a phase fails and can't be fixed quickly, stop and report instead of carrying on.

## Final report

Include:
- commits made;
- lucid occurrence counts before and after;
- remaining hits with justifications;
- anything Alton must verify by hand (the Windows installer build, etc.);
- the paths to `RENAME-PLAN.md` and `REDEPLOY-AFTER-RENAME.md`.
