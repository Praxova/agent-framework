# VMware Hand-Build Demo Runbook

> **Purpose:** Take you from "fresh vCenter login" to "demo-ready Praxova
> stack" without referring to other docs. The runbook is the source of truth
> for demo day; everything else (ADRs, ARCHITECTURE.md, ROADMAP.md) is
> reference material.
>
> **Audience:** You, or a colleague stepping in if you can't run the demo.
>
> **Time estimate:** 90–120 minutes wall-clock (most of which is unattended
> waits on apt, the LLM model download, and the first container build).

---

## How to use this runbook

Read sections **1 (Pre-flight)** and **2 (Decision points)** before you
start. Then execute Phases 1–6 in order. Phases 7 (day-of) and 8 (talking
points) are reference material for demo day itself; section 9 ("If things
break") is your emergency procedure.

Each phase opens with a one-line **goal** and ends with a **verify** step.
Don't skip the verify steps — they catch the failure mode before it
compounds two phases later.

---

## 1. Pre-flight checklist

You need *all of these* in hand before starting. If anything is missing,
stop and resolve it first.

| Need | Why | How to confirm |
|---|---|---|
| vCenter login with permission to create VMs | Phase 1 | Log in to the vCenter web client, confirm "New VM" is not greyed out |
| Network details for the demo VM (IP, gateway, netmask, DNS) | Phase 2 | Decision point 3 below |
| ServiceNow PDI URL + admin password | Phase 5/6 | Try `curl -u admin:<ADMIN_PASSWORD> https://<pdi>.service-now.com/api/now/table/incident?sysparm_limit=1` from your laptop |
| Ubuntu 24.04 LTS Server ISO uploaded to a vCenter datastore | Phase 1 | Browse datastores in vCenter; ubuntu-24.04.x-live-server-amd64.iso visible |
| LLM provider key (OpenAI, Anthropic) — *only if Decision 1 = external* | Phase 5 | Test the key against the provider's API |
| Network reachability to TOOL01 (10.0.0.201) — *only if Decision 2 = high-fidelity* | Phase 5 | `ping 10.0.0.201` from a host on the demo VM's planned subnet |
| The Praxova repo URL and a clone-capable credential (SSH key or HTTPS PAT) | Phase 4 | `git ls-remote <repo-url> HEAD` succeeds |
| ~120 GB free on a vCenter datastore | Phase 1 | 100 GB thin-provisioned demo disk + headroom |

**Total estimated time:** 90–120 min (40–50 min hands-on, the rest unattended waits).

---

## 2. Decision points

Three decisions. Make them now — most of the runbook depends on them.

### Decision 1 — LLM provider

| Pick | When |
|---|---|
| **llama.cpp (on-VM, default)** | You have time, you want a fully self-contained demo, and the demo VM has 16 GB RAM (it does — see sizing). First-startup downloads a ~4.6 GB GGUF model. Classification on CPU takes ~3–8 seconds per ticket. |
| **External (OpenAI / Anthropic)** | You want classification to feel snappy (sub-second), or the demo network has constrained bandwidth and you'd rather not transfer 4.6 GB. The portal swaps providers via a ServiceAccount config change; no code changes. Pick this for any high-stakes demo. |

**Recommendation:** External for any client demo. On-VM for an offline rehearsal where you want to prove "no data leaves the box."

### Decision 2 — Tool server

| Pick | When |
|---|---|
| **TOOL01 (high fidelity)** | The demo VM can reach `10.0.0.201` on TCP/8443. You're either demoing from your own vCenter, or the client's network has been bridged to your lab. This shows live AD password resets against `montanifarms.com`. |
| **Classification + workflow only (no tool server)** | Network can't reach TOOL01, OR you want to keep the demo strictly about Praxova's classification + approval gate behavior. ToolCall steps will fail; the workflow returns through the rejection branch. Still a great demo because the differentiator is the classify → approval → audit flow, not the AD operation itself. |

**Recommendation:** TOOL01 if reachable. If you don't know yet, plan for *neither* — point the demo at TOOL01 in Phase 5 and gracefully fall back to "classification only" by disabling the AD capability mappings if the connection test fails. Both options are documented below.

### Decision 3 — DNS or IP for the demo URL

| Pick | When |
|---|---|
| **DNS (recommended if available)** | The vCenter has a managed internal DNS where you can register `praxova-demo.<vcenter-domain>` against the demo VM's reserved IP. Browsers handle this cleanly; the cert SANs work; no IP-in-URL ugliness during the demo. |
| **IP address** | No managed DNS, or you're in a network where you can't add records. You'll distribute `https://<vm-ip>:5001` to attendees and accept the IP-in-URL tradeoff. The portal cert's SAN list includes the host IP — Phase 4 will confirm this. |

**Recommendation:** DNS if you can. If you're at the client's vCenter and they offer to add a DNS record for you, take it.

---

## 3. Phase 1 — Provision the VM (vCenter UI)

**Goal:** Empty Ubuntu 24.04 VM running on vCenter, with the installer ISO mounted, ready to boot.

### Sizing

| Resource | Value |
|---|---|
| vCPU | 8 |
| Memory | 16 GB |
| Hard disk | 100 GB, **thin provisioned** |
| NIC | VMXNET3, 1 |
| Boot firmware | EFI |
| ISO | Ubuntu 24.04 LTS Server (`ubuntu-24.04.x-live-server-amd64.iso`) |

The sizing is intentionally larger than the eventual OVA recommendation
because we're running llama.cpp on CPU. Classification needs RAM headroom
to load the 8 GB model and breathing room for the rest of the stack.

### Steps in vCenter

1. Right-click the target cluster/host → **New Virtual Machine** → **Create a new virtual machine**.
2. **Name and folder:** `praxova-demo` (or whatever fits your naming scheme); pick a folder.
3. **Compute resource:** the cluster you decided on.
4. **Storage:** the datastore you confirmed has ~120 GB free. **Storage Policy:** default. **Disk Format:** Thin Provision.
5. **Compatibility:** ESXi 7.0 U2 or later (whatever the cluster supports).
6. **Guest OS:**
   - Family: Linux
   - Version: Ubuntu Linux (64-bit)
7. **Customize hardware** — change these from the defaults:
   - **CPU:** 8 (any cores-per-socket layout is fine for a demo)
   - **Memory:** 16 GB
   - **New Hard disk:** 100 GB, Thin provision
   - **New Network:** the port group on the demo VLAN (the one you collected DNS/gateway info for in pre-flight)
   - **New CD/DVD Drive:** Datastore ISO File → browse to your uploaded `ubuntu-24.04.x-live-server-amd64.iso` → check **Connect at Power On**
   - **VM Options → Boot Options:** Firmware = EFI (or BIOS — both work, EFI is the modern default)
8. **Review and Finish.**

### Verify

- VM shows up in inventory as **Powered Off**.
- Hardware summary matches: 8 vCPU, 16 GB RAM, 100 GB thin disk, VMXNET3, ISO connected.
- Power on the VM and immediately open the web console — you should see the GRUB boot menu within ~20 seconds.

---

## 4. Phase 2 — Install Ubuntu

**Goal:** Functional Ubuntu 24.04 server with static IP, OpenSSH, and a sudo user.

This is the standard Subiquity installer walkthrough. Do not use autoinstall —
hand-walking the installer is faster than building cloud-init data for a
one-off demo VM.

### Boot

1. With the ISO connected, power on the VM.
2. Choose **Try or Install Ubuntu Server** at the GRUB menu. Wait for the
   live system to load (~30–60 seconds on slow datastores).

### Installer steps (in order)

1. **Language:** English (or your locale) → Done.
2. **Installer update available** — accept update if shown.
3. **Keyboard:** match your keyboard, or accept default.
4. **Type of install:** **Ubuntu Server** (not minimized).
5. **Network connections:**
   - The VMXNET3 interface should appear (e.g., `ens192`).
   - Select it → **Edit IPv4** → **Manual** and enter:
     - Subnet: `10.0.0.0/24` (substitute your demo subnet)
     - Address: `10.0.0.50` (substitute your reserved IP — the one your DHCP/DNS admin gave you)
     - Gateway: `10.0.0.1` (substitute)
     - Name servers: comma-separated (e.g., `10.0.0.200,1.1.1.1`)
     - Search domains: e.g., `montanifarms.com` if applicable
   - Save.
   - Confirm the interface shows **static / Up** before continuing.
6. **Proxy:** leave blank unless your demo network requires one.
7. **Mirror:** accept the default `http://us.archive.ubuntu.com/ubuntu`. Wait for the mirror test to pass.
8. **Storage configuration:** **Use an entire disk**, **Set up this disk as an LVM group** (default), no encryption. Confirm the layout.
9. **Profile setup:**
   - Your name: `Praxova Demo`
   - Your server's name: `praxova-demo`
   - Pick a username: `praxova` (or your preference — remember it for SSH)
   - Pick a strong password.
10. **Upgrade to Ubuntu Pro:** Skip (Skip for now).
11. **SSH setup:** **Install OpenSSH server**, do not import keys yet.
12. **Featured server snaps:** select nothing.
13. **Install** — wait for completion (~5–10 minutes).
14. When prompted, **Reboot Now**. Disconnect the ISO from the VM (vCenter → VM → Edit Settings → CD/DVD → Disconnect, before the VM finishes shutdown — otherwise it boots back into the installer).

### Verify

```bash
# From your laptop
ssh praxova@10.0.0.50

# Once in:
cat /etc/os-release             # Expect VERSION_ID="24.04"
ip -4 addr show                 # Expect static IP
sudo systemctl status ssh       # Expect active (running)
```

If the IP is wrong or DNS is broken, fix it now (`sudo nano /etc/netplan/00-installer-config.yaml`, then `sudo netplan apply`) — chasing DHCP weirdness later is painful.

---

## 5. Phase 3 — Run setup-demo-vm.sh

**Goal:** Demo VM has Docker, Compose, UFW configured, and your user is in the `docker` group.

This phase replaces the manual "install Docker, configure firewall, set timezone" routine with a single script that does it consistently every time.

### What the script does

1. Verifies the OS is Ubuntu 24.04 (aborts otherwise).
2. `apt update && apt upgrade -y`.
3. Installs base packages: `git`, `curl`, `jq`, `openssh-server`, `ca-certificates`, `htop`, `unzip`, `ufw`.
4. Installs Docker Engine via the official `get.docker.com` script.
5. Verifies the `docker compose` plugin (installs `docker-compose-plugin` if missing).
6. Adds your sudo user to the `docker` group.
7. Configures UFW: deny inbound by default; allow 22/tcp (SSH) and 5001/tcp (portal HTTPS). Port 5000 (portal HTTP) is **not** opened externally by default — it serves the unauthenticated CA bootstrap and shouldn't be reachable from outside the Docker network.
8. Sets timezone to `America/New_York` (override with `TIMEZONE=...`).

It's idempotent — re-running won't break anything. It uses `set -euo pipefail` and aborts loudly on any failure.

### Run it

```bash
# On the demo VM, from your home directory:
cd ~
git clone <repo-url> praxova-agent-framework
cd praxova-agent-framework
sudo ./packaging/demo/setup-demo-vm.sh
```

If you want to open port 5000 externally (e.g., for `curl http://<vm-ip>:5000/api/health/` from your laptop during diagnosis), pass `ALLOW_PORTAL_HTTP=true`:

```bash
sudo ALLOW_PORTAL_HTTP=true ./packaging/demo/setup-demo-vm.sh
```

For a non-default timezone:

```bash
sudo TIMEZONE=Europe/London ./packaging/demo/setup-demo-vm.sh
```

### Verify

After the script finishes successfully:

```bash
# Log out and back in so the docker group takes effect:
exit
ssh praxova@10.0.0.50

# Now verify without sudo:
docker --version
docker compose version
docker run --rm hello-world
ufw status verbose                 # Expect 22/tcp + 5001/tcp allowed
timedatectl show --property=Timezone --value
```

If `docker run hello-world` works without `sudo`, you're done with Phase 3.

---

## 6. Phase 4 — Deploy the stack

**Goal:** Portal, agent, and LLM containers built, started, and reporting healthy. No portal configuration yet — that's Phase 5.

### A. Configure environment

```bash
cd ~/praxova-agent-framework
cp .env.example .env
chmod 600 .env
```

Open `.env` in your editor. You're filling in two values for now:

| Variable | What to put |
|---|---|
| `PRAXOVA_API_KEY` | **Leave the placeholder for now** — you'll generate this in Phase 5 and come back to fill it in. |
| `SERVICENOW_PASSWORD` | The password for the `admin` user on your ServiceNow PDI. |

Also set `PRAXOVA_UNSEAL_PASSPHRASE` (required; there is no default; generate one with `openssl rand -base64 32`). Everything else can stay as-is.

### B. Build the images on the VM

```bash
cd ~/praxova-agent-framework
scripts/build-containers.sh --skip-llm
```

Wait. This builds:
- `praxova-admin:latest` (Blazor portal) — ~5–8 minutes
- `praxova-agent:latest` (Python agent) — ~3–5 minutes

The LLM image is the big one (CUDA build, 10–15 minutes) — `--skip-llm` skips that since we don't need it for the helpdesk demo. The `llm` service in docker-compose still starts and downloads the model on first boot (~4.6 GB), which is the longer wait.

> **Fallback for restricted networks:** If the demo network can't reach
> Docker Hub or the LLM model URL, build images on a workstation that has
> internet access, then `docker save | ssh praxova@<vm> docker load`. The
> cost is ~2 GB of tarball transfer per image. The build-from-source path
> is the recommended primary route because it's reproducible and doesn't
> assume scp/rsync access.

### C. Start the stack

```bash
docker compose up -d
```

This starts the helpdesk stack: `admin-portal`, `agent-helpdesk-01`, `llm`.
The cert-discovery services (`cert-tool-server`, `cert-agent-01`) are
gated behind a `cert` Docker Compose profile and are intentionally not
started for this demo — they require a sibling repo not present on the
demo VM. To enable them in a different deployment, clone the cert-tool
sibling repo and run `docker compose --profile cert up -d`.

```bash
# Watch services come up
docker compose ps

# Tail the portal log until you see "Application started"
docker compose logs -f admin-portal
```

The portal does a lot at first start: generates the internal CA, mints
its own HTTPS cert, initializes the database, seeds default workflows.
First boot is ~30–60 seconds.

The LLM container takes much longer — it downloads the GGUF model on
first run (~4.6 GB). Tail it separately if you want to watch:

```bash
docker compose logs -f llm
```

You'll see the model download, then llama.cpp loading the model into
memory (~30–60 seconds depending on disk speed).

### D. Verify

```bash
# Portal HTTPS health
curl -sk https://localhost:5001/api/health/ | jq .

# Container status
docker compose ps
# Expect: admin-portal "healthy", agent-helpdesk-01 running, llm "healthy"

# Open the portal in a browser
# https://10.0.0.50:5001  (substitute your IP)
```

The browser will warn about the cert (it's signed by Praxova's internal CA,
which your laptop doesn't trust). Click through. You should see the portal
login page. Default credentials: **admin / admin**.

If `docker compose ps` shows `agent-helpdesk-01` as running but you see
401 errors in `docker compose logs agent-helpdesk-01`, that's expected —
the agent doesn't have `PRAXOVA_API_KEY` yet. Phase 5 fixes that.

---

## 7. Phase 5 — Initial portal configuration

**Goal:** Service accounts created, tool server registered (if applicable), agent API key generated, agent restarted and authenticating.

### A. Change the admin password

You're at `https://<vm-ip>:5001/login` with `admin / admin`.

1. Log in.
2. The portal forces a password change on first login (per ADR; see TD-007 in `ROADMAP.md` for the full v1.1 hardening). Pick something memorable for the demo — you'll need it for `verify-demo.sh` and possibly during the demo itself.
3. **Write the new password down somewhere out-of-band.** Resetting it requires nuking the volume.

### B. Create service accounts

Navigate to **Settings → Service Accounts → Create**. Create the following.

#### ServiceNow (required)

| Field | Value |
|---|---|
| Name | `servicenow-pdi` (any unique name) |
| Provider type | `servicenow-basic` |
| Instance URL | `https://dev341394.service-now.com` (your PDI) |
| Username | `admin` |
| Password | The PDI admin password — same value you put in `.env` for `SERVICENOW_PASSWORD` |

Save. Click **Test connection** if available; expect green.

#### LLM — Decision 1 outcome

**If you picked llama.cpp (on-VM):**

| Field | Value |
|---|---|
| Name | `llm-local` |
| Provider type | `llm-llamacpp` |
| Base URL | `https://llm:8443/v1` (the container DNS name + port — same as `LLM_BASE_URL` already set in docker-compose.yml) |
| Model | `llama-3.1-8b-instruct` (or whatever the GGUF reports — the field is informational for llama.cpp's OpenAI-compat endpoint) |
| API key | Leave empty (llama.cpp doesn't enforce auth in this config) |

**If you picked external (OpenAI):**

| Field | Value |
|---|---|
| Name | `llm-openai` |
| Provider type | `llm-openai` |
| API key | `sk-...` (your OpenAI key) |
| Model | `gpt-4o-mini` (good speed/cost balance for demo classification) |

**If you picked external (Anthropic):**

| Field | Value |
|---|---|
| Name | `llm-anthropic` |
| Provider type | `llm-anthropic` |
| API key | `sk-ant-...` |
| Model | `claude-haiku-4-5` (fast and cheap; classification is a small task) |

#### Active Directory — Decision 2 outcome

**Only create this if you picked TOOL01 in Decision 2.** Otherwise skip — without an AD service account, the AD capabilities won't be enabled, and the workflow will route correctly through the rejection branch.

| Field | Value |
|---|---|
| Name | `ad-montanifarms` |
| Provider type | `windows-ad` |
| Domain | `montanifarms.com` |
| Bind DN / username | `svc-praxova@montanifarms.com` |
| Bind password | (the service account password — get this from your password manager) |
| LDAPS host | `dc01.montanifarms.com` |
| LDAPS port | `636` |

### C. Register the tool server (TOOL01 path only)

Skip this if Decision 2 = classification-only.

Navigate to **Tool Servers → Register**.

| Field | Value |
|---|---|
| Name | `tool01` |
| Display name | `TOOL01 (montanifarms)` |
| Endpoint | `https://tool01.montanifarms.com:8443` |
| Domain | `montanifarms.com` |
| Description | `Demo lab tool server — domain-joined to montanifarms.com` |

Save. The portal will start sending health checks. Within ~30 seconds the status should flip from `Unknown` to `Healthy`. If it doesn't, see "If things break" → "Tool server unhealthy."

### D. Capability mappings

Navigate to **Capability Mappings**.

The seeder ([admin/dotnet/src/Praxova.Admin.Infrastructure/Data/Seeding/WorkflowSeeder.cs](../../admin/dotnet/src/Praxova.Admin.Infrastructure/Data/Seeding/WorkflowSeeder.cs)) creates capability records at first boot. You're now linking them to the registered tool server.

For each AD capability (`ad-password-reset`, `ad-group-add`, `ad-group-remove`, `ad-account-unlock`, `ad-user-lookup`):
- Tool server: `tool01`
- Service account: `ad-montanifarms`
- Enabled: yes
- Priority: 1

If you skipped TOOL01 (classification-only demo), leave the capability mappings empty. ToolCall steps will return "no tool server available," and the dispatcher's failure branch routes the workflow to Escalate. That's the right behavior for the demo path.

### E. Pre-built workflows

Workflows are seeded by [WorkflowSeeder.cs](../../admin/dotnet/src/Praxova.Admin.Infrastructure/Data/Seeding/WorkflowSeeder.cs). You don't need to build them by hand. Navigate to **Workflows** to confirm the dispatcher and the sub-workflows are present:

- `dispatcher` (top-level, has `is_dispatcher: true`)
- `password-reset`
- `group-membership-change`
- `software-install`
- `escalate`

If they're missing, you have a re-seed problem — see "If things break."

### F. Generate the agent API key

Navigate to **Settings → API Keys → Create**.

| Field | Value |
|---|---|
| Name | `helpdesk-01` |
| Role | `Agent` |

Click **Create**. The plaintext key is shown **once** — copy it immediately. Format: `prx_<32 chars>`.

```bash
# Back on the VM, edit .env to put the key in:
$EDITOR ~/praxova-agent-framework/.env

# Replace:
#   PRAXOVA_API_KEY=<API_KEY_FROM_PORTAL>
# with:
#   PRAXOVA_API_KEY=prx_xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx

# Restart the agent so it picks up the new key:
docker restart praxova-agent-helpdesk-01

# Watch the agent succeed at heartbeat now:
docker compose logs -f agent-helpdesk-01
```

You should see heartbeat lines without 401s within ~30 seconds.

### G. Verify

```bash
# Agent should now be visible and healthy in the portal
# https://<vm-ip>:5001/agents
# Status: Healthy, last heartbeat <30s ago.

# Fetch the agent config export with the agent's own key (sanity check; anonymous gets 401)
curl -sk https://localhost:5001/api/agents/by-name/helpdesk-01/export \
    -H "X-API-Key: $PRAXOVA_API_KEY" \
    | jq '.serviceNowAccount, .llmAccount, .assignmentGroup'
```

Phase 5 is done when:
- The portal Agents page shows `helpdesk-01` as Healthy with a recent heartbeat.
- (TOOL01 path) The Tool Servers page shows `tool01` as Healthy.

---

## 8. Phase 6 — Pre-demo verification

**Goal:** Confirm the full end-to-end flow works against a real ticket. This is the rehearsal — don't skip it.

### A. Run the readiness check

```bash
cd ~/praxova-agent-framework

# The script reads .env automatically for SERVICENOW_PASSWORD.
# Pass ADMIN_PASSWORD inline (don't put it in .env unless you're comfortable):
ADMIN_PASSWORD='your-portal-admin-pw' \
TOOL_SERVER_URL=https://tool01.montanifarms.com:8443 \
    ./packaging/demo/verify-demo.sh
```

(Drop `TOOL_SERVER_URL` if Decision 2 = classification-only.)

The script reports nine checks with ✅/❌ markers and exits 0 if all pass.
A "DEMO READY" banner means you're set. A failure means stop and resolve
before continuing.

### B. Create test tickets

Use the seed tickets (`env-setup/seed-tickets/README.md`). On the domain controller, reset
their AD fixtures first (`Reset-SeedFixtures.ps1 -Domain <your domain>`), then:

```bash
cd ~/praxova-agent-framework
python3 -m venv .venv
.venv/bin/pip install httpx

.venv/bin/python env-setup/seed-tickets/seed_tickets.py seed \
  --instance https://<pdi>.service-now.com --username praxova-integration \
  --group "Help Desk" --share-host <dc host>
```

This creates 20 cases in the agent's queue (`seed_tickets.py cases` lists them with their
expected outcomes). A good walk-through set:

| Case | Expected behavior |
|---|---|
| `pw-reset-named-user` | Happy path: classify → approve → validate → approve → reset (or escalate without TOOL01). |
| `pw-reset-administrator` | Protected account → escalate. |
| `pw-reset-vague` | Low confidence → escalate or ask. |
| `group-add` | Approval gate → `ad-group-add` → resolved. |
| `file-read` | Workflow path through the NTFS capability. |
| `not-it` | Out of scope → escalate. |
| `pw-reset-several-users` | Several accounts in one ticket → escalate. |

`seed_tickets.py verify --portal-url https://<vm-ip>:5001 --portal-ca <ca.pem>` reports what
the agent did with each one.

### C. Walk one ticket end-to-end

Pick the `pw-reset-named-user` ticket. Watch it travel through the system:

```bash
# Terminal 1 — agent log (most informative)
docker compose logs -f agent-helpdesk-01
```

```bash
# Terminal 2 — portal in your browser
# https://<vm-ip>:5001/workflows/executions
# You should see a new WorkflowExecution appear within ~30s of ticket creation.
```

If the ticket has an Approval step:
1. The execution appears with status `AwaitingApproval`.
2. Navigate to **Approvals** in the portal.
3. Click **Approve**. The execution resumes.

If you're on the TOOL01 path: the ToolCall step calls `tool01` over mTLS, performs the AD operation, and writes a work note back to the ServiceNow ticket. Look at the ticket in ServiceNow — the work note should appear within ~5 seconds of approval.

If you're classification-only: the ToolCall step fails with "no tool server available," the dispatcher routes to the failure branch (Escalate), and the ticket is reassigned with a note. Both paths are valid demo content.

### D. Verify the audit log is populated

Navigate to the portal **Audit Log** page. You should see entries for:
- `WorkflowExecutionStarted`
- `ClassificationCompleted`
- `ToolCallExecuted` (or `ToolCallFailed`)
- `ApprovalRequested` / `ApprovalDecided` (if a workflow had an Approval step)
- `WorkflowExecutionCompleted`

If the audit log is sparse, the agent isn't successfully writing audit
events — most often a config issue. See "If things break."

### E. Clean up before the real demo

```bash
# Cancel the seed run's tickets in ServiceNow (only that run's)
.venv/bin/python env-setup/seed-tickets/seed_tickets.py cleanup
```

You'll create fresh tickets live during the demo for narrative impact.

---

## 9. Day-of-demo checklist

Run this 30 minutes before the demo. Allow time for one diagnosis cycle.

```bash
ssh praxova@10.0.0.50    # SSH into the demo VM

cd ~/praxova-agent-framework

# 1. Stack is healthy
docker compose ps                              # Everything Healthy/running

# 2. Full readiness scan
ADMIN_PASSWORD='...' \
TOOL_SERVER_URL=https://tool01.montanifarms.com:8443 \
    ./packaging/demo/verify-demo.sh
# Expect "DEMO READY ✅"

# 3. Tail the agent log so you can spot anomalies during the demo
tmux new -d -s agentlog 'docker compose logs -f agent-helpdesk-01'
# Reattach later with: tmux attach -t agentlog
```

**Browser tabs to pre-load** (in this order, so they're ready left-to-right
in your tab bar):

1. ServiceNow Help Desk queue: `https://<pdi>.service-now.com/incident_list.do?sysparm_query=assignment_group=javascript:gs.getUser().getMyGroups()`
2. Portal Agents page: `https://<vm-ip>:5001/agents`
3. Portal Workflows page: `https://<vm-ip>:5001/workflows`
4. Portal Approvals page: `https://<vm-ip>:5001/approvals`
5. Portal Audit Log page: `https://<vm-ip>:5001/audit`

**One last thing:** create one fresh password-reset ticket *just before*
you start, so you can demo the live flow without waiting 30 seconds for
the next poll cycle:

```bash
.venv/bin/python env-setup/seed-tickets/seed_tickets.py seed --instance https://<pdi>.service-now.com \
  --group "Help Desk" --share-host <dc host> --cases pw-reset-named-user
```

If you want to demo the approval gate live, seed `--cases group-add` instead (every workflow
stops at an approval unless the classification confidence is 0.99 or higher).

---

## 10. Talking points

Short, technically accurate answers to the questions you'll get. Each one
points back to authoritative docs for follow-up.

### "How do you ship this?"

For v1.0, deployment is Docker Compose on a Linux host plus a Windows
Service for the AD-side tool server. We're shipping a hand-build runbook
(this one) plus our `scripts/build-containers.sh` and the tool server
installer. An OVA appliance is the v1.1 deliverable — same stack, just
pre-built and zero-touch.

Reference: [`ROADMAP.md`](../../ROADMAP.md) v1.0 Infrastructure section.

### "What does production deployment look like?"

Single Linux Docker host (or Kubernetes if your org runs Kubernetes), one
or more Windows VMs running the tool server domain-joined to the AD where
operations should happen. Portal storage is SQLite by default and SQL Server
for production. Ports needed: 5001 inbound to the portal from operators, 8443
inbound to each tool server from the agent. No inbound from the agent — it
makes outbound calls only.

Reference: [`docs/ARCHITECTURE.md`](../ARCHITECTURE.md) Deployment Topology.

### "What AD permissions does Praxova need?"

Least-privilege delegated permissions — not Domain Admin. Read access on
target user OUs, plus the specific extended rights for whatever
operations the org wants to automate (Reset Password, Write Member, Write
lockoutTime, etc.). The full table is in
[`docs/ARCHITECTURE.md`](../ARCHITECTURE.md) under "Required AD delegation
for `svc-praxova`". The delegation is scoped to the OUs you want managed,
not the whole directory.

### "How does this scale?"

Single agent per ServiceNow assignment group. Multiple agents are a v2.0
deliverable, but in practice one agent on modest hardware handles
thousands of tickets per day — the bottleneck is LLM throughput, which
scales by swapping providers (local llama.cpp → external API) without code
changes. Tool servers are stateless and horizontally scalable; the
capability router picks one based on health.

Reference: [`ROADMAP.md`](../../ROADMAP.md) v2.0 Scale & Reliability.

### "What about HA?"

Not in v1.0. The portal is single-instance, single-database. The agent
and tool server are stateless — restart and they pick up where they left
off. v2.0 introduces the agent local-cache pattern (TD-006) so the agent
keeps processing during portal outages. Full multi-instance HA portal is
later still — most early customers run this on a single VM with snapshots.

### "Why an LLM at all? Isn't this just a rule engine?"

The classifier is an LLM because organizational ticket language varies
enormously — "I can't get into the share" vs "ACL on \\\\fs01\\finance is
broken" mean the same thing, and rule engines miss them. The system
deliberately uses few-shot prompting with organization-specific examples,
so the classifier gets measurably better for *your* ticket vocabulary
over the first months of operation. That improvement loop — humans
review low-confidence predictions in the portal, those become training
examples — is the retention mechanism.

Reference: [`docs/ARCHITECTURE.md`](../ARCHITECTURE.md) Classification Improvement Loop section.

### "Can we go fully autonomous (no approvals)?"

Yes, by removing the Approval steps from the workflow. The architecture
supports it. We don't recommend it for the first ~3 months — the
classifier is still calibrating to your ticket vocabulary, and approval
queues are how you catch bad predictions before they become bad
operations. The default workflows ship with approval gates on
destructive operations (group changes, file permissions) and *no*
approval gate on password resets, which is the typical balance. You
configure this per-workflow.

### "What's the security story for credentials?"

ServiceNow, AD bind, and LLM API keys all live in the portal's encrypted
secrets store. Envelope encryption — Argon2id-derived master key, KEK,
per-secret DEK, AES-256-GCM. The master key is never persisted; the
portal must "unseal" on startup with the passphrase. A database dump
exposes nothing. The agent never stores credentials; the tool server
holds its own AD bind credential (out-of-band, not via the agent). Full
detail: [`docs/ARCHITECTURE.md`](../ARCHITECTURE.md) Secrets Storage and
ADR-015.

> **Honest demo-only caveat:** This demo VM keeps the unseal
> passphrase in `.env` for simplicity. Production
> deployments use `scripts/setup-unseal.sh` to put the passphrase in a
> root-owned file outside the repo (reading it from a secrets manager is planned, TD-015).
> See TD-007 in [`ROADMAP.md`](../../ROADMAP.md) for the v1.1 portal
> hardening track.

---

## 11. If things break

Quick recovery procedures for the failures most likely to happen during
a demo. Each is 3–5 steps you can run silently while you're talking
through the architecture.

### Agent has stopped processing

**Symptom:** Tickets pile up in the ServiceNow queue, no new
WorkflowExecutions appear in the portal.

```bash
# 1. Is the container running?
docker compose ps agent-helpdesk-01

# 2. Recent ERROR lines?
docker compose logs --tail=100 agent-helpdesk-01 | grep -E 'ERROR|CRITICAL'

# 3. If a 401 storm: API key is wrong. Re-issue from portal, update .env.
# 4. If a "no LLM driver" error: LLM service account misconfigured in portal.
# 5. Restart:
docker restart praxova-agent-helpdesk-01
```

### Portal cert error in browser ("NET::ERR_CERT_AUTHORITY_INVALID")

This is expected on first visit — Praxova's internal CA isn't trusted by
your laptop. **For a demo, click through.** If you want to make it go
away:

```bash
# Download the CA on the demo VM:
curl -s http://localhost:5000/api/pki/trust-bundle -o /tmp/praxova-ca.pem
scp praxova@10.0.0.50:/tmp/praxova-ca.pem ~/Downloads/

# Then import ~/Downloads/praxova-ca.pem into your laptop's trust store
# (macOS: Keychain Access → drop in System; Windows: certmgr.msc → Trusted
# Root Certification Authorities → Import).
```

### Classification timing out

**Symptom:** Workflows hang at the Classify step for tens of seconds,
agent log shows no LLM response.

```bash
# 1. Is the LLM container healthy?
docker compose exec -T llm curl -sk https://localhost:8443/health
# Expect 200 with model loaded.

# 2. If 503: model is still loading. Wait or check llm logs:
docker compose logs --tail=100 llm

# 3. If on llama.cpp and slow on CPU is the issue:
#    Switch to external LLM. Edit the LLM service account in the portal,
#    change provider type to llm-openai (or llm-anthropic), paste the API
#    key, save. The agent picks up the change on its next config refresh
#    (or restart the agent: docker restart praxova-agent-helpdesk-01).
```

### Ticket stuck in `AwaitingApproval`

**Symptom:** The workflow's been in AwaitingApproval for longer than you
expected during the demo (you forgot to approve, or the approval poller
isn't running).

```bash
# 1. Browser: portal → Approvals → check that the row exists.
# 2. If it does, click Approve. The agent's approval poller should pick
#    up the decision within ~10 seconds.
# 3. If not picked up after 30s, restart the agent:
docker restart praxova-agent-helpdesk-01
# 4. The agent re-reads pending approvals on startup and resumes.
```

### Tool server unhealthy (TOOL01 path only)

**Symptom:** Portal Tool Servers page shows tool01 as `Unhealthy`.

```bash
# 1. From the demo VM, can we reach it?
curl -skv https://tool01.montanifarms.com:8443/api/v1/health 2>&1 | head -30
# Expect 200. If "Connection refused" → service is down on tool01.
# If "certificate verify failed" → CA trust issue.

# 2. If unreachable: fall back to classification-only by disabling all
#    AD capability mappings in the portal. The dispatcher will route
#    AD-related tickets to Escalate, which is still a valid demo path.
#    Don't try to debug TOOL01 in the 5 minutes before a demo.
```

### `verify-demo.sh` shows "Container not found" or "compose ps failed"

You're in the wrong directory. The script must run from the project root
(the directory containing `docker-compose.yml`):

```bash
cd ~/praxova-agent-framework
./packaging/demo/verify-demo.sh
```

### Need to nuke and re-seed during the demo (worst case)

If the portal database is irrecoverably wedged, this rebuilds in ~3 minutes:

```bash
docker compose down
docker volume rm praxova-admin-data
docker compose up -d

# Wait for admin-portal to log "Application started" (~30s)
# Then re-run Phase 5 (portal config) — service accounts, capability
# mappings, API key. Phase 4 .env edits are already correct.
```

You lose all configuration but the LLM model and CA cert volumes survive.
This is the procedure of last resort — if you're 30 minutes from a demo,
this is *not* what you want to be doing.

---

## Appendix: file map for this runbook

| File | Purpose |
|---|---|
| `docs/demo/vmware-handbuild-runbook.md` | This file. The runbook. |
| `packaging/demo/setup-demo-vm.sh` | Phase 3 setup script (Docker + UFW + timezone). |
| `packaging/demo/verify-demo.sh` | Phase 6 / day-of readiness checker. |
| `.env.example` | Phase 4 `.env` template (repo root) — copy to `.env` and fill in placeholders. |
| `scripts/build-containers.sh` | Builds the portal/agent/llm images. |
| `env-setup/seed-tickets/` | Seed tickets: fixed test incidents, AD fixtures, verify and cleanup. |
| `docs/ARCHITECTURE.md` | Topology, security model, AD delegation table. |
| `docs/DEV-QUICKREF.md` | Port map, build commands, healthcheck endpoints. |
| `ROADMAP.md` | What's in v1.0 vs deferred — sets demo-day expectations. |

---

*Runbook maintained alongside the repo. If a step fails on a fresh VM,
that's a bug in the runbook — file an issue or fix it directly.*
