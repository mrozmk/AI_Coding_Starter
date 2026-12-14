#!/usr/bin/env bash
# Run modes (brainstorm · quick · cli), the self-closing window and old-clone compatibility.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/team-smoke-lib.sh"; . "$SRC/.claude/lib/portable-lib.sh"
smoke_init
smoke_team AB-793 feature/AB-793-modes
BR="$(jq -r .branch "$TD/team.json")"
TGT0="$(git -C "$CLONE" ls-remote origin refs/heads/develop | cut -f1)"

setmode() {  # setmode <mode> | setmode -  (- = a team.json written before AB-790)
  if [ "$1" = - ]; then jq 'del(.mode)' "$TD/team.json" > "$WORK/tj"
  else jq --arg m "$1" '.mode = $m' "$TD/team.json" > "$WORK/tj"; fi
  mv "$WORK/tj" "$TD/team.json"
}
fresh_run() {  # fresh_run <run id> — a new run with no live state
  RUN_ID="$1"; echo "$RUN_ID" > "$TD/run"; RD="$TD/runs/$RUN_ID"; mkdir -p "$RD"
  rm -f "$TD/session.json"; rm -rf "$TD/lock" "$TD/acked"
}

# ---- (19) mode in team.json + status ------------------------------------------------------------
case_mark "(19) mode in team.json + status"
[ "$(jq -r .mode "$TD/team.json")" = brainstorm ] || fail "team-new did not write mode brainstorm"
run "$MAIN" $TR alfa status
expect 0 "mode: brainstorm" "status shows the mode"
setmode -
run "$MAIN" $TR alfa status
expect 0 "mode: brainstorm" "team.json without mode reads as brainstorm"
setmode bogus
run "$MAIN" $TR alfa status
expect 1 "unknown mode" "status refuses an unknown mode"
setmode brainstorm

# ---- (20) team-new / team-next mode argument ----------------------------------------------------
case_mark "(20) team-new / team-next mode argument"
git -C "$SEED" switch --quiet -c noprompts develop
git -C "$SEED" rm --quiet .claude/team/prompts/planner-quick.md .claude/team/prompts/cli.md
git -C "$SEED" commit --quiet -m "no mode prompts" && git -C "$SEED" push --quiet origin noprompts
run "$MAIN" $NEW beta AB-794 feature/AB-794-x origin/develop bogus
expect 1 "mode 'bogus' must be one of" "team-new rejects a bad mode"
run "$MAIN" $NEW beta AB-794 feature/AB-794-x origin/noprompts quick
expect 1 "has no planner-quick.md" "team-new quick needs a base that has modes"
run "$MAIN" $NEW beta AB-794 feature/AB-794-x origin/develop "brainstorm quick"
expect 1 "must be one of" "team-new rejects a multi-token mode"
[ ! -e "$WORK/main-beta" ] || fail "a rejected team-new created a clone"
run "$MAIN" bash .claude/lib/team-next.sh alfa AB-794 feature/AB-794-x origin/develop bogus
expect 1 "mode 'bogus' must be one of" "team-next rejects a bad mode"

# A mode change for the same key must fail before archiving or cutting an existing branch.
printf 'same-key-run\n' > "$TD/run"
printf '{"coder":{"model":"sonnet"}}\n' > "$TD/roles.override.json"
shasum -a 256 "$TD/team.json" "$TD/run" "$TD/roles.override.json" > "$WORK/same-key.sha"
for mode in quick cli; do
  run "$MAIN" bash .claude/lib/team-next.sh alfa AB-793 "$BR" origin/develop "$mode"
  expect 1 "resume with /start-team alfa" "same ticket in mode $mode"
  shasum -a 256 "$TD/team.json" "$TD/run" "$TD/roles.override.json" > "$WORK/after-key.sha"
  cmp -s "$WORK/same-key.sha" "$WORK/after-key.sha" || fail "same-key $mode changed team state"
  [ ! -e "$TD/archive" ] || fail "same-key $mode archived the ticket"
  [ "$(git -C "$CLONE" rev-parse HEAD)" = "$BASE" ] || fail "same-key $mode changed HEAD"
  [ "$(git -C "$CLONE" branch --show-current)" = "$BR" ] || fail "same-key $mode changed branch"
done

# ---- (21) cli launch through the real runner — before any commit --------------------------------
case_mark "(21) cli launch through the real runner"
setmode cli; fresh_run alfa-20261006-000001
echo '{"planner":{"model":"x"}}' > "$TD/roles.override.json"
cp "$TD/roles.override.json" "$WORK/cli-override"
for entry in coder=sonnet planner=/high; do
  : > "$STUB_LOG"
  run "$MAIN" $TR alfa roles "$entry"
  expect 1 "in mode cli only cli=" "cli refuses $entry"
  cmp -s "$WORK/cli-override" "$TD/roles.override.json" || fail "cli roles changed the override"
  [ ! -s "$STUB_LOG" ] || fail "cli role refusal notified or launched a tool"
done
run "$MAIN" $TR alfa roles --clear
expect 0 "roles override cleared" "cli allows stale override cleanup"
[ ! -e "$TD/roles.override.json" ] || fail "cli roles --clear kept the override"
: > "$STUB_LOG"
run "$MAIN" $TR alfa roles coder=/high
expect 1 "mode cli" "cli refuses creating an override"
[ ! -e "$TD/roles.override.json" ] || fail "cli roles created an override"
[ ! -s "$STUB_LOG" ] || fail "cli role refusal notified or launched a tool"
cp "$WORK/cli-override" "$TD/roles.override.json"; : > "$STUB_LOG"
run "$MAIN" $TR alfa; expect 5 "dead attempt 2 of cli" "cli launch retries then stops"
CLI_LINE="-n alfa-cli --model 'opus' --effort 'xhigh' --permission-mode"
has "$CLI_LINE 'auto' --disallowedTools AskUserQuestion -- " "$STUB_LOG" \
  || fail "cli launch lacks the TeamLead's model/effort, the permission or the AskUserQuestion block"; echo "PASS cli default opus/xhigh"
jq -e --arg b "$BASE" '.role == "cli" and .mode == "cli" and .attempt == 2 and .input_rev == $b
  and .permission_mode == "auto"' \
  "$TD/session.json" >/dev/null || fail "cli session.json: $(cat "$TD/session.json")"
has "not a cli change" "$RD/cli-1.prompt.md" || fail "cli prompt not rendered from cli.md"
# of the override the cli role takes only its permission.
rm -f "$TD/session.json"
run "$MAIN" $TR alfa roles cli=//manual
expect 0 '"cli":{"permission":"manual"}' "cli accepts a permission override"
: > "$STUB_LOG"; run "$MAIN" $TR alfa; expect 5 "dead attempt 2 of cli" "cli launch with a manual override"
has "$CLI_LINE 'manual' --disallowedTools" "$STUB_LOG" || fail "cli launch ignored cli.permission manual"
[ "$(jq -r .permission_mode "$TD/session.json")" = manual ] || fail "cli session.json not manual"
# The cli path runs on the TeamLead's model (teams.sessions.TeamLead); a teams.roles.cli model is
# ignored with a warn:, and a cli= model/effort override is refused.
rm -f "$TD/session.json" "$TD/roles.override.json"; PROF="$MAIN/.claude/project-profile.json"; cp "$PROF" "$WORK/prof-cli"
jq '.teams.sessions.TeamLead = {model: "claude-fable-5-2", effort: "high"}
  | .teams.roles = {cli: {model: "sonnet"}}' "$WORK/prof-cli" > "$PROF"
: > "$STUB_LOG"; run "$MAIN" $TR alfa; expect 5 "dead attempt 2 of cli" "cli launch with a profile TeamLead"
has "-n alfa-cli --model 'claude-fable-5-2' --effort 'high' --permission-mode 'auto'" "$STUB_LOG" \
  && ! grep -- "-n alfa-cli" "$STUB_LOG" | grep -vqF -- "--model 'claude-fable-5-2' --effort 'high'" \
  || fail "a cli attempt did not take the TeamLead's model from teams.sessions.TeamLead"
has "warn: cli model/effort override ignored" "$WORK/out" || fail "a teams.roles.cli model was not warned about"; echo "PASS cli takes teams.sessions.TeamLead"
( unset TEAM_LEAD_MODEL TEAM_LEAD_EFFORT; . "$SRC/.claude/lib/team-roles.sh"; jq 'del(.teams.sessions.TeamLead)' "$WORK/prof-cli" > "$WORK/prof-nolead"
  team_role_cfg "$SRC/.claude/team/roles.json" "$WORK/none" cli "$WORK/prof-nolead" ) > "$WORK/cfg.out"   # the dashboard path: no TEAM_LEAD_*, no TeamLead
[ "$(jq -r '.model + " " + .effort' "$WORK/cfg.out")" = "opus xhigh" ] || fail "team_role_cfg cli model fallback: $(cat "$WORK/cfg.out")"; echo "PASS cli fallback opus/xhigh"
rm -f "$TD/session.json"
run "$MAIN" $TR alfa roles cli=sonnet/high
expect 1 "the cli path is the TeamLead's session" "cli refuses a model/effort override"
jq '.teams.roles = {cli: {model: "x y"}}' "$WORK/prof-cli" > "$PROF"
rm -f "$TD/session.json" "$TD/roles.override.json"
: > "$STUB_LOG"; run "$MAIN" $TR alfa
[ "$RC" != 0 ] && has "teams.roles" "$WORK/out" || fail "a bad teams.roles model was not refused"
cp "$WORK/prof-cli" "$PROF"
rm -f "$TD/session.json" "$TD/roles.override.json"
# A stage's session id comes from new_uuid: no uuidgen (stock WSL) falls back to Python, and no
# generator at all stops the launch before a session file is written.
PY3="$(command -v python3)"
printf '#!/bin/sh\nexit 127\n' > "$WORK/bin/uuidgen"; chmod +x "$WORK/bin/uuidgen"
fresh_run alfa-20261006-000091; : > "$STUB_LOG"; run "$MAIN" $TR alfa
grep -Eqx '[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}' "$RD/cli-1.session" \
  || fail "(u) a stage session id without uuidgen: $(cat "$RD/cli-1.session" 2>&1)"
printf '#!/bin/sh\nexit 1\n' > "$WORK/bin/uuidgen"
printf '#!/bin/sh\ncase "$*" in *uuid.uuid4*) exit 1 ;; esac\nexec "%s" "$@"\n' "$PY3" > "$WORK/bin/python3"
chmod +x "$WORK/bin/python3"
fresh_run alfa-20261006-000092; : > "$STUB_LOG"; run "$MAIN" $TR alfa
[ "$RC" != 0 ] && has "error: new_uuid gave no UUID" "$WORK/out" \
  || fail "(u) no UUID generator refuses the launch: exit $RC"
! ls "$RD"/*.session >/dev/null 2>&1 || fail "(u) no UUID generator refuses the launch: a session file"
rm -f "$WORK/bin/uuidgen" "$WORK/bin/python3" "$TD/session.json"; setmode brainstorm

# ---- (22) quick planner validation --------------------------------------------------------------
case_mark "(22) quick planner validation"
setmode quick; fresh_run alfa-20261006-000002
commit_file .agents/plans/active/p.md "# Feature: p"
session planner 1 "$BASE"
R=$(record --verdict done --artifacts .agents/plans/active/p.md)
run "$MAIN" $TR alfa check "$R"
expect 0 "valid:" "quick planner without a spec"
setmode brainstorm
run "$MAIN" $TR alfa check "$R"
expect 4 "no spec" "brainstorm planner still needs a spec"
rm -f "$TD/session.json"

# ---- (23) cli record validation -----------------------------------------------------------------
case_mark "(23) cli record validation"
setmode cli; fresh_run alfa-20261006-000003
session cli 1 "$BASE"
commit_file cli.txt change
C1="$(git -C "$CLONE" rev-parse HEAD)"; git -C "$CLONE" push --quiet origin "$BR"
pr_w "$C1"; jq '.isDraft = true' "$STUB_PR" > "$WORK/pw.json" && mv "$WORK/pw.json" "$STUB_PR"
R=$(record --verdict done --pr 8371)
run "$MAIN" $TR alfa check "$R"
expect 4 "isDraft is not false" "cli PR left as a draft"
pr_w "$C1"
run "$MAIN" $TR alfa check "$R"
expect 0 "valid:" "cli record with a published PR"
session planner 1 "$BASE"
R=$(record --verdict done --artifacts .agents/plans/active/p.md)
run "$MAIN" $TR alfa check "$R"
expect 4 "does not run in mode cli" "planner record in cli mode"
rm -f "$TD/session.json" "$RD"/*.json

# ---- (24) merge check and summary in cli mode ---------------------------------------------------
case_mark "(24) merge check and summary in cli mode"
MC="bash .claude/lib/team-merge-check.sh"
mkrec cli "$C1"; merge_at "$C1"
run "$MAIN" $MC alfa
expect 0 "VERDICT: ok" "merge-check in cli mode"
commit_file late.txt late
C2="$(git -C "$CLONE" rev-parse HEAD)"; git -C "$CLONE" push --quiet origin "$BR"
run "$MAIN" $MC alfa
expect 3 "is not the cli revision" "merge-check after a push past the cli role"
point "$C1"; unset MERGE_SHA
for role in cli qa wrapup; do
  mkrec "$role" "$C1"
  jq '.attempt = 2' "$RD/$role-1-1.json" > "$RD/$role-2-1.json"
  touch "$RD/$role-2-1.json.accepted"
  jq '.attempt = 3' "$RD/$role-1-1.json" > "$RD/$role-3-1.json"
done
printf '## Co zmieniono\nAccepted CLI body.\n## Co to daje\nMniej klikania.\n' > "$RD/cli-2.md"
printf 'UNACCEPTED CLI body\n' > "$RD/cli-3.md"
printf 'PROMPT CLI body\n' > "$RD/cli-2.prompt.md"
touch -t 203001010000 "$RD/cli-3.md" "$RD/cli-2.prompt.md"
run "$MAIN" $TR alfa summary
expect 0 "mode: cli" "summary in cli mode"
has "pr: 8371" "$WORK/out" || fail "cli summary lacks the PR"
has "Accepted CLI body." "$WORK/out" || fail "cli summary ignores the accepted attempt"
grep -Eq 'UNACCEPTED|PROMPT' "$WORK/out" && fail "cli summary picked an unrelated file"
rm -f "$RD/cli-2.md"
run "$MAIN" $TR alfa summary
expect 0 "missing: cli-<n>.md" "cli summary does not fall back to another attempt"
grep -Eq 'UNACCEPTED|PROMPT' "$WORK/out" && fail "missing cli summary fell back"
printf 'UNACCEPTED CLI body\n' > "$RD/cli-2.md"
rm -f "$RD"/cli-*.json.accepted
run "$MAIN" $TR alfa summary
expect 0 "missing: cli-<n>.md" "cli summary without an accepted record"
has 'UNACCEPTED' "$WORK/out" && fail "cli summary shown without an accepted record"
setmode brainstorm; mkrec coder "$C1"
printf 'run: x\nVerdict: ready-with-warnings\nWarnings: one flaky test\nRethink signals: none\n' \
  > "$RD/qa-report-2.md"
printf 'Verdict: UNACCEPTED QA\n' > "$RD/qa-report-3.md"
printf 'Verdict: PROMPT QA\n' > "$RD/qa-report-2.prompt.md"
printf 'target_rev: %s\n## Co zakodowano\nAccepted wrapup body.\n' "$TGT0" > "$RD/wrapup-2.md"
printf 'UNACCEPTED wrapup body\n' > "$RD/wrapup-3.md"
printf 'PROMPT wrapup body\n' > "$RD/wrapup-2.prompt.md"
touch -t 203001010000 "$RD/qa-report-3.md" "$RD/qa-report-2.prompt.md" \
  "$RD/wrapup-3.md" "$RD/wrapup-2.prompt.md"
run "$MAIN" $TR alfa summary
expect 0 "Verdict: ready-with-warnings" "summary in brainstorm mode"
has "Warnings: one flaky test" "$WORK/out" || fail "summary lacks the QA warnings"
has "Accepted wrapup body." "$WORK/out" || fail "summary ignores the accepted wrapup attempt"
grep -Eq 'UNACCEPTED|PROMPT' "$WORK/out" && fail "summary picked an unrelated file"
has "target_rev:" "$WORK/out" && fail "summary leaks the target_rev line"
rm -f "$RD/qa-report-2.md" "$RD/wrapup-2.md"
run "$MAIN" $TR alfa summary
expect 0 "missing: qa-report-<n>.md" "summary names a missing source"
has "missing: wrapup-<n>.md" "$WORK/out" || fail "missing wrapup summary fell back"
grep -Eq 'UNACCEPTED|PROMPT' "$WORK/out" && fail "missing summary fell back"
printf 'Verdict: UNACCEPTED QA\n' > "$RD/qa-report-2.md"
printf 'UNACCEPTED wrapup body\n' > "$RD/wrapup-2.md"
rm -f "$RD"/qa-*.json.accepted "$RD"/wrapup-*.json.accepted
run "$MAIN" $TR alfa summary
expect 0 "missing: qa-report-<n>.md" "summary without accepted records"
has "missing: wrapup-<n>.md" "$WORK/out" || fail "unaccepted wrapup summary shown"
has 'UNACCEPTED' "$WORK/out" && fail "summary shown without accepted records"

# ---- (25) team-next sees the cli PR -------------------------------------------------------------
case_mark "(25) team-next sees the cli PR"
setmode cli; rm -f "$RD"/coder-1-1.json*; pr_w "$C1"
run "$MAIN" bash .claude/lib/team-next.sh alfa AB-795 feature/AB-795-x origin/develop brainstorm
expect 1 "previous PR #8371" "team-next refuses while the cli PR is active"

# ---- (27) old clone without the new files -------------------------------------------------------
case_mark "(27) old clone without the new files"
setmode -; fresh_run alfa-20261006-000004
mv "$CLONE/.claude/lib/team-modes.sh" "$CLONE/.claude/lib/team-validate.sh" "$WORK/"
run "$MAIN" $TR alfa status
expect 0 "mode: brainstorm" "old clone status"
run "$MAIN" $TR alfa stop
expect 0 "stopped" "old clone stop"
: > "$STUB_LOG"
run "$MAIN" $TR alfa
expect 5 "dead attempt 1 of planner" "old clone launch"
mv "$WORK/team-modes.sh" "$WORK/team-validate.sh" "$CLONE/.claude/lib/"
rm -f "$TD/session.json"; setmode brainstorm

# ---- (27b) Herdr: a stage's pane comes from the main checkout's roles.sh place ------------------
case_mark "(27b) Herdr: a stage's pane comes from t"
fresh_run alfa-20261006-000005
for f in roles.sh; do
  rm -f "$WORK/$f.clone"; [ ! -f "$CLONE/.claude/lib/$f" ] || cp "$CLONE/.claude/lib/$f" "$WORK/$f.clone"
  rm -f "$WORK/$f.main"; [ ! -f "$MAIN/.claude/lib/$f" ] || cp "$MAIN/.claude/lib/$f" "$WORK/$f.main"
  printf '#!/usr/bin/env bash\necho "OLD-%s $*" >> "$STUB_LOG"\n' "$f" > "$CLONE/.claude/lib/$f"
  printf '#!/usr/bin/env bash\necho "NEW-%s $*" >> "$STUB_LOG"\n' "$f" > "$MAIN/.claude/lib/$f"
done
: > "$STUB_LOG"
TEAM_SESSION_HOST=herdr STUB_HC_NONAME=1 STUB_HC_STATE=finished run "$MAIN" $TR alfa
grep -qx 'NEW-roles.sh place alfa-planner' "$STUB_LOG" || { cp "$STUB_LOG" "$WORK/out"; fail "(27b) the runner did not place the stage with the main checkout's roles.sh"; }
! grep -q 'OLD-roles.sh' "$STUB_LOG" || { cp "$STUB_LOG" "$WORK/out"; fail "(27b) the clone's roles.sh ran under Herdr"; }
for f in roles.sh; do
  if [ -f "$WORK/$f.clone" ]; then cp "$WORK/$f.clone" "$CLONE/.claude/lib/$f"; else rm -f "$CLONE/.claude/lib/$f"; fi
  if [ -f "$WORK/$f.main" ]; then cp "$WORK/$f.main" "$MAIN/.claude/lib/$f"; else rm -f "$MAIN/.claude/lib/$f"; fi
done
rm -f "$TD/session.json" "$(cd "$MAIN" && pwd -P)/.agents/team/registry/alfa-planner.json"; rm -rf "$TD/lock"

# ---- (29) dashboard folding and the "waiting for you" bar ---- ------------------------------
case_mark "(29) dashboard folding and the waiting f"
CL3="$WORK/claude3"; SUBS="$CL3/s9/subagents"; mkdir -p "$SUBS"
echo '{"type":"assistant","message":{"model":"m"}}' > "$CL3/s9.jsonl"
export TEAM_DASH_PROJECT_DIR="$CL3" TEAM_DASH_SESSION=s9
ago() { epoch_fmt "$(( $(date +%s) - $1 ))" +%Y%m%d%H%M.%S; }
for n in $(seq 1 12); do
  echo '{"type":"assistant","message":{"model":"m","content":[]}}' > "$SUBS/agent-live-$n.jsonl"
done
fin() {  # fin <id> <age secs>
  echo '{"type":"assistant","message":{"model":"m","stop_reason":"end_turn"}}' > "$SUBS/agent-$1.jsonl"
  touch -t "$(ago "$2")" "$SUBS/agent-$1.jsonl"
}
fin fresh 60
for n in $(seq 1 12); do fin "old-$n" "$((7200 + n))"; done
snap "fresh finish beyond the cap" '(.subagents | map({key: .id, value: .}) | from_entries) as $s
  | ($s.fresh.finished_at | type) == "string" and $s["live-1"].finished_at == null
  and $s["old-11"] != null and $s["old-12"] == null
  and (.subagents | map(select(.status != "done")) | length) == 12
  and any(.errors[]; . == "subagents: 1 older finished hidden")'
# Only the snap above reads .subagents: the rest of (29) parses one transcript, not 25. Same parent
# as $CL3, which is where the snapshot finds the clone's transcripts.
CL3S="$WORK/claude3s"; mkdir -p "$CL3S"; cp "$CL3/s9.jsonl" "$CL3S/"; export TEAM_DASH_PROJECT_DIR="$CL3S"
# az_gone <pid file> <label> — the time-boxed stub is gone (pr_timebox kills its process group,
# team-lib.sh pr_timebox); a time box that returned but left the child alive fails here.
az_gone() {
  [ -s "$1" ] || fail "$2: the az call never started"
  for _ in $(seq 1 20); do kill -0 "$(cat "$1")" 2>/dev/null || return 0; sleep 0.1; done
  fail "$2 still running after the snapshot"
}

TEAM='.teams[] | select(.team == "alfa")'
fresh_run alfa-20261006-000005
mkrec wrapup "$BASE"
pr_json false "$BASE"; jq '.status = "completed"' "$STUB_PR" > "$WORK/pc" && mv "$WORK/pc" "$STUB_PR"
snap "merged PR frees the team" "($TEAM | .state == \"free\" and .pr_status == \"completed\")
  and .attention == []"
pr_json false "$BASE"
snap "active PR awaits merge" "($TEAM | .state == \"awaiting_merge\")
  and (.attention | map(select(.kind == \"merge\")) | .[0] | .pr_id == 8371
    and .commands == [\"bash .claude/lib/team-merge-check.sh alfa\", \"/pr-merge 8371\"])"
mv "$STUB_PR" "$WORK/pr.saved"
snap "az failure" "($TEAM | .state == \"pr_unknown\" and .pr_status == \"unknown\")
  and .attention == [] and any(.errors[]; . == \"alfa: PR 8371 status unknown\")"
mv "$WORK/pr.saved" "$STUB_PR"

export TEAM_DASH_CACHE="$WORK/cache1"; mkdir -p "$TEAM_DASH_CACHE"
snap "cache fill" "($TEAM | .state == \"awaiting_merge\")"
: > "$STUB_LOG"
snap "cache hit" "($TEAM | .state == \"awaiting_merge\")"
has "repos pr show" "$STUB_LOG" && fail "cached PR state still called az"
# A slow az is killed at the time box, not waited out. Latency against a same-load control snap:
# margin = time box 1 s + 3 s of load; the stub sleeps 30 s, so waiting it out can never pass, and
# its end marker (written after the sleep) must never appear.
export TEAM_DASH_CACHE="$WORK/cache2c"; mkdir -p "$TEAM_DASH_CACHE"
c0=$(case_now); snap "slow az control" "($TEAM | .state == \"awaiting_merge\")"; c1=$(case_now)
export TEAM_DASH_CACHE="$WORK/cache2"; mkdir -p "$TEAM_DASH_CACHE"
s0=$(case_now)
STUB_AZ_SLEEP=30 TEAM_DASH_PR_SECS=1 STUB_TOUCH="$WORK/az-end" STUB_AZ_PIDFILE="$WORK/az.pid" \
  snap "slow az" "($TEAM | .state == \"pr_unknown\")"
s1=$(case_now)
az_gone "$WORK/az.pid" "slow az"
[ ! -e "$WORK/az-end" ] || fail "slow az ran to its end"
case_under "$s0" "$s1" "$c0" "$c1" 4 \
  || fail "slow az held the snapshot: $s0→$s1 against control $c0→$c1"
grep -qx unknown "$TEAM_DASH_CACHE/pr-alfa-8371" || fail "timeout not cached as unknown"
unset TEAM_DASH_CACHE

mkdir -p "$TD/lock"; echo 999999 > "$TD/lock/pid"; : > "$STUB_LOG"
snap "stale runner is not free" "($TEAM | .runner == \"stale\" and .state == null)"
has "repos pr show" "$STUB_LOG" && fail "a stale runner asked ADO"
rm -rf "$TD/lock" "$RD/wrapup-1-1.json"*

CP3="$WORK/$(. "$SRC/.claude/lib/team-lib.sh" && team_project_slug "$(cd "$CLONE" && pwd -P)")"
mkdir -p "$CP3"; session coder 1 "$BASE"
jq -cn --arg p "You are the coder of team alfa. run \`$RUN_ID\`, attempt \`1\`" \
  '{type: "user", timestamp: "2026-10-03T00:00:00Z", message: {content: $p}}' > "$CP3/c1.jsonl"
T0=$(( $(date +%s) - 100 ))
touch -t "$(epoch_fmt "$T0" +%Y%m%d%H%M.%S)" "$CP3/c1.jsonl"
echo "$(epoch_fmt -u "$T0" +%Y-%m-%dT%H:%M:%SZ) idle_prompt Claude is waiting" > "$RD/attention"
STUB_TMUX_ALIVE=0 STUB_PANE= snap "question in the same second" 'coder.status == "attention"
  and (.attention[] | select(.kind == "attention") | .tmux == "alfa-coder" and .role == "coder"
    and .text == "waiting for an answer")'
touch -t "$(epoch_fmt "$((T0 + 5))" +%Y%m%d%H%M.%S)" "$CP3/c1.jsonl"
STUB_TMUX_ALIVE=0 STUB_PANE= snap "answered question" 'coder.status == "running" and .attention == []'
mkrec coder "$BASE" blocked
echo "$(epoch_fmt -u "$((T0 + 5))" +%Y-%m-%dT%H:%M:%SZ) idle_prompt Claude is waiting" > "$RD/attention"
STUB_TMUX_ALIVE=0 STUB_PANE= snap "idle on a blocked record" 'coder.status == "blocked"
  and (.attention | map(.kind) == ["blocked"])'
rm -f "$RD/coder-1-1.json"
rm -f "$TD/session.json" "$RD/attention"

mkrec coder "$BASE" blocked
jq '.message = "Which DTO field?"' "$RD/coder-1-1.json" > "$WORK/b" && mv "$WORK/b" "$RD/coder-1-1.json"
snap "blocked record in the bar" '.attention | map(select(.kind == "blocked")) | .[0]
  | .text == "Which DTO field?" and .team == "alfa" and (.commands | index("/start-team alfa"))'
rm -f "$RD/coder-1-1.json"

# ADO can reactivate an abandoned PR, so only `completed` is cached for good.
export TEAM_DASH_CACHE="$WORK/cache3"; mkdir -p "$TEAM_DASH_CACHE"
mkrec wrapup "$BASE"; pr_json false "$BASE"
echo abandoned > "$TEAM_DASH_CACHE/pr-alfa-8371"
touch -t "$(ago 120)" "$TEAM_DASH_CACHE/pr-alfa-8371"
: > "$STUB_LOG"
snap "abandoned → active" "($TEAM | .state == \"awaiting_merge\")"
has "repos pr show" "$STUB_LOG" || fail "an old abandoned cache entry was not rechecked"
echo abandoned > "$TEAM_DASH_CACHE/pr-alfa-8371"; : > "$STUB_LOG"
snap "fresh abandoned cache" "($TEAM | .state == \"free\")"
has "repos pr show" "$STUB_LOG" && fail "a fresh abandoned cache entry still called az"
unset TEAM_DASH_CACHE; rm -f "$RD/wrapup-1-1.json"*

# An approved permission prompt during a long tool run leaves no open question.
session coder 1 "$BASE"; touch -t "$(epoch_fmt "$T0" +%Y%m%d%H%M.%S)" "$CP3/c1.jsonl"
echo "$(epoch_fmt -u "$T0" +%Y-%m-%dT%H:%M:%SZ) permission_prompt Claude needs your permission" \
  > "$RD/attention"
STUB_TMUX_ALIVE=0 STUB_PANE= snap "permission_prompt skipped" 'coder.status == "running"
  and .attention == []'

# Role-card commands no longer follow the pane (the screen sender is retired): a run without a
# per-run TeamLead offers the stage's window and /start-team, whatever the pane shows.
echo "$(epoch_fmt -u "$T0" +%Y-%m-%dT%H:%M:%SZ) idle_prompt Claude is waiting" > "$RD/attention"
ACT='coder.actions == ["bash .claude/lib/session-host.sh hint alfa-coder", "/start-team alfa"]'
STUB_TMUX_ALIVE=0 STUB_PANE= snap "a question offers the window, no sender" "coder.status == \"attention\" and $ACT"
printf 'Bash command\nDo you want to proceed?\n❯ 1. Yes\n  2. No\n' > "$WORK/pane-prompt"
STUB_TMUX_ALIVE=0 STUB_PANE="$WORK/pane-prompt" snap "a prompt offers the same, no yes/no" "$ACT"
rm -f "$TD/session.json" "$RD/attention"

# Finished = the mode's last role: a failed wrapup line must not let qa pass for the last role.
mkrec qa "$BASE"; mkrec wrapup "$BASE"
jq '.attempt = "x"' "$RD/wrapup-1-1.json" > "$WORK/w" && mv "$WORK/w" "$RD/wrapup-1-1.json"
: > "$STUB_LOG"
snap "failed last role is not finished" '(.teams[] | select(.team == "alfa") | .state == null)
  and any(.errors[]; . == "alfa/wrapup: failed")'
has "repos pr show" "$STUB_LOG" && fail "a team without its last role asked ADO"
rm -f "$RD"/qa-1-1.json* "$RD"/wrapup-1-1.json*

# One hung ADO costs one timeout per snapshot, not one per finished team: the same kill proof and
# same-load control as the slow az above (margin = time box 1 s + 3 s of load).
pr2() {  # pr2 <dir> — pr_state for two finished teams in one snapshot-like subshell → $WORK/out
  ( W="$1"; mkdir -p "$W"; : > "$W/errors"; NOW="$(date -u +%s)"
    err() { printf '%s\n' "$*" >> "$W/errors"; }
    age() { echo $(( NOW - $(file_mtime "$1") )); }
    . "$CLONE/.claude/lib/team-lib.sh"; . "$CLONE/.claude/lib/team-pr-state.sh"
    cd "$CLONE"; export TEAM_DASH_PR_SECS=1
    pr_state "$CLONE" alfa 8371; pr_state "$CLONE" beta 8372 ) > "$WORK/out" 2>&1
}
c0=$(case_now); pr2 "$WORK/w5c"; c1=$(case_now)
: > "$STUB_LOG"
s0=$(case_now)
STUB_AZ_SLEEP=30 STUB_TOUCH="$WORK/az-end2" STUB_AZ_PIDFILE="$WORK/az2.pid" pr2 "$WORK/w5"
s1=$(case_now)
[ "$(tr '\n' ' ' < "$WORK/out")" = "unknown unknown " ] || fail "pr_state after a timeout"
[ "$(grep -c 'repos pr show' "$STUB_LOG")" = 1 ] || fail "az called again after a timeout"
az_gone "$WORK/az2.pid" "hung ADO"
[ ! -e "$WORK/az-end2" ] || fail "hung ADO ran to its end"
case_under "$s0" "$s1" "$c0" "$c1" 4 \
  || fail "hung ADO held two teams: $s0→$s1 against control $c0→$c1"
has "beta: PR 8372 skipped" "$WORK/w5/errors" || fail "skipped PR not reported"
# Second, cheap proof well inside the stubs' 30 s: neither killed az reached its end marker.
[ ! -e "$WORK/az-end" ] && [ ! -e "$WORK/az-end2" ] || fail "a killed az wrote its end marker later"
unset TEAM_DASH_PROJECT_DIR TEAM_DASH_SESSION

# ---- (28) static checks -------------------------------------------------------------------------
case_mark "(28) static checks"
[ "$(wc -l < "$SRC/.claude/lib/team-run.sh")" -lt 500 ] || fail "team-run.sh reached 500 lines"
for f in "$SRC"/.claude/lib/team-snapshot-*.sh; do
  [ "$(wc -l < "$f")" -lt 500 ] || fail "$(basename "$f") reached 500 lines"
done
for p in planner planner-quick cli; do
  bad="$(grep -o '{{[A-Z_]*}}' "$SRC/.claude/team/prompts/$p.md" | sort -u \
    | grep -vxE '\{\{(TEAM|TICKET|BRANCH|LINE|BASE_SHA|RUN|ATTEMPT|PLAN|SPEC|PR|ORG_URL|QA_REPORT|BUILD_CHECK|TEST_GATE|TRACKER_READ|TRACKER_WRAPUP|TRACKER_TASK|PR_HOST_KIND|PR_HOST|PR_CREATE|PR_CREATE_READY|PR_PUBLISH|PR_BODY_GET|PR_BODY_SET|PR_TOOL|GATES_NOTE|RUN_DIR|ROUND|REWORK|ORIGIN_TICKET)\}\}' || true)"
  [ -z "$bad" ] || fail "$p prompt has unrendered keys: $bad"
done
[ "$(wc -l < "$SRC/.agents/reference/team-mode.md")" -le 500 ] \
  || fail "team-mode.md over 500 lines"

# ---- (30) accepted QA launches the actual wrapup prompt ---------------------------------
case_mark "(30) accepted QA launches the actual wra"
setmode brainstorm; fresh_run alfa-20261006-000005
WRAP_REV="$(git -C "$CLONE" rev-parse HEAD)"
for role in planner coder qa; do mkrec "$role" "$WRAP_REV"; done
jq '.artifacts = [".agents/plans/done/accepted.md"]' "$RD/coder-1-1.json" > "$WORK/coder"
mv "$WORK/coder" "$RD/coder-1-1.json"
# A prior attempt accepted B/create-1; attempt 2 must retain that mapping, even if A is now listed.
jq -n --arg marker "[wrapup $RUN_ID create-1]" \
  '{drafts: {"create-1": {accepted: true, summary: "B", parent: "AB-780", uploads: [],
    marker: $marker, description: ("B draft\n" + $marker)}},
    intents: {"create-1": {state: "done", draft_id: "create-1", issue_key: "AB-901"}}}' \
  > "$RD/wrapup-state.json"
cp "$RD/wrapup-state.json" "$WORK/wrapup-state"
# A follow-up clone: the wrapup is handed its chain line as a rendered constant (#86).
jq '.parent_ticket = "AB-760" | .origin_ticket = "AB-700"' "$TD/team.json" > "$WORK/tj" && mv "$WORK/tj" "$TD/team.json"
: > "$STUB_LOG"
run "$MAIN" $TR alfa
expect 5 "dead attempt 2 of wrapup" "wrapup launch retries then stops with stubbed Claude"
WP="$RD/wrapup-1.prompt.md"
has "wrapup of team alfa working on AB-793" "$WP" || fail "wrapup lacks team/ticket context"
has "plan \`.agents/plans/done/accepted.md\`, PR \`8371\`" "$WP" || fail "wrong wrapup inputs"
has ".agents/team/runs/$RUN_ID/qa-report-1.md" "$WP" || fail "wrapup lacks accepted QA context"
! grep -q '{{[A-Z_]*}}' "$WP" || fail "wrapup has unrendered placeholders"
for rule in 'Fetch AB-793 with `fields="parent"`' 'issuetype.name == "Epic"' \
  'Never use the run' 'parent Epic: <key> — <summary>' \
  'Show that full dry-run once before the question.' \
  ".agents/team/runs/$RUN_ID/wrapup-1.md" \
  'A choice accepts exactly the displayed, saved draft' \
  'no second dry-run and no "Tworzę? [y/n/edit]"' \
  'separate pending intent' 'read-only issue inspection' \
  'a `done` creation is never repeated' 'Re-read the active sprint' \
  '.agents/memory/domain/jira.md'; do
  has "$rule" "$WP" || fail "rendered wrapup lacks rule: $rule"
done
has "[wrapup $RUN_ID <op>-<n>]" "$WP" || fail "wrapup lost the recovery marker"
has 'Follow-up of AB-793 · origin AB-700' "$WP" || fail "wrapup lacks the rendered follow-up line"
WP2="$RD/wrapup-2.prompt.md"
has 'attempt `2`' "$WP2" || fail "runner did not render retry attempt 2"
for rule in ".agents/team/runs/$RUN_ID/wrapup-state.json" \
  'Reuse saved accepted drafts and markers verbatim' 'never regenerate or renumber them' \
  'Recommendation numbers are display' 'stable intent id → issue key mapping' \
  'No new/unaccepted recommendations → step 8 for saved accepted work still unfinished' \
  'final line equals the exact saved marker'; do
  has "$rule" "$WP2" || fail "attempt 2 wrapup lacks recovery rule: $rule"
done
cmp -s "$WORK/wrapup-state" "$RD/wrapup-state.json" || fail "runner rewrote accepted B/create-1"
for p in .claude/team/prompts/wrapup.md .claude/skills/jira/SKILL.md \
  .agents/reference/team-mode.md \
  .claude/lib/tests/team-smoke-3.sh; do
  [ "$(wc -l < "$SRC/$p")" -le 500 ] || fail "$p exceeds 500 lines"
done

echo "team-smoke-3: OK"
