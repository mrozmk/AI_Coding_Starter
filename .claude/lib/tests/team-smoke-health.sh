#!/usr/bin/env bash
# Stage health (team-run-health.sh): a Herdr stage stopped on a transient API error is resumed by the
# runner itself (under the send lock, at most twice per attempt, after its back-off); a third error,
# a usage limit or an undeliverable resume is escalated to the TeamLead (attention line, state file,
# ring, Supervisor event); a stall wakes the lead every interval and reaches the Supervisor once; the
# lead's health verdicts (continue, relaunch, close) are carried out or acked as stale; tmux and a
# blocked stage are observe-only; `pending` lists an open episode.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/team-smoke-lib.sh"
smoke_init

smoke_team AB-1590 feature/AB-1590-x
RUN_ID=alfa-20261213-100000; RD="$TD/runs/$RUN_ID"
REG="$(cd "$MAIN" && pwd -P)/.agents/team/registry"; OB="$HOME/.agent-comms/outbox"
SUP="$MAIN/.agents/team/inbox/Supervisor/new"
CREAL="$(cd "$CLONE" && pwd -P)"
LINE='[team-run] continue — resume the work where it stopped.'
export WORK TD REG

# The lead fixture (as team-smoke-dialog.sh case (4)); its guard hooks are committed in the clone so
# a relaunch case never refuses for a dirty tree (team-smoke-21.sh does the same).
unset TEAM_SMOKE_NO_LEAD
mkdir -p "$CLONE/.claude/hooks" "$MAIN/.claude/team/sessions"
cp "$SRC/.claude/team/sessions/TeamLead.settings.json" "$MAIN/.claude/team/sessions/"
cp "$SRC/.claude/hooks/guard-teamlead-write.sh" "$SRC/.claude/hooks/guard-teamlead-bash.sh" "$CLONE/.claude/hooks/"
git -C "$CLONE" add -A && git -C "$CLONE" commit --quiet -m "fixture guard" || true
BASE="$(git -C "$CLONE" rev-parse HEAD)"
printf '## Ticket\nExport.\n\n## Not ordered\nnone stated\n\n## In-flight work\n- none\n' > "$WORK/brief.md"
run "$MAIN" bash .claude/lib/team-brief.sh write alfa "$WORK/brief.md"; expect 0 "" "fixture brief"

# has-session from files: $WORK/alive lists live tmux addresses; a killed session is dead.
cat > "$WORK/hs.sh" <<'HS'
s="${3#=}"; s="${s#smk-}"
! grep -q -- "kill-session -t =smk-$s\$" "$STUB_LOG" || exit 1
grep -qx -- "$s" "$WORK/alive" 2>/dev/null && exit 0
exit 1
HS
export STUB_ON_HAS_SESSION=". '$WORK/hs.sh'"
# The fixture clock: a realistic epoch, +30 s a call; past $CANCEL_AT the runner is stopped. $WORK/at
# holds timed events, one line each, in time order: "<epoch> status|msg|attention <value>" — the
# Herdr status, its message (printf %b) or an appended attention line, once the clock reaches it.
T0=1765620000
utc() { date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ; }
export TEAM_NOW_CMD='n=$(cat "$WORK/clock"); echo $((n + 30)) > "$WORK/clock"
  [ -z "${CANCEL_AT:-}" ] || [ "$n" -lt "$CANCEL_AT" ] || touch "$TD/cancel"
  if [ -s "$WORK/at" ] && read -r fa fk fv < "$WORK/at" && [ "$n" -ge "$fa" ]; then
    sed 1d "$WORK/at" > "$WORK/at.n"; mv "$WORK/at.n" "$WORK/at"
    case "$fk" in status) echo "$fv" > "$WORK/hc.status" ;; msg) printf "%b" "$fv" > "$WORK/hc.msg" ;;
      attention) echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) $fv" >> "$TD/runs/$(cat "$TD/run")/attention" ;; esac
  fi
  echo "$n"'
# The Herdr status message comes from $WORK/hc.msg (it may change mid-run), through a wrapper.
mv "$WORK/bin/hc" "$WORK/bin/hc-stub"
printf '%s\n' '#!/usr/bin/env bash' '[ ! -f "$WORK/hc.msg" ] || export STUB_HC_MSG="$(cat "$WORK/hc.msg")"' \
  'exec "$WORK/bin/hc-stub" "$@"' > "$WORK/bin/hc"
chmod +x "$WORK/bin/hc"
# Every typed line (not /exit) logs the clock and the send lock's owner, then sets the next state.
export STUB_HC_ON_SEND='case "${3:-}" in /exit) ;; *)
  echo "$(cat "$WORK/clock") $(cat "$TD/send-planner.lock/owner" 2>/dev/null || echo no-lock)" >> "$WORK/sends"
  echo "${STUB_HC_AFTER_SEND:-working}" > "$WORK/hc.status"
  [ "${STUB_HC_SEND_RC:-0}" = 0 ] || exit "$STUB_HC_SEND_RC" ;; esac'

record() {  # record <address> <backend> [handle] — the driver's record of a started session
  mkdir -p "$REG"
  jq -n --arg a "$1" --arg b "$2" --arg h "${3:-}" '{address: $a, kind: "team", backend: $b, name: ("smk-" + $a),
    cli: "claude", session_id: ("sid-" + $a)} + (if $h != "" then {handle: $h} else {} end)' > "$REG/$1.json"
}
reset() {  # reset — a fresh run state between runner invocations; no case inherits another's
  rm -rf "$TD/lock" "$TD/cancel" "$TD/acked" "$TD/runs" "$TD/session.json" "$TD/teamlead.json" \
    "$TD/verdict-acked" "$TD"/send-*.lock "$TD/send-lead.log" "$TD/send-planner.log" "$TD/lead-dead" \
    "$REG/state" "$WORK/hc.gone" "$WORK/sends" "$WORK/hc.status" "$WORK/hc.msg" "$WORK/at" "$WORK/bells" \
    "$MAIN/.agents/team/inbox" "$OB"
  rm -f "$REG"/alfa-*.json
  : > "$STUB_LOG"; echo "$T0" > "$WORK/clock"; echo alfa-lead > "$WORK/alive"
  unset CANCEL_AT STUB_HC_AFTER_SEND STUB_HC_SEND_RC STUB_HC_GET_RC_HANDLE
  export TEAM_SEND_LOCK_WAIT=1
  echo "$RUN_ID" > "$TD/run"; mkdir -p "$RD"
  jq -n --arg r "$RUN_ID" --arg m "$MAIN" '{team: "alfa", run: $r, session_id: "sid-alfa-lead", launch: 1, main_root: $m}' \
    > "$TD/teamlead.json"
  record alfa-lead tmux
}
again() {  # again [role] — the same run, the runner restarted (its files kept); the stop that ended
  # the last runner closed the Herdr stage (/exit), so the stub stage comes back as it was
  rm -rf "$TD/lock" "$TD/cancel" "$WORK/hc.gone"; : > "$STUB_LOG"; rm -f "$TD/send-lead.log"
  [ -f "$REG/alfa-${1:-planner}.json" ] || record "alfa-${1:-planner}" herdr t1a

}
herdr_stage() {  # herdr_stage <role> <state> <msg> [attempt] — the stage on the Herdr stub
  record "alfa-$1" herdr t1a; session "$1" "${4:-1}" "$BASE" "sid-alfa-$1"
  echo "$2" > "$WORK/hc.status"; printf '%b' "$3" > "$WORK/hc.msg"
}
mkrecord() {  # mkrecord <role> <attempt> <seq> <verdict> — a stage record of this run
  jq -n --arg r "$RUN_ID" --arg role "$1" --argjson a "$2" --argjson s "$3" --arg v "$4" --arg rev "$BASE" \
    '{team: "alfa", ticket: "AB-1590", run: $r, role: $role, attempt: $a, seq: $s, verdict: $v, input_rev: $rev,
      output_rev: $rev, artifacts: [], evidence: [], message: "", written_at: "2026-12-13T10:00:00Z"}' > "$RD/$1-$2-$3.json"
}
win() {  # win <fn> [args…] — one runner function in the runner's shell; doorbells to $WORK/bells
  set +e; (cd "$CREAL" && TEAM=alfa RUN="$RUN_ID" CLONE="$CREAL" root="$MAIN" MODE=brainstorm \
    BRANCH=feature/AB-1590-x EXIT_WAIT=0 HARNESS_MAIN="$MAIN"; export HARNESS_MAIN
    . "$MAIN/.claude/lib/team-lib.sh"; TD="$(team_dir)"; . "$MAIN/.claude/lib/team-lead-lib.sh"
    . "$MAIN/.claude/lib/team-run-lead.sh"; . "$MAIN/.claude/lib/team-ask.sh"
    . "$MAIN/.claude/lib/team-run-asks.sh"; . "$MAIN/.claude/lib/team-run-health.sh"
    rec() { jq -r --arg f "$2" '.[$f] // empty | if type == "array" then join(",") else . end' "$1"; }
    sess_name() { team_tmux_name alfa "$1"; }
    team_session_doorbell() { echo "$3" >> "$WORK/bells"; }
    launch() { echo "launch $*" >> "$WORK/bells"; }
    "$@") > "$WORK/out" 2>&1; RC=$?; set -e
}
stage_errors() { cat "$RD/attention" 2>/dev/null | grep -c " stage-error ${1:-planner} " || true; }
sup() { ls "$SUP" 2>/dev/null | grep -c -- "-alfa-$1\.md$" || true; }
sleeper() {  # sleeper <secs> → the pid of a background sleep (a live lock holder)
  sleep "$1" >/dev/null 2>&1 & echo $!
}
export STUB_HC_ADDR=t1a STUB_HC_STATUS_FILE="$WORK/hc.status" STUB_HC_GONE_FILE="$WORK/hc.gone"
rang() { grep -qF -- "$1" "$TD/send-lead.log" "$STUB_LOG" 2>/dev/null; }
sends() { grep '^hc send t1a ' "$STUB_LOG" | grep -vc '^hc send t1a /exit$' || true; }  # typed lines, not /exit
HL="$RD/stage-health.log"

# ---- (1) a transient error is resumed by the runner -------------------------------------------------
case_mark "(1) transient error resumed"
reset; herdr_stage planner error 'API Error: Connection lost mid-response'
echo "$(utc $((T0 + 60))) idle_prompt Claude is waiting for your input" > "$RD/attention"
export CANCEL_AT=$((T0 + 900))
run "$MAIN" $TR alfa; expect 6 "cancelled by stop" "(1) runner"
[ "$(sends)" = 1 ] || fail "(1) not exactly one hc send: $(grep '^hc send' "$STUB_LOG")"
has "hc send t1a $LINE" "$STUB_LOG" || fail "(1) the resume line was not typed"
read -r at owner < "$WORK/sends" || true
[ "${at:-0}" -ge $((T0 + 60)) ] || fail "(1) typed before the 60 s back-off (at $at)"
case "${owner:-}" in "runner pid="*" resume") ;; *) fail "(1) typed outside the send lock (owner ${owner:-none})" ;; esac
grep -q 'resume planner 1 1: API Error: Connection lost mid-response$' "$HL" 2>/dev/null || fail "(1) no resume line in stage-health.log"
[ "$(cat "$WORK/hc.status")" = working ] || fail "(1) the state did not go back to working"
! rang "for the Operator" || fail "(1) the lead was told to print it for the Operator"
[ -z "$(ls "$OB/events" 2>/dev/null)" ] || fail "(1) a notify.sh event was written"
! grep -q 'No such file' "$WORK/out" || fail "(1) the back-off polls printed a missing-file error: $(grep 'No such file' "$WORK/out" | head -n 1)"
echo "team-smoke-health: (1) transient error resumed OK"

# ---- (2) two resumes, then the third error escalated -------------------------------------------------
case_mark "(2) third error escalated"
reset; herdr_stage planner error 'API Error: Connection lost mid-response'
export STUB_HC_AFTER_SEND=error CANCEL_AT=$((T0 + 2400))
run "$MAIN" $TR alfa; expect 6 "cancelled by stop" "(2) runner"
[ "$(sends)" = 2 ] || fail "(2) not exactly two resumes: $(grep '^hc send' "$STUB_LOG")"
{ read -r a1 _; read -r a2 _; } < "$WORK/sends"
[ $((a2 - a1)) -ge 300 ] || fail "(2) resume 2 before its 300 s back-off ($a1 → $a2)"
grep -q 'resume planner 1 2: ' "$HL" || fail "(2) no resume 2"
[ "$(stage_errors)" = 1 ] && grep -q " stage-error planner 1 r1 sid-alfa-planner e3 2 API Error: Connection lost mid-response$" "$RD/attention" \
  || fail "(2) not one stage-error e3 line: $(cat "$RD/attention" 2>/dev/null)"
rang "stage-error planner: API Error: Connection lost mid-response (2 resumes) — attention:" || fail "(2) the lead was not rung"
[ "$(sup stage_error)" = 1 ] || fail "(2) not one stage_error event: $(ls "$SUP" 2>/dev/null)"
jq -e '.status == "open" and .kind == "stage-error" and .episode == 3' "$RD/health-planner-1.json" >/dev/null || fail "(2) state file"
echo "team-smoke-health: (2) third error escalated OK"

# ---- (3) a usage limit is never typed into ----------------------------------------------------------
case_mark "(3) usage limit escalated at once"
reset; herdr_stage planner error 'Claude usage limit reached. Your limit will reset at 3pm'
export CANCEL_AT=$((T0 + 500))
run "$MAIN" $TR alfa; expect 6 "cancelled by stop" "(3) runner"
[ "$(sends)" = 0 ] || fail "(3) typed into a usage limit"
rang "stage-error planner: Claude usage limit reached. Your limit will reset at 3pm (0 resumes) — attention:" || fail "(3) no escalation ring"
[ "$(stage_errors)" = 1 ] && [ "$(sup stage_error)" = 1 ] || fail "(3) not one line and one event"
echo "team-smoke-health: (3) usage limit escalated at once OK"

# ---- (4) error time does not count toward the execution limit ---------------------------------------
case_mark "(4) error time not counted"
reset; herdr_stage coder error 'API Error: 401 invalid x-api-key'
export CANCEL_AT=$((T0 + 20000))
run "$MAIN" $TR alfa; expect 6 "cancelled by stop" "(4) a coder in error past its limit"
! has "stalled" "$WORK/out" || fail "(4) the error time counted as a stall"
[ "$(sends)" = 0 ] && [ "$(stage_errors coder)" = 1 ] || fail "(4) an other error was typed into or not escalated once"
echo "team-smoke-health: (4) error time not counted OK"

# ---- (5) an idle stage waiting on a background task is never resumed -------------------------------
case_mark "(5) background wait not resumed"
reset; herdr_stage planner idle ''
echo "$(utc $((T0 + 30))) idle_prompt Claude is waiting for a background task to finish" > "$RD/attention"
export CANCEL_AT=$((T0 + 500))
run "$MAIN" $TR alfa; expect 6 "cancelled by stop" "(5) runner"
[ "$(sends)" = 0 ] && ! grep -q ' resume' "$HL" 2>/dev/null || fail "(5) a waiting stage was resumed: $(sends) $(cat "$HL" 2>/dev/null) $(grep '^hc send' "$STUB_LOG")"
echo "team-smoke-health: (5) background wait not resumed OK"

# ---- (6) a held send lock: nothing typed, escalated past the grace naming the holder ----------------
case_mark "(6) send lock held"
reset; herdr_stage planner error 'API Error: 529 Overloaded'
p="$(sleeper 600)"; mkdir "$TD/send-planner.lock"; echo "$p" > "$TD/send-planner.lock/pid"
echo "doorbell test" > "$TD/send-planner.lock/owner"
export CANCEL_AT=$((T0 + 900))
run "$MAIN" $TR alfa; expect 6 "cancelled by stop" "(6) runner"
kill "$p" 2>/dev/null || true; rm -rf "$TD/send-planner.lock"
[ "$(sends)" = 0 ] || fail "(6) typed past a held lock"
grep -q "resume-skipped planner 1: send lock held by pid $p (doorbell test)" "$HL" || fail "(6) no skip line naming the holder"
rang "(0 resumes; resume not delivered: send lock held by pid $p (doorbell test)) — attention:" || fail "(6) not escalated past the grace"
[ "$(stage_errors)" = 1 ] || fail "(6) not one stage-error line"
# The holder restores `working` before it lets go: the re-check under the lock types nothing.
reset; herdr_stage planner error 'API Error: 529 Overloaded'
mkdir "$TD/send-planner.lock"; echo "doorbell test" > "$TD/send-planner.lock/owner"
( i=0; until [ -e "$RD/.health-planner-1.onset" ] || [ "$i" -ge 300 ]; do sleep 0.1; i=$((i + 1)); done
  sleep 1; echo working > "$WORK/hc.status"; rm -rf "$TD/send-planner.lock" ) >/dev/null 2>&1 &
echo $! > "$TD/send-planner.lock/pid"
export TEAM_SEND_LOCK_WAIT=8 CANCEL_AT=$((T0 + 600))
run "$MAIN" $TR alfa; expect 6 "cancelled by stop" "(6) runner, state restored under the lock"
wait 2>/dev/null || true
[ "$(sends)" = 0 ] && ! grep -q 'resume planner 1 [0-9]' "$HL" || fail "(6) typed after the state went back to working"
grep -q 'resume-skipped planner 1: the stage is working now' "$HL" || fail "(6) the re-check under the lock did not run: $(cat "$HL")"
echo "team-smoke-health: (6) send lock held OK"

# ---- (7) a dangling send intent is spent, never typed again ----------------------------------------
case_mark "(7) restart does not re-type"
reset; herdr_stage planner error 'API Error: Connection lost mid-response'
echo "2026-12-13T10:00:00Z @$T0 resume-intent planner 1 1" > "$HL"
export CANCEL_AT=$((T0 + 1200))
run "$MAIN" $TR alfa; expect 6 "cancelled by stop" "(7) runner"
[ "$(sends)" = 1 ] && grep -q 'resume planner 1 2: ' "$HL" && ! grep -q 'resume planner 1 1: ' "$HL" \
  || fail "(7) the dangling intent was not counted: $(cat "$HL")"
echo "team-smoke-health: (7) restart does not re-type OK"

# ---- (7b) the host refuses every send: escalated once past the grace --------------------------------
case_mark "(7b) host refusal escalates after the grace"
reset; herdr_stage planner error 'API Error: Connection lost mid-response'
export STUB_HC_AFTER_SEND=error STUB_HC_SEND_RC=1 CANCEL_AT=$((T0 + 1200))
run "$MAIN" $TR alfa; expect 6 "cancelled by stop" "(7b) runner"
grep -q 'resume-failed planner 1 1: host refused' "$HL" || fail "(7b) no resume-failed line"
! grep -q 'resume planner 1 1: ' "$HL" || fail "(7b) a refused send counted as typed"
rang "(0 resumes; resume not delivered: host refused (rc 1)) — attention:" || fail "(7b) not escalated with the reason"
[ "$(stage_errors)" = 1 ] || fail "(7b) not one stage-error line"
echo "team-smoke-health: (7b) host refusal escalates after the grace OK"

# ---- (7c) a record goes first; an ask owns the stage; a revised planner may be resumed --------------
case_mark "(7c) record first, ask owns the stage"
# (i) a done record that arrives with the error is the stage's answer, never an episode.
reset; herdr_stage planner error 'API Error: Connection lost mid-response'; mkrecord planner 1 1 done
export CANCEL_AT=$((T0 + 600))
run "$MAIN" $TR alfa; expect 6 "waiting for TeamLead: gate plan" "(7c-i) runner"
[ "$(sends)" = 0 ] && [ "$(stage_errors)" = 0 ] || fail "(7c-i) health acted on a stage that recorded done: $(sends) $(cat "$HL" 2>/dev/null) $(cat "$RD/attention" 2>/dev/null)"
# (ii) an ask opens on an escalated episode: resolved, nothing typed; answered in error → a new episode.
reset; herdr_stage planner error 'API Error: 401 invalid x-api-key'; export CANCEL_AT=$((T0 + 300))
run "$MAIN" $TR alfa; expect 6 "" "(7c-ii) escalated"
[ "$(jq -r .status "$RD/health-planner-1.json")" = open ] || fail "(7c-ii) no open episode"
mkask a-1 question lead '{"tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which?"}]}}'
again; echo $((T0 + 600)) > "$WORK/clock"; export CANCEL_AT=$((T0 + 900))
run "$MAIN" $TR alfa; expect 6 "" "(7c-ii) ask open"
[ "$(jq -r .status "$RD/health-planner-1.json")" = resolved ] && [ "$(sends)" = 0 ] || fail "(7c-ii) the ask did not take the stage over"
jq '.state = "delivered"' "$RD/asks/a-1.json" > "$WORK/a" && mv "$WORK/a" "$RD/asks/a-1.json"
again; echo $((T0 + 1200)) > "$WORK/clock"; export CANCEL_AT=$((T0 + 1500))
run "$MAIN" $TR alfa; expect 6 "" "(7c-ii) ask answered, still in error"
[ "$(stage_errors)" = 2 ] && grep -q " stage-error planner 1 r1 sid-alfa-planner e2 " "$RD/attention" \
  && rang "stage-error planner: API Error: 401 invalid x-api-key (0 resumes)" || fail "(7c-ii) no new episode after the ask"
# (iii) a planner whose done got a delivered plan revise has the turn again: it is resumed.
reset; herdr_stage planner error 'API Error: Connection lost mid-response'; mkrecord planner 1 1 done
echo planner-1-1.json > "$TD/acked"; echo teamlead-plan-1.json > "$TD/verdict-acked"
jq -n --arg r "$RUN_ID" '{team: "alfa", run: $r, gate: "plan", seq: 1, for: "planner-1-1.json", verdict: "revise", ref: "x"}' > "$RD/teamlead-plan-1.json"
export CANCEL_AT=$((T0 + 600))
run "$MAIN" $TR alfa; expect 6 "" "(7c-iii) revised planner"
[ "$(sends)" = 1 ] || fail "(7c-iii) a revised planner in error was not resumed"
: > "$TD/verdict-acked"; win health_eligible planner 1
[ "$RC" = 1 ] || fail "(7c-iii) a revise not yet delivered left the stage to health"
# (iv) a limit that turns transient after the escalation: the barrier holds, nothing typed.
reset; herdr_stage planner error 'Claude usage limit reached'
echo "$((T0 + 400)) msg API Error: Connection lost mid-response" > "$WORK/at"; export CANCEL_AT=$((T0 + 1500))
run "$MAIN" $TR alfa; expect 6 "" "(7c-iv) runner"
[ "$(sends)" = 0 ] && [ "$(stage_errors)" = 1 ] || fail "(7c-iv) typed after the escalation"
# (v) a coder entering error a poll or two before its limit (the fixture clock moves ~120 s a poll) while the send lock is held: not stopped.
reset; herdr_stage coder working ''
p="$(sleeper 600)"; mkdir "$TD/send-coder.lock"; echo "$p" > "$TD/send-coder.lock/pid"; echo "doorbell test" > "$TD/send-coder.lock/owner"
printf '%s\n' "$((T0 + 14100)) msg API Error: 529 Overloaded" "$((T0 + 14100)) status error" > "$WORK/at"
export CANCEL_AT=$((T0 + 15000))
run "$MAIN" $TR alfa; expect 6 "cancelled by stop" "(7c-v) coder near its limit"
kill "$p" 2>/dev/null || true; rm -rf "$TD/send-coder.lock"
! has "stalled" "$WORK/out" || fail "(7c-v) stopped as stalled while in error"
echo "team-smoke-health: (7c) record first, ask owns the stage OK"

# ---- (7d) a multiline message and a hook's append keep attention:<n> exact ---------------------------
case_mark "(7d) multiline error and a hook append"
reset; herdr_stage planner working ''
printf '%s\n' "$((T0 + 120)) msg Claude usage limit reached.\\nYour limit will reset at 3pm" "$((T0 + 120)) status error" \
  "$((T0 + 150)) attention permission_prompt Claude needs your permission to use Bash" > "$WORK/at"
export CANCEL_AT=$((T0 + 600))
run "$MAIN" $TR alfa; expect 6 "" "(7d) runner"
[ "$(stage_errors)" = 1 ] || fail "(7d) not one stage-error line: $(cat "$RD/attention")"
n="$(jq -r .line "$RD/health-planner-1.json")"
sed -n "${n}p" "$RD/attention" | grep -q "stage-error planner 1 r1 sid-alfa-planner e1 0 Claude usage limit reached. Your limit will reset at 3pm$" \
  || fail "(7d) the state file's line $n is not the stage-error line"
rang "— attention:$n; relaunch" || fail "(7d) the ring does not name attention:$n"
rang "attention planner: permission prompt with no ask" || fail "(7d) the hook's line lost its own ring"
echo "team-smoke-health: (7d) multiline error and a hook append OK"

# ---- (8) a stall wakes the lead every interval; the Supervisor gets stage_idle once -----------------
case_mark "(8) stall wakes the lead again"
reset; herdr_stage planner idle ''
export CANCEL_AT=$((T0 + 1500))
run "$MAIN" $TR alfa; expect 6 "" "(8) runner to 1500 s"
[ "$(grep -c 'health planner 1: idle for [0-9]* min, no ask open — attention:' "$TD/send-lead.log" 2>/dev/null)" = 2 ] \
  || fail "(8) not two wake rings by +1500: $(cat "$TD/send-lead.log" 2>/dev/null)"
! grep -q '\[peer\] health' "$TD/send-lead.log" || fail "(8) the wake ring was marked [peer]"
[ "$(grep -c ' stage-stall planner 1 r1 sid-alfa-planner e1 idle$' "$RD/attention")" = 1 ] || fail "(8) not one stage-stall line"
[ "$(sup stage_idle)" = 0 ] || fail "(8) stage_idle before its threshold"
again; export CANCEL_AT=$((T0 + 2400))
run "$MAIN" $TR alfa; expect 6 "" "(8) runner to 2400 s"
[ "$(sup stage_idle)" = 1 ] || fail "(8) not one stage_idle event: $(ls "$SUP" 2>/dev/null)"
[ "$(grep -c ' stage-stall ' "$RD/attention")" = 1 ] && [ "$(sends)" = 0 ] || fail "(8) a second line or a send"
echo "team-smoke-health: (8) stall wakes the lead again OK"

# ---- (8b) a revised planner that stalls still wakes the lead ----------------------------------------
case_mark "(8b) revised planner stalls"
reset; herdr_stage planner idle ''; mkrecord planner 1 1 done
echo planner-1-1.json > "$TD/acked"; echo teamlead-plan-1.json > "$TD/verdict-acked"
jq -n --arg r "$RUN_ID" '{team: "alfa", run: $r, gate: "plan", seq: 1, for: "planner-1-1.json", verdict: "revise", ref: "x"}' > "$RD/teamlead-plan-1.json"
export CANCEL_AT=$((T0 + 900))
run "$MAIN" $TR alfa; expect 6 "" "(8b) runner"
rang "health planner 1: idle for" || fail "(8b) the revised planner's stall did not wake the lead"
echo "team-smoke-health: (8b) revised planner stalls OK"

# ---- (9) tmux: the wake is observational; nothing is typed, the run goes on --------------------------
case_mark "(9) tmux stall observe only"
reset; record alfa-planner tmux; session planner 1 "$BASE" sid-alfa-planner; printf 'alfa-lead\nalfa-planner\n' > "$WORK/alive"
mkdir -p "$REG/state"; echo '{"state": "idle", "session_id": "sid-alfa-planner"}' > "$REG/state/alfa-planner.json"
export CANCEL_AT=$((T0 + 900))
run "$MAIN" $TR alfa; expect 6 "cancelled by stop" "(9) tmux runner"
rang "health planner 1: idle for" && rang "observe only — tmux" || fail "(9) no observe-only wake"
! grep -q ' stage-stall ' "$RD/attention" 2>/dev/null && [ ! -e "$RD/health-planner-1.json" ] || fail "(9) a health line on tmux"
! grep -q 'send-keys -t =smk-alfa-planner: -l -- \[team-run\] continue' "$STUB_LOG" && [ "$(sends)" = 0 ] || fail "(9) typed into a tmux stage"
echo "team-smoke-health: (9) tmux stall observe only OK"

# ---- (10) blocked: observe only; an open stall episode turning blocked is resolved -------------------
case_mark "(10) blocked stall observe only"
reset; herdr_stage planner blocked ''
export CANCEL_AT=$((T0 + 900))
run "$MAIN" $TR alfa; expect 6 "" "(10) blocked runner"
rang "observe only — blocked" && ! grep -q ' stage-stall ' "$RD/attention" 2>/dev/null && [ "$(sends)" = 0 ] || fail "(10) blocked stall"
reset; herdr_stage planner idle ''; echo "$((T0 + 900)) status blocked" > "$WORK/at"
export CANCEL_AT=$((T0 + 1200))
run "$MAIN" $TR alfa; expect 6 "" "(10) idle, then blocked"
[ "$(jq -r '.kind + " " + .status' "$RD/health-planner-1.json")" = "stage-stall resolved" ] || fail "(10) the stall episode was not resolved when blocked"
echo "team-smoke-health: (10) blocked stall observe only OK"

# ---- the lead's health verdicts: the runner's side (decision and verdict files written directly) ----
escalated() {  # escalated [msg] — a planner stage-error episode escalated (case (3)'s state), the runner stopped
  reset; herdr_stage planner error "${1:-Claude usage limit reached}"; export CANCEL_AT=$((T0 + 300))
  echo alfa-planner >> "$WORK/alive"   # a relaunched attempt 2 runs on tmux in this fixture
  run "$MAIN" $TR alfa; expect 6 "" "escalated fixture"
  HLN="$(jq -r .line "$RD/health-planner-1.json")"
  [ "$(jq -r .status "$RD/health-planner-1.json")" = open ] || fail "escalated fixture: no open episode"
  again; echo $((T0 + 600)) > "$WORK/clock"; export CANCEL_AT=$((T0 + 1200))
}
hverdict() {  # hverdict <n> <verdict> [line] [options] — the lead's consumed decision d-<n> and its verdict
  local l="${3:-$HLN}"
  mkdir -p "$RD/decisions"
  { printf -- '---\nid: d-%s\nstatus: consumed\nsource: attention:%s\nanswer_outcome: %s\n---\n## Question\nq\n\n## Options\n' "$1" "$l" "$2"
    tr '|' '\n' <<<"${4:-continue|relaunch|close}" | sed 's/^/- /'; } > "$RD/decisions/d-$1.md"
  jq -n --arg r "$RUN_ID" --argjson s "$1" --arg v "$2" --arg f "attention:$l" --arg d "d-$1" --arg w "$(utc "$(date +%s)")" \
    '{team: "alfa", ticket: "AB-1590", run: $r, gate: "decision", seq: $s, for: $f, verdict: $v, ref: "", notify: "",
      message: "m", decision: $d, written_at: $w, session_id: "sid-alfa-lead"}' > "$RD/teamlead-decision-$1.json"
}
acked() { grep -qxF "teamlead-decision-$1.json" "$TD/verdict-acked" 2>/dev/null; }
done_v() { grep -qxF "teamlead-decision-$1.json" "$RD/health-verdicts" 2>/dev/null; }
hstat() { jq -r .status "$RD/health-planner-1.json"; }
kills() { grep -c '^hc kill t1a' "$STUB_LOG" || true; }
nokill() { ! grep -q "relaunch-intent" "$HL" 2>/dev/null; }   # no relaunch kill (the stop at the run's end kills too)
launches() { grep -c 'launched: planner attempt 2' "$WORK/out" || true; }
hlog() { printf '%s @%s %s\n' "$(utc "$T0")" "$T0" "$1" >> "$HL"; }
clean() { [ -z "$(git -C "$CREAL" status --porcelain)" ] || fail "$1: the clone is not clean"; }
qreq() {  # qreq <phase> [session id] — a relaunch request an earlier runner recorded
  jq -n --arg s "${2:-sid-alfa-planner}" --arg p "$1" '{verdict: "teamlead-decision-1.json", decision: "d-1", round: 1,
    role: "planner", attempt: 1, session_id: $s, episode: 1, phase: $p}' > "$RD/relaunch-request"
}
setj() { jq "$2" "$1" > "$WORK/j" && mv "$WORK/j" "$1"; }   # setj <file> <jq update>

case_mark "(11) continue types one granted resume"
escalated; hverdict 1 continue
run "$MAIN" $TR alfa; expect 6 "" "(11) runner"
[ "$(sends)" = 1 ] && grep -q 'resume planner 1 granted: d-1$' "$HL" && [ "$(hstat)" = acted ] && done_v 1 && acked 1 \
  || fail "(11) one granted resume: $(sends) $(hstat) $(cat "$HL")"
again; export CANCEL_AT=$((T0 + 1800)); run "$MAIN" $TR alfa; expect 6 "" "(11) second start"
[ "$(sends)" = 0 ] || fail "(11) a second runner start typed again"
# (a) the intent logged, its outcome lost; (b) typed, the state still open: never typed twice.
for w in "resume-intent planner 1 d-1" "resume planner 1 granted: d-1"; do
  escalated; hverdict 1 continue; hlog "$w"
  run "$MAIN" $TR alfa; expect 6 "" "(11) restart after: $w"
  [ "$(sends)" = 0 ] && acked 1 && [ "$(hstat)" = acted ] && grep -q 'granted resume d-1 already spent' "$HL" \
    || fail "(11) after '$w': $(sends) $(hstat) $(cat "$HL")"
done
# (c) the granted send refused by the host past the grace: one ring, the episode stays open.
escalated; hverdict 1 continue; export STUB_HC_SEND_RC=1 STUB_HC_AFTER_SEND=error CANCEL_AT=$((T0 + 1500))
run "$MAIN" $TR alfa; expect 6 "" "(11c) runner"
[ "$(grep -c 'resume not delivered d-1: host refused (rc 1) — open a new decision' "$TD/send-lead.log")" = 1 ] && done_v 1 && acked 1 \
  && [ "$(hstat)" = open ] && [ -e "$RD/.health-planner-1.sendfail-d-1" ] || fail "(11c) undelivered grant: $(cat "$TD/send-lead.log")"
echo "team-smoke-health: (11) continue types one granted resume OK"

case_mark "(12) relaunch with no trace launches attempt 2"
escalated; clean "(12)"; hverdict 1 relaunch
run "$MAIN" $TR alfa; expect 6 "" "(12) runner"
grep -q 'relaunch planner 1: d-1$' "$HL" && [ "$(kills)" = 1 ] && [ "$(jq -r .attempt "$TD/session.json")" = 2 ] \
  && [ "$(launches)" = 1 ] && [ ! -e "$RD/relaunch-request" ] && [ "$(hstat)" = acted ] \
  || fail "(12) no relaunch: $(kills) $(cat "$HL")"
jq -e '.starter_head == "none"' "$TD/session.json" >/dev/null || fail "(12) session.json carries no starter_head"
mkrecord planner 2 1 done; again; export CANCEL_AT=$((T0 + 2400))
run "$MAIN" $TR alfa; expect 6 "waiting for TeamLead: gate plan planner-2-1.json" "(12) attempt 2's done"
echo "team-smoke-health: (12) relaunch with no trace launches attempt 2 OK"

case_mark "(13) relaunch refused with partial work"
escalated; hverdict 1 relaunch; echo partial > "$CREAL/partial.txt"
run "$MAIN" $TR alfa; expect 6 "" "(13) runner"
rm -f "$CREAL/partial.txt"
nokill && [ "$(launches)" = 0 ] && rang "relaunch refused planner 1: the clone has uncommitted changes" \
  && [ "$(hstat)" = open ] && jq -e '.relaunch.available == false' "$RD/health-planner-1.json" >/dev/null && [ ! -e "$RD/relaunch-request" ] \
  || fail "(13) partial work: $(kills) $(cat "$TD/send-lead.log" 2>/dev/null)"
escalated; clean "(13) working"; qreq requested; echo working > "$WORK/hc.status"
run "$MAIN" $TR alfa; expect 6 "" "(13) working again"
nokill && rang "relaunch refused planner 1: the stage is working again" || fail "(13) working: $(cat "$TD/send-lead.log" 2>/dev/null)"
escalated; clean "(13) another session"; qreq requested sid-other
run "$MAIN" $TR alfa; expect 6 "" "(13) another session"
nokill && rang "relaunch refused planner 1: the request is not for the current stage session and episode" || fail "(13) another session"
# Restart after the session ended, before the launch: one launch, no second kill.
escalated; clean "(13) restart"; qreq ending; hlog "relaunch-intent planner 1: d-1"; touch "$WORK/hc.gone"
run "$MAIN" $TR alfa; expect 6 "" "(13) restart"
[ "$(kills)" = 0 ] && [ "$(launches)" = 1 ] && [ "$(jq -r .attempt "$TD/session.json")" = 2 ] \
  || fail "(13) restart between kill and launch: $(kills) $(cat "$WORK/out")"
echo "team-smoke-health: (13) relaunch refused with partial work OK"

case_mark "(14) relaunch refused when the starter half moved"
SR0="$WORK/starter"; git init --quiet "$SR0"; git -C "$SR0" commit --quiet --allow-empty -m s
git -C "$SR0" worktree add --quiet "$WORK/starter-alfa-AB-1590" -b feat/x
cp "$MAIN/.claude/project-profile.json" "$WORK/profile.keep"
jq --arg s "$SR0" '.teams.starter_root = $s' "$WORK/profile.keep" > "$MAIN/.claude/project-profile.json"
escalated; clean "(14)"; hverdict 1 relaunch
setj "$TD/session.json" '.starter_head = "0000000000000000000000000000000000000000"'
run "$MAIN" $TR alfa; expect 6 "" "(14) starter moved"
nokill && rang "relaunch refused planner 1: the starter worktree moved" || fail "(14) starter moved: $(cat "$TD/send-lead.log" 2>/dev/null)"
cp "$WORK/profile.keep" "$MAIN/.claude/project-profile.json"
escalated; clean "(14) remote"; hverdict 1 relaunch; mv "$WORK/origin.git" "$WORK/origin.aside"
run "$MAIN" $TR alfa; expect 6 "" "(14) remote unreadable"
mv "$WORK/origin.aside" "$WORK/origin.git"
nokill && rang "relaunch refused planner 1: remote unreadable" || fail "(14) remote unreadable: $(cat "$TD/send-lead.log" 2>/dev/null)"
echo "team-smoke-health: (14) relaunch refused when the starter half moved OK"

case_mark "(15) stale health verdict"
stale() {  # stale <label> <why> — the verdict acked as stale: nothing typed, killed or closed
  run "$MAIN" $TR alfa; expect 6 "" "(15) $1"
  [ "$(sends)" = 0 ] && nokill && [ ! -e "$RD/closed.json" ] && acked 1 && rang "stale health verdict teamlead-decision-1.json: $2" \
    || fail "(15) $1: $(sends) $(kills) $(cat "$TD/send-lead.log" 2>/dev/null)"
}
escalated; hverdict 1 continue; setj "$TD/session.json" '.session_id = "sid-other"'
stale "another session" "the line is of another session (sid-alfa-planner)"
escalated; hverdict 1 continue; sed "${HLN}s/ r1 / r2 /" "$RD/attention" > "$WORK/a" && mv "$WORK/a" "$RD/attention"
stale "another round" "the line is of round 2, the run is in round 1"
escalated; hverdict 1 continue; setj "$RD/health-planner-1.json" '.episode = 7'
stale "another episode" "the line is not the current episode's"
for s in resolved acted; do
  escalated; hverdict 1 continue; setj "$RD/health-planner-1.json" ".status = \"$s\""
  stale "status $s" "the episode is $s"
done
escalated; hverdict 1 close; echo idle > "$WORK/hc.status"
stale "idle under a stage-error" "the episode is resolved"
escalated; hverdict 1 close; setj "$RD/teamlead-decision-1.json" ".written_at = \"$(utc $(( $(date +%s) - 3600 )))\""
stale "a verdict older than its line" "the verdict predates attention:$HLN"
escalated; hverdict 1 continue; echo teamlead-decision-1.json > "$RD/health-verdicts"; : > "$TD/verdict-acked"
stale "already carried out" "already carried out"
echo "team-smoke-health: (15) stale health verdict OK"

case_mark "(16) close closes the run"
escalated; hverdict 1 close
run "$MAIN" $TR alfa; expect 8 "" "(16) close"
jq -e '.reason == "abandon"' "$RD/closed.json" >/dev/null || fail "(16) no abandon closed.json"
escalated; hverdict 1 close; echo working > "$WORK/hc.status"
run "$MAIN" $TR alfa; expect 6 "" "(16) working before the read"
[ ! -e "$RD/closed.json" ] && rang "stale health verdict teamlead-decision-1.json" || fail "(16) a working stage was closed"
escalated; hverdict 1 close; chmod a-w "$RD"
run "$MAIN" $TR alfa; RC16=$RC; chmod u+w "$RD"
[ ! -e "$RD/closed.json" ] && ! acked 1 || fail "(16) unwritable closed.json: rc $RC16"
again; run "$MAIN" $TR alfa; expect 8 "" "(16) restart closes"
[ -e "$RD/closed.json" ] || fail "(16) the restart did not close"
echo "team-smoke-health: (16) close closes the run OK"

case_mark "(16b) relaunch interrupted"
escalated; clean "(16b-a)"; qreq requested
run "$MAIN" $TR alfa; expect 6 "" "(16b-a) requested"
[ "$(kills)" = 1 ] && [ "$(launches)" = 1 ] || fail "(16b-a) not relaunched once"
escalated; clean "(16b-b)"; qreq ending; hlog "relaunch-intent planner 1: d-1"
run "$MAIN" $TR alfa; expect 6 "" "(16b-b) ending, alive"
[ "$(kills)" = 1 ] && [ "$(launches)" = 1 ] || fail "(16b-b) not one kill and one launch"
escalated; clean "(16b-c)"; qreq requested; GF="$STUB_HC_GONE_FILE"; unset STUB_HC_GONE_FILE
run "$MAIN" $TR alfa; expect 1 "error: session alfa-planner did not end" "(16b-c) kill fails (the stop at the end fails the same way)"; export STUB_HC_GONE_FILE="$GF"
rang "relaunch refused planner 1: session did not end" && [ "$(launches)" = 0 ] && [ ! -e "$RD/relaunch-request" ] \
  || fail "(16b-c) a failed kill: $(cat "$TD/send-lead.log" 2>/dev/null)"
# (c2) a liveness probe failure keeps the request; (c3) a starter change refuses — the runner's
# function alone, since the runner's own liveness check reads a failed probe as dead.
escalated; qreq ending; : > "$WORK/bells"
STUB_HC_GET_RC_HANDLE=1 win health_relaunch planner 1
[ -e "$RD/relaunch-request" ] && ! grep -q '^launch' "$WORK/bells" && has "liveness cannot be read" "$WORK/out" \
  || fail "(16b-c2) a probe failure: $(cat "$WORK/out")"
jq --arg s "$SR0" '.teams.starter_root = $s' "$WORK/profile.keep" > "$MAIN/.claude/project-profile.json"
setj "$TD/session.json" '.starter_head = "none"'
win health_relaunch planner 1; cp "$WORK/profile.keep" "$MAIN/.claude/project-profile.json"
[ ! -e "$RD/relaunch-request" ] && ! grep -q '^launch' "$WORK/bells" && has "relaunch refused planner 1: the starter worktree moved" "$WORK/out" \
  || fail "(16b-c3) a starter change: $(cat "$WORK/out")"
# (c4) the driver's own final read refuses a kill outside --if-state.
echo working > "$WORK/hc.status"; : > "$STUB_LOG"
win sh_kill alfa-planner --team-dir "$TD" --if-state "error|idle|done"
[ "$RC" = 4 ] && [ "$(kills)" = 0 ] || fail "(16b-c4) sh_kill killed a working stage: rc $RC $(cat "$WORK/out")"
# (d) the host turns working during the ls-remote probe: refused, nothing killed.
escalated; clean "(16b-d)"; qreq requested
# The wrapper goes in front of the fixture's own git stub ($WORK/bin/git), never execs itself.
mv "$WORK/bin/git" "$WORK/bin/git.fixture"
printf '%s\n' '#!/usr/bin/env bash' 'case " $* " in *" ls-remote "*) echo working > "$WORK/hc.status" ;; esac' \
  "exec \"$WORK/bin/git.fixture\" \"\$@\"" > "$WORK/bin/git"; chmod +x "$WORK/bin/git"
run "$MAIN" $TR alfa; expect 6 "" "(16b-d) runner"; mv "$WORK/bin/git.fixture" "$WORK/bin/git"
nokill && rang "relaunch refused planner 1: the stage is working again" || fail "(16b-d) flip during the probe"
# (e) the coder's open episode ends when the next stage launches; pending lists nothing for it.
reset; herdr_stage coder error 'x'
jq -n '{episode: 1, kind: "stage-error", line: 1, round: 1, role: "coder", attempt: 1, session_id: "s",
  relaunch: {available: false, why: "w"}, status: "open"}' > "$RD/health-coder-1.json"
echo "$(utc "$T0") stage-error coder 1 r1 s e1 0 x" > "$RD/attention"; session qa 1 "$BASE" sid-alfa-qa
win health_close_stage qa 1
run "$MAIN" bash .claude/lib/team-lead.sh pending alfa; expect 0 "" "(16b-e) pending"
[ "$(jq -r .status "$RD/health-coder-1.json")" = resolved ] && ! grep -q "^health " "$WORK/out" || fail "(16b-e) the coder episode stayed open"
echo "team-smoke-health: (16b) relaunch interrupted OK"

case_mark "(17) pending lists the open episode"
escalated; mkask a-1 question lead '{"tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which?"}]}}'
run "$MAIN" bash .claude/lib/team-lead.sh pending alfa; expect 0 "" "(17) pending"
[ "$(grep -c "^health .agents/team/runs/$RUN_ID/attention:$HLN — planner stage-error e1 — relaunch " "$WORK/out")" = 1 ] \
  && ! grep -q '^attention .*stage-error' "$WORK/out" && grep -q "^ask .agents/team/runs/$RUN_ID/asks/a-1.json" "$WORK/out" \
  || fail "(17) pending: $(cat "$WORK/out")"
for s in resolved acted; do
  setj "$RD/health-planner-1.json" ".status = \"$s\""
  run "$MAIN" bash .claude/lib/team-lead.sh pending alfa; expect 0 "" "(17) pending, $s"
  ! grep -q "^health " "$WORK/out" && grep -q "^ask " "$WORK/out" || fail "(17) a $s episode is still listed"
done
echo "team-smoke-health: (17) pending lists the open episode OK"

echo "team-smoke-health: OK"
