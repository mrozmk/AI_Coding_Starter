#!/usr/bin/env bash
# Offline contract test of the PRD shape and trace contract (.claude/skills/discover/prd-contract.md):
# its ten sections and key rules, the pointer above both template skeletons, and the two example
# projects under fixtures/prd-contract/ — both pass backlog-check.mjs; the new one carries no goal,
# stakeholder map or PRD quality row, its R-n trace discovery flows and rules, its qualities live
# under ## Qualities of a reviewed architecture and its stories pair each critical activity with the
# R-n that traces it; two negative copies make the checker fail. Text checks and checker runs only;
# slices fail closed. Prints `ok: <label>` per case.
#
# Usage: bash .claude/lib/tests/prd-contract-test.sh [root]   (default: this checkout)
set -u
# Always absolute: case 13a builds a file:// URL from it.
ROOT="$(cd "${1:-$(dirname "$0")/../../..}" && pwd)" || exit 2

CT=.claude/skills/discover/prd-contract.md
PT=.claude/skills/discover/prd-template.md
AT=.claude/skills/architect/architecture-template.md
BC=.claude/lib/backlog-check.mjs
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

{ in_slice "$C6" 'backlog-check.mjs:1105-1109' && in_slice "$C6" 'backlog-check.mjs:1100-1104' \
  && in_slice "$C6" 'Traces —' && in_slice_i "$C6" 'same-story pair'; }
check $? 'contract states the direct story trace and its checker lines'

{ in_slice "$C7" '## Qualities' && in_slice_i "$C7" 'one definition' && in_slice_i "$C7" 'one sequence' \
  && in_slice "$C7" '## NFR → decision map' && in_slice "$C7" 'superseded by NFR-m per D-k' \
  && in_slice "$C7" '/update-backlog'; }
check $? 'contract states one definition per NFR, one sequence, the citing map'

in_slice "$C8" '## Handoff notes for /architect'
check $? 'contract states the handoff section'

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

for f in "${FAILS[@]+"${FAILS[@]}"}"; do echo "FAIL [$f]"; done
[ "${#FAILS[@]}" -eq 0 ] || exit 1
echo "prd-contract-test: OK ($NC checks)"
