namespace Praxova.Admin.Core.Enums;

/// <summary>
/// The type of scan target — determines which discovery mechanism is used.
/// </summary>
public enum ScanTargetType
{
    /// <summary>TLS connect to host:port, read presented certificate chain</summary>
    TlsEndpoint,

    /// <summary>Enumerate certificates in Windows certificate stores via Windows tool server</summary>
    WindowsCertStore,

    /// <summary>Query vCenter/VCSA REST API for all managed certificates (VMCA, solution user, STS, ESXi)</summary>
    VCenterAppliance,

    /// <summary>Scan Linux certificate directories (/etc/ssl/certs, /etc/pki/tls, custom paths)</summary>
    LinuxCertPath
}
