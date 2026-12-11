using System.Security.Claims;
using System.Text.Json;
using Praxova.Admin.Core.Entities;
using Praxova.Admin.Core.Enums;
using Praxova.Admin.Core.Interfaces.Credentials;
using Praxova.Admin.Core.Interfaces.Repositories;
using Praxova.Admin.Infrastructure.Data;
using Praxova.Admin.Web.Authorization;
using Microsoft.EntityFrameworkCore;

namespace Praxova.Admin.Web.Endpoints;

/// <summary>
/// API endpoints for agent configuration retrieval and heartbeat reporting.
/// Used by Python agents at startup to get their full configuration. The configuration contains
/// decrypted credentials, so an agent key is only served its own agent (see <see cref="AgentCaller"/>).
/// </summary>
public static class AgentConfigurationEndpoints
{
    public static void MapAgentConfigurationEndpoints(this IEndpointRouteBuilder routes)
    {
        var group = routes.MapGroup("/api/agents")
            .WithTags("Agent Configuration")
            .RequireAuthorization(AuthorizationPolicies.AgentSelfAccess);

        // GET /api/agents/{name}/configuration
        group.MapGet("/{name}/configuration", GetAgentConfiguration)
            .WithName("GetAgentConfiguration")
            .Produces<AgentConfigurationResponse>(StatusCodes.Status200OK)
            .Produces(StatusCodes.Status403Forbidden)
            .Produces<ConfigurationErrorResponse>(StatusCodes.Status404NotFound)
            .Produces<ConfigurationErrorResponse>(StatusCodes.Status400BadRequest)
            .Produces<ConfigurationIncompleteResponse>(StatusCodes.Status422UnprocessableEntity);

        // POST /api/agents/{name}/runtime/heartbeat
        group.MapPost("/{name}/runtime/heartbeat", ReportAgentHeartbeat)
            .WithName("ReportAgentRuntimeHeartbeat")
            .Produces<AgentRuntimeHeartbeatResponse>(StatusCodes.Status200OK)
            .Produces(StatusCodes.Status403Forbidden)
            .Produces<ConfigurationErrorResponse>(StatusCodes.Status404NotFound);

        // POST /api/agents/by-name/{name}/runtime/heartbeat
        // Matches the URL pattern the agent runtime sends
        group.MapPost("/by-name/{name}/runtime/heartbeat", ReportAgentHeartbeat)
            .WithName("ReportAgentRuntimeHeartbeatByName")
            .Produces<AgentRuntimeHeartbeatResponse>(StatusCodes.Status200OK)
            .Produces(StatusCodes.Status403Forbidden)
            .Produces<ConfigurationErrorResponse>(StatusCodes.Status404NotFound);
    }

    private static async Task<IResult> GetAgentConfiguration(
        string name,
        PraxovaDbContext db,
        ICredentialService credentialService,
        IAuditEventRepository auditRepository,
        ILogger<Program> logger,
        ClaimsPrincipal user,
        CancellationToken ct = default)
    {
        // Find agent by name, including ServiceAccount relationships
        var agent = await db.Agents
            .Include(a => a.LlmServiceAccount)
            .Include(a => a.ServiceNowAccount)
            .FirstOrDefaultAsync(a => a.Name == name, ct);

        if (agent == null)
        {
            return Results.NotFound(new ConfigurationErrorResponse
            {
                Error = "Agent not found",
                AgentName = name
            });
        }

        if (!AgentCaller.IsAgentOrAdmin(user, agent.Id))
        {
            await AuditDeniedAsync(auditRepository, logger, user, agent, "Caller is not this agent", ct);
            return AgentCaller.Forbidden();
        }

        if (!agent.IsEnabled)
        {
            return Results.BadRequest(new ConfigurationErrorResponse
            {
                Error = "Agent is disabled",
                AgentName = name
            });
        }

        // Check for incomplete configuration
        var missingConfig = new List<string>();
        if (agent.LlmServiceAccount == null)
            missingConfig.Add("llmProvider");
        if (agent.ServiceNowAccount == null)
            missingConfig.Add("serviceNow");

        if (missingConfig.Any())
        {
            return Results.UnprocessableEntity(new ConfigurationIncompleteResponse
            {
                Error = "Agent configuration incomplete",
                AgentName = name,
                MissingConfiguration = missingConfig
            });
        }

        // Any other kind of account bound to an agent (e.g. AD or cloud, through the REST API) must
        // not reach the agent: it would be a production credential on the least-trusted component.
        if (!ServiceAccountAccessHandler.IsAgentProvider(agent.LlmServiceAccount!.Provider) ||
            !ServiceAccountAccessHandler.IsAgentProvider(agent.ServiceNowAccount!.Provider))
        {
            await AuditDeniedAsync(auditRepository, logger, user, agent,
                "Agent is bound to an account kind agents may not use", ct);
            return Results.Json(
                new ConfigurationErrorResponse
                {
                    Error = "Agent is bound to a service account that is not an LLM or ServiceNow account; agents may not receive it",
                    AgentName = name
                },
                statusCode: StatusCodes.Status403Forbidden);
        }

        // Build response with credentials
        var response = new AgentConfigurationResponse
        {
            Agent = new AgentInfo
            {
                Id = agent.Id,
                Name = agent.Name,
                DisplayName = agent.DisplayName,
                Description = agent.Description,
                IsEnabled = agent.IsEnabled
            },
            LlmProvider = await BuildProviderConfigWithCredentials(agent.LlmServiceAccount!, credentialService, ct),
            ServiceNow = await BuildServiceNowConfigWithCredentials(agent.ServiceNowAccount!, credentialService, ct),
            AssignmentGroup = agent.AssignmentGroup
        };

        // Update last activity
        agent.LastActivity = DateTime.UtcNow;
        await db.SaveChangesAsync(ct);

        return Results.Ok(response);
    }

    private static async Task<IResult> ReportAgentHeartbeat(
        string name,
        AgentRuntimeHeartbeatRequest request,
        PraxovaDbContext db,
        ILogger<Program> logger,
        ClaimsPrincipal user)
    {
        var agent = await db.Agents.FirstOrDefaultAsync(a => a.Name == name);

        if (agent == null)
        {
            return Results.NotFound(new ConfigurationErrorResponse
            {
                Error = "Agent not found",
                AgentName = name
            });
        }

        if (!AgentCaller.IsAgentOrAdmin(user, agent.Id))
        {
            logger.LogWarning("Denied heartbeat for agent {AgentName} by {Caller} (key {KeyId})",
                agent.Name, user.Identity?.Name ?? "unknown", user.FindFirst("key_id")?.Value ?? "none");
            return AgentCaller.Forbidden();
        }

        // Update agent runtime info
        agent.LastHeartbeat = DateTime.UtcNow;
        if (!string.IsNullOrWhiteSpace(request.HostName))
        {
            agent.HostName = request.HostName;
        }

        // Parse status string to enum
        if (Enum.TryParse<AgentStatus>(request.Status, true, out var status))
        {
            agent.Status = status;
        }

        if (request.TicketsProcessed.HasValue)
        {
            agent.TicketsProcessed = request.TicketsProcessed.Value;
        }

        await db.SaveChangesAsync();

        return Results.Ok(new AgentRuntimeHeartbeatResponse
        {
            Acknowledged = true,
            ServerTime = DateTime.UtcNow,
            AgentEnabled = agent.IsEnabled
        });
    }

    private static async Task AuditDeniedAsync(
        IAuditEventRepository auditRepository,
        ILogger logger,
        ClaimsPrincipal user,
        Agent agent,
        string reason,
        CancellationToken ct)
    {
        await auditRepository.AddAsync(new AuditEvent
        {
            AgentId = agent.Id,
            Action = AuditAction.CredentialAccessed,
            PerformedBy = user.Identity?.Name ?? "unknown",
            TargetResource = agent.Name,
            Success = false,
            ErrorMessage = reason,
            DetailsJson = JsonSerializer.Serialize(new
            {
                action = "agent-configuration-fetch-denied",
                callerKeyId = user.FindFirst("key_id")?.Value,
                callerRole = user.FindFirst(ClaimTypes.Role)?.Value,
                callerAgentId = user.FindFirst(AgentCaller.AgentIdClaim)?.Value
            })
        }, ct);
        logger.LogWarning("Denied configuration of agent {AgentName} to {Caller} (key {KeyId}): {Reason}",
            agent.Name, user.Identity?.Name ?? "unknown", user.FindFirst("key_id")?.Value ?? "none", reason);
    }

    private static async Task<ProviderConfig> BuildProviderConfigWithCredentials(
        ServiceAccount account,
        ICredentialService credentialService,
        CancellationToken ct)
    {
        // Parse the JSON configuration
        Dictionary<string, object>? configDict = null;
        if (!string.IsNullOrEmpty(account.Configuration))
        {
            try
            {
                configDict = JsonSerializer.Deserialize<Dictionary<string, object>>(
                    account.Configuration,
                    new JsonSerializerOptions { PropertyNameCaseInsensitive = true }
                );
            }
            catch (JsonException)
            {
                // If parsing fails, return empty config
                configDict = new Dictionary<string, object>();
            }
        }

        // Get credentials
        var credentials = await credentialService.GetCredentialsAsync(account, ct);

        return new ProviderConfig
        {
            ServiceAccountId = account.Id,
            ServiceAccountName = account.Name,
            ProviderType = account.Provider,
            AccountType = account.AccountType,
            Config = configDict ?? new Dictionary<string, object>(),
            Credentials = credentials?.Values ?? new Dictionary<string, string>()
        };
    }

    private static async Task<ServiceNowConfig> BuildServiceNowConfigWithCredentials(
        ServiceAccount account,
        ICredentialService credentialService,
        CancellationToken ct)
    {
        // Parse the JSON configuration
        Dictionary<string, object>? configDict = null;
        if (!string.IsNullOrEmpty(account.Configuration))
        {
            try
            {
                configDict = JsonSerializer.Deserialize<Dictionary<string, object>>(
                    account.Configuration,
                    new JsonSerializerOptions { PropertyNameCaseInsensitive = true }
                );
            }
            catch (JsonException)
            {
                // If parsing fails, return empty config
                configDict = new Dictionary<string, object>();
            }
        }

        // Get credentials
        var credentials = await credentialService.GetCredentialsAsync(account, ct);

        return new ServiceNowConfig
        {
            ServiceAccountId = account.Id,
            ServiceAccountName = account.Name,
            ProviderType = account.Provider,
            AccountType = account.AccountType,
            Config = configDict ?? new Dictionary<string, object>(),
            CredentialStorage = account.CredentialStorage.ToString().ToLowerInvariant(),
            CredentialReference = account.CredentialReference,
            Credentials = credentials?.Values ?? new Dictionary<string, string>()
        };
    }
}

// === Response Models ===

public class AgentConfigurationResponse
{
    public required AgentInfo Agent { get; set; }
    public required ProviderConfig LlmProvider { get; set; }
    public required ServiceNowConfig ServiceNow { get; set; }
    public string? AssignmentGroup { get; set; }
}

public class AgentInfo
{
    public Guid Id { get; set; }
    public required string Name { get; set; }
    public string? DisplayName { get; set; }
    public string? Description { get; set; }
    public bool IsEnabled { get; set; }
}

public class ProviderConfig
{
    public Guid ServiceAccountId { get; set; }
    public required string ServiceAccountName { get; set; }
    public required string ProviderType { get; set; }
    public required string AccountType { get; set; }
    public Dictionary<string, object> Config { get; set; } = new();
    public Dictionary<string, string> Credentials { get; set; } = new();
}

public class ServiceNowConfig
{
    public Guid ServiceAccountId { get; set; }
    public required string ServiceAccountName { get; set; }
    public required string ProviderType { get; set; }
    public required string AccountType { get; set; }
    public Dictionary<string, object> Config { get; set; } = new();
    public required string CredentialStorage { get; set; }
    public string? CredentialReference { get; set; }
    public Dictionary<string, string> Credentials { get; set; } = new();
}

public class ConfigurationErrorResponse
{
    public required string Error { get; set; }
    public required string AgentName { get; set; }
}

public class ConfigurationIncompleteResponse
{
    public required string Error { get; set; }
    public required string AgentName { get; set; }
    public List<string> MissingConfiguration { get; set; } = new();
}

// === Request Models ===

public class AgentRuntimeHeartbeatRequest
{
    public string? HostName { get; set; }
    public string Status { get; set; } = "Unknown";
    public int? TicketsProcessed { get; set; }
}

public class AgentRuntimeHeartbeatResponse
{
    public bool Acknowledged { get; set; }
    public DateTime ServerTime { get; set; }
    public bool AgentEnabled { get; set; }
}
