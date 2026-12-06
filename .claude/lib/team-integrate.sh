#!/usr/bin/env bash
# Integrates a team PR by publishing the EXACT commit the gates ran on: a plain, non-force push of
# the tested merge commit `M = merge(T, S)` onto the PR's base. The host then marks the request
# merged because its head became reachable from the base.
#
# Usage: bash .claude/lib/team-integrate.sh <team> [--base <branch>] [--settings-approved]
#   e.g. bash .claude/lib/team-integrate.sh alfa
#   --base <branch>: integrate into a line other than teams.trunk (it must be the team's `line`).
#   --settings-approved: the Operator's approval of a settings change the classifier refuses — a
#     terminal only, the PR number typed back (#455).
#
# Run from the main checkout, after `team-merge-check.sh <team>` printed VERDICT ok. It never
# merges through the API: no `gh pr merge` (it cannot promise the tested M), no admin override, no
# rebase, no force. A server that refuses the push (branch protection) is a STOP, not a fallback.
#
# Order: the merge mode (push only) and teams.merged_wait_secs · the clone's origin fetch and push
# URLs (fetch: the main checkout's origin; push: one of its push URLs) and the repo identity · lock
# the base · read-only recovery of an earlier intent · merge-check.json · the base is still the validated target · the
# settings classifier (team_settings_diff.py) on the tested merge (T..M) · re-run the eligibility
# check under the lock · the merge policy gate (team-merge-policy.sh --gate integrate, from the
# main checkout; silent unless enforce) · the parents of M (read with clone-local overrides off) ·
# write the intent · push `M^{commit}` from the main checkout to the validated origin URL · verify
# the base is M and the PR is MERGED · delete the team's remote branch when it still points at the
# validated source (one line: deleted / kept / delete failed; never changes the exit code; a push
# between the read and the plain delete is not caught — the same accepted window as /pr-merge).
# Every PR read goes through the main checkout's dispatcher.
#
# Exit: 0 integrated, PR MERGED · 2 usage / a host-mode or unknown merge mode / an invalid
#     teams.merged_wait_secs / --settings-approved without a terminal
#   3 refused with NO effect (lock held, missing or stale merge-check, moved sha, non-ff push, a
#     settings change the classifier refuses or that is not confirmed, a merge policy refusal, a
#     clone origin with another fetch or push URL, an intent of another repository, a merge commit whose
#     parents are not T S)
#   4 partial or unknown effect (code published but the PR is not MERGED, server refused, network)
# Bash 3.2 compatible (macOS /bin/bash).
set -euo pipefail

usage() { sed -n '2,35p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
die() { echo "error: $2" >&2; exit "$1"; }

TEAM=""; BASE_OPT=""; APPROVE=0
while [ $# -gt 0 ]; do
  case "$1" in
    --base) BASE_OPT="${2:-}"; shift 2 || usage; [ -n "$BASE_OPT" ] || usage ;;
    --settings-approved) APPROVE=1; shift ;;
    -*)     usage ;;
    *)      [ -z "$TEAM" ] || usage; TEAM="$1"; shift ;;
  esac
done
[ -n "$TEAM" ] || usage
[ "$APPROVE" = 0 ] || [ -t 0 ] \
  || die 2 "--settings-approved is the Operator's: run it in a terminal (stdin is not a TTY)"

# ---- 1. profile, clone, the target line ---------------------------------------------------------

root="$(git rev-parse --show-toplevel)"
. "$root/.claude/lib/team-profile.sh"
team_profile_load "$root"
team_profile_require_supported
# The merge mode, never the provider name: push runs here, host completes the request itself.
facts="$(TEAM_PR_PROFILE_ROOT="$root" bash "$root/.claude/lib/team-pr.sh" facts)" || exit $?
MM="$(jq -r '.merge_mode // ""' <<<"$facts")"
case "$MM" in
  push) ;;
  host) die 2 "merge mode host (pr_provider=$TEAM_PR_PROVIDER): the host completes the request — use /pr-merge" ;;
  *)    die 2 "unknown merge mode '$MM'" ;;
esac
# Typed in jq: a shell regex cannot tell 30 from "30", and `// empty` would turn false into the default.
MWS="$(jq -r '.teams | if has("merged_wait_secs") then .merged_wait_secs
    | if type == "number" and . == floor and . >= 0 and . <= 600 then floor | tostring else "invalid" end
  else "30" end' "$root/.claude/project-profile.json")" || die 2 "cannot read teams.merged_wait_secs"
[ "$MWS" != invalid ] || die 2 "teams.merged_wait_secs must be an integer 0-600"
CLONE="$(team_clone_dir "$TEAM" "$root")"
[ -f "$CLONE/.agents/team/team.json" ] || die 3 "no team clone at $CLONE"
cd "$CLONE"
# A role can create replace refs or grafts in the clone: every git read and the pushed object's view
# ignore them (patterns.md, #501).
export GIT_NO_REPLACE_OBJECTS=1 GIT_GRAFT_FILE=/dev/null
# The main checkout's lib, as team-merge-check.sh: the clone's is role-writable (#455).
. "$root/.claude/lib/team-lib.sh"
. "$root/.claude/lib/team-modes.sh"
. "$root/.claude/lib/team-integrate-lib.sh"
. "$root/.claude/lib/team-integrate-lock.sh"

# ---- 1b. the push destination and the repo identity --------------------------------------------
# Every fetch URL of the clone's origin must be the main checkout's origin, and every push URL one of
# the main checkout's push URLs, byte for byte (git expands a pushInsteadOf of the global config into
# the push URLs of both, never into the fetch URL); every ls-remote and push this script runs itself
# then goes through the main checkout's git against that URL, so a clone pushurl or insteadOf changed
# later (an Operator wait, the host poll) redirects no write. The clone-side reads (the local merge's
# fetch, the adapter's readiness) keep the clone's origin; their answers are checked against the
# validated T, S and M before anything is written.
redact_url() { printf '%s' "$1" | sed -E 's#^([A-Za-z][A-Za-z0-9+.-]*://)[^/[:space:]]*@#\1#'; }
MO="$(git -C "$root" remote get-url origin)" || die 3 "cannot read the origin of $root"
MP="$(git -C "$root" remote get-url --push --all origin)" || die 3 "cannot read the origin of $root"
fu="$(git -C "$CLONE" remote get-url --all origin)" || die 3 "cannot read the origin of $CLONE"
pu="$(git -C "$CLONE" remote get-url --push --all origin)" || die 3 "cannot read the origin of $CLONE"
while IFS= read -r u; do
  [ -n "$u" ] || continue
  [ "$u" = "$MO" ] \
    || die 3 "origin of $CLONE points at $(redact_url "$u"), not $(redact_url "$MO") — nothing was pushed"
done <<EOF
$fu
EOF
while IFS= read -r u; do
  [ -n "$u" ] || continue
  printf '%s\n' "$MP" | grep -qxF -- "$u" \
    || die 3 "origin of $CLONE points at $(redact_url "$u"), not $(redact_url "$MO") — nothing was pushed"
done <<EOF
$pu
EOF
CLONE_OBJ="$(git -C "$CLONE" rev-parse --path-format=absolute --git-path objects)" \
  || die 3 "cannot read the object store of $CLONE — nothing was pushed"
REPO="$(team_ie_pr "$CLONE" coords)" \
  || die 3 "cannot read the repo coordinates (team-pr.sh coords) — nothing was pushed"
REPO_URL="$(team_ie_pr "$CLONE" url)" \
  || die 3 "cannot read the repo url (team-pr.sh url) — nothing was pushed"

TD="$CLONE/.agents/team"
BRANCH="$(team_json branch)"; LINE="$(team_json line)"
RUN="$(cat "$TD/run" 2>/dev/null || true)"
MODE="$(team_mode "$TD/team.json")" || die 3 "cannot read the mode of $TD/team.json"
B="${BASE_OPT:-$TEAM_TRUNK}"
# The team's own `line` IS the PR base; integrating anywhere else would push a merge commit whose
# first parent is not the branch we are updating.
[ "$B" = "$LINE" ] \
  || die 3 "team line is $LINE, not $B — pass --base $LINE to integrate into it"

# The run's TeamLead ends once the PR is in; never a reason to fail the integration (retryable).
finalize_lead() {
  # The lead's notes go to the shared log (once per run) before the lead ends; never fails the merge.
  (cd "$root" && bash .claude/lib/team-lead.sh log-append "$TEAM" merged) >/dev/null 2>&1 \
    || echo "warn: teamlead log not appended — retry: bash .claude/lib/team-lead.sh log-append $TEAM merged" >&2
  (cd "$root" && bash .claude/lib/team-lead.sh finalize "$TEAM" merged) >/dev/null 2>&1 \
    || echo "warn: TeamLead not finalized — retry: bash .claude/lib/team-lead.sh finalize $TEAM merged" >&2
}

# The batch gate's due line from the main checkout (this shell sits in the clone); never changes the
# exit. $B is the base actually integrated into: a merge into another base does not move the gate.
batch_due() {
  [ ! -f "$root/.claude/lib/batch-gate.sh" ] || bash "$root/.claude/lib/batch-gate.sh" -C "$root" due --merged "here=$M@$B" || true
}

ls_rem() {  # ls_rem <ref> → the sha on origin, empty when absent; rc 1 when the call itself failed
  local o
  o="$(git -C "$root" ls-remote "$MO" "$1" 2>&1)" || { printf '%s\n' "$o" >&2; return 1; }
  printf '%s' "$o" | awk 'NR == 1 { print $1 }'
}

# The team's remote branch, once the PR is in: deleted only while it still points at the validated
# S, is the team's own branch the validation bound, is no long-lived branch and no other open PR's
# head. Exactly one line (deleted / kept / delete failed), always rc 0 — the merge is already done.
delete_source() {
  local br="$BRANCH" kf krc=0 keep prot ids id st now out drc=0 err
  if [ -z "$br" ] || [ "$br" = "$B" ] || [ "$br" = "$TEAM_TRUNK" ]; then
    echo "kept: ${br:-<none>} — long-lived or target branch"; return 0
  fi
  [ -n "$VHEAD" ] || { echo "kept: $br — intent names no head ref"; return 0; }
  [ "$VHEAD" = "$br" ] || { echo "kept: $br — intent head ref is $VHEAD"; return 0; }
  # KEEP: the /pr-merge rule (pr-merge.md → Guardrails), read from the main checkout.
  kf="$( cd "$root" && bash .claude/lib/branch-model.sh fields 2>&1 )" || krc=$?
  if [ "$krc" != 0 ] && [ "$krc" != 3 ]; then
    echo "kept: $br — branch model unreadable"; return 0
  fi
  keep=""; prot=""
  if [ "$krc" = 0 ]; then
    keep="$(printf '%s\n' "$kf" | sed -nE 's/^(trunk|integration|maintenance|protected)=//p' \
      | tr '\n' ' ')" || keep=""
    prot="$(printf '%s\n' "$kf" | sed -n 's/^protected=//p')" || prot=""
  fi
  # No Branch model block (rc 3) or an empty Protected field → the /push fallback set.
  [ -n "${prot// /}" ] || keep="$keep main master trunk develop"
  case " $keep " in *" $br "*) echo "kept: $br — long-lived branch"; return 0 ;; esac
  # Shared head: deleting the branch would close another open PR on it (/pr-merge Step 6 item 0).
  ids="$( team_ie_pr "$CLONE" by-branch "$br" 2>/dev/null )" \
    || { echo "kept: $br — open-PR lookup failed"; return 0; }
  for id in $ids; do
    [ "$id" != none ] && [ "$id" != "$PR" ] || continue
    st="$( team_ie_pr "$CLONE" state "$id" 2>/dev/null | jq -r '.status // ""' 2>/dev/null )" \
      || st=""
    case "$st" in
      completed|abandoned) ;;
      active) echo "kept: $br — head of open PR #$id"; return 0 ;;
      *)      echo "kept: $br — PR #$id state unknown"; return 0 ;;
    esac
  done
  now="$(ls_rem "refs/heads/$br" 2>/dev/null)" \
    || { echo "delete failed: cannot read origin $br"; return 0; }
  [ -n "$now" ] || { echo "deleted: $br (already absent on origin)"; return 0; }
  [ "$now" = "$S" ] || { echo "kept: $br moved to $now after validation"; return 0; }
  # Plain delete: a push landing between the read above and this call is not caught (the same
  # accepted window as /pr-merge — a compare-and-swap would need a forced push, banned here).
  out="$(git -C "$root" push --porcelain --no-follow-tags "$MO" --delete "refs/heads/$br" 2>&1)" || drc=$?
  if [ "$drc" = 0 ]; then
    echo "deleted: $br"
  else
    err="$(printf '%s\n' "$out" | grep -v -e '^To ' -e '^Done$' -e '^[[:space:]]*$' | sed -n 1p)" \
      || err=""
    echo "delete failed: ${err:-git push exit $drc}"
  fi
  return 0
}

# ---- 2. the integration lock for this base ------------------------------------------------------

# `$root` was resolved BEFORE the cd: inside the clone `--show-toplevel` answers the clone, and the
# lock would be invisible to the solo worker flow and to every other team on this base.
OWNER="team-integrate:$TEAM:$$"
til_acquire "$root" "$B" "$OWNER" $$ || exit 3
# Releases only OUR lock: `til_release` checks the owner AND the nonce `til_acquire` just wrote, so
# a lock of the same label taken later by somebody else is never removed by this trap.
trap 'til_release "$root" "$B" "$OWNER" "$TIL_TOKEN" >/dev/null 2>&1 || true' EXIT

# ---- the intent -------------------------------------------------------------------------------

INTENT="$root/.agents/team/integrate/$TEAM-$RUN.json"
# VHEAD: the head ref a merge-check validated for this integration — bound once (fresh path or the
# intent) and carried through every rewrite, so an old intent without it stays without it.
PR=""; T=""; S=""; M=""; DIG=""; NOTE=""; VHEAD=""; SA=""
intent_write() {  # intent_write <state> [note]
  mkdir -p "$(dirname "$INTENT")"
  jq -n --arg team "$TEAM" --arg run "$RUN" --arg repo "$REPO" --arg url "$REPO_URL" --arg pr "$PR" \
    --arg base "$B" --arg t "$T" --arg s "$S" --arg m "$M" --arg dig "$DIG" \
    --arg head "$VHEAD" --arg sa "$SA" \
    --arg st "$1" --arg note "${2:-}" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '{team: $team, run: $run, repo: $repo, repo_url: $url, pr: $pr, base: $base, target_sha: $t, source_sha: $s,
      merge_sha: $m, records_digest: $dig, state: $st, at: $at, note: $note}
     + (if $head == "" then {} else {head_ref: $head} end)
     + (if $sa == "" then {} else {settings_approved: $sa} end)' \
    > "$INTENT.tmp" && mv "$INTENT.tmp" "$INTENT"
}

# ---- 3. recovery — READ ONLY, before anything else ---------------------------------------------

# The only safe answer to "did my push land?" is to look at the base. A second push of M is never
# needed: if M is already in the base, the work is published, whatever the client was told.
PUBLISHED=0
if [ -f "$INTENT" ]; then
  ist="$(jq -r '.state // ""' "$INTENT")"
  PR="$(jq -r '.pr // ""' "$INTENT")"; T="$(jq -r '.target_sha // ""' "$INTENT")"
  S="$(jq -r '.source_sha // ""' "$INTENT")"; M="$(jq -r '.merge_sha // ""' "$INTENT")"
  DIG="$(jq -r '.records_digest // ""' "$INTENT")"; VHEAD="$(jq -r '.head_ref // ""' "$INTENT")"
  SA="$(jq -r '.settings_approved // ""' "$INTENT")"
  ibase="$(jq -r '.base // ""' "$INTENT")"
  irepo="$(jq -r '.repo // ""' "$INTENT")"; iurl="$(jq -r '.repo_url // ""' "$INTENT")"
  [ "$ibase" = "$B" ] \
    || die 3 "the intent of run $RUN targets $ibase, not $B — integrate that base or remove it"
  [ "$irepo" = "$REPO" ] || die 3 "the intent of run $RUN names $irepo, not $REPO — check it by hand"
  # An intent without repo_url predates #487, whose writer was GitHub-only.
  jq -e 'has("repo_url")' "$INTENT" >/dev/null || iurl="https://github.com/$irepo"
  [ -n "$iurl" ] && [ "$iurl" = "$REPO_URL" ] \
    || die 3 "the intent of run $RUN names ${iurl:-an empty repo_url}, not $REPO_URL — check it by hand"
  if [ "$ist" = done ]; then
    # Even a finished integration is re-read against the base: `done` means "we published M", and
    # reporting that as the current state while the base has moved on to something else would hide
    # exactly the case the contract is about.
    dnow="$(ls_rem "refs/heads/$B")" || die 4 "cannot read origin $B — state unchanged, rerun"
    [ "$dnow" = "$M" ] \
      || die 3 "base moved past M — manual check (base $dnow, recorded M $M, intent done)"
    echo "already integrated: PR #$PR M=$M"
    delete_source
    finalize_lead
    batch_due
    exit 0
  fi
  # `stale` and `rejected` are not skipped: the base may have become readable or returned to T.
  now="$(ls_rem "refs/heads/$B")" || die 4 "cannot read origin $B — state unchanged, rerun"
  if [ "$now" = "$M" ]; then
    PUBLISHED=1
    intent_write published
  elif [ "$now" = "$T" ]; then
    echo "no push landed — retrying (base still $T)"
  else
    # The contract is `base == M`, EXACTLY (Amendment 1): "M is an ancestor of the base" is not it.
    # It means somebody published on top of our result (or instead of it), and whether the tested
    # tree survived that is not something this tool can decide. The intent is left untouched so a
    # human reads the same state we did.
    die 3 "base moved past M — manual check (base $now, T $T, M $M)"
  fi
fi

if [ "$PUBLISHED" = 0 ]; then

# ---- 4. the merge-check verdict for THIS run ----------------------------------------------------

MC="$TD/runs/$RUN/merge-check.json"
[ -f "$MC" ] || die 3 "no merge-check for run ${RUN:-none} — run team-merge-check.sh $TEAM"
# ONE read, then every field comes from that snapshot. Field-by-field `jq "$MC"` calls would let a
# concurrent merge-check swap the file between two of them: we would check an `ok` verdict and then
# push the M of a different, unverified check.
MCJ="$(cat "$MC")" || die 3 "cannot read $MC"
# TEST SEAM (fixtures only, explicit non-empty value): runs immediately after the snapshot read and
# before any field is used, which is precisely the window a second `jq "$MC"` would have read in.
# Subshell, errexit off: the seam must never decide the run's outcome, only stage the file swap.
[ -z "${TEAM_INTEGRATE_SNAPSHOT_HOOK:-}" ] \
  || ( set +e; eval "$TEAM_INTEGRATE_SNAPSHOT_HOOK" ) || true
mcf() { jq -r --arg k "$1" '.[$k] // ""' <<<"$MCJ"; }
mcv="$(mcf verdict)"
[ "$mcv" = ok ] || die 3 "merge-check verdict is '${mcv:-none}' — rerun team-merge-check.sh $TEAM"

# The PR comes from the RECORDS, never from the merge-check file: the file is what we are checking.
if [ "$MODE" = cli ]; then
  erec="$(team_accepted_record "$(team_ie_run_ref "$TD" "$RUN")" cli)"
  [ -n "$erec" ] || die 3 "no accepted cli record in run ${RUN:-none}"
else
  erec="$(team_accepted_record "$(team_ie_run_ref "$TD" "$RUN")" qa)"
  [ -n "$erec" ] || die 3 "no accepted qa record in run ${RUN:-none}"
fi
PR="$(jq -r '.pr_id // ""' "$erec")"
[ -n "$PR" ] && [ "$PR" != null ] || die 3 "the accepted record of run $RUN names no PR"
for pair in "run=$RUN" "pr=$PR" "repo=$REPO" "repo_url=$REPO_URL" "head_ref=$BRANCH" "base_ref=$LINE"; do
  k="${pair%%=*}"; want="${pair#*=}"
  got="$(mcf "$k")"
  [ "$got" = "$want" ] \
    || die 3 "merge-check $k is '$got', not '$want' — rerun team-merge-check.sh $TEAM"
done
VHEAD="$BRANCH"
[ "$(mcf base_ref)" = "$B" ] || die 3 "merge-check targets another base — rerun"
T="$(mcf target_sha)"; S="$(mcf source_sha)"
M="$(mcf merge_sha)"; DIG="$(mcf records_digest)"
[ -n "$T" ] && [ -n "$S" ] && [ -n "$M" ] || die 3 "merge-check for run $RUN is incomplete"

# ---- 5. the base is still the target the gates ran against --------------------------------------

base_now="$(ls_rem "refs/heads/$B")" || die 4 "cannot read origin $B — nothing was pushed"
[ "$base_now" = "$T" ] \
  || die 3 "target moved since merge-check — rerun merge-check (base is ${base_now:-absent}, not $T)"

# ---- 5b. the settings classifier, under the lock (#455) ---------------------------------------
# The auto-merge gate's own check, so a skipped gate cannot let a settings change through. Before
# step 6: every evidence check runs again after an Operator's wait. It reads T..M — what is pushed —
# so a merge result that writes settings the source never did is judged too (#487).
# The verdict carries PR-controlled permission strings: shown on one line, control characters visible.
# Bytes >= 0x80 pass untouched (the classifier's em dashes are UTF-8); every other control byte → '?'.
show_verdict() { printf '%s' "$1" | LC_ALL=C tr '\n\r\t' '   ' | LC_ALL=C tr '\001-\037\177' '?'; }
SA=""; scrc=0  # unlike VHEAD, reset here: an approval never carries over to a retry
sv="$(python3 -I "$root/.claude/lib/team_settings_diff.py" "$CLONE" "$root" "$T" "$M")" || scrc=$?
svd="$(show_verdict "$sv")"
case "$scrc:$sv" in
  0:*)
    [ -z "$sv" ] || echo "settings: $svd"
    [ "$APPROVE" = 0 ] || echo "settings: nothing to approve" ;;
  1:*' — refuse: '*)
    [ "$APPROVE" = 1 ] || die 3 "settings: $svd — needs the Operator: they run bash .claude/lib/team-integrate.sh $TEAM --base $B --settings-approved in a terminal"
    echo "settings: $svd" >&2
    printf 'Operator approval of the settings change in PR #%s — type the PR number to confirm: ' "$PR" >&2
    IFS= read -r typed || typed=""
    [ "${typed#\#}" = "$PR" ] || die 3 "not confirmed — nothing was pushed"
    # A merge check rerun during the wait (e.g. an overlap refusal deletes the verdict) voids it.
    [ "$(cat "$MC" 2>/dev/null)" = "$MCJ" ] \
      || die 3 "merge-check changed while waiting for the Operator — rerun team-merge-check.sh $TEAM"
    SA="$sv"
    echo "settings approved in a terminal" ;;
  *) die 3 "settings check failed (exit $scrc) — nothing was pushed; rerun team-merge-check.sh $TEAM" ;;
esac

# ---- 6. the eligibility check again, under the lock ---------------------------------------------

erc=0
team_integration_eligible "$TEAM" "$CLONE" "$RUN" "$MODE" "$PR" || erc=$?
case "$erc" in
  0) ;;
  4) die 4 "PR #$PR is not ready right now — rerun later" ;;
  *) die 3 "PR #$PR is no longer eligible — nothing was pushed" ;;
esac
# Reviewer 3: a record added after the verdict means the workflow resumed, and the gates ran on a
# state that no longer exists. Name and sha256, never a timestamp.
[ "$(team_records_digest "$TD" "$RUN")" = "$DIG" ] \
  || die 3 "workflow resumed after merge-check — rerun merge-check"
[ "$IE_SRC" = "$S" ] || die 3 "PR head is $IE_SRC, not the validated $S — rerun merge-check"
[ "$IE_TGT" = "$T" ] || die 3 "PR base is $IE_TGT, not the validated $T — rerun merge-check"
[ "$IE_MERGE" = "$M" ] \
  || die 3 "the merge ref is $IE_MERGE, not the tested $M — rerun merge-check"

# ---- 6b. the merge policy gate, under the lock (#453; silent unless the policy is enforce) --------

grc=0
gout="$(cd "$root" && bash "$root/.claude/lib/team-merge-policy.sh" "$TEAM" --gate integrate --run "$RUN" --pr "$PR" --pin "project=$S:$T" 2>&1)" || grc=$?
[ "$grc" = 0 ] || die 3 "${gout:-merge policy: refused} — nothing was pushed"
if [ -n "$gout" ]; then
  echo "$gout"
  # The host's (or the clone's) merge may differ from the isolated evaluation: push only that tree.
  PTREE="$(sed -n 's/.* · project-tree \([0-9a-f]*\) · .*/\1/p' <<<"$gout")"
  [ -n "$PTREE" ] && [ "$(git -C "$CLONE" rev-parse "$M^{tree}")" = "$PTREE" ] \
    || die 3 "the merge commit $M has another tree than the one the merge policy evaluated — nothing was pushed; rerun merge-check"
fi

# ---- 7. the last look, then the durable intent --------------------------------------------------

# The object pushed is M with exactly the parents T S, read with clone-local overrides off.
mp="$(team_ie_parents "$CLONE" "$M")" || die 3 "cannot read the parents of $M — nothing was pushed"
[ "$mp" = "$M $T $S" ] \
  || die 3 "the merge commit $M has parents ${mp#"$M"}, not the validated $T $S — nothing was pushed"
main_before="$(ls_rem "refs/heads/$B")" || die 4 "cannot read origin $B — nothing was pushed"
# Amendment 1: a plain push would also accept any ancestor of M, so this refusal — not the push —
# is what reports a base that moved between the check and now.
[ "$main_before" = "$T" ] \
  || die 3 "base is ${main_before:-absent}, not the validated target $T — rerun merge-check"
intent_write pending

# ---- 8. the push: the tested M, by sha, onto the base -------------------------------------------

echo "pushing $M onto $B of $REPO_URL (PR #$PR)"
set +e
# From the main checkout (trusted: its refs cannot shadow the object expression) with the clone's
# objects as an alternate; `^{commit}` names the object, never a ref; no tag is followed.
out="$(GIT_ALTERNATE_OBJECT_DIRECTORIES="$CLONE_OBJ" git -C "$root" push --porcelain --no-follow-tags "$MO" "$M^{commit}:refs/heads/$B" 2>&1)"
prc=$?
set -e
printf '%s\n' "$out" | sed 's/^/  | /'
# The porcelain status line for OUR refspec: <flag> TAB <local>:<remote> TAB <summary>.
pline="$(printf '%s\n' "$out" \
  | awk -F'\t' -v r=":refs/heads/$B" 'NF >= 3 && index($2, r) { print; exit }')"
TAB="$(printf '\t')"
flag="${pline%%$TAB*}"
rest="${pline#*$TAB}"; summary="${rest#*$TAB}"

push_unknown() {  # the read-only answer of step 3, for a push whose outcome we do not know
  local n
  n="$(ls_rem "refs/heads/$B")" || die 4 "push result unknown and origin $B unreadable — rerun"
  if [ "$n" = "$M" ]; then
    echo "push reported an error but $B is M — continuing with the verification"
    return 0
  fi
  if [ "$n" = "$T" ]; then
    die 4 "push result unknown, base unchanged — rerun team-integrate.sh $TEAM"
  fi
  die 4 "push result unknown and base is at $n — check it by hand"
}

case "$flag" in
  ' '|'*'|'=')
    # A fast-forward: the old value the SERVER saw. Porcelain abbreviates it, hence the prefix test.
    if [ "$flag" = ' ' ]; then
      old="${summary%%..*}"
      case "$T" in
        "$old"*) ;;
        *) echo "warning: base moved during push (was $old, not $T) — published tested M anyway" ;;
      esac
    fi ;;
  '!')
    case "$summary" in
      *'[remote rejected]'*)
        intent_write rejected "$summary"
        die 4 "server refused the push ($summary) — base unchanged; branch protection? stop,\
 do not change repo settings" ;;
      *'[rejected]'*)
        intent_write rejected "$summary"
        die 3 "target moved — rerun merge-check ($summary)" ;;
      *) push_unknown ;;
    esac ;;
  *) push_unknown ;;
esac
[ "$prc" = 0 ] || push_unknown

fi  # PUBLISHED

# ---- 9. the base really is M, and the PR really is MERGED ---------------------------------------

after="$(ls_rem "refs/heads/$B")" || die 4 "pushed, but origin $B is unreadable — verify by hand"
# Success is `base == M`, exactly — the same bar as the recovery above. A base that merely CONTAINS
# M means another writer landed on top of our publish between the push and this read, and reporting
# that as a clean integration would hide it.
[ "$after" = "$M" ] \
  || die 4 "base moved past M — manual check (base $after, tested M $M); the PR was not closed"
intent_write published "${NOTE:-}"

POLL="${TEAM_INTEGRATE_POLL_SECS:-3}"; WAIT="${TEAM_INTEGRATE_MERGED_SECS:-$MWS}"
waited=0
status=unknown
while :; do
  status="$( team_ie_pr "$CLONE" state "$PR" | jq -r '.status // "unknown"' )" \
    || status=unknown
  [ "$status" != completed ] || break
  [ "$waited" -lt "$WAIT" ] && [ "$POLL" -gt 0 ] || break
  sleep "$POLL"; waited=$((waited + POLL))
done

if [ "$status" = completed ]; then
  # The poll takes time, and a writer can land on the base inside it. `done` is only written for a
  # base that is still exactly M — otherwise this is a partial result like any other.
  final="$(ls_rem "refs/heads/$B")" \
    || die 4 "PR #$PR is MERGED but origin $B is unreadable — verify by hand"
  [ "$final" = "$M" ] \
    || die 4 "base moved past M while the PR was closing — manual check (base $final, tested M $M)"
  intent_write done "${NOTE:-}"
  echo "integrated: PR #$PR into $B T=$T S=$S M=$M"
  delete_source
  finalize_lead
  batch_due
  exit 0
fi
# The code is published either way; what is left is a PR that the host did not close. The usual
# cause is a source branch that moved after the validation (Amendment 2): its head is no longer
# reachable from the base, so the PR stays open with the tested merge already in.
src_now="$(ls_rem "refs/heads/$BRANCH")" || src_now=""
if [ -n "$src_now" ] && [ "$src_now" != "$S" ]; then
  die 4 "source advanced after validation — PR left open; tested M is on $B (head $src_now, validated $S)"
fi
die 4 "M is on $B but PR #$PR is not MERGED — check it by hand"
