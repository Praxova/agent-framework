# sysprep.ps1
# ============
# Final guest provisioner — copies the post-clone answer file into place,
# cleans up, and starts sysprep (/generalize /oobe /shutdown) in a scheduled
# task, then returns. Packer waits for the VM to power off (see Step 3).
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

# OpenSSH host keys: sshd must make its own on each clone's first boot, never
# share the template's (shared/install-openssh-server.ps1 never starts it, this
# is a second guard)
Stop-Service -Name sshd -Force -ErrorAction SilentlyContinue
Remove-Item -Path "C:\ProgramData\ssh\ssh_host_*" -Force -ErrorAction SilentlyContinue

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

# ── Step 3: Start sysprep in a scheduled task and return ─────────────────────
# WHY THIS SCRIPT DOES NOT WAIT FOR SYSPREP: /generalize resets the network
# stack, which removes the static build IP while sysprep is still running, so
# a WinRM session waiting on sysprep is cut off ("no route to host") and Packer
# fails the build. (The old unwaited "& sysprep.exe ... /shutdown" instead raced
# the builder's own shutdown.) So this registers a one-shot SYSTEM scheduled
# task, which unlike a child process of this WinRM session keeps running after
# the session ends, starts it and exits 0. The task waits $delaySeconds so this
# provisioner returns cleanly, then runs sysprep, which powers the VM off when
# done. The next Packer provisioner (shared/wait-for-vm-stopped.sh) polls the
# Proxmox API until the VM is stopped; the builder then converts it to a
# template. The clone's FirstLogonCommands delete the leftover task.
#
# If sysprep fails, the VM stays on and the wait times out: read
# C:\Windows\System32\Sysprep\Panther\setuperr.log on the console. Common
# Windows 11 cause: an Appx package installed for a user but not provisioned
# for all users (setupact.log names it).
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

Write-Host ""
Write-Host "sysprep /generalize /oobe /shutdown /quiet /unattend:$answerFileDst starts in ${delaySeconds}s (task $taskName)."
Write-Host "WinRM will drop when sysprep resets the network; Packer now waits for the VM to power off."
exit 0
