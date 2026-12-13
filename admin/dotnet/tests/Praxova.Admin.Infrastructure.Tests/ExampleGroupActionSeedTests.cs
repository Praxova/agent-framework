using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Logging.Abstractions;
using Praxova.Admin.Infrastructure.Data;
using Praxova.Admin.Infrastructure.Data.Seeding;
using Xunit;

namespace Praxova.Admin.Infrastructure.Tests;

/// <summary>
/// ADR-021: the few-shot examples teach the group direction and the write level.
/// </summary>
public class ExampleGroupActionSeedTests
{
    private static PraxovaDbContext CreateContext() =>
        new(new DbContextOptionsBuilder<PraxovaDbContext>()
            .UseInMemoryDatabase(Guid.NewGuid().ToString())
            .Options);

    private static async Task SeedAsync(PraxovaDbContext db)
    {
        await new TicketCategorySeeder(db, NullLogger<TicketCategorySeeder>.Instance).SeedAsync();
        await new ExampleSetSeeder(db, NullLogger<ExampleSetSeeder>.Instance).SeedAsync();
    }

    [Fact]
    public async Task FreshSeed_GroupExamplesCarryADirection_AndDispatcherTeachesWrite()
    {
        await using var db = CreateContext();
        await SeedAsync(db);

        var dispatch = await db.Examples.Include(e => e.ExampleSet)
            .Where(e => e.ExampleSet!.Name == "it-dispatch-classification").ToListAsync();
        Assert.Equal("add", dispatch.Single(e => e.Name == "group-membership-add").ExpectedGroupAction);
        Assert.Equal("remove", dispatch.Single(e => e.Name == "group-membership-urgent-removal").ExpectedGroupAction);
        Assert.Equal("write", dispatch.Single(e => e.Name == "file-permissions-write").ExpectedPermissionLevel);

        var groupSet = await db.Examples.Include(e => e.ExampleSet)
            .Where(e => e.ExampleSet!.Name == "group-access-examples").ToListAsync();
        Assert.All(groupSet, e => Assert.Contains(e.ExpectedGroupAction, new[] { "add", "remove" }));
    }

    [Fact]
    public async Task ExistingDatabase_BackfillsDirection_WithoutOverwritingOperatorValues()
    {
        await using var db = CreateContext();
        await SeedAsync(db);

        // Simulate a database seeded before ExpectedGroupAction existed, plus one operator edit
        var examples = await db.Examples.ToListAsync();
        foreach (var e in examples) e.ExpectedGroupAction = null;
        examples.Single(e => e.Name == "remove-single-group").ExpectedGroupAction = "add";
        var write = examples.Single(e => e.Name == "file-permissions-write");
        db.Examples.Remove(write);
        await db.SaveChangesAsync();

        await new ExampleSetSeeder(db, NullLogger<ExampleSetSeeder>.Instance).SeedAsync();
        db.ChangeTracker.Clear();

        var after = await db.Examples.ToListAsync();
        Assert.Equal("remove", after.Single(e => e.Name == "group-membership-urgent-removal").ExpectedGroupAction);
        Assert.Equal("add", after.Single(e => e.Name == "remove-single-group").ExpectedGroupAction); // kept
        Assert.Single(after, e => e.Name == "file-permissions-write");
        Assert.Null(after.Single(e => e.Name == "password-reset-standard").ExpectedGroupAction);
    }
}
