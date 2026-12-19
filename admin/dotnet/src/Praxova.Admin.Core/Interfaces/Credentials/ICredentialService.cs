using Praxova.Admin.Core.Entities;

namespace Praxova.Admin.Core.Interfaces.Credentials;

/// <summary>
/// High-level service for credential operations with authorization
/// </summary>
public interface ICredentialService
{
    /// <summary>
    /// Store credentials for a service account. <paramref name="performedBy"/> names the caller in
    /// the audit event (default "System").
    /// </summary>
    Task<CredentialStoreResult> StoreCredentialsAsync(
        Guid serviceAccountId,
        CredentialSet credentials,
        CancellationToken ct = default,
        string? performedBy = null);

    /// <summary>
    /// Retrieve credentials for a service account.
    /// Requires appropriate authorization.
    /// </summary>
    Task<CredentialSet?> GetCredentialsAsync(
        Guid serviceAccountId,
        CancellationToken ct = default);

    /// <summary>
    /// Retrieve credentials using the ServiceAccount entity directly.
    /// For internal use (health checks, etc.)
    /// </summary>
    Task<CredentialSet?> GetCredentialsAsync(
        ServiceAccount account,
        CancellationToken ct = default);

    /// <summary>
    /// Delete credentials for a service account. <paramref name="performedBy"/> names the caller in
    /// the audit event (default "System").
    /// </summary>
    Task<bool> DeleteCredentialsAsync(
        Guid serviceAccountId,
        CancellationToken ct = default,
        string? performedBy = null);

    /// <summary>
    /// The username stored with a service account's credentials, for display (null if none is
    /// stored). Reading it decrypts the credential set, so it writes a CredentialAccessed audit
    /// event naming <paramref name="performedBy"/>; the password is never returned.
    /// </summary>
    Task<string?> GetStoredUsernameAsync(
        Guid serviceAccountId,
        string? performedBy = null,
        CancellationToken ct = default);

    /// <summary>
    /// Check if a service account has credentials stored
    /// </summary>
    Task<bool> HasCredentialsAsync(
        Guid serviceAccountId,
        CancellationToken ct = default);
}
