"""Contract: the agent's driver factories accept exactly the provider ids in
contracts/llm-provider-ids.json (the same list the portal's .NET ProviderContractTests asserts)."""

import json
from pathlib import Path

import pytest

from agent.config.admin_client import LlmProviderConfig
from agent.drivers.factory import DriverFactory
from agent.runtime.integrations import driver_factory as runtime_factory
from agent.runtime.integrations.driver_factory import DriverFactoryError, create_prompt_driver
from agent.runtime.models import ProviderExportInfo

CONTRACT = Path(__file__).resolve().parents[2] / "contracts" / "llm-provider-ids.json"
IDS = sorted(json.loads(CONTRACT.read_text())["llmProviderIds"])

# Minimal valid config per id so that driver construction itself succeeds (no network calls).
CONFIG = {
    "llm-llamacpp": ({"model": "m", "base_url": "https://llm:8443/v1"}, {}),
    "llm-openai": ({"model": "gpt-4"}, {"api_key": "placeholder-not-a-key"}),
    "llm-anthropic": ({"model": "claude-x"}, {"api_key": "placeholder-not-a-key"}),
    "llm-azure-openai": (
        {"model": "gpt-4", "endpoint": "https://example.openai.azure.com", "deployment_name": "d"},
        {"api_key": "placeholder-not-a-key"},
    ),
}


def test_contract_file_is_sorted_unique_and_complete():
    assert IDS == sorted(set(IDS))
    assert set(IDS) == set(CONFIG), "add a CONFIG entry for every contract id"


def test_runtime_factory_supported_set_equals_contract():
    assert set(runtime_factory.SUPPORTED_PROVIDER_IDS) == set(IDS)


@pytest.mark.parametrize("provider_id", IDS)
def test_runtime_factory_accepts_every_contract_id(provider_id):
    config, creds = CONFIG[provider_id]
    driver = create_prompt_driver(
        ProviderExportInfo(provider_type=provider_id, config=config), resolved_credentials=creds
    )
    assert driver is not None


@pytest.mark.parametrize("provider_id", IDS)
def test_legacy_factory_accepts_every_contract_id(provider_id):
    config, creds = CONFIG[provider_id]
    driver = DriverFactory.create_driver(
        LlmProviderConfig(
            service_account_id="1",
            service_account_name="t",
            provider_type=provider_id,
            account_type="x",
            config=config,
            credentials=creds,
        )
    )
    assert driver is not None


@pytest.mark.parametrize("provider_id", ["llm-ollama", "llm-local", "llm-bedrock", "llm-nope"])
def test_ids_outside_contract_are_rejected(provider_id):
    with pytest.raises(DriverFactoryError):
        create_prompt_driver(ProviderExportInfo(provider_type=provider_id, config={"model": "m"}))
    with pytest.raises(ValueError):
        DriverFactory.create_driver(
            LlmProviderConfig("1", "t", provider_id, "x", {"model": "m"}, {})
        )
