"""The agent export is served only to the agent's own API key: the loader must send it."""

import httpx
import pytest

from agent.runtime import config_loader as config_loader_module
from agent.runtime.config_loader import ConfigLoader, ConfigurationError

PLACEHOLDER_KEY = "prx_test_placeholder"


@pytest.fixture
def portal(monkeypatch):
    """Route the loader's httpx client to a fake portal and record the requests it sends."""
    seen: list[httpx.Request] = []
    state = {"status": 403}

    def handler(request: httpx.Request) -> httpx.Response:
        seen.append(request)
        return httpx.Response(state["status"], json={"error": "denied"})

    real_client = httpx.AsyncClient

    def client_factory(*args, **kwargs):
        kwargs["transport"] = httpx.MockTransport(handler)
        return real_client(*args, **kwargs)

    monkeypatch.setattr(config_loader_module.httpx, "AsyncClient", client_factory)
    return seen, state


async def test_export_request_carries_the_api_key(portal):
    seen, _ = portal
    loader = ConfigLoader(
        "https://portal.example.test:5001", "helpdesk-01", api_key=PLACEHOLDER_KEY
    )

    with pytest.raises(ConfigurationError):
        await loader.load()

    assert seen[0].url.path == "/api/agents/by-name/helpdesk-01/export"
    assert seen[0].headers["X-API-Key"] == PLACEHOLDER_KEY


@pytest.mark.parametrize(
    ("status", "hint"),
    [(401, "set PRAXOVA_API_KEY"), (403, "does not belong to agent 'helpdesk-01'")],
)
async def test_refused_export_says_why(portal, status, hint):
    _, state = portal
    state["status"] = status
    loader = ConfigLoader("https://portal.example.test:5001", "helpdesk-01")

    with pytest.raises(ConfigurationError) as excinfo:
        await loader.load()

    assert f"HTTP {status}" in str(excinfo.value)
    assert hint in str(excinfo.value)
