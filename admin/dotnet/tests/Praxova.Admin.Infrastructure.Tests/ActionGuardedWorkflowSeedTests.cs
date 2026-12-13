using System.Text.Json;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Logging.Abstractions;
using Praxova.Admin.Core.Entities;
using Praxova.Admin.Core.Enums;
using Praxova.Admin.Infrastructure.Data;
using Praxova.Admin.Infrastructure.Data.Seeding;
using Xunit;

namespace Praxova.Admin.Infrastructure.Tests;

/// <summary>
/// ADR-021 (TD-020, TD-021): the seeded group-membership and file-permissions sub-workflows route on the
/// classified direction / level, carry an always-human action approval, and existing databases are upgraded.
/// </summary>
public class ActionGuardedWorkflowSeedTests
{
    private static PraxovaDbContext CreateContext() =>
        new(new DbContextOptionsBuilder<PraxovaDbContext>()
            .UseInMemoryDatabase(Guid.NewGuid().ToString())
            .Options);

    private static WorkflowSeeder Seeder(PraxovaDbContext db) => new(db, NullLogger<WorkflowSeeder>.Instance);

    private static async Task<WorkflowDefinition> LoadAsync(PraxovaDbContext db, string name) =>
        await db.WorkflowDefinitions
            .Include(w => w.Steps).ThenInclude(s => s.OutgoingTransitions).ThenInclude(t => t.ToStep)
            .SingleAsync(w => w.Name == name);

    private static JsonElement Config(WorkflowStep step) => JsonDocument.Parse(step.ConfigurationJson!).RootElement;

    private static WorkflowStep StepNamed(WorkflowDefinition w, string name) => w.Steps.Single(s => s.Name == name);

    [Theory]
    [InlineData("group-membership-sub")]
    [InlineData("customer-group-membership-sub")]
    public async Task FreshSeed_GroupMembership_RoutesAddAndRemoveBehindAHumanApproval(string name)
    {
        await using var db = CreateContext();
        await Seeder(db).SeedAsync();
        var wf = await LoadAsync(db, name);

        Assert.Equal("2.0.0", wf.Version);
        Assert.DoesNotContain(wf.Steps, s => s.Name == "execute-group-change");

        var validate = Config(StepNamed(wf, "validate-request"));
        var checks = validate.GetProperty("checks").EnumerateArray().Select(c => c.GetString()).ToList();
        Assert.Contains("not_admin", checks);
        Assert.Contains("allowed_values", checks);
        Assert.Equal(new[] { "add", "remove" },
            validate.GetProperty("allowed_values").GetProperty("group_action").EnumerateArray().Select(v => v.GetString()));

        var approve = StepNamed(wf, "approve-group-change");
        Assert.Equal(StepType.Approval, approve.StepType);
        var approveCfg = Config(approve);
        Assert.False(approveCfg.TryGetProperty("auto_approve_threshold", out _), "group changes must always go to a human");
        var template = approveCfg.GetProperty("description_template").GetString()!;
        Assert.Contains("{{group_action}}", template);
        Assert.Contains("{{affected_user}}", template);
        Assert.Contains("{{target_group}}", template);
        Assert.DoesNotContain("Classified as", template); // seed_tickets.py reads that prefix as the classification approval

        Assert.Equal("ad-group-add", Config(StepNamed(wf, "execute-group-add")).GetProperty("capability").GetString());
        Assert.Equal("ad-group-remove", Config(StepNamed(wf, "execute-group-remove")).GetProperty("capability").GetString());

        // Validate goes only to the approval or to escalation: no execute step is reachable without approval
        var fromValidate = StepNamed(wf, "validate-request").OutgoingTransitions.Select(t => t.ToStep!.Name).OrderBy(n => n);
        Assert.Equal(new[] { "approve-group-change", "escalate" }, fromValidate);

        var fromApprove = approve.OutgoingTransitions.ToDictionary(t => t.Condition!, t => t.ToStep!.Name);
        Assert.Equal("execute-group-add", fromApprove["outcome == 'approved' and group_action == 'add'"]);
        Assert.Equal("execute-group-remove", fromApprove["outcome == 'approved' and group_action == 'remove'"]);
        Assert.Equal("escalate",
            fromApprove["outcome == 'rejected' or outcome == 'approved' and group_action != 'add' and group_action != 'remove'"]);
    }

    [Theory]
    [InlineData("file-permissions-sub")]
    [InlineData("customer-file-permissions-sub")]
    public async Task FreshSeed_FilePermissions_PassesTheClassifiedLevelBehindAHumanApproval(string name)
    {
        await using var db = CreateContext();
        await Seeder(db).SeedAsync();
        var wf = await LoadAsync(db, name);

        Assert.Equal("2.0.0", wf.Version);

        var validate = Config(StepNamed(wf, "validate-request"));
        Assert.Equal(new[] { "read", "write" },
            validate.GetProperty("allowed_values").GetProperty("permission_level").EnumerateArray().Select(v => v.GetString()));

        var execute = Config(StepNamed(wf, "execute-permissions"));
        Assert.False(execute.TryGetProperty("action_params", out _), "no fixed permission level");
        Assert.Equal("permission_level", execute.GetProperty("param_mapping").GetProperty("permission").GetString());

        var approve = StepNamed(wf, "approve-permission-grant");
        var approveCfg = Config(approve);
        Assert.False(approveCfg.TryGetProperty("auto_approve_threshold", out _));
        var template = approveCfg.GetProperty("description_template").GetString()!;
        Assert.Contains("{{permission_level}}", template);
        Assert.Contains("{{target_resource}}", template);
        Assert.Contains("{{affected_user}}", template);

        var fromValidate = StepNamed(wf, "validate-request").OutgoingTransitions.Select(t => t.ToStep!.Name).OrderBy(n => n);
        Assert.Equal(new[] { "approve-permission-grant", "escalate" }, fromValidate);
    }

    [Fact]
    public async Task SeedAndUpgrade_SatisfyTheRelationalSchema()
    {
        // The in-memory provider ignores unique indexes (e.g. StepTransitions (FromStepId, ToStepId, OutputIndex));
        // run the fresh seed and the legacy upgrade against migrated SQLite as the portal does.
        var path = Path.Combine(Path.GetTempPath(), $"praxova-seed-{Guid.NewGuid():N}.db");
        try
        {
            var options = new DbContextOptionsBuilder<PraxovaDbContext>()
                .UseSqlite($"Data Source={path};Pooling=False").Options;
            await using (var db = new PraxovaDbContext(options))
            {
                await db.Database.MigrateAsync();
                await AddLegacyAsync(db, "customer-group-membership-sub", false,
                    WorkflowSeeder.LegacyGroupMembershipSteps, "execute-group-change");
                await Seeder(db).SeedAsync();
            }
            await using (var db = new PraxovaDbContext(options))
            {
                Assert.Equal("2.0.0", (await db.WorkflowDefinitions.SingleAsync(w => w.Name == "group-membership-sub")).Version);
                Assert.Equal("2.0.0", (await db.WorkflowDefinitions.SingleAsync(w => w.Name == "customer-group-membership-sub")).Version);
                Assert.Equal("2.0.0", (await db.WorkflowDefinitions.SingleAsync(w => w.Name == "customer-file-permissions-sub")).Version);
            }
        }
        finally
        {
            Microsoft.Data.Sqlite.SqliteConnection.ClearAllPools();
            File.Delete(path);
        }
    }

    [Fact]
    public async Task FreshSeed_DispatcherStillReferencesTheSubWorkflows()
    {
        await using var db = CreateContext();
        await Seeder(db).SeedAsync();

        var dispatcher = await LoadAsync(db, "customer-it-dispatch");
        var sub = StepNamed(dispatcher, "sub-group-membership");
        var target = Config(sub).GetProperty("workflow_id").GetString();
        var customerSub = await db.WorkflowDefinitions.SingleAsync(w => w.Name == "customer-group-membership-sub");
        Assert.Equal(customerSub.Id.ToString(), target);
    }

    // ---------------------------------------------------------------------------------------------
    // Upgrade of databases seeded with 1.0.0
    // ---------------------------------------------------------------------------------------------

    private static async Task<WorkflowDefinition> AddLegacyAsync(
        PraxovaDbContext db, string name, bool builtIn,
        (string Name, StepType Type, string Config)[] steps, string executeStep)
    {
        var wf = new WorkflowDefinition { Name = name, DisplayName = name, Version = "1.0.0", IsActive = true, IsBuiltIn = builtIn };
        db.WorkflowDefinitions.Add(wf);
        await db.SaveChangesAsync();

        var created = steps.Select((s, i) => new WorkflowStep
        {
            Name = s.Name,
            StepType = s.Type,
            ConfigurationJson = s.Config,
            SortOrder = i + 1,
            WorkflowDefinitionId = wf.Id
        }).ToDictionary(s => s.Name);
        db.WorkflowSteps.AddRange(created.Values);
        await db.SaveChangesAsync();

        (string From, string To, string? Cond)[] transitions =
        {
            ("validate-request", executeStep, "valid == true"),
            ("validate-request", "escalate", "valid == false"),
            (executeStep, "notify-user", "success == true"),
            (executeStep, "escalate", "success == false"),
            ("notify-user", "end-success", null),
            ("escalate", "end-escalated", null),
        };
        db.StepTransitions.AddRange(transitions.Select(t => new StepTransition
        {
            FromStepId = created[t.From].Id,
            ToStepId = created[t.To].Id,
            Condition = t.Cond
        }));

        // Ruleset mappings as the 1.0.0 seed made them, when the rulesets exist
        var security = await db.Rulesets.FirstOrDefaultAsync(r => r.Name == "security-rules");
        var communication = await db.Rulesets.FirstOrDefaultAsync(r => r.Name == "communication-rules");
        foreach (var (step, ruleset) in new[] { ("validate-request", security), (executeStep, security), ("notify-user", communication) })
        {
            if (ruleset != null)
                db.StepRulesetMappings.Add(new StepRulesetMapping { WorkflowStepId = created[step].Id, RulesetId = ruleset.Id, Priority = 100, IsEnabled = true });
        }
        await db.SaveChangesAsync();
        return wf;
    }

    [Fact]
    public async Task ExistingDatabase_CopyWithAnAddedRuleset_IsLeftAlone()
    {
        await using var db = CreateContext();
        var ruleset = new Ruleset { Name = "operator-extra", DisplayName = "Operator extra", Category = "Security" };
        db.Rulesets.Add(ruleset);
        await db.SaveChangesAsync();
        var wf = await AddLegacyAsync(db, "customer-file-permissions-sub", false,
            WorkflowSeeder.LegacyFilePermissionsSteps, "execute-permissions");
        var execute = await db.WorkflowSteps.SingleAsync(s => s.WorkflowDefinitionId == wf.Id && s.Name == "execute-permissions");
        db.StepRulesetMappings.Add(new StepRulesetMapping { WorkflowStepId = execute.Id, RulesetId = ruleset.Id, Priority = 50, IsEnabled = true });
        await db.SaveChangesAsync();

        await Seeder(db).UpgradeLegacySubWorkflowsAsync();
        db.ChangeTracker.Clear();

        Assert.Equal("1.0.0", (await LoadAsync(db, "customer-file-permissions-sub")).Version);
    }

    [Fact]
    public async Task ExistingDatabase_LegacySubWorkflowsAndCustomerCopies_AreUpgradedInPlace()
    {
        await using var db = CreateContext();
        var builtIn = await AddLegacyAsync(db, "group-membership-sub", true,
            WorkflowSeeder.LegacyGroupMembershipSteps, "execute-group-change");
        var customer = await AddLegacyAsync(db, "customer-group-membership-sub", false,
            WorkflowSeeder.LegacyGroupMembershipSteps, "execute-group-change");
        var fileCustomer = await AddLegacyAsync(db, "customer-file-permissions-sub", false,
            WorkflowSeeder.LegacyFilePermissionsSteps, "execute-permissions");

        await Seeder(db).SeedAsync();
        db.ChangeTracker.Clear();

        foreach (var (name, id) in new[] { ("group-membership-sub", builtIn.Id), ("customer-group-membership-sub", customer.Id) })
        {
            var wf = await LoadAsync(db, name);
            Assert.Equal(id, wf.Id); // dispatcher SubWorkflow references stay valid
            Assert.Equal("2.0.0", wf.Version);
            Assert.Contains(wf.Steps, s => s.Name == "approve-group-change");
            Assert.Contains(wf.Steps, s => s.Name == "execute-group-remove");
            Assert.DoesNotContain(wf.Steps, s => s.Name == "execute-group-change");
        }

        var file = await LoadAsync(db, "customer-file-permissions-sub");
        Assert.Equal(fileCustomer.Id, file.Id);
        Assert.Equal("2.0.0", file.Version);
        Assert.Equal("permission_level",
            Config(StepNamed(file, "execute-permissions")).GetProperty("param_mapping").GetProperty("permission").GetString());

        // No orphaned legacy steps or transitions
        Assert.Equal(0, await db.WorkflowSteps.CountAsync(s => s.Name == "execute-group-change"));
        var stepIds = await db.WorkflowSteps.Select(s => s.Id).ToListAsync();
        Assert.All(await db.StepTransitions.ToListAsync(), t =>
        {
            Assert.Contains(t.FromStepId, stepIds);
            Assert.Contains(t.ToStepId, stepIds);
        });
    }

    [Fact]
    public async Task ExistingDatabase_EditedCustomerCopy_IsLeftAlone()
    {
        await using var db = CreateContext();
        var legacy = WorkflowSeeder.LegacyGroupMembershipSteps
            .Select(s => s.Name == "validate-request"
                ? (s.Name, s.Type, """{"checks": ["user_exists", "group_exists"]}""")
                : s)
            .ToArray();
        await AddLegacyAsync(db, "customer-group-membership-sub", false, legacy, "execute-group-change");

        await Seeder(db).UpgradeLegacySubWorkflowsAsync();
        db.ChangeTracker.Clear();

        var wf = await LoadAsync(db, "customer-group-membership-sub");
        Assert.Equal("1.0.0", wf.Version);
        Assert.Contains(wf.Steps, s => s.Name == "execute-group-change");
    }

    [Fact]
    public async Task Upgrade_IsIdempotent()
    {
        await using var db = CreateContext();
        await AddLegacyAsync(db, "group-membership-sub", true,
            WorkflowSeeder.LegacyGroupMembershipSteps, "execute-group-change");

        await Seeder(db).SeedAsync();
        var stepsAfterFirst = await db.WorkflowSteps.CountAsync();
        await Seeder(db).SeedAsync();

        Assert.Equal(stepsAfterFirst, await db.WorkflowSteps.CountAsync());
    }

    [Fact]
    public async Task LegacyFingerprint_IgnoresJsonFormatting()
    {
        await using var db = CreateContext();
        var reformatted = WorkflowSeeder.LegacyFilePermissionsSteps
            .Select(s => (s.Name, s.Type, JsonSerializer.Serialize(JsonDocument.Parse(s.Config).RootElement)))
            .ToArray();
        await AddLegacyAsync(db, "file-permissions-sub", true, reformatted, "execute-permissions");

        await Seeder(db).UpgradeLegacySubWorkflowsAsync();
        db.ChangeTracker.Clear();

        Assert.Equal("2.0.0", (await LoadAsync(db, "file-permissions-sub")).Version);
    }
}
