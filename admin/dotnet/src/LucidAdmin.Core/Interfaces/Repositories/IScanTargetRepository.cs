using LucidAdmin.Core.Entities;
using LucidAdmin.Core.Enums;

namespace LucidAdmin.Core.Interfaces.Repositories;

public interface IScanTargetRepository : IRepository<ScanTarget>
{
    Task<ScanTarget?> GetByNameAsync(string name);
    Task<IEnumerable<ScanTarget>> GetEnabledAsync();
    Task<IEnumerable<ScanTarget>> GetByTypeAsync(ScanTargetType type);
    Task<IEnumerable<ScanTarget>> GetDueScanAsync();
}
