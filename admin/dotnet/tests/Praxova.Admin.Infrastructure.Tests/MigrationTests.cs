using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Infrastructure;
using Microsoft.EntityFrameworkCore.Migrations;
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

    [Fact]
    public void UserSecurityStamp_GivesExistingUsersDistinctStamps()
    {
        // TD-019: a user row without a stamp could never keep a session, so the migration fills it.
        using (var context = CreateContext())
        {
            context.GetService<IMigrator>().Migrate("20260402011858_CertificateDiscovery");
            foreach (var name in new[] { "alice", "bob" })
            {
                context.Database.ExecuteSqlRaw(
                    "INSERT INTO Users (Id, Username, Email, PasswordHash, Role, IsEnabled, MustChangePassword, " +
                    "AuthenticationSource, FailedLoginAttempts, CreatedAt, UpdatedAt) VALUES " +
                    "({0}, {1}, {2}, 'placeholder-hash', 2, 1, 0, 'Local', 0, '2026-01-01', '2026-01-01')",
                    Guid.NewGuid(), name, name + "@example.test");
            }
        }

        using (var context = CreateContext())
        {
            context.Database.Migrate();
            var stamps = context.Users.Select(u => u.SecurityStamp).ToList();
            Assert.Equal(2, stamps.Count);
            Assert.All(stamps, s => Assert.Matches("^[0-9a-f]{32}$", s));
            Assert.NotEqual(stamps[0], stamps[1]);
        }
    }

    public void Dispose()
    {
        if (File.Exists(_dbPath))
            File.Delete(_dbPath);
    }
}
