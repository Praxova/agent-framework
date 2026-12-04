"""Legacy-pipeline adapter: builds Griptape PromptDrivers from a ServiceAccount configuration.

Provider handling lives in one place, ``agent.runtime.integrations.driver_factory``; this adapter
only converts the legacy ``LlmProviderConfig`` shape. The old ``llm-local`` id (an early name for
llama.cpp that the portal never emitted) is gone: use ``llm-llamacpp``. The accepted ids are
listed in ``contracts/llm-provider-ids.json``.
"""

import logging

from griptape.drivers.prompt import BasePromptDriver

from agent.config.admin_client import LlmProviderConfig
from agent.runtime.integrations.driver_factory import (
    SUPPORTED_PROVIDER_IDS,
    DriverFactoryError,
)
from agent.runtime.integrations.driver_factory import (
    create_prompt_driver as _create_runtime_driver,
)
from agent.runtime.models import ProviderExportInfo

logger = logging.getLogger(__name__)


class DriverFactory:
    """Creates PromptDrivers for the legacy pipeline by delegating to the runtime factory.

    Supported provider ids: see ``SUPPORTED_PROVIDER_IDS`` (llm-llamacpp, llm-openai,
    llm-anthropic, llm-azure-openai).
    """

    SUPPORTED_PROVIDER_IDS = SUPPORTED_PROVIDER_IDS

    @staticmethod
    def create_driver(provider_config: LlmProviderConfig) -> BasePromptDriver:
        """Create a PromptDriver from Admin Portal provider configuration.

        Raises:
            ValueError: If the provider type is unsupported or the configuration is invalid.
        """
        provider = provider_config.provider_type.lower()
        logger.info(f"Creating PromptDriver for provider: {provider}")

        export = ProviderExportInfo(
            provider_type=provider,
            config=dict(provider_config.config),
        )
        try:
            return _create_runtime_driver(
                export, resolved_credentials=dict(provider_config.credentials)
            )
        except DriverFactoryError as e:
            raise ValueError(str(e)) from e


def create_prompt_driver(provider_config: LlmProviderConfig) -> BasePromptDriver:
    """Convenience function to create a PromptDriver."""
    return DriverFactory.create_driver(provider_config)
