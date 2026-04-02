"""Portal API client for the Certificate Discovery Agent.

Handles communication with the Praxova admin portal for:
- Fetching scan targets due for scanning
- Fetching credentials for authenticated targets (vCenter SSH)
- Recording scan results
- Bulk-upserting discovered certificates
"""

from __future__ import annotations

import logging
from datetime import datetime, timezone

import httpx

logger = logging.getLogger(__name__)


class CertPortalClient:
    """HTTP client for cert agent <-> portal communication."""

    def __init__(self, portal_url: str, api_key: str = ""):
        self.portal_url = portal_url.rstrip("/")
        self._api_key = api_key
        self._client: httpx.AsyncClient | None = None

    def _ensure_client(self) -> httpx.AsyncClient:
        if self._client is None or self._client.is_closed:
            headers: dict[str, str] = {"User-Agent": "PraxovaCertAgent/1.0"}
            if self._api_key:
                headers["X-API-Key"] = self._api_key
            self._client = httpx.AsyncClient(headers=headers, timeout=30.0, verify=False)
        return self._client

    async def close(self):
        if self._client and not self._client.is_closed:
            await self._client.aclose()
            self._client = None

    # ── Scan Targets ──────────────────────────────────────────

    async def get_due_targets(self) -> list[dict]:
        """Fetch scan targets that are due for scanning.

        Returns list of scan target dicts from GET /api/scan-targets/due
        """
        client = self._ensure_client()
        try:
            response = await client.get(f"{self.portal_url}/api/scan-targets/due")
            response.raise_for_status()
            return response.json()
        except Exception as e:
            logger.error(f"Failed to fetch due scan targets: {e}")
            return []

    async def get_target_by_id(self, target_id: str) -> dict | None:
        """Fetch a single scan target by ID."""
        client = self._ensure_client()
        try:
            response = await client.get(f"{self.portal_url}/api/scan-targets/{target_id}")
            response.raise_for_status()
            return response.json()
        except Exception as e:
            logger.error(f"Failed to fetch scan target {target_id}: {e}")
            return None

    # ── Credentials ──────────────────────────────────────────

    async def get_credentials(self, service_account_id: str) -> dict | None:
        """Fetch decrypted credentials for a service account.

        Used for vCenter targets that need SSH authentication.
        Returns dict with credential fields, or None on failure.
        """
        client = self._ensure_client()
        try:
            response = await client.get(
                f"{self.portal_url}/api/credentials/{service_account_id}"
            )
            if response.status_code == 404:
                logger.warning(f"Service account {service_account_id} not found")
                return None
            response.raise_for_status()
            return response.json()
        except Exception as e:
            logger.error(f"Failed to fetch credentials for {service_account_id}: {e}")
            return None

    # ── Scan Results ─────────────────────────────────────────

    async def create_scan_result(
        self, scan_target_id: str, agent_name: str
    ) -> str | None:
        """Create a scan result record (status=Running). Returns the result ID."""
        client = self._ensure_client()
        try:
            payload = {
                "scan_target_id": scan_target_id,
                "started_at": datetime.now(timezone.utc).isoformat(),
                "status": "Running",
                "executed_by_agent": agent_name,
            }
            response = await client.post(
                f"{self.portal_url}/api/scan-results", json=payload
            )
            response.raise_for_status()
            data = response.json()
            return data.get("id")
        except Exception as e:
            logger.error(f"Failed to create scan result: {e}")
            return None

    async def update_scan_result(
        self,
        result_id: str,
        status: str,
        certs_discovered: int = 0,
        certs_changed: int = 0,
        certs_expiring: int = 0,
        certs_new: int = 0,
        error_message: str | None = None,
        duration_ms: int = 0,
    ):
        """Update a scan result record with completion data."""
        client = self._ensure_client()
        try:
            payload = {
                "completed_at": datetime.now(timezone.utc).isoformat(),
                "status": status,
                "certs_discovered": certs_discovered,
                "certs_changed": certs_changed,
                "certs_expiring": certs_expiring,
                "certs_new": certs_new,
                "error_message": error_message,
                "duration_ms": duration_ms,
            }
            response = await client.put(
                f"{self.portal_url}/api/scan-results/{result_id}", json=payload
            )
            response.raise_for_status()
        except Exception as e:
            logger.error(f"Failed to update scan result {result_id}: {e}")

    # ── Cert Inventory ───────────────────────────────────────

    async def bulk_upsert_certs(
        self, scan_target_id: str, certificates: list[dict]
    ) -> dict | None:
        """Bulk-upsert discovered certificates for a scan target.

        Returns {"inserted": N, "updated": N, "stale": N} or None on failure.
        """
        client = self._ensure_client()
        try:
            payload = {
                "scan_target_id": scan_target_id,
                "certificates": certificates,
            }
            response = await client.post(
                f"{self.portal_url}/api/cert-inventory/bulk-upsert", json=payload
            )
            response.raise_for_status()
            return response.json()
        except Exception as e:
            logger.error(f"Failed to bulk-upsert certs for target {scan_target_id}: {e}")
            return None

    # ── Heartbeat ────────────────────────────────────────────

    async def send_heartbeat(self, agent_name: str, status: str, stats: dict):
        """Send agent heartbeat to portal."""
        client = self._ensure_client()
        try:
            payload = {
                "agentName": agent_name,
                "status": status,
                "timestamp": datetime.now(timezone.utc).isoformat(),
                **stats,
            }
            response = await client.post(
                f"{self.portal_url}/api/agents/by-name/{agent_name}/runtime/heartbeat",
                json=payload,
            )
            if response.status_code < 400:
                logger.debug("Heartbeat sent")
        except Exception as e:
            logger.debug(f"Heartbeat failed: {e}")
