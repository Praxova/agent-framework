using Praxova.Admin.Core.Entities;
using Praxova.Admin.Core.Enums;

namespace Praxova.Admin.Core.Interfaces.Repositories;

public interface ICapabilityMappingRepository : IRepository<CapabilityMapping>
{
    Task<IEnumerable<CapabilityMapping>> GetByToolServerIdAsync(Guid toolServerId, CancellationToken ct = default);
    Task<IEnumerable<CapabilityMapping>> GetByServiceAccountIdAsync(Guid serviceAccountId, CancellationToken ct = default);
    Task<CapabilityMapping?> GetByToolServerAndCapabilityAsync(Guid toolServerId, string capabilityId, CancellationToken ct = default);
}
