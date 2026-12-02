# enable-winrm.ps1
# =================
# Called by autounattend.xml FirstLogonCommands during first boot after OS install.
# Configures WinRM so Packer can connect via the winrm communicator.
#
# This is a lab/build-time configuration — Basic auth + no encryption is
# intentional for the isolated build network. Do not replicate in production.

Write-Host "=== Configuring WinRM for Packer connectivity ==="

# Enable WinRM service and configure listener
winrm quickconfig -quiet

# Allow unencrypted traffic (required for Packer's winrm_use_ssl=false)
winrm set winrm/config/service '@{AllowUnencrypted="true"}'

# Enable Basic authentication
winrm set winrm/config/service/auth '@{Basic="true"}'

# Increase timeouts for slow provisioners
winrm set winrm/config '@{MaxTimeoutms="1800000"}'

# Trust all hosts (build network is isolated)
Set-Item WSMan:\localhost\Client\TrustedHosts -Value "*" -Force

# Ensure WinRM starts automatically
Set-Service WinRM -StartupType Automatic

# Verify
$winrmStatus = (Get-Service WinRM).Status
Write-Host "WinRM service status: $winrmStatus"
Write-Host "=== WinRM configuration complete ==="
