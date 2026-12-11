# Praxova Tool Server — Deployment Guide

## Recommended: Setup EXE (PraxovaToolServer-Setup.exe)

The Setup EXE is the preferred distribution artifact. It embeds the VC++
Redistributable and the MSI installer in a single file. Prerequisites are
detected automatically and only installed if missing.

> The tool server is published **self-contained** — the .NET runtime is
> bundled in the app. Only the VC++ Redistributable is a true prerequisite.

### Interactive install

Double-click `PraxovaToolServer-Setup.exe` or run from an elevated prompt.

### Silent install (SCCM / Intune / GPO)

```cmd
PraxovaToolServer-Setup.exe /quiet ServiceAccount="MONTANIFARMS\svc-toolserver$" DomainName="montanifarms.com"
```

### Full options (silent)

```cmd
PraxovaToolServer-Setup.exe /quiet ^
    ServiceAccount="MONTANIFARMS\svc-toolserver$" ^
    DomainName="montanifarms.com" ^
    HttpsPort="8443" ^
    HttpPort="8080" ^
    InstallFolder="D:\Praxova\ToolServer"
```

### Silent uninstall

```cmd
PraxovaToolServer-Setup.exe /uninstall /quiet
```

### Bundle Variables

| Variable | Default | Description |
|----------|---------|-------------|
| `ServiceAccount` | `LocalSystem` | Service account. Use `DOMAIN\account$` for gMSA |
| `ServiceAccountPassword` | *(empty)* | Password for domain accounts (not needed for gMSA/LocalSystem) |
| `DomainName` | *(empty)* | Active Directory domain name |
| `HttpsPort` | `8443` | HTTPS port for API traffic |
| `HttpPort` | `8080` | HTTP port for health checks |
| `CertPath` | *(empty)* | Not read by the application (see note below) |
| `CertKeyPath` | *(empty)* | Not read by the application (see note below) |
| `InstallFolder` | `C:\Program Files\Praxova\ToolServer` | Override installation directory |

> **Note**: Bundle variable names use camelCase (e.g., `ServiceAccount`),
> not the MSI property names (e.g., `SERVICE_ACCOUNT`). The bundle
> translates them automatically.

## MSI-Only Installation (Advanced)

For environments where IT manages prerequisites separately (e.g., SCCM
prerequisite chains), the raw MSI is also available.

### Full options

```cmd
msiexec /i PraxovaToolServer.msi /qn ^
    SERVICE_ACCOUNT="MONTANIFARMS\svc-toolserver$" ^
    DOMAIN_NAME="montanifarms.com" ^
    HTTPS_PORT="8443" ^
    HTTP_PORT="8080" ^
    INSTALLFOLDER="D:\Praxova\ToolServer"
```

### Minimal (LocalSystem, default ports)

```cmd
msiexec /i PraxovaToolServer.msi /qn DOMAIN_NAME="contoso.com"
```

### Silent uninstall

```cmd
msiexec /x PraxovaToolServer.msi /qn
```

### MSI Properties

| Property | Default | Description |
|----------|---------|-------------|
| `SERVICE_ACCOUNT` | `LocalSystem` | Service account. Use `DOMAIN\account$` for gMSA |
| `SERVICE_ACCOUNT_PASSWORD` | *(empty)* | Password for domain accounts (not needed for gMSA/LocalSystem) |
| `DOMAIN_NAME` | *(empty)* | Active Directory domain name |
| `HTTPS_PORT` | `8443` | HTTPS port for API traffic |
| `HTTP_PORT` | `8080` | HTTP port for health checks |
| `CERT_PATH` | *(empty)* | Not read by the application (see note below) |
| `CERT_KEY_PATH` | *(empty)* | Not read by the application (see note below) |
| `INSTALLFOLDER` | `C:\Program Files\Praxova\ToolServer` | Installation directory |

> **TLS certificates**: the tool server always loads fixed files under the
> install folder — `certs\toolserver-cert.pem`, `certs\toolserver-key.pem`
> and `certs\ca.pem` — and serves HTTPS on 8443 only when the first two
> exist. `CERT_PATH`/`CERT_KEY_PATH` (`CertPath`/`CertKeyPath`) still exist
> as properties but are ignored; `configure-toolserver.ps1` writes the files.

## Post-Install Configuration

After installation, run `configure-toolserver.ps1` on the tool server in an
elevated Windows PowerShell 5.1 (source: `tool-server/dotnet/scripts/`; the
`praxova-toolserver.zip` build artifact carries it under `scripts\`). The
portal must be up and unsealed.

```powershell
# By hand
.\configure-toolserver.ps1 -PortalHost <docker-host-ip> -Credential (Get-Credential admin)

# Non-interactive: parameters (incl. AdminUser/AdminPassword) in a JSON file
# that the script deletes once read
powershell.exe -NonInteractive -ExecutionPolicy Bypass -File .\configure-toolserver.ps1 -ParamsFile C:\setup\toolserver-config-params.json
```

Using the portal REST API as a portal administrator, it:
- Fetches the Praxova CA from `http://<portal>:5000/api/pki/trust-bundle`
  (optionally pinned with `-CaFingerprint`), writes `certs\ca.pem` and trusts
  it in `LocalMachine\Root`; all further calls use `https://<portal>:5001`
- Registers the tool server (endpoint `https://<fqdn>:8443`; an existing
  registration with a different endpoint is deleted and re-created, losing
  its capability mappings)
- Revokes old tool-server API keys and creates a new one
- Has the portal CA issue the TLS certificate (`certs\toolserver-cert.pem`,
  `certs\toolserver-key.pem`) and exports the operation-token signing key
  (`certs\token-signing-key.json`)
- Writes `ToolServer:Portal:{Url,ToolServerId,ApiKey}`, `ToolServer:DomainName`
  and `ToolServer:OperationToken:{SelfUrl,TokenSigningKeyPath}` to
  `appsettings.json` and restricts the ACLs of the secret files
- Restarts the service and requires HTTPS health, a portal heartbeat and a
  green portal Test Connectivity

It is idempotent; re-run it to rotate the certificate and API key. The tool
server uses its own API key for heartbeats and AD credential fetches; the
portal refuses those calls (403) for any other caller. In the lab,
`infra/opentofu/docker-bootstrap/toolserver.tf` runs this script on TOOL01.

## Service Management

```powershell
# Start the service
Start-Service PraxovaToolServer

# Stop the service
Stop-Service PraxovaToolServer

# Check service status
Get-Service PraxovaToolServer

# View recent logs
Get-EventLog -LogName Application -Source PraxovaToolServer -Newest 20

# Health check
Invoke-RestMethod http://localhost:8080/api/v1/health
```

## Building the Installer

### From Linux (via SSH to build VM)

```bash
make build-toolserver-msi
```

Output in `build/artifacts/`:
- `PraxovaToolServer-Setup.exe` — Setup EXE with embedded prerequisites
- `PraxovaToolServer.msi` — Raw MSI installer (what OpenTofu's `tool01_deploy_toolserver` installs)
- `praxova-toolserver.zip` — Published binaries

The build host (build01) needs Windows and the .NET 10 SDK; the .NET 8 SDK alone fails with NETSDK1045. Both build paths publish the tool server self-contained (`win-x64`) to `tool-server/dotnet/publish/win-service/` first; the MSI (`Praxova.ToolServer.Installer.wixproj`) packages that directory and fails the build if it is missing or framework-dependent (no `coreclr.dll`). Override the directory with `-p:ToolServerPublishDir=<dir>`.

### From Windows (directly on build VM)

```powershell
cd tool-server\dotnet
.\scripts\build-installer.ps1
```

Output:
- `publish/setup/PraxovaToolServer-Setup.exe` — Setup EXE bundle
- `publish/msi/` — MSI installer

## Prerequisites

The Setup EXE (`PraxovaToolServer-Setup.exe`) embeds and automatically installs:
- **Visual C++ Redistributable 2015-2022 (x64)** — skipped if already present

The .NET runtime is **not** required — the tool server is published self-contained.

For MSI-only deployment, ensure the VC++ Redistributable is installed separately.
