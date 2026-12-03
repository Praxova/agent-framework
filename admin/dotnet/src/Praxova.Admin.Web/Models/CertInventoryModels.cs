using System.Text.Json.Serialization;

namespace Praxova.Admin.Web.Models;

public record AcknowledgeCertRequest(
    [property: JsonPropertyName("is_acknowledged")] bool IsAcknowledged
);

public record UpdateCertNotesRequest(
    [property: JsonPropertyName("notes")] string? Notes
);

public record BulkUpsertCertRequest(
    [property: JsonPropertyName("scan_target_id")] Guid ScanTargetId,
    [property: JsonPropertyName("certificates")] IEnumerable<UpsertCertEntry> Certificates
);

public record UpsertCertEntry(
    [property: JsonPropertyName("subject_cn")] string SubjectCN,
    [property: JsonPropertyName("subject_dn")] string? SubjectDN,
    [property: JsonPropertyName("issuer_cn")] string IssuerCN,
    [property: JsonPropertyName("issuer_dn")] string? IssuerDN,
    [property: JsonPropertyName("serial_number")] string SerialNumber,
    [property: JsonPropertyName("thumbprint")] string Thumbprint,
    [property: JsonPropertyName("not_before")] DateTime NotBefore,
    [property: JsonPropertyName("not_after")] DateTime NotAfter,
    [property: JsonPropertyName("subject_alternative_names")] string? SubjectAlternativeNames,
    [property: JsonPropertyName("key_algorithm")] string? KeyAlgorithm,
    [property: JsonPropertyName("key_size_bits")] int? KeySizeBits,
    [property: JsonPropertyName("signature_algorithm")] string? SignatureAlgorithm,
    [property: JsonPropertyName("is_ca_certificate")] bool IsCaCertificate,
    [property: JsonPropertyName("chain_depth")] int ChainDepth,
    [property: JsonPropertyName("chain_complete")] bool ChainComplete,
    [property: JsonPropertyName("usage_category")] string? UsageCategory,
    [property: JsonPropertyName("health_status")] string HealthStatus,
    [property: JsonPropertyName("days_until_expiry")] int DaysUntilExpiry,
    [property: JsonPropertyName("raw_pem")] string? RawPem,
    [property: JsonPropertyName("metadata_json")] string? MetadataJson
);

public record BulkUpsertResult(
    [property: JsonPropertyName("inserted")] int Inserted,
    [property: JsonPropertyName("updated")] int Updated,
    [property: JsonPropertyName("stale")] int Stale
);
