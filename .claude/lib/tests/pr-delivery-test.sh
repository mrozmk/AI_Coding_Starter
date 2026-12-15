#!/usr/bin/env bash
# Offline test of the PR delivery resolver (.claude/lib/pr-delivery.sh show | setup, #611): builds
# fixture git repos (a committed profile and .gitignore, an optional .claude/pr.local.json, team and
# worker markers) and runs the resolver through its CLI, the entry point the commands call. Checks
# precedence per key, the strict local file, project validation, the checkout contexts, the path
# labels, the setup op and two clones of one project. Temp dirs only; nothing touches this checkout.
# #612: the third key (workflow.pr_open_unasked), create_question and the offline trunk-trust CLI
# (`trunk_trust.py value --offline`) over fixtures with a local bare origin — no network.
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

# ---- #612: trunk fixtures — a bare origin, a seed that pushes main, a clone on feat/x ----
TT="$ROOT/.claude/lib/trunk-trust/trunk_trust.py"
TTK=(--offline --path .claude/project-profile.json --key workflow.pr_open_unasked)
ON='{"workflow":{"pr_open":true,"pr_open_unasked":true}}'
OFF='{"workflow":{"pr_open":true}}'
model() { printf '# P\n\n### Branch model\n\n**Preset:** %s · **Trunk:** `%s` · **Integration:** `%s`\n' "$1" "$2" "$3"; }
# seedfiles <dir> <profile json> [<preset> <trunk> <integration>] → the seed's tracked files
seedfiles() {
  mkdir -p "$1/.claude/lib"
  model "${3:-feature-branch}" "${4:-main}" "${5:-main}" > "$1/CLAUDE.md"
  cp "$ROOT/.claude/lib/branch-model.sh" "$1/.claude/lib/"
  printf '%s\n' '.claude/pr.local.json' > "$1/.gitignore"
  printf '%s\n' "$2" > "$1/.claude/project-profile.json"
}
# mktrunk <name> <trunk profile json> → $W/<name>, a clone of $W/<name>.git (origin/HEAD set) on feat/x
mktrunk() {
  local s="$W/$1.seed"
  G init -q --bare "$W/$1.git"
  G init -q "$s"
  seedfiles "$s" "$2"
  G -C "$s" add -A; G -C "$s" commit -q -m trunk
  G -C "$s" push -q "$W/$1.git" main
  G clone -q "$W/$1.git" "$W/$1"
  G -C "$W/$1" switch -q -c feat/x
  printf '%s' "$W/$1"
}
# mkflow <name> <main profile> <develop profile> → a clone whose origin's default branch is develop,
# its Branch model gitflow (Trunk main, Integration develop)
mkflow() {
  local s="$W/$1.seed"
  G init -q --bare "$W/$1.git"
  G init -q "$s"
  seedfiles "$s" "$2" gitflow main develop
  G -C "$s" add -A; G -C "$s" commit -q -m trunk
  G -C "$s" switch -q -c develop
  printf '%s\n' "$3" > "$s/.claude/project-profile.json"; G -C "$s" commit -q -am develop
  G -C "$s" push -q "$W/$1.git" main develop
  G --git-dir="$W/$1.git" symbolic-ref HEAD refs/heads/develop
  G clone -q "$W/$1.git" "$W/$1"
  G -C "$W/$1" switch -q -c feat/x
  printf '%s' "$W/$1"
}
# onbranch <fx> <profile json> → the profile committed on the fixture's branch, not pushed
onbranch() { printf '%s\n' "$2" > "$1/.claude/project-profile.json"; G -C "$1" commit -q -am branch; }
# tt <fx> <args…> → RC, OUT, ERR of `trunk_trust.py value <args…> --root <fx>`, run as a script
tt() {
  local d="$1"; shift
  python3 -I -B "$TT" value "$@" --root "$d" > "$W/out" 2> "$W/err"
  RC=$?
  OUT="$(cat "$W/out")"; ERR="$(cat "$W/err")"
}
line() { printf '%s\n' "$OUT" | sed -n "${1}p"; }
nlines() { printf '%s\n' "$1" | awk 'END { print NR }'; }
has_err() { printf '%s\n' "$ERR" | grep -qF -- "$1"; }
note_has() { rec create_question_note | grep -qF -- "$1"; }
clean() { [ -z "$(G -C "$1" status --porcelain)" ]; }

# ---- 11: the trunk-trust CLI ----
ok=0
d="$(mktrunk t11a "$ON")"
tt "$d" "${TTK[@]}"
[ "$RC" -eq 0 ] && [ "$(line 1)" = true ] && [ "$(line 2)" = origin/main ] && [ -z "$ERR" ] || { ok=1; echo "  on: $RC $OUT $ERR"; }
d="$(mktrunk t11b "$OFF")"
tt "$d" "${TTK[@]}"
[ "$RC" -eq 0 ] && [ "$(line 1)" = absent ] || { ok=1; echo "  absent: $RC $OUT $ERR"; }
printf '%s\n' "$ON" > "$d/.claude/project-profile.json"
tt "$d" "${TTK[@]}"
[ "$RC" -eq 0 ] && [ "$(line 1)" = absent ] || { ok=1; echo "  working-tree edit: $RC $OUT $ERR"; }
d="$(mktrunk t11c '{"workflow":"x"}')"
tt "$d" "${TTK[@]}"
[ "$RC" -eq 0 ] && [ "$(line 1)" = absent ] || { ok=1; echo "  workflow not an object: $RC $OUT $ERR"; }
d="$(mktrunk t11d "$ON")"
G -C "$d" remote set-head origin --delete
tt "$d" "${TTK[@]}"
[ "$RC" -eq 3 ] && [ -z "$OUT" ] && [ "$(nlines "$ERR")" -eq 1 ] \
  && has_err '— repair: git remote set-head origin --auto' || { ok=1; echo "  no origin/HEAD: $RC $OUT $ERR"; }
d="$(mktrunk t11e '{"workflow":')"
tt "$d" "${TTK[@]}"
[ "$RC" -eq 3 ] && [ -z "$OUT" ] && has_err '— repair: ' || { ok=1; echo "  not json: $RC $OUT $ERR"; }
d="$(mktrunk t11f '{"workflow":{"pr_open_unasked":true},"x":NaN}')"
tt "$d" "${TTK[@]}"
[ "$RC" -eq 3 ] && [ -z "$OUT" ] && has_err '— repair: ' || { ok=1; echo "  NaN: $RC $OUT $ERR"; }
d="$(mktrunk t11g '[{"workflow":{"pr_open_unasked":true}}]')"
tt "$d" "${TTK[@]}"
[ "$RC" -eq 3 ] && [ -z "$OUT" ] || { ok=1; echo "  not an object: $RC $OUT $ERR"; }
tt "$W/t11a" --offline --path .claude/project-profile.json
[ "$RC" -eq 2 ] && [ -z "$OUT" ] && has_err 'usage: trunk_trust.py value --offline' || { ok=1; echo "  no --key: $RC $OUT $ERR"; }
tt "$W/t11a" --path .claude/project-profile.json --key workflow.pr_open_unasked
[ "$RC" -eq 2 ] && [ -z "$OUT" ] || { ok=1; echo "  no --offline: $RC $OUT $ERR"; }
check "$ok" "trunk-trust CLI: value at the Trunk, absent, refusal exit 3"

# ---- 12: the Trunk comes from the Branch model on origin's default branch ----
ok=0
d="$(mkflow t12a "$ON" "$OFF")"
tt "$d" "${TTK[@]}"
[ "$RC" -eq 0 ] && [ "$(line 1)" = true ] && line 2 | grep -qF 'origin/main (Trunk per CLAUDE.md on origin/develop)' \
  || { ok=1; echo "  key on main: $RC $OUT $ERR"; }
d="$(mkflow t12b "$OFF" "$ON")"
tt "$d" "${TTK[@]}"
[ "$RC" -eq 0 ] && [ "$(line 1)" = absent ] || { ok=1; echo "  key on develop only: $RC $OUT $ERR"; }
G -C "$d" replace "$(G -C "$d" rev-parse refs/remotes/origin/main)" "$(G -C "$d" rev-parse refs/remotes/origin/develop)"
tt "$d" "${TTK[@]}"
[ "$RC" -eq 0 ] && [ "$(line 1)" = absent ] || { ok=1; echo "  replace ref: $RC $OUT $ERR"; }
G -C "$d" update-ref -d refs/remotes/origin/main
tt "$d" "${TTK[@]}"
[ "$RC" -eq 3 ] && [ -z "$OUT" ] && has_err '— repair: ' || { ok=1; echo "  no origin/main: $RC $OUT $ERR"; }
check "$ok" "trunk-trust CLI: Trunk per the Branch model, not origin/HEAD"

# ---- 13: precedence of the third key and the local on-refusal ----
ok=0
ONMSG='.claude/pr.local.json turns pr_open_unasked on, but the project has it off — only the project turns it on'
d="$(mktrunk t13a "$ON")"
loc "$d" '{"pr_open_unasked":false}'
run "$d"
[ "$RC" -eq 0 ] && is pr_open_unasked false && is pr_open_unasked_source local || { ok=1; echo "  local false: $RC $OUT $ERR"; }
loc "$d" '{"pr_open_unasked":true}'
run "$d"
[ "$RC" -eq 0 ] && is pr_open_unasked true && is pr_open_unasked_source local || { ok=1; echo "  local true: $RC $OUT $ERR"; }
i=0
for p in '{"workflow":{"pr_open":true}}' '{"workflow":{"pr_open":true,"pr_open_unasked":false}}'; do
  i=$((i + 1)); d="$(mkrepo "t13b$i" "$p")"
  loc "$d" '{"pr_open_unasked":true}'
  run "$d"
  refused && has_err "$ONMSG" && has_err 'repair: remove the key or set it to false' || { ok=1; echo "  on-refusal [$p]: $RC $OUT $ERR"; }
done
d="$(mktrunk t13c '{"workflow":{"pr_open":true,"pr_open_unasked":false}}')"
loc "$d" '{"pr_open_unasked":true}'
run "$d"
refused && has_err "$ONMSG" || { ok=1; echo "  on-refusal, trunk off: $RC $OUT $ERR"; }
d="$(mkrepo t13d '{"workflow":{"pr_open":true,"pr_open_unasked":"yes"}}')"
run "$d"
refused && has_err '/setup:start --rerun' || { ok=1; echo "  project yes: $RC $OUT $ERR"; }
d="$(mkrepo t13e "$ON")"
loc "$d" '{"pr_open_unasked":"true"}'
run "$d"
refused || { ok=1; echo "  local string: $RC $OUT $ERR"; }
loc "$d" '{"pr_open_unasked":false,"x":1}'
run "$d"
refused && has_err '"x"' || { ok=1; echo "  local unknown key: $RC $OUT $ERR"; }
check "$ok" "unasked: precedence and the local on-refusal"

# ---- 14: off or absent key — the #611 question ----
ok=0
d="$(mkrepo t14a "$OFF")"
run "$d"
[ "$RC" -eq 0 ] && is create_question ask && is pr_open_unasked false && is pr_open_unasked_source default \
  && is pr_open_unasked_trunk not-read && is create_question_note none \
  && is path open && is pr_open true && is solo_merge false || { ok=1; echo "  absent: $RC $OUT $ERR"; }
d="$(mkrepo t14b '{"workflow":{"pr_open":true,"solo_merge":true}}')"
run "$d"
[ "$RC" -eq 0 ] && is create_question ask && is path open-merge && is solo_merge true || { ok=1; echo "  open-merge: $RC $OUT $ERR"; }
d="$(mkrepo t14c '{"workflow":{"pr_open":false,"pr_open_unasked":true}}')"
run "$d"
[ "$RC" -eq 0 ] && is create_question none && is path prepare && is pr_open false || { ok=1; echo "  pr_open off: $RC $OUT $ERR"; }
d="$(mktrunk t14d '{"workflow":{"pr_required":false,"pr_open":true,"pr_open_unasked":true}}')"
run "$d"
[ "$RC" -eq 0 ] && is path direct-push && is create_question ask && is pr_open_unasked true \
  && is pr_open_unasked_trunk not-read && is create_question_note none || { ok=1; echo "  direct push: $RC $OUT $ERR"; }
check "$ok" "create_question: off or absent key asks as under #611"

# ---- 15: key on at the Trunk and in the checkout ----
ok=0
ALL='{"workflow":{"pr_required":true,"pr_open":true,"solo_merge":true,"pr_open_unasked":true}}'
d="$(mktrunk t15 "$ALL")"
run "$d"
[ "$RC" -eq 0 ] && is create_question skip && is pr_open_unasked_trunk true && is create_question_note none \
  && is path open-merge && is pr_open_unasked true && is pr_open_unasked_source project || { ok=1; echo "  skip: $RC $OUT $ERR"; }
onbranch "$d" '{"workflow":{"pr_required":true,"pr_open":true,"solo_merge":true,"pr_open_unasked":true,"merge":"squash"}}'
run "$d"
[ "$RC" -eq 0 ] && is create_question skip || { ok=1; echo "  unrelated change: $RC $OUT $ERR"; }
gd="$(G -C "$d" rev-parse --absolute-git-dir)"
mkdir -p "$gd/team-worker"; printf '{}\n' > "$gd/team-worker/provisioned.json"
run "$d"
[ "$RC" -eq 0 ] && is context worker && is create_question skip && is solo_merge false && is path open || { ok=1; echo "  worker: $RC $OUT $ERR"; }
check "$ok" "create_question: key on trunk and on the branch → skip"

# ---- 16: key on the branch only ----
ok=0
d="$(mktrunk t16a "$OFF")"
onbranch "$d" "$ON"
run "$d"
[ "$RC" -eq 0 ] && is create_question ask && is pr_open_unasked_trunk false \
  && note_has 'workflow.pr_open_unasked is not on at origin/main' && note_has '(repair: merge it, then git fetch)' \
  || { ok=1; echo "  branch only: $RC $OUT $ERR"; }
d="$(mktrunk t16b "$ON")"
onbranch "$d" '{"workflow":{"pr_open":true,"pr_open_unasked":false}}'
run "$d"
[ "$RC" -eq 0 ] && is create_question ask && is pr_open_unasked_trunk not-read && is create_question_note none \
  || { ok=1; echo "  trunk only: $RC $OUT $ERR"; }
check "$ok" "create_question: key only on the branch → ask with note"

# ---- 17: a trunk state the resolver cannot establish ----
ok=0
d="$(mktrunk t17a "$ON")"
G -C "$d" remote set-head origin --delete
run "$d"
[ "$RC" -eq 0 ] && is create_question ask && is pr_open_unasked_trunk unknown \
  && note_has 'repair: git remote set-head origin --auto' && clean "$d" || { ok=1; echo "  no origin/HEAD: $RC $OUT $ERR"; }
d="$(mktrunk t17b "$ON")"
G -C "$d" update-ref -d refs/remotes/origin/main
run "$d"
[ "$RC" -eq 0 ] && is create_question ask && is pr_open_unasked_trunk unknown && clean "$d" \
  || { ok=1; echo "  no origin/main: $RC $OUT $ERR"; }
d="$(mktrunk t17c '{"workflow":{"pr_open":true,"pr_open_unasked":true},"x":NaN}')"
onbranch "$d" "$ON"
run "$d"
[ "$RC" -eq 0 ] && is create_question ask && is pr_open_unasked_trunk unknown && clean "$d" \
  || { ok=1; echo "  NaN on trunk: $RC $OUT $ERR"; }
check "$ok" "create_question: unknown trunk state → ask with repair"

# ---- 18: a team context ----
ok=0
d="$(mktrunk t18 "$ON")"
mkdir -p "$d/.agents/team"; printf '{}\n' > "$d/.agents/team/session.json"
run "$d"
[ "$RC" -eq 0 ] && is context team && is pr_open_unasked false && is pr_open_unasked_source team \
  && is pr_open_unasked_trunk not-read && is create_question none && is create_question_note none \
  || { ok=1; echo "  team: $RC $OUT $ERR"; }
check "$ok" "team context reports the key off"

# ---- 19: the setup op and the Q14 decision ----
ok=0
d="$(mkrepo t19a '{"workflow":{}}')"
run "$d" setup --pr-required true --pr-commands true --provider github
[ "$RC" -eq 0 ] && is applies yes && is reason ok && is pr_open ask && is solo_merge ask && is pr_open_unasked pending \
  || { ok=1; echo "  pending: $RC $OUT $ERR"; }
run "$d" setup --pr-required false --pr-commands true --provider github
[ "$RC" -eq 0 ] && is applies no && is pr_open drop && is pr_open_unasked drop || { ok=1; echo "  no pr: $RC $OUT $ERR"; }
SU() { run "$1" setup --pr-required true --pr-commands true --provider github --pr-open "$2" --solo-merge "$3"; }
SU "$d" true true
[ "$RC" -eq 0 ] && is applies yes && is pr_open ask && is solo_merge ask && is pr_open_unasked ask || { ok=1; echo "  ask: $RC $OUT $ERR"; }
d="$(mkrepo t19b '{"workflow":{"pr_open":true,"solo_merge":true,"pr_open_unasked":true}}')"
SU "$d" true true
[ "$RC" -eq 0 ] && is pr_open_unasked 'keep true' && is pr_open 'keep true' || { ok=1; echo "  keep true: $RC $OUT $ERR"; }
d="$(mkrepo t19c '{"workflow":{"pr_open_unasked":false}}')"
SU "$d" true true
[ "$RC" -eq 0 ] && is pr_open_unasked 'keep false' || { ok=1; echo "  keep false: $RC $OUT $ERR"; }
SU "$d" false true
[ "$RC" -eq 0 ] && is pr_open_unasked drop || { ok=1; echo "  pr_open off: $RC $OUT $ERR"; }
SU "$d" true false
[ "$RC" -eq 0 ] && is pr_open_unasked drop || { ok=1; echo "  solo_merge off: $RC $OUT $ERR"; }
run "$d" setup --pr-required true --pr-commands true --provider github --pr-open true
refused || { ok=1; echo "  one flag: $RC $OUT $ERR"; }
run "$d" setup --pr-required true --pr-commands true --provider github --pr-open maybe --solo-merge true
refused || { ok=1; echo "  maybe: $RC $OUT $ERR"; }
run "$d" show --pr-open true
refused || { ok=1; echo "  show flag: $RC $OUT $ERR"; }
check "$ok" "setup op: pr_open_unasked pending, drop, keep, ask"

# ---- 20: the caller's git environment and the transport ----
ok=0
dA="$(mktrunk t20a "$ON")"; dB="$(mktrunk t20b "$OFF")"
envrun() {  # envrun <env assignments…> → the resolver from $dA with no --root
  OUT="$(cd "$dA" && env "$@" bash "$R" 2> "$W/err")"; RC=$?; ERR="$(cat "$W/err")"
}
envrun GIT_DIR="$dB/.git" GIT_WORK_TREE="$dB"
refused && has_err 'GIT_DIR' || { ok=1; echo "  GIT_DIR: $RC $OUT $ERR"; }
envrun GIT_WORK_TREE="$dB"
refused && has_err 'GIT_WORK_TREE' || { ok=1; echo "  GIT_WORK_TREE: $RC $OUT $ERR"; }
envrun HOME="$HOME"
[ "$RC" -eq 0 ] && is create_question skip || { ok=1; echo "  plain: $RC $OUT $ERR"; }
d="$(mktrunk t20c "$ON")"
model feature-branch 'main~1' main > "$W/t20c.seed/CLAUDE.md"
G -C "$W/t20c.seed" commit -q -am tilde; G -C "$W/t20c.seed" push -q "$W/t20c.git" main
G -C "$d" fetch -q origin
run "$d"
[ "$RC" -eq 0 ] && is create_question ask && is pr_open_unasked_trunk unknown || { ok=1; echo "  main~1: $RC $OUT $ERR"; }
mkdir -p "$W/stub"
cat > "$W/stub/ssh" <<EOF
#!/bin/sh
echo "\$*" >> "$W/transport.log"
while [ \$# -gt 0 ]; do case "\$1" in -o|-p) shift 2 ;; -*) shift ;; *) break ;; esac; done
shift
exec sh -c "\$*"
EOF
chmod +x "$W/stub/ssh"
mktrunk t20d "$ON" > /dev/null
G --git-dir="$W/t20d.git" config uploadpack.allowFilter true
d="$W/t20p"
G clone -q -c core.sshCommand="$W/stub/ssh" --filter=blob:none --no-checkout "ssh://stub.example.invalid$W/t20d.git" "$d" 2> /dev/null
G -C "$d" cat-file -p origin/main:CLAUDE.md > /dev/null
G -C "$d" cat-file -p origin/main:.claude/lib/branch-model.sh > /dev/null
mkdir -p "$d/.claude"; printf '%s\n' "$ON" > "$d/.claude/project-profile.json"
if GIT_NO_LAZY_FETCH=1 G -C "$d" cat-file -e origin/main:.claude/project-profile.json 2> /dev/null; then
  ok=1; echo "  the trunk profile blob is present in the partial clone"
fi
[ -s "$W/transport.log" ] || { ok=1; echo "  the stub logged no transport call"; }
before="$(cat "$W/transport.log" 2> /dev/null)"
run "$d"
[ "$RC" -eq 0 ] && is create_question ask && is pr_open_unasked_trunk unknown \
  && note_has '.claude/project-profile.json' && [ "$(cat "$W/transport.log")" = "$before" ] \
  || { ok=1; echo "  partial clone: $RC $OUT $ERR"; }
check "$ok" "trunk read ignores the caller's git environment and never fetches"

finish
