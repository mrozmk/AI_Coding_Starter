#!/usr/bin/env bash
# Offline contract test of the design step (K13) of /check-backlog in the command, rubric, method,
# agent and /update-backlog texts: the design set comes from `backlog-check.mjs --mockups`, an empty
# set skips the step with one line, the structural calls name K1–K12, the K13 call carries MOCKUPS
# and its method, the dedup key, the Codex IMAGES handoff, the tie question, the `link` intent and
# the `design:` field of both **Last check:** writers. Also runs the checker on the
# check-backlog-design fixture. Text checks only; slices fail closed. Prints `ok: <label>` per case.
#
# Usage: bash .claude/lib/tests/check-backlog-design-contract-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"

CB=.claude/commands/check-backlog.md
UB=.claude/commands/update-backlog.md
DP=.claude/commands/setup/delivery-plan.md
RB=.claude/skills/backlog/backlog-rubric.md
DR=.claude/skills/backlog/design-review.md
SC=.claude/agents/start-critic.md
BC=.claude/lib/backlog-check.mjs
FX=.claude/lib/tests/fixtures/check-backlog-design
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

for f in "$CB" "$UB" "$DP" "$RB" "$DR" "$SC" "$BC" "$FX/EXPECTED.md"; do
  [ -f "$ROOT/$f" ]; check $? "file present: $f"
done

S2A="$(slice "$ROOT/$CB" '## 2a. Design set' '## 3. Critic')"
S3="$(slice "$ROOT/$CB" '## 3. Critic' '## 4. Judge')"
S5="$(slice "$ROOT/$CB" '## 5. Grill' '## 5a. Upkeep due')"
S7="$(slice "$ROOT/$CB" '## 7. Post-fix review' '## 8. Cross-model review (Codex) — once')"
S8="$(slice "$ROOT/$CB" '## 8. Cross-model review (Codex) — once' '## 9. Report')"
S10="$(slice "$ROOT/$CB" '## 10. Record' '---')"
D28="$(slice "$ROOT/$DP" '### 2.8 Close' '## 3. Plan')"

{ in_slice "$S2A" 'Design: skipped — no mockups' && in_slice "$S2A" 'node .claude/lib/backlog-check.mjs --mockups'; }
check $? 'design step skipped with one line when there are no mockups'

{ in_slice "$S3" 'RULES: K1–K12' && in_slice "$S7" 'RULES: K1–K12' \
  && ! in_slice "$S3" 'one call, all rules' && ! in_slice "$S7" 'one call, all rules'; }
check $? 'structural calls name K1–K12'

{ in_slice "$S3" 'RULES: K13' && in_slice "$S3" 'MOCKUPS:' && in_slice "$S3" '.claude/skills/backlog/design-review.md'; }
check $? 'K13 call carries MOCKUPS and the method'

has "$CB" '(`K13`, `where`, the kind label)'
check $? 'K13 dedup key'

in_slice "$S10" 'design: ran (<n> mockups) | skipped — no mockups · backlog sha256:'
check $? 'Last check line carries the design field'

{ in_slice "$S8" 'IMAGES=' && in_slice "$S8" 'unreviewed by Codex'; }
check $? 'Codex gets the mockups through IMAGES'

{ in_slice "$S5" 'tie to <Task id>' && in_slice "$S5" 'outside the cap of 8'; }
check $? 'tie proposals asked in one call outside the cap'

{ has "$RB" '| **K13 Mockups against requirements**' && has "$RB" 'K13 is swept only when the spawn carries a non-empty `MOCKUPS`'; }
check $? 'rubric K13 row and activation'

{ grep -qxF -- 'RULES:    K1,K2,K5,K7,K9,K11,K12   (K12 only when .claude/regression.json exists)' "$ROOT/$DP" \
  && ! grep -qE -- '^[[:space:]]*RULES:.*K13' "$ROOT/$DP"; }
check $? 'delivery-plan never sweeps K13'

{ in_slice "$D28" 'node .claude/lib/backlog-check.mjs --mockups' && in_slice "$D28" 'design: skipped — no mockups · backlog sha256:' \
  && in_slice "$D28" 'the design step (K13) — run /check-backlog'; }
check $? 'delivery-plan records the design field'

{ in_slice "$S3" 'current view of every live Task' && in_slice "$S3" 'every approved spec named in the Ref cell of a live Task'; }
check $? 'K13 gets a whole-backlog coverage view'

{ in_slice "$S7" 'the same --dir as step 2a' && in_slice "$S7" 'empty refreshed set → no K13 call'; }
check $? 'round 2 keeps the dir and checks the set'

{ in_slice "$S8" '$SCRATCH/check-backlog-images.txt' && in_slice "$S8" 'never pasted into the command line'; }
check $? 'Codex paths travel as data'

{ has "$SC" '| `MOCKUPS` |' && grep -F -- 'Read only what the spawn prompt names' "$ROOT/$SC" | grep -qF -- 'MOCKUPS'; }
check $? 'start-critic takes MOCKUPS'

rc=0
for s in 'requirement with no screen:' 'screen with no requirement:' 'contradiction:' 'missing state:' 'untied mockup:' 'empty, error, loading, no permission'; do
  has "$DR" "$s" || rc=1
done
check $rc 'design-review method names the four kinds and the states'

{ has "$UB" '| `link` |' && has "$UB" 'only register wording and/or `**Mockups:**` lines changed' && has "$UB" '`retag` and `link`'; }
check $? 'update-backlog link intent and editorial rule'

in_slice "$S3" 'unreadable mockup: … is an incomplete review'
check $? 'unreadable mockup is an incomplete review'

has "$CB" "the backlog header's **Source PRD:**"
check $? "K13 reads the backlog's own PRD"

{ has "$UB" '--mockups --candidate .agents/.pending-update' && has "$UB" 'Mockups — update or confirm' \
  && has "$UB" 'Mockups to update or confirm:' && has "$UB" '.agents/.pending-update/mockups.json'; }
check $? 'update-backlog lists mockups from --mockups --candidate'

OUT="$(node "$ROOT/$BC" --root "$ROOT/$FX" --mockups 2>&1)"
{ node "$ROOT/$BC" --root "$ROOT/$FX" >/dev/null 2>&1 \
  && in_slice "$OUT" '"path":".agents/specs/design/Ready/reading/Book.html","tasks":["E1-2"]' && in_slice "$OUT" '"rejected":[]'; }
check $? 'fixture passes the checker and lists its mockups'

for f in "${FAILS[@]+"${FAILS[@]}"}"; do echo "FAIL [$f]"; done
[ "${#FAILS[@]}" -eq 0 ] || exit 1
echo "check-backlog-design-contract-test: OK ($N checks)"
