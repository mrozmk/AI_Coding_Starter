#!/usr/bin/env bash
# Offline smoke of the recorder-and-planner chain behind /setup:create-backlog's final review (#527):
# an example with designs (PRD, discovery with ## Designs, Ready mockups, a PDF page tie, a Figma
# frame tie, a detailed `full` backlog) → checker green → --mockups (set + external) →
# --review-snapshot → --record-review … --by /setup:create-backlog → exactly one baseline →
# --review-gate /setup:delivery-plan fresh → delivery-plan.mjs --write exit 0; --by
# /setup:delivery-plan is refused. The command's own run is QA's headless walk, not this test.
#
# Usage: bash .claude/lib/tests/create-backlog-smoke.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"
BC="$ROOT/.claude/lib/backlog-check.mjs"
DPS="$ROOT/.claude/lib/delivery-plan.mjs"
FX="$ROOT/.claude/lib/tests/fixtures/check-backlog-design"
N=0
fail() { echo "create-backlog-smoke: FAIL — $1"; [ -s "${OUT:-}" ] && sed 's/^/  | /' "$OUT"; exit 1; }
ok() { N=$((N + 1)); echo "ok: $1"; }

T="$(mktemp -d)/project"
OUT="$(dirname "$T")/out"
mkdir -p "$T" && cp -R "$FX/." "$T/" && rm -f "$T/EXPECTED.md" || fail "fixture copy"
git -C "$T" init -q && git -C "$T" add -A \
  && git -C "$T" -c user.name=smoke -c user.email=smoke@example.invalid -c commit.gpgsign=false commit -qm fixture \
  || fail "git init of the copy"

# 1. A PDF page and a Figma frame tie on E1-2, and the screen map naming the three Ready mockups.
printf '%%PDF-1.4\nflows\n' > "$T/docs/flows.pdf"
E1="$T/.agents/backlog/E1-reading-list.md"
awk '/^\*\*Mockups:\*\* \.agents\/specs\/design\/Ready\/reading\/Book\.html/ { $0 = $0 ", docs/flows.pdf#page=2, https://www.figma.com/design/AbC123/Shop?node-id=1-2" } { print }' \
  "$E1" > "$E1.t" && mv "$E1.t" "$E1"
grep -qF 'docs/flows.pdf#page=2, https://www.figma.com/design/AbC123/Shop?node-id=1-2' "$E1" || fail "the tie line was not extended"
sha() { shasum -a 256 "$T/$1" | cut -c1-12; }
R=.agents/specs/design/Ready/reading
{
  printf '\n## Designs\n\n| Design | sha12 | Status | Screen | Serves | States seen |\n|---|---|---|---|---|---|\n'
  for s in List Book History; do printf '| `%s/%s.html` | %s | target | %s | FL-1.A1 | — |\n' "$R" "$s" "$(sha "$R/$s.html")" "$s"; done
} >> "$T/docs/discovery.md"
ok "example with designs prepared"

# 2. The checker is green.
node "$BC" --root "$T" > "$OUT" 2>&1 || fail "the checker refuses the example"
ok "checker exit 0"

# 3. The design set: the PDF page and the three HTML files; the Figma frame in external.
node "$BC" --root "$T" --mockups > "$OUT" 2>&1 || fail "--mockups"
jq -e --arg r "$R" '(.mockups | map(.path)) == ["\($r)/Book.html", "\($r)/History.html", "\($r)/List.html", "docs/flows.pdf#page=2"]
  and .external == [{locator: "https://www.figma.com/design/AbC123?node-id=1-2", tasks: ["E1-2"]}]
  and .rejected == []' "$OUT" >/dev/null || fail "--mockups set, external or rejected"
MOCKUPS="$(jq '.mockups | length' "$OUT")"
ok "--mockups lists the set and the external frame"

# 4. The snapshot hashes the PDF as its file.
node "$BC" --root "$T" --review-snapshot --out "$T/../snap.json" > "$OUT" 2>&1 || fail "--review-snapshot"
jq -e 'has("docs/flows.pdf") and (keys | map(select(test("#page|figma"))) | length == 0)' "$T/../snap.json" >/dev/null \
  || fail "the snapshot lacks docs/flows.pdf or holds a locator"
ok "--review-snapshot hashes the PDF file"

# 5. The record by /setup:create-backlog leaves one baseline.
node "$BC" --root "$T" --record-review --mode detail --scope all --verdict ship --design "ran:$MOCKUPS" \
  --snapshot "$T/../snap.json" --by /setup:create-backlog > "$OUT" 2>&1 || fail "--record-review"
grep -q '^Baseline: recorded' "$OUT" || fail "no baseline recorded"
jq -e '.baseline.by == "/setup:create-backlog"' "$T/.agents/backlog/review-baseline.json" >/dev/null || fail "baseline.by"
ok "--record-review --by /setup:create-backlog records the baseline"

# 6. The consumer's gate reads it fresh.
node "$BC" --root "$T" --review-gate /setup:delivery-plan > "$OUT" 2>&1 || fail "the gate refuses the recorded baseline"
grep -qF 'backlog review: fresh' "$OUT" || fail "the gate is not fresh"
ok "--review-gate /setup:delivery-plan fresh"

# 7. The planner writes the plan with no further review (no --root flag: run from the copy).
( cd "$T" && node "$DPS" --write ) > "$OUT" 2>&1 || fail "delivery-plan.mjs --write"
[ -f "$T/.agents/backlog/delivery-plan.md" ] || fail "no .agents/backlog/delivery-plan.md"
ok "delivery-plan.mjs --write exit 0"

# 8. /setup:delivery-plan is no review writer any more.
node "$BC" --root "$T" --record-review --mode detail --scope all --verdict ship --design "ran:$MOCKUPS" \
  --snapshot "$T/../snap.json" --by /setup:delivery-plan > "$OUT" 2>"$OUT.err"
rc=$?
[ "$rc" -eq 2 ] || fail "--by /setup:delivery-plan exit $rc, want 2"
grep -qF -- '--by must be one of' "$OUT.err" || { cat "$OUT.err" >> "$OUT"; fail "the refusal does not name the writers"; }
ok "--by /setup:delivery-plan refused"

echo "create-backlog-smoke: OK ($N checks)"
