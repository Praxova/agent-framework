using Praxova.Admin.Core.Entities;
using Praxova.Admin.Core.Enums;
using Praxova.Admin.Core.Exceptions;
using Praxova.Admin.Core.Interfaces.Repositories;
using Praxova.Admin.Web.Models;
using Microsoft.AspNetCore.Mvc;

namespace Praxova.Admin.Web.Endpoints;

public static class ScanTargetEndpoints
{
    public static void MapScanTargetEndpoints(this IEndpointRouteBuilder app)
    {
        var group = app.MapGroup("/api/scan-targets")
            .WithTags("Scan Targets")
            .RequireAuthorization();

        group.MapGet("/", async (IScanTargetRepository repository) =>
        {
            var targets = await repository.GetAllAsync();
            return Results.Ok(targets.Select(MapToResponse));
        });

        group.MapGet("/{id:guid}", async (Guid id, IScanTargetRepository repository, IDiscoveredCertificateRepository certRepo) =>
        {
            var target = await repository.GetByIdAsync(id);
            if (target == null)
                throw new EntityNotFoundException("ScanTarget", id);

            var certs = await certRepo.GetByScanTargetAsync(id);
            return Results.Ok(new
            {
                id = target.Id,
                name = target.Name,
                description = target.Description,
                target_type = target.TargetType.ToString(),
                host = target.Host,
                port = target.Port,
                config_json = target.ConfigJson,
                service_account_id = target.ServiceAccountId,
                service_account_name = target.ServiceAccount?.Name,
                scan_interval_hours = target.ScanIntervalHours,
                is_enabled = target.IsEnabled,
                last_scanned_at = target.LastScannedAt,
                last_scan_status = target.LastScanStatus?.ToString(),
                last_scan_error = target.LastScanError,
                tags = target.Tags,
                discovered_cert_count = certs.Count(),
                created_at = target.CreatedAt,
                updated_at = target.UpdatedAt
            });
        });

        group.MapGet("/name/{name}", async (string name, IScanTargetRepository repository) =>
        {
            var target = await repository.GetByNameAsync(name);
            if (target == null)
                return Results.NotFound();

            return Results.Ok(MapToResponse(target));
        });

        group.MapPost("/", async (
            [FromBody] CreateScanTargetRequest request,
            IScanTargetRepository repository) =>
        {
            var existing = await repository.GetByNameAsync(request.Name);
            if (existing != null)
                throw new DuplicateEntityException("ScanTarget", request.Name);

            if (!Enum.TryParse<ScanTargetType>(request.TargetType, true, out var targetType))
                throw new ValidationException("TargetType", $"Invalid target type: {request.TargetType}");

            var target = new ScanTarget
            {
                Name = request.Name,
                Description = request.Description,
                TargetType = targetType,
                Host = request.Host,
                Port = request.Port,
                ConfigJson = request.ConfigJson,
                ServiceAccountId = request.ServiceAccountId,
                ScanIntervalHours = request.ScanIntervalHours ?? 24,
                Tags = request.Tags
            };

            await repository.AddAsync(target);
            return Results.Created($"/api/scan-targets/{target.Id}", MapToResponse(target));
        });

        group.MapPut("/{id:guid}", async (
            Guid id,
            [FromBody] UpdateScanTargetRequest request,
            IScanTargetRepository repository) =>
        {
            var target = await repository.GetByIdAsync(id);
            if (target == null)
                throw new EntityNotFoundException("ScanTarget", id);

            if (request.Name != null) target.Name = request.Name;
            if (request.Description != null) target.Description = request.Description;
            if (request.Host != null) target.Host = request.Host;
            if (request.Port.HasValue) target.Port = request.Port;
            if (request.ConfigJson != null) target.ConfigJson = request.ConfigJson;
            if (request.ServiceAccountId.HasValue) target.ServiceAccountId = request.ServiceAccountId;
            if (request.ScanIntervalHours.HasValue) target.ScanIntervalHours = request.ScanIntervalHours.Value;
            if (request.IsEnabled.HasValue) target.IsEnabled = request.IsEnabled.Value;
            if (request.Tags != null) target.Tags = request.Tags;

            if (request.TargetType != null)
            {
                if (!Enum.TryParse<ScanTargetType>(request.TargetType, true, out var targetType))
                    throw new ValidationException("TargetType", $"Invalid target type: {request.TargetType}");
                target.TargetType = targetType;
            }

            await repository.UpdateAsync(target);
            return Results.Ok(MapToResponse(target));
        });

        group.MapDelete("/{id:guid}", async (Guid id, IScanTargetRepository repository) =>
        {
            var target = await repository.GetByIdAsync(id);
            if (target == null)
                throw new EntityNotFoundException("ScanTarget", id);

            await repository.DeleteAsync(id);
            return Results.NoContent();
        });

        group.MapGet("/{id:guid}/certificates", async (Guid id, IScanTargetRepository repository, IDiscoveredCertificateRepository certRepo) =>
        {
            if (!await repository.ExistsAsync(id))
                throw new EntityNotFoundException("ScanTarget", id);

            var certs = await certRepo.GetByScanTargetAsync(id);
            return Results.Ok(certs.Select(MapCertToResponse));
        });

        group.MapGet("/{id:guid}/scan-history", async (Guid id, IScanTargetRepository repository, IScanResultRepository resultRepo) =>
        {
            if (!await repository.ExistsAsync(id))
                throw new EntityNotFoundException("ScanTarget", id);

            var results = await resultRepo.GetByScanTargetAsync(id);
            return Results.Ok(results.Select(MapResultToResponse));
        });

        group.MapPost("/{id:guid}/scan", async (Guid id, IScanTargetRepository repository) =>
        {
            var target = await repository.GetByIdAsync(id);
            if (target == null)
                throw new EntityNotFoundException("ScanTarget", id);

            target.LastScanStatus = ScanJobStatus.Pending;
            await repository.UpdateAsync(target);

            return Results.Accepted(value: new { message = "Scan queued", scan_target_id = id });
        });

        group.MapGet("/due", async (IScanTargetRepository repository) =>
        {
            var targets = await repository.GetDueScanAsync();
            return Results.Ok(targets.Select(MapToResponse));
        });
    }

    private static object MapToResponse(ScanTarget target) => new
    {
        id = target.Id,
        name = target.Name,
        description = target.Description,
        target_type = target.TargetType.ToString(),
        host = target.Host,
        port = target.Port,
        config_json = target.ConfigJson,
        service_account_id = target.ServiceAccountId,
        service_account_name = target.ServiceAccount?.Name,
        scan_interval_hours = target.ScanIntervalHours,
        is_enabled = target.IsEnabled,
        last_scanned_at = target.LastScannedAt,
        last_scan_status = target.LastScanStatus?.ToString(),
        last_scan_error = target.LastScanError,
        tags = target.Tags,
        created_at = target.CreatedAt,
        updated_at = target.UpdatedAt
    };

    internal static object MapCertToResponse(DiscoveredCertificate cert) => new
    {
        id = cert.Id,
        scan_target_id = cert.ScanTargetId,
        subject_cn = cert.SubjectCN,
        subject_dn = cert.SubjectDN,
        issuer_cn = cert.IssuerCN,
        issuer_dn = cert.IssuerDN,
        serial_number = cert.SerialNumber,
        thumbprint = cert.Thumbprint,
        not_before = cert.NotBefore,
        not_after = cert.NotAfter,
        subject_alternative_names = cert.SubjectAlternativeNames,
        key_algorithm = cert.KeyAlgorithm,
        key_size_bits = cert.KeySizeBits,
        signature_algorithm = cert.SignatureAlgorithm,
        is_ca_certificate = cert.IsCaCertificate,
        chain_depth = cert.ChainDepth,
        chain_complete = cert.ChainComplete,
        usage_category = cert.UsageCategory,
        health_status = cert.HealthStatus.ToString(),
        days_until_expiry = cert.DaysUntilExpiry,
        first_discovered_at = cert.FirstDiscoveredAt,
        last_seen_at = cert.LastSeenAt,
        is_acknowledged = cert.IsAcknowledged,
        operator_notes = cert.OperatorNotes,
        created_at = cert.CreatedAt,
        updated_at = cert.UpdatedAt
    };

    internal static object MapResultToResponse(ScanResult result) => new
    {
        id = result.Id,
        scan_target_id = result.ScanTargetId,
        started_at = result.StartedAt,
        completed_at = result.CompletedAt,
        status = result.Status.ToString(),
        certs_discovered = result.CertsDiscovered,
        certs_changed = result.CertsChanged,
        certs_expiring = result.CertsExpiring,
        certs_new = result.CertsNew,
        error_message = result.ErrorMessage,
        duration_ms = result.DurationMs,
        executed_by_agent = result.ExecutedByAgent,
        created_at = result.CreatedAt,
        updated_at = result.UpdatedAt
    };
}
