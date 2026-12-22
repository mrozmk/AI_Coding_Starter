#!/usr/bin/env bash
# Offline test for the trunk-writer rule of .claude/hooks/guard-team-verdict.sh: run from the repo
# root. A role session (session.json present) refuses every command naming a trunk writer unless it
# is an inspection form; a clone between stages and the main checkout pass; the verdict rule holds.
set -uo pipefail
H="$PWD/.claude/hooks/guard-team-verdict.sh"; fail=0; pass=0
[ -f "$H" ] || { echo "FAIL hook present"; exit 1; }
echo "PASS hook present"
D=$(mktemp -d); trap 'rm -rf "$D"' EXIT
mkdir -p "$D/role/.agents/team" "$D/between/.agents/team" "$D/main"
echo '{}' > "$D/role/.agents/team/team.json"
echo '{"role":"coder"}' > "$D/role/.agents/team/session.json"
echo '{}' > "$D/between/.agents/team/team.json"

run() { # <fixture> <command> → exit code; stderr in $D/err
  # A file, not a pipe: the hook may exit before reading stdin, and pipefail would report SIGPIPE.
  jq -nc --arg c "$2" '{session_id:"s-test",tool_name:"Bash",tool_input:{command:$c}}' > "$D/payload"
  (cd /tmp && CLAUDE_PROJECT_DIR="$D/$1" TEAM_SESSION_ROLE="${TEAM_SESSION_ROLE:-}" bash "$H") <"$D/payload" 2>"$D/err" >/dev/null
}
expect() { # <rc> <fixture> <stderr text or ""> <command>
  local rc; run "$2" "$4"; rc=$?
  if [ "$rc" = "$1" ] && { [ -z "$3" ] || grep -qF "$3" "$D/err"; }; then
    pass=$((pass + 1)); echo "PASS [$2 → $1] $4"
  else
    echo "FAIL [$2] $4 (rc $rc, expected $1; stderr: $(cat "$D/err"))"; fail=1
  fi
}
SUP="are the Supervisor's"
refused() { expect 2 role "$SUP" "$1"; }
passes() { expect 0 role "" "$1"; }

# --- role session: every non-inspection form is refused
refused 'bash .claude/lib/team-integrate.sh beta'
refused 'bash /abs/x/.claude/lib/team-merge-check.sh beta'
refused 'sh .claude/lib/team-integrate-lock.sh acquire main --owner x'
refused 'TEAM_X=1 bash .claude/lib/team-integrate.sh beta'
refused 'env bash .claude/lib/team-integrate.sh beta'
# role of team A → team B's accepted PR through the wrapper (its child is invisible to a hook)
refused 'cd /main && bash .claude/lib/team-automerge-check.sh alfa'
refused "bash -c 'bash .claude/lib/team-integrate.sh beta'"
refused "/bin/bash -c 'bash .claude/lib/team-integrate.sh beta'"
refused 'echo "$(bash .claude/lib/team-integrate.sh beta)"'
refused 'x=$(bash .claude/lib/team-merge-check.sh beta)'
refused 'bash ".claude/lib/team-integrate.sh" beta'
refused './.claude/lib/team-integrate.sh beta'
refused 'source .claude/lib/team-integrate-lock.sh'
refused "bash -n -c 'bash .claude/lib/team-integrate.sh'"
refused 'bash .claude/lib/team-starter-land.sh alfa'
passes 'cat .claude/lib/team-starter-land.sh'
refused "git -c alias.x='!bash .claude/lib/team-integrate.sh' x"
# a segment without the name runs the script fed by an allowed one
refused 'cat .claude/lib/team-integrate.sh | bash -s beta'
refused 'ls .claude/lib/team-integrate.sh | xargs -I{} bash {} beta'
refused 'bash -n +n .claude/lib/team-integrate.sh beta'
# a quote, backslash or variable hides an option from bash -n; git grep -O runs a pager command
refused 'bash -n "+n" "-c" "bash .claude/lib/team-integrate.sh beta"'
refused 'bash -n \+n .claude/lib/team-integrate.sh beta'
refused 'bash -n $X .claude/lib/team-integrate.sh beta'
refused "git grep -O'bash .claude/lib/team-integrate.sh beta;' -e x -- f"

# --- role session: inspection forms pass
passes 'bash -n .claude/lib/team-integrate.sh'
passes 'cat .claude/lib/team-merge-check.sh'
passes 'grep -n lock .claude/lib/team-integrate.sh'
passes 'git add .claude/lib/team-integrate.sh .claude/lib/team-automerge-check.sh'
passes 'git -C ../AI_Coding_Starter diff .claude/lib/team-integrate.sh'
passes 'git commit -m "fix(team): team-integrate.sh x"'
passes 'bash .claude/lib/team-integrate-lib.sh'
passes 'git status'
passes 'grep -n lock .claude/lib/team-integrate.sh | head -5'

# --- no role session: no-op
expect 0 between "" 'bash .claude/lib/team-integrate.sh beta'
expect 0 main "" 'bash .claude/lib/team-integrate.sh beta'

# --- the overlap review record and its ledger (#394): every clone session, the lead included
OV="are the Supervisor's, from the main checkout"
for f in role between; do
  expect 2 "$f" "$OV" 'bash /x/.claude/lib/team-overlap.sh record alfa --list d --by a --note n'
  expect 2 "$f" "$OV" 'bash .claude/lib/team-overlap.sh record alfa --source a --target b --list d --by a --note n'
  expect 2 "$f" "$OV" 'python3 -I .claude/lib/team_overlap.py record in.json --list d'
  expect 2 "$f" "$OV" 'cat > /m/.agents/team/overlap/alfa-r.json'
  expect 2 "$f" "$OV" 'cp /tmp/f.json /m/.agents/team/overlap'
  expect 2 "$f" "$OV" 'bash .claude/lib/team-overlap.sh check alfa --save-list'
done
expect 2 role "$OV" 'bash team-overlap.sh --starter s record alfa --list d'
# an inspection that names the record form passes; fed to a shell it does not (#394 qa)
for f in role between; do
  expect 0 "$f" "" "grep -n 'team-overlap.sh record' .agents/reference/team-pipeline.md"
  expect 0 "$f" "" 'git commit -m "docs(team): explain team-overlap.sh record"'
  expect 2 "$f" "$OV" "grep -h 'team-overlap.sh record alfa' notes.md | bash"
  expect 2 "$f" "$OV" "grep -c x f; bash -c 'bash team-overlap.sh record alfa --list d'"
done
expect 0 role "" 'bash .claude/lib/team-overlap.sh check alfa'
expect 0 role "" 'bash .claude/lib/team-overlap.sh check alfa --source a --target b'
expect 0 main "" 'bash .claude/lib/team-overlap.sh record alfa --list d --by a --note n'

# --- the merge-policy evaluator and its ledger (#452): the Supervisor's, like the trunk writers
refused 'bash .claude/lib/team-merge-policy.sh alfa'
refused 'python3 -I .claude/lib/team_merge_policy.py evaluate in.json -'
# #453: the gate and the Supervisor's verbs stay out of a role session too
refused 'bash .claude/lib/team-merge-policy.sh alfa answer --text "alfa merge-1 approve"'
refused 'bash .claude/lib/team-merge-policy.sh alfa sent merge-1'
refused 'bash .claude/lib/team-merge-policy.sh alfa --gate integrate --run r'
passes 'cat .claude/lib/team-merge-policy.sh'
passes 'git add .claude/lib/team-merge-policy.sh .claude/lib/team_merge_policy.py'
passes 'bash .claude/lib/tests/team-merge-policy-test.sh'
expect 2 role ".agents/team/merge-policy/" 'cat > /m/.agents/team/merge-policy/alfa-r.json'
expect 2 role ".agents/team/merge-policy/" 'rm -r "/m/.agents/team/merge-policy"'
expect 2 role ".agents/team/merge-policy/" 'ls /m/.agents/team/merge-policy; true'
expect 0 main "" 'bash .claude/lib/team-merge-policy.sh alfa'

# --- the personal level (#639): the developer's file and its writer, from the main checkout only
PL="personal level"
for f in role between; do
  for p in /m/.claude/personal.local.json /m/.claude/Personal.LOCAL.json; do
    expect 2 "$f" "$PL" "printf '{\"level\":4}' > $p"
    expect 2 "$f" "$PL" "cat /tmp/x > $p"
    expect 2 "$f" "$PL" "cat /tmp/x > \"$p\" 2>/dev/null"
    expect 2 "$f" "$PL" "grep level /tmp/x >> $p"
    expect 2 "$f" "$PL" "git mv /tmp/x $p"
    expect 2 "$f" "$PL" "rm $p"
    expect 2 "$f" "$PL" "git -C /m rm -f $p"
    expect 2 "$f" "$PL" "git diff --output=$p a b"
    expect 0 "$f" "" "cat $p"
  done
  expect 2 "$f" "$PL" 'cat /tmp/x 2>/dev/null/../m/.claude/personal.local.json'
  expect 2 "$f" "$PL" 'python3 -I .claude/lib/personal_settings.py set --level 4 --root /m'
  expect 2 "$f" "$PL" 'python3 -I /m/.claude/lib/personal_settings.py --root /m alerts all'
  expect 2 "$f" "$PL" 'python3 -I .claude/lib/personal_settings.py machine --text-file /tmp/t'
  expect 0 "$f" "" 'python3 -I .claude/lib/personal_settings.py show'
  expect 0 "$f" "" 'grep level /m/.claude/personal.local.json 2>/dev/null'
  expect 0 "$f" "" 'grep level /m/.claude/personal.local.json 2>&1 | head -3'
  expect 0 "$f" "" 'git commit -m "feat(setup): keep the level in personal.local.json > never in git; personal_settings.py set writes it"'
  expect 0 "$f" "" 'git add .claude/lib/personal_settings.py'
done
expect 0 main "" 'python3 -I .claude/lib/personal_settings.py set --level 4'
expect 0 main "" 'rm /m/.claude/personal.local.json'

# --- the verdict rule is intact
expect 2 role "not it (refused)" 'TEAM_SESSION_ROLE=TeamLead bash .claude/lib/team-verdict.sh plan approve'

# #584 lead opens an overlap decision by item name
mkdir -p "$D/lead/.agents/team" && git -C "$D/lead" init -q && echo '{}' > "$D/lead/.agents/team/team.json" \
  && echo r1 > "$D/lead/.agents/team/run" && echo '{"run":"r1","session_id":"s-test"}' > "$D/lead/.agents/team/teamlead.json"
C='bash .claude/lib/team-lead.sh decision open beta --source teamlead-notes.md --question "Overlap finding r1 on a ready run" --options "close|merge-with-follow-up" --recommend close --finding 20261211T120000Z-Supervisor-overlap-finding.md'
TEAM_SESSION_ROLE=TeamLead expect 0 lead "" "$C"
expect 2 role "per-run TeamLead" "$C"

echo "passed=$pass"
[ "$fail" = 0 ] || { echo "guard-team-trunk-test: FAILED"; exit 1; }
echo "guard-team-trunk-test: OK"
