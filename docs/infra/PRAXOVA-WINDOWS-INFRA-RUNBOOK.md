# Praxova Lab — Windows Infrastructure Runbook

**Scope:** Packer template build → OpenTofu deployment → Running DC + Tool Servers on Proxmox  
**Last Updated:** 2026-02-21  
**Infra Path:** `/home/alton/projects/praxova-agent-framework/infra/`


> **Caution (read before any apply or destroy):** the root `infra/opentofu` state holds the whole lab
> (docker01 with the GPU, DC01, TOOL01, clients, ESXi/Horizon), not only DC01/TOOL01. A bare
> `tofu destroy` or an unscoped apply affects every VM. Section 2 explains the state layout and how to
> rebuild one VM safely (`-replace`). There is known pre-existing plan drift
> (`docs/rebrand/REDEPLOY-AFTER-RENAME.md` section 5); read it before any apply.

---

## Architecture Overview

```
┌─────────────────────────────────────────────────────────────┐
│                     Proxmox (pia-dev)                        │
│                                                              │
│  ┌──────────────┐    ┌──────────────┐    ┌──────────────┐   │
│  │  Template     │    │   DC01        │    │   TOOL01      │   │
│  │  VM 9000      │───▶│   VM 200      │───▶│   VM 201      │   │
│  │  (Packer)     │    │   10.0.0.200  │    │   10.0.0.201  │   │
│  │              │    │   AD DS + DNS  │    │   Domain Mbr  │   │
│  └──────────────┘    └──────────────┘    └──────────────┘   │
│                                                              │
│  Domain: montanifarms.com   NetBIOS: MONTANIFARMS           │
│  Gateway: 10.0.0.1     Clone bootstrap IP: 10.0.0.90        │
└─────────────────────────────────────────────────────────────┘
```

**Pipeline flow:** Windows ISO → Packer template (VM 9000) → OpenTofu clones → DC01 promotes → TOOL01 joins domain (docker01, the nested ESXi/Horizon VMs and the clients are in the same OpenTofu state; see Section 2.1)

**Critical constraint:** All Windows clones (WS2022 and Windows 11 templates) boot with the sysprep answer file's static bootstrap IP, `10.0.0.90` (Packer `clone_bootstrap_ip` = OpenTofu `template_ip`). Only one Windows clone can be on it at a time, until it gets renamed and re-IP'd. OpenTofu serializes this with `depends_on`: DC01 → TOOL01 → CLIENT01 → CLIENT02 → HORIZON-CS01, each VM waiting for the previous one's `*_verify`. Keep that chain when you edit the `.tf` files.

---

## Prerequisites

**On your Linux workstation:**
- Packer ≥ 1.9 with `proxmox` and `windows-update` plugins
- OpenTofu ≥ 1.11
- SSH key access to Proxmox host (for `build-answer-iso.sh` upload)
- `genisoimage` package (for building the autounattend ISO)

**On Proxmox (pia-dev):**
- ISOs uploaded to `local:iso/`:
  - `SERVER_EVAL_x64FRE_en-us.iso` — Windows Server 2022 evaluation
  - `virtio-win-0.1.285.iso` — VirtIO drivers
  - `ws2022-autounattend.iso` — Built by `build-answer-iso.sh` (see below)
- API tokens for Packer and OpenTofu (privileges listed in `infra/README.md`)
- Sufficient storage on `local-lvm` for 60G disk templates + clones

---

## Section 1: Build from Scratch

Use this when you have no template (VM 9000) and need to build everything from the ground up.

### 1.1 — Build the Autounattend ISO

Packer's `cd_content` is unreliable with Windows PE, so the answer file is rendered into an ISO that is
uploaded to Proxmox. The script needs the build-time Administrator password in the environment (no default):

```bash
cd infra/packer/windows-server-2022
export WINRM_PASSWORD='<BUILD_ADMIN_PASSWORD>'   # must equal winrm_password in credentials.auto.pkrvars.hcl (next step)
./build-answer-iso.sh
```

Optional environment: `BUILD_IP` (default `10.0.0.250`; must equal Packer `build_ip`), `BUILD_PREFIX`
(`24`), `BUILD_GATEWAY` (`10.0.0.1`), `BUILD_DNS` (`8.8.8.8`, so Windows Update can resolve names without
DNS in the lab; Windows Update fails with `0x8024402C` when DNS does not answer), `PROXMOX_HOST` (default `root@10.0.0.2`, reference lab; SSH access required),
`PROXMOX_ISO_DIR` (default `/var/lib/vz/template/iso`). `genisoimage` must be installed.

The script renders `autounattend.pkrtpl.xml` (awk substitution of the password and network values),
adds `scripts/enable-winrm.ps1` and `scripts/install-virtio-guest-agent.ps1`, builds
`ws2022-autounattend.iso` and uploads it to the Proxmox ISO storage. Check: `ssh root@<proxmox-host>
ls /var/lib/vz/template/iso/ws2022-autounattend.iso` (or the ISO is listed in the Proxmox UI).

### 1.2 — Set Up Packer Credentials

```bash
cd infra/packer/windows-server-2022
cp credentials.auto.pkrvars.hcl.example credentials.auto.pkrvars.hcl   # gitignored; loaded automatically
# edit the copy
```

| Variable | Meaning | Reference lab example |
|---|---|---|
| `proxmox_url` | API URL | `https://10.0.0.2:8006/api2/json` |
| `proxmox_username` | API token ID | `packer@pve!packer-token` |
| `proxmox_token` | API token secret | (secret) |
| `proxmox_node` | Node name | `pia-dev` (default in the Packer file is `pve`; set yours) |
| `winrm_password` | Administrator password for the build **and for every clone** (it is rendered into the sysprep answer file); same as `WINRM_PASSWORD` above and as OpenTofu `windows_admin_password` | (secret) |

Template defaults (`variables.pkr.hcl`): `vm_id` 9000, `template_name` `ws2022-core-template`,
4 cores, 8192 MB, 60G disk on `local-lvm`, bridge `vmbr0`, `windows_iso`
`local:iso/SERVER_EVAL_x64FRE_en-us.iso`, `virtio_iso` `local:iso/virtio-win-0.1.285.iso`,
`answer_iso` `local:iso/ws2022-autounattend.iso`, `build_ip` `10.0.0.250`, and the post-clone bootstrap
network `clone_bootstrap_ip` `10.0.0.90`, `clone_bootstrap_prefix` `24`, `clone_bootstrap_gateway`
`10.0.0.1`, `clone_bootstrap_dns` `8.8.8.8` (commented out in the `.example`; set them to override). Both
DNS defaults (build and clone) are a public resolver so nothing in the lab has to answer DNS before DC01
exists; `setup-dc.ps1` / `setup-member.ps1` set the final DNS servers. The Windows 11 template uses the
same `clone_bootstrap_*` defaults.

### 1.3 — Initialize and Build the Packer Template

```bash
cd infra/packer/windows-server-2022
packer init .
packer validate .
# Check: "The configuration is valid."
packer build .        # 30-60 minutes; needs the user's go-ahead in agent sessions
# Check: VM 9000 is a template in Proxmox
```

What the build does (from `windows-server-2022.pkr.hcl` and `autounattend.pkrtpl.xml`):

1. Creates VM `vm_id` 9000: SeaBIOS, host CPU, a SCSI disk on a `virtio-scsi-single` controller (the VirtIO driver ISO is mounted for setup), `e1000` NIC, and three ISOs (Windows Server, VirtIO, the answer ISO).
2. Unattended install (image index 1 of the evaluation ISO, which is the Server Core image) with a static `build_ip` set at first logon; WinRM enabled (HTTP 5985, Basic, lab use only).
3. Provisioners over WinRM: `install-virtio-guest-agent.ps1`, two Windows Update passes with restarts, then
   `infra/packer/shared/install-openssh-server.ps1`: installs the OpenSSH Server capability (from Windows
   Update, so the build VM needs internet), sets `sshd` to Automatic without starting it (each clone makes
   its own host keys on first boot) and opens TCP 22. OpenTofu reaches the clones over SSH (Section 1.5).
4. A `file` provisioner renders `sysprep-unattend.pkrtpl.xml` with `templatefile()` and uploads it to
   `C:\Windows\Temp\`. `scripts/sysprep.ps1` then moves it to `C:\Windows\Panther\unattend.xml`
   (before it wipes Temp), cleans up (temp files, Windows Update cache, Packer leftovers, event logs,
   defrag), then starts `sysprep /generalize /oobe /shutdown /quiet` in a one-shot SYSTEM scheduled task
   (`PackerSysprep`, 30 s delay) and returns.
5. A `shell-local` provisioner on the Packer host (`infra/packer/shared/wait-for-vm-stopped.sh`) polls the
   Proxmox API until sysprep has powered the VM off (timeout 30 min). The builder's "Stopping VM" is then a
   no-op and it converts the VM to template 9000. The script needs `bash` and `curl` on the Packer host.

**Build IP vs bootstrap IP.** Two different addresses are involved:

| Address | Variable | Default | Used when |
|---|---|---|---|
| Build IP | Packer `build_ip` (+ `BUILD_IP` for `build-answer-iso.sh`) | `10.0.0.250` | Only while Packer builds the template; set by `autounattend.pkrtpl.xml` |
| Bootstrap IP | Packer `clone_bootstrap_ip` / OpenTofu `template_ip` | `10.0.0.90` | First boot of every clone; set by `sysprep-unattend.pkrtpl.xml`, until `setup-dc.ps1` / `setup-member.ps1` move the clone to its final IP |

(The Windows 11 template's `build_ip` defaults to `10.0.0.90` too, so don't build it while a fresh clone
is on the bootstrap IP.)

**Why sysprep.** Generalizing gives every clone its own machine SID and runs OOBE on first boot, which is
where the answer file sets the bootstrap IP, the Administrator password and WinRM. Without it, DC01 and
TOOL01 would share the template's SID and boot on the build IP, and OpenTofu would stall at `dc01_setup`.
Sysprep cannot be waited on over WinRM: `/generalize` resets the network stack, which removes the static
build IP mid-run and cuts Packer off ("dial tcp <build_ip>:5985: connect: no route to host"). So it runs
from a scheduled task (which, unlike a child of the WinRM session, survives the session ending), shuts the
VM down itself, and Packer watches the VM's power state through the Proxmox API instead. Clones delete the
leftover `PackerSysprep` task in their first-logon commands. Both Windows templates work this way.

**Packer and OpenTofu values that must match:**

| Packer (both `windows-server-2022` and `windows-11`) | OpenTofu (`infra/opentofu`) | Why |
|---|---|---|
| `clone_bootstrap_ip` | `template_ip` | OpenTofu connects to fresh clones here |
| `winrm_password` | `windows_admin_password` | The clones' Administrator password, baked into the answer file |
| `clone_bootstrap_prefix`, `clone_bootstrap_gateway` | `network_prefix`, `network_gateway` | Not enforced, but keep the bootstrap IP on the lab subnet |

Changing any of the Packer values means rebuilding the template; existing templates keep the values they
were built with.

#### Verify a rebuilt template on the lab

After a template rebuild (this one, or the Windows 11 template), check it once before relying on it:

1. `packer build` the WS2022 template; confirm the log shows `VM 9000 is stopped after ...s: sysprep
   finished.` and the build ends with template 9000.
2. Clone it once manually (or via the DC01 OpenTofu target) and confirm SSH answers on the bootstrap
   IP (`template_ip`, `10.0.0.90`) within the `dc01_setup` timeout (`time_sleep` 120 s + SSH 10 min):
   `ssh Administrator@10.0.0.90 hostname` (the password is `windows_admin_password`).
3. After DC01 and TOOL01 are both up, confirm the SIDs differ. On DC01:
   `(Get-ADDomain).DomainSID.Value`. On TOOL01, the local machine SID:
   `(Get-LocalUser -Name Administrator).SID.AccountDomainSid.Value`. They must not be equal.

### 1.4 — Set Up OpenTofu Credentials

```bash
cd /home/alton/projects/praxova-agent-framework/infra/opentofu

# If terraform.tfvars doesn't exist, create from example:
cp terraform.tfvars.example terraform.tfvars
# Edit with your values
```

```bash
cd infra/opentofu
cp terraform.tfvars.example terraform.tfvars    # gitignored; holds secrets
# edit the copy
```

These variables have **no default** and must be set (`tofu plan` fails without them):

| Variable | What it is |
|---|---|
| `proxmox_api_token` | OpenTofu's Proxmox API token (`<user>@<realm>!<token-name>=<secret>`) |
| `windows_admin_password` | Administrator password of fresh Windows clones; must equal Packer `winrm_password` (both Windows templates), which is baked into the sysprep answer file. Members join the domain as `<domain>\Administrator` with it, and DC01's promotion turns its local Administrator into that account, so on an existing domain it must also equal the domain Administrator password (change one to match if they drift) |
| `dsrm_password` | AD Directory Services Restore Mode password |
| `docker_host_password` | SSH password of the `packer` user on docker01 |
| `docker_ssh_public_key` | Your workstation's public key (`cat ~/.ssh/id_ed25519.pub`), installed on docker01 |
| `esxi_root_password`, `vcsa_root_password`, `vcsa_sso_password`, `horizon_cs_recovery_password` | Needed only because the nested ESXi/vCenter/Horizon resources live in the same configuration; set placeholders if you do not use them, **but do not apply those resources** (use `-target`, below) |

Everything else (`proxmox_url`, `proxmox_node`, IPs, domain `ad_domain`/`ad_netbios`, DNS, template VM IDs `template_vm_id` = 9000 and `docker_template_vm_id` = 9010) has a reference-lab default in `variables.tf`; override in `terraform.tfvars`. `proxmox_node` defaults to `pia-dev` (reference lab); set yours.

The tool server MSI deployment (`tool01_deploy_toolserver`) requires the file at `toolserver_msi_path`
(default is a path on the maintainer's workstation; the variable validation fails the plan if the file
is missing). Either build the MSI and set `toolserver_msi_path`, or set `toolserver_deploy_enabled = false`.

Build the MSI fresh from this repo (`make build-toolserver-msi` on build01, which needs the .NET 10 SDK; with only .NET 8 it fails with NETSDK1045; it lands in `build/artifacts/PraxovaToolServer.msi`) before the first deploy. The MSI packages a self-contained .NET publish, so TOOL01 needs no .NET runtime; the WiX build refuses to package a framework-dependent one. An old MSI fails with exit code 1603: an MSI built before 2026-12-11 harvested the framework-dependent build output, so the service could not start on a server without .NET and the install rolled back. The deploy step uploads `scripts/install-toolserver.ps1` and the MSI properties as `C:\setup\toolserver-params.json`, and on failure prints the failing lines of `C:\setup\toolserver-install.log`.

Check: `tofu init && tofu validate` prints `Success!`, and `tofu plan` runs to the end.

### 1.5 — Deploy the Domain with OpenTofu

The root configuration in `infra/opentofu` holds **every** lab VM in one state: `dc01`, `tool01`,
`client01`, `client02`, `docker01`, `esxi01` (+ vCenter), `horizon_cs01`, `horizon_tool01`. A plain
`tofu apply` would try to build all of them. For the Windows domain, build in stages with `-target`
(OpenTofu then builds only the named resource and what it depends on):

```bash
cd infra/opentofu
tofu init
tofu plan -target=null_resource.dc01_verify          # review: only dc01 resources are listed
tofu apply -target=null_resource.dc01_verify         # ~10 min
# Check: ends with the dc01 verification output (hostname DC01, IP 10.0.0.200, domain montanifarms.com)

tofu plan  -target=null_resource.tool01_verify
tofu apply -target=null_resource.tool01_verify       # ~8 min, only starts after dc01_verify
# Check: tool01 verified as domain member
```

(`tofu apply` asks for confirmation; type `yes` after reading the plan. OpenTofu prints a warning
that `-target` is for exceptional use; that is expected here.) The tool server MSI
(`tool01_deploy_toolserver`) and the other VMs are separate steps; see the Docker host runbook for
docker01 and Section 2 below. The tool server's portal registration, TLS certificate and
`appsettings.json` are set later, once the portal is up, by `docker-bootstrap`
(`null_resource.toolserver_configure`, Section 3).

**What happens during deployment:**

The entire process is sequenced by OpenTofu dependencies. Here's the timeline:

#### DC01 Deployment (~10 minutes)

**Clone + Boot** (0:00–2:00)
- OpenTofu clones VM 9000 → VM 200 (`dc01`)
- Sysprep OOBE runs, applying the template's `C:\Windows\Panther\unattend.xml` (rendered from `sysprep-unattend.pkrtpl.xml`); the clone gets a new machine SID
- VM boots to the bootstrap IP `10.0.0.90` (`template_ip`) with WinRM enabled and `sshd` running
- `time_sleep` waits 120s for OOBE to complete

**Phase 1 — via SSH** (2:00–4:00)
- Tofu connects to `10.0.0.90` via SSH
- Copies `setup-dc.ps1` to `C:\setup\`
- Script installs AD-Domain-Services role
- Writes Phase 2a, 2b, and cleanup scripts to `C:\setup\`
- Registers Phase 2a as a scheduled task (runs at startup)
- Reboots

**Phase 2a — Scheduled Task** (4:00–5:00)
- Changes IP from `.90` → `10.0.0.200`
- Sets DNS to `127.0.0.1` (will be its own DNS) + `10.0.0.1` (fallback)
- Renames computer to `DC01`
- Registers Phase 2b scheduled task
- Reboots (required for rename to take effect)

**Phase 2b — Scheduled Task** (5:00–8:00)
- Promotes to Domain Controller (`Install-ADDSForest`)
- Creates `montanifarms.com` forest with DNS
- Automatic reboot after promotion

**Cleanup — Scheduled Task** (8:00–10:00)
- Waits for AD DS to fully start (polls `Get-ADDomainController`)
- Disables firewall (DC promotion re-enables it)
- Re-configures WinRM (belt and suspenders)
- Removes all scheduled tasks

**Verification** (10:00+)
- `time_sleep` waits 300s for all phases to complete
- Tofu connects to `10.0.0.200` via SSH
- Polls `Get-ADDomainController` up to 30 times (every 20s)
- Confirms hostname, IP, and domain are correct

#### TOOL01 Deployment (~8 minutes)

Only starts after DC01 verification succeeds.

**Clone + Boot** (0:00–3:00)
- Clones VM 9000 → VM 201 (`tool01`)
- Same OOBE process, boots to `10.0.0.90`
- `time_sleep` waits 180s

**Phase 1 — via SSH** (3:00–4:00)
- Copies `setup-member.ps1` to `C:\setup\`, and its parameters as `C:\setup\setup-params.json` (deleted as soon as they are read; see `windows-provisioning.tf`)
- Writes Phase 2a and 2b scripts
- Registers Phase 2a scheduled task
- Reboots

**Phase 2a — Scheduled Task** (4:00–5:00)
- Changes IP from `.90` → `10.0.0.201`
- Sets DNS to `10.0.0.200` (DC01) + `10.0.0.1` (fallback)
- Renames computer to `TOOL01`
- Registers Phase 2b scheduled task
- Reboots

**Phase 2b — Scheduled Task** (5:00–7:00)
- Waits for DNS resolution to `montanifarms.com` (polls up to 30 times)
- Joins domain using `Administrator@montanifarms.com` credentials
- Disables firewall, re-configures WinRM
- Removes scheduled tasks and `phase2b-join.ps1` (it holds the domain Administrator password)
- Reboots

**Verification** (7:00+)
- `time_sleep` waits 180s
- Tofu connects to DC01 (`10.0.0.200`) via SSH and waits up to 15 min for TOOL01 to join *during this build*: the `TOOL01` computer account's `pwdLastSet` must change (an account left in AD by an earlier TOOL01 is normal and is reused by the join). It then waits for TOOL01's port 22 to go down and come back (the post-join reboot), plus 30s
- Tofu connects to `10.0.0.201` via SSH, prints hostname, IP and domain, and **fails** unless the name is `TOOL01` and it is in the domain
- CLIENT01, CLIENT02 and HORIZON-CS01 are verified the same way. This needs `sshd` on DC01, which every DC01 cloned from a template with OpenSSH has

### 1.6 — Verify the Environment

After `tofu apply` completes, you should see the environment summary output. Manually verify:

```powershell
# RDP, SSH or WinRM to DC01 (10.0.0.200)
# Check AD is healthy
Get-ADDomainController
Get-ADDomain

# Check DNS
Resolve-DnsName montanifarms.com

# RDP, SSH or WinRM to TOOL01 (10.0.0.201)
# Confirm domain membership
(Get-WmiObject Win32_ComputerSystem).Domain
# Should return: montanifarms.com
```

---

## Section 2: Day-to-day operations (existing templates)

### 2.1 — How the OpenTofu layout is organised

| State (directory) | Resources | Notes |
|---|---|---|
| `infra/opentofu` (root) | `dc01` (VM 200), `tool01` (201), `tool01_deploy_toolserver` (MSI), `client01` (210), `client02` (211), `docker01` (110, GPU), `esxi01`, vCenter (`vcsa`), `horizon_cs01`, `horizon_tool01` | One local state file `terraform.tfstate` (not in git, not backed up, **sensitive**). Every VM above is in it. |
| `infra/opentofu/docker-bootstrap` | `null_resource.portal_admin_password`, `null_resource.docker_bootstrap`, `null_resource.llm_model_upload`, `null_resource.toolserver_configure`, `null_resource.portal_configure` | Separate local state; no cloud provider. Sets the portal admin password, provisions the model and the agent on an existing docker01, configures the tool server on TOOL01 (`toolserver.tf` runs `tool-server/dotnet/scripts/configure-toolserver.ps1` over SSH), then configures the portal through its API (`portal.tf`: service accounts with credentials, agent assignment, capability mappings, connectivity tests). Reads TOOL01's IP, FQDN, domain and instance id from the root state's outputs (`tool01_ip`, `tool01_fqdn`, `tool01_instance_id`, `ad_domain`) via `terraform_remote_state`. |

Dependency order inside the root state (`depends_on`): `dc01` -> `tool01` -> `tool01_deploy_toolserver`
and `client01` -> `client02` -> `horizon_cs01`. `esxi01` -> `vcsa`. `docker01` and `horizon_tool01` do not
depend on the domain.
Each Windows VM is a chain of resources: VM -> `time_sleep.*_boot_wait` -> `null_resource.*_setup` ->
`time_sleep.*_join_wait` (or `promote_wait`) -> `null_resource.*_verify`.

Back up the state before anything destructive:
`cp terraform.tfstate "terraform.tfstate.$(date +%Y%m%d-%H%M%S).bak"` (in each directory you touch).
Never delete state to "reset": the VMs would be orphaned in Proxmox. List what a state holds with `tofu state list`.

### 2.2 — Why a bare `tofu destroy` is dangerous

`tofu destroy` (and `tofu apply -destroy`) with no `-target` destroys **everything in that state**: the
domain controller `dc01` and with it the whole `montanifarms.com` domain, every domain member,
docker01 (and its GPU attachment, portal database and volumes), ESXi and the Horizon VMs. The
older version of this runbook suggested `tofu destroy -auto-approve && tofu apply -auto-approve`;
do not do that. Never use `-auto-approve` on a destroy.

Allowed pattern: `tofu plan` first and read it; then `tofu apply -replace=<address>` for one VM.

### 2.3 — Rebuild one VM safely

```bash
cd infra/opentofu
cp terraform.tfstate "terraform.tfstate.$(date +%Y%m%d-%H%M%S).bak"

# 1. Plan the replacement and read it
tofu plan -replace=proxmox_virtual_environment_vm.tool01 \
          -replace=time_sleep.tool01_boot_wait -replace=time_sleep.tool01_join_wait
```

**Expected plan:** each `-replace` address is shown as `-/+ ... (replace requested)`, the
`null_resource.tool01_setup`, `tool01_verify` and (if enabled) `tool01_deploy_toolserver` resources are
replaced because their trigger `mac_addr` changes with the new VM, and the summary reads
`Plan: N to add, 0 to change, N to destroy`. **If any other VM, or `dc01`, appears, stop.**

```bash
# 2. Apply the same addresses (answer yes only after checking the plan)
tofu apply -replace=proxmox_virtual_environment_vm.tool01 \
           -replace=time_sleep.tool01_boot_wait -replace=time_sleep.tool01_join_wait
```

Why the extra `time_sleep` addresses: a `time_sleep` that is not replaced does not wait again, so the
setup step would start before the new VM has finished its first boot.

Per VM, the addresses to replace together:

| VM | Addresses |
|---|---|
| `tool01` | `proxmox_virtual_environment_vm.tool01`, `time_sleep.tool01_boot_wait`, `time_sleep.tool01_join_wait` (setup/verify/deploy re-run through their `mac_addr` trigger). Then re-run `docker-bootstrap` (below): `toolserver_configure` re-runs because the `tool01_instance_id` output changed. |
| `dc01` | `proxmox_virtual_environment_vm.dc01`, `time_sleep.dc01_boot_wait`, `null_resource.dc01_setup`, `time_sleep.dc01_promote_wait`, `null_resource.dc01_verify` (their triggers only use `vm_id`, which stays 200, so they must be named explicitly). **A new DC is a new domain**: every member (tool01, client01, ...) must then be rebuilt, in order. |
| `docker01` | `proxmox_virtual_environment_vm.docker01`, `time_sleep.docker01_boot_wait` (`docker01_ssh_ready` re-runs through its `mac_addr` trigger). Then redeploy the stack (`make deploy-only`) and re-run the bootstrap (below). |

`-target=<address>` is the alternative when you want to build only part of a chain; `-replace` is preferred
because it keeps the rest of the graph consistent. Free the bootstrap IP first: only one Windows clone can
use `10.0.0.90` (`template_ip`) at a time, so never run two member rebuilds in parallel.

**The `docker-bootstrap` gotcha:** it has its own state, so rebuilding docker01 or TOOL01 in the root state does not
re-run it. After a TOOL01 rebuild, `tofu apply` there re-runs `toolserver_configure` (its `tool01_instance_id`
trigger reads the root output). After a docker01 rebuild, in `infra/opentofu/docker-bootstrap` either change
`deployment_tag` (this re-runs every step, `toolserver_configure` included, since a redeployed portal may
have a new CA) or force the docker01 resources:

```bash
cd infra/opentofu/docker-bootstrap
tofu plan  -replace=null_resource.portal_admin_password -replace=null_resource.llm_model_upload -replace=null_resource.docker_bootstrap
tofu apply -replace=null_resource.portal_admin_password -replace=null_resource.llm_model_upload -replace=null_resource.docker_bootstrap
```

(If you set `llm_model_url` instead of `llm_model_local_path`, there is no `llm_model_upload`; leave it out.
`portal_configure` re-runs by itself when `docker_bootstrap` or `toolserver_configure` is replaced; with a new
portal database also replace `toolserver_configure`, which registers the tool server again.) Otherwise the model upload does not re-run and the bootstrap fails at the model step
with the file missing. Check: `ssh packer@<docker01-ip> "docker compose -f /opt/praxova/docker-compose.yml exec -T llm ls -lh /models"`.

### 2.4 — Snapshots

OpenTofu does not manage snapshots, and replacing a VM deletes its snapshots. For a VM you do not want
to rebuild (for example a CA host), take Proxmox snapshots by hand before risky work:
`qm snapshot <vmid> <name> --description "<text>"`, restore with `qm rollback <vmid> <name>`. The
pattern in use is `pre-adcs-clean` (bare domain-joined server) and `post-adcs-baseline` (AD CS installed),
described in `docs/infra/AD-CS-INTEGRATION-LAB-RUNBOOK.md` for the planned `pki01` host (not in OpenTofu).
Before experiments on `dc01`, `qm snapshot 200 pre-change` is cheaper than rebuilding the domain.

### 2.5 — Rebuild the Packer template (update the base image)

Windows patches, driver updates:

```bash
# The template ID is 9000 (variable vm_id); Packer will not overwrite an existing VM with that ID.
# Destroying the template needs your go-ahead; it does not touch the VMs cloned from it:
ssh root@<proxmox-host> "qm destroy 9000"

cd infra/packer/windows-server-2022
export WINRM_PASSWORD='<BUILD_ADMIN_PASSWORD>'    # same value as winrm_password in credentials.auto.pkrvars.hcl
./build-answer-iso.sh                              # renders autounattend.pkrtpl.xml into ws2022-autounattend.iso and uploads it
packer init . && packer validate . && packer build .
```

Existing clones are unaffected; new clones use the new template. Run the three checks in
"Verify a rebuilt template on the lab" (Section 1.3) before cloning from it in earnest.

---

## Section 3: Full rebuild

Use this for a from-scratch lab. It is destructive; read Section 2.2 first, back up state, and only
run it with an explicit decision to lose every VM in the state.

**Order of operations:**

1. **Templates** (Packer): Windows Server 2022 (VM 9000) with `./build-answer-iso.sh` then `packer build` (Section 1); Ubuntu Docker host (VM 9010, dev-environment runbook Section 1); Windows 11 if you use `client01/02`.
2. **DC01** first: `tofu apply -target=null_resource.dc01_verify`. Everything else depends on the domain.
3. **TOOL01**: `tofu apply -target=null_resource.tool01_verify`, then the tool server MSI (`tool01_deploy_toolserver`, or `make build-toolserver-msi` on the Windows build host and install it). The tool server is configured in step 4, after the portal is up.
4. **docker01 and the stack**: `tofu apply -target=null_resource.docker01_ssh_ready`, then `make deploy` (images) from the repo root, and make sure the portal is unsealed (`PRAXOVA_UNSEAL_PASSPHRASE`). Then `docker-bootstrap` (`tofu apply` in `infra/opentofu/docker-bootstrap`): the portal admin password (`null_resource.portal_admin_password`, replaces the seeded admin/admin), model, agent, agent API key, and `null_resource.toolserver_configure`, which runs `configure-toolserver.ps1` on TOOL01 over SSH (portal registration, tool-server API key, TLS certificate from the portal CA, operation-token key, `appsettings.json`; it fails unless HTTPS health, a portal heartbeat and Test Connectivity succeed). Set `tool01_admin_password` (= root `windows_admin_password`) in `docker-bootstrap/terraform.tfvars`; optional: `toolserver_configure_enabled` (default `true`), `toolserver_name` (default `tool01`), `toolserver_ca_fingerprint`.
   - **Once, before the first run:** the root outputs it reads must exist in the root state: `tofu apply -refresh-only` in `infra/opentofu` (or any root apply after the outputs were added).
   - **While `null_resource.docker_bootstrap` is tainted** (known drift), run the tool server step alone: `tofu apply -target=null_resource.toolserver_configure` in `infra/opentofu/docker-bootstrap`.
   - Last, `null_resource.portal_configure` (`portal.tf`) configures the portal through its API: the `local-llm` and `servicenow` service accounts (ServiceNow credentials stored encrypted in the portal), the agent's accounts and assignment group (`agent_assignment_group`, default `Help Desk`), the AD service account `svc-praxova` with its password and the tool server's capability mappings (`toolserver_capabilities`), then each account's connectivity test and an agent restart. It fails if the LLM or ServiceNow test fails; the AD test is a warning. Required in `docker-bootstrap/terraform.tfvars`: `servicenow_instance_url`, `servicenow_username`, `servicenow_password`, `ad_service_account_password`.
   - Still manual: creating `svc-praxova` in AD and DC01 LDAPS (`docs/DEPLOYMENT.md` "Active Directory Service Account"); no portal UI steps remain.

   The agent then polls ServiceNow; verify with `docs/DEPLOYMENT.md` Section 8.
5. **Optional**: `client01`, `client02`, `esxi01`/vCenter, Horizon VMs.

**Delete everything in the root state** (only for a deliberate full teardown; the templates 9000/9010 are not
in OpenTofu state and survive):

```bash
cd infra/opentofu
tofu plan -destroy            # read the whole list; it will name every VM
tofu destroy                  # asks for confirmation; do not use -auto-approve
```

Total time from zero: about 45-75 minutes for the domain (Windows install, updates, DC promotion), plus
the container build and model transfer for docker01.

---

## File Reference

### Packer Directory (`infra/packer/windows-server-2022/`)

| File | Purpose |
|------|---------|
| `windows-server-2022.pkr.hcl` | Main Packer template (uses pre-built ISO, includes Windows Update) |
| `variables.pkr.hcl` | Variable declarations with defaults |
| `credentials.auto.pkrvars.hcl` | Secrets — auto-loaded, gitignored |
| `autounattend.pkrtpl.xml` | Windows unattended install answer file (build IP, build-time WinRM); rendered by `build-answer-iso.sh` |
| `sysprep-unattend.pkrtpl.xml` | Post-clone OOBE answer file (bootstrap IP, Administrator password, WinRM); rendered by `templatefile()` in the build |
| `build-answer-iso.sh` | Builds and uploads the autounattend ISO to Proxmox |
| `scripts/install-virtio-guest-agent.ps1` | VirtIO guest agent install (used by the Packer build and the answer ISO) |
| `scripts/install-virtio.ps1` | Alternate VirtIO driver + guest tools installer (not referenced by the template) |
| `scripts/enable-winrm.ps1` | WinRM configuration (used in autounattend ISO) |
| `../shared/install-openssh-server.ps1` | OpenSSH Server for OpenTofu's SSH connections (both Windows templates); `sshd` Automatic but not started, so no host keys in the template |
| `scripts/sysprep.ps1` | Last guest provisioner: moves the answer file into Panther, cleans up (temp, WU cache, `sshd` host keys, event logs, defrag), starts `sysprep /generalize /oobe /shutdown` in the `PackerSysprep` scheduled task |
| `../shared/wait-for-vm-stopped.sh` | `shell-local` provisioner (both Windows templates): polls the Proxmox API until sysprep has powered the VM off |

### OpenTofu Directory (`infra/opentofu/`)

| File | Purpose |
|------|---------|
| `main.tf` | Provider config (bpg/proxmox), architecture documentation |
| `variables.tf` | All variable declarations (Proxmox, network, credentials, domain) |
| `terraform.tfvars` | Secret values — gitignored |
| `dc01.tf` | Domain Controller: clone → setup → verify |
| `windows-provisioning.tf` | Shared remote-exec commands: run a setup script with its parameters from an uploaded JSON file, and the member join checks |
| `tool01.tf`, `tool01-deploy.tf` | Tool Server VM (depends on dc01) and the MSI deployment |
| `client01.tf`, `client02.tf` | Windows 11 clients (after tool01 / client01) |
| `docker01.tf`, `docker-variables.tf` | Ubuntu Docker host (GPU), independent of the domain |
| `esxi01.tf`, `vcsa.tf`, `horizon-*.tf` | Nested ESXi/vCenter/Horizon lab |
| `docker-bootstrap/` | Separate state: model, agent registration, API key on docker01; `toolserver.tf` configures the tool server on TOOL01; `portal.tf` sets the admin password and configures the portal (service accounts, agent, capability mappings) |
| `outputs.tf` | Environment summary output; `tool01_ip`, `tool01_fqdn`, `tool01_instance_id`, `ad_domain` are read by `docker-bootstrap/toolserver.tf` (`ad_domain` also by `portal.tf`) |
| `scripts/setup-dc.ps1` | Three-phase DC promotion (install role → rename/re-IP → promote → cleanup) |
| `scripts/setup-member.ps1` | Three-phase domain join (rename/re-IP → DNS wait → join) |

---

## IP Address Map

| Host | IP | VM ID | Role |
|------|----|-------|------|
| Proxmox | 10.0.0.2 | — | Hypervisor |
| Gateway | 10.0.0.1 | — | Network gateway |
| Clone bootstrap IP (`template_ip` / `clone_bootstrap_ip`) | 10.0.0.90 | — | Temporary IP of every fresh Windows clone until setup moves it |
| WS2022 build IP (`build_ip`) | 10.0.0.250 | 9000 | Only during the Packer build of the WS2022 template |
| DC01 | 10.0.0.200 | 200 | Domain Controller (AD DS + DNS) |
| TOOL01 | 10.0.0.201 | 201 | Domain member server |
| docker01 (`docker01_ip`) | 10.0.0.51 | 110 | Docker host: portal, agent and llama.cpp LLM server run here as containers (portal on 5000/5001) |

---

## Credentials Reference

| Context | Username | Password | Notes |
|---------|----------|----------|-------|
| Proxmox API | `tofu@pve!automation` | Token UUID in tfvars | Used by both Packer and Tofu |
| Packer WinRM (build) | `Administrator` | `<WINRM_PASSWORD>` | Only during template build |
| Template/Clone SSH (OpenTofu) and WinRM | `Administrator` | Packer `winrm_password` = OpenTofu `windows_admin_password` | Baked into the sysprep answer file |
| AD DSRM | — | `<LAB_PASSWORD>` | Directory Services Restore Mode |
| Domain Admin | `MONTANIFARMS\Administrator` | `<LAB_PASSWORD>` | After DC promotion |

**⚠️ All passwords are lab-only defaults. Change for any non-isolated environment.**

---

## Troubleshooting

**Setup: "Windows could not apply the unattend answer file's &lt;DiskConfiguration&gt; setting"**
- WinPE did not load the VirtIO SCSI driver, so there is no disk 0. Check that the VirtIO ISO is attached (`ide3`) and that `virtio_iso` names an ISO that has `vioscsi\2k22\amd64`.
- On the stuck VM, press Shift+F10 and run `diskpart`, then `list disk` (is there a disk?) and `list volume` (which letter is the VirtIO CD?). `X:\Windows\Panther\setupact.log` shows which driver paths Setup tried.
- After changing `autounattend.pkrtpl.xml`, re-run `./build-answer-iso.sh`: the build uses the uploaded ISO, not the file in the repo.

**Setup: "Windows could not parse or process unattend answer file [D:\autounattend.xml] for pass [windowsPE]"**
- Setup's schema validation rejected a windowsPE component. Shift+F10, then `find /i "error" X:\Windows\Panther\setuperr.log` (WinPE has `find`, not `findstr`) names it in an "SMI data results dump" line.
- Seen with `Microsoft-Windows-PnpCustomizationsWinPE` missing `versionScope="nonSxS"` ("The versionScope attribute of component is not defined or is empty"). Every `<component>` needs it.

**Setup: "Windows could not parse or process unattend answer file [C:\Windows\Panther\unattend.xml] for pass [oobeSystem]. A component or setting specified in the answer file does not exist."**
- During the template build this is still `autounattend.xml`: Setup caches it as `C:\Windows\Panther\unattend.xml` after WinPE. Packer has not reached sysprep yet (WinRM only starts after this pass). On a clone, the same path holds `sysprep-unattend.xml`.
- An element name is not in the schema for that pass. Shift+F10, then `find /i "error" C:\Windows\Panther\setuperr.log`.
- Seen with `<AutoLogon><Count>` in the WS2022 answer file; the setting is `LogonCount`.

**Packer: `dial tcp <build_ip>:5985: connect: no route to host` right after "Running sysprep"**
- A template that still waits for sysprep over WinRM: `/generalize` removed the build IP mid-run. Current templates start sysprep in a scheduled task and wait through the Proxmox API instead (Section 1.3, "Why sysprep").

**Packer: `VM <id> still running after 1800s. Sysprep probably failed`**
- Sysprep did not shut the VM down. On the VM console, read `C:\Windows\System32\Sysprep\Panther\setuperr.log` (and `setupact.log`). Windows 11's usual cause is an Appx package installed for one user but not provisioned for all.
- `Proxmox API query failed` lines mean the Packer host could not reach `proxmox_url` or the token lacks `VM.Audit` on the VM.
- Packer deletes the failed VM on exit; rerun with `-on-error=abort` to keep it for inspection.

**Packer: `Add-WindowsCapability failed: Access is denied` (install-openssh-server.ps1)**
- Windows Update, where the OpenSSH Server payload comes from, refuses a remote WinRM session. The provisioner must set `elevated_user`/`elevated_password` so Packer runs it through a scheduled task as a local logon (both templates do). A `NotPresent` state with any other error usually means the build VM cannot reach Windows Update (check `BUILD_DNS`).

**Packer can't connect via WinRM**
- Verify nothing else is using the build IP (`10.0.0.250` for WS2022; `10.0.0.90` for Windows 11)
- Check that the autounattend ISO is current (`build-answer-iso.sh`)
- Look at the VM console in Proxmox — is it stuck at OOBE?
- Increase `winrm_timeout` if Windows is slow to configure

**Tofu: `''C:' is not recognized as an internal or external command` from remote-exec**
- OpenTofu 1.13.x runs the uploaded script as `'C:/windows/temp/terraform_N.cmd'` (POSIX quoting, opentofu/opentofu#4330, applied even with `target_platform = "windows"`), which `cmd.exe` cannot parse. `main.tf` pins `< 1.13.0` for this reason (in a `language { compatible_with { opentofu = ... } }` block: OpenTofu 1.13 ignores `terraform.required_version` in `.tf` files); install 1.12.13 (apt: `sudo apt install tofu=1.12.13 && sudo apt-mark hold tofu`). Switching `sshd` to PowerShell does not help: PowerShell prints the quoted path instead of running it.

**Tofu: `Provisioners no longer support WinRM`**
- OpenTofu 1.13 dropped the `winrm` connection type. The `.tf` files now use `type = "ssh"` with `target_platform = "windows"`; this error means an older checkout.

**Tofu can't connect to clone at .90**
- Only one clone can use `.90` at a time — check for leftover VMs
- OpenTofu connects over SSH (port 22). A template built before OpenSSH was added (2026-12-09) has no `sshd`, so the connection times out after 10 minutes: rebuild the template, then recreate the clone (`tofu apply -replace=proxmox_virtual_environment_vm.<vm>`). Check from the workstation with `ssh Administrator@10.0.0.90 hostname`
- The template must be generalized: a WS2022 template built before sysprep was added boots clones on the build IP (`10.0.0.250`). Rebuild it (Section 2.5)
- The `time_sleep` may be too short for your hardware — increase `create_duration`
- Check Proxmox console: is the clone still in OOBE?

**DC promotion fails**
- Check `C:\setup\phase2b.log` on DC01 for errors
- AD DS role must be installed before promotion (Phase 1 handles this)
- DNS must be reachable for forest creation

**TOOL01 can't join domain**
- `tool01_verify` fails with `TOOL01 did not join the domain within 15 minutes` or `TOOL01 is not joined`
- Check `C:\setup\phase2b.log` on TOOL01
- `The user name or password is incorrect`: the domain Administrator password differs from `windows_admin_password` (DC01 was promoted with an older value). Make them equal, then restart TOOL01; the `Member-Phase2b` task is still registered and retries the join at boot
- Verify DC01 is fully promoted: `Get-ADDomainController` on DC01
- Verify DNS: from TOOL01, `Resolve-DnsName montanifarms.com -Server 10.0.0.200`
- The `time_sleep` after DC01 may need to be longer if AD takes time to stabilize

**State drift / orphaned VMs**
- If Tofu state doesn't match reality: `tofu state list` to see what's tracked
- Remove orphaned state: `tofu state rm <resource>`
- Delete orphaned VMs from Proxmox UI, then `tofu apply` to recreate

---

## Design Decisions

**Why SSH for OpenTofu but WinRM for Packer?**
OpenTofu 1.13 removed the `winrm` connection type from provisioners (its client libraries are unmaintained), so the `null_resource` provisioners connect over SSH (`type = "ssh"`, `target_platform = "windows"`; `sshd`'s default shell stays `cmd.exe`, which is what remote-exec's `.cmd` scripts need). OpenTofu itself is pinned to 1.12.x for now, because 1.13's `remote-exec` quotes the script path for a POSIX shell, which breaks `cmd.exe` (see Troubleshooting); 1.12 supports both WinRM and SSH, and SSH keeps the path open to 1.13+. Packer's WinRM communicator is unaffected, so the template build still uses WinRM; the template only adds the OpenSSH Server for its clones. `file` provisioner destinations use forward slashes (`C:/setup/...`) and the directory must already exist, so the first remote-exec creates `C:\setup`.

**Why three-phase scheduled tasks instead of inline remote commands?**
Windows operations like computer rename and DC promotion require reboots. SSH (formerly WinRM) connections drop during reboot, and Tofu can't reconnect to a new IP. Scheduled tasks run autonomously across reboots, then Tofu reconnects at the final IP to verify.

**How does Setup see the VirtIO SCSI disk?**
Windows Server 2022 has no inbox VirtIO storage driver, so the WS2022 template (like Windows 11) loads `vioscsi` in WinPE: the VirtIO ISO is on `ide3`, so WinPE sees three CD-ROMs on `D:` (answer ISO), `E:` and `F:`, and `autounattend.pkrtpl.xml` lists `vioscsi\2k22\amd64` on `D:`–`F:`. The `PnpCustomizationsWinPE` component needs `versionScope="nonSxS"` like every other component; without it Setup rejects the windowsPE pass. The remaining VirtIO drivers and the QEMU guest agent are installed after boot by `install-virtio-guest-agent.ps1`, which fails the build if it cannot find them (the guest agent is needed for Packer's final shutdown).

**Why e1000 NIC instead of VirtIO?**
Same reason — Windows has a native e1000 driver. VirtIO network drivers are installed by the provisioner after boot. For a lab environment the performance difference is negligible.

**Why a pre-built autounattend ISO?**
Packer's `cd_content` / `cd_files` approach creates ISOs on the fly, but Windows PE can't always find them depending on the drive letter assignment. Pre-building with `genisoimage` and the OEMDRV volume label is reliable.

**Why static IP in sysprep-unattend.xml?**
Proxmox doesn't have a guest customization mechanism like vSphere. Without the QEMU Guest Agent running (it starts after boot), there's no way to inject IP configuration. The sysprep answer file sets the bootstrap IP (`clone_bootstrap_ip`, `.90`) so Tofu knows where to find each clone, then the setup scripts change it to the final IP. Per-clone IP injection (cloudbase-init or similar) is being decided in the deployment-architecture ADR.
