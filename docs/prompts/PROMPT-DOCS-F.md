# PROMPT — Docs F: fix the deployment docs Prompt E deferred, and make them cold-start ready

## Context

- Repo: `/home/alton/projects/praxova-agent-framework`. Prompts A–E are done. Prompt E's doc-drift audit left items that needed Alton's decisions. They are decided below.
- **North-star test (later, not in this prompt):** after the deployment tooling is tuned, a fresh Claude Code session with **no context of this project** (no CLAUDE.local.md, no auto memory, no chat history) will deploy the entire framework **from the repo docs alone**, ideally with no intervention. Write every doc you touch to that standard:
  - every command copy-pasteable;
  - every value either a named input (tfvars/pkrvars/.env variable) or explicitly labelled "reference lab example";
  - every step followed by a check that proves it worked (command + expected result);
  - no reliance on knowledge that only exists in Alton's head or this workstation.
- **Source of truth is the code** (`.tf`, `.pkr.hcl`, `*.pkrvars.hcl`/`*.example`, `docker-compose.yml`, `Makefile`, scripts), not the existing docs. Use the `doc-drift-auditor` subagent to re-check each doc after editing.

## Hard rules

- No push, no deploys, no `tofu apply`/`destroy`, no `packer build`. Never print secrets, and ask before reading real tfvars/pkrvars.
- Commit in the chunks below.

## Step 1 — Dev-environment runbook: Packer section (commit 1)

`docs/infra/PRAXOVA-DEV-ENVIRONMENT-RUNBOOK.md`: rewrite the Packer section from the actual templates. That covers the credentials file name (`credentials.auto.pkrvars.hcl` + `.example`), the Proxmox node, template names, VM size, the build IP/network, and the answer-ISO flow (`build-answer-iso.sh`, `WINRM_PASSWORD`/`ROOT_PASSWORD` env). Use variable names; Alton's values may appear only as labelled reference-lab examples.

**GPU passthrough:** the runbook's PCI id disagrees with REDEPLOY §5 and `docker01.tf`.
- Document the real mechanism: `docker01.tf` uses resource mapping `nvidia`.
- Explain how an operator creates the mapping (Datacenter → Resource Mappings → PCI) and finds their device (`lspci -nn | grep -i nvidia` on the node).
- Note that the reference lab's device is `0000:09:00` and that the live VM currently uses the raw id (the known drift; link REDEPLOY §5).
- Make REDEPLOY §5, the runbook and `docker01.tf` comments all agree.

## Step 2 — Portal and agent addresses (commit 2)

The portal and agent now run as **containers on docker01**, not as separate hosts or LXCs.
- Find every doc that lists separate portal or agent addresses (the runbooks, DEPLOYMENT.md, the user guide, ARCHITECTURE.md, README).
- Correct them to the real topology: services, published ports (5000/5001, llama.cpp, etc. from `docker-compose.yml`), how to reach the portal, and which hostnames/IPs come from which variable.
- Remove host rows for machines that don't exist.

## Step 3 — Windows runbook: destroy/apply rewrite (commit 3)

`docs/infra/PRAXOVA-WINDOWS-INFRA-RUNBOOK.md`: Prompt E only added cautions. Rewrite the destroy/apply sections from the actual OpenTofu layout:
- **Which resources live in which state:** the root config holds DC01, TOOL01, the Horizon VMs and docker01 together, and `docker-bootstrap` is separate.
- **Why a bare `tofu destroy` is dangerous:** it destroys the domain controller and everything else in that state.
- **How to rebuild one VM safely:** `tofu apply -replace=<address>` (preferred) or `-target`, with a `tofu plan` review first and the expected plan output.
- **Order of operations for a full rebuild:** DC01 before members, then TOOL01 bootstrap/certs, then docker01 and `docker-bootstrap`.
- **Snapshots:** the `pre-adcs-clean` / `post-adcs-baseline` pattern, if it is still current.
- **The `docker-bootstrap` gotcha:** the model upload resource isn't re-run when only the VM is rebuilt (change `deployment_tag` or `-replace` both resources).

Cover template file names and the build IP from the code.

## Step 4 — Unseal passphrase is required (commit 4)

**Decision:** the unseal passphrase (`PRAXOVA_UNSEAL_PASSPHRASE`) is **required**. It is not optional.
1. **Check the code's actual behavior** when it's missing: does the portal start sealed, fail, or silently run without secrets? Report what you find.
   - If it starts and quietly runs with secrets unavailable, make the failure loud **without changing startup semantics blindly**: a Critical log at startup, a health endpoint that reports `sealed`/unhealthy, and the reason shown in the UI.
   - If it already fails clearly, change no code.
2. Make **every** doc state that it is required: DEPLOYMENT.md, the user guide (secrets-management and docker-host pages), `.env.example` comments, ARCHITECTURE.md, the REDEPLOY runbook and CLAUDE.md. Include how to generate a strong value and where it lives (`.env` on docker01, never in git).
3. **Future integrations:** add a ROADMAP item (and a TECHNICAL_DEBT entry if that fits better) to source the unseal passphrase from external secret managers: Terraform/OpenTofu-injected, HashiCorp Vault/OpenBao, CyberArk. Note that this likely deserves its own ADR, using the next ADR number via `/new-adr` only when it's actually designed. **Don't write the ADR now.**
4. **Check this public claim:** `docs/user-guide/security/security-overview.md` says Praxova "supports external vault backends (HashiCorp Vault, Azure Key Vault, AWS Secrets Manager)". If the code doesn't implement that, reword it as planned/roadmap. Public docs must not claim features that don't exist. Report what you found.

## Step 5 — Dead config examples and the dead `backup/` config (commit 5)

- `config/servicenow.yaml.example` and `config/tools.yaml.example`: prove no code reads them (grep the code, Dockerfiles and compose). If none does, `git rm` them and fix the README/docs steps that tell people to copy them. If `config/` ends up empty, remove it.
- `infra/opentofu/backup/`: it was never initialized and fails `tofu validate`. Determine whether it's a stale copy of the root config (diff it against the root). If it is unused and superseded, move it to `infra/archive/` with a README line explaining what it was. Otherwise, explain what it's for in `infra/README.md`. Don't delete anything that holds state.

## Step 6 — Verify and report

- Run the `doc-drift-auditor` on every doc you changed, plus `docs/DEPLOYMENT.md` end to end. Fix what's wrong now and list anything deferred.
- **Cold-start readiness pass:** read DEPLOYMENT.md → infra README → runbooks in order, as the north-star session would, and list every point where a newcomer would get stuck: a missing input, an unstated prerequisite, a step without a check, a reference to Alton-only knowledge, or a contradiction. **Report this list; don't try to fix it all.** It becomes input for the deployment-pipeline work.
- `/verify` passes, and ruff, pre-commit and gitleaks are clean.
- **Report:** commits; what each doc now says; the unseal behavior found and any code change; the vault-claim finding; what was removed and the proof; the cold-start gap list.
- **Do not push.**
