#!/usr/bin/env bash
# Offline contract test of the merge policy answer of /setup:start Q7 and its one writer in
# /setup:teams: extracts the shipped blocks from the command files (the program under
# `# setup-teams:merge-policy`, the --rerun mode write `# setup-teams:mode-write`, the A.3 profile
# write `# setup-start:profile-write`, the step 9 ask-rule calculation `# setup-start:ask-rules`),
# runs them on fixture profiles the way the commands run them and compares whole profiles; then
# literal checks of the screens and reports. Nothing touches this checkout's profile or settings.
#
# Usage: bash .claude/lib/tests/setup-team-merge-contract-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"

START=.claude/commands/setup/start.md
TEAMS=.claude/commands/setup/teams.md
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
FAILS=()
N=0
check() {  # check <rc> <case>
  N=$((N + 1))
  if [ "$1" -eq 0 ]; then echo "PASS $2"; else echo "FAIL [$2]"; FAILS+=("$2"); fi
}
finish() {
  [ "${#FAILS[@]}" -eq 0 ] || exit 1
  echo "setup-team-merge-contract-test: OK ($N checks)"
  exit 0
}
has() { grep -qF -- "$2" "$ROOT/$1"; }
line_after() {  # line_after <file> <ERE> <after> → first matching line number > <after>
  grep -nE -- "$2" "$ROOT/$1" 2>/dev/null | cut -d: -f1 | awk -v a="$3" '$1 > a { print; exit }'
}
section() {  # section <file> <start ERE> <end ERE | $> → the lines from the start to before the end
  local a b
  a="$(line_after "$1" "$2" 0)"; [ -n "$a" ] || return 1
  if [ "$3" = '$' ]; then sed -n "${a},\$p" "$ROOT/$1"; return 0; fi
  b="$(line_after "$1" "$3" "$a")"; [ -n "$b" ] || return 1
  sed -n "${a},$((b - 1))p" "$ROOT/$1"
}
# extract <file> <marker> <out> → the marker line and the lines after it up to the next bare fence
extract() {
  [ -f "$ROOT/$1" ] || return 1
  grep -qxF -- "$2" "$ROOT/$1" || return 1
  awk -v m="$2" '$0 == m { f = 1 } f && $0 == "```" { exit } f { print }' "$ROOT/$1" > "$3"
  [ "$(wc -l < "$3")" -gt 1 ]
}
eqj() { [ "$(printf '%s\n' "$1" | jq -S .)" = "$(printf '%s\n' "$2" | jq -S .)" ]; }

# ---- case 1: the blocks exist (everything else runs them) ----
C1="both command files and the program marker are present"
ok=0
extract "$TEAMS" '# setup-teams:merge-policy' "$W/policy.jq" || ok=1
extract "$TEAMS" '# setup-teams:mode-write' "$W/mode.sh" || ok=1
extract "$START" '# setup-start:profile-write' "$W/write.sh" || ok=1
extract "$START" '# setup-start:ask-rules' "$W/ask.jq" || ok=1
OWN="$(sed -n 's/.*The `workflow` keys A\.3 owns — `\([^`]*\)`.*/\1/p' "$ROOT/$START" 2>/dev/null | head -n 1)"
[ -n "$OWN" ] || ok=1
OWN="$(printf '%s' "$OWN" | jq -Rc 'split(" ") | map(select(. != ""))' 2>/dev/null)" || ok=1
check "$ok" "$C1"
[ "$ok" -eq 0 ] || finish

# ---- fixtures and runners ----
INSTALLED='{"schema":1,"workflow":{"preset":"feature-branch","team_merge":"confirm","tracker_comments":true},"teams":{"tracker":"github","trunk":"main","policy":{"sensitive_paths":["src/pay/**"],"pr":{"self_approve":false}},"custom":{"k":1}},"ba":{"x":1}}'
FRESH='{"schema":1,"workflow":{"preset":"feature-branch"}}'
DQ() { printf '{"workflow":{"preset":"feature-branch","team_merge":"%s"},"commands":{"pr":true}}' "$1"; }
inst() { printf '%s\n' "$INSTALLED" | jq -c "$1"; }
fx() {  # fx <case> <profile json> → a fixture repo root holding the profile and a teams.md copy
  local d="$W/$1"
  mkdir -p "$d/.claude/commands/setup"
  printf '%s\n' "$2" > "$d/.claude/project-profile.json"
  cp "$ROOT/$TEAMS" "$d/$TEAMS"
  printf '%s' "$d"
}
prof() { cat "$1/.claude/project-profile.json"; }
left() { ls -A "$1/.claude" | grep -q '^\.profile-write\.\|^\.mode-write\.'; }  # 0 = a temp dir is left
prepare() {  # prepare <dir> <derived json> [jira status] → PRC, POUT, PDIR
  printf '%s\n' "$2" > "$1/derived.json"
  POUT="$(cd "$1" && STEP=prepare D=derived.json OWN="$OWN" JIRA_STARTED="${3:-}" bash "$W/write.sh" 2>&1)"
  PRC=$?
  PDIR="$(printf '%s\n' "$POUT" | tail -n 1)"
}
commit() { (cd "$1" && STEP=commit DIR="$2" bash "$W/write.sh") > /dev/null 2>&1; }
start() {  # start <dir> <derived json> [jira status] → SRC (prepare, then Approve and run)
  prepare "$@"
  if [ "$PRC" -ne 0 ]; then SRC=$PRC; return; fi
  commit "$1" "$PDIR"; SRC=$?
}
modewrite() { (cd "$1" && MODE="$2" bash "$W/mode.sh") > /dev/null 2>&1; }
teams() { printf '%s\n' "$1" | jq -c --arg prev "$2" --arg mode "$3" -f "$W/policy.jq"; }
ask() { printf '%s\n' "$1" | jq -c --arg tm "$2" -f "$W/ask.jq"; }

# ---- case 2 ----
ok=0
d="$(fx c2 "$INSTALLED")"; start "$d" "$(DQ policy)"
exp="$(inst '.workflow.team_merge = "policy" | .commands.pr = true | .teams.policy.merge = {"mode":"observe"}')"
[ "$SRC" -eq 0 ] && eqj "$(prof "$d")" "$exp" && ! left "$d" || ok=1
check "$ok" "start: policy with a teams block writes observe and keeps every other key"

# ---- case 3 ----
ok=0
d="$(fx c3 "$FRESH")"; start "$d" "$(DQ policy)"
[ "$SRC" -eq 0 ] && prof "$d" | jq -e '.workflow.team_merge == "policy" and (has("teams") | not)' > /dev/null || ok=1
C3OUT="$(prof "$d")"
check "$ok" "start: policy without a teams block writes the answer only"

# ---- case 4 ----
ok=0
in="$(printf '%s\n' "$C3OUT" | jq -c '.teams = {"tracker":"github","trunk":"main"}')"
out="$(teams "$in" policy "")" || ok=1
eqj "$out" "$(printf '%s\n' "$in" | jq -c '.teams.policy.merge = {"mode":"observe"}')" || ok=1
check "$ok" "teams: first interview turns the saved policy answer into observe"

# ---- case 5 ----
ok=0
for q in confirm auto; do
  d="$(fx "c5$q" "$INSTALLED")"; start "$d" "$(DQ "$q")"
  [ "$SRC" -eq 0 ] && prof "$d" | jq -e '(.teams.policy | has("merge")) | not' > /dev/null || ok=1
done
d="$(fx c5f "$FRESH")"; start "$d" "$(DQ auto)"
[ "$SRC" -eq 0 ] && prof "$d" | jq -e '(.teams.policy.merge // null) == null' > /dev/null || ok=1
check "$ok" "start: confirm and auto write no policy key"

# ---- case 6 ----
ok=0
i=0
for m in '{"mode":"off","rules":{"ci":false}}' '{"mode":"enforce"}'; do
  i=$((i + 1))
  d="$(fx "c6$i" "$(inst ".workflow.team_merge = \"policy\" | .teams.policy.merge = $m")")"
  start "$d" "$(DQ policy)"
  [ "$SRC" -eq 0 ] && eqj "$(prof "$d" | jq -c .teams.policy.merge)" "$m" || ok=1
done
check "$ok" "start: a kept policy answer keeps a mode chosen by setup:teams"

# ---- case 7 ----
ok=0
d="$(fx c71 "$(inst '.workflow.team_merge = "auto" | .teams.policy.merge = {"mode":"off","rules":{"ci":false}}')")"
start "$d" "$(DQ policy)"
[ "$SRC" -eq 0 ] && eqj "$(prof "$d" | jq -c .teams.policy.merge)" '{"mode":"observe","rules":{"ci":false}}' || ok=1
C7OUT="$(prof "$d")"
d="$(fx c72 "$(inst '.workflow.team_merge = "confirm" | .teams.policy.merge = {"mode":"enforce"}')")"
start "$d" "$(DQ policy)"
[ "$SRC" -eq 0 ] && eqj "$(prof "$d" | jq -c .teams.policy.merge)" '{"mode":"observe"}' || ok=1
check "$ok" "start: entering policy always starts in observe"

# ---- case 8 ----
ok=0
d="$(fx c81 "$(inst '.workflow.team_merge = "policy" | .teams.policy.merge = {"mode":"enforce","rules":{"ci":false}}')")"
start "$d" "$(DQ confirm)"
[ "$SRC" -eq 0 ] && eqj "$(prof "$d" | jq -c .teams.policy.merge)" '{"mode":"off","rules":{"ci":false}}' || ok=1
d="$(fx c82 "$(inst '.workflow.team_merge = "policy" | .teams.policy.merge = {"rules":{"ci":false}}')")"
start "$d" "$(DQ auto)"
[ "$SRC" -eq 0 ] && eqj "$(prof "$d" | jq -c .teams.policy.merge)" '{"mode":"off","rules":{"ci":false}}' || ok=1
d="$(fx c83 "$(inst '.workflow.team_merge = "policy"')")"
start "$d" "$(DQ auto)"
[ "$SRC" -eq 0 ] && prof "$d" | jq -e '.teams.policy | has("merge") | not' > /dev/null || ok=1
d="$(fx c84 "$(inst '.workflow.team_merge = "policy" | .teams.policy.merge = {"mode":"enforce"}')")"
start "$d" "$(DQ bogus)"
[ "$SRC" -eq 0 ] && eqj "$(prof "$d" | jq -c .teams.policy.merge)" '{"mode":"enforce"}' || ok=1
check "$ok" "start: policy to confirm sets off and keeps rules"

# ---- case 9 ----
ok=0
d="$(fx c9 "$C7OUT")"; start "$d" "$(DQ policy)"
[ "$SRC" -eq 0 ] && eqj "$(prof "$d")" "$C7OUT" || ok=1
check "$ok" "start: a retry after a stop keeps the written mode"

# ---- case 10 ----
ok=0
d="$(fx c101 "$INSTALLED")"; rm -f "$d/$TEAMS"; cp "$d/.claude/project-profile.json" "$W/c101.before"
prepare "$d" "$(DQ policy)"
[ "$PRC" -eq 3 ] && printf '%s' "$POUT" | grep -qF 'sync the team layer' \
  && cmp -s "$d/.claude/project-profile.json" "$W/c101.before" && ! left "$d" || ok=1
d="$(fx c102 "$INSTALLED")"; printf '# Setup: Teams\nan older copy\n' > "$d/$TEAMS"
cp "$d/.claude/project-profile.json" "$W/c102.before"
prepare "$d" "$(DQ policy)"
[ "$PRC" -eq 3 ] && cmp -s "$d/.claude/project-profile.json" "$W/c102.before" || ok=1
d="$(fx c103 "$(inst '.workflow.team_merge = "policy" | .teams.policy.merge = {"mode":"enforce"}')")"
mv "$d/$TEAMS" "$W/c103.teams.md"; cp "$d/.claude/project-profile.json" "$W/c103.before"
prepare "$d" "$(DQ auto)"
[ "$PRC" -eq 3 ] && cmp -s "$d/.claude/project-profile.json" "$W/c103.before" || ok=1
mv "$W/c103.teams.md" "$d/$TEAMS"
start "$d" "$(DQ auto)"
[ "$SRC" -eq 0 ] && prof "$d" | jq -e '.teams.policy.merge.mode == "off"' > /dev/null || ok=1
d="$(fx c104 "$INSTALLED")"; rm -f "$d/$TEAMS"
start "$d" "$(DQ auto)"
[ "$SRC" -eq 0 ] && prof "$d" | jq -e '.workflow.team_merge == "auto" and (.teams.policy | has("merge") | not)' > /dev/null || ok=1
check "$ok" "start: the setup:teams program missing writes nothing"

# ---- case 11 ----
ok=0
d="$(fx c11 "$(inst '.commands = "x"')")"; cp "$d/.claude/project-profile.json" "$W/c11.before"
prepare "$d" "$(DQ policy)"
[ "$PRC" -ne 0 ] && cmp -s "$d/.claude/project-profile.json" "$W/c11.before" && ! left "$d" || ok=1
check "$ok" "start: a failed transform leaves the profile untouched"

# ---- case 12 ----
ok=0
d="$(fx c12 "$INSTALLED")"; cp "$d/.claude/project-profile.json" "$W/c12.before"
prepare "$d" "$(DQ policy)"; first="$PDIR"
[ "$PRC" -eq 0 ] && cmp -s "$d/.claude/project-profile.json" "$W/c12.before" \
  && jq -e '.teams.policy.merge.mode == "observe"' "$d/$PDIR/candidate.json" > /dev/null || ok=1
prepare "$d" "$(DQ policy)"
[ "$PRC" -eq 0 ] && [ -n "$PDIR" ] && [ "$PDIR" != "$first" ] || ok=1
inst '.ba = {"x":2}' > "$d/.claude/project-profile.json"; cp "$d/.claude/project-profile.json" "$W/c12.changed"
commit "$d" "$first"; rc=$?
[ "$rc" -eq 4 ] && cmp -s "$d/.claude/project-profile.json" "$W/c12.changed" || ok=1
J='{"estimates":true,"commit_drafts":false,"started_status":"In Progress"}'
d="$(fx c12j "$(inst '.jira = {"estimates":true,"commit_drafts":false}')")"
prepare "$d" "$(DQ policy)" "In Progress"
[ "$PRC" -eq 0 ] && eqj "$(jq -c .jira "$d/$PDIR/candidate.json")" "$J" || ok=1
commit "$d" "$PDIR" && eqj "$(prof "$d" | jq -c .jira)" "$J" || ok=1
check "$ok" "start: prepare shows the candidate and writes nothing until commit"

# ---- case 13 ----
ok=0
base="$(inst '.workflow.team_merge = "policy" | .teams.policy.merge = {"mode":"observe","rules":{"ci":false}} | .github = {"repo":"o/r"}')"
for m in off enforce; do
  d="$(fx "c13$m" "$base")"
  modewrite "$d" "$m" && eqj "$(prof "$d")" "$(printf '%s\n' "$base" | jq -c --arg m "$m" '.teams.policy.merge.mode = $m')" || ok=1
done
d="$(fx c13same "$base")"; cp "$d/.claude/project-profile.json" "$W/c13.before"
modewrite "$d" observe && cmp -s "$d/.claude/project-profile.json" "$W/c13.before" || ok=1
modewrite "$d" bogus && ok=1
cmp -s "$d/.claude/project-profile.json" "$W/c13.before" && ! left "$d" || ok=1
# No teams block yet (the first interview has not run): the mode write refuses, nothing written.
d="$(fx c13noteams "$FRESH")"; cp "$d/.claude/project-profile.json" "$W/c13n.before"
modewrite "$d" enforce && ok=1
cmp -s "$d/.claude/project-profile.json" "$W/c13n.before" && ! left "$d" || ok=1
d="$(fx c13new "$INSTALLED")"
modewrite "$d" enforce && eqj "$(prof "$d")" "$(inst '.teams.policy.merge = {"mode":"enforce"}')" || ok=1
check "$ok" "teams: rerun mode switch changes only the mode"

# ---- case 14 ----
ok=0
out="$(teams "$(inst '.workflow.team_merge = "policy" | .teams.policy.merge = {"mode":"obs"}')" policy "")" || ok=1
eqj "$(printf '%s\n' "$out" | jq -c .teams.policy.merge)" '{"mode":"observe"}' || ok=1
check "$ok" "teams: an invalid mode is replaced by observe"

# ---- case 15 ----
ok=0
RULES='["Bash(bash .claude/lib/team-merge-check.sh*)","Bash(bash .claude/lib/team-integrate.sh*)","Bash(bash .claude/lib/team-integrate-lock.sh*)","Bash(bash .claude/lib/team-starter-land.sh*)"]'
set0='{"permissions":{"ask":["Bash(rm *)","Bash(bash .claude/lib/team-integrate.sh*)"],"allow":["x"]}}'
once() { printf '%s\n' "$1" | jq -e --argjson r "$RULES" '.permissions.ask as $a | $a[0] == "Bash(rm *)"
  and all($r[]; . as $x | ([$a[] | select(. == $x)] | length) == 1)' > /dev/null; }
s1="$(ask "$set0" confirm)" && once "$s1" || ok=1
s2="$(ask "$s1" policy)" && printf '%s\n' "$s2" | jq -e '.permissions.ask == ["Bash(rm *)"] and .permissions.allow == ["x"]' > /dev/null || ok=1
s3="$(ask "$s2" confirm)" && once "$s3" || ok=1
check "$ok" "start: step 9 confirm, policy, confirm round trip"

# ---- case 16 ----
ok=0
has "$START" 'Automatically, with a merge policy' && has "$START" '(`confirm` | `auto` | `policy`)' || ok=1
check "$ok" "start: Q7 offers the policy answer"

# ---- case 17 ----
ok=0
s="$(section "$START" '^\*\*Screen 3' '^### A\.3')" && printf '%s\n' "$s" | grep -qF 'Merge policy mode' \
  && printf '%s\n' "$s" | grep -qF '/setup:teams --rerun' || ok=1
s="$(section "$START" '^## Report$' '$')" && printf '%s\n' "$s" | grep -qF 'Merge policy mode' \
  && printf '%s\n' "$s" | grep -qF '/setup:teams --rerun' || ok=1
s="$(section "$TEAMS" '^## Report \(Polish\)' '^## Re-run')" && printf '%s\n' "$s" | grep -qF 'Merge policy mode' \
  && printf '%s\n' "$s" | grep -qF 'enforce' && printf '%s\n' "$s" | grep -qF '/setup:teams --rerun' || ok=1
s="$(section "$TEAMS" '^## Step 5 ' '^### Step 5b')" && printf '%s\n' "$s" | grep -qF -- '--arg prev' \
  && printf '%s\n' "$s" | grep -qF -- '--arg mode' && printf '%s\n' "$s" | grep -qF 'No — mode only' || ok=1
s="$(section "$START" '^\*\*9\. Team merge rules\.\*\*' '^## Phase C')" && printf '%s\n' "$s" | grep -qF 'every approved run' || ok=1
check "$ok" "screens and reports name the mode and the switch to enforce"

finish
