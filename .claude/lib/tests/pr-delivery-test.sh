#!/usr/bin/env bash
# Offline test of the PR delivery resolver (.claude/lib/pr-delivery.sh show | setup, #611): builds
# fixture git repos (a committed profile and .gitignore, an optional .claude/pr.local.json, team and
# worker markers) and runs the resolver through its CLI, the entry point the commands call. Checks
# precedence per key, the strict local file, project validation, the checkout contexts, the path
# labels, the setup op and two clones of one project. Temp dirs only; nothing touches this checkout.
#
# Usage: bash .claude/lib/tests/pr-delivery-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"

R="$ROOT/.claude/lib/pr-delivery.sh"
W="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$W"' EXIT
FAILS=()
N=0
check() {  # check <rc> <case>
  N=$((N + 1))
  if [ "$1" -eq 0 ]; then echo "PASS $2"; else echo "FAIL [$2]"; FAILS+=("$2"); fi
}
finish() {
  [ "${#FAILS[@]}" -eq 0 ] || exit 1
  echo "pr-delivery-test: OK ($N checks)"
  exit 0
}
G() { git -c user.email=t@t -c user.name=t -c init.defaultBranch=main "$@"; }
# mkrepo <name> <profile json | -> → a fixture repo whose one commit holds .gitignore and the profile
mkrepo() {
  local d="$W/$1"
  mkdir -p "$d/.claude"
  G -C "$d" init -q
  printf '%s\n' '.claude/pr.local.json' > "$d/.gitignore"
  [ "$2" = - ] || printf '%s\n' "$2" > "$d/.claude/project-profile.json"
  G -C "$d" add -A
  G -C "$d" commit -q -m fixture
  printf '%s' "$d"
}
loc() { printf '%s\n' "$2" > "$1/.claude/pr.local.json"; }  # loc <repo> <local file text>
# run <repo> <args…> → RC, OUT (stdout), ERR (stderr), read apart
run() {
  local d="$1"; shift
  bash "$R" "$@" --root "$d" > "$W/out" 2> "$W/err"
  RC=$?
  OUT="$(cat "$W/out")"; ERR="$(cat "$W/err")"
}
rec() { printf '%s\n' "$OUT" | sed -n "s/^$1=//p"; }  # rec <key> → its value
is() { [ "$(rec "$1")" = "$2" ]; }                     # is <key> <value>
# refused → exit 2, nothing on stdout, an `error: … — repair: …` line on stderr
refused() { [ "$RC" -eq 2 ] && [ -z "$OUT" ] && printf '%s\n' "$ERR" | grep -q '^error: .* — repair: '; }

# ---- 1: precedence per key ----
ok=0
d="$(mkrepo c1 '{"schema":1,"workflow":{"pr_open":true}}')"
loc "$d" '{"solo_merge":true}'
run "$d"
[ "$RC" -eq 0 ] && is context solo && is pr_open true && is pr_open_source project \
  && is solo_merge true && is solo_merge_source local && is local_file valid || ok=1
d="$(mkrepo c1b '{"schema":1,"workflow":{}}')"
run "$d"
[ "$RC" -eq 0 ] && is pr_open false && is pr_open_source default && is solo_merge false \
  && is solo_merge_source default && is local_file absent || ok=1
check "$ok" "precedence: local over project over default, per key"

# ---- 2: a local false wins ----
ok=0
d="$(mkrepo c2 '{"workflow":{"pr_open":true,"solo_merge":true}}')"
loc "$d" '{"pr_open":false}'
run "$d"
[ "$RC" -eq 0 ] && is pr_open false && is pr_open_source local && is solo_merge true \
  && is solo_merge_source project && is path merge-deferred || ok=1
check "$ok" "local false wins over project true"

# ---- 3: the strict local file ----
ok=0
d="$(mkrepo c3a '{"workflow":{}}')"
loc "$d" '{"pr_open":true}'
G -C "$d" add -f .claude/pr.local.json; G -C "$d" commit -q -m tracked
run "$d"; refused && printf '%s\n' "$ERR" | grep -q 'tracked' || { ok=1; echo "  tracked: $RC $ERR"; }
d="$(mkrepo c3b '{"workflow":{}}')"
printf '%s\n' 'other' > "$d/.gitignore"
loc "$d" '{"pr_open":true}'
run "$d"; refused && printf '%s\n' "$ERR" | grep -q 'not ignored' \
  && printf '%s\n' "$ERR" | grep -q 'repair: .*\.gitignore' || { ok=1; echo "  unignored: $RC $ERR"; }
d="$(mkrepo c3c '{"workflow":{}}')"
printf '%s\n' '{"pr_open":true}' > "$W/real.json"
ln -s "$W/real.json" "$d/.claude/pr.local.json"
run "$d"; refused || { ok=1; echo "  symlink: $RC $ERR"; }
d="$(mkrepo c3d '{"workflow":{}}')"
mkdir -p "$W/realdir"; mv "$d/.claude/project-profile.json" "$W/realdir/"
rmdir "$d/.claude"; ln -s "$W/realdir" "$d/.claude"
loc "$d" '{"pr_open":true}'
run "$d"; refused || { ok=1; echo "  .claude symlink: $RC $ERR"; }
d="$(mkrepo c3e '{"workflow":{}}')"
for bad in '{' '[]' '{"pr_opne":true}' '{"pr_open":"true"}' '{"pr_open":true}{"pr_open":false}' \
           '' '{"":true}' '{"pr_open":"false","pr_open":true}' '{"pr_open":true,"pr_open":true}' 'null' \
           '{"pr_open":{"a":1},"pr_open":true}' '{"pr_open":[1],"pr_open":true}'; do
  printf '%s' "$bad" > "$d/.claude/pr.local.json"
  run "$d"
  refused || { ok=1; echo "  content [$bad]: $RC $OUT $ERR"; }
done
printf '%s' '{"pr_opne":true}' > "$d/.claude/pr.local.json"
run "$d"; printf '%s\n' "$ERR" | grep -q 'pr_opne' || { ok=1; echo "  key not named: $ERR"; }
rm "$d/.claude/pr.local.json"; mkdir "$d/.claude/pr.local.json"
run "$d"; refused || { ok=1; echo "  directory: $RC $ERR"; }
check "$ok" "strict local file"

# ---- 4: invalid project values ----
ok=0
d="$(mkrepo c4a '{"workflow":{"solo_merge":"yes"}}')"
run "$d"; refused && printf '%s\n' "$ERR" | grep -qF '/setup:start --rerun' || { ok=1; echo "  yes: $ERR"; }
d="$(mkrepo c4b '{"workflow":')"
run "$d"; refused || { ok=1; echo "  not json: $ERR"; }
d="$(mkrepo c4c '{"workflow":{}}{"workflow":{}}')"
run "$d"; refused || { ok=1; echo "  two objects: $ERR"; }
check "$ok" "invalid project value exits 2"

# ---- 5: team contexts never read the local file ----
ok=0
d="$(mkrepo c5 '{"workflow":{"pr_open":true,"solo_merge":true}}')"
loc "$d" '{'
mkdir -p "$d/.agents/team/anchors"
printf '{}\n' > "$d/.agents/team/session.json"
run "$d"
[ "$RC" -eq 0 ] && is context team && is reason role-session && is pr_open false && is pr_open_source team \
  && is solo_merge false && is solo_merge_source team && is local_file ignored && is path team || { ok=1; echo "  session: $RC $OUT $ERR"; }
mv "$d/.agents/team/session.json" "$d/.agents/team/team.json"
run "$d"
[ "$RC" -eq 0 ] && is context team && is reason team-clone || { ok=1; echo "  clone: $RC $OUT"; }
rm "$d/.agents/team/team.json"
printf '%s\n' '{"branch":"feat/7-x"}' > "$d/.agents/team/anchors/alfa.json"
run "$d" --branch feat/7-x
[ "$RC" -eq 0 ] && is context team && is reason 'anchor alfa' && is local_file ignored || { ok=1; echo "  anchor: $RC $OUT"; }
run "$d" --branch other
[ "$RC" -eq 2 ] && [ -z "$OUT" ] || { ok=1; echo "  other branch: $RC $OUT"; }
check "$ok" "team context: role session, team clone, anchored branch — local file not read"

# ---- 6: a worker clone never chains to the merge ----
ok=0
d="$(mkrepo c6 '{"workflow":{"pr_open":true,"solo_merge":true}}')"
gd="$(G -C "$d" rev-parse --absolute-git-dir)"
case "$gd" in "$d"/*) ;; *) ok=1; echo "  git dir outside the fixture: $gd" ;; esac
mkdir -p "$gd/team-worker"; printf '{}\n' > "$gd/team-worker/provisioned.json"
run "$d"
[ "$RC" -eq 0 ] && is context worker && is reason worker-clone && is pr_open true \
  && is solo_merge false && is solo_merge_source worker && is path open || { ok=1; echo "  $RC $OUT $ERR"; }
check "$ok" "worker context forces solo_merge off"

# ---- 7: path labels ----
ok=0
pathfor() {  # pathfor <name> <workflow json> → PATH_ (path) and PRQ (pr_required)
  local d; d="$(mkrepo "$1" "{\"workflow\":$2}")"
  run "$d"; PATH_="$(rec path)"; PRQ="$(rec pr_required)"
}
pathfor p1 '{"pr_open":false,"solo_merge":false}'; [ "$PATH_" = prepare ] && [ "$PRQ" = unset ] || ok=1
pathfor p2 '{"pr_open":true,"solo_merge":false}'; [ "$PATH_" = open ] || ok=1
pathfor p3 '{"pr_open":true,"solo_merge":true}'; [ "$PATH_" = open-merge ] || ok=1
pathfor p4 '{"pr_open":false,"solo_merge":true}'; [ "$PATH_" = merge-deferred ] || ok=1
pathfor p5 '{"pr_required":false,"pr_open":true,"solo_merge":true}'; [ "$PATH_" = direct-push ] && [ "$PRQ" = false ] || ok=1
pathfor p6 '{"pr_required":true,"pr_open":true}'; [ "$PATH_" = open ] && [ "$PRQ" = true ] || ok=1
check "$ok" "path labels for the four combinations and direct push"

# ---- 8: the setup op ----
ok=0
S() { run "$1" setup --pr-required "$2" --pr-commands "$3" --provider "$4"; }
d="$(mkrepo s1 '{"workflow":{"pr_open":true}}')"
S "$d" true true github
[ "$RC" -eq 0 ] && is applies yes && is reason ok && is pr_open 'keep true' && is solo_merge ask || { ok=1; echo "  github: $OUT $ERR"; }
for p in azure-devops gitlab bitbucket; do S "$d" true true "$p"; is applies yes || { ok=1; echo "  $p: $OUT"; }; done
S "$d" false true github
is applies no && is reason direct-push && is pr_open drop && is solo_merge drop || { ok=1; echo "  direct: $OUT"; }
S "$d" true false github; is applies no && is reason pr-commands-off && is pr_open drop || ok=1
S "$d" true true none; is applies no && is reason pr-layer-off && is solo_merge drop || ok=1
S "$d" true true bitbucket-dc; is applies no && is reason 'unsupported-host bitbucket-dc' || ok=1
S "$d" true true other; is reason 'unsupported-host other' || ok=1
loc "$d" '{"pr_open":false,"solo_merge":true}'
S "$d" true true github; is pr_open 'keep true' && is solo_merge ask || { ok=1; echo "  local read: $OUT"; }
loc "$d" '{'
S "$d" true true github; [ "$RC" -eq 0 ] || { ok=1; echo "  invalid local read: $ERR"; }
d="$(mkrepo s2 -)"
S "$d" true true github; [ "$RC" -eq 0 ] && is applies yes && is pr_open ask && is solo_merge ask || { ok=1; echo "  no profile: $OUT $ERR"; }
d="$(mkrepo s3 '{"workflow":{"pr_open":false,"solo_merge":false}}')"
S "$d" true true gitlab; is pr_open 'keep false' && is solo_merge 'keep false' || { ok=1; echo "  both false: $OUT"; }
d="$(mkrepo s4 '{"workflow":{"pr_open":false}}')"
S "$d" true true github; is pr_open 'keep false' && is solo_merge ask || ok=1
d="$(mkrepo s5 '{"workflow":{"pr_open":"yes","solo_merge":true}}')"
S "$d" true true github; [ "$RC" -eq 0 ] && is pr_open ask && is solo_merge 'keep true' || { ok=1; echo "  invalid key: $OUT $ERR"; }
run "$d" setup --pr-required maybe --pr-commands true --provider github; refused || { ok=1; echo "  maybe: $ERR"; }
run "$d" setup --pr-required true --pr-commands true --provider github --bogus x; refused || ok=1
run "$d" setup --pr-required true --pr-commands true; refused || ok=1
run "$d" setup --pr-required true --pr-commands true --provider github --branch main; refused || ok=1
check "$ok" "setup op: applies, keep, ask, drop"

# ---- 9: two clones of one project ----
ok=0
src="$(mkrepo c9 '{"schema":1,"workflow":{"preset":"feature-branch"}}')"
G clone -q "$src" "$W/c9a"; G clone -q "$src" "$W/c9b"
loc "$W/c9a" '{"pr_open":true,"solo_merge":true}'
run "$W/c9a"; is path open-merge && is local_file valid || { ok=1; echo "  A: $OUT $ERR"; }
run "$W/c9b"; is path prepare && is local_file absent || { ok=1; echo "  B: $OUT $ERR"; }
[ -z "$(G -C "$W/c9a" status --porcelain)" ] && [ -z "$(G -C "$W/c9b" status --porcelain)" ] || ok=1
check "$ok" "two clones: override changes one clone only, git status clean"

# ---- 10: a solo-only project, run from its own directory ----
ok=0
d="$(mkrepo c10 '{"workflow":{"pr_open":true}}')"
[ ! -e "$d/.claude/team" ] && [ ! -e "$d/.agents/team" ] || ok=1
OUT="$(cd "$d" && bash "$R" 2> "$W/err")"; RC=$?
[ "$RC" -eq 0 ] && is context solo && is reason none && is path open || { ok=1; echo "  $RC $OUT $(cat "$W/err")"; }
check "$ok" "solo-only project without .claude/team resolves"

finish
