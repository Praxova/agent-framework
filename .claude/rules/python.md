---
paths:
  - "agent/**"
  - "tool-server/python/**"
  - "connectors/**"
---
# Python rules

- Python `>=3.10` (containers: 3.12). One root venv: `python3 -m venv .venv && .venv/bin/pip install -e "agent[dev]" -e tool-server/python`. Never use system pip.
- Run tests per package from its directory: `(cd agent && ../.venv/bin/python -m pytest)` and `(cd tool-server/python && ../../.venv/bin/python -m pytest)`. `agent` uses `asyncio_mode = "auto"` and `testpaths = ["tests"]`; some modules also have `tests/` beside the code. Baseline: 88 passed / 8 skipped and 66 passed.
- Style the code actually follows: type hints on public functions, Pydantic models for data structures (`runtime/models.py` uses `Field(alias="camelCase")` because the portal API is camelCase), Google-style docstrings, `logging.getLogger(__name__)`. Formatting and linting are **ruff only** (root `ruff.toml`: line length 100, rules E,F,I,UP,B; `black` is gone). A PostToolUse hook runs `ruff format` on edited `.py` files, and pre-commit/CI run `ruff check` and `ruff format --check`. Keep `ruff check` at zero; fix new violations rather than adding ignores.
- Agent workflow runtime: executors live in `agent/src/agent/runtime/executors/` (subclass `BaseStepExecutor`, `step_type` property, `async execute(step, context, rulesets) -> StepResult`, registered in `registry.py`). `ExecuteExecutor` calls the tool server over mTLS with an operation token; do not add paths that bypass the portal's authorization call.
- Griptape is 1.x (`pyproject` requires `>=1.8.0`). Imports: `from griptape.drivers.prompt.openai import OpenAiChatPromptDriver` (also used for the local llama.cpp server), `...prompt.anthropic import AnthropicPromptDriver`, `griptape.utils.decorators.activity` for tool methods. Drivers are created by `agent/src/agent/runtime/integrations/driver_factory.py` from portal config (ids pinned by `contracts/llm-provider-ids.json`); the agent never reads LLM provider keys from files.
- The agent holds no production credentials: no AD/ServiceNow secrets in code, config or test fixtures. Test fixtures use obvious placeholders (gitleaks allowlists only two specific fixture files).
- Secrets and tokens must not appear in log lines (`logger.debug(f"... {params}")` has bitten us: don't log request bodies that can contain passwords).
