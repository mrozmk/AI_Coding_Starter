#!/usr/bin/env bash
# Offline contract test of the PRD shape and trace contract (.claude/skills/discover/prd-contract.md):
# its ten sections and key rules, the pointer above both template skeletons, and the two example
# projects under fixtures/prd-contract/ — both pass backlog-check.mjs; the new one carries no goal,
# stakeholder map or PRD quality row, its R-n trace discovery flows and rules, its qualities live
# under ## Qualities of a reviewed architecture and its stories pair each critical activity with the
# R-n that traces it; two negative copies make the checker fail. Cases 17–23 run the checker and BA
# priming on scratch copies for the qualities half (one definition per NFR-n, the citing map, one
# NFR sequence, --next-ids without a backlog) and the typed --impact edges. The §9 enforcement rows
# name existing checker and priming functions, never a checker line number. Cases 24–26 read the
# /discover template skeletons: the PRD one is the v2 shape and its §9/§10 classify `placeholder`
# under /architect's `# architect:prd-section` block; the discovery one carries the handoff notes.
# Cases 27–39 (#513) run /discover's extracted `# discover:runs` block on scratch projects (the run
# delta, the derivation printout, the run-line append) and read the question gate's
# texts (coverage.md §6 on every question path, Q0 printed, the round-record shapes, rubric C1).
# Cases 40–47 and 43a (#514) run the extracted `# discover:designs` block on scratch git repos (the
# design inventory, its links, recorded link rows, ADD_TO, EXTRA / DIR, the hashes in the run delta);
# cases 48–57 read the design intake texts (render rule, a text document is no design, the design
# question, continuing without one, the brief, ## Designs, S1, the order).
# Text checks and checker runs only; slices fail closed. Prints `ok: <label>` per case.
#
# Usage: bash .claude/lib/tests/prd-contract-test.sh [root]   (default: this checkout)
set -u
# Always absolute: case 13a builds a file:// URL from it.
ROOT="$(cd "${1:-$(dirname "$0")/../../..}" && pwd)" || exit 2

CT=.claude/skills/discover/prd-contract.md
PT=.claude/skills/discover/prd-template.md
DT=.claude/skills/discover/discovery-template.md
DM=.claude/commands/discover.md
CV=.claude/skills/discover/coverage.md
QB=.claude/skills/discover/question-bank.md
RB=.claude/skills/discover/prd-rubric.md
SC=.claude/agents/start-critic.md
AR=.claude/commands/architect.md
AT=.claude/skills/architect/architecture-template.md
BC=.claude/lib/backlog-check.mjs
PB=.claude/lib/prime-ba.mjs
DB=.claude/skills/discover/design-brief-template.md
DU=.claude/skills/design-ui/SKILL.md
GS=.claude/commands/setup/start.md
GD=.claude/docs/guide.md
FX=.claude/lib/tests/fixtures/prd-contract
L=$FX/legacy
N=$FX/new
EXAMPLE_FILES=".agents/sources/bakery-brief.md docs/PRD.md docs/discovery.md docs/architecture.md .agents/backlog.md .agents/backlog/E1-pre-orders.md"
FAILS=()
NC=0
check() {  # check <rc> <label>
  NC=$((NC + 1))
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
# slice_to_next <file> <heading> — the lines after a whole-line heading up to the next `## ` line.
slice_to_next() {
  awk -v s="$2" 'a && /^## / { exit } a { print } !a && $0 == s { a = 1 }' "$1"
}
in_slice() { printf '%s' "$1" | grep -qF -- "$2"; }
in_slice_i() { printf '%s' "$1" | grep -qiF -- "$2"; }
count_lines() { printf '%s\n' "$1" | grep -cF -- "$2"; }
# One scratch root for every negative copy, removed on exit.
WORK="$(mktemp -d "${TMPDIR:-/tmp}/prd-contract.XXXXXX")" && [ -n "$WORK" ] && [ -d "$WORK" ] || exit 2
trap 'rm -rf "$WORK"' EXIT
# scratch_copy <src> <name> — a copy of an example under $WORK/<name>; prints its path, non-zero on
# any failure.
scratch_copy() {
  mkdir "$WORK/$2" && cp -R "$1/." "$WORK/$2/" || return 1
  printf '%s' "$WORK/$2"
}
# traces(line) — the contract §5 `Traces:` field of a line: the text after `Traces: ` up to the next
# ` · ` or the end of the line; empty when the line has none. Prepended to every awk program below.
AWK_TRACES='function traces(line,   i, t, j) {
  i = index(line, "Traces: "); if (!i) return ""
  t = substr(line, i + 8); j = index(t, " · "); return j ? substr(t, 1, j - 1) : t
}'
# replace_in <file> <sed expression> — an edit through a temp file (no sed -i).
replace_in() { sed "$2" "$1" > "$1.tmp" && mv "$1.tmp" "$1"; }

# --- 1. files -------------------------------------------------------------------------------------
for f in "$CT" "$FX/README.md"; do
  [ -f "$ROOT/$f" ]; check $? "file present: $f"
done
for ex in "$L" "$N"; do
  for f in $EXAMPLE_FILES; do
    [ -f "$ROOT/$ex/$f" ]; check $? "file present: $ex/$f"
  done
done

# --- 2–6. contract text ---------------------------------------------------------------------------
rc=0
for h in '## 1. Scope and status' '## 2. Reading a PRD' '## 3. Legacy shape (v1)' '## 4. New shape (v2)' \
  '## 5. Requirement traces' '## 6. Backlog traces' '## 7. Qualities' '## 8. Discovery handoff' \
  '## 9. Enforcement' '## 10. Example projects'; do
  grep -qxF -- "$h" "$ROOT/$CT" 2>/dev/null || rc=1
done
check $rc 'contract file carries its ten sections'

C3="$(slice "$ROOT/$CT" '## 3. Legacy shape (v1)' '## 4. New shape (v2)' 2>/dev/null)"
C4="$(slice "$ROOT/$CT" '## 4. New shape (v2)' '## 5. Requirement traces' 2>/dev/null)"
C5="$(slice "$ROOT/$CT" '## 5. Requirement traces' '## 6. Backlog traces' 2>/dev/null)"
C6="$(slice "$ROOT/$CT" '## 6. Backlog traces' '## 7. Qualities' 2>/dev/null)"
C7="$(slice "$ROOT/$CT" '## 7. Qualities' '## 8. Discovery handoff' 2>/dev/null)"
C8="$(slice "$ROOT/$CT" '## 8. Discovery handoff' '## 9. Enforcement' 2>/dev/null)"
N6="$(slice_to_next "$ROOT/$N/docs/PRD.md" '## 6. Non-functional requirements' 2>/dev/null)"

{ in_slice "$C3" '## 2. Goals' && in_slice "$C3" '## 3. Users & stakeholders' && in_slice "$C3" 'Traces: G-n' \
  && in_slice "$C3" 'Flow:' && in_slice "$C3" '## 12. Risks' \
  && in_slice "$C4" '2. Purpose' && in_slice "$C4" '3. Users & roles' && in_slice "$C4" 'docs/architecture.md' \
  && in_slice "$C4" '## Qualities' && in_slice "$N6" 'docs/architecture.md' && in_slice "$N6" '## Qualities'; }
check $? 'contract describes both PRD shapes'

{ in_slice "$C5" 'FL-n.Ak' && in_slice "$C5" 'BR-n' && in_slice "$C5" 'Traces: G-n' \
  && in_slice_i "$C5" 'legacy lines stay valid' && in_slice_i "$C5" 'reverse rule, new shape only'; }
check $? 'contract states the trace rule, the legacy exception and the reverse rule'

{ in_slice "$C6" '`checkBacklog` in `backlog-check.mjs`' && in_slice "$C6" 'when the register holds at least one `R-n`' \
  && in_slice "$C6" 'Traces —' && in_slice_i "$C6" 'same-story pair' \
  && in_slice "$C7" '(`ARCHITECTURE_DRAFT` and `loadInventory` in `backlog-check.mjs`)' \
  && in_slice "$C7" '`checkBacklog` in `backlog-check.mjs`, once the register holds an `R-n`' \
  && ! grep -qE 'backlog-check\.mjs:[0-9]' "$ROOT/$CT"; }
check $? 'contract states the direct story trace and its checker lines'

{ in_slice "$C7" '## Qualities' && in_slice_i "$C7" 'one definition' && in_slice_i "$C7" 'one sequence' \
  && in_slice "$C7" '## NFR → decision map' && in_slice "$C7" 'superseded by NFR-m per D-k' \
  && in_slice "$C7" '/update-backlog'; }
check $? 'contract states one definition per NFR, one sequence, the citing map'

in_slice "$C8" '## Handoff notes for /architect'
check $? 'contract states the handoff section'

# --- 6a. the enforcement table names the code ------------------------------------------------------
C9="$(slice "$ROOT/$CT" '## 9. Enforcement' '## 10. Example projects' 2>/dev/null)"
# row9_names <row prefix> <text>... — exactly one row, not "nobody", carrying every text.
row9_names() {
  local row n
  [ "$(count_lines "$C9" "$1")" -eq 1 ] || return 1
  row="$(printf '%s\n' "$C9" | grep -F -- "$1")"; shift
  case "$row" in *nobody*) return 1 ;; esac
  for n in "$@"; do in_slice "$row" "$n" || return 1; done
}
rc=0
row9_names '| §5 typed `R-n` → flow / rule edges' '`requirementEdges`' '`impactOf`' || rc=1
row9_names '| §6 aggregate: every critical activity' '`checkBacklog`' || rc=1
row9_names '| §6 aggregate: every active `R-n` ' '`checkBacklog`' 'holds an' || rc=1
row9_names '| §7 one definition' '`loadInventory`' '`extractRegister`' || rc=1
row9_names '| §7 one sequence' '`nfrReservations`' '`nextIds`' '`architecture-rubric.md` A10' || rc=1
row9_names '| §7 the map cites' '`loadInventory`' '`architecture-rubric.md` A4' || rc=1
row9_names '| §7 BA priming' '`extractRegister`' || rc=1
row9_names '| §7 draft architecture' '`ARCHITECTURE_DRAFT`' '`loadInventory`' || rc=1
grep -qE 'backlog-check\.mjs:[0-9]' "$ROOT/$CT" && rc=1
for fn in checkBacklog loadInventory nfrReservations nextIds requirementEdges impactOf; do
  grep -qE "^(export )?function $fn\(" "$ROOT/$BC" || rc=1
done
grep -qE '^const ARCHITECTURE_DRAFT = ' "$ROOT/$BC" || rc=1
grep -qE '^export function extractRegister\(' "$ROOT/$PB" || rc=1
check $rc 'contract §9 names what enforces each checked rule'

# --- 7. template pointers -------------------------------------------------------------------------
rc=0
for t in "$PT" "$AT"; do
  pos="$(awk 'p == "" && index($0, ".claude/skills/discover/prd-contract.md") { p = NR }
    d == "" && $0 == "---" { d = NR }
    d != "" && NR > d && index($0, "prd-contract.md") { late = 1 }
    END { if (p != "" && d != "" && p < d && !late) print "ok" }' "$ROOT/$t" 2>/dev/null)"
  [ "$pos" = ok ] || rc=1
done
check $rc 'both templates name the contract above their skeleton'

# --- 8–9. both examples pass the checker ----------------------------------------------------------
passes() {  # passes <example dir>: exit 0, no errors, not the legacy-WP mode, one quality-Tasks warning
  local out
  out="$(node "$ROOT/$BC" --root "$1" --json 2>/dev/null)" || return 1
  printf '%s' "$out" | node -e '
    let s = ""; process.stdin.on("data", (c) => (s += c)).on("end", () => {
      const j = JSON.parse(s);
      const ok = Array.isArray(j.errors) && j.errors.length === 0 && j.legacy !== true
        && Array.isArray(j.warnings) && j.warnings.length === 1 && j.warnings[0].includes("quality Tasks not planned");
      process.exit(ok ? 0 : 1);
    });'
}
passes "$ROOT/$L"; check $? 'legacy example passes the checker'
passes "$ROOT/$N"; check $? 'new example passes the checker'

# --- 10. new PRD carries no legacy element -------------------------------------------------------
NP="$ROOT/$N/docs/PRD.md"
{ [ -f "$NP" ] \
  && ! grep -qE '^[[:space:]]*[-*][[:space:]]+\*\*G-[0-9]+\*\*' "$NP" \
  && ! grep -qF '| Role | Uses | Pays |' "$NP" \
  && ! grep -qE '^\|[[:space:]]*\**NFR-[0-9]+' "$NP" \
  && ! grep -qE '^[[:space:]]*[-*][[:space:]]+\*\*NFR-[0-9]+' "$NP"; }
check $? 'new PRD has no goal, stakeholder map or NFR row'

# --- 11. R-n traces resolve, all three kinds -----------------------------------------------------
ND="$ROOT/$N/docs/discovery.md"
[ -f "$ND" ] && [ -f "$NP" ] && awk "$AWK_TRACES"'
  FNR == NR {
    if (match($0, /^### FL-[0-9]+ /)) {
      flow = substr($0, 5, RLENGTH - 5); def[flow] = 1
      fw[flow] = index($0, "(withdrawn)") > 0; wd[flow] = fw[flow]
    } else if (/^## /) flow = ""
    if (match($0, /^- \*\*[A-Z]+-[0-9]+(\.A[0-9]+)?\*\* /)) {
      id = substr($0, 5, RLENGTH - 7); def[id] = 1
      wd[id] = index($0, "(withdrawn)") > 0
      if (id ~ /\.A[0-9]+$/) { f = id; sub(/\.A[0-9]+$/, "", f); if (fw[f]) wd[id] = 1 }
    }
    next
  }
  /^- \*\*R-[0-9]+\*\*/ {
    lines++
    t = traces($0); if (t == "") { bad = 1; next }
    n = split(t, ids, ", "); hasfl = 0; hasbr = 0
    for (k = 1; k <= n; k++) {
      x = ids[k]
      if (x !~ /^(FL-[0-9]+(\.A[0-9]+)?|BR-[0-9]+)$/ || !def[x] || wd[x]) { bad = 1; continue }
      if (x ~ /^BR-/) { hasbr = 1; br = 1 } else { hasfl = 1; if (x ~ /\.A/) act = 1; else whole = 1 }
    }
    if (!hasfl && !hasbr) bad = 1
    if (hasfl && hasbr) pair = 1
  }
  END { exit (lines > 0 && !bad && pair && act && whole && br) ? 0 : 1 }' "$ND" "$NP"
check $? 'new R-n traces resolve to discovery flows and rules, all three kinds'

# --- 12. every FL-1 activity is traced by an R-n --------------------------------------------------
[ -f "$ND" ] && [ -f "$NP" ] && awk "$AWK_TRACES"'
  FNR == NR { if (match($0, /^- \*\*FL-1\.A[0-9]+\*\*/)) { a = substr($0, 5, RLENGTH - 6); acts[a] = 1; na++ } next }
  /^- \*\*R-[0-9]+\*\*/ {
    t = traces($0); if (t == "") next
    n = split(t, ids, ", "); for (k = 1; k <= n; k++) seen[ids[k]] = 1
  }
  END { if (!na) exit 1; for (a in acts) if (!seen[a]) exit 1; exit 0 }' "$ND" "$NP"
check $? 'every FL-1 activity is traced by an R-n'

# --- 12a/12b. the same-story pair -----------------------------------------------------------------
pairs_ok() {  # pairs_ok <example dir>
  [ -f "$1/docs/PRD.md" ] && [ -f "$1/docs/discovery.md" ] && [ -f "$1/.agents/backlog.md" ] || return 1
  awk -F'|' "$AWK_TRACES"'
    FILENAME ~ /PRD\.md$/ {
      if (match($0, /^- \*\*R-[0-9]+\*\*/)) {
        r = substr($0, 5, RLENGTH - 6); t = traces($0)
        if (t != "") tr[r] = ", " t ", "
      }
      next
    }
    FILENAME ~ /discovery\.md$/ { if (match($0, /^- \*\*FL-1\.A[0-9]+\*\*/)) { a = substr($0, 5, RLENGTH - 6); acts[a] = 1; na++ } next }
    /^\| ID \|/ { for (c = 1; c <= NF; c++) { h = $c; gsub(/^ +| +$/, "", h); if (h == "Traces") col = c } next }
    /^\| E1-/ && col {
      cell = $col; gsub(/^ +| +$/, "", cell); n = split(cell, ids, ", ")
      for (k = 1; k <= n; k++) {
        if (ids[k] !~ /^FL-1\.A[0-9]+$/) continue
        a = ids[k]; named[a] = 1; ok = 0
        for (m = 1; m <= n; m++) if (ids[m] ~ /^R-[0-9]+$/ && index(tr[ids[m]], ", " a ", ")) ok = 1
        if (!ok) bad = 1
      }
    }
    END { if (!na || !col || bad) exit 1; for (a in acts) if (!named[a]) exit 1; exit 0 }' \
    "$1/docs/PRD.md" "$1/docs/discovery.md" "$1/.agents/backlog.md"
}
pairs_ok "$ROOT/$N"
check $? 'each story pairs a critical activity with the R-n that traces it'

rc=1
if S="$(scratch_copy "$ROOT/$N" swap)"; then
  replace_in "$S/.agents/backlog.md" 's/| R-2, FL-1\.A2 |/| R-3, FL-1.A2 |/' \
    && replace_in "$S/.agents/backlog.md" 's/| R-3, FL-1\.A3 |/| R-2, FL-1.A3 |/' \
    && grep -qF '| R-3, FL-1.A2 |' "$S/.agents/backlog.md" && grep -qF '| R-2, FL-1.A3 |' "$S/.agents/backlog.md" \
    && node "$ROOT/$BC" --root "$S" >/dev/null 2>&1 \
    && ! pairs_ok "$S" && rc=0
fi
check $rc "swapping two stories' requirements breaks the pair check"

# --- 13. qualities under ## Qualities, the map only cites ----------------------------------------
NA="$ROOT/$N/docs/architecture.md"
Q="$(slice_to_next "$NA" '## Qualities' 2>/dev/null)"
DEC="$(slice_to_next "$NA" '## Decisions' 2>/dev/null)"
MAP="$(slice_to_next "$NA" '## NFR → decision map' 2>/dev/null)"
maps_to_decision() {  # maps_to_decision <map slice> <decisions slice> <NFR id>
  local ad
  ad="$(printf '%s\n' "$1" | grep -F -- "\`$3\`" | grep -oE 'AD-[0-9]+' | head -n 1)"
  [ -n "$ad" ] && printf '%s\n' "$2" | grep -qE "^\\| $ad \\|"
}
rc=0
order="$(awk '$0 == "## Qualities" { q = NR } $0 == "## Decisions" { d = NR } $0 == "## NFR → decision map" { m = NR }
  END { if (q && d && m && q < d && d < m) print "ok" }' "$NA" 2>/dev/null)"
[ "$order" = ok ] || rc=1
QIDS="$(printf '%s\n' "$Q" | grep -E '^\| NFR-[0-9]+ \|' | awk -F'|' '{ gsub(/ /, "", $2); print $2 }')"
[ "$(printf '%s\n' "$QIDS" | grep -c .)" -eq 9 ] || rc=1
for k in 1 2 3 4 5 6 7 8 9; do printf '%s\n' "$QIDS" | grep -qx "NFR-$k" || rc=1; done
[ -n "$MAP" ] || rc=1
for id in $(printf '%s\n' "$MAP" | grep -oE 'NFR-[0-9]+' | sort -u); do printf '%s\n' "$QIDS" | grep -qx "$id" || rc=1; done
for k in 1 2 3; do maps_to_decision "$MAP" "$DEC" "NFR-$k" || rc=1; done
for id in $(grep -E '^\| E1-' "$ROOT/$N/.agents/backlog.md" 2>/dev/null | grep -oE 'NFR-[0-9]+' | sort -u); do
  printf '%s\n' "$QIDS" | grep -qx "$id" || rc=1
done
check $rc 'new qualities are defined under ## Qualities and the map only cites them'

# --- 13a. the checker loads the new qualities from the architecture -------------------------------
rc=0
# The example comes first: with the checker as argv[1] its own main guard would run the CLI.
node --input-type=module -e '
  import path from "node:path";
  import { pathToFileURL } from "node:url";
  const { loadInventory } = await import(pathToFileURL(path.resolve(process.argv[2])).href);
  const inv = loadInventory(process.argv[1]);
  for (let k = 1; k <= 9; k++) if (inv.ids.get(`NFR-${k}`)?.source !== "architecture") process.exit(1);
  for (const [id, def] of inv.ids) if (def.source === "prd" && /^(G|NFR)-/.test(id)) process.exit(1);
' "$ROOT/$N" "$ROOT/$BC" >/dev/null 2>&1 || rc=1
[ "$(printf '%s\n' "$N6" | grep -v '^[[:space:]]*$')" = '> Defined by `/architect` in `docs/architecture.md` → `## Qualities`.' ] || rc=1
check $rc 'the checker loads every new-example quality from the architecture'

# --- 14. legacy PRD keeps its legacy elements -----------------------------------------------------
LP="$ROOT/$L/docs/PRD.md"
LA="$ROOT/$L/docs/architecture.md"
rc=0
has "$L/docs/PRD.md" '- **G-1** — ' || rc=1
has "$L/docs/PRD.md" '| Role | Uses | Pays | Approves | Operates | Name (if known) |' || rc=1
[ "$(grep -cE '^- \*\*R-[0-9]+\*\*' "$LP" 2>/dev/null)" -gt 0 ] || rc=1
[ "$(grep -E '^- \*\*R-[0-9]+\*\*' "$LP" 2>/dev/null | grep -vcF 'Traces: G-1')" -eq 0 ] || rc=1
[ "$(slice_to_next "$LP" '## 6. Non-functional requirements' 2>/dev/null | grep -cE '^\| NFR-[0-9]+ \|')" -eq 9 ] || rc=1
! grep -qxF '## Qualities' "$LA" 2>/dev/null || rc=1
LMAP="$(slice_to_next "$LA" '## NFR → decision map' 2>/dev/null)"
LDEC="$(slice_to_next "$LA" '## Decisions' 2>/dev/null)"
[ -n "$LMAP" ] || rc=1
for k in 1 2 3; do maps_to_decision "$LMAP" "$LDEC" "NFR-$k" || rc=1; done
check $rc 'legacy PRD keeps goals, Traces: G-1 and nine §6 rows'

# --- 15–16. negatives -----------------------------------------------------------------------------
rc=1
if S="$(scratch_copy "$ROOT/$N" untraced)"; then
  replace_in "$S/.agents/backlog.md" 's/| R-4, FL-1\.A4 |/| R-4 |/' && grep -qF '| R-4 |' "$S/.agents/backlog.md" \
    && { OUT="$(node "$ROOT/$BC" --root "$S" 2>&1)"; [ $? -eq 1 ]; } \
    && in_slice "$OUT" 'FL-1.A4 (critical flow FL-1): no CORE or MUST Task traces it' && rc=0
fi
check $rc 'removing a critical activity trace fails the checker'

rc=1
if S="$(scratch_copy "$ROOT/$N" draft)"; then
  replace_in "$S/docs/architecture.md" 's/^\*\*Status:\*\* reviewed.*$/**Status:** draft/' \
    && grep -qx '\*\*Status:\*\* draft' "$S/docs/architecture.md" \
    && { OUT="$(node "$ROOT/$BC" --root "$S" 2>&1)"; [ $? -eq 1 ]; } \
    && in_slice "$OUT" 'unknown trace NFR-1' && rc=0
fi
check $rc 'a draft architecture leaves the new example without its qualities'

# --- 17–23. qualities in the checker and BA priming, typed --impact edges ---------------------------
# insert_at <before|after> <file> <whole line> <text> — <text> (awk escapes: \n) goes before or after
# the first line equal to <whole line>; non-zero when the line is missing.
insert_at() {
  awk -v w="$1" -v h="$3" -v t="$4" '!d && $0 == h { if (w == "before") print t; print; if (w == "after") print t; d = 1; next }
    { print } END { exit d ? 0 : 1 }' "$2" > "$2.tmp" && mv "$2.tmp" "$2"
}
# jtrue <json> <js expression over j> — exit 0 when the expression holds for the parsed JSON.
jtrue() {
  printf '%s' "$1" | node -e '
    let s = ""; process.stdin.on("data", (c) => (s += c)).on("end", () => {
      let j; try { j = JSON.parse(s); } catch { process.exit(1); }
      process.exit(Function("j", "return (" + process.argv[1] + ");")(j) ? 0 : 1);
    });' "$2"
}
QROW_HEAD='| ID | ISO 25010 characteristic | Requirement | Target | Measured by | Source | Added | Status |\n|---|---|---|---|---|---|---|---|'

rc=1
if S="$(scratch_copy "$ROOT/$N" collision)"; then
  insert_at after "$S/docs/PRD.md" '> Defined by `/architect` in `docs/architecture.md` → `## Qualities`.' \
    "\n$QROW_HEAD\n| NFR-1 | Reliability | no paid order is lost | 0 lost paid orders | monthly restore drill | conversation | v1.0 | active |" \
    && { OUT="$(node "$ROOT/$BC" --root "$S" 2>&1)"; [ $? -eq 1 ]; } \
    && in_slice "$OUT" 'NFR-1: defined in both docs/PRD.md and docs/architecture.md ## Qualities' \
    && { REG="$(node "$ROOT/$PB" extract register --root "$S" 2>&1)"; [ $? -eq 0 ]; } \
    && in_slice "$REG" 'problem: NFR-1: defined in both' && rc=0
fi
check $rc 'an NFR-n defined in both the PRD and ## Qualities fails the checker and is a priming problem'

rc=1
OUT="$(node "$ROOT/$BC" --root "$ROOT/$L" --json 2>&1)" \
  && ! in_slice "$OUT" 'defined in both' && ! in_slice "$OUT" 'cited by docs/architecture.md' && rc=0
check $rc "the legacy example's map cites its PRD rows without a collision"

rc=1
if S="$(scratch_copy "$ROOT/$N" undefined-map)"; then
  printf '%s\n' '| `NFR-12` | `AD-1` | |' >> "$S/docs/architecture.md" \
    && { OUT="$(node "$ROOT/$BC" --root "$S" 2>&1)"; [ $? -eq 1 ]; } \
    && in_slice "$OUT" 'NFR-12: cited by docs/architecture.md ## NFR → decision map but defined in neither' \
    && replace_in "$S/.agents/backlog.md" 's/| NFR-3, AD-1 |/| NFR-3, NFR-12, AD-1 |/' \
    && grep -qF '| NFR-3, NFR-12, AD-1 |' "$S/.agents/backlog.md" \
    && { OUT="$(node "$ROOT/$BC" --root "$S" 2>&1)"; [ $? -eq 1 ]; } \
    && in_slice "$OUT" 'NFR-12: cited by docs/architecture.md ## NFR → decision map but defined in neither' \
    && in_slice "$OUT" 'unknown trace NFR-12' && rc=0
fi
check $rc 'a map row citing an undefined NFR-n fails the checker and defines nothing'

rc=1
if S="$(scratch_copy "$ROOT/$L" mixed)"; then
  insert_at before "$S/docs/architecture.md" '## Decisions' \
    "## Qualities\n\n$QROW_HEAD\n| NFR-10 | Interaction capability | the order list is readable on a phone | readable at 360 px width | design review | default — staff use phones | 2026-01-06 | active |\n" \
    && printf '%s\n' '| `NFR-10` | `AD-1` | |' >> "$S/docs/architecture.md" \
    && replace_in "$S/.agents/backlog.md" 's/| NFR-3, AD-1 |/| NFR-3, NFR-10, AD-1 |/' \
    && grep -qF '| NFR-3, NFR-10, AD-1 |' "$S/.agents/backlog.md" \
    && node "$ROOT/$BC" --root "$S" >/dev/null 2>&1 \
    && { REG="$(node "$ROOT/$PB" extract register --root "$S" 2>&1)"; [ $? -eq 0 ]; } \
    && in_slice "$REG" '### Qualities — docs/architecture.md' \
    && [ "$(count_lines "$REG" 'NFR-10 · active ·')" -eq 1 ] && [ "$(count_lines "$REG" 'NFR-1 · active ·')" -eq 1 ] \
    && in_slice "$REG" 'NFR active=4 superseded=0 withdrawn=0 n/a=6' \
    && { OUT="$(node "$ROOT/$BC" --root "$S" --next-ids 2>&1)"; [ $? -eq 0 ]; } \
    && jtrue "$OUT" 'j.next.NFR === "NFR-11"' && rc=0
fi
check $rc 'an architecture-only NFR-n on a legacy PRD is traced, primed and counted by the allocator'

rc=1
{ REG="$(node "$ROOT/$PB" extract register --root "$ROOT/$N" 2>&1)"; [ $? -eq 0 ]; } \
  && in_slice "$REG" '### Qualities — docs/architecture.md' && in_slice "$REG" 'NFR-1 · active ·' \
  && in_slice "$REG" 'NFR active=3 superseded=0 withdrawn=0 n/a=6' && rc=0
check $rc "the new example's architecture qualities are primed"

impact() {  # impact <root> <id> — the --impact JSON of one id, non-zero on a failed run
  node "$ROOT/$BC" --root "$1" --impact "$2" 2>/dev/null
}
TASK_VIA='(id, via) => j.impact[0].tasks.some((t) => t.id === id && JSON.stringify(t.via) === JSON.stringify(via))'
HAS_TASK='(id) => j.impact[0].tasks.some((t) => t.id === id)'
REQS='JSON.stringify(j.impact[0].requirements)'
rc=1
{ J="$(impact "$ROOT/$N" BR-2)" && jtrue "$J" "$REQS"' === "[\"R-2\"]" && ('"$TASK_VIA"')("E1-2", ["R-2"])'; } \
  && { J="$(impact "$ROOT/$N" R-2)" && jtrue "$J" 'JSON.stringify(j.impact[0].flows) === "[\"FL-1.A2\"]" && JSON.stringify(j.impact[0].rules) === "[\"BR-2\"]"'; } \
  && { J="$(impact "$ROOT/$L" BR-3)" && jtrue "$J" "$REQS"' === "[\"R-8\"]" && ('"$TASK_VIA"')("E1-7", ["R-8"])'; } \
  && { J="$(impact "$ROOT/$L" FL-1.A2)" && jtrue "$J" '('"$HAS_TASK"')("E1-2") && !('"$HAS_TASK"')("E1-3") && !('"$HAS_TASK"')("E1-4")'; } \
  && { J="$(impact "$ROOT/$N" FL-1)" && jtrue "$J" "$REQS"' === "[\"R-1\",\"R-2\",\"R-3\",\"R-4\",\"R-5\"]" && ('"$HAS_TASK"')("E1-2")'; } \
  && S="$(scratch_copy "$ROOT/$N" fenced-r)" \
  && printf '\n```\n- **R-30** — Example. Traces: BR-2\n```\n' >> "$S/docs/PRD.md" \
  && { J="$(impact "$S" BR-2)" && jtrue "$J" "$REQS"' === "[\"R-2\"]"'; } \
  && node "$ROOT/$BC" --root "$S" >/dev/null 2>&1 \
  && { REG="$(node "$ROOT/$PB" extract register --root "$S" 2>&1)"; [ $? -eq 0 ]; } \
  && ! in_slice "$REG" 'R-30' && rc=0
check $rc '--impact follows a changed rule or activity through its requirements to their Tasks'

rc=1
if S="$(scratch_copy "$ROOT/$N" pre-backlog)" && T2="$(scratch_copy "$ROOT/$N" index-gone)"; then
  rm "$S/.agents/backlog.md" && rm -r "$S/.agents/backlog" && rm "$T2/.agents/backlog.md" \
    && { OUT="$(node "$ROOT/$BC" --root "$S" --next-ids 2>&1)"; [ $? -eq 0 ]; } \
    && jtrue "$OUT" 'j.next.NFR === "NFR-10" && j.next.epic === "E1" && JSON.stringify(j.tasks) === "{}"' \
    && { OUT="$(node "$ROOT/$BC" --root "$T2" --next-ids 2>&1)"; [ $? -eq 2 ]; } \
    && in_slice "$OUT" '.agents/backlog.md not found' && rc=0
fi
check $rc '--next-ids allocates across both files and runs without a backlog'

# --- 24–26. the /discover templates (#512) ----------------------------------------------------------
# skeleton <file> — the lines after the first whole-line `---` (the part /discover fills).
skeleton() { awk 'd { print } !d && $0 == "---" { d = 1 }' "$1"; }
# extract <file> <marker> <out> — the marker line and the lines after it up to the next bare fence
# (a copy of architect-contract-test.sh's helper: the suite tests never source each other).
extract() {
  [ -f "$ROOT/$1" ] || return 1
  grep -qxF -- "$2" "$ROOT/$1" || return 1
  awk -v m="$2" '$0 == m { f = 1 } f && $0 == "```" { exit } f { print }' "$ROOT/$1" > "$3"
  [ "$(wc -l < "$3")" -gt 1 ]
}
# run_sec <dir> <VAR=value>… → OUT, ERR, RC — one run of the extracted prd-section block.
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
showed() { case "$OUT" in "section $1: $2 sum="*) return 0 ;; esac; return 1; }
PS="$(skeleton "$ROOT/$PT" 2>/dev/null)"
rc=0
[ -n "$PS" ] || rc=1
for s in '## 2. Purpose' '## 3. Users & roles' '— serves FL-' 'Traces: FL-' \
  'in `docs/architecture.md` → `## Qualities`' '## 11. Success criteria' \
  'works end to end and every in-scope capability is delivered' 'Not part of discovery' 'flows touched'; do
  in_slice "$PS" "$s" || rc=1
done
for s in '## 2. Goals' '- **G-' 'Traces: G-' '· Flow: ' '· Rule: ' 'Stakeholder map' 'Decision owner' \
  '**Appetite:**' 'Cut first when over' '| NFR-1 |' 'G-n moved'; do
  in_slice "$PS" "$s" && rc=1
done
in_slice_i "$PS" 'why now' && rc=1
check $rc 'PRD template skeleton is the v2 shape'

rc=1
if extract "$AR" '# architect:prd-section' "$WORK/prd-section.sh" && mkdir -p "$WORK/tpl/docs" \
  && prd_lib "$WORK/tpl" && printf '%s\n' "$PS" > "$WORK/tpl/docs/PRD.md"; then
  ok=0
  for n in 9 10; do
    run_sec "$WORK/tpl" STEP=show SECTION="$n" OUT="$WORK/t$n"
    # with this quoted line in the body, `placeholder` can only come from the block's exact-string
    # branch (architect.md `state()`), never from the lone `pending /architect` line
    { [ "$RC" -eq 0 ] && showed "$n" placeholder \
      && grep -qxF -- '> Written by `/architect` as a digest of `docs/architecture.md`.' "$WORK/t$n"; } || ok=1
  done
  [ "$ok" -eq 0 ] && rc=0
fi
check $rc 'PRD template §9 and §10 classify placeholder for /architect'

DS="$(skeleton "$ROOT/$DT" 2>/dev/null)"
printf '%s\n' "$DS" > "$WORK/dskel"
HN="$(slice_to_next "$WORK/dskel" '## Handoff notes for /architect')"
rc=0
{ [ -n "$DS" ] && grep -qxF '## Handoff notes for /architect' "$WORK/dskel" \
  && printf '%s\n' "$HN" | grep -F '" — <file>:' | grep -q '^- "' \
  && in_slice "$DS" 'owner product owner'; } || rc=1
grep -qxF -e '## Stakeholders' -e '## Risks & pre-mortem' "$WORK/dskel" && rc=1
for s in 'G-n' 'NFR-n' 'Decision latency' 'Appetite'; do in_slice "$DS" "$s" && rc=1; done
check $rc 'discovery template carries the handoff notes and no stakeholder or risk section'

# --- 27–39. the run record and the question gate (#513) ---------------------------------------------
# runs <dir> <VAR=value>… → OUT, ERR, RC — one run of the extracted discover:runs block.
runs() {
  local d="$1"; shift
  OUT="$( (cd "$d" && env -u STEP -u SOURCES -u ARG -u MODE -u DERIVED -u DELTA -u AFTER -u OUTCOME \
    TMPDIR="$WORK/tmp" "$@" \
    bash "$WORK/runs.sh" < /dev/null) 2>"$WORK/err")"; RC=$?
  ERR="$(cat "$WORK/err")"
}
# rfix <name> — a scratch project $WORK/<name> with sources a.md and b.md and a SOURCES list naming
# both; prints its path.
rfix() {
  local d="$WORK/$1"
  mkdir -p "$d/.agents/sources" || return 1
  printf 'brief A\n' > "$d/.agents/sources/a.md" && printf 'brief B\n' > "$d/.agents/sources/b.md" || return 1
  printf '.agents/sources/a.md\n.agents/sources/b.md\n' > "$d/sources.txt" || return 1
  printf '%s' "$d"
}
s12() { shasum -a 256 "$1" | cut -c1-12; }
a12() { printf '%s' "$1" | shasum -a 256 | cut -c1-12; }
out_has() { printf '%s\n' "$OUT" | grep -qxF -- "$1"; }
out_re() { printf '%s\n' "$OUT" | grep -Eq -- "$1"; }
DAY='[0-9]{4}-[0-9]{2}-[0-9]{2}'
DHEAD='# Discovery — x

**Date:** 2026-12-01 · **Mode:** interview
**Sources:** `.agents/sources/a.md`, `.agents/sources/b.md`

## Coverage

Body.
'
RUNS_OK=1
extract "$DM" '# discover:runs' "$WORK/runs.sh" && RUNS_OK=0

rc=1
if [ "$RUNS_OK" -eq 0 ] && R="$(rfix r27)"; then
  A="$(s12 "$R/.agents/sources/a.md")"; B="$(s12 "$R/.agents/sources/b.md")"
  runs "$R" STEP=delta MODE=interview SOURCES="$R/sources.txt"
  [ "$RC" -eq 0 ] && out_has 'run-delta: first run' && out_has "source .agents/sources/a.md $A added" \
    && out_has "source .agents/sources/b.md $B added" && out_has 'last-outcome: none' && out_has 'last-run: none' \
    && out_has 'open: none' && ! printf '%s\n' "$OUT" | grep -q '^last-review: \|^last-artifacts: ' \
    && ! printf '%s\n' "$OUT" | grep -q '^argument ' \
    && out_re "^runs-line: - run 1 · $DAY · interview · <outcome> · \\.agents/sources/a\\.md@$A · \\.agents/sources/b\\.md@$B\$" \
    && rc=0
fi
check $rc 'runs block reports a first run'

rc=1
if [ "$RUNS_OK" -eq 0 ] && R="$(rfix r28)" && mkdir -p "$R/docs"; then
  A="$(s12 "$R/.agents/sources/a.md")"
  norec() {
    runs "$R" STEP=delta MODE=interview SOURCES="$R/sources.txt"
    [ "$RC" -eq 0 ] && out_has 'run-delta: no run record' && out_has "source .agents/sources/a.md $A added" \
      && out_has 'last-run: none' && out_re '^runs-line: - run 1 · '
  }
  ok=0
  printf '%s' "$DHEAD" > "$R/docs/discovery.md"; norec || ok=1
  mv "$R/docs/discovery.md" "$WORK/r28-disc.md" && printf '# PRD\n' > "$R/docs/PRD.md"; norec || ok=1
  mv "$R/docs/PRD.md" "$WORK/r28-prd.md"
  printf '%s**Runs:**\n\n## More\n' "$DHEAD" > "$R/docs/discovery.md"; norec || ok=1
  printf '%s\n```\n**Runs:**\n- run 1 · 2026-12-01 · interview · PRD written · a.md@aaaaaaaaaaaa\n```\n' \
    "$DHEAD" > "$R/docs/discovery.md"; norec || ok=1
  printf '%s\n````\n```\n**Runs:**\n- run 1 · 2026-12-01 · interview · PRD written · a.md@aaaaaaaaaaaa\n````\n' \
    "$DHEAD" > "$R/docs/discovery.md"; norec || ok=1
  [ "$ok" -eq 0 ] && rc=0
fi
check $rc 'runs block reports no run record for a discovery without one'

# run1 <dir> — writes a discovery whose run 1 line records a.md, b.md and the argument "idea".
run1() {
  printf '# Discovery — x\n\n**Date:** 2026-12-01 · **Mode:** interview\n**Sources:** a, b\n**Runs:**\n- run 1 · 2026-12-07 · interview · PRD written · .agents/sources/a.md@%s · .agents/sources/b.md@%s · argument@%s\n\n## Coverage\n' \
    "$(s12 "$1/.agents/sources/a.md")" "$(s12 "$1/.agents/sources/b.md")" "$(a12 idea)" > "$1/docs/discovery.md"
}
rc=1
if [ "$RUNS_OK" -eq 0 ] && R="$(rfix r29)" && mkdir -p "$R/docs" && run1 "$R"; then
  runs "$R" STEP=delta MODE=interview SOURCES="$R/sources.txt" ARG=idea
  [ "$RC" -eq 0 ] && out_has "source .agents/sources/a.md $(s12 "$R/.agents/sources/a.md") unchanged" \
    && out_has "source .agents/sources/b.md $(s12 "$R/.agents/sources/b.md") unchanged" \
    && out_has "argument $(a12 idea) unchanged" && ! printf '%s\n' "$OUT" | grep -q '^source artifact:' \
    && out_has 'run-delta: no new material (since run 1)' && out_has 'last-outcome: PRD written' \
    && out_has 'last-run: 1' && out_re '^runs-line: - run 2 · ' && rc=0
fi
check $rc 'runs block reports no new material on an identical second run'

rc=1
if [ "$RUNS_OK" -eq 0 ] && R="$(rfix r30)" && mkdir -p "$R/docs" && run1 "$R"; then
  B="$(s12 "$R/.agents/sources/b.md")"
  printf 'brief A edited\n' > "$R/.agents/sources/a.md" && printf 'brief C\n' > "$R/.agents/sources/c.md"
  printf '.agents/sources/a.md\n.agents/sources/c.md\n' > "$R/sources.txt"
  runs "$R" STEP=delta MODE=interview SOURCES="$R/sources.txt" ARG='idea two'
  [ "$RC" -eq 0 ] && out_has "source .agents/sources/a.md $(s12 "$R/.agents/sources/a.md") changed" \
    && out_has "source .agents/sources/c.md $(s12 "$R/.agents/sources/c.md") added" \
    && out_has 'source .agents/sources/b.md removed' && out_has "argument $(a12 'idea two') changed" \
    && out_has 'run-delta: new material 3 (since run 1)' && rc=0
fi
check $rc 'runs block reports added changed and removed sources'

rc=1
if [ "$RUNS_OK" -eq 0 ] && R="$(rfix r31)" && mkdir -p "$R/docs"; then
  cat > "$R/docs/discovery.md" <<'EOF'
# Discovery — x

**Date:** 2026-12-01 · **Mode:** interview
**Sources:** a
**Runs:**
- run 1 · 2026-12-07 · interview · PRD not written — DoR · .agents/sources/a.md@aaaaaaaaaaaa

## Assumptions

- **Q-9** — not in the open questions section · owner product owner · blocks slice 1: no

## Open questions

- **Q-1** — x · owner product owner · blocks slice 1: yes
- **Q-2** — y · owner product owner · blocks slice 1: no → answered in session 2026-12-07
- **Q-3** — basis: "a → b" brief.md:4 · owner product owner · blocks slice 1: no
- **Q-4** — z · owner product owner · blocks slice 1: no (withdrawn)
- **Q-7** (withdrawn) — u
- **Q-8** — (withdrawn) t
- **Q-10** — basis: "the old answer was (withdrawn) later" brief.md:9 · owner product owner · blocks slice 1: no
- **Q-5** — w · owner product owner · blocks slice 1: no → D-3
- **Q-6** — v · decided in session 2026-12-07: yes — a full /discover run writes it
- **Q-11** — a wrapped open one · owner product owner · blocks slice 1: yes | no · accepted as open by
  product owner
- **Q-12** — a wrapped closed one · owner product owner · blocks slice 1: no · basis: searched
  brief.md → answered in session 2026-12-07
- **Q-13** — a wrapped withdrawn one · owner product owner · blocks slice 1: no
  (withdrawn)

## Handoff notes for /architect
EOF
  runs "$R" STEP=delta MODE=interview SOURCES="$R/sources.txt"
  [ "$RC" -eq 0 ] && out_has 'open: Q-1, Q-3, Q-6, Q-10, Q-11' && out_has 'last-outcome: PRD not written — DoR' \
    && out_has "source .agents/sources/a.md $(s12 "$R/.agents/sources/a.md") changed" && rc=0
fi
check $rc 'runs block lists open questions and the stopped outcome'

rc=1
if [ "$RUNS_OK" -eq 0 ] && R="$WORK/r30" && [ -d "$R" ]; then
  runs "$R" STEP=delta MODE=interview SOURCES="$R/sources.txt" ARG='idea two'
  printf '%s\n' "$OUT" > "$WORK/d32.txt"
  printf 'Derived: problem → x · source: brief.md:1\nQuestions: none — every answer is derived\n' > "$WORK/v-noq0"
  printf 'Q0: internal tool — brief.md:2\nDerived: problem → x · source: brief.md:1\n' > "$WORK/v-noqs"
  printf 'Q0: internal tool — brief.md:2\nDerived: problem → x · source: brief.md:1\nQuestions: none — every answer is derived\n' > "$WORK/v-ok"
  printf 'Q0: pending — no material yet\nQuestions: 1 admitted — gap 1 · conflict 0\n' > "$WORK/v-pend"
  ok=0
  runs "$R" STEP=print DERIVED="$WORK/v-noq0" DELTA="$WORK/d32.txt"; [ "$RC" -eq 3 ] || ok=1
  runs "$R" STEP=print DERIVED="$WORK/v-noqs" DELTA="$WORK/d32.txt"; [ "$RC" -eq 3 ] || ok=1
  runs "$R" STEP=print DERIVED="$WORK/v-ok" DELTA="$WORK/d32.txt"
  { [ "$RC" -eq 0 ] && out_has "source .agents/sources/a.md $(s12 "$R/.agents/sources/a.md") changed" \
    && out_has "argument $(a12 'idea two') changed" && out_has 'run-delta: new material 3 (since run 1)' \
    && out_re '^open: ' && out_has 'Q0: internal tool — brief.md:2' \
    && out_has 'Derived: problem → x · source: brief.md:1' \
    && out_has 'Questions: none — every answer is derived'; } || ok=1
  runs "$R" STEP=print DERIVED="$WORK/v-pend" DELTA="$WORK/d32.txt"
  { [ "$RC" -eq 0 ] && out_has 'Q0: pending — no material yet'; } || ok=1
  runs "$R" STEP=print DERIVED="$WORK/v-ok"; [ "$RC" -eq 2 ] || ok=1
  [ "$ok" -eq 0 ] && rc=0
fi
check $rc 'runs print refuses a derivation without Q0 or Questions'

rc=1
# a G1 stop numbers its run, but the next run compares its sources with the run before the stop
if [ "$RUNS_OK" -eq 0 ] && R="$(rfix r38)" && mkdir -p "$R/docs"; then
  A1="$(s12 "$R/.agents/sources/a.md")"; B="$(s12 "$R/.agents/sources/b.md")"
  printf 'brief A edited\n' > "$R/.agents/sources/a.md"; A2="$(s12 "$R/.agents/sources/a.md")"
  printf '# Discovery — x\n\n**Date:** 2026-12-01\n**Sources:** a, b\n**Runs:**\n- run 1 · 2026-12-07 · interview · PRD written · .agents/sources/a.md@%s · .agents/sources/b.md@%s\n- run 2 · 2026-12-08 · interview · PRD not written — G1 · .agents/sources/a.md@%s · .agents/sources/b.md@%s\n\n## Coverage\n' \
    "$A1" "$B" "$A2" "$B" > "$R/docs/discovery.md"
  ok=0
  runs "$R" STEP=delta MODE=interview SOURCES="$R/sources.txt"
  { [ "$RC" -eq 0 ] && out_has "source .agents/sources/a.md $A2 changed" && out_has "source .agents/sources/b.md $B unchanged" \
    && out_has 'run-delta: new material 1 (since run 1)' && out_has 'last-run: 2' \
    && out_has 'last-outcome: PRD not written — G1' && out_re '^runs-line: - run 3 · '; } || ok=1
  # every recorded run stopped at G1: no baseline, the artifacts are the record
  printf '# Discovery — x\n\n**Date:** 2026-12-01\n**Sources:** a, b\n**Runs:**\n- run 1 · 2026-12-08 · interview · PRD not written — G1 · .agents/sources/a.md@%s · .agents/sources/b.md@%s\n\n## Coverage\n' \
    "$A2" "$B" > "$R/docs/discovery.md"
  runs "$R" STEP=delta MODE=interview SOURCES="$R/sources.txt"
  { [ "$RC" -eq 0 ] && out_has 'run-delta: no run record' && out_has "source .agents/sources/a.md $A2 added" \
    && out_has 'last-run: 1' && out_has 'last-outcome: PRD not written — G1' && out_re '^runs-line: - run 2 · '; } || ok=1
  [ "$ok" -eq 0 ] && rc=0
fi
check $rc 'runs block compares a retry after a G1 stop with the run before it'

# delta <dir> <file> [VAR=value]… — saves a STEP=delta run of <dir> to <file>.
delta() { local d="$1" f="$2"; shift 2; runs "$d" STEP=delta MODE=interview SOURCES="$d/sources.txt" "$@"; printf '%s\n' "$OUT" > "$f"; }
. "$ROOT/.claude/lib/portable-lib.sh" || exit 2
rc=1
if [ "$RUNS_OK" -eq 0 ] && R="$(rfix r37)" && mkdir -p "$R/docs" && printf '%s' "$DHEAD" > "$R/docs/discovery.md" \
  && printf '# PRD\n' > "$R/docs/PRD.md"; then
  ok=0
  A="$(s12 "$R/.agents/sources/a.md")"; B="$(s12 "$R/.agents/sources/b.md")"
  printf '%s' "$DHEAD" > "$WORK/r37-orig.md"
  delta "$R" "$WORK/d37.txt"
  app() { runs "$R" STEP=append DELTA="$WORK/d37.txt" SOURCES="$R/sources.txt" MODE=interview "$@"; }
  app AFTER=none OUTCOME='PRD written'
  { [ "$RC" -eq 0 ] && out_has 'appended: run 1' \
    && awk 'p == 1 { if ($0 != "**Runs:**") exit 1; p = 2; next } p == 2 { exit !/^- run 1 · / } /^\*\*Sources:\*\*/ { p = 1 }' "$R/docs/discovery.md" \
    && grep -Eq "^- run 1 · $DAY · interview · PRD written · \\.agents/sources/a\\.md@$A · \\.agents/sources/b\\.md@$B\$" "$R/docs/discovery.md" \
    && grep -vxF '**Runs:**' "$R/docs/discovery.md" | grep -v '^- run ' > "$WORK/r37-strip.md" \
    && cmp -s "$WORK/r37-strip.md" "$WORK/r37-orig.md"; } || ok=1
  cp "$R/docs/discovery.md" "$WORK/r37-one.md"
  app AFTER=none OUTCOME='PRD written'
  { [ "$RC" -eq 4 ] && cmp -s "$R/docs/discovery.md" "$WORK/r37-one.md"; } || ok=1
  app AFTER=1 OUTCOME='PRD not written — DoR'
  { [ "$RC" -eq 0 ] && out_has 'appended: run 2' \
    && awk '/^- run 1 · / { getline n; exit !(n ~ /^- run 2 · .* · PRD not written — DoR · \.agents\/sources\/a\.md@/) }' "$R/docs/discovery.md"; } || ok=1
  app AFTER=2 OUTCOME='PRD not written — G1'
  { [ "$RC" -eq 0 ] && out_has 'appended: run 3' \
    && awk '/^- run 2 · / { getline n; exit !(n ~ /^- run 3 · .* · PRD not written — G1 · \.agents\/sources\/a\.md@/) }' "$R/docs/discovery.md"; } || ok=1
  cp "$R/docs/discovery.md" "$WORK/r37-two.md"
  app AFTER=3 OUTCOME=maybe; [ "$RC" -eq 2 ] || ok=1
  runs "$R" STEP=append DELTA="$WORK/d37.txt" SOURCES="$R/sources.txt" MODE=fault-lines AFTER=3 OUTCOME='PRD written'
  [ "$RC" -eq 2 ] || ok=1
  mkdir "$R/docs/.discover-runs.lock"
  app AFTER=3 OUTCOME='PRD written'
  { [ "$RC" -eq 3 ] && [ -d "$R/docs/.discover-runs.lock" ] && cmp -s "$R/docs/discovery.md" "$WORK/r37-two.md"; } || ok=1
  rmdir "$R/docs/.discover-runs.lock"
  printf 'more\n' >> "$R/.agents/sources/a.md"
  app AFTER=3 OUTCOME='PRD written'
  { [ "$RC" -eq 4 ] && in_slice "$ERR" '.agents/sources/a.md changed since intake' \
    && cmp -s "$R/docs/discovery.md" "$WORK/r37-two.md"; } || ok=1
  # docs a symlink to a directory outside the project, and discovery.md a symlink
  if R2="$(rfix r37b)" && mkdir -p "$WORK/r37-out" && printf '%s' "$DHEAD" > "$WORK/r37-out/discovery.md" \
    && ln -s "$WORK/r37-out" "$R2/docs"; then
    delta "$R2" "$WORK/d37b.txt"
    runs "$R2" STEP=append DELTA="$WORK/d37b.txt" SOURCES="$R2/sources.txt" MODE=interview AFTER=none OUTCOME='PRD written'
    { [ "$RC" -eq 3 ] && cmp -s "$WORK/r37-out/discovery.md" "$WORK/r37-orig.md"; } || ok=1
  else ok=1; fi
  if R3="$(rfix r37c)" && mkdir -p "$R3/docs" && printf '%s' "$DHEAD" > "$WORK/r37-out.md" \
    && ln -s "$WORK/r37-out.md" "$R3/docs/discovery.md"; then
    delta "$R3" "$WORK/d37c.txt"
    runs "$R3" STEP=append DELTA="$WORK/d37c.txt" SOURCES="$R3/sources.txt" MODE=interview AFTER=none OUTCOME='PRD written'
    { [ "$RC" -eq 3 ] && cmp -s "$WORK/r37-out.md" "$WORK/r37-orig.md"; } || ok=1
  else ok=1; fi
  if R4="$(rfix r37d)" && mkdir -p "$R4/docs" && printf '%s' "$DHEAD" > "$R4/docs/discovery.md" \
    && chmod 644 "$R4/docs/discovery.md"; then
    delta "$R4" "$WORK/d37d.txt"
    runs "$R4" STEP=append DELTA="$WORK/d37d.txt" SOURCES="$R4/sources.txt" MODE=interview AFTER=none OUTCOME='PRD written'
    { [ "$RC" -eq 0 ] && [ "$(file_mode "$R4/docs/discovery.md")" = 644 ]; } || ok=1
  else ok=1; fi
  # a **Sources:** header wrapped over two lines: the record goes after the whole paragraph
  if R5="$(rfix r37e)" && mkdir -p "$R5/docs" \
    && printf '# Discovery — x\n\n**Date:** 2026-12-01\n**Sources:** `.agents/sources/a.md`,\n`.agents/sources/b.md`\n\n## Coverage\n' > "$R5/docs/discovery.md"; then
    delta "$R5" "$WORK/d37e.txt"
    runs "$R5" STEP=append DELTA="$WORK/d37e.txt" SOURCES="$R5/sources.txt" MODE=interview AFTER=none OUTCOME='PRD written'
    { [ "$RC" -eq 0 ] && awk 'p == 1 { if ($0 != "`.agents/sources/b.md`") exit 1; p = 2; next }
        p == 2 { if ($0 != "**Runs:**") exit 1; p = 3; next } p == 3 { exit !/^- run 1 · / }
        /^\*\*Sources:\*\*/ { p = 1 } END { if (p != 3) exit 1 }' "$R5/docs/discovery.md"; } || ok=1
  else ok=1; fi
  [ "$ok" -eq 0 ] && rc=0
fi
check $rc 'runs append refuses a moved record and writes one line'

# section <file> <heading> — the lines after a whole-line heading up to the next heading of the same
# or a higher level; empty when the heading is missing.
section() {
  awk -v h="$2" '
    function lvl(s,   n) { n = 0; while (substr(s, n + 1, 1) == "#") n++; return (n && substr(s, n + 1, 1) == " ") ? n : 0 }
    f { l = lvl($0); if (l && l <= hl) exit; print; next }
    $0 == h { f = 1; hl = lvl(h) }' "$ROOT/$1"
}
rc=0
grep -qxF '## 6. Question eligibility' "$ROOT/$CV" || rc=1
for h in '### Import mode (`--import <path>`, repeatable)' '### Fault-line mode (`--fault-lines`)' \
  '## Phase 1 — Frame (Tier 0)' '## Phase 2 — Explore (Tier 1 + flagged Tier 2)' '## Phase 3 — Walkthrough' \
  '## Phase 4 — Clarify loop' '## Phase 5 — Write' '## Phase 6 — Critic loop (max 2 rounds)' \
  '## Phase 7 — Cross-model review (Codex) — once'; do
  S="$(section "$DM" "$h")"
  { [ -n "$S" ] && in_slice "$S" '`coverage.md` §6'; } || { rc=1; echo "  no coverage.md §6 under: $h"; }
done
has "$DM" 'leads the first round' && rc=1
has "$DM" 'first thing the user confirms' && rc=1
check $rc 'every question path of /discover names the eligibility gate'

rc=0
# a G1 stop numbers its run only when the discovery exists, and its retry re-admits the Tier 0 questions
{ has "$CV" '`last-outcome: PRD not written — DoR` or `PRD not written — G1`' \
  && has "$DM" '`last-outcome: PRD not written — G1`' \
  && in_slice "$(section "$DM" '## Phase 1 — Frame (Tier 0)')" 'no `docs/discovery.md` yet'; } || rc=1
check $rc 'a stopped G1 run is numbered and its retry can pass G1'

rc=0
{ has "$QB" 'printed, never asked' && ! has "$QB" 'then confirmed' && has "$DM" '# discover:runs' \
  && has "$DM" 'Q0: pending — no material yet'; } || rc=1
check $rc 'Q0 is printed, never asked'

CL="$(slice_to_next "$WORK/dskel" '## Clarifications')"
rc=0
{ grep -qxF '**Runs:**' "$WORK/dskel" && grep -q '^- run 1 · ' "$WORK/dskel" \
  && grep -qxF '### Session YYYY-MM-DD (run <n>)' "$WORK/dskel" \
  && printf '%s\n' "$CL" | grep '^- Q: ' | grep -qF '· basis: gap — searched' \
  && printf '%s\n' "$CL" | grep '^- Q: ' | grep -F '· basis: conflict — "' | grep -q '@<sha12>.* vs .*@<sha12>' \
  && in_slice "$CL" '→ A: not answered — Q-n' && printf '%s\n' "$CL" | grep -q '^- Derived: '; } || rc=1
in_slice "$DS" 'Recommended accepted' && rc=1
# the run line carries no review field and no artifact fingerprints, and /discover skips no review
grep '^- run 1 · ' "$WORK/dskel" | grep -q 'review\|artifact:' && rc=1
{ has "$DM" 'STEP=skip' || has "$DM" 'review-skip' || has "$DM" 'artifact:docs/'; } && rc=1
check $rc 'discovery template carries the run record and the round-record shapes'

rc=0
{ grep -qxF '## C — clarification checks' "$ROOT/$RB" && has "$RB" '**C1 Asked though the material states it**' \
  && grep '^|' "$ROOT/$RB" | grep -q 'C1' && has "$SC" 'C1' && has "$DM" 'C1'; } || rc=1
check $rc 'rubric C1 is defined, mapped and swept'

# --- 40–47, 43a. the design intake block (#514) -----------------------------------------------------
# dsg <dir> <VAR=value>… → OUT, ERR, RC — one run of the extracted discover:designs block.
dsg() {
  local d="$1"; shift
  OUT="$( (cd "$d" && env -u SOURCES -u ADD_TO -u EXTRA -u DIR \
    TMPDIR="$WORK/tmp" "$@" \
    bash "$WORK/designs.sh" < /dev/null) 2>"$WORK/err")"; RC=$?
  ERR="$(cat "$WORK/err")"
}
# dfix <name> — a scratch git repo $WORK/<name>: designs in the mockup dir (one non-ASCII name, one
# symlink out of it), in .agents/sources/ and in a design-named directory, a brief with links, and
# the negatives the search skips (harness paths, node_modules, no design segment, git-ignored).
dfix() {
  local d="$WORK/$1" f
  mkdir -p "$d" || return 1
  for f in .agents/specs/design/Ready/orders/List.html .agents/specs/design/Ready/orders/Zamówienia.html \
    .agents/sources/remote.html .agents/sources/screen.png app/designs/Checkout.pdf \
    .claude/skills/x/report.html .agents/reference/r.html node_modules/p/designs/a.html \
    app/assets/logo.png ignored/designs/x.html; do
    mkdir -p "$d/$(dirname "$f")" && printf '%s\n' "$f" > "$d/$f" || return 1
  done
  ln -s ../../../../sources/remote.html "$d/.agents/specs/design/Ready/orders/Link.html" || return 1
  printf '# Brief\nSee https://www.figma.com/file/abc/Shop and https://github.com/x/y/docs.\nAgain: https://www.figma.com/file/abc/Shop\n' \
    > "$d/.agents/sources/brief.md" || return 1
  printf 'ignored/\n' > "$d/.gitignore" || return 1
  (cd "$d" && git init -q && git add -A \
    && git -c user.email=t@t -c user.name=t -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -qm fixture) \
    >/dev/null 2>&1 || return 1
  printf '%s' "$d"
}
DSG_OK=1
extract "$DM" '# discover:designs' "$WORK/designs.sh" && DSG_OK=0
DFILE='.agents/specs/design/Ready/orders'

rc=1
if [ "$DSG_OK" -eq 0 ] && R="$(dfix d40)"; then
  dsg "$R"
  want="design $DFILE/List.html $(s12 "$R/$DFILE/List.html") mockup-dir
design $DFILE/Zamówienia.html $(s12 "$R/$DFILE/Zamówienia.html") mockup-dir
design .agents/sources/remote.html $(s12 "$R/.agents/sources/remote.html") sources
design .agents/sources/screen.png $(s12 "$R/.agents/sources/screen.png") sources
design app/designs/Checkout.pdf $(s12 "$R/app/designs/Checkout.pdf") repo
designs: 5 files · 0 links"
  # the design types: MOCKUP_EXT of backlog-check.mjs plus .pdf, restated in the block
  [ "$RC" -eq 0 ] && [ "$OUT" = "$want" ] \
    && has "$BC" "MOCKUP_EXT = ['.html', '.htm', '.png', '.jpg', '.jpeg', '.webp'];" \
    && grep -qF 'html|htm|png|jpg|jpeg|webp|pdf' "$WORK/designs.sh" && rc=0
fi
check $rc 'designs block lists mockup-dir sources and design-named repo files with sha and kind'

rc=1
if [ "$DSG_OK" -eq 0 ] && R="$(dfix d41)"; then
  dsg "$R"
  ok=0
  [ "$RC" -eq 0 ] || ok=1
  for s in .claude/skills/x/report.html .agents/reference/r.html node_modules/p/designs/a.html \
    app/assets/logo.png ignored/designs/x.html "$DFILE/Link.html"; do
    [ "$(count_lines "$OUT" "$s")" -eq 0 ] || ok=1
  done
  [ "$ok" -eq 0 ] && rc=0
fi
check $rc 'designs block skips harness paths node_modules and ignored files'

rc=1
if [ "$DSG_OK" -eq 0 ] && R="$(dfix d42)" && mkdir -p "$R/docs"; then
  ok=0
  printf '# Discovery — x\n\n## Designs\n\n| Design | sha12 | Status | Screen | Serves | States seen |\n|---|---|---|---|---|---|\n| `ignored/designs/x.html` | aaaaaaaaaaaa | target | X | FL-1.A1 | empty |\n\n## Flows\n' \
    > "$R/docs/discovery.md"
  dsg "$R"
  { [ "$RC" -eq 0 ] && out_has "design ignored/designs/x.html $(s12 "$R/ignored/designs/x.html") recorded"; } || ok=1
  mkdir -p "$R/app/designs/drafts" && printf 'wip\n' > "$R/app/designs/drafts/Wip.html" \
    && printf 'app/designs/drafts/\n' >> "$R/.gitignore" || ok=1
  W12="$(s12 "$R/app/designs/drafts/Wip.html")"
  dsg "$R" DIR=app/designs
  { [ "$RC" -eq 0 ] && out_has "design app/designs/Checkout.pdf $(s12 "$R/app/designs/Checkout.pdf") mockup-dir" \
    && out_has "design app/designs/drafts/Wip.html $W12 mockup-dir" && [ "$(count_lines "$OUT" List.html)" -eq 0 ]; } || ok=1
  ln -s app/designs "$R/mockups-link" || ok=1
  dsg "$R" DIR=mockups-link
  { [ "$RC" -eq 0 ] && [ "$(count_lines "$OUT" Wip.html)" -eq 1 ] && out_has "design app/designs/drafts/Wip.html $W12 mockup-dir"; } || ok=1
  printf 'keep\n' > "$R/add.txt" && cp "$R/add.txt" "$WORK/d42-add.txt"
  for v in nope ../; do
    dsg "$R" DIR="$v" ADD_TO="$R/add.txt"
    { [ "$RC" -eq 3 ] && in_slice "$ERR" 'discover:designs: ' && cmp -s "$R/add.txt" "$WORK/d42-add.txt"; } || ok=1
  done
  [ "$ok" -eq 0 ] && rc=0
fi
check $rc 'designs block reads recorded Designs paths and a DIR mockup directory'

rc=1
if [ "$DSG_OK" -eq 0 ] && R="$(dfix d43)"; then
  printf 'Old host https://notfigma.com/x\n' >> "$R/.agents/sources/brief.md"
  # a Markdown link whose text is the URL, a bare-host link and a bold URL end at ] [ ( and *
  printf '[https://www.figma.com/file/abc/Shop](https://www.figma.com/file/abc/Shop)\n' >> "$R/.agents/sources/brief.md"
  printf '[https://figma.com](https://figma.com) and **https://bold.example/z**\n' >> "$R/.agents/sources/brief.md"
  # CRLF lines: the CR is no part of a URL, so the bare host stays one figma link
  printf 'https://www.figma.com/file/csv/Board,Booking\r\nhttps://figma.com\r\n' > "$R/.agents/sources/links.csv"
  printf '.agents/sources/brief.md\n.agents/sources/links.csv\n' > "$R/src.txt"
  dsg "$R" SOURCES="$R/src.txt"
  [ "$RC" -eq 0 ] && out_has 'design-link https://www.figma.com/file/abc/Shop .agents/sources/brief.md:2 figma' \
    && [ "$(count_lines "$OUT" 'https://www.figma.com/file/abc/Shop')" -eq 1 ] \
    && out_has 'design-link https://github.com/x/y/docs .agents/sources/brief.md:2 url' \
    && out_has 'design-link https://www.figma.com/file/csv/Board .agents/sources/links.csv:1 figma' \
    && out_has 'design-link https://notfigma.com/x .agents/sources/brief.md:4 url' \
    && out_has 'design-link https://figma.com .agents/sources/brief.md:6 figma' \
    && out_has 'design-link https://bold.example/z .agents/sources/brief.md:6 url' \
    && out_has 'designs: 5 files · 6 links' && rc=0
fi
check $rc 'designs block lists source links with figma and url kinds'

# a link the owner answered is recorded only as a `## Designs` row: a later run still lists it, a source
# occurrence of the same URL wins, and a URL outside the table is no design link
rc=1
if [ "$DSG_OK" -eq 0 ] && R="$(dfix d43a)" && mkdir -p "$R/docs"; then
  ok=0
  printf '# Discovery — x\n\n## Designs\n\n| Design | sha12 | Status | Screen | Serves | States seen |\n|---|---|---|---|---|---|\n| https://www.figma.com/file/rec/Board | — | unreachable — export asked | — | — | — |\n| `https://app.example.com/orders` | — | current | Orders | FL-1.A1 | — |\n| https://www.figma.com/file/abc/Shop | — | target | Shop | — | — |\n\n## Flows\n\nSee https://elsewhere.example/x\n' \
    > "$R/docs/discovery.md"
  dsg "$R"
  { [ "$RC" -eq 0 ] && out_has 'design-link https://www.figma.com/file/rec/Board docs/discovery.md:7 figma' \
    && out_has 'design-link https://app.example.com/orders docs/discovery.md:8 url' \
    && out_has 'design-link https://www.figma.com/file/abc/Shop docs/discovery.md:9 figma' \
    && [ "$(count_lines "$OUT" elsewhere.example)" -eq 0 ] && out_has 'designs: 5 files · 3 links'; } || ok=1
  printf '.agents/sources/brief.md\n' > "$R/src.txt"
  dsg "$R" SOURCES="$R/src.txt"
  { [ "$RC" -eq 0 ] && out_has 'design-link https://www.figma.com/file/abc/Shop .agents/sources/brief.md:2 figma' \
    && [ "$(count_lines "$OUT" 'https://www.figma.com/file/abc/Shop')" -eq 1 ] \
    && out_has 'design-link https://www.figma.com/file/rec/Board docs/discovery.md:7 figma' \
    && out_has 'designs: 5 files · 4 links'; } || ok=1
  [ "$ok" -eq 0 ] && rc=0
fi
check $rc 'recorded Designs link rows stay in the design inventory'

rc=1
if [ "$DSG_OK" -eq 0 ] && R="$(dfix d44)"; then
  ok=0
  printf '.agents/sources/screen.png\n' > "$R/add.txt"
  printf 'booking\n' > "$R/app/designs/Booking · Mobile.html"
  dsg "$R" ADD_TO="$R/add.txt"
  [ "$RC" -eq 0 ] || ok=1
  out_has 'design-skip app/designs/Booking · Mobile.html — the run record cannot hold " · " or a tab in a path; rename the file' || ok=1
  for p in .agents/sources/screen.png "$DFILE/List.html" "$DFILE/Zamówienia.html" .agents/sources/remote.html \
    app/designs/Checkout.pdf; do
    [ "$(grep -cxF -- "$p" "$R/add.txt")" -eq 1 ] || ok=1
  done
  { [ "$(wc -l < "$R/add.txt")" -eq 5 ] && ! grep -qF 'Booking' "$R/add.txt"; } || ok=1
  cp "$R/add.txt" "$WORK/d44-add.txt"
  dsg "$R" ADD_TO="$R/add.txt"
  { [ "$RC" -eq 0 ] && cmp -s "$R/add.txt" "$WORK/d44-add.txt"; } || ok=1
  [ "$ok" -eq 0 ] && rc=0
fi
check $rc 'designs block appends design paths to ADD_TO once'

rc=1
if [ "$DSG_OK" -eq 0 ] && R="$(dfix d45)"; then
  ok=0
  printf 'outside\n' > "$WORK/x.png"
  dsg "$R" EXTRA=app/assets/logo.png
  { [ "$RC" -eq 0 ] && out_has "design app/assets/logo.png $(s12 "$R/app/assets/logo.png") extra"; } || ok=1
  printf 'keep\n' > "$R/add.txt" && cp "$R/add.txt" "$WORK/d45-add.txt"
  for e in ../x.png nope.png .agents/sources/brief.md; do
    dsg "$R" EXTRA="$e" ADD_TO="$R/add.txt"
    { [ "$RC" -eq 3 ] && in_slice "$ERR" 'discover:designs: ' && cmp -s "$R/add.txt" "$WORK/d45-add.txt"; } || ok=1
  done
  dsg "$R" ADD_TO=/nonexistent; [ "$RC" -eq 2 ] || ok=1
  [ "$ok" -eq 0 ] && rc=0
fi
check $rc 'designs block accepts a valid EXTRA and refuses an invalid one'

rc=1
if [ "$DSG_OK" -eq 0 ] && mkdir -p "$WORK/d46" && (cd "$WORK/d46" && git init -q) >/dev/null 2>&1; then
  dsg "$WORK/d46"
  [ "$RC" -eq 0 ] \
    && [ "$OUT" = 'designs: none found — searched .agents/specs/design/Ready, recorded designs, .agents/sources/, design-named directories; links of 0 sources' ] \
    && rc=0
fi
check $rc 'designs block prints none found'

rc=1
if [ "$DSG_OK" -eq 0 ] && [ "$RUNS_OK" -eq 0 ] && R="$(dfix d47)" && mkdir -p "$R/docs" \
  && printf '%s' "$DHEAD" > "$R/docs/discovery.md"; then
  ok=0
  printf '.agents/sources/brief.md\n' > "$R/sources.txt"
  dsg "$R" SOURCES="$R/sources.txt" ADD_TO="$R/sources.txt"
  [ "$RC" -eq 0 ] || ok=1
  delta "$R" "$WORK/d47.txt"
  { [ "$RC" -eq 0 ] && out_has "source $DFILE/List.html $(s12 "$R/$DFILE/List.html") added"; } || ok=1
  runs "$R" STEP=append DELTA="$WORK/d47.txt" SOURCES="$R/sources.txt" MODE=interview AFTER=none OUTCOME='PRD written'
  [ "$RC" -eq 0 ] || ok=1
  printf 'edited\n' >> "$R/$DFILE/List.html"
  delta "$R" "$WORK/d47b.txt"
  { [ "$RC" -eq 0 ] && out_has "source $DFILE/List.html $(s12 "$R/$DFILE/List.html") changed"; } || ok=1
  [ "$ok" -eq 0 ] && rc=0
fi
check $rc 'runs delta hashes design files added through ADD_TO'

# --- 48–57. design intake texts (#514) --------------------------------------------------------------
# between <file> <start prefix> <end prefix> — the lines from the first one starting <start> up to the
# next one starting <end>; empty when the end is missing (never a widened slice).
between() {
  awk -v s="$2" -v e="$3" 'a && index($0, e) == 1 { f = 1; exit } !a && index($0, s) == 1 { a = 1 }
    a { b = b $0 "\n" } END { if (f) printf "%s", b }' "$ROOT/$1"
}
S2A="$(between "$DM" '2a. **Read the designs**' '3. **Existing artifacts')"
rc=0
{ in_slice "$S2A" 'design-render.sh' && in_slice "$S2A" 'mockup-dir' && in_slice "$S2A" 'never opened in a browser'; } || rc=1
check $rc 'discover renders only mockup-dir HTML'

# a requirements PDF or a wiki export in the sources is a text document, read as a source — never a design
rc=0
{ in_slice "$S2A" 'is judged first' && in_slice "$S2A" '*text document*' && in_slice "$S2A" 'never counted as a design' \
  && in_slice "$(between "$DM" '2. **Ingest the sources**' '2a. **Read the designs**')" 'judges a *text document* is read here' \
  && in_slice "$(between "$DM" '2. **Ingest the sources**' '2a. **Read the designs**')" 'note replaced it — stays unread'; } || rc=1
check $rc 'discover reads a text document from the sources as a source not a design'

# continuing without a design is the owner's decision: the no-screen list cites its A-n, no blocking Q-n
rc=0
in_slice "$(between "$DM" '2. **`docs/discovery.md`**' '3. **Definition of Ready gate**')" \
  'without a design** (Phase 0 step 7) the list carries one line citing that `A-n` instead of the' || rc=1
check $rc 'continue without a design cites its A-n for requirements with UI and no screen'

rc=0
for s in 'Derived: has UI' 'none feeding' 'design first with /design-ui' 'continue without a design' \
  'restarts at step 2' 'UI requirements come from the text sources only'; do
  has "$DM" "$s" || rc=1
done
CV1="$(between "$CV" '1. **Scope.**' '2. **Search space.**')"
{ in_slice "$CV1" 'design question' && in_slice "$CV1" 'provisional-acceptance question'; } || rc=1
check $rc 'design question decides on the classified inventory under coverage §6'

BS="$(skeleton "$ROOT/$DB" 2>/dev/null)"
rc=0
[ -n "$BS" ] || rc=1
printf '%s\n' "$BS" > "$WORK/bskel"
for h in '## Users' '## Tasks' '## Screens and states' '## Unknowns' '## Source map' '## Recommendations'; do
  grep -qxF -- "$h" "$WORK/bskel" || rc=1
done
in_slice "$BS" 'provisional' || rc=1
check $rc 'design-first brief template carries the D3 sections'

DG="$(slice "$WORK/dskel" '## Designs' '## Flows')"
rc=0
{ [ -n "$DG" ] && [ -n "$(slice "$WORK/dskel" '## Clarifications' '## Designs')" ] \
  && in_slice "$DG" '### Screen actions' && in_slice "$DG" '### Requirements with UI and no screen' \
  && in_slice "$DG" 'Design-first brief: docs/design-brief.md@' \
  && in_slice "$DG" 'FL-1.A2' && in_slice "$DG" 'R-7' && in_slice "$DG" 'Q-5'; } || rc=1
in_slice "$(slice_to_next "$ROOT/$CV" '## 4. Definition of Ready for PRD')" '### Requirements with UI and no screen' || rc=1
in_slice "$(slice_to_next "$WORK/dskel" '## Definition of Ready')" '### Requirements with UI and no screen' || rc=1
# ## Designs defines no id: backlog-check's inventory is the same with and without it, and a phantom
# id in its first column would show (the negative control)
# the root comes first, as at 13a: with the checker as argv[1] its own main guard would run the CLI
inv() { node --input-type=module -e 'import path from "node:path"; import { pathToFileURL } from "node:url"; const { loadInventory } = await import(pathToFileURL(path.resolve(process.argv[2])).href); console.log([...loadInventory(process.argv[1]).ids.keys()].sort().join(" "));' "$1" "$ROOT/$BC"; }
if mkdir -p "$WORK/i51/docs" && : > "$WORK/i51/docs/PRD.md"; then
  printf '# Discovery — x\n\n- **R-1** — a requirement\n' > "$WORK/i51/docs/discovery.md"
  K0="$(inv "$WORK/i51")"
  printf '# Discovery — x\n\n- **R-1** — a requirement\n\n## Designs\n%s\n' "$DG" > "$WORK/i51/docs/discovery.md"
  K1="$(inv "$WORK/i51")"
  printf '# Discovery — x\n\n- **R-1** — a requirement\n\n## Designs\n%s\n' \
    "$(printf '%s\n' "$DG" | sed 's#^| `[^`]*List\.html` |#| `R-9` |#')" > "$WORK/i51/docs/discovery.md"
  K2="$(inv "$WORK/i51")"
  { [ "$K0" = 'R-1' ] && [ "$K1" = "$K0" ] && [ "$K2" = 'R-1 R-9' ]; } || rc=1
else rc=1; fi
check $rc 'discovery template carries Designs and both DoR copies carry the design item'

rc=0
{ grep -qxF '## S — screen checks' "$ROOT/$RB" && has "$RB" '**S1 A visible action produced nothing**' \
  && grep '^|' "$ROOT/$RB" | grep -q 'S1' && has "$SC" 'S1' && has "$DM" 'S1' \
  && in_slice "$(section "$DM" '## Phase 6 — Critic loop (max 2 rounds)')" 'MOCKUPS:' \
  && in_slice "$(section "$DM" '## Phase 7 — Cross-model review (Codex) — once')" 'IMAGES' \
  && grep -F '| `MOCKUPS` |' "$ROOT/$SC" | grep -qF '/discover'; } || rc=1
check $rc 'rubric S1 is defined mapped and swept and the critic takes designs'

P01="$(section "$DU" '## Phase 0.1 — Screen brief')"
rc=0
for s in 'docs/design-brief.md' 'Source map' 'Recommendations' 'provisional'; do in_slice "$P01" "$s" || rc=1; done
check $rc 'design-ui accepts the design-first brief'

rc=0
ORDER="$DM $AR $GS $GD"
[ -f "$ROOT/docs/TUTORIAL.md" ] && ORDER="$ORDER docs/TUTORIAL.md"
for f in $ORDER; do
  { has "$f" '`/design-ui` after `/architect`' || has "$f" '`/design-ui` is available after `/architect`'; } && { rc=1; echo "  design-ui after architect in: $f"; }
  has "$f" '→ `/design-ui` → `/discover`' || { rc=1; echo "  no design-first order in: $f"; }
done
has "$AR" '`/setup:create-backlog` (Tasks get `Node`' || rc=1
check $rc 'no text places design-ui only after architect'

HG="$(awk '/^\*\*HARD GATE/ { a = 1 } a && /^$/ { exit } a { print }' "$ROOT/$DM")"
rc=0
{ in_slice "$HG" 'docs/design-brief.md' && has "$DM" 'Design-first brief:' && has "$DM" 'provisional' \
  && has "$DM" 'no design was made from it yet'; } || rc=1
check $rc 'discover writes the brief alone and records the acceptance line'

for f in "${FAILS[@]+"${FAILS[@]}"}"; do echo "FAIL [$f]"; done
[ "${#FAILS[@]}" -eq 0 ] || exit 1
echo "prd-contract-test: OK ($NC checks)"
