using System.Security.Claims;

namespace Praxova.Admin.Web.Authorization;

/// <summary>
/// Checks that a request comes from a specific tool server, authenticated with its own
/// tool-server API key. Only those keys carry the <c>tool_server_id</c> claim
/// (<see cref="Authentication.ApiKeyAuthenticationHandler"/>); user logins, agent keys and
/// other tool servers' keys do not match.
/// </summary>
public static class ToolServerCaller
{
    /// <summary>Claim added to tool-server API keys by the API key handler.</summary>
    public const string ToolServerIdClaim = "tool_server_id";

    /// <summary>
    /// True only when <paramref name="user"/> is authenticated with the API key of the tool
    /// server <paramref name="toolServerId"/>.
    /// </summary>
    public static bool IsToolServer(ClaimsPrincipal user, Guid toolServerId)
    {
        if (user.Identity?.IsAuthenticated != true)
            return false;

        var claim = user.FindFirst(ToolServerIdClaim)?.Value;
        return Guid.TryParse(claim, out var callerId) && callerId == toolServerId;
    }
}
