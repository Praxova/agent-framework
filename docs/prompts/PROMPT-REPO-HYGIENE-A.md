# PROMPT — Repo Hygiene A: secret scanning, .gitignore rewrite, track docs/ infra/ env-setup/

## Context

- Repo: `/home/alton/projects/praxova-agent-framework` (moved from `~/Documents/lucid-it-agent` on 2026-12-01).
- GitHub: `Praxova/it-agent` — **PUBLIC**. It will be renamed `Praxova/agent-framework` after Prompt B. The git remote is named `github`.
- Background: to avoid leaking secrets, the root `.gitignore` excludes whole folders — `docs/` (except `docs/user-guide/`), `infra/`, `env-setup/`, `.claude/`. The result is that those folders have no history and no off-machine backup, and a secret leaked anyway: a Proxmox API token was committed on 2026-02-25 in `infra/packer/ubuntu-docker-host/ubuntu-docker-host.pkrvars.hcl` (a file whose name did not look like a credential file). It is still in public history. Alton has rotated the token. History will be scrubbed separately by Alton after Prompt B.
- **Goal:** track everything except real secrets, state, and build artifacts, with a scanner enforcing it instead of folder-level ignores.

## Hard rules

- **Never print secret values** to the terminal, or into any file, commit message, report, or log. When reporting, show `file:line` and the variable name only. Use `grep -l` / `grep -c` or masking.
- No history rewriting, no force push, **no `git push` at all**. Alton pushes.
- Don't delete files except `infra/.git`, and only after archiving it (Step 3a). Move stale material to an `archive/` folder instead of deleting it.
- Commit in the logical chunks below, each with a clear message.
- Never run `tofu apply` or `packer build`, and don't touch the running lab on Proxmox.

## Step 0 — Preflight (stop and report if any check fails)

1. Run `git fetch github`. `git status -sb` must show that `main` has not diverged from `github/main`. Alton was to merge the user-guide commits and push first.
2. The working tree is clean apart from ignored files.

## Step 1 — Secret scanning tooling (commit 1)

- Add gitleaks through the **pre-commit framework**: a `.pre-commit-config.yaml` with the gitleaks hook pinned to a release tag, plus `check-added-large-files` (around 5 MB) and `check-merge-conflict`. Install pre-commit with `pipx` if available, otherwise `pip install --user`. Then run `pre-commit install`. If anything needs sudo, stop and give Alton the exact command.
- Add a `.gitleaks.toml` that extends the default config:
  - Add custom rules for: Proxmox API token secrets (UUIDs assigned to `*token_secret*` / `*api_token*` keys, `PVEAPIToken=`), Windows unattend `<Password>`/`<AdministratorPassword>` `<Value>` blocks, and HCL/tfvars `password = "<literal>"` that is not a variable reference.
  - Allowlist known fake fixtures **narrowly, by path and with a comment for each**: the dummy private keys in `agent/tests/config/test_admin_client_cert_fetch.py` and `agent/tests/runtime/test_cert_renewal.py`, placeholder keys in `admin/.../ServiceAccounts/Create.razor` / `Edit.razor`, and `sk-ant-...` placeholders in docs. Verify that each one really is a placeholder before allowlisting it.
- CI: add `.github/workflows/secret-scan.yml` that runs the **gitleaks CLI directly** (official container image or release binary) on push and pull_request, with full history checkout. **Do not use `gitleaks/gitleaks-action`**, which requires a license for organization-owned repos.
- Run `gitleaks detect --no-git` (working tree) and `gitleaks detect` (full history). Write the reports to `/tmp/` with `--redact`. Never commit them. Keep the history findings (commit SHA, file, rule) for the final report.

## Step 2 — Rewrite the root `.gitignore` (commit 2)

Replace folder-level ignores with file-pattern ignores.

- **Remove:** `docs/`, the `!docs/user-guide/` exceptions, `infra/`, `env-setup/`, `.claude/`.
- **Add.** Merge in the well-designed rules from `infra/.gitignore`; the root file replaces it, so delete `infra/.gitignore` afterwards.
  - Secrets: `*.tfvars` + `!*.tfvars.example`, `*.auto.tfvars`, `*.auto.pkrvars.hcl` + `!*.auto.pkrvars.hcl.example`, `credentials.*` + `!credentials.*.example`, `.env`, `.env.*` + `!.env.example`, `*.pem`, `*.key`, `*.p12`, `*.pfx`. For `*.crt`/`*.cer`: ignore them, but check whether any tracked test or dev certs are needed, and allowlist those paths explicitly if so.
  - State: `*.tfstate`, `*.tfstate.*`, `.terraform/`, `crash*.log`. **Do not ignore `.terraform.lock.hcl`.** Track it, per OpenTofu/Terraform guidance.
  - Packer artifacts: `output-*/`, `packer_cache/`, `packer-manifest.json`, `manifest.json` (scoped to infra), `installers/`, and image/installer extensions (`*.iso *.ova *.ovf *.vmdk *.vhd *.vhdx *.qcow2`, plus `*.exe *.msi *.zip` scoped so that build tooling still works).
  - Claude Code: only `.claude/settings.local.json` and `CLAUDE.local.md`. The rest of `.claude/` (shared settings, skills, agents) will be tracked; a later prompt populates it.
  - Logs: `*.log` and `**/logs/`. `admin/dotnet/src/LucidAdmin.Web/logs/` contains log files; make sure none are tracked.
- Keep existing correct rules (`build/`, `bin/`, `obj/`, `node_modules/`, venvs, caches). Review the whole file for stale or overly broad entries, and explain any changes in the commit message.
- Before committing, run `git add -n .` (dry run) and review **the full list of files that would become tracked**. Run gitleaks on that list (or `--no-git` on the tree) and resolve every hit before going on. The files themselves are added in later steps, folder by folder.

## Step 3 — infra/ (commits 3a, 3b, 3c)

### 3a. Retire the nested repo
`infra/` is its own local-only git repo with 3 commits, and its history contains the Proxmox token. Archive it with `mkdir -p ~/backups && tar czf ~/backups/praxova-infra-git-$(date +%Y%m%d).tar.gz -C infra .git`, check the archive with `tar tzf`, then remove `infra/.git`. Its history is **not** imported.

### 3b. Move secrets out of tracked files
- The Proxmox token ID and secret appear in files whose names don't look like credential files. These include at least `packer/windows-server-2022/ws2022.pkrvars.hcl`, `packer/ubuntu-docker-host/ubuntu-docker-host.pkrvars.hcl`, `packer/esxi-8/esxi-8.pkrvars.hcl` and `packer/windows-server-2022/credentials.pkrvars.hcl`. Find every occurrence with `grep -rl`. Move the secrets into each template's ignored `credentials.auto.pkrvars.hcl`, and leave the non-secret settings in the tracked `*.pkrvars.hcl`. Every template needs an up-to-date `credentials.auto.pkrvars.hcl.example` listing every secret variable with placeholder values. Mark the secret variables `sensitive = true`.
- `autounattend.xml`, `autounattend-fixed.xml`, `autounattend.xml.dhcp` and `sysprep-unattend.xml` (across the Windows templates) contain plaintext passwords. Convert each one that is still used into a Packer template (`*.pkrtpl.xml`), rendered with `templatefile()` into `cd_content` or the builder's equivalent, with password variables marked `sensitive = true`. Remove the plaintext originals. If a variant is no longer referenced by any template, strip its secrets and move it to `infra/archive/`, and say so in the report.
- OpenTofu: variables holding secrets must be `sensitive = true` with **no default**. Their values live only in the ignored `terraform.tfvars`. Check every `*.tf` default for literal passwords; history shows a lab password in `variables.tf`. Make sure `terraform.tfvars.example` (and the `docker-bootstrap/` and `backup/` equivalents) list every variable. Fold `terraform.tfvars.toolserver-examples` into the `.example` convention.

### 3c. Make it deployable by someone else
- Any lab-specific value hardcoded in `*.tf` or `*.pkr.hcl` becomes a variable with a description: IPs, gateway, DNS, VM IDs, Proxmox node name, storage pools, bridges, AD domain/NetBIOS name, vCenter host, ISO paths. Put **Alton's real values into his ignored tfvars/pkrvars** so his deploys keep working. Use placeholders in the `.example` files: `example.com`, and the 10.0.0.x layout documented as "reference lab".
- Write `infra/README.md` as a quickstart, refreshing the existing infra index README rather than duplicating it. Cover: prerequisites (Proxmox VE, OpenTofu, Packer versions); creating the Proxmox API token and the minimum role and privileges it needs; copying the examples; build order (Packer templates → `tofu apply` → `docker-bootstrap`); and the fact that state is local, sensitive, and must not be committed.
- Verify:
  - `packer fmt -check` and `packer validate` on each template (use `-syntax-only` where real credentials are needed).
  - `tofu fmt -check` and `tofu validate` in `infra/opentofu` and `infra/opentofu/docker-bootstrap`.
  - `tofu plan` in both, using Alton's real tfvars. **It must show no resource changes**; output-text diffs are fine. If the plan wants to change or replace anything, **stop and report**. The working lab on Proxmox is managed by this state.
  - If `.terraform.lock.hcl` is missing, generate it with `tofu init` (no `-upgrade`) and track it.

## Step 4 — env-setup/ (commit 4)

- `Import-SNowUsersToPraxova.ps1`, `Setup-TestEnvironment.ps1`, `Setup-TestUsersFromCSV.ps1` and `create-video-users.ps1` hardcode default test passwords. Make the password a **mandatory** parameter (`[Parameter(Mandatory)][SecureString]` preferred) with no default value. Update `env-setup/README.md` with usage examples.
- Scan the rest for secrets. Turn hardcoded domain values (`montanifarms`) into parameters, with the reference lab as the example value.

## Step 5 — docs/ (commits 5a, 5b)

All of docs/ is technical, and the whole folder will be tracked.

- **5a. Scrub secrets.** Run gitleaks and grep across `docs/` for passwords, tokens, keys and connection strings. Replace any real credential with a placeholder such as `<ADMIN_PASSWORD>`. Lab IPs and the `montanifarms.com` reference-lab domain may stay. `docs/prompts/` holds historical records: scrub secrets there too, but make no other edits.
- **5b. Organize lightly.** Move clearly superseded documents to `docs/archive/`. Add a `docs/README.md` index with one line per folder or document, plus status where obvious (ADR accepted/superseded, etc.). **Don't rewrite content.** Naming and brand updates are Prompt B, and the Claude config overhaul is Prompt C. In the final report, **flag (don't fix)** docs that contradict the code, for example:
  - `CLAUDE.md` and `ARCHITECTURE.md` still describe Ollama, but LLM serving moved to llama.cpp with TLS.
  - `ARCHITECTURE.md` documents a `WorkflowExecution` entity. Check whether it exists in code now.

## Step 6 — Final verification and report

- `gitleaks detect --no-git` is clean apart from allowlisted fixtures.
- `git ls-files | grep -E '\.tfstate|\.tfvars$|credentials\.auto\.pkrvars\.hcl$|(^|/)\.env$'` returns nothing.
- The existing .NET and Python builds and tests still pass. Use the Makefile or the documented commands. Don't build Docker images or deploy.
- **Report:**
  - commits made;
  - newly tracked files, counted by folder;
  - every secret relocated (file + variable name, **no values**);
  - **history findings** (commit SHA + file + rule, no values), which Alton will use to build his `git filter-repo` replacement list;
  - docs that contradict the code;
  - anything skipped and why;
  - anything Alton must do by hand.
- **Do not push.**
