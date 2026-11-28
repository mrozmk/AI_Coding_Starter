#!/bin/bash
# PreToolUse(WebFetch, Bash) guard, team mode only (#382): a short table of dangerous effects in a
# Bash command (lib/guard_team_egress.py) — it denies a secret sent in a request body, a bash socket,
# downloaded code executed and a Bash write into the guard layer; it asks the Operator for a push
# to a foreign host, a gh write to someone else's repo, a heavy account operation, a remote shell
# or copy and the install of a package the project lacks. Everything else passes with no output,
# a command it cannot parse and every WebFetch included. Never allows. A guard that cannot run at
# all (no python3, a crash at start) asks.
# Contract: .agents/reference/security-egress.md, .agents/reference/team-mode.md
# Supervisor touch log: every Supervisor ask or deny appends to .agents/touches/<yyyy-mm>.jsonl.

# The fail-closed ask's touch-log line (the Python writer records every other verdict). Known limit:
# the shell has no no-follow / non-blocking open, so this checks, then appends — a path swapped in
# between is not caught. Never changes the verdict.
touch_fallback() { # <rc>
  local p="${CLAUDE_PROJECT_DIR:-}" d f who machine
  [ "${TEAM_SESSION_ROLE:-}" = Supervisor ] && [ -z "${TEAM_RUN_TEAM:-}" ] && [ -n "$p" ] || return 0
  { [ -e "$p/.agents/team/session.json" ] || [ -e "$p/.agents/team/team.json" ]; } && return 0
  command -v date >/dev/null 2>&1 && command -v mkdir >/dev/null 2>&1 || return 0
  for d in "$p/.agents" "$p/.agents/touches"; do
    [ -e "$d" ] || [ -L "$d" ] || mkdir -m 700 "$d" 2>/dev/null
    [ -d "$d" ] && [ ! -L "$d" ] || return 0
  done
  f="$p/.agents/touches/$(date -u +%Y-%m 2>/dev/null).jsonl"
  { [ -L "$f" ] || [ -p "$f" ]; } && return 0
  if [ -e "$f" ]; then
    [ -f "$f" ] && command -v find >/dev/null 2>&1 \
      && [ -n "$(find "$f" -prune -links 1 2>/dev/null)" ] || return 0
  fi
  who="${USER:-}"; who="${who//[^A-Za-z0-9._-]/}"
  machine="$(hostname -s 2>/dev/null)"; machine="${machine//[^A-Za-z0-9._-]/}"
  ( umask 077
    printf '{"at":"%s","machine":"%s","who":"%s","where":"solo ?","kind":"permission","what":"guard failed to run (rc %s)","reason":"guard","answer":"","wait_s":null}\n' \
      "$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)" "${machine:0:100}" "${who:0:100}" "$1" >> "$f"
  ) 2>/dev/null
  return 0
}

# Armed in a team run (session.json / TEAM_RUN_TEAM) and in every role session (TEAM_SESSION_ROLE:
# Supervisor, TeamLead, Advisor are launched with only that).
[ -f "${CLAUDE_PROJECT_DIR:-.}/.agents/team/session.json" ] || [ -n "${TEAM_RUN_TEAM:-}" ] \
  || [ -n "${TEAM_SESSION_ROLE:-}" ] || exit 0
payload="$(cat)"
out="$(printf '%s' "$payload" | python3 -I -B "$(dirname "$0")/lib/guard_team_egress.py" 2>/dev/null)"
rc=$?
if [ "$rc" -ne 0 ]; then
  printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask","permissionDecisionReason":"team egress: guard failed to run (rc '"$rc"') — Operator must approve (fail-closed)."}}'
  touch_fallback "$rc"
  exit 0
fi
[ -n "$out" ] && printf '%s\n' "$out"
exit 0
