#!/usr/bin/env bash
# team-pr-adapter: gitlab
# The PR adapter for `pr_provider=gitlab`, reached through team-pr.sh (the dispatcher). It speaks
# GitLab's REST v4 through `glab api --hostname <web.host>` against `projects/<url-encoded project>/…`
# — never `glab mr …`, which guesses the host from the remote and arms auto-merge by default.
#
# Usage: bash .claude/lib/team-pr.sh <op> …
#   coords                                   → the full project path (after the binding below)
#   state <pr> [--identity <source> <target>] → lifecycle JSON (also for closed/merged MRs); with
#                                              --identity the fork, active and refs checks of
#                                              `identity`, on the same response
#   identity <pr> <source branch> <target branch>
#   facts · url · preflight                  → provider facts · <web>/<project> · nothing (GitLab's
#                                              start checks are the profile layer's)
#   readiness <pr>                           → {merge, target_sha, merge_sha, source_sha, parents_ok,
#                                              reason, merge_base_sha}; GitLab has no merge ref, so a
#                                              mergeable MR is `merge: "local"` with both live tips
#   create --draft|--ready --head <b> --base <b> --title <t> --body-file <f>   → pr=<iid>
#   publish <pr> · body-get <pr> · body-set <pr> <file>
#   prs <KEY>                 → [{number,title,state,merged_at,updated_at,merge_commit,head_ref,base_ref,url,relation}]
#   files <pr>                → {pr, files, truncated}
#   merged --base <branch> --since <ISO date> → [{number,merge_commit,head_ref,base_ref,closes,merged_at,title}]
#   by-branch <b>                            → `none` or this project's MR iids of source <b>, any
#                                              state (exit 4 when an open request of <b> targets
#                                              another project, or on a failed lookup); GitLab
#                                              filters the instance-wide open list by the
#                                              token's read access, so an open request into a
#                                              project the token cannot read is invisible here
#   <pr> is the MR's per-project iid.
#
# Three roots: the GitLab block (`teams.gitlab`, else the top-level `gitlab`) comes from the profile
# root ($TEAM_PR_PROFILE_ROOT, else the working repository); the only helper executed is
# git_origin.py beside this file; origin and refs are the working directory's. Before any MR request
# `bind` checks glab's endpoint for the block's host, origin's fetch and push URLs, and the project
# read's id and clone URL against the block.
#
# This file never merges and never forces: no `glab mr` verb, no request to a merge endpoint, no
# auto-merge field, no forcing flag, no pushing. The smoke suite greps for those.
#
# Exit codes: 0 ok · 2 usage/profile/provider/binding · 3 refusal (identity, fork, conflict,
#   ambiguous, published, quick action) · 4 recoverable (network, unusable answer, host computing).
# Bash 3.2 compatible (macOS /bin/bash).
set -euo pipefail

. "$(dirname "${BASH_SOURCE[0]}")/team-profile.sh"
root="${TEAM_PR_PROFILE_ROOT:-$(git rev-parse --show-toplevel)}"
lib="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

die() { echo "error: $2" >&2; exit "$1"; }

team_profile_load "$root"
[ "$TEAM_PR_PROVIDER" = gitlab ] || die 2 "team-pr-gitlab.sh is for pr_provider=gitlab"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Every outside call goes through here, so the stub-vs-real surface is one line.
glc() { glab "$@"; }

# glab's stderr can carry a URL with credentials: indent it and strip URL user info.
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

# ---- the GitLab block of the profile root -------------------------------------------------------

pf="$root/.claude/project-profile.json"
bf() { jq -r "(.teams.gitlab // .gitlab // {}) | $1" "$pf" 2>/dev/null || true; }
need() { die 2 "teams.gitlab.$1 is required for pr_provider=gitlab — run /setup:teams"; }

[ "$(bf '.web.scheme // ""')" = https ] || need web.scheme
GL_HOST="$(bf '.web.host | if type == "string" then . else "" end')"
[[ "$GL_HOST" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] || need web.host
GL_HOST="$(printf '%s' "$GL_HOST" | tr '[:upper:]' '[:lower:]')"
v="$(bf '.web.port | if . == null then "" elif type == "number" then tostring else "x" end')"
if [ -z "$v" ]; then GL_PORT=443
elif [[ "$v" =~ ^[1-9][0-9]{0,4}$ ]] && [ "$v" -le 65535 ]; then GL_PORT="$v"
else need web.port
fi
if [ "$GL_PORT" = 443 ]; then GL_WEB="https://$GL_HOST"; else GL_WEB="https://$GL_HOST:$GL_PORT"; fi
GL_PROJ="$(bf '.project | if type == "string" then . else "" end')"
[[ "$GL_PROJ" =~ ^[A-Za-z0-9_.][A-Za-z0-9_.-]*(/[A-Za-z0-9_.][A-Za-z0-9_.-]*)+$ ]] \
  && [[ "$GL_PROJ" != *.git ]] || need project
GL_PID="$(bf '.project_id | if type == "number" or type == "string" then tostring else "" end')"
[[ "$GL_PID" =~ ^[1-9][0-9]*$ ]] || need project_id
GL_MM="$(bf '.merge_mode | if . == null then "" else tostring end')"
case "$GL_MM" in
  push|host-ff) ;;
  *) die 2 "teams.gitlab.merge_mode=${GL_MM:-<missing>} must be push|host-ff" ;;
esac
GL_PE="$(jq -rn --arg p "$GL_PROJ" '$p | @uri')"
LOGIN_FIX="glab auth login --hostname $GL_HOST --api-host $GL_HOST:$GL_PORT --api-protocol https"

case "$op" in
  facts)
    jq -nc --arg m "$GL_MM" '{provider: "gitlab", merge_mode: $m,
      deny: ["Bash(glab mr merge*)", "Bash(glab mr accept*)", "Bash(glab mr update*)"],
      label: "GitLab project"}'
    exit 0 ;;
  url) printf '%s/%s\n' "$GL_WEB" "$GL_PROJ"; exit 0 ;;
  # GitLab's start checks (glab, its endpoint, login, internal CA) are team_profile_preflight's.
  preflight) exit 0 ;;
esac

# ---- arguments, all checked before `bind` (a project read) ---------------------------------------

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
  coords)    [ $# -eq 0 ] || die 2 "coords takes no arguments" ;;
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
      die 2 "prs on gitlab needs a tracker key ([A-Z]+-[0-9]+) — the GitLab tracker is Jira"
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

# ---- bind: glab's endpoint, origin, the project — before any MR request --------------------------

is_true() { case "$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')" in true|1|yes|on) return 0 ;; *) return 1 ;; esac; }

# addr_key <url> → "family host port path" (path without a leading `/`, `~/` or `.git`), empty when
# unreadable. Only git_origin.py beside this file runs — never the working repository's copy.
addr_key() {
  python3 -I "$lib/git_origin.py" parse "$1" 2>/dev/null \
    | jq -r '[.family, (.host // "" | ascii_downcase), (.port | tostring),
              (.path // "" | sub("^/"; "") | sub("^~/"; "") | sub("\\.git$"; ""))] | join(" ")' \
      2>/dev/null || true
}
addr_display() {
  python3 -I "$lib/git_origin.py" parse "$1" 2>/dev/null | jq -r '.display // "?"' 2>/dev/null || echo "?"
}

bind() {
  local ah ap sf tls ahost aport u k fam h port p urls purl
  ah="$(glc config get api_host --host "$GL_HOST" 2>/dev/null)" \
    || die 2 "cannot read glab's configuration for $GL_HOST — run: $LOGIN_FIX"
  ap="$(glc config get api_protocol --host "$GL_HOST" 2>/dev/null)" \
    || die 2 "cannot read glab's configuration for $GL_HOST — run: $LOGIN_FIX"
  sf="$(glc config get subfolder --host "$GL_HOST" 2>/dev/null)" \
    || die 2 "cannot read glab's configuration for $GL_HOST — run: $LOGIN_FIX"
  tls="$(glc config get skip_tls_verify --host "$GL_HOST" 2>/dev/null)" \
    || die 2 "cannot read glab's configuration for $GL_HOST — run: $LOGIN_FIX"
  [ -z "${GITLAB_SUBFOLDER:-}" ] || die 2 "GITLAB_SUBFOLDER is set — $GL_WEB is a root address; unset it"
  [ -z "$sf" ] || die 2 "glab has a subfolder for $GL_HOST — $GL_WEB is a root address; run: $LOGIN_FIX"
  if is_true "$tls" || is_true "${GLAB_SKIP_TLS_VERIFY:-}" || is_true "${SKIP_TLS_VERIFY:-}"; then
    die 2 "glab skips TLS verification for $GL_HOST — the token would go to an unverified server; turn it off (glab config set skip_tls_verify false --host $GL_HOST)"
  fi
  ah="$(printf '%s' "$ah" | tr '[:upper:]' '[:lower:]')"
  ap="$(printf '%s' "$ap" | tr '[:upper:]' '[:lower:]')"
  [[ "$ap" =~ ^[a-z]*$ ]] || ap="another protocol"
  if [ -z "$ah" ]; then
    ahost="$GL_HOST"; aport=443
  else
    # Never echoed when malformed: such a value can carry user info.
    [[ "$ah" =~ ^[a-z0-9.-]+(:[0-9]+)?$ ]] \
      || die 2 "glab's api_host for $GL_HOST is not a host[:port] — run: $LOGIN_FIX"
    ahost="${ah%%:*}"
    case "$ah" in *:*) aport="${ah##*:}" ;; *) aport=443 ;; esac
  fi
  if [ "$ahost" != "$GL_HOST" ] || [ "$aport" != "$GL_PORT" ] || { [ -n "$ap" ] && [ "$ap" != https ]; }; then
    die 2 "glab is configured for ${ah:-$GL_HOST} over ${ap:-https}, not $GL_WEB — run: $LOGIN_FIX"
  fi

  # origin: the fetch URL and every push URL name the block's host and project. The SSH port is
  # not the web port, so it is bound below against the project's own clone URL.
  u="$(git remote get-url origin 2>/dev/null)" || die 2 "origin has no URL — not teams.gitlab $GL_HOST/$GL_PROJ"
  p="$(git remote get-url --push --all origin 2>/dev/null)" \
    || die 2 "cannot read origin's push URLs — not provably teams.gitlab $GL_HOST/$GL_PROJ"
  [ -n "$p" ] || die 2 "origin has no push URL — not provably teams.gitlab $GL_HOST/$GL_PROJ"
  urls="$u"$'\n'"$p"
  while IFS= read -r u; do
    [ -n "$u" ] || continue
    k="$(addr_key "$u")"
    read -r fam h port p <<<"$k" || true
    case "$fam" in
      ssh) ;;
      https) [ "$port" = "$GL_PORT" ] || fam="" ;;
      *) fam="" ;;
    esac
    [ -n "$fam" ] && [ "$h" = "$GL_HOST" ] && [ "$p" = "$GL_PROJ" ] \
      || die 2 "origin $(addr_display "$u") is not teams.gitlab $GL_HOST/$GL_PROJ"
  done <<<"$urls"

  # The project: the recorded id, and a clone URL — the SSH port included — that is origin's.
  glc api --hostname "$GL_HOST" "projects/$GL_PE" > "$TMP/project.json" 2>"$TMP/err" \
    || host_fail "the project read of $GL_PROJ on $GL_WEB failed — recoverable"
  p="$(jq -r 'if type == "object" and (.id | type) == "number" then (.id | tostring) else "" end' \
    "$TMP/project.json" 2>/dev/null || true)"
  [ -n "$p" ] || die 4 "the project read of $GL_PROJ is not parseable — recoverable"
  [ "$p" = "$GL_PID" ] \
    || die 2 "project $GL_PROJ on $GL_WEB has id $p, not teams.gitlab.project_id $GL_PID — run /setup:teams"
  while IFS= read -r u; do
    [ -n "$u" ] || continue
    k="$(addr_key "$u")"
    case "$k" in
      ssh\ *) purl="$(jq -r '.ssh_url_to_repo // "" | tostring' "$TMP/project.json")" ;;
      *) purl="$(jq -r '.http_url_to_repo // "" | tostring' "$TMP/project.json")" ;;
    esac
    [ -n "$k" ] && [ -n "$purl" ] && [ "$k" = "$(addr_key "$purl")" ] \
      || die 2 "origin $(addr_display "$u") is not the API project $GL_PROJ on $GL_WEB — two instances on one host?"
  done <<<"$urls"
}

# ---- reads ----------------------------------------------------------------------------------------

api() { glc api --hostname "$GL_HOST" "$@"; }

# What every MR row and document must be before anything is judged on it. A deleted source fork
# leaves its MRs with `source_project_id: null` — never our project, so never ours to act on.
MR_ROW='(type == "object" and (.iid | type) == "number" and (.state | type) == "string"
  and ((.source_project_id | type) == "number" or .source_project_id == null)
  and (.target_project_id | type) == "number"
  and (.source_branch | type) == "string" and (.target_branch | type) == "string")'
DIFF_ROW='(type == "object" and (.new_path | type) == "string")'

mr_get() {  # mr_get <iid> [out] → $TMP/mr.json (or <out>)
  local n="$1" out="${2:-$TMP/mr.json}" t
  api "projects/$GL_PE/merge_requests/$n" > "$out" 2>"$TMP/err" \
    || host_fail "glab api merge request !$n failed — recoverable"
  jq -se --argjson n "$n" "length == 1 and (.[0] | $MR_ROW and .iid == \$n)" "$out" >/dev/null 2>&1 \
    || die 4 "the answer for !$n is not a merge request — recoverable"
  # Addressed under our project, so it targets our project; anything else is a path reassigned
  # since `bind`, refused rather than acted on.
  t="$(jq -r '.target_project_id' "$out")"
  [ "$t" = "$GL_PID" ] || die 3 "PR #$n targets project $t, not $GL_PROJ ($GL_PID)"
}

# list_get <out> <row predicate> <path> [-f k=v]… — every page, paginated here: `glab --paginate`
# follows the response's Link header, which may name another host. <path> under the project, or
# `/<path>` instance-wide. An unusable page or row is a failed read, never filtered away.
list_get() {
  local out="$1" row="$2" p="$3" dir n=1 c files=()
  shift 3
  case "$p" in /*) p="${p#/}" ;; *) p="projects/$GL_PE/$p" ;; esac
  dir="$(mktemp -d "$TMP/list.XXXXXX")"
  while :; do
    [ "$n" -le 50 ] || die 4 "list too long — refusing a partial list"
    api -X GET "$p" "$@" -f per_page=100 -f "page=$n" > "$dir/$n.json" 2>"$TMP/err" \
      || host_fail "the list $p failed — recoverable"
    jq -se "length == 1 and (.[0] | type) == \"array\" and all(.[0][]; $row)" "$dir/$n.json" \
      >/dev/null 2>&1 || die 4 "the list $p is not usable — recoverable"
    files+=("$dir/$n.json")
    c="$(jq 'length' "$dir/$n.json")"
    [ "$c" -ge 100 ] || break
    n=$((n + 1))
  done
  jq -s 'add' "${files[@]}" > "$out" || die 4 "the list $p is not parseable — recoverable"
}

state_json() {  # state_json <iid> → $TMP/state.json from $TMP/mr.json
  mr_get "$1"
  jq -c --argjson pid "$GL_PID" --arg proj "$GL_PROJ" '{id: .iid,
      status: (if .state == "opened" then "active" elif .state == "merged" then "completed"
               elif .state == "closed" then "abandoned" else "unknown" end),
      draft: .draft,
      repo: (if .source_project_id == $pid and .target_project_id == $pid then $proj
             else "project \(.source_project_id)" end),
      source_ref: ("refs/heads/" + (.source_branch // "")),
      target_ref: ("refs/heads/" + (.target_branch // "")),
      source_sha: (.sha // "")}' "$TMP/mr.json" > "$TMP/state.json" \
    || die 4 "the state of PR #$1 is not parseable"
}

# The fork check comes FIRST and on its own exit text: a fork's MR with the right branch names would
# otherwise read as a plain ref mismatch and get retried.
refuse_fork_or_inactive() {  # refuse_fork_or_inactive <iid>
  local s
  s="$(jq -r '.source_project_id' "$TMP/mr.json")"
  [ "$s" = "$GL_PID" ] || die 3 "PR #$1 is from a fork (project $s)"
  [ "$(jq -r '.status' "$TMP/state.json")" = active ] || die 3 "PR #$1 identity mismatch"
}

check_identity() {  # check_identity <iid> <source branch> <target branch>
  refuse_fork_or_inactive "$1"
  jq -e --arg s "refs/heads/$2" --arg t "refs/heads/$3" \
    '.source_ref == $s and .target_ref == $t' "$TMP/state.json" >/dev/null \
    || die 3 "PR #$1 identity mismatch"
}

# ---- readiness ------------------------------------------------------------------------------------

ls_remote() {  # ls_remote <ref> → the sha, empty when the ref is absent
  local out
  out="$(git ls-remote origin "$1" 2>"$TMP/err")" \
    || host_fail "git ls-remote origin '$1' failed — recoverable"
  printf '%s' "$out" | awk 'NR == 1 { print $1 }'
}

emit_readiness() {  # emit_readiness <merge> <target_sha> <merge_sha> <source_sha> <parents_ok> <reason> [<p1>]
  jq -nc --arg m "$1" --arg t "$2" --arg g "$3" --arg s "$4" --argjson p "$5" --arg r "$6" \
    --arg b "${7:-}" \
    '{merge: $m, target_sha: $t, merge_sha: $g, source_sha: $s, parents_ok: $p, reason: $r,
      merge_base_sha: $b}'
}

# No merge ref on GitLab: a mergeable MR whose sha is the live source head yields `merge: "local"`
# with both tips, and the caller builds the merge itself. Approvals and pipelines are not judged.
op_readiness() {  # op_readiness <iid>
  local n="$1" sb tb dms ms hc sha tgt src
  state_json "$n"
  refuse_fork_or_inactive "$n"
  sb="$(jq -r '.source_branch' "$TMP/mr.json")"; tb="$(jq -r '.target_branch' "$TMP/mr.json")"
  dms="$(jq -r '.detailed_merge_status // "" | tostring' "$TMP/mr.json")"
  ms="$(jq -r '.merge_status // "" | tostring' "$TMP/mr.json")"
  hc="$(jq -r '.has_conflicts == true' "$TMP/mr.json")"
  sha="$(jq -r '.sha // "" | tostring' "$TMP/mr.json")"
  tgt="$(ls_remote "refs/heads/$tb")"
  src="$(ls_remote "refs/heads/$sb")"
  if [ "$dms" = conflict ] || [ "$hc" = true ]; then
    emit_readiness conflict "$tgt" "" "$sha" false conflict; exit 3
  fi
  if [ -n "$dms" ]; then
    case "$dms" in checking|unchecked|preparing|approvals_syncing)
      emit_readiness pending "$tgt" "" "$sha" false recomputing; exit 4 ;;
    esac
  else
    case "$ms" in checking|unchecked|cannot_be_merged_recheck)
      emit_readiness pending "$tgt" "" "$sha" false recomputing; exit 4 ;;
    esac
  fi
  [ -n "$tgt" ] || { emit_readiness pending "" "" "$sha" false no-target; exit 4; }
  # Two empty values never compare equal.
  if [ -z "$src" ] || [ -z "$sha" ]; then emit_readiness pending "$tgt" "" "$sha" false no-source; exit 4; fi
  [ "$sha" = "$src" ] || { emit_readiness pending "$tgt" "" "$sha" false source-moved; exit 4; }
  emit_readiness local "$tgt" "" "$src" false no-merge-ref
}

# ---- create / publish / body ----------------------------------------------------------------------

# One private copy of the caller's body: the quick-action scan and the request read the same bytes.
# GitLab runs a line starting `/<word>` as a quick action when a description is saved — `/merge`,
# `/target_branch`, `/draft` — after dropping carriage returns, the command name case-insensitive.
body_copy() {  # body_copy <file> → $TMP/body
  local rc=0 line
  cp "$1" "$TMP/body" 2>/dev/null || die 2 "body file '$1' cannot be read"
  tr -d '\r' < "$TMP/body" > "$TMP/body.scan" || die 2 "body file '$1' cannot be scanned"
  line="$(grep -m1 -iE '^/[a-z_]+' "$TMP/body.scan")" || rc=$?
  case "$rc" in
    0) line="${line%% *}"
       die 3 "the body holds a GitLab quick action (${line:0:40}) — GitLab would run it on save; reword the line" ;;
    1) ;;
    *) die 2 "body file '$1' cannot be scanned" ;;
  esac
}

# A list by branch names also returns a fork's MR of the same branch name; publishing or returning
# that one would act on somebody else's branch — keep only our project's, both exact refs, and
# refuse rather than pick when more than one matches.
FOUND=""; FOUND_DRAFT=""
find_open() {  # find_open <source> <target>
  local c
  list_get "$TMP/open.json" "$MR_ROW" merge_requests -f "source_branch=$1" -f "target_branch=$2" -f state=opened
  jq -c --argjson pid "$GL_PID" --arg h "$1" --arg b "$2" \
    '[.[] | select(.source_project_id == $pid and .target_project_id == $pid and .state == "opened"
       and .source_branch == $h and .target_branch == $b)]' "$TMP/open.json" > "$TMP/cand.json" \
    || die 4 "the MR list for $1 is not parseable"
  c="$(jq -r 'length' "$TMP/cand.json")"
  [ "$c" -le 1 ] || die 3 "ambiguous: $(jq -r '[.[].iid | tostring] | join(",")' \
    "$TMP/cand.json") open for $1 → $2"
  FOUND="$(jq -r '.[0].iid // ""' "$TMP/cand.json")"
  # `// ""` would swallow a legitimate `false`.
  FOUND_DRAFT="$(jq -r 'if (.[0] | type) != "object" then "" else (.[0].draft | tostring) end' \
    "$TMP/cand.json")"
}

title_of() { jq -r '.title // "" | tostring' "$1"; }

op_publish() {  # op_publish <iid> — idempotent: an already-published MR is not written
  local n="$1" title new lv
  state_json "$n"
  refuse_fork_or_inactive "$n"
  [ "$(jq -r '.draft | tostring' "$TMP/mr.json")" != false ] || return 0
  title="$(title_of "$TMP/mr.json")"
  new="$(jq -rn --arg t "$title" '$t | sub("^(draft:|\\[draft\\]|\\(draft\\))"; ""; "i") | sub("^ +"; "")')"
  lv="$(jq -r '.lock_version // "" | tostring' "$TMP/mr.json")"
  if [ -n "$lv" ]; then
    # A title changed since our read fails the update (409) instead of being overwritten.
    api -X PUT "projects/$GL_PE/merge_requests/$n" -f "title=$new" -F "lock_version=$lv" \
      > "$TMP/upd.json" 2>"$TMP/err" \
      || host_fail "publishing !$n failed (409: it changed meanwhile) — recoverable, re-run"
  else
    # No lock_version (GitLab before 19.7): re-read right before the PUT. The window between that
    # read and the PUT stays open — the solo path's accepted race.
    mr_get "$n" "$TMP/mr-pre.json"
    [ "$(title_of "$TMP/mr-pre.json")" = "$title" ] || die 4 "!$n changed while publishing — recoverable, re-run"
    api -X PUT "projects/$GL_PE/merge_requests/$n" -f "title=$new" > "$TMP/upd.json" 2>"$TMP/err" \
      || host_fail "publishing !$n failed — recoverable"
  fi
  mr_get "$n" "$TMP/mr-post.json"
  [ "$(jq -r '.draft | tostring' "$TMP/mr-post.json")" = false ] \
    && [ "$(title_of "$TMP/mr-post.json")" = "$new" ] \
    || die 4 "!$n is still a draft after the update — recoverable"
}

# The state rules of the GitHub adapter, applied to WHATEVER the list found — the MR we already had,
# or the one that turned up after our create.
settle_found() {  # settle_found draft|ready
  case "$1/$FOUND_DRAFT" in
    draft/true|ready/false) echo "pr=$FOUND" ;;
    draft/false) die 3 "PR #$FOUND is already published — not reverting" ;;
    ready/true)  op_publish "$FOUND"; echo "pr=$FOUND" ;;
    *) die 4 "the MR list gave no draft flag for PR #$FOUND" ;;
  esac
}

op_create() {  # op_create draft|ready <source> <target> <title> <body file>
  local mode="$1" head="$2" base="$3" title="$4"
  body_copy "$5"
  find_open "$head" "$base"
  if [ -n "$FOUND" ]; then settle_found "$mode"; return 0; fi
  [ "$mode" != draft ] || title="Draft: $title"
  # The outcome is deliberately ignored: a create that succeeded and then lost its answer must not
  # produce a SECOND MR on the retry. The truth is the list.
  api -X POST "projects/$GL_PE/merge_requests" -f "source_branch=$head" -f "target_branch=$base" \
    -f "title=$title" -F "description=@$TMP/body" -F remove_source_branch=false > "$TMP/created" 2>&1 || true
  find_open "$head" "$base"
  if [ -z "$FOUND" ]; then
    cp "$TMP/created" "$TMP/err"
    host_fail "the create left no open PR for $head → $base — recoverable"
  fi
  settle_found "$mode"
}

op_body_set() {  # op_body_set <iid> <file>
  body_copy "$2"
  state_json "$1"
  refuse_fork_or_inactive "$1"
  api -X PUT "projects/$GL_PE/merge_requests/$1" -F "description=@$TMP/body" > "$TMP/upd.json" 2>"$TMP/err" \
    || host_fail "the body update of !$1 failed — recoverable"
}

# ---- by-branch / prs / files / merged (read-only) ------------------------------------------------

# by-branch: this project's MRs of a source branch, any state. An OPEN request of that branch to
# another project fails the call: its iid is not ours to name, and `none` would let the caller
# delete a branch somebody still merges from. Limit: the cross-project check reads the
# instance-wide list, which GitLab filters by the token's read access — an open request of the
# branch into a project the token cannot read is invisible, so the call then prints this project's
# iids or `none` instead of failing. A caller that deletes the source branch on this answer (#487)
# owns that risk.
op_by_branch() {  # op_by_branch <branch>
  local b="$1" ids foreign
  list_get "$TMP/bb.json" "$MR_ROW" merge_requests -f "source_branch=$b" -f state=all
  ids="$(jq -r --argjson pid "$GL_PID" --arg b "$b" '[.[] | select(.source_project_id == $pid
    and .target_project_id == $pid and .source_branch == $b) | .iid] | unique | map(tostring)
    | join(" ")' "$TMP/bb.json")" || die 4 "the MR list for $b is not parseable"
  list_get "$TMP/bbg.json" "$MR_ROW" /merge_requests -f scope=all -f state=opened -f "source_branch=$b"
  foreign="$(jq -r --argjson pid "$GL_PID" --arg b "$b" 'first(.[] | select(.source_project_id == $pid
    and .target_project_id != $pid and .source_branch == $b and .state == "opened")
    | "\(.target_project_id) (!\(.iid))") // ""' "$TMP/bbg.json")" \
    || die 4 "the instance-wide MR list for $b is not parseable"
  [ -z "$foreign" ] || die 4 "an open request of $b targets project $foreign — by-branch cannot name it"
  echo "${ids:-none}"
}

PR_ROW='def row($rel): {number: .iid, title: (.title // ""),
  state: (if .state == "opened" then "OPEN" elif .state == "merged" then "MERGED" else "CLOSED" end),
  merged_at: (if .state == "merged" then .merged_at else null end), updated_at: (.updated_at // null),
  merge_commit: (if .state == "merged" then (.merge_commit_sha // .squash_commit_sha // null) else null end),
  head_ref: (.source_branch // ""), base_ref: (.target_branch // ""), url: (.web_url // ""),
  relation: $rel};
def is_branch($k): ((.source_branch // "") | test("^[^/]+/" + $k + "-"));'

# prs: GitLab search over title and description, plus the full listing matched on the source branch
# (search does not index branch names). Any failed read is exit 4, never an empty or partial list.
op_prs() {  # op_prs <KEY>
  local k="$1"
  list_get "$TMP/search.json" "$MR_ROW" merge_requests -f "search=$k" -f in=title,description -f state=all
  list_get "$TMP/all.json" "$MR_ROW" merge_requests -f state=all
  jq -s --arg k "$k" --argjson pid "$GL_PID" "$PR_ROW"' add | map(select(.target_project_id == $pid))
    | unique_by(.iid) | map(select([.title, .description, .source_branch] | map(. // "")
        | any(test("(^|[^A-Za-z0-9-])" + $k + "([^0-9]|$)")))
      | row(if (.description // "" | test("(^|[^A-Za-z0-9])(close[sd]?|fix(e[sd])?|resolve[sd]?):? +" + $k
              + "([^0-9]|$)"; "i")) then "closes" elif is_branch($k) then "branch" else "mentions" end))
    | sort_by(.number)' "$TMP/search.json" "$TMP/all.json" || die 4 "the MR list for $k is not parseable"
}

# files: every changed path, every page. /diffs has no list-level overflow flag, so the list is
# complete only when one revision brackets the pages (same sha before and after) and the MR's own
# count — a string, capped as "1000+" — equals the paths read.
op_files() {  # op_files <iid>
  local n="$1"
  mr_get "$n" "$TMP/f-before.json"
  list_get "$TMP/diffs.json" "$DIFF_ROW" "merge_requests/$n/diffs"
  mr_get "$n" "$TMP/f-after.json"
  jq -n --argjson n "$n" --slurpfile a "$TMP/f-before.json" --slurpfile b "$TMP/f-after.json" \
    --slurpfile d "$TMP/diffs.json" '($d[0] | map(.new_path)) as $f
    | ($a[0].sha // "") as $s1 | ($b[0].sha // "") as $s2
    | ($a[0].diff_refs.head_sha? // null) as $h1 | ($b[0].diff_refs.head_sha? // null) as $h2
    | ($b[0].changes_count // null) as $cc
    | {pr: $n, files: $f,
       truncated: (($s1 != "" and $s1 == $s2 and $h1 == $h2 and ($cc | type) == "string"
         and ($cc | test("^[0-9]+$")) and ($cc | tonumber) == ($f | length)) | not)}' \
    || die 4 "files of PR #$n are not parseable"
}

# merged: MRs merged into <base> since <date>, the cutoff normalised to UTC, filtered and sorted on
# GitLab's merged_at reduced to the same form. No merge commit sha (a fast-forward, or a push GitLab
# only detected) stays empty — said, never guessed from the source sha.
op_merged() {  # op_merged <base> <since>
  local base="$1" since="$2" utc
  utc="$(jq -rn --arg s "$since" '$s | if test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$") then . + "T00:00:00Z"
    else capture("^(?<d>[0-9-]{10})T(?<hm>[0-9]{2}:[0-9]{2})(?<sec>:[0-9]{2})?(?<z>Z|[+-][0-9]{2}:[0-9]{2})$") as $c
      | (($c.d + "T" + $c.hm + ($c.sec // ":00") + "Z") | fromdateiso8601) as $t
      | (if $c.z == "Z" then 0 else (($c.z[1:3] | tonumber) * 3600 + ($c.z[4:6] | tonumber) * 60)
          * (if $c.z[0:1] == "-" then -1 else 1 end) end) as $off
      | ($t - $off) | todateiso8601 end')" || die 2 "merged: --since '$since' is not an ISO date"
  list_get "$TMP/merged.json" "$MR_ROW" merge_requests -f state=merged -f "target_branch=$base" \
    -f "merged_after=$utc"
  jq --argjson pid "$GL_PID" --arg b "$base" --arg u "$utc" '
    def utc: (.merged_at // "" | tostring)
      | if test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}") then .[0:19] + "Z" else "" end;
    [.[] | select(.target_project_id == $pid and .state == "merged" and .target_branch == $b)
      | utc as $m | select($m != "" and $m >= $u)
      | {number: .iid, title: (.title // ""), merge_commit: (.merge_commit_sha // .squash_commit_sha // ""),
         head_ref: .source_branch, base_ref: .target_branch, closes: [], merged_at: $m}]
    | unique_by(.number) | sort_by(.merged_at)' "$TMP/merged.json" \
    || die 4 "merged MRs of $base are not parseable"
}

# ---- run --------------------------------------------------------------------------------------------

bind

case "$op" in
  coords)    printf '%s\n' "$GL_PROJ" ;;
  state)
    state_json "$1"
    if [ -n "$IDENT" ]; then check_identity "$1" "$IDENT_S" "$IDENT_T"; fi
    cat "$TMP/state.json" ;;
  identity)  state_json "$1"; check_identity "$1" "$2" "$3" ;;
  readiness) op_readiness "$1" ;;
  create)    op_create "$MODE" "$HEAD" "$BASE" "$TITLE" "$BODY_FILE" ;;
  publish)   op_publish "$1"; echo "pr=$1" ;;
  body-get)  mr_get "$1"; jq -j '.description // "" | tostring' "$TMP/mr.json" ;;
  body-set)  op_body_set "$1" "$2" ;;
  by-branch) op_by_branch "$1" ;;
  prs)       op_prs "$1" ;;
  files)     op_files "$1" ;;
  merged)    op_merged "$BASE" "$SINCE" ;;
esac
