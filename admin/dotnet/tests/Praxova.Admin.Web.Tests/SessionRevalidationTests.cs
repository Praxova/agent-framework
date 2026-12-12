using System.Reflection;
using System.Security.Claims;
using Microsoft.AspNetCore.Authentication;
using Microsoft.AspNetCore.Authentication.Cookies;
using Microsoft.AspNetCore.Components.Authorization;
using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging.Abstractions;
using Microsoft.Extensions.Options;
using Praxova.Admin.Core.Entities;
using Praxova.Admin.Core.Enums;
using Praxova.Admin.Core.Interfaces.Repositories;
using Praxova.Admin.Core.Interfaces.Services;
using Praxova.Admin.Core.Models;
using Praxova.Admin.Web.Authentication;
using Praxova.Admin.Web.Models;
using Praxova.Admin.Web.Services;
using Xunit;
using AspNetAuthenticationService = Microsoft.AspNetCore.Authentication.IAuthenticationService;
using PortalAuthenticationService = Praxova.Admin.Web.Services.AuthenticationService;

namespace Praxova.Admin.Web.Tests;

/// <summary>
/// TD-019: portal sessions are rechecked against the user record, so disabling a user, changing
/// their role or rotating their security stamp ends their sessions, for local accounts and AD
/// shadow users alike, without a database read on every request.
/// </summary>
public class SessionRevalidationTests
{
    private static readonly DateTimeOffset Start = new(2026, 12, 12, 9, 0, 0, TimeSpan.Zero);

    private readonly CountingUserRepository _users = new();
    private readonly ManualTimeProvider _clock = new(Start);
    private readonly RecordingAuthenticationService _auth = new();

    // ---- UserSessionValidator ----

    [Fact]
    public async Task UnchangedLocalUser_IsValid()
    {
        var user = _users.Add(NewUser());

        var result = await Validator().ValidateAsync(PrincipalFor(user));

        Assert.True(result.IsValid, result.Reason);
    }

    [Fact]
    public async Task UnchangedAdShadowUser_IsValid()
    {
        var user = _users.Add(NewUser(source: "ActiveDirectory"));

        var result = await Validator().ValidateAsync(PrincipalFor(user, method: "ActiveDirectory"));

        Assert.True(result.IsValid, result.Reason);
    }

    [Theory]
    [InlineData("Local")]
    [InlineData("ActiveDirectory")]
    public async Task DisabledUser_IsRejected(string source)
    {
        var user = _users.Add(NewUser(source: source));
        var principal = PrincipalFor(user, method: source);
        user.IsEnabled = false;

        var result = await Validator().ValidateAsync(principal);

        Assert.False(result.IsValid);
        Assert.Equal("user is disabled", result.Reason);
    }

    [Fact]
    public async Task RoleChange_IsRejected()
    {
        var user = _users.Add(NewUser(role: UserRole.Admin));
        var principal = PrincipalFor(user);
        user.Role = UserRole.Viewer;

        var result = await Validator().ValidateAsync(principal);

        Assert.False(result.IsValid);
        Assert.Equal("role changed", result.Reason);
    }

    [Fact]
    public async Task RotatedSecurityStamp_IsRejected()
    {
        var user = _users.Add(NewUser());
        var principal = PrincipalFor(user);
        user.RotateSecurityStamp();

        var result = await Validator().ValidateAsync(principal);

        Assert.False(result.IsValid);
        Assert.Equal("security stamp changed", result.Reason);
    }

    [Fact]
    public async Task DeletedUser_IsRejected()
    {
        var user = NewUser();

        var result = await Validator().ValidateAsync(PrincipalFor(user));

        Assert.False(result.IsValid);
        Assert.Equal("user no longer exists", result.Reason);
    }

    [Fact]
    public async Task SessionIssuedBeforeStampsExisted_IsRejected()
    {
        var user = _users.Add(NewUser());

        var result = await Validator().ValidateAsync(PrincipalFor(user, includeStamp: false));

        Assert.False(result.IsValid);
    }

    [Fact]
    public async Task SessionWithoutUserId_IsRejected()
    {
        var principal = new ClaimsPrincipal(new ClaimsIdentity(
            [new Claim(ClaimTypes.Name, "someone"), new Claim(ClaimTypes.Role, "Admin")],
            CookieAuthenticationDefaults.AuthenticationScheme));

        var result = await Validator().ValidateAsync(principal);

        Assert.False(result.IsValid);
        Assert.Equal(0, _users.GetByIdCalls);
    }

    // ---- Cookie OnValidatePrincipal ----

    [Fact]
    public async Task Cookie_DisabledUser_IsRejectedAndSignedOut()
    {
        var user = _users.Add(NewUser());
        var context = CookieContext(PrincipalFor(user));
        user.IsEnabled = false;

        await CookieSessionRevalidation.ValidatePrincipalAsync(context);

        Assert.Null(context.Principal);
        Assert.Equal([CookieAuthenticationDefaults.AuthenticationScheme], _auth.SignedOutSchemes);
    }

    [Fact]
    public async Task Cookie_RoleChange_IsRejected()
    {
        var user = _users.Add(NewUser(role: UserRole.Operator));
        var context = CookieContext(PrincipalFor(user));
        user.Role = UserRole.Admin;

        await CookieSessionRevalidation.ValidatePrincipalAsync(context);

        Assert.Null(context.Principal);
        Assert.Single(_auth.SignedOutSchemes);
    }

    [Fact]
    public async Task Cookie_UnchangedUser_IsAcceptedAndStampedWithCheckTime()
    {
        var user = _users.Add(NewUser());
        var principal = PrincipalFor(user);
        var context = CookieContext(principal);

        await CookieSessionRevalidation.ValidatePrincipalAsync(context);

        Assert.Same(principal, context.Principal);
        Assert.True(context.ShouldRenew);
        Assert.Equal(Start.UtcTicks.ToString(), context.Properties.Items[CookieSessionRevalidation.LastValidatedKey]);
        Assert.Empty(_auth.SignedOutSchemes);
    }

    [Fact]
    public async Task Cookie_DoesNotReadTheDatabaseOnEveryRequest()
    {
        var user = _users.Add(NewUser());
        var principal = PrincipalFor(user);
        var properties = new AuthenticationProperties();

        // First request checks the user and records the time in the cookie's properties.
        await CookieSessionRevalidation.ValidatePrincipalAsync(CookieContext(principal, properties));
        Assert.Equal(1, _users.GetByIdCalls);

        // Requests inside the interval trust the recorded check, even after the user changed.
        user.IsEnabled = false;
        for (var i = 0; i < 20; i++)
        {
            _clock.Advance(TimeSpan.FromSeconds(10));
            var context = CookieContext(principal, properties);
            await CookieSessionRevalidation.ValidatePrincipalAsync(context);
            Assert.NotNull(context.Principal);
            Assert.False(context.ShouldRenew);
        }
        Assert.Equal(1, _users.GetByIdCalls);

        // Once the interval has passed, the next request checks again and ends the session.
        _clock.Advance(CookieSessionRevalidation.Interval);
        var late = CookieContext(principal, properties);
        await CookieSessionRevalidation.ValidatePrincipalAsync(late);
        Assert.Equal(2, _users.GetByIdCalls);
        Assert.Null(late.Principal);
    }

    [Fact]
    public async Task Cookie_CheckTimeInTheFuture_IsNotTrusted()
    {
        var user = _users.Add(NewUser());
        var properties = new AuthenticationProperties();
        properties.Items[CookieSessionRevalidation.LastValidatedKey] = Start.AddHours(1).UtcTicks.ToString();

        await CookieSessionRevalidation.ValidatePrincipalAsync(CookieContext(PrincipalFor(user), properties));

        Assert.Equal(1, _users.GetByIdCalls);
    }

    [Fact]
    public async Task Cookie_UnparsableCheckTime_IsNotTrusted()
    {
        var user = _users.Add(NewUser());
        var properties = new AuthenticationProperties();
        properties.Items[CookieSessionRevalidation.LastValidatedKey] = "not-a-number";

        await CookieSessionRevalidation.ValidatePrincipalAsync(CookieContext(PrincipalFor(user), properties));

        Assert.Equal(1, _users.GetByIdCalls);
    }

    // ---- Blazor circuit revalidation ----

    [Fact]
    public async Task Circuit_DisabledUser_IsRejected_UnchangedUserAccepted()
    {
        var user = _users.Add(NewUser());
        var state = new AuthenticationState(PrincipalFor(user));
        var provider = new RevalidatingAuthStateProvider(NullLoggerFactory.Instance,
            Services().GetRequiredService<IServiceScopeFactory>());

        Assert.True(await CircuitValidateAsync(provider, state));

        user.IsEnabled = false;
        Assert.False(await CircuitValidateAsync(provider, state));
    }

    // ---- AD login of a shadow user disabled in the portal ----

    [Fact]
    public async Task AdLogin_ShadowUserDisabledInPortal_IsRefused()
    {
        var shadow = _users.Add(NewUser(source: "ActiveDirectory"));
        shadow.IsEnabled = false;

        var result = await EnsureShadowUserAsync(AdResult(shadow.Username, shadow.Role));

        Assert.False(result.Success);
        Assert.Null(result.SecurityStamp);
    }

    [Fact]
    public async Task AdLogin_RoleChangeInAd_RotatesStamp_AndReturnsIt()
    {
        var shadow = _users.Add(NewUser(source: "ActiveDirectory", role: UserRole.Admin));
        var oldStamp = shadow.SecurityStamp;

        var result = await EnsureShadowUserAsync(AdResult(shadow.Username, UserRole.Viewer));

        Assert.True(result.Success);
        Assert.NotEqual(oldStamp, shadow.SecurityStamp);
        Assert.Equal(shadow.SecurityStamp, result.SecurityStamp);
        Assert.Equal(UserRole.Viewer, shadow.Role);
    }

    [Fact]
    public async Task AdLogin_SameRole_KeepsStamp()
    {
        var shadow = _users.Add(NewUser(source: "ActiveDirectory", role: UserRole.Operator));
        var oldStamp = shadow.SecurityStamp;

        var result = await EnsureShadowUserAsync(AdResult(shadow.Username, UserRole.Operator));

        Assert.True(result.Success);
        Assert.Equal(oldStamp, result.SecurityStamp);
    }

    [Fact]
    public async Task AdLogin_ShadowUserWithoutStamp_GetsOne()
    {
        var shadow = _users.Add(NewUser(source: "ActiveDirectory"));
        shadow.SecurityStamp = "";

        var result = await EnsureShadowUserAsync(AdResult(shadow.Username, shadow.Role));

        Assert.True(result.Success);
        Assert.False(string.IsNullOrEmpty(result.SecurityStamp));
        Assert.Equal(shadow.SecurityStamp, result.SecurityStamp);
    }

    // ---- local login of a user row that predates the stamp ----

    [Fact]
    public async Task LocalLogin_UserWithoutStamp_GetsOne_AndTheSessionValidates()
    {
        var user = _users.Add(NewUser());
        user.SecurityStamp = "";
        var provider = new LocalAuthenticationProvider(_users, new AcceptingPasswordHasher(),
            NullLogger<LocalAuthenticationProvider>.Instance);

        var result = await provider.AuthenticateAsync(user.Username, "any");

        Assert.True(result.Success);
        Assert.False(string.IsNullOrEmpty(result.SecurityStamp));
        Assert.Equal(user.SecurityStamp, result.SecurityStamp);
        Assert.True((await Validator().ValidateAsync(PrincipalFor(user))).IsValid);
    }

    // ---- helpers ----

    private UserSessionValidator Validator() => new(_users);

    private ServiceProvider Services()
    {
        var services = new ServiceCollection();
        services.AddLogging();
        services.AddSingleton<IUserRepository>(_users);
        services.AddScoped<IUserSessionValidator, UserSessionValidator>();
        services.AddSingleton<AspNetAuthenticationService>(_auth);
        return services.BuildServiceProvider();
    }

    private CookieValidatePrincipalContext CookieContext(ClaimsPrincipal principal, AuthenticationProperties? properties = null)
    {
        var httpContext = new DefaultHttpContext { RequestServices = Services() };
        var scheme = new AuthenticationScheme(CookieAuthenticationDefaults.AuthenticationScheme, null, typeof(CookieAuthenticationHandler));
        var options = new CookieAuthenticationOptions { TimeProvider = _clock };
        var ticket = new AuthenticationTicket(principal, properties ?? new AuthenticationProperties(), scheme.Name);
        return new CookieValidatePrincipalContext(httpContext, scheme, options, ticket);
    }

    private static async Task<bool> CircuitValidateAsync(RevalidatingAuthStateProvider provider, AuthenticationState state)
    {
        var method = typeof(RevalidatingAuthStateProvider).GetMethod(
            "ValidateAuthenticationStateAsync", BindingFlags.Instance | BindingFlags.NonPublic)!;
        return await (Task<bool>)method.Invoke(provider, [state, CancellationToken.None])!;
    }

    private async Task<AuthenticationResult> EnsureShadowUserAsync(AuthenticationResult adResult)
    {
        var adOptions = new StaticOptionsSnapshot<ActiveDirectoryOptions>(new ActiveDirectoryOptions { Enabled = true });
        var service = new PortalAuthenticationService(
            new LocalAuthenticationProvider(_users, new NoPasswordHasher(), NullLogger<LocalAuthenticationProvider>.Instance),
            new LdapAuthenticationProvider(adOptions, NullLogger<LdapAuthenticationProvider>.Instance),
            adOptions,
            _users,
            NullLogger<PortalAuthenticationService>.Instance);
        var method = typeof(PortalAuthenticationService).GetMethod("EnsureShadowUserAsync", BindingFlags.Instance | BindingFlags.NonPublic)!;
        return await (Task<AuthenticationResult>)method.Invoke(service, [adResult])!;
    }

    private static AuthenticationResult AdResult(string username, UserRole role) => new()
    {
        Success = true,
        Username = username,
        Email = $"{username}@example.test",
        Role = role,
        AuthenticationMethod = "ActiveDirectory"
    };

    private static User NewUser(string source = "Local", UserRole role = UserRole.Operator)
    {
        var name = "user" + Guid.NewGuid().ToString("N")[..8];
        return new User
        {
            Id = Guid.NewGuid(),
            Username = name,
            Email = $"{name}@example.test",
            PasswordHash = source == "Local" ? "placeholder-hash" : "",
            Role = role,
            AuthenticationSource = source
        };
    }

    /// <summary>The claims AccountController puts in the session cookie at sign-in.</summary>
    private static ClaimsPrincipal PrincipalFor(User user, string method = "Local", bool includeStamp = true)
    {
        var claims = new List<Claim>
        {
            new(ClaimTypes.Name, user.Username),
            new(ClaimTypes.Email, user.Email),
            new(ClaimTypes.Role, user.Role.ToString()),
            new("MustChangePassword", "False"),
            new("AuthenticationMethod", method),
            new(ClaimTypes.NameIdentifier, user.Id.ToString())
        };
        if (includeStamp)
        {
            claims.Add(new Claim(UserSessionValidator.SecurityStampClaimType, user.SecurityStamp));
        }
        return new ClaimsPrincipal(new ClaimsIdentity(claims, CookieAuthenticationDefaults.AuthenticationScheme));
    }

    private sealed class ManualTimeProvider(DateTimeOffset now) : TimeProvider
    {
        private DateTimeOffset _now = now;
        public override DateTimeOffset GetUtcNow() => _now;
        public void Advance(TimeSpan by) => _now += by;
    }

    private sealed class RecordingAuthenticationService : AspNetAuthenticationService
    {
        public List<string?> SignedOutSchemes { get; } = [];

        public Task SignOutAsync(HttpContext context, string? scheme, AuthenticationProperties? properties)
        {
            SignedOutSchemes.Add(scheme);
            return Task.CompletedTask;
        }

        public Task<AuthenticateResult> AuthenticateAsync(HttpContext context, string? scheme) => throw new NotSupportedException();
        public Task ChallengeAsync(HttpContext context, string? scheme, AuthenticationProperties? properties) => throw new NotSupportedException();
        public Task ForbidAsync(HttpContext context, string? scheme, AuthenticationProperties? properties) => throw new NotSupportedException();
        public Task SignInAsync(HttpContext context, string? scheme, ClaimsPrincipal principal, AuthenticationProperties? properties) => throw new NotSupportedException();
    }

    private sealed class StaticOptionsSnapshot<T>(T value) : IOptionsSnapshot<T> where T : class
    {
        public T Value => value;
        public T Get(string? name) => value;
    }

    private sealed class NoPasswordHasher : IPasswordHasher
    {
        public string HashPassword(string password) => throw new NotSupportedException();
        public bool VerifyPassword(string password, string hash) => false;
    }

    private sealed class AcceptingPasswordHasher : IPasswordHasher
    {
        public string HashPassword(string password) => throw new NotSupportedException();
        public bool VerifyPassword(string password, string hash) => true;
    }

    /// <summary>In-memory users; counts reads by id so tests can see when the "database" is hit.</summary>
    private sealed class CountingUserRepository : IUserRepository
    {
        private readonly Dictionary<Guid, User> _byId = [];

        public int GetByIdCalls { get; private set; }

        public User Add(User user)
        {
            _byId[user.Id] = user;
            return user;
        }

        public Task<User?> GetByIdAsync(Guid id, CancellationToken ct = default)
        {
            GetByIdCalls++;
            return Task.FromResult(_byId.GetValueOrDefault(id));
        }

        public Task<User?> GetByUsernameAsync(string username, CancellationToken ct = default) =>
            Task.FromResult(_byId.Values.FirstOrDefault(u => string.Equals(u.Username, username, StringComparison.OrdinalIgnoreCase)));

        public Task<User> AddAsync(User entity, CancellationToken ct = default) => Task.FromResult(Add(entity));
        public Task UpdateAsync(User entity, CancellationToken ct = default) => Task.CompletedTask;
        public Task UpdateLastLoginAsync(Guid id, CancellationToken ct = default) => Task.CompletedTask;
        public Task<User?> GetByEmailAsync(string email, CancellationToken ct = default) => throw new NotSupportedException();
        public Task<IEnumerable<User>> GetEnabledAsync(CancellationToken ct = default) => throw new NotSupportedException();
        public Task IncrementFailedLoginAsync(Guid id, CancellationToken ct = default) => throw new NotSupportedException();
        public Task ResetFailedLoginAsync(Guid id, CancellationToken ct = default) => Task.CompletedTask;
        public Task<IEnumerable<User>> GetAllAsync(CancellationToken ct = default) => throw new NotSupportedException();
        public Task DeleteAsync(Guid id, CancellationToken ct = default) => throw new NotSupportedException();
        public Task<bool> ExistsAsync(Guid id, CancellationToken ct = default) => throw new NotSupportedException();
    }
}
