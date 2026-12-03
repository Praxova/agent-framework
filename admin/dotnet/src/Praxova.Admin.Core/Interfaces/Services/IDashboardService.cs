using Praxova.Admin.Core.Models;

namespace Praxova.Admin.Core.Interfaces.Services;

public interface IDashboardService
{
    Task<DashboardStats> GetStatsAsync(int recentAuditCount = 10, CancellationToken ct = default);
}
