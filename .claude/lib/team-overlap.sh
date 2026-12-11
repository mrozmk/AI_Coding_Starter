#!/usr/bin/env bash
# Cross-run overlap of a team's run: its delta compared with what landed on the line since its base
# and with this machine's other teams (clones + anchors), in the project and — with
# teams.starter_root — the starter. Lists files, symbols and contracts both sides touch.
#
# Usage: bash .claude/lib/team-overlap.sh check <team> [<pins>] [--save-list]
#        bash .claude/lib/team-overlap.sh record <team> [<pins>] --list <digest> --by <who>
#                                         --note "<text>" [--order <id,…>]
#            [--reader <json> | --reader-failed "<why>"] [--codex <json> | --codex-absent "<why>"]
#            [--goal <side id>=<file>]… | [--defer-to <peer team>]
#        bash .claude/lib/team-overlap.sh pack <team> [<pins>] --list <digest> --out <new dir>
#                                         [--order <id,…>] [--goal <side id>=<file>]…
#        bash .claude/lib/team-overlap.sh record <team> --current --list <digest> --by Supervisor
#                                         --note "<text>" --delegated <team> <run> d-<n>
#   <pins> = [--source <sha> --target <sha> | --current] [--starter <path>] [--worktree <path>]
#            [--starter-source <sha> | --starter-merge <sha>] [--starter-target <sha>]
#   e.g. bash .claude/lib/team-overlap.sh check alfa
#   Without pins: the clone's local branch tip against its origin/<line> (no fetch), the starter
#   half from the landing receipt, else the worktree <starter>-<team>-<ticket>, else none.
#   --current (#584): the published tips, as the merge check reads them — git ls-remote origin of
#   the branch and the line in the clone (both fetched), the starter's origin/main fetched first.
#   --delegated (#584): the record of the Supervisor's delegated merge-with-follow-up answer to an
#   overlap decision of <team> <run> — verified (mandate_overlap_verified), every outstanding
#   finding that run's and taken by its lead, no open deferral, rechecked right before the write.
#   Every record holds one kernel lock per main checkout (.agents/team/overlap/.record.lock) from
#   its run and tip resolution to its write (TEAM_OVERLAP_LOCK_SECS, default 10).
#   record and pack take the same pins as the check; --list is that check's `list:` digest.
#   pack writes the cross-run reader's input; record --reader validates the reader's verdict
#   (roles/supervisor.md → Cross-run reader).
#
# Run from the main checkout. Read-only except `record`, which writes only .agents/team/overlap/
# (and `--save-list`, a snapshot of the list there), and `pack`, which writes only its --out
# directory. Contract: .agents/reference/team-pipeline.md §6
# Exit: 0 none / not applicable / reviewed (record: written) · 2 usage · 3 review due (record:
#   refused) · 4 unresolved
#   pack: 0 written · 2 usage, --out exists · 3 refused (digest, nothing due) · 4 git failure
#   record with a reader: 0 clean · 3 findings or refused · 4 unresolved · 2 usage, Codex required
#   record --defer-to: 0 written · 3 refused
#   record --delegated: 0 written · 3 refused (also: the ledger lock not taken in time)
set -euo pipefail

usage() { sed -n '2,39p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
die() { echo "error: $2" >&2; exit "$1"; }

ARGV=("$@")
[ $# -ge 2 ] || usage
VERB="$1"; TEAM="$2"; shift 2
case "$VERB" in check|record|pack) ;; *) usage ;; esac
SRC=""; TGT=""; ST_OPT=""; WT_OPT=""; SSRC=""; SMERGE=""; STGT=""; PASS=()
CURRENT=""; DLG_T=""; DLG_R=""; DLG_D=""; BY=""; READER=""; DEFER=""
while [ $# -gt 0 ]; do
  case "$1" in
    --current)        CURRENT=1; shift ;;
    --delegated)
      [ "$VERB" = record ] && [ $# -ge 4 ] || usage
      DLG_T="$2"; DLG_R="$3"; DLG_D="$4"; shift 4 ;;
    --source)         SRC="${2:-}"; shift 2 || usage ;;
    --target)         TGT="${2:-}"; shift 2 || usage ;;
    --starter)        ST_OPT="${2:-}"; shift 2 || usage ;;
    --worktree)       WT_OPT="${2:-}"; shift 2 || usage ;;
    --starter-source) SSRC="${2:-}"; shift 2 || usage ;;
    --starter-merge)  SMERGE="${2:-}"; shift 2 || usage ;;
    --starter-target) STGT="${2:-}"; shift 2 || usage ;;
    --save-list)      [ "$VERB" = check ] || usage; PASS+=("$1"); shift ;;
    --list|--order|--goal)
      [ "$VERB" != check ] && [ $# -ge 2 ] || usage; PASS+=("$1" "$2"); shift 2 ;;
    --by|--note|--reader|--reader-failed|--codex|--codex-absent|--defer-to)
      [ "$VERB" = record ] && [ $# -ge 2 ] || usage
      case "$1" in --by) BY="$2" ;; --reader|--reader-failed) READER=1 ;; --defer-to) DEFER=1 ;; esac
      PASS+=("$1" "$2"); shift 2 ;;
    --out)
      [ "$VERB" = pack ] && [ $# -ge 2 ] || usage; PASS+=("$1" "$2"); shift 2 ;;
    *) usage ;;
  esac
done
[ -z "$SRC" ] && [ -z "$TGT" ] || { [ -n "$SRC" ] && [ -n "$TGT" ]; } || usage
[ -z "$SSRC" ] || [ -z "$SMERGE" ] || usage
[ -z "$CURRENT" ] || [ -z "$SRC" ] || usage
if [ -n "$DLG_T" ]; then
  # The delegated record: the current tips only, the Supervisor's own, no reader or deferral.
  [ -n "$CURRENT" ] && [ "$BY" = Supervisor ] && [ -z "$READER$DEFER$ST_OPT$WT_OPT$SSRC$SMERGE$STGT" ] \
    && [[ "$DLG_D" =~ ^d-[0-9]+$ ]] || usage
  PASS+=(--delegated "$DLG_T:$DLG_R:$DLG_D")
fi

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(git rev-parse --show-toplevel 2>/dev/null)" || die 2 "not inside a git checkout"
[ ! -f "$root/.agents/team/team.json" ] \
  || die 2 "team clone — run team-overlap.sh from the main checkout"
LEDGER="$root/.agents/team/overlap"
# Every record runs under the one ledger lock of this main checkout, from its run and tip
# resolution to its write (a kernel lock: released when its holder dies, never reclaimed by pid).
if [ "$VERB" = record ] && [ "${TEAM_OVERLAP_LOCKED:-}" != "$LEDGER/.record.lock" ]; then
  exec python3 -I "$HERE/team_overlap.py" with-lock "$LEDGER/.record.lock" -- bash "$HERE/team-overlap.sh" "${ARGV[@]}"
fi
. "$HERE/team-lib.sh"
team_check_name "$TEAM" || exit 2
team_profile_load "$root"
CLONE="$(team_clone_dir "$TEAM" "$root")" || exit 2
TD="$CLONE/.agents/team"
[ -f "$TD/team.json" ] || die 2 "no team clone at $CLONE"
tj() { jq -r --arg k "$1" '.[$k] // ""' "$2"; }
TICKET="$(tj ticket "$TD/team.json")"; BRANCH="$(tj branch "$TD/team.json")"
LINE="$(tj line "$TD/team.json")"; BASE="$(tj base_sha "$TD/team.json")"
RUN="$(cat "$TD/run" 2>/dev/null || true)"
[ -n "$RUN" ] || die 2 "no run id in $TD/run"

unresolved() { echo "overlap: unresolved — $1"; exit 4; }
sha() { git -C "$1" rev-parse --verify -q "$2^{commit}" 2>/dev/null; }

# ---- the project candidate -------------------------------------------------------------------------
if [ -n "$CURRENT" ]; then
  # The published tips, as the merge check reads them, fetched so their objects are local.
  lr="$(git -C "$CLONE" ls-remote origin "refs/heads/$BRANCH" "refs/heads/$LINE" 2>/dev/null)" \
    || unresolved "current tips: git ls-remote origin failed in $CLONE"
  SRC="$(awk -v r="refs/heads/$BRANCH" '$2 == r { print $1; exit }' <<<"$lr")"
  TGT="$(awk -v r="refs/heads/$LINE" '$2 == r { print $1; exit }' <<<"$lr")"
  [ -n "$SRC" ] && [ -n "$TGT" ] \
    || unresolved "current tips: $([ -n "$SRC" ] || printf '%s ' "$BRANCH")$([ -n "$TGT" ] || printf '%s ' "$LINE")missing on origin"
  git -C "$CLONE" fetch -q origin "refs/heads/$BRANCH" "refs/heads/$LINE" 2>/dev/null \
    || unresolved "current tips: git fetch origin failed in $CLONE"
fi
if [ -z "$SRC" ]; then
  SRC="$(sha "$CLONE" "refs/heads/$BRANCH")" || unresolved "cannot read branch $BRANCH in $CLONE"
  TGT="$(sha "$CLONE" "refs/remotes/origin/$LINE")" || unresolved "cannot read origin/$LINE in $CLONE"
fi
REPOS="$(jq -n --arg p "$CLONE" --arg l "$LINE" --arg t "$TGT" --arg b "$BASE" --arg s "$SRC" \
  '[{name: "project", path: $p, line: $l, target: $t, run_base: $b, candidate: {tip: $s}, landed: null}]')"

# ---- the starter half ------------------------------------------------------------------------------
SR="$(jq -r '.teams.starter_root // empty' "$root/.claude/project-profile.json" 2>/dev/null || true)"
ST="${ST_OPT:-$SR}"
case "$ST" in ""|/*) ;; *) ST="$root/$ST" ;; esac
WT_REG=""
# wt_tip <path> → "<head> <branch ref>" of a registered worktree of $ST (physical path match).
wt_tip() {
  local want="$1" l p="" h="" b=""
  [ -d "$want" ] || return 1
  want="$(cd "$want" && pwd -P)"
  while IFS= read -r l; do
    case "$l" in
      "worktree "*) p="${l#worktree }" ;;
      "HEAD "*)     h="${l#HEAD }" ;;
      "branch "*)   b="${l#branch }" ;;
      "")
        if [ -n "$p" ] && [ -d "$p" ] && [ "$(cd "$p" && pwd -P)" = "$want" ]; then
          printf '%s %s\n' "$h" "${b:-detached}"; return 0
        fi
        p=""; h=""; b="" ;;
    esac
  done <<<"$WT_REG"
  return 1
}
# fork_of <branch ref> <tip> → merge-base of the tip with the branch's oldest reflog entry.
fork_of() {
  local first
  first="$(git -C "$ST" reflog show --format=%H "$1" 2>/dev/null | tail -n 1)" || first=""
  [ -n "$first" ] || return 0
  git -C "$ST" merge-base "$2" "$first" 2>/dev/null || true
}
if [ -n "$ST" ]; then
  [ -d "$ST" ] || unresolved "no starter checkout at $ST"
  ST="$(cd "$ST" && pwd -P)"
  WT_REG="$(git -C "$ST" worktree list --porcelain -z 2>/dev/null | tr '\0' '\n')" \
    || unresolved "cannot read the worktree registry of $ST"
  WT_REG="$WT_REG"$'\n'
  [ -z "$CURRENT" ] || git -C "$ST" fetch -q origin main 2>/dev/null \
    || unresolved "current tips: git fetch origin main failed in $ST"
  [ -n "$STGT" ] || STGT="$(sha "$ST" refs/remotes/origin/main)" \
    || unresolved "cannot read origin/main in $ST"
  WT="${WT_OPT:-$ST-$TEAM-$TICKET}"
  wt="$(wt_tip "$WT" || true)"
  RECEIPT="$LEDGER/$TEAM-$RUN.starter.json"
  cand=null; landed=null; sbase=""
  if [ -n "$SMERGE" ]; then
    m="$(sha "$ST" "$SMERGE")" || unresolved "starter merge $SMERGE not readable in $ST"
    t2="$(sha "$ST" "$m^2")" || unresolved "starter merge $m has no second parent"
    [ -z "$wt" ] || sbase="$(fork_of "${wt#* }" "$t2")"
    [ -n "$sbase" ] || sbase="$(git -C "$ST" merge-base "$m^1" "$t2" 2>/dev/null || true)"
    landed="$(jq -n --arg t "$t2" --arg b "$sbase" --arg m "$m" '{tip: $t, base: $b, M: $m}')"
  elif [ -n "$SSRC" ]; then
    [ -z "$wt" ] || sbase="$(fork_of "${wt#* }" "$SSRC")"
    cand="$(jq -n --arg t "$SSRC" '{tip: $t}')"
  elif [ -f "$RECEIPT" ]; then
    landed="$(jq -c '{tip: (.tip // ""), base: (.base // ""), M: (.M // "")}' "$RECEIPT")" \
      || unresolved "starter receipt $RECEIPT unreadable"
  elif [ -n "$wt" ]; then
    sbase="$(fork_of "${wt#* }" "${wt%% *}")"
    cand="$(jq -n --arg t "${wt%% *}" '{tip: $t}')"
  fi
  REPOS="$(jq -c --arg p "$ST" --arg t "$STGT" --arg b "$sbase" --argjson c "$cand" \
    --argjson l "$landed" '. + [{name: "starter", path: $p, line: "main", target: $t,
      run_base: $b, candidate: $c, landed: $l}]' <<<"$REPOS")"
fi

# ---- peers: this machine's other teams --------------------------------------------------------------
CLONE_P="$(cd "$CLONE" && pwd -P)"
PEERS="[]"
add_peer() { PEERS="$(jq -c --argjson p "$1" '. + [$p]' <<<"$PEERS")"; }
problem() {  # problem <team> <ticket> <why>
  add_peer "$(jq -n --arg t "$1" --arg k "$2" --arg w "$3" '{team: $t, ticket: $k, problem: $w}')"
}
SEEN=" "
while IFS= read -r d; do
  [ -n "$d" ] || continue
  c="$(cd "$d/../.." && pwd -P)"
  [ "$c" != "$CLONE_P" ] || continue
  t="$(tj team "$d/team.json")"; k="$(tj ticket "$d/team.json")"
  [ -n "$t" ] && [ "$t" != "$TEAM" ] || continue
  SEEN="$SEEN$t "
  a="$root/.agents/team/anchors/$t.json"
  if [ ! -f "$a" ]; then problem "$t" "$k" "clone $c has no runner anchor"; continue; fi
  ac="$(tj clone "$a")"; ap=""
  [ -z "$ac" ] || [ ! -d "$ac" ] || ap="$(cd "$ac" && pwd -P)"
  if [ "$ap" != "$c" ] || [ "$(jq -r '.mismatch // false' "$a")" = true ] \
     || ! jq -e --slurpfile j "$d/team.json" \
       '.team == $j[0].team and .ticket == $j[0].ticket and .branch == $j[0].branch and .line == $j[0].line' \
       "$a" >/dev/null 2>&1; then
    problem "$t" "$k" "clone team.json differs from the runner anchor"; continue
  fi
  pr="$(cat "$d/run" 2>/dev/null || true)"; br="$(tj branch "$d/team.json")"
  closed=false; [ -z "$pr" ] || [ ! -f "$d/runs/$pr/closed.json" ] || closed=true
  gd="$(git -C "$c" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
  if ptip="$(sha "$c" "refs/heads/$br")" && [ -n "$gd" ]; then
    proj="$(jq -n --arg g "$gd" --arg t "$ptip" --arg r "$br" '{gitdir: $g, tip: $t, ref: $r}')"
  else
    proj="$(jq -n --arg r "$br" '{ref: $r, error: ("cannot read branch " + $r)}')"
  fi
  sth=null
  if [ -n "$ST" ]; then
    w="$(wt_tip "$ST-$t-$k" || true)"
    [ -z "$w" ] || sth="$(jq -n --arg t "${w%% *}" --arg r "${w#* }" '{tip: $t, ref: $r}')"
  fi
  add_peer "$(jq -n --arg t "$t" --arg k "$k" --arg r "$pr" --argjson cl "$closed" \
    --argjson p "$proj" --argjson s "$sth" --arg c "$c" \
    '{team: $t, ticket: $k, run: $r, closed: $cl, project: $p, starter: $s, problem: null, clone: $c}')"
done <<EOF
$(team_clone_dirs "$root" 2>/dev/null || true)
EOF
for a in "$root"/.agents/team/anchors/*.json; do
  [ -f "$a" ] || continue
  t="$(tj team "$a" 2>/dev/null || true)"
  [ -n "$t" ] && [ "$t" != "$TEAM" ] || continue
  case "$SEEN" in *" $t "*) continue ;; esac
  problem "$t" "$(tj ticket "$a")" "anchor names no team clone at $(tj clone "$a")"
done

# ---- the core ---------------------------------------------------------------------------------------
TMPD="$(mktemp -d)"
trap 'rm -rf "$TMPD"' EXIT
IN="$TMPD/inputs.json"
jq -n --arg team "$TEAM" --arg ticket "$TICKET" --arg run "$RUN" --arg root "$root" \
  --arg led "$LEDGER" --argjson repos "$REPOS" --argjson peers "$PEERS" --arg clone "$CLONE" \
  '{team: $team, ticket: $ticket, run: $run, main_root: $root, ledger_dir: $led,
    repos: $repos, peers: $peers, clone: $clone}' > "$IN"
if [ -n "$DLG_T" ]; then
  # A fast pre-check before anything is computed: the delegated answer, verified now.
  . "$HERE/team-lead-lib.sh" && . "$HERE/team-evidence.sh" && . "$HERE/team-mandate.sh" \
    || { echo "refused: delegated $DLG_D — choice — the mandate library is missing"; exit 3; }
  dclone="$(jq -r '.clone // empty' "$root/.agents/team/anchors/$DLG_T.json" 2>/dev/null || true)"
  lst=""; for ((i = 0; i < ${#PASS[@]}; i++)); do [ "${PASS[$i]}" != --list ] || lst="${PASS[$((i + 1))]}"; done
  if ! v="$(set +eu +o pipefail; mandate_overlap_verified "$root" "$dclone" "$DLG_T" "$DLG_R" "$DLG_D" "$TEAM" "$lst" 2> "$TMPD/why")"; then
    echo "refused: delegated $DLG_D — $(head -n 1 "$TMPD/why")"; exit 3
  fi
  [ "$(cut -f1 <<<"$v")" = merge-with-follow-up ] \
    || { echo "refused: delegated $DLG_D — choice — the answer is $(cut -f1 <<<"$v"); act on it with team-delegate.sh overlap"; exit 3; }
  PASS+=(--lib "$HERE")
fi
rc=0
python3 -I "$HERE/team_overlap.py" "$VERB" "$IN" ${PASS[@]+"${PASS[@]}"} || rc=$?
exit "$rc"
