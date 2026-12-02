# configure-win11.ps1
# ====================
# Configures Windows 11 for a managed VDI/enterprise environment.
# Reused from the Proxmox template — identical logic applies on vSphere.
#
# What this does:
#   - Removes pre-installed consumer apps (Xbox, Teams personal, Weather, etc.)
#   - Disables telemetry and consumer experience features
#   - Configures power settings for a VM (no sleep/hibernate)
#   - Enables Remote Desktop
#   - Disables fast startup
#   - Restores classic right-click context menu
#
# What this does NOT do:
#   - Remove Microsoft Store (Chocolatey and agents may need it)
#   - Disable Windows Update (managed via WSUS/GPO in production)
#   - Configure user-level settings (those belong in GPO or DEM)

Write-Host "=== Configuring Windows 11 for VDI environment ==="

# ── Remove consumer pre-installed apps ────────────────────────────────────────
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
    "MicrosoftTeams",
    "Microsoft.ZuneMusic",
    "Microsoft.ZuneVideo",
    "Microsoft.Getstarted",
    "Microsoft.Todos",
    "Microsoft.PowerAutomateDesktop",
    "Microsoft.3DBuilder",
    "Microsoft.Print3D",
    "Microsoft.OneConnect",
    "Microsoft.Office.OneNote"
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
        "AllowTelemetry" = 0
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
Write-Host "[3/6] Configuring power settings (no sleep/hibernate for VM)..."

powercfg /change standby-timeout-ac 0
powercfg /change standby-timeout-dc 0
powercfg /change hibernate-timeout-ac 0
powercfg /change hibernate-timeout-dc 0
powercfg /change monitor-timeout-ac 0
powercfg /change monitor-timeout-dc 0
powercfg /h off

Write-Host "  Power settings configured."

# ── Enable Remote Desktop ─────────────────────────────────────────────────────
Write-Host "[4/6] Enabling Remote Desktop..."

Set-ItemProperty -Path "HKLM:\System\CurrentControlSet\Control\Terminal Server" -Name "fDenyTSConnections" -Value 0 -Type DWord
Enable-NetFirewallRule -DisplayGroup "Remote Desktop" -ErrorAction SilentlyContinue

Write-Host "  Remote Desktop enabled."

# ── Disable Fast Startup ──────────────────────────────────────────────────────
Write-Host "[5/6] Disabling Fast Startup..."

Set-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power" -Name "HiberbootEnabled" -Value 0 -Type DWord

Write-Host "  Fast Startup disabled."

# ── Restore classic context menu ──────────────────────────────────────────────
Write-Host "[6/6] Restoring classic right-click context menu..."

$contextMenuKey = "HKCU:\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32"
if (-not (Test-Path $contextMenuKey)) {
    New-Item -Path $contextMenuKey -Force | Out-Null
}
Set-ItemProperty -Path $contextMenuKey -Name "(Default)" -Value "" -Type String

Write-Host "  Classic context menu restored."

Write-Host ""
Write-Host "=== Windows 11 VDI configuration complete ==="
