---
paths:
  - "admin/dotnet/**"
  - "tool-server/dotnet/**"
---
# .NET rules (admin portal + tool server)

- Target **net10.0**, `<Nullable>enable</Nullable>`, `<ImplicitUsings>enable</ImplicitUsings>`. No `TreatWarningsAsErrors`, no `.editorconfig`; don't add new warnings. Load certs with `X509CertificateLoader` (the obsolete `X509Certificate2` byte/path constructors are gone). Known and accepted: `CA1416` in the tool server (Windows-only APIs), `MUD0002`.
- Layout: `Praxova.Admin.Core` (entities, enums, interfaces, `SecretString`; no dependencies) → `Praxova.Admin.Infrastructure` (EF Core `PraxovaDbContext`, repositories, providers, `Credentials/`, `Services/`) → `Praxova.Admin.Web` (Blazor pages in `Components/Pages`, REST in `Endpoints/`). Namespaces mirror folders.
- REST = **minimal APIs**: one static class per area in `Web/Endpoints/` exposing `MapXxxEndpoints(this IEndpointRouteBuilder)` using `app.MapGroup("/api/...").WithTags(...)`, registered in `Program.cs`. No MVC controllers for new endpoints (`AccountController` is the one legacy exception). Records for request/response DTOs (`init`/positional).
- Register services/providers in `Infrastructure/DependencyInjection.cs` (capability providers: `services.AddSingleton<ICapabilityProvider, ...>`). Use `ILogger<T>` and `IOptions<T>`/`IConfiguration`; XML doc comments on public interfaces.
- **Secrets:** wrap in `SecretString`; never log, interpolate or serialize them (`SecretStringJsonConverter` redacts). Credentials are read through `CredentialService`, which needs an unsealed store (`ISealManager`).
- **EF Core migrations** live in `Infrastructure/Migrations` (`yyyyMMddHHmmss_Name`). Create from the Web project: `cd admin/dotnet/src/Praxova.Admin.Web && dotnet ef migrations add <Name> --project ../Praxova.Admin.Infrastructure` (needs `dotnet-ef`). Never edit an applied migration or its Designer/snapshot by hand; table names are stable (renames of C# types must not change tables). `Program.cs` runs `Database.Migrate()` on start. Test migrations against SQLite; the SQL Server provider is also referenced.
- Blazor/MudBlazor 8: pages in `Components/Pages` (`.razor` with `@code`), dialogs are `<MudDialog>` components opened via `IDialogService.ShowAsync<T>`; inject services, don't call `DbContext` from components when a service exists. `AuthorizeView`/policies come from `Web/Authorization`.
- **Tests:** xUnit (+ Moq, `Microsoft.EntityFrameworkCore.InMemory`, `Mvc.Testing`), one test project per layer under `admin/dotnet/tests/` and `tool-server/dotnet/tests/`; test classes named `XxxTests`, in-memory DbContext with `Guid.NewGuid()` database names. Run: `dotnet test admin/dotnet/Praxova.Admin.sln` and `dotnet test tool-server/dotnet/tests/Praxova.ToolServer.Tests` (the tool-server `.sln` includes WiX projects that only build on Windows).
- Tool server: capability → route map is `CapabilityEndpointMap` in `appsettings.json`, validated by `OperationTokenValidator`; keep it in sync with `Program.cs` routes and the agent (`/add-capability`). AD password changes use `DirectoryEntry.Invoke("SetPassword")` (see CLAUDE.md gotchas).
