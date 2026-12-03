using System;
using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace Praxova.Admin.Infrastructure.Migrations
{
    /// <inheritdoc />
    public partial class CertificateDiscovery : Migration
    {
        /// <inheritdoc />
        protected override void Up(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.CreateTable(
                name: "ScanTargets",
                columns: table => new
                {
                    Id = table.Column<Guid>(type: "TEXT", nullable: false),
                    Name = table.Column<string>(type: "TEXT", maxLength: 200, nullable: false),
                    Description = table.Column<string>(type: "TEXT", maxLength: 1000, nullable: true),
                    TargetType = table.Column<string>(type: "TEXT", maxLength: 50, nullable: false),
                    Host = table.Column<string>(type: "TEXT", maxLength: 500, nullable: false),
                    Port = table.Column<int>(type: "INTEGER", nullable: true),
                    ConfigJson = table.Column<string>(type: "TEXT", maxLength: 4000, nullable: true),
                    ServiceAccountId = table.Column<Guid>(type: "TEXT", nullable: true),
                    ScanIntervalHours = table.Column<int>(type: "INTEGER", nullable: false),
                    IsEnabled = table.Column<bool>(type: "INTEGER", nullable: false),
                    LastScannedAt = table.Column<DateTime>(type: "TEXT", nullable: true),
                    LastScanStatus = table.Column<string>(type: "TEXT", maxLength: 50, nullable: true),
                    LastScanError = table.Column<string>(type: "TEXT", maxLength: 2000, nullable: true),
                    Tags = table.Column<string>(type: "TEXT", maxLength: 500, nullable: true),
                    CreatedAt = table.Column<DateTime>(type: "TEXT", nullable: false),
                    UpdatedAt = table.Column<DateTime>(type: "TEXT", nullable: false)
                },
                constraints: table =>
                {
                    table.PrimaryKey("PK_ScanTargets", x => x.Id);
                    table.ForeignKey(
                        name: "FK_ScanTargets_ServiceAccounts_ServiceAccountId",
                        column: x => x.ServiceAccountId,
                        principalTable: "ServiceAccounts",
                        principalColumn: "Id",
                        onDelete: ReferentialAction.SetNull);
                });

            migrationBuilder.CreateTable(
                name: "DiscoveredCertificates",
                columns: table => new
                {
                    Id = table.Column<Guid>(type: "TEXT", nullable: false),
                    ScanTargetId = table.Column<Guid>(type: "TEXT", nullable: false),
                    SubjectCN = table.Column<string>(type: "TEXT", maxLength: 500, nullable: false),
                    SubjectDN = table.Column<string>(type: "TEXT", maxLength: 2000, nullable: true),
                    IssuerCN = table.Column<string>(type: "TEXT", maxLength: 500, nullable: false),
                    IssuerDN = table.Column<string>(type: "TEXT", maxLength: 2000, nullable: true),
                    SerialNumber = table.Column<string>(type: "TEXT", maxLength: 128, nullable: false),
                    Thumbprint = table.Column<string>(type: "TEXT", maxLength: 128, nullable: false),
                    NotBefore = table.Column<DateTime>(type: "TEXT", nullable: false),
                    NotAfter = table.Column<DateTime>(type: "TEXT", nullable: false),
                    SubjectAlternativeNames = table.Column<string>(type: "TEXT", maxLength: 4000, nullable: true),
                    KeyAlgorithm = table.Column<string>(type: "TEXT", maxLength: 50, nullable: true),
                    KeySizeBits = table.Column<int>(type: "INTEGER", nullable: true),
                    SignatureAlgorithm = table.Column<string>(type: "TEXT", maxLength: 100, nullable: true),
                    IsCaCertificate = table.Column<bool>(type: "INTEGER", nullable: false),
                    ChainDepth = table.Column<int>(type: "INTEGER", nullable: false),
                    ChainComplete = table.Column<bool>(type: "INTEGER", nullable: false),
                    UsageCategory = table.Column<string>(type: "TEXT", maxLength: 100, nullable: false),
                    HealthStatus = table.Column<string>(type: "TEXT", maxLength: 50, nullable: false),
                    DaysUntilExpiry = table.Column<int>(type: "INTEGER", nullable: false),
                    FirstDiscoveredAt = table.Column<DateTime>(type: "TEXT", nullable: false),
                    LastSeenAt = table.Column<DateTime>(type: "TEXT", nullable: false),
                    RawPem = table.Column<string>(type: "TEXT", maxLength: 8000, nullable: true),
                    MetadataJson = table.Column<string>(type: "TEXT", maxLength: 4000, nullable: true),
                    IsAcknowledged = table.Column<bool>(type: "INTEGER", nullable: false),
                    OperatorNotes = table.Column<string>(type: "TEXT", maxLength: 2000, nullable: true),
                    CreatedAt = table.Column<DateTime>(type: "TEXT", nullable: false),
                    UpdatedAt = table.Column<DateTime>(type: "TEXT", nullable: false)
                },
                constraints: table =>
                {
                    table.PrimaryKey("PK_DiscoveredCertificates", x => x.Id);
                    table.ForeignKey(
                        name: "FK_DiscoveredCertificates_ScanTargets_ScanTargetId",
                        column: x => x.ScanTargetId,
                        principalTable: "ScanTargets",
                        principalColumn: "Id",
                        onDelete: ReferentialAction.Cascade);
                });

            migrationBuilder.CreateTable(
                name: "ScanResults",
                columns: table => new
                {
                    Id = table.Column<Guid>(type: "TEXT", nullable: false),
                    ScanTargetId = table.Column<Guid>(type: "TEXT", nullable: false),
                    StartedAt = table.Column<DateTime>(type: "TEXT", nullable: false),
                    CompletedAt = table.Column<DateTime>(type: "TEXT", nullable: true),
                    Status = table.Column<string>(type: "TEXT", maxLength: 50, nullable: false),
                    CertsDiscovered = table.Column<int>(type: "INTEGER", nullable: false),
                    CertsChanged = table.Column<int>(type: "INTEGER", nullable: false),
                    CertsExpiring = table.Column<int>(type: "INTEGER", nullable: false),
                    CertsNew = table.Column<int>(type: "INTEGER", nullable: false),
                    ErrorMessage = table.Column<string>(type: "TEXT", maxLength: 4000, nullable: true),
                    DurationMs = table.Column<long>(type: "INTEGER", nullable: true),
                    ExecutedByAgent = table.Column<string>(type: "TEXT", maxLength: 200, nullable: true),
                    CreatedAt = table.Column<DateTime>(type: "TEXT", nullable: false),
                    UpdatedAt = table.Column<DateTime>(type: "TEXT", nullable: false)
                },
                constraints: table =>
                {
                    table.PrimaryKey("PK_ScanResults", x => x.Id);
                    table.ForeignKey(
                        name: "FK_ScanResults_ScanTargets_ScanTargetId",
                        column: x => x.ScanTargetId,
                        principalTable: "ScanTargets",
                        principalColumn: "Id",
                        onDelete: ReferentialAction.Cascade);
                });

            migrationBuilder.UpdateData(
                table: "Capabilities",
                keyColumn: "Id",
                keyValue: new Guid("a1b2c3d4-0001-0000-0000-000000000001"),
                columns: new[] { "CreatedAt", "UpdatedAt" },
                values: new object[] { new DateTime(2026, 4, 2, 1, 18, 58, 138, DateTimeKind.Utc).AddTicks(5780), new DateTime(2026, 4, 2, 1, 18, 58, 138, DateTimeKind.Utc).AddTicks(5780) });

            migrationBuilder.UpdateData(
                table: "Capabilities",
                keyColumn: "Id",
                keyValue: new Guid("a1b2c3d4-0002-0000-0000-000000000001"),
                columns: new[] { "CreatedAt", "UpdatedAt" },
                values: new object[] { new DateTime(2026, 4, 2, 1, 18, 58, 138, DateTimeKind.Utc).AddTicks(5780), new DateTime(2026, 4, 2, 1, 18, 58, 138, DateTimeKind.Utc).AddTicks(5780) });

            migrationBuilder.UpdateData(
                table: "Capabilities",
                keyColumn: "Id",
                keyValue: new Guid("a1b2c3d4-0003-0000-0000-000000000001"),
                columns: new[] { "CreatedAt", "UpdatedAt" },
                values: new object[] { new DateTime(2026, 4, 2, 1, 18, 58, 138, DateTimeKind.Utc).AddTicks(5780), new DateTime(2026, 4, 2, 1, 18, 58, 138, DateTimeKind.Utc).AddTicks(5780) });

            migrationBuilder.UpdateData(
                table: "Capabilities",
                keyColumn: "Id",
                keyValue: new Guid("a1b2c3d4-0004-0000-0000-000000000001"),
                columns: new[] { "CreatedAt", "UpdatedAt" },
                values: new object[] { new DateTime(2026, 4, 2, 1, 18, 58, 138, DateTimeKind.Utc).AddTicks(5780), new DateTime(2026, 4, 2, 1, 18, 58, 138, DateTimeKind.Utc).AddTicks(5780) });

            migrationBuilder.UpdateData(
                table: "Capabilities",
                keyColumn: "Id",
                keyValue: new Guid("a1b2c3d4-0005-0000-0000-000000000001"),
                columns: new[] { "CreatedAt", "UpdatedAt" },
                values: new object[] { new DateTime(2026, 4, 2, 1, 18, 58, 138, DateTimeKind.Utc).AddTicks(5780), new DateTime(2026, 4, 2, 1, 18, 58, 138, DateTimeKind.Utc).AddTicks(5780) });

            migrationBuilder.UpdateData(
                table: "Capabilities",
                keyColumn: "Id",
                keyValue: new Guid("a1b2c3d4-0006-0000-0000-000000000001"),
                columns: new[] { "CreatedAt", "UpdatedAt" },
                values: new object[] { new DateTime(2026, 4, 2, 1, 18, 58, 138, DateTimeKind.Utc).AddTicks(5780), new DateTime(2026, 4, 2, 1, 18, 58, 138, DateTimeKind.Utc).AddTicks(5780) });

            migrationBuilder.UpdateData(
                table: "Capabilities",
                keyColumn: "Id",
                keyValue: new Guid("a1b2c3d4-0007-0000-0000-000000000001"),
                columns: new[] { "CreatedAt", "UpdatedAt" },
                values: new object[] { new DateTime(2026, 4, 2, 1, 18, 58, 138, DateTimeKind.Utc).AddTicks(5780), new DateTime(2026, 4, 2, 1, 18, 58, 138, DateTimeKind.Utc).AddTicks(5780) });

            migrationBuilder.UpdateData(
                table: "Capabilities",
                keyColumn: "Id",
                keyValue: new Guid("a1b2c3d4-0008-0000-0000-000000000001"),
                columns: new[] { "CreatedAt", "UpdatedAt" },
                values: new object[] { new DateTime(2026, 4, 2, 1, 18, 58, 138, DateTimeKind.Utc).AddTicks(5780), new DateTime(2026, 4, 2, 1, 18, 58, 138, DateTimeKind.Utc).AddTicks(5780) });

            migrationBuilder.UpdateData(
                table: "Capabilities",
                keyColumn: "Id",
                keyValue: new Guid("a1b2c3d4-0009-0000-0000-000000000001"),
                columns: new[] { "CreatedAt", "UpdatedAt" },
                values: new object[] { new DateTime(2026, 4, 2, 1, 18, 58, 138, DateTimeKind.Utc).AddTicks(5780), new DateTime(2026, 4, 2, 1, 18, 58, 138, DateTimeKind.Utc).AddTicks(5780) });

            migrationBuilder.UpdateData(
                table: "Capabilities",
                keyColumn: "Id",
                keyValue: new Guid("a1b2c3d4-0010-0000-0000-000000000001"),
                columns: new[] { "CreatedAt", "UpdatedAt" },
                values: new object[] { new DateTime(2026, 4, 2, 1, 18, 58, 138, DateTimeKind.Utc).AddTicks(5780), new DateTime(2026, 4, 2, 1, 18, 58, 138, DateTimeKind.Utc).AddTicks(5780) });

            migrationBuilder.UpdateData(
                table: "Capabilities",
                keyColumn: "Id",
                keyValue: new Guid("a1b2c3d4-0011-0000-0000-000000000001"),
                columns: new[] { "CreatedAt", "UpdatedAt" },
                values: new object[] { new DateTime(2026, 4, 2, 1, 18, 58, 138, DateTimeKind.Utc).AddTicks(5780), new DateTime(2026, 4, 2, 1, 18, 58, 138, DateTimeKind.Utc).AddTicks(5780) });

            migrationBuilder.CreateIndex(
                name: "IX_DiscoveredCertificates_HealthStatus",
                table: "DiscoveredCertificates",
                column: "HealthStatus");

            migrationBuilder.CreateIndex(
                name: "IX_DiscoveredCertificates_LastSeenAt",
                table: "DiscoveredCertificates",
                column: "LastSeenAt");

            migrationBuilder.CreateIndex(
                name: "IX_DiscoveredCertificates_NotAfter",
                table: "DiscoveredCertificates",
                column: "NotAfter");

            migrationBuilder.CreateIndex(
                name: "IX_DiscoveredCertificates_ScanTargetId_Thumbprint",
                table: "DiscoveredCertificates",
                columns: new[] { "ScanTargetId", "Thumbprint" },
                unique: true);

            migrationBuilder.CreateIndex(
                name: "IX_DiscoveredCertificates_Thumbprint",
                table: "DiscoveredCertificates",
                column: "Thumbprint");

            migrationBuilder.CreateIndex(
                name: "IX_ScanResults_ScanTargetId",
                table: "ScanResults",
                column: "ScanTargetId");

            migrationBuilder.CreateIndex(
                name: "IX_ScanResults_StartedAt",
                table: "ScanResults",
                column: "StartedAt");

            migrationBuilder.CreateIndex(
                name: "IX_ScanResults_Status",
                table: "ScanResults",
                column: "Status");

            migrationBuilder.CreateIndex(
                name: "IX_ScanTargets_IsEnabled",
                table: "ScanTargets",
                column: "IsEnabled");

            migrationBuilder.CreateIndex(
                name: "IX_ScanTargets_Name",
                table: "ScanTargets",
                column: "Name",
                unique: true);

            migrationBuilder.CreateIndex(
                name: "IX_ScanTargets_ServiceAccountId",
                table: "ScanTargets",
                column: "ServiceAccountId");

            migrationBuilder.CreateIndex(
                name: "IX_ScanTargets_TargetType",
                table: "ScanTargets",
                column: "TargetType");
        }

        /// <inheritdoc />
        protected override void Down(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.DropTable(
                name: "DiscoveredCertificates");

            migrationBuilder.DropTable(
                name: "ScanResults");

            migrationBuilder.DropTable(
                name: "ScanTargets");

            migrationBuilder.UpdateData(
                table: "Capabilities",
                keyColumn: "Id",
                keyValue: new Guid("a1b2c3d4-0001-0000-0000-000000000001"),
                columns: new[] { "CreatedAt", "UpdatedAt" },
                values: new object[] { new DateTime(2026, 2, 27, 7, 36, 24, 99, DateTimeKind.Utc).AddTicks(7845), new DateTime(2026, 2, 27, 7, 36, 24, 99, DateTimeKind.Utc).AddTicks(7845) });

            migrationBuilder.UpdateData(
                table: "Capabilities",
                keyColumn: "Id",
                keyValue: new Guid("a1b2c3d4-0002-0000-0000-000000000001"),
                columns: new[] { "CreatedAt", "UpdatedAt" },
                values: new object[] { new DateTime(2026, 2, 27, 7, 36, 24, 99, DateTimeKind.Utc).AddTicks(7845), new DateTime(2026, 2, 27, 7, 36, 24, 99, DateTimeKind.Utc).AddTicks(7845) });

            migrationBuilder.UpdateData(
                table: "Capabilities",
                keyColumn: "Id",
                keyValue: new Guid("a1b2c3d4-0003-0000-0000-000000000001"),
                columns: new[] { "CreatedAt", "UpdatedAt" },
                values: new object[] { new DateTime(2026, 2, 27, 7, 36, 24, 99, DateTimeKind.Utc).AddTicks(7845), new DateTime(2026, 2, 27, 7, 36, 24, 99, DateTimeKind.Utc).AddTicks(7845) });

            migrationBuilder.UpdateData(
                table: "Capabilities",
                keyColumn: "Id",
                keyValue: new Guid("a1b2c3d4-0004-0000-0000-000000000001"),
                columns: new[] { "CreatedAt", "UpdatedAt" },
                values: new object[] { new DateTime(2026, 2, 27, 7, 36, 24, 99, DateTimeKind.Utc).AddTicks(7845), new DateTime(2026, 2, 27, 7, 36, 24, 99, DateTimeKind.Utc).AddTicks(7845) });

            migrationBuilder.UpdateData(
                table: "Capabilities",
                keyColumn: "Id",
                keyValue: new Guid("a1b2c3d4-0005-0000-0000-000000000001"),
                columns: new[] { "CreatedAt", "UpdatedAt" },
                values: new object[] { new DateTime(2026, 2, 27, 7, 36, 24, 99, DateTimeKind.Utc).AddTicks(7845), new DateTime(2026, 2, 27, 7, 36, 24, 99, DateTimeKind.Utc).AddTicks(7845) });

            migrationBuilder.UpdateData(
                table: "Capabilities",
                keyColumn: "Id",
                keyValue: new Guid("a1b2c3d4-0006-0000-0000-000000000001"),
                columns: new[] { "CreatedAt", "UpdatedAt" },
                values: new object[] { new DateTime(2026, 2, 27, 7, 36, 24, 99, DateTimeKind.Utc).AddTicks(7845), new DateTime(2026, 2, 27, 7, 36, 24, 99, DateTimeKind.Utc).AddTicks(7845) });

            migrationBuilder.UpdateData(
                table: "Capabilities",
                keyColumn: "Id",
                keyValue: new Guid("a1b2c3d4-0007-0000-0000-000000000001"),
                columns: new[] { "CreatedAt", "UpdatedAt" },
                values: new object[] { new DateTime(2026, 2, 27, 7, 36, 24, 99, DateTimeKind.Utc).AddTicks(7845), new DateTime(2026, 2, 27, 7, 36, 24, 99, DateTimeKind.Utc).AddTicks(7845) });

            migrationBuilder.UpdateData(
                table: "Capabilities",
                keyColumn: "Id",
                keyValue: new Guid("a1b2c3d4-0008-0000-0000-000000000001"),
                columns: new[] { "CreatedAt", "UpdatedAt" },
                values: new object[] { new DateTime(2026, 2, 27, 7, 36, 24, 99, DateTimeKind.Utc).AddTicks(7845), new DateTime(2026, 2, 27, 7, 36, 24, 99, DateTimeKind.Utc).AddTicks(7845) });

            migrationBuilder.UpdateData(
                table: "Capabilities",
                keyColumn: "Id",
                keyValue: new Guid("a1b2c3d4-0009-0000-0000-000000000001"),
                columns: new[] { "CreatedAt", "UpdatedAt" },
                values: new object[] { new DateTime(2026, 2, 27, 7, 36, 24, 99, DateTimeKind.Utc).AddTicks(7845), new DateTime(2026, 2, 27, 7, 36, 24, 99, DateTimeKind.Utc).AddTicks(7845) });

            migrationBuilder.UpdateData(
                table: "Capabilities",
                keyColumn: "Id",
                keyValue: new Guid("a1b2c3d4-0010-0000-0000-000000000001"),
                columns: new[] { "CreatedAt", "UpdatedAt" },
                values: new object[] { new DateTime(2026, 2, 27, 7, 36, 24, 99, DateTimeKind.Utc).AddTicks(7845), new DateTime(2026, 2, 27, 7, 36, 24, 99, DateTimeKind.Utc).AddTicks(7845) });

            migrationBuilder.UpdateData(
                table: "Capabilities",
                keyColumn: "Id",
                keyValue: new Guid("a1b2c3d4-0011-0000-0000-000000000001"),
                columns: new[] { "CreatedAt", "UpdatedAt" },
                values: new object[] { new DateTime(2026, 2, 27, 7, 36, 24, 99, DateTimeKind.Utc).AddTicks(7845), new DateTime(2026, 2, 27, 7, 36, 24, 99, DateTimeKind.Utc).AddTicks(7845) });
        }
    }
}
