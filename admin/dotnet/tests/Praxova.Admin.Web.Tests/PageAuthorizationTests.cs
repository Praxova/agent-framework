using System.Reflection;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Components;
using Xunit;

namespace Praxova.Admin.Web.Tests;

/// <summary>
/// AuthorizeRouteView only enforces sign-in on pages that carry an authorization attribute. A
/// page without one renders for anonymous visitors (the Agents page did, showing a signed-out
/// user an empty page whose API calls failed with 401). Every page must say which it is.
/// </summary>
public class PageAuthorizationTests
{
    /// <summary>Pages that must work without signing in. Add to this list deliberately.</summary>
    private static readonly string[] AnonymousPages = ["/login", "/logout", "/access-denied"];

    private static IEnumerable<(Type Type, string Route)> Pages() =>
        typeof(Program).Assembly.GetTypes()
            .SelectMany(t => t.GetCustomAttributes<RouteAttribute>().Select(r => (t, r.Template)));

    [Fact]
    public void EveryPageDeclaresAuthorizeOrAllowAnonymous()
    {
        var missing = Pages()
            .Where(p => !p.Type.IsDefined(typeof(AuthorizeAttribute), inherit: true)
                        && !p.Type.IsDefined(typeof(AllowAnonymousAttribute), inherit: true))
            .Select(p => $"{p.Route} ({p.Type.Name})")
            .ToList();

        Assert.True(missing.Count == 0,
            "Pages without [Authorize] or [AllowAnonymous]: " + string.Join(", ", missing));
    }

    [Fact]
    public void OnlyTheExpectedPagesAreAnonymous()
    {
        var anonymous = Pages()
            .Where(p => p.Type.IsDefined(typeof(AllowAnonymousAttribute), inherit: true))
            .Select(p => p.Route)
            .Order()
            .ToList();

        Assert.Equal(AnonymousPages.Order().ToList(), anonymous);
    }

    [Fact]
    public void AgentsPageRequiresSignIn()
    {
        var agents = Pages().Single(p => p.Route == "/agents").Type;
        Assert.True(agents.IsDefined(typeof(AuthorizeAttribute), inherit: true));
    }
}
