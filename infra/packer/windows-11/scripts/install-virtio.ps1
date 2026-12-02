# install-virtio.ps1
# ===================
# Installs VirtIO drivers and QEMU Guest Agent from the VirtIO ISO.
# Runs as a Packer provisioner after WinRM connects.
#
# Uses pnputil to install individual drivers from the w11\amd64 paths —
# the same approach as the working WS2022 template (which uses 2k22\amd64).
# This is more reliable than guest-tools.exe for Packer provisioner use.
#
# Drive letter detection scans D-F since the VirtIO ISO is on sata1 and
# will land after the Windows ISO and autounattend ISO in the drive order.

Write-Host "=== Installing VirtIO drivers and QEMU Guest Agent ==="

# Find the VirtIO ISO drive by looking for the w11 driver folder structure
$virtioDrive = $null
foreach ($letter in @("D", "E", "F", "G")) {
    if (Test-Path "${letter}:\vioscsi\w11\amd64") {
        $virtioDrive = "${letter}:"
        break
    }
}

if (-not $virtioDrive) {
    Write-Warning "VirtIO ISO drive not found (checked D-G for vioscsi\w11\amd64)."
    Write-Host "Available volumes:"
    Get-Volume | Format-Table DriveLetter, FileSystemLabel, DriveType
    exit 1
}

Write-Host "Found VirtIO ISO at $virtioDrive"

# Install VirtIO drivers using pnputil
# w11\amd64 is the Windows 11 specific driver path in the VirtIO ISO
$driverPaths = @(
    "$virtioDrive\vioscsi\w11\amd64",      # VirtIO SCSI storage
    "$virtioDrive\viostor\w11\amd64",      # VirtIO block storage
    "$virtioDrive\NetKVM\w11\amd64",       # VirtIO network (netkvm)
    "$virtioDrive\Balloon\w11\amd64",      # VirtIO memory balloon
    "$virtioDrive\vioserial\w11\amd64",    # VirtIO serial
    "$virtioDrive\viorng\w11\amd64",       # VirtIO RNG
    "$virtioDrive\vioinput\w11\amd64",     # VirtIO input
    "$virtioDrive\pvpanic\w11\amd64",      # QEMU pvpanic
    "$virtioDrive\qxldod\w11\amd64",       # QXL display
    "$virtioDrive\viofs\w11\amd64",        # VirtIO filesystem
    "$virtioDrive\fwcfg\w11\amd64"         # Firmware config
)

foreach ($path in $driverPaths) {
    if (Test-Path $path) {
        Write-Host "Installing driver from: $path"
        pnputil.exe /add-driver "$path\*.inf" /install 2>&1 | Out-Null
    } else {
        Write-Host "Skipping (not found): $path"
    }
}

# Install QEMU Guest Agent via MSI (same as WS2022 template)
$guestAgentMsi = "$virtioDrive\guest-agent\qemu-ga-x86_64.msi"
if (Test-Path $guestAgentMsi) {
    Write-Host "Installing QEMU Guest Agent..."
    Start-Process msiexec.exe -ArgumentList "/i `"$guestAgentMsi`" /qn /norestart" -Wait -NoNewWindow
    Write-Host "QEMU Guest Agent installed."
} else {
    Write-Warning "QEMU Guest Agent MSI not found at $guestAgentMsi"
}

Write-Host "=== VirtIO installation complete ==="
