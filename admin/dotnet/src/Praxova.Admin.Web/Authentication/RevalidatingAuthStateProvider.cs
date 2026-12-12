using Microsoft.AspNetCore.Components.Authorization;
using Microsoft.AspNetCore.Components.Server;

namespace Praxova.Admin.Web.Authentication;

/// <summary>
/// Blazor Server authentication state provider. The framework seeds it with the user of the HTTP
/// request that opened the page or circuit; every <see cref="CookieSessionRevalidation.Interval"/>
/// it rechecks that user through <see cref="IUserSessionValidator"/> and, if the check fails, turns
/// the circuit anonymous. Without this, an open browser tab would keep a revoked session alive,
/// because a circuit does not send the cookie again (TD-019).
/// </summary>
public sealed class RevalidatingAuthStateProvider : RevalidatingServerAuthenticationStateProvider
{
    private readonly IServiceScopeFactory _scopeFactory;
    private readonly ILogger<RevalidatingAuthStateProvider> _logger;

    public RevalidatingAuthStateProvider(ILoggerFactory loggerFactory, IServiceScopeFactory scopeFactory)
        : base(loggerFactory)
    {
        _scopeFactory = scopeFactory;
        _logger = loggerFactory.CreateLogger<RevalidatingAuthStateProvider>();
    }

    protected override TimeSpan RevalidationInterval => CookieSessionRevalidation.Interval;

    protected override async Task<bool> ValidateAuthenticationStateAsync(
        AuthenticationState authenticationState, CancellationToken cancellationToken)
    {
        var user = authenticationState.User;
        if (user.Identity?.IsAuthenticated != true)
        {
            return true;
        }

        // The circuit outlives any one scope; use a fresh one so the DbContext is not shared.
        await using var scope = _scopeFactory.CreateAsyncScope();
        var validator = scope.ServiceProvider.GetRequiredService<IUserSessionValidator>();
        var result = await validator.ValidateAsync(user, cancellationToken);
        if (!result.IsValid)
        {
            _logger.LogWarning("Ending Blazor circuit session of {Username}: {Reason}",
                user.Identity?.Name ?? "unknown", result.Reason);
        }

        return result.IsValid;
    }
}
