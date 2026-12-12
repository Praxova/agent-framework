using Praxova.Admin.Core.Enums;

namespace Praxova.Admin.Core.Entities;

public class User : BaseEntity
{
    public required string Username { get; set; }
    public required string Email { get; set; }
    public required string PasswordHash { get; set; }
    public UserRole Role { get; set; } = UserRole.Viewer;
    public bool IsEnabled { get; set; } = true;
    public bool MustChangePassword { get; set; } = false;
    public string AuthenticationSource { get; set; } = "Local";
    public DateTime? LastLogin { get; set; }
    public int FailedLoginAttempts { get; set; } = 0;
    public DateTime? LockoutEnd { get; set; }

    /// <summary>
    /// Random value copied into the session cookie at sign-in. Rotating it (password change,
    /// enable/disable, role change) ends every existing portal session of this user at its next
    /// revalidation (TD-019). Not a credential, but never log or return it.
    /// </summary>
    public string SecurityStamp { get; set; } = NewSecurityStamp();

    /// <summary>Replaces <see cref="SecurityStamp"/>, revoking the user's existing sessions.</summary>
    public void RotateSecurityStamp() => SecurityStamp = NewSecurityStamp();

    private static string NewSecurityStamp() => Guid.NewGuid().ToString("N");
}
