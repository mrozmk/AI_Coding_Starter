#!/usr/bin/env bash
# Offline test of the BA intake over the tracker history: .claude/lib/history-intake.mjs (gate,
# candidates, eval) against a fixture repo and a private index store outside it. No network. Runs
# history-intake.test.mjs (node:test).
#
# Usage: bash .claude/lib/tests/history-intake-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"
command -v node >/dev/null 2>&1 || { echo "history-intake-test: FAIL — node missing"; exit 1; }
T=$(mktemp "${TMPDIR:-/tmp}/histintake.XXXXXX") || { echo "history-intake-test: FAIL — mktemp"; exit 1; }
trap 'rm -f "$T"' EXIT
node --test --test-reporter=tap "$ROOT/.claude/lib/tests/history-intake.test.mjs" >"$T" 2>&1
RC=$?
# node's exit status decides first: a run that crashes after some `ok` lines is a failure. A skipped
# or todo case proves nothing, so either fails the step too.
if [ "$RC" -ne 0 ] || grep -q '^not ok ' "$T" || ! grep -q '^ok ' "$T" \
  || ! grep -qx '# skipped 0' "$T" || ! grep -qx '# todo 0' "$T"; then
  cat "$T"
  echo "history-intake-test: FAIL (node exit $RC)"
  exit 1
fi
grep '^ok ' "$T"
echo "history-intake-test: OK ($(grep -c '^ok ' "$T") checks)"
