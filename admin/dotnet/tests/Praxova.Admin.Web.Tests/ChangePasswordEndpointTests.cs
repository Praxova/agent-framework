using System.Net;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text.Json;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Praxova.Admin.Core.Entities;
using Praxova.Admin.Core.Enums;
using Praxova.Admin.Core.Interfaces.Repositories;
using Praxova.Admin.Core.Interfaces.Services;
using Praxova.Admin.Infrastructure.Data;
using Xunit;

namespace Praxova.Admin.Web.Tests;

/// <summary>
/// The portal with an initialized, unsealed secrets store, so it issues and validates JWTs.
/// PRAXOVA_UNSEAL_PASSPHRASE is process-wide, so these tests run in a non-parallel collection.
/// </summary>
public sealed class UnsealedPortalFactory : WebApplicationFactory<Program>
{
    private readonly string _dataDirectory =
        Directory.CreateTempSubdirectory("praxova-portal-unsealed-tests-").FullName;

    protected override void ConfigureWebHost(IWebHostBuilder builder)
    {
        // Test-only passphrase for a throwaway store, not a real secret.
        Environment.SetEnvironmentVariable("PRAXOVA_UNSEAL_PASSPHRASE", "unit-test-unseal-placeholder");
        Environment.SetEnvironmentVariable("PRAXOVA_RECOVERY_KEY", null);

        builder.UseSetting("DataDirectory", _dataDirectory);
        builder.UseSetting("Database:Provider", "Sqlite");
        builder.UseSetting("ConnectionStrings:DefaultConnection",
            $"Data Source={Path.Combine(_dataDirectory, "portal.db")};Pooling=False");
        // appsettings.json enables AD with a lab DC; a login would wait on LDAP.
        builder.UseSetting("ActiveDirectory:Enabled", "false");
    }

    public HttpClient Client() =>
        CreateClient(new WebApplicationFactoryClientOptions { AllowAutoRedirect = false });

    public async Task<T> InScopeAsync<T>(Func<IServiceProvider, Task<T>> action)
    {
        using var scope = Services.CreateScope();
        return await action(scope.ServiceProvider);
    }

    protected override void Dispose(bool disposing)
    {
        base.Dispose(disposing);
        Environment.SetEnvironmentVariable("PRAXOVA_UNSEAL_PASSPHRASE", null);
        if (!disposing || !Directory.Exists(_dataDirectory))
            return;
        try
        {
            Directory.Delete(_dataDirectory, recursive: true);
        }
        catch (IOException)
        {
            // A background service may still be writing (data-protection keys); it is a temp dir.
        }
    }
}

[CollectionDefinition(Name, DisableParallelization = true)]
public sealed class UnsealedPortalCollection : ICollectionFixture<UnsealedPortalFactory>
{
    public const string Name = "Unsealed portal";
}

/// <summary>
/// POST /api/auth/change-password: a JWT caller changes its own local password (used by
/// docker-bootstrap to replace the seeded admin/admin), with the UI form's checks and audit.
/// </summary>
[Collection(UnsealedPortalCollection.Name)]
public class ChangePasswordEndpointTests
{
    // Placeholders that pass the password policy; not real credentials.
    private const string Original = "Original-Placeholder-1";
    private const string Replacement = "Replacement-Placeholder-2";

    private readonly UnsealedPortalFactory _portal;

    public ChangePasswordEndpointTests(UnsealedPortalFactory portal) => _portal = portal;

    private Task<User> AddUserAsync(string source = "Local") => _portal.InScopeAsync(async sp =>
    {
        var name = $"user{Guid.NewGuid():N}"[..16];
        var user = new User
        {
            Username = name,
            Email = $"{name}@example.test",
            PasswordHash = sp.GetRequiredService<IPasswordHasher>().HashPassword(Original),
            Role = UserRole.Operator,
            AuthenticationSource = source,
            IsEnabled = true,
            MustChangePassword = true
        };
        await sp.GetRequiredService<IUserRepository>().AddAsync(user);
        return user;
    });

    private async Task<HttpResponseMessage> LoginAsync(string username, string value) =>
        await _portal.Client().PostAsJsonAsync("/api/auth/login", new { username, password = value });

    private async Task<string> TokenAsync(string username, string value)
    {
        var response = await LoginAsync(username, value);
        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        using var doc = JsonDocument.Parse(await response.Content.ReadAsStringAsync());
        return doc.RootElement.GetProperty("token").GetString()!;
    }

    private async Task<HttpResponseMessage> ChangeAsync(string? token, string current, string next, string? apiKey = null)
    {
        var client = _portal.Client();
        if (token != null)
            client.DefaultRequestHeaders.Authorization = new AuthenticationHeaderValue("Bearer", token);
        if (apiKey != null)
            client.DefaultRequestHeaders.Add("X-API-Key", apiKey);
        return await client.PostAsJsonAsync("/api/auth/change-password",
            new { current_password = current, new_password = next });
    }

    private Task<List<AuditEvent>> PasswordAuditAsync(string username) => _portal.InScopeAsync(sp =>
        sp.GetRequiredService<PraxovaDbContext>().AuditEvents
            .Where(e => e.Action == AuditAction.PasswordChanged && e.TargetResource == username)
            .ToListAsync());

    private Task<User?> ReloadAsync(Guid id) => _portal.InScopeAsync(sp =>
        sp.GetRequiredService<PraxovaDbContext>().Users.AsNoTracking().FirstOrDefaultAsync(u => u.Id == id));

    [Fact]
    public async Task SeededAdmin_ReplacesDefaultPassword()
    {
        var token = await TokenAsync("admin", "admin");

        var response = await ChangeAsync(token, "admin", Replacement);

        Assert.Equal(HttpStatusCode.NoContent, response.StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized, (await LoginAsync("admin", "admin")).StatusCode);
        Assert.Equal(HttpStatusCode.OK, (await LoginAsync("admin", Replacement)).StatusCode);
        var admin = await _portal.InScopeAsync(sp => sp.GetRequiredService<IUserRepository>().GetByUsernameAsync("admin"));
        Assert.False(admin!.MustChangePassword);
    }

    [Fact]
    public async Task LocalUser_ChangesOwnPassword_RotatesStamp_AndIsAudited()
    {
        var user = await AddUserAsync();
        var token = await TokenAsync(user.Username, Original);

        var response = await ChangeAsync(token, Original, Replacement);

        Assert.Equal(HttpStatusCode.NoContent, response.StatusCode);
        var after = await ReloadAsync(user.Id);
        Assert.False(after!.MustChangePassword);
        Assert.NotEqual(user.SecurityStamp, after.SecurityStamp);
        var audit = Assert.Single(await PasswordAuditAsync(user.Username));
        Assert.True(audit.Success);
        Assert.Contains("api", audit.DetailsJson);
        Assert.DoesNotContain(Replacement, audit.DetailsJson ?? "");
        Assert.DoesNotContain(Original, audit.DetailsJson ?? "");
        Assert.NotEmpty(audit.RecordHash);
    }

    [Fact]
    public async Task WrongCurrentPassword_IsRejected_AndAuditedWithoutValues()
    {
        var user = await AddUserAsync();
        var token = await TokenAsync(user.Username, Original);

        var response = await ChangeAsync(token, "Not-The-Current-9", Replacement);

        Assert.Equal(HttpStatusCode.BadRequest, response.StatusCode);
        Assert.Contains("current_password_incorrect", await response.Content.ReadAsStringAsync());
        Assert.Equal(HttpStatusCode.OK, (await LoginAsync(user.Username, Original)).StatusCode);
        var audit = Assert.Single(await PasswordAuditAsync(user.Username));
        Assert.False(audit.Success);
        Assert.DoesNotContain("Not-The-Current-9", audit.DetailsJson ?? "");
        Assert.DoesNotContain(Replacement, audit.DetailsJson ?? "");
    }

    [Fact]
    public async Task WrongCurrentPasswords_LockTheAccount_LikeLogin()
    {
        var user = await AddUserAsync();
        var token = await TokenAsync(user.Username, Original);

        for (var i = 0; i < 5; i++)
            Assert.Equal(HttpStatusCode.BadRequest, (await ChangeAsync(token, $"Wrong-Guess-Value-{i}", Replacement)).StatusCode);

        // Locked: even the right current password is refused, and login is refused too
        var response = await ChangeAsync(token, Original, Replacement);
        Assert.Equal(HttpStatusCode.Forbidden, response.StatusCode);
        Assert.Contains("account_locked", await response.Content.ReadAsStringAsync());
        Assert.Equal(HttpStatusCode.Unauthorized, (await LoginAsync(user.Username, Original)).StatusCode);
    }

    [Fact]
    public async Task DisabledUser_IsRefused()
    {
        var user = await AddUserAsync();
        var token = await TokenAsync(user.Username, Original);
        await _portal.InScopeAsync(async sp =>
        {
            var db = sp.GetRequiredService<PraxovaDbContext>();
            var row = await db.Users.FirstAsync(u => u.Id == user.Id);
            row.IsEnabled = false;
            await db.SaveChangesAsync();
            return true;
        });

        var response = await ChangeAsync(token, Original, Replacement);

        Assert.Equal(HttpStatusCode.Forbidden, response.StatusCode);
        Assert.Contains("account_disabled", await response.Content.ReadAsStringAsync());
    }

    [Theory]
    [InlineData("short1A")]                  // too short
    [InlineData("alllowercaseletters")]      // one character class
    [InlineData("Myadmin-Password-1")]       // contains "admin"
    public async Task PolicyViolation_IsRejected(string next)
    {
        var user = await AddUserAsync();
        var token = await TokenAsync(user.Username, Original);

        var response = await ChangeAsync(token, Original, next);

        Assert.Equal(HttpStatusCode.BadRequest, response.StatusCode);
        Assert.Contains("password_policy", await response.Content.ReadAsStringAsync());
        Assert.Equal(HttpStatusCode.OK, (await LoginAsync(user.Username, Original)).StatusCode);
    }

    [Fact]
    public async Task ActiveDirectoryUser_IsRejected()
    {
        var user = await AddUserAsync(source: "ActiveDirectory");
        var token = await _portal.InScopeAsync(sp =>
            Task.FromResult(sp.GetRequiredService<ITokenService>().GenerateToken(user)));

        var response = await ChangeAsync(token, Original, Replacement);

        Assert.Equal(HttpStatusCode.BadRequest, response.StatusCode);
        Assert.Contains("not_local_account", await response.Content.ReadAsStringAsync());
    }

    [Fact]
    public async Task Anonymous_IsUnauthorized()
    {
        var response = await ChangeAsync(token: null, Original, Replacement);
        Assert.Equal(HttpStatusCode.Unauthorized, response.StatusCode);
    }

    [Fact]
    public async Task ApiKeyCaller_IsUnauthorized()
    {
        var key = await _portal.InScopeAsync(async sp =>
        {
            var db = sp.GetRequiredService<PraxovaDbContext>();
            var agent = new Agent { Name = $"agent-{Guid.NewGuid():N}", IsEnabled = true, Status = AgentStatus.Unknown };
            db.Agents.Add(agent);
            await db.SaveChangesAsync();
            var result = await sp.GetRequiredService<IApiKeyService>().CreateAgentKeyAsync(agent.Id, "agent-key");
            return result.PlaintextKey!;
        });

        var response = await ChangeAsync(token: null, Original, Replacement, apiKey: key);

        Assert.Equal(HttpStatusCode.Unauthorized, response.StatusCode);
    }
}
