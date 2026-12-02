# Anomaly Agent — Phase 1: Log Receiver + Drain Detector

## Context

Phase 0 verified Drain3 produces sensible templates on Horizon logs. This
phase builds the actual log receiver agent — a long-running Python service
that accepts log lines via HTTP, parses them with per-source Drain3
instances, and emits anomaly events when novel templates appear.

This phase does NOT integrate with the Praxova workflow engine yet. That's
Phase 2. The output of Phase 1 is a working receiver that logs anomaly
events to stdout/file. We integrate with the portal Sunday morning when
Phase 1 is verified working end-to-end with NXLog shipping real logs.

## Honor these architectural facts

Read first:

- `ARCHITECTURE.md` and `docs/adr/0018-log-anomaly-detection-agent.md`
  (the ADR for this work — must exist before this prompt runs)
- `agent/src/agent/` directory structure — the new agent should follow
  the same module conventions as the existing helpdesk agent
- `docker-compose.yml` — the new agent will need a service entry, but
  don't add it yet (Phase 2 work)

## Repository location

The new agent is a sibling of the existing helpdesk agent code:

```
agent/src/anomaly_agent/
├── __init__.py
├── main.py              ← Entry point, reads env, starts uvicorn
├── config.py            ← Pydantic settings; env-driven
├── api/
│   ├── __init__.py
│   ├── receiver.py      ← FastAPI app, /api/v1/logs/ingest endpoint
│   └── health.py        ← /api/health endpoint
├── detectors/
│   ├── __init__.py
│   ├── base.py          ← AnomalyDetector ABC
│   └── novelty.py       ← Drain3-backed template novelty detector
├── sources/
│   ├── __init__.py
│   └── registry.py      ← LogSource entity, per-source Drain instance manager
├── events/
│   ├── __init__.py
│   ├── schema.py        ← Pydantic AnomalyEvent model
│   └── emitter.py       ← Phase 1: emits to stdout + JSONL file
└── persistence/
    ├── __init__.py
    └── store.py         ← SQLite-backed template registry per source

agent/tests/anomaly_agent/
├── test_novelty.py
├── test_receiver.py
└── test_emitter.py
```

Match the helpdesk agent's existing patterns: structlog for logging, pydantic
for config and schemas, FastAPI + uvicorn for HTTP, pytest for tests.

## Key design decisions

**Per-source Drain instances.** Each registered LogSource (e.g.,
"horizon-cb-prod-01", "appvol-mgr-prod-01") gets its own Drain3 TemplateMiner
and its own SQLite-backed template registry. The registry path looks like
`./data/templates/<source_id>.bin`. Sources are configured in
`config.py` for Phase 1 (no portal integration yet).

**Novelty criterion for v1:** template appearing with `match_count <= N` in
the registry, where N is configurable (default 1, meaning truly never seen).
Document why we're not using rate-based or distributional criteria yet
(those are DenStream territory, deferred).

**Anomaly event schema** must match the structure of the parked Sentinel
artifact's `sample_anomaly_event.json` *as closely as makes sense for log
data*. Read that file (in /home/alton/projects/praxova-sentinel/ if moved,
or /home/alton/Downloads/LogSentinel/ otherwise) and follow its conventions:
- Top-level identifying fields (source, anomaly_type, severity, score, message)
- A `_comment_for_tier2` divider followed by LLM-context fields
- Recent context window (last N matching log lines for this source)
- Self-contained — no callbacks needed for the Tier-2 LLM to reason about it

For log anomalies specifically, replace metric-shaped fields with:
- `template_id`, `template_string`, `match_count`
- `example_log_line` (the line that triggered detection)
- `recent_log_window` (last 50 lines from this source for context)

**Receiver endpoint contract:**

```
POST /api/v1/logs/ingest
Content-Type: application/json
Authorization: Bearer <api-key>  ← Phase 1 placeholder, single shared key from env

{
  "source_id": "horizon-cb-prod-01",
  "lines": [
    {"timestamp": "2026-05-01T14:30:00Z", "raw": "..."},
    ...
  ]
}

Response: 202 Accepted, {"received": <N>, "anomalies": <N>}
```

Batch ingestion is intentional — NXLog will batch lines for efficiency.

**Authentication for Phase 1: simple shared bearer token from env var
`ANOMALY_AGENT_API_KEY`.** mTLS / portal-issued API keys come in Phase 2.

**The receiver must be backpressure-safe.** Use FastAPI's async semantics
properly. If the detector falls behind, the HTTP handler should return 503,
not OOM the process. Bound any in-memory queue to a sensible size (1000
pending lines) and document why.

**Emitter for Phase 1: stdout (structlog) + append to a JSONL file at
`./data/anomalies.jsonl`.** Phase 2 will swap the emitter for a portal
HTTP client. The emitter is an interface; both implementations satisfy it.

## Tests

Real ones, not theatrical. Cover:

- New template triggers anomaly emission; second occurrence does not (default N=1)
- Configurable N: with N=2, second occurrence still novel, third is not
- Per-source isolation: same template seen on source A does not suppress
  detection on source B
- Receiver returns 401 without bearer token
- Receiver handles malformed JSON gracefully (400, not 500)
- Receiver returns 503 when the queue is full
- Anomaly event JSON shape matches schema (round-trip via pydantic)

Use pytest fixtures for the FastAPI test client and temp SQLite paths. Do
not test Drain3 itself — that's the library's job.

## What good looks like

After this phase:

1. `docker compose -f agent/docker-compose.dev.yml up anomaly-agent` (or the
   equivalent — match existing dev workflow) starts the receiver
2. POSTing log lines to the endpoint produces appropriate stdout output
3. Novel templates fire AnomalyEvents to the JSONL file
4. Repeated lines do not re-fire
5. Tests pass: `pytest agent/tests/anomaly_agent/`
6. NXLog can be configured (manually, on my Horizon lab box) to ship to the
   receiver and the loop closes — real Horizon logs flow in, novel templates
   surface in the JSONL file

## NXLog config (deliverable)

Include `agent/src/anomaly_agent/deploy/nxlog-windows.conf.example` — a
ready-to-use NXLog Community Edition config that:

- Tails Horizon CB logs (default path: `C:\ProgramData\VMware\VDM\logs\*.txt`)
- Batches into JSON arrays (50 lines or 5 seconds, whichever first)
- POSTs to `https://<RECEIVER_HOST>:<PORT>/api/v1/logs/ingest`
- Uses the `om_http` module with bearer auth header
- Reasonable buffering and reconnect-on-failure config

Comment the config thoroughly — this is what the field engineer copies and
adjusts for each customer install.

## Out of scope

- Praxova portal integration (Phase 2)
- Approval workflow (Phase 2)
- ServiceNow ticket creation (Phase 2)
- LLM analyzer step (Phase 2)
- mTLS / portal-issued API keys (Phase 2)
- Multi-line log parsing (Java stack traces, etc.) — log a TODO with
  expected impact and defer
- DenStream, CTSM, any second-tier detector
- Auto-deployment of NXLog
- Web UI / dashboard

## Acceptance criteria

1. Receiver runs locally, accepts auth'd POSTs, rejects bad ones
2. Per-source Drain instances correctly isolate template registries
3. Anomaly events match the agreed schema, written to JSONL
4. All listed tests pass
5. NXLog example config is complete and commented
6. From a clean checkout, the README walks me through standing up the
   receiver and pointing NXLog at it in under 30 minutes

## When done

Print:

1. The full command sequence to bring up the receiver locally
2. The NXLog config snippet to ship a single Windows log file
3. Anything you learned during implementation that should change the
   ADR-018 design (we'll fold those notes back in)
4. The estimated complexity for Phase 2 based on what you built
