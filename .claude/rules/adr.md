---
paths:
  - "docs/adr/**"
---
# ADR rules

- ADRs are written **before** the code they govern. Next number: highest in `docs/adr/` + 1. Missing numbers 007, 008 and 017 were never written: never reuse or cite them. File name `ADR-0NN-kebab-title.md` (the existing `adr-018-...` is lowercase; don't copy that). Use `/new-adr <title>`.
- Header (as in ADR-011/013/014/015): `# ADR-0NN: Title`, then `**Status**:`, `**Date**:`, `**Decision Makers**: Alton`, optional `**Depends On**:` / `**Related**:`, then `---`. Body is numbered sections: `1. Problem Statement` (or `Context & Motivation`), `2. Decision`, design sections, risks, `What We're NOT Doing`, implementation phases. ADR-016 uses the shorter Context / Decision / Rationale / Alternatives Considered / Consequences / Related form; both are acceptable.
- Status values in use: `Proposed`, `Accepted`, `Accepted — Implemented` (optionally with phase/date, e.g. `Part A Implemented; Parts B and C post-launch`). Update the status and `docs/README.md` when implementation lands.
- Accepted ADRs are history: don't rewrite decisions. Correct factual drift with a dated note, keep the original reasoning, and name the current system correctly (the product was formerly "Lucid IT Agent").
- Every ADR that touches secrets, mTLS, approvals or audit must state its effect on the security invariants in `.claude/rules/security.md`.
