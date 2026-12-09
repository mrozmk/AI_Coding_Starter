#!/usr/bin/env bash
# Lands a team's starter half: merges the run's starter worktree branch into the starter's `main`
# (--no-ff), pushes exactly that merge commit, then removes the worktree and the local branch.
#
# Usage: bash .claude/lib/team-starter-land.sh <team> [--starter <path>] [--worktree <path>] [--resolved <merge sha>]
#   e.g. bash .claude/lib/team-starter-land.sh alfa
#   --starter <path>:  the starter checkout (default: teams.starter_root, relative to the repo root)
#   --worktree <path>: the registered starter worktree to land (default: <starter>-<team>-<ticket>)
#   --resolved <sha>:  land the merge commit the Supervisor resolved and committed on the starter's
#                      main after a conflict (exit 5 or an enforced-policy conflict)
#
# Run from the main checkout of the project that develops the starter (opt-in:
# `teams.starter_root`), after the run's `accepted` event and before team-merge-check.sh.
#
# Order: opt-in · the run is accepted and idle · the starter checkout is the starter_repo (fetch and
# push URL) · the worktree and its branch from git's worktree registry · the starter is clean, on
# main, not mid-merge · fetch, fast-forward, main = origin/main · overlap check (every PR provider but
# none; team-overlap.sh) · the merge policy gate (team-merge-policy.sh --gate land; silent unless enforce)
# · the settings check of the starter half (team_settings_diff.py, #475) · merge --no-ff of the
# worktree tip · the merge tree is the tree the gate evaluated · the settings check of the merge
# commit · push that merge commit · verify origin main · the landing receipt
# (.agents/team/overlap/<team>-<run>.starter.json) · remove the worktree, delete the branch.
# --resolved replaces the fast-forward and the merge: the merge's shape (parents origin/main and
# the tip, local main at it) · the conflict replay (it changes only conflicted paths) · overlap check
# (required) · the merge policy gate · the settings of the tip and of the merge · push that commit.
#
# Exit: 0 landed (the cleanup lines tell the rest)
#   2 usage / not configured / starter checkout missing or not the starter_repo (fetch or push URL)
#   3 refused, nothing merged or pushed (main may be fast-forwarded to origin/main; an overlap
#   review due or unresolved; a merge policy refusal; a settings refusal or check failure of the
#   starter half); in --resolved mode: refused, not pushed · 4 merged locally, push refused, the
#   merge tree differs from the evaluated one or the merge writes settings the checked tip did not;
#   in --resolved mode: push refused — stop for the Operator · 5 merge conflict left for the
#   Supervisor · 6 landed and pushed, the overlap receipt not written — rerun before the merge check
# Never --force, never branch -D, never merge --abort. Bash 3.2 compatible (macOS /bin/bash).
set -euo pipefail

usage() { sed -n '2,35p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
die() { echo "error: $2" >&2; exit "$1"; }

TEAM=""; ST_OPT=""; WT_OPT=""; RS_OPT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --starter)  ST_OPT="${2:-}"; shift 2 || usage; [ -n "$ST_OPT" ] || usage ;;
    --worktree) WT_OPT="${2:-}"; shift 2 || usage; [ -n "$WT_OPT" ] || usage ;;
    --resolved) RS_OPT="${2:-}"; shift 2 || usage; [[ "$RS_OPT" =~ ^[0-9a-f]{7,40}$ ]] || usage ;;
    -*)         usage ;;
    *)          [ -z "$TEAM" ] || usage; TEAM="$1"; shift ;;
  esac
done
[ -n "$TEAM" ] || usage

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(git rev-parse --show-toplevel 2>/dev/null)" || die 2 "not inside a git checkout"

# ---- 1. opt-in: only the project that develops the starter has a starter half -------------------

SR="$(jq -r '.teams.starter_root // empty' "$root/.claude/project-profile.json" 2>/dev/null)" || SR=""
[ -n "$SR" ] || die 2 "not configured — teams.starter_root names no starter checkout (only the\
 project that develops the starter has a starter half)"
case "$SR" in /*) ;; *) SR="$root/$SR" ;; esac

# ---- 2. the run is accepted and idle (the same rule integrate applies next) ---------------------

. "$HERE/team-profile.sh"
. "$HERE/team-integrate-lib.sh"
CLONE="$(team_clone_dir "$TEAM" "$root")" || die 2 "cannot resolve the clone of team $TEAM"
TD="$CLONE/.agents/team"
[ -f "$TD/team.json" ] || die 3 "no team clone at $CLONE"
TICKET="$(jq -r '.ticket // ""' "$TD/team.json")" || die 3 "cannot read $TD/team.json"
MODE="$(jq -r '.mode // "brainstorm"' "$TD/team.json")" || die 3 "cannot read $TD/team.json"
RUN="$(cat "$TD/run" 2>/dev/null || true)"
team_run_ready "$TEAM" "$CLONE" "$RUN" "$MODE" || exit 3

# ---- 3. the starter checkout is the starter_repo ------------------------------------------------

ST="${ST_OPT:-$SR}"
[ -d "$ST" ] || die 2 "no starter checkout at $ST"
ST="$(cd "$ST" && pwd -P)"
top="$(git -C "$ST" rev-parse --show-toplevel 2>/dev/null)" || die 2 "$ST is not a git checkout"
[ "$(cd "$top" && pwd -P)" = "$ST" ] || die 2 "$ST is not the top of its checkout ($top)"
gd="$(cd "$ST" && cd "$(git rev-parse --git-dir)" && pwd -P)" || die 2 "cannot read the git dir of $ST"
gcd="$(cd "$ST" && cd "$(git rev-parse --git-common-dir)" && pwd -P)" \
  || die 2 "cannot read the common git dir of $ST"
[ "$gd" = "$gcd" ] || die 2 "$ST is a linked worktree, not the starter's main checkout"

# norm_repo <url> → `gh:<owner>/<repo>` for a GitHub URL, `path:<canonical dir>` for a local
# origin, empty otherwise. Two namespaces that never collide.
norm_repo() {
  local u="$1" p
  case "$u" in
    https://github.com/*|git@github.com:*|ssh://git@github.com/*)
      p="${u#https://github.com/}"; p="${p#git@github.com:}"; p="${p#ssh://git@github.com/}"
      p="${p%/}"; p="${p%.git}"
      case "$p" in
        */*/*|/*|*/|'') ;;
        */*) printf 'gh:%s\n' "$(printf '%s' "$p" | tr '[:upper:]' '[:lower:]')" ;;
      esac ;;
    file://*)
      p="${u#file://}"
      if [ -d "$p" ]; then printf 'path:%s\n' "$(cd "$p" && pwd -P)"; fi ;;
    /*)
      if [ -d "$u" ]; then printf 'path:%s\n' "$(cd "$u" && pwd -P)"; fi ;;
  esac
  return 0
}
SREPO="$(jq -r '.starter_repo // ""' "$root/.claude/.starter-sync.json" 2>/dev/null)" || SREPO=""
want="$(norm_repo "$SREPO")"
[ -n "$want" ] || die 2 "no usable starter_repo in .claude/.starter-sync.json ('$SREPO')"
fetch_url="$(git -C "$ST" remote get-url origin 2>/dev/null)" || die 2 "$ST has no origin remote"
push_urls="$(git -C "$ST" remote get-url --push --all origin 2>/dev/null)" \
  || die 2 "cannot read the push URL of origin in $ST"
while IFS= read -r u; do
  [ -n "$u" ] || continue
  [ "$(norm_repo "$u")" = "$want" ] \
    || die 2 "origin of $ST points at $u, not the starter_repo $SREPO"
done <<EOF
$fetch_url
$push_urls
EOF

# ---- 4. the worktree from git's registry --------------------------------------------------------

# reg_records → one line per registered worktree: <canonical path> TAB <path> TAB <head> TAB <branch
# ref or `detached`>. Parsed from `-z` records (an empty field ends a record).
reg_records() {
  local raw l p="" h="" b="" c
  raw="$(git -C "$ST" worktree list --porcelain -z | tr '\0' '\n')" || return 1
  emit() {
    [ -n "$p" ] || return 0
    c="$p"; [ ! -d "$p" ] || c="$(cd "$p" && pwd -P)"
    printf '%s\t%s\t%s\t%s\n' "$c" "$p" "$h" "${b:-detached}"
  }
  while IFS= read -r l; do
    case "$l" in
      "worktree "*) p="${l#worktree }" ;;
      "HEAD "*)     h="${l#HEAD }" ;;
      "branch "*)   b="${l#branch }" ;;
      "")           emit; p=""; h=""; b="" ;;
    esac
  done <<<"$raw"
  emit
}
REG="$(reg_records)" || die 3 "cannot read the worktree registry of $ST"
TAB="$(printf '\t')"
if [ -n "$WT_OPT" ]; then
  [ -d "$WT_OPT" ] || die 3 "--worktree $WT_OPT is not a directory"
  want_wt="$(cd "$WT_OPT" && pwd -P)"
  hits="$(printf '%s\n' "$REG" | awk -F'\t' -v w="$want_wt" '$1 == w')"
  what="the registered worktree $want_wt"
else
  target="$(basename "$ST")-$TEAM-$TICKET"
  hits="$(printf '%s\n' "$REG" | awk -F'\t' -v t="$target" '{ n = split($1, a, "/") } a[n] == t')"
  what="a registered worktree named $target (pass --worktree <path> for another name)"
fi
case "$(printf '%s' "$hits" | grep -c . || true)" in
  0) die 3 "no starter worktree found: expected $what in $ST" ;;
  1) ;;
  *) die 3 "more than one starter worktree matches: $(printf '%s' "$hits" | cut -f2 | tr '\n' ' ')" ;;
esac
WC="$(printf '%s' "$hits" | cut -f1)"; W="$(printf '%s' "$hits" | cut -f2)"
TIP="$(printf '%s' "$hits" | cut -f3)"; wref="$(printf '%s' "$hits" | cut -f4)"
[ "$WC" != "$ST" ] || die 3 "$W is the starter's main checkout, not a team worktree"
case "$wref" in
  refs/heads/*) WB="${wref#refs/heads/}" ;;
  *) die 3 "worktree $W has a detached HEAD at $TIP — no branch to land" ;;
esac
[ -n "$TIP" ] || die 3 "worktree $W names no HEAD"
# The rerun the recovery messages print: the same starter and worktree selection as this run.
RERUN="bash .claude/lib/team-starter-land.sh $(printf '%q' "$TEAM")"
[ -z "$ST_OPT" ] || RERUN="$RERUN --starter $(printf '%q' "$ST")"
[ -z "$WT_OPT" ] || RERUN="$RERUN --worktree $(printf '%q' "$W")"

# KEEP: the starter's long-lived branches are never landed from (nor deleted).
# keep_check <dir> → runs <dir>'s branch-model.sh against <dir>'s CLAUDE.md; dies on a KEEP branch.
keep_check() {
  local keep="main release master trunk develop" krc=0 kf
  kf="$(cd "$1" && bash .claude/lib/branch-model.sh fields 2>&1)" || krc=$?
  case "$krc" in
    0) keep="$keep $(printf '%s\n' "$kf" | sed -nE 's/^(trunk|integration|maintenance|protected)=//p' \
         | tr '\n' ' ')" ;;
    3) ;;
    *) die 3 "branch model of the starter unreadable: $(printf '%s' "$kf" | head -n 1)" ;;
  esac
  case " $keep " in *" $WB "*) die 3 "worktree $W is on $WB, a long-lived branch — nothing to land" ;; esac
}
# In --resolved mode the checkout may already hold the merge's helpers: read them from origin/main (6r).
[ -n "$RS_OPT" ] || keep_check "$ST"

# ---- 5. the starter checkout is clean, on main, not mid-merge -----------------------------------

# Stdout only: with GIT_GRAFT_FILE exported by the merge check git prints a deprecation hint on
# stderr, which a 2>&1 capture would read as a dirty checkout; stderr is shown only on a failed status.
st_rc=0; st_out="$(git -C "$ST" status --porcelain 2>/dev/null)" || st_rc=$?
[ "$st_rc" = 0 ] \
  || die 3 "cannot read the status of $ST (git exit $st_rc): $(git -C "$ST" status --porcelain 2>&1 >/dev/null)"
[ -z "$st_out" ] || die 3 "starter checkout $ST is dirty — commit or clean it first"
cur="$(git -C "$ST" symbolic-ref --short -q HEAD 2>/dev/null || true)"
[ "$cur" = main ] || die 3 "starter checkout $ST is on ${cur:-a detached HEAD}, not main"
if git -C "$ST" rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1; then
  die 3 "starter checkout $ST is in the middle of a merge"
fi

# ---- 6. fetch, fast-forward, main = origin/main -------------------------------------------------

tip0="$(git -C "$ST" rev-parse main)"
fo="$(git -C "$ST" fetch --quiet origin main 2>&1)" || die 3 "fetch of origin main failed: $fo"
# Another session may switch the shared checkout while we fetched: nothing has moved yet.
[ "$(git -C "$ST" branch --show-current)" = main ] && [ "$(git -C "$ST" rev-parse main)" = "$tip0" ] \
  || die 3 "starter checkout $ST changed during the fetch — nothing moved, rerun"
# ff_main <rev> → fast-forward main to <rev>; a local main ahead of it is refused.
ff_main() {
  local mo
  mo="$(git -C "$ST" merge --ff-only --no-overwrite-ignore --quiet "$1" 2>&1)" \
    || die 3 "cannot fast-forward main to origin/main: $mo"
  if [ "$(git -C "$ST" rev-parse main)" != "$(git -C "$ST" rev-parse "$1")" ]; then
    echo "local main is ahead of origin/main (unpushed):" >&2
    git -C "$ST" log --oneline "$1..main" | sed 's/^/  /' >&2
    die 3 "push or reconcile the starter's main first — another landing is never published from here — a resolved conflict merge is landed with --resolved <its sha>; if that is a merge this lander left (a refused push, or a settings stop after its merge), do not push it as is: run the settings check on the final commit (python3 -I .claude/lib/team_settings_diff.py <starter> <main checkout> <origin/main sha> <final sha>; exit 0 → push exactly that sha; exit 1 with a — refuse: verdict → only on the Operator's word after they read that diff; anything else → no push), with the overlap check and the merge-policy gate (enforce) first as the exit-4 recovery says"
  fi
}
# project_pins <outcome> → PB PL PS PT LAST PW: the project branch and line on origin, the source
# being the accepted work (the merge check's source-identity rule); refusals end in <outcome>.
project_pins() {
  local pls arec
  PB="$(jq -r '.branch // ""' "$TD/team.json")"; PL="$(jq -r '.line // ""' "$TD/team.json")"
  git -C "$CLONE" fetch --quiet origin "refs/heads/$PB" "refs/heads/$PL" 2>/dev/null \
    || die 3 "cannot fetch $PB / $PL in $CLONE — $1"
  pls="$(git -C "$CLONE" ls-remote origin "refs/heads/$PB" "refs/heads/$PL" 2>/dev/null)" \
    || die 3 "cannot read origin's $PB / $PL from $CLONE — $1"
  PS="$(awk -v r="refs/heads/$PB" '$2 == r {print $1}' <<<"$pls")"
  PT="$(awk -v r="refs/heads/$PL" '$2 == r {print $1}' <<<"$pls")"
  [ -n "$PS" ] && [ -n "$PT" ] || die 3 "project branch $PB or line $PL absent on origin — $1"
  LAST="$(team_mode_last_role "$MODE" "$CLONE")"
  arec="$(ls -1 "$TD/runs/$(team_ie_run_ref "$TD" "$RUN")/$LAST-"*.json.accepted 2>/dev/null | tail -n 1)" || arec=""
  PW="$(jq -r '.output_rev // ""' "${arec%.accepted}" 2>/dev/null || true)"
  [ -n "$PW" ] && [ "$PS" = "$PW" ] \
    || die 3 "project branch tip $PS is not the accepted $LAST revision ${PW:-<none>} — $1"
}
# run_overlap <outcome> <rerun> → the cross-run overlap check on OPINS; a refusal ends in <outcome>.
run_overlap() {
  local orc=0 oout res dig
  oout="$(cd "$root" && bash "$HERE/team-overlap.sh" check "$TEAM" "${OPINS[@]}" --save-list 2>&1)" || orc=$?
  printf '%s\n' "$oout"
  [ "$orc" != 0 ] || return 0
  res="$(grep -m1 '^overlap:' <<<"$oout" || true)"
  dig="$(sed -n 's/^list: //p' <<<"$oout" || true)"
  # No list: the check stopped before the core, so no review can clear it.
  [ -n "$dig" ] || die 3 "${res:-overlap: unresolved — overlap check exit $orc} — refused, $1; no list to review: fix the cause above, then rerun: $2"
  die 3 "${res:-overlap: unresolved — overlap check exit $orc} — refused, $1; record a review:
  bash .claude/lib/team-overlap.sh record $(printf '%q' "$TEAM")$(printf ' %q' "${OPINS[@]}") --list $dig --by <who> --note \"<what you read>\"
  then rerun: $2"
}
# run_gate → grc, gout: the merge policy gate (#453) on GPINS; silent unless the policy is enforce.
run_gate() {
  grc=0
  gout="$(cd "$root" && bash "$HERE/team-merge-policy.sh" "$TEAM" --gate land --run "$RUN" "${GPINS[@]}" 2>&1)" || grc=$?
}
# gate_tree <outcome> → ETREE, the tree a pass line of gout evaluated (none when the gate was silent);
# an answer it cannot read ends in <outcome>.
gate_tree() {
  [ -n "$gout" ] || return 0
  case "$gout" in "merge policy: proceed"*|"merge policy: approved"*) ;;
    *) die 3 "unrecognised merge policy answer: $gout — $1" ;; esac
  ETREE="$(sed -n 's/.* · starter-tree \([0-9a-f]*\)$/\1/p' <<<"$gout")"
  [ -n "$ETREE" ] || die 3 "unrecognised merge policy answer: $gout — $1"
}
team_profile_load "$root"
FRESH=0 SPRE="" ETREE=""

if [ -z "$RS_OPT" ]; then
ff_main origin/main

# ---- 7. the merge (or the one already there) ----------------------------------------------------

if git -C "$ST" merge-base --is-ancestor "$TIP" main; then
  M="$(git -C "$ST" rev-list --merges --parents --reverse --ancestry-path "$TIP..main" \
    | awk -v t="$TIP" '$3 == t && m == "" { m = $1 } END { if (m != "") print m }')"
  if [ -n "$M" ]; then
    echo "already merged: $WB in main, M=$M"
  else
    echo "already in main: $WB @ $TIP (no merge commit names it as second parent), main at\
 $(git -C "$ST" rev-parse main)"
  fi
else
  echo "$WB @ $TIP"
  git -C "$ST" log --oneline "main..$TIP" | sed 's/^/  /'
  OM="$(git -C "$ST" rev-parse origin/main)"
  # 7a. The cross-run overlap check (every PR adapter, #394/#410/#490): both repos, before the merge. It is pinned to OM,
  # and the test below refuses a main that moved since, so the merge parent is the checked target.
  if [ "${TEAM_PR_PROVIDER:-none}" != none ]; then
    project_pins "nothing merged"
    OPINS=(--starter "$ST" --worktree "$W" --starter-source "$TIP" --starter-target "$OM" --source "$PS" --target "$PT")
    run_overlap "nothing merged" "$RERUN"
  else
    echo "overlap: not checked — provider ${TEAM_PR_PROVIDER:-none}"
  fi
  # 7b. The merge policy gate (#453): silent unless the trunk's policy is enforce; then the whole run
  # must be cleared (proceed, or the Operator's approve of exactly this revision) before the merge.
  GPINS=(--pin "starter=$TIP:$OM" --worktree "$W")
  [ -z "${PS:-}" ] || GPINS+=(--pin "project=$PS:$PT")
  run_gate
  if [ "$grc" != 0 ]; then
    # The policy saw the conflict in isolation, so no merge was started: say how to make and gate one.
    case "$gout" in *"merge conflict (starter)"*)
      die 3 "$gout — nothing merged; resolve by hand: git -C $ST merge --no-ff $TIP, resolve only the conflicted paths and commit, then rerun: $RERUN --resolved <the merge commit> (it runs the overlap check, the merge-policy gate and both settings checks on that merge and pushes it)" ;;
    esac
    die 3 "${gout:-merge policy: refused} — nothing merged"
  fi
  gate_tree "nothing merged"
  [ -z "$gout" ] || echo "$gout"
  # 7c. The starter half's settings (#475): the same classifier and outcome rule as the gate, before
  # the merge, so the lander never publishes a settings change nobody read. No approval flag: an
  # approved change is landed by hand (the recipe below), and the rerun finds it already merged.
  team_settings_verdict "$ST" "$root" "$OM" "$TIP"
  case "$TSV_KIND" in
    pass) [ -z "$TSV_TEXT" ] || echo "settings (starter): $TSV_TEXT"; SPRE="$TSV_TEXT" ;;
    refuse) die 3 "settings (starter): $TSV_TEXT — refused, nothing merged; needs the Operator: they read the starter half's settings diff (every settings file the verdict names by path too); on their word land by hand — first git -C $ST fetch origin main and confirm main = origin/main = $OM (moved → rerun the lander instead: a new pair needs a new verdict), git -C $ST merge --no-ff $TIP, commit, confirm its first parent is $OM and origin main is still $OM right before the push, then on that merge: the overlap check → the merge-policy gate (enforce) → the settings check → the push of exactly that commit (settings check: python3 -I .claude/lib/team_settings_diff.py $ST $root $OM <the merge commit>; exit 0 → push; exit 1 with a — refuse: verdict → push only on the Operator's word for that final verdict; anything else → no push; push: git -C $ST push origin <the merge commit>:refs/heads/main); then rerun: $RERUN" ;;
    *) die 3 "settings (starter): $TSV_TEXT — nothing merged, nothing to approve; rerun: $RERUN, then read the starter half's settings files" ;;
  esac
  [ "$(git -C "$ST" branch --show-current)" = main ] && [ "$(git -C "$ST" rev-parse main)" = "$OM" ] \
    || die 3 "starter checkout $ST changed before the merge — nothing merged, rerun"
  mrc=0
  mout="$(git -C "$ST" merge --no-ff --no-overwrite-ignore --no-edit \
    -m "Merge branch '$WB' (team $TEAM, #$TICKET)" "$TIP" 2>&1)" || mrc=$?
  if [ "$mrc" != 0 ]; then
    if git -C "$ST" rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1; then
      echo "CONFLICT: merging $WB into the starter's main stopped — nothing was pushed. Conflicted paths:"
      git -C "$ST" diff --name-only --diff-filter=U 2>/dev/null | sed 's/^/  /' || true
      cat <<EOF
Two ways on:
  (a) resolve the paths, commit on main (git -C $ST commit --no-edit), then rerun: $RERUN --resolved <the merge commit>
      — it lands that commit only when its parents are $OM and $TIP, it changes only the conflicted paths, and the overlap check, the merge-policy gate (enforce) and both settings checks pass; a refused settings check stops for the Operator
  (b) git -C $ST merge --abort, and stop and bring it to the Operator
The resolution may change what the port must ship: before the merge-check, compare each resolved
path that the team PR also carries (git -C $CLONE show <PR head>:<path> vs the starter's resolved
file); a difference means the PR needs the same resolution first — stop and bring it to the Operator.
EOF
      exit 5
    fi
    printf '%s\n' "$mout" | sed 's/^/  | /' >&2
    die 3 "git refused to start the merge of $WB — nothing merged"
  fi
  M="$(git -C "$ST" rev-parse HEAD)"
  FRESH=1
fi

else
# ---- 6r. --resolved: the merge the Supervisor resolved, read in an isolated ref-less repository ---
# No config of the checkout (a merge driver), no runtime config, attributes file, graft, replace ref
# or commit-graph takes part — the overlap core's hardened git (team_overlap.py).
BMD="$(mktemp -d "${TMPDIR:-/tmp}/starter-land-r.XXXXXX")" || die 3 "cannot create a scratch directory — not pushed"
trap 'rm -rf "$BMD"' EXIT
hgit_env() {
  env -u GIT_EXTERNAL_DIFF -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_ALTERNATE_OBJECT_DIRECTORIES \
    -u GIT_OBJECT_DIRECTORY -u GIT_CONFIG_COUNT -u GIT_CONFIG_PARAMETERS -u GIT_CONFIG \
    GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_ATTR_NOSYSTEM=1 GIT_NO_REPLACE_OBJECTS=1 \
    GIT_GRAFT_FILE=/dev/null GIT_OPTIONAL_LOCKS=0 LC_ALL=C git --no-replace-objects -c core.fsmonitor=false \
    -c core.hooksPath=/dev/null -c core.commitGraph=false -c core.attributesFile=/dev/null "$@"
}
hgit() { hgit_env -C "$BMD/replay.git" "$@"; }
# is_anc <a> <b> → rc 0 / 1; any other git answer stops.
is_anc() {
  local rc=0
  hgit merge-base --is-ancestor "$1" "$2" || rc=$?
  case "$rc" in 0|1) return "$rc" ;; *) die 3 "cannot compare $1 with $2 (git exit $rc) — not pushed" ;; esac
}
sobj="$(git -C "$ST" rev-parse --path-format=absolute --git-path objects)" \
  || die 3 "cannot read the object store of $ST — not pushed"
hgit_env init --bare -q --template= "$BMD/replay.git" >/dev/null 2>&1 \
  && mkdir -p "$BMD/replay.git/objects/info" \
  && printf '%s\n' "$sobj" > "$BMD/replay.git/objects/info/alternates" \
  || die 3 "cannot create the isolated replay repository — not pushed"
# With no refs there, a hex prefix resolves only against objects: a ref named like it selects nothing.
R="$(hgit rev-parse --verify -q "$RS_OPT^{commit}")" || die 3 "--resolved $RS_OPT is not one commit in $ST — not pushed"
case "$R" in "$RS_OPT"*) ;; *) die 3 "--resolved $RS_OPT is not one commit in $ST — not pushed" ;; esac
RERUN_R="$RERUN --resolved $(printf '%q' "$R")"
# The full tracking ref, never the origin/main shorthand a local tag or branch can shadow.
lr="$(git -C "$ST" ls-remote origin refs/heads/main 2>&1)" || die 3 "cannot read origin main of $ST: $lr — not pushed"
OM="$(awk '$2 == "refs/heads/main" { print $1; exit }' <<<"$lr")"
OT="$(git -C "$ST" rev-parse --verify -q refs/remotes/origin/main || true)"
[ -n "$OM" ] && [ "$OM" = "$OT" ] \
  || die 3 "the starter's origin/main tracking ref (${OT:-none}) is not what origin advertises (${OM:-none}) — not pushed"
rp="$(hgit rev-list --parents -n 1 "$R")" || die 3 "cannot read the parents of $R — not pushed"
rpp="${rp#"$R"}"; rpp="${rpp# }"
rpn="$(awk '{ print NF }' <<<"$rp")"; rp1="$(awk '{ print $2 }' <<<"$rp")"; rp2="$(awk '{ print $3 }' <<<"$rp")"
# KEEP from the published branch model, never the checkout's (it may already be R's).
mkdir -p "$BMD/bm/.claude/lib" || die 3 "cannot create a scratch directory — not pushed"
hgit cat-file blob "$OM:.claude/lib/branch-model.sh" > "$BMD/bm/.claude/lib/branch-model.sh" 2>/dev/null \
  || die 3 "branch model of the starter unreadable at origin/main $OM — not pushed"
cl="$(hgit ls-tree "$OM" -- CLAUDE.md)" || die 3 "starter CLAUDE.md at $OM unreadable — not pushed"
if [ -n "$cl" ]; then
  case "$cl" in "100644 blob "*|"100755 blob "*) ;; *) die 3 "starter CLAUDE.md at $OM unreadable — not pushed" ;; esac
  hgit cat-file blob "$OM:CLAUDE.md" > "$BMD/bm/CLAUDE.md" 2>/dev/null \
    || die 3 "starter CLAUDE.md at $OM unreadable — not pushed"
fi
keep_check "$BMD/bm"

if is_anc "$R" "$OM"; then
  # Already published: cleanup only, M = R (never a merge found by search).
  [ "$rpn" = 3 ] && [ "$rp2" = "$TIP" ] \
    || die 3 "--resolved $R has parents ${rpp:-none}, expected <origin/main> $TIP — not pushed"
  echo "already merged: $WB in main, M=$R (resolved, already on origin/main)"
  ff_main "$OM"
  M="$R"; FRESH=0
else
  cm="$(git -C "$ST" rev-parse main)"
  [ "$cm" = "$R" ] || die 3 "starter main is at $cm, not the resolved merge $R — not pushed"
  if [ "$rp" != "$R $OM $TIP" ]; then
    [ "$rpn" = 3 ] && [ "$rp2" = "$TIP" ] \
      && die 3 "origin main moved to $OM since the merge (first parent $rp1) — not pushed; the merge would have to be remade on the new origin/main — stop for the Operator"
    die 3 "--resolved $R has parents ${rpp:-none}, expected $OM $TIP — not pushed"
  fi
  # The conflict binding: R is a real conflict's resolution and changes only the conflicted paths.
  rrc=0
  hgit --attr-source "$OM" merge-tree --write-tree --name-only --no-messages -z "$OM" "$TIP" \
    > "$BMD/replay.out" 2> "$BMD/replay.err" || rrc=$?
  case "$rrc" in
    1) ;;
    0) die 3 "no conflict between $OM and $TIP — not pushed; the starter's local main holds $R, so a plain rerun would refuse (main ahead) and would run that checkout's helpers: stop for the Operator — once the checkout is back on the published main, the plain lander lands the pair" ;;
    *) die 3 "conflict replay failed (git exit $rrc): $(head -n 1 "$BMD/replay.err") — not pushed" ;;
  esac
  RT=""; IFS= read -r -d '' RT < "$BMD/replay.out" || true
  [[ "$RT" =~ ^[0-9a-f]{40,64}$ ]] || die 3 "conflict replay printed no tree — not pushed"
  hgit diff-tree -r --no-renames --name-only -z "$RT" "$R^{tree}" > "$BMD/changed" 2>/dev/null \
    || die 3 "the diff of $R against the replayed merge failed — not pushed"
  # Byte strings, NUL-delimited: a path may hold a newline, so never lines or grep patterns.
  crc=0
  python3 -I - "$BMD/replay.out" "$BMD/changed" > "$BMD/extra" 2>/dev/null <<'PY' || crc=$?
import sys
try:
    with open(sys.argv[1], "rb") as fh:
        conflicted = set(f for f in fh.read().split(b"\0")[1:] if f)
    with open(sys.argv[2], "rb") as fh:
        changed = set(f for f in fh.read().split(b"\0") if f)
except OSError:
    sys.exit(2)
extra = sorted(changed - conflicted)
if extra:
    print(" ".join(repr(p.decode("utf-8", "surrogateescape")) for p in extra))
    sys.exit(1)
PY
  case "$crc" in
    0) ;;
    1) die 3 "$R changes paths outside the conflict: $(cat "$BMD/extra") — a resolution edits only conflicted paths; not pushed" ;;
    *) die 3 "the conflict binding comparison failed (exit $crc) — not pushed" ;;
  esac
  # The overlap check is required here: the merge is a new tree nobody has reviewed.
  case "${TEAM_PR_PROVIDER:-none}" in none)
    die 3 "the overlap check cannot run (provider ${TEAM_PR_PROVIDER:-none}) — --resolved needs it; not pushed, bring it to the Operator" ;;
  esac
  echo "$WB @ $TIP, resolved merge $R"
  project_pins "not pushed"
  OPINS=(--starter "$ST" --worktree "$W" --starter-merge "$R" --starter-target "$OM" --source "$PS" --target "$PT")
  run_overlap "not pushed" "$RERUN_R"
  GPINS=(--pin "starter=$TIP:$OM" --pin "project=$PS:$PT" --worktree "$W" --starter-merge "$R")
  run_gate
  [ "$grc" = 0 ] || die 3 "${gout:-merge policy: refused} — not pushed; rerun: $RERUN_R"
  gate_tree "not pushed"
  if [ -n "$ETREE" ]; then
    rtree="$(git -C "$ST" rev-parse "$R^{tree}")"
    [ "$ETREE" = "$rtree" ] || die 3 "merge policy evaluated tree $ETREE, $R has $rtree — not pushed"
  fi
  [ -z "$gout" ] || echo "$gout"
  # Both pairs are classified before any outcome: the tip (as the plain path does) and exactly R.
  team_settings_verdict "$ST" "$root" "$OM" "$TIP"; TK="$TSV_KIND"; TT="$TSV_TEXT"
  team_settings_verdict "$ST" "$root" "$OM" "$R"; MK="$TSV_KIND"; MT="$TSV_TEXT"
  if [ "$TK" = failed ] || [ "$MK" = failed ]; then
    die 3 "settings (starter): $TT · settings (starter, merge): $MT — not pushed, nothing to approve"
  fi
  if [ "$TK" = refuse ] || [ "$MK" = refuse ]; then
    sb="$(git -C "$ST" merge-base "$OM" "$TIP" 2>/dev/null || echo '<unreadable>')"
    rf=""
    [ "$TK" != refuse ] || rf="settings (starter): $TT (the diff from merge-base $sb to $TIP)"
    [ "$MK" != refuse ] || rf="${rf:+$rf · }settings (starter, merge): $MT (the diff from $OM to $R)"
    die 3 "$rf — not pushed; needs the Operator: they read each refused settings diff exactly as the classifier read it (every settings file a verdict names by path too); on their word push exactly $R by hand (origin main still $OM): git -C $ST push --no-follow-tags origin '$R^{commit}:refs/heads/main'; then rerun: $RERUN"
  fi
  [ -z "$TT" ] || echo "settings (starter): $TT"
  [ -z "$MT" ] || [ "$MT" = "$TT" ] || echo "settings (starter, merge): $MT"
  [ "$(git -C "$ST" branch --show-current)" = main ] && [ "$(git -C "$ST" rev-parse main)" = "$R" ] \
    || die 3 "starter checkout $ST changed during the checks — not pushed, rerun: $RERUN_R"
  M="$R"; FRESH=1
fi
fi

# ---- 8. push exactly M, verify origin -----------------------------------------------------------

if [ "$FRESH" = 1 ]; then
  [ "$(git -C "$ST" rev-list --parents -n 1 "$M")" = "$M $OM $TIP" ] \
    || die 4 "merge commit $M does not have the parents $OM $TIP — not pushed, check by hand"
  [ "$(git -C "$ST" branch --show-current)" = main ] \
    || die 4 "starter checkout $ST left main after the merge — M=$M not pushed, check by hand"
  # The checkout's merge (its merge drivers, attributes) may differ from the gate's isolated one.
  if [ -n "$ETREE" ]; then
    mtree="$(git -C "$ST" rev-parse "$M^{tree}")"
    [ "$mtree" = "$ETREE" ] \
      || die 4 "merge commit $M has tree $mtree, the merge policy evaluated $ETREE — merged locally, not pushed; check by hand"
  fi
  # The checkout's merge may write settings the 7c verdict never saw (a merge driver): classify what is
  # pushed. In --resolved mode 6r has classified exactly R.
  if [ -z "$RS_OPT" ]; then
    team_settings_verdict "$ST" "$root" "$OM" "$M"
    case "$TSV_KIND" in
      pass) [ "$TSV_TEXT" = "$SPRE" ] || [ -z "$TSV_TEXT" ] || echo "settings (starter, merge): $TSV_TEXT" ;;
      refuse) die 4 "settings (starter, merge): $TSV_TEXT — merge commit $M writes settings the checked tip did not; merged locally, not pushed (local main is ahead of origin). Needs the Operator: they read the settings diff of $M against $OM (every file the verdict names by path too); then on $M: the overlap check (bash .claude/lib/team-overlap.sh check $TEAM --starter $ST --starter-merge $M --starter-target $OM …) → the merge-policy gate (enforce) → the settings check → the push of exactly that commit, the push only on the Operator's word: git -C $ST push origin $M:refs/heads/main (origin main still $OM), then rerun: $RERUN" ;;
      *) die 4 "settings (starter, merge): $TSV_TEXT — merged locally, not pushed, nothing to approve; check $M by hand, then on $M: the overlap check (--starter-merge $M --starter-target $OM) → the merge-policy gate (enforce) → the settings check (python3 -I .claude/lib/team_settings_diff.py $ST $root $OM $M) → the push of exactly that commit, only on its exit 0" ;;
    esac
  fi
  prc=0
  if [ -n "$RS_OPT" ]; then
    # An object expression: git matches a bare sha against local refs first. No tag rides along.
    pout="$(git -C "$ST" push --porcelain --no-follow-tags origin "$M^{commit}:refs/heads/main" 2>&1)" || prc=$?
  else
    pout="$(git -C "$ST" push --porcelain origin "$M:refs/heads/main" 2>&1)" || prc=$?
  fi
  printf '%s\n' "$pout" | sed 's/^/  | /'
  if [ "$prc" != 0 ]; then
    if [ -n "$RS_OPT" ]; then
      echo "resolved merge $M not pushed — origin main moved or refused the push; stop for the Operator (no reconcile: a pull would make a merge no check has seen)" >&2
    else
      echo "merged locally, not pushed: M=$M. Recovery: git -C $ST pull --no-rebase origin main;" \
        "then <origin/main sha> = git -C $ST rev-parse origin/main and <the new HEAD> = git -C $ST rev-parse HEAD;" \
        "before the manual push, rerun bash .claude/lib/team-overlap.sh check $TEAM --starter $ST" \
        "--starter-merge $M --starter-target <origin/main sha> --source <PR head> --target <line tip>;" \
        "under an enforced merge policy then: bash .claude/lib/team-merge-policy.sh $TEAM --gate land --run $RUN" \
        "--starter-merge <the new HEAD> --starter-base <origin/main sha>;" \
        "then the settings check: python3 -I .claude/lib/team_settings_diff.py $ST $root <origin/main sha> <the new HEAD>" \
        "(exit 0 → push; exit 1 with a — refuse: verdict → stop for the Operator, push only on their word; anything else → no push);" \
        "then push exactly that sha on both policy paths: git -C $ST push origin <the new HEAD>:refs/heads/main," \
        "and rerun: $RERUN (it finds M and cleans up)." >&2
    fi
    exit 4
  fi
  ro="$(git -C "$ST" ls-remote origin refs/heads/main 2>&1)" \
    || die 4 "pushed, but origin main is unreadable — check by hand (M=$M)"
  ro="$(printf '%s\n' "$ro" | awk 'NR == 1 { print $1 }')"
  [ "$ro" = "$M" ] || die 4 "pushed, but origin main is $ro, not M=$M — check by hand"
  echo "landed: $WB into main M=$M"
fi

# ---- 8b. the batch gate's due line for the starter gate (never changes the exit) -----------------
report_batch() {
  [ -n "${M:-}" ] || return 0
  [ -f "$HERE/batch-gate.sh" ] || return 0
  bash "$HERE/batch-gate.sh" -C "$root" due --merged "starter=$M@main" || true
}
report_batch

# ---- 8c. the landing receipt (#394): the overlap check reads the landed half from it --------------
# base = the branch's fork point: its oldest reflog entry (what `worktree add -b … main` created it
# at), never an ancestry walk — a fast-forwarded base → A → B would lose A.
first="$(git -C "$ST" reflog show --format=%H "refs/heads/$WB" 2>/dev/null | tail -n 1)" || first=""
base=""
[ -z "$first" ] || base="$(git -C "$ST" merge-base "$TIP" "$first" 2>/dev/null || true)"
[ -n "$base" ] || [ -z "${M:-}" ] || base="$(git -C "$ST" merge-base "$TIP" "$M^1" 2>/dev/null || true)"
RCPT="$root/.agents/team/overlap/$TEAM-$RUN.starter.json"
if ! { mkdir -p "$(dirname "$RCPT")" \
  && jq -n --arg team "$TEAM" --arg run "$RUN" --arg ticket "$TICKET" --arg br "$WB" --arg tip "$TIP" \
    --arg base "$base" --arg m "${M:-}" --arg at "$(git -C "$ST" rev-parse main)" \
    '{team: $team, run: $run, ticket: $ticket, branch: $br, tip: $tip, base: $base, M: $m, main_at: $at}' \
    > "$RCPT.tmp.$$" && mv "$RCPT.tmp.$$" "$RCPT"; } 2>/dev/null; then
  rm -f "$RCPT.tmp.$$" 2>/dev/null || true
  echo "landed, but the receipt was not written — $RCPT; worktree and branch kept; rerun: $RERUN" >&2
  exit 6
fi
echo "receipt: $RCPT"

# ---- 9. cleanup: each step its own line, never a failure of the landing --------------------------

now="$(reg_records 2>/dev/null | awk -F'\t' -v w="$WC" '$1 == w')" || now=""
if [ -z "$now" ] || [ "$(printf '%s' "$now" | cut -f4)" != "refs/heads/$WB" ] \
  || [ "$(printf '%s' "$now" | cut -f3)" != "$TIP" ]; then
  echo "kept: worktree $W — changed since the landing (branch $WB kept too)"
  exit 0
fi
ig_rc=0; ig="$(git -C "$W" status --porcelain --ignored 2>&1)" || ig_rc=$?
if [ "$ig_rc" != 0 ]; then
  echo "kept: worktree $W — status unreadable (branch $WB kept too)"; exit 0
fi
# `worktree remove` deletes ignored files silently (local drafts, a developer profile).
# A here-string, not a pipe: under pipefail an early `grep -q` exit can SIGPIPE the writer and read
# as "no ignored files".
if grep -q '^!! ' <<<"$ig"; then
  echo "kept: worktree $W — ignored files (branch $WB kept too)"; exit 0
fi
rrc=0; rout="$(git -C "$ST" worktree remove "$W" 2>&1)" || rrc=$?
if [ "$rrc" != 0 ]; then
  echo "kept: worktree $W — $(printf '%s' "$rout" | head -n 1) (branch $WB kept too)"; exit 0
fi
echo "removed: worktree $W"
btip="$(git -C "$ST" rev-parse -q --verify "refs/heads/$WB" 2>/dev/null || true)"
if [ "$btip" != "$TIP" ]; then
  echo "kept: branch $WB — its tip is ${btip:-gone}, not the landed $TIP"; exit 0
fi
if ! git -C "$ST" merge-base --is-ancestor "$TIP" "$(git -C "$ST" rev-parse origin/main)"; then
  echo "kept: branch $WB — not in origin/main"; exit 0
fi
dout="$(git -C "$ST" branch -d "$WB" 2>&1)" \
  && echo "deleted: branch $WB" \
  || echo "kept: branch $WB — $(printf '%s' "$dout" | head -n 1)"
exit 0
