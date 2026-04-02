using LucidAdmin.Core.Entities;
using LucidAdmin.Core.Enums;
using LucidAdmin.Core.Interfaces.Repositories;
using LucidAdmin.Infrastructure.Data;
using Microsoft.EntityFrameworkCore;

namespace LucidAdmin.Infrastructure.Repositories;

public class ScanTargetRepository : Repository<ScanTarget>, IScanTargetRepository
{
    public ScanTargetRepository(LucidDbContext context) : base(context) { }

    public new async Task<ScanTarget?> GetByIdAsync(Guid id, CancellationToken ct = default)
    {
        return await _dbSet
            .Include(s => s.ServiceAccount)
            .FirstOrDefaultAsync(s => s.Id == id, ct);
    }

    public async Task<ScanTarget?> GetByNameAsync(string name)
    {
        return await _dbSet
            .Include(s => s.ServiceAccount)
            .AsNoTracking()
            .FirstOrDefaultAsync(s => s.Name == name);
    }

    public async Task<IEnumerable<ScanTarget>> GetEnabledAsync()
    {
        return await _dbSet
            .Include(s => s.ServiceAccount)
            .Where(s => s.IsEnabled)
            .ToListAsync();
    }

    public async Task<IEnumerable<ScanTarget>> GetByTypeAsync(ScanTargetType type)
    {
        return await _dbSet
            .Include(s => s.ServiceAccount)
            .Where(s => s.TargetType == type)
            .ToListAsync();
    }

    public async Task<IEnumerable<ScanTarget>> GetDueScanAsync()
    {
        var now = DateTime.UtcNow;
        return await _dbSet
            .Where(s => s.IsEnabled &&
                (s.LastScannedAt == null ||
                 s.LastScannedAt.Value.AddHours(s.ScanIntervalHours) <= now))
            .ToListAsync();
    }
}
