# Praxova Agent Framework — Full Dev Environment Runbook

**Scope:** Ubuntu Docker host (Packer template) → Container build pipeline → Deployed Praxova stack  
**Last Updated:** 2026-02-21  
**Infra Path:** `/home/alton/projects/praxova-agent-framework/`  
**Related:** `docs/infra/PRAXOVA-WINDOWS-INFRA-RUNBOOK.md` (Windows DC + TOOL01)

---

## Architecture Overview

```
┌──────────────────────────────────────────────────────────────────────┐
│                        Proxmox (pia-dev, 10.0.0.2)                  │
│                                                                      │
│  ┌───────────────┐    ┌──────────────┐    ┌──────────────────────┐  │
│  │  Win Template  │    │   DC01        │    │  Ubuntu Docker Host  │  │
│  │  VM 9000       │───▶│   VM 200      │    │  VM 9010 (template)  │  │
│  │  (WS2022 Base) │    │   10.0.0.200  │    │  VM 110 (clone)      │  │
│  └───────────────┘    │   AD + DNS    │    │  10.0.0.51           │  │
│                        └──────────────┘    │  Docker CE + NVIDIA  │  │
│  ┌───────────────┐    ┌──────────────┐    │  Container Toolkit   │  │
│  │  Ubuntu Tmpl   │    │   TOOL01      │    │  GPU: Titan Xp 12GB  │  │
│  │  VM 9010       │───▶│   VM 201      │    └──────────────────────┘  │
│  │  (Ubuntu 24.04)│    │   10.0.0.201  │                              │
│  └───────────────┘    │   Domain Mbr  │                              │
│                        └──────────────┘                              │
│                                                                      │
│  Domain: montanifarms.com   NetBIOS: MONTANIFARMS                   │
│  Gateway: 10.0.0.1                                                   │
└──────────────────────────────────────────────────────────────────────┘

┌──────────────────────────────────────────────────────────────────────┐
│                 Dev Workstation (10.0.0.10, Ubuntu 22.04)            │
│                 Ryzen 9 7950X · 128GB RAM · RTX 5080                 │
│                                                                      │
│  ┌─────────────────────┐  ┌──────────────────┐  ┌───────────────┐  │
│  │  praxova-admin-portal│  │praxova-agent-    │  │praxova-llm    │  │
│  │  ports 5000/5001     │  │helpdesk-01       │  │port 8443 (TLS)│  │
│  │  (Blazor + REST API) │  │(Python/Griptape) │  │(llama.cpp)    │  │
│  └─────────────────────┘  └──────────────────┘  └───────────────┘  │
│                    All on praxova-net (praxova-network)                │
└──────────────────────────────────────────────────────────────────────┘
```

**Pipeline summary:**  
Ubuntu ISO → Packer template (VM 9010) → Clone to VM 110 (docker01) → GPU passthrough attached → `build-containers.sh` builds and saves image tarballs → `deploy-containers.sh` rsync + loads images → `docker compose up -d`

---

## Prerequisites

Values marked "reference lab" are examples from the maintainer's lab (`10.0.0.0/24`, Proxmox at
`10.0.0.2`, node `pia-dev`); every one of them is a variable you can change (see the variable named in
each step).

**On the workstation that runs Packer/OpenTofu/Make (Linux):**
- Packer >= 1.9 (the `proxmox` plugin is installed by `packer init`), OpenTofu >= 1.11, Docker CE + Compose plugin, `rsync`, `ssh`, `git`.
- An SSH key pair (`~/.ssh/id_ed25519`). OpenTofu installs your public key on docker01 (`docker_ssh_public_key`); `make deploy*` and `make pull-model` use it.
- Check: `packer version && tofu version && docker compose version && rsync --version | head -1`

**On Proxmox VE (reference lab: node `pia-dev`; the node name is `proxmox_node` in both Packer and OpenTofu, and their defaults differ (`pve` vs `pia-dev`), so always set it explicitly):**
- ISOs in the ISO storage (`iso_storage_pool`, default `local`): `ubuntu-24.04.4-live-server-amd64.iso` (variable `iso_file`; Ubuntu 24.04 LTS live server). For Windows templates also see the Windows runbook.
- A Proxmox API token for Packer (variables `proxmox_token_id` / `proxmox_token_secret`) and one for OpenTofu, with permission to create, clone and configure VMs and to allocate disk on the target storages (`vm_storage`, default `local-lvm`; `bridge`, default `vmbr0`). The exact privilege list is in `infra/README.md` (Proxmox API token).
- The GPU prepared for passthrough and a PCI **resource mapping** for it, named by OpenTofu `docker_gpu_mapping` (reference lab: `nvidia2`; Section 8).
- Check: Proxmox web UI > Datacenter > Storage lists the ISO; `ssh root@<proxmox-host> "qm list"` works.

---

## Section 1: Build the Ubuntu Docker Host Template

Use this when the template (VM ID 9010) does not exist. The template is the base image for docker01
(`infra/opentofu/docker01.tf` clones it).

### 1.1 — Set Up Packer Credentials

```bash
cd infra/packer/ubuntu-docker-host
cp credentials.auto.pkrvars.hcl.example credentials.auto.pkrvars.hcl   # gitignored; Packer auto-loads *.auto.pkrvars.hcl
# edit the copy: set the real values
```

| Variable | Meaning | Reference lab example |
|---|---|---|
| `proxmox_url` | Proxmox API URL | `https://10.0.0.2:8006/api2/json` |
| `proxmox_token_id` | API token ID | `packer@pve!packer-token` |
| `proxmox_token_secret` | API token secret (never commit) | (secret) |
| `proxmox_node` | Node that builds the template (must be your real node name) | `pia-dev` |
| `ssh_password` (optional) | Build-time password of the throwaway `packer` user; must match the hash in `http/user-data` | `packer` (default) |

Non-secret settings are in the tracked `ubuntu-docker-host.pkrvars.hcl` and the variable defaults in
`ubuntu-docker-host.pkr.hcl`: `vm_id` 9010, `vm_name` `ubuntu-docker-template`, `iso_file`,
`vm_storage` `local-lvm`, `disk_size` 60G, `cores` 4, `memory` 16384, `bridge` `vmbr0`,
`iso_storage_pool` `local`, `build_ip` `10.0.0.50`, `proxmox_skip_tls` true.

**Build network:** the VM is built with the static IP **`10.0.0.50/24`** (gateway `10.0.0.1`), set in
`http/user-data` and the `build_ip` variable. The two must agree. If your network differs, edit both.
The workstation must be able to reach that address.

### 1.2 — Initialize and Build

```bash
cd infra/packer/ubuntu-docker-host
packer init .
packer validate -var-file="ubuntu-docker-host.pkrvars.hcl" .
# Check: prints "The configuration is valid."

packer build -var-file="ubuntu-docker-host.pkrvars.hcl" .      # 10-20 minutes; needs the user's go-ahead in agent sessions
# Check: ends with "Build 'ubuntu-docker-host.proxmox-iso.ubuntu-docker' finished" and VM 9010 appears as a template in Proxmox
```

What the build does (from `ubuntu-docker-host.pkr.hcl`):

1. Creates VM `vm_id` (9010): SeaBIOS, q35, `cores` 4, `memory` 16384 MB, `disk_size` 60G on `vm_storage`, a cloud-init drive, the Ubuntu ISO and a `cidata` CD with `http/user-data` + `http/meta-data` (autoinstall).
2. Autoinstall: LVM layout, user `packer`, SSH with password auth, static IP `10.0.0.50`.
3. Provisioners over SSH: apt upgrade + guest agent, `setup-docker.sh` (Docker CE, Compose plugin, `rsync`, `/opt/praxova`), `setup-nvidia.sh` (`nvidia-driver-550`, NVIDIA Container Toolkit, Docker NVIDIA runtime), `harden.sh` (writes `PasswordAuthentication no` to `sshd_config`, installs unattended-upgrades and ufw without enabling it), `cleanup.sh` (cloud-init reset, machine-id, SSH host keys).
4. Converts the VM to a template.

There is no GPU in the VM during the build; the driver compiles anyway and loads when passthrough is attached to a clone.

**SSH login on clones:** `harden.sh` writes `PasswordAuthentication no`, but the autoinstall's
`allow-pw: true` drop-in can override it, and OpenTofu (`docker01.tf`, `docker-bootstrap`) logs in
to docker01 with a **password**. Check on a clone which one applies:
`ssh -o PubkeyAuthentication=no packer@<docker01-ip> true` (succeeds = password login is enabled).
Moving the bootstrap to key login is planned.

### 1.3 — Key Template Attributes

- **VM ID:** 9010 (`vm_id`; OpenTofu variable `docker_template_vm_id` must match)
- **Template name:** `ubuntu-docker-template` (`vm_name`)
- **OS:** Ubuntu 24.04 LTS; 4 cores, 16 GB RAM, 60 GB disk
- **Pre-installed:** Docker CE, Compose plugin, NVIDIA driver 550, NVIDIA Container Toolkit, `rsync`, `qemu-guest-agent`
- **Cloud-init drive:** yes (`cloud_init = true`), used by OpenTofu to set IP and hostname on clones

### 1.4 — Other Packer templates (answer-ISO flow)

| Directory | Template | Needs |
|---|---|---|
| `windows-server-2022/` | Windows Server 2022 Core (VM 9000, `ws2022-core-template`) | `./build-answer-iso.sh` with env `WINRM_PASSWORD` (must equal `winrm_password` in `credentials.auto.pkrvars.hcl`) |
| `windows-11/` | Windows 11 | `./build-answer-iso.sh` with `WINRM_PASSWORD` |
| `esxi-8/` | ESXi 8 | `./build-ks-iso.sh` with env `ROOT_PASSWORD` (= `root_password` in its credentials file) |
| `w11_vsphere/` | Windows 11 VDI (vSphere) | `templatefile()` into `floppy_content`, no ISO step |

The answer ISO (`ws2022-autounattend.iso`, `win11-autounattend.iso`, `esxi-ks.iso`) is rendered from
the `*.pkrtpl.xml` / `ks.cfg.tpl` template with `awk` and uploaded to the Proxmox ISO storage over SSH
(`PROXMOX_HOST`, default `root@10.0.0.2`; `PROXMOX_ISO_DIR`; `BUILD_IP`, default `10.0.0.250`), because
Windows PE cannot reliably read `cd_content`. Run it **before** `packer build`. Details:
`docs/infra/PRAXOVA-WINDOWS-INFRA-RUNBOOK.md`.

---

## Section 2: Clone and Configure the Docker Host VM

Use this when the template exists and you need a running Docker host. **Normal path:** `infra/opentofu/docker01.tf` clones the template (VM 110), sets the IP and attaches the GPU for you. The manual `qm` flow below is an alternative for a one-off host; do not run both for the same VM ID.

### 2.1 — Clone from Template

```bash
# On Proxmox host — clone template to new VM
ssh root@<proxmox-host>        # reference lab: root@10.0.0.2

# Clone VM 9010 → VM 110 (reference-lab name: docker01)
qm clone 9010 110 --name docker01 --full

# Inject IP configuration via cloud-init
qm set 110 --ipconfig0 ip=10.0.0.51/24,gw=10.0.0.1
qm set 110 --nameserver 8.8.8.8
qm set 110 --searchdomain local

# Attach the GPU through its PCI resource mapping (reference lab: nvidia2; see Section 8)
qm set 110 -hostpci0 mapping=nvidia2,pcie=1,x-vga=0

# Start the VM
qm start 110

# Wait ~30-60s for boot, then verify
ssh packer@10.0.0.51
```

### 2.2 — Post-Clone Fixes

Two known issues with the template that require a one-time fix on each clone until the template is rebuilt:

**Check: docker group and sudo.** `setup-docker.sh` adds `packer` to the `docker` group and `cleanup.sh`
keeps the user and sudoers, so clones normally work as is. Verify after the first login:

```bash
ssh packer@<docker01-ip>
docker ps          # expected: an empty table, no "permission denied"
sudo -n true && echo sudo-ok   # expected: sudo-ok
```

If `docker ps` is denied, fix it once: `sudo usermod -aG docker packer`, then log out and back in.
If `sudo -n` prompts, restore it: `echo 'packer ALL=(ALL) NOPASSWD:ALL' | sudo tee /etc/sudoers.d/packer`.

### 2.3 — Verify GPU Passthrough

```bash
ssh packer@10.0.0.51

# Check driver loaded
nvidia-smi

# Check Container Toolkit sees it
docker run --rm --gpus all nvidia/cuda:12.4.0-base-ubuntu22.04 nvidia-smi
```

Expected output: your GPU listed by `nvidia-smi` (reference lab: Titan Xp, 12 GB) and the same table from the CUDA container; the driver branch is 550 from the template.

---

## Section 3: Build Container Images

Use this to build fresh container images from source on your workstation.

```bash
cd ~/projects/praxova-agent-framework

# Build all images + save as tarballs (uses git describe for tag)
scripts/build-containers.sh

# Build with explicit tag
scripts/build-containers.sh v1.2.0

# Skip building the LLM server image (large CUDA build; rarely changes)
scripts/build-containers.sh --skip-llm
```

**What the script does:**
1. Builds `praxova-admin:latest` and `praxova-admin:<tag>` from `admin/dotnet/Dockerfile`
2. Builds `praxova-agent:latest` and `praxova-agent:<tag>` from `agent/Dockerfile`
3. Builds `praxova-llm:latest` (llama.cpp server with TLS) from `docker/llama-server/` (unless `--skip-llm`)
4. Saves all images as tarballs in `build/artifacts/`:
   - `praxova-admin-<tag>.tar`
   - `praxova-agent-<tag>.tar`
   - `praxova-llm-<tag>.tar` (skipped if already present)
5. Prints artifact summary with sizes and SHA256 hashes

**Quick local rebuild (no tarballs):**
```bash
docker compose build                    # Rebuild all
docker compose build admin-portal       # Portal only
docker compose build agent-helpdesk-01  # Agent only
```

---

## Section 4: Deploy Stack Locally (Workstation)

The most common development workflow. All containers run on the dev workstation.

```bash
cd ~/projects/praxova-agent-framework

# Start the full stack (uses locally built images)
docker compose up -d

# Rebuild images and start in one shot
docker compose up -d --build

# Restart just the agent (picks up .env changes, portal config)
docker restart praxova-agent-helpdesk-01

# Stop everything
docker compose down

# Full reset (wipes database, certs, PKI — see Nuke section).
# WARNING: -v also deletes praxova-llm-models (the multi-GB GGUF) and praxova-llm-certs.
# To keep the model, remove only the admin volumes instead (see Nuke section).
docker compose down -v
```

---

## Section 5: Deploy Stack to Remote Docker Host (VM 110)

Use this to test deployments on the dedicated Ubuntu Docker host with GPU passthrough.

### 5.1 — Prerequisites

- VM 110 running and reachable at `10.0.0.51`
- SSH key-based access to `packer@10.0.0.51`
- Container tarballs in `build/artifacts/` (run `build-containers.sh` first)
- `.env` file populated (see Section 6)

### 5.2 — Deploy

```bash
cd ~/projects/praxova-agent-framework

# Full deploy (portal, agent, LLM server)
scripts/deploy-containers.sh packer@10.0.0.51 <TAG>

# Skip the LLM image if already deployed
scripts/deploy-containers.sh --skip-llm packer@10.0.0.51 <TAG>

# Use a custom .env file
scripts/deploy-containers.sh packer@10.0.0.51 <TAG> /path/to/other.env
```

**What the script does:**
1. Validates that required tarballs exist locally
2. `rsync`s tarballs to `/opt/praxova/` on the remote host (resume-capable for large files)
3. Copies `docker-compose.yml` and `.env` to `/opt/praxova/`
4. SSH into remote, runs `docker load` for each image
5. `docker compose down --timeout 30` (graceful stop of old stack)
6. `docker compose up -d --no-build` (starts with loaded images)
7. Polls `http://localhost:5000/api/health/` for up to 60 seconds
8. On success, prints confirmation; on failure, dumps recent portal logs

### 5.3 — Full Deploy Sequence from Scratch

When the remote host has nothing deployed:

```bash
cd ~/projects/praxova-agent-framework

# Step 1: Build images
scripts/build-containers.sh

# Note the TAG printed at the end (or use: git describe --tags --always)
TAG=$(git describe --tags --always)

# Step 2: Deploy to VM 110
scripts/deploy-containers.sh packer@10.0.0.51 ${TAG}

# Step 3: Wait for portal to show healthy, then provision the GGUF model (exactly one of these)
make pull-model LLM_MODEL_PATH=~/models/model-Q4_K_M.gguf      # copied from this machine
# make pull-model LLM_MODEL_URL=https://huggingface.co/<org>/<repo>/resolve/main/<model>.gguf   # downloaded on the host

# Step 4: Create API key in portal UI
# Visit https://10.0.0.51:5001 (skip TLS warning or import CA)
# → API Keys → New Key → Name: test-agent, Role: Agent → Copy the key

# Step 5: Add API key to .env and redeploy agent
echo "PRAXOVA_API_KEY=prx_xxxxxxxxxxxxxxxx" >> .env
scripts/deploy-containers.sh --skip-llm packer@10.0.0.51 ${TAG}
```

---

## Section 6: Environment File (.env)

Location: `/home/alton/projects/praxova-agent-framework/.env`

Minimum required content:

```bash
# Agent API key (from portal UI → API Keys)
PRAXOVA_API_KEY=prx_xxxxxxxxxxxxxxxx

# ServiceNow PDI credentials
SERVICENOW_PASSWORD=<your-sn-password>

# Seal passphrase: REQUIRED (portal starts sealed without it). Generate: openssl rand -base64 32
PRAXOVA_UNSEAL_PASSPHRASE=<output of: openssl rand -base64 32>

# AD bind password (if portal authenticates to AD)
# PRAXOVA_AD_BIND_PASSWORD=
```

---

## Section 7: Container Stack Reference

### Services

| Service | Container Name | Image | Ports | Notes |
|---------|---------------|-------|-------|-------|
| Admin Portal | praxova-admin-portal | praxova-admin:latest | 5000 (HTTP), 5001 (HTTPS) | Blazor Server + REST API |
| Helpdesk Agent | praxova-agent-helpdesk-01 | praxova-agent:latest | — | Python/Griptape, polls portal |
| LLM server | praxova-llm | praxova-llm:latest | 8443 (TLS) | llama.cpp server, GPU-enabled, OpenAI-compatible API under `/v1` |

### Volumes

| Volume | Name | Content |
|--------|------|---------|
| admin-data | praxova-admin-data | SQLite DB, certs (incl. CA), seal keys |
| admin-logs | praxova-admin-logs | Portal log files |
| llm-models | praxova-llm-models | GGUF model (`/models/model.gguf`) |
| llm-certs | praxova-llm-certs | LLM server TLS certificate (issued by the portal CA) |

The `admin-data` volume is critical — it contains the auto-generated internal CA certificate. The agent does not mount this volume; it fetches the CA from the portal over HTTP port 5000 at startup (see Known Issues).

### Network

All services are on `praxova-network` (bridge driver). The agent reaches the portal at `http://admin-portal:5000` (bootstrap/health) and `https://admin-portal:5001` (runtime). The LLM server is at `https://llm:8443/v1`.

---

## Section 8: GPU Configuration

docker01 gets its GPU through a **Proxmox PCI resource mapping** named by the OpenTofu variable
`docker_gpu_mapping` (default `nvidia2`; `infra/opentofu/docker01.tf`: `hostpci { mapping = var.docker_gpu_mapping }`),
not a raw PCI id. Only `root@pam` can attach a raw id, and OpenTofu's API token cannot replace one.

### One-time Proxmox host setup

1. Enable IOMMU in `/etc/default/grub` (AMD example; use `intel_iommu=on` on Intel), then apply:
   `GRUB_CMDLINE_LINUX_DEFAULT="quiet amd_iommu=on iommu=pt"`, then `update-grub && update-initramfs -u`.
2. Load the VFIO modules in `/etc/modules`: `vfio vfio_iommu_type1 vfio_pci vfio_virqfd`.
3. Bind the GPU (and its audio function) to `vfio-pci` in `/etc/modprobe.d/vfio.conf`:
   `options vfio-pci ids=<vendor:device>,<vendor:device>`, and blacklist `nouveau`/`nvidia` on the host.
4. Reboot the Proxmox host.

### Find your device and create the mapping

```bash
# On the Proxmox node: find the GPU (and its audio function) and its vendor:device ids
lspci -nn | grep -i nvidia
# Example output: 09:00.0 VGA compatible controller [0300]: NVIDIA ... [10de:1b02]
#                 09:00.1 Audio device [0403]: NVIDIA ... [10de:10ef]
```

Then in the Proxmox UI: **Datacenter > Resource Mappings > PCI Devices > Add**, give it the name you
set in `docker_gpu_mapping`, select the node and the GPU device (include the audio function if it
shares the IOMMU group), and save.
Check: `pvesh get /cluster/mapping/pci/<name>` shows your node and the GPU's path, and the UI shows
"Mapping matches host data".

**Reference lab:** the node has two Titan Xp cards (ids `10de:1b02`, audio `10de:10ef`). docker01 uses
mapping `nvidia2` = `0000:09:00.0`; mapping `nvidia` = `0000:43:00` is the other card. PCI addresses
move when the cards are pulled and reseated (it happened during the 2026-12 workstation reinstall),
so after hardware work check that each mapping still says "Mapping matches host data" and points
at the card you expect.

**Resolved drift (2026-12-11):** after that reseat the live docker01 VM had been attached by the raw id
`0000:09:00`, which `tofu plan` showed as a `hostpci` change that the API token is not allowed to make
(only `root@pam` can replace a raw id). docker01 now uses mapping `nvidia2` and the plan is clean for it.
If it happens again: as `root@pam`, with docker01 shut down, `qm set 110 -hostpci0 mapping=nvidia2,pcie=1,x-vga=0`.

### Attaching the GPU to a VM

OpenTofu does it (`hostpci0`, `pcie = true`, `xvga = false`). By hand:

```bash
qm set <vmid> -hostpci0 mapping=<mapping>,pcie=1,x-vga=0
# Check inside the VM:
nvidia-smi
```

### Docker GPU Access

The NVIDIA Container Toolkit is installed in the template. Docker's `daemon.json` is configured to use the NVIDIA runtime. The `docker-compose.yml` requests GPU access for the `llm` service:

```yaml
deploy:
  resources:
    reservations:
      devices:
        - driver: nvidia
          count: 1
          capabilities: [gpu]
```

No additional configuration needed on the VM — it works automatically when the GPU is passed through.

---

## Section 9: Known Issues

### SSL Certificate Trust Bootstrap

**Status:** Resolved. The agent uses two portal URLs: `ADMIN_PORTAL_BOOTSTRAP_URL` (HTTP 5000,
startup only) and `ADMIN_PORTAL_URL` (HTTPS 5001, runtime). At startup `agent/docker-entrypoint.sh`
fetches `${ADMIN_PORTAL_BOOTSTRAP_URL}/api/pki/trust-bundle`, validates the PEM, combines it with the
system CA bundle and sets `SSL_CERT_FILE` / `REQUESTS_CA_BUNDLE` to the combined bundle. The portal
exempts that endpoint from the HTTPS redirect (`Program.cs`), and there is no shared-volume workaround
in `docker-compose.yml` any more. If the fetch fails the entrypoint warns and the HTTPS calls then
fail; check that the portal is healthy and unsealed on port 5000.

### Docker Group on Template Clones

Not a known issue: the template keeps the `packer` user in the `docker` group. See the check in Section 2.2.

---

## Section 10: Health Checks

```bash
# ── Portal ─────────────────────────────────────────────────────
curl -s http://localhost:5000/api/health/ | jq          # HTTP (workstation)
curl -sk https://localhost:5001/api/health/ | jq        # HTTPS (workstation)
curl -s http://10.0.0.51:5000/api/health/ | jq         # HTTP (VM 110)

# ── LLM server (llama.cpp, TLS) ────────────────────────────────
docker compose exec -T llm curl -sk https://localhost:8443/health
docker compose exec -T llm curl -sk https://localhost:8443/v1/models | jq '.data[].id'

# ── Container status ───────────────────────────────────────────
docker compose ps
docker compose logs -f admin-portal
docker compose logs -f agent-helpdesk-01
docker compose logs -f llm

# ── GPU from inside container (workstation) ─────────────────────
docker compose exec llm nvidia-smi

# ── GPU from VM 110 ────────────────────────────────────────────
ssh packer@10.0.0.51 "nvidia-smi"
ssh packer@10.0.0.51 "cd /opt/praxova && docker compose exec llm nvidia-smi"
```

---

## Section 11: Nuke and Rebuild

### Nuke Containers Only (keep volumes — preserve DB and certs)

```bash
docker compose down
docker compose up -d
```

### Full Reset (wipe everything — fresh portal state)

```bash
docker compose down
docker volume rm praxova-admin-data praxova-admin-logs
docker compose up -d

# Watch initialization:
docker compose logs -f admin-portal
```

After a full reset you must:
- Change the default admin password (`admin`/`admin`) at first login
- Re-create all service accounts (ServiceNow, LLM, AD) in the portal UI
- Re-generate the agent API key and update `.env`
- Re-run tool server configuration (new CA; the tool server registration and its API key are gone):
  `configure-toolserver.ps1` on TOOL01, or `null_resource.toolserver_configure` in `infra/opentofu/docker-bootstrap`
  (force it with `-replace`; see the Windows infra runbook, Section 3)

The model is in a separate volume (`praxova-llm-models`) and is NOT affected by the reset.

### Nuke the Docker Host VM (VM 110)

```bash
ssh root@10.0.0.2
qm stop 110
qm destroy 110

# Re-clone from template (see Section 2)
qm clone 9010 110 --name docker01 --full
qm set 110 --ipconfig0 ip=10.0.0.51/24,gw=10.0.0.1
qm set 110 --nameserver 8.8.8.8
qm set 110 -hostpci0 mapping=nvidia2,pcie=1,x-vga=0
qm start 110
# Normal path: let OpenTofu do this (infra/opentofu/docker01.tf, `-replace=proxmox_virtual_environment_vm.docker01`)
```

### Rebuild the Ubuntu Template (VM 9010)

Only needed when the base template itself is stale (driver updates, Ubuntu security patches, Docker version changes):

```bash
# Destroy old template
ssh root@10.0.0.2 "qm destroy 9010"

# Rebuild
cd ~/projects/praxova-agent-framework/infra/packer/ubuntu-docker-host
packer build -var-file="ubuntu-docker-host.pkrvars.hcl" .

# Re-clone and redeploy (see Sections 2 and 5)
```

---

## File Reference

### Build & Deploy Scripts (`scripts/`)

| File | Purpose |
|------|---------|
| `build-containers.sh` | Build portal + agent images, save as tarballs in `build/artifacts/` |
| `deploy-containers.sh` | rsync tarballs to remote host, load images, start stack |
| `build-toolserver.sh` | Builds .NET tool server on build01 (Windows), pulls zip back |

The tool server is configured by `tool-server/dotnet/scripts/configure-toolserver.ps1` (runs on TOOL01: portal
registration, TLS cert from the portal PKI, `appsettings.json`), which `infra/opentofu/docker-bootstrap/toolserver.tf` runs over SSH.

### Packer Directory (`infra/packer/ubuntu-docker-host/`)

| File | Purpose |
|------|---------|
| `ubuntu-docker-host.pkr.hcl` | Main Packer template (proxmox-iso builder, cloud-init, SSH) |
| `ubuntu-docker-host.pkrvars.hcl` | Non-secret settings (tracked); pass with `-var-file`. Secrets are in the auto-loaded, gitignored credentials file |
| `http/user-data` | Cloud-init autoinstall config (Ubuntu unattended install) |
| `http/meta-data` | Cloud-init meta-data (empty, required by autoinstall) |
| `scripts/setup-docker.sh` | Installs Docker CE + Compose plugin |
| `scripts/setup-nvidia.sh` | Installs nvidia-driver-550 + Container Toolkit, configures Docker daemon |
| `scripts/harden.sh` | SSH hardening, disables password auth |
| `scripts/cleanup.sh` | Removes temp files, apt cache, cloud-init state |

### Docker Compose Files

| File | Purpose |
|------|---------|
| `docker-compose.yml` | Production stack (portal, agent, LLM server; `cert` profile adds cert-agent-01 and cert-tool-server; named volumes, GPU config) |
| `docker-compose.override.yml` | Dev overrides (source mounts, DEBUG logging) — auto-applied locally |

### Build Artifacts (`build/artifacts/`)

| File | Content | Notes |
|------|---------|-------|
| `praxova-admin-<tag>.tar` | Admin portal image tarball | ~500MB, rebuilt each release |
| `praxova-agent-<tag>.tar` | Agent image tarball | ~300MB, rebuilt each release |
| `praxova-llm-<tag>.tar` | LLM server image tarball | multi-GB (CUDA), skipped if already present |

---

## IP Address Map

| Host | IP | Role |
|------|----|------|
| Proxmox | 10.0.0.2 | Hypervisor |
| Gateway | 10.0.0.1 | Network gateway |
| Dev workstation | 10.0.0.10 | Runs Packer/OpenTofu/Make; local compose stack |
| DC01 | 10.0.0.200 | Domain Controller (AD DS + DNS) |
| TOOL01 | 10.0.0.201 | Domain member server (Windows tool server) |
| docker01 | 10.0.0.51 | VM 110, GPU passthrough; runs the portal, agent and LLM containers (`docker01_ip`) |
| Ubuntu template build | 10.0.0.50 | Temporary, Packer build only (`build_ip`) |

All of these are reference-lab values; each is a variable (`docker01_ip`, `network_*`, `build_ip`, ...).

---

## Credentials Reference

| Context | Username | Password | Notes |
|---------|----------|----------|-------|
| Proxmox API (Packer) | `proxmox_token_id` | `proxmox_token_secret` in `credentials.auto.pkrvars.hcl` | Ignored by git |
| Proxmox API (OpenTofu) | see `infra/opentofu/terraform.tfvars.example` | in your `terraform.tfvars` | Ignored by git |
| Ubuntu VM SSH | `packer` | build default `packer`; on docker01 `docker_host_password` | See the SSH login note in Section 1.2 |
| Portal default | `admin` | `admin` | Must change on first login |
| ServiceNow PDI | `admin` | In `.env` | dev341394.service-now.com |

**⚠️ All passwords are lab-only defaults. Do not use in any non-isolated environment.**

---

## Troubleshooting

**Packer build stuck at boot, never connects via SSH**
- Check the Proxmox console — if you see a language selection screen, the autoinstall boot command didn't fire. Verify `http/user-data` is in the `http/` directory (not the project root) and the Packer HTTP server is reachable from the build VM.
- Verify the VM's network can reach Packer's HTTP server on your workstation.
- Check `PACKER_LOG=1` output for the boot command being sent.

**Cloud-init IP not applying on clone**
- Verify `cloud_init = true` is in the Packer template (`ubuntu-docker-host.pkr.hcl`). If a template was built without it, re-add the cloud-init drive manually: `qm set <vmid> --ide2 local-lvm:cloudinit`.
- Run `qm set <vmid> --ipconfig0 ip=...` and verify with `qm config <vmid>`.

**`docker: permission denied` on VM**
- The packer user isn't in the docker group. Fix: `sudo usermod -aG docker packer`, then log out and back in.

**Agent shows SSL certificate errors**
- The agent fetches the CA from `http://admin-portal:5000/api/pki/trust-bundle` at startup. Check that the portal is healthy and unsealed, then restart the agent: `docker compose restart agent-helpdesk-01`.
- Check the agent log for `Portal CA trusted` (see `docker compose logs agent-helpdesk-01`).

**`deploy-containers.sh` fails health check**
- Check portal logs: `ssh packer@10.0.0.51 "cd /opt/praxova && docker compose logs --tail=50 admin-portal"`
- Check that the `.env` file was transferred and has correct permissions (`chmod 600`).
- Increase the health check wait time in the script if the host is slow to initialize.

**LLM container exits immediately or is unhealthy**
- No model yet: `/models/model.gguf` must exist (see `make pull-model`).
- The GPU is not attached to the VM. Verify with `nvidia-smi` inside the VM (not inside the container). If that fails too, check vfio-pci binding on Proxmox host.
- If `nvidia-smi` works in the VM but fails inside the container, verify `daemon.json` has the NVIDIA runtime configured: `cat /etc/docker/daemon.json`

**rsync transfer interrupted**
- rsync is idempotent and resumable. Just re-run `deploy-containers.sh` — it will resume the interrupted transfer.

---

## Design Decisions

**Why tarballs instead of a registry?**
The pipeline saves images as `.tar` files and transfers them via rsync instead of pushing to a container registry. For a single-developer lab environment this eliminates the need to manage a registry service. rsync provides progress reporting and resume capability for the large LLM server image. The tradeoff is that the `build/artifacts/` directory grows if old tags aren't cleaned up.

**Why rsync instead of `docker save | ssh | docker load`?**
The LLM server image is several GB. rsync's `--append` and block-level delta detection means interrupted transfers resume from where they left off. Piping through SSH has no resume capability and would restart from zero on any interruption.

**Why fetch the CA over HTTP at startup instead of a shared volume?**
The CA is public material and the trust bundle is validated as PEM before use. Fetching it from the portal's HTTP bootstrap port keeps containers decoupled (no shared volumes) and works for agents on other hosts.

**Why build on the workstation, not on the Docker host VM?**
The workstation has significantly more CPU/RAM, faster storage, and the full development toolchain. The VM exists purely as a test target for validating GPU passthrough and deployment scripts. Building on the workstation keeps build times fast and avoids network dependency during development.

**Why cloud-init for VM configuration instead of Packer variables?**
Packer bakes a static image. Cloud-init runs at first boot after cloning, allowing per-clone configuration (IP address, hostname, SSH keys) without rebuilding the template. This matches the Proxmox clone workflow and is the standard approach for Ubuntu Server VM templates.
