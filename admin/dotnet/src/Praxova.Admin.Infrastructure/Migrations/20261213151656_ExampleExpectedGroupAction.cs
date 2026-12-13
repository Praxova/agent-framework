using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace Praxova.Admin.Infrastructure.Migrations
{
    /// <inheritdoc />
    public partial class ExampleExpectedGroupAction : Migration
    {
        /// <inheritdoc />
        protected override void Up(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.AddColumn<string>(
                name: "ExpectedGroupAction",
                table: "Examples",
                type: "TEXT",
                maxLength: 20,
                nullable: true);
        }

        /// <inheritdoc />
        protected override void Down(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.DropColumn(
                name: "ExpectedGroupAction",
                table: "Examples");
        }
    }
}
