#!/usr/bin/env bash
# Offline contract test of the triage texts of adopted rows (#470): `/jira triage` (Flow K and its
# reference), the client-ticket comparison of `/jira send` with its draft fields, the restage
# precondition of `/jira adopt`, the resync pointer and the adoption reference.
# One check per label; text checks only; a missing file fails.
#
# Usage: bash .claude/lib/tests/adoption-triage-contract-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"

SK=.claude/skills/jira/SKILL.md
TP=.claude/skills/jira/references/triage-pattern.md
SP=.claude/skills/jira/references/send-pattern.md
AP=.claude/skills/jira/references/adopt-pattern.md
RP=.claude/skills/jira/references/resync-pattern.md
DP=.claude/skills/jira/references/draft-pattern.md
JA=.agents/reference/jira-adoption.md

FAILS=()
N=0
OK=0
has() {  # has <file> <literal> — fails closed on a missing file
  [ -f "$ROOT/$1" ] && grep -qF -- "$2" "$ROOT/$1"
}
hasnt() {  # hasnt <file> <literal> — a missing file fails too
  [ -f "$ROOT/$1" ] && ! grep -qF -- "$2" "$ROOT/$1"
}
in_slice() {  # in_slice <file> <from literal> <to literal> <literal> — between the first <from> line and the next <to> line
  [ -f "$ROOT/$1" ] || return 1
  awk -v a="$2" -v b="$3" 'on && index($0, b) { exit } index($0, a) { on = 1 } on' "$ROOT/$1" | grep -qF -- "$4"
}
RC=0
step() { "$@" || RC=1; }
label() {  # label <text> — closes the group of steps since the previous label
  N=$((N + 1))
  if [ "$RC" -eq 0 ]; then OK=$((OK + 1)); echo "ok — $1"; else FAILS+=("$1"); echo "adoption-triage-contract-test: FAIL — $1"; fi
  RC=0
}

step has "$SK" '## Flow K — Triage'
step has "$SK" '| `triage [<EPIC-KEY>…]'
step has "$SK" 'Bash(node .claude/lib/jira-triage.mjs:*)'
label 'jira skill: /jira triage'

step has "$TP" 'Read-only toward Jira'
step hasnt "$TP" 'jira_create_issue'
step hasnt "$TP" 'jira_update_issue'
step hasnt "$TP" 'jira_transition_issue'
step hasnt "$TP" 'jira_add_comment'
step hasnt "$TP" 'jira_create_issue_link'
step has "$TP" 'node .claude/lib/jira-triage.mjs keys --json'
step has "$TP" 'jira-triage.mjs triage'
step has "$TP" 'jira-triage.mjs accept --report'
step has "$TP" 'jira-triage.mjs stats'
step has "$TP" 'incomplete read — nothing triaged'
label 'triage flow: read-only and its script'

step has "$TP" 'backlog-source.sh owner'
step has "$TP" 'adoption.md is invalid'
step has "$TP" '.agents/.pending-update/'
label 'triage flow: preconditions'

step has "$TP" 'rerun that batch without the named keys'
step has "$TP" 'no key left — skip the rerun'
step has "$TP" 'jira_get_issue'
step has "$TP" 'never "deleted"'
label 'triage flow: rejected keys and direct reads'

step has "$TP" 'Are you <Order author>'
step in_slice "$TP" '## The owner loop' '## ' 'team role session'
step has "$TP" 'Needed by'
step hasnt "$TP" 'Starts after <dependent'
label 'triage flow: the owner loop'

step has "$SP" '### 5b.'
step in_slice "$SP" '### 5b.' '### 6.' '.agents/backlog/adoption.md'
step has "$SP" 'jira-triage.mjs compare'
step in_slice "$SP" '### 9.' '### 10.' 'jira-triage.mjs compare'
step in_slice "$SP" '### 9.' '### 10.' '.agents/backlog/adoption.md'
step has "$SP" 'jira-triage.mjs hold --draft'
step has "$SP" 'held after confirm — possible duplicate of'
step has "$SP" 'held_by'
step has "$SP" 'duplicate_waivers'
step has "$SP" 'unresolved'
step has "$SP" 'new client tickets under'
label 'send: comparison before create'

step has "$DP" 'held_by:'
step has "$DP" 'duplicate_waivers:'
label 'draft frontmatter'

step has "$AP" 'jira-triage.mjs seeded --slice'
label 'adopt flow: restage precondition'

step has "$RP" 'their drift is `/jira triage`'
step hasnt "$RP" 'their drift is a later report'
label 'resync pointer'

step has "$JA" '## Triage after adoption'
step has "$JA" 'adoption-reviewed.json'
step in_slice "$JA" '## Boundaries' '## ' 'rebinding'
label 'reference'

if [ "${#FAILS[@]}" -eq 0 ]; then
  echo "adoption-triage-contract-test: OK ($N checks)"
  exit 0
fi
echo "adoption-triage-contract-test: FAIL (${#FAILS[@]} of $N)"
exit 1
