# sysprep.ps1
# ============
# Prepares the Windows 11 VDI image for sysprep generalization.
# Copies the answer file to Panther, cleans temp files, disables reserved
# storage, and stops update services.
#
# This script does NOT run sysprep itself. Packer's shutdown_command handles
# that, which ensures Packer treats the VM shutdown as a clean exit and
# converts the VM to a template automatically. If sysprep ran here, the
# WinRM connection would drop and Packer would report a failure.

Write-Host "=== Starting sysprep process ==="

# ── Step 1: Copy sysprep answer file BEFORE any cleanup ──────────────────────
$answerFileSrc = "C:\Windows\Temp\sysprep-unattend.xml"
$answerFileDst = "C:\Windows\Panther\unattend.xml"

Write-Host "Copying sysprep answer file..."

if (-not (Test-Path $answerFileSrc)) {
    Write-Error "sysprep-unattend.xml not found at $answerFileSrc"
    Write-Host "Expected Packer file provisioner to upload it here."
    exit 1
}

New-Item -Path "C:\Windows\Panther" -ItemType Directory -Force | Out-Null
Copy-Item -Path $answerFileSrc -Destination $answerFileDst -Force
Write-Host "Answer file in place: $answerFileDst"

# ── Step 2: Minimal pre-sysprep cleanup ───────────────────────────────────────
# Keep this minimal. Sysprep /generalize does thorough cleanup on its own.
# Aggressive temp/log cleanup in nested environments crashes VMware Tools
# network drivers and kills the NIC, breaking Packer's WinRM connection.
Write-Host "Running minimal cleanup before sysprep..."

# Clear Chocolatey cache (large, not cleaned by sysprep)
Remove-Item -Path "C:\ProgramData\chocolatey\cache\*" -Recurse -Force -ErrorAction SilentlyContinue
Write-Host "  Chocolatey cache cleared."

# Clear Windows Update download cache (large, WU is disabled anyway)
Stop-Service -Name wuauserv -Force -ErrorAction SilentlyContinue
Remove-Item -Path "C:\Windows\SoftwareDistribution\Download\*" -Recurse -Force -ErrorAction SilentlyContinue
Write-Host "  Windows Update cache cleared."

# Do NOT touch C:\Windows\Temp, %TEMP%, event logs, or run Optimize-Volume.
# These operations can break VMware Tools in nested environments.

Write-Host "Cleanup complete."

# ── Step 3: Ensure Reserved Storage is disabled ──────────────────────────────
# ShippedWithReserves=0 was set at the start of the build (Step 1b).
# Double-check it here and also ensure no servicing operations are pending.
Write-Host "Verifying Reserved Storage is disabled..."
$rsVal = (Get-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\ReserveManager" -Name "ShippedWithReserves" -ErrorAction SilentlyContinue).ShippedWithReserves
Write-Host "  ShippedWithReserves: $rsVal"
if ($rsVal -ne 0) {
    Write-Host "  Setting ShippedWithReserves to 0..."
    reg add "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\ReserveManager" /v ShippedWithReserves /t REG_DWORD /d 0 /f | Out-Null
}

# Ensure Windows Update is not running (could hold servicing locks)
Stop-Service -Name wuauserv -Force -ErrorAction SilentlyContinue
Stop-Service -Name UsoSvc -Force -ErrorAction SilentlyContinue
Write-Host "  Windows Update services stopped."

Write-Host ""
Write-Host "=== Sysprep preparation complete ==="
Write-Host "Packer shutdown_command will now run sysprep /generalize /oobe /shutdown."
Write-Host "The answer file is at C:\Windows\Panther\unattend.xml."

# Do NOT run sysprep here. Packer's shutdown_command handles it.
# This ensures Packer treats the VM shutdown as a clean exit and
# converts the VM to a template automatically.
exit 0
