# ============================================================================
# Shared commands for the Windows clone provisioners (DC01, TOOL01, CLIENT01,
# CLIENT02, HORIZON-CS01). Each is a format() template; pass the values named
# in its comment. remote-exec writes these into a .cmd batch file that sshd
# runs with cmd.exe, so they must not contain a literal '%' (cmd eats it).
# ============================================================================

locals {
  # Runs C:\setup\<script> (format arg: the script's file name) with the
  # parameters in C:\setup\setup-params.json, which a "file" provisioner
  # uploads just before (content = jsonencode({...})). Parameters travel in a
  # file, not on the command line: cmd.exe drops '%', a ' or " in a password
  # breaks the quoting, and the command line is visible to other processes.
  # The file holds passwords, so it is deleted as soon as it has been read.
  windows_setup_command = "powershell.exe -NonInteractive -ExecutionPolicy Bypass -Command \"$f = 'C:\\setup\\setup-params.json'; $p = Get-Content -Raw -Encoding UTF8 $f | ConvertFrom-Json; Remove-Item $f -Force; $h = @{}; foreach ($q in $p.PSObject.Properties) { $h[$q.Name] = [string]$q.Value }; & 'C:\\setup\\%s' @h\""

  # Runs on DC01 (format arg: the member's computer name). Waits up to 10 min
  # for the member's AD computer account, which Add-Computer creates in
  # setup-member.ps1 Phase 2b, then waits 90s for the member's post-join
  # reboot so the member check below does not connect just before it. A stale
  # account from an earlier build passes this wait at once; the member check
  # still fails if the member itself is not joined.
  windows_wait_for_computer_account = "powershell.exe -NonInteractive -Command \"$n = '%s'; $found = $false; for ($i = 1; $i -le 40; $i++) { try { Get-ADComputer -Identity $n -ErrorAction Stop | Out-Null; $found = $true; break } catch { Write-Host ('Waiting for AD computer account ' + $n + '... attempt ' + $i + '/40'); Start-Sleep -Seconds 15 } }; if (-not $found) { Write-Host ('ERROR: no AD computer account for ' + $n + ' after 10 minutes. Check C:\\setup\\phase2b.log on ' + $n + '.'); exit 1 }; Write-Host ('AD computer account for ' + $n + ' exists. Waiting 90s for its post-join reboot.'); Start-Sleep -Seconds 90\""

  # Runs on the member (format args: computer name, AD domain). Prints its
  # state and exits 1 unless it has the expected name and is in the domain.
  windows_member_verify = "powershell.exe -NonInteractive -Command \"$cs = Get-CimInstance Win32_ComputerSystem; Write-Host '=== %[1]s Verification ==='; Write-Host ('Hostname: ' + $env:COMPUTERNAME); Write-Host ('IP: ' + ((Get-NetIPAddress -AddressFamily IPv4 -InterfaceAlias 'Ethernet*' -ErrorAction SilentlyContinue).IPAddress -join ', ')); Write-Host ('Domain: ' + $cs.Domain); if ($env:COMPUTERNAME -ne '%[1]s' -or -not $cs.PartOfDomain -or $cs.Domain -ne '%[2]s') { Write-Host 'ERROR: %[1]s is not joined to %[2]s. Check C:\\setup\\phase2a.log and phase2b.log.'; exit 1 }; Write-Host '=== %[1]s is healthy ==='\""
}
