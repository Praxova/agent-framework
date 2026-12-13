using System.Text.RegularExpressions;
using Praxova.ToolServer.Configuration;

namespace Praxova.ToolServer.Services;

/// <summary>
/// What the directory says about a resolved user or group, as far as protection is concerned (ADR-021).
/// </summary>
public sealed record DirectoryPrincipalFacts
{
    /// <summary>The resolved sAMAccountName.</summary>
    public required string SamAccountName { get; init; }

    /// <summary>The resolved distinguished name.</summary>
    public string? DistinguishedName { get; init; }

    /// <summary>The principal's own SID (S-1-5-...).</summary>
    public string? Sid { get; init; }

    /// <summary>True when adminCount is 1 (AdminSDHolder-protected now or in the past).</summary>
    public bool AdminCount { get; init; }

    /// <summary>True when the account has at least one servicePrincipalName.</summary>
    public bool HasServicePrincipalName { get; init; }

    /// <summary>True for (group) managed service accounts.</summary>
    public bool IsManagedServiceAccount { get; init; }

    /// <summary>SIDs of every group the principal is a transitive member of (tokenGroups).</summary>
    public IReadOnlyCollection<string> GroupSids { get; init; } = Array.Empty<string>();

    /// <summary>
    /// False when any fact could not be read. Incomplete facts are treated as protected (fail closed).
    /// </summary>
    public bool FactsComplete { get; init; } = true;
}

/// <summary>
/// Decides whether a principal may be modified by the tool server (ADR-021, TD-022).
/// Pure logic: the directory reads happen in <see cref="ActiveDirectoryService"/>.
/// Every method returns a refusal reason, or null when the principal may be modified.
/// Reasons name the rule that matched, never the directory facts themselves.
/// </summary>
public sealed class ProtectedPrincipalPolicy
{
    /// <summary>Built-in groups (S-1-5-32-RID) whose members are privileged.</summary>
    private static readonly HashSet<string> BuiltinPrivilegedSids = new(StringComparer.OrdinalIgnoreCase)
    {
        "S-1-5-32-544", // Administrators
        "S-1-5-32-548", // Account Operators
        "S-1-5-32-549", // Server Operators
        "S-1-5-32-550", // Print Operators
        "S-1-5-32-551", // Backup Operators
        "S-1-5-32-552", // Replicator
        "S-1-5-32-557", // Incoming Forest Trust Builders
        "S-1-5-32-578", // Hyper-V Administrators
        "S-1-5-32-580", // Remote Management Users
    };

    /// <summary>Domain-relative RIDs of privileged accounts and groups (S-1-5-21-...-RID).</summary>
    private static readonly HashSet<string> DomainPrivilegedRids = new(StringComparer.Ordinal)
    {
        "498", // Enterprise Read-only Domain Controllers
        "500", // Administrator
        "502", // krbtgt
        "512", // Domain Admins
        "516", // Domain Controllers
        "517", // Cert Publishers
        "518", // Schema Admins
        "519", // Enterprise Admins
        "520", // Group Policy Creator Owners
        "521", // Read-only Domain Controllers
        "526", // Key Admins
        "527", // Enterprise Key Admins
    };

    private readonly string[] _protectedAccounts;
    private readonly Regex[] _protectedAccountPatterns;
    private readonly string[] _protectedGroups;
    private readonly IReadOnlyList<string[]> _protectedOus;
    private readonly IReadOnlyList<string[]> _allowedUserOus;

    public ProtectedPrincipalPolicy(ToolServerSettings settings)
    {
        ArgumentNullException.ThrowIfNull(settings);
        _protectedAccounts = settings.ProtectedAccounts ?? Array.Empty<string>();
        _protectedAccountPatterns = (settings.ProtectedAccountPatterns ?? Array.Empty<string>())
            .Where(p => !string.IsNullOrWhiteSpace(p))
            .Select(GlobToRegex)
            .ToArray();
        _protectedGroups = settings.ProtectedGroups ?? Array.Empty<string>();
        _protectedOus = (settings.ProtectedOus ?? Array.Empty<string>())
            .Where(o => !string.IsNullOrWhiteSpace(o)).Select(SplitDn).ToList();
        _allowedUserOus = (settings.AllowedUserOus ?? Array.Empty<string>())
            .Where(o => !string.IsNullOrWhiteSpace(o)).Select(SplitDn).ToList();
    }

    /// <summary>
    /// Name-only check, run on the requested identifier before any directory call
    /// and again on the resolved sAMAccountName.
    /// </summary>
    public string? CheckAccountName(string name)
    {
        if (string.IsNullOrWhiteSpace(name))
            return "no account name was given";

        var candidate = StripDomain(name.Trim());
        if (_protectedAccounts.Contains(candidate, StringComparer.OrdinalIgnoreCase))
            return "it is listed in ProtectedAccounts";
        if (_protectedAccountPatterns.Any(r => r.IsMatch(candidate)))
            return "its name matches ProtectedAccountPatterns";
        return null;
    }

    /// <summary>Name-only check for a requested group.</summary>
    public string? CheckGroupName(string name)
    {
        if (string.IsNullOrWhiteSpace(name))
            return "no group name was given";
        return _protectedGroups.Contains(StripDomain(name.Trim()), StringComparer.OrdinalIgnoreCase)
            ? "it is listed in ProtectedGroups"
            : null;
    }

    /// <summary>
    /// Full check of a resolved user.
    /// </summary>
    /// <param name="facts">Facts read from the directory for the resolved user.</param>
    /// <param name="protectedGroupSids">SIDs of the groups named in ProtectedGroups, as resolved in the directory.</param>
    public string? CheckUser(DirectoryPrincipalFacts facts, IReadOnlyCollection<string> protectedGroupSids)
    {
        ArgumentNullException.ThrowIfNull(facts);
        ArgumentNullException.ThrowIfNull(protectedGroupSids);

        if (!facts.FactsComplete)
            return "its directory attributes could not be read (fail closed)";

        var byName = CheckAccountName(facts.SamAccountName);
        if (byName != null)
            return byName;

        if (facts.Sid != null && IsPrivilegedSid(facts.Sid))
            return "it is a built-in privileged account";
        if (facts.AdminCount)
            return "adminCount is set (AdminSDHolder-protected)";
        if (facts.HasServicePrincipalName)
            return "it has a servicePrincipalName (service account)";
        if (facts.IsManagedServiceAccount)
            return "it is a managed service account";

        foreach (var sid in facts.GroupSids)
        {
            if (IsPrivilegedSid(sid))
                return "it is a member of a built-in privileged group";
            if (protectedGroupSids.Contains(sid, StringComparer.OrdinalIgnoreCase))
                return "it is a member of a group listed in ProtectedGroups";
        }

        if (string.IsNullOrWhiteSpace(facts.DistinguishedName))
            return "its distinguished name could not be read (fail closed)";

        var parent = SplitDn(facts.DistinguishedName).Skip(1).ToArray();
        if (_protectedOus.Any(ou => IsUnder(parent, ou)))
            return "it is in an OU listed in ProtectedOus";
        if (_allowedUserOus.Count > 0 && !_allowedUserOus.Any(ou => IsUnder(parent, ou)))
            return "it is outside every OU listed in AllowedUserOus";

        return null;
    }

    /// <summary>
    /// Full check of a resolved group (the target of an add or remove).
    /// </summary>
    public string? CheckGroup(DirectoryPrincipalFacts facts)
    {
        ArgumentNullException.ThrowIfNull(facts);

        if (!facts.FactsComplete)
            return "its directory attributes could not be read (fail closed)";

        var byName = CheckGroupName(facts.SamAccountName);
        if (byName != null)
            return byName;
        if (facts.Sid != null && IsPrivilegedSid(facts.Sid))
            return "it is a built-in privileged group";
        if (facts.AdminCount)
            return "adminCount is set (AdminSDHolder-protected)";
        if (facts.GroupSids.Any(IsPrivilegedSid))
            return "it is nested in a built-in privileged group";
        return null;
    }

    /// <summary>True for built-in privileged groups and domain-relative privileged RIDs.</summary>
    public static bool IsPrivilegedSid(string sid)
    {
        if (string.IsNullOrWhiteSpace(sid))
            return false;
        if (BuiltinPrivilegedSids.Contains(sid))
            return true;
        if (!sid.StartsWith("S-1-5-21-", StringComparison.OrdinalIgnoreCase))
            return false;
        var rid = sid[(sid.LastIndexOf('-') + 1)..];
        return DomainPrivilegedRids.Contains(rid);
    }

    /// <summary>
    /// True when <paramref name="parentComponents"/> (the DN without its own RDN) lies under <paramref name="ou"/>.
    /// A one-component entry such as "OU=ServiceAccounts" matches that component anywhere in the path;
    /// a longer entry must be a suffix of the path (a full DN).
    /// </summary>
    private static bool IsUnder(string[] parentComponents, string[] ou)
    {
        if (ou.Length == 0)
            return false;
        if (ou.Length == 1)
            return parentComponents.Contains(ou[0], StringComparer.OrdinalIgnoreCase);
        if (parentComponents.Length < ou.Length)
            return false;
        var offset = parentComponents.Length - ou.Length;
        for (var i = 0; i < ou.Length; i++)
        {
            if (!string.Equals(parentComponents[offset + i], ou[i], StringComparison.OrdinalIgnoreCase))
                return false;
        }
        return true;
    }

    /// <summary>Split a DN into normalised RDN components, honouring backslash escapes.</summary>
    public static string[] SplitDn(string dn)
    {
        var parts = new List<string>();
        var current = new System.Text.StringBuilder();
        for (var i = 0; i < dn.Length; i++)
        {
            var c = dn[i];
            if (c == '\\' && i + 1 < dn.Length)
            {
                current.Append(c).Append(dn[++i]);
                continue;
            }
            if (c == ',')
            {
                parts.Add(NormaliseRdn(current.ToString()));
                current.Clear();
                continue;
            }
            current.Append(c);
        }
        if (current.Length > 0)
            parts.Add(NormaliseRdn(current.ToString()));
        return parts.Where(p => p.Length > 0).ToArray();
    }

    private static string NormaliseRdn(string rdn)
    {
        var eq = rdn.IndexOf('=');
        if (eq < 0)
            return rdn.Trim();
        return $"{rdn[..eq].Trim().ToUpperInvariant()}={rdn[(eq + 1)..].Trim()}";
    }

    private static string StripDomain(string name)
    {
        var slash = name.LastIndexOf('\\');
        if (slash >= 0)
            name = name[(slash + 1)..];
        var at = name.IndexOf('@');
        return at > 0 ? name[..at] : name;
    }

    private static Regex GlobToRegex(string glob)
    {
        var pattern = "^" + Regex.Escape(glob.Trim()).Replace("\\*", ".*").Replace("\\?", ".") + "$";
        return new Regex(pattern, RegexOptions.IgnoreCase | RegexOptions.CultureInvariant, TimeSpan.FromMilliseconds(100));
    }
}
