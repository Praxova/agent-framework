using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Diagnostics;
using Microsoft.Extensions.DependencyInjection;
using Praxova.Admin.Core.Entities;
using Praxova.Admin.Core.Enums;
using Praxova.Admin.Core.Interfaces.Services;
using Praxova.Admin.Infrastructure.Data;

namespace Praxova.Admin.Web.Tests;

/// <summary>
/// Runs the real portal (routing, API-key authentication, authorization, SQLite migrations) in
/// memory against a throwaway data directory. The secrets store stays sealed: the test accounts
/// use environment credential storage, so nothing needs to be decrypted.
/// </summary>
public sealed class PortalFactory : WebApplicationFactory<Program>
{
    /// <summary>Placeholder "password" every test account resolves to.</summary>
    public const string TestPassword = "test-placeholder-value";

    private const string PasswordVariable = "PRAXOVA_TEST_ACCOUNT_VALUE";

    private readonly string _dataDirectory =
        Directory.CreateTempSubdirectory("praxova-portal-tests-").FullName;

    protected override void ConfigureWebHost(IWebHostBuilder builder)
    {
        Environment.SetEnvironmentVariable(PasswordVariable, TestPassword);
        Environment.SetEnvironmentVariable("PRAXOVA_UNSEAL_PASSPHRASE", null);
        Environment.SetEnvironmentVariable("PRAXOVA_RECOVERY_KEY", null);

        builder.UseSetting("DataDirectory", _dataDirectory);
        builder.UseSetting("Database:Provider", "Sqlite");
        builder.UseSetting("ConnectionStrings:DefaultConnection",
            $"Data Source={Path.Combine(_dataDirectory, "portal.db")};Pooling=False");

        // Known pre-existing issue, not what these tests are about: CapabilityConfiguration seeds
        // HasData with DateTime.UtcNow, so EF 10 raises PendingModelChangesWarning as an error in
        // Database.Migrate(). Suppressed here only; the portal itself is unchanged.
        builder.ConfigureServices(services => services.ConfigureDbContext<PraxovaDbContext>(options =>
            options.ConfigureWarnings(w => w.Ignore(RelationalEventId.PendingModelChangesWarning))));
    }

    /// <summary>Client authenticated with <paramref name="apiKey"/>, or anonymous when null.</summary>
    public HttpClient ClientFor(string? apiKey)
    {
        var client = CreateClient(new WebApplicationFactoryClientOptions { AllowAutoRedirect = false });
        if (apiKey != null)
            client.DefaultRequestHeaders.Add("X-API-Key", apiKey);
        return client;
    }

    public async Task<T> InScopeAsync<T>(Func<IServiceProvider, Task<T>> action)
    {
        using var scope = Services.CreateScope();
        return await action(scope.ServiceProvider);
    }

    public Task<ServiceAccount> AddAccountAsync(string provider) => InScopeAsync(async sp =>
    {
        var db = sp.GetRequiredService<PraxovaDbContext>();
        var account = new ServiceAccount
        {
            Name = $"{provider}-{Guid.NewGuid():N}",
            Provider = provider,
            AccountType = "test",
            CredentialStorage = CredentialStorageType.Environment,
            CredentialReference = PasswordVariable,
            IsEnabled = true
        };
        db.ServiceAccounts.Add(account);
        await db.SaveChangesAsync();
        return account;
    });

    public Task<Agent> AddAgentAsync(Guid? llmAccountId, Guid? serviceNowAccountId) => InScopeAsync(async sp =>
    {
        var db = sp.GetRequiredService<PraxovaDbContext>();
        var agent = new Agent
        {
            Name = $"agent-{Guid.NewGuid():N}",
            LlmServiceAccountId = llmAccountId,
            ServiceNowAccountId = serviceNowAccountId,
            IsEnabled = true,
            Status = AgentStatus.Unknown
        };
        db.Agents.Add(agent);
        await db.SaveChangesAsync();
        return agent;
    });

    public Task<(Guid Id, string Key)> AddAgentKeyAsync(Guid agentId) => InScopeAsync(async sp =>
    {
        var result = await sp.GetRequiredService<IApiKeyService>().CreateAgentKeyAsync(agentId, "agent-key");
        Assert(result.Success);
        return (result.Key!.Id, result.PlaintextKey!);
    });

    public Task<string> AddToolServerKeyAsync() => InScopeAsync(async sp =>
    {
        var db = sp.GetRequiredService<PraxovaDbContext>();
        var server = new ToolServer
        {
            Name = $"ts-{Guid.NewGuid():N}",
            Endpoint = $"https://{Guid.NewGuid():N}.example.test:8443",
            Domain = "example.test"
        };
        db.ToolServers.Add(server);
        await db.SaveChangesAsync();
        var result = await sp.GetRequiredService<IApiKeyService>()
            .CreateToolServerKeyAsync(server.Id, "tool-server-key");
        Assert(result.Success);
        return result.PlaintextKey!;
    });

    private static void Assert(bool created)
    {
        if (!created)
            throw new InvalidOperationException("Could not create the test API key");
    }

    protected override void Dispose(bool disposing)
    {
        base.Dispose(disposing);
        if (disposing && Directory.Exists(_dataDirectory))
            Directory.Delete(_dataDirectory, recursive: true);
    }
}
