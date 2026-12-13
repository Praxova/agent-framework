# ADR-021: Protected Principals at the Tool Server, and Explicit Action Approvals for Group and File Changes

**Status**: Proposed (implemented on branch `claude/quizzical-wilson-5e6738`, awaiting review and a lab run)
**Date**: 2026-12-13
**Decision Makers**: Alton
**Depends On**: ADR-005 (Windows tool server), ADR-013 (human-in-the-loop approval), ADR-016 (tool-server auth)
**Related**: TD-020, TD-021, TD-022, `env-setup/seed-tickets` (cases `group-remove`, `file-write`, `pw-reset-service-account`)

---

## 1. Problem Statement

Building the seed-ticket regression set showed three gaps in the seeded workflows and in the tool server:

1. **TD-020.** The group-membership sub-workflow always calls `ad-group-add`, so "remove Dana from Project-Atlas"
   adds Dana. It has no action approval and no `not_admin` check; the only human gate is the dispatcher's
   classification approval, which does not say add or remove and is skipped at confidence >= 0.99.
2. **TD-021.** The file-permissions sub-workflow always passes `permission: read`; a write request is closed as
   resolved with read access. No action approval either.
3. **TD-022.** Account protection is substring-based on the agent (`svc_` but not `svc-`) and exact-name-based on the
   tool server (`Administrator`, `krbtgt`), and the tool server compares the *requested* string, not the account the
   directory resolves it to. The tool server's user lookup also falls back to display-name and partial matches, so a
   requested name that is not protected can resolve to an account that is. A service account inside the delegated
   OU (`svc-praxova-agent` in `OU=ServiceAccounts,OU=PraxovaTest`) can therefore be reset by a clear ticket with no
   human involved.

The tool server is the trust boundary (the agent is the least-trusted component), so protection that depends on the
agent's checks or on the LLM's output is not protection.

## 2. Decision

1. **The tool server protects principals by what the directory says about them, after resolution.** Every AD
   operation that modifies a user (password reset, group add, group remove) and the NTFS grant (which now names the
   grantee by SID) resolves the user first and then refuses it when *any* of these holds:
   - its `sAMAccountName` is in `ProtectedAccounts` or matches an anchored glob in `ProtectedAccountPatterns`
     (default `admin*`, `*admin`, `adm-*`, `adm_*`, `adm.*`, `svc-*`, `svc_*`, `sa-*`, `sa_*`, `krbtgt*`, `*$`);
   - `adminCount` is 1 (AdminSDHolder-protected now or in the past);
   - it has a `servicePrincipalName` (a Kerberos service identity), or it is a managed service account;
   - its transitive group membership (`tokenGroups`) contains a built-in privileged group (by well-known SID/RID,
     so it works in any language) or a group named in `ProtectedGroups`;
   - its DN lies under an OU in `ProtectedOus` (default `OU=ServiceAccounts`, `OU=Domain Controllers`);
   - `AllowedUserOus` is configured and its DN is under none of them.
   Facts that cannot be read count as protected (fail closed). The requested string is also checked against the
   name rules before any directory call, as today.
2. **Groups are protected the same way**: by resolved `sAMAccountName` in `ProtectedGroups`, by a built-in
   privileged SID, or by `adminCount` = 1 (which SDProp sets on groups nested into protected groups).
3. **Direction and level are extracted, validated and bounded, then routed.** The classifier extracts
   `group_action` (`add`|`remove`) and `permission_level` (`read`|`write`), normalised in code from a fixed synonym
   list; anything else becomes `null`. The sub-workflows validate them with a new `allowed_values` check and escalate
   when they are missing or unknown. The group sub-workflow routes `add` to `ad-group-add` and `remove` to
   `ad-group-remove`; the file sub-workflow passes the level as `permission` (the tool server already accepts only
   `read` and `write` and now answers 400 for anything else).
4. **Both sub-workflows get an action approval** that names the user, the group or path, and the direction or level,
   and is seeded **without** `auto_approve_threshold` (always human, ADR-013 "week 1"). Operators can lower it in
   their customer copy as ADR-013 intends. The password-reset approvals keep 0.99: the tool server now refuses the
   accounts that made that dangerous.
5. **The agent's `not_admin` check uses anchored patterns, not substrings**, kept in step with the tool server's
   defaults, and is added to the group-membership sub-workflow. It is advisory (early escalation with a clear
   reason); the tool server is the enforcement point.
6. **Existing databases are upgraded by the seeder**, not by a data migration: the seeder recognises the old
   seeded shape (steps, transitions and step ruleset mappings) of `group-membership-sub` and `file-permissions-sub`
   (built-in and `customer-` copies) and rebuilds them in place, in a transaction on relational databases. A customer copy that an operator has edited is left alone and a warning is logged. A schema
   migration adds `Examples.ExpectedGroupAction` so the few-shot examples can teach the direction.

## 3. Design

### 3.1 Tool server

- `ToolServerSettings` gains `ProtectedAccountPatterns`, `ProtectedOus`, `AllowedUserOus` (all `string[]`).
- `ProtectedPrincipalPolicy` (pure, unit-tested) takes `DirectoryPrincipalFacts`
  (`SamAccountName`, `DistinguishedName`, `AdminCount`, `HasServicePrincipalName`, `IsManagedServiceAccount`,
  `GroupSids`, `FactsComplete`) and the SIDs of the configured protected groups, and returns a refusal reason or
  `null`. Built-in privileged SIDs: `S-1-5-32-544/548/549/550/551/552/557/578/580` and domain RIDs 498, 500, 502, 512,
  516, 517, 518, 519, 520, 521, 526, 527. Groups with no well-known SID (e.g. `DnsAdmins`) go in `ProtectedGroups`.
- Fail closed: an exception reading the facts, an empty `tokenGroups` (every user has at least its primary group),
  an empty `objectClass`, a missing SID or DN, or an error looking up a `ProtectedGroups` name refuses the change.
  A `ProtectedGroups` name that does not exist is logged as a warning and skipped.
- `ActiveDirectoryService` reads the facts from the resolved principal's `DirectoryEntry`
  (`RefreshCache(["tokenGroups", "adminCount", "servicePrincipalName", "objectClass"])`) and resolves
  `ProtectedGroups` names to SIDs. A new `ResolveModifiableUserAsync(username)` returns the resolved user's SID and
  `sAMAccountName`; the grant endpoint calls it and grants to the SID, so the ACE names the account that was checked
  (a group such as `Everyone` or `Domain Users` does not resolve as a user and is refused).
- Refusals are `PermissionDeniedException` (HTTP 403, as today) with a reason that names the rule, not the facts.

### 3.2 Agent

- `ClassifyExecutor`: the system instruction asks for `group_action` and `permission_level`; parsing normalises them
  (`add`, `grant`, `added` → `add`; `remove`, `revoke`, `delete`, `removed` → `remove`; `read`, `read-only`,
  `readonly`, `view` → `read`; `write`, `modify`, `read-write`, `readwrite`, `edit`, `change` → `write`; else `null`).
  `full control` is deliberately not mapped.
- `ValidateExecutor`: `not_admin` uses anchored globs (`admin*`, `*admin`, `adm-*`, `adm_*`, `adm.*`, `svc-*`, `svc_*`, `sa-*`, `sa_*`, `krbtgt*`, `*$`; a configured pattern
  without a wildcard keeps its old substring meaning); a new `allowed_values` check takes `{"allowed_values": {"group_action": ["add", "remove"]}}`.

### 3.3 Seeded workflows

```
group-membership-sub:  validate(user_exists, group_exists, not_admin, requester_authorized, allowed_values group_action)
                       → approve-group-change ("Add|Remove {{affected_user}} to/from {{target_group}}")
                       → [group_action == 'add'] execute-group-add (ad-group-add)
                       → [group_action == 'remove'] execute-group-remove (ad-group-remove)
                       → notify → end;  invalid / rejected / failed → escalate
file-permissions-sub:  validate(user_exists, path_exists, not_admin, requester_authorized, allowed_values permission_level)
                       → approve-permission-grant ("Grant {{permission_level}} on {{target_resource}} to {{affected_user}}")
                       → execute-permissions (ntfs-permission-grant, permission ← permission_level) → notify → end
```

Version goes to `2.0.0`. The seeder upgrade replaces steps, transitions and step-ruleset mappings of a workflow
whose steps still match the 1.0.0 seed exactly (names, types and configuration JSON); it keeps the workflow row and
id, so dispatcher `SubWorkflow` references stay valid.

## 4. Security Considerations

- **Secrets (rules 1–3):** no secrets added or logged. The new facts are logged by rule name only.
- **Agent least-trust (rule 4):** the agent gains no power. It may now call `ad-group-remove`, which the portal and the
  tool server already authorised for it; each call still needs a portal operation token. The new human approvals are
  enforced by the workflow the agent runs: the portal issues operation tokens without checking for an approved
  `ApprovalRequest`, and auto-approves server-side on the threshold and confidence the agent sends (ADR-013 as built).
  A compromised agent can therefore still call these capabilities directly; the tool server's protected-principal
  checks are the control it cannot bypass. Binding token issuance to an approved request is a follow-up (§6).
- **mTLS and operation tokens (rule 5):** unchanged. `CapabilityEndpointMap` is not widened. The tool server's
  checks get stricter; none is relaxed.
- **Approvals (rule 6):** two new human approvals; no existing one is weakened. Approvals still create
  `ApprovalRequest` records through the portal; auto-approval stays as ADR-013 defines it.
- **Audit (rule 6):** unchanged; every call still produces operation-token audit events in the portal.
- **TLS (rule 7):** unchanged.

## 5. Risks

- **Over-protection.** `adminCount` is sticky, so former admins are refused until it is cleared; an account with an
  SPN is refused. Both fail safe and produce a 403 that escalates the ticket.
- **Directory read failures** (e.g. `tokenGroups` unreadable for the service account) refuse every operation. The
  delegated service account must be able to read `tokenGroups` (Authenticated Users can, by default, through the
  "Pre-Windows 2000 Compatible Access" or "Windows Authorization Access Group" grants; verify in the lab).
- **Custom privileged groups** that are not AdminSDHolder-protected and not in `ProtectedGroups` are not detected;
  add them to `ProtectedGroups`.
- **Not testable on Linux.** The directory reads and the SID-based ACE run only on Windows; the pure policy, the
  endpoint validation and the agent and portal changes are unit-tested; the rest needs the lab seed run.
- **LLM extraction.** A wrong `group_action` is now caught by the human approval, which names the direction.

## 6. What We're NOT Doing

- Not changing the classification approval or the 0.99 threshold on password resets (separate decision).
- Not scoping operation tokens to the group or permission level (the token names the user or path only); the
  approval names them instead. A follow-up could add `group`/`permission` claims.
- Not binding operation-token issuance to an approved `ApprovalRequest` (capability, target, ticket), and not
  ignoring an agent-supplied auto-approve threshold when the step has none. Both are follow-ups.
- Not changing `ntfs-permission-revoke` (matches ACEs by name string, no protected-principal check) or protecting
  groups by OU (`ProtectedGroupOus`); follow-ups.
- Not adding an `ad-account-unlock` route (TD noted in CLAUDE.md).
- Not reorganising the lab OUs (moving service accounts out of the delegated OU stays a recommendation).

## 7. Implementation Phases

1. Tool server policy, settings, AD fact reads, grant-by-SID, 400 on unknown level; tests.
2. Agent classifier fields, `allowed_values`, anchored `not_admin`; tests.
3. Portal: `ExpectedGroupAction` column and export, seeded examples, sub-workflow 2.0.0 and seeder upgrade; tests.
4. Docs (TECHNICAL_DEBT, ARCHITECTURE, DEPLOYMENT, seed-tickets), seed cases without `known_issue`.
5. Lab: deploy the tool server with the new settings, run the seed tickets, then mark this ADR Accepted.
