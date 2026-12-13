#!/usr/bin/env bash
# Offline contract test of /architect (.claude/commands/architect.md) and its method files: Phase 0
# needs R-n only and reads the handoff notes, no appetite anywhere, Phase 1b (qualities) and Phase 3b
# (infrastructure and environments) sit where the run needs them, the stack phase decides hosting,
# both critic prompts name the PRD contract and sweep A1–A17, the template carries ## Qualities, the
# infrastructure checklist, the environments table and ## Shared places, the rubric carries A10–A17, Phase 3b holds the
# infrastructure round, Environments is the last question pool of Phase 3b and of infrastructure.md
# §6 (checked with mutations), the publish block refuses a credential-like value in the staged pair, the
# PRD digest leaves §6 alone and writes §9/§10 through the extracted
# `# architect:prd-section` block. Text checks and runs of the extracted `# architect:publish` and
# `# architect:prd-section` blocks on scratch copies; prints `ok: <label>` per case.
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
IF=.claude/skills/architect/infrastructure.md
SS=.claude/skills/architect/system-schema.md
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
# insert_at <before|after> <file> <whole line> <text> — <text> (awk escapes: \n) goes before or after
# the first line equal to <whole line>; non-zero when the line is missing
# (a copy of prd-contract-test.sh's helper: the suite tests never source each other).
insert_at() {
  awk -v w="$1" -v h="$3" -v t="$4" '!d && $0 == h { if (w == "before") print t; print; if (w == "after") print t; d = 1; next }
    { print } END { exit d ? 0 : 1 }' "$2" > "$2.tmp" && mv "$2.tmp" "$2"
}

# --- files ----------------------------------------------------------------------------------------
for f in "$AR" "$AT" "$RB" "$SR" "$DD" "$SD" "$CT" "$IF" "$SS"; do
  [ -f "$ROOT/$f" ]; check $? "file present: $f"
done

# --- text -----------------------------------------------------------------------------------------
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
P3B="$(line_of "$AR" '## Phase 3b — Infrastructure and environments')"
P4="$(line_of "$AR" '## Phase 4 — Write the artifacts')"
S3B="$(section "$AR" '## Phase 3b — Infrastructure and environments')"
# in3b <literal> — the line of its first occurrence inside Phase 3b
in3b() { printf '%s\n' "$S3B" | grep -nF -- "$1" | head -n 1 | cut -d: -f1; }
rc=1
if lt "$P3" "$P3B" && lt "$P3B" "$P4"; then
  between="$(sed -n "$((P3B + 1)),$((P4 - 1))p" "$ROOT/$AR" | grep -c '^## ')"
  [ "$between" = 0 ] && in_slice "$S3B" 'last authoring question' && in_slice "$S3B" 'local + staging + production' \
    && in_slice "$S3B" 'local + production' && in_slice "$S3B" 'Recommended' && in_slice "$S3B" 'superseded by AD-m' \
    && in_slice "$S3B" 'user decision <date>' \
    && lt "$(in3b '**Account ownership**')" "$(in3b '**The path question**')" \
    && lt "$(in3b '**The path question**')" "$(in3b '**Environments**')" \
    && in_slice "$S3B" '.claude/skills/architect/infrastructure.md' && rc=0
fi
check $rc 'phase 3b infrastructure and environments is the last authoring question before phase 4'

# env_last_ok — Environments is the last question pool in architect.md Phase 3b and in
# infrastructure.md §6, and no question or phase follows it before Phase 4 nor inside Phase 4 (a
# question is known by its AskUserQuestion mark; a prose ask without one is not seen); reads $ROOT, so a scratch copy
# is checked as `( ROOT=<dir>; env_last_ok )`
env_last_ok() {
  local q1 q3 q3b q4 s3b
  q1="$(line_of "$AR" '## Phase 1b — Qualities')"
  q3="$(line_of "$AR" '## Phase 3 — Stack')"
  q3b="$(line_of "$AR" '## Phase 3b — Infrastructure and environments')"
  q4="$(line_of "$AR" '## Phase 4 — Write the artifacts')"
  lt "$q1" "$q3" && lt "$q3" "$q3b" && lt "$q3b" "$q4" || return 1
  # no other phase between 3b and 4, whatever its question says
  awk -v a="$q3b" 'NR > a && /^## / { print NR; exit }' "$ROOT/$AR" | grep -qx "$q4" || return 1
  # every three-space bullet of Phase 3b is a pool, bold or not; the section ends at Phase 4 (above)
  s3b="$(section "$AR" '## Phase 3b — Infrastructure and environments')"
  printf '%s\n' "$s3b" | grep -E '^   [-*] ' | tail -n 1 | grep -q '^   - \*\*Environments\*\* — last' || return 1
  ! printf '%s\n' "$s3b" | awk 'index($0, "   - **Environments** — last") == 1 { on = 1 } on' \
    | grep -qF 'AskUserQuestion' || return 1
  # nor inside Phase 4, which drafts the artifacts and asks nothing
  ! section "$AR" '## Phase 4 — Write the artifacts' | grep -qF 'AskUserQuestion' || return 1
  # §6: every numbered item is a pool, and no question follows the Environments item
  slice_to_next "$IF" '## 6. The question round' | grep -E '^[0-9]+\. ' | tail -n 1 \
    | grep -qE '^[0-9]+\. \*\*Environments\*\* — last' || return 1
  ! slice_to_next "$IF" '## 6. The question round' | awk '/^[0-9]+\. \*\*Environments\*\* — last/ { on = 1 } on' \
    | grep -qF 'AskUserQuestion'
}
env_last_ok
check $? 'environments is the last question pool in the command and the method'
# scratch roots with architect.md and infrastructure.md, one mutation each
rc=0
for m in a b c d e f g h i; do
  mkdir -p "$WORK/env-$m/$(dirname "$AR")" "$WORK/env-$m/$(dirname "$IF")"
  cp "$ROOT/$AR" "$WORK/env-$m/$AR" && cp "$ROOT/$IF" "$WORK/env-$m/$IF"
done
TD='Test data, test accounts and third-party sandbox modes are cells of the environments table'
insert_at before "$WORK/env-a/$AR" "$TD" '   - **Monitoring** — which alerting service pages the team.'
# (b) items 2 and 3 of §6 swapped and renumbered, so the path question is last
awk '/^## 6\. / { s = 1 } s && /^## / && !/^## 6\. / { s = 0 }
  s && /^2\. \*\*/ { h = 1 } s && /^3\. \*\*/ { h = 0; sub(/^3\./, "2.") }
  h { if (/^2\. /) sub(/^2\./, "3."); held = held $0 "\n"; next }
  s && held != "" && $0 == "" { printf "%s", held; held = "" }
  { print }' "$WORK/env-b/$IF" > "$WORK/env-b/$IF.tmp" && mv "$WORK/env-b/$IF.tmp" "$WORK/env-b/$IF"
H4='## Phase 4 — Write the artifacts'
insert_at before "$WORK/env-c/$AR" "$H4" '## Phase 3c — Budget\n\nOne AskUserQuestion: the monthly budget.\n'
# (d) a phase after 3b whose question does not say AskUserQuestion; (e) a pool bullet with a colon
insert_at before "$WORK/env-d/$AR" "$H4" '## Phase 3c — Budget\n\nOne question: the monthly budget.\n'
insert_at before "$WORK/env-e/$AR" "$TD" '   - **Monitoring**: which alerting service pages the team.'
# (f) a plain pool bullet in the command; (g) a plain item 4 and (h) a bare AskUserQuestion after §6 item 3
insert_at before "$WORK/env-f/$AR" "$TD" '   - Monitoring — which alerting service pages the team.'
insert_at before "$WORK/env-g/$IF" 'Nothing is a fork → no round.' '4. Monitoring — which alerting service pages the team.\n'
insert_at before "$WORK/env-h/$IF" 'Nothing is a fork → no round.' 'Then one more AskUserQuestion: the monthly budget.\n'
# (i) a question right inside Phase 4, before the drafting it opens
insert_at after "$WORK/env-i/$AR" "$H4" '\nOne AskUserQuestion: the monthly budget.'
for m in a b c d e f g h i; do
  ( ROOT="$WORK/env-$m"; env_last_ok ) && { echo "  still ok: environments mutation $m"; rc=1; }
done
check $rc 'a pool after environments in either text turns the environments check red'

S3="$(section "$AR" '## Phase 3 — Stack')"
{ in_slice "$S3" 'Hosting is decided at the close of the stack phase' \
  && has "$SR" 'Hosting is decided at the close of the stack phase' && has "$SR" 'N/A — nothing is hosted' \
  && in_slice "$S3" 'region' && in_slice "$S3" 'goes back to Phase 3' \
  && fail_if_has "$AR" '(#521)' && fail_if_has "$SR" '(#521)'; }
check $? 'stack phase decides hosting as an AD-n'

S5="$(section "$AR" '## Phase 5 — Critic loop (max 2 rounds)')"
S6="$(section "$AR" '## Phase 6 — Cross-model review (Codex) — once')"
NR="$(grep -c '^### A[0-9]' "$ROOT/$RB")"  # the rubric's rule count; every A1–A<n> range in the command must equal it
{ in_slice "$S5" 'METHOD: .claude/skills/architect/decision-dimensions.md .claude/skills/architect/subdomains.md .claude/skills/discover/prd-contract.md' \
  && in_slice "$S5" 'ARTIFACT: $STAGE/docs/architecture.md $STAGE/docs/map/system.yaml' \
  && in_slice "$S6" '.claude/skills/discover/prd-contract.md' && in_slice "$S6" "(A1–A$NR)" \
  && ! grep -oE 'A1–A[0-9]+' "$ROOT/$AR" | grep -qvxF "A1–A$NR"; }
check $? 'both critic prompts name the contract and the codex prompt sweeps A1–A16'

A11="$(rule_slice A11)"
{ in_slice "$S5" 'A1 A2 A3 A4 A5 A6 A7 A8 A9 A15 A16' && in_slice "$S5" 'except A10–A14 and A17' \
  && in_slice "$S6" 'except A10–A14 and A17' && in_slice "$A11" '--stack <area>'; }
check $? 'stack mode sweeps without A10–A14'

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

rc=1
A17="$(rule_slice A17)"
S4="$(section "$AR" '## Phase 4 — Write the artifacts')"
if [ -n "$D" ]; then
  EV="$(after '## Environments')"; SP="$(after '## Shared places')"; MP="$(after '## NFR → decision map')"
  lt "$D" "$EV" && lt "$EV" "$SP" && lt "$SP" "$MP" \
    && has "$AT" '| Place | Path | Rule | Decided by | Note |' \
    && has "$AT" 'one file' && has "$AT" 'per module' && has "$AT" 'generated' \
    && grep -qxF '### A17 Every shared place has a rule' "$ROOT/$RB" \
    && in_slice "$A17" 'what two feature branches write' && in_slice "$A17" 'two or more Tasks on different Nodes' \
    && in_slice "$A17" '--stack <area>' && in_slice "$S4" '## Shared places' && rc=0
fi
check $rc 'template carries ## Shared places and the rubric carries A17'

A4="$(rule_slice A4)"; A5="$(rule_slice A5)"; A8="$(rule_slice A8)"; A10="$(rule_slice A10)"
{ grep -qxF '## A — the seventeen rules' "$ROOT/$RB" && grep -qxF '### A10 Qualities' "$ROOT/$RB" \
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
rc=1
for lit in '## 6. Non-functional requirements' 'untouched' '## 9. Security & Configuration' '## 10. API' \
  '# architect:prd-section' 'STEP=prepare' 'CURRENT:' 'PROPOSED:' 'Keep (Recommended)' 'kept — legacy content' \
  'Legacy, no' 'Source of truth: docs/architecture.md'; do
  in_slice "$S8" "$lit" || { rc=2; break; }
done
[ "$rc" -eq 1 ] && ! printf '%s\n' "$S8" | grep -qxF -- '- §9 and §10 stay untouched too.' \
  && in_slice "$HG" 'docs/architecture.draft.md' && in_slice "$HG" '## 9. Security & Configuration' \
  && ! in_slice "$HG" '## 6.' && rc=0
check $rc 'prd digest leaves §6 untouched and writes §9 and §10 through the block'

C1="$(slice_to_next "$CT" '## 1. Scope and status')"
{ has "$CT" 'architect:publish' && has "$CT" 'architecture-rubric.md` A10' && [ -n "$C1" ] \
  && ! in_slice "$C1" 'until #511'; }
check $? "contract names the re-run mechanism and #511's checkers"

{ has "$AR" 'Phase 9b — App surface' && has "$AR" '/setup:regression' && has "$AR" 'app_surface'; }
check $? 'pinned regression literals kept'

rc=1
extract "$AR" '# architect:publish' "$WORK/publish.sh" && bash -n "$WORK/publish.sh" \
  && has "$AR" 'STEP=stage' && has "$AR" 'STEP=publish' && has "$AR" 'STEP=hold' && has "$AR" 'STEP=compare' \
  && has "$AR" '/^\*\*Status:\*\*\s*draft\b/im' \
  && has .claude/lib/backlog-check.mjs 'ARCHITECTURE_DRAFT = /^\*\*Status:\*\*\s*draft\b/im' && rc=0
check $rc 'architect.md carries the publish block'

rc=1
extract "$AR" '# architect:prd-section' "$WORK/prd-section.sh" && bash -n "$WORK/prd-section.sh" \
  && has "$AR" '$SCRATCH/architect-prd-section.sh' && rc=0
check $rc 'architect.md carries the prd-section block'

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

# infra_items — ITEMS of infra-facts.mjs, one per line. The root comes first: with the module as
# argv[1] its own main guard would run the CLI.
infra_items() {
  node --input-type=module -e 'import { pathToFileURL } from "node:url"; const m = await import(pathToFileURL(process.argv[2]).href); console.log(m.ITEMS.join("\n"))' "$ROOT" "$ROOT/.claude/lib/infra-facts.mjs"
}
rc=1
ITEMS_OUT="$(infra_items)"; irc=$?
if [ "$irc" -eq 0 ] && [ "$(printf '%s\n' "$ITEMS_OUT" | wc -l | tr -d ' ')" = 10 ]; then
  rows="$(slice_to_next "$AT" '## Infrastructure and delivery' | grep '^|' \
    | awk -F'|' 'NR > 2 { gsub(/^ +| +$/, "", $2); print $2 }')"
  ok=0; prev=0
  [ "$rows" = "$ITEMS_OUT" ] || ok=1
  while IFS= read -r it; do
    n="$(grep -nF -- "\`$it\`" "$ROOT/$IF" 2>/dev/null | head -n 1 | cut -d: -f1)"
    lt "$prev" "$n" || ok=1
    prev="${n:-0}"
  done <<EOF
$ITEMS_OUT
EOF
  [ "$ok" -eq 0 ] && rc=0
fi
check $rc 'the checklist names the ten items of infra-facts in order'

rc=1
if [ -n "$D" ]; then
  SRH="$(after '## Stack research')"; ID="$(after '## Infrastructure and delivery')"
  EN="$(after '## Environments')"
  lt "$SRH" "$ID" && lt "$ID" "$EN" && lt "$EN" "$MP" \
    && has "$AT" '| Item | Decided by | Owner | Note |' \
    && has "$AT" '| Environment | Purpose | Address | Deploys from | Deploy method | Config and secrets | Data | Third-party mode | Test target |' \
    && has "$AT" '| all | infrastructure |' \
    && ! awk -v d="$D" 'NR > d' "$ROOT/$AT" | grep -qF 'prd-contract.md' && rc=0
fi
check $rc 'template carries the infrastructure checklist and the environments table'

rc=0
for lit in '**Path 1 — platform-native, picked per need**' '**Path 2 — the recommended house build**' 'Cloudflare' \
  'Docker' 'compose.yml' 'Terraform only on a cloud account' 'Sentry' 'small → path 2' 'large → path 1' \
  'never asked' 'does not settle the path'; do
  has "$IF" "$lit" || rc=1
done
check $rc 'the path question recommends by derived size and never asks the size or the cost'

A2="$(rule_slice A2)"; A13="$(rule_slice A13)"; A14="$(rule_slice A14)"; A15="$(rule_slice A15)"
rc=0
for h in '### A12 Every infrastructure item is decided' '### A13 Every environment has a deploy method and a secrets path' \
  '### A14 What runs can be run, rolled back and restored' '### A15 No secret in the repository or the artifact' \
  '### A16 Given is given, inferred is not proven'; do
  grep -qxF -- "$h" "$ROOT/$RB" || rc=1
done
{ [ "$rc" -eq 0 ] && in_slice "$A15" 'blocker' && in_slice "$A15" 'never the value' \
  && grep '^|' "$ROOT/$RB" | grep -F 'A15' | grep -qF '`blocker`' \
  && in_slice "$A11" 'existing — see .agents/memory/domain/infrastructure.md' \
  && in_slice "$A11" 'unknown — see .agents/memory/domain/infrastructure.md' \
  && has "$RB" 'unknown — capture with /setup:map-codebase' \
  && in_slice "$A13" 'until the environment names are known' \
  && in_slice "$A14" 'unknown — capture with /setup:map-codebase' && in_slice "$A14" 'names its resolver' \
  && in_slice "$A4" 'existing — see .agents/memory/domain/infrastructure.md' \
  && in_slice "$A2" 'shared — see ## Infrastructure and delivery'; }
check $? 'rubric carries A12 to A16 and A15 is a blocker'

# The #521 round-2 critic findings on the method's own output: a shared row without its split, a
# per-tier retention with an untagged tier, an edge silent on residency, a pre-release measure
# under local + production.
A12="$(rule_slice A12)"; TI="$(slice_to_next "$AT" '## Infrastructure and delivery')"
rc=0
for lit in 'each part followed by its party in parentheses' '**Plan facts.**' 'Never alternatives per' \
  'signed DPA' 'sized like the production instance' 'one value each, on'; do
  has "$IF" "$lit" || rc=1
done
shared_rows="$(printf '%s\n' "$TI" | grep '^|' | grep -F '| shared |')"
{ [ "$rc" -eq 0 ] && [ -n "$shared_rows" ] \
  && ! printf '%s\n' "$shared_rows" | grep -vF '(client-ops)' | grep -q . \
  && ! printf '%s\n' "$shared_rows" | grep -vF '(dev)' | grep -q . \
  && in_slice "$A12" 'a `shared` row whose `Note` does not say which part is whose' \
  && in_slice "$A13" 'without naming where' && in_slice "$A14" 'alternatives per plan or tier' \
  && in_slice "$S3B" 'names that tier'; }
check $? 'shared rows name their split and plan facts name their tier'

{ in_slice "$S5" '.agents/memory/domain/infrastructure.md' && in_slice "$S5" '.claude/skills/architect/infrastructure.md' \
  && in_slice "$S6" '.agents/memory/domain/infrastructure.md' && in_slice "$S6" '.claude/skills/architect/infrastructure.md' \
  && in_slice "$S5" 'A15 value finding'; }
check $? 'both critic prompts pass the facts file and the infrastructure method'

rc=0
for lit in 'existing — see .agents/memory/domain/infrastructure.md' 'unknown — see .agents/memory/domain/infrastructure.md' \
  'unknown — capture with /setup:map-codebase' 'no baseline `AD-n`' 'never asked as a choice' 'never a default' \
  'outside `.claude/` and `.agents/`' 'establishes only its own item' 'a test-only CI workflow' 'whatever its statuses' \
  'never `existing` — a file is evidence the item exists, not a captured fact' \
  'no ownership, path or environments question' 'or for an item a tracked file establishes (§7 table row 4)'; do
  has "$IF" "$lit" || rc=1
done
{ [ "$rc" -eq 0 ] && in_slice "$P0" '.agents/memory/domain/infrastructure.md' && in_slice "$P0" 'the decision table of' \
  && in_slice "$HG" 'never writes' && in_slice "$HG" '.agents/memory/domain/infrastructure.md' \
  && in_slice "$S10" 'unknown' && in_slice "$S3B" 'Existing system: no question in this round' \
  && in_slice "$S3" 'an active hosting `AD-n` is kept and cited'; }
check $? 'an existing system is never re-chosen and gets no baseline AD-n'

{ has "$IF" 'in greenfield mode never the `delivery pipeline` established only by a test-only CI workflow (row 6)' \
  && has "$IF" 'Phase 3b decides the deploy path, rollback and schema migration' \
  && has "$IF" 'workflow as the gates that already exist'; }
check $? 'a greenfield test-only CI workflow leaves the delivery pipeline to Phase 3b, recorded as the existing gates'

{ has "$IF" 'whose `Evidence` takes a form A5 accepts' \
  && has "$IF" 'never an `AD-n` id or a setting name alone' \
  && fail_if_has "$IF" 'the environments `AD-n`, the profile'\''s `git_host`)'; }
check $? 'a derived-default AD-n names an Evidence form A5 accepts, never the environments AD-n or git_host'

rc=1
if has "$IF" 'nothing is deployed → no ownership and no path question' && in_slice "$S3B" 'local only — nothing is deployed'; then
  EX="$(slice_to_next "$IF" '## 6. The question round')"
  na="$(printf '%s\n' "$EX" | grep '^|' | grep -cF 'N/A — nothing is deployed')"
  { [ "$na" = 8 ] && printf '%s\n' "$EX" | grep -q '^| local setup |' \
    && printf '%s\n' "$EX" | grep -q '^| config and secrets |' \
    && ! printf '%s\n' "$EX" | grep -E '^\| (local setup|config and secrets) \|' | grep -qF 'N/A — nothing is deployed'; } && rc=0
fi
check $rc 'a local-only product asks no ownership or path question'

{ in_slice "$S3" 'a host fixed by a source is kept' && has "$IF" 'a host fixed by a source is kept' \
  && has "$SR" 'a host fixed by a source is kept' \
  && in_slice "$(slice_to_next "$AT" '## NFR → decision map')" 'no baseline `AD-n` (A4)'; }
check $? 'the feedback loop keeps a host fixed by a source'

{ has "$IF" 'reused, not re-asked' && has "$IF" 'asks nothing and creates no ids' && in_slice "$S3B" 'reused, not re-asked'; }
check $? 'a re-run reuses ownership path and environments and creates no ids'

# #550: a re-run whose authoring left every AD-n / NFR-n row as it was reports its review findings
# and applies none; one in_slice per clause of the rule.
S7="$(section "$AR" '## Phase 7 — Finalize')"
row_line() { grep -nF -- "$1" "$ROOT/$AR" 2>/dev/null | head -n 1 | cut -d: -f1; }
UR="$(grep -F -- '| an unchanged re-run (Phase 4 step 4) |' "$ROOT/$AR" 2>/dev/null | head -n 1)"
{ in_slice "$S4" 'STEP=compare' && in_slice "$S4" 'compare: rows unchanged' && in_slice "$S4" '**unchanged re-run**' \
  && in_slice "$S5" '| an unchanged re-run (Phase 4 step 4) |' \
  && lt "$(row_line '| an unchanged re-run (Phase 4 step 4) |')" "$(row_line '| a kept `fundamental` finding (any severity) |')" \
  && in_slice "$UR" 'apply nothing' && in_slice "$UR" 'no round 2' \
  && in_slice "$S5" 'On an unchanged re-run the finding is reported the same way and the value is not replaced' \
  && in_slice "$S6" 'on an unchanged re-run, apply none' \
  && in_slice "$S7" 'a finding an unchanged re-run reported' && in_slice "$S7" 'the author does not replace the value' \
  && in_slice "$S7" 'A kept A15 value finding of an unchanged re-run stops Phase 7 here' \
  && in_slice "$S10" 'replaces its staged pair with the newest reviewed candidate' \
  && in_slice "$S10" 'reported — not applied' && in_slice "$S10" 'only the named fixes' \
  && in_slice "$S10" 'no new review round' && in_slice "$S10" 'rewrites its header to `**Status:** draft`' \
  && has "$IF" 'its reviews report their findings and apply none' && has "$IF" 'asks nothing and creates no ids'; }
check $? 'an unchanged re-run reports its review findings and applies none'

{ has "$DD" 'shared — see ## Infrastructure and delivery' \
  && grep -F '| `Dimension` |' "$ROOT/$DD" | grep -qF '`infrastructure`' \
  && has "$SS" 'no link points at a root' && has "$SS" 'never removed or renamed' \
  && in_slice "$S4" '## Infrastructure and delivery' && in_slice "$S4" '## Environments'; }
check $? 'ops envelope cites the shared rows and roots carry no links'

{ in_slice "$S3" 're-points every checklist citation' && in_slice "$S3" 'gives a brownfield-form row its first `AD-n`' \
  && in_slice "$S3" 'only when the successor keeps every checklist note, environment cell and root' \
  && in_slice "$S3" 'the infrastructure decisions change with it — run a full `/architect`' \
  && in_slice "$P0" 'the checklist citations of the superseded hosting'; }
check $? 'stack mode re-points the checklist and stops when infrastructure changes'

in_slice "$S8" 'Hosting and environments:'
check $? 'prd section 8 carries one hosting and environments line'

# --- runs of the publish block --------------------------------------------------------------------
# run_block <dir> <step> <stage> → OUT, ERR, RC
run_block() {
  OUT="$( (cd "$1" && STEP="$2" STAGE="$3" bash "$WORK/publish.sh") 2>"$WORK/err")"; RC=$?
  ERR="$(cat "$WORK/err")"
}
newdir() { mktemp -d "$WORK/$1.XXXXXX"; }  # a fresh empty directory (a subshell keeps no counter)
reviewed() { printf '# Architecture — X\n**Status:** reviewed (critic: ship · codex: skipped — fixture)\n' > "$1"; }
draft() { printf '# Architecture — X\n**Status:** draft\n' > "$1"; }
set_draft() { replace_in "$1" 's/^\*\*Status:\*\* reviewed.*$/**Status:** draft/'; }
# scanner <project dir> — the secret patterns the block's A15 gate sources from the project root
scanner() { mkdir -p "$1/.claude/hooks/lib" && cp "$ROOT/.claude/hooks/lib/leak-patterns.sh" "$1/.claude/hooks/lib/"; }
# project <kind: reviewed|empty> → a project dir with docs/architecture.md (+ docs/map/system.yaml)
project() {
  local p; p="$(newdir proj)" && scanner "$p" || return 1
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
  && cp -R "$ROOT/$NX/." "$PA/" && cp -R "$ROOT/$NX/." "$PB/" && scanner "$PA" && scanner "$PB"; then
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

# scan_refused <step> <staged file> <line> <value> — a reviewed project with an old draft pair, the line
# appended to the staged file: exit 4 naming the file, never the value, nothing written; a retry too.
scan_refused() {
  local P S
  P="$(project reviewed)" && S="$(newdir stage)" || return 1
  draft "$P/docs/architecture.draft.md"; printf 'old: draft\n' > "$P/docs/map/system.draft.yaml"
  cp "$P/docs/architecture.draft.md" "$WORK/sd-a"; cp "$P/docs/map/system.draft.yaml" "$WORK/sd-m"
  run_block "$P" stage "$S"; save "$P"
  [ "$1" = hold ] && set_draft "$S/docs/architecture.md"
  printf '%s\n' "$3" >> "$S/$2"
  run_block "$P" "$1" "$S"
  [ "$RC" -eq 4 ] && in_slice "$ERR" 'A15:' && in_slice "$ERR" "$2:" && ! in_slice "$OUT$ERR" "$4" \
    && unchanged "$P" && cmp -s "$WORK/sd-a" "$P/docs/architecture.draft.md" \
    && cmp -s "$WORK/sd-m" "$P/docs/map/system.draft.yaml" || return 1
  run_block "$P" "$1" "$S"
  [ "$RC" -eq 4 ] && ! in_slice "$OUT$ERR" "$4" && unchanged "$P"
}
rc=1
CASES="$ROOT/.claude/lib/tests/fixtures/architect/publish-scan-cases.txt"
if [ -s "$WORK/publish.sh" ] && [ -s "$CASES" ]; then
  ok=0; n=0
  while IFS="$(printf '\t')" read -r value line <&3; do
    case "$value" in ''|'#'*) continue ;; esac
    n=$((n + 1))
    for step in publish hold; do
      scan_refused "$step" docs/architecture.md "$line" "$value" || ok=1
    done
    scan_refused publish docs/map/system.yaml "$line" "$value" || ok=1
  done 3< "$CASES"
  [ "$n" -ge 4 ] || ok=1
  # an allow marker in the architecture is refused, never honoured
  P="$(project reviewed)" && S="$(newdir stage)" || ok=1
  run_block "$P" stage "$S"; save "$P"; printf 'a note gitleaks:allow\n' >> "$S/docs/architecture.md"
  run_block "$P" publish "$S"
  { [ "$RC" -eq 4 ] && in_slice "$ERR" 'allow marker' && unchanged "$P"; } || ok=1
  # no scanner: the scan cannot run, nothing is written
  P="$(project reviewed)" && S="$(newdir stage)" || ok=1
  run_block "$P" stage "$S"; save "$P"; echo '## added' >> "$S/docs/architecture.md"
  mv "$P/.claude/hooks/lib/leak-patterns.sh" "$P.lp"
  run_block "$P" publish "$S"
  { [ "$RC" -eq 4 ] && in_slice "$ERR" 'secret scan cannot run' && unchanged "$P"; } || ok=1
  [ "$ok" -eq 0 ] && rc=0
fi
check $rc 'a secret in the staged pair stops hold and publish and changes nothing'

rc=1
if [ -s "$WORK/publish.sh" ]; then
  ok=0
  # a secret-store reference and an .env.example mention pass
  P="$(project reviewed)" && S="$(newdir stage)" || ok=1
  run_block "$P" stage "$S"
  printf '%s\n' '| production | password: prod/db-password in the platform secret store | see .env.example |' \
    'Local values come from `.env.example`.' >> "$S/docs/architecture.md"
  run_block "$P" publish "$S"
  { [ "$RC" -eq 0 ] && [ "$OUT" = published ]; } || ok=1
  # a stage path holding `[` publishes a clean pair
  P="$(project reviewed)" && S="$WORK/st[1" && mkdir "$S" || ok=1
  run_block "$P" stage "$S"; echo '## added' >> "$S/docs/architecture.md"
  run_block "$P" publish "$S"
  { [ "$RC" -eq 0 ] && [ "$OUT" = published ] && cmp -s "$S/docs/architecture.md" "$P/docs/architecture.md"; } || ok=1
  [ "$ok" -eq 0 ] && rc=0
fi
check $rc 'a clean staged pair passes the secret scan'

# compare_ok <project> <stage> <expected line> — exit 0 with exactly that line, the live pair as
# saved, no draft pair, and nothing new in the stage
compare_ok() {
  run_block "$1" compare "$2"
  [ "$RC" -eq 0 ] && [ "$OUT" = "$3" ] && unchanged "$1" && no_draft_pair "$1" \
    && [ "$(ls -A "$2" | tr '\n' ' ')" = 'docs live.sum ' ]
}
rc=1
if [ -s "$WORK/publish.sh" ] && P="$(project empty)" && S="$(newdir stage)"; then
  ok=0
  mkdir -p "$P/docs/map"
  printf '%s\n' '# Architecture — X' '**Status:** reviewed (critic: ship · codex: skipped — fixture)' '' 'Some prose.' '' \
    '| AD-1 | all | style | x | x | x | Rule one. | active | x |' \
    '| NFR-1 | Performance | fast | 1 s | test | R-1 | 2026-12-13 | active |' > "$P/docs/architecture.md"
  printf 'nodes: []\n' > "$P/docs/map/system.yaml"
  run_block "$P" stage "$S"; save "$P"
  SAR="$S/docs/architecture.md"; SMY="$S/docs/map/system.yaml"
  # prose and header only
  set_draft "$SAR"; replace_in "$SAR" 's/^Some prose\.$/Other prose./'
  cp "$SAR" "$WORK/c550-a"
  compare_ok "$P" "$S" 'compare: rows unchanged' || ok=1
  # a reworded decision rule, an added quality row
  replace_in "$SAR" 's/Rule one\./Rule two./'
  compare_ok "$P" "$S" 'compare: rows changed' || ok=1
  cp "$WORK/c550-a" "$SAR"
  printf '%s\n' '| NFR-2 | Security | safe | none | review | R-2 | 2026-12-13 | active |' >> "$SAR"
  compare_ok "$P" "$S" 'compare: rows changed' || ok=1
  # the map is not compared
  cp "$WORK/c550-a" "$SAR"; echo 'links: []' >> "$SMY"
  compare_ok "$P" "$S" 'compare: rows unchanged' || ok=1
  # the live architecture edited after the stage
  echo '## edited by hand' >> "$P/docs/architecture.md"; save "$P"
  run_block "$P" compare "$S"
  { [ "$RC" -eq 3 ] && in_slice "$ERR" 'changed since the stage was made' && unchanged "$P" && no_draft_pair "$P"; } || ok=1
  # a first run: no live architecture
  P="$(project empty)" && S="$(newdir stage)" && mkdir -p "$P/docs" || ok=1
  run_block "$P" stage "$S"; save "$P"
  draft "$S/docs/architecture.md"; printf '%s\n' '| AD-1 | all | style | x | x | x | Rule one. | active | x |' >> "$S/docs/architecture.md"
  printf 'nodes: []\n' > "$S/docs/map/system.yaml"
  compare_ok "$P" "$S" 'compare: rows changed' && [ ! -e "$P/docs/architecture.md" ] || ok=1
  [ "$ok" -eq 0 ] && rc=0
fi
check $rc 'compare tells unchanged decision and quality rows from changed ones and writes nothing'

# --- runs of the prd-section block ----------------------------------------------------------------
OWN='Source of truth: docs/architecture.md'
# run_sec <dir> <VAR=value>… → OUT, ERR, RC (stdin closed: a read-only target never prompts in mv)
# TMPDIR under $WORK: the block keeps its write snapshots there, and the trap removes them
mkdir -p "$WORK/tmp"
run_sec() {
  local d="$1"; shift
  OUT="$( (cd "$d" && env -u STEP -u SECTION -u OUT -u BODY -u BODY_SUM -u EXPECT -u ADOPT \
    TMPDIR="$WORK/tmp" "$@" \
    bash "$WORK/prd-section.sh" < /dev/null) 2>"$WORK/err")"; RC=$?
  ERR="$(cat "$WORK/err")"
}
# the block's bounds() imports fenceScanner from the project root
prd_lib() { mkdir -p "$1/.claude/lib" && cp "$ROOT/.claude/lib/backlog-check.mjs" "$ROOT/.claude/lib/yaml-subset.mjs" "$ROOT/.claude/lib/plan-owner.mjs" "$ROOT/.claude/lib/backlog-source.sh" "$1/.claude/lib/"; }
prd_copy() {  # prd_copy <legacy|new> → a scratch copy of the example, with the scanner
  local p; p="$(newdir prd)" || return 1
  cp -R "$ROOT/.claude/lib/tests/fixtures/prd-contract/$1/." "$p/" && prd_lib "$p" && printf '%s' "$p"
}
prd_hand() {  # prd_hand <printf format> → a project whose docs/PRD.md is that format's output
  local p; p="$(newdir prd)" || return 1
  mkdir -p "$p/docs" && prd_lib "$p" && printf "$1" > "$p/docs/PRD.md" && printf '%s' "$p"
}
# expect_after <prd> <n> <candidate> <out> — the file one write of §<n> must produce (examples only: no fences)
expect_after() {
  awk -v n="$2" -v cand="$3" '
    BEGIN { re = "^## " n "\\." }
    st == 0 { print; if ($0 ~ re) { st = 1; print ""; while ((getline l < cand) > 0) print l }; next }
    st == 1 { if ($0 ~ /^##?([ \t]|$)/) { st = 2; print ""; print }; next }
    { print }' "$1" > "$4"
}
cand() { printf '%s\n\n%s\n' "$2" "$OWN" > "$1"; }
placeholders() {  # §9 = the template blockquote, §10 = a lone pending line
  awk '
    /^## / { skip = 0 }
    /^## 9\./ { print; print ""; print "> Written by `/architect` as a digest of `docs/architecture.md`."
      print "> Until then: *pending `/architect`*."; print ""; skip = 1; next }
    /^## 10\./ { print; print ""; print "*pending `/architect`*"; print ""; skip = 1; next }
    !skip { print }' "$1/docs/PRD.md" > "$1/docs/PRD.md.tmp" && mv "$1/docs/PRD.md.tmp" "$1/docs/PRD.md"
}
sum_of() { cksum < "$1"; }
# write_cmp <dir> <n> <candidate> <body sum> <expect sum> [VAR=value…] — written, and exactly expect_after's file
write_cmp() {
  local d="$1" n="$2" c="$3" bs="$4" ex="$5"; shift 5
  expect_after "$d/docs/PRD.md" "$n" "$c" "$WORK/want" || return 1
  run_sec "$d" STEP=write SECTION="$n" BODY="$c" BODY_SUM="$bs" EXPECT="$ex" "$@"
  [ "$RC" -eq 0 ] && [ "$OUT" = "written: §$n" ] && cmp -s "$WORK/want" "$d/docs/PRD.md"
}
no_leftovers() { [ -z "$(find "$1/docs" -name '.PRD.md.*')" ] && [ ! -e "$1/docs/.architect.lock" ]; }
showed() { case "$OUT" in "section $1: $2 sum="*) return 0 ;; esac; return 1; }
# offered <n> — show printed the Keep / Replace offer as its second and last line
offered() {
  [ "$(printf '%s\n' "$OUT" | sed -n '2,$p')" = \
    "§$1 holds content /architect does not own: Keep (Recommended) / Replace with an /architect digest" ]
}
# previewed <n> <heading> <current body file> <candidate> — prepare printed its sum and the full preview block
previewed() {
  printf '%s\n' "$OUT" > "$WORK/got"
  { echo "candidate §$1 sum=$(sum_of "$4")"; printf 'PRD section: %s\n\nCURRENT:\n' "$2"; cat "$3"
    printf '\nPROPOSED:\n'; cat "$4"; printf '\nApply this update? (yes / no / edit)\n'; } > "$WORK/want-preview"
  [ "$RC" -eq 0 ] && cmp -s "$WORK/want-preview" "$WORK/got" && grep -qxF "PRD section: $2" "$WORK/got" \
    && grep -qxF 'CURRENT:' "$WORK/got" && grep -qxF 'PROPOSED:' "$WORK/got"
}

rc=1; PH=
if [ -s "$WORK/prd-section.sh" ] && P="$(prd_copy new)"; then
  placeholders "$P"; ok=0
  run_sec "$P" STEP=show SECTION=9 OUT="$WORK/n9"; showed 9 placeholder || ok=1
  run_sec "$P" STEP=show SECTION=10 OUT="$WORK/n10"; showed 10 placeholder || ok=1
  cand "$WORK/c9" 'Access: `BR-4` · payment data: `AD-3` · compliance: `BR-3`.'
  cand "$WORK/c10" 'No external API in slice 1; the card-provider exchange is `R-3`, its integration `AD-3`.'
  run_sec "$P" STEP=prepare SECTION=9 BODY="$WORK/c9"
  { previewed 9 '## 9. Security & Configuration' "$WORK/n9" "$WORK/c9" \
    && in_slice "$OUT" '> Until then: *pending `/architect`*.' && in_slice "$OUT" 'compliance: `BR-3`.'; } || ok=1
  run_sec "$P" STEP=prepare SECTION=10 BODY="$WORK/c10"
  { previewed 10 '## 10. API' "$WORK/n10" "$WORK/c10" && in_slice "$OUT" '*pending `/architect`*'; } || ok=1
  b9="$(sum_of "$WORK/c9")"; e9="$(sum_of "$WORK/n9")"; b10="$(sum_of "$WORK/c10")"; e10="$(sum_of "$WORK/n10")"
  write_cmp "$P" 9 "$WORK/c9" "$b9" "$e9" || ok=1
  write_cmp "$P" 10 "$WORK/c10" "$b10" "$e10" || ok=1
  run_sec "$P" STEP=show SECTION=9 OUT="$WORK/n9o"; showed 9 owned || ok=1
  run_sec "$P" STEP=show SECTION=10 OUT="$WORK/n10o"; showed 10 owned || ok=1
  grep -qF 'AD-3' "$P/docs/PRD.md" && no_leftovers "$P" || ok=1
  [ "$ok" -eq 0 ] && rc=0 && PH="$P"
fi
check $rc 'a placeholder §9 and §10 are proposed and written with the ownership line'

rc=1
if [ -s "$WORK/prd-section.sh" ] && [ -n "$PH" ]; then
  run_sec "$PH" STEP=show SECTION=9 OUT="$WORK/n9r"
  if showed 9 owned; then
    cand "$WORK/c9b" 'Access: `BR-4`.'
    run_sec "$PH" STEP=prepare SECTION=9 BODY="$WORK/c9b"
    previewed 9 '## 9. Security & Configuration' "$WORK/n9r" "$WORK/c9b" && in_slice "$OUT" "$OWN" \
      && in_slice "$OUT" 'compliance: `BR-3`.' && write_cmp "$PH" 9 "$WORK/c9b" "$(sum_of "$WORK/c9b")" "$(sum_of "$WORK/n9r")" \
      && grep -qF 'Access: `BR-4`.' "$PH/docs/PRD.md" && ! grep -qF 'compliance: `BR-3`.' "$PH/docs/PRD.md" && rc=0
  fi
fi
check $rc 'an owned section is rewritten'

rc=1
if [ -s "$WORK/prd-section.sh" ] && P="$(prd_copy legacy)" && Q="$(prd_copy new)"; then
  ok=0; LX="$ROOT/.claude/lib/tests/fixtures/prd-contract/legacy/docs/PRD.md"
  run_sec "$P" STEP=show SECTION=9 OUT="$WORK/l9"; { showed 9 other && offered 9; } || ok=1
  run_sec "$P" STEP=show SECTION=10 OUT="$WORK/l10"; { showed 10 other && offered 10; } || ok=1
  cand "$WORK/cl9" 'Access: `BR-4` · Legacy, no BR-n yet: "card data never reaches the product (`NFR-2`)".'
  run_sec "$P" STEP=prepare SECTION=9 BODY="$WORK/cl9"; [ "$RC" -eq 0 ] || ok=1
  run_sec "$P" STEP=write SECTION=9 BODY="$WORK/cl9" BODY_SUM="$(sum_of "$WORK/cl9")" EXPECT="$(sum_of "$WORK/l9")"
  { [ "$RC" -eq 3 ] && in_slice "$ERR" 'architect:prd-section: §9 holds content /architect does not own' \
    && cmp -s "$P/docs/PRD.md" "$LX"; } || ok=1
  run_sec "$Q" STEP=show SECTION=10 OUT="$WORK/q10"; showed 10 other || ok=1
  write_cmp "$P" 9 "$WORK/cl9" "$(sum_of "$WORK/cl9")" "$(sum_of "$WORK/l9")" ADOPT=yes || ok=1
  expect_after "$LX" 9 "$WORK/cl9" "$WORK/want-lx"; cmp -s "$WORK/want-lx" "$P/docs/PRD.md" || ok=1
  [ "$ok" -eq 0 ] && rc=0
fi
check $rc 'unmarked content is kept unless adopted'

rc=1
if [ -s "$WORK/prd-section.sh" ] \
  && P="$(prd_hand '## 9. Security & Configuration\n\n> Written by `/architect` as a digest of `docs/architecture.md`. Until then: *pending `/architect`*.\n> Only staff see orders.\n\n## 10. API\n\nx\n')" \
  && Q="$(prd_hand '## 9. Security & Configuration\n\n> Written by `/architect` as a digest of `docs/architecture.md` — only staff see orders. Until then: *pending `/architect`*.\n\n## 10. API\n')"; then
  ok=0
  run_sec "$P" STEP=show SECTION=9 OUT="$WORK/a9"; showed 9 other || ok=1
  cand "$WORK/ca9" 'Access: `BR-4`.'; cp "$P/docs/PRD.md" "$WORK/a9-before"
  run_sec "$P" STEP=write SECTION=9 BODY="$WORK/ca9" BODY_SUM="$(sum_of "$WORK/ca9")" EXPECT="$(sum_of "$WORK/a9")"
  { [ "$RC" -eq 3 ] && cmp -s "$WORK/a9-before" "$P/docs/PRD.md"; } || ok=1
  run_sec "$Q" STEP=show SECTION=9 OUT="$WORK/b9"; showed 9 other || ok=1
  [ "$ok" -eq 0 ] && rc=0
fi
check $rc 'the template placeholder with an appended line is other'

rc=1
if [ -s "$WORK/prd-section.sh" ] && P="$(prd_copy new)"; then
  placeholders "$P"; ok=0
  run_sec "$P" STEP=show SECTION=9 OUT="$WORK/s9"; e="$(sum_of "$WORK/s9")"
  cand "$WORK/cs9" 'Access: `BR-4` · payment data: `AD-3`.'
  run_sec "$P" STEP=prepare SECTION=9 BODY="$WORK/cs9"; bs="$(sum_of "$WORK/cs9")"
  cand "$WORK/cs9" 'Access: `BR-9`.'; cp "$P/docs/PRD.md" "$WORK/s-before"
  run_sec "$P" STEP=write SECTION=9 BODY="$WORK/cs9" BODY_SUM="$bs" EXPECT="$e"
  { [ "$RC" -eq 3 ] && in_slice "$ERR" 'the candidate changed since prepare' && cmp -s "$WORK/s-before" "$P/docs/PRD.md"; } || ok=1
  cand "$WORK/ct9" 'Access: `BR-4`.'
  run_sec "$P" STEP=prepare SECTION=9 BODY="$WORK/ct9"; bs="$(sum_of "$WORK/ct9")"
  replace_in "$P/docs/PRD.md" '/^## 9\./a\
a line added by hand'
  cp "$P/docs/PRD.md" "$WORK/s-edited"
  run_sec "$P" STEP=write SECTION=9 BODY="$WORK/ct9" BODY_SUM="$bs" EXPECT="$e"
  { [ "$RC" -eq 3 ] && in_slice "$ERR" '§9 changed since show' && cmp -s "$WORK/s-edited" "$P/docs/PRD.md"; } || ok=1
  no_leftovers "$P" || ok=1
  [ "$ok" -eq 0 ] && rc=0
fi
check $rc 'a stale preview or a swapped candidate is refused'

rc=1
if [ -s "$WORK/prd-section.sh" ] && P="$(prd_copy new)"; then
  placeholders "$P"; ok=0
  run_sec "$P" STEP=show SECTION=9 OUT="$WORK/v9"; e="$(sum_of "$WORK/v9")"; cp "$P/docs/PRD.md" "$WORK/v-before"
  printf 'one plain line\n' > "$WORK/bad1"
  cand "$WORK/bad2" 'Access: `BR-4`.'; printf '\n' >> "$WORK/bad2"
  printf 'Access.\n## x\n\n%s\n' "$OWN" > "$WORK/bad3"
  printf 'Access.\n```\n\n%s\n' "$OWN" > "$WORK/bad4"
  for spec in "bad1|last line is not" "bad2|last line is not" "bad3|holds a heading line" "bad4|holds a fence line"; do
    f="$WORK/${spec%%|*}"; msg="${spec#*|}"
    run_sec "$P" STEP=prepare SECTION=9 BODY="$f"
    { [ "$RC" -eq 3 ] && [ -z "$OUT" ] && in_slice "$ERR" "$msg"; } || ok=1
    run_sec "$P" STEP=write SECTION=9 BODY="$f" BODY_SUM="$(sum_of "$f")" EXPECT="$e"
    { [ "$RC" -eq 3 ] && cmp -s "$WORK/v-before" "$P/docs/PRD.md"; } || ok=1
  done
  no_leftovers "$P" || ok=1
  [ "$ok" -eq 0 ] && rc=0
fi
check $rc 'a candidate that is not a digest is refused'

rc=1
if [ -s "$WORK/prd-section.sh" ] && P="$(prd_hand '# T\n\n## 10. API\n\nx\n')" \
  && Q="$(prd_hand '# T\n\n## 9. A\n\nx\n\n## 9. B\n\ny\n')"; then
  ok=0
  for d in "$P" "$Q"; do
    h="$d.h9"
    run_sec "$d" STEP=show SECTION=9 OUT="$h"
    { [ "$RC" -eq 3 ] && in_slice "$ERR" "no single '## 9.' heading" && [ ! -e "$h" ]; } || ok=1
  done
  [ "$ok" -eq 0 ] && rc=0
fi
check $rc 'a missing or duplicated heading is refused'

rc=1
if [ -s "$WORK/prd-section.sh" ] && P="$(prd_copy new)" && Q="$(prd_copy new)" && R="$(newdir prd)"; then
  placeholders "$P"; placeholders "$Q"; ok=0
  run_sec "$Q" STEP=show SECTION=9 OUT="$WORK/y9"; e="$(sum_of "$WORK/y9")"
  cand "$WORK/cy9" 'Access: `BR-4`.'; bs="$(sum_of "$WORK/cy9")"
  mv "$P/docs/PRD.md" "$WORK/outside-prd.md"; ln -s "$WORK/outside-prd.md" "$P/docs/PRD.md"
  cp "$WORK/outside-prd.md" "$WORK/outside-before"
  run_sec "$P" STEP=show SECTION=9 OUT="$WORK/y9p"; { [ "$RC" -eq 3 ] && in_slice "$ERR" 'is a symlink'; } || ok=1
  run_sec "$P" STEP=write SECTION=9 BODY="$WORK/cy9" BODY_SUM="$bs" EXPECT="$e"
  { [ "$RC" -eq 3 ] && cmp -s "$WORK/outside-before" "$WORK/outside-prd.md"; } || ok=1
  mkdir -p "$WORK/outside-docs" && cp "$Q/docs/PRD.md" "$WORK/outside-docs/" && prd_lib "$R" \
    && ln -s "$WORK/outside-docs" "$R/docs" || ok=1
  run_sec "$R" STEP=show SECTION=9 OUT="$WORK/y9r"; [ "$RC" -eq 3 ] || ok=1
  cp "$Q/docs/PRD.md" "$WORK/q-before"
  run_sec "$Q" STEP=show SECTION=9 OUT="$Q/docs/PRD.md"
  { [ "$RC" -eq 3 ] && in_slice "$ERR" 'OUT must be a new file' && cmp -s "$WORK/q-before" "$Q/docs/PRD.md"; } || ok=1
  mkdir "$Q/docs/.architect.lock"
  run_sec "$Q" STEP=write SECTION=9 BODY="$WORK/cy9" BODY_SUM="$bs" EXPECT="$e"
  { [ "$RC" -eq 3 ] && in_slice "$ERR" 'another write is running' && cmp -s "$WORK/q-before" "$Q/docs/PRD.md"; } || ok=1
  rmdir "$Q/docs/.architect.lock"
  write_cmp "$Q" 9 "$WORK/cy9" "$bs" "$e" && no_leftovers "$Q" || ok=1
  [ "$ok" -eq 0 ] && rc=0
fi
check $rc 'a symlinked docs or PRD, an existing OUT and a held lock are refused'

rc=1
if [ -s "$WORK/prd-section.sh" ] \
  && P="$(prd_hand '# T\n\n```\n## 9. fake\n```\n\n## 9. Security & Configuration\n\nold\n\n```\n## inner\n```\n\nSource of truth: docs/architecture.md\n\n## 10. API\n\nz')"; then
  ok=0
  run_sec "$P" STEP=show SECTION=9 OUT="$WORK/f9"; { showed 9 owned && grep -qF '## inner' "$WORK/f9"; } || ok=1
  cand "$WORK/cf9" 'new body'
  printf '# T\n\n```\n## 9. fake\n```\n\n## 9. Security & Configuration\n\nnew body\n\nSource of truth: docs/architecture.md\n\n## 10. API\n\nz' > "$WORK/f-want"
  run_sec "$P" STEP=write SECTION=9 BODY="$WORK/cf9" BODY_SUM="$(sum_of "$WORK/cf9")" EXPECT="$(sum_of "$WORK/f9")"
  { [ "$RC" -eq 0 ] && cmp -s "$WORK/f-want" "$P/docs/PRD.md" && ! grep -qF '## inner' "$P/docs/PRD.md" \
    && ! grep -qx 'old' "$P/docs/PRD.md" && grep -qx '## 9. fake' "$P/docs/PRD.md" \
    && [ "$(tail -c 1 "$P/docs/PRD.md")" = z ]; } || ok=1
  # an inline triple backtick is not a fence
  Q="$(prd_hand '# T\n\n## 9. S\n\n```x``` inline\n\n## 10. API\n\nkeep10\n')" || ok=1
  run_sec "$Q" STEP=show SECTION=9 OUT="$WORK/f9q"; { [ "$RC" -eq 0 ] && ! grep -qF keep10 "$WORK/f9q"; } || ok=1
  # CRLF line endings
  Q="$(prd_hand '# T\r\n\r\n## 9. S\r\n\r\n```\r\n## x\r\n```\r\n\r\n## 10. API\r\n\r\nk\r\n')" || ok=1
  run_sec "$Q" STEP=show SECTION=9 OUT="$WORK/f9c"
  { [ "$RC" -eq 0 ] && grep -qF '## x' "$WORK/f9c" && ! grep -qF '## 10.' "$WORK/f9c"; } || ok=1
  # no scanner in the project
  Q="$(newdir prd)" && mkdir -p "$Q/docs" && printf '# T\n\n## 9. S\n\nx\n' > "$Q/docs/PRD.md" || ok=1
  run_sec "$Q" STEP=show SECTION=9 OUT="$WORK/f9n"
  { [ "$RC" -ne 0 ] && in_slice "$ERR" 'cannot scan docs/PRD.md' && [ ! -e "$WORK/f9n" ]; } || ok=1
  # a four-backtick fence wrapping a three-backtick line
  Q="$(prd_hand '# T\n\n## 9. S\n\n````\n```\nx\n````\n\nSource of truth: docs/architecture.md\n\n## 10. API\n\nkeep10\n\nSource of truth: docs/architecture.md\n')" || ok=1
  run_sec "$Q" STEP=show SECTION=9 OUT="$WORK/f9f"; { showed 9 owned && ! grep -qF keep10 "$WORK/f9f"; } || ok=1
  run_sec "$Q" STEP=write SECTION=9 BODY="$WORK/cf9" BODY_SUM="$(sum_of "$WORK/cf9")" EXPECT="$(sum_of "$WORK/f9f")"
  { [ "$RC" -eq 0 ] && grep -qx '## 10. API' "$Q/docs/PRD.md" && grep -qx keep10 "$Q/docs/PRD.md"; } || ok=1
  run_sec "$Q" STEP=show SECTION=10 OUT="$WORK/f10f"; showed 10 owned || ok=1
  [ "$ok" -eq 0 ] && rc=0
fi
check $rc 'section bounds ignore headings inside fences'

rc=1
if [ -s "$WORK/prd-section.sh" ] && P="$(prd_copy new)" && Q="$(prd_copy new)"; then
  ok=0; cand "$WORK/cm9" 'Access: `BR-4`.'
  for spec in "$P|600|-rw-------" "$Q|444|-r--r--r--"; do
    d="${spec%%|*}"; rest="${spec#*|}"; mode="${rest%%|*}"; want="${rest#*|}"
    placeholders "$d"; chmod "$mode" "$d/docs/PRD.md"
    run_sec "$d" STEP=show SECTION=9 OUT="$WORK/m9-$mode"
    write_cmp "$d" 9 "$WORK/cm9" "$(sum_of "$WORK/cm9")" "$(sum_of "$WORK/m9-$mode")" || ok=1
    [ "$(ls -l "$d/docs/PRD.md" | cut -c1-10)" = "$want" ] && no_leftovers "$d" || ok=1
  done
  [ "$ok" -eq 0 ] && rc=0
fi
check $rc "a write keeps the PRD's mode"

rc=1
if [ -s "$WORK/prd-section.sh" ] \
  && P="$(prd_hand '# T\n\n## 9. S\n\nold\n\nSource of truth: docs/architecture.md\n\n##\t10. API\n\nkeep10\n\nSource of truth: docs/architecture.md\n')"; then
  tail_from() { awk 'index($0, "##\t10.") == 1 { a = 1 } a' "$1"; }
  tail_from "$P/docs/PRD.md" > "$WORK/t-before"
  run_sec "$P" STEP=show SECTION=9 OUT="$WORK/t9"
  if showed 9 owned && ! grep -qF keep10 "$WORK/t9"; then
    cand "$WORK/ct9b" 'Access: `BR-4`.'
    run_sec "$P" STEP=write SECTION=9 BODY="$WORK/ct9b" BODY_SUM="$(sum_of "$WORK/ct9b")" EXPECT="$(sum_of "$WORK/t9")"
    tail_from "$P/docs/PRD.md" > "$WORK/t-after"
    [ "$RC" -eq 0 ] && [ -s "$WORK/t-before" ] && cmp -s "$WORK/t-before" "$WORK/t-after" && rc=0
  fi
fi
check $rc 'a heading with a tab ends the section'

rc=1
if [ -s "$WORK/prd-section.sh" ] \
  && P="$(prd_hand '## 9. Security & Configuration\n\n> Written by `/architect` as a digest of `docs/architecture-md`. Until then: *pending `/architect`*.\n\n## 10. API\n')"; then
  run_sec "$P" STEP=show SECTION=9 OUT="$WORK/o9"; showed 9 other && rc=0
fi
check $rc 'a placeholder with another path is other'

rc=1
if [ -s "$WORK/prd-section.sh" ] && P="$(prd_copy new)" && Q="$(prd_copy new)" \
  && mkdir -p "$WORK/shim-awk" "$WORK/shim-node" && REALNODE="$(command -v node)"; then
  ok=0; cand "$WORK/cc9" 'Access: `BR-4`.'
  printf '#!/bin/sh\nexit 2\n' > "$WORK/shim-awk/awk"
  printf '#!/bin/sh\ncase "$*" in *chmodSync*) printf %s >> docs/PRD.md ;; esac\nexec %s "$@"\n' \
    "'appended by a concurrent editor\\n'" "'$REALNODE'" > "$WORK/shim-node/node"
  chmod +x "$WORK/shim-awk/awk" "$WORK/shim-node/node"
  placeholders "$P"; run_sec "$P" STEP=show SECTION=9 OUT="$WORK/k9"; cp "$P/docs/PRD.md" "$WORK/k-before"
  run_sec "$P" STEP=write SECTION=9 BODY="$WORK/cc9" BODY_SUM="$(sum_of "$WORK/cc9")" EXPECT="$(sum_of "$WORK/k9")" \
    PATH="$WORK/shim-awk:$PATH"
  { [ "$RC" -ne 0 ] && in_slice "$ERR" 'cannot classify §9' && cmp -s "$WORK/k-before" "$P/docs/PRD.md" \
    && no_leftovers "$P"; } || ok=1
  placeholders "$Q"; run_sec "$Q" STEP=show SECTION=9 OUT="$WORK/j9"
  run_sec "$Q" STEP=write SECTION=9 BODY="$WORK/cc9" BODY_SUM="$(sum_of "$WORK/cc9")" EXPECT="$(sum_of "$WORK/j9")" \
    PATH="$WORK/shim-node:$PATH"
  { [ "$RC" -eq 3 ] && in_slice "$ERR" 'changed during the write' \
    && grep -qx 'appended by a concurrent editor' "$Q/docs/PRD.md" && ! grep -qF 'Access: `BR-4`.' "$Q/docs/PRD.md" \
    && no_leftovers "$Q"; } || ok=1
  [ "$ok" -eq 0 ] && rc=0
fi
check $rc 'a classifier failure or a concurrent change writes nothing'

for f in "${FAILS[@]+"${FAILS[@]}"}"; do echo "FAIL [$f]"; done
[ "${#FAILS[@]}" -eq 0 ] || exit 1
echo "architect-contract-test: OK ($NC checks)"
