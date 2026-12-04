---
name: add-capability
description: Add a tool-server capability end to end (portal capability provider, tool-server endpoint and CapabilityEndpointMap entry, agent execute.py mapping, tests, docs), following how ad-password-reset / ad-group-add are wired. Use when asked to add or change a capability.
argument-hint: "<capability-id>"
---
# Add a capability (e.g. `ad-group-add`)

Capability ids are kebab-case names (`ad-password-reset`). **Read the ADRs/rules first** (`.claude/rules/security.md`, ADR-016): the agent reaches the tool server only via mTLS + a portal-issued operation token scoped to `capability + target + tool-server URL`. Adding a capability widens what the agent can do: confirm whether it needs an `Approval` step in the workflow, and consider an ADR (see `/new-adr` for the number) for anything destructive.

The wiring has **five places that must agree** (verified against `ad-password-reset`, `ad-group-add`, `ntfs-permission-grant`). Use an existing capability as the template and diff your result against it:

1. **Portal capability provider**: `admin/dotnet/src/Praxova.Admin.Infrastructure/Providers/Capabilities/<Name>CapabilityProvider.cs`, a class deriving `BaseCapabilityProvider` that sets `CapabilityId`, `Version`, `Category`, `DisplayName`, `Description`, `RequiresServiceAccount`, `RequiredProviders` (e.g. `windows-ad`), `Dependencies`, `ValidateConfiguration`, `GetConfigurationSchema` (copy `AdGroupAddCapabilityProvider.cs`). **Register it** in `Praxova.Admin.Infrastructure/DependencyInjection.cs` (`services.AddSingleton<ICapabilityProvider, ...>`, next to the others). The authorization endpoint (`Web/Endpoints/AuthzEndpoints.cs`) rejects capabilities that do not exist.
2. **Tool-server service + models**: add the operation to the service interface/implementation in `tool-server/dotnet/src/Praxova.ToolServer/Services/` (`IActiveDirectoryService` / `IFilePermissionService` / ...), request/response records in `Models/Requests` and `Models/Responses`. Never log request bodies containing secrets.
3. **Tool-server route + token map**: add the minimal-API route in `Program.cs` (`api.MapPost("/<area>/<action>", ...)` under `/api/v1`) **and** the entry in `appsettings.json` → `...CapabilityEndpointMap` (`"<capability-id>": ["/api/v1/<area>/<action>"]`). `OperationTokenValidator` rejects a token whose capability does not map to the called path.
4. **Agent**: add `"<capability-id>": ("POST", "/api/v1/<area>/<action>")` to `endpoint_map` in `agent/src/agent/runtime/executors/execute.py` and, in the same method, the `target`/`target_type` extraction (`user` or `path`) used for the operation token. Only add a Griptape tool in `agent/src/agent/tools/` if a legacy handler needs it.
5. **Tests + docs**: a service test in `tool-server/dotnet/tests/Praxova.ToolServer.Tests/Services/`, agent test under `agent/tests/runtime/` (see `conftest.py`, which lists capabilities), portal tests if validation logic was added; update `docs/ARCHITECTURE.md` (capability list), `docs/README.md` if an ADR was added, and the workflow seeder (`Data/Seeding/WorkflowSeeder.cs`) only if a default workflow should use it.

**Known drift to avoid repeating:** `ad-account-unlock` exists in the tool-server `CapabilityEndpointMap` but has no portal provider or agent mapping. After the change, grep for the new id across `admin/`, `tool-server/`, `agent/` and confirm it appears in all five places. Then run `/verify`.
