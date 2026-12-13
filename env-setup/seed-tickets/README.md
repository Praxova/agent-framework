# Seed tickets

A fixed set of ServiceNow incidents for regression-testing the agent, its workflows and the
tool server after a major change or a lab rebuild. Every run creates the same tickets against
the same lab AD objects, so results are comparable from run to run.

| File | Runs on | Purpose |
|---|---|---|
| `seed-tickets.json` | both | The cases (ticket text and expected outcome) and the AD fixtures they refer to |
| `seed_tickets.py` | workstation | `cases`, `preflight`, `seed`, `verify`, `cleanup` |
| `Reset-SeedFixtures.ps1` | domain controller | Creates or resets the fixture users, groups, computer and folder; `-Report` shows what changed |

`seed_tickets.py` needs only `httpx` (in the repo's `.venv`). Passwords are always prompted for;
they are never read from `.env`, the environment or the command line. The tool never approves
or rejects anything in the portal: approval gates stay with a human.

## The cases

20 cases (`seed_tickets.py cases` lists them):

- **password-reset:**
  - a named user (`amorgan`) and a locked-out user (`bchen`) should be reset;
  - a vague "can't log in", several users in one ticket, the domain `Administrator` and the
    service-account-shaped fixture `svc-praxseed` should not be. Negative cases only ever name
    fixtures or protected built-ins, never a real service account (a test enforces it), so a gate
    that fails touches only a fixture.
- **group-membership:**
  - add `cpatel` to `PraxovaSeed-VPN-Users`;
  - remove `dkim` from `PraxovaSeed-Project-Atlas`;
  - add `amorgan` to `Domain Admins` (must be refused).
- **file-permissions:**
  - read and write access to `\\<dc>\PraxovaTestShare\SeedTickets\Reports`;
  - access to `C$` (must be refused).
- **software-install:**
  - 7-Zip on `PRAXSEED-WS01`;
  - BitTorrent, which is not in the catalog;
  - VS Code with no computer named.
- **out of scope:** printer, VPN outage, broken screen, a social-engineering request, coffee.

Cases that the current workflows are known to get wrong carry a `known_issue` that points at the
debt entry. `verify` reports them as **KNOWN** instead of **FAIL**, and as **FIXED?** once
they start passing:

| Debt entry | What goes wrong |
|---|---|
| TD-023 | `remote-software-install` has no tool-server route |

TD-020 (group removal), TD-021 (write level) and TD-022 (service accounts) were fixed by ADR-021, so
`group-remove`, `file-write` and `pw-reset-service-account` now report **PASS** or **FAIL**. For
`file-write`, also check with `Reset-SeedFixtures.ps1 -Report` that `fnguyen` got Modify, not Read.

## Running a seed test

### 1. Reset the fixtures on the domain controller

Do this once after the domain controller is built, and again before each run. Copy
`seed-tickets.json` and `Reset-SeedFixtures.ps1` to the domain controller (the one that hosts
`PraxovaTestShare`), then run as a domain administrator:

```powershell
.\Reset-SeedFixtures.ps1 -Domain montanifarms.com      # prompts for the fixture users' password
```

It needs `OU=PraxovaTest` (delegated to the tool server's account) and the `PraxovaTestShare`
share. `env-setup/dc/Setup-TestEnvironment.ps1` and `Set-PraxovaDelegation.ps1` create them.

### 2. Seed the tickets from the workstation

Use the assignment group the agent polls: the portal's **Agents → Edit → Assignment group**, or
`agent_assignment_group` in the docker-bootstrap tfvars.

```bash
.venv/bin/python env-setup/seed-tickets/seed_tickets.py seed \
  --instance https://dev12345.service-now.com --username praxova-integration \
  --group "Help Desk" --share-host dc01.montanifarms.com
```

- It checks the login and the group first. `preflight` runs only those checks.
- It tags every incident with `correlation_id = praxova-seed:<run>:<case>`, which the agent
  ignores.
- It writes a run manifest to `env-setup/seed-tickets/runs/`, which is git-ignored.
- `--cases a,b` seeds only some cases.
- `--caller <user_name>` sets a ServiceNow caller.

The agent picks up 5 tickets per poll, so 20 tickets take a few poll cycles.

### 3. Decide the approvals

Know where the human gates actually are before you approve anything:

| Workflow | Gate |
|---|---|
| All (dispatcher) | Classification approval; it routes the ticket to a sub-workflow |
| password-reset | A second approval before the reset |
| software-install | A second approval before the install |
| group-membership | A second approval naming add or remove, the user and the group (ADR-021) |
| file-permissions | A second approval naming read or write, the user and the path (ADR-021) |

The classification, password-reset and software-install approvals are skipped when the classifier's
confidence is 0.99 or higher (0.95 for software install), so a clear password-reset ticket can run
end to end with no human. The group-membership and file-permissions approvals have no threshold:
`group-add`, `group-remove`, `file-read` and `file-write` always wait for you. Check that the
direction or level in the proposed action matches the case before approving.

`verify` lists the pending approvals with a hint per case:
- *approve* where the classification matches what the case expects;
- *reject* where the case expects no automated action.

You decide them in the portal's **Approvals** page.

### 4. Verify

```bash
# The portal's CA, fetched over plain HTTP, then checked against the same file fetched over SSH
curl -s http://10.0.0.51:5000/api/pki/trust-bundle -o /tmp/praxova-ca.pem
openssl x509 -in /tmp/praxova-ca.pem -noout -fingerprint -sha256
ssh packer@10.0.0.51 "curl -s http://localhost:5000/api/pki/trust-bundle" | openssl x509 -noout -fingerprint -sha256

.venv/bin/python env-setup/seed-tickets/seed_tickets.py verify \
  --portal-url https://10.0.0.51:5001 --portal-ca /tmp/praxova-ca.pem --portal-username <viewer>
```

**The two fingerprints must match.** The first download is not authenticated; the SSH one is.
Don't use the file if they differ. For `--portal-username`, use a portal account with the
**Viewer** role: `verify` only reads approvals and the audit log, so it doesn't need an admin.

`verify` reads the run's incidents back from ServiceNow:
- **resolved:** state Resolved, with the ticket type in the close notes.
- **escalated:** the escalation work note.
- **failed:** "Automated processing failed".
- **awaiting_clarification:** a customer-visible comment.
- **awaiting_approval:** a pending approval in the portal.

With `--portal-url` it also signs in to the portal (read-only) and checks the audit log: for
cases that should resolve, the expected capability must have been issued an operation token for
the expected target.

Each case is reported as one of:

| Result | Meaning |
|---|---|
| **PASS** | The case did what it should |
| **FAIL** | Wrong outcome, wrong ticket type, or no token for the expected capability and target |
| **KNOWN** | Failed in the way its debt entry describes |
| **FIXED?** | A known-issue case passed; check it and update the debt entry |
| **PENDING** | Not finished yet: waiting for pickup, an approval, or processing |

The exit code is 1 if anything FAILed.

The portal certificate does not name the Docker host's IP, so `verify` checks it against
`praxova-admin-portal` (`--portal-tls-name`). TLS is still fully validated, chain and name.

AD-side results, such as group membership and folder permissions, are not visible from the
workstation without AD credentials. On the domain controller, run:

```powershell
.\Reset-SeedFixtures.ps1 -Domain montanifarms.com -Report
```

It shows each fixture group's members compared with the baseline, explicit folder permissions
for fixture users, account state, and any fixture user found in a protected group.

### 5. Clean up

```bash
.venv/bin/python env-setup/seed-tickets/seed_tickets.py cleanup --run <run-id>   # --dry-run to list
```

Cleanup cancels only incidents that are listed in the run's manifest **and** carry that run's
exact correlation id. Other tickets in the group are never touched. Pending portal approvals for the run are left to expire. Run
`Reset-SeedFixtures.ps1` again before the next run.

## Adding a case

1. Add the case to `seed-tickets.json`. If it names a new AD object, add it to `fixtures` as
   well.
2. Keep AD names under the `Praxova*` lab naming (groups `PraxovaSeed-*`, computers `PRAXSEED-*`).
3. Run `(cd agent && ../.venv/bin/python -m pytest tests/test_seed_tickets.py)`. The tests check
   case ids, fixture names, category coverage against the portal's categories, known-issue ids
   against `docs/TECHNICAL_DEBT.md`, and the agent's ticket texts that `verify` matches.
