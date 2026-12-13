# Environment Setup Scripts

This directory contains scripts to bootstrap development and test environments.

## Directory Structure

```
env-setup/
├── README.md                          # This file
├── seed-tickets/                      # Fixed ServiceNow test incidents + their AD fixtures
│   ├── README.md                      # How to run a seed test (seed, verify, cleanup)
│   ├── seed-tickets.json              # The cases and the AD fixtures they name
│   ├── seed_tickets.py                # Workstation tool (ServiceNow Table API, read-only portal)
│   └── Reset-SeedFixtures.ps1         # DC: create/reset the fixtures, -Report shows changes
└── dc/                                # Domain Controller setup (Windows PowerShell 5.1)
    ├── Setup-TestEnvironment.ps1      # OU=PraxovaTest, TestUser01-10, PraxovaTest-* groups, PraxovaTestShare
    ├── Set-PraxovaDelegation.ps1      # Delegate the tool server's account on OU=PraxovaTest
    ├── Setup-TestUsersFromCSV.ps1     # Users/groups/shares from test_data_generator/data/*.csv
    ├── Add-TestComputers.ps1          # Test computer objects
    ├── create-demo-shares.ps1         # Demo shares
    ├── create-video-users.ps1         # Demo users
    ├── Fix-svcAccount.ps1             # Service account repair
    └── Import-SNowUsersToPraxova.ps1  # Copy ServiceNow users into AD
```

## ServiceNow

There is no ServiceNow setup script. Set the instance up by hand:

- Create the integration user (identity type Machine, Web service access only, roles `itil` and
  `snc_basic_auth_api_access`) as described in `docs/DEPLOYMENT.md` §5.3. The background script
  there creates it.
- Use an assignment group for the agent. Its exact name goes in the portal (Agents → Edit), or in
  `agent_assignment_group` for docker-bootstrap.

To create test incidents, use the seed tickets: `seed-tickets/README.md`.

### PDI Maintenance

PDI instances are **deleted after 10 days of inactivity**. To prevent this:

1. Log in to the developer portal occasionally
2. Or make a periodic API call against the instance (for example the agent's own ServiceNow polling)

After a PDI is deleted, you'll need to:
1. Request a new PDI
2. Recreate the integration user and the assignment group
3. Update the instance URL and credentials in the portal (or the docker-bootstrap tfvars)

## Domain Controller Setup

### Prerequisites

1. Windows Server with AD DS role installed
2. Administrative access to the domain
3. PowerShell 5.1 or later

### Running Setup

Run PowerShell as Administrator on the Domain Controller:

```powershell
cd env-setup\dc

# Run master setup (creates everything); prompts for the test user password
.\Setup-TestEnvironment.ps1 -TestPassword (Read-Host -AsSecureString "Test user password")

# Then the seed-ticket fixtures (copy env-setup\seed-tickets to the DC first)
.\Reset-SeedFixtures.ps1 -Domain example.com
```

### What It Creates

**Users** (in OU=PraxovaTest,OU=Users):
- TestUser01 through TestUser10
- Password: supplied by you via the mandatory `-TestPassword` parameter (no default)
- Attributes set for testing

**Groups** (in OU=PraxovaTest,OU=Groups):
- PraxovaTest-ReadOnly
- PraxovaTest-Contributors
- PraxovaTest-Managers
- PraxovaTest-VPNUsers

**File Shares**:
- \\DC\PraxovaTestShare (with test folder structure)
- Various NTFS permissions for testing

**Service Account**:
- svc-praxova-agent (for tool server)
- Minimal permissions for testing

### Script parameters (dc/)

Passwords are mandatory `[SecureString]` parameters with no default. Domain values
default to the reference lab (`montanifarms.com`) or are auto-detected from AD; override
them for your own environment. Examples use placeholders only.

```powershell
$pw = Read-Host -AsSecureString "Test password"

# Users from CSV (domain auto-detected via Get-ADDomain)
.\dc\Setup-TestUsersFromCSV.ps1 -TestPassword $pw

# Import ServiceNow users into AD (OU defaults to OU=PraxovaTest under the detected domain)
$snPw = Read-Host -AsSecureString "ServiceNow password"
.\dc\Import-SNowUsersToPraxova.ps1 -SNowPassword $snPw -TestPassword $pw `
    -OUPath "OU=PraxovaTest,DC=example,DC=com"

# Demo users (-Domain default: montanifarms.com; -OU default derived from it)
.\dc\create-video-users.ps1 -DefaultPassword $pw -Domain example.com

# Delegation / service account / computers / shares
.\dc\Set-PraxovaDelegation.ps1 -OUPath "OU=PraxovaTest,DC=example,DC=com" -DomainDN "DC=example,DC=com"
.\dc\Fix-svcAccount.ps1 -Domain example.com
.\dc\Add-TestComputers.ps1 -Domain example.com
.\dc\create-demo-shares.ps1 -NetBIOSDomain EXAMPLE -ShareRoot "C:\Shares"
```

### Cleanup

To remove test data:

```powershell
.\Setup-TestEnvironment.ps1 -Cleanup
```

## Idempotency

All scripts are designed to be **idempotent** - you can run them multiple times safely:

- If objects already exist, they're skipped or updated
- No duplicate creation
- Safe to re-run after PDI reset or DC rebuild

## Troubleshooting

### ServiceNow

**"Instance not found"**
- Check your instance URL
- Ensure PDI hasn't been deleted (check developer portal)

**HTTP 401 "User is not authenticated" with the right password**
- Recent releases restrict Basic auth: the account needs identity type Machine, Web service
  access only and `snc_basic_auth_api_access` (`docs/DEPLOYMENT.md` §5.3)

### Domain Controller

**"Access denied"**
- Run PowerShell as Administrator
- Ensure you have Domain Admin rights

**"OU not found"**
- Scripts create OUs automatically
- Check AD structure if errors persist

## Security Notes

- No script ships a default password; every password is a mandatory `SecureString` parameter
- **Never use these scripts in production**
- Service account has minimal permissions
- All test data is clearly labeled
