# ============================================================================
# install-virtio-guest-agent.ps1 — Install VirtIO drivers + QEMU Guest Agent
# Runs as Packer provisioner after WinRM connects
# ============================================================================

Write-Host "Installing VirtIO drivers and QEMU Guest Agent..."

# Find the VirtIO CD drive (look for virtio-win folder structure) on any drive
# letter: the letter depends on how the CD-ROMs enumerate.
$virtioDrive = $null
foreach ($drive in (Get-PSDrive -PSProvider FileSystem)) {
    $testPath = "$($drive.Root)vioscsi\2k22\amd64"
    if (Test-Path $testPath) {
        $virtioDrive = "$($drive.Name):"
        break
    }
}

# The QEMU guest agent is required: the template has qemu_agent = true, and
# Packer's final "Stopping VM" step (after sysprep) shuts down through it.
if (-not $virtioDrive) {
    Write-Host "ERROR: VirtIO ISO drive not found on any drive letter."
    exit 1
}

Write-Host "Found VirtIO ISO at $virtioDrive"

# Install remaining VirtIO drivers not loaded during WinPE
$driverPaths = @(
    "$virtioDrive\vioserial\2k22\amd64",
    "$virtioDrive\pvpanic\2k22\amd64",
    "$virtioDrive\qxldod\2k22\amd64",
    "$virtioDrive\fwcfg\2k22\amd64",
    "$virtioDrive\vioinput\2k22\amd64",
    "$virtioDrive\viorng\2k22\amd64",
    "$virtioDrive\viofs\2k22\amd64",
    "$virtioDrive\sriov\2k22\amd64",
    "$virtioDrive\viogpudo\2k22\amd64"
)

foreach ($path in $driverPaths) {
    if (Test-Path $path) {
        Write-Host "Installing driver from: $path"
        pnputil.exe /add-driver "$path\*.inf" /install 2>&1 | Out-Null
    }
}

# Install QEMU Guest Agent
$guestAgentMsi = "$virtioDrive\guest-agent\qemu-ga-x86_64.msi"
if (Test-Path $guestAgentMsi) {
    Write-Host "Installing QEMU Guest Agent..."
    $msi = Start-Process msiexec.exe -ArgumentList "/i `"$guestAgentMsi`" /qn /norestart" -Wait -NoNewWindow -PassThru
    if ($msi.ExitCode -ne 0 -and $msi.ExitCode -ne 3010) {
        Write-Host "ERROR: QEMU Guest Agent install failed (msiexec exit code $($msi.ExitCode))."
        exit 1
    }
    Write-Host "QEMU Guest Agent installed."
} else {
    Write-Host "ERROR: QEMU Guest Agent MSI not found at $guestAgentMsi"
    exit 1
}

Write-Host "VirtIO driver installation complete."
