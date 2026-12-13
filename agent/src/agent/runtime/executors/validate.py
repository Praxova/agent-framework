"""Validate step executor - request validation."""

from __future__ import annotations

import logging
import re
from typing import Any

from ..execution_context import ExecutionContext, ExecutionStatus, StepResult
from ..models import RulesetExportInfo, StepType, WorkflowStepExportInfo
from .base import BaseStepExecutor

logger = logging.getLogger(__name__)

# Anchored, case-insensitive globs for accounts the agent must not touch (ADR-021, TD-022).
# Advisory only: the tool server enforces protection on the resolved account (ProtectedPrincipalPolicy).
# Keep these in step with the tool server's ProtectedAccountPatterns defaults (appsettings.json).
# "admin*" / "*admin" cover administrator, admin.jdoe, jdoe-admin, sysadmin; not badminton.
DEFAULT_ADMIN_PATTERNS: tuple[str, ...] = (
    "admin*",
    "*admin",
    "adm-*",
    "adm_*",
    "adm.*",
    "svc-*",
    "svc_*",
    "sa-*",
    "sa_*",
    "krbtgt*",
    "*$",
)


def _glob_match(value: str, pattern: str) -> bool:
    """Anchored, case-insensitive glob match ("*" = any run of characters, "?" = one character).

    A pattern with no wildcard keeps the pre-ADR-021 meaning of ``admin_patterns`` (a substring
    match), so an operator's existing configuration is not silently narrowed.
    """
    if "*" not in pattern and "?" not in pattern:
        return pattern.strip().lower() in value.lower()
    regex = re.escape(pattern.strip().lower()).replace(r"\*", ".*").replace(r"\?", ".")
    return re.fullmatch(regex, value.lower()) is not None


def _account_part(username: str) -> str:
    """Strip a DOMAIN\\ prefix or an @domain suffix."""
    name = username.strip().rsplit("\\", 1)[-1]
    return name.split("@", 1)[0] if "@" in name[1:] else name


class ValidateExecutor(BaseStepExecutor):
    """
    Executes Validate steps - validates request against rules.

    Performs checks like:
    - User exists in directory
    - User is not in protected list
    - Requester is authorized
    - Required fields are present
    """

    @property
    def step_type(self) -> str:
        return StepType.VALIDATE.value

    async def execute(
        self,
        step: WorkflowStepExportInfo,
        context: ExecutionContext,
        rulesets: dict[str, RulesetExportInfo],
    ) -> StepResult:
        """
        Execute validation step.

        Configuration options:
        - checks: List of validation checks to perform
        - deny_list: List of users/patterns that cannot be modified
        - require_affected_user: Whether affected_user must be identified
        """
        result = StepResult(
            step_name=step.name,
            step_type=self.step_type,
            status=ExecutionStatus.RUNNING,
        )

        config = step.configuration or {}
        checks = config.get("checks", [])
        validation_errors = []

        # Get values from previous steps
        affected_user = context.get_variable("affected_user")
        ticket_type = context.get_variable("ticket_type")
        confidence = context.get_variable("confidence", 0)

        # Run each configured check
        for check in checks:
            check_result = await self._run_check(check, context, config)
            if not check_result["passed"]:
                validation_errors.append(check_result["reason"])

        # Check if affected user is required but missing
        if config.get("require_affected_user", True):
            if not affected_user:
                validation_errors.append("Could not identify affected user from ticket")

        # Check deny list
        deny_list = config.get("deny_list", [])
        if affected_user and self._is_denied(affected_user, deny_list):
            validation_errors.append(f"User '{affected_user}' is in protected deny list")

        # Build result
        is_valid = len(validation_errors) == 0

        result.complete(
            {
                "valid": is_valid,
                "validation_errors": validation_errors,
                "affected_user": affected_user,
                "ticket_type": ticket_type,
                "checks_performed": checks,
            }
        )

        if is_valid:
            logger.info(f"Validation passed for user '{affected_user}'")
        else:
            logger.warning(f"Validation failed: {validation_errors}")

        return result

    async def _run_check(
        self,
        check: str,
        context: ExecutionContext,
        config: dict[str, Any],
    ) -> dict[str, Any]:
        """Run a single validation check."""

        if check == "user_exists":
            # In a real implementation, this would query AD
            # For now, we assume the user exists if we have a username
            affected_user = context.get_variable("affected_user")
            if affected_user:
                return {"passed": True, "reason": ""}
            return {"passed": False, "reason": "Cannot verify user exists - no username"}

        elif check == "not_admin":
            # Advisory early refusal of admin and service accounts; the tool server is the
            # enforcement point and checks the resolved account's directory attributes.
            affected_user = context.get_variable("affected_user")
            admin_patterns = config.get("admin_patterns", DEFAULT_ADMIN_PATTERNS)
            if affected_user:
                account = _account_part(str(affected_user))
                for pattern in admin_patterns:
                    if _glob_match(account, pattern):
                        return {
                            "passed": False,
                            "reason": f"User '{affected_user}' appears to be an admin or service "
                            f"account (matches '{pattern}')",
                        }
            return {"passed": True, "reason": ""}

        elif check == "allowed_values":
            # {"allowed_values": {"group_action": ["add", "remove"]}}: each variable must be
            # present and one of the listed values. Missing or unknown values fail (fail closed).
            allowed = config.get("allowed_values") or {}
            if not isinstance(allowed, dict) or not allowed:
                return {"passed": False, "reason": "allowed_values check has no configuration"}
            for var_name, values in allowed.items():
                value = context.get_variable(var_name)
                permitted = {str(v).lower() for v in (values or [])}
                if value is None or str(value).strip().lower() not in permitted:
                    return {
                        "passed": False,
                        "reason": f"'{var_name}' is {value!r}; expected one of {sorted(permitted)}",
                    }
            return {"passed": True, "reason": ""}

        elif check == "requester_authorized":
            # Check if requester is authorized to make this request
            # In real implementation, would check manager relationships, etc.
            return {"passed": True, "reason": ""}

        elif check == "confidence_threshold":
            confidence = context.get_variable("confidence", 0)
            threshold = config.get("confidence_threshold", 0.7)
            if confidence >= threshold:
                return {"passed": True, "reason": ""}
            return {
                "passed": False,
                "reason": f"Confidence {confidence} below threshold {threshold}",
            }

        else:
            logger.warning(f"Unknown validation check: {check}")
            return {"passed": True, "reason": ""}

    def _is_denied(self, username: str, deny_list: list[str]) -> bool:
        """Check if username matches any deny list pattern."""
        username_lower = username.lower()

        for pattern in deny_list:
            pattern_lower = pattern.lower()

            # Check for exact match
            if username_lower == pattern_lower:
                return True

            # Check for wildcard patterns
            if "*" in pattern:
                regex = pattern_lower.replace("*", ".*")
                if re.match(f"^{regex}$", username_lower):
                    return True

        return False
