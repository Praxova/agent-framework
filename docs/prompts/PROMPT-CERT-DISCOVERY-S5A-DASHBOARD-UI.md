# Phase S5a: Certificate Discovery Dashboard UI

## Context

This is Phase S5a of the Certificate Discovery Agent sprint. S1–S4 built the complete backend pipeline: portal data model, cert tool server, vCenter discovery, and cert agent. This phase adds the **portal UI** so operators (and client demos) can see the certificate inventory.

The existing `CertificateHealth.razor` page shows Praxova's internal PKI certificates (from `IssuedCertificates`). We are expanding it with tabs to include discovered certificates (from `DiscoveredCertificates`) and scan targets (from `ScanTargets`).

## Established Patterns

**Read these files before writing any code:**
- `CertificateHealth.razor` — existing cert page (MudTable, search, status chips, health colors)
- `Home.razor` — dashboard summary cards pattern (MudGrid, MudCard)
- `ToolServers.razor` — table with status indicators
- `AuditLog.razor` — table with filtering
- `NavMenu.razor` — navigation structure

**MudBlazor components used throughout the portal:**
- `MudTable` with `HeaderContent`, `RowTemplate`, `PagerContent`
- `MudChip` for status badges
- `MudAlert` for warnings
- `MudGrid` / `MudItem` for card layouts
- `MudTextField` for search
- `MudButton` for actions
- `MudProgressLinear` for loading states
- `MudTooltip` for hover details
- Direct `LucidDbContext` injection for data queries (Blazor Server = same process)

**NEW in this page:** `MudTabs` / `MudTabPanel` — not used elsewhere in the portal yet. MudBlazor docs: tabs are straightforward `<MudTabs>` with `<MudTabPanel>` children.

## File Locations

- Page to modify: `admin/dotnet/src/LucidAdmin.Web/Components/Pages/CertificateHealth.razor`
- Nav menu: `admin/dotnet/src/LucidAdmin.Web/Components/Layout/NavMenu.razor`
- DbContext: `admin/dotnet/src/LucidAdmin.Infrastructure/Data/LucidDbContext.cs`
- Entities: `admin/dotnet/src/LucidAdmin.Core/Entities/` (ScanTarget.cs, DiscoveredCertificate.cs, ScanResult.cs)
- Enums: `admin/dotnet/src/LucidAdmin.Core/Enums/` (CertHealthStatus.cs, ScanTargetType.cs, ScanJobStatus.cs)

## Task 1: Rewrite CertificateHealth.razor with Tabs

Replace the existing `CertificateHealth.razor` with a tabbed layout. The page should have:

### Summary Cards (top of page, always visible regardless of tab)

A row of summary cards showing aggregate stats across ALL certificates (internal + discovered):

```
┌──────────────┐  ┌──────────────┐  ┌──────────────┐  ┌──────────────┐  ┌──────────────┐
│  Total Certs │  │   Healthy    │  │   Expiring   │  │   Expired    │  │ Scan Targets │
│     156      │  │     142      │  │      11      │  │       3      │  │    8 / 12    │
│              │  │   ✅ Green   │  │  ⚠️ Warning  │  │  ❌ Error    │  │  (enabled)   │
└──────────────┘  └──────────────┘  └──────────────┘  └──────────────┘  └──────────────┘
```

Use the `MudGrid` + `MudCard` pattern from `Home.razor`. The discovered cert counts come from querying `DiscoveredCertificates` grouped by `HealthStatus`. The internal cert counts come from the existing `IssuedCertificates` query.

### Tab 1: Internal Certificates (existing functionality, preserved)

Move the existing `IssuedCertificates` table into this tab. This is the current page content — MudTable with search, status chips, renewal actions. **Do not change the functionality** — just wrap it in a `MudTabPanel`.

### Tab 2: Discovered Certificates (NEW)

A MudTable showing all `DiscoveredCertificates` with:

**Columns:**
- **Subject CN** — primary display, bold
- **Issuer CN**
- **Source** — scan target name (join on `ScanTarget.Name`)
- **Category** — `UsageCategory` as a chip (machine-ssl, sts-signing, vmca-root, solution-user, generic-tls — each with a distinct color)
- **Expires** — formatted as "Xd remaining" or "Expired Xd ago" (same `FormatExpiry` pattern as the internal certs tab)
- **Health** — `HealthStatus` as a colored chip (Healthy=green, Expiring=warning, Expired=error, Weak=orange, Unknown=grey)
- **Last Seen** — relative time (e.g., "2h ago", "1d ago") with tooltip showing full datetime
- **Actions** — "Details" button that opens a dialog or expands a row

**Features:**
- Search by subject CN, issuer CN, or scan target name
- Filter by health status (dropdown or chip toggles)
- Sort by expiry date (ascending = most urgent first, default)
- Paginate (25 per page)
- If `IsAcknowledged` is true, show a muted/dimmed row with a small "Acknowledged" badge

**Query:** Direct `DbContext` query with `.Include(d => d.ScanTarget)` to get the scan target name. Filter by health status if a filter is active.

### Tab 3: Scan Targets (NEW)

A MudTable showing all `ScanTargets` with:

**Columns:**
- **Name** — bold
- **Type** — `TargetType` as a chip (TlsEndpoint=blue, VCenterAppliance=purple, WindowsCertStore=teal, LinuxCertPath=green)
- **Host:Port** — combined display
- **Schedule** — e.g., "Every 24h"
- **Last Scanned** — relative time with tooltip, or "Never" if null
- **Last Status** — `LastScanStatus` as a chip
- **Certs Found** — count of active `DiscoveredCertificates` for this target
- **Enabled** — toggle switch (MudSwitch) that calls the update endpoint

**Features:**
- "Scan Now" button per target (calls `POST /api/scan-targets/{id}/scan` — which just sets status to Pending, the agent picks it up)
- Click a target row to expand and show recent scan history (last 5 `ScanResults` for that target, showing timestamps, duration, certs found)

### Tab 4: Expiration Timeline (NEW, simple)

A visual timeline of upcoming cert expirations. This can be a simple MudTimeline or a sorted list:

```
TODAY ────────────────────────────────────────────────────►

  ⬤ 3 days: vcsa.client.local STS signing cert  ❌ CRITICAL
  ⬤ 12 days: esxi02.client.local machine SSL    ⚠️ WARNING
  ⬤ 23 days: vcsa.client.local machine SSL      ⚠️ WARNING
  ⬤ 45 days: dc01 LDAPS cert                    ⚠️ WARNING
  ───────── 60-day threshold ─────────
  ⬤ 89 days: esxi01.client.local machine SSL    ✅ OK
  ⬤ 340 days: VMCA root CA                      ✅ OK
```

Use `MudTimeline` with `MudTimelineItem` components. Color each item by health status. Only show certs expiring within the next 365 days. Sort ascending by `NotAfter`.

Combine internal (`IssuedCertificates`) and discovered (`DiscoveredCertificates`) certs in this view — operators want ONE timeline for everything.

## Task 2: Certificate Detail Dialog

Create a new dialog component `CertificateDetailDialog.razor` in the Pages directory (or a shared Components directory if one exists).

This dialog opens when clicking "Details" on a discovered cert. Show:
- Full subject DN and issuer DN
- Serial number and SHA-256 thumbprint
- Valid from → Valid to (with days remaining)
- Subject Alternative Names (comma-separated list)
- Key algorithm and size
- Signature algorithm
- Chain depth and completeness
- Extended Key Usage
- Usage category
- Scan target name and type
- First discovered / last seen dates
- Raw PEM (collapsible, monospace font, with copy button)
- Operator notes (editable text field) + save button
- Acknowledge button (marks `IsAcknowledged = true`)
- Metadata JSON (if present, formatted)

Use `MudDialog` with `MudDialogInstance` — follow the pattern in any existing dialog (e.g., `ToolServerDialog.razor`, `AgentDialog.razor`, `ServiceAccountDialog.razor`).

## Task 3: Update NavMenu

The "Certificate Health" nav link already exists. No change needed — the page URL stays `/certificate-health`. The nav link label could optionally be updated to "Certificates" for brevity, but this is cosmetic and optional.

## Task 4: Wire Up Data Loading

The page should load data in `OnInitializedAsync`:

```csharp
// Internal certs (existing query)
var issuedCerts = await Db.IssuedCertificates
    .Where(c => c.IsActive)
    .OrderBy(c => c.NotAfter)
    .ToListAsync();

// Discovered certs
var discoveredCerts = await Db.DiscoveredCertificates
    .Include(d => d.ScanTarget)
    .OrderBy(d => d.NotAfter)
    .ToListAsync();

// Scan targets
var scanTargets = await Db.ScanTargets
    .Include(s => s.DiscoveredCertificates)
    .OrderBy(s => s.Name)
    .ToListAsync();

// Summary counts
var discoveredSummary = discoveredCerts
    .GroupBy(d => d.HealthStatus)
    .ToDictionary(g => g.Key, g => g.Count());
```

**Important:** Load all data once in `OnInitializedAsync` and store in fields. The tabs switch without re-querying. Add a "Refresh" button that re-runs the data load.

## Task 5: Acknowledge and Notes Endpoints

The S1 API already has `PUT /api/cert-inventory/{id}/acknowledge` and `PUT /api/cert-inventory/{id}/notes` endpoints. For the Blazor Server page, you can call these directly via the DbContext (no HTTP call needed):

```csharp
private async Task AcknowledgeCert(Guid certId)
{
    var cert = await Db.DiscoveredCertificates.FindAsync(certId);
    if (cert != null)
    {
        cert.IsAcknowledged = true;
        await Db.SaveChangesAsync();
        Snackbar.Add("Certificate acknowledged", Severity.Success);
        await LoadData();
    }
}

private async Task SaveOperatorNotes(Guid certId, string notes)
{
    var cert = await Db.DiscoveredCertificates.FindAsync(certId);
    if (cert != null)
    {
        cert.OperatorNotes = notes;
        await Db.SaveChangesAsync();
        Snackbar.Add("Notes saved", Severity.Success);
    }
}
```

## Task 6: Scan Target Enable/Disable Toggle

The scan targets tab has an enable/disable toggle. Handle it with:

```csharp
private async Task ToggleScanTarget(Guid targetId, bool enabled)
{
    var target = await Db.ScanTargets.FindAsync(targetId);
    if (target != null)
    {
        target.IsEnabled = enabled;
        await Db.SaveChangesAsync();
    }
}
```

## Task 7: "Scan Now" Button

The "Scan Now" button on scan targets should set the target's `LastScanStatus` to `Pending` so the cert agent picks it up on its next cycle:

```csharp
private async Task TriggerScan(Guid targetId)
{
    var target = await Db.ScanTargets.FindAsync(targetId);
    if (target != null)
    {
        target.LastScanStatus = ScanJobStatus.Pending;
        await Db.SaveChangesAsync();
        Snackbar.Add($"Scan queued for '{target.Name}'", Severity.Info);
    }
}
```

## Color Scheme Reference

Match the existing portal's color patterns:

| Health Status | Chip Color | Use For |
|---------------|-----------|---------|
| Healthy / OK | `Color.Success` (green) | Healthy certs, valid status |
| Expiring / Warning | `Color.Warning` (amber) | Within threshold |
| Expired / Critical | `Color.Error` (red) | Expired, critical |
| Weak | `Color.Warning` | Weak keys, SHA-1 |
| Unknown | `Color.Default` (grey) | Stale, unknown |
| Untrusted | `Color.Dark` | Chain issues |

| Usage Category | Chip Color |
|---------------|-----------|
| machine-ssl | `Color.Primary` |
| sts-signing | `Color.Error` |
| vmca-root | `Color.Info` |
| solution-user | `Color.Secondary` |
| esxi-host | `Color.Tertiary` |
| generic-tls | `Color.Default` |
| ldaps | `Color.Dark` |

| Target Type | Chip Color |
|------------|-----------|
| TlsEndpoint | `Color.Info` |
| VCenterAppliance | `Color.Secondary` |
| WindowsCertStore | `Color.Primary` |
| LinuxCertPath | `Color.Success` |

## Verification

After the page is updated:

1. `dotnet build` from `admin/dotnet/` — must compile cleanly
2. Navigate to `/certificate-health` in the portal
3. Verify the tabs render (Internal | Discovered | Scan Targets | Timeline)
4. Verify the existing internal certs table still works in Tab 1
5. Verify the summary cards show counts (will be 0 for discovered certs until the cert agent runs)
6. Verify the discovered certs table renders (empty state: "No discovered certificates yet. Configure scan targets and run the certificate agent.")
7. Verify the scan targets table renders (empty state: "No scan targets configured. Use the API or scan target management to add targets.")
8. Verify the expiration timeline renders (shows internal certs at minimum)

## Important Notes

- Do NOT create separate .razor files for each tab — keep everything in `CertificateHealth.razor`. The file will be long but it's a single cohesive page. Extract the detail dialog to its own file.
- Use `@inject LucidDbContext Db` for all data access (same pattern as the existing page). Do NOT call the REST API from the Blazor page.
- The `MudTabs` component needs `ApplyEffectsToContainer="true"` for proper styling.
- For the expiration timeline, if `MudTimeline` doesn't fit well visually, a simple `MudList` sorted by expiry date with colored icons is equally effective for the demo.
- The scan targets tab is a management UI — it shows what's configured and lets operators enable/disable targets and trigger scans. For the sprint, creating new scan targets is done via the API (S1 endpoints). A "New Scan Target" dialog can be added as a fast follow.
- The `ScanTarget.ConfigJson` field contains target-type-specific config. Don't try to render it as a form — just show it as formatted JSON in a tooltip or collapsible section.

## What Comes Next (NOT in this prompt)

- S5b: Prometheus metrics endpoint for Grafana integration
- "New Scan Target" creation dialog
- Scan target edit dialog
- Batch service architecture (separate ADR)
