using System.Text.Json.Serialization;

namespace Praxova.Admin.Web.Models;

public record CreateScanTargetRequest(
    [property: JsonPropertyName("name")] string Name,
    [property: JsonPropertyName("description")] string? Description,
    [property: JsonPropertyName("target_type")] string TargetType,
    [property: JsonPropertyName("host")] string Host,
    [property: JsonPropertyName("port")] int? Port,
    [property: JsonPropertyName("config_json")] string? ConfigJson,
    [property: JsonPropertyName("service_account_id")] Guid? ServiceAccountId,
    [property: JsonPropertyName("scan_interval_hours")] int? ScanIntervalHours,
    [property: JsonPropertyName("tags")] string? Tags
);

public record UpdateScanTargetRequest(
    [property: JsonPropertyName("name")] string? Name,
    [property: JsonPropertyName("description")] string? Description,
    [property: JsonPropertyName("target_type")] string? TargetType,
    [property: JsonPropertyName("host")] string? Host,
    [property: JsonPropertyName("port")] int? Port,
    [property: JsonPropertyName("config_json")] string? ConfigJson,
    [property: JsonPropertyName("service_account_id")] Guid? ServiceAccountId,
    [property: JsonPropertyName("scan_interval_hours")] int? ScanIntervalHours,
    [property: JsonPropertyName("is_enabled")] bool? IsEnabled,
    [property: JsonPropertyName("tags")] string? Tags
);
