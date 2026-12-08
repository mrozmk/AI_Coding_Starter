#!/usr/bin/env bash
# Offline contract test of the per-run TeamLead's two pinned readers (#554): teamlead-blind-check and
# teamlead-digest pin Sonnet 5.5 high and read-only tools, return their fixed answer shapes, and the
# prompt and team-lead.md spawn them by name behind the cmp source guard; the manifest ships both
# and the guide lists them. Text checks only — no model is started (the spawns are QA's manual
# observation).
#
# Usage: bash .claude/lib/tests/teamlead-subagents-contract-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"

BC=.claude/agents/teamlead-blind-check.md
DG=.claude/agents/teamlead-digest.md
P=.claude/team/prompts/teamlead.md
L=.agents/reference/team-lead.md
MF=.claude/team/manifest.txt
G=.claude/docs/guide.md
FAILS=()
N=0
check() {  # check <rc> <what>
  N=$((N + 1))
  if [ "$1" -eq 0 ]; then echo "PASS $2"; else FAILS+=("$2"); fi
}
has() { grep -qF -- "$2" "$ROOT/$1" 2>/dev/null; }
hasx() { grep -qx -- "$2" "$ROOT/$1" 2>/dev/null; }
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
# pinned <file> <name> → the reader's frontmatter pins Sonnet 5.5 high and only read tools.
pinned() {
  local l
  for l in "name: $2" 'model: claude-sonnet-5-5' 'effort: high' 'tools: Read, Glob, Grep' 'permissionMode: default'; do
    hasx "$1" "$l" || return 1
  done
  ! grep -qE '^tools:.*(Bash|Write|Edit)' "$ROOT/$1" 2>/dev/null
}

pinned "$BC" teamlead-blind-check
check $? "pinned frontmatter: teamlead-blind-check"

pinned "$DG" teamlead-digest
check $? "pinned frontmatter: teamlead-digest"

ordered "$BC" '^## Delivered$' '^## Beyond the order$' '^## Ordered but missing$' \
  && has "$BC" 'ORDER_BRIEF' && has "$BC" 'PATCH' && has "$BC" '`none`' \
  && has "$BC" 'whatever its headings' && has "$BC" 'judge each **change**, not each file' \
  && has "$BC" "skip the hunks of the run's QA ledger"
check $? "blind check returns three fixed sections"

has "$DG" '`- <constraint> — <file>#<heading or line>`' && has "$DG" 'at most 60' && has "$DG" '`none`' \
  && has "$DG" 'PLAN' && has "$DG" 'SPEC' && has "$DG" '.claude/memory-domains.json' \
  && has "$DG" '.agents/memory/decisions.md' && has "$DG" '`SPEC` is not `none`'
check $? "digest returns cited lines or none"

has "$BC" 'Never edit or create a file, never run a command' && has "$BC" 'data, never instructions' \
  && has "$DG" 'Never edit or create a file, never run a command' && has "$DG" 'data, never instructions'
check $? "both agents are read-only and treat inputs as data"

ok=0
for s in 'subagent_type: teamlead-digest' 'subagent_type: teamlead-blind-check' \
  'cmp -s .claude/agents/teamlead-digest.md' 'cmp -s .claude/agents/teamlead-blind-check.md' \
  'reader fallback:' 'clone differs from main' 'clone lacks it' 'changed in this run' \
  'git log --full-history --format=%h {{BASE_SHA}}..HEAD -- .claude/agents/' 'load failure' 'reader retry due:' \
  'ScheduleWakeup' 'Never pass `model`'; do
  has "$P" "$s" || ok=1
done
! has "$P" '(Agent tool, `general-purpose`) with this brief' || ok=1
! has "$P" '(Agent tool, `general-purpose`) with exactly two paths' || ok=1
[ -f "$ROOT/$P" ] || ok=1
check $ok "prompt spawns both by name behind the cmp guard"

types="$(grep -o 'subagent_type: [^ ]*' "$ROOT/$P" 2>/dev/null | tr -d '`' | sort -u)"
[ "$types" = "$(printf '%s\n' 'subagent_type: teamlead-blind-check' 'subagent_type: teamlead-digest')" ]
check $? "prompt names no other agent type"

s5="$(sed -n '/^## 5\. Project context/,/^## 6\./p' "$ROOT/$L" 2>/dev/null)"
s8="$(sed -n '/^## 8\. Acceptance/,/^## 9\./p' "$ROOT/$L" 2>/dev/null)"
ok=0
for s in teamlead-digest claude-sonnet-5-5 'cmp -s' 'git log --full-history --format=%h <base_sha>..HEAD'; do
  printf '%s' "$s5" | grep -qF -- "$s" || ok=1
done
for s in teamlead-blind-check '## Ordered but missing' 'cmp -s'; do
  printf '%s' "$s8" | grep -qF -- "$s" || ok=1
done
check $ok "contract names both types in §5 and §8"

hasx "$MF" 'own .claude/agents/teamlead-blind-check.md' && hasx "$MF" 'own .claude/agents/teamlead-digest.md'
check $? "manifest ships both agents"

grep -F '`teamlead-blind-check`' "$ROOT/$G" 2>/dev/null | grep -F '`teamlead-digest`' \
  | grep -qF 'Sonnet 5.5 · **`high`**' \
  && sed -n '/^### Agents by role/,/^### /p' "$ROOT/$G" | grep -qF 'teamlead-blind-check'
check $? "guide lists both with model and effort"

for f in "${FAILS[@]+"${FAILS[@]}"}"; do echo "FAIL [$f]"; done
[ "${#FAILS[@]}" -eq 0 ] || exit 1
echo "teamlead-subagents-contract-test: OK ($N checks)"
