# Phase S3: vCenter Certificate Discovery

## Context

This is Phase S3 of the Certificate Discovery Agent sprint. Phase S1 added the portal data model/API. Phase S2 created the cert tool server with TLS endpoint probing. This phase adds **vCenter/VCSA certificate discovery** — the specific client pain point driving this sprint.

We are **porting read-only modules** from the existing `vcert-mcp-server` MCP tool (located at `/home/alton/projects/vcert-mcp-server/`) into the cert tool server. The MCP server connects to VCSA appliances over SSH and runs `vecs-cli`/`openssl` commands to enumerate all certificates in all VECS stores. We are taking its SSH client, shell command templates, and cert parser — but wrapping them in a FastAPI endpoint instead of MCP tools.

**Only read-only (discovery) operations are in scope.** No destructive tools (STS replacement, VMCA renewal, cert reset). Those are Phase S3b / Phase 4.

## Source Files to Port

Read ALL of these from the vcert-mcp-server before writing any code:

| Source File | Port To | Notes |
|-------------|---------|-------|
| `/home/alton/projects/vcert-mcp-server/src/vcert_mcp/ssh_client.py` | `services/vcenter/ssh_client.py` | SSH connection pool + async executor. Port verbatim — the `VCSAConnectionPool`, `VCSAConnection`, `SSHResult`, and `async_execute` are all clean and reusable. |
| `/home/alton/projects/vcert-mcp-server/src/vcert_mcp/commands.py` | `services/vcenter/commands.py` | Shell command templates. **Only port the read-only commands** (everything above the `# ─── Destructive / Write Commands ───` comment). Do NOT port any destructive commands. |
| `/home/alton/projects/vcert-mcp-server/src/vcert_mcp/cert_parser.py` | `services/vcenter/cert_parser.py` | VECS output parser. Port verbatim — `CertStatus`, `CertInfo`, `StoreInfo`, `parse_all_cert_expiry`, `parse_date`, `build_cert_health_report`. |
| (new) | `services/vcenter/scanner.py` | New orchestration class — `VCenterScanner` wraps the above into a single scan operation |

## Cert Tool Server Location

`/home/alton/projects/praxova-cert-toolserver/`

## Task 1: Create the vcenter Package

Create the directory `src/praxova_cert_tools/services/vcenter/` with an `__init__.py`.

## Task 2: Port ssh_client.py

Copy `/home/alton/projects/vcert-mcp-server/src/vcert_mcp/ssh_client.py` to `src/praxova_cert_tools/services/vcenter/ssh_client.py`.

Changes from the original:
- Update the logger name: `logging.getLogger("praxova_cert_tools.vcenter.ssh")` instead of `"vcert_mcp.ssh"`
- Everything else stays the same — `VCSAConnection`, `VCSAConnectionPool`, `SSHResult`, `async_execute`, the timeout constants, all of it. This module is clean and well-tested.

## Task 3: Port commands.py (Read-Only Only)

Copy the **read-only commands only** from `/home/alton/projects/vcert-mcp-server/src/vcert_mcp/commands.py` to `src/praxova_cert_tools/services/vcenter/commands.py`.

Include these commands:
- `CHECK_ALL_CERT_EXPIRY` — scans ALL VECS stores
- `CHECK_STS_SIGNING_CERT` — STS cert details + issuer chain
- `CHECK_TRUSTED_ROOTS` — trusted root CAs
- `CHECK_MACHINE_SSL` — machine SSL cert
- `CHECK_VMCA_ROOT` — VMCA root CA validity
- `LIST_VECS_STORES` — list all store names
- `VIEW_STORE_DETAIL` — detail for a specific store
- `CHECK_SERVICE_HEALTH` — service status
- `CHECK_TIME_SYNC` — NTP/time sync
- `GET_PNID_AND_HOSTNAME` — VCSA identity info
- `CHECK_VCERT_INSTALLED` — is vCert tool present
- `CHECK_VMDIR_HEALTH` — vmdir status
- `CHECK_IDENTITY_SOURCES` — SSO identity sources

Do NOT include:
- `VCERT_REPLACE_STS`
- `VCERT_RESET_ALL_CERTS`
- `VCERT_RENEW_VMCA_ROOT`
- `RESTART_ALL_SERVICES` / `RESTART_SPECIFIC_SERVICE`
- `LEGACY_FIXSTS`
- `CERT_MANAGER_RESET`
- `VCERT_CHECK_STATUS` (this runs vCert.py interactively)
- `CHECK_VMDIR_REPLICATION` (requires SSO password — not discovery)

Add a comment at the top noting the origin: "Ported from vcert-mcp-server. Read-only commands only — destructive operations are in the original MCP server."

## Task 4: Port cert_parser.py

Copy `/home/alton/projects/vcert-mcp-server/src/vcert_mcp/cert_parser.py` verbatim to `src/praxova_cert_tools/services/vcenter/cert_parser.py`.

Only change: update the module docstring to note it was ported from vcert-mcp-server.

All classes and functions stay the same: `CertStatus`, `CertInfo`, `StoreInfo`, `ServiceStatus`, `parse_date`, `parse_all_cert_expiry`, `parse_service_health`, `build_cert_health_report`.

## Task 5: Create VCenterScanner Service

Create `src/praxova_cert_tools/services/vcenter/scanner.py` — the orchestration layer.

This class wraps the SSH client, commands, and parser into a single scan operation:

```python
"""vCenter certificate scanner — discovers all certificates on a VCSA appliance.

Connects via SSH, runs read-only vecs-cli/openssl commands, and returns
structured certificate data compatible with the Praxova portal's
cert inventory bulk-upsert format.

Ported from vcert-mcp-server and adapted for the Praxova tool server API.
"""

from __future__ import annotations

import logging
from dataclasses import dataclass, field
from datetime import datetime, timezone

from praxova_cert_tools.services.vcenter.ssh_client import (
    VCSAConnectionPool,
    async_execute,
    DEFAULT_COMMAND_TIMEOUT,
)
from praxova_cert_tools.services.vcenter import commands
from praxova_cert_tools.services.vcenter.cert_parser import (
    parse_all_cert_expiry,
    StoreInfo,
    CertInfo,
    CertStatus,
)

logger = logging.getLogger("praxova_cert_tools.vcenter.scanner")


@dataclass
class VCenterScanResult:
    """Result of scanning a VCSA for certificates."""

    hostname: str
    success: bool
    pnid: str = ""
    vcsa_version: str = ""
    stores: list[StoreInfo] = field(default_factory=list)
    total_certs: int = 0
    expired_count: int = 0
    expiring_count: int = 0
    healthy_count: int = 0
    error: str | None = None
    scan_duration_ms: int = 0


class VCenterScanner:
    """Scans a VCSA appliance for all certificates via SSH."""

    def __init__(self) -> None:
        self._pool = VCSAConnectionPool()

    async def scan(
        self,
        hostname: str,
        password: str,
        port: int = 22,
        timeout: int = DEFAULT_COMMAND_TIMEOUT,
    ) -> VCenterScanResult:
        """Connect to a VCSA and scan all certificate stores.

        Args:
            hostname: VCSA FQDN or IP
            password: Root SSH password
            port: SSH port (default 22)
            timeout: Command timeout in seconds

        Returns:
            VCenterScanResult with structured cert data for all VECS stores.
        """
        import time

        start = time.monotonic()

        # Register the connection
        self._pool.add(hostname=hostname, password=password, port=port)

        try:
            # 1. Get VCSA identity
            identity_result = await async_execute(
                self._pool,
                hostname,
                commands.GET_PNID_AND_HOSTNAME,
                "get VCSA identity",
                timeout=timeout,
            )

            pnid = ""
            vcsa_version = ""
            if identity_result.success:
                identity_data = identity_result.extract_section(
                    "===PNID_START===", "===PNID_END==="
                )
                for line in identity_data.splitlines():
                    if line.startswith("PNID:"):
                        pnid = line[5:].strip()
                    # Extract version from install-defaults if present
                    if "VERSION" in line.upper():
                        vcsa_version = line.strip()

            # 2. Scan all cert stores
            scan_result = await async_execute(
                self._pool,
                hostname,
                commands.CHECK_ALL_CERT_EXPIRY,
                "scan all cert stores",
                timeout=timeout,
            )

            if not scan_result.success:
                elapsed = int((time.monotonic() - start) * 1000)
                return VCenterScanResult(
                    hostname=hostname,
                    success=False,
                    error=f"Failed to scan certificates: {scan_result.stderr[:500]}",
                    scan_duration_ms=elapsed,
                )

            # 3. Parse results
            raw = scan_result.extract_section(
                "===ALL_CERT_EXPIRY_START===", "===ALL_CERT_EXPIRY_END==="
            )
            if not raw:
                elapsed = int((time.monotonic() - start) * 1000)
                return VCenterScanResult(
                    hostname=hostname,
                    success=False,
                    error="No certificate data returned from VCSA",
                    scan_duration_ms=elapsed,
                )

            stores = parse_all_cert_expiry(raw)

            # 4. Compute stats
            total = 0
            expired = 0
            expiring = 0
            healthy = 0
            for store in stores:
                for cert in store.certs:
                    total += 1
                    if cert.status == CertStatus.EXPIRED:
                        expired += 1
                    elif cert.status == CertStatus.EXPIRING_SOON:
                        expiring += 1
                    elif cert.status == CertStatus.VALID:
                        healthy += 1

            elapsed = int((time.monotonic() - start) * 1000)
            return VCenterScanResult(
                hostname=hostname,
                success=True,
                pnid=pnid,
                vcsa_version=vcsa_version,
                stores=stores,
                total_certs=total,
                expired_count=expired,
                expiring_count=expiring,
                healthy_count=healthy,
                scan_duration_ms=elapsed,
            )

        except ConnectionError as e:
            elapsed = int((time.monotonic() - start) * 1000)
            return VCenterScanResult(
                hostname=hostname,
                success=False,
                error=str(e),
                scan_duration_ms=elapsed,
            )
        except Exception as e:
            elapsed = int((time.monotonic() - start) * 1000)
            return VCenterScanResult(
                hostname=hostname,
                success=False,
                error=f"Unexpected error: {e}",
                scan_duration_ms=elapsed,
            )
        finally:
            # Clean up connection after scan
            self._pool.remove(hostname)
```

**Important design note:** The scanner creates a fresh SSH connection for each scan and removes it afterward. Unlike the MCP server (which keeps a persistent pool for interactive use), the tool server handles one-shot scan requests from the agent. Connection reuse would be a premature optimization.

## Task 6: Request/Response Models

Add to `models/requests.py`:

```python
class VCenterScanRequest(BaseModel):
    """Request to scan a VCSA appliance for certificates."""

    hostname: str = Field(..., description="VCSA FQDN or IP address")
    password: str = Field(..., description="Root SSH password", repr=False)
    port: int = Field(22, ge=1, le=65535, description="SSH port")
    timeout_seconds: int = Field(120, ge=10, le=600, description="SSH command timeout")
```

Add to `models/responses.py`:

```python
class VCenterCertDetail(BaseModel):
    """Single certificate from a VCSA VECS store."""

    store_name: str
    alias: str
    subject: str
    issuer: str
    serial_number: str
    not_before: datetime | None = None
    not_after: datetime | None = None
    status: str  # "VALID", "EXPIRING_SOON", "EXPIRED", "UNKNOWN"
    days_remaining: int | None = None


class VCenterScanResponse(BaseModel):
    """Result of scanning a VCSA — returned as ToolResponse.detail."""

    hostname: str
    success: bool
    pnid: str = ""
    vcsa_version: str = ""
    certificates: list[VCenterCertDetail] = []
    total_certs: int = 0
    expired_count: int = 0
    expiring_count: int = 0
    healthy_count: int = 0
    error: str | None = None
    scan_duration_ms: int = 0
```

## Task 7: API Endpoint

Create `src/praxova_cert_tools/api/vcenter_scan.py`:

```
POST /api/v1/tools/cert/vcenter-scan
```

Pattern: **Match the session/entitlement endpoints from the Horizon tool server** (read `/home/alton/projects/praxova-horizon-toolserver/src/horizon_tool_server/api/sessions.py` for the pattern).

The endpoint:
1. Accepts `VCenterScanRequest`
2. Creates a `VCenterScanner` instance
3. Calls `scanner.scan(hostname, password, port, timeout)`
4. Maps `VCenterScanResult` → `VCenterScanResponse` (flatten stores into a single cert list)
5. Wraps in `ToolResponse(success=result.success, message="...", detail=VCenterScanResponse(...))`
6. Requires API key auth

**Mapping VCenterScanResult → VCenterScanResponse:** The scanner returns `list[StoreInfo]` where each store has `list[CertInfo]`. Flatten this into a single `list[VCenterCertDetail]` — each cert carries its `store_name` so the portal can group by store.

```python
# Flatten stores into cert list
certs = []
for store in result.stores:
    for cert in store.certs:
        certs.append(
            VCenterCertDetail(
                store_name=store.name,
                alias=cert.alias,
                subject=cert.subject,
                issuer=cert.issuer,
                serial_number=cert.serial,
                not_before=cert.not_before,
                not_after=cert.not_after,
                status=cert.status.value,
                days_remaining=cert.days_remaining,
            )
        )
```

## Task 8: Router Update

Add the vcenter scan router to `api/__init__.py`:

```python
from praxova_cert_tools.api.vcenter_scan import router as vcenter_scan_router


def build_router() -> APIRouter:
    root = APIRouter()
    root.include_router(health_router)
    root.include_router(cert_probe_router, prefix="/api/v1/tools/cert")
    root.include_router(vcenter_scan_router, prefix="/api/v1/tools/cert")
    return root
```

## Task 9: Update Health Endpoint

Update the health endpoint to include the new capability:

```python
capabilities = ["cert-endpoint-probe", "vcenter-cert-scan"]
```

## Task 10: Add paramiko Dependency

Add `paramiko>=3.4.0` to the dependencies list in `pyproject.toml`.

## Task 11: Update Dockerfile

Add paramiko's system dependencies if needed. paramiko typically needs libffi and libssl which are already in the Dockerfile from S2. Verify the Docker build still works.

## Task 12: Git Commit

```bash
cd /home/alton/projects/praxova-cert-toolserver
git add .
git commit -m "feat: add vCenter cert discovery via SSH (ported from vcert-mcp-server)"
```

## Verification

1. `pip install -e ".[dev]"` — should install with paramiko
2. `ruff check src/` — no lint errors
3. `mypy src/` — passes
4. Unit test (no real VCSA needed): verify the cert parser handles sample output correctly:
   ```python
   from praxova_cert_tools.services.vcenter.cert_parser import parse_all_cert_expiry

   sample = """STORE:MACHINE_SSL_CERT
       Alias :  __MACHINE_CERT
       Not Before:  Mar 15 00:00:00 2025 GMT
       Not After :  Mar 15 00:00:00 2027 GMT
       Subject  :  CN=vcsa.lab.local
       Issuer   :  CN=CA"""
   stores = parse_all_cert_expiry(sample)
   assert len(stores) == 1
   assert stores[0].certs[0].alias == "__MACHINE_CERT"
   ```
5. If you have access to a VCSA for live testing:
   ```bash
   curl -X POST http://localhost:8444/api/v1/tools/cert/vcenter-scan \
     -H "Content-Type: application/json" \
     -d '{"hostname": "vcsa.lab.local", "password": "YOUR_ROOT_PASSWORD"}'
   ```
6. Docker build: `docker build -t praxova-cert-tools .`

## Security Notes

- The SSH password is passed in the request body over the Docker internal network. For the sprint this is acceptable (same trust model as Ollama HTTP traffic per TD-008). For production, the cert tool server should fetch credentials from the portal's secrets store using the ServiceAccount pattern (like the Windows tool server's `PortalCredentialService`).
- The `VCenterScanRequest.password` field has `repr=False` to prevent accidental logging.
- The SSH connection uses paramiko's auth layer — passwords are never interpolated into shell commands.
- All commands are read-only. The ported `commands.py` intentionally excludes all destructive operations.

## What Comes Next (NOT in this prompt)

- Phase S4: Agent wiring — scheduled scan trigger, cert-discovery workflow, scan execution loop that calls both `cert-endpoint-probe` and `vcenter-cert-scan`
- Phase S5: Portal dashboard UI — cert inventory page, expiration timeline, health badges
- Future S3b: Destructive vCenter operations (STS replacement, VMCA renewal) with confirmation token safety model
