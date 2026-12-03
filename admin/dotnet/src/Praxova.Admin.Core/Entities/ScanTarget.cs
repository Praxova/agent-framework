using Praxova.Admin.Core.Enums;

namespace Praxova.Admin.Core.Entities;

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
