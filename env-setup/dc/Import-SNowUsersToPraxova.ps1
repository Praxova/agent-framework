<#
.SYNOPSIS
    Imports ServiceNow PDI users into Active Directory and regenerates test_users.csv.
.PARAMETER SNowInstance
    ServiceNow instance URL (default: https://dev341394.service-now.com)
.PARAMETER SNowUsername
    ServiceNow admin username (default: admin)
.PARAMETER SNowPassword
    ServiceNow admin password (mandatory SecureString)
.PARAMETER TestPassword
    Password for all created AD accounts (mandatory SecureString, no default)
.PARAMETER OUPath
    Target OU distinguished name. Default: OU=PraxovaTest under the detected AD domain
    (reference lab example: OU=PraxovaTest,DC=montanifarms,DC=com)
.PARAMETER CsvOutputPath
    Where to write test_users.csv. Defaults to script directory.
.PARAMETER Cleanup
    Remove imported AD accounts, then exit.
.EXAMPLE
    $snPw = Read-Host -AsSecureString "ServiceNow password"; $adPw = Read-Host -AsSecureString "AD test password"
    .\Import-SNowUsersToPraxova.ps1 -SNowPassword $snPw -TestPassword $adPw -OUPath "OU=PraxovaTest,DC=montanifarms,DC=com"
    .\Import-SNowUsersToPraxova.ps1 -SNowPassword $snPw -TestPassword $adPw -WhatIf
    .\Import-SNowUsersToPraxova.ps1 -SNowPassword $snPw -TestPassword $adPw -Cleanup
.NOTES
    Fixes: Set-StrictMode removed, sysparm_display_value=true, SAM truncated to 20 chars,
    CSV written to script dir by default.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$SNowInstance  = "https://dev341394.service-now.com",
    [string]$SNowUsername  = "admin",
    [Parameter(Mandatory)]
    [SecureString]$SNowPassword,
    [Parameter(Mandatory)]
    [SecureString]$TestPassword,
    [string]$OUPath        = "",
    [string]$CsvOutputPath = "",
    [switch]$Cleanup
)

# NOTE: Set-StrictMode intentionally omitted — causes VariableIsUndefined on param vars
$ErrorActionPreference = "Stop"

$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Error "Run this script as Administrator."; exit 1
}

Import-Module ActiveDirectory -ErrorAction Stop

if ([string]::IsNullOrEmpty($CsvOutputPath)) {
    $scriptDir     = Split-Path -Parent $MyInvocation.MyCommand.Path
    $CsvOutputPath = Join-Path $scriptDir "test_users.csv"
}

$domain    = Get-ADDomain
$domainDNS = $domain.DNSRoot
if ([string]::IsNullOrEmpty($OUPath)) { $OUPath = "OU=PraxovaTest,$($domain.DistinguishedName)" }

Write-Host ""
Write-Host "==========================================" -ForegroundColor Cyan
Write-Host "  Praxova: Import ServiceNow Users to AD"  -ForegroundColor Cyan
Write-Host "==========================================" -ForegroundColor Cyan
Write-Host "  SN Instance : $SNowInstance"              -ForegroundColor Gray
Write-Host "  AD Domain   : $domainDNS"                 -ForegroundColor Gray
Write-Host "  Target OU   : $OUPath"                    -ForegroundColor Gray
Write-Host "  CSV Output  : $CsvOutputPath"             -ForegroundColor Gray
if ($WhatIfPreference) {
    Write-Host "  Mode        : WHATIF"  -ForegroundColor Yellow
} elseif ($Cleanup) {
    Write-Host "  Mode        : CLEANUP" -ForegroundColor Yellow
} else {
    Write-Host "  Mode        : CREATE"  -ForegroundColor Gray
}
Write-Host ""

# --- Step 1: Fetch ServiceNow users (display_value=true for readable department names) ---
Write-Host "[1/4] Querying ServiceNow..." -ForegroundColor Cyan

$snPlain = [System.Net.NetworkCredential]::new("", $SNowPassword).Password
$cred    = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("${SNowUsername}:$snPlain"))
$headers = @{ "Authorization" = "Basic $cred"; "Accept" = "application/json" }
$query   = "active=true^internal_integration_user=false^guest=false^user_nameISNOTEMPTY"
$fields  = "user_name,first_name,last_name,name,email,department,title"
$uri     = "${SNowInstance}/api/now/table/sys_user?sysparm_query=${query}&sysparm_fields=${fields}&sysparm_limit=200&sysparm_display_value=true"

try {
    $response = Invoke-RestMethod -Uri $uri -Headers $headers -Method Get -ErrorAction Stop
} catch {
    Write-Error "ServiceNow query failed: $_"; exit 1
}

$snowUsers = $response.result | Where-Object {
    $un = $_.user_name
    $un.Length -gt 2 -and
    $un -notmatch "^(admin|guest|itil|employee|helpdesk|maint|glide|mid\.|svc[-_]|system|integration)"
}

Write-Host "  Found $($snowUsers.Count) usable users" -ForegroundColor Green
Write-Host ""

if ($snowUsers.Count -eq 0) { Write-Error "No users returned."; exit 1 }

# --- CLEANUP MODE ---
if ($Cleanup) {
    Write-Host "[CLEANUP] Removing AD accounts matching ServiceNow usernames..." -ForegroundColor Yellow
    $confirm = Read-Host "  Remove up to $($snowUsers.Count) accounts from $OUPath`? (yes/no)"
    if ($confirm -ne "yes") { Write-Host "Cancelled."; exit 0 }
    $removed = 0
    foreach ($u in $snowUsers) {
        $sam = if ($u.user_name.Length -gt 20) { $u.user_name.Substring(0,20) } else { $u.user_name }
        $existing = Get-ADUser -Filter "SamAccountName -eq '$sam'" -SearchBase $OUPath -ErrorAction SilentlyContinue
        if ($existing) {
            if ($PSCmdlet.ShouldProcess($sam, "Remove-ADUser")) {
                Remove-ADUser -Identity $existing -Confirm:$false
                Write-Host "    - Removed: $sam" -ForegroundColor Gray
                $removed++
            }
        }
    }
    Write-Host "  Removed $removed accounts." -ForegroundColor Green
    exit 0
}

# --- Step 2: Verify OU ---
Write-Host "[2/4] Verifying target OU..." -ForegroundColor Cyan
if (-not (Get-ADOrganizationalUnit -Filter "DistinguishedName -eq '$OUPath'" -ErrorAction SilentlyContinue)) {
    Write-Error "Target OU not found: $OUPath"; exit 1
}
Write-Host "  OK: $OUPath" -ForegroundColor Green
Write-Host ""

# --- Helper functions ---
function Resolve-Department([string]$rawDept, [string]$title) {
    if (-not [string]::IsNullOrWhiteSpace($rawDept)) { return $rawDept.Trim() }
    $tl  = $title.ToLower()
    $map = [ordered]@{
        "IT"              = @("administrator","it ","sysadmin","helpdesk","support","network","infrastructure","devops")
        "Engineering"     = @("engineer","developer","programmer","software","hardware","qa ","quality assurance")
        "Finance"         = @("accountant","financial","controller","cfo","treasurer","payroll","accounts")
        "Human Resources" = @("hr ","human resources","recruiter","talent","people ops","workforce")
        "Sales"           = @("sales","account executive","account manager","business development")
        "Marketing"       = @("marketing","brand","content","social media","communications")
        "Operations"      = @("operations","ops","facilities","logistics","supply chain","procurement")
        "Legal"           = @("legal","counsel","attorney","compliance","paralegal")
        "Executive"       = @("ceo","cto","coo","cfo","vp ","vice president","director","chief")
    }
    foreach ($dept in $map.Keys) {
        foreach ($kw in $map[$dept]) { if ($tl -like "*$kw*") { return $dept } }
    }
    return "General"
}
function Resolve-TechLiteracy([string]$dept) {
    if ($dept -in @("IT","Engineering")) { return "high" }; return "medium"
}
function Resolve-CommStyle([string]$dept, [string]$title) {
    if ($title -match "(?i)director|vp |vice president|chief|ceo|cto|coo") { return "terse" }
    switch ($dept) {
        { $_ -in "IT","Engineering","Executive" }      { return "terse" }
        { $_ -in "Finance","Legal","Human Resources" } { return "formal" }
        "Marketing" { return "verbose" }
        "Sales"     { return "angry" }
        default     { return "normal" }
    }
}
function Resolve-CommonIssues([string]$dept) {
    switch ($dept) {
        "IT"              { return "group_access_add|group_access_remove|file_permission" }
        "Engineering"     { return "group_access_add|file_permission|password_reset" }
        "Finance"         { return "password_reset|file_permission" }
        "Marketing"       { return "password_reset|file_permission" }
        "Sales"           { return "password_reset|group_access_add" }
        "Human Resources" { return "password_reset|group_access_add" }
        "Operations"      { return "file_permission|password_reset" }
        "Legal"           { return "file_permission|password_reset" }
        "Executive"       { return "password_reset" }
        default           { return "password_reset" }
    }
}

# --- Step 3: Create AD accounts (SAM capped at 20 chars) ---
Write-Host "[3/4] Creating AD accounts..." -ForegroundColor Cyan

$securePassword = $TestPassword
$created = 0; $skipped = 0; $failed = 0
$csvRows = [System.Collections.Generic.List[PSCustomObject]]::new()

foreach ($u in $snowUsers) {
    $rawUsername = $u.user_name.Trim()
    if ([string]::IsNullOrEmpty($rawUsername)) { continue }

    $username = if ($rawUsername.Length -gt 20) { $rawUsername.Substring(0,20) } else { $rawUsername }
    if ($rawUsername.Length -gt 20) {
        Write-Host "  ! Truncated: '$rawUsername' -> '$username'" -ForegroundColor Yellow
    }

    $firstName = $u.first_name.Trim()
    $lastName  = $u.last_name.Trim()
    if ([string]::IsNullOrEmpty($firstName) -and $u.name -match "^(\S+)\s+(.+)$") {
        $firstName = $Matches[1]; $lastName = $Matches[2]
    }
    if ([string]::IsNullOrEmpty($firstName)) { $firstName = $username }
    if ([string]::IsNullOrEmpty($lastName))  { $lastName  = "User" }

    $displayName = "$firstName $lastName".Trim()
    $title       = if (-not [string]::IsNullOrWhiteSpace($u.title)) { $u.title.Trim() } else { "Staff" }
    $rawDept     = if ($u.department -is [string]) { $u.department } else { "" }
    $dept        = Resolve-Department $rawDept $title
    $email       = if ($u.email -and $u.email -match "@") { $u.email.Trim() } else { "$username@$domainDNS" }
    $emailPrefix = ($email -split "@")[0]

    # CSV stores original username so ServiceNow lookup still matches
    $csvRows.Add([PSCustomObject]@{
        username            = $rawUsername
        first_name          = $firstName
        last_name           = $lastName
        display_name        = $displayName
        department          = $dept
        role                = $title
        email_prefix        = $emailPrefix
        tech_literacy       = Resolve-TechLiteracy $dept
        communication_style = Resolve-CommStyle $dept $title
        manager_username    = ""
        common_issues       = Resolve-CommonIssues $dept
    })

    if (Get-ADUser -Filter "SamAccountName -eq '$username'" -ErrorAction SilentlyContinue) {
        Write-Host "  . Exists:  $username ($displayName)" -ForegroundColor DarkGray
        $skipped++; continue
    }

    if ($PSCmdlet.ShouldProcess("$username ($displayName)", "New-ADUser")) {
        try {
            New-ADUser `
                -Name                  $displayName `
                -SamAccountName        $username `
                -UserPrincipalName     "$username@$domainDNS" `
                -GivenName             $firstName `
                -Surname               $lastName `
                -DisplayName           $displayName `
                -EmailAddress          $email `
                -Department            $dept `
                -Title                 $title `
                -Path                  $OUPath `
                -AccountPassword       $securePassword `
                -Enabled               $true `
                -PasswordNeverExpires  $true `
                -ChangePasswordAtLogon $false `
                -Description           "Praxova test user (imported from ServiceNow PDI)"
            Write-Host "  + Created: $username ($displayName) [$dept]" -ForegroundColor Green
            $created++
        } catch {
            Write-Host "  ! Failed:  $username -- $($_.Exception.Message)" -ForegroundColor Red
            $failed++
        }
    } else {
        Write-Host "  ~ WhatIf:  Would create $username ($displayName) [$dept]" -ForegroundColor Yellow
        $created++
    }
}

Write-Host ""
Write-Host "  Created: $created  |  Skipped: $skipped  |  Failed: $failed" -ForegroundColor Cyan

# --- Step 4: Write CSV ---
Write-Host ""
Write-Host "[4/4] Writing test_users.csv..." -ForegroundColor Cyan

if ($PSCmdlet.ShouldProcess($CsvOutputPath, "Export-Csv")) {
    if (Test-Path $CsvOutputPath) {
        $ts         = Get-Date -Format "yyyyMMdd_HHmmss"
        $backupPath = $CsvOutputPath -replace "\.csv$", "_backup_${ts}.csv"
        Copy-Item $CsvOutputPath $backupPath
        Write-Host "  Backed up to: $(Split-Path -Leaf $backupPath)" -ForegroundColor Gray
    }
    $csvRows | Export-Csv -Path $CsvOutputPath -NoTypeInformation -Encoding UTF8
    Write-Host "  Wrote $($csvRows.Count) rows to: $CsvOutputPath" -ForegroundColor Green
    Write-Host ""
    Write-Host "  Copy to dev machine:" -ForegroundColor Yellow
    Write-Host "    scp Administrator@dc01:$CsvOutputPath" -ForegroundColor White
    Write-Host "        /home/alton/projects/praxova-agent-framework/test_data_generator/data/test_users.csv" -ForegroundColor White
} else {
    Write-Host "  WhatIf: Would write $($csvRows.Count) rows to: $CsvOutputPath" -ForegroundColor Yellow
}

# --- Summary ---
Write-Host ""
Write-Host "==========================================" -ForegroundColor Green
Write-Host "  Done!"                                    -ForegroundColor Green
Write-Host "==========================================" -ForegroundColor Green
Write-Host ""
Write-Host "  SN users fetched    : $($snowUsers.Count)" -ForegroundColor Cyan
Write-Host "  AD accounts created : $created"            -ForegroundColor Cyan
Write-Host "  Already existed     : $skipped"            -ForegroundColor Cyan
Write-Host "  Failed              : $failed"             -ForegroundColor $(if ($failed -gt 0) { "Red" } else { "Cyan" })
Write-Host "  CSV rows written    : $($csvRows.Count)"   -ForegroundColor Cyan
Write-Host ""
Write-Host "  Target OU     : $OUPath"       -ForegroundColor Gray
Write-Host "  Test password : (the value you supplied via -TestPassword)" -ForegroundColor Yellow
Write-Host ""
Write-Host "  Next steps:"                                                                -ForegroundColor Cyan
Write-Host "    1. scp test_users.csv to dev machine (path shown above)"                 -ForegroundColor Gray
Write-Host "    2. Verify svc-praxova-tool delegation covers $OUPath"                    -ForegroundColor Gray
Write-Host "    3. python3 -m test_data_generator info"                                  -ForegroundColor Gray
Write-Host "    4. python3 -m test_data_generator generate --preset smoke_test --snow"   -ForegroundColor Gray
Write-Host ""
