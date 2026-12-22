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
  mkdir -p "$d/.claude/commands/setup" "$d/.claude/lib"
  printf '%s\n' "$2" > "$d/.claude/project-profile.json"
  cp "$ROOT/$TEAMS" "$d/$TEAMS"
  cp "$ROOT/.claude/lib/team-profile.sh" "$d/.claude/lib/"  # the profile write sources it (core)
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

# ---- case 16b: the recommended answers are trust level 4 (#639) ----
ok=0
# opts <question number> → the option line under that question (the line after its heading)
opts() { awk -v q="$1. **" 'f { print; exit } index($0, q) == 1 { f = 1 }' "$ROOT/$START"; }
[ "$(opts 7)" = "   Automatycznie (Recommended) · Potwierdzam każdy merge · Automatycznie, z polityką merge'a / Automatically (Recommended) · I confirm each merge · Automatically, with a merge policy" ] \
  || { ok=1; echo "  Q7: $(opts 7)"; }
[ "$(opts 12)" = "   Agent, po podglądzie i Create · Deweloper (link i tekst) / Agent, after the preview and Create · Developer (link and text)" ] \
  || { ok=1; echo "  Q12: $(opts 12)"; }
[ "$(opts 13)" = "   Agent, po utworzeniu i wymaganych checkach · Deweloper (\`/pr-merge\` na żądanie) / Agent, after creation and the required checks · Developer (\`/pr-merge\` on request)" ] \
  || { ok=1; echo "  Q13: $(opts 13)"; }
for k in pr_open solo_merge; do
  has "$START" "\`workflow.$k\` (\`false\` | \`true\`); *Agent* is (Recommended) unless a recorded value." || { ok=1; echo "  $k: Agent is not recommended"; }
done
has "$START" '`workflow.pr_open_unasked` (`false` | `true`); *No* is (Recommended) unless a recorded value.' || { ok=1; echo "  Q14 changed"; }
has "$START" '`confirm (default)`' || { ok=1; echo "  the absent-key text changed"; }
section "$START" '^## Report' '$' | grep -qF '/setup:personal' || { ok=1; echo "  the report does not name /setup:personal"; }
jq -e '.workflow.team_merge == "auto"' "$ROOT/.claude/project-profile.json.example" > /dev/null || { ok=1; echo "  example team_merge"; }
check "$ok" "level-4 defaults are the recommended answers"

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

# ---- GitLab: the team merge mode and the gitlab block (#486) ----
GW='{"scheme":"https","host":"gitlab.example.com","port":8443}'
GLPROF="{\"schema\":1,\"git_host\":\"gitlab\",\"git_web\":$GW,\"workflow\":{\"preset\":\"feature-branch\"}}"
gld() {  # gld <gitlab block json | ""> [git_host] [git_web] → the derived keys of a GitLab interview
  local g="${1:+,\"gitlab\":$1}"
  printf '{"workflow":{"preset":"feature-branch"},"commands":{"pr":true},"git_host":"%s","git_web":%s%s}' \
    "${2:-gitlab}" "${3:-$GW}" "$g"
}
GLB="{\"web\":$GW,\"project\":\"group/sub/widgets\",\"merge_mode\":\"push\"}"

# ---- case 18 ----
ok=0
s="$(section "$START" '^   \*\*Asked as one call after Q4' '^\*\*Screen 3')" || ok=1
for t in 'Jak zespoły AI mergują w GitLabie?' 'How do the AI teams merge on GitLab?' 'Push (Recommended)' \
  'Host fast-forward' 'may push to the protected target branch' 'Fast-forward merge'; do
  printf '%s\n' "$s" | grep -qF -- "$t" || ok=1
done
check "$ok" "start: the GitLab merge-mode question names both answers and their prerequisites"

# ---- case 19 ----
ok=0
d="$(fx c19 "$GLPROF")"; start "$d" "$(gld "$GLB")"
[ "$SRC" -eq 0 ] && eqj "$(prof "$d" | jq -c .gitlab)" "$GLB" && ! left "$d" || ok=1
check "$ok" "start: a GitLab platform writes gitlab web, project and merge_mode"

# ---- case 20 ----
ok=0
REC42="$(printf '%s\n' "$GLPROF" | jq -c --argjson b "$GLB" '.gitlab = ($b + {project_id: 42})')"
d="$(fx c20a "$REC42")"; start "$d" "$(gld "$GLB")"
[ "$SRC" -eq 0 ] && prof "$d" | jq -e '.gitlab.project_id == 42 and .gitlab.merge_mode == "push"' > /dev/null || ok=1
d="$(fx c20b "$REC42")"; start "$d" "$(gld "$(printf '%s\n' "$GLB" | jq -c '.project = "group/other"')")"
[ "$SRC" -eq 0 ] && prof "$d" | jq -e '(.gitlab | has("project_id") | not) and .gitlab.project == "group/other"' > /dev/null || ok=1
check "$ok" "start: project_id is kept while web and project are unchanged, dropped when the project changes"

# ---- case 21 ----
ok=0
d="$(fx c21 "$REC42")"; start "$d" "$(gld "" github '{"scheme":"https","host":"github.com","port":null}')"
[ "$SRC" -eq 0 ] && prof "$d" | jq -e 'has("gitlab") | not' > /dev/null || ok=1
check "$ok" "start: a platform change removes the top-level gitlab block"

# ---- case 22 ----
ok=0
KEPT="$(printf '%s\n' "$REC42" | jq -c '.teams = {"tracker":"jira","trunk":"main","pr_provider":"gitlab"}')"
d="$(fx c22 "$KEPT")"; start "$d" "$(gld "" github '{"scheme":"https","host":"github.com","port":null}')"
[ "$SRC" -eq 0 ] && eqj "$(prof "$d" | jq -c .gitlab)" "$(printf '%s\n' "$KEPT" | jq -c .gitlab)" || ok=1
check "$ok" "start: a kept teams.pr_provider=gitlab keeps the top-level block on a platform change"

# ---- case 23 ----
ok=0
TGL="{\"web\":$GW,\"project\":\"group/sub/widgets\",\"project_id\":42,\"merge_mode\":\"host-ff\"}"
FULL="$(printf '%s\n' "$REC42" | jq -c --argjson t "$TGL" '.teams = {"tracker":"jira","trunk":"main","pr_provider":"gitlab",
  "gates":"auto","build_check":"true","test_gate":"none","env_file_required":false,"branch_types":["feat"],
  "required_tools":["git"],"policy":{"sensitive_paths":["src/pay/**"]},"gitlab":$t}')"
d="$(fx c23 "$FULL")"
printf '%s\n' '#!/usr/bin/env bash' '# team-pr-adapter: gitlab' 'exit 0' > "$d/.claude/lib/team-pr-gitlab.sh"
NOMODE="$(printf '%s\n' "$GLB" | jq -c 'del(.merge_mode)')"
start "$d" "$(gld "$NOMODE")"
[ "$SRC" -eq 0 ] && prof "$d" | jq -e '.gitlab.merge_mode == "push" and .teams.gitlab.merge_mode == "host-ff"' > /dev/null || ok=1
m="$(cd "$d" && bash -c '. .claude/lib/team-profile.sh; team_profile_load "$PWD"; printf %s "$TEAM_GL_MERGE_MODE"' 2>&1)"
[ "$m" = host-ff ] || ok=1
check "$ok" "start: with teams.gitlab the candidate keeps the effective merge mode"

# ---- case 24 ----
ok=0
s="$(section "$START" '^\*\*Screen 3' '^### A\.3')" && printf '%s\n' "$s" | grep -qF 'change the team merge mode with' || ok=1
s="$(section "$START" '^With a kept `teams` block' '^---')" \
  && printf '%s\n' "$s" | grep -qF 'change `teams.pr_provider` with `/setup:teams`' || ok=1
check "$ok" "start: Screen 3 names the /setup:teams step for a kept GitLab team"
ok=0
s="$(section "$START" '^With a kept `teams` block' '^---')" \
  && printf '%s\n' "$s" | grep -qF 'read the project id again with `/setup:teams --rerun`' || ok=1
grep -qF 'read the project id again with `/setup:teams --rerun`), when Screen 3 listed them' "$START" || ok=1
check "$ok" "start: a kept team whose GitLab address or project changed is told to read the project id again"

# ---- case 25 ----
ok=0
d="$(fx c25 "$FULL")"; cp "$d/.claude/project-profile.json" "$W/c25.before"
GW9='{"scheme":"https","host":"gitlab.example.com","port":9443}'
B9="$(printf '%s\n' "$NOMODE" | jq -c --argjson w "$GW9" '.web = $w')"
prepare "$d" "$(gld "$B9" gitlab "$GW9")"
[ "$PRC" -eq 3 ] \
  && printf '%s' "$POUT" | grep -qF 'git_web https://gitlab.example.com:9443 differs from teams.gitlab.web https://gitlab.example.com:8443' \
  && cmp -s "$d/.claude/project-profile.json" "$W/c25.before" && ! left "$d" || ok=1
check "$ok" "start: a git_web change that conflicts with a kept teams.gitlab is refused before the write"

# ---- case 26 ----
ok=0
s="$(section "$TEAMS" '^## Step 5 ' '^### Step 5b')" || ok=1
for t in 'teams.gitlab' 'effective' '# setup-teams:gitlab-project-id' '# setup-teams:gitlab-write' \
  'never write half a block' "needs an origin (fetch and push URL) on the block's host and project"; do
  printf '%s\n' "$s" | grep -qF -- "$t" || ok=1
done
check "$ok" "teams: Step 5 names the GitLab blocks and the origin requirement"

# ---- case 27: the project-id block, on fixture repos with a recording glab ----
ok=0
extract "$TEAMS" '# setup-teams:gitlab-project-id' "$W/pid.sh" || ok=1
mkdir -p "$W/glbin"
cat > "$W/glbin/glab" <<'STUB'
#!/usr/bin/env bash
echo "glab $*" >> "$GLAB_LOG"
case "${1:-} ${2:-} ${3:-}" in
  "config get api_host") echo "${GLAB_API_HOST-gitlab.example.com:8443}"; exit 0 ;;
  "config get api_protocol") echo https; exit 0 ;;
  "config get subfolder") echo ""; exit 0 ;;
  "config get skip_tls_verify") echo ""; exit 0 ;;
esac
[ "${1:-}" = api ] || exit 1
printf '%s\n' "${GLAB_PROJECT_JSON-}"
exit "${GLAB_API_RC-0}"
STUB
chmod +x "$W/glbin/glab"
export GLAB_LOG="$W/glab.log"
GL_SSH=ssh://git@gitlab.example.com:2222/group/sub/widgets.git
GL_HTTPS=https://gitlab.example.com:8443/group/sub/widgets.git
PJ="{\"id\":42,\"ssh_url_to_repo\":\"$GL_SSH\",\"http_url_to_repo\":\"$GL_HTTPS\"}"
glrepo() {  # glrepo <name> <fetch url> [extra push url…] → a fixture repo with the core files
  local r="$W/$1" u
  mkdir -p "$r/.claude/lib" "$r/.claude/hooks/lib"
  git -C "$r" init -q
  git -C "$r" remote add origin "$2"
  shift 2
  if [ $# -gt 0 ]; then
    git -C "$r" remote set-url --add --push origin "$(git -C "$r" remote get-url origin)"
    for u in "$@"; do git -C "$r" remote set-url --add --push origin "$u"; done
  fi
  cp "$ROOT/.claude/lib/git_origin.py" "$ROOT/.claude/lib/team-profile.sh" "$r/.claude/lib/"
  cp "$ROOT/.claude/hooks/lib/git_address.py" "$r/.claude/hooks/lib/"
  printf '%s\n' '#!/usr/bin/env bash' '# team-pr-adapter: gitlab' 'exit 0' > "$r/.claude/lib/team-pr-gitlab.sh"
  printf '%s' "$r"
}
pid() {  # pid <repo> [VAR=value…] → PRC, POUT (stdout only); the glab log is reset first
  local r="$1"; shift
  : > "$GLAB_LOG"
  POUT="$(cd "$r" && env PATH="$W/glbin:$PATH" GL_SCHEME=https GL_HOST=gitlab.example.com GL_PORT=8443 \
    GL_PROJECT=group/sub/widgets GLAB_PROJECT_JSON="$PJ" "$@" bash "$W/pid.sh" 2> "$W/pid.err")"
  PRC=$?
}
apis() { grep -c '^glab api' "$GLAB_LOG"; }
r="$(glrepo pid-ok "$GL_SSH")"
pid "$r" GL_SCHEME=http
[ "$PRC" -eq 2 ] && [ ! -s "$GLAB_LOG" ] || ok=1
ro="$(glrepo pid-other ssh://git@other.example.com:2222/group/sub/widgets.git)"
pid "$ro"
[ "$PRC" -eq 2 ] && [ "$(apis)" = 0 ] || ok=1
pid "$r" GLAB_API_HOST=gitlab.example.com:9443
[ "$PRC" -eq 2 ] && [ "$(apis)" = 0 ] || ok=1
pid "$r"
[ "$PRC" -eq 0 ] && [ "$POUT" = 42 ] && [ "$(apis)" = 1 ] \
  && grep '^glab api' "$GLAB_LOG" | grep -qF 'projects/group%2Fsub%2Fwidgets' \
  && grep '^glab api' "$GLAB_LOG" | grep -qF -- '--hostname gitlab.example.com' \
  && ! grep '^glab api' "$GLAB_LOG" | grep -qE -- ' -f | -F |--method' || ok=1
pid "$r" "GLAB_PROJECT_JSON=$(printf '%s\n' "$PJ" | jq -c '.ssh_url_to_repo = "ssh://git@gitlab.example.com:2223/group/sub/widgets.git"')"
[ "$PRC" -eq 2 ] && [ -z "$POUT" ] || ok=1
rh="$(glrepo pid-https "$GL_HTTPS")"
pid "$rh" "GLAB_PROJECT_JSON=$(printf '%s\n' "$PJ" | jq -c '.http_url_to_repo = "https://other.example.com:8443/group/sub/widgets.git"')"
[ "$PRC" -eq 2 ] && [ -z "$POUT" ] || ok=1
rp="$(glrepo pid-push "$GL_SSH" ssh://git@gitlab.example.com:2223/group/sub/widgets.git)"
pid "$rp"
[ "$PRC" -eq 2 ] && [ -z "$POUT" ] || ok=1
for j in '{"ssh_url_to_repo":"x"}' '{"id":0}'; do
  pid "$r" "GLAB_PROJECT_JSON=$j"
  [ "$PRC" -eq 4 ] && [ -z "$POUT" ] || ok=1
done
pid "$r" GLAB_API_RC=1
[ "$PRC" -eq 4 ] && [ -z "$POUT" ] || ok=1
pid "$ro" GL_SKIP_READ=1
[ "$PRC" -eq 2 ] || ok=1
check "$ok" "teams: the project-id block reads one GET only after both bindings and checks the advertised URL"

# ---- case 28: the write block edits the effective GitLab block only ----
ok=0
extract "$TEAMS" '# setup-teams:gitlab-write' "$W/glw.jq" || ok=1
G="{\"web\":$GW,\"project\":\"group/sub/widgets\",\"project_id\":42,\"merge_mode\":\"push\"}"
glw() { printf '%s\n' "$1" | jq -c --argjson g "$G" -f "$W/glw.jq"; }
in='{"schema":1,"teams":{"tracker":"jira","gitlab":{"project":"a/b"}},"gitlab":{"x":1},"ba":{"y":2}}'
eqj "$(glw "$in")" "$(printf '%s\n' "$in" | jq -c --argjson g "$G" '.teams.gitlab = $g')" || ok=1
in='{"schema":1,"teams":{"tracker":"jira"},"gitlab":{"project":"a/b","x":1},"ba":{"y":2}}'
eqj "$(glw "$in")" "$(printf '%s\n' "$in" | jq -c --argjson g "$G" '.gitlab = (.gitlab + $g)')" || ok=1
for in in '{"schema":1,"teams":{"tracker":"jira"},"ba":{"y":2}}' '{"schema":1}'; do
  out="$(glw "$in")" || ok=1
  eqj "$out" "$(printf '%s\n' "$in" | jq -c --argjson g "$G" '.teams.gitlab = $g')" \
    && printf '%s\n' "$out" | jq -e 'has("gitlab") | not' > /dev/null || ok=1
done
check "$ok" "teams: the write block edits the effective GitLab block only"

# ---- case 29 ----
ok=0
RECR="$(printf '%s\n' "$GLPROF" | jq -c '.git_web = {"scheme":"https","host":"gitlab.example.com","port":null}
  | .gitlab = {"web":{"scheme":"https","host":"GitLab.Example.com","port":443},"project":"group/sub/widgets","project_id":42,"merge_mode":"push"}')"
W0='{"scheme":"https","host":"gitlab.example.com","port":null}'
B0="$(printf '%s\n' "$GLB" | jq -c --argjson w "$W0" '.web = $w')"
d="$(fx c29a "$RECR")"; start "$d" "$(gld "$B0" gitlab "$W0")"
[ "$SRC" -eq 0 ] && prof "$d" | jq -e '.gitlab.project_id == 42' > /dev/null || ok=1
d="$(fx c29b "$RECR")"; start "$d" "$(gld "$GLB")"
[ "$SRC" -eq 0 ] && prof "$d" | jq -e '.gitlab | has("project_id") | not' > /dev/null || ok=1
check "$ok" "start: project_id survives a representation-only web change"

# ---- case 30 ----
ok=0
s="$(section "$START" '^\*\*Screen 3' '^### A\.3')" \
  && printf '%s\n' "$s" | grep -qF 'A Q2 change re-asks the web-address follow-up' \
  && printf '%s\n' "$s" | grep -qF 'Q10 before the next prepare' || ok=1
check "$ok" "start: a Q2 change on Screen 3 re-asks the web address and the merge mode"

# ---- case 31 ----
ok=0
s="$(section "$TEAMS" '^## Step 5 ' '^### Step 5b')" || ok=1
for t in 'teams.bitbucket' '# setup-teams:bitbucket-uuid' '# setup-teams:bitbucket-write' 'BITBUCKET_TEAM_TOKEN' \
  'repository access token' 'never the /pr-comments variables' 'team merges on Bitbucket are closed until #496' \
  'teams.starter_root is not supported with pr_provider=bitbucket' \
  '`bitbucket` needs an origin (fetch and push URL) on `bitbucket.org/<workspace>/<repo>`'; do
  printf '%s\n' "$s" | grep -qF -- "$t" || ok=1
done
check "$ok" "teams: Step 5 names the Bitbucket blocks and the credential lines"

# ---- case 32: the uuid block, on fixture repos with a recording curl ----
ok=0
extract "$TEAMS" '# setup-teams:bitbucket-uuid' "$W/bbu.sh" || ok=1
mkdir -p "$W/bbbin"
cat > "$W/bbbin/curl" <<'STUB'
#!/usr/bin/env bash
cat > /dev/null
echo "curl $*" >> "$BBC_LOG"
o=""
while [ $# -gt 0 ]; do case "$1" in -o) o="$2"; shift 2 ;; *) shift ;; esac; done
[ -z "$o" ] || printf '%s\n' "${BBC_JSON-}" > "$o"
printf '%s' "${BBC_CODE-200}"
STUB
chmod +x "$W/bbbin/curl"
export BBC_LOG="$W/bbc.log"
BBU='{11111111-2222-3333-4444-555555555555}'
BBJ="{\"uuid\":\"$BBU\",\"full_name\":\"Acme/Widgets\",\"links\":{\"clone\":[{\"name\":\"ssh\",\"href\":\"git@bitbucket.org:acme/widgets.git\"},{\"name\":\"https\",\"href\":\"https://bitbucket.org/acme/widgets.git\"}]}}"
bbrepo() {  # bbrepo <name> <fetch url> → a fixture repo with the core files
  local r="$W/$1"
  mkdir -p "$r/.claude/lib" "$r/.claude/hooks/lib"
  git -C "$r" init -q
  git -C "$r" remote add origin "$2"
  cp "$ROOT/.claude/lib/git_origin.py" "$ROOT/.claude/lib/team-profile.sh" "$r/.claude/lib/"
  cp "$ROOT/.claude/hooks/lib/git_address.py" "$r/.claude/hooks/lib/"
  printf '%s\n' '#!/usr/bin/env bash' '# team-pr-adapter: bitbucket' 'exit 0' > "$r/.claude/lib/team-pr-bitbucket.sh"
  printf '%s' "$r"
}
bbu() {  # bbu <repo> [VAR=value…] → PRC, POUT (stdout only); the curl log is reset first
  local r="$1"; shift
  : > "$BBC_LOG"
  POUT="$(cd "$r" && env -u BITBUCKET_TEAM_EMAIL PATH="$W/bbbin:$PATH" BB_WORKSPACE=acme BB_REPO=widgets \
    BITBUCKET_TEAM_TOKEN=tok-setup BBC_JSON="$BBJ" "$@" bash "$W/bbu.sh" 2> "$W/bbu.err")"
  PRC=$?
}
calls() { wc -l < "$BBC_LOG" | tr -d ' '; }
r="$(bbrepo bbu-ok git@ssh.bitbucket.org:acme/widgets.git)"
ro="$(bbrepo bbu-other git@ssh.bitbucket.org:acme/other.git)"
bbu "$ro"
[ "$PRC" -eq 2 ] && [ "$(calls)" = 0 ] || ok=1
bbu "$r" BITBUCKET_TEAM_TOKEN=
[ "$PRC" -eq 2 ] && [ "$(calls)" = 0 ] || ok=1
bbu "$r"
[ "$PRC" -eq 0 ] && [ "$POUT" = "$BBU" ] && [ "$(calls)" = 1 ] \
  && grep -qF 'https://api.bitbucket.org/2.0/repositories/acme/widgets' "$BBC_LOG" \
  && ! grep -qF tok-setup "$BBC_LOG" || ok=1
bbu "$r" "BBC_JSON=$(printf '%s\n' "$BBJ" | jq -c '.full_name = "acme/other"')"
[ "$PRC" -eq 2 ] && [ -z "$POUT" ] || ok=1
bbu "$r" "BBC_JSON=$(printf '%s\n' "$BBJ" | jq -c '.links.clone[0].href = "git@bitbucket.org:acme/other.git"')"
[ "$PRC" -eq 2 ] && [ -z "$POUT" ] || ok=1
rp="$(bbrepo bbu-port ssh://git@ssh.bitbucket.org:2222/acme/widgets.git)"
bbu "$rp"
[ "$PRC" -eq 2 ] && [ "$(calls)" = 0 ] || ok=1
bbu "$r" BBC_CODE=500
[ "$PRC" -eq 4 ] && [ -z "$POUT" ] || ok=1
bbu "$r" "BBC_JSON=$(printf '%s\n' "$BBJ" | jq -c '.uuid = "{not-a-uuid}"')"
[ "$PRC" -eq 4 ] && [ -z "$POUT" ] || ok=1
check "$ok" "teams: the uuid block reads one GET only after the origin binding and checks the clone link"

# ---- case 33: the write block edits the effective Bitbucket block only ----
ok=0
extract "$TEAMS" '# setup-teams:bitbucket-write' "$W/bbw.jq" || ok=1
B="{\"workspace\":\"acme\",\"repo\":\"widgets\",\"repository_uuid\":\"$BBU\"}"
bbw() { printf '%s\n' "$1" | jq -c --argjson b "$B" -f "$W/bbw.jq"; }
TB='{"tracker":"jira","trunk":"main","pr_provider":"bitbucket","gates":"auto","build_check":"true","test_gate":"none",
  "env_file_required":false,"branch_types":["feat"],"required_tools":["git"],"policy":{"sensitive_paths":["src/pay/**"]}}'
rl="$(bbrepo bbw-load git@ssh.bitbucket.org:acme/widgets.git)"
bbload() {  # bbload <written profile> → the loader's TEAM_BB_* values, one line
  printf '%s\n' "$1" | jq --argjson t "$TB" '.teams = ($t + (.teams // {}))' > "$rl/.claude/project-profile.json"
  (cd "$rl" && bash -c '. .claude/lib/team-profile.sh; team_profile_load "$PWD"
    printf "%s %s %s" "$TEAM_BB_WORKSPACE" "$TEAM_BB_REPO" "$TEAM_BB_UUID"' 2>&1)
}
in='{"schema":1,"teams":{"tracker":"jira","bitbucket":{"workspace":"x"}},"bitbucket":{"y":1}}'
out="$(bbw "$in")" && eqj "$out" "$(printf '%s\n' "$in" | jq -c --argjson b "$B" '.teams.bitbucket = $b')" \
  && [ "$(bbload "$out")" = "acme widgets $BBU" ] || ok=1
in='{"schema":1,"teams":{"tracker":"jira"},"bitbucket":{"workspace":"x","z":1}}'
out="$(bbw "$in")" && eqj "$out" "$(printf '%s\n' "$in" | jq -c --argjson b "$B" '.bitbucket = (.bitbucket + $b)')" \
  && [ "$(bbload "$out")" = "acme widgets $BBU" ] || ok=1
for in in '{"schema":1,"teams":{"tracker":"jira"},"ba":{"y":2}}' '{"schema":1}'; do
  out="$(bbw "$in")" || ok=1
  eqj "$out" "$(printf '%s\n' "$in" | jq -c --argjson b "$B" '.teams.bitbucket = $b')" \
    && printf '%s\n' "$out" | jq -e 'has("bitbucket") | not' > /dev/null \
    && [ "$(bbload "$out")" = "acme widgets $BBU" ] || ok=1
done
check "$ok" "teams: the write block edits the effective Bitbucket block only"

# ---- cases 34-40: the solo PR keys of #611 ----
ok=0
printf '%s\n' "$OWN" | jq -e 'index("pr_open") != null and index("solo_merge") != null' > /dev/null || ok=1
check "$ok" "start: A.3 owns pr_open and solo_merge"

ok=0
P611='{"schema":1,"workflow":{"preset":"feature-branch","pr_required":true,"pr_open":true,"solo_merge":true}}'
d="$(fx c35a "$P611")"
prepare "$d" '{"workflow":{"preset":"trunk","pr_required":false},"commands":{"pr":true}}'
[ "$PRC" -eq 0 ] && jq -e '.workflow | (has("pr_open") or has("solo_merge")) | not' "$d/$PDIR/candidate.json" > /dev/null || ok=1
d="$(fx c35b "$P611")"
prepare "$d" '{"workflow":{"preset":"feature-branch","pr_required":true,"pr_open":false,"solo_merge":true},"commands":{"pr":true}}'
[ "$PRC" -eq 0 ] && jq -e '.workflow.pr_open == false and .workflow.solo_merge == true' "$d/$PDIR/candidate.json" > /dev/null || ok=1
check "$ok" "start: a dormant derivation drops pr_open and solo_merge"

ok=0
has "$START" 'bash .claude/lib/pr-delivery.sh setup --pr-required' || ok=1
has "$START" '**Kto otwiera PR w pracy solo?** / **Who opens a solo PR?**' || ok=1
has "$START" '**Kto scala gotowy PR w pracy solo?** / **Who merges a ready solo PR?**' || ok=1
sed -n '/^allowed-tools:/p' "$ROOT/$START" | grep -qF 'Bash(bash .claude/lib/pr-delivery.sh:*)' || ok=1
check "$ok" "start: Q12 and Q13 asked from the setup op"

ok=0
RR="$(section "$START" '^## Re-run' '^## Report')" || ok=1
printf '%s\n' "$RR" | grep -F 'Solo PR path' | grep -qF 'only a missing or invalid key is asked' || ok=1
printf '%s\n' "$RR" | grep -F 'Solo PR path' | grep -qF 'even when it prints `keep` for that key' || ok=1
check "$ok" "start: a rerun asks only a missing or invalid pr key"

ok=0
has "$START" 'Azure DevOps (Recommended) · GitHub · Bitbucket · GitLab' || ok=1
has "$START" '→ `azure-devops`' || ok=1
jq -e '._git_host_doc | test("azure-devops")' "$ROOT/.claude/project-profile.json.example" > /dev/null || ok=1
check "$ok" "start: Q2 offers Azure DevOps for an Azure origin"

ok=0
PF="$(section "$START" '^ *\*\*PR follow-up \(Q12, Q13\)\*\*' '^ *12\. \*\*Kto otwiera')" || ok=1
for s in '"Nowhere yet" is not the PR layer off' 'teams.pr_provider' 'git_origin.py parse --origin'; do
  printf '%s\n' "$PF" | grep -qF -- "$s" || ok=1
done
check "$ok" "start: Nowhere yet falls back to the origin's kind"

ok=0
extract "$START" '# setup-start:profile-fresh' "$W/fresh.sh" || ok=1
d="$W/c40"; mkdir -p "$d/.claude/commands/setup" "$d/.claude/lib"
cp "$ROOT/$TEAMS" "$d/$TEAMS"; cp "$ROOT/.claude/lib/team-profile.sh" "$d/.claude/lib/"
D40='{"workflow":{"preset":"feature-branch","pr_required":true,"pr_open":true,"solo_merge":false},"git_host":"azure-devops","commands":{"pr":true}}'
printf '%s\n' "$D40" > "$d/derived.json"
(cd "$d" && D=derived.json bash "$W/fresh.sh") > /dev/null 2>&1 || ok=1
prof "$d" | jq -e '.schema == 1 and .workflow.pr_open == true and .workflow.solo_merge == false and .git_host == "azure-devops"' > /dev/null || ok=1
before="$(prof "$d")"
start "$d" "$D40"; [ "$SRC" -eq 0 ] && eqj "$(prof "$d")" "$before" || ok=1
start "$d" '{"workflow":{"preset":"trunk","pr_required":false},"commands":{"pr":true}}'
[ "$SRC" -eq 0 ] && prof "$d" | jq -e '.workflow | (has("pr_open") or has("solo_merge")) | not' > /dev/null || ok=1
start "$d" '{"workflow":{"preset":"feature-branch","pr_required":true,"pr_open":false,"solo_merge":true},"commands":{"pr":true}}'
[ "$SRC" -eq 0 ] && prof "$d" | jq -e '.workflow.pr_open == false and .workflow.solo_merge == true' > /dev/null || ok=1
check "$ok" "start: a fresh write saves pr_open and solo_merge"

# ---- cases 41-44: the unasked create of #612 (Q14, workflow.pr_open_unasked) ----
ok=0
printf '%s\n' "$OWN" | jq -e 'index("pr_open_unasked") != null' > /dev/null || ok=1
check "$ok" "start: A.3 owns pr_open_unasked"

ok=0
for s in '--pr-open <Q12 outcome> --solo-merge <Q13 outcome>' \
         '**Czy agent ma otwierać PR bez pytania Create?** / **Should the agent open solo PRs without the Create question?**' \
         'Nie — pokaż szkic i zapytaj (Recommended)' 'Yes — show the draft and open at once' 'it changes no permission'; do
  has "$START" "$s" || { ok=1; echo "  start.md lacks: $s"; }
done
L13="$(grep -nF '13. **Kto scala gotowy PR w pracy solo?**' "$ROOT/$START" | head -n 1 | cut -d: -f1)"
L14="$(grep -nF '14. **Czy agent ma otwierać PR bez pytania Create?**' "$ROOT/$START" | head -n 1 | cut -d: -f1)"
[ -n "$L13" ] && [ -n "$L14" ] && [ "$L14" -gt "$L13" ] || { ok=1; echo "  Q14 ($L14) not after Q13 ($L13)"; }
check "$ok" "start: Q14 asked from the op after Q12 and Q13"

ok=0
P612='{"schema":1,"workflow":{"preset":"feature-branch","pr_required":true,"pr_open":true,"solo_merge":true,"pr_open_unasked":true}}'
AA='{"workflow":{"preset":"feature-branch","pr_required":true,"pr_open":true,"solo_merge":true},"commands":{"pr":true}}'
d="$(fx c43a "$P612")"
prepare "$d" "$AA"
[ "$PRC" -eq 0 ] && jq -e '.workflow | has("pr_open_unasked") | not' "$d/$PDIR/candidate.json" > /dev/null || ok=1
d="$(fx c43b "$P612")"
prepare "$d" "$(printf '%s\n' "$AA" | jq -c '.workflow.pr_open_unasked = true')"
[ "$PRC" -eq 0 ] && jq -e '.workflow.pr_open_unasked == true' "$d/$PDIR/candidate.json" > /dev/null || ok=1
d="$(fx c43c "$P612")"
start "$d" '{"workflow":{"preset":"feature-branch","pr_required":true,"pr_open":true,"solo_merge":false},"commands":{"pr":true}}'
[ "$SRC" -eq 0 ] && prof "$d" | jq -e '.workflow | has("pr_open_unasked") | not' > /dev/null || ok=1
check "$ok" "start: a dormant derivation drops pr_open_unasked"

ok=0
S3="$(grep -F '**Screen 3 — Podsumowanie / Summary**' "$ROOT/$START")"
for s in 're-runs the first `setup` op call' '`applies=no` there is final for all three keys' \
         'runs only with two resolved booleans' 'discards any Q14 answer and any kept Q14 value of this interview' \
         'Q14 is **asked** (the recorded value shown as the current answer), never silently kept' ', no question'; do
  printf '%s\n' "$S3" | grep -qF -- "$s" || { ok=1; echo "  Screen 3 lacks: $s"; }
done
RR="$(section "$START" '^## Re-run' '^## Report')" || ok=1
RRow="$(printf '%s\n' "$RR" | grep -F 'Solo PR path')"
printf '%s\n' "$RRow" | grep -qF 'pr_open_unasked' && printf '%s\n' "$RRow" | grep -qF 'then Q14 whenever the second call prints' \
  || { ok=1; echo "  Re-run row lacks pr_open_unasked or the Q14 rule"; }
d="$(fx c44a "$P612")"
start "$d" '{"workflow":{"preset":"feature-branch","pr_required":true,"pr_open":true,"solo_merge":false},"commands":{"pr":true}}'
[ "$SRC" -eq 0 ] && prof "$d" | jq -e '.workflow | has("pr_open_unasked") | not' > /dev/null || { ok=1; echo "  Q13 Developer kept the key"; }
start "$d" "$(printf '%s\n' "$AA" | jq -c '.workflow.pr_open_unasked = false')"
[ "$SRC" -eq 0 ] && prof "$d" | jq -e '.workflow.pr_open_unasked == false' > /dev/null || { ok=1; echo "  re-asked Q14 No not written"; }
d="$(fx c44b "$P612")"
start "$d" '{"workflow":{"preset":"trunk","pr_required":false},"commands":{"pr":true}}'
[ "$SRC" -eq 0 ] && prof "$d" | jq -e '.workflow | (has("pr_open") or has("solo_merge") or has("pr_open_unasked")) | not' > /dev/null \
  || { ok=1; echo "  direct push kept a solo PR key"; }
start "$d" "$(printf '%s\n' "$AA" | jq -c '.workflow.pr_open_unasked = true')"
[ "$SRC" -eq 0 ] && prof "$d" | jq -e '.workflow.pr_open == true and .workflow.solo_merge == true and .workflow.pr_open_unasked == true' > /dev/null \
  || { ok=1; echo "  back to Agent/Agent not written"; }
check "$ok" "start: Q12 or Q13 change re-runs the op and may re-ask Q14"

finish
