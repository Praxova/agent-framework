using System.Security.Claims;
using System.Text.Json;
using Praxova.Admin.Core.Enums;
using Microsoft.AspNetCore.Authorization;

namespace Praxova.Admin.Web.Authorization;

/// <summary>
/// Decides who may read the stored credentials of a service account. Anything not listed
/// here is denied:
/// <list type="bullet">
/// <item>Agent keys: only accounts in the key's allowed list, and only of the kinds an agent
/// uses (LLM and ServiceNow, <see cref="IsAgentProvider"/>), even if another kind is listed.
/// The agent must not be able to obtain a production credential (AD, Linux, cloud).</item>
/// <item>ToolServer keys: none. A tool server gets its AD account from
/// <c>/api/tool-servers/{id}/ad-credentials</c> and needs no other.</item>
/// <item>Admin and Operator: every account. (Over HTTP the route policy also requires the
/// <c>credentials:read</c> permission claim, which only API keys carry, so user logins do not
/// reach this endpoint today.)</item>
/// </list>
/// </summary>
public class ServiceAccountAccessHandler : AuthorizationHandler<ServiceAccountAccessRequirement>
{
    /// <summary>Claim holding the JSON array of account ids an agent key may read.</summary>
    public const string AllowedServiceAccountsClaim = "allowed_service_accounts";

    protected override Task HandleRequirementAsync(
        AuthorizationHandlerContext context,
        ServiceAccountAccessRequirement requirement)
    {
        var user = context.User;

        if (user.IsInRole(nameof(UserRole.Admin)) || user.IsInRole(nameof(UserRole.Operator)))
        {
            context.Succeed(requirement);
        }
        else if (user.IsInRole(nameof(UserRole.Agent))
            && IsAgentProvider(requirement.Provider)
            && IsListed(user, requirement.ServiceAccountId))
        {
            context.Succeed(requirement);
        }

        return Task.CompletedTask;
    }

    /// <summary>
    /// True for the account kinds an agent may hold a secret for: LLM providers (<c>llm-*</c>) and
    /// ServiceNow (<c>servicenow</c>, <c>servicenow-*</c>). Everything else (windows-ad, linux,
    /// aws, azure, and any provider added later) is refused to agents.
    /// </summary>
    public static bool IsAgentProvider(string? provider) =>
        provider != null
        && (provider.StartsWith("llm-", StringComparison.OrdinalIgnoreCase)
            || provider.Equals("servicenow", StringComparison.OrdinalIgnoreCase)
            || provider.StartsWith("servicenow-", StringComparison.OrdinalIgnoreCase));

    private static bool IsListed(ClaimsPrincipal user, Guid serviceAccountId)
    {
        var claim = user.FindFirst(AllowedServiceAccountsClaim)?.Value;
        if (string.IsNullOrEmpty(claim))
            return false;

        try
        {
            return JsonSerializer.Deserialize<List<Guid>>(claim)?.Contains(serviceAccountId) == true;
        }
        catch (JsonException)
        {
            return false;
        }
    }
}
