namespace Praxova.ToolServer.Configuration;

/// <summary>
/// Configuration settings for the Tool Server.
/// </summary>
public class ToolServerSettings
{
    /// <summary>
    /// Active Directory groups that cannot be modified.
    /// </summary>
    public string[] ProtectedGroups { get; set; } = Array.Empty<string>();

    /// <summary>
    /// Active Directory accounts (sAMAccountName, exact match) that cannot be modified.
    /// See also <see cref="ProtectedAccountPatterns"/> and the attribute checks in ProtectedPrincipalPolicy.
    /// </summary>
    public string[] ProtectedAccounts { get; set; } = Array.Empty<string>();

    /// <summary>
    /// Anchored, case-insensitive globs ("*" and "?") matched against the resolved sAMAccountName of a
    /// user the tool server is asked to modify (ADR-021). Example: "svc-*" protects every svc- account.
    /// </summary>
    public string[] ProtectedAccountPatterns { get; set; } = Array.Empty<string>();

    /// <summary>
    /// OUs whose users cannot be modified (ADR-021). A one-component entry ("OU=ServiceAccounts")
    /// matches that OU at any depth; a full DN matches that subtree only.
    /// </summary>
    public string[] ProtectedOus { get; set; } = Array.Empty<string>();

    /// <summary>
    /// When non-empty, only users under one of these OUs (same matching as <see cref="ProtectedOus"/>)
    /// can be modified (ADR-021). Empty means no OU allow-list.
    /// </summary>
    public string[] AllowedUserOus { get; set; } = Array.Empty<string>();

    /// <summary>
    /// Allowed UNC paths for file permission operations.
    /// Supports wildcards (e.g., "\\\\*\\share*").
    /// </summary>
    public string[] AllowedPaths { get; set; } = Array.Empty<string>();

    /// <summary>
    /// API key for authenticating requests (optional).
    /// </summary>
    public string? ApiKey { get; set; }

    /// <summary>
    /// Active Directory domain name (e.g., "montanifarms.com").
    /// If not specified, uses the default domain context.
    /// </summary>
    public string? DomainName { get; set; }

    /// <summary>
    /// AD service account username for authenticated binds (e.g., "svc-praxova@montanifarms.com").
    /// If not specified, the tool server runs as the machine account (NTLM/Kerberos).
    /// </summary>
    public string? ServiceAccountUsername { get; set; }

    /// <summary>
    /// AD service account password for authenticated binds.
    /// </summary>
    public string? ServiceAccountPassword { get; set; }

    /// <summary>
    /// Allowed UNC paths for software installation packages.
    /// Supports wildcards (e.g., "\\\\fileserver\\software\\*").
    /// If empty, remote software install is disabled.
    /// </summary>
    public string[] AllowedSoftwarePaths { get; set; } = Array.Empty<string>();

    /// <summary>
    /// Azure / Entra ID configuration for cloud operations.
    /// </summary>
    public AzureSettings? Azure { get; set; }

    /// <summary>
    /// Admin Portal connection settings for credential retrieval.
    /// </summary>
    public PortalSettings? Portal { get; set; }
}

/// <summary>
/// Settings for connecting to the Praxova Admin Portal.
/// </summary>
public class PortalSettings
{
    /// <summary>
    /// Admin Portal URL (e.g., "https://admin-portal:5001").
    /// </summary>
    public string? Url { get; set; }

    /// <summary>
    /// This tool server's ID in the portal (GUID).
    /// </summary>
    public string? ToolServerId { get; set; }

    /// <summary>
    /// API key for portal authentication (X-API-Key header).
    /// </summary>
    public string? ApiKey { get; set; }

    /// <summary>
    /// Interval between portal heartbeats in seconds. Default: 60.
    /// </summary>
    public int HeartbeatIntervalSeconds { get; set; } = 60;
}
