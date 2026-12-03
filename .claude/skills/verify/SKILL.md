---
name: verify
description: Run the full verification suite (both .NET test suites, both pytest suites, docker compose config, gitleaks, tofu validate) and report pass/fail against docs/rebrand/BASELINE-TESTS.md. Use at the end of any change or prompt, before reporting work as done.
---
# Verify

Run from the repo root. Run each step even if an earlier one fails; capture the summary line of each. Never print secrets (use `-q`/`--redact` as written; do not `cat` env/tfvars files).

1. Admin portal: `(cd admin/dotnet && dotnet build Praxova.Admin.sln 2>&1 | tail -3 && dotnet test Praxova.Admin.sln --no-build 2>&1 | grep -E "Passed!|Failed!|error")`
2. Tool server: `(cd tool-server/dotnet && dotnet test tests/Praxova.ToolServer.Tests 2>&1 | grep -E "Passed!|Failed!|error")` (WiX projects only build on Windows; say so if skipped).
3. Python agent: `(cd agent && ../.venv/bin/python -m pytest -q 2>&1 | tail -2)`. If `.venv` is missing: `python3 -m venv .venv && .venv/bin/pip install -e "agent[dev]" -e tool-server/python`.
4. Python tool server: `(cd tool-server/python && ../../.venv/bin/python -m pytest -q 2>&1 | tail -2)`
5. Compose: `docker compose config -q` and `docker compose --profile cert config -q` (ignore "variable is not set" warnings).
6. Secrets: `gitleaks detect --no-git -c .gitleaks.toml --redact --no-banner 2>&1 | tail -2`. Findings in gitignored local files (`.env`, `docker/certs/*`, tfvars) are expected; anything in a tracked or untracked-not-ignored file is a failure.
7. IaC: `(cd infra/opentofu && tofu fmt -check -recursive . && tofu validate)` and `(cd infra/opentofu/docker-bootstrap && tofu validate)`. Do not run `tofu plan` here (use `/tofu-plan-check`).

Baseline (`docs/rebrand/BASELINE-TESTS.md`): admin Core 2 / Infrastructure 3 / Web 6 passed; tool server 23 passed; agent 88 passed + 8 skipped; Python tool server 66 passed; no failures.

Report a table: suite | result | baseline | OK/REGRESSION. Any count below baseline or any failure is a regression: show the failing test names, do not "fix" unrelated pre-existing issues, and do not claim success. State anything not run (e.g. WiX, Docker image builds, PowerShell) as not verified.
