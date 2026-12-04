"""Certificate Discovery Agent — main scan loop.

Fetches scan targets from the portal, calls the cert tool server for each,
and bulk-upserts discovered certificates back to the portal.
"""

from __future__ import annotations

import asyncio
import logging
import os
import signal
import time

import httpx

from .portal_client import CertPortalClient

logger = logging.getLogger(__name__)


class CertScanRunner:
    """Main loop for the certificate discovery agent."""

    def __init__(
        self,
        portal_url: str,
        agent_name: str,
        scan_interval: int = 3600,
        heartbeat_interval: int = 60,
    ):
        self.portal_url = portal_url
        self.agent_name = agent_name
        self.scan_interval = scan_interval
        self.heartbeat_interval = heartbeat_interval

        api_key = os.environ.get("PRAXOVA_API_KEY", "")
        self._portal = CertPortalClient(portal_url, api_key=api_key)

        self._tool_server_url = os.environ.get(
            "CERT_TOOL_SERVER_URL", "http://cert-tool-server:8444"
        )
        self._tool_api_key = os.environ.get("CERT_TOOL_API_KEY", "")
        self._tool_client: httpx.AsyncClient | None = None

        self._running = True
        self._scans_completed = 0
        self._scans_failed = 0
        self._certs_discovered = 0
        self._last_heartbeat = 0.0

    def _tool_auth_headers(self) -> dict[str, str]:
        """Headers for cert tool server requests."""
        headers: dict[str, str] = {}
        if self._tool_api_key:
            headers["X-API-Key"] = self._tool_api_key
        return headers

    def _ensure_tool_client(self) -> httpx.AsyncClient:
        """Get or create the httpx client for the cert tool server."""
        if self._tool_client is None or self._tool_client.is_closed:
            self._tool_client = httpx.AsyncClient(timeout=180.0)
        return self._tool_client

    async def _shutdown(self):
        """Graceful shutdown."""
        logger.info("Shutting down cert agent...")
        self._running = False
        await self._portal.close()
        if self._tool_client and not self._tool_client.is_closed:
            await self._tool_client.aclose()

    async def run(self):
        """Main scan loop."""
        loop = asyncio.get_event_loop()
        for sig in (signal.SIGINT, signal.SIGTERM):
            loop.add_signal_handler(sig, lambda: asyncio.create_task(self._shutdown()))

        logger.info(
            f"Cert agent '{self.agent_name}' running — "
            f"scan interval {self.scan_interval}s, "
            f"tool server {self._tool_server_url}"
        )

        while self._running:
            try:
                # Send heartbeat if due
                await self._maybe_heartbeat()

                # Fetch targets due for scanning
                targets = await self._portal.get_due_targets()
                if targets:
                    logger.info(f"Found {len(targets)} target(s) due for scanning")
                    for target in targets:
                        if not self._running:
                            break
                        await self._execute_scan(target)
                else:
                    logger.debug("No scan targets due")

                # Send heartbeat after scan cycle
                await self._send_heartbeat()

            except Exception as e:
                logger.error(f"Scan cycle error: {e}", exc_info=True)

            # Sleep in small increments for responsive shutdown
            for _ in range(self.scan_interval):
                if not self._running:
                    break
                await asyncio.sleep(1)

        logger.info("Cert agent stopped")

    async def _maybe_heartbeat(self):
        """Send heartbeat if enough time has passed."""
        now = time.monotonic()
        if now - self._last_heartbeat >= self.heartbeat_interval:
            await self._send_heartbeat()

    async def _send_heartbeat(self):
        """Send heartbeat to portal."""
        await self._portal.send_heartbeat(
            self.agent_name,
            status="healthy",
            stats={
                "scansCompleted": self._scans_completed,
                "scansFailed": self._scans_failed,
                "certsDiscovered": self._certs_discovered,
            },
        )
        self._last_heartbeat = time.monotonic()

    # ── Scan Execution ───────────────────────────────────────

    async def _execute_scan(self, target: dict):
        """Execute a certificate scan against a single target."""
        target_id = target["id"]
        target_name = target["name"]
        target_type = target["target_type"]
        host = target["host"]
        port = target.get("port", 443)

        logger.info(f"Scanning target '{target_name}' ({target_type}: {host}:{port})")

        # Create scan result record (status=Running)
        result_id = await self._portal.create_scan_result(target_id, self.agent_name)

        start = time.monotonic()

        try:
            if target_type == "TlsEndpoint":
                certs = await self._scan_tls_endpoint(host, port, target)
            elif target_type == "VCenterAppliance":
                certs = await self._scan_vcenter(host, target)
            else:
                logger.warning(f"Unsupported target type: {target_type}")
                if result_id:
                    elapsed = int((time.monotonic() - start) * 1000)
                    await self._portal.update_scan_result(
                        result_id,
                        "Failed",
                        error_message=f"Unsupported target type: {target_type}",
                        duration_ms=elapsed,
                    )
                return

            elapsed = int((time.monotonic() - start) * 1000)

            if certs is None:
                if result_id:
                    await self._portal.update_scan_result(
                        result_id,
                        "Failed",
                        error_message="Scan returned no results",
                        duration_ms=elapsed,
                    )
                return

            # Bulk-upsert to portal
            upsert_result = await self._portal.bulk_upsert_certs(target_id, certs)

            # Update scan result
            if result_id:
                inserted = upsert_result.get("inserted", 0) if upsert_result else 0
                updated = upsert_result.get("updated", 0) if upsert_result else 0
                expiring = sum(
                    1 for c in certs if c.get("health_status") in ("Expiring", "expiring")
                )
                await self._portal.update_scan_result(
                    result_id,
                    "Completed",
                    certs_discovered=len(certs),
                    certs_new=inserted,
                    certs_changed=updated,
                    certs_expiring=expiring,
                    duration_ms=elapsed,
                )

            self._scans_completed += 1
            self._certs_discovered += len(certs)
            logger.info(
                f"Scan of '{target_name}' complete: {len(certs)} certs found "
                f"({inserted} new, {updated} updated) in {elapsed}ms"
            )

        except Exception as e:
            elapsed = int((time.monotonic() - start) * 1000)
            self._scans_failed += 1
            logger.error(f"Scan of '{target_name}' failed: {e}", exc_info=True)
            if result_id:
                await self._portal.update_scan_result(
                    result_id,
                    "Failed",
                    error_message=str(e)[:2000],
                    duration_ms=elapsed,
                )

    # ── Tool Server Calls ────────────────────────────────────

    async def _scan_tls_endpoint(self, host: str, port: int, target: dict) -> list[dict] | None:
        """Call cert tool server's TLS probe and return portal-format cert dicts."""
        client = self._ensure_tool_client()
        try:
            response = await client.post(
                f"{self._tool_server_url}/api/v1/tools/cert/probe",
                json={"host": host, "port": port},
                headers=self._tool_auth_headers(),
            )
            response.raise_for_status()
            data = response.json()
            detail = data.get("detail", {})

            if not detail.get("success"):
                logger.warning(f"TLS probe failed for {host}:{port}: {detail.get('error')}")
                return None

            return [self._map_tls_cert_to_portal(c) for c in detail.get("certificates", [])]

        except Exception as e:
            logger.error(f"TLS probe call failed for {host}:{port}: {e}")
            return None

    async def _scan_vcenter(self, host: str, target: dict) -> list[dict] | None:
        """Call cert tool server's vCenter scan and return portal-format cert dicts."""
        service_account_id = target.get("service_account_id")
        if not service_account_id:
            logger.error(f"vCenter target '{target['name']}' has no service account configured")
            return None

        creds = await self._portal.get_credentials(service_account_id)
        if not creds:
            logger.error(f"Failed to fetch credentials for vCenter target '{target['name']}'")
            return None

        password = creds.get("password", "")
        if not password:
            logger.error(f"No password in credentials for vCenter target '{target['name']}'")
            return None

        client = self._ensure_tool_client()
        try:
            response = await client.post(
                f"{self._tool_server_url}/api/v1/tools/cert/vcenter-scan",
                json={
                    "hostname": host,
                    "password": password,
                    "port": target.get("port", 22),
                },
                headers=self._tool_auth_headers(),
            )
            response.raise_for_status()
            data = response.json()
            detail = data.get("detail", {})

            if not detail.get("success"):
                logger.warning(f"vCenter scan failed for {host}: {detail.get('error')}")
                return None

            return [self._map_vcenter_cert_to_portal(c) for c in detail.get("certificates", [])]

        except Exception as e:
            logger.error(f"vCenter scan call failed for {host}: {e}")
            return None

    # ── Mapping Functions ────────────────────────────────────

    @staticmethod
    def _map_tls_cert_to_portal(cert: dict) -> dict:
        """Map TLS probe cert to portal bulk-upsert format."""
        return {
            "subject_cn": cert.get("subject_cn", ""),
            "subject_dn": cert.get("subject_dn", ""),
            "issuer_cn": cert.get("issuer_cn", ""),
            "issuer_dn": cert.get("issuer_dn", ""),
            "serial_number": cert.get("serial_number", ""),
            "thumbprint": cert.get("thumbprint", ""),
            "not_before": cert.get("not_before"),
            "not_after": cert.get("not_after"),
            "subject_alternative_names": ", ".join(cert.get("sans", [])),
            "key_algorithm": cert.get("key_algorithm"),
            "key_size_bits": cert.get("key_size_bits"),
            "signature_algorithm": cert.get("signature_algorithm"),
            "is_ca_certificate": cert.get("is_ca", False),
            "chain_depth": cert.get("chain_depth", 0),
            "chain_complete": cert.get("chain_complete", False),
            "usage_category": "generic-tls",
            "health_status": cert.get("health_status", "Unknown"),
            "days_until_expiry": cert.get("days_until_expiry", 0),
            "raw_pem": cert.get("raw_pem"),
        }

    @staticmethod
    def _map_vcenter_cert_to_portal(cert: dict) -> dict:
        """Map vCenter scan cert to portal bulk-upsert format."""
        store_category_map = {
            "MACHINE_SSL_CERT": "machine-ssl",
            "STS_INTERNAL_SSL_CERT": "sts-signing",
            "TRUSTED_ROOTS": "vmca-root",
            "machine": "solution-user",
            "vsphere-webclient": "solution-user",
            "vpxd": "solution-user",
            "vpxd-extension": "solution-user",
            "data-encipherment": "data-encipherment",
            "BACKUP_STORE": "backup",
            "SMS": "solution-user",
        }
        store_name = cert.get("store_name", "")
        usage = store_category_map.get(store_name, "generic-tls")

        status = cert.get("status", "UNKNOWN")
        health_map = {
            "VALID": "Healthy",
            "EXPIRING_SOON": "Expiring",
            "EXPIRED": "Expired",
            "UNKNOWN": "Unknown",
        }

        # Use serial as thumbprint if available, else construct store:alias key
        serial = cert.get("serial_number", "")
        thumbprint = serial if serial else f"{store_name}:{cert.get('alias', '')}"

        return {
            "subject_cn": cert.get("subject", ""),
            "issuer_cn": cert.get("issuer", ""),
            "serial_number": serial,
            "thumbprint": thumbprint,
            "not_before": cert.get("not_before"),
            "not_after": cert.get("not_after"),
            "usage_category": usage,
            "health_status": health_map.get(status, "Unknown"),
            "days_until_expiry": cert.get("days_remaining") or 0,
            "metadata_json": f'{{"store": "{store_name}", "alias": "{cert.get("alias", "")}"}}',
        }


async def run_cert_agent(
    admin_portal_url: str,
    agent_name: str,
    scan_interval: int = 3600,
    heartbeat_interval: int = 60,
):
    """Entry point for the cert agent scan loop."""
    runner = CertScanRunner(
        portal_url=admin_portal_url,
        agent_name=agent_name,
        scan_interval=scan_interval,
        heartbeat_interval=heartbeat_interval,
    )
    await runner.run()
