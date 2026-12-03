using Praxova.Admin.Core.Entities;

namespace Praxova.Admin.Core.Interfaces.Repositories;

public interface IScanResultRepository : IRepository<ScanResult>
{
    Task<IEnumerable<ScanResult>> GetByScanTargetAsync(Guid scanTargetId, int limit = 20);
    Task<ScanResult?> GetLatestByScanTargetAsync(Guid scanTargetId);
}
