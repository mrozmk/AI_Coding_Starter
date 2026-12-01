#!/usr/bin/env bash
# Offline unit test of the batch resolver of `/qa-verify batch` (.claude/lib/qa-batch.mjs): the
# first-parent units of a batch, their files and added plans, the walk state and pre-merge record of
# each plan, the default `from`, `--spec`, `--count` and the refusals. Fixture repos in temp roots
# only (node:test).
#
# Usage: bash .claude/lib/tests/qa-batch-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"
command -v node >/dev/null 2>&1 || { echo "qa-batch-test: FAIL — node missing"; exit 1; }
T=$(mktemp "${TMPDIR:-/tmp}/qabatch.XXXXXX") || { echo "qa-batch-test: FAIL — mktemp"; exit 1; }
trap 'rm -f "$T"' EXIT
node --test --test-reporter=tap "$ROOT"/.claude/lib/tests/qa-batch.test.mjs >"$T" 2>&1
RC=$?
# node's exit status decides first: a run that crashes after some `ok` lines is a failure.
if [ "$RC" -ne 0 ] || grep -q '^not ok ' "$T" || ! grep -q '^ok ' "$T"; then
  cat "$T"
  echo "qa-batch-test: FAIL (node exit $RC)"
  exit 1
fi
# Every named case in the suite log: the gate needs per-case evidence.
grep -E '^(ok|not ok) ' "$T"
echo "qa-batch-test: OK ($(grep -c '^ok ' "$T") checks)"
