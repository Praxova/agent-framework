# windows-11-vdi.pkr.hcl
# ======================
# Packer template for Windows 11 Enterprise VDI gold image on vSphere
#
# Target: vCenter 10.0.0.31 → ESXi 10.0.0.30 (nested in Proxmox)
#
# Key differences from the Proxmox windows-11.pkr.hcl:
#   - Builder: vsphere-iso (not proxmox-iso)
#   - Disk: LSI Logic SAS (native Windows driver, no VirtIO)
#   - NIC: e1000e (native Windows driver, no VirtIO)
#   - Firmware: BIOS with TPM bypass regs (same pattern as Proxmox)
#   - VMware Tools instead of VirtIO/QEMU Guest Agent
#   - Horizon Agent + OSOT baked in
#   - No vTPM in template — Horizon adds it at instant clone pool creation
#
# Build:
#   packer init .
#   packer validate .
#   packer build .

packer {
  required_plugins {
    vsphere = {
      version = ">= 1.4.0"
      source  = "github.com/hashicorp/vsphere"
    }
    windows-update = {
      version = ">= 0.16.0"
      source  = "github.com/rgl/windows-update"
    }
  }
}

# ─── Source ───────────────────────────────────────────────────────────────────

source "vsphere-iso" "windows-11-vdi" {

  # ── vCenter connection ──
  vcenter_server      = var.vcenter_server
  username            = var.vcenter_username
  password            = var.vcenter_password
  insecure_connection = true # Self-signed cert in lab

  # ── Placement ──
  # After you log into vCenter (https://10.0.0.31), check:
  #   - Datacenter name: Inventory → top-level folder icon
  #   - Cluster name: under the datacenter (or leave blank to target host directly)
  #   - Datastore: Storage tab on the ESXi host
  #   - Network: Networking tab → port group name
  datacenter    = var.vcenter_datacenter
  cluster       = var.vcenter_cluster
  host          = var.esxi_host
  datastore     = var.vcenter_datastore
  folder        = var.vm_folder
  resource_pool = var.resource_pool

  # ── VM settings ──
  vm_name             = var.vm_name
  guest_os_type       = "windows9_64Guest" # vSphere's internal type for Win10/11
  firmware            = "bios"             # BIOS + TPM bypass regs (no Secure Boot needed)
  CPUs                = var.cores
  RAM                 = var.memory
  RAM_reserve_all     = false
  convert_to_template = true # Auto-convert after build completes
  notes               = "Windows 11 Enterprise VDI gold image — built by Packer on ${formatdate("YYYY-MM-DD", timestamp())}. Horizon Agent + OSOT + base apps."

  # ── Storage ──
  # LSI Logic SAS — native Windows driver, no additional drivers needed during
  # WinPE. This is different from the Proxmox template which uses VirtIO-SCSI.
  disk_controller_type = ["lsilogic-sas"]

  storage {
    disk_size             = var.disk_size
    disk_thin_provisioned = true
  }

  # ── Network ──
  # e1000e — native Windows driver. VMware Tools will later enable vmxnet3 if
  # you change the adapter type post-template. For the build, e1000e just works.
  network_adapters {
    network      = var.vm_network
    network_card = "e1000e"
  }

  # ── ISO mounts ──
  # Two ISOs mounted:
  #   1. Windows 11 Enterprise ISO (uploaded to datastore)
  #   2. VMware Tools ISO (built into ESXi at /vmimages/tools-isoimages/)
  # The [] with no datastore name references the ESXi local filesystem.
  # VMware Tools is installed during FirstLogonCommands in autounattend.xml
  # so it is running BEFORE Packer tries to discover the VM's IP.
  iso_paths = [
    var.win11_iso_path,
    "[] /vmimages/tools-isoimages/windows.iso",
  ]

  # ── Floppy for autounattend.xml ──
  # The vsphere-iso builder creates a virtual floppy from these files.
  # Windows PE automatically searches A:\ for autounattend.xml.
  #
  # floppy_content + templatefile() lets us inject Packer variables into
  # the XML at build time — cleaner than a separate build-answer-iso.sh.
  # Same end result: autounattend.xml lands on A:\ with real values baked in.
  floppy_content = {
    "autounattend.xml" = templatefile("${path.root}/autounattend.pkrtpl.xml", {
      winrm_password = var.winrm_password
      build_ip       = var.build_ip
    })
  }

  # ── Boot configuration ──
  # Short delay, then spacebar to trigger "Press any key to boot from CD"
  boot_order   = "disk,cdrom,floppy"
  boot_wait    = "5s"
  boot_command = ["<spacebar><spacebar>"]

  # ── WinRM communicator ──
  communicator   = "winrm"
  winrm_host     = var.build_ip # ← Static IP
  winrm_username = "Administrator"
  winrm_password = var.winrm_password
  winrm_timeout  = "60m" # Win11 OOBE + first boot can be slow, especially nested
  winrm_port     = 5985

  # ── Shutdown ──
  # Clean shutdown — no sysprep. Horizon handles customization:
  #   - Instant clones: ClonePrep
  #   - Full/linked clones: vCenter customization spec
  # To re-enable sysprep, uncomment the sysprep steps below and change
  # this back to the sysprep shutdown_command.
  shutdown_command = "shutdown /s /t 10 /f /d p:4:1 /c \"Packer build complete\""
  shutdown_timeout = "15m"

  # ── IP discovery ──
  # VMware Tools is installed during autounattend FirstLogonCommands,
  # so it will be running and reporting the guest IP by the time Packer
  # polls vCenter. Normal 30m timeout is fine now.
  ip_wait_timeout = "30m"
}

# ─── Build ────────────────────────────────────────────────────────────────────

build {
  name    = "win11-vdi-gold-image"
  sources = ["source.vsphere-iso.windows-11-vdi"]

  # Dump logs on failure so we can see what went wrong in the Packer output.
  # Also use: packer build -on-error=abort .  to keep the VM alive for RDP.
  error-cleanup-provisioner "powershell" {
    inline = [
      "Write-Host '=== BUILD FAILED - dumping installer logs ==='",
      "Get-ChildItem C:\\Users\\Administrator\\AppData\\Local\\Temp\\vminst*.log, C:\\Windows\\Temp\\vminst*.log -ErrorAction SilentlyContinue | ForEach-Object { Write-Host \"--- $($_.FullName) ---\"; Get-Content $_.FullName -Tail 100 | ForEach-Object { Write-Host $_ }; Write-Host '--- end ---' }",
    ]
  }

  # ── Step 1: Verify WinRM connectivity ──
  provisioner "powershell" {
    inline = [
      "Write-Host '=== Packer connected to Windows 11 VDI build VM ==='",
      "Write-Host \"OS: $((Get-WmiObject Win32_OperatingSystem).Caption)\"",
      "Write-Host \"Hostname: $env:COMPUTERNAME\"",
      "Write-Host \"IP: $((Get-NetIPAddress -AddressFamily IPv4 | Where-Object {$_.IPAddress -ne '127.0.0.1'}).IPAddress)\"",
      "Write-Host 'WinRM: OK'",
    ]
  }

  # ── Step 1b: Disable Windows Update + Power Management ──
  # Must run FIRST before any long-running provisioners.
  # - Windows Update: prevent background downloads that lock reserved storage
  # - Power Management: prevent Modern Standby from sleeping the NIC mid-build
  provisioner "powershell" {
    inline = [
      "Write-Host '=== Disabling Windows Update and Power Management ==='",
      "",
      "# ── Disable Windows Update ──",
      "Stop-Service -Name wuauserv -Force -ErrorAction SilentlyContinue",
      "Set-ItemProperty -Path 'HKLM:\\SYSTEM\\CurrentControlSet\\Services\\wuauserv' -Name 'Start' -Value 4 -Type DWord",
      "Stop-Service -Name UsoSvc -Force -ErrorAction SilentlyContinue",
      "Set-ItemProperty -Path 'HKLM:\\SYSTEM\\CurrentControlSet\\Services\\UsoSvc' -Name 'Start' -Value 4 -Type DWord",
      "reg add 'HKLM\\SOFTWARE\\Policies\\Microsoft\\Windows\\WindowsUpdate\\AU' /v NoAutoUpdate /t REG_DWORD /d 1 /f | Out-Null",
      "reg add 'HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\ReserveManager' /v ShippedWithReserves /t REG_DWORD /d 0 /f | Out-Null",
      "Write-Host '  Windows Update: Disabled'",
      "Write-Host '  Reserved Storage: Disabled'",
      "",
      "# ── Disable Modern Standby / Connected Standby ──",
      "# Windows 11 S0 Low Power Idle puts NICs to sleep even on Balanced power.",
      "# This kills WinRM during long provisioner steps (Chocolatey, apps, etc.)",
      "reg add 'HKLM\\SYSTEM\\CurrentControlSet\\Control\\Power' /v PlatformAoAcOverride /t REG_DWORD /d 0 /f | Out-Null",
      "reg add 'HKLM\\SYSTEM\\CurrentControlSet\\Control\\Power' /v CsEnabled /t REG_DWORD /d 0 /f | Out-Null",
      "Write-Host '  Modern Standby: Disabled'",
      "",
      "# ── Set High Performance power plan ──",
      "powercfg /setactive 8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c",
      "powercfg /change standby-timeout-ac 0",
      "powercfg /change hibernate-timeout-ac 0",
      "powercfg /change monitor-timeout-ac 0",
      "powercfg /h off",
      "Write-Host '  Power plan: High Performance (no sleep/hibernate)'",
      "",
      "# ── Disable NIC power management ──",
      "# Prevent Windows from powering off the network adapter to save energy",
      "$nics = Get-NetAdapter | Where-Object { $_.Status -eq 'Up' }",
      "foreach ($nic in $nics) {",
      "  $pnpId = (Get-NetAdapterHardwareInfo -Name $nic.Name -ErrorAction SilentlyContinue).PnpDeviceID",
      "  if ($pnpId) {",
      "    $regPath = \"HKLM:\\SYSTEM\\CurrentControlSet\\Enum\\$pnpId\\Device Parameters\\Power Management\"",
      "    if (Test-Path $regPath) {",
      "      Set-ItemProperty -Path $regPath -Name 'AllowIdleIrpInD3' -Value 0 -Type DWord -ErrorAction SilentlyContinue",
      "    }",
      "  }",
      "  # Also disable via PowerShell adapter property",
      "  Set-NetAdapterPowerManagement -Name $nic.Name -WakeOnMagicPacket Disabled -WakeOnPattern Disabled -ErrorAction SilentlyContinue",
      "  Disable-NetAdapterPowerManagement -Name $nic.Name -ErrorAction SilentlyContinue 2>$null",
      "  Write-Host \"  NIC '$($nic.Name)': Power management disabled\"",
      "}",
      "",
      "Write-Host '=== Update and power management configuration complete ==='",
    ]
  }

  # ── Step 2: Verify VMware Tools ──
  # VMware Tools is installed during autounattend.xml FirstLogonCommands
  # (from the mounted ESXi Tools ISO). Just verify it is running.
  provisioner "powershell" {
    inline = [
      "Write-Host '=== Verifying VMware Tools ==='",
      "$svc = Get-Service -Name VMTools -ErrorAction SilentlyContinue",
      "if ($svc -and $svc.Status -eq 'Running') {",
      "  Write-Host \"VMware Tools service is running.\"",
      "  $ver = (Get-ItemProperty 'HKLM:\\SOFTWARE\\VMware, Inc.\\VMware Tools' -ErrorAction SilentlyContinue).InstallPath",
      "  Write-Host \"Install path: $ver\"",
      "} else {",
      "  Write-Host 'WARNING: VMware Tools service not found or not running.'",
      "  Write-Host 'Tools should have been installed during autounattend setup.'",
      "}",
    ]
  }

  # Reboot to complete VMware Tools installation.
  # Tools returns exit 3010 (reboot required) during autounattend install.
  # Without this reboot, Tools is in a pending state and the Horizon Agent
  # installer fails with 1603 because it can't find a fully-installed Tools.
  provisioner "windows-restart" {
    restart_timeout = "15m"
  }

  # ── Steps 3-4: Windows Update — DISABLED ──
  # Removed to speed up builds and avoid timeout issues in nested lab.
  # Windows Update adds 30-60min and can cause provisioner timeouts when
  # cumulative updates run long. For a lab gold image this is fine.
  # To re-enable: uncomment the windows-update blocks below.
  #
  # provisioner "windows-update" {
  #   search_criteria = "IsInstalled=0"
  #   filters         = ["exclude:$_.Title -like '*Preview*'", "include:$true"]
  #   update_limit    = 25
  # }
  # provisioner "windows-restart" { restart_timeout = "15m" }

  # ── Step 5: Install Chocolatey ──
  provisioner "powershell" {
    script = "scripts/install-chocolatey.ps1"
  }

  # ── Step 6: Install base applications ──
  # Chrome, 7zip, Adobe Reader, Notepad++, Edge, VLC via Chocolatey
  provisioner "powershell" {
    script = "scripts/install-base-apps.ps1"
  }

  # ── Step 7: Configure Windows 11 for enterprise/VDI ──
  # Remove bloatware, disable telemetry, power settings, RDP, etc.
  provisioner "powershell" {
    script = "scripts/configure-win11.ps1"
  }

  # ── Step 8: Install Horizon Agent ──
  # Downloads the installer via HTTP from workstation (fast) instead of
  # WinRM file provisioner (painfully slow -- base64 over HTTP chunks).
  #
  # Before running packer build, start a simple HTTP server:
  #   cd installers && python3 -m http.server 8080
  #
  # The install script downloads from http://<workstation_ip>:8080/
  provisioner "powershell" {
    environment_vars = [
      "HORIZON_AGENT_URL=http://${var.workstation_ip}:8080/${basename(var.horizon_agent_path)}",
    ]
    script = "scripts/install-horizon-agent.ps1"
  }

  provisioner "windows-restart" {
    restart_timeout = "15m"
  }

  # ── Step 9: Run VMware OS Optimization Tool (OSOT) ──
  # Downloads OSOT, runs with the Windows 11 VDI template.
  provisioner "powershell" {
    script = "scripts/run-vmware-osot.ps1"
  }

  provisioner "windows-restart" {
    restart_timeout = "10m"
  }

  # ── Steps 9b-11: Sysprep — DISABLED ──
  # Sysprep is not needed for Horizon instant clone or full clone pools.
  # Horizon handles customization via ClonePrep (instant) or vCenter
  # customization specs (full/linked). The gold image just needs to be
  # a clean template with all software installed.
  #
  # To re-enable sysprep for standalone (non-Horizon) use:
  #   1. Uncomment Steps 9b, 10, 11 below
  #   2. Change shutdown_command to the sysprep version (see comments above)
  #
  # provisioner "powershell" {  # Step 9b: Stabilize
  #   inline = ["& shutdown /a 2>&1 | Out-Null", "Start-Sleep -Seconds 15", "exit 0"]
  # }
  # provisioner "file" {  # Step 10: Upload sysprep answer file
  #   source      = "sysprep-unattend.xml"
  #   destination = "C:\\Windows\\Temp\\sysprep-unattend.xml"
  # }
  # provisioner "powershell" {  # Step 11: Sysprep prep
  #   script = "scripts/sysprep.ps1"
  # }

  post-processor "manifest" {
    output     = "packer-manifest.json"
    strip_path = true
  }
}
