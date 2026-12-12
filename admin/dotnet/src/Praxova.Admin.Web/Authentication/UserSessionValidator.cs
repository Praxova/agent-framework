using System.Security.Claims;
using Praxova.Admin.Core.Interfaces.Repositories;

namespace Praxova.Admin.Web.Authentication;

/// <summary>Outcome of rechecking a portal session against the user record.</summary>
/// <param name="IsValid">True when the session may continue.</param>
/// <param name="Reason">Why the session was rejected (safe to log; never contains secrets).</param>
public sealed record SessionValidationResult(bool IsValid, string? Reason)
{
    public static readonly SessionValidationResult Valid = new(true, null);

    public static SessionValidationResult Invalid(string reason) => new(false, reason);
}

/// <summary>
/// Rechecks a portal UI session (cookie or Blazor circuit) against the current <c>User</c> row (TD-019).
/// Local accounts and AD shadow users are both checked against their <c>Users</c> row.
/// </summary>
public interface IUserSessionValidator
{
    /// <summary>
    /// Returns valid only if the user still exists, is enabled, and has the same username, role and
    /// security stamp as the session's claims.
    /// </summary>
    Task<SessionValidationResult> ValidateAsync(ClaimsPrincipal principal, CancellationToken ct = default);
}

/// <inheritdoc />
public sealed class UserSessionValidator : IUserSessionValidator
{
    /// <summary>Claim that carries <c>User.SecurityStamp</c> in the session cookie.</summary>
    public const string SecurityStampClaimType = "SecurityStamp";

    private readonly IUserRepository _users;

    public UserSessionValidator(IUserRepository users)
    {
        _users = users;
    }

    public async Task<SessionValidationResult> ValidateAsync(ClaimsPrincipal principal, CancellationToken ct = default)
    {
        if (!Guid.TryParse(principal.FindFirstValue(ClaimTypes.NameIdentifier), out var userId))
        {
            return SessionValidationResult.Invalid("session has no user id");
        }

        var user = await _users.GetByIdAsync(userId, ct);
        if (user is null)
        {
            return SessionValidationResult.Invalid("user no longer exists");
        }

        if (!user.IsEnabled)
        {
            return SessionValidationResult.Invalid("user is disabled");
        }

        if (!string.Equals(principal.FindFirstValue(ClaimTypes.Name), user.Username, StringComparison.OrdinalIgnoreCase))
        {
            return SessionValidationResult.Invalid("username does not match");
        }

        var roles = principal.FindAll(ClaimTypes.Role).Select(c => c.Value).ToList();
        if (roles.Count != 1 || roles[0] != user.Role.ToString())
        {
            return SessionValidationResult.Invalid("role changed");
        }

        // Sessions issued before the stamp existed have no claim: they are rejected (one re-login).
        var stamp = principal.FindFirstValue(SecurityStampClaimType);
        if (stamp is null || !string.Equals(stamp, user.SecurityStamp, StringComparison.Ordinal))
        {
            return SessionValidationResult.Invalid("security stamp changed");
        }

        return SessionValidationResult.Valid;
    }
}
