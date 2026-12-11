#!/usr/bin/env bash
# Offline contract test of the one-command reviewed backlog (#527): /setup:create-backlog writes the
# cut (stage 1: width check + cut review, a question only on a kept blocker / major), then the
# criteria and the design ties (stage 2, moved from /setup:delivery-plan), then runs /check-backlog's
# steps once as its final review and records it --by /setup:create-backlog; /setup:delivery-plan
# only plans; Stage 1 writes each Task's **Touches:** line and the width check measures the cut (#529).
# Text checks only; slices fail closed. Prints `ok: <label>` per case.
#
# Usage: bash .claude/lib/tests/create-backlog-contract-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"

CR=.claude/commands/setup/create-backlog.md
DP=.claude/commands/setup/delivery-plan.md
CB=.claude/commands/check-backlog.md
EA=.claude/agents/backlog-epic-author.md
EF=.claude/agents/backlog-epic-fixer.md
BA=.claude/agents/backlog-author.md
DR=.claude/skills/backlog/design-review.md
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

for f in "$CR" "$DP" "$CB" "$EA" "$EF" "$BA" "$DR"; do
  [ -f "$ROOT/$f" ]; check $? "file present: $f"
done

H0='### Phase 0: Locate the inputs and guard the output'
H1='### Stage 1 — the cut'
H2='### Stage 2 — the criteria'
HF='### Final review — the one engine'
HP2='### Phase 2: Decide the structure yourself; ask only about an optional requirement'
HP25='### Phase 2.5: Hand the writing to `@backlog-author`'
H7A='### Phase 7a: Width check'
H7B='### Phase 7b: Cut review'
H8='### Phase 8: Report'
H4="### Phase 4: CORE first — the owner's rule, absolutely key"
H45='### Phase 4.5: Quality & upkeep — on every backlog'
H6='### Phase 6: Write `.agents/backlog.md` and the Epic files'
H7='### Phase 7: Gate — `backlog-check.mjs --write`'
P0="$(slice "$ROOT/$CR" "$H0" "$H1")"
P4="$(slice "$ROOT/$CR" "$H4" "$H45")"
P6="$(slice "$ROOT/$CR" "$H6" "$H7")"
P2="$(slice "$ROOT/$CR" "$HP2" "$HP25")"
S7A="$(slice "$ROOT/$CR" "$H7A" "$H7B")"
S7B="$(slice "$ROOT/$CR" "$H7B" "$H2")"
S2="$(slice "$ROOT/$CR" "$H2" "$HF")"
SF="$(slice "$ROOT/$CR" "$HF" "$H8")"
P8="$(slice "$ROOT/$CR" "$H8" '---')"
SET="$(slice "$ROOT/$DR" '## The set' '## The tie')"

a="$(line_of "$CR" "$H1")"; b="$(line_of "$CR" "$H2")"; c="$(line_of "$CR" "$HF")"
[ -n "$a" ] && [ -n "$b" ] && [ -n "$c" ] && [ "$a" -lt "$b" ] && [ "$b" -lt "$c" ]
check $? 'two stages'

in_slice "$P0" 'every author, critic, Codex prompt and nested /update-backlog apply of this run'
check $? 'one PRD path'

{ in_slice "$P2" 'A requirement the PRD leaves optional' && ! in_slice "$P2" 'The CORE boundary' && ! in_slice "$P2" 'Epic decomposition'; }
check $? 'phase 2 asks only about an optional requirement'

{ has "$CR" 'node .claude/lib/delivery-plan.mjs --json' && has "$CR" 'Width: not checked — ' \
  && [ -n "$S7A" ] && ! in_slice "$S7A" '--write'; }
check $? 'width check'

rc=0
for s in 'MODE: structure' 'blocker' 'major' 'at most 8' 'Cut review: not reviewed — '; do in_slice "$S7B" "$s" || rc=1; done
{ [ "$rc" -eq 0 ] && ! in_slice "$S7B" 'K13' && ! in_slice "$S7B" 'codex-bg.sh'; }
check $? 'cut review asks only on blocker or major'

rc=0
for s in '@backlog-epic-author' 'DESIGNS:' 'REGRESSION: on | off' '--next-ids' 'design postcondition' '**Detail:** full'; do has "$CR" "$s" || rc=1; done
check $rc 'stage 2 moved'

rc=0
for s in 'step 1' 'step 2' 'step 2a' 'step 3' 'step 4' 'step 7' 'step 8' 'step 9' 'step 10' '--by /setup:create-backlog' \
  'not a feeding design' 'create-backlog review <date>' 'catalog.mjs --backlog' '@backlog-epic-fixer'; do
  in_slice "$SF" "$s" || rc=1
done
printf '%s' "$SF" | awk '/@backlog-epic-fixer/ { f = 1 } f && /node \.claude\/lib\/backlog-check\.mjs/ { ok = 1; exit } END { exit !ok }' || rc=1
check $rc 'final review references the engine'

{ [ -n "$S2" ] && ! in_slice "$S2" '@start-critic' && ! in_slice "$S2" 'codex-bg.sh' && in_slice "$S2" 'cited — tags only'; }
check $? 'stage 2 runs no critic'

{ in_slice "$SF" 'step 7' && in_slice "$SF" 'once, after the round-1 fixer batches and nested applies' && in_slice "$SF" 'never another critic round'; }
check $? 'one post-fix round'

{ in_slice "$SF" 'Then the Codex re-check, once' && in_slice "$SF" 'spawns no Codex' && in_slice "$SF" 'no longer lowers the verdict'; }
check $? 'codex fixes re-checked once'

{ in_slice "$P8" 'Next step: /setup:delivery-plan' && in_slice "$P8" 'Next step: /check-backlog'; }
check $? 'next step'

rc=0
for s in '**Detail:** structure' 'complete the detail' '.agents/.pending-update/' '**Scope rev:**' "the backlog's **Source PRD:** is"; do
  in_slice "$P0" "$s" || rc=1
done
check $rc 're-run states'

{ has "$CR" 'not reviewed — external' && has "$CB" 'not reviewed — external'; }
check $? 'external locators reported'

{ has "$CR" '.agents/sources' && has "$EA" '.agents/sources' && has "$EA" 'none — ' && has "$EA" 'DESIGNS'; }
check $? 'sources never tied'

rc=0
grep -qxF -- '## 2. Detail the Epics' "$ROOT/$DP" && rc=1
for s in '@backlog-epic-author' '@backlog-epic-fixer' '--record-review' 'codex-bg.sh' '--review-snapshot'; do has "$DP" "$s" && rc=1; done
{ has "$DP" 'run /setup:create-backlog — it tags the criteria' && has "$DP" '--review-gate /setup:delivery-plan' \
  && grep -qxF -- '## 3. Plan' "$ROOT/$DP"; } || rc=1
check $rc 'delivery-plan only plans'

rc=0
for s in '#page=<n>' 'node-id' 'external' 'none — '; do in_slice "$SET" "$s" || rc=1; done
has "$DR" 'not reviewed — external' || rc=1
check $rc 'design-review admits the new locators'

# Shared places and the width of the cut (#529).
{ in_slice "$P6" '**Touches:**' && in_slice "$P6" '## Shared places' && has "$BA" '**Touches:**' \
  && has "$EA" '**Touches:**' && has "$EF" '**Touches:**'; }
check $? 'stage 1 writes Touches'

{ in_slice "$P4" 'per-module registration' && in_slice "$P4" 'only to separate two Tasks'; }
check $? 'core sets up per-module registration'

rc=0
for s in '`width`' 'again' 'resumed' 'incomplete — '; do in_slice "$S7A" "$s" || rc=1; done
{ in_slice "$S7B" '`width`' && in_slice "$S7B" '`/architect` proposal' && in_slice "$SF" '**Touches:**'; } || rc=1
check $rc 'width check measures the cut'

{ in_slice "$P8" 'collision-free of' && in_slice "$P8" 'width.coverage' && in_slice "$P8" 'shared places not recorded' \
  && has "$BA" 'MODE: touches' && in_slice "$P0" "Phase 7a's resume width step"; }
check $? 'report states the width'

# One mode channel; a resumed run reaches the author only through a MODE spawn (#575).
HP3='### Phase 3: What a Task is'
H71='### Phase 7.1: Discovery coverage gate'
P25="$(slice "$ROOT/$CR" "$HP25" "$HP3")"
P7="$(slice "$ROOT/$CR" "$H7" "$H71")"
rc=0
for s in 'a fresh `@backlog-author` spawn for this job alone with `MODE: repair` and `LIMIT: cut fixes`' \
  'never a `SendMessage` to an author this run did not spawn, and never the Phase 2.5 spawn' \
  'then Phase 7.1 again, then 7a again'; do in_slice "$S7B" "$s" || rc=1; done
check $rc 'resumed cut fix goes through MODE: repair'

rc=0
for s in 'runs only on a new build or a confirmed rebuild; a resumed run never spawns it' \
  'never to an author this run did not spawn' 'the main session owns every later Stage 1 fix of the run'; do
  in_slice "$P25" "$s" || rc=1
done
for s in '**Resumed run, before any repair spawn of the run.**' 'A checker error stops the run before any write' \
  '(`/update-backlog`, or a hand edit and then `node .claude/lib/backlog-check.mjs --write`)' 'Next step: /setup:create-backlog' \
  '**Resumed run, every gate run.**' "passed to the cut critic's \`PRIOR\`, never sent to an author" \
  "warning waits for Phase 7a's resume width step" 'or the main session when the spawn failed' \
  "a main-session takeover keeps the repair's \`LIMIT\` and \`PROTECTED\`" \
  'keep them out of every repair message and retry count' \
  "pre-existing placement drift is reported, never sent to an author"; do in_slice "$P7" "$s" || rc=1; done
in_slice "$S7B" 'its errors to whoever applied the fix' || rc=1
has "$CR" "except an \`exception\` gap, which stays the caller's \`/discover\` stop" || rc=1
in_slice "$P25" 'counts as unavailable: its step' || rc=1
has "$CR" "(a resumed run's Phase 7b repair computes \`PROTECTED\` — Phase 7b step 5)" || rc=1
has "$CR" "(one exception: a resumed run's Phase 7b repair before Stage 2 applies accepted cut fixes in place" || rc=1
check $rc 'SendMessage only to an author this run spawned'

P71="$(slice "$ROOT/$CR" "$H71" "$H7A")"
rc=0
for s in 'It repairs no `PROTECTED` Task (the set above:' 'or Stage 2 detail)' \
  'an item the author defers as `needs /update-backlog:`' 'it is never resent (step 1) or asked (step 2)'; do
  in_slice "$P71" "$s" || rc=1
done
has "$BA" "Phase 7.1's later gaps and the Operator's carry answers in a later message are \`REPAIR\` items too:" || rc=1
has "$BA" 'an item you already deferred stays deferred' || rc=1
check $rc 'resumed coverage repair stops on a protected deferral'

rc=0
MROW="$(grep -F '| `MODE` |' "$ROOT/$BA")"
[ "$(printf '%s\n' "$MROW" | grep -c .)" = 1 ] || rc=1
for s in 'absent — the full Stage 1 run' '`touches` — `## MODE: touches`' '`repair` — `## MODE: repair`'; do
  in_slice "$MROW" "$s" || rc=1
done
[ "$(grep -cE '^## `MODE: ' "$ROOT/$BA")" = 2 ] || rc=1
{ grep -qxF '## `MODE: touches`' "$ROOT/$BA" && grep -qxF '## `MODE: repair`' "$ROOT/$BA"; } || rc=1
for s in 'Only a spawn without `MODE` (Phase 2.5) runs this method' 'not spawned: no MODE and no Phase 2.5 inputs' \
  'A later message (`SendMessage`) keeps the mode of your spawn' 'defer the whole item and write none of it' \
  'never write the `**Detail:**` header' 'a warning is never a repair item in repair mode'; do has "$BA" "$s" || rc=1; done
check $rc 'backlog-author states every mode once'

{ ! has "$CR" 'repair only:' && ! has "$BA" 'repair only:'; }
check $? 'no repair only: prefix'

for f in "${FAILS[@]+"${FAILS[@]}"}"; do echo "FAIL [$f]"; done
[ "${#FAILS[@]}" -eq 0 ] || { echo "create-backlog-contract-test: FAIL (${#FAILS[@]} of $N)"; exit 1; }
echo "create-backlog-contract-test: OK ($N checks)"
