using Microsoft.EntityFrameworkCore;
using Praxova.Admin.Core.Entities;
using Praxova.Admin.Core.Interfaces.Repositories;
using Praxova.Admin.Infrastructure.Data;

namespace Praxova.Admin.Infrastructure.Repositories;

public class ExampleSetRepository : Repository<ExampleSet>, IExampleSetRepository
{
    public ExampleSetRepository(PraxovaDbContext context) : base(context) { }

    public async Task<ExampleSet?> GetWithExamplesAsync(Guid id, CancellationToken ct = default)
    {
        return await _dbSet
            .Include(e => e.TicketCategory)
            .Include(e => e.Examples.OrderBy(ex => ex.SortOrder))
                .ThenInclude(ex => ex.TicketCategory)
            .FirstOrDefaultAsync(e => e.Id == id, ct);
    }

    public override async Task<IEnumerable<ExampleSet>> GetAllAsync(CancellationToken ct = default)
    {
        return await _dbSet
            .Include(e => e.TicketCategory)
            .Include(e => e.Examples)
            .OrderBy(e => e.Name)
            .ToListAsync(ct);
    }

    public async Task<IEnumerable<ExampleSet>> GetByCategoryIdAsync(Guid categoryId, CancellationToken ct = default)
    {
        return await _dbSet
            .Include(e => e.TicketCategory)
            .Include(e => e.Examples)
            .Where(e => e.TicketCategoryId == categoryId)
            .OrderBy(e => e.Name)
            .ToListAsync(ct);
    }

    public async Task<IEnumerable<ExampleSet>> GetAllActiveWithExamplesAsync(CancellationToken ct = default)
    {
        return await _dbSet
            .Where(e => e.IsActive)
            .Include(e => e.TicketCategory)
            .Include(e => e.Examples.Where(ex => ex.IsActive).OrderBy(ex => ex.SortOrder))
                .ThenInclude(ex => ex.TicketCategory)
            .OrderBy(e => e.TicketCategoryId)
            .ThenBy(e => e.Name)
            .ToListAsync(ct);
    }

    public async Task<bool> ExistsAsync(string name, CancellationToken ct = default)
    {
        return await _dbSet.AnyAsync(e => e.Name == name, ct);
    }
}
