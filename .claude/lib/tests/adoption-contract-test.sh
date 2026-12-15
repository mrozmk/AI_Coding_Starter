#!/usr/bin/env bash
# Offline contract test of the adopted-Jira-row texts (#468): the reference
# `.agents/reference/jira-adoption.md` and every command, agent and skill that resolves or writes an
# adopted Task's client-owned fields — the source step, the failure contract, the revision stamp,
# the write refusals. One check per label; text checks only; a missing file fails.
#
# Usage: bash .claude/lib/tests/adoption-contract-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"

JA=.agents/reference/jira-adoption.md
BS=.claude/commands/brainstorm.md
BA=.claude/commands/brainstorm-ba.md
QC=.claude/commands/quick-change.md
QV=.claude/commands/qa-verify.md
CR=.claude/commands/setup/create-backlog.md
EA=.claude/agents/backlog-epic-author.md
EF=.claude/agents/backlog-epic-fixer.md
UB=.claude/commands/update-backlog.md
CB=.claude/commands/check-backlog.md
RB=.claude/skills/backlog/backlog-rubric.md
SK=.claude/skills/jira/SKILL.md
SP=.claude/skills/jira/references/send-pattern.md
RS=.claude/skills/jira/references/resync-pattern.md

INVALID='adoption.md is invalid —'
CLIENT_SRC='— client-owned (.agents/backlog/adoption.md)'
TOOL='Bash(node .claude/lib/jira-criteria.mjs:*)'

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
  if [ "$RC" -eq 0 ]; then OK=$((OK + 1)); echo "ok — $1"; else FAILS+=("$1"); echo "adoption-contract-test: FAIL — $1"; fi
  RC=0
}

step has "$JA" '## Ownership'
step has "$JA" '**Order author:**'
step has "$JA" 'criteria sha'
step has "$JA" "$INVALID"
step has "$JA" '`local` or `legacy`'
label 'jira-adoption reference: format and failure contract'

step has "$BS" 'jira-criteria.mjs --issue'
step has "$BS" '--description-only'
step has "$BS" "$INVALID"
step has "$BS" "$CLIENT_SRC"
step has "$BS" '— local-owned (adopted'
step has "$BS" "$TOOL"
step has "$BS" 'comment_limit=50'
label 'brainstorm: adoption source step and citation'

step in_slice "$BA" '`node .claude/lib/backlog-check.mjs --next-ids <Task ids>`' '`node .claude/lib/backlog-check.mjs --impact <ids>`' 'Read `adoption.problems` before `current`'
step in_slice "$BA" '`node .claude/lib/backlog-check.mjs --next-ids <Task ids>`' '`node .claude/lib/backlog-check.mjs --impact <ids>`' "$INVALID"
step in_slice "$BA" '`node .claude/lib/backlog-check.mjs --next-ids <Task ids>`' '`node .claude/lib/backlog-check.mjs --impact <ids>`' 'A keyless'
step has "$JA" '| `/brainstorm-ba` Step 1 |'
label 'brainstorm-ba: invalid record stops a keyed Task at --next-ids'

step before "$QC" '**Adopted Task — source step.**' 'has no acceptance criteria yet'
step has "$QC" "$CLIENT_SRC"
step has "$QC" "$TOOL"
label 'quick-change: adoption source step before the no-criteria stop'

step has "$QV" 'jira-criteria.mjs --issue'
step has "$QV" 'criteria changed since design:'
step has "$QV" '^[A-Z][A-Z0-9_]*-\d+$'
step has "$QV" '(adopted <KEY>, local-owned)'
step in_slice "$QV" '6. Present as a Task id' '7. **No argument' "$INVALID"
step hasnt "$QV" '^[A-Z]+-\d+$'
label 'qa-verify: adopted criteria, revision stamp and key grammar'

step in_slice "$CR" '#### S2.1 What to detail' '#### S2.2 Authors' 'client-owned'
step in_slice "$CR" '**The creation routing**' '- A tag-only finding' 'client-owned'
step has "$CR" 'counting only Tasks not adopted with criteria `client`'
label 'create-backlog: client-owned fields skipped'

step has "$EA" 'client-owned'
step has "$EF" 'client-owned'
step has "$EF" 'Goal / In scope / Out of scope'
label 'epic author and fixer: client-owned fields skipped'

step has "$UB" 'is client-owned (adoption.md,'
step in_slice "$UB" '## Phase 2 — Load' '## Phase 3 — Intents' '.agents/backlog/adoption.md'
step in_slice "$UB" '- Then `manifest.json`' '## Phase 7' '.agents/backlog/adoption.md'
step has "$UB" 'the adoption agreement changed during the run'
step has "$UB" 're-run `/update-backlog` against the new agreement'
step has "$UB" 'carry client-owned fields; resolve by hand'
label 'update-backlog: ownership refusal and adoption digest'

step has "$CB" 'criteria: client-owned ('
step has "$CB" 'not graded locally'
step has "$RB" 'client-owned'
label 'check-backlog: client-owned view line'

step has "$SK" '**Order author:**'
step has "$SK" 'never derived from Jira'
step has "$SK" 'an adopted row binds an existing key'
step in_slice "$SK" '## Flow B — Update' '## Flow C' "$INVALID"
label 'jira skill: order author amendment and Flow B refusal'

step has "$SP" "$INVALID"
step has "$SP" 'client-owned'
step has "$RS" "$INVALID"
step has "$RS" 'client-owned'
step before "$RS" "$INVALID" 'set `ops.ac_repair: pending` in the'
step in_slice "$SP" '## `--ops-only`' '## Invariants' "$INVALID"
step in_slice "$SP" '### 3. Recover' '### 4. Preprocess' "$INVALID"
step in_slice "$SP" '### 1. Validate locally' '### 2. Checker' "$INVALID"
step before "$SP" "$INVALID" '**AC vs the resolver**'
label 'send and resync: client-owned operations refused'

if [ "${#FAILS[@]}" -eq 0 ]; then
  echo "adoption-contract-test: OK ($N checks)"
  exit 0
fi
echo "adoption-contract-test: FAIL (${#FAILS[@]} of $N)"
exit 1
