using System.Text.Json;
using Praxova.Admin.Core.Entities;
using Praxova.Admin.Core.Enums;
using Praxova.Admin.Core.Interfaces.Repositories;
using Praxova.Admin.Infrastructure.Data;
using Praxova.Admin.Infrastructure.Services;
using Microsoft.EntityFrameworkCore;

namespace Praxova.Admin.Infrastructure.Repositories;

/// <summary>
/// Repository implementation for Agent entity.
/// </summary>
public class AgentRepository : Repository<Agent>, IAgentRepository
{
    private readonly AuditChainService _auditChain;

    public AgentRepository(PraxovaDbContext context, AuditChainService auditChain) : base(context)
    {
        _auditChain = auditChain;
    }

    /// <summary>
    /// Saves the agent. If its LLM or ServiceNow account changed, the agent's API keys follow in
    /// the same save: the replaced account leaves their allowed list and the new one joins it.
    /// Without this, a key created before the accounts were assigned could never read them.
    /// Each changed key is recorded in the audit chain.
    /// </summary>
    public override async Task UpdateAsync(Agent entity, CancellationToken ct = default)
    {
        var before = await _dbSet.AsNoTracking()
            .Where(a => a.Id == entity.Id)
            .Select(a => new { a.LlmServiceAccountId, a.ServiceNowAccountId })
            .FirstOrDefaultAsync(ct);

        var changedKeys = new List<ApiKey>();
        HashSet<Guid> removed = new(), added = new();
        if (before != null)
        {
            var oldIds = AccountIds(before.LlmServiceAccountId, before.ServiceNowAccountId);
            var newIds = AccountIds(entity.LlmServiceAccountId, entity.ServiceNowAccountId);
            removed = oldIds.Except(newIds).ToHashSet();
            added = newIds.Except(oldIds).ToHashSet();
            if (removed.Count > 0 || added.Count > 0)
                changedKeys = await UpdateKeyAccountsAsync(entity.Id, removed, added, ct);
        }

        // Agent and keys are saved together
        await base.UpdateAsync(entity, ct);

        foreach (var key in changedKeys)
        {
            await _auditChain.InsertAsync(new AuditEvent
            {
                AgentId = entity.Id,
                Action = AuditAction.ApiKeyAllowedAccountsChanged,
                PerformedBy = "System",
                TargetResource = key.KeyPrefix,
                Success = true,
                DetailsJson = JsonSerializer.Serialize(new
                {
                    action = "api-key-allowed-accounts-followed-agent",
                    keyId = key.Id,
                    agentId = entity.Id,
                    removedServiceAccountIds = removed,
                    addedServiceAccountIds = added
                })
            }, ct);
        }
    }

    private async Task<List<ApiKey>> UpdateKeyAccountsAsync(
        Guid agentId, HashSet<Guid> removed, HashSet<Guid> added, CancellationToken ct)
    {
        var keys = await _context.Set<ApiKey>().Where(k => k.AgentId == agentId).ToListAsync(ct);
        foreach (var key in keys)
        {
            // A long-lived Blazor context may hold an outdated copy of the key
            await _context.Entry(key).ReloadAsync(ct);

            var allowed = ParseAccountIds(key.AllowedServiceAccountIds);
            allowed.ExceptWith(removed);
            allowed.UnionWith(added);
            key.AllowedServiceAccountIds = JsonSerializer.Serialize(allowed);
            key.UpdatedAt = DateTime.UtcNow;
        }
        return keys;
    }

    private static HashSet<Guid> AccountIds(params Guid?[] ids) =>
        ids.Where(id => id.HasValue).Select(id => id!.Value).ToHashSet();

    private static HashSet<Guid> ParseAccountIds(string? json)
    {
        if (string.IsNullOrEmpty(json))
            return new HashSet<Guid>();

        try
        {
            return JsonSerializer.Deserialize<HashSet<Guid>>(json) ?? new HashSet<Guid>();
        }
        catch (JsonException)
        {
            return new HashSet<Guid>();
        }
    }

    public async Task<Agent?> GetByNameAsync(string name, CancellationToken ct = default)
    {
        return await _dbSet
            .Include(a => a.AuditEvents)
            .FirstOrDefaultAsync(a => a.Name == name, ct);
    }

    public async Task<IEnumerable<Agent>> GetByStatusAsync(AgentStatus status, CancellationToken ct = default)
    {
        return await _dbSet
            .Where(a => a.Status == status)
            .ToListAsync(ct);
    }

    public async Task<IEnumerable<Agent>> GetEnabledAsync(CancellationToken ct = default)
    {
        return await _dbSet
            .Where(a => a.IsEnabled)
            .ToListAsync(ct);
    }

    public async Task UpdateHeartbeatAsync(Guid id, CancellationToken ct = default)
    {
        var agent = await GetByIdAsync(id, ct);
        if (agent != null)
        {
            agent.LastHeartbeat = DateTime.UtcNow;
            await UpdateAsync(agent, ct);
        }
    }

    public async Task UpdateStatusAsync(Guid id, AgentStatus status, CancellationToken ct = default)
    {
        var agent = await GetByIdAsync(id, ct);
        if (agent != null)
        {
            agent.Status = status;
            agent.UpdatedAt = DateTime.UtcNow;
            await UpdateAsync(agent, ct);
        }
    }
}
