#!/usr/bin/env bash
# Merge policy of a team run (#452 observe, #453 enforce): evaluates the run's project half and starter
# half against teams.policy.merge, read only from the verified origin/<Trunk>, and records the outcome.
#
# Usage: bash .claude/lib/team-merge-policy.sh <team>
#        bash .claude/lib/team-merge-policy.sh <team> --gate land|integrate|recheck --run <run> [--pr <id>]
#             [--pin project=<src>:<tgt>] [--pin starter=<src>:<tgt>] [--worktree <path>]
#             [--starter-merge <sha> [--starter-base <sha>]]
#        bash .claude/lib/team-merge-policy.sh <team> answer --text "<the Operator's typed line>"
#        bash .claude/lib/team-merge-policy.sh <team> answer --delegated --mandate m-<id> --text "<team> merge-<n> approve|close|hold" --why "<line>"
#        bash .claude/lib/team-merge-policy.sh <team> sent merge-<n>
#        bash .claude/lib/team-merge-policy.sh --policy-mode | --always-ask
#   e.g. bash .claude/lib/team-merge-policy.sh alfa
#
# Run from the main checkout, after the run's `accepted` event and before team-starter-land.sh
# (supervisor-sessions.md → Auto-merge). Prints nothing when the policy is absent or off. Otherwise
# the first line is `MERGE-POLICY: <mode> · proceed|ask|blocked|error[ — <reason>]` (or
# `MERGE-POLICY: error — <reason>` when the policy itself is unreadable or invalid), one
# `ask — <rule>: <paths>` line per rule hit (starter paths prefixed `starter:`), under enforce one
# `decision: none|open — card: merge-<n> (unsent|sent <UTC>)|approved (…)|held (…)|closed (…)` line,
# and the last line `record: .agents/team/merge-policy/<team>-<run>.json` (`record: none — …`).
# --gate (the lander, the integrator, the ADO recheck; always from the main checkout): silent, exit 0,
# unless the trunk's policy, read with origin answering, is enforce — then exactly one line: a pass
# `merge policy: proceed|approved by the Operator (merge-<n>, <UTC>) · project-tree <sha> ·
# starter-tree <sha|->` (exit 0) or `merge policy: refused — <reason>` (exit 1).
# answer, sent: the Supervisor's (TEAM_SESSION_ROLE=Supervisor, no team.json) — `answer` records the
# Operator's line `<team> merge-<n> approve|close|hold` only when it is the newest such line they typed
# in the registered Supervisor transcript; `sent` marks the run's current card as sent.
# The always-ask rule (#639) stops every team merge on the card: the trunk's `always-ask: true`, or a
# personal level of 3 or lower on this machine (personal_settings.py), which also turns an absent, off
# or observe policy into enforce. Such a card needs its answer typed after it was sent, and
# `answer --text merge|hold|close` takes that one word (merge = approve) for the run's last card: only
# when it is the newest line a person typed and no other team's sent card waited at that moment. Until
# the starter half landed, integrate and recheck refuse it (`starter half not landed`).
# answer --delegated (#578): the Supervisor's own answer under the Operator's no-human-needed grant —
# recorded only when the caller is the registered Supervisor session, the grant in force (derived from
# the Operator's message) covers merge-policy for the team's anchored run with exactly that id, the
# Supervisor transcript holds this call standalone after the card was issued, and the card holds no
# gate, settings or guards rule (those land only on the Operator's word); the core re-verifies all of it
# under its lock. Its approval counts only while that grant covers it; the pass line then reads
# `approved by the Supervisor (delegated m-<id>, merge-<n>, <UTC>)`.
# --policy-mode prints off|observe|enforce|error — <reason> from the gate's read (read-only).
# --always-ask prints yes — <personal level n|repo minimum> | no | error — <reason>: does every team
# merge stop on the card? Read from the local refs alone — no network call, no ref moved; exit 0.
#
# Order: usage · policy (off → silent) · clone, team.json, run · the anchor · the run accepted and
# idle · origin's branch and line tips, fetched into the main checkout (no git command ever runs in
# the clone) · the starter half: landing receipt, else the registered worktree, else none · evaluate.
# Exit: plain step 0 after valid usage, whatever the outcome · gate 0 pass, 1 refused · answer 0
# recorded or already recorded, 3 not the Supervisor / no enforce policy, 4 no such current card, 7 no
# matching typed line (delegated: no covering grant, no call, a card held for the Operator) · sent 0,
# 4 not the current card · 2 usage. Fetches only — never a merge, checkout or push. Bash 3.2
# compatible (macOS /bin/bash).
set -uo pipefail

usage() {
  echo "usage: bash .claude/lib/team-merge-policy.sh <team> [--gate … | answer --text … | answer --delegated … | sent merge-<n>]" >&2
  sed -n '5,54p' "$0" | sed 's/^# \{0,1\}//' >&2
  exit 2
}
VERB=plain; TEAM=""; GATE=""; XRUN=""; XPR=""; PINS='{}'; WT_OPT=""; SMERGE=""; SBASE=""; TEXT=""; SCARD=""
DMID=""; DWHY=""
HEX='^[0-9a-f]{4,64}$'
if [ "${1:-}" = --policy-mode ]; then
  [ $# = 1 ] || usage; VERB=mode
elif [ "${1:-}" = --always-ask ]; then
  [ $# = 1 ] || usage; VERB=asks
else
  [ $# -ge 1 ] && [[ "$1" =~ ^[a-z0-9][a-z0-9-]*$ ]] || usage
  TEAM="$1"; shift
  case "${1:-}" in
    "") ;;
    answer)
      if [ $# = 3 ] && [ "$2" = --text ]; then VERB=answer; TEXT="$3"
      elif [ $# = 8 ] && [ "$2" = --delegated ] && [ "$3" = --mandate ] && [ "$5" = --text ] && [ "$7" = --why ] \
          && [[ "$4" =~ ^m-[A-Za-z0-9-]+$ ]]; then
        VERB=answer; DMID="$4"; TEXT="$6"; DWHY="$8"
      else usage; fi ;;
    sent) [ $# = 2 ] && [[ "$2" =~ ^merge-[0-9]+$ ]] || usage; VERB=sent; SCARD="$2" ;;
    --gate)
      VERB=gate
      PINRE='^(project|starter)=([0-9a-f]+):([0-9a-f]+)$'
      while [ $# -gt 0 ]; do
        [ $# -ge 2 ] || usage
        case "$1" in
          --gate) GATE="$2" ;;
          --run) XRUN="$2" ;;
          --pr) XPR="$2" ;;
          --pin) [[ "$2" =~ $PINRE ]] || usage
                 PINS="$(jq -c --arg h "${BASH_REMATCH[1]}" --arg s "${BASH_REMATCH[2]}" --arg t "${BASH_REMATCH[3]}" \
                   '.[$h] = [$s, $t]' <<<"$PINS")" || usage ;;
          --worktree) WT_OPT="$2" ;;
          --starter-merge) [[ "$2" =~ $HEX ]] || usage; SMERGE="$2" ;;
          --starter-base) [[ "$2" =~ $HEX ]] || usage; SBASE="$2" ;;
          *) usage ;;
        esac
        shift 2
      done
      case "$GATE" in land|integrate|recheck) ;; *) usage ;; esac
      [[ "$XRUN" =~ ^[a-z0-9][a-z0-9-]*$ ]] || usage
      [ -z "$XPR" ] || [[ "$XPR" =~ ^[0-9]+$ ]] || usage
      [ -z "$SBASE" ] || [ -n "$SMERGE" ] || usage ;;
    *) usage ;;
  esac
fi
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(git rev-parse --show-toplevel 2>/dev/null)" || usage
CORE="$HERE/team_merge_policy.py"

if [ "$VERB" = mode ]; then
  P="$(python3 -I "$CORE" policy "$root" --gate 2>/dev/null)" || P=""
  # jq prints nothing on empty input: a failed policy read must still answer, and fail closed.
  [ -n "$P" ] || { echo "error — policy step failed"; exit 0; }
  jq -r 'if .state == "off" then "off" elif .state == "on" then .mode
    else "error — \(.reason // "policy step failed")" end' <<<"$P" 2>/dev/null || echo "error — policy step failed"
  exit 0
fi
if [ "$VERB" = asks ]; then
  # A blob missing from a partial clone is an error, never a fetch.
  P="$(GIT_NO_LAZY_FETCH=1 python3 -I "$CORE" policy "$root" --offline 2>/dev/null)" || P=""
  [ -n "$P" ] || { echo "error — policy step failed"; exit 0; }
  jq -r 'if .state == "on" and .mode == "enforce" and .always_ask then "yes — \(.always_ask)"
    elif .state == "on" or .state == "off" then "no"
    else "error — \(.reason // "policy step failed")" end' <<<"$P" 2>/dev/null || echo "error — policy step failed"
  exit 0
fi

# ---- 0. the Supervisor's verbs ---------------------------------------------------------------------

if [ "$VERB" = answer ] || [ "$VERB" = sent ]; then
  [ "${TEAM_SESSION_ROLE:-}" = Supervisor ] && [ ! -f "$root/.agents/team/team.json" ] \
    || { echo "$VERB: the Supervisor's, from the main checkout — nothing recorded"; exit 3; }
fi
if [ "$VERB" = sent ]; then
  arun="$(jq -r '.run // ""' "$root/.agents/team/anchors/$TEAM.json" 2>/dev/null)" || arun=""
  [[ "$arun" =~ ^[a-z0-9][a-z0-9-]*$ ]] || { echo "sent: team $TEAM has no anchored run — nothing recorded"; exit 4; }
  python3 -I "$CORE" sent "$root/.agents/team/merge-policy/$TEAM-$arun.json" "$TEAM" "$SCARD"
  exit $?
fi
# mandate_sh <function> — runs <function> in a subshell with the main checkout's mandate libraries
# sourced (#578).
mandate_sh() {
  ( for f in team-lib.sh team-lead-lib.sh team-evidence.sh team-mandate.sh; do . "$root/.claude/lib/$f" || exit 9; done
    "$@" )
}
delegated_grant_covers() { mandate_covering "$root" merge-policy "$TEAM" "$arun" "$DMID" >/dev/null 2>&1; }
# The uuid of the Supervisor's standalone call reading exactly $DARGS, after the card was issued.
delegated_call_uuid() {
  local floor u i=0
  floor="$(team_run_floor "$RUN" "$ISS")"; [ -n "$floor" ] || return 7
  while :; do
    u="$(team_evidence_tool_call "$TX" "$floor" "$root" "$DARGS" team-merge-policy.sh)"
    [ -z "$u" ] && [ "$i" -lt $(( ${TEAM_DELEGATE_WAIT_SECS:-6} * 5 )) ] || break
    sleep 0.2; i=$((i + 1))
  done
  printf '%s' "$u"
}
if [ -n "$DMID" ]; then
  # The call's own text is the evidence: every value exactly as typed, nothing a shell would rewrite.
  for x in "$TEXT" "$DWHY"; do
    case "$x" in ""|*'"'*|*'$'*|*'`'*|*'\'*|" "*|*" "|*$'\n'*)
      echo "answer: --text and --why of a delegated answer are one line without quotes, \$, backticks, backslashes or padding — nothing recorded" >&2; exit 2 ;;
    esac
  done
  sid="$(jq -r '.session_id // empty' "$root/.agents/team/registry/Supervisor.json" 2>/dev/null)" || sid=""
  [ -n "$sid" ] && [ "${CLAUDE_CODE_SESSION_ID:-}" = "$sid" ] \
    || { echo "answer: the caller is not the registered Supervisor session — nothing recorded"; exit 3; }
fi
ANSJ=null
WORD=""; EXACT=""  # EXACT: what a refusal of one word adds — the full line that names the card
if [ "$VERB" = answer ]; then
  TEXT="$(jq -rn --arg m "$TEXT" '$m | sub("^\\s+"; "") | sub("\\s+$"; "")')"
  ARE="^${TEAM}[[:space:]]+(merge-[0-9]+)[[:space:]]+([A-Za-z]+)$"
  AHOW="$TEAM merge-<n> approve|close|hold, or the one word merge, hold or close for a card that asks for every merge"
  [ -n "$DMID" ] || WORD="$(printf '%s' "$TEXT" | tr '[:upper:]' '[:lower:]')"
  case "$WORD" in
    merge|hold|close)
      # One word names no card: it means the last one of the team's anchored run.
      AOPT="$WORD"; [ "$WORD" != merge ] || AOPT=approve
      arun="$(jq -r '.run // ""' "$root/.agents/team/anchors/$TEAM.json" 2>/dev/null)" || arun=""
      ACARD="$(jq -r '(.cards // [])[-1].id // empty' "$root/.agents/team/merge-policy/$TEAM-$arun.json" 2>/dev/null)" || ACARD=""
      [[ "$ACARD" =~ ^merge-[0-9]+$ ]] \
        || { echo "answer: run ${arun:-none} of team $TEAM has no card — nothing recorded; type exactly: $TEAM merge-<n> $AOPT"; exit 4; }
      TEXT="$TEAM $ACARD $AOPT"; EXACT="; type exactly: $TEXT" ;;
    *)
      WORD=""
      [[ "$TEXT" =~ $ARE ]] || { echo "answer: the reply reads: $AHOW" >&2; exit 2; }
      ACARD="${BASH_REMATCH[1]}"; AOPT="$(printf '%s' "${BASH_REMATCH[2]}" | tr '[:upper:]' '[:lower:]')"
      case "$AOPT" in approve|close|hold) ;; *) echo "answer: the reply reads: $AHOW" >&2; exit 2 ;; esac ;;
  esac
  # The registered Supervisor session's transcript, as the mandate reads it (never the caller's env).
  # The core reads its rows with mandate_read under the per-team lock and picks the governing line.
  TX="$( for f in team-lib.sh team-lead-lib.sh team-evidence.sh team-mandate.sh; do . "$HERE/$f" || exit 9; done
         mandate_transcript "$root" 2>/dev/null )" \
    || { echo "answer: no registered Supervisor transcript — nothing recorded; type exactly: $TEXT"; exit 7; }
  ANSJ="$(jq -n --arg c "$ACARD" --arg o "$AOPT" --arg t "$TEXT" --arg x "$TX" --arg w "$WORD" \
    '{card: $c, option: $o, text: $t, transcript: $x} + (if $w == "" then {} else {word: $w} end)')"
  if [ -n "$DMID" ]; then
    # The grant in force, derived from the Operator's message now, names merge-policy for the team's
    # anchored run with exactly this id; the core checks it again under its lock.
    arun="$(jq -r '.run // ""' "$root/.agents/team/anchors/$TEAM.json" 2>/dev/null)" || arun=""
    mandate_sh delegated_grant_covers \
      || { echo "answer: no no-human-needed grant in force covers merge-policy for $TEAM run ${arun:-none} ($DMID) — nothing recorded"; exit 7; }
    ANSJ="$(jq -c --arg m "$DMID" --arg w "$DWHY" '. + {delegated: {mandate: $m, uuid: "", why: $w}}' <<<"$ANSJ")"
  fi
fi

# ---- 1. the policy, from the verified trunk (a gate and an answer need origin to answer) -----------

PG=""; [ "$VERB" = plain ] || PG=--gate
P="$(python3 -I "$CORE" policy "$root" $PG 2>/dev/null)" || P=""
state="$(jq -r '.state // empty' <<<"$P" 2>/dev/null)" || state=""
[ -n "$state" ] || { P='{"state": "error", "reason": "policy step failed"}'; state=error; }
pmode="$(jq -r '.mode // ""' <<<"$P" 2>/dev/null)" || pmode=""
case "$VERB" in
  plain) [ "$state" != off ] || exit 0 ;;
  gate)
    [ "$state" != off ] || exit 0
    if [ "$state" = error ]; then
      case "$pmode" in observe|off) exit 0 ;; esac
      echo "merge policy: refused — error — $(jq -r '.reason // "policy step failed"' <<<"$P")"; exit 1
    fi
    [ "$pmode" = enforce ] || exit 0 ;;
  answer)
    [ "$state" = on ] && [ "$pmode" = enforce ] \
      || { echo "answer: no enforce merge policy on the trunk ($(jq -r '.reason // .mode // "off"' <<<"$P")) — nothing recorded$EXACT"; exit 3; } ;;
esac

# bail <what> — a failure after the policy was read: the plain step reports it (exit 0), a gate refuses.
bail() {
  case "$VERB" in
    gate) echo "merge policy: refused — error — $1"; exit 1 ;;
    answer) echo "answer: $1 — nothing recorded$EXACT"; exit 4 ;;
    *) echo "MERGE-POLICY: error — $1"; exit 0 ;;
  esac
}
W="$(mktemp -d "${TMPDIR:-/tmp}/merge-policy.XXXXXX")" || bail "no temp dir"
trap 'rm -rf "$W"' EXIT

REC="-"; ERRV=""; BLK=""; STARTER_NONE=false; HALVES='[]'; TICKET=""; RUN=""; MODE=""; PR=""; AMODE=""
WT_CANON=""; SORIGIN=""
# evaluate_now → hands what is known to the core, which prints the outcome; never returns.
evaluate_now() {
  local rc
  jq -n --arg root "$root" --arg team "$TEAM" --arg run "$RUN" --arg ticket "$TICKET" --arg mode "$MODE" \
    --argjson policy "$P" --arg blocked "$BLK" --arg error "$ERRV" --argjson sn "$STARTER_NONE" \
    --argjson halves "$HALVES" --arg gate "$GATE" --arg xrun "$XRUN" --arg xpr "$XPR" --argjson pins "$PINS" \
    --arg pr "$PR" --arg amode "$AMODE" --arg sm "$SMERGE" --arg sb "$SBASE" --arg wt "$WT_CANON" \
    --arg so "$SORIGIN" --argjson answer "$ANSJ" \
    '{root: $root, team: $team, run: $run, ticket: $ticket, run_mode: $mode, policy: $policy,
      blocked: (if $blocked == "" then null else $blocked end),
      error: (if $error == "" then null else $error end), starter_none: $sn, halves: $halves,
      gate: (if $gate == "" then null else $gate end), expect_run: $xrun, expect_pr: $xpr, pins: $pins,
      pr: $pr, anchor_mode: $amode, starter_merge: $sm, starter_base: $sb, worktree: $wt,
      starter_origin: $so, answer: $answer}' \
    > "$W/in.json" || bail "cannot write the evaluator input"
  python3 -I "$CORE" evaluate "$W/in.json" "$REC"; rc=$?
  case "$VERB" in
    gate) [ "$rc" = 0 ] || [ "$rc" = 1 ] || { echo "merge policy: refused — error — evaluator exit $rc"; exit 1; } ;;
    plain) rc=0 ;;
  esac
  exit "$rc"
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

# ---- 2b. the anchor: the main checkout's trusted copy of ticket, branch, line, run and launch mode --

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
  AMODE="$(jq -r '.mode // ""' "$AF" 2>/dev/null)" || AMODE=""
  arun="$(jq -r '.run // ""' "$AF" 2>/dev/null)"
  # The record follows the anchor's run, never the clone's: a stale clone cannot overwrite another run.
  if [[ "$arun" =~ ^[a-z0-9][a-z0-9-]*$ ]]; then
    RUN="$arun"; REC="$root/.agents/team/merge-policy/$TEAM-$arun.json"
  fi
fi
# An answer re-evaluates with the inputs of the gate that issued its card (a hand-resolved merge, a
# renamed worktree): the plain candidate of such a run would not be the revision the card names.
if [ "$VERB" = answer ] && [ -f "$REC" ]; then
  rcv="$(jq -c --arg c "$ACARD" '[(.cards // [])[] | select(.id == $c) | .recovery // {}] | last // {}' "$REC" 2>/dev/null)" \
    || rcv='{}'
  SMERGE="$(jq -r '.starter_merge // ""' <<<"$rcv")"; SBASE="$(jq -r '.starter_base // ""' <<<"$rcv")"
  WT_OPT="$(jq -r '.worktree // ""' <<<"$rcv")"
fi
[ "$state" != error ] || evaluate_now
[ -z "$BLK" ] || evaluate_now
if [ -n "$DMID" ]; then
  # The card named, as the record issued it: a gate, settings or guards card stays the Operator's
  # (TeamLead decision R1-1, 2026-12-10); the call itself, standalone, after the card was issued.
  ISS="$(jq -r --arg c "$ACARD" '[(.cards // [])[] | select(.id == $c)] | last | .issued_at // empty' "$REC" 2>/dev/null)" || ISS=""
  [ -n "$ISS" ] || { echo "answer: $ACARD is no current card of run $RUN — nothing recorded"; exit 4; }
  HELD="$(jq -r --arg c "$ACARD" '[(.cards // [])[] | select(.id == $c)] | last
    | [(.obligations // [])[] | split("@")[0] | select(. == "gate" or . == "settings" or . == "guards")] | unique | join(", ")' "$REC" 2>/dev/null)" || HELD=""
  [ -z "$HELD" ] || { echo "answer: $ACARD holds $HELD — such a card lands only on the Operator's word; send it and record not-done — nothing recorded"; exit 7; }
  DARGS="$TEAM answer --delegated --mandate $DMID --text \"$TEXT\" --why \""
  DUUID="$(mandate_sh delegated_call_uuid)" || DUUID=""
  [ -n "$DUUID" ] || { echo "answer: the Supervisor session's transcript holds no standalone call that reads exactly: bash .claude/lib/team-merge-policy.sh $DARGS<line>\" — run it from the main checkout as one command — nothing recorded"; exit 7; }
  ANSJ="$(jq -c --arg u "$DUUID" '.delegated.uuid = $u' <<<"$ANSJ")"
fi

# ---- 3. the run is accepted and idle; the project half from origin --------------------------------

rr="$(team_run_ready "$TEAM" "$CLONE" "$RUN" "$MODE" 2>&1 >/dev/null)" \
  || { BLK="$(printf '%s\n' "$rr" | head -n 1 | sed 's/^error: //')"; [ -n "$BLK" ] || BLK="run not ready"; evaluate_now; }
LAST="$(team_mode_last_role "$MODE" "$CLONE")"
RREF="$TD/runs/$(team_ie_run_ref "$TD" "$RUN")"
arec="$(ls -1 "$RREF/$LAST-"*.json.accepted 2>/dev/null | tail -n 1)" || arec=""
PW=""
[ -z "$arec" ] || PW="$(jq -r '.output_rev // ""' "${arec%.accepted}" 2>/dev/null || true)"
[ -n "$PW" ] || { BLK="no accepted $LAST revision in run $RUN"; evaluate_now; }
# The PR is the accepted qa (cli: cli) record's, as the integrator reads it — by explicit path.
if [ "$MODE" = cli ]; then prole=cli; else prole=qa; fi
prm="$(ls -1 "$RREF/$prole-"*.json.accepted 2>/dev/null | tail -n 1)" || prm=""
[ -z "$prm" ] || PR="$(jq -r '.pr_id // "" | tostring' "${prm%.accepted}" 2>/dev/null || true)"
[ "$PR" != null ] || PR=""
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
  # starter_origin → the starter's origin/main, fetched into the starter checkout.
  starter_origin() {
    git -C "$SR" fetch --quiet origin main 2>/dev/null || { ERRV="cannot fetch the starter's main"; evaluate_now; }
    SORIGIN="$(git -C "$SR" rev-parse --verify -q 'refs/remotes/origin/main^{commit}' 2>/dev/null)" \
      || { ERRV="cannot fetch the starter's main"; evaluate_now; }
  }
  if [ -z "$SMERGE" ] && [ -f "$RCPT" ]; then
    SH="$(jq -c --arg repo "$SR" 'select(type == "object" and (.tip | type) == "string" and .tip != "")
      | {name: "starter", repo: $repo, kind: "landed", M: (.M // ""), base: (.base // ""), source: .tip,
         from: "receipt"}' "$RCPT" 2>/dev/null)" || SH=""
    [ -n "$SH" ] || { ERRV="starter receipt unreadable"; evaluate_now; }
    # A hand recovery an approved card names may have replaced the receipt's merge on origin.
    if [ "$pmode" = enforce ] && [ "$REC" != - ] \
        && jq -e '[(.cards // [])[] | .recovery.starter_merge // empty] | length > 0' "$REC" >/dev/null 2>&1; then
      starter_origin
    fi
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
    if [ -n "$WT_OPT" ]; then
      # The lander's --worktree: the registered worktree at that canonical path, whatever its name.
      [ -d "$WT_OPT" ] || { BLK="--worktree $WT_OPT is not a directory"; evaluate_now; }
      WT_CANON="$(cd "$WT_OPT" && pwd -P)"
      want="$WT_CANON"
      hits="$(printf '%s\n' "$REG" | awk -F'\t' -v w="$want" '$1 == w')"
      [ -n "$hits" ] || { BLK="--worktree $WT_OPT is not a registered worktree of $SR"; evaluate_now; }
    else
      want="$(basename "$SR")-$TEAM-$TICKET"
      hits="$(printf '%s\n' "$REG" | awk -F'\t' -v t="$want" '{ n = split($1, a, "/") } a[n] == t')"
    fi
    WTIP=""
    case "$(printf '%s' "$hits" | grep -c . || true)" in
      0) [ -n "$SMERGE" ] || STARTER_NONE=true ;;
      1) WTIP="$(printf '%s' "$hits" | cut -f3)"
         [ -n "$WTIP" ] || { ERRV="starter worktree $want names no HEAD"; evaluate_now; } ;;
      *) BLK="more than one starter worktree matches $want"; evaluate_now ;;
    esac
    if [ -n "$SMERGE" ]; then
      # A hand-resolved or reconciled merge: published content is M against its base.
      starter_origin
      # A short sha (as `git log --oneline` shows it) names the same commit as the full one.
      full="$(git -C "$SR" rev-parse --verify -q "$SMERGE^{commit}" 2>/dev/null)" && SMERGE="$full"
      if [ -n "$SBASE" ]; then
        full="$(git -C "$SR" rev-parse --verify -q "$SBASE^{commit}" 2>/dev/null)" && SBASE="$full"
      fi
      SH="$(jq -n --arg repo "$SR" --arg m "$SMERGE" --arg b "$SBASE" --arg s "$WTIP" \
        '{name: "starter", repo: $repo, kind: "landed", M: $m, merge_base: $b, source: $s, from: "merge"}')"
    elif [ -n "$WTIP" ]; then
      starter_origin
      SH="$(jq -n --arg repo "$SR" --arg t "$SORIGIN" --arg s "$WTIP" \
        '{name: "starter", repo: $repo, kind: "candidate", target: $t, source: $s, from: "worktree"}')"
    fi
  fi
fi

# ---- 5. evaluate -----------------------------------------------------------------------------------

if [ -n "$SH" ]; then HALVES="$(jq -n --argjson p "$PH" --argjson s "$SH" '[$p, $s]')"
else HALVES="$(jq -n --argjson p "$PH" '[$p]')"; fi
evaluate_now
