# PROMPT — Claude Config C: rewrite CLAUDE.md and update the Claude Code setup

## Context

- Repo: `/home/alton/projects/praxova-agent-framework` (GitHub `Praxova/agent-framework`, PUBLIC). Claude Code is v2.1.314.
- Done already: Prompt A (secret scanning, `.gitignore` rewrite, infra/docs tracked), Prompt B (Lucid → Praxova rebrand), history scrub, .NET 10 retarget.
- The Claude Code setup is out of date and was never designed:
  - `CLAUDE.md` (298 lines) is **gitignored** and stale. It describes Ollama (now llama.cpp over TLS), port 443 (compose publishes 5000/5001), the old "Praxova IT Agent"/Lucid names, `WorkflowExecution`/`PendingApproval` as if they exist, and an incomplete ADR list.
  - `.claude/` contains only `settings.local.json`: 80 accumulated one-off allow rules, stale absolute paths (`LucidAdmin.*`, old repo path), a junk entry made of commit-message text, and `export SERVICENOW_PASSWORD=...` rules.
  - There is no shared `.claude/settings.json`, and no rules, skills, subagents, hooks or `.mcp.json`.
- Alton's workflow: Claude Desktop is used for planning and architecture. It writes self-contained prompts to `docs/prompts/`, and Claude Code runs them. ADRs are written before code (next number: **ADR-020**). The agent is the **least-trusted component** in the system.
- Reference docs, if you need to check a feature: https://code.claude.com/docs/en/claude-directory.md, https://code.claude.com/docs/en/memory.md, https://code.claude.com/docs/en/hooks.md, https://code.claude.com/docs/en/skills.md, https://code.claude.com/docs/en/sub-agents.md, https://code.claude.com/docs/en/permissions.md. **Use only features these docs describe.** Don't invent frontmatter fields or settings keys.

## Hard rules

- Never print secret values. Don't `cat`/`grep` `.env`, `*.tfvars` (non-example), `credentials.auto.pkrvars.hcl` or `*.tfstate*` contents.
- No push, no history rewrite, no deploys, no `tofu apply`, no `packer build`.
- **Derive every fact from the code, not from the old CLAUDE.md.** The old file is a list of claims to verify. Spec-vs-code drift has burned this project before.
- Commit in the chunks listed below.

## Step 1 — Truth pass on the facts CLAUDE.md will rely on (commit 1)

Before writing any instructions, verify against the code and fix the docs that are wrong:
- `docs/ARCHITECTURE.md`:
  - Ollama references (around lines 316 and 545) → llama.cpp with TLS, matching `docker-compose.yml` and the agent's actual prompt-driver import.
  - `WorkflowExecution` (around lines 394, 406, 621) is **planned, not missing by mistake**: it is ADR-019 Phase 1A. Mark it clearly as planned (ADR-019 1A), and state what exists today: `ApprovalRequest` and `AuditEvent`. Do the same for `PendingApproval`, which is actually `ApprovalRequest`.
  - The citation of a nonexistent ADR-007 (around line 324): fix the reference, or mark it as an ADR that was never written.
- Build a verified fact sheet for yourself, not a committed file:
  - real ports;
  - the compose services and profiles;
  - the target framework (.NET 10);
  - Python versions;
  - exact build and test commands that work today (both .NET solutions, the agent and tool-server pytest using the root `.venv`, `docker compose config`, `gitleaks`);
  - the ADR list with statuses (`docs/adr/`; note that 007, 008 and 017 don't exist and ADR-018's filename is lowercase);
  - where the security-critical code lives (secrets/envelope encryption, mTLS/cert issuance, approval gates, audit).

## Step 2 — New tracked CLAUDE.md + CLAUDE.local.md (commit 2)

- Stop ignoring `CLAUDE.md` in `.gitignore`. Keep `CLAUDE.local.md` and `.claude/settings.local.json` ignored.
- Write a new **`CLAUDE.md` under 200 lines** (the official guidance; longer files reduce adherence). It is for any contributor, not just Alton. Contents:
  1. What the system is (3–5 lines) and the security stance: the agent is least-trusted, it holds no production credentials, mTLS identity, short-lived scoped JWTs, human approval gates for destructive actions, and everything is audited.
  2. Repo map: one line per top-level directory.
  3. Commands that work today: build, test, lint/scan, local compose. Copy-paste exact.
  4. Non-negotiable rules, stated concretely enough to check:
     - ADR before code for architectural changes; next is ADR-020.
     - Never log secrets (use the `SecretString` pattern).
     - New credentials go through the secrets service, never config files.
     - Don't weaken mTLS or approval gates.
     - Secrets never go in tracked files; gitleaks pre-commit must pass and must not be bypassed with `--no-verify`.
     - Update docs when behavior changes.
  5. Gotchas that cost time before. Take these from the code, docs, TECHNICAL_DEBT and the commit history, for example TD-011 LDAPS trust, and the WorkflowExecution spec-vs-code lesson ("audit the code before trusting a doc").
  6. Pointers instead of copied content: `docs/ARCHITECTURE.md`, `docs/adr/`, `docs/README.md`, `docs/rebrand/REDEPLOY-AFTER-RENAME.md`, and `docs/prompts/` (the prompt-driven workflow).
- Don't paste architecture diagrams or long ADR summaries into CLAUDE.md. Link to them. Don't use `@` imports for large docs; imports load in full every session.
- Use `<!-- -->` comments for maintainer notes. They are stripped before reaching the model.
- Create an ignored `CLAUDE.local.md` for Alton-only context:
  - the workflow (Claude Desktop writes prompts to `docs/prompts/`, Claude Code executes them and reports, Alton pushes);
  - sibling repos on this machine (`~/projects/praxova-cert-toolserver`, `~/projects/praxova-horizon-toolserver`, `~/projects/praxova-research`);
  - the lab being managed from this workstation's local OpenTofu state, which must never be applied without Alton;
  - build01 being the Windows box for MSI builds.

## Step 3 — Path-scoped rules in `.claude/rules/` (commit 3)

Move domain detail out of CLAUDE.md into rules with `paths:` frontmatter, so it loads only when relevant. Each file should be short, concrete, and derived from the actual code conventions. Suggested set (adjust to what the code shows):
- `dotnet.md` (`admin/dotnet/**`, `tool-server/dotnet/**`): project layout, EF Core migration workflow and naming, MudBlazor/Blazor Server patterns in use, `SecretString`, nullable/analyzer settings, xUnit conventions, the `SYSLIB0057` X509 warnings (known, behavior unchanged).
- `python.md` (`agent/**`, `tool-server/python/**`, `connectors/**`): root `.venv` and how to run each test suite, Griptape usage patterns, typing/format conventions the code actually follows.
- `infra.md` (`infra/**`): never `tofu apply`/`packer build`; `tofu plan` only; secrets live in ignored tfvars/`credentials.auto.pkrvars.hcl` with `.example` twins; `sensitive = true`, no defaults for secrets; known drift (pointer to the runbook section). Windows answer files are rendered by `build-answer-iso.sh`, not `cd_content`.
- `powershell.md` (`env-setup/**`, `**/*.ps1`): mandatory `SecureString` parameters for passwords, no hardcoded domains.
- `adr.md` (`docs/adr/**`): ADR format taken from the existing ADRs, numbering, status values.
- `security.md`, **no `paths`** (always loaded, keep it under about 40 lines): the security invariants that apply everywhere.

## Step 4 — Shared `.claude/settings.json` + hooks (commit 4)

Create a committed `.claude/settings.json` with `"$schema": "https://json.schemastore.org/claude-code-settings.json"`. Don't depend on Alton's global settings.

- **`permissions.allow`:** the safe, repeatable project commands from your fact sheet: the build and test commands, `docker compose config`, `docker compose ps`/`logs`, `gitleaks`, `tofu fmt`/`validate`/`plan`, `packer fmt`/`validate`, read-only git (`status`, `diff`, `log`, `show`). Use the current rule syntax, e.g. `Bash(dotnet test *)`.
- **`permissions.ask`:**
  - `git push *`;
  - `make deploy*`, `make ship`, `make full`, `make clean-remote`;
  - `docker compose up*`/`down*`;
  - `Read`/`Edit` of secret-bearing files: `**/.env`, `**/*.tfvars` (not `.example`), `**/credentials.auto.pkrvars.hcl`, `**/credentials.pkrvars.hcl`, `**/*.tfstate*`, `**/*.pem`, `**/*.key`.
  - Use `ask` rather than `deny` for these files, so Alton can still approve legitimate edits case by case.
- **`permissions.deny`:** `Bash(tofu apply *)`, `Bash(tofu destroy *)`, `Bash(terraform apply *)`, `Bash(terraform destroy *)`, `Bash(packer build *)`, `Bash(git push --force *)`, `Bash(git push -f *)`, `Bash(git filter-repo *)`, `Bash(* --no-verify *)`.
- **Hooks.** Write the scripts in `.claude/hooks/`, make them executable, use `${CLAUDE_PROJECT_DIR}` paths and `jq`, quote all variables, and **fail open with a clear message if a tool such as gitleaks or jq is missing**:
  1. `PreToolUse` on `Bash` → `guard-bash.sh`. Deny (exit 2, with the reason on stderr) commands that would print secret files to the terminal: `cat`/`head`/`tail`/`less`/`grep`/`sed`/`awk` against `.env`, non-example `*.tfvars`, `credentials*.pkrvars.hcl`, or `*.tfstate*`. It must allow `tofu plan`, which reads tfvars without printing them. This exists because Prompts A and B each leaked a value to the terminal by inspecting files. Also deny the destructive infra and history commands above, as defense in depth alongside `permissions.deny`.
  2. `PostToolUse` on `Edit|Write` → `scan-written-file.sh`. Run gitleaks against just the edited file (`gitleaks dir <file>` or the equivalent for the installed 8.30.1), using the repo `.gitleaks.toml`. On a finding, exit 2 with a redacted message so Claude sees it and removes the secret.
  3. Only if the repo already uses a formatter (check pyproject for ruff/black, and the .NET projects for `dotnet format` conventions): a `PostToolUse` formatter hook scoped to those file types. If no formatter is configured, skip this hook and say so in the report. Don't introduce a formatter in this prompt.
- **Test each hook** by piping sample JSON into the script for a blocked case and an allowed case. Include the results in the report.

## Step 5 — Skills in `.claude/skills/` (commit 5)

Every skill folder has a `SKILL.md` with `name` and a front-loaded `description`; keep it under 500 lines. Create:
- `verify`: runs the full verification suite (both `dotnet test`, both pytest suites, `docker compose config`, `gitleaks detect --no-git`, `tofu validate` in both dirs) and summarizes pass/fail against `docs/rebrand/BASELINE-TESTS.md`. Model-invocable, so Claude can use it at the end of any prompt.
- `new-adr`: creates the next-numbered ADR from the format the existing ADRs use (`$ARGUMENTS` = title) and adds it to `docs/README.md`. Set `disable-model-invocation: true`.
- `tofu-plan-check`: runs `tofu plan` read-only in `infra/opentofu` and `infra/opentofu/docker-bootstrap`, then summarizes changes. Known drift (runbook section 5) is reported separately from new changes. Set `disable-model-invocation: true`.
- `add-capability`: **only if** the code shows a clear repeatable pattern for adding a tool-server capability end to end (tool server endpoint, portal capability registration, agent tool, tests, docs). Base the skill on how an existing capability such as `ad-password-reset` is actually wired. If the pattern isn't consistent enough to encode, skip it and explain why.

## Step 6 — Subagents in `.claude/agents/` (commit 6)

Use only documented frontmatter fields (`name`, `description`, `tools`, `model`, `memory`, …).
- `security-reviewer`: read-only tools. It reviews a diff or set of files against `.claude/rules/security.md` and the ADR-014/015/016 designs, and reports findings by severity with file:line. Set `memory: project` so it builds knowledge of this codebase over time.
- `doc-drift-auditor`: read-only. Given a doc, or the whole of `docs/`, it checks each concrete claim (entities, endpoints, ports, commands, file paths) against the code and lists the drift. This turns the WorkflowExecution lesson into a tool.

## Step 7 — Project MCP and worktrees (commit 7)

- `.mcp.json`: add the Microsoft Learn MCP server (`https://learn.microsoft.com/api/mcp`, HTTP, no auth) for .NET 10, EF Core and Windows docs. Check that it connects. Add no servers that need personal tokens; those belong in Alton's `~/.claude.json`.
- `.worktreeinclude`: `.env` only, so worktree-isolated subagents can run the stack. Don't include tfvars or credentials files.

## Step 8 — Personal files (not committed)

- Rewrite `.claude/settings.local.json` to contain only what's genuinely personal and still valid. Remove the stale `LucidAdmin`/old-path entries, the junk commit-message entry, both `export SERVICENOW_PASSWORD` rules, and anything now covered by the shared settings. Keep `additionalDirectories` only for sibling repos that are actually used, such as `~/projects/praxova-cert-toolserver`. Show the before/after rule counts in the report.
- Review the auto memory at `~/.claude/projects/-home-alton-projects-praxova-agent-framework/memory/`. `project_cert_discovery.md` says S5 is pending, but the dashboard UI shipped in `f123c63`. Update or prune stale entries so that `MEMORY.md` reflects reality.

## Step 9 — Verify and report

- Run `claude --debug` or `/context all` equivalents as far as possible non-interactively. At minimum, confirm the JSON settings parse (`jq . .claude/settings.json`), the rule frontmatter parses, the hooks pass their tests, and `/verify`'s commands all pass.
- `wc -l CLAUDE.md` is under 200, and `wc -m` on each path-scoped rule is well under 40,000 characters.
- gitleaks is clean, and `git status` shows only the intended changes.
- **Report:**
  - commits;
  - the CLAUDE.md line count and section list;
  - each rule and the paths it covers;
  - the permission rules by bucket;
  - hook test results;
  - skills and subagents created or skipped, with reasons;
  - the settings.local.json before/after;
  - memory changes;
  - anything for Alton to do by hand. Include this: run `/doctor prompt-audit` in a fresh session, and check `/context all` shows CLAUDE.md, CLAUDE.local.md and `security.md` under Memory files.
- **Do not push.**
