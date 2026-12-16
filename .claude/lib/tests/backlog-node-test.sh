#!/usr/bin/env bash
# Offline test of the backlog scripts through their CLIs: the checker (backlog-check.mjs), the
# migrator (backlog-migrate.mjs), the delivery plan (delivery-plan.mjs), the Jira issue reader of
# adopted rows (jira-criteria.mjs), the named-slice adoption (jira-adopt.mjs) with its install
# transaction (backlog-install.mjs) and the triage of adopted rows (jira-triage.mjs). Runs their
# seven node:test files in one node --test call.
#
# Usage: bash .claude/lib/tests/backlog-node-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"
command -v node >/dev/null 2>&1 || { echo "backlog-node-test: FAIL — node missing"; exit 1; }
T=$(mktemp "${TMPDIR:-/tmp}/backlognode.XXXXXX") || { echo "backlog-node-test: FAIL — mktemp"; exit 1; }
trap 'rm -f "$T"' EXIT
node --test --test-reporter=tap "$ROOT/.claude/lib/backlog-check.test.mjs" \
  "$ROOT/.claude/lib/backlog-migrate.test.mjs" "$ROOT/.claude/lib/delivery-plan.test.mjs" \
  "$ROOT/.claude/lib/tests/jira-criteria.test.mjs" "$ROOT/.claude/lib/tests/jira-adopt.test.mjs" \
  "$ROOT/.claude/lib/tests/backlog-install.test.mjs" "$ROOT/.claude/lib/tests/jira-triage.test.mjs" >"$T" 2>&1
RC=$?
# node's exit status decides first: a run that crashes after some `ok` lines is a failure.
if [ "$RC" -ne 0 ] || grep -q '^not ok ' "$T" || ! grep -q '^ok ' "$T"; then
  cat "$T"
  echo "backlog-node-test: FAIL (node exit $RC)"
  exit 1
fi
# The case names, so the suite's step log names every passed case.
grep '^ok ' "$T"
echo "backlog-node-test: OK ($(grep -c '^ok ' "$T") checks)"
