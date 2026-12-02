# Install VirtIO Drivers + QEMU Guest Agent
# The virtio-win ISO is mounted as a CD drive - find it

Write-Host "=== Installing VirtIO Drivers + Guest Agent ==="

$installer = $null
foreach ($letter in @('D','E','F','G')) {
    $path = "${letter}:\virtio-win-guest-tools.exe"
    if (Test-Path $path) {
        $installer = $path
        Write-Host "Found installer at $path"
        break
    }
}

if (-not $installer) {
    Write-Error "Could not find virtio-win-guest-tools.exe on any drive!"
    exit 1
}

# Silent install - installs all VirtIO drivers + QEMU guest agent
Write-Host "Running installer (this takes 1-2 minutes)..."
$process = Start-Process -FilePath $installer -ArgumentList "/quiet /norestart" -Wait -PassThru
Write-Host "Installer exited with code: $($process.ExitCode)"

# Verify guest agent is installed and running
Start-Sleep -Seconds 5
$svc = Get-Service "QEMU-GA" -ErrorAction SilentlyContinue
if ($svc) {
    Write-Host "QEMU Guest Agent: $($svc.Status)"
} else {
    Write-Host "WARNING: QEMU Guest Agent service not found"
}

# List installed VirtIO drivers
Write-Host "`n=== Installed VirtIO Drivers ==="
Get-WindowsDriver -Online | Where-Object { $_.ProviderName -like "*Red Hat*" -or $_.ProviderName -like "*VirtIO*" } | 
    Format-Table Driver, ProviderName, Version -AutoSize

Write-Host "=== VirtIO Installation Complete ==="
