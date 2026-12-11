<#
.SYNOPSIS
    Installs (or upgrades) PraxovaToolServer.msi on TOOL01 and checks the service.

.DESCRIPTION
    Run by null_resource.tool01_deploy_toolserver (tool01-deploy.tf) over SSH.
    OpenTofu uploads C:\setup\PraxovaToolServer.msi and C:\setup\toolserver-params.json,
    a JSON object of MSI properties (SERVICE_ACCOUNT, SERVICE_ACCOUNT_PASSWORD,
    CERT_PATH, CERT_KEY_PATH, DOMAIN_NAME, HTTPS_PORT, HTTP_PORT). Empty values are
    skipped so the MSI keeps its defaults. The params file can hold the service
    account password, so it is deleted as soon as it has been read, and the
    password is never printed (the MSI marks that property Hidden, which keeps it
    out of the verbose log too).

    On failure the script prints the lines of the verbose MSI log that explain it
    (the action that returned 3 and any "Error NNNN" lines) instead of the log's
    generic tail, and exits 1.

    Not runnable on the Linux workstation; it runs on Windows Server 2022.

.EXAMPLE
    powershell.exe -NonInteractive -ExecutionPolicy Bypass -File C:\setup\install-toolserver.ps1
#>
[CmdletBinding()]
param(
    [string]$MsiPath = 'C:\setup\PraxovaToolServer.msi',
    [string]$ParamsPath = 'C:\setup\toolserver-params.json',
    [string]$LogPath = 'C:\setup\toolserver-install.log',
    [string]$ServiceName = 'PraxovaToolServer'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not (Test-Path $MsiPath)) {
    Write-Host "ERROR: $MsiPath not found."
    exit 1
}

# --- Build the msiexec argument string from the params file -----------------
$properties = @()
$shown = @()
if (Test-Path $ParamsPath) {
    $params = Get-Content -Raw -Encoding UTF8 $ParamsPath | ConvertFrom-Json
    Remove-Item $ParamsPath -Force
    foreach ($p in $params.PSObject.Properties) {
        $value = [string]$p.Value
        if ([string]::IsNullOrEmpty($value)) { continue }
        # msiexec quoting: wrap in double quotes, double any embedded quote
        $properties += ('{0}="{1}"' -f $p.Name, ($value -replace '"', '""'))
        if ($p.Name -eq 'SERVICE_ACCOUNT_PASSWORD') {
            $shown += "$($p.Name)=[REDACTED]"
        } else {
            $shown += "$($p.Name)=$value"
        }
    }
}

$msiArgs = @('/i', "`"$MsiPath`"", '/qn', '/l*v', "`"$LogPath`"") + $properties
Write-Host "Installing $ServiceName from $MsiPath"
Write-Host ("MSI properties: " + $(if ($shown) { $shown -join ' ' } else { '(defaults)' }))

$proc = Start-Process -FilePath msiexec.exe -ArgumentList ($msiArgs -join ' ') -Wait -PassThru -NoNewWindow
$code = $proc.ExitCode

# 3010 = success, reboot required
if ($code -ne 0 -and $code -ne 3010) {
    Write-Host "INSTALL FAILED - msiexec exit code $code. Full log: $LogPath"
    if (Test-Path $LogPath) {
        # The log is UTF-16; Select-String detects that.
        $hits = Select-String -Path $LogPath -Pattern 'Return value 3\.' -Context 30, 0 | Select-Object -First 1
        if ($hits) {
            Write-Host '--- MSI log before the failing action (Return value 3) ---'
            $hits.Context.PreContext | ForEach-Object { Write-Host $_ }
            Write-Host $hits.Line
        }
        Write-Host '--- MSI error lines ---'
        Select-String -Path $LogPath -Pattern 'Error \d{4}\.|error code \d+|Product: .* -- Error' |
            Select-Object -First 20 | ForEach-Object { Write-Host $_.Line }
    }
    # Error 1920 (service failed to start) usually leaves the reason in the event log
    Write-Host '--- Recent Application/System errors ---'
    Get-WinEvent -FilterHashtable @{ LogName = 'Application', 'System'; Level = 2; StartTime = (Get-Date).AddMinutes(-15) } -MaxEvents 10 -ErrorAction SilentlyContinue |
        ForEach-Object { Write-Host ("[{0}] {1}: {2}" -f $_.TimeCreated, $_.ProviderName, ($_.Message -split "`r?`n")[0]) }
    exit 1
}
Write-Host "Install succeeded (exit code $code)."

# --- Service check -------------------------------------------------------------
$svc = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
if (-not $svc) {
    Write-Host "ERROR: service $ServiceName not found after install."
    exit 1
}
if ($svc.Status -ne 'Running') {
    Write-Host "Service status is $($svc.Status); starting it."
    Start-Service $ServiceName
    $svc.WaitForStatus('Running', [TimeSpan]::FromSeconds(30))
}
Write-Host "Service $ServiceName is running."
