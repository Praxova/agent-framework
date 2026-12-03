using Praxova.Admin.Core.Entities;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Metadata.Builders;

namespace Praxova.Admin.Infrastructure.Data.Configurations;

public class DiscoveredCertificateConfiguration : IEntityTypeConfiguration<DiscoveredCertificate>
{
    public void Configure(EntityTypeBuilder<DiscoveredCertificate> builder)
    {
        builder.HasKey(d => d.Id);

        // Unique cert per scan target (same thumbprint shouldn't appear twice for same target)
        builder.HasIndex(d => new { d.ScanTargetId, d.Thumbprint }).IsUnique();

        // Query indexes
        builder.HasIndex(d => d.HealthStatus);
        builder.HasIndex(d => d.NotAfter);  // For "expiring soon" queries
        builder.HasIndex(d => d.Thumbprint);
        builder.HasIndex(d => d.LastSeenAt);

        builder.Property(d => d.SubjectCN).IsRequired().HasMaxLength(500);
        builder.Property(d => d.SubjectDN).HasMaxLength(2000);
        builder.Property(d => d.IssuerCN).IsRequired().HasMaxLength(500);
        builder.Property(d => d.IssuerDN).HasMaxLength(2000);
        builder.Property(d => d.SerialNumber).IsRequired().HasMaxLength(128);
        builder.Property(d => d.Thumbprint).IsRequired().HasMaxLength(128);
        builder.Property(d => d.SubjectAlternativeNames).HasMaxLength(4000);
        builder.Property(d => d.KeyAlgorithm).HasMaxLength(50);
        builder.Property(d => d.SignatureAlgorithm).HasMaxLength(100);
        builder.Property(d => d.UsageCategory).HasMaxLength(100);
        builder.Property(d => d.RawPem).HasMaxLength(8000);
        builder.Property(d => d.MetadataJson).HasMaxLength(4000);
        builder.Property(d => d.OperatorNotes).HasMaxLength(2000);

        builder.Property(d => d.HealthStatus).HasConversion<string>().HasMaxLength(50);
    }
}
