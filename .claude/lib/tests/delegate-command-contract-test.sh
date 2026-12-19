#!/usr/bin/env bash
# Offline contract test of /delegate (#437): one AskUserQuestion with the three scope questions in
# order, exactly one printed line in the /delegate grammar and no default scope, show and revoke
# through team-delegate.sh, the typed line recorded by team-delegate.sh grant. Text checks only —
# nothing is spawned, no session is driven (the dialog itself is a manual check in the Supervisor
# window). #578: the no-human-needed scope — no standing form, its summary card, and the scope
# ladder stated once. #631: the What question offers four scopes (Questions & permissions, No human
# needed, Questions only, Permissions only), each saying what the Supervisor answers and what stays
# the Operator's; the ladder has the same four in two columns; `everything` is an older phrase.
#
# Usage: bash .claude/lib/tests/delegate-command-contract-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"
T="$(mktemp -d)" || exit 1
trap 'rm -rf "$T"' EXIT

CMD=.claude/commands/delegate.md
FAILS=()
N=0
check() {  # check <rc> <what>
  N=$((N + 1))
  if [ "$1" -eq 0 ]; then echo "PASS [$2]"; else echo "FAIL [$2]"; FAILS+=("$2"); fi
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

has "$CMD" 'bash .claude/lib/team-delegate.sh show' && has "$CMD" 'bash .claude/lib/team-delegate.sh pause' \
  && has "$CMD" 'revoke delegation'
check $? "#437 /delegate show and revoke run team-delegate.sh"

has "$CMD" 'bash .claude/lib/team-delegate.sh grant'
check $? "#437 /delegate records the typed line with team-delegate.sh grant"

DM=.agents/reference/team-decision-model.md; SUP=.agents/reference/roles/supervisor.md
# The What question: from its header line to the How long header line.
awk '/^ *- header `What`/ { on = 1 } /^ *- header `How long`/ { on = 0 } on' "$ROOT/$CMD" > "$T/what.txt" 2>/dev/null
grep -oE '^ *- `[^`]+`:' "$T/what.txt" | sed -E 's/^ *- `([^`]+)`:$/\1/' > "$T/what-labels.txt"
printf '%s\n' 'Questions & permissions' 'No human needed' 'Questions only' 'Permissions only' > "$T/what-want.txt"
diff -q "$T/what-labels.txt" "$T/what-want.txt" >/dev/null && ! has "$CMD" 'header `Narrow`'
check $? "#631 What offers the four scopes"

opt() { grep -E "^ *- \`$1\`:" "$T/what.txt"; }  # opt <label> → its option line
every_opt() {
  local l line
  for l in 'Questions & permissions' 'No human needed' 'Questions only' 'Permissions only'; do
    line="$(opt "$l")"
    [ "$(printf '%s\n' "$line" | grep -c .)" = 1 ] || return 1
    grep -qF 'Supervisor answers:' <<<"$line" && grep -qF 'Still yours:' <<<"$line" || return 1
  done
  line="$(opt 'Questions & permissions' | sed 's/.*Still yours://')"
  grep -qF 'plan gates' <<<"$line" && grep -qF 'abandon / stop / close' <<<"$line" || return 1
  line="$(opt 'No human needed' | sed 's/Still yours:.*//')"
  grep -qF 'freely' <<<"$line" && grep -qF 'no handback' <<<"$line" && grep -qF 'plan gates' <<<"$line"
}
every_opt
check $? "#631 every option says what the Supervisor answers and what stays yours"

has "$CMD" 'Line words: `Questions & permissions` → `both`, `No human needed` → `no-human-needed`, `Questions only` → `questions`, `Permissions only` → `permissions`.' \
  && has "$CMD" 'delegate <questions|permissions|both|everything|no-human-needed>' \
  && has .claude/lib/team-delegate.sh 'delegate <questions|permissions|both|everything|no-human-needed>'
check $? "#631 labels map to the line words"

grep -F '`delegate everything …`' "$ROOT/$CMD" 2>/dev/null | grep -qF 'still work' \
  && has "$DM" 'retired from /delegate (#631)' \
  && has "$CMD" 'a batch decision, an overlap decision, deny rules and blocked commands stay the Operator' \
  && has "$DM" 'batch decisions, deny rules, blocked commands and an overlap decision stay the Operator'
check $? "#631 everything is an older phrase"

# last_cell <table row> → its last cell.
last_cell() { awk -F'|' '{ print $(NF - 1) }' <<<"$1"; }
ladder_ok() {
  awk '/^\| Scope \| The Supervisor answers \| Still the Operator'"'"'s \|$/ { on = 1; next } on && /^$/ { exit } on' "$ROOT/$DM" \
    | grep -v '^|---' > "$T/ladder.txt"
  [ "$(grep -c . "$T/ladder.txt")" = 4 ] || return 1
  local i=0 p perm both
  for p in '| `questions` ' '| `permissions` ' '| `both` (Questions & permissions) ' '| `no-human-needed` '; do
    i=$((i + 1))
    [ "$(sed -n "${i}p" "$T/ladder.txt" | cut -c1-${#p})" = "$p" ] || return 1
  done
  perm="$(last_cell "$(sed -n 2p "$T/ladder.txt")")"; both="$(last_cell "$(sed -n 3p "$T/ladder.txt")")"
  ! grep -qF 'and the clearance part' <<<"$perm" \
    && grep -qF 'every operator-tier request outside the clearance part' <<<"$perm" \
    && grep -qF 'every operator-tier request outside the clearance part' <<<"$both" \
    && opt 'Questions & permissions' | grep -qF 'operator-tier asks outside the clearance part'
}
has "$DM" '| Scope | The Supervisor answers | Still the Operator'"'"'s |' && has "$DM" 'two parallel parts' && ladder_ok
check $? "#631 ladder: four scopes in two columns"

has .claude/lib/team-delegate.sh 'except a batch and an overlap decision' \
  && has .claude/lib/team-delegate.sh 'scope everything is retired from /delegate (#631)' \
  && has "$SUP" 'a batch decision, an overlap decision and deny rules'
check $? "#631 show and supervisor agree on everything"

has "$CMD" '`Until revoked` is not offered' && has "$CMD" 'no-human-needed is time-bound only — at most 7 days, no standing form'
check $? "#578 no Until revoked"
has "$CMD" '### No human needed — summary card' && has "$CMD" 'No other scope shows a card' \
  && has "$CMD" '.agents/team/delegated/<team>-<run>.ledger.jsonl'
check $? "#578 summary card"
has "$DM" '### Scope ladder' && has "$DM" 'questions < permissions < both < no-human-needed' \
  && ! grep -qF 'questions < permissions < both < no-human-needed' "$ROOT/$CMD" "$ROOT/$SUP" \
  && has "$CMD" 'team-decision-model.md#scope-ladder' && has "$SUP" 'team-decision-model.md#scope-ladder' \
  && has "$SUP" 'not done — no tool:' && has .claude/team/prompts/teamlead.md '**No human needed.**'
check $? "#578 ladder once"

! grep -qF 'an overlap decision stays yours' "$ROOT/$CMD" \
  && grep -E 'what the AI will decide:.*overlap decision.*verif' "$ROOT/$CMD" >/dev/null
check $? "#584 card overlap decision"

ST=.claude/commands/start-team.md
ordered "$ST" 'team-scope\.sh memory-only' 'team-scope\.sh operator-start' '3b\. \*\*Claim the ticket\*\*' \
  && has "$ST" 'An Operator-ordered start skips 3c' && has "$ST" 'the start check failed'
check $? "#637 start-team holds a marked ticket before the claim"
has "$SUP" 'supervisor-no-wait-hook.sh' && has "$SUP" 'not done — needs the Operator' && has "$SUP" 'team-delegate.sh ticket-gate' \
  && has "$SUP" 'proposals (open):' && has "$SUP" 'team-scope.sh operator-start' && has "$SUP" '"załóż 1 i 3"' \
  && has "$ST" 'team-scope.sh operator-start' && has .agents/reference/supervisor-sessions.md 'supervisor-no-wait-hook.sh'
check $? "#637 supervisor contract names the night rules"

[ "${#FAILS[@]}" -eq 0 ] || exit 1
echo "delegate-command-contract-test: OK ($N checks)"
