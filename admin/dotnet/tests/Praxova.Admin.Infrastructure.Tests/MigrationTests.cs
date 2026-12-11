using Microsoft.EntityFrameworkCore;
using Praxova.Admin.Infrastructure.Data;
using Xunit;

namespace Praxova.Admin.Infrastructure.Tests;

/// <summary>
/// The portal runs <c>Database.Migrate()</c> at startup. EF Core 9+ throws there when the model
/// differs from the latest migration snapshot (for example seed data built from DateTime.UtcNow),
/// and the portal exits before listening (TD-017). These tests run Migrate() with EF's default
/// warning handling, as Program.cs does.
/// </summary>
public class MigrationTests : IDisposable
{
    private readonly string _dbPath = Path.Combine(Path.GetTempPath(), $"praxova-migrate-{Guid.NewGuid():N}.db");

    private PraxovaDbContext CreateContext() =>
        new(new DbContextOptionsBuilder<PraxovaDbContext>()
            .UseSqlite($"Data Source={_dbPath};Pooling=False")
            .Options);

    [Fact]
    public void Model_HasNoChangesMissingFromMigrations()
    {
        using var context = CreateContext();
        Assert.False(context.Database.HasPendingModelChanges(),
            "The EF model differs from the migration snapshot: add a migration, and keep HasData values constant.");
    }

    [Fact]
    public void Migrate_SucceedsOnFreshDatabase_AndAgainOnExistingDatabase()
    {
        using (var context = CreateContext())
        {
            context.Database.Migrate();
            Assert.Equal(11, context.Capabilities.Count(c => c.IsBuiltIn));
        }

        using (var context = CreateContext())
        {
            context.Database.Migrate();
            Assert.Empty(context.Database.GetPendingMigrations());
        }
    }

    public void Dispose()
    {
        if (File.Exists(_dbPath))
            File.Delete(_dbPath);
    }
}
