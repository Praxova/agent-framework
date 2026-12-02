# Phase S1: Certificate Discovery — Data Model & Portal API

## Context

We are building a Certificate Discovery Agent for Praxova (ADR-014 Phase 3). This agent will scan network endpoints, Windows certificate stores, and vCenter/VCSA environments to build a certificate inventory with health assessment and expiration tracking.

This prompt covers the **foundation layer**: new database entities, EF Core configurations, a DB migration, repository interfaces/implementations, and REST API endpoints. No agent code or UI yet — just the data model and API that everything else will build on.

**Architecture reference:** `docs/adr/ADR-014-certificate-management-agent.md` (Sections 3, 5, 7)

## Established Patterns to Follow

- All entities inherit from `BaseEntity` (provides `Id`, `CreatedAt`, `UpdatedAt` — see `LucidAdmin.Core/Entities/BaseEntity.cs`)
- Entity configs go in `LucidAdmin.Infrastructure/Data/Configurations/` as `IEntityTypeConfiguration<T>`
- Repositories follow the `IRepository<T>` / `Repository<T>` pattern (see `LucidAdmin.Core/Interfaces/Repositories/` and `LucidAdmin.Infrastructure/Repositories/`)
- Endpoints are static classes with `Map*Endpoints()` extension methods on `IEndpointRouteBuilder` (see any file in `LucidAdmin.Web/Endpoints/`)
- Endpoints use `.RequireAuthorization()` by default
- DbSets are registered in `LucidAdmin.Infrastructure/Data/LucidDbContext.cs`
- Endpoint registration happens in `LucidAdmin.Web/Program.cs` at the bottom alongside the other `app.Map*Endpoints()` calls
- DI registration in `LucidAdmin.Infrastructure/DependencyInjection.cs`

## File Locations

- Project root: `/home/alton/Documents/lucid-it-agent/`
- Core entities: `admin/dotnet/src/LucidAdmin.Core/Entities/`
- Core enums: `admin/dotnet/src/LucidAdmin.Core/Enums/`
- Core interfaces: `admin/dotnet/src/LucidAdmin.Core/Interfaces/Repositories/`
- Infrastructure configs: `admin/dotnet/src/LucidAdmin.Infrastructure/Data/Configurations/`
- Infrastructure repos: `admin/dotnet/src/LucidAdmin.Infrastructure/Repositories/`
- Infrastructure DI: `admin/dotnet/src/LucidAdmin.Infrastructure/DependencyInjection.cs`
- Web endpoints: `admin/dotnet/src/LucidAdmin.Web/Endpoints/`
- Web Program.cs: `admin/dotnet/src/LucidAdmin.Web/Program.cs`
- DbContext: `admin/dotnet/src/LucidAdmin.Infrastructure/Data/LucidDbContext.cs`

## Task 1: New Enums

Create the following enum files in `LucidAdmin.Core/Enums/`:

### `ScanTargetType.cs`
```csharp
namespace LucidAdmin.Core.Enums;

/// <summary>
/// The type of scan target — determines which discovery mechanism is used.
/// </summary>
public enum ScanTargetType
{
    /// <summary>TLS connect to host:port, read presented certificate chain</summary>
    TlsEndpoint,

    /// <summary>Enumerate certificates in Windows certificate stores via Windows tool server</summary>
    WindowsCertStore,

    /// <summary>Query vCenter/VCSA REST API for all managed certificates (VMCA, solution user, STS, ESXi)</summary>
    VCenterAppliance,

    /// <summary>Scan Linux certificate directories (/etc/ssl/certs, /etc/pki/tls, custom paths)</summary>
    LinuxCertPath
}
```

### `CertHealthStatus.cs`
```csharp
namespace LucidAdmin.Core.Enums;

/// <summary>
/// Health assessment of a discovered certificate.
/// </summary>
public enum CertHealthStatus
{
    /// <summary>Healthy — more than 60 days until expiration</summary>
    Healthy,

    /// <summary>Expiring soon — within configured threshold (default 60 days)</summary>
    Expiring,

    /// <summary>Expired — past NotAfter date</summary>
    Expired,

    /// <summary>Weak — uses deprecated algorithm (SHA-1) or small key (&lt;2048 RSA)</summary>
    Weak,

    /// <summary>Revoked — appears on CRL or OCSP reports revoked</summary>
    Revoked,

    /// <summary>Untrusted — chain is incomplete or root is not trusted</summary>
    Untrusted,

    /// <summary>Health status could not be determined</summary>
    Unknown
}
```

### `ScanJobStatus.cs`
```csharp
namespace LucidAdmin.Core.Enums;

/// <summary>
/// Status of a certificate scan job execution.
/// </summary>
public enum ScanJobStatus
{
    /// <summary>Scan is queued but not yet started</summary>
    Pending,

    /// <summary>Scan is currently running</summary>
    Running,

    /// <summary>Scan completed successfully</summary>
    Completed,

    /// <summary>Scan completed with some targets failing</summary>
    PartialFailure,

    /// <summary>Scan failed entirely</summary>
    Failed
}
```

## Task 2: New Entities

Create the following entity files in `LucidAdmin.Core/Entities/`:

### `ScanTarget.cs`
```csharp
using LucidAdmin.Core.Enums;

namespace LucidAdmin.Core.Entities;

/// <summary>
/// A target to be scanned for certificates — can be a TLS endpoint, Windows cert store,
/// vCenter appliance, or Linux cert directory. The cert agent scans these on a schedule.
/// </summary>
public class ScanTarget : BaseEntity
{
    /// <summary>Human-readable name (e.g., "vCenter Production", "DC01 LDAPS")</summary>
    public required string Name { get; set; }

    /// <summary>Optional description</summary>
    public string? Description { get; set; }

    /// <summary>Type of scan — determines which discovery mechanism is used</summary>
    public ScanTargetType TargetType { get; set; }

    /// <summary>Hostname or IP address of the target</summary>
    public required string Host { get; set; }

    /// <summary>Port to connect to (e.g., 443, 636, 8443). Null for cert store scans.</summary>
    public int? Port { get; set; }

    /// <summary>
    /// Additional configuration as JSON. Contents vary by TargetType:
    /// - TlsEndpoint: { "timeout_seconds": 10, "follow_redirects": false }
    /// - WindowsCertStore: { "store_names": ["My", "Root", "CA"], "store_location": "LocalMachine" }
    /// - VCenterAppliance: { "verify_ssl": true, "scan_esxi_hosts": true }
    /// - LinuxCertPath: { "paths": ["/etc/ssl/certs", "/etc/pki/tls/certs"] }
    /// </summary>
    public string? ConfigJson { get; set; }

    /// <summary>
    /// FK to ServiceAccount for targets requiring authentication (e.g., vCenter credentials).
    /// Null for simple TLS endpoint probes.
    /// </summary>
    public Guid? ServiceAccountId { get; set; }

    /// <summary>How often to scan this target, in hours. Default 24.</summary>
    public int ScanIntervalHours { get; set; } = 24;

    /// <summary>Whether this target is enabled for scanning</summary>
    public bool IsEnabled { get; set; } = true;

    /// <summary>When this target was last successfully scanned</summary>
    public DateTime? LastScannedAt { get; set; }

    /// <summary>Status of the last scan</summary>
    public ScanJobStatus? LastScanStatus { get; set; }

    /// <summary>Error from last scan if it failed</summary>
    public string? LastScanError { get; set; }

    /// <summary>
    /// Tags for grouping/filtering (comma-separated, e.g., "production,vmware,critical")
    /// </summary>
    public string? Tags { get; set; }

    // Navigation
    public ServiceAccount? ServiceAccount { get; set; }
    public ICollection<DiscoveredCertificate> DiscoveredCertificates { get; set; } = new List<DiscoveredCertificate>();
    public ICollection<ScanResult> ScanResults { get; set; } = new List<ScanResult>();
}
```

### `DiscoveredCertificate.cs`
```csharp
using LucidAdmin.Core.Enums;

namespace LucidAdmin.Core.Entities;

/// <summary>
/// A certificate discovered by scanning a ScanTarget. This is NOT the same as
/// IssuedCertificate (which tracks certs issued by Praxova's own internal CA).
/// DiscoveredCertificate tracks any cert found in the wild — customer's AD CS certs,
/// vCenter VMCA certs, Let's Encrypt certs, self-signed certs, etc.
/// </summary>
public class DiscoveredCertificate : BaseEntity
{
    /// <summary>FK to the scan target where this cert was found</summary>
    public Guid ScanTargetId { get; set; }

    /// <summary>Certificate subject CN</summary>
    public required string SubjectCN { get; set; }

    /// <summary>Full subject distinguished name</summary>
    public string? SubjectDN { get; set; }

    /// <summary>Issuer CN</summary>
    public required string IssuerCN { get; set; }

    /// <summary>Full issuer distinguished name</summary>
    public string? IssuerDN { get; set; }

    /// <summary>Serial number (hex, lowercase)</summary>
    public required string SerialNumber { get; set; }

    /// <summary>SHA-256 thumbprint (hex, lowercase)</summary>
    public required string Thumbprint { get; set; }

    /// <summary>When the certificate becomes valid</summary>
    public required DateTime NotBefore { get; set; }

    /// <summary>When the certificate expires</summary>
    public required DateTime NotAfter { get; set; }

    /// <summary>
    /// Comma-separated Subject Alternative Names (e.g., "DNS:vcenter.lab.local, DNS:vcsa.lab.local, IP:10.0.0.50")
    /// </summary>
    public string? SubjectAlternativeNames { get; set; }

    /// <summary>Key algorithm (e.g., "RSA", "ECDSA")</summary>
    public string? KeyAlgorithm { get; set; }

    /// <summary>Key size in bits (e.g., 2048, 4096, 256 for ECDSA P-256)</summary>
    public int? KeySizeBits { get; set; }

    /// <summary>Signature algorithm (e.g., "sha256WithRSAEncryption", "sha1WithRSAEncryption")</summary>
    public string? SignatureAlgorithm { get; set; }

    /// <summary>Is this a CA certificate (BasicConstraints CA:TRUE)?</summary>
    public bool IsCaCertificate { get; set; }

    /// <summary>How deep in the chain (0 = leaf, 1 = intermediate, 2+ = root or deeper)</summary>
    public int ChainDepth { get; set; }

    /// <summary>Is the full chain present and valid?</summary>
    public bool ChainComplete { get; set; }

    /// <summary>
    /// Usage category — provides semantic meaning for the cert's role.
    /// Stored as string for flexibility (e.g., "machine-ssl", "vmca-root", "solution-user",
    /// "sts-signing", "esxi-host", "ldaps", "web-server", "client-auth", "generic-tls")
    /// </summary>
    public string UsageCategory { get; set; } = "generic-tls";

    /// <summary>Computed health status based on expiry, chain, algorithm strength</summary>
    public CertHealthStatus HealthStatus { get; set; } = CertHealthStatus.Unknown;

    /// <summary>Days until expiration (computed, updated each scan)</summary>
    public int DaysUntilExpiry { get; set; }

    /// <summary>When this cert was first discovered</summary>
    public DateTime FirstDiscoveredAt { get; set; } = DateTime.UtcNow;

    /// <summary>When this cert was last seen in a scan (null = possibly removed)</summary>
    public DateTime LastSeenAt { get; set; } = DateTime.UtcNow;

    /// <summary>
    /// The full PEM-encoded certificate (optional — stored for deep inspection).
    /// May be null if the scan only captured metadata.
    /// </summary>
    public string? RawPem { get; set; }

    /// <summary>
    /// Additional metadata as JSON (e.g., vCenter solution user name, ESXi host name,
    /// Windows cert store name, extended key usage OIDs)
    /// </summary>
    public string? MetadataJson { get; set; }

    /// <summary>
    /// Whether this cert has been acknowledged/dismissed by an operator
    /// (e.g., known self-signed cert that doesn't need remediation)
    /// </summary>
    public bool IsAcknowledged { get; set; }

    /// <summary>Notes from an operator (e.g., "Vendor manages this cert, ignore expiry")</summary>
    public string? OperatorNotes { get; set; }

    // Navigation
    public ScanTarget ScanTarget { get; set; } = null!;
}
```

### `ScanResult.cs`
```csharp
using LucidAdmin.Core.Enums;

namespace LucidAdmin.Core.Entities;

/// <summary>
/// Records the result of a single scan execution against a ScanTarget.
/// Provides an audit trail of scan history and helps detect scan failures.
/// </summary>
public class ScanResult : BaseEntity
{
    /// <summary>FK to the scan target</summary>
    public Guid ScanTargetId { get; set; }

    /// <summary>When the scan started</summary>
    public DateTime StartedAt { get; set; }

    /// <summary>When the scan finished (null if still running)</summary>
    public DateTime? CompletedAt { get; set; }

    /// <summary>Scan execution status</summary>
    public ScanJobStatus Status { get; set; } = ScanJobStatus.Pending;

    /// <summary>How many certificates were discovered in this scan</summary>
    public int CertsDiscovered { get; set; }

    /// <summary>How many certs changed since the previous scan (new, expired, renewed)</summary>
    public int CertsChanged { get; set; }

    /// <summary>How many certs are currently in Expiring or Expired status</summary>
    public int CertsExpiring { get; set; }

    /// <summary>How many new certs were found that weren't in the previous scan</summary>
    public int CertsNew { get; set; }

    /// <summary>Error message if the scan failed or partially failed</summary>
    public string? ErrorMessage { get; set; }

    /// <summary>
    /// Duration of the scan in milliseconds
    /// </summary>
    public long? DurationMs { get; set; }

    /// <summary>
    /// Which agent executed this scan (for multi-agent deployments)
    /// </summary>
    public string? ExecutedByAgent { get; set; }

    // Navigation
    public ScanTarget ScanTarget { get; set; } = null!;
}
```

## Task 3: Entity Configurations

Create the following in `LucidAdmin.Infrastructure/Data/Configurations/`:

### `ScanTargetConfiguration.cs`
```csharp
using LucidAdmin.Core.Entities;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Metadata.Builders;

namespace LucidAdmin.Infrastructure.Data.Configurations;

public class ScanTargetConfiguration : IEntityTypeConfiguration<ScanTarget>
{
    public void Configure(EntityTypeBuilder<ScanTarget> builder)
    {
        builder.HasKey(s => s.Id);
        builder.HasIndex(s => s.Name).IsUnique();
        builder.HasIndex(s => s.TargetType);
        builder.HasIndex(s => s.IsEnabled);

        builder.Property(s => s.Name).IsRequired().HasMaxLength(200);
        builder.Property(s => s.Description).HasMaxLength(1000);
        builder.Property(s => s.Host).IsRequired().HasMaxLength(500);
        builder.Property(s => s.ConfigJson).HasMaxLength(4000);
        builder.Property(s => s.LastScanError).HasMaxLength(2000);
        builder.Property(s => s.Tags).HasMaxLength(500);

        // Store enum as string for readability in SQLite
        builder.Property(s => s.TargetType).HasConversion<string>().HasMaxLength(50);
        builder.Property(s => s.LastScanStatus).HasConversion<string>().HasMaxLength(50);

        builder.HasOne(s => s.ServiceAccount)
            .WithMany()
            .HasForeignKey(s => s.ServiceAccountId)
            .OnDelete(DeleteBehavior.SetNull);

        builder.HasMany(s => s.DiscoveredCertificates)
            .WithOne(d => d.ScanTarget)
            .HasForeignKey(d => d.ScanTargetId)
            .OnDelete(DeleteBehavior.Cascade);

        builder.HasMany(s => s.ScanResults)
            .WithOne(r => r.ScanTarget)
            .HasForeignKey(r => r.ScanTargetId)
            .OnDelete(DeleteBehavior.Cascade);
    }
}
```

### `DiscoveredCertificateConfiguration.cs`
```csharp
using LucidAdmin.Core.Entities;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Metadata.Builders;

namespace LucidAdmin.Infrastructure.Data.Configurations;

public class DiscoveredCertificateConfiguration : IEntityTypeConfiguration<DiscoveredCertificate>
{
    public void Configure(EntityTypeBuilder<DiscoveredCertificate> builder)
    {
        builder.HasKey(d => d.Id);

        // Unique cert per scan target (same thumbprint shouldn't appear twice for same target)
        builder.HasIndex(d => new { d.ScanTargetId, d.Thumbprint }).IsUnique();

        // Query indexes
        builder.HasIndex(d => d.HealthStatus);
        builder.HasIndex(d => d.NotAfter);  // For "expiring soon" queries
        builder.HasIndex(d => d.Thumbprint);
        builder.HasIndex(d => d.LastSeenAt);

        builder.Property(d => d.SubjectCN).IsRequired().HasMaxLength(500);
        builder.Property(d => d.SubjectDN).HasMaxLength(2000);
        builder.Property(d => d.IssuerCN).IsRequired().HasMaxLength(500);
        builder.Property(d => d.IssuerDN).HasMaxLength(2000);
        builder.Property(d => d.SerialNumber).IsRequired().HasMaxLength(128);
        builder.Property(d => d.Thumbprint).IsRequired().HasMaxLength(128);
        builder.Property(d => d.SubjectAlternativeNames).HasMaxLength(4000);
        builder.Property(d => d.KeyAlgorithm).HasMaxLength(50);
        builder.Property(d => d.SignatureAlgorithm).HasMaxLength(100);
        builder.Property(d => d.UsageCategory).HasMaxLength(100);
        builder.Property(d => d.RawPem).HasMaxLength(8000);
        builder.Property(d => d.MetadataJson).HasMaxLength(4000);
        builder.Property(d => d.OperatorNotes).HasMaxLength(2000);

        builder.Property(d => d.HealthStatus).HasConversion<string>().HasMaxLength(50);
    }
}
```

### `ScanResultConfiguration.cs`
```csharp
using LucidAdmin.Core.Entities;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Metadata.Builders;

namespace LucidAdmin.Infrastructure.Data.Configurations;

public class ScanResultConfiguration : IEntityTypeConfiguration<ScanResult>
{
    public void Configure(EntityTypeBuilder<ScanResult> builder)
    {
        builder.HasKey(r => r.Id);

        builder.HasIndex(r => r.ScanTargetId);
        builder.HasIndex(r => r.StartedAt);
        builder.HasIndex(r => r.Status);

        builder.Property(r => r.ErrorMessage).HasMaxLength(4000);
        builder.Property(r => r.ExecutedByAgent).HasMaxLength(200);
        builder.Property(r => r.Status).HasConversion<string>().HasMaxLength(50);
    }
}
```

## Task 4: Register in DbContext

Add these three DbSets to `LucidAdmin.Infrastructure/Data/LucidDbContext.cs` alongside the existing ones:

```csharp
public DbSet<ScanTarget> ScanTargets { get; set; } = null!;
public DbSet<DiscoveredCertificate> DiscoveredCertificates { get; set; } = null!;
public DbSet<ScanResult> ScanResults { get; set; } = null!;
```

## Task 5: Repository Interfaces

Create in `LucidAdmin.Core/Interfaces/Repositories/`:

### `IScanTargetRepository.cs`
```csharp
using LucidAdmin.Core.Entities;
using LucidAdmin.Core.Enums;

namespace LucidAdmin.Core.Interfaces.Repositories;

public interface IScanTargetRepository : IRepository<ScanTarget>
{
    Task<ScanTarget?> GetByNameAsync(string name);
    Task<IEnumerable<ScanTarget>> GetEnabledAsync();
    Task<IEnumerable<ScanTarget>> GetByTypeAsync(ScanTargetType type);
    Task<IEnumerable<ScanTarget>> GetDueScanAsync();
}
```

### `IDiscoveredCertificateRepository.cs`
```csharp
using LucidAdmin.Core.Entities;
using LucidAdmin.Core.Enums;

namespace LucidAdmin.Core.Interfaces.Repositories;

public interface IDiscoveredCertificateRepository : IRepository<DiscoveredCertificate>
{
    Task<DiscoveredCertificate?> GetByThumbprintAndTargetAsync(Guid scanTargetId, string thumbprint);
    Task<IEnumerable<DiscoveredCertificate>> GetByScanTargetAsync(Guid scanTargetId);
    Task<IEnumerable<DiscoveredCertificate>> GetByHealthStatusAsync(CertHealthStatus status);
    Task<IEnumerable<DiscoveredCertificate>> GetExpiringWithinDaysAsync(int days);
    Task<IEnumerable<DiscoveredCertificate>> GetAllActiveAsync();
    Task<CertInventorySummary> GetSummaryAsync();
}

/// <summary>
/// Summary statistics for the certificate inventory dashboard.
/// </summary>
public class CertInventorySummary
{
    public int TotalCertificates { get; set; }
    public int HealthyCertificates { get; set; }
    public int ExpiringCertificates { get; set; }
    public int ExpiredCertificates { get; set; }
    public int WeakCertificates { get; set; }
    public int UntrustedCertificates { get; set; }
    public int UnknownCertificates { get; set; }
    public int TotalScanTargets { get; set; }
    public int EnabledScanTargets { get; set; }
    public DateTime? LastScanTime { get; set; }
}
```

### `IScanResultRepository.cs`
```csharp
using LucidAdmin.Core.Entities;

namespace LucidAdmin.Core.Interfaces.Repositories;

public interface IScanResultRepository : IRepository<ScanResult>
{
    Task<IEnumerable<ScanResult>> GetByScanTargetAsync(Guid scanTargetId, int limit = 20);
    Task<ScanResult?> GetLatestByScanTargetAsync(Guid scanTargetId);
}
```

## Task 6: Repository Implementations

Create in `LucidAdmin.Infrastructure/Repositories/`:

### `ScanTargetRepository.cs`

Implement `IScanTargetRepository`. The `GetDueScanAsync` method should return targets where `IsEnabled == true` AND either `LastScannedAt` is null OR `LastScannedAt + ScanIntervalHours < DateTime.UtcNow`.

```csharp
// Follow the exact pattern in Repository.cs for base operations.
// Use .Include(s => s.ServiceAccount) on GetByIdAsync and GetByNameAsync.
// GetDueScanAsync logic:
//   enabled targets where LastScannedAt is null
//   OR LastScannedAt.Value.AddHours(ScanIntervalHours) <= DateTime.UtcNow
```

### `DiscoveredCertificateRepository.cs`

Implement `IDiscoveredCertificateRepository`. The `GetSummaryAsync` method should use `GroupBy` on `HealthStatus` and also query scan target counts.

### `ScanResultRepository.cs`

Implement `IScanResultRepository`. Use `.OrderByDescending(r => r.StartedAt)` and `.Take(limit)` for the history query.

## Task 7: Register DI

In `LucidAdmin.Infrastructure/DependencyInjection.cs`, add the three repository registrations following the existing pattern (look for how `IToolServerRepository` etc. are registered — use the same pattern):

```csharp
services.AddScoped<IScanTargetRepository, ScanTargetRepository>();
services.AddScoped<IDiscoveredCertificateRepository, DiscoveredCertificateRepository>();
services.AddScoped<IScanResultRepository, ScanResultRepository>();
```

## Task 8: REST API Endpoints

### `ScanTargetEndpoints.cs` in `LucidAdmin.Web/Endpoints/`

```
Group: /api/scan-targets
Auth: RequireAuthorization

GET    /                                → List all scan targets
GET    /{id:guid}                       → Get scan target by ID (include discovered cert count)
GET    /name/{name}                     → Get scan target by name
POST   /                                → Create scan target
PUT    /{id:guid}                       → Update scan target
DELETE /{id:guid}                       → Delete scan target (cascades to certs and results)
GET    /{id:guid}/certificates          → List discovered certs for this target
GET    /{id:guid}/scan-history          → List scan results for this target (limit=20)
POST   /{id:guid}/scan                  → Trigger an immediate scan (returns 202 Accepted — the agent will pick it up; for now just sets LastScanStatus to Pending)
GET    /due                             → List targets due for scanning (used by cert agent)
```

Create request/response DTOs in `LucidAdmin.Web/Models/` as needed (e.g., `CreateScanTargetRequest`, `UpdateScanTargetRequest`). Follow the pattern in `ToolServerEndpoints.cs` — use records for request DTOs, and map entities to anonymous objects or response records for output (don't expose navigation properties directly).

### `CertInventoryEndpoints.cs` in `LucidAdmin.Web/Endpoints/`

```
Group: /api/cert-inventory
Auth: RequireAuthorization

GET    /                                → List all discovered certificates (supports query params: ?health=Expiring&days=30&targetId=xxx)
GET    /{id:guid}                       → Get single discovered cert by ID (full detail including RawPem)
GET    /summary                         → Dashboard summary (CertInventorySummary)
GET    /expiring                        → Certs expiring within N days (default 60, ?days=30 override)
PUT    /{id:guid}/acknowledge           → Mark cert as acknowledged (operator dismissal)
PUT    /{id:guid}/notes                 → Update operator notes on a cert
GET    /by-thumbprint/{thumbprint}      → Find cert by thumbprint across all targets
```

### `ScanResultEndpoints.cs` in `LucidAdmin.Web/Endpoints/`

```
Group: /api/scan-results
Auth: RequireAuthorization

GET    /                                → List recent scan results across all targets (limit=50)
GET    /{id:guid}                       → Get single scan result
POST   /                                → Create a scan result (called by cert agent to record scan execution)
PUT    /{id:guid}                       → Update scan result (called by cert agent to record completion)
```

Also add an endpoint the cert agent will call to upsert discovered certificates:

```
POST   /api/cert-inventory/bulk-upsert  → Accept array of discovered certs from agent scan
                                          Upsert by (ScanTargetId, Thumbprint) — update LastSeenAt,
                                          HealthStatus, DaysUntilExpiry on existing; insert new ones.
                                          Return { inserted: N, updated: N, removed: N }
```

The bulk-upsert endpoint should also mark certs as "stale" if they were previously seen for a target but are NOT in the current batch — set `HealthStatus = Unknown` and don't update `LastSeenAt`. This detects removed certificates.

## Task 9: Register Endpoints

In `LucidAdmin.Web/Program.cs`, add these alongside the existing endpoint registrations:

```csharp
app.MapScanTargetEndpoints();
app.MapCertInventoryEndpoints();
app.MapScanResultEndpoints();
```

## Task 10: Generate Migration

After all code is written and compiles, generate an EF Core migration:

```bash
cd /home/alton/Documents/lucid-it-agent/admin/dotnet
dotnet ef migrations add CertificateDiscovery \
    --project src/LucidAdmin.Infrastructure \
    --startup-project src/LucidAdmin.Web
```

## Verification

After all files are created:

1. Run `dotnet build` from `admin/dotnet/` — must compile cleanly
2. Verify the migration was generated in `LucidAdmin.Infrastructure/Migrations/`
3. Spot-check that `ScanTargetConfiguration` applies the unique index on Name
4. Spot-check that `DiscoveredCertificateConfiguration` applies the composite unique index on (ScanTargetId, Thumbprint)

## Important Notes

- Do NOT modify any existing entities or endpoints — this is purely additive
- The `IssuedCertificate` entity (Praxova's own PKI certs) is separate from `DiscoveredCertificate` (external certs found by scanning). They serve different purposes and should NOT be merged.
- Enum values are stored as strings in SQLite (`.HasConversion<string>()`) for readability — this is the same pattern used elsewhere in the project
- The `ServiceAccountId` FK on `ScanTarget` is how vCenter credentials are referenced — the cert agent will look up the credential from the portal's secrets store when it needs to authenticate to vCenter. Don't add any credential fields directly on ScanTarget.
- The `bulk-upsert` endpoint is the critical data path — it's what the cert agent calls after each scan to update the inventory. Make sure the upsert logic handles the (ScanTargetId, Thumbprint) composite key correctly.

## What Comes Next (NOT in this prompt)

- Phase S2: Linux Tool Server scaffold + cert-endpoint-probe capability
- Phase S3: vCenter cert discovery integration
- Phase S4: Agent wiring (scheduled trigger, cert-discovery workflow)
- Phase S5: Portal dashboard UI
