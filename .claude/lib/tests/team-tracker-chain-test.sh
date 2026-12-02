#!/usr/bin/env bash
# Offline test of `team-tracker.sh marker-chain` (/qa-verify batch B6): the state of a marker's
# issue and of its regression successors (`<marker> after=<c>`), read-only, on the shared gh stub.
# `usage` as the first argument runs the scaffold and the usage case only.
# Bash 3.2 compatible (macOS /bin/bash) — run it with /bin/bash, like the harness does.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/team-smoke-lib.sh"
. "$SRC/.claude/lib/portable-lib.sh"
smoke_init

TRK="bash .claude/lib/team-tracker.sh"
P="$MAIN/.claude/project-profile.json"
GH_DIR="$WORK/gh"
GH_LOG="$WORK/gh.log"
export GH_DIR GH_LOG
mkdir -p "$GH_DIR"
: > "$GH_LOG"

GH_BLOCK='.teams.github = {repo: "owner/repo", project_owner: "owner", project_number: 2,
  project_id: "PVT_x", status_field_id: "PVTSSF_x",
  status_options: {started: "opt-started", delivered: "opt-delivered"}}'
setprofile() { smoke_profile "${1:-.}" > "$P"; }
github_profile() { setprofile ".teams.tracker = \"github\" | $GH_BLOCK"; }
creates() { grep -c -- 'issue create' "$GH_LOG" | tr -d ' '; }

. "$(dirname "${BASH_SOURCE[0]}")/gh-stub.sh"
gh_stub_install
github_profile
echo '[]' > "$GH_DIR/items.json"

# mk <n> <state|-> <state_reason|null|-> <last body line> — one issue object; `-` leaves the key out.
mk() {
  jq -n --argjson n "$1" --arg s "$2" --arg r "$3" --arg l "$4" \
    '{number: $n, title: "Bug", body: ("noise\n" + $l)}
     + (if $s == "-" then {} else {state: $s} end)
     + (if $r == "-" then {} elif $r == "null" then {state_reason: null} else {state_reason: $r} end)'
}
issues() { jq -s '.' > "$GH_DIR/issues.json"; }  # issues < objects — the repo's whole issue list
chain() { run "$MAIN" $TRK marker-chain --marker M --out "$WORK/chain.json"; }
line() {  # line <expected stdout line> <label>
  expect 0 "" "$2"
  grep -qx -- "$1" "$WORK/out" || fail "$2: stdout lacks the line '$1'"
}

usage_case() {
  run "$MAIN" $TRK marker-chain --out "$WORK/chain.json"
  expect 2 "needs --marker" "marker-chain without --marker"
  run "$MAIN" $TRK marker-chain --marker M
  expect 2 "needs --out" "marker-chain without --out"
  echo "PASS marker-chain: --marker and --out are required"
}

if [ "${1:-}" = usage ]; then
  usage_case
  echo "team-tracker-chain-test: usage OK"
  exit 0
fi

# 1
echo '[]' > "$GH_DIR/issues.json"
chain; line "none" "no hit"
echo "PASS marker-chain: no hit is none"

# 2
mk 301 open null M | issues
chain; line "open 301" "an open hit"
echo "PASS marker-chain: an open hit is open"

# 3
mk 301 closed completed M | issues
chain; line "regressed 301" "a closed-as-completed hit"
echo "PASS marker-chain: a hit closed as completed with no successor is regressed"

# 4
{ mk 301 closed completed M; mk 302 open null "M after=301"; } | issues
chain; line "open 302 after 301" "an open successor"
echo "PASS marker-chain: an open successor is open after the closed hit"

# 5
{ mk 301 closed completed M; mk 302 closed completed "M after=301"; } | issues
chain; line "regressed 302" "a closed successor"
{ mk 301 closed completed M; mk 302 closed completed "M after=301"; mk 303 open null "M after=302"; } | issues
chain; line "open 303 after 302" "an open second successor"
echo "PASS marker-chain: a successor closed as completed is walked past"

# 6
mk 301 closed not_planned M | issues
chain; line "closed 301 not_planned" "a not-planned hit"
{ mk 301 closed completed M; mk 302 closed duplicate "M after=301"; } | issues
chain; line "closed 302 duplicate" "a duplicate successor"
echo "PASS marker-chain: a hit closed as not planned is left for the Operator"

# 7
mk 301 closed null M | issues
chain; line "closed 301 none" "a null state_reason"
echo "PASS marker-chain: a null state_reason reads none"

# 8
mk 301 OPEN null M | issues
chain; line "open 301" "an uppercase state"
echo "PASS marker-chain: an uppercase state is read"

# 9
mk 301 weird null M | issues
chain; expect 4 "#301" "an unknown state"
mk 301 - - M | issues
chain; expect 4 "#301" "a missing state"
echo "PASS marker-chain: an unknown or missing state is exit 4"

# 10
{ mk 301 closed completed M; mk 302 open null "M after=301"; mk 303 open null "M after=301"; } | issues
chain; expect 4 "matches 2 issues" "two hits on step 2"
echo "PASS marker-chain: two hits on a chain step is exit 4"

# 10b — the list is not deduplicated: two snapshots of one issue (edited between page reads)
{ mk 301 closed completed M; mk 301 closed completed "M after=301"; } | issues
chain; expect 4 "revisits #301" "an issue seen twice in the list"
echo "PASS marker-chain: an issue revisited by the walk is exit 4"

# 11
jq -n '[range(40)] | map({number: (400 + .), title: "x", body: "x", state: "open"})' \
  > "$GH_DIR/issues.json"
export STUB_GH_PAGE2_FAIL=1
chain
unset STUB_GH_PAGE2_FAIL
expect 4 "" "a failed page 2"
grep -qx none "$WORK/out" && fail "a failed page 2 read as none"
echo "PASS marker-chain: a failed page 2 is exit 4"

# 12
{ mk 301 closed completed M; mk 302 open null "M after=301"; } | issues
rm -f "$WORK/chain.json"
chain; line "open 302 after 301" "the out-file fixture"
jq -e '.result == "open 302 after 301" and (.chain | map(.number)) == [301, 302] and .marker == "M"' \
  "$WORK/chain.json" >/dev/null || fail "the out file does not hold the walked chain ($(cat "$WORK/chain.json"))"
[ "$(file_mode "$WORK/chain.json")" = 600 ] || fail "the out file is mode $(file_mode "$WORK/chain.json"), not 600"
echo "PASS marker-chain: the out file holds the walked chain"

# 13
jq -n '[{number: 301, title: "Bug", body: "noise\nM\nmore", state: "open", state_reason: null}]' \
  > "$GH_DIR/issues.json"
chain; line "none" "a marker on a non-last line"
echo "PASS marker-chain: a marker on a non-last line is no hit"

# 14
usage_case

# 15
[ -s "$GH_LOG" ] || fail "no gh call was logged — the read-only check proves nothing"
if grep -v -x -F 'gh api repos/owner/repo/issues?state=all&per_page=100 --paginate' "$GH_LOG" > "$WORK/other"; then
  fail "marker-chain made a call other than the issue-list read: $(head -n 3 "$WORK/other")"
fi
echo "PASS marker-chain: no tracker write in any case"

# 16
mk 301 closed completed M | issues
printf 'a line of body\nM\n' > "$WORK/f.md"
run "$MAIN" $TRK create-followup --marker M --title "Follow up" --body-file "$WORK/f.md"
expect 0 "exists 301" "create-followup on a closed hit"
[ "$(creates)" = 0 ] || fail "create-followup created an issue for a closed hit"
echo "PASS create-followup: a closed hit is still exists"

echo "team-tracker-chain-test: OK"
