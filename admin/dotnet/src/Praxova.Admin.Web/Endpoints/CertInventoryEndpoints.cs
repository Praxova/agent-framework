using Praxova.Admin.Core.Entities;
using Praxova.Admin.Core.Enums;
using Praxova.Admin.Core.Exceptions;
using Praxova.Admin.Core.Interfaces.Repositories;
using Praxova.Admin.Web.Models;
using Microsoft.AspNetCore.Mvc;

namespace Praxova.Admin.Web.Endpoints;

public static class CertInventoryEndpoints
{
    public static void MapCertInventoryEndpoints(this IEndpointRouteBuilder app)
    {
        var group = app.MapGroup("/api/cert-inventory")
            .WithTags("Certificate Inventory")
            .RequireAuthorization();

        group.MapGet("/", async (
            [FromQuery] string? health,
            [FromQuery] int? days,
            [FromQuery] Guid? targetId,
            IDiscoveredCertificateRepository certRepo) =>
        {
            IEnumerable<DiscoveredCertificate> certs;

            if (health != null && Enum.TryParse<CertHealthStatus>(health, true, out var status))
            {
                certs = await certRepo.GetByHealthStatusAsync(status);
            }
            else if (days.HasValue)
            {
                certs = await certRepo.GetExpiringWithinDaysAsync(days.Value);
            }
            else if (targetId.HasValue)
            {
                certs = await certRepo.GetByScanTargetAsync(targetId.Value);
            }
            else
            {
                certs = await certRepo.GetAllActiveAsync();
            }

            return Results.Ok(certs.Select(ScanTargetEndpoints.MapCertToResponse));
        });

        group.MapGet("/{id:guid}", async (Guid id, IDiscoveredCertificateRepository certRepo) =>
        {
            var cert = await certRepo.GetByIdAsync(id);
            if (cert == null)
                throw new EntityNotFoundException("DiscoveredCertificate", id);

            return Results.Ok(new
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
                raw_pem = cert.RawPem,
                metadata_json = cert.MetadataJson,
                is_acknowledged = cert.IsAcknowledged,
                operator_notes = cert.OperatorNotes,
                created_at = cert.CreatedAt,
                updated_at = cert.UpdatedAt
            });
        });

        group.MapGet("/summary", async (IDiscoveredCertificateRepository certRepo) =>
        {
            var summary = await certRepo.GetSummaryAsync();
            return Results.Ok(new
            {
                total_certificates = summary.TotalCertificates,
                healthy = summary.HealthyCertificates,
                expiring = summary.ExpiringCertificates,
                expired = summary.ExpiredCertificates,
                weak = summary.WeakCertificates,
                untrusted = summary.UntrustedCertificates,
                unknown = summary.UnknownCertificates,
                total_scan_targets = summary.TotalScanTargets,
                enabled_scan_targets = summary.EnabledScanTargets,
                last_scan_time = summary.LastScanTime
            });
        });

        group.MapGet("/expiring", async ([FromQuery] int? days, IDiscoveredCertificateRepository certRepo) =>
        {
            var threshold = days ?? 60;
            var certs = await certRepo.GetExpiringWithinDaysAsync(threshold);
            return Results.Ok(certs.Select(ScanTargetEndpoints.MapCertToResponse));
        });

        group.MapPut("/{id:guid}/acknowledge", async (
            Guid id,
            [FromBody] AcknowledgeCertRequest request,
            IDiscoveredCertificateRepository certRepo) =>
        {
            var cert = await certRepo.GetByIdAsync(id);
            if (cert == null)
                throw new EntityNotFoundException("DiscoveredCertificate", id);

            cert.IsAcknowledged = request.IsAcknowledged;
            await certRepo.UpdateAsync(cert);
            return Results.Ok(ScanTargetEndpoints.MapCertToResponse(cert));
        });

        group.MapPut("/{id:guid}/notes", async (
            Guid id,
            [FromBody] UpdateCertNotesRequest request,
            IDiscoveredCertificateRepository certRepo) =>
        {
            var cert = await certRepo.GetByIdAsync(id);
            if (cert == null)
                throw new EntityNotFoundException("DiscoveredCertificate", id);

            cert.OperatorNotes = request.Notes;
            await certRepo.UpdateAsync(cert);
            return Results.Ok(ScanTargetEndpoints.MapCertToResponse(cert));
        });

        group.MapGet("/by-thumbprint/{thumbprint}", async (string thumbprint, IDiscoveredCertificateRepository certRepo) =>
        {
            var certs = await certRepo.GetAllActiveAsync();
            var matches = certs.Where(c => c.Thumbprint.Equals(thumbprint, StringComparison.OrdinalIgnoreCase));
            return Results.Ok(matches.Select(ScanTargetEndpoints.MapCertToResponse));
        });

        group.MapPost("/bulk-upsert", async (
            [FromBody] BulkUpsertCertRequest request,
            IDiscoveredCertificateRepository certRepo,
            IScanTargetRepository targetRepo) =>
        {
            if (!await targetRepo.ExistsAsync(request.ScanTargetId))
                throw new EntityNotFoundException("ScanTarget", request.ScanTargetId);

            int inserted = 0, updated = 0, stale = 0;

            // Track thumbprints in this batch to detect stale certs
            var batchThumbprints = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

            foreach (var entry in request.Certificates)
            {
                batchThumbprints.Add(entry.Thumbprint);

                if (!Enum.TryParse<CertHealthStatus>(entry.HealthStatus, true, out var healthStatus))
                    healthStatus = CertHealthStatus.Unknown;

                var existing = await certRepo.GetByThumbprintAndTargetAsync(request.ScanTargetId, entry.Thumbprint);
                if (existing != null)
                {
                    // Update existing cert
                    existing.SubjectCN = entry.SubjectCN;
                    existing.SubjectDN = entry.SubjectDN;
                    existing.IssuerCN = entry.IssuerCN;
                    existing.IssuerDN = entry.IssuerDN;
                    existing.SerialNumber = entry.SerialNumber;
                    existing.NotBefore = entry.NotBefore;
                    existing.NotAfter = entry.NotAfter;
                    existing.SubjectAlternativeNames = entry.SubjectAlternativeNames;
                    existing.KeyAlgorithm = entry.KeyAlgorithm;
                    existing.KeySizeBits = entry.KeySizeBits;
                    existing.SignatureAlgorithm = entry.SignatureAlgorithm;
                    existing.IsCaCertificate = entry.IsCaCertificate;
                    existing.ChainDepth = entry.ChainDepth;
                    existing.ChainComplete = entry.ChainComplete;
                    existing.UsageCategory = entry.UsageCategory ?? "generic-tls";
                    existing.HealthStatus = healthStatus;
                    existing.DaysUntilExpiry = entry.DaysUntilExpiry;
                    existing.LastSeenAt = DateTime.UtcNow;
                    existing.RawPem = entry.RawPem;
                    existing.MetadataJson = entry.MetadataJson;

                    await certRepo.UpdateAsync(existing);
                    updated++;
                }
                else
                {
                    // Insert new cert
                    var cert = new DiscoveredCertificate
                    {
                        ScanTargetId = request.ScanTargetId,
                        SubjectCN = entry.SubjectCN,
                        SubjectDN = entry.SubjectDN,
                        IssuerCN = entry.IssuerCN,
                        IssuerDN = entry.IssuerDN,
                        SerialNumber = entry.SerialNumber,
                        Thumbprint = entry.Thumbprint,
                        NotBefore = entry.NotBefore,
                        NotAfter = entry.NotAfter,
                        SubjectAlternativeNames = entry.SubjectAlternativeNames,
                        KeyAlgorithm = entry.KeyAlgorithm,
                        KeySizeBits = entry.KeySizeBits,
                        SignatureAlgorithm = entry.SignatureAlgorithm,
                        IsCaCertificate = entry.IsCaCertificate,
                        ChainDepth = entry.ChainDepth,
                        ChainComplete = entry.ChainComplete,
                        UsageCategory = entry.UsageCategory ?? "generic-tls",
                        HealthStatus = healthStatus,
                        DaysUntilExpiry = entry.DaysUntilExpiry,
                        FirstDiscoveredAt = DateTime.UtcNow,
                        LastSeenAt = DateTime.UtcNow,
                        RawPem = entry.RawPem,
                        MetadataJson = entry.MetadataJson
                    };

                    await certRepo.AddAsync(cert);
                    inserted++;
                }
            }

            // Mark certs not in this batch as stale
            var allCertsForTarget = await certRepo.GetByScanTargetAsync(request.ScanTargetId);
            foreach (var cert in allCertsForTarget)
            {
                if (!batchThumbprints.Contains(cert.Thumbprint))
                {
                    cert.HealthStatus = CertHealthStatus.Unknown;
                    await certRepo.UpdateAsync(cert);
                    stale++;
                }
            }

            return Results.Ok(new BulkUpsertResult(inserted, updated, stale));
        });
    }
}
