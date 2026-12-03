#!/usr/bin/env bash
# PreToolUse(Bash) guard. Exit 2 (reason on stderr) blocks the command.
# Blocks: (1) commands that would print secret-bearing files to the terminal,
#         (2) destructive infra / history / hook-bypass commands (defense in depth
#             alongside permissions.deny). `tofu plan` is allowed: it reads tfvars
#             without printing them.
# Fails open (exit 0, message on stderr) if jq is missing.

if ! command -v jq >/dev/null 2>&1; then
  echo "guard-bash: jq not found; secret-file and destructive-command guard is DISABLED (install jq)." >&2
  exit 0
fi

input="$(cat)"
cmd="$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null)"
[ -z "$cmd" ] && exit 0

deny() {
  printf 'BLOCKED by .claude/hooks/guard-bash.sh: %s\n' "$1" >&2
  exit 2
}

# --- (2) destructive / bypass commands -------------------------------------
sep='(^|[;&|(`]|\$\()[[:space:]]*'
re_tf_apply="${sep}(sudo[[:space:]]+)?(tofu|terraform)[[:space:]]+([^;&|]*[[:space:]])?(apply|destroy)([[:space:]]|$)"
[[ $cmd =~ $re_tf_apply ]] && deny "tofu/terraform apply|destroy is not allowed from Claude; the live lab is managed by local state. Use 'tofu plan' and ask the user."
re_tf_state="${sep}(tofu|terraform)[[:space:]]+(show|output|console|state[[:space:]]+(show|pull|list)|import|taint|untaint|force-unlock)([[:space:]]|$)"
[[ $cmd =~ $re_tf_state ]] && deny "tofu show/output/console/state/import/taint can print or change sensitive state. Use 'tofu plan' (sensitive values are masked)."
re_packer="${sep}(sudo[[:space:]]+)?packer[[:space:]]+build([[:space:]]|$)"
[[ $cmd =~ $re_packer ]] && deny "packer build is not allowed from Claude. Use 'packer fmt' / 'packer validate'."
re_force="${sep}git[[:space:]]+([^;&|]*[[:space:]])?push([[:space:]][^;&|]*)?([[:space:]](--force|-f|--force-with-lease[^[:space:]]*|--mirror|--delete)|[[:space:]]\+[^[:space:]]+)([[:space:]]|$)"
[[ $cmd =~ $re_force ]] && deny "force/mirror/delete push is not allowed."
re_fr="${sep}git[[:space:]]+filter-repo|${sep}git[[:space:]]+filter-branch"
[[ $cmd =~ $re_fr ]] && deny "history rewriting (filter-repo/filter-branch) is not allowed."
re_nv="(^|[[:space:]])--no-verify([[:space:]]|$)|${sep}git[[:space:]]+commit[^;&|]*[[:space:]]-[a-zA-Z]*n[a-zA-Z]*([[:space:]]|$)"
[[ $cmd =~ $re_nv ]] && deny "--no-verify / commit -n would bypass the gitleaks pre-commit hook."
re_hooks="core\.hooksPath|SKIP=[A-Za-z_,-]*gitleaks"
[[ $cmd =~ $re_hooks ]] && deny "do not disable or bypass the gitleaks pre-commit hook."

# --- (1) printing secret-bearing files -------------------------------------
# Strip the non-secret .example twins so they are not mistaken for secrets.
c2="$cmd"
for ex in '.env.example' '.tfvars.example' '.auto.tfvars.example' '.pkrvars.hcl.example' '.tfvars.json.example'; do
  c2="${c2//"$ex"/}"
done
tail_re='([[:space:]"'"'"';|&)<>]|$)'
secret_re="(^|[[:space:]/\"'=<])\.env(\.[A-Za-z0-9_-]+)?${tail_re}|\.tfvars(\.json)?${tail_re}|\.auto\.pkrvars\.hcl${tail_re}|credentials[A-Za-z0-9_.-]*\.pkrvars\.hcl${tail_re}|\.tfstate[A-Za-z0-9_.-]*${tail_re}"
readers='cat|tac|nl|head|tail|less|more|most|bat|grep|egrep|fgrep|rg|ag|ack|sed|awk|gawk|cut|sort|uniq|diff|cmp|strings|xxd|od|hexdump|base64|jq|yq|tee|cp|mv|scp|rsync|python3?|node|perl|ruby|xargs|source|vi|vim|nano|view'
re_reader="${sep}(sudo[[:space:]]+)?(${readers})([[:space:]]|$)|${sep}\.[[:space:]]+|<[[:space:]]*[^[:space:]]*"
if [[ $c2 =~ $secret_re ]] && [[ $c2 =~ $re_reader ]]; then
  deny "this command would read/print a secret-bearing file (.env, *.tfvars, credentials*.pkrvars.hcl, *.tfstate*). Do not inspect these in the terminal; use 'tofu plan', or ask the user. Report variable names only."
fi
# `docker compose config` interpolates .env values into its output.
re_dc="${sep}docker[[:space:]]+compose[[:space:]]+([^;&|]*[[:space:]])?config([[:space:]]|$)"
re_dcq='[[:space:]](-q|--quiet|--services|--volumes|--profiles|--images|--hash)([[:space:]]|$)'
if [[ $cmd =~ $re_dc ]] && ! [[ $cmd =~ $re_dcq ]]; then
  deny "'docker compose config' prints interpolated .env values. Use 'docker compose config -q' (or --services)."
fi
exit 0
