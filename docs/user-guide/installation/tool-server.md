# Tool Server Installation

The Tool Server is a Windows service that runs on your domain-joined server
and executes Active Directory operations on behalf of the Praxova agent. It is
the only Praxova component that communicates with Active Directory.

**Time required:** 20–30 minutes

**Before you start:**
- The Docker host and Admin Portal must be running (see
  [Docker Host Setup](docker-host.md))
- The Tool Server machine must be domain-joined
- You must have Administrator access to the Tool Server machine

---

## Step 1 — Copy the Installer

Copy the Tool Server installer package from your build artifacts to the
Tool Server machine. The file is named `praxova-toolserver.zip`.

From a machine with access to both:

```powershell
# Copy the zip to the tool server (adjust path as needed)
Copy-Item "praxova-toolserver.zip" -Destination "\\toolserver01\C$\Temp\"
```

Or use `scp` from the Docker host:

```bash
scp build/artifacts/praxova-toolserver.zip Administrator@toolserver01:C:/Temp/
```

---

## Step 2 — Install the Tool Server

Log in to the Tool Server machine and open PowerShell as Administrator.

```powershell
# Create the installation directory
$dest = "C:\Program Files\Praxova\ToolServer"
New-Item -ItemType Directory -Force -Path $dest

# Extract the installer
Expand-Archive -Path "C:\Temp\praxova-toolserver.zip" `
               -DestinationPath $dest -Force

# Run the service installer
cd $dest
.\install-service.ps1
```

Verify the service is running:

```powershell
Get-Service PraxovaToolServer
```

Expected output:

```
Status   Name                DisplayName
------   ----                -----------
Running  PraxovaToolServer   Praxova Tool Server
```

Check the health endpoint (HTTP — before TLS certificates are provisioned):

```powershell
Invoke-RestMethod -Uri "http://localhost:8080/api/v1/health"
```

Expected response:

```json
{
  "status": "Healthy",
  "adConnected": false
}
```

`adConnected: false` is expected at this stage — the Tool Server has not yet
received its credentials from the portal. That happens after Step 3 (configuration)
and Step 5 (capability mappings).

---

## Step 3 — Configure the Tool Server

Praxova secures the connection between the Praxova agent and Tool Server using
TLS certificates issued from the Admin Portal's internal certificate authority.
One script, run **on the Tool Server** in the same elevated PowerShell window,
registers the Tool Server in the portal, provisions its certificates and
writes its settings. The Admin Portal must be running and unsealed.

```powershell
cd "C:\Program Files\Praxova\ToolServer\scripts"
.\configure-toolserver.ps1 -PortalHost <docker-host-ip> -Credential (Get-Credential admin)
```

`-Credential` is your Admin Portal administrator login (you are prompted if
you leave it out). Optionally add `-CaFingerprint <sha256>` to pin the
portal's CA; without it the CA is trusted on first use. The script then:

1. Downloads the Praxova CA from the portal and installs it into the Windows
   trusted root certificate store
2. Registers the Tool Server in the portal (name = computer name, URL
   `https://<computer>.<domain>:8443`) and creates its own API key
3. Issues a TLS certificate for the Tool Server from the Praxova internal CA
   and saves the certificate, key and CA to
   `C:\Program Files\Praxova\ToolServer\certs\`
4. Writes the portal URL, Tool Server ID, API key and domain to
   `appsettings.json` and restricts access to the key files and
   `appsettings.json` to SYSTEM, Administrators and the service account
5. Restarts the PraxovaToolServer service, checks HTTPS on port 8443, waits
   for the Tool Server's first heartbeat in the portal and runs the portal's
   **Test Connectivity**

It stops with an `ERROR:` line if any step fails. It is safe to run again;
each run issues a new certificate and API key.

---

## Step 4 — Check the Tool Server in the Portal

Open the Admin Portal and navigate to **Tool Servers**. Your Tool Server is
listed with a recent heartbeat; there is nothing to register by hand.
**Test Connectivity** (which calls `https://<tool-server>:8443/api/v1/health`
from the portal) should show a green status.

If the script or the connectivity test fails, see the
[Troubleshooting](#troubleshooting) section below.

---

## Step 5 — Configure Capability Mappings

Capability mappings tell the agent which Tool Server to use for each type
of Active Directory operation, and which service account credentials to use.

Navigate to **Capability Mappings** and create one mapping for each capability:

| Capability | Tool Server | Service Account |
|------------|-------------|-----------------|
| `ad-password-reset` | toolserver01 | Active Directory |
| `ad-group-add` | toolserver01 | Active Directory |
| `ad-group-remove` | toolserver01 | Active Directory |
| `ad-account-unlock` | toolserver01 | Active Directory |
| `ntfs-permission-grant` | toolserver01 | Active Directory |
| `ntfs-permission-revoke` | toolserver01 | Active Directory |

The "Active Directory" service account here is the one you created in step 7.4
of the Docker host setup — the account backed by your `svc-praxova` AD credentials.
The Tool Server fetches these credentials from the portal with its own API key;
until a mapping with an AD service account exists, that fetch is refused.

---

## Step 6 — Verify AD Connectivity

Navigate to **Tool Servers** in the portal and check the status of your
Tool Server entry. Once the capability mappings are saved and the Tool Server
has received credentials from the portal, the AD connection status should
update to connected.

You can also check directly from the Tool Server:

```powershell
Invoke-RestMethod -Uri "https://toolserver01.yourdomain.com:8443/api/v1/health"
```

Expected response when fully configured:

```json
{
  "status": "Healthy",
  "adConnected": true
}
```

If `adConnected` is still `false`, see [Troubleshooting LDAPS](verify-ldaps.md).

---

## Troubleshooting

### Connectivity test fails in the portal

The portal cannot reach the Tool Server on port 8443.

- Confirm the PraxovaToolServer service is running:
  `Get-Service PraxovaToolServer`
- Confirm port 8443 is not blocked by Windows Firewall on the Tool Server:

```powershell
# Check if the port is listening
netstat -an | findstr 8443

# If needed, add a firewall rule
New-NetFirewallRule -DisplayName "Praxova Tool Server" `
    -Direction Inbound -Protocol TCP -LocalPort 8443 -Action Allow
```

- Confirm the Docker host can reach the Tool Server on port 8443:

```bash
# From the Docker host
curl -sk https://toolserver01.yourdomain.com:8443/api/v1/health
```

- Confirm the portal container can resolve the Tool Server's name: add it to
  DNS or to `extra_hosts` in `docker-compose.yml`.

### The script reports no heartbeat

The Tool Server could not reach the portal on port 5001 or its API key was
rejected. Check the Application event log (source `PraxovaToolServer`) and
re-run the script.

### TLS certificate error during connectivity test

The portal cannot verify the Tool Server's certificate.

- Confirm `configure-toolserver.ps1` finished without an `ERROR:` line and the
  certificate files exist in `C:\Program Files\Praxova\ToolServer\certs\`
- Confirm the Praxova CA is installed in the Windows trusted root store
  on the Tool Server (the script does this automatically)
- Re-run the script if in doubt — it is safe to run again

### `adConnected: false` after configuration

The Tool Server cannot reach the Domain Controller on port 636.

See [Verifying and Troubleshooting LDAPS](verify-ldaps.md) for a complete
diagnostic walkthrough.

---

## Next Steps

The Tool Server is installed and connected. Verify your end-to-end setup
by processing a test ticket.

→ [End-to-End Verification](verification.md)
