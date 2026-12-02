# ADR-019: Agent Quality Evaluation Loop (Sampling, Audit, and Remediation)

**Status**: Proposed  
**Date**: 2026-07-28  
**Decision Makers**: Alton  
**Depends On**: ADR-011 (Composable Workflows), ADR-013 (Human-in-the-Loop Approval), ADR-012 (Dynamic Classification Training)  
**Related**: TD-001 (dynamic classification), TD-004 (failed workflows route to escalation)

---

## 1. Problem Statement

ADR-013 gave Praxova a **pre-execution** control: a human reviews what the agent
*proposes to do* before it does it. That control is necessary but not sufficient.

It answers "is this specific action safe to take?" It does not answer:

- Is this agent getting **better or worse** over time?
- Which ticket types is it **reliably** handling, and which are quietly degrading?
- When the approval threshold is loosened (the ADR-013 trust gradient), what
  evidence justifies that decision beyond operator intuition?
- When something *is* wrong, is the fault the agent's, the ticket's, the workflow
  configuration's, or the infrastructure's?

There is currently no measurement. The trust gradient in ADR-013 is dialed by feel.

This ADR adds the **post-execution** control: a human reviews a statistically
selected sample of what the agent *actually did*, and that review feeds a closed
loop that raises an event when quality degrades.

> Front end: a human checks what it plans to do.  
> Back end: a human checks a sample of what it did.

### Why This Matters Commercially

The classification improvement loop is already identified as Praxova's key
differentiator. That loop currently has no instrumentation — we assert the system
gets better for each organization over time but cannot demonstrate it. A defensible
quality record per agent per ticket type is also the artifact an MSP hands to its
own customer, and is the natural input to SOC 2 / ISO 27001 evidence work already
scoped for v2.0.

---

## 2. The AOQL Framing: Right Philosophy, Wrong Tool

The originating mental model was **AOQL** (Average Outgoing Quality Limit) from
manufacturing acceptance sampling: inspect *n* units every *y* period, and if the
observed defect rate exceeds a threshold, raise an event.

### What Ports Directly

AOQL is meaningful only under **rectifying inspection** — outgoing quality is
*bounded* because rejected lots get 100% screened and defects removed. Praxova
already has the rectification mechanism: the approval gate and the escalation path.
That is unusual. Most AI evaluation systems measure without any bounded corrective
action attached, which makes the measurement decorative. This one has teeth.

The following AOQL concepts are adopted as-is:

| Concept | Praxova mapping |
|---|---|
| AQL (acceptable quality level) | Declared per-stratum agent defect rate we accept, `p₀` |
| RQL / LTPD (rejectable level) | Declared rate we must detect, `p₁` |
| Rectifying inspection | Quality hold → force approval gate / raise confidence threshold |
| Critical / Major / Minor defect classes | Adopted directly from MIL-STD-105 / ANSI Z1.4 |
| Normal / Tightened / Reduced inspection | Adopted directly (see §6) |

### What Does Not Port

1. **There are no lots.** Tickets arrive as an unbounded stream. Single and double
   sampling plans (Z1.4 style) assume a bounded lot that can be 100%-screened on
   rejection. There is nothing here to screen.

2. **Volume is too low for fixed-*n* acceptance sampling.** A representative MSP
   deployment runs ~200 tickets/week across ~6 ticket types — roughly 33 per
   stratum per week. Detecting a shift from 5% to 10% defect rate on a Shewhart
   p-chart at that *n* takes many weeks of accumulated subgroups.

3. **Defects are neither binary nor homogeneous.** "Reset the wrong user's
   password" and "the work note was terse" cannot share an AQL.

4. **The inspector is unreliable.** Approvers rubber-stamp. The gate's detection
   efficiency is well below 1.0, and escaped defects are precisely what an AOQ
   curve is about.

### Decision

**Keep AOQL as the governing philosophy. Replace the detection math with Wald's
Sequential Probability Ratio Test (SPRT).**

SPRT manufactures the missing lot boundary: each sequential test *is* a lot, and
its boundary is defined by accumulated evidence rather than by the calendar. It is
the closest thing to acceptance sampling that operates natively on a stream, and it
is materially more sample-efficient than fixed-*n* testing at low volume.

Approaches considered:

| Approach | Verdict |
|---|---|
| **A: Fixed-*n* periodic sampling + threshold** (original AOQL instinct) | ❌ No lot boundary. Poor power at 33 samples/stratum/week. Threshold choice is arbitrary and unanchored to a declared risk level. |
| **B: Shewhart p-chart** | ❌ Designed for large subgroups. Insensitive to the small sustained shifts that matter here. |
| **C: EWMA control chart** | ⚠️ Good small-shift sensitivity, streaming-native. Rejected as primary because it has no natural declared-risk interpretation and no clean "test closed, reset" semantic. Retained as a possible secondary trend view. |
| **D: Wald SPRT with declared α, β, p₀, p₁** | ✅ **Selected.** Streaming-native, self-terminating, minimal expected sample size, and preserves the AQL/RQL vocabulary the AOQL framing already supplies. |

---

## 3. Decisions

### D1 — Ground Truth Is a Senior-Technician Audit Sample

The primary defect definition is a **structured human review of a randomly selected
sample of completed workflow executions**, performed by a qualified reviewer.

Rejected as the primary instrument: **end-user satisfaction surveys.** IT CSAT
response rates run roughly 5–15% and skew heavily toward the dissatisfied. Estimating
a defect rate from a biased sample of *n*≈6 and then acting on it is not measurement.
Surveys also measure satisfaction, not correctness — a user can be entirely delighted
by the fast, courteous reset of the wrong account.

Signal hierarchy:

| Signal | Coverage | Cost | Role |
|---|---|---|---|
| Senior-tech audit sample | *n*/stratum | ~30 min/week/reviewer | **Ground truth.** Drives SPRT. |
| Approval-gate rejections + reason codes | 100% | Free (add codes to UI) | Free telemetry. Aims the audit. |
| Approver edits before approving | 100% | Free | Near-miss detection. |
| Ticket reopen / recontact within N days | 100% | Free | Escaped defects → gate detection efficiency. |
| End-user CSAT survey | Low, biased | Cheap | Lagging confirmation only. Never a trigger. |

Everything below the first row is free telemetry that tells us *where to point the
audit*. Only the audit feeds the SPRT.

### D2 — The Stratification Unit Is (Agent × Ticket Type)

Coarser stratification (per-agent) would reach statistical decisions faster, but the
resulting containment action — "hold this agent" — is a sledgehammer, and the
resulting training slice mixes unrelated failure modes.

Per-(agent × ticket_type) is selected because:

- Different ticket types will generally have **different qualified reviewers**.
  Ground truth is human, so the stratification must follow the humans.
- The containment action is surgical: hold password-reset, leave group-membership
  running.
- It yields a clean, homogeneous training slice if and when LoRA remediation is
  enabled.
- High-volume ticket types accumulate evidence — and therefore self-correct —
  fastest, which is the correct prioritization by itself.

The accepted cost is slower time-to-decision on low-volume strata. This is a
deliberate accuracy-over-speed trade.

### D3 — Phase 1 Is Detection Only; Remediation Is Manual

The loop raises events. Humans decide and act. Nothing is automatic.

This is both a prudence decision and a product-positioning decision. The ROADMAP
states explicitly that Praxova is not an autonomous agent, and an auto-tuning loop
firing off a signal we have not yet characterized is exactly the autonomous drift
the product claims not to do. It is also simply premature: we do not yet know the
base rates, the defect Pareto, or the reviewer behavior. Automating a control loop
before observing the process is the classic way to build a machine that chases noise.

---

## 4. Defect Taxonomy

### 4.1 Severity Classes (from ANSI Z1.4)

| Class | Definition | Handling |
|---|---|---|
| **Critical** | Action taken against the wrong entity; privilege granted beyond policy; credential or PII exposed in a work note; irreversible action taken without required approval. | **Zero tolerance.** Any single occurrence raises a `CriticalDefect` event immediately, independent of SPRT state. Also increments Λ. |
| **Major** | Misclassification; wrong workflow invoked; action correct but incomplete; should have escalated and did not; escalated something clearly in-policy. | SPRT-sampled. This is the class the AQL/RQL are declared against. |
| **Minor** | Clumsy or unclear communication; redundant work notes; cosmetic ticket hygiene. | Trend-tracked only. Never alerts, never trips a hold, never enters a training set. |

### 4.2 Attribution — The Load-Bearing Dimension

Every defect must be attributed. Only **Agent**-attributed defects feed the SPRT
governing agent quality.

| Attribution | Meaning | Routes to |
|---|---|---|
| `Agent` | Model reasoning or classification error | SPRT + remediation ladder |
| `TicketInput` | Request was ambiguous, malformed, or unanswerable as written | Input-quality Pareto |
| `WorkflowConfig` | Workflow graph, transitions, or thresholds are wrong | Config backlog |
| `ToolServer` | Tool server or target-system failure (e.g. LDAPS, timeout) | Infrastructure Pareto |
| `Policy` | Agent behaved as configured; the configured policy is wrong | Policy review |
| `Indeterminate` | Reviewer cannot determine cause from available evidence | Excluded from SPRT; tracked |

**Rationale.** Without this split, a flaky LDAPS connection trips agent quality
holds, and — once LoRA remediation is enabled — poisons the training set with
examples in which the agent did nothing wrong. The system would then fine-tune its
way around a network timeout. This is the single most important structural decision
in the ADR.

### 4.3 SPRT Accounting Rules

- `Pass` → Λ increments by the pass term.
- `Defect` with attribution `Agent`, class Critical or Major → Λ increments by the
  defect term.
- `Defect` with attribution ≠ `Agent` → counted as a **Pass** for the agent-quality
  SPRT (the agent did not err), and logged to its own Pareto.
- `Minor` class, any attribution → excluded from SPRT entirely.
- `Indeterminate` or `NotEvaluable` → excluded; a replacement sample is drawn.

**Known hazard of the third rule:** a stratum with a persistently broken tool server
accumulates agent "passes" and can promote to reduced inspection while delivering
poor outcomes. Two mitigations: (a) non-agent defect Paretos get their own alerting
independent of the SPRT, and (b) promotion to reduced inspection requires zero
defects of **any** attribution (§6).

---

## 5. Detection: Sequential Probability Ratio Test

### 5.1 Parameters

Defaults, configurable per stratum in the portal:

| Parameter | Default | Meaning |
|---|---|---|
| `p₀` (AQL) | 0.05 | Agent defect rate we accept |
| `p₁` (RQL) | 0.20 | Agent defect rate we must detect |
| `α` | 0.05 | False alarm risk (producer's risk) |
| `β` | 0.10 | Missed detection risk (consumer's risk) |
| `n_trunc` | 60 | Forced decision point |

### 5.2 Test Statistic

Maintain a running log-likelihood ratio `Λ` per stratum, initialized to 0. On each
completed, evaluable audit:

```
defect:  Λ += ln(p₁ / p₀)              = ln(0.20/0.05)      ≈ +1.3863
pass:    Λ += ln((1 - p₁) / (1 - p₀))  = ln(0.80/0.95)      ≈ -0.1719
```

Decision boundaries:

```
upper = ln((1 - β) / α)  = ln(18.0)    ≈ +2.8904   → REJECT stratum
lower = ln(β / (1 - α))  = ln(0.1053)  ≈ -2.2513   → ACCEPT stratum
```

- **Λ ≥ upper** → raise `QualityEvent(type=SprtReject)`. Reset Λ = 0, n = 0.
  Stratum moves to **tightened** inspection.
- **Λ ≤ lower** → stratum accepted. Reset Λ = 0, n = 0. Eligible for promotion
  toward **reduced** inspection per §6.
- **n ≥ n_trunc** → forced decision: reject if Λ > 0, else accept. Prevents a
  marginal stratum from drifting indefinitely without a verdict.

### 5.3 Expected Behavior

With the defaults above:

- 14 consecutive clean audits → accept.
- 3 agent defects early → reject (Λ ≈ 3.8 after 3 defects and 2 passes).
- Expected samples to decision ≈ **21–24** at either true rate.

At 33 tickets/stratum/week with 20% normal sampling (~7 audits/week), a typical
test closes in **3–4 weeks**. A badly broken stratum trips within days. This
slow-but-accurate profile is the accepted consequence of D2.

---

## 6. Sampling Rate: Z1.4 Switching Rules

A flat sampling rate spends reviewer attention uniformly, which is wrong — attention
should concentrate on strata that are new or struggling. Adopt normal / tightened /
reduced inspection.

| Level | Rate | Entry condition | Exit |
|---|---|---|---|
| **Tightened** | 100% (subject to reviewer budget cap) | New stratum (first 20 completed executions); or after any `SprtReject` or `CriticalDefect` | SPRT accept → Normal |
| **Normal** | 20%, floor 1/week | Default. SPRT accept from Tightened. | SPRT reject → Tightened; 2 consecutive accepts with zero defects of any attribution → Reduced |
| **Reduced** | 5%, floor 1/month | Two consecutive clean SPRT accepts | Any agent defect → Normal; SPRT reject → Tightened |

Cold-starting every new stratum at 100% inspection is not paranoia — it is process
qualification. We do not sample-inspect a process that has never been characterized.

### 6.1 Sample Selection

Selection is a **Bernoulli draw at execution-completion time**, evaluated by the
portal when a `WorkflowExecution` reaches a terminal state. No batch job, no queue
scan, no reviewer discretion in what gets looked at.

The weekly/monthly floors are enforced by a lightweight sweep that force-selects if
the period would otherwise close with fewer than the floor count.

Executions that terminated in `Escalate` **are** included in the sampling frame.
Over-escalation of clearly automatable tickets is a Major defect class, and the
classification step still ran.

---

## 7. Architecture

The sampler, audit queue, and SPRT engine all live in the **admin portal**. The
agent remains stateless and is not modified in Phase 1.

```
WorkflowExecution reaches terminal state
        │
        ▼
QualitySampler (portal hosted service)
  ├─ resolve stratum (agent_id, ticket_type)
  ├─ Bernoulli draw at stratum.sampling_rate
  └─ if selected → create AuditSample (status=Pending, assigned per reviewer_group)
        │
        ▼
Audit queue in portal UI  ──►  Reviewer completes structured review
        │                        (verdict, class, category, attribution, notes)
        ▼
AuditResult persisted
        │
        ▼
SprtEngine.Apply(stratum, result)
  ├─ update Λ, n
  ├─ boundary crossed? → QualityEvent + inspection level transition
  └─ persist stratum state
        │
        ▼
Quality dashboard + event notification (Phase 1 ends here — human acts manually)
```

### 7.1 Review UI Requirements

The single hardest requirement in this ADR: **the reviewer must be able to
reconstruct the execution on one screen.** Original ticket text, classification
output with confidence, full step trace, every tool call with request and response,
approval decision if any, and the resulting ServiceNow work notes.

A reviewer who has to go digging through container logs will skip the sample, and
skipped samples destroy the sampling frame (§10).

Verdict capture must be structured — enum verdict, enum class, enum category, enum
attribution, free-text notes. Free-text-only review produces data that cannot drive
a control loop or seed a training set.

---

## 8. Entity Model

```
QualityStratum
  id, agent_id FK, ticket_type
  inspection_level              ← Tightened | Normal | Reduced
  sampling_rate                 ← effective rate, derived from level, overridable
  aql_p0, rql_p1, alpha, beta, n_truncate
  sprt_lambda, sprt_n, sprt_started_at
  status                        ← Qualifying | Accepted | UnderReview | Unreliable
  reviewer_group                ← who audits this stratum
  hold_active                   ← Phase 2 containment hook; unused in Phase 1
  created_at, updated_at

AuditSample
  id, stratum_id FK, workflow_execution_id FK
  selected_at, selection_reason ← Bernoulli | Floor | Directed | Tightened
  assigned_to, due_at
  status                        ← Pending | Complete | Skipped | Expired

AuditResult
  id, audit_sample_id FK
  reviewer, decided_at
  verdict                       ← Pass | Defect | NotEvaluable
  defect_class                  ← Critical | Major | Minor | null
  defect_category               ← enum, see §4
  attribution                   ← Agent | TicketInput | WorkflowConfig | ToolServer | Policy | Indeterminate
  counted_in_sprt               ← bool, computed per §4.3; stored for auditability
  notes

QualityEvent
  id, stratum_id FK
  event_type                    ← SprtReject | CriticalDefect | SampleYieldLow | TruncatedReject
  raised_at, sprt_snapshot_json
  acknowledged_by, acknowledged_at
  resolution_action             ← enum, mirrors the remediation ladder (§9)
  resolution_notes, closed_at
```

`hold_active` ships in the schema from day one although nothing reads it in Phase 1.
It is the containment hook, and adding it later is a migration we do not need to
take. `counted_in_sprt` is stored rather than recomputed so that a later change to
the accounting rules does not silently rewrite history.

### 8.1 Portal API Surface

```
GET  /api/quality/strata                          → list with SPRT state and level
GET  /api/quality/strata/{id}                     → detail + recent audit history
PUT  /api/quality/strata/{id}/parameters          → AQL/RQL/α/β/rate overrides
GET  /api/quality/audits?status=pending&assignee= → reviewer work queue
GET  /api/quality/audits/{id}/reconstruction      → full execution replay payload
POST /api/quality/audits/{id}/result              → submit structured verdict
POST /api/quality/audits/{id}/skip                → explicit skip with reason
GET  /api/quality/events?acknowledged=false       → open quality events
POST /api/quality/events/{id}/acknowledge         → operator disposition
```

---

## 9. Remediation Ladder (Manual in Phase 1)

When a `QualityEvent` is raised, the operator works the ladder cheapest-and-most-
reversible first. The Pareto of defect categories and attributions tells them where
to start.

1. **Add or curate few-shot examples** for the affected ticket type (this is TD-001 /
   ADR-012 dynamic classification — the mechanism already exists).
2. **Adjust the confidence threshold** for that ticket type.
3. **Revise the classification prompt.**
4. **Change the workflow or policy** — if the Pareto points at `WorkflowConfig` or
   `Policy`, no amount of model work will help.
5. **LoRA adapter fine-tune** (deferred; see §11).

Step 5 carries two hard constraints, recorded here so they are not rediscovered later:

- **It exists only for self-hosted models.** ADR-006 supports Anthropic, OpenAI,
  Azure OpenAI, and Bedrock as first-class providers. For those deployments the
  ladder terminates at step 4. The evaluation system must therefore be
  **provider-agnostic**; only the remediation engine is provider-aware. A loop that
  silently no-ops for half of deployments is worse than no loop.
- **No adapter is ever auto-promoted.** A candidate must beat the incumbent on a
  frozen held-out evaluation set, then run in shadow or canary, then be promoted by
  a human.

---

## 10. Primary Failure Mode: Queue Rot

Manual audit systems die the same death. Samples pile up unreviewed, reviewers work
whichever ones look interesting, and ground truth quietly degrades into "whatever
the reviewer felt like looking at" — the same selection bias that disqualified
surveys in D1, wearing a lab coat.

Defenses, all Phase 1:

1. **Cap assigned samples per reviewer per week.** A reviewer who is over budget
   causes the stratum's effective sampling rate to be reduced *explicitly and
   visibly*, rather than silently through neglect.
2. **Expire samples after N days** (default 7) rather than letting them accumulate.
   Expired ≠ passed.
3. **Track sample yield as a first-class metric.** `yield = complete / assigned` per
   stratum. If yield < 0.70, the stratum's `status` flips to `Unreliable` and the UI
   states plainly that its SPRT result is not trustworthy. A control system that
   knows when it is blind is far safer than one that does not.
4. **Invest in the reconstruction view (§7.1).** The most effective anti-rot measure
   is making review fast.

---

## 11. Phasing

| Phase | Scope | Target |
|---|---|---|
| **1** | Schema; QualitySampler; audit queue + reconstruction review UI; SPRT engine; switching rules; QualityEvent + notification; yield tracking. **Alert only.** | v1.1 |
| **2** | Approval-rejection reason codes; approver-edit capture; ServiceNow reopen detection; `QualityHold` enforcement in WorkflowEngine (force approval / raise threshold). | v1.2 |
| **3** | CSAT survey as lagging signal; defect Pareto and trend dashboards; classification accuracy by type over time; gate detection-efficiency estimate. | v1.2 |
| **4** | Self-hosted only: training-set export from confirmed agent defects → LoRA adapter → frozen held-out eval → shadow/canary → human promotion. | v2.0 |

Phase 1 is deliberately the whole of the initial delivery. It is the smallest thing
that produces trustworthy data, and every later phase depends on having that data
first.

---

## 12. Consequences

**Positive**

- The ADR-013 trust gradient becomes evidence-driven rather than intuition-driven.
- Attribution splitting turns quality review into a general diagnostic instrument —
  it will surface infrastructure and configuration defects the team is not currently
  measuring at all.
- Produces the audit artifact needed for compliance exports (v2.0) and for MSP
  customer reporting.
- Creates a clean, correctly labeled corpus for future fine-tuning, built from the
  start with attribution — which is far harder to add retroactively.

**Negative / Accepted Costs**

- Ongoing reviewer time: ~30 min/week/reviewer per stratum group at normal
  inspection. This is a real operational cost that must be sold, not hidden.
- Slow time-to-decision on low-volume strata (3–4 weeks typical). Accepted under D2.
- New-stratum cold start at 100% inspection is front-loaded work at exactly the
  moment a deployment is busiest.
- SPRT is unfamiliar to most IT operators. The UI must present it as "this ticket
  type is qualifying / accepted / under review," not as a log-likelihood ratio.

---

## 13. Open Questions

1. **Reviewer qualification.** Does the portal model reviewer competency per ticket
   type, or is `reviewer_group` assignment sufficient? Deferred to Phase 1
   implementation.
2. **Inter-rater reliability.** Two reviewers of the same stratum may disagree on
   what a Major defect is. Worth double-assigning a small fraction of samples to
   measure agreement? Probably yes eventually; out of scope for Phase 1.
3. **Should `p₀`/`p₁` defaults differ by ticket type?** Password reset and NTFS
   permission changes plausibly warrant different acceptable rates. Ship one default,
   make it overridable, revisit with real data.
4. **Cross-stratum aggregation.** Is there a meaningful agent-level or
   deployment-level quality number, or does aggregating across strata with different
   AQLs produce a metric that is worse than useless? Leaning toward showing only
   stratum-level detail plus counts.

---

## 14. References

- ADR-011 — Composable Workflows & Pluggable Triggers
- ADR-012 — Dynamic Classification Training
- ADR-013 — Human-in-the-Loop Approval Steps
- ADR-006 — Admin Portal Config Service (LLM provider abstraction)
- ANSI/ASQ Z1.4 — Sampling Procedures and Tables for Inspection by Attributes
- Wald, A. (1945). *Sequential Tests of Statistical Hypotheses.* Annals of
  Mathematical Statistics, 16(2), 117–186.
- `docs/TECHNICAL_DEBT.md` — TD-001, TD-004
