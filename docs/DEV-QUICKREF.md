# Praxova Agent Framework — Dev Quick Reference

> Build, deploy, and test cheat sheet for the Praxova stack.
> Last updated: 2026-02-27

---

## Infrastructure

| Host | IP | OS | Role |
|------|----|----|------|
| dev workstation | 10.0.0.10 | Ubuntu 22.04 | Development, Docker host, builds containers |
| dc01 | 10.0.0.200 | Windows Server 2022 | Domain controller (montanifarms.com) |
| tool01 | 10.0.0.201 | Windows Server 2022 | Tool server (domain-joined, runs PraxovaToolServer service) |
| build01 | 10.0.0.12 | Windows Server 2022 | .NET build VM (SDK + WiX installed) |

**Docker containers** (on dev workstation):

| Container | Ports | Image |
|-----------|-------|-------|
| praxova-admin-portal | 5000 (HTTP), 5001 (HTTPS) | praxova-admin:latest |
| praxova-agent-helpdesk-01 | — | praxova-agent:latest |
| praxova-llm | 8443 (HTTPS) | praxova-llm:latest |

**ServiceNow PDI**: https://dev341394.service-now.com

**Horizon**
Connection broker horizon-cs01.montanifarms.com  10.0.0.204
Horizon tool svr  horizon-tool01.montanifarms.com 10.0.0.203
esxi  esxi01.montanifarms.com 10.0.0.30



---

## 1. Build Everything

### Containers (Admin Portal + Agent)

```bash
cd /home/alton/projects/praxova-agent-framework

# Build images and save as tarballs in build/artifacts/
scripts/build-containers.sh

# Skip LLM server build (large CUDA build, rarely changes)
scripts/build-containers.sh --skip-llm
```

Outputs:
- `build/artifacts/praxova-admin-<tag>.tar`
- `build/artifacts/praxova-agent-<tag>.tar`
- `build/artifacts/praxova-llm-<tag>.tar` (unless skipped)

### Tool Server (.NET, built on Windows)

```bash
# Syncs source to build01, compiles self-contained win-x64, pulls zip back
scripts/build-toolserver.sh

# With MSI installer
scripts/build-toolserver.sh --msi
```

Output: `build/artifacts/praxova-toolserver.zip`

### Quick Local Rebuild (no tarballs, just images)

```bash
docker compose build                  # Rebuild portal + agent images
docker compose build admin-portal     # Portal only
docker compose build agent-helpdesk-01  # Agent only
```

---

## 2. Deploy

### Containers (Local Docker)

```bash
cd /home/alton/projects/praxova-agent-framework

# Start/restart the helpdesk stack (uses locally built images)
docker compose up -d

# Start the helpdesk + cert-discovery stack (requires sibling repo
# at ../../projects/praxova-cert-toolserver — clone that first)
docker compose --profile cert up -d

# Or rebuild + start in one shot
docker compose up -d --build

# Restart just the agent (picks up new portal config, .env changes)
docker restart praxova-agent-helpdesk-01

# Stop everything (helpdesk + cert services if started)
docker compose down

# Nuke volumes too (full reset — see "Nuke and Re-Seed" below)
docker compose down -v
```

**About the `cert` profile:** the cert-discovery services
(`cert-tool-server`, `cert-agent-01`) live behind a Docker Compose profile
so a fresh clone of this repo alone — without the sibling
`praxova-cert-toolserver` repo — can `docker compose up -d` without
build errors. Pass `--profile cert` to opt in. `cert-agent-01` needs its own
agent API key (create one for agent `cert-agent-01` in the portal) in
`PRAXOVA_CERT_AGENT_API_KEY`; it no longer borrows helpdesk-01's `PRAXOVA_API_KEY`.

### Containers (Remote Docker Host)

```bash
# Deploy tarballs to a remote host via SSH
scripts/deploy-containers.sh deploy@10.0.0.10 v1.0.0

# Skip LLM server (already deployed)
scripts/deploy-containers.sh --skip-llm deploy@10.0.0.10 v1.0.0

# Custom .env file
scripts/deploy-containers.sh deploy@10.0.0.10 v1.0.0 /path/to/.env
```

### Tool Server (to tool01)

Manual deployment — stop the service, extract the zip, start:

```powershell
# From a machine with SMB access to tool01
# 1. Stop the service
Invoke-Command -ComputerName tool01 -ScriptBlock { Stop-Service PraxovaToolServer }

# 2. Extract new build (from dev workstation or build01)
$dest = "\\tool01\C$\Program Files\Praxova\ToolServer"
Expand-Archive -Path build/artifacts/praxova-toolserver.zip -DestinationPath $dest -Force

# 3. Start the service
Invoke-Command -ComputerName tool01 -ScriptBlock { Start-Service PraxovaToolServer }

# 4. Verify
Invoke-RestMethod -Uri "http://tool01:8080/api/v1/health"
```

Or from the dev workstation (scp + ssh):

```bash
# Copy zip to tool01
scp build/artifacts/praxova-toolserver.zip Administrator@tool01:C:/temp/

# SSH in and deploy
ssh Administrator@tool01
# Then in PowerShell:
Stop-Service PraxovaToolServer
Expand-Archive -Path C:\temp\praxova-toolserver.zip -DestinationPath "C:\Program Files\Praxova\ToolServer" -Force
Start-Service PraxovaToolServer
```

---

## 3. Tool Server Configuration (registration + TLS)

The admin portal runs an internal PKI. Portal and agent certs are auto-generated.
The tool server is registered and gets its cert from `configure-toolserver.ps1`,
run **on tool01** (elevated Windows PowerShell 5.1; source
`tool-server/dotnet/scripts/`, also in the zip under `scripts\`):

```powershell
.\configure-toolserver.ps1 -PortalHost 10.0.0.10 -Credential (Get-Credential admin)
```

This script:
1. Fetches the CA from `http://<portal>:5000/api/pki/trust-bundle` (optional `-CaFingerprint` pin) and trusts it
2. Logs in to `https://<portal>:5001` and registers the tool server (`https://<fqdn>:8443`)
3. Revokes old tool-server API keys and creates a new one
4. Calls `POST /api/pki/certificates/issue` (portal generates the key) and writes `certs\`
5. Exports the operation-token signing key, writes `appsettings.json` (portal URL, tool server id, API key, domain, SelfUrl)
6. Restricts ACLs, restarts PraxovaToolServer, requires HTTPS health, a portal heartbeat and a green Test Connectivity

No manual portal registration or `appsettings.json` editing. In the lab,
`infra/opentofu/docker-bootstrap` (`null_resource.toolserver_configure`) runs it over SSH.

---

## 4. API Key Setup

The agent authenticates to the portal using an API key. Without it, heartbeats, credential fetches, and approval polling all return 401.

1. Log into portal UI: `https://10.0.0.10:5001`
2. Navigate to **API Keys** page
3. Create a new key:
   - Name: `helpdesk-01`
   - Role: `Agent`
4. Copy the plaintext key (shown only once)
5. Add to `.env`:
   ```
   PRAXOVA_API_KEY=prx_xxxxxxxxxxxxxxxx
   ```
6. Restart the agent:
   ```bash
   docker restart praxova-agent-helpdesk-01
   ```

---

## 5. Environment File (.env)

Location: `/home/alton/projects/praxova-agent-framework/.env`

The canonical template is [`.env.example`](../.env.example) at the repo root —
copy it and edit the two REQUIRED placeholders:

```bash
cp .env.example .env
chmod 600 .env
$EDITOR .env                # set PRAXOVA_API_KEY and SERVICENOW_PASSWORD
```

`PRAXOVA_API_KEY` comes from the portal UI (Settings → API Keys → Create →
Agent role) — see Section 4. `SERVICENOW_PASSWORD` is the password for the
PDI account whose username is configured in the portal UI.

`PRAXOVA_UNSEAL_PASSPHRASE` is **required** (generate it with `openssl rand -base64 32`; without it the portal
starts sealed). Optional variables (recovery key, AD bind password, cert tool API key) are documented as
comments in `.env.example`.

---

## 6. LLM Server (llama.cpp)

The LLM server runs llama.cpp with native TLS. It auto-provisions a certificate
from the portal PKI on first startup.

```bash
# Place your GGUF model file in the llm-models volume
docker volume inspect praxova-llm-models   # Find mount point
# Copy model into the volume (e.g., from a download):
sudo cp llama-3.1-8b-instruct.Q4_K_M.gguf \
    /var/lib/docker/volumes/praxova-llm-models/_data/model.gguf

# Check LLM server logs
docker compose logs -f llm

# Health check (uses self-signed cert from portal CA)
docker compose exec -T llm curl -sk https://localhost:8443/health
```

> The LLM server image includes a full CUDA build of llama.cpp. First build takes
> 10-15 minutes. Subsequent builds use Docker layer cache.

---

## 7. Verify / Health Checks

```bash
# ── Portal ────────────────────────────────────────────────
curl -s http://localhost:5000/api/health/ | jq           # HTTP
curl -sk https://localhost:5001/api/health/ | jq         # HTTPS

# ── Portal API (authenticated) ───────────────────────────
# Get a JWT first:
TOKEN=$(curl -sk https://localhost:5001/api/auth/login \
  -H 'Content-Type: application/json' \
  -d '{"username":"admin","password":"YOUR_PASSWORD"}' | jq -r .token)

curl -sk https://localhost:5001/api/agents \
  -H "Authorization: Bearer $TOKEN" | jq

# ── Agent config export (agent's own key or Admin token) ─
curl -sk https://localhost:5001/api/agents/by-name/helpdesk-01/export \
  -H "X-API-Key: $PRAXOVA_API_KEY" | jq

# ── Tool server ──────────────────────────────────────────
curl -s http://tool01:8080/api/v1/health | jq            # HTTP
curl -sk https://tool01:8443/api/v1/health | jq          # HTTPS (after cert provisioning)

# ── LLM Server ────────────────────────────────────────────
docker compose exec -T llm curl -sk https://localhost:8443/health | jq

# ── ServiceNow ───────────────────────────────────────────
curl -s -u admin:$SERVICENOW_PASSWORD \
  'https://dev341394.service-now.com/api/now/table/incident?sysparm_limit=1' | jq '.result | length'

# ── Container status ─────────────────────────────────────
docker compose ps
docker compose logs -f admin-portal       # Portal logs
docker compose logs -f agent-helpdesk-01  # Agent logs
docker compose logs -f llm               # LLM server logs
```

Running on Proxmox
Check agent logs
ssh packer@10.0.0.51 "cd /opt/praxova && docker compose logs -f agent-helpdesk-01"
---

## 8. Test Tickets

Fixed regression tickets against lab AD fixtures; details in `env-setup/seed-tickets/README.md`.
Passwords are prompted for. First reset the fixtures on DC01 (`Reset-SeedFixtures.ps1 -Domain montanifarms.com`).

```bash
make seed-tickets SNOW_INSTANCE=https://<instance>.service-now.com SNOW_GROUP="<assignment group>" \
     SHARE_HOST=dc01.montanifarms.com          # create the 20 cases (CASES=a,b for some)
make seed-verify PORTAL_CA=/tmp/praxova-ca.pem PORTAL_USER=<viewer>   # PASS/FAIL/KNOWN/PENDING per case
make seed-cleanup                               # cancel only that run's tickets
```

---

## 9. Running Tests

```bash
# Python agent tests
cd /home/alton/projects/praxova-agent-framework/agent
source ../.venv/bin/activate
pytest                         # All tests
pytest -v                      # Verbose
pytest tests/unit/ -v          # Unit tests only

# .NET admin portal
cd /home/alton/projects/praxova-agent-framework/admin/dotnet
dotnet test

# .NET tool server
cd /home/alton/projects/praxova-agent-framework/tool-server/dotnet
dotnet test

# LLM integration tests
cd /home/alton/projects/praxova-agent-framework/agent
python scripts/test_llm_integration.py
```

---

## 10. Full Deploy Sequence (From Scratch)

When everything needs to go out together:

```bash
cd /home/alton/projects/praxova-agent-framework

# 1. Build containers (make sure to record the <TAG>)
scripts/build-containers.sh

# 2. Build tool server
scripts/build-toolserver.sh

# 3.a Deploy containers (local)
docker compose down
docker compose up -d

# 3.b Deploy containers (remote)
# 2. Deploy to VM 110 (use whatever tag the build outputs)
./scripts/deploy-containers.sh packer@10.0.0.51 <TAG>

# 4. Wait for portal to be healthy
docker compose logs -f admin-portal  # Watch for "Application started"

# 5. Deploy tool server to tool01 (see section 2)

# 6. Provision tool server TLS cert (see section 3)
#    (from a Windows machine)

# 7. Generate API key in portal UI → add to .env (see section 4)

# 8. Copy GGUF model into LLM volume (first time only)
#    See section 6 for details on placing the model file

# 9. Restart agent to pick up API key
docker restart praxova-agent-helpdesk-01

# 10. Verify
docker compose ps
docker compose logs -f agent-helpdesk-01
```

---

## 11. Nuke and Re-Seed

Full reset — wipes the portal database, encryption keys, PKI, and all config:

```bash
docker compose down
docker volume rm praxova-admin-data    # Wipes DB, certs, seal keys
docker compose up -d --build

# Watch portal initialize fresh:
docker compose logs -f admin-portal
```

You should see:
```
Default admin user created — password change required on first login
Secrets store initialized and unsealed via PRAXOVA_UNSEAL_PASSPHRASE
Generated new JWT signing key and stored encrypted in database
Internal PKI initialized — CA generated and stored encrypted
Admin portal TLS certificate issued
```

After reset you must (in the lab, `infra/opentofu/docker-bootstrap` does all of this: change
`deployment_tag` and `tofu apply` there):
- Change the default admin password (admin/admin): `null_resource.portal_admin_password`, or at first login
- Re-create service accounts (ServiceNow, LLM, AD) and assign them to the agent: `null_resource.portal_configure`, or the portal UI
- Re-create tool server registrations + capability mappings: `null_resource.toolserver_configure` + `portal_configure`
- Re-generate the agent API key (old one is gone): `null_resource.docker_bootstrap`
- Re-provision tool server TLS cert (old CA is gone): `null_resource.toolserver_configure`

> LLM models persist in a separate volume (`praxova-llm-models`) — not affected by reset.
> LLM server certs (`praxova-llm-certs`) will be re-provisioned automatically on next startup.

---

## 12. Git

```bash
cd /home/alton/projects/praxova-agent-framework
git status
git log --oneline -10
git add .
git commit -m "description"
```

---

## Appendix: Port Map

| Service | HTTP | HTTPS | Notes |
|---------|------|-------|-------|
| Admin Portal | 5000 | 5001 | Blazor UI + REST API |
| Tool Server | 8080 | 8443 | AD/file operations (on tool01) |
| LLM Server | — | 8443 | llama.cpp with native TLS |
| ServiceNow PDI | — | 443 | External SaaS |

## Appendix: Trust Chain

All internal TLS uses certs from the portal's internal PKI (RSA 4096 CA, 90-day leaf certs).

| Connection | Trust Mechanism |
|---|---|
| Agent → Portal (HTTPS) | Entrypoint fetches CA via HTTP (`GET /api/pki/trust-bundle`), sets `SSL_CERT_FILE` before agent starts. **Note:** shared volume workaround still active in docker-compose.yml pending portal redirect fix — see infra runbook. |
| Agent → LLM Server (HTTPS) | Same CA — trusted from bootstrap fetch. LLM server also bootstraps CA trust + provisions its own cert from portal PKI. |
| Agent → Tool Server (HTTPS) | Same CA — trusted from bootstrap fetch |
| Portal → Portal (self-calls) | Custom X509Chain validation against own CA in Program.cs |
| Portal → Tool Server (health checks) | OS trust store (`update-ca-certificates` in container entrypoint) |
| External (browser, curl) | Must add `-k` / skip verification, or import CA manually |
