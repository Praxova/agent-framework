using System.Net;
using System.Net.Http.Json;
using System.Security.Claims;
using Microsoft.AspNetCore.Authorization;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Praxova.Admin.Core.Entities;
using Praxova.Admin.Core.Enums;
using Praxova.Admin.Core.Interfaces.Repositories;
using Praxova.Admin.Core.Interfaces.Services;
using Praxova.Admin.Infrastructure.Data;
using Praxova.Admin.Web.Authorization;
using Xunit;

namespace Praxova.Admin.Web.Tests;

/// <summary>
/// Each stored credential is served only to its rightful caller. The requests go through the
/// portal's real API-key authentication, policies and endpoints.
/// </summary>
public class CredentialAccessEndpointTests : IClassFixture<PortalFactory>
{
    private readonly PortalFactory _portal;

    public CredentialAccessEndpointTests(PortalFactory portal) => _portal = portal;

    private sealed record AgentSetup(Agent Agent, ServiceAccount Llm, ServiceAccount ServiceNow, Guid KeyId, string Key);

    private async Task<AgentSetup> SetupAgentAsync()
    {
        var llm = await _portal.AddAccountAsync("llm-openai");
        var snow = await _portal.AddAccountAsync("servicenow");
        var agent = await _portal.AddAgentAsync(llm.Id, snow.Id);
        var (keyId, key) = await _portal.AddAgentKeyAsync(agent.Id);
        return new AgentSetup(agent, llm, snow, keyId, key);
    }

    private Task<HttpResponseMessage> GetCredentialsAsync(string? key, Guid accountId) =>
        _portal.ClientFor(key).GetAsync($"/api/v1/service-accounts/{accountId}/credentials");

    private static async Task AssertForbiddenWithoutSecretAsync(HttpResponseMessage response)
    {
        Assert.Equal(HttpStatusCode.Forbidden, response.StatusCode);
        Assert.DoesNotContain(PortalFactory.TestPassword, await response.Content.ReadAsStringAsync());
    }

    private Task<List<AuditEvent>> DenialsAsync(string target) => _portal.InScopeAsync(sp =>
        sp.GetRequiredService<PraxovaDbContext>().AuditEvents
            .Where(e => e.Action == AuditAction.CredentialAccessed && !e.Success && e.TargetResource == target)
            .ToListAsync());

    // ── /api/v1/service-accounts/{id}/credentials ─────────────

    [Fact]
    public async Task AgentKey_ReadsItsListedAccounts()
    {
        var a = await SetupAgentAsync();

        foreach (var account in new[] { a.Llm, a.ServiceNow })
        {
            var response = await GetCredentialsAsync(a.Key, account.Id);
            Assert.Equal(HttpStatusCode.OK, response.StatusCode);
            Assert.Contains(PortalFactory.TestPassword, await response.Content.ReadAsStringAsync());
        }
    }

    [Theory]
    [InlineData("windows-ad")]
    [InlineData("servicenow")]
    public async Task AgentKey_IsDeniedUnlistedAccount_AndDenialIsAudited(string provider)
    {
        var a = await SetupAgentAsync();
        var other = await _portal.AddAccountAsync(provider);

        await AssertForbiddenWithoutSecretAsync(await GetCredentialsAsync(a.Key, other.Id));

        var denial = Assert.Single(await DenialsAsync(other.Name));
        Assert.Contains(a.KeyId.ToString(), denial.DetailsJson);
        Assert.DoesNotContain(PortalFactory.TestPassword, denial.DetailsJson);
        Assert.NotEmpty(denial.RecordHash);
    }

    [Theory]
    [InlineData("windows-ad")]
    [InlineData("linux")]
    [InlineData("aws")]
    [InlineData("azure")]
    public async Task AgentKey_IsDeniedNonAgentAccountKinds_EvenWhenListed(string provider)
    {
        var a = await SetupAgentAsync();
        var production = await _portal.AddAccountAsync(provider);
        await SetAllowedAccountsAsync(a.KeyId, production.Id);

        await AssertForbiddenWithoutSecretAsync(await GetCredentialsAsync(a.Key, production.Id));
    }

    [Theory]
    [InlineData("llm-openai", true)]
    [InlineData("LLM-Anthropic", true)]
    [InlineData("servicenow", true)]
    [InlineData("servicenow-basic", true)]
    [InlineData("windows-ad", false)]
    [InlineData("aws", false)]
    [InlineData("servicenowx", false)]
    [InlineData("", false)]
    public void AgentProviders_AreAnAllowList(string provider, bool expected) =>
        Assert.Equal(expected, ServiceAccountAccessHandler.IsAgentProvider(provider));

    [Theory]
    [InlineData("windows-ad")]
    [InlineData("servicenow")]
    [InlineData("llm-openai")]
    public async Task ToolServerKey_IsDenied(string provider)
    {
        var key = await _portal.AddToolServerKeyAsync();
        var account = await _portal.AddAccountAsync(provider);

        await AssertForbiddenWithoutSecretAsync(await GetCredentialsAsync(key, account.Id));
        Assert.Single(await DenialsAsync(account.Name));
    }

    [Fact]
    public async Task Anonymous_IsUnauthorized()
    {
        var account = await _portal.AddAccountAsync("servicenow");
        Assert.Equal(HttpStatusCode.Unauthorized, (await GetCredentialsAsync(null, account.Id)).StatusCode);
    }

    // ── Agent key scope follows the agent's account assignment ─

    [Fact]
    public async Task KeyCreatedBeforeAccountsWereAssigned_ReadsThemAfterAssignment()
    {
        // The order docker-bootstrap produces: key first, accounts assigned later in the portal
        var agent = await _portal.AddAgentAsync(null, null);
        var (_, key) = await _portal.AddAgentKeyAsync(agent.Id);
        var snow = await _portal.AddAccountAsync("servicenow");
        Assert.Equal(HttpStatusCode.Forbidden, (await GetCredentialsAsync(key, snow.Id)).StatusCode);

        await AssignServiceNowAsync(agent.Id, snow.Id);

        Assert.Equal(HttpStatusCode.OK, (await GetCredentialsAsync(key, snow.Id)).StatusCode);

        var change = Assert.Single(await _portal.InScopeAsync(sp =>
            sp.GetRequiredService<PraxovaDbContext>().AuditEvents
                .Where(e => e.Action == AuditAction.ApiKeyAllowedAccountsChanged && e.AgentId == agent.Id)
                .ToListAsync()));
        Assert.Contains(snow.Id.ToString(), change.DetailsJson);
    }

    [Fact]
    public async Task ReassigningAnAccount_RemovesOnlyTheReplacedOne()
    {
        var a = await SetupAgentAsync();
        var extra = await _portal.AddAccountAsync("servicenow");
        await SetAllowedAccountsAsync(a.KeyId, a.Llm.Id, a.ServiceNow.Id, extra.Id);
        var replacement = await _portal.AddAccountAsync("servicenow");

        await AssignServiceNowAsync(a.Agent.Id, replacement.Id);

        Assert.Equal(HttpStatusCode.Forbidden, (await GetCredentialsAsync(a.Key, a.ServiceNow.Id)).StatusCode);
        foreach (var kept in new[] { a.Llm, extra, replacement })
            Assert.Equal(HttpStatusCode.OK, (await GetCredentialsAsync(a.Key, kept.Id)).StatusCode);
    }

    [Fact]
    public async Task SavingAgentWithoutAccountChange_KeepsARestrictedKeyRestricted()
    {
        var a = await SetupAgentAsync();
        await SetAllowedAccountsAsync(a.KeyId, a.Llm.Id);

        await AssignServiceNowAsync(a.Agent.Id, a.ServiceNow.Id);

        Assert.Equal(HttpStatusCode.Forbidden, (await GetCredentialsAsync(a.Key, a.ServiceNow.Id)).StatusCode);
    }

    // ── /api/agents/{name}/configuration and heartbeats ───────

    [Fact]
    public async Task AgentKey_ReadsItsOwnConfiguration()
    {
        var a = await SetupAgentAsync();
        var response = await _portal.ClientFor(a.Key).GetAsync($"/api/agents/{a.Agent.Name}/configuration");

        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        Assert.Contains(PortalFactory.TestPassword, await response.Content.ReadAsStringAsync());
    }

    [Fact]
    public async Task AgentKey_IsDeniedAnotherAgentsConfiguration_AndDenialIsAudited()
    {
        var a = await SetupAgentAsync();
        var b = await SetupAgentAsync();

        await AssertForbiddenWithoutSecretAsync(
            await _portal.ClientFor(a.Key).GetAsync($"/api/agents/{b.Agent.Name}/configuration"));

        var denial = Assert.Single(await DenialsAsync(b.Agent.Name));
        Assert.Contains(a.KeyId.ToString(), denial.DetailsJson);
    }

    [Fact]
    public async Task ToolServerKey_IsDeniedAgentConfiguration()
    {
        var a = await SetupAgentAsync();
        var key = await _portal.AddToolServerKeyAsync();

        await AssertForbiddenWithoutSecretAsync(
            await _portal.ClientFor(key).GetAsync($"/api/agents/{a.Agent.Name}/configuration"));
    }

    [Theory]
    [InlineData("windows-ad")]
    [InlineData("aws")]
    public async Task Configuration_IsRefused_WhenAgentIsBoundToAProductionAccount(string provider)
    {
        var llm = await _portal.AddAccountAsync("llm-openai");
        var production = await _portal.AddAccountAsync(provider);
        var agent = await _portal.AddAgentAsync(llm.Id, production.Id);
        var (_, key) = await _portal.AddAgentKeyAsync(agent.Id);

        await AssertForbiddenWithoutSecretAsync(
            await _portal.ClientFor(key).GetAsync($"/api/agents/{agent.Name}/configuration"));
    }

    [Theory]
    [InlineData("/api/agents/{name}/runtime/heartbeat")]
    [InlineData("/api/agents/by-name/{name}/runtime/heartbeat")]
    [InlineData("/api/agents/{id}/heartbeat")]
    public async Task Heartbeat_IsAcceptedOnlyFromTheAgentItself(string route)
    {
        var a = await SetupAgentAsync();
        var b = await SetupAgentAsync();
        var url = route.Replace("{name}", a.Agent.Name).Replace("{id}", a.Agent.Id.ToString());
        var body = new { status = "Running" };

        Assert.Equal(HttpStatusCode.Forbidden, (await _portal.ClientFor(b.Key).PostAsJsonAsync(url, body)).StatusCode);
        Assert.Equal(AgentStatus.Unknown, await StatusAsync(a.Agent.Id));

        Assert.Equal(HttpStatusCode.OK, (await _portal.ClientFor(a.Key).PostAsJsonAsync(url, body)).StatusCode);
        Assert.Equal(AgentStatus.Running, await StatusAsync(a.Agent.Id));
    }

    // ── User roles (the portal is sealed here, so no JWT login) ─

    [Theory]
    [InlineData("Admin", true)]
    [InlineData("Operator", true)]
    [InlineData("Viewer", false)]
    public async Task UserRoles_CredentialAccess(string role, bool expected)
    {
        var account = await _portal.AddAccountAsync("windows-ad");
        var user = new ClaimsPrincipal(new ClaimsIdentity(new[] { new Claim(ClaimTypes.Role, role) }, "Bearer"));

        var succeeded = await _portal.InScopeAsync(async sp =>
            (await sp.GetRequiredService<IAuthorizationService>()
                .AuthorizeAsync(user, null, new ServiceAccountAccessRequirement(account))).Succeeded);

        Assert.Equal(expected, succeeded);
    }

    [Theory]
    [InlineData("Admin", true)]
    [InlineData("Operator", false)]
    [InlineData("Viewer", false)]
    public void UserRoles_AgentAccess(string role, bool expected)
    {
        var user = new ClaimsPrincipal(new ClaimsIdentity(new[] { new Claim(ClaimTypes.Role, role) }, "Bearer"));
        Assert.Equal(expected, AgentCaller.IsAgentOrAdmin(user, Guid.NewGuid()));
    }

    private Task SetAllowedAccountsAsync(Guid keyId, params Guid[] accountIds) => _portal.InScopeAsync(async sp =>
    {
        await sp.GetRequiredService<IApiKeyService>().UpdateAllowedServiceAccountsAsync(keyId, accountIds);
        return true;
    });

    private Task AssignServiceNowAsync(Guid agentId, Guid accountId) => _portal.InScopeAsync(async sp =>
    {
        var repository = sp.GetRequiredService<IAgentRepository>();
        var agent = await repository.GetByIdAsync(agentId);
        agent!.ServiceNowAccountId = accountId;
        await repository.UpdateAsync(agent);
        return true;
    });

    private Task<AgentStatus> StatusAsync(Guid agentId) => _portal.InScopeAsync(sp =>
        sp.GetRequiredService<PraxovaDbContext>().Agents.Where(x => x.Id == agentId).Select(x => x.Status).SingleAsync());
}
