using System.Globalization;
using Microsoft.AspNetCore.Authentication;
using Microsoft.AspNetCore.Authentication.Cookies;

namespace Praxova.Admin.Web.Authentication;

/// <summary>
/// <c>CookieAuthenticationEvents.OnValidatePrincipal</c> for the portal session cookie (TD-019).
/// At most once per <see cref="Interval"/> per session it rechecks the user through
/// <see cref="IUserSessionValidator"/>; a session that fails is rejected and its cookie deleted.
/// The time of the last successful check is kept in the (encrypted) cookie's properties, so
/// requests in between do not touch the database.
/// </summary>
public static class CookieSessionRevalidation
{
    /// <summary>How long a successful check is trusted before the next one.</summary>
    public static readonly TimeSpan Interval = TimeSpan.FromMinutes(5);

    /// <summary>Authentication-properties key holding the last successful check (UTC ticks).</summary>
    public const string LastValidatedKey = ".praxova.validated";

    public static async Task ValidatePrincipalAsync(CookieValidatePrincipalContext context)
    {
        if (context.Principal?.Identity?.IsAuthenticated != true)
        {
            return;
        }

        var now = (context.Options.TimeProvider ?? TimeProvider.System).GetUtcNow();
        if (context.Properties.Items.TryGetValue(LastValidatedKey, out var raw)
            && long.TryParse(raw, NumberStyles.None, CultureInfo.InvariantCulture, out var ticks)
            && ticks <= now.UtcTicks
            && now.UtcTicks - ticks < Interval.Ticks)
        {
            return;
        }

        var services = context.HttpContext.RequestServices;
        var validator = services.GetRequiredService<IUserSessionValidator>();
        var result = await validator.ValidateAsync(context.Principal, context.HttpContext.RequestAborted);

        if (!result.IsValid)
        {
            services.GetRequiredService<ILoggerFactory>()
                .CreateLogger(typeof(CookieSessionRevalidation))
                .LogWarning("Ending portal session of {Username}: {Reason}",
                    context.Principal.Identity?.Name ?? "unknown", result.Reason);

            context.RejectPrincipal();
            await context.HttpContext.SignOutAsync(CookieAuthenticationDefaults.AuthenticationScheme);
            return;
        }

        context.Properties.Items[LastValidatedKey] = now.UtcTicks.ToString(CultureInfo.InvariantCulture);
        context.ShouldRenew = true;
    }
}
