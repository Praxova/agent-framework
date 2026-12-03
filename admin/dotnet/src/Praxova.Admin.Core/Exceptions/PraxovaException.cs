namespace Praxova.Admin.Core.Exceptions;

public class PraxovaException : Exception
{
    public PraxovaException(string message) : base(message) { }
    public PraxovaException(string message, Exception inner) : base(message, inner) { }
}
