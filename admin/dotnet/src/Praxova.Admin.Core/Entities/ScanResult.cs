using Praxova.Admin.Core.Enums;

namespace Praxova.Admin.Core.Entities;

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
