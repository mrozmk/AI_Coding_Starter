#!/usr/bin/env bash
# Bitbucket Cloud pull requests for the solo commands (/pr-create Step 7a, /pr-merge
# `## Bitbucket path`): every Bitbucket request of those commands and every decision computable from
# host data. REST 2.0 through `curl` against https://api.bitbucket.org/2.0; the repository is bound
# from origin by one read and addressed by its `{uuid}` afterwards, never by the slug.
#
# Decision (#495): the solo commands call this core helper, not the team PR adapter:
# team-pr-bitbucket.sh ships only with the team harness (.claude/team/manifest.txt), binds to
# `teams.bitbucket` and the team's own token, and its merges stay closed until #496. This file is
# core (no `team-` name, no manifest entry); it sources the core `team-profile.sh` for
# `team_bb_addr_key` (the one Bitbucket address key) and `team_bb_curl` (https only, no redirect, the
# credential as a curl config on stdin) — never the team's own credential loader or origin check
# (team token, team wording); the credential and the origin rule below are this helper's own.
#
# Credential: BITBUCKET_PR_EMAIL + BITBUCKET_PR_TOKEN (a personal Atlassian API token) from the
# environment, else the repo root's `.env` (last value wins, quotes stripped, never sourced). Never
# BITBUCKET_TOKEN / BITBUCKET_EMAIL (the read-only /pr-comments pair) or BITBUCKET_TEAM_TOKEN. Every
# Bitbucket variable is removed from the environment before the first external command, so no child
# (git, python3, curl) inherits one; the token reaches curl only on its stdin.
#
# Usage (run from inside the checkout; JSON or one line on stdout). Every op but coords and identity
# takes --repo-uuid <U> (the `uuid` coords printed) and refuses when origin now binds another one:
#   coords                                                {workspace,repo,uuid,full_name}
#   identity                                              `display_name (nickname)` of the token owner
#   find --source <B> [--dest <D>] [--state OPEN|MERGED]  [{id,title,url,draft,target_branch,hash}]
#   create --source <B> --dest <D> --title <T> --body-file <F> [--draft]   {id,url,draft,outcome}
#                                       outcome: created (this POST made it) | recovered (found after
#                                       a lost or failed answer) | existing (open before the POST);
#                                       draft null = unknown
#   state <id>                                            normalised PR JSON with `decision`
#   check <id>                                            `ok <source> <target> <full sha|->` (ownership)
#   ready <id> --sha <S> --source <B> --target <T>        publishes a draft
#   merge <id> --sha <S> --source <B> --target <T> --method merge|squash|rebase   {landed_sha,target_branch}
#   cleanup-check <id> --head-sha <S>                     delete-remote <b> | keep-both — … |
#                                                         keep-remote — … | nothing-remote
#
# The merge API takes no head sha: `merge` pins the head by a read right before the call (PR hash,
# branches, repositories, origin's live head) and after it (the merged PR's hash and destination, the
# landed commit's parents). Never a decline, never `close_source_branch: true`, never a push.
#
# Exit: 0 ok · 2 usage, coordinates, binding or credential · 3 refusal (one line naming the reason
#   and its fix) · 4 recoverable host/network error (URL user info redacted).
# Bash 3.2 compatible (macOS /bin/bash).

# Builtins only up to the unset: an inherited xtrace would print the copy, allexport would export it.
set +x +a
unset _PR_TOK _PR_EMAIL
_PR_TOK="${BITBUCKET_PR_TOKEN-}"
_PR_EMAIL="${BITBUCKET_PR_EMAIL-}"
unset BITBUCKET_PR_TOKEN BITBUCKET_PR_EMAIL BITBUCKET_TOKEN BITBUCKET_EMAIL BITBUCKET_TEAM_TOKEN \
  BITBUCKET_TEAM_EMAIL TEAM_BB_TOKEN TEAM_BB_EMAIL
set -uo pipefail

ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" \
  || { echo "bitbucket-pr: not inside a git checkout" >&2; exit 2; }
# shellcheck source=team-profile.sh
. "$ROOT/.claude/lib/team-profile.sh"
ORIGIN_PY="$ROOT/.claude/lib/git_origin.py"
API=https://api.bitbucket.org/2.0
SCOPES="read:repository:bitbucket, read:pullrequest:bitbucket, write:pullrequest:bitbucket, read:user:bitbucket"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

redact() { python3 -I "$ORIGIN_PY" redact -; }
die() { printf 'bitbucket-pr: %s\n' "$2" | redact >&2; exit "$1"; }
host_err() { [ ! -s "$TMP/err" ] || sed 's/^/  | /' "$TMP/err" | redact >&2; }
usage() { die 2 "usage: bitbucket-pr.sh coords|identity|find|create|state|check|ready|merge|cleanup-check … (see the header)"; }

# ---- credential ------------------------------------------------------------------------------------

cred_load() {
  local env="$ROOT/.env" tok="" em=""
  if [ -n "$_PR_TOK" ]; then
    tok="$_PR_TOK"; em="$_PR_EMAIL"
  elif [ -f "$env" ]; then
    tok="$(grep -E '^BITBUCKET_PR_TOKEN=' "$env" 2>/dev/null | tail -1 | cut -d= -f2- | tr -d '"'"'" || true)"
    em="$(grep -E '^BITBUCKET_PR_EMAIL=' "$env" 2>/dev/null | tail -1 | cut -d= -f2- | tr -d '"'"'" || true)"
  fi
  _PR_TOK=""; _PR_EMAIL=""
  case "$tok$em" in
    *$'\r'*|*$'\n'*) die 2 "BITBUCKET_PR_TOKEN or BITBUCKET_PR_EMAIL holds a line break (a CRLF .env?)" ;;
  esac
  [ -n "$tok" ] || die 2 "BITBUCKET_PR_TOKEN not found (environment or .env) — the solo Bitbucket PR path needs a personal Atlassian API token: BITBUCKET_PR_EMAIL=<account email> and BITBUCKET_PR_TOKEN=<token> with scopes $SCOPES; create it at https://id.atlassian.com/manage-profile/security/api-tokens"
  [ -n "$em" ] || die 2 "BITBUCKET_PR_TOKEN without BITBUCKET_PR_EMAIL — a repository access token acts as the repository bot — /pr-create and /pr-merge act as you; set BITBUCKET_PR_EMAIL with your personal API token"
  # Plain shell variables (unset above, so never exported): team_bb_curl_cfg reads them.
  TEAM_BB_TOKEN="$tok"; TEAM_BB_EMAIL="$em"
  export -n TEAM_BB_TOKEN TEAM_BB_EMAIL
}

# ---- requests --------------------------------------------------------------------------------------

# bb_call <method> <url> [<body file>] → the body in $TMP/resp, the code in BB_HTTP (000 on a
# transport failure). Always returns 0: the caller decides what a failure means.
BB_HTTP=""
bb_call() {
  local m="$1" u="$2" b="${3:-}" rc=0
  local -a x=()
  [ -z "$b" ] || x=(-H 'Content-Type: application/json' --data-binary "@$b")
  : > "$TMP/resp"
  BB_HTTP="$(team_bb_curl -X "$m" -o "$TMP/resp" -w '%{http_code}' ${x[@]+"${x[@]}"} "$u" \
    2>"$TMP/err")" || rc=$?
  if [ "$rc" != 0 ] || ! [[ "$BB_HTTP" =~ ^[1-5][0-9][0-9]$ ]]; then BB_HTTP=000; fi
  return 0
}

host_msg() { jq -r '.error.message // empty | tostring' "$TMP/resp" 2>/dev/null | head -c 300 || true; }

# bb_fail <what> — the generic mapping of the last answer (never returns).
bb_fail() {
  local what="$1" msg
  msg="$(host_msg)"; [ -z "$msg" ] || msg=" ($msg)"
  case "$BB_HTTP" in
    000) host_err; die 4 "$what failed (no answer) — recoverable" ;;
    401) die 2 "Bitbucket refused the credential (401) on $what — check BITBUCKET_PR_TOKEN and BITBUCKET_PR_EMAIL (the Atlassian account email)" ;;
    403) die 2 "Bitbucket denied $what (403)$msg — required scopes: $(jq -r '.error.detail.required // [] | if type == "array" then join(", ") else tostring end' "$TMP/resp" 2>/dev/null || echo '?'); granted: $(jq -r '.error.detail.granted // [] | if type == "array" then join(", ") else tostring end' "$TMP/resp" 2>/dev/null || echo '?'); the token needs $SCOPES" ;;
    404) die 2 "$what was not found (404)$msg — the repository, the PR or the token's visibility" ;;
    *) die 4 "$what answered HTTP $BB_HTTP$msg — recoverable" ;;
  esac
}

# bbreq <method> <url> <out> [<body file>] — a request that must answer 2xx, else bb_fail.
bbreq() {
  bb_call "$1" "$2" "${4:-}"
  cp "$TMP/resp" "$3"
  [[ "$BB_HTTP" =~ ^2[0-9][0-9]$ ]] || bb_fail "$1 ${2%%\?*}"
}

# bbq <text> → URL-encoded; bbs <value> → a BBQL string literal (`\` and `"` escaped).
bbq() { jq -rn --arg q "$1" '$q | @uri'; }
bbs() { jq -rn --arg v "$1" '"\"" + ($v | gsub("\\\\"; "\\\\") | gsub("\""; "\\\"")) + "\""'; }

# A PR row or document: `source.repository` present (null = a deleted fork), every field the
# decisions read typed; a row missing one makes the whole lookup unusable, never silently dropped.
PR_ROW='(type == "object" and (.id | type) == "number" and (.id | floor) == .id
  and (.state | type) == "string" and (.source | type) == "object" and (.source | has("repository"))
  and (.source.repository == null
       or ((.source.repository | type) == "object" and (.source.repository.uuid | type) == "string"))
  and (.source.branch.name | type) == "string" and (.destination.branch.name | type) == "string"
  and (.destination.repository.uuid | type) == "string")'
STATUS_ROW='(type == "object" and (.key | type) == "string"
  and ((.state | type) == "string") and (.state as $s | ["SUCCESSFUL", "INPROGRESS", "FAILED", "STOPPED"] | index($s)) != null)'

# bb_list <out> <row predicate> <first url> — every page into one array, or non-zero: a non-200
# answer (BB_HTTP says which), an unusable page or row, a `next` outside the first request's path,
# a collected count other than a page's `size`, more than 50 pages.
bb_list() {
  local out="$1" row="$2" first="$3" url="$3" dir n=1 next
  local -a files=()
  dir="$(mktemp -d "$TMP/list.XXXXXX")" || return 1
  while :; do
    [ "$n" -le 50 ] || return 1
    bb_call GET "$url"
    [ "$BB_HTTP" = 200 ] || return 1
    cp "$TMP/resp" "$dir/$n.json"
    jq -e "type == \"object\" and (.values | type) == \"array\" and all(.values[]; $row)
      and (.next == null or (.next | type) == \"string\") and (.size == null or (.size | type) == \"number\")" \
      "$dir/$n.json" >/dev/null 2>&1 || return 1
    files+=("$dir/$n.json")
    next="$(jq -r '.next // ""' "$dir/$n.json")"
    [ -n "$next" ] || break
    [ "${next%%\?*}" = "${first%%\?*}" ] && [[ "$next" != *[[:space:]]* ]] || return 1
    url="$next"; n=$((n + 1))
  done
  jq -s '[.[].values[]]' "${files[@]}" > "$out" 2>/dev/null || return 1
  jq -e -s --slurpfile all "$out" '($all[0] | length) as $n | all(.[]; .size == null or .size == $n)' \
    "${files[@]}" >/dev/null 2>&1
}

# list_fail <what> — why bb_list failed: an unusable collection, or the generic mapping.
list_fail() {
  [ "$BB_HTTP" != 200 ] || die 4 "$1 is unusable (a page or row the helper cannot judge) — recoverable"
  bb_fail "$1"
}

# ---- coords ----------------------------------------------------------------------------------------

WS="" REPO="" UUID="" FULL_NAME="" BB_BASE=""

# origin_one <label> <url> — one origin URL on a Bitbucket Cloud form naming <ws>/<repo>, judged on
# the raw parse (team_bb_addr_key would read a retired ssh bitbucket.org as ssh.bitbucket.org).
origin_one() {
  local j fam host port p ok=""
  j="$(python3 -I "$ORIGIN_PY" parse "$2" 2>/dev/null)" || die 2 "$1 is not a readable git address"
  fam="$(jq -r '.family // ""' <<<"$j")"
  host="$(jq -r '.host // ""' <<<"$j" | tr '[:upper:]' '[:lower:]')"
  port="$(jq -r '.port // "" | tostring' <<<"$j")"
  p="$(jq -r '.path // ""' <<<"$j" | tr '[:upper:]' '[:lower:]')"
  p="${p#/}"; p="${p#\~/}"; p="${p%.git}"
  if [ "$p" = "$WS/$REPO" ]; then
    case "$fam/$host/${port:-default}" in
      https/bitbucket.org/443|https/bitbucket.org/default) ok=1 ;;
      ssh/ssh.bitbucket.org/22|ssh/ssh.bitbucket.org/default) ok=1 ;;
      ssh/bitbucket.org/*) die 2 "$1 is ssh on bitbucket.org — Bitbucket Cloud serves SSH only on ssh.bitbucket.org since 2026-12-10; use ssh://git@ssh.bitbucket.org/$WS/$REPO.git" ;;
    esac
  fi
  [ -n "$ok" ] || die 2 "$1 (${fam:-?} on ${host:-?}) is not bitbucket.org/$WS/$REPO — every fetch and push URL of origin must be https on bitbucket.org or ssh on ssh.bitbucket.org"
}

coords() {
  local res kind ohost rpath furl purls u k link rc=0
  res="$(python3 -I "$ORIGIN_PY" resolve --root "$ROOT" 2> "$TMP/err")" \
    || { host_err; die 2 "cannot resolve origin"; }
  kind="$(jq -r '.kind // "none"' <<<"$res")"
  ohost="$(jq -r '.host // ""' <<<"$res" | tr '[:upper:]' '[:lower:]')"
  if [ "$kind" != bitbucket ]; then
    [ "$kind/$ohost" != none/ssh.bitbucket.org ] \
      || die 2 "not a Bitbucket Cloud origin (kind none) — record git_host: bitbucket in .claude/project-profile.json for an ssh.bitbucket.org origin"
    die 2 "not a Bitbucket Cloud origin (kind $kind)"
  fi
  rpath="$(jq -r '.path // ""' <<<"$res")"
  [[ "$rpath" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] \
    || die 2 "origin's path is not <workspace>/<repo> — not a Bitbucket Cloud repository address"
  rpath="$(printf '%s' "$rpath" | tr '[:upper:]' '[:lower:]')"
  WS="${rpath%%/*}"; REPO="${rpath#*/}"

  furl="$(git -C "$ROOT" remote get-url origin 2>/dev/null)" || die 2 "origin is not readable"
  purls="$(git -C "$ROOT" remote get-url --push --all origin 2>/dev/null)" || rc=$?
  [ "$rc" = 0 ] && [ -n "$purls" ] || die 2 "origin has no readable push URL"
  origin_one origin "$furl"
  while IFS= read -r u; do [ -z "$u" ] || origin_one "origin push URL" "$u"; done <<<"$purls"

  cred_load
  bbreq GET "$API/repositories/$WS/$REPO" "$TMP/repo.json"
  jq -e 'type == "object" and (.uuid | type) == "string" and (.full_name | type) == "string"' \
    "$TMP/repo.json" >/dev/null 2>&1 || die 4 "the repository read of $WS/$REPO is not parseable — recoverable"
  UUID="$(jq -r '.uuid' "$TMP/repo.json")"
  FULL_NAME="$(jq -r '.full_name' "$TMP/repo.json")"
  [[ "$UUID" =~ ^\{[0-9a-fA-F-]{36}\}$ ]] || die 4 "the repository read of $WS/$REPO has no usable uuid — recoverable"
  [ "$(printf '%s' "$FULL_NAME" | tr '[:upper:]' '[:lower:]')" = "$WS/$REPO" ] \
    || die 2 "the API names the repository $FULL_NAME, not $WS/$REPO"
  # Each origin URL must be the API's clone link of its family (team_bb_clone_link_problem's rule).
  while IFS= read -r u; do
    [ -n "$u" ] || continue
    k="$(team_bb_addr_key "$u")"
    link="$(jq -r --arg f "${k%% *}" 'first(.links.clone[]? | select(.name == $f) | .href | strings) // ""' \
      "$TMP/repo.json" 2>/dev/null || true)"
    [ -n "$k" ] && [ -n "$link" ] && [ "$k" = "$(team_bb_addr_key "$link")" ] \
      || die 2 "origin ${k:-?} is not the ${k%% *} clone link of $WS/$REPO — origin names another repository"
  done <<EOF
$furl
$purls
EOF
  BB_BASE="$API/repositories/$WS/$(bbq "$UUID")"
}

# ---- reads -----------------------------------------------------------------------------------------

op_identity() {
  local u
  bbreq GET "$API/user" "$TMP/user.json"
  u="$(jq -r 'if (.display_name | type) == "string" then "\(.display_name) (\(.nickname // .account_id // "?"))" else "" end' \
    "$TMP/user.json" 2>/dev/null)"
  [ -n "$u" ] || die 4 "the user read is not parseable — recoverable"
  printf '%s\n' "$u"
}

# find_prs <source> <state> → $TMP/found.json: this repository's own PRs from <source> in <state>,
# filtered here (the host query is not trusted to filter).
find_prs() {
  bb_list "$TMP/list.json" "$PR_ROW" "$BB_BASE/pullrequests?state=$2&pagelen=50&q=$(bbq \
    "source.branch.name = $(bbs "$1")")" || list_fail "the PR lookup for $1"
  jq --arg u "$UUID" --arg b "$1" --arg s "$2" \
    '[.[] | select(.source.repository != null and .source.repository.uuid == $u
       and .destination.repository.uuid == $u and .source.branch.name == $b and .state == $s)
     | {id, title: (.title // ""), url: (.links.html.href // ""), draft: (.draft == true),
        target_branch: .destination.branch.name, hash: (.source.commit.hash // "")}]' \
    "$TMP/list.json" > "$TMP/found.json" 2>/dev/null || die 4 "the PR list for $1 is not parseable"
}

# select_one <source> <dest> <state> — find_prs, refusing another target (OPEN) or several matches.
select_one() {
  local other n
  find_prs "$1" "$3"
  if [ "$3" = OPEN ]; then
    other="$(jq -r --arg d "$2" '[.[] | select(.target_branch != $d) | "#\(.id) → \(.target_branch)"] | first // ""' "$TMP/found.json")"
    [ -z "$other" ] || die 3 "an open PR of this branch targets another branch ($other) — not $2"
  fi
  n="$(jq -r 'length' "$TMP/found.json")"
  [ "$n" -le 1 ] || die 3 "ambiguous: $(jq -r '[.[] | "#\(.id)"] | join(",")' "$TMP/found.json") $3 for $1"
}

op_find() {
  local src="" dest="" st=OPEN
  while [ $# -gt 0 ]; do
    [ $# -ge 2 ] || usage
    case "$1" in --source) src="$2" ;; --dest) dest="$2" ;; --state) st="$2" ;; *) usage ;; esac
    shift 2
  done
  [ -n "$src" ] || usage
  case "$st" in OPEN|MERGED) ;; *) usage ;; esac
  if [ -n "$dest" ]; then select_one "$src" "$dest" "$st"; else find_prs "$src" "$st"; fi
  jq -c '.' "$TMP/found.json"
}

pr_get() {  # pr_get <id> [out] → $TMP/pr.json (or <out>), addressed under our repository
  local n="$1" out="${2:-$TMP/pr.json}"
  bbreq GET "$BB_BASE/pullrequests/$n" "$out"
  jq -e --argjson n "$n" "$PR_ROW and .id == \$n" "$out" >/dev/null 2>&1 \
    || die 4 "the answer for PR #$n is not a pull request — recoverable"
  [ "$(jq -r '.destination.repository.uuid' "$out")" = "$UUID" ] \
    || die 3 "PR #$n targets $(jq -r '.destination.repository.full_name // "?"' "$out"), not $WS/$REPO"
}

# live_sha <branch> → origin's head of exactly refs/heads/<branch>, empty when absent; a transport
# failure exits 4 (inside `$(…)` the caller passes it on: `|| exit $?`).
live_sha() {
  local out
  out="$(git -C "$ROOT" ls-remote origin "refs/heads/$1" 2>"$TMP/err")" \
    || { host_err; die 4 "git ls-remote origin refs/heads/$1 failed — recoverable"; }
  printf '%s\n' "$out" | awk -v r="refs/heads/$1" '$2 == r { print $1; exit }'
}

# extends <short> <full> — <short> is a 7-40 hex hash and a prefix of <full> (the head-pin rule).
extends() { [[ "$1" =~ ^[0-9a-f]{7,40}$ ]] && [ "${2#"$1"}" != "$2" ]; }

# expand <hash> → the full commit id the commit endpoint gives for a 7-40 hex <hash>; else nothing.
# On a hit the commit document stays in $TMP/resp.
expand() {
  local h="$1" f
  [[ "$h" =~ ^[0-9a-f]{7,40}$ ]] || return 0
  bb_call GET "$BB_BASE/commit/$h"
  [ "$BB_HTTP" = 200 ] || return 0
  f="$(jq -r '.hash // "" | strings' "$TMP/resp" 2>/dev/null)"
  [[ "$f" =~ ^[0-9a-f]{40}$ ]] && extends "$h" "$f" || return 0
  printf '%s' "$f"
}

# read_statuses <full sha> → $TMP/statuses.json (every row), non-zero when the collection is unusable.
read_statuses() {
  bb_list "$TMP/statuses.json" "$STATUS_ROW" "$BB_BASE/commit/$1/statuses?pagelen=50"
}

STATE_JQ='
  $pr[0] as $p | $st[0] as $s
  | ($p.source.commit.hash // "" | tostring) as $h
  | (($p.participants | type) == "array"
     and all($p.participants[]; type == "object" and (.state == null or (.state | type) == "string"))) as $rv
  | def bname: if (.name | type) == "string" and .name != "" then .name else .key end;
  (if $p.state == "MERGED" then "merged"
   elif ($p.state == "DECLINED" or $p.state == "SUPERSEDED") then "closed"
   elif $p.state != "OPEN" then "refuse — unknown state"
   elif ($p.source.repository.uuid // "") != $uuid then "refuse — a fork'"'"'s PR — not merged from here"
   elif $p.draft == true then "draft"
   elif $p.queued == true then "refuse — PR is in the merge queue"
   elif ($h | test("^[0-9a-f]{7,40}$") | not) or $live == "" or ($live | startswith($h) | not) then
     "refuse — the PR head is not origin'"'"'s branch head (Bitbucket has not seen the push yet, or the branch moved) — re-run"
   elif ($rv | not) then "refuse — reviews not readable"
   elif any($p.participants[]; .state == "changes_requested") then
     "refuse — changes requested by \([$p.participants[] | select(.state == "changes_requested")
       | (.user.display_name // .user.nickname // "?")] | join(", "))"
   elif $stok != "1" then "refuse — builds not readable"
   elif any($s[]; .state == "FAILED" or .state == "STOPPED") then
     "refuse — build \([$s[] | select(.state == "FAILED" or .state == "STOPPED") | "\(bname) \(.state | ascii_downcase)"] | join(", "))"
   elif any($s[]; .state == "INPROGRESS") then
     "wait — build \([$s[] | select(.state == "INPROGRESS") | bname] | join(", ")) in progress"
   elif $p.state == "OPEN" then "mergeable"
   else "refuse — unknown state" end) as $dec
  | {id: $p.id, title: ($p.title // ""), state: $p.state, draft: ($p.draft == true),
     queued: ($p.queued == true), source_branch: $p.source.branch.name,
     target_branch: $p.destination.branch.name, source_uuid: ($p.source.repository.uuid // null),
     target_uuid: $p.destination.repository.uuid, hash: $h, live_head: $live,
     close_source_branch: ($p.close_source_branch == true), url: ($p.links.html.href // ""),
     decision: $dec, landed_sha: $landed}'

# read_state <id> → $TMP/state.json (and $TMP/pr.json): the PR, origin's live head, the head's builds.
read_state() {
  local id="$1" st h src live="" stok="" landed=""
  pr_get "$id"
  st="$(jq -r '.state' "$TMP/pr.json")"
  h="$(jq -r '.source.commit.hash // "" | tostring' "$TMP/pr.json")"
  src="$(jq -r '.source.branch.name' "$TMP/pr.json")"
  echo '[]' > "$TMP/statuses.json"
  if [ "$st" = OPEN ] && [ "$(jq -r '.source.repository.uuid // ""' "$TMP/pr.json")" = "$UUID" ]; then
    live="$(live_sha "$src")" || exit $?
    if extends "$h" "$live" \
       && [ "$(jq -r '(.draft == true) or (.queued == true)' "$TMP/pr.json")" = false ]; then
      if read_statuses "$live"; then stok=1; else stok=0; echo '[]' > "$TMP/statuses.json"; fi
    fi
  elif [ "$st" = MERGED ]; then
    landed="$(expand "$(jq -r '.merge_commit.hash // "" | tostring' "$TMP/pr.json")")"
  fi
  jq -n --slurpfile pr "$TMP/pr.json" --slurpfile st "$TMP/statuses.json" --arg uuid "$UUID" \
    --arg live "$live" --arg stok "$stok" --arg landed "$landed" "$STATE_JQ" > "$TMP/state.json" 2>/dev/null \
    || die 4 "the read of PR #$id is not parseable — recoverable"
}
sv() { jq -r "$1 | if . == null then \"\" else tostring end" "$TMP/state.json"; }

norm_id() { [[ "${1:-}" =~ ^[0-9]+$ ]] || die 2 "pull request id '${1:-}' must be a number"; }

op_state() { norm_id "${1:-}"; [ $# -eq 1 ] || usage; read_state "$1"; jq -c '.' "$TMP/state.json"; }

# check_owner <id> — fork, team and own-work guard before any write; leaves $TMP/pr.json.
OWN_SRC="" OWN_TGT="" OWN_SHA=""
check_owner() {
  local id="$1" src tgt h st t local_sha live full
  pr_get "$id"
  src="$(jq -r '.source.branch.name' "$TMP/pr.json")"
  tgt="$(jq -r '.destination.branch.name' "$TMP/pr.json")"
  h="$(jq -r '.source.commit.hash // "" | tostring' "$TMP/pr.json")"
  st="$(jq -r '.state' "$TMP/pr.json")"
  [ "$(jq -r '.source.repository.uuid // ""' "$TMP/pr.json")" = "$UUID" ] \
    || die 3 "PR #$id is from a fork (repository $(jq -r '.source.repository.full_name // "deleted"' "$TMP/pr.json")) — not merged from here"
  [ ! -f "$ROOT/.agents/team/session.json" ] \
    || die 3 "a team role never merges — the Supervisor merges team PRs (team-mode.md §9)"
  if [ -f "$ROOT/.agents/team/team.json" ] \
     && [ "$(jq -r '.branch // ""' "$ROOT/.agents/team/team.json" 2>/dev/null)" = "$src" ]; then
    die 3 "this checkout is a team clone of $src — team PRs merge through team-merge-check.sh → team-integrate.sh (Bitbucket team merges stay closed until #496)"
  fi
  if [ -d "$ROOT/.agents/team/anchors" ]; then
    t="$(find "$ROOT/.agents/team/anchors" -maxdepth 1 -name '*.json' -exec \
      jq -r --arg b "$src" 'select(.branch == $b) | .team' {} + 2>/dev/null | head -n 1)"
    [ -z "$t" ] || die 3 "PR of team $t — team PRs merge through team-merge-check.sh → team-integrate.sh (Bitbucket team merges stay closed until #496)"
  fi
  case "$st" in
    DECLINED|SUPERSEDED) die 3 "PR #$id is $st — declined or superseded, not merged" ;;
  esac
  if [ "$st" = MERGED ]; then
    full="$(expand "$h")"
    OWN_SHA="${full:--}"
  else
    # The exact ref: rev-parse would also accept a tag named refs/heads/<src>.
    local_sha="$(git -C "$ROOT" show-ref --verify --hash "refs/heads/$src" 2>/dev/null)" || local_sha=""
    live="$(live_sha "$src")" || exit $?
    if [ -z "$live" ] || [ "$local_sha" != "$live" ]; then
      if [ -n "$local_sha" ] && [ -n "$live" ] \
         && git -C "$ROOT" merge-base --is-ancestor "$live" "$local_sha" 2>/dev/null; then
        die 3 "local $src is ahead of origin's branch — run /push, then re-run"
      fi
      die 3 "$src is not this checkout's branch at the PR head ($h) — a team PR from another machine, or unpulled work; pull it or merge it where it was made"
    fi
    extends "$h" "$live" \
      || die 3 "the PR head ($h) is not origin's branch head — Bitbucket has not seen the push yet, or the branch moved — re-run"
    OWN_SHA="$live"
  fi
  OWN_SRC="$src"; OWN_TGT="$tgt"
}

op_check() { norm_id "${1:-}"; [ $# -eq 1 ] || usage; check_owner "$1"; printf 'ok %s %s %s\n' "$OWN_SRC" "$OWN_TGT" "$OWN_SHA"; }

# ---- writes ----------------------------------------------------------------------------------------

op_create() {
  local src="" dest="" title="" body="" draft=false pcode
  while [ $# -gt 0 ]; do
    case "$1" in
      --draft) draft=true; shift; continue ;;
      --source|--dest|--title|--body-file) [ $# -ge 2 ] || usage ;;
      *) usage ;;
    esac
    case "$1" in --source) src="$2" ;; --dest) dest="$2" ;; --title) title="$2" ;; --body-file) body="$2" ;; esac
    shift 2
  done
  [ -n "$src" ] && [ -n "$dest" ] && [ -n "$title" ] && [ -n "$body" ] || usage
  [ -r "$body" ] || die 2 "the body file $body is not readable"
  select_one "$src" "$dest" OPEN
  if [ "$(jq -r 'length' "$TMP/found.json")" = 1 ]; then
    jq -c '.[0] | {id, url, draft, outcome: "existing"}' "$TMP/found.json"
    return 0
  fi
  jq -n --rawfile d "$body" --arg t "$title" --arg s "$src" --arg b "$dest" --argjson dr "$draft" \
    '{title: $t, description: $d, source: {branch: {name: $s}}, destination: {branch: {name: $b}},
      close_source_branch: false, draft: $dr}' > "$TMP/post.json" || die 2 "the create body cannot be built"
  # An unknown outcome is not fatal: a create that succeeded and lost its answer must not lead to a
  # second PR. The truth is the second lookup.
  bb_call POST "$BB_BASE/pullrequests" "$TMP/post.json"
  pcode="$BB_HTTP"; cp "$TMP/resp" "$TMP/create.resp"; cp "$TMP/err" "$TMP/create.err" 2>/dev/null || true
  select_one "$src" "$dest" OPEN
  if [ "$(jq -r 'length' "$TMP/found.json")" = 1 ]; then
    # created only when this POST answered 2xx with the id the lookup found and a known draft state;
    # draft is printed only when the answer and the lookup's raw row (find_prs coerces a missing
    # field to false) agree on a boolean, else null (unknown — never published).
    local outcome=recovered fid pd ld
    fid="$(jq -r '.[0].id' "$TMP/found.json")"
    pd="$(jq -c 'if (.draft | type) == "boolean" then .draft else null end' "$TMP/create.resp" 2>/dev/null | head -n 1)"
    [ -n "$pd" ] || pd=null
    ld="$(jq -c --argjson id "$fid" '[.[] | select(.id == $id) | .draft][0] | if type == "boolean" then . else null end' "$TMP/list.json")"
    [ -n "$ld" ] || ld=null
    if [[ "$pcode" =~ ^2[0-9][0-9]$ ]] && [ "$pd" != null ] \
       && [ "$(jq -r '.id // empty' "$TMP/create.resp" 2>/dev/null | head -n 1)" = "$fid" ]; then
      outcome=created
    fi
    jq -c --arg o "$outcome" --argjson pd "$pd" --argjson ld "$ld" '.[0]
      | {id, url, draft: (if $pd != null and $ld != null and $pd == $ld then $ld else null end), outcome: $o}' "$TMP/found.json"
    return 0
  fi
  BB_HTTP="$pcode"; cp "$TMP/create.resp" "$TMP/resp"; cp "$TMP/create.err" "$TMP/err" 2>/dev/null || true
  [[ "$BB_HTTP" =~ ^(2[0-9][0-9]|000)$ ]] && die 4 "the pull request was not created (HTTP $BB_HTTP) — recoverable"
  bb_fail "creating the pull request"
}

A_SHA="" A_SRC="" A_TGT="" A_METHOD=""
write_args() {  # write_args <args…> after the id
  while [ $# -gt 0 ]; do
    [ $# -ge 2 ] || usage
    case "$1" in
      --sha) A_SHA="$2" ;; --source) A_SRC="$2" ;; --target) A_TGT="$2" ;; --method) A_METHOD="$2" ;;
      *) usage ;;
    esac
    shift 2
  done
  [[ "$A_SHA" =~ ^[0-9a-f]{40}$ ]] && [ -n "$A_SRC" ] && [ -n "$A_TGT" ] || usage
}

# same_coords — the ownership check and the last state read still name the checked head, branches
# and repository.
same_coords() {
  [ "$OWN_SHA" = "$A_SHA" ] && [ "$OWN_SRC" = "$A_SRC" ] && [ "$OWN_TGT" = "$A_TGT" ] \
    && [ "$(sv .source_branch)" = "$A_SRC" ] && [ "$(sv .target_branch)" = "$A_TGT" ] \
    && [ "$(sv .source_uuid)" = "$UUID" ] && [ "$(sv .target_uuid)" = "$UUID" ] \
    && extends "$(sv .hash)" "$A_SHA" \
    || die 3 "the PR moved after the ownership check — re-run"
}

# The fields an update of one flag must leave alone.
VIEW='{title, description, state, reviewers: [(.reviewers // [])[] | (.uuid // .account_id // .display_name)],
  src: .source.branch.name, dst: .destination.branch.name, su: .source.repository.uuid,
  du: .destination.repository.uuid, hash: .source.commit.hash}'
unchanged() {  # unchanged <before> <after>
  jq -e -n --slurpfile a "$1" --slurpfile b "$2" "(\$a[0] | $VIEW) == (\$b[0] | $VIEW)" >/dev/null 2>&1
}

op_ready() {
  local id="${1:-}"
  norm_id "$id"; shift
  write_args "$@"
  check_owner "$id"
  read_state "$id"
  same_coords
  [ "$(sv .decision)" = draft ] || die 3 "PR #$id: $(sv .decision)"
  cp "$TMP/pr.json" "$TMP/pre.json"
  printf '{"draft":false}\n' > "$TMP/put.json"
  bbreq PUT "$BB_BASE/pullrequests/$id" "$TMP/upd.json" "$TMP/put.json"
  pr_get "$id" "$TMP/post.json"
  [ "$(jq -r '.draft == false' "$TMP/post.json")" = true ] && unchanged "$TMP/pre.json" "$TMP/post.json" \
    || die 3 "PR #$id is still a draft, or another field changed, after the update — check it on the host, then re-run"
  printf 'published #%s\n' "$id"
}

# wait_merged <id> — up to 5 PR reads 2 s apart until MERGED; leaves the last read in $TMP/pr.json.
wait_merged() {
  local i
  for i in 1 2 3 4 5; do
    pr_get "$1"
    [ "$(jq -r '.state' "$TMP/pr.json")" != MERGED ] || return 0
    [ "$i" = 5 ] || sleep 2
  done
  return 1
}

op_merge() {
  local id="${1:-}" strat live msg hint h t mh full
  norm_id "$id"; shift
  write_args "$@"
  case "$A_METHOD" in
    merge) strat=merge_commit ;; squash) strat=squash ;; rebase) strat=fast_forward ;; *) usage ;;
  esac
  check_owner "$id"
  read_state "$id"
  same_coords
  [ "$(sv .decision)" = mergeable ] || die 3 "PR #$id: $(sv .decision)"
  if [ "$(sv .close_source_branch)" = true ]; then
    cp "$TMP/pr.json" "$TMP/pre.json"
    printf '{"close_source_branch":false}\n' > "$TMP/put.json"
    bbreq PUT "$BB_BASE/pullrequests/$id" "$TMP/upd.json" "$TMP/put.json"
    read_state "$id"
    same_coords
    unchanged "$TMP/pre.json" "$TMP/pr.json" \
      || die 3 "PR #$id changed while clearing its close-source-branch flag — re-run"
    [ "$(sv .close_source_branch)" = false ] \
      || die 3 "PR #$id still closes its source branch on merge — clear \"Close source branch\" on the PR, then re-run"
    [ "$(sv .decision)" = mergeable ] || die 3 "PR #$id: $(sv .decision)"
  fi
  # The pin: one more PR read and origin read after every status page, the last reads before the call.
  pr_get "$id" "$TMP/pin.json"
  live="$(live_sha "$A_SRC")" || exit $?
  jq -e --arg u "$UUID" --arg s "$A_SRC" --arg t "$A_TGT" --arg sha "$A_SHA" \
    '.state == "OPEN" and .draft != true and .queued != true and .close_source_branch != true
     and .source.repository.uuid == $u and .destination.repository.uuid == $u
     and .source.branch.name == $s and .destination.branch.name == $t
     and (.source.commit.hash | type) == "string" and (.source.commit.hash | test("^[0-9a-f]{7,40}$"))
     and (.source.commit.hash as $h | $sha | startswith($h))
     and (.participants | type) == "array"
     and ([.participants[] | select(type == "object" and .state == "changes_requested")] | length) == 0' \
    "$TMP/pin.json" >/dev/null 2>&1 && [ "$live" = "$A_SHA" ] \
    || die 3 "the PR moved after the ownership check — re-run"

  jq -n --arg s "$strat" '{type: "pullrequest_merge_parameters", merge_strategy: $s, close_source_branch: false}' \
    > "$TMP/merge.json"
  bb_call POST "$BB_BASE/pullrequests/$id/merge" "$TMP/merge.json"
  case "$BB_HTTP" in
    200|202|555|000) ;;
    400)
      msg="$(host_msg)"; hint=""
      [ "$A_METHOD" != rebase ] || hint=" — merge \`$A_TGT\` into the branch, push, re-run"
      die 3 "Bitbucket refused the merge of PR #$id (400): ${msg:-no message}$hint — nothing retried" ;;
    409)
      msg="$(host_msg)"
      die 3 "Bitbucket refused the merge of PR #$id (409): ${msg:-no message} — a branch moved while merging — re-run" ;;
    *) bb_fail "the merge of PR #$id" ;;
  esac
  wait_merged "$id" \
    || die 3 "the merge did not complete here (queued or still running on the host) — nothing cleaned up; when PR #$id reads MERGED, re-run /pr-merge $id for the tracker step and the cleanup (branches are deleted only at the PR's recorded head)"

  # The after-read: the merged PR still names the checked head and target, and so does what landed.
  h="$(jq -r '.source.commit.hash // "" | tostring' "$TMP/pr.json")"
  t="$(jq -r '.destination.branch.name' "$TMP/pr.json")"
  extends "$h" "$A_SHA" \
    || die 3 "merged, but not the checked head ($h) — inspect PR #$id on the host; no tracker step, no cleanup"
  [ "$t" = "$A_TGT" ] \
    || die 3 "merged into $t, not $A_TGT — inspect PR #$id on the host; no tracker step, no cleanup"
  mh="$(jq -r '.merge_commit.hash // "" | tostring' "$TMP/pr.json")"
  full="$(expand "$mh")"
  case "$A_METHOD" in
    merge)
      # $TMP/resp still holds the commit document expand read.
      [ -n "$full" ] && jq -e --arg s "$A_SHA" 'any(.parents[]?; .hash == $s)' "$TMP/resp" >/dev/null 2>&1 \
        || die 3 "merged, but not the checked head (landed ${mh:-?} has no parent $A_SHA) — inspect PR #$id on the host; no tracker step, no cleanup" ;;
    rebase)
      [ "$full" = "$A_SHA" ] || die 3 "merged, but not the checked head (landed ${mh:-?}) — inspect PR #$id on the host; no tracker step, no cleanup" ;;
  esac
  jq -nc --arg l "$full" --arg t "$A_TGT" '{landed_sha: $l, target_branch: $t}'
}

# ---- cleanup ---------------------------------------------------------------------------------------

op_cleanup_check() {
  local id="${1:-}" head="" src h out rc keep prot b open pfn puuid pws foreign live
  norm_id "$id"; shift
  while [ $# -gt 0 ]; do
    [ $# -ge 2 ] || usage
    case "$1" in --head-sha) head="$2" ;; *) usage ;; esac
    shift 2
  done
  [ -n "$head" ] || usage
  pr_get "$id"
  [ "$(jq -r '.state' "$TMP/pr.json")" = MERGED ] || die 3 "PR #$id is not merged — nothing is deleted"
  src="$(jq -r '.source.branch.name' "$TMP/pr.json")"
  h="$(jq -r '.source.commit.hash // "" | tostring' "$TMP/pr.json")"

  # Only the merged PR's own recorded head authorizes a delete — never a live tip passed in for it.
  if [ "$(jq -r '.source.repository.uuid // ""' "$TMP/pr.json")" != "$UUID" ] \
     || ! [[ "$head" =~ ^[0-9a-f]{40}$ ]] || ! extends "$h" "$head"; then
    echo "keep-both — source commit of the merged PR not resolvable"; return 0
  fi

  out="$(cd "$ROOT" && bash .claude/lib/branch-model.sh fields 2>/dev/null)"; rc=$?
  if [ "$rc" -ne 0 ] && [ "$rc" -ne 3 ]; then echo "keep-both — Branch model unreadable"; return 0; fi
  keep="$(printf '%s\n' "$out" | sed -n -e 's/^trunk=//p' -e 's/^integration=//p' -e 's/^maintenance=//p')"
  prot="$(printf '%s\n' "$out" | sed -n 's/^protected=//p')"
  [ -n "$prot" ] || prot="main master trunk develop"
  for b in $keep $prot; do
    [ "$b" != "$src" ] || { echo "keep-both — long-lived"; return 0; }
  done

  # Any open PR of this repository's branch (not `find`, which selects PRs to act on).
  bb_list "$TMP/open.json" "$PR_ROW" "$BB_BASE/pullrequests?state=OPEN&pagelen=50&q=$(bbq \
    "source.branch.name = $(bbs "$src")")" || { echo "keep-both — open-PR lookup failed"; return 0; }
  open="$(jq -r --arg u "$UUID" --arg b "$src" '[.[] | select(.state == "OPEN" and .source.repository != null
    and .source.repository.uuid == $u and .source.branch.name == $b) | "#\(.id)"] | join(",")' \
    "$TMP/open.json" 2>/dev/null)" || { echo "keep-both — open-PR lookup failed"; return 0; }
  [ -z "$open" ] || { echo "keep-both — source of open PR $open"; return 0; }
  # An open PR into this branch (a stacked PR, from here or from a fork) needs it as its target.
  bb_list "$TMP/topen.json" "$PR_ROW" "$BB_BASE/pullrequests?state=OPEN&pagelen=50&q=$(bbq \
    "destination.branch.name = $(bbs "$src")")" || { echo "keep-both — open-PR lookup failed"; return 0; }
  open="$(jq -r --arg u "$UUID" --arg b "$src" '[.[] | select(.state == "OPEN"
    and .destination.repository.uuid == $u and .destination.branch.name == $b) | "#\(.id)"] | join(",")' \
    "$TMP/topen.json" 2>/dev/null)" || { echo "keep-both — open-PR lookup failed"; return 0; }
  [ -z "$open" ] || { echo "keep-both — target of open PR $open"; return 0; }

  # A fork's branch may still feed an open PR into its parent. Accepted limit (team-pr-bitbucket.sh
  # by-branch): a detached former parent is not seen.
  if jq -e '.parent != null' "$TMP/repo.json" >/dev/null 2>&1; then
    pfn="$(jq -r '.parent.full_name // "" | strings' "$TMP/repo.json")"
    puuid="$(jq -r '.parent.uuid // "" | strings' "$TMP/repo.json")"
    pws="${pfn%%/*}"
    [[ "$pws" =~ ^[A-Za-z0-9_.-]+$ ]] && [[ "$puuid" =~ ^\{[0-9a-fA-F-]{36}\}$ ]] \
      || { echo "keep-both — open-PR lookup failed"; return 0; }
    bb_list "$TMP/popen.json" "$PR_ROW" "$API/repositories/$pws/$(bbq "$puuid")/pullrequests?state=OPEN&pagelen=50&q=$(bbq \
      "source.repository.uuid = $(bbs "$UUID") AND source.branch.name = $(bbs "$src")")" \
      || { echo "keep-both — open-PR lookup failed"; return 0; }
    foreign="$(jq -r --arg u "$UUID" --arg b "$src" --arg p "$pfn" '[.[] | select(.state == "OPEN"
      and .source.repository != null and .source.repository.uuid == $u and .source.branch.name == $b)
      | "\($p)#\(.id)"] | join(",")' "$TMP/popen.json" 2>/dev/null)" \
      || { echo "keep-both — open-PR lookup failed"; return 0; }
    [ -z "$foreign" ] || { echo "keep-both — source of open PR $foreign"; return 0; }
  fi

  live="$(live_sha "$src" 2>/dev/null)" || { echo "keep-remote — origin unreadable"; return 0; }
  [ -n "$live" ] || { echo "nothing-remote"; return 0; }
  [ "$live" = "$head" ] || { echo "keep-remote — moved after the merge"; return 0; }
  echo "delete-remote $src"
}

# ---- dispatch --------------------------------------------------------------------------------------

op="${1:-}"
[ $# -eq 0 ] || shift
case "$op" in
  coords|identity|find|create|state|check|ready|merge|cleanup-check) ;;
  *) usage ;;
esac
WANT_UUID=""
ARGS=()
while [ $# -gt 0 ]; do
  if [ "$1" = --repo-uuid ]; then [ $# -ge 2 ] || usage; WANT_UUID="$2"; shift 2; continue; fi
  ARGS+=("$1"); shift
done
case "$op" in
  coords|identity) [ ${#ARGS[@]} -eq 0 ] || usage ;;
  *) [ -n "$WANT_UUID" ] || die 2 "$op needs --repo-uuid <uuid> (the uuid coords printed)" ;;
esac
coords
[ -z "$WANT_UUID" ] || [ "$WANT_UUID" = "$UUID" ] \
  || die 3 "origin now names another repository ($FULL_NAME, $UUID) — re-run"
set -- ${ARGS[@]+"${ARGS[@]}"}
case "$op" in
  coords) jq -nc --arg w "$WS" --arg r "$REPO" --arg u "$UUID" --arg f "$FULL_NAME" \
            '{workspace: $w, repo: $r, uuid: $u, full_name: $f}' ;;
  identity) op_identity ;;
  find) op_find "$@" ;;
  create) op_create "$@" ;;
  state) op_state "$@" ;;
  check) op_check "$@" ;;
  ready) op_ready "$@" ;;
  merge) op_merge "$@" ;;
  cleanup-check) op_cleanup_check "$@" ;;
esac
