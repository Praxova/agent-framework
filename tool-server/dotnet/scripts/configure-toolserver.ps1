<#
.SYNOPSIS
    Configures an installed Praxova tool server: portal registration, TLS certificate,
    mTLS trust, operation-token key and appsettings.json. Runs on the tool server host.

.DESCRIPTION
    Run this on the tool server (e.g. TOOL01) after the MSI is installed. It talks to the
    portal's REST API as a portal administrator and leaves the tool server running on
    HTTPS 8443, registered in the portal and heartbeating. It is idempotent: re-running
    reuses the registration, revokes the previous tool-server API key and issues a new
    certificate and key.

    Steps:
      1. Fetch the Praxova internal CA from the portal's unauthenticated trust bundle
         (http://<portal>:5000/api/pki/trust-bundle), optionally pinned by -CaFingerprint,
         write certs\ca.pem and trust it in LocalMachine\Root. Every later portal call
         uses HTTPS (port 5001) and accepts only certificates that chain to that CA.
         The host name is not checked: the portal's certificate does not carry the
         Docker host's name or IP (the tool server's own portal client does the same).
      2. Log in (POST /api/auth/login).
      3. Register the tool server (GET/POST /api/tool-servers) with endpoint
         https://<fqdn>:8443. An existing registration with a different endpoint is
         deleted and re-created, because the endpoint cannot be updated; that also
         deletes its capability mappings.
      4. Revoke the tool server's active API keys and create a new one.
      5. Issue the TLS certificate (POST /api/pki/certificates/issue; the portal
         generates the key) and write certs\toolserver-cert.pem and toolserver-key.pem.
      6. Export the operation-token signing key to certs\token-signing-key.json.
      7. Set ToolServer:Portal:{Url,ToolServerId,ApiKey}, ToolServer:DomainName and
         ToolServer:OperationToken:{SelfUrl,TokenSigningKeyPath} in appsettings.json.
      8. Restrict the key file, the signing-key file and appsettings.json (it holds the
         API key) to SYSTEM, Administrators and the service's own account.
      9. Restart the service, wait for https://localhost:8443/api/v1/health, wait for a
         new heartbeat in the portal, then run the portal's Test Connectivity.

    Secrets (admin password, private key, API key, signing key) are never printed.
    With -ParamsFile the parameters come from a JSON file that is deleted once read
    (OpenTofu uses this: infra/opentofu/docker-bootstrap/toolserver.tf).

    Windows PowerShell 5.1, run elevated. Not runnable on Linux.

.PARAMETER PortalHost
    Portal host name or IP as reachable from this server, e.g. 10.0.0.51 (docker01).

.PARAMETER Credential
    Portal administrator credential. Prompted for when omitted (interactive runs only).

.PARAMETER ToolServerName
    Name of the tool server in the portal. Default: the computer name in lower case.

.PARAMETER Fqdn
    The name agents and the portal use to reach this server. It becomes the registered
    endpoint, OperationToken:SelfUrl and the certificate's CN. Default: <computer>.<domain>.

.PARAMETER IpAddress
    IP address for the certificate's IP SAN. Default: the first non-loopback IPv4 address.

.PARAMETER Domain
    AD domain (ToolServer:DomainName and the portal registration). Default: this
    computer's domain.

.PARAMETER CaFingerprint
    Optional SHA-256 fingerprint (hex) the portal CA must match. Without it the CA is
    trusted on first use.

.PARAMETER ParamsFile
    JSON file with any of the parameters above plus AdminUser/AdminPassword. Deleted
    after it is read.

.EXAMPLE
    .\configure-toolserver.ps1 -PortalHost 10.0.0.51 -Credential (Get-Credential admin)

.EXAMPLE
    powershell.exe -NonInteractive -ExecutionPolicy Bypass -File C:\setup\configure-toolserver.ps1 -ParamsFile C:\setup\toolserver-config-params.json
#>
[CmdletBinding()]
param(
    [string]$PortalHost,
    [pscredential]$Credential,
    [string]$ToolServerName,
    [string]$Fqdn,
    [string]$IpAddress,
    [string]$Domain,
    [string]$CaFingerprint,
    [int]$PortalHttpPort = 5000,
    [int]$PortalHttpsPort = 5001,
    [int]$ToolServerHttpsPort = 8443,
    [string]$InstallDir = 'C:\Program Files\Praxova\ToolServer',
    [string]$ServiceName = 'PraxovaToolServer',
    [string]$ParamsFile
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Windows PowerShell 5.1 serializes arrays as {"value":[...],"Count":n} while this type
# data is loaded; appsettings.json has arrays that must survive the round trip.
Remove-TypeData -TypeName System.Array -ErrorAction SilentlyContinue

function Write-Step([string]$Text) { Write-Host "=== $Text ===" }

# ---------------------------------------------------------------------------------
# Parameters
# ---------------------------------------------------------------------------------
$adminUser = $null
$adminPassword = $null
if ($ParamsFile) {
    $p = Get-Content -Raw -Encoding UTF8 $ParamsFile | ConvertFrom-Json
    Remove-Item $ParamsFile -Force
    foreach ($prop in $p.PSObject.Properties) {
        $value = [string]$prop.Value
        if ([string]::IsNullOrEmpty($value)) { continue }
        switch ($prop.Name) {
            'AdminUser' { $adminUser = $value }
            'AdminPassword' { $adminPassword = $value }
            'PortalHost' { $PortalHost = $value }
            'ToolServerName' { $ToolServerName = $value }
            'Fqdn' { $Fqdn = $value }
            'IpAddress' { $IpAddress = $value }
            'Domain' { $Domain = $value }
            'CaFingerprint' { $CaFingerprint = $value }
            'PortalHttpPort' { $PortalHttpPort = [int]$value }
            'PortalHttpsPort' { $PortalHttpsPort = [int]$value }
            'ToolServerHttpsPort' { $ToolServerHttpsPort = [int]$value }
            default { throw "Unknown parameter '$($prop.Name)' in the params file." }
        }
    }
}
if (-not $adminUser) {
    if (-not $Credential) {
        if (-not [Environment]::UserInteractive) { throw 'No portal credential: pass -Credential or -ParamsFile.' }
        $Credential = Get-Credential -Message 'Praxova portal administrator'
    }
    $adminUser = $Credential.UserName
    $adminPassword = $Credential.GetNetworkCredential().Password
}
if (-not $PortalHost) { throw 'PortalHost is required.' }

$cs = Get-CimInstance Win32_ComputerSystem
if (-not $Domain) {
    if (-not $cs.PartOfDomain) { throw 'This computer is not in a domain; pass -Domain.' }
    $Domain = $cs.Domain
}
$shortName = $env:COMPUTERNAME
if (-not $ToolServerName) { $ToolServerName = $shortName.ToLowerInvariant() }
if (-not $Fqdn) { $Fqdn = ("$shortName.$Domain").ToLowerInvariant() }
if (-not $IpAddress) {
    $IpAddress = (Get-NetIPAddress -AddressFamily IPv4 |
        Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' } |
        Select-Object -First 1).IPAddress
    if (-not $IpAddress) { throw 'Could not determine this server''s IPv4 address; pass -IpAddress.' }
}

$certDir = Join-Path $InstallDir 'certs'
$appSettingsPath = Join-Path $InstallDir 'appsettings.json'
$endpoint = "https://${Fqdn}:$ToolServerHttpsPort"
$portalHttpBase = "http://${PortalHost}:$PortalHttpPort"
$portalBase = "https://${PortalHost}:$PortalHttpsPort"

if (-not (Test-Path $appSettingsPath)) { throw "$appSettingsPath not found. Install the tool server MSI first." }
if (-not (Get-Service -Name $ServiceName -ErrorAction SilentlyContinue)) { throw "Service $ServiceName not found. Install the tool server MSI first." }

Write-Host "Tool server: $ToolServerName  endpoint: $endpoint  IP: $IpAddress  domain: $Domain"
Write-Host "Portal: $portalBase"

# ---------------------------------------------------------------------------------
# HTTP client that only trusts certificates chaining to the Praxova CA.
# Compiled C#: a PowerShell script block used as the TLS callback fails when
# HttpClient invokes it on a thread-pool thread ("no Runspace available").
# ---------------------------------------------------------------------------------
Add-Type -AssemblyName System.Net.Http
if (-not ('PraxovaPinnedHttp' -as [type])) {
    Add-Type -ReferencedAssemblies System.Net.Http -TypeDefinition @'
using System;
using System.Net.Http;
using System.Security.Cryptography.X509Certificates;

public static class PraxovaPinnedHttp
{
    public static HttpClient Create(X509Certificate2 ca)
    {
        var handler = new HttpClientHandler();
        handler.ServerCertificateCustomValidationCallback = (message, cert, chain, errors) =>
        {
            if (cert == null) return false;
            using (var c = new X509Chain())
            {
                c.ChainPolicy.RevocationMode = X509RevocationMode.NoCheck;
                c.ChainPolicy.VerificationFlags = X509VerificationFlags.AllowUnknownCertificateAuthority;
                c.ChainPolicy.ExtraStore.Add(ca);
                if (!c.Build(cert)) return false;
                var root = c.ChainElements[c.ChainElements.Count - 1].Certificate;
                return string.Equals(root.Thumbprint, ca.Thumbprint, StringComparison.OrdinalIgnoreCase);
            }
        };
        var client = new HttpClient(handler);
        client.Timeout = TimeSpan.FromSeconds(30);
        return client;
    }
}
'@
}

$script:client = $null
$script:token = $null

function Invoke-Portal {
    param(
        [string]$Method,
        [string]$Path,
        $Body,
        [int[]]$AllowStatus = @(),
        [string]$BaseUrl = $portalBase
    )
    $request = New-Object System.Net.Http.HttpRequestMessage([System.Net.Http.HttpMethod]::new($Method), "$BaseUrl$Path")
    if ($script:token) { $request.Headers.Authorization = New-Object System.Net.Http.Headers.AuthenticationHeaderValue('Bearer', $script:token) }
    if ($null -ne $Body) {
        $json = $Body | ConvertTo-Json -Depth 10 -Compress
        $request.Content = New-Object System.Net.Http.StringContent($json, [System.Text.Encoding]::UTF8, 'application/json')
    }
    $response = $script:client.SendAsync($request).GetAwaiter().GetResult()
    $text = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
    $code = [int]$response.StatusCode
    if (-not $response.IsSuccessStatusCode -and $AllowStatus -notcontains $code) {
        # Response bodies here are error descriptions, never secrets
        throw "$Method $Path returned HTTP $code. $text"
    }
    $data = $null
    if ($text) { try { $data = $text | ConvertFrom-Json } catch { $data = $text } }
    return [pscustomobject]@{ Status = $code; Data = $data }
}

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Set-RestrictedAcl([string]$Path) {
    # SYSTEM, Administrators and the service account only; no inheritance.
    $acl = New-Object System.Security.AccessControl.FileSecurity
    $acl.SetAccessRuleProtection($true, $false)
    $principals = @('NT AUTHORITY\SYSTEM', 'BUILTIN\Administrators')
    $startName = (Get-CimInstance Win32_Service -Filter "Name='$ServiceName'").StartName
    if ($startName -and $startName -notin @('LocalSystem', 'NT AUTHORITY\SYSTEM', '.\LocalSystem')) {
        $principals += $startName
    }
    foreach ($who in $principals) {
        $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($who, 'FullControl', 'Allow')
        $acl.AddAccessRule($rule)
    }
    Set-Acl -Path $Path -AclObject $acl
}

function Write-SecretFile([string]$Path, [string]$Content) {
    # Restrict the ACL before the secret is written, so it is never readable by others.
    if (-not (Test-Path $Path)) { New-Item -ItemType File -Path $Path | Out-Null }
    Set-RestrictedAcl $Path
    [System.IO.File]::WriteAllText($Path, $Content, $utf8NoBom)
}

try {
    New-Item -ItemType Directory -Path $certDir -Force | Out-Null

    # --- 1. Portal CA ----------------------------------------------------------------
    Write-Step 'Fetching the Praxova CA'
    $bootstrap = New-Object System.Net.Http.HttpClient
    $bootstrap.Timeout = [TimeSpan]::FromSeconds(30)
    $caPem = $null
    for ($i = 1; $i -le 20; $i++) {
        try {
            $r = $bootstrap.GetAsync("$portalHttpBase/api/pki/trust-bundle").GetAwaiter().GetResult()
            if ($r.IsSuccessStatusCode) { $caPem = $r.Content.ReadAsStringAsync().GetAwaiter().GetResult(); break }
            Write-Host "Trust bundle returned HTTP $([int]$r.StatusCode) (portal sealed or starting?); attempt $i/20"
        } catch {
            Write-Host "Portal not reachable at $portalHttpBase; attempt $i/20"
        }
        Start-Sleep -Seconds 15
    }
    if (-not $caPem) { throw "Could not fetch the CA from $portalHttpBase/api/pki/trust-bundle. Is the portal up and unsealed?" }
    $caPath = Join-Path $certDir 'ca.pem'
    [System.IO.File]::WriteAllText($caPath, $caPem.Trim() + "`n", $utf8NoBom)
    $ca = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($caPath)
    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    $fingerprint = ([BitConverter]::ToString($sha256.ComputeHash($ca.RawData))).Replace('-', '')
    Write-Host "CA: $($ca.Subject)  SHA-256 $fingerprint"
    if ($CaFingerprint -and ($CaFingerprint -replace '[:\s]', '') -ne $fingerprint) {
        throw "The portal CA fingerprint $fingerprint does not match -CaFingerprint."
    }
    $store = New-Object System.Security.Cryptography.X509Certificates.X509Store('Root', 'LocalMachine')
    $store.Open('ReadWrite')
    if (-not ($store.Certificates | Where-Object { $_.Thumbprint -eq $ca.Thumbprint })) { $store.Add($ca) }
    $store.Close()
    $script:client = [PraxovaPinnedHttp]::Create($ca)

    # --- 2. Login ----------------------------------------------------------------------
    Write-Step 'Logging in to the portal'
    $login = Invoke-Portal POST '/api/auth/login' @{ username = $adminUser; password = $adminPassword }
    $adminPassword = $null
    if (-not $login.Data.token) { throw 'Portal login returned no token.' }
    $script:token = $login.Data.token
    Write-Host "Logged in as $adminUser"

    # --- 3. Registration ---------------------------------------------------------------
    Write-Step "Registering tool server '$ToolServerName'"
    $existing = Invoke-Portal GET "/api/tool-servers/name/$([Uri]::EscapeDataString($ToolServerName))" -AllowStatus 404
    $toolServerId = $null
    if ($existing.Status -eq 200) {
        if ($existing.Data.endpoint.TrimEnd('/') -ieq $endpoint) {
            $toolServerId = $existing.Data.id
            Write-Host "Already registered ($toolServerId) with $endpoint"
        } else {
            Write-Host "WARNING: registered with endpoint $($existing.Data.endpoint), which cannot be changed; deleting and re-creating it (its capability mappings are deleted too)."
            Invoke-Portal DELETE "/api/tool-servers/$($existing.Data.id)" | Out-Null
        }
    }
    if (-not $toolServerId) {
        $created = Invoke-Portal POST '/api/tool-servers' @{
            name         = $ToolServerName
            display_name = $shortName
            endpoint     = $endpoint
            domain       = $Domain
            description  = "Praxova tool server on $shortName (configured by configure-toolserver.ps1)"
        }
        $toolServerId = $created.Data.id
        Write-Host "Registered ($toolServerId)"
    }

    # --- 4. API key --------------------------------------------------------------------
    Write-Step 'Creating the tool server API key'
    $keys = Invoke-Portal GET "/api/v1/api-keys/tool-server/$toolServerId"
    foreach ($k in @($keys.Data)) {
        if ($k -and $k.isActive) {
            Invoke-Portal POST "/api/v1/api-keys/$($k.id)/revoke" @{ reason = 'Replaced by configure-toolserver.ps1' } | Out-Null
            Write-Host "Revoked previous key $($k.keyPrefix)..."
        }
    }
    $newKey = Invoke-Portal POST "/api/v1/api-keys/tool-server/$toolServerId" @{
        name        = "$ToolServerName-portal"
        description = 'Tool server to portal (heartbeat, AD credentials)'
    }
    $apiKey = $newKey.Data.plaintextKey
    if (-not $apiKey) { throw 'The portal returned no API key.' }
    Write-Host "Created key $($newKey.Data.key.keyPrefix)..."

    # --- 5. TLS certificate ------------------------------------------------------------
    Write-Step 'Issuing the TLS certificate'
    $dnsNames = @($Fqdn, $shortName.ToLowerInvariant()) | Select-Object -Unique
    $issued = Invoke-Portal POST '/api/pki/certificates/issue' @{
        name         = "toolserver-$ToolServerName"
        commonName   = $Fqdn
        dnsNames     = @($dnsNames)
        ipAddresses  = @($IpAddress)
        lifetimeDays = 365
    }
    if (-not $issued.Data.certificatePem -or -not $issued.Data.privateKeyPem) { throw 'Certificate issuance returned no certificate or key.' }
    [System.IO.File]::WriteAllText((Join-Path $certDir 'toolserver-cert.pem'), $issued.Data.certificatePem, $utf8NoBom)
    Write-SecretFile (Join-Path $certDir 'toolserver-key.pem') $issued.Data.privateKeyPem
    Write-Host "Issued for $($dnsNames -join ', '), $IpAddress"

    # --- 6. Operation-token signing key -----------------------------------------------
    Write-Step 'Exporting the operation-token signing key'
    $sk = Invoke-Portal GET '/api/authz/signing-key/export'
    if (-not $sk.Data.keyBase64) { throw 'The portal returned no signing key.' }
    $skJson = @{ keyBase64 = $sk.Data.keyBase64; algorithm = $sk.Data.algorithm; keyId = $sk.Data.keyId } | ConvertTo-Json
    Write-SecretFile (Join-Path $certDir 'token-signing-key.json') $skJson
    Write-Host "Signing key $($sk.Data.keyId) written"

    # --- 7. appsettings.json -----------------------------------------------------------
    Write-Step 'Updating appsettings.json'
    $settings = Get-Content -Raw -Encoding UTF8 $appSettingsPath | ConvertFrom-Json
    $ts = $settings.ToolServer
    if (-not $ts.PSObject.Properties['Portal']) { $ts | Add-Member -NotePropertyName Portal -NotePropertyValue ([pscustomobject]@{}) }
    if (-not $ts.PSObject.Properties['OperationToken']) { $ts | Add-Member -NotePropertyName OperationToken -NotePropertyValue ([pscustomobject]@{}) }
    $values = @(
        @($ts, 'DomainName', $Domain),
        @($ts.Portal, 'Url', $portalBase),
        @($ts.Portal, 'ToolServerId', [string]$toolServerId),
        @($ts.Portal, 'ApiKey', $apiKey),
        @($ts.OperationToken, 'SelfUrl', $endpoint),
        @($ts.OperationToken, 'TokenSigningKeyPath', 'certs/token-signing-key.json')
    )
    foreach ($v in $values) {
        $v[0] | Add-Member -NotePropertyName $v[1] -NotePropertyValue $v[2] -Force
    }
    Write-SecretFile $appSettingsPath ($settings | ConvertTo-Json -Depth 32)
    $apiKey = $null
    Write-Host "Portal.Url=$portalBase  Portal.ToolServerId=$toolServerId  SelfUrl=$endpoint  DomainName=$Domain"

    # --- 8./9. Restart and verify --------------------------------------------------------
    Write-Step "Restarting $ServiceName"
    $before = Invoke-Portal GET "/api/tool-servers/$toolServerId"
    $heartbeatBefore = $before.Data.last_heartbeat
    Restart-Service -Name $ServiceName -Force
    (Get-Service -Name $ServiceName).WaitForStatus('Running', [TimeSpan]::FromSeconds(60))

    $healthy = $false
    for ($i = 1; $i -le 24; $i++) {
        try {
            $r = $script:client.GetAsync("https://localhost:$ToolServerHttpsPort/api/v1/health").GetAwaiter().GetResult()
            if ($r.IsSuccessStatusCode) { $healthy = $true; break }
        } catch { }
        Start-Sleep -Seconds 5
    }
    if (-not $healthy) { throw "https://localhost:$ToolServerHttpsPort/api/v1/health did not answer within 2 minutes. Check the Application event log (source $ServiceName)." }
    Write-Host 'Tool server answers on HTTPS with the Praxova certificate.'

    Write-Step 'Waiting for the tool server heartbeat in the portal'
    $beat = $false
    for ($i = 1; $i -le 30; $i++) {
        $now = Invoke-Portal GET "/api/tool-servers/$toolServerId"
        if ($now.Data.last_heartbeat -and [string]$now.Data.last_heartbeat -ne [string]$heartbeatBefore) { $beat = $true; break }
        Start-Sleep -Seconds 5
    }
    if (-not $beat) { throw 'No heartbeat reached the portal within 150s: check Portal.Url, Portal.ApiKey and that this server can reach the portal on port 5001.' }
    Write-Host "Heartbeat received (status $($now.Data.status))."

    Write-Step 'Portal Test Connectivity'
    $tc = Invoke-Portal POST "/api/tool-servers/$toolServerId/test-connectivity"
    if ($tc.Data.status -ne 'Healthy') {
        throw "The portal could not reach $endpoint ($($tc.Data.message)). The portal container must resolve $Fqdn (docker-compose extra_hosts or DNS)."
    }
    Write-Host $tc.Data.message
    Write-Host "=== $ToolServerName is configured: $endpoint ==="
}
catch {
    Write-Host "ERROR: $($_.Exception.Message)"
    exit 1
}
finally {
    $adminPassword = $null
    $apiKey = $null
    if ($script:client) { $script:client.Dispose() }
}
