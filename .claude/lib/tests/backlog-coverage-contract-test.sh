#!/usr/bin/env bash
# Offline contract test of the discovery coverage gate (#528) in the command and agent texts:
# /setup:create-backlog refuses at Phase 7.1, the criterion gate and the check before the record;
# /check-backlog runs backlog-coverage.mjs report-only; the authors write and keep the id cites.
# Text checks only; slices fail closed. Prints `ok: <label>` per case.
#
# Usage: bash .claude/lib/tests/backlog-coverage-contract-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"

CR=.claude/commands/setup/create-backlog.md
CB=.claude/commands/check-backlog.md
RU=.claude/skills/backlog/backlog-rubric.md
BA=.claude/agents/backlog-author.md
EA=.claude/agents/backlog-epic-author.md
EF=.claude/agents/backlog-epic-fixer.md
FAILS=()
N=0
check() {  # check <rc> <label>
  N=$((N + 1))
  if [ "$1" -eq 0 ]; then echo "ok: $2"; else FAILS+=("$2"); fi
}
has() { grep -qsF -- "$2" "$ROOT/$1"; }
# slice <file> <start line> <end line> — the lines strictly between two whole-line headings; empty
# when either is missing or the end does not follow the start (never a widened slice).
slice() {
  awk -v s="$2" -v e="$3" '!a && $0 == s { a = 1; next }
    a && $0 == e { f = 1; exit }
    a { b = b $0 "\n" }
    END { if (f) printf "%s", b }' "$1"
}
in_slice() { printf '%s' "$1" | grep -qF -- "$2"; }
line_of() { grep -nxF -- "$2" "$ROOT/$1" | head -1 | cut -d: -f1; }

for f in "$CR" "$CB" "$RU" "$BA" "$EA" "$EF" .claude/lib/backlog-coverage.mjs; do
  [ -f "$ROOT/$f" ]; check $? "file present: $f"
done

# --- the literals the plan pins -------------------------------------------------------------------
while IFS= read -r lit; do
  [ -n "$lit" ] || continue
  has "$CR" "$lit"; check $? "create-backlog: $lit"
done <<'EOF'
### Phase 7.1: Discovery coverage gate
Any gap still open stops the run before Phase 7a
A resumed run runs Phase 7.1 before S2.1
node .claude/lib/backlog-coverage.mjs --cut --json
advance only on exit 0 with parseable JSON
Phase 7a always measures the cut after Phase 7.1's last repair
with `MODE: repair` and `LIMIT: non-structural`: change only the rows and lines the gaps name
`**Out of scope:**` or `**Mockups:**` line, or any criterion, withdrawn included
go to the repair's owner — the id of its spawn
on a resumed run a structural repair goes to /update-backlog
a resumed run whose Stage 2 never started runs Phase 7a and 7b after Phase 7.1
on any stop at the criterion gate write **Detail:** structure
missing: ["cite"]
the header stays structure and the run stops before the final review
before step 10, the discovery coverage gate once more on the written tree
the main session writes the exclusion line from the Operator's answer
EOF

while IFS= read -r lit; do
  [ -n "$lit" ] || continue
  has "$CB" "$lit"; check $? "check-backlog: $lit"
done <<'EOF'
node .claude/lib/backlog-coverage.mjs --json
it never stops the run, asks nothing, applies nothing and does not change step 10's record
a finding that only restates a known coverage gap is dropped (reason: known coverage gap)
rerun backlog-coverage.mjs whenever the current view is regenerated
EOF

has "$RU" 'What `backlog-coverage.mjs` reports'; check $? 'rubric: What `backlog-coverage.mjs` reports'
has "$RU" 'is a trace, not a bracket label'; check $? 'rubric: is a trace, not a bracket label'
has "$BA" 'it never writes an exclusion line'; check $? 'backlog-author: it never writes an exclusion line'
has "$BA" 'in repair mode it keeps every Epic block, criterion, id and protected row'; check $? 'backlog-author: in repair mode it keeps every Epic block, criterion, id and protected row'
! has "$CR" 'repair only:' && ! has "$BA" 'repair only:'; check $? 'no repair only: prefix in the command or the agent'
has "$EA" '(R-5, BR-4)'; check $? 'backlog-epic-author: (R-5, BR-4)'
has "$EF" 'a criterion it withdraws and re-adds keeps its id cites'; check $? 'backlog-epic-fixer: a criterion it withdraws and re-adds keeps its id cites'

# --- order: Phase 7 < Phase 7.1 < Phase 7a ---------------------------------------------------------
L7=$(line_of "$CR" '### Phase 7: Gate — `backlog-check.mjs --write`')
L71=$(line_of "$CR" '### Phase 7.1: Discovery coverage gate')
L7A=$(line_of "$CR" '### Phase 7a: Width check')
[ -n "$L7" ] && [ -n "$L71" ] && [ -n "$L7A" ] && [ "$L7" -lt "$L71" ] && [ "$L71" -lt "$L7A" ]
check $? 'create-backlog: Phase 7 < Phase 7.1 < Phase 7a'

# --- one order for a resumed structure run: Phase 7 gate, Phase 7.1, resume width step, S2.1 --------
ORDER='the Phase 7 gate, then Phase 7.1'
has "$CR" "$ORDER (its \`MODE: repair\` repair), then Phase 7a's resume width step on the repaired cut, then S2.1"
check $? 'create-backlog: Phase 0 item 3 gives the resumed order'
has "$CR" "On a resumed \`**Detail:** structure\` run the order is $ORDER, then Phase 7a's resume width step, then S2.1."
check $? 'create-backlog: Phase 7.1 order paragraph gives the resumed order'
has "$CR" "($ORDER, then the resume width step, then S2.1)"
check $? 'create-backlog: Stage 2 opening gives the resumed order'
has "$CR" "it runs after the Phase 7 gate and before Phase 7a's resume width step, which measures the repaired cut"
check $? 'create-backlog: Phase 7.1 Resume paragraph gives the resumed order'
has "$CR" "runs this **resume width step** after Phase 7.1's last repair and before S2.1"
check $? 'create-backlog: Phase 7a resume width step follows Phase 7.1'
has "$CR" 'then Phase 7.1 again, then 7a again'
check $? 'create-backlog: Phase 7b step 5 reruns Phase 7.1 before 7a'
! has "$CR" 'never spawned it' && ! has "$CR" 'starts here — after Phase 7.1.' \
  && ! has "$CR" 'then any re-measurement 7a asks for'
check $? 'create-backlog: no second resumed order'

# --- check-backlog step 1 is report-only --------------------------------------------------------------
S1=$(slice "$ROOT/$CB" '## 1. Mechanical gate' '## 2. Current view')
[ -n "$S1" ] && in_slice "$S1" 'backlog-coverage.mjs' && in_slice "$S1" 'report-only'
check $? 'check-backlog step 1 runs backlog-coverage.mjs report-only'

# --- Phase 0 is not widened (no retroactive refusal) -------------------------------------------------
P0=$(slice "$ROOT/$CR" '### Phase 0: Locate the inputs and guard the output' '### Stage 1 — the cut')
[ -n "$P0" ] && ! in_slice "$P0" 'backlog-coverage'
check $? 'create-backlog: Phase 0 does not run backlog-coverage'

# --- the suite lists both steps once ----------------------------------------------------------------
STEPS=$(env -u TEAM_SUITE_ONLY bash "$ROOT/.claude/lib/tests/team-suite.sh" --list-steps 2>/dev/null)
[ "$(printf '%s\n' "$STEPS" | grep -cx 'backlog-coverage-test')" = 1 ]; check $? 'team-suite lists backlog-coverage-test once'
[ "$(printf '%s\n' "$STEPS" | grep -cx 'backlog-coverage-contract-test')" = 1 ]; check $? 'team-suite lists backlog-coverage-contract-test once'

if [ ${#FAILS[@]} -gt 0 ]; then
  printf 'FAIL: %s\n' "${FAILS[@]}"
  echo "backlog-coverage-contract-test: FAIL (${#FAILS[@]} of $N)"
  exit 1
fi
echo "backlog-coverage-contract-test: OK ($N checks)"
