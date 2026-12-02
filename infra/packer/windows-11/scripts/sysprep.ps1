# sysprep.ps1
# ============
# Final Packer provisioner — copies the post-clone answer file into place
# and runs sysprep to generalize the Windows 11 image.
#
# IMPORTANT ORDER: Copy answer file to Panther FIRST, then clean Temp.
# The file provisioner uploads sysprep-unattend.xml to C:\Windows\Temp\,
# and the cleanup below wipes C:\Windows\Temp\ — so we must rescue the
# answer file before cleanup runs.

Write-Host "=== Starting sysprep process ==="

# ── Step 1: Copy sysprep answer file BEFORE any cleanup ──────────────────────
# Packer file provisioner uploads to C:\Windows\Temp\ — grab it immediately.
# Sysprep reads from C:\Windows\Panther\unattend.xml on the post-sysprep boot.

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

# ── Step 2: Pre-sysprep cleanup ───────────────────────────────────────────────
Write-Host "Cleaning up before sysprep..."

# Clear Windows temp files (answer file is already safe in Panther)
Remove-Item -Path "$env:TEMP\*" -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -Path "C:\Windows\Temp\*" -Recurse -Force -ErrorAction SilentlyContinue

# Clear Windows Update cache (~1-3GB after patching)
Stop-Service -Name wuauserv -Force -ErrorAction SilentlyContinue
Remove-Item -Path "C:\Windows\SoftwareDistribution\Download\*" -Recurse -Force -ErrorAction SilentlyContinue
Start-Service -Name wuauserv -ErrorAction SilentlyContinue

# Clear event logs
Write-Host "Clearing event logs..."
Get-EventLog -List | ForEach-Object {
    try { Clear-EventLog -LogName $_.Log -ErrorAction SilentlyContinue }
    catch { }
}

Write-Host "Cleanup complete."

# ── Step 3: Run sysprep ───────────────────────────────────────────────────────
$sysprepPath = "C:\Windows\System32\Sysprep\sysprep.exe"

Write-Host ""
Write-Host "Running sysprep /generalize /oobe /shutdown ..."
Write-Host "The VM will shut down. Packer will then convert it to a template."
Write-Host ""

Start-Sleep -Seconds 3

& $sysprepPath /generalize /oobe /shutdown /unattend:$answerFileDst

# Execution does not continue past sysprep — the VM shuts down.
