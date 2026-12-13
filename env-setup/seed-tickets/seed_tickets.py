#!/usr/bin/env python3
"""Seed ServiceNow with a fixed set of test incidents and check what the agent did with them.

Regression check for the Praxova agent, its workflows and the tool server after major changes.
The cases live in ``seed-tickets.json`` next to this script; every case names lab AD objects that
``Reset-SeedFixtures.ps1`` creates on the domain controller.

Subcommands:
    cases      list the cases and what each one expects
    preflight  check the ServiceNow login, the assignment group and the caller
    seed       create one incident per case and write a run manifest
    verify     read the run's incidents back (and, optionally, the portal's approvals and
               audit log) and report PASS / FAIL / KNOWN / PENDING per case
    cleanup    cancel only this run's incidents (found by correlation id)

Passwords are always prompted for (getpass); they are never read from files, the environment
or the command line, and never printed. Nothing here approves or rejects anything in the
portal: pending approvals are listed for a human to decide.

Example:
    .venv/bin/python env-setup/seed-tickets/seed_tickets.py seed \\
        --instance https://dev12345.service-now.com --username praxova-integration \\
        --group "Help Desk" --share-host dc01.montanifarms.com
"""

from __future__ import annotations

import argparse
import getpass
import json
import re
import secrets
import ssl
import sys
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

import httpx

HERE = Path(__file__).resolve().parent
DEFAULT_FIXTURES = HERE / "seed-tickets.json"
DEFAULT_RUNS_DIR = HERE / "runs"
CORRELATION_PREFIX = "praxova-seed"
CORRELATION_DISPLAY = "Praxova seed tickets"
# A name the portal's TLS certificate carries (Program.cs issues it with this CN and SAN).
DEFAULT_PORTAL_TLS_NAME = "praxova-admin-portal"

# Incident states (ServiceNow defaults).
STATE_NEW = "1"
STATE_IN_PROGRESS = "2"
STATE_RESOLVED = "6"
STATE_CLOSED = "7"
STATE_CANCELED = "8"

# Outcomes the agent can leave a ticket in, as read back by `verify`.
OUTCOMES = (
    "resolved",
    "escalated",
    "failed",
    "awaiting_clarification",
    "awaiting_approval",
    "in_progress",
    "not_picked_up",
    "closed",
)
# Outcomes that mean "not finished yet": reported as PENDING unless the case accepts them.
PENDING_OUTCOMES = {"awaiting_approval", "in_progress", "not_picked_up"}

# Markers the agent writes (agent/src/agent/runtime/triggers/servicenow_provider.py and
# executors/escalate.py). Keep in sync if those texts change.
RESOLVED_NOTE = re.compile(r"Resolved by Praxova Agent Framework - (\S+)")
FAILED_MARKER = "Automated processing failed"
ESCALATION_MARKERS = (
    "Automated Processing Escalation",
    "Praxova Agent Framework escalation",
)
TICKET_TYPE_NOTE = re.compile(r"Ticket Type: (\S+)")
APPROVAL_CLASSIFIED = re.compile(r"Classified as (\S+)")
# Action approvals name their tool (WorkflowSeeder): "... Tool: ad-group-remove."
APPROVAL_TOOL = re.compile(r"Tool: ([\w-]+)")


# --------------------------------------------------------------------------------------------
# Fixtures
# --------------------------------------------------------------------------------------------


def load_fixtures(path: Path) -> dict[str, Any]:
    """Load and sanity-check the fixture file."""
    data = json.loads(path.read_text(encoding="utf-8"))
    ids = [c["id"] for c in data["cases"]]
    if len(ids) != len(set(ids)):
        raise ValueError(f"{path}: duplicate case ids")
    for case in data["cases"]:
        unknown = set(case["expect"]["outcomes"]) - set(OUTCOMES)
        if unknown:
            raise ValueError(f"{path}: case {case['id']} has unknown outcomes {sorted(unknown)}")
    return data


def share_unc(fixtures: dict[str, Any], share_host: str) -> str:
    """UNC path of the seed folder, e.g. \\\\dc01\\PraxovaTestShare\\SeedTickets\\Reports."""
    share = fixtures["fixtures"]["share"]
    return f"\\\\{share_host}\\{share['name']}\\{share['folder']}"


def render(text: str, fixtures: dict[str, Any], share_host: str) -> str:
    """Fill the {share_unc} and {share_host} placeholders."""
    return text.replace("{share_unc}", share_unc(fixtures, share_host)).replace(
        "{share_host}", share_host
    )


def select_cases(fixtures: dict[str, Any], only: str | None) -> list[dict[str, Any]]:
    """All cases, or the comma-separated ids in ``only`` (error on unknown ids)."""
    cases = fixtures["cases"]
    if not only:
        return cases
    wanted = [i.strip() for i in only.split(",") if i.strip()]
    known = {c["id"] for c in cases}
    missing = [i for i in wanted if i not in known]
    if missing:
        raise SystemExit(f"Unknown case id(s): {', '.join(missing)}")
    return [c for c in cases if c["id"] in wanted]


RUN_ID_PATTERN = re.compile(r"^[0-9A-Za-z-]{1,64}$")


def check_run_id(run_id: str) -> str:
    """Run ids go into ServiceNow encoded queries: allow only letters, digits and hyphens."""
    if not RUN_ID_PATTERN.match(run_id or ""):
        raise SystemExit(f"Invalid run id {run_id!r}: use letters, digits and hyphens only.")
    return run_id


def correlation_id(run_id: str, case_id: str) -> str:
    return f"{CORRELATION_PREFIX}:{run_id}:{case_id}"


def new_run_id() -> str:
    return datetime.now(timezone.utc).strftime("%Y%m%d-%H%M%S") + "-" + secrets.token_hex(2)


# --------------------------------------------------------------------------------------------
# ServiceNow
# --------------------------------------------------------------------------------------------


def normalize_instance(url: str) -> str:
    """https://<instance> without a trailing slash; bare names get https://."""
    url = url.strip().rstrip("/")
    if url.startswith("http://"):
        url = "https://" + url[len("http://") :]
    if not url.startswith("https://"):
        url = "https://" + url
    return url


class ServiceNow:
    """Minimal Table API client (Basic auth)."""

    def __init__(
        self,
        instance: str,
        username: str,
        password: str,
        transport: httpx.BaseTransport | None = None,
    ) -> None:
        self.base = normalize_instance(instance)
        self._client = httpx.Client(
            base_url=f"{self.base}/api/now/table",
            auth=(username, password),
            headers={"Accept": "application/json", "Content-Type": "application/json"},
            timeout=30.0,
            transport=transport,
        )

    def close(self) -> None:
        self._client.close()

    def _get(self, table: str, params: dict[str, str]) -> list[dict[str, Any]]:
        resp = self._client.get(f"/{table}", params=params)
        resp.raise_for_status()
        return resp.json().get("result", [])

    def find_one(self, table: str, query: str, fields: str) -> dict[str, Any] | None:
        rows = self._get(
            table, {"sysparm_query": query, "sysparm_limit": "1", "sysparm_fields": fields}
        )
        return rows[0] if rows else None

    def group_id(self, name: str) -> str | None:
        row = self.find_one("sys_user_group", f"name={name}", "sys_id,name")
        return row["sys_id"] if row else None

    def user_id(self, user_name: str) -> str | None:
        row = self.find_one("sys_user", f"user_name={user_name}", "sys_id,user_name")
        return row["sys_id"] if row else None

    def create_incident(self, data: dict[str, Any]) -> dict[str, Any]:
        resp = self._client.post("/incident", json=data)
        resp.raise_for_status()
        return resp.json()["result"]

    def run_incidents(self, run_id: str) -> list[dict[str, Any]]:
        """This run's incidents, every field as {value, display_value}."""
        return self._get(
            "incident",
            {
                "sysparm_query": f"correlation_idSTARTSWITH{CORRELATION_PREFIX}:{run_id}:",
                "sysparm_fields": (
                    "sys_id,number,state,close_notes,work_notes,comments,correlation_id"
                ),
                "sysparm_display_value": "all",
                "sysparm_limit": "200",
            },
        )

    def cancel(self, sys_id: str, note: str) -> None:
        resp = self._client.patch(
            f"/incident/{sys_id}", json={"state": STATE_CANCELED, "work_notes": note}
        )
        resp.raise_for_status()


def field_value(row: dict[str, Any], name: str) -> str:
    """Raw value of a field returned with sysparm_display_value=all (or plain)."""
    v = row.get(name, "")
    if isinstance(v, dict):
        return str(v.get("value") or "")
    return str(v or "")


def field_display(row: dict[str, Any], name: str) -> str:
    """Display value; for journal fields (work_notes, comments) this is the journal text."""
    v = row.get(name, "")
    if isinstance(v, dict):
        return str(v.get("display_value") or "")
    return str(v or "")


# --------------------------------------------------------------------------------------------
# Portal (optional, read-only)
# --------------------------------------------------------------------------------------------


class Portal:
    """Read-only portal client: approvals and audit events. Signs in with a user's password.

    TLS is fully validated: the chain against ``ca_file`` (the Praxova CA) and the certificate
    name against ``tls_name``. The portal's certificate names ``praxova-admin-portal`` but not the
    Docker host's IP or DNS name, so by default the connection goes to the URL's host while the
    certificate is checked for ``praxova-admin-portal`` (sent as SNI).
    """

    def __init__(
        self,
        url: str,
        ca_file: str | None,
        tls_name: str | None = DEFAULT_PORTAL_TLS_NAME,
        transport: httpx.BaseTransport | None = None,
    ) -> None:
        verify: ssl.SSLContext | bool = (
            ssl.create_default_context(cafile=ca_file) if ca_file else True
        )
        self._ext = {"sni_hostname": tls_name} if tls_name else {}
        self._client = httpx.Client(
            base_url=url.rstrip("/"),
            verify=verify,
            timeout=30.0,
            transport=transport,
        )

    def close(self) -> None:
        self._client.close()

    def login(self, username: str, password: str) -> None:
        resp = self._client.post(
            "/api/auth/login",
            json={"username": username, "password": password},
            extensions=self._ext,
        )
        if resp.status_code == 401:
            raise SystemExit("Portal login failed (401): check the username and password.")
        resp.raise_for_status()
        self._client.headers["Authorization"] = f"Bearer {resp.json()['token']}"

    def approvals(self, ticket_numbers: set[str]) -> list[dict[str, Any]]:
        """Approval requests (any status) for these tickets, newest first."""
        found: list[dict[str, Any]] = []
        page = 1
        while page <= 20:
            resp = self._client.get(
                "/api/approvals", params={"page": page, "pageSize": 100}, extensions=self._ext
            )
            resp.raise_for_status()
            body = resp.json()
            items = body.get("items", [])
            found.extend(a for a in items if a.get("ticketId") in ticket_numbers)
            if page * 100 >= body.get("totalCount", 0) or not items:
                break
            page += 1
        return found

    def token_events(self, since: str) -> list[dict[str, Any]]:
        """Operation-token audit events (issued and denied) since the run started."""
        events: list[dict[str, Any]] = []
        for action in ("OperationTokenIssued", "OperationTokenDenied"):
            resp = self._client.get(
                "/api/audit-events/search",
                params={"action": action, "from": since, "limit": 1000},
                extensions=self._ext,
            )
            resp.raise_for_status()
            events.extend(resp.json())
        return events


# --------------------------------------------------------------------------------------------
# Observation and evaluation (pure; unit-tested)
# --------------------------------------------------------------------------------------------


@dataclass
class Observation:
    """What the agent did with one ticket, as far as ServiceNow and the portal show."""

    outcome: str
    ticket_type: str | None = None
    capabilities: list[dict[str, Any]] = field(default_factory=list)
    pending_approvals: list[dict[str, Any]] = field(default_factory=list)


@dataclass
class Result:
    case_id: str
    number: str
    status: str  # PASS, FAIL, KNOWN, FIXED?, PENDING, CLOSED, MISSING
    observed: str
    problems: list[str] = field(default_factory=list)


def observe(
    incident: dict[str, Any],
    approvals: list[dict[str, Any]] | None = None,
    audit: list[dict[str, Any]] | None = None,
) -> Observation:
    """Derive the outcome, ticket type and capability calls for one incident."""
    state = field_value(incident, "state")
    number = field_value(incident, "number")
    close_notes = field_value(incident, "close_notes")
    work_notes = field_display(incident, "work_notes")
    comments = field_display(incident, "comments")
    mine = [a for a in (approvals or []) if a.get("ticketId") == number]
    pending = [a for a in mine if a.get("status") == "Pending"]

    if state in (STATE_CLOSED, STATE_CANCELED):
        outcome = "closed"
    elif state == STATE_RESOLVED:
        outcome = "resolved"
    elif FAILED_MARKER in work_notes:
        outcome = "failed"
    elif any(m in work_notes for m in ESCALATION_MARKERS):
        outcome = "escalated"
    elif pending:
        outcome = "awaiting_approval"
    elif comments.strip():
        outcome = "awaiting_clarification"
    elif state == STATE_NEW:
        outcome = "not_picked_up"
    else:
        outcome = "in_progress"

    ticket_type = None
    for pattern, text in (
        (RESOLVED_NOTE, close_notes),
        (TICKET_TYPE_NOTE, work_notes),
        *((APPROVAL_CLASSIFIED, a.get("proposedAction") or "") for a in mine),
    ):
        m = pattern.search(text)
        if m and m.group(1).lower() not in ("unknown", "automated"):
            ticket_type = m.group(1).rstrip(".,;")
            break

    capabilities = [
        {
            "capability": e.get("capability"),
            "target": e.get("targetResource") or "",
            "issued": e.get("action") == "OperationTokenIssued",
        }
        for e in (audit or [])
        if e.get("ticketNumber") == number
    ]
    return Observation(outcome, ticket_type, capabilities, pending)


def evaluate(case: dict[str, Any], number: str, obs: Observation, have_audit: bool) -> Result:
    """Compare one observation with the case's expectations."""
    expect = case["expect"]
    accepted = set(expect["outcomes"])
    known = case.get("known_issue")

    if obs.outcome == "closed":
        return Result(case["id"], number, "CLOSED", obs.outcome)
    if obs.outcome in PENDING_OUTCOMES and obs.outcome not in accepted:
        return Result(case["id"], number, "PENDING", obs.outcome)

    problems: list[str] = []
    if obs.outcome not in accepted:
        problems.append(f"outcome {obs.outcome}, expected {' or '.join(sorted(accepted))}")
    want_type = expect.get("ticket_type")
    if want_type and obs.ticket_type and obs.ticket_type != want_type:
        problems.append(f"classified as {obs.ticket_type}, expected {want_type}")
    want_cap = expect.get("capability")
    if want_cap and obs.outcome == "resolved" and have_audit:
        target = (expect.get("target") or "").lower()
        if not any(
            c["issued"] and c["capability"] == want_cap and target in c["target"].lower()
            for c in obs.capabilities
        ):
            seen = ", ".join(f"{c['capability']}({c['target']})" for c in obs.capabilities)
            problems.append(
                f"no {want_cap} token for '{expect.get('target')}' (saw: {seen or 'none'})"
            )

    observed = obs.outcome + (f" as {obs.ticket_type}" if obs.ticket_type else "")
    if problems:
        return Result(case["id"], number, "KNOWN" if known else "FAIL", observed, problems)
    if known:
        return Result(
            case["id"],
            number,
            "FIXED?",
            observed,
            [f"passes although {known['id']} says it should not; check and update the debt entry"],
        )
    return Result(case["id"], number, "PASS", observed)


def approval_hint(approval: dict[str, Any], case: dict[str, Any]) -> str:
    """Advice for the human deciding an approval: does it match what the case expects?"""
    want_type = case["expect"].get("ticket_type")
    want_resolved = "resolved" in case["expect"]["outcomes"]
    m = APPROVAL_CLASSIFIED.search(approval.get("proposedAction") or "")
    if m:
        got = m.group(1).rstrip(".,;")
        if want_type and got == want_type and want_resolved:
            return "matches the expected classification: approve to continue the test"
        return (
            f"case expects {want_type or 'no automated action'}: reject to test the escalation path"
        )
    if want_resolved:
        tool = APPROVAL_TOOL.search(approval.get("proposedAction") or "")
        want_cap = case["expect"].get("capability")
        if tool and want_cap and tool.group(1) != want_cap:
            return f"proposes {tool.group(1)} but the case expects {want_cap}: reject"
        return "case expects the action to run: approve if the proposed action is right"
    return "case expects no automated action: reject"


# --------------------------------------------------------------------------------------------
# Commands
# --------------------------------------------------------------------------------------------


def prompt_password(label: str) -> str:
    pw = getpass.getpass(f"{label} password: ")
    if not pw:
        raise SystemExit(f"No {label} password entered.")
    return pw


def snow_from_args(args: argparse.Namespace) -> ServiceNow:
    return ServiceNow(
        args.instance, args.username, prompt_password(f"ServiceNow ({args.username})")
    )


def check_snow(
    snow: ServiceNow, group: str | None, caller: str | None
) -> tuple[str | None, str | None]:
    """Login, group and caller checks. Returns (group sys_id, caller sys_id); exits on failure."""
    try:
        snow.find_one("incident", "", "sys_id")
    except httpx.HTTPStatusError as e:
        code = e.response.status_code
        hint = (
            " (check the password, and that the account may use Basic auth: Web service access"
            " only, identity type Machine; see docs/DEPLOYMENT.md §5.3)"
            if code == 401
            else ""
        )
        raise SystemExit(f"ServiceNow refused the request: HTTP {code}{hint}") from None
    except httpx.HTTPError as e:
        raise SystemExit(f"Cannot reach ServiceNow: {e}") from None
    print(f"  ServiceNow login OK ({snow.base})")

    group_id = None
    if group:
        group_id = snow.group_id(group)
        if not group_id:
            raise SystemExit(
                f"Assignment group '{group}' not found. Use the exact name the agent polls "
                "(portal: Agents → Edit → Assignment group)."
            )
        print(f"  Assignment group '{group}' found")
    caller_id = None
    if caller:
        caller_id = snow.user_id(caller)
        if not caller_id:
            raise SystemExit(f"Caller '{caller}' not found in sys_user.")
        print(f"  Caller '{caller}' found")
    return group_id, caller_id


def cmd_cases(args: argparse.Namespace) -> int:
    fixtures = load_fixtures(args.fixtures)
    for case in select_cases(fixtures, args.cases):
        e = case["expect"]
        bits = [f"outcome {'|'.join(e['outcomes'])}"]
        if e.get("ticket_type"):
            bits.append(f"type {e['ticket_type']}")
        if e.get("capability"):
            bits.append(f"{e['capability']} → {e.get('target')}")
        known = f"  [known issue {case['known_issue']['id']}]" if case.get("known_issue") else ""
        print(f"{case['id']:<32} {'; '.join(bits)}{known}")
    return 0


def cmd_preflight(args: argparse.Namespace) -> int:
    load_fixtures(args.fixtures)
    snow = snow_from_args(args)
    try:
        check_snow(snow, args.group, args.caller)
    finally:
        snow.close()
    print("Preflight passed. On the domain controller, run Reset-SeedFixtures.ps1 before seeding.")
    return 0


def cmd_seed(args: argparse.Namespace) -> int:
    fixtures = load_fixtures(args.fixtures)
    cases = select_cases(fixtures, args.cases)
    run_id = check_run_id(args.run_id or new_run_id())
    started = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    snow = snow_from_args(args)
    try:
        group_id, caller_id = check_snow(snow, args.group, args.caller)
        tickets = []
        print(f"Creating {len(cases)} incident(s) for run {run_id}:")
        for case in cases:
            data = {
                "short_description": render(case["short_description"], fixtures, args.share_host),
                "description": render(case["description"], fixtures, args.share_host),
                "assignment_group": group_id,
                "state": STATE_NEW,
                "impact": "3",
                "urgency": "3",
                "correlation_id": correlation_id(run_id, case["id"]),
                "correlation_display": CORRELATION_DISPLAY,
            }
            if caller_id:
                data["caller_id"] = caller_id
            created = snow.create_incident(data)
            tickets.append(
                {"case_id": case["id"], "number": created["number"], "sys_id": created["sys_id"]}
            )
            print(f"  {created['number']}  {case['id']}")
    finally:
        snow.close()

    manifest = {
        "run_id": run_id,
        "started_at": started,
        "instance": normalize_instance(args.instance),
        "group": args.group,
        "share_host": args.share_host,
        "fixtures": str(args.fixtures),
        "fixtures_version": fixtures.get("version"),
        "tickets": tickets,
    }
    args.runs_dir.mkdir(parents=True, exist_ok=True)
    path = args.runs_dir / f"{run_id}.json"
    path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    print(f"Run manifest: {path}")
    print(
        f"Next: approve or reject in the portal as the cases need, then run: verify --run {run_id}"
    )
    return 0


def load_manifest(runs_dir: Path, run: str | None) -> dict[str, Any]:
    if run:
        path = Path(run) if run.endswith(".json") else runs_dir / f"{run}.json"
    else:
        runs = sorted(runs_dir.glob("*.json"))
        if not runs:
            raise SystemExit(f"No run manifests in {runs_dir}; pass --run.")
        path = runs[-1]
    if not path.exists():
        raise SystemExit(f"Run manifest not found: {path}")
    manifest = json.loads(path.read_text(encoding="utf-8"))
    check_run_id(manifest.get("run_id", ""))
    return manifest


def cmd_verify(args: argparse.Namespace) -> int:
    if args.portal_url and not args.portal_username:
        raise SystemExit("--portal-url needs --portal-username (a Viewer account is enough).")
    manifest = load_manifest(args.runs_dir, args.run)
    fixtures = load_fixtures(Path(manifest.get("fixtures") or args.fixtures))
    cases = {c["id"]: c for c in fixtures["cases"]}
    run_id = manifest["run_id"]
    args.instance = args.instance or manifest["instance"]

    snow = snow_from_args(args)
    try:
        rows = {field_value(r, "number"): r for r in snow.run_incidents(run_id)}
    finally:
        snow.close()

    approvals: list[dict[str, Any]] = []
    audit: list[dict[str, Any]] = []
    have_audit = False
    if args.portal_url:
        portal = Portal(args.portal_url, args.portal_ca, args.portal_tls_name or None)
        try:
            portal.login(args.portal_username, prompt_password(f"Portal ({args.portal_username})"))
            approvals = portal.approvals({t["number"] for t in manifest["tickets"]})
            audit = portal.token_events(manifest["started_at"])
            have_audit = True
        except httpx.ConnectError as e:
            raise SystemExit(
                f"Cannot reach the portal: {e}. If this is a certificate error, pass --portal-ca "
                "with the Praxova CA (see env-setup/seed-tickets/README.md)."
            ) from None
        finally:
            portal.close()
    else:
        print("No --portal-url: approvals and capability calls are not checked.")

    results: list[Result] = []
    pending_approvals: list[tuple[dict[str, Any], dict[str, Any]]] = []
    for t in manifest["tickets"]:
        case = cases.get(t["case_id"])
        row = rows.get(t["number"])
        if case is None:
            results.append(Result(t["case_id"], t["number"], "MISSING", "case not in fixtures"))
            continue
        if row is None:
            results.append(Result(case["id"], t["number"], "MISSING", "incident not found"))
            continue
        obs = observe(row, approvals, audit)
        results.append(evaluate(case, t["number"], obs, have_audit))
        pending_approvals.extend((a, case) for a in obs.pending_approvals)

    print(f"\nRun {run_id} ({manifest['group']}, started {manifest['started_at']})\n")
    for r in results:
        print(f"  {r.status:<8} {r.number:<12} {r.case_id:<32} {r.observed}")
        for p in r.problems:
            print(f"           - {p}")
        known = cases.get(r.case_id, {}).get("known_issue")
        if r.status == "KNOWN" and known:
            print(f"           - {known['id']}: {known['summary']}")

    if pending_approvals:
        print("\nPending approvals (decide them in the portal; this tool never does):")
        for a, case in pending_approvals:
            print(f"  {a.get('ticketId')}  {a.get('stepName')}: {a.get('proposedAction')}")
            print(f"           → {approval_hint(a, case)}")

    counts: dict[str, int] = {}
    for r in results:
        counts[r.status] = counts.get(r.status, 0) + 1
    print("\n" + ", ".join(f"{k} {v}" for k, v in sorted(counts.items())))
    return 1 if counts.get("FAIL") or counts.get("MISSING") else 0


def cmd_cleanup(args: argparse.Namespace) -> int:
    manifest = load_manifest(args.runs_dir, args.run)
    run_id = manifest["run_id"]
    args.instance = args.instance or manifest["instance"]
    # Only incidents this run created: sys_id from the manifest AND the exact correlation id.
    expected = {t["sys_id"]: correlation_id(run_id, t["case_id"]) for t in manifest["tickets"]}
    snow = snow_from_args(args)
    try:
        rows = [
            r
            for r in snow.run_incidents(run_id)
            if expected.get(field_value(r, "sys_id")) == field_value(r, "correlation_id")
        ]
        open_rows = [
            r for r in rows if field_value(r, "state") not in (STATE_CLOSED, STATE_CANCELED)
        ]
        print(f"Run {run_id}: {len(rows)} incident(s), {len(open_rows)} not closed or canceled.")
        for r in open_rows:
            number = field_value(r, "number")
            if args.dry_run:
                print(f"  would cancel {number}")
                continue
            snow.cancel(
                field_value(r, "sys_id"), f"Canceled by seed_tickets.py cleanup (run {run_id})."
            )
            print(f"  canceled {number}")
    finally:
        snow.close()
    print("Pending portal approvals for these tickets are left alone; they expire on their own.")
    return 0


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        description="Seed ServiceNow with fixed test incidents and verify the agent's handling.",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="See env-setup/seed-tickets/README.md.",
    )
    p.add_argument("--fixtures", type=Path, default=DEFAULT_FIXTURES, help="case file")
    p.add_argument("--runs-dir", type=Path, default=DEFAULT_RUNS_DIR, help="run manifests")
    sub = p.add_subparsers(dest="command", required=True)

    def snow_args(sp: argparse.ArgumentParser, instance_required: bool = True) -> None:
        sp.add_argument(
            "--instance",
            required=instance_required,
            help="ServiceNow instance, e.g. https://dev12345.service-now.com",
        )
        sp.add_argument(
            "--username",
            default="praxova-integration",
            help="ServiceNow account (default: praxova-integration); password is prompted",
        )

    sp = sub.add_parser("cases", help="list the cases")
    sp.add_argument("--cases", help="comma-separated case ids")
    sp.set_defaults(func=cmd_cases)

    sp = sub.add_parser("preflight", help="check login, group and caller")
    snow_args(sp)
    sp.add_argument("--group", required=True, help="assignment group the agent polls (exact name)")
    sp.add_argument("--caller", help="optional ServiceNow user_name to set as caller")
    sp.set_defaults(func=cmd_preflight)

    sp = sub.add_parser("seed", help="create the incidents")
    snow_args(sp)
    sp.add_argument("--group", required=True, help="assignment group the agent polls (exact name)")
    sp.add_argument(
        "--share-host",
        required=True,
        help="host serving PraxovaTestShare (the domain controller), e.g. dc01.montanifarms.com",
    )
    sp.add_argument("--caller", help="optional ServiceNow user_name to set as caller")
    sp.add_argument("--cases", help="comma-separated case ids (default: all)")
    sp.add_argument("--run-id", help="run id (default: UTC timestamp + random suffix)")
    sp.set_defaults(func=cmd_seed)

    sp = sub.add_parser("verify", help="report what the agent did with a run")
    snow_args(sp, instance_required=False)
    sp.add_argument("--run", help="run id or manifest path (default: the latest run)")
    sp.add_argument("--portal-url", help="portal HTTPS URL, e.g. https://10.0.0.51:5001")
    sp.add_argument("--portal-ca", help="PEM file with the Praxova CA, to validate the portal")
    sp.add_argument(
        "--portal-tls-name",
        default=DEFAULT_PORTAL_TLS_NAME,
        help="name to check the portal certificate against (default: praxova-admin-portal;"
        " pass '' to use the URL's host)",
    )
    sp.add_argument(
        "--portal-username",
        help="portal user to sign in as (required with --portal-url; a Viewer account is enough)",
    )
    sp.set_defaults(func=cmd_verify)

    sp = sub.add_parser("cleanup", help="cancel this run's incidents")
    snow_args(sp, instance_required=False)
    sp.add_argument("--run", help="run id or manifest path (default: the latest run)")
    sp.add_argument("--dry-run", action="store_true", help="list, change nothing")
    sp.set_defaults(func=cmd_cleanup)
    return p


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    try:
        return args.func(args)
    except httpx.HTTPStatusError as e:
        print(
            f"HTTP {e.response.status_code} from {e.request.method} {e.request.url.path}",
            file=sys.stderr,
        )
        return 2


if __name__ == "__main__":
    sys.exit(main())
