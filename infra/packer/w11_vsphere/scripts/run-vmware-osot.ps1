# run-vmware-osot.ps1
# ====================
# Downloads and runs VMware OS Optimization Tool (OSOT) for Windows 11 VDI.
#
# OSOT applies VDI-specific optimizations: disables unnecessary services,
# scheduled tasks, visual effects, Store auto-updates, tunes Defender, etc.
#
# Runs AFTER all apps are installed but BEFORE sysprep.
#
# NOTE: All comments and strings use ASCII only (no special characters).
# WinRM file transfer can corrupt non-ASCII characters like em dashes.

Write-Host "=== Running VMware OS Optimization Tool (OSOT) ==="

$osotDir      = "C:\Tools\OSOT"
$osotZipPath  = "C:\Windows\Temp\OSOT.zip"
$osotExe      = "$osotDir\VMwareOSOT.exe"

# Download OSOT
Write-Host "Downloading VMware OSOT..."

[System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12

$downloadUrl = "https://flings.vmware.com/api/v1/flings/os-optimization-tool/download"
$downloaded = $false

try {
    Invoke-WebRequest -Uri $downloadUrl -OutFile $osotZipPath -UseBasicParsing -ErrorAction Stop
    $downloaded = $true
    Write-Host "Downloaded OSOT from Flings."
} catch {
    Write-Host "Direct Flings download failed: $_"
    Write-Host "Trying alternative locations..."
}

if (-not $downloaded) {
    $alternativePaths = @("\\10.0.0.200\Share\OSOT\OSOT.zip", "C:\Installers\OSOT.zip")
    foreach ($altPath in $alternativePaths) {
        if (Test-Path $altPath) {
            Copy-Item -Path $altPath -Destination $osotZipPath -Force
            $downloaded = $true
            Write-Host "Found OSOT at $altPath"
            break
        }
    }
}

if (-not $downloaded) {
    Write-Host ""
    Write-Host "WARNING: Could not download OSOT automatically."
    Write-Host "Download manually from https://flings.vmware.com/os-optimization-tool"
    Write-Host "Place the ZIP at \\10.0.0.200\Share\OSOT\OSOT.zip or C:\Installers\OSOT.zip"
    Write-Host ""
    Write-Host "Skipping OSOT -- build will continue without optimizations."
    Write-Host "=== OSOT skipped (download failed) ==="
    exit 0
}

# Extract
Write-Host "Extracting OSOT..."

New-Item -Path $osotDir -ItemType Directory -Force | Out-Null
Expand-Archive -Path $osotZipPath -DestinationPath $osotDir -Force

if (-not (Test-Path $osotExe)) {
    $nested = Get-ChildItem -Path $osotDir -Filter "VMwareOSOT.exe" -Recurse | Select-Object -First 1
    if ($nested) {
        $osotExe = $nested.FullName
        $osotDir = $nested.DirectoryName
        Write-Host "Found OSOT at: $osotExe"
    } else {
        Write-Host "WARNING: VMwareOSOT.exe not found in ZIP."
        Get-ChildItem -Path $osotDir -Recurse | ForEach-Object { Write-Host "  $($_.FullName)" }
        Write-Host "Skipping OSOT -- EXE not found in archive."
        Write-Host "=== OSOT skipped (exe not found) ==="
        exit 0
    }
}

# Run OSOT
# -o = optimize (apply changes), -a = accept all recommendations
Write-Host "Running OSOT in optimize mode..."
Write-Host "This applies VDI-specific optimizations (services, tasks, visual effects)..."

$osotArgs = "-o -a"
$outLog = "C:\Windows\Temp\osot-output.log"
$errLog = "C:\Windows\Temp\osot-error.log"

$process = Start-Process -FilePath $osotExe -ArgumentList $osotArgs -Wait -PassThru -NoNewWindow -RedirectStandardOutput $outLog -RedirectStandardError $errLog

Write-Host "OSOT exit code: $($process.ExitCode)"

if (Test-Path $outLog) {
    $output = Get-Content $outLog -ErrorAction SilentlyContinue
    if ($output) {
        Write-Host ""
        Write-Host "OSOT Output (last 20 lines):"
        $output | Select-Object -Last 20 | ForEach-Object { Write-Host "  $_" }
    }
}

if (Test-Path $errLog) {
    $errors = Get-Content $errLog -ErrorAction SilentlyContinue
    if ($errors) {
        Write-Host ""
        Write-Host "OSOT Errors:"
        $errors | ForEach-Object { Write-Host "  $_" }
    }
}

# Cleanup
Remove-Item -Path $osotZipPath -Force -ErrorAction SilentlyContinue

Write-Host ""
Write-Host "=== VMware OSOT complete ==="
