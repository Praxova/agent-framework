# BL-004: Tool Server Fetches AD Credentials from Portal Secrets Store

## Problem

The tool server reads AD service account credentials (`ServiceAccountUsername`,
`ServiceAccountPassword`) from its local `appsettings.json` in **plaintext**.
This bypasses the portal's envelope encryption (ADR-015) and the entire
`ICredentialProvider` abstraction (ADR-006). The portal is the single source of
truth for credentials — the tool server should fetch them from there.

## What Exists Today

### Portal side (working, no changes needed to these):
- `ICredentialService` → `CredentialService` — orchestrates credential retrieval
- `DatabaseCredentialProvider` — decrypts AES-256-GCM credentials from DB
- `CredentialEndpoints.cs` — `GET /api/v1/service-accounts/{id}/credentials`
  returns decrypted `CredentialResponse { Credentials: Dictionary<string, string> }`
  Protected by `AuthorizationPolicies.CanAccessServiceAccountCredentials`
- `CapabilityMapping` entity links `ToolServerId` + `CapabilityId` + `ServiceAccountId`
- `CapabilityRoutingEndpoints.cs` — `GET /api/capabilities/{name}/servers`
  returns tool server info but does NOT include service account or credentials

### Tool server side (needs changes):
- `ToolServerSettings.cs` — has `ServiceAccountUsername` and `ServiceAccountPassword`
  properties read from `appsettings.json`
- `ActiveDirectoryService.cs` — `CreatePrincipalContext()` at line ~724 checks
  `_settings.ServiceAccountUsername/Password`; if populated uses explicit
  `DirectoryEntry` credentials, if empty falls back to process identity (TOOL01$)
- `Program.cs` — binds `ToolServerSettings` from config at startup, already has
  mTLS client cert validation against the Praxova CA

## Implementation Plan

### Phase 1: New portal endpoint for tool server credential resolution

Create a new endpoint in `ToolServerEndpoints.cs`:

```
GET /api/v1/tool-servers/{id}/ad-credentials
```

This endpoint:
1. Looks up all `CapabilityMapping` records for the given tool server ID where
   the capability requires provider `windows-ad`
2. Gets the `ServiceAccountId` from the first enabled mapping
3. Calls `ICredentialService.GetCredentialsAsync(serviceAccountId)` to decrypt
4. Returns a response with username (from `ServiceAccount.Configuration` JSON,
   field `samAccountName` or `username`) and the decrypted password
5. Requires authorization — use the existing `RequireAuthorization()` policy
   (API key auth, same as agent uses)

Response shape:
```json
{
  "toolServerId": "guid",
  "serviceAccountName": "svc-praxova-tool",
  "domain": "montanifarms.com",
  "username": "svc-praxova-tool@montanifarms.com",
  "password": "decrypted-password-here",
  "expiresAt": null,
  "source": "portal-encrypted-db"
}
```

**Important:** The `ServiceAccount.Configuration` JSON for `windows-ad` provider
contains `domain` and `samAccountName`. Parse these from the JSON to build the
response. Check `WindowsAdProvider.cs` in
`admin/dotnet/src/LucidAdmin.Infrastructure/Providers/` for the expected schema.

Add audit logging: `AuditAction.CredentialAccessed` with detail indicating tool
server credential fetch.

### Phase 2: Tool server credential fetcher service

Create a new service `Services/PortalCredentialService.cs` in the tool server:

```csharp
public interface IPortalCredentialService
{
    /// <summary>
    /// Fetch AD credentials from the portal's encrypted secrets store.
    /// Returns (username, password) or null if unavailable.
    /// </summary>
    Task<(string Username, string Password)?> FetchAdCredentialsAsync(
        CancellationToken ct = default);
}
```

Implementation:
1. At construction, read portal URL and tool server ID from `ToolServerSettings`
   (add new settings: `PortalUrl` and `ToolServerId`)
2. Also read API key from settings (add `PortalApiKey` to settings, populated
   from environment variable `PRAXOVA_TOOL_API_KEY`)
3. `FetchAdCredentialsAsync()`:
   - Calls `GET {PortalUrl}/api/v1/tool-servers/{ToolServerId}/ad-credentials`
   - Includes `X-API-Key: {apiKey}` header (same auth pattern as agent)
   - Uses the Praxova CA for HTTPS trust (cert already loaded in Program.cs)
   - Returns (username, password) tuple on success, null on failure
   - Logs success/failure but NEVER logs the password value

### Phase 3: Wire into ActiveDirectoryService

Modify `ActiveDirectoryService.cs`:
1. Add `IPortalCredentialService` as a constructor dependency
2. Change `CreatePrincipalContext()` to try portal credentials first:
   ```
   a) If portal credential service is available, call FetchAdCredentialsAsync()
   b) If portal returns credentials, use those
   c) Else fall back to _settings.ServiceAccountUsername/Password (local config)
   d) Else fall back to process identity
   ```
3. Cache the fetched credentials in memory (private field) with a TTL of 15 minutes
   so we don't call the portal on every single AD operation
4. Log which credential source is being used (portal / local-config / process-identity)
   at INFO level on first use, then DEBUG on subsequent uses

### Phase 4: Tool server startup integration

In `Program.cs`:
1. Add new settings to `ToolServerSettings`:
   - `PortalUrl` (string, e.g., "https://admin-portal:5001")
   - `ToolServerId` (string/Guid — the tool server's ID in the portal)
   - `PortalApiKey` (string — API key for portal auth)
2. Register `IPortalCredentialService` / `PortalCredentialService` as a singleton
3. On startup (after services are built), attempt an initial credential fetch
   and log the result:
   - Success: "AD credentials loaded from portal secrets store for {username}"
   - Failure: "Portal credential fetch failed — falling back to local config"
   - No portal configured: "Portal URL not configured — using local credentials"

### Phase 5: Clean up appsettings.json

In `appsettings.json`:
1. Keep `ServiceAccountUsername` but add a comment that it's only used as
   fallback when portal is unavailable
2. **Clear** `ServiceAccountPassword` (set to empty string)
3. Add the new portal settings:
   ```json
   "Portal": {
     "Url": "",
     "ToolServerId": "",
     "ApiKey": ""
   }
   ```
4. Update `appsettings.Development.json` similarly

Do NOT remove `ServiceAccountUsername`/`ServiceAccountPassword` from
`ToolServerSettings.cs` — keep them as the fallback path for environments
that can't reach the portal (air-gapped, etc.). The priority order is:
1. Portal secrets store (preferred)
2. Local appsettings.json (fallback)
3. Process identity / gMSA (last resort)

## Files to Modify

### Portal (admin/dotnet/src/):
- `LucidAdmin.Web/Endpoints/ToolServerEndpoints.cs` — add new endpoint
- `LucidAdmin.Web/Models/ToolServerModels.cs` — add response DTO

### Tool Server (tool-server/dotnet/src/LucidToolServer/):
- `Configuration/ToolServerSettings.cs` — add Portal sub-settings
- `Services/PortalCredentialService.cs` — NEW file
- `Services/ActiveDirectoryService.cs` — inject IPortalCredentialService,
  modify CreatePrincipalContext()
- `Program.cs` — register new service, startup credential fetch
- `appsettings.json` — add Portal section, clear password
- `appsettings.Development.json` — same

## Testing

After implementation:

1. **Verify portal endpoint works:**
   ```bash
   # Get the tool server GUID from portal UI or API
   TOOL_SERVER_ID="<guid-from-portal>"
   TOKEN="<jwt-or-api-key>"

   curl -sk https://localhost:5001/api/v1/tool-servers/${TOOL_SERVER_ID}/ad-credentials \
     -H "Authorization: Bearer ${TOKEN}" | jq
   ```
   Should return username + password from the portal's encrypted store.

2. **Verify tool server uses portal credentials:**
   - Set `Portal:Url`, `Portal:ToolServerId`, `Portal:ApiKey` in appsettings.json
   - Clear `ServiceAccountPassword`
   - Restart PraxovaToolServer service
   - Check logs for "AD credentials loaded from portal secrets store"
   - Test a password reset via the agent — should succeed

3. **Verify fallback works:**
   - Set an invalid `Portal:Url` (e.g., "https://unreachable:9999")
   - Set `ServiceAccountUsername` and `ServiceAccountPassword` in appsettings.json
   - Restart service
   - Check logs for "Portal credential fetch failed — falling back to local config"
   - Test a password reset — should still succeed using local credentials

4. **Verify cache refresh:**
   - After initial fetch succeeds, change the password in the portal UI
   - Wait 15+ minutes (or temporarily set TTL to 1 minute for testing)
   - Next AD operation should pick up the new password

## Constraints

- Do NOT break the existing local-config fallback — air-gapped deployments need it
- Do NOT log password values anywhere (use [REDACTED] if you need to log presence)
- Do NOT store fetched credentials to disk — memory cache only
- The portal must be unsealed for credential retrieval to work — handle the sealed
  case gracefully (fall back to local config)
- Use HttpClient with the Praxova CA for TLS trust — the CA cert is already loaded
  in Program.cs as `praxovaCA`
- The tool server does not have a client cert for mTLS to the portal (that's agent
  only) — use API key auth via `X-API-Key` header instead
