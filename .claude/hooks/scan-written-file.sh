#!/usr/bin/env bash
# PostToolUse(Edit|Write): run gitleaks on just the edited file. Exit 2 shows a
# redacted message (rule + line only) to Claude. Fails open if jq/gitleaks are missing.
# Gitignored files (e.g. .env, terraform.tfvars) are skipped: they are meant to hold secrets.

for t in jq gitleaks; do
  if ! command -v "$t" >/dev/null 2>&1; then
    echo "scan-written-file: $t not found; post-edit secret scan is DISABLED (install $t)." >&2
    exit 0
  fi
done

input="$(cat)"
file="$(printf '%s' "$input" | jq -r '.tool_input.file_path // empty' 2>/dev/null)"
[ -z "$file" ] && exit 0
[ -f "$file" ] || exit 0

root="${CLAUDE_PROJECT_DIR:-$(pwd)}"
cfg="$root/.gitleaks.toml"
[ -f "$cfg" ] || cfg=""

if git -C "$root" check-ignore -q -- "$file" 2>/dev/null; then
  exit 0
fi

report="$(mktemp)"
trap 'rm -f "$report"' EXIT
args=(dir "$file" --no-banner --redact --exit-code 1 -f json -r "$report")
[ -n "$cfg" ] && args+=(-c "$cfg")
gitleaks "${args[@]}" >/dev/null 2>&1
rc=$?
[ "$rc" -eq 0 ] && exit 0
if [ "$rc" -eq 1 ] && [ -s "$report" ]; then
  {
    echo "gitleaks found possible secret(s) in $file (values redacted):"
    jq -r '.[] | "  line \(.StartLine): rule \(.RuleID)"' "$report" 2>/dev/null
    echo "Remove the secret (use a <PLACEHOLDER> or an env var / ignored file) and re-edit. Do not commit it."
  } >&2
  exit 2
fi
echo "scan-written-file: gitleaks failed to run (exit $rc); file not scanned." >&2
exit 0
