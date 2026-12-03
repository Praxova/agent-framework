using Praxova.Admin.Core.Entities;
using Praxova.Admin.Core.Interfaces.Repositories;
using Praxova.Admin.Infrastructure.Data;
using Microsoft.EntityFrameworkCore;

namespace Praxova.Admin.Infrastructure.Repositories;

public class ScanResultRepository : Repository<ScanResult>, IScanResultRepository
{
    public ScanResultRepository(PraxovaDbContext context) : base(context) { }

    public async Task<IEnumerable<ScanResult>> GetByScanTargetAsync(Guid scanTargetId, int limit = 20)
    {
        return await _dbSet
            .Where(r => r.ScanTargetId == scanTargetId)
            .OrderByDescending(r => r.StartedAt)
            .Take(limit)
            .ToListAsync();
    }

    public async Task<ScanResult?> GetLatestByScanTargetAsync(Guid scanTargetId)
    {
        return await _dbSet
            .Where(r => r.ScanTargetId == scanTargetId)
            .OrderByDescending(r => r.StartedAt)
            .FirstOrDefaultAsync();
    }
}
