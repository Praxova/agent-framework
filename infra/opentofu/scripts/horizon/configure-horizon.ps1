# ============================================================================
# configure-horizon.ps1 — Horizon Connection Server Initial Configuration
# ============================================================================
# Automates first-time Horizon setup via the REST API:
#   1. Authenticate to Connection Server
#   2. Get AD domain information (SID)
#   3. Validate and accept vCenter certificate
#   4. Register vCenter with Horizon
#   5. Create Instant Clone domain administrator
#   6. Verify the configuration
#
# Prerequisites:
#   - Horizon Connection Server installed and domain-joined
#   - vCenter Server deployed and managing at least one ESXi host
#   - AD service account for Instant Clone operations (or use Administrator)
#   - PowerShell 5.1+ (runs on the Connection Server or any Windows machine)
#
# Usage:
#   .\configure-horizon.ps1
#   .\configure-horizon.ps1 -ConnectionServer "horizon-cs01.montanifarms.com"
#
# This script is a client deliverable — designed to be adapted for any
# Horizon deployment. All environment-specific values are parameterized.
# ============================================================================

[CmdletBinding()]
param(
    # --- Connection Server ---
    [string]$ConnectionServer = "10.0.0.204",

    # --- Horizon Admin Credentials ---
    [string]$HorizonDomain   = "MONTANIFARMS",
    [string]$HorizonUser     = "Administrator",
    [Parameter(Mandatory)][string]$HorizonPassword,

    # --- vCenter Server ---
    [string]$VCenterServer   = "vcsa01.montanifarms.com",
    [string]$VCenterUser     = "administrator@vsphere.local",
    [Parameter(Mandatory)][string]$VCenterPassword,
    [int]$VCenterPort        = 443,

    # --- Instant Clone Domain Admin ---
    [string]$ICAdminUser     = "Administrator",
    [Parameter(Mandatory)][string]$ICAdminPassword,

    # --- Options ---
    [switch]$SkipVCenter,
    [switch]$SkipICAdmin
)

$ErrorActionPreference = "Stop"
$BaseUrl = "https://${ConnectionServer}/rest"

# Bypass SSL certificate validation (lab environments with self-signed certs)
Add-Type @"
using System.Net;
using System.Security.Cryptography.X509Certificates;
public class TrustAllCertsPolicy : ICertificatePolicy {
    public bool CheckValidationResult(ServicePoint sp, X509Certificate cert,
        WebRequest req, int problem) { return true; }
}
"@
[System.Net.ServicePointManager]::CertificatePolicy = New-Object TrustAllCertsPolicy
[System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12

# ============================================================================
# Helper Functions
# ============================================================================

function Invoke-HorizonApi {
    param(
        [string]$Method,
        [string]$Endpoint,
        [object]$Body,
        [string]$Token
    )

    $headers = @{ "Content-Type" = "application/json" }
    if ($Token) { $headers["Authorization"] = "Bearer $Token" }

    $params = @{
        Method  = $Method
        Uri     = "${BaseUrl}${Endpoint}"
        Headers = $headers
    }
    if ($Body) { $params.Body = ($Body | ConvertTo-Json -Depth 10) }

    try {
        $response = Invoke-RestMethod @params
        return $response
    } catch {
        $status = $_.Exception.Response.StatusCode.value__
        $detail = $_.ErrorDetails.Message
        # Try to get the response body for more detail
        try {
            $stream = $_.Exception.Response.GetResponseStream()
            $reader = New-Object System.IO.StreamReader($stream)
            $responseBody = $reader.ReadToEnd()
            Write-Host "  API Error: $status" -ForegroundColor Red
            Write-Host "  Response:  $responseBody" -ForegroundColor Red
        } catch {
            Write-Host "  API Error: $status - $detail" -ForegroundColor Red
        }
        throw
    }
}

# ============================================================================
# Step 1: Authenticate
# ============================================================================
Write-Host "`n=== Step 1: Authenticating to Horizon ===" -ForegroundColor Cyan
Write-Host "  Server: $ConnectionServer"
Write-Host "  Domain: $HorizonDomain"
Write-Host "  User:   $HorizonUser"

$loginBody = @{
    domain   = $HorizonDomain
    username = $HorizonUser
    password = @($HorizonPassword)
}

# Debug: show what we're sending
# Try plain string password first — some Horizon versions reject the array format
# despite the spec defining it as string[]
$loginJson = @"
{"domain":"$HorizonDomain","username":"$HorizonUser","password":"$HorizonPassword"}
"@
Write-Host "  Debug - URL: ${BaseUrl}/login" -ForegroundColor Gray
Write-Host "  Debug - Body: $loginJson" -ForegroundColor Gray

# Login uses raw JSON to avoid PS 5.1 array serialization issues
$headers = @{ "Content-Type" = "application/json" }
try {
    $tokens = Invoke-RestMethod -Method POST -Uri "${BaseUrl}/login" -Headers $headers -Body $loginJson
} catch {
    $status = $_.Exception.Response.StatusCode.value__
    try {
        $stream = $_.Exception.Response.GetResponseStream()
        $reader = New-Object System.IO.StreamReader($stream)
        $responseBody = $reader.ReadToEnd()
        Write-Host "  API Error: $status" -ForegroundColor Red
        Write-Host "  Response:  $responseBody" -ForegroundColor Red
    } catch {
        Write-Host "  API Error: $status" -ForegroundColor Red
    }
    throw
}
$accessToken  = $tokens.access_token
$refreshToken = $tokens.refresh_token
Write-Host "  Authentication successful." -ForegroundColor Green


# ============================================================================
# Step 2: Get AD Domain Information
# ============================================================================
Write-Host "`n=== Step 2: Getting AD Domain Info ===" -ForegroundColor Cyan

$domains = Invoke-HorizonApi -Method GET -Endpoint "/external/v1/ad-domains" -Token $accessToken
$domain  = $domains | Where-Object { $_.netbios_name -eq $HorizonDomain }

if (-not $domain) {
    Write-Host "  ERROR: Domain '$HorizonDomain' not found." -ForegroundColor Red
    Write-Host "  Available domains:" -ForegroundColor Yellow
    $domains | ForEach-Object { Write-Host "    - $($_.netbios_name) ($($_.dns_name))" }
    throw "Domain not found"
}

$domainSid = $domain.id
Write-Host "  Domain: $($domain.netbios_name) ($($domain.dns_name))" -ForegroundColor Green
Write-Host "  SID:    $domainSid"

# ============================================================================
# Step 3: Check if vCenter is already registered
# ============================================================================
if (-not $SkipVCenter) {
    Write-Host "`n=== Step 3: Checking vCenter Registration ===" -ForegroundColor Cyan

    $existingVCs = Invoke-HorizonApi -Method GET -Endpoint "/config/v5/virtual-centers" -Token $accessToken
    $existingVC  = $existingVCs | Where-Object { $_.server_name -eq $VCenterServer }

    if ($existingVC) {
        Write-Host "  vCenter '$VCenterServer' is already registered. Skipping." -ForegroundColor Yellow
    } else {
        # --- Step 3a: Validate vCenter certificate ---
        Write-Host "  Validating vCenter certificate for $VCenterServer..."

        $certValidateBody = @{
            server_name = $VCenterServer
            port        = $VCenterPort
            username    = $VCenterUser
            password    = $VCenterPassword
        }

        $certInfo = Invoke-HorizonApi -Method POST `
            -Endpoint "/config/v1/virtual-centers/action/validate-certificate" `
            -Body $certValidateBody -Token $accessToken

        Write-Host "  Certificate valid: $($certInfo.valid)"
        Write-Host "  Thumbprint:        $($certInfo.ssl_cert_thumbprint)"

        if (-not $certInfo.valid) {
            Write-Host "  Certificate invalid reasons: $($certInfo.invalid_reasons -join ', ')" -ForegroundColor Yellow
            Write-Host "  Accepting with override (lab environment)..." -ForegroundColor Yellow
        }

        # --- Step 3b: Register vCenter with Horizon ---
        Write-Host "  Registering vCenter '$VCenterServer' with Horizon..."

        # Build the body as a hashtable — use the raw certificate from the
        # validate response. ConvertTo-Json -Depth 10 handles the nested
        # object and preserves the PEM content correctly when it's already
        # a string from the API response (not interpolated into a here-string).
        $vcCreateBody = @{
            server_name     = $VCenterServer
            user_name       = $VCenterUser
            password        = $VCenterPassword
            port            = $VCenterPort
            display_name    = $VCenterServer
            description     = "Lab vCenter"
            deployment_type = "GENERAL"
            certificate_override = @{
                certificate = $certInfo.certificate
                type        = "PEM"
            }
        }

        # Use ConvertTo-Json with -Depth to preserve nested objects,
        # but -Compress to avoid pretty-print newline issues
        $vcJson = $vcCreateBody | ConvertTo-Json -Depth 10 -Compress
        
        Write-Host "  Debug - JSON length: $($vcJson.Length) chars" -ForegroundColor Gray

        $headers = @{
            "Content-Type"  = "application/json"
            "Authorization" = "Bearer $accessToken"
        }
        try {
            $result = Invoke-RestMethod -Method POST -Uri "${BaseUrl}/config/v3/virtual-centers" `
                -Headers $headers -Body ([System.Text.Encoding]::UTF8.GetBytes($vcJson))
            Write-Host "  vCenter registered successfully." -ForegroundColor Green
        } catch {
            $status = $_.Exception.Response.StatusCode.value__
            try {
                $stream = $_.Exception.Response.GetResponseStream()
                $reader = New-Object System.IO.StreamReader($stream)
                $responseBody = $reader.ReadToEnd()
                Write-Host "  API Error: $status" -ForegroundColor Red
                Write-Host "  Response:  $responseBody" -ForegroundColor Red
            } catch {
                Write-Host "  API Error: $status" -ForegroundColor Red
            }
            throw
        }
    }
} else {
    Write-Host "`n=== Step 3: Skipping vCenter (SkipVCenter flag) ===" -ForegroundColor Yellow
}

# ============================================================================
# Step 4: Create Instant Clone Domain Administrator
# ============================================================================
if (-not $SkipICAdmin) {
    Write-Host "`n=== Step 4: Configuring Instant Clone Domain Admin ===" -ForegroundColor Cyan

    $existingICAdmins = Invoke-HorizonApi -Method GET `
        -Endpoint "/config/v1/ic-domain-accounts" -Token $accessToken
    $existingICAdmin  = $existingICAdmins | Where-Object { $_.username -eq $ICAdminUser }

    if ($existingICAdmin) {
        Write-Host "  IC Domain Admin '$ICAdminUser' already exists. Skipping." -ForegroundColor Yellow
    } else {
        Write-Host "  Creating IC Domain Admin: $ICAdminUser"

        $icAdminBody = @{
            ad_domain_id = $domainSid
            username     = $ICAdminUser
            password     = $ICAdminPassword
        }

        Invoke-HorizonApi -Method POST -Endpoint "/config/v1/ic-domain-accounts" `
            -Body $icAdminBody -Token $accessToken | Out-Null

        Write-Host "  IC Domain Admin created successfully." -ForegroundColor Green
    }
} else {
    Write-Host "`n=== Step 4: Skipping IC Admin (SkipICAdmin flag) ===" -ForegroundColor Yellow
}

# ============================================================================
# Step 5: Verification
# ============================================================================
Write-Host "`n=== Step 5: Verifying Configuration ===" -ForegroundColor Cyan

# Verify vCenter
$vcenters = Invoke-HorizonApi -Method GET -Endpoint "/config/v5/virtual-centers" -Token $accessToken
Write-Host "  Registered vCenter Servers: $($vcenters.Count)"
foreach ($vc in $vcenters) {
    Write-Host "    - $($vc.server_name) ($($vc.display_name))" -ForegroundColor Green
}

# Verify IC Domain Admins
$icAdmins = Invoke-HorizonApi -Method GET -Endpoint "/config/v1/ic-domain-accounts" -Token $accessToken
Write-Host "  Instant Clone Domain Admins: $($icAdmins.Count)"
foreach ($ic in $icAdmins) {
    Write-Host "    - $($ic.username)" -ForegroundColor Green
}

# Verify Connection Server health
$csHealth = Invoke-HorizonApi -Method GET -Endpoint "/monitor/v2/connection-servers" -Token $accessToken
foreach ($cs in $csHealth) {
    Write-Host "  Connection Server: $($cs.name) - Status: $($cs.status)" -ForegroundColor Green
}

# ============================================================================
# Step 6: Logout
# ============================================================================
Write-Host "`n=== Step 6: Logging out ===" -ForegroundColor Cyan

$logoutBody = @{ refresh_token = $refreshToken }
Invoke-HorizonApi -Method POST -Endpoint "/logout" -Body $logoutBody | Out-Null
Write-Host "  Session terminated." -ForegroundColor Green

# ============================================================================
# Summary
# ============================================================================
Write-Host "`n" -NoNewline
Write-Host "===============================================================" -ForegroundColor Cyan
Write-Host " Horizon Configuration Complete" -ForegroundColor Cyan
Write-Host "===============================================================" -ForegroundColor Cyan
Write-Host " Connection Server: $ConnectionServer"
Write-Host " vCenter:           $VCenterServer"
Write-Host " Domain:            $HorizonDomain"
Write-Host " IC Admin:          $ICAdminUser"
Write-Host ""
Write-Host " Horizon Console:   https://${ConnectionServer}/admin"
Write-Host " vSphere Client:    https://${VCenterServer}/ui"
Write-Host "===============================================================" -ForegroundColor Cyan
