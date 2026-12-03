using Praxova.Admin.Core.Entities;
using Praxova.Admin.Core.Enums;
using Praxova.Admin.Core.Exceptions;
using Praxova.Admin.Core.Interfaces.Repositories;
using Praxova.Admin.Web.Models;
using Microsoft.AspNetCore.Mvc;

namespace Praxova.Admin.Web.Endpoints;

public static class ScanResultEndpoints
{
    public static void MapScanResultEndpoints(this IEndpointRouteBuilder app)
    {
        var group = app.MapGroup("/api/scan-results")
            .WithTags("Scan Results")
            .RequireAuthorization();

        group.MapGet("/", async (IScanResultRepository resultRepo) =>
        {
            var results = await resultRepo.GetAllAsync();
            var recent = results
                .OrderByDescending(r => r.StartedAt)
                .Take(50);
            return Results.Ok(recent.Select(ScanTargetEndpoints.MapResultToResponse));
        });

        group.MapGet("/{id:guid}", async (Guid id, IScanResultRepository resultRepo) =>
        {
            var result = await resultRepo.GetByIdAsync(id);
            if (result == null)
                throw new EntityNotFoundException("ScanResult", id);

            return Results.Ok(ScanTargetEndpoints.MapResultToResponse(result));
        });

        group.MapPost("/", async (
            [FromBody] CreateScanResultRequest request,
            IScanResultRepository resultRepo,
            IScanTargetRepository targetRepo) =>
        {
            if (!await targetRepo.ExistsAsync(request.ScanTargetId))
                throw new EntityNotFoundException("ScanTarget", request.ScanTargetId);

            if (!Enum.TryParse<ScanJobStatus>(request.Status, true, out var status))
                throw new ValidationException("Status", $"Invalid status: {request.Status}");

            var result = new ScanResult
            {
                ScanTargetId = request.ScanTargetId,
                StartedAt = request.StartedAt,
                Status = status,
                ExecutedByAgent = request.ExecutedByAgent
            };

            await resultRepo.AddAsync(result);
            return Results.Created($"/api/scan-results/{result.Id}", ScanTargetEndpoints.MapResultToResponse(result));
        });

        group.MapPut("/{id:guid}", async (
            Guid id,
            [FromBody] UpdateScanResultRequest request,
            IScanResultRepository resultRepo) =>
        {
            var result = await resultRepo.GetByIdAsync(id);
            if (result == null)
                throw new EntityNotFoundException("ScanResult", id);

            if (!Enum.TryParse<ScanJobStatus>(request.Status, true, out var status))
                throw new ValidationException("Status", $"Invalid status: {request.Status}");

            result.Status = status;
            if (request.CompletedAt.HasValue) result.CompletedAt = request.CompletedAt;
            if (request.CertsDiscovered.HasValue) result.CertsDiscovered = request.CertsDiscovered.Value;
            if (request.CertsChanged.HasValue) result.CertsChanged = request.CertsChanged.Value;
            if (request.CertsExpiring.HasValue) result.CertsExpiring = request.CertsExpiring.Value;
            if (request.CertsNew.HasValue) result.CertsNew = request.CertsNew.Value;
            if (request.ErrorMessage != null) result.ErrorMessage = request.ErrorMessage;
            if (request.DurationMs.HasValue) result.DurationMs = request.DurationMs;

            await resultRepo.UpdateAsync(result);
            return Results.Ok(ScanTargetEndpoints.MapResultToResponse(result));
        });
    }
}
