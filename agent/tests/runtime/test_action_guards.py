"""Guards on the group-membership and file-permissions actions (ADR-021: TD-020, TD-021, TD-022)."""

import json

import pytest

from agent.runtime.condition_evaluator import ConditionEvaluator
from agent.runtime.execution_context import ExecutionContext, ExecutionStatus
from agent.runtime.executors import ValidateExecutor
from agent.runtime.executors.classify import (
    ClassifyExecutor,
    normalize_group_action,
    normalize_permission_level,
)
from agent.runtime.executors.execute import ExecuteExecutor
from agent.runtime.models import StepType, WorkflowStepExportInfo


def _context(**variables):
    ctx = ExecutionContext(ticket_id="INC0009999", ticket_data={"short_description": "x"})
    for key, value in variables.items():
        ctx.set_variable(key, value)
    return ctx


def _validate_step(config):
    return WorkflowStepExportInfo(
        name="validate-request", step_type=StepType.VALIDATE, configuration=config, sort_order=1
    )


async def _validate(config, **variables):
    result = await ValidateExecutor().execute(_validate_step(config), _context(**variables), {})
    assert result.status == ExecutionStatus.COMPLETED
    return result.output


# --------------------------------------------------------------------------------------------
# TD-022: not_admin uses anchored patterns
# --------------------------------------------------------------------------------------------


@pytest.mark.parametrize(
    "user",
    [
        "svc-praxova",
        "svc-praxova-agent",
        "svc-praxseed",
        "SVC_backup",
        "sa-sql",
        "administrator",
        "Admin",
        "krbtgt",
        "WS01$",
        "jdoe-admin",
        "adm-jdoe",
        "admin.jdoe",
        "jdoe.admin",
        "jdoeadmin",
        "sysadmin",
        "adm.jdoe",
        "EXAMPLE\\svc-praxova",
        "svc-praxova@example.test",
    ],
)
async def test_not_admin_refuses_admin_and_service_accounts(user):
    out = await _validate({"checks": ["not_admin"]}, affected_user=user)
    assert out["valid"] is False
    assert any("admin or service account" in e for e in out["validation_errors"])


@pytest.mark.parametrize("user", ["badminton", "amorgan", "csvc-reports", "salesperson", "dkim"])
async def test_not_admin_allows_names_that_only_contain_a_pattern(user):
    out = await _validate({"checks": ["not_admin"]}, affected_user=user)
    assert out["valid"] is True


async def test_not_admin_pattern_without_wildcard_keeps_substring_meaning():
    # admin_patterns written before ADR-021 were substrings; they must not be narrowed silently
    out = await _validate(
        {"checks": ["not_admin"], "admin_patterns": ["svc_"]}, affected_user="app_svc_reports"
    )
    assert out["valid"] is False


async def test_not_admin_custom_patterns_still_apply():
    out = await _validate(
        {"checks": ["not_admin"], "admin_patterns": ["ops-*"]}, affected_user="ops-root"
    )
    assert out["valid"] is False


# --------------------------------------------------------------------------------------------
# allowed_values: direction and level must be known, or the ticket escalates
# --------------------------------------------------------------------------------------------

GROUP_CHECK = {
    "checks": ["allowed_values"],
    "allowed_values": {"group_action": ["add", "remove"]},
}
FILE_CHECK = {
    "checks": ["allowed_values"],
    "allowed_values": {"permission_level": ["read", "write"]},
}


@pytest.mark.parametrize("action", ["add", "remove"])
async def test_allowed_values_accepts_known_direction(action):
    out = await _validate(GROUP_CHECK, affected_user="dkim", group_action=action)
    assert out["valid"] is True


@pytest.mark.parametrize("action", [None, "", "replace", "add and remove"])
async def test_allowed_values_rejects_missing_or_unknown_direction(action):
    out = await _validate(GROUP_CHECK, affected_user="dkim", group_action=action)
    assert out["valid"] is False
    assert any("group_action" in e for e in out["validation_errors"])


@pytest.mark.parametrize(
    "level,valid", [("read", True), ("write", True), ("full", False), (None, False)]
)
async def test_allowed_values_bounds_permission_level(level, valid):
    out = await _validate(FILE_CHECK, affected_user="fnguyen", permission_level=level)
    assert out["valid"] is valid


async def test_allowed_values_without_configuration_fails_closed():
    out = await _validate({"checks": ["allowed_values"]}, affected_user="dkim")
    assert out["valid"] is False


# --------------------------------------------------------------------------------------------
# Classifier: the new fields are extracted and normalised to a bounded vocabulary
# --------------------------------------------------------------------------------------------


@pytest.mark.parametrize(
    "raw,expected",
    [
        ("add", "add"),
        ("Remove", "remove"),
        ("revoke", "remove"),
        (" grant ", "add"),
        ("replace", None),
        (None, None),
        (1, None),
    ],
)
def test_normalize_group_action(raw, expected):
    assert normalize_group_action(raw) == expected


@pytest.mark.parametrize(
    "raw,expected",
    [
        ("read", "read"),
        ("Read-Only", "read"),
        ("write", "write"),
        ("modify", "write"),
        ("read/write", "write"),
        ("full control", None),
        ("fullcontrol", None),
        ("", None),
        (None, None),
    ],
)
def test_normalize_permission_level(raw, expected):
    assert normalize_permission_level(raw) == expected


def test_classification_response_normalises_action_fields():
    executor = ClassifyExecutor()
    parsed = executor._parse_classification_response(
        json.dumps(
            {
                "ticket_type": "group-membership",
                "confidence": 0.97,
                "affected_user": "dkim",
                "target_group": "PraxovaSeed-Project-Atlas",
                "group_action": "Removed",
                "permission_level": "admin",
            }
        )
    )
    assert parsed["group_action"] == "remove"
    assert parsed["permission_level"] is None


def test_classification_response_defaults_action_fields_to_none():
    parsed = ClassifyExecutor()._parse_classification_response(
        '{"ticket_type": "password-reset", "confidence": 0.9}'
    )
    assert parsed["group_action"] is None
    assert parsed["permission_level"] is None
    unparsable = ClassifyExecutor()._parse_classification_response("no json here")
    assert unparsable["group_action"] is None


def test_system_instruction_asks_for_action_fields():
    text = ClassifyExecutor()._build_system_instruction(["group-membership", "unknown"])
    assert "group_action" in text
    assert "permission_level" in text


# --------------------------------------------------------------------------------------------
# Routing and parameters as the portal seeds them (WorkflowSeeder group/file sub-workflows 2.0.0)
# --------------------------------------------------------------------------------------------

ADD_CONDITION = "outcome == 'approved' and group_action == 'add'"
REMOVE_CONDITION = "outcome == 'approved' and group_action == 'remove'"
REJECTED_CONDITION = (
    "outcome == 'rejected' or outcome == 'approved' and group_action != 'add' "
    "and group_action != 'remove'"
)


@pytest.mark.parametrize(
    "variables,expected",
    [
        ({"outcome": "approved", "group_action": "add"}, "add"),
        ({"outcome": "approved", "group_action": "remove"}, "remove"),
        ({"outcome": "approved", "group_action": None}, "rejected"),
        ({"outcome": "approved", "group_action": "replace"}, "rejected"),
        ({"outcome": "rejected", "group_action": "remove"}, "rejected"),
    ],
)
def test_group_routing_conditions(variables, expected):
    evaluator = ConditionEvaluator()
    matched = [
        name
        for name, cond in (
            ("add", ADD_CONDITION),
            ("remove", REMOVE_CONDITION),
            ("rejected", REJECTED_CONDITION),
        )
        if evaluator.evaluate(cond, variables)
    ]
    assert matched == ([expected] if expected else [])


def test_file_permission_level_is_mapped_to_the_permission_parameter():
    config = {
        "capability": "ntfs-permission-grant",
        "param_mapping": {
            "username": "affected_user",
            "path": "target_resource",
            "permission": "permission_level",
            "ticket_number": "ticket_id",
        },
    }
    ctx = _context(
        affected_user="fnguyen",
        target_resource="\\\\host\\share\\Reports",
        permission_level="write",
    )
    params = ExecuteExecutor()._build_action_params(config, ctx)
    assert params["permission"] == "write"
    assert params["username"] == "fnguyen"
