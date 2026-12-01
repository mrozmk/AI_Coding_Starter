#!/bin/bash
# Checks state — which control mechanisms the gates rely on are not in order, per project and
# machine (runtime environment, validation gates, cross-model reviewer, browser driver; info:
# regression setup, design reference). One script computes, places print: the upkeep row in /prime,
# qa-probe.sh, the /check-implementation final report, /maintain:cleanup-workflow.
#
#   checks-verification.sh state [--all] [--format line|rows|json]
#                         line (default): <label>: <state> · rows: CHECKS_STATE<TAB><id><TAB><label><TAB><state>
#   checks-verification.sh prove runtime-env [--wait <s>]   one proof through an environment pool slot
#   checks-verification.sh fill --set <key>=<value> …       only empty env_pool keys of .claude/qa-env.json
#   checks-verification.sh traps [--env local|slot|deployed]  the Verification traps of CLAUDE.md
#
# state and traps are static (never start an app, never touch the network) and exit 0 always —
# silent outside a git work tree or without python3. prove and fill refuse in a team role session
# (.agents/team/session.json) and in a checkout whose pool is bound to another main checkout.
# Exit: 0 ok · 1 blocked (prove) · 2 usage · 3 not configured · 4 refused (role session, bound
# elsewhere, busy). Env: HARNESS_MAIN, ENV_POOL_DIR, ENV_POOL_LOG.
# Reference: .agents/reference/checks-verification.md
if ! command -v python3 >/dev/null 2>&1; then
  case "${1:-}" in state | traps) exit 0 ;; esac
  echo "checks-verification: python3 not on PATH" >&2
  exit 2
fi
exec python3 -B "$(dirname "$0")/checks_verification.py" "$@"
