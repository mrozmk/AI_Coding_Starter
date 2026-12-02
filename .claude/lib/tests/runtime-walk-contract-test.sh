#!/usr/bin/env bash
# Contract test for #380 — the code gate walks the changed flow in a reserved environment. Pins the
# walk procedure (runtime-smoke.md: trigger, the walk, the /qa-verify skeleton deltas, D1 and D2,
# the Walk: block), the gate's §3 trigger and report, /check-implementation's capture, report and
# record section, the planners' RUNTIME WALK section, the QA report copy, the pool's --clone, the
# qa-env keys and the shipped-file lists. Text checks only: no browser, no network.
#
# Usage: bash .claude/lib/tests/runtime-walk-contract-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"

FAILS=()
N=0
check() {  # check <rc> <what>
  N=$((N + 1))
  [ "$1" -eq 0 ] || FAILS+=("$2")
}
has() { grep -qF -- "$2" "$ROOT/$1"; }
want() { has "$1" "$2"; check $? "$1: missing '$2'"; }

R=.agents/reference/runtime-smoke.md
G=.claude/commands/gates/verify-implementation.md
C=.claude/commands/check-implementation.md
PF=.claude/commands/plan-feature.md
QC=.claude/commands/quick-change.md
PL=.claude/team/prompts/planner.md
PQ=.claude/team/prompts/planner-quick.md
QA=.claude/team/prompts/qa.md
EP=.agents/reference/local-env-pool.md
XP=.agents/reference/executable-proof.md
QE=.claude/qa-env.json
MF=.claude/team/manifest.txt
SP=.claude/starter-sync-playbook.md
TS=.claude/lib/tests/team-suite.sh
for f in "$R" "$G" "$C" "$PF" "$QC" "$PL" "$PQ" "$QA" "$EP" "$XP" "$QE" "$MF" "$SP" "$TS" \
  .claude/lib/runtime-walk/walk.mjs .claude/lib/regression/visual-walk.mjs; do
  [ -f "$ROOT/$f" ]; check $? "$f: missing"
done

# ---- the procedure ---------------------------------------------------------------------------
for s in '## The walk' '## Fallback: reload smoke' '## RUNTIME WALK' 'exactly four declared deltas' 'qa-script:begin' \
  "page.on('console')" "page.on('pageerror')" "page.on('requestfailed')" "page.on('response')" \
  'walk.mjs parse' 'walk.mjs skip' 'walk.mjs verdict' 'visual-walk.mjs capture' 'visual-walk.mjs compare' \
  'bash "$P" reserve' '--clone' 'base captured on slot' 'only on a reserved slot' 'never a pass when nothing ran' \
  'Walk: summary'; do
  want "$R" "$s"
done

# ---- the walk reads the project's verification traps (#385) before any reservation ----------------
walk="$(sed -n '/^## The walk/,/^## Fallback: reload smoke/p' "$ROOT/$R")"
grep -qF 'bash .claude/lib/checks-verification.sh traps --env slot' <<<"$walk"
check $? "$R: The walk does not read the traps with --env slot"
grep -qF -- '--keys app --reason "trap: …"' <<<"$walk"
check $? "$R: The walk does not skip the app parts on a SKIPPED — trap: line"
grep -qF 'command flows still run' <<<"$walk"
check $? "$R: The walk does not keep command flows on a trap"
t="$(grep -nF 'checks-verification.sh traps --env slot' <<<"$walk" | head -1 | cut -d: -f1)"
r="$(grep -nF 'bash "$P" reserve' <<<"$walk" | head -1 | cut -d: -f1)"
[ -n "$t" ] && [ -n "$r" ] && [ "$t" -lt "$r" ]
check $? "$R: The walk reads the traps after its first reservation"

# ---- the command copy links installed dependency directories (#436) ----------------------------
step5="$(sed -n '/^5\. \*\*Commands\.\*\*/,/^6\. \*\*Repros\.\*\*/p' <<<"$walk")"
dep_ok=0
for s in 'PYTHONDONTWRITEBYTECODE=1' 'linked, not copied' 'named `node_modules` or' 'holds a `pyvenv.cfg`' \
  "changes the checkout's installed dependencies" "runs the checkout's code" 'a relative write lands in the copy' \
  "a workspace package's tracked files in the checkout"; do
  grep -qF -- "$s" <<<"$step5"
  rc=$?
  check $rc "$R: The walk step 5 lacks '$s'"
  [ "$rc" -eq 0 ] || dep_ok=1
done
[ "$dep_ok" -eq 0 ] && echo "ok - runtime-smoke step 5 states the dependency links and their limits"
want "$R" 'checks-verification.sh traps --env <local | slot | deployed>'
want "$R" '`Runtime smoke: SKIPPED — trap: …`'

# ---- the gate ----------------------------------------------------------------------------------
want "$G" '## RUNTIME WALK'
want "$G" '`.agents/reference/runtime-smoke.md` → `The walk`'
want "$G" 'Walk: '
want "$G" 'the reload smoke runs unchanged'

# ---- /check-implementation -----------------------------------------------------------------------
want "$C" "the gate's \`Walk:\` lines"
want "$C" 'walked <f> flows'
want "$C" '### Runtime walk'
want "$C" 'on every terminal path'

# ---- the plan section: template, grill, quick lane, planners -------------------------------------
want "$PF" '## RUNTIME WALK'
want "$PF" 'none — <why>'
want "$PF" '10. the plan changes behaviour or a screen'
want "$PF" 'has no RUNTIME WALK section'
for f in "$QC" "$PL" "$PQ"; do want "$f" '## RUNTIME WALK'; done
for f in "$R" "$PF"; do want "$f" 'uses its `.agents/plans/done/` path, because the walk'; done

# ---- the team QA report --------------------------------------------------------------------------
want "$QA" "Copy the final report's \`Walk:\` block"
want "$QA" 'verbatim'

# ---- pool, proof table, qa-env -------------------------------------------------------------------
want "$EP" '--clone <dir>'
want "$EP" 'two reservations'
want "$XP" 'runtime walk'
for s in '"runtime_walk"' '_runtime_walk_doc' 'ignore_errors' 'asset_hosts' 'server_log'; do want "$QE" "$s"; done

# ---- shipped-file lists --------------------------------------------------------------------------
want "$MF" '!.claude/lib/runtime-walk/**'
want "$SP" '`.claude/lib/runtime-walk/**` — the runtime walk runner'
want "$SP" '`.agents/reference/runtime-smoke.md` — **the same explicit exception**'
grep -F 'Exceptions, all explicit' "$ROOT/$SP" | grep -qF '`.agents/reference/runtime-smoke.md`'
check $? "$SP: the Category C exception list lacks runtime-smoke.md"
want "$TS" 'runtime-walk-test'
want "$TS" 'runtime-walk-contract-test'

for f in "${FAILS[@]+"${FAILS[@]}"}"; do echo "FAIL [$f]"; done
[ "${#FAILS[@]}" -eq 0 ] || exit 1
echo "runtime-walk-contract-test: OK ($N checks)"
