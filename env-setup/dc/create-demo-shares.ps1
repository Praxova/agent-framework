# =============================================================================
# create-demo-shares.ps1
# Creates a realistic-looking department file share structure for demo video
# Run as Administrator on the file server / DC
# Target: \\10.0.0.200\shares  (adjust $ShareRoot if different)
# =============================================================================

param(
    [string]$ShareRoot = "C:\Shares",
    # NetBIOS domain name used in NTFS ACLs (reference lab: montanifarms)
    [string]$NetBIOSDomain = "montanifarms"
)

# =============================================================================
# Helper - create an empty file with a realistic modified date
# =============================================================================
function New-DemoFile {
    param(
        [string]$Path,
        [string]$Name,
        [int]$DaysAgo = 0
    )
    $full = Join-Path $Path $Name
    New-Item -ItemType File -Path $full -Force | Out-Null
    $date = (Get-Date).AddDays(-$DaysAgo)
    (Get-Item $full).LastWriteTime = $date
}

Write-Host "`n=== Creating share root ===" -ForegroundColor Cyan
New-Item -ItemType Directory -Path $ShareRoot -Force | Out-Null

# =============================================================================
# SALES (twilson has access here - his home turf)
# =============================================================================
Write-Host "`n=== Sales ===" -ForegroundColor Cyan
$sales = "$ShareRoot\Sales"
$dirs = @(
    "$sales\Accounts",
    "$sales\Contracts",
    "$sales\Forecasts\2024",
    "$sales\Forecasts\2025",
    "$sales\Presentations",
    "$sales\Price Lists",
    "$sales\Proposals\Active",
    "$sales\Proposals\Archive",
    "$sales\Reports\Monthly",
    "$sales\Reports\Quarterly",
    "$sales\Territory Maps"
)
$dirs | ForEach-Object { New-Item -ItemType Directory -Path $_ -Force | Out-Null }

# Accounts
New-DemoFile "$sales\Accounts" "Acme Corp - Account Profile.docx" 3
New-DemoFile "$sales\Accounts" "Henderson Industries - Account Profile.docx" 8
New-DemoFile "$sales\Accounts" "Northgate Partners - Account Profile.docx" 14
New-DemoFile "$sales\Accounts" "Pinnacle Health - Account Profile.docx" 21
New-DemoFile "$sales\Accounts" "Westbrook Financial - Account Profile.docx" 30
New-DemoFile "$sales\Accounts" "Key Accounts Summary Q1 2025.xlsx" 5

# Contracts
New-DemoFile "$sales\Contracts" "Acme Corp - MSA 2024.pdf" 45
New-DemoFile "$sales\Contracts" "Henderson Industries - SOW v3.pdf" 12
New-DemoFile "$sales\Contracts" "Northgate - Renewal Draft.docx" 2
New-DemoFile "$sales\Contracts" "Contract Template - Standard.docx" 90
New-DemoFile "$sales\Contracts" "NDA Template.docx" 120

# Forecasts
New-DemoFile "$sales\Forecasts\2024" "Q1 2024 Forecast Final.xlsx" 270
New-DemoFile "$sales\Forecasts\2024" "Q2 2024 Forecast Final.xlsx" 180
New-DemoFile "$sales\Forecasts\2024" "Q3 2024 Forecast Final.xlsx" 90
New-DemoFile "$sales\Forecasts\2024" "Q4 2024 Forecast Final.xlsx" 30
New-DemoFile "$sales\Forecasts\2025" "Q1 2025 Forecast v2.xlsx" 7
New-DemoFile "$sales\Forecasts\2025" "Q2 2025 Forecast Draft.xlsx" 1

# Proposals
New-DemoFile "$sales\Proposals\Active" "Henderson - Phase 2 Proposal v1.docx" 4
New-DemoFile "$sales\Proposals\Active" "Pinnacle Health - Enterprise Proposal.docx" 2
New-DemoFile "$sales\Proposals\Active" "Westbrook - Renewal Proposal.docx" 6
New-DemoFile "$sales\Proposals\Archive" "Acme Corp - Initial Proposal 2023.docx" 200
New-DemoFile "$sales\Proposals\Archive" "Northgate - Lost Deal 2024.docx" 95

# Reports
New-DemoFile "$sales\Reports\Monthly" "Sales Report Feb 2025.xlsx" 14
New-DemoFile "$sales\Reports\Monthly" "Sales Report Jan 2025.xlsx" 45
New-DemoFile "$sales\Reports\Monthly" "Sales Report Dec 2024.xlsx" 75
New-DemoFile "$sales\Reports\Quarterly" "Q4 2024 Sales Review.pptx" 30
New-DemoFile "$sales\Reports\Quarterly" "Q3 2024 Sales Review.pptx" 90

# Presentations
New-DemoFile "$sales\Presentations" "Praxova Product Overview 2025.pptx" 5
New-DemoFile "$sales\Presentations" "Enterprise Demo Deck.pptx" 18
New-DemoFile "$sales\Presentations" "Competitive Analysis Q1 2025.pptx" 22

Write-Host "  [+] Sales share created" -ForegroundColor Green

# =============================================================================
# MARKETING (twilson does NOT have access - this is the money shot)
# =============================================================================
Write-Host "`n=== Marketing ===" -ForegroundColor Cyan
$mkt = "$ShareRoot\Marketing"
$dirs = @(
    "$mkt\Brand Assets\Logos",
    "$mkt\Brand Assets\Templates",
    "$mkt\Campaigns\Henderson Project",
    "$mkt\Campaigns\Q1 2025 Launch",
    "$mkt\Campaigns\Archive",
    "$mkt\Content\Blog Posts",
    "$mkt\Content\Case Studies",
    "$mkt\Content\Whitepapers",
    "$mkt\Events\Trade Shows",
    "$mkt\Events\Webinars",
    "$mkt\Market Research",
    "$mkt\Social Media\Scheduled",
    "$mkt\Social Media\Published",
    "$mkt\Website\Copy",
    "$mkt\Website\Images"
)
$dirs | ForEach-Object { New-Item -ItemType Directory -Path $_ -Force | Out-Null }

# Brand Assets
New-DemoFile "$mkt\Brand Assets\Logos" "Praxova Logo - Full Color.png" 180
New-DemoFile "$mkt\Brand Assets\Logos" "Praxova Logo - White.png" 180
New-DemoFile "$mkt\Brand Assets\Logos" "Praxova Logo - Dark.png" 180
New-DemoFile "$mkt\Brand Assets\Logos" "Praxova Icon Only.png" 180
New-DemoFile "$mkt\Brand Assets\Templates" "Email Template - Announcement.html" 60
New-DemoFile "$mkt\Brand Assets\Templates" "Email Template - Newsletter.html" 60
New-DemoFile "$mkt\Brand Assets\Templates" "Slide Deck Master 2025.pptx" 45
New-DemoFile "$mkt\Brand Assets\Templates" "Brand Guidelines 2025.pdf" 90
New-DemoFile "$mkt\Brand Assets\Templates" "One-Pager Template.docx" 30

# Henderson Project campaign - this is the one twilson needs for his deadline
New-DemoFile "$mkt\Campaigns\Henderson Project" "Henderson - Campaign Brief.docx" 10
New-DemoFile "$mkt\Campaigns\Henderson Project" "Henderson - Creative Assets v2.pptx" 5
New-DemoFile "$mkt\Campaigns\Henderson Project" "Henderson - Copy Deck Final.docx" 3
New-DemoFile "$mkt\Campaigns\Henderson Project" "Henderson - Email Sequence Draft.docx" 2
New-DemoFile "$mkt\Campaigns\Henderson Project" "Henderson - Landing Page Copy.docx" 2
New-DemoFile "$mkt\Campaigns\Henderson Project" "Henderson - Launch Checklist.xlsx" 1
New-DemoFile "$mkt\Campaigns\Henderson Project" "Henderson - Budget Tracker.xlsx" 4
New-DemoFile "$mkt\Campaigns\Henderson Project" "Henderson - ROI Projections.xlsx" 6
New-DemoFile "$mkt\Campaigns\Henderson Project" "Henderson - Partner Brief.pdf" 8
New-DemoFile "$mkt\Campaigns\Henderson Project" "REVIEW NEEDED - Henderson Deck v3.pptx" 1

Write-Host "  [+] Marketing - Henderson Project (the restricted folder) created" -ForegroundColor Green

# More Marketing content
New-DemoFile "$mkt\Campaigns\Q1 2025 Launch" "Launch Plan v4.docx" 20
New-DemoFile "$mkt\Campaigns\Q1 2025 Launch" "Press Release Draft.docx" 15
New-DemoFile "$mkt\Campaigns\Q1 2025 Launch" "Launch Email Sequence.docx" 12
New-DemoFile "$mkt\Campaigns\Q1 2025 Launch" "Social Media Calendar.xlsx" 10
New-DemoFile "$mkt\Campaigns\Q1 2025 Launch" "Ad Creative Brief.docx" 18
New-DemoFile "$mkt\Content\Blog Posts" "AI in IT Helpdesk - Draft.docx" 3
New-DemoFile "$mkt\Content\Blog Posts" "5 Ways to Reduce L1 Tickets.docx" 9
New-DemoFile "$mkt\Content\Blog Posts" "Open Source AI Agents Explained.docx" 14
New-DemoFile "$mkt\Content\Case Studies" "Case Study - Acme Corp.docx" 30
New-DemoFile "$mkt\Content\Case Studies" "Case Study Template.docx" 60
New-DemoFile "$mkt\Content\Whitepapers" "IT Automation Whitepaper v2.docx" 21
New-DemoFile "$mkt\Content\Whitepapers" "AI Security Architecture Guide.pdf" 45
New-DemoFile "$mkt\Market Research" "IT Helpdesk Market Analysis 2025.pdf" 30
New-DemoFile "$mkt\Market Research" "Competitor Landscape Q1 2025.xlsx" 14
New-DemoFile "$mkt\Market Research" "Buyer Persona Research.docx" 60
New-DemoFile "$mkt\Social Media\Scheduled" "March Posts - Scheduled.xlsx" 2
New-DemoFile "$mkt\Social Media\Published" "Feb Posts - Published.xlsx" 14
New-DemoFile "$mkt\Website\Copy" "Homepage Copy v3.docx" 7
New-DemoFile "$mkt\Website\Copy" "Product Page - Praxova agent.docx" 5
New-DemoFile "$mkt\Website\Copy" "Pricing Page Copy.docx" 12

Write-Host "  [+] Marketing share fully created" -ForegroundColor Green

# =============================================================================
# FINANCE, HR, IT - supporting departments (add credibility to the share structure)
# =============================================================================
Write-Host "`n=== Finance, HR, IT ===" -ForegroundColor Cyan

# Finance
$fin = "$ShareRoot\Finance"
$dirs = @("$fin\Budgets\2024","$fin\Budgets\2025","$fin\Invoices","$fin\Reports\Monthly","$fin\Reports\Annual","$fin\Audits")
$dirs | ForEach-Object { New-Item -ItemType Directory -Path $_ -Force | Out-Null }
New-DemoFile "$fin\Budgets\2025" "2025 Annual Budget v3.xlsx" 14
New-DemoFile "$fin\Budgets\2025" "Dept Budget Allocations Q1.xlsx" 7
New-DemoFile "$fin\Budgets\2024" "2024 Annual Budget Final.xlsx" 90
New-DemoFile "$fin\Reports\Monthly" "February 2025 P&L.xlsx" 14
New-DemoFile "$fin\Reports\Monthly" "January 2025 P&L.xlsx" 45
New-DemoFile "$fin\Reports\Annual" "FY2024 Annual Report.pdf" 60
New-DemoFile "$fin\Invoices" "INV-2025-0234.pdf" 2
New-DemoFile "$fin\Invoices" "INV-2025-0233.pdf" 5
New-DemoFile "$fin\Audits" "SOC2 Audit Prep 2024.docx" 45

# HR
$hr = "$ShareRoot\HR"
$dirs = @("$hr\Policies","$hr\Benefits","$hr\Onboarding","$hr\Training","$hr\Performance")
$dirs | ForEach-Object { New-Item -ItemType Directory -Path $_ -Force | Out-Null }
New-DemoFile "$hr\Policies" "Employee Handbook 2025.pdf" 30
New-DemoFile "$hr\Policies" "Remote Work Policy.docx" 45
New-DemoFile "$hr\Policies" "IT Acceptable Use Policy.docx" 90
New-DemoFile "$hr\Benefits" "Benefits Guide 2025.pdf" 60
New-DemoFile "$hr\Onboarding" "New Hire Checklist.docx" 14
New-DemoFile "$hr\Onboarding" "IT Setup Guide.docx" 14
New-DemoFile "$hr\Training" "Security Awareness Training.pptx" 30

# IT
$it = "$ShareRoot\IT"
$dirs = @("$it\Runbooks","$it\Asset Inventory","$it\Vendor Contracts","$it\Network Diagrams","$it\Change Log")
$dirs | ForEach-Object { New-Item -ItemType Directory -Path $_ -Force | Out-Null }
New-DemoFile "$it\Runbooks" "AD Password Reset Procedure.docx" 30
New-DemoFile "$it\Runbooks" "New User Onboarding Runbook.docx" 14
New-DemoFile "$it\Runbooks" "VPN Setup Guide.docx" 60
New-DemoFile "$it\Asset Inventory" "Hardware Inventory Q1 2025.xlsx" 7
New-DemoFile "$it\Asset Inventory" "Software License Tracker.xlsx" 14
New-DemoFile "$it\Network Diagrams" "Network Topology 2025.pdf" 45
New-DemoFile "$it\Change Log" "Change Log March 2025.xlsx" 1

Write-Host "  [+] Finance, HR, IT shares created" -ForegroundColor Green

# =============================================================================
# Set NTFS permissions - twilson can see Sales, NOT Marketing
# =============================================================================
Write-Host "`n=== Setting NTFS Permissions ===" -ForegroundColor Cyan

# Disable inheritance on Marketing and set explicit permissions
# This ensures twilson gets Access Denied when browsing to it
$mktAcl = Get-Acl "$ShareRoot\Marketing"
$mktAcl.SetAccessRuleProtection($true, $false)  # disable inheritance, remove inherited

# Grant Marketing-Team read access
$mktRule = New-Object System.Security.AccessControl.FileSystemAccessRule(
    "$NetBIOSDomain\Marketing-Team", "ReadAndExecute", "ContainerInherit,ObjectInherit", "None", "Allow"
)
$mktAcl.AddAccessRule($mktRule)

# Grant Administrators full control
$adminRule = New-Object System.Security.AccessControl.FileSystemAccessRule(
    "BUILTIN\Administrators", "FullControl", "ContainerInherit,ObjectInherit", "None", "Allow"
)
$mktAcl.AddAccessRule($adminRule)
Set-Acl "$ShareRoot\Marketing" $mktAcl

Write-Host "  [+] Marketing folder restricted to Marketing-Team only" -ForegroundColor Green

# Verify twilson cannot be resolved in Marketing-Team
$twilsonInMarketing = Get-ADGroupMember "Marketing-Team" -ErrorAction SilentlyContinue |
    Where-Object { $_.SamAccountName -eq "twilson" }
if ($twilsonInMarketing) {
    Write-Host "  [!] WARNING: twilson is in Marketing-Team - demo will not show Access Denied!" -ForegroundColor Red
} else {
    Write-Host "  [OK] Confirmed: twilson is NOT in Marketing-Team - Access Denied will show correctly" -ForegroundColor Green
}

# =============================================================================
# Summary
# =============================================================================
Write-Host "`n=== Share Structure Created ===" -ForegroundColor Cyan
Write-Host "  Root: $ShareRoot" -ForegroundColor White
Get-ChildItem $ShareRoot -Directory | ForEach-Object {
    $count = (Get-ChildItem $_.FullName -Recurse -File).Count
    Write-Host "  [$($_.Name)] - $count files" -ForegroundColor White
}

Write-Host "`n=== Done. Map \\10.0.0.200\shares as twilson to demo Beat 1. ===`n" -ForegroundColor Cyan

# =============================================================================
# RESET between takes - remove twilson from Marketing-Team
# =============================================================================
# Remove-ADGroupMember -Identity "Marketing-Team" -Members "twilson" -Confirm:$false
