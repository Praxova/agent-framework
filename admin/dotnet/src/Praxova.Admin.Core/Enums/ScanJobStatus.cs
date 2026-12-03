namespace Praxova.Admin.Core.Enums;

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
