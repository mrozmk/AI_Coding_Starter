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
# Text checks and checker runs only; slices fail closed. Prints `ok: <label>` per case.
#
# Usage: bash .claude/lib/tests/prd-contract-test.sh [root]   (default: this checkout)
set -u
# Always absolute: case 13a builds a file:// URL from it.
ROOT="$(cd "${1:-$(dirname "$0")/../../..}" && pwd)" || exit 2

CT=.claude/skills/discover/prd-contract.md
PT=.claude/skills/discover/prd-template.md
DT=.claude/skills/discover/discovery-template.md
AR=.claude/commands/architect.md
AT=.claude/skills/architect/architecture-template.md
BC=.claude/lib/backlog-check.mjs
PB=.claude/lib/prime-ba.mjs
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
prd_lib() { mkdir -p "$1/.claude/lib" && cp "$ROOT/.claude/lib/backlog-check.mjs" "$ROOT/.claude/lib/yaml-subset.mjs" "$1/.claude/lib/"; }
showed() { case "$OUT" in "section $1: $2 sum="*) return 0 ;; esac; return 1; }
# norm <file> — a body joined the block's way: `> ` stripped, `*` `_` backticks dropped, one space.
norm() {
  awk '{ t = $0; if (t !~ /[^[:space:]]/) next; sub(/^[[:space:]]*>[[:space:]]?/, "", t)
    gsub(/[*_`]/, "", t); gsub(/[[:space:]]+/, " ", t); sub(/^ /, "", t); sub(/ $/, "", t)
    s = (s == "" ? t : s " " t) } END { print s }' "$1"
}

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
  want='Written by /architect as a digest of docs/architecture.md. Until then: pending /architect.'
  ok=0
  for n in 9 10; do
    run_sec "$WORK/tpl" STEP=show SECTION="$n" OUT="$WORK/t$n"
    { [ "$RC" -eq 0 ] && showed "$n" placeholder && [ "$(norm "$WORK/t$n")" = "$want" ]; } || ok=1
  done
  [ "$ok" -eq 0 ] && rc=0
fi
check $rc 'PRD template §9 and §10 classify placeholder for /architect'

DS="$(skeleton "$ROOT/$DT" 2>/dev/null)"
HN="$(printf '%s\n' "$DS" > "$WORK/dskel" && slice_to_next "$WORK/dskel" '## Handoff notes for /architect')"
rc=0
{ [ -n "$DS" ] && grep -qxF '## Handoff notes for /architect' "$WORK/dskel" \
  && printf '%s\n' "$HN" | grep -F '" — <file>:' | grep -q '^- "' \
  && in_slice "$DS" 'owner product owner'; } || rc=1
grep -qxF -e '## Stakeholders' -e '## Risks & pre-mortem' "$WORK/dskel" && rc=1
for s in 'G-n' 'NFR-n' 'Decision latency' 'Appetite'; do in_slice "$DS" "$s" && rc=1; done
check $rc 'discovery template carries the handoff notes and no stakeholder or risk section'

for f in "${FAILS[@]+"${FAILS[@]}"}"; do echo "FAIL [$f]"; done
[ "${#FAILS[@]}" -eq 0 ] || exit 1
echo "prd-contract-test: OK ($NC checks)"
