using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.Logging.Abstractions;
using Praxova.Admin.Web.Services;
using Xunit;

namespace Praxova.Admin.Web.Tests;

/// <summary>
/// Covers the X509CertificateLoader replacements for the obsolete X509Certificate2 constructors (SYSLIB0057):
/// DER bytes from a PEM body (TrustedCertificateStore, InternalPkiService) must load and still accept CopyWithPrivateKey.
/// </summary>
public class CertificateLoadingTests : IDisposable
{
    private readonly string _dir = Path.Combine(Path.GetTempPath(), Path.GetRandomFileName());

    public CertificateLoadingTests() => Directory.CreateDirectory(_dir);
    public void Dispose() => Directory.Delete(_dir, true);

    private static (X509Certificate2 SelfSigned, RSA Key) NewCert()
    {
        var key = RSA.Create(2048);
        var req = new CertificateRequest("CN=Test CA", key, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        return (req.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddDays(30)), key);
    }

    [Fact]
    public void LoadCertificate_FromDer_MatchesAndAcceptsPrivateKey()
    {
        var (cert, key) = NewCert();
        var der = cert.Export(X509ContentType.Cert);

        using var loaded = X509CertificateLoader.LoadCertificate(der);

        Assert.Equal(cert.Thumbprint, loaded.Thumbprint);
        Assert.False(loaded.HasPrivateKey);
        using var withKey = loaded.CopyWithPrivateKey(key);
        Assert.True(withKey.HasPrivateKey);
    }

    [Fact]
    public void LoadCertificate_RejectsPkcs12AndGarbage()
    {
        var (cert, _) = NewCert();
        Assert.ThrowsAny<CryptographicException>(() => X509CertificateLoader.LoadCertificate(cert.Export(X509ContentType.Pfx, "pw")));
        Assert.ThrowsAny<CryptographicException>(() => X509CertificateLoader.LoadCertificate(new byte[] { 1, 2, 3 }));
    }

    [Fact]
    public async Task TrustedCertificateStore_RejectsInvalidPem_AndListsSeededCert()
    {
        var config = new ConfigurationBuilder()
            .AddInMemoryCollection(new Dictionary<string, string?> { ["DataDirectory"] = _dir }).Build();
        var store = new TrustedCertificateStore(config, NullLogger<TrustedCertificateStore>.Instance);

        var bad = await store.ImportCertificateAsync("-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----", "bad");
        Assert.False(bad.Success);

        // Seed the store directly (ImportCertificateAsync also writes to the OS trust store, which tests must not touch).
        var (cert, _) = NewCert();
        var thumb = Convert.ToHexString(cert.GetCertHash(HashAlgorithmName.SHA256)).ToLowerInvariant();
        Directory.CreateDirectory(Path.Combine(_dir, "trusted-certs"));
        await File.WriteAllTextAsync(Path.Combine(_dir, "trusted-certs", thumb + ".pem"), cert.ExportCertificatePem());

        var list = await store.ListTrustedCertsAsync();
        var entry = Assert.Single(list);
        Assert.Contains("Test CA", entry.Subject);
    }
}
