namespace Praxova.Admin.Core.Enums;

/// <summary>
/// Health assessment of a discovered certificate.
/// </summary>
public enum CertHealthStatus
{
    /// <summary>Healthy — more than 60 days until expiration</summary>
    Healthy,

    /// <summary>Expiring soon — within configured threshold (default 60 days)</summary>
    Expiring,

    /// <summary>Expired — past NotAfter date</summary>
    Expired,

    /// <summary>Weak — uses deprecated algorithm (SHA-1) or small key (&lt;2048 RSA)</summary>
    Weak,

    /// <summary>Revoked — appears on CRL or OCSP reports revoked</summary>
    Revoked,

    /// <summary>Untrusted — chain is incomplete or root is not trusted</summary>
    Untrusted,

    /// <summary>Health status could not be determined</summary>
    Unknown
}
