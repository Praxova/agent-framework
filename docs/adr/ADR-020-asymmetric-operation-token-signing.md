# ADR-020: Asymmetric Operation-Token Signing, Separate from the Session Key

**Status**: Proposed
**Date**: 2026-12-11
**Decision Makers**: Alton
**Depends On**: ADR-014 (internal PKI), ADR-015 (secrets store), ADR-016 (mTLS plus operation token on the agent → tool server path)
**Related**: ADR-013 (approvals; tokens carry the `apr` claim), `docs/security-phases/PHASE-3-OPERATION-TOKENS.md` (where the key was first shared)

---

## 1. Problem Statement

The portal signs two kinds of JWT with **one HMAC-SHA256 key**:

| Token | Signed in | Key | Accepted by |
|-------|-----------|-----|-------------|
| Portal session JWT (`Role` claim, issuer/audience `PraxovaAdmin` by default) | `Praxova.Admin.Infrastructure/Services/JwtTokenService.cs` | `IJwtKeyManager.GetSigningKey()` | the portal (`AddJwtBearer` in `Praxova.Admin.Web/Program.cs`, key set at startup and in `SystemEndpoints.ConfigureJwtSigningKey`) |
| Operation token (5 min, `cap`/`target`/`ts_url`/`jti`, issuer `praxova-portal`, `kid: prx-optoken-v1`) | `Praxova.Admin.Web/Services/OperationTokenService.cs` | the same `GetSigningKey()` | every tool server (`Praxova.ToolServer/Services/OperationTokenValidator.cs`) |

Because HMAC is symmetric, every verifier must hold the signing key. The key leaves the portal through
`GET /api/authz/signing-key/export` (`Endpoints/AuthzEndpoints.cs`, Admin role, via
`OperationTokenService.ExportSigningKeyForProvisioning()`). `tool-server/dotnet/scripts/configure-toolserver.ps1`
(step 6) writes it to `certs\token-signing-key.json` on every tool server. The tool server loads it in `Program.cs`
(`ToolServer:OperationToken:TokenSigningKeyPath` or `SigningKeyBase64`).

**Consequence:** anyone who can read that file can sign a portal session JWT with `Role=Admin`, using the
default issuer and audience. That includes an administrator of a tool server host, malware on it, a backup, or a VM
snapshot of it. With that JWT they hold the whole portal: credentials (ADR-015), the CA (ADR-014), approvals
(ADR-013) and agent configuration. With the same key they can also mint operation tokens for any tool server.
A tool server is a Windows member server, and the whole point of the design is that it holds less than the portal.
Today it holds the portal's crown key. A security-reviewer pass found this on 2026-12-11, and it was confirmed in
the code.

While tracing it, three more weaknesses on the same path turned up. They decide whether the fix actually works:

1. **Any authenticated caller can mint operation tokens.** `POST /api/authz/operation-token` is `[Authorize]`
   only and trusts `agent_name` from the request body. A tool server's own API key (`UserRole.ToolServer`, sent
   by the heartbeat), a Viewer login or any agent key can ask for a token in another agent's name for any
   registered tool server. Separating the keys alone would **not** stop a compromised tool server from getting
   operation tokens.
2. **The tool server fails open.** If no signing key is configured or the key file is missing, `Program.cs`
   registers no `OperationTokenValidator`. The token middleware then logs a warning and **lets the request
   through** ("degraded mode"). An upgrade that removes or renames the key file would silently turn token checks off.
3. **The portal's TLS identity is not pinned on the tool server.** The tool server's portal client
   (`CreatePortalHttpHandler` in `Praxova.ToolServer/Program.cs`) and `configure-toolserver.ps1` accept any
   certificate that chains to the Praxova CA. They check neither the host name nor the EKU. Any agent client
   certificate does chain to that CA (verified in a scratch test, §3.3). So a key fetched from the portal over
   that channel is only as trustworthy as the least-trusted certificate holder on the network.

## 2. Decision

1. **Operation tokens get their own key pair: ECDSA P-256, JWS `ES256`.** The portal alone holds the private
   key. Tool servers receive only public keys, so they can verify tokens but cannot sign them. The session JWT
   key stays HMAC and stays inside the portal; it is **never exported again**.
2. **The private key is a secret of the ADR-015 store.** It is encrypted with the KEK in `SystemSecrets`, the way
   `jwt-signing-key` and the CA key already are, and it is unavailable while the portal is sealed.
3. **Each public key is certified by the Praxova internal CA** (ADR-014): a leaf certificate with EKU
   `id-kp-jwt` (`1.3.6.1.5.5.7.3.37`, RFC 9509) and key usage `digitalSignature` only. A tool server trusts a key
   only if its certificate chains to the `ca.pem` it already pins. Key authenticity therefore does not depend on
   the portal TLS channel (weakness 3).
4. **`kid` is the RFC 7638 JWK thumbprint of the key.** Tool servers recompute it from the certificate. They
   accept only `ES256`, look keys up by exact `kid`, and never use key material carried in a token header.
5. **Distribution is a JWK Set at `GET /api/authz/keys`.** It replaces the metadata stub there.
   `GET /api/authz/signing-key/export` is **removed**. Tool servers fetch the set themselves at startup, every
   5 minutes and when they see an unknown `kid`. `configure-toolserver.ps1` writes only a verified copy of that
   public set; it writes no secret any more.
6. **Keys rotate automatically** with overlap (§3.4). An administrator can also force an emergency rotation.
7. **Tool servers fail closed.** Without a verified key, token-protected endpoints answer 503. The degraded
   "allow" mode is deleted (weakness 2).
8. **Only an agent can obtain an operation token, and only in its own name** (weakness 1):
   `POST /api/authz/operation-token` requires the Agent role. The caller's `agent_id` claim must name the agent
   in the request.
9. **Migration is a single cut-over (no dual-algorithm period).** On first start, the new portal creates the
   operation-token key and **rotates the session JWT key** in the same transaction. That alone makes every
   copy of the exported key worthless. Tool servers are then upgraded and reconfigured (§3.6).

### Alternatives considered

| Option | Verdict |
|--------|---------|
| **Separate HMAC key for operation tokens** | Rejected. It stops session forgery, but every tool server can still forge operation tokens for every other tool server, and the key is still a secret to distribute. |
| **One HMAC key per tool server** | Rejected. It limits forgery to the server itself, but keeps secret distribution, adds per-server key state and rotation, and is more complex than asymmetric signing. |
| **RS256** | Workable, but tokens and keys are larger. ES256 is supported by .NET, Windows CNG and PyJWT (for the Python and Horizon tool servers later). |
| **EdDSA (Ed25519)** | Rejected for now: `System.Security.Cryptography` and Microsoft.IdentityModel do not support it out of the box. |
| **Public key pinned only at provisioning (no CA certificate, no refresh)** | Rejected. Every rotation would mean re-running `configure-toolserver.ps1` on every host, so in practice the key would never be rotated. |
| **Fetch the key set over TLS without a CA-issued certificate** | Rejected while weakness 3 exists. Anyone holding an agent certificate who can intercept the traffic could substitute a key. |
| **Also move session JWTs to an asymmetric key** | Not needed. Session JWTs are only verified by the portal itself. Out of scope. |

## 3. Design

### 3.1 Key generation and storage (ADR-015)

A new singleton `IOperationTokenKeyManager` (Core interface; Infrastructure implementation next to
`JwtKeyManager`) owns the keys.

- **Generation:** `ECDsa.Create(ECCurve.NamedCurves.nistP256)`. The private key is exported as PKCS#8
  (138 bytes) and encrypted with `IEncryptionService.Encrypt` (AES-256-GCM under the KEK, unsealed by the
  ADR-015 passphrase). The plaintext buffer is cleared afterwards, as `InternalPkiService` does for the CA key.
- **Rows:** two `SystemSecret` rows per key. This fits the existing schema (`Name` ≤ 100, unique; `Metadata` ≤ 2000):
  - `optoken-key-<kid>`: the encrypted private key. `Metadata` is JSON
    `{ "state": "pending|active|retired", "createdAt", "activatedAt", "retiredAt", "certThumbprint" }`.
  - `optoken-cert-<kid>`: the signer certificate PEM in plaintext (`Metadata = "plaintext"`, `Nonce` empty),
    the same pattern as `internal-ca-certificate` and the agent client certificates.
  - The certificate is also tracked in `IssuedCertificates` with `Usage = "jwt-signing"`, so it appears in the
    certificate health summary. `PkiEndpoints` reports `renewalMode = "auto"` for that usage.
- **Sealed portal:** the manager decrypts on load. Every signing call checks `IEncryptionService.IsConfigured`,
  so after `POST /api/v1/system/seal` no further token is issued. This is stricter than `JwtKeyManager` today,
  which keeps its key in memory after a seal. The JWK Set endpoint answers 503 while the keys are not loaded.
  Initialisation runs at startup (`Program.cs`, after PKI load) and in both `/initialize` and `/unseal`
  (`SystemEndpoints.cs`). Today those two paths do not load the PKI at all, so after a manual unseal the PKI stays
  uninitialised until restart; the implementation must fix that, because issuing the signer certificate needs the CA.
- **Never exported:** the interface has no method that returns private key bytes. Only `SignAsync`-style use and
  the public JWK Set leave the manager. There is no API, log line, audit row or error message that contains the
  private key.

### 3.2 Signer certificate (ADR-014)

`IInternalPkiService` gets `IssueOperationTokenSignerCertificateAsync(ECDsa publicKey)`. It returns a leaf with:

- subject `CN=praxova-operation-token-signer, O=Praxova`, SAN URI `urn:praxova:operation-token-signer`;
- `BasicConstraints` CA=false (critical), `KeyUsage` digitalSignature only (critical),
  `ExtendedKeyUsage` = `id-kp-jwt` **only** (critical);
- AKI linking to the CA, 90-day lifetime, random positive serial.

The CA is RSA and the leaf is EC, so the certificate is created with
`CertificateRequest.Create(caSubject, X509SignatureGenerator.CreateForRSA(caKey, Pkcs1), …)`. The
`Create(issuerCertificate, …)` overload throws `ArgumentException` on that key mismatch (verified). No other
issuance path can produce this EKU: `IssueCertificateInternalAsync` hard-codes serverAuth and
`IssueClientCertificateInternalAsync` hard-codes clientAuth. That is what makes the EKU a meaningful marker.

### 3.3 Tokens and validation

**Issuing** (`OperationTokenService`): the token is signed with `ECDsaSecurityKey` (active key) and
`SecurityAlgorithms.EcdsaSha256`. The header carries `alg: ES256`, `kid: <thumbprint>` and `typ: JWT`, and no
`x5c`/`jku`/`jwk`. The claims stay as they are (`jti`, `iss=praxova-portal`, `sub`, `cap`, `target`,
`target_type`, `ts_url`, `purpose=operation`, optional `ticket`/`wfe`/`apr`, `nbf`, `exp = nbf + 300 s`).
`ExportSigningKeyForProvisioning()` is deleted.

**Validating** (`OperationTokenValidator`). Checks marked **new** are tightenings; nothing is relaxed:

| Check | Today | After |
|-------|-------|-------|
| Algorithm | not restricted (whatever matches the symmetric key) | `ValidAlgorithms = ["ES256"]` only; HS256/none are rejected |
| Key selection | the single configured key | `IssuerSigningKeyResolver` by exact `kid` over the verified key set; `TryAllIssuerSigningKeys = false`; header-supplied keys ignored |
| Unknown `kid` | n/a | reject (`token_signature_invalid`), and trigger at most one key-set refresh per 30 s (agents cannot force a fetch storm) |
| Lifetime | `RequireExpirationTime`, skew 30 s | unchanged, plus **new**: `nbf` must be present and `exp − nbf ≤ 300 s` |
| Issuer | `praxova-portal` | unchanged |
| `purpose` | not checked | **new**: must equal `operation` |
| `cap` → endpoint | `CapabilityEndpointMap` prefix match | unchanged (the map is not widened) |
| `target` | compared only when both the claim and the request target are present; the body field is chosen by the token's unvalidated `target_type` | **new**: the claim must be present; the body field is chosen by the **endpoint** (`path` for the NTFS endpoints, `username` for the AD ones), not by the token; a missing request target is a rejection (`token_target_mismatch`) |
| `target_type` | caller-chosen at issuance, steers the tool server's body parsing | **new**: the portal derives it from the capability and ignores the request field; the tool server only checks that it matches the endpoint's kind |
| `ts_url` | compared when present | **new**: must be present, then compared as today |
| `jti` replay | `ConcurrentDictionary`, 360 s window, checked when present | **new**: must be present; window unchanged |

Replacing the key set must not replace the validator. The nonce cache lives in the singleton validator, and the
verified keys sit in a separate, atomically swapped `OperationTokenKeySet`. A rotation or refresh therefore
never forgets a consumed `jti`. The 360 s window still covers the longest a token can be accepted (300 s lifetime +
30 s skew).

The `target` and `target_type` rows close a bypass found during review of this ADR. Today an agent can request a
token for target X with `target_type=path` for `ad-password-reset`. It then sends a body with `username=<victim>`
and no `path`: the tool server reads no request target and skips the comparison (`Program.cs`, the
`tokenTargetType` peek before `validator.Validate`; `OperationTokenValidator.cs` step 3). Every endpoint in
`CapabilityEndpointMap` carries `username` or `path`, so requiring a request target breaks no mapped capability.

The scratch test (`System.IdentityModel.Tokens.Jwt` 8.19.2, .NET 10, Linux) confirmed the following:

- a correct ES256 token is accepted;
- an unknown `kid`, an HS256 token keyed with the public key bytes, and an ES256 token from another key under the
  right `kid` are all rejected;
- an ES256 token sent to today's HMAC-only tool server is rejected (`SecurityTokenSignatureKeyNotFoundException`);
- the signer certificate chains with an `id-kp-jwt` application policy, and an agent client certificate does not;
- without an application policy, the agent certificate chains fine (weakness 3).

**Chain building on Windows (CNG) is not tested yet.** That is Phase 2's first task.

### 3.4 Rotation and `kid`

`kid = base64url(SHA-256 RFC 7638 thumbprint of the public JWK)` (`JsonWebKey.ComputeJwkThumbprint()`). It is
unique per key, carries no meaning, and a tool server recomputes it. A key whose published `kid` does not match
the certificate's key is dropped.

States: `pending` (published, not signing) → `active` (signing; exactly one) → `retired` (published until every
token it signed has expired, then removed; **private key deleted when it stops being active**).

A background service runs every 15 minutes, which is cheap. It can be a new `OperationTokenKeyRotationService`
or an extension of `CertificateRenewalService`, which only runs daily. It skips its run while the portal is sealed.

- **Schedule:** when the active key is 60 days old (its certificate lives 90), create a `pending` key. Activate
  it once it has been published for **≥ 1 hour**, which is twelve tool-server refresh intervals. The previous
  key turns `retired`, and its private key row is deleted at that moment. It stays in the JWK Set for
  **10 minutes** (300 s lifetime + 30 s skew + margin), then disappears. Its certificate expires on its own.
- **Emergency:** `POST /api/authz/operation-token-keys/rotate` (Admin role) with `{ "immediate": true }`. It
  creates and activates a new key at once and drops the old one from the JWK Set immediately. Tool servers learn
  the new key from the unknown-`kid` refresh on the first new token. They stop accepting the old key at their
  next refresh (≤ 5 minutes) or restart. Tokens already signed with the old key stop working, which is the point.
- **Audit:** each step writes an `AuditEvent` through `AuditChainService`: `OperationTokenKeyCreated`,
  `OperationTokenKeyActivated`, `OperationTokenKeyRetired` and `SessionSigningKeyRotated` (new `AuditAction`
  values). `DetailsJson` holds the `kid`, certificate thumbprint and timestamps, never key material. The tool
  server logs each key set change with its `kid` values.

### 3.5 Distribution: what replaces `/signing-key/export`

**Portal.** `GET /api/authz/keys`, policy: roles `Admin` or `ToolServer`. It returns an RFC 7517 JWK Set of the
`pending`, `active` and still-published `retired` keys:

```json
{ "keys": [ { "kty": "EC", "crv": "P-256", "x": "…", "y": "…", "use": "sig", "alg": "ES256",
              "kid": "<thumbprint>", "x5c": ["<signer certificate, base64 DER>"] } ] }
```

Public keys are not secret. The role check only keeps the endpoint off the anonymous surface. Authenticity comes
from `x5c`, not from the caller or the channel. `GET /api/authz/signing-key/export` is deleted, so a call returns
404, and nothing replaces it.

**Tool server.** A new `OperationTokenKeySet` loader and an `OperationTokenKeyRefreshService` (hosted):

1. At startup, load `certs\operation-token-keys.json` (the seed or the last verified set), verify it (below) and
   use it. Then fetch from `{Portal:Url}/api/authz/keys` with the tool server's API key on the existing portal
   HttpClient. Refresh every 5 minutes and when an unknown `kid` arrives (rate-limited).
2. **Verify each JWK:**
   - `x5c[0]` chains to the pinned `certs\ca.pem` (`X509ChainTrustMode.CustomRootTrust`, revocation off as
     elsewhere, application policy `1.3.6.1.5.5.7.3.37`);
   - the leaf itself has an EKU extension containing `id-kp-jwt`, and `BasicConstraints` CA=false. A chain policy
     alone lets a certificate **without** an EKU pass, and the CA certificate has none;
   - the certificate is currently valid and its SAN URI is `urn:praxova:operation-token-signer`;
   - the key is EC P-256, `x`/`y` equal the certificate's key, and `kid` equals the recomputed thumbprint.
   Entries that fail are dropped and logged.
3. Replace the in-memory set atomically and write it back to `certs\operation-token-keys.json` (public; same
   restricted ACL as the rest of `certs\`, so a non-admin cannot even make the server reject good keys).
4. **If a refresh fails**, keep the last verified set. While the portal is unreachable it issues no new tokens
   anyway. A key drops out only when the portal stops publishing it or its certificate expires.

**Configuration** (`appsettings.json`, section `ToolServer:OperationToken`): `KeySetPath`
(default `certs/operation-token-keys.json`) and `KeyRefreshSeconds` (default 300). `SigningKeyBase64` and
`TokenSigningKeyPath` are removed from the shipped file. The MSI marks `appsettings.json` `NeverOverwrite`, so
upgraded hosts keep the old values. If either is still set, startup logs a warning that it is ignored, and the
key in it is never loaded. The defaults live in code, so an upgraded `appsettings.json` without the new keys works.

**`/api/v1/health`** gains `tokenValidation: "ready" | "unavailable"` and the active key's `kid` (public).
`configure-toolserver.ps1` and monitoring can then tell a server that would refuse every operation.

**`configure-toolserver.ps1`, step 6 replaced:**

- `GET /api/authz/keys` with the admin session. Verify every entry against the just-pinned CA with the same rules
  as the service, in the compiled C# helper that already exists for TLS pinning. Write the verified set to
  `certs\operation-token-keys.json`. If no entry verifies, fail.
- Delete `certs\token-signing-key.json` if present. To guard against an old binary failing open (§3.7), do this
  **only after** confirming that the installed `Praxova.ToolServer.dll` file version is at least the release that
  carries this ADR. Otherwise stop with "upgrade the MSI first".
- Step 7 sets `ToolServer:OperationToken:KeySetPath` and removes `TokenSigningKeyPath` and `SigningKeyBase64`
  from `appsettings.json`.
- Step 9 additionally requires `tokenValidation: "ready"` from the health endpoint.
- Step 1 makes `-CaFingerprint` **mandatory** unless the operator passes an explicit `-TrustCaOnFirstUse` switch.
  Today the CA is fetched over plain HTTP on 5000 and the fingerprint is optional, so an attacker on the network at
  provisioning time can substitute the CA. That would defeat every CA-based check in this ADR and expose the admin
  login the script sends next. The OpenTofu variable `toolserver_ca_fingerprint`
  (`infra/opentofu/docker-bootstrap/variables.tf`, default `""`) must then be set. It is the CA's SHA-256, which
  the portal logs at startup and the script prints.

The script then handles no signing secret at all. Its output already avoids secrets; the new step prints only `kid`
values.

**Agent.** No change. It forwards tokens without reading them. `POST /api/authz/operation-token` keeps its
request and response shape.

### 3.6 Who may request a token

`POST /api/authz/operation-token`: `RequireAuthorization(AuthorizationPolicies.RequireAgent)`, plus a check that
the caller's `agent_id` claim resolves to the agent named in `agent_name`. Otherwise the call returns 403
`agent_mismatch`, with an `OperationTokenDenied` audit row. This is the same fail-closed pattern as
`GET /api/pki/certificates/agent/{agentName}`. Both agent code paths (`agent/config/admin_client.py` and
`runtime/executors/execute.py`) already authenticate with the agent's API key.
**TODO (Alton):** confirm that no admin tool or test calls this endpoint with an admin session. The Python
`docs/testing/TEST-AUTOMATION-STRATEGY.md` examples will need an agent key.

### 3.7 Migration for already-provisioned tool servers

The order is chosen so that the exposure is closed by the portal upgrade alone. At no point does any component
accept requests without a valid token.

1. **Before:** stop the agent(s) (`docker compose stop agent` or equivalent). Tickets stay in ServiceNow and are
   picked up afterwards, rather than failing and escalating during the window.
2. **Upgrade the portal.** On first start (unsealed) it runs a one-time migration in two steps.
   - **Step A: rotate the session key.** This runs *before* `JwtKeyManager.InitializeAsync` and before the bearer
     options receive their key, at startup (`Program.cs`) and at `/initialize` and `/unseal`.
     - The trigger is a marker on the `jwt-signing-key` row itself (`Metadata` tag `adr020-rotated`).
     - That row is replaced with a fresh 64-byte key, `RotatedAt` and the marker set, in one `SaveChanges`. A
       crash cannot leave a "migrated" marker beside the old key.
     - The process can therefore never load the exported key, and no in-memory copy has to be swapped. If an
       implementation ever rotates after initialisation, it must replace `JwtKeyManager`'s cached key **and**
       `JwtBearerOptions.TokenValidationParameters.IssuerSigningKey` together.
     - A test checks that a token signed with the pre-migration key gets 401 in the same process.
   - **Step B: create the first operation-token key.** It is created and activated with its certificate
     (separate `SaveChanges`; certificate issuance has its own scope). It is re-run whenever no `active` key
     exists, so a failure here only delays token issuance (fail closed).
   - **Audit events** are written for both steps.

   Result: every exported HMAC key (tool server files, backups, snapshots) is now useless for both sessions and
   operation tokens. Existing portal sessions must log in again; cookie sessions for the Blazor UI are unaffected.
   If an old database is ever restored, it has no marker, and the rotation simply runs again. If the portal starts
   sealed, the migration runs at unseal.

   **No rollback past this point** to a portal image that still has `/api/authz/signing-key/export`: it would hand
   the new session key to anyone with an Admin session or a tool server config run. If a rollback is unavoidable,
   rotate the session key again after rolling forward.
3. **Upgrade each tool server's MSI, then re-run `configure-toolserver.ps1`** (or `tofu apply` of
   `null_resource.toolserver_configure`, which re-runs whenever the script changes; per CLAUDE.local.md that apply
   is Alton's call). Between steps 2 and 3:
   - an old tool server with the old HMAC key rejects the new ES256 tokens (verified);
   - a new tool server binary that is not yet configured fetches the key set itself with its existing
     `Portal:Url` and API key; until a verified key arrives it answers 503. Both fail closed.
4. **Start the agent(s).**
5. **Clean up:** delete `token-signing-key.json` from any host and backup that the script did not reach. It is now
   inert, but there is no reason to keep it.

**Why not a dual-algorithm transition?** If the tool server accepted HS256 and ES256 during a transition, the
exported key would stay valid exactly as long as the transition lasts. That is the exposure this ADR removes. The
installed base is small (TOOL01 in the lab), so a few-minute window with agents stopped is the cheaper and safer
path. A deployment with many tool servers follows the same order; the window then lasts as long as the slowest
tool server upgrade.

**Old portal + new tool server** (wrong order): `/api/authz/keys` returns the old metadata object, nothing verifies,
and the tool server answers 503. This fails closed and is recoverable by upgrading the portal.

## 4. Security Considerations

Effect on each invariant in `.claude/rules/security.md`:

1. **No secrets in the repo or terminal:** improves. The script and the tool server handle no signing secret.
   Files written are public keys and certificates. Logs and audit rows carry `kid` and thumbprints only.
2. **gitleaks:** no new fixtures with key material. Tests generate keys at run time.
3. **Secrets handling in code:** the private key is encrypted with the KEK in `SystemSecrets` (ADR-015), is never
   returned by any API, and is unavailable while sealed. Neither the session key nor the operation key leaves the
   portal. This rule changes (a new kind of secret), hence this ADR and the `security-reviewer` pass.
4. **The agent holds no production credentials:** unchanged. The agent still only holds its API key and mTLS
   certificate. It now also cannot mint tokens in another agent's name (§3.6).
5. **Agent → tool server = mTLS + operation token:** strengthened, not loosened.
   - mTLS is unchanged.
   - Lifetime stays 5 minutes, and a maximum-lifetime check is added.
   - JTI replay protection stays, with an unchanged window, and the nonce cache survives key changes.
   - Claim checks for capability, target and tool-server URL stay and become mandatory-presence checks, plus
     `purpose`.
   - `CapabilityEndpointMap` is not touched.
   - The fail-open degraded mode is removed.
   - No static tool-server API key is reintroduced on the agent path (ADR-016). The tool server's own key to the
     portal, already used for heartbeat and AD credentials, is reused to fetch public keys.
6. **Approval gates and audit:** unchanged on approvals (`apr` claim as before). Key creation, activation,
   retirement, emergency rotation and the session-key rotation are audited through `AuditChainService`. Token
   issuance and denial stay audited.
7. **TLS everywhere:** the JWK Set is fetched over HTTPS on 5001. Its authenticity does not rest on TLS (§3.5).
8. **Destructive/outward actions:** the migration needs a portal redeploy, an MSI upgrade on TOOL01 and possibly
   a `tofu apply`. Alton runs or approves each of them; nothing here does that on its own.

**Threats after the change:**

| Attacker | Before | After |
|----------|--------|-------|
| Admin or malware on a tool server | forges Admin portal sessions; forges operation tokens for every tool server | holds public keys only; cannot mint operation tokens (signing key absent, issuance requires the Agent role) or sessions (key never exported, rotated at migration); can still misuse **its own** host's AD access and its own API key (heartbeat and its own AD credentials, already scoped on 2026-12-11) |
| Holder of an old `token-signing-key.json` (backup, snapshot) | full portal admin | nothing, once the portal is upgraded |
| Network attacker with an agent certificate who can intercept tool server → portal traffic | could substitute the HMAC file at provisioning time | cannot substitute keys (CA-certified `id-kp-jwt` leaf required); weakness 3 remains for the tool server's API key, see §6 |
| Thief of the portal database without the passphrase | nothing (encrypted) | nothing (encrypted) |
| Full portal compromise (KEK in memory) | everything | everything (the CA key lives in the same place; out of scope) |

**Residual: trust in `ca.pem`.** Every CA-based check here is only as good as the `ca.pem` pinned at provisioning.
That is why §3.5 makes the CA fingerprint mandatory in `configure-toolserver.ps1`. With `-TrustCaOnFirstUse`, an
attacker on the network during provisioning can still substitute the CA.

**Residual: retired keys.** After an emergency rotation, a retired key stays accepted by a tool server that cannot reach the
portal until its certificate expires (≤ 90 days). Exploiting that needs the stolen retired private key, which
implies a portal compromise. It also needs the ability to keep that tool server from refreshing. Accepted; noted
for a future revocation list if the CA gains one.

## 5. Risks

- **Windows chain building with a custom EKU policy** may behave differently from Linux. This is untested on
  Windows; Phase 2 starts with a test on build01/TOOL01. Fallback: build the chain without an application policy
  and compare the EKU extension's OIDs explicitly.
- **Clock skew** between portal and tool server beyond 30 s already breaks tokens today, and nothing changes there.
  Certificate validity adds one minute of backdating (`notBefore = now − 1 min`) to absorb small skew.
- **Rotation bug locking out every tool server:** the unknown-`kid` refresh, the 1-hour pre-publication and the
  `tokenValidation` health field make this visible and self-healing. A test simulates a full rotation cycle against
  a validator with a populated nonce cache.
- **Forced re-login:** every API client holding a session JWT (scripts, `verify-demo.sh`) must log in again after
  the upgrade. This is a one-off.
- **The operation-token endpoint becomes Agent-only:** anything else that calls it breaks (TODO in §3.6).

## 6. What We're NOT Doing

- Not changing session JWTs to an asymmetric algorithm, and not changing their lifetime or claims.
- Not fixing weakness 3 (tool server and `configure-toolserver.ps1` accept any CA-chained certificate as the
  portal) beyond making key distribution independent of it. It exposes the tool server's API key on that path,
  which is pre-existing and **separate follow-up work**: pin the portal certificate's name or a portal-specific
  EKU in `CreatePortalHttpHandler` and in the script's `PraxovaPinnedHttp`.
- Not fixing mTLS failing open when `certs\ca.pem` is missing (the tool server then skips client-certificate
  enforcement). Pre-existing; separate fix. After this ADR such a server also has no verified key set, so it
  answers 503 to every operation.
- Not making the tool server check `apr`. The approval gate is enforced by the agent's workflow and the portal's
  approval records, as today (ADR-013); the token only carries the ID.
- Not persisting the JTI cache across tool-server restarts. Pre-existing; a token replayed within 5 minutes of a
  restart is still accepted, the same as today.
- Not adding operation-token validation to the Python, cert or Horizon tool servers. They do not validate tokens
  today. They can later consume the same JWK Set with PyJWT.
- Not adding certificate revocation (CRL/OCSP) to the internal CA.
- Not assessing whether the exported key was ever misused. Whoever wants to check can compare `UserLogin` audit
  rows with API activity by admin principals before the upgrade; forged JWTs leave no login event.

## 7. Implementation Phases

Each phase ends with `/verify` and a `security-reviewer` pass on its diff.

**Phase 1: Portal** (closes session forgery on its own)

- `Praxova.Admin.Core/Interfaces/Services/IOperationTokenKeyManager.cs` (new),
  `Praxova.Admin.Infrastructure/Services/OperationTokenKeyManager.cs` (new),
  `Praxova.Admin.Infrastructure/DependencyInjection.cs`
- `Praxova.Admin.Core/Interfaces/Services/IInternalPkiService.cs`,
  `Praxova.Admin.Infrastructure/Services/InternalPkiService.cs` (signer certificate)
- `Praxova.Admin.Core/Interfaces/Services/IJwtKeyManager.cs`,
  `Praxova.Admin.Infrastructure/Services/JwtKeyManager.cs` (rotate, one-time migration)
- `Praxova.Admin.Web/Services/OperationTokenService.cs` (ES256, `kid`; remove export)
- `Praxova.Admin.Web/Endpoints/AuthzEndpoints.cs` (JWK Set, delete export, Agent-only issuance with identity
  check, `target_type` derived from the capability, emergency rotate)
- `Praxova.Admin.Web/Endpoints/SystemEndpoints.cs`, `Praxova.Admin.Web/Program.cs` (initialise PKI and keys at
  startup, unseal and initialize; register rotation service)
- `Praxova.Admin.Web/Services/OperationTokenKeyRotationService.cs` (new), `Praxova.Admin.Web/Endpoints/PkiEndpoints.cs`
  (`jwt-signing` renewal mode)
- `Praxova.Admin.Core/Enums/AuditAction.cs` (four values)
- Tests in `admin/dotnet/tests/Praxova.Admin.Web.Tests` and `Praxova.Admin.Infrastructure.Tests`:
  - the key is encrypted at rest; issuance refuses while sealed;
  - no private key is reachable from the JWK Set;
  - signer certificate extensions;
  - migration rotates the session key once, and a pre-migration session JWT gets 401 in the same process;
  - a crash between the two migration steps still leaves the session key rotated;
  - Agent-only issuance with name match; the export endpoint returns 404.

**Phase 2: Tool server** (Windows; built on build01, tested on TOOL01)

- `tool-server/dotnet/src/Praxova.ToolServer/Services/OperationTokenValidator.cs`, `Services/OperationTokenKeySet.cs`
  (new), `Services/OperationTokenKeyRefreshService.cs` (new), `Program.cs` (load, fail closed, delete degraded
  mode, health field), `appsettings.json`, `Models/Responses` (health)
- `tool-server/dotnet/tests/Praxova.ToolServer.Tests/Services/OperationTokenValidatorTests.cs` (new). Cases:
  - accepted ES256 token;
  - rejected HS256/none/unknown `kid`, wrong key under right `kid`, over-long lifetime, and missing
    `nbf`/`jti`/`ts_url`/`target`/`purpose`;
  - a `target_type=path` token on a password-reset body without `path` is rejected;
  - replay across a key-set swap;
  - certificates without an EKU, without `id-kp-jwt`, with CA=true or chaining elsewhere are dropped;
  - no key ⇒ 503.
- `tool-server/dotnet/scripts/configure-toolserver.ps1` (steps 1, 6, 7 and 9 as in §3.5) and
  `infra/opentofu/docker-bootstrap/variables.tf` (`toolserver_ca_fingerprint` becomes required)

**Phase 3: Docs and rollout**

- `docs/ARCHITECTURE.md` (token signing and key distribution), `docs/DEPLOYMENT.md` and
  `tool-server/dotnet/DEPLOYMENT.md` (script steps, migration runbook from §3.7), `docs/DEV-QUICKREF.md`,
  `docs/testing/E2E-SECURITY-TEST-PLAN.md` (HS256 forgery test now expects rejection; add an exported-key
  session-forgery test), `docs/testing/TEST-AUTOMATION-STRATEGY.md`
- Comments in `infra/opentofu/docker-bootstrap/toolserver.tf` and `main.tf` that say the script "exports the
  operation-token signing key"
- `docs/README.md` status of this ADR, and a dated note in ADR-016 pointing here
- Lab cut-over per §3.7, run by Alton

**References:** RFC 7515 (JWS), RFC 7517 (JWK), RFC 7518 §3.4 (ES256), RFC 7638 (JWK thumbprint),
RFC 9509 (`id-kp-jwt`).
