#!/usr/bin/env bash
# Offline contract test of the two-scope backlog texts (#525): Scope is CORE or MUST — COULD is
# retired and /update-backlog migrates it (one question per Epic, the migrator on the candidate);
# no Epic appetite or cut-first line; the tracker gets the full Task (Summary, Goal, scope lines,
# Decisions, Mockups) and refuses an incomplete one. The spec's own `## Appetite & Cut Lines`
# (brainstorm / plan-feature) stays. Text checks only; a missing file fails.
#
# Usage: bash .claude/lib/tests/backlog-scopes-contract-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"

CR=.claude/commands/setup/create-backlog.md
DP=.claude/commands/setup/delivery-plan.md
UB=.claude/commands/update-backlog.md
BS=.claude/commands/brainstorm.md
RC=.claude/commands/recon.md
GS=.claude/commands/github-sync.md
RB=.claude/skills/backlog/backlog-rubric.md
QT=.claude/skills/backlog/quality-tasks.md
EA=.claude/agents/backlog-epic-author.md
DA=.claude/agents/delivery-analyst.md
DT=.claude/skills/jira/references/description-templates.md
DR=.claude/skills/jira/references/draft-pattern.md
SP=.claude/skills/jira/references/send-pattern.md
GD=.claude/docs/guide.md
PF=.claude/commands/plan-feature.md

FAILS=()
N=0
check() {  # check <rc> <what>
  N=$((N + 1))
  [ "$1" -eq 0 ] || FAILS+=("$2")
}
has() {  # has <file> <literal> — fails closed on a missing file
  [ -f "$ROOT/$1" ] && grep -qF -- "$2" "$ROOT/$1"
}
hasnt() {  # hasnt <file> <literal> — case-sensitive, so prose "could" stays; a missing file fails too
  [ -f "$ROOT/$1" ] && ! grep -qF -- "$2" "$ROOT/$1"
}

for f in "$CR" "$DP" "$UB" "$BS" "$RC" "$GS" "$RB" "$QT" "$EA" "$DA" "$DT" "$DR" "$SP" "$GD" "$PF"; do
  [ -f "$ROOT/$f" ]; check $? "missing file $f"
done

# One literal per line: <file variable>|<literal>. The first `|` splits; the literal may hold more.
while IFS= read -r line; do
  [ -n "$line" ] || continue
  var=${line%%|*}; lit=${line#*|}
  has "${!var}" "$lit"; check $? "FAIL: $var: $lit"
done <<'EOF'
CR|Scope `CORE|MUST`
UB|COULD retirement
UB|one question per Epic
UB|backlog-migrate.mjs --candidate .agents/.pending-update
UB|`Scope` (`CORE` / `MUST`)
BS|`CORE`, then `MUST`
RB|**K7 Epic is an outcome** | `Outcome`, `Key assumption`
DR|`## Goal`, `## Scope`, `## Decisions`, `## Mockups`
DR|its `publicMockups` from `node .claude/lib/backlog-check.mjs --next-ids <row>`
SP|the Task's `publicMockups`
SP|re-draft (`/jira draft E<n>`) first
GS|Summary · Goal · In scope · Out of scope
BS|## Appetite & Cut Lines
PF|Appetite & Cut Lines
DP|`COULD is retired`
UB|team-tracker.sh item-status
UB|without its `**Summary:**` line
SP|creates an issue
EOF

# The retired scope and the Epic appetite: none of these may come back.
while IFS= read -r line; do
  [ -n "$line" ] || continue
  var=${line%%|*}; lit=${line#*|}
  hasnt "${!var}" "$lit"; check $? "FAIL: $var: $lit"
done <<'EOF'
CR|COULD
CR|cut first
DP|COULD tail
BS|then `COULD`
RC|then `COULD`
RB|COULD
RB|appetite, cut-first
QT|appetite:
EA|COULD
DA|COULD
GD|COULD
GS|appetite / cut
DT|## Appetite
UB|/ `COULD`
EOF

if [ "${#FAILS[@]}" -eq 0 ]; then
  echo "backlog-scopes-contract-test: OK ($N checks)"
  exit 0
fi
printf '%s\n' "${FAILS[@]}"
echo "backlog-scopes-contract-test: FAIL (${#FAILS[@]} of $N)"
exit 1
