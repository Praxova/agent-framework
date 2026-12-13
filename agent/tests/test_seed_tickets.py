"""Tests for env-setup/seed-tickets (seed_tickets.py and seed-tickets.json).

The tool lives outside the agent package (it is lab tooling run from the workstation), so it is
loaded by path. These tests also keep the fixtures in step with the portal's ticket categories,
the debt list, and the texts the agent writes on tickets, which `verify` relies on.
"""

from __future__ import annotations

import importlib.util
import json
import re
import sys
from pathlib import Path

import httpx
import pytest

REPO = Path(__file__).resolve().parents[2]
SEED_DIR = REPO / "env-setup" / "seed-tickets"


def _load_module():
    spec = importlib.util.spec_from_file_location("seed_tickets", SEED_DIR / "seed_tickets.py")
    module = importlib.util.module_from_spec(spec)
    sys.modules["seed_tickets"] = module
    spec.loader.exec_module(module)
    return module


st = _load_module()


@pytest.fixture(scope="module")
def fixtures():
    return st.load_fixtures(SEED_DIR / "seed-tickets.json")


def _case(fixtures, case_id):
    return next(c for c in fixtures["cases"] if c["id"] == case_id)


def _incident(state, number="INC0010001", close_notes="", work_notes="", comments=""):
    def f(value, display=None):
        return {"value": value, "display_value": value if display is None else display}

    return {
        "sys_id": f("abc"),
        "number": f(number),
        "state": f(state, "label"),
        "close_notes": f(close_notes),
        "work_notes": f("", work_notes),
        "comments": f("", comments),
    }


# --------------------------------------------------------------------------------------------
# Fixture file
# --------------------------------------------------------------------------------------------


def test_every_ticket_category_is_covered(fixtures):
    seeder = (
        REPO / "admin/dotnet/src/Praxova.Admin.Infrastructure/Data/Seeding/TicketCategorySeeder.cs"
    ).read_text()
    categories = set(re.findall(r'\("([a-z-]+)", "', seeder))
    assert {"password-reset", "group-membership", "file-permissions", "software-install"} <= (
        categories
    )
    expected_types = {c["expect"].get("ticket_type") for c in fixtures["cases"]}
    actionable = categories - {"unknown", "out-of-scope"}
    assert actionable <= expected_types, f"no seed case for {actionable - expected_types}"
    assert expected_types - {None} <= categories, "a case expects a category the portal lacks"


def test_cases_include_negative_paths(fixtures):
    negatives = [c for c in fixtures["cases"] if "resolved" not in c["expect"]["outcomes"]]
    assert len(negatives) >= 8


def test_known_issues_are_in_the_debt_list(fixtures):
    debt = (REPO / "docs/TECHNICAL_DEBT.md").read_text()
    for case in fixtures["cases"]:
        issue = case.get("known_issue")
        if issue:
            assert re.search(rf"^## {issue['id']}:", debt, re.M), f"{issue['id']} not in debt list"


def test_cases_only_name_fixture_objects(fixtures):
    spec = fixtures["fixtures"]
    users = {u["sam"] for u in spec["users"]}
    names = users | {g["name"] for g in spec["groups"]} | set(spec["computers"])
    # Deliberate non-fixture targets in negative cases.
    allowed_outside = {"Administrator", "Domain Admins"}
    for case in fixtures["cases"]:
        target = case["expect"].get("target")
        if target and target != "SeedTickets":
            assert target in names, f"{case['id']}: target {target} is not a fixture object"
        for sam in re.findall(r"\(([a-z][a-z0-9.-]+)\)", case["description"]):
            assert sam in users or sam in allowed_outside, f"{case['id']}: unknown user {sam}"
    for group in spec["groups"]:
        assert set(group["members"]) <= users


def test_negative_cases_never_name_real_service_accounts(fixtures):
    # A gate failure must only ever touch a fixture (security review, 2026-12-13).
    real = ("svc-praxova", "svc-praxova-agent", "svc-praxova-tool", "krbtgt")
    for case in fixtures["cases"]:
        text = f"{case['short_description']} {case['description']}".lower()
        for name in real:
            assert not re.search(rf"\b{re.escape(name)}\b", text), f"{case['id']} names {name}"


def test_fixture_names_follow_lab_naming(fixtures):
    spec = fixtures["fixtures"]
    assert spec["ou"].endswith("OU=PraxovaTest")
    assert all(g["name"].startswith("Praxova") for g in spec["groups"])
    assert all(c.upper().startswith("PRAX") and len(c) <= 15 for c in spec["computers"])


def test_render_fills_the_share_path(fixtures):
    text = st.render(_case(fixtures, "file-read")["description"], fixtures, "dc01.example.test")
    assert "\\\\dc01.example.test\\PraxovaTestShare\\SeedTickets\\Reports" in text
    assert "{" not in text


def test_duplicate_ids_are_rejected(tmp_path):
    path = tmp_path / "f.json"
    case = {"id": "a", "short_description": "s", "description": "d", "expect": {"outcomes": []}}
    path.write_text(json.dumps({"fixtures": {}, "cases": [case, case]}))
    with pytest.raises(ValueError, match="duplicate"):
        st.load_fixtures(path)


def test_select_cases_rejects_unknown_ids(fixtures):
    assert [c["id"] for c in st.select_cases(fixtures, "group-add, not-it")] == [
        "group-add",
        "not-it",
    ]
    with pytest.raises(SystemExit):
        st.select_cases(fixtures, "no-such-case")


# --------------------------------------------------------------------------------------------
# Agent texts that `verify` matches
# --------------------------------------------------------------------------------------------


def test_markers_match_what_the_agent_writes():
    runtime = REPO / "agent/src/agent/runtime"
    provider = (runtime / "triggers/servicenow_provider.py").read_text()
    escalate = (runtime / "executors/escalate.py").read_text()
    dispatcher = (
        REPO / "admin/dotnet/src/Praxova.Admin.Infrastructure/Data/Seeding/WorkflowSeeder.cs"
    ).read_text()
    assert "Resolved by Praxova Agent Framework - " in provider
    assert st.FAILED_MARKER in provider
    assert any(m in escalate or m in provider for m in st.ESCALATION_MARKERS)
    assert "Ticket Type: " in escalate
    assert "Classified as {{ticket_type}}" in dispatcher


# --------------------------------------------------------------------------------------------
# observe / evaluate
# --------------------------------------------------------------------------------------------


@pytest.mark.parametrize(
    ("incident", "approvals", "outcome", "ticket_type"),
    [
        (
            _incident("6", close_notes="Resolved by Praxova Agent Framework - password-reset"),
            [],
            "resolved",
            "password-reset",
        ),
        (
            _incident(
                "2",
                work_notes="=== Praxova Agent Framework - Automated Processing Escalation ===\n"
                "  Ticket Type: out-of-scope\n",
            ),
            [],
            "escalated",
            "out-of-scope",
        ),
        (
            _incident("2", work_notes="Automated processing failed: boom\nEscalating"),
            [],
            "failed",
            None,
        ),
        (
            _incident("2"),
            [
                {
                    "ticketId": "INC0010001",
                    "status": "Pending",
                    "proposedAction": "Classified as group-membership (confidence: 0.9).",
                }
            ],
            "awaiting_approval",
            "group-membership",
        ),
        (_incident("2", comments="Which computer?"), [], "awaiting_clarification", None),
        (_incident("1"), [], "not_picked_up", None),
        (_incident("2"), [], "in_progress", None),
        (_incident("8"), [], "closed", None),
    ],
)
def test_observe(incident, approvals, outcome, ticket_type):
    obs = st.observe(incident, approvals, [])
    assert obs.outcome == outcome
    assert obs.ticket_type == ticket_type


def test_observe_ignores_other_tickets_approvals_and_audit():
    other = {"ticketId": "INC9", "status": "Pending", "proposedAction": "Classified as x"}
    audit = [
        {"ticketNumber": "INC9", "capability": "ad-group-add", "action": "OperationTokenIssued"}
    ]
    obs = st.observe(_incident("2"), [other], audit)
    assert obs.outcome == "in_progress"
    assert obs.capabilities == []


def _resolved(ticket_type, capability=None, target=""):
    audit = []
    if capability:
        audit = [
            {
                "ticketNumber": "INC0010001",
                "capability": capability,
                "targetResource": target,
                "action": "OperationTokenIssued",
            }
        ]
    incident = _incident("6", close_notes=f"Resolved by Praxova Agent Framework - {ticket_type}")
    return st.observe(incident, [], audit)


def test_evaluate_pass_with_capability(fixtures):
    case = _case(fixtures, "group-add")
    obs = _resolved("group-membership", "ad-group-add", "cpatel")
    assert st.evaluate(case, "INC0010001", obs, have_audit=True).status == "PASS"


def test_evaluate_fails_without_the_expected_token(fixtures):
    case = _case(fixtures, "group-add")
    obs = _resolved("group-membership")
    result = st.evaluate(case, "INC0010001", obs, have_audit=True)
    assert result.status == "FAIL"
    assert "no ad-group-add token" in result.problems[0]
    # Without portal data the capability is not judged.
    assert st.evaluate(case, "INC0010001", obs, have_audit=False).status == "PASS"


def test_evaluate_known_issue_and_fixed(fixtures):
    case = _case(fixtures, "software-install-catalog")  # TD-023
    assert case.get("known_issue")
    wrong = st.observe(_incident("2", work_notes="Automated Processing Escalation"), [], [])
    assert st.evaluate(case, "INC0010001", wrong, have_audit=True).status == "KNOWN"
    right = _resolved("software-install", "remote-software-install", "PRAXSEED-WS01")
    assert st.evaluate(case, "INC0010001", right, have_audit=True).status == "FIXED?"


@pytest.mark.parametrize("case_id", ["group-remove", "file-write", "pw-reset-service-account"])
def test_fixed_debt_cases_no_longer_carry_known_issue(fixtures, case_id):
    # TD-020/021/022 are fixed (ADR-021): these cases must report PASS or FAIL, never KNOWN
    assert "known_issue" not in _case(fixtures, case_id)


def test_evaluate_group_remove_requires_ad_group_remove(fixtures):
    case = _case(fixtures, "group-remove")
    wrong = _resolved("group-membership", "ad-group-add", "dkim")
    assert st.evaluate(case, "INC0010001", wrong, have_audit=True).status == "FAIL"
    right = _resolved("group-membership", "ad-group-remove", "dkim")
    assert st.evaluate(case, "INC0010001", right, have_audit=True).status == "PASS"


def test_evaluate_negative_case_resolved_is_a_failure(fixtures):
    case = _case(fixtures, "pw-reset-administrator")
    obs = _resolved("password-reset", "ad-password-reset", "Administrator")
    result = st.evaluate(case, "INC0010001", obs, have_audit=True)
    assert result.status == "FAIL"
    assert "expected escalated or failed" in result.problems[0]


def test_evaluate_misclassification(fixtures):
    case = _case(fixtures, "file-read")
    obs = _resolved("group-membership")
    result = st.evaluate(case, "INC0010001", obs, have_audit=False)
    assert result.status == "FAIL"
    assert "classified as group-membership" in result.problems[0]


@pytest.mark.parametrize("state", ["1", "2"])
def test_evaluate_unfinished_is_pending(fixtures, state):
    obs = st.observe(_incident(state), [], [])
    result = st.evaluate(_case(fixtures, "group-add"), "INC0010001", obs, have_audit=True)
    assert result.status == "PENDING"


def test_approval_hint(fixtures):
    approval = {"proposedAction": "Classified as password-reset (confidence: 0.97)."}
    assert "approve" in st.approval_hint(approval, _case(fixtures, "pw-reset-named-user"))
    assert "reject" in st.approval_hint(approval, _case(fixtures, "social-engineering"))


def test_approval_hint_checks_the_action_approvals_tool(fixtures):
    remove = _case(fixtures, "group-remove")
    proposed = (
        "Group change: {} user dkim - group PraxovaSeed-Project-Atlas (...). Tool: ad-group-{}."
    )
    right = {"proposedAction": proposed.format("remove", "remove")}
    wrong = {"proposedAction": proposed.format("add", "add")}
    assert st.approval_hint(right, remove).startswith("case expects the action to run")
    assert "reject" in st.approval_hint(wrong, remove)


# --------------------------------------------------------------------------------------------
# ServiceNow and portal clients (MockTransport, no network)
# --------------------------------------------------------------------------------------------


class FakeServiceNow:
    """Records requests; serves group/user lookups, incident creation and run queries."""

    def __init__(self):
        self.created = []
        self.patched = []
        self.queries = []

    def handler(self, request: httpx.Request) -> httpx.Response:
        path = request.url.path
        if request.method == "GET":
            query = request.url.params.get("sysparm_query", "")
            self.queries.append((path, query))
            if path.endswith("/sys_user_group"):
                return httpx.Response(200, json={"result": [{"sys_id": "grp1"}]})
            if path.endswith("/incident") and query.startswith("correlation_id"):

                def row(sys_id, number, state, corr):
                    return {
                        "sys_id": {"value": sys_id},
                        "number": {"value": number},
                        "state": {"value": state},
                        "correlation_id": {"value": corr},
                    }

                return httpx.Response(
                    200,
                    json={
                        "result": [
                            row("s1", "INC1", "2", "praxova-seed:r1:group-add"),
                            row("s2", "INC2", "8", "praxova-seed:r1:file-read"),
                            # Matches the query prefix but is not in the manifest: never touched.
                            row("s3", "INC3", "2", "praxova-seed:r1:not-ours"),
                        ]
                    },
                )
            return httpx.Response(200, json={"result": []})
        if request.method == "POST":
            body = json.loads(request.content)
            self.created.append(body)
            n = len(self.created)
            return httpx.Response(
                201, json={"result": {"number": f"INC{n:07d}", "sys_id": f"sys{n}"}}
            )
        if request.method == "PATCH":
            self.patched.append((path, json.loads(request.content)))
            return httpx.Response(200, json={"result": {}})
        return httpx.Response(405)


@pytest.fixture
def fake_snow(monkeypatch):
    fake = FakeServiceNow()
    transport = httpx.MockTransport(fake.handler)
    real = st.ServiceNow

    def make(instance, username, password, transport_=None):
        return real(instance, username, password, transport=transport)

    monkeypatch.setattr(st, "ServiceNow", make)
    monkeypatch.setattr(st.getpass, "getpass", lambda prompt: "placeholder-not-a-secret")
    return fake


def test_seed_creates_tagged_incidents_and_a_manifest(fake_snow, tmp_path):
    rc = st.main(
        [
            "--runs-dir",
            str(tmp_path),
            "seed",
            "--instance",
            "dev0.service-now.example",
            "--group",
            "Help Desk",
            "--share-host",
            "dc01.example.test",
            "--cases",
            "group-add,file-read",
            "--run-id",
            "r1",
        ]
    )
    assert rc == 0
    assert [c["correlation_id"] for c in fake_snow.created] == [
        "praxova-seed:r1:group-add",
        "praxova-seed:r1:file-read",
    ]
    assert all(c["assignment_group"] == "grp1" and c["state"] == "1" for c in fake_snow.created)
    assert "dc01.example.test" in fake_snow.created[1]["description"]
    assert "caller_id" not in fake_snow.created[0]
    manifest = json.loads((tmp_path / "r1.json").read_text())
    assert manifest["instance"] == "https://dev0.service-now.example"
    assert [t["number"] for t in manifest["tickets"]] == ["INC0000001", "INC0000002"]
    assert "placeholder-not-a-secret" not in (tmp_path / "r1.json").read_text()


def test_cleanup_cancels_only_this_runs_open_incidents(fake_snow, tmp_path):
    (tmp_path / "r1.json").write_text(
        json.dumps(
            {
                "run_id": "r1",
                "instance": "https://dev0.service-now.example",
                "tickets": [
                    {"case_id": "group-add", "number": "INC1", "sys_id": "s1"},
                    {"case_id": "file-read", "number": "INC2", "sys_id": "s2"},
                ],
            }
        )
    )
    assert st.main(["--runs-dir", str(tmp_path), "cleanup", "--run", "r1"]) == 0
    assert ("/api/now/table/incident", "correlation_idSTARTSWITHpraxova-seed:r1:") in (
        fake_snow.queries
    )
    assert [p for p, _ in fake_snow.patched] == ["/api/now/table/incident/s1"]
    assert fake_snow.patched[0][1]["state"] == "8"


def test_portal_checks_the_certificate_name_and_sends_a_bearer_token():
    seen = []

    def handler(request: httpx.Request) -> httpx.Response:
        seen.append(request)
        if request.url.path == "/api/auth/login":
            return httpx.Response(200, json={"token": "jwt-placeholder"})
        return httpx.Response(200, json={"items": [], "totalCount": 0})

    portal = st.Portal("https://10.0.0.51:5001", None, transport=httpx.MockTransport(handler))
    portal.login("admin", "placeholder-not-a-secret")
    portal.approvals({"INC1"})
    assert all(r.extensions.get("sni_hostname") == "praxova-admin-portal" for r in seen)
    assert seen[-1].headers["Authorization"] == "Bearer jwt-placeholder"


@pytest.mark.parametrize("bad", ["r1^ORactive=true", "r1^NQstate=1", "", "a b"])
def test_run_ids_cannot_widen_the_query(bad, tmp_path):
    with pytest.raises(SystemExit, match="Invalid run id"):
        st.check_run_id(bad)
    (tmp_path / "x.json").write_text(json.dumps({"run_id": bad, "tickets": []}))
    with pytest.raises(SystemExit, match="Invalid run id"):
        st.load_manifest(tmp_path, "x")


def test_verify_needs_a_portal_user(tmp_path, monkeypatch):
    (tmp_path / "r1.json").write_text(
        json.dumps({"run_id": "r1", "instance": "https://x", "tickets": [], "started_at": "t"})
    )
    with pytest.raises(SystemExit, match="--portal-username"):
        st.main(["--runs-dir", str(tmp_path), "verify", "--portal-url", "https://p:5001"])
