using Praxova.Admin.Core.Entities;
using Praxova.Admin.Core.Enums;
using Praxova.Admin.Core.Interfaces.Repositories;
using Praxova.Admin.Infrastructure.Data;
using Microsoft.EntityFrameworkCore;

namespace Praxova.Admin.Infrastructure.Repositories;

public class DiscoveredCertificateRepository : Repository<DiscoveredCertificate>, IDiscoveredCertificateRepository
{
    public DiscoveredCertificateRepository(PraxovaDbContext context) : base(context) { }

    public async Task<DiscoveredCertificate?> GetByThumbprintAndTargetAsync(Guid scanTargetId, string thumbprint)
    {
        return await _dbSet
            .FirstOrDefaultAsync(d => d.ScanTargetId == scanTargetId && d.Thumbprint == thumbprint);
    }

    public async Task<IEnumerable<DiscoveredCertificate>> GetByScanTargetAsync(Guid scanTargetId)
    {
        return await _dbSet
            .Where(d => d.ScanTargetId == scanTargetId)
            .OrderBy(d => d.NotAfter)
            .ToListAsync();
    }

    public async Task<IEnumerable<DiscoveredCertificate>> GetByHealthStatusAsync(CertHealthStatus status)
    {
        return await _dbSet
            .Include(d => d.ScanTarget)
            .Where(d => d.HealthStatus == status)
            .OrderBy(d => d.NotAfter)
            .ToListAsync();
    }

    public async Task<IEnumerable<DiscoveredCertificate>> GetExpiringWithinDaysAsync(int days)
    {
        var cutoff = DateTime.UtcNow.AddDays(days);
        return await _dbSet
            .Include(d => d.ScanTarget)
            .Where(d => d.NotAfter <= cutoff && d.NotAfter > DateTime.UtcNow)
            .OrderBy(d => d.NotAfter)
            .ToListAsync();
    }

    public async Task<IEnumerable<DiscoveredCertificate>> GetAllActiveAsync()
    {
        return await _dbSet
            .Include(d => d.ScanTarget)
            .OrderBy(d => d.NotAfter)
            .ToListAsync();
    }

    public async Task<CertInventorySummary> GetSummaryAsync()
    {
        var certs = await _dbSet.ToListAsync();
        var statusGroups = certs.GroupBy(c => c.HealthStatus)
            .ToDictionary(g => g.Key, g => g.Count());

        var scanTargetCount = await _context.ScanTargets.CountAsync();
        var enabledTargetCount = await _context.ScanTargets.CountAsync(s => s.IsEnabled);
        var lastScan = await _context.ScanResults
            .OrderByDescending(r => r.CompletedAt)
            .Select(r => r.CompletedAt)
            .FirstOrDefaultAsync();

        return new CertInventorySummary
        {
            TotalCertificates = certs.Count,
            HealthyCertificates = statusGroups.GetValueOrDefault(CertHealthStatus.Healthy),
            ExpiringCertificates = statusGroups.GetValueOrDefault(CertHealthStatus.Expiring),
            ExpiredCertificates = statusGroups.GetValueOrDefault(CertHealthStatus.Expired),
            WeakCertificates = statusGroups.GetValueOrDefault(CertHealthStatus.Weak),
            UntrustedCertificates = statusGroups.GetValueOrDefault(CertHealthStatus.Untrusted),
            UnknownCertificates = statusGroups.GetValueOrDefault(CertHealthStatus.Unknown),
            TotalScanTargets = scanTargetCount,
            EnabledScanTargets = enabledTargetCount,
            LastScanTime = lastScan
        };
    }
}
