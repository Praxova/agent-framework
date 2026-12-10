# ============================================================================
# sysprep.ps1: final Packer provisioner for the Windows Server 2022 template
# ============================================================================
# 1. Moves the rendered post-clone answer file into C:\Windows\Panther.
# 2. Cleans the image (temp, Windows Update cache, Packer leftovers, event logs,
#    defrag).
# 3. Starts sysprep /generalize /oobe /shutdown in a scheduled task and returns.
#
# ORDER MATTERS: the "file" provisioner uploads sysprep-unattend.xml to
# C:\Windows\Temp\, and step 2 wipes C:\Windows\Temp\, so the answer file is
# moved out first.
#
# WHY THIS SCRIPT DOES NOT WAIT FOR SYSPREP: /generalize resets the network
# stack, which removes the static build IP while sysprep is still running. A
# WinRM session waiting on sysprep is cut off ("dial tcp <build_ip>:5985:
# connect: no route to host") and Packer fails the build. So step 3 registers a
# one-shot SYSTEM scheduled task, which (unlike a child process of this WinRM
# session) keeps running after the session ends, starts it and exits 0. The
# task waits $delaySeconds so this provisioner returns cleanly, then runs
# sysprep, which powers the VM off when it is done. The next Packer
# provisioner (shared/wait-for-vm-stopped.sh, shell-local) polls the Proxmox
# API until the VM is stopped; the builder then converts it to a template.
# The next boot (a clone's first boot) runs specialize + OOBE with the answer
# file, and its FirstLogonCommands delete the leftover task.
#
# If sysprep fails, the VM stays on and wait-for-vm-stopped.sh times out: read
# C:\Windows\System32\Sysprep\Panther\setuperr.log on the VM console.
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

# OpenSSH host keys: sshd must make its own on each clone's first boot, never
# share the template's (shared/install-openssh-server.ps1 never starts it, this
# is a second guard)
Stop-Service -Name sshd -Force -ErrorAction SilentlyContinue
Remove-Item -Path "C:\ProgramData\ssh\ssh_host_*" -Force -ErrorAction SilentlyContinue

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

# ── Step 3: Start sysprep in a scheduled task and return (see header) ───────
$ErrorActionPreference = "Stop"
$sysprepDir = "C:\Windows\System32\Sysprep"
$sysprepExe = Join-Path $sysprepDir "sysprep.exe"
$taskName = "PackerSysprep"   # deleted on the clone's first logon (sysprep-unattend.pkrtpl.xml)
$delaySeconds = 30

Remove-Item -Path (Join-Path $sysprepDir "Sysprep_succeeded.tag") -Force -ErrorAction SilentlyContinue

$taskCommand = "Start-Sleep -Seconds $delaySeconds; " +
    "Start-Process -FilePath '$sysprepExe' -Wait " +
    "-ArgumentList '/generalize','/oobe','/shutdown','/quiet','/unattend:$answerFileDst'"

try {
    $action = New-ScheduledTaskAction -Execute "powershell.exe" `
        -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -Command `"$taskCommand`""
    $principal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest
    Register-ScheduledTask -TaskName $taskName -Action $action -Principal $principal -Force | Out-Null
    Start-ScheduledTask -TaskName $taskName
    Start-Sleep -Seconds 3
    $taskState = (Get-ScheduledTask -TaskName $taskName).State
} catch {
    Write-Host "ERROR: could not start the sysprep scheduled task: $_"
    exit 1
}

if ($taskState -ne "Running") {
    Write-Host "ERROR: scheduled task $taskName is '$taskState', not 'Running'."
    exit 1
}

Write-Host "sysprep /generalize /oobe /shutdown /quiet /unattend:$answerFileDst starts in ${delaySeconds}s (task $taskName)."
Write-Host "WinRM will drop when sysprep resets the network; Packer now waits for the VM to power off."
exit 0
