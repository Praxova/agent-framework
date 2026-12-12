using Praxova.Admin.Core.Enums;

namespace Praxova.Admin.Core.Models;

public record AuthenticationResult
{
    public bool Success { get; init; }
    public string? Username { get; init; }
    public string? DisplayName { get; init; }
    public string? Email { get; init; }
    public UserRole Role { get; init; } = UserRole.Viewer;
    public string? ErrorMessage { get; init; }
    public string AuthenticationMethod { get; init; } = "Local";
    public bool MustChangePassword { get; init; } = false;
    public Guid? UserId { get; init; }

    /// <summary>The user's <c>SecurityStamp</c>, written into the session cookie (TD-019).</summary>
    public string? SecurityStamp { get; init; }
}
