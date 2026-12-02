# install-vmware-tools.ps1
# =========================
# Installs VMware Tools on the Windows 11 VDI gold image.
# This replaces the install-virtio.ps1 script from the Proxmox template.
#
# VMware Tools provides:
#   - PVSCSI and VMXNET3 drivers (high-performance storage/network)
#   - Guest OS customization support (Horizon uses this for ClonePrep)
#   - Memory ballooning and time sync
#   - Drag-and-drop, copy-paste between console and guest
#
# The script downloads the latest VMware Tools from the VMware CDN.
# For air-gapped environments, place the installer on a network share
# and modify the $downloadUrl below.

Write-Host "=== Installing VMware Tools ==="

$installerPath = "C:\Windows\Temp\VMwareTools.exe"
$downloadUrl   = "https://packages.vmware.com/tools/releases/latest/windows/x64/VMware-tools-windows-x64.exe"

# ── Download ──────────────────────────────────────────────────────────────────
Write-Host "Downloading VMware Tools from CDN..."

# Enforce TLS 1.2
[System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12

try {
    # Try CDN download first
    (New-Object System.Net.WebClient).DownloadFile($downloadUrl, $installerPath)
    Write-Host "Downloaded VMware Tools to $installerPath"
} catch {
    Write-Host "CDN download failed: $_"
    Write-Host ""
    Write-Host "Falling back to mounted VMware Tools ISO..."

    # Check if VMware Tools ISO is mounted (vSphere sometimes auto-mounts it)
    $toolsDrives = Get-Volume | Where-Object { $_.FileSystemLabel -like "*VMware*Tools*" }
    if ($toolsDrives) {
        $driveLetter = ($toolsDrives | Select-Object -First 1).DriveLetter
        $isoInstaller = "${driveLetter}:\setup64.exe"
        if (Test-Path $isoInstaller) {
            Write-Host "Found VMware Tools ISO at ${driveLetter}:\"
            $installerPath = $isoInstaller
        } else {
            Write-Error "VMware Tools ISO mounted but setup64.exe not found"
            exit 1
        }
    } else {
        Write-Error "No VMware Tools source available (CDN failed, no ISO mounted)"
        Write-Host "Options:"
        Write-Host "  1. Ensure the build VM has internet access"
        Write-Host "  2. Mount the VMware Tools ISO manually in vSphere"
        Write-Host "  3. Place the installer on a network share"
        exit 1
    }
}

# ── Install ───────────────────────────────────────────────────────────────────
Write-Host "Installing VMware Tools (silent, no reboot)..."

$installArgs = '/S /v "/qn REBOOT=R ADDLOCAL=ALL REMOVE=Hgfs"'
# /S           = Silent mode
# /qn          = No UI
# REBOOT=R     = Suppress reboot (Packer handles reboot)
# ADDLOCAL=ALL = Install all features
# REMOVE=Hgfs  = Skip Host-Guest File System (not needed for VDI)

$process = Start-Process -FilePath $installerPath -ArgumentList $installArgs -Wait -PassThru -NoNewWindow

if ($process.ExitCode -eq 0 -or $process.ExitCode -eq 3010) {
    # 0 = success, 3010 = success but reboot required
    Write-Host "VMware Tools installed successfully (exit code: $($process.ExitCode))"
    if ($process.ExitCode -eq 3010) {
        Write-Host "Reboot required -- Packer windows-restart will handle this."
    }
} else {
    Write-Error "VMware Tools installation failed with exit code: $($process.ExitCode)"
    exit 1
}

# ── Cleanup ───────────────────────────────────────────────────────────────────
if ($installerPath -eq "C:\Windows\Temp\VMwareTools.exe") {
    Remove-Item -Path $installerPath -Force -ErrorAction SilentlyContinue
    Write-Host "Cleaned up installer."
}

Write-Host "=== VMware Tools installation complete ==="
