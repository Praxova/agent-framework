using System.Net;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Praxova.Admin.Core.Entities;
using Praxova.Admin.Core.Enums;
using Praxova.Admin.Core.Interfaces.Credentials;
using Praxova.Admin.Core.Interfaces.Repositories;
using Praxova.Admin.Core.Interfaces.Services;
using Praxova.Admin.Infrastructure.Data;
using Xunit;

namespace Praxova.Admin.Web.Tests;

/// <summary>
/// PUT /api/v1/service-accounts/{id}/credentials for portal users: an Admin may store credentials
/// (docker-bootstrap does), other roles may not, and storing does not open the read endpoint.
/// </summary>
[Collection(UnsealedPortalCollection.Name)]
public class CredentialWriteEndpointTests
{
    // Placeholders, not real credentials
    private const string LoginValue = "Login-Placeholder-31";
    private const string StoredValue = "stored-placeholder-value";

    private readonly UnsealedPortalFactory _portal;

    public CredentialWriteEndpointTests(UnsealedPortalFactory portal) => _portal = portal;

    private Task<string> TokenForNewUserAsync(UserRole role, string? name = null) => _portal.InScopeAsync(async sp =>
    {
        name ??= $"user{Guid.NewGuid():N}"[..16];
        var user = new User
        {
            Username = name,
            Email = $"{name}@example.test",
            PasswordHash = sp.GetRequiredService<IPasswordHasher>().HashPassword(LoginValue),
            Role = role,
            IsEnabled = true
        };
        await sp.GetRequiredService<IUserRepository>().AddAsync(user);
        return sp.GetRequiredService<ITokenService>().GenerateToken(user);
    });

    private Task<ServiceAccount> AddDatabaseAccountAsync() => _portal.InScopeAsync(async sp =>
    {
        var db = sp.GetRequiredService<PraxovaDbContext>();
        var account = new ServiceAccount
        {
            Name = $"snow-{Guid.NewGuid():N}",
            Provider = "servicenow",
            AccountType = "basic-auth",
            CredentialStorage = CredentialStorageType.Database,
            IsEnabled = true
        };
        db.ServiceAccounts.Add(account);
        await db.SaveChangesAsync();
        return account;
    });

    private HttpClient ClientWith(string token)
    {
        var client = _portal.Client();
        client.DefaultRequestHeaders.Authorization = new AuthenticationHeaderValue("Bearer", token);
        return client;
    }

    private static Task<HttpResponseMessage> PutAsync(HttpClient client, Guid accountId) =>
        client.PutAsJsonAsync($"/api/v1/service-accounts/{accountId}/credentials",
            new { credentials = new Dictionary<string, string> { ["username"] = "integration", ["password"] = StoredValue } });

    [Fact]
    public async Task AdminUser_StoresCredentials_EncryptedAndAudited()
    {
        var account = await AddDatabaseAccountAsync();
        var adminName = $"admin{Guid.NewGuid():N}"[..16];
        var client = ClientWith(await TokenForNewUserAsync(UserRole.Admin, adminName));

        var response = await PutAsync(client, account.Id);

        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        Assert.DoesNotContain(StoredValue, await response.Content.ReadAsStringAsync());
        var stored = await _portal.InScopeAsync(async sp =>
        {
            var reloaded = await sp.GetRequiredService<IServiceAccountRepository>().GetByIdAsync(account.Id);
            return await sp.GetRequiredService<ICredentialService>().GetCredentialsAsync(reloaded!);
        });
        Assert.Equal(StoredValue, stored!.Get(CredentialSet.Keys.Password));
        var audited = await _portal.InScopeAsync(sp =>
            sp.GetRequiredService<PraxovaDbContext>().AuditEvents
                .Where(e => e.Action == AuditAction.CredentialUpdated && e.TargetResource == account.Name)
                .ToListAsync());
        var audit = Assert.Single(audited);
        Assert.Equal(adminName, audit.PerformedBy);
        Assert.DoesNotContain(StoredValue, audit.DetailsJson ?? "");
    }

    [Theory]
    [InlineData(UserRole.Operator)]
    [InlineData(UserRole.Viewer)]
    public async Task NonAdminUser_IsForbidden(UserRole role)
    {
        var account = await AddDatabaseAccountAsync();
        var client = ClientWith(await TokenForNewUserAsync(role));

        Assert.Equal(HttpStatusCode.Forbidden, (await PutAsync(client, account.Id)).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden,
            (await client.DeleteAsync($"/api/v1/service-accounts/{account.Id}/credentials")).StatusCode);
    }

    [Theory]
    [InlineData("agent")]
    [InlineData("tool-server")]
    public async Task AgentAndToolServerKeys_CannotWriteCredentials(string kind)
    {
        var account = await AddDatabaseAccountAsync();
        var key = await _portal.InScopeAsync(async sp =>
        {
            var db = sp.GetRequiredService<PraxovaDbContext>();
            var keys = sp.GetRequiredService<IApiKeyService>();
            if (kind == "agent")
            {
                var agent = new Agent { Name = $"agent-{Guid.NewGuid():N}", IsEnabled = true, Status = AgentStatus.Unknown };
                db.Agents.Add(agent);
                await db.SaveChangesAsync();
                return (await keys.CreateAgentKeyAsync(agent.Id, "agent-key")).PlaintextKey!;
            }
            var server = new ToolServer
            {
                Name = $"ts-{Guid.NewGuid():N}",
                Endpoint = $"https://{Guid.NewGuid():N}.example.test:8443",
                Domain = "example.test"
            };
            db.ToolServers.Add(server);
            await db.SaveChangesAsync();
            return (await keys.CreateToolServerKeyAsync(server.Id, "tool-server-key")).PlaintextKey!;
        });
        var client = _portal.Client();
        client.DefaultRequestHeaders.Add("X-API-Key", key);

        Assert.Equal(HttpStatusCode.Forbidden, (await PutAsync(client, account.Id)).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden,
            (await client.DeleteAsync($"/api/v1/service-accounts/{account.Id}/credentials")).StatusCode);
    }

    [Fact]
    public async Task AdminUser_StillCannotReadCredentials()
    {
        var account = await AddDatabaseAccountAsync();
        var client = ClientWith(await TokenForNewUserAsync(UserRole.Admin));
        Assert.Equal(HttpStatusCode.OK, (await PutAsync(client, account.Id)).StatusCode);

        var response = await client.GetAsync($"/api/v1/service-accounts/{account.Id}/credentials");

        Assert.Equal(HttpStatusCode.Forbidden, response.StatusCode);
        Assert.DoesNotContain(StoredValue, await response.Content.ReadAsStringAsync());
    }
}
