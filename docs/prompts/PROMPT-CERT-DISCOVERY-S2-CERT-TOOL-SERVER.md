# Phase S2: Certificate Tool Server + TLS Endpoint Probe

## Context

This is Phase S2 of the Certificate Discovery Agent sprint. Phase S1 (complete) added the data model and portal API (scan targets, discovered certificates, scan results) to the admin portal.

This phase creates a **Certificate Tool Server** — a FastAPI/Python service that probes TLS endpoints and returns structured certificate metadata. It is a **separate project** (like the Horizon tool server) but follows the **exact same patterns** so all Praxova Linux tool servers are consistent.

**Reference project:** The Horizon Tool Server at `/home/alton/projects/praxova-horizon-toolserver/` establishes the canonical patterns for Python/FastAPI tool servers. **Read its files before writing any code** — match its structure, conventions, build system, linting config, and coding standards exactly.

Key Horizon reference files to read first:
- `pyproject.toml` — hatchling build system, ruff + mypy config, dependency style
- `src/horizon_tool_server/main.py` — app factory, lifespan pattern
- `src/horizon_tool_server/config.py` — pydantic-settings pattern
- `src/horizon_tool_server/api/__init__.py` — router aggregation pattern
- `src/horizon_tool_server/api/health.py` — health endpoint contract
- `src/horizon_tool_server/api/sessions.py` — tool endpoint pattern (ToolResponse, error handling)
- `CLAUDE.md` — project instruction template
- `.env.example` — environment variable documentation format

## Project Location

Create at: `/home/alton/projects/praxova-cert-toolserver/`

This is a **separate project and repo** from both the main Praxova repo and the Horizon tool server. It will be deployed as a Docker container alongside the main stack.

## Task 1: Project Structure

Create the following directory structure:

```
praxova-cert-toolserver/
├── .gitignore
├── .env.example
├── pyproject.toml
├── Dockerfile
├── README.md
├── CLAUDE.md
├── tests/
│   ├── __init__.py
│   ├── unit/
│   │   └── __init__.py
│   └── integration/
│       └── __init__.py
└── src/
    └── praxova_cert_tools/
        ├── __init__.py
        ├── main.py
        ├── config.py
        ├── api/
        │   ├── __init__.py
        │   ├── health.py
        │   └── cert_probe.py
        ├── security/
        │   ├── __init__.py
        │   └── api_key.py
        ├── services/
        │   ├── __init__.py
        │   └── tls_prober.py
        └── models/
            ├── __init__.py
            ├── requests.py
            └── responses.py
```

## Task 2: pyproject.toml

**Match the Horizon tool server's pyproject.toml exactly** for build system, ruff config, mypy config, and pytest config. Read `/home/alton/projects/praxova-horizon-toolserver/pyproject.toml` and replicate its structure with these changes:

- `name = "praxova-cert-toolserver"`
- `description = "Praxova Tool Server for certificate discovery — TLS endpoint probing, cert store scanning, vCenter cert inventory"`
- Dependencies: same as Horizon (fastapi, uvicorn, httpx, pydantic, pydantic-settings, cryptography) PLUS `pyOpenSSL>=24.0.0`
- Same ruff config (target-version, line-length, lint.select)
- Same mypy config (strict)
- Same pytest config
- Same hatchling build system

## Task 3: config.py

**Match the Horizon config.py pattern.** Read `/home/alton/projects/praxova-horizon-toolserver/src/horizon_tool_server/config.py` for the exact `SettingsConfigDict` style.

```python
"""Application settings loaded from environment variables."""

from pydantic import SecretStr
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    """Certificate Tool Server configuration.

    All values loaded from environment variables (or .env file).
    Sensitive fields use SecretStr to prevent accidental logging.
    """

    model_config = SettingsConfigDict(
        env_file=".env",
        env_file_encoding="utf-8",
        case_sensitive=False,
    )

    # --- API Key Authentication ---
    # Validates incoming X-API-Key header from the agent.
    # Empty = dev mode (no auth enforced).
    api_key: SecretStr = SecretStr("")

    # --- TLS Probe Defaults ---
    probe_timeout_seconds: int = 10
    probe_max_chain_depth: int = 10
    probe_expiry_warning_days: int = 60

    # --- Server ---
    host: str = "0.0.0.0"
    port: int = 8444
    log_level: str = "INFO"
```

Note: No `env_prefix` — match Horizon's pattern of using bare variable names. Use `CERT_TOOL_` prefix only if there are collision concerns in docker-compose (check at integration time).

## Task 4: Models

### `models/responses.py`

Define these models matching the Horizon tool server's response pattern. The `ToolResponse` model is the standard return type for all Praxova tool server operations:

```python
"""Response schemas for the Certificate Tool Server."""

from __future__ import annotations

from datetime import datetime
from typing import Any

from pydantic import BaseModel


class HealthResponse(BaseModel):
    """Health check response — matches Praxova tool server contract."""
    status: str  # "healthy" | "degraded" | "unhealthy"
    version: str
    capabilities: list[str]


class ToolResponse(BaseModel):
    """Standard response for all tool operations.

    Matches the contract expected by the Praxova agent's CapabilityRouter.
    Same structure as the Horizon and Windows tool servers.
    """
    success: bool
    message: str
    detail: Any = None


class CertificateDetail(BaseModel):
    """Single certificate from a TLS probe result."""
    subject_cn: str
    subject_dn: str
    issuer_cn: str
    issuer_dn: str
    serial_number: str          # hex, lowercase
    thumbprint: str             # SHA-256 hex, lowercase
    not_before: datetime
    not_after: datetime
    sans: list[str]             # ["DNS:example.com", "IP:10.0.0.1"]
    key_algorithm: str          # "RSA", "ECDSA", "DSA"
    key_size_bits: int
    signature_algorithm: str
    is_ca: bool
    chain_depth: int            # 0 = leaf
    chain_complete: bool
    extended_key_usage: list[str]
    days_until_expiry: int
    health_status: str          # "healthy", "expiring", "expired", "weak"
    raw_pem: str


class CertProbeResponse(BaseModel):
    """Result of probing a TLS endpoint — returned as ToolResponse.detail."""
    host: str
    port: int
    success: bool
    certificates: list[CertificateDetail] = []
    error: str | None = None
    probe_duration_ms: int = 0
    tls_version: str | None = None
    cipher_name: str | None = None
```

### `models/requests.py`

```python
"""Request schemas for the Certificate Tool Server."""

from pydantic import BaseModel, Field


class CertProbeRequest(BaseModel):
    """Request to probe a TLS endpoint for certificates."""
    host: str = Field(..., description="Hostname or IP to connect to")
    port: int = Field(443, ge=1, le=65535, description="TCP port")
    timeout_seconds: int = Field(10, ge=1, le=60, description="Connection timeout")
    expiry_warning_days: int = Field(60, ge=1, description="Days threshold for 'expiring' status")
```

## Task 5: Health Endpoint

**Match the Horizon health.py pattern exactly.** Read `/home/alton/projects/praxova-horizon-toolserver/src/horizon_tool_server/api/health.py`.

The cert tool server health endpoint should:
- Route: `GET /api/health`
- Return `HealthResponse(status="healthy", version="0.1.0", capabilities=["cert-endpoint-probe"])`
- No authentication required (Docker healthcheck needs unauthenticated access)

## Task 6: API Key Auth (`security/api_key.py`)

Create a FastAPI dependency that validates `X-API-Key` header. If no key is configured (empty/default SecretStr), skip validation (dev mode). Return 401 if the key doesn't match.

This is the sprint-pragmatic auth layer. The Horizon tool server's `security/` directory is empty because mTLS wasn't implemented yet — we're ahead of them by having at least API key auth.

## Task 7: TLS Prober Service (`services/tls_prober.py`)

This is the core capability. Connect to a TLS endpoint, retrieve the **full certificate chain**, and return structured metadata.

**Critical implementation details:**

1. **Use pyOpenSSL for the TLS connection** — `SSL.Connection.get_peer_cert_chain()` is the only reliable way to get the full chain (leaf + intermediates). The stdlib `ssl` module only gives the leaf cert.

2. **Use `cryptography` for parsing** — it has cleaner APIs for SANs, extensions, key info.

3. **`VERIFY_NONE` is intentional** — we want to see expired, self-signed, and broken-chain certs. This is a discovery tool, not a validator.

4. **Handle edge cases gracefully:**
   - Connection refused, timeout, DNS resolution failure → return `ProbeResult(success=False, error="...")`
   - Self-signed certs (subject == issuer on leaf) → still report, mark chain_complete if it's the only cert
   - Empty chain (some misconfigured servers) → report the leaf from `getpeercert(binary_form=True)` as fallback
   - Servers that don't send intermediates → `chain_complete = False`

5. **Health assessment logic:**
   - `expired`: `days_until_expiry < 0`
   - `expiring`: `days_until_expiry <= expiry_warning_days`
   - `weak`: RSA key < 2048 bits, or SHA-1 signature
   - `healthy`: everything else

The implementation should define:
- `probe_tls_endpoint(host, port, timeout, expiry_warning_days) -> ProbeResult` (synchronous — it's socket I/O, not async)
- Helper: `_parse_certificate(x509_cert, pem_str, chain_depth, expiry_warning_days) -> CertificateDetail`
- Helper: `_get_cn(name: x509.Name) -> str`

Use dataclasses internally in the service, then map to the Pydantic response models in the API layer.

## Task 8: Cert Probe Endpoint (`api/cert_probe.py`)

**Match the Horizon endpoint pattern** (see `api/sessions.py` for the exact structure). Read it before writing this file.

```
POST /api/v1/tools/cert/probe
```

- Accepts `CertProbeRequest`
- Calls `probe_tls_endpoint()` from the TLS prober service
- Wraps result in `ToolResponse(success=result.success, message="...", detail=CertProbeResponse(...))`
- On success: `message = "Probed {host}:{port} — found {n} certificates"`
- On probe failure: `success=True` at the HTTP level (200), but `ToolResponse.success=False` with the error in detail — this matches how the Horizon tool server reports Horizon API errors
- Requires API key auth via the `verify_api_key` dependency

## Task 9: Router Aggregation (`api/__init__.py`)

**Match the Horizon router aggregation pattern exactly.** Read `/home/alton/projects/praxova-horizon-toolserver/src/horizon_tool_server/api/__init__.py`.

```python
def build_router() -> APIRouter:
    root = APIRouter()
    root.include_router(health_router)
    root.include_router(cert_probe_router, prefix="/api/v1/tools/cert")
    return root
```

The health router has no prefix (route is defined as `/api/health` in the handler). The cert probe router gets the standard `/api/v1/tools/{domain}` prefix.

## Task 10: App Factory (`main.py`)

**Match the Horizon main.py pattern exactly.** Read `/home/alton/projects/praxova-horizon-toolserver/src/horizon_tool_server/main.py`.

- `create_app(settings)` factory function
- `lifespan` async context manager (minimal for now — no external client session to manage, but keep the pattern for when vCenter client is added in Phase S3)
- Module-level `app = create_app()` for uvicorn
- Configure logging from `settings.log_level`

## Task 11: Dockerfile

```dockerfile
FROM python:3.12-slim

WORKDIR /app

# Build deps for cryptography/pyOpenSSL
RUN apt-get update && \
    apt-get install -y --no-install-recommends gcc libffi-dev libssl-dev && \
    rm -rf /var/lib/apt/lists/*

# Install Python deps
COPY pyproject.toml .
RUN pip install --no-cache-dir . && \
    apt-get purge -y gcc libffi-dev && \
    apt-get autoremove -y

# Copy source
COPY src/ src/

EXPOSE 8444
CMD ["uvicorn", "praxova_cert_tools.main:app", "--host", "0.0.0.0", "--port", "8444"]
```

## Task 12: Docker Compose Integration

Add a `cert-tool-server` service to the **main Praxova docker-compose.yml** at `/home/alton/Documents/lucid-it-agent/docker-compose.yml`.

**Read the existing docker-compose.yml first** to match the exact network name, formatting style, and YAML structure.

```yaml
  cert-tool-server:
    build:
      context: /home/alton/projects/praxova-cert-toolserver
      dockerfile: Dockerfile
    container_name: praxova-cert-tool-server
    restart: unless-stopped
    environment:
      - API_KEY=${CERT_TOOL_API_KEY:-}
      - LOG_LEVEL=INFO
    networks:
      - praxova-network   # <-- use whatever the actual network name is in docker-compose.yml
    healthcheck:
      test: ["CMD", "python", "-c", "import urllib.request; urllib.request.urlopen('http://localhost:8444/api/health')"]
      interval: 30s
      timeout: 10s
      retries: 3
```

**Important:** The `context` path uses an absolute path to the separate project directory. Check if the existing docker-compose.yml uses relative paths (like `./tool-server/linux`) and adapt accordingly — you may need to use a relative path like `../praxova-cert-toolserver` or a symlink. Adapt to whatever the existing compose file style is.

Also add `CERT_TOOL_API_KEY` to the main project's `.env.example` file.

## Task 13: .env.example

Create `/home/alton/projects/praxova-cert-toolserver/.env.example` following the Horizon `.env.example` format (read `/home/alton/projects/praxova-horizon-toolserver/.env.example`):

```bash
# =============================================================================
# Praxova Certificate Tool Server — Environment Configuration
# =============================================================================

# --- API Key Authentication ---
# Leave empty for dev mode (no auth enforced)
API_KEY=

# --- TLS Probe Defaults ---
PROBE_TIMEOUT_SECONDS=10
PROBE_EXPIRY_WARNING_DAYS=60

# --- Server ---
HOST=0.0.0.0
PORT=8444

# --- Logging ---
LOG_LEVEL=INFO
```

## Task 14: CLAUDE.md

Create a CLAUDE.md following the **exact same template** as the Horizon tool server's CLAUDE.md (read `/home/alton/projects/praxova-horizon-toolserver/CLAUDE.md`). Adapt the content for the cert tool server:

- Architecture diagram showing: Agent → Cert Tool Server → TLS endpoints / vCenter (Phase S3)
- Capabilities table (v1: `cert-endpoint-probe`; planned: `vcenter-cert-scan`, `cert-store-scan`)
- Technology stack table
- Coding standards (same as Horizon)
- Project structure diagram
- Running locally instructions
- Git workflow (same as Horizon)

## Task 15: .gitignore

Create a Python `.gitignore`:
```
__pycache__/
*.pyc
*.egg-info/
dist/
build/
.venv/
.env
*.log
.mypy_cache/
.ruff_cache/
.pytest_cache/
```

## Task 16: README.md

Brief README covering:
- What this is and its role in Praxova
- Current capabilities (`cert-endpoint-probe`)
- Quick start (pip install, uvicorn, curl test)
- Docker deployment
- Relationship to other Praxova tool servers (reference Horizon as the sibling project)

## Task 17: Initialize Git

```bash
cd /home/alton/projects/praxova-cert-toolserver
git init
git add .
git commit -m "feat: scaffold cert tool server with TLS endpoint probe capability"
```

## Verification

After all files are created:

1. `cd /home/alton/projects/praxova-cert-toolserver && pip install -e ".[dev]"` — should install cleanly
2. `python -c "from praxova_cert_tools.main import app; print('OK')"` — should import
3. `uvicorn praxova_cert_tools.main:app --port 8444` then:
   - `curl http://localhost:8444/api/health` → should return `{"status":"healthy","version":"0.1.0","capabilities":["cert-endpoint-probe"]}`
   - `curl -X POST http://localhost:8444/api/v1/tools/cert/probe -H "Content-Type: application/json" -d '{"host":"google.com","port":443}'` → should return `ToolResponse` with cert chain details
4. `ruff check src/` — should pass with no errors
5. `mypy src/` — should pass (or have only expected strict-mode warnings)
6. `docker build -t praxova-cert-tools .` — should build successfully

## Pattern Consistency Checklist

Before considering this task complete, verify these match the Horizon tool server:

- [ ] `pyproject.toml` uses hatchling (not setuptools)
- [ ] ruff config matches (target-version, line-length, lint.select)
- [ ] mypy config matches (strict = true)
- [ ] `create_app()` factory pattern matches
- [ ] `build_router()` aggregation pattern matches
- [ ] `HealthResponse` fields match the Horizon health contract
- [ ] `ToolResponse(success, message, detail)` is the standard return type for tool endpoints
- [ ] Health endpoint is `GET /api/health` (no auth)
- [ ] Tool endpoints are `POST /api/v1/tools/{domain}/{action}` (with auth)
- [ ] Router uses tags for OpenAPI grouping
- [ ] Async throughout (FastAPI routes are async)
- [ ] Google-style docstrings
- [ ] Type hints on all functions
- [ ] `.env.example` uses the same section-header formatting as Horizon

## What Comes Next (NOT in this prompt)

- Phase S3: vCenter cert discovery (add `vcenter-cert-scan` capability, integrate existing vSphere MCP tool)
- Phase S4: Agent wiring (scheduled trigger, cert-discovery workflow, scan execution loop)
- Phase S5: Portal dashboard UI
