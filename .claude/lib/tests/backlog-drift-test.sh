#!/usr/bin/env bash
# Offline unit test of the backlog drift script of `/update-backlog --drift`
# (.claude/lib/backlog-drift.mjs): the refusals, the count line, the report signals, the Status /
# Ref sync, the watermark and the architecture reconcile. Fixture repos in temp roots only
# (node:test); PR bodies come from a --prs file, never from gh.
#
# Usage: bash .claude/lib/tests/backlog-drift-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"
command -v node >/dev/null 2>&1 || { echo "backlog-drift-test: FAIL — node missing"; exit 1; }
T=$(mktemp "${TMPDIR:-/tmp}/backlogdrift.XXXXXX") || { echo "backlog-drift-test: FAIL — mktemp"; exit 1; }
trap 'rm -f "$T"' EXIT
node --test --test-reporter=tap "$ROOT"/.claude/lib/tests/backlog-drift.test.mjs >"$T" 2>&1
RC=$?
# node's exit status decides first: a run that crashes after some `ok` lines is a failure.
if [ "$RC" -ne 0 ] || grep -q '^not ok ' "$T" || ! grep -q '^ok ' "$T"; then
  cat "$T"
  echo "backlog-drift-test: FAIL (node exit $RC)"
  exit 1
fi
# Every named case in the suite log: the gate needs per-case evidence.
grep -E '^(ok|not ok) ' "$T"
echo "backlog-drift-test: OK ($(grep -c '^ok ' "$T") checks)"
