using Praxova.Admin.Core.Models;

namespace Praxova.Admin.Core.Interfaces.Services;

public interface IAuthenticationProvider
{
    Task<AuthenticationResult> AuthenticateAsync(string username, string password);
    bool CanHandle(string username);
}
