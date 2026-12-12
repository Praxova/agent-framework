using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace Praxova.Admin.Infrastructure.Migrations
{
    /// <inheritdoc />
    public partial class UserSecurityStamp : Migration
    {
        /// <inheritdoc />
        protected override void Up(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.AddColumn<string>(
                name: "SecurityStamp",
                table: "Users",
                type: "TEXT",
                maxLength: 64,
                nullable: false,
                defaultValue: "");

            // Existing users get a random stamp. The login path also issues one when the
            // column is empty, so a row this misses still works (TD-019).
            if (migrationBuilder.ActiveProvider == "Microsoft.EntityFrameworkCore.SqlServer")
            {
                migrationBuilder.Sql(
                    "UPDATE Users SET SecurityStamp = LOWER(REPLACE(CONVERT(varchar(36), NEWID()), '-', '')) WHERE SecurityStamp = ''");
            }
            else
            {
                migrationBuilder.Sql(
                    "UPDATE Users SET SecurityStamp = lower(hex(randomblob(16))) WHERE SecurityStamp = ''");
            }
        }

        /// <inheritdoc />
        protected override void Down(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.DropColumn(
                name: "SecurityStamp",
                table: "Users");
        }
    }
}
