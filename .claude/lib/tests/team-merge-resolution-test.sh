#!/usr/bin/env bash
# The merge check's resolution-merge path (#502): `team-merge-check.sh <team> --resolution-reviewed`
# accepts exactly one merge of the line on the final revision W when it changes only the paths the
# conflict left (replayed in isolation), matches the landed starter half there, passes the suite
# steps naming those paths on the tested merge and has an overlap review recorded for it; then
# `team-integrate.sh` integrates it. The github adapter behind a `gh` stub, a local bare origin, a
# local starter origin — nothing reaches the network.
# Bash 3.2 compatible (macOS /bin/bash). Run it through team-suite.sh (scratch HOME/TMPDIR).
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/team-smoke-lib.sh"
smoke_init

export SMOKE_ORIGIN=github
GH_DIR="$WORK/gh"; GH_LOG="$WORK/gh.log"
export GH_DIR GH_LOG
mkdir -p "$GH_DIR"; : > "$GH_LOG"
smoke_gh_stub
chmod +x "$WORK/bin/gh"

P="$MAIN/.claude/project-profile.json"
chmod 600 "$MAIN/.env"
TRUNK=develop
GH_PROFILE='.teams.pr_provider = "github" | .teams.tracker = "none"
  | .teams.github = {repo: "acme/widgets"}
  | .teams.required_tools = ["git", "jq", "gh"]'
C_PROFILE="$GH_PROFILE | .teams.build_check = \"true\" | .teams.test_gate = \"none\""
setprofile() { smoke_profile "${1:-$C_PROFILE}" > "$P"; }
bare() { git --git-dir="$WORK/origin.git" "$@"; }
pr_file() {  # pr_file <n> <head> <base> <isDraft> [owner] [closed] [headRefOid]
  jq -n --argjson n "$1" --arg h "$2" --arg b "$3" --argjson d "$4" \
    --arg o "${5:-acme}" --argjson c "${6:-false}" --arg oid "${7:-}" \
    '{number: $n, isDraft: $d, headRefName: $h, baseRefName: $b,
      headRepositoryOwner: {login: $o}, headRepository: {name: "widgets"},
      mergeable: "MERGEABLE", body: "the body\n", closed: $c, headRefOid: $oid}' \
    > "$GH_DIR/pr-$1.json"
}

MC="bash .claude/lib/team-merge-check.sh"
IT="bash .claude/lib/team-integrate.sh"
OV="bash .claude/lib/team-overlap.sh"
export TEAM_INTEGRATE_POLL_SECS=0 TEAM_INTEGRATE_MERGED_SECS=0
export STUB_GIT_MAIN="$MAIN"
# The integrator compares every push URL of a clone's origin with the main checkout's (part C of
# team-pr-smoke.sh, the same wrapper).
mv "$WORK/bin/git" "$WORK/bin/git-smoke"
cat > "$WORK/bin/git" <<'WRAP'
#!/usr/bin/env bash
a=("$@"); [ "${1:-}" != -C ] || shift 2
if [ "${1:-} ${2:-} ${3:-} ${4:-} ${5:-}" = "remote get-url --push --all origin" ] \
  || [ "${1:-} ${2:-} ${3:-} ${4:-}" = "remote get-url --all origin" ]; then
  exec "$(dirname "$0")/git-smoke" remote get-url origin
fi
exec "$(dirname "$0")/git-smoke" "${a[@]}"
WRAP
chmod +x "$WORK/bin/git"

# The main checkout's trusted suite runner and selector (the merge check runs them, never a tree's).
mkdir -p "$MAIN/.claude/lib/tests"
cp "$SRC/.claude/lib/tests/team-suite.sh" "$SRC/.claude/lib/tests/suite-case-time.sh" \
  "$SRC/.claude/lib/tests/team-purity.sh" "$MAIN/.claude/lib/tests/"
export STEP_LOG="$WORK/steps.log"; : > "$STEP_LOG"
unset STEP_FAIL

N=0
pass() { N=$((N + 1)); echo "PASS [$1]"; }
mc() { run "$MAIN" $MC "$@"; }
no_verdict() { [ ! -f "$RDC/merge-check.json" ] || fail "$1: a merge-check.json was left"; }

# wline <file> <n> <text> — line n of <file> becomes <text>.
wline() { awk -v n="$2" -v t="$3" 'NR == n { print t; next } { print }' "$1" > "$1.tmp" && mv "$1.tmp" "$1"; }

# trunk_do <msg> <snippet> — one trunk commit made by <snippet> in a fresh checkout; T = the new tip.
trunk_do() {
  smoke_gh_wc trunk
  git -C "$SGW" checkout --quiet -B "$TRUNK" "origin/$TRUNK"
  (cd "$SGW" && eval "$2")
  git -C "$SGW" add -A && git -C "$SGW" commit --quiet -m "$1"
  git -C "$SGW" push --quiet origin "$TRUNK"
  rm -rf "$SGW"
  T="$(bare rev-parse "refs/heads/$TRUNK")"
}

# ---- the trunk every team is cut from: the github profile, the conflict files, a union memory log,
# a fixture suite registry (only its STANDALONE line is read, as data) and two step files ----------
FX="$WORK/fx"; mkdir -p "$FX/.claude/lib/tests" "$FX/.agents/memory"
smoke_profile "$C_PROFILE" > "$FX/.claude/project-profile.json"
printf 'l1\nl2\nl3\nl4\nl5\n' > "$FX/w-conflict.txt"
printf 'b1\nb2\nb3\nb4\nb5\n' > "$FX/w-both.txt"
printf 'md\n' > "$FX/w-md.txt"
printf '# errors\n' > "$FX/.agents/memory/errors.md"
printf '%s\n' '.agents/memory/*.md merge=union' '.claude/lib/tests/w-step-test.sh export-ignore' > "$FX/.gitattributes"
printf '%s\n' '# fixture registry: only the STANDALONE line is read, as data' \
  'STANDALONE=(w-step-test w-gone-test)' > "$FX/.claude/lib/tests/team-suite.sh"
cat > "$FX/.claude/lib/tests/w-step-test.sh" <<'STEP'
# fixture step: covers w-conflict.txt and the registry team-suite.sh
d="$(cd "$(dirname "$0")" && pwd)"
echo "w-step-test $(git -C "$d" rev-parse HEAD) cwd=$(pwd -P) $HOME" >> "$STEP_LOG"
case " ${STEP_FAIL:-} " in *" w-step-test "*) echo "w-step-test: failing on purpose"; exit 1 ;; esac
echo "PASS w-step-test"
STEP
cat > "$FX/.claude/lib/tests/w-gone-test.sh" <<'STEP'
# fixture step: covers only its own file
echo "w-gone-test ran" >> "$STEP_LOG"
echo "PASS w-gone-test"
STEP
setprofile
trunk_do "fixture base" 'cp -R "$FX/." .'

# ---- the starter: a bare origin and the checkout teams.starter_root names --------------------------
SO="$WORK/starter.git"; ST="$WORK/AI_Coding_Starter"
git init --quiet --bare "$SO"
git -C "$SO" symbolic-ref HEAD refs/heads/main
mkdir -p "$WORK/sseed"; git -C "$WORK/sseed" init --quiet
printf 'starter\n' > "$WORK/sseed/README"
git -C "$WORK/sseed" add -A && git -C "$WORK/sseed" commit --quiet -m "starter seed"
git -C "$WORK/sseed" push --quiet "$SO" HEAD:refs/heads/main
git clone --quiet "$SO" "$ST"
ST_PROFILE="$C_PROFILE | .teams.starter_root = \"$ST\""

# st_land <bytes> [ff|ours] — a starter half writing w-conflict.txt = <bytes>, landed into the
# starter's main: a merge over an unrelated main commit (default), a fast-forward (`ff`, M empty) or
# a merge that keeps main's tree (`ours`); pushed; the receipt written. Sets SB STIP SM.
st_land() {
  git -C "$ST" checkout --quiet main
  SB="$(git -C "$ST" rev-parse main)"
  git -C "$ST" checkout --quiet -b "st-$TEAMN"
  printf '%s\n' "$1" > "$ST/w-conflict.txt"  # rbytes' $(…) dropped the final newline
  git -C "$ST" add -A && git -C "$ST" commit --quiet -m "starter half $TEAMN"
  STIP="$(git -C "$ST" rev-parse HEAD)"
  git -C "$ST" checkout --quiet main
  case "${2:-}" in
    ff) git -C "$ST" merge --quiet --ff-only "st-$TEAMN"; SM="" ;;
    ours) git -C "$ST" merge --quiet --no-ff -s ours -m "land $TEAMN" "st-$TEAMN"; SM="$(git -C "$ST" rev-parse HEAD)" ;;
    *) printf '%s\n' "$TEAMN" > "$ST/unrel-$TEAMN.txt"
       git -C "$ST" add -A && git -C "$ST" commit --quiet -m "main moves"
       git -C "$ST" merge --quiet --no-ff -m "land $TEAMN" "st-$TEAMN"; SM="$(git -C "$ST" rev-parse HEAD)" ;;
  esac
  git -C "$ST" push --quiet origin main
  receipt "$STIP" "$SM" "$(git -C "$ST" rev-parse main)"
}
receipt() {  # receipt <tip> <M> <main_at> — the lander's receipt for this run
  mkdir -p "$MAIN/.agents/team/overlap"
  jq -n --arg team "$TEAMN" --arg run "$RUNC" --arg ticket "L$PRN" --arg br "st-$TEAMN" --arg tip "$1" \
    --arg base "$SB" --arg m "$2" --arg at "$3" \
    '{team: $team, run: $run, ticket: $ticket, branch: $br, tip: $tip, base: $base, M: $m, main_at: $at}' \
    > "$MAIN/.agents/team/overlap/$TEAMN-$RUNC.starter.json"
}
st_commit() {  # st_commit <path> <bytes> — one local starter main commit (never pushed); prints it
  git -C "$ST" checkout --quiet main
  printf '%s' "$2" > "$ST/$1"
  git -C "$ST" add -A && git -C "$ST" commit --quiet -m "after landing"
  git -C "$ST" rev-parse HEAD
}

# ---- a team ---------------------------------------------------------------------------------------
# mk_team <team> <pr> [mode] — a team cut from the current trunk. Sets TEAMN PRN MODEN BRC CL TDC RUNC RDC.
mk_team() {
  TEAMN="$1"; PRN="$2"; MODEN="${3:-cli}"
  mkdir -p "$WORK/tkt-$TEAMN"
  jq -n --arg k "L$PRN" '{key: $k, title: "res work", url: "", labels: []}' > "$WORK/tkt-$TEAMN/ticket.json"
  printf '# L%s\nres work\n' "$PRN" > "$WORK/tkt-$TEAMN/ticket.md"
  BRC="feature/L$PRN-$TEAMN"
  run "$MAIN" bash .claude/lib/team-new.sh "$TEAMN" "L$PRN" "$BRC" "origin/$TRUNK" "$MODEN" \
    --ticket-file "$WORK/tkt-$TEAMN/ticket.json"
  expect 0 "branch:" "fixture: team $TEAMN"
  CL="$WORK/main-$TEAMN"; TDC="$CL/.agents/team"
  RUNC="$TEAMN-20261207-000001"; echo "$RUNC" > "$TDC/run"
  RDC="$TDC/runs/$RUNC"; mkdir -p "$RDC"
  rm -f "$TDC/session.json"; rm -rf "$TDC/lock"
}
head_do() {  # head_do <msg> <snippet> — one commit on the team branch, pushed; H = its sha
  (cd "$CL" && eval "$2")
  git -C "$CL" add -A && git -C "$CL" commit --quiet -m "$1"
  H="$(git -C "$CL" rev-parse HEAD)"
  git -C "$CL" push --quiet origin "$BRC"
}
at() {  # at <sha> — the team branch and its origin tip at <sha> (fixture-only ref surgery)
  git -C "$CL" switch --quiet -C "$BRC" "$1"
  git -C "$CL" push --quiet --force origin "$1:refs/heads/$BRC"
  c_refresh
}
rec() {  # rec <role> <output rev> — an accepted done record of the run
  jq -n --arg team "$TEAMN" --arg run "$RUNC" --arg role "$1" --arg rev "$2" --argjson pr "$PRN" \
    '{team: $team, ticket: "K", run: $run, role: $role, attempt: 1, seq: 1, branch: "x",
      input_rev: "", output_rev: $rev, verdict: "done", pr_id: $pr, artifacts: [], evidence: [],
      notes: "", message: "", written_at: "2026-12-07T00:00:00Z"}' > "$RDC/$1-1-1.json"
  touch "$RDC/$1-1-1.json.accepted"
}
# finalize <W> [<qa rev>] — the final records: cli at W, or qa at <qa rev> (default W) and wrapup at
# W with its summary's target_rev the current trunk; the published PR.
finalize() {
  W="$1"
  if [ "$MODEN" = cli ]; then rec cli "$W"
  else
    rec qa "${2:-$W}"; rec wrapup "$W"
    printf 'target_rev: %s\n## Planowanie\nok\n' "$(bare rev-parse "refs/heads/$TRUNK")" > "$RDC/wrapup-1.md"
  fi
  pr_file "$PRN" "$BRC" "$TRUNK" false acme false "$W"
  c_refresh
}
c_refresh() {  # rebuild the merge ref against the live trunk (none while they conflict)
  bare update-ref -d "refs/pull/$PRN/merge" 2>/dev/null || true
  smoke_gh_pull "$PRN" "$BRC" "$TRUNK"
  T="$(bare rev-parse "refs/heads/$TRUNK")"
}
close_team() { : > "$RDC/closed.json"; }  # a finished case's team is no peer of the next ones

# conflict_team <team> <pr> [mode] — the team rewrites line 1 of w-conflict.txt at W, the trunk
# rewrites it differently after the cut: L = T, the PR conflicts. Sets W L.
conflict_team() {
  mk_team "$@"
  head_do "w $TEAMN" 'wline w-conflict.txt 1 "team-$TEAMN"'
  finalize "$H"
  trunk_do "trunk $TEAMN" 'wline w-conflict.txt 1 "trunk-$TEAMN"'
  L="$T"
  c_refresh
}
# mk_res [snippet] — merge the trunk tip into the team branch at its head, resolve with <snippet>
# (default: W's w-conflict.txt with line 1 `res-<team>`), commit, push. Sets R.
mk_res() {
  git -C "$CL" fetch --quiet origin
  git -C "$CL" merge --no-ff --no-commit "origin/$TRUNK" >/dev/null 2>&1 || true
  (cd "$CL" && eval "${1:-res_default}")
  git -C "$CL" add -A
  git -C "$CL" commit --quiet --no-edit -m "chore(merge): merge $TRUNK into the team branch"
  R="$(git -C "$CL" rev-parse HEAD)"
  git -C "$CL" push --quiet origin "$BRC"
  c_refresh
}
res_default() { git show "$W:w-conflict.txt" > w-conflict.txt; wline w-conflict.txt 1 "res-$TEAMN"; }
rbytes() { git -C "$CL" show "$R:$1"; }

# c_review — record a review of the overlap the merge check lists on the current head and trunk.
c_review() {
  local s tg d
  git -C "$CL" fetch --quiet origin
  s="$(bare rev-parse "refs/heads/$BRC")"; tg="$(bare rev-parse "refs/heads/$TRUNK")"
  run "$MAIN" $OV check "$TEAMN" --source "$s" --target "$tg"
  d="$(sed -n 's/^list: //p' "$WORK/out")"
  [ -n "$d" ] || fail "c_review $TEAMN: no overlap list to review"
  run "$MAIN" $OV record "$TEAMN" --source "$s" --target "$tg" --list "$d" --by smoke \
    --note "fixture overlap, not this case's subject"
  expect 0 "recorded" "c_review $TEAMN"
}

# ==================================================================================================
# 1 + 15(a) — a verified resolution merge passes and integrates (with the landed starter half)
# ==================================================================================================
setprofile "$ST_PROFILE"
conflict_team alpha 71
mk_res
st_land "$(rbytes w-conflict.txt)"
c_review
mc alpha
expect 3 "someone pushed after" "15a: no flag on a resolution merge"
has "--resolution-reviewed" "$WORK/out" || fail "15a: the refusal does not hint at --resolution-reviewed"
: > "$STEP_LOG"
mc alpha --resolution-reviewed
expect 0 "VERDICT: ok" "1: a verified resolution merge"
grep -q "^resolution: R=$R W=$W L=$L .*w-conflict.txt" "$WORK/out" || fail "1: no resolution line naming w-conflict.txt"
has "resolution starter: w-conflict.txt = $SM" "$WORK/out" || fail "1: no starter comparison line"
[ "$(jq -r .source_sha "$RDC/merge-check.json")" = "$R" ] || fail "1: source_sha is not R"
[ "$(jq -r .resolution.merge "$RDC/merge-check.json")" = "$R" ] || fail "1: resolution.merge is not R"
MS="$(jq -r .merge_sha "$RDC/merge-check.json")"
grep -q "^w-step-test $MS " "$STEP_LOG" || fail "1: the named step did not run on the tested merge: $(cat "$STEP_LOG")"
grep "^w-step-test $MS " "$STEP_LOG" | grep -qv " $HOME\$" || fail "1: the named step ran with the fixture HOME"
grep "^w-step-test $MS " "$STEP_LOG" | grep -qF " cwd=$(cd "$CL" && pwd -P) " \
  || fail "1: the named step did not run from the clone: $(cat "$STEP_LOG")"
has "resolution steps: w-step-test — ok" "$WORK/out" || fail "1: no steps line (export-ignore must not hide a step)"
run "$MAIN" $IT alpha
expect 0 "integrated: PR #71 into $TRUNK" "1: integrate"
[ "$(bare rev-parse "refs/heads/$TRUNK")" = "$MS" ] || fail "1: the trunk is not the tested merge"
[ "$(bare rev-list --parents -n 1 "$MS")" = "$MS $L $R" ] || fail "1: the merge parents are not T R"
pass "res: a verified resolution merge passes and integrates"
close_team

# ==================================================================================================
# 2, 15(b)–(e), 16, 18 — one team, its branch reset between the cases
# ==================================================================================================
setprofile
conflict_team beta 72
mk_res 'res_default; printf "extra\n" > "w1-$TEAMN.txt"'
mc beta --resolution-reviewed
expect 3 "changes paths outside the conflict" "2: a change outside the conflicted set"
has "w1-beta.txt" "$WORK/out" || fail "2: the refusal does not name the path"
no_verdict 2
pass "res: a change outside the conflicted set is refused"
# 18 — the line's version of the conflicted path: the run's change is dropped.
at "$W"; mk_res 'git checkout --theirs w-conflict.txt'
mc beta --resolution-reviewed
expect 3 "takes the line's version" "18: a resolution that takes the line's version"
pass "res: a resolution that takes the line's version is refused"
# 15 — shape refusals.
at "$W"; mk_res; R1="$R"
head_do "on top" 'printf "x\n" > on-top.txt'; c_refresh
mc beta --resolution-reviewed
expect 3 "is not one merge on the" "15b: a second commit on top of R"
at "$W"; head_do "plain" 'printf "y\n" > plain.txt'; c_refresh
mc beta --resolution-reviewed
expect 3 "is not one merge on the" "15c: a plain commit on W"
git -C "$CL" fetch --quiet origin
git -C "$CL" switch --quiet -C rev-merge "origin/$TRUNK"
git -C "$CL" merge --quiet --no-ff --no-edit -X ours "$W" >/dev/null 2>&1 || fail "15d: fixture merge"
D="$(git -C "$CL" rev-parse HEAD)"; git -C "$CL" switch --quiet "$BRC"; at "$D"
mc beta --resolution-reviewed
expect 3 "is not one merge on the" "15d: a merge whose first parent is not W"
git -C "$CL" switch --quiet -C side "$(git -C "$CL" merge-base "$W" "origin/$TRUNK")"
printf 'side\n' > "$CL/side.txt"; git -C "$CL" add -A; git -C "$CL" commit --quiet -m side
git -C "$CL" switch --quiet "$BRC"; at "$W"
git -C "$CL" merge --quiet --no-ff --no-edit side; E="$(git -C "$CL" rev-parse HEAD)"; at "$E"
mc beta --resolution-reviewed
expect 3 "not on" "15e: a second parent not on the line"
# 16 — host merge mode refuses the flag before anything else.
setprofile "$C_PROFILE | .teams.pr_provider = \"azure-devops\""
run "$MAIN" env SMOKE_ORIGIN=ado $MC beta --resolution-reviewed
expect 2 "push mode only" "16: host mode"
pass "res: host mode refuses the flag"
setprofile
close_team

# 15(f) — a clean replay (no conflict) with a changed path.
mk_team gamma 73
head_do "w gamma" 'printf "g\n" > "g-$TEAMN.txt"'; finalize "$H"
trunk_do "trunk gamma" 'printf "t\n" > "t-gamma.txt"'; c_refresh
mk_res 'printf "extra\n" > "w1-$TEAMN.txt"'
mc gamma --resolution-reviewed
expect 3 "no conflict between" "15f: a clean replay with a changed path"
pass "res: shape refusals"
close_team

# ==================================================================================================
# 3 — an edit to a cleanly auto-merged file is refused
# ==================================================================================================
mk_team delta 74
head_do "w delta" 'wline w-conflict.txt 1 "team-delta"; wline w-both.txt 1 "team-delta"'; finalize "$H"
trunk_do "trunk delta" 'wline w-conflict.txt 1 "trunk-delta"; wline w-both.txt 5 "trunk-delta"'; c_refresh
mk_res 'res_default; wline w-both.txt 3 "res-delta"'
mc delta --resolution-reviewed
expect 3 "changes paths outside the conflict" "3: a cleanly auto-merged file"
has "w-both.txt" "$WORK/out" || fail "3: the refusal does not name w-both.txt"
pass "res: an edit to a cleanly auto-merged file is refused"
close_team

# ==================================================================================================
# 4 — a modify/delete conflict whose resolution equals the replay is still a resolution
# ==================================================================================================
setprofile "$ST_PROFILE"
mk_team eps 75
head_do "w eps" 'printf "md team\n" > w-md.txt'; finalize "$H"
trunk_do "trunk eps" 'git rm --quiet w-md.txt'; c_refresh
mk_res 'git show "$W:w-md.txt" > w-md.txt'
# The starter half carries w-md.txt with other bytes, landed by a fast-forward.
git -C "$ST" checkout --quiet main
SB="$(git -C "$ST" rev-parse main)"
git -C "$ST" checkout --quiet -b "st-$TEAMN"; printf 'starter md\n' > "$ST/w-md.txt"
git -C "$ST" add -A && git -C "$ST" commit --quiet -m "starter w-md"; STIP="$(git -C "$ST" rev-parse HEAD)"
git -C "$ST" checkout --quiet main && git -C "$ST" merge --quiet --ff-only "st-$TEAMN" && git -C "$ST" push --quiet origin main
receipt "$STIP" "" "$STIP"
mc eps --resolution-reviewed
expect 3 "differs from the landed starter tree" "4: a resolution equal to the replay"
has "w-md.txt" "$WORK/out" || fail "4: the refusal does not name w-md.txt"
pass "res: a resolution equal to the replay is still checked"
close_team

# ==================================================================================================
# 5, 6 — the landed starter tree binds every conflicted path it carries
# ==================================================================================================
conflict_team zeta 76
mk_res
st_land "starter bytes"
mc zeta --resolution-reviewed
expect 3 "differs from the landed starter tree" "5: a carried path that differs"
has "w-conflict.txt" "$WORK/out" || fail "5: the refusal does not name the path"
no_verdict 5
pass "res: a carried path that differs from the landed starter tree is refused"
close_team
conflict_team eta 77
mk_res
st_land "$(rbytes w-conflict.txt)" ours
mc eta --resolution-reviewed
expect 3 "differs from the landed starter tree" "6: a starter resolution that kept main's version"
pass "res: a starter resolution that kept main's version is still compared"
close_team

# ==================================================================================================
# 7, 19 — a fast-forward receipt (M empty) is compared against its tip; a later starter change of a
# compared path refuses
# ==================================================================================================
conflict_team theta 78
mk_res
st_land "$(rbytes w-conflict.txt)" ff
c_review
mc theta --resolution-reviewed
expect 0 "VERDICT: ok" "7: a matching fast-forward receipt"
has "resolution starter: w-conflict.txt = $STIP" "$WORK/out" || fail "7: not compared against the tip"
GOOD_TIP="$STIP"
git -C "$ST" checkout --quiet -b "st-bad-$TEAMN" "$SB"; printf 'bad\n' > "$ST/w-conflict.txt"
git -C "$ST" add -A && git -C "$ST" commit --quiet -m bad; BAD="$(git -C "$ST" rev-parse HEAD)"
receipt "$BAD" "" "$BAD"
mc theta --resolution-reviewed
expect 3 "differs from the landed starter tree" "7: a differing fast-forward receipt"
pass "res: a fast-forward starter receipt is compared against its tip"
LATE="$(st_commit w-conflict.txt "late change")"
receipt "$GOOD_TIP" "" "$LATE"
mc theta --resolution-reviewed
expect 3 "changed after the landing merge" "19: a starter path changed after the landing"
git -C "$ST" reset --quiet --hard "$GOOD_TIP"
OTHER="$(st_commit other.txt "other")"
receipt "$GOOD_TIP" "" "$OTHER"
mc theta --resolution-reviewed
expect 0 "VERDICT: ok" "19: a later starter change of another file"
git -C "$ST" reset --quiet --hard "$GOOD_TIP"
pass "res: a starter path changed after the landing merge is refused"
close_team

# ==================================================================================================
# 8, 26 — an unlanded starter half (no receipt) is refused
# ==================================================================================================
conflict_team iota 79
mk_res
git -C "$ST" worktree add --quiet "$WORK/AI_Coding_Starter-iota-L79" -b "st-iota" main
mc iota --resolution-reviewed
expect 3 "not landed" "8: an unlanded starter half"
git -C "$ST" worktree remove "$WORK/AI_Coding_Starter-iota-L79"
pass "res: an unlanded starter half is refused"
git -C "$ST" worktree add --quiet "$WORK/custom-wt" -b "$BRC" main
mc iota --resolution-reviewed
expect 3 "not landed" "26: an unlanded starter half in a custom worktree"
git -C "$ST" worktree remove "$WORK/custom-wt"
pass "res: an unlanded starter half in a custom worktree is refused"
close_team

# ==================================================================================================
# 23 — a line move after the resolution that changes a starter-resolved path
# ==================================================================================================
conflict_team kappa 80
mk_res
st_land "$(rbytes w-conflict.txt)"
trunk_do "unrelated" 'printf "u\n" > unrelated-kappa.txt'; c_refresh
c_review
mc kappa --resolution-reviewed
expect 0 "VERDICT: ok" "23: an unrelated line move"
trunk_do "late line" 'wline w-conflict.txt 5 "late-kappa"'; c_refresh
c_review
mc kappa --resolution-reviewed
expect 3 "the tested merge changes a starter-resolved path" "23: a line move changing a starter path"
no_verdict 23
pass "res: a line move after the resolution that changes a starter path is refused"
close_team
setprofile

# ==================================================================================================
# 9, 25 — the overlap review must be recorded for R and list every resolved path
# ==================================================================================================
conflict_team lambda 81
# The pre-resolution pair conflicts, so its review clears no place; the earlier review is of R1, a
# resolution with R's tree under another sha — its fingerprints clear R's places.
mk_res 'git checkout --ours w-conflict.txt'
c_review
git -C "$CL" commit --quiet --amend -m "chore(merge): merge $TRUNK into the team branch again"
R="$(git -C "$CL" rev-parse HEAD)"; at "$R"
mc lambda --resolution-reviewed
expect 3 "no overlap review recorded for R" "9: an earlier review only"
has "overlap: reviewed" "$WORK/out" || fail "9: the overlap check did not pass on the earlier review"
pass "res: no overlap entry for R is refused despite an earlier review"
c_review
LED="$MAIN/.agents/team/overlap/lambda-$RUNC.json"
jq '.reviews |= map(.places |= map(select(.name != "w-conflict.txt")))' "$LED" > "$LED.t" && mv "$LED.t" "$LED"
mc lambda --resolution-reviewed
expect 3 "does not list" "25: a review that does not list the resolved path"
has "w-conflict.txt" "$WORK/out" || fail "25: the refusal does not name the path"
pass "res: a review that does not list the resolved path is refused"
close_team

# ==================================================================================================
# 10, 11 — the named steps decide the verdict
# ==================================================================================================
conflict_team mu 82
mk_res; c_review
STEP_FAIL=w-step-test mc mu --resolution-reviewed
expect 1 "VERDICT: fail" "10: a failing named step"
has "w-step-test: failing on purpose" "$WORK/out" || fail "10: the failed step's own output is not shown"
[ "$(jq -r .verdict "$RDC/merge-check.json")" = fail ] || fail "10: the verdict file is not fail"
run "$MAIN" $IT mu
expect 3 "verdict is 'fail'" "10: integrate refuses the failed verdict"
pass "res: a failing named step makes the verdict fail and integrate refuses"
: > "$STEP_LOG"
TEAM_SUITE_SKIP=w-step-test mc mu --resolution-reviewed
expect 0 "VERDICT: ok" "11: an inherited TEAM_SUITE_SKIP"
grep -q '^w-step-test ' "$STEP_LOG" || fail "11: the inherited skip skipped the expected step"
pass "res: an inherited TEAM_SUITE_SKIP does not skip an expected step"
close_team

# ==================================================================================================
# 12 — the registrations of both parents survive the resolution (three-way)
# ==================================================================================================
REG=.claude/lib/tests/team-suite.sh
conflict_team nu 83
head_do "w nu reg" "sed -i.bak 's/^STANDALONE=(\\(.*\\))\$/STANDALONE=(\\1 w-new-test w-keep-test)/' $REG && rm $REG.bak"
finalize "$H"
trunk_do "trunk nu reg" "sed -i.bak 's/^STANDALONE=(\\(.*\\))\$/STANDALONE=(\\1 t-new-test)/' $REG && rm $REG.bak"
L="$T"; c_refresh
mk_res "res_default; git show \"\$W:$REG\" | sed 's/ w-new-test w-keep-test)\$/ w-keep-test t-new-test)/' > $REG"
grep -q 'STANDALONE=(w-step-test w-gone-test w-keep-test t-new-test)' "$CL/$REG" || fail "12: fixture resolution"
c_review
mc nu --resolution-reviewed
expect 3 "registered on W is missing" "12: a dropped registration"
has "w-new-test" "$WORK/out" || fail "12: the refusal does not name w-new-test"
close_team
trunk_do "retire-able" "sed -i.bak 's/^STANDALONE=(\\(.*\\))\$/STANDALONE=(\\1 old-test)/' $REG && rm $REG.bak"
conflict_team xi 84
trunk_do "retire" "sed -i.bak 's/ old-test)\$/)/' $REG && rm $REG.bak"; L="$T"; c_refresh
mk_res
c_review
mc xi --resolution-reviewed
expect 0 "VERDICT: ok" "12: a registration the line retired stays retired"
pass "res: a resolution that drops a step registration is refused"
close_team

# ==================================================================================================
# 20 — a resolution that deletes the team suite
# ==================================================================================================
conflict_team omicron 85
at "$W"
head_do "w omicron drops the suite" "git rm --quiet $REG"; finalize "$H"
trunk_do "trunk omicron suite" "printf '# moved\n' >> $REG"; L="$T"; c_refresh
mk_res "res_default; git rm --quiet $REG"
c_review
mc omicron --resolution-reviewed
expect 3 "removes the team suite" "20: the team suite deleted"
no_verdict 20
pass "res: a resolution that deletes the team suite is refused"
close_team

# ==================================================================================================
# 21 — an expected step that never runs fails the verdict
# ==================================================================================================
conflict_team pi 86
at "$W"
head_do "w pi drops a step" 'git rm --quiet .claude/lib/tests/w-gone-test.sh'; finalize "$H"
trunk_do "trunk pi step" 'printf "# changed\n" >> .claude/lib/tests/w-gone-test.sh'; L="$T"; c_refresh
mk_res 'res_default; git rm --quiet .claude/lib/tests/w-gone-test.sh'
c_review
mc pi --resolution-reviewed
expect 1 "VERDICT: fail" "21: an expected step that never runs"
[ "$(jq -r .verdict "$RDC/merge-check.json")" = fail ] || fail "21: the verdict file is not fail"
run "$MAIN" $IT pi
expect 3 "verdict is 'fail'" "21: integrate refuses"
pass "res: an expected step that never runs fails the verdict"
close_team

# ==================================================================================================
# 22 — a starter-only step is not run here
# ==================================================================================================
setprofile "$C_PROFILE | .teams.batch_gate.gates.here.skip = [\"w-step-test\"]"
conflict_team rho 87
mk_res; c_review
: > "$STEP_LOG"
mc rho --resolution-reviewed
expect 0 "starter gate only" "22: a starter-only step"
! grep -q '^w-step-test ' "$STEP_LOG" || fail "22: the starter-only step ran here"
pass "res: a starter-only step is not run here"
close_team
setprofile

# ==================================================================================================
# 17 — the flag on the plain source is a no-op
# ==================================================================================================
mk_team sigma 88
head_do "w sigma" 'printf "s\n" > "s-$TEAMN.txt"'; finalize "$H"
mc sigma --resolution-reviewed
expect 0 "resolution: none" "17: the flag on the final revision"
pass "res: the flag on the plain source is a no-op"
close_team

# ==================================================================================================
# 15(c2), 24 — the memory-only route stays linear (wrapup mode)
# ==================================================================================================
mk_team tau 89 brainstorm
head_do "q tau" 'wline w-conflict.txt 1 "team-tau"'; Q="$H"
head_do "wrapup tau" 'printf "lesson\n" > .agents/memory/tau.md'
finalize "$H" "$Q"
head_do "supervisor memory fix" 'printf "fix\n" >> .agents/memory/tau.md'; c_refresh
mc tau --memory-reviewed --resolution-reviewed
expect 3 "is not one merge on the" "15c2: both flags on a memory-only commit"
mc tau --memory-reviewed
expect 0 "supervisor memory fix after wrapup" "15c2: the memory-only route without the resolution flag"
at "$W"
trunk_do "trunk tau" 'wline w-conflict.txt 1 "trunk-tau"'; c_refresh
mk_res 'git checkout --ours w-conflict.txt'
mc tau --memory-reviewed
expect 3 "--resolution-reviewed" "24: a merge commit on the memory-only route"
has "merge commit" "$WORK/out" || fail "24: the refusal does not name the merge commit"
pass "res: the memory-only route refuses a merge commit"
close_team

# ==================================================================================================
# 14 — union-merged memory logs both parents changed need --memory-reviewed (wrapup mode)
# ==================================================================================================
mk_team upsilon 90 brainstorm
head_do "q upsilon" 'wline w-conflict.txt 1 "team-upsilon"; printf "team upsilon\n" >> .agents/memory/errors.md'
finalize "$H"
trunk_do "trunk upsilon" 'wline w-conflict.txt 1 "trunk-upsilon"; printf "trunk upsilon\n" >> .agents/memory/errors.md'
L="$T"; c_refresh
mk_res; c_review
mc upsilon --resolution-reviewed
expect 3 "memory overlap (resolution)" "14: a union log changed on both parents"
has ".agents/memory/errors.md" "$WORK/out" || fail "14: the refusal does not name errors.md"
no_verdict 14
mc upsilon --resolution-reviewed --memory-reviewed
expect 0 "VERDICT: ok" "14: both flags"
mc upsilon --memory-reviewed --resolution-reviewed
expect 0 "memory overlap (resolution) reviewed" "14: both flags, the other order"
close_team
# The rename variants: the trunk moves a plain file into the union log dir, the head edits the old name.
for l in one two three four five; do smoke_gh_append "$TRUNK" w-ren.txt "$l"; done
mk_team phi 91 brainstorm
head_do "q phi" 'wline w-conflict.txt 1 "team-phi"; printf "head line\n" >> w-ren.txt'; finalize "$H"
trunk_do "trunk phi" 'wline w-conflict.txt 1 "trunk-phi"; git mv w-ren.txt .agents/memory/w-ren.md; printf "trunk line\n" >> .agents/memory/w-ren.md'
L="$T"; c_refresh
mk_res; c_review
mc phi --resolution-reviewed
expect 3 "memory overlap (resolution)" "14: a rename into a union log beside the conflict"
has ".agents/memory/w-ren.md" "$WORK/out" || fail "14: the rename refusal does not name the union path"
close_team
for l in one two three four five; do smoke_gh_append "$TRUNK" w-ren2.txt "$l"; done
mk_team chi 92 brainstorm
head_do "q chi" 'printf "head line\n" >> w-ren2.txt'; finalize "$H"
trunk_do "trunk chi" 'git mv w-ren2.txt .agents/memory/w-ren2.md; printf "trunk line\n" >> .agents/memory/w-ren2.md'
L="$T"; c_refresh
mk_res ':'
mc chi --resolution-reviewed
expect 3 "memory overlap (resolution)" "14: a rename into a union log as the replay's only change"
has ".agents/memory/w-ren2.md" "$WORK/out" || fail "14: the clean rename refusal does not name the union path"
pass "res: a union log changed on both parents needs --memory-reviewed"
close_team

# ==================================================================================================
# 13 — a refusal of a flagged run removes the earlier ok verdict (wrapup mode, the starter half)
# ==================================================================================================
setprofile "$ST_PROFILE"
mk_team omega 93 brainstorm
head_do "q omega" 'wline w-conflict.txt 1 "team-omega"'; Q="$H"
head_do "wrapup omega" 'printf "lesson\n" > .agents/memory/omega.md'
finalize "$H" "$Q"
trunk_do "trunk omega" 'wline w-conflict.txt 1 "trunk-omega"'; L="$T"; c_refresh
mk_res
st_land "$(rbytes w-conflict.txt)"
c_review
mc omega --resolution-reviewed
expect 0 "VERDICT: ok" "13: the first verdict"
GOOD="$(cat "$MAIN/.agents/team/overlap/omega-$RUNC.starter.json")"
git -C "$ST" checkout --quiet -b "st-bad-omega" "$SB"; printf 'bad\n' > "$ST/w-conflict.txt"
git -C "$ST" add -A && git -C "$ST" commit --quiet -m bad; BAD="$(git -C "$ST" rev-parse HEAD)"
git -C "$ST" checkout --quiet main
receipt "$BAD" "" "$BAD"
mc omega --resolution-reviewed
expect 3 "differs from the landed starter tree" "13a: the receipt no longer matches"
no_verdict 13a
run "$MAIN" $IT omega
expect 3 "no merge-check for run" "13a: integrate after the refusal"
printf '%s\n' "$GOOD" > "$MAIN/.agents/team/overlap/omega-$RUNC.starter.json"
mc omega --resolution-reviewed
expect 0 "VERDICT: ok" "13b: the verdict again"
trunk_do "other team memory" 'printf "other\n" > .agents/memory/omega.md'; c_refresh
c_review
mc omega --resolution-reviewed
expect 3 "memory overlap" "13b: the existing memory refusal on a flagged rerun"
no_verdict 13b
run "$MAIN" $IT omega
expect 3 "no merge-check for run" "13b: integrate after the refusal"
pass "res: a refusal removes the earlier ok verdict"
close_team
setprofile

echo "team-merge-resolution-test: OK ($N checks)"
