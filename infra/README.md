# Praxova Lab Infrastructure

Infrastructure-as-code (Packer templates and OpenTofu configs) for the Praxova
lab on Proxmox VE (plus a nested vSphere/Horizon lab). Everything here is
parameterised: the committed defaults describe the **reference lab**
(`10.0.0.0/24`, domain `montanifarms.com`, Proxmox at `10.0.0.2`); put your own
values in the gitignored files described below.

---

## Quickstart

### Prerequisites

- Proxmox VE 8.x with API access, a storage pool for VM disks and one for ISOs
- [OpenTofu](https://opentofu.org) >= 1.12 and < 1.13 (tested with 1.12.13; see below) and [Packer](https://www.packer.io) >= 1.10 (tested with 1.16)
- `genisoimage` and SSH/SCP access to the Proxmox host (answer-file ISOs for the Windows and ESXi templates)
- Install media uploaded to Proxmox: Windows Server 2022 / Windows 11 ISOs, the VirtIO driver ISO, Ubuntu 24.04 live-server ISO

### Proxmox API token

Create a dedicated user and token (Datacenter → Permissions), e.g. user `packer@pve`,
token `packer-token`, with **Privilege Separation off** or a role granted on `/`
containing at least: `VM.Allocate VM.Clone VM.Config.CPU VM.Config.Cloudinit VM.Config.Disk
VM.Config.HWType VM.Config.Memory VM.Config.Network VM.Config.Options VM.Console VM.Monitor
VM.PowerMgmt VM.Audit VM.GuestAgent.Audit Datastore.AllocateSpace Datastore.AllocateTemplate
Datastore.Audit Sys.Audit SDN.Use Pool.Audit`. Hardware-mapping (e.g. GPU passthrough) needs `Mapping.Use`
and `Sys.Modify`. The token ID looks like `packer@pve!packer-token`; the secret is shown once.

### Configure

```bash
# Packer: per template
cd packer/<template>
cp credentials.auto.pkrvars.hcl.example credentials.auto.pkrvars.hcl   # secrets + connection
$EDITOR credentials.auto.pkrvars.hcl

# OpenTofu
cd opentofu && cp terraform.tfvars.example terraform.tfvars && $EDITOR terraform.tfvars
cd docker-bootstrap && cp terraform.tfvars.example terraform.tfvars && $EDITOR terraform.tfvars
```

Windows and ESXi templates use a pre-built answer-file ISO rendered from a template
(`autounattend.pkrtpl.xml`, `ks.cfg.tpl`) so no password is stored in a tracked file:
`WINRM_PASSWORD='...' ./build-answer-iso.sh` (Windows) or `ROOT_PASSWORD='...' ./build-ks-iso.sh` (ESXi).
The value must equal the password in `credentials.auto.pkrvars.hcl`.

The Proxmox Windows templates (`windows-server-2022`, `windows-11`) are generalized with sysprep. Their
post-clone answer file (`sysprep-unattend.pkrtpl.xml`, rendered by `templatefile()`) bakes in Packer
`winrm_password` and `clone_bootstrap_ip`, which must equal OpenTofu `windows_admin_password` and
`template_ip`. Sysprep shuts the build VM down itself; a `shell-local` step
(`packer/shared/wait-for-vm-stopped.sh`, needs `bash` and `curl` on the Packer host) waits for that
through the Proxmox API before Packer converts the VM. See the Windows runbook, Section 1.3.
Both templates also install the OpenSSH Server (`packer/shared/install-openssh-server.ps1`): OpenTofu 1.13
dropped WinRM provisioners, so the Windows `null_resource`s connect to clones over SSH. Packer itself still
builds over WinRM. OpenTofu is pinned below 1.13 (the `language` block in `opentofu/main.tf`): 1.13 quotes `remote-exec`'s script path POSIX-style even for `target_platform = "windows"` (opentofu/opentofu#4330), and `cmd.exe` cannot run it. Use 1.12.13.

### Build order

1. **Packer templates** (`packer init . && packer validate . && packer build .` in each template dir you need).
2. **OpenTofu** lab: `cd opentofu && tofu init && tofu plan`, then apply in stages with `-target` (the root state holds every VM; see `docs/infra/PRAXOVA-WINDOWS-INFRA-RUNBOOK.md` Sections 1.5 and 2).
3. **docker-bootstrap**: `cd opentofu/docker-bootstrap && tofu init && tofu apply` once the docker host is up.

### State and secrets

OpenTofu state is **local**, contains decrypted credentials, and must never be committed
(`*.tfstate*`, `terraform.tfvars`, `credentials.*` and `*.auto.pkrvars.hcl` are gitignored, and
gitleaks runs in pre-commit and CI). Back state up out-of-band. `.terraform.lock.hcl` **is** tracked.


---

## Contents

```
infra/
├── README.md                          ← You are here
├── PRAXOVA-WINDOWS-INFRA-RUNBOOK.md   ← stub pointing at docs/infra/
├── packer/
│   ├── windows-server-2022/           ← AD DC and Tool Server base image (Proxmox)
│   ├── windows-11/                    ← Windows 11 base image (Proxmox)
│   ├── w11_vsphere/                   ← Windows 11 VDI gold image for Horizon (vSphere)
│   ├── ubuntu-docker-host/            ← Docker host base image
│   └── esxi-8/                        ← Nested ESXi 8 (for vSphere lab inside Proxmox)
└── opentofu/
    ├── main.tf, variables.tf, ...     ← Top-level module: DC01, TOOL01, docker01, clients, ESXi/vCenter, Horizon
    ├── docker-bootstrap/              ← Sub-module: bootstrap a fresh docker host
    ├── vcsa/                          ← vCenter deploy spec
    └── scripts/                       ← PowerShell + bash provisioners
```

---

## Per-template / per-module documentation

| Path | Doc | What it builds |
|---|---|---|
| `packer/windows-server-2022/` | [`docs/infra/PRAXOVA-WINDOWS-INFRA-RUNBOOK.md`](../docs/infra/PRAXOVA-WINDOWS-INFRA-RUNBOOK.md) | WS2022 base image + DC/member deploy via OpenTofu |
| `packer/w11_vsphere/` | [`packer/w11_vsphere/README.md`](packer/w11_vsphere/README.md) | Windows 11 VDI gold image for Horizon (vSphere builder) |
| `packer/ubuntu-docker-host/` | [`packer/ubuntu-docker-host/BUILD-REFERENCE.md`](packer/ubuntu-docker-host/BUILD-REFERENCE.md) | Ubuntu image with Docker, NVIDIA tooling, hardening |
| `packer/windows-11/` | _(no runbook yet)_ | Windows 11 base image (Proxmox) |
| `packer/esxi-8/` | _(no runbook yet)_ | Nested ESXi 8 |
| `opentofu/` | [`docs/infra/PRAXOVA-WINDOWS-INFRA-RUNBOOK.md` §1.4–§3](../docs/infra/PRAXOVA-WINDOWS-INFRA-RUNBOOK.md) | DC01, TOOL01, docker01, Horizon CS, vCenter |
| `opentofu/docker-bootstrap/` | [`docs/infra/PRAXOVA-WINDOWS-INFRA-RUNBOOK.md` §2.3](../docs/infra/PRAXOVA-WINDOWS-INFRA-RUNBOOK.md) | Standalone bootstrap of a Docker host |

---

## IP map (lab)

| Host | IP | VM ID | Role |
|---|---|---|---|
| Proxmox | 10.0.0.2 | — | Hypervisor |
| Gateway | 10.0.0.1 | — | Network gateway |
| Clone bootstrap IP | 10.0.0.90 | — | Temporary IP of every fresh Windows clone during setup (Packer `clone_bootstrap_ip` = OpenTofu `template_ip`; clones are created one at a time) |
| WS2022 build IP | 10.0.0.250 | — | Only while Packer builds the WS2022 template (`build_ip`) |
| docker01 | 10.0.0.51 | 110 | Ubuntu Docker host — runs the Praxova stack |
| DC01 | 10.0.0.200 | 200 | Domain Controller (AD DS + DNS) for `montanifarms.com` |
| TOOL01 | 10.0.0.201 | 201 | Domain member — Windows tool server (AD operations) |

---

## Conventions

- **Secrets** live in `credentials.auto.pkrvars.hcl` and `terraform.tfvars`. All gitignored. Track only the `.example` variants. Retired variants live in `archive/`.
- **Build artifacts** (`output-*/`, `*.ova`, `*.iso`, `installers/`) are gitignored. Re-download originals; rebuild artifacts.
- **State** (`terraform.tfstate*`, `.terraform/`) is gitignored — local-only and contains decrypted credentials.
- **Scripts** in `scripts/` subdirectories run inside guest VMs (PowerShell on Windows, bash on Linux). Treat them as the contract between the template/module and the guest.

---

## Quick reference

```bash
# Build a Packer template (e.g., w11_vsphere)
cd packer/w11_vsphere
cp credentials.auto.pkrvars.hcl.example credentials.auto.pkrvars.hcl
# fill in vCenter creds
packer init . && packer build .

# Deploy the OpenTofu stack
cd opentofu
cp terraform.tfvars.example terraform.tfvars
# fill in Proxmox/vCenter creds
tofu init
tofu plan
# Apply in stages with -target and never with -auto-approve: see docs/infra/PRAXOVA-WINDOWS-INFRA-RUNBOOK.md
```

For the Windows Server 2022 + AD lab, see the dedicated runbook:
[`docs/infra/PRAXOVA-WINDOWS-INFRA-RUNBOOK.md`](../docs/infra/PRAXOVA-WINDOWS-INFRA-RUNBOOK.md), and for the Docker host
[`docs/infra/PRAXOVA-DEV-ENVIRONMENT-RUNBOOK.md`](../docs/infra/PRAXOVA-DEV-ENVIRONMENT-RUNBOOK.md).
