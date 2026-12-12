#!/usr/bin/env bash
# Offline contract test of the backlog review gate in the command and skill texts: create-backlog
# ends with a `Next step: /check-backlog` line, update-backlog starts its review itself after a
# structural write, and both ask nothing; the consumers (/setup:delivery-plan,
# /jira sync, /jira send incl. --ops-only, /github-sync) run `backlog-check.mjs --review-gate` and
# pass --unchecked through; /check-backlog step 10 replaces its line whole and records nothing after
# a failed critic; both writers (/check-backlog, /setup:create-backlog's final review) record through
# `--record-review`; /setup:delivery-plan records nothing; a partial review is refused; a scoped
# review keeps no baseline over a non-empty design set once a Task of the baseline changed.
# Text checks only; slices fail closed. Prints `ok: <label>` per passing case.
#
# Usage: bash .claude/lib/tests/backlog-review-gate-contract-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"

CR=.claude/commands/setup/create-backlog.md
UB=.claude/commands/update-backlog.md
CB=.claude/commands/check-backlog.md
DP=.claude/commands/setup/delivery-plan.md
GS=.claude/commands/github-sync.md
SK=.claude/skills/jira/SKILL.md
SP=.claude/skills/jira/references/sync-pattern.md
SE=.claude/skills/jira/references/send-pattern.md
BA=.claude/commands/brainstorm-ba.md
BC=.claude/lib/backlog-check.mjs
FAILS=()
N=0
check() {  # check <rc> <label>
  N=$((N + 1))
  if [ "$1" -eq 0 ]; then echo "ok: $2"; else FAILS+=("$2"); fi
}
has() { grep -qF -- "$2" "$ROOT/$1"; }
# slice <file> <start line> <end line> — the lines strictly between two whole-line headings; empty
# when either is missing or the end does not follow the start (never a widened slice).
slice() {
  awk -v s="$2" -v e="$3" '!a && $0 == s { a = 1; next }
    a && $0 == e { f = 1; exit }
    a { b = b $0 "\n" }
    END { if (f) printf "%s", b }' "$1"
}
in_slice() { printf '%s' "$1" | grep -qF -- "$2"; }
first_line() { printf '%s' "$1" | grep -nF -- "$2" | head -1 | cut -d: -f1; }

for f in "$CR" "$UB" "$CB" "$DP" "$GS" "$SK" "$SP" "$SE" "$BA" "$BC"; do
  [ -f "$ROOT/$f" ]; check $? "file present: $f"
done

{ has "$CR" 'Next step: /check-backlog' && ! has "$CR" '**run it now** (Recommended)'; }
check $? 'create-backlog ends with the next-step line and asks nothing'

{ has "$UB" 'instead of printing `Next step:`' && has "$UB" '/check-backlog --since D-k'; }
check $? 'update-backlog starts its review after a structural write'

{ has "$UB" '`--since` selects only outside rows linked to its Tasks' && has "$UB" 'the earliest `D-n` this run wrote or amended'; }
check $? 'update-backlog names the outside-row rule'

has "$UB" 'Leave the line out when this run is `/check-backlog`'"'"'s own apply'
check $? 'update-backlog leaves the line out inside check-backlog'"'"'s apply'

has "$DP" '--review-gate /setup:delivery-plan'
check $? 'delivery-plan runs the review gate'

has "$GS" '--apply --yes [--unchecked]'
check $? 'github-sync passes --unchecked through'

SH=$(slice "$ROOT/$SK" '## Flow H — Sync (backlog → Jira) = H1 draft + H2 send' '## Flow H2 — Send (draft files → Jira)')
GATE_AT=$(first_line "$SH" '--review-gate "/jira sync"')
H1_AT=$(first_line "$SH" 'runs Flow H1')
{ has "$SP" '--review-gate "/jira sync"' && has "$SP" 'does not run the gate again' \
  && [ -n "$SH" ] && [ -n "$GATE_AT" ] && [ -n "$H1_AT" ] && [ "$GATE_AT" -lt "$H1_AT" ]; }
check $? 'jira sync gates once before H1'

{ has "$SE" '--review-gate "/jira send"' && has "$SE" '`--ops-only` runs the same gate'; }
check $? 'jira send gates, --ops-only included'

has "$SE" 'a skip field the review gate recorded stays'
check $? 'jira decline keeps the skip field'

has "$CB" 'the new line replaces the old one whole'
check $? 'check-backlog step 10 replaces the line whole'

{ has "$CB" 'Last check: not recorded — critic not reviewed' && has "$CB" "step 7's post-fix call failed" \
  && has "$CB" 'Last check: not recorded — write pending recovery' && has "$CB" 'the previous review state still governs'; }
check $? 'check-backlog records no line after a failed critic'

{ has "$BA" '`/update-backlog <spec>` → its self-started review → `/github-sync`' \
  && has "$BA" '`/update-backlog <spec>` → its self-started review → `/jira draft`'; }
check $? 'brainstorm-ba routes publication through the review'

has "$BC" "'review-gate'"
check $? 'the gate helper exists'

HG=$(slice "$ROOT/$DP" '<HARD-GATE>' '</HARD-GATE>')
{ [ -n "$HG" ] && in_slice "$HG" 'the skip field step 0.3 writes under --unchecked' && ! in_slice "$HG" 'review-baseline.json'; }
check $? "delivery-plan's hard gate names the skip write and no baseline"

has "$SE" "the review gate's skip field stays"
check $? 'jira recovery decline keeps the skip field'

CB2=$(slice "$ROOT/$CB" '## 2. Current view' '## 2a. Design set')
CB10=$(slice "$ROOT/$CB" '## 10. Record' '## Notes')
{ [ -n "$CB2" ] && in_slice "$CB2" '--review-snapshot' && [ -n "$CB10" ] && in_slice "$CB10" '--record-review' \
  && in_slice "$CB10" '--by /check-backlog' && has "$CB" 'review-baseline.json'; }
check $? 'check-backlog records the review baseline through the recorder'
{ [ -n "$CB10" ] && in_slice "$CB10" 'over a non-empty design set — in which no Task of the baseline changed or went away'; }
check $? 'a scoped review maintains no baseline over a non-empty design set once a held Task changed'

DP0=$(slice "$ROOT/$DP" '## 0. Preconditions' '## 1. Machines and teams')
CRF=$(slice "$ROOT/$CR" '### Final review — the one engine' '### Phase 8: Report')
{ [ -n "$CRF" ] && in_slice "$CRF" '--review-snapshot' && in_slice "$CRF" '--record-review' \
  && in_slice "$CRF" '--by /setup:create-backlog' && ! has "$DP" '--review-snapshot' && ! has "$DP" '--record-review' \
  && ! has "$DP" 'say so in one line and continue — no question'; }
check $? 'create-backlog records through the recorder; delivery-plan records nothing'

{ has "$CB" 'maintained the baseline leaves it fresh' && [ -n "$DP0" ] && in_slice "$DP0" 'maintained an existing baseline leaves it fresh' \
  && has "$CB" 'the step 2 snapshot stays'; }
check $? 'a maintained baseline stays fresh and the snapshot is taken once'

{ has "$BC" 'export function recordReview' && has "$BC" "REVIEW_BASELINE = '.agents/backlog/review-baseline.json'"; }
check $? 'the checker owns the review baseline'

for f in "${FAILS[@]+"${FAILS[@]}"}"; do echo "FAIL [$f]"; done
[ "${#FAILS[@]}" -eq 0 ] || exit 1
echo "backlog-review-gate-contract-test: OK ($N checks)"
