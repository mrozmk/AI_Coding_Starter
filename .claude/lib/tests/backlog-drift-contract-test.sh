#!/usr/bin/env bash
# Offline contract test of backlog drift after landing (#531) in the command, skill and role texts:
# /update-backlog's Drift mode, its architecture reconcile with the digest, the light-write carry
# and the self-started review; the brainstorm-ba / check-backlog wording that relied on the old
# `Next step:` line; prd-contract §7 / §9; the Supervisor's `backlog drift:` line and the wrapup's
# `Backlog impact:` / `Follow-ups:` lines. Text checks only. Prints `ok: <label>` per passing case.
#
# Usage: bash .claude/lib/tests/backlog-drift-contract-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"

UB=.claude/commands/update-backlog.md
BA=.claude/commands/brainstorm-ba.md
CB=.claude/commands/check-backlog.md
PC=.claude/skills/discover/prd-contract.md
SV=.agents/reference/roles/supervisor.md
WU=.claude/team/prompts/wrapup.md
BD=.claude/lib/backlog-drift.mjs
FAILS=()
N=0
check() {  # check <rc> <label>
  N=$((N + 1))
  if [ "$1" -eq 0 ]; then echo "ok: $2"; else FAILS+=("$2"); fi
}
has() { grep -qF -- "$2" "$ROOT/$1"; }

for f in "$UB" "$BA" "$CB" "$PC" "$SV" "$WU" "$BD"; do
  [ -f "$ROOT/$f" ]; check $? "file present: $f"
done

{ has "$UB" '## Drift mode — `--drift`' && has "$UB" 'node .claude/lib/backlog-drift.mjs sync --from <scratch>/drift.json --write' \
  && has "$UB" 'node .claude/lib/backlog-drift.mjs report --json --prs auto --out <scratch>/drift.json' \
  && has "$UB" 'node .claude/lib/backlog-drift.mjs record --code-root <name> --rev <head>'; }
check $? 'update-backlog has the drift mode and its script calls'

{ has "$UB" 'Dispatch order after Phase 0 recovery' && has "$UB" 'its cell edits join the candidate in Phase 6'; }
check $? 'update-backlog dispatches drift, the architecture reconcile and the queue into one candidate'

has "$UB" 'never `.agents/sources/**`'
check $? 'update-backlog'"'"'s targeted reading never reads the sources'

has "$UB" 'protected form of `split`'
check $? 'update-backlog names the protected form of split'
has "$UB" 'dependents that wait for the remainder take the `delta-linked` Task as their dependency'
check $? 'a protected split redirects the dependents that wait for the remainder (spec §7 item 4)'

{ has "$UB" '### Architecture reconcile' && has "$UB" 'node .claude/lib/backlog-drift.mjs arch --json' \
  && has "$UB" 'arch --candidate .agents/.pending-update --apply'; }
check $? 'update-backlog has the architecture reconcile'

{ has "$UB" 'the architecture changed during the run' && has "$UB" 'never discarded'; }
check $? 'update-backlog re-checks the architecture digest and rolls an installed transaction forward'

{ has "$UB" 'superseded by NFR-m per D-k' && has "$UB" '**Approval:** approved by'; }
check $? 'update-backlog writes a legacy retirement through an approved scope D-n'

{ has "$UB" '--carry-review --from .agents/.update-carry.json' && has "$UB" '--carry-capture' && has "$UB" '.agents/.update-after.json'; }
check $? 'update-backlog carries a light write from a capture that outlives the pending dir, and journals its after-actions'

{ has "$UB" 'instead of printing `Next step:`' && ! has "$UB" 'Next step: /check-backlog --since D-k'; }
check $? 'update-backlog starts its review itself after a structural write'

{ has "$BA" 'its self-started review' && ! has "$BA" 'its `Next step:` review'; }
check $? 'brainstorm-ba relies on the self-started review'

{ has "$CB" 'it starts this review itself after a structural write' && ! has "$CB" '(its next step)'; }
check $? 'check-backlog names the self-started review'

{ has "$PC" '`/update-backlog` Phase 0 → reconcile mode (architecture reconcile)' && ! has "$PC" 'this contract does not settle it' \
  && has "$PC" '#531'; }
check $? 'prd-contract settles the backlog handoff in the architecture reconcile'

{ has "$SV" 'backlog drift: /update-backlog --drift — <N> merges (<M> decisions/plans) since <sha7>' \
  && has "$SV" 'node .claude/lib/backlog-drift.mjs count'; }
check $? 'the Supervisor adds the backlog drift line'

{ has "$WU" 'then `Backlog impact: none`' && has "$WU" 'carries that same `Backlog impact:` line' && has "$WU" 'Follow-ups: none'; }
check $? 'the wrapup writes the Backlog impact and Follow-ups lines'

EXEMPT='not counting the fixed `Operator touches:`, `Backlog impact:` and `Follow-ups:` lines'
{ has .claude/team/tracker/github-wrapup.md "$EXEMPT" && has .claude/team/tracker/jira-wrapup.md "$EXEMPT" \
  && has .claude/team/tracker/none-wrapup.md "$EXEMPT"; }
check $? 'the Wrap-up line cap exempts the fixed lines in every tracker fragment'

{ has "$UB" 'run stops before the write with `<id>: protected by <key>, not by its row — the trace cannot be' \
  && ! has "$UB" 'the protected form plus a `note`'; }
check $? 'a tracker-started Task with an inactive trace stops the reconcile, it is not kept as history'

{ has "$UB" 'it must print no `retrace` / `drop-trace` without `tracker`' \
  && has "$UB" 'one carrying `tracker` appears only now, once the PRD row is written'; }
check $? 'a retirement resolves the tracker-keyed re-traces it uncovers by the live status, it does not stop on them'

{ has "$BD" 'refuseUnlessLocal(root, `backlog-drift ${op}`)' && ! has "$BD" "'backlog-source.sh'), 'show'" \
  && has "$BD" 'architecture not reviewed — not a source'; }
check $? 'the drift script names its refusal and the draft rule'

for f in "${FAILS[@]+"${FAILS[@]}"}"; do echo "FAIL [$f]"; done
[ "${#FAILS[@]}" -eq 0 ] || { echo "backlog-drift-contract-test: FAIL"; exit 1; }
echo "backlog-drift-contract-test: OK ($N checks)"
