#!/usr/bin/env bash
# Offline contract test of /delegate (#437): one AskUserQuestion with the three scope questions in
# order, exactly one printed line in the /delegate grammar and no default scope, show and revoke
# through team-delegate.sh, the typed line recorded by team-delegate.sh grant. Text checks only —
# nothing is spawned, no session is driven (the dialog itself is a manual check in the Supervisor
# window). #578: the no-human-needed scope — the What question, its Narrow follow-up, no standing
# form, its summary card, and the scope ladder stated once.
#
# Usage: bash .claude/lib/tests/delegate-command-contract-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"

CMD=.claude/commands/delegate.md
FAILS=()
N=0
check() {  # check <rc> <what>
  N=$((N + 1))
  [ "$1" -eq 0 ] || FAILS+=("$2")
}
has() { grep -qF -- "$2" "$ROOT/$1"; }
# line_after <file> <ERE> <after> → the first matching line number greater than <after>, or empty.
line_after() {
  grep -nE -- "$2" "$ROOT/$1" 2>/dev/null | cut -d: -f1 | awk -v a="$3" '$1 > a { print; exit }'
}
# ordered <file> <ERE>… → 0 when each pattern first matches after the previous one (fail closed).
ordered() {
  local f="$1" at=0 n
  shift
  for re in "$@"; do
    n="$(line_after "$f" "$re" "$at")"
    [ -n "$n" ] || return 1
    at="$n"
  done
}

for f in "$CMD" .claude/lib/team-delegate.sh; do
  [ -f "$ROOT/$f" ]; check $? "missing file $f"
done

has "$CMD" 'AskUserQuestion' && ordered "$CMD" 'header `What`' 'header `How long`' 'header `Teams`'
check $? "#437 /delegate asks what, how long and which teams in one AskUserQuestion"

has "$CMD" 'delegate <questions|permissions|both|everything>' && has "$CMD" 'never a default' && has "$CMD" 'no grant made'
check $? "#437 /delegate prints exactly one line and never a default scope"

has "$CMD" 'Everything' && has .claude/lib/team-delegate.sh 'summary --ended'
check $? "#517 /delegate offers Everything and the everything line"

has "$CMD" 'bash .claude/lib/team-delegate.sh show' && has "$CMD" 'bash .claude/lib/team-delegate.sh pause' \
  && has "$CMD" 'revoke delegation'
check $? "#437 /delegate show and revoke run team-delegate.sh"

has "$CMD" 'bash .claude/lib/team-delegate.sh grant'
check $? "#437 /delegate records the typed line with team-delegate.sh grant"

DM=.agents/reference/team-decision-model.md; SUP=.agents/reference/roles/supervisor.md
ordered "$CMD" 'header `What`' '`Both`' '`Everything`' '`No human needed`' '`Narrow…`'
check $? "#578 What options"
has "$CMD" 'header `Narrow`' && has "$CMD" '`Questions only`' && has "$CMD" '`Permissions only`' \
  && has "$CMD" 'today'"'"'s `questions` and `permissions` lines'
check $? "#578 Narrow follow-up"
has "$CMD" '`Until revoked` is not offered' && has "$CMD" 'no-human-needed is time-bound only — at most 7 days, no standing form'
check $? "#578 no Until revoked"
has "$CMD" '### No human needed — summary card' && has "$CMD" 'No other scope shows a card' \
  && has "$CMD" '.agents/team/delegated/<team>-<run>.ledger.jsonl'
check $? "#578 summary card"
has "$DM" '### Scope ladder' && has "$DM" 'questions < permissions < both < everything < no-human-needed' \
  && ! grep -qF 'questions < permissions < both < everything < no-human-needed' "$ROOT/$CMD" "$ROOT/$SUP" \
  && has "$CMD" 'team-decision-model.md#scope-ladder' && has "$SUP" 'team-decision-model.md#scope-ladder' \
  && has "$SUP" 'not done — no tool:' && has .claude/team/prompts/teamlead.md '**No human needed.**'
check $? "#578 ladder once"

! grep -qF 'an overlap decision stays yours' "$ROOT/$CMD" \
  && grep -E 'what the AI will decide:.*overlap decision.*verif' "$ROOT/$CMD" >/dev/null
check $? "#584 card overlap decision"

for f in "${FAILS[@]+"${FAILS[@]}"}"; do echo "FAIL [$f]"; done
[ "${#FAILS[@]}" -eq 0 ] || exit 1
echo "delegate-command-contract-test: OK ($N checks)"
