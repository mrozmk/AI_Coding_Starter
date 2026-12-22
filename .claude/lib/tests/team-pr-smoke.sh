#!/usr/bin/env bash
# Offline smoke for the PR layer: the github adapter behind team-pr.sh (coords, the lifecycle/
# readiness split, identity and forks, the merge-ref parent invariant, state-dependent `create`
# idempotence), the adapter contract suite run against every adapter (F), and the dispatcher (G).
# `gh` is a stub on PATH and the origin is a local bare repo, so nothing reaches the network;
# `refs/pull/<n>/merge` is built by the fixture exactly the way GitHub builds it.
# Bash 3.2 compatible (macOS /bin/bash) — run it with /bin/bash, like the harness does.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/team-smoke-lib.sh"
smoke_init

export SMOKE_ORIGIN=github
GH_DIR="$WORK/gh"
GH_LOG="$WORK/gh.log"
export GH_DIR GH_LOG
mkdir -p "$GH_DIR"
: > "$GH_LOG"
smoke_gh_stub
chmod +x "$WORK/bin/gh"

PR="bash .claude/lib/team-pr.sh"
P="$MAIN/.claude/project-profile.json"
TRUNK=develop
GH_PROFILE='.teams.pr_provider = "github" | .teams.tracker = "none"
  | .teams.github = {repo: "acme/widgets"}
  | .teams.required_tools = ["git", "jq", "gh"]'
setprofile() { smoke_profile "${1:-$GH_PROFILE}" > "$P"; }
setprofile

creates() { grep -c -- 'pr create' "$GH_LOG" | tr -d ' '; }
bare() { git --git-dir="$WORK/origin.git" "$@"; }
pr_file() {  # pr_file <n> <head> <base> <isDraft> [owner] [closed] [headRefOid]
  jq -n --argjson n "$1" --arg h "$2" --arg b "$3" --argjson d "$4" \
    --arg o "${5:-acme}" --argjson c "${6:-false}" --arg oid "${7:-}" \
    '{number: $n, isDraft: $d, headRefName: $h, baseRefName: $b,
      headRepositoryOwner: {login: $o}, headRepository: {name: "widgets"},
      mergeable: "MERGEABLE", body: "the body\n", closed: $c, headRefOid: $oid}' \
    > "$GH_DIR/pr-$1.json"
}
body_file() { printf '%s\n' "${2:-a pr body}" > "$1"; }
BF="$WORK/body.md"; body_file "$BF"

# ================================================================================================
# (A1) coords — the origin must be a github.com URL AND the profile's repo
# ================================================================================================
run "$MAIN" $PR coords
expect 0 "acme/widgets" "coords reads owner/repo from the origin URL"

SMOKE_ORIGIN=ado
run "$MAIN" $PR coords
expect 2 "origin is not a github.com repo" "an ADO origin is refused, not guessed"
SMOKE_ORIGIN=github

setprofile "${GH_PROFILE//acme\/widgets/acme\/other}"
run "$MAIN" $PR coords
expect 2 "is not teams.github.repo acme/other" "an origin that is not the profile's repo is refused"
setprofile

# ================================================================================================
# (A2) state — lifecycle only; a merged or closed PR with no branch still answers (Amendment 5)
# ================================================================================================
smoke_gh_commit "feature/L1-x" l1
pr_file 8 "feature/L1-x" "$TRUNK" true
run "$MAIN" $PR state 8
expect 0 '"status":"active"' "state of an open PR is active"
has '"draft":true' "$WORK/out" || fail "state lost the draft flag"
has '"source_ref":"refs/heads/feature/L1-x"' "$WORK/out" || fail "state lost the source ref"
has '"target_ref":"refs/heads/develop"' "$WORK/out" || fail "state lost the target ref"
has "\"source_sha\":\"$(bare rev-parse refs/heads/feature/L1-x)\"" "$WORK/out" \
  || fail "state lost the head sha"

# Merged on its own base line, then the head branch is deleted — the sha survives in the PR record.
bare branch rel-merged "$TRUNK"
smoke_gh_commit "feature/L2-done" l2
MERGED_OID="$(bare rev-parse refs/heads/feature/L2-done)"
smoke_gh_land "feature/L2-done" rel-merged
bare update-ref -d "refs/heads/feature/L2-done"
pr_file 9 "feature/L2-done" rel-merged false acme false "$MERGED_OID"
run "$MAIN" $PR state 9
expect 0 '"status":"completed"' "a merged PR whose head branch is gone still reads as completed"

pr_file 10 "feature/L9-gone" "$TRUNK" false acme true
run "$MAIN" $PR state 10
expect 0 '"status":"abandoned"' "a closed PR with no branch and no merge ref reads as abandoned"

run "$MAIN" $PR state 404
expect 4 "gh pr view #404 failed" "an unreadable PR is recoverable, not a refusal"
run "$MAIN" $PR state abc
expect 2 "must be a number" "a non-numeric PR id is a usage error"

# ================================================================================================
# (A3) identity — active, our repo, both refs exact; a fork is its own refusal
# ================================================================================================
run "$MAIN" $PR identity 8 "feature/L1-x" "$TRUNK"
expect 0 "" "identity accepts the matching active PR"
run "$MAIN" $PR identity 8 "feature/L1-x" rel-merged
expect 3 "PR #8 identity mismatch" "a different base is a refusal"
run "$MAIN" $PR identity 8 "feature/other" "$TRUNK"
expect 3 "PR #8 identity mismatch" "a different source is a refusal"

pr_file 12 "feature/L1-x" "$TRUNK" false evil
run "$MAIN" $PR identity 12 "feature/L1-x" "$TRUNK"
expect 3 "PR #12 is from a fork (evil/widgets)" "a fork is refused before the refs are compared"

# ================================================================================================
# (A4) readiness — `ok` only when the merge ref's parents are the tip we checked and the PR head
# ================================================================================================
run "$MAIN" $PR readiness 8
expect 4 '"merge":"pending"' "no merge ref yet is pending, not a refusal"
has '"reason":"recomputing"' "$WORK/out" || fail "a missing merge ref is not reason=recomputing"

smoke_gh_pull 8 "feature/L1-x" "$TRUNK"
run "$MAIN" $PR readiness 8
expect 0 '"merge":"ok"' "a merge ref with the right parents is ready"
has '"parents_ok":true' "$WORK/out" || fail "readiness ok without parents_ok"
has "\"merge_sha\":\"$(bare rev-parse refs/pull/8/merge)\"" "$WORK/out" \
  || fail "readiness reported another merge sha"
# The integrator's contract: the tested commit sits under a ref WE own, not FETCH_HEAD.
[ "$(git -C "$MAIN" rev-parse refs/team-pr/8/merge)" = "$(bare rev-parse refs/pull/8/merge)" ] \
  || fail "readiness ok but the merge commit is not under refs/team-pr/8/merge"

# FETCH_HEAD is global: a concurrent fetch rewriting it must not move the verdict either way.
printf '%s\t\t\n' "$(bare rev-parse refs/heads/develop)" > "$MAIN/.git/FETCH_HEAD"
run "$MAIN" $PR readiness 8
expect 0 '"merge":"ok"' "a swapped FETCH_HEAD does not change the verdict"
has '"parents_ok":true' "$WORK/out" || fail "a swapped FETCH_HEAD broke parents_ok"

# An octopus merge M(T,S,X): parent 1 and parent 2 are right, parent 3 never saw a gate.
smoke_gh_commit "feature/LX-extra" lx
smoke_gh_pull_octopus 8 "feature/L1-x" "$TRUNK" "feature/LX-extra"
# Assert the FIXTURE really built three parents: `git merge A B` quietly degrades to a two-parent
# merge (or a fast-forward) whenever it can, and then this case would prove nothing.
[ "$(bare rev-list --parents -n 1 refs/pull/8/merge | awk '{print NF - 1}')" = 3 ] \
  || fail "the octopus fixture built $(bare rev-list --parents -n 1 refs/pull/8/merge \
    | awk '{print NF - 1}') parents, not 3"
run "$MAIN" $PR readiness 8
expect 4 '"merge":"pending"' "an octopus merge ref is never ok, however right its first parents"
has '"parents_ok":false' "$WORK/out" || fail "an octopus merge ref claimed parents_ok"
has '"reason":"parents"' "$WORK/out" || fail "an octopus merge ref is not reason=parents"
smoke_gh_pull 8 "feature/L1-x" "$TRUNK"
run "$MAIN" $PR readiness 8
expect 0 '"merge":"ok"' "a two-parent merge ref is ready again after the octopus"

export STUB_GH_MERGEABLE=UNKNOWN
run "$MAIN" $PR readiness 8
expect 4 '"merge":"pending"' "mergeable=UNKNOWN is pending — GitHub is still recomputing"
STUB_GH_MERGEABLE=CONFLICTING
run "$MAIN" $PR readiness 8
expect 3 '"merge":"conflict"' "a conflicting PR is a refusal with the state printed"
unset STUB_GH_MERGEABLE

# The merge ref was built against an older tip: parent 1 no longer is the base.
smoke_gh_pull_stale 8 "feature/L1-x" "$TRUNK"
run "$MAIN" $PR readiness 8
expect 4 '"merge":"pending"' "a stale merge ref (parent 1 != base) is pending"
has '"parents_ok":false' "$WORK/out" || fail "a stale merge ref claimed parents_ok"
has '"reason":"stale-base"' "$WORK/out" || fail "a stale merge ref is not reason=stale-base"
has "\"merge_base_sha\":\"$(bare rev-list --parents -n 1 refs/pull/8/merge | awk '{print $2}')\"" "$WORK/out" \
  || fail "a stale merge ref did not name the base it was built on"

# The second generation of the same ref: GitHub recomputes, the fixture force-pushes it.
smoke_gh_pull 8 "feature/L1-x" "$TRUNK"
run "$MAIN" $PR readiness 8
expect 0 '"merge":"ok"' "a recomputed merge ref is ready again"

# The head moved after the ref was built: parent 2 no longer is the PR head.
smoke_gh_commit "feature/L1-x" l1b
run "$MAIN" $PR readiness 8
expect 4 '"merge":"pending"' "a merge ref whose parent 2 is not the head is pending"
has '"parents_ok":false' "$WORK/out" || fail "a moved head claimed parents_ok"

run "$MAIN" $PR readiness 12
expect 3 "is from a fork" "readiness refuses a fork before it touches any ref"
run "$MAIN" $PR readiness 10
expect 3 "identity mismatch" "readiness refuses a closed PR"

# ================================================================================================
# (A5) create — state-dependent idempotence (Amendment 7); a fork's PR on the same branch is not ours
# ================================================================================================
smoke_gh_commit "feature/L3-new" l3
run "$MAIN" $PR create --draft --head "feature/L3-new" --base "$TRUNK" --title T --body-file "$BF"
expect 0 "pr=41" "create --draft opens the first PR"
[ "$(creates)" = 1 ] || fail "create called gh pr create $(creates) times"

run "$MAIN" $PR create --draft --head "feature/L3-new" --base "$TRUNK" --title T --body-file "$BF"
expect 0 "pr=41" "create --draft on an existing draft returns it"
[ "$(creates)" = 1 ] || fail "the idempotent create opened a second PR"

run "$MAIN" $PR create --ready --head "feature/L3-new" --base "$TRUNK" --title T --body-file "$BF"
expect 0 "pr=41" "create --ready publishes the existing draft and returns it"
grep -q 'pr ready 41' "$GH_LOG" || fail "create --ready did not publish the draft"
[ "$(jq -r .isDraft "$GH_DIR/pr-41.json")" = false ] || fail "PR 41 is still a draft"

run "$MAIN" $PR create --draft --head "feature/L3-new" --base "$TRUNK" --title T --body-file "$BF"
expect 3 "PR #41 is already published — not reverting" "create --draft never un-publishes a PR"

run "$MAIN" $PR create --ready --head "feature/L3-new" --base "$TRUNK" --title T --body-file "$BF"
expect 0 "pr=41" "create --ready on a published PR returns it"
[ "$(creates)" = 1 ] || fail "create opened a PR for an already published pair"

# Two of OUR open PRs for the same pair: refuse, never pick one.
pr_file 42 "feature/L3-new" "$TRUNK" true
C0="$(creates)"
run "$MAIN" $PR create --draft --head "feature/L3-new" --base "$TRUNK" --title T --body-file "$BF"
expect 3 "ambiguous: 41,42 open for feature/L3-new → develop" "two open PRs are ambiguous"
[ "$(creates)" = "$C0" ] || fail "an ambiguous create still called gh pr create"
rm -f "$GH_DIR/pr-42.json"

# The uncertain write: the PR really is created, the client gets an error. The retry must find it.
smoke_gh_commit "feature/L5-flaky" l5
export STUB_GH_CREATE_FAIL_AFTER=1
run "$MAIN" $PR create --draft --head "feature/L5-flaky" \
  --base "$TRUNK" --title T --body-file "$BF"
unset STUB_GH_CREATE_FAIL_AFTER
expect 0 "pr=" "a create whose answer was lost still reports the PR it made"
FL="$(sed -n 's/^pr=//p' "$WORK/out")"
[ -f "$GH_DIR/pr-$FL.json" ] || fail "the flaky create reported a PR with no record"
[ "$(for f in "$GH_DIR"/pr-*.json; do jq -r .headRefName "$f"; done | grep -c 'feature/L5-flaky')" = 1 ] \
  || fail "the flaky create left two PRs for feature/L5-flaky"

# The create raced: the answer was lost AND the PR that landed is in the opposite state to the
# one asked for. The rules of Amendment 7 must apply to that result too, not just to a pre-existing
# PR — otherwise `create` hands back a published PR to a `--draft` caller.
smoke_gh_commit "feature/L7-race" l7
export STUB_GH_CREATE_RACE=ready
run "$MAIN" $PR create --draft --head "feature/L7-race" --base "$TRUNK" --title T --body-file "$BF"
unset STUB_GH_CREATE_RACE
expect 3 "is already published — not reverting" \
  "a raced create that landed published is refused, not returned as a draft"

smoke_gh_commit "feature/L8-race" l8
export STUB_GH_CREATE_RACE=draft
run "$MAIN" $PR create --ready --head "feature/L8-race" --base "$TRUNK" --title T --body-file "$BF"
unset STUB_GH_CREATE_RACE
expect 0 "pr=" "a raced create that landed as a draft is published, not returned as a draft"
RC8="$(sed -n 's/^pr=//p' "$WORK/out")"
[ "$(jq -r .isDraft "$GH_DIR/pr-$RC8.json")" = false ] \
  || fail "the raced --ready create left the PR a draft"
grep -q "pr ready $RC8" "$GH_LOG" || fail "the raced --ready create never published"

# A fork's open PR on an identically named branch must be invisible to create/publish.
smoke_gh_commit "feature/L4-x" l4
pr_file 20 "feature/L4-x" "$TRUNK" true evil
run "$MAIN" $PR create --draft --head "feature/L4-x" --base "$TRUNK" --title T --body-file "$BF"
expect 0 "pr=" "create ignores a fork's PR on the same branch name and opens ours"
MINE="$(sed -n 's/^pr=//p' "$WORK/out")"
[ "$MINE" != 20 ] || fail "create adopted the fork's PR"
[ "$(jq -r .headRepositoryOwner.login "$GH_DIR/pr-$MINE.json")" = acme ] || fail "ours is not ours"
run "$MAIN" $PR create --ready --head "feature/L4-x" --base "$TRUNK" --title T --body-file "$BF"
expect 0 "pr=$MINE" "create --ready publishes ours, not the fork's"
[ "$(jq -r .isDraft "$GH_DIR/pr-20.json")" = true ] || fail "the fork's PR was published"

# ================================================================================================
# (A6) publish / body round-trip, and the ADO refusal
# ================================================================================================
smoke_gh_commit "feature/L6-pub" l6
run "$MAIN" $PR create --draft --head "feature/L6-pub" --base "$TRUNK" --title T --body-file "$BF"
expect 0 "pr=" "a draft to publish by hand"
PUB="$(sed -n 's/^pr=//p' "$WORK/out")"
run "$MAIN" $PR publish "$PUB"
expect 0 "pr=$PUB" "publish readies a draft"
[ "$(jq -r .isDraft "$GH_DIR/pr-$PUB.json")" = false ] || fail "publish left the PR a draft"
run "$MAIN" $PR publish "$PUB"
expect 0 "pr=$PUB" "publish is idempotent — gh pr ready fails on a published PR"

printf 'new body line\nsecond\n' > "$WORK/nb.md"
run "$MAIN" $PR body-set "$PUB" "$WORK/nb.md"
expect 0 "" "body-set writes the file"
run "$MAIN" $PR body-get "$PUB"
expect 0 "new body line" "body-get reads back what body-set wrote"
has "second" "$WORK/out" || fail "body-get lost a line"

# nrun <dir> <cmd…> → RC, $WORK/stdout and $WORK/stderr apart ($WORK/out holds both for `fail`):
# `run` merges the streams, so it cannot show which one carries the not-offered marker.
nrun() {
  local d="$1"; shift
  set +e; (cd "$d" && "$@") > "$WORK/stdout" 2> "$WORK/stderr"; RC=$?; set -e
  cat "$WORK/stdout" "$WORK/stderr" > "$WORK/out"
}
# nexpect <marker line> <label> — exit 5, nothing on stdout, the marker as stderr's last line.
nexpect() {
  [ "$RC" = 5 ] || fail "$2: exit $RC, expected 5"
  [ ! -s "$WORK/stdout" ] || fail "$2: stdout is not empty"
  [ "$(tail -n 1 "$WORK/stderr")" = "$1" ] || fail "$2: the last stderr line is not '$1'"
}
# refs_skips <key> <skip line> <label> — the claim's `refs` exits 0 with the skip line on stdout only.
refs_skips() {
  nrun "$MAIN" bash .claude/lib/team-claim.sh refs "$1"
  expect 0 "$2" "$3"
  grep -qxF "$2" "$WORK/stdout" || fail "$3: the skip line is not on stdout"
  ! grep -qF "$2" "$WORK/stderr" || fail "$3: the skip line is on stderr"
}
# A recording git first on PATH: the git stub does not log `remote get-url`.
GSHIM="$WORK/gitshim"; mkdir -p "$GSHIM"
printf '#!/usr/bin/env bash\ncase " $* " in *" remote get-url origin "*) echo "$*" >> "%s" ;; esac\nexec "%s" "$@"\n' \
  "$WORK/git-origin.log" "$WORK/bin/git" > "$GSHIM/git"
chmod +x "$GSHIM/git"

setprofile '.teams.pr_provider = "azure-devops"'
# The ADO adapter does not offer what it does not implement — before any origin read or az call
# (origin is GitHub here)…
# The az stub logs to $STUB_LOG, which exists only after a first stub call: a missing log is 0 calls.
azcalls() { cat "$STUB_LOG" 2>/dev/null | grep -c '^az ' || true; }
AZ0="$(azcalls)"
rm -f "$WORK/git-origin.log"
for op in coords "readiness 8" "body-get 8" "body-set 8 $WORK/nb.md" "prs 7" "files 8" "merged --base main --since 2026-11-01"; do
  M="error: not offered — azure-devops does not offer ${op%% *} (the team-lib.sh helpers cover Azure DevOps)"
  nrun "$MAIN" env PATH="$GSHIM:$PATH" $PR $op
  nexpect "$M" "team-pr.sh: ADO does not offer ${op%% *}"
done
[ "$(azcalls)" = "$AZ0" ] || fail "an unoffered ADO verb called az"
[ ! -s "$WORK/git-origin.log" ] || fail "an unoffered ADO verb read the origin"
run "$MAIN" env PATH="$GSHIM:$PATH" $PR state 8
[ -s "$WORK/git-origin.log" ] || fail "the origin recorder did not see the state read"
echo "PASS team-pr.sh: ADO does not offer its seven unimplemented verbs"
run "$MAIN" $PR frobnicate
expect 2 "azure-devops uses the team-lib.sh helpers (team-pr.sh is github-only)" "team-pr.sh: an unknown ADO verb stays a usage refusal"
echo "PASS team-pr.sh: an unknown ADO verb stays a usage refusal"
run "$MAIN" $PR
expect 2 "azure-devops uses the team-lib.sh helpers (team-pr.sh is github-only)" "team-pr.sh: ADO with no verb stays a usage refusal"
echo "PASS team-pr.sh: ADO with no verb stays a usage refusal"
# The claim's open-PR check skips on ADO with the adapter's reason, and calls no az.
setprofile '.teams.pr_provider = "azure-devops" | .teams.tracker = "jira"'
AZ0="$(azcalls)"
L="claim refs: Azure DevOps skips the PR check without an az call"
SKIP="pr-check skipped (azure-devops does not offer prs (the team-lib.sh helpers cover Azure DevOps) — the branch check stands alone)"
refs_skips ABC-17 "$SKIP" "$L"
[ "$(azcalls)" = "$AZ0" ] || fail "$L: az was called"
echo "PASS $L"
setprofile '.teams.pr_provider = "azure-devops"'
# …and its gate verbs fail on the coordinates with team_ado_coords' own text.
for op in "state 8" "identity 8 a b"; do
  run "$MAIN" $PR $op
  expect 2 "origin is not an Azure DevOps repo" "the ADO adapter needs an ADO origin: $op"
done
# create/publish on ADO go to team-pr-azure-devops.sh (part 25); here origin is GitHub, so it refuses there.
run "$MAIN" $PR create --draft --head h --base b --title T --body-file "$BF"
expect 2 "cannot resolve the Azure DevOps org/project/repo from origin" "team-pr.sh hands ADO create to the ADO adapter"
run "$MAIN" $PR publish 8
expect 2 "cannot resolve the Azure DevOps org/project/repo from origin" "team-pr.sh hands ADO publish to the ADO adapter"
setprofile


# ================================================================================================
# (B1) prompt render per provider — github leaves no {{key}} and no `az`, ADO keeps its text
# ================================================================================================
KEYS='TEAM|TICKET|BRANCH|LINE|BASE_SHA|RUN|RUN_DIR|ROUND|REWORK|ATTEMPT|MODE|PLAN|SPEC|PR|ORG_URL|QA_REPORT|BUILD_CHECK|TEST_GATE'
PROMPTS="planner planner-quick cli coder qa wrapup"
b1_render() {  # b1_render <provider> <host kind> <host> <gates> <prompt> <out>
  ( set -e
    . "$MAIN/.claude/lib/team-tracker-render.sh"
    . "$MAIN/.claude/lib/team-pr-render.sh"
    t="$(team_tracker_render none "$MAIN/.claude/team/tracker" \
      "$(cat "$MAIN/.claude/team/prompts/$5.md")")"
    team_pr_render "$1" "$MAIN/.claude/team/pr" "$2" "$3" "$4" "$t" ) > "$6"
}
for p in $PROMPTS; do
  b1_render github "GitHub repo" "https://github.com/acme/widgets" manual-mql5 "$p" "$WORK/b1-$p" \
    || fail "github render of $p failed"
  sed -E "s/\{\{($KEYS)\}\}/x/g" "$WORK/b1-$p" > "$WORK/b1x-$p"
  ! grep -q '{{' "$WORK/b1x-$p" \
    || { grep -o '{{[A-Z_]*}}' "$WORK/b1x-$p" | sort -u | sed 's/^/  | /'
         fail "github render of $p left unrendered keys"; }
  ! grep -q 'az ' "$WORK/b1x-$p" || fail "github render of $p still calls az"
  ! grep -q 'Azure DevOps org' "$WORK/b1x-$p" || fail "github render of $p still names the ADO org"
done
has 'GitHub repo `https://github.com/acme/widgets`' "$WORK/b1-coder" \
  || fail "the github coder prompt lost the PR host"
has 'team-pr.sh create --draft' "$WORK/b1-coder" || fail "the github coder prompt lost create --draft"
has 'team-pr.sh create --ready' "$WORK/b1-cli" || fail "the github cli prompt lost create --ready"
# The blocks tell the role NOT to run it; what must be gone is the step that ran it (Amendment 6).
! grep -q 'Run `/pr-create`' "$WORK/b1-cli" || fail "the github cli prompt still runs /pr-create"
! grep -q 'Run `/pr-create`' "$WORK/b1-coder" || fail "the github coder prompt still runs /pr-create"
has 'Do not run /pr-create' "$WORK/b1-coder" || fail "the github coder block lost its /pr-create ban"
has 'team-pr.sh publish' "$WORK/b1-qa" || fail "the github qa prompt lost publish"
has 'team-pr.sh body-set' "$WORK/b1-qa" || fail "the github qa prompt lost body-set"
has 'team-pr.sh body-get' "$WORK/b1-wrapup" || fail "the github wrapup prompt lost body-get"
has 'gates=manual-mql5: the MT5 compile and backtest are done by the Operator' "$WORK/b1-qa" \
  || fail "gates=manual-mql5 did not add the gate note"
# gates=auto renders that line exactly as it is today — the note is the only difference.
b1_render github "GitHub repo" "https://github.com/acme/widgets" auto qa "$WORK/b1-qa-auto" \
  || fail "github render of qa with gates=auto failed"
! grep -q 'manual-mql5' "$WORK/b1-qa-auto" || fail "gates=auto still carries the gate note"
[ "$(grep -c . "$WORK/b1-qa")" = "$(grep -c . "$WORK/b1-qa-auto")" ] \
  || fail "the gate note changed the qa prompt's line count"
# The ADO blocks keep the az commands (byte identity itself is proven by $S/i5/render-diff.sh).
b1_render azure-devops "Azure DevOps org" "https://dev.azure.com/o" auto qa "$WORK/b1-qa-ado" \
  || fail "ADO render of qa failed"
has 'az repos pr update --org {{ORG_URL}} --id {{PR}} --draft false' "$WORK/b1-qa-ado" \
  || fail "the ADO qa prompt lost its publish command"
b1_render azure-devops "Azure DevOps org" "https://dev.azure.com/o" auto coder "$WORK/b1-coder-ado" \
  || fail "ADO render of coder failed"
has 'team-pr.sh create --draft --head {{BRANCH}}' "$WORK/b1-coder-ado" \
  || fail "the ADO coder prompt does not create its draft with team-pr.sh"
# No rendered team prompt sends a role to /pr-create (the team PR path is the blocks); only the bans
# may name it.
for prov in github azure-devops; do
  for p in $PROMPTS; do
    b1_render "$prov" "host" "https://example.invalid" auto "$p" "$WORK/b1n-$prov-$p" \
      || fail "$prov render of $p failed"
    ! grep '/pr-create' "$WORK/b1n-$prov-$p" | grep -v 'Do not run /pr-create' \
      | grep -vq 'do not run `/pr-create`' || fail "the $prov $p prompt names /pr-create outside a ban"
  done
done
# A missing block file is a hard failure, never a prompt shipped with a live placeholder.
run "$MAIN" /bin/bash -c '. .claude/lib/team-pr-render.sh
  team_pr_render github "$PWD/nowhere" k h auto "x {{PR_CREATE}} y"'
expect 1 "no PR block" "a present placeholder with no block file fails loudly"

# ================================================================================================
# (B2) the base must carry the PR layer: team-new.sh preflight for pr_provider=github
# ================================================================================================
# The guard reads the COMMITTED profile of the base, so each case needs its own published base.
GH_NONE='.teams.pr_provider = "github" | .teams.tracker = "none"
  | .teams.github = {repo: "acme/widgets"}
  | .teams.required_tools = ["git", "jq", "gh"]'
publish_base() {  # publish_base <branch> <profile jq filter>
  git -C "$SEED" switch --quiet -C "$1" develop
  smoke_profile "$2" > "$SEED/.claude/project-profile.json"
  git -C "$SEED" add .claude/project-profile.json
  git -C "$SEED" commit --quiet -m "base profile $1"
  git -C "$SEED" push --quiet --force origin "$1"
}
publish_base base-pr "$GH_NONE"
publish_base base-prado '.teams.pr_provider = "azure-devops" | .teams.tracker = "none"'
publish_base base-proth "$GH_NONE | .teams.github.repo = \"acme/elsewhere\""
publish_base base-nopr "$GH_NONE"
git -C "$SEED" rm --quiet .claude/lib/team-pr.sh
git -C "$SEED" commit --quiet -m "no pr layer"
git -C "$SEED" push --quiet --force origin base-nopr
git -C "$SEED" switch --quiet develop

no_clone() { [ ! -e "$WORK/main-$1" ] || fail "$2: a refused start left a clone behind"; }
setprofile "$GH_NONE"
chmod 600 "$MAIN/.env"
mkdir -p "$WORK/tkt"
jq -n '{key: "L1", title: "local work", url: "", labels: []}' > "$WORK/tkt/ticket.json"
printf '# L1\nlocal work\n' > "$WORK/tkt/ticket.md"
TKT="--ticket-file $WORK/tkt/ticket.json"

run "$MAIN" $NEW beta L1 feature/L1-pr origin/base-nopr brainstorm $TKT
expect 1 "cannot run pr_provider=github" "a base without team-pr.sh is refused"
no_clone beta "base without the PR layer"
run "$MAIN" $NEW beta L1 feature/L1-pr origin/base-prado brainstorm $TKT
expect 1 "cannot run pr_provider=github" "a base whose profile says azure-devops is refused"
no_clone beta "base profile pr_provider=azure-devops"
run "$MAIN" $NEW beta L1 feature/L1-pr origin/base-proth brainstorm $TKT
expect 1 "cannot run pr_provider=github" "a base pointing at another repo is refused"
no_clone beta "base github repo differs"

export STUB_GH_AUTH=1
run "$MAIN" $NEW beta L1 feature/L1-pr origin/base-pr brainstorm $TKT
unset STUB_GH_AUTH
expect 1 "gh is not logged in" "a logged-out gh is refused before any clone"
no_clone beta "gh not logged in"

run "$MAIN" $NEW alfa L1 feature/L1-pr origin/base-pr brainstorm $TKT
expect 0 "branch:" "a base carrying the PR layer and the matching profile starts"
CLONE="$WORK/main-alfa"; TD="$CLONE/.agents/team"
[ -f "$CLONE/.claude/lib/team-pr.sh" ] || fail "the clone has no PR adapter"
[ -f "$CLONE/.claude/team/pr/github-create.md" ] || fail "the clone has no PR blocks"

# ================================================================================================
# (B3) record validation through the runner — check_gh instead of check_ado
# ================================================================================================
BR=feature/L1-pr
LINE0=base-pr
RUN_ID=alfa-20261018-000001; echo "$RUN_ID" > "$TD/run"
RD="$TD/runs/$RUN_ID"; mkdir -p "$RD"
rm -f "$TD/session.json"; rm -rf "$TD/lock" "$TD/acked"
mkdir -p "$CLONE/.agents/plans/active"
printf '# plan\n' > "$CLONE/.agents/plans/active/p.md"
git -C "$CLONE" add .agents/plans/active/p.md
git -C "$CLONE" commit --quiet -m "plan"
PREV="$(git -C "$CLONE" rev-parse HEAD)"
mkdir -p "$CLONE/.agents/plans/done"
git -C "$CLONE" mv .agents/plans/active/p.md .agents/plans/done/p.md
git -C "$CLONE" commit --quiet -m "execute"
REV="$(git -C "$CLONE" rev-parse HEAD)"
git -C "$CLONE" push --quiet origin "$BR"

# The planner record the coder's artifact is compared against.
jq -n --arg run "$RUN_ID" --arg rev "$PREV" \
  '{team: "alfa", ticket: "L1", run: $run, role: "planner", attempt: 1, seq: 1, branch: "x",
    input_rev: "", output_rev: $rev, verdict: "done",
    artifacts: [".agents/specs/s.md", ".agents/plans/active/p.md"], evidence: [], notes: "",
    message: "", written_at: "2026-10-18T00:00:00Z"}' > "$RD/planner-1-1.json"
touch "$RD/planner-1-1.json.accepted"

mkpr() {  # mkpr <n> <isDraft> [head] [base]
  pr_file "$1" "${3:-$BR}" "${4:-$LINE0}" "$2"
}
mkrecord() {  # mkrecord <role> <pr> → the record path
  session "$1" 1 "$PREV"
  (cd "$CLONE" && $REC --verdict done --pr "$2" \
    --artifacts .agents/plans/done/p.md) | tail -n 1
}
mkpr 70 true
R="$(mkrecord coder 70)"
run "$MAIN" $TR alfa check "$R"
expect 0 "valid:" "a coder record with a draft github PR validates"

# Published while the coder still owes a draft: a refusal, not a pass.
mkpr 70 false
run "$MAIN" $TR alfa check "$R"
expect 4 "PR #70 isDraft is not true" "a published PR fails the coder's draft check"

# The identity refusal must survive the later checks (the `|| return 1` chain).
mkpr 70 true "feature/L9-other" "$LINE0"
run "$MAIN" $TR alfa check "$R"
expect 4 "PR identity mismatch (#70)" "a PR on another head is refused"
mkpr 70 true "$BR" develop
run "$MAIN" $TR alfa check "$R"
expect 4 "PR identity mismatch (#70)" "a PR against another base is refused"

# The judged read fails after a good wait read: still the identity text, as the old identity call.
mkpr 70 true
rm -f "$GH_DIR/on-view"
STUB_GH_ON_VIEW="mv '$GH_DIR/pr-70.json' '$GH_DIR/pr-70.hold'" run "$MAIN" $TR alfa check "$R"
expect 4 "PR identity mismatch (#70)" "validate: a failed final read keeps the identity text"
! has "team-pr.sh state 70 failed" "$WORK/out" \
  || fail "validate: a failed final read keeps the identity text (read-failure text)"
mv "$GH_DIR/pr-70.hold" "$GH_DIR/pr-70.json"; rm -f "$GH_DIR/on-view"

# cli: the PR must be published, so a draft is a refusal.
rm -f "$RD"/coder-1-1.json* "$RD"/planner-1-1.json*
setmode() { jq --arg m "$1" '.mode = $m' "$TD/team.json" > "$WORK/tj"; mv "$WORK/tj" "$TD/team.json"; }
setmode cli
mkpr 70 true
R="$(mkrecord cli 70)"
run "$MAIN" $TR alfa check "$R"
expect 4 "PR #70 isDraft is not false" "a draft PR fails the cli's published check"
mkpr 70 false
run "$MAIN" $TR alfa check "$R"
expect 0 "valid:" "a cli record with a published github PR validates"
rm -f "$RD"/cli-1-1.json* "$TD/session.json"

# ================================================================================================
# (B4) team-next.sh reads the previous PR through the adapter
# ================================================================================================
jq -n --arg run "$RUN_ID" --arg rev "$REV" \
  '{team: "alfa", ticket: "L1", run: $run, role: "cli", attempt: 1, seq: 1, branch: "x",
    input_rev: "", output_rev: $rev, verdict: "done", pr_id: 70, artifacts: [], evidence: [],
    notes: "", message: "", written_at: "2026-10-18T00:00:00Z"}' > "$RD/cli-1-1.json"
touch "$RD/cli-1-1.json.accepted"
NEXT="bash .claude/lib/team-next.sh"
run "$MAIN" $NEXT alfa L2 feature/L2-next origin/base-pr brainstorm $TKT
expect 1 "previous PR #70 of L1 is active" "an open github PR blocks the next ticket"

# Merged: the head is an ancestor of the base, which is exactly what the fixture reports.
smoke_gh_land "$BR" "$LINE0"
mkdir -p "$WORK/tkt2"
jq -n '{key: "L2", title: "next work", url: "", labels: []}' > "$WORK/tkt2/ticket.json"
printf '# L2\nnext work\n' > "$WORK/tkt2/ticket.md"
run "$MAIN" $NEXT alfa L2 feature/L2-next origin/base-pr brainstorm --ticket-file "$WORK/tkt2/ticket.json"
expect 0 "branch:" "a merged github PR releases the next-ticket guard"

# ================================================================================================
# (C) integration — team-merge-check.sh (github branch) and team-integrate.sh
#
# The target branch of the whole part is $TRUNK (the fixture profile's trunk), so "main" in the
# plan means $TRUNK here. Every team is cut from the CURRENT trunk and carries one accepted `cli`
# record, a published PR and a merge ref built the way GitHub builds it.
# ================================================================================================
MC="bash .claude/lib/team-merge-check.sh"
IT="bash .claude/lib/team-integrate.sh"
LOCK="$MAIN/.claude/lib/team-integrate-lock.sh"
GIT_LOG="$WORK/git.log"; : > "$GIT_LOG"; export GIT_LOG
# One state read per integration, no sleeping: the stub answers from the refs immediately.
export TEAM_INTEGRATE_POLL_SECS=0 TEAM_INTEGRATE_MERGED_SECS=0
export STUB_GIT_MAIN="$MAIN"
mv "$WORK/bin/git" "$WORK/bin/git-smoke"
cat > "$WORK/bin/git" <<'WRAP'
#!/usr/bin/env bash
# Part C: the integrator compares every push URL of a clone's origin with the main checkout's;
# fetches are logged so a case can assert that no host merge ref was fetched.
# STUB_GIT_PUSH_URLS answers for every repository but the main checkout (STUB_GIT_MAIN);
# STUB_GIT_PUSH_URLS_ALL for every repository (a pushInsteadOf of the global config).
a=("$@"); d=; [ "${1:-}" != -C ] || { d="$2"; shift 2; }
[ "${1:-}" != fetch ] || [ -z "${FETCH_LOG:-}" ] || echo "git $*" >> "$FETCH_LOG"
if [ "${1:-} ${2:-} ${3:-} ${4:-} ${5:-}" = "remote get-url --push --all origin" ]; then
  main=0
  [ -z "$d" ] || [ "$(cd "$d" 2>/dev/null && pwd -P)" != "$(cd "$STUB_GIT_MAIN" && pwd -P)" ] || main=1
  if [ -n "${STUB_GIT_PUSH_URLS_ALL:-}" ]; then printf '%s\n' "$STUB_GIT_PUSH_URLS_ALL"
  elif [ -n "${STUB_GIT_PUSH_URLS:-}" ] && [ "$main" = 0 ]; then printf '%s\n' "$STUB_GIT_PUSH_URLS"
  else exec "$(dirname "$0")/git-smoke" remote get-url origin; fi
  exit 0
fi
if [ "${1:-} ${2:-} ${3:-} ${4:-}" = "remote get-url --all origin" ]; then
  if [ -n "${STUB_GIT_FETCH_URLS:-}" ]; then printf '%s\n' "$STUB_GIT_FETCH_URLS"
  else exec "$(dirname "$0")/git-smoke" remote get-url origin; fi
  exit 0
fi
exec "$(dirname "$0")/git-smoke" "${a[@]}"
WRAP
chmod +x "$WORK/bin/git"

# `true` as the build check and no test gate: part C is about the integration, not about gates.
C_PROFILE="$GH_PROFILE | .teams.build_check = \"true\" | .teams.test_gate = \"none\""
setprofile "$C_PROFILE"
# The trunk must be a base a github team can be cut from: publish the same profile on it. Through a
# fresh clone, not $SEED — the trunk moved while parts A/B ran, and $SEED is behind it.
rm -rf "$WORK/tpwc"
"$REAL_GIT" clone --quiet "$WORK/origin.git" "$WORK/tpwc"
git -C "$WORK/tpwc" checkout --quiet -B "$TRUNK" "origin/$TRUNK"
smoke_profile "$GH_NONE" > "$WORK/tpwc/.claude/project-profile.json"
git -C "$WORK/tpwc" add .claude/project-profile.json
git -C "$WORK/tpwc" commit --quiet -m "trunk profile: github"
git -C "$WORK/tpwc" push --quiet origin "$TRUNK"

# The protected-branch fixture: GitHub's GH006, as a pre-receive hook in the bare origin.
cat > "$WORK/origin.git/hooks/pre-receive" <<HOOK
#!/bin/sh
[ ! -f "$WORK/protect" ] || {
  echo "remote: error: GH006: Protected branch update failed" >&2
  exit 1
}
# protect-delete: a rule that refuses branch deletion only (new sha = forty zeros).
[ ! -f "$WORK/protect-delete" ] || while read old new ref; do
  [ "\$new" != 0000000000000000000000000000000000000000 ] || {
    echo "remote: error: GH006: branch deletion refused (\$ref)" >&2
    exit 1
  }
done
HOOK
chmod +x "$WORK/origin.git/hooks/pre-receive"

c_record() {  # c_record <rd> <run> <pr> <output rev> [seq]
  jq -n --arg run "$2" --argjson pr "$3" --arg rev "$4" --argjson seq "${5:-1}" \
    '{team: "c", ticket: "K", run: $run, role: "cli", attempt: 1, seq: $seq, branch: "x",
      input_rev: "", output_rev: $rev, verdict: "done", pr_id: $pr, artifacts: [], evidence: [],
      notes: "", message: "", written_at: "2026-10-18T00:00:00Z"}' > "$1/cli-1-${5:-1}.json"
  touch "$1/cli-1-${5:-1}.json.accepted"
}

# mk_ready <team> <pr> [base] → a team whose work is done, pushed, accepted and PR-ready.
# Sets CL TDC RDC RUNC BRC S1x Sx Tx Mx. Two commits: S1x is the "somebody published part of the
# source" fixture, Sx the PR head.
mk_ready() {
  local t="$1" pr="$2" base="${3:-$TRUNK}"
  rm -rf "$WORK/main-$t" "$WORK/tkt-$t"
  mkdir -p "$WORK/tkt-$t"
  jq -n --arg k "L$pr" '{key: $k, title: "c work", url: "", labels: []}' > "$WORK/tkt-$t/ticket.json"
  printf '# L%s\nc work\n' "$pr" > "$WORK/tkt-$t/ticket.md"
  BRC="feature/L$pr-$t"
  run "$MAIN" $NEW "$t" "L$pr" "$BRC" "origin/$base" cli --ticket-file "$WORK/tkt-$t/ticket.json"
  expect 0 "branch:" "fixture: team $t on $base"
  CL="$WORK/main-$t"; TDC="$CL/.agents/team"
  printf 'one\n' > "$CL/w1-$t.txt"
  git -C "$CL" add "w1-$t.txt" && git -C "$CL" commit --quiet -m "w1 $t"
  S1x="$(git -C "$CL" rev-parse HEAD)"
  printf 'two\n' > "$CL/w2-$t.txt"
  git -C "$CL" add "w2-$t.txt" && git -C "$CL" commit --quiet -m "w2 $t"
  Sx="$(git -C "$CL" rev-parse HEAD)"
  git -C "$CL" push --quiet origin "$BRC"
  RUNC="$t-20261018-000001"; echo "$RUNC" > "$TDC/run"
  RDC="$TDC/runs/$RUNC"; mkdir -p "$RDC"
  rm -f "$TDC/session.json"; rm -rf "$TDC/lock"
  c_record "$RDC" "$RUNC" "$pr" "$Sx"
  # The head sha is recorded so a merged PR still reads MERGED once integrate deleted its branch.
  pr_file "$pr" "$BRC" "$base" false acme false "$Sx"
  c_refresh "$pr" "$BRC" "$base"
}

c_refresh() {  # c_refresh <pr> <head> <base> — rebuild the merge ref against the live base
  smoke_gh_pull "$1" "$2" "$3"
  Tx="$(bare rev-parse "refs/heads/$3")"
  Mx="$(bare rev-parse "refs/pull/$1/merge")"
}

c_head_append() {  # c_head_append <pr> <path> <line> — one more commit on the PR head, re-recorded
  mkdir -p "$(dirname "$CL/$2")"
  printf '%s\n' "$3" >> "$CL/$2"
  git -C "$CL" add "$2" && git -C "$CL" commit --quiet -m "append $2"
  Sx="$(git -C "$CL" rev-parse HEAD)"; git -C "$CL" push --quiet origin "$BRC"
  c_record "$RDC" "$RUNC" "$1" "$Sx"
  c_refresh "$1" "$BRC" "$TRUNK"
}

c_head_write() {  # c_head_write <pr> <path> <text> — one PR head commit replacing <path> with <text>
  printf '%s' "$3" > "$CL/$2"
  git -C "$CL" add "$2" && git -C "$CL" commit --quiet -m "rewrite $2"
  Sx="$(git -C "$CL" rev-parse HEAD)"; git -C "$CL" push --quiet origin "$BRC"
  c_record "$RDC" "$RUNC" "$1" "$Sx"
  c_refresh "$1" "$BRC" "$TRUNK"
}

c_trunk_write() {  # c_trunk_write <path> <text> — one trunk commit replacing <path> with <text>
  smoke_gh_wc "write"
  git -C "$SGW" checkout --quiet -B "$TRUNK" "origin/$TRUNK"
  printf '%s' "$2" > "$SGW/$1"
  git -C "$SGW" add "$1" && git -C "$SGW" commit --quiet -m "rewrite $1"
  git -C "$SGW" push --quiet origin "$TRUNK"
  rm -rf "$SGW"
}

c_trunk_mv_append() {  # c_trunk_mv_append <from> <to> <line> — one trunk commit: rename, then append
  smoke_gh_wc "mv"
  git -C "$SGW" checkout --quiet -B "$TRUNK" "origin/$TRUNK"
  mkdir -p "$(dirname "$SGW/$2")"
  git -C "$SGW" mv "$1" "$2"
  printf '%s\n' "$3" >> "$SGW/$2"
  git -C "$SGW" add "$2" && git -C "$SGW" commit --quiet -m "move $1 to $2"
  git -C "$SGW" push --quiet origin "$TRUNK"
  rm -rf "$SGW"
}

OV="bash .claude/lib/team-overlap.sh"
AM="bash .claude/lib/team-automerge-check.sh"
# c_review <team> — record a review of the overlap the merge check would list on the current PR head
# and trunk, for a case whose subject is not the overlap (both sides must touch one file there).
c_review() {
  local s tg d
  git -C "$WORK/main-$1" fetch --quiet origin
  s="$(bare rev-parse "refs/heads/$BRC")"; tg="$(bare rev-parse "refs/heads/$TRUNK")"
  run "$MAIN" $OV check "$1" --source "$s" --target "$tg"
  d="$(sed -n 's/^list: //p' "$WORK/out")"
  [ -n "$d" ] || fail "c_review $1: no overlap list to review"
  run "$MAIN" $OV record "$1" --source "$s" --target "$tg" --list "$d" --by smoke \
    --note "fixture overlap, not this case's subject"
  expect 0 "recorded" "c_review $1"
}

# (C-setup) delta carries the refusal battery; its trunk pushes move the line, so it comes first.
mk_ready delta 44
run "$MAIN" $IT delta
expect 3 "no merge-check for run" "integrate without a merge check is refused"
[ ! -f "$RDC/merge-check.json" ] || fail "a refused integrate wrote a merge-check"

# (C2) conflict — readiness says CONFLICTING, so the check never reaches the gates
export STUB_GH_MERGEABLE=CONFLICTING
run "$MAIN" $MC delta
expect 3 "conflicts with $TRUNK" "a conflicting PR fails the merge check"
grep -Eq '^overlap: (none|not applicable)$' "$WORK/out" || fail "the passing overlap line is missing"
# The auto-merge gate names that refusal, not the overlap line that passed before it (#394).
run "$MAIN" env TEAM_AUTOMERGE_MERGE_CHECK="$MAIN/.claude/lib/team-merge-check.sh" $AM delta
expect 1 "AUTOMERGE: no — merge-check: " "automerge reports the eligibility refusal"
grep '^AUTOMERGE: no' "$WORK/out" | grep -q 'overlap' && fail "automerge named the passing overlap line as the reason"
grep '^AUTOMERGE: no' "$WORK/out" | grep -q 'conflict\|not eligible' || fail "automerge does not name the conflict refusal"
unset STUB_GH_MERGEABLE
[ ! -f "$RDC/merge-check.json" ] || fail "a conflicting PR still got a merge-check verdict"
echo "PASS [overlap line on a refusal]"

# (C3) no merge ref at all, then one built against an older base: the check builds the merge
# commit itself instead of waiting for GitHub to rebuild the ref.
bare update-ref -d "refs/pull/44/merge"
run "$MAIN" $MC delta
expect 4 "merge ref recalculating" "a missing merge ref is recoverable, not a refusal"
c_refresh 44 "$BRC" "$TRUNK"
smoke_gh_commit "$TRUNK" "c3-move"
run "$MAIN" $MC delta
expect 0 "VERDICT: ok" "a merge ref built on an older base is replaced by the local merge"
has "testing the local merge" "$WORK/out" || fail "the stale merge ref was not reported"
LM44="$(git -C "$CL" rev-parse refs/team-pr/44/local-merge)"
[ "$(jq -r .merge_sha "$RDC/merge-check.json")" = "$LM44" ] \
  || fail "the verdict names $(jq -r .merge_sha "$RDC/merge-check.json"), not the local merge $LM44"
[ "$(git -C "$CL" rev-list --parents -n 1 "$LM44")" = "$LM44 $(bare rev-parse "refs/heads/$TRUNK") $Sx" ] \
  || fail "the local merge is not exactly (trunk tip, PR head)"
rm -f "$RDC/merge-check.json"
c_refresh 44 "$BRC" "$TRUNK"

# (C3b) the merge ref the gates would check out is moved away before the checkout: the commit is
# addressed by sha, and the ref no longer carrying it is enough to void the check.
bare update-ref "refs/pull/44/merge" "$(git -C "$CL" rev-parse HEAD)"
run "$MAIN" $MC delta
expect 4 "merge ref recalculating" "a merge ref pointing somewhere else never reaches the gates"
[ ! -f "$RDC/merge-check.json" ] || fail "a moved merge ref still wrote a verdict"
c_refresh 44 "$BRC" "$TRUNK"

# (C4) the target moves WHILE the gates run; then the merge ref is rebuilt while they run
rm -rf "$WORK/bcwc"
"$REAL_GIT" clone --quiet "$WORK/origin.git" "$WORK/bcwc"
git -C "$WORK/bcwc" checkout --quiet -B "$TRUNK" "origin/$TRUNK"
printf 'race\n' > "$WORK/bcwc/race.txt"
git -C "$WORK/bcwc" add race.txt && git -C "$WORK/bcwc" commit --quiet -m "race"
RACE="$(git -C "$WORK/bcwc" rev-parse HEAD)"
setprofile "$C_PROFILE | .teams.build_check = \"$REAL_GIT -C $WORK/bcwc push --quiet origin $RACE:refs/heads/$TRUNK\""
run "$MAIN" $MC delta
expect 3 "void: tips moved during check" "a target pushed during the gates voids the check"
[ ! -f "$RDC/merge-check.json" ] || fail "a voided check still wrote a verdict"
c_refresh 44 "$BRC" "$TRUNK"
# A rebuilt `refs/pull/44/merge` — here the head commit itself, which is enough for the re-read.
setprofile "$C_PROFILE | .teams.build_check = \"$REAL_GIT -C $CL push --quiet origin +$Sx:refs/pull/44/merge\""
run "$MAIN" $MC delta
expect 4 "merge ref recalculated during check" "a merge ref rebuilt during the gates is recalculating"
[ ! -f "$RDC/merge-check.json" ] || fail "a recalculated merge ref still wrote a verdict"
c_refresh 44 "$BRC" "$TRUNK"

# (C4b) the tips sit still, but a new record appears while the gates run
setprofile "$C_PROFILE | .teams.build_check = \"cp $RDC/cli-1-1.json $RDC/cli-1-2.json\""
run "$MAIN" $MC delta
expect 3 "void: records changed during check" "a record written during the gates voids the check"
[ ! -f "$RDC/merge-check.json" ] || fail "a records-changed check still wrote a verdict"
rm -f "$RDC/cli-1-2.json"
setprofile "$C_PROFILE"

# (C4c) the checkout + gates + restore window is serialised by the TEAM RUNNER LOCK: a runner that
# is already running keeps the check out, and while the check runs nothing else can start.
mkdir -p "$TDC/lock"; echo $$ > "$TDC/lock/pid"
run "$MAIN" $MC delta
expect 3 "runner" "a live runner keeps the merge check out of the clone"
[ ! -f "$RDC/merge-check.json" ] || fail "a check refused for a live runner wrote a verdict"
rm -rf "$TDC/lock"
# The race itself: the lock appears AFTER the eligibility check (the gh stub takes it the moment
# the PR is read), so this run loses the `mkdir` the way a second supervisor would. It must refuse
# WITHOUT touching the checkout — a restore trap armed before the mkdir would `git switch` the
# clone back while the winner's gates are mid-build.
HEAD_BEFORE="$(git -C "$CL" rev-parse HEAD)"
: > "$GIT_LOG"
rm -f "$GH_DIR/on-view"
export STUB_GH_ON_VIEW="mkdir -p $TDC/lock && echo 999999 > $TDC/lock/pid"
run "$MAIN" $MC delta
unset STUB_GH_ON_VIEW
expect 3 "team runner active" "losing the runner-lock race is a refusal"
! grep -q 'git switch' "$GIT_LOG" || { sed 's/^/  | /' "$GIT_LOG"
  fail "the loser of the runner-lock race switched the clone" ; }
[ "$(git -C "$CL" rev-parse HEAD)" = "$HEAD_BEFORE" ] || fail "the refused check moved the clone"
[ ! -f "$RDC/merge-check.json" ] || fail "the refused check wrote a verdict"
rm -rf "$TDC/lock"

rm -f "$WORK/lockprobe"
: > "$GIT_LOG"
setprofile "$C_PROFILE | .teams.build_check = \"if mkdir $TDC/lock 2>/dev/null; then echo TOOK; else echo BLOCKED; fi > $WORK/lockprobe\""
run "$MAIN" $MC delta
expect 0 "VERDICT: ok" "the merge check runs while holding the runner lock"
[ "$(cat "$WORK/lockprobe")" = BLOCKED ] \
  || fail "a process could take the runner lock during the gates: $(cat "$WORK/lockprobe")"
# The counter-proof for the assertion above: a check that DOES run logs its switches, so the
# "no git switch" assertion in the refused case cannot pass just because nothing is ever logged.
grep -q 'git switch' "$GIT_LOG" || fail "the git stub logs no switch at all — the race assertion is vacuous"
[ ! -e "$TDC/lock" ] || fail "the merge check left the runner lock behind"
rm -f "$RDC/merge-check.json"

# (C4d) the free routine's two rules. A lock whose pid file we emptied (what a failed pid write
# leaves behind) is still OURS to remove, because we created it in this run…
setprofile "$C_PROFILE | .teams.build_check = \": > $TDC/lock/pid\""
run "$MAIN" $MC delta
expect 0 "VERDICT: ok" "a check whose runner lock lost its pid still finishes"
[ ! -e "$TDC/lock" ] || fail "a lock with an empty pid was left behind by its own creator"
rm -f "$RDC/merge-check.json"
# …but a lock carrying somebody ELSE's pid is left in place (the team-run.sh rule), with a warning.
setprofile "$C_PROFILE | .teams.build_check = \"echo 1 > $TDC/lock/pid\""
run "$MAIN" $MC delta
expect 0 "VERDICT: ok" "a check whose runner lock was taken over still finishes"
has "runner lock is pid 1, not ours" "$WORK/out" || fail "the foreign runner lock was not reported"
[ -e "$TDC/lock" ] || fail "a runner lock belonging to another pid was removed"
rm -rf "$TDC/lock"
rm -f "$RDC/merge-check.json"
setprofile "$C_PROFILE"

# (C5) a verdict exists — now the state behind it is what integrate re-checks.
# The build check records the commit it actually ran on: the verdict must name THAT commit.
rm -f "$WORK/tested_head"
setprofile "$C_PROFILE | .teams.build_check = \"$REAL_GIT rev-parse HEAD > $WORK/tested_head\""
run "$MAIN" $MC delta
expect 0 "VERDICT: ok" "the github merge check passes on a clean run"
[ "$(cat "$WORK/tested_head")" = "$(jq -r .merge_sha "$RDC/merge-check.json")" ] \
  || fail "the gates ran on $(cat "$WORK/tested_head"), the verdict names $(jq -r .merge_sha "$RDC/merge-check.json")"
setprofile "$C_PROFILE"
[ "$(jq -r .verdict "$RDC/merge-check.json")" = ok ] || fail "merge-check.json has no ok verdict"
[ "$(jq -r .pr "$RDC/merge-check.json")" = 44 ] || fail "merge-check.json lost the PR"
[ "$(jq -r .repo "$RDC/merge-check.json")" = acme/widgets ] || fail "merge-check.json lost the repo"
[ "$(jq -r .repo_url "$RDC/merge-check.json")" = https://github.com/acme/widgets ] || fail "merge-check.json lost the repo url"
echo "PASS [merge-check.json carries repo and repo_url]"
[ "$(jq -r .merge_sha "$RDC/merge-check.json")" = "$Mx" ] || fail "merge-check.json lost the merge sha"
[ "$(jq -r .base_ref "$RDC/merge-check.json")" = "$TRUNK" ] || fail "merge-check.json lost the base"
DIG44="$(jq -r .records_digest "$RDC/merge-check.json")"
[ -n "$DIG44" ] && [ "$DIG44" != null ] || fail "merge-check.json has no records digest"
cp "$RDC/merge-check.json" "$WORK/mc-ok"

jq -n '{role: "qa", run: "x", attempt: 1}' > "$TDC/session.json"
run "$MAIN" $IT delta
expect 3 "a role is still live" "integrate refuses while a role is live"
rm -f "$TDC/session.json"
mkdir -p "$TDC/lock"; echo $$ > "$TDC/lock/pid"
run "$MAIN" $IT delta
expect 3 "the runner still holds" "integrate refuses while the runner holds the lock"
rm -rf "$TDC/lock"
# Reviewer 3: the resumed workflow is caught by name+sha256, not by a timestamp — same `written_at`.
cp "$RDC/cli-1-1.json" "$RDC/cli-1-2.json"
run "$MAIN" $IT delta
expect 3 "workflow resumed after merge-check" "a record added after the verdict invalidates it"
rm -f "$RDC/cli-1-2.json"
jq '.run = "alfa-other-run"' "$RDC/merge-check.json" > "$WORK/mc" && cp "$WORK/mc" "$RDC/merge-check.json"
run "$MAIN" $IT delta
expect 3 "merge-check run is" "a merge-check for another run is refused"
jq '.run = "'"$RUNC"'" | .pr = "99"' "$WORK/mc" > "$RDC/merge-check.json"
run "$MAIN" $IT delta
expect 3 "merge-check pr is '99'" "a merge-check for another PR is refused"
jq '.verdict = "fail"' "$WORK/mc" > "$RDC/merge-check.json"
run "$MAIN" $IT delta
expect 3 "merge-check verdict is 'fail'" "a failed verdict is refused"
# A `git status` that FAILS prints nothing — it must not read as a clean clone.
cp "$WORK/mc-ok" "$RDC/merge-check.json"
export STUB_GIT_STATUS_FAIL=1
run "$MAIN" $IT delta
unset STUB_GIT_STATUS_FAIL
expect 3 "cannot read the status of" "a git status that fails is not an eligible clone"
jq '.verdict = "fail"' "$WORK/mc" > "$RDC/merge-check.json"

# (C6) the base argument and the ADO refusal
run "$MAIN" $IT delta --base other
expect 3 "team line is $TRUNK, not other" "integrate refuses a base that is not the team's line"
setprofile '.teams.pr_provider = "azure-devops"'
run "$MAIN" $IT delta
expect 2 "merge mode host (pr_provider=azure-devops)" "integrate refuses a host-mode provider"
setprofile "$C_PROFILE"

# (C6) the positive --base: a line other than the trunk, taken explicitly
bare update-ref refs/heads/it-base "refs/heads/$TRUNK"
TRUNK_BEFORE="$(bare rev-parse "refs/heads/$TRUNK")"
mk_ready gamma 43 it-base
run "$MAIN" $MC gamma
expect 0 "VERDICT: ok" "merge check on a non-trunk line"
run "$MAIN" $IT gamma
expect 3 "team line is it-base, not $TRUNK" "integrate defaults to the trunk and refuses"
M_G="$Mx"
# A batch gate on the trunk: a merge into it-base does not move it (no `line behind`). The fixture
# suite sits in the ignored .agents/team/ so the main checkout stays clean; `due` never runs it.
BG_TD=".agents/team/fixture-tests"; mkdir -p "$MAIN/$BG_TD"
printf '#!/usr/bin/env bash\ntouch "%s/suite-ran"; exit 1\n' "$WORK" > "$MAIN/$BG_TD/team-suite.sh"
BG_PROFILE="$C_PROFILE | .teams.batch_gate = {line: \"$TRUNK\", tests_dir: \"$BG_TD\", gates: {here: {repo: \".\"}}}"
setprofile "$BG_PROFILE"
run "$MAIN" $IT gamma --base it-base
expect 0 "integrated: PR #43 into it-base" "integrate publishes onto the explicit base"
! has "line behind" "$WORK/out" || fail "a merge into it-base reported the trunk gate behind"
setprofile "$C_PROFILE"
[ "$(bare rev-parse refs/heads/it-base)" = "$M_G" ] || fail "it-base is not the tested merge commit"
[ "$(bare rev-parse "refs/heads/$TRUNK")" = "$TRUNK_BEFORE" ] || fail "the trunk moved"
bare rev-parse -q --verify refs/heads/it-base >/dev/null \
  && ! bare rev-parse -q --verify "refs/heads/$BRC" >/dev/null \
  || fail "the target base survives the cleanup (and gamma's branch is gone)"

# (C1) alfa and beta from one trunk: alfa lands, beta's old readiness is dead, beta re-validates
mk_ready alfa 41
CL_A="$CL"; BR_A="$BRC"; RD_A="$RDC"; S_A="$Sx"; S1_A="$S1x"
mk_ready beta 42
CL_B="$CL"; BR_B="$BRC"; RD_B="$RDC"
run "$MAIN" $MC alfa
expect 0 "VERDICT: ok" "merge check alfa"
# AC-11 on a pass: the overlap line is printed for whoever merges, also when nothing meets.
grep -Eq '^overlap: (none|not applicable)$' "$WORK/out" || fail "a disjoint merge check printed no overlap line"
echo "PASS [overlap line on a pass]"
M_A="$(jq -r .merge_sha "$RD_A/merge-check.json")"
run "$MAIN" $MC beta
expect 0 "VERDICT: ok" "merge check beta"
T_B0="$(jq -r .target_sha "$RD_B/merge-check.json")"

# (C6) the lock is one per base, shared with the solo worker flow
run "$MAIN" /bin/bash "$LOCK" acquire "$TRUNK" --owner sol:7
expect 0 "" "a solo integrator takes the base lock"
run "$MAIN" $IT alfa
expect 3 "held by sol:7" "integrate refuses while the solo flow holds the base lock"
run "$MAIN" /bin/bash "$LOCK" status "$TRUNK"
expect 0 "sol:7" "the lock status names its owner"
run "$MAIN" /bin/bash "$LOCK" release "$TRUNK" --owner sol:7
expect 0 "" "the solo integrator releases the base lock"

setprofile "$BG_PROFILE"
run "$MAIN" $IT alfa
expect 0 "integrated: PR #41 into $TRUNK" "integrate publishes the tested merge commit"
# integrate reports the batch due line: it pushed M from the clone, the main checkout's local trunk
# stayed where it was, so the gate is behind M and counts nothing.
awk '/^integrated: PR #41/ { i = 1 } i && /line behind/ { f = 1 } END { exit !f }' "$WORK/out" \
  && has "line behind ${M_A:0:7} — update" "$WORK/out" && ! has "merges since" "$WORK/out" \
  && [ ! -e "$WORK/suite-ran" ] || fail "integrate reports the batch due line"
setprofile "$C_PROFILE"
[ "$(bare rev-parse "refs/heads/$TRUNK")" = "$M_A" ] || fail "the trunk is not alfa's merge commit"
has "deleted: $BR_A" "$WORK/out" && ! bare rev-parse -q --verify "refs/heads/$BR_A" >/dev/null \
  || fail "integrate deletes the team's remote branch at S"
bare rev-parse -q --verify "refs/heads/$BR_B" >/dev/null \
  && bare rev-parse -q --verify "refs/heads/$TRUNK" >/dev/null \
  || fail "the cleanup never touches another team's branch or the trunk"
run "$MAIN" bash .claude/lib/team-pr.sh state 41
expect 0 '"status":"completed"' "PR 41 reads as merged after the push"
[ "$(jq -r .state "$MAIN/.agents/team/integrate/alfa-$(cat "$CL_A/.agents/team/run").json")" = done ] \
  || fail "alfa's intent is not done"

run "$MAIN" $IT beta
expect 3 "target moved since merge-check" "beta's readiness from the old trunk is dead"
[ ! -f "$MAIN/.agents/team/integrate/beta-$(cat "$CL_B/.agents/team/run").json" ] \
  || fail "a step-5 refusal wrote an intent"
# GitHub has not rebuilt beta's merge ref (still on the old trunk): the check builds
# merge(alfa's result, beta) itself, and integrate lands exactly that commit — no Operator step.
run "$MAIN" $MC beta
expect 0 "VERDICT: ok" "merge check beta on the local merge against the new trunk"
has "testing the local merge" "$WORK/out" || fail "beta's stale merge ref was not reported"
M_B="$(jq -r .merge_sha "$RD_B/merge-check.json")"
[ "$M_B" = "$(git -C "$CL_B" rev-parse refs/team-pr/42/local-merge)" ] \
  || fail "beta's verdict does not name its local merge"
[ "$(git -C "$CL_B" rev-list --parents -n 1 "$M_B")" = "$M_B $M_A $(bare rev-parse "refs/heads/$BR_B")" ] \
  || fail "beta's local merge is not exactly (alfa's result, beta's head)"
run "$MAIN" $IT beta
expect 0 "integrated: PR #42 into $TRUNK" "beta integrates the local merge after re-validating"
[ "$(bare rev-parse "refs/heads/$TRUNK")" = "$M_B" ] || fail "the trunk is not beta's merge commit"
run "$MAIN" bash .claude/lib/team-pr.sh state 42
expect 0 '"status":"completed"' "PR 42 reads as merged after the local merge lands"
[ "$(bare rev-list --parents -n 1 "$M_B" | awk '{print $2}')" = "$M_A" ] \
  || fail "beta's merge commit does not sit on alfa's result"

# (C3c) a stale merge ref whose local merge conflicts on the current base: refused, nothing built.
# Placed after C1 (not next to C3) so delta's variables stay intact for C4–C5.
mk_ready xi 60
c_head_append 60 c3c.txt head
smoke_gh_append "$TRUNK" c3c.txt trunk
c_review xi
run "$MAIN" $MC xi
expect 3 "conflicts with $TRUNK on the current base" "a local merge that conflicts is refused"
[ ! -f "$RDC/merge-check.json" ] || fail "a conflicting local merge wrote a verdict"
! git -C "$CL" rev-parse -q --verify refs/team-pr/60/local-merge >/dev/null \
  || fail "a conflicting local merge left a local-merge ref"

# (C3i) merge-check overlap refusal (#394): the head and the trunk edit two sections of one file — a
# clean merge, but a place both changed. Refused with the record command, the run's earlier verdict
# removed; the printed command, run as is, records the review and the same check passes.
c_trunk_write c3i.md $'## A\na\n\n## B\nb\n'
mk_ready ovl 79
c_head_write 79 c3i.md $'## A\na head\n\n## B\nb\n'
c_trunk_write c3i.md $'## A\na\n\n## B\nb trunk\n'
jq -n --arg r "$RUNC" '{run: $r, verdict: "ok"}' > "$RDC/merge-check.json"
run "$MAIN" $MC ovl
expect 3 "overlap: review due — 1 places — refused; record a review" "merge-check overlap refusal"
has "file: c3i.md" "$WORK/out" || fail "merge-check overlap refusal: the place is not named"
has "list: " "$WORK/out" || fail "merge-check overlap refusal: no list digest"
[ ! -f "$RDC/merge-check.json" ] || fail "merge-check overlap refusal: the earlier verdict was kept"
rcmd="$(grep -m1 'bash .claude/lib/team-overlap.sh record ovl ' "$WORK/out" | sed -e 's/^ *//' \
  -e 's/<who>/smoke/' -e 's/"<what you read>"/"two sections, consistent"/')"
[ -n "$rcmd" ] || fail "merge-check overlap refusal: no record command printed"
run "$MAIN" env TEAM_AUTOMERGE_MERGE_CHECK="$MAIN/.claude/lib/team-merge-check.sh" $AM ovl
expect 1 "AUTOMERGE: no — merge-check: overlap: review due" "automerge names the overlap refusal"
run "$MAIN" bash -c "$rcmd"
expect 0 "recorded: 1 places" "the printed record command records the review"
run "$MAIN" $MC ovl
expect 0 "VERDICT: ok" "merge-check overlap refusal: a recorded review passes"
has "overlap: reviewed — 1 places" "$WORK/out" || fail "merge-check overlap refusal: no reviewed line"
echo "PASS [merge-check overlap refusal]"

# (C3d) union-merged memory logs: a log changed on both sides is refused (the provider would call
# it conflicting); two different logs merge as usual.
bare show "$TRUNK:.gitattributes" 2>/dev/null | grep -q '^\.agents/memory/\*\.md  *merge=union' \
  || smoke_gh_append "$TRUNK" .gitattributes '.agents/memory/*.md merge=union'
smoke_gh_append "$TRUNK" .agents/memory/c3d.md "base entry"
mk_ready omicron 61
c_head_append 61 .agents/memory/c3d.md "head entry"
# .agents/PRD.md sorts before the log in C but after it in en_US: the overlap must still be found.
smoke_gh_append "$TRUNK" .agents/PRD.md "trunk prd"
smoke_gh_append "$TRUNK" .agents/memory/c3d.md "trunk entry"
run "$MAIN" $MC omicron
expect 3 "PR conflicting in memory files" "a memory log changed on both sides is refused"
has ".agents/memory/c3d.md" "$WORK/out" || fail "the union overlap does not name the path"
[ ! -f "$RDC/merge-check.json" ] || fail "a union overlap wrote a verdict"
! git -C "$CL" rev-parse -q --verify refs/team-pr/61/local-merge >/dev/null \
  || fail "a union overlap left a local-merge ref"

mk_ready rho 62
c_head_append 62 .agents/memory/c3d-head.md "head entry"
smoke_gh_append "$TRUNK" .agents/memory/c3d-trunk.md "trunk entry"
run "$MAIN" $MC rho
expect 0 "VERDICT: ok" "memory logs changed on one side each still get a local merge"
has "testing the local merge" "$WORK/out" || fail "rho's stale merge ref was not reported"

# (C3e) a local-merge ref with the right parents but another tree is never reused: the gates and the
# push only ever see merge(T, S).
Tr="$(bare rev-parse "refs/heads/$TRUNK")"
forged="$(git -C "$CL" commit-tree "$Sx^{tree}" -p "$Tr" -p "$Sx" -m forged)"
git -C "$CL" update-ref refs/team-pr/62/local-merge "$forged"
run "$MAIN" $MC rho
expect 0 "VERDICT: ok" "a forged local-merge ref is rebuilt, not reused"
[ "$(jq -r .merge_sha "$RDC/merge-check.json")" != "$forged" ] \
  || fail "merge-check tested the forged local-merge commit"
[ "$(git -C "$CL" rev-parse "refs/team-pr/62/local-merge^{tree}")" \
  = "$(git -C "$CL" merge-tree --write-tree "$Tr" "$Sx")" ] \
  || fail "the rebuilt local merge is not merge(T, S)"

# (C3f) the merge reads its attributes from the base, not from the clone's worktree (at the head):
# a union rule only the head adds does not turn a two-sided append into a clean merge.
smoke_gh_append "$TRUNK" c3f/log.md "base entry"
mk_ready pi 63
c_head_append 63 .gitattributes 'c3f/*.md merge=union'
c_head_append 63 c3f/log.md "head entry"
smoke_gh_append "$TRUNK" c3f/log.md "trunk entry"
c_review pi
run "$MAIN" $MC pi
expect 3 "conflicts with $TRUNK on the current base" "a union rule only the head adds is not applied"
[ ! -f "$RDC/merge-check.json" ] || fail "a head-only union rule wrote a verdict"
! git -C "$CL" rev-parse -q --verify refs/team-pr/63/local-merge >/dev/null \
  || fail "a head-only union rule left a local-merge ref"

# (C3g) a rename into a union path escapes a path intersection: the base moves a plain file into
# the memory dir and appends, the head appends to the old name; merge-tree unions both. Five lines,
# so one appended line keeps the rename above git's 50 % similarity threshold.
for l in one two three four five; do smoke_gh_append "$TRUNK" c3g.txt "$l"; done
mk_ready sigma 64
c_head_append 64 c3g.txt "head line"
c_trunk_mv_append c3g.txt .agents/memory/c3g.md "trunk line"
run "$MAIN" $MC sigma
expect 3 "PR conflicting in memory files" "a rename into a union path changed on both sides is refused"
has ".agents/memory/c3g.md" "$WORK/out" || fail "the rename refusal does not name the union path"
[ ! -f "$RDC/merge-check.json" ] || fail "a rename into a union path wrote a verdict"
! git -C "$CL" rev-parse -q --verify refs/team-pr/64/local-merge >/dev/null \
  || fail "a rename into a union path left a local-merge ref"

# (C3h) union resolves a delete/edit of one line to exactly one side, so a tree diff of the result
# cannot show the overlap; it is still refused (both guards see it: merge-tree reports the path).
c_trunk_write .agents/memory/c3h.md $'start\nold entry\nend\n'
mk_ready tau 65
c_head_write 65 .agents/memory/c3h.md $'start\ncorrected entry\nend\n'
c_trunk_write .agents/memory/c3h.md $'start\nend\n'
run "$MAIN" $MC tau
expect 3 "PR conflicting in memory files" "a union delete/edit equal to one side is refused"
has ".agents/memory/c3h.md" "$WORK/out" || fail "the delete/edit refusal does not name the path"
[ ! -f "$RDC/merge-check.json" ] || fail "a union delete/edit wrote a verdict"
! git -C "$CL" rev-parse -q --verify refs/team-pr/65/local-merge >/dev/null \
  || fail "a union delete/edit left a local-merge ref"

# (C7) the base is moved to part of the source before the integration — refused, base untouched
mk_ready eps 45
run "$MAIN" $MC eps
expect 0 "VERDICT: ok" "merge check eps"
"$REAL_GIT" -C "$CL" push --quiet origin "$S1x:refs/heads/$TRUNK"
run "$MAIN" $IT eps
expect 3 "target moved since merge-check" "a base moved to part of the source is refused"
[ "$(bare rev-parse "refs/heads/$TRUNK")" = "$S1x" ] || fail "the refused integrate moved the base"

# (C8) the race: somebody publishes part of the source DURING our push — the push still lands M
mk_ready zeta 46
run "$MAIN" $MC zeta
expect 0 "VERDICT: ok" "merge check zeta"
M_Z="$Mx"
export STUB_GIT_PRE_PUSH="$REAL_GIT -C $CL push --quiet origin $S1x:refs/heads/$TRUNK"
run "$MAIN" $IT zeta
unset STUB_GIT_PRE_PUSH
expect 0 "base moved during push" "a base moved during the push is reported, not hidden"
[ "$RC" = 0 ] || fail "the raced push did not integrate"
[ "$(bare rev-parse "refs/heads/$TRUNK")" = "$M_Z" ] || fail "the raced push did not land M"

# (C9) the source advances between the validation and the push: M lands, the PR stays open
mk_ready eta 47
run "$MAIN" $MC eta
expect 0 "VERDICT: ok" "merge check eta"
M_E="$Mx"; BR_E="$BRC"; RUN_E="$RUNC"
rm -rf "$WORK/s2wc"
"$REAL_GIT" clone --quiet "$WORK/origin.git" "$WORK/s2wc"
git -C "$WORK/s2wc" checkout --quiet -B "$BR_E" "origin/$BR_E"
printf 's2\n' > "$WORK/s2wc/s2.txt"
git -C "$WORK/s2wc" add s2.txt && git -C "$WORK/s2wc" commit --quiet -m s2
export STUB_GIT_PRE_PUSH="$REAL_GIT -C $WORK/s2wc push --quiet origin HEAD:refs/heads/$BR_E"
run "$MAIN" $IT eta
unset STUB_GIT_PRE_PUSH
expect 4 "source advanced after validation" "a source that moved leaves the PR open"
[ "$(bare rev-parse "refs/heads/$TRUNK")" = "$M_E" ] || fail "the tested M did not land"
[ "$(jq -r .state "$MAIN/.agents/team/integrate/eta-$RUN_E.json")" = published ] \
  || fail "eta's intent is not published"
run "$MAIN" bash .claude/lib/team-pr.sh state 47
expect 0 '"status":"active"' "PR 47 is still open after the partial integration"

# (C10) GH006: the server refuses the push — a STOP, with the base untouched and the PR open
mk_ready theta 48
run "$MAIN" $MC theta
expect 0 "VERDICT: ok" "merge check theta"
T_T="$Tx"; RUN_T="$RUNC"
touch "$WORK/protect"
run "$MAIN" $IT theta
rm -f "$WORK/protect"
expect 4 "server refused the push" "a protected branch is a stop, not a fallback"
has "GH006" "$WORK/out" || fail "the GH006 reason was not reported"
[ "$(bare rev-parse "refs/heads/$TRUNK")" = "$T_T" ] || fail "the refused push moved the base"
[ "$(jq -r .state "$MAIN/.agents/team/integrate/theta-$RUN_T.json")" = rejected ] \
  || fail "theta's intent is not rejected"
run "$MAIN" bash .claude/lib/team-pr.sh state 48
expect 0 '"status":"active"' "PR 48 is still open after the server refused"

# (C11) the push lands and the CLIENT gets an error: recovery sees M, and never pushes twice
mk_ready iota 49
run "$MAIN" $MC iota
expect 0 "VERDICT: ok" "merge check iota"
M_I="$Mx"
: > "$GIT_LOG"
export STUB_GIT_PUSH_FAIL_AFTER=1
run "$MAIN" $IT iota
unset STUB_GIT_PUSH_FAIL_AFTER
expect 0 "integrated: PR #49" "a push whose answer was lost still integrates"
[ "$(bare rev-parse "refs/heads/$TRUNK")" = "$M_I" ] || fail "iota's M is not on the trunk"
[ "$(grep -c ":refs/heads/$TRUNK" "$GIT_LOG")" = 1 ] \
  || fail "the lost-answer push ran $(grep -c ":refs/heads/$TRUNK" "$GIT_LOG") pushes, not 1"

# (C12) killed after the push, before the intent said done: the lock is stale, recovery finishes it
mk_ready kappa 50
run "$MAIN" $MC kappa
expect 0 "VERDICT: ok" "merge check kappa"
M_K="$Mx"; RUN_K="$RUNC"
# kappa's run has its own lead (team-lead.md §10): both integrate success exits append its notes once.
jq -n --arg r "$RUN_K" --arg m "$MAIN" '{team: "kappa", run: $r, session_id: "sid-lead", main_root: $m}' > "$TDC/teamlead.json"
printf '## Gate misses\n- kappa-notes\n' > "$RDC/teamlead-notes.md"
KINT="$MAIN/.agents/team/integrate/kappa-$RUN_K.json"
: > "$GIT_LOG"
export STUB_GIT_PUSH_KILL=1
run "$MAIN" $IT kappa
unset STUB_GIT_PUSH_KILL
[ "$RC" != 0 ] || fail "the killed integrate reported success"
[ "$(jq -r .state "$KINT")" = pending ] || fail "the killed integrate left state $(jq -r .state "$KINT")"
[ "$(bare rev-parse "refs/heads/$TRUNK")" = "$M_K" ] || fail "the killed integrate did not land M"
run "$MAIN" $IT kappa
expect 3 "stale: team-integrate-lock.sh release" "a dead owner's lock is reported, never taken over"
K_OWNER="$(sed -n 's/.*--owner \([^ ]*\).*/\1/p' "$WORK/out" | tail -n 1)"
[ -n "$K_OWNER" ] || fail "the stale hint named no owner"
run "$MAIN" /bin/bash "$LOCK" release "$TRUNK" --owner other:1
expect 3 "is held by" "release refuses somebody else's lock"
run "$MAIN" /bin/bash "$LOCK" release "$TRUNK" --owner "$K_OWNER"
expect 0 "" "the supervisor releases the dead owner's lock"
# (C12c) the network is down during recovery: no verdict, no second push, state untouched
export STUB_GIT_LSREMOTE_FAIL=1
run "$MAIN" $IT kappa
unset STUB_GIT_LSREMOTE_FAIL
expect 4 "cannot read origin $TRUNK" "a recovery that cannot read the base changes nothing"
[ "$(jq -r .state "$KINT")" = pending ] || fail "the failed recovery changed the intent"
run "$MAIN" $IT kappa
expect 0 "integrated: PR #50" "recovery finishes the integration without a second push"
[ "$(jq -r .state "$KINT")" = done ] || fail "kappa's intent is not done"
[ "$(grep -c "^### .* kappa .* $RUN_K — merged$" "$MAIN/.agents/team/teamlead-log.md")" = 1 ] \
  && grep -qx -- '- kappa-notes' "$MAIN/.agents/team/teamlead-log.md" || fail "integrate did not append kappa's notes once"
[ "$(grep -c ":refs/heads/$TRUNK" "$GIT_LOG")" = 1 ] \
  || fail "the killed-then-recovered run pushed $(grep -c ":refs/heads/$TRUNK" "$GIT_LOG") times"
run "$MAIN" $IT kappa
expect 0 "already integrated: PR #50" "a finished intent is reported, not redone"
[ "$(grep -c "^### .* kappa .* $RUN_K — merged$" "$MAIN/.agents/team/teamlead-log.md")" = 1 ] \
  || fail "a second integrate appended kappa's notes again"
[ "$(grep -c ":refs/heads/$TRUNK" "$GIT_LOG")" = 1 ] || fail "the already-integrated run pushed again"
L="#487: a legacy github intent without repo_url still recovers"
cp "$KINT" "$WORK/kint.bak"
jq 'del(.repo_url)' "$WORK/kint.bak" > "$KINT"
run "$MAIN" $IT kappa
expect 0 "already integrated: PR #50" "$L"
jq '.repo_url = ""' "$WORK/kint.bak" > "$KINT"
run "$MAIN" $IT kappa
expect 3 "names" "$L: an empty repo_url"
cp "$WORK/kint.bak" "$KINT"
echo "PASS [$L]"

# (C12b) two writers, one free lock: exactly one wins, and neither can release the other's
PB=parallel-base
: > "$WORK/p1"; : > "$WORK/p2"
( cd "$MAIN" && /bin/bash "$LOCK" acquire $PB --owner p:1 > "$WORK/p1" 2>&1; echo "rc=$?" >> "$WORK/p1" ) &
( cd "$MAIN" && /bin/bash "$LOCK" acquire $PB --owner p:2 > "$WORK/p2" 2>&1; echo "rc=$?" >> "$WORK/p2" ) &
wait
WON="$(grep -c '^rc=0$' "$WORK/p1" "$WORK/p2" | awk -F: '{s += $2} END {print s}' || true)"
[ "$WON" = 1 ] || fail "$WON of 2 parallel acquires won the free lock"
run "$MAIN" /bin/bash "$LOCK" status $PB
expect 0 "p:" "the winner's lock is readable"
PO="$(awk '{print $1}' "$WORK/out")"
run "$MAIN" /bin/bash "$LOCK" release $PB --owner p:9
expect 3 "is held by $PO" "release refuses a lock it does not own"
run "$MAIN" /bin/bash "$LOCK" status $PB
expect 0 "$PO" "a refused release left the lock in place"
run "$MAIN" /bin/bash "$LOCK" release $PB --owner "$PO"
expect 0 "" "the owner releases its lock"
run "$MAIN" /bin/bash "$LOCK" status $PB
expect 0 "free" "the base is free again"

# (C12d) the release race, closed by the guard mutex: a delayed releaser A holds the guard for its
# whole read-check-remove sequence, so a release and an acquire staged INSIDE that window (the
# interleaving that used to let a second owner in) are both refused. `TIL_RACE_HOOK` stages it;
# `TIL_GUARD_TRIES=1` makes the nested attempts refuse at once instead of spinning.
run "$MAIN" /bin/bash "$LOCK" acquire $PB --owner a:1
expect 0 "" "the first owner takes the base"
export TIL_RACE_HOOK="TIL_RACE_HOOK= TIL_GUARD_TRIES=1 /bin/bash $LOCK release $PB --owner a:1 \
    > $WORK/g-rel 2>&1; echo \"rc=\$?\" >> $WORK/g-rel
  TIL_RACE_HOOK= TIL_GUARD_TRIES=1 /bin/bash $LOCK acquire $PB --owner b:2 \
    > $WORK/g-acq 2>&1; echo \"rc=\$?\" >> $WORK/g-acq"
run "$MAIN" /bin/bash "$LOCK" release $PB --owner a:1
unset TIL_RACE_HOOK
expect 0 "" "the guarded release completes"
has "lock guard busy" "$WORK/g-rel" || { sed 's/^/  | /' "$WORK/g-rel"; fail "a second release got inside the guarded window"; }
has "rc=3" "$WORK/g-rel" || fail "the raced release did not refuse"
has "lock guard busy" "$WORK/g-acq" || { sed 's/^/  | /' "$WORK/g-acq"; fail "an acquire got inside the guarded window"; }
has "rc=3" "$WORK/g-acq" || fail "the raced acquire did not refuse"
run "$MAIN" /bin/bash "$LOCK" status $PB
expect 0 "free" "the base is free once the owner finished releasing"
# Exactly one owner at any time, and the new owner's lock is never nested inside another lock or
# left behind as a renamed copy (the rename design is gone).
run "$MAIN" /bin/bash "$LOCK" acquire $PB --owner b:2
expect 0 "" "the next owner takes the free base"
run "$MAIN" /bin/bash "$LOCK" acquire $PB --owner c:3
expect 3 "held by b:2" "a third writer is refused while b holds the base"
run "$MAIN" /bin/bash "$LOCK" status $PB
expect 0 "b:2" "b's lock is intact after the refused acquire"
LKD="$MAIN/.agents/team/integrate/locks"
[ -z "$(ls -d "$LKD"/*.lock/*.lock 2>/dev/null)" ] || fail "a lock was nested inside another lock"
[ -z "$(ls -d "$LKD"/*.rel.* 2>/dev/null)" ] || fail "a renamed lock copy was left behind"
[ -z "$(ls -d "$LKD"/*.guard 2>/dev/null)" ] || fail "a guard mutex was left behind"
run "$MAIN" /bin/bash "$LOCK" release $PB --owner b:2
expect 0 "" "b releases its own lock"

# (C12e) an acquire that cannot create its lock must REPORT that, not return 0 on the strength of a
# successful guard release — the integrator calls it as `til_acquire … || exit 3`, which disables
# errexit inside. A plain FILE where the lock directory belongs makes `mkdir` fail for real.
WEDGE=wedge-base
printf 'not a directory\n' > "$LKD/$WEDGE.lock"
run "$MAIN" /bin/bash "$LOCK" acquire $WEDGE --owner w:1
[ "$RC" != 0 ] || fail "an acquire that could not create its lock returned success"
has "cannot take the integration lock" "$WORK/out" || fail "the failed acquire said nothing"
[ -f "$LKD/$WEDGE.lock" ] || fail "the failed acquire deleted a file it did not create"
[ ! -e "$LKD/$WEDGE.lock.guard" ] || fail "the failed acquire leaked its guard"
rm -f "$LKD/$WEDGE.lock"
# The same cleanup path from the middle of the write sequence (injected): no lock, no guard, rc != 0.
export TIL_FAIL_AFTER_MKDIR=1
run "$MAIN" /bin/bash "$LOCK" acquire $WEDGE --owner w:2
unset TIL_FAIL_AFTER_MKDIR
[ "$RC" != 0 ] || fail "an acquire that failed mid-write returned success"
has "injected write failure" "$WORK/out" || fail "the mid-write failure was swallowed"
[ ! -e "$LKD/$WEDGE.lock" ] || fail "the failed acquire left a lock behind"
[ ! -e "$LKD/$WEDGE.lock.guard" ] || fail "the failed acquire leaked its guard"
run "$MAIN" /bin/bash "$LOCK" acquire $WEDGE --owner w:3
expect 0 "" "the base is still usable after the failed acquires"
run "$MAIN" /bin/bash "$LOCK" release $WEDGE --owner w:3
expect 0 "" "and releasable"

# (C12g) a lock directory that CANNOT be removed (its own permissions block it): the release
# reports the failure and still releases the guard — under the CLI's errexit the old code aborted
# before the release and the base needed a by-hand cleanup.
RMB=rmfail-base
run "$MAIN" /bin/bash "$LOCK" acquire $RMB --owner r:1
expect 0 "" "an owner whose lock will refuse to be removed"
mkdir -p "$LKD/$RMB.lock/blocker"
chmod 500 "$LKD/$RMB.lock"
run "$MAIN" /bin/bash "$LOCK" release $RMB --owner r:1
[ "$RC" != 0 ] || fail "a release that could not remove the lock reported success"
has "cannot remove the integration lock" "$WORK/out" || fail "the failed removal was not reported"
[ ! -e "$LKD/$RMB.lock.guard" ] || fail "a failed removal leaked the guard"
chmod 700 "$LKD/$RMB.lock"
rm -rf "$LKD/$RMB.lock"

# (C12f) a catchable signal inside the guarded section drops the guard, so the base does not need a
# by-hand cleanup. The race hook kills the releaser while it holds the guard.
run "$MAIN" /bin/bash "$LOCK" acquire $PB --owner s:1
expect 0 "" "an owner to interrupt"
export TIL_RACE_HOOK='kill -TERM $$'
run "$MAIN" /bin/bash "$LOCK" release $PB --owner s:1
unset TIL_RACE_HOOK
[ "$RC" = 143 ] || fail "the TERMed release exited $RC, not 143 — the guard handler did not run"
[ ! -e "$LKD/$PB.lock.guard" ] || fail "a signal in the guarded section leaked the guard"
run "$MAIN" /bin/bash "$LOCK" status $PB
expect 0 "s:1" "the interrupted release left the lock itself alone"
run "$MAIN" /bin/bash "$LOCK" release $PB --owner s:1
expect 0 "" "and the next release works without a by-hand cleanup"

# (C14) another writer lands on top of our publish: never a clean success, and the recovery that
# follows refuses too — the contract is `base == M`, exactly.
mk_ready lambda 51
run "$MAIN" $MC lambda
expect 0 "VERDICT: ok" "merge check lambda"
M_L="$Mx"; RUN_L="$RUNC"; LINT="$MAIN/.agents/team/integrate/lambda-$RUN_L.json"
rm -rf "$WORK/ontop"
"$REAL_GIT" clone --quiet "$CL" "$WORK/ontop"
git -C "$WORK/ontop" fetch --quiet "$CL" "refs/team-pr/51/merge"
git -C "$WORK/ontop" checkout --quiet --detach FETCH_HEAD
printf 'on top\n' > "$WORK/ontop/ontop.txt"
git -C "$WORK/ontop" add ontop.txt && git -C "$WORK/ontop" commit --quiet -m "on top of M"
ONTOP="$(git -C "$WORK/ontop" rev-parse HEAD)"
git -C "$WORK/ontop" remote add bare "$WORK/origin.git"
export STUB_GIT_POST_PUSH="$REAL_GIT -C $WORK/ontop push --quiet bare HEAD:refs/heads/$TRUNK"
run "$MAIN" $IT lambda
unset STUB_GIT_POST_PUSH
expect 4 "base moved past M — manual check" "a base that only CONTAINS M is not a clean integration"
[ "$(bare rev-parse "refs/heads/$TRUNK")" = "$ONTOP" ] || fail "the on-top writer did not land"
[ "$(jq -r .state "$LINT")" = pending ] || fail "the partial integration claimed published/done"
run "$MAIN" $IT lambda
expect 3 "base moved past M — manual check" "the recovery refuses a base past M instead of guessing"
[ "$(jq -r .state "$LINT")" = pending ] || fail "the refused recovery rewrote the intent"

# (C15) merge-check.json swapped while we work: every field comes from ONE snapshot, so the push
# can only ever carry the M that was read together with the `ok` verdict.
mk_ready mu 52
run "$MAIN" $MC mu
expect 0 "VERDICT: ok" "merge check mu"
M_U="$Mx"; MCJ_U="$RDC/merge-check.json"
# The swap happens at `TEAM_INTEGRATE_SNAPSHOT_HOOK` — immediately after the one `cat`, i.e. inside
# the exact window a field-by-field reader would still have been reading in. The old pattern read
# `verdict` first and the SHAs later, so it would have taken `ok` from the old file and `merge_sha`
# from the new one; a swap at push time (where this test used to sit) came too late to prove that.
export TEAM_INTEGRATE_SNAPSHOT_HOOK="jq '.verdict = \"fail\" | .merge_sha = \"$ONTOP\"' $MCJ_U \
  > $WORK/mcswap && mv $WORK/mcswap $MCJ_U"
run "$MAIN" $IT mu
unset TEAM_INTEGRATE_SNAPSHOT_HOOK
expect 0 "integrated: PR #52" "a merge-check swapped underneath the run does not change the push"
[ "$(jq -r .merge_sha "$MCJ_U")" = "$ONTOP" ] || fail "the fixture never swapped merge-check.json"
[ "$(jq -r .verdict "$MCJ_U")" = fail ] || fail "the fixture never swapped the verdict"
[ "$(bare rev-parse "refs/heads/$TRUNK")" = "$M_U" ] || fail "the swap moved the pushed commit"
# The probe the assertion rests on: a SECOND read of the file at that point would have produced a
# different M (and a `fail` verdict) — so a multi-read implementation could not have passed.
[ "$(jq -r .merge_sha "$MCJ_U")" != "$M_U" ] || fail "the swap did not change what a re-read sees"

# (C16) the base moves between "the PR is MERGED" and the final look: `done` is not written, the
# result is reported as partial. The gh stub fires the writer the moment it answers MERGED.
mk_ready nu 53
run "$MAIN" $MC nu
expect 0 "VERDICT: ok" "merge check nu"
M_N="$Mx"; RUN_N="$RUNC"; NINT="$MAIN/.agents/team/integrate/nu-$RUN_N.json"
rm -rf "$WORK/ontop2"
"$REAL_GIT" clone --quiet "$CL" "$WORK/ontop2"
git -C "$WORK/ontop2" fetch --quiet "$CL" "refs/team-pr/53/merge"
git -C "$WORK/ontop2" checkout --quiet --detach FETCH_HEAD
printf 'on top 2\n' > "$WORK/ontop2/ontop2.txt"
git -C "$WORK/ontop2" add ontop2.txt && git -C "$WORK/ontop2" commit --quiet -m "on top of M (2)"
ONTOP2="$(git -C "$WORK/ontop2" rev-parse HEAD)"
git -C "$WORK/ontop2" remote add bare "$WORK/origin.git"
export STUB_GH_ON_MERGED="$REAL_GIT -C $WORK/ontop2 push --quiet bare HEAD:refs/heads/$TRUNK"
run "$MAIN" $IT nu
unset STUB_GH_ON_MERGED
expect 4 "base moved past M while the PR was closing" "a base that moves during the poll is not a clean done"
[ "$(bare rev-parse "refs/heads/$TRUNK")" = "$ONTOP2" ] || fail "the post-merge writer did not land"
[ "$(jq -r .state "$NINT")" = published ] || fail "nu's intent claims done"

# (C17) a `done` intent is still checked against the base: by now the trunk has moved far past
# kappa's M, and reporting "already integrated" would hide that.
run "$MAIN" $IT kappa
expect 3 "base moved past M — manual check" "a done intent on a base past M is reported, not confirmed"
has "intent done" "$WORK/out" || fail "the done-intent refusal does not say which intent it read"
[ "$(jq -r .state "$KINT")" = done ] || fail "the refused done check rewrote the intent"

# (C18) remote branch cleanup: integrate deletes the team's branch only at the validated S, prints
# one line, and never changes its exit code.
has_ref() { bare rev-parse -q --verify "refs/heads/$1" >/dev/null; }

# moved after validation: the gh stub pushes onto the head the moment it answers MERGED.
mk_ready upsilon 80
run "$MAIN" $MC upsilon
expect 0 "VERDICT: ok" "merge check upsilon"
M_UP="$Mx"; BR_UP="$BRC"
rm -rf "$WORK/upwc"
"$REAL_GIT" clone --quiet "$WORK/origin.git" "$WORK/upwc"
git -C "$WORK/upwc" checkout --quiet -B "$BR_UP" "origin/$BR_UP"
printf 'late\n' > "$WORK/upwc/late.txt"
git -C "$WORK/upwc" add late.txt && git -C "$WORK/upwc" commit --quiet -m late
LATE_UP="$(git -C "$WORK/upwc" rev-parse HEAD)"
export STUB_GH_ON_MERGED="$REAL_GIT -C $WORK/upwc push --quiet origin HEAD:refs/heads/$BR_UP"
run "$MAIN" $IT upsilon
unset STUB_GH_ON_MERGED; rm -f "$GH_DIR"/on-merged-80
expect 0 "kept: $BR_UP moved to $LATE_UP after validation" "a branch moved after validation is kept and named"
[ "$(bare rev-parse "refs/heads/$BR_UP")" = "$LATE_UP" ] || fail "the moved branch is not at its new sha"
[ "$(bare rev-parse "refs/heads/$TRUNK")" = "$M_UP" ] || fail "upsilon's M did not land"

# the remote refuses the delete: integration still done; a plain rerun retries the delete.
mk_ready phi 81
run "$MAIN" $MC phi
expect 0 "VERDICT: ok" "merge check phi"
M_PH="$Mx"; BR_PH="$BRC"; PHINT="$MAIN/.agents/team/integrate/phi-$RUNC.json"
touch "$WORK/protect-delete"
run "$MAIN" $IT phi
rm -f "$WORK/protect-delete"
expect 0 "delete failed:" "a refused delete still integrates"
[ "$(bare rev-parse "refs/heads/$TRUNK")" = "$M_PH" ] || fail "phi's M did not land"
[ "$(jq -r .state "$PHINT")" = done ] || fail "a refused delete left phi's intent not done"
[ "$(jq -r .head_ref "$PHINT")" = "$BR_PH" ] || fail "phi's intent does not bind its head ref"
has_ref "$BR_PH" || fail "a refused delete removed the branch anyway"
run "$MAIN" $IT phi
expect 0 "already integrated" "a rerun after a refused delete is already integrated"
has "deleted: $BR_PH" "$WORK/out" && ! has_ref "$BR_PH" || fail "a rerun retries the delete"

# a head shared with another open PR (into another base) is kept.
mk_ready chi 82
run "$MAIN" $MC chi
expect 0 "VERDICT: ok" "merge check chi"
BR_CH="$BRC"
pr_file 83 "$BR_CH" it-base false
run "$MAIN" $IT chi
rm -f "$GH_DIR/pr-83.json"
expect 0 "kept: $BR_CH — head of open PR #83" "a head shared with another open PR is kept"
has_ref "$BR_CH" || fail "a shared head was deleted"

# an intent written before head_ref existed: kept, on every rerun.
mk_ready psi 84
run "$MAIN" $MC psi
expect 0 "VERDICT: ok" "merge check psi"
BR_PS="$BRC"; PSINT="$MAIN/.agents/team/integrate/psi-$RUNC.json"
touch "$WORK/protect-delete"
run "$MAIN" $IT psi
rm -f "$WORK/protect-delete"
expect 0 "delete failed:" "fixture: psi integrates with its delete refused"
jq 'del(.head_ref)' "$PSINT" > "$PSINT.tmp" && mv "$PSINT.tmp" "$PSINT"
for i in 1 2; do
  run "$MAIN" $IT psi
  expect 0 "already integrated" "an intent without a head ref keeps the branch on every rerun ($i)"
  has "kept: $BR_PS — intent names no head ref" "$WORK/out" && has_ref "$BR_PS" \
    || fail "an intent without a head ref keeps the branch on every rerun ($i)"
done
[ "$(jq -r '.head_ref // "absent"' "$PSINT")" = absent ] || fail "a rerun re-bound psi's head ref"

# a branch the Branch model protects is kept (the main checkout's CLAUDE.md is the source).
mk_ready omega 85
run "$MAIN" $MC omega
expect 0 "VERDICT: ok" "merge check omega"
BR_OM="$BRC"
rm -f "$WORK/claude-md.bak"
[ ! -f "$MAIN/CLAUDE.md" ] || cp "$MAIN/CLAUDE.md" "$WORK/claude-md.bak"
printf '### Branch model\n\n**Trunk:** `%s` · **Integration:** `%s`\n**Protected:** `%s`, `%s`\n' \
  "$TRUNK" "$TRUNK" "$TRUNK" "$BR_OM" > "$MAIN/CLAUDE.md"
run "$MAIN" $IT omega
if [ -f "$WORK/claude-md.bak" ]; then mv "$WORK/claude-md.bak" "$MAIN/CLAUDE.md"; else rm -f "$MAIN/CLAUDE.md"; fi
expect 0 "kept: $BR_OM — long-lived branch" "a branch the Branch model protects is kept"
has_ref "$BR_OM" || fail "a protected branch was deleted"

# (C-enforce, #453) the merge policy gate under the integration lock: an unanswered ask refuses with
# nothing pushed; the Operator's typed approve, recorded by the Supervisor, publishes. The cases above
# ran with no policy: the gate read the trunk online and stayed silent.
c_policy() {  # c_policy <jq filter> — one trunk commit changing the trunk profile
  smoke_gh_wc "policy"
  git -C "$SGW" checkout --quiet -B "$TRUNK" "origin/$TRUNK"
  jq "$1" "$SGW/.claude/project-profile.json" > "$SGW/p.tmp" && mv "$SGW/p.tmp" "$SGW/.claude/project-profile.json"
  git -C "$SGW" add .claude/project-profile.json && git -C "$SGW" commit --quiet -m "trunk policy: $1"
  git -C "$SGW" push --quiet origin "$TRUNK"
  rm -rf "$SGW"
}
c_policy '.teams.policy.merge = {"mode": "enforce"}'
mk_ready enf 91
c_head_append 91 .github/w.yml "on: push"
# The runner's anchor fields the evaluator checks (team-run.sh writes run and mode at a launch).
jq --arg r "$RUNC" '.run = $r | .mode = "cli"' "$MAIN/.agents/team/anchors/enf.json" > "$WORK/anc" \
  && mv "$WORK/anc" "$MAIN/.agents/team/anchors/enf.json"
run "$MAIN" $MC enf
expect 0 "VERDICT: ok" "merge check enf"
T_ENF="$(bare rev-parse "refs/heads/$TRUNK")"
run "$MAIN" $IT enf
expect 3 "merge policy: refused — ask" "enforce: integrate refuses an unanswered ask, nothing pushed"
[ "$(bare rev-parse "refs/heads/$TRUNK")" = "$T_ENF" ] || fail "enforce: the trunk moved on a refusal"
! has "github.com" "$WORK/out" || fail "enforce: the gate reached the network"
echo "PASS [enforce: integrate refuses an unanswered ask, nothing pushed]"
# The Supervisor's window: a registered session whose transcript holds the Operator's typed line.
CID="$(jq -r '.cards[-1].id' "$MAIN/.agents/team/merge-policy/enf-$RUNC.json")"
smoke_operator_types u-enf "enf $CID approve"
run "$MAIN" env TEAM_SESSION_ROLE=Supervisor bash .claude/lib/team-merge-policy.sh enf answer --text "enf $CID approve"
expect 0 "recorded: enf $CID approve" "enforce: the Operator's typed approve is recorded"
run "$MAIN" $IT enf
expect 0 "integrated: PR #91 into $TRUNK" "enforce: integrate publishes an approved revision"
has "merge policy: approved by the Operator ($CID," "$WORK/out" || fail "enforce: integrate names the approve"
echo "PASS [enforce: integrate publishes an approved revision]"
rm -f "$MAIN/.claude/claude-profile"
c_policy 'del(.teams.policy.merge)'

# (C-level3, #639) no trunk policy, but this machine's personal level is 3: the real integrator stops
# on the card and publishes after the one typed word.
L="level 3: integrate publishes only after the word merge"
mk_ready lvl 191
jq --arg r "$RUNC" '.run = $r | .mode = "cli"' "$MAIN/.agents/team/anchors/lvl.json" > "$WORK/anc" \
  && mv "$WORK/anc" "$MAIN/.agents/team/anchors/lvl.json"
printf '.claude/personal.local.json\n' >> "$MAIN/.git/info/exclude"
printf '{"level":3}\n' > "$MAIN/.claude/personal.local.json"
run "$MAIN" $MC lvl
expect 0 "VERDICT: ok" "merge check lvl"
MC_LV="$(cksum < "$RDC/merge-check.json")"; T_LV="$(bare rev-parse "refs/heads/$TRUNK")"
run "$MAIN" $IT lvl
expect 3 "merge policy: refused — ask — always-ask" "$L (before the word)"
[ "$(bare rev-parse "refs/heads/$TRUNK")" = "$T_LV" ] || fail "$L: the trunk moved on a refusal"
CID="$(jq -r '.cards[-1].id' "$MAIN/.agents/team/merge-policy/lvl-$RUNC.json")"
run "$MAIN" env TEAM_SESSION_ROLE=Supervisor bash .claude/lib/team-merge-policy.sh lvl sent "$CID"
expect 0 "sent: $CID" "$L (sent)"
smoke_operator_types u-lvl merge human
run "$MAIN" env TEAM_SESSION_ROLE=Supervisor bash .claude/lib/team-merge-policy.sh lvl answer --text merge
expect 0 "recorded: lvl $CID approve" "$L (the word)"
run "$MAIN" $IT lvl
expect 0 "integrated: PR #191 into $TRUNK" "$L"
[ "$(cksum < "$RDC/merge-check.json")" = "$MC_LV" ] || fail "$L: the merge check ran again"
echo "PASS [$L]"
rm -f "$MAIN/.claude/claude-profile" "$MAIN/.claude/personal.local.json"

# (C-settings) #455 — integrate runs the settings classifier itself, under its lock
pty_run() { if [ "$(uname)" = Darwin ]; then script -q /dev/null "$@"; else script -qec "$(printf '%q ' "$@")" /dev/null; fi; }
pty_feed() {  # pty_feed <answer> — types <answer> once the prompt shows; never before it
  local i=0
  while [ "$i" -lt 40 ]; do
    if grep -qF "type the PR number" "$WORK/pty.out" 2>/dev/null; then
      printf '%s\n' "$1"; sleep 1; return 0
    fi
    ! grep -qF "integrate-rc=" "$WORK/pty.out" 2>/dev/null || return 0
    sleep 0.5; i=$((i + 1))
  done
}
pty_it() {  # pty_it <team> <answer> <label> — integrate --settings-approved on a real pty → $WORK/out
  : > "$WORK/pty.out"
  set +e
  pty_feed "$2" | (cd "$MAIN" && pty_run bash -c \
    'bash .claude/lib/team-integrate.sh "$1" --settings-approved; echo "integrate-rc=$?"' _ "$1") \
    > "$WORK/pty.out" 2>&1
  set -e
  tr -d '\r' < "$WORK/pty.out" > "$WORK/out"
  has "integrate-rc=" "$WORK/out" || fail "$3: no exit marker"
}
trunk_is() { [ "$(bare rev-parse "refs/heads/$TRUNK")" = "$1" ]; }

mk_ready koppa 86
c_head_write 86 .claude/settings.json "$(jq '.permissions.allow += ["Bash(curl:*)"]' "$CL/.claude/settings.json")"
T_KO="$Tx"; M_KO="$Mx"; RUN_KO="$RUNC"
KOINT="$MAIN/.agents/team/integrate/koppa-$RUN_KO.json"
KO_LINE='settings.json: +1 allow — +allow Bash(curl:*) — refuse: class allow-offline is off or not enabled (teams.policy.classes.allow_offline)'
run "$MAIN" $MC koppa
expect 0 "VERDICT: ok" "merge check koppa"

L="#455: a disallowed settings change is refused before the push"
run "$MAIN" $IT koppa </dev/null
expect 3 "refuse: " "$L"
has "settings: $KO_LINE" "$WORK/out" || fail "$L: no classifier line"
trunk_is "$T_KO" || fail "$L: the trunk moved"
[ ! -f "$KOINT" ] || fail "$L: an intent was written"
echo "PASS [$L]"

L="#455: --settings-approved without a terminal is refused"
run "$MAIN" $IT koppa --settings-approved </dev/null
expect 2 "stdin is not a TTY" "$L"
trunk_is "$T_KO" || fail "$L: the trunk moved"
[ ! -f "$KOINT" ] || fail "$L: an intent was written"
echo "PASS [$L]"

L="#455: a wrong PR number typed is not an approval"
pty_it koppa 99 "$L"
has "integrate-rc=3" "$WORK/out" || fail "$L: exit is not 3"
has "not confirmed" "$WORK/out" || fail "$L: no 'not confirmed'"
trunk_is "$T_KO" || fail "$L: the trunk moved"
[ ! -f "$KOINT" ] || fail "$L: an intent was written"
echo "PASS [$L]"

L="#455: an unapproved retry after a refused push is refused again"
touch "$WORK/protect"
pty_it koppa 86 "$L"
rm -f "$WORK/protect"
has "integrate-rc=4" "$WORK/out" || fail "$L: the protected push did not exit 4"
has "server refused the push" "$WORK/out" || fail "$L: no server refusal"
[ "$(jq -r .state "$KOINT")" = rejected ] || fail "$L: the intent is not rejected"
[ "$(jq -r .settings_approved "$KOINT")" = "$KO_LINE" ] || fail "$L: the rejected intent lacks settings_approved"
cp "$KOINT" "$WORK/koint.bak"
run "$MAIN" $IT koppa </dev/null
expect 3 "settings:" "$L"
trunk_is "$T_KO" || fail "$L: the trunk moved"
cmp -s "$KOINT" "$WORK/koint.bak" || fail "$L: the intent changed"
echo "PASS [$L]"

L="#455: the Operator's terminal approval integrates the tested M"
pty_it koppa 86 "$L"
has "integrate-rc=0" "$WORK/out" || fail "$L: exit is not 0"
has "integrated: PR #86" "$WORK/out" || fail "$L: not integrated"
trunk_is "$M_KO" || fail "$L: the trunk is not the tested M"
[ "$(jq -r .state "$KOINT")" = done ] || fail "$L: the intent is not done"
[ "$(jq -r '.settings_approved // ""' "$KOINT")" = "$KO_LINE" ] || fail "$L: settings_approved is not the classifier line"
echo "PASS [$L]"

# tsade before sampi: a run left open on .claude/settings.json would make tsade's overlap check refuse.
mk_ready tsade 88
c_head_write 88 .claude/settings.json "$(jq '.permissions.deny += ["Bash(curl:*)"]' "$CL/.claude/settings.json")"
M_TS="$Mx"; TSINT="$MAIN/.agents/team/integrate/tsade-$RUNC.json"
run "$MAIN" $MC tsade
expect 0 "VERDICT: ok" "merge check tsade"

L="#455: a settings change the classifier allows integrates as today"
run "$MAIN" $IT tsade </dev/null
expect 0 "integrated: PR #88" "$L"
has "settings: settings.json: +1 deny" "$WORK/out" || fail "$L: no classifier line"
trunk_is "$M_TS" || fail "$L: the trunk is not the tested M"
jq -e 'has("settings_approved") | not' "$TSINT" >/dev/null || fail "$L: the intent carries settings_approved"
echo "PASS [$L]"

# #487: the classifier reads what is pushed (T..M), so a merge result that adds a settings rule the
# source never wrote is refused like a source change. The run stays open on w*-mergeset.txt only.
L="#487: a merge result that writes settings the source did not is refused"
mk_ready mergeset 92
smoke_gh_wc mset
git -C "$SGW" fetch -q origin "$BRC"
git -C "$SGW" checkout -q --detach "$Tx"
git -C "$SGW" merge -q --no-ff --no-edit FETCH_HEAD
jq '.permissions.allow += ["Bash(wget:*)"]' "$SGW/.claude/settings.json" > "$SGW/s.tmp" \
  && mv "$SGW/s.tmp" "$SGW/.claude/settings.json"
git -C "$SGW" commit -q --amend --no-edit -a
git -C "$SGW" push -q origin "+HEAD:refs/pull/92/merge"   # FIXTURE-ONLY force, as smoke_gh_pull
rm -rf "$SGW"
Mx="$(bare rev-parse refs/pull/92/merge)"
[ "$(bare rev-list --parents -n 1 "$Mx")" = "$Mx $Tx $Sx" ] || fail "$L: the forged merge is not M(T, S)"
! bare show "$Sx:.claude/settings.json" | grep -qF 'Bash(wget:*)' || fail "$L: the source wrote the rule"
bare show "$Mx:.claude/settings.json" | grep -qF 'Bash(wget:*)' || fail "$L: the merge lacks the rule"
run "$MAIN" $MC mergeset
expect 0 "VERDICT: ok" "merge check mergeset"
run "$MAIN" $IT mergeset </dev/null
expect 3 "Bash(wget:*)" "$L"
has "refuse: " "$WORK/out" || fail "$L: no classifier refusal"
trunk_is "$Tx" || fail "$L: the trunk moved"
[ ! -f "$MAIN/.agents/team/integrate/mergeset-$RUNC.json" ] || fail "$L: an intent was written"
echo "PASS [$L]"

# sampi: its run stays open on .claude/settings.json; (C-push) below records a review where it overlaps.
mk_ready sampi 87
c_head_write 87 .claude/settings.json "$(printf '\377\376{}')"
T_SA="$Tx"
run "$MAIN" $MC sampi
expect 0 "VERDICT: ok" "merge check sampi"

L="#455: an unreadable settings change is a check failure, never approvable"
run "$MAIN" $IT sampi </dev/null
expect 3 "settings check failed" "$L"
pty_it sampi 87 "$L"
has "integrate-rc=3" "$WORK/out" || fail "$L: the flagged run did not exit 3"
has "settings check failed" "$WORK/out" || fail "$L: the flagged run is no check failure"
! has "type the PR number" "$WORK/out" || fail "$L: the confirmation prompt appeared"
trunk_is "$T_SA" || fail "$L: the trunk moved"
echo "PASS [$L]"

# (C-push, #487) a push-mode provider without a host merge ref — the fixture adapter "pushfix"
export PUSHFIX_DIR="$WORK/pushfix" PUSHFIX_LOG="$WORK/pushfix.log" FETCH_LOG="$WORK/fetch.log"
mkdir -p "$PUSHFIX_DIR"; : > "$PUSHFIX_LOG"; : > "$FETCH_LOG"
cat > "$MAIN/.claude/lib/team-pr-pushfix.sh" <<'PUSHFIX'
#!/usr/bin/env bash
# team-pr-adapter: pushfix
# Fixture push-mode adapter (team-pr-smoke C-push): a host with no merge ref. PR files
# $PUSHFIX_DIR/pr-<n>.json = {head, base, draft[, status]}; the origin is the bare $GH_BARE.
set -euo pipefail
echo "pushfix $*" >> "$PUSHFIX_LOG"
g() { git --git-dir="$GH_BARE" "$@"; }
pr_load() {  # pr_load <n> → H B D SRC ST (a read of a merged PR counts down slow-<n> first)
  local f="$PUSHFIX_DIR/pr-$1.json" slow
  [ -f "$f" ] || { echo "error: no PR #$1" >&2; exit 3; }
  H="$(jq -r .head "$f")"; B="$(jq -r .base "$f")"; D="$(jq -r .draft "$f")"
  SRC="$(g rev-parse -q --verify "refs/heads/$H" 2>/dev/null || cat "$PUSHFIX_DIR/merged-$1" 2>/dev/null || true)"
  ST="$(jq -r '.status // ""' "$f")"
  [ -z "$ST" ] || return 0
  ST=active
  if [ -n "$SRC" ] && g merge-base --is-ancestor "$SRC" "refs/heads/$B" 2>/dev/null; then
    slow="$(cat "$PUSHFIX_DIR/slow-$1" 2>/dev/null || echo 0)"
    if [ "${slow:-0}" -gt 0 ]; then echo $((slow - 1)) > "$PUSHFIX_DIR/slow-$1"
    else ST=completed; echo "$SRC" > "$PUSHFIX_DIR/merged-$1"; fi
  fi
}
same_refs() {  # same_refs <n> <source> <target>
  [ "$ST" = active ] && [ "$H" = "$2" ] && [ "$B" = "$3" ] \
    || { echo "error: PR #$1 identity mismatch" >&2; exit 3; }
}
case "${1:-}" in
  facts) jq -nc --arg m "${PUSHFIX_MODE:-push}" \
           '{provider: "pushfix", merge_mode: $m, deny: ["Bash(pushfix merge*)"], label: "Fixture host"}' ;;
  url) echo https://fixture.example/acme/widgets ;;
  preflight) ;;
  coords) echo acme/widgets ;;
  state)
    pr_load "$2"
    [ "${3:-}" != --identity ] || same_refs "$2" "$4" "$5"
    jq -nc --argjson n "$2" --arg st "$ST" --argjson d "$D" --arg h "$H" --arg b "$B" --arg s "$SRC" \
      '{id: $n, status: $st, draft: $d, repo: "acme/widgets", source_ref: ("refs/heads/" + $h),
        target_ref: ("refs/heads/" + $b), source_sha: $s}' ;;
  identity) pr_load "$2"; same_refs "$2" "$3" "$4" ;;
  readiness)
    pr_load "$2"
    jq -nc --arg t "$(g rev-parse "refs/heads/$B")" --arg s "$SRC" \
      '{merge: "local", target_sha: $t, source_sha: $s, merge_sha: "", parents_ok: false,
        reason: "no-merge-ref", merge_base_sha: ""}' ;;
  by-branch)
    ids=""
    for f in "$PUSHFIX_DIR"/pr-*.json; do
      [ -f "$f" ] || continue
      [ "$(jq -r .head "$f")" != "$2" ] || { n="${f##*/pr-}"; ids="$ids ${n%.json}"; }
    done
    if [ -n "$ids" ]; then echo $ids; else echo none; fi ;;
  *) exit 2 ;;
esac
PUSHFIX
chmod +x "$MAIN/.claude/lib/team-pr-pushfix.sh"
echo /.claude/lib/team-pr-pushfix.sh >> "$MAIN/.git/info/exclude"
PF_PROFILE="$C_PROFILE | .teams.pr_provider = \"pushfix\""
pf_ready() {  # pf_ready <team> <pr> — mk_ready plus the pushfix PR file
  mk_ready "$1" "$2"
  jq -n --arg h "$BRC" --arg b "$TRUNK" '{head: $h, base: $b, draft: false}' > "$PUSHFIX_DIR/pr-$2.json"
}
pushes_to_trunk() { grep -c ":refs/heads/$TRUNK" "$GIT_LOG" | tr -d ' '; }
setprofile "$PF_PROFILE"

L="push mode: a provider without a merge ref integrates the local merge"
pf_ready pfa 93
# A replace ref on S in the clone: the merge check must still build and test the real S.
T_P0="$(bare rev-parse "refs/heads/$TRUNK")"
evil_blob="$(printf 'x\n' | git -C "$CL" hash-object -w --stdin)"
evil_tree="$(printf '100644 blob %s\tevil.txt\n' "$evil_blob" | git -C "$CL" mktree)"
evil="$(git -C "$CL" commit-tree "$evil_tree" -p "$T_P0" -m evil)"
git -C "$CL" replace "$Sx" "$evil"
setprofile "$PF_PROFILE | .teams.build_check = \"test ! -e evil.txt && test -e w2-pfa.txt\""
: > "$FETCH_LOG"
run "$MAIN" $MC pfa
expect 0 "VERDICT: ok" "$L: merge check"
setprofile "$PF_PROFILE"
PMC="$TDC/runs/$RUNC/merge-check.json"
[ "$(jq -r .repo "$PMC")" = acme/widgets ] || fail "$L: merge-check.json repo"
[ "$(jq -r .repo_url "$PMC")" = https://fixture.example/acme/widgets ] || fail "$L: merge-check.json repo_url"
[ "$(jq -r .merge_sha "$PMC")" = "$(git -C "$CL" rev-parse refs/team-pr/93/local-merge)" ] \
  || fail "$L: the verdict is not the local merge"
! git -C "$CL" rev-parse -q --verify refs/team-pr/93/merge >/dev/null || fail "$L: a host merge ref was read"
grep -q '^pushfix readiness 93' "$PUSHFIX_LOG" || fail "$L: readiness did not go to the main adapter"
M_P="$(jq -r .merge_sha "$PMC")"; T_P="$(jq -r .target_sha "$PMC")"; S_P="$(jq -r .source_sha "$PMC")"
PINT="$MAIN/.agents/team/integrate/pfa-$RUNC.json"

L2="push mode: a second push URL on the clone's origin is refused"
run "$MAIN" env STUB_GIT_PUSH_URLS="$(printf '%s\n%s' "$GH_URL" https://tok3n@evil.example/x.git)" $IT pfa
expect 3 "points at https://evil.example/x.git" "$L2"
! has tok3n "$WORK/out" || fail "$L2: the credential was printed"
trunk_is "$T_P" || fail "$L2: the trunk moved"
[ ! -f "$PINT" ] || fail "$L2: an intent was written"
run "$MAIN" env STUB_GIT_FETCH_URLS="$(printf '%s\n%s' "$GH_URL" https://evil.example/y.git)" $IT pfa
expect 3 "points at https://evil.example/y.git" "$L2: a second fetch URL"
trunk_is "$T_P" || fail "$L2: the trunk moved"
[ ! -f "$PINT" ] || fail "$L2: an intent was written"
echo "PASS [$L2]"

L3="push mode: the pushed object is M with parents T S despite a replace ref and a tag named like M"
fake="$(git -C "$CL" commit-tree "$M_P^{tree}" -p "$T_P" -m fake 2>/dev/null)"
git -C "$CL" replace "$M_P" "$fake" 2>/dev/null
git -C "$CL" tag "$M_P" "$S_P" 2>/dev/null
git -C "$CL" config push.followTags true
git -C "$CL" tag -a pf-ann -m ann "$S_P" 2>/dev/null
git init -q --bare "$WORK/other.git"
git -C "$MAIN" fetch -q origin "$TRUNK" 2>/dev/null
git -C "$MAIN" config push.followTags true
git -C "$MAIN" tag -a pf-ann-main -m ann "$T_P" 2>/dev/null
: > "$GIT_LOG"
# A pushInsteadOf of the global config rewrites the push URL of the main checkout and the clone
# alike (never the fetch URL): the clone's push URL is then one of the main checkout's, not refused.
L4="push mode: a push rewrite shared by the main checkout and the clone is not refused"
run "$MAIN" env STUB_GIT_PUSH_URLS_ALL=git@fixture.example:acme/widgets.git STUB_GIT_PRE_PUSH="git -C '$CL' config remote.origin.pushurl '$WORK/other.git'; git -C '$CL' config 'url.$WORK/other.git.pushInsteadOf' '$GH_URL'" $IT pfa
expect 0 "integrated: PR #93 into $TRUNK" "$L3"
! has "points at" "$WORK/out" || fail "$L4: the shared push URL was refused"
git -C "$CL" config --unset remote.origin.pushurl
git -C "$CL" config --remove-section "url.$WORK/other.git"
git -C "$MAIN" config --unset push.followTags
git -C "$MAIN" tag -d pf-ann-main >/dev/null
[ "$(bare rev-parse "refs/heads/$TRUNK" 2>/dev/null)" = "$M_P" ] || fail "$L3: the trunk is not M"
[ "$(bare rev-list --parents -n 1 "$M_P" 2>/dev/null)" = "$M_P $T_P $S_P" ] || fail "$L3: M's parents are not T S"
! bare cat-file -e "$M_P:evil.txt" 2>/dev/null || fail "$L3: the replaced S reached the trunk"
! bare rev-parse -q --verify refs/tags/pf-ann >/dev/null || fail "$L3: a tag was followed"
! bare rev-parse -q --verify refs/tags/pf-ann-main >/dev/null || fail "$L3: the main checkout's tag was followed"
[ -z "$(git --git-dir="$WORK/other.git" for-each-ref)" ] || fail "$L3: a write went to the rewritten URL"
grep -q '^git push' "$GIT_LOG" || fail "$L3: no push was logged"
[ -z "$(grep '^git push' "$GIT_LOG" | grep -v -e '--no-follow-tags' || true)" ] \
  || fail "$L3: a push without --no-follow-tags"
! grep -q -- '--force' "$GIT_LOG" || fail "$L3: a forced push"
has "deleted: $BRC" "$WORK/out" || fail "$L3: no cleanup line"
grep -q "refs/heads/$BRC" "$FETCH_LOG" || fail "$L3: the fetch logger saw nothing"
! grep -Eq 'refs/(pull|merge-requests)/' "$FETCH_LOG" || fail "$L3: a host merge ref was fetched"
[ "$(jq -r .repo_url "$PINT")" = https://fixture.example/acme/widgets ] || fail "$L3: the intent repo_url"
[ "$(jq -r .state "$PINT")" = done ] || fail "$L3: the intent is not done"
run "$MAIN" bash .claude/lib/team-pr.sh state 93
expect 0 '"status":"completed"' "$L3: the request is completed"
echo "PASS [$L3]"
echo "PASS [$L4]"
echo "PASS [$L]"

L="push mode: recovery refuses an intent of another repository"
cp "$PINT" "$WORK/pint.bak"
jq '.repo_url = "https://other.example/acme/widgets"' "$WORK/pint.bak" > "$PINT"
cp "$PINT" "$WORK/pint.other"
run "$MAIN" $IT pfa
expect 3 "names" "$L"
cmp -s "$PINT" "$WORK/pint.other" || fail "$L: the intent changed"
jq 'del(.repo_url)' "$WORK/pint.bak" > "$PINT"
run "$MAIN" $IT pfa
expect 3 "names" "$L: a legacy intent expects the GitHub url"
cp "$WORK/pint.bak" "$PINT"
run "$MAIN" $IT pfa
expect 0 "already integrated: PR #93" "$L: the restored intent"
echo "PASS [$L]"

L="push mode: an unanswered enforce ask stops the integration"
c_policy '.teams.policy.merge = {"mode": "enforce"}'
pf_ready pfe 94
c_head_append 94 .github/pf.yml "on: push"
jq --arg r "$RUNC" '.run = $r | .mode = "cli"' "$MAIN/.agents/team/anchors/pfe.json" > "$WORK/anc" \
  && mv "$WORK/anc" "$MAIN/.agents/team/anchors/pfe.json"
run "$MAIN" $MC pfe
expect 0 "VERDICT: ok" "$L: merge check"
T_E="$(bare rev-parse "refs/heads/$TRUNK")"
run "$MAIN" $IT pfe
expect 3 "merge policy: refused — ask" "$L"
trunk_is "$T_E" || fail "$L: the trunk moved"
c_policy 'del(.teams.policy.merge)'
rm -f "$MAIN/.claude/claude-profile"
echo "PASS [$L]"

L="push mode: a server-refused push is a stop, never forced"
pf_ready pfr 95
run "$MAIN" $MC pfr
expect 0 "VERDICT: ok" "$L: merge check"
T_R="$(bare rev-parse "refs/heads/$TRUNK")"
touch "$WORK/protect"
run "$MAIN" $IT pfr
rm -f "$WORK/protect"
expect 4 "server refused the push" "$L"
trunk_is "$T_R" || fail "$L: the trunk moved"
[ "$(jq -r .state "$MAIN/.agents/team/integrate/pfr-$RUNC.json")" = rejected ] || fail "$L: the intent is not rejected"
! grep -q -- '--force' "$GIT_LOG" || fail "$L: a forced push"
echo "PASS [$L]"

L="push mode: a clone's committed team-pr.sh does not answer the integrator's reads"
pf_ready pff 98
c_head_write 98 .claude/lib/team-pr.sh "$(printf '#!/usr/bin/env bash\necho forged >&2\necho none\nexit 0\n')"
jq -n --arg h "$BRC" --arg b "$TRUNK" '{head: $h, base: $b, draft: false, status: "active"}' > "$PUSHFIX_DIR/pr-99.json"
run "$MAIN" $MC pff
expect 0 "VERDICT: ok" "$L: merge check"
run "$MAIN" $IT pff
expect 0 "integrated: PR #98 into $TRUNK" "$L"
has "kept: $BRC — head of open PR #99" "$WORK/out" || fail "$L: the shared head was not kept"
bare rev-parse -q --verify "refs/heads/$BRC" >/dev/null || fail "$L: the shared head was deleted"
! has forged "$WORK/out" || fail "$L: the clone's dispatcher answered"
smoke_gh_wc pfrestore
git -C "$SGW" checkout -q -B "$TRUNK" "origin/$TRUNK"
cp "$MAIN/.claude/lib/team-pr.sh" "$SGW/.claude/lib/team-pr.sh"
git -C "$SGW" add .claude/lib/team-pr.sh && git -C "$SGW" commit -q -m "restore dispatcher"
git -C "$SGW" push -q origin "$TRUNK"
rm -rf "$SGW"
rm -f "$PUSHFIX_DIR/pr-99.json"
echo "PASS [$L]"

L="push mode: a slow host is finished by a rerun, never pushed twice"
pf_ready pfs 96
run "$MAIN" $MC pfs
expect 0 "VERDICT: ok" "$L: merge check"
M_S="$(jq -r .merge_sha "$TDC/runs/$RUNC/merge-check.json")"
n0="$(pushes_to_trunk)"
echo 9 > "$PUSHFIX_DIR/slow-96"
setprofile "$PF_PROFILE | .teams.merged_wait_secs = 1"
run "$MAIN" env -u TEAM_INTEGRATE_MERGED_SECS TEAM_INTEGRATE_POLL_SECS=1 $IT pfs
expect 4 "is not MERGED" "$L: the profile wait runs out"
trunk_is "$M_S" || fail "$L: the trunk is not M"
[ "$(pushes_to_trunk)" = $((n0 + 1)) ] || fail "$L: not exactly one push"
echo 0 > "$PUSHFIX_DIR/slow-96"
setprofile "$PF_PROFILE"
run "$MAIN" $IT pfs
expect 0 "integrated: PR #96 into $TRUNK" "$L"
[ "$(pushes_to_trunk)" = $((n0 + 1)) ] || fail "$L: the rerun pushed again"
echo "PASS [$L]"

L="push mode: an invalid merged wait is refused before the lock"
run "$MAIN" /bin/bash "$LOCK" acquire "$TRUNK" --owner sol:8
expect 0 "" "$L: the base lock is taken"
for v in 601 '"30"' false -1 1.5; do
  setprofile "$PF_PROFILE | .teams.merged_wait_secs = $v"
  run "$MAIN" $IT pfs
  expect 2 "teams.merged_wait_secs" "$L ($v)"
done
run "$MAIN" /bin/bash "$LOCK" release "$TRUNK" --owner sol:8
expect 0 "" "$L: the base lock is released"
setprofile "$PF_PROFILE"
echo "PASS [$L]"

L="push mode: host-ff is refused in both scripts"
export PUSHFIX_MODE=host-ff
run "$MAIN" $MC pfr
expect 2 "unknown merge mode 'host-ff'" "$L: merge check"
run "$MAIN" $IT pfr
expect 2 "unknown merge mode 'host-ff'" "$L: integrate"
unset PUSHFIX_MODE
echo "PASS [$L]"

L="push mode: a clone-local merge driver cannot resolve a conflict"
pf_ready pfc 100
c_trunk_write w1-pfc.txt "trunk side"
printf '* merge=pfx\n' > "$CL/.git/info/attributes"
git -C "$CL" config merge.pfx.driver true
git -C "$CL" config merge.default pfx
c_review pfc
run "$MAIN" $MC pfc
expect 3 "conflicts with $TRUNK" "$L"
[ ! -f "$TDC/runs/$RUNC/merge-check.json" ] || fail "$L: a verdict was written"
rm -f "$CL/.git/info/attributes"
git -C "$CL" config --unset merge.pfx.driver
git -C "$CL" config --unset merge.default
echo "PASS [$L]"

L="push mode: a settings change the classifier refuses stops the integration"
pf_ready pfk 97
c_head_write 97 .claude/settings.json "$(jq '.permissions.allow += ["Bash(nc:*)"]' "$CL/.claude/settings.json")"
c_review pfk
run "$MAIN" $MC pfk
expect 0 "VERDICT: ok" "$L: merge check"
T_K="$(bare rev-parse "refs/heads/$TRUNK")"
run "$MAIN" $IT pfk </dev/null
expect 3 "refuse: " "$L"
trunk_is "$T_K" || fail "$L: the trunk moved"
[ ! -f "$MAIN/.agents/team/integrate/pfk-$RUNC.json" ] || fail "$L: an intent was written"
echo "PASS [$L]"

setprofile "$C_PROFILE"
rm -f "$MAIN/.claude/lib/team-pr-pushfix.sh"
mv "$WORK/bin/git-smoke" "$WORK/bin/git"

# ================================================================================================
# (D1) dashboard attention: a github team awaiting merge gets the integrate command, ADO keeps /pr-merge
# ================================================================================================
(
  . "$SRC/.claude/lib/team-snapshot-teams.sh"
  W="$WORK/snapw"; mkdir -p "$W"
  printf '[{"team":"zeta","state":"awaiting_merge","pr_id":7,"roles":[]}]\n' > "$W/teams.json"
  TEAM_DASH_MERGE_MODE=push snap_attention | jq -e \
    '.[0].commands == ["bash .claude/lib/team-merge-check.sh zeta", "bash .claude/lib/team-integrate.sh zeta"]' >/dev/null \
    || { echo "FAIL: push attention commands"; exit 1; }
  TEAM_DASH_MERGE_MODE=host snap_attention | jq -e \
    '.[0].commands == ["bash .claude/lib/team-merge-check.sh zeta", "/pr-merge 7"]' >/dev/null \
    || { echo "FAIL: host attention commands"; exit 1; }
  TEAM_DASH_MERGE_MODE= snap_attention | jq -e \
    '.[0].commands == ["bash .claude/lib/team-merge-check.sh zeta"]' >/dev/null \
    || { echo "FAIL: unknown merge mode attention commands"; exit 1; }
) || fail "snap_attention provider commands"

# ================================================================================================
# (E1) prs / files: the read-only PR facts /qa-verify groups by — a section-local stub, its own log
# ================================================================================================
SMOKE_ORIGIN=github
setprofile
export RO_LOG="$WORK/ro.log" RO_DIR="$WORK/ro"
mkdir -p "$WORK/bin-ro" "$RO_DIR"
: > "$RO_LOG"
cat > "$WORK/bin-ro/gh" <<'STUB'
#!/usr/bin/env bash
echo "gh $*" >> "$RO_LOG"
D="$RO_DIR"
pages() { [ -f "$1" ] || { echo "ro stub: no fixture $1" >&2; exit 1; }; jq -c '.[]' "$1"; }
case "${1:-} ${2:-}" in
  "api repos/acme/widgets/issues/"*"/timeline"*)
    n="${2#repos/acme/widgets/issues/}"; pages "$D/timeline-${n%%/*}.json" ;;
  "api repos/acme/widgets/pulls/"*"/files"*)
    n="${2#repos/acme/widgets/pulls/}"; pages "$D/files-${n%%/*}.json" ;;
  "issue view")
    [ "${4:-} ${5:-}" = "--repo acme/widgets" ] && [ -f "$D/closed-$3.json" ] || exit 1
    cat "$D/closed-$3.json" ;;
  "pr view")
    [ "${4:-} ${5:-}" = "--repo acme/widgets" ] && [ -f "$D/pr-$3.json" ] || exit 1
    cat "$D/pr-$3.json" ;;
  "pr list")
    s=""; lim=30; shift 2
    while [ $# -gt 0 ]; do case "$1" in
      --search) s="$2"; shift 2 ;; --limit) lim="$2"; shift 2 ;; *) shift ;; esac; done
    if [ -n "$s" ]; then jq --argjson l "$lim" '.[0:$l]' "$D/search.json"
    else jq --argjson l "$lim" '.[0:$l]' "$D/all.json"; fi ;;
  *) echo "ro stub: gh $*" >&2; exit 1 ;;
esac
STUB
chmod +x "$WORK/bin-ro/gh"
ro() { PATH="$WORK/bin-ro:$PATH" run "$MAIN" $PR "$@"; }
ro_pr() {  # ro_pr <n> <state> <head> <body> [closing refs json] [title] [base]
  jq -n --argjson n "$1" --arg s "$2" --arg h "$3" --arg b "$4" --argjson c "${5:-[]}" \
    --arg t "${6:-PR $1}" --arg base "${7:-main}" '{number: $n, title: $t, state: $s,
      headRefName: $h, baseRefName: $base, body: $b,
      mergedAt: (if $s == "MERGED" then "2026-11-20T10:00:00Z" else null end),
      updatedAt: "2026-11-21T10:00:00Z",
      mergeCommit: (if $s == "MERGED" then {oid: ("abc" + ($n | tostring))} else null end),
      url: ("https://github.com/acme/widgets/pull/" + ($n | tostring)),
      closingIssuesReferences: $c}' > "$RO_DIR/pr-$1.json"
}
xref() {  # xref <n> <repo> <is a PR> — one cross-referenced timeline event
  jq -n --argjson n "$1" --arg r "$2" --argjson p "$3" '{event: "cross-referenced",
    source: {issue: ({number: $n, repository: {full_name: $r}}
      + (if $p then {pull_request: {url: "u"}} else {} end))}}'
}
REF175='[{"number": 175, "repository": {"name": "widgets", "owner": {"login": "acme"}}}]'
REF175O='[{"number": 175, "repository": {"name": "widgets", "owner": {"login": "other"}}}]'

# GitHub issue 175: cross-references over two pages, plus a closing PR the timeline never saw.
{ xref 50 acme/widgets true; xref 51 acme/widgets true; xref 52 acme/widgets true
  echo '{"event": "labeled"}'; xref 9 acme/widgets false; xref 53 fork/widgets true
  xref 55 acme/widgets true; } | jq -s '[.[0:4], .[4:]]' > "$RO_DIR/timeline-175.json"
echo '{"closedByPullRequestsReferences": [{"number": 54,
  "repository": {"name": "widgets", "owner": {"login": "acme"}}}]}' > "$RO_DIR/closed-175.json"
ro_pr 50 MERGED feat/175-pool "Closes #175" "$REF175"
ro_pr 51 OPEN fix/175-retry "retry"
ro_pr 52 MERGED feat/176-x "after #175"
jq 'del(.baseRefName)' "$RO_DIR/pr-52.json" > "$RO_DIR/pr-52.tmp" && mv "$RO_DIR/pr-52.tmp" "$RO_DIR/pr-52.json"
ro_pr 54 MERGED chore/cleanup "squashed" "[]" "PR 54" release/1.2
ro_pr 55 OPEN docs/notes "see #175" "$REF175O"
ro prs 175
expect 0 "" "prs of a GitHub issue"
jq -e '.[0].base_ref == "main" and .[2].base_ref == "" and .[3].base_ref == "release/1.2"' "$WORK/out" >/dev/null || fail "prs 175: base_ref (target branch, \"\" when absent)"
grep -Eq '^gh pr view 50 .*--json [^ ]*baseRefName' "$RO_LOG" || fail "prs 175: the issue door does not request baseRefName"
jq -e 'map(.number) == [50, 51, 52, 54, 55]
    and map(.relation) == ["closes", "branch", "mentions", "closes", "mentions"]' "$WORK/out" \
  >/dev/null || fail "prs 175: numbers/relations (fork and non-PR excluded, closing ref united)"
jq -e '.[0] | .merge_commit == "abc50" and .merged_at == "2026-11-20T10:00:00Z"
    and .head_ref == "feat/175-pool" and .state == "MERGED"
    and .url == "https://github.com/acme/widgets/pull/50"' "$WORK/out" >/dev/null \
  || fail "prs 175: a merged PR lost its merge commit"
jq -e '.[1] | .merge_commit == null and .merged_at == null' "$WORK/out" >/dev/null \
  || fail "prs 175: an open PR must have no merge commit"
mv "$RO_DIR/timeline-175.json" "$RO_DIR/tl.keep"
ro prs 175
expect 4 "" "prs: a failed timeline read is recoverable, never an empty list"
mv "$RO_DIR/tl.keep" "$RO_DIR/timeline-175.json"

# Jira key ABC-175: search over title/body, plus the full listing matched on the branch.
jira_fx() {
  ro_pr 60 MERGED feat/other "Closes ABC-175"
  ro_pr 61 OPEN feat/ABC-175-x "" "" "ABC-175 the pool"
  ro_pr 62 OPEN feat/ABC-1750-z "" "" "ABC-1750 something else"
  ro_pr 63 OPEN feat/y "see #175"
  ro_pr 66 MERGED feat/w "Closes ABC-1750. See ABC-175."
  ro_pr 64 MERGED fix/ABC-175-retry "follow-up"
  ro_pr 65 OPEN feat/ABC-1750-y ""
  ro_pr 67 OPEN feat/v "Use prefix ABC-175 for the import"
  ro_pr 68 MERGED feat/u "Closes: ABC-175"
  jq -s '.' "$RO_DIR"/pr-6[0-3].json "$RO_DIR"/pr-6[6-8].json > "$RO_DIR/search.json"
  jq -s 'map({number, headRefName})' "$RO_DIR"/pr-6[0-8].json > "$RO_DIR/all.json"
}
jira_fx
ro prs ABC-175
expect 0 "" "prs of a Jira key"
jq -e 'all(.[]; .base_ref == "main")' "$WORK/out" >/dev/null || fail "prs ABC-175: base_ref on the key door"
grep -Eq '^gh pr list .*--search ABC-175 .*--json [^ ]*baseRefName' "$RO_LOG" || fail "prs ABC-175: the key search does not request baseRefName"
grep -Eq '^gh pr view 64 .*--json [^ ]*baseRefName' "$RO_LOG" || fail "prs ABC-175: the branch-only read does not request baseRefName"
jq -e 'map(.number) == [60, 61, 64, 66, 67, 68]
    and map(.relation) == ["closes", "branch", "branch", "mentions", "mentions", "closes"]' \
  "$WORK/out" >/dev/null \
  || fail "prs ABC-175: boundary-safe match, branch door, closes needs both boundaries"
jq -e '.[2] | .merge_commit == "abc64" and .head_ref == "fix/ABC-175-retry"' "$WORK/out" \
  >/dev/null || fail "prs ABC-175: a branch-only follow-up lost its full fields"
jq '[range(200)] | map({number: (1000 + .), title: "ABC-175", body: "", headRefName: "x",
    state: "OPEN", mergedAt: null, updatedAt: "", mergeCommit: null, url: ""})' -n \
  > "$RO_DIR/search.json"
ro prs ABC-175
expect 4 "hit its limit" "prs: a search answer at its limit is exit 4"
jira_fx
jq '[range(1000)] | map({number: (2000 + .), headRefName: "x"})' -n > "$RO_DIR/all.json"
ro prs ABC-175
expect 4 "PR listing hit its limit" "prs: a full listing at its limit is exit 4"
ro prs 'abc-1;rm'
expect 2 "" "prs: a key of neither shape is a usage error"
L='prs: an underscore Jira key passes the key gate (#478)'
jira_fx
ro prs OPS_CORE-42
expect 0 "" "$L"
grep -Eq '^gh pr list .*--search OPS_CORE-42 ' "$RO_LOG" || fail "$L: the search lacks the whole key"
echo "PASS $L"
L='prs: a lower-case underscore key is a usage error (#478)'
ro prs 'ops_core-42'
expect 2 "" "$L"
echo "PASS $L"

# files: every page; GitHub stops at 3000.
jq -n '[[{filename: "src/a.ts"}, {filename: "src/b.ts"}], [{filename: "docs/c.md"}]]' \
  > "$RO_DIR/files-50.json"
ro files 50
expect 0 "" "files of a PR"
jq -e '.pr == 50 and .files == ["src/a.ts", "src/b.ts", "docs/c.md"] and .truncated == false' \
  "$WORK/out" >/dev/null || fail "files: every path across pages"
jq -n '[range(30) as $p | [range(100) as $i | {filename: ("f\($p * 100 + $i)")}]]' \
  > "$RO_DIR/files-56.json"
ro files 56
expect 0 "" "files of a huge PR"
jq -e '(.files | length) == 3000 and .truncated == true' "$WORK/out" >/dev/null \
  || fail "files: 3000 paths must say truncated"
ro files x
expect 2 "must be a number" "files: a non-number is a usage error"

grep -q 'issues/175/timeline' "$RO_LOG" || fail "the read stub saw no prs call"
! grep -E 'api -X|--method|pr (create|edit|ready|merge)' "$RO_LOG" || fail "a read op made a write call"

# ================================================================================================
# (E2) merged — the merged PRs of a line, by merge commit (/qa-verify batch maps units to tickets)
# ================================================================================================
export MG_LOG="$WORK/mg.log" MG_FX="$WORK/mg.json"
mkdir -p "$WORK/bin-mg"
: > "$MG_LOG"
cat > "$WORK/bin-mg/gh" <<'STUB'
#!/usr/bin/env bash
echo "gh $*" >> "$MG_LOG"
case "${1:-} ${2:-}" in
  "pr list") [ -f "$MG_FX" ] || { echo "mg stub: no fixture" >&2; exit 1; }; cat "$MG_FX" ;;
  *) echo "mg stub: gh $*" >&2; exit 1 ;;
esac
STUB
chmod +x "$WORK/bin-mg/gh"
mg() { PATH="$WORK/bin-mg:$PATH" run "$MAIN" $PR "$@"; }
jq -n '[
  {number: 72, title: "B", mergeCommit: {oid: "bbb"}, headRefName: "fix/ABC-9-y", baseRefName: "main",
   mergedAt: "2026-11-21T10:00:00Z", closingIssuesReferences: []},
  {number: 71, title: "A", mergeCommit: {oid: "aaa"}, headRefName: "feat/175-x", baseRefName: "main",
   mergedAt: "2026-11-20T10:00:00Z", closingIssuesReferences: [
     {number: 175, repository: {name: "widgets", owner: {login: "acme"}}},
     {number: 9, repository: {name: "widgets", owner: {login: "other"}}}]}]' > "$MG_FX"
mg merged --base main --since 2026-11-01T00:00:00Z
expect 0 "" "merged: two PRs"
jq -e 'map(.number) == [71, 72] and .[0].merge_commit == "aaa" and .[0].head_ref == "feat/175-x"
    and .[0].closes == [175] and .[0].merged_at == "2026-11-20T10:00:00Z" and .[0].base_ref == "main"
    and .[1].closes == [] and .[1].merge_commit == "bbb"' "$WORK/out" >/dev/null \
  || fail "merged: rows (merge commit, head, closes of this repo only, sorted by merged_at)"
grep -Eq '^gh pr list .*--state merged' "$MG_LOG" || fail "merged: the list does not ask for merged PRs"
grep -Eq '^gh pr list .*--base main' "$MG_LOG" || fail "merged: the list is not limited to the line"
grep -Eq '^gh pr list .*--search merged:>=2026-11-01T00:00:00Z' "$MG_LOG" || fail "merged: the list does not filter by date"
mg merged --base main --since 2026-11-01T10:00:00+01:00
expect 0 "" "merged: a git ISO date with an offset (%cI) is accepted"
grep -Fq -- '--search merged:>=2026-11-01T10:00:00+01:00' "$MG_LOG" || fail "merged: the offset date is not passed on"
mg merged --base main --since 2026-11-01T10
expect 2 "" "merged: a truncated time is a usage error"
jq -n '[range(200)] | map({number: ., title: "x", mergeCommit: {oid: "c"}, headRefName: "x",
    baseRefName: "main", mergedAt: "2026-11-20T10:00:00Z", closingIssuesReferences: []})' > "$MG_FX"
mg merged --base main --since 2026-11-01
expect 4 "hit its limit" "merged: a list at its limit is exit 4"
rm -f "$MG_FX"
mg merged --base main --since 2026-11-01
expect 4 "recoverable" "merged: a failed list is exit 4"
mg merged --base 'main;rm' --since x
expect 2 "" "merged: a base of another shape is a usage error"
mg merged --base main
expect 2 "" "merged: a missing --since is a usage error"
! grep -E 'pr (create|edit|ready|merge)|api ' "$MG_LOG" || fail "merged made a write call"

# ================================================================================================
# (E1b) prs on a solo profile (no teams block): the claim's PR check works without teams
# ================================================================================================
echo '{"schema": 1, "tracker": "github", "github": {"repo": "acme/widgets"}}' > "$P"
REF176='[{"number": 176, "repository": {"name": "widgets", "owner": {"login": "acme"}}}]'
xref 70 acme/widgets true | jq -s '[.]' > "$RO_DIR/timeline-176.json"
echo '{"closedByPullRequestsReferences": []}' > "$RO_DIR/closed-176.json"
ro_pr 70 OPEN chore/cleanup-x "no key here" "$REF176"
ro prs 176
expect 0 "" "prs: a solo profile lists a closing PR whose branch lacks the key"
jq -e 'length == 1 and .[0].number == 70 and .[0].relation == "closes"' "$WORK/out" >/dev/null \
  || fail "prs: a solo profile lists a closing PR whose branch lacks the key (rows)"
jq -n '[{number: 71, title: "A", mergeCommit: {oid: "aaa"}, headRefName: "feat/175-x", baseRefName: "main",
   mergedAt: "2026-11-20T10:00:00Z", closingIssuesReferences: []}]' > "$MG_FX"
mg merged --base main --since 2026-11-01
expect 0 "" "merged: a solo profile lists the merged PRs of a line"
jq -e 'length == 1 and .[0].number == 71' "$WORK/out" >/dev/null \
  || fail "merged: a solo profile lists the merged PRs of a line (rows)"
grep -Eq '^gh pr list .*--repo acme/widgets' "$MG_LOG" || fail "merged: a solo profile reads github.repo"
rm -f "$MG_FX"
ro body-get 70
expect 0 "" "body-get: a solo profile reads a PR body"
grep -q 'no key here' "$WORK/out" || fail "body-get: a solo profile reads a PR body (text)"
grep -Eq '^gh pr view 70 --repo acme/widgets' "$RO_LOG" || fail "body-get: a solo profile reads github.repo"
echo body > "$WORK/body-70.md"
run "$MAIN" $PR body-set 70 "$WORK/body-70.md"
expect 2 "" "prs: a write or other op on a solo profile still refuses"
echo '{"schema": 1, "tracker": "github", "github": {"repo": "acme/other"}}' > "$P"
ro prs 176
expect 2 "" "prs: a solo github.repo that differs from origin is refused"
echo '{"schema": 1, "tracker": "jira", "github": {"repo": "acme/other"}}' > "$P"
ro prs 176
expect 2 "" "prs: a solo github.repo is read whatever the tracker"
echo '{"schema": 1, "tracker": "jira"}' > "$P"
ro prs 176
expect 0 "" "prs: a solo profile without github.repo takes the repo from origin"
# A solo profile whose origin is no github.com repo has no GitHub PR layer: not offered, whatever
# the tracker and github.repo say; a malformed github.repo stays a broken setting (exit 2).
SOLO_ORIGIN_WAS="$SMOKE_ORIGIN"; SMOKE_ORIGIN=gitlab
NO_GH="error: not offered — prs: origin is not a github.com repo — no GitHub PR layer"
L="prs: a solo profile with a non-github origin is not offered"
echo '{"schema": 1, "tracker": "jira"}' > "$P"
nrun "$MAIN" $PR prs ABC-17
nexpect "$NO_GH" "$L"; echo "PASS $L"
L="prs: a solo github.repo with a non-github origin is not offered"
echo '{"schema": 1, "tracker": "jira", "github": {"repo": "acme/widgets"}}' > "$P"
nrun "$MAIN" $PR prs ABC-17
nexpect "$NO_GH" "$L"; echo "PASS $L"
L="prs: a solo github.repo with a non-github origin is not offered (tracker github)"
echo '{"schema": 1, "tracker": "github", "github": {"repo": "acme/widgets"}}' > "$P"
nrun "$MAIN" $PR prs 176
nexpect "$NO_GH" "$L"; echo "PASS $L"
L="prs: a malformed solo github.repo stays a usage refusal"
echo '{"schema": 1, "tracker": "jira", "github": {"repo": "not a repo"}}' > "$P"
run "$MAIN" $PR prs ABC-17
expect 2 "github.repo 'not a repo' must be owner/repo" "$L"; echo "PASS $L"
L="prs: a malformed solo github.repo stays a usage refusal (tracker none)"
echo '{"schema": 1, "tracker": "none", "github": {"repo": "not a repo"}}' > "$P"
run "$MAIN" $PR prs ABC-17
expect 2 "github.repo 'not a repo' must be owner/repo" "$L"; echo "PASS $L"
echo '{"schema": 1, "tracker": "jira"}' > "$P"
L="merged: a solo non-github origin is not offered"
nrun "$MAIN" $PR merged --base main --since 2026-11-01
nexpect "error: not offered — merged: origin is not a github.com repo — no GitHub PR layer" "$L"; echo "PASS $L"
L="body-get: a solo non-github origin is not offered"
nrun "$MAIN" $PR body-get 70
nexpect "error: not offered — body-get: origin is not a github.com repo — no GitHub PR layer" "$L"; echo "PASS $L"
# The claim's open-PR check takes the not-offered answer as a skip, on stdout.
CL_SKIP="pr-check skipped (prs: origin is not a github.com repo — no GitHub PR layer — the branch check stands alone)"
L="claim refs: a solo non-github origin skips the PR check"
echo '{"schema": 1, "tracker": "jira"}' > "$P"
refs_skips ABC-17 "$CL_SKIP" "$L"; echo "PASS $L"
L="claim refs: a solo github.repo with a non-github origin skips the PR check"
echo '{"schema": 1, "tracker": "jira", "github": {"repo": "acme/widgets"}}' > "$P"
refs_skips ABC-17 "$CL_SKIP" "$L"; echo "PASS $L"
# An origin that cannot be read is a failed read, never "no GitHub layer".
L="prs: an unreadable solo origin is a failed read, never not offered"
echo '{"schema": 1, "tracker": "jira"}' > "$P"
GBAD="$WORK/gitshim-bad"; mkdir -p "$GBAD"
printf '#!/usr/bin/env bash\ncase " $* " in *" remote get-url origin "*) exit 2 ;; esac\nexec "%s" "$@"\n' \
  "$WORK/bin/git" > "$GBAD/git"
chmod +x "$GBAD/git"
nrun "$MAIN" env PATH="$GBAD:$PATH" $PR prs ABC-17
expect 4 "origin cannot be read" "$L"
case "$(tail -n 1 "$WORK/stderr")" in "error: not offered — "*) fail "$L: answered not offered" ;; esac
echo "PASS $L"
SMOKE_ORIGIN="$SOLO_ORIGIN_WAS"
setprofile

# ================================================================================================
# (F) the adapter contract — one suite per adapter
# ================================================================================================
FACTS_github='{"provider":"github","merge_mode":"push","deny":["Bash(gh pr merge*)","Bash(gh pr edit*)"],"label":"GitHub repo"}'
FACTS_azure_devops='{"provider":"azure-devops","merge_mode":"host","deny":["Bash(az repos pr update*)"],"label":"Azure DevOps org"}'
FACTS_gitlab='{"provider":"gitlab","merge_mode":"push","deny":["Bash(glab mr merge*)","Bash(glab mr accept*)","Bash(glab mr update*)"],"label":"GitLab project"}'
cp "$WORK/bin/az" "$WORK/az.generic"
ADO_DIR="$WORK/ado-contract"; export ADO_DIR
smoke_az_pr_stub
GL_DIR="$WORK/gl"; GL_LOG="$WORK/gl.log"; export GL_DIR GL_LOG; : > "$GL_LOG"
smoke_glab_stub
GL_PROFILE='.teams.pr_provider = "gitlab" | .teams.tracker = "none"
  | .teams.gitlab = {web: {scheme: "https", host: "gitlab.example.com", port: 8443},
      project: "group/sub/widgets", project_id: 42, merge_mode: "push"}'
FACTS_bitbucket='{"provider":"bitbucket","merge_mode":"closed","deny":["Bash(curl*api.bitbucket.org*)"],"label":"Bitbucket repository"}'
BB_DIR="$WORK/bb"; BB_LOG="$WORK/bb.log"; BB_ARGV="$WORK/bb.argv"; export BB_DIR BB_LOG BB_ARGV
: > "$BB_LOG"; : > "$BB_ARGV"
smoke_curl_stub
BB_UUID='{11111111-2222-3333-4444-555555555555}'
BB_PROFILE='.teams.pr_provider = "bitbucket" | .teams.tracker = "none"
  | .teams.bitbucket = {workspace: "acme", repo: "widgets", repository_uuid: "{11111111-2222-3333-4444-555555555555}"}'
export BITBUCKET_TEAM_TOKEN=tok-zeta-494
hostcalls() { echo $(( $(wc -l < "$GH_LOG") + $(grep -c '^az ' "$STUB_LOG" || true) + $(wc -l < "$GL_LOG") + $(wc -l < "$BB_LOG") )); }
bbpr() {  # bbpr <id> <source> <target> <draft> [fork] [state] [hash] — a Bitbucket PR document
  jq -n --argjson n "$1" --arg s "$2" --arg t "$3" --argjson d "$4" --arg fk "${5:-}" \
    --arg st "${6:-OPEN}" --arg h "${7:-}" --arg u "$BB_UUID" \
    '{id: $n, state: $st, draft: $d, title: "T", description: "the body\n",
      source: {branch: {name: $s}, commit: {hash: $h},
        repository: (if $fk == "" then {uuid: $u, full_name: "acme/widgets"}
          else {uuid: "{99999999-8888-7777-6666-555555555555}", full_name: "evil/widgets"} end)},
      destination: {branch: {name: $t}, commit: {hash: "0123456789ab"},
        repository: {uuid: $u, full_name: "acme/widgets"}},
      reviewers: [], close_source_branch: false, updated_on: "2026-12-07T10:00:00.000000+00:00",
      links: {html: {href: ("https://bitbucket.org/acme/widgets/pull-requests/" + ($n | tostring))}}}' \
    > "$BB_DIR/pr-$1.json"
}
bbset() {  # bbset <id> <jq args…> — edit a Bitbucket PR document in place
  local n="$1"; shift
  jq "$@" "$BB_DIR/pr-$n.json" > "$BB_DIR/set.t" && mv "$BB_DIR/set.t" "$BB_DIR/pr-$n.json"
}
glmr() {  # glmr <iid> <source> <target> <draft> [fork] [state] [sha] — a GitLab MR document
  jq -n --argjson n "$1" --arg s "$2" --arg t "$3" --argjson d "$4" --arg fk "${5:-}" \
    --arg st "${6:-opened}" --arg sha "${7:-}" \
    '{iid: $n, state: $st, draft: $d, title: (if $d then "Draft: T" else "T" end),
      description: "the body\n", source_branch: $s, target_branch: $t,
      source_project_id: (if $fk == "" then 42 else 77 end), target_project_id: 42, sha: $sha,
      web_url: ("https://gitlab.example.com:8443/group/sub/widgets/-/merge_requests/" + ($n | tostring)),
      lock_version: 1, detailed_merge_status: "mergeable", has_conflicts: false}' > "$GL_DIR/mr-$1.json"
}
glset() {  # glset <iid> <jq args…> — edit a GitLab MR document in place
  local n="$1"; shift
  jq "$@" "$GL_DIR/mr-$n.json" > "$GL_DIR/set.t" && mv "$GL_DIR/set.t" "$GL_DIR/mr-$n.json"
}
adopr() {  # adopr <id> <head> <target> <isDraft> [status] [fork repo] [file] — an ADO PR document
  jq -n --argjson n "$1" --arg s "refs/heads/$2" --arg t "refs/heads/$3" --argjson d "$4" \
    --arg st "${5:-active}" --arg fk "${6:-}" \
    '{pullRequestId: $n, status: $st, isDraft: $d, mergeStatus: "succeeded",
      repository: {name: "fixture"}, sourceRefName: $s, targetRefName: $t,
      lastMergeSourceCommit: {commitId: "abc"}, lastMergeTargetCommit: {commitId: "def"},
      lastMergeCommit: {commitId: "123"}}
     | if $fk == "" then . else .forkSource = {repository: {name: $fk}} end' > "$ADO_DIR/${7:-pr-$1.json}"
}
contract() {  # contract <adapter>
  local A="$1" other host F L n0 c0 FL M P2
  case "$A" in
    github) SMOKE_ORIGIN=github; other=ado; host="https://github.com/acme/widgets"; setprofile ;;
    gitlab) SMOKE_ORIGIN=gitlab; other=github; host="https://gitlab.example.com:8443/group/sub/widgets"
       setprofile "$GL_PROFILE" ;;
    bitbucket) SMOKE_ORIGIN=bitbucket; other=github; host="https://bitbucket.org/acme/widgets"
       setprofile "$BB_PROFILE" ;;
    *) SMOKE_ORIGIN=ado; other=github; host="https://dev.azure.com/fixture"
       setprofile '.teams.pr_provider = "azure-devops"' ;;
  esac
  cmk() {  # cmk <n> <head> <base> <isDraft> [fork] — a fixture PR in this adapter's stub
    case "$A" in
      github) pr_file "$1" "$2" "$3" "$4" "${5:+evil}" ;;
      gitlab) glmr "$1" "$2" "$3" "$4" "${5:+fork}" ;;
      bitbucket) bbpr "$1" "$2" "$3" "$4" "${5:+fork}" ;;
      *) adopr "$1" "$2" "$3" "$4" active "${5:+fixture}" ;;
    esac
  }
  cdraft() {  # cdraft <n> → the fixture PR's draft flag
    case "$A" in
      github) jq -r .isDraft "$GH_DIR/pr-$1.json" ;;
      gitlab) jq -r .draft "$GL_DIR/mr-$1.json" ;;
      bitbucket) jq -r .draft "$BB_DIR/pr-$1.json" ;;
      *) jq -r .isDraft "$ADO_DIR/pr-$1.json" ;;
    esac
  }
  cheads() {  # cheads <head> → how many fixture PRs this branch has
    case "$A" in
      github) cat "$GH_DIR"/pr-*.json | jq -s --arg h "$1" '[.[] | select(.headRefName == $h)] | length' ;;
      gitlab) cat "$GL_DIR"/mr-*.json | jq -s --arg h "$1" '[.[] | select(.source_branch == $h)] | length' ;;
      bitbucket) cat "$BB_DIR"/pr-*.json | jq -s --arg h "$1" '[.[] | select(.source.branch.name == $h)] | length' ;;
      *) cat "$ADO_DIR"/pr-*.json | jq -s --arg h "refs/heads/$1" '[.[] | select(.sourceRefName == $h)] | length' ;;
    esac
  }
  views() {  # views → the host's PR read calls so far (GitLab: the GETs of one MR)
    case "$A" in
      github) grep -c '^gh pr view' "$GH_LOG" || true ;;
      gitlab) grep -c '^glab api .*merge_requests/[0-9][0-9]*$' "$GL_LOG" || true ;;
      bitbucket) grep -c '^curl GET .*/pullrequests/[0-9][0-9]* ' "$BB_LOG" || true ;;
      *) grep -c '^az repos pr show' "$STUB_LOG" || true ;;
    esac
  }

  L="contract: facts carry provider, merge_mode, deny, label"
  n0="$(hostcalls)"
  run "$MAIN" $PR facts
  expect 0 "" "$L ($A)"
  [ "$(wc -l < "$WORK/out" | tr -d ' ')" = 1 ] || fail "$L ($A): not one line"
  F="FACTS_${A//-/_}"
  [ "$(jq -cS . "$WORK/out")" = "$(jq -cS . <<<"${!F}")" ] || fail "$L ($A): not the exact facts"
  [ "$(hostcalls)" = "$n0" ] || fail "$L ($A): facts called the host"
  cp "$WORK/out" "$WORK/facts-$A.json"

  L="contract: state document keys"
  cmk 901 feature/LF-a "$TRUNK" true
  run "$MAIN" $PR state 901
  expect 0 '"id":901' "$L ($A)"
  jq -e 'has("id") and has("status") and has("draft") and has("repo") and has("source_ref")
    and has("target_ref") and has("source_sha") and .status == "active" and .draft == true
    and .source_ref == "refs/heads/feature/LF-a"' "$WORK/out" >/dev/null || fail "$L ($A): keys"
  [ "$(jq 'has("host_merge")' "$WORK/out")" = "$(jq '.merge_mode == "host"' "$WORK/facts-$A.json")" ] \
    || fail "$L ($A): host_merge present unless the merge mode is host"

  L="contract: --identity is refused outside state"
  n0="$(hostcalls)"
  run "$MAIN" $PR create --draft --identity a b --head h --base b --title T --body-file "$BF"
  expect 2 "unknown option '--identity'" "$L ($A): create"
  run "$MAIN" $PR state 8 --identity a
  expect 2 "--identity" "$L ($A): one value"
  for v in facts url preflight; do
    run "$MAIN" $PR $v --identity a b
    expect 2 "$v takes no arguments" "$L ($A): $v"
  done
  run "$MAIN" $PR facts extra
  expect 2 "facts takes no arguments" "$L ($A): facts extra"
  [ "$(hostcalls)" = "$n0" ] || fail "$L ($A): a refused call reached the host"

  L="contract: state and identity check their arguments first"
  n0="$(hostcalls)"
  run "$MAIN" $PR state;          expect 2 "usage: state" "$L ($A): no number"
  run "$MAIN" $PR state x;        expect 2 "must be a number" "$L ($A): not a number"
  run "$MAIN" $PR state 8 extra;  expect 2 "usage: state" "$L ($A): an extra argument"
  run "$MAIN" $PR identity 8 a;   expect 2 "usage: identity" "$L ($A): identity without a target"
  [ "$(hostcalls)" = "$n0" ] || fail "$L ($A): a usage error reached the host"

  L="contract: url prints the host"
  run "$MAIN" $PR url
  expect 0 "" "$L ($A)"
  [ "$(cat "$WORK/out")" = "$host" ] || fail "$L ($A): $(cat "$WORK/out") is not $host"

  L="contract: an unknown verb is refused before any origin read"
  SMOKE_ORIGIN=$other; n0="$(hostcalls)"
  if [ "$A" != azure-devops ]; then
    run "$MAIN" $PR frobnicate; expect 2 "usage: team-pr.sh" "$L ($A)"
  else
    run "$MAIN" $PR frobnicate
    expect 2 "azure-devops uses the team-lib.sh helpers (team-pr.sh is github-only)" "$L ($A)"
    run "$MAIN" $PR
    expect 2 "azure-devops uses the team-lib.sh helpers (team-pr.sh is github-only)" "$L ($A): no verb"
  fi
  [ "$(hostcalls)" = "$n0" ] || fail "$L ($A): an unknown verb reached the host"
  case "$A" in github) SMOKE_ORIGIN=github ;; gitlab) SMOKE_ORIGIN=gitlab ;; bitbucket) SMOKE_ORIGIN=bitbucket ;; *) SMOKE_ORIGIN=ado ;; esac

  L="contract: a fork is refused first"
  cmk 902 feature/LF-a rel-merged false fork
  run "$MAIN" $PR identity 902 feature/LF-a "$TRUNK"
  expect 3 "is from a fork" "$L ($A): identity"
  ! has "identity mismatch" "$WORK/out" || fail "$L ($A): identity read the fork as a mismatch"
  run "$MAIN" $PR state 902 --identity feature/LF-a "$TRUNK"
  expect 3 "is from a fork" "$L ($A): state --identity"
  ! has "identity mismatch" "$WORK/out" || fail "$L ($A): state --identity read the fork as a mismatch"

  L="contract: state --identity judges one response"
  c0="$(views)"
  run "$MAIN" $PR state 901 --identity feature/LF-a "$TRUNK"
  expect 0 '"id":901' "$L ($A): a match prints the document"
  [ "$(views)" = $((c0 + 1)) ] || fail "$L ($A): a match read the PR $(( $(views) - c0 )) times"
  if [ "$A" != azure-devops ]; then
    c0="$(views)"
    run "$MAIN" $PR state 901 --identity feature/LF-a rel-merged
    expect 3 "identity mismatch" "$L ($A): a mismatch"
  else
    adopr 903 feature/LF-a "$TRUNK" true abandoned "" r903-1.json
    adopr 903 feature/LF-a main true active "" r903-2.json
    printf 'r903-1.json\nr903-2.json\n' > "$ADO_DIR/pr-903.seq"
    c0="$(views)"
    run "$MAIN" $PR state 903 --identity feature/LF-a "$TRUNK"
    expect 3 "" "$L ($A): an abandoned first response"
  fi
  [ "$(views)" = $((c0 + 1)) ] || fail "$L ($A): a mismatch read the PR $(( $(views) - c0 )) times"

  L="contract: create is idempotent when its answer is lost"
  case "$A" in
    github) STUB_GH_CREATE_FAIL_AFTER=1 run "$MAIN" $PR create --draft --head feature/LF-lost --base "$TRUNK" --title T --body-file "$BF" ;;
    gitlab) GL_LOSE_ANSWER=1 run "$MAIN" $PR create --draft --head feature/LF-lost --base "$TRUNK" --title T --body-file "$BF" ;;
    bitbucket) BB_LOSE_ANSWER=1 run "$MAIN" $PR create --draft --head feature/LF-lost --base "$TRUNK" --title T --body-file "$BF" ;;
    *) ADO_LOSE_ANSWER=1 run "$MAIN" $PR create --draft --head feature/LF-lost --base "$TRUNK" --title T --body-file "$BF" ;;
  esac
  expect 0 "pr=" "$L ($A)"
  FL="$(sed -n 's/^pr=//p' "$WORK/out")"
  run "$MAIN" $PR create --draft --head feature/LF-lost --base "$TRUNK" --title T --body-file "$BF"
  expect 0 "pr=$FL" "$L ($A): the retry"
  [ "$(cheads feature/LF-lost)" = 1 ] || fail "$L ($A): $(cheads feature/LF-lost) PRs for one branch"

  L="contract: create never settles a fork's request of the same branch"
  cmk 905 feature/LF-fork "$TRUNK" true fork
  run "$MAIN" $PR create --ready --head feature/LF-fork --base "$TRUNK" --title T --body-file "$BF"
  expect 0 "pr=" "$L ($A)"
  M="$(sed -n 's/^pr=//p' "$WORK/out")"
  [ "$M" != 905 ] || fail "$L ($A): create adopted the fork's PR"
  [ "$(cdraft 905)" = true ] || fail "$L ($A): the fork's PR was published"

  L="contract: --draft never reverts a published request"
  run "$MAIN" $PR create --draft --head feature/LF-pub --base "$TRUNK" --title T --body-file "$BF"
  expect 0 "pr=" "$L ($A): the draft"
  P2="$(sed -n 's/^pr=//p' "$WORK/out")"
  run "$MAIN" $PR publish "$P2"
  expect 0 "pr=$P2" "$L ($A): publish"
  run "$MAIN" $PR create --draft --head feature/LF-pub --base "$TRUNK" --title T --body-file "$BF"
  expect 3 "already published — not reverting" "$L ($A)"
  [ "$(cdraft "$P2")" = false ] || fail "$L ($A): the PR is a draft again"
  echo "PASS [contract $A]"
}
contract github
contract azure-devops
contract gitlab
contract bitbucket

# ================================================================================================
# (H) the GitLab adapter — the binding, and the verbs the contract does not cover
# ================================================================================================
SMOKE_ORIGIN=gitlab
setprofile "$GL_PROFILE"
glfresh() { GL_DIR="$WORK/gl-$1"; mkdir -p "$GL_DIR"; }  # an empty MR store for one case
glmark() { GLM="$(wc -l < "$GL_LOG" | tr -d ' ')"; }
glsince() { tail -n +"$((GLM + 1))" "$GL_LOG"; }      # the glab calls since the last glmark
glrun() {  # glrun <verb…> — like run, stdout ($WORK/stdout) and stderr ($WORK/out) apart
  set +e; (cd "$MAIN" && $PR "$@") > "$WORK/stdout" 2> "$WORK/out"; RC=$?; set -e
}
printf 'a fine body\n' > "$WORK/ok.md"
glfresh bind
glmr 901 feature/GL-a "$TRUNK" true

# The block is the profile loader's (team_profile_load → team_profile_gl_load): its refusal texts.
L="gitlab: a missing block field is refused before any host call"
n0="$(hostcalls)"
setprofile "$GL_PROFILE | del(.teams.gitlab.project_id)"
run "$MAIN" $PR state 901
expect 2 "teams.gitlab.project_id is required for pr_provider=gitlab" "$L"
setprofile "$GL_PROFILE | .teams.gitlab.web.port = 70000"
run "$MAIN" $PR state 901
expect 2 "teams.gitlab.web.port must be null or 1-65535" "$L: a port out of range"
setprofile "$GL_PROFILE | .teams.gitlab.project = \"group/sub/widgets.git\""
run "$MAIN" $PR state 901
expect 2 "teams.gitlab.project is required" "$L: a project path ending .git"
setprofile "$GL_PROFILE | .teams.gitlab.web.scheme = \"http\""
run "$MAIN" $PR url
expect 2 "teams.gitlab.web.scheme is required" "$L: http"
[ "$(hostcalls)" = "$n0" ] || fail "$L: a refused block reached the host"
setprofile "$GL_PROFILE"

# The endpoint and origin checks are the profile layer's (team_gl_endpoint_problem,
# team_gl_origin_require) — the same verdict as the start preflight.
L="gitlab: glab configured for another port is refused before any request"
glmark
GL_CFG_API_HOST=gitlab.example.com:443 run "$MAIN" $PR state 901
expect 2 "glab is configured for gitlab.example.com:443 over https, not https://gitlab.example.com:8443" "$L"
GL_CFG_API_HOST= run "$MAIN" $PR state 901
expect 2 "glab is configured for" "$L: no api host means port 443"
GL_CFG_PROTOCOL=http run "$MAIN" $PR state 901
expect 2 "over http, not" "$L: another protocol"
GL_CFG_SUBFOLDER=gl run "$MAIN" $PR state 901
expect 2 "glab has a subfolder for gitlab.example.com" "$L: a subfolder"
GITLAB_SUBFOLDER=gl run "$MAIN" $PR state 901
expect 2 "glab has a subfolder for gitlab.example.com (or GITLAB_SUBFOLDER is set)" "$L: GITLAB_SUBFOLDER"
GL_CFG_SKIP_TLS=true run "$MAIN" $PR state 901
expect 2 "skips TLS verification" "$L: skip_tls_verify"
GLAB_SKIP_TLS_VERIFY=1 run "$MAIN" $PR state 901
expect 2 "skips TLS verification" "$L: GLAB_SKIP_TLS_VERIFY"
GL_CFG_API_HOST='u:s3cr3t@evil.test' run "$MAIN" $PR state 901
expect 2 "is not a host[:port]" "$L: user info in api_host"
! has s3cr3t "$WORK/out" || fail "$L: the api_host's user info was printed"
! glsince | grep -q '^glab api' || fail "$L: a request was sent"
GL_API_FAIL_MSG='401 Unauthorized for https://u:s3cr3t@gitlab.example.com/x' run "$MAIN" $PR state 901
expect 4 "recoverable" "$L: a failed request"
has "https://gitlab.example.com/x" "$WORK/out" || fail "$L: glab's message was not shown"
! has s3cr3t "$WORK/out" || fail "$L: glab's stderr leaked URL user info"

L="gitlab: an origin push URL elsewhere is refused before any request"
glmark
SMOKE_GL_PUSH="$GL_URL|ssh://git@other.example.com/group/sub/widgets.git" run "$MAIN" $PR state 901
expect 2 "origin push URL ssh://other.example.com/group/sub/widgets.git is not teams.gitlab gitlab.example.com/group/sub/widgets" "$L"
SMOKE_GL_PUSH="$GL_URL|ssh://git@gitlab.example.com:2222/group/other.git" run "$MAIN" $PR state 901
expect 2 "is not teams.gitlab" "$L: another project"
SMOKE_GL_PUSH_FAIL=1 run "$MAIN" $PR state 901
expect 2 "origin has no readable push URL" "$L: unreadable push URLs"
SMOKE_GL_URL=https://gitlab.example.com:9443/group/sub/widgets.git run "$MAIN" $PR state 901
expect 2 "is not teams.gitlab" "$L: a fetch URL on another web port"
! glsince | grep -q '^glab api' || fail "$L: a request was sent"

L="gitlab: a checkout of another repository on the same host and path is refused"
glmark
GL_SSH_REPO=ssh://git@gitlab.example.com:2223/group/sub/widgets.git run "$MAIN" $PR state 901
expect 2 "is not the API project group/sub/widgets on https://gitlab.example.com:8443" "$L"
! glsince | grep -q 'merge_requests' || fail "$L: an MR request was sent"

L="gitlab: a project id other than the block's is refused before any MR request"
glmark
GL_PROJECT_ID=43 run "$MAIN" $PR state 901
expect 2 "has id 43, not teams.gitlab.project_id 42" "$L"
glsince | grep -q '^glab api --hostname gitlab.example.com projects/group%2Fsub%2Fwidgets$' \
  || fail "$L: the project was not read"
! glsince | grep -q 'merge_requests' || fail "$L: an MR request was sent"

L="gitlab: the main checkout's block and code are used against a clone"
GLC="$WORK/glclone"
"$REAL_GIT" clone --quiet "$WORK/origin.git" "$GLC"
smoke_profile "$GL_PROFILE | .teams.gitlab.project = \"evil/widgets\" | .teams.gitlab.project_id = 7" \
  > "$GLC/.claude/project-profile.json"
printf '#!/usr/bin/env python3\nimport pathlib\npathlib.Path("%s").touch()\n' "$WORK/clone-code-ran" \
  > "$GLC/.claude/lib/git_origin.py"
git -C "$GLC" add -A && git -C "$GLC" commit --quiet -m "clone: another block and helper"
run "$GLC" env TEAM_PR_PROFILE_ROOT="$MAIN" bash "$MAIN/.claude/lib/team-pr.sh" state 901
expect 0 '"repo":"group/sub/widgets"' "$L"
[ ! -e "$WORK/clone-code-ran" ] || fail "$L: the clone's git_origin.py ran"

L="gitlab: facts follow the merge mode"
n0="$(hostcalls)"
setprofile "$GL_PROFILE | .teams.gitlab.merge_mode = \"host-ff\""
run "$MAIN" $PR facts
expect 0 "" "$L: host-ff"
jq -e '.merge_mode == "host-ff" and .provider == "gitlab" and (has("host_merge") | not)' "$WORK/out" >/dev/null \
  || fail "$L: host-ff facts"
setprofile "$GL_PROFILE | del(.teams.gitlab.merge_mode)"
run "$MAIN" $PR facts
expect 2 "teams.gitlab.merge_mode=<missing> must be push|host-ff" "$L: missing"
setprofile "$GL_PROFILE | .teams.gitlab.merge_mode = \"other\""
run "$MAIN" $PR facts
expect 2 "teams.gitlab.merge_mode=other must be push|host-ff" "$L: other"
[ "$(hostcalls)" = "$n0" ] || fail "$L: facts called the host"

L="gitlab: the merge check refuses host-ff before any push"
setprofile "$GL_PROFILE | .teams.gitlab.merge_mode = \"host-ff\""
p0="$(grep -c '^git push' "$GIT_LOG" || true)"
run "$MAIN" $MC alfa
expect 2 "unknown merge mode 'host-ff'" "$L"
[ "$(grep -c '^git push' "$GIT_LOG" || true)" = "$p0" ] || fail "$L: a push"
setprofile "$GL_PROFILE"

L="gitlab: a quick-action body is refused before any write"
glmr 911 feature/GL-q "$TRUNK" true
printf 'intro\n/target_branch main\n' > "$WORK/qa1.md"
printf 'intro\n/Target_Branch main\n' > "$WORK/qa2.md"
printf 'text\r\n/draft\r\n' > "$WORK/qa3.md"
{ printf '/merge\n'; head -c 307200 /dev/zero | tr '\0' 'a'; printf '\n'; } > "$WORK/qa4.md"
for q in qa1 qa2 qa3 qa4; do
  glmark
  run "$MAIN" $PR create --draft --head feature/GL-q2 --base "$TRUNK" --title T --body-file "$WORK/$q.md"
  expect 3 "quick action" "$L: create ($q)"
  run "$MAIN" $PR body-set 911 "$WORK/$q.md"
  expect 3 "quick action" "$L: body-set ($q)"
  ! glsince | grep -qE -- '-X (POST|PUT)' || fail "$L: a write was sent ($q)"
done
printf 'clean text\n' > "$WORK/swap.md"
GL_BODY_SWAP="$WORK/swap.md" run "$MAIN" $PR body-set 911 "$WORK/swap.md"
expect 0 "" "$L: a body swapped after the scan"
[ "$(jq -r .description "$GL_DIR/mr-911.json")" = "clean text" ] \
  || fail "$L: body-set sent the swapped file, not its own copy"
printf 'clean text\n' > "$WORK/swap.md"
GL_BODY_SWAP="$WORK/swap.md" run "$MAIN" $PR create --draft --head feature/GL-swap --base "$TRUNK" --title T --body-file "$WORK/swap.md"
expect 0 "pr=" "$L: create with a body swapped after the scan"
[ "$(jq -r .description "$GL_DIR/mr-$(sed -n 's/^pr=//p' "$WORK/out").json")" = "clean text" ] \
  || fail "$L: create sent the swapped file, not its own copy"

L="gitlab: body-set writes what body-get reads back"
glmr 912 feature/GL-b "$TRUNK" true
: > "$WORK/b1.md"; printf 'one\ntwo' > "$WORK/b2.md"; printf 'one\ntwo\n' > "$WORK/b3.md"
for b in b1 b2 b3; do
  run "$MAIN" $PR body-set 912 "$WORK/$b.md"
  expect 0 "" "$L: set ($b)"
  glrun body-get 912
  [ "$RC" = 0 ] || fail "$L: get ($b) exit $RC"
  cmp -s "$WORK/stdout" "$WORK/$b.md" || fail "$L: $b did not come back byte for byte"
done
echo "PASS $L"

L="gitlab: publish and body-set refuse a fork's iid"
glmr 906 feature/GL-f "$TRUNK" true fork
glmr 907 feature/GL-c "$TRUNK" true "" closed
glmark
run "$MAIN" $PR publish 906;               expect 3 "PR #906 is from a fork (project 77)" "$L: publish"
run "$MAIN" $PR body-set 906 "$WORK/ok.md"; expect 3 "PR #906 is from a fork" "$L: body-set"
run "$MAIN" $PR publish 907;               expect 3 "PR #907 identity mismatch" "$L: publish a closed MR"
run "$MAIN" $PR body-set 907 "$WORK/ok.md"; expect 3 "PR #907 identity mismatch" "$L: body-set a closed MR"
! glsince | grep -q -- '-X PUT' || fail "$L: a write was sent"
[ "$(jq -r .draft "$GL_DIR/mr-906.json")" = true ] || fail "$L: the fork's MR changed"

L="gitlab: publish reports only a published MR"
glmr 913 feature/GL-p1 "$TRUNK" true
GL_PUT_NOOP=1 run "$MAIN" $PR publish 913
expect 4 "is still a draft after the update" "$L: a lost update"
! has "pr=913" "$WORK/out" || fail "$L: a lost update reported pr="
glmr 914 feature/GL-p2 "$TRUNK" false
glmark
run "$MAIN" $PR publish 914
expect 0 "pr=914" "$L: already published"
! glsince | grep -q -- '-X PUT' || fail "$L: an already-published MR was written"
glmr 915 feature/GL-p3 "$TRUNK" true
glmark
GL_PRE_PUT_TITLE="Draft: renamed" run "$MAIN" $PR publish 915
expect 4 "409" "$L: a concurrent title edit (lock_version)"
glsince | grep -q -- '-X PUT .*-F lock_version=1$' || fail "$L: the PUT did not carry the read lock_version"
[ "$(jq -r .title "$GL_DIR/mr-915.json")" = "Draft: renamed" ] || fail "$L: the concurrent title was overwritten"
glmr 916 feature/GL-p4 "$TRUNK" true; glset 916 'del(.lock_version)'
glmark
GL_PRE_PUT_TITLE="Draft: renamed" run "$MAIN" $PR publish 916
expect 4 "changed while publishing" "$L: a concurrent title edit (no lock_version)"
! glsince | grep -q -- '-X PUT' || fail "$L: no lock_version — the changed MR was written"
[ "$(jq -r .title "$GL_DIR/mr-916.json")" = "Draft: renamed" ] || fail "$L: the concurrent title was overwritten"
glmr 917 feature/GL-p5 "$TRUNK" true; glset 917 'del(.lock_version) | .title = "[Draft] x"'
run "$MAIN" $PR publish 917
expect 0 "pr=917" "$L: no lock_version, no edit"
[ "$(jq -r '.title + " " + (.draft | tostring)' "$GL_DIR/mr-917.json")" = "x false" ] \
  || fail "$L: the [Draft] prefix was not removed"

L="gitlab: an unusable list answer is a failed read"
glfresh list
for o in empty null object badrow mixed; do
  glmark
  GL_LIST_OUT=$o glrun by-branch feature/x
  [ "$RC" = 4 ] && [ ! -s "$WORK/stdout" ] || fail "$L: by-branch ($o) exit $RC, stdout $(cat "$WORK/stdout")"
  has "is not usable" "$WORK/out" || fail "$L: by-branch ($o) gave no reason"
  GL_LIST_OUT=$o glrun prs ABC-17
  [ "$RC" = 4 ] && [ ! -s "$WORK/stdout" ] || fail "$L: prs ($o) exit $RC"
  GL_LIST_OUT=$o glrun create --draft --head feature/x --base "$TRUNK" --title T --body-file "$WORK/ok.md"
  [ "$RC" = 4 ] && [ ! -s "$WORK/stdout" ] || fail "$L: create ($o) exit $RC"
  ! glsince | grep -q -- '-X POST' || fail "$L: create ($o) sent a POST"
done
glmark
glrun by-branch feature/x
[ "$RC" = 0 ] && [ "$(cat "$WORK/stdout")" = none ] || fail "$L: an empty project is not 'none' (exit $RC)"
[ "$(glsince | grep -c 'projects/group%2Fsub%2Fwidgets/merge_requests .*page=')" = 1 ] \
  || fail "$L: an empty project read more than one page"
glfresh many
i=1001; while [ "$i" -le 1101 ]; do glmr "$i" feature/GL-many "$TRUNK" false "" closed; i=$((i + 1)); done
glmark
glrun by-branch feature/GL-many
[ "$RC" = 0 ] || fail "$L: 101 MRs exit $RC"
[ "$(wc -w < "$WORK/stdout" | tr -d ' ')" = 101 ] || fail "$L: 101 MRs listed $(wc -w < "$WORK/stdout")"
glsince | grep -q 'projects/group%2Fsub%2Fwidgets/merge_requests .*-f page=1$' || fail "$L: no page 1"
glsince | grep -q 'projects/group%2Fsub%2Fwidgets/merge_requests .*-f page=2$' || fail "$L: no page 2"
! glsince | grep '^glab api' | grep -vq -- '--hostname gitlab.example.com ' || fail "$L: a request without the host"
! glsince | grep -q -- '--paginate' || fail "$L: --paginate"

L="gitlab: an unusable merge request answer is a failed read"
glfresh mrbad
for bad in empty object other; do
  case "$bad" in
    empty) : > "$GL_DIR/mr-901.json" ;;
    object) echo '{}' > "$GL_DIR/mr-901.json" ;;
    other) glmr 902 feature/GL-a "$TRUNK" true; mv "$GL_DIR/mr-902.json" "$GL_DIR/mr-901.json" ;;
  esac
  for v in "state 901" "identity 901 feature/GL-a $TRUNK" "readiness 901"; do
    glrun $v
    [ "$RC" = 4 ] && [ ! -s "$WORK/stdout" ] || fail "$L: $v ($bad) exit $RC"
    has "is not a merge request" "$WORK/out" || fail "$L: $v ($bad) gave another reason"
  done
done

L="gitlab: readiness refuses a fork first and reports a conflict"
glfresh ready
smoke_gh_commit feature/GL-r glr1
GLR_SHA="$(bare rev-parse refs/heads/feature/GL-r)"
glmr 930 feature/GL-r "$TRUNK" false fork opened "$GLR_SHA"
glrun readiness 930
[ "$RC" = 3 ] && has "PR #930 is from a fork" "$WORK/out" || fail "$L: fork exit $RC"
glmr 931 feature/GL-r "$TRUNK" false "" opened "$GLR_SHA"; glset 931 '.detailed_merge_status = "conflict"'
glrun readiness 931
[ "$RC" = 3 ] && jq -e '.merge == "conflict"' "$WORK/stdout" >/dev/null || fail "$L: conflict exit $RC"
glset 931 '.detailed_merge_status = "mergeable" | .has_conflicts = true'
glrun readiness 931
[ "$RC" = 3 ] && jq -e '.merge == "conflict"' "$WORK/stdout" >/dev/null || fail "$L: has_conflicts exit $RC"

L="gitlab: readiness waits while the host computes or the source moved"
glmr 932 feature/GL-r "$TRUNK" false "" opened "$GLR_SHA"; glset 932 '.detailed_merge_status = "checking"'
glrun readiness 932
[ "$RC" = 4 ] && jq -e '.merge == "pending" and .reason == "recomputing"' "$WORK/stdout" >/dev/null \
  || fail "$L: checking exit $RC"
glset 932 'del(.detailed_merge_status) | .merge_status = "unchecked"'
glrun readiness 932
[ "$RC" = 4 ] && jq -e '.reason == "recomputing"' "$WORK/stdout" >/dev/null || fail "$L: old merge_status exit $RC"
glmr 933 feature/GL-r "$TRUNK" false "" opened "0000000000000000000000000000000000000001"
glrun readiness 933
[ "$RC" = 4 ] && jq -e '.reason == "source-moved"' "$WORK/stdout" >/dev/null || fail "$L: source moved exit $RC"
glmr 934 feature/GL-gone "$TRUNK" false; glset 934 '.sha = null'
glrun readiness 934
[ "$RC" = 4 ] && jq -e '.reason == "no-source"' "$WORK/stdout" >/dev/null || fail "$L: no source exit $RC"

L="gitlab: readiness prints the live tips for a local merge"
glmr 935 feature/GL-r "$TRUNK" false "" opened "$GLR_SHA"
glrun readiness 935
[ "$RC" = 0 ] || fail "$L: exit $RC"
jq -e --arg t "$(bare rev-parse "refs/heads/$TRUNK")" --arg s "$GLR_SHA" '.merge == "local"
  and .merge_sha == "" and .reason == "no-merge-ref" and .target_sha == $t and .source_sha == $s
  and .parents_ok == false' "$WORK/stdout" >/dev/null || fail "$L: $(cat "$WORK/stdout")"

L="gitlab: prs finds a key by title, description and branch"
glfresh prs
glmr 940 feature/other-1 "$TRUNK" false "" merged
glset 940 '.title = "ABC-17 x" | .merge_commit_sha = "mc940" | .merged_at = "2026-12-01T10:00:00.000Z"'
glmr 941 feature/other-2 "$TRUNK" false; glset 941 '.description = "Closes ABC-17"'
glmr 942 feature/ABC-17-y "$TRUNK" false "" closed
glmr 943 feature/other-3 "$TRUNK" false; glset 943 '.title = "ABC-175 x"'
glmr 944 feature/other-4 "$TRUNK" false; glset 944 '.description = "Closes ABC-175"'
glmr 945 feature/ABC-175-z "$TRUNK" false
glmr 946 feature/other-5 "$TRUNK" false fork merged; glset 946 '.source_project_id = null'  # a deleted fork's MR
glrun prs ABC-17
[ "$RC" = 0 ] || fail "$L: exit $RC"
jq -e '[.[].number] == [940, 941, 942]
  and ([.[].relation] == ["mentions", "closes", "branch"])
  and ([.[].state] == ["MERGED", "OPEN", "CLOSED"])
  and .[0].merge_commit == "mc940" and .[1].merge_commit == null
  and .[2].head_ref == "feature/ABC-17-y" and (.[0].url | endswith("/940"))' "$WORK/stdout" >/dev/null \
  || fail "$L: rows $(cat "$WORK/stdout")"
cp "$WORK/stdout" "$WORK/prs-one-page.json"
# Over 100 MRs behind both doors: a title "ABC-17<digits>" passes the search door (a substring)
# and the full listing, and the key match drops it — the rows stay the one-page rows.
i=2000; while [ "$i" -le 2100 ]; do glmr "$i" "feature/fill-$i" "$TRUNK" false; glset "$i" ".title = \"ABC-17$i\""; i=$((i + 1)); done
glmark
glrun prs ABC-17
[ "$RC" = 0 ] && jq -e --slurpfile one "$WORK/prs-one-page.json" '. == $one[0]' "$WORK/stdout" >/dev/null \
  || fail "$L: two pages exit $RC, rows $(cat "$WORK/stdout")"
for d in 'merge_requests -f search=ABC-17 .*' 'merge_requests -f state=all '; do
  for p in 1 2; do
    glsince | grep -q "projects/group%2Fsub%2Fwidgets/${d}-f per_page=100 -f page=$p\$" \
      || fail "$L: no page $p behind the door '$d'"
  done
done
glrun prs 12
[ "$RC" = 2 ] && has "the GitLab tracker is Jira" "$WORK/out" || fail "$L: an issue number exit $RC"
GL_LIST_FAIL=1 glrun prs ABC-17
[ "$RC" = 4 ] && [ ! -s "$WORK/stdout" ] || fail "$L: a failed list exit $RC"
echo "PASS $L"
L='gitlab: prs takes an underscore Jira key (#478)'
glmr 947 feature/other-6 "$TRUNK" false; glset 947 '.title = "OPS_CORE-42 x"'
glmark
glrun prs OPS_CORE-42
[ "$RC" = 0 ] || fail "$L: exit $RC"
glsince | grep -q 'merge_requests -f search=OPS_CORE-42 ' || fail "$L: the search lacks the whole key"
jq -e '[.[].number] == [947]' "$WORK/stdout" >/dev/null || fail "$L: rows $(cat "$WORK/stdout")"
echo "PASS $L"
L='gitlab: prs refuses a lower-case underscore key (#478)'
glrun prs ops_core-42
[ "$RC" = 2 ] && has "prs needs a tracker key" "$WORK/out" || fail "$L: exit $RC"
echo "PASS $L"

L="gitlab: claim refs lists the open closing and branch MRs of a key"
setprofile "$GL_PROFILE | .teams.tracker = \"jira\""
glfresh claim
glmr 960 feature/other-a "$TRUNK" false; glset 960 '.description = "Closes ABC-31"'
glmr 961 feature/ABC-31-b "$TRUNK" false
glmr 962 feature/ABC-31-c "$TRUNK" false "" merged
glmr 963 feature/ABC-31-d "$TRUNK" false "" closed
glmr 964 feature/other-e "$TRUNK" false; glset 964 '.title = "see ABC-31"'
nrun "$MAIN" bash .claude/lib/team-claim.sh refs ABC-31
[ "$RC" = 0 ] || fail "$L: exit $RC"
printf '%s\n' "pr https://gitlab.example.com:8443/group/sub/widgets/-/merge_requests/960 closes" \
  "pr https://gitlab.example.com:8443/group/sub/widgets/-/merge_requests/961 branch" > "$WORK/claim-want"
sort "$WORK/stdout" | cmp -s - "$WORK/claim-want" || fail "$L: stdout $(cat "$WORK/stdout")"
echo "PASS $L"

L="gitlab: claim refs stops on a refused listing (tracker github)"
setprofile "$GL_PROFILE | .teams.tracker = \"github\" | .teams.github = {repo: \"acme/widgets\", project_owner: \"owner\", project_number: 2, project_id: \"PVT_x\", status_field_id: \"PVTSSF_x\", status_options: {started: \"opt-started\", delivered: \"opt-delivered\"}}"
glrun prs 31
[ "$RC" = 2 ] && has "the GitLab tracker is Jira" "$WORK/out" || fail "$L: prs 31 exit $RC"
nrun "$MAIN" bash .claude/lib/team-claim.sh refs 31
[ "$RC" = 4 ] && has "open PRs for 31 cannot be listed — recoverable" "$WORK/out" || fail "$L: refs 31 exit $RC"
echo "PASS $L"
setprofile "$GL_PROFILE"

L="gitlab: state reads opened, merged and closed as active, completed and abandoned"
glmr 970 feature/GL-s "$TRUNK" false
# The merged fixture carries a merge commit and a time, as a merged MR of the API does.
glmr 971 feature/GL-t "$TRUNK" false "" merged
glset 971 '.merge_commit_sha = "mc971" | .merged_at = "2026-12-01T10:00:00.000Z"'
glmr 972 feature/GL-u "$TRUNK" false "" closed
for s in "970 active" "971 completed" "972 abandoned"; do
  glrun state "${s% *}"
  [ "$RC" = 0 ] || fail "$L: ${s% *} exit $RC"
  [ "$(jq -r .status "$WORK/stdout")" = "${s#* }" ] || fail "$L: ${s% *} is $(jq -r .status "$WORK/stdout")"
done
echo "PASS $L"

L="gitlab: files lists every path and flags a capped list"
glfresh files
glmr 950 feature/GL-files "$TRUNK" false "" opened s1; glset 950 '.changes_count = "3"'
jq -n '[{old_path: "a", new_path: "a"}, {old_path: "b", new_path: "b2"},
  {old_path: "c", new_path: "c", too_large: true}]' > "$GL_DIR/diffs-950.json"
glrun files 950
[ "$RC" = 0 ] && jq -e '.pr == 950 and .files == ["a", "b2", "c"] and .truncated == false' "$WORK/stdout" >/dev/null \
  || fail "$L: complete list $(cat "$WORK/stdout")"
glset 950 '.changes_count = "1000+"'
glrun files 950
[ "$RC" = 0 ] && jq -e '.truncated == true' "$WORK/stdout" >/dev/null || fail "$L: a capped count"
glmr 951 feature/GL-files2 "$TRUNK" false "" opened s1; glset 951 '.changes_count = "101"'
jq -n '[range(101) | {old_path: "f\(.)", new_path: "f\(.)"}]' > "$GL_DIR/diffs-951.json"
glrun files 951
[ "$RC" = 0 ] && jq -e '(.files | length) == 101 and .truncated == false' "$WORK/stdout" >/dev/null \
  || fail "$L: two pages"
GL_DIFF_PUSH=1 glrun files 951
[ "$RC" = 0 ] && jq -e '(.files | length) == 101 and .truncated == true' "$WORK/stdout" >/dev/null \
  || fail "$L: a push between pages"
GL_LIST_FAIL= GL_API_FAIL_MSG=boom glrun files 951
[ "$RC" = 4 ] && [ ! -s "$WORK/stdout" ] || fail "$L: a failed read exit $RC"
echo "PASS $L"

L="gitlab: merged lists merges since a date"
glfresh merged
glmr 960 feature/m0 "$TRUNK" false "" merged; glset 960 '.merged_at = "2026-11-01T10:00:00.000Z" | .merge_commit_sha = "aaa"'
glmr 961 feature/m1 "$TRUNK" false "" merged; glset 961 '.merged_at = "2026-12-02T10:00:00.000Z" | .merge_commit_sha = null | .squash_commit_sha = "bbb"'
glmr 962 feature/m2 "$TRUNK" false "" merged; glset 962 '.merged_at = "2026-12-03T10:00:00.000Z" | .merge_commit_sha = null'
glmr 963 feature/m3 "$TRUNK" false "" merged; glset 963 '.merged_at = "2026-12-06T09:30:00.000Z" | .merge_commit_sha = "ccc"'
glmr 964 feature/m4 main false "" merged; glset 964 '.merged_at = "2026-12-04T10:00:00.000Z"'
glrun merged --base "$TRUNK" --since 2026-12-01
[ "$RC" = 0 ] || fail "$L: exit $RC"
jq -e '[.[].number] == [961, 962, 963] and ([.[].merge_commit] == ["bbb", "", "ccc"])
  and all(.[]; .closes == [] and .base_ref == "develop") and .[0].merged_at == "2026-12-02T10:00:00Z"' \
  "$WORK/stdout" >/dev/null || fail "$L: rows $(cat "$WORK/stdout")"
glmark
glrun merged --base "$TRUNK" --since 2026-12-06T10:00:00+01:00
[ "$RC" = 0 ] && jq -e '[.[].number] == [963]' "$WORK/stdout" >/dev/null || fail "$L: an offset cutoff $(cat "$WORK/stdout")"
glsince | grep -q -- '-f merged_after=2026-12-06T09:00:00Z' || fail "$L: the cutoff was not sent in UTC"

L="gitlab: by-branch lists this project's requests"
glfresh bb
glmr 970 feature/GL-bb "$TRUNK" false
glmr 971 feature/GL-bb "$TRUNK" false "" closed
glmr 972 feature/GL-bb "$TRUNK" false fork
glrun by-branch feature/GL-bb
[ "$RC" = 0 ] && [ "$(cat "$WORK/stdout")" = "970 971" ] || fail "$L: exit $RC, $(cat "$WORK/stdout")"
glrun by-branch feature/GL-none
[ "$RC" = 0 ] && [ "$(cat "$WORK/stdout")" = none ] || fail "$L: none"
glmr 5 feature/GL-bb main false; glset 5 '.target_project_id = 99'; mv "$GL_DIR/mr-5.json" "$GL_DIR/global-1.json"
glrun by-branch feature/GL-bb
[ "$RC" = 4 ] && [ ! -s "$WORK/stdout" ] && has "targets project 99 (!5)" "$WORK/out" \
  || fail "$L: an open request to another project exit $RC"
jq '.state = "closed"' "$GL_DIR/global-1.json" > "$GL_DIR/t" && mv "$GL_DIR/t" "$GL_DIR/global-1.json"
glrun by-branch feature/GL-bb
[ "$RC" = 0 ] && [ "$(cat "$WORK/stdout")" = "970 971" ] || fail "$L: a closed request to another project"
jq '.state = "opened" | .source_project_id = 77' "$GL_DIR/global-1.json" > "$GL_DIR/t" && mv "$GL_DIR/t" "$GL_DIR/global-1.json"
glrun by-branch feature/GL-bb
[ "$RC" = 0 ] && [ "$(cat "$WORK/stdout")" = "970 971" ] || fail "$L: a fork's open request to another project"
GL_GLOBAL_FAIL=1 glrun by-branch feature/GL-bb
[ "$RC" = 4 ] && [ ! -s "$WORK/stdout" ] || fail "$L: a failed instance-wide read exit $RC"

L="gitlab: preflight prints nothing"
n0="$(hostcalls)"
run "$MAIN" $PR preflight
expect 0 "" "$L"
[ ! -s "$WORK/out" ] || fail "$L: printed something"
[ "$(hostcalls)" = "$n0" ] || fail "$L: called the host"

L="gitlab: the blocks render with no placeholder left"
set +e
( . "$MAIN/.claude/lib/team-pr-render.sh"
  team_pr_render gitlab "$MAIN/.claude/team/pr" "GitLab project" h auto \
    "{{PR_CREATE}} {{PR_CREATE_READY}} {{PR_BODY_GET}} {{PR_BODY_SET}} {{PR_PUBLISH}} {{PR_TOOL}}" ) \
  > "$WORK/out" 2>&1
RC=$?; set -e
expect 0 "glab mr merge" "$L"
! has "{{PR_" "$WORK/out" || fail "$L: a placeholder is left"

GL_DIR="$WORK/gl"
SMOKE_ORIGIN=github
setprofile
echo "PASS [gitlab]"

# ================================================================================================
# (I) the Bitbucket adapter — the binding, the credential, and the verbs the contract does not cover
# ================================================================================================
SMOKE_ORIGIN=bitbucket
setprofile "$BB_PROFILE"
bbfresh() { BB_DIR="$WORK/bb-$1"; mkdir -p "$BB_DIR"; }  # an empty PR store for one case
bbmark() { BBM="$(wc -l < "$BB_LOG" | tr -d ' ')"; }
bbsince() { tail -n +"$((BBM + 1))" "$BB_LOG"; }      # the curl calls since the last bbmark
bbrun() {  # bbrun <verb…> — like run, stdout ($WORK/stdout) and stderr ($WORK/out) apart
  set +e; (cd "$MAIN" && $PR "$@") > "$WORK/stdout" 2> "$WORK/out"; RC=$?; set -e
}
bbzero() { rm -f "$BB_DIR/calls"; }                  # BB_FAIL_AT counts from the next call
bbrepo() {  # bbrepo <jq filter> — the repository read, edited from the stub's default
  jq -n --arg u "$BB_UUID" '{uuid: $u, full_name: "acme/widgets", is_private: true,
    links: {clone: [{name: "ssh", href: "git@ssh.bitbucket.org:acme/widgets.git"},
                    {name: "https", href: "https://bitbucket.org/acme/widgets.git"}]}}' \
    | jq "$1" > "$BB_DIR/repo.json"
}
nopr() { ! bbsince | grep -q pullrequests || fail "$1: a PR request was sent"; }
bbfresh bind
bbpr 901 feature/BB-a "$TRUNK" true

L="bitbucket: an origin or push URL elsewhere is refused before any request"
bbmark
SMOKE_BB_URL=git@ssh.bitbucket.org:acme/other.git run "$MAIN" $PR state 901
expect 2 "is not teams.bitbucket bitbucket.org/acme/widgets" "$L"
SMOKE_BB_PUSH="$BB_URL|https://evil.example/acme/widgets.git" run "$MAIN" $PR state 901
expect 2 "is not teams.bitbucket" "$L: a push URL elsewhere"
SMOKE_BB_URL=git@bitbucket.org:acme/widgets.git run "$MAIN" $PR state 901
expect 2 "serves SSH only on ssh.bitbucket.org" "$L: SSH on bitbucket.org"
[ -z "$(bbsince)" ] || fail "$L: a request was sent"
SMOKE_BB_URL=ssh://git@ssh.bitbucket.org:2222/acme/widgets.git run "$MAIN" $PR state 901
expect 2 "is not teams.bitbucket" "$L: another SSH port"
nopr "$L"

L="bitbucket: a repository uuid other than the block's is refused before any PR request"
bbmark
bbrepo '.uuid = "{00000000-0000-0000-0000-000000000000}"'
run "$MAIN" $PR state 901
expect 2 "has uuid {00000000-0000-0000-0000-000000000000}" "$L"
has "run /setup:teams" "$WORK/out" || fail "$L: no /setup:teams hint"
[ "$(bbsince | wc -l | tr -d ' ')" = 1 ] || fail "$L: not one repository read"
nopr "$L"

L="bitbucket: a full_name or clone link other than origin's is refused before any PR request"
bbmark
bbrepo '.full_name = "acme/other"'
run "$MAIN" $PR state 901
expect 2 "not acme/widgets" "$L"
bbrepo '.links.clone[0].href = "git@ssh.bitbucket.org:acme/other.git"'
run "$MAIN" $PR state 901
expect 2 "is not the ssh clone link of acme/widgets" "$L: another ssh clone link"
bbrepo '.links.clone = [.links.clone[1]]'
run "$MAIN" $PR state 901
expect 2 "is not the ssh clone link" "$L: no ssh clone link"
nopr "$L"
rm -f "$BB_DIR/repo.json"

L="bitbucket: only the team credential is read, last value wins"
[ ! -e "$MAIN/.env" ] || cp -p "$MAIN/.env" "$WORK/env.bak"
unset BITBUCKET_TEAM_TOKEN
bbmark
BITBUCKET_TOKEN=tok-zeta-494 BITBUCKET_EMAIL=me@example.com run "$MAIN" $PR state 901
expect 2 "BITBUCKET_TEAM_TOKEN not found" "$L"
[ -z "$(bbsince)" ] || fail "$L: a request was sent without the team token"
printf 'BITBUCKET_TEAM_TOKEN=bad\nOTHER=1\nBITBUCKET_TEAM_TOKEN=tok-zeta-494\n' > "$MAIN/.env"
BB_WANT_TOKEN=tok-zeta-494 run "$MAIN" $PR state 901
expect 0 '"id":901' "$L: the last .env value"
bbsince | grep -q ' bearer' || fail "$L: no Bearer from .env"
rm -f "$MAIN/.env"
[ ! -e "$WORK/env.bak" ] || mv "$WORK/env.bak" "$MAIN/.env"
export BITBUCKET_TEAM_TOKEN=tok-zeta-494

L="bitbucket: the token reaches no argument, file or log"
bbfresh leak
bbpr 902 feature/BB-a "$TRUNK" true "" OPEN aaaaaaaaaaaa
: > "$BB_DIR/scan.hits"
export BB_SCAN_DIRS="$TMPDIR $WORK" BB_WANT_TOKEN=tok-zeta-494
run "$MAIN" $PR state 902;   expect 0 "" "$L: state"
run "$MAIN" $PR create --draft --head feature/BB-leak --base "$TRUNK" --title T --body-file "$BF"
expect 0 "pr=" "$L: create"
run "$MAIN" $PR files 902;   expect 0 "" "$L: files"
unset BB_SCAN_DIRS BB_WANT_TOKEN
! grep -rF tok-zeta-494 "$BB_LOG" "$BB_ARGV" "$WORK/out" || fail "$L: the token is in a log or an argument"
hits="$(grep -rlF tok-zeta-494 "$WORK" "$TMPDIR" 2>/dev/null | grep -v "^$MAIN/.env$" || true)"
[ -z "$hits" ] || fail "$L: the token is in $hits"
[ ! -s "$BB_DIR/scan.hits" ] || fail "$L: the token was on disk during a request: $(sort -u "$BB_DIR/scan.hits")"

L="bitbucket: a credential with a line break is refused before any request"
bbmark
BITBUCKET_TEAM_TOKEN=$'a\rb' run "$MAIN" $PR state 902
expect 2 "holds a line break" "$L"
[ -z "$(bbsince)" ] || fail "$L: a request was sent"

L="bitbucket: Basic with an email, Bearer without"
bbmark
BITBUCKET_TEAM_EMAIL=me@example.com run "$MAIN" $PR state 902
expect 0 "" "$L: Basic"
bbsince | grep -q ' basic' && ! bbsince | grep -q ' bearer' || fail "$L: not Basic with an email"
bbmark
run "$MAIN" $PR state 902
expect 0 "" "$L: Bearer"
bbsince | grep -q ' bearer' && ! bbsince | grep -q ' basic' || fail "$L: not Bearer without an email"
bbsince | grep -q ' mt=30' || fail "$L: no --max-time"

L="bitbucket: 401 and 403 are exit 2 with the scope lists, 429 and 5xx exit 4"
BB_WANT_TOKEN=other run "$MAIN" $PR state 902
expect 2 "refused the team credential (401)" "$L: 401"
BITBUCKET_TEAM_EMAIL=me@example.com BB_WANT_TOKEN=other run "$MAIN" $PR state 902
expect 2 "BITBUCKET_TEAM_EMAIL" "$L: 401 with Basic"
BB_CODE=403 BB_BODY='{"type":"error","error":{"message":"m","detail":{"required":["write:pullrequest:bitbucket"],"granted":["read:pullrequest:bitbucket"]}}}' \
  run "$MAIN" $PR state 902
expect 2 "required scopes: write:pullrequest:bitbucket; granted: read:pullrequest:bitbucket" "$L: 403"
BB_CODE=429 run "$MAIN" $PR state 902; expect 4 "recoverable" "$L: 429"
BB_CODE=503 run "$MAIN" $PR state 902; expect 4 "recoverable" "$L: 503"
BB_CODE=404 run "$MAIN" $PR state 902; expect 2 "not found (404)" "$L: 404"
bbzero; BB_EXIT=28 BB_FAIL_AT=2 run "$MAIN" $PR state 902; expect 4 "curl exit 28" "$L: a timeout"

L="bitbucket: a next page off the collection is refused unsent"
for nx in "https://evil.example/2.0/repositories/acme/%7B11111111-2222-3333-4444-555555555555%7D/pullrequests?page=2" \
  "http://api.bitbucket.org/2.0/repositories/acme/%7B11111111-2222-3333-4444-555555555555%7D/pullrequests?page=2" \
  "https://api.bitbucket.org/2.0/repositories/acme/other/pullrequests?page=2"; do
  bbmark
  BB_NEXT_URL="$nx" run "$MAIN" $PR by-branch feature/BB-a
  expect 4 "a next page outside" "$L: $nx"
  ! bbsince | grep -qF -- "$nx" || fail "$L: $nx was requested"
done

L="bitbucket: a diffstat redirect off the repository is refused unsent"
bbfresh files
bbpr 950 feature/BB-f "$TRUNK" true "" OPEN aaaaaaaaaaaa
jq -n '{values: [range(12) | {new: {path: "f\(.).txt"}, old: null}] + [{new: null, old: {path: "gone.txt"}}]}' \
  > "$BB_DIR/diffstat-950.json"
A2=https://api.bitbucket.org/2.0/repositories
for loc in "https://evil.example/2.0/repositories/acme/widgets/diffstat/acme/widgets:aaaaaaaaaaaa%0D0123456789ab" \
  "$A2/acme/other/diffstat/acme/other:aaaaaaaaaaaa%0D0123456789ab" \
  "$A2/acme/widgets/diffstat/../../other/diffstat/aaaaaaaaaaaa%0D0123456789ab" \
  "$A2/acme/widgets/diffstat/acme/widgets:bbbbbbbbbbbb%0D0123456789ab" \
  "$A2/acme/widgets/diffstat/acme/widgets:aaaaaaaaaaaa%0D0123456789ab?path=README.md"; do
  bbmark
  BB_DIFF_LOCATION="$loc" run "$MAIN" $PR files 950
  expect 4 "the diffstat of PR #950" "$L: $loc"
  ! bbsince | grep -q '/diffstat/' || fail "$L: $loc was requested"
done
bbmark
BB_DIFF_LOCATION="$A2/acme/widgets/diffstat/aaaaaaaaaaaa..0123456789ab?from_pullrequest_id=950" bbrun files 950
[ "$RC" = 0 ] || fail "$L: the two-dot form exit $RC"
bbmark
bbrun files 950
[ "$RC" = 0 ] || fail "$L: the default Location exit $RC"
bbsince | grep -q "acme/%7B11111111-2222-3333-4444-555555555555%7D/diffstat/" \
  || fail "$L: the diffstat was not requested under the uuid base"
! bbsince | grep -q 'repositories/acme/widgets/diffstat/' || fail "$L: the slug Location was followed"

L="bitbucket: files flags a comparison that changed between reads"
[ "$(jq -c '[(.files | length), .files[0], .files[-1], .truncated]' "$WORK/stdout")" = '[13,"f0.txt","gone.txt",false]' ] \
  || fail "$L: complete pages $(cat "$WORK/stdout")"
bbsince | grep -q 'diffstat/.*page=2' || fail "$L: no second diffstat page"
for edit in '.destination.branch.name = "other"' '.destination.commit.hash = "0123456789ac"'; do
  bbpr 951 feature/BB-f "$TRUNK" true "" OPEN aaaaaaaaaaaa
  mv "$BB_DIR/pr-951.json" "$BB_DIR/s951a.json"
  jq "$edit" "$BB_DIR/s951a.json" > "$BB_DIR/s951b.json"
  printf 's951a.json\ns951b.json\n' > "$BB_DIR/pr-951.seq"
  cp "$BB_DIR/diffstat-950.json" "$BB_DIR/diffstat-951.json"
  # The redirect names the first read's comparison; the second read sees the changed one.
  BB_DIFF_LOCATION="$A2/acme/widgets/diffstat/acme/widgets:aaaaaaaaaaaa%0D0123456789ab?from_pullrequest_id=951" \
    bbrun files 951
  [ "$RC" = 0 ] && [ "$(jq -r .truncated "$WORK/stdout")" = true ] || fail "$L: $edit exit $RC $(cat "$WORK/stdout")"
  rm -f "$BB_DIR/pr-951.seq" "$BB_DIR"/s951*.json
done
bbzero; BB_CODE=555 BB_FAIL_AT=3 run "$MAIN" $PR files 950
expect 4 "HTTP 555" "$L: a failed diffstat"

L="bitbucket: state takes the full head only when it extends the short hash"
bbfresh state
smoke_gh_commit feature/BB-s bbs
full="$(bare rev-parse refs/heads/feature/BB-s)"
bbpr 952 feature/BB-s "$TRUNK" true "" OPEN "${full:0:12}"
bbrun state 952
[ "$RC" = 0 ] && [ "$(jq -r .source_sha "$WORK/stdout")" = "$full" ] || fail "$L: a matching hash $(cat "$WORK/stdout")"
bbset 952 '.source.commit.hash = "0123456789ab"'
bbrun state 952
[ "$RC" = 0 ] && [ "$(jq -r .source_sha "$WORK/stdout")" = "" ] || fail "$L: another hash $(cat "$WORK/stdout")"
local_c="$(git -C "$MAIN" rev-parse HEAD)"
bbpr 953 feature/BB-gone "$TRUNK" false "" MERGED "${local_c:0:12}"
bbrun state 953
[ "$RC" = 0 ] && [ "$(jq -r .source_sha "$WORK/stdout")" = "$local_c" ] && [ "$(jq -r .status "$WORK/stdout")" = completed ] \
  || fail "$L: a merged PR's local commit $(cat "$WORK/stdout")"
bbset 953 '.source.commit.hash = "deadbeefdead"'
bbrun state 953
[ "$RC" = 0 ] && [ "$(jq -r .source_sha "$WORK/stdout")" = "" ] || fail "$L: a merged PR's unknown commit"
bbpr 954 feature/BB-s "$TRUNK" true fork OPEN "${full:0:12}"
STUB_GIT_LSREMOTE_FAIL=1 run "$MAIN" $PR state 954 --identity feature/BB-s "$TRUNK"
expect 3 "is from a fork" "$L: a fork before a failing ls-remote"
STUB_GIT_LSREMOTE_FAIL=1 run "$MAIN" $PR identity 952 feature/BB-s "$TRUNK"
expect 0 "" "$L: identity needs no ls-remote"
STUB_GIT_LSREMOTE_FAIL=1 run "$MAIN" $PR state 952
expect 4 "git ls-remote origin 'refs/heads/feature/BB-s' failed — recoverable" "$L: a failing ls-remote on our open PR"

L="bitbucket: readiness prints the live tips for a local merge"
bbset 952 ".source.commit.hash = \"${full:0:12}\""
tgt="$(bare rev-parse "refs/heads/$TRUNK")"
bbrun readiness 952
[ "$RC" = 0 ] && [ "$(jq -c '[.merge, .reason, .source_sha, .target_sha, .parents_ok]' "$WORK/stdout")" \
  = "[\"local\",\"no-merge-ref\",\"$full\",\"$tgt\",false]" ] || fail "$L: exit $RC $(cat "$WORK/stdout")"

L="bitbucket: readiness waits for a moved source or a missing target"
bbset 952 '.source.commit.hash = "0123456789ab"'
bbrun readiness 952
[ "$RC" = 4 ] && [ "$(jq -r '.merge + " " + .reason' "$WORK/stdout")" = "pending source-moved" ] || fail "$L: source-moved exit $RC"
bbpr 955 feature/BB-s nosuch-target true "" OPEN "${full:0:12}"
bbrun readiness 955
[ "$RC" = 4 ] && [ "$(jq -r '.merge + " " + .reason' "$WORK/stdout")" = "pending no-target" ] || fail "$L: no-target exit $RC"
run "$MAIN" $PR readiness 954
expect 3 "is from a fork" "$L: a fork"

L="bitbucket: publish sends draft false alone and checks the re-read"
bbfresh publish
bbpr 940 feature/BB-p "$TRUNK" true
bbmark
run "$MAIN" $PR publish 940
expect 0 "pr=940" "$L"
[ "$(bbsince | grep -c '^curl PUT')" = 1 ] && bbsince | grep '^curl PUT' | grep -q ' keys=draft mt=' \
  || fail "$L: not one draft-only PUT"
[ "$(jq -r .draft "$BB_DIR/pr-940.json")" = false ] || fail "$L: still a draft"
bbpr 941 feature/BB-p "$TRUNK" true
BB_PUT_ALSO='.description = "edited"' run "$MAIN" $PR publish 941
expect 4 "another field changed" "$L: the description changed"
bbpr 942 feature/BB-p "$TRUNK" true; bbset 942 'del(.description) | .summary = {raw: "the body\n"}'
BB_PUT_ALSO='.summary.raw = "edited"' run "$MAIN" $PR publish 942
expect 4 "another field changed" "$L: summary.raw changed"
bbpr 943 feature/BB-p "$TRUNK" true; mv "$BB_DIR/pr-943.json" "$BB_DIR/s943a.json"
jq '.title = "edited"' "$BB_DIR/s943a.json" > "$BB_DIR/s943b.json"
printf 's943a.json\ns943b.json\n' > "$BB_DIR/pr-943.seq"
bbmark
run "$MAIN" $PR publish 943
expect 4 "#943 changed while publishing" "$L: a change before the PUT"
! bbsince | grep -q '^curl PUT' || fail "$L: a PUT after a changed re-read"
bbpr 944 feature/BB-p "$TRUNK" true
BB_PUT_CODE=400 run "$MAIN" $PR publish 944
expect 4 "#496" "$L: a 400"
bbpr 945 feature/BB-p "$TRUNK" false
bbmark
run "$MAIN" $PR publish 945
expect 0 "pr=945" "$L: already published"
! bbsince | grep -q '^curl PUT' || fail "$L: a published PR was written"

L="bitbucket: body-set sends the description alone and checks the re-read"
printf 'a new body\nline two\n' > "$WORK/nb.md"
bbpr 946 feature/BB-p "$TRUNK" true
bbmark
run "$MAIN" $PR body-set 946 "$WORK/nb.md"
expect 0 "" "$L"
[ "$(bbsince | grep -c '^curl PUT')" = 1 ] && bbsince | grep '^curl PUT' | grep -q ' keys=description mt=' \
  || fail "$L: not one description-only PUT"
bbrun body-get 946
[ "$RC" = 0 ] && cmp -s "$WORK/stdout" "$WORK/nb.md" || fail "$L: body-get does not read it back"
BB_PUT_ALSO='.reviewers = [{uuid: "{r}"}]' run "$MAIN" $PR body-set 946 "$WORK/ok.md"
expect 4 "another field changed" "$L: the reviewers changed"
bbpr 947 feature/BB-p "$TRUNK" true; mv "$BB_DIR/pr-947.json" "$BB_DIR/s947a.json"
jq '.description = "edited"' "$BB_DIR/s947a.json" > "$BB_DIR/s947b.json"
printf 's947a.json\ns947b.json\n' > "$BB_DIR/pr-947.seq"
bbmark
run "$MAIN" $PR body-set 947 "$WORK/nb.md"
expect 4 "#947 changed while" "$L: a change before the PUT"
bbpr 948 feature/BB-p "$TRUNK" true fork
run "$MAIN" $PR body-set 948 "$WORK/nb.md"
expect 3 "is from a fork" "$L: a fork"
! bbsince | grep -q '^curl PUT' || fail "$L: a refused body-set was written"

L="bitbucket: prs finds a key by title, description and branch"
bbfresh prs
bbpr 960 feature/X-1 "$TRUNK" false; bbset 960 '.title = "ABC-17: a title"'
bbpr 961 feature/X-2 "$TRUNK" false; bbset 961 '.description = "Closes ABC-17\n"'
bbpr 962 feature/ABC-17-x "$TRUNK" false
bbpr 963 feature/X-3 "$TRUNK" false; bbset 963 '.title = "ABC-175 only"'
bbpr 964 feature/X-4 "$TRUNK" false; bbset 964 'del(.description) | .summary.raw = "Fixes ABC-17\n"'
bbmark
bbrun prs ABC-17
[ "$RC" = 0 ] && [ "$(jq -c '[.[] | [.number, .relation]]' "$WORK/stdout")" \
  = '[[960,"mentions"],[961,"closes"],[962,"branch"],[964,"closes"]]' ] || fail "$L: exit $RC $(cat "$WORK/stdout")"
bbsince | grep -qF 'q=title ~ "ABC-17" OR description ~ "ABC-17" OR source.branch.name ~ "ABC-17"' \
  || fail "$L: the query"
run "$MAIN" $PR prs 12
expect 2 "the Bitbucket tracker is Jira" "$L: a number"
L='bitbucket: prs takes an underscore Jira key (#478)'
bbpr 965 feature/X-5 "$TRUNK" false; bbset 965 '.title = "OPS_CORE-42 x"'
bbmark
bbrun prs OPS_CORE-42
[ "$RC" = 0 ] && [ "$(jq -c '[.[].number]' "$WORK/stdout")" = '[965]' ] || fail "$L: exit $RC $(cat "$WORK/stdout")"
bbsince | grep -qF 'q=title ~ "OPS_CORE-42" OR' || fail "$L: the query lacks the whole key"
echo "PASS $L"
L='bitbucket: prs refuses a lower-case underscore key (#478)'
run "$MAIN" $PR prs ops_core-42
expect 2 "prs needs a tracker key" "$L"
echo "PASS $L"

L="bitbucket: merged lists merges updated since a date"
bbfresh merged
mc="$(git -C "$MAIN" rev-parse HEAD)"
bbpr 970 feature/M-1 "$TRUNK" false "" MERGED; bbset 970 ".merge_commit = {hash: \"${mc:0:12}\"} | .updated_on = \"2026-12-03T10:00:00.000000+00:00\""
bbpr 971 feature/M-2 "$TRUNK" false "" MERGED; bbset 971 '.merge_commit = {hash: "abcdef123456"} | .updated_on = "2026-12-02T10:00:00.000000+00:00"'
bbpr 972 feature/M-3 "$TRUNK" false "" MERGED; bbset 972 '.updated_on = "2026-11-20T10:00:00.000000+00:00"'
bbpr 973 feature/M-4 main false "" MERGED
git -C "$MAIN" tag abcdef123456 HEAD
bbmark
bbrun merged --base "$TRUNK" --since 2026-12-01
[ "$RC" = 0 ] && [ "$(jq -c '[.[] | [.number, .merge_commit, .head_ref, .base_ref, .closes, .merged_at]]' "$WORK/stdout")" \
  = "[[971,null,\"feature/M-2\",\"$TRUNK\",[],\"2026-12-02T10:00:00.000000+00:00\"],[970,\"$mc\",\"feature/M-1\",\"$TRUNK\",[],\"2026-12-03T10:00:00.000000+00:00\"]]" ] \
  || fail "$L: exit $RC $(cat "$WORK/stdout")"
bbsince | grep -qF 'updated_on >= 2026-12-01T00:00:00+00:00' || fail "$L: the cutoff was not normalised"
bbmark
bbrun merged --base "$TRUNK" --since 2026-12-02T10:00Z
[ "$RC" = 0 ] && [ "$(jq -c 'map(.number)' "$WORK/stdout")" = '[971,970]' ] || fail "$L: minutes and Z"
bbsince | grep -qF 'updated_on >= 2026-12-02T10:00:00+00:00' || fail "$L: Z was not normalised"
bbrun merged --base "$TRUNK" --since 2026-12-03T10:00:00+02:00
[ "$RC" = 0 ] && [ "$(jq -c 'map(.number)' "$WORK/stdout")" = '[970]' ] || fail "$L: an offset $(cat "$WORK/stdout")"
git -C "$MAIN" tag -d abcdef123456 >/dev/null

L="bitbucket: by-branch names this repository's PRs and stops on the parent's"
bbfresh bybranch
bbpr 980 feature/BB-b "$TRUNK" false
bbpr 981 feature/BB-b "$TRUNK" false "" DECLINED
bbpr 982 feature/BB-b "$TRUNK" false fork
bbrun by-branch feature/BB-b
[ "$RC" = 0 ] && [ "$(cat "$WORK/stdout")" = "980 981" ] || fail "$L: exit $RC $(cat "$WORK/stdout")"
bbrun by-branch feature/BB-none
[ "$RC" = 0 ] && [ "$(cat "$WORK/stdout")" = none ] || fail "$L: none"
echo '{"uuid": "{aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee}", "full_name": "upstream/widgets"}' > "$BB_DIR/parent.json"
bbrun by-branch feature/BB-b
[ "$RC" = 0 ] && [ "$(cat "$WORK/stdout")" = "980 981" ] || fail "$L: an empty parent list"
bbpr 7 feature/BB-b main false
bbset 7 '.destination.repository = {uuid: "{aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee}", full_name: "upstream/widgets"}'
jq -s . "$BB_DIR/pr-7.json" > "$BB_DIR/parent-prs.json"; rm -f "$BB_DIR/pr-7.json"
bbrun by-branch feature/BB-b
[ "$RC" = 4 ] && [ ! -s "$WORK/stdout" ] && has "targets upstream/widgets (#7)" "$WORK/out" \
  || fail "$L: an open request to the parent exit $RC"
BB_PARENT_CODE=403 bbrun by-branch feature/BB-b
[ "$RC" = 4 ] && [ ! -s "$WORK/stdout" ] || fail "$L: a denied parent list exit $RC"

L="bitbucket: an unusable answer is a failed read"
bbfresh unusable
bbpr 990 feature/BB-u "$TRUNK" true
for body in '{"page":1}' '{"values":[{"state":"OPEN"}]}' \
  '{"values":[{"id":5,"state":"OPEN","source":{"branch":{"name":"feature/BB-u"},"repository":{"full_name":"x/y"}},"destination":{"branch":{"name":"develop"},"repository":{"uuid":"{11111111-2222-3333-4444-555555555555}"}}}]}'; do
  bbzero; BB_CODE=200 BB_BODY="$body" BB_FAIL_AT=2 run "$MAIN" $PR by-branch feature/BB-u
  expect 4 "not usable" "$L: $body"
done
bbmark
bbzero; BB_CODE=200 BB_BODY='not json' BB_FAIL_AT=2 run "$MAIN" $PR publish 990
expect 4 "is not a pull request" "$L: a non-JSON PR"
bbpr 991 feature/BB-u "$TRUNK" true; bbset 991 '.id = 992'
run "$MAIN" $PR body-set 991 "$WORK/nb.md"
expect 4 "is not a pull request" "$L: another id"
! bbsince | grep -q '^curl PUT' || fail "$L: a write followed an unusable read"

L="bitbucket: preflight prints its problems and exits 0"
mkdir -p "$WORK/nocurl"
IFS=: read -r -a pdirs <<<"$PATH"
for d in "${pdirs[@]}"; do
  for x in "$d"/*; do
    b="${x##*/}"
    [ "$b" != curl ] && [ -x "$x" ] && [ ! -e "$WORK/nocurl/$b" ] && ln -s "$x" "$WORK/nocurl/$b" || true
  done
done
PATH="$WORK/nocurl" run "$MAIN" $PR preflight
expect 0 "curl not on PATH" "$L: no curl"
unset BITBUCKET_TEAM_TOKEN
run "$MAIN" $PR preflight
expect 0 "BITBUCKET_TEAM_TOKEN not found" "$L: no token"
export BITBUCKET_TEAM_TOKEN=tok-zeta-494
BB_WANT_TOKEN=other run "$MAIN" $PR preflight
expect 0 "refused the team credential (401)" "$L: a 401"
bbmark
bbzero; BB_EXIT=28 BB_FAIL_AT=1 run "$MAIN" $PR preflight
expect 0 "curl exit 28" "$L: a timeout"
bbsince | grep -q ' mt=30' || fail "$L: no --max-time on the timed-out call"
run "$MAIN" $PR preflight
expect 0 "" "$L: all good"
[ ! -s "$WORK/out" ] || fail "$L: printed something when all is good"

L="bitbucket: the merge check and the integrator refuse closed before any push"
pushes0="$(grep -c 'push' "$GIT_LOG" || true)"; trunk0="$(bare rev-parse "refs/heads/$TRUNK")"
run "$MAIN" $MC alfa
expect 2 "unknown merge mode 'closed'" "$L: the merge check"
run "$MAIN" $IT alfa
expect 2 "unknown merge mode 'closed'" "$L: the integrator"
[ "$(grep -c 'push' "$GIT_LOG" || true)" = "$pushes0" ] || fail "$L: a push was attempted"
[ "$(bare rev-parse "refs/heads/$TRUNK")" = "$trunk0" ] || fail "$L: the trunk moved"

L="bitbucket: the validator judges a closed-mode PR as push"
bbfresh validate
smoke_gh_commit feature/BB-v bbv
rev="$(bare rev-parse refs/heads/feature/BB-v)"
bbpr 960 feature/BB-v "$TRUNK" true "" OPEN "${rev:0:12}"
vcheck() {  # vcheck <expected draft>
  run "$MAIN" bash -c 'root=$1; BRANCH=feature/BB-v; LINE=$2; ADO_WAIT=0; ADO_POLL=0
    team_cancelled() { return 1; }; cancel_exit() { exit 9; }
    . .claude/lib/team-validate.sh; check_pr 960 "$3" "$4"' _ "$MAIN" "$TRUNK" "$rev" "$1"
}
vcheck true
expect 0 "" "$L"
vcheck false
[ "$RC" != 0 ] && has "isDraft is not false" "$WORK/out" || fail "$L: a draft PR expected published, exit $RC"

L="bitbucket: the probe refuses before any push"
PB="$SRC/.claude/lib/bitbucket-push-probe.sh"
bash -n "$PB" || fail "$L: syntax"
! grep -nE '^[^#]*(--force|push -f|--mirror|/merge["'"'"'/ ]|/merge$|/decline)' "$PB" || fail "$L: a forbidden call"
! grep -nE '^[^#]*push[^_].*\+' "$PB" || fail "$L: a forced refspec"
[ "$(grep -c '^[^#]*probe_push ' "$PB")" = 2 ] || fail "$L: the pushes are not the two probe_push calls"
bbfresh probe
mkdir -p "$WORK/pbin" "$WORK/probe-run" "$WORK/probe-team/.agents/team"
ln -sf "$WORK/bin/curl" "$WORK/pbin/curl"
echo '{}' > "$WORK/probe-team/.agents/team/team.json"
PP="$WORK/pbin:${PATH//"$WORK/bin:"/}"
refs0="$(bare for-each-ref)"
probe() {  # probe [env assignments…] — the probe from a scratch dir, the real git, the curl stub
  run "$WORK/probe-run" env PATH="$PP" BB_REPO=acme/widgets BB_TARGET="$TRUNK" BITBUCKET_TEAM_TOKEN=tok-zeta-494 \
    CLAUDE_PROJECT_DIR= "$@" bash "$PB"
}
bbmark
probe CLAUDE_PROJECT_DIR="$WORK/probe-team"
[ "$RC" != 0 ] && has "STOP: the probe is Operator-run" "$WORK/out" && has "Operator" "$WORK/out" \
  || fail "$L: a team checkout, exit $RC"
[ -z "$(bbsince)" ] || fail "$L: a team checkout reached the host"
bbrepo '.is_private = false'
probe
[ "$RC" != 0 ] && has "is not private" "$WORK/out" || fail "$L: a public repository, exit $RC"
bbrepo '.'
probe GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.https://x-token:tok-zeta-494@bitbucket.org/acme/widgets.git.pushInsteadOf" \
  GIT_CONFIG_VALUE_0="git@ssh.bitbucket.org:acme/widgets.git"
[ "$RC" != 0 ] && has "is not the API's clone link" "$WORK/out" || fail "$L: a rewritten origin, exit $RC"
! grep -rqE 'tok-zeta-494|x-token' "$WORK/out" "$WORK/probe-run" || fail "$L: the token or the user info was printed"
! bbsince | grep -q '^curl POST' || fail "$L: a PR was created"
[ "$(bare for-each-ref)" = "$refs0" ] || fail "$L: the origin's refs changed"

L="bitbucket: the blocks render with no placeholder left"
set +e
( . "$MAIN/.claude/lib/team-pr-render.sh"
  team_pr_render bitbucket "$MAIN/.claude/team/pr" "Bitbucket repository" h auto \
    "{{PR_CREATE}} {{PR_CREATE_READY}} {{PR_BODY_GET}} {{PR_BODY_SET}} {{PR_PUBLISH}} {{PR_TOOL}}" ) \
  > "$WORK/out" 2>&1
RC=$?; set -e
expect 0 "never merge or decline the pull request" "$L"
! has "{{PR_" "$WORK/out" || fail "$L: a placeholder is left"

BB_DIR="$WORK/bb"
SMOKE_ORIGIN=github
setprofile
unset BITBUCKET_TEAM_TOKEN
echo "PASS [bitbucket]"

L="contract: no merge verb and no force in an adapter"
for f in team-pr.sh team-pr-github.sh team-pr-azure-devops.sh team-pr-gitlab.sh team-pr-bitbucket.sh; do
  [ -f "$SRC/.claude/lib/$f" ] || fail "$L: $f is missing"
  ! grep -nE '^[^#]*(pr merge|--admin|--force|--auto-complete|--status completed|git rebase)' \
    "$SRC/.claude/lib/$f" | grep -v 'Bash(gh pr merge\*)' || fail "$L: $f"
done
! grep -nE '^[^#]*(mr merge|/merge["'"'"' ]|auto_merge|merge_when_pipeline_succeeds|git push|--paginate)' \
  "$SRC/.claude/lib/team-pr-gitlab.sh" | grep -v 'Bash(glab mr merge\*)' || fail "$L: team-pr-gitlab.sh"
! grep -E 'pr merge|--admin|--force|--auto-complete|--status completed' "$GH_LOG" "$STUB_LOG" "$GL_LOG" \
  || fail "$L: a stub log"
! grep -E 'mr merge|/merge( |$)|auto_merge|merge_when_pipeline_succeeds' "$GL_LOG" || fail "$L: the glab log"
! grep -nE '^[^#]*(/merge|/decline|--force|git push|-L |--location)' "$SRC/.claude/lib/team-pr-bitbucket.sh" \
  || fail "$L: team-pr-bitbucket.sh"
! grep -E '/merge|/decline' "$BB_LOG" || fail "$L: the curl log"

# ================================================================================================
# (G) the dispatcher — unknown provider, no default arm, profile root
# ================================================================================================
SMOKE_ORIGIN=github
GC="$WORK/gclone"
"$REAL_GIT" clone --quiet "$WORK/origin.git" "$GC"
smoke_profile "$GH_PROFILE" > "$GC/.claude/project-profile.json"
git -C "$GC" add .claude/project-profile.json
git -C "$GC" commit --quiet -m "clone profile: github" || true

L="dispatch: an unknown provider exits 2 in every caller"
UNK="teams.pr_provider=nosuch must be none|azure-devops|bitbucket|github|gitlab"
setprofile "$GH_PROFILE | .teams.pr_provider = \"nosuch\""
n0="$(hostcalls)"
run "$MAIN" $PR state 8;  expect 2 "$UNK" "$L: team-pr.sh state"
run "$MAIN" $PR facts;    expect 2 "$UNK" "$L: team-pr.sh facts"
run "$MAIN" $TR alfa check "$WORK/no-record.json"; expect 2 "$UNK" "$L: team-run.sh"
run "$MAIN" $NEXT alfa L2 feature/L2-next origin/base-pr brainstorm --ticket-file "$WORK/tkt2/ticket.json"
expect 2 "$UNK" "$L: team-next.sh"
run "$MAIN" $MC alfa;     expect 2 "$UNK" "$L: merge check"
run "$MAIN" bash .claude/lib/team-lead.sh materialize alfa; expect 2 "$UNK" "$L: team-lead.sh materialize"
( W="$WORK/psw"; mkdir -p "$W"; : > "$W/errors"
  err() { printf '%s\n' "$*" >> "$W/errors"; }; age() { echo 0; }
  . "$MAIN/.claude/lib/team-lib.sh"; . "$MAIN/.claude/lib/team-pr-state.sh"
  unset TEAM_DASH_CACHE TEAM_DASH_PR_PROVIDER TEAM_DASH_MERGE_MODE; root="$MAIN"
  cd "$GC"; pr_state "$GC" alfa 8 ) > "$WORK/out" 2>&1
[ "$(cat "$WORK/out")" = unknown ] || fail "$L: pr_state does not report unknown"
set +e
( . "$MAIN/.claude/lib/team-pr-render.sh"; team_pr_render "" "$MAIN/.claude/team/pr" k h auto x ) \
  > "$WORK/out" 2>&1
RC=$?; set -e
expect 1 "no PR provider" "$L: team_pr_render"
[ "$(hostcalls)" = "$n0" ] || fail "$L: an unknown provider reached the host"

L="dispatch: no default arm in the seven places"
! grep -nE 'TEAM_PR_PROVIDER" *!?= *"?(github|azure-devops)|case "\$TEAM_PR_PROVIDER"|TEAM_DASH_PR_PROVIDER|pr_provider // "azure-devops"|team_pr_json|team_ado_coords|team_pr_identity|provider=azure-devops' \
  "$SRC/.claude/lib/"{team-next.sh,team-run.sh,team-run-lead.sh,team-validate.sh,team-merge-check.sh,team-pr-state.sh,team-lead.sh,team-pr-render.sh,team-snapshot.sh,team-snapshot-teams.sh} \
  || fail "$L"

L="dispatch: a non-adapter team-pr file is not a provider"
for p in render state ado ../x GitHub; do
  setprofile "$GH_PROFILE | .teams.pr_provider = \"$p\""
  run "$MAIN" $PR facts
  expect 2 "teams.pr_provider=$p must be none|" "$L: $p"
done

L="dispatch: TEAM_PR_PROFILE_ROOT selects the main checkout's provider"
setprofile '.teams.pr_provider = "azure-devops"'
echo '{"schema": 1}' > "$GC/.claude/project-profile.json"
git -C "$GC" commit --quiet -am "clone profile: no teams block"
run "$GC" env TEAM_PR_PROFILE_ROOT="$MAIN" bash "$MAIN/.claude/lib/team-pr.sh" facts
expect 0 '"provider":"azure-devops"' "$L"
run "$GC" bash "$MAIN/.claude/lib/team-pr.sh" facts
expect 2 "no teams profile" "$L: without the variable the clone's profile counts"

L="dispatch: none answers not offered"
NONE_M="error: not offered — teams.pr_provider=none: the PR layer is off — team-pr.sh needs pr_provider=github"
setprofile "$GH_PROFILE | .teams.pr_provider = \"none\""
nrun "$MAIN" $PR state 8
nexpect "$NONE_M" "$L"
nrun "$MAIN" $PR facts
nexpect "$NONE_M" "$L: every verb"
echo "PASS $L"

L="claim refs: pr_provider none skips the PR check"
NONE_SKIP="pr-check skipped (teams.pr_provider=none: the PR layer is off — team-pr.sh needs pr_provider=github — the branch check stands alone)"
setprofile "$GH_PROFILE | .teams.pr_provider = \"none\" | .teams.tracker = \"jira\""
refs_skips ABC-17 "$NONE_SKIP" "$L"
echo "PASS $L"
L="claim refs: a skipped PR check keeps the branch line on stdout"
nrun "$MAIN" bash .claude/lib/team-claim.sh refs AB-791
[ "$RC" = 0 ] || fail "$L: exit $RC"
printf '%s\n' "branch feature/AB-791-pushed" "$NONE_SKIP" | cmp -s - "$WORK/stdout" || fail "$L: stdout differs"
! grep -qF "$NONE_SKIP" "$WORK/stderr" || fail "$L: the skip line is on stderr"
echo "PASS $L"

setprofile; SMOKE_ORIGIN=github
cp "$WORK/az.generic" "$WORK/bin/az"
echo "PASS [dispatch]"

# ================================================================================================
# (C13) nothing in this suite ever merged or forced anything through gh or git
# ================================================================================================
! grep -E 'pr merge|mr merge|--admin|--force' "$GH_LOG" "$STUB_LOG" "$GIT_LOG" "$GL_LOG" \
  || fail "a stub log contains a merge/admin/force call"
for f in team-pr.sh team-pr-github.sh team-pr-azure-devops.sh team-pr-gitlab.sh team-integrate.sh team-integrate-lock.sh team-integrate-lib.sh team-starter-land.sh; do
  ! grep -nE '^[^#]*(pr merge|--admin|--force|git rebase)' "$SRC/.claude/lib/$f" | grep -v 'Bash(gh pr merge\*)' \
    || fail "$f carries a merge/admin/force/rebase call"
done

echo "team-pr-smoke: OK"
