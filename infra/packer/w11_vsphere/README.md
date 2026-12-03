# Windows 11 Enterprise VDI Gold Image — vSphere Packer Template

**Target:** vCenter 10.0.0.31 → ESXi 10.0.0.30 (nested in Proxmox)
**Purpose:** Horizon instant clone / linked clone / full clone gold image
**Builder:** `vsphere-iso` (Packer HashiCorp vSphere plugin)

---

## Prerequisites

### On your Linux workstation

```bash
# Packer ≥ 1.9
packer version

# If not installed:
# choco install packer (Windows) or download from:
# https://developer.hashicorp.com/packer/downloads
```

### On vCenter / ESXi

- [ ] vCenter (10.0.0.31) is accessible from your workstation
- [ ] ESXi host (10.0.0.30) is managed by vCenter
- [ ] Windows 11 Enterprise ISO uploaded to datastore (see Section 1)
- [ ] Horizon Agent installer in `installers/` directory (see Section 2)
- [ ] Network connectivity from the build VM to the internet (Chocolatey, Windows Update)

---

## Section 0: Discover Your vCenter Environment

**You need four values** from vCenter before building. Log into `https://10.0.0.31` with the vSphere Client:

### Datacenter Name
1. In the vSphere Client, click the **hamburger menu** (☰) → **Inventory**
2. The top-level item with the datacenter icon is your datacenter name
3. Default during VCSA deployment is usually `Datacenter`

### Cluster Name (if applicable)
1. Expand the datacenter in the inventory tree
2. If there's a cluster object (server stack icon), note its name
3. If the ESXi host is standalone (not in a cluster), leave `vcenter_cluster = ""` and the template will target the host directly via `esxi_host`

### Datastore Name
1. Click on the ESXi host (10.0.0.30) in the inventory tree
2. Go to the **Datastores** tab
3. Note the exact name (e.g., `datastore1`, `vsanDatastore`, etc.)

### Port Group (Network) Name
1. Click on the ESXi host in the inventory tree
2. Go to the **Networking** tab → **Virtual switches**
3. Look for the port group your VMs use (e.g., `VM Network`, `VDI-Network`, etc.)

### Update variables

Once you have these values, create your credentials file and update defaults:

```bash
cp credentials.auto.pkrvars.hcl.example credentials.auto.pkrvars.hcl
```

Edit `credentials.auto.pkrvars.hcl`:
```hcl
vcenter_server   = "10.0.0.31"
vcenter_username = "administrator@vsphere.local"
vcenter_password = "YourVCenterPassword"
winrm_password   = "<BUILD_ADMIN_PASSWORD>"
```

If your values differ from the defaults in `variables.pkr.hcl`, override them in a `vsphere.pkrvars.hcl` file:
```hcl
# Only needed if your names differ from defaults
vcenter_datacenter = "MyDatacenter"
vcenter_cluster    = "MyCluster"        # or "" for standalone host
vcenter_datastore  = "my-datastore"
vm_network         = "VDI-Network"
```

---

## Section 1: Upload Windows 11 ISO to Datastore

The ISO must be on the ESXi datastore so Packer can mount it. Three options:

### Option A: vSphere Client UI (simplest)
1. Log into `https://10.0.0.31`
2. Navigate to the datastore (Storage → your datastore)
3. Click **Files** tab → **Upload Files**
4. Create an `ISO` folder if it doesn't exist
5. Upload `Win11_Enterprise.iso`
6. Note the path: `[datastore1] ISO/Win11_Enterprise.iso`

### Option B: govc CLI (scriptable)
```bash
export GOVC_URL="https://10.0.0.31/sdk"
export GOVC_USERNAME="administrator@vsphere.local"
export GOVC_PASSWORD="YourVCenterPassword"
export GOVC_INSECURE=true

# Create ISO directory
govc datastore.mkdir -ds=datastore1 ISO

# Upload
govc datastore.upload -ds=datastore1 \
    /path/to/Win11_Enterprise.iso ISO/Win11_Enterprise.iso
```

### Option C: SCP to ESXi directly
```bash
scp /path/to/Win11_Enterprise.iso \
    root@10.0.0.30:/vmfs/volumes/datastore1/ISO/
```

### Check the image index

Different Windows 11 ISOs have different image indices. Verify before building:

```powershell
# On any Windows machine with the ISO mounted:
dism /Get-ImageInfo /ImageFile:D:\sources\install.wim
```

Common values:
| ISO Type | Enterprise Index |
|----------|-----------------|
| Enterprise evaluation | 1 |
| Multi-edition retail | 3 (varies) |
| Volume licensing | 1 |

If your index differs from `1`, update the `<Value>` in `autounattend.xml` under `ImageInstall`.

### Update the ISO path variable

If your datastore name or path differs from the default, add to `vsphere.pkrvars.hcl`:
```hcl
win11_iso_path = "[your-datastore] ISO/Win11_Enterprise.iso"
```

---

## Section 2: Stage the Horizon Agent Installer

The Packer `file` provisioner uploads the Horizon Agent EXE to the build VM. Place the installer locally:

```bash
mkdir -p installers/
# Copy or download the Horizon Agent installer
cp /path/to/VMware-Horizon-Agent-x86_64-2506-8.13.0.exe installers/
```

Update the variable if your filename differs:
```hcl
horizon_agent_path = "installers/VMware-Horizon-Agent-x86_64-2506-8.13.0.exe"
```

The `installers/` directory is gitignored — it's a large binary that shouldn't be in version control.

---

## Section 3: Build the Gold Image

```bash
# Download required plugins
packer init .

# Validate template syntax
packer validate .

# Build (takes 45-90 minutes depending on Windows Update and network speed)
packer build .

# For verbose debugging:
PACKER_LOG=1 packer build . 2>&1 | tee packer-build.log
```

### What happens during the build

| Step | Time | What |
|------|------|------|
| VM creation | 0:00 | Packer creates VM on ESXi via vCenter with BIOS, LSI Logic SAS disk, e1000e NIC |
| Windows install | 0:00–15:00 | Autounattend.xml: partition disk, bypass TPM checks, install Enterprise edition |
| OOBE + WinRM | 15:00–20:00 | FirstLogonCommands: set build IP, disable firewall, enable WinRM |
| VMware Tools | 20:00–25:00 | Download and install VMware Tools from CDN |
| Windows Update ×2 | 25:00–55:00 | Two passes of Windows Update with reboots between |
| Chocolatey | 55:00–57:00 | Install Chocolatey package manager |
| Base apps | 57:00–65:00 | Chrome, 7zip, Adobe Reader, VLC, Notepad++, Edge |
| Win11 config | 65:00–67:00 | Remove bloatware, disable telemetry, power settings, RDP |
| Horizon Agent | 67:00–72:00 | Silent install with VDI features (RTAV, CDR, multimedia) |
| OSOT | 72:00–77:00 | VMware OS Optimization Tool — VDI service/task tuning |
| Sysprep | 77:00–80:00 | Generalize + shutdown → Packer converts to template |

**Result:** Template `win11-vdi-template` in vCenter, ready for Horizon pool creation.

---

## Section 4: Use in Horizon

### For Instant Clone Pools (recommended)
1. In Horizon Console, create a new desktop pool → **Instant Clone**
2. Select `win11-vdi-template` as the parent VM (or the snapshot Horizon creates)
3. Horizon uses **ClonePrep** (not sysprep) for customization
4. ClonePrep handles hostname and domain join automatically
5. vTPM is added by Horizon at clone creation — not in the template

### For Full Clone / Linked Clone Pools
1. Create a desktop pool → **Full Clone** or **Linked Clone**
2. Select `win11-vdi-template` as the source
3. Apply a **Customization Specification** for hostname/domain join
4. The sysprep-unattend.xml handles OOBE; the customization spec handles identity

### Testing the Template Manually
Before creating a pool, you can test by converting the template back to a VM:
1. In vCenter, right-click the template → **Convert to Virtual Machine**
2. Power on and verify apps, Horizon Agent services, etc.
3. Convert back to template when done
4. Or just clone it to a test VM to avoid the back-and-forth

---

## Key Differences from the Proxmox Windows 11 Template

| Aspect | Proxmox (windows-11.pkr.hcl) | vSphere (this template) |
|--------|------------------------------|-------------------------|
| Builder | `proxmox-iso` | `vsphere-iso` |
| Disk controller | VirtIO-SCSI (`virtio-scsi-single`) | LSI Logic SAS (`lsilogic-sas`) |
| NIC | e1000 (VirtIO installed post-boot) | e1000e (native) |
| Firmware | SeaBIOS on q35 | BIOS |
| Drivers | VirtIO + QEMU Guest Agent | VMware Tools |
| Autounattend delivery | Pre-built ISO (build-answer-iso.sh) | Packer floppy_content + templatefile() |
| WinPE driver loading | PnpCustomizationsWinPE for VirtIO SCSI | Not needed (LSI Logic SAS is native) |
| VDI agent | None (Praxova agent demo) | Horizon Agent (silent install) |
| Optimizations | configure-win11.ps1 only | configure-win11.ps1 + VMware OSOT |
| Post-build use | OpenTofu clone → domain join | Horizon pool creation |

---

## Troubleshooting

### Packer can't connect via WinRM
- Check the build VM console in vCenter — is it stuck at OOBE?
- Verify the build IP (10.0.0.250) is reachable from your workstation
- Make sure no other VM is using 10.0.0.250
- Nested ESXi may be slower — increase `winrm_timeout` if needed

### "Press any key to boot from CD" missed
- Increase `boot_wait` from `5s` to `10s`
- The `boot_command` sends spacebar presses — if the VM boots too slowly, it misses them

### Wrong Windows edition installed
- Check the image index: `dism /Get-ImageInfo /ImageFile:D:\sources\install.wim`
- Update the `<Value>` under `ImageInstall` in `autounattend.xml`

### Horizon Agent install fails
- VMware Tools must be installed first (it's a dependency)
- Check logs at `C:\Users\Administrator\AppData\Local\Temp\vminst*.log`
- Verify the installer version matches your Horizon Connection Server version

### OSOT download fails
- VMware Flings download URL changes between versions
- Download manually from https://flings.vmware.com/os-optimization-tool
- Place the ZIP at `\\10.0.0.200\Share\OSOT\OSOT.zip` or update the script

### Build is extremely slow (nested ESXi)
- Nested virtualization adds overhead — expect 1.5-2x longer builds
- Ensure the Proxmox host has enough free RAM for the nested ESXi + build VM
- Check that the ESXi VM on Proxmox has CPU type = `host` for nested VT-x

---

## File Reference

```
packer-vsphere-win11/
├── windows-11-vdi.pkr.hcl             # Main Packer template
├── variables.pkr.hcl                   # Variable declarations with defaults
├── credentials.auto.pkrvars.hcl        # Secrets (gitignored, auto-loaded)
├── credentials.auto.pkrvars.hcl.example
├── autounattend.pkrtpl.xml             # Windows unattended install (HCL templatefile)
├── sysprep-unattend.xml                # Post-sysprep answer file
├── scripts/
│   ├── install-vmware-tools.ps1        # VMware Tools from CDN
│   ├── install-chocolatey.ps1          # Chocolatey package manager
│   ├── install-base-apps.ps1           # Chrome, 7zip, Reader, VLC, Notepad++, Edge
│   ├── configure-win11.ps1             # Debloat, telemetry, power, RDP, fast startup
│   ├── install-horizon-agent.ps1       # Horizon Agent silent install (VDI features)
│   ├── run-vmware-osot.ps1             # VMware OS Optimization Tool
│   └── sysprep.ps1                     # Answer file copy + cleanup + sysprep
├── installers/                         # Horizon Agent EXE (gitignored)
├── .gitignore
└── README.md
```

---

## Build IP Note

This template uses `10.0.0.250` as the build-time IP (set in autounattend.xml's FirstLogonCommands). This is different from the Proxmox template's `10.0.0.90` to avoid conflicts if both environments are running simultaneously. The build IP is only used during the Packer build — Horizon handles IP assignment for production clones via DHCP or customization specs.
