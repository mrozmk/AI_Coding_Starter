#!/usr/bin/env bash
# Offline test of the discovery coverage gate (#528): .claude/lib/backlog-coverage.mjs on scratch
# copies of fixtures/backlog-coverage. Runs backlog-coverage.test.mjs (node:test).
#
# Usage: bash .claude/lib/tests/backlog-coverage-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"
command -v node >/dev/null 2>&1 || { echo "backlog-coverage-test: FAIL — node missing"; exit 1; }
T=$(mktemp "${TMPDIR:-/tmp}/backlogcoverage.XXXXXX") || { echo "backlog-coverage-test: FAIL — mktemp"; exit 1; }
trap 'rm -f "$T"' EXIT
node --test --test-reporter=tap "$ROOT/.claude/lib/tests/backlog-coverage.test.mjs" >"$T" 2>&1
RC=$?
# node's exit status decides first: a run that crashes after some `ok` lines is a failure.
if [ "$RC" -ne 0 ] || grep -q '^not ok ' "$T" || ! grep -q '^ok ' "$T"; then
  cat "$T"
  echo "backlog-coverage-test: FAIL (node exit $RC)"
  exit 1
fi
# The case names, so the suite's step log names every passed case.
grep '^ok ' "$T"
echo "backlog-coverage-test: OK ($(grep -c '^ok ' "$T") checks)"
