"""ServiceNow auth failures name the account and its source, and credentials reload from the portal."""

from __future__ import annotations

import logging
from types import SimpleNamespace

import httpx
import pytest

from agent.runtime.integrations import servicenow_client as snc
from agent.runtime.integrations.servicenow_client import ServiceNowClient, ServiceNowCredentials
from agent.runtime.runner import AgentRunner

PLACEHOLDER_PASSWORD = "placeholder-not-a-real-password"


def _creds(username="praxova-integration", password=PLACEHOLDER_PASSWORD, source="the portal"):
    return ServiceNowCredentials(
        instance_url="https://dev0.service-now.example",
        username=username,
        password=password,
        source=source,
    )


def _patch_transport(monkeypatch, status: int):
    def handler(request: httpx.Request) -> httpx.Response:
        return httpx.Response(status, json={"error": {"message": "nope"}})

    real = httpx.AsyncClient

    def factory(*args, **kwargs):
        kwargs["transport"] = httpx.MockTransport(handler)
        return real(*args, **kwargs)

    monkeypatch.setattr(snc.httpx, "AsyncClient", factory)


@pytest.mark.parametrize("status", [401, 403])
async def test_auth_failure_names_user_and_source_but_not_password(monkeypatch, caplog, status):
    _patch_transport(monkeypatch, status)
    client = ServiceNowClient(_creds())
    with caplog.at_level(logging.ERROR):
        assert await client.poll_queue("Helpdesk") == []
    text = caplog.text
    assert f"HTTP {status}" in text
    assert "'praxova-integration'" in text
    assert "credentials from the portal" in text
    assert PLACEHOLDER_PASSWORD not in text
    assert client.auth_failed


async def test_other_errors_do_not_flag_auth(monkeypatch, caplog):
    _patch_transport(monkeypatch, 500)
    client = ServiceNowClient(_creds())
    with caplog.at_level(logging.ERROR):
        await client.poll_queue("Helpdesk")
    assert "Failed to poll ServiceNow" in caplog.text
    assert not client.auth_failed


def test_credentials_repr_hides_password():
    assert PLACEHOLDER_PASSWORD not in repr(_creds())


def test_update_credentials_reports_changes():
    client = ServiceNowClient(_creds())
    client.auth_failed = True
    assert not client.update_credentials(_creds())
    assert not client.auth_failed
    assert client.update_credentials(_creds(username="other-user"))
    assert client.credentials.username == "other-user"


class _FakeLoader:
    def __init__(self, creds: dict[str, str], source: str):
        self._creds = creds
        self.last_credential_source = source
        self.loads = 0
        self.export = SimpleNamespace(
            service_now=SimpleNamespace(
                config={"instance_url": "https://dev0.service-now.example", "username": "cfg-user"}
            )
        )

    async def load(self):
        self.loads += 1
        return self.export

    async def get_servicenow_credentials(self):
        return dict(self._creds)


def _runner(loader, client):
    runner = AgentRunner.__new__(AgentRunner)
    runner._config_loader = loader
    runner._snow_client = client
    runner._engine = None
    runner._last_snow_credential_reload = 0.0
    return runner


async def test_reload_after_auth_failure_swaps_in_portal_credentials(caplog):
    client = ServiceNowClient(_creds(username="admin", source="environment variable fallback"))
    client.auth_failed = True
    loader = _FakeLoader({"username": "praxova-integration", "password": "x"}, "the portal")
    runner = _runner(loader, client)
    with caplog.at_level(logging.INFO):
        await runner._maybe_reload_servicenow_credentials()
    assert client.credentials.username == "praxova-integration"
    assert "the portal; username from stored credentials" in client.credentials.source
    assert "now using user 'praxova-integration'" in caplog.text
    assert not client.auth_failed

    # Rate limited: a second failure within a minute does not fetch again.
    client.auth_failed = True
    await runner._maybe_reload_servicenow_credentials()
    assert loader.loads == 1


async def test_reload_falls_back_to_config_username():
    client = ServiceNowClient(_creds())
    client.auth_failed = True
    loader = _FakeLoader({"password": "x"}, "the portal")
    await _runner(loader, client)._maybe_reload_servicenow_credentials()
    assert client.credentials.username == "cfg-user"
    assert "username from service account config" in client.credentials.source


async def test_no_reload_without_auth_failure():
    client = ServiceNowClient(_creds())
    loader = _FakeLoader({"username": "u", "password": "p"}, "the portal")
    await _runner(loader, client)._maybe_reload_servicenow_credentials()
    assert loader.loads == 0
