using System.Diagnostics;
using System.IdentityModel.Tokens.Jwt;
using System.Security.Claims;
using System.DirectoryServices.Protocols;
using Praxova.Admin.Core.Entities;
using Praxova.Admin.Core.Enums;
using Praxova.Admin.Core.Exceptions;
using Praxova.Admin.Core.Interfaces.Repositories;
using Praxova.Admin.Core.Interfaces.Services;
using Praxova.Admin.Web.Authorization;
using Praxova.Admin.Web.Models;
using Praxova.Admin.Web.Services;
using Microsoft.AspNetCore.Authentication.JwtBearer;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using IAuthenticationService = Praxova.Admin.Web.Services.IAuthenticationService;
using Microsoft.Extensions.Options;

namespace Praxova.Admin.Web.Endpoints;

public static class AuthEndpoints
{
    public static void MapAuthEndpoints(this IEndpointRouteBuilder app)
    {
        var group = app.MapGroup("/api/auth").WithTags("Authentication");

        group.MapPost("/login", async (
            [FromBody] LoginRequest request,
            IAuthenticationService authService,
            ITokenService tokenService,
            IAuditEventRepository auditRepository) =>
        {
            var result = await authService.AuthenticateAsync(request.Username, request.Password);

            if (!result.Success)
            {
                await auditRepository.AddAsync(new AuditEvent
                {
                    Action = AuditAction.UserLogin,
                    PerformedBy = request.Username,
                    TargetResource = request.Username,
                    Success = false,
                    ErrorMessage = result.ErrorMessage
                });

                return Results.Unauthorized();
            }

            await auditRepository.AddAsync(new AuditEvent
            {
                Action = AuditAction.UserLogin,
                PerformedBy = result.Username!,
                TargetResource = result.Username!,
                Success = true,
                DetailsJson = $"{{\"method\":\"{result.AuthenticationMethod}\"}}"
            });

            // Build a User object for token generation
            var tokenUser = new User
            {
                Id = result.UserId ?? Guid.Empty,
                Username = result.Username!,
                Email = result.Email ?? "",
                PasswordHash = "",
                Role = result.Role,
                IsEnabled = true
            };
            var token = tokenService.GenerateToken(tokenUser);
            var expiresAt = DateTime.UtcNow.AddMinutes(60);

            return Results.Ok(new LoginResponse(
                Token: token,
                Username: result.Username!,
                Email: result.Email ?? "",
                Role: result.Role.ToString(),
                ExpiresAt: expiresAt
            ));
        });

        // POST /api/auth/change-password — the caller changes their OWN local password, as the
        // UI's change-password form does (same service: enabled/lockout checks, policy, stamp
        // rotation, audit; wrong current passwords count towards the login lockout). It lets
        // automation (docker-bootstrap) replace the seeded admin/admin. Bearer (JWT) only: API keys
        // are not users, and browser sessions use /account/change-password.
        group.MapPost("/change-password", async (
            [FromBody] ChangePasswordRequest request,
            ClaimsPrincipal user,
            IPasswordChangeService passwordChangeService) =>
        {
            var subject = user.FindFirstValue(ClaimTypes.NameIdentifier)
                ?? user.FindFirstValue(JwtRegisteredClaimNames.Sub);
            if (!Guid.TryParse(subject, out var userId))
            {
                return Results.Unauthorized();
            }

            if (string.IsNullOrEmpty(request.CurrentPassword) || string.IsNullOrEmpty(request.NewPassword))
            {
                return Results.BadRequest(new { error = "invalid_request", message = "current_password and new_password are required." });
            }

            var result = await passwordChangeService.ChangeOwnPasswordAsync(
                userId, request.CurrentPassword, request.NewPassword, "api");

            return result.Status switch
            {
                PasswordChangeStatus.Changed => Results.NoContent(),
                PasswordChangeStatus.UserNotFound => Results.Unauthorized(),
                PasswordChangeStatus.Disabled => Results.Json(new { error = "account_disabled", message = result.Error }, statusCode: StatusCodes.Status403Forbidden),
                PasswordChangeStatus.LockedOut => Results.Json(new { error = "account_locked", message = result.Error }, statusCode: StatusCodes.Status403Forbidden),
                PasswordChangeStatus.NotLocalAccount => Results.BadRequest(new { error = "not_local_account", message = result.Error }),
                PasswordChangeStatus.WrongCurrentPassword => Results.BadRequest(new { error = "current_password_incorrect", message = result.Error }),
                PasswordChangeStatus.SameAsCurrent => Results.BadRequest(new { error = "password_unchanged", message = result.Error }),
                _ => Results.BadRequest(new { error = "password_policy", message = result.Error })
            };
        }).RequireAuthorization(new AuthorizeAttribute { AuthenticationSchemes = JwtBearerDefaults.AuthenticationScheme });

        group.MapPost("/users", async (
            [FromBody] CreateUserRequest request,
            IUserRepository userRepository,
            IPasswordHasher passwordHasher,
            IAuditEventRepository auditRepository) =>
        {
            var existingUser = await userRepository.GetByUsernameAsync(request.Username);
            if (existingUser != null)
            {
                throw new DuplicateEntityException("User", request.Username);
            }

            var existingEmail = await userRepository.GetByEmailAsync(request.Email);
            if (existingEmail != null)
            {
                throw new ValidationException("Email", "Email already in use");
            }

            var user = new User
            {
                Username = request.Username,
                Email = request.Email,
                PasswordHash = passwordHasher.HashPassword(request.Password),
                Role = request.Role,
                IsEnabled = true
            };

            await userRepository.AddAsync(user);

            await auditRepository.AddAsync(new AuditEvent
            {
                Action = AuditAction.UserCreated,
                PerformedBy = "System",
                TargetResource = user.Username,
                Success = true
            });

            return Results.Created($"/api/auth/users/{user.Id}", new UserResponse(
                Id: user.Id,
                Username: user.Username,
                Email: user.Email,
                Role: user.Role.ToString(),
                IsEnabled: user.IsEnabled,
                AuthenticationSource: user.AuthenticationSource,
                LastLogin: user.LastLogin,
                CreatedAt: user.CreatedAt
            ));
        }).RequireAuthorization(AuthorizationPolicies.RequireAdmin);

        group.MapGet("/users", async (IUserRepository userRepository) =>
        {
            var users = await userRepository.GetAllAsync();
            return Results.Ok(users.Select(u => new UserResponse(
                Id: u.Id,
                Username: u.Username,
                Email: u.Email,
                Role: u.Role.ToString(),
                IsEnabled: u.IsEnabled,
                AuthenticationSource: u.AuthenticationSource,
                LastLogin: u.LastLogin,
                CreatedAt: u.CreatedAt
            )));
        }).RequireAuthorization();

        group.MapGet("/ad-status", async (IOptionsSnapshot<ActiveDirectoryOptions> adOptions) =>
        {
            var config = adOptions.Value;

            if (!config.Enabled)
            {
                return Results.Ok(new
                {
                    enabled = false,
                    server = config.LdapServer,
                    domain = config.Domain,
                    reachable = false,
                    latencyMs = 0
                });
            }

            var sw = Stopwatch.StartNew();
            bool reachable;
            try
            {
                await Task.Run(() =>
                {
                    using var connection = new LdapConnection(
                        new LdapDirectoryIdentifier(config.LdapServer, config.LdapPort));
                    connection.AuthType = AuthType.Anonymous;
                    connection.SessionOptions.ProtocolVersion = 3;

                    if (config.UseLdaps)
                    {
                        connection.SessionOptions.SecureSocketLayer = true;
                    }

                    // Anonymous RootDSE query to test connectivity
                    var searchRequest = new SearchRequest(
                        "",
                        "(objectClass=*)",
                        SearchScope.Base,
                        "defaultNamingContext");
                    connection.SendRequest(searchRequest);
                });
                reachable = true;
            }
            catch
            {
                reachable = false;
            }
            sw.Stop();

            return Results.Ok(new
            {
                enabled = true,
                server = config.LdapServer,
                domain = config.Domain,
                reachable,
                latencyMs = sw.ElapsedMilliseconds
            });
        }).RequireAuthorization();
    }
}
