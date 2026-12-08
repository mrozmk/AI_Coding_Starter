#!/usr/bin/env bash
# Offline contract test of the /discover ↔ /architect split (Operator decisions 2026-12-06):
# /discover is business analysis only — no measurable goal, stakeholder, quality, time, budget,
# priority or infrastructure question comes back on any surface that asks or demands an answer
# (the question bank, the coverage criteria per cell, both Definition of Ready copies, Gate G1,
# every line that says "ask"), a record that routes a topic to /architect or says it is never
# asked excepted (a marker inside its `→ feeds:` target does not count); and the design intake runs
# before the first interview question, a question being known by its AskUserQuestion, Recommended
# or `options **` mark (a prose ask with none of them is not seen). Text checks on the real texts and on scratch copies with one removed prompt put back
# (fixtures/discover-split/removed.md); prints `ok: <label>` per case.
#
# Usage: bash .claude/lib/tests/discover-split-contract-test.sh [root]   (default: this checkout)
set -u
ROOT="$(cd "${1:-$(dirname "$0")/../../..}" && pwd)" || exit 2

DM=.claude/commands/discover.md
QB=.claude/skills/discover/question-bank.md
CV=.claude/skills/discover/coverage.md
DT=.claude/skills/discover/discovery-template.md
FX=.claude/lib/tests/fixtures/discover-split/removed.md
FAILS=()
NC=0
check() {  # check <rc> <label>
  NC=$((NC + 1))
  if [ "$1" -eq 0 ]; then echo "ok: $2"; else FAILS+=("$2"); fi
}
has() { [ -f "$ROOT/$1" ] && grep -qF -- "$2" "$ROOT/$1"; }
lt() { [ -n "$1" ] && [ -n "$2" ] && [ "$1" -lt "$2" ]; }
# line_pre <path> <prefix> — the number of the first line starting with the prefix
line_pre() { awk -v p="$2" 'index($0, p) == 1 { print NR; exit }' "$1" 2>/dev/null; }
WORK="$(mktemp -d "${TMPDIR:-/tmp}/discover-split-contract.XXXXXX")" && [ -n "$WORK" ] && [ -d "$WORK" ] || exit 2
trap 'rm -rf "$WORK"' EXIT

# --- the scanner ----------------------------------------------------------------------------------
# Records are `<line>\t<text>`. blocks <path> <from prefix|''> <to prefix|''> <start ERE> <para|indent|all>:
# inside the range, a record starts at a start line and takes the following lines (a blank line
# ends it; `indent` also ends it at a line not starting with a space), joined with one space;
# `all` is `para` where the first line after a blank line starts a record too, so no paragraph of
# the range (a bullet, plain prose) goes unscanned.
blocks() {
  awk -v from="$2" -v to="$3" -v st="$4" -v cm="$5" '
    function flush() { if (rec != "") print rl "\t" rec; rec = "" }
    BEGIN { on = (from == "") }
    !on { if (index($0, from) == 1) on = 1; next }
    to != "" && index($0, to) == 1 { exit }
    $0 ~ st || (cm == "all" && rec == "" && $0 != "") { flush(); rl = NR; rec = $0; next }
    rec != "" && $0 != "" && (cm != "indent" || $0 ~ /^ /) { sub(/^ +/, ""); rec = rec " " $0; next }
    { flush() }
    END { flush() }' "$1" 2>/dev/null
}
# cells <path> — coverage.md §1: each cell of each category row its own record, so a marker in one
# cell (row 4's `Produces` names /architect) never excuses another.
cells() {
  awk '!on { if (index($0, "## 1. ") == 1) on = 1; next }
    index($0, "## 2. ") == 1 { exit }
    /^\| [0-9]/ { s = $0; sub(/^\| /, "", s); sub(/ \|$/, "", s); n = split(s, c, / \| /)
      for (i = 1; i <= n; i++) print NR "\t" c[i] }' "$1" 2>/dev/null
}
asks() {
  awk '{ l = tolower($0) } l ~ /(^|[^a-z])ask(s|ed|ing)?([^a-z]|$)/ || l ~ /askuserquestion/ { print NR "\t" $0 }' "$1" 2>/dev/null
}
tag() { awk -v s="$1" '{ print s "\t" $0 }'; }
# start EREs reach awk through -v, which eats backslashes: bracket expressions only
BANK_ST='^([0-9]+[.] |[*][*]Q0|#|[|] |[*][*]Gate G1[*][*])'
DOR_ST='^- [[][ x][]] '
# records <root> — every prompt surface, `<surface>\t<line>\t<text>`
records() {
  blocks "$1/$QB" '## Tier 0' '## Walkthrough' "$BANK_ST" all | tag bank
  cells "$1/$CV" | tag coverage
  blocks "$1/$CV" '## 4. ' '## 5. ' "$DOR_ST" indent | tag dor
  blocks "$1/$DT" '## Definition of Ready' '' "$DOR_ST" indent | tag dor-copy
  blocks "$1/$DM" '' '' '^[*][*]Gate G1:[*][*]' para | tag gate
  for f in "$DM" "$CV" "$QB"; do asks "$1/$f" | tag "ask@$f"; done
}
# BSD awk has no \b: every word boundary is spelled out
B='(^|[^a-z])'
E='([^a-z]|$)'
# one line per topic — goal, stakeholder, budget, time, priority, quality, infrastructure — with its
# synonyms, so a removed prompt re-added in new words still hits
TOPIC="(^|[^-a-z])goals?$E|success|metric|measurable|${B}kpi|g-(n|[0-9])|objective|target value"
TOPIC="$TOPIC|stakeholder|who pays|approves it|decision owner|decision rights|sign.?off|signs off"
TOPIC="$TOPIC|money|budget|appetite|pricing|${B}costs?$E|headcount|${B}spend|${B}fund(s|ed|ing)?$E|per month|per year"
TOPIC="$TOPIC|deadline|by when|why now|timeline|launch date|how much time|${B}dates?$E|go.?live|be live|milestone"
TOPIC="$TOPIC|priorit|must.?/.?later|must-have|nice-to-have|cut order|cut first|gives first|moscow|matters? most|most important"
TOPIC="$TOPIC|qualit|nfr|25010|performance|uptime|availability|latency|response time|${B}slas?$E|${B}rpo$E|${B}rto$E|how fast|${B}speed$E"
TOPIC="$TOPIC|infrastructure|hosting|cloud|server|deploy|environment|platform|vendor|sandbox|on.?prem|data cent|datacent"
MARK='/architect|handoff notes|never asked|not asked|outside discovery|not discovery'
# scan <root> — every record naming a removed topic, unchanged (`<surface>\t<line>\t<text>`), nothing
# else; a routing marker counts only outside the record's `→ feeds:` target
scan() {
  records "$1" | awk -F '\t' -v t="$TOPIC" -v m="$MARK" '
    { l = tolower($3); x = l; p = index(x, "→ feeds:")
      if (p) { r = substr(x, p); q = index(r, "`"); x = substr(x, 1, p - 1) (q ? substr(r, q) : "") } }
    l ~ t && x !~ m'
}

# --- fixture blocks and scratch copies ------------------------------------------------------------
# split_fixture — $WORK/fx/<section>/<n>, one file per block of removed.md
split_fixture() {
  awk -v d="$WORK/fx" '
    /^## / { if (out != "") close(out); sec = substr($0, 4); n = 1; cur = 0; system("mkdir -p \"" d "/" sec "\""); next }
    sec == "" { next }
    $0 == "" { if (cur) { close(out); n++ }; cur = 0; next }
    { out = d "/" sec "/" n; print >> out; cur = 1 }' "$ROOT/$FX"
}
# mutated <name> — a scratch root with copies of the four texts; prints its path
mutated() {
  local d="$WORK/m/$1" f
  for f in "$DM" "$QB" "$CV" "$DT"; do mkdir -p "$d/$(dirname "$f")" && cp "$ROOT/$f" "$d/$f"; done
  printf '%s' "$d"
}
# put <path> <prefix> <before|after|replace> <block file> — at the first line starting with the prefix
put() {
  awk -v p="$2" -v w="$3" -v b="$4" '
    function blk(  l) { while ((getline l < b) > 0) print l; close(b) }
    !d && index($0, p) == 1 { d = 1; if (w == "before") blk(); if (w != "replace") print; if (w != "before") blk(); next }
    { print }' "$1" > "$1.tmp" && mv "$1.tmp" "$1"
}
# cut_range <path> <start prefix> <end prefix> <out> — moves the lines from the start line up to
# (not including) the end line into <out>; with an empty end prefix only the start line
cut_range() {
  awk -v s="$2" -v e="$3" -v o="$4" '
    !d && !in_r && index($0, s) == 1 { in_r = 1 }
    in_r && e != "" && index($0, e) == 1 { in_r = 0; d = 1 }
    in_r { print > o; if (e == "") { in_r = 0; d = 1 }; next }
    { print }' "$1" > "$1.tmp" && mv "$1.tmp" "$1"
}
lines_of() { wc -l < "$1" | tr -d ' '; }

# --- files ----------------------------------------------------------------------------------------
for f in "$DM" "$QB" "$CV" "$DT" "$FX"; do
  [ -f "$ROOT/$f" ]; check $? "file present: $f"
done

# --- the surfaces are not empty -------------------------------------------------------------------
REC="$(records "$ROOT")"
rc=1
nb="$(printf '%s\n' "$REC" | awk -F '\t' '$1 == "bank" && $3 ~ /^[0-9]+\. \*\*/' | grep -c .)"
nf="$(printf '%s\n' "$REC" | awk -F '\t' '$1 == "bank" && $3 ~ /^[0-9]+\. \*\*/ && index($3, "→ feeds:") == 0' | grep -c .)"
nq="$(printf '%s\n' "$REC" | awk -F '\t' '$1 == "bank" && $3 ~ /^\*\*Q0/' | grep -c .)"
nr="$(cells "$ROOT/$CV" | cut -f1 | sort -u | grep -c .)"
nd="$(printf '%s\n' "$REC" | awk -F '\t' '$1 == "dor"' | grep -c .)"
nc="$(printf '%s\n' "$REC" | awk -F '\t' '$1 == "dor-copy"' | grep -c .)"
ng="$(printf '%s\n' "$REC" | awk -F '\t' '$1 == "gate" && $3 != ""' | grep -c .)"
[ "$nb" -ge 20 ] && [ "$nf" = 0 ] && [ "$nq" = 1 ] && [ "$nr" = 8 ] && [ "$nd" -ge 10 ] && [ "$nc" -ge 10 ] \
  && [ "$ng" -ge 1 ] && rc=0
[ "$rc" = 0 ] || echo "  surfaces: bank entries $nb (without → feeds: $nf), Q0 $nq, coverage rows $nr, dor $nd, dor-copy $nc, gate $ng"
check $rc 'the scanner sees every prompt surface'

# --- the scan on the real texts -------------------------------------------------------------------
HITS="$(scan "$ROOT")"
rc=0
if [ -n "$HITS" ]; then rc=1; printf '%s\n' "$HITS" | awk -F '\t' '{ print "  hit: " $1 ":" $2 ": " $3 }'; fi
check $rc 'no removed-topic prompt on the discover prompt surfaces'

has "$DM" '**Gate G1:** *problem* and the *must-work scenario* are Clear.' \
  && has "$QB" 'problem and the must-work scenario are *Clear*'
check $? 'gate G1 asks only for the problem and the must-work scenario'

# --- negatives: one removed prompt put back -------------------------------------------------------
split_fixture
# expect_hit <root> <surface> <from> <to> <word|''> <what> — the scan of the copy has a hit on that
# surface starting in the line range (and holding the word, when one is given)
expect_hit() {
  scan "$1" | awk -F '\t' -v s="$2" -v a="$3" -v b="$4" -v w="$5" '
    $1 == s && $2 + 0 >= a + 0 && $2 + 0 <= b + 0 && (w == "" || index($3, w)) { f = 1 } END { exit !f }' \
    && return 0
  echo "  no hit for: $6"
  return 1
}

rc=0
for b in "$WORK"/fx/bank/*; do
  d="$(mutated "bank-$(basename "$b")")"
  at="$(line_pre "$d/$QB" '**Gate G1**')"
  put "$d/$QB" '**Gate G1**' before "$b"
  expect_hit "$d" bank "$at" "$((at + $(lines_of "$b") - 1))" '' "bank block $(basename "$b")" || rc=1
done
# a plain numbered question with no blank line after an entry that names a marker (Tier 0 item 3
# says "never asked"), so only its own record can carry the hit
d="$(mutated bank-adjacent)"
at="$(awk 'index($0, "3. **The one end-to-end scenario that must work.**") == 1 { f = 1 } f && $0 == "" { print NR; exit }' "$d/$QB")"
awk -v n="$at" 'NR == n { print "4. What budget is fixed for slice 1?" } { print }' "$d/$QB" > "$d/$QB.tmp" \
  && mv "$d/$QB.tmp" "$d/$QB"
expect_hit "$d" bank "$at" "$at" '' 'a plain numbered question right after an exempt entry' || rc=1
check $rc 'a removed question re-added to the bank turns the scan red'

rc=0
for b in "$WORK"/fx/coverage/*; do
  d="$(mutated "coverage-$(basename "$b")")"
  at="$(line_pre "$d/$CV" '| 8 | ')"
  put "$d/$CV" '| 8 | ' after "$b"
  expect_hit "$d" coverage "$((at + 1))" "$((at + 1))" '' "coverage row $(basename "$b")" || rc=1
done
d="$(mutated coverage-sla)"
at="$(line_pre "$d/$CV" '| 4 ★ | ')"
awk -v n="$at" 'NR == n { sub(/the flow step and/, "the flow step, its SLA and") } { print }' "$d/$CV" > "$d/$CV.tmp" \
  && mv "$d/$CV.tmp" "$d/$CV"
expect_hit "$d" coverage "$at" "$at" SLA 'an SLA in the Clear cell of row 4' || rc=1
check $rc 'a removed coverage row or a topic in a coverage criterion turns the scan red'

rc=0
for b in "$WORK"/fx/dor/*; do
  for pair in "dor:$CV" "dor-copy:$DT"; do
    s="${pair%%:*}" f="${pair#*:}"
    d="$(mutated "$s-$(basename "$b")")"
    at="$(line_pre "$d/$f" '- [ ] No critical category')"
    put "$d/$f" '- [ ] No critical category' before "$b"
    expect_hit "$d" "$s" "$at" "$((at + $(lines_of "$b") - 1))" '' "$s item $(basename "$b")" || rc=1
  done
done
check $rc 'a removed DoR item re-added to either copy turns the scan red'

rc=0
d="$(mutated gate)"
at="$(line_pre "$d/$DM" '**Gate G1:**')"
put "$d/$DM" '**Gate G1:**' replace "$WORK/fx/gate/1"
expect_hit "$d" gate "$at" "$at" '' 'the old gate G1' || rc=1
d="$(mutated ask)"
at="$(line_pre "$d/$DM" '## Phase 1 — Frame (Tier 0)')"
put "$d/$DM" '## Phase 1 — Frame (Tier 0)' after "$WORK/fx/ask/1"
expect_hit "$d" "ask@$DM" "$((at + 1))" "$((at + 1))" '' 'a topic ask line' || rc=1
check $rc 'the old gate G1 or a topic ask line turns the scan red'

# --- the design intake comes first ----------------------------------------------------------------
# order_ok <root> — in discover.md the design intake (the design-inventory run of Phase 0 step 2,
# steps 2a and 7) precedes every interview question, and Import mode runs it before its coverage
# scan and asks nothing before it
order_ok() {
  local f="$1/$DM" p0 inv s2a dp s7 p1 q h1 h2 h3 im id ic
  p0="$(line_pre "$f" '## Phase 0 — Intake')"
  inv="$(line_pre "$f" '   2. run the design-inventory block')"
  s2a="$(line_pre "$f" '2a. **Read the designs** — still no question')"
  dp="$(line_pre "$f" '**Derivation printout')"
  s7="$(line_pre "$f" '7. **Designs: the questions and the stops**')"
  p1="$(line_pre "$f" '## Phase 1 — Frame (Tier 0)')"
  lt "$p0" "$inv" && lt "$inv" "$s2a" && lt "$s2a" "$dp" && lt "$dp" "$s7" && lt "$s7" "$p1" || return 1
  grep -qxF 'Steps 1–6 ask nothing; step 7 may ask the design questions.' "$f" || return 1
  h1="$(line_pre "$f" '   2. **Has UI, and the classified inventory')"
  h2="$(line_pre "$f" '      - **none — design first with /design-ui**')"
  h3="$(grep -nF 'options **accept all listed**' "$f" | head -n 1 | cut -d: -f1)"
  for q in "$h1" "$h2" "$h3"; do lt "$s7" "$q" && lt "$q" "$p1" || return 1; done
  sed -n "$p0,$((s7 - 1))p" "$f" | grep -qF -e 'AskUserQuestion' -e 'Recommended' -e 'options **' && return 1
  im="$(line_pre "$f" '### Import mode')"
  id="$(line_pre "$f" '- **Designs:** the design intake runs as in Phase 0')"
  ic="$(line_pre "$f" '- Then run the **same coverage scan**')"
  lt "$im" "$id" && lt "$id" "$ic" || return 1
  ! sed -n "$im,$((id - 1))p" "$f" | grep -qF -e 'AskUserQuestion' -e 'Recommended' -e 'options **'
}
order_ok "$ROOT"
check $? 'the design intake precedes the first interview question'

rc=0
d="$(mutated order-a)"
cut_range "$d/$DM" '   2. **Has UI, and the classified inventory' '      The answers:' "$WORK/order-a.blk"
put "$d/$DM" '2a. **Read the designs**' before "$WORK/order-a.blk"
order_ok "$d" && { echo '  still ok: the design question moved before step 2a'; rc=1; }
d="$(mutated order-b)"
printf '%s\n' '   Ask the owner which screens matter first (AskUserQuestion).' > "$WORK/order-b.blk"
put "$d/$DM" '2. **Ingest the sources**' before "$WORK/order-b.blk"
order_ok "$d" && { echo '  still ok: a question after step 1'; rc=1; }
d="$(mutated order-c)"
cut_range "$d/$DM" '- **Designs:** the design intake runs as in Phase 0' '' "$WORK/order-c.blk"
put "$d/$DM" '### Fault-line mode' before "$WORK/order-c.blk"
order_ok "$d" && { echo '  still ok: the Import mode design intake moved after its coverage scan'; rc=1; }
d="$(mutated order-d)"
printf '%s\n' '- Ask the owner which business flow matters first (AskUserQuestion).' > "$WORK/order-d.blk"
put "$d/$DM" '- **Designs:** the design intake runs as in Phase 0' before "$WORK/order-d.blk"
order_ok "$d" && { echo '  still ok: an Import mode question before its design intake'; rc=1; }
d="$(mutated order-e)"
cut_range "$d/$DM" '   2. run the design-inventory block' '   3. run the run-record block' "$WORK/order-e.blk"
put "$d/$DM" '## Phase 1 — Frame (Tier 0)' before "$WORK/order-e.blk"
order_ok "$d" && { echo '  still ok: the design inventory run moved after the design questions'; rc=1; }
check $rc 'a question moved before the design intake turns the order check red'

for f in "${FAILS[@]+"${FAILS[@]}"}"; do echo "FAIL [$f]"; done
[ "${#FAILS[@]}" -eq 0 ] || exit 1
echo "discover-split-contract-test: OK ($NC checks)"
