# sysprep.ps1
# ============
# Final Packer provisioner — copies the post-clone answer file into place
# and runs sysprep (/generalize /oobe /quit) to generalize the Windows 11 image,
# then verifies it. The Proxmox builder stops the VM afterwards (see Step 3).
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

# ── Step 3: Run sysprep and wait for it ──────────────────────────────────────
# WHY /quit AND NOT /shutdown: sysprep.exe is a GUI program, so the old
# "& sysprep.exe ... /shutdown" returned at once without waiting. Packer then
# moved on and asked Proxmox to stop the VM while sysprep was still
# generalizing, so the build only worked if the race went the right way.
# Now the script waits for sysprep, checks it succeeded, and exits 0; the
# Proxmox builder then stops the VM through the API (stepConvertToTemplate)
# and converts it to a template. Nothing else runs in the guest after sysprep.
$sysprepDir = "C:\Windows\System32\Sysprep"
$sysprepExe = Join-Path $sysprepDir "sysprep.exe"
$successTag = Join-Path $sysprepDir "Sysprep_succeeded.tag"
$timeoutMs = 20 * 60 * 1000

Remove-Item -Path $successTag -Force -ErrorAction SilentlyContinue

Write-Host ""
Write-Host "Running sysprep /generalize /oobe /quit /quiet /unattend:$answerFileDst ..."
$proc = Start-Process -FilePath $sysprepExe `
    -ArgumentList "/generalize", "/oobe", "/quit", "/quiet", "/unattend:$answerFileDst" `
    -PassThru

if (-not $proc.WaitForExit($timeoutMs)) {
    Write-Host "ERROR: sysprep did not finish within $($timeoutMs / 60000) minutes."
    Get-Content "$sysprepDir\Panther\setuperr.log" -Tail 40 -ErrorAction SilentlyContinue
    exit 1
}

$state = (Get-ItemProperty -Path "HKLM:\SYSTEM\Setup\Status\SysprepStatus" -ErrorAction SilentlyContinue).GeneralizationState
Write-Host "sysprep exit code: $($proc.ExitCode); GeneralizationState: $state"

if (-not (Test-Path $successTag)) {
    # Common Windows 11 cause: an Appx package installed for a user but not
    # provisioned for all users (setupact.log names it).
    Write-Host "ERROR: sysprep did not report success ($successTag missing). Last lines of setuperr.log:"
    Get-Content "$sysprepDir\Panther\setuperr.log" -Tail 40 -ErrorAction SilentlyContinue
    exit 1
}

Write-Host "Sysprep succeeded. Packer will now stop the VM and convert it to a template."
Write-Host "Do NOT boot this VM again before it is converted: the next boot runs OOBE."
exit 0
