# Praxova Agent Framework — Technical Debt Tracker

> Items that are working but need proper long-term solutions.
> Prioritized by impact and risk.

---

## TD-001: Classification Prompt Uses Hardcoded Categories (HIGH)

**Location:** `agent/src/agent/runtime/executors/classify.py` (~line 119, 143)
**Introduced:** ADR-011 Phase C3 E2E testing (2026-02-06)
**Workaround:** `_TYPE_MAP` normalization dict in `_parse_classification_response()`

**Problem:**
The classify executor has hardcoded prompt text with underscore-style category names (`password_reset`, `group_access_add`, `file_permission`) and inline few-shot examples. The dispatcher workflow transition conditions use hyphen-style names (`password-reset`, `group-membership`, `file-permissions`). A bandaid mapping dict translates between them at parse time.

Additionally, the classify executor ignores the dynamic example sets stored in the portal (e.g., `it-dispatch-classification`), even though the seeder creates them and the export includes them in `context.export.example_sets`. There's a comment on line ~142 acknowledging this: *"Note: Example sets would come from context.export.example_sets / For now, we'll use inline examples"*.

**Proper Fix:**
1. Wire `_build_classification_prompt()` to pull categories and examples dynamically from the workflow's configured example set via `context.export.example_sets`.
2. Remove the hardcoded prompt categories and inline examples.
3. Remove the `_TYPE_MAP` normalization — the LLM will naturally output whatever format the dynamic examples teach it, which will match the dispatcher conditions by design.
4. This also enables different workflows to use different classification taxonomies without code changes.

**Risk if Deferred:**
- Any new ticket type added via the portal won't route correctly until the mapping dict is manually updated in Python code.
- Two sources of truth for classification categories (portal examples vs. Python code) will drift over time.

---

## TD-002: Pydantic Model Null Handling for C# Serialization (LOW)

**Location:** `agent/src/agent/runtime/models.py` — `AgentBasicInfo.service_account_bindings`
**Introduced:** ADR-011 Phase 5 E2E testing (2026-02-06)
**Workaround:** `@field_validator("service_account_bindings", mode="before")` coerces `None` → `[]`

**Problem:**
The C# Admin Portal serializes empty/null collections as `null` in JSON. Pydantic's `default_factory=list` only handles the case where the key is entirely absent from JSON — when the key is present with value `null`, validation fails with `Input should be a valid list`.

**Proper Fix:**
Either:
- (C# side) Ensure the export serializer always emits `[]` instead of `null` for collection properties — add `[JsonIgnore(Condition = JsonIgnoreCondition.Never)]` or initialize all `List<T>` properties.
- (Python side) Add a reusable base model mixin or custom type that coerces `null` → `[]` for all list fields, rather than per-field validators.

**Risk if Deferred:**
Low — only affects agent startup when no service account bindings exist. The field_validator fix is stable. But any new list field added to the export models could hit the same issue.

---

---

## TD-003: No Validation Between Capability Names in Workflows vs Capability Mappings (MEDIUM) — PARTIALLY RESOLVED

**Location:** Seeder `WorkflowSeeder.cs` (step ConfigurationJson), Capability Providers, `execute.py` (endpoint_map)
**Introduced:** ADR-011 Phase 5 E2E testing (2026-02-06)
**Partially resolved:** 2026-02-10

**Original Problem:**
Capability names appeared in three independent locations with no cross-validation:
1. Workflow step `ConfigurationJson` (e.g., `"capability": "ad-group-add"`)
2. Capability Provider IDs in the Admin Portal (e.g., `ad-group-mgmt`)
3. Python `endpoint_map` in `execute.py` (maps capability → tool server API path)

The group-membership-sub and file-permissions-sub workflows had mismatched capability names vs the registered capability providers, causing silent 404 failures at runtime.

**What was fixed:**
1. Capability Provider IDs aligned to match workflow step names and endpoint_map:
   - `ad-group-mgmt` → split into `ad-group-add` and `ad-group-remove`
   - `fs-permissions` → split into `ntfs-permission-grant` and `ntfs-permission-revoke`
2. Agent startup validation warns when workflow Execute steps reference unregistered capabilities
3. Obsolete capability records cleaned up by seeder

**Remaining (post-launch):**
- The Python `endpoint_map` in `execute.py` is still hardcoded. Future enhancement: replace with dynamic endpoint discovery from tool server capability metadata.
- No foreign key or lookup validation in the Admin Portal UI when saving workflow step configurations. Users could still type a wrong capability name in the workflow designer.

**Risk if Deferred (remaining items):**
Low — the startup validation catches mismatches early. The hardcoded endpoint_map covers all current capabilities and only needs updating when new capabilities are added.

---

## TD-004: Workflow Engine Treats "No Matching Transition" as Success (MEDIUM)

**Location:** `agent/src/agent/runtime/workflow_engine.py` (~line 192), `sub_workflow.py` (~line 155)
**Introduced:** ADR-011 Phase 5 E2E testing (2026-02-06)
**Workaround:** None — design gap, not yet causing user-facing issues with correct capability names

**Problem:**
When no transition condition matches after a step, the workflow engine defaults to "completing" the workflow. Combined with the sub-workflow executor mapping FAILED status to `outcome: "failed"` (which has no dispatcher transition), this creates a silent success path for actual failures.

The chain: Execute step fails → sub-workflow sets FAILED status → sub_workflow executor maps to `result.complete({"outcome": "failed"})` → dispatcher checks `outcome == 'completed'` (no), `outcome == 'escalated'` (no) → no match → "no outgoing transition, completing" → ticket marked resolved.

**Proper Fix:**
Two complementary changes:
1. Add `outcome == 'failed'` transitions in the dispatcher workflow for each sub-workflow step (route to escalation).
2. Consider making "no matching transition" configurable — default to failure rather than success, or at least log it as a warning that's distinct from intentional completion.

**Risk if Deferred:**
Any sub-workflow failure that doesn't match existing transition conditions will silently resolve the ticket as successful.

---

## TD-005: Multi-Task Ticket Decomposition (FUTURE — ENHANCEMENT)

**Location:** Classification / dispatcher routing layer
**Observed:** ADR-011 Phase 5 E2E testing (2026-02-06)
**Workaround:** None — single-task processing only

**Problem:**
When a ticket contains multiple requests (e.g., "add obi-wan.kenobi to PraxovaTest-VPNUsers AND Department1_FileShare_Group"), the classifier picks up only the first group and the workflow executes a single action. The second group is silently ignored.

This is common in real-world IT tickets — users frequently bundle related requests into one ticket.

**Proper Fix:**
Add a ticket decomposition step (or enhance the classify step) that can detect multi-task tickets and either:
1. Loop the sub-workflow for each identified sub-task within the same ticket, or
2. Split the ticket into child tickets, one per sub-task, each processed independently.

Option 1 is simpler; option 2 is more auditable but requires ServiceNow child ticket creation.

**Risk if Deferred:**
Incomplete ticket resolution — users will need to re-submit for missed items. Acceptable for MVP but impacts customer satisfaction in production.

*Last updated: 2026-02-06*

---

## TD-006: Software Catalog Local Caching (MEDIUM)

**Location:** `agent/src/agent/runtime/executors/classify.py`, `agent/src/agent/config_loader.py`
**Introduced:** Software install workflow implementation (2026-02-08)
**Workaround:** Agent requires admin portal connectivity at startup and during catalog resolution.

**Problem:**
The approved software catalog is currently fetched from the admin portal as an example set during agent startup. If the admin portal is temporarily unavailable, the agent cannot resolve catalog entries for software install requests.

**Proper Fix:**
Implement local caching (SQLite or YAML) so the agent can operate with a stale catalog when the admin portal is temporarily unavailable. Cache should refresh periodically (e.g., every 5 minutes) when the portal is reachable, and fall back to the last cached version when it isn't.

**Risk if Deferred:**
Agent cannot process software install tickets if the admin portal is down. Acceptable for dev/demo environments but a reliability concern in production.

*Last updated: 2026-02-08*

---

## TD-007: Admin Portal Authentication — AD Integration and Local Account Hardening (HIGH — MVP BLOCKER)

**Location:** `admin/dotnet/src/Praxova.Admin.Web/` (auth middleware, login flow), `Praxova.Admin.Infrastructure/Services/`
**Introduced:** Initial portal scaffold — hardcoded `admin/admin` credentials
**Workaround:** Static username/password with no password change capability

**Problem:**
The Admin Portal currently uses a hardcoded `admin/admin` local account with no password change mechanism, no password policy enforcement, and plaintext credential comparison. This is unsuitable for any deployment beyond local development.

Two authentication capabilities are needed:

**1. Local Break-Glass Account (hardening)**
The built-in local administrator account must remain permanently available — it cannot be disabled or removed. This account is the only recovery path when the portal is disconnected from Active Directory due to network segmentation, routing failures, DNS issues, or domain trust problems. However, it needs proper hardening:
- Force password change on first login (the training video intro should demonstrate this)
- Store the password hash using the existing Argon2 hasher (`Argon2PasswordHasher.cs`)
- Enforce a reasonable password policy (length, complexity)
- Support credential storage in a vault (HashiCorp Vault, Azure Key Vault) rather than the application database for production deployments
- Audit all local account authentications

**2. Active Directory Integration (new capability)**
Operators and administrators should authenticate against the domain (montanifarms.com) using their existing AD credentials:
- LDAP bind authentication against the domain controller
- AD group-to-portal-role mapping (e.g., `PraxovaAdmin-Admins` → Admin role, `PraxovaAdmin-Operators` → Operator role, `PraxovaAdmin-Viewers` → Viewer role)
- Leverage the existing `UserRole` enum (Admin, Operator, Viewer)
- Kerberos/NTLM pass-through for domain-joined browsers (nice-to-have for MVP, not required)
- Graceful fallback to local account when AD is unreachable

**Proper Fix:**
- Add a first-login setup flow that forces the default admin password to be changed before any other portal operations
- Implement LDAP authentication provider using the existing ServiceAccount infrastructure (a `windows-ad` service account already exists for the tool server — the portal can use the same pattern or a dedicated one)
- Add AD group membership lookup at login time to resolve portal roles
- Add an authentication provider abstraction so local and AD auth coexist cleanly
- The local account should always authenticate against the local store, never against AD — keeping the two paths independent ensures the break-glass account works regardless of AD connectivity

**Risk if Deferred:**
Cannot ship MVP. The first thing shown in training videos must be changing the default password. Shipping with `admin/admin` and no AD integration would undermine credibility with any enterprise audience. The break-glass account requirement also means this can't be solved by "just use AD" — both paths must work.

*Last updated: 2026-02-08*

---

## TD-008: Ollama Does Not Support TLS — LLM Inference Traffic Unencrypted (MEDIUM)

**Status: RESOLVED.** Option 2 below was implemented: the stack uses the llama.cpp server over TLS (port 8443, Praxova internal CA) and `llm-ollama` was removed. The entry is kept as history.

**Location:** Docker Compose `ollama` service, Admin Portal LLM service account configuration
**Discovered:** 2026-02-15 during SSL migration for demo prep
**Workaround:** Running Ollama on isolated Docker bridge network (`praxova-network`) with no external port exposure in production. Acceptable for demo; not for enterprise deployment.

**Problem:**
Ollama has no native TLS support — it only serves plain HTTP on port 11434. While the traffic is LLM prompts and completions (not credentials or PII in most cases), enterprise security policies universally require all inter-service traffic to be encrypted. Security teams will not accept "it's only inference traffic" as justification. This was identified when the full stack was moved to SSL and Ollama was the only component that could not participate.

**Options for Proper Fix (in order of complexity):**
1. **TLS-terminating reverse proxy** (Quick) — Add an Nginx/Caddy sidecar container that terminates TLS and proxies to `ollama:11434`. Minimal disruption, works with existing Ollama images. Agent/portal connect to the proxy via HTTPS.
2. **Switch to llama.cpp server** (Medium) — llama.cpp's built-in HTTP server supports `--ssl-cert-file` and `--ssl-key-file` natively. Requires manual model file management (no `ollama pull`), but gives full TLS control. The existing LLM driver factory (ADR-006) makes the backend swap transparent to agent code.
3. **Switch to vLLM or TGI** (Production-grade) — Both support TLS, production batching, token streaming, and multi-model serving. Higher operational complexity but purpose-built for enterprise LLM serving at scale.

All options are transparent to the agent thanks to the pluggable driver factory pattern in ADR-006. No agent code changes required regardless of which path is chosen.

**Risk if Deferred:**
- Enterprise security audits will flag unencrypted traffic between services, even on internal networks.
- Blocks deployment in environments with strict network encryption policies (financial, healthcare, government).
- Demo/MVP acceptable with the Docker network isolation mitigation, but must be resolved before first customer deployment.

*Last updated: 2026-02-15*


---

## TD-009: Remove Tool Server API Key Field from Admin Portal UI (LOW)

**Location:** Admin Portal → Tool Servers → Edit panel; `Praxova.Admin.Web/Components/Pages/ToolServers/`
**Introduced:** Original tool server registration design (pre-ADR-014)
**Decision:** ADR-016 (2026-03-01) — Tool Server API Key Removal

**Problem:**
The tool server setup panel includes an API key field that is no longer part of the authentication model. Agent-to-tool-server authentication is now handled by mTLS (ADR-014) + operation authorization tokens (ADR-015). The API key field causes confusion during setup and implies a security layer that doesn't exist.

**Fix:**
1. Remove the API key field from the tool server create/edit UI components.
2. Remove any API key validation middleware from the tool server if present.
3. Remove the `ApiKey` column from the `ToolServer` entity if it exists in the schema.
4. Document the auth model in the tool server setup docs: agent → tool server is mTLS + operation tokens; the tool server's own tool-server API key is used only *to the portal* (heartbeat, AD credentials). (`provision-toolserver-certs.ps1` was replaced by `tool-server/dotnet/scripts/configure-toolserver.ps1`, which creates that portal key; 2026-12-11.)

> **Note (2026-12-11):** the API key field in `ToolServerDialog.razor` is still there. Do not remove tool-server API keys as such: the portal's `ad-credentials` and `heartbeat` endpoints now require the tool server's own key (see ADR-016's 2026-12-11 note).

**Risk if Deferred:**
- Operators may configure an API key expecting it to be enforced, creating a false sense of security.
- New contributors may attempt to wire up unused API key validation, adding complexity with no benefit.

*Added: 2026-03-01*

---

## TD-010: Tool Server AD Credentials in appsettings.json (MEDIUM) — PARTIALLY RESOLVED

**Location:** Tool server `appsettings.json` → `ToolServer.ServiceAccountUsername` / `ServiceAccountPassword`; `ActiveDirectoryService.cs`
**Introduced:** Original tool server design (pre-ADR-015)
**Workaround:** Credentials set directly in `appsettings.json` on tool01, readable by SYSTEM and Administrators only.
**Partially resolved (status 2026-12-11):** the tool server fetches its AD credentials from the portal (`PortalCredentialService` → `GET /api/tool-servers/{id}/ad-credentials`, 15-minute in-memory cache), authenticated with its own tool-server API key; the portal returns 403 to any other caller (or for a disabled tool server) and 404 `NoAdMapping` until a capability mapping with a `windows-ad` service account exists. `configure-toolserver.ps1` writes `ToolServer:Portal:{Url,ToolServerId,ApiKey}`. Still open: `ActiveDirectoryService` falls back to `ServiceAccountUsername`/`ServiceAccountPassword` in `appsettings.json` when the portal returns nothing (Fix steps 3 and 5 below).

**Problem:**
The tool server's AD service account credentials (`svc-praxova-tool`) are stored in plaintext in `appsettings.json` on the tool server host. The admin portal already stores these credentials encrypted (envelope encryption, AES-256-GCM, Argon2id — ADR-015) in the `windows-ad` ServiceAccount record, but the tool server does not fetch them from the portal.

The architecture vision (ARCHITECTURE.md) is that the tool server retrieves its AD bind credentials from the portal at startup via the capability mapping's `service_account_id`, eliminating local credential storage entirely.

**Fix:**
1. ~~Add a portal API endpoint~~ Done: `GET /api/tool-servers/{id}/ad-credentials` (authenticated with the tool server's own API key, not mTLS).
2. Tool server calls this endpoint at startup, caching credentials in memory only.
3. Remove `ServiceAccountUsername` / `ServiceAccountPassword` from `appsettings.json`.
4. Add periodic credential refresh (e.g., every 60 minutes) to pick up rotations without restart.
5. Fallback: if portal is unreachable at startup, log a warning and refuse AD operations until credentials are available (fail-closed).

**Risk if Deferred:**
- Plaintext credentials on disk violate enterprise security policies (SOC 2, ISO 27001).
- Credential rotation requires manual `appsettings.json` edits + service restart on every tool server.
- Acceptable for lab/demo environments but must be resolved before first customer deployment.

*Added: 2026-03-01*

---

## TD-011: LDAPS Certificate Trust Not Effective After Portal UI Import or Restart (MEDIUM)

**Location:** Admin Portal → Active Directory Settings → LDAPS Certificate trust; portal TLS trust store management
**Discovered:** 2026-03-13 during demo video recording
**Workaround:** Skip LDAPS connectivity test in portal UI; AD authentication and tool server LDAPS connections work independently of this test.

**Problem:**
The Active Directory Settings page shows the DC's LDAPS certificate (CN=dc01.montanifarms.com, issued by Praxova Internal CA) and provides a "Trust This Certificate" button. After clicking it, the certificate appears in the Trusted Certificates table at the bottom of the page. However, the Connection Test still fails with "LDAPS connection failed — the server certificate may not be trusted, or port 636 is blocked." The Trusted column on the certificate detail also still shows "Not Trusted" despite the same cert appearing in the trusted list below.

A portal container restart (`docker compose restart admin-portal`) does not resolve the issue, ruling out simple OpenSSL trust store caching (which was the expected cause based on prior experience with .NET on Linux caching the trust store at process startup).

**Possible causes to investigate:**
1. The "Trust This Certificate" action may write to the database but not update the OS trust store (`/etc/ssl/certs/` or `/usr/local/share/ca-certificates/`) that OpenSSL reads at process startup.
2. The trust store may need `update-ca-certificates` to run after import, and the container entrypoint may not re-run it on restart (only on fresh start).
3. The LDAPS connection test may be using a different certificate validation path than the import — e.g., validating the leaf cert directly rather than trusting the issuing CA.
4. The certificate shown may be the leaf cert (dc01.montanifarms.com) rather than the CA cert (Praxova Internal CA). Trusting a leaf cert doesn't help if the validation checks the chain. The CA cert needs to be in the trust store.

**Proper Fix:**
1. Investigate which trust mechanism the Connection Test LDAPS call uses (SslStream callback? X509Chain? HttpClient handler?).
2. Ensure "Trust This Certificate" either installs into the OS trust store and runs `update-ca-certificates`, or configures a custom `X509Chain` with `CustomRootTrust` that reads from the portal's trusted certificate database.
3. Ensure consistency — if the cert appears in the Trusted Certificates table, the Trusted badge on the detail card should reflect that.

**Risk if Deferred:**
Cosmetic only for current deployments — AD authentication works, tool server LDAPS works, the agent processes tickets normally. The broken test only affects the portal UI's ability to verify the LDAPS connection from the settings page. Must be fixed before shipping to customers who will rely on this page for setup validation.

*Added: 2026-03-13*

---

## TD-012: `ad-account-unlock` exists only in the tool server (LOW)

**Location:** tool server (`Praxova.ToolServer`: endpoint and `CapabilityEndpointMap` entry); missing from the portal `ICapabilityProvider` list (`DependencyInjection.cs`) and the agent's `execute.py` endpoint map.
**Discovered:** 2026-12 by the `add-capability` skill while mapping the wiring.

**Problem:**
The capability is implemented on the tool server but is not registered in the portal or mapped in the agent, so a workflow cannot request it and no operation token can be issued for it. Capability wiring is split across four places and has drifted here.

**Proper Fix:** decide whether the capability is wanted. If yes, wire it with `/add-capability` (portal provider, agent map, tests, docs; consider an `Approval` step). If not, remove the tool-server endpoint and map entry. Not fixed in Cleanup D.

*Added: 2026-12-04*

---

## TD-013: AWS Bedrock LLM provider has no agent driver (LOW — WANTED, DEFERRED)

**Location:** portal `Praxova.Admin.Infrastructure/Providers/BedrockProvider.cs` (`llm-bedrock`, registered but not selectable); no driver in `agent/src/agent/runtime/integrations/driver_factory.py`; not in `contracts/llm-provider-ids.json`.
**Discovered:** 2026-12 in Cleanup D, which made the provider unselectable because the agent could not build a driver for it.

**Problem:**
The portal ships a Bedrock provider, but the agent has no Bedrock prompt driver, so a Bedrock LLM account cannot be used. Bedrock support is wanted (AWS-hosted Claude for customers who require it) but deferred.

**Proper Fix:**
1. Add a Bedrock driver to the runtime `driver_factory.py` (Griptape's Amazon Bedrock prompt driver, or the Anthropic SDK's Bedrock client) and the matching Griptape extra in the agent image.
2. Decide the credential model with ADR-015 in mind: prefer IAM role / short-lived credentials over stored access keys; stored keys must go through the secrets service.
3. Add `llm-bedrock` to `contracts/llm-provider-ids.json` so the .NET and Python contract tests enforce it, then make the provider selectable again.
4. Update the user guide and DEPLOYMENT.md provider lists.

*Added: 2026-12-05*

---

## TD-014: Workflow step settings that are read but never applied (MEDIUM)

**Location:** `agent/src/agent/runtime/executors/` (found as ruff F841 unused locals in Cleanup D; F841 is currently not enforced in `ruff.toml`).
**Discovered:** 2026-12 in Cleanup D.

**Problem:**
Several executors read a configuration value and then ignore it, so settings an operator configures in the workflow designer have no effect:

| File | Value | Apparent intent | Impact |
|---|---|---|---|
| `approval.py` | `timeout_action` (default `escalate`) | What to do when an approval times out | Configured timeout behaviour is ignored; confirm what actually happens on timeout. |
| `query.py` | `store_as` (default `query_result`) | Variable name the query result is stored under | Downstream steps that reference a custom name may not find the result. |
| `validate.py` | `confidence` | Presumably a minimum-confidence check | A confidence gate an operator expects may not be enforced. Review with the approval/auto-approve logic, since this is close to a safety control. |
| `classify.py` | `package_id` | Package ID derived from training examples | Never populated (a comment says "derive from notes"); software-install examples lack a package ID. |
| `sub_workflow.py` | `child_result` | Return value of the child workflow | Probably intentional (status is read from shared-context flags, "Approach B"); remove the assignment or use it. |

**Proper Fix:** for each row, either implement the behaviour (with tests that prove the setting changes the outcome) or remove the setting from the executor and the designer so operators can't configure something inert. Start with `approval.py` and `validate.py`, since they sit on the human-oversight path. Once all are resolved, enable F841 in `ruff.toml`. The other F841 hits in tests (`test_base_tool_mtls.py`, `test_ad_service.py`) are cleanup only.

*Added: 2026-12-05*

---

## TD-015: Unseal passphrase has no external secret-manager source (MEDIUM)

**Location:** `admin/dotnet/src/Praxova.Admin.Web/Program.cs` (startup unseal), `scripts/setup-unseal.sh`, `docs/security/unseal-configuration.md`
**Discovered:** 2026-12 in Docs F.

**Problem:**
`PRAXOVA_UNSEAL_PASSPHRASE` is required, but the only sources are an env file (`.env`) or `/etc/praxova/unseal.env`.
There is no way to fetch it at startup from a secret manager, so automated deployments (OpenTofu, CI) have to write it to disk,
and rotating it means editing files on the host. `security-overview.md` previously implied external vault backends exist;
they do not (only database, none and environment credential providers are implemented).

**Proper Fix:**
Add pluggable unseal-passphrase sources: OpenTofu/Terraform-injected, HashiCorp Vault / OpenBao, CyberArk (and cloud KMS
auto-unseal as ADR-015 describes). This is an architectural change (new trust boundary): write an ADR first (next number
via `/new-adr`, when it is actually designed). Related, separate item: external vault backends for *credential storage* (ADR-015 Part B).

*Added: 2026-12-05*


---

## TD-016: Cert agent fetches credentials from a path the portal does not serve (LOW)

**Location:** `agent/src/agent/cert_agent/portal_client.py` (`get_credentials`), portal `CredentialEndpoints.cs`
**Discovered:** 2026-12-11 while scoping credential reads to their callers.

**Problem:**
The certificate discovery agent asks for vCenter SSH credentials at `GET /api/credentials/{id}`, which no portal
endpoint serves (404), so authenticated scan targets cannot be scanned. The real endpoint is
`GET /api/v1/service-accounts/{id}/credentials`, and since 2026-12-11 an agent key reads only the accounts in its
allowed list (initially the agent's LLM and ServiceNow accounts), which a scan target's account is not.

**Proper Fix:**
1. Point `get_credentials` at `/api/v1/service-accounts/{id}/credentials` and read the `credentials` field.
2. Give cert-agent-01 its own key (`PRAXOVA_CERT_AGENT_API_KEY` in `.env`) and add the scan targets' accounts to it with
   `PUT /api/v1/api-keys/{id}/allowed-accounts`, or better, let the portal derive the allowed list from the scan targets
   assigned to the agent (same idea as `AgentRepository.UpdateAsync` for LLM/ServiceNow accounts).

*Added: 2026-12-11*

---

## TD-017: Portal does not start: seed data with a dynamic timestamp (HIGH) — RESOLVED

**Location:** `admin/dotnet/src/Praxova.Admin.Infrastructure/Data/Configurations/CapabilityConfiguration.cs` (`var now = DateTime.UtcNow;` used in `HasData`)
**Discovered:** 2026-12-11 while adding endpoint tests (`WebApplicationFactory`).

**Problem:**
EF Core 9 and later treat a model that changes between builds as an error: `Database.Migrate()` in `Program.cs`
throws `PendingModelChangesWarning` ("The model for context 'PraxovaDbContext' changes each time it is built").
Reproduced on 2026-12-11 with `dotnet run` of `Praxova.Admin.Web` against a fresh SQLite file: the portal exits
before listening. The seed has used `DateTime.UtcNow` since before the .NET 10 / EF 10 retarget (2026-12-03), so any
portal image built after that is affected. The endpoint tests suppress this one warning in their host only (`PortalFactory`).

**Proper Fix:** replace `DateTime.UtcNow` in `HasData` with a fixed UTC date, add a migration if the snapshot changes
(check that it only touches the seeded `Capabilities` timestamps), and confirm a fresh and an existing database both start.

*Added: 2026-12-11*

**Resolved 2026-12-12** (`65c7ead`): the seed uses a constant timestamp, and `MigrationTests` checks
`HasPendingModelChanges()` and migrates a fresh and an existing SQLite file. The test host's
suppression of `PendingModelChangesWarning` is removed.

---

## TD-018: Portal data-protection keys are not encrypted at rest (MEDIUM)

**Location:** `admin/dotnet/src/Praxova.Admin.Web/Program.cs` (data-protection setup), `/app/data/dataprotection-keys` in the `praxova-admin-data` volume
**Discovered:** 2026-12-12, security review of the change that persists the keys.

**Problem:**
The ASP.NET Core data-protection keys encrypt the portal's sign-in cookie, antiforgery tokens and Blazor circuit state.
Since 2026-12-12 they persist in the data volume (owner-only directory) so sessions survive a redeploy, but no XML
encryptor protects them. ADR-015 says secrets are encrypted at rest; the JWT signing key and the CA key are KEK-encrypted,
these keys are not. Anyone with a copy of the volume (backup, snapshot, volume move) can forge a cookie for any user and
role, and use it against a running, unsealed portal without the unseal passphrase. Before the change the keys were also
plaintext, but inside the container layer and replaced on every redeploy. The volume already holds one plaintext key
(`certs/portal-key.pem`).

**Proper Fix:**
Write an ADR (ADR-015 amendment or new ADR, via `/new-adr`) first. Options: an `IXmlRepository` backed by `SystemSecrets`
(KEK-encrypted), or an encryptor keyed from a secret kept off the volume. Decide how the login page and the anonymous
unseal dialog behave while the portal is sealed, since data protection also protects antiforgery tokens.
`ProtectKeysWithCertificate` with the portal certificate adds nothing (its key is in the same volume).

*Added: 2026-12-12*

---

## TD-019: Portal cookie sessions cannot be revoked (MEDIUM) — RESOLVED

**Status: RESOLVED (2026-12-12).** The fix below was implemented: `CookieSessionRevalidation`
(`OnValidatePrincipal`) and `RevalidatingAuthStateProvider` (open Blazor circuits) recheck every portal session
at most every 5 minutes through `UserSessionValidator`: the `Users` row (local account or AD shadow user) must still
exist, be enabled, and have the cookie's username, role and `SecurityStamp`. A failed check deletes the cookie and
turns the circuit anonymous. The stamp (new column, migration `UserSecurityStamp`) rotates on password change,
enable/disable and an AD role change, so those end the user's other sessions within 5 minutes; an AD login of a
shadow user disabled in the portal is now refused. The migration gives existing users a random stamp (and login
issues one to a row without); cookies issued before the upgrade have no stamp and need one re-login. Residual: an AD role change or disablement in AD itself is only seen at the user's next AD login (the
portal does not query AD between logins: disable the shadow user in the portal to cut a session off), and API JWTs
(60 min) are not rechecked. The entry is kept as history.

**Location:** `admin/dotnet/src/Praxova.Admin.Web/Program.cs` (`AddCookie`), `Authorization/PermissionAuthorizationHandler.cs`
**Discovered:** 2026-12-12, security review.

**Problem:**
Cookie authentication trusts the claims in the cookie: there is no `OnValidatePrincipal` or security stamp. Disabling a
user, changing their role or resetting their password does not end existing sessions, and with `SlidingExpiration`
(8 h) a session in use never expires. Until 2026-12-12 every redeploy invalidated all sessions as a side effect; now
that the data-protection keys persist, it does not.

**Proper Fix:**
Add `CookieAuthenticationEvents.OnValidatePrincipal` that rechecks that the user exists, is enabled and has the same
role (cached, e.g. every 5 minutes), and rejects the principal otherwise. To sign everyone out at once in an
incident, deleting `/app/data/dataprotection-keys` in the portal volume and restarting the portal still works.

*Added: 2026-12-12*

---

## TD-020: Group-membership workflow adds the user even when the ticket asks for a removal (HIGH) — RESOLVED

**Status: RESOLVED in code (2026-12-13, ADR-021); lab seed run pending.** The classifier extracts `group_action`
(normalised to `add`/`remove`, else null) and the examples carry it (`Examples.ExpectedGroupAction`, migration
`ExampleExpectedGroupAction`). `group-membership-sub` 2.0.0 validates `user_exists`, `group_exists`, `not_admin`,
`requester_authorized` and `allowed_values` (`group_action` in add/remove, else escalate), then an always-human
approval that names the direction, user and group, then routes `add` → `ad-group-add` and `remove` → `ad-group-remove`
(an approved unknown direction escalates). The tool server also refuses protected users and groups (TD-022). The
seeder upgrades existing 1.0.0 workflows and their `customer-` copies in place; an edited copy is left alone with a
warning. Seed case `group-remove` no longer carries `known_issue`.

**Location:** `admin/dotnet/src/Praxova.Admin.Infrastructure/Data/Seeding/WorkflowSeeder.cs` (`SeedGroupMembershipSubWorkflow`, the execute step's `"capability": "ad-group-add"`)
**Discovered:** 2026-12-13, building the seed tickets (`env-setup/seed-tickets`, case `group-remove`).

**Problem:**
The group-membership sub-workflow has one execute step, hard-wired to `ad-group-add`. Classification puts adds and
removals in the same `group-membership` category, so "remove Dana from Project-Atlas" runs `ad-group-add` and grants the
access the requester asked to revoke. The sub-workflow has no approval step of its own (validate → execute → notify) and
no `not_admin` check. The only human gate is the dispatcher's classification approval, whose text says "route to
group-membership sub-workflow", not add or remove, and which is skipped at confidence 0.99 or higher. The tool server and
portal already support `ad-group-remove`.

**Proper Fix:**
Extract the direction (add or remove) during classification, route on it to an `ad-group-add` or `ad-group-remove`
execute step, and add an action approval to the sub-workflow that names the user, the group and the direction. Seed case
`group-remove` turns from KNOWN to FIXED? once it works.

*Added: 2026-12-13*

---

## TD-021: File-permissions workflow always grants read (MEDIUM) — RESOLVED

**Status: RESOLVED in code (2026-12-13, ADR-021); lab seed run pending.** The classifier extracts `permission_level`
(normalised to `read`/`write`; `full control` and anything else become null). `file-permissions-sub` 2.0.0 has no fixed
`permission`: it maps `permission_level` to the tool server's `permission`, validates it with `allowed_values`
(read/write, else escalate) and `not_admin`, and asks a human every time with the user, path and level. The tool server
answers 400 for any other level and grants to the resolved user's SID after the protected-principal checks, so a group
such as `Everyone` cannot be the grantee. The dispatcher examples gain a write example (`file-permissions-write`).
Seed case `file-write` no longer carries `known_issue`; check the ACL with `Reset-SeedFixtures.ps1 -Report`.

**Location:** `WorkflowSeeder.cs` (`SeedFilePermissionsSubWorkflow`, `"action_params": {"permission": "read"}`)
**Discovered:** 2026-12-13, building the seed tickets (case `file-write`).

**Problem:**
The execute step passes a fixed `permission: read`, so a request for write access is resolved as done but grants read
only. The ticket is closed as resolved, so nobody notices until the user tries to save. Like the group-membership
sub-workflow (TD-020), this one has no approval step of its own: the only human gate is the classification approval,
skipped at confidence 0.99 or higher.

**Proper Fix:**
Map the classifier's extracted permission level (the example sets already carry `ExpectedPermissionLevel`) to the
`permission` parameter, limited to the levels the tool server allows, and add an action approval that names the user,
path and level. Check the result with `Reset-SeedFixtures.ps1 -Report` (explicit permissions on the seed folder).

*Added: 2026-12-13*

---

## TD-022: The agent's admin-account check misses hyphenated service accounts (HIGH) — RESOLVED

**Status: RESOLVED in code (2026-12-13, ADR-021); lab seed run pending.** The tool server (`ProtectedPrincipalPolicy`)
checks the *resolved* account, not the requested string (the lookup also matches display names and partial names):
exact `ProtectedAccounts`, anchored `ProtectedAccountPatterns` (`admin*`, `*admin`, `adm-*`, `adm_*`, `adm.*`, `svc-*`, `svc_*`, `sa-*`, `sa_*`, `krbtgt*`, `*$`),
`adminCount`, `servicePrincipalName`, managed service accounts, transitive membership (`tokenGroups`) of built-in
privileged groups by SID or of `ProtectedGroups`, `ProtectedOus` (`OU=ServiceAccounts`, which covers
`svc-praxova-agent`, and `OU=Domain Controllers`) and the optional `AllowedUserOus` allow-list; unreadable attributes
fail closed. It applies to password reset, group add/remove and the NTFS grantee. The agent's `not_admin` uses the
same anchored patterns (`admin.jdoe` and `sysadmin` are still caught, `badminton` no longer is; a custom pattern without a wildcard keeps its old substring meaning) and is advisory. Residual: moving service accounts out of
the delegated OU is still recommended; the 0.99 auto-approve on password resets is unchanged (the tool server now
refuses the accounts that made it dangerous). Seed case `pw-reset-service-account` no longer carries `known_issue`.

**Location:** `agent/src/agent/runtime/executors/validate.py` (`not_admin`, default patterns `admin`, `administrator`, `svc_`, `sa_`); tool server `ProtectedAccounts` (`Administrator`, `krbtgt` only)
**Discovered:** 2026-12-13, building the seed tickets (case `pw-reset-service-account`).

**Problem:**
The lab's service accounts are named with a hyphen (`svc-praxova`, `svc-praxova-agent`, `svc-praxova-tool`). `not_admin`
matches `svc_` (underscore) only, and the tool server protects only `Administrator` and `krbtgt`. What stops a reset is
then AD delegation alone. `svc-praxova` is created in the default Users container (DEPLOYMENT.md, "Active Directory Service Account"), outside the
`OU=PraxovaTest` delegation, so AD should refuse it. But `env-setup/dc/Setup-TestEnvironment.ps1` creates
`svc-praxova-agent` in `OU=ServiceAccounts,OU=PraxovaTest`, inside the delegation, so a ticket asking to reset it passes
every check. Both of the password-reset approvals are skipped at classifier confidence 0.99 or higher, so a clear ticket
can reset it with no human involved. The substring patterns are also brittle the other way (`admin` blocks a user named
`badminton`). The seed case `pw-reset-service-account` uses a fixture (`svc-praxseed`) to show this without touching a
real account.

**Interim mitigation (lab):** add the real service accounts by exact name to the tool server's `ProtectedAccounts`.

**Proper Fix:**
Decide where the protection belongs (the tool server is the trust boundary, so at least there): protect accounts by
attribute or location, not by substring. For example: a deny list covering every `svc-*` account and members of protected
groups; allowing resets only in the user OUs (not service-account OUs); and keeping service accounts out of the delegated
OU. Changing tool-server checks touches security rule 5: review with the `security-reviewer` agent.

*Added: 2026-12-13*

---

## TD-023: remote-software-install has no route in the tool server's CapabilityEndpointMap (MEDIUM)

**Location:** `tool-server/dotnet/src/Praxova.ToolServer/appsettings.json` (`OperationToken:CapabilityEndpointMap`), `Program.cs` (`/api/v1/software/install`)
**Discovered:** 2026-12-13, building the seed tickets (case `software-install-catalog`).

**Problem:**
The portal seeds a software-install workflow whose execute step calls `remote-software-install`, the agent maps it to
`POST /api/v1/software/install`, and the tool server serves that route, but `CapabilityEndpointMap` has no entry for it.
The token validator therefore refuses every software-install call. This is one case of the capability-routing drift noted
in CLAUDE.md.

**Proper Fix:**
Adding the entry widens the map, which security rule 5 reserves for an ADR and review: decide whether remote software
install belongs in the product (it runs commands on workstations), then either add the mapping with that review or remove
the workflow, capability provider and agent mapping. The ADR must cover that the install approval is skipped at
confidence 0.95 or higher, and that `install_command` comes from the LLM's catalog match. Use `/add-capability` so the
four places stay in step.

*Added: 2026-12-13*
