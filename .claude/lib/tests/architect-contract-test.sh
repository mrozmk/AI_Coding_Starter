#!/usr/bin/env bash
# Offline contract test of /architect (.claude/commands/architect.md) and its method files: Phase 0
# needs R-n only and reads the handoff notes, no appetite anywhere, Phase 1b (qualities) and Phase 3b
# (environments) sit where the run needs them, the stack phase decides hosting, both critic prompts
# name the PRD contract and sweep A1–A11, the template carries ## Qualities, the rubric carries A10
# and A11, the PRD digest leaves §6/§9/§10 alone. Text checks and runs of the extracted
# `# architect:publish` block on scratch copies; prints `ok: <label>` per case.
#
# Usage: bash .claude/lib/tests/architect-contract-test.sh [root]   (default: this checkout)
set -u
ROOT="$(cd "${1:-$(dirname "$0")/../../..}" && pwd)" || exit 2

AR=.claude/commands/architect.md
AT=.claude/skills/architect/architecture-template.md
RB=.claude/skills/architect/architecture-rubric.md
SR=.claude/skills/architect/stack-research.md
DD=.claude/skills/architect/decision-dimensions.md
SD=.claude/skills/architect/subdomains.md
CT=.claude/skills/discover/prd-contract.md
NX=.claude/lib/tests/fixtures/prd-contract/new
FAILS=()
NC=0
check() {  # check <rc> <label>
  NC=$((NC + 1))
  if [ "$1" -eq 0 ]; then echo "ok: $2"; else FAILS+=("$2"); fi
}
has() { [ -f "$ROOT/$1" ] && grep -qF -- "$2" "$ROOT/$1"; }
fail_if_has() { [ -f "$ROOT/$1" ] && ! grep -qF -- "$2" "$ROOT/$1"; }
# section <file> <heading line> — architect.md: the lines after that exact line up to the next phase
# heading (`## Phase `, `## Notes`, `## What this`), so the fenced `## YYYY-MM-DD` line in Phase 9
# never ends a slice; empty when the heading is missing.
section() {
  awk -v s="$2" 'a && /^## (Phase |Notes|What this)/ { exit } a { print } !a && $0 == s { a = 1 }' "$ROOT/$1" 2>/dev/null
}
# slice_to_next <file> <heading> — the lines after a whole-line heading up to the next `## ` line.
slice_to_next() {
  awk -v s="$2" 'a && /^## / { exit } a { print } !a && $0 == s { a = 1 }' "$ROOT/$1" 2>/dev/null
}
# rule_slice <A-id> — the rubric rule from its `### A<n> ` heading up to the next `## ` / `### ` line.
rule_slice() {
  awk -v h="### $1 " 'a && /^##/ { exit } a { print } !a && index($0, h) == 1 { a = 1; print }' "$ROOT/$RB" 2>/dev/null
}
in_slice() { printf '%s' "$1" | grep -qF -- "$2"; }
line_of() { grep -nxF -- "$2" "$ROOT/$1" 2>/dev/null | head -n 1 | cut -d: -f1; }
lt() { [ -n "$1" ] && [ -n "$2" ] && [ "$1" -lt "$2" ]; }
# extract <file> <marker> <out> — the marker line and the lines after it up to the next bare fence.
extract() {
  [ -f "$ROOT/$1" ] || return 1
  grep -qxF -- "$2" "$ROOT/$1" || return 1
  awk -v m="$2" '$0 == m { f = 1 } f && $0 == "```" { exit } f { print }' "$ROOT/$1" > "$3"
  [ "$(wc -l < "$3")" -gt 1 ]
}
WORK="$(mktemp -d "${TMPDIR:-/tmp}/architect-contract.XXXXXX")" && [ -n "$WORK" ] && [ -d "$WORK" ] || exit 2
trap 'rm -rf "$WORK"' EXIT
replace_in() { sed "$2" "$1" > "$1.tmp" && mv "$1.tmp" "$1"; }

# --- 1. files -------------------------------------------------------------------------------------
for f in "$AR" "$AT" "$RB" "$SR" "$DD" "$SD" "$CT"; do
  [ -f "$ROOT/$f" ]; check $? "file present: $f"
done

# --- 2–17. text -----------------------------------------------------------------------------------
P0="$(section "$AR" '## Phase 0 — Read the sources')"
{ in_slice "$P0" 'needs a PRD with `R-` ids' && in_slice "$P0" '## Handoff notes for /architect' \
  && fail_if_has "$AR" '`G-`/`R-`/`NFR-` ids'; }
check $? 'phase 0 needs R-n only and reads the handoff notes'

rc=0
for f in "$AR" "$SR" "$AT"; do
  [ -f "$ROOT/$f" ] && ! grep -qi appetite "$ROOT/$f" || rc=1
done
check $rc 'no appetite in the command, the stack method or the template'

P1="$(line_of "$AR" '## Phase 1 — Subdomains and bounded contexts')"
P1B="$(line_of "$AR" '## Phase 1b — Qualities')"
P2="$(line_of "$AR" '## Phase 2 — Decision table')"
S1B="$(section "$AR" '## Phase 1b — Qualities')"
{ lt "$P1" "$P1B" && lt "$P1B" "$P2" && in_slice "$S1B" 'is not derived again' && in_slice "$S1B" 'observable' \
  && in_slice "$S1B" 'changes cost or architecture' && in_slice "$S1B" '## Qualities'; }
check $? 'phase 1b qualities sits between phase 1 and phase 2'

P3="$(line_of "$AR" '## Phase 3 — Stack')"
P3B="$(line_of "$AR" '## Phase 3b — Environments')"
P4="$(line_of "$AR" '## Phase 4 — Write the artifacts')"
S3B="$(section "$AR" '## Phase 3b — Environments')"
rc=1
if lt "$P3" "$P3B" && lt "$P3B" "$P4"; then
  between="$(sed -n "$((P3B + 1)),$((P4 - 1))p" "$ROOT/$AR" | grep -c '^## ')"
  [ "$between" = 0 ] && in_slice "$S3B" 'last authoring question' && in_slice "$S3B" 'local + staging + production' \
    && in_slice "$S3B" 'local + production' && in_slice "$S3B" 'Recommended' && in_slice "$S3B" 'superseded by AD-m' \
    && in_slice "$S3B" 'user decision <date>' && rc=0
fi
check $rc 'phase 3b environments is the last authoring question before phase 4'

S3="$(section "$AR" '## Phase 3 — Stack')"
{ in_slice "$S3" 'Hosting is decided at the close of the stack phase' \
  && has "$SR" 'Hosting is decided at the close of the stack phase' && has "$SR" 'N/A — nothing is hosted' \
  && has "$SR" '#521'; }
check $? 'stack phase decides hosting as an AD-n'

S5="$(section "$AR" '## Phase 5 — Critic loop (max 2 rounds)')"
S6="$(section "$AR" '## Phase 6 — Cross-model review (Codex) — once')"
{ in_slice "$S5" 'METHOD: .claude/skills/architect/decision-dimensions.md .claude/skills/architect/subdomains.md .claude/skills/discover/prd-contract.md' \
  && in_slice "$S5" 'ARTIFACT: $STAGE/docs/architecture.md $STAGE/docs/map/system.yaml' \
  && in_slice "$S6" '.claude/skills/discover/prd-contract.md' && in_slice "$S6" '(A1–A11)' \
  && fail_if_has "$AR" 'A1–A9'; }
check $? 'both critic prompts name the contract and the codex prompt sweeps A1–A11'

A11="$(rule_slice A11)"
{ in_slice "$S5" 'except A10 and A11' && in_slice "$S6" 'except A10 and A11' && in_slice "$A11" '--stack <area>'; }
check $? 'stack mode sweeps without A10 and A11'

rc=1
D="$(line_of "$AT" '---')"
if [ -n "$D" ]; then
  after() { awk -v d="$D" -v s="$1" 'NR > d && $0 == s { print NR; exit }' "$ROOT/$AT"; }
  Q="$(after '## Qualities')"; DC="$(after '## Decisions')"; MP="$(after '## NFR → decision map')"
  lt "$D" "$Q" && lt "$Q" "$DC" && lt "$DC" "$MP" \
    && has "$AT" '| ID | ISO 25010 characteristic | Requirement | Target | Measured by | Source | Added | Status |' \
    && has "$AT" '(supersedes PRD §6 NFR-k, pending retirement' && has "$AT" 'both homes' \
    && fail_if_has "$AT" '(G/R/NFR ids)' && rc=0
fi
check $rc 'template defines ## Qualities before ## Decisions and maps both homes'

A4="$(rule_slice A4)"; A5="$(rule_slice A5)"; A8="$(rule_slice A8)"; A10="$(rule_slice A10)"
{ grep -qxF '## A — the eleven rules' "$ROOT/$RB" && grep -qxF '### A10 Qualities' "$ROOT/$RB" \
  && grep -qxF '### A11 Hosting and environments decided' "$ROOT/$RB" \
  && in_slice "$A4" 'both homes' && in_slice "$A4" '`docs/PRD.md` §6' && in_slice "$A5" 'user decision <date>' \
  && in_slice "$A8" 'handoff note' && in_slice "$A10" 'at least one' && in_slice "$A10" 'same obligation' \
  && in_slice "$A11" 'hosting' && in_slice "$A11" 'Context: all' \
  && has "$RB" 'a quality-stating handoff note with no row' && has "$RB" 'missing `Measured by`'; }
check $? 'rubric carries A10 and A11 and A4 covers both homes'

A3="$(rule_slice A3)"
{ in_slice "$A3" 'legacy `PRD §9`' && has "$DD" 'legacy `PRD §9`' && has "$SR" 'legacy `PRD §9`'; }
check $? 'compliance reads cite BR-n with legacy PRD §9'

S8="$(section "$AR" '## Phase 8 — PRD digest')"
HG="$(awk 'index($0, "**HARD GATE") == 1 { a = 1 } a && $0 == "" { exit } a { print }' "$ROOT/$AR" 2>/dev/null)"
{ in_slice "$S8" '## 6. Non-functional requirements' && in_slice "$S8" 'untouched' \
  && ! in_slice "$S8" '## 9. Security' && ! in_slice "$S8" '## 10. API' \
  && in_slice "$HG" 'docs/architecture.draft.md' && ! in_slice "$HG" '## 6.'; }
check $? 'prd digest leaves §6, §9 and §10 untouched'

C1="$(slice_to_next "$CT" '## 1. Scope and status')"
{ has "$CT" 'architect:publish' && has "$CT" 'architecture-rubric.md` A10' && [ -n "$C1" ] \
  && ! in_slice "$C1" 'until #511'; }
check $? "contract names the re-run mechanism and #511's checkers"

{ has "$AR" 'Phase 9b — App surface' && has "$AR" '/setup:regression' && has "$AR" 'app_surface'; }
check $? 'pinned regression literals kept'

rc=1
extract "$AR" '# architect:publish' "$WORK/publish.sh" && bash -n "$WORK/publish.sh" \
  && has "$AR" 'STEP=stage' && has "$AR" 'STEP=publish' && has "$AR" 'STEP=hold' \
  && has "$AR" '/^\*\*Status:\*\*\s*draft\b/im' \
  && has .claude/lib/backlog-check.mjs 'ARCHITECTURE_DRAFT = /^\*\*Status:\*\*\s*draft\b/im' && rc=0
check $rc 'architect.md carries the publish block'

S4="$(section "$AR" '## Phase 4 — Write the artifacts')"; S10="$(section "$AR" '## Phase 10 — Report')"
{ in_slice "$P0" 'shell variables do not survive between Bash calls' \
  && in_slice "$P0" 'anything other than `staged: architecture=binding map=present`' \
  && in_slice "$P0" '`**Status:** draft` header and the affected' && in_slice "$S4" '`--stack <area>` included' \
  && in_slice "$S4" '$SCRATCH/architect-publish.sh' && in_slice "$S5" 'A1 A2 A3 A4 A5 A6 A7 A8 A9' \
  && in_slice "$S10" 'old-architecture.draft.md'; }
check $? 'the stage path is written out and stack mode drafts the header'

{ in_slice "$P0" 'it is re-pointed to an active `AD-n` that still addresses the quality' \
  && in_slice "$S3" 'set changes with it — run a full `/architect`' \
  && in_slice "$S1B" 'kept — user decision <date>' && in_slice "$A10" 'kept — user decision <date>'; }
check $? 'stack mode keeps the map and the environments consistent and a kept legacy conflict is cited'

{ in_slice "$S1B" 'A conflict an earlier run settled is not asked again' \
  && in_slice "$S3B" 'agrees with the Phase 3 hosting row' && in_slice "$S3B" 'a hosting row that disagrees with it'; }
check $? 'a re-run does not re-ask a settled conflict and re-asks environments when hosting flips'

# --- 18–28. runs of the publish block -------------------------------------------------------------
# run_block <dir> <step> <stage> → OUT, ERR, RC
run_block() {
  OUT="$( (cd "$1" && STEP="$2" STAGE="$3" bash "$WORK/publish.sh") 2>"$WORK/err")"; RC=$?
  ERR="$(cat "$WORK/err")"
}
newdir() { mktemp -d "$WORK/$1.XXXXXX"; }  # a fresh empty directory (a subshell keeps no counter)
reviewed() { printf '# Architecture — X\n**Status:** reviewed (critic: ship · codex: skipped — fixture)\n' > "$1"; }
draft() { printf '# Architecture — X\n**Status:** draft\n' > "$1"; }
set_draft() { replace_in "$1" 's/^\*\*Status:\*\* reviewed.*$/**Status:** draft/'; }
# project <kind: reviewed|empty> → a project dir with docs/architecture.md (+ docs/map/system.yaml)
project() {
  local p; p="$(newdir proj)" || return 1
  if [ "$1" = reviewed ]; then
    mkdir -p "$p/docs/map" && reviewed "$p/docs/architecture.md" && printf 'nodes: []\n' > "$p/docs/map/system.yaml"
  fi
  printf '%s' "$p"
}
save() { mkdir -p "$1.saved" && cp -R "$1/docs" "$1.saved/" 2>/dev/null; true; }
# unchanged <project> — every file under docs/ as saved; a new draft pair is checked on its own
unchanged() { diff -r -x '*.draft.*' "$1.saved/docs" "$1/docs" > /dev/null 2>&1; }
no_draft_pair() { [ ! -e "$1/docs/architecture.draft.md" ] && [ ! -e "$1/docs/map/system.draft.yaml" ]; }

rc=1
if [ -s "$WORK/publish.sh" ] && P="$(project reviewed)" && S="$(newdir stage)"; then
  save "$P"
  run_block "$P" stage "$S"
  [ "$RC" -eq 0 ] && [ "$OUT" = 'staged: architecture=binding map=present' ] \
    && cmp -s "$S/docs/architecture.md" "$P/docs/architecture.md" && cmp -s "$S/docs/map/system.yaml" "$P/docs/map/system.yaml" \
    && [ -f "$S/live.sum" ] && unchanged "$P" && {
      run_block "$P" stage "$S"
      [ "$RC" -eq 2 ] && in_slice "$ERR" 'architect:publish: STAGE is not empty'
    } && rc=0
fi
check $rc 'stage copies the live pair and leaves it untouched'

rc=1
if [ -s "$WORK/publish.sh" ] && P="$(project reviewed)" && S="$(newdir stage)"; then
  draft "$P/docs/architecture.draft.md"; printf 'old: draft\n' > "$P/docs/map/system.draft.yaml"
  run_block "$P" stage "$S"
  echo '## added' >> "$S/docs/architecture.md"; echo 'links: []' >> "$S/docs/map/system.yaml"
  run_block "$P" publish "$S"
  [ "$RC" -eq 0 ] && [ "$OUT" = published ] \
    && cmp -s "$S/docs/architecture.md" "$P/docs/architecture.md" && cmp -s "$S/docs/map/system.yaml" "$P/docs/map/system.yaml" \
    && no_draft_pair "$P" && [ -z "$(find "$P/docs" -name '*.new' -o -name '.architecture.md.*' -o -name '.system.yaml.*')" ] \
    && [ -f "$S/old-architecture.draft.md" ] && [ -f "$S/old-system.draft.yaml" ] && rc=0
fi
check $rc 'publish promotes the stage and moves an old draft pair aside'

rc=1
if [ -s "$WORK/publish.sh" ] && P="$(project reviewed)" && S="$(newdir stage)"; then
  run_block "$P" stage "$S"; set_draft "$S/docs/architecture.md"; save "$P"
  run_block "$P" publish "$S"
  if [ "$RC" -eq 3 ] && in_slice "$ERR" 'architect:publish: the staged architecture is not reviewed' && unchanged "$P"; then
    printf '# Architecture — X\n' > "$S/docs/architecture.md"
    run_block "$P" publish "$S"
    if [ "$RC" -eq 3 ] && in_slice "$ERR" 'is not reviewed' && unchanged "$P"; then
      run_block "$P" hold "$S"
      [ "$RC" -eq 3 ] && in_slice "$ERR" 'is not a draft' && unchanged "$P" && no_draft_pair "$P" && rc=0
    fi
  fi
fi
check $rc 'publish refuses a staged architecture that is not reviewed'

rc=1
if [ -s "$WORK/publish.sh" ] && P="$(project reviewed)" && S="$(newdir stage)"; then
  run_block "$P" stage "$S"; save "$P"
  set_draft "$S/docs/architecture.md"; echo 'links: []' >> "$S/docs/map/system.yaml"
  run_block "$P" hold "$S"
  [ "$RC" -eq 0 ] && [ "$OUT" = 'held: draft pair' ] && unchanged "$P" \
    && cmp -s "$S/docs/architecture.md" "$P/docs/architecture.draft.md" \
    && cmp -s "$S/docs/map/system.yaml" "$P/docs/map/system.draft.yaml" && rc=0
fi
check $rc 'hold on a reviewed architecture keeps the live pair byte-identical and writes the draft pair'

rc=1
if [ -s "$WORK/publish.sh" ] && P="$(project reviewed)" && S="$(newdir stage)"; then
  draft "$P/docs/architecture.draft.md"; printf 'old: draft\n' > "$P/docs/map/system.draft.yaml"
  cp "$P/docs/architecture.draft.md" "$WORK/old-a"; cp "$P/docs/map/system.draft.yaml" "$WORK/old-m"
  run_block "$P" stage "$S"; save "$P"
  set_draft "$S/docs/architecture.md"; echo 'links: []' >> "$S/docs/map/system.yaml"
  run_block "$P" hold "$S"
  [ "$RC" -eq 0 ] && [ "$OUT" = 'held: draft pair' ] && unchanged "$P" \
    && cmp -s "$S/docs/architecture.md" "$P/docs/architecture.draft.md" \
    && cmp -s "$S/docs/map/system.yaml" "$P/docs/map/system.draft.yaml" \
    && cmp -s "$WORK/old-a" "$S/old-architecture.draft.md" && cmp -s "$WORK/old-m" "$S/old-system.draft.yaml" && rc=0
fi
check $rc 'a second hold moves the earlier draft pair into the stage'

rc=1
if [ -s "$WORK/publish.sh" ] && P="$(project empty)" && S="$(newdir stage)"; then
  run_block "$P" stage "$S"
  if [ "$RC" -eq 0 ] && [ "$OUT" = 'staged: architecture=absent map=absent' ]; then
    draft "$S/docs/architecture.md"; printf 'nodes: []\n' > "$S/docs/map/system.yaml"
    run_block "$P" hold "$S"
    [ "$RC" -eq 0 ] && [ "$OUT" = 'held: live draft' ] \
      && cmp -s "$S/docs/architecture.md" "$P/docs/architecture.md" && cmp -s "$S/docs/map/system.yaml" "$P/docs/map/system.yaml" \
      && [ -z "$(find "$P" -name '*.draft.*')" ] && rc=0
  fi
fi
check $rc 'hold on a first run writes the live pair as draft'

rc=1
if [ -s "$WORK/publish.sh" ] && [ -d "$ROOT/$NX/docs" ] && [ ! -e "$ROOT/$NX/docs/map" ] \
  && PA="$(newdir nxa)" && PB="$(newdir nxb)" && SA="$(newdir stage)" && SB="$(newdir stage)" \
  && cp -R "$ROOT/$NX/." "$PA/" && cp -R "$ROOT/$NX/." "$PB/"; then
  run_block "$PA" stage "$SA"; oa="$OUT"; run_block "$PB" stage "$SB"; ob="$OUT"
  if [ "$oa" = 'staged: architecture=binding map=absent' ] && [ "$ob" = "$oa" ]; then
    printf 'nodes: []\n' > "$SA/docs/map/system.yaml"; printf 'nodes: []\n' > "$SB/docs/map/system.yaml"
    set_draft "$SB/docs/architecture.md"
    run_block "$PA" publish "$SA"; ra=$RC; xa="$OUT"
    run_block "$PB" hold "$SB"
    [ "$ra" -eq 0 ] && [ "$xa" = published ] && cmp -s "$SA/docs/map/system.yaml" "$PA/docs/map/system.yaml" \
      && [ "$RC" -eq 0 ] && [ "$OUT" = 'held: draft pair' ] && [ -f "$PB/docs/map/system.draft.yaml" ] \
      && [ ! -e "$PB/docs/map/system.yaml" ] && cmp -s "$ROOT/$NX/docs/architecture.md" "$PB/docs/architecture.md" && rc=0
  fi
fi
check $rc 'a reviewed architecture without a map: publish creates the map, hold writes only the draft map'

rc=1
if [ -s "$WORK/publish.sh" ] && P="$(project empty)" && S="$(newdir stage)"; then
  mkdir -p "$P/docs/map"
  printf '# Architecture — X\n\n## Decisions\n\n| AD | Context | Dimension | Decision | Binds | Prevents | Rule | Status | Evidence |\n|---|---|---|---|---|---|---|---|---|\n| AD-1 | all | style | x | x | x | x. | active | x |\n' > "$P/docs/architecture.md"
  printf 'nodes: []\n' > "$P/docs/map/system.yaml"
  run_block "$P" stage "$S"
  if [ "$OUT" = 'staged: architecture=binding map=present' ]; then
    save "$P"
    replace_in "$S/docs/architecture.md" '1a\
**Status:** draft'
    run_block "$P" hold "$S"
    [ "$RC" -eq 0 ] && [ "$OUT" = 'held: draft pair' ] && unchanged "$P" && rc=0
  fi
fi
check $rc 'hold on a headerless architecture keeps it binding'

rc=1
if [ -s "$WORK/publish.sh" ]; then
  ok=0
  for step in publish hold; do
    # project 1: the live architecture edited after the stage
    P="$(project reviewed)" && S="$(newdir stage)" || { ok=1; break; }
    run_block "$P" stage "$S"; [ "$step" = hold ] && set_draft "$S/docs/architecture.md"
    echo '## edited by hand' >> "$P/docs/architecture.md"; save "$P"
    run_block "$P" "$step" "$S"
    { [ "$RC" -eq 3 ] && in_slice "$ERR" 'architect:publish: the live architecture or map changed since the stage was made' \
      && unchanged "$P" && no_draft_pair "$P"; } || ok=1
    # project 2: a live map created where there was none
    P="$(project reviewed)" && S="$(newdir stage)" || { ok=1; break; }
    mv "$P/docs/map/system.yaml" "$P.gone.yaml"
    run_block "$P" stage "$S"; printf 'nodes: []\n' > "$S/docs/map/system.yaml"
    [ "$step" = hold ] && set_draft "$S/docs/architecture.md"
    printf 'nodes: [other]\n' > "$P/docs/map/system.yaml"; save "$P"
    run_block "$P" "$step" "$S"
    { [ "$RC" -eq 3 ] && in_slice "$ERR" 'changed since the stage was made' && unchanged "$P" && no_draft_pair "$P"; } || ok=1
  done
  [ "$ok" -eq 0 ] && rc=0
fi
check $rc 'publish and hold refuse when the live pair changed since the stage'

rc=1
if [ -s "$WORK/publish.sh" ] && P="$(project empty)" && S="$(newdir stage)"; then
  mkdir -p "$WORK/outside" "$P/docs" && ln -s "$WORK/outside" "$P/docs/map" && reviewed "$P/docs/architecture.md"
  run_block "$P" stage "$S"
  if [ "$RC" -eq 3 ] && in_slice "$ERR" 'is a symlink' && [ -z "$(ls -A "$WORK/outside")" ]; then
    P="$(project empty)" && S="$(newdir stage)" && mkdir -p "$P/docs" && reviewed "$P/docs/architecture.md"
    run_block "$P" stage "$S"; save "$P"
    run_block "$P" publish "$S"
    if [ "$RC" -eq 3 ] && in_slice "$ERR" 'the staged pair is incomplete' && unchanged "$P" && [ ! -e "$P/docs/map" ]; then
      P="$(project reviewed)" && S="$(newdir stage)"
      printf 'keep a\n' > "$P/docs/architecture.md.new"; printf 'keep m\n' > "$P/docs/map/system.yaml.new"
      cp "$P/docs/architecture.md.new" "$WORK/a.new"; cp "$P/docs/map/system.yaml.new" "$WORK/m.new"
      run_block "$P" stage "$S"; echo 'links: []' >> "$S/docs/map/system.yaml"
      run_block "$P" publish "$S"
      [ "$RC" -eq 0 ] && cmp -s "$WORK/a.new" "$P/docs/architecture.md.new" && cmp -s "$WORK/m.new" "$P/docs/map/system.yaml.new" && rc=0
    fi
  fi
fi
check $rc 'a symlinked docs/map or an incomplete staged pair is refused before any write'

rc=1
if [ -s "$WORK/publish.sh" ] && P="$(project reviewed)" && S="$(newdir stage)"; then
  run_block "$P" stage "$S"; echo '## added' >> "$S/docs/architecture.md"; echo 'links: []' >> "$S/docs/map/system.yaml"
  cp "$S/docs/map/system.yaml" "$P/docs/map/system.yaml"
  run_block "$P" publish "$S"
  if [ "$RC" -eq 0 ] && [ "$OUT" = published ] && in_slice "$ERR" 'resuming an install whose map is already in' \
    && cmp -s "$S/docs/architecture.md" "$P/docs/architecture.md" && cmp -s "$S/docs/map/system.yaml" "$P/docs/map/system.yaml"; then
    P="$(project reviewed)" && S="$(newdir stage)"
    run_block "$P" stage "$S"; echo '## added' >> "$S/docs/architecture.md"; echo 'links: []' >> "$S/docs/map/system.yaml"
    echo '## edited by hand' >> "$P/docs/architecture.md"
    run_block "$P" publish "$S"
    [ "$RC" -eq 3 ] && in_slice "$ERR" 'changed since the stage was made' && rc=0
  fi
fi
check $rc 'publish resumes an install whose map is already in'

rc=1
if [ -s "$WORK/publish.sh" ] && P="$(project reviewed)" && S="$(newdir stage)"; then
  printf '# Architecture — X\n**status:** DRAFT\n' > "$P/docs/architecture.md"
  run_block "$P" stage "$S"; o1="$OUT"
  run_block "$P" hold "$S"; o2="$OUT"
  ok=1
  if [ "$o1" = 'staged: architecture=draft map=present' ] && [ "$o2" = 'held: live draft' ]; then
    ok=0
    for body in '# Architecture — X\n**Status:** reviewed (critic: ship)\n**Status:** reviewed (critic: ship)\n' \
      '# Architecture — X\n**Status:** reviewed (critic: ship)\n**status:**\ndraft\n'; do
      P="$(project reviewed)" && S="$(newdir stage)" || { ok=1; break; }
      run_block "$P" stage "$S"; printf "$body" > "$S/docs/architecture.md"; save "$P"
      run_block "$P" publish "$S"
      { [ "$RC" -eq 3 ] && in_slice "$ERR" 'is not reviewed' && unchanged "$P"; } || ok=1
    done
    P="$(project reviewed)" && S="$(newdir stage)" || ok=1
    run_block "$P" stage "$S"; mkdir "$P/docs/.architect.lock"
    run_block "$P" publish "$S"
    { [ "$RC" -eq 3 ] && in_slice "$ERR" 'another publish is running'; } || ok=1
    rmdir "$P/docs/.architect.lock"
    run_block "$P" publish "$S"
    { [ "$RC" -eq 0 ] && [ ! -e "$P/docs/.architect.lock" ]; } || ok=1
  fi
  [ "$ok" -eq 0 ] && rc=0
fi
check $rc "status lines follow the checker's grammar and the lock"

for f in "${FAILS[@]+"${FAILS[@]}"}"; do echo "FAIL [$f]"; done
[ "${#FAILS[@]}" -eq 0 ] || exit 1
echo "architect-contract-test: OK ($NC checks)"
