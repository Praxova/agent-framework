using Praxova.Admin.Core.Interfaces.Providers;
using Praxova.Admin.Core.Models;

namespace Praxova.Admin.Core.Interfaces.Services;

/// <summary>
/// Registry for capability providers
/// </summary>
public interface ICapabilityRegistry
{
    IEnumerable<ICapabilityProvider> GetAllProviders();
    ICapabilityProvider? GetProvider(string capabilityId);
    IEnumerable<CapabilityInfo> GetCapabilityInfos();
    IEnumerable<string> GetCategories();
}
