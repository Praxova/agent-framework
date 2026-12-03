using Praxova.Admin.Core.Entities;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Metadata.Builders;

namespace Praxova.Admin.Infrastructure.Data.Configurations;

public class ScanResultConfiguration : IEntityTypeConfiguration<ScanResult>
{
    public void Configure(EntityTypeBuilder<ScanResult> builder)
    {
        builder.HasKey(r => r.Id);

        builder.HasIndex(r => r.ScanTargetId);
        builder.HasIndex(r => r.StartedAt);
        builder.HasIndex(r => r.Status);

        builder.Property(r => r.ErrorMessage).HasMaxLength(4000);
        builder.Property(r => r.ExecutedByAgent).HasMaxLength(200);
        builder.Property(r => r.Status).HasConversion<string>().HasMaxLength(50);
    }
}
