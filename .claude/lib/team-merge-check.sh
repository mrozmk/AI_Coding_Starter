#!/usr/bin/env bash
# Supervisor's merge check for a team PR: wrapup revision = PR source, memory-only after QA (plus an
# accepted docs/coding-standards.md item), then build + test-gate on the tested merge commit: push
# mode — the host's merge ref when its readiness answers `ok`, else the local merge (`stale-base`, or
# `local` for a host with no merge ref; team_local_merge); host mode — the host's merge (/pr-merge).
#
# Usage: bash .claude/lib/team-merge-check.sh <team> [--memory-reviewed] [--resolution-reviewed]
#   e.g. bash .claude/lib/team-merge-check.sh alfa
#   --memory-reviewed: the supervisor read a reported memory overlap (or committed a linear
#   memory-only fix on top of the wrapup) and accepts it.
#   --resolution-reviewed: the supervisor merged the line into the team branch to resolve a
#   mechanical conflict (team-pipeline.md §6 → PR conflicting outside memory); push mode only; the
#   source may be that one merge on the final revision when it changes only conflicted paths,
#   matches the landed starter half, passes the steps naming those paths and has an overlap review
#   recorded for it. Any refusal of a flagged run removes the run's earlier verdict.
#   cli mode: the accepted cli record replaces qa + wrapup; no memory checks.
#   quick: the accepted qa record replaces qa + wrapup; no memory checks (a quick run provisioned
#   before quick lost its wrapup keeps it — the final record is the mode's last role).
#   the cross-run overlap check (team-overlap.sh) runs on the validated pair after the memory
#   checks, on both providers (#410); a refusal with a list prints the pinned `team-overlap.sh
#   record` command that clears it, one before any list (a starter fetch, a check error) prints
#   the cause to repair.
#
# Run from the main checkout; works in the team clone (teams.clone_name).
# Never merges — push: team-integrate.sh, host: /pr-merge.
# Holds the machine gate lock (gate-lock.sh) from after the local refusals to the end of the test
# gate; a lock timeout is exit 3.
# Exit: 0 VERDICT ok · 1 VERDICT fail or dirty clone
#   3 refused (identity, stale merge, moved tips, records changed during the check, gate lock,
#     a local merge that conflicts or overlaps union-merged memory logs, an overlap review due or
#     unresolved)
#   4 recalculating (github merge ref pending), or an unreadable standards/patterns blob (repair the
#     clone's objects, e.g. git fetch, then rerun)
set -euo pipefail

usage() { sed -n '2,33p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
[ $# -ge 1 ] && [ $# -le 3 ] || usage
TEAM="$1"; shift
REVIEWED=0; RESOLVE=0
for a in "$@"; do
  case "$a" in
    --memory-reviewed) [ "$REVIEWED" = 0 ] || usage; REVIEWED=1 ;;
    --resolution-reviewed) [ "$RESOLVE" = 0 ] || usage; RESOLVE=1 ;;
    *) usage ;;
  esac
done
case "$TEAM" in -*) usage ;; esac

root="$(git rev-parse --show-toplevel)"
. "$root/.claude/lib/team-profile.sh"
team_profile_load "$root"
export HARNESS_MAIN="$root"  # build_check may name a kit here; never an inherited value
team_profile_require_supported
# The merge mode, never the provider name: push (we push the tested merge, team-integrate.sh) or
# host (the host merges, /pr-merge).
facts="$(TEAM_PR_PROFILE_ROOT="$root" bash "$root/.claude/lib/team-pr.sh" facts)" || exit $?
MERGE_MODE="$(jq -r '.merge_mode' <<<"$facts")"
case "$MERGE_MODE" in
  push|host) ;;
  *) echo "unknown merge mode '$MERGE_MODE'" >&2; exit 2 ;;
esac
if [ "$RESOLVE" = 1 ] && [ "$MERGE_MODE" = host ]; then
  echo "--resolution-reviewed: push mode only — the host merges this PR; bring the conflict to the Operator" >&2
  exit 2
fi
CLONE="$(team_clone_dir "$TEAM" "$root")"
[ -f "$CLONE/.agents/team/team.json" ] || { echo "error: no team clone at $CLONE" >&2; exit 1; }
cd "$CLONE"
# A role can create replace refs or grafts in the clone; the local merge, the checkout the gates run
# on and every read must see the real objects (patterns.md, #501).
export GIT_NO_REPLACE_OBJECTS=1 GIT_GRAFT_FILE=/dev/null
# A role-writable library must not run in this shell.
. "$root/.claude/lib/team-lib.sh"
. "$root/.claude/lib/team-modes.sh"
. "$root/.claude/lib/team-integrate-lib.sh"

die() { echo "$2" >&2; exit "$1"; }
# push only: the Azure DevOps adapter refuses `coords`. Main dispatcher, origin of the clone (cwd).
REPO=""; REPO_URL=""
if [ "$MERGE_MODE" = push ]; then
  REPO="$(team_ie_pr "$CLONE" coords)" \
    || die 3 "cannot read the repo coordinates (team-pr.sh coords)"
  REPO_URL="$(team_ie_pr "$CLONE" url)" \
    || die 3 "cannot read the repo url (team-pr.sh url)"
fi
TD="$CLONE/.agents/team"
BRANCH="$(team_json branch)"; LINE="$(team_json line)"
RUN="$(cat "$TD/run" 2>/dev/null || true)"
# Any unsuccessful check removes this run's earlier verdict and auto-merge gate result, so neither
# integrate nor /pr-merge --auto acts on an `ok` the latest check contradicts (#394, #410).
mc_drop_verdict() {
  [ "$(jq -r '.run // ""' "$TD/runs/$RUN/merge-check.json" 2>/dev/null)" != "$RUN" ] \
    || rm -f "$TD/runs/$RUN/merge-check.json"
  local am="$root/.agents/team/watch/automerge/$TEAM.json"
  [ "$(jq -r '.run // ""' "$am" 2>/dev/null)" != "$RUN" ] || rm -f "$am"
}
ov_refuse() { mc_drop_verdict; die 3 "$1"; }
# A flagged run starts without the earlier verdict: every refusal below, a plain `die` included,
# leaves no `ok` behind.
[ "$RESOLVE" = 0 ] || [ -z "$RUN" ] || mc_drop_verdict
MODE="$(team_mode "$TD/team.json")" || die 1 "cannot read the mode of $TD/team.json"
# Taken BEFORE the qualification and confirmed after the gates: the verdict this writes is only
# about the records that were in the run when it started (Amendment 3 point 2). push only — in
# host mode this script adds only the overlap check (#410).
digest0=""
[ "$MERGE_MODE" != push ] || digest0="$(team_records_digest "$TD" "$RUN")"

[ ! -f "$TD/session.json" ] || die 3 "a role is still live ($(jq -r .role "$TD/session.json")) — wait for it to finish"
# The final record is the mode's last role: cli in cli, qa in quick, wrapup otherwise.
LAST="$(team_mode_last_role "$MODE" "$CLONE")"
[ -n "$LAST" ] || die 3 "mode $MODE: the TeamLead has not chosen the run's mode yet — run team-run.sh first"
if [ "$LAST" != wrapup ]; then
  cl="$(team_accepted_record "$(team_run_ref "$TD" "$RUN")" "$LAST")"
  [ -n "$cl" ] || die 3 "no accepted $LAST record in run '${RUN:-none}' — run team-run.sh first"
  [ "$(jq -r .verdict "$cl")" = done ] || die 3 "accepted $LAST record is not done"
  want="$(jq -r .output_rev "$cl")"; pr="$(jq -r .pr_id "$cl")"
else
  # The final rework round's records (team-lead.md §9); merge-check.json stays at the run root.
  qa="$(team_accepted_record "$(team_run_ref "$TD" "$RUN")" qa)"
  [ -n "$qa" ] || die 3 "no accepted qa record in run '${RUN:-none}' — run team-run.sh first"
  [ "$(jq -r .verdict "$qa")" = done ] || die 3 "accepted qa record is not done"
  qa_rev="$(jq -r .output_rev "$qa")"; pr="$(jq -r .pr_id "$qa")"
  wr="$(team_accepted_record "$(team_run_ref "$TD" "$RUN")" wrapup)"
  [ -n "$wr" ] || die 3 "wrapup not done — run /start-team $TEAM"
  [ "$(jq -r .verdict "$wr")" = done ] || die 3 "accepted wrapup record is not done"
  want="$(jq -r .output_rev "$wr")"
fi
. "$root/.claude/lib/gate-lock.sh"
orig=""
# One EXIT trap for every path: restore the clone first, then drop the runner lock (github), then
# the machine gate lock. mc_run_lock_free is defined further down; before that nothing holds it.
finish() {
  [ -z "$orig" ] || git switch --quiet "$orig" \
    || echo "warning: clone left detached — git switch $orig" >&2
  ! declare -F mc_run_lock_free >/dev/null || mc_run_lock_free
  gate_lock_release
  team_resolution_cleanup
}
trap finish EXIT
trap 'gate_lock_cancel; exit 130' INT TERM HUP
gate_lock_acquire "team-merge-check $TEAM" || die 3 "machine gate lock not acquired — rerun later"
echo "test-gate: lock waited ${GATE_LOCK_WAITED}s (merge check)"
export TEAM_GATE_LOCK_TOKEN="$GATE_LOCK_TOKEN"
[ ! -f "$TD/session.json" ] \
  || die 3 "a role went live while waiting for the lock ($(jq -r .role "$TD/session.json"))"
# docs/coding-standards.md passes after QA only when this run's TeamLead accepted a standards item
# (team-lead.md §10) — so --memory-reviewed cannot bring in a standard the lead never accepted.
STD_OK=0
if [ "$LAST" = wrapup ] && [ -n "$RUN" ] && team_lead_accepts "$TD/runs/$RUN" \
    | jq -e 'any(.[]; .target == "docs/coding-standards.md")' >/dev/null 2>&1; then
  STD_OK=1
fi
# memory_only <from> <to> → prints the changed files; dies on a failed diff or a non-memory file
# (docs/coding-standards.md counts as memory here only with STD_OK).
memory_only() {
  local d bad
  # --no-renames: a move from code into memory must list the deleted source path too.
  d="$(git diff --no-renames --name-only "$1" "$2")" || die 3 "cannot diff $1..$2"
  bad="$(printf '%s\n' "$d" | grep -v -e '^\.agents/memory/' -e '^$' || true)"
  [ "$STD_OK" = 0 ] || bad="$(printf '%s\n' "$bad" | grep -v -e '^docs/coding-standards\.md$' -e '^$' || true)"
  [ -z "$bad" ] || die 3 "changes after QA outside .agents/memory/ and docs/coding-standards.md: $(echo $bad)"
  printf '%s\n' "$d" | grep -v '^$' || true
}

tips() {
  local out
  out="$(git ls-remote origin "refs/heads/$BRANCH" "refs/heads/$LINE")"
  SRC="$(awk -v r="refs/heads/$BRANCH" '$2 == r {print $1}' <<<"$out")"
  TGT="$(awk -v r="refs/heads/$LINE" '$2 == r {print $1}' <<<"$out")"
}
tips
[ -n "$SRC" ] || die 3 "source branch $BRANCH absent on origin"
git fetch --quiet origin "refs/heads/$BRANCH" "refs/heads/$LINE" || die 3 "cannot fetch $BRANCH / $LINE"
# The starter root: the overlap check reads it, and so does a resolution's starter comparison.
OSR="$(jq -r '.teams.starter_root // empty' "$root/.claude/project-profile.json" 2>/dev/null || true)"
if [ -n "$OSR" ]; then
  case "$OSR" in /*) ;; *) OSR="$root/$OSR" ;; esac
  git -C "$OSR" fetch --quiet origin main 2>/dev/null \
    || ov_refuse "overlap: unresolved — refused, starter fetch failed ($OSR)"
  ost="$(git -C "$OSR" rev-parse --verify -q refs/remotes/origin/main 2>/dev/null)" \
    || ov_refuse "overlap: unresolved — refused, starter origin/main unreadable ($OSR)"
fi
# A two-parent tip on the final revision reads like a conflict resolution: say where that goes.
res_hint() {
  local p
  p="$(team_ie_parents "$CLONE" "$SRC" 2>/dev/null)" || return 0
  [ "$(awk '{ print NF }' <<<"$p")" = 3 ] && [ "$(awk '{ print $2 }' <<<"$p")" = "$want" ] || return 0
  printf '%s' " — a conflict-resolution merge? read team-pipeline.md §6 → PR conflicting outside memory, then rerun with --resolution-reviewed"
}
RES=0
if [ "$SRC" != "$want" ] && [ "$RESOLVE" = 1 ]; then
  # No fallback to the memory-only route: the flag accepts exactly one resolution merge on W.
  rp="$(team_ie_parents "$CLONE" "$SRC")" || ov_refuse "cannot read the parents of $SRC"
  [ "$(awk '{ print NF }' <<<"$rp")" = 3 ] && [ "$(awk '{ print $2 }' <<<"$rp")" = "$want" ] \
    || ov_refuse "the source $SRC is not one merge on the $LAST revision $want — --resolution-reviewed accepts only that"
  team_resolution_check "$CLONE" "$want" "$SRC" "$TGT" "$OSR" \
    "$root/.agents/team/overlap/$TEAM-$RUN.starter.json" "$TEAM" "$(team_json ticket)" "$RUN" "$BRANCH" \
    || ov_refuse "resolution: refused — the reason is above"
  RES=1
  echo "resolution: R=$SRC W=$want L=$RES_L resolved $(tr -cd '\0' < "$RES_PATHS_FILE" | wc -c | tr -d ' ') path(s): $(tr '\0' ' ' < "$RES_PATHS_FILE")"
  [ -z "$RES_STARTER_LINES" ] || printf '%s\n' "$RES_STARTER_LINES"
elif [ "$LAST" != wrapup ]; then
  [ "$SRC" = "$want" ] || die 3 "source tip ${SRC:-absent} is not the $LAST revision $want — someone pushed after the $LAST role$(res_hint)"
elif [ "$SRC" != "$want" ]; then
  # After a reviewed conflict the supervisor may add a memory-only fix on top of the wrapup.
  [ "$REVIEWED" = 1 ] && git merge-base --is-ancestor "$want" "$SRC" 2>/dev/null \
    || die 3 "source tip ${SRC:-absent} is not the wrapup revision $want — someone pushed after wrapup$(res_hint)"
  mg="$(team_ie_merges "$CLONE" "$want" "$SRC")" || die 3 "cannot read the commits $want..$SRC"
  [ -z "$mg" ] || die 3 "source tip $SRC holds a merge commit after the $LAST revision — --memory-reviewed accepts linear memory fixes only; a conflict-resolution merge goes through --resolution-reviewed (team-pipeline.md §6)"
  fix="$(memory_only "$want" "$SRC")"
  echo "supervisor memory fix after wrapup: $(echo $fix)"
fi
[ "$RESOLVE" = 0 ] || [ "$RES" = 1 ] || echo "resolution: none — the source is the $LAST revision"
delta=""
if [ "$LAST" = wrapup ]; then
  if [ "$RES" = 1 ]; then delta="$(memory_only "$qa_rev" "$want")"; else delta="$(memory_only "$qa_rev" "$SRC")"; fi
fi
if [ "$RES" = 1 ] && [ -n "$RES_UNION" ]; then
  [ "$REVIEWED" = 1 ] \
    || ov_refuse "memory overlap (resolution): $RES_UNION — union-merged logs both sides changed; review them, then rerun with --memory-reviewed --resolution-reviewed"
  echo "memory overlap (resolution) reviewed: $RES_UNION"
fi
if [ -n "$delta" ]; then
  tr_rev="$(sed -n 's/^target_rev: //p' "$TD/runs/$(team_run_ref "$TD" "$RUN")/wrapup-$(jq -r .attempt "$wr").md" 2>/dev/null)"
  [ -n "$tr_rev" ] || die 3 "wrapup summary has no target_rev"
  # The standards writer may have rendered on an earlier target_rev than the summary names
  # (standards-render.json): that base judges docs/coding-standards.md, and patterns.md only when
  # the item promoted an entry there; every other memory path keeps the summary's base.
  rb="$(team_standards_render_rev "$TD/runs/$RUN" "$qa_rev" 2>&1)" || die 3 "$rb"
  rp="$(team_standards_render_rev "$TD/runs/$RUN" "$qa_rev" promotion 2>&1)" || die 3 "$rp"
  md="$(git diff --no-renames --name-only "$tr_rev" "$TGT" -- .agents/memory ':!.agents/memory/patterns.md')" \
    || die 3 "target_rev $tr_rev unknown or not comparable with $TGT"
  sd="$(git diff --no-renames --name-only "${rb:-$tr_rev}" "$TGT" -- docs/coding-standards.md)" \
    || die 3 "standards render base ${rb:-$tr_rev} unknown or not comparable with $TGT"
  pd="$(git diff --no-renames --name-only "${rp:-$tr_rev}" "$TGT" -- .agents/memory/patterns.md)" \
    || die 3 "standards render base ${rp:-$tr_rev} unknown or not comparable with $TGT"
  tdelta="$md"$'\n'"$sd"$'\n'"$pd"
  # Union merge would splice both versions silently; a human reads them first.
  ov="$(comm -12 <(printf '%s\n' "$delta" | sort) <(printf '%s\n' "$tdelta" | sort) | grep -v '^$' || true)"
  if [ -n "$ov" ]; then
    [ "$REVIEWED" = 1 ] || die 3 "memory overlap: $(echo $ov) changed on $LINE since wrapup — review them in the PR, then rerun with --memory-reviewed"
    echo "memory overlap reviewed: $(echo $ov)"
  fi
fi

# Cross-run overlap (#394, #410): the validated pair against the line since the run's base and this
# machine's other teams (ov_refuse above).
ov_pins="--source $SRC --target $TGT"
[ -z "$OSR" ] || ov_pins="$ov_pins --starter-target $ost"
orc=0
# shellcheck disable=SC2086 # the pins are shas and flags, no spaces
oout="$(cd "$root" && bash "$root/.claude/lib/team-overlap.sh" check "$TEAM" $ov_pins --save-list 2>&1)" || orc=$?
printf '%s\n' "$oout"
if [ "$orc" != 0 ]; then
  res="$(grep -m1 '^overlap:' <<<"$oout" || true)"
  dig="$(sed -n 's/^list: //p' <<<"$oout" || true)"
  # No list: the check stopped before the core, so no review can clear it.
  [ -n "$dig" ] || ov_refuse "${res:-overlap: unresolved — overlap check exit $orc} — refused; no list to review: fix the cause above, then rerun the merge check"
  ov_refuse "${res:-overlap: unresolved — overlap check exit $orc} — refused; record a review:
  bash .claude/lib/team-overlap.sh record $TEAM $ov_pins --list $dig --by <who> --note \"<what you read>\""
fi
# A resolution is a reviewed decision on the places it resolved: an entry recorded for R on this
# line tip must name every resolved path (an earlier review of W does not cover R).
if [ "$RES" = 1 ] && [ -s "$RES_PATHS_FILE" ]; then
  rrc=0
  rmiss="$(team_resolution_review "$root/.agents/team/overlap/$TEAM-$RUN.json" "$RUN" "$SRC" "$TGT")" || rrc=$?
  case "$rrc" in
    0) echo "resolution: overlap review recorded for R=$SRC" ;;
    3) ov_refuse "resolution: the overlap review for R does not list $rmiss — bring it to the Operator" ;;
    *) ov_refuse "resolution: no overlap review recorded for R=$SRC — record it: bash .claude/lib/team-overlap.sh record $TEAM $ov_pins --list <digest> --by <who> --note \"<what you read>\" (the check listed nothing → bring it to the Operator)" ;;
  esac
fi

if [ "$MERGE_MODE" = push ]; then
  # Same check integrate runs again under the lock, so the gate verdict and the push agree on what
  # "eligible" means. It also leaves the tested merge commit under $IE_MERGE_REF (the host's merge
  # ref `refs/team-pr/<pr>/merge`, or `refs/team-pr/<pr>/local-merge` when that one is stale or the
  # host has none).
  rc=0
  team_integration_eligible "$TEAM" "$CLONE" "$RUN" "$MODE" "$pr" || rc=$?
  case "$rc" in
    0) ;;
    4) die 4 "merge ref recalculating — rerun later" ;;
    *) die 3 "PR #$pr is not eligible for a merge check" ;;
  esac
  merge_commit="$IE_MERGE"; merge_ref="$IE_MERGE_REF"
  # readiness read the tips itself; if they disagree with ours, something moved mid-check already.
  [ "$IE_SRC" = "$SRC" ] && [ "$IE_TGT" = "$TGT" ] \
    || die 3 "PR head/base differ from origin tips — rerun"
  # A line move after the resolution may rewrite a starter-resolved path in the merge we would push.
  [ "$RES" = 0 ] || [ ! -s "$RES_COMPARED_FILE" ] || team_resolution_merge_keeps "$merge_commit" \
    || ov_refuse "resolution: refused — the reason is above"
elif [ "$MERGE_MODE" = host ]; then
# One read, judged whole: identity (fork included) on the same response the merge fields come from.
# Exit 3 is the identity refusal, 2 the coordinate failure (the adapter printed it), anything else
# the read's own status, as before.
rc=0
j="$(TEAM_PR_PROFILE_ROOT="$root" bash "$root/.claude/lib/team-pr.sh" state "$pr" --identity "$BRANCH" "$LINE")" \
  || rc=$?
case "$rc" in
  0) ;;
  3) die 3 "PR identity mismatch (#$pr)" ;;
  2) exit 1 ;;
  *) exit "$rc" ;;
esac
ms="$(jq -r '.host_merge.status' <<<"$j")"
case "$ms" in
  succeeded) ;;
  queued|notSet) die 3 "ADO merge not recalculated yet, rerun later (mergeStatus $ms)" ;;
  *) die 3 "ADO merge status is $ms — resolve on the PR first" ;;
esac
[ "$(jq -r '.host_merge.source_sha' <<<"$j")" = "$SRC" ] \
  || die 3 "ADO merge not recalculated yet, rerun later (lastMergeSourceCommit is not $SRC)"
# Target-push recompute is undocumented, so a stale merge is detected against the live target tip.
[ "$(jq -r '.host_merge.target_sha' <<<"$j")" = "$TGT" ] \
  || die 3 "stale merge — target moved; team-automerge-check.sh restarts it once, else click Restart merge in ADO and rerun"
merge_commit="$(jq -r '.host_merge.commit' <<<"$j")"
fi

[ -z "$(git status --porcelain)" ] || die 1 "clone $CLONE is dirty — refusing to switch"
if [ "$MERGE_MODE" = push ]; then
  # The ref is only the delivery vehicle — readiness fetched the commit (or eligibility built it)
  # into a ref we own (FETCH_HEAD is global and any concurrent fetch rewrites it). What we check
  # out is the IMMUTABLE SHA: a ref is mutable, so checking out the ref could put the gates on an
  # M0 while this verdict records an M1.
  echo "tested merge commit: $merge_commit (via $merge_ref)"
  [ "$(git rev-parse -q --verify "$merge_ref" || true)" = "$merge_commit" ] \
    || die 4 "$merge_ref is not $merge_commit — rerun"
  MERGE_OBJ="$merge_commit"
elif [ "$MERGE_MODE" = host ]; then
  MERGE_OBJ=FETCH_HEAD
  echo "fetching refs/pull/$pr/merge"
  git fetch --quiet origin "refs/pull/$pr/merge"
  [ "$(git rev-parse FETCH_HEAD)" = "$merge_commit" ] || die 3 "FETCH_HEAD is not lastMergeCommit $merge_commit"
fi
# An accepted standards item must stand once in the merge, and a promotion's pointer must name its
# final CS id — a reviewed conflict fix may renumber the rule and leave the pointer behind.
if [ "$STD_OK" = 1 ]; then
  sw="$(team_blob_tmp "$want" docs/coding-standards.md)" \
    || die 4 "cannot read the standards blob at $want — retry"
  sm="$(team_blob_tmp "$merge_commit" docs/coding-standards.md)" \
    || { team_rm_blobs "$sw"; die 4 "cannot read the standards blob at $merge_commit — retry"; }
  pm="$(team_blob_tmp "$merge_commit" .agents/memory/patterns.md)" \
    || { team_rm_blobs "$sw" "$sm"; die 4 "cannot read the patterns blob at $merge_commit — retry"; }
  src=0
  sout="$(python3 -I "$root/.claude/lib/team_wrapup.py" standards-merged "$TD/runs/$RUN" "$sw" "$sm" "$pm" 2>&1 >/dev/null)" \
    || src=$?
  team_rm_blobs "$sw" "$sm" "$pm"
  [ "$src" = 0 ] || die 3 "standards item not intact after the merge: ${sout#error: } — fix it in the reviewed merge"
fi

# The HEAD assertions below can only DETECT a clone that stayed put; they cannot stop a runner or a
# role from switching it to another commit while the gates read the tree (switch to M0, build,
# switch back to M1 — both assertions pass and the verdict describes a tree nobody tested). So the
# github path takes the TEAM RUNNER LOCK — the very `$TD/lock` directory `team-run.sh cmd_advance`
# takes, same path, same `pid` file, same never-auto-steal rule — and holds it across
# checkout → gates → restore. While it is held, no runner and no role can start in this clone.
#
# It is taken BEFORE `orig` is read and before any trap is armed: a process that LOSES this mkdir
# must not go on to own a restore trap, or its exit would `git switch` the clone back while the
# winner's gates are mid-build. Host mode takes no runner lock here (TT is read-only).
OWN_RUN_LOCK=""
# Only the process whose pid is in the lock removes it — the rule of team-run.sh's own trap.
# `OWN_RUN_LOCK=1` means "WE created this lock in this run", which is also the only case in which a
# lock with no pid in it may be removed (the pid write can fail after the mkdir). Otherwise the
# team-run.sh:429 rule applies: only the process whose pid is in the lock removes it.
mc_run_lock_free() {
  local p
  [ "$OWN_RUN_LOCK" = 1 ] || return 0
  p="$(cat "$TD/lock/pid" 2>/dev/null || true)"
  if [ "$p" = "$$" ] || [ -z "$p" ]; then
    rm -rf "$TD/lock" 2>/dev/null || true
    [ ! -e "$TD/lock" ] || echo "warning: could not remove $TD/lock — remove it by hand" >&2
  else
    echo "warning: runner lock is pid $p, not ours — left in place" >&2
  fi
  OWN_RUN_LOCK=""
}
if [ "$MERGE_MODE" = push ]; then
  mkdir "$TD/lock" 2>/dev/null \
    || die 3 "team runner active — runner lock held by pid $(cat "$TD/lock/pid" 2>/dev/null || echo unknown)"
  # Armed BEFORE the pid is written: a failed write must not leave the lock behind. Until our own
  # checkout succeeds this trap only drops the lock — there is nothing to restore yet.
  OWN_RUN_LOCK=1
  echo $$ > "$TD/lock/pid" || die 3 "cannot write $TD/lock/pid"
fi

orig="$(git rev-parse --abbrev-ref HEAD)"
git switch --quiet --detach "$MERGE_OBJ" || die 3 "cannot check out $MERGE_OBJ"
# What the gates are about to run on, by sha. The verdict below reports THIS commit, so if the
# checkout did not land where we think it did, there is no verdict to write. push only: host mode
# keeps its pre-#394 checks here; only the overlap check is shared (#410).
tested=""
if [ "$MERGE_MODE" = push ]; then
  tested="$(git rev-parse HEAD)"
  [ "$tested" = "$merge_commit" ] \
    || die 3 "the clone is at $tested, not the merge commit $merge_commit"
fi

echo "running build check on the merge ref (minutes): $TEAM_BUILD_CHECK"
set +e
# bash -c, cwd = the clone root: the build check is a project value, never ticket content.
bash -c "$TEAM_BUILD_CHECK" > "$TD/merge-check-build.log" 2>&1
build_rc=$?
# Build checked first so a compile error is reported as `build: exit`, not as a gate failure.
gate_out="test-gate: skipped — build failed"; gate_rc=1
if [ "$TEAM_TEST_GATE" = none ]; then
  gate_out="test-gate: none"; gate_rc=0
elif [ "$build_rc" = 0 ]; then
  echo "running test-gate (minutes)"
  gate_out="$(bash "$TEAM_TEST_GATE" 2>&1)"
  gate_rc=$?
fi
# The suite steps naming the resolved paths, on M, still under both locks (team_resolution_steps).
res_rc=0; res_out=""
if [ "$RES" = 1 ] && [ -s "$RES_PATHS_FILE" ]; then
  team_resolution_steps "$root" "$CLONE" "$want" "$RES_L" "$tested" > "$RES_DIR/steps.txt" 2>&1
  res_rc=$?
  res_out="$(cat "$RES_DIR/steps.txt")"
fi
set -e

# Still on the commit the gates were started on: a build check that switched the clone underneath
# itself would otherwise have its result recorded against a commit it never built.
[ "$MERGE_MODE" != push ] || [ "$(git rev-parse HEAD)" = "$tested" ] \
  || die 3 "void: the clone moved off $tested during the check — rerun"
git switch --quiet "$orig"
orig=""
mc_run_lock_free
gate_lock_release

old_src="$SRC"; old_tgt="$TGT"
tips
[ "$SRC" = "$old_src" ] && [ "$TGT" = "$old_tgt" ] || die 3 "void: tips moved during check — rerun"
if [ "$MERGE_MODE" = push ]; then
  # The tips can sit still while the WORK moves: a new accepted record after the verdict means the
  # gates ran on a workflow state that no longer exists.
  [ "$(team_records_digest "$TD" "$RUN")" = "$digest0" ] \
    || die 3 "void: records changed during check — rerun"
  # Amendment 8: the commit the integrator would push now must still be the tested one — the host may
  # have rebuilt its merge ref, or the local merge may no longer come out the same (the rest of
  # eligibility is integrate's own re-check).
  team_merge_commit_now "$CLONE" "$pr" "$LINE" "$BRANCH" || true
  [ "$IE_MERGE" = "$merge_commit" ] || die 4 "merge ref recalculated during check — rerun"
fi

[ -z "$res_out" ] || printf '%s\n' "$res_out"
[ "$res_rc" != 3 ] || ov_refuse "resolution steps: refused — the reason is above"
verdict=ok
[ "$build_rc" = 0 ] && [ "$gate_rc" = 0 ] && [ "$res_rc" = 0 ] || verdict=fail
res_json=""
if [ "$RES" = 1 ]; then
  res_json="$(jq -cn --arg m "$SRC" --arg w "$want" --arg l "$RES_L" --arg st "$RES_STARTER_TREE" \
    --arg steps "$RES_STEPS" --argjson p "$(team_resolution_paths_json)" \
    '{merge: $m, wrapup: $w, line_parent: $l, paths: $p,
      starter_tree: $st, steps: ($steps | split(" ") | map(select(. != "")))}')" \
    || die 3 "cannot write the resolution record"
fi
# push only: `merge-check.json` is the integrator's input; in host mode the PR is merged by hand
# through /pr-merge.
[ "$MERGE_MODE" != push ] \
  || team_merge_check_write "$TD/runs/$RUN/merge-check.json" "$RUN" "$pr" "$REPO" \
       "$BRANCH" "$LINE" "$SRC" "$TGT" "$tested" "$digest0" "$verdict" "$REPO_URL" "$res_json"
echo "VERDICT: $verdict"
echo "build: exit $build_rc (log: $TD/merge-check-build.log)"
grep -E '^test-gate:|NEW FAILURE' <<<"$gate_out" || echo "test-gate: exit $gate_rc"
echo "validated source=$SRC target=$TGT"
[ "$verdict" = ok ]
