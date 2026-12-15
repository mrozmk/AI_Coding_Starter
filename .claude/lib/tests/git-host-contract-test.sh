#!/usr/bin/env bash
# Offline contract test of the recorded platform address (#485): runs the shipped
# `# setup-start:profile-write` block of /setup:start on fixture profiles (git_host and git_web
# written as one result, git_web dropped when the derived keys lack it), runs the /pr-create
# pr-link call as the command text spells it, resolves the origins /pr-merge's GitHub path takes
# its coordinates from, then literal checks of the screens, commands, the core plumbing, the sync
# inventory and the playbook's pr-host-api routing. Temp dirs only; nothing touches this
# checkout's profile.
#
# Usage: bash .claude/lib/tests/git-host-contract-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"

START=.claude/commands/setup/start.md
PRC=.claude/commands/pr-create.md
PRM=.claude/commands/pr-merge.md
PUSH=.claude/commands/push.md
CLI="$ROOT/.claude/lib/git_origin.py"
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
  echo "git-host-contract-test: OK ($N checks)"
  exit 0
}
has() { grep -qF -- "$2" "$ROOT/$1"; }
line_after() {  # line_after <file> <ERE> <after> → first matching line number > <after>
  grep -nE -- "$2" "$ROOT/$1" 2>/dev/null | cut -d: -f1 | awk -v a="$3" '$1 > a { print; exit }'
}
section() {  # section <file> <start ERE> <end ERE> → the lines from the start to before the end
  local a b
  a="$(line_after "$1" "$2" 0)"; [ -n "$a" ] || return 1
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

# ---- Part A: the shipped profile write ----
ok=0
extract "$START" '# setup-start:profile-write' "$W/write.sh" || ok=1
OWN="$(sed -n 's/.*The `workflow` keys A\.3 owns — `\([^`]*\)`.*/\1/p' "$ROOT/$START" 2>/dev/null | head -n 1)"
OWN="$(printf '%s' "$OWN" | jq -Rc 'split(" ") | map(select(. != ""))' 2>/dev/null)" || ok=1
[ -n "$OWN" ] || ok=1
if [ "$ok" -ne 0 ]; then check 1 "the profile-write block and the owned list are present"; finish; fi

fx() {  # fx <case> <profile json> [origin] → a fixture repo root holding the profile
  local d="$W/$1"
  mkdir -p "$d/.claude/lib"
  cp "$ROOT/.claude/lib/team-profile.sh" "$d/.claude/lib/"  # the profile write sources it (core)
  git -C "$d" init -q
  [ -z "${3:-}" ] || git -C "$d" remote add origin "$3"
  printf '%s\n' "$2" > "$d/.claude/project-profile.json"
  printf '%s' "$d"
}
prepare() {  # prepare <dir> <derived json> → PRC_, PDIR
  printf '%s\n' "$2" > "$1/derived.json"
  POUT="$(cd "$1" && STEP=prepare D=derived.json OWN="$OWN" JIRA_STARTED="" bash "$W/write.sh" 2>&1)"
  PRC_=$?
  PDIR="$(printf '%s\n' "$POUT" | tail -n 1)"
}
cand() { cat "$1/$PDIR/candidate.json"; }
WEB_A='{"scheme":"https","host":"a.example.com","port":null}'
REC="{\"git_host\":\"gitlab\",\"git_web\":$WEB_A,\"app_surface\":\"web\",\"workflow\":{},\"commands\":{}}"

ok=0
d="$(fx a1 "$REC")"
prepare "$d" '{"git_host":"gitlab","git_web":{"scheme":"https","host":"b.example.com","port":8443},"workflow":{},"commands":{}}'
[ "$PRC_" -eq 0 ] && cand "$d" | jq -e '.git_web.host == "b.example.com" and .git_web.port == 8443' > /dev/null || ok=1
A1="$(cand "$d" 2>/dev/null)"
check "$ok" "pair: a derived git_web replaces the recorded one"

ok=0
d="$(fx a2 "$REC")"
prepare "$d" '{"git_host":"none","workflow":{},"commands":{}}'
[ "$PRC_" -eq 0 ] && cand "$d" | jq -e '(has("git_web") | not) and .git_host == "none"' > /dev/null || ok=1
A2="$(cand "$d" 2>/dev/null)"
check "$ok" "pair: no derived git_web removes the recorded one"

ok=0
d="$(fx a3 "$REC")"
prepare "$d" '{"git_host":"other","workflow":{},"commands":{}}'
[ "$PRC_" -eq 0 ] && cand "$d" | jq -e '(has("git_web") | not) and .git_host == "other"' > /dev/null || ok=1
check "$ok" "pair: other platform keeps no address"

ok=0
for c in "$A1" "$A2"; do
  printf '%s\n' "$c" | jq -e '.app_surface == "web"' > /dev/null 2>&1 || ok=1
done
check "$ok" "pair: keys outside the pair are kept"

ok=0
d="$(fx a5 "$REC")"
prepare "$d" "{\"git_host\":\"gitlab\",\"git_web\":$WEB_A,\"workflow\":{},\"commands\":{}}"
[ "$PRC_" -eq 0 ] && [ "$(cand "$d" | jq -c .git_web)" = "$(printf '%s' "$WEB_A" | jq -c .)" ] || ok=1
has "$START" 'A kept Platform answer copies the recorded git_host and git_web into the derived keys' || ok=1
check "$ok" "pair: a kept platform answer keeps the address"

ok=0
d="$(fx a6 '{"git_host":"gitlab","workflow":{},"commands":{}}' ssh://git@git.example.com:2222/group/sub/repo.git)"
prepare "$d" '{"git_host":"gitlab","git_web":{"scheme":"https","host":"git.example.com","port":8443},"workflow":{},"commands":{}}'
[ "$PRC_" -eq 0 ] && (cd "$d" && STEP=commit DIR="$PDIR" bash "$W/write.sh") > /dev/null 2>&1 || ok=1
o="$(python3 -I "$CLI" resolve --root "$d" 2>/dev/null)" || ok=1
printf '%s\n' "$o" | jq -e '.web == "https://git.example.com:8443" and .auth_ok == true' > /dev/null 2>&1 || ok=1
has "$START" 'a recorded gitlab or bitbucket-dc platform without a valid git_web asks the web address even when kept' || ok=1
check "$ok" "pair: a legacy profile gets its address and resolves"

# ---- Part B: screens and commands ----
ok=0
has "$START" 'python3 -I .claude/lib/git_origin.py parse --origin' || ok=1
has "$START" 'host containing `gitlab`' && ok=1
for s in 'GitLab (self-hosted)' 'Bitbucket Data Center' 'Another platform (e.g. GitHub Enterprise)' \
         'asked unless the origin is HTTPS without an explicit port' \
         'With `git_host` `bitbucket-dc` or `other` leave all three commented'; do
  has "$START" "$s" || ok=1
done
section "$START" '^### A\.3' '^## Phase B' | grep -qF 'git_web' || ok=1
check "$ok" "setup:start asks the platform and the web address instead of guessing"

ok=0
has "$PRC" 'python3 -I .claude/lib/git_origin.py resolve' || ok=1
has "$PRC" '<web>/<path>/-/merge_requests/new' || ok=1
has "$PRC" '<web>/projects/<KEY>/repos/<slug>/pull-requests?create' || ok=1
has "$PRC" "git_origin.py pr-link --source '<BRANCH>' --dest '<DEST>'" || ok=1
has "$PRC" '`gitlab.*`' && ok=1
section "$PRC" '^### Step 1 ' '^### Step 2 ' | grep -qF 'git remote get-url origin' && ok=1
check "$ok" "pr-create builds links from the recorded address"

ok=0
has "$PUSH" 'git_origin.py redact --origin' || ok=1
has "$PUSH" 'allowed-tools: Bash(python3 -I .claude/lib/git_origin.py:*)' || ok=1
has .claude/skills/pr-comments/SKILL.md "relay the helper's own stderr reason verbatim" || ok=1
check "$ok" "push and pr-comments show no raw remote"

# ---- Part C: the pr-link call, /pr-merge coordinates, playbook routing, core plumbing ----
ok=0
call="$(grep -oF "python3 -I .claude/lib/git_origin.py pr-link --source '<BRANCH>' --dest '<DEST>'" "$ROOT/$PRC" | head -n 1)"
[ -n "$call" ] || ok=1
# Spliced by prefix/suffix, not ${x/p/r}: bash 5.2's patsub_replacement reads `&` in r as the match.
call="${call%%<BRANCH>*}feat/a&b${call#*<BRANCH>}"
call="${call%%<DEST>*}main${call#*<DEST>}"
call="${call%%.claude/lib/git_origin.py*}$CLI${call#*.claude/lib/git_origin.py}"
d="$(fx c7 '{"git_host":"gitlab","git_web":{"scheme":"https","host":"git.example.com","port":8443}}' ssh://git@git.example.com:2222/group/sub/repo.git)"
o="$(cd "$d" && bash -c "$call" 2>/dev/null)" || ok=1
[ "$o" = 'https://git.example.com:8443/group/sub/repo/-/merge_requests/new?merge_request%5Bsource_branch%5D=feat%2Fa%26b&merge_request%5Btarget_branch%5D=main' ] || ok=1
check "$ok" "pr-create: the shipped pr-link call survives a branch with &"

ok=0
i=0
for origin in git@github.com:Org/Repo.git https://github.com/Org/Repo.git ssh://git@github.com:22/Org/Repo.git; do
  i=$((i + 1))
  d="$(fx "c8-$i" '{"workflow":{},"commands":{}}' "$origin")"
  python3 -I "$CLI" resolve --root "$d" 2>/dev/null \
    | jq -e '.path == "Org/Repo" and .public_kind == "github"' > /dev/null || ok=1
done
has "$PRC" 'python3 -I .claude/lib/git_origin.py resolve' || ok=1
G="$(section "$PRM" '^## GitHub path' '^### Step G1 ')" || ok=1
printf '%s\n' "$G" | grep -qF 'python3 -I .claude/lib/git_origin.py resolve' || ok=1
printf '%s\n' "$G" | grep -qF 'the `path` of' || ok=1
printf '%s\n' "$G" | grep -qF 'from `origin` (`git@github.com:<o>/<r>.git` or' && ok=1
check "$ok" "pr-create and pr-merge resolve an ssh origin with a port to the same owner/repo"

ok=0
d="$(fx c9 '{"git_host":"github","workflow":{},"commands":{}}' https://gitlab.com/Org/Repo.git)"
python3 -I "$CLI" resolve --root "$d" 2>/dev/null \
  | jq -e '.kind == "github" and .public_kind == "gitlab"' > /dev/null || ok=1
# The section ends at Step G1, which holds the path's first gh call.
for s in '`public_kind`' 'exactly two non-empty segments' 'is not a github.com repository'; do
  printf '%s\n' "$G" | grep -qF -- "$s" || ok=1
done
check "$ok" "pr-merge refuses an origin off github.com before any gh call"

ok=0
d="$(fx c9az '{"git_host":"azure-devops"}' https://dev.azure.com/o/p/_git/r)"
python3 -I "$CLI" resolve --root "$d" 2>/dev/null | jq -e '.kind == "azure-devops"' > /dev/null || ok=1
# The profile value alone does not invent the kind: an unknown host stays unresolved.
d="$(fx c9az2 '{"git_host":"azure-devops"}' https://example.com/o/r.git)"
python3 -I "$CLI" resolve --root "$d" 2>/dev/null | jq -e '.kind == null' > /dev/null || ok=1
check "$ok" "git_host azure-devops resolves to kind azure-devops"

ok=0
L="$(grep -F -- '- `.agents/reference/pr-host-api.md`' "$ROOT/.claude/starter-sync-playbook.md" | head -n 1)"
for s in 'the `Exit codes:` paragraph of `§1` with the platform paragraph under it' \
         'the platform paragraph are added when missing' \
         'whatever the 3-way verdict of the whole file'; do
  printf '%s\n' "$L" | grep -qF -- "$s" || ok=1
done
S1="$(section .agents/reference/pr-host-api.md '^## 1\. ' '^## 2\. ')" || ok=1
for s in '**7** unsupported platform or refused token destination' \
         'git_web is not recorded for <host>' 'refusing to send GITLAB_TOKEN to <web>'; do
  printf '%s\n' "$S1" | grep -qF -- "$s" || ok=1
done
check "$ok" "the sync playbook carries the widened exit 7 text of pr-host-api §1"

ok=0
has .claude/hooks/lib/clearance-classes.json '".claude/hooks/lib/git_address.py"' || ok=1
has .claude/lib/team-roles.sh 'lib/git_address.py' || ok=1
has .claude/project-profile.json.example '"_git_web_doc"' || ok=1
has .claude/project-profile.json.example 'bitbucket-dc' || ok=1
has .claude/team/manifest.txt '!.claude/hooks/lib/git_address.py' || ok=1
has .claude/lib/team-setup.sh '.claude/hooks/lib/git_address.py' || ok=1
for f in .claude/starter-sync-playbook.md .claude/commands/maintain/sync-from-starter.md; do
  has "$f" 'git_address.py' && has "$f" 'git_origin.py' || ok=1
done
check "$ok" "the core parser is shipped, preflighted and synced"

# The starter's harness tests are never distributed (#607): the sync's no-task step and the
# playbook's own section name the three path forms and the one report line.
ok=0
NT="$(section .claude/commands/maintain/sync-from-starter.md '^1b\. ' '^1c\. ')" || ok=1
PB="$(section .claude/starter-sync-playbook.md '^### Harness tests ' '^### Category B ')" || ok=1
for n in '`.claude/lib/tests/**`' '`*.test.mjs` under `.claude/lib/`' '`.claude/lib/costs/tests/**`' \
  'N harness test files skipped — never distributed'; do
  printf '%s' "$NT" | grep -qF -- "$n" || ok=1
  printf '%s' "$PB" | grep -qF -- "$n" || ok=1
done
check "$ok" "the sync skips the harness tests without a task or a question"

finish
