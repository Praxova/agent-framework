using System.Security.Claims;
using Praxova.Admin.Core.Entities;
using Praxova.Admin.Core.Enums;
using Praxova.Admin.Core.Interfaces.Repositories;
using Praxova.Admin.Core.Interfaces.Services;
using Praxova.Admin.Web.Authentication;
using Praxova.Admin.Web.Services;
using Microsoft.AspNetCore.Authentication;
using IAuthenticationService = Praxova.Admin.Web.Services.IAuthenticationService;
using Microsoft.AspNetCore.Authentication.Cookies;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace Praxova.Admin.Web.Controllers;

[Route("account")]
public class AccountController : Controller
{
    private readonly IAuthenticationService _authService;
    private readonly IPasswordChangeService _passwordChangeService;
    private readonly IAuditEventRepository _auditRepository;
    private readonly RecoveryKeyPresenter _recoveryKeyPresenter;
    private readonly ILogger<AccountController> _logger;

    public AccountController(
        IAuthenticationService authService,
        IPasswordChangeService passwordChangeService,
        IAuditEventRepository auditRepository,
        RecoveryKeyPresenter recoveryKeyPresenter,
        ILogger<AccountController> logger)
    {
        _authService = authService;
        _passwordChangeService = passwordChangeService;
        _auditRepository = auditRepository;
        _recoveryKeyPresenter = recoveryKeyPresenter;
        _logger = logger;
    }

    [HttpPost("login")]
    [AllowAnonymous]
    public async Task<IActionResult> Login(
        [FromForm] string username,
        [FromForm] string password,
        [FromForm] string? returnUrl = null)
    {
        try
        {
            if (string.IsNullOrWhiteSpace(username) || string.IsNullOrWhiteSpace(password))
            {
                return Redirect($"/login?error={Uri.EscapeDataString("Username and password are required.")}&returnUrl={Uri.EscapeDataString(returnUrl ?? "")}");
            }

            var result = await _authService.AuthenticateAsync(username, password);

            if (!result.Success)
            {
                await _auditRepository.AddAsync(new AuditEvent
                {
                    Action = AuditAction.UserLogin,
                    PerformedBy = username,
                    TargetResource = username,
                    Success = false,
                    ErrorMessage = result.ErrorMessage
                });

                return Redirect($"/login?error={Uri.EscapeDataString(result.ErrorMessage ?? "Authentication failed")}&returnUrl={Uri.EscapeDataString(returnUrl ?? "")}");
            }

            // Build claims from AuthenticationResult
            var claims = new List<Claim>
            {
                new Claim(ClaimTypes.Name, result.Username!),
                new Claim(ClaimTypes.Email, result.Email ?? ""),
                new Claim(ClaimTypes.Role, result.Role.ToString()),
                new Claim("MustChangePassword", result.MustChangePassword.ToString()),
                new Claim("AuthenticationMethod", result.AuthenticationMethod)
            };

            // Without a stamp the session fails its first revalidation (TD-019), so fail closed.
            if (!string.IsNullOrEmpty(result.SecurityStamp))
            {
                claims.Add(new Claim(UserSessionValidator.SecurityStampClaimType, result.SecurityStamp));
            }

            if (result.UserId.HasValue)
            {
                claims.Add(new Claim(ClaimTypes.NameIdentifier, result.UserId.Value.ToString()));
            }

            if (!string.IsNullOrEmpty(result.DisplayName))
            {
                claims.Add(new Claim("DisplayName", result.DisplayName));
            }

            var claimsIdentity = new ClaimsIdentity(claims, CookieAuthenticationDefaults.AuthenticationScheme);
            var authProperties = new AuthenticationProperties
            {
                IsPersistent = true,
                ExpiresUtc = DateTimeOffset.UtcNow.AddHours(8)
            };

            await HttpContext.SignInAsync(
                CookieAuthenticationDefaults.AuthenticationScheme,
                new ClaimsPrincipal(claimsIdentity),
                authProperties);

            await _auditRepository.AddAsync(new AuditEvent
            {
                Action = AuditAction.UserLogin,
                PerformedBy = result.Username!,
                TargetResource = result.Username!,
                Success = true,
                DetailsJson = $"{{\"method\":\"{result.AuthenticationMethod}\"}}"
            });

            _logger.LogInformation("User {Username} logged in via {Method}", result.Username, result.AuthenticationMethod);

            // Force password change if required (local accounts only)
            if (result.MustChangePassword)
            {
                return Redirect("/change-password");
            }

            if (!string.IsNullOrEmpty(returnUrl) && Url.IsLocalUrl(returnUrl))
            {
                return Redirect(returnUrl);
            }

            return Redirect("/");
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Error during login for username: {Username}", username);
            return Redirect($"/login?error={Uri.EscapeDataString("An error occurred during login. Please try again.")}&returnUrl={Uri.EscapeDataString(returnUrl ?? "")}");
        }
    }

    [HttpPost("change-password")]
    [Authorize]
    public async Task<IActionResult> ChangePassword(
        [FromForm] string currentPassword,
        [FromForm] string newPassword,
        [FromForm] string confirmPassword)
    {
        // AD users cannot change password through the portal
        var authMethod = User.FindFirstValue("AuthenticationMethod");
        if (string.Equals(authMethod, "ActiveDirectory", StringComparison.OrdinalIgnoreCase))
        {
            return Redirect("/change-password?error=" + Uri.EscapeDataString("Active Directory users must change their password through AD."));
        }

        var userIdClaim = User.FindFirstValue(ClaimTypes.NameIdentifier);
        if (userIdClaim == null || !Guid.TryParse(userIdClaim, out var userId))
        {
            return Redirect("/change-password?error=" + Uri.EscapeDataString("Unable to identify current user."));
        }

        if (newPassword != confirmPassword)
        {
            return Redirect("/change-password?error=" + Uri.EscapeDataString("New passwords do not match."));
        }

        var result = await _passwordChangeService.ChangeOwnPasswordAsync(userId, currentPassword, newPassword, "ui");
        if (!result.Success)
        {
            return Redirect("/change-password?error=" + Uri.EscapeDataString(result.Error ?? "Password change failed."));
        }
        var user = result.User!;

        // Re-sign-in with updated claims
        var claims = new List<Claim>
        {
            new Claim(ClaimTypes.NameIdentifier, user.Id.ToString()),
            new Claim(ClaimTypes.Name, user.Username),
            new Claim(ClaimTypes.Email, user.Email),
            new Claim(ClaimTypes.Role, user.Role.ToString()),
            new Claim("MustChangePassword", "False"),
            new Claim("AuthenticationMethod", "Local"),
            new Claim(UserSessionValidator.SecurityStampClaimType, user.SecurityStamp)
        };

        var claimsIdentity = new ClaimsIdentity(claims, CookieAuthenticationDefaults.AuthenticationScheme);
        var authProperties = new AuthenticationProperties
        {
            IsPersistent = true,
            ExpiresUtc = DateTimeOffset.UtcNow.AddHours(8)
        };

        await HttpContext.SignInAsync(
            CookieAuthenticationDefaults.AuthenticationScheme,
            new ClaimsPrincipal(claimsIdentity),
            authProperties);

        // Show recovery key if one was generated during initialization
        if (_recoveryKeyPresenter.HasPendingKey)
            return Redirect("/setup/recovery-key");

        return Redirect("/");
    }

    [HttpGet("logout")]
    [HttpPost("logout")]
    [Authorize]
    public async Task<IActionResult> Logout()
    {
        var username = User.Identity?.Name ?? "Unknown";

        await HttpContext.SignOutAsync(CookieAuthenticationDefaults.AuthenticationScheme);

        _logger.LogInformation("User {Username} logged out", username);

        return Redirect("/login");
    }
}
