using System.Security.Claims;
using Praxova.Admin.Core.Enums;

namespace Praxova.Admin.Web.Authorization;

/// <summary>
/// Checks that a request about an agent comes from that agent (its own API key, which carries
/// the <c>agent_id</c> claim) or from an administrator.
/// </summary>
public static class AgentCaller
{
    /// <summary>Claim added to agent API keys by the API key handler.</summary>
    public const string AgentIdClaim = "agent_id";

    /// <summary>
    /// True when <paramref name="user"/> is an Admin, or is authenticated with an Agent-role API
    /// key belonging to the agent <paramref name="agentId"/>.
    /// </summary>
    public static bool IsAgentOrAdmin(ClaimsPrincipal user, Guid agentId)
    {
        if (user.Identity?.IsAuthenticated != true)
            return false;

        if (user.IsInRole(nameof(UserRole.Admin)))
            return true;

        return user.IsInRole(nameof(UserRole.Agent))
            && Guid.TryParse(user.FindFirst(AgentIdClaim)?.Value, out var callerId)
            && callerId == agentId;
    }

    /// <summary>403 returned to a caller that is neither the agent nor an administrator.</summary>
    public static IResult Forbidden() => Results.Json(
        new { error = "not_this_agent", detail = "Only the agent's own API key or an administrator may do this" },
        statusCode: StatusCodes.Status403Forbidden);
}
