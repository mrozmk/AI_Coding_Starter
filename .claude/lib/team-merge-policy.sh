#!/usr/bin/env bash
# Merge policy of a team run (#452, observe only): evaluates the run's project half and starter half
# against teams.policy.merge, read only from the verified origin/<Trunk>, and records the outcome.
#
# Usage: bash .claude/lib/team-merge-policy.sh <team>
#   e.g. bash .claude/lib/team-merge-policy.sh alfa
#
# Run from the main checkout, after the run's `accepted` event and before team-starter-land.sh
# (supervisor-sessions.md → Auto-merge). Prints nothing when the policy is absent or off. Otherwise
# the first line is `MERGE-POLICY: <mode> · proceed|ask|blocked|error[ — <reason>]` (or
# `MERGE-POLICY: error — <reason>` when the policy itself is unreadable or invalid), one
# `ask — <rule>: <paths>` line per rule hit (starter paths prefixed `starter:`), and the last line
# `record: .agents/team/merge-policy/<team>-<run>.json` (`record: none — …` when nothing was written).
# In this slice nothing is enforced: whatever it prints, the merge goes on.
#
# Order: usage · policy (off → silent) · clone, team.json, run · the anchor · the run accepted and
# idle · origin's branch and line tips, fetched into the main checkout (no git command ever runs in
# the clone) · the starter half: landing receipt, else the registered worktree, else none · evaluate.
# Exit: 0 after valid usage, whatever the outcome · 2 usage. Fetches only — never a merge, checkout
# or push. Bash 3.2 compatible (macOS /bin/bash).
set -uo pipefail

usage() {
  echo "usage: bash .claude/lib/team-merge-policy.sh <team>" >&2
  sed -n '8,20p' "$0" | sed 's/^# \{0,1\}//' >&2
  exit 2
}
[ $# = 1 ] && [[ "$1" =~ ^[a-z0-9][a-z0-9-]*$ ]] || usage
TEAM="$1"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(git rev-parse --show-toplevel 2>/dev/null)" || usage

# ---- 1. the policy, from the verified trunk ------------------------------------------------------

P="$(python3 -I "$HERE/team_merge_policy.py" policy "$root" 2>/dev/null)" || P=""
state="$(jq -r '.state // empty' <<<"$P" 2>/dev/null)" || state=""
[ "$state" != off ] || exit 0
[ -n "$state" ] || { P='{"state": "error", "reason": "policy step failed"}'; state=error; }

W="$(mktemp -d "${TMPDIR:-/tmp}/merge-policy.XXXXXX")" || { echo "MERGE-POLICY: error — no temp dir"; exit 0; }
trap 'rm -rf "$W"' EXIT

REC="-"; ERRV=""; BLK=""; STARTER_NONE=false; HALVES='[]'; TICKET=""; RUN=""; MODE=""
# evaluate_now → hands what is known to the core, which prints the outcome; never returns.
evaluate_now() {
  jq -n --arg root "$root" --arg team "$TEAM" --arg run "$RUN" --arg ticket "$TICKET" --arg mode "$MODE" \
    --argjson policy "$P" --arg blocked "$BLK" --arg error "$ERRV" --argjson sn "$STARTER_NONE" \
    --argjson halves "$HALVES" \
    '{root: $root, team: $team, run: $run, ticket: $ticket, run_mode: $mode, policy: $policy,
      blocked: (if $blocked == "" then null else $blocked end),
      error: (if $error == "" then null else $error end), starter_none: $sn, halves: $halves}' \
    > "$W/in.json" || { echo "MERGE-POLICY: error — cannot write the evaluator input"; exit 0; }
  python3 -I "$HERE/team_merge_policy.py" evaluate "$W/in.json" "$REC"
  exit 0
}

# ---- 2. the clone, its team.json and run (data files only) ---------------------------------------

. "$HERE/team-profile.sh"
. "$HERE/team-integrate-lib.sh"
# team_profile_load exits on a malformed local profile: resolve in a subshell.
CLONE="$( { . "$HERE/team-lib.sh" && team_profile_load "$root" && team_clone_dir "$TEAM" "$root"; } 2>/dev/null )" \
  || CLONE=""
[ -n "$CLONE" ] || { ERRV="local profile unreadable"; evaluate_now; }
TD="$CLONE/.agents/team"
[ -f "$TD/team.json" ] || { ERRV="no run for team $TEAM"; evaluate_now; }
TICKET="$(jq -r '.ticket // "" | tostring' "$TD/team.json" 2>/dev/null)" || TICKET=""
MODE="$(jq -r '.mode // "brainstorm"' "$TD/team.json" 2>/dev/null)" || MODE=""
RUN="$(cat "$TD/run" 2>/dev/null || true)"
[[ "$RUN" =~ ^[a-z0-9][a-z0-9-]*$ ]] || { RUN=""; ERRV="no run for team $TEAM"; evaluate_now; }

# ---- 2b. the anchor: the main checkout's trusted copy of ticket, branch, line and run -------------

AF="$root/.agents/team/anchors/$TEAM.json"
BR=""; LINE=""
if [ ! -f "$AF" ]; then
  BLK="anchor mismatch: no anchor"
else
  for f in ticket branch line run; do
    if [ "$f" = run ]; then mine="$RUN"
    else mine="$(jq -r --arg f "$f" '.[$f] // "" | tostring' "$TD/team.json" 2>/dev/null)"; fi
    [ "$(jq -r --arg f "$f" '.[$f] // "" | tostring' "$AF" 2>/dev/null)" = "$mine" ] || { BLK="anchor mismatch: $f"; break; }
  done
  [ -n "$BLK" ] || [ "$(jq -r '.mismatch // false' "$AF" 2>/dev/null)" != true ] || BLK="anchor mismatch: flagged"
  BR="$(jq -r '.branch // ""' "$AF" 2>/dev/null)"; LINE="$(jq -r '.line // ""' "$AF" 2>/dev/null)"
  arun="$(jq -r '.run // ""' "$AF" 2>/dev/null)"
  # The record follows the anchor's run, never the clone's: a stale clone cannot overwrite another run.
  if [[ "$arun" =~ ^[a-z0-9][a-z0-9-]*$ ]]; then
    RUN="$arun"; REC="$root/.agents/team/merge-policy/$TEAM-$arun.json"
  fi
fi
[ "$state" != error ] || evaluate_now
[ -z "$BLK" ] || evaluate_now

# ---- 3. the run is accepted and idle; the project half from origin --------------------------------

rr="$(team_run_ready "$TEAM" "$CLONE" "$RUN" "$MODE" 2>&1 >/dev/null)" \
  || { BLK="$(printf '%s\n' "$rr" | head -n 1 | sed 's/^error: //')"; [ -n "$BLK" ] || BLK="run not ready"; evaluate_now; }
LAST="$(team_mode_last_role "$MODE" "$CLONE")"
arec="$(ls -1 "$TD/runs/$(team_ie_run_ref "$TD" "$RUN")/$LAST-"*.json.accepted 2>/dev/null | tail -n 1)" || arec=""
PW=""
[ -z "$arec" ] || PW="$(jq -r '.output_rev // ""' "${arec%.accepted}" 2>/dev/null || true)"
[ -n "$PW" ] || { BLK="no accepted $LAST revision in run $RUN"; evaluate_now; }
pls="$(git -C "$root" ls-remote origin "refs/heads/$BR" "refs/heads/$LINE" 2>/dev/null)" \
  || { ERRV="cannot read origin's $BR/$LINE"; evaluate_now; }
PS="$(awk -v r="refs/heads/$BR" '$2 == r {print $1}' <<<"$pls")"
PT="$(awk -v r="refs/heads/$LINE" '$2 == r {print $1}' <<<"$pls")"
[ -n "$PS" ] && [ -n "$PT" ] || { ERRV="cannot read origin's $BR/$LINE"; evaluate_now; }
git -C "$root" fetch --quiet --no-tags origin "refs/heads/$BR" "refs/heads/$LINE" 2>/dev/null \
  || { ERRV="cannot read origin's $BR/$LINE (fetch failed)"; evaluate_now; }
[ "$PS" = "$PW" ] || { BLK="source moved (tip $PS, accepted $PW)"; evaluate_now; }
PH="$(jq -n --arg repo "$root" --arg t "$PT" --arg s "$PS" --arg l "$LINE" \
  '{name: "project", repo: $repo, kind: "candidate", target: $t, source: $s, line: $l}')"

# ---- 4. the starter half (only when this project develops the starter) ---------------------------

SH=""
SR="$(jq -r '.teams.starter_root // empty' "$root/.claude/project-profile.json" 2>/dev/null)" || SR=""
if [ -n "$SR" ]; then
  case "$SR" in /*) ;; *) SR="$root/$SR" ;; esac
  RCPT="$root/.agents/team/overlap/$TEAM-$RUN.starter.json"
  [ -d "$SR" ] || { ERRV="no starter checkout at $SR"; evaluate_now; }
  SR="$(cd "$SR" && pwd -P)"
  if [ -f "$RCPT" ]; then
    SH="$(jq -c --arg repo "$SR" 'select(type == "object" and (.tip | type) == "string" and .tip != "")
      | {name: "starter", repo: $repo, kind: "landed", M: (.M // ""), base: (.base // ""), source: .tip,
         from: "receipt"}' "$RCPT" 2>/dev/null)" || SH=""
    [ -n "$SH" ] || { ERRV="starter receipt unreadable"; evaluate_now; }
  else
    # reg_records → one line per registered worktree: <canonical path> TAB <path> TAB <head> TAB
    # <branch ref or `detached`> (team-starter-land.sh's parse of the `-z` records).
    reg_records() {
      local raw l p="" h="" b="" c
      raw="$(git -C "$SR" worktree list --porcelain -z | tr '\0' '\n')" || return 1
      reg_emit() {
        [ -n "$p" ] || return 0
        c="$p"; [ ! -d "$p" ] || c="$(cd "$p" && pwd -P)"
        printf '%s\t%s\t%s\t%s\n' "$c" "$p" "$h" "${b:-detached}"
      }
      while IFS= read -r l; do
        case "$l" in
          "worktree "*) p="${l#worktree }" ;;
          "HEAD "*)     h="${l#HEAD }" ;;
          "branch "*)   b="${l#branch }" ;;
          "")           reg_emit; p=""; h=""; b="" ;;
        esac
      done <<<"$raw"
      reg_emit
    }
    REG="$(reg_records)" || { ERRV="cannot read the worktree registry of $SR"; evaluate_now; }
    want="$(basename "$SR")-$TEAM-$TICKET"
    hits="$(printf '%s\n' "$REG" | awk -F'\t' -v t="$want" '{ n = split($1, a, "/") } a[n] == t')"
    case "$(printf '%s' "$hits" | grep -c . || true)" in
      0) STARTER_NONE=true ;;
      1) WTIP="$(printf '%s' "$hits" | cut -f3)"
         git -C "$SR" fetch --quiet origin main 2>/dev/null || { ERRV="cannot fetch the starter's main"; evaluate_now; }
         STT="$(git -C "$SR" rev-parse --verify -q 'refs/remotes/origin/main^{commit}' 2>/dev/null)" \
           || { ERRV="cannot fetch the starter's main"; evaluate_now; }
         [ -n "$WTIP" ] || { ERRV="starter worktree $want names no HEAD"; evaluate_now; }
         SH="$(jq -n --arg repo "$SR" --arg t "$STT" --arg s "$WTIP" \
           '{name: "starter", repo: $repo, kind: "candidate", target: $t, source: $s, from: "worktree"}')" ;;
      *) BLK="more than one starter worktree matches $want"; evaluate_now ;;
    esac
  fi
fi

# ---- 5. evaluate -----------------------------------------------------------------------------------

if [ -n "$SH" ]; then HALVES="$(jq -n --argjson p "$PH" --argjson s "$SH" '[$p, $s]')"
else HALVES="$(jq -n --argjson p "$PH" '[$p]')"; fi
evaluate_now
