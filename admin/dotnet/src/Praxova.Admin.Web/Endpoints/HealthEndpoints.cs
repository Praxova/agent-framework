using Praxova.Admin.Core.Interfaces.Services;
using Praxova.Admin.Infrastructure.Data;
using Praxova.Admin.Web.Models;
using Microsoft.EntityFrameworkCore;

namespace Praxova.Admin.Web.Endpoints;

public static class HealthEndpoints
{
    public static void MapHealthEndpoints(this IEndpointRouteBuilder app)
    {
        var group = app.MapGroup("/api/health").WithTags("Health");

        group.MapGet("/", async (PraxovaDbContext context, ISealManager sealManager) =>
        {
            var canConnect = await context.Database.CanConnectAsync();
            var isSealed = !sealManager.IsUnsealed;
            var status = !canConnect ? "unhealthy" : isSealed ? "degraded" : "healthy";

            return Results.Ok(new HealthResponse(
                Status: status,
                Timestamp: DateTime.UtcNow,
                Version: "1.0.0",
                Database: canConnect ? "connected" : "disconnected",
                SecretsStore: isSealed ? "sealed" : "unsealed"
            ));
        });
    }
}
