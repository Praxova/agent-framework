#!/usr/bin/env bash
# pre-commit hook: verify whitespace formatting of the staged .cs files only (no project load: --folder mode).
# Fix with:  dotnet format whitespace --folder <admin/dotnet|tool-server/dotnet> --include <file>
set -u
if ! command -v dotnet >/dev/null 2>&1; then
  echo "dotnet-format-staged: dotnet not found; skipping (CI still checks)." >&2
  exit 0
fi
rc=0
for root in admin/dotnet tool-server/dotnet; do
  files=()
  for f in "$@"; do
    case "$f" in "$root"/*) files+=("${f#"$root"/}") ;; esac
  done
  [ "${#files[@]}" -eq 0 ] && continue
  dotnet format whitespace --folder "$root" --verify-no-changes --include "${files[@]}" >/dev/null 2>&1 || {
    echo "dotnet format whitespace: staged files in $root need formatting:" >&2
    printf '  %s\n' "${files[@]}" >&2
    echo "Run: dotnet format whitespace --folder $root --include ${files[*]}" >&2
    rc=1
  }
done
exit $rc
