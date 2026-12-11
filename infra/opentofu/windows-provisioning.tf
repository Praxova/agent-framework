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

  # Runs on DC01 (format args: the member's computer name, the member's IP).
  # Waits for a join that happens during THIS build, then for the member's
  # post-join reboot, so the member check below runs on the joined machine:
  #   1. Records the AD computer account's pwdLastSet (or that there is none).
  #      An account left by an earlier build of the same name is normal: the
  #      VM was deleted but its computer object stays in AD.
  #   2. Waits up to 15 min for pwdLastSet to change. Add-Computer (Phase 2b
  #      of setup-member.ps1) creates the account or, when it reuses an old
  #      one, resets its password; either way pwdLastSet changes.
  #   3. Waits up to 5 min for the member's sshd (port 22) to go away (the
  #      Phase 2b reboot), then up to 10 min for it to come back, then 30s.
  # A plain "does the account exist" check passed at once on a rebuild and
  # let the member check run before the join (seen 2026-12-11).
  windows_wait_for_member_join = join(" ", [
    "powershell.exe -NonInteractive -Command \"",
    "$n = '%[1]s'; $ip = '%[2]s';",
    "function Get-PwdLastSet { try { (Get-ADComputer -Identity $n -Properties pwdLastSet -ErrorAction Stop).pwdLastSet } catch { $null } };",
    "function Test-Ssh { $c = New-Object System.Net.Sockets.TcpClient; try { $c.ConnectAsync($ip, 22).Wait(3000) } catch { $false } finally { $c.Close() } };",
    "$before = Get-PwdLastSet;",
    "if ($null -eq $before) { Write-Host ('No AD computer account for ' + $n + ' yet. Waiting for the domain join to create it.') }",
    "else { Write-Host ('An AD computer account for ' + $n + ' exists from an earlier build. Waiting for the domain join to reuse it.') };",
    "$joined = $false; $next = 1;",
    "for ($i = 1; $i -le 180; $i++) { $now = Get-PwdLastSet; if ($null -ne $now -and $now -ne $before) { $joined = $true; break }; if ($i -ge $next) { Write-Host ('Waiting for ' + $n + ' to join... ' + (5 * ($i - 1)) + 's'); $next += 12 }; Start-Sleep -Seconds 5 };",
    "if (-not $joined) { Write-Host ('ERROR: ' + $n + ' did not join the domain within 15 minutes. Check C:\\setup\\phase2a.log and phase2b.log on ' + $n + '.'); exit 1 };",
    "Write-Host ($n + ' joined the domain. Waiting for its post-join reboot.');",
    "$down = $false; for ($i = 1; $i -le 60; $i++) { if (-not (Test-Ssh)) { $down = $true; break }; Start-Sleep -Seconds 5 };",
    "if ($down) { Write-Host ($n + ' is rebooting.') } else { Write-Host ('WARNING: did not see ' + $n + ' go down within 5 minutes; checking it anyway.') };",
    "$up = $false; for ($i = 1; $i -le 60; $i++) { if (Test-Ssh) { $up = $true; break }; Start-Sleep -Seconds 10 };",
    "if (-not $up) { Write-Host ('ERROR: ' + $n + ' (' + $ip + ') did not come back on port 22 within 10 minutes.'); exit 1 };",
    "Write-Host ($n + ' is back up. Waiting 30s for its services.'); Start-Sleep -Seconds 30",
    "\"",
  ])

  # Runs on the member (format args: computer name, AD domain). Prints its
  # state and exits 1 unless it has the expected name and is in the domain.
  windows_member_verify = "powershell.exe -NonInteractive -Command \"$cs = Get-CimInstance Win32_ComputerSystem; Write-Host '=== %[1]s Verification ==='; Write-Host ('Hostname: ' + $env:COMPUTERNAME); Write-Host ('IP: ' + ((Get-NetIPAddress -AddressFamily IPv4 -InterfaceAlias 'Ethernet*' -ErrorAction SilentlyContinue).IPAddress -join ', ')); Write-Host ('Domain: ' + $cs.Domain); if ($env:COMPUTERNAME -ne '%[1]s' -or -not $cs.PartOfDomain -or $cs.Domain -ne '%[2]s') { Write-Host 'ERROR: %[1]s is not joined to %[2]s. Check C:\\setup\\phase2a.log and phase2b.log.'; exit 1 }; Write-Host '=== %[1]s is healthy ==='\""
}
