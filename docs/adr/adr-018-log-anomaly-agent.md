# ADR-018 — Log Anomaly Detection Agent (Tier-1 / Tier-2)

## Context

Praxova currently has one agent type: helpdesk (poll-based ServiceNow ticket
processor). A new customer engagement requires monitoring Horizon Connection
Broker and App Volumes Manager logs on Windows servers, detecting anomalies
(specifically novel error patterns / unseen events), and routing them through
LLM-based triage to ServiceNow ticket creation.

This ADR establishes a second agent type — the log anomaly detector — and
the architectural patterns that will let future detector types (numeric
metrics via the parked praxova-sentinel/CTSM artifact, network telemetry,
etc.) follow the same shape.

## Task

Write `docs/adr/0018-log-anomaly-detection-agent.md` following the existing
ADR style in `docs/adr/` (read the most recent few — at minimum ADR-013 and
ADR-014 — to match tone, structure, and depth). Do not write code in this
task. The output is one ADR document.

## Honor these architectural facts

Read these files first and reflect them accurately in the ADR:

- `ARCHITECTURE.md` — the existing agent/portal/tool-server topology, the
  ServiceAccount / Capability / Workflow model, the dispatcher pattern
- `ROADMAP.md` — current v1.0 / v1.1 boundary; this work is not v1.0
- `docs/adr/0011-composable-workflows-and-pluggable-triggers.md` — the
  pluggable trigger architecture; the new "log anomaly event" is a trigger
- `docs/adr/0013-human-approval-gates.md` — the approval gate pattern that
  the triage workflow will use

If any of those files are missing or named differently, read the directory,
find the closest match, note any discrepancies in the ADR's "Open Questions"
section.

## Decisions to document (with rationale)

The ADR must cover and justify each of the following decisions:

1. **Two-tier architecture: Tier-1 cheap detector → Tier-2 LLM analyst.**
   Cost reasoning: ~100% of log lines hit the cheap detector, ~1% reach the
   LLM. Compare to the naive "feed everything to the LLM" alternative.

2. **New agent type, not a helpdesk extension.** The runtime shape is
   stream-processing (continuous), not poll-loop (periodic). Justify why
   reusing helpdesk-01 is the wrong architectural call even though the
   downstream workflow engine is shared.

3. **Drain3 for template extraction; novelty as the v1 anomaly criterion.**
   Why Drain3 over alternatives (logreduce, hand-written regex, embedding-
   based clustering). Why "new template appearing" is the right v1 signal
   for the stated customer goal of "new error patterns / unseen events."

4. **DenStream / CTSM explicitly deferred.** Document that distribution-shift
   detection (DenStream over template-count vectors) and forecasting-residual
   detection (CTSM via parked praxova-sentinel) are layered detectors that
   plug into the same agent in future iterations. The agent must be designed
   so this is straightforward.

5. **NXLog Community Edition as the log shipper, HTTPS to a centralized
   receiver in the agent.** Justify centralized parsing over per-shipper
   parsing. Note the alternatives (Filebeat, Vector) and why they're
   acceptable substitutes but not the default.

6. **Per-source Drain instances, not a single shared Drain instance.**
   Horizon CB logs and App Volumes logs have fundamentally different
   templates; mixing them would pollute the template registry. Document
   that "log source" becomes a first-class configuration entity in the
   portal — analogous to ServiceAccount / ToolServer / Capability.

7. **Template registry persistence in SQLite, not in-memory.** Survives
   agent restarts. Document the trade-off vs. fancier options (Redis,
   Postgres) — chosen for operational simplicity matching v1.0 norms.

8. **Anomaly events flow through the existing WorkflowEngine via a new
   "log-anomaly-event" trigger type.** This is the v1.1 cleanup work that
   ADR-011 anticipated. The workflow engine itself does not need changes —
   only a new TriggerExecutor implementation.

9. **The triage workflow uses the existing approval gate pattern.** Early
   deployment requires a human to confirm "yes, open a ticket" before the
   LLM-suggested ticket is filed. Document a configurable
   auto-approval threshold for later, but default to "all anomalies require
   approval" in v1.

## ADR sections to include

Match the existing ADR file structure. At minimum:

- **Status** (Proposed)
- **Context** (the customer ask, the architectural gap, prior ADRs that
  set the stage)
- **Decision** (each of the nine decisions above, with one paragraph of
  rationale each — not a bullet list, prose)
- **Consequences** (positive and negative; explicitly note technical debt
  this creates and what's deferred)
- **Implementation phases** (Phase 0/1/2 as scoped in the prompts; this is
  reference for future-us)
- **Open questions** (anything that should be revisited — auto-approval
  thresholds, multi-tenancy of the template registry across customers,
  retention policies for raw log lines, GDPR/PII concerns in template
  variable values)
- **References** (linked ADRs, external docs: Drain paper, NXLog docs,
  Cisco TSM model card)

## Out of scope for this ADR

- Any specific code or schemas
- The praxova-sentinel/CTSM design (that's its own future ADR)
- DenStream layer design (its own future ADR)
- The customer name, identifying details, or environment specifics

## Acceptance criteria

The ADR is complete when:

1. A reader unfamiliar with the work can understand *why* we're building
   a separate agent type and what shape it takes — without reading any code
2. Each of the nine decisions above has a clear rationale paragraph
3. Future maintainers know what was deferred and where to pick it up
4. ADR style matches existing ADRs in the directory

## When done

Print:

1. A summary of the ADR's main thesis in 3-5 sentences
2. Anything you flagged as an open question that I should think about
   before Saturday's coding starts
3. Any inconsistencies you found between this prompt and the existing
   architecture docs
