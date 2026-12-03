using System.Text.Json.Serialization;

namespace Praxova.Admin.Web.Models;

public record CreateScanResultRequest(
    [property: JsonPropertyName("scan_target_id")] Guid ScanTargetId,
    [property: JsonPropertyName("started_at")] DateTime StartedAt,
    [property: JsonPropertyName("status")] string Status,
    [property: JsonPropertyName("executed_by_agent")] string? ExecutedByAgent
);

public record UpdateScanResultRequest(
    [property: JsonPropertyName("status")] string Status,
    [property: JsonPropertyName("completed_at")] DateTime? CompletedAt,
    [property: JsonPropertyName("certs_discovered")] int? CertsDiscovered,
    [property: JsonPropertyName("certs_changed")] int? CertsChanged,
    [property: JsonPropertyName("certs_expiring")] int? CertsExpiring,
    [property: JsonPropertyName("certs_new")] int? CertsNew,
    [property: JsonPropertyName("error_message")] string? ErrorMessage,
    [property: JsonPropertyName("duration_ms")] long? DurationMs
);
