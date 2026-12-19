#!/usr/bin/env bash
# #637: the registered Supervisor session never waits for a human under a no-human-needed grant.
# Registered by the Supervisor role profile (an Operator-held edit, supervisor-sessions.md) on
#   PermissionRequest (no matcher: every tool, a guard's own ask and a permission rule's ask) and
#   PreToolUse AskUserQuestion (the Supervisor's own question).
# When the payload's session is the registered Supervisor's (registry/Supervisor.json), the role is
# Supervisor and a no-human-needed grant verifies now (mandate_verified + mandate_no_human, bound to
# that session): a deny, and one masked `not-done` row (kind ask) in the grant's Supervisor ledger
# .agents/team/delegated/supervisor-<grant id>.ledger.jsonl — `not done — needs the Operator:
# <command>`. One row per distinct request (its id hashes the whole tool input); a failed ledger
# write still denies and says so. Never an allow, a rewritten input or a permission update.
# Fails open: any error, or any condition not met → no output, exit 0 (the normal dialog).
# Bash 3.2 + jq. Contract: .agents/reference/roles/supervisor.md → Mandate.
set -o pipefail
HOOK_DIR="$(cd "$(dirname "$0")" && pwd)" || exit 0
MAIN="$(cd "$HOOK_DIR/../.." && pwd)" || exit 0
PAYLOAD="$(cat)"
command -v jq >/dev/null 2>&1 || exit 0

EV="$(jq -r '.hook_event_name // ""' <<<"$PAYLOAD" 2>/dev/null)" || exit 0
TOOL="$(jq -r '.tool_name // ""' <<<"$PAYLOAD" 2>/dev/null)" || exit 0
SID="$(jq -r '.session_id // ""' <<<"$PAYLOAD" 2>/dev/null)" || exit 0
case "$EV" in
  PermissionRequest) ;;
  PreToolUse) [ "$TOOL" = AskUserQuestion ] || exit 0 ;;
  *) exit 0 ;;
esac
REG="$MAIN/.agents/team/registry/Supervisor.json"
reg_sid() { jq -r '.session_id // empty' "$REG" 2>/dev/null; }
[ "${TEAM_SESSION_ROLE:-}" = Supervisor ] && [ -n "$SID" ] && [ "$(reg_sid)" = "$SID" ] || exit 0

LIB="$MAIN/.claude/lib"
{ . "$LIB/team-lib.sh" && . "$LIB/team-lead-lib.sh" && . "$LIB/team-evidence.sh" && . "$LIB/team-mandate.sh"; } >/dev/null 2>&1 || exit 0
m="$(mandate_verified "$MAIN" 2>/dev/null)" && mandate_no_human "$m" || exit 0
GID="$(jq -r '.id // empty' <<<"$m" 2>/dev/null)"
[ -n "$GID" ] && [ "$(jq -r '.session_id // ""' <<<"$m" 2>/dev/null)" = "$SID" ] || exit 0

# bash_head <command> — at most the program and one more word, stopping earlier at an option, an
# assignment or an operator, then `…` when anything was left out: no flag value (`--body <secret>`)
# and no word after the second (`redis-cli AUTH <secret>`) reaches the row; the second word itself
# does (`echo <secret> | …`), left to the masking below.
bash_head() {
  local w out="" cut="" k=0
  set -f
  for w in $1; do
    case "$w" in -*|*=*|*'|'*|*';'*|*'&'*|*'>'*|*'<'*) cut=1; break ;; esac
    [ "$k" -lt 2 ] || { cut=1; break; }
    out="${out:+$out }$w"; k=$((k + 1))
  done
  set +f
  printf '%s%s' "$out" "${cut:+${out:+ }…}"
}
case "$TOOL" in
  Bash) RAW="$(bash_head "$(jq -r '.tool_input.command // ""' <<<"$PAYLOAD" 2>/dev/null)")" ;;
  Edit|Write|MultiEdit|NotebookEdit|Read) RAW="$(jq -r '.tool_input.file_path // .tool_input.notebook_path // ""' <<<"$PAYLOAD" 2>/dev/null)" ;;
  WebFetch) RAW="$(jq -r '.tool_input.url // ""' <<<"$PAYLOAD" 2>/dev/null)" ;;
  AskUserQuestion) RAW="$(jq -r '.tool_input.questions[0].question // ""' <<<"$PAYLOAD" 2>/dev/null)" ;;
  *) RAW="" ;;
esac
ITEM="${TOOL:-tool}${RAW:+: $RAW}"
# Masked (touches.py), then newlines and tabs folded and cut at 300 characters; a failure keeps the
# tool name alone.
ITEM="$(printf '%s' "$ITEM" | python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import touches
print(touches.mask_value(sys.stdin.read()).replace("\n", " ").replace("\t", " ")[:300], end="")' "$LIB" 2>/dev/null)" \
  && [ -n "$ITEM" ] || ITEM="${TOOL:-tool}"

KEY="$(jq -cS '{tool_name, tool_input, cwd}' <<<"$PAYLOAD" 2>/dev/null | team_evidence_sha 2>/dev/null | cut -c1-16)"
[ -n "$KEY" ] || exit 0
ROW="$(jq -cn --arg i "$GID-ask-$KEY" --arg at "$(team_utc)" --arg g "$GID" --arg it "$ITEM" \
  '{id: $i, type: "not-done", kind: "ask", at: $at, team: "supervisor", run: $g, ticket: "", mandate: $g, ref: "",
    item: $it, missing: "needs the Operator"}' 2>/dev/null)" || exit 0
# A Supervisor session replaced meanwhile never gets this request recorded against its grant.
[ "$(reg_sid)" = "$SID" ] || exit 0
LED=""
ERR="$(mandate_ledger_append "$MAIN" "$ROW" 2>&1 >/dev/null)" || LED="ledger: not written — $(head -n 1 <<<"${ERR:-unknown}")"
MSG="no-human-needed grant in force — the Operator is away: recorded not done — needs the Operator: $ITEM; go on with the other work${LED:+ ($LED)}"
if [ "$EV" = PermissionRequest ]; then
  jq -n --arg m "$MSG" '{hookSpecificOutput: {hookEventName: "PermissionRequest", decision: {behavior: "deny", message: $m}}}'
else
  jq -n --arg m "$MSG" '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $m}}'
fi
exit 0
