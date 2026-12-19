using System.Reflection;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Logging.Abstractions;
using Praxova.Admin.Core.Entities;
using Praxova.Admin.Core.Enums;
using Praxova.Admin.Core.Interfaces.Credentials;
using Praxova.Admin.Core.Interfaces.Repositories;
using Praxova.Admin.Infrastructure.Credentials;
using Praxova.Admin.Infrastructure.Data;
using Praxova.Admin.Infrastructure.Repositories;
using Xunit;

namespace Praxova.Admin.Infrastructure.Tests;

/// <summary>
/// The service-account dialog shows the username stored with the credentials. Reading it must
/// return only the username and leave an audit event naming who looked.
/// </summary>
public class CredentialServiceStoredUsernameTests
{
    private const string PlaceholderPassword = "placeholder-not-a-real-password";

    [Fact]
    public async Task Returns_only_the_username_and_audits_the_read()
    {
        var (service, accountId, audits) = await Build(new Dictionary<string, string>
        {
            [CredentialSet.Keys.Username] = "praxova-integration",
            ["password"] = PlaceholderPassword,
        });

        var username = await service.GetStoredUsernameAsync(accountId, "alice");

        Assert.Equal("praxova-integration", username);
        var audit = Assert.Single(audits);
        Assert.Equal(AuditAction.CredentialAccessed, audit.Action);
        Assert.Equal("alice", audit.PerformedBy);
        Assert.Equal("servicenow", audit.TargetResource);
        Assert.True(audit.Success);
        Assert.Contains("read-stored-username", audit.DetailsJson);
        Assert.DoesNotContain(PlaceholderPassword, audit.DetailsJson);
    }

    [Fact]
    public async Task Returns_null_when_no_username_is_stored()
    {
        var (service, accountId, audits) = await Build(new Dictionary<string, string>
        {
            ["password"] = PlaceholderPassword,
        });

        Assert.Null(await service.GetStoredUsernameAsync(accountId, "alice"));
        Assert.Single(audits);
    }

    [Fact]
    public async Task Unknown_account_returns_null_without_reading_anything()
    {
        var (service, _, audits) = await Build(new Dictionary<string, string>());

        Assert.Null(await service.GetStoredUsernameAsync(Guid.NewGuid(), "alice"));
        Assert.Empty(audits);
    }

    private static async Task<(CredentialService Service, Guid AccountId, List<AuditEvent> Audits)> Build(
        Dictionary<string, string> stored)
    {
        var options = new DbContextOptionsBuilder<PraxovaDbContext>()
            .UseInMemoryDatabase(Guid.NewGuid().ToString())
            .Options;
        var db = new PraxovaDbContext(options);
        var account = new ServiceAccount
        {
            Name = "servicenow",
            Provider = "servicenow",
            AccountType = "basic-auth",
            CredentialStorage = CredentialStorageType.Database,
        };
        db.ServiceAccounts.Add(account);
        await db.SaveChangesAsync();

        var audits = new List<AuditEvent>();
        var auditRepository = Fake<IAuditEventRepository>.Create(new()
        {
            ["AddAsync"] = args =>
            {
                var evt = (AuditEvent)args[0]!;
                audits.Add(evt);
                return Task.FromResult(evt);
            },
        });
        var provider = Fake<ICredentialProvider>.Create(new()
        {
            ["get_ProviderId"] = _ => "Database",
            ["get_IsAvailable"] = _ => true,
            ["RetrieveAsync"] = _ => Task.FromResult<CredentialSet?>(new CredentialSet(stored)),
        });
        var registry = Fake<ICredentialProviderRegistry>.Create(new()
        {
            ["GetProvider"] = _ => provider,
        });

        var service = new CredentialService(
            registry,
            new ServiceAccountRepository(db),
            auditRepository,
            NullLogger<CredentialService>.Instance);
        return (service, account.Id, audits);
    }

    /// <summary>Interface fake: answers the named members and throws for anything else.</summary>
    public class Fake<T> : DispatchProxy where T : class
    {
        private Dictionary<string, Func<object?[], object?>> _handlers = new();

        public static T Create(Dictionary<string, Func<object?[], object?>> handlers)
        {
            var proxy = DispatchProxy.Create<T, Fake<T>>();
            ((Fake<T>)(object)proxy)._handlers = handlers;
            return proxy;
        }

        protected override object? Invoke(MethodInfo? targetMethod, object?[]? args) =>
            targetMethod != null && _handlers.TryGetValue(targetMethod.Name, out var handler)
                ? handler(args ?? Array.Empty<object?>())
                : throw new NotSupportedException($"{typeof(T).Name}.{targetMethod?.Name} is not faked");
    }
}
