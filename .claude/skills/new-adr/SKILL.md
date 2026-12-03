---
name: new-adr
description: Create the next-numbered ADR from the repo's ADR format and register it in docs/README.md. Usage /new-adr <title>.
argument-hint: "<title>"
disable-model-invocation: true
---
# New ADR

Title: `$ARGUMENTS` (if empty, ask for one).

1. Find the next number: list `docs/adr/` (match `[Aa][Dd][Rr]-0*NN` case-insensitively, take the highest NN, add 1). Today that is **020**. Numbers 007, 008 and 017 were never used; do not reuse them.
2. Create `docs/adr/ADR-0NN-<kebab-title>.md` (uppercase `ADR`) using the format of ADR-011/013/014/015:

```
# ADR-0NN: <Title>

**Status**: Proposed
**Date**: <today, YYYY-MM-DD>
**Decision Makers**: Alton
**Depends On**: <ADR-0XX ...>
**Related**: <ADR-0XX, TD-0XX ...>

---

## 1. Problem Statement
## 2. Decision
## 3. Design
## 4. Security Considerations
## 5. Risks
## 6. What We're NOT Doing
## 7. Implementation Phases
```
   Fill the sections with what the user told you; leave `TODO:` markers for anything unknown rather than inventing content. "Security Considerations" must state the effect on each invariant in `.claude/rules/security.md` (secret handling, mTLS and operation authorization, approval gates, audit, agent least-trust).
3. Add a line to the ADR list in `docs/README.md` in the same style: `- [ADR-0NN](adr/<file>): <short description>. Proposed.` (keep numeric order).
4. Do not touch other ADRs. Report the file path and the number used.
