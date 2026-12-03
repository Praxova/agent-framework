using Praxova.Admin.Core.Entities;

namespace Praxova.Admin.Core.Interfaces.Services;

public interface ITokenService
{
    string GenerateToken(User user);
    bool ValidateToken(string token);
    Guid? GetUserIdFromToken(string token);
}
