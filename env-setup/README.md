# Environment Setup Scripts

This directory contains scripts to bootstrap development and test environments.

## Directory Structure

```
env-setup/
├── README.md           # This file
├── servicenow/         # ServiceNow PDI setup
│   ├── setup_pdi.py    # Main setup script
│   └── import/         # Update sets to import
└── dc/                 # Domain Controller setup
    ├── Setup-TestEnvironment.ps1   # Master setup script
    ├── Create-MockUsers.ps1        # Create test users
    ├── Create-MockGroups.ps1       # Create test groups
    └── Create-MockShares.ps1       # Create test file shares
```

## ServiceNow PDI Setup

### Prerequisites

1. Create a ServiceNow Personal Developer Instance (PDI)
   - Go to https://developer.servicenow.com/
   - Sign up / Sign in
   - Request a PDI instance
   - Note your instance URL (e.g., dev12345.service-now.com)

2. Get your admin credentials (shown on PDI page)

### Running Setup

```bash
cd env-setup/servicenow

# Set credentials (or use .env file)
export SERVICENOW_INSTANCE=dev12345
export SERVICENOW_USERNAME=admin
export SERVICENOW_PASSWORD=your_password

# Run setup
python setup_pdi.py
```

### What It Creates

- API user with appropriate roles
- Assignment group for the agent
- Escalation group for humans
- Test incidents for development

### PDI Maintenance

PDI instances are **deleted after 10 days of inactivity**. To prevent this:

1. Log in to the developer portal occasionally
2. Or make a periodic API call against the instance (for example the agent's own ServiceNow polling)

After a PDI is deleted, you'll need to:
1. Request a new PDI
2. Update your instance URL in configuration
3. Re-run the setup script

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

# Or run individual scripts
.\Create-MockUsers.ps1
.\Create-MockGroups.ps1
.\Create-MockShares.ps1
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

**"Authentication failed"**
- Verify credentials
- Check if password has expired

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
