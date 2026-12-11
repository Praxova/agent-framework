using System.Security.Claims;
using Praxova.Admin.Web.Authorization;
using Praxova.Admin.Web.Endpoints;
using Xunit;

namespace Praxova.Admin.Web.Tests;

/// <summary>
/// The ad-credentials and heartbeat endpoints serve only the tool server that owns the
/// route id. These cases mirror the claims produced by ApiKeyAuthenticationHandler and
/// by the JWT login.
/// </summary>
public class ToolServerCallerTests
{
    private static readonly Guid ToolServerId = Guid.NewGuid();

    private static ClaimsPrincipal ApiKey(string role, params Claim[] extra)
    {
        var claims = new List<Claim>
        {
            new(ClaimTypes.NameIdentifier, Guid.NewGuid().ToString()),
            new(ClaimTypes.Name, "key"),
            new(ClaimTypes.Role, role),
        };
        claims.AddRange(extra);
        return new ClaimsPrincipal(new ClaimsIdentity(claims, "ApiKey"));
    }

    [Fact]
    public void OwnToolServerKey_IsAllowed()
    {
        var user = ApiKey("ToolServer", new Claim(ToolServerCaller.ToolServerIdClaim, ToolServerId.ToString()));
        Assert.True(ToolServerCaller.IsToolServer(user, ToolServerId));
    }

    [Fact]
    public void OtherToolServerKey_IsDenied()
    {
        var user = ApiKey("ToolServer", new Claim(ToolServerCaller.ToolServerIdClaim, Guid.NewGuid().ToString()));
        Assert.False(ToolServerCaller.IsToolServer(user, ToolServerId));
    }

    [Fact]
    public void AgentKey_IsDenied()
    {
        var user = ApiKey("Agent", new Claim("agent_id", Guid.NewGuid().ToString()));
        Assert.False(ToolServerCaller.IsToolServer(user, ToolServerId));
    }

    [Fact]
    public void AdminLogin_IsDenied()
    {
        var user = new ClaimsPrincipal(new ClaimsIdentity(new[]
        {
            new Claim(ClaimTypes.Name, "admin"),
            new Claim(ClaimTypes.Role, "Admin"),
        }, "Bearer"));
        Assert.False(ToolServerCaller.IsToolServer(user, ToolServerId));
    }

    [Fact]
    public void UnauthenticatedPrincipalWithClaim_IsDenied()
    {
        // A claim on an unauthenticated identity must not count
        var user = new ClaimsPrincipal(new ClaimsIdentity(new[]
        {
            new Claim(ToolServerCaller.ToolServerIdClaim, ToolServerId.ToString()),
        }));
        Assert.False(ToolServerCaller.IsToolServer(user, ToolServerId));
    }

    [Theory]
    [InlineData("https://tool01.montanifarms.com:8443", "https://tool01.montanifarms.com:8443/api/v1/health")]
    [InlineData("https://tool01.montanifarms.com:8443/", "https://tool01.montanifarms.com:8443/api/v1/health")]
    public void TestConnectivity_UsesToolServerHealthPath(string endpoint, string expected)
    {
        Assert.Equal(expected, ToolServerEndpoints.HealthUrl(endpoint));
    }
}
