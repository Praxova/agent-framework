using System.IdentityModel.Tokens.Jwt;
using System.Net;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Security.Claims;
using System.Security.Cryptography;
using System.Text.Json;
using Microsoft.AspNetCore.Authentication.JwtBearer;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Options;
using Microsoft.IdentityModel.Tokens;
using Praxova.Admin.Core.Entities;
using Praxova.Admin.Core.Interfaces.Services;
using Xunit;

namespace Praxova.Admin.Web.Tests;

/// <summary>
/// The agent export (provider config, service-account and credential references, workflows,
/// rulesets, prompts) is served only to the agent's own API key or to an Admin, through the real
/// portal pipeline.
/// </summary>
public sealed class AgentExportEndpointTests : IClassFixture<PortalFactory>
{
    // Defaults in Program.cs (Jwt:Issuer / Jwt:Audience are not set in the test host).
    private const string JwtIssuer = "PraxovaAdmin";
    private const string JwtAudience = "PraxovaAdmin";

    private readonly PortalFactory _portal;
    private readonly SymmetricSecurityKey _jwtKey;

    public AgentExportEndpointTests(PortalFactory portal)
    {
        _portal = portal;

        // The store is sealed in tests, so the portal never loads its JWT signing key. Give the
        // bearer handler a throwaway key the same way Program.cs does after unseal.
        var bearer = _portal.Services.GetRequiredService<IOptionsMonitor<JwtBearerOptions>>()
            .Get(JwtBearerDefaults.AuthenticationScheme);
        if (bearer.TokenValidationParameters.IssuerSigningKey is SymmetricSecurityKey existing)
        {
            _jwtKey = existing;
        }
        else
        {
            _jwtKey = new SymmetricSecurityKey(RandomNumberGenerator.GetBytes(32));
            bearer.TokenValidationParameters.IssuerSigningKey = _jwtKey;
        }
    }

    public static TheoryData<string> Routes => new() { "id", "name" };

    private static string ExportUrl(Agent agent, string route) => route == "id"
        ? $"/api/agents/{agent.Id}/export"
        : $"/api/agents/by-name/{agent.Name}/export";

    private HttpClient UserClient(string role)
    {
        var token = new JwtSecurityToken(
            issuer: JwtIssuer,
            audience: JwtAudience,
            claims: new[]
            {
                new Claim(ClaimTypes.NameIdentifier, Guid.NewGuid().ToString()),
                new Claim(ClaimTypes.Name, $"test-{role.ToLowerInvariant()}"),
                new Claim(ClaimTypes.Role, role)
            },
            expires: DateTime.UtcNow.AddMinutes(5),
            signingCredentials: new SigningCredentials(_jwtKey, SecurityAlgorithms.HmacSha256));

        var client = _portal.ClientFor(null);
        client.DefaultRequestHeaders.Authorization =
            new AuthenticationHeaderValue("Bearer", new JwtSecurityTokenHandler().WriteToken(token));
        return client;
    }

    private static async Task<string> ExportedAgentName(HttpResponseMessage response)
    {
        var body = await response.Content.ReadFromJsonAsync<JsonElement>();
        return body.GetProperty("agent").GetProperty("name").GetString()!;
    }

    [Theory]
    [MemberData(nameof(Routes))]
    public async Task Anonymous_caller_gets_401(string route)
    {
        var agent = await _portal.AddAgentAsync(null, null);

        var response = await _portal.ClientFor(null).GetAsync(ExportUrl(agent, route));

        Assert.Equal(HttpStatusCode.Unauthorized, response.StatusCode);
    }

    [Theory]
    [MemberData(nameof(Routes))]
    public async Task Another_agents_key_gets_403(string route)
    {
        var agent = await _portal.AddAgentAsync(null, null);
        var other = await _portal.AddAgentAsync(null, null);
        var (_, otherKey) = await _portal.AddAgentKeyAsync(other.Id);

        var response = await _portal.ClientFor(otherKey).GetAsync(ExportUrl(agent, route));

        Assert.Equal(HttpStatusCode.Forbidden, response.StatusCode);
    }

    [Theory]
    [MemberData(nameof(Routes))]
    public async Task The_agents_own_key_gets_its_export(string route)
    {
        var agent = await _portal.AddAgentAsync(null, null);
        var (_, key) = await _portal.AddAgentKeyAsync(agent.Id);

        var response = await _portal.ClientFor(key).GetAsync(ExportUrl(agent, route));

        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        Assert.Equal(agent.Name, await ExportedAgentName(response));
    }

    [Theory]
    [MemberData(nameof(Routes))]
    public async Task The_agents_revoked_key_gets_401(string route)
    {
        var agent = await _portal.AddAgentAsync(null, null);
        var (keyId, key) = await _portal.AddAgentKeyAsync(agent.Id);
        Assert.True(await _portal.InScopeAsync(sp =>
            sp.GetRequiredService<IApiKeyService>().RevokeKeyAsync(keyId, "test")));

        var response = await _portal.ClientFor(key).GetAsync(ExportUrl(agent, route));

        Assert.Equal(HttpStatusCode.Unauthorized, response.StatusCode);
    }

    [Theory]
    [MemberData(nameof(Routes))]
    public async Task Admin_gets_any_agents_export(string route)
    {
        var agent = await _portal.AddAgentAsync(null, null);

        var response = await UserClient("Admin").GetAsync(ExportUrl(agent, route));

        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        Assert.Equal(agent.Name, await ExportedAgentName(response));
    }

    [Theory]
    [MemberData(nameof(Routes))]
    public async Task Viewer_and_operator_logins_get_403(string route)
    {
        var agent = await _portal.AddAgentAsync(null, null);

        foreach (var role in new[] { "Viewer", "Operator" })
        {
            var response = await UserClient(role).GetAsync(ExportUrl(agent, route));
            Assert.Equal(HttpStatusCode.Forbidden, response.StatusCode);
        }
    }

    [Theory]
    [MemberData(nameof(Routes))]
    public async Task Tool_server_key_gets_403(string route)
    {
        var agent = await _portal.AddAgentAsync(null, null);
        var toolServerKey = await _portal.AddToolServerKeyAsync();

        var response = await _portal.ClientFor(toolServerKey).GetAsync(ExportUrl(agent, route));

        Assert.Equal(HttpStatusCode.Forbidden, response.StatusCode);
    }

    [Fact]
    public async Task Unknown_name_is_404_for_admin_and_403_for_an_agent()
    {
        var agent = await _portal.AddAgentAsync(null, null);
        var (_, key) = await _portal.AddAgentKeyAsync(agent.Id);
        var url = $"/api/agents/by-name/no-such-agent-{Guid.NewGuid():N}/export";

        Assert.Equal(HttpStatusCode.NotFound, (await UserClient("Admin").GetAsync(url)).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden, (await _portal.ClientFor(key).GetAsync(url)).StatusCode);
    }

    [Fact]
    public async Task Unknown_id_is_404_for_admin_and_403_for_an_agent()
    {
        var agent = await _portal.AddAgentAsync(null, null);
        var (_, key) = await _portal.AddAgentKeyAsync(agent.Id);
        var url = $"/api/agents/{Guid.NewGuid()}/export";

        Assert.Equal(HttpStatusCode.NotFound, (await UserClient("Admin").GetAsync(url)).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden, (await _portal.ClientFor(key).GetAsync(url)).StatusCode);
    }
}
