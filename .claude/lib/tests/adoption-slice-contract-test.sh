#!/usr/bin/env bash
# Offline contract test of the named-slice adoption texts (#469): `/jira adopt` (Flow J and its
# reference), the adoption source of /update-backlog with its install through backlog-install.mjs,
# the no-write rule of sync and send on adopted issues, and the references that name both scripts.
# One check per label; text checks only; a missing file fails.
#
# Usage: bash .claude/lib/tests/adoption-slice-contract-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"

UB=.claude/commands/update-backlog.md
SK=.claude/skills/jira/SKILL.md
AP=.claude/skills/jira/references/adopt-pattern.md
SY=.claude/skills/jira/references/sync-pattern.md
SP=.claude/skills/jira/references/send-pattern.md
JA=.agents/reference/jira-adoption.md
PO=.agents/reference/plan-owner.md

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
before() {  # before <file> <a> <b> — the first <a> line comes before the first <b> line
  [ -f "$ROOT/$1" ] || return 1
  local la lb
  la=$(grep -nF -- "$2" "$ROOT/$1" | head -1 | cut -d: -f1)
  lb=$(grep -nF -- "$3" "$ROOT/$1" | head -1 | cut -d: -f1)
  [ -n "$la" ] && [ -n "$lb" ] && [ "$la" -lt "$lb" ]
}
RC=0
step() { "$@" || RC=1; }
label() {  # label <text> — closes the group of steps since the previous label
  N=$((N + 1))
  if [ "$RC" -eq 0 ]; then OK=$((OK + 1)); echo "ok — $1"; else FAILS+=("$1"); echo "adoption-slice-contract-test: FAIL — $1"; fi
  RC=0
}

step has "$UB" '### Adoption source — a staging file'
step has "$UB" 'node .claude/lib/jira-adopt.mjs check'
step has "$UB" 'jira-adopt.mjs keys'
step has "$UB" 'jira-adopt.mjs verify'
step has "$UB" 'jira-adopt.mjs build'
step before "$UB" 'jira-adopt.mjs verify' 'jira-adopt.mjs build'
step has "$UB" '--candidate .agents/.pending-update --adoption --write'
step has "$UB" 'nothing to adopt'
label 'update-backlog: adoption source'

step in_slice "$UB" '1. **Interrupted write.**' '2. ' 'node .claude/lib/backlog-install.mjs recover'
step in_slice "$UB" '## Phase 8 — Write' '## Notes' 'node .claude/lib/backlog-install.mjs install'
step in_slice "$UB" '- Then `manifest.json`' '## Phase 7' 'backlog-install.mjs manifest'
step has "$UB" 'backlog-install.mjs discard'
step has "$UB" 'backlog-install.mjs snapshot'
step has "$UB" 'no new R-n for an adopted Task'
step has "$UB" 'architecture changed: close, then the architecture reconcile'
step in_slice "$UB" '1. **Interrupted write.**' '2. ' 'architecture changed: close, then the architecture reconcile'
label 'update-backlog: recovery first, install through the helper'

step in_slice "$UB" '**What this is.**' '**Precondition:**' 'except an adoption run'
step in_slice "$UB" '<HARD-GATE>' '</HARD-GATE>' 'backlog-install.mjs'
step has "$UB" 'Bash(node .claude/lib/jira-adopt.mjs:*)'
step has "$UB" 'Bash(node .claude/lib/backlog-install.mjs:*)'
label 'update-backlog: the one write exception'

step in_slice "$UB" '### Adoption source' '## Drift mode' 'Phase 3'
step in_slice "$UB" '### Adoption source' '## Drift mode' 'no keyless'
label 'update-backlog: Phase 3 and the joint reconcile'

step has "$SK" '## Flow J — Adopt'
step has "$SK" 'Bash(node .claude/lib/jira-adopt.mjs:*)'
step has "$SK" '| `adopt <EPIC-KEY>'
step has "$AP" 'jira_get_project_issue_types'
step has "$AP" 'jira-search-read.mjs jql --project'
step has "$AP" 'node .claude/lib/jira-adopt.mjs stage'
step has "$AP" 'read-only toward Jira'
step hasnt "$AP" 'jira_create_issue'
step hasnt "$AP" 'jira_update_issue'
label 'jira skill: /jira adopt'

step in_slice "$SY" '### Step 7' '### Step 8' "skipped (adopted — no links on the client's issues)"
step in_slice "$SP" '### 10. Post-create operations' '### 11.' 'jira-adopt.mjs bound --json'
step in_slice "$SP" '## `--ops-only`' '## Invariants' 'adopted Epic'
step has "$SP" "skipped (adopted Epic — its description is the client's)"
label 'sync and send: no writes onto adopted issues'

step has "$JA" '## Adopting a named slice'
step has "$JA" 'backlog-install.mjs recover'
step has "$PO" 'jira-adopt.mjs stage'
step has "$PO" 'backlog-install.mjs'
step has "$PO" 'Flows H, H1, H2, I, J refuse'
label 'references'

if [ "${#FAILS[@]}" -eq 0 ]; then
  echo "adoption-slice-contract-test: OK ($N checks)"
  exit 0
fi
echo "adoption-slice-contract-test: FAIL (${#FAILS[@]} of $N)"
exit 1
