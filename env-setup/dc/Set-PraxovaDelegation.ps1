<#
.SYNOPSIS
    Delegates all Praxova Agent Framework AD permissions to svc-praxova-tool on OU=PraxovaTest.

.DESCRIPTION
    Grants the minimum required delegated permissions for the Praxova tool server
    service account to operate against users in OU=PraxovaTest. Does NOT add the
    account to any privileged group — least privilege via delegation only.

    Permissions granted:
        - Reset Password           (password reset workflow)
        - Write pwdLastSet         (force password change at next logon)
        - Write lockoutTime        (unlock account)
        - Write Member on groups   (add/remove group membership)
        - Read all user attributes (user lookup / validation)

.PARAMETER ServiceAccount
    SAM account name of the Praxova service account (default: svc-praxova-tool)

.PARAMETER OUPath
    Distinguished name of the OU to delegate against (reference lab example: OU=PraxovaTest,DC=montanifarms,DC=com)

.PARAMETER DomainDN
    Domain distinguished name (reference lab example: DC=montanifarms,DC=com; this is also the default)

.EXAMPLE
    .\Set-PraxovaDelegation.ps1
    .\Set-PraxovaDelegation.ps1 -ServiceAccount svc-praxova-tool -OUPath "OU=PraxovaTest,DC=montanifarms,DC=com"

.NOTES
    Run as Domain Administrator on DC01.
    Safe to run multiple times — duplicate ACEs are ignored by AD.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$ServiceAccount = "svc-praxova-tool",
    [string]$OUPath         = "OU=PraxovaTest,DC=montanifarms,DC=com",
    [string]$DomainDN       = "DC=montanifarms,DC=com"
)

$ErrorActionPreference = "Stop"
Import-Module ActiveDirectory -ErrorAction Stop

# --- Well-known GUIDs (stable across all AD forests) ---
# Extended rights
$GUID_RESET_PASSWORD    = [GUID]"00299570-246d-11d0-a768-00aa006e0529"
# Attribute GUIDs
$GUID_PWD_LAST_SET      = [GUID]"bf967a0a-0de6-11d0-a285-00aa003049e2"
$GUID_LOCKOUT_TIME      = [GUID]"28630ebf-41d5-11d1-a9c1-0000f80367c1"
$GUID_MEMBER            = [GUID]"bf9679c0-0de6-11d0-a285-00aa003049e2"
# Object class GUIDs
$GUID_CLASS_USER        = [GUID]"bf967aba-0de6-11d0-a285-00aa003049e2"
$GUID_CLASS_GROUP       = [GUID]"bf967a9c-0de6-11d0-a285-00aa003049e2"
# Null GUID = applies to all child object types
$GUID_NULL              = [GUID]"00000000-0000-0000-0000-000000000000"

Write-Host ""
Write-Host "==========================================" -ForegroundColor Cyan
Write-Host "  Praxova: Delegate AD Permissions"        -ForegroundColor Cyan
Write-Host "==========================================" -ForegroundColor Cyan
Write-Host "  Service Account : $ServiceAccount"       -ForegroundColor Gray
Write-Host "  Target OU       : $OUPath"               -ForegroundColor Gray
Write-Host ""

# Verify service account exists
$acctObj = Get-ADUser $ServiceAccount -ErrorAction Stop
$SID     = New-Object System.Security.Principal.SecurityIdentifier($acctObj.SID)
Write-Host "  Found: $($acctObj.DistinguishedName)" -ForegroundColor Green

# Verify OU exists
if (-not (Get-ADOrganizationalUnit -Filter "DistinguishedName -eq '$OUPath'" -ErrorAction SilentlyContinue)) {
    Write-Error "Target OU not found: $OUPath"; exit 1
}
Write-Host "  OU verified OK" -ForegroundColor Green
Write-Host ""

$adPath = "AD:\$OUPath"
$acl    = Get-Acl $adPath

# Helper to add an ACE and report it
function Add-DelegationACE {
    param(
        [System.DirectoryServices.ActiveDirectoryAccessRule]$ACE,
        [string]$Description
    )
    $acl.AddAccessRule($ACE)
    Write-Host "  + $Description" -ForegroundColor Green
}

Write-Host "Granting permissions..." -ForegroundColor Cyan
Write-Host ""

# 1. Reset Password (extended right on user objects, inherited)
Add-DelegationACE -Description "Reset Password on User objects" -ACE (
    New-Object System.DirectoryServices.ActiveDirectoryAccessRule(
        $SID, "ExtendedRight", "Allow", $GUID_RESET_PASSWORD,
        "Descendents", $GUID_CLASS_USER
    )
)

# 2. Write pwdLastSet (force password change at next logon)
Add-DelegationACE -Description "Write pwdLastSet on User objects" -ACE (
    New-Object System.DirectoryServices.ActiveDirectoryAccessRule(
        $SID, "WriteProperty", "Allow", $GUID_PWD_LAST_SET,
        "Descendents", $GUID_CLASS_USER
    )
)

# 3. Write lockoutTime (unlock accounts)
Add-DelegationACE -Description "Write lockoutTime on User objects" -ACE (
    New-Object System.DirectoryServices.ActiveDirectoryAccessRule(
        $SID, "WriteProperty", "Allow", $GUID_LOCKOUT_TIME,
        "Descendents", $GUID_CLASS_USER
    )
)

# 4. Read all properties on user objects (for user lookup/validation)
Add-DelegationACE -Description "Read all properties on User objects" -ACE (
    New-Object System.DirectoryServices.ActiveDirectoryAccessRule(
        $SID, "ReadProperty", "Allow", $GUID_NULL,
        "Descendents", $GUID_CLASS_USER
    )
)

# 5. Write Member on Group objects (add/remove group membership)
#    Groups may be in a different OU, so we also apply to the domain root
#    for group objects. First apply to this OU in case groups are here too.
Add-DelegationACE -Description "Write Member on Group objects (this OU)" -ACE (
    New-Object System.DirectoryServices.ActiveDirectoryAccessRule(
        $SID, "WriteProperty", "Allow", $GUID_MEMBER,
        "Descendents", $GUID_CLASS_GROUP
    )
)

# Commit the ACL to the OU
if ($PSCmdlet.ShouldProcess($OUPath, "Set-Acl")) {
    Set-Acl $adPath $acl
    Write-Host ""
    Write-Host "  ACL applied to $OUPath" -ForegroundColor Green
} else {
    Write-Host ""
    Write-Host "  WhatIf: Would apply ACL to $OUPath" -ForegroundColor Yellow
}

# --- Groups OU: Write Member at domain root level ---
# If your security groups are in a separate OU (e.g. OU=Groups), grant
# Write Member there too. Uncomment and adjust as needed:
#
# $GroupsOU = "OU=Groups,$DomainDN"
# if (Get-ADOrganizationalUnit -Filter "DistinguishedName -eq '$GroupsOU'" -ErrorAction SilentlyContinue) {
#     $groupAcl = Get-Acl "AD:\$GroupsOU"
#     $groupAcl.AddAccessRule((New-Object System.DirectoryServices.ActiveDirectoryAccessRule(
#         $SID, "WriteProperty", "Allow", $GUID_MEMBER, "Descendents", $GUID_CLASS_GROUP
#     )))
#     if ($PSCmdlet.ShouldProcess($GroupsOU, "Set-Acl (groups OU)")) {
#         Set-Acl "AD:\$GroupsOU" $groupAcl
#         Write-Host "  Write Member also applied to $GroupsOU" -ForegroundColor Green
#     }
# }

# --- Verify ---
Write-Host ""
Write-Host "Verifying applied ACEs..." -ForegroundColor Cyan
$applied = (Get-Acl $adPath).Access | Where-Object {
    $_.IdentityReference -like "*$ServiceAccount*"
}

if ($applied) {
    Write-Host ""
    $applied | ForEach-Object {
        Write-Host ("  {0,-15} {1,-12} {2}" -f $_.ActiveDirectoryRights, $_.AccessControlType, $_.ObjectType) -ForegroundColor Gray
    }
    Write-Host ""
    Write-Host "  $($applied.Count) ACE(s) found for $ServiceAccount" -ForegroundColor Green
} else {
    Write-Host "  WARNING: No ACEs found for $ServiceAccount — check account name and OU path" -ForegroundColor Red
}

Write-Host ""
Write-Host "==========================================" -ForegroundColor Green
Write-Host "  Done! Delegation complete."              -ForegroundColor Green
Write-Host "==========================================" -ForegroundColor Green
Write-Host ""
Write-Host "  If group membership operations target groups in a different OU," -ForegroundColor Yellow
Write-Host "  uncomment the Groups OU block above and re-run."                  -ForegroundColor Yellow
Write-Host ""
