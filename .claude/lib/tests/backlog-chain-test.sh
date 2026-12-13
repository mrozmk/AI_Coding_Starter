#!/usr/bin/env bash
# Offline end-to-end walk of the backlog chain over two example projects (#532,
# .claude/lib/tests/backlog-chain.test.mjs): migration, checker and coverage gate, design ties,
# the recorded review, the delivery plan, a landed wave, the drift check and the plan again, each
# writer run twice. Scratch git copies in temp roots only (node:test); no network.
#
# Usage: bash .claude/lib/tests/backlog-chain-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"
command -v node >/dev/null 2>&1 || { echo "backlog-chain-test: FAIL — node missing"; exit 1; }
T=$(mktemp "${TMPDIR:-/tmp}/backlogchain.XXXXXX") || { echo "backlog-chain-test: FAIL — mktemp"; exit 1; }
trap 'rm -f "$T"' EXIT
node --test --test-reporter=tap "$ROOT"/.claude/lib/tests/backlog-chain.test.mjs >"$T" 2>&1
RC=$?
fail() { cat "$T"; echo "backlog-chain-test: FAIL — $1"; exit 1; }
# node's exit status decides first: a run that crashes after some `ok` lines is a failure.
[ "$RC" -eq 0 ] || fail "node exit $RC"
grep -q '^ *not ok ' "$T" && fail "a case is not ok"
for c in '# fail 0' '# skipped 0' '# todo 0'; do grep -qxF "$c" "$T" || fail "no '$c' line"; done

NEW='new example walks the backlog chain end to end'
LEGACY='legacy example walks the backlog chain end to end'
BROKEN='a broken link fails with the link name'
LINKS_COMMON=(
  'link 2 discovery and architecture reach the backlog'
  'link 3 design ties'
  'link 4 the review is recorded'
  'link 5 plan with waves'
  'link 6 a batch lands'
  'link 7 the drift check'
  'link 8 the plan again'
  'repeat: the checker render changes nothing'
  'repeat: the review record changes nothing'
  'repeat: the plan changes nothing'
  'repeat: the drift sync writes nothing twice'
  'repeat: the watermark record changes nothing'
)
LINKS_LEGACY=(
  'link 0 older shapes are refused until migrated'
  'link 1 migration'
  'repeat: the migration changes nothing'
  'repeat: the profile conversion changes nothing'
)

# How often `name` is an indented `ok` line inside the block of top-level case `case` (node:test
# prints a case's subtests before its own line; the block is every indented line since the
# previous top-level line).
count_in_case() {
  awk -v want="$1" -v name="$2" '
    /^(ok|not ok) [0-9]+ - / { if (substr($0, index($0, " - ") + 3) == want) { print n + 0; done = 1; exit } n = 0; next }
    /^ +ok [0-9]+ - / { if (substr($0, index($0, " - ") + 3) == name) n++ }
    END { if (!done) print 0 }' "$T"
}
for top in "$NEW" "$LEGACY" "$BROKEN"; do
  grep -qE "^ok [0-9]+ - ${top}\$" "$T" || fail "no top-level ok line for: $top"
done
for name in "${LINKS_COMMON[@]}"; do
  [ "$(count_in_case "$NEW" "$name")" = 1 ] || fail "new: '$name' is not ok exactly once"
  [ "$(count_in_case "$LEGACY" "$name")" = 1 ] || fail "legacy: '$name' is not ok exactly once"
done
for name in "${LINKS_LEGACY[@]}"; do
  [ "$(count_in_case "$LEGACY" "$name")" = 1 ] || fail "legacy: '$name' is not ok exactly once"
done

# Every named case in the suite log: the gate needs per-case evidence.
grep -E '^ *(ok|not ok) ' "$T"
echo "backlog-chain-test: OK ($(grep -cE '^ *ok ' "$T") checks)"
