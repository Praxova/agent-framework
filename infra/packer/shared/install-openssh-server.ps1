# ============================================================================
# install-openssh-server.ps1 - Install and enable the OpenSSH Server
# Shared by the WS2022 and Windows 11 Packer templates.
# ============================================================================
#
# Why: OpenTofu 1.13 dropped WinRM for provisioners, so infra/opentofu reaches
# fresh clones over SSH (connection type "ssh", target_platform "windows").
# Packer itself still builds the template over WinRM.
#
# What it does:
#   1. Installs the OpenSSH.Server capability (Features on Demand). On WS2022
#      and Windows 11 the payload comes from Windows Update, so the build VM
#      needs internet access (BUILD_DNS, default 8.8.8.8).
#   2. Sets sshd to start automatically, but does NOT start it now: sshd makes
#      its host keys on first start, and keys made here would be baked into the
#      template and shared by every clone. Each clone makes its own on first
#      boot. Any keys that already exist are deleted (sysprep.ps1 does too).
#   3. Makes sure the OpenSSH-Server-In-TCP firewall rule (port 22) exists and
#      is enabled for all profiles. Clones also turn the firewall off in
#      sysprep-unattend.xml, so this only matters if it is turned back on.
#
# The default shell stays cmd.exe, which is what OpenTofu's remote-exec expects
# for target_platform "windows" (it uploads and runs a .cmd script).
#
# Run this after the last restart before sysprep, so sshd never starts in the
# build VM.
# ============================================================================
<#
.SYNOPSIS
    Installs the OpenSSH Server capability, sets sshd to Automatic without
    starting it, and opens TCP 22.
.EXAMPLE
    # Packer powershell provisioner (WinRM), before sysprep.ps1:
    #   provisioner "powershell" { script = "${path.root}/../shared/install-openssh-server.ps1" }
    .\install-openssh-server.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"
$capabilityName = "OpenSSH.Server~~~~0.0.1.0"

# -- 1. Install the capability (retry: Features on Demand downloads can be flaky)
$state = (Get-WindowsCapability -Online -Name $capabilityName).State
if ($state -ne "Installed") {
    $attempt = 0
    while ($attempt -lt 3 -and $state -ne "Installed") {
        $attempt++
        Write-Host "Installing $capabilityName (attempt $attempt of 3)..."
        try {
            Add-WindowsCapability -Online -Name $capabilityName | Out-Null
        } catch {
            Write-Host "Add-WindowsCapability failed: $_"
            Start-Sleep -Seconds 30
        }
        $state = (Get-WindowsCapability -Online -Name $capabilityName).State
    }
}
if ($state -ne "Installed") {
    Write-Host "ERROR: $capabilityName is '$state', not 'Installed'. Check that the build VM can reach Windows Update."
    exit 1
}
Write-Host "$capabilityName is installed."

# -- 2. Start automatically on the clones, but not now; no host keys in the template
$svc = Get-Service -Name sshd -ErrorAction SilentlyContinue
if (-not $svc) {
    Write-Host "ERROR: the sshd service is missing after installing $capabilityName."
    exit 1
}
if ($svc.Status -ne "Stopped") {
    Stop-Service -Name sshd -Force
}
Set-Service -Name sshd -StartupType Automatic
Remove-Item -Path "C:\ProgramData\ssh\ssh_host_*" -Force -ErrorAction SilentlyContinue
Write-Host "sshd set to Automatic (host keys are generated on each clone's first boot)."

# -- 3. Firewall rule for port 22
$rule = Get-NetFirewallRule -Name "OpenSSH-Server-In-TCP" -ErrorAction SilentlyContinue
if ($rule) {
    Set-NetFirewallRule -Name "OpenSSH-Server-In-TCP" -Enabled True -Profile Any
} else {
    New-NetFirewallRule -Name "OpenSSH-Server-In-TCP" -DisplayName "OpenSSH Server (sshd)" `
        -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22 -Profile Any | Out-Null
}
Write-Host "Firewall rule OpenSSH-Server-In-TCP allows TCP 22 on all profiles."

exit 0
