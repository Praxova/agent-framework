# BL-005: Tool Server Auto-Heartbeat to Portal

## Context

The Praxova admin portal's capability routing endpoint (`GET /api/capabilities/{name}/servers`)
filters for `HealthStatus.Healthy` by default. The tool server currently never sends a heartbeat
to the portal, so its status remains `Unknown` and it is never returned as an available server.
This causes all capability lookups to return empty results and workflows to fail silently.

The agent already sends heartbeats (`POST /api/agents/by-name/{name}/runtime/heartbeat`).
The tool server needs the same pattern — a background service that periodically tells the
portal "I'm alive and can handle these capabilities."

## Existing Infrastructure (already in place from BL-004)

- `ToolServerSettings.PortalSettings` class with `Url`, `ToolServerId`, `ApiKey` properties
  (in `tool-server/dotnet/src/LucidToolServer/Configuration/ToolServerSettings.cs`)
- `PortalCredentialService` registered as singleton with an `HttpClient` named
  `"PortalCredential"` that already trusts the Praxova CA
  (in `tool-server/dotnet/src/LucidToolServer/Services/PortalCredentialService.cs`)
- Portal config section loaded in `Program.cs` (lines starting at `var portalConfig = ...`)
- Portal heartbeat endpoint already exists:
  `POST /api/tool-servers/{id:guid}/heartbeat`
  (in `admin/dotnet/src/LucidAdmin.Web/Endpoints/ToolServerEndpoints.cs`)

## Portal Heartbeat Endpoint Contract

The existing endpoint accepts this payload (from `ToolServerModels.cs`):

```csharp
public record HeartbeatRequest(
    [property: JsonPropertyName("version")] string Version,
    [property: JsonPropertyName("status")] string Status,        // "Healthy", "Unhealthy", "Degraded"
    [property: JsonPropertyName("hostname")] string? Hostname,
    [property: JsonPropertyName("capabilities")] IEnumerable<CapabilityStatusReport>? Capabilities
);

public record CapabilityStatusReport(
    [property: JsonPropertyName("capability_id")] string CapabilityId,
    [property: JsonPropertyName("version")] string Version,
    [property: JsonPropertyName("status")] string Status,        // "Healthy", "Unhealthy", "Unknown"
    [property: JsonPropertyName("message")] string? Message
);
```

The endpoint updates `ToolServer.Status` and `ToolServer.LastHeartbeat`, and also updates
each `CapabilityMapping.HealthStatus` based on the reported capabilities.

## Implementation

### Phase 1: Create `PortalHeartbeatService` as an `IHostedService`

Create a new file: `tool-server/dotnet/src/LucidToolServer/Services/PortalHeartbeatService.cs`

This should be a `BackgroundService` (which implements `IHostedService`) that:

1. **On startup** (`ExecuteAsync` entry): send an immediate heartbeat so the tool server
   is discoverable without waiting for the first interval. Use a short delay (5 seconds)
   to allow other services to initialize first.

2. **Main loop**: every 60 seconds (configurable via `ToolServerSettings.Portal`), send
   a heartbeat to the portal.

3. **Heartbeat payload**:
   - `Version`: Read from assembly version (`Assembly.GetExecutingAssembly().GetName().Version`)
   - `Status`: Determined by AD connectivity check (see below)
   - `Hostname`: `Environment.MachineName`
   - `Capabilities`: null for now (the portal already has the capability mappings configured;
     reporting per-capability status is a future enhancement)

4. **AD connectivity check**: Use the `IActiveDirectoryService.TestConnectionAsync()` method
   to determine health status:
   - If `TestConnectionAsync()` returns `true` → status = `"Healthy"`
   - If `TestConnectionAsync()` returns `false` → status = `"Degraded"` (tool server is
     running but can't reach AD)
   - If `TestConnectionAsync()` throws → status = `"Unhealthy"`

   IMPORTANT: `IActiveDirectoryService` is registered as **Scoped**, not Singleton. The
   heartbeat service is a singleton background service. You MUST create a scope to resolve it:
   ```csharp
   using var scope = _scopeFactory.CreateScope();
   var adService = scope.ServiceProvider.GetRequiredService<IActiveDirectoryService>();
   ```

5. **HTTP client**: Reuse the same named `HttpClient` and CA trust configuration that
   `PortalCredentialService` uses. Register a second named client (e.g., `"PortalHeartbeat"`)
   with the same handler configuration, OR extract the handler setup into a shared helper
   so both services use the same CA trust. The CA trust handler setup is in `Program.cs`
   around line 145 where `PortalCredentialService.HttpClientName` is configured.

6. **Portal URL construction**:
   ```
   POST {Portal:Url}/api/tool-servers/{Portal:ToolServerId}/heartbeat
   ```
   Include `X-API-Key` header from `Portal:ApiKey`.

7. **Error handling**:
   - If portal is unreachable, log a WARNING and continue the loop (don't crash)
   - If AD check fails, still send the heartbeat with `Degraded`/`Unhealthy` status
   - If `Portal:Url` or `Portal:ToolServerId` is not configured, log once at startup
     that heartbeat is disabled and exit `ExecuteAsync` immediately
   - Respect the `CancellationToken` from `ExecuteAsync` for clean shutdown

8. **Logging**:
   - INFO on startup: `"Portal heartbeat service starting (interval: {Interval}s, tool server: {Id})"`
   - INFO on first successful heartbeat: `"Portal heartbeat established — tool server {Id} status: {Status}"`
   - DEBUG on subsequent successful heartbeats
   - WARNING on failed heartbeat attempts (include status code or exception message)
   - INFO on shutdown: `"Portal heartbeat service stopping"`

### Phase 2: Register in `Program.cs`

In `Program.cs`, inside the existing `if (!string.IsNullOrEmpty(portalUrl) && ...)` block
(around line 145) where `PortalCredentialService` is registered:

1. Register the named HttpClient `"PortalHeartbeat"` with the same CA trust handler
   configuration as `"PortalCredential"`. To avoid duplicating the handler setup, extract
   the `HttpClientHandler` creation into a local function or variable, e.g.:
   ```csharp
   HttpMessageHandler CreatePortalHttpHandler()
   {
       var handler = new HttpClientHandler();
       if (praxovaCA != null)
       {
           handler.ServerCertificateCustomValidationCallback = (message, cert, chain, errors) =>
           {
               // ... same CA validation logic ...
           };
       }
       return handler;
   }

   builder.Services.AddHttpClient(PortalCredentialService.HttpClientName, ...)
       .ConfigurePrimaryHttpMessageHandler(CreatePortalHttpHandler);

   builder.Services.AddHttpClient(PortalHeartbeatService.HttpClientName, ...)
       .ConfigurePrimaryHttpMessageHandler(CreatePortalHttpHandler);
   ```

2. Register `PortalHeartbeatService` as a hosted service:
   ```csharp
   builder.Services.AddHostedService<PortalHeartbeatService>();
   ```

3. Remove the ad-hoc startup credential fetch block at the bottom of Program.cs (the one
   starting with `var portalCredService = app.Services.GetService<IPortalCredentialService>()`).
   The heartbeat service's initial run provides the same "is portal reachable?" signal, and
   `PortalCredentialService` already fetches on first use anyway.

### Phase 3: Add configurable interval to settings

Add a `HeartbeatIntervalSeconds` property to `PortalSettings`:

```csharp
public class PortalSettings
{
    public string? Url { get; set; }
    public string? ToolServerId { get; set; }
    public string? ApiKey { get; set; }

    /// <summary>
    /// Interval between portal heartbeats in seconds. Default: 60.
    /// </summary>
    public int HeartbeatIntervalSeconds { get; set; } = 60;
}
```

Update `appsettings.json` and `appsettings.Development.json` to include the new property
with a comment-style note (or just rely on the default).

## Design Constraints

- Do NOT make `IActiveDirectoryService` a singleton — it's scoped for good reason (it
  holds `PrincipalContext` instances that shouldn't be shared across requests). Use
  `IServiceScopeFactory` to create a scope for each heartbeat cycle.
- Do NOT send capability-level status reports yet — just overall server status. The portal
  heartbeat endpoint handles null capabilities gracefully (marks unmapped ones as Unknown).
- Do NOT crash or stop the Windows Service if the portal is unreachable — log and retry.
- The heartbeat should work even if AD is unreachable (send status = "Degraded").
- Keep the heartbeat lightweight — the AD connectivity check (`TestConnectionAsync`) is
  a simple LDAP ping, not a full operation test.

## Files to Modify

1. **NEW**: `tool-server/dotnet/src/LucidToolServer/Services/PortalHeartbeatService.cs`
2. **EDIT**: `tool-server/dotnet/src/LucidToolServer/Program.cs` — register service + extract shared handler
3. **EDIT**: `tool-server/dotnet/src/LucidToolServer/Configuration/ToolServerSettings.cs` — add interval property
4. **EDIT**: `tool-server/dotnet/src/LucidToolServer/appsettings.json` — add HeartbeatIntervalSeconds default
5. **EDIT**: `tool-server/dotnet/src/LucidToolServer/appsettings.Development.json` — same

## Verification

After implementation:

```bash
# Build and deploy
scripts/build-toolserver.sh
# Deploy to tool01 with Portal section in appsettings.json

# Watch Windows Event Log on tool01 for:
#   "Portal heartbeat service starting (interval: 60s, tool server: <guid>)"
#   "Portal heartbeat established — tool server <guid> status: Healthy"

# Check portal side:
curl -sk https://10.0.0.51:5001/api/tool-servers \
  -H 'X-API-Key: <key>' | python3 -m json.tool
# Should show status: "Healthy" and recent last_heartbeat

# Verify capability routing now returns tool01:
curl -sk https://10.0.0.51:5001/api/capabilities/ad-password-reset/servers \
  -H 'X-API-Key: <key>' | python3 -m json.tool
# Should show servers array with tool01

# Stop the tool server service, wait 2 minutes, check status
# (portal should show status degrading based on missed heartbeats)
```
