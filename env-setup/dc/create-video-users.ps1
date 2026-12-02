# =============================================================================
# create-video-users.ps1
# Creates AD users and groups needed for Video 1 demo scenario
# Run as Administrator on the Domain Controller
# Domain / OU are parameters (reference lab: montanifarms.com).
# Usage: .\create-video-users.ps1 -DefaultPassword (Read-Host -AsSecureString "User password")
# =============================================================================

[CmdletBinding()]
param(
    # Password for all created accounts (no default)
    [Parameter(Mandatory)]
    [SecureString]$DefaultPassword,
    # DNS domain name (reference lab: montanifarms.com)
    [string]$Domain = "montanifarms.com",
    # Target OU DN (default: OU=PraxovaTest under $Domain, e.g. OU=PraxovaTest,DC=montanifarms,DC=com)
    [string]$OU = ""
)

if ([string]::IsNullOrEmpty($OU)) {
    $OU = "OU=PraxovaTest," + (($Domain -split "\." | ForEach-Object { "DC=$_" }) -join ",")
}

Write-Host "`n=== Step 1: Create Users ===" -ForegroundColor Cyan

# Mike Rodriguez — Sales Manager (the approver)
# Create him first so twilson's -Manager reference resolves
if (-not (Get-ADUser -Filter {SamAccountName -eq "mrodriguez"} -ErrorAction SilentlyContinue)) {
    New-ADUser `
        -Name "Mike Rodriguez" `
        -GivenName "Mike" `
        -Surname "Rodriguez" `
        -SamAccountName "mrodriguez" `
        -UserPrincipalName "mrodriguez@$Domain" `
        -Department "Sales" `
        -Title "Regional Sales Manager" `
        -Path $OU `
        -AccountPassword $DefaultPassword `
        -Enabled $true `
        -PasswordNeverExpires $true
    Write-Host "  [+] Created mrodriguez (Mike Rodriguez)" -ForegroundColor Green
} else {
    Write-Host "  [~] mrodriguez already exists, skipping" -ForegroundColor Yellow
}

# Tom Wilson — Sales Account Executive (the frustrated user)
# Created after mrodriguez so manager DN resolves correctly
if (-not (Get-ADUser -Filter {SamAccountName -eq "twilson"} -ErrorAction SilentlyContinue)) {
    $Manager = Get-ADUser -Filter {SamAccountName -eq "mrodriguez"}
    New-ADUser `
        -Name "Tom Wilson" `
        -GivenName "Tom" `
        -Surname "Wilson" `
        -SamAccountName "twilson" `
        -UserPrincipalName "twilson@$Domain" `
        -Department "Sales" `
        -Title "Account Executive" `
        -Manager $Manager `
        -Path $OU `
        -AccountPassword $DefaultPassword `
        -Enabled $true `
        -PasswordNeverExpires $true
    Write-Host "  [+] Created twilson (Tom Wilson, manager: mrodriguez)" -ForegroundColor Green
} else {
    Write-Host "  [~] twilson already exists, skipping" -ForegroundColor Yellow
}

Write-Host "`n=== Step 2: Create AD Groups ===" -ForegroundColor Cyan

# Sales-Team — twilson starts in this group (his home turf)
if (-not (Get-ADGroup -Filter {Name -eq "Sales-Team"} -ErrorAction SilentlyContinue)) {
    New-ADGroup `
        -Name "Sales-Team" `
        -GroupScope Global `
        -GroupCategory Security `
        -Path $OU `
        -Description "Sales department shared resources"
    Write-Host "  [+] Created Sales-Team group" -ForegroundColor Green
} else {
    Write-Host "  [~] Sales-Team already exists, skipping" -ForegroundColor Yellow
}

# Marketing-Team — twilson does NOT start here (this is what he's requesting)
if (-not (Get-ADGroup -Filter {Name -eq "Marketing-Team"} -ErrorAction SilentlyContinue)) {
    New-ADGroup `
        -Name "Marketing-Team" `
        -GroupScope Global `
        -GroupCategory Security `
        -Path $OU `
        -Description "Marketing department shared resources"
    Write-Host "  [+] Created Marketing-Team group" -ForegroundColor Green
} else {
    Write-Host "  [~] Marketing-Team already exists, skipping" -ForegroundColor Yellow
}

Write-Host "`n=== Step 3: Assign Group Memberships ===" -ForegroundColor Cyan

# twilson belongs to Sales-Team — but NOT Marketing-Team (that's the whole point)
Add-ADGroupMember -Identity "Sales-Team" -Members "twilson" -ErrorAction SilentlyContinue
Write-Host "  [+] Added twilson to Sales-Team" -ForegroundColor Green

# Explicitly confirm twilson is NOT in Marketing-Team
$inMarketing = Get-ADGroupMember -Identity "Marketing-Team" -ErrorAction SilentlyContinue | 
    Where-Object { $_.SamAccountName -eq "twilson" }
if ($inMarketing) {
    Write-Host "  [!] WARNING: twilson is already in Marketing-Team - remove before demo!" -ForegroundColor Red
} else {
    Write-Host "  [OK] Confirmed: twilson is NOT in Marketing-Team (correct for demo)" -ForegroundColor Green
}

Write-Host "`n=== Step 4: Verify Setup ===" -ForegroundColor Cyan

Write-Host "`n--- twilson ---" -ForegroundColor White
Get-ADUser twilson -Properties Department, Title, Manager, MemberOf | ForEach-Object {
    Write-Host "  Name:       $($_.Name)"
    Write-Host "  Department: $($_.Department)"
    Write-Host "  Title:      $($_.Title)"
    Write-Host "  Manager:    $((Get-ADUser $_.Manager).Name)"
    Write-Host "  Groups:     $(($_.MemberOf | ForEach-Object { (Get-ADGroup $_).Name }) -join ', ')"
}

Write-Host "`n--- mrodriguez ---" -ForegroundColor White
Get-ADUser mrodriguez -Properties Department, Title | ForEach-Object {
    Write-Host "  Name:       $($_.Name)"
    Write-Host "  Department: $($_.Department)"
    Write-Host "  Title:      $($_.Title)"
}

Write-Host "`n--- Marketing-Team members ---" -ForegroundColor White
$members = Get-ADGroupMember -Identity "Marketing-Team" -ErrorAction SilentlyContinue
if ($members) {
    $members | ForEach-Object { Write-Host "  $($_.Name) ($($_.SamAccountName))" }
} else {
    Write-Host "  (empty - correct for demo)" -ForegroundColor Green
}

Write-Host "`n=== Setup complete. Ready for demo. ===`n" -ForegroundColor Cyan

# =============================================================================
# DEMO RESET SCRIPT — run this between takes to restore clean state
# =============================================================================
# To remove twilson from Marketing-Team after a take:
#   Remove-ADGroupMember -Identity "Marketing-Team" -Members "twilson" -Confirm:$false
#   Write-Host "Reset: twilson removed from Marketing-Team"
#
# To verify clean state before next take:
#   Get-ADGroupMember -Identity "Marketing-Team" | Select-Object Name, SamAccountName
# =============================================================================
