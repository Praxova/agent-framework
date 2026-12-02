# ============================================================================
# install-virtio-guest-agent.ps1 — Install VirtIO drivers + QEMU Guest Agent
# Runs as Packer provisioner after WinRM connects
# ============================================================================

Write-Host "Installing VirtIO drivers and QEMU Guest Agent..."

# Find the VirtIO CD drive (look for virtio-win folder structure)
$virtioDrive = $null
foreach ($letter in @("D", "E", "F")) {
    $testPath = "${letter}:\vioscsi\2k22\amd64"
    if (Test-Path $testPath) {
        $virtioDrive = "${letter}:"
        break
    }
}

if (-not $virtioDrive) {
    Write-Warning "VirtIO ISO drive not found. Skipping driver installation."
    exit 0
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
    Start-Process msiexec.exe -ArgumentList "/i `"$guestAgentMsi`" /qn /norestart" -Wait -NoNewWindow
    Write-Host "QEMU Guest Agent installed."
} else {
    Write-Warning "QEMU Guest Agent MSI not found at $guestAgentMsi"
}

Write-Host "VirtIO driver installation complete."
