#!/usr/bin/env bash
# Start preflights of /start-team.
#   memory-only (step 3a): refuse a ticket no team stage can deliver — every file its wanted change
#     writes lies under .agents/memory/, which guard-team-memory.sh blocks for every team stage (the
#     wrapup writes memory in its own clone only). The Supervisor lists the files; this script
#     decides, with the guard's own path rule (guard-team-memory.sh, `case "$FILE"`).
#   operator-start (step 3c, #637): hold a ticket marked for the Operator's start in the
#     Supervisor's unattended start — the label `operator-start`, or a body line starting
#     `**Operator start:**` (either is enough). <what> is the rest of that line without a leading
#     `touches `; none → `an external service or real data`. The ticket file holds `labels` (array)
#     and `body` (string): step 3's ticket.json, or for Jira the {labels, body} the Supervisor writes
#     from its MCP read.
#
# Usage: bash .claude/lib/team-scope.sh memory-only <KEY> <path>…
#        bash .claude/lib/team-scope.sh operator-start <KEY> --ticket-file <json>
# Exit: 0 a path lies outside .agents/memory/ | not marked · 2 usage, unreadable ticket file ·
# 3 refused (one `refused:` line) | held (one `held:` line)
# Bash 3.2 compatible (macOS /bin/bash).
set -euo pipefail
usage() { sed -n '14,17p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }

if [ "${1:-}" = operator-start ]; then
  [ $# -eq 4 ] && [ -n "$2" ] && [ "$2" != --ticket-file ] && [ "$3" = --ticket-file ] || usage
  KEY="${2#\#}"; F="$4"
  [ -f "$F" ] && jq -e '((.labels // []) | type) == "array" and ((.body // "") | type) == "string"' "$F" >/dev/null 2>&1 || usage
  LABEL="$(jq -r '[(.labels // [])[] | if type == "object" then .name else . end | tostring] | index("operator-start") != null' "$F")"
  LINE="$(jq -r '(.body // "") | split("\n") | map(sub("\r$"; "")) | map(select(startswith("**Operator start:**"))) | first // empty' "$F")"
  [ "$LABEL" = true ] || [ -n "$LINE" ] || exit 0
  WHAT="$(printf '%s' "${LINE#\*\*Operator start:\*\*}" | sed 's/^[[:space:]]*//; s/^touches[[:space:]]*//; s/[[:space:]]*$//')"
  echo "held: #$KEY waits for you — touches ${WHAT:-an external service or real data}"
  exit 3
fi

[ "${1:-}" = memory-only ] && [ -n "${2:-}" ] && [ $# -ge 3 ] || usage
KEY="${2#\#}"; shift 2
for p in "$@"; do
  case "$p" in
    .agents/memory|.agents/memory/*|*/.agents/memory|*/.agents/memory/*) ;;
    *) exit 0 ;;
  esac
done
echo "refused: #$KEY — memory-only change ($*): no team stage may write .agents/memory/ (guard-team-memory.sh) — do it in a solo session or ask the Supervisor"
exit 3
