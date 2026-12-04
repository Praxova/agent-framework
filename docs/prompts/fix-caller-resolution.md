# Fix: Resolve ServiceNow caller to username for LLM classification

## Problem

When ServiceNow tickets are polled, `caller_id` is a raw sys_id GUID (e.g.,
`6816f79cc0a8016401c5a33be04be441`) because the query uses `sysparm_display_value=false`.

The classifier prompt sends this GUID to the LLM as `**Caller**: 6816f79cc0a8016401c5a33be04be441`,
which is meaningless. The LLM cannot extract `affected_user` from a GUID, so it returns
`affected_user: null`, which causes validation to fail with "Could not identify affected user."

Most helpdesk tickets are self-service — the caller IS the affected user. The LLM needs
the caller's username (e.g., `twilson`) to make that connection.

## Fix — Two Parts

### Part 1: Resolve caller display name and username at poll time

In `agent/src/agent/runtime/integrations/servicenow_client.py`:

**Option A (preferred — single API call):** Change the poll query to request display
values for `caller_id` only, or do a second lookup on the caller sys_id.

The cleanest approach: after polling tickets, for each ticket with a caller_id sys_id,
make a single lookup to get the caller's user record:

```python
async def resolve_caller(self, caller_sys_id: str) -> dict[str, str]:
    """Resolve a caller sys_id to name and username."""
    if not caller_sys_id:
        return {"display_name": "Unknown", "username": ""}

    url = f"{self.base_url}/api/now/table/sys_user/{caller_sys_id}"
    params = {
        "sysparm_fields": "user_name,name,email",
    }

    try:
        async with httpx.AsyncClient() as client:
            response = await client.get(
                url,
                params=params,
                auth=self._auth,
                headers={"Accept": "application/json"},
                timeout=10.0,
            )
            response.raise_for_status()
            result = response.json().get("result", {})
            return {
                "display_name": result.get("name", "Unknown"),
                "username": result.get("user_name", ""),
                "email": result.get("email", ""),
            }
    except Exception as e:
        logger.warning(f"Failed to resolve caller {caller_sys_id}: {e}")
        return {"display_name": "Unknown", "username": ""}
```

Then update `Ticket` dataclass and `to_ticket_data()`:

Add fields to the `Ticket` dataclass:
```python
@dataclass
class Ticket:
    sys_id: str
    number: str
    short_description: str
    description: str
    caller_id: str  # sys_id (existing)
    caller_name: str = ""  # NEW: display name (e.g., "Tom Wilson")
    caller_username: str = ""  # NEW: AD username (e.g., "twilson")
    state: str = ""
    assignment_group: str = ""
```

Update `to_ticket_data()` to include the new fields:
```python
def to_ticket_data(self) -> dict[str, Any]:
    return {
        "sys_id": self.sys_id,
        "number": self.number,
        "short_description": self.short_description,
        "description": self.description,
        "caller_id": self.caller_id,
        "caller_name": self.caller_name,
        "caller_username": self.caller_username,
        "state": self.state,
        "assignment_group": self.assignment_group,
    }
```

Then in the polling loop (wherever tickets are processed after `poll_queue()`),
resolve each ticket's caller. This is likely in `runner.py` — find where
`poll_queue()` results are iterated and add:

```python
for ticket in tickets:
    if ticket.caller_id:
        caller_info = await snow_client.resolve_caller(ticket.caller_id)
        ticket.caller_name = caller_info["display_name"]
        ticket.caller_username = caller_info["username"]
```

Cache the caller resolution if the same caller appears on multiple tickets
(use a dict keyed by caller_id sys_id).

### Part 2: Update the classifier prompt to use caller info

In `agent/src/agent/runtime/executors/classify.py`, update `_build_ticket_section()`:

```python
def _build_ticket_section(self, ticket_data: dict[str, Any]) -> str:
    short_desc = ticket_data.get("short_description", "")
    description = ticket_data.get("description", "")
    caller_name = ticket_data.get("caller_name", "")
    caller_username = ticket_data.get("caller_username", "")
    
    # Build caller line with available info
    if caller_username and caller_name:
        caller_display = f"{caller_name} (username: {caller_username})"
    elif caller_username:
        caller_display = caller_username
    elif caller_name:
        caller_display = caller_name
    else:
        caller_display = "Unknown"
    
    return f"""## Ticket to Classify

**Caller**: {caller_display}
**Short Description**: {short_desc}
**Description**: {description}

Classify this ticket and respond with ONLY the JSON object:"""
```

### Part 3: Update the system instruction — caller as FALLBACK, not default

In `_build_system_instruction()`, update the `affected_user` field description.

This wording is critical — the caller must be a fallback, not the primary source.
If the ticket text names a specific person, use THAT person even if they aren't
the caller (managers often file tickets for their team members).

Change:
```
- affected_user: The username of the person the request is about (if identifiable, else null)
```

To:
```
- affected_user: The AD username of the person this request is about. First, check if the ticket text names a specific person (e.g., "reset Tom Wilson's password", "Sarah Davis needs VPN access"). If it does, use that person's username. If the ticket does not name anyone specific (e.g., "I can't access...", "my password expired"), use the caller's username — most tickets are self-service requests where the caller is the affected user. Only return null if there is truly no identifiable user.
```

### Part 4: Add few-shot examples covering both patterns

The few-shot examples in the portal MUST include both self-service and
on-behalf-of patterns so the LLM learns the distinction. Add or update
examples in the portal's example set to include:

**Self-service pattern** (caller = affected user):
```
Caller: Tom Wilson (username: twilson)
Ticket: "I can't access \\dc01\shares\marketing but I should have access"
→ affected_user: "twilson" (no specific user named, using caller)
```

**On-behalf-of pattern** (caller ≠ affected user):
```
Caller: Mike Rodriguez (username: mrodriguez)
Ticket: "Please reset the password for Tom Wilson, he's locked out of his account"
→ affected_user: "twilson" (ticket explicitly names Tom Wilson)
```

**On-behalf-of with username** (caller ≠ affected user):
```
Caller: Jane Smith (username: jsmith)
Ticket: "Sarah Davis (sdavis) needs to be added to the Finance-ReadOnly group"
→ affected_user: "sdavis" (ticket explicitly names Sarah Davis with username)
```

These examples teach the LLM the priority order: text-named user first, caller
as fallback. Without both patterns, the LLM may over-index on the caller.

## Files to Modify

1. `agent/src/agent/runtime/integrations/servicenow_client.py` — add `resolve_caller()`, update `Ticket` dataclass
2. `agent/src/agent/runtime/runner.py` — call `resolve_caller()` after polling
3. `agent/src/agent/runtime/executors/classify.py` — update `_build_ticket_section()` and `_build_system_instruction()`

## Design Constraints

- Do NOT change `sysparm_display_value` on the main poll query — that would break
  other fields that need raw values (like `assignment_group` sys_id)
- Cache caller resolutions within a poll cycle (same caller on multiple tickets)
- The `resolve_caller()` call should not block or fail the ticket processing —
  if it fails, proceed with caller_name="" and let the LLM try to extract from text
- Do NOT remove the LLM's ability to extract affected_user from ticket text —
  sometimes the ticket is filed on behalf of someone else ("Please reset the
  password for jdavis"). The caller is just the default fallback.

## Verification

After implementation, the classifier prompt should show:
```
**Caller**: Tom Wilson (username: twilson)
```

And the LLM response should include:
```json
{
  "ticket_type": "file-permissions",
  "affected_user": "twilson",
  "target_resource": "\\\\dc01\\shares\\marketing",
  ...
}
```
