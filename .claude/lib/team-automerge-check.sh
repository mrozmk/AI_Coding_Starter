#!/usr/bin/env bash
# Auto-merge gate for Supervisor: release freeze, QA ready, merge-check VERDICT ok.
#
# Usage: bash .claude/lib/team-automerge-check.sh <team>                   (full gate, builds)
#        bash .claude/lib/team-automerge-check.sh <team> --recheck <PR id>  (cheap, before 5a)
#   e.g. bash .claude/lib/team-automerge-check.sh alfa && /pr-merge 8571 --auto alfa
#   Full: exit 0 `AUTOMERGE: yes — PR <id> source=<s> target=<t>`, 1 `AUTOMERGE: no — <reason>`.
#   Recheck: exit 0 `RECHECK: ok`, 1 `RECHECK: no — <freeze|moved tip|pr mismatch|no gate|merge policy …>`.
#   Full on `stale merge`: one restart through TEAM_AUTOMERGE_RESTART (a project script taking the
#   PR id), then the merge check again; no restart verb for the PR provider → `no — stale merge,
#   restart not available for <provider>` with the manual step.
#   Full refuses `settings: …` / `settings (starter): …` on a .claude/**/*settings*.json change past
#   allow-offline in the project pair or the unlanded starter pair (worktree tip vs origin/main); a refusal drops the run's stored result.
#   Every full gate records its attempt (running, then yes or no with the reason, and the revisions of
#   both halves) in watch/automerge/<team>.attempt.json; a run that needs the Operator's word
#   (always-ask) passes --recheck only while its newest attempt is `yes`.
# Run from the main checkout. Never merges — /pr-merge <id> --auto <team> does, after --recheck.
set -euo pipefail

usage() { sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
[ $# = 1 ] || { [ $# = 3 ] && [ "$2" = --recheck ] && [[ "$3" =~ ^[0-9]+$ ]]; } || usage
TEAM="$1"
LIB="$(cd "$(dirname "$0")" && pwd)"
. "$LIB/team-lib.sh"
. "$LIB/team-modes.sh"
. "$LIB/team-integrate-lib.sh"
team_check_name "$TEAM" || exit 2
root="$(git rev-parse --show-toplevel)"
team_profile_load "$root"
CLONE="$(team_clone_dir "$TEAM" "$root")"
TD="$CLONE/.agents/team"
FREEZE="$root/.agents/team/release-freeze"
STORE="$root/.agents/team/watch/automerge/$TEAM.json"
ATTEMPT="$root/.agents/team/watch/automerge/$TEAM.attempt.json"
# Test seam (as TEAM_WATCH_SENDER): the merge check builds for minutes.
MERGE_CHECK="${TEAM_AUTOMERGE_MERGE_CHECK:-$root/.claude/lib/team-merge-check.sh}"
# No provider ships a restart verb yet (team-pr.sh has none): a project wires its own script here.
RESTART="${TEAM_AUTOMERGE_RESTART:-}"
RECALC_TRIES="${TEAM_AUTOMERGE_RECALC_TRIES:-12}"
RECALC_SLEEP="${TEAM_AUTOMERGE_RECALC_SLEEP:-10}"

RUN="" A_ID="" A_PR="" A_SRC="" A_TGT="" A_TREE="" S_FROM="" S_SRC="" S_TGT="" S_TREE="" S_MOVED=false
# attempt <running|yes|no> [reason] — this gate's record. A newer gate (another id in the file) owns
# it from its `running` on; read, compare and rename happen under one lock.
attempt() {
  [ -n "$A_ID" ] && [ -n "$RUN" ] || return 0
  python3 -I -c 'import fcntl, json, os, sys
path, aid, run, state, reason, pr, src, tgt, tree, sfrom, ssrc, stgt, stree, moved, at = sys.argv[1:]
os.makedirs(os.path.dirname(path), exist_ok=True)
with open(path[:-len(".json")] + ".lock", "a") as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    if state != "running":
        try:
            with open(path, encoding="utf-8") as fh:
                if json.load(fh).get("id") != aid:
                    sys.exit(0)
        except (OSError, ValueError, AttributeError):
            pass
    starter = {"from": sfrom, "source": ssrc or None, "target": stgt or None, "tree": stree or None,
               "moved": moved == "true"} if sfrom else None
    tmp = "%s.tmp.%d" % (path, os.getpid())
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump({"id": aid, "run": run, "state": state, "reason": reason or None,
                   "pr_id": int(pr) if pr else None, "source": src or None, "target": tgt or None,
                   "tree": tree or None, "starter": starter, "at": at}, fh, ensure_ascii=False)
        fh.write("\n")
    os.replace(tmp, path)' "$ATTEMPT" "$A_ID" "$RUN" "$1" "${2:-}" "$A_PR" "$A_SRC" "$A_TGT" "$A_TREE" \
    "$S_FROM" "$S_SRC" "$S_TGT" "$S_TREE" "$S_MOVED" "$(team_utc)"
}
no() {
  attempt no "$*" || echo "warning: cannot write $ATTEMPT" >&2
  echo "AUTOMERGE: no — $*"; exit 1
}
[ -f "$TD/team.json" ] || no "no team clone at $CLONE"
RUN="$(cat "$TD/run" 2>/dev/null || true)"

freeze_reason() {
  [ -f "$FREEZE" ] || return 1
  jq -r '"release freeze \(.release // "?") (\(.by // "?"), \(.at // "?"))"' "$FREEZE" \
    2>/dev/null || echo "release freeze (unreadable $FREEZE)"
}

recheck() {
  local pr="$1" out src tgt branch line r g gl
  if r="$(freeze_reason)"; then echo "RECHECK: no — freeze: $r"; exit 1; fi
  [ -f "$STORE" ] && [ "$(jq -r .run "$STORE")" = "$RUN" ] \
    || { echo "RECHECK: no — no gate result for run ${RUN:-none}"; exit 1; }
  [ "$(jq -r .pr_id "$STORE")" = "$pr" ] \
    || { echo "RECHECK: no — pr mismatch (gate passed PR $(jq -r .pr_id "$STORE"))"; exit 1; }
  branch="$(jq -r .branch "$TD/team.json")"; line="$(jq -r .line "$TD/team.json")"
  # The live remote tips, as team-merge-check.sh tips(): ADO's lastMerge* commits can lag.
  out="$(git -C "$CLONE" ls-remote origin "refs/heads/$branch" "refs/heads/$line")" \
    || { echo "RECHECK: no — moved tip (cannot read origin)"; exit 1; }
  src="$(awk -v r="refs/heads/$branch" '$2 == r {print $1}' <<<"$out")"
  tgt="$(awk -v r="refs/heads/$line" '$2 == r {print $1}' <<<"$out")"
  [ "$src" = "$(jq -r .source "$STORE")" ] && [ "$tgt" = "$(jq -r .target "$STORE")" ] \
    || { echo "RECHECK: no — moved tip (source ${src:-absent}, target ${tgt:-absent})"; exit 1; }
  # Before the policy gate too: its pass marks the card as cleared, and a later hold would be refused.
  attempt_green
  # The merge policy gate (#453) right before the completion; silent unless the policy is enforce.
  g=0; gl="$(cd "$root" && bash "$LIB/team-merge-policy.sh" "$TEAM" --gate recheck --run "$RUN" --pr "$pr" --pin "project=$src:$tgt" 2>&1)" || g=$?
  [ "$g" = 0 ] || { echo "RECHECK: no — ${gl:-merge policy: refused}"; exit 1; }
  attempt_green
  echo "RECHECK: ok"
}

# attempt_green — exits `no` when the run's record asks for the Operator's word (always-ask) and its
# newest gate attempt is not green. They answered a card that says whether the checks passed; STORE
# alone does not tell, a later gate with a failed build leaves it in place. A record left by a stricter
# level than today's does not count: an off or observe policy never rewrites it.
attempt_green() {
  local r
  [ "$(cd "$root" && bash "$LIB/team-merge-policy.sh" --always-ask 2>/dev/null)" != no ] || return 0
  jq -e 'any(.obligations[]?; startswith("always-ask@"))' \
    "$root/.agents/team/merge-policy/$TEAM-$RUN.json" >/dev/null 2>&1 || return 0
  r="$(jq -r --arg r "$RUN" 'if .run != $r then "no attempt of this run" elif .state == "yes" then "yes"
    else .reason // .state // "unreadable" end' "$ATTEMPT" 2>/dev/null)" || r=""
  [ "$r" = yes ] || { echo "RECHECK: no — newest gate attempt is not green (${r:-no attempt of this run})"; exit 1; }
}

qa_ready() {  # → the PR id of the accepted QA (or cli) record; exits `no` otherwise
  local mode rec rep
  mode="$(team_mode "$TD/team.json")" || no "cannot read the mode of $TD/team.json"
  if [ "$mode" = cli ]; then
    rec="$(cd "$CLONE" && team_accepted_record "$(team_run_ref "$TD" "$RUN")" cli)"
    [ -n "$rec" ] && [ "$(jq -r .verdict "$rec")" = done ] || no "no accepted cli record done"
  else
    rec="$(cd "$CLONE" && team_accepted_record "$(team_run_ref "$TD" "$RUN")" qa)"
    [ -n "$rec" ] && [ "$(jq -r .verdict "$rec")" = done ] || no "no accepted qa record done"
    rep="$TD/runs/$(team_run_ref "$TD" "$RUN")/qa-report-$(jq -r .attempt "$rec").md"
    [ -f "$rep" ] || no "qa report $(basename "$rep") missing"
    grep -Eqx 'Verdict: (ready|ready-with-warnings)' "$rep" \
      || no "QA $(grep -m1 '^Verdict: ' "$rep" || echo 'Verdict missing')"
    # Tests are not re-counted: team-validate.sh enforced failed <= baseline at acceptance.
    grep -Eq '^Gate final-build: passed( |$)' "$rep" \
      || no "QA $(grep -m1 '^Gate final-build: ' "$rep" || echo 'Gate final-build missing')"
  fi
  jq -r '.pr_id // empty' "$rec"
}

rc=0 out="" restarted=""
merge_check() { rc=0; out="$(cd "$root" && bash "$MERGE_CHECK" "$TEAM" 2>&1)" || rc=$?; }

restart_merge() {  # one PATCH per gate run; ADO may show the old merge for a while after it
  local i r
  [ -n "$RESTART" ] && [ -f "$RESTART" ] \
    || no "stale merge, restart not available for $TEAM_PR_PROVIDER — restart the merge on PR $1, then rerun"
  r="$(bash "$RESTART" "$1" 2>&1)" \
    || no "merge-check: stale merge, restart merge refused: $(tail -n 1 <<<"$r")"
  for ((i = 0; i < RECALC_TRIES; i++)); do
    sleep "$RECALC_SLEEP"
    merge_check
    [ "$rc" = 3 ] && grep -Eq '^stale merge|not recalculated yet' <<<"$out" || return 0
  done
  restarted=" (after one restart merge)"
}

# starter_pair → the run's starter half as it is now: SR and S_FROM (worktree | receipt | empty) with
# S_SRC, S_TGT and S_TREE; SK=failed and STX when it cannot be read. The worktree is chosen as
# team-starter-land.sh does by default (basename <starter>-<team>-<ticket>).
starter_pair() {
  local sr reg rrc=0 l p="" h="" recs="" name hits n head stgt
  local rcpt="$root/.agents/team/overlap/$TEAM-$RUN.starter.json"
  SK=none STX="" SR="" S_FROM="" S_SRC="" S_TGT="" S_TREE=""
  sr="$(jq -r '.teams.starter_root // empty' "$root/.claude/project-profile.json" 2>/dev/null)" || true
  [ -n "$sr" ] || return 0
  case "$sr" in /*) ;; *) sr="$root/$sr" ;; esac
  if [ -e "$rcpt" ]; then
    S_FROM=receipt
    S_SRC="$(jq -r '.tip // empty' "$rcpt" 2>/dev/null)" || S_SRC=""
    l="$(jq -r '.M // .tip // empty' "$rcpt" 2>/dev/null)" || l=""
    [ -z "$l" ] || S_TREE="$(git -C "$sr" rev-parse --verify -q "$l^{tree}" 2>/dev/null)" || S_TREE=""
    return 0
  fi
  [ -d "$sr" ] || { SK=failed STX="settings check failed (no starter checkout at $sr)"; return 0; }
  sr="$(cd "$sr" && pwd -P)"
  reg="$(git -C "$sr" worktree list --porcelain -z | tr '\0' '\n')" || rrc=$?
  [ "$rrc" = 0 ] || { SK=failed STX="settings check failed (worktree registry unreadable)"; return 0; }
  # Records end on an empty field; the last one may not (as reg_records in team-starter-land.sh).
  while IFS= read -r l; do
    case "$l" in
      "worktree "*) p="${l#worktree }" ;;
      "HEAD "*)     h="${l#HEAD }" ;;
      "")           [ -z "$p" ] || recs="$recs$(basename "$p")"$'\t'"$h"$'\n'; p=""; h="" ;;
    esac
  done <<<"$reg"
  [ -z "$p" ] || recs="$recs$(basename "$p")"$'\t'"$h"$'\n'
  name="$(basename "$sr")-$TEAM-$(jq -r '.ticket // ""' "$TD/team.json")"
  hits="$(printf '%s' "$recs" | awk -F'\t' -v t="$name" '$1 == t')"
  n="$(printf '%s' "$hits" | grep -c . || true)"
  case "$n" in
    0) return 0 ;;
    1) ;;
    *) SK=failed STX="settings check failed (more than one starter worktree matches $name)"; return 0 ;;
  esac
  head="$(printf '%s' "$hits" | cut -f2)"
  [ -n "$head" ] || { SK=failed STX="settings check failed (starter worktree $name names no HEAD)"; return 0; }
  stgt="$(git -C "$sr" rev-parse --verify -q refs/remotes/origin/main)" || stgt=""
  [ -n "$stgt" ] || { SK=failed STX="settings check failed (starter origin/main unreadable)"; return 0; }
  SR="$sr" S_FROM=worktree S_SRC="$head" S_TGT="$stgt"
}

# starter_half → SK (none | pass | refuse | failed) and STX: the settings verdict of the run's
# unlanded starter half (#475) — its worktree tip against the starter's origin/main; no worktree, a
# landed half (receipt) or no starter_root → none.
starter_half() {
  starter_pair
  [ "$S_FROM" = worktree ] || return 0
  team_settings_verdict "$SR" "$root" "$S_TGT" "$S_SRC"; SK="$TSV_KIND"; STX="$TSV_TEXT"
}

full() {
  local r pr v ef src tgt pk pt msg half0
  A_ID="$(team_utc)-$$-$RANDOM$RANDOM"
  attempt running || { A_ID=""; no "cannot write the attempt record $ATTEMPT"; }
  if r="$(freeze_reason)"; then no "$r"; fi
  pr="$(qa_ready)" || { echo "$pr"; exit 1; }
  [[ "$pr" =~ ^[0-9]+$ ]] || no "the accepted record has no PR id"
  A_PR="$pr"
  starter_pair; half0="$S_FROM $S_SRC $S_TGT"
  S_FROM=""  # a refusal before the half is judged names none
  merge_check
  if [ "$rc" = 3 ] && grep -q '^stale merge' <<<"$out"; then restart_merge "$pr"; fi
  if [ "$rc" != 0 ]; then
    # The overlap check's informational lines (#394) never name the reason; its refusal does.
    ef="$(grep -v -e '^overlap: ' -e '^not visible:' -e '^sources:' -e '^list: ' -e '^unresolved: ' \
      -e '^\(file\|symbol\|contract\)\( test\)\{0,1\}: ' <<<"$out" || true)"
    v="$(grep -m1 '^VERDICT:' <<<"$out" || grep -m1 '^overlap: .* refused' <<<"$out" \
      || grep -m1 -i 'error\|refus\|void\|stale\|not ' <<<"$ef" || tail -n 1 <<<"$ef")"
    no "merge-check: $v$restarted"
  fi
  src="$(sed -n 's/^validated source=\([^ ]*\) target=.*/\1/p' <<<"$out" | tail -n 1)"
  tgt="$(sed -n 's/^validated source=[^ ]* target=\([^ ]*\)$/\1/p' <<<"$out" | tail -n 1)"
  [ -n "$src" ] && [ -n "$tgt" ] || no "merge-check printed no validated source/target"
  A_SRC="$src" A_TGT="$tgt"
  A_TREE="$(sed -n 's/^tested tree=\([0-9a-f]\{1,\}\)$/\1/p' <<<"$out" | tail -n 1)"
  team_settings_verdict "$CLONE" "$root" "$tgt" "$src"; pk="$TSV_KIND"; pt="$TSV_TEXT"
  starter_half
  [ "$half0" = "$S_FROM $S_SRC $S_TGT" ] || S_MOVED=true
  msg=""
  [ "$pk" = pass ] || msg="settings: $pt"
  case "$SK" in refuse|failed) msg="${msg:+$msg · }settings (starter): $STX" ;; esac
  if [ -n "$msg" ]; then
    # As the merge check's overlap refusal: an earlier green result of this run must not survive.
    [ "$(jq -r '.run // ""' "$STORE" 2>/dev/null)" != "$RUN" ] || rm -f "$STORE"
    no "$msg"
  fi
  mkdir -p "$(dirname "$STORE")"
  jq -n --argjson pr "$pr" --arg s "$src" --arg t "$tgt" --arg run "$RUN" --arg at "$(team_utc)" \
    '{pr_id: $pr, source: $s, target: $t, run: $run, at: $at}' > "$STORE.tmp.$$"
  mv "$STORE.tmp.$$" "$STORE"
  attempt yes || echo "warning: cannot write $ATTEMPT" >&2
  echo "AUTOMERGE: yes — PR $pr source=$src target=$tgt"
  [ -z "$pt" ] || echo "$pt"
  [ "$SK" != pass ] || [ -z "$STX" ] || echo "settings (starter): $STX"
}

if [ $# = 3 ]; then recheck "$3"; else full; fi
