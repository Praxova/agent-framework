using LucidAdmin.Core.Entities;
using LucidAdmin.Core.Interfaces.Repositories;
using LucidAdmin.Infrastructure.Data;
using Microsoft.EntityFrameworkCore;

namespace LucidAdmin.Infrastructure.Repositories;

public class ScanResultRepository : Repository<ScanResult>, IScanResultRepository
{
    public ScanResultRepository(LucidDbContext context) : base(context) { }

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
