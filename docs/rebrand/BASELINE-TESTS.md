# Baseline test results (before the rebrand)

Recorded on the `pre-rebrand` tag, 2026-12-03. Later phases must match this: no new failures.

| Suite | Command | Result |
|---|---|---|
| Admin: Core.Tests | `dotnet test admin/dotnet/LucidAdmin.sln` | 2 passed |
| Admin: Infrastructure.Tests | same | 3 passed |
| Admin: Web.Tests | same | 6 passed |
| Tool server (.NET) | `dotnet test tool-server/dotnet/LucidToolServer.sln` | 23 passed |
| Python agent | `cd agent && ../.venv/bin/python -m pytest` | 88 passed, 8 skipped |
| Python tool server | `cd tool-server/python && ../../.venv/bin/python -m pytest` | 66 passed |

Failing tests at baseline: **none**.

Environment notes:
- The workstation has only the .NET 10 runtime. .NET tests were run with `DOTNET_ROLL_FORWARD=Major` so the net8.0 test hosts start.
- Python: root `.venv` (gitignored), `pip install -e agent -e tool-server/python`, plus pytest and pytest-asyncio.
