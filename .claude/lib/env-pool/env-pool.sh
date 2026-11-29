#!/usr/bin/env bash
# Machine-wide pool of local test environments (core; inert until qa-env.json has an env_pool contract).
# Usage: bash "${HARNESS_MAIN:-<git toplevel>}/.claude/lib/env-pool/env-pool.sh" [--main <dir>] <verb> …
#   reserve [--what <label>] [--wait <s>|--no-wait] [--holder-pid <pid>]
#                 → "reserved slot=<n> url=<url> token=<t> waited=<s>"
#   release <token> · held <token> · status [--json] · sweep [--all]
# Exit: 0 ok · 1 not held · 2 usage · 3 SKIPPED — <reason> (stdout) · 4 not reserved (busy, timeout,
#   holder gone) · 5 a start or stop failed (a slot may be blocked) · 6 refused contract · 130 cancelled.
# Main checkout: --main → HARNESS_MAIN → parent of HARNESS_REGISTRY → the git toplevel (never a team
#   clone). The engine always runs from main's copy; a copy elsewhere re-execs it.
# Env: ENV_POOL_DIR (~/.agent-ops/env-pool), ENV_POOL_LOG (~/.agent-ops/env-pool.log), ENV_POOL_POLL,
#   ENV_POOL_NOTICE. Contract: .agents/reference/local-env-pool.md
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
usage() { sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }

MAIN=""
if [ "${1:-}" = --main ]; then [ $# -ge 2 ] || usage; MAIN="$2"; shift 2; fi
[ $# -ge 1 ] || usage
if [ -z "$MAIN" ]; then
  MAIN="${HARNESS_MAIN:-}"
  if [ -z "$MAIN" ] && [ -n "${HARNESS_REGISTRY:-}" ]; then MAIN="${HARNESS_REGISTRY%/.agents/team/registry}"; fi
  if [ -z "$MAIN" ]; then
    MAIN="$(git rev-parse --show-toplevel 2>/dev/null || true)"
    if [ -z "$MAIN" ] || [ -f "$MAIN/.agents/team/team.json" ]; then
      echo "SKIPPED — main checkout unknown (set HARNESS_MAIN)"; exit 3
    fi
  fi
fi
[ -d "$MAIN" ] || { echo "SKIPPED — main checkout $MAIN not found"; exit 3; }
MAIN="$(cd "$MAIN" && pwd -P)"

# The clone is application input only: the engine that runs is the bound main checkout's.
if [ "$HERE" != "$MAIN/.claude/lib/env-pool" ]; then
  [ -f "$MAIN/.claude/lib/env-pool/env-pool.sh" ] \
    || { echo "SKIPPED — no environment pool in the main checkout"; exit 3; }
  exec bash "$MAIN/.claude/lib/env-pool/env-pool.sh" --main "$MAIN" "$@"
fi

verb="$1"; shift
case "$verb" in reserve|release|held|status|sweep) ;; *) usage ;; esac
CLONE="$(git rev-parse --show-toplevel 2>/dev/null || true)"
[ -n "$CLONE" ] || CLONE="$MAIN"

# A tracked background child: a trapped signal interrupts `wait` at once (gate-lock.sh pattern).
python3 -I "$HERE/env_pool.py" "$verb" --main "$MAIN" --clone "$CLONE" --caller-ppid "$PPID" "$@" &
ENGINE=$!
trap 'kill -TERM "$ENGINE" 2>/dev/null' INT TERM HUP
rc=0
wait "$ENGINE" || rc=$?
# A trapped signal returns from `wait` early: wait once more for the engine's own code.
if [ "$rc" -gt 128 ] && kill -0 "$ENGINE" 2>/dev/null; then rc=0; wait "$ENGINE" || rc=$?; fi
exit "$rc"
