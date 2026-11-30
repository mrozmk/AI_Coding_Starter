#!/usr/bin/env bash
# Offline unit test of the /seo-geo-audit probe (redirect round, host guard, page mode, links,
# hreflang, 404, side files), the sitemap sample, the PageSpeed API caller, the owner-file importer
# (fixtures, no network at all) and the command/checklist text. Loopback only (127.0.0.1), no internet.
# Runs seo-geo-audit.test.mjs and owner-data.test.mjs (node:test).
#
# Usage: bash .claude/lib/tests/seo-geo-audit-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"
command -v node >/dev/null 2>&1 || { echo "seo-geo-audit-test: FAIL — node missing"; exit 1; }
T=$(mktemp "${TMPDIR:-/tmp}/seogeounit.XXXXXX") || { echo "seo-geo-audit-test: FAIL — mktemp"; exit 1; }
trap 'rm -f "$T"' EXIT
node --test --test-reporter=tap "$ROOT/.claude/lib/tests/seo-geo-audit.test.mjs" "$ROOT/.claude/lib/tests/owner-data.test.mjs" >"$T" 2>&1
RC=$?
# node's exit status decides first: a run that crashes after some `ok` lines is a failure.
if [ "$RC" -ne 0 ] || grep -q '^not ok ' "$T" || ! grep -q '^ok ' "$T"; then
  cat "$T"
  echo "seo-geo-audit-test: FAIL (node exit $RC)"
  exit 1
fi
echo "seo-geo-audit-test: OK ($(grep -c '^ok ' "$T") checks)"
