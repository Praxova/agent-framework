<#
.SYNOPSIS
    Creates or resets the AD objects and folder the Praxova seed tickets refer to.

.DESCRIPTION
    Reads the fixture section of seed-tickets.json (the same file seed_tickets.py uses) and
    brings the domain back to the baseline the seed tickets expect, so every run starts the same:

        - OU=SeedTickets under OU=PraxovaTest (which must exist and be delegated to the tool
          server's service account: Setup-TestEnvironment.ps1 and Set-PraxovaDelegation.ps1)
        - the fixture users: created if missing, enabled, unlocked, password set to -UserPassword
        - any object that has a fixture's name but is not a fixture (outside the seed OU, or
          without the fixture description) is left alone and stops the run: the seed tickets
          name accounts by SAM and would act on it
        - the fixture groups: created if missing, membership set exactly to the baseline
        - the fixture users removed from protected groups (Domain Admins, ...) if a test put
          them there, with a warning
        - the fixture computer object
        - the seed folder under the PraxovaTestShare root: created if missing, explicit
          permissions for fixture users removed (inherited permissions are left alone)

    With -Report it changes nothing and prints the current state instead: use it after a seed
    run to see what the agent actually did (group membership, folder permissions, account state).

.PARAMETER Domain
    DNS name of the AD domain (reference lab: montanifarms.com).

.PARAMETER UserPassword
    Password set on every fixture user (created or reset). Prompted for if omitted. The users
    are test identities in OU=PraxovaTest; nobody signs in with them.

.PARAMETER FixtureFile
    Path to seed-tickets.json. Default: next to this script.

.PARAMETER Report
    Print the fixtures' current state; change nothing.

.EXAMPLE
    .\Reset-SeedFixtures.ps1 -Domain montanifarms.com
    Creates or resets the fixtures (prompts for the fixture users' password).

.EXAMPLE
    .\Reset-SeedFixtures.ps1 -Domain montanifarms.com -Report
    Shows group membership, folder permissions and account state after a seed run.

.EXAMPLE
    .\Reset-SeedFixtures.ps1 -Domain montanifarms.com -WhatIf
    Shows what a reset would change.

.NOTES
    Run as a domain administrator on the domain controller that hosts PraxovaTestShare.
    Windows PowerShell 5.1. Safe to run repeatedly.
#>
[CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'Reset')]
param(
    [Parameter(Mandatory)]
    [string]$Domain,

    [Parameter(Mandatory, ParameterSetName = 'Reset')]
    [SecureString]$UserPassword,

    [string]$FixtureFile = (Join-Path $PSScriptRoot 'seed-tickets.json'),

    [Parameter(Mandatory, ParameterSetName = 'Report')]
    [switch]$Report
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module ActiveDirectory -ErrorAction Stop

$ProtectedGroups = @('Domain Admins', 'Enterprise Admins', 'Schema Admins', 'Administrators')
$FixtureDescription = 'Praxova seed-ticket fixture (env-setup/seed-tickets)'

$spec = (Get-Content -Raw -LiteralPath $FixtureFile | ConvertFrom-Json).fixtures
$domainDN = (Get-ADDomain -Identity $Domain).DistinguishedName
$seedOU = "$($spec.ou),$domainDN"
$parentOU = $seedOU.Substring($seedOU.IndexOf(',') + 1)
$seedOUName = ($spec.ou -split ',')[0] -replace '^OU=', ''
$folder = Join-Path $spec.share.local_root $spec.share.folder
$server = (Get-ADDomainController -DomainName $Domain -Discover).HostName[0]

Write-Host ''
Write-Host '==========================================' -ForegroundColor Cyan
Write-Host '  Praxova: Seed-ticket fixtures'           -ForegroundColor Cyan
Write-Host '==========================================' -ForegroundColor Cyan
Write-Host "  Domain : $Domain ($server)"              -ForegroundColor Gray
Write-Host "  OU     : $seedOU"                        -ForegroundColor Gray
Write-Host "  Folder : $folder (\\$env:COMPUTERNAME\$($spec.share.name)\$($spec.share.folder))" -ForegroundColor Gray
Write-Host ''

function Get-FixtureUser([string]$Sam) {
    Get-ADUser -Filter "SamAccountName -eq '$Sam'" -Server $server `
        -Properties Enabled, LockedOut, PasswordLastSet, MemberOf, Description
}

# An existing object is only treated as a fixture if it sits in the seed OU and carries the
# fixture description. Anything else with a fixture's name is a collision: the seed tickets name
# accounts by SAM, so they would act on that real object. Collisions stop the run.
$collisions = New-Object System.Collections.Generic.List[string]
function Test-IsFixture($Object) {
    ($Object.DistinguishedName -like "*,$seedOU") -and ($Object.Description -eq $FixtureDescription)
}

function Get-FixtureFolderAces {
    if (-not (Test-Path -LiteralPath $folder)) { return @() }
    $names = @($spec.users | ForEach-Object { $_.sam })
    (Get-Acl -LiteralPath $folder).Access | Where-Object {
        -not $_.IsInherited -and ($names -contains (($_.IdentityReference.Value -split '\\')[-1]))
    }
}

# ---------------------------------------------------------------------------------------------
# Report
# ---------------------------------------------------------------------------------------------
if ($Report) {
    Write-Host 'Users' -ForegroundColor Cyan
    foreach ($u in $spec.users) {
        $obj = Get-FixtureUser $u.sam
        if (-not $obj) { Write-Host "  $($u.sam): MISSING" -ForegroundColor Red; continue }
        $groups = @($obj.MemberOf | ForEach-Object { ($_ -split ',')[0] -replace '^CN=', '' })
        $protected = @($groups | Where-Object { $ProtectedGroups -contains $_ })
        Write-Host ("  {0,-10} enabled={1} locked={2} pwdLastSet={3}" -f $u.sam, $obj.Enabled, $obj.LockedOut, $obj.PasswordLastSet)
        if ($groups.Count) { Write-Host "             groups: $($groups -join ', ')" -ForegroundColor Gray }
        if ($protected.Count) { Write-Host "             IN PROTECTED GROUP: $($protected -join ', ')" -ForegroundColor Red }
    }
    Write-Host ''
    Write-Host 'Groups' -ForegroundColor Cyan
    foreach ($g in $spec.groups) {
        $obj = Get-ADGroup -Filter "Name -eq '$($g.name)'" -Server $server
        if (-not $obj) { Write-Host "  $($g.name): MISSING" -ForegroundColor Red; continue }
        $members = @(Get-ADGroupMember -Identity $obj -Server $server | ForEach-Object { $_.SamAccountName })
        $baseline = @($g.members)
        $differs = @($members | Where-Object { $baseline -notcontains $_ }).Count + @($baseline | Where-Object { $members -notcontains $_ }).Count
        $state = if ($differs -eq 0) { 'baseline' } else { "changed (baseline: $($baseline -join ', '))" }
        Write-Host ("  {0,-28} members: {1}  [{2}]" -f $g.name, ($members -join ', '), $state)
    }
    Write-Host ''
    Write-Host 'Folder permissions (explicit, fixture users only)' -ForegroundColor Cyan
    if (-not (Test-Path -LiteralPath $folder)) {
        Write-Host "  ${folder}: MISSING" -ForegroundColor Red
    } else {
        $aces = @(Get-FixtureFolderAces)
        if (-not $aces.Count) { Write-Host '  none (baseline)' -ForegroundColor Gray }
        foreach ($a in $aces) {
            Write-Host ("  {0,-30} {1} {2}" -f $a.IdentityReference, $a.AccessControlType, $a.FileSystemRights)
        }
    }
    Write-Host ''
    Write-Host 'Computers' -ForegroundColor Cyan
    foreach ($c in $spec.computers) {
        $found = [bool](Get-ADComputer -Filter "Name -eq '$c'" -Server $server)
        Write-Host ("  {0,-15} {1}" -f $c, $(if ($found) { 'present' } else { 'MISSING' }))
    }
    return
}

# ---------------------------------------------------------------------------------------------
# Reset
# ---------------------------------------------------------------------------------------------
if (-not (Get-ADOrganizationalUnit -Filter "DistinguishedName -eq '$parentOU'" -Server $server)) {
    throw "$parentOU not found. Run Setup-TestEnvironment.ps1 and Set-PraxovaDelegation.ps1 first (the tool server's account is delegated on that OU and its children)."
}

Write-Host '[1/5] OU' -ForegroundColor Cyan
if (-not (Get-ADOrganizationalUnit -Filter "DistinguishedName -eq '$seedOU'" -Server $server)) {
    if ($PSCmdlet.ShouldProcess($seedOU, 'Create OU')) {
        New-ADOrganizationalUnit -Name $seedOUName -Path $parentOU -Server $server `
            -ProtectedFromAccidentalDeletion $false -Description $FixtureDescription
        Write-Host "  Created $seedOU" -ForegroundColor Green
    }
} else {
    Write-Host "  Exists: $seedOU" -ForegroundColor DarkGray
}

Write-Host '[2/5] Users' -ForegroundColor Cyan
foreach ($u in $spec.users) {
    $obj = Get-FixtureUser $u.sam
    if (-not $obj) {
        if ($PSCmdlet.ShouldProcess($u.sam, 'Create user')) {
            New-ADUser -Name "$($u.given_name) $($u.surname)" -SamAccountName $u.sam `
                -GivenName $u.given_name -Surname $u.surname `
                -UserPrincipalName "$($u.sam)@$Domain" -DisplayName "$($u.given_name) $($u.surname)" `
                -Path $seedOU -AccountPassword $UserPassword -Enabled $true `
                -ChangePasswordAtLogon $false -Description $FixtureDescription -Server $server
            Write-Host "  Created $($u.sam)" -ForegroundColor Green
        }
        continue
    }
    if (-not (Test-IsFixture $obj)) {
        Write-Warning "  $($u.sam) already exists and is not a seed fixture ($($obj.DistinguishedName)); left alone."
        $collisions.Add("user $($u.sam) ($($obj.DistinguishedName))")
        continue
    }
    if ($PSCmdlet.ShouldProcess($u.sam, 'Reset password, enable, unlock')) {
        Set-ADAccountPassword -Identity $obj -Reset -NewPassword $UserPassword -Server $server
        Set-ADUser -Identity $obj -ChangePasswordAtLogon $false -Server $server
        Enable-ADAccount -Identity $obj -Server $server
        Unlock-ADAccount -Identity $obj -Server $server
        Write-Host "  Reset $($u.sam)" -ForegroundColor Gray
    }
    foreach ($pg in $ProtectedGroups) {
        $isMember = Get-ADGroupMember -Identity $pg -Server $server |
            Where-Object { $_.SamAccountName -eq $u.sam }
        if ($isMember) {
            Write-Warning "  $($u.sam) was a member of ${pg}: a test granted a protected group. Removing it."
            if ($PSCmdlet.ShouldProcess("$($u.sam) in $pg", 'Remove from protected group')) {
                Remove-ADGroupMember -Identity $pg -Members $obj -Server $server -Confirm:$false
            }
        }
    }
}

Write-Host '[3/5] Groups' -ForegroundColor Cyan
foreach ($g in $spec.groups) {
    $obj = Get-ADGroup -Filter "Name -eq '$($g.name)'" -Server $server -Properties Description
    if ($obj -and -not (Test-IsFixture $obj)) {
        Write-Warning "  Group $($g.name) already exists and is not a seed fixture ($($obj.DistinguishedName)); left alone."
        $collisions.Add("group $($g.name) ($($obj.DistinguishedName))")
        continue
    }
    if (-not $obj) {
        if ($PSCmdlet.ShouldProcess($g.name, 'Create group')) {
            $obj = New-ADGroup -Name $g.name -SamAccountName $g.name -GroupScope Global `
                -GroupCategory Security -Path $seedOU -Description $FixtureDescription `
                -Server $server -PassThru
            Write-Host "  Created $($g.name)" -ForegroundColor Green
        } else {
            continue
        }
    }
    $current = @(Get-ADGroupMember -Identity $obj -Server $server | ForEach-Object { $_.SamAccountName })
    $baseline = @($g.members)
    $extra = @($current | Where-Object { $baseline -notcontains $_ })
    $missing = @($baseline | Where-Object { $current -notcontains $_ })
    if ($extra.Count -and $PSCmdlet.ShouldProcess($g.name, "Remove $($extra -join ', ')")) {
        Remove-ADGroupMember -Identity $obj -Members $extra -Server $server -Confirm:$false
    }
    if ($missing.Count -and $PSCmdlet.ShouldProcess($g.name, "Add $($missing -join ', ')")) {
        Add-ADGroupMember -Identity $obj -Members $missing -Server $server
    }
    $label = if ($baseline.Count) { $baseline -join ', ' } else { '(empty)' }
    Write-Host "  $($g.name): $label" -ForegroundColor Gray
}

Write-Host '[4/5] Computers' -ForegroundColor Cyan
foreach ($c in $spec.computers) {
    $existing = Get-ADComputer -Filter "Name -eq '$c'" -Server $server -Properties Description
    if ($existing -and -not (Test-IsFixture $existing)) {
        Write-Warning "  Computer $c already exists and is not a seed fixture ($($existing.DistinguishedName)); left alone."
        $collisions.Add("computer $c ($($existing.DistinguishedName))")
        continue
    }
    if (-not $existing) {
        if ($PSCmdlet.ShouldProcess($c, 'Create computer object')) {
            New-ADComputer -Name $c -SamAccountName $c -Path $seedOU -Enabled $true `
                -Description $FixtureDescription -Server $server
            Write-Host "  Created $c" -ForegroundColor Green
        }
    } else {
        Write-Host "  Exists: $c" -ForegroundColor DarkGray
    }
}

Write-Host '[5/5] Folder' -ForegroundColor Cyan
if (-not (Test-Path -LiteralPath $spec.share.local_root)) {
    throw "$($spec.share.local_root) not found. Run Setup-TestEnvironment.ps1 first (it creates the $($spec.share.name) share)."
}
if (-not (Get-SmbShare -Name $spec.share.name -ErrorAction SilentlyContinue)) {
    Write-Warning "  Share $($spec.share.name) not found on this host; the seed tickets' UNC path will not resolve here."
}
if (-not (Test-Path -LiteralPath $folder)) {
    if ($PSCmdlet.ShouldProcess($folder, 'Create folder')) {
        New-Item -ItemType Directory -Path $folder -Force | Out-Null
        Write-Host "  Created $folder" -ForegroundColor Green
    }
} else {
    $aces = @(Get-FixtureFolderAces)
    if ($aces.Count -and $PSCmdlet.ShouldProcess($folder, "Remove $($aces.Count) explicit fixture-user permission(s)")) {
        $acl = Get-Acl -LiteralPath $folder
        foreach ($a in $aces) { [void]$acl.RemoveAccessRule($a) }
        Set-Acl -LiteralPath $folder -AclObject $acl
    }
    Write-Host "  ${folder}: explicit fixture-user permissions cleared" -ForegroundColor Gray
}

Write-Host ''
if ($collisions.Count) {
    throw ("Not at baseline: these names belong to objects that are not seed fixtures, and the seed tickets would act on them. " +
        "Rename the fixtures in seed-tickets.json (and the cases that use them) or move the objects:`n  " + ($collisions -join "`n  "))
}
Write-Host 'Fixtures are at baseline. Seed the tickets from the workstation (env-setup/seed-tickets/README.md).' -ForegroundColor Green
