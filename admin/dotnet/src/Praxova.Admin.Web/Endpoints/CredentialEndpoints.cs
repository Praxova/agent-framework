using System.Security.Claims;
using System.Text.Json;
using Praxova.Admin.Core.Entities;
using Praxova.Admin.Core.Enums;
using Praxova.Admin.Core.Interfaces.Credentials;
using Praxova.Admin.Core.Interfaces.Repositories;
using Praxova.Admin.Core.Interfaces.Services;
using Praxova.Admin.Core.Models;
using Praxova.Admin.Web.Authorization;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace Praxova.Admin.Web.Endpoints;

public static class CredentialEndpoints
{
    public static void MapCredentialEndpoints(this IEndpointRouteBuilder routes)
    {
        var group = routes.MapGroup("/api/v1/service-accounts")
            .WithTags("Credentials");

        // Get credentials for a service account
        // Admins and operators can access all; agents only the accounts allowed for their key
        // (never AD accounts); tool servers none, see ServiceAccountAccessHandler
        group.MapGet("/{id:guid}/credentials", GetCredentials)
            .WithName("GetServiceAccountCredentials")
            .WithDescription("Retrieve credentials for a service account. Agent keys can only access their allowed accounts, never Active Directory accounts; tool-server keys are refused.")
            .RequireAuthorization(AuthorizationPolicies.CanAccessServiceAccountCredentials)
            .Produces<CredentialResponse>(StatusCodes.Status200OK)
            .Produces(StatusCodes.Status401Unauthorized)
            .Produces(StatusCodes.Status403Forbidden)
            .Produces(StatusCodes.Status404NotFound);

        // Check if credentials exist (without returning them)
        group.MapGet("/{id:guid}/credentials/exists", CheckCredentialsExist)
            .WithName("CheckServiceAccountCredentialsExist")
            .WithDescription("Check if credentials are configured for a service account")
            .RequireAuthorization(AuthorizationPolicies.CanReadServiceAccounts)
            .Produces<CredentialExistsResponse>(StatusCodes.Status200OK)
            .Produces(StatusCodes.Status404NotFound);

        // Store credentials for a service account (Admin only)
        group.MapPut("/{id:guid}/credentials", StoreCredentials)
            .WithName("StoreServiceAccountCredentials")
            .WithDescription("Store or update credentials for a service account")
            .RequireAuthorization(AuthorizationPolicies.CanWriteCredentials)
            .Produces<CredentialStoreResponse>(StatusCodes.Status200OK)
            .Produces(StatusCodes.Status400BadRequest)
            .Produces(StatusCodes.Status404NotFound);

        // Delete credentials for a service account (Admin only)
        group.MapDelete("/{id:guid}/credentials", DeleteCredentials)
            .WithName("DeleteServiceAccountCredentials")
            .WithDescription("Delete credentials for a service account")
            .RequireAuthorization(AuthorizationPolicies.CanWriteCredentials)
            .Produces(StatusCodes.Status204NoContent)
            .Produces(StatusCodes.Status404NotFound);

        // Test credentials for a service account (Admin only)
        group.MapPost("/{id:guid}/test-credentials", TestCredentials)
            .WithName("TestServiceAccountCredentials")
            .WithDescription("Test that credentials can be decrypted and optionally connect to the external system")
            .RequireAuthorization(AuthorizationPolicies.RequireAdmin)
            .Produces<CredentialTestResponse>(StatusCodes.Status200OK)
            .Produces(StatusCodes.Status404NotFound);
    }

    private static async Task<IResult> GetCredentials(
        Guid id,
        ICredentialService credentialService,
        IServiceAccountRepository repository,
        IAuthorizationService authorizationService,
        IAuditEventRepository auditRepository,
        ILogger<Program> logger,
        ClaimsPrincipal user,
        CancellationToken ct)
    {
        var account = await repository.GetByIdAsync(id, ct);
        if (account == null)
        {
            return Results.NotFound(new { error = "Service account not found" });
        }

        // The policy on the route only checks the role's credentials:read permission; this
        // checks that the caller may read this particular account.
        var access = await authorizationService.AuthorizeAsync(
            user, null, new ServiceAccountAccessRequirement(account));
        if (!access.Succeeded)
        {
            await auditRepository.AddAsync(new AuditEvent
            {
                Action = AuditAction.CredentialAccessed,
                PerformedBy = user.Identity?.Name ?? "unknown",
                TargetResource = account.Name,
                Success = false,
                ErrorMessage = "Caller may not read this service account's credentials",
                DetailsJson = JsonSerializer.Serialize(new
                {
                    action = "service-account-credential-fetch-denied",
                    accountId = id,
                    accountProvider = account.Provider,
                    callerKeyId = user.FindFirst("key_id")?.Value,
                    callerRole = user.FindFirst(ClaimTypes.Role)?.Value,
                    callerAgentId = user.FindFirst(AgentCaller.AgentIdClaim)?.Value,
                    callerToolServerId = user.FindFirst(ToolServerCaller.ToolServerIdClaim)?.Value
                })
            }, ct);
            logger.LogWarning("Denied credential fetch for service account {AccountId} by {Caller} (key {KeyId})",
                id, user.Identity?.Name ?? "unknown", user.FindFirst("key_id")?.Value ?? "none");
            return Results.Json(
                new { error = "service_account_not_allowed", detail = "This caller may not read this service account's credentials" },
                statusCode: StatusCodes.Status403Forbidden);
        }

        var credentials = await credentialService.GetCredentialsAsync(account, ct);
        if (credentials == null || credentials.IsEmpty)
        {
            return Results.NotFound(new { error = "No credentials configured for this service account" });
        }

        return Results.Ok(new CredentialResponse(
            ServiceAccountId: id,
            ServiceAccountName: account.Name,
            Provider: account.Provider,
            AccountType: account.AccountType,
            Credentials: credentials.Values,
            ExpiresAt: credentials.ExpiresAt
        ));
    }

    private static async Task<IResult> CheckCredentialsExist(
        Guid id,
        ICredentialService credentialService,
        IServiceAccountRepository repository,
        CancellationToken ct)
    {
        var account = await repository.GetByIdAsync(id, ct);
        if (account == null)
        {
            return Results.NotFound(new { error = "Service account not found" });
        }

        var hasCredentials = await credentialService.HasCredentialsAsync(id, ct);

        return Results.Ok(new CredentialExistsResponse(
            ServiceAccountId: id,
            HasCredentials: hasCredentials,
            CredentialStorage: account.CredentialStorage.ToString(),
            LastUpdated: account.CredentialsUpdatedAt
        ));
    }

    private static async Task<IResult> StoreCredentials(
        Guid id,
        [FromBody] StoreCredentialsRequest request,
        ICredentialService credentialService,
        IServiceAccountRepository repository,
        ClaimsPrincipal user,
        CancellationToken ct)
    {
        var account = await repository.GetByIdAsync(id, ct);
        if (account == null)
        {
            return Results.NotFound(new { error = "Service account not found" });
        }

        if (request.Credentials == null || request.Credentials.Count == 0)
        {
            return Results.BadRequest(new { error = "Credentials are required" });
        }

        var credentialSet = new CredentialSet(request.Credentials);
        var result = await credentialService.StoreCredentialsAsync(id, credentialSet, ct, CallerName(user));

        if (!result.Success)
        {
            return Results.BadRequest(new { error = result.ErrorMessage });
        }

        return Results.Ok(new CredentialStoreResponse(
            Success: true,
            Message: "Credentials stored successfully",
            ServiceAccountId: id
        ));
    }

    private static async Task<IResult> DeleteCredentials(
        Guid id,
        ICredentialService credentialService,
        IServiceAccountRepository repository,
        ClaimsPrincipal user,
        CancellationToken ct)
    {
        var account = await repository.GetByIdAsync(id, ct);
        if (account == null)
        {
            return Results.NotFound(new { error = "Service account not found" });
        }

        var result = await credentialService.DeleteCredentialsAsync(id, ct, CallerName(user));

        return result
            ? Results.NoContent()
            : Results.BadRequest(new { error = "Failed to delete credentials" });
    }

    /// <summary>Who wrote the credentials, for the audit event: the user, or the API key's prefix.</summary>
    private static string CallerName(ClaimsPrincipal user)
    {
        var keyPrefix = user.FindFirst("key_prefix")?.Value;
        if (keyPrefix != null)
            return $"api-key:{keyPrefix}";
        return user.Identity?.Name ?? "unknown";
    }

    private static async Task<IResult> TestCredentials(
        Guid id,
        ICredentialService credentialService,
        IServiceAccountRepository repository,
        IProviderRegistry providerRegistry,
        CancellationToken ct)
    {
        var account = await repository.GetByIdAsync(id, ct);
        if (account == null)
        {
            return Results.NotFound(new { error = "Service account not found" });
        }

        // Step 1: Try to decrypt credentials
        bool canDecrypt;
        string? decryptError = null;
        try
        {
            var credentials = await credentialService.GetCredentialsAsync(account, ct);
            canDecrypt = credentials != null && !credentials.IsEmpty;
            if (!canDecrypt)
                decryptError = "No credentials stored for this service account";
        }
        catch (Exception ex)
        {
            canDecrypt = false;
            decryptError = $"Failed to decrypt credentials: {ex.Message}";
        }

        // Step 2: If decryption succeeded, try to connect via provider
        bool? canConnect = null;
        string message;
        if (canDecrypt)
        {
            var provider = providerRegistry.GetProvider(account.Provider);
            if (provider != null && provider.IsImplemented)
            {
                try
                {
                    var healthResult = await provider.TestConnectivityAsync(account, ct);
                    canConnect = healthResult.Status == Praxova.Admin.Core.Enums.HealthStatus.Healthy;
                    message = canConnect.Value
                        ? $"Credentials valid — {healthResult.Message}"
                        : $"Credentials decrypted but connection failed: {healthResult.Message}";
                }
                catch (Exception ex)
                {
                    canConnect = false;
                    message = $"Credentials decrypted but connection test failed: {ex.Message}";
                }
            }
            else
            {
                message = "Credentials retrieved and decrypted successfully (no provider connectivity test available)";
            }
        }
        else
        {
            message = decryptError ?? "Credential test failed";
        }

        return Results.Ok(new CredentialTestResponse(
            CanDecrypt: canDecrypt,
            CanConnect: canConnect,
            Message: message,
            TestedAt: DateTime.UtcNow
        ));
    }
}

// Request/Response DTOs
public record CredentialTestResponse(
    bool CanDecrypt,
    bool? CanConnect,
    string Message,
    DateTime TestedAt
);

public record CredentialResponse(
    Guid ServiceAccountId,
    string ServiceAccountName,
    string Provider,
    string AccountType,
    Dictionary<string, string> Credentials,
    DateTime? ExpiresAt
);

public record CredentialExistsResponse(
    Guid ServiceAccountId,
    bool HasCredentials,
    string CredentialStorage,
    DateTime? LastUpdated
);

public record StoreCredentialsRequest(
    Dictionary<string, string> Credentials
);

public record CredentialStoreResponse(
    bool Success,
    string Message,
    Guid ServiceAccountId
);
