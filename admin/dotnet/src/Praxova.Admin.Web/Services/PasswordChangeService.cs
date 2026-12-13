using System.Text.RegularExpressions;
using Praxova.Admin.Core.Entities;
using Praxova.Admin.Core.Enums;
using Praxova.Admin.Core.Interfaces.Repositories;
using Praxova.Admin.Core.Interfaces.Services;

namespace Praxova.Admin.Web.Services;

/// <summary>Outcome of <see cref="IPasswordChangeService.ChangeOwnPasswordAsync"/>.</summary>
public enum PasswordChangeStatus
{
    Changed,
    UserNotFound,
    Disabled,
    LockedOut,
    NotLocalAccount,
    WrongCurrentPassword,
    SameAsCurrent,
    PolicyViolation
}

/// <summary>Result of a password change; <see cref="Error"/> is safe to show the caller.</summary>
public sealed record PasswordChangeResult(PasswordChangeStatus Status, string? Error, User? User)
{
    public bool Success => Status == PasswordChangeStatus.Changed;
}

/// <summary>
/// Changes a local portal user's own password. Shared by the UI form
/// (<c>AccountController</c>) and <c>POST /api/auth/change-password</c> so both apply the same
/// checks: account enabled and not locked out, current password (failures count towards the
/// login lockout), password policy, security-stamp rotation (ends the user's other cookie sessions,
/// TD-019; API JWTs are not rechecked) and an audit event.
/// </summary>
public interface IPasswordChangeService
{
    /// <summary>
    /// Verifies <paramref name="currentPassword"/> and sets <paramref name="newPassword"/> for the
    /// local user <paramref name="userId"/>. <paramref name="channel"/> ("ui" or "api") is recorded in
    /// the audit event. Neither password is ever logged or audited. Disabled and locked-out users are
    /// refused, and a wrong current password counts as a failed login (lockout after 5).
    /// </summary>
    Task<PasswordChangeResult> ChangeOwnPasswordAsync(
        Guid userId, string currentPassword, string newPassword, string channel, CancellationToken ct = default);
}

public sealed class PasswordChangeService : IPasswordChangeService
{
    private readonly IUserRepository _users;
    private readonly IPasswordHasher _passwordHasher;
    private readonly IAuditEventRepository _audit;
    private readonly ILogger<PasswordChangeService> _logger;

    public PasswordChangeService(
        IUserRepository users,
        IPasswordHasher passwordHasher,
        IAuditEventRepository audit,
        ILogger<PasswordChangeService> logger)
    {
        _users = users;
        _passwordHasher = passwordHasher;
        _audit = audit;
        _logger = logger;
    }

    public async Task<PasswordChangeResult> ChangeOwnPasswordAsync(
        Guid userId, string currentPassword, string newPassword, string channel, CancellationToken ct = default)
    {
        var user = await _users.GetByIdAsync(userId, ct);
        if (user == null)
            return new(PasswordChangeStatus.UserNotFound, "User not found.", null);

        // AD users keep their password in AD; the portal row holds no usable hash.
        if (!string.Equals(user.AuthenticationSource, "Local", StringComparison.OrdinalIgnoreCase))
            return await FailAsync(user, PasswordChangeStatus.NotLocalAccount,
                "Active Directory users must change their password through AD.", channel, ct);

        // Same gates as login: a disabled or locked-out account cannot change its password, and a
        // wrong current password counts towards the lockout (no unlimited guessing with a token).
        if (!user.IsEnabled)
            return await FailAsync(user, PasswordChangeStatus.Disabled, "Your account has been disabled.", channel, ct);

        if (user.LockoutEnd.HasValue && user.LockoutEnd.Value > DateTime.UtcNow)
            return await FailAsync(user, PasswordChangeStatus.LockedOut,
                "Account temporarily locked; try again later.", channel, ct);

        if (!_passwordHasher.VerifyPassword(currentPassword, user.PasswordHash))
        {
            await _users.IncrementFailedLoginAsync(user.Id, ct);
            return await FailAsync(user, PasswordChangeStatus.WrongCurrentPassword,
                "Current password is incorrect.", channel, ct);
        }

        if (currentPassword == newPassword)
            return await FailAsync(user, PasswordChangeStatus.SameAsCurrent,
                "New password must be different from current password.", channel, ct);

        var policyError = PasswordPolicy.Validate(newPassword, user.Username);
        if (policyError != null)
            return await FailAsync(user, PasswordChangeStatus.PolicyViolation, policyError, channel, ct);

        user.PasswordHash = _passwordHasher.HashPassword(newPassword);
        user.MustChangePassword = false;
        user.FailedLoginAttempts = 0;
        user.LockoutEnd = null;
        // Ends this user's other cookie sessions (TD-019; JWTs live out their 60 minutes); the UI
        // re-issues its own cookie afterwards.
        user.RotateSecurityStamp();
        await _users.UpdateAsync(user, ct);

        await _audit.AddAsync(new AuditEvent
        {
            Action = AuditAction.PasswordChanged,
            PerformedBy = user.Username,
            TargetResource = user.Username,
            Success = true,
            DetailsJson = System.Text.Json.JsonSerializer.Serialize(new { channel })
        }, ct);

        _logger.LogInformation("User {Username} changed their password ({Channel})", user.Username, channel);
        return new(PasswordChangeStatus.Changed, null, user);
    }

    private async Task<PasswordChangeResult> FailAsync(
        User user, PasswordChangeStatus status, string error, string channel, CancellationToken ct)
    {
        await _audit.AddAsync(new AuditEvent
        {
            Action = AuditAction.PasswordChanged,
            PerformedBy = user.Username,
            TargetResource = user.Username,
            Success = false,
            ErrorMessage = error,
            DetailsJson = System.Text.Json.JsonSerializer.Serialize(new { channel, reason = status.ToString() })
        }, ct);
        return new(status, error, user);
    }
}

/// <summary>Password rules for local portal accounts.</summary>
public static class PasswordPolicy
{
    private static readonly Lazy<HashSet<string>> CommonPasswords = new(() =>
    {
        var assembly = typeof(PasswordPolicy).Assembly;
        using var stream = assembly.GetManifestResourceStream("Praxova.Admin.Web.Resources.CommonPasswords.txt");
        if (stream == null) return new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        using var reader = new StreamReader(stream);
        var passwords = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        string? line;
        while ((line = reader.ReadLine()) != null)
        {
            var trimmed = line.Trim();
            if (trimmed.Length > 0)
                passwords.Add(trimmed);
        }
        return passwords;
    });

    /// <summary>Returns why <paramref name="password"/> is not allowed, or null if it is.</summary>
    public static string? Validate(string password, string username)
    {
        if (password.Length > 128)
            return "Password must be no longer than 128 characters.";
        if (password.Length < 12)
            return "Password must be at least 12 characters long.";

        var complexityScore = 0;
        if (Regex.IsMatch(password, @"[A-Z]")) complexityScore++;
        if (Regex.IsMatch(password, @"[a-z]")) complexityScore++;
        if (Regex.IsMatch(password, @"[0-9]")) complexityScore++;
        if (Regex.IsMatch(password, @"[!@#$%^&*()\-_+=\[\]{}|;':"",./<>?\\]")) complexityScore++;

        if (complexityScore < 3)
            return "Password must contain at least 3 of: uppercase letter, lowercase letter, number, special character.";

        if (password.Contains("admin", StringComparison.OrdinalIgnoreCase))
            return "Password cannot contain the word 'admin'.";
        if (username.Length >= 3 && password.Contains(username, StringComparison.OrdinalIgnoreCase))
            return "Password cannot contain your username.";

        if (CommonPasswords.Value.Contains(password))
            return "This password is too commonly used — please choose a different password.";

        return null;
    }
}
