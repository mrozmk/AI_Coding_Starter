#!/usr/bin/env bash
# Offline unit test of .claude/lib/discover-coverage.mjs (plan, filter, record) and the /discover Phase 4a texts.
# Runs discover-coverage.test.mjs (node:test). No network.
#
# Usage: bash .claude/lib/tests/discover-coverage-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"
command -v node >/dev/null 2>&1 || { echo "discover-coverage-test: FAIL — node missing"; exit 1; }
T=$(mktemp "${TMPDIR:-/tmp}/dcov.XXXXXX") || { echo "discover-coverage-test: FAIL — mktemp"; exit 1; }
trap 'rm -f "$T"' EXIT
node --test --test-reporter=tap "$ROOT/.claude/lib/tests/discover-coverage.test.mjs" >"$T" 2>&1
RC=$?
# node's exit status decides first: a run that crashes after some `ok` lines is a failure.
if [ "$RC" -ne 0 ] || grep -q '^not ok ' "$T" || ! grep -q '^ok ' "$T"; then
  cat "$T"
  echo "discover-coverage-test: FAIL (node exit $RC)"
  exit 1
fi
grep '^ok ' "$T"
echo "discover-coverage-test: OK ($(grep -c '^ok ' "$T") checks)"
