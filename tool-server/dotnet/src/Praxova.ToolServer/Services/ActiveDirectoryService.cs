using System.DirectoryServices;
using System.DirectoryServices.AccountManagement;
using System.Security.Principal;
using Praxova.ToolServer.Configuration;
using Praxova.ToolServer.Exceptions;
using Praxova.ToolServer.Models.Responses;
using Microsoft.Extensions.Options;

namespace Praxova.ToolServer.Services;

/// <summary>
/// Active Directory service implementation using System.DirectoryServices.AccountManagement.
/// </summary>
public class ActiveDirectoryService : IActiveDirectoryService
{
    private readonly ToolServerSettings _settings;
    private readonly ILogger<ActiveDirectoryService> _logger;
    private readonly IPortalCredentialService? _portalCredentialService;
    private readonly ProtectedPrincipalPolicy _policy;
    private bool _loggedCredentialSource;

    public ActiveDirectoryService(
        IOptions<ToolServerSettings> settings,
        ILogger<ActiveDirectoryService> logger,
        IPortalCredentialService? portalCredentialService = null)
    {
        ArgumentNullException.ThrowIfNull(settings);
        ArgumentNullException.ThrowIfNull(logger);
        _settings = settings.Value;
        _logger = logger;
        _portalCredentialService = portalCredentialService;
        _policy = new ProtectedPrincipalPolicy(_settings);
    }

    /// <inheritdoc />
    public async Task<PasswordResetResponse> ResetPasswordAsync(string username, string newPassword)
    {
        return await Task.Run(async () =>
        {
            _logger.LogInformation("Attempting password reset for user: {Username}", username);

            // Name check before any directory call; the resolved account is checked again below (ADR-021)
            EnsureAccountNameNotProtected(username);

            try
            {
                using var context = await CreatePrincipalContextAsync();
                using var user = FindUserByMultipleStrategies(context, username);

                if (user == null)
                {
                    _logger.LogWarning("User not found: {Username}", username);
                    throw new UserNotFoundException($"User '{username}' not found in Active Directory");
                }

                EnsureUserModifiable(context, user, username);

                var userDn = user.DistinguishedName;

                // Resolve credentials using the same priority order as CreatePrincipalContextAsync:
                // 1) Portal secrets store  2) Local config  3) Process identity
                string? adUsername = null;
                string? adPassword = null;

                if (_portalCredentialService != null)
                {
                    var portalCreds = await _portalCredentialService.FetchAdCredentialsAsync();
                    if (portalCreds.HasValue)
                    {
                        adUsername = portalCreds.Value.Username;
                        adPassword = portalCreds.Value.Password;
                    }
                }

                if (string.IsNullOrEmpty(adUsername) && !string.IsNullOrEmpty(_settings.ServiceAccountUsername))
                {
                    adUsername = _settings.ServiceAccountUsername;
                    adPassword = _settings.ServiceAccountPassword;
                }

                // Use DirectoryEntry.Invoke("SetPassword") when explicit credentials
                // are available — UserPrincipal.SetPassword() fails via COM interop
                // even with working LDAPS and delegated service accounts.
                if (!string.IsNullOrEmpty(adUsername) && !string.IsNullOrEmpty(adPassword))
                {
                    var ldapPath = $"LDAP://{_settings.DomainName}/{userDn}";
                    _logger.LogDebug("Resetting password via DirectoryEntry for {Username} at {Path}",
                        username, ldapPath);

                    using var entry = new DirectoryEntry(ldapPath, adUsername, adPassword);
                    entry.Invoke("SetPassword", new object[] { newPassword });
                    // No CommitChanges here — SetPassword is an immediate ADSI method call

                    // Expire password so user must change on next login
                    entry.Properties["pwdLastSet"].Value = 0;
                    entry.CommitChanges();
                }
                else
                {
                    // Fallback: gMSA / process-identity path
                    _logger.LogDebug("Resetting password via UserPrincipal for {Username}", username);
                    user.SetPassword(newPassword);
                    user.ExpirePasswordNow();
                    user.Save();
                }

                _logger.LogInformation("Password reset successful for user: {Username}", username);

                return new PasswordResetResponse(
                    Success: true,
                    Message: $"Password reset successfully for {username}",
                    Username: username,
                    UserDn: userDn
                );
            }
            catch (Exception ex) when (ex is not UserNotFoundException && ex is not PermissionDeniedException)
            {
                _logger.LogError(ex, "Error resetting password for user: {Username}", username);
                throw new AdOperationException($"Failed to reset password: {ex.Message}", ex);
            }
        });
    }

    /// <inheritdoc />
    public async Task<GroupMembershipResponse> AddUserToGroupAsync(string username, string groupName)
    {
        return await Task.Run(async () =>
        {
            _logger.LogInformation("Adding user {Username} to group {GroupName}", username, groupName);

            // Name checks before any directory call; the resolved objects are checked again below (ADR-021)
            EnsureGroupNameNotProtected(groupName);
            EnsureAccountNameNotProtected(username);

            try
            {
                using var context = await CreatePrincipalContextAsync();
                using var user = FindUserByMultipleStrategies(context, username);

                if (user == null)
                {
                    _logger.LogWarning("User not found: {Username}", username);
                    throw new UserNotFoundException($"User '{username}' not found in Active Directory");
                }

                using var group = GroupPrincipal.FindByIdentity(context, IdentityType.SamAccountName, groupName);

                if (group == null)
                {
                    _logger.LogWarning("Group not found: {GroupName}", groupName);
                    throw new GroupNotFoundException($"Group '{groupName}' not found in Active Directory");
                }

                EnsureUserModifiable(context, user, username);
                EnsureGroupModifiable(group, groupName);

                // Check if user is already a member
                if (group.Members.Contains(user))
                {
                    _logger.LogInformation("User {Username} is already a member of group {GroupName}", username, groupName);
                    return new GroupMembershipResponse(
                        Success: true,
                        Message: $"User {username} is already a member of {groupName}",
                        Username: username,
                        GroupName: groupName,
                        TicketNumber: ""
                    );
                }

                // Add user to group
                group.Members.Add(user);
                group.Save();

                _logger.LogInformation("Successfully added user {Username} to group {GroupName}", username, groupName);

                return new GroupMembershipResponse(
                    Success: true,
                    Message: $"User {username} added to {groupName}",
                    Username: username,
                    GroupName: groupName,
                    TicketNumber: ""
                );
            }
            catch (Exception ex) when (ex is not UserNotFoundException && ex is not GroupNotFoundException && ex is not PermissionDeniedException)
            {
                _logger.LogError(ex, "Error adding user {Username} to group {GroupName}", username, groupName);
                throw new AdOperationException($"Failed to add user to group: {ex.Message}", ex);
            }
        });
    }

    /// <inheritdoc />
    public async Task<GroupMembershipResponse> RemoveUserFromGroupAsync(string username, string groupName)
    {
        return await Task.Run(async () =>
        {
            _logger.LogInformation("Removing user {Username} from group {GroupName}", username, groupName);

            // Name checks before any directory call; the resolved objects are checked again below (ADR-021)
            EnsureGroupNameNotProtected(groupName);
            EnsureAccountNameNotProtected(username);

            try
            {
                using var context = await CreatePrincipalContextAsync();
                using var user = FindUserByMultipleStrategies(context, username);

                if (user == null)
                {
                    _logger.LogWarning("User not found: {Username}", username);
                    throw new UserNotFoundException($"User '{username}' not found in Active Directory");
                }

                using var group = GroupPrincipal.FindByIdentity(context, IdentityType.SamAccountName, groupName);

                if (group == null)
                {
                    _logger.LogWarning("Group not found: {GroupName}", groupName);
                    throw new GroupNotFoundException($"Group '{groupName}' not found in Active Directory");
                }

                EnsureUserModifiable(context, user, username);
                EnsureGroupModifiable(group, groupName);

                // Check if user is a member
                if (!group.Members.Contains(user))
                {
                    _logger.LogInformation("User {Username} is not a member of group {GroupName}", username, groupName);
                    return new GroupMembershipResponse(
                        Success: true,
                        Message: $"User {username} is not a member of {groupName}",
                        Username: username,
                        GroupName: groupName,
                        TicketNumber: ""
                    );
                }

                // Remove user from group
                group.Members.Remove(user);
                group.Save();

                _logger.LogInformation("Successfully removed user {Username} from group {GroupName}", username, groupName);

                return new GroupMembershipResponse(
                    Success: true,
                    Message: $"User {username} removed from {groupName}",
                    Username: username,
                    GroupName: groupName,
                    TicketNumber: ""
                );
            }
            catch (Exception ex) when (ex is not UserNotFoundException && ex is not GroupNotFoundException && ex is not PermissionDeniedException)
            {
                _logger.LogError(ex, "Error removing user {Username} from group {GroupName}", username, groupName);
                throw new AdOperationException($"Failed to remove user from group: {ex.Message}", ex);
            }
        });
    }

    /// <inheritdoc />
    public async Task<GroupInfoResponse> GetGroupAsync(string groupName)
    {
        return await Task.Run(async () =>
        {
            _logger.LogInformation("Getting information for group: {GroupName}", groupName);

            try
            {
                using var context = await CreatePrincipalContextAsync();
                using var group = GroupPrincipal.FindByIdentity(context, IdentityType.SamAccountName, groupName);

                if (group == null)
                {
                    _logger.LogWarning("Group not found: {GroupName}", groupName);
                    throw new GroupNotFoundException($"Group '{groupName}' not found in Active Directory");
                }

                // Get member names
                var members = group.Members
                    .Cast<Principal>()
                    .Select(m => m.SamAccountName ?? m.Name)
                    .Where(name => !string.IsNullOrEmpty(name))
                    .ToList();

                return new GroupInfoResponse(
                    Success: true,
                    GroupName: group.SamAccountName ?? groupName,
                    GroupDn: group.DistinguishedName ?? "",
                    Description: group.Description,
                    Members: members!
                );
            }
            catch (Exception ex) when (ex is not GroupNotFoundException)
            {
                _logger.LogError(ex, "Error getting information for group: {GroupName}", groupName);
                throw new AdOperationException($"Failed to get group information: {ex.Message}", ex);
            }
        });
    }

    /// <inheritdoc />
    public async Task<List<string>> GetUserGroupsAsync(string username)
    {
        return await Task.Run(async () =>
        {
            _logger.LogInformation("Getting groups for user: {Username}", username);

            try
            {
                using var context = await CreatePrincipalContextAsync();
                using var user = FindUserByMultipleStrategies(context, username);

                if (user == null)
                {
                    _logger.LogWarning("User not found: {Username}", username);
                    throw new UserNotFoundException($"User '{username}' not found in Active Directory");
                }

                // Get group names
                var groups = user.GetGroups()
                    .Cast<Principal>()
                    .Select(g => g.SamAccountName ?? g.Name)
                    .Where(name => !string.IsNullOrEmpty(name))
                    .ToList();

                return groups!;
            }
            catch (Exception ex) when (ex is not UserNotFoundException)
            {
                _logger.LogError(ex, "Error getting groups for user: {Username}", username);
                throw new AdOperationException($"Failed to get user groups: {ex.Message}", ex);
            }
        });
    }

    /// <inheritdoc />
    public async Task<bool> TestConnectionAsync()
    {
        return await Task.Run(async () =>
        {
            try
            {
                using var context = await CreatePrincipalContextAsync();
                // Try to get the computer name to test connectivity
                _ = context.ConnectedServer;
                _logger.LogInformation("Successfully connected to Active Directory");
                return true;
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Failed to connect to Active Directory");
                return false;
            }
        });
    }

    /// <inheritdoc />
    public async Task<UserSearchResponse> SearchUsersAsync(string query)
    {
        return await Task.Run(async () =>
        {
            _logger.LogInformation("Searching for users with query: {Query}", query);

            try
            {
                using var context = await CreatePrincipalContextAsync();

                var results = new List<UserSearchResult>();

                // Use DirectorySearcher for more flexible LDAP filtering
                using var searcher = new PrincipalSearcher(new UserPrincipal(context));
                var allUsers = searcher.FindAll().OfType<UserPrincipal>();

                // Filter users based on query across multiple fields
                var matchedUsers = allUsers.Where(user =>
                {
                    var samAccountName = user.SamAccountName ?? "";
                    var displayName = user.DisplayName ?? "";
                    var email = user.EmailAddress ?? "";

                    // Get department and title from DirectoryEntry
                    var department = "";
                    var title = "";
                    try
                    {
                        if (user.GetUnderlyingObject() is System.DirectoryServices.DirectoryEntry entry)
                        {
                            department = entry.Properties["department"]?.Value?.ToString() ?? "";
                            title = entry.Properties["title"]?.Value?.ToString() ?? "";
                        }
                    }
                    catch
                    {
                        // Ignore errors accessing directory entry
                    }

                    // Search across all fields (case-insensitive)
                    return samAccountName.Contains(query, StringComparison.OrdinalIgnoreCase) ||
                           displayName.Contains(query, StringComparison.OrdinalIgnoreCase) ||
                           email.Contains(query, StringComparison.OrdinalIgnoreCase) ||
                           department.Contains(query, StringComparison.OrdinalIgnoreCase) ||
                           title.Contains(query, StringComparison.OrdinalIgnoreCase);
                })
                .Take(50) // Limit results to prevent overwhelming responses
                .ToList();

                // Map to UserSearchResult
                foreach (var user in matchedUsers)
                {
                    string? department = null;
                    string? title = null;
                    try
                    {
                        if (user.GetUnderlyingObject() is System.DirectoryServices.DirectoryEntry entry)
                        {
                            department = entry.Properties["department"]?.Value?.ToString();
                            title = entry.Properties["title"]?.Value?.ToString();
                        }
                    }
                    catch
                    {
                        // Ignore errors
                    }

                    results.Add(new UserSearchResult(
                        SamAccountName: user.SamAccountName ?? "",
                        DisplayName: user.DisplayName,
                        Email: user.EmailAddress,
                        Department: department,
                        Title: title,
                        IsEnabled: user.Enabled ?? true
                    ));
                }

                _logger.LogInformation("Found {Count} users matching query: {Query}", results.Count, query);

                return new UserSearchResponse(
                    Success: true,
                    Query: query,
                    Results: results,
                    Count: results.Count
                );
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Error searching for users with query: {Query}", query);
                throw new AdOperationException($"Failed to search users: {ex.Message}", ex);
            }
        });
    }

    /// <inheritdoc />
    public async Task<GroupListResponse> ListGroupsAsync(string? categoryFilter = null)
    {
        return await Task.Run(async () =>
        {
            _logger.LogInformation("Listing groups with category filter: {CategoryFilter}", categoryFilter ?? "none");

            try
            {
                using var context = await CreatePrincipalContextAsync();

                var results = new List<GroupListItem>();

                // Search all groups
                using var searcher = new PrincipalSearcher(new GroupPrincipal(context));
                var allGroups = searcher.FindAll().OfType<GroupPrincipal>();

                foreach (var group in allGroups)
                {
                    var groupName = group.SamAccountName ?? group.Name;
                    if (string.IsNullOrEmpty(groupName))
                        continue;

                    // Extract category from name (prefix before hyphen)
                    string? category = null;
                    var hyphenIndex = groupName.IndexOf('-');
                    if (hyphenIndex > 0)
                    {
                        category = groupName.Substring(0, hyphenIndex);
                    }

                    // Apply category filter if specified
                    if (!string.IsNullOrEmpty(categoryFilter) &&
                        !string.Equals(category, categoryFilter, StringComparison.OrdinalIgnoreCase))
                    {
                        continue;
                    }

                    // Get member count
                    var memberCount = 0;
                    try
                    {
                        memberCount = group.Members.Count;
                    }
                    catch
                    {
                        // Ignore errors getting member count
                    }

                    results.Add(new GroupListItem(
                        Name: groupName,
                        Description: group.Description,
                        Category: category,
                        MemberCount: memberCount
                    ));
                }

                _logger.LogInformation("Found {Count} groups with category filter: {CategoryFilter}", results.Count, categoryFilter ?? "none");

                return new GroupListResponse(
                    Success: true,
                    Groups: results,
                    Count: results.Count,
                    CategoryFilter: categoryFilter
                );
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Error listing groups with category filter: {CategoryFilter}", categoryFilter ?? "none");
                throw new AdOperationException($"Failed to list groups: {ex.Message}", ex);
            }
        });
    }

    /// <inheritdoc />
    public async Task<GroupListResponse> SearchGroupsAsync(string query)
    {
        return await Task.Run(async () =>
        {
            _logger.LogInformation("Searching groups with query: {Query}", query);

            try
            {
                using var context = await CreatePrincipalContextAsync();

                var results = new List<GroupListItem>();

                // Search all groups
                using var searcher = new PrincipalSearcher(new GroupPrincipal(context));
                var allGroups = searcher.FindAll().OfType<GroupPrincipal>();

                foreach (var group in allGroups)
                {
                    var groupName = group.SamAccountName ?? group.Name;
                    if (string.IsNullOrEmpty(groupName))
                        continue;

                    var description = group.Description ?? "";

                    // Search in name OR description (case-insensitive)
                    if (!groupName.Contains(query, StringComparison.OrdinalIgnoreCase) &&
                        !description.Contains(query, StringComparison.OrdinalIgnoreCase))
                    {
                        continue;
                    }

                    // Extract category from name (prefix before hyphen)
                    string? category = null;
                    var hyphenIndex = groupName.IndexOf('-');
                    if (hyphenIndex > 0)
                    {
                        category = groupName.Substring(0, hyphenIndex);
                    }

                    // Get member count
                    var memberCount = 0;
                    try
                    {
                        memberCount = group.Members.Count;
                    }
                    catch
                    {
                        // Ignore errors getting member count
                    }

                    results.Add(new GroupListItem(
                        Name: groupName,
                        Description: group.Description,
                        Category: category,
                        MemberCount: memberCount
                    ));
                }

                _logger.LogInformation("Found {Count} groups matching query: {Query}", results.Count, query);

                return new GroupListResponse(
                    Success: true,
                    Groups: results,
                    Count: results.Count,
                    CategoryFilter: null  // Not a category filter, it's a search
                );
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Error searching groups with query: {Query}", query);
                throw new AdOperationException($"Failed to search groups: {ex.Message}", ex);
            }
        });
    }

    /// <inheritdoc />
    public async Task<UserComputersResponse> GetUserComputersAsync(string username)
    {
        return await Task.Run(async () =>
        {
            _logger.LogInformation("Looking up computers for user: {Username}", username);

            using var context = await CreatePrincipalContextAsync();

            using var user = FindUserByMultipleStrategies(context, username);
            if (user == null)
                throw new UserNotFoundException($"User not found: {username}");

            var userDn = user.DistinguishedName;
            var computers = new List<ComputerInfo>();

            // Search for computers managed by this user
            using var directoryEntry = new DirectoryEntry($"LDAP://{_settings.DomainName}");
            using var searcher = new DirectorySearcher(directoryEntry)
            {
                Filter = $"(&(objectCategory=computer)(managedBy={EscapeLdapFilter(userDn)}))",
                PropertiesToLoad = { "cn", "dNSHostName", "operatingSystem",
                                     "operatingSystemVersion", "lastLogonTimestamp",
                                     "description", "distinguishedName" }
            };

            foreach (SearchResult result in searcher.FindAll())
            {
                computers.Add(new ComputerInfo(
                    Name: GetProperty(result, "cn"),
                    DnsHostName: GetPropertyOrNull(result, "dNSHostName"),
                    OperatingSystem: GetPropertyOrNull(result, "operatingSystem"),
                    OperatingSystemVersion: GetPropertyOrNull(result, "operatingSystemVersion"),
                    LastLogon: GetFileTimeProperty(result, "lastLogonTimestamp"),
                    Description: GetPropertyOrNull(result, "description"),
                    DistinguishedName: GetProperty(result, "distinguishedName")
                ));
            }

            _logger.LogInformation("Found {Count} computers for user {Username}",
                computers.Count, username);

            return new UserComputersResponse(
                Success: true,
                Username: username,
                DisplayName: user.DisplayName ?? username,
                Computers: computers,
                Count: computers.Count,
                Message: computers.Count > 0
                    ? $"Found {computers.Count} computer(s) assigned to {user.DisplayName ?? username}"
                    : $"No computers found assigned to {user.DisplayName ?? username}"
            );
        });
    }

    private static string GetProperty(SearchResult result, string propertyName)
    {
        return result.Properties[propertyName].Count > 0
            ? result.Properties[propertyName][0]?.ToString() ?? ""
            : "";
    }

    private static string? GetPropertyOrNull(SearchResult result, string propertyName)
    {
        return result.Properties[propertyName].Count > 0
            ? result.Properties[propertyName][0]?.ToString()
            : null;
    }

    private static string? GetFileTimeProperty(SearchResult result, string propertyName)
    {
        if (result.Properties[propertyName].Count == 0) return null;
        try
        {
            var fileTime = (long)result.Properties[propertyName][0];
            return DateTime.FromFileTimeUtc(fileTime).ToString("o");
        }
        catch { return null; }
    }

    /// <inheritdoc />
    public async Task<ResolvedUser> ResolveModifiableUserAsync(string username)
    {
        return await Task.Run(async () =>
        {
            EnsureAccountNameNotProtected(username);

            try
            {
                using var context = await CreatePrincipalContextAsync();
                using var user = FindUserByMultipleStrategies(context, username);

                if (user == null)
                {
                    _logger.LogWarning("User not found: {Username}", username);
                    throw new UserNotFoundException($"User '{username}' not found in Active Directory");
                }

                EnsureUserModifiable(context, user, username);

                if (user.Sid == null || string.IsNullOrEmpty(user.SamAccountName))
                {
                    throw new PermissionDeniedException(
                        $"Account '{username}' is protected and cannot be modified: its SID could not be read (fail closed)");
                }

                return new ResolvedUser(user.SamAccountName, user.Sid.Value, user.DistinguishedName);
            }
            catch (Exception ex) when (ex is not UserNotFoundException && ex is not PermissionDeniedException)
            {
                _logger.LogError(ex, "Error resolving user: {Username}", username);
                throw new AdOperationException($"Failed to resolve user: {ex.Message}", ex);
            }
        });
    }

    // ------------------------------------------------------------------
    // Protected principals (ADR-021, TD-022)
    // ------------------------------------------------------------------

    private void EnsureAccountNameNotProtected(string username)
    {
        var reason = _policy.CheckAccountName(username);
        if (reason == null)
            return;
        _logger.LogWarning("Refused change to protected account {Username}: {Reason}", username, reason);
        throw new PermissionDeniedException($"Account '{username}' is protected and cannot be modified: {reason}");
    }

    private void EnsureGroupNameNotProtected(string groupName)
    {
        var reason = _policy.CheckGroupName(groupName);
        if (reason == null)
            return;
        _logger.LogWarning("Refused change to protected group {GroupName}: {Reason}", groupName, reason);
        throw new PermissionDeniedException($"Group '{groupName}' is protected and cannot be modified: {reason}");
    }

    /// <summary>
    /// Checks the account the directory resolved, not the string that was requested: the lookup also
    /// matches display names, UPNs and partial names, so a harmless-looking request can resolve to a
    /// protected account.
    /// </summary>
    private void EnsureUserModifiable(PrincipalContext context, UserPrincipal user, string requested)
    {
        var facts = ReadFacts(user, requireTokenGroups: true);
        var reason = _policy.CheckUser(facts, ResolveProtectedGroupSids(context));
        if (reason == null)
            return;
        _logger.LogWarning("Refused change to protected account {Requested} (resolved {Sam}): {Reason}",
            requested, facts.SamAccountName, reason);
        throw new PermissionDeniedException($"Account '{requested}' is protected and cannot be modified: {reason}");
    }

    private void EnsureGroupModifiable(GroupPrincipal group, string requested)
    {
        // tokenGroups on a group is best effort: nesting into a protected group is also caught by adminCount,
        // which SDProp sets on nested groups. adminCount and objectSid are required.
        var facts = ReadFacts(group, requireTokenGroups: false);
        var reason = _policy.CheckGroup(facts);
        if (reason == null)
            return;
        _logger.LogWarning("Refused change to protected group {Requested} (resolved {Sam}): {Reason}",
            requested, facts.SamAccountName, reason);
        throw new PermissionDeniedException($"Group '{requested}' is protected and cannot be modified: {reason}");
    }

    /// <summary>
    /// Reads the protection-relevant attributes of a resolved principal. Any failure yields
    /// <c>FactsComplete = false</c>, which the policy treats as protected.
    /// </summary>
    private DirectoryPrincipalFacts ReadFacts(Principal principal, bool requireTokenGroups)
    {
        var sam = principal.SamAccountName ?? string.Empty;
        try
        {
            if (principal.GetUnderlyingObject() is not DirectoryEntry entry)
            {
                _logger.LogWarning("No directory entry for {Sam}; treating it as protected", sam);
                return new DirectoryPrincipalFacts { SamAccountName = sam, FactsComplete = false };
            }

            entry.RefreshCache(new[] { "adminCount", "servicePrincipalName", "objectClass", "objectSid" });

            var groupSids = new List<string>();
            var complete = true;
            try
            {
                entry.RefreshCache(new[] { "tokenGroups" });
                foreach (var raw in entry.Properties["tokenGroups"])
                {
                    if (raw is byte[] bytes)
                        groupSids.Add(new SecurityIdentifier(bytes, 0).Value);
                }
            }
            catch (Exception ex) when (!requireTokenGroups)
            {
                _logger.LogDebug(ex, "tokenGroups not readable for {Sam}; relying on adminCount", sam);
            }
            catch (Exception ex)
            {
                _logger.LogWarning(ex, "tokenGroups not readable for {Sam}; treating it as protected", sam);
                complete = false;
            }

            // Every user's tokenGroups holds at least its primary group (Domain Users). An empty result
            // means the attribute was not readable (e.g. access denied without an exception): fail closed.
            if (requireTokenGroups && complete && groupSids.Count == 0)
            {
                _logger.LogWarning("tokenGroups empty for {Sam}; treating it as protected", sam);
                complete = false;
            }

            var adminCountValue = entry.Properties["adminCount"].Value;
            var adminCount = adminCountValue != null && Convert.ToInt32(adminCountValue) == 1;
            var hasSpn = entry.Properties["servicePrincipalName"].Count > 0;
            var objectClasses = entry.Properties["objectClass"].Cast<object>()
                .Select(o => o?.ToString() ?? string.Empty)
                .ToArray();
            if (objectClasses.Length == 0)
                complete = false; // attributes not readable
            var isMsa = objectClasses.Any(c =>
                c.Equals("msDS-ManagedServiceAccount", StringComparison.OrdinalIgnoreCase) ||
                c.Equals("msDS-GroupManagedServiceAccount", StringComparison.OrdinalIgnoreCase) ||
                c.Equals("msDS-DelegatedManagedServiceAccount", StringComparison.OrdinalIgnoreCase));

            var sid = principal.Sid?.Value;
            if (sid == null && entry.Properties["objectSid"].Value is byte[] sidBytes)
                sid = new SecurityIdentifier(sidBytes, 0).Value;

            return new DirectoryPrincipalFacts
            {
                SamAccountName = sam,
                DistinguishedName = principal.DistinguishedName,
                Sid = sid,
                AdminCount = adminCount,
                HasServicePrincipalName = hasSpn,
                IsManagedServiceAccount = isMsa,
                GroupSids = groupSids,
                FactsComplete = complete && sid != null,
            };
        }
        catch (Exception ex)
        {
            _logger.LogWarning(ex, "Could not read directory attributes for {Sam}; treating it as protected", sam);
            return new DirectoryPrincipalFacts { SamAccountName = sam, FactsComplete = false };
        }
    }

    /// <summary>
    /// Resolves the names in ProtectedGroups to SIDs. A name that does not exist is skipped with a warning
    /// (a typo must not block every change); a lookup error refuses the operation (fail closed).
    /// </summary>
    private IReadOnlyCollection<string> ResolveProtectedGroupSids(PrincipalContext context)
    {
        var sids = new List<string>();
        foreach (var name in _settings.ProtectedGroups ?? Array.Empty<string>())
        {
            if (string.IsNullOrWhiteSpace(name))
                continue;
            GroupPrincipal? group;
            try
            {
                group = GroupPrincipal.FindByIdentity(context, IdentityType.SamAccountName, name);
            }
            catch (Exception ex)
            {
                _logger.LogWarning(ex, "Protected group {GroupName} could not be looked up; refusing the change", name);
                throw new PermissionDeniedException(
                    "The account cannot be modified: the protected groups could not be resolved (fail closed)");
            }

            using (group)
            {
                if (group?.Sid != null)
                    sids.Add(group.Sid.Value);
                else
                    _logger.LogWarning("Protected group {GroupName} was not found in the directory", name);
            }
        }
        return sids;
    }

    /// <summary>
    /// Create a PrincipalContext using configured domain and service account credentials.
    /// Credential priority: 1) Portal secrets store  2) Local config  3) Process identity
    /// </summary>
    private async Task<PrincipalContext> CreatePrincipalContextAsync()
    {
        string? username = null;
        string? password = null;
        string source;

        // 1) Try portal credentials (calls portal if cache expired, returns cached otherwise)
        if (_portalCredentialService != null)
        {
            var portalCreds = await _portalCredentialService.FetchAdCredentialsAsync();
            if (portalCreds.HasValue)
            {
                username = portalCreds.Value.Username;
                password = portalCreds.Value.Password;
                source = "portal";
            }
        }

        // 2) Fall back to local config
        if (username == null
            && !string.IsNullOrEmpty(_settings.ServiceAccountUsername)
            && !string.IsNullOrEmpty(_settings.ServiceAccountPassword))
        {
            username = _settings.ServiceAccountUsername;
            password = _settings.ServiceAccountPassword;
            source = "local-config";
        }
        else if (username == null)
        {
            // 3) Process identity
            source = "process-identity";
        }
        else
        {
            source = "portal";
        }

        if (!_loggedCredentialSource)
        {
            if (username != null)
                _logger.LogInformation("AD credential source: {Source} (user: {User})", source, username);
            else
                _logger.LogInformation("AD credential source: {Source}", source);
            _loggedCredentialSource = true;
        }
        else
        {
            _logger.LogDebug("AD credential source: {Source}", source);
        }

        if (!string.IsNullOrEmpty(username) && !string.IsNullOrEmpty(password))
        {
            return string.IsNullOrEmpty(_settings.DomainName)
                ? new PrincipalContext(ContextType.Domain, null, username, password)
                : new PrincipalContext(ContextType.Domain, _settings.DomainName, username, password);
        }

        return string.IsNullOrEmpty(_settings.DomainName)
            ? new PrincipalContext(ContextType.Domain)
            : new PrincipalContext(ContextType.Domain, _settings.DomainName);
    }

    /// <summary>
    /// Escape special characters in LDAP filter values to prevent injection.
    /// </summary>
    private static string EscapeLdapFilter(string value)
    {
        return value
            .Replace("\\", "\\5c")
            .Replace("*", "\\2a")
            .Replace("(", "\\28")
            .Replace(")", "\\29")
            .Replace("\0", "\\00");
    }

    /// <summary>
    /// Find user using multiple search strategies for flexibility.
    /// Tries: SAMAccountName, DisplayName, GivenName+Surname, UserPrincipalName, and partial matches.
    /// </summary>
    /// <param name="context">Principal context to search in.</param>
    /// <param name="searchTerm">User identifier to search for.</param>
    /// <returns>Found UserPrincipal or null if not found.</returns>
    private UserPrincipal? FindUserByMultipleStrategies(PrincipalContext context, string searchTerm)
    {
        _logger.LogDebug("Searching for user with term: {SearchTerm}", searchTerm);

        // Strategy 1: Exact SAMAccountName match (e.g., "hsolo")
        var user = UserPrincipal.FindByIdentity(context, IdentityType.SamAccountName, searchTerm);
        if (user != null)
        {
            _logger.LogDebug("Found user by SAMAccountName: {SamAccountName}", user.SamAccountName);
            return user;
        }

        // Strategy 2: Search by UserPrincipalName (e.g., "hsolo@montanifarms.com")
        user = UserPrincipal.FindByIdentity(context, IdentityType.UserPrincipalName, searchTerm);
        if (user != null)
        {
            _logger.LogDebug("Found user by UserPrincipalName: {UserPrincipalName}", user.UserPrincipalName);
            return user;
        }

        // Strategy 3: Search by DisplayName (e.g., "Han Solo")
        using (var searcher = new PrincipalSearcher(new UserPrincipal(context) { DisplayName = searchTerm }))
        {
            user = searcher.FindOne() as UserPrincipal;
            if (user != null)
            {
                _logger.LogDebug("Found user by DisplayName: {DisplayName}", user.DisplayName);
                return user;
            }
        }

        // Strategy 4: Try to parse as "FirstName LastName" and search by GivenName + Surname
        var nameParts = searchTerm.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        if (nameParts.Length >= 2)
        {
            var givenName = nameParts[0];
            var surname = string.Join(" ", nameParts.Skip(1)); // Handle multi-part last names

            using var searcher = new PrincipalSearcher(new UserPrincipal(context)
            {
                GivenName = givenName,
                Surname = surname
            });
            user = searcher.FindOne() as UserPrincipal;
            if (user != null)
            {
                _logger.LogDebug("Found user by GivenName+Surname: {GivenName} {Surname}", givenName, surname);
                return user;
            }
        }

        // Strategy 5: Partial/fuzzy match on DisplayName
        var partialMatches = new List<UserPrincipal>();
        using (var searcher = new PrincipalSearcher(new UserPrincipal(context)))
        {
            var results = searcher.FindAll()
                .OfType<UserPrincipal>()
                .Where(u => u.DisplayName != null &&
                           u.DisplayName.Contains(searchTerm, StringComparison.OrdinalIgnoreCase))
                .Take(5)
                .ToList();

            if (results.Count == 1)
            {
                _logger.LogDebug("Found user by partial DisplayName match: {DisplayName}", results[0].DisplayName);
                return results[0];
            }
            else if (results.Count > 1)
            {
                partialMatches = results;
                _logger.LogDebug("Found {Count} partial matches for: {SearchTerm}", results.Count, searchTerm);
            }
        }

        // No exact match found - provide helpful suggestions if we have partial matches
        if (partialMatches.Any())
        {
            var suggestions = partialMatches
                .Select(u => u.SamAccountName ?? u.DisplayName)
                .Where(s => !string.IsNullOrEmpty(s))
                .Take(3);

            var suggestionList = string.Join(", ", suggestions);
            _logger.LogWarning(
                "User '{SearchTerm}' not found. Tried: SAMAccountName, DisplayName, GivenName+Surname, UserPrincipalName. " +
                "Did you mean one of: {Suggestions}?",
                searchTerm,
                suggestionList
            );

            throw new UserNotFoundException(
                $"User '{searchTerm}' not found. Tried: SAMAccountName, DisplayName, Name. " +
                $"Did you mean one of: {suggestionList}?"
            );
        }

        // No matches at all
        _logger.LogWarning("User '{SearchTerm}' not found after trying all search strategies", searchTerm);
        return null;
    }
}
