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

- **`docker-bootstrap/`: model provisioning with a URL *or* a local file.** The lab is rebuilt often, and many users already have GGUF models downloaded, so downloading on every bootstrap is not acceptable as the only option.
  - **Find out first where the llama.cpp compose service expects the model:** host directory/volume, filename, and any env var such as the model filename in `.env`. Both sources must land in exactly that place, so compose works the same either way.
  - **Variables:**
    - `llm_model_url` (string, default `null`): a GGUF URL that docker01 downloads.
    - `llm_model_local_path` (string, default `null`): a GGUF file on the machine running `tofu`. Wrap it in `pathexpand()` in the `.tf`, so `"~/models/x.gguf"` works in tfvars.
    - `llm_model_sha256` (optional, default `null`): if set, verify the file on docker01 after transfer or download, and fail on a mismatch.
    - **Exactly one** of the URL and the local path must be set. Enforce it with a `lifecycle { precondition { … } }` on the bootstrap resource, or with cross-variable `validation` if the installed OpenTofu supports it. The error message should name both variables.
  - **URL path:** reuse the download logic and target from `make pull-model`.
  - **Local path:** copy the file to docker01's model directory.
    - Prefer `rsync --partial` over SSH (resumable, and it skips an identical file already on the host) if the bootstrap's SSH connection uses key auth and rsync exists on both ends. Add `rsync` to the Packer `ubuntu-docker-host` package list if it's missing.
    - If the connection is password-only, use the `file` provisioner instead and note in the report that key auth would make rebuilds faster.
    - Fail early with a clear message if the local file doesn't exist (`fileexists()` in the precondition).
  - **Idempotent:** in both modes, skip the transfer or download when the target file already exists with the expected size, or the expected sha256 when one is given.
  - **Don't hash the model in `tofu plan`.** No `filemd5`/`filesha256` on a multi-GB file in triggers or locals, because it would make every plan slow. Base triggers on the source string (URL or expanded path) plus `llm_model_sha256`.
  - **Make parity:** extend `make pull-model` to accept either `LLM_MODEL_URL=…` or `LLM_MODEL_PATH=…`, a local file copied to the host the same way, so the manual and OpenTofu paths behave identically. Update `make help`.
  - Remove `ollama_model` everywhere: variables, `bootstrap.tf` env, outputs, examples, and the header comments. Document both options in `terraform.tfvars.example`, as two commented alternatives with a note that exactly one is required.
  - `bash -n` the script (and `shellcheck` if installed).
  - Alton's real `docker-bootstrap/terraform.tfvars` may set `ollama_model`. **Ask before reading it.** If allowed, remove that line and add `llm_model_local_path = "~/projects/kerux/models/Qwen3.5-4B-Q8_0.gguf"`. That file is on his workstation; check that it exists without reading it. Report the change.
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

- Rewrite the Ollama-era content to the current stack: llama.cpp over TLS as the default, `make pull-model LLM_MODEL_PATH=…` or `LLM_MODEL_URL=…` for models, provider `llm-llamacpp`, cloud options OpenAI/Anthropic/Azure OpenAI, GPU guidance for GGUF models.
  - In particular: `docs/DEPLOYMENT.md` (prerequisites table, pre-flight checklist, §3.4 model pull; keep the TD-008 "resolved" note), and the README architecture diagram and prerequisites.
  - Also: `docs/PROXMOX-SETUP-RUNBOOK.md`, `docs/PROXMOX-LAB-LAYOUT.md`, `docs/infra/PRAXOVA-DEV-ENVIRONMENT-RUNBOOK.md`, `docs/infra/PRAXOVA-WINDOWS-INFRA-RUNBOOK.md`, `docs/TEST-DATA-STRATEGY.md`, `docs/testing/E2E-SECURITY-TEST-PLAN.md`, `docs/AGENT_CONFIG_INTEGRATION.md`, `docs/MCP-INFRASTRUCTURE-ANALYSIS.md`, `docs/demo/vmware-handbuild-runbook.md`, `ROADMAP.md`, `docs/TECHNICAL_DEBT.md` (only open, non-historical items), and anything else you classified as C.
- Remove `ollama-models/` from `.dockerignore` unless something still creates that directory.
- Then run the **`doc-drift-auditor` subagent** on `docs/DEPLOYMENT.md`, `README.md` and the three runbooks. It checks every concrete claim (services, ports, commands, paths, provider IDs) against the code, not just Ollama. Fix what it finds that is **wrong now**. List anything that is out of scope or needs Alton's decision instead of guessing.
- Update `docs/rebrand/REDEPLOY-AFTER-RENAME.md`, `docs/DEPLOYMENT.md` and the user guide's docker-host page:
  - the bootstrap provisions the GGUF model from either `llm_model_local_path` (copied from the operator's machine; recommended when you already have the model or rebuild often) or `llm_model_url` (downloaded on the host);
  - exactly one is required, and `llm_model_sha256` is optional;
  - `make pull-model` accepts `LLM_MODEL_PATH` or `LLM_MODEL_URL`;
  - `ollama_model` is gone.

## Step 4 — Verify and report

- `git grep -in ollama -- . ':!docs/prompts' ':!docs/archive' ':!docs/rebrand'` returns only category D files. List each with a one-line justification.
- `/verify` passes, test counts match or beat the post-D numbers (agent 104 passed / 8 skipped unless explained), and ruff, pre-commit and gitleaks are clean.
- **Report:**
  - commits;
  - the classification table;
  - the infra plan results;
  - the model provisioning design (where the model lands, rsync vs file provisioner and why, how idempotency and the exactly-one check behave), with the precondition tested for both-set, neither-set and missing-file cases;
  - what was deleted and the proof it was unused;
  - doc-drift findings fixed vs deferred;
  - runbook changes;
  - anything for Alton (especially the tfvars change and whether the bootstrap connection supports key auth for rsync).
- **Do not push.**
