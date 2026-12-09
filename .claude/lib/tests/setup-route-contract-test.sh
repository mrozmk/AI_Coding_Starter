#!/usr/bin/env bash
# Offline contract test of the greenfield route /setup:start prints (Phase C) and the texts that run
# after /discover and /architect: the route's order and branches, every command it names resolves,
# the guide and the downstream reads teach the new PRD shape (legacy ids still read), the guide's
# routes name /check-backlog only on its condition, and both example projects
# (fixtures/prd-contract/{new,legacy}) walk the route's deterministic chain — checker, review gate
# and recorder, delivery plan, sync and /start-team prerequisites — to a first CORE Task, with and
# without the regression catalog. Model-driven steps are represented by the examples' checked-in
# output. Slices fail closed.
#
# Usage: bash .claude/lib/tests/setup-route-contract-test.sh [root]   (default: this checkout)
set -u
ROOT=$(cd "${1:-$(dirname "$0")/../../..}" && pwd)  # absolute: the chain cases cd into scratch copies
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

ST=.claude/commands/setup/start.md
GD=.claude/docs/guide.md
CB=.claude/commands/setup/create-backlog.md
UB=.claude/commands/update-backlog.md
FX=.claude/lib/tests/fixtures/prd-contract
CHECK="$ROOT/.claude/lib/backlog-check.mjs"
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
in_slice() { printf '%s' "$1" | grep -qF -- "$2"; }
greenfield() { slice "$1" '**Greenfield:**' '**Brownfield** (the manifest exists, so step 6b already ran — pass its activation gate first; `map-codebase` cascades into `/setup:create-CLAUDE_MD` in the same session):'; }
# step <text> <n> — numbered item n with its indented continuation lines (up to the next item)
step() { printf '%s' "$1" | awk -v n="$2" '$0 ~ "^" n "\\. " { a = 1; print; next } a && /^[0-9]+\. / { exit } a && /^ / { print }'; }

# route_order <start.md> — the leading command of every item (and of the indented /setup:regression
# line) must be the route, in order; prints the sequence it read on a mismatch.
route_order() {
  local g got want=(/prime /discover /architect /setup:regression /maintain:refresh-brief /prime /setup:create-backlog /check-backlog /setup:delivery-plan '/jira sync' /setup:teams /start-team '/setup:start --rerun' /setup:create-CLAUDE_MD)
  g=$(greenfield "$1")
  [ -n "$g" ] || { echo "  route order: Greenfield slice not found"; return 1; }
  got=$(printf '%s' "$g" | awk '/^ *[0-9]+\. / || /^ +`\/setup:regression`/ {
      if (match($0, /`\/[^`]*`/)) print substr($0, RSTART + 1, RLENGTH - 2) }')
  # Compare the command word(s) only: a route entry matches the span exactly or as its prefix + space.
  local w i=0 ok=0 line
  while IFS= read -r line; do
    w="${want[$i]:-}"
    i=$((i + 1))
    [ -n "$w" ] && { [ "$line" = "$w" ] || [ "${line#"$w" }" != "$line" ]; } || ok=1
  done <<EOF
$got
EOF
  [ "$i" -eq "${#want[@]}" ] || ok=1
  [ "$ok" -eq 0 ] || printf '  route order read: %s\n' "$(printf '%s' "$got" | tr '\n' '|')"
  return "$ok"
}

before() { local a="${1%%"$2"*}" b="${1%%"$3"*}"; [ "$a" != "$1" ] && [ "$b" != "$1" ] && [ "${#a}" -lt "${#b}" ]; }
ba_line() { awk 'p == "```" && /^New chat → / { print; exit } { p = $0 }' "$1"; }  # ba_line <guide.md> — the BA flow line
row() { grep -F -- "| $2 |" "$1" | head -1; }  # row <file> <first cell> — the first table row with that cell
COND_BA='(→ /check-backlog only when its review did not record or the backlog changed since)'
cond() { in_slice "$1" 'did not record' && in_slice "$1" 'changed since'; }
guide_route() {  # guide_route <guide.md> — every route names /check-backlog only as the conditional step between /setup:create-backlog and /setup:delivery-plan
  local f="$1" ba rest qs ql l2 pl r rc=0
  ba=$(ba_line "$f")
  before "$ba" '/setup:create-backlog' "$COND_BA" && before "$ba" "$COND_BA" '/setup:delivery-plan' \
    || { echo "  guide: BA flow lacks the conditional /check-backlog between /setup:create-backlog and /setup:delivery-plan"; rc=1; }
  rest=${ba//"$COND_BA"/}
  in_slice "$rest" '/check-backlog' && { echo "  guide: BA flow names /check-backlog outside the conditional step"; rc=1; }
  qs=$(slice "$f" '### Optional: Map the delivery before brainstorming feature by feature' '### 6. Initialize project rules (after first scaffolding)')
  [ -n "$qs" ] || { echo "  guide: Quick start delivery slice not found"; return 1; }
  ql=$(printf '%s\n' "$qs" | grep -E '^/')
  l2=$(printf '%s\n' "$ql" | sed -n 2p)
  { [ "$(printf '%s\n' "$ql" | sed -n 1p)" = /setup:create-backlog ] \
    && case "$l2" in '/check-backlog '*) cond "$l2" ;; *) false ;; esac \
    && [ "$(printf '%s\n' "$ql" | sed -n 3p)" = /setup:delivery-plan ] \
    && [ "$(printf '%s\n' "$ql" | wc -l | tr -d ' ')" -eq 3 ]; } \
    || { echo "  guide: Quick start block does not run /check-backlog only on its condition between /setup:create-backlog and /setup:delivery-plan"; rc=1; }
  pl=$(printf '%s\n' "$qs" | grep -F '**Review before building from it.**')
  [ -n "$pl" ] && in_slice "$pl" '`/check-backlog`' && cond "$pl" || { echo "  guide: the Quick start review paragraph lacks the condition"; rc=1; }
  in_slice "$pl" '`/setup:create-backlog` again when the detail is unfinished or the discovery coverage gate stopped the run (`Baseline: not recorded — coverage gaps`' \
    || { echo "  guide: the Quick start review paragraph does not send a coverage stop back to /setup:create-backlog"; rc=1; }
  r=$(row "$f" '**`/check-backlog`**')
  cond "$r" || { echo "  guide: BA-table /check-backlog row lacks the condition"; rc=1; }
  r=$(row "$f" '`/setup:delivery-plan [plan]`')
  cond "$r" || { echo "  guide: /setup:delivery-plan row lacks the condition"; rc=1; }
  r=$(row "$f" '`/check-backlog`')
  in_slice "$r" 'did not record' || { echo "  guide: /check-backlog command row lacks the condition"; rc=1; }
  return $rc
}

# resolves <token> — /a:b → .claude/commands/a/b.md; /a → .claude/commands/a.md or a skill
resolves() {
  local t="${1#/}"
  case "$t" in
    *:*) [ -f "$ROOT/.claude/commands/${t%%:*}/${t#*:}.md" ] ;;
    *) [ -f "$ROOT/.claude/commands/$t.md" ] || [ -f "$ROOT/.claude/skills/$t/SKILL.md" ] ;;
  esac
}
# tokens <text> — slash commands preceded by start, space, backtick or "(" (never a path segment)
tokens() {
  printf '%s\n' "$1" | grep -oE '(^|[ `(])/[a-z][a-z-]*(:[A-Za-z0-9_-]+)?' | sed -E 's/^[ `(]//' | sort -u
}
# prereqs <dir> — the sync and /start-team prerequisites the backlog header carries
prereqs() {
  grep -qF '**Jira namespace:**' "$1/.agents/backlog.md" && grep -qxF '**Detail:** full' "$1/.agents/backlog.md"
}
# gate <command> <expected rc> <expected text> — `node backlog-check.mjs --review-gate <command>` in
# the current directory: --review-gate /setup:delivery-plan, /github-sync or "/jira sync"
gate() {
  local out rc
  out=$(node "$CHECK" --review-gate "$1" 2>&1); rc=$?
  [ "$rc" -eq "$2" ] && printf '%s' "$out" | grep -qF -- "$3" && return 0
  printf '  gate %s: rc=%s %s\n' "$1" "$rc" "$out"; return 1
}
stamp() {  # stamp <mode> <by> <snapshot file> — record a ship review the way the route writes it
  node "$CHECK" --review-snapshot --out "$3" >/dev/null 2>&1 \
    && node "$CHECK" --record-review --mode "$1" --scope all --verdict ship --design skipped --snapshot "$3" --by "$2" >/dev/null 2>&1
}

for f in "$ST" "$GD" "$CB" "$UB"; do
  [ -f "$ROOT/$f" ]; check $? "file present: $f"
done

# ---- 1. route order ---------------------------------------------------------------------------
G=$(greenfield "$ROOT/$ST")
route_order "$ROOT/$ST"; check $? "route order: Phase C greenfield list runs /prime → … → /start-team, then the post-scaffold steps"
in_slice "$(step "$G" 2)" '`/design-ui`'; check $? "route order: step 2 names /design-ui"
in_slice "$(step "$G" 9)" '`/github-sync`'; check $? "route order: step 9 names /github-sync"

# ---- 2. route branches ------------------------------------------------------------------------
rb=0
for n in '→ `/design-ui` → `/discover`' 'design first' 'continue without a design' 'effective tracker' '--brief-file' 'pr_provider' 'pushed to the trunk'; do
  in_slice "$G" "$n" || { echo "  route branches: Greenfield lacks: $n"; rb=1; }
done
S7=$(step "$G" 7)
in_slice "$S7" 'only when' && cond "$S7" || { echo "  route branches: step 7 lacks the conditional review"; rb=1; }
S8=$(step "$G" 8)
in_slice "$S8" '`/check-backlog`' && in_slice "$S8" 'backlog change' || { echo "  route branches: step 8 lacks the /check-backlog-after-a-change clause"; rb=1; }
S10=$(step "$G" 10); S11=$(step "$G" 11)
in_slice "$S10" 'teams.tracker' && in_slice "$S10" "run that tracker's sync now" || { echo "  route branches: step 10 tracker match"; rb=1; }
for n in 'team-tracker.sh project-add' 'local plan:' 'tracker:' 'none:'; do
  in_slice "$S11" "$n" || { echo "  route branches: step 11 lacks: $n"; rb=1; }
done
QC=$(printf '%s' "$G" | grep -F '/quick-change')
BS=$(printf '%s' "$G" | grep -F '/brainstorm <Task>')
[ -n "$QC" ] && ! in_slice "$QC" '/plan-feature' || { echo "  route branches: the /quick-change line continues to /plan-feature"; rb=1; }
[ -n "$BS" ] && in_slice "$BS" '/plan-feature' || { echo "  route branches: the /brainstorm <Task> line lacks /plan-feature"; rb=1; }
check $rb "route branches: design first / continue, conditional review, H/XH / M solo lines, invocation by effective tracker"

# ---- 3. commands resolve ----------------------------------------------------------------------
BA=$(ba_line "$ROOT/$GD")
[ -n "$BA" ]; check $? "commands resolve: guide BA flow line found"
cr=0
while IFS= read -r t; do
  [ -n "$t" ] || continue
  resolves "$t" || { echo "  commands resolve: unresolved $t"; cr=1; }
done <<EOF
$(tokens "$G"; tokens "$BA")
EOF
check $cr "commands resolve: every slash command of the route and the BA flow line has a file"

# ---- 4. guide ---------------------------------------------------------------------------------
Q3=$(slice "$ROOT/$GD" '### 3. Define the product' '### 4. Decide the architecture and the stack')
Q4=$(slice "$ROOT/$GD" '### 4. Decide the architecture and the stack' '### 5. Distill the PRD into a fast-load brief')
gd=0
[ -n "$Q3" ] && [ -n "$Q4" ] || { echo "  guide: Quick start §3 / §4 slice not found"; gd=1; }
for n in 'measurable outcome' 'appetite' '(goals, EARS requirements, NFRs, scope)'; do
  in_slice "$Q3" "$n" && { echo "  guide: §3 still says: $n"; gd=1; }
done
in_slice "$Q3" 'legacy' || { echo "  guide: §3 lacks the legacy clause"; gd=1; }
in_slice "$Q4" '## Qualities' && in_slice "$Q4" 'environments' || { echo "  guide: §4 lacks qualities / environments"; gd=1; }
before "$BA" '/prime →' '/discover' || { echo "  guide: BA flow has no /prime before /discover"; gd=1; }
guide_route "$ROOT/$GD" || gd=1
check $gd "guide: §3 teaches the new PRD shape, §4 the qualities, the BA flow primes, every route runs /check-backlog only on its condition"

# ---- 5. downstream reads ----------------------------------------------------------------------
dr=0
need() { has "$1" "$2" || { echo "  downstream reads: $1 lacks: $2"; dr=1; }; }
lack() { has "$1" "$2" && { echo "  downstream reads: $1 still says: $2"; dr=1; }; return 0; }
need "$CB" '## Qualities'; need "$CB" 'legacy'
need .claude/skills/backlog/quality-tasks.md 'or the architecture'
need .claude/skills/backlog/backlog-rubric.md '**Same-story pair**'
need "$CB" 'a requirement-only story for a global rule stays valid'
need "$UB" 'flows and rules an'; need "$UB" 'hand it to `/discover` update mode'
RS=$(row "$ROOT/$UB" '`add` (story)'); RE=$(row "$ROOT/$UB" '`edit` — meaning changed'); RD=$(row "$ROOT/$UB" '`delta-linked`')
for r in "$RS" "$RE"; do
  in_slice "$r" 'per `prd-contract.md` §5' || { echo "  downstream reads: update-backlog row lacks the §5 trace: $(printf '%s' "$r" | cut -c1-40)"; dr=1; }
done
for r in "$RS" "$RE" "$RD"; do
  [ -n "$r" ] && in_slice "$r" 'same-story pair' || { echo "  downstream reads: update-backlog row lacks the same-story pair: $(printf '%s' "$r" | cut -c1-40)"; dr=1; }
done
lack .claude/skills/backlog/backlog-rubric.md 'A story tracing only a flow activity is valid.'
need "$CB" 'no active `R-n` delivers'
lack "$CB" 'implementation phases (the seed for Epics)'
PL=$(grep -F '/quick-change' "$ROOT/$CB" | grep -F '/discover →' | head -1)
[ -n "$PL" ] && ! in_slice "${PL#*/quick-change}" '/plan-feature' || { echo "  downstream reads: create-backlog pipeline continues /quick-change to /plan-feature"; dr=1; }
need .claude/commands/brainstorm-ba.md '## Qualities'
need .claude/commands/maintain/refresh-brief.md 'Purpose'
need .claude/agents/start-critic.md 'legacy'
need .claude/skills/jira/references/description-templates.md 'legacy'
grep -F '**Flow:**' "$ROOT/.claude/templates/CLAUDE-template.md" | grep -qF '/check-backlog' || { echo "  downstream reads: CLAUDE-template Flow line lacks /check-backlog"; dr=1; }
check $dr "downstream reads: backlog, rubric, update-backlog, brainstorm-ba, refresh-brief, critic, Jira template read the new shape"

# ---- 6. chain on both examples (regression off) ------------------------------------------------
for x in new legacy; do
  cp -R "$ROOT/$FX/$x" "$WORK/$x"
  (
    cd "$WORK/$x" || exit 1
    B=.agents/backlog.md
    node "$CHECK" >/dev/null 2>&1 || { echo "  $x: checker refused"; exit 1; }
    sr=$(sed -n 's/^\*\*Scope rev:\*\* *\(v[0-9.]*\).*/\1/p' "$B")
    cur=$(sed -n 's/.*\*\*Current:\*\* *\(v[0-9.]*\).*/\1/p' docs/PRD.md | head -1)
    [ -n "$sr" ] && [ "$sr" = "$cur" ] || { echo "  $x: Scope rev $sr ≠ PRD Current $cur"; exit 1; }
    # structure leg — an unfinished /setup:create-backlog: no consumer passes, a structure stamp included (#527)
    sed -i.bak 's/^\*\*Detail:\*\* full$/**Detail:** structure/' "$B" && rm -f "$B.bak"
    gate /setup:delivery-plan 1 'run /setup:create-backlog' || exit 1
    stamp structure /check-backlog "$WORK/$x.s.json" || { echo "  $x: structure stamp"; exit 1; }
    gate /setup:delivery-plan 1 'not detailed yet' || exit 1
    gate /github-sync 1 'not detailed yet' || exit 1
    gate '/jira sync' 1 'not detailed yet' || exit 1
    # detail leg — the state /setup:create-backlog's final review records
    sed -i.bak 's/^\*\*Detail:\*\* structure$/**Detail:** full/' "$B" && rm -f "$B.bak"
    gate /github-sync 1 '' || exit 1
    gate '/jira sync' 1 '' || exit 1
    stamp detail /setup:create-backlog "$WORK/$x.d.json" || { echo "  $x: detail stamp"; exit 1; }
    for c in /setup:delivery-plan /github-sync '/jira sync'; do gate "$c" 0 fresh || exit 1; done
    # the plan's first CORE Task
    node "$ROOT/.claude/lib/delivery-plan.mjs" --root . --machines 3 --json > "$WORK/$x.plan.json" 2>/dev/null || { echo "  $x: delivery-plan refused"; exit 1; }
    T=$(jq -r 'first(.schedule[] | select(.scope == "CORE") | .id) // empty' "$WORK/$x.plan.json")
    [ -n "$T" ] && [ "$(jq -r '.phases[0].name' "$WORK/$x.plan.json")" = CORE ] || { echo "  $x: no CORE first phase / Task"; exit 1; }
    # the Task exists in the table and its Epic file
    grep -E "^\| $T \|" "$B" | grep -qF CORE || { echo "  $x: $T not a CORE row"; exit 1; }
    EF=$(grep -lF "## $T — " .agents/backlog/E*.md | head -1)
    [ -n "$EF" ] || { echo "  $x: $T has no Epic-file heading"; exit 1; }
    prereqs . || { echo "  $x: sync / start prerequisites missing"; exit 1; }
    # the tracker-none brief: that Task's block only
    BL=$(awk -v h="## $T — " 'index($0, h) == 1 { a = 1; print; next } a && /^## / { exit } a { print }' "$EF")
    [ -n "$BL" ] && in_slice "$BL" '### Acceptance criteria' && [ "$(printf '%s\n' "$BL" | grep -c '^## E')" -eq 1 ] \
      || { echo "  $x: $T brief block"; exit 1; }
  )
  check $? "chain on both examples: $x — checker, review gate (structure, detail), delivery plan, first CORE Task, prerequisites, brief block"
done

# ---- 6r. regression-on leg --------------------------------------------------------------------
for x in new legacy; do
  cp -R "$ROOT/$FX/$x" "$WORK/$x.reg"
  (
    cd "$WORK/$x.reg" || exit 1
    node "$ROOT/.claude/lib/regression/setup.mjs" catalog --areas ORD=Orders >/dev/null 2>&1 && [ -f .claude/regression.json ] \
      || { echo "  $x: catalog stage"; exit 1; }
    out=$(node "$CHECK" 2>&1) && { echo "  $x: checker passed an untagged critical flow"; exit 1; }
    in_slice "$out" 'FL-1 (critical flow): no [reg P0] criterion' || { echo "  $x: $out"; exit 1; }
    EF=$(grep -lF '## E1-1 — ' .agents/backlog/E*.md | head -1)
    sed -i.bak 's/^- \*\*E1-1\.AC1\*\* — /- **E1-1.AC1** — [reg P0] /' "$EF" && rm -f "$EF.bak"
    out=$(node "$CHECK" 2>&1)
    in_slice "$out" '0 error(s)' || { echo "  $x: $out"; exit 1; }
    stamp detail /setup:create-backlog "$WORK/$x.r.json" || { echo "  $x: detail stamp"; exit 1; }
    gate /github-sync 0 fresh && gate '/jira sync' 0 fresh
  )
  check $? "regression-on leg: $x — catalog stage, untagged critical flow refused, leading [reg P0] tag passes, syncs fresh"
done

# ---- 7. sections the texts read ---------------------------------------------------------------
for x in new legacy; do
  d="$ROOT/$FX/$x"; sc=0
  SCOPE=$(awk '/^## [0-9]+\. Scope$/ { a = 1; next } a && /^## / { exit } a { print }' "$d/docs/PRD.md")
  in_slice "$SCOPE" '**Out of scope' || { echo "  $x: no Out of scope label in Scope"; sc=1; }
  for h in '## Release intent' 'Core Architecture & Patterns'; do grep -qF "$h" "$d/docs/PRD.md" || { echo "  $x: PRD lacks $h"; sc=1; }; done
  grep -qF '**Critical:** yes' "$d/docs/discovery.md" || { echo "  $x: discovery has no critical flow"; sc=1; }
  grep -qx '## Decisions' "$d/docs/architecture.md" || { echo "  $x: architecture has no ## Decisions"; sc=1; }
  S6=$(awk '/^## 6\. / { a = 1; next } a && /^## / { exit } a { print }' "$d/docs/PRD.md")
  if [ "$x" = new ]; then
    grep -qF 'Users & roles' "$d/docs/PRD.md" && grep -qF 'Purpose' "$d/docs/PRD.md" || { echo "  new: PRD lacks Users & roles / Purpose"; sc=1; }
    grep -qx '## Qualities' "$d/docs/architecture.md" || { echo "  new: architecture has no ## Qualities"; sc=1; }
    in_slice "$S6" 'NFR-' && { echo "  new: PRD §6 still has NFR rows"; sc=1; }
  else
    grep -qF 'Users & stakeholders' "$d/docs/PRD.md" && grep -qF 'Goals' "$d/docs/PRD.md" || { echo "  legacy: PRD lacks Users & stakeholders / Goals"; sc=1; }
    in_slice "$S6" 'NFR-1' || { echo "  legacy: PRD §6 has no NFR-1"; sc=1; }
  fi
  check $sc "sections the texts read: $x — Scope / Out of scope, Release intent, Core Architecture, users, purpose or goals, critical flow, Decisions, qualities"
done

# ---- 8. negative self-checks ------------------------------------------------------------------
cp -R "$ROOT/$FX/new" "$WORK/neg"
grep -vF '**Jira namespace:**' "$WORK/neg/.agents/backlog.md" > "$WORK/neg.b" && cp "$WORK/neg.b" "$WORK/neg/.agents/backlog.md"
! prereqs "$WORK/neg"; check $? "negative self-checks: a backlog without **Jira namespace:** fails prereqs"
grep -vE '^7\. `/check-backlog`' "$ROOT/$ST" > "$WORK/start-no-check.md"
! route_order "$WORK/start-no-check.md" >/dev/null; check $? "negative self-checks: a route without the /check-backlog step fails route order"
resolves /setup:create-CLAUDE_MD; check $? "negative self-checks: /setup:create-CLAUDE_MD resolves"
! resolves /setup:create-CLAUDE_MX; check $? "negative self-checks: /setup:create-CLAUDE_MX does not resolve"
sed "s#/setup:create-backlog $COND_BA → /setup:delivery-plan#/setup:create-backlog → /check-backlog → /setup:delivery-plan#" "$ROOT/$GD" > "$WORK/guide-ba-uncond.md"
! guide_route "$WORK/guide-ba-uncond.md" >/dev/null; check $? "negative self-checks: a guide BA flow line with the unconditional /check-backlog step fails the guide route check"
sed 's#^/check-backlog .*#/check-backlog#' "$ROOT/$GD" > "$WORK/guide-qs-uncond.md"
! guide_route "$WORK/guide-qs-uncond.md" >/dev/null; check $? "negative self-checks: a Quick start block with the unconditional /check-backlog line fails the guide route check"
sed "s#/setup:create-backlog $COND_BA → /setup:delivery-plan#/setup:create-backlog → /setup:delivery-plan $COND_BA#" "$ROOT/$GD" > "$WORK/guide-ba-after.md"
! guide_route "$WORK/guide-ba-after.md" >/dev/null; check $? "negative self-checks: a guide BA flow line with the conditional review after /setup:delivery-plan fails the guide route check"

for f in "${FAILS[@]+"${FAILS[@]}"}"; do echo "FAIL [$f]"; done
[ "${#FAILS[@]}" -eq 0 ] || exit 1
echo "setup-route-contract-test: OK ($NC checks)"
