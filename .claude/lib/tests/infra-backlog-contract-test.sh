#!/usr/bin/env bash
# Offline contract test of the infrastructure placement texts (#523): create-backlog.md Phase 3 is
# the one rule home (the owner split, CORE holds only the local setup, the pipeline MUST after
# E0-1); the rubric grades K11 by owner; the author agents, quality-tasks, update-backlog and the
# guide follow it; /setup:regression, /setup:start and /maintain:checks-verification read the
# architecture's environments through arch-environments.mjs. Text checks only; a missing file fails.
#
# Usage: bash .claude/lib/tests/infra-backlog-contract-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"

CR=.claude/commands/setup/create-backlog.md
RB=.claude/skills/backlog/backlog-rubric.md
BA=.claude/agents/backlog-author.md
EA=.claude/agents/backlog-epic-author.md
QT=.claude/skills/backlog/quality-tasks.md
UB=.claude/commands/update-backlog.md
GD=.claude/docs/guide.md
RG=.claude/commands/setup/regression.md
ST=.claude/commands/setup/start.md
CV=.claude/commands/maintain/checks-verification.md

FAILS=()
N=0
check() {  # check <rc> <what>
  N=$((N + 1))
  [ "$1" -eq 0 ] || FAILS+=("$2")
}
has() {  # has <file> <literal> — fails closed on a missing file
  [ -f "$ROOT/$1" ] && grep -qF -- "$2" "$ROOT/$1"
}
hasnt() {  # hasnt <file> <literal> — a missing file fails too
  [ -f "$ROOT/$1" ] && ! grep -qF -- "$2" "$ROOT/$1"
}

for f in "$CR" "$RB" "$BA" "$EA" "$QT" "$UB" "$GD" "$RG" "$ST" "$CV"; do
  [ -f "$ROOT/$f" ]; check $? "missing file $f"
done

# One literal per line: <file variable>|<literal>. The first `|` splits; the literal may hold more.
while IFS= read -r line; do
  [ -n "$line" ] || continue
  var=${line%%|*}; lit=${line#*|}
  has "${!var}" "$lit"; check $? "FAIL: $var: $lit"
done <<'EOF'
CR|repository-side infrastructure is a Task; account-side work is an outside row
CR|| `Owner` `client-ops` |
CR|| `Owner` `shared` |
CR|the `(dev)` part is a Task, the `(client-ops)` part an outside row
CR|CORE holds only the local setup
CR|repository-side infrastructure Tasks belong to `E0 Foundation`
CR|the pipeline Task sits in `E0`, is `MUST` and depends on `E0-1`
CR|never on an invented scaffold
RB|**K11 Owner-driven placement**
RB|never a K3 gap
RB|a repository-side infrastructure deliverable held as an outside row
RB|an infrastructure Task other than the local setup in `CORE`
BA|repository-side infrastructure is a Task
EA|an account-side outcome
QT|in either case the foundation also depends on the staging deploy Task, when the backlog has one
UB|by the architecture's `Owner` cell
RG|node .claude/lib/arch-environments.mjs
RG|asks only the e2e directory, the device names and the facts in `unresolved`
RG|node .claude/lib/arch-environments.mjs check-environments --fragment
RG|the baseline waits for a deployed environment
RG|still missing: environments
ST|node .claude/lib/arch-environments.mjs fill-qa-env
ST|Bash(node .claude/lib/arch-environments.mjs:*)
RG|Bash(node .claude/lib/arch-environments.mjs:*)
CV|Bash(node .claude/lib/arch-environments.mjs:*)
CV|the reader's local block
EOF

# The old rule: none of these may come back.
while IFS= read -r line; do
  [ -n "$line" ] || continue
  var=${line%%|*}; lit=${line#*|}
  hasnt "${!var}" "$lit"; check $? "FAIL: $var: $lit"
done <<'EOF'
CR|E0 holds no CI/CD
CR|| X-1 | DevOps | Deployment pipeline |
CR|CI/CD and deploy pipelines, environments, monitoring / alerting setup
RB|(pipeline, environment, monitoring setup, test plan / QA run, design) → move it
GD|pipelines, environments, monitoring setup, test plans and designs go to
RG|test `default_env` — every other policy key
EOF

if [ "${#FAILS[@]}" -eq 0 ]; then
  echo "infra-backlog-contract-test: OK ($N checks)"
  exit 0
fi
printf '%s\n' "${FAILS[@]}"
echo "infra-backlog-contract-test: FAIL (${#FAILS[@]} of $N)"
exit 1
