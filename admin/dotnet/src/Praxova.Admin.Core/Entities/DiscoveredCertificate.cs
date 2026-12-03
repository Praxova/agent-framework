using Praxova.Admin.Core.Enums;

namespace Praxova.Admin.Core.Entities;

/// <summary>
/// A certificate discovered by scanning a ScanTarget. This is NOT the same as
/// IssuedCertificate (which tracks certs issued by Praxova's own internal CA).
/// DiscoveredCertificate tracks any cert found in the wild — customer's AD CS certs,
/// vCenter VMCA certs, Let's Encrypt certs, self-signed certs, etc.
/// </summary>
public class DiscoveredCertificate : BaseEntity
{
    /// <summary>FK to the scan target where this cert was found</summary>
    public Guid ScanTargetId { get; set; }

    /// <summary>Certificate subject CN</summary>
    public required string SubjectCN { get; set; }

    /// <summary>Full subject distinguished name</summary>
    public string? SubjectDN { get; set; }

    /// <summary>Issuer CN</summary>
    public required string IssuerCN { get; set; }

    /// <summary>Full issuer distinguished name</summary>
    public string? IssuerDN { get; set; }

    /// <summary>Serial number (hex, lowercase)</summary>
    public required string SerialNumber { get; set; }

    /// <summary>SHA-256 thumbprint (hex, lowercase)</summary>
    public required string Thumbprint { get; set; }

    /// <summary>When the certificate becomes valid</summary>
    public required DateTime NotBefore { get; set; }

    /// <summary>When the certificate expires</summary>
    public required DateTime NotAfter { get; set; }

    /// <summary>
    /// Comma-separated Subject Alternative Names (e.g., "DNS:vcenter.lab.local, DNS:vcsa.lab.local, IP:10.0.0.50")
    /// </summary>
    public string? SubjectAlternativeNames { get; set; }

    /// <summary>Key algorithm (e.g., "RSA", "ECDSA")</summary>
    public string? KeyAlgorithm { get; set; }

    /// <summary>Key size in bits (e.g., 2048, 4096, 256 for ECDSA P-256)</summary>
    public int? KeySizeBits { get; set; }

    /// <summary>Signature algorithm (e.g., "sha256WithRSAEncryption", "sha1WithRSAEncryption")</summary>
    public string? SignatureAlgorithm { get; set; }

    /// <summary>Is this a CA certificate (BasicConstraints CA:TRUE)?</summary>
    public bool IsCaCertificate { get; set; }

    /// <summary>How deep in the chain (0 = leaf, 1 = intermediate, 2+ = root or deeper)</summary>
    public int ChainDepth { get; set; }

    /// <summary>Is the full chain present and valid?</summary>
    public bool ChainComplete { get; set; }

    /// <summary>
    /// Usage category — provides semantic meaning for the cert's role.
    /// Stored as string for flexibility (e.g., "machine-ssl", "vmca-root", "solution-user",
    /// "sts-signing", "esxi-host", "ldaps", "web-server", "client-auth", "generic-tls")
    /// </summary>
    public string UsageCategory { get; set; } = "generic-tls";

    /// <summary>Computed health status based on expiry, chain, algorithm strength</summary>
    public CertHealthStatus HealthStatus { get; set; } = CertHealthStatus.Unknown;

    /// <summary>Days until expiration (computed, updated each scan)</summary>
    public int DaysUntilExpiry { get; set; }

    /// <summary>When this cert was first discovered</summary>
    public DateTime FirstDiscoveredAt { get; set; } = DateTime.UtcNow;

    /// <summary>When this cert was last seen in a scan (null = possibly removed)</summary>
    public DateTime LastSeenAt { get; set; } = DateTime.UtcNow;

    /// <summary>
    /// The full PEM-encoded certificate (optional — stored for deep inspection).
    /// May be null if the scan only captured metadata.
    /// </summary>
    public string? RawPem { get; set; }

    /// <summary>
    /// Additional metadata as JSON (e.g., vCenter solution user name, ESXi host name,
    /// Windows cert store name, extended key usage OIDs)
    /// </summary>
    public string? MetadataJson { get; set; }

    /// <summary>
    /// Whether this cert has been acknowledged/dismissed by an operator
    /// (e.g., known self-signed cert that doesn't need remediation)
    /// </summary>
    public bool IsAcknowledged { get; set; }

    /// <summary>Notes from an operator (e.g., "Vendor manages this cert, ignore expiry")</summary>
    public string? OperatorNotes { get; set; }

    // Navigation
    public ScanTarget ScanTarget { get; set; } = null!;
}
