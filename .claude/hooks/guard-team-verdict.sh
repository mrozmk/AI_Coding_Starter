#!/bin/bash
# PreToolUse(Bash) guard with two rules for a team clone.
#
# 1. Trunk writers — in a role session (.agents/team/session.json exists) a command naming
# team-merge-check.sh, team-integrate.sh, team-integrate-lock.sh, team-automerge-check.sh or
# team-starter-land.sh is refused, whatever the ask rules and workflow.team_merge say: under team_merge=auto the roles lose
# the prompt, and the scripts check only that the *target* team is idle, never the caller. The rule
# is a fail-closed allowlist: when a command names one, every segment of it must be a non-executing
# form (the INSPECT and SYNTAX regexes below) with no $( or backtick and no prefix — a segment without the name
# could run the script piped to it (cat X | bash). Best effort: a path in a variable or a renamed
# copy never shows the name. The main checkout and a clone between stages pass untouched.
#
# 2. Verdicts — only this run's TeamLead session runs team-verdict.sh and team-answer.sh (an ask
# answer, --authority teamlead|operator), and changes the run's pending decisions (team-lead.sh
# decision open|answer|withdraw). 3. The ask channel — a command naming runs/<run>/asks/ or
# decisions/ is the lead's too; a stage may only run `bash <abs>/.claude/lib/team-ask.sh wait a-<n>`.
# `team-lead.sh decision relay` and a command naming the relay ledger (.agents/team/relays/) or the
# Supervisor window's launch snapshots (.agents/team/registry/Supervisor.hooks.jsonl, #633) are the
# Supervisor's, from the main checkout: refused for every session in a clone, the lead included.
# So are the Operator's mandate (team-mandate.sh grant|pause, team-delegate.sh grant|pause — #437,
# .agents/team/mandate.json), the
# Supervisor's delegated answer (decision answer --delegated, decision handback) and its ledger
# (.agents/team/delegated/). An answer relayed with `team-answer.sh --authority delegated` stays
# the lead's. So are an overlap review (team-overlap.sh / team_overlap.py record or --save-list)
# and the overlap ledger (.agents/team/overlap/) — `team-overlap.sh check` and an inspection form
# that names a writer (grep, a commit message) pass. So are the merge-policy evaluator
# (team-merge-policy.sh, team_merge_policy.py — #452) in a role session and its ledger
# (.agents/team/merge-policy/) in every clone session. So are the developer's personal level
# (.claude/personal.local.json) and its writer (personal_settings.py set|alerts|machine — #639) in
# every clone session: a clone reads them, it never raises its own level.
#
# Problem rule 2 solves: team-verdict.sh proves its caller with the role env and teamlead.json, and any
# stage session can prefix TEAM_SESSION_ROLE=TeamLead to its own command — the planner could
# approve the spec it is gated on, or pick the run's mode (the mode gate). The hook payload's
# session_id is chosen by Claude Code, not by the command, and this hook runs with the session's
# real environment, so team_lead_caller with
# that id is an identity the stage cannot forge. Any invocation (bash, sh, an absolute path, an env
# prefix: the script name followed by a gate) is checked; every other command passes untouched.
# Outside a team clone it is a no-op. Contract: .agents/reference/team-lead.md §4

ROOT="${CLAUDE_PROJECT_DIR:-$PWD}"
[ -f "$ROOT/.agents/team/team.json" ] || exit 0
PAYLOAD=$(cat)
# Cheap pre-filter: this hook runs on every Bash call in a clone. nocasematch, not `tr`: no fork.
PERSONAL=""
shopt -s nocasematch
case "$PAYLOAD" in *personal.local*|*personal_settings.py*) PERSONAL=1 ;; esac
shopt -u nocasematch
[ -n "$PERSONAL" ] || case "$PAYLOAD" in
  *team-verdict.sh*|*team-answer.sh*|*team-lead.sh*|*asks*|*decisions*|*relays*|*delegated*|*mandate*|*team-delegate*|*hooks.jsonl*) ;;
  *team-merge-check.sh*|*team-integrate*|*team-automerge-check.sh*|*team-starter-land.sh*) ;;
  *team-overlap*|*team_overlap*|*team/overlap*) ;;
  *team-merge-policy*|*team_merge_policy*|*merge-policy*) ;;
  *) exit 0 ;;
esac
refuse() { echo "$*" >&2; [ -f "$(dirname "$0")/../lib/touches.sh" ] && bash "$(dirname "$0")/../lib/touches.sh" block --source guard-team-verdict --what "$*" >/dev/null 2>&1; exit 2; }
command -v jq >/dev/null 2>&1 || refuse "verdict guard needs jq — refused"
CMD=$(printf '%s' "$PAYLOAD" | jq -r '.tool_input.command // ""' 2>/dev/null)

# INSPECT is matched on the segment with quoted spans masked (no git grep: -O runs a pager command).
# SYNTAX on the raw segment: bash|sh -n takes plain path operands only — a quote, $, \, glob or
# brace could turn one into +n / -c.
INSPECT='^[[:space:]]*(git([[:space:]]+-C[[:space:]]+[^[:space:]]+)?[[:space:]]+(add|diff|show|log|status|ls-files|blame|commit|rm|mv)([[:space:]]|$)|(cat|head|tail|grep|wc|ls|diff|shellcheck)([[:space:]]|$))'
SYNTAX='^[[:space:]]*(bash|sh)[[:space:]]+-n([[:space:]]+[[:alnum:]_./][[:alnum:]_./@%:,=+-]*)+[[:space:]]*$'
# mask_quoted <segment> → the segment with every quoted span replaced by Q.
mask_quoted() { printf '%s' "$1" | sed -E "s/'[^']*'/Q/g; s/\"([^\"\\\\]|\\\\.)*\"/Q/g"; }
# inspect_only <message> [<command>] → refuses unless every segment of the command is an INSPECT or
# SYNTAX form with no $( or backtick.
inspect_only() {
  { . "$(dirname "$0")/lib/git-segments.sh" && command -v git_segments >/dev/null; } 2>/dev/null \
    || refuse "$1 — git-segments.sh missing"
  while IFS= read -r seg; do
    case "$seg" in *'$('*|*'`'*) refuse "$1" ;; esac
    masked=$(mask_quoted "$seg")
    [[ "$masked" =~ $INSPECT ]] || [[ "$seg" =~ $SYNTAX ]] || refuse "$1"
  done <<EOF_SEG
$(git_segments "${2:-$CMD}")
EOF_SEG
}

TRUNK='team-(merge-check|integrate|integrate-lock|automerge-check|starter-land)\.sh'
if [ -f "$ROOT/.agents/team/session.json" ] && [[ "$CMD" =~ $TRUNK ]]; then
  inspect_only "team-merge-check.sh, team-integrate.sh, team-integrate-lock.sh, team-automerge-check.sh and team-starter-land.sh are the Supervisor's — run them from the main checkout, never from a role session (refused)"
fi

# Only an invocation — the script name followed by a gate — is checked, so git add, bash -n, cat or
# grep on the file pass (a team working on the starter itself touches it).
INVOKE='team-verdict\.sh["'"'"']?[[:space:]]+["'"'"']?(spec|plan|acceptance|decision|event|wrapup|run|mode)([^a-z]|$)'
# A sender call on an authority or an ask: the script name, later the option or the ask id.
ANSWER='team-answer\.sh.*(--authority|[[:space:]]a-[0-9])'
DECIDE='team-lead\.sh["'"'"']?[[:space:]]+["'"'"']?decision["'"'"']?[[:space:]]+["'"'"']?(open|answer|withdraw)'
# 3. The ask channel's files — a command naming runs/<run>/asks/ or decisions/ (relative, ./ or
# absolute) is the lead's; a stage only waits on its ask with the main checkout's team-ask.sh.
ASKS='(^|[^[:alnum:]_.-])(\./)?(\.agents/team/runs/|[^[:space:]]*/\.agents/team/runs/)[^[:space:]]*/(asks|decisions)(/|[[:space:]]|$)'
WAITF='^[[:space:]]*bash[[:space:]]+/[^[:space:]]*/\.claude/lib/team-ask\.sh[[:space:]]+wait[[:space:]]+a-[0-9]+([[:space:]]+--secs[[:space:]]+[0-9]+)?[[:space:]]*$'
RELAY='team-lead\.sh["'"'"']?[[:space:]]+["'"'"']?decision["'"'"']?[[:space:]]+["'"'"']?relay'
RELAYS='(^|[^[:alnum:]_.-])(\./)?(\.agents/team/relays|[^[:space:]]*/\.agents/team/relays)(/|[[:space:]]|$)'
SUPSNAP='(^|[^[:alnum:]_.-])(\./)?(\.agents/team/|[^[:space:]]*/\.agents/team/)registry/Supervisor\.hooks\.jsonl(/|[[:space:]]|["'"'"';|&)<>]|$)'
if [[ "$CMD" =~ $RELAY ]] || [[ "$CMD" =~ $RELAYS ]] || [[ "$CMD" =~ $SUPSNAP ]]; then
  refuse "team-lead.sh decision relay, the relay ledger (.agents/team/relays/) and the launch snapshots (.agents/team/registry/Supervisor.hooks.jsonl) are the Supervisor's, from the main checkout — never from a team clone (refused)"
fi
# The Operator's mandate (team-mandate.sh grant|pause and its file), the Supervisor's delegated
# answer and handback, and the delegation ledger: the main checkout's, never a clone's — a stage or
# a lead must not grant itself a mandate or mint a delegated answer.
MANDATE='team-mandate\.sh["'"'"']?[[:space:]]+["'"'"']?(grant|pause)|team-delegate\.sh["'"'"']?[[:space:]]+["'"'"']?(grant|pause)|team-delegate\.sh["'"'"']?[[:space:]]+["'"'"']?summary[[:space:]]+--ended|team-lead\.sh["'"'"']?[[:space:]]+["'"'"']?decision["'"'"']?[[:space:]]+["'"'"']?handback|team-lead\.sh.*[[:space:]]--delegated([[:space:]]|$)'
MANDATES='(^|[^[:alnum:]_.-])(\./)?(\.agents/team/|[^[:space:]]*/\.agents/team/)(delegated(/|[[:space:]]|$)|mandate\.json)'
if [[ "$CMD" =~ $MANDATE ]] || [[ "$CMD" =~ $MANDATES ]]; then
  refuse "the Operator's mandate, the Supervisor's delegated answer and the delegation ledger (.agents/team/mandate.json, .agents/team/delegated/) belong to the main checkout — never from a team clone (refused)"
fi
# The overlap review record (#394): the writers (record, the --save-list snapshot) and the ledger
# that lets a merge through are the Supervisor's; `team-overlap.sh check` stays allowed. A command
# naming a writer passes only as an inspection (the trunk rule's forms: a grep or a commit message
# that mentions it); any command naming the ledger is refused.
OVMSG="an overlap review record and the overlap ledger (.agents/team/overlap/) are the Supervisor's, from the main checkout — never from a team clone (refused)"
OVREC='(team-overlap\.sh|team_overlap\.py)["'"'"']?([[:space:]]+[^[:space:]|;&]+)*[[:space:]]+["'"'"']?(record|--save-list)["'"'"']?([[:space:]]|$)'
OVLED='(^|[^[:alnum:]_.-])(\./)?(\.agents/team/|[^[:space:]]*/\.agents/team/)overlap(/|[[:space:]]|$)'
[[ "$CMD" =~ $OVLED ]] && refuse "$OVMSG"
[[ "$CMD" =~ $OVREC ]] && inspect_only "$OVMSG"
# The merge-policy evaluator (#452) and its ledger: the Supervisor's, like the trunk writers — any
# command naming the ledger is refused, an entry point passes only as an inspection in a role session.
MPMSG="the merge-policy evaluator and its ledger (.agents/team/merge-policy/) are the Supervisor's, from the main checkout — never from a team clone (refused)"
MPINV='(team-merge-policy\.sh|team_merge_policy\.py)'
MPLED='(^|[^[:alnum:]_.-])(\./)?(\.agents/team/|[^[:space:]]*/\.agents/team/)merge-policy(/|[[:space:]]|["'"'"';|&)]|$)'
[[ "$CMD" =~ $MPLED ]] && refuse "$MPMSG"
[[ "$CMD" =~ $MPINV ]] && [ -f "$ROOT/.agents/team/session.json" ] && inspect_only "$MPMSG"
# The personal level (#639). An inspection form can still write (`cat x > file`, `git mv`,
# `git diff --output=`), so a segment naming the file has none of these either.
if [ -n "$PERSONAL" ]; then
  PLMSG="the personal level is the developer's, from the main checkout — /setup:personal (refused)"
  PLSET='personal_settings\.py[^;&|]*[[:space:]"'"'"'](set|alerts|machine)([^[:alnum:]_-]|$)'
  PLGIT='^[[:space:]]*git([[:space:]]+-C[[:space:]]+[^[:space:]]+)?[[:space:]]+(rm|mv)([[:space:]]|$)'
  # Harmless stderr redirects go first: `2>&1` would be split at its `&`.
  PLCMD=$(printf '%s' "$CMD" | sed -E 's/2>(\/dev\/null|&1)([[:space:];|)]|$)/\2/g')
  shopt -s nocasematch
  if [[ "$CMD" =~ personal\.local ]] || [[ "$CMD" =~ $PLSET ]]; then
    shopt -u nocasematch
    inspect_only "$PLMSG" "$PLCMD"
    shopt -s nocasematch
    while IFS= read -r seg; do
      [[ "$seg" =~ personal\.local ]] || continue
      masked=$(mask_quoted "$seg")
      case "$masked" in *'>'*) refuse "$PLMSG" ;; esac
      [[ "$masked" =~ $PLGIT ]] && refuse "$PLMSG"
      [[ "$seg" =~ [[:space:]][\"\']?--ou ]] && refuse "$PLMSG"
    done <<EOF_PL
$(git_segments "$PLCMD")
EOF_PL
  fi
  shopt -u nocasematch
fi
ASKCMD=""
[[ "$CMD" =~ $ASKS ]] && ! [[ "$CMD" =~ $WAITF ]] && ASKCMD=1
[ -n "$ASKCMD" ] || [[ "$CMD" =~ $INVOKE ]] || [[ "$CMD" =~ $ANSWER ]] || [[ "$CMD" =~ $DECIDE ]] || exit 0

LIB="$(cd "$(dirname "$0")/../lib" 2>/dev/null && pwd)"
cd "$ROOT" 2>/dev/null || refuse "verdict guard: cannot enter $ROOT — refused"
{ . "$LIB/team-lib.sh" && . "$LIB/team-lead-lib.sh"; } 2>/dev/null \
  || refuse "verdict guard: team-lib.sh or team-lead-lib.sh missing — refused"
SID=$(printf '%s' "$PAYLOAD" | jq -r '.session_id // ""' 2>/dev/null)
# An empty sid would skip the session comparison in team_lead_caller: fail closed.
[ -n "$SID" ] && team_lead_caller "$SID" \
  || refuse "team-verdict.sh, team-answer.sh, team-lead.sh decision and the runs/<run>/asks/ and decisions/ files are the per-run TeamLead's — this session is not it (refused)"
exit 0
