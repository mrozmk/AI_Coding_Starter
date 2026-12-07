#!/usr/bin/env bash
# The Bitbucket Cloud push-mode experiment (#496) — Operator-run, by hand, against a DISPOSABLE
# PRIVATE repository. Never run by a team: it refuses inside a team checkout.
#
# What it records for #496: (1) a draft PR is created, listed by state=OPEN, published by a PUT of
# {"draft": false} alone and edited by a PUT of {"description": …} alone — with the re-read of the
# fields each PUT must keep; (2) a locally built two-parent merge commit M (parents exactly T, the
# target tip, and S, the source head) is pushed plainly — never forced — to the target branch:
# accepted or refused; (3) whether the PR then reads MERGED, after how many seconds, with which
# merge_commit; (4) whether the source branch is still there.
#
# Prerequisites:
#   - BB_REPO=<workspace>/<repo>, BB_TARGET=<target branch> (it must exist; give it a branch
#     restriction "Write access" listing the working account and "Merge via pull requests");
#   - the team credential, read like the adapter reads it: BITBUCKET_TEAM_TOKEN (+ optional
#     BITBUCKET_TEAM_EMAIL for an API token with Basic) from the environment or
#     ${BB_ENV_ROOT:-$PWD}/.env — scopes: repository read/write, pull request read/write;
#   - a git credential for the clone over BB_CLONE_FAMILY (ssh, the default, or https).
#
# Usage: BB_REPO=ws/repo BB_TARGET=main bash .claude/lib/bitbucket-push-probe.sh
# Output: selected facts on stdout and in ./bitbucket-probe-<UTC>.txt — jq projections only, never a
# raw answer or header; the token goes to curl on stdin only. No `-e`: every step that fails stops
# explicitly before the next push. Delete the probe branch and the PR by hand when read.
set -uo pipefail

stop() { printf 'STOP: %s\n' "$*" | tee -a "${OUT:-/dev/null}" >&2; exit 1; }

# A team checkout never runs this: it pushes to a target branch.
for d in "${CLAUDE_PROJECT_DIR:-}" "$(git rev-parse --show-toplevel 2>/dev/null || true)"; do
  [ -z "$d" ] || [ ! -f "$d/.agents/team/team.json" ] \
    || stop "the probe is Operator-run, never from a team checkout — ask the Operator"
done

: "${BB_REPO:?set BB_REPO=<workspace>/<repo>}"
: "${BB_TARGET:?set BB_TARGET=<target branch>}"
[[ "$BB_REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || stop "BB_REPO '$BB_REPO' is not <workspace>/<repo>"
[[ "$BB_TARGET" =~ ^[A-Za-z0-9_./-]+$ ]] || stop "BB_TARGET '$BB_TARGET' is not a branch name"
FAMILY="${BB_CLONE_FAMILY:-ssh}"
case "$FAMILY" in ssh|https) ;; *) stop "BB_CLONE_FAMILY must be ssh or https" ;; esac

. "$(dirname "${BASH_SOURCE[0]}")/team-profile.sh"
team_bb_cred_load "${BB_ENV_ROOT:-$PWD}"

API="https://api.bitbucket.org/2.0/repositories/$BB_REPO"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
OUT="$PWD/bitbucket-probe-$STAMP.txt"
W="$(mktemp -d)" || stop "no scratch directory"
trap 'rm -rf "$W"' EXIT
umask 077

say() { printf '%s\n' "$*" | tee -a "$OUT"; }
api() {  # api <METHOD> <path> <out> [json body file] → the HTTP code on stdout
  local m="$1" p="$2" o="$3" b="${4:-}" code
  local -a d=()
  : > "$o"
  [ -z "$b" ] || d=(-H 'Content-Type: application/json' --data-binary "@$b")
  code="$(team_bb_curl -X "$m" -o "$o" -w '%{http_code}' -H 'Accept: application/json' \
    ${d[@]+"${d[@]}"} "$API$p" 2>/dev/null)" || code=000
  printf '%s' "$code"
}
# description and reviewers too: the created record is the baseline the two PUTs are read against.
pr_facts() { jq -c '{id, state, draft, title, description: (.description // .summary.raw),
  reviewers: [.reviewers[]?.uuid], source: .source.commit.hash, dest: .destination.commit.hash,
  merge_commit: .merge_commit.hash, close_source_branch, updated_on}' "$1" 2>/dev/null || echo '"unreadable"'; }

say "probe $STAMP repo=$BB_REPO target=$BB_TARGET family=$FAMILY"

# 0. the repository: readable, private, and the clone link git will use — all before any push.
code="$(api GET "" "$W/repo.json")"
[ "$code" = 200 ] || stop "the repository read answered HTTP $code"
jq -c '{full_name, uuid, is_private, mainbranch: .mainbranch.name}' "$W/repo.json" | tee -a "$OUT"
[ "$(jq -r '.is_private' "$W/repo.json")" = true ] || stop "$BB_REPO is not private — the probe pushes to it"
LINK="$(jq -r --arg f "$FAMILY" 'first(.links.clone[]? | select(.name == $f) | .href | strings) // ""' "$W/repo.json")"
[ -n "$LINK" ] || stop "the repository has no $FAMILY clone link"
LKEY="$(team_bb_addr_key "$LINK")"
[ -n "$LKEY" ] || stop "the $FAMILY clone link is not a readable git address"

# 1. the clone, bound to that link: every origin URL git resolves must have the link's address key.
git clone -q "$LINK" "$W/wc" >/dev/null 2>&1 || stop "the clone over $FAMILY failed"
g() { git -C "$W/wc" "$@"; }
urls="$(g remote get-url origin 2>/dev/null)"$'\n'"$(g remote get-url --push --all origin 2>/dev/null)"
while IFS= read -r u; do
  [ -n "$u" ] || continue
  k="$(team_bb_addr_key "$u")"
  [ "$k" = "$LKEY" ] || stop "origin ${k:-?} is not the API's clone link $LKEY"
done <<<"$urls"

probe_push() {  # probe_push <refspec> — plain, never forced
  g push -q origin "$1" >"$W/push.out" 2>&1
}

g checkout -q "$BB_TARGET" || stop "no branch $BB_TARGET"
SRC="probe/$STAMP"
g checkout -q -b "$SRC" || stop "cannot create $SRC"
echo "probe $STAMP" > "$W/wc/probe-$STAMP.txt" || stop "cannot write the probe file"
g add "probe-$STAMP.txt" || stop "git add failed"
g -c user.name=probe -c user.email=probe@example.invalid commit -q -m "probe: source commit $STAMP" \
  || stop "the source commit failed"
probe_push "$SRC" || stop "the source branch was refused"
S="$(g rev-parse HEAD)" || stop "no source head"
say "source pushed: $SRC $S"

# 2. a draft PR, and whether state=OPEN lists it
jq -n --arg t "probe $STAMP" --arg s "$SRC" --arg d "$BB_TARGET" \
  '{title: $t, description: "probe body", source: {branch: {name: $s}},
    destination: {branch: {name: $d}}, close_source_branch: false, draft: true}' > "$W/create.json" \
  || stop "the create body cannot be built"
say "create: HTTP $(api POST /pullrequests "$W/pr.json" "$W/create.json")"
ID="$(jq -r '.id // empty' "$W/pr.json" 2>/dev/null)"
[[ "$ID" =~ ^[0-9]+$ ]] || stop "no PR id — $(jq -c '.error.message // "no message"' "$W/pr.json" 2>/dev/null | head -c 300)"
say "created: $(pr_facts "$W/pr.json")"
q="$(jq -rn --arg s "$SRC" --arg d "$BB_TARGET" \
  '"source.branch.name = \"\($s)\" AND destination.branch.name = \"\($d)\"" | @uri')"
say "list state=OPEN: HTTP $(api GET "/pullrequests?state=OPEN&q=$q" "$W/list.json")"
jq -c --argjson n "$ID" '{listed: ([.values[]?.id] | index($n) != null), drafts: [.values[]?.draft]}' \
  "$W/list.json" 2>/dev/null | tee -a "$OUT"

# 3. publish and body: one-field PUTs, each followed by the re-read of what it must keep
echo '{"draft": false}' > "$W/pub.json"
say "publish PUT {draft}: HTTP $(api PUT "/pullrequests/$ID" "$W/put.json" "$W/pub.json")"
api GET "/pullrequests/$ID" "$W/re1.json" >/dev/null
say "after publish: $(jq -c '{draft, title, description: (.description // .summary.raw), reviewers: [.reviewers[]?.uuid]}' "$W/re1.json" 2>/dev/null)"
echo '{"description": "probe body, edited"}' > "$W/desc.json"
say "body PUT {description}: HTTP $(api PUT "/pullrequests/$ID" "$W/put.json" "$W/desc.json")"
api GET "/pullrequests/$ID" "$W/re2.json" >/dev/null
say "after body: $(jq -c '{draft, title, description: (.description // .summary.raw), reviewers: [.reviewers[]?.uuid]}' "$W/re2.json" 2>/dev/null)"
say "mergeability/checks: HTTP $(api GET "/pullrequests/$ID/mergeability/checks" "$W/mc.json")"
jq -c '[.values[]? | {name: (.name // .key), result: (.result // .state)}]' "$W/mc.json" 2>/dev/null | tee -a "$OUT"

# 4. push mode: M = merge of S into the live target, parents exactly T and S
g fetch -q origin || stop "fetch failed"
g checkout -q -B probe-merge "origin/$BB_TARGET" || stop "no origin/$BB_TARGET"
T="$(g rev-parse HEAD)" || stop "no target tip"
g -c user.name=probe -c user.email=probe@example.invalid merge -q --no-ff -m "probe: merge $SRC" "origin/$SRC" \
  >/dev/null 2>&1 || stop "the local merge failed"
M="$(g rev-parse HEAD)" || stop "no merge commit"
[ "$(g rev-parse "$M^1" 2>/dev/null)" = "$T" ] && [ "$(g rev-parse "$M^2" 2>/dev/null)" = "$S" ] \
  || stop "M's parents are not T and S"
say "local merge M=$M (T=$T S=$S)"
T0="$(date +%s)"
if probe_push "$M:refs/heads/$BB_TARGET"; then say "push of M to $BB_TARGET: ACCEPTED"
else say "push of M to $BB_TARGET: REFUSED"; fi
grep -E '^(remote: |error: | ! )' "$W/push.out" | head -n 20 | sed 's/^/  | /' | tee -a "$OUT"

# 5. does the PR read MERGED, and when
STATE=""
for i in $(seq 1 60); do
  api GET "/pullrequests/$ID" "$W/poll.json" >/dev/null
  STATE="$(jq -r '.state // ""' "$W/poll.json" 2>/dev/null)"
  [ "$STATE" != MERGED ] || break
  sleep 2
done
say "PR state after $(( $(date +%s) - T0 ))s: $STATE"
say "final: $(pr_facts "$W/poll.json")"

# 6. the source branch is still there (close_source_branch false), and where the target is
say "source branch on origin: $(g ls-remote origin "refs/heads/$SRC" 2>/dev/null | cut -f1)"
say "target on origin: $(g ls-remote origin "refs/heads/$BB_TARGET" 2>/dev/null | cut -f1) (M=$M)"
say "done — results in $OUT; delete the probe branch and the PR by hand when read."
