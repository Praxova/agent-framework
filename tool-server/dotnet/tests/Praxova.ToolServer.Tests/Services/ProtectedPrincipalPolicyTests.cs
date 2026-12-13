using Praxova.ToolServer.Configuration;
using Praxova.ToolServer.Services;
using Xunit;

namespace Praxova.ToolServer.Tests.Services;

/// <summary>
/// Tests for the protected-principal policy (ADR-021, TD-022). The policy is pure, so these run on Linux;
/// the directory reads that produce the facts run only against AD on Windows.
/// </summary>
public class ProtectedPrincipalPolicyTests
{
    private const string DomainSid = "S-1-5-21-1111111111-2222222222-3333333333";
    private const string UsersOu = "OU=Users,OU=PraxovaTest,DC=example,DC=test";

    private static readonly string[] NoGroups = Array.Empty<string>();

    private static ToolServerSettings DefaultSettings() => new()
    {
        ProtectedAccounts = new[] { "Administrator", "krbtgt" },
        ProtectedAccountPatterns = new[] { "admin*", "*admin", "adm-*", "adm_*", "adm.*", "svc-*", "svc_*", "sa-*", "sa_*", "krbtgt*", "*$" },
        ProtectedGroups = new[] { "Domain Admins", "Enterprise Admins", "Schema Admins", "Administrators" },
        ProtectedOus = new[] { "OU=ServiceAccounts", "OU=Domain Controllers" },
    };

    private static DirectoryPrincipalFacts User(string sam, string? dn = null, Action<FactsBuilder>? tweak = null)
    {
        var b = new FactsBuilder
        {
            Sam = sam,
            Dn = dn ?? $"CN={sam},{UsersOu}",
            Sid = $"{DomainSid}-1105",
            GroupSids = new List<string> { $"{DomainSid}-513" }, // Domain Users
        };
        tweak?.Invoke(b);
        return b.Build();
    }

    private sealed class FactsBuilder
    {
        public string Sam = "";
        public string? Dn;
        public string? Sid;
        public bool AdminCount;
        public bool Spn;
        public bool Msa;
        public bool Complete = true;
        public List<string> GroupSids = new();

        public DirectoryPrincipalFacts Build() => new()
        {
            SamAccountName = Sam,
            DistinguishedName = Dn,
            Sid = Sid,
            AdminCount = AdminCount,
            HasServicePrincipalName = Spn,
            IsManagedServiceAccount = Msa,
            GroupSids = GroupSids,
            FactsComplete = Complete,
        };
    }

    [Fact]
    public void OrdinaryUser_IsModifiable()
    {
        var policy = new ProtectedPrincipalPolicy(DefaultSettings());
        Assert.Null(policy.CheckUser(User("amorgan"), NoGroups));
    }

    [Theory]
    [InlineData("svc-praxova")]
    [InlineData("svc-praxova-agent")]
    [InlineData("SVC-PraxSeed")]
    [InlineData("svc_backup")]
    [InlineData("sa-sql")]
    [InlineData("WS01$")]
    [InlineData("Administrator")]
    [InlineData("KRBTGT")]
    [InlineData("admin.jdoe")]
    [InlineData("jdoe-admin")]
    [InlineData("sysadmin")]
    [InlineData("adm.jdoe")]
    public void ServiceAndBuiltinNames_AreProtected(string sam)
    {
        var policy = new ProtectedPrincipalPolicy(DefaultSettings());
        Assert.NotNull(policy.CheckAccountName(sam));
        Assert.NotNull(policy.CheckUser(User(sam), NoGroups));
    }

    [Theory]
    [InlineData("badminton")]      // substring "admin" must not block an ordinary user
    [InlineData("csvc-reports")]   // "svc-" in the middle is not a service-account prefix
    [InlineData("salesperson")]    // "sa" prefix without a separator
    public void NamesThatOnlyContainAPattern_AreNotProtectedByName(string sam)
    {
        var policy = new ProtectedPrincipalPolicy(DefaultSettings());
        Assert.Null(policy.CheckAccountName(sam));
        Assert.Null(policy.CheckUser(User(sam), NoGroups));
    }

    [Theory]
    [InlineData("EXAMPLE\\Administrator")]
    [InlineData("administrator@example.test")]
    [InlineData("svc-praxova@example.test")]
    public void DomainQualifiedNames_AreCheckedByAccountPart(string requested)
    {
        var policy = new ProtectedPrincipalPolicy(DefaultSettings());
        Assert.NotNull(policy.CheckAccountName(requested));
    }

    [Fact]
    public void ResolvedAccount_IsCheckedEvenWhenRequestedNameLooksHarmless()
    {
        // e.g. a display-name or partial match that resolves to the built-in Administrator (RID 500)
        var policy = new ProtectedPrincipalPolicy(DefaultSettings());
        var facts = User("itadmin2", tweak: b => b.Sid = $"{DomainSid}-500");
        Assert.NotNull(policy.CheckUser(facts, NoGroups));
    }

    [Fact]
    public void AdminCount_IsProtected()
    {
        var policy = new ProtectedPrincipalPolicy(DefaultSettings());
        Assert.Contains("adminCount", policy.CheckUser(User("jdoe", tweak: b => b.AdminCount = true), NoGroups));
    }

    [Fact]
    public void ServicePrincipalName_IsProtected()
    {
        var policy = new ProtectedPrincipalPolicy(DefaultSettings());
        Assert.Contains("servicePrincipalName", policy.CheckUser(User("reporting", tweak: b => b.Spn = true), NoGroups));
    }

    [Fact]
    public void ManagedServiceAccount_IsProtected()
    {
        var policy = new ProtectedPrincipalPolicy(DefaultSettings());
        Assert.NotNull(policy.CheckUser(User("gmsa-web", tweak: b => b.Msa = true), NoGroups));
    }

    [Theory]
    [InlineData("-512")]        // Domain Admins
    [InlineData("-519")]        // Enterprise Admins
    [InlineData("-518")]        // Schema Admins
    [InlineData("-520")]        // Group Policy Creator Owners
    public void TransitiveMemberOfPrivilegedDomainGroup_IsProtected(string rid)
    {
        var policy = new ProtectedPrincipalPolicy(DefaultSettings());
        var facts = User("jdoe", tweak: b => b.GroupSids.Add(DomainSid + rid));
        Assert.NotNull(policy.CheckUser(facts, NoGroups));
    }

    [Theory]
    [InlineData("S-1-5-32-544")] // Administrators
    [InlineData("S-1-5-32-548")] // Account Operators
    [InlineData("S-1-5-32-551")] // Backup Operators
    [InlineData("S-1-5-32-578")] // Hyper-V Administrators
    public void MemberOfPrivilegedBuiltinGroup_IsProtected(string sid)
    {
        var policy = new ProtectedPrincipalPolicy(DefaultSettings());
        Assert.NotNull(policy.CheckUser(User("jdoe", tweak: b => b.GroupSids.Add(sid)), NoGroups));
    }

    [Fact]
    public void MemberOfConfiguredProtectedGroup_IsProtected()
    {
        var policy = new ProtectedPrincipalPolicy(DefaultSettings());
        var customSid = $"{DomainSid}-4242";
        var facts = User("jdoe", tweak: b => b.GroupSids.Add(customSid));
        Assert.Null(policy.CheckUser(facts, NoGroups));
        Assert.Contains("ProtectedGroups", policy.CheckUser(facts, new[] { customSid }));
    }

    [Fact]
    public void UserInServiceAccountsOu_IsProtected()
    {
        // svc-praxova-agent's real location in the lab; a renamed account in that OU must still be refused
        var policy = new ProtectedPrincipalPolicy(DefaultSettings());
        var facts = User("praxova-agent", dn: "CN=praxova-agent,OU=ServiceAccounts,OU=PraxovaTest,DC=example,DC=test");
        Assert.Contains("ProtectedOus", policy.CheckUser(facts, NoGroups));
    }

    [Fact]
    public void ProtectedOu_FullDn_MatchesOnlyThatSubtree()
    {
        var settings = DefaultSettings();
        settings.ProtectedOus = new[] { "OU=Privileged,OU=PraxovaTest,DC=example,DC=test" };
        var policy = new ProtectedPrincipalPolicy(settings);

        Assert.NotNull(policy.CheckUser(
            User("jdoe", dn: "CN=jdoe,OU=Tier0,OU=Privileged,OU=PraxovaTest,DC=example,DC=test"), NoGroups));
        Assert.Null(policy.CheckUser(
            User("jdoe", dn: "CN=jdoe,OU=Privileged,OU=Other,DC=example,DC=test"), NoGroups));
    }

    [Fact]
    public void ProtectedOu_DoesNotMatchTheUsersOwnCn()
    {
        var settings = DefaultSettings();
        settings.ProtectedOus = new[] { "CN=ServiceAccounts" };
        var policy = new ProtectedPrincipalPolicy(settings);
        Assert.Null(policy.CheckUser(User("ServiceAccounts", dn: $"CN=ServiceAccounts,{UsersOu}"), NoGroups));
    }

    [Fact]
    public void AllowedUserOus_WhenSet_RefusesUsersOutsideThem()
    {
        var settings = DefaultSettings();
        settings.AllowedUserOus = new[] { "OU=Users,OU=PraxovaTest,DC=example,DC=test" };
        var policy = new ProtectedPrincipalPolicy(settings);

        Assert.Null(policy.CheckUser(User("amorgan"), NoGroups));
        Assert.Contains("AllowedUserOus", policy.CheckUser(
            User("amorgan", dn: "CN=amorgan,CN=Users,DC=example,DC=test"), NoGroups));
    }

    [Fact]
    public void DnWithEscapedComma_IsSplitCorrectly()
    {
        var policy = new ProtectedPrincipalPolicy(DefaultSettings());
        var facts = User("mkim", dn: "CN=Kim\\, Morgan,OU=ServiceAccounts,DC=example,DC=test");
        Assert.NotNull(policy.CheckUser(facts, NoGroups));
        Assert.Equal(4, ProtectedPrincipalPolicy.SplitDn("CN=Kim\\, Morgan,OU=X,DC=example,DC=test").Length);
    }

    [Fact]
    public void IncompleteFacts_FailClosed()
    {
        var policy = new ProtectedPrincipalPolicy(DefaultSettings());
        Assert.Contains("fail closed", policy.CheckUser(User("amorgan", tweak: b => b.Complete = false), NoGroups));
        Assert.Contains("fail closed", policy.CheckUser(User("amorgan", tweak: b => b.Dn = null), NoGroups));
    }

    [Fact]
    public void Group_ByNameSidOrAdminCount_IsProtected()
    {
        var policy = new ProtectedPrincipalPolicy(DefaultSettings());
        var ordinary = new DirectoryPrincipalFacts { SamAccountName = "PraxovaSeed-VPN-Users", Sid = $"{DomainSid}-3001" };
        Assert.Null(policy.CheckGroup(ordinary));

        Assert.NotNull(policy.CheckGroup(ordinary with { SamAccountName = "domain admins" }));
        Assert.NotNull(policy.CheckGroup(ordinary with { Sid = $"{DomainSid}-512" }));          // renamed Domain Admins
        Assert.NotNull(policy.CheckGroup(ordinary with { Sid = "S-1-5-32-548" }));               // Account Operators
        Assert.NotNull(policy.CheckGroup(ordinary with { AdminCount = true }));                   // nested in a protected group
        Assert.NotNull(policy.CheckGroup(ordinary with { GroupSids = new[] { $"{DomainSid}-519" } }));
        Assert.NotNull(policy.CheckGroup(ordinary with { FactsComplete = false }));
    }

    [Theory]
    [InlineData("S-1-5-21-1-2-3-512", true)]
    [InlineData("S-1-5-21-1-2-3-498", true)]
    [InlineData("S-1-5-21-1-2-3-1512", false)]
    [InlineData("S-1-5-32-544", true)]
    [InlineData("S-1-5-32-545", false)] // Users
    [InlineData("S-1-1-0", false)]      // Everyone
    [InlineData("", false)]
    public void IsPrivilegedSid(string sid, bool expected)
    {
        Assert.Equal(expected, ProtectedPrincipalPolicy.IsPrivilegedSid(sid));
    }
}
