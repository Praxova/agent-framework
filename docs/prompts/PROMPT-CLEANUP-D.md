# PROMPT — Cleanup D: audit fixes, LLM provider-ID mismatch, X509 warnings, formatting baseline

## Context

- Repo: `/home/alton/projects/praxova-agent-framework` (GitHub `Praxova/agent-framework`, PUBLIC). Prompts A–C, the history scrub and the .NET 10 retarget are done. CLAUDE.md, rules, hooks, skills and subagents now exist; follow them.
- This prompt clears the known issues **before the lab redeploy**, then sets a formatting baseline while no feature branches are in flight.
- Order matters: functional fixes first, formatting last, so the formatting commits are pure formatting and can be ignored by `git blame`.

## Hard rules

- No push, no history rewrite, no deploys, no `tofu apply`. Never print secrets.
- Every commit must pass `/verify`. Match `docs/rebrand/BASELINE-TESTS.md`: no new failures, and new tests are fine.
- Formatting commits contain **only** tool-generated formatting. No hand edits mixed in.

## Step 0 — Preflight

The working tree is clean, and `main` is in sync with `github/main`. If not, stop and report. Alton is pushing Prompt C first.

## Step 1 — Prompt-audit fixes (commit 1)

From `/doctor prompt-audit`:
- `.claude/rules/python.md`: the driver factory path is `agent/src/agent/drivers/factory.py`, not `agent/drivers/factory.py`.
- Remove the hard-coded "next ADR is 020" everywhere: `CLAUDE.md` rule 1, `CLAUDE.local.md`, `.claude/rules/adr.md`, `.claude/rules/security.md`, `.claude/skills/add-capability/SKILL.md` and `.claude/skills/new-adr/SKILL.md`. Replace it with the rule itself: next number = highest in `docs/adr/` + 1, skipping the never-used 007/008/017, and use `/new-adr`. `CLAUDE.local.md` is ignored, so edit it but it won't be in the commit.

## Step 2 — LLM provider-ID mismatch (commit 2, plus a test commit if separate)

Prompt C found that the portal registers `llm-llamacpp` and `llm-ollama`, but the agent's `DriverFactory` (`agent/src/agent/drivers/factory.py`) accepts only `llm-local`, `llm-openai` and `llm-anthropic`. A lab configured for llama.cpp may fail to build its LLM driver after redeploy.

1. **Investigate first, and write down what you find in the commit message.**
   - Read ADR-006 (pluggable LLM providers) for the intended IDs.
   - Trace the full path: portal provider registration → agent config export API → agent `DriverFactory`.
   - Check what IDs the seed data/migrations create, and what the compose/default config selects.
   - Determine whether `llm-local` is an old name for llama.cpp/OpenAI-compatible local serving.
2. **Fix it so that the portal can only emit IDs the agent accepts, and the agent accepts every ID the portal can emit.** Use the portal's names as canonical unless ADR-006 says otherwise.
3. **Ollama:** it was dropped because it has no TLS. If `llm-ollama` is still registered, remove it from the portal (or make it unselectable) **unless** ADR-006 or the code deliberately keeps it. Either way, explain in the report. If you remove an ID, handle existing DB rows that use it: a migration, or a clear startup error naming the record. Never silently fall back.
4. **Add a contract test so this can't drift again.** Use a single checked-in list of provider IDs (for example `contracts/llm-provider-ids.json`), asserted by both a .NET test (the portal registry matches the list) and a pytest (the factory accepts exactly the list).
5. Add the ID mapping and any data step to `docs/rebrand/REDEPLOY-AFTER-RENAME.md`.
6. Separately, add a `docs/TECHNICAL_DEBT.md` entry, **without fixing it**: `ad-account-unlock` exists only in the tool server and is not wired to the portal or the agent (found by the add-capability skill).

## Step 3 — SYSLIB0057 X509 warnings (commit 3)

The .NET 10 retarget added 6 `SYSLIB0057` warnings: the `X509Certificate2` constructors are obsolete in .NET 9+.
- **Use the `microsoft-learn` MCP server** to confirm the replacement APIs (`X509CertificateLoader` and its PKCS#12 options) and their behavior differences. In the report, say whether the MCP actually helped; this is a trial of whether to keep it.
- Replace each obsolete call, keeping behavior identical: key storage flags, exportability, password handling, and PEM vs PFX vs DER inputs. This is security-critical code (cert issuance and mTLS), so be conservative, and add or extend unit tests that load each format if coverage is missing.
- The build warning count should drop by 6 (112 → 106). Report the before and after.

## Step 4 — Python: ruff only (commit 4 = config, commit 5 = formatting)

- **Config (commit 4):**
  - In `agent/pyproject.toml`, remove `black` from the dev dependencies and delete `[tool.black]`.
  - Configure ruff for both formatting and linting. Carry black's `line-length` and target version into `[tool.ruff]` so the reformat churns as little as possible. Remove the `ignore = ["E501"]  # Line length handled by black` comment rationale and decide E501 explicitly.
  - Lint rules: start conservative (`E`, `F`, `I`, `UP`, `B`), and only keep rules that can reach zero violations in this prompt.
  - `tool-server/python/pyproject.toml` has no formatter config. Give it the same ruff config (or a shared root `ruff.toml` that both use, which is preferred if it works cleanly).
  - Install ruff into the root `.venv`.
- **Formatting (commit 5):** run `ruff format` across all tracked Python (`agent/`, `tool-server/python/`, `connectors/`, `test_data_generator/`, `scripts/`, and anything else tracked). Tests must pass. Nothing else goes in this commit.
- **Lint fixes (commit 6, only if needed):** run `ruff check --fix` using **safe fixes only**, then run the tests. Fix any remaining violations by hand if few. If many remain in one rule, drop that rule from the config instead and say so. The goal is `ruff check` exiting 0.

## Step 5 — .NET: .editorconfig + whitespace baseline (commit 7 = config, commit 8 = formatting)

- **Config (commit 7):** there is no `.editorconfig`. Add one at the repo root that **matches the dominant existing style** (indentation, braces, `var` usage, file-scoped namespaces if they dominate). Survey the code; don't impose a new style. Add sections for `*.py`, `*.ps1`, `*.json`, `*.yml`, `*.md` and `*.tf` indentation too.
- **Formatting (commit 8):** run `dotnet format whitespace` on both solutions. Run `dotnet format style` only for rules your `.editorconfig` sets explicitly, and don't run analyzers. Then build and test.

## Step 6 — Blame-ignore and enforcement (commit 9)

- Add `.git-blame-ignore-revs` listing the formatting commit SHAs (commits 5 and 8), each with a comment. GitHub honors it automatically. In the report, tell Alton to run `git config blame.ignoreRevsFile .git-blame-ignore-revs` locally.
- **pre-commit:** add `ruff-pre-commit` (`ruff-check --fix` and `ruff-format`), pinned. For .NET, add a local hook that runs `dotnet format whitespace --verify-no-changes --include` on staged `.cs` files only. If that is too slow to be pleasant (more than about 15 s), leave it to CI and say so.
- **CI:** add `.github/workflows/lint.yml` with `ruff check`, `ruff format --check`, and `dotnet format whitespace --verify-no-changes` for both solutions, using .NET 10.
- **Claude Code:** add a `PostToolUse` hook on `Edit|Write` that runs `ruff format` on edited `*.py` files (fast). Skip `.cs` in the hook, since `dotnet format` loads the whole project; pre-commit and CI cover it. Fail open if ruff is missing, and test the hook with sample JSON like the existing ones. Update the formatting notes in `.claude/rules/python.md` and `.claude/rules/dotnet.md`.

## Step 7 — Verify and report

- `/verify` passes; `ruff check` and `ruff format --check` exit 0; `dotnet format whitespace --verify-no-changes` exits 0; `pre-commit run --all-files` passes; gitleaks is clean.
- **Report:**
  - commits;
  - the provider-ID findings and fix (what each ID means now, what happened to Ollama, and any data/redeploy step);
  - X509 before/after warnings, and whether the MS Learn MCP helped;
  - the ruff config chosen, plus files reformatted and lint fixes applied;
  - the `.editorconfig` choices;
  - hook test results;
  - anything for Alton.
- **Do not push.**
