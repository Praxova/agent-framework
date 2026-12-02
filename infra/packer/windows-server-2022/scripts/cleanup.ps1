# ============================================================================
# cleanup.ps1 — Prepare image for template conversion
# Runs as final Packer provisioner before template creation
# ============================================================================

Write-Host "Cleaning up for template..."

# Clear temp files
Remove-Item -Path "$env:TEMP\*" -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -Path "C:\Windows\Temp\*" -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -Path "C:\packer-complete" -Force -ErrorAction SilentlyContinue

# Clear Windows Update download cache
Stop-Service wuauserv -Force -ErrorAction SilentlyContinue
Remove-Item -Path "C:\Windows\SoftwareDistribution\Download\*" -Recurse -Force -ErrorAction SilentlyContinue
Start-Service wuauserv -ErrorAction SilentlyContinue

# Clear event logs
wevtutil el | ForEach-Object { wevtutil cl $_ 2>&1 | Out-Null }

# Remove any leftover Packer artifacts
Remove-Item -Path "C:\Users\Administrator\Desktop\*.ps1" -Force -ErrorAction SilentlyContinue

# Optimize disk (zero free space for thin provisioning)
Optimize-Volume -DriveLetter C -Defrag -ErrorAction SilentlyContinue


Write-Host "Cleanup complete. Ready for sysprep."
