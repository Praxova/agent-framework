# configure-win11.ps1
# ====================
# Configures Windows 11 for a managed lab/enterprise environment.
# Runs as a Packer provisioner after Chocolatey is installed.
#
# What this does:
#   - Removes pre-installed consumer apps (Xbox, Teams personal, Weather, etc.)
#   - Disables telemetry and consumer experience features
#   - Configures power settings for a VM (no sleep/hibernate)
#   - Enables Remote Desktop (for management — WinRM is already enabled)
#   - Disables fast startup (causes issues with domain joins in some configurations)
#
# What this does NOT do:
#   - Remove Microsoft Store (Chocolatey and Praxova agent may need it)
#   - Disable Windows Update (managed centrally or via WSUS in production)
#   - Configure user-level settings (those belong in Group Policy or DEM)

Write-Host "=== Configuring Windows 11 for managed environment ==="

# ── Remove consumer pre-installed apps ────────────────────────────────────────
# These are AppX packages that ship with Windows 11 but are not useful in a
# managed lab environment. We remove the provisioned packages so they don't
# appear for new users either.

Write-Host "[1/6] Removing consumer AppX packages..."

$appsToRemove = @(
    "Microsoft.XboxApp",
    "Microsoft.XboxGamingOverlay",
    "Microsoft.XboxGameOverlay",
    "Microsoft.XboxSpeechToTextOverlay",
    "Microsoft.XboxIdentityProvider",
    "Microsoft.GamingApp",
    "Microsoft.BingWeather",
    "Microsoft.BingNews",
    "Microsoft.BingFinance",
    "Microsoft.BingSports",
    "Microsoft.MicrosoftSolitaireCollection",
    "Microsoft.MixedReality.Portal",
    "Microsoft.People",
    "Microsoft.SkypeApp",
    "MicrosoftTeams",              # Teams Personal (not Teams Work — that's different)
    "Microsoft.ZuneMusic",
    "Microsoft.ZuneVideo",
    "Microsoft.Getstarted",
    "Microsoft.Todos",
    "Microsoft.PowerAutomateDesktop",
    "Microsoft.3DBuilder",
    "Microsoft.Print3D",
    "Microsoft.OneConnect",
    "Microsoft.Office.OneNote"     # Pre-installed stub — full Office is separate
)

foreach ($app in $appsToRemove) {
    $pkg = Get-AppxProvisionedPackage -Online | Where-Object { $_.DisplayName -eq $app }
    if ($pkg) {
        Write-Host "  Removing: $app"
        Remove-AppxProvisionedPackage -Online -PackageName $pkg.PackageName -ErrorAction SilentlyContinue | Out-Null
    }

    $installed = Get-AppxPackage -AllUsers -Name $app -ErrorAction SilentlyContinue
    if ($installed) {
        Remove-AppxPackage -Package $installed.PackageFullName -AllUsers -ErrorAction SilentlyContinue
    }
}

Write-Host "  Done removing consumer apps."

# ── Disable telemetry ─────────────────────────────────────────────────────────
Write-Host "[2/6] Disabling telemetry and consumer features..."

$telemetryKeys = @{
    "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection" = @{
        "AllowTelemetry" = 0  # 0 = Security (minimum), 1 = Basic, 3 = Full
    }
    "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\DataCollection" = @{
        "AllowTelemetry" = 0
    }
    "HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent" = @{
        "DisableWindowsConsumerFeatures" = 1
        "DisableSoftLanding"             = 1
    }
    "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Advertising" = @{
        "DisabledByGroupPolicy" = 1
    }
}

foreach ($keyPath in $telemetryKeys.Keys) {
    if (-not (Test-Path $keyPath)) {
        New-Item -Path $keyPath -Force | Out-Null
    }
    foreach ($valueName in $telemetryKeys[$keyPath].Keys) {
        Set-ItemProperty -Path $keyPath -Name $valueName -Value $telemetryKeys[$keyPath][$valueName] -Type DWord
        Write-Host "  Set: $keyPath\$valueName = $($telemetryKeys[$keyPath][$valueName])"
    }
}

# ── Power configuration for VM ────────────────────────────────────────────────
# VMs don't need sleep or hibernate — these cause issues with WinRM and
# scheduled tasks that expect the machine to always be reachable.
Write-Host "[3/6] Configuring power settings (no sleep/hibernate for VM)..."

powercfg /change standby-timeout-ac 0
powercfg /change standby-timeout-dc 0
powercfg /change hibernate-timeout-ac 0
powercfg /change hibernate-timeout-dc 0
powercfg /change monitor-timeout-ac 0
powercfg /change monitor-timeout-dc 0
powercfg /h off   # Disable hibernation file (saves ~4GB on 4GB RAM VM)

Write-Host "  Power settings configured."

# ── Enable Remote Desktop ─────────────────────────────────────────────────────
Write-Host "[4/6] Enabling Remote Desktop..."

Set-ItemProperty -Path "HKLM:\System\CurrentControlSet\Control\Terminal Server" `
    -Name "fDenyTSConnections" -Value 0 -Type DWord

# Allow RDP through firewall (disabled globally, but rule is still useful when
# firewall is re-enabled post-domain-join via Group Policy)
Enable-NetFirewallRule -DisplayGroup "Remote Desktop" -ErrorAction SilentlyContinue

Write-Host "  Remote Desktop enabled."

# ── Disable Fast Startup ──────────────────────────────────────────────────────
# Fast Startup (hybrid shutdown) keeps the kernel session alive on disk.
# This can interfere with domain join and sysprep in some edge cases.
Write-Host "[5/6] Disabling Fast Startup..."

Set-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power" `
    -Name "HiberbootEnabled" -Value 0 -Type DWord

Write-Host "  Fast Startup disabled."

# ── Disable Windows 11 context menu (optional — remove if you prefer new menu) ─
# Windows 11 uses a two-click context menu by default. The classic full menu
# is more useful in an admin/lab environment.
Write-Host "[6/6] Restoring classic right-click context menu..."

$contextMenuKey = "HKCU:\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32"
if (-not (Test-Path $contextMenuKey)) {
    New-Item -Path $contextMenuKey -Force | Out-Null
}
Set-ItemProperty -Path $contextMenuKey -Name "(Default)" -Value "" -Type String

Write-Host "  Classic context menu restored."

Write-Host ""
Write-Host "=== Windows 11 configuration complete ==="
