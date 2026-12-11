using Microsoft.AspNetCore.Authorization;
using Praxova.Admin.Core.Entities;

namespace Praxova.Admin.Web.Authorization;

/// <summary>
/// Authorization requirement for reading the stored credentials of one specific service account.
/// Evaluated by <see cref="ServiceAccountAccessHandler"/>.
/// </summary>
public class ServiceAccountAccessRequirement : IAuthorizationRequirement
{
    public Guid ServiceAccountId { get; }

    /// <summary>Provider id of the account (e.g. "servicenow", "windows-ad").</summary>
    public string Provider { get; }

    public ServiceAccountAccessRequirement(ServiceAccount account)
    {
        ArgumentNullException.ThrowIfNull(account);
        ServiceAccountId = account.Id;
        Provider = account.Provider;
    }
}
