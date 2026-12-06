#!/usr/bin/env bash
# Offline test of the brownfield infrastructure chain: the router and renderer
# (.claude/lib/infra-facts.mjs), the architecture keep step (.claude/lib/architecture-keep.mjs)
# and the map-codebase workflow under a stub harness. Runs infra-facts.test.mjs (node:test).
#
# Usage: bash .claude/lib/tests/infra-facts-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"
command -v node >/dev/null 2>&1 || { echo "infra-facts-test: FAIL — node missing"; exit 1; }
T=$(mktemp "${TMPDIR:-/tmp}/infrafacts.XXXXXX") || { echo "infra-facts-test: FAIL — mktemp"; exit 1; }
trap 'rm -f "$T"' EXIT
node --test --test-reporter=tap "$ROOT/.claude/lib/tests/infra-facts.test.mjs" >"$T" 2>&1
RC=$?
# node's exit status decides first: a run that crashes after some `ok` lines is a failure.
if [ "$RC" -ne 0 ] || grep -q '^not ok ' "$T" || ! grep -q '^ok ' "$T"; then
  cat "$T"
  echo "infra-facts-test: FAIL (node exit $RC)"
  exit 1
fi
echo "infra-facts-test: OK ($(grep -c '^ok ' "$T") checks)"
