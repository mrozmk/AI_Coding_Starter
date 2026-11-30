#!/usr/bin/env bash
# Offline unit test of the runtime walk runner (.claude/lib/runtime-walk/walk.mjs): the plan's
# RUNTIME WALK section parser, endpoint flows against a local 127.0.0.1 stub app, command flows in
# a disposable copy, skips, the look delta, the base worktree lock, the server-log watch and the
# verdict over the expected observation set. No browser, temp roots only (node:test).
#
# Usage: bash .claude/lib/tests/runtime-walk-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"
command -v node >/dev/null 2>&1 || { echo "runtime-walk-test: FAIL — node missing"; exit 1; }
T=$(mktemp "${TMPDIR:-/tmp}/rtwalk.XXXXXX") || { echo "runtime-walk-test: FAIL — mktemp"; exit 1; }
trap 'rm -f "$T"' EXIT
node --test --test-reporter=tap "$ROOT"/.claude/lib/tests/runtime-walk.test.mjs >"$T" 2>&1
RC=$?
# node's exit status decides first: a run that crashes after some `ok` lines is a failure.
if [ "$RC" -ne 0 ] || grep -q '^not ok ' "$T" || ! grep -q '^ok ' "$T"; then
  cat "$T"
  echo "runtime-walk-test: FAIL (node exit $RC)"
  exit 1
fi
# Every named case in the suite log: the gate needs per-case evidence.
grep -E '^(ok|not ok) ' "$T"
echo "runtime-walk-test: OK ($(grep -c '^ok ' "$T") checks)"
