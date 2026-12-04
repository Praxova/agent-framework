#!/usr/bin/env bash
# PostToolUse(Edit|Write): run `ruff format` on an edited *.py file. Fails open if jq/ruff are missing.
# .cs is deliberately not handled here (dotnet format loads the whole project); pre-commit and CI cover it.

command -v jq >/dev/null 2>&1 || exit 0
input="$(cat)"
file="$(printf '%s' "$input" | jq -r '.tool_input.file_path // empty' 2>/dev/null)"
case "$file" in *.py) ;; *) exit 0 ;; esac
[ -f "$file" ] || exit 0

root="${CLAUDE_PROJECT_DIR:-$(pwd)}"
ruff_bin=""
if [ -x "$root/.venv/bin/ruff" ]; then ruff_bin="$root/.venv/bin/ruff"
elif command -v ruff >/dev/null 2>&1; then ruff_bin="$(command -v ruff)"
fi
if [ -z "$ruff_bin" ]; then
  echo "format-python: ruff not found; auto-format is DISABLED (pip install ruff)." >&2
  exit 0
fi

# Skip gitignored files; ruff.toml at the repo root is picked up automatically.
git -C "$root" check-ignore -q -- "$file" 2>/dev/null && exit 0
"$ruff_bin" format --quiet "$file" >/dev/null 2>&1 || true
exit 0
