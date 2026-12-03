---
name: tofu-plan-check
description: Run read-only `tofu plan` in infra/opentofu and infra/opentofu/docker-bootstrap and summarize the changes, separating the known pre-existing drift from anything new. Never applies.
disable-model-invocation: true
---
# tofu plan check (read-only)

**Never run `tofu apply`, `destroy`, `taint`, `untaint`, `import` or `state` commands.** Do not print tfvars files; `tofu plan` masks sensitive values.

1. `cd infra/opentofu && tofu plan -input=false -lock=false -no-color 2>&1 | tee /tmp/claude-tofu-root.txt | grep -E "^Plan:|No changes|Error|^\s+# .* (will|must) be"`
2. `cd infra/opentofu/docker-bootstrap && tofu plan -input=false -lock=false -no-color 2>&1 | tee /tmp/claude-tofu-bootstrap.txt | grep -E "^Plan:|No changes|Error|^\s+# .* (will|must) be"`
3. For each resource that changes, list the attribute lines (`~`, `+`, `-`) from the saved output, skipping `(known after apply)` noise and never printing values of sensitive attributes.

**Known drift (predates the rebrand; see `docs/rebrand/REDEPLOY-AFTER-RENAME.md` §5)**, report under "Known drift":
- all 8 VMs: `on_boot` false → true
- client01, client02, horizon_cs01, tool01: `started` false → true
- docker01: `hostpci` raw id `0000:09:00` → mapping `nvidia`
- `docker-bootstrap`: `null_resource.docker_bootstrap` tainted → replace (1 add, 1 destroy)
- root outputs: text-only diffs (e.g. `environment_summary`)

Anything else is **NEW**: list it prominently with the resource address and attribute, and recommend the user decide before any apply. Finish with: "Known drift: <summary>. New changes: <none|list>. Nothing was applied."
