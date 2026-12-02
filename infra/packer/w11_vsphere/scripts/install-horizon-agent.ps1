# install-horizon-agent.ps1
# ==========================
# Silently installs Horizon Agent on the Windows 11 VDI gold image.
#
# The installer is downloaded via HTTP from the workstation (fast) instead
# of using WinRM file provisioner (base64 over HTTP = painfully slow).
#
# Requires env var HORIZON_AGENT_URL set by the Packer provisioner, e.g.:
#   http://10.0.0.1:8080/Omnissa-Horizon-Agent-x86_64-2506-8.16.1.exe
#
# Features enabled:
#   Core, RTAV, ClientDriveRedirection, TSMMR, PrintRedir, HznVaudio, PerfTracker
#
# VDM_VC_MANAGED_AGENT=1 = VM is managed by vCenter (required for pools).
#
# NOTE: All strings use ASCII only -- WinRM corrupts non-ASCII characters.

Write-Host "=== Installing Horizon Agent ==="

$installerPath = "C:\Windows\Temp\VMware-Horizon-Agent.exe"

# Download from workstation HTTP server
$url = $env:HORIZON_AGENT_URL
if (-not $url) {
    Write-Error "HORIZON_AGENT_URL environment variable not set."
    Write-Host "This should be set by the Packer provisioner environment_vars."
    exit 1
}

Write-Host "Downloading Horizon Agent from: $url"
Write-Host "(This should take under a minute over the local network)"

[System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12

try {
    (New-Object System.Net.WebClient).DownloadFile($url, $installerPath)
} catch {
    Write-Error "Download failed: $_"
    Write-Host ""
    Write-Host "Make sure you started the HTTP server on your workstation:"
    Write-Host "  cd installers && python3 -m http.server 8080"
    exit 1
}

$fileInfo = Get-Item $installerPath
Write-Host "Downloaded: $($fileInfo.Name)"
Write-Host "Size: $([math]::Round($fileInfo.Length / 1MB, 1)) MB"

# Install
Write-Host "Running Horizon Agent silent install..."
Write-Host "(This takes 3-5 minutes)"

# Omnissa Horizon Agent REQUIRES the Windows Firewall SERVICE (MpsSvc) to be
# running. It checks the service status, not whether profiles are blocking.
# Our autounattend.xml disables firewall profiles for WinRM access, but the
# service itself must be running for the agent installer to proceed.
Write-Host "Ensuring Windows Firewall service is running (required by Horizon Agent)..."
# MpsSvc is a protected service -- Set-Service and sc.exe both get Access Denied.
# Set the startup type via the registry directly.
# Value 2 = Automatic, 3 = Manual, 4 = Disabled
Set-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Services\MpsSvc" -Name "Start" -Value 2 -Type DWord
& net start MpsSvc 2>&1 | Out-Null
$fwSvc = Get-Service -Name MpsSvc -ErrorAction SilentlyContinue
$startType = (Get-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Services\MpsSvc" -Name "Start").Start
Write-Host "  MpsSvc service: $($fwSvc.Status) (Registry Start: $startType)"

# Also re-enable firewall profiles (agent checks these too)
Set-NetFirewallProfile -Profile Domain,Public,Private -Enabled True
Write-Host "  Firewall profiles: Enabled (will be disabled again post-install)"

# Omnissa 2506 (8.16.1) feature names -- several renamed from VMware era:
#   V4V -> PrintRedir, VmwVaudio -> HznVaudio
# Full list from MSI RegistryFeatureState: Core, RTAV, ClientDriveRedirection,
#   TSMMR, PrintRedir, HznVaudio, PerfTracker, BlastUDP, USB, SmartCard,
#   ScannerRedirection, SerialPortRedirection, GEOREDIR, HelpDesk, PSG,
#   FIDO2Redirection, HznVdisplay, HznVidd, URLRedirection, UNCRedirection, etc.
$features = "Core,RTAV,ClientDriveRedirection,TSMMR,PrintRedir,HznVaudio,PerfTracker"

Write-Host "Features: $features"

# Write a batch file to run the installer. This eliminates all quoting issues
# that occur when PowerShell -> WinRM -> cmd /c -> bootstrapper -> msiexec
# all try to interpret the same set of nested quotes differently.
$batFile = "C:\Windows\Temp\install-horizon.bat"
$logFile = "C:\Windows\Temp\horizon-msi.log"

$batContent = "@echo off`r`n"
$batContent += "`"$installerPath`" /s /v`"/qn REBOOT=ReallySuppress VDM_VC_MANAGED_AGENT=1 ADDLOCAL=$features /l*v $logFile`"`r`n"
$batContent += "echo EXIT_CODE=%ERRORLEVEL%`r`n"

Set-Content -Path $batFile -Value $batContent -Encoding ASCII
Write-Host "Batch file contents:"
Get-Content $batFile | ForEach-Object { Write-Host "  $_" }

Write-Host ""
Write-Host "Executing batch file..."
$process = Start-Process -FilePath "cmd.exe" -ArgumentList "/c $batFile" -Wait -PassThru -NoNewWindow

# Check result
# 0 = success, 3010 = success + reboot needed, 1641 = reboot initiated
Write-Host "Horizon Agent exit code: $($process.ExitCode)"

if ($process.ExitCode -eq 0) {
    Write-Host "Horizon Agent installed successfully."
} elseif ($process.ExitCode -eq 3010) {
    Write-Host "Horizon Agent installed successfully (reboot required)."
    Write-Host "Packer windows-restart will handle the reboot."
} elseif ($process.ExitCode -eq 1641) {
    Write-Host "Horizon Agent installed -- installer initiated reboot."
} else {
    Write-Error "Horizon Agent installation failed with exit code: $($process.ExitCode)"
    Write-Host ""
    Write-Host "=== DUMPING INSTALLER LOGS ==="
    Write-Host ""

    # Dump the Horizon MSI log first (most useful)
    if (Test-Path "C:\Windows\Temp\horizon-msi.log") {
        Write-Host "--- C:\Windows\Temp\horizon-msi.log (last 100 lines) ---"
        Get-Content "C:\Windows\Temp\horizon-msi.log" -Tail 100 -ErrorAction SilentlyContinue | ForEach-Object { Write-Host $_ }
        Write-Host "--- end horizon-msi.log ---"
    } else {
        Write-Host "No horizon-msi.log found (installer may not have started MSI phase)"
    }

    # Also dump vminst logs
    $logLocations = @(
        "C:\Users\Administrator\AppData\Local\Temp",
        "C:\Windows\Temp",
        "$env:TEMP"
    )
    foreach ($loc in $logLocations) {
        $logs = Get-ChildItem -Path $loc -Filter "vminst*.log" -ErrorAction SilentlyContinue
        foreach ($log in $logs) {
            Write-Host "--- $($log.FullName) (last 100 lines) ---"
            Get-Content $log.FullName -Tail 100 -ErrorAction SilentlyContinue | ForEach-Object { Write-Host $_ }
            Write-Host "--- end $($log.Name) ---"
            Write-Host ""
        }
    }

    # Also check for MSI logs
    $msiLogs = Get-ChildItem -Path "C:\Users\Administrator\AppData\Local\Temp" -Filter "MSI*.LOG" -ErrorAction SilentlyContinue
    foreach ($log in $msiLogs) {
        Write-Host "--- $($log.FullName) (last 50 lines) ---"
        Get-Content $log.FullName -Tail 50 -ErrorAction SilentlyContinue | ForEach-Object { Write-Host $_ }
        Write-Host "--- end $($log.Name) ---"
    }

    Write-Host ""
    Write-Host "Common causes of 1603:"
    Write-Host "  - VMware Tools not installed or not running"
    Write-Host "  - .NET Framework version mismatch"
    Write-Host "  - Installer version incompatible with this Windows build"
    Write-Host "  - Argument quoting issue with bootstrapper EXE"
    exit 1
}

# Verify services
Write-Host ""
Write-Host "Checking Horizon Agent services..."

# Re-disable firewall profiles for remaining Packer provisioners (WinRM access).
# The MpsSvc service stays running (Horizon needs it), but profiles stop blocking.
Write-Host "Re-disabling firewall profiles for WinRM access..."
Set-NetFirewallProfile -Profile Domain,Public,Private -Enabled False

$horizonServices = @("vmwsprrdpwks", "WSNM", "vmwsprbroker")

foreach ($svc in $horizonServices) {
    $service = Get-Service -Name $svc -ErrorAction SilentlyContinue
    if ($service) {
        Write-Host "  $svc : $($service.Status) (StartType: $($service.StartType))"
    } else {
        Write-Host "  $svc : Not found (may appear after reboot)"
    }
}

# Cleanup
Remove-Item -Path $installerPath -Force -ErrorAction SilentlyContinue
Write-Host "Cleaned up installer."

Write-Host ""
Write-Host "=== Horizon Agent installation complete ==="

# Force clean exit -- PowerShell can accumulate non-zero $LASTEXITCODE
# from commands like Get-Service returning "not found", which makes the
# overall script exit non-zero even though everything succeeded.
exit 0
