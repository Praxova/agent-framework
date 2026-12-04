# Phase S4: Certificate Agent Wiring

## Context

This is Phase S4 of the Certificate Discovery Agent sprint. S1–S3 built the portal data model, the cert tool server (TLS probe + vCenter scan), and the docker-compose integration. This phase creates the **cert agent** — the scanning loop that ties everything together.

The cert agent is a **separate container using the same agent Docker image** but with a different entry point. It follows a simpler execution model than the helpdesk agent — no workflow engine, no classification, no ServiceNow polling. It just:
1. Fetches scan targets due for scanning from the portal
2. Calls the cert tool server for each target
3. Bulk-upserts discovered certs back to the portal
4. Sleeps and repeats

## Architecture

```
┌──────────────────────────────────────────────────────────────────────────┐
│  cert-agent-01 (same Docker image as helpdesk agent)                     │
│                                                                          │
│  docker-entrypoint.sh (CA trust bootstrap, portal wait — SHARED)         │
│  → python -m agent.cert_agent (NEW entry point)                          │
│                                                                          │
│  CertScanRunner.run()                                                    │
│    │                                                                     │
│    ├── CertPortalClient.get_due_targets() ─── GET /api/scan-targets/due  │
│    │                                                                     │
│    ├── For each target:                                                  │
│    │   ├── CertPortalClient.get_credentials() ── GET /api/credentials/…  │
│    │   ├── CertPortalClient.create_scan_result() ── POST /api/scan-results│
│    │   │                                                                 │
│    │   ├── (TlsEndpoint) ──► cert-tool-server:8444                       │
│    │   │     POST /api/v1/tools/cert/probe                               │
│    │   │                                                                 │
│    │   ├── (VCenterAppliance) ──► cert-tool-server:8444                  │
│    │   │     POST /api/v1/tools/cert/vcenter-scan                        │
│    │   │                                                                 │
│    │   ├── Map results → BulkUpsertRequest                               │
│    │   ├── CertPortalClient.bulk_upsert() ── POST /api/cert-inventory/…  │
│    │   └── CertPortalClient.update_scan_result() ── PUT /api/scan-results│
│    │                                                                     │
│    ├── Send heartbeat                                                    │
│    └── Sleep(scan_interval)                                              │
└──────────────────────────────────────────────────────────────────────────┘
```

## File Locations

- Agent codebase: `/home/alton/Documents/lucid-it-agent/agent/`
- Agent source: `agent/src/agent/`
- Existing runner: `agent/src/agent/runtime/runner.py` (reference for heartbeat/portal client patterns)
- Docker entrypoint: `agent/docker-entrypoint.sh`
- Docker compose: `/home/alton/Documents/lucid-it-agent/docker-compose.yml`

## Task 1: Create cert_agent Package

Create `agent/src/agent/cert_agent/` with these files:

```
agent/src/agent/cert_agent/
├── __init__.py
├── __main__.py
├── cli.py
├── runner.py
└── portal_client.py
```

## Task 2: `__init__.py`

```python
"""Praxova Certificate Discovery Agent."""
```

## Task 3: `__main__.py`

```python
"""Entry point: python -m agent.cert_agent"""

import sys
from agent.cert_agent.cli import main

sys.exit(main())
```

## Task 4: `cli.py`

Follow the pattern from `agent/src/agent/runtime/cli.py`. Read that file first.

Create a CLI entry point that:
- Loads `.env`
- Parses args: `--admin-url`, `--agent-name`, `--scan-interval` (default 3600 = 1 hour), `--heartbeat-interval`, `--log-level`, `--dry-run`
- Also reads from env vars: `ADMIN_PORTAL_URL`, `AGENT_NAME`, `SCAN_INTERVAL`, `HEARTBEAT_INTERVAL`, `LOG_LEVEL`
- Calls `run_cert_agent()` from `runner.py`

## Task 5: `portal_client.py` — Portal API Client for Cert Agent

This is a focused HTTP client for the cert-agent-specific portal endpoints. It reuses the auth pattern from the existing agent (API key via `X-API-Key` header).

**Read `agent/src/agent/runtime/runner.py`** for the httpx client patterns (`_ensure_portal_client`, `_get_auth_headers`).

```python
"""Portal API client for the Certificate Discovery Agent.

Handles communication with the Praxova admin portal for:
- Fetching scan targets due for scanning
- Fetching credentials for authenticated targets (vCenter SSH)
- Recording scan results
- Bulk-upserting discovered certificates
"""

from __future__ import annotations

import logging
from datetime import datetime
from typing import Any

import httpx

logger = logging.getLogger(__name__)


class CertPortalClient:
    """HTTP client for cert agent ↔ portal communication."""

    def __init__(self, portal_url: str, api_key: str = ""):
        self.portal_url = portal_url.rstrip("/")
        self._api_key = api_key
        self._client: httpx.AsyncClient | None = None

    def _ensure_client(self) -> httpx.AsyncClient:
        if self._client is None or self._client.is_closed:
            headers: dict[str, str] = {"User-Agent": "PraxovaCertAgent/1.0"}
            if self._api_key:
                headers["X-API-Key"] = self._api_key
            self._client = httpx.AsyncClient(headers=headers, timeout=30.0)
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
            response = await client.get(f"{self.portal_url}/api/credentials/{service_account_id}")
            if response.status_code == 404:
                logger.warning(f"Service account {service_account_id} not found")
                return None
            response.raise_for_status()
            return response.json()
        except Exception as e:
            logger.error(f"Failed to fetch credentials for {service_account_id}: {e}")
            return None

    # ── Scan Results ─────────────────────────────────────────

    async def create_scan_result(self, scan_target_id: str, agent_name: str) -> str | None:
        """Create a scan result record (status=Running). Returns the result ID."""
        client = self._ensure_client()
        try:
            payload = {
                "scanTargetId": scan_target_id,
                "startedAt": datetime.utcnow().isoformat(),
                "status": "Running",
                "executedByAgent": agent_name,
            }
            response = await client.post(f"{self.portal_url}/api/scan-results", json=payload)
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
                "completedAt": datetime.utcnow().isoformat(),
                "status": status,
                "certsDiscovered": certs_discovered,
                "certsChanged": certs_changed,
                "certsExpiring": certs_expiring,
                "certsNew": certs_new,
                "errorMessage": error_message,
                "durationMs": duration_ms,
            }
            response = await client.put(
                f"{self.portal_url}/api/scan-results/{result_id}", json=payload
            )
            response.raise_for_status()
        except Exception as e:
            logger.error(f"Failed to update scan result {result_id}: {e}")

    # ── Cert Inventory ───────────────────────────────────────

    async def bulk_upsert_certs(self, scan_target_id: str, certificates: list[dict]) -> dict | None:
        """Bulk-upsert discovered certificates for a scan target.

        Returns {"inserted": N, "updated": N, "stale": N} or None on failure.
        """
        client = self._ensure_client()
        try:
            payload = {
                "scanTargetId": scan_target_id,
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
                "timestamp": datetime.utcnow().isoformat(),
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
```

## Task 6: `runner.py` — CertScanRunner

This is the main loop. **Read `agent/src/agent/runtime/runner.py`** for patterns (signal handling, heartbeat timing, graceful shutdown).

The runner should:
1. Initialize portal client and httpx client for tool server calls
2. Enter scan loop:
   a. Check if agent is enabled (same pattern as helpdesk agent)
   b. Fetch due scan targets from portal
   c. For each target, execute the scan (see scan execution below)
   d. Send heartbeat
   e. Sleep for `scan_interval` seconds
3. Handle SIGINT/SIGTERM for graceful shutdown

**Scan execution for each target:**

```python
async def _execute_scan(self, target: dict):
    """Execute a certificate scan against a single target."""
    target_id = target["id"]
    target_name = target["name"]
    target_type = target["targetType"]  # "TlsEndpoint" or "VCenterAppliance"
    host = target["host"]
    port = target.get("port", 443)

    logger.info(f"Scanning target '{target_name}' ({target_type}: {host}:{port})")

    # Create scan result record (status=Running)
    result_id = await self._portal.create_scan_result(target_id, self.agent_name)

    import time

    start = time.monotonic()

    try:
        if target_type == "TlsEndpoint":
            certs = await self._scan_tls_endpoint(host, port, target)
        elif target_type == "VCenterAppliance":
            certs = await self._scan_vcenter(host, target)
        else:
            logger.warning(f"Unsupported target type: {target_type}")
            # Update scan result as failed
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
            # Scan failed — error already logged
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
            expiring = sum(1 for c in certs if c.get("healthStatus") in ("Expiring", "expiring"))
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
```

**Calling the cert tool server:**

The cert agent calls the cert tool server directly via httpx (not through the CapabilityRouter for now — the tool server URL is configured via `CERT_TOOL_SERVER_URL` env var). This is a sprint pragmatism. The CapabilityRouter integration can be added later when the cert-endpoint-probe and vcenter-cert-scan capabilities are registered in the portal.

```python
async def _scan_tls_endpoint(self, host: str, port: int, target: dict) -> list[dict] | None:
    """Call cert tool server's TLS probe and return portal-format cert dicts."""
    try:
        response = await self._tool_client.post(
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

        # Map tool server response to portal bulk-upsert format
        return [self._map_tls_cert_to_portal(c) for c in detail.get("certificates", [])]

    except Exception as e:
        logger.error(f"TLS probe call failed for {host}:{port}: {e}")
        return None


async def _scan_vcenter(self, host: str, target: dict) -> list[dict] | None:
    """Call cert tool server's vCenter scan and return portal-format cert dicts."""
    # Get SSH credentials from portal
    service_account_id = target.get("serviceAccountId")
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

    try:
        response = await self._tool_client.post(
            f"{self._tool_server_url}/api/v1/tools/cert/vcenter-scan",
            json={"hostname": host, "password": password, "port": target.get("port", 22)},
            headers=self._tool_auth_headers(),
        )
        response.raise_for_status()
        data = response.json()
        detail = data.get("detail", {})

        if not detail.get("success"):
            logger.warning(f"vCenter scan failed for {host}: {detail.get('error')}")
            return None

        # Map tool server response to portal bulk-upsert format
        return [self._map_vcenter_cert_to_portal(c) for c in detail.get("certificates", [])]

    except Exception as e:
        logger.error(f"vCenter scan call failed for {host}: {e}")
        return None
```

**Mapping functions — tool server response → portal bulk-upsert format:**

The portal's `POST /api/cert-inventory/bulk-upsert` expects certs matching the `DiscoveredCertificate` entity fields. Read the S1 prompt or `CertInventoryEndpoints.cs` to see the exact field names expected in the bulk-upsert request body.

For TLS probe results (from `CertProbeResponse.certificates`):
```python
def _map_tls_cert_to_portal(self, cert: dict) -> dict:
    return {
        "subjectCN": cert.get("subject_cn", ""),
        "subjectDN": cert.get("subject_dn", ""),
        "issuerCN": cert.get("issuer_cn", ""),
        "issuerDN": cert.get("issuer_dn", ""),
        "serialNumber": cert.get("serial_number", ""),
        "thumbprint": cert.get("thumbprint", ""),
        "notBefore": cert.get("not_before"),
        "notAfter": cert.get("not_after"),
        "subjectAlternativeNames": ", ".join(cert.get("sans", [])),
        "keyAlgorithm": cert.get("key_algorithm"),
        "keySizeBits": cert.get("key_size_bits"),
        "signatureAlgorithm": cert.get("signature_algorithm"),
        "isCaCertificate": cert.get("is_ca", False),
        "chainDepth": cert.get("chain_depth", 0),
        "chainComplete": cert.get("chain_complete", False),
        "usageCategory": "generic-tls",
        "healthStatus": cert.get("health_status", "Unknown"),
        "daysUntilExpiry": cert.get("days_until_expiry", 0),
        "rawPem": cert.get("raw_pem"),
    }
```

For vCenter scan results (from `VCenterScanResponse.certificates`):
```python
def _map_vcenter_cert_to_portal(self, cert: dict) -> dict:
    # vCenter certs come with store_name and alias instead of SANs/chain info
    # Map store names to usage categories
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

    # Compute health from status
    status = cert.get("status", "UNKNOWN")
    health_map = {
        "VALID": "Healthy",
        "EXPIRING_SOON": "Expiring",
        "EXPIRED": "Expired",
        "UNKNOWN": "Unknown",
    }

    # Compute thumbprint from serial (vCenter parser doesn't provide SHA-256 thumbprint)
    # Use serial + store as a stable identifier
    serial = cert.get("serial_number", "")
    thumbprint = serial if serial else f"{store_name}:{cert.get('alias', '')}"

    return {
        "subjectCN": cert.get("subject", ""),
        "issuerCN": cert.get("issuer", ""),
        "serialNumber": serial,
        "thumbprint": thumbprint,
        "notBefore": cert.get("not_before"),
        "notAfter": cert.get("not_after"),
        "usageCategory": usage,
        "healthStatus": health_map.get(status, "Unknown"),
        "daysUntilExpiry": cert.get("days_remaining", 0),
        "metadataJson": f'{{"store": "{store_name}", "alias": "{cert.get("alias", "")}"}}',
    }
```

**Important note on the vCenter thumbprint:** The vcert-mcp cert parser extracts `subject`, `issuer`, `not_before`, `not_after`, and `serial` — but NOT a SHA-256 thumbprint (because it parses `grep` output from `vecs-cli`, not the full PEM). For the portal's upsert (which keys on `ScanTargetId + Thumbprint`), we use the serial number as the thumbprint if available, or construct a `store:alias` key. This is a known approximation for the sprint. Phase S5 or a follow-up can enhance the vCenter scanner to extract the full PEM and compute a real SHA-256 thumbprint.

## Task 7: Modify docker-entrypoint.sh

At the end of `agent/docker-entrypoint.sh`, replace the hardcoded `exec python -m agent.runtime.cli` with an `AGENT_TYPE` check:

**Find this block** (at the very end of the file):
```bash
# ── Start Agent ──────────────────────────────────────────────────
echo "Starting agent..."
exec python -m agent.runtime.cli \
    --admin-url "${ADMIN_PORTAL_URL}" \
    --agent-name "${AGENT_NAME}" \
    --poll-interval "${POLL_INTERVAL}" \
    --heartbeat-interval "${HEARTBEAT_INTERVAL}" \
    --log-level "${LOG_LEVEL}"
```

**Replace with:**
```bash
# ── Start Agent ──────────────────────────────────────────────────
AGENT_TYPE="${AGENT_TYPE:-helpdesk}"

if [ "${AGENT_TYPE}" = "cert" ]; then
    echo "Starting certificate discovery agent..."
    exec python -m agent.cert_agent \
        --admin-url "${ADMIN_PORTAL_URL}" \
        --agent-name "${AGENT_NAME}" \
        --scan-interval "${SCAN_INTERVAL:-3600}" \
        --heartbeat-interval "${HEARTBEAT_INTERVAL}" \
        --log-level "${LOG_LEVEL}"
else
    echo "Starting helpdesk agent..."
    exec python -m agent.runtime.cli \
        --admin-url "${ADMIN_PORTAL_URL}" \
        --agent-name "${AGENT_NAME}" \
        --poll-interval "${POLL_INTERVAL}" \
        --heartbeat-interval "${HEARTBEAT_INTERVAL}" \
        --log-level "${LOG_LEVEL}"
fi
```

## Task 8: Docker Compose — Add cert-agent-01 Service

Add to `docker-compose.yml` alongside the existing `agent-helpdesk-01` service. **Read the existing service definition** and match its style exactly (dns, extra_hosts, network, depends_on pattern).

```yaml
  # ── Certificate Discovery Agent ──────────────────────────────
  cert-agent-01:
    image: praxova-agent:latest
    build:
      context: ./agent
      dockerfile: Dockerfile
    container_name: praxova-cert-agent-01
    dns:
      - 8.8.8.8
      - 1.1.1.1
    environment:
      ADMIN_PORTAL_BOOTSTRAP_URL: http://admin-portal:5000
      ADMIN_PORTAL_URL: https://admin-portal:5001
      AGENT_NAME: cert-agent-01
      AGENT_TYPE: cert
      SCAN_INTERVAL: "3600"
      HEARTBEAT_INTERVAL: "60"
      LOG_LEVEL: INFO
      LUCID_API_KEY: "${LUCID_API_KEY:-}"
      CERT_TOOL_SERVER_URL: "http://cert-tool-server:8444"
      CERT_TOOL_API_KEY: "${CERT_TOOL_API_KEY:-}"
    restart: unless-stopped
    networks:
      - lucid-net
    depends_on:
      admin-portal:
        condition: service_healthy
      cert-tool-server:
        condition: service_healthy
```

## Task 9: Update Dockerfile HEALTHCHECK

The existing `HEALTHCHECK` checks for `agent.runtime.cli`. The cert agent uses `agent.cert_agent`. Update the healthcheck to handle both:

```dockerfile
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
    CMD pgrep -f "agent\.(runtime\.cli|cert_agent)" || exit 1
```

## Task 10: Add httpx Dependency (if missing)

Check `agent/requirements.txt` — the cert agent needs `httpx` for calling the cert tool server. The existing agent already uses httpx (it's in the requirements), so this should be a no-op. Verify.

## Verification

After all files are created:

1. `cd /home/alton/Documents/lucid-it-agent/agent`
2. `python -c "from agent.cert_agent.runner import CertScanRunner; print('OK')"` — should import
3. `python -m agent.cert_agent --help` — should show CLI help with `--scan-interval` option
4. `python -m agent.cert_agent --admin-url http://localhost:5000 --agent-name cert-test --dry-run` — should attempt to load config (may fail without portal, but should not crash on import)
5. `docker compose build agent-helpdesk-01` — should still build (shared image)
6. Verify `docker-entrypoint.sh` change:
   - `AGENT_TYPE=helpdesk` (or unset) → starts `agent.runtime.cli`
   - `AGENT_TYPE=cert` → starts `agent.cert_agent`

## Portal Setup (Manual, not automated in this prompt)

After deployment, the following portal configuration is needed:

1. **Register cert tool server** → Tool Servers page: name `cert-tool-server`, endpoint `http://cert-tool-server:8444`
2. **Create capabilities**: `cert-endpoint-probe`, `vcenter-cert-scan`
3. **Create capability mappings** linking the capabilities to the cert tool server
4. **Register cert agent** → Agents page: name `cert-agent-01`, type "cert"
5. **Create scan targets** → Scan Targets page (from S1 API):
   - TLS endpoint targets: vCenter FQDN:443, ESXi hosts, LDAPS endpoints
   - vCenter appliance targets: VCSA hostname with ServiceAccount for SSH credentials
6. **Create service account** for vCenter SSH access (provider type can be a generic or new `vcenter-ssh` type)

## Important Notes

- The cert agent does NOT use the CapabilityRouter or WorkflowEngine — it's a simpler execution model. This is intentional for the sprint. If the cert agent later needs composable workflows (e.g., automated remediation with approval gates), it can adopt the workflow engine then.
- The `CERT_TOOL_SERVER_URL` environment variable is the direct URL to the cert tool server. This bypasses the CapabilityRouter for sprint simplicity. The URL is `http://cert-tool-server:8444` (Docker internal network).
- The `CERT_TOOL_API_KEY` is the API key the cert agent sends to the cert tool server. It must match the `API_KEY` configured on the cert tool server container.
- The cert agent sends heartbeats to the portal using the same endpoint as the helpdesk agent. The portal's Agent entity tracks both types.
- The credential flow for vCenter targets: the cert agent calls `GET /api/credentials/{serviceAccountId}` on the portal. Check that `CredentialEndpoints.cs` supports this — if not, the cert agent will need to call a different endpoint. If the credential endpoint requires a specific format, adapt `portal_client.py` accordingly.

## What Comes Next (NOT in this prompt)

- Phase S5: Portal dashboard UI — cert inventory page, expiration timeline, health badges
- Manual portal setup and live testing against client's vCenter environment
- Future: CapabilityRouter integration (register cert capabilities in portal)
- Future: Automated remediation with approval gates (workflow engine integration)
