# Praxova Agent Framework — Deployment Guide

This guide covers deploying Praxova Agent Framework for the first time in a customer environment.
It assumes a fresh installation with no existing Praxova components.

For developer setup and day-to-day build/deploy workflows, see `docs/DEV-QUICKREF.md`.  
For architecture background, see `docs/ARCHITECTURE.md`.

---

## Table of Contents

1. [Prerequisites](#1-prerequisites)
2. [Before You Begin — Planning](#2-before-you-begin--planning)
3. [Step 1 — Prepare the Docker Host](#3-step-1--prepare-the-docker-host)
4. [Step 2 — Deploy the Stack](#4-step-2--deploy-the-stack)
5. [Step 3 — Initial Portal Configuration](#5-step-3--initial-portal-configuration)
6. [Step 4 — Deploy the Tool Server](#6-step-4--deploy-the-tool-server)
7. [Step 5 — Connect the Agent](#7-step-5--connect-the-agent)
8. [Step 6 — Verify End-to-End](#8-step-6--verify-end-to-end)
9. [Upgrading](#9-upgrading)
10. [Known Limitations](#10-known-limitations)

---

## 1. Prerequisites

### Topology (what runs where)

| Where | What | Reached at |
|---|---|---|
| Docker host (Linux VM; reference lab `docker01`, `10.0.0.51`, variable `docker01_ip`) | `admin-portal`, `agent-helpdesk-01`, `llm` containers (docker compose project) | Portal: `https://<docker-host-ip>:5001` (browser, tool server, agent trust bootstrap on `http://<docker-host-ip>:5000`) |
| Same Docker host | `llm` (llama.cpp) | `https://llm:8443/v1` **inside** the compose network only; no published port |
| Windows tool server host (reference lab `tool01`, `10.0.0.201`) | Praxova Tool Server service | `https://<tool-server-host>:8443` (set in the portal) |
| Domain controller (reference lab `dc01`, `10.0.0.200`) | AD DS, LDAPS 636 | from the tool server |

There are no separate portal, agent or LLM machines. Every address above is a reference-lab example;
the real values are the OpenTofu variables (`docker01_ip`, `tool01_ip`, `dc01_ip`) or whatever hosts you use.

### Infrastructure Requirements

| Component | Requirement |
|-----------|------------|
| Docker host | Linux (Ubuntu 22.04+ recommended), 4 vCPU, 8 GB RAM, 40 GB disk |
| Docker | Docker CE 24+ with Compose plugin |
| GPU (optional) | NVIDIA GPU for the local llama.cpp server; VRAM must hold the GGUF model (about 6 GB for a 7–8B Q4 model, 8+ GB with the 8192-token context). Not needed with a cloud LLM provider |
| Tool server | Windows Server 2022, domain-joined, 2 vCPU, 4 GB RAM |
| Domain Controller | Windows Server 2016+, AD DS, DNS |
| ServiceNow | Personal Developer Instance or licensed instance (Rome release or later) |
| Network | Docker host and tool server must be able to reach the DC on port 636 (LDAPS) |

### Software Requirements (Docker host)

```bash
# Docker CE
curl -fsSL https://get.docker.com | sh
sudo usermod -aG docker $USER   # log out and back in

# NVIDIA Container Toolkit (if using GPU)
curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey | \
  sudo gpg --dearmor -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg
# Follow: https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/install-guide.html
```

### Active Directory Service Account

Before deploying, create the service account the tool server will use to execute AD operations.
This account requires **delegated permissions** — not Domain Admin rights.

```powershell
# On the Domain Controller — run as Domain Admin

# 1. Create the service account
New-ADUser -Name "svc-praxova" `
  -SamAccountName "svc-praxova" `
  -UserPrincipalName "svc-praxova@yourdomain.com" `
  -AccountPassword (ConvertTo-SecureString "<SERVICE_ACCOUNT_PASSWORD>" -AsPlainText -Force) `
  -PasswordNeverExpires $true `
  -CannotChangePassword $true `
  -Enabled $true `
  -Description "Praxova Agent Framework service account — do not delete"
```

Then delegate permissions on the OUs that contain the users Praxova will manage.
Use **Active Directory Users and Computers → right-click OU → Delegate Control**:

| Permission | Purpose |
|------------|---------|
| Reset Password | Password reset tickets |
| Read and write pwdLastSet | Force password change at next logon |
| Read and write lockoutTime | Account unlock |
| Read and write member (on group objects) | Add/remove group membership |
| Read all properties (on user objects) | User lookup and validation |

> **Scope matters.** Delegate only to the OUs containing managed users, not the entire domain.
> The principle of least privilege applies — `svc-praxova` should be able to reset passwords
> for Help Desk-managed users, not every account in the directory.

### LDAPS Certificate Trust

The tool server connects to AD on port 636 (LDAPS). The DC's TLS certificate must be trusted
by the tool server.

**Option A — DC uses an AD CS certificate (most common):**  
Install the enterprise root CA certificate into the tool server's
`LocalMachine\Root` certificate store.

**Option B — DC uses the Praxova internal CA:**  
After deploying the portal (Step 2), issue a cert from the Praxova CA to the DC,
or provision the Praxova CA onto the DC's LDAPS listener.
`tool-server/dotnet/scripts/configure-toolserver.ps1` shows the issuance call (`POST /api/pki/certificates/issue`) it uses for the tool server's own certificate.

---

## 2. Before You Begin — Planning

Answer these questions before starting the deployment:

**Network connectivity:**
- [ ] Can the Docker host reach the tool server (HTTPS, port 8443)?
- [ ] Can the Docker host reach ServiceNow (HTTPS, port 443)?
- [ ] If the LLM runs on a separate host, can the agent reach it over HTTPS (llama.cpp on port 8443)?
- [ ] Can the tool server reach the DC (LDAPS, port 636)?
- [ ] Is there a firewall between the Docker host and tool server? If so, open port 8443.

**Active Directory:**
- [ ] What OUs contain the users Praxova should manage?
- [ ] Is there an existing group for Praxova administrators? (For portal role assignment — TD-007)
- [ ] Is LDAPS (port 636) enabled and working on the DC?

**ServiceNow:**
- [ ] What assignment group does Praxova monitor?
- [ ] Does your ServiceNow account have permission to read/write the `incident` table?

**LLM:**
- [ ] Local llama.cpp (GPU required, provider `llm-llamacpp`) or cloud provider (OpenAI / Anthropic / Azure OpenAI)?
- [ ] If local: does the Docker host have a compatible NVIDIA GPU?

---

## 3. Step 1 — Prepare the Docker Host

### 3.1 Clone the Repository

```bash
git clone https://github.com/Praxova/agent-framework.git
cd agent-framework
```

### 3.2 Create the Environment File

```bash
cp .env.example .env
```

Edit `.env` with your values. Minimum required:

```bash
# ServiceNow credentials
SERVICENOW_PASSWORD=your_servicenow_password

# REQUIRED. Seal passphrase: derives the master key that encrypts every stored credential.
# Generate one:  openssl rand -base64 32
# Store a copy in a password manager. The same value is needed on every restart; if it is lost,
# stored credentials cannot be decrypted (see the recovery key in docs/security/unseal-configuration.md).
PRAXOVA_UNSEAL_PASSPHRASE=<output of: openssl rand -base64 32>

# Agent API key — leave empty for now; you will fill this in at section 5.6 (then restart in Step 5)
PRAXOVA_API_KEY=
```

> **`PRAXOVA_UNSEAL_PASSPHRASE` is required.** Without it the portal starts **sealed**: the UI loads, but
> credentials, the JWT signing key and everything that needs them are unavailable, the agent cannot
> authenticate, and the portal logs a `Fatal` message naming the variable. It lives in `.env` on the Docker host
> (mode 600; for production in `/etc/praxova/unseal.env`, see `docs/security/unseal-configuration.md`) and never in git.
>
> **Keep `.env` out of version control.** It is already in `.gitignore`. Never commit it.

### 3.3 Pull or Build Container Images

**Option A — Pull pre-built images (when a registry is configured):**
```bash
docker compose pull
```

**Option B — Build from source:**
```bash
docker compose build
```

Building from source takes 5–10 minutes on first run (downloads base images, compiles .NET).
Subsequent builds use the Docker layer cache and are much faster.

### 3.4 Provision the LLM Model (local llama.cpp only)

The llama.cpp server (`llm` service) loads a GGUF file from `/models/model.gguf` in the
`praxova-llm-models` volume. Put the model there before starting the stack. Skip this section
if you use a cloud provider.

```bash
# Copy a GGUF you already have (recommended; resumable, skipped if already on the host)
make pull-model LLM_MODEL_PATH=~/models/model-Q4_K_M.gguf

# ...or have the Docker host download it
make pull-model LLM_MODEL_URL=https://huggingface.co/<org>/<repo>/resolve/main/<model>.gguf

# Optional with either: verify the file
make pull-model LLM_MODEL_PATH=... LLM_MODEL_SHA256=<64 hex chars>
```

Set exactly one of `LLM_MODEL_URL` / `LLM_MODEL_PATH`. Both run `scripts/provision-model.sh` on the
Docker host, which skips the transfer when the file is already there. If you bootstrap with
OpenTofu (`infra/opentofu/docker-bootstrap`), set `llm_model_local_path` or `llm_model_url`
(exactly one; `llm_model_sha256` optional) instead. See `docs/rebrand/REDEPLOY-AFTER-RENAME.md` §7.

The image's llama.cpp release (`LLAMA_CPP_VERSION` in `docker/llama-server/Dockerfile`, currently
v1.1.1) must support the model's architecture. If `docker logs praxova-llm` shows
`unknown model architecture: '<name>'` and the container restarts, raise `LLAMA_CPP_VERSION` to a
newer release and rebuild the image (`make deploy`). A model with a new architecture (for example a
newly released model family) usually needs a llama.cpp release from after that model came out.

---

## 4. Step 2 — Deploy the Stack

```bash
docker compose up -d
```

Watch the portal initialize:

```bash
docker compose logs -f admin-portal
```

On first start, look for these initialization messages (order may vary):

```
Secrets store initialized and unsealed via PRAXOVA_UNSEAL_PASSPHRASE
Generated new JWT signing key and stored encrypted in database
Internal PKI initialized — CA generated and stored encrypted
Admin portal TLS certificate issued
Default admin user created — password change required on first login
Now listening on: http://[::]:5000
Now listening on: https://[::]:5001
```

**Verify the portal is healthy:**

```bash
curl -s http://localhost:5000/api/health/ | jq
# Expected: { "status": "healthy", ..., "secretsStore": "unsealed" }
```

If `"secretsStore": "sealed"` appears, the `PRAXOVA_UNSEAL_PASSPHRASE` environment variable was not set
or was wrong. Check your `.env` file and restart the portal:

```bash
docker compose restart admin-portal
```

---

## 5. Step 3 — Initial Portal Configuration

Open the Admin Portal UI in your browser: `https://<docker-host-ip>:5001`

You will get a TLS certificate warning — the portal uses its own auto-generated CA which your
browser doesn't know about yet. Proceed past the warning, or import the CA cert:

```bash
# Download the portal CA cert
curl -s http://localhost:5000/api/pki/trust-bundle -o praxova-ca.pem

# macOS: double-click praxova-ca.pem and trust it in Keychain
# Windows: right-click → Install Certificate → Local Machine → Trusted Root CAs
# Firefox: Settings → Privacy → Certificates → Import
```

> **Lab (OpenTofu):** `infra/opentofu/docker-bootstrap` does Sections 5.1–5.6 and 6.3 through the
> portal API (`portal.tf`, `null_resource.portal_admin_password` and `null_resource.portal_configure`):
> it sets the admin password, creates or updates the LLM, ServiceNow and AD service accounts with their
> credentials, assigns the accounts and assignment group to the agent, creates its API key, maps the
> tool server's capabilities and runs the connectivity tests. Fill in its `terraform.tfvars`
> (`portal_admin_password`, `servicenow_instance_url`, `servicenow_username`, `servicenow_password`,
> `ad_service_account_password`; see `terraform.tfvars.example`) and skip to Section 8.
> The AD account itself (`svc-praxova`) and DC01 LDAPS are still yours to create.

### 5.1 Change the Default Admin Password

Log in with `admin` / `admin`. You will be redirected to a mandatory password change screen
before any other portal operations are available.

Automation can do the same with the API: log in (`POST /api/auth/login`) and send
`POST /api/auth/change-password` with `{"current_password": "...", "new_password": "..."}` and the
bearer token. It changes only the caller's own local password, applies the same policy (12+ characters,
3 of upper/lower/digit/symbol, not containing `admin` or the username), refuses disabled and
locked-out accounts, counts a wrong current password towards the login lockout, ends the user's other
browser sessions (API tokens already issued stay valid until they expire, up to 60 minutes) and is
audited (`PasswordChanged`). API keys cannot call it.

> **Important:** The local `admin` account is the break-glass recovery account. Store its
> password securely — it is the only way to access the portal if Active Directory is unreachable.

### 5.2 Register the LLM Service Account

Navigate to **Service Accounts → New**.

**For the local llama.cpp server (default stack; Ollama is no longer supported):**
- Provider type: `llm-llamacpp`
- Name: `Local LLM`
- Base URL: `https://llm:8443/v1`
- Model: `local`
- Credential storage: `none` (llama.cpp requires no credentials)

> `local` is the name the `llm` container serves its model under, whatever GGUF file it loaded
> (`llama-server --alias`, set by `LLM_MODEL_ALIAS`, default `local`). The portal's connection
> test fails with "Model '…' not found" for any other name.

**For OpenAI:**
- Provider type: `llm-openai`
- Name: `OpenAI GPT-4o`
- Model: `gpt-4o`
- Credential storage: `database`
- API Key: your OpenAI API key

### 5.3 Register the ServiceNow Service Account

Navigate to **Service Accounts → New**.

- Provider type: `servicenow-basic`
- Name: `ServiceNow Production` (or `ServiceNow PDI` for dev)
- Instance URL: `https://your-instance.service-now.com`
- Credential storage: `database`
- Username: the integration user below (e.g. `praxova-integration`)
- Password: that user's password

Use a dedicated integration user, not your own or the `admin` login. The portal and the agent call
the REST API with Basic authentication, and ServiceNow can refuse an account there that signs in
fine in a browser (the Basic authentication restriction, the account's identity type, multi-factor sign-in,
SSO, or a pending password reset): the connection test then reports **Invalid credentials** (HTTP 401
`User is not authenticated`). Create it with a background script (**System Definition → Scripts - Background**, as an admin).
The form was not enough on a Brazil-release developer instance (2026-12-12): a user created with
**Internal Integration User** ticked got the read-only identity type **AI**, and ServiceNow refused
its Basic authentication with 401 despite the right password and roles; the identity type could
not be changed afterwards, so the user had to be recreated. Identity type **Machine** with **Web service access
only** works:

```js
var u = new GlideRecord('sys_user');
u.initialize();
u.setValue('user_name', 'praxova-integration');
u.setValue('first_name', 'Praxova');
u.setValue('last_name', 'Integration');
u.setValue('identity_type', 'machine');
u.setValue('web_service_access_only', true);
var id = u.insert();
// itil: incidents, work notes, user lookups. snc_basic_auth_api_access: allowed to use Basic
// auth where the Basic authentication restriction is enforced (Yokohama and later).
['itil', 'snc_basic_auth_api_access'].forEach(function (name) {
    var role = new GlideRecord('sys_user_role');
    if (!role.get('name', name)) { gs.info('role not found: ' + name); return; }
    var ur = new GlideRecord('sys_user_has_role');
    ur.initialize();
    ur.setValue('user', id);
    ur.setValue('role', role.getUniqueValue());
    ur.insert();
});
var c = new GlideRecord('sys_user');
if (c.get(id)) gs.info('identity_type=' + c.getValue('identity_type') + ', web_service_access_only=' + c.getValue('web_service_access_only'));
```

Expect `identity_type=machine, web_service_access_only=1`. Then open the user and **Set Password**.
A web-service-only account cannot sign in to the web UI; that is expected.

**Which account is used.** The portal's connection test and the agent both authenticate as the
username stored with the credentials (**Manage Credentials**), or, if none is stored, the
**Username** field of the service account. The service account dialog shows the result as
"Connects as *user*". When ServiceNow answers 401 or 403, the agent log names the account and
where its credentials came from:

```
Failed to poll ServiceNow: ServiceNow returned HTTP 401 for user 'praxova-integration' at
https://devNNNNN.service-now.com, credentials from the portal; username from stored credentials. ...
```

"credentials from environment variable fallback" means the agent could not fetch them from the
portal (check `PRAXOVA_API_KEY` and the agent's service-account assignment) and used
`SERVICENOW_USERNAME`/`SERVICENOW_PASSWORD` instead. After an auth failure the agent fetches the
credentials from the portal again (at most once a minute), so a fix made in the portal takes
effect without restarting the agent. Before 2026-12-19 the agent loaded them only at startup, so
restart it after changing them if it runs an older build.

Check it from the Docker host before entering it in the portal (curl prompts for the password;
expect `HTTP 200`):

```bash
docker exec -it praxova-admin-portal curl -s -u praxova-integration -w '\nHTTP %{http_code}\n' \
  'https://<instance>.service-now.com/api/now/table/sys_user?sysparm_limit=1&sysparm_fields=user_name'
```

### 5.4 Register the Active Directory Service Account

Navigate to **Service Accounts → New**.

- Provider type: `windows-ad`
- Name: `AD svc-praxova`
- Domain: `yourdomain.com`
- DC hostname: `dc01.yourdomain.com` (or IP)
- Port: `636`
- Use SSL: `true`
- Credential storage: `database`
- Username: `svc-praxova`
- Password: the password you set when creating the AD account

### 5.5 Create the Agent

Navigate to **Agents → New**.

- Name: `helpdesk-01` (must match `AGENT_NAME` in `docker-compose.yml`, which is hardcoded to `helpdesk-01`)
- Display name: `Helpdesk Agent`
- LLM provider: select the service account from 5.2
- ServiceNow connection: select the service account from 5.3
- Assignment group: the ServiceNow group Praxova should monitor (e.g., `Helpdesk`)

### 5.6 Create an API Key for the Agent

Navigate to **API Keys → New**.

- Name: `helpdesk-01`
- Role: `Agent`

The key may read only this agent's configuration and the service accounts assigned to it
(5.2 and 5.3). If you change the agent's accounts later, its keys follow automatically.

Copy the plaintext key — it is shown only once. Add it to `.env`:

```bash
PRAXOVA_API_KEY=prx_xxxxxxxxxxxxxxxxxxxxxxxx
```

---

## 6. Step 4 — Deploy the Tool Server

The tool server runs as a Windows Service on the domain-joined `tool01` server.

### 6.1 Install the Tool Server

Copy `build/artifacts/praxova-toolserver.zip` to the tool server and extract it:

```powershell
# From a machine with access to both the build artifacts and tool01
$dest = "C:\Program Files\Praxova\ToolServer"
New-Item -ItemType Directory -Force -Path $dest
Expand-Archive -Path "praxova-toolserver.zip" -DestinationPath $dest -Force
```

Install and start the Windows Service:

```powershell
cd "C:\Program Files\Praxova\ToolServer"

# Install as a Windows Service (HTTP 8080 until certificates are provisioned, then HTTPS 8443)
.\install-service.ps1

# Or install manually:
New-Service -Name "PraxovaToolServer" `
  -BinaryPathName "$dest\Praxova.ToolServer.exe" `
  -DisplayName "Praxova Tool Server" `
  -StartupType Automatic `
  -Description "Praxova Agent Framework — AD and file system operations"

Start-Service PraxovaToolServer
```

Verify it started:

```powershell
Get-Service PraxovaToolServer
# Status should be: Running

# Check the health endpoint (HTTP before cert provisioning)
Invoke-RestMethod -Uri "http://localhost:8080/api/v1/health"
```

### 6.2 Configure the Tool Server

Run `configure-toolserver.ps1` **on `tool01`**, in an elevated Windows PowerShell 5.1. It is in
`praxova-toolserver.zip` under `scripts\` (source: `tool-server/dotnet/scripts/configure-toolserver.ps1`).
The portal must be up and unsealed.

```powershell
cd "C:\Program Files\Praxova\ToolServer\scripts"
.\configure-toolserver.ps1 -PortalHost <docker-host-ip> -Credential (Get-Credential admin)
# Optional: -CaFingerprint <sha256-hex> pins the portal CA (otherwise trust on first use)
```

This script:
1. Fetches the Praxova CA from `http://<portal>:5000/api/pki/trust-bundle`, writes `certs\ca.pem` and
   trusts it in `LocalMachine\Root`; every later call goes to `https://<portal>:5001`
2. Logs in as the portal admin and registers the tool server (name = computer name, endpoint
   `https://<fqdn>:8443`). An existing registration with a different endpoint is deleted and re-created,
   which also deletes its capability mappings
3. Revokes the tool server's old API keys and creates a new tool-server API key
4. Has the portal CA issue the TLS certificate (the portal generates the key) and writes
   `certs\toolserver-cert.pem` / `toolserver-key.pem`
5. Exports the operation-token signing key to `certs\token-signing-key.json`
6. Writes `appsettings.json` (`ToolServer:Portal:Url/ToolServerId/ApiKey`, `ToolServer:DomainName`,
   `ToolServer:OperationToken:SelfUrl/TokenSigningKeyPath`)
7. Restricts the key, signing-key and `appsettings.json` ACLs to SYSTEM, Administrators and the service account
8. Restarts the service and requires HTTPS health on 8443, a heartbeat in the portal and a green
   **Test Connectivity**

It is idempotent; re-run it to rotate the certificate and API key (there is no automatic renewal).
In the lab, `infra/opentofu/docker-bootstrap` runs it on TOOL01 over SSH
(`null_resource.toolserver_configure`); see `docs/infra/PRAXOVA-WINDOWS-INFRA-RUNBOOK.md`.

Afterwards:

```powershell
Invoke-RestMethod -Uri "https://tool01.yourdomain.com:8443/api/v1/health"
# Expected: { "status": "healthy", ... }
```

If Test Connectivity fails, the portal container cannot reach `https://<fqdn>:8443/api/v1/health`:
it must resolve the tool server's FQDN (`extra_hosts` in `docker-compose.yml`, or DNS).
If `adConnected` is `false`, the tool server cannot reach the DC on port 636 — see the
AD connectivity troubleshooting section below. Until a capability mapping with an AD service
account exists, the tool server's AD credential fetch returns 404 (`NoAdMapping`).

### 6.3 Capability Mappings

The script registers the tool server (**Tool Servers** shows `tool01` with a recent heartbeat);
no manual registration or `appsettings.json` editing is needed. In the lab, docker-bootstrap's
`null_resource.portal_configure` also creates the mappings below (variable `toolserver_capabilities`).

Otherwise navigate to **Capability Mappings** and create mappings:

| Capability | Tool Server | Service Account |
|------------|-------------|-----------------|
| `ad-password-reset` | tool01 | AD svc-praxova |
| `ad-group-add` | tool01 | AD svc-praxova |
| `ad-group-remove` | tool01 | AD svc-praxova |
| `ntfs-permission-grant` | tool01 | AD svc-praxova |
| `ntfs-permission-revoke` | tool01 | AD svc-praxova |

Map only capabilities the portal defines and the tool server's `CapabilityEndpointMap` routes
(`ad-account-unlock` is routed by the tool server but not defined in the portal).

---

## 7. Step 5 — Connect the Agent

Recreate the agent (and the `llm` container, which also receives `PRAXOVA_API_KEY`) to pick up the API key created in section 5.6. `docker compose restart` is not enough: it keeps the container's old environment; `up -d` re-reads `.env` and recreates the containers whose settings changed:

```bash
docker compose up -d agent-helpdesk-01 llm
```

(In the lab, docker-bootstrap's `bootstrap.sh` creates the key, writes it to `/opt/praxova/.env` and does this step. Later `make deploy` runs keep that host key instead of the one in your workstation `.env`.)

Watch the agent startup:

```bash
docker compose logs -f agent-helpdesk-01
```

Expected output:

```
Praxova Agent Framework starting...
  Admin Portal: https://admin-portal:5001
  Agent Name:   helpdesk-01
Waiting for Admin Portal at http://admin-portal:5000...
Admin Portal is healthy.
Fetching portal CA trust bundle...
  Portal CA trusted (combined bundle at /tmp/combined-ca-bundle.pem)
Starting helpdesk agent...
Loading agent configuration from https://admin-portal:5001/...
Agent 'helpdesk-01' starting main loop...
```

> **Note on SSL trust:** The agent fetches the portal CA over the HTTP bootstrap port (5000;
> `/api/pki/trust-bundle` is exempt from the HTTPS redirect) and builds a combined bundle. If the
> line says `WARNING: Could not fetch trust bundle`, the portal is not reachable on port 5000 or is
> still sealed; check the portal logs. The log also prints Poll Interval, Heartbeat and Log Level lines.

---

## 8. Step 6 — Verify End-to-End

### 8.1 Load the Default Workflows

The default dispatcher workflow and sub-workflows are seeded automatically on first run.
Verify they loaded in the portal under **Workflows**.

You should see:
- `it-dispatch` — main dispatcher
- `pw-reset-sub` — password reset sub-workflow
- `group-membership-sub` — group membership sub-workflow
- `file-permissions-sub` — file permissions sub-workflow
- `software-install-sub` — software install sub-workflow

### 8.2 Create a Test Ticket in ServiceNow

Create an incident in your ServiceNow instance assigned to the monitored assignment group:

```
Short description: Please reset my password
Description: I've been locked out of my account. My username is jdoe.
```

Wait up to 60 seconds (one poll interval). Watch the agent logs:

```bash
docker compose logs -f agent-helpdesk-01
```

You should see the ticket classified, routed to the password-reset sub-workflow,
and either resolved (if AD delegation is correct) or escalated with a clear error.

For a repeatable check of every workflow (20 fixed cases against lab AD fixtures, with a
`verify` report per case), use the seed tickets: `env-setup/seed-tickets/README.md`.

### 8.3 Check the Audit Log

In the portal, navigate to **Audit Log** to see the full record of what the agent did.

### 8.4 Verify the Approval Queue

Create a ticket type that triggers a Human Approval step (default: any group membership change).
Verify the approval request appears in the portal under **Approvals**.

Approve it and confirm the agent processes the approved action within one poll cycle.

---

## 9. Upgrading

### Container Stack

```bash
# Pull or build new images
docker compose pull   # if using a registry
# or
docker compose build  # if building from source

# Restart with new images (portal handles DB migrations automatically)
docker compose up -d

# Verify
docker compose logs -f admin-portal   # watch for "Now listening on"
curl -s http://localhost:5000/api/health/ | jq
```

No data loss — the `admin-data` volume persists the database, certificates, and encryption keys
across restarts and image updates.

### Tool Server

```powershell
# Stop the service, extract new build, start
Stop-Service PraxovaToolServer
Expand-Archive -Path "praxova-toolserver.zip" `
  -DestinationPath "C:\Program Files\Praxova\ToolServer" -Force
Start-Service PraxovaToolServer

# Existing TLS certificates and service configuration are preserved
# (the zip does not include the certs\ subdirectory)
```

If the upgrade changes the tool server API contract, re-run the capability mapping
verification in the portal after the upgrade.

**Protected accounts (ADR-021).** The tool server refuses to change service and privileged accounts
by directory attributes (`adminCount`, `servicePrincipalName`, privileged group membership) whatever
its configuration, and also by `ToolServer:ProtectedAccountPatterns` (default `admin*`, `*admin`, `adm-*`, `adm_*`, `adm.*`, `svc-*`, `svc_*`, `sa-*`, `sa_*`, `krbtgt*`, `*$`), `ToolServer:ProtectedOus` (default `OU=ServiceAccounts`,
`OU=Domain Controllers`) and the optional allow-list `ToolServer:AllowedUserOus`. If you keep an
`appsettings.json` from before this change, add those three keys; set `AllowedUserOus` to the OUs of
the users Praxova should manage. The service account must be able to read `tokenGroups` on those
users (Authenticated Users can by default); if it cannot, every change is refused with 403. Privileged
groups without a well-known SID (for example `DnsAdmins`, or your own helpdesk or GPO-admin groups)
must be named in `ToolServer:ProtectedGroups`.

**Workflow upgrade (ADR-021).** On start the portal upgrades the `group-membership-sub` and
`file-permissions-sub` workflows (and their `customer-` copies) to 2.0.0 if they are still the 1.0.0
seed: add/remove routing, the requested read/write level, and an always-human action approval. A
copy you edited is left alone and the portal logs a warning naming it; rebuild it from the built-in.

---

## 10. Known Limitations

These are known issues in the current release. See `docs/TECHNICAL_DEBT.md` for full details.

**TD-007 — Default admin credentials (HIGH)**  
The portal ships with `admin` / `admin` credentials. Active Directory authentication is not
yet implemented. For production deployments, change the default password immediately and
restrict network access to the portal to trusted admin machines only.

**TD-004 — Failed workflows silently resolve tickets (MEDIUM)**  
If a sub-workflow fails and the dispatcher has no `outcome == 'failed'` transition, the ticket
may be incorrectly marked resolved. Monitor the Audit Log for unexpected resolutions.

**TD-008 — Ollama traffic is unencrypted (MEDIUM) — resolved: Ollama was replaced by llama.cpp over TLS and `llm-ollama` removed (see `docs/rebrand/REDEPLOY-AFTER-RENAME.md` §7)**  
Resolved by switching to the llama.cpp server (native TLS, port 8443). Cloud providers use HTTPS.

---

## Troubleshooting

### Portal won't start / stays sealed

Check `PRAXOVA_UNSEAL_PASSPHRASE` is set in `.env` and matches the value used when the
database was first created. If you've lost the passphrase and the data is not critical,
do a full reset:

```bash
docker compose down
docker volume rm praxova-admin-data praxova-admin-logs
docker compose up -d
```

This destroys all configuration and generated certificates. You will need to redo Steps 3–5.

### Agent can't connect to portal

```bash
# Check portal is healthy
curl -s http://localhost:5000/api/health/ | jq

# Check the agent has an API key
docker compose exec agent-helpdesk-01 printenv PRAXOVA_API_KEY

# Check agent logs for specific error
docker compose logs --tail=50 agent-helpdesk-01
```

### Tool server reports `adConnected: false`

```powershell
# On tool01 — test LDAPS connectivity to the DC
Test-NetConnection -ComputerName dc01.yourdomain.com -Port 636

# Test LDAPS bind with service account credentials
$cred = Get-Credential svc-praxova
$ldap = [System.DirectoryServices.DirectoryEntry]::new(
    "LDAP://dc01.yourdomain.com:636",
    $cred.UserName,
    $cred.GetNetworkCredential().Password
)
$ldap.name  # Should return the domain name if successful
```

If the bind fails with a certificate error, the DC's LDAPS certificate is not trusted by
the tool server. Install the issuing CA certificate into `LocalMachine\Root`.

### Password reset fails (AD permissions)

The tool server reaches the DC but `SetPassword()` is rejected. This is a delegation issue —
`svc-praxova` does not have the `Reset Password` extended right on the target OU.

```powershell
# On the DC — check the current delegated permissions for svc-praxova
# Use Active Directory Users and Computers → View → Advanced Features
# → Navigate to the target OU → Properties → Security tab
# Look for svc-praxova with "Reset Password" and "Write pwdLastSet" permissions
```

If they are missing, re-run the Delegate Control wizard on the target OUs (see Section 1).

### ServiceNow tickets not being picked up

- Confirm the `SERVICENOW_PASSWORD` in `.env` is correct
- Confirm the assignment group name exactly matches what's in ServiceNow (case-sensitive)
- Check agent logs for poll errors: `docker compose logs -f agent-helpdesk-01`
- Verify the ServiceNow service account has read/write access to the `incident` table
