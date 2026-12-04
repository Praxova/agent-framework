# Security invariants (apply everywhere)

The agent is the **least-trusted component**. Source of truth: ADR-014 (PKI/mTLS), ADR-015 (secrets), ADR-016 (tool-server auth), ADR-013 (approvals).

1. **No secrets in the repo or terminal.** Real values only in ignored files (`.env`, `terraform.tfvars`, `credentials*.pkrvars.hcl`, `*.tfstate*`, keys/certs). Never `cat`/`grep`/print them, paste them into a prompt, commit message, report, or log. Report `file:line` and variable *names* only. If you spot a leak, say so and stop.
2. **gitleaks must pass** (pre-commit hook, CI, and the post-edit hook). Never `--no-verify`. Fixtures use obvious placeholders; don't add allowlist entries to `.gitleaks.toml` without a reason that names a verified placeholder.
3. **Secrets handling in code:** `SecretString` in C# (`ToString()` = `[REDACTED]`, not serializable); no secrets in logs, exception messages, audit rows or API responses; credentials go through the secrets service (AES-256-GCM envelope encryption, KEK from the unseal passphrase, Argon2id) and are never stored in `appsettings*.json`, env defaults or source.
4. **The agent holds no production credentials.** AD/ServiceNow/LLM-provider secrets are fetched from the portal at runtime. Don't add code paths that give the agent a standing credential, a direct AD connection, or a way around the portal.
5. **Agent → tool server = mTLS + operation token.** Don't disable certificate validation, make mTLS optional, reintroduce a static tool-server API key (ADR-016), widen `CapabilityEndpointMap`, extend token lifetimes (5 min, JTI replay protection), or loosen token claim checks (capability, target, tool-server URL).
6. **Human approval gates and audit are load-bearing.** Don't auto-approve, skip an `Approval` step, or drop the `ApprovalRequest` record; every capability call and secret access must produce an `AuditEvent` through `AuditChainService` (hash-chained: never edit rows or sequence/hash fields).
7. **TLS everywhere** (portal 5001, llm 8443, tool server 8443, LDAPS 636). Plain HTTP only for the portal's bootstrap port 5000 and local health checks. Certificates come from the Praxova internal CA.
8. **Destructive/outward actions need the user:** push, force-push, history rewrite, `tofu apply`, `packer build`, deploys, anything touching the live lab.
9. Changes to rules 3–7 require an ADR (see `/new-adr` for the number) and a `security-reviewer` pass.
