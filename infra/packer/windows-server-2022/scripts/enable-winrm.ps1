# ============================================================================
# enable-winrm.ps1 — Configure WinRM for Packer communication
# Runs during first logon via autounattend.xml FirstLogonCommands
# ============================================================================

# Signal that this script ran (prevents fallback from running)
New-Item -Path C:\packer-complete -ItemType File -Force | Out-Null

# Set network to Private (WinRM won't work on Public)
$networkProfile = Get-NetConnectionProfile
Set-NetConnectionProfile -InterfaceIndex $networkProfile.InterfaceIndex -NetworkCategory Private

# Enable PSRemoting and WinRM
Enable-PSRemoting -Force -SkipNetworkProfileCheck

# Configure WinRM for Packer
winrm quickconfig -quiet
winrm set winrm/config/service '@{AllowUnencrypted="true"}'
winrm set winrm/config/service/auth '@{Basic="true"}'
winrm set winrm/config/client/auth '@{Basic="true"}'
winrm set winrm/config '@{MaxTimeoutms="1800000"}'
winrm set winrm/config/winrs '@{MaxMemoryPerShellMB="2048"}'

# Allow WinRM through firewall
netsh advfirewall firewall add rule name="WinRM-HTTP" dir=in localport=5985 protocol=tcp action=allow
netsh advfirewall firewall add rule name="WinRM-HTTPS" dir=in localport=5986 protocol=tcp action=allow

# Restart WinRM service
Restart-Service WinRM

Write-Host "WinRM configured successfully for Packer."
