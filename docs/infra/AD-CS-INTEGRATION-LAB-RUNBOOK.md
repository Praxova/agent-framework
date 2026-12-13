# AD CS Integration Lab Runbook

> Lab plan for validating Praxova integration with Microsoft AD Certificate Services.
> Target environment: `montanifarms.com` domain on the Proxmox lab.
> Status: draft — not yet executed.
> Last updated: 2026-05-06 (revised for dedicated `pki01` CA host + dual-purpose lab use)

---

## 1. Goals & Scope

We are proving end-to-end that Praxova can operate with **all** internal TLS
certificates issued by a Microsoft AD CS deployment, using a manual (out-of-band)
enrollment workflow. This is the first step toward a customer engagement that
requires AD CS instead of our internal CA.

**In scope:**
- Standing up a working AD CS (Enterprise Root) on `pki01.montanifarms.com`
- Configuring CDP and AIA to publish over HTTP (so non-Windows containers can
  reach revocation data without LDAP plumbing)
- Issuing certs for the admin portal, tool server, and an agent client
- Trusting the AD CS root in all Praxova components
- Running the full ticket flow with AD-CS-issued certs end to end
- Testing revocation behavior — both confirmed-revoked and responder-unreachable

**Out of scope:**
- NDES/SCEP automated enrollment (separate effort if needed)
- Two-tier hierarchy (we use a single-tier root for lab simplicity; customer
  environments are usually two-tier)
- Code changes — this lab uses manual file drops; any wiring into the portal UI
  for CSR upload is a follow-on task
- Production hardening of AD CS itself (we will install with mostly default
  settings; this is a lab, not a reference deployment)

**What success looks like at the end:**
A document captured in `docs/security-phases/` listing: the exact CDP and AIA
URLs that ended up in lab certs, which revocation modes worked, what code
changes are needed to support AD CS in production, and any surprises.

---

## 2. Lab Topology

We're using the existing Proxmox lab plus one new VM (`pki01`).

| Host | Role | What it gets in this lab |
|------|------|--------------------------|
| `pki01.montanifarms.com` (10.0.0.202) | Dedicated CA host (member server) | AD CS Enterprise Root CA + Web Enrollment + IIS for CDP/AIA |
| `dc01.montanifarms.com` (10.0.0.200) | DC + DNS | Untouched by this runbook (AD CS integrates with AD but is not installed on the DC) |
| `tool01.montanifarms.com` (10.0.0.201) | Tool server | Receives an AD-CS-issued server cert |
| Dev workstation (10.0.0.10) | Docker host | Runs Praxova containers; admin portal cert comes from AD CS |
| Proxmox (10.0.0.51) | Hypervisor | Untouched |

AD CS runs on a dedicated `pki01` member server. This keeps the DC clean, lets
the CA survive a DC rebuild and vice-versa, and matches what a real customer
environment looks like. The CA is also intended to be reused by other lab work
(e.g., Horizon MFA / certificate-based authentication), so we treat it as
shared infrastructure from day one — no destructive AD CS operations in this
runbook.

**Prerequisite:** `pki01` must already exist and be domain-joined to
`montanifarms.com` before Phase 1 begins. A clean Windows Server 2022 with a
static IP, current updates, and a domain admin account available is enough.
If it doesn't exist yet, build it first — the build itself is out of scope
here.

---

## 3. Phase 0 — Pre-requisites & Backup

Before installing AD CS, take a Proxmox snapshot of `pki01`. We're using a
**two-snapshot strategy** because this CA will be shared with other lab work:

- `pre-adcs-clean` — the bare domain-joined server, before any CA install. This
  is the "completely undo everything" rollback. Once any other lab work has
  run against this CA, **never revert here** — you'll wipe out that work too.
- `post-adcs-baseline` — taken after Phase 3 below, before any Praxova-specific
  operations. This is the rollback point for *Praxova* lab work. Reverting
  here keeps AD CS, CDP/AIA configuration, and any unrelated lab workstreams
  intact, but rolls back any Praxova certs we issued.

Take the first snapshot now:

```powershell
# From a host with Proxmox API access — first snapshot, before AD CS install
qm snapshot <pki01-vmid> pre-adcs-clean --description "Bare pki01, pre-AD CS"
```

The second snapshot happens at the end of Phase 3 (callout there).

Verify Praxova is running cleanly with the internal CA before starting. We want
a known-good baseline to compare against.

```bash
cd /home/alton/projects/praxova-agent-framework
docker compose ps                          # all healthy
curl -sk https://localhost:5001/api/health/ | jq
docker compose logs --tail=50 agent-helpdesk-01 | grep -E "ERROR|FAIL"
```

Pull the current Praxova internal CA fingerprint so we can confirm the swap
later:

```bash
docker compose exec admin-portal openssl x509 \
    -in /app/data/certs/ca.pem -noout -fingerprint -sha256
```

Save that string somewhere — you'll compare it to the AD CS root later.

---

## 4. Phase 1 — Install AD CS on pki01

**Why:** We need an issuing CA on the lab domain that behaves enough like a
customer's AD CS to surface the same integration questions.

RDP into `pki01` as a Domain Admin and run:

```powershell
# Install the AD CS role + Web Enrollment + management tools
Install-WindowsFeature -Name `
    AD-Certificate, `
    ADCS-Cert-Authority, `
    ADCS-Web-Enrollment `
    -IncludeManagementTools

# Configure as Enterprise Root CA
Install-AdcsCertificationAuthority `
    -CAType EnterpriseRootCA `
    -CACommonName "Montanifarms Root CA" `
    -CryptoProviderName "RSA#Microsoft Software Key Storage Provider" `
    -KeyLength 4096 `
    -HashAlgorithmName SHA256 `
    -ValidityPeriod Years `
    -ValidityPeriodUnits 10 `
    -DatabaseDirectory "C:\Windows\system32\CertLog" `
    -LogDirectory "C:\Windows\system32\CertLog" `
    -Force

# Install the web enrollment site (gives us http://pki01/certsrv)
Install-AdcsWebEnrollment -Force
```

Verify:

```powershell
Get-Service CertSvc                                    # should be Running
certutil -ping                                         # should return success
Get-WindowsFeature *cert*                              # all installed/checked
```

Browse to `http://pki01.montanifarms.com/certsrv` from any domain machine — you
should see the Microsoft Active Directory Certificate Services welcome page.

**What just happened (the why):** AD CS installed itself, generated a
self-signed root cert (10 year, RSA 4096), and because it's an Enterprise CA
joined to the domain, it published the root cert into AD's
`Configuration\Services\Public Key Services\Certification Authorities`
container. Group Policy auto-distributes it as a trusted root to every
domain-joined machine on next refresh — so `dc01`, `tool01`, and any other
domain member already trust this CA without us doing anything else. Web
Enrollment installed an IIS site at `/certsrv` on `pki01` that accepts CSRs
over HTTP. The Web Enrollment site is the manual enrollment endpoint we'll use
from non-domain hosts (Linux containers).

**Take the second snapshot now:**

```powershell
qm snapshot <pki01-vmid> post-adcs-baseline --description "AD CS installed, pre-Praxova work"
```

This is the rollback point you'll use for any future "undo Praxova lab" work.

---

## 5. Phase 2 — Configure CDP and AIA for HTTP Publishing

**Why this matters:** AD CS by default publishes CDP and AIA URLs that point
to LDAP (`ldap://pki01/CN=...`). LDAP CDP works fine for Windows hosts but is
painful for Linux/.NET-on-Linux/Python validators. We need HTTP URLs in the
issued certs. This is the single most important config step in the entire
lab — get this wrong and your containers can't validate revocation.

On `pki01`, in PowerShell:

```powershell
# Set CDP — HTTP first, then keep LDAP as a fallback for Windows clients
$caName = "Montanifarms Root CA"
$server = "pki01.montanifarms.com"

# Wipe existing CDP entries and set new ones
$cdpUrls = @(
    "1:C:\Windows\system32\CertSrv\CertEnroll\<CaName><CRLNameSuffix><DeltaCRLAllowed>.crl",
    "65:http://$server/CertEnroll/<CaName><CRLNameSuffix><DeltaCRLAllowed>.crl",
    "79:ldap:///CN=<CATruncatedName><CRLNameSuffix>,CN=<ServerShortName>,CN=CDP,CN=Public Key Services,CN=Services,<ConfigurationContainer><CDPObjectClass>"
)
# The leading number is a bitmask:
#   1  = publish CRL to this location (file path only)
#   65 = include in CDP extension of issued certs + include in CRLs
#   79 = include in CDP + include in CRLs + publish CRLs + publish delta CRLs (LDAP)
# Order matters in some validators — first reachable wins.

certutil -setreg CA\CRLPublicationURLs "$($cdpUrls -join '\n')"

# Same idea for AIA
$aiaUrls = @(
    "1:C:\Windows\system32\CertSrv\CertEnroll\<ServerDNSName>_<CaName><CertificateName>.crt",
    "2:http://$server/CertEnroll/<ServerDNSName>_<CaName><CertificateName>.crt",
    "3:ldap:///CN=<CATruncatedName>,CN=AIA,CN=Public Key Services,CN=Services,<ConfigurationContainer><CACertificateObjectClass>"
)
certutil -setreg CA\CACertPublicationURLs "$($aiaUrls -join '\n')"

Restart-Service CertSvc

# Force a CRL publish so the file actually exists
certutil -CRL
```

Test from the Praxova dev workstation (Linux):

```bash
curl -v "http://pki01.montanifarms.com/CertEnroll/" 2>&1 | head -20
# Should return a directory listing OR at minimum HTTP 200/403 (if dir browsing
# is off, that's fine — we just need 200 on the actual file URLs)

# Test the CRL itself
curl -sI "http://pki01.montanifarms.com/CertEnroll/Montanifarms%20Root%20CA.crl"
# Expect: 200 OK, Content-Type: application/pkix-crl
```

If those return 200, the HTTP publishing path is healthy.

**A note for the architecture form:** the customer's CDP URL pattern is
exactly the question we're trying to answer for them. Whatever pattern shows
up in our lab certs (`http://<ca-host>/CertEnroll/<CaName>...crl`) is what
their firewall team needs to allow outbound from each Praxova component.

---

## 6. Phase 3 — Allow SAN in CSR (lab only)

**Why:** When we submit CSRs from Linux containers (no AD computer account, no
template auto-enrollment), AD CS by default will **not** honor SAN attributes
in the CSR — it builds the cert with just the CN. Our portal needs SANs for
multiple DNS names and IP addresses, so we have to flip the
`EDITF_ATTRIBUTESUBJECTALTNAME2` flag.

```powershell
certutil -setreg policy\EditFlags +EDITF_ATTRIBUTESUBJECTALTNAME2
Restart-Service CertSvc
```

**Plain-language risk:** this flag means any authenticated user submitting a
CSR can include any SAN they want, and the CA will issue it. In production,
that's why this flag stays off and you build templates that lock SANs to
patterns. **For our lab, it's fine, but flag it as a customer-conversation
item** — the customer will likely insist on a proper template that locks
SANs to e.g. `*.praxova.<customerdomain>`.

---

## 7. Phase 4 — Generate CSRs from Praxova Components

We're doing this manually for the lab. In production, the portal will do it.

### 7a. Portal cert CSR

On the dev workstation (the Docker host):

```bash
mkdir -p /tmp/adcs-lab && cd /tmp/adcs-lab

# Portal cert — needs SANs matching how it's accessed
cat > portal.cnf <<EOF
[req]
distinguished_name = req_dn
req_extensions = req_ext
prompt = no

[req_dn]
CN = praxova-admin-portal

[req_ext]
subjectAltName = @alt
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth

[alt]
DNS.1 = praxova-admin-portal
DNS.2 = admin-portal
DNS.3 = localhost
DNS.4 = praxova-portal.montanifarms.com
IP.1  = 127.0.0.1
IP.2  = 10.0.0.10
EOF

openssl req -new -newkey rsa:2048 -nodes \
    -keyout portal-key.pem \
    -out portal.csr \
    -config portal.cnf

# Sanity check — confirm SANs are in the CSR
openssl req -in portal.csr -noout -text | grep -A1 "Subject Alternative"
```

### 7b. Tool server cert CSR

```bash
cat > toolserver.cnf <<EOF
[req]
distinguished_name = req_dn
req_extensions = req_ext
prompt = no

[req_dn]
CN = tool01.montanifarms.com

[req_ext]
subjectAltName = @alt
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth

[alt]
DNS.1 = tool01.montanifarms.com
DNS.2 = tool01
IP.1  = 10.0.0.201
EOF

openssl req -new -newkey rsa:2048 -nodes \
    -keyout toolserver-key.pem \
    -out toolserver.csr \
    -config toolserver.cnf
```

### 7c. Agent client cert CSR

```bash
# Note: clientAuth EKU only — agent never serves TLS, only consumes
cat > agent-client.cnf <<EOF
[req]
distinguished_name = req_dn
req_extensions = req_ext
prompt = no

[req_dn]
CN = agent-helpdesk-01

[req_ext]
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = clientAuth
EOF

openssl req -new -newkey rsa:2048 -nodes \
    -keyout agent-client-key.pem \
    -out agent-client.csr \
    -config agent-client.cnf
```

---

## 8. Phase 5 — Submit CSRs to AD CS

Two paths. Web enrollment is more visual; certreq is more scriptable. Both
work — pick what suits the moment.

### Option A: Web Enrollment (browser-based)

1. From a Windows machine, browse to `http://pki01.montanifarms.com/certsrv`
   (use Edge in IE mode — modern Edge sometimes refuses)
2. Authenticate as a domain user
3. **Request a certificate** → **advanced certificate request** →
   **Submit a certificate request by using a base-64-encoded CMC or PKCS #10
   file...**
4. Paste the contents of `portal.csr` into the request box
5. Certificate Template: **Web Server**
6. Submit
7. Download as **Base 64 encoded** → save as `portal.cer`
8. Also click **Download certificate chain** → save as `portal-chain.p7b`
9. Repeat for `toolserver.csr`
10. For `agent-client.csr`, choose template **User** if available, or **Web
    Server** if not (we'll fix the EKU later if it doesn't work)

### Option B: certreq.exe (from any domain-joined Windows host)

Faster to script. Run from a Windows admin shell:

```cmd
REM Submit CSR — outputs the issued cert
certreq -submit -config "pki01.montanifarms.com\Montanifarms Root CA" ^
    -attrib "CertificateTemplate:WebServer" ^
    portal.csr portal.cer

REM Get the full chain as PKCS#7
certreq -retrieve -config "pki01.montanifarms.com\Montanifarms Root CA" ^
    <RequestId> portal.cer portal-chain.p7b
```

The Request ID prints when the cert is issued. Issued certs persist in the CA
database — `certutil -view` shows them all.

### 8d. Also grab the root CA cert

We'll need it for trust import.

```cmd
certutil -ca.cert -config "pki01.montanifarms.com\Montanifarms Root CA" ^
    rootca.cer
```

Or download from `http://pki01.montanifarms.com/CertEnroll/`.

---

## 9. Phase 6 — Convert and Stage Files

Microsoft tools produce DER-encoded `.cer` files and PKCS#7 `.p7b` chains.
.NET and Linux tooling want PEM. Convert everything before installing.

```bash
cd /tmp/adcs-lab
# Convert single cert files
openssl x509 -in portal.cer -out portal-cert.pem -outform PEM
openssl x509 -in toolserver.cer -out toolserver-cert.pem -outform PEM
openssl x509 -in agent-client.cer -out agent-client-cert.pem -outform PEM
openssl x509 -in rootca.cer -out rootca.pem -outform PEM

# If chains came as P7B, extract the intermediate(s)
openssl pkcs7 -inform DER -in portal-chain.p7b -print_certs -out portal-chain.pem

# Verify each issued cert against the root
openssl verify -CAfile rootca.pem portal-cert.pem
openssl verify -CAfile rootca.pem toolserver-cert.pem
openssl verify -CAfile rootca.pem agent-client-cert.pem

# Check the SANs and EKUs landed correctly
openssl x509 -in portal-cert.pem -noout -text | grep -A1 -E "Alternative|Extended Key"
```

Each `openssl verify` should say `OK`. If any say "unable to get local issuer
certificate," the chain isn't right — usually means there was an intermediate
that needs to be extracted from the P7B and concatenated to `rootca.pem`.

---

## 10. Phase 7 — Trust the AD CS Root in Praxova

**Why:** Right now, every Praxova component trusts the internal Praxova CA.
We need them to also trust the Montanifarms Root CA so the new certs validate.
We are *adding* trust, not replacing — that comes later.

### 10a. Portal container (Linux)

The portal already has `TrustedCertificateStore` and an "Imported Trusts" UI.
For the lab, we'll bypass the UI and copy directly to the data volume.

```bash
# Copy the AD CS root into the portal's trusted-certs directory
docker cp /tmp/adcs-lab/rootca.pem \
    praxova-admin-portal:/app/data/trusted-certs/montanifarms-root.pem

# Trigger a trust restore (or just restart the portal)
docker restart praxova-admin-portal

# Verify the OS trust store now contains it
docker compose exec admin-portal \
    awk -v cmd='openssl x509 -noout -subject' '/BEGIN/{close(cmd)};{print | cmd}' \
    /etc/ssl/certs/ca-certificates.crt | grep -i montanifarms
```

### 10b. Tool server (Windows)

```powershell
# From a host with SMB access to tool01, copy the cert over
Copy-Item -Path .\rootca.pem `
    -Destination "\\tool01\C$\Program Files\Praxova\ToolServer\certs\customer-root.pem"

# Import into Windows trusted root store on tool01
Invoke-Command -ComputerName tool01 -ScriptBlock {
    Import-Certificate `
        -FilePath "C:\Program Files\Praxova\ToolServer\certs\customer-root.pem" `
        -CertStoreLocation Cert:\LocalMachine\Root
}
```

### 10c. Agent container (Linux)

The agent's `docker-entrypoint.sh` builds its trust bundle at startup from the
portal CA + system CAs. We need to add the Montanifarms root to that bundle.
Two options:

- **Quick lab hack:** mount the rootca.pem and prepend it to the bundle
  manually after entrypoint runs. This is the path of least resistance for
  the lab.
- **Proper:** modify `docker-entrypoint.sh` to also fetch additional trust
  bundles from the portal's `/api/pki/trust-bundle` endpoint. The portal
  already has `TrustedCertificateStore` for this — the endpoint just needs
  to include imported trusts in its response.

For the lab, do the quick hack:

```bash
docker cp /tmp/adcs-lab/rootca.pem \
    praxova-agent-helpdesk-01:/tmp/montanifarms-root.pem

docker exec praxova-agent-helpdesk-01 sh -c \
    'cat /tmp/montanifarms-root.pem >> /tmp/combined-ca-bundle.pem'

docker restart praxova-agent-helpdesk-01
```

The "proper" fix is one of the line items we capture in Phase 9.

---

## 11. Phase 8 — Install Issued Certs

### 11a. Portal cert

```bash
# Drop the new cert + key into the portal's data volume
docker cp portal-cert.pem  praxova-admin-portal:/app/data/certs/portal-cert.pem
docker cp portal-key.pem   praxova-admin-portal:/app/data/certs/portal-key.pem

# Set restrictive permissions on the key
docker compose exec admin-portal chmod 600 /app/data/certs/portal-key.pem

docker restart praxova-admin-portal
```

Verify the served cert chain is now from AD CS:

```bash
openssl s_client -connect localhost:5001 -showcerts < /dev/null 2>/dev/null \
    | openssl x509 -noout -issuer -subject
# Expect: issuer=Montanifarms Root CA
```

**Caveat:** the portal startup code in `Program.cs` calls
`pkiService.NeedsRenewalAsync(portalCertName)` and will *overwrite* our
manually placed cert with a fresh internal-CA-issued one if it thinks the
existing record is missing. We need to verify whether the existing
`IssuedCertificates` record for `admin-portal` is still considered valid (its
`NotAfter` is in the future). If it is, the startup code will skip issuance.
If not, we need to suppress that path during the lab — easiest way is to set
`PRAXOVA_SKIP_AUTO_ISSUE=true` (a flag that doesn't exist yet — needs adding,
or use the dirtier approach of pre-seeding the IssuedCertificates table).
**Capture this as a needed code change.**

### 11b. Tool server cert

Do this by hand, not with `tool-server/dotnet/scripts/configure-toolserver.ps1`:
that script always has the portal CA issue a new cert and rewrites `ca.pem` from
the portal's trust bundle, so re-running it would undo this step. Copy the files to
`tool01:C:\Program Files\Praxova\ToolServer\certs\` as
`toolserver-cert.pem` / `toolserver-key.pem`, and restart the
`PraxovaToolServer` service. Don't forget to also copy the AD CS root over as
the `ca.pem` the tool server uses for *agent client cert* validation:

```powershell
# On tool01
Stop-Service PraxovaToolServer
# Replace the three files
Copy-Item ... -Path "C:\Program Files\Praxova\ToolServer\certs\toolserver-cert.pem"
Copy-Item ... -Path "C:\Program Files\Praxova\ToolServer\certs\toolserver-key.pem"
Copy-Item ... -Path "C:\Program Files\Praxova\ToolServer\certs\ca.pem"
Start-Service PraxovaToolServer
```

The tool server's `Program.cs` reads `certs/ca.pem` as the trust anchor for
mTLS client cert validation — that file *must* be the AD CS root, otherwise
the agent's new AD-CS-issued client cert won't be accepted.

### 11c. Agent client cert

The agent fetches its client cert from the portal at startup
(`/api/pki/certificates/agent/<name>`). For the lab, we'll bypass that —
mount the AD-CS-issued cert directly:

```bash
docker cp agent-client-cert.pem \
    praxova-agent-helpdesk-01:/tmp/praxova/agent-client.crt
docker cp agent-client-key.pem \
    praxova-agent-helpdesk-01:/tmp/praxova/agent-client.key

docker exec praxova-agent-helpdesk-01 chmod 600 /tmp/praxova/agent-client.key
docker restart praxova-agent-helpdesk-01
```

Note this overwrites whatever the entrypoint fetched. After restart, the
entrypoint will refetch from the portal and clobber our files. Either:
- Stub `PRAXOVA_API_KEY` to empty so the entrypoint skips the fetch, OR
- Modify the entrypoint to skip if `AGENT_CLIENT_CERT` already exists

The cleanest "production" answer is for the portal endpoint to know which CA
issued the cert and return the right one. **Capture as needed code change.**

---

## 12. Phase 9 — End-to-End Validation

Smoke test: we want to see a complete ticket flow with all TLS using AD-CS
certs.

```bash
# 1. Portal health (uses AD CS server cert + portal self-call trust)
curl -sk https://localhost:5001/api/health/ | jq

# 2. Tool server health from agent perspective (mTLS handshake)
docker compose exec agent-helpdesk-01 curl -sv \
    --cacert /tmp/combined-ca-bundle.pem \
    --cert /tmp/praxova/agent-client.crt \
    --key /tmp/praxova/agent-client.key \
    https://tool01.montanifarms.com:8443/api/v1/health 2>&1 | grep -E "Certificate|HTTP/|issuer"

# 3. End-to-end ticket
cd /home/alton/projects/praxova-agent-framework
make seed-tickets SNOW_INSTANCE=https://<instance>.service-now.com SNOW_GROUP="<assignment group>" \
     SHARE_HOST=dc01.montanifarms.com CASES=pw-reset-named-user   # env-setup/seed-tickets/README.md

# 4. Watch the agent process them
docker compose logs -f agent-helpdesk-01 | grep -E "Processing ticket|tool server|TLS|cert"
```

**Capture in your findings doc:**
- Full TLS handshake details from the curl `-v` output
- Issuer DN of every cert in every chain
- Any TLS warnings or errors in container logs
- Total time for a password reset ticket vs. baseline

---

## 13. Phase 10 — Revocation Tests

This is the part we're most uncertain about.

### 13a. Baseline — flip revocation to Online

The four code locations identified in the audit (see commit history) have
`RevocationMode = NoCheck`. For the test, we need them set to `Online`. For
the lab, do this with a small patch + rebuild rather than a permanent change:

```csharp
// In Praxova.Admin.Web/Program.cs and tool-server/dotnet/.../Program.cs
// Change all four occurrences:
customChain.ChainPolicy.RevocationMode = X509RevocationMode.Online;
customChain.ChainPolicy.RevocationFlag  = X509RevocationFlag.EntireChain;
```

Rebuild and redeploy:
```bash
docker compose build admin-portal
docker compose up -d admin-portal
# Tool server: rebuild on build01 + redeploy as normal
```

### 13b. Confirmed-revoked test

```powershell
# On pki01, find the agent client cert request ID
certutil -view -restrict "CommonName=agent-helpdesk-01" -out RequestID

# Revoke it
certutil -revoke <RequestID> 1   # 1 = key compromise

# Force a fresh CRL publish so revocation takes effect immediately
certutil -CRL
```

Wait for the CRL cache TTL on the portal/tool server side (usually a few
minutes; clear cache by restarting if impatient), then run the agent → tool
server health check from 12.2 again. **Expectation: TLS handshake fails with
a revocation error.** If it succeeds, revocation isn't being checked properly
— that's a finding.

### 13c. Responder-unreachable test (soft-fail vs strict)

Add a firewall rule on the dev workstation (or on `tool01`) blocking outbound
to pki01:80. Restart the portal/tool server to clear any cached CRL. Try a
ticket flow.

- **If `RevocationMode = Online`** (default), expectation is soft-fail —
  the cert is still accepted. Document the exact .NET behavior: log the
  `chain.ChainStatus` array. Look for `RevocationStatusUnknown` and
  `OfflineRevocation`.
- **For strict behavior**, you have to inspect `ChainStatus` after
  `chain.Build()` and treat any `RevocationStatusUnknown` as a failure. This
  is a code change, not a config flag. Capture as a finding.

### 13d. OCSP test (if the customer requires OCSP)

Stand up the AD CS Online Responder role on `pki01` and configure it. Then
add an OCSP URL to the AIA list in Phase 5. Repeat 12.b and 12.c using
OCSP instead of CRL. Worth doing if the customer's PKI team confirms they
have an OCSP responder.

---

## 14. Phase 11 — Findings & Code-Change Backlog

Capture in `docs/security-phases/AD-CS-LAB-FINDINGS.md` (new doc):

1. CDP/AIA URL patterns observed in issued certs
2. Whether HTTP-based revocation worked from Linux containers
3. Whether HTTP-based revocation worked from `tool01`
4. Behavior under responder-unreachable (soft-fail vs strict)
5. Whether SAN-in-CSR worked (likely yes with `EDITF_ATTRIBUTESUBJECTALTNAME2`)
6. Whether the agent client cert (clientAuth-only EKU) worked through mTLS
7. Time impact of revocation checking on each TLS handshake

Code changes the lab surfaced (likely list — confirm during execution):

- [ ] Add a flag to disable internal-CA auto-issuance/renewal when external
      certs are in use (`PraxovaSettings:CertificateMode = External`)
- [ ] `IInternalPkiService` needs a sibling for "track external certs but
      don't issue them" — i.e., let the renewal monitor *warn* about expiring
      certs without trying to issue replacements
- [ ] `TrustedCertificateStore` PEM serving via `/api/pki/trust-bundle`
      should include all imported trusts, not just the internal CA, so the
      agent entrypoint gets the customer root automatically
- [ ] Agent's `docker-entrypoint.sh` cert fetch endpoint should be skippable
      when the cert is provided via mount
- [ ] Four `RevocationMode = NoCheck` sites should become configurable
      (per-environment) with sensible defaults
- [ ] Add `RevocationStatusUnknown` post-validation handling for strict mode
- [ ] Portal UI for CSR generation + cert upload (the productized version of
      this lab's manual steps)

---

## 15. Phase 12 — Rollback / Cleanup

When done with the lab, return Praxova to the internal-CA baseline.
**AD CS is shared infrastructure** — this rollback explicitly does not
uninstall the CA or revert `pki01`, because other lab workstreams (e.g.,
Horizon MFA / certificate-based authentication) depend on it.

### 15a. Praxova side — full reset to internal CA

```bash
cd /home/alton/projects/praxova-agent-framework
docker compose down
docker volume rm praxova-admin-data    # full reset to internal CA on next start
docker compose up -d --build
# Re-run the full deploy sequence from DEV-QUICKREF.md section 10
```

This wipes the Praxova database and regenerates the internal CA. None of this
touches AD CS.

### 15b. Reset tool server cert provisioning

Re-run `tool-server/dotnet/scripts/configure-toolserver.ps1` on `tool01` (or
`null_resource.toolserver_configure` in `infra/opentofu/docker-bootstrap`) to put
an internal-CA-issued cert back. This replaces `toolserver-cert.pem`,
`toolserver-key.pem` and `ca.pem` in the tool server's `certs\` directory with
internal-CA versions and, because the database was wiped, re-registers the tool
server and creates its new portal API key.

### 15c. Revoke the AD-CS-issued Praxova certs (good hygiene)

While the certs we issued for Praxova are no longer in use, leaving them
unrevoked in the CA database is sloppy. From `pki01`:

```powershell
# Find each Praxova cert
certutil -view -restrict "CommonName=praxova-admin-portal" -out "RequestID,NotAfter"
certutil -view -restrict "CommonName=tool01.montanifarms.com" -out "RequestID,NotAfter"
certutil -view -restrict "CommonName=agent-helpdesk-01"     -out "RequestID,NotAfter"

# Revoke each by request ID
certutil -revoke <RequestID> 5    # 5 = cessationOfOperation
certutil -CRL
```

Reason code 5 (`cessationOfOperation`) is appropriate — these certs are no
longer in use, but they weren't compromised.

### 15d. Optional — clean up trust imports in Praxova

Since 15a wipes the Praxova database, this is automatic. But if you
*didn't* do the full reset and only want to remove the AD CS root from
Praxova's trust store:

```bash
# In the portal UI: Settings → Trusted Certificates → remove "Montanifarms Root CA"
# Or directly:
docker compose exec admin-portal sh -c \
    'rm -f /app/data/trusted-certs/*montanifarms* && update-ca-certificates'
```

### What this rollback does NOT touch

- AD CS install on `pki01` — left running for other workstreams
- CDP/AIA configuration on `pki01` — same
- The `EDITF_ATTRIBUTESUBJECTALTNAME2` flag — left set; remove only when no
  active workstream needs it (or before any production-mirror testing)
- The `pre-adcs-clean` and `post-adcs-baseline` snapshots on `pki01` —
  retained as rollback points

### Nuclear option (only if absolutely needed)

If you genuinely need to undo AD CS entirely — for example, if both this lab
and the Horizon work are abandoned — revert `pki01` to the `pre-adcs-clean`
snapshot. **Do not do this if any other lab work has been done against the
CA.** That snapshot pre-dates everything; reverting destroys all CA state and
all certs ever issued.

---

## Appendix A — Useful certutil/OpenSSL Commands

```bash
# Inspect a cert
openssl x509 -in <cert.pem> -noout -text
openssl x509 -in <cert.pem> -noout -subject -issuer -dates -ext subjectAltName

# Inspect a CSR
openssl req -in <csr.pem> -noout -text

# Pull cert from a live endpoint
openssl s_client -connect host:port -showcerts < /dev/null

# Verify a chain
openssl verify -CAfile root.pem -untrusted intermediates.pem leaf.pem

# Inspect a CRL
openssl crl -in <crl.pem> -noout -text -inform DER  # AD CS CRLs are DER
curl -s http://pki01/CertEnroll/Foo.crl | openssl crl -inform DER -noout -text

# OCSP query (manual)
openssl ocsp -issuer issuer.pem -cert leaf.pem -url http://ocsp.example.com
```

```powershell
# AD CS — list issued certs
certutil -view

# Show a specific cert in DB
certutil -view -restrict "RequestID=<id>"

# Force CRL publish
certutil -CRL

# Check CA health
certutil -ping
certutil -getreg CA\CRLPublicationURLs
certutil -getreg CA\CACertPublicationURLs

# Revoke
certutil -revoke <RequestID> <Reason>
# Reasons: 0=Unspecified 1=KeyCompromise 2=CACompromise 3=AffiliationChanged
#          4=Superseded 5=CessationOfOperation 6=CertificateHold
```

---

## Appendix B — When Things Go Wrong

| Symptom | Likely cause | Check |
|---|---|---|
| `unable to get local issuer certificate` | Chain incomplete | Did you concatenate intermediates into the trust file? |
| `certificate has expired` after issuance | Clock skew DC ↔ Linux host | Check `timedatectl` and `w32tm /query /status` |
| TLS handshake hangs at "starting client certificate exchange" | mTLS misconfig | Tool server's `ca.pem` not the AD CS root |
| Revocation check times out | CDP URL not reachable | `curl -v <CDP URL>` from inside the container |
| `chain.Build()` returns false silently | Missing trust anchor | Inspect `chain.ChainStatus` after Build |
| AD CS issues cert without SANs | `EDITF_ATTRIBUTESUBJECTALTNAME2` not set, or template strips them | Re-check Phase 6, then `openssl x509 -noout -text` on the issued cert |

---

*End of runbook. Update with findings as the lab progresses.*
