#!/usr/bin/env bash
# The tracker move after a merge — every decision of it, so /pr-merge (Step 6a, Step G6) and the
# Supervisor's GitHub merge order (team-pipeline.md §6 step 6) move a Jira ticket the same way.
# The session runs the Jira MCP calls between the ops (.agents/reference/tracker-merged.md); this
# script judges what they return and makes no network call.
#
# Usage: bash .claude/lib/team-tracker-merged.sh <op> …
#   plan --pr <n> [--commit <sha>] [--title <t>] [--source <ref>]          the PR form
#   plan --team <team> [--run <run>] [--pr <n> --commit <sha> --source <ref>]  the team form
#        → `skip: <why>` | `move: <KEY>` + `target=<T>` + `pr=<n>` + `comment=<text>`
#   guard --target <T> --status <S> --pr <n> --comments <issue read file>
#        → `already <T>` | `already commented — status <S>` | `comments unreadable — not transitioned`
#          | `not transitioned — status <S>` | `eligible`
#   pick --target <T> --transitions <transitions read file>
#        → `transition <id>` | `no <T> transition — available: <names>` | `ambiguous <T> transitions: <ids>`
#
# The team form takes the ticket from the team's anchor and the PR and merge commit from the run's
# done integration intent (GitHub); without an intent (Azure DevOps) --pr, --commit and --source are
# required and the source branch must be the anchor's. The PR form takes the first ticket key of the
# title, else of the source ref. The tracker is the effective one (team_tracker_profile_load).
#
# Exit codes: 0 decided · 2 usage/profile/unreadable input · 3 refused (team input disagrees).
# Bash 3.2 compatible (macOS /bin/bash).
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/team-profile.sh"
root="$(git rev-parse --show-toplevel)"

die() { echo "error: $2" >&2; exit "$1"; }
refuse() { echo "refused: $*" >&2; exit 3; }
usage() { die 2 "usage: team-tracker-merged.sh plan|guard|pick … (see the header)"; }
lc() { jq -rn --arg s "$1" '$s | ascii_downcase'; }

op="${1:-}"
[ $# -eq 0 ] || shift
TEAM="" RUN="" PR="" COMMIT="" COMMIT_SET="" TITLE="" SOURCE="" TARGET="" STATUS="" FILE=""
while [ $# -gt 0 ]; do
  [ $# -ge 2 ] || usage
  case "$1" in
    --team) TEAM="$2" ;;
    --run) RUN="$2" ;;
    --pr) PR="$2" ;;
    --commit) COMMIT="$2"; COMMIT_SET=1 ;;
    --title) TITLE="$2" ;;
    --source) SOURCE="$2" ;;
    --target) TARGET="$2" ;;
    --status) STATUS="$2" ;;
    --comments|--transitions) FILE="$2" ;;
    *) usage ;;
  esac
  shift 2
done

# The merged status of domain/jira.md (`Merged status:` line), else Done.
merged_target() {
  local f="$root/.agents/memory/domain/jira.md" l
  l="$( [ ! -f "$f" ] || grep -m1 -F 'Merged status:' "$f" || true)"
  [ -n "$l" ] || { echo Done; return; }
  l="${l#*Merged status:}"
  l="$(printf '%s' "$l" | tr -d '`' | sed -e 's/^[*[:space:]]*//' -e 's/[*[:space:]]*$//')"
  echo "${l:-Done}"
}

op_plan() {
  [ -n "$TEAM" ] || [ -n "$PR" ] || usage
  if [ -n "$TEAM" ] && ! [[ "$TEAM" =~ ^[a-z0-9-]+$ ]]; then die 2 "team name '$TEAM' must match ^[a-z0-9-]+\$"; fi
  team_tracker_profile_load "$root"
  case "$TEAM_TRACKER" in
    github) echo "skip: tracker github — the PR's closing keyword and the wrapup's delivered status cover it"; exit 0 ;;
    none) echo "skip: tracker none — nothing to move"; exit 0 ;;
  esac
  local key="" a arun branch i state ipr isha re
  if [ -n "$TEAM" ]; then
    a="$(jq -c '.' "$root/.agents/team/anchors/$TEAM.json" 2>/dev/null)" || a=""
    [ -n "$a" ] || refuse "no anchor for team $TEAM"
    [ "$(jq -r '.mismatch == true' <<<"$a")" = false ] || refuse "anchor of $TEAM is marked mismatch"
    arun="$(jq -r '.run // ""' <<<"$a")"
    branch="$(jq -r '.branch // ""' <<<"$a")"
    [ -z "$RUN" ] || [ "$RUN" = "$arun" ] || refuse "run $RUN is not the anchor's run $arun"
    i="$root/.agents/team/integrate/$TEAM-$arun.json"
    if [ -f "$i" ]; then
      state="$(jq -r '.state // ""' "$i" 2>/dev/null)" || refuse "integration intent of $arun is unreadable"
      [ "$state" = done ] || refuse "integration of $arun is $state, not done"
      ipr="$(jq -r '.pr // "" | tostring' "$i")"; isha="$(jq -r '.merge_sha // ""' "$i")"
      [ -z "$PR" ] || [ "$PR" = "$ipr" ] || refuse "--pr $PR disagrees with the intent ($ipr)"
      [ -z "$COMMIT" ] || [ "$COMMIT" = "$isha" ] || refuse "--commit $COMMIT disagrees with the intent ($isha)"
      PR="$ipr"; COMMIT="$isha"
    else
      [ -n "$PR" ] && [ -n "$COMMIT_SET" ] && [ -n "$SOURCE" ] \
        || refuse "no done integration intent for $arun — the team form needs --pr, --commit and --source"
      [ "${SOURCE#refs/heads/}" = "$branch" ] || refuse "source $SOURCE is not the anchor's branch $branch"
    fi
    key="$(jq -r '.ticket // ""' <<<"$a")"
    [[ "$key" =~ $TEAM_KEY_REGEX ]] || refuse "ticket $key is not a $TEAM_TRACKER key"
  else
    # The shared shape (backlog-check.mjs JIRA_ISSUE_KEY_SOURCE, #478) bounded on both sides, with a
    # project part of 2+ characters: a deliberate free-text rule, so `OPS_CORE-42` never yields `CORE-42`.
    # An `_` may follow the key (`fix/ABC-12_login` → `ABC-12`), as before #478.
    re='(^|[^A-Za-z0-9_])([A-Z][A-Z0-9_]+-[0-9]+)($|[^A-Za-z0-9])'
    if [[ "$TITLE" =~ $re ]] || [[ "$SOURCE" =~ $re ]]; then key="${BASH_REMATCH[2]}"; fi
    [ -n "$key" ] || { echo "skip: no ticket key — not transitioned"; exit 0; }
  fi
  echo "move: $key"
  echo "target=$(merged_target)"
  echo "pr=$PR"
  echo "comment=Merged in PR #$PR, merge commit ${COMMIT:-unavailable}"
}

op_guard() {
  [ -n "$TARGET" ] && [ -n "$PR" ] && [ -n "$FILE" ] || usage
  if [ "$(lc "$STATUS")" = "$(lc "$TARGET")" ]; then echo "already $TARGET"; exit 0; fi
  [ -r "$FILE" ] || die 2 "comments read $FILE is unreadable"
  # The Jira read shapes of tracker-snapshot.mjs: an MCP envelope ({result: "<json>"}), a JSON
  # string, the MCP issue (.comments) or raw REST (.fields.comment.comments); ADF or string bodies.
  local ev
  ev="$(jq -r --arg m "Merged in PR #$PR," '
    def decode: if type == "string" then fromjson
      elif type == "object" and (.result | type) == "string" then .result | fromjson
      else . end;
    def lines: if type == "string" then split("\n")[] | sub("\r$"; "")
      elif type == "object" then .content[]? | select(.type == "paragraph")
        | [.. | objects | select(.type == "text") | .text] | join("")
      else empty end;
    decode | decode | (.comments // .fields.comment.comments) as $c
    | if ($c | type) != "array" then "unreadable"
      elif any($c[]; .body | lines | startswith($m)) then "commented"
      else "none" end' "$FILE" 2>/dev/null)" || die 2 "comments read $FILE is not JSON"
  case "$ev" in
    unreadable) echo "comments unreadable — not transitioned"; exit 0 ;;
    commented) echo "already commented — status $STATUS"; exit 0 ;;
  esac
  local s started
  s="$(lc "$STATUS")"
  started="$(jq -r '.jira.started_status // ""' "$root/.claude/project-profile.json" 2>/dev/null || true)"
  if [ "$s" = "to do" ] || [ "$s" = "in progress" ] || { [ -n "$started" ] && [ "$s" = "$(lc "$started")" ]; }; then
    echo eligible
  else
    echo "not transitioned — status $STATUS"
  fi
}

op_pick() {
  [ -n "$TARGET" ] && [ -n "$FILE" ] || usage
  [ -r "$FILE" ] || die 2 "transitions unreadable"
  # The same read shapes as guard: an MCP envelope or a JSON string around the array or object.
  jq -r --arg t "$TARGET" '
    def decode: if type == "string" then fromjson
      elif type == "object" and (.result | type) == "string" then .result | fromjson
      else . end;
    decode | decode
    | (if type == "array" then .
     elif type == "object" and (.transitions | type) == "array" then .transitions
     else error("shape") end) as $ts
    | def dest: (if (.to | type) == "object" then .to.name elif (.to | type) == "string" then .to else null end)
        // .to_status // (if .to == null and .to_status == null then .name else null end);
      [$ts[] | select((dest // "" | tostring | ascii_downcase) == ($t | ascii_downcase)) | .id | tostring] | unique
    | if length == 1 then "transition \(.[0])"
      elif length == 0 then "no \($t) transition — available: \([$ts[].name // empty] | join(", "))"
      else "ambiguous \($t) transitions: \(join(" "))" end' "$FILE" 2>/dev/null \
    || die 2 "transitions unreadable"
}

case "$op" in
  plan) op_plan ;;
  guard) op_guard ;;
  pick) op_pick ;;
  *) usage ;;
esac
