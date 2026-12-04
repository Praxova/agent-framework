using System.Reflection;
using System.Text.Json;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Logging.Abstractions;
using Praxova.Admin.Core.Interfaces.Providers;
using Praxova.Admin.Infrastructure.Providers;
using Xunit;

namespace Praxova.Admin.Infrastructure.Tests;

/// <summary>
/// Contract with the agent: the LLM provider ids the portal can emit (implemented, "llm-" prefix)
/// must equal contracts/llm-provider-ids.json, which agent/tests/test_llm_provider_contract.py
/// asserts against the agent's driver factories.
/// </summary>
public class ProviderContractTests
{
    private static string[] ContractIds()
    {
        var dir = new DirectoryInfo(AppContext.BaseDirectory);
        while (dir != null && !File.Exists(Path.Combine(dir.FullName, "contracts", "llm-provider-ids.json")))
            dir = dir.Parent;
        Assert.NotNull(dir);
        using var doc = JsonDocument.Parse(File.ReadAllText(Path.Combine(dir!.FullName, "contracts", "llm-provider-ids.json")));
        return doc.RootElement.GetProperty("llmProviderIds").EnumerateArray()
            .Select(e => e.GetString()!).OrderBy(x => x, StringComparer.Ordinal).ToArray();
    }

    // Providers are constructed with a null credential service: constructors only store it.
    private static IEnumerable<IServiceAccountProvider> AllProviders()
    {
        foreach (var type in typeof(OpenAiProvider).Assembly.GetTypes()
                     .Where(t => !t.IsAbstract && typeof(IServiceAccountProvider).IsAssignableFrom(t)))
        {
            var ctor = type.GetConstructors().OrderByDescending(c => c.GetParameters().Length).First();
            var args = ctor.GetParameters().Select(p =>
                p.ParameterType.IsGenericType && p.ParameterType.GetGenericTypeDefinition() == typeof(ILogger<>)
                    ? typeof(NullLogger<>).MakeGenericType(p.ParameterType.GetGenericArguments()[0])
                        .GetField("Instance", BindingFlags.Public | BindingFlags.Static)!.GetValue(null)
                    : null).ToArray();
            yield return (IServiceAccountProvider)ctor.Invoke(args);
        }
    }

    [Fact]
    public void ImplementedLlmProviders_Equal_ContractList()
    {
        var emitted = AllProviders()
            .Where(p => p.IsImplemented && p.ProviderId.StartsWith("llm-", StringComparison.Ordinal))
            .Select(p => p.ProviderId).OrderBy(x => x, StringComparer.Ordinal).ToArray();

        Assert.Equal(ContractIds(), emitted);
    }

    [Theory]
    [InlineData("llm-ollama")]
    [InlineData("llm-bedrock")]
    public void RetiredProviders_AreNotSelectable(string providerId)
    {
        Assert.DoesNotContain(AllProviders(), p => p.IsImplemented && p.ProviderId == providerId);
    }
}
