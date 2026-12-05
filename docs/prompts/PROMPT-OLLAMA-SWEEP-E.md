# PROMPT — Ollama Sweep E: remove Ollama from infra, code, tests and docs; retire the legacy pipeline

## Context

- Ollama was replaced by llama.cpp over TLS (no TLS on Ollama's API), and Prompt D removed `llm-ollama` from the portal and the agent. But about 50 tracked files still reference Ollama, and **some of them are live deploy paths**:
  - `infra/opentofu/docker-bootstrap/scripts/bootstrap.sh` step 2 runs `docker compose exec -T ollama ollama pull "${OLLAMA_MODEL}"`. There is no `ollama` compose service any more, and `null_resource.docker_bootstrap` is **tainted**, so the next apply re-runs this script and the **redeploy fails**. `bootstrap.tf`, `variables.tf` (`ollama_model`), `outputs.tf` and `terraform.tfvars.example` go with it.
  - `make pull-model LLM_MODEL_URL=…` already does the llama.cpp equivalent (GGUF download). Reuse its logic and destination; don't invent a second mechanism.
- Prompt D also found that the legacy `agent/src/agent/pipeline/` package is **broken dead code**: it references a classifier module removed in `862d41a`, and ruff ignores it. `agent/src/agent/main.py` and `agent/scripts/test_pipeline_integration.py` still import it. The deployed agent runs `agent.runtime.cli`.
- Use the repo's own tooling: follow CLAUDE.md and `.claude/rules/`, use the `doc-drift-auditor` subagent for doc checks, and run `/verify` at the end.

## Hard rules

- No push, no deploys, no `tofu apply`; `tofu plan` only. Never print secrets. Ask before reading Alton's real tfvars, as the permissions require.
- Commit in the chunks below.

## Step 0 — Classify every hit (no commit)

Run `git grep -in ollama -- . ':!docs/prompts' ':!docs/archive' ':!docs/rebrand'` and sort every file into one of these:
- **A. Live deploy/runtime path.** Must change.
- **B. Dead or legacy code, scripts or tests.** Delete, or rewrite only if still useful.
- **C. Current docs.** Rewrite to the llama.cpp reality.
- **D. Intentional or historical.** Leave as is: ADRs, `docs/security-phases/PHASE-4B-LLAMACPP-SERVER.md` (it documents the migration), the resolved TD-008 entry, the user-guide "why not Ollama" note, the ARCHITECTURE/CLAUDE.md removal notes, the rejection messages in `driver_factory.py` and the portal startup check in `Program.cs`, and the provider contract tests.

Print the classification table in the report.

## Step 1 — Infra (commit 1): category A

- **`docker-bootstrap/`:**
  - Replace the Ollama model pull with the llama.cpp model download, using the same logic and target path as `make pull-model`, driven by a new variable `llm_model_url` (no default, description says GGUF URL). If the model file already exists, skip it, which keeps the step idempotent.
  - Remove `ollama_model` everywhere: variables, `bootstrap.tf` env, outputs, examples, and the header comments.
  - `bash -n` the script (and `shellcheck` if installed).
  - Alton's real `docker-bootstrap/terraform.tfvars` may set `ollama_model`. **Ask before reading it.** If allowed, replace that line with `llm_model_url` and report the change without showing values.
- **`infra/opentofu` (root and `backup/`):** the `ollama_ip` variable. Remove it if nothing references it; otherwise rename it to the LLM host and update the references. Update the stale `main.tf` header comment.
- **Packer `ubuntu-docker-host`:** in `setup-docker.sh`, replace the `/opt/praxova/{ollama,…}` and `ollama-models` directories with whatever the current compose/llama.cpp layout actually uses (check `docker-compose.yml` volumes). Fix the RAM note in `BUILD-REFERENCE.md`.
- **Verify:** `tofu fmt -check`, `tofu validate` in all three dirs, and `tofu plan` (via `/tofu-plan-check` or by hand).
  - In `docker-bootstrap`, the only change should be the already-tainted `null_resource.docker_bootstrap` replacement, now with the new script.
  - In the root config, there should be **no new changes** beyond the known drift from runbook §5.
  - Report anything else and stop if VMs would be affected.

## Step 2 — Retire the legacy pipeline (commit 2): category B

1. **Prove it's unused first.** Check the Dockerfiles and entrypoints, `docker-compose.yml`, `agent/pyproject.toml` `[project.scripts]`, the Makefile, CI workflows, and any docs that tell people to run `agent.main`. If anything live depends on `agent/src/agent/pipeline/` or `agent/src/agent/main.py`, **stop and report** instead of deleting.
2. If it's unused, `git rm` the following:
   - `agent/src/agent/pipeline/` with its tests;
   - `agent/src/agent/main.py`;
   - the scripts that only exercise it, or only exercise Ollama: `agent/scripts/test_pipeline_integration.py` and `agent/scripts/test_ollama_integration.py`;
   - any others you find in this state. For `test_admin_integration.py` and `test_software_llm_classify.py`, decide each one: rewrite to llama.cpp if it still adds value, delete if not.
3. **`config/agent.yaml.example`:** if only the legacy path reads it, delete it. Otherwise rewrite it for llama.cpp.
4. Remove the now-obsolete per-file ignores for `agent/pipeline` and the old scripts from `ruff.toml`.
5. **Live integration tests** (`agent/tests/runtime/test_live_integration.py`, `test_integrations.py`, `TESTING.md`): point them at the llama.cpp server (OpenAI-compatible, TLS) using the same env-var/skip pattern they use today, so they stay skipped when no server is available. Don't increase the skip count without explaining it.

## Step 3 — Docs (commit 3): category C

- Rewrite the Ollama-era content to the current stack: llama.cpp over TLS as the default, `make pull-model LLM_MODEL_URL=…` for models, provider `llm-llamacpp`, cloud options OpenAI/Anthropic/Azure OpenAI, GPU guidance for GGUF models.
  - In particular: `docs/DEPLOYMENT.md` (prerequisites table, pre-flight checklist, §3.4 model pull; keep the TD-008 "resolved" note), and the README architecture diagram and prerequisites.
  - Also: `docs/PROXMOX-SETUP-RUNBOOK.md`, `docs/PROXMOX-LAB-LAYOUT.md`, `docs/infra/PRAXOVA-DEV-ENVIRONMENT-RUNBOOK.md`, `docs/infra/PRAXOVA-WINDOWS-INFRA-RUNBOOK.md`, `docs/TEST-DATA-STRATEGY.md`, `docs/testing/E2E-SECURITY-TEST-PLAN.md`, `docs/AGENT_CONFIG_INTEGRATION.md`, `docs/MCP-INFRASTRUCTURE-ANALYSIS.md`, `docs/demo/vmware-handbuild-runbook.md`, `ROADMAP.md`, `docs/TECHNICAL_DEBT.md` (only open, non-historical items), and anything else you classified as C.
- Remove `ollama-models/` from `.dockerignore` unless something still creates that directory.
- Then run the **`doc-drift-auditor` subagent** on `docs/DEPLOYMENT.md`, `README.md` and the three runbooks. It checks every concrete claim (services, ports, commands, paths, provider IDs) against the code, not just Ollama. Fix what it finds that is **wrong now**. List anything that is out of scope or needs Alton's decision instead of guessing.
- Update `docs/rebrand/REDEPLOY-AFTER-RENAME.md`: the bootstrap now downloads a GGUF model, `llm_model_url` must be set in `docker-bootstrap/terraform.tfvars`, and `ollama_model` is gone.

## Step 4 — Verify and report

- `git grep -in ollama -- . ':!docs/prompts' ':!docs/archive' ':!docs/rebrand'` returns only category D files. List each with a one-line justification.
- `/verify` passes, test counts match or beat the post-D numbers (agent 104 passed / 8 skipped unless explained), and ruff, pre-commit and gitleaks are clean.
- **Report:**
  - commits;
  - the classification table;
  - the infra plan results;
  - what was deleted and the proof it was unused;
  - doc-drift findings fixed vs deferred;
  - runbook changes;
  - anything for Alton (especially the tfvars change and the model URL he needs to choose).
- **Do not push.**
