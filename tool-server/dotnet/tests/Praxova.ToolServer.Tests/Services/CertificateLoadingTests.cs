using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using Xunit;

namespace Praxova.ToolServer.Tests.Services;

/// <summary>
/// Covers the SYSLIB0057 replacements in tool-server Program.cs: ca.pem via CreateFromPem,
/// and the PEM -> PFX re-export loaded with X509CertificateLoader.LoadPkcs12 (private key must survive).
/// </summary>
public class CertificateLoadingTests : IDisposable
{
    private readonly string _dir = Path.Combine(Path.GetTempPath(), Path.GetRandomFileName());

    public CertificateLoadingTests() => Directory.CreateDirectory(_dir);
    public void Dispose() => Directory.Delete(_dir, true);

    private (string CertPath, string PrivPem, X509Certificate2 Cert) WritePair()
    {
        using var key = RSA.Create(2048);
        var req = new CertificateRequest("CN=tool.example.com", key, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        var cert = req.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddDays(30));
        var certPath = Path.Combine(_dir, "cert.pem");
        var keyPath = Path.Combine(_dir, "key.pem");
        File.WriteAllText(certPath, cert.ExportCertificatePem());
        File.WriteAllText(keyPath, key.ExportPkcs8PrivateKeyPem());
        return (certPath, keyPath, cert);
    }

    [Fact]
    public void CertOnlyPemFile_LoadsWithoutPrivateKey()
    {
        var (certPath, _, cert) = WritePair();
        using var ca = X509Certificate2.CreateFromPem(File.ReadAllText(certPath));
        Assert.Equal(cert.Thumbprint, ca.Thumbprint);
        Assert.False(ca.HasPrivateKey);
    }

    [Fact]
    public void PemToPfxRoundTrip_KeepsUsablePrivateKey()
    {
        var (certPath, privPem, cert) = WritePair();
        using var pem = X509Certificate2.CreateFromPemFile(certPath, privPem);

        using var loaded = X509CertificateLoader.LoadPkcs12(pem.Export(X509ContentType.Pfx), null);

        Assert.Equal(cert.Thumbprint, loaded.Thumbprint);
        Assert.True(loaded.HasPrivateKey);
        using var rsa = loaded.GetRSAPrivateKey()!;
        var sig = rsa.SignData(new byte[] { 1, 2, 3 }, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        Assert.True(cert.GetRSAPublicKey()!.VerifyData(new byte[] { 1, 2, 3 }, sig, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1));
    }
}
