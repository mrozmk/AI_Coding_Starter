#!/usr/bin/env bash
# team-pr-adapter: bitbucket
# The PR adapter for `pr_provider=bitbucket` (Bitbucket Cloud), reached through team-pr.sh (the
# dispatcher). It speaks REST 2.0 through `curl` against
# `https://api.bitbucket.org/2.0/repositories/<workspace>/<url-encoded {repository uuid}>/…` — the
# recorded uuid, so a slug reused by another repository cannot answer.
#
# Usage: bash .claude/lib/team-pr.sh <op> …
#   coords                                   → <workspace>/<repo> (after the binding below)
#   state <pr> [--identity <source> <target>] → lifecycle JSON (also for merged/declined PRs); with
#                                              --identity the fork, active and refs checks of
#                                              `identity`, on the same response
#   identity <pr> <source branch> <target branch>
#   facts · url · preflight                  → provider facts · https://bitbucket.org/<ws>/<repo> ·
#                                              one line per start problem (always exit 0)
#   readiness <pr>                           → {merge, target_sha, merge_sha, source_sha, parents_ok,
#                                              reason, merge_base_sha}; no merge ref and a short
#                                              commit hash, so a ready PR is `merge: "local"` with
#                                              both live tips
#   create --draft|--ready --head <b> --base <b> --title <t> --body-file <f>   → pr=<id>
#   publish <pr> · body-get <pr> · body-set <pr> <file>
#   prs <KEY>                 → [{number,title,state,merged_at,updated_at,merge_commit,head_ref,base_ref,url,relation}]
#   files <pr>                → {pr, files, truncated}
#   merged --base <branch> --since <ISO date> → [{number,merge_commit,head_ref,base_ref,closes,merged_at,title}]
#                                              (merged_at is the PR's updated_on — Bitbucket keeps no
#                                              merge time, so the list is a superset)
#   by-branch <b>                            → `none` or this repository's PR ids of source <b>, any
#                                              state (exit 4 when an open request of <b> targets the
#                                              current parent, or on any failed read). Accepted limit
#                                              (TeamLead 2026-12-07): Bitbucket keeps cross-workspace
#                                              PRs after a fork is detached, so an open request of <b>
#                                              into a detached former parent is not seen here.
#
# Three roots: the Bitbucket block (`teams.bitbucket`, else the top-level `bitbucket`) and `.env`
# come from the profile root ($TEAM_PR_PROFILE_ROOT, else the working repository); the only helper
# executed is git_origin.py beside this file; origin and refs are the working directory's. Before
# any PR request `bind` checks origin's fetch and push URLs (team_bb_origin_require), loads the
# credential and reads the repository: its uuid must be the block's repository_uuid, its full_name
# the block's, and its clone link of origin's family origin's own address.
#
# Credential: BITBUCKET_TEAM_TOKEN (+ BITBUCKET_TEAM_EMAIL for Basic; Bearer without), from the
# environment, else the profile root's `.env` — never the /pr-comments BITBUCKET_TOKEN. It reaches
# curl only as a config on stdin (team_bb_curl): never an argument, a file or a log.
#
# This file never merges and never forces: no merge or decline request, no forcing flag, no
# pushing, no automatic redirect. The smoke suite greps for those.
#
# Exit codes: 0 ok · 2 usage/profile/provider/binding/credential · 3 refusal (identity, fork,
#   ambiguous, published) · 4 recoverable (network, unusable answer, rate limit, host error).
# Bash 3.2 compatible (macOS /bin/bash).
set -euo pipefail

. "$(dirname "${BASH_SOURCE[0]}")/team-profile.sh"
root="${TEAM_PR_PROFILE_ROOT:-$(git rev-parse --show-toplevel)}"
lib="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

die() { echo "error: $2" >&2; exit "$1"; }

team_profile_load "$root"
[ "$TEAM_PR_PROVIDER" = bitbucket ] || die 2 "team-pr-bitbucket.sh is for pr_provider=bitbucket"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# curl's stderr can carry a URL: indent it and strip URL user info.
host_fail() {  # host_fail <message> — exit 4
  sed 's/^/  | /' "$TMP/err" | python3 -I "$lib/git_origin.py" redact - >&2 || true
  die 4 "$1"
}

norm_pr() { [[ "${1:-}" =~ ^[0-9]+$ ]] || die 2 "pr number '${1:-}' must be a number"; }

# ---- dispatch: the verb, before anything else is read -------------------------------------------

op="${1:-}"; [ $# -eq 0 ] || shift
case "$op" in
  coords|state|identity|readiness|create|publish|body-get|body-set|prs|files|merged|by-branch|facts|url|preflight) ;;
  *) die 2 "usage: team-pr.sh coords|state|identity|readiness|create|publish|body-get|body-set|prs|files|merged|by-branch|facts|url|preflight …" ;;
esac
case "$op" in facts|url|preflight) [ $# -eq 0 ] || die 2 "$op takes no arguments" ;; esac

# ---- the Bitbucket block of the profile root ----------------------------------------------------

WS="$TEAM_BB_WORKSPACE"; REPO="$TEAM_BB_REPO"; UUID="$TEAM_BB_UUID"
UE="$(jq -rn --arg u "$UUID" '$u | @uri')"
API=https://api.bitbucket.org/2.0/repositories
BB_BASE="$API/$WS/$UE"

case "$op" in
  facts)
    jq -nc '{provider: "bitbucket", merge_mode: "closed", deny: ["Bash(curl*api.bitbucket.org*)"],
      label: "Bitbucket repository"}'
    exit 0 ;;
  url) printf 'https://bitbucket.org/%s/%s\n' "$WS" "$REPO"; exit 0 ;;
esac

# ---- arguments, all checked before `bind` (a repository read) -----------------------------------

MODE=""; HEAD=""; BASE=""; TITLE=""; BODY_FILE=""; SINCE=""; IDENT=""; IDENT_S=""; IDENT_T=""; POS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --draft)     MODE=draft; shift ;;
    --ready)     MODE=ready; shift ;;
    --head)      HEAD="${2:-}"; shift 2 || die 2 "--head needs a branch" ;;
    --base)      BASE="${2:-}"; shift 2 || die 2 "--base needs a branch" ;;
    --title)     TITLE="${2:-}"; shift 2 || die 2 "--title needs a value" ;;
    --body-file) BODY_FILE="${2:-}"; shift 2 || die 2 "--body-file needs a path" ;;
    --since)     SINCE="${2:-}"; shift 2 || die 2 "--since needs a date" ;;
    --identity)  IDENT=1; IDENT_S="${2:-}"; IDENT_T="${3:-}"
                 shift 3 || die 2 "--identity needs <source> <target>" ;;
    -*)          die 2 "unknown option '$1'" ;;
    *)           POS+=("$1"); shift ;;
  esac
done
[ -z "$IDENT" ] || [ "$op" = state ] || die 2 "unknown option '--identity'"
set -- ${POS[@]+"${POS[@]}"}

case "$op" in
  coords|preflight) [ $# -eq 0 ] || die 2 "$op takes no arguments" ;;
  state)     [ $# -eq 1 ] || die 2 "usage: state <pr> [--identity <source> <target>]"; norm_pr "$1" ;;
  identity)  [ $# -eq 3 ] || die 2 "usage: identity <pr> <source branch> <target branch>"; norm_pr "$1" ;;
  readiness) [ $# -eq 1 ] || die 2 "usage: readiness <pr>"; norm_pr "$1" ;;
  publish)   [ $# -eq 1 ] || die 2 "usage: publish <pr>"; norm_pr "$1" ;;
  body-get)  [ $# -eq 1 ] || die 2 "usage: body-get <pr>"; norm_pr "$1" ;;
  body-set)  [ $# -eq 2 ] || die 2 "usage: body-set <pr> <file>"; norm_pr "$1"
             [ -f "$2" ] && [ -r "$2" ] || die 2 "body file '$2' is not readable" ;;
  files)     [ $# -eq 1 ] || die 2 "usage: files <pr>"; norm_pr "$1" ;;
  by-branch) [ $# -eq 1 ] && [ -n "$1" ] || die 2 "usage: by-branch <branch>" ;;
  create)
    [ $# -eq 0 ] || die 2 "create takes no positional arguments"
    [ -n "$MODE" ] || die 2 "create needs --draft or --ready"
    [ -n "$HEAD" ] || die 2 "create needs --head <branch>"
    [ -n "$BASE" ] || die 2 "create needs --base <branch>"
    [ -n "$TITLE" ] || die 2 "create needs --title <t>"
    [ -n "$BODY_FILE" ] || die 2 "create needs --body-file <f>"
    [ -f "$BODY_FILE" ] && [ -r "$BODY_FILE" ] || die 2 "--body-file '$BODY_FILE' is not readable" ;;
  prs)
    [ $# -eq 1 ] || die 2 "usage: prs <KEY>"
    if [[ "$1" =~ ^[0-9]+$ ]]; then
      die 2 "prs on bitbucket needs a tracker key ([A-Z]+-[0-9]+) — the Bitbucket tracker is Jira"
    fi
    [[ "$1" =~ ^[A-Z]+-[0-9]+$ ]] || die 2 "prs needs a tracker key ([A-Z]+-[0-9]+), not '$1'" ;;
  merged)
    [ $# -eq 0 ] && [ -z "$MODE$HEAD$TITLE$BODY_FILE" ] || die 2 "usage: merged --base <branch> --since <ISO date>"
    [ -n "$BASE" ] || die 2 "merged needs --base <branch>"
    [ -n "$SINCE" ] || die 2 "merged needs --since <ISO date>"
    [[ "$BASE" =~ ^[A-Za-z0-9._/-]+$ ]] || die 2 "merged: --base '$BASE' is not a branch name"
    [[ "$SINCE" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}(T[0-9]{2}:[0-9]{2}(:[0-9]{2})?(Z|[+-][0-9]{2}:[0-9]{2}))?$ ]] \
      || die 2 "merged: --since '$SINCE' is not an ISO date" ;;
esac

# ---- the one request helper ---------------------------------------------------------------------

# bbreq <method> <url> <out> [<body file>] → BB_HTTP, the headers in $TMP/h, the body in <out>.
# A code matching BB_PASS (default any 2xx) returns 0. Else: curl failure or 000 → exit 4; 401, 403,
# 404 → exit 2 (credential, scope, visibility); 429 and 5xx (555 is diffstat's timeout) → exit 4.
# BB_SOFT=1 returns 4 instead of dying where the outcome is unknown (curl failure, 000, 5xx);
# BB_ALL4=1 makes every other answer exit 4 (a read whose failure is never a usage problem).
BB_HTTP=""
bbreq() {
  local m="$1" u="$2" o="$3" b="${4:-}" rc=0 what="$1 ${2%%\?*}" msg
  local -a x=()
  [ -z "$b" ] || x=(-H 'Content-Type: application/json' --data-binary "@$b")
  : > "$TMP/h"; : > "$o"
  BB_HTTP="$(team_bb_curl -X "$m" -o "$o" -D "$TMP/h" -w '%{http_code}' ${x[@]+"${x[@]}"} "$u" \
    2>"$TMP/err")" || rc=$?
  if [ "$rc" != 0 ] || ! [[ "$BB_HTTP" =~ ^[1-5][0-9][0-9]$ ]]; then
    [ -z "${BB_SOFT:-}" ] || return 4
    host_fail "$what failed (curl exit $rc) — recoverable"
  fi
  if [[ "$BB_HTTP" =~ ^(${BB_PASS:-2[0-9][0-9]})$ ]]; then return 0; fi
  msg="$(jq -r '.error.message // empty | tostring' "$o" 2>/dev/null | head -c 200 || true)"
  [ -z "$msg" ] || msg=" ($msg)"
  [ -z "${BB_ALL4:-}" ] || die 4 "$what answered HTTP $BB_HTTP$msg — recoverable"
  case "$BB_HTTP" in
    401)
      if [ -n "$TEAM_BB_EMAIL" ]; then
        die 2 "Bitbucket refused the team credential (401) on $what — check BITBUCKET_TEAM_TOKEN and BITBUCKET_TEAM_EMAIL (Basic needs the Atlassian account email)"
      fi
      die 2 "Bitbucket refused the team credential (401) on $what — check BITBUCKET_TEAM_TOKEN" ;;
    403)
      die 2 "Bitbucket denied $what (403)$msg — required scopes: $(jq -r '.error.detail.required // [] | if type == "array" then join(", ") else tostring end' "$o" 2>/dev/null || echo '?'); granted: $(jq -r '.error.detail.granted // [] | if type == "array" then join(", ") else tostring end' "$o" 2>/dev/null || echo '?')" ;;
    404) die 2 "$what was not found (404)$msg — the repository, the PR or the token's visibility" ;;
    429|5[0-9][0-9])
      [ -z "${BB_SOFT:-}" ] || return 4
      die 4 "$what answered HTTP $BB_HTTP$msg — recoverable" ;;
    *) die 4 "$what answered HTTP $BB_HTTP$msg — recoverable" ;;
  esac
}

# bbq <BBQL> → the query, URL-encoded.
bbq() { jq -rn --arg q "$1" '$q | @uri'; }
# bbs <value> → a BBQL string literal: double-quoted, `\` and `"` escaped.
bbs() { jq -rn --arg v "$1" '"\"" + ($v | gsub("\\\\"; "\\\\") | gsub("\""; "\\\"")) + "\""'; }

# What every PR row and document must be before anything is judged on it. A deleted source fork
# leaves its PRs with `source.repository: null` — never our repository, so never ours to act on.
PR_ROW='(type == "object" and (.id | type) == "number" and (.state | type) == "string"
  and (.source.branch.name | type) == "string" and (.destination.branch.name | type) == "string"
  and (.source.repository == null
       or ((.source.repository | type) == "object" and (.source.repository.uuid | type) == "string"))
  and (.destination.repository.uuid | type) == "string")'
DIFF_ROW='(type == "object" and ([.new.path, .old.path] | all(type == "string" or type == "null")
  and any(type == "string")))'

# bb_list <out> <row predicate> <first url> — every page into one array. A `next` URL is followed
# only when its scheme, host and path are the first request's (only the query may differ); an
# unusable page or row is a failed read, never filtered away; > 50 pages is refused.
bb_list() {
  local out="$1" row="$2" first="$3" url="$3" dir n=1 next files=()
  dir="$(mktemp -d "$TMP/list.XXXXXX")"
  while :; do
    [ "$n" -le 50 ] || die 4 "the list ${first%%\?*} is too long — refusing a partial list"
    bbreq GET "$url" "$dir/$n.json"
    jq -e "type == \"object\" and (.values | type) == \"array\" and all(.values[]; $row)
      and (.next == null or (.next | type) == \"string\")" "$dir/$n.json" >/dev/null 2>&1 \
      || die 4 "the list ${first%%\?*} is not usable — recoverable"
    files+=("$dir/$n.json")
    next="$(jq -r '.next // ""' "$dir/$n.json")"
    [ -n "$next" ] || break
    [ "${next%%\?*}" = "${first%%\?*}" ] && [[ "$next" != *[[:space:]]* ]] \
      || die 4 "a next page outside ${first%%\?*} — refusing"
    url="$next"; n=$((n + 1))
  done
  jq -s '[.[].values[]]' "${files[@]}" > "$out" || die 4 "the list ${first%%\?*} is not parseable"
}

# ---- bind: origin, the credential, the repository — before any PR request -----------------------

bind() {
  local u k fam link urls
  team_bb_origin_require
  team_bb_cred_load "$root"
  bbreq GET "$BB_BASE" "$TMP/repo.json"
  jq -e 'type == "object" and (.uuid | type) == "string" and (.full_name | type) == "string"' \
    "$TMP/repo.json" >/dev/null 2>&1 || die 4 "the repository read of $WS/$REPO is not parseable — recoverable"
  u="$(jq -r '.uuid' "$TMP/repo.json")"
  [ "$u" = "$UUID" ] \
    || die 2 "repository $WS/$REPO has uuid $u, not teams.bitbucket.repository_uuid — run /setup:teams"
  [ "$(jq -r '.full_name | ascii_downcase' "$TMP/repo.json")" = "$WS/$REPO" ] \
    || die 2 "repository $UUID is $(jq -r '.full_name' "$TMP/repo.json"), not $WS/$REPO — run /setup:teams"
  urls="$(git remote get-url origin 2>/dev/null)"$'\n'"$(git remote get-url --push --all origin 2>/dev/null)"
  while IFS= read -r u; do
    [ -n "$u" ] || continue
    k="$(team_bb_addr_key "$u")"; fam="${k%% *}"
    link="$(jq -r --arg f "$fam" 'first(.links.clone[]? | select(.name == $f) | .href | strings) // ""' \
      "$TMP/repo.json" 2>/dev/null || true)"
    [ -n "$k" ] && [ -n "$link" ] && [ "$k" = "$(team_bb_addr_key "$link")" ] \
      || die 2 "origin ${k:-?} is not the $fam clone link of $WS/$REPO (${link:+$(team_bb_addr_key "$link")}) — run /setup:teams"
  done <<<"$urls"
}

# ---- reads ----------------------------------------------------------------------------------------

pr_get() {  # pr_get <id> [out] → $TMP/pr.json (or <out>)
  local n="$1" out="${2:-$TMP/pr.json}"
  bbreq GET "$BB_BASE/pullrequests/$n" "$out"
  jq -se --argjson n "$n" "length == 1 and (.[0] | $PR_ROW and .id == \$n)" "$out" >/dev/null 2>&1 \
    || die 4 "the answer for PR #$n is not a pull request — recoverable"
  # Addressed under our repository, so it targets it; anything else is refused, never acted on.
  [ "$(jq -r '.destination.repository.uuid' "$out")" = "$UUID" ] \
    || die 3 "PR #$n targets $(jq -r '.destination.repository.full_name // "?"' "$out"), not $WS/$REPO"
}

ls_remote() {  # ls_remote <ref> → the sha, empty when the ref is absent
  local out
  out="$(git ls-remote origin "$1" 2>"$TMP/err")" \
    || host_fail "git ls-remote origin '$1' failed — recoverable"
  printf '%s' "$out" | awk 'NR == 1 { print $1 }'
}

# bb_expand <hash> → the full commit id when <hash> (7-40 hex) names exactly one local object and it
# is a commit; else nothing. Object ids only — never a ref name.
bb_expand() {
  local h="$1" ids
  [[ "$h" =~ ^[0-9a-f]{7,40}$ ]] || return 0
  ids="$(git rev-parse --disambiguate="$h" 2>/dev/null)" || return 0
  [ -n "$ids" ] && [ "$(printf '%s\n' "$ids" | wc -l | tr -d ' ')" = 1 ] || return 0
  [ "$(git cat-file -t "$ids" 2>/dev/null)" = commit ] || return 0
  printf '%s' "$ids"
}

# The fork check comes FIRST and on its own exit text: a fork's PR with the right branch names would
# otherwise read as a plain ref mismatch and get retried.
refuse_fork_or_inactive() {  # refuse_fork_or_inactive <id> [file]
  local f="${2:-$TMP/pr.json}"
  [ "$(jq -r '.source.repository.uuid // ""' "$f")" = "$UUID" ] \
    || die 3 "PR #$1 is from a fork (repository $(jq -r '.source.repository.full_name // "deleted"' "$f"))"
  [ "$(jq -r '.state' "$f")" = OPEN ] || die 3 "PR #$1 identity mismatch"
}

check_identity() {  # check_identity <id> <source branch> <target branch>
  refuse_fork_or_inactive "$1"
  jq -e --arg s "$2" --arg t "$3" '.source.branch.name == $s and .destination.branch.name == $t' \
    "$TMP/pr.json" >/dev/null || die 3 "PR #$1 identity mismatch"
}

# The full head: for an OPEN PR the live branch head, only when it extends the PR's short hash; for
# any other state the hash expanded locally. Otherwise "" — the validator waits, never guesses.
head_sha() {
  local h live
  h="$(jq -r '.source.commit.hash // "" | tostring' "$TMP/pr.json")"
  # A fork's branch is not in our origin: its name there may be somebody else's head.
  [ "$(jq -r '.source.repository.uuid // ""' "$TMP/pr.json")" = "$UUID" ] || return 0
  if [ "$(jq -r '.state' "$TMP/pr.json")" = OPEN ]; then
    [[ "$h" =~ ^[0-9a-f]{7,40}$ ]] || return 0
    live="$(ls_remote "refs/heads/$(jq -r '.source.branch.name' "$TMP/pr.json")")"
    case "$live" in "$h"*) printf '%s' "$live" ;; esac
  else
    bb_expand "$h"
  fi
}

state_json() {  # state_json <id> <sha> → $TMP/state.json from $TMP/pr.json
  jq -c --arg u "$UUID" --arg fn "$WS/$REPO" --arg sha "$2" '{id: .id,
      status: (if .state == "OPEN" then "active" elif .state == "MERGED" then "completed"
               elif .state == "DECLINED" or .state == "SUPERSEDED" then "abandoned" else "unknown" end),
      draft: (if (.draft | type) == "boolean" then .draft else null end),
      repo: (if .source.repository.uuid == $u and .destination.repository.uuid == $u then $fn
             else "repository \(.source.repository.full_name // "deleted")" end),
      source_ref: ("refs/heads/" + (.source.branch.name // "")),
      target_ref: ("refs/heads/" + (.destination.branch.name // "")),
      source_sha: $sha}' "$TMP/pr.json" > "$TMP/state.json" \
    || die 4 "the state of PR #$1 is not parseable"
}

# ---- readiness ------------------------------------------------------------------------------------

emit_readiness() {  # emit_readiness <merge> <target_sha> <merge_sha> <source_sha> <parents_ok> <reason> [<p1>]
  jq -nc --arg m "$1" --arg t "$2" --arg g "$3" --arg s "$4" --argjson p "$5" --arg r "$6" \
    --arg b "${7:-}" \
    '{merge: $m, target_sha: $t, merge_sha: $g, source_sha: $s, parents_ok: $p, reason: $r,
      merge_base_sha: $b}'
}

# No merge ref and no host conflict verdict read here: a PR whose live source head extends its short
# hash yields `merge: "local"` with both tips; the caller builds the merge and refuses a conflict.
op_readiness() {  # op_readiness <id>
  local n="$1" h tgt src
  pr_get "$n"
  refuse_fork_or_inactive "$n"
  h="$(jq -r '.source.commit.hash // "" | tostring' "$TMP/pr.json")"
  tgt="$(ls_remote "refs/heads/$(jq -r '.destination.branch.name' "$TMP/pr.json")")"
  src="$(ls_remote "refs/heads/$(jq -r '.source.branch.name' "$TMP/pr.json")")"
  [ -n "$tgt" ] || { emit_readiness pending "" "" "$src" false no-target; exit 4; }
  if [ -z "$src" ] || ! [[ "$h" =~ ^[0-9a-f]{7,40}$ ]] || [ "${src#"$h"}" = "$src" ]; then
    emit_readiness pending "$tgt" "" "$src" false source-moved; exit 4
  fi
  emit_readiness local "$tgt" "" "$src" false no-merge-ref
}

# ---- create / publish / body ----------------------------------------------------------------------

# A list by branch names also returns a fork's PR of the same branch name; publishing or returning
# that one would act on somebody else's branch — keep only ours on both sides, both exact branch
# names, and refuse rather than pick when more than one matches.
FOUND=""; FOUND_DRAFT=""
find_open() {  # find_open <source> <target>
  local c
  bb_list "$TMP/open.json" "$PR_ROW" "$BB_BASE/pullrequests?state=OPEN&pagelen=50&q=$(bbq \
    "source.branch.name = $(bbs "$1") AND destination.branch.name = $(bbs "$2")")"
  jq -c --arg u "$UUID" --arg h "$1" --arg b "$2" '[.[] | select(.source.repository.uuid == $u
      and .destination.repository.uuid == $u and .state == "OPEN"
      and .source.branch.name == $h and .destination.branch.name == $b)]' "$TMP/open.json" \
    > "$TMP/cand.json" || die 4 "the PR list for $1 is not parseable"
  c="$(jq -r 'length' "$TMP/cand.json")"
  [ "$c" -le 1 ] || die 3 "ambiguous: $(jq -r '[.[].id | tostring] | join(",")' \
    "$TMP/cand.json") open for $1 → $2"
  FOUND="$(jq -r '.[0].id // ""' "$TMP/cand.json")"
  # `// ""` would swallow a legitimate `false`.
  FOUND_DRAFT="$(jq -r 'if (.[0] | type) != "object" then "" else (.[0].draft | tostring) end' \
    "$TMP/cand.json")"
}

# The fields a one-field PUT must leave alone, compared before and after it. The effective
# description is body-get's: `.description`, else `.summary.raw`.
VIEW='{title: (.title // null), description: (.description // .summary.raw // null),
  reviewers: ([.reviewers[]?.uuid] | sort), draft: .draft}'

view_of() { jq -cS "$VIEW" "$1"; }

# pre_put <id> — the first read ($TMP/pre.json) refused for a fork or an inactive PR, then a re-read
# right before the PUT that must still equal it. The window from that re-read to the PUT stays open
# (no version precondition on a PR PUT) — the accepted residual.
pre_put() {
  pr_get "$1" "$TMP/pre.json"
  refuse_fork_or_inactive "$1" "$TMP/pre.json"
}
reread_before_put() {
  pr_get "$1" "$TMP/pre2.json"
  [ "$(view_of "$TMP/pre.json")" = "$(view_of "$TMP/pre2.json")" ] \
    || die 4 "#$1 changed while $2 — recoverable, re-run"
}

op_publish() {  # op_publish <id> — idempotent: an already-published PR is not written
  local n="$1"
  pre_put "$n"
  [ "$(jq -r '.draft | tostring' "$TMP/pre.json")" != false ] || return 0
  reread_before_put "$n" publishing
  printf '{"draft":false}\n' > "$TMP/put.json"
  BB_PASS='2[0-9][0-9]|400' bbreq PUT "$BB_BASE/pullrequests/$n" "$TMP/upd.json" "$TMP/put.json"
  [ "$BB_HTTP" != 400 ] || die 4 "Bitbucket refused the draft-only update of PR #$n — #496 records the live shape"
  pr_get "$n" "$TMP/post.json"
  jq -e -n --slurpfile a "$TMP/pre.json" --slurpfile b "$TMP/post.json" "(\$a[0] | $VIEW) as \$x
    | (\$b[0] | $VIEW) as \$y
    | \$y.draft == false and (\$x | del(.draft)) == (\$y | del(.draft))" >/dev/null 2>&1 \
    || die 4 "PR #$n is still a draft, or another field changed, after the update — recoverable"
}

# The state rules of the GitHub adapter, applied to WHATEVER the list found — the PR we already had,
# or the one that turned up after our create.
settle_found() {  # settle_found draft|ready
  case "$1/$FOUND_DRAFT" in
    draft/true|ready/false) echo "pr=$FOUND" ;;
    draft/false) die 3 "PR #$FOUND is already published — not reverting" ;;
    ready/true)  op_publish "$FOUND"; echo "pr=$FOUND" ;;
    *) die 4 "the PR list gave no draft flag for PR #$FOUND" ;;
  esac
}

op_create() {  # op_create draft|ready <source> <target> <title> <body file>
  local mode="$1" head="$2" base="$3" title="$4"
  cp "$5" "$TMP/body" 2>/dev/null || die 2 "body file '$5' cannot be read"
  find_open "$head" "$base"
  if [ -n "$FOUND" ]; then settle_found "$mode"; return 0; fi
  jq -n --rawfile d "$TMP/body" --arg t "$title" --arg h "$head" --arg b "$base" \
    --argjson dr "$([ "$mode" = draft ] && echo true || echo false)" \
    '{title: $t, description: $d, source: {branch: {name: $h}}, destination: {branch: {name: $b}},
      close_source_branch: false, draft: $dr}' > "$TMP/post-body.json" \
    || die 2 "the create body cannot be built"
  # An unknown outcome (curl failure, 000, 5xx) is not fatal: a create that succeeded and then lost
  # its answer must not produce a SECOND PR on the retry. The truth is the list.
  BB_SOFT=1 bbreq POST "$BB_BASE/pullrequests" "$TMP/created.json" "$TMP/post-body.json" || true
  find_open "$head" "$base"
  [ -n "$FOUND" ] || host_fail "the create left no open PR for $head → $base — recoverable"
  settle_found "$mode"
}

op_body_set() {  # op_body_set <id> <file>
  local n="$1"
  cp "$2" "$TMP/body" 2>/dev/null || die 2 "body file '$2' cannot be read"
  pre_put "$n"
  reread_before_put "$n" "setting its body"
  jq -n --rawfile d "$TMP/body" '{description: $d}' > "$TMP/put.json" \
    || die 2 "body file '$2' cannot be sent"
  bbreq PUT "$BB_BASE/pullrequests/$n" "$TMP/upd.json" "$TMP/put.json"
  pr_get "$n" "$TMP/post.json"
  jq -e -n --rawfile d "$TMP/body" --slurpfile a "$TMP/pre.json" --slurpfile b "$TMP/post.json" \
    "(\$a[0] | $VIEW) as \$x | (\$b[0] | $VIEW) as \$y
    | \$y.description == \$d and (\$x | del(.description)) == (\$y | del(.description))" \
    >/dev/null 2>&1 || die 4 "the body of PR #$n is not the file's, or another field changed, after the update — recoverable"
}

# ---- by-branch / prs / files / merged (read-only) ------------------------------------------------

ALL_STATES='state=OPEN&state=MERGED&state=DECLINED&state=SUPERSEDED'

# by-branch: this repository's PRs of a source branch, any state. An OPEN request of that branch to
# the current parent fails the call: its id is not ours to name, and `none` would let the caller
# delete a branch somebody still merges from. Accepted limit: a detached former parent is not seen.
op_by_branch() {  # op_by_branch <branch>
  local b="$1" ids pws puuid pfn foreign
  bb_list "$TMP/bb.json" "$PR_ROW" "$BB_BASE/pullrequests?$ALL_STATES&pagelen=50&q=$(bbq \
    "source.branch.name = $(bbs "$b")")"
  ids="$(jq -r --arg u "$UUID" --arg b "$b" '[.[] | select(.source.repository.uuid == $u
    and .destination.repository.uuid == $u and .source.branch.name == $b) | .id] | unique
    | map(tostring) | join(" ")' "$TMP/bb.json")" || die 4 "the PR list for $b is not parseable"
  if jq -e '.parent != null' "$TMP/repo.json" >/dev/null 2>&1; then
    pfn="$(jq -r '.parent.full_name // "" | strings' "$TMP/repo.json")"
    puuid="$(jq -r '.parent.uuid // "" | strings' "$TMP/repo.json")"
    pws="${pfn%%/*}"
    [[ "$pws" =~ ^[A-Za-z0-9_.-]+$ ]] && [[ "$puuid" =~ ^\{[0-9a-fA-F-]{36}\}$ ]] \
      || die 4 "the parent of $WS/$REPO is not readable — recoverable"
    BB_ALL4=1 bb_list "$TMP/bbp.json" "$PR_ROW" "$API/$pws/$(jq -rn --arg u "$puuid" '$u | @uri')/pullrequests?state=OPEN&pagelen=50&q=$(bbq \
      "source.repository.uuid = $(bbs "$UUID") AND source.branch.name = $(bbs "$b")")"
    foreign="$(jq -r --arg u "$UUID" --arg b "$b" 'first(.[] | select(.source.repository.uuid == $u
      and .source.branch.name == $b and .state == "OPEN") | "#\(.id)") // ""' "$TMP/bbp.json")" \
      || die 4 "the parent's PR list for $b is not parseable"
    [ -z "$foreign" ] || die 4 "an open request of $b targets $pfn ($foreign) — by-branch cannot name it"
  fi
  echo "${ids:-none}"
}

# expand_map <file of hashes> → {"<hash>": "<full id>"|null} for every line, by bb_expand.
expand_map() {
  local h
  while IFS= read -r h; do
    [ -n "$h" ] || continue
    jq -nc --arg h "$h" --arg f "$(bb_expand "$h")" '{($h): (if $f == "" then null else $f end)}'
  done < "$1" | jq -s 'add // {}'
}

PR_OUT='def row($rel; $mc): {number: .id, title: (.title // ""),
  state: (if .state == "OPEN" then "OPEN" elif .state == "MERGED" then "MERGED" else "CLOSED" end),
  merged_at: (if .state == "MERGED" then (.updated_on // null) else null end),
  updated_at: (.updated_on // null),
  merge_commit: (if .state == "MERGED" then ($mc[.merge_commit.hash? // ""] // null) else null end),
  head_ref: (.source.branch.name // ""), base_ref: (.destination.branch.name // ""),
  url: (.links.html.href? // ""), relation: $rel};
def is_branch($k): ((.source.branch.name // "") | test("^[^/]+/" + $k + "-"));'

# prs: BBQL `~` (contains) over title, description and source branch, then the boundary-safe match
# here — `ABC-17` never matches `ABC-175`. Any failed read is exit 4, never an empty or partial list.
op_prs() {  # op_prs <KEY>
  local k="$1"
  bb_list "$TMP/prs.json" "$PR_ROW" "$BB_BASE/pullrequests?$ALL_STATES&pagelen=50&q=$(bbq \
    "title ~ $(bbs "$k") OR description ~ $(bbs "$k") OR source.branch.name ~ $(bbs "$k")")"
  jq -r '.[] | select(.state == "MERGED") | .merge_commit.hash? // empty | strings' "$TMP/prs.json" \
    | sort -u > "$TMP/mc.txt"
  expand_map "$TMP/mc.txt" > "$TMP/mc.json" || die 4 "merge commits for $k cannot be expanded"
  jq --arg k "$k" --arg u "$UUID" --slurpfile mc "$TMP/mc.json" "$PR_OUT"' map(select(.destination.repository.uuid == $u))
    | unique_by(.id) | map(select([.title, .description, .source.branch.name] | map(. // "")
        | any(test("(^|[^A-Za-z0-9-])" + $k + "([^0-9]|$)")))
      | row(if (.description // "" | test("(^|[^A-Za-z0-9])(close[sd]?|fix(e[sd])?|resolve[sd]?):? +" + $k
              + "([^0-9]|$)"; "i")) then "closes" elif is_branch($k) then "branch" else "mentions" end;
            $mc[0]))
    | sort_by(.number)' "$TMP/prs.json" || die 4 "the PR list for $k is not parseable"
}

lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

# files: the diffstat answers 302; its Location is checked here and the request REBUILT under the
# uuid base (never followed as given). The revspec must be <hex>(%0D|..)<hex>, each optionally
# prefixed by our own repository, the two runs the PR's own commit hashes; a `path` filter is
# refused. The list is complete only when both PR reads agree on the comparison.
op_files() {  # op_files <id>
  local n="$1" loc rest rev query left right sh dh pa pb ok="" kv
  pr_get "$n" "$TMP/f-before.json"
  BB_PASS=302 bbreq GET "$BB_BASE/pullrequests/$n/diffstat" "$TMP/ds.json"
  loc="$(grep -i '^location:' "$TMP/h" | tail -n 1 | cut -d: -f2- | tr -d '\r' | sed 's/^ *//')"
  pa="$API/$WS/$REPO/diffstat/"; pb="$(lower "$API/$WS/$UE/diffstat/")"
  case "$(lower "$loc")" in
    "$pa"*) rest="${loc:${#pa}}" ;;
    "$pb"*) rest="${loc:${#pb}}" ;;
    *) die 4 "the diffstat of PR #$n redirects off $WS/$REPO — refusing" ;;
  esac
  rev="${rest%%\?*}"; query=""; [ "$rev" = "$rest" ] || query="${rest#*\?}"
  case "$rev" in
    *%0D*|*%0d*) left="${rev%%%0[Dd]*}"; right="${rev#*%0[Dd]}" ;;
    *..*) left="${rev%%..*}"; right="${rev#*..}" ;;
    *) die 4 "the diffstat of PR #$n names no comparison — refusing" ;;
  esac
  for kv in "$WS/$REPO:" "$(lower "$WS/$UE"):"; do
    case "$(lower "$left")" in "$kv"*) left="${left:${#kv}}" ;; esac
    case "$(lower "$right")" in "$kv"*) right="${right:${#kv}}" ;; esac
  done
  sh="$(jq -r '.source.commit.hash // "" | tostring' "$TMP/f-before.json")"
  dh="$(jq -r '.destination.commit.hash // "" | tostring' "$TMP/f-before.json")"
  if [[ "$left" =~ ^[0-9a-f]{7,40}$ ]] && [[ "$right" =~ ^[0-9a-f]{7,40}$ ]] \
    && [[ "$sh" =~ ^[0-9a-f]{7,40}$ ]] && [[ "$dh" =~ ^[0-9a-f]{7,40}$ ]]; then
    pfx() { [[ "$1" == "$2"* ]] || [[ "$2" == "$1"* ]]; }
    if { pfx "$left" "$sh" && pfx "$right" "$dh"; } || { pfx "$left" "$dh" && pfx "$right" "$sh"; }; then ok=1; fi
  fi
  [ -n "$ok" ] || die 4 "the diffstat of PR #$n compares other commits — refusing"
  [[ "$query" =~ ^[A-Za-z0-9_.=\&%-]*$ ]] || die 4 "the diffstat of PR #$n carries an unexpected query — refusing"
  for kv in ${query//&/ }; do
    [ "$(lower "${kv%%=*}")" != path ] || die 4 "the diffstat of PR #$n is filtered by path — refusing"
  done
  bb_list "$TMP/diffs.json" "$DIFF_ROW" "$BB_BASE/diffstat/$rest"
  pr_get "$n" "$TMP/f-after.json"
  jq -n --argjson n "$n" --slurpfile a "$TMP/f-before.json" --slurpfile b "$TMP/f-after.json" \
    --slurpfile d "$TMP/diffs.json" 'def br: {source, destination}
      | map_values({uuid: .repository.uuid?, branch: .branch.name?, hash: .commit.hash?});
    def hex: type == "string" and test("^[0-9a-f]{7,40}$");
    ($d[0] | map(.new.path // .old.path)
      | reduce .[] as $f ([]; if index([$f]) then . else . + [$f] end)) as $f
    | {pr: $n, files: $f,
       truncated: ((($a[0] | br) == ($b[0] | br) and ($a[0].source.commit.hash | hex)
         and ($a[0].destination.commit.hash | hex)) | not)}' \
    || die 4 "files of PR #$n are not parseable"
}

# merged: PRs merged into <base> and updated since <date> (Bitbucket keeps no merge time, so
# merged_at is updated_on — a PR merged earlier but updated since appears). merge_commit is the
# merge hash expanded locally, or null — never the short hash, never the source head.
op_merged() {  # op_merged <base> <since>
  local base="$1" since="$2" norm
  norm="$(jq -rn --arg s "$since" '$s | if test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$") then . + "T00:00:00+00:00"
    else capture("^(?<d>[0-9-]{10})T(?<hm>[0-9]{2}:[0-9]{2})(?<sec>:[0-9]{2})?(?<z>Z|[+-][0-9]{2}:[0-9]{2})$")
      | .d + "T" + .hm + (.sec // ":00") + (if .z == "Z" then "+00:00" else .z end) end')" \
    || die 2 "merged: --since '$since' is not an ISO date"
  bb_list "$TMP/mlist.json" "$PR_ROW" "$BB_BASE/pullrequests?state=MERGED&pagelen=50&q=$(bbq \
    "destination.branch.name = $(bbs "$base") AND updated_on >= $norm")"
  jq -r '.[] | .merge_commit.hash? // empty | strings' "$TMP/mlist.json" | sort -u > "$TMP/mc.txt"
  expand_map "$TMP/mc.txt" > "$TMP/mc.json" || die 4 "merge commits of $base cannot be expanded"
  jq --arg u "$UUID" --arg b "$base" --arg s "$norm" --slurpfile mc "$TMP/mc.json" '
    def epoch: capture("^(?<b>[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(\\.[0-9]+)?(?<z>Z|[+-][0-9]{2}:[0-9]{2})$")
      | ((.b + "Z") | fromdateiso8601) - (if .z == "Z" then 0 else ((.z[1:3] | tonumber) * 3600
          + (.z[4:6] | tonumber) * 60) * (if .z[0:1] == "-" then -1 else 1 end) end);
    ($s | epoch) as $cut
    | [.[] | select(.destination.repository.uuid == $u and .state == "MERGED"
        and .destination.branch.name == $b)
      | (.updated_on | epoch) as $t | select($t >= $cut)
      | {number: .id, title: (.title // ""), merge_commit: ($mc[0][.merge_commit.hash? // ""] // null),
         head_ref: .source.branch.name, base_ref: .destination.branch.name, closes: [],
         merged_at: .updated_on, t: $t}]
    | unique_by(.number) | sort_by(.t) | map(del(.t))' "$TMP/mlist.json" \
    || die 4 "merged PRs of $base are not parseable"
}

# preflight: every start problem as one line, exit 0 — team_ticket_checks stops on a non-zero one.
op_preflight() {
  local out
  command -v curl >/dev/null 2>&1 || { echo "curl not on PATH — required for pr_provider=bitbucket"; return 0; }
  out="$( (team_bb_cred_load "$root") 2>&1 )" || { printf '%s\n' "$out" | sed -n 's/^error: //p' | tail -n 1; return 0; }
  out="$( (bind) 2>&1 )" || { printf '%s\n' "$out" | sed -n 's/^error: //p' | tail -n 1; return 0; }
  return 0
}

# ---- run --------------------------------------------------------------------------------------------

case "$op" in preflight) op_preflight; exit 0 ;; esac

bind

case "$op" in
  coords)    printf '%s/%s\n' "$WS" "$REPO" ;;
  state)
    pr_get "$1"
    if [ -n "$IDENT" ]; then check_identity "$1" "$IDENT_S" "$IDENT_T"; fi
    # The live head only after the checks: a failing ls-remote must not mask a fork refusal.
    sha="$(head_sha)"
    state_json "$1" "$sha"
    cat "$TMP/state.json" ;;
  identity)  pr_get "$1"; check_identity "$1" "$2" "$3" ;;
  readiness) op_readiness "$1" ;;
  create)    op_create "$MODE" "$HEAD" "$BASE" "$TITLE" "$BODY_FILE" ;;
  publish)   op_publish "$1"; echo "pr=$1" ;;
  body-get)  pr_get "$1"; jq -j '.description // .summary.raw // "" | tostring' "$TMP/pr.json" ;;
  body-set)  op_body_set "$1" "$2" ;;
  by-branch) op_by_branch "$1" ;;
  prs)       op_prs "$1" ;;
  files)     op_files "$1" ;;
  merged)    op_merged "$BASE" "$SINCE" ;;
esac
