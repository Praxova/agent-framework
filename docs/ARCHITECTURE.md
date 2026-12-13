# Praxova Agent Framework — Architecture

## System Overview

Praxova Agent Framework is an enterprise AI-powered IT helpdesk automation platform. It
monitors IT ticket queues, classifies tickets using an LLM, routes them through
configurable visual workflows with optional human approval gates, then executes
resolutions against target systems via authenticated tool servers.

**Design priorities:**
- Security-first — every inter-component connection is authenticated and encrypted
- Supervised learning — the system improves through human feedback, not autonomous drift
- Separation of concerns — the agent never holds target system credentials directly
- Composability — workflows are built from reusable steps and sub-workflows
- Operator control — the admin portal is the single source of truth for all configuration

---

## Deployment Topology

```
┌────────────────────────────────── Docker Host (Ubuntu, Proxmox VM) ──────────────────────────────────┐
│                                   docker-compose stack: praxova                                       │
│                                                                                                       │
│  ┌─────────────────────┐  HTTPS  ┌─────────────────────┐  HTTPS ┌──────────────────────────────┐    │
│  │  admin-portal       │◄───────►│  agent              │◄──────►│  llm                         │    │
│  │  Blazor Server      │         │  Python / Griptape  │        │  llama.cpp + GGUF model       │    │
│  │  .NET 10             │         │                     │        │  Port 8443 (HTTPS)           │    │
│  │  Ports 5000/5001    │         │  Polls ServiceNow   │        │                              │    │
│  │  Internal CA cert   │         │  Runs workflows     │        │  Native TLS (Praxova CA)     │    │
│  └──────────┬──────────┘         └──────────┬──────────┘        │  Pluggable: external LLM     │    │
│             │                               │                   │  providers via portal config │    │
│             │                               │                   └──────────────────────────────┘    │
│             │ SQLite / SQL Server            │ HTTPS (internal CA)                                   │
│             │ (mounted volume)               │ + mTLS client cert                                    │
└─────────────┼───────────────────────────────┼───────────────────────────────────────────────────────┘
              │ REST API (HTTPS)               │ Capability routing:
              │                               │   1. Agent asks portal for tool server URL
              │                               │   2. Portal returns URL + service account ref
              │                               │   3. Agent calls tool server directly (mTLS)
              ▼                               ▼
┌──────────────────────────────────────────────────────────────────────────────────────┐
│  tool01.montanifarms.com  (Windows Server 2022, domain-joined)                       │
│                                                                                      │
│  ┌──────────────────────────────────────────────────────────────────────────────┐   │
│  │  Praxova Tool Server  (.NET 10 Windows Service)                               │   │
│  │  Port 8443 — HTTPS with internal CA cert                                     │   │
│  │  mTLS: validates incoming agent client certificate                           │   │
│  └──────────────────────────────────┬───────────────────────────────────────────┘   │
│                                     │ LDAPS port 636 (Kerberos in future)            │
│                                     ▼                                                │
│  ┌──────────────────────────────────────────────────────────────────────────────┐   │
│  │  dc01.montanifarms.com  (Windows Server 2022 Domain Controller)              │   │
│  │  Domain: montanifarms.com  |  AD DS, DNS                                     │   │
│  └──────────────────────────────────────────────────────────────────────────────┘   │
└──────────────────────────────────────────────────────────────────────────────────────┘
```

**Topology notes:**
- Compose services (`docker-compose.yml`): `admin-portal` (publishes 5000 HTTP bootstrap/health and 5001 HTTPS), `agent-helpdesk-01` (no published ports) and `llm` (port 8443 inside `praxova-network` only, not published). The `cert` profile adds `cert-agent-01` and `cert-tool-server` (8444).
- Containers reference each other by service name (`admin-portal`, `llm`). Operators reach the portal at `https://<docker-host-ip>:5001` (`docker01_ip` in the reference lab, `10.0.0.51`)
- There are no separate portal, agent or LLM hosts: all three run on the one Docker host
- Tool server hostname and port are configured in the admin portal, not hardcoded
- The tool server is a Windows Service on a domain-joined VM, not containerized
- The agent never communicates with Active Directory directly

---

## Security Architecture

### Certificate Trust Chain (ADR-014)

At install time, Praxova generates a private RSA 4096 root CA. All inter-component
TLS uses certificates issued from this CA. No external CA is required.

```
Praxova Root CA  (RSA 4096, generated at install, private key encrypted at rest)
├── admin-portal.crt    (HTTPS server cert — SAN includes container name and host IP)
├── agent-client.crt    (mTLS client cert — agent presents this to tool server)
├── tool-server.crt     (HTTPS server cert for tool server)
└── llm.crt             (HTTPS server cert for the local llama.cpp container)
```

The CA certificate is distributed to all components at startup:
- Docker containers: volume-mounted to `/etc/ssl/certs/praxova-ca.pem`, loaded into
  the .NET trust store by a bootstrap script before the main process starts
- Tool server (Windows): `tool-server/dotnet/scripts/configure-toolserver.ps1`, run on the
  tool server host, fetches the CA from the portal's trust bundle (`/api/pki/trust-bundle`, optional
  fingerprint pin), writes `certs\ca.pem`, installs it into `LocalMachine\Root` and has the portal CA
  issue the tool server's own certificate (`certs\toolserver-cert.pem` / `toolserver-key.pem`). In the
  lab, `infra/opentofu/docker-bootstrap/toolserver.tf` runs it over SSH. There is no automatic renewal
  yet; re-run the script.

Enterprise CA integration (AD CS, Vault PKI, Step CA) is a planned post-launch
feature. See ADR-014 for the full roadmap.

### Secrets Storage (ADR-015)

Credentials — LDAP bind passwords, API keys, ServiceNow passwords — are stored using
envelope encryption. A database dump alone exposes nothing.

```
Master Key (MK)
  Derived via Argon2id from PRAXOVA_UNSEAL_PASSPHRASE env var
  Never persisted — held in memory only after unseal
  │
  └─ encrypts ──► Key Encryption Key (KEK)
                  Generated once at install, stored encrypted in DB
                  │
                  └─ encrypts ──► Data Encryption Keys (DEKs, one per secret)
                                  Stored encrypted alongside each secret record
                                  │
                                  └─ encrypts ──► Secret values (AES-256-GCM)
                                                  Stored as (ciphertext, IV, auth tag)
```

The admin portal must **unseal** on startup before any credential operations are
possible, and `PRAXOVA_UNSEAL_PASSPHRASE` is therefore **required** (`.env` on the Docker host, or
`/etc/praxova/unseal.env` in production; never in git). If the portal starts without it, it stays
**sealed**: it serves the UI and reports `degraded` / `secretsStore: sealed` on `/api/health/`, logs a
`Fatal` message at startup, shows a SEALED banner, and rejects all operations that require secrets
access (credential reads, JWT key). An operator can still unseal it with `POST /api/v1/system/unseal`.

`SecretString` is a C# type that wraps sensitive values. Its `ToString()` returns
`[REDACTED]`. Secrets must never appear in logs, stack traces, or audit records.

### Tool Server Authentication and AD Delegation

The full chain for an AD operation (e.g., password reset):

```
Agent                      Admin Portal               Tool Server           Active Directory
  │                             │                          │                      │
  │  1. Capability request:     │                          │                      │
  │     GET /api/capabilities/  │                          │                      │
  │     ad-password-reset/servers                          │                      │
  │────────────────────────────►│                          │                      │
  │                             │                          │                      │
  │  2. Returns tool server URL │                          │                      │
  │     + service account ref   │                          │                      │
  │◄────────────────────────────│                          │                      │
  │                             │                          │                      │
  │  3. POST /api/v1/           │                          │                      │
  │     password/reset          │                          │                      │
  │     [mTLS: agent-client.crt]│                          │                      │
  │──────────────────────────────────────────────────────► │                      │
  │                             │                          │                      │
  │                             │                          │  4. LDAPS bind:      │
  │                             │                          │     svc-praxova@     │
  │                             │                          │     montanifarms.com │
  │                             │                          │─────────────────────►│
  │                             │                          │                      │
  │                             │                          │  5. SetPassword()    │
  │                             │                          │─────────────────────►│
  │                             │                          │                      │
  │  6. Result returned         │                          │                      │
  │◄──────────────────────────────────────────────────────│                      │
```

**Required AD delegation for `svc-praxova`:**

The service account running the tool server requires specific delegated permissions
in Active Directory. These are *not* Domain Admin rights — least privilege applies.

| Operation | Required AD Permission | Scope |
|-----------|----------------------|-------|
| Password reset | `Reset Password` extended right | Target OUs containing managed users |
| Force password change at next logon | `Write pwdLastSet` | Same OUs |
| Add user to group | `Write Member` on group objects | Target groups |
| Remove user from group | `Write Member` on group objects | Target groups |
| Read user attributes | `Read` on user objects | Same OUs |
| Unlock account | `Write lockoutTime` | Same OUs |

These permissions are granted via AD delegation, not by placing `svc-praxova` in
privileged groups. The delegation should be scoped to the specific OUs that contain
the users Praxova manages — not the entire directory.

**Protected principals (ADR-021).** Delegation is not the only guard: before changing a user
(password reset, group add/remove) or granting NTFS access to one, the tool server resolves the
account and refuses it if any of these holds: its `sAMAccountName` is in `ProtectedAccounts` or matches
an anchored glob in `ProtectedAccountPatterns` (`admin*`, `*admin`, `adm-*`, `adm_*`, `adm.*`, `svc-*`, `svc_*`, `sa-*`, `sa_*`, `krbtgt*`, `*$`);
`adminCount` is 1; it has a `servicePrincipalName` or is a managed service account; its transitive
groups (`tokenGroups`) include a built-in privileged group (by well-known SID, e.g. Domain Admins
`-512`, Account Operators `S-1-5-32-548`) or a group in `ProtectedGroups`; it is under an OU in
`ProtectedOus` (`OU=ServiceAccounts`, `OU=Domain Controllers`); or `AllowedUserOus` is set and it is
under none of them. Target groups are refused by name, privileged SID or `adminCount`. Attributes
that cannot be read count as protected. NTFS grants name the resolved user's SID, and the level
must be `read` or `write` (anything else is a 400). The agent's `not_admin` validation uses the same
anchored patterns, but it is advisory: the tool server is the enforcement point. The service account
must be able to read `tokenGroups` on managed users.

**LDAPS requirement:** The tool server connects to AD on port 636 (LDAPS) with TLS.
Plain LDAP (port 389) is not acceptable for connections carrying credentials.
The DC's LDAPS certificate must be trusted by the tool server — either by being
issued from the DC's own CA (then install that CA cert into the tool server's trust
store) or by configuring the DC to use a cert from the Praxova internal CA.

---

### Portal Administrator Authentication

Praxova supports two authentication paths into the admin portal: a local
break-glass account (one per deployment, used for initial setup and
recovery) and Active Directory authentication for ongoing operations.

When an admin signs in with their AD account, the portal binds **directly**
to the domain controller over LDAPS. The tool server is not involved. Path 1
(tool server → AD for ticket execution) and Path 2 (portal → AD for admin
authentication) are architecturally independent — they share the DC and the
protocol but nothing else.

```
Browser              Admin Portal              Domain Controller
  │                       │                          │
  │  1. POST /login        │                          │
  │     username,          │                          │
  │     password           │                          │
  │──────────────────────► │                          │
  │                        │                          │
  │                        │  2. LDAPS bind:          │
  │                        │     user@domain.com      │
  │                        │     [user's password]    │
  │                        │─────────────────────────►│
  │                        │                          │
  │                        │  3. Bind result          │
  │                        │◄─────────────────────────│
  │                        │                          │
  │                        │  4. Group lookup:        │
  │                        │     read memberOf for    │
  │                        │     authenticated user   │
  │                        │─────────────────────────►│
  │                        │                          │
  │                        │  5. Group list returned  │
  │                        │◄─────────────────────────│
  │                        │                          │
  │                        │  6. Map AD groups        │
  │                        │     → portal role        │
  │                        │     (in-memory)          │
  │                        │                          │
  │  7. Session cookie     │                          │
  │     (auth method = AD) │                          │
  │◄───────────────────────│                          │
```

**Implementation:**

- The portal runs as a .NET 10 Blazor Server application in a Linux container.
  AD binds use `System.DirectoryServices.Protocols` over OpenLDAP (`libldap2`, Ubuntu 24.04),
  which is installed in the portal's Dockerfile.
- LDAPS (port 636) is the only supported protocol. Plain LDAP (port 389) is
  rejected at configuration time. The DC's LDAPS certificate must be trusted
  by the portal container — currently handled at container build time. The
  long-term plan is to consume the DC's CA via the portal's certificate
  trust store at runtime, eliminating the build-time coupling (tracked as
  TD-011).
- Each login performs a fresh bind. The portal does not cache the user's
  AD credentials, store them, or reuse them. They exist in memory only for
  the duration of the bind operation.
- After a successful bind, the portal performs a group membership lookup
  for the authenticated user. The current implementation uses the user's
  own connection for this lookup (single-bind). This works in most AD
  configurations but can fail in hardened environments where users do not
  have read access to their own `memberOf` attribute. A two-bind mode —
  where the portal opens a separate connection as `svc-praxova` (the
  configured `windows-ad` ServiceAccount) to perform the group lookup — is
  a configurable option planned for v1.1.
- Group-to-role mapping is configured in the portal. Default mappings:
  `Praxova-Admins` → Admin role, `Praxova-Operators` → Operator role,
  `Praxova-Viewers` → Viewer role. Group names are configurable per
  deployment to match organizational naming conventions.
- Users authenticated by AD who are not members of any mapped group are
  rejected at login. There is no default role — explicit group membership
  is required.
- A shadow user record is created on first AD login and updated on
  subsequent logins to track the user's most recent role. This record is
  used to attribute audit events and is never used for authentication.
- The session is established as a cookie (Blazor Server uses cookie auth
  for the browser UI), with an `AuthenticationMethod` claim distinguishing
  AD-authenticated sessions from local-account sessions. The portal UI
  displays this method on every page so administrators can see which
  identity provider is in effect. The cookie is encrypted with ASP.NET Core
  data-protection keys kept in the portal data volume
  (`/app/data/dataprotection-keys`, owner-only), so sessions survive a container
  recreate. They are not encrypted at rest, like the portal TLS key and unlike
  the KEK-encrypted CA and JWT keys (TD-018). Sessions are revocable (TD-019): at most
  every 5 minutes the cookie handler (`OnValidatePrincipal`) and, for an open Blazor
  circuit, `RevalidatingAuthStateProvider` recheck the user's `Users` row (local or AD
  shadow user): it must exist, be enabled and match the cookie's username, role and
  `SecurityStamp`, or the session ends. The stamp rotates on password change,
  enable/disable and an AD role change; a disabled shadow user cannot log in through AD.
  AD-side changes are seen at the user's next AD login. Every Blazor page
  declares `[Authorize]` or `[AllowAnonymous]` (only login, logout and
  access-denied are anonymous), enforced by `PageAuthorizationTests`.
- AD-authenticated users cannot change their password through the portal —
  password management is delegated to AD. Local users are required to
  change their password on first login.

**Why portal admin authentication does not proxy through the tool server:**

The tool server's role is to execute AD operations on behalf of automated
workflows — password resets, group changes, and similar write operations
performed under the authority of `svc-praxova-tool`. Portal administrator
authentication is a different concern: it verifies that a *human* knows
their *own* AD credentials. There is no value in proxying that bind through
a Windows host:

- The tool server cannot validate someone else's password — only the DC can.
  Routing the bind through the tool server would simply add a hop.
- The portal's bind is read-only (a bind plus a group-attribute query). It
  does not need the privileged delegation rights granted to
  `svc-praxova-tool`.
- Adding a hard dependency on tool server availability for portal logins
  would mean a tool server outage locks administrators out of the portal —
  a poor failure mode, since the portal is exactly where an administrator
  would go to investigate the outage.

For deployments that *do* require all AD traffic to originate from a single
source (e.g., for audit log centralization or network policy reasons), a
"proxy portal AD auth through the tool server" mode is a planned v1.x
configuration option. It is not the default, and is not recommended for
most deployments.

**Required AD permissions for portal authentication:**

| Operation | Required AD Permission | Scope |
|-----------|----------------------|-------|
| User authentication | None beyond standard domain user | Authenticated user's own account |
| Group membership lookup (single-bind) | Read on the user's own `memberOf` | Authenticated user's own account |
| Group membership lookup (two-bind, v1.1) | `Read memberOf` on user objects | OUs containing portal admins |

These are read-only permissions, distinct from the write permissions
required by `svc-praxova-tool` for ticket execution (documented in the
Tool Server Authentication section above).


## Core Concepts

### Service Accounts — Unified External Connection Pattern (ADR-006)

Every external system connection — Active Directory, ServiceNow, LLM providers, CAs —
is represented as a `ServiceAccount` entity in the admin portal. This provides
centralized credential management, a consistent configuration structure, and a
complete audit trail.

| Provider Type | Purpose |
|---------------|---------|
| `windows-ad` | Active Directory — LDAPS bind for AD operations |
| `servicenow-basic` | ServiceNow API with Basic Auth |
| `servicenow-oauth` | ServiceNow API with OAuth |
| `llm-llamacpp` | llama.cpp local LLM (default in the v1.0 docker-compose stack) |
| `llm-openai` | OpenAI API |
| `llm-anthropic` | Anthropic API |
| `llm-azure-openai` | Azure OpenAI |
| `ca-adcs` | AD Certificate Services (post-launch) |
| `ca-vault-pki` | HashiCorp Vault PKI (post-launch) |

> **LLM provider ids are a contract.** The portal can emit exactly the `llm-*` ids listed in
> `contracts/llm-provider-ids.json` (`llm-llamacpp`, `llm-openai`, `llm-anthropic`, `llm-azure-openai`),
> and the agent's driver factory (`agent/src/agent/runtime/integrations/driver_factory.py`) accepts
> exactly those. A .NET test
> (`ProviderContractTests`) and a pytest (`test_llm_provider_contract.py`) fail if either side drifts.
> `llm-ollama` (no TLS) and `llm-bedrock` (no agent driver) were removed from the selectable set; the
> early `llm-local` alias is gone. The default stack serves llama.cpp over TLS
> (`docker/llama-server`, `LLM_BASE_URL=https://llm:8443/v1`) through Griptape's OpenAI-compatible driver.

### Capability Routing

(An earlier version of this document cited "ADR-007" here. No ADR-007 was ever written; the design is described in this section and in ADR-009.)

Agents request **capabilities** by name — they never reference tool servers directly.
The `CapabilityRouter` in the agent queries the admin portal at runtime to discover
which tool server provides a given capability, then calls that server.

```
Agent requests "ad-password-reset"
        │
        ▼
CapabilityRouter
  GET /api/capabilities/ad-password-reset/servers?status=online
        │
        ▼
Admin Portal returns: [ { url: "https://tool01.montanifarms.com:8443", priority: 1, ... } ]
        │
        ▼
Agent calls tool server directly (mTLS)
  POST https://tool01.montanifarms.com:8443/api/v1/tools/password/reset
```

This decoupling means the tool server URL, port, and even which Windows VM handles
AD operations can all change without touching agent code — only the portal
configuration changes.

### Composable Workflows — Dispatcher Pattern (ADR-011)

Ticket classification runs **once** in a dispatcher workflow, which then routes to
the appropriate specialized sub-workflow. Sub-workflows are independent
`WorkflowDefinition` records that can be developed, tested, and reused separately.

```
Incoming Trigger (ServiceNow ticket, manual, webhook)
        │
        ▼
┌───────────────────────────────────────────────────────────┐
│  DISPATCHER WORKFLOW                                      │
│                                                           │
│  [Trigger] → [Classify] → branches on ticket_type        │
│                   │                                       │
│     ┌─────────────┼──────────────┬────────────────────┐  │
│     ▼             ▼              ▼                    ▼  │
│  [SubWorkflow: [SubWorkflow: [SubWorkflow:  [SubWorkflow: │
│   Password     Group         Software       Escalate]   │
│   Reset]       Access]       Install]                   │
└───────────────────────────────────────────────────────────┘
```

The `SubWorkflowExecutor` fetches the referenced workflow definition from the portal
at runtime and creates a child `WorkflowEngine` instance with a shared
`ExecutionContext`. The parent workflow resumes when the sub-workflow reaches a
terminal step (`End` or `Escalate`).

**Step types:**

| StepType | Description |
|----------|-------------|
| `Trigger` | Entry point — ServiceNow poll, manual, webhook, email |
| `Classify` | LLM classification — runs once in dispatcher |
| `ToolCall` | Calls a capability via CapabilityRouter |
| `Approval` | Human-in-the-loop gate — pauses execution |
| `Notify` | ServiceNow comment, email, Teams message |
| `Condition` | Branching logic on context variables |
| `SetVariable` | Writes a value into ExecutionContext |
| `SubWorkflow` | Invokes another WorkflowDefinition as a child |
| `Escalate` | Terminal — assigns to human, closes automation |
| `End` | Terminal — successful completion |

### Human Approval Gates (ADR-013)

When an `Approval` step is reached, execution **pauses**: the portal stores an
`ApprovalRequest` (carrying a `ContextSnapshotJson` and `ResumeAfterStep`) and the agent moves on
to other tickets. The request is surfaced in the admin portal UI.

> **Implemented today:** `ApprovalRequest` and `AuditEvent`. There is **no** `WorkflowExecution`
> entity and no `PendingApproval` entity (the latter is what `ApprovalRequest` is).
> A persisted `WorkflowExecution` record is **planned** (ADR-019, Phase 1A); the pseudo-flow
> below uses the planned names where marked.

A human reviews the proposed action and approves or rejects. The agent's approval
poller detects the decision and resumes the workflow from where it paused. Approval
state survives agent restarts.

```
Workflow reaches Approval step
        │
        ▼
[planned: WorkflowExecution.Status = AwaitingApproval]
ApprovalRequest record created (today)
Notification sent to reviewer
        │
        (time passes — minutes, hours, days)
        │
Human approves or rejects in portal
        │
Agent approval poller detects decision
        │
        ├── Approved ──► Resume workflow at next step
        └── Rejected ──► Route to rejection branch (typically Escalate)
```

---

## Ticket Processing Flow (End to End)

```
1. TRIGGER
   ServiceNow connector polls assigned queue every N seconds
   Returns new tickets with number, description, caller, urgency

2. DISPATCH
   WorkflowEngine loads the configured dispatcher WorkflowDefinition
   Creates ExecutionContext with ticket data

3. CLASSIFY  (runs once)
   TicketClassifier sends ticket to LLM (via configured PromptDriver)
   Few-shot prompting with organization-specific training examples
   Returns: { ticket_type, confidence, affected_user, target_group, target_resource,
              group_action, permission_level, ... }
   group_action (add|remove) and permission_level (read|write) are normalised in code;
   anything else becomes null and the sub-workflow escalates (ADR-021).

   If confidence < threshold → route directly to Escalate
   If ticket_type == "unknown" → route to Escalate

4. ROUTE
   Dispatcher transitions to the sub-workflow matching ticket_type
   SubWorkflowExecutor fetches child WorkflowDefinition from portal
   Child engine starts with same ExecutionContext (shared variables)

5. VALIDATE  (within sub-workflow)
   ToolCall steps verify pre-conditions:
     - User exists in AD
     - User is not in deny list
     - Request is within policy bounds
   If validation fails → Escalate step

6. APPROVE  (if workflow has an Approval step)
   Execution pauses — see Human Approval Gates above
   Resumes after human decision
   Seeded gates: the dispatcher's classification approval and the password-reset and
   software-install approvals auto-approve at high confidence; the group-membership and
   file-permissions approvals (which name user, group/path and add/remove or read/write)
   have no threshold and always go to a human (ADR-021). The group sub-workflow then
   routes add → ad-group-add and remove → ad-group-remove.

7. EXECUTE
   ToolCall step → CapabilityRouter resolves tool server URL
   Agent calls tool server API (mTLS)
   Tool server executes against Active Directory via LDAPS
   Returns success/failure + details

8. COMMUNICATE
   Notify step → adds work notes to ServiceNow ticket
   Includes action taken, temp password (if password reset), next steps

9. CLOSE
   End step → updates ServiceNow ticket to Resolved
   Audit event written to admin portal

10. AUDIT
    All steps logged: agent ID, step type, capability, tool server, result, timestamp
```

---

## Component Details

### Admin Portal (Blazor Server, .NET 10)

The single source of truth for all Praxova configuration. The agent and tool server
are stateless — all persistent configuration lives in the portal.

**Responsibilities:**
- ServiceAccount CRUD and credential storage (encrypted)
- ToolServer registration, health monitoring, heartbeat tracking
- Capability and CapabilityMapping management
- WorkflowDefinition storage and versioning
- Agent registration and configuration serving
- Human approval queue (`ApprovalRequest` records)
- Audit event log

**Key REST API surface (consumed by agent and tool server):**

```
# Agent startup (agent keys: only their own agent / allowed accounts, 403 otherwise)
GET  /api/agents/{name}/configuration     → full config: LLM, ServiceNow, assignment group
GET  /api/agents/by-name/{name}/export    → agent definition, credentials as references only
GET  /api/v1/service-accounts/{id}/credentials → decrypted credentials of one account

# Capability routing (called at workflow runtime)
GET  /api/capabilities/{name}/servers     → list of healthy tool servers for this capability

# Agent definition (startup, enabled check, config-change polling); also /api/agents/{id}/export
GET  /api/agents/by-name/{name}/export    → workflow, rulesets, examples, provider config; the agent's own key (or Admin) only

# Approval lifecycle
GET  /api/approvals/pending               → approvals awaiting decision (agent polls)
POST /api/approvals/{id}/resume           → agent calls after human decides

# Heartbeat / status
POST /api/agents/by-name/{name}/runtime/heartbeat → the agent's own key (or Admin) only
POST /api/tool-servers/{id}/heartbeat     → tool server's own API key only (403 otherwise)
GET  /api/tool-servers/{id}/ad-credentials → tool server's own API key only (403 otherwise)
```

**Who may read which secret (portal side):**
- `GET /api/v1/service-accounts/{id}/credentials` (`ServiceAccountAccessHandler`) is for API keys (the
  route policy needs the `credentials:read` permission claim, which only API keys carry). An **agent
  key** reads only accounts in its `AllowedServiceAccountIds`, and only LLM (`llm-*`) and ServiceNow
  (`servicenow`, `servicenow-*`) accounts even if another kind (windows-ad, linux, aws, azure) is
  listed. A **tool-server key** reads none (it gets its AD account only from
  `/api/tool-servers/{id}/ad-credentials`).
- An agent key's allowed list starts as the agent's LLM and ServiceNow accounts when the key is
  created, and follows the agent: when an admin changes those accounts, `AgentRepository.UpdateAsync`
  removes the replaced account from the agent's keys and adds the new one in the same save (extra
  accounts added with `PUT /api/v1/api-keys/{id}/allowed-accounts` are kept). Both paths write an
  `ApiKeyAllowedAccountsChanged` audit event.
- `GET /api/agents/{name}/configuration` and the agent heartbeats (`/api/agents/{name}/runtime/heartbeat`,
  `/api/agents/by-name/{name}/runtime/heartbeat`, `/api/agents/{id}/heartbeat`) accept only the
  agent's own key (`agent_id` claim equals the agent, `AgentCaller`) or an Admin. The configuration
  is refused (403) if the agent is bound to anything but an LLM and a ServiceNow account.
- Denied credential and configuration reads are written to the audit chain (`CredentialAccessed`,
  `Success = false`, caller key id and role; never the secret).
- Writing credentials (`PUT`/`DELETE /api/v1/service-accounts/{id}/credentials`) needs the
  `credentials:write` permission claim (Admin API keys) or the Admin role (portal users: JWT or cookie),
  the API equivalent of the Service Accounts page. Writes go through `CredentialService` (envelope
  encryption, `CredentialUpdated` audit event) and never return a secret; reading stays API-key-only.
  The lab's `infra/opentofu/docker-bootstrap/portal.tf` uses this, with `POST /api/auth/change-password`
  (the caller's own local password, bearer JWT only, same policy and audit as the UI form), to configure
  a new portal database without the UI.

**Agent export.** `GET /api/agents/by-name/{name}/export` and `GET /api/agents/{id}/export` return the
agent's whole definition (workflow and steps, rulesets, example sets, prompts, LLM/ServiceNow provider
config, service-account ids/names and credential references; never a secret). They are served only to
the agent's own API key (`agent_id` claim equals the agent, `AgentCaller`) or an Admin: anonymous callers
get 401, any other key or login (another agent, a tool server, Operator, Viewer) gets 403. By name, an
unknown agent is 403 for non-admins (no name probing) and 404 for an Admin. The agent sends its key as
`X-API-Key` (`PRAXOVA_API_KEY`); without it the agent cannot load its configuration. The portal's own
Agents page exports through the signed-in Admin's cookie.

**Three-layer .NET architecture:**
```
Praxova.Admin.Core           — Domain entities, interfaces, enums (no external dependencies)
Praxova.Admin.Infrastructure — EF Core, ISecretsService impl, ICertificateManager impl
Praxova.Admin.Web            — Blazor pages, Minimal API endpoints, DI wiring
```

### Python Agent (Griptape 1.x)

The agent runtime. Stateless between restarts — all state is in the portal database.

**Startup sequence:**
1. Read `ADMIN_PORTAL_URL` and `AGENT_NAME` from environment
2. `GET /api/agents/{name}/configuration` → build LLM driver, ServiceNow connector
3. Enter main loop: poll → dispatch → classify → route → execute → communicate → close

**Key modules:**
```
agent/src/agent/
├── runtime/
│   ├── cli.py, runner.py     entry point (`praxova-agent`, `python -m agent.runtime.cli`)
│   ├── workflow_engine.py    step transitions, conditions
│   ├── executors/            one class per step type (classify, execute, approval, ...)
│   ├── triggers/             pluggable ticket triggers
│   └── integrations/         driver_factory.py (LLM drivers), ServiceNow, tool-server clients
├── routing/                  CapabilityRouter (portal query + cache)
├── tools/                    Griptape BaseTool subclasses wrapping tool server HTTP calls
└── cert_agent/               certificate discovery/renewal agent
```

**Griptape 1.x import paths (use these, not the old 0.x paths; `pyproject.toml` requires `>=1.8.0`):**
```python
from griptape.drivers.prompt.openai import (
    OpenAiChatPromptDriver,
)  # also used for the local llama.cpp server
from griptape.drivers.prompt.anthropic import AnthropicPromptDriver
from griptape.structures import Agent, Pipeline, Workflow
from griptape.tasks import PromptTask, ToolkitTask
from griptape.tools import BaseTool
```

### Tool Server (.NET 10, Windows Service)

Executes AD operations on behalf of the agent. Runs as a Windows Service on a
domain-joined server. Never receives credentials from the agent — it uses its own
service account (`svc-praxova`) which is configured in the portal's ServiceAccount
for the `windows-ad` provider.

**Authentication:**
- Inbound: mTLS — validates the agent's client certificate against the Praxova CA — plus a
  portal-issued operation token per call (ADR-016)
- Outbound to the portal: its own tool-server API key (`UserRole.ToolServer`, created by
  `configure-toolserver.ps1` and stored in `appsettings.json` as `ToolServer:Portal:ApiKey`) for
  `POST /api/tool-servers/{id}/heartbeat` and `GET /api/tool-servers/{id}/ad-credentials`. The portal
  serves both only when the key's `tool_server_id` claim equals `{id}` (otherwise 403), and refuses AD
  credentials to a disabled tool server
- Outbound to AD: LDAPS bind using `svc-praxova` credentials (retrieved from portal)

**API surface:**
```
GET  /api/v1/health                      → connectivity check + AD reachability (portal Test Connectivity)
POST /api/v1/password/reset
POST /api/v1/groups/add-member
POST /api/v1/groups/remove-member
GET  /api/v1/groups/{name}
GET  /api/v1/user/{username}/groups
POST /api/v1/permissions/grant
POST /api/v1/permissions/revoke
GET  /api/v1/permissions/{path}
```

---

## Entity Model

```
ServiceAccount
  id, name, provider_type, provider_config (JSON)
  storage_type, encrypted_credential, credential_iv, credential_tag, dek_id
  credential_expires_at, last_rotated_at
  │
  ├─── used by ──► CapabilityMapping (service_account_id FK)
  ├─── used by ──► Agent.llm_service_account_id
  └─── used by ──► Agent.service_now_account_id

ToolServer
  id, name, url, region, status, last_heartbeat
  │
  └─── used by ──► CapabilityMapping (tool_server_id FK)

Capability
  id, name (e.g. "ad-password-reset"), description
  │
  └─── used by ──► CapabilityMapping (capability_id FK)

CapabilityMapping
  tool_server_id FK
  capability_id FK
  service_account_id FK    ← the windows-ad account used for this capability
  is_enabled, priority

Agent
  id, name, display_name
  llm_service_account_id FK
  service_now_account_id FK
  assignment_group          ← ServiceNow queue to poll
  status, last_heartbeat, tickets_processed

WorkflowDefinition
  id, name, version
  trigger_type              ← "servicenow", "manual", "webhook", "email"
  trigger_config_json
  steps_json                ← full step graph
  is_dispatcher             ← true for the top-level dispatcher workflow

WorkflowExecution                 ← PLANNED (ADR-019, Phase 1A) — NOT implemented today
  id, workflow_definition_id FK
  status                    ← Running, AwaitingApproval, Completed, Failed, Escalated
  context_json              ← ExecutionContext (ticket data + variables)
  current_step_id
  started_at, completed_at

ApprovalRequest                   ← implemented (this is what earlier drafts called PendingApproval)
  id, workflow_name, step_name, agent_name, ticket_id, ticket_short_description
  proposed_action           ← human-readable description of what will happen
  context_snapshot_json, resume_after_step   ← state needed to resume the workflow
  workflow_definition_id (nullable), confidence, auto_approve_threshold, was_auto_approved
  status                    ← ApprovalStatus (Pending, Approved, Rejected, AutoApproved, TimedOut, Cancelled)
  decision, decided_by, decided_at, timeout_minutes, expires_at, acknowledged_at

AuditEvent                        ← implemented (hash-chained)
  id, timestamp, action (AuditAction), agent_id, tool_server_id, capability_id
  performed_by, target_resource, ticket_number, success, error_message, details_json
  sequence_number, record_hash, previous_record_hash   ← tamper-evident chain
```

---

## Classification Improvement Loop (Key Differentiator)

Praxova is a **supervised learning system**, not an autonomous one. The LLM
classifier is seeded with generic few-shot examples at install time. Over the first
several months of operation, human reviewers correct misclassifications and add
organization-specific examples to the training data. The classifier gets measurably
better for that specific organization's ticket vocabulary and patterns.

This is intentional. An organization's ticket language is unique — their group names,
systems, internal jargon, and common request patterns are not in any public training
set. By month six, the deployed classifier is deeply customized. That customization
is the retention mechanism — not lock-in, but genuine fit.

The classification improvement workflow:
1. Classifier makes a prediction with a confidence score
2. Low-confidence predictions are flagged for human review in the portal
3. Reviewer confirms or corrects the classification
4. Confirmed examples are added to the few-shot training set for that organization
5. The classifier uses the updated examples on subsequent tickets

---

## Extensibility

### Adding a New LLM Provider
1. Add provider type to `ServiceAccount` enum
2. Add the id to `contracts/llm-provider-ids.json` and a case to `create_prompt_driver()` in `agent/src/agent/runtime/integrations/driver_factory.py`
3. Add Griptape driver extra: `griptape[drivers-prompt-<provider>]`
4. Create ServiceAccount in portal with new provider type

### Adding a New Tool Server Platform
1. Implement the tool server REST API contract (health, capabilities, tool endpoints)
2. Register in portal as a new ToolServer
3. Create ServiceAccount for target system credentials
4. Add CapabilityMappings linking capabilities to the new server

### Adding a New Ticket / Workflow Type
1. Add few-shot classification examples for the new ticket type to the portal
2. Build a new WorkflowDefinition in the visual designer
3. The dispatcher workflow routes to it automatically via the Classify → Condition pattern

### Adding a New Trigger Type
1. Implement a `BaseTrigger` subclass in the agent
2. Add provider type to `ServiceAccount` for any credentials the trigger needs
3. The `Agent` entity's dynamic account configuration picks it up automatically (ADR-011)

---

## References

- `docs/adr/` — Full Architecture Decision Records (ADR-005 through ADR-015)
- `docs/DEV-QUICKREF.md` — Developer quick reference, port map, common commands
- `docs/infra/` — Proxmox lab and Windows infrastructure runbooks
- `CLAUDE.md` — Claude Code instructions, security detail, current issue context
