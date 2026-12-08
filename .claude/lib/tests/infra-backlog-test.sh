#!/usr/bin/env bash
# Offline test of the infrastructure placement (#523): the architecture environments reader
# (.claude/lib/arch-environments.mjs — show, fill-qa-env, check-environments) and the backlog
# checker on owner-split fixture backlogs. Runs infra-backlog.test.mjs (node:test).
#
# Usage: bash .claude/lib/tests/infra-backlog-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"
command -v node >/dev/null 2>&1 || { echo "infra-backlog-test: FAIL — node missing"; exit 1; }
T=$(mktemp "${TMPDIR:-/tmp}/infrabacklog.XXXXXX") || { echo "infra-backlog-test: FAIL — mktemp"; exit 1; }
trap 'rm -f "$T"' EXIT
node --test --test-reporter=tap "$ROOT/.claude/lib/tests/infra-backlog.test.mjs" >"$T" 2>&1
RC=$?
# node's exit status decides first: a run that crashes after some `ok` lines is a failure.
if [ "$RC" -ne 0 ] || grep -q '^not ok ' "$T" || ! grep -q '^ok ' "$T"; then
  cat "$T"
  echo "infra-backlog-test: FAIL (node exit $RC)"
  exit 1
fi
# The case names, so the suite's step log names every passed case.
grep '^ok ' "$T"
echo "infra-backlog-test: OK ($(grep -c '^ok ' "$T") checks)"
