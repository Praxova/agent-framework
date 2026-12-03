namespace Praxova.Admin.Core.Exceptions;

public class AuthenticationException : PraxovaException
{
    public AuthenticationException(string message) : base(message) { }
}
