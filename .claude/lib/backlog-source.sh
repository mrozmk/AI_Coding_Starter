#!/usr/bin/env bash
# The plan-owner resolver — the ONLY reader of workflow.backlog_source (tracker | local | none;
# absent = legacy). /setup:start is the key's only writer; no command parses the key itself.
#
# Usage: bash .claude/lib/backlog-source.sh [show|recommend|effect|owner] [--mode brownfield|greenfield]
#          [--tracker jira|github|none] [--to tracker|local|none] [--root <dir>]
#   show                                    (default) the recorded owner, its source, the effective
#                                           tracker (team-tracker.sh which) and the backlog file
#                                           → backlog_source= source=profile|legacy
#                                             tracker=<t>|unresolved backlog_file=present|absent
#   recommend --mode <m> --tracker <t>      the Q9 options of /setup:start; <t> = the tracker after
#                                           that run → options= recommended= reason=default|recorded
#                                             evidence=none|<text> current= current_source=legacy|profile|invalid
#   effect --to <owner>                     what a switch touches → from= to= mapped_epics= mapped_tasks=
#                                             mapped_check= open_runs= open_runs_check= run=<team> <ticket> <run>… writes=none
#   owner [--root <dir>]                    the plan owner for consumers (.agents/reference/plan-owner.md)
#                                           → owner=local|tracker|none|legacy|invalid
#                                             backlog_file=present|absent repair=none|<line>; always exit 0
#
# One key=value record per line. A stored value that is not a plain printable string is printed as
# JSON (null, "", 3, "a\nb"), so every record stays one line.
#
# Exit codes: 0 ok · 2 usage, an invalid profile, or (show) an invalid owner / an unloadable tracker
#   profile — each with an `error: … — repair: …` line on stderr. `owner` exits 2 only on a usage
#   error: every other failure is `owner=invalid` with a `repair=` line.
# Read-only: writes no project file, makes no network call. Bash 3.2 compatible (macOS /bin/bash).
set -uo pipefail

# Physical: backlog-check.mjs's entry guard compares the module path and prints nothing through a symlink.
HERE="$(cd "$(dirname "$0")" && pwd -P)"
USAGE="usage: backlog-source.sh [show|recommend|effect|owner] [--mode brownfield|greenfield] [--tracker jira|github|none] [--to tracker|local|none] [--root <dir>]"

die() { echo "error: $2" >&2; exit "$1"; }
usage() { die 2 "$USAGE${1:+ — $1}"; }

OP=show
case "${1:-}" in
  show|recommend|effect|owner) OP="$1"; shift ;;
  '') ;;
  --*) ;;
  *) usage "unknown op '$1'" ;;
esac
MODE=""; TRK=""; TO=""; ROOT_ARG=""
while [ $# -gt 0 ]; do
  case "$1" in
    --mode|--tracker|--to|--root) [ $# -ge 2 ] || usage "$1 needs a value" ;;
    *) usage "unknown argument '$1'" ;;
  esac
  case "$1" in
    --root) [ "$OP" = owner ] || usage "--root is an owner flag"
      ROOT_ARG="$2" ;;
    --mode) [ "$OP" = recommend ] || usage "--mode is a recommend flag"
      case "$2" in brownfield|greenfield) MODE="$2" ;; *) usage "--mode $2" ;; esac ;;
    --tracker) [ "$OP" = recommend ] || usage "--tracker is a recommend flag"
      case "$2" in jira|github|none) TRK="$2" ;; *) usage "--tracker $2" ;; esac ;;
    --to) [ "$OP" = effect ] || usage "--to is an effect flag"
      case "$2" in tracker|local|none) TO="$2" ;; *) usage "--to $2" ;; esac ;;
  esac
  shift 2
done
if [ "$OP" = recommend ] && { [ -z "$MODE" ] || [ -z "$TRK" ]; }; then usage "recommend needs --mode and --tracker"; fi
if [ "$OP" = effect ] && [ -z "$TO" ]; then usage "effect needs --to"; fi

# owner_out <owner> <backlog_file> <repair> → the owner op's three records, then exit 0
owner_out() {
  echo "owner=$1"
  echo "backlog_file=$2"
  echo "repair=$(printf '%s' "$3" | tr '\n' ' ')"
  exit 0
}

if [ -n "$ROOT_ARG" ]; then
  ROOT="$(cd "$ROOT_ARG" 2>/dev/null && pwd -P)" || owner_out invalid absent "--root $ROOT_ARG is not a directory"
else
  ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd -P)"
fi
P="$ROOT/.claude/project-profile.json"
PROFILE='{}'
JSON_REPAIR=".claude/project-profile.json is not valid JSON (one JSON object expected) — repair: fix the file, or run /setup:start --rerun"
if [ -f "$P" ]; then
  if ! jq -se 'length == 1 and (.[0] | type == "object")' "$P" > /dev/null 2>&1; then
    if [ "$OP" = owner ]; then
      bf=absent; [ ! -s "$ROOT/.agents/backlog.md" ] || bf=present
      owner_out invalid "$bf" "$JSON_REPAIR"
    fi
    die 2 "$JSON_REPAIR"
  fi
  PROFILE="$(cat "$P")"
fi
pj() { printf '%s\n' "$PROFILE" | jq -r "$1"; }

SOURCE="$(pj 'if (.workflow|type)=="object" and (.workflow|has("backlog_source")) then "profile" else "legacy" end')"
KNOWN=""
if [ "$SOURCE" = legacy ]; then
  VALUE=unset
else
  VALUE="$(pj '.workflow.backlog_source | if type=="string" and length>0 and (explode | all(. >= 32 and . != 127)) then . else tojson end')"
  if printf '%s\n' "$PROFILE" | jq -e '.workflow.backlog_source | . == "tracker" or . == "local" or . == "none"' > /dev/null; then
    KNOWN="$(pj .workflow.backlog_source)"
  fi
fi
BACKLOG_FILE=absent
[ ! -s "$ROOT/.agents/backlog.md" ] || BACKLOG_FILE=present
VALUE_REPAIR="workflow.backlog_source=$VALUE must be tracker, local or none — repair: run /setup:start --rerun and answer \"Who owns the work plan?\", or set the key by hand"
NONE_REPAIR="workflow.backlog_source=tracker needs a tracker, but the effective tracker is none — repair: run /setup:start --rerun and choose local or none, or configure a tracker first"

op_show() {
  local out tracker=unresolved errs=0
  # Both streams in one variable: `which` prints nothing to stdout before its profile load fails.
  if out="$(cd "$ROOT" && bash "$HERE/team-tracker.sh" which 2>&1)"; then
    tracker="$(printf '%s\n' "$out" | sed -n 's/^tracker=//p')"
  fi
  echo "backlog_source=$VALUE"
  echo "source=$SOURCE"
  echo "tracker=$tracker"
  echo "backlog_file=$BACKLOG_FILE"
  if [ "$SOURCE" = profile ] && [ -z "$KNOWN" ]; then
    echo "error: $VALUE_REPAIR" >&2
    errs=1
  fi
  if [ "$KNOWN" = tracker ] && [ "$tracker" = none ]; then
    echo "error: $NONE_REPAIR" >&2
    errs=1
  fi
  if [ "$tracker" = unresolved ]; then
    [ -z "$out" ] || printf '%s\n' "$out" >&2
    errs=1
  fi
  [ "$errs" -eq 0 ] || exit 2
}

# `which` runs only in the tracker row, so legacy fixtures (no git, no profile) never reach the adapter.
op_owner() {
  local out top tracker
  if [ "$SOURCE" = legacy ]; then owner_out legacy "$BACKLOG_FILE" none; fi
  case "$KNOWN" in
    local|none) owner_out "$KNOWN" "$BACKLOG_FILE" none ;;
    tracker) ;;
    *) owner_out invalid "$BACKLOG_FILE" "$VALUE_REPAIR" ;;
  esac
  if [ -n "$ROOT_ARG" ]; then
    top="$(cd "$ROOT" && git rev-parse --show-toplevel 2>/dev/null)" && top="$(cd "$top" && pwd -P)" || top=""
    [ "$top" = "$ROOT" ] || owner_out tracker "$BACKLOG_FILE" "tracker not verifiable — $ROOT is not a git toplevel"
  fi
  if out="$(cd "$ROOT" && bash "$HERE/team-tracker.sh" which 2>&1)"; then
    tracker="$(printf '%s\n' "$out" | sed -n 's/^tracker=//p')"
    [ "$tracker" != none ] || owner_out invalid "$BACKLOG_FILE" "$NONE_REPAIR"
    owner_out tracker "$BACKLOG_FILE" none
  fi
  out="$(printf '%s\n' "$out" | sed -n '/./{p;q;}')"
  owner_out tracker "$BACKLOG_FILE" "${out:-team-tracker.sh which failed}"
}

op_recommend() {
  local options=tracker,local,none current_source recommended reason evidence=none
  [ "$TRK" != none ] || options=local,none
  if [ "$SOURCE" = legacy ]; then current_source=legacy
  elif [ -n "$KNOWN" ] && case ",$options," in *",$KNOWN,"*) true ;; *) false ;; esac; then current_source=profile
  else current_source=invalid
  fi
  if [ "$current_source" = profile ]; then
    recommended="$KNOWN"; reason=recorded
  else
    reason=default
    if [ "$MODE" = brownfield ] && [ "$TRK" != none ]; then recommended=tracker; else recommended=local; fi
  fi
  if [ "$reason" = default ] && [ "$recommended" = tracker ] && [ "$BACKLOG_FILE" = present ]; then
    evidence=".agents/backlog.md exists — it may hold a local plan or retained history; answer explicitly"
  fi
  echo "options=$options"
  echo "recommended=$recommended"
  echo "reason=$reason"
  echo "evidence=$evidence"
  echo "current=$VALUE"
  echo "current_source=$current_source"
}

# field <file> <jq path> → the value as text, "" when missing
field() { jq -r "$2 // \"\" | tostring" "$1" 2>/dev/null; }

# mapped_rows → mapped_epics= mapped_tasks= mapped_check= (backlog-check.mjs --mapped, when node is on PATH)
mapped_rows() {
  local node j epics=unknown tasks=unknown check
  node="${BACKLOG_SOURCE_NODE:-node}"
  if ! command -v "$node" > /dev/null 2>&1; then
    check="unknown — node not on PATH"
  elif j="$("$node" "$HERE/backlog-check.mjs" --mapped --root "$ROOT" 2>/dev/null)" \
    && printf '%s\n' "$j" | jq -e 'type == "object"' > /dev/null 2>&1; then
    epics="$(printf '%s\n' "$j" | jq -r '.epics // "unknown"')"
    tasks="$(printf '%s\n' "$j" | jq -r '.tasks // "unknown"')"
    check="$(printf '%s\n' "$j" | jq -r 'if .reason == null then "complete" else "unknown — \(.reason)" end')"
  else
    check="unknown — backlog-check --mapped failed"
  fi
  echo "mapped_epics=$epics"
  echo "mapped_tasks=$tasks"
  echo "mapped_check=$check"
}

# open_runs → open_runs= open_runs_check= run=<team> <ticket> <run>… (the main checkout's anchors)
open_runs() {
  local a team ticket arun lrun crun clone run n=0 bad=0 runs=""
  if [ -f "$ROOT/.agents/team/team.json" ]; then
    echo "open_runs=0"
    echo "open_runs_check=incomplete — a team clone; the anchors live in the main checkout"
    return 0
  fi
  for a in "$ROOT"/.agents/team/anchors/*.json; do
    [ -f "$a" ] || continue
    if ! jq -e 'type == "object"' "$a" > /dev/null 2>&1; then bad=$((bad + 1)); continue; fi
    team="$(field "$a" .team)"; ticket="$(field "$a" .ticket)"; arun="$(field "$a" .run)"
    lrun="$(field "$a" .lead_sessions.run)"; crun="$(field "$a" .closed.run)"; clone="$(field "$a" .clone)"
    if [ -z "$clone" ] || [ ! -d "$clone/.agents/team" ]; then bad=$((bad + 1)); continue; fi
    [ -e "$clone/.agents/team/run" ] || continue
    if [ ! -r "$clone/.agents/team/run" ]; then bad=$((bad + 1)); continue; fi
    run="$(head -n 1 "$clone/.agents/team/run" | tr -d '[:space:]')"
    [ -n "$run" ] || continue
    [ "$run" = "$arun" ] || [ "$run" = "$lrun" ] || continue
    [ "$run" != "$crun" ] || continue
    [ ! -e "$clone/.agents/team/runs/$run/closed.json" ] || continue
    [ ! -e "$clone/.agents/team/runs/$run/finalized" ] || continue
    n=$((n + 1))
    runs="${runs}run=$team $ticket $run
"
  done
  echo "open_runs=$n"
  if [ "$bad" -eq 0 ]; then echo "open_runs_check=complete"
  else echo "open_runs_check=incomplete — $bad anchor(s) or clone file(s) unreadable"
  fi
  printf '%s' "$runs"
}

op_effect() {
  echo "from=$VALUE"
  echo "to=$TO"
  mapped_rows
  open_runs
  echo "writes=none"
}

case "$OP" in
  show) op_show ;;
  recommend) op_recommend ;;
  effect) op_effect ;;
  owner) op_owner ;;
esac
exit 0
