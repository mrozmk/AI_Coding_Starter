#!/usr/bin/env bash
# Offline test of the tracker-history distillation: .claude/lib/history-distil.mjs (select, approve,
# args, render, ledger), history-readiness.mjs, discovery-ledger.mjs and the distil-history workflow
# under a stub harness. No network. Runs history-distil.test.mjs (node:test).
#
# Usage: bash .claude/lib/tests/history-distil-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"
command -v node >/dev/null 2>&1 || { echo "history-distil-test: FAIL — node missing"; exit 1; }
T=$(mktemp "${TMPDIR:-/tmp}/histdistil.XXXXXX") || { echo "history-distil-test: FAIL — mktemp"; exit 1; }
trap 'rm -f "$T"' EXIT
node --test --test-reporter=tap "$ROOT/.claude/lib/tests/history-distil.test.mjs" >"$T" 2>&1
RC=$?
# node's exit status decides first: a run that crashes after some `ok` lines is a failure. A skipped
# or todo case proves nothing, so either fails the step too.
if [ "$RC" -ne 0 ] || grep -q '^not ok ' "$T" || ! grep -q '^ok ' "$T" \
  || ! grep -qx '# skipped 0' "$T" || ! grep -qx '# todo 0' "$T"; then
  cat "$T"
  echo "history-distil-test: FAIL (node exit $RC)"
  exit 1
fi
grep '^ok ' "$T"
echo "history-distil-test: OK ($(grep -c '^ok ' "$T") checks)"
