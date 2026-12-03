using Praxova.Admin.Core.Entities;
using Praxova.Admin.Core.Enums;
using Praxova.Admin.Core.Interfaces.Repositories;
using Praxova.Admin.Infrastructure.Data;
using Microsoft.EntityFrameworkCore;

namespace Praxova.Admin.Infrastructure.Repositories;

public class ScanTargetRepository : Repository<ScanTarget>, IScanTargetRepository
{
    public ScanTargetRepository(PraxovaDbContext context) : base(context) { }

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
