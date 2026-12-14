#!/usr/bin/env bash
# per-run TeamLead identity and permission profile: team_lead_caller, the hooks that must not
# take the lead for a stage, the write guard, the materialised profile, the teams.teamlead keys.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/team-smoke-lib.sh"
smoke_init

smoke_team AB-1301 feature/AB-1301-x
L="$SRC/.claude/lib"; H="$SRC/.claude/hooks"
RUN_ID=alfa-20261114-000000; echo "$RUN_ID" > "$TD/run"; RD="$TD/runs/$RUN_ID"; mkdir -p "$RD"
CREAL="$(cd "$CLONE" && pwd -P)"
lead_json() {  # lead_json <run> <session id> [main_root, default $SRC: the checkout lhook runs the guards from]
  jq -n --arg r "$1" --arg s "$2" --arg m "${3-$SRC}" '{run: $r, session_id: $s, main_root: $m}' > "$TD/teamlead.json"
}
caller() {  # caller <sid|""> → RC of team_lead_caller in the clone, as the lead
  set +e; (cd "$CLONE" && . "$L/team-lib.sh" && . "$L/team-lead-lib.sh" && TEAM_SESSION_ROLE=TeamLead team_lead_caller "$1") \
    > "$WORK/out" 2>&1; RC=$?; set -e
}
# Here-strings, not pipes: a hook that exits before reading stdin would give printf EPIPE.
lhook() {  # lhook <hook> <json> — the hook as the lead (role env set), cwd outside the clone; its checkout ($SRC) is the main one
  set +e; CLAUDE_PROJECT_DIR="$CLONE" TEAM_SESSION_ROLE=TeamLead bash "$H/$1" <<<"$2" \
    > "$WORK/out" 2>&1; RC=$?; set -e
}
shook() {  # shook <hook> <json> — the same hook as a stage session
  set +e; CLAUDE_PROJECT_DIR="$CLONE" bash "$H/$1" <<<"$2" > "$WORK/out" 2>&1; RC=$?; set -e
}
write_p() {  # write_p <tool> <path> [sid]
  jq -cn --arg t "$1" --arg p "$2" --arg s "${3-sid-lead}" \
    '{session_id: $s, tool_name: $t, tool_input: {file_path: $p, content: "x"}}'
}

# ---- (a) team_lead_caller ---------------------------------------------------------------------
caller sid-lead; [ "$RC" = 1 ] || fail "(a) caller true without teamlead.json"
lead_json "$RUN_ID" sid-lead
caller sid-lead; [ "$RC" = 0 ] || fail "(a) caller false with a matching sid"
caller ""; [ "$RC" = 0 ] || fail "(a) caller false without a hook sid"
caller sid-other; [ "$RC" = 1 ] || fail "(a) caller true with another sid"
lead_json alfa-old sid-lead; caller sid-lead; [ "$RC" = 1 ] || fail "(a) caller true for another run"
lead_json "$RUN_ID" sid-lead
set +e; (cd "$CLONE" && . "$L/team-lib.sh" && . "$L/team-lead-lib.sh" && TEAM_SESSION_ROLE=coder team_lead_caller sid-lead); RC=$?
set -e; [ "$RC" = 1 ] || fail "(a) caller true without the role env"
echo "team-smoke-20: (a) team_lead_caller OK"

# ---- (b) team-attention.sh --------------------------------------------------------------------
session coder 1 "$BASE"
N='{"session_id": "sid-lead", "notification_type": "permission_prompt", "message": "approve x"}'
lhook team-attention.sh "$N"; expect 0 "" "(b) attention as the lead"
[ ! -s "$RD/attention" ] || fail "(b) a lead notification reached the stage attention file"
shook team-attention.sh "$(jq -c '.session_id = "sid-coder-1"' <<<"$N")"; expect 0 "" "(b) stage"
[ "$(wc -l < "$RD/attention" | tr -d ' ')" = 1 ] || fail "(b) a stage notification wrote no line"
echo "team-smoke-20: (b) attention OK"

# ---- (c) guard-team-memory.sh during the wrapup stage ------------------------------------------
session wrapup 1 "$BASE"
M="$(write_p Write "$CLONE/.agents/memory/decisions.md")"
lhook guard-team-memory.sh "$M"; expect 2 "TeamLead decides memory proposals" "(c) lead refused"
lhook guard-team-memory.sh "$(write_p Write "$CLONE/.agents/memory/decisions.md" sid-stale)"
expect 2 "identity not current" "(c) stale lead refused"
lhook guard-team-memory.sh "$(write_p Write "$CLONE/.agents/memory/decisions.md" "")"
expect 2 "identity not current" "(c) lead without a session_id refused"
shook guard-team-memory.sh "$M"; expect 0 "" "(c) wrapup still writes memory"
S="$(write_p Write "$CLONE/docs/coding-standards.md")"
lhook guard-team-memory.sh "$S"; expect 2 "TeamLead decides memory proposals" "(c) lead refused the standards file"
shook guard-team-memory.sh "$S"; expect 0 "" "(c) wrapup writes the standards file"
session coder 1 "$BASE"
shook guard-team-memory.sh "$M"; expect 2 "wrapup role only" "(c) coder still refused"
shook guard-team-memory.sh "$S"; expect 2 "wrapup role only" "(c) coder refused the standards file"
echo "team-smoke-20: (c) memory guard OK"

# ---- (d) team-record.sh refuses the lead; guard-team-question.sh skips it ----------------------
set +e; (cd "$CLONE" && TEAM_SESSION_ROLE=TeamLead $REC --verdict done) > "$WORK/out" 2>&1; RC=$?
set -e; expect 1 "team-verdict.sh" "(d) record as the lead"
ls "$RD"/coder-*.json >/dev/null 2>&1 && fail "(d) the lead wrote a stage record"
Q2='{"session_id": "sid-lead", "tool_input": {"questions": [{"q": 1}, {"q": 2}]}}'
lhook guard-team-question.sh "$Q2"; expect 0 "" "(d) question guard skips the lead"
shook guard-team-question.sh "$(jq -c '.session_id = "x"' <<<"$Q2")"
expect 0 "" "(d) question guard passes two questions of a stage (the ask channel answers all)"
echo "team-smoke-20: (d) record + question OK"

# ---- (e) guard-teamlead-write.sh ---------------------------------------------------------------
G=guard-teamlead-write.sh
for f in gate-plan-1.md rework-2.md digest.md teamlead-notes.md opinion-1.md acceptance-brief.md \
  blind-check.md r2/acceptance-brief.md r2/gate-acceptance-1.md wrapup-decision-1.md; do
  lhook $G "$(write_p Write "$CLONE/.agents/team/runs/$RUN_ID/$f")"; expect 0 "" "(e) own file $f"
done
lhook $G "$(write_p Edit ".agents/team/runs/$RUN_ID/digest.md")"; expect 0 "" "(e) relative run path"
lhook $G "$(write_p Write "/private/tmp/claude-$(id -u)/s/notes.md")"; expect 0 "" "(e) scratchpad"
# Verdicts, decisions, answers, markers and records belong to the scripts (owner, 2026-11-15).
for f in answers.md decisions/d-1.md asks/a-1.json asks/a-1.answer.json teamlead-plan-1.json closed.json \
  coder-1-1.json.answered coder-1-1.json order-brief.md r2/answers.md attention x.md \
  teamlead-wrapup-1.json wrapup_proposals-1_1.json wrapup-state.json; do
  lhook $G "$(write_p Write "$CLONE/.agents/team/runs/$RUN_ID/$f")"
  expect 2 "verdicts, decisions and answers are written by the scripts" "(e) script-owned $f"
done
: > "$RD/answers.md"; ln -sf "$RD/answers.md" "$RD/gate-plan-9.md"
lhook $G "$(write_p Write "$CLONE/.agents/team/runs/$RUN_ID/gate-plan-9.md")"
expect 2 "written by the scripts" "(e) an own name linked to answers.md"; rm -f "$RD/gate-plan-9.md"
lhook $G "$(write_p Write "$CLONE/src/x.ts")"; expect 2 "writes only its own files" "(e) src refused"
lhook $G "$(write_p Write "$CLONE/.agents/team/runs/$RUN_ID/../escape")"
expect 2 "writes only its own files" "(e) .. escape refused"
lhook $G "$(write_p Write "$CREAL/.agents/team/runs/alfa-old/gate-spec-1.md")"
expect 2 "writes only its own files" "(e) another run refused"
lhook $G "$(jq -cn '{session_id: "sid-lead", tool_name: "NotebookEdit",
  tool_input: {notebook_path: "README.ipynb"}}')"; expect 2 "writes only its own files" "(e) notebook refused"
lhook $G "$(write_p Write "$CLONE/.agents/team/runs/$RUN_ID/x.md" sid-stale)"
expect 2 "identity not current" "(e) stale identity fails closed"
lhook $G "$(write_p Write "$CLONE/.agents/team/runs/$RUN_ID/x.md" "")"
expect 2 "identity not current" "(e) empty session_id fails closed"
lhook $G "$(jq -cn --arg p "$CLONE/.agents/team/runs/$RUN_ID/x.md" \
  '{tool_name: "Write", tool_input: {file_path: $p}}')"
expect 2 "identity not current" "(e) missing session_id fails closed"
lhook $G "$(jq -cn '{session_id: "sid-lead", tool_name: "Read", tool_input: {file_path: "/etc/hosts"}}')"
expect 0 "" "(e) other tools pass"
shook $G "$(write_p Write "$CLONE/src/x.ts" sid-coder-1)"; expect 0 "" "(e) stage passes"
set +e; CLAUDE_PROJECT_DIR="$MAIN" TEAM_SESSION_ROLE=TeamLead bash "$H/$G" \
  <<<"$(write_p Write "$MAIN/src/x.ts")" > "$WORK/out" 2>&1; RC=$?; set -e
expect 0 "" "(e) the global TeamLead in the main checkout is not confined"
echo "team-smoke-20: (e) write guard OK"

# ---- (e2) guard-teamlead-bash.sh: no script-owned file by Bash, no key into a session ------------
G=guard-teamlead-bash.sh; R=".agents/team/runs/$RUN_ID"
ML="$(. "$L/team-lib.sh" && . "$L/team-lead-lib.sh" && team_lead_lib_prefix "$SRC")"  # the lead's tool prefix (the guard's checkout)
bash_p() { jq -cn --arg c "$1" --arg s "${2-sid-lead}" '{session_id: $s, tool_name: "Bash", tool_input: {command: $c}}'; }
while IFS= read -r c; do
  lhook $G "$(bash_p "$c")"; expect 2 "written by the scripts" "(e2) refused: $c"
done <<EOF2
echo x >> $R/answers.md
sed -i s/a/b/ $R/decisions/d-1.md
cp /tmp/v $R/teamlead-plan-2.json
echo '{}' > $R/teamlead-wrapup-1.json
env sh -c 'echo > $R/closed.json'
cat x | tee -a $R/answers.md
python3 -c "open('$R/answers.md','w')"
cd .agents && echo > team/runs/$RUN_ID/answers.md
cd .agents && cd reference && cd ../team/runs/$RUN_ID && echo x > answers.md
echo x > "\$CLAUDE_PROJECT_DIR/$R/answers.md"
sed -i s/x/y/ .claude/hooks/guard-teamlead-bash.sh
bash /tmp/team-answer.sh x > $R/answers.md
bash .claude/lib/team-answer.sh alfa a-1 --allow > $R/answers.md
echo '{}' > $R/asks/a-1.answer.json
bash .claude/lib/costs/runtime-mark.sh stage end prime
bash .claude/lib/costs/runtime-mark.sh stage end prime --session x
bash .claude/lib/costs/runtime-mark.sh session --provider claude --source team-run
bash .claude/lib/costs/runtime-mark.sh stage end prime > .claude/lib/costs/x
sh .claude/lib/costs/runtime-mark.sh stage end prime
python3 .claude/lib/costs/cost.py collect
bash .claude/lib/costs/runtime-mark.sh stage end prime; echo x > .claude/lib/costs/runtime-mark.sh
sed -n 'w /tmp/o' $R/answers.md
sed 's/a/b/w $R/x.md' /tmp/f
sort -o $R/answers.md $R/answers.md
git diff --output=$R/x.md
find $R -name x -delete
cat $R/answers.md > $R/answers.md
wc -l < $R/attention > $R/attention
do rm $R/answers.md
awk '{print > "x"}' $R/answers.md
echo $R/answers.md | xargs rm
ls $R/asks | while read f; do rm "\$f"; done
EOF2
while IFS= read -r c; do
  lhook $G "$(bash_p "$c")"; expect 2 "never" "(e2) key refused: $c"
done <<'EOF2'
tmux send-keys -t alfa-coder Enter
tmux -L x send -t alfa-coder y
tmux paste-buffer -t alfa-coder
tmux send-k -t alfa-coder Enter
tmux paste -t alfa-coder
hc keys t1 enter
hc send t1 yes
hc interrupt t1
bash .claude/lib/session-host.sh keys alfa-coder enter
bash .claude/lib/session-host.sh type alfa-planner yes --enter
bash .claude/lib/session-host.sh send alfa-qa hi
bash .claude/lib/session-host.sh send alfa-wrapup hi
bash .claude/lib/session-host.sh keys alfa-cli enter
EOF2
while IFS= read -r c; do
  lhook $G "$(bash_p "$c")"; expect 0 "" "(e2) allowed: $c"
done <<EOF2
bash ${ML}team-answer.sh alfa a-1 --allow --authority operator --why w --decision $R/decisions/d-1.md
cat $R/asks/a-1.json
bash ${ML}team-verdict.sh plan approve --for $R/planner-1-1.json --ref $R/gate-plan-1.md
cat $R/answers.md
jq . $R/decisions/d-1.md
cd $R && cat digest.md
echo hi > $R/gate-spec-1.md
echo hi > $R/r2/acceptance-brief.md
echo hi > $R/wrapup-decision-1.md
bash ${ML}session-host.sh status alfa-coder
bash ${ML}session-host.sh read alfa-coder --lines 40
bash ${ML}session-host.sh alive alfa-coder
bash ${ML}team-inbox.sh write Supervisor gate --from alfa
bash ${ML}team-inbox.sh --main $MAIN done alfa $MAIN/.agents/team/inbox/alfa/new/20261115T120000Z-Supervisor-collision-answer.md
bash ${ML}team-inbox.sh --main $MAIN list alfa
hc read t1
git status
cd $R; ls -la asks/; echo '--- notes.md'; cat notes.md; ls -la ../../ | head -40
git -C \$W ls-tree -r HEAD -- .claude/team/prompts/qa.md .claude/lib/team-run.sh
sed -n '88,112p' .claude/lib/team-run.sh
R2=$R; cat \$R2/qa-report-1.md; cat \$R2/answers.md
for f in .claude/team/prompts/qa.md .claude/lib/team-run.sh; do cmp \$f /tmp/\$f; done
wc -l < $R/attention
git log --oneline -3 -- .claude/lib/team-run.sh
git show HEAD:.claude/lib/team-run.sh
awk '/x/{print \$1}' $R/notes.md
grep -n foo $R/notes.md | sort | uniq -c
bash -n .claude/hooks/guard-teamlead-bash.sh
EOF2
while IFS= read -r c; do
  lhook $G "$(bash_p "$c")"; expect 2 "only its own team's inbox done" "(e2) inbox refused: $c"
done <<EOF2
bash .claude/lib/team-inbox.sh --main $MAIN done Supervisor $MAIN/.agents/team/inbox/Supervisor/new/x.md
bash .claude/lib/team-inbox.sh done Supervisor x.md
bash .claude/lib/team-inbox.sh --main $MAIN done beta x.md
bash -x $MAIN/.claude/lib/team-inbox.sh --main $MAIN done Supervisor x.md
bash .claude/lib/team-inbox.sh --main $MAIN close-run Supervisor alfa-20261115-120000
EOF2
lhook $G "$(bash_p 'cd "$X" && echo > answers.md')"; expect 2 "cannot be resolved" "(e2) a cd behind a variable"
lhook $G "$(bash_p "sqlcmd -S x -Q 'select 1' -s \$'\\t'")"; expect 2 "ANSI-C escapes" "(e2) the lead's own guard keeps the ANSI-C refusal"
lhook $G "$(bash_p "git status" sid-stale)"; expect 2 "identity not current" "(e2) stale identity fails closed"
shook $G "$(bash_p "echo x >> $R/answers.md" sid-coder-1)"; expect 0 "" "(e2) a stage passes"
# The owning scripts are the main checkout's: the clone spelling naming a runs file is refused, both
# .claude/ trees are protected, and the guard trusts the checkout it runs from.
lhook $G "$(bash_p "bash .claude/lib/team-answer.sh alfa a-1 --text x --authority teamlead --why w > $R/x.md")"
expect 2 "written by the scripts" "(e2) the clone's sender naming a runs file is refused"
lhook $G "$(bash_p "bash .claude/lib/team-verdict.sh plan approve --for $R/planner-1-1.json")"
expect 2 "written by the scripts" "(e2) the clone's team-verdict.sh naming a runs file is refused"
lhook $G "$(bash_p "echo x > $SRC/.claude/lib/team-answer.sh")"; expect 2 "written by the scripts" "(e2) a write into the main checkout's .claude/ is refused"
lead_json "$RUN_ID" sid-lead "$WORK"
lhook $G "$(bash_p "git status")"; expect 2 "main_root differs from the guard's checkout" "(e2) a main_root other than the guard's checkout → identity refusal"
lead_json "$RUN_ID" sid-lead ""
lhook $G "$(bash_p "bash ${ML}team-verdict.sh plan approve --for $R/planner-1-1.json")"; expect 0 "" "(e2) an empty main_root: the guard's own checkout is used"
lead_json "$RUN_ID" sid-lead
# The clone's own copy of the guard (an older profile registered it); the fixture clone carries
# no lead guard, so the copy and its Python libs are added for these cases and removed after.
ADDED=""
for x in "$H/$G" "$L"/*.py; do
  d="$CLONE/.claude/$( [ "$x" = "$H/$G" ] && echo hooks || echo lib )/$(basename "$x")"
  [ -e "$d" ] || { cp "$x" "$d"; ADDED="$ADDED $d"; }
done
chook() {  # chook <json> — the clone's own guard, as the lead
  set +e; CLAUDE_PROJECT_DIR="$CLONE" TEAM_SESSION_ROLE=TeamLead bash "$CLONE/.claude/hooks/$G" <<<"$1" \
    > "$WORK/out" 2>&1; RC=$?; set -e
}
chook "$(bash_p "bash .claude/lib/team-answer.sh alfa a-1 --allow --authority operator --why w --decision $R/decisions/d-1.md")"
expect 0 "" "(e2) the clone-registered guard keeps the clone's scripts (--trust clone)"
chook "$(bash_p "echo x > .claude/lib/team-answer.sh")"; expect 2 "written by the scripts" "(e2) … and still refuses a write into the clone's .claude/"
chook "$(bash_p "echo x > $SRC/.claude/lib/team-answer.sh")"; expect 2 "written by the scripts" "(e2) … and into main_root's .claude/"
for d in $ADDED; do rm -f "$d"; done
set +e; (cd "$CLONE" && python3 -I "$L/team_lead_bash.py" "$CLONE" "$RUN_ID" \
  <<<"bash .claude/lib/team-answer.sh alfa a-1 --allow --decision $R/decisions/d-1.md") > "$WORK/out" 2>&1; RC=$?; set -e
expect 0 "" "(e2) team_lead_bash.py without a main checkout falls back to the clone's lib"
# The lead's bootstrap is a fixed read set, not /prime — so no stage marker to allow above.
BOOT="$(sed -n '/^## Bootstrap/,/^## Every turn/p' "$SRC/.claude/team/prompts/teamlead.md")"
case "$BOOT" in *'Run `/prime`'*) fail "(e2) the lead's bootstrap still runs /prime" ;; esac
case "$BOOT" in *'.agents/memory/project-brief.md'*) ;; *) fail "(e2) the lead's bootstrap does not name the project brief" ;; esac
echo "team-smoke-20: (e2) Bash guard OK"

# ---- (g) materialize ---------------------------------------------------------------------------
mkdir -p "$MAIN/.claude/team/sessions"
cp "$SRC/.claude/team/sessions/TeamLead.settings.json" "$MAIN/.claude/team/sessions/"
jq '.permissions.deny = ["Bash(git rebase*)"] | .permissions.ask = ["Bash(git tag*)"]' \
  "$MAIN/.claude/settings.json" > "$WORK/s" && cp "$WORK/s" "$MAIN/.claude/settings.json"
CLS="$CLONE/.claude/settings.local.json"; [ ! -e "$CLS" ] || cp "$CLS" "$WORK/cls.keep"
jq -n '{permissions: {ask: ["Bash(bash .claude/lib/team-verdict.sh run close*)"]}}' > "$CLS"
run "$MAIN" bash .claude/lib/team-lead.sh materialize alfa
expect 0 "profile TeamLead:" "(g) materialize"
P="$TD/teamlead.settings.json"
MP="$(cd "$MAIN" && pwd -P)"; MLM="$(. "$L/team-lib.sh" && . "$L/team-lead-lib.sh" && team_lead_lib_prefix "$MP")"
jq -e --arg L "$MLM" --arg M "$MP" '._main_lib == $L
  and (.permissions.allow | index("Bash(bash " + $L + "team-answer.sh *)"))
  and ([.permissions.allow[] | select(startswith("Bash(bash .claude/lib/") or startswith("Bash(node .claude/lib/"))] | length == 0)
  and (.permissions.allow | index("Bash(bash " + $L + "team-inbox.sh --main " + $M + " done alfa *)"))
  and ([.permissions.allow[] | select(contains("team-inbox.sh"))] | length == 1)
  and (.permissions.deny | index("Bash(bash .claude/lib/team-answer.sh*)"))
  and (.permissions.deny | index("Bash(bash " + $L + "team-record.sh*)"))
  and (.permissions.deny | index("Bash(bash .claude/lib/team-inbox.sh*)"))
  and (.permissions.ask | index("Bash(bash .claude/lib/team-verdict.sh run close*)"))
  and (.permissions.ask | index("Bash(bash " + $L + "team-verdict.sh run close*)"))
  and (.hooks.PreToolUse[0].hooks[0].command | contains($M + "/.claude/hooks/"))
  and (.hooks.PreToolUse[1].hooks[0].command | contains($M + "/.claude/hooks/"))' "$P" >/dev/null \
  || fail "(g) the materialised profile allows the team tools only by their main-checkout path"
if [ -e "$WORK/cls.keep" ]; then cp "$WORK/cls.keep" "$CLS"; else rm -f "$CLS"; fi
[ "$(ls -l "$P" | cut -c1-10)" = "-rw-------" ] || fail "(g) profile is not mode 600"
jq -e '(.permissions.deny | index("Bash(az repos pr update*)")) and
  (.permissions.deny | index("Bash(git push*)")) and (.permissions.ask | index("Bash(git tag*)"))
  and .env.TEAM_SESSION_ROLE == "TeamLead" and .env.CLAUDE_CODE_PLUGIN_DIRS == ""
  and (.hooks.PreToolUse[0].hooks[0].command | contains("guard-teamlead-write.sh"))
  and .hooks.PreToolUse[1].matcher == "Bash"
  and (.hooks.PreToolUse[1].hooks[0].command | contains("guard-teamlead-bash.sh"))
  and ([.permissions.deny[] | select(. == "Bash(tmux send-keys*)" or . == "Bash(tmux paste-buffer*)"
    or . == "Bash(hc keys*)" or . == "Bash(hc send*)" or . == "Bash(hc interrupt*)"
    or . == "Bash(*session-host.sh keys*)" or . == "Bash(*session-host.sh type*)"
    or . == "Bash(*session-host.sh send *-coder*)")] | length == 8)' "$P" \
  >/dev/null || fail "(g) materialised profile content"
run "$MAIN" python3 -I "$L/session_profile_check.py" "$MAIN" --profiles "$MAIN/.claude/team/sessions" \
  --clone "$CLONE" TeamLead
expect 0 "TeamLead OK" "(g) profile check of the materialised file"
run "$CLONE" bash .claude/lib/team-lead.sh materialize alfa; expect 1 "main checkout" "(g) from a clone"
echo "team-smoke-20: (g) materialize OK"

# ---- (pd) the PR deny list comes from the adapter's facts ---------------------------------------
PF="$MAIN/.claude/project-profile.json"
cp "$PF" "$WORK/prof.keep"
setpf() { jq "$1" "$WORK/prof.keep" > "$PF"; }
hostn() { grep -cE '^(az|gh) ' "$STUB_LOG" || true; }
h0="$(hostn)"
setpf '.teams.pr_provider = "none"'
run "$MAIN" bash .claude/lib/team-lead.sh materialize alfa
expect 0 "profile TeamLead:" "(pd1) pr_provider none materialises an empty PR deny list"
jq -e '[.permissions.deny[] | select(startswith("Bash(gh pr") or startswith("Bash(az repos pr"))] | length == 0' \
  "$TD/teamlead.settings.json" >/dev/null || fail "(pd1) pr_provider none materialises an empty PR deny list: a PR rule"
[ "$(hostn)" = "$h0" ] || fail "(pd1) pr_provider none materialises an empty PR deny list: a host call"
echo "team-smoke-20: (pd1) none OK"

setpf '.teams.pr_provider = "github" | .teams.github = {repo: "acme/widgets"}'
run "$MAIN" bash .claude/lib/team-lead.sh materialize alfa
expect 0 "profile TeamLead:" "(pd3) github materialises both PR deny rules"
jq -e '(.permissions.deny | index("Bash(gh pr merge*)")) and (.permissions.deny | index("Bash(gh pr edit*)"))
  and (.permissions.deny | index("Bash(git push*)")) and (.permissions.deny | index("Bash(az repos pr update*)") | not)' \
  "$TD/teamlead.settings.json" >/dev/null || fail "(pd3) github materialises both PR deny rules: the deny list"
[ "$(hostn)" = "$h0" ] || fail "(pd3) github materialises both PR deny rules: a host call"
echo "team-smoke-20: (pd3) github OK"

setpf '.teams.pr_provider = "gitlab" | .teams.gitlab = {web: {scheme: "https", host: "gitlab.example.com",
  port: 8443}, project: "group/sub/widgets", project_id: 42, merge_mode: "push"}'
run "$MAIN" bash .claude/lib/team-lead.sh materialize alfa
expect 0 "profile TeamLead:" "(g2) a GitLab profile materialises the glab deny rules"
jq -e '(.permissions.deny | index("Bash(glab mr merge*)")) and (.permissions.deny | index("Bash(glab mr update*)"))
  and (.permissions.deny | index("Bash(glab mr accept*)"))
  and (.permissions.deny | index("Bash(git push*)")) and (.permissions.deny | index("Bash(gh pr merge*)") | not)' \
  "$TD/teamlead.settings.json" >/dev/null || fail "(g2) a GitLab profile materialises the glab deny rules: the deny list"
[ "$(hostn)" = "$h0" ] || fail "(g2) a GitLab profile materialises the glab deny rules: a host call"
cp "$WORK/prof.keep" "$PF"
echo "team-smoke-20: (g2) gitlab OK"

setpf '.teams.pr_provider = "bitbucket" | .teams.bitbucket = {workspace: "acme", repo: "widgets",
  repository_uuid: "{11111111-2222-3333-4444-555555555555}"}'
bb0="$(wc -l < "${BB_LOG:-/dev/null}" | tr -d ' ')"
run "$MAIN" bash .claude/lib/team-lead.sh materialize alfa
expect 0 "profile TeamLead:" "(bb) a Bitbucket profile materialises the curl deny rule"
jq -e '(.permissions.deny | index("Bash(curl*api.bitbucket.org*)")) and (.permissions.deny | index("Bash(git push*)"))
  and (.permissions.deny | index("Bash(gh pr merge*)") | not)' \
  "$TD/teamlead.settings.json" >/dev/null || fail "(bb) a Bitbucket profile materialises the curl deny rule: the deny list"
[ "$(hostn)" = "$h0" ] || fail "(bb) a Bitbucket profile materialises the curl deny rule: a host call"
[ "$(wc -l < "${BB_LOG:-/dev/null}" | tr -d ' ')" = "$bb0" ] || fail "(bb) a Bitbucket profile materialises the curl deny rule: a curl call"
cp "$WORK/prof.keep" "$PF"
echo "team-smoke-20: (bb) bitbucket OK"

[ ! -L "$MAIN/.claude/lib" ] || fail "(pd2) the fixture lib dir is a symlink — refusing to write into it"
cp "$TD/teamlead.settings.json" "$WORK/lead-settings.keep"
FB="$MAIN/.claude/lib/team-pr-fixturebad.sh"
printf '%s\n' '#!/usr/bin/env bash' '# team-pr-adapter: fixturebad' \
  'case "${1:-}" in facts) echo '"'"'{"provider":"fixturebad","merge_mode":"push","label":"x"}'"'"' ;; *) exit 2 ;; esac' \
  > "$FB"
setpf '.teams.pr_provider = "fixturebad"'
run "$MAIN" bash .claude/lib/team-lead.sh materialize alfa
[ "$RC" != 0 ] || fail "(pd2) malformed facts keep the previous TeamLead profile: materialize passed"
has "deny" "$WORK/out" || fail "(pd2) malformed facts keep the previous TeamLead profile: no deny refusal"
cmp -s "$TD/teamlead.settings.json" "$WORK/lead-settings.keep" \
  || fail "(pd2) malformed facts keep the previous TeamLead profile: the settings file changed"
rm -f "$FB"
cp "$WORK/prof.keep" "$PF"
echo "team-smoke-20: (pd2) malformed facts OK"

# ---- (g2) materialize refuses the retired global profile ---------------------------------------
LT="$MAIN/.claude/team/sessions/TeamLead.settings.json"
cp "$LT" "$WORK/lead.keep"
rm -f "$TD/teamlead.settings.json"
# The global profile's real rules, abridged: env role TeamLead, no git commit / team-record.sh deny.
jq -n '{env: {TEAM_SESSION_ROLE: "TeamLead"},
  permissions: {allow: ["Read({{CLONES}}/**)", "Bash(bash .claude/lib/team-mail.sh * inbox *)",
                        "Bash(bash .claude/lib/team-lead.sh owns *)"],
                deny: ["Bash(git push*)", "Bash(bash .claude/lib/team-new.sh*)",
                       "Bash(bash .claude/lib/team-integrate.sh*)"],
                ask: ["Bash(cat .env*)"]}}' > "$LT"
run "$MAIN" bash .claude/lib/team-lead.sh materialize alfa
expect 1 "is not the per-run TeamLead profile" "(g2) global profile as shipped"
[ ! -e "$TD/teamlead.settings.json" ] || fail "(g2) a refused materialize wrote the profile"
jq '.permissions.allow -= ["Read({{CLONES}}/**)"]' "$LT" > "$WORK/s" && cp "$WORK/s" "$LT"
run "$MAIN" bash .claude/lib/team-lead.sh materialize alfa
expect 1 "is not the per-run TeamLead profile" "(g2) global profile without the clones read"
[ ! -e "$TD/teamlead.settings.json" ] || fail "(g2) a refused materialize wrote the profile (no clones read)"
cp "$WORK/lead.keep" "$LT"
run "$MAIN" bash .claude/lib/team-lead.sh materialize alfa; expect 0 "profile TeamLead:" "(g2) restored"
echo "team-smoke-20: (g2) global-profile guard OK"

# ---- (h) teams.teamlead profile keys -----------------------------------------------------------
load() {  # load <jq edit> → RC + $WORK/out of the profile load in a scratch root
  mkdir -p "$WORK/p/.claude"; smoke_profile "$1" > "$WORK/p/.claude/project-profile.json"
  set +e; (. "$L/team-profile.sh"; team_profile_load "$WORK/p"
    echo "$TEAM_LEAD_REVISE_LIMIT $TEAM_LEAD_BUDGET_BRAINSTORM" \
      "$TEAM_LEAD_BUDGET_QUICK $TEAM_LEAD_MODEL $TEAM_LEAD_EFFORT" \
      "$(printf '%s' "$TEAM_LEAD_HUMAN_ONLY" | tr '\n' ,)") > "$WORK/out" 2>&1; RC=$?; set -e
}
load .; expect 0 "3 2 1 opus xhigh settings-profiles,prod-ask" "(h) defaults"
echo "PASS (h) TeamLead defaults opus xhigh"
# The removed switch: true is an accepted no-op.
load '.teams.teamlead = {enabled: true, revise_limit: 5, rework_budget: {quick: 0}}
  | .teams.sessions.TeamLead = {model: "claude-fable-5-2"}'
expect 0 "5 2 0 claude-fable-5-2 xhigh" "(h) set values"
echo "PASS (h) model-only profile wins, effort falls back"
load '.teams.teamlead = {enabled: false}'; expect 2 "teams.teamlead.enabled was removed" "(h) enabled false refused"
load '.teams.teamlead.revise_limit = 0'; expect 2 "teams.teamlead.revise_limit" "(h) revise_limit 0"
load '.teams.teamlead.enabled = "yes"'; expect 2 "teams.teamlead.enabled" "(h) enabled not boolean"
load '.teams.teamlead.rework_budget.brainstorm = -1'
expect 2 "teams.teamlead.rework_budget.brainstorm" "(h) negative budget"
load '.teams.teamlead.human_only = []'; expect 2 "teams.teamlead.human_only" "(h) empty human_only"
load '.teams.teamlead = {revise_limit: "garbage"}'
expect 2 "teams.teamlead.revise_limit=garbage must be a positive integer" "(h) bad key refused"
load '.teams.sessions.TeamLead.effort = "huge"'; expect 2 "TeamLead.effort" "(h) bad effort"
echo "team-smoke-20: (h) profile keys OK"

echo "team-smoke-20: OK"
