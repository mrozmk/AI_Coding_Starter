#!/usr/bin/env bash
# Offline smoke for the backlog → GitHub sync: the adapter's sync ops (create-issue, markers,
# sub-issues, add-sub-issue, project-add) and github-sync.mjs on top of them. `gh` is the shared
# stub (gh-stub.sh): every call is logged, so "no write call" is checked against the log.
# Bash 3.2 compatible (macOS /bin/bash) — run it with /bin/bash, like the harness does.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/team-smoke-lib.sh"
smoke_init

TRK="bash .claude/lib/team-tracker.sh"
SYNC="node .claude/lib/github-sync.mjs"
P="$MAIN/.claude/project-profile.json"
B="$MAIN/.agents/backlog.md"
GH_DIR="$WORK/gh"
GH_LOG="$WORK/gh.log"
export GH_DIR GH_LOG
mkdir -p "$GH_DIR"
. "$(dirname "${BASH_SOURCE[0]}")/gh-stub.sh"
gh_stub_install
cp "$SRC/.claude/lib/github-sync.mjs" "$SRC/.claude/lib/backlog-check.mjs" "$SRC/.claude/lib/yaml-subset.mjs" \
  "$SRC/.claude/lib/prime-ba.mjs" "$SRC/.claude/lib/plan-owner.mjs" "$SRC/.claude/lib/backlog-source.sh" "$MAIN/.claude/lib/"

TOP_GH='{repo: "owner/repo", project_owner: "owner", project_number: 2, project_id: "PVT_x",
  status_field_id: "PVTSSF_x", status_options: {started: "opt-started", delivered: "opt-delivered"}}'
solo() { jq -n "{schema: 1, tracker: \"github\", github: $TOP_GH} | ${1:-.}" > "$P"; }
writes() { grep -cE 'issue create|-X POST|item-add|item-edit' "$GH_LOG" | tr -d ' '; }
creates() { grep -c 'issue create' "$GH_LOG" | tr -d ' '; }
fx_reset() {
  echo '[]' > "$GH_DIR/issues.json"; echo '[]' > "$GH_DIR/comments.json"
  echo '[]' > "$GH_DIR/items.json"; rm -f "$GH_DIR"/subs-*.json
  jq -n '{fields: [{id: "PVTSSF_x", name: "Status", options: [{id: "opt-started", name: "In Progress"},
    {id: "opt-delivered", name: "Delivered"}]}]}' > "$GH_DIR/fields.json"
  : > "$GH_LOG"
}
issue() {  # issue <n> <body> — append an issue to the stub's list
  jq --argjson n "$1" --arg b "$2" '. + [{number: $n, title: "x", body: $b}]' "$GH_DIR/issues.json" \
    > "$GH_DIR/t" && mv "$GH_DIR/t" "$GH_DIR/issues.json"
}
E0F="$MAIN/.agents/backlog/E0-foundation.md"
backlog() {  # backlog [E0-2 Jira cell] [structure] — the minimal valid backlog (+ its Epic file) the checker accepts
  # `structure`: **Detail:** structure, and E0-2 has a Summary line but no criterion yet.
  local detail=full
  [ "${2:-}" = structure ] && detail=structure
  mkdir -p "$MAIN/.agents" "$MAIN/docs"
  rm -rf "$MAIN/.agents/backlog"
  mkdir -p "$MAIN/.agents/backlog"
  printf '# PRD — Demo\n\n## 3. Goals\n- **G-1** — ship\n' > "$MAIN/docs/PRD.md"
  cat > "$B" <<EOF
# Demo — Backlog (Epics + Tasks)
**Date:** 2026-10-10 · **Source PRD:** \`docs/PRD.md\` · **Jira namespace:** \`demo\` · **Sizes:** M=4 · H=8 · XH=16 points (currency, not hours) · **Detail:** $detail

## Epic map
| Epic | Title | Outcome | Key assumption | Pts | Depends on | Jira |
|------|-------|---------|----------------|-----|------------|------|
| E0 | Foundation | skeleton | monolith is enough | 12 | — | — |

**E0** — appetite: small · cut first: nothing

## Task table
| ID | Epic | Task | Type | Size | Pts | Depends on | Scope | Node | Traces | Status | Jira | Ref |
|----|------|------|------|------|-----|------------|-------|------|--------|--------|------|-----|
| E0-1 | E0 | Project scaffold | tech | H | 8 | — | CORE | — | — | TODO | — | — |
| E0-2 | E0 | Auth skeleton | tech | M | 4 | E0-1 | CORE | — | — | TODO | ${1:-—} | — |

## Story map
<!-- storymap:begin -->
x
<!-- storymap:end -->

## External blockers
- none

## Open questions
- none

## Consciously out of scope
- none
EOF
  # Every synced Task is complete (Summary, Goal, In scope, Out of scope); structure mode keeps E0-2 without criteria.
  local e02="$E02_PROSE
### Acceptance criteria
- **E0-2.AC1** — Given no session, when a protected route is hit, then 401."
  [ "$detail" = structure ] && e02="$E02_PROSE"
  cat > "$E0F" <<EOF
# E0 — Foundation

## E0-1 — Project scaffold
$E01_BLOCK

## E0-2 — Auth skeleton
$e02
EOF
  stamp
}
E01_BLOCK='**Summary:** the repo builds and tests from a clean clone.
**Goal:** a clean clone passes its tests
**In scope:** the build and the test runner
**Out of scope:** deployment
### Acceptance criteria
- **E0-1.AC1** — Given a clean clone, when tests run, then they pass.'
E02_PROSE='**Summary:** a protected route refuses a caller without a session.
**Goal:** callers without a session are refused
**In scope:** the session check on protected routes
**Out of scope:** sign-up and password reset'
stamp() {  # stamp — a whole ship review recorded as /check-backlog records it (line + review baseline)
  local mode=detail design=skipped n
  grep -q '\*\*Detail:\*\* structure' "$B" && mode=structure
  # A non-empty design set records a baseline only as reviewed (K13): count it.
  n="$(cd "$MAIN" && node .claude/lib/backlog-check.mjs --mockups | jq '.mockups | length')" || fail "stamp: --mockups"
  [ "$n" -gt 0 ] && design="ran:$n"
  # Relative to the cwd, as the other cases call it: through the /var → /private/var symlink of a
  # mktemp path the checker's entry guard does not match and it prints nothing.
  (cd "$MAIN" && node .claude/lib/backlog-check.mjs --review-snapshot --out "$WORK/snap.json" \
    && node .claude/lib/backlog-check.mjs --record-review --mode "$mode" --scope all --verdict ship --design "$design" \
      --snapshot "$WORK/snap.json" --by /check-backlog) > "$WORK/stamp" 2>&1 || fail "stamp: record-review: $(cat "$WORK/stamp")"
  grep -q '^Baseline: recorded' "$WORK/stamp" || fail "stamp: no baseline recorded: $(cat "$WORK/stamp")"
}
DES="$MAIN/.agents/specs/design/Ready"
backlog_full() {  # backlog_full — backlog() plus E0-2's Node auth (system.yaml), Traces AD-1 (architecture.md) and two mockup ties, one missing
  backlog
  mkdir -p "$MAIN/docs/map" "$DES"
  cat > "$MAIN/docs/map/system.yaml" <<'EOF'
schema: 1
nodes:
  - id: platform-core
    name: Platform Core
    kind: trunk
  - id: identity
    name: Identity
    kind: branch
    parent: platform-core
    subdomain: generic
  - id: auth
    name: Authentication
    kind: leaf
    parent: identity
EOF
  cat > "$MAIN/docs/architecture.md" <<'EOF'
# Architecture — Demo

## Decisions

| AD | Context | Dimension | Decision | Binds | Prevents | Rule | Status | Evidence |
|---|---|---|---|---|---|---|---|---|
| AD-1 | all | deployment unit | modular monolith, one deployable | both contexts ship as modules of one application | per-service ops cost before the product has users | A context ships separately only with an `AD-n` naming its reason. | active | — |
EOF
  printf '<html></html>\n' > "$DES/login.html"
  sed -i.bak '/^| E0-2 | /s/| CORE | — | — |/| CORE | auth | AD-1 |/' "$B" && rm -f "$B.bak"
  awk '{ print } /^\*\*Out of scope:\*\* sign-up and password reset$/ {
    print "**Mockups:** .agents/specs/design/Ready/login.html, .agents/specs/design/Ready/missing.html" }' "$E0F" > "$E0F.t" \
    && mv "$E0F.t" "$E0F"
  stamp
}
body_of() {  # body_of <row id> — the stub issue body of that row's cell → $WORK/body
  jq -r --argjson n "$(cell "$1" | tr -d '#')" '.[] | select(.number == $n) | .body' "$GH_DIR/issues.json" > "$WORK/body"
}
cell() {  # cell <row id> — that row's Jira cell (Epic: last column; Task: second to last)
  awk -F'|' -v id="$1" '{ k = $2; gsub(/ /, "", k) }
    k == id { c = (id ~ /-/) ? $(NF-2) : $(NF-1); gsub(/^ +| +$/, "", c); print c }' "$B"
}

# ================================================================================================
# (1) adapter: markers / create-issue — a marker on ANY line, full enumeration, ambiguity refused
# ================================================================================================
solo; fx_reset
issue 5 $'body\n<!-- backlog-hash:aaa -->\n<!-- backlog:demo:E0-1 -->\na human note added later'
issue 6 $'<!-- backlog:demo:E0 -->'
run "$MAIN" $TRK markers --prefix '<!-- backlog:demo:' --out "$WORK/m.json"
expect 0 "markers=2" "markers finds a marker that is not the last line"
jq -e '.["<!-- backlog:demo:E0-1 -->"] == [{number: 5, hash: "aaa"}]
  and .["<!-- backlog:demo:E0 -->"] == [{number: 6, hash: null}]' "$WORK/m.json" >/dev/null \
  || fail "markers output shape"
jq -n '[range(40)] | map({number: (700 + .), title: "y", body: "z"})' > "$GH_DIR/t"
jq -s 'add' "$GH_DIR/issues.json" "$GH_DIR/t" > "$GH_DIR/t2" && mv "$GH_DIR/t2" "$GH_DIR/issues.json"
export STUB_GH_PAGE2_FAIL=1
rm -f "$WORK/m2.json"
run "$MAIN" $TRK markers --prefix '<!-- backlog:demo:' --out "$WORK/m2.json"
unset STUB_GH_PAGE2_FAIL
expect 4 "recoverable" "a failed page 2 is recoverable, never a short marker list"
[ ! -e "$WORK/m2.json" ] || fail "a failed markers run still wrote its output"

printf 'text\n<!-- backlog:demo:E0-1 -->\n' > "$WORK/b1.md"
run "$MAIN" $TRK create-issue --marker '<!-- backlog:demo:E0-1 -->' --title t --body-file "$WORK/b1.md"
expect 0 "exists 5" "create-issue finds the marker above a human note — no duplicate"
grep -q "^project: \(added\|exists\)$" "$WORK/out" || fail "create-issue printed no project line ($(cat "$WORK/out"))"
echo "PASS create-issue finds the marker above a human note — no duplicate"
printf 'no marker here\n' > "$WORK/b2.md"
run "$MAIN" $TRK create-issue --marker '<!-- backlog:demo:E0-9 -->' --title t --body-file "$WORK/b2.md"
expect 2 "must be a line of" "create-issue refuses a body without its marker"
issue 7 $'<!-- backlog:demo:E0 -->'
printf '<!-- backlog:demo:E0 -->\n' > "$WORK/b3.md"
run "$MAIN" $TRK create-issue --marker '<!-- backlog:demo:E0 -->' --title t --body-file "$WORK/b3.md"
expect 4 "matches 2 issues" "two issues with one marker are refused, never one picked"
[ "$(creates)" = 0 ] || fail "create-issue created despite a hit"

# ================================================================================================
# (2) adapter: sub-issues / add-sub-issue / project-add — idempotent over the full list
# ================================================================================================
fx_reset
issue 5 'a task'; issue 6 'an epic'
run "$MAIN" $TRK add-sub-issue 6 5
expect 0 "added" "a missing sub-issue is added"
jq -e '. == [{number: 5}]' "$GH_DIR/subs-6.json" >/dev/null || fail "the stub did not record the sub-issue"
run "$MAIN" $TRK add-sub-issue 6 5
expect 0 "exists" "a second add-sub-issue is a no-op"
[ "$(grep -c -- '-X POST' "$GH_LOG" | tr -d ' ')" = 1 ] || fail "the second add-sub-issue posted"
echo "PASS a second add-sub-issue is a no-op"
jq -n '[range(35)] | map({number: (900 + .)})' > "$GH_DIR/subs-8.json"
export STUB_GH_PAGE2_FAIL=1
run "$MAIN" $TRK add-sub-issue 8 5
unset STUB_GH_PAGE2_FAIL
expect 4 "recoverable" "a partial sub-issue list is recoverable — never 'not there, add it'"
[ "$(grep -c -- '-X POST' "$GH_LOG" | tr -d ' ')" = 1 ] || fail "a partial list still posted"
run "$MAIN" $TRK sub-issues 8 --out "$WORK/s8.json"
expect 0 "sub_issues=35" "sub-issues reads every page"

run "$MAIN" $TRK project-add 5
expect 0 "added" "an issue off the board is added"
run "$MAIN" $TRK project-add 5
expect 0 "exists" "a second project-add is a no-op"
[ "$(grep -c 'item-add' "$GH_LOG" | tr -d ' ')" = 1 ] || fail "the second project-add added again"
jq '. + [{id: "dup", status: null, content: {type: "Issue", number: 5, repository: "owner/repo"}}]' \
  "$GH_DIR/items.json" > "$GH_DIR/t" && mv "$GH_DIR/t" "$GH_DIR/items.json"
run "$MAIN" $TRK project-add 5
expect 4 "refusing to guess" "two board items for one issue are refused"
solo '.github = {repo: "owner/repo"}'
: > "$GH_LOG"
run "$MAIN" $TRK project-add 5
expect 0 "skipped (no project)" "project-add without a Project skips"
[ ! -s "$GH_LOG" ] || fail "project-add without a Project called gh"

# ================================================================================================
# (3) github-sync: --preview and an unconfirmed --apply write nothing — not even a found orphan
# ================================================================================================
solo; fx_reset; backlog
issue 40 $'old body\n<!-- backlog:demo:E0-1 -->'   # an orphan: created by a crashed run, cell empty
cp "$B" "$WORK/backlog.before"
run "$MAIN" $SYNC --preview
expect 0 "nothing written" "preview runs"
has "E0 create" "$WORK/out" || fail "preview does not plan the Epic"
has "E0-1 recover #40" "$WORK/out" || fail "preview does not show the orphan as a recover"
has "<!-- backlog:demo:E0-2 -->" "$WORK/out" || fail "preview does not show the exact body with its marker"
has "E0-2.AC1" "$WORK/out" || fail "preview body lacks the AC"
[ "$(writes)" = 0 ] || { sed 's/^/  | /' "$GH_LOG"; fail "preview made a write call"; }
cmp -s "$B" "$WORK/backlog.before" || fail "preview changed the backlog"
: > "$GH_LOG"
run "$MAIN" $SYNC --epic E0 --apply
expect 2 "confirmation required" "apply without --yes is refused"
[ ! -s "$GH_LOG" ] || fail "an unconfirmed apply called gh at all"
cmp -s "$B" "$WORK/backlog.before" || fail "an unconfirmed apply wrote the recovered cell"
run "$MAIN" $SYNC --apply --yes
expect 2 "needs --epic" "apply without an Epic group is refused"

# ================================================================================================
# (4) github-sync --apply --yes: create, recover, link, board, verify — then a second run is a no-op
# ================================================================================================
: > "$GH_LOG"
run "$MAIN" $SYNC --epic E0 --apply --yes
expect 0 "apply E0: 2 created · 1 recovered · 3 verified" "apply creates the Epic and E0-2, recovers E0-1"
E0N="$(cell E0)"; T1="$(cell E0-1)"; T2="$(cell E0-2)"
[ "$T1" = "#40" ] || fail "the orphan was not recovered into the cell (got '$T1')"
[[ "$E0N" =~ ^#[0-9]+$ && "$T2" =~ ^#[0-9]+$ ]] || fail "cells not verified: E0=$E0N E0-2=$T2"
jq -e --argjson a 40 --argjson b "${T2#\#}" '[.[].number] | sort == ([$a, $b] | sort)' \
  "$GH_DIR/subs-${E0N#\#}.json" >/dev/null || fail "the Tasks are not sub-issues of the Epic"
[ "$(jq 'length' "$GH_DIR/items.json")" = 3 ] || fail "not every row is on the board"
jq -e --arg t2 "${T2#\#}" '[.[] | select(.number == ($t2 | tonumber))][0].body
  | test("Depends on:\\*\\* #40 \\(E0-1\\)")' "$GH_DIR/issues.json" >/dev/null \
  || fail "E0-2's body does not name its dependency's issue number"
[ "$(creates)" = 2 ] || fail "expected 2 creates, got $(creates)"
[ "$(grep -c 'item-add' "$GH_LOG" | tr -d ' ')" = 3 ] || fail "expected one item-add per row (2 by create, 1 recovered), got $(grep -c 'item-add' "$GH_LOG")"
[ "$(grep -c 'project: (added by create)' "$WORK/out" | tr -d ' ')" = 2 ] || fail "the created rows were added to the board again"
cp "$B" "$WORK/backlog.synced"
: > "$GH_LOG"
# The first apply wrote `Jira` cells — a review stays fresh (the review fingerprint ignores them).
run "$MAIN" $SYNC --epic E0 --apply --yes
expect 0 "0 created · 0 recovered · 3 verified" "a second apply is a no-op"
[ "$(writes)" = 0 ] || { sed 's/^/  | /' "$GH_LOG"; fail "a second apply wrote to GitHub"; }
cmp -s "$B" "$WORK/backlog.synced" || fail "a second apply changed the backlog"
echo "PASS: a second apply is a no-op"

# A backlog edit after the sync is reported, never pushed — the criterion lives in the Epic file.
sed -i.bak 's/then 401\./then 401 with a reason./' "$E0F" && rm -f "$E0F.bak"
run "$MAIN" $SYNC --preview
expect 1 "backlog review: stale — run /check-backlog before /github-sync" "an edit after the review is refused"
echo "PASS: an edit after the review is refused"
cp "$B" "$WORK/backlog.edited"
run "$MAIN" $SYNC --preview --unchecked
expect 0 "2 changed since sync" "an AC edit after the sync is reported"
cmp -s "$B" "$WORK/backlog.edited" || fail "a preview --unchecked changed the backlog"
has "E0-2 synced ${T2} [changed since sync]" "$WORK/out" || fail "the edited row is not named"
# E0-1 is the recovered orphan, whose body was never this sync's; the Epic is untouched.
grep -qx -- "- E0 synced ${E0N}" "$WORK/out" || fail "the unchanged Epic is flagged"

# ================================================================================================
# (5) refusals before any write: identity conflict, ambiguity, capacity, another tracker's key
# ================================================================================================
fx_reset; backlog '#999'
issue 41 $'<!-- backlog:demo:E0-2 -->'
run "$MAIN" $SYNC --epic E0 --apply --yes
expect 1 "the cell says #999 but the marker is on #41" "a cell/marker conflict stops the group"
[ "$(writes)" = 0 ] || fail "a conflict still wrote"

fx_reset; backlog
issue 42 $'<!-- backlog:demo:E0-1 -->'; issue 43 $'<!-- backlog:demo:E0-1 -->'
run "$MAIN" $SYNC --preview
expect 1 "resolve the duplicate by hand" "a marker on two issues stops the group"

fx_reset; backlog
issue 44 $'<!-- backlog:demo:E0 -->'
jq -n '[range(99)] | map({number: (800 + .)})' > "$GH_DIR/subs-44.json"
run "$MAIN" $SYNC --epic E0 --apply --yes
expect 1 "GitHub allows 100 per parent" "the sub-issue limit is checked before any write"
[ "$(writes)" = 0 ] || fail "the capacity refusal still wrote"

fx_reset; backlog 'ABC-7'
run "$MAIN" $SYNC --preview
expect 1 "another tracker's" "a Jira key in the cell is refused"

solo '.tracker = "jira"'; fx_reset; backlog
run "$MAIN" $SYNC --preview
expect 3 "needs tracker=github" "tracker=jira is refused"

# ================================================================================================
# (5b) the review gate: none refused, --unchecked previews nothing, records at apply, refuses again
# ================================================================================================
solo; fx_reset; backlog
sed -i.bak '/^\*\*Last check:\*\*/d' "$B" && rm -f "$B.bak"; cp "$B" "$WORK/backlog.nr"
rm -f "$MAIN/.agents/backlog/review-baseline.json"
run "$MAIN" $SYNC --preview
expect 1 "backlog review: none — run /check-backlog before /github-sync" "a backlog with no review is refused"
cmp -s "$B" "$WORK/backlog.nr" || fail "a refused preview changed the backlog"
[ "$(writes)" = 0 ] || fail "a refused preview wrote to GitHub"
echo "PASS: a backlog with no review is refused"
run "$MAIN" $SYNC --preview --unchecked
expect 0 "nothing written" "preview --unchecked writes nothing"
cmp -s "$B" "$WORK/backlog.nr" || fail "a preview --unchecked changed the backlog"
echo "PASS: preview --unchecked writes nothing"
run "$MAIN" $SYNC --epic E0 --apply --yes --unchecked
expect 0 "verified" "apply --unchecked records the skip field"
grep -qE '^\*\*Last check:\*\* — · unchecked: [0-9]{4}-[0-9]{2}-[0-9]{2} by .+ via /github-sync$' "$B" || fail "the skip field is missing"
[[ "$(cell E0-2)" =~ ^#[0-9]+$ ]] || fail "rows shifted by the inserted line"
echo "PASS: apply --unchecked records the skip field"
run "$MAIN" $SYNC --preview
expect 1 "backlog review: none" "the next run without --unchecked refuses again"
echo "PASS: the next run without --unchecked refuses again"

# ================================================================================================
# (5c) two Epic groups after one review: the first group's cells keep the review fresh
# ================================================================================================
solo; fx_reset; backlog
awk '{ print }
  /^\| E0 \| Foundation / { print "| E1 | Billing | invoices | one currency | 4 | E0 | — |" }
  /^\*\*E0\*\* — / { print "**E1** — appetite: small · cut first: nothing" }
  /^\| E0-2 \| / { print "| E1-1 | E1 | Invoice stub | tech | M | 4 | E0-2 | MUST | — | — | TODO | — | — |" }' \
  "$B" > "$B.t" && mv "$B.t" "$B"
printf '# E1 — Billing\n\n## E1-1 — Invoice stub\n**Summary:** an order gets one invoice.\n**Goal:** every order is billed once\n**In scope:** the invoice stub\n**Out of scope:** refunds\n### Acceptance criteria\n- **E1-1.AC1** — Given an order, when billed, then one invoice.\n' \
  > "$MAIN/.agents/backlog/E1-billing.md"
sed -i.bak '/^\*\*Last check:\*\*/d' "$B" && rm -f "$B.bak"; stamp
run "$MAIN" node .claude/lib/backlog-check.mjs
expect 0 "" "the two-Epic fixture passes the checker"
run "$MAIN" $SYNC --epic E0 --apply --yes
expect 0 "apply E0:" "the first group applies on a fresh review"
run "$MAIN" $SYNC --epic E1 --apply --yes
expect 0 "apply E1: 2 created" "the second group applies without --unchecked after the first wrote cells"
[[ "$(cell E1)" =~ ^#[0-9]+$ && "$(cell E1-1)" =~ ^#[0-9]+$ ]] || fail "E1 cells not verified"
jq -e --argjson t "$(cell E1-1 | tr -d '#')" '[.[].number] | index($t) != null' \
  "$GH_DIR/subs-$(cell E1 | tr -d '#').json" >/dev/null || fail "E1-1 is not a sub-issue of E1"
echo "PASS: the second group applies without --unchecked after the first wrote cells"

# ================================================================================================
# (5d) the review baseline: partial, rethink, a changed input, a structure backlog
# ================================================================================================
solo; fx_reset; backlog
record_e0() {  # record_e0 <verdict> — a scoped E0 review run, as /check-backlog --epic E0 records it → $WORK/rec
  (cd "$MAIN" && node .claude/lib/backlog-check.mjs --review-snapshot --out "$WORK/snap.json" \
    && node .claude/lib/backlog-check.mjs --record-review --mode detail --scope E0 --verdict "$1" --design skipped \
      --snapshot "$WORK/snap.json" --by /check-backlog) > "$WORK/rec" 2>&1 || fail "record_e0 $1: $(cat "$WORK/rec")"
}
SPEC="$MAIN/.agents/specs/2026-10-10-auth.md"
record_e0 rethink
run "$MAIN" $SYNC --preview
expect 1 "backlog review: none — the last review ended rethink" "a rethink review is refused"
[ "$(writes)" = 0 ] || fail "a refused preview wrote to GitHub"
echo "PASS: a rethink review is refused"

rm -f "$MAIN/.agents/backlog/review-baseline.json"
record_e0 ship
run "$MAIN" $SYNC --preview
expect 1 "backlog review: none — no review baseline" "a partial review is refused"
[ "$(writes)" = 0 ] || fail "a refused preview wrote to GitHub"
echo "PASS: a partial review is refused"

stamp
printf '# Architecture\n' > "$MAIN/docs/architecture.md"
run "$MAIN" $SYNC --preview
expect 1 "backlog review: stale — changed since the baseline:" "a changed architecture is refused"
has "docs/architecture.md" "$WORK/out" || fail "a changed architecture is refused — the input is not named"
[ "$(writes)" = 0 ] || fail "a refused preview wrote to GitHub"
echo "PASS: a changed architecture is refused"

rm "$MAIN/docs/architecture.md"
mkdir -p "$MAIN/.agents/specs"
printf '# Design: auth\n\n**Date:** 2026-10-10\n**Status:** Approved\n\n## Acceptance Criteria\n\n- **E0-2.AC1** — Given no session, when a protected route is hit, then 401.\n' > "$SPEC"
sed -i.bak '/^| E0-2 | /s/| TODO | — | — |$/| WIP | — | .agents\/specs\/2026-10-10-auth.md |/' "$B" && rm -f "$B.bak"
stamp
run "$MAIN" $SYNC --preview
expect 0 "backlog review: fresh — baseline " "a fresh review with an approved spec in Ref previews"
sed -i.bak 's/then 401\./then 401 with a reason./' "$SPEC" && rm -f "$SPEC.bak"
run "$MAIN" $SYNC --preview
expect 1 "backlog review: stale — changed since the baseline:" "a changed referenced spec is refused"
has "E0-2" "$WORK/out" || fail "a changed referenced spec is refused — the Task is not named"
[ "$(writes)" = 0 ] || fail "a refused preview wrote to GitHub"
echo "PASS: a changed referenced spec is refused"

sed -i.bak 's/then 401 with a reason\./then 401./' "$SPEC" && rm -f "$SPEC.bak"
stamp
mkdir -p "$MAIN/.agents/specs/design/Ready"
printf '<html></html>\n' > "$MAIN/.agents/specs/design/Ready/login.html"
run "$MAIN" $SYNC --preview
expect 1 "backlog review: stale — changed since the baseline:" "a changed design is refused"
has ".agents/specs/design/Ready/login.html" "$WORK/out" || fail "a changed design is refused — the mockup is not named"
[ "$(writes)" = 0 ] || fail "a refused preview wrote to GitHub"
echo "PASS: a changed design is refused"
rm -r "$MAIN/.agents/specs"
sed -i.bak '/^| E0-2 | /s/| WIP | — | .agents\/specs\/2026-10-10-auth.md |$/| TODO | — | — |/' "$B" && rm -f "$B.bak"

stamp
sed -i.bak 's/^| E0-2 | E0 | Auth skeleton |/| E0-2 | E0 | Auth skeleton v2 |/' "$B" && rm -f "$B.bak"
record_e0 ship
has "Baseline: maintained" "$WORK/rec" || fail "a scoped E0 review did not maintain the baseline: $(cat "$WORK/rec")"
run "$MAIN" node .claude/lib/backlog-check.mjs --review-gate /github-sync
expect 0 "maintained" "the gate reads a maintained baseline as fresh"
G="$(head -1 "$WORK/out")"
[ -n "$G" ] || fail "the gate printed no state line"
run "$MAIN" $SYNC --preview
expect 0 "" "the sync previews on a maintained baseline"
has "$G" "$WORK/out" || fail "the sync does not report the gate's state '$G'"
run "$MAIN" node .claude/lib/prime-ba.mjs extract backlog
expect 0 "" "prime-ba extracts the backlog"
has "${G#backlog review: }" "$WORK/out" || fail "prime-ba does not report the gate's state '$G'"
printf '\nA note outside any criterion.\n' >> "$E0F"
run "$MAIN" node .claude/lib/backlog-check.mjs --review-gate /github-sync
expect 1 "" "the gate refuses an edit after the maintained baseline"
G="$(head -1 "$WORK/out")"
run "$MAIN" $SYNC --preview
expect 1 "" "the sync refuses an edit after the maintained baseline"
has "$G" "$WORK/out" || fail "the sync does not report the gate's state '$G'"
run "$MAIN" node .claude/lib/prime-ba.mjs extract backlog
has "${G#backlog review: }" "$WORK/out" || fail "prime-ba does not report the gate's state '$G'"
[ "$(writes)" = 0 ] || fail "a preview wrote to GitHub"
echo "PASS: the gate, the sync and prime-ba report one review state"

fx_reset; backlog '' structure
run "$MAIN" $SYNC --preview
expect 1 "the backlog is not detailed yet — rerun /setup:create-backlog" "a structure backlog is refused"
has "run /setup:create-backlog before /github-sync" "$WORK/out" || fail "a structure backlog: the refusal does not name /setup:create-backlog"
[ "$(writes)" = 0 ] || fail "a refused preview wrote to GitHub"
echo "PASS: a structure backlog is refused"

# ================================================================================================
# (6) Detail: structure — a Task with only its Summary line stops the sync before any create
# ================================================================================================
solo; fx_reset; backlog '' structure
run "$MAIN" node .claude/lib/backlog-check.mjs
expect 0 "" "the checker accepts a structure backlog with a Summary-only Task"
cp "$B" "$WORK/backlog.before"
# A structure backlog never passes the gate; past the gate the criteria guard still stops it.
run "$MAIN" $SYNC --preview
expect 1 "the backlog is not detailed yet — rerun /setup:create-backlog" "preview on a structure backlog is refused"
run "$MAIN" $SYNC --epic E0 --apply --yes
expect 1 "the backlog is not detailed yet — rerun /setup:create-backlog" "apply on a structure backlog is refused"
run "$MAIN" $SYNC --preview --unchecked
expect 1 "Task(s) E0-2 have no acceptance criteria yet — run /setup:create-backlog" "preview of a criterion-less Task is refused"
has "the sync is create-only: an issue created now would never get them" "$WORK/out" || fail "the criteria guard does not say why"
[ "$(creates)" = 0 ] || fail "a criterion-less Task still created an issue"
[ "$(writes)" = 0 ] || { sed 's/^/  | /' "$GH_LOG"; fail "the criteria guard still wrote to GitHub"; }
cmp -s "$B" "$WORK/backlog.before" || fail "the criteria guard changed the backlog"

# ================================================================================================
# (6b) full Task body: the prose lines, Node, Decisions, the criteria and the admitted mockups
# ================================================================================================
solo; fx_reset; backlog_full
run "$MAIN" node .claude/lib/backlog-check.mjs
expect 0 "" "the full-Task fixture passes the checker"
FULL_LINES='**Summary:** a protected route refuses a caller without a session.
**Goal:** callers without a session are refused
**In scope:** the session check on protected routes
**Out of scope:** sign-up and password reset
**Node:** auth
**Decisions:** AD-1
- **E0-2.AC1** — Given no session, when a protected route is hit, then 401.
- .agents/specs/design/Ready/login.html'
run "$MAIN" $SYNC --preview
expect 0 "nothing written" "full Task body: preview"
while IFS= read -r want; do has "$want" "$WORK/out" || fail "full Task body: the preview lacks '$want'"; done <<< "$FULL_LINES"
! has "missing.html" "$WORK/out" || fail "full Task body: an unadmitted mockup reached the preview"
run "$MAIN" $SYNC --epic E0 --apply --yes
expect 0 "apply E0:" "full Task body: apply"
body_of E0-2
while IFS= read -r want; do has "$want" "$WORK/body" || fail "full Task body: the created E0-2 lacks '$want'"; done <<< "$FULL_LINES"
! has "missing.html" "$WORK/body" || fail "full Task body: an unadmitted mockup reached the issue"
body_of E0
has "appetite" "$B" || fail "full Task body: the fixture lost its legacy appetite line"
! grep -qi "appetite" "$WORK/body" || fail "full Task body: the Epic body still mirrors the appetite"
echo "PASS full Task body"

# A PDF page and a Figma frame tie reach the issue body in canonical form, like files.
solo; fx_reset; backlog_full
mkdir -p "$MAIN/docs" && printf '%%PDF-1.4\nx\n' > "$MAIN/docs/flows.pdf"
awk '/^\*\*Mockups:\*\* / { print "**Mockups:** .agents/specs/design/Ready/login.html, docs/flows.pdf#page=2, https://figma.com/file/AbC123/Shop?node-id=1%3A2"; next } { print }' \
  "$E0F" > "$E0F.t" && mv "$E0F.t" "$E0F"
stamp
run "$MAIN" $SYNC --epic E0 --apply --yes
expect 0 "apply E0:" "the issue body lists a PDF page and a Figma frame under ## Mockups"
body_of E0-2
for want in '## Mockups' '- docs/flows.pdf#page=2' '- https://www.figma.com/design/AbC123?node-id=1-2'; do
  has "$want" "$WORK/body" || fail "the issue body lists a PDF page and a Figma frame under ## Mockups: the created E0-2 lacks '$want'"
done
! has "figma.com/file" "$WORK/body" || fail "the issue body lists a PDF page and a Figma frame under ## Mockups: the raw Figma link reached the issue"
echo "PASS: the issue body lists a PDF page and a Figma frame under ## Mockups"

# ================================================================================================
# (6c) internal span: [internal] is cut per source line before preview, create and hash
# ================================================================================================
solo; fx_reset; backlog_full
printf '<html></html>\n' > "$DES/private.html"
sed -i.bak -e 's/^| E0-2 | E0 | Auth skeleton |/| E0-2 | E0 | Auth skeleton [internal] codename |/' \
  -e 's/^| E0 | Foundation | skeleton | monolith is enough |/| E0 | Foundation | skeleton | monolith is enough [internal] vendor deal |/' \
  "$B" && rm -f "$B.bak"
cat > "$E0F" <<EOF
# E0 — Foundation

## E0-1 — Project scaffold
$E01_BLOCK

## E0-2 — Auth skeleton
**Summary:** a protected route refuses a caller without a session.
**Goal:** callers without a session are refused
**In scope:** the session check on protected routes
**Out of scope:** password reset [internal] secret
continued public
**Mockups:** ./.agents/specs/design/Ready/login.html, [internal] notes, .agents/specs/design/Ready/private.html
### Acceptance criteria
- **E0-2.AC1** — Given no session, when a protected route is hit, then 401 [internal] hidden
  and the response names the login page.
EOF
stamp
run "$MAIN" $SYNC --epic E0 --apply --yes
expect 0 "apply E0:" "internal span: apply"
body_of E0-2
for want in '**Out of scope:** password reset continued public' 'then 401 and the response names the login page.' \
  '- .agents/specs/design/Ready/login.html'; do
  has "$want" "$WORK/body" || fail "internal span: the created E0-2 lacks '$want'"
done
for gone in secret hidden private.html ./.agents codename; do
  ! has "$gone" "$WORK/body" || fail "internal span: '$gone' left the repo in the E0-2 body"
done
jq -r --argjson n "$(cell E0-2 | tr -d '#')" '.[] | select(.number == $n) | .title' "$GH_DIR/issues.json" > "$WORK/title"
! has "codename" "$WORK/title" || fail "internal span: the private title suffix reached the stored title"
body_of E0
! has "vendor deal" "$WORK/body" || fail "internal span: the Epic's private Key assumption reached its body"
T2="$(cell E0-2)"
sed -i.bak -e 's/\[internal\] secret/[internal] other/' -e 's/\[internal\] hidden/[internal] other/' "$E0F" && rm -f "$E0F.bak"
stamp
run "$MAIN" $SYNC --preview
expect 0 "nothing written" "internal span: a private-only edit previews"
! has "E0-2 synced ${T2} [changed since sync]" "$WORK/out" || fail "internal span: a private-only edit is reported as drift"
sed -i.bak 's/^continued public$/continued publicly/' "$E0F" && rm -f "$E0F.bak"
stamp
run "$MAIN" $SYNC --preview
expect 0 "1 changed since sync" "internal span: a public edit is drift"
has "E0-2 synced ${T2} [changed since sync]" "$WORK/out" || fail "internal span: the public edit is not named"
echo "PASS internal span"

# ================================================================================================
# (6d) incomplete Task refused: a missing prose line or no public wording stops before any call
# ================================================================================================
solo; fx_reset; backlog
sed -i.bak '/^\*\*Summary:\*\* a protected route/d' "$E0F" && rm -f "$E0F.bak"; stamp
: > "$GH_LOG"
run "$MAIN" $SYNC --preview
expect 1 "E0-2 (Summary)" "incomplete Task refused: no Summary"
has "a missing Summary: run /update-backlog" "$WORK/out" || fail "incomplete Task refused: the Summary route is not named"
[ ! -s "$GH_LOG" ] || fail "incomplete Task refused: a missing Summary still called gh"
fx_reset; backlog
sed -i.bak '/^\*\*Goal:\*\* callers without/d' "$E0F" && rm -f "$E0F.bak"; stamp
: > "$GH_LOG"
run "$MAIN" $SYNC --preview
expect 1 "E0-2 (Goal)" "incomplete Task refused: no Goal (preview)"
has "run /setup:create-backlog" "$WORK/out" || fail "incomplete Task refused: /setup:create-backlog is not named"
[ ! -s "$GH_LOG" ] || fail "incomplete Task refused: the preview called gh"
run "$MAIN" $SYNC --epic E0 --apply --yes
expect 1 "E0-2 (Goal)" "incomplete Task refused: no Goal (apply)"
has "run /setup:create-backlog" "$WORK/out" || fail "incomplete Task refused: /setup:create-backlog is not named at apply"
[ ! -s "$GH_LOG" ] || fail "incomplete Task refused: the apply called gh"
for private in '[internal] all private' '[reg P0] [internal] all private'; do
  fx_reset; backlog
  awk -v c="$private" '/^- \*\*E0-2\.AC1\*\* — / { print "- **E0-2.AC1** — " c; next } { print }' "$E0F" > "$E0F.t" && mv "$E0F.t" "$E0F"
  stamp
  run "$MAIN" $SYNC --preview
  expect 1 "E0-2.AC1 (no public wording)" "incomplete Task refused: '$private' has no public wording"
  has "no public wording: run /update-backlog" "$WORK/out" || fail "incomplete Task refused: '$private' does not name /update-backlog"
  ! has "/setup:create-backlog" "$WORK/out" || fail "incomplete Task refused: '$private' names /setup:create-backlog, which cannot repair it"
  [ ! -s "$GH_LOG" ] || fail "incomplete Task refused: '$private' still called gh"
done
# A prose line that is all [internal] text exists: only /update-backlog gives it public wording.
fx_reset; backlog
sed -i.bak 's/^\*\*Goal:\*\* callers without.*/**Goal:** [internal] all private/' "$E0F" && rm -f "$E0F.bak"; stamp
: > "$GH_LOG"
run "$MAIN" $SYNC --preview
expect 1 "E0-2 (Goal ([internal] only))" "incomplete Task refused: an [internal]-only Goal"
has "no public wording: run /update-backlog" "$WORK/out" || fail "incomplete Task refused: an [internal]-only Goal does not name /update-backlog"
! has "/setup:create-backlog" "$WORK/out" || fail "incomplete Task refused: an [internal]-only Goal names /setup:create-backlog"
[ ! -s "$GH_LOG" ] || fail "incomplete Task refused: an [internal]-only Goal still called gh"
# A synced Task is never re-created: its gap does not stop the Epic's other rows.
fx_reset; backlog '#41'
issue 41 $'old body\n<!-- backlog:demo:E0-2 -->'
sed -i.bak '/^\*\*Summary:\*\* a protected route/d' "$E0F" && rm -f "$E0F.bak"; stamp
run "$MAIN" $SYNC --preview
expect 0 "nothing written" "incomplete Task refused: a synced Task's gap does not stop the Epic"
has "E0-2 synced #41" "$WORK/out" || fail "incomplete Task refused: the synced row is not shown as synced"
# A refused apply --unchecked on an unreviewed backlog records no skip.
fx_reset; backlog
sed -i.bak '/^\*\*Goal:\*\* callers without/d' "$E0F" && rm -f "$E0F.bak"
sed -i.bak '/^\*\*Last check:\*\*/d' "$B" && rm -f "$B.bak"; cp "$B" "$WORK/backlog.nr"
rm -f "$MAIN/.agents/backlog/review-baseline.json"
run "$MAIN" $SYNC --epic E0 --apply --yes --unchecked
expect 1 "E0-2 (Goal)" "incomplete Task refused: apply --unchecked"
cmp -s "$B" "$WORK/backlog.nr" || fail "incomplete Task refused: a refused apply --unchecked recorded the skip"
[ ! -s "$GH_LOG" ] || fail "incomplete Task refused: a refused apply --unchecked called gh"
echo "PASS incomplete Task refused"

# ================================================================================================
# (6e) live COULD refused: the retired scope stops the sync at the checker
# ================================================================================================
solo; fx_reset; backlog
sed -i.bak '/^| E0-2 | /s/| CORE |/| COULD |/' "$B" && rm -f "$B.bak"
run "$MAIN" $SYNC --preview
expect 1 "COULD is retired" "live COULD refused"
[ ! -s "$GH_LOG" ] || fail "live COULD refused: the sync called gh"
echo "PASS live COULD refused"

# ================================================================================================
# (7) adapter: which / add-labels / set-status --name Todo (/create-task)
# ================================================================================================
solo; fx_reset
run "$MAIN" $TRK which
expect 0 "tracker=github" "which: solo github profile"
has "repo=owner/repo" "$WORK/out" || fail "which: solo github profile — no repo line"
has "project=2" "$WORK/out" || fail "which: solo github profile — no project line"
[ "$(writes)" = 0 ] || fail "which made a write call"
! grep -q . "$GH_LOG" || fail "which called gh"
echo "PASS which: solo github profile"

solo 'del(.github.project_owner, .github.project_number, .github.project_id, .github.status_field_id, .github.status_options)'
run "$MAIN" $TRK which
expect 0 "project=none" "which: solo github without a Project"
echo "PASS which: solo github without a Project"

jq -n '{schema: 1, tracker: "jira"}' > "$P"
run "$MAIN" $TRK which
expect 0 "tracker=jira" "which: jira answers instead of exit 3"
echo "PASS which: jira answers instead of exit 3"

rm -f "$P"
run "$MAIN" $TRK which
expect 0 "tracker=none" "which: no profile is none"
echo "PASS which: no profile is none"
solo
run "$MAIN" $TRK which extra
expect 2 "which takes no arguments" "which: refuses arguments"
echo "PASS which: refuses arguments"

solo; fx_reset; issue 5 'body'
run "$MAIN" $TRK add-labels 5 bug enhancement
expect 0 "labeled bug,enhancement" "add-labels: labels the issue"
grep -q 'issue edit 5 --repo owner/repo --add-label bug,enhancement' "$GH_LOG" \
  || fail "add-labels: labels the issue — no gh issue edit call logged"
jq -e '[.[] | select(.number == 5)][0].labels == ["bug", "enhancement"]' "$GH_DIR/issues.json" \
  >/dev/null || fail "add-labels: labels the issue — the stub issue lacks the labels"
echo "PASS add-labels: labels the issue"

echo '["bug"]' > "$GH_DIR/labels.json"
run "$MAIN" $TRK add-labels 5 nosuch
expect 4 "recoverable" "add-labels: a missing label is recoverable"
rm -f "$GH_DIR/labels.json"
echo "PASS add-labels: a missing label is recoverable"

run "$MAIN" $TRK add-labels 5
expect 2 "add-labels needs" "add-labels: needs a label"
echo "PASS add-labels: needs a label"
run "$MAIN" $TRK add-labels 5 'a,b'
expect 2 "comma" "add-labels: refuses a comma in a label"
echo "PASS add-labels: refuses a comma in a label"

jq -n '{schema: 1, tracker: "jira"}' > "$P"
run "$MAIN" $TRK add-labels 5 bug
expect 3 "jira runs through the session's MCP" "add-labels: jira is exit 3"
echo "PASS add-labels: jira is exit 3"
jq -n '{schema: 1, tracker: "none"}' > "$P"
run "$MAIN" $TRK add-labels 5 bug
expect 0 "skipped (tracker=none)" "add-labels: none is skipped"
echo "PASS add-labels: none is skipped"

solo; fx_reset; issue 5 'body'
echo '[{"id": "item-5", "status": null, "content": {"type": "Issue", "number": 5, "repository": "owner/repo"}}]' \
  > "$GH_DIR/items.json"
jq -n '{fields: [{id: "PVTSSF_x", name: "Status", options: [{id: "opt-started", name: "In Progress"},
  {id: "opt-delivered", name: "Delivered"}, {id: "opt-todo", name: "Todo"}]}]}' > "$GH_DIR/fields.json"
run "$MAIN" $TRK set-status 5 --name Todo
expect 0 "set Todo" "set-status --name Todo: Todo in a later board position"
jq -e '.[0].status == "Todo"' "$GH_DIR/items.json" >/dev/null \
  || fail "set-status --name Todo: Todo in a later board position — the item has no Todo"
echo "PASS set-status --name Todo: Todo in a later board position"

jq '.[0].status = null' "$GH_DIR/items.json" > "$GH_DIR/t" && mv "$GH_DIR/t" "$GH_DIR/items.json"
jq -n '{fields: [{id: "PVTSSF_x", name: "Status", options: [{id: "opt-started", name: "In Progress"},
  {id: "opt-delivered", name: "Delivered"}]}]}' > "$GH_DIR/fields.json"
run "$MAIN" $TRK set-status 5 --name Todo
expect 4 "is not in field" "set-status --name Todo: a board without Todo is exit 4"
echo "PASS set-status --name Todo: a board without Todo is exit 4"

solo; fx_reset
T7='Fix `x` for $HOME "y"'
printf 'text\n<!-- create-task:2026-11-24:x:abc123 -->\n' > "$WORK/b7.md"
run "$MAIN" $TRK create-issue --marker '<!-- create-task:2026-11-24:x:abc123 -->' --title "$T7" --body-file "$WORK/b7.md"
expect 0 "created" "create-issue: a title with backticks, dollar and quotes is stored verbatim"
jq -e --arg t "$T7" '.[-1].title == $t' "$GH_DIR/issues.json" >/dev/null \
  || fail "create-issue: a title with backticks, dollar and quotes is stored verbatim — got $(jq -r '.[-1].title' "$GH_DIR/issues.json")"
echo "PASS create-issue: a title with backticks, dollar and quotes is stored verbatim"

# The first --apply of (4) again, under a recorded local plan owner: the same writes as without one.
solo '.workflow = {backlog_source: "local"}'; fx_reset; backlog
issue 40 $'old body\n<!-- backlog:demo:E0-1 -->'
: > "$GH_LOG"
run "$MAIN" $SYNC --epic E0 --apply --yes
expect 0 "apply E0: 2 created · 1 recovered · 3 verified" "github-sync: a local owner with tracker github writes as today"
[ "$(creates)" = 2 ] || fail "github-sync: a local owner with tracker github writes as today — expected 2 creates, got $(creates)"
[ "$(cell E0-1)" = "#40" ] || fail "github-sync: a local owner with tracker github writes as today — the orphan was not recovered"
echo "PASS github-sync: a local owner with tracker github writes as today"

echo "team-tracker-sync-smoke: OK"
