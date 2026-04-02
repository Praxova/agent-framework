using LucidAdmin.Core.Entities;

namespace LucidAdmin.Core.Interfaces.Repositories;

public interface IScanResultRepository : IRepository<ScanResult>
{
    Task<IEnumerable<ScanResult>> GetByScanTargetAsync(Guid scanTargetId, int limit = 20);
    Task<ScanResult?> GetLatestByScanTargetAsync(Guid scanTargetId);
}
