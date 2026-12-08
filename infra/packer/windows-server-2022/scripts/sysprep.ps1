# ============================================================================
# sysprep.ps1: final Packer provisioner for the Windows Server 2022 template
# ============================================================================
# 1. Moves the rendered post-clone answer file into C:\Windows\Panther.
# 2. Cleans the image (temp, Windows Update cache, Packer leftovers, event logs,
#    defrag).
# 3. Runs sysprep /generalize /oobe /quit and checks that it succeeded.
#
# ORDER MATTERS: the "file" provisioner uploads sysprep-unattend.xml to
# C:\Windows\Temp\, and step 2 wipes C:\Windows\Temp\, so the answer file is
# moved out first.
#
# WHY /quit AND NOT /shutdown: sysprep.exe is a GUI program, so "& sysprep.exe"
# returns at once without waiting, and /shutdown would power the VM off while
# Packer is still talking to it over WinRM. Instead this script waits for
# sysprep, verifies it, and exits 0. The Proxmox builder then stops the VM
# through the Proxmox API (stepConvertToTemplate: "Stopping VM") and converts it
# to a template. Nothing else runs in the guest after sysprep, and the next boot
# (a clone's first boot) runs specialize + OOBE with the answer file.
# ============================================================================

$ErrorActionPreference = "Stop"

Write-Host "=== Starting sysprep process ==="

# ── Step 1: Move the answer file out of Temp BEFORE any cleanup ─────────────
$answerFileSrc = "C:\Windows\Temp\sysprep-unattend.xml"
$answerFileDst = "C:\Windows\Panther\unattend.xml"

if (-not (Test-Path $answerFileSrc)) {
    Write-Host "ERROR: sysprep-unattend.xml not found at $answerFileSrc (expected the Packer file provisioner to upload it)."
    exit 1
}

New-Item -Path "C:\Windows\Panther" -ItemType Directory -Force | Out-Null
Copy-Item -Path $answerFileSrc -Destination $answerFileDst -Force
Write-Host "Answer file in place: $answerFileDst"

# ── Step 2: Pre-sysprep cleanup (best effort) ────────────────────────────────
$ErrorActionPreference = "Continue"
Write-Host "Cleaning up before sysprep..."

# Temp files (the answer file is already safe in Panther)
Remove-Item -Path "$env:TEMP\*" -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -Path "C:\Windows\Temp\*" -Recurse -Force -ErrorAction SilentlyContinue

# Windows Update download cache (1-3 GB after patching)
Stop-Service -Name wuauserv -Force -ErrorAction SilentlyContinue
Remove-Item -Path "C:\Windows\SoftwareDistribution\Download\*" -Recurse -Force -ErrorAction SilentlyContinue
Start-Service -Name wuauserv -ErrorAction SilentlyContinue

# Packer leftovers
Remove-Item -Path "C:\packer-complete" -Force -ErrorAction SilentlyContinue
Remove-Item -Path "C:\Users\Administrator\Desktop\*.ps1" -Force -ErrorAction SilentlyContinue

# Event logs (all channels, including the modern ones Clear-EventLog misses)
Write-Host "Clearing event logs..."
wevtutil el | ForEach-Object { wevtutil cl "$_" 2>&1 | Out-Null }

# Defragment so the template's raw disk compacts well
Write-Host "Optimizing C: ..."
Optimize-Volume -DriveLetter C -Defrag -ErrorAction SilentlyContinue

Write-Host "Cleanup complete."

# ── Step 3: Run sysprep and wait for it ─────────────────────────────────────
$sysprepDir = "C:\Windows\System32\Sysprep"
$sysprepExe = Join-Path $sysprepDir "sysprep.exe"
$successTag = Join-Path $sysprepDir "Sysprep_succeeded.tag"
$timeoutMs = 20 * 60 * 1000

Remove-Item -Path $successTag -Force -ErrorAction SilentlyContinue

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
    Write-Host "ERROR: sysprep did not report success ($successTag missing). Last lines of setuperr.log:"
    Get-Content "$sysprepDir\Panther\setuperr.log" -Tail 40 -ErrorAction SilentlyContinue
    exit 1
}

Write-Host "Sysprep succeeded. Packer will now stop the VM and convert it to a template."
Write-Host "Do NOT boot this VM again before it is converted: the next boot runs OOBE."
exit 0
