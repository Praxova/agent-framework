using Praxova.Admin.Core.Entities;
using Praxova.Admin.Core.Enums;

namespace Praxova.Admin.Core.Interfaces.Repositories;

public interface IScanTargetRepository : IRepository<ScanTarget>
{
    Task<ScanTarget?> GetByNameAsync(string name);
    Task<IEnumerable<ScanTarget>> GetEnabledAsync();
    Task<IEnumerable<ScanTarget>> GetByTypeAsync(ScanTargetType type);
    Task<IEnumerable<ScanTarget>> GetDueScanAsync();
}
