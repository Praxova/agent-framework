using System.Net;
using System.Net.Sockets;
using System.Text;
using Microsoft.Extensions.Logging.Abstractions;
using Praxova.Admin.Core.Entities;
using Praxova.Admin.Core.Enums;
using Praxova.Admin.Core.Interfaces.Credentials;
using Praxova.Admin.Core.Models;
using Praxova.Admin.Infrastructure.Providers;
using Xunit;

namespace Praxova.Admin.Infrastructure.Tests;

/// <summary>
/// The ServiceNow connection test must authenticate as the same user the agent does: the
/// username stored with the credentials wins over the configuration's (the service account
/// dialog has both fields). A local HTTP listener stands in for the instance and records the
/// Basic auth header it receives.
/// </summary>
public class ServiceNowProviderTests
{
    private const string Password = "placeholder-password";

    [Fact]
    public void CredentialUsernameWinsOverConfiguration()
    {
        Assert.Equal("from-credentials", ServiceNowProvider.ResolveUsername("from-credentials", "from-config"));
        Assert.Equal("from-config", ServiceNowProvider.ResolveUsername(null, "from-config"));
        Assert.Equal("from-config", ServiceNowProvider.ResolveUsername(" ", "from-config"));
        Assert.Null(ServiceNowProvider.ResolveUsername(null, null));
    }

    [Theory]
    [InlineData("praxova-integration", "praxova-integration")] // credential username set
    [InlineData(null, "admin")]                                 // only the configuration's
    public async Task TestConnectivitySendsTheResolvedUsername(string? credentialUsername, string expectedUser)
    {
        using var server = new FakeInstance();
        var values = new Dictionary<string, string> { [CredentialSet.Keys.Password] = Password };
        if (credentialUsername != null)
            values[CredentialSet.Keys.Username] = credentialUsername;
        var provider = new ServiceNowProvider(new StubCredentials(new CredentialSet(values)),
            NullLogger<ServiceNowProvider>.Instance);

        var result = await provider.TestConnectivityAsync(Account(server.Url, configUsername: "admin"));

        Assert.Equal($"{expectedUser}:{Password}", server.ReceivedBasicCredentials);
        Assert.Equal(HealthStatus.Healthy, result.Status);
    }

    [Fact]
    public async Task NoUsernameAnywhereIsReported()
    {
        var provider = new ServiceNowProvider(
            new StubCredentials(CredentialSet.FromSingle(CredentialSet.Keys.Password, Password)),
            NullLogger<ServiceNowProvider>.Instance);

        var result = await provider.TestConnectivityAsync(Account("http://127.0.0.1:9", configUsername: null));

        Assert.Equal(HealthStatus.Unhealthy, result.Status);
        Assert.Contains("Username not configured", result.Message);
    }

    private static ServiceAccount Account(string instanceUrl, string? configUsername) => new()
    {
        Name = "servicenow-test",
        Provider = "servicenow",
        AccountType = "basic-auth",
        CredentialStorage = CredentialStorageType.Database,
        Configuration = configUsername == null
            ? $$"""{"InstanceUrl":"{{instanceUrl}}"}"""
            : $$"""{"InstanceUrl":"{{instanceUrl}}","Username":"{{configUsername}}"}""",
    };

    private sealed class StubCredentials(CredentialSet set) : ICredentialService
    {
        public Task<CredentialSet?> GetCredentialsAsync(ServiceAccount account, CancellationToken ct = default)
            => Task.FromResult<CredentialSet?>(set);
        public Task<CredentialSet?> GetCredentialsAsync(Guid serviceAccountId, CancellationToken ct = default)
            => Task.FromResult<CredentialSet?>(set);
        public Task<CredentialStoreResult> StoreCredentialsAsync(Guid id, CredentialSet c, CancellationToken ct = default, string? performedBy = null)
            => throw new NotSupportedException();
        public Task<bool> DeleteCredentialsAsync(Guid id, CancellationToken ct = default, string? performedBy = null)
            => throw new NotSupportedException();
        public Task<bool> HasCredentialsAsync(Guid id, CancellationToken ct = default)
            => Task.FromResult(true);
        public Task<string?> GetStoredUsernameAsync(Guid id, string? performedBy = null, CancellationToken ct = default)
            => Task.FromResult(set.Get(CredentialSet.Keys.Username));
    }

    /// <summary>Answers one request with 200 and keeps the decoded Basic credentials.</summary>
    private sealed class FakeInstance : IDisposable
    {
        private readonly HttpListener _listener = new();
        private readonly Task _serve;

        public string Url { get; }
        public string? ReceivedBasicCredentials { get; private set; }

        public FakeInstance()
        {
            var probe = new TcpListener(IPAddress.Loopback, 0);
            probe.Start();
            var port = ((IPEndPoint)probe.LocalEndpoint).Port;
            probe.Stop();

            Url = $"http://127.0.0.1:{port}";
            _listener.Prefixes.Add(Url + "/");
            _listener.Start();
            _serve = Task.Run(async () =>
            {
                var ctx = await _listener.GetContextAsync();
                var header = ctx.Request.Headers["Authorization"];
                if (header?.StartsWith("Basic ", StringComparison.Ordinal) == true)
                    ReceivedBasicCredentials = Encoding.ASCII.GetString(Convert.FromBase64String(header[6..]));
                ctx.Response.StatusCode = 200;
                var body = Encoding.UTF8.GetBytes("""{"result":[]}""");
                await ctx.Response.OutputStream.WriteAsync(body);
                ctx.Response.Close();
            });
        }

        public void Dispose()
        {
            _listener.Stop();
            _listener.Close();
        }
    }
}
