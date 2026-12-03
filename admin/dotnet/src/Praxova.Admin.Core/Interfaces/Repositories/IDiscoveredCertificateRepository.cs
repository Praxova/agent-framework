using Praxova.Admin.Core.Entities;
using Praxova.Admin.Core.Enums;

namespace Praxova.Admin.Core.Interfaces.Repositories;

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
