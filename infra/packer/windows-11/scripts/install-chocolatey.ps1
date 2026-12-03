# install-chocolatey.ps1
# =======================
# Installs Chocolatey package manager on the Windows 11 gold image.
# No packages are installed here — the Praxova agent installs packages on demand
# when users request applications through the helpdesk portal.
#
# After this runs:
#   - choco.exe is at C:\ProgramData\chocolatey\bin\choco.exe
#   - PATH includes the Chocolatey bin directory (system-wide)
#   - The Praxova agent can run: choco install <package> -y --no-progress
#
# Chocolatey requires TLS 1.2+ for the community repository.

Write-Host "=== Installing Chocolatey Package Manager ==="

# Check if already installed (idempotent)
if (Test-Path "$env:ProgramData\chocolatey\choco.exe") {
    $version = & "$env:ProgramData\chocolatey\choco.exe" --version 2>&1
    Write-Host "Chocolatey already installed: $version"
    Write-Host "=== Chocolatey installation skipped (already present) ==="
    exit 0
}

# Enforce TLS 1.2 — required for community.chocolatey.org
[System.Net.ServicePointManager]::SecurityProtocol = `
    [System.Net.ServicePointManager]::SecurityProtocol -bor 3072

# Allow script execution for this process only
Set-ExecutionPolicy Bypass -Scope Process -Force

Write-Host "Downloading and installing Chocolatey..."

try {
    Invoke-Expression (
        (New-Object System.Net.WebClient).DownloadString(
            'https://community.chocolatey.org/install.ps1'
        )
    )
} catch {
    Write-Error "Chocolatey installation failed: $_"
    exit 1
}

# Reload PATH so choco is available in this session
$env:Path = [System.Environment]::GetEnvironmentVariable("Path", "Machine") + ";" +
            [System.Environment]::GetEnvironmentVariable("Path", "User")

# Verify installation
if (Test-Path "$env:ProgramData\chocolatey\choco.exe") {
    $version = & choco --version 2>&1
    Write-Host "Chocolatey installed successfully: $version"
} else {
    Write-Error "Chocolatey installation failed — choco.exe not found"
    exit 1
}

# Configure Chocolatey defaults appropriate for an agent-managed machine:
#   - Confirm prompts disabled (agent runs non-interactively)
#   - Allow global confirmation to avoid -y flag requirement
Write-Host "Configuring Chocolatey defaults..."
choco feature enable -n=allowGlobalConfirmation --yes
choco feature enable -n=useRememberedArgumentsForUpgrades --yes

Write-Host ""
Write-Host "Chocolatey is ready. The Praxova agent can install packages using:"
Write-Host "  choco install <package> -y --no-progress"
Write-Host ""
Write-Host "=== Chocolatey installation complete ==="
