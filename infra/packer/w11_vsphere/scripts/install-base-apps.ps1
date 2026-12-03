# install-base-apps.ps1
# ======================
# Installs common VDI desktop applications using Chocolatey.
# Runs after install-chocolatey.ps1 during the Packer build.
#
# These apps are baked into the gold image so every VDI desktop
# has them from first boot. Additional apps can be added by:
#   - Editing this list and rebuilding the template
#   - Using App Volumes for layered apps
#   - Using the Praxova agent (Praxova) for on-demand installs

Write-Host "=== Installing Base VDI Applications ==="

# Verify Chocolatey is available
if (-not (Test-Path "$env:ProgramData\chocolatey\choco.exe")) {
    Write-Error "Chocolatey not found -- install-chocolatey.ps1 must run first"
    exit 1
}

# Reload PATH in case this is a fresh session
$env:Path = [System.Environment]::GetEnvironmentVariable("Path", "Machine") + ";" +
            [System.Environment]::GetEnvironmentVariable("Path", "User")

# ── Application list ─────────────────────────────────────────────────────────
# Add or remove packages as needed for your VDI environment.
# Search available packages: https://community.chocolatey.org/packages

$applications = @(
    "7zip",
    "googlechrome",
    "adobereader",
    "vlc",
    "notepadplusplus",
    "microsoft-edge"
)

$failed = @()

foreach ($app in $applications) {
    Write-Host "Installing $app..."
    $result = choco install $app -y --no-progress --ignore-checksums 2>&1
    if ($LASTEXITCODE -ne 0) {
        Write-Host "  WARNING: $app may have failed (exit code: $LASTEXITCODE)"
        $failed += $app
    } else {
        Write-Host "  $app installed successfully."
    }
}

# ── Summary ───────────────────────────────────────────────────────────────────
Write-Host ""
Write-Host "=== Base Applications Installation Complete ==="
Write-Host "Installed: $($applications.Count - $failed.Count) / $($applications.Count)"

if ($failed.Count -gt 0) {
    Write-Host "Failed or warning: $($failed -join ', ')"
    Write-Host "These may still be usable -- Chocolatey sometimes returns non-zero"
    Write-Host "for packages that installed but had post-install script issues."
}
