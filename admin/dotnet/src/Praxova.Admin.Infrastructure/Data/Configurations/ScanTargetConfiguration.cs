using Praxova.Admin.Core.Entities;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Metadata.Builders;

namespace Praxova.Admin.Infrastructure.Data.Configurations;

public class ScanTargetConfiguration : IEntityTypeConfiguration<ScanTarget>
{
    public void Configure(EntityTypeBuilder<ScanTarget> builder)
    {
        builder.HasKey(s => s.Id);
        builder.HasIndex(s => s.Name).IsUnique();
        builder.HasIndex(s => s.TargetType);
        builder.HasIndex(s => s.IsEnabled);

        builder.Property(s => s.Name).IsRequired().HasMaxLength(200);
        builder.Property(s => s.Description).HasMaxLength(1000);
        builder.Property(s => s.Host).IsRequired().HasMaxLength(500);
        builder.Property(s => s.ConfigJson).HasMaxLength(4000);
        builder.Property(s => s.LastScanError).HasMaxLength(2000);
        builder.Property(s => s.Tags).HasMaxLength(500);

        // Store enum as string for readability in SQLite
        builder.Property(s => s.TargetType).HasConversion<string>().HasMaxLength(50);
        builder.Property(s => s.LastScanStatus).HasConversion<string>().HasMaxLength(50);

        builder.HasOne(s => s.ServiceAccount)
            .WithMany()
            .HasForeignKey(s => s.ServiceAccountId)
            .OnDelete(DeleteBehavior.SetNull);

        builder.HasMany(s => s.DiscoveredCertificates)
            .WithOne(d => d.ScanTarget)
            .HasForeignKey(d => d.ScanTargetId)
            .OnDelete(DeleteBehavior.Cascade);

        builder.HasMany(s => s.ScanResults)
            .WithOne(r => r.ScanTarget)
            .HasForeignKey(r => r.ScanTargetId)
            .OnDelete(DeleteBehavior.Cascade);
    }
}
