#!/usr/bin/env bash
# Offline smoke for team-profile.sh: the values, the clone resolver, and the refusals that must
# happen BEFORE any side effect (clone, branch switch, team.json, tmux).
# Bash 3.2 compatible (macOS /bin/bash) — run it with /bin/bash, like the harness does.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/team-smoke-lib.sh"
smoke_init

P="$MAIN/.claude/project-profile.json"
NEXT="bash .claude/lib/team-next.sh"
WORKER="bash .claude/lib/worker-next.sh"
MERGE="bash .claude/lib/team-merge-check.sh"

# Profile variants as jq filters over the TT fixture (team-smoke-lib.sh → smoke_profile).
GH_BLOCK='.teams.github = {repo: "owner/repo", project_owner: "owner", project_number: 2,
  project_id: "PVT_x", status_field_id: "PVTSSF_x",
  status_options: {started: "opt-started", delivered: "opt-delivered"}}'
DTS=".teams.tracker = \"github\" | $GH_BLOCK"'| .teams.pr_provider = "none" | .teams.trunk = "main"
  | .teams.branch_types = ["feature", "bugfix", "chore"]
  | .teams.required_tools = ["git", "jq", "tmux", "claude", "codex", "gh", "python3"]
  | .teams.seed_files = [".claude/settings.local.json", ".agents/memory/user-profile.md"]
  | .teams.env_file_required = false | .teams.build_check = "python3 -m pytest -q"
  | .teams.test_gate = "none" | .teams.gates = "manual-mql5"
  | .teams.clone_parent = "~/DTS teams"'

setprofile() { smoke_profile "${1:-.}" > "$P"; }
peek() {  # peek <jq filter> <snippet> — load the profile in $MAIN and run <snippet> with it
  setprofile "$1"
  run "$MAIN" bash -c ". .claude/lib/team-profile.sh; team_profile_load; $2"
}

# ---- (1) the TT profile exports exactly the values the harness used to hardcode ----------------
peek '.' 'printf "%s\n" "$TEAM_TRACKER|$TEAM_KEY_REGEX|$TEAM_PR_PROVIDER|$TEAM_TRUNK" \
  "${TEAM_BRANCH_TYPES[*]}|${TEAM_REQUIRED_TOOLS[*]}|${TEAM_SEED_FILES[*]}" \
  "$TEAM_ENV_REQUIRED|$TEAM_BUILD_CHECK|$TEAM_TEST_GATE|$TEAM_GATES|[$TEAM_CLONE_PARENT]" \
  "$(team_clone_dir alfa)|$(team_base_ref)"'
expect 0 'jira|^[A-Z][A-Z0-9_]*-[0-9]+$|azure-devops|develop' "TT profile scalars"
has 'feature bugfix hotfix chore refactor|git jq tmux claude codex az dotnet|.env .claude/settings.local.json .agents/memory/user-profile.md' \
  "$WORK/out" || fail "TT profile lists"
has 'true|dotnet build AcmeShop2.API.sln|.claude/lib/test-gate.sh|auto|[]' "$WORK/out" \
  || fail "TT profile gates (and no clone_parent)"
has "$WORK/main-alfa|origin/develop" "$WORK/out" || fail "TT clone dir is a repo sibling"
L='jira key regex takes OPS_CORE-42, refuses ops_core-42 (#478)'
peek '.' '[[ OPS_CORE-42 =~ $TEAM_KEY_REGEX ]] && echo ok1; [[ ops_core-42 =~ $TEAM_KEY_REGEX ]] || echo ok2'
has 'ok1' "$WORK/out" && has 'ok2' "$WORK/out" || fail "$L"
echo "PASS $L"
L='top-level jira tracker key regex takes OPS_CORE-42, refuses ops_core-42 (#478)'
printf '%s\n' '{"schema":1,"tracker":"jira"}' > "$P"
run "$MAIN" bash -c '. .claude/lib/team-profile.sh; team_tracker_profile_load; [[ OPS_CORE-42 =~ $TEAM_KEY_REGEX ]] && echo ok1; [[ ops_core-42 =~ $TEAM_KEY_REGEX ]] || echo ok2'
has 'ok1' "$WORK/out" && has 'ok2' "$WORK/out" || fail "$L"
setprofile '.'
echo "PASS $L"

# ---- (2) a DTS-like profile: github keys, clone_parent with `~` and a space ---------------------
peek "$DTS" 'printf "%s\n" "$TEAM_TRACKER|$TEAM_KEY_REGEX|$TEAM_PR_PROVIDER|$TEAM_TRUNK|$TEAM_GATES" \
  "${TEAM_BRANCH_TYPES[*]}|${TEAM_REQUIRED_TOOLS[*]}|${TEAM_SEED_FILES[*]}" \
  "$TEAM_ENV_REQUIRED|$TEAM_BUILD_CHECK|$TEAM_TEST_GATE" "$(team_clone_dir alfa)|$(team_base_ref)"'
expect 0 'github|^[0-9]+$|none|main|manual-mql5' "DTS profile scalars"
has 'feature bugfix chore|git jq tmux claude codex gh python3|.claude/settings.local.json .agents/memory/user-profile.md' \
  "$WORK/out" || fail "DTS profile lists"
has 'false|python3 -m pytest -q|none' "$WORK/out" || fail "DTS profile gates"
has "$HOME/DTS teams/main-alfa|origin/main" "$WORK/out" || fail "clone_parent with ~ and a space"

# ---- (3) require_supported refuses only what has no merge path ---------------------------------
peek "$DTS" 'team_profile_require_supported; echo reached'
expect 2 "error: teams.pr_provider=none: the PR layer is off" "DTS with pr_provider=none is refused — on pr_provider, not the tracker"
! has "tracker=github unsupported" "$WORK/out" || fail "tracker github is supported now (2b)"
peek "$DTS | .teams.pr_provider = \"azure-devops\"" 'team_profile_require_supported; echo reached'
expect 0 "reached" "tracker=github is supported in 2b"
peek '.teams.tracker = "none" | .teams.pr_provider = "azure-devops"' \
  'team_profile_require_supported; printf "%s|%s\n" "$TEAM_TRACKER" "$TEAM_KEY_REGEX"'
expect 0 'none|^L[0-9]+$' "tracker=none is supported and keys its own IDs"

# The cost key is qualified per tracker — the same short key in two projects must not collide.
peek "$DTS | .teams.pr_provider = \"azure-devops\"" 'team_cost_key "$PWD" 4'
expect 0 "owner/repo#4" "cost key for github is <owner>/<repo>#<n>"
peek '.teams.tracker = "none"' 'team_cost_key "$PWD" L7'
expect 0 "main:L7" "cost key for none is <repo-dir>:L<n>"
peek '.' 'team_cost_key "$PWD" AB-790'
expect 0 "AB-790" "cost key for jira is the bare key"
peek '.teams.pr_provider = "none"' 'team_profile_require_supported; echo reached'
expect 2 "error: teams.pr_provider=none: the PR layer is off" "pr_provider=none refuses a PR-dependent caller, naming the setting"
# none is a valid profile (the PR layer off): the load and the /setup:teams validation accept it
# with a non-github origin, and only the PR tools refuse.
peek '.teams.pr_provider = "none"' 'printf "%s|" "$TEAM_PR_PROVIDER"; [ "$TEAM_PR_PROVIDER" = none ] || team_profile_require_supported; team_clone_dir alfa >/dev/null && echo valid'
expect 0 "none|valid" "pr_provider=none passes the profile load and the setup validation"
setprofile '.teams.pr_provider = "none"'
run "$MAIN" bash .claude/lib/team-pr.sh coords
expect 5 "error: not offered — teams.pr_provider=none: the PR layer is off — team-pr.sh needs pr_provider=github" "team-pr.sh refuses with the setting named"
echo "PASS team-pr.sh refuses with the setting named"
# pr_provider=github is a running provider now, but it still needs the repo it will open PRs on —
# and the refusal must name pr_provider, not the tracker the reader never configured.
peek '.teams.pr_provider = "github"' 'team_profile_require_supported; echo reached'
expect 2 "teams.github.repo is required for pr_provider=github" \
  "pr_provider=github without teams.github.repo"
# pr_provider=github is only supported on an origin that IS the repo in the profile: otherwise the
# team would clone, run, and open its PRs on somebody else's repo. Checked before any side effect.
export SMOKE_ORIGIN=github
peek '.teams.pr_provider = "github" | .teams.github = {repo: "acme/widgets"}' \
  'team_profile_require_supported; printf "%s|%s|%s\n" "$TEAM_GH_REPO" "$TEAM_GH_ORIGIN" reached'
expect 0 "acme/widgets|acme/widgets|reached" \
  "pr_provider=github on the matching origin is supported, tracker untouched"
peek '.teams.pr_provider = "github" | .teams.github = {repo: "acme/other"}' \
  'team_profile_require_supported; echo reached'
expect 2 "origin acme/widgets is not teams.github.repo acme/other" \
  "pr_provider=github pointing at another repo is refused"
! has reached "$WORK/out" || fail "a mismatched github repo still reached the side effect"
unset SMOKE_ORIGIN
peek '.teams.pr_provider = "github" | .teams.github = {repo: "acme/widgets"}' \
  'team_profile_require_supported; echo reached'
expect 2 "origin is not a github.com repo" "pr_provider=github on a non-github origin is refused"
peek '.' 'team_profile_require_supported; echo reached'
expect 0 "reached" "the TT profile (pr_provider=azure-devops) stays supported"

# ---- (4) refusals: missing file, missing block, bad enums, empty lists --------------------------
rm -f "$P"
run "$MAIN" bash -c '. .claude/lib/team-profile.sh; team_profile_load; echo reached'
expect 2 "no teams profile — run /setup:teams" "profile file missing"
peek 'del(.teams)' 'echo reached'
expect 2 "no teams profile — run /setup:teams" "teams block missing"
peek '.teams.tracker = "svn"' 'echo reached'
expect 2 "teams.tracker=svn must be jira|github|none" "bad tracker enum"
peek '.teams.tracker = "github"' 'echo reached'
expect 2 "teams.github.repo is required for tracker=github" "tracker=github without the block"
peek "$DTS | .teams.github.repo = \"not-a-slug\"" 'echo reached'
expect 2 "teams.github.repo is required for tracker=github" "teams.github.repo must be owner/repo"
peek "$DTS | del(.teams.github.status_options.delivered)" 'echo reached'
expect 2 "teams.github.status_options.delivered is required" "a missing status option is refused"
peek "$DTS | .teams.github.project_number = \"two\"" 'echo reached'
expect 2 "teams.github.project_number is required" "project_number must be numeric"
# The top-level github block is the fallback for the WHOLE block; teams.github wins when both exist.
TOPDTS="${DTS/.teams.github =/.github =}"
peek "$TOPDTS" 'echo "$TEAM_GH_REPO|$TEAM_GH_PROJECT_ID|$TEAM_GH_STATUS_DELIVERED"'
expect 0 "owner/repo|PVT_x|opt-delivered" "teams without github reads the top-level github block"
peek "$TOPDTS | .github.repo = \"acme/top\" | $GH_BLOCK" 'echo "$TEAM_GH_REPO"'
expect 0 "owner/repo" "teams.github wins over the top-level github block"
peek "$TOPDTS | del(.github.project_id)" 'echo reached'
expect 2 "teams.github.project_id is required" "teams still requires the Project, from either block"
peek '.teams.pr_provider = "nosuch"' 'echo reached'
expect 2 "teams.pr_provider=nosuch must be" "bad pr_provider enum"
peek '.teams.gates = "sometimes"' 'echo reached'
expect 2 "teams.gates=sometimes must be auto|manual-mql5" "bad gates enum"
peek '.teams.branch_types = []' 'echo reached'
expect 2 "teams.branch_types must not be empty" "empty branch_types"
peek 'del(.teams.required_tools)' 'echo reached'
expect 2 "teams.required_tools must not be empty" "empty required_tools"
peek 'del(.teams.trunk)' 'echo reached'
expect 2 "teams.trunk is required" "missing trunk"
peek '.teams.env_file_required = "yes"' 'echo reached'
expect 2 "teams.env_file_required=yes must be true|false" "bad env_file_required"

# ---- (5) team-new with an unsupported profile: no clone, no tmux --------------------------------
chmod 600 "$MAIN/.env"
# The github repo/origin mismatch is a pre-clone refusal too, not just a library-level one.
export SMOKE_ORIGIN=github
setprofile '.teams.pr_provider = "github" | .teams.github = {repo: "acme/other"}'
: > "$STUB_LOG"
run "$MAIN" $NEW delta AB-794 feature/AB-794-x origin/develop brainstorm
expect 2 "is not teams.github.repo acme/other" "team-new refused a mismatched github repo"
[ ! -e "$WORK/main-delta" ] || fail "a refused team-new created the clone"
! grep -q tmux "$STUB_LOG" || fail "a refused team-new reached tmux"
unset SMOKE_ORIGIN
setprofile "$DTS | .teams.clone_parent = null"
: > "$STUB_LOG"
run "$MAIN" $NEW alfa AB-790 feature/AB-790-x origin/develop brainstorm
expect 2 "the PR layer is off" "team-new refused before side effects"
[ ! -e "$WORK/main-alfa" ] || fail "a refused team-new created the clone"
! grep -q tmux "$STUB_LOG" || fail "a refused team-new reached tmux"

# ---- (6) team-next with an unsupported profile leaves the clone untouched -----------------------
setprofile '.'
smoke_team AB-790 feature/AB-790-x
BR0="$(git -C "$CLONE" rev-parse --abbrev-ref HEAD)"
SHA0="$(jq -r .base_sha "$TD/team.json")"
arch_count() { { ls -1 "$TD/archive" 2>/dev/null || true; } | wc -l | tr -d ' '; }
ARCH0="$(arch_count)"
setprofile "$DTS | .teams.clone_parent = null"
: > "$STUB_LOG"
run "$MAIN" $NEXT alfa AB-791 chore/AB-791-x origin/develop brainstorm
expect 2 "the PR layer is off" "team-next refused before side effects"
[ "$(git -C "$CLONE" rev-parse --abbrev-ref HEAD)" = "$BR0" ] || fail "refused team-next switched the branch"
[ "$(jq -r .base_sha "$TD/team.json")" = "$SHA0" ] || fail "refused team-next rewrote team.json"
[ "$(arch_count)" = "$ARCH0" ] || fail "refused team-next archived the run"
! grep -q tmux "$STUB_LOG" || fail "a refused team-next reached tmux"

# ---- (7) a non-standard clone_parent: every consumer still finds the clone ----------------------
PAR="$WORK/teams dir"
CUSTOM=".teams.clone_parent = \"$PAR\""
mkdir -p "$PAR"
setprofile "$CUSTOM"
run "$MAIN" $NEW gamma AB-792 chore/AB-792-x origin/develop brainstorm
expect 0 "next:" "team-new into a clone_parent with a space"
GC="$PAR/main-gamma"
[ -f "$GC/.agents/team/team.json" ] || fail "clone_parent ignored: no clone at $GC"
GTD="$GC/.agents/team"
mkdir -p "$GTD/runs/gamma-20261017-000001/questions"
echo gamma-20261017-000001 > "$GTD/run"

# The role-session preflight (supervisor-sessions.sh preflight) resolves clones through the one
# resolver — it must not drop this team.
run "$MAIN" bash -c '. .claude/lib/team-profile.sh; team_profile_load
  c="$(team_clone_dir gamma)"; [ -f "$c/.agents/team/team.json" ] && echo "monitor-ok: $c"'
expect 0 "monitor-ok: $GC" "the preflight accepts a custom clone_parent"

setprofile "$DTS | .teams.clone_parent = null"
: > "$STUB_LOG"
run "$MAIN" $WORKER start AB-793 feature/AB-793-x origin/develop --thread th-1
expect 2 "the PR layer is off" "worker-next start refused before side effects"
[ ! -e "$WORK/main-sol" ] || fail "a refused worker start created the -sol clone"
[ ! -e "$WORK/main-sol/.git/team-worker/active" ] || fail "a refused worker start published state"
! grep -q tmux "$STUB_LOG" || fail "a refused worker start reached tmux"

# ---- (8) the /start-team base-ref follows the profile trunk -------------------------------------
peek '.teams.trunk = "main"' 'team_profile_require_supported; team_base_ref'
expect 0 "origin/main" "base-ref for trunk=main on a supported provider"
! grep -qE "(origin/|refs/heads/)develop\b" "$SRC/.claude/commands/start-team.md" \
  || fail "start-team.md still hardcodes a trunk"
! grep -rqE "(origin/|refs/heads/)develop\b|AcmeShop2|codex-acmeshop" "$SRC"/.claude/lib/team-*.sh \
  "$SRC"/.claude/lib/worker-*.sh || fail "lib still carries TT values"

# ---- (9) QA/CLI prompts render the gates from the profile ---------------------------------------
RENDER='. .claude/lib/team-profile.sh; team_profile_load
  for f in qa cli; do p="$(cat ".claude/team/prompts/$f.md")"
    p="${p//\{\{BUILD_CHECK\}\}/$TEAM_BUILD_CHECK}"; p="${p//\{\{TEST_GATE\}\}/$(team_gate_sentence)}"
    printf "%s\n" "$p"; done'
peek '.teams.test_gate = "none"' "$RENDER"
expect 0 "test gate: none — skip" "test_gate=none renders a sentence, not a command"
! has 'test-gate' "$WORK/out" || fail "test_gate=none still renders a gate call"
has "dotnet build AcmeShop2.API.sln" "$WORK/out" || fail "build_check not rendered from the profile"
peek '.teams.test_gate = "/opt/dts gates/test-gate.sh"' "$RENDER"
expect 0 'bash /opt/dts\ gates/test-gate.sh' "a test_gate path with a space is shell-quoted"
! has '{{TEST_GATE}}' "$WORK/out" || fail "TEST_GATE left unrendered"
! has '{{BUILD_CHECK}}' "$WORK/out" || fail "BUILD_CHECK left unrendered"

# ---- (10) the gate sentence is shell-safe, not merely double-quoted ----------------------------
peek '.teams.test_gate = "/g/$(touch injected)/test gate.sh"' 'team_gate_sentence'
expect 0 '\$\(touch\ injected\)' 'a command substitution in test_gate is escaped, not expanded'
run "$WORK" bash -c 'cd "$1"; eval "$2" >/dev/null 2>&1 || true; [ ! -e injected ] || exit 9' _ \
  "$WORK" "$(cat "$WORK/out")"
expect 0 "" 'evaluating the gate sentence runs no command substitution from the path'

# ---- (11) test_gate is a path: `~` expands, `none` stays a sentinel ----------------------------
peek '.teams.test_gate = "~/g/test gate.sh"' 'printf "%s\n" "$TEAM_TEST_GATE"; team_gate_sentence'
expect 0 "$HOME/g/test gate.sh" "a test_gate path with ~ is expanded"
peek '.teams.test_gate = "none"' 'printf "[%s]\n" "$TEAM_TEST_GATE"'
expect 0 "[none]" "the none sentinel is not path-expanded"

# ---- (13) merge-check and worker init refuse an unsupported profile before any side effect -----
setprofile "$DTS | .teams.clone_parent = null"
: > "$STUB_LOG"
BR1="$(git -C "$CLONE" rev-parse --abbrev-ref HEAD)"
run "$MAIN" $MERGE alfa
expect 2 "the PR layer is off" "merge-check refused before fetch/ADO/build"
! grep -q "^az " "$STUB_LOG" || fail "a refused merge-check called az"
[ ! -e "$TD/merge-check-build.log" ] || fail "a refused merge-check ran the build"
[ "$(git -C "$CLONE" rev-parse --abbrev-ref HEAD)" = "$BR1" ] || fail "merge-check moved the clone"
run "$MAIN" $WORKER init origin/develop
expect 2 "the PR layer is off" "worker init refused before the first fetch"
[ ! -e "$WORK/main-sol" ] || fail "a refused worker init created the clone"

# ---- (14) teams.clone_name: the clone directory template ----------------------------------------
# No key → today's behaviour, `<repo dir>-<team>`. Physical $WORK: with no clone_parent the
# parent comes from `git rev-parse --show-toplevel`, which resolves /var -> /private/var.
WP="$(cd "$WORK" && pwd -P)"
peek '.' 'printf "%s|%s\n" "$(team_clone_dir alfa)" "$(team_clone_glob)"'
expect 0 "$WP/main-alfa|$WP/main-" "no clone_name keeps <repo>-<team>"
# `{Team}` capitalizes the first letter only; the glob stays the prefix before the placeholder.
PAR2="$WORK/dts teams"
mkdir -p "$PAR2"
CN=".teams.clone_parent = \"$PAR2\" | .teams.clone_name = \"DTS-{Team}\""
peek "$CN" 'printf "%s|%s\n" "$(team_clone_dir alfa)" "$(team_clone_glob)"'
expect 0 "$PAR2/DTS-Alfa|$PAR2/DTS-" "clone_name DTS-{Team} with a clone_parent"
peek "$CN" 'team_clone_dir my-team'
expect 0 "$PAR2/DTS-My-team" "{Team} capitalizes the first letter, not the whole name"
peek '.teams.clone_name = "x-{team}"' 'team_clone_dir alfa'
expect 0 "$WP/x-alfa" "{team} is substituted verbatim"
# The placeholder must END the template and be the only one: the clone glob is a prefix.
for bad in '{team}-x' 'a/{team}' 'nope' '{team}{team}'; do
  peek ".teams.clone_name = \"$bad\"" 'echo reached'
  expect 2 "teams.clone_name=$bad must end with {team} or {Team} (no '/')" \
    "clone_name '$bad' is refused"
  ! has reached "$WORK/out" || fail "clone_name '$bad' still loaded"
done
# Consumers: a clone created under the template is found by the resolver and the Supervisor.
setprofile "$CN"
run "$MAIN" $NEW zeta AB-795 chore/AB-795-x origin/develop brainstorm
expect 0 "next:" "team-new honours clone_name"
ZC="$PAR2/DTS-Zeta"
[ -f "$ZC/.agents/team/team.json" ] || fail "clone_name ignored: no clone at $ZC"
mkdir -p "$ZC/.agents/team/runs/zeta-20261018-000001/questions"
echo zeta-20261018-000001 > "$ZC/.agents/team/run"
run "$MAIN" bash -c '. .claude/lib/team-profile.sh; team_profile_load
  c="$(team_clone_dir zeta)"; [ -f "$c/.agents/team/team.json" ] && echo "monitor-ok: $c"'
expect 0 "monitor-ok: $ZC" "the preflight accepts a clone_name template"
run "$MAIN" $NEXT zeta AB-796 chore/AB-796-x origin/develop brainstorm
expect 0 "clone:    $ZC" "team-next switches the {Team} clone it resolved"

# ---- (15) pr_provider=gitlab: the block (teams.gitlab // gitlab) -------------------------------
GL_BLOCK='{web: {scheme: "https", host: "gitlab.example.com", port: 8443}, project: "group/sub/widgets", project_id: 42, merge_mode: "push"}'
GL=".teams.tracker = \"jira\" | .teams.pr_provider = \"gitlab\" | .gitlab = $GL_BLOCK"
gl_adapter() {  # a marked stub adapter, only while the real one (#490) is absent
  [ -f "$MAIN/.claude/lib/team-pr-gitlab.sh" ] || printf '%s\n' '#!/usr/bin/env bash' \
    '# team-pr-adapter: gitlab' 'exit 0' > "$MAIN/.claude/lib/team-pr-gitlab.sh"
}
gl_adapter
L="gitlab: a valid top-level block loads and exports TEAM_GL_*"
peek "$GL" 'printf "%s\n" "$TEAM_GL_SCHEME|$TEAM_GL_HOST|$TEAM_GL_PORT|$TEAM_GL_WEB|$TEAM_GL_PROJECT|$TEAM_GL_PROJECT_ID|$TEAM_GL_MERGE_MODE"'
expect 0 'https|gitlab.example.com|8443|https://gitlab.example.com:8443|group/sub/widgets|42|push' "$L"
peek "$GL | .gitlab.web.port = 443" 'printf "web=%s\n" "$TEAM_GL_WEB"'
expect 0 "web=https://gitlab.example.com" "$L"
! has ":443" "$WORK/out" || fail "$L: port 443 kept in TEAM_GL_WEB"
L="gitlab: teams.gitlab wins whole over the top-level block"
peek "$GL | .teams.gitlab = ($GL_BLOCK | .project = \"other/repo\")" 'printf "%s\n" "$TEAM_GL_PROJECT"'
expect 0 "other/repo" "$L"
peek "$GL | .teams.gitlab = ($GL_BLOCK | del(.project_id))" 'echo reached'
expect 2 "teams.gitlab.project_id is required for pr_provider=gitlab" "$L"
! has reached "$WORK/out" || fail "$L"
L="gitlab: a missing block is refused"
peek "$GL | del(.gitlab)" 'echo reached'
expect 2 "teams.gitlab.web.scheme is required for pr_provider=gitlab" "$L"
! has reached "$WORK/out" || fail "$L"
L="gitlab: each malformed block field is refused, naming it"
gl_bad() {  # gl_bad <jq edit> <expected refusal>
  peek "$GL | $1" 'echo reached'
  expect 2 "$2" "$L ($1)"
  ! has reached "$WORK/out" || fail "$L ($1)"
}
gl_bad '.gitlab.web.scheme = "http"' 'teams.gitlab.web.scheme is required'
gl_bad '.gitlab.web.host = "h/x"' 'teams.gitlab.web.host is required'
gl_bad '.gitlab.web.host = "u@h"' 'teams.gitlab.web.host is required'
for v in 0 70000 '"8443"'; do
  gl_bad ".gitlab.web.port = $v" 'teams.gitlab.web.port must be null or 1-65535'
done
for v in '"widgets"' '"group/widgets.git"' '"/group/w"'; do
  gl_bad ".gitlab.project = $v" 'teams.gitlab.project is required'
done
for v in 0 '"abc"' null; do
  gl_bad ".gitlab.project_id = $v" 'teams.gitlab.project_id is required'
done
L="gitlab: a block web that differs from git_web is refused"
peek "$GL | .git_host = \"gitlab\" | .git_web = {scheme: \"https\", host: \"gitlab.example.com\", port: 9443}" 'echo reached'
expect 2 "teams.gitlab.web differs from git_web" "$L"
! has reached "$WORK/out" || fail "$L"
peek "$GL | .git_host = \"gitlab\" | .git_web = {scheme: \"https\", host: \"GitLab.Example.com\", port: 8443}" 'echo reached'
expect 0 "reached" "$L (an equal address in another case loads)"
L="gitlab: git_web defaults fold per scheme only"
peek "$GL | .gitlab.web.port = null | .git_host = \"gitlab\" | .git_web = {scheme: \"https\", host: \"gitlab.example.com\", port: 443}" 'echo reached'
expect 0 "reached" "$L (443 is https's default)"
peek "$GL | .gitlab.web.port = null | .git_host = \"gitlab\" | .git_web = {scheme: \"https\", host: \"gitlab.example.com\", port: 80}" 'echo reached'
expect 2 "teams.gitlab.web differs from git_web" "$L (80 is not https's default)"
! has reached "$WORK/out" || fail "$L"
peek "$GL | .git_host = \"gitlab\" | .git_web = \"https://gitlab.example.com\"" 'echo reached'
expect 2 "teams.gitlab.web differs from git_web" "$L (a string git_web)"
! has reached "$WORK/out" || fail "$L"
L="gitlab: merge_mode push and host-ff load"
for m in push host-ff; do
  peek "$GL | .gitlab.merge_mode = \"$m\"" 'printf "mode=%s\n" "$TEAM_GL_MERGE_MODE"'
  expect 0 "mode=$m" "$L"
done
L="gitlab: a missing or other merge_mode is refused"
peek "$GL | del(.gitlab.merge_mode)" 'echo reached'
expect 2 "teams.gitlab.merge_mode=<missing> must be push|host-ff" "$L"
! has reached "$WORK/out" || fail "$L"
peek "$GL | .gitlab.merge_mode = \"ff\"" 'echo reached'
expect 2 "teams.gitlab.merge_mode=ff must be push|host-ff" "$L"
! has reached "$WORK/out" || fail "$L"

# ---- (16) gitlab: origin's fetch and every push URL bind to the block ---------------------------
export SMOKE_ORIGIN=gitlab
REQ='team_profile_require_supported; printf "%s|reached\n" "$TEAM_GL_ORIGIN"'
peek "$GL" "$REQ"
expect 0 "gitlab.example.com/group/sub/widgets|reached" "gitlab: an SSH origin on its own port binds to the block"
L="gitlab: a mismatched origin host, path, https port or push URL is refused"
gl_origin() {  # gl_origin <rc> <text> <VAR=value>… — one origin case; the variables are unset after
  local kv rc="$1" text="$2"
  shift 2
  for kv in "$@"; do export "$kv"; done
  peek "$GL" "$REQ"
  expect "$rc" "$text" "$L ($*)"
  [ "$rc" = 0 ] || ! has reached "$WORK/out" || fail "$L ($*)"
  for kv in "$@"; do unset "${kv%%=*}"; done
}
NOT="is not teams.gitlab gitlab.example.com/group/sub/widgets"
gl_origin 2 "$NOT" SMOKE_GL_URL=ssh://git@other.example.com:2222/group/sub/widgets.git
gl_origin 2 "$NOT" SMOKE_GL_URL=ssh://git@gitlab.example.com:2222/group/widgets.git
gl_origin 2 "$NOT" SMOKE_GL_URL=https://gitlab.example.com:9443/group/sub/widgets.git
gl_origin 0 "reached" SMOKE_GL_URL=https://gitlab.example.com:8443/group/sub/widgets.git
gl_origin 0 "reached" SMOKE_GL_URL=git+ssh://git@gitlab.example.com:2222/group/sub/widgets.git
gl_origin 2 "origin push URL ssh://gitlab.example.com:2222/group/evil.git is not teams.gitlab" \
  "SMOKE_GL_PUSH=$GL_URL|ssh://git@gitlab.example.com:2222/group/evil.git"
gl_origin 2 "origin has no readable push URL" SMOKE_GL_PUSH_FAIL=1
gl_origin 2 "$NOT" SMOKE_GL_URL=git://gitlab.example.com/group/sub/widgets.git
gl_origin 2 "$NOT" SMOKE_GL_URL=http://gitlab.example.com:8443/group/sub/widgets.git
gl_origin 2 "$NOT" SMOKE_GL_URL=https://user:tok3n@gitlab.example.com:9443/group/sub/widgets.git
! has tok3n "$WORK/out" || fail "gitlab: a refusal prints no URL user info"
unset SMOKE_ORIGIN

# ---- (17) gitlab: team-new refuses a mismatched origin before any side effect -------------------
export SMOKE_ORIGIN=gitlab SMOKE_GL_URL=ssh://git@other.example.com:2222/group/sub/widgets.git
setprofile "$GL"
: > "$STUB_LOG"
run "$MAIN" $NEW delta AB-797 feature/AB-797-x origin/develop brainstorm
expect 2 "is not teams.gitlab" "gitlab: team-new refuses a mismatched origin before the clone"
[ ! -e "$WORK/main-delta" ] || fail "gitlab: team-new refuses a mismatched origin before the clone (clone left)"
! grep -q tmux "$STUB_LOG" || fail "gitlab: team-new refuses a mismatched origin before the clone (tmux reached)"
unset SMOKE_GL_URL SMOKE_ORIGIN

# glab and curl stubs for (18) and (19): replies from GLAB_*/CURL_RC, every call logged.
mkdir -p "$WORK/glbin"
cat > "$WORK/glbin/glab" <<'STUB'
#!/usr/bin/env bash
echo "glab $*" >> "$GLAB_LOG"
case "${1:-} ${2:-} ${3:-}" in
  "config get api_host") echo "${GLAB_API_HOST-gitlab.example.com:8443}" ;;
  "config get api_protocol") echo "${GLAB_PROTO-https}" ;;
  "config get subfolder") echo "${GLAB_SUBFOLDER_CFG-}" ;;
  "config get skip_tls_verify") echo "${GLAB_SKIP_CFG-}" ;;
  "auth status --hostname") echo "${GLAB_AUTH_OUT-✓ Logged in}"; exit "${GLAB_AUTH_RC-0}" ;;
  *) exit 1 ;;
esac
STUB
printf '%s\n' '#!/usr/bin/env bash' 'printf "%s\n" "$*" >> "$CURL_LOG"' 'exit "${CURL_RC-0}"' \
  > "$WORK/glbin/curl"
chmod +x "$WORK/glbin/glab" "$WORK/glbin/curl"
export WORK GLAB_LOG="$WORK/glab.log" CURL_LOG="$WORK/curl.log"
: > "$GLAB_LOG"; : > "$CURL_LOG"

# ---- (18) gitlab: the base must carry the gitlab PR layer and the same block --------------------
GL_PROMPTS="create create-ready body-get body-set publish tool"
glbase() {  # glbase <ref> <profile jq filter> [omitted path] — a commit on HEAD, work tree untouched
  local idx="$WORK/gl.idx" sha p tree c
  rm -f "$idx"
  GIT_INDEX_FILE="$idx" git -C "$MAIN" read-tree HEAD
  sha="$(smoke_profile "$2" | git -C "$MAIN" hash-object -w --stdin)"
  GIT_INDEX_FILE="$idx" git -C "$MAIN" update-index --add --cacheinfo "100644,$sha,.claude/project-profile.json"
  sha="$(printf '%s\n' '#!/usr/bin/env bash' "${GL_MARK:-# team-pr-adapter: gitlab}" 'exit 0' \
    | git -C "$MAIN" hash-object -w --stdin)"
  GIT_INDEX_FILE="$idx" git -C "$MAIN" update-index --add --cacheinfo "100644,$sha,.claude/lib/team-pr-gitlab.sh"
  for p in $GL_PROMPTS; do
    sha="$(printf 'gitlab %s block\n' "$p" | git -C "$MAIN" hash-object -w --stdin)"
    GIT_INDEX_FILE="$idx" git -C "$MAIN" update-index --add --cacheinfo "100644,$sha,.claude/team/pr/gitlab-$p.md"
  done
  [ -z "${3:-}" ] || GIT_INDEX_FILE="$idx" git -C "$MAIN" update-index --force-remove "$3"
  tree="$(GIT_INDEX_FILE="$idx" git -C "$MAIN" write-tree)"
  c="$(git -C "$MAIN" commit-tree -p HEAD -m gl-base "$tree")"
  [ -z "${3:-}" ] || ! git -C "$MAIN" cat-file -e "$c:$3" 2>/dev/null \
    || fail "gitlab base: fixture still holds $3"
  git -C "$MAIN" update-ref "refs/heads/$1" "$c"
}
glcheck() {  # glcheck <ref> — team_base_pr_check against the main profile
  run "$MAIN" bash -c '. .claude/lib/team-lib.sh; team_profile_load; TEAM_PROBLEMS=()
    team_base_pr_check "$PWD" "$1"; printf "%s\n" "${TEAM_PROBLEMS[@]:-none}"' _ "$1"
}
setprofile "$GL"
glbase gl-ok "$GL"
glcheck gl-ok
expect 0 "none" "gitlab base: a matching base passes"
L="gitlab base: a base missing a prompt block, with another block or a conflicting git_web is refused"
i=0
for p in .claude/lib/team-pr-gitlab.sh $(for q in $GL_PROMPTS; do printf '.claude/team/pr/gitlab-%s.md ' "$q"; done); do
  i=$((i + 1)); glbase "gl-miss-$i" "$GL" "$p"; glcheck "gl-miss-$i"
  expect 0 "base gl-miss-$i cannot run pr_provider=gitlab" "$L (no $p)"
done
GL_MARK='# team-pr-adapter: gitlabx' glbase gl-mark "$GL"; glcheck gl-mark
expect 0 "base gl-mark cannot run pr_provider=gitlab" "$L (an unmarked adapter)"
glbase gl-hostff "$GL | .gitlab.merge_mode = \"host-ff\""; glcheck gl-hostff
expect 0 "base gl-hostff cannot run pr_provider=gitlab" "$L (another merge mode)"
glbase gl-gh "$GL | .teams.pr_provider = \"github\""; glcheck gl-gh
expect 0 "base gl-gh cannot run pr_provider=gitlab" "$L (another pr_provider)"
glbase gl-web "$GL | .git_host = \"gitlab\" | .git_web = {scheme: \"https\", host: \"gitlab.example.com\", port: 9443}"
glcheck gl-web
expect 0 "base gl-web cannot run pr_provider=gitlab" "$L (a conflicting git_web)"
# Through the caller: team-new refuses an incompatible base before the clone (problems exit 1).
git -C "$MAIN" push --quiet origin gl-hostff:refs/heads/gl-bad-start
export SMOKE_ORIGIN=gitlab
run "$MAIN" bash -c 'PATH="$WORK/glbin:$PATH" bash .claude/lib/team-new.sh epsilon AB-799 feature/AB-799-x origin/gl-bad-start brainstorm'
expect 1 "base origin/gl-bad-start cannot run pr_provider=gitlab" "gitlab base: team-new refuses an incompatible base before the clone"
[ ! -e "$WORK/main-epsilon" ] || fail "gitlab base: team-new refuses an incompatible base before the clone (clone left)"
unset SMOKE_ORIGIN

# ---- (19) gitlab: the profile preflight (glab, its endpoint and login, the certificate) ---------
PF='PATH="$WORK/glbin:$PATH"; . .claude/lib/team-profile.sh; team_profile_load; team_profile_preflight "$PWD"'
pfc() {  # pfc <profile jq filter> <VAR=value>… — the preflight under those variables, unset after
  local kv f="$1"
  shift
  for kv in "$@"; do export "$kv"; done
  : > "$GLAB_LOG"; : > "$CURL_LOG"
  setprofile "$f"
  run "$MAIN" bash -c "${PF_SNIPPET:-$PF}"
  for kv in "$@"; do unset "${kv%%=*}"; done
}
noauth() { ! grep -q 'auth status' "$GLAB_LOG" || fail "$1: glab auth status was called"; }
export SMOKE_ORIGIN=gitlab
L="gitlab preflight: a healthy setup adds no line"
pfc "$GL"
expect 0 "" "$L"
[ ! -s "$WORK/out" ] || fail "$L"
[ "$(head -n 1 "$CURL_LOG" | cut -d' ' -f1)" = "-q" ] || fail "$L: curl does not start with -q"
grep -qF 'https://gitlab.example.com:8443/api/v4/version' "$CURL_LOG" || fail "$L: curl URL"
L="gitlab preflight: glab missing is named"
mkdir -p "$WORK/noglbin"
for t in jq python3 perl; do ln -sf "$(command -v "$t")" "$WORK/noglbin/$t"; done
ln -sf "$WORK/glbin/curl" "$WORK/noglbin/curl"
for t in "$WORK"/bin/*; do [ "$(basename "$t")" = glab ] || ln -sf "$t" "$WORK/noglbin/$(basename "$t")"; done
( PATH="$WORK/noglbin:/usr/bin:/bin"; ! command -v glab >/dev/null 2>&1 ) || fail "$L: glab still on the no-glab PATH"
PF_SNIPPET='PATH="$WORK/noglbin:/usr/bin:/bin"; . .claude/lib/team-profile.sh; team_profile_load; team_profile_preflight "$PWD"' pfc "$GL"
expect 0 "glab not on PATH — required for pr_provider=gitlab" "$L"
L="gitlab preflight: the endpoint check names a missing glab, not a config read"
PF_SNIPPET='PATH="$WORK/noglbin:/usr/bin:/bin"; . .claude/lib/team-profile.sh; team_profile_load; team_gl_endpoint_problem; echo "rc=$?"' pfc "$GL"
expect 0 "glab not on PATH — required for pr_provider=gitlab" "$L"
has "rc=1" "$WORK/out" || fail "$L: rc"
! has "cannot read glab's configuration" "$WORK/out" || fail "$L"
L="gitlab preflight: a glab endpoint on another port is refused without an auth call"
pfc "$GL" GLAB_API_HOST=gitlab.example.com:443
expect 0 "glab is configured for gitlab.example.com:443 over https, not https://gitlab.example.com:8443" "$L"
noauth "$L"
pfc "$GL" GLAB_PROTO=http
expect 0 "over http, not https://gitlab.example.com:8443" "$L (protocol)"; noauth "$L"
pfc "$GL" GLAB_SUBFOLDER_CFG=gl
expect 0 "glab has a subfolder for gitlab.example.com" "$L (subfolder)"; noauth "$L"
pfc "$GL" GLAB_API_HOST=user:s3cret@gitlab.example.com:8443
expect 0 "glab's api_host for gitlab.example.com is not a host[:port]" "$L (user info)"; noauth "$L"
! has s3cret "$WORK/out" || fail "gitlab preflight: a malformed api_host is echoed"
pfc "$GL" GLAB_API_HOST=gitlab.example.com:8443/x
expect 0 "glab's api_host for gitlab.example.com is not a host[:port]" "$L (a path)"; noauth "$L"
pfc "$GL" GLAB_API_HOST=gitlab.example.com
expect 0 "glab is configured for gitlab.example.com over https" "$L (port 443 by default)"; noauth "$L"
pfc "$GL" GLAB_SKIP_CFG=true
expect 0 "glab skips TLS verification for gitlab.example.com" "$L (skip_tls_verify)"; noauth "$L"
for sk in 1 t TRUE; do
  pfc "$GL" "GLAB_SKIP_CFG=$sk"
  expect 0 "glab skips TLS verification for gitlab.example.com" "$L (skip_tls_verify=$sk)"; noauth "$L"
done
pfc "$GL" GLAB_SKIP_CFG=false
expect 0 "" "$L (skip_tls_verify=false)"
[ ! -s "$WORK/out" ] || fail "$L (skip_tls_verify=false)"
pfc "$GL" GLAB_SKIP_TLS_VERIFY=1
expect 0 "glab skips TLS verification for gitlab.example.com" "$L (GLAB_SKIP_TLS_VERIFY)"; noauth "$L"
L="gitlab preflight: glab not logged in names the login line"
pfc "$GL" GLAB_AUTH_RC=1 "GLAB_AUTH_OUT=no token"
expect 0 "glab is not logged in to gitlab.example.com (or cannot reach it) — run: glab auth login --hostname gitlab.example.com --api-host gitlab.example.com:8443 --api-protocol https" "$L"
L="gitlab preflight: an untrusted certificate is named in one line"
pfc "$GL" GLAB_AUTH_RC=1 "GLAB_AUTH_OUT=x509: certificate signed by unknown authority" CURL_RC=60 \
  SMOKE_GL_URL=https://gitlab.example.com:8443/group/sub/widgets.git STUB_GIT_LSREMOTE_CERT=1
expect 0 "the certificate of gitlab.example.com is not trusted by git, glab, curl" "$L"
[ "$(wc -l < "$WORK/out" | tr -d ' ')" = 1 ] || fail "$L: more than one line"
! has "not logged in" "$WORK/out" || fail "$L: a login line beside the certificate line"
pfc "$GL" CURL_RC=60
expect 0 "is not trusted by curl —" "gitlab preflight: curl alone distrusting the certificate is named"
[ "$(wc -l < "$WORK/out" | tr -d ' ')" = 1 ] || fail "gitlab preflight: curl alone distrusting the certificate is named"
pfc "$GL" CURL_RC=7
expect 0 "" "gitlab preflight: curl unreachable alone adds no line"
[ ! -s "$WORK/out" ] || fail "gitlab preflight: curl unreachable alone adds no line"
L="preflight: github and azure-devops get no profile-preflight line"
pfc "$DTS | .teams.pr_provider = \"azure-devops\""
expect 0 "" "$L"; [ ! -s "$WORK/out" ] || fail "$L (azure-devops)"
export SMOKE_ORIGIN=github
pfc '.teams.pr_provider = "github" | .teams.github = {repo: "acme/widgets"}'
expect 0 "" "$L"; [ ! -s "$WORK/out" ] || fail "$L (github)"
export SMOKE_ORIGIN=gitlab
L="gitlab preflight: team_ticket_checks carries the profile-preflight line"
PF_SNIPPET='PATH="$WORK/glbin:$PATH"; . .claude/lib/team-lib.sh; TEAM_PROBLEMS=(); team_ticket_checks "$PWD" AB-798 feature/AB-798-x origin/develop; printf "%s\n" "${TEAM_PROBLEMS[@]}"' \
  pfc "$GL" GLAB_AUTH_RC=1
expect 0 "glab is not logged in to gitlab.example.com" "$L"
L="gitlab preflight: the /start-team block stops a new start on a problem line"
awk '$0 == "# start-team:profile-preflight" { f = 1 } f && $0 == "```" { exit } f { print }' \
  "$SRC/.claude/commands/start-team.md" > "$WORK/start-preflight.sh"
[ "$(wc -l < "$WORK/start-preflight.sh")" -gt 1 ] || fail "$L: no marked block in start-team.md"
STB='PATH="$WORK/glbin:$PATH" bash "$WORK/start-preflight.sh"'
PF_SNIPPET="$STB" pfc "$GL"
expect 0 "trunk: " "$L (healthy)"; has "tracker: " "$WORK/out" || fail "$L (healthy: tracker)"
PF_SNIPPET="$STB" pfc "$GL" GLAB_AUTH_RC=1
expect 3 "glab is not logged in to gitlab.example.com" "$L (problem line)"
! has "trunk: " "$WORK/out" || fail "$L: the start went on after a problem line"
PF_SNIPPET="$STB" pfc "$GL | del(.gitlab)"
expect 2 "teams.gitlab.web.scheme is required" "$L (profile refusal)"
unset SMOKE_ORIGIN

# ---- (20) pr_provider=bitbucket: the block (teams.bitbucket // bitbucket) -----------------------
BB_BLOCK='{workspace: "acme", repo: "widgets", repository_uuid: "{11111111-2222-3333-4444-555555555555}"}'
BB=".teams.tracker = \"jira\" | .teams.pr_provider = \"bitbucket\" | .bitbucket = $BB_BLOCK"
L="bitbucket: a valid block loads and exports TEAM_BB_*"
peek "$BB | .bitbucket.workspace = \"ACME\" | .bitbucket.repo = \"Widgets\"" \
  'printf "%s\n" "$TEAM_BB_WORKSPACE|$TEAM_BB_REPO|$TEAM_BB_UUID"'
expect 0 'acme|widgets|{11111111-2222-3333-4444-555555555555}' "$L"
L="bitbucket: teams.bitbucket wins whole over the top-level block"
peek "$BB | .teams.bitbucket = ($BB_BLOCK | .repo = \"other\")" 'printf "%s\n" "$TEAM_BB_REPO"'
expect 0 "other" "$L"
peek "$BB | .teams.bitbucket = ($BB_BLOCK | del(.repository_uuid))" 'echo reached'
expect 2 "teams.bitbucket.repository_uuid is required for pr_provider=bitbucket" "$L"
! has reached "$WORK/out" || fail "$L"
L="bitbucket: each missing or malformed block field is refused, naming it"
bb_bad() {  # bb_bad <jq edit> <field>
  peek "$BB | $1" 'echo reached'
  expect 2 "teams.bitbucket.$2 is required for pr_provider=bitbucket" "$L ($1)"
  ! has reached "$WORK/out" || fail "$L ($1)"
}
bb_bad 'del(.bitbucket)' workspace
for v in '""' '"a/b"' '"x y"' null; do bb_bad ".bitbucket.workspace = $v" workspace; done
for v in '"w.git"' '""' '"a/b"'; do bb_bad ".bitbucket.repo = $v" repo; done
for v in null '"11111111-2222-3333-4444-555555555555"' '"{11111111-2222-3333-4444-55555555555A}"' \
  '"{1111-2222-3333-4444-555555555555}"' '"{11111111-2222-3333-4444-555555555555}x"'; do
  bb_bad ".bitbucket.repository_uuid = $v" repository_uuid
done
L="bitbucket: starter_root with bitbucket is refused at load"
peek "$BB | .teams.starter_root = \"../starter\"" 'echo reached'
expect 2 "teams.starter_root is not supported with pr_provider=bitbucket" "$L"
! has reached "$WORK/out" || fail "$L"
peek ".teams.starter_root = \"../starter\"" 'echo reached'
expect 0 "reached" "$L (another provider keeps starter_root)"

# ---- (21) bitbucket: origin's fetch and every push URL bind to the block ------------------------
export SMOKE_ORIGIN=bitbucket
BREQ='team_profile_require_supported; printf "%s|reached\n" "$TEAM_BB_ORIGIN"'
peek "$BB" "$BREQ"
expect 0 "bitbucket.org/acme/widgets|reached" "bitbucket: an SSH origin on ssh.bitbucket.org binds to the block"
L="bitbucket: a mismatched origin host, path, https port or push URL is refused"
bb_origin() {  # bb_origin <rc> <text> <VAR=value>… — one origin case; the variables are unset after
  local kv rc="$1" text="$2"
  shift 2
  for kv in "$@"; do export "$kv"; done
  peek "$BB" "$BREQ"
  expect "$rc" "$text" "$L ($*)"
  [ "$rc" = 0 ] || ! has reached "$WORK/out" || fail "$L ($*)"
  for kv in "$@"; do unset "${kv%%=*}"; done
}
BNOT="is not teams.bitbucket bitbucket.org/acme/widgets"
bb_origin 2 "$BNOT" SMOKE_BB_URL=git@ssh.bitbucket.org:acme/other.git
bb_origin 2 "$BNOT" SMOKE_BB_URL=git@gitlab.com:acme/widgets.git
bb_origin 2 "$BNOT" SMOKE_BB_URL=https://bitbucket.org:8443/acme/widgets.git
bb_origin 2 "$BNOT" SMOKE_BB_URL=http://bitbucket.org/acme/widgets.git
bb_origin 2 "$BNOT" SMOKE_BB_URL=https://ssh.bitbucket.org/acme/widgets.git
bb_origin 2 "origin push URL git@ssh.bitbucket.org:evil/widgets.git $BNOT" \
  "SMOKE_BB_PUSH=$BB_URL|git@ssh.bitbucket.org:evil/widgets.git"
bb_origin 2 "origin has no readable push URL" SMOKE_BB_PUSH_FAIL=1
bb_origin 2 "serves SSH only on ssh.bitbucket.org" SMOKE_BB_URL=git@bitbucket.org:acme/widgets.git
bb_origin 0 "reached" SMOKE_BB_URL=https://user@bitbucket.org/ACME/widgets.git
bb_origin 0 "reached" SMOKE_BB_URL=ssh://git@ssh.bitbucket.org/acme/widgets
bb_origin 2 "$BNOT" SMOKE_BB_URL=https://user:tok3n@bitbucket.org/acme/other.git
! has tok3n "$WORK/out" || fail "bitbucket: a refusal prints no URL user info"
unset SMOKE_ORIGIN

# ---- (22) bitbucket: team-new refuses a mismatched origin before any side effect ----------------
export SMOKE_ORIGIN=bitbucket SMOKE_BB_URL=git@ssh.bitbucket.org:acme/other.git
setprofile "$BB"
: > "$STUB_LOG"
L="bitbucket: team-new refuses a mismatched origin before the clone"
run "$MAIN" $NEW theta AB-801 feature/AB-801-x origin/develop brainstorm
expect 2 "is not teams.bitbucket" "$L"
[ ! -e "$WORK/main-theta" ] || fail "$L (clone left)"
! grep -q tmux "$STUB_LOG" || fail "$L (tmux reached)"
unset SMOKE_BB_URL SMOKE_ORIGIN

# ---- (23) bitbucket: the base must carry the bitbucket PR layer and the same block --------------
bbbase() {  # bbbase <ref> <profile jq filter> [omitted path] — a commit on HEAD, work tree untouched
  local idx="$WORK/bb.idx" sha p tree c
  rm -f "$idx"
  GIT_INDEX_FILE="$idx" git -C "$MAIN" read-tree HEAD
  sha="$(smoke_profile "$2" | git -C "$MAIN" hash-object -w --stdin)"
  GIT_INDEX_FILE="$idx" git -C "$MAIN" update-index --add --cacheinfo "100644,$sha,.claude/project-profile.json"
  sha="$(printf '%s\n' '#!/usr/bin/env bash' "${BB_MARK:-# team-pr-adapter: bitbucket}" 'exit 0' \
    | git -C "$MAIN" hash-object -w --stdin)"
  GIT_INDEX_FILE="$idx" git -C "$MAIN" update-index --add --cacheinfo "100644,$sha,.claude/lib/team-pr-bitbucket.sh"
  for p in $GL_PROMPTS; do
    sha="$(printf 'bitbucket %s block\n' "$p" | git -C "$MAIN" hash-object -w --stdin)"
    GIT_INDEX_FILE="$idx" git -C "$MAIN" update-index --add --cacheinfo "100644,$sha,.claude/team/pr/bitbucket-$p.md"
  done
  [ -z "${3:-}" ] || GIT_INDEX_FILE="$idx" git -C "$MAIN" update-index --force-remove "$3"
  tree="$(GIT_INDEX_FILE="$idx" git -C "$MAIN" write-tree)"
  c="$(git -C "$MAIN" commit-tree -p HEAD -m bb-base "$tree")"
  [ -z "${3:-}" ] || ! git -C "$MAIN" cat-file -e "$c:$3" 2>/dev/null \
    || fail "bitbucket base: fixture still holds $3"
  git -C "$MAIN" update-ref "refs/heads/$1" "$c"
}
setprofile "$BB"
bbbase bb-ok "$BB"
glcheck bb-ok
expect 0 "none" "bitbucket base: a matching base passes"
L="bitbucket base: the base must carry the bitbucket PR layer and the same block"
i=0
for p in .claude/lib/team-pr-bitbucket.sh $(for q in $GL_PROMPTS; do printf '.claude/team/pr/bitbucket-%s.md ' "$q"; done); do
  i=$((i + 1)); bbbase "bb-miss-$i" "$BB" "$p"; glcheck "bb-miss-$i"
  expect 0 "base bb-miss-$i cannot run pr_provider=bitbucket" "$L (no $p)"
done
BB_MARK='# team-pr-adapter: bitbucketx' bbbase bb-mark "$BB"; glcheck bb-mark
expect 0 "base bb-mark cannot run pr_provider=bitbucket" "$L (an unmarked adapter)"
bbbase bb-other "$BB | .bitbucket.repo = \"other\""; glcheck bb-other
expect 0 "base bb-other cannot run pr_provider=bitbucket" "$L (another block)"
bbbase bb-gh "$BB | .teams.pr_provider = \"github\""; glcheck bb-gh
expect 0 "base bb-gh cannot run pr_provider=bitbucket" "$L (another pr_provider)"
setprofile

echo "team-profile-smoke: OK"
