#!/usr/bin/env bash
# GitLab merge requests for the solo commands (/pr-create Step 7a, /pr-merge `## GitLab path`):
# every GitLab request of those commands and every decision computable from host data. REST through
# `glab api --hostname <web host>` against the web address /setup:start recorded (git_origin.py
# resolve); the project is the URL-encoded full path, never glab's `:id` guess.
#
# Decision (#483): the solo commands call this core helper, not the team PR adapter: team-pr*.sh
# ship only with the team harness (.claude/team/manifest.txt) and are being split by #482; this file
# is core (no `team-` name, no manifest entry) so a solo GitLab project has it with the starter
# itself. The team GitLab adapter (#490) may reuse `glc`.
#
# Usage (run from inside the checkout; JSON or one line on stdout):
#   coords                                                   {web,host,path,project,id}
#   identity                                                 the username glab authenticates as
#   find --source <B> [--dest <D>] [--state opened|merged]   [{iid,title,web_url,draft,target_branch,sha}]
#   create --source <B> --dest <D> --title <T> --body-file <F> [--draft]     {iid,web_url,draft,outcome}
#                                                            outcome: created (this POST made it) |
#                                                            recovered (found after a lost or failed
#                                                            answer) | existing (open before, exit 0);
#                                                            draft null = unknown; a description with
#                                                            quick actions → exit 3 `quick actions: …`
#   state <iid>                                              normalised MR + project JSON with `decision`
#   check <iid>                                              `ok <source> <target> <sha>` (ownership guard)
#   ready <iid> --sha <S> --source <B> --target <T> --method merge|squash|rebase   publishes a draft
#   merge <iid> --sha <S> --source <B> --target <T> --method merge|squash|rebase   {landed_sha,target_branch}
#   cleanup-check <iid> --head-sha <S>                       delete-remote <b> | keep-both — … |
#                                                            keep-remote — … | nothing-remote
#
# Every op runs `coords` first: not a GitLab origin, no recorded web address, a web address that is
# not https on the origin's host, or a glab configuration for that host pointing at another API host,
# port, protocol or subfolder → refused locally, before any request. Never `glab mr …` verbs (`glab
# mr merge` arms auto-merge by default); a merge sends `should_remove_source_branch=false` and
# `auto_merge=false`, pinned to the checked head sha.
#
# Exit: 0 ok · 2 usage, coords or configuration · 3 refusal (one line naming the reason and its fix)
#   · 4 recoverable host/network error (glab's message, URL user info redacted).
# Bash 3.2 compatible (macOS /bin/bash).
set -uo pipefail

ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" \
  || { echo "gitlab-mr: not inside a git checkout" >&2; exit 2; }
ORIGIN_PY="$ROOT/.claude/lib/git_origin.py"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

redact() { python3 -I "$ORIGIN_PY" redact -; }
die() { printf 'gitlab-mr: %s\n' "$2" | redact >&2; exit "$1"; }
host_err() { [ ! -s "$TMP/err" ] || sed 's/^/  | /' "$TMP/err" | redact >&2; }

# Every outside call goes through here, so the stub-vs-real surface is one line.
glc() { glab "$@"; }

# api <out file> <glab api args…> — one request against the bound host; stderr kept in $TMP/err.
api() { local out="$1"; shift; glc api --hostname "$HOST" "$@" > "$out" 2> "$TMP/err"; }

usage() { die 2 "usage: gitlab-mr.sh coords|identity|find|create|state|check|ready|merge|cleanup-check … (see the header)"; }

# ---- coords ---------------------------------------------------------------------------------------

HOST="" PORT="" WEB="" RPATH="" PROJECT="" PID=""
LOGIN_FIX=""

# addr_key <url> → "family host port path" for comparing two addresses of one repository.
addr_key() {
  python3 -I "$ORIGIN_PY" parse "$1" 2>/dev/null \
    | jq -r '[.family, (.host | ascii_downcase), (.port | tostring),
              (.path | sub("^/"; "") | sub("^~/"; ""))] | join(" ")' 2>/dev/null
}

coords() {
  local res kind ohost authok hp ah ap sf ahost aport furl fkey pkey purl
  res="$(python3 -I "$ORIGIN_PY" resolve --root "$ROOT" 2> "$TMP/err")" \
    || { host_err; die 2 "cannot resolve origin and the recorded web address"; }
  kind="$(jq -r '.kind // "none"' <<<"$res")"
  [ "$kind" = gitlab ] || die 2 "not a GitLab origin (kind $kind)"
  WEB="$(jq -r '.web // ""' <<<"$res")"
  ohost="$(jq -r '.host // ""' <<<"$res")"
  authok="$(jq -r '.auth_ok == true' <<<"$res")"
  RPATH="$(jq -r '.path // ""' <<<"$res")"
  [ -n "$WEB" ] || die 2 "git_web is not recorded for $ohost — run /setup:start --rerun to record the web address"
  [ "$authok" = true ] || die 2 "refusing to use $WEB — the web address must be https on the origin's host ($ohost)"
  [ -n "$RPATH" ] || die 2 "origin has no project path"
  hp="${WEB#https://}"
  HOST="${hp%%:*}"
  case "$hp" in *:*) PORT="${hp##*:}" ;; *) PORT=443 ;; esac
  LOGIN_FIX="glab auth login --hostname $HOST --api-host $HOST:$PORT --api-protocol https"

  # Bind glab's effective endpoint for HOST to WEB before the token leaves this machine.
  ah="$(glc config get api_host --host "$HOST" 2>/dev/null)" \
    || die 2 "cannot read glab's configuration for $HOST — $LOGIN_FIX"
  ap="$(glc config get api_protocol --host "$HOST" 2>/dev/null)" \
    || die 2 "cannot read glab's configuration for $HOST — $LOGIN_FIX"
  sf="$(glc config get subfolder --host "$HOST" 2>/dev/null)" \
    || die 2 "cannot read glab's configuration for $HOST — $LOGIN_FIX"
  [ -z "${GITLAB_SUBFOLDER:-}" ] \
    || die 2 "GITLAB_SUBFOLDER is set — the recorded web address $WEB is a root origin; unset it"
  [ -z "$sf" ] || die 2 "glab has the subfolder '$sf' for $HOST — the recorded web address $WEB is a root origin; $LOGIN_FIX"
  ah="$(printf '%s' "$ah" | tr '[:upper:]' '[:lower:]')"
  ap="$(printf '%s' "$ap" | tr '[:upper:]' '[:lower:]')"
  if [ -z "$ah" ]; then
    [ "$PORT" = 443 ] || die 2 "glab reports no API host for $HOST — the request would go to port 443, not $PORT; $LOGIN_FIX"
    ahost="$HOST"; aport=443
  else
    ahost="${ah%%:*}"
    case "$ah" in *:*) aport="${ah##*:}" ;; *) aport=443 ;; esac
  fi
  if [ "$ahost" != "$HOST" ] || [ "$aport" != "$PORT" ] || { [ -n "$ap" ] && [ "$ap" != https ]; }; then
    die 2 "glab is configured for ${ah:-$HOST} over ${ap:-https}, not $WEB — $LOGIN_FIX"
  fi

  PROJECT="$(jq -rn --arg p "$RPATH" '$p | @uri')"
  api "$TMP/project.json" "projects/$PROJECT" \
    || { host_err; die 4 "cannot read project $RPATH on $WEB — check access, or $LOGIN_FIX"; }
  PID="$(jq -r '.id // "" | tostring' "$TMP/project.json" 2>/dev/null)"
  [ -n "$PID" ] || die 4 "the project read for $RPATH is not parseable"

  # The checkout's origin must be this API project, or a write could land on another instance.
  furl="$(git -C "$ROOT" remote get-url origin 2>/dev/null)"
  fkey="$(addr_key "$furl")"
  case "$fkey" in
    ssh\ *) purl="$(jq -r '.ssh_url_to_repo // ""' "$TMP/project.json")" ;;
    *) purl="$(jq -r '.http_url_to_repo // ""' "$TMP/project.json")" ;;
  esac
  pkey="$( [ -z "$purl" ] || addr_key "$purl")"
  [ -n "$fkey" ] && [ "$fkey" = "$pkey" ] \
    || die 2 "origin is not the API project $RPATH on $WEB — two instances on one host?"
}

# ---- reads ----------------------------------------------------------------------------------------

op_identity() {
  api "$TMP/user.json" user || { host_err; die 4 "cannot read the GitLab user — $LOGIN_FIX"; }
  local u
  u="$(jq -r '.username // ""' "$TMP/user.json" 2>/dev/null)"
  [ -n "$u" ] || die 4 "the user read is not parseable — $LOGIN_FIX"
  printf '%s\n' "$u"
}

# find_mrs <source> <state> → $TMP/found.json: this project's MRs from <source>, fork-safe.
find_mrs() {
  api "$TMP/list.raw" -X GET "projects/$PROJECT/merge_requests" -f "source_branch=$1" \
    -f "state=$2" -f per_page=100 --paginate \
    || { host_err; die 4 "the merge request lookup for $1 failed — recoverable"; }
  jq -s --argjson id "$PID" --arg b "$1" \
    '[add // [] | .[] | select(.source_project_id == $id and .target_project_id == $id
       and .source_branch == $b)
      | {iid, title, web_url, draft, target_branch, sha}]' "$TMP/list.raw" > "$TMP/found.json" 2>/dev/null \
    || die 4 "the merge request list for $1 is not parseable"
}

# select_one <source> <dest> <state> — find_mrs, refusing another target or several matches.
select_one() {
  find_mrs "$1" "$3"
  local other n
  other="$(jq -r --arg d "$2" '[.[] | select(.target_branch != $d) | .target_branch] | first // ""' "$TMP/found.json")"
  [ -z "$other" ] || die 3 "an $3 MR of $1 targets $other — not $2"
  n="$(jq -r 'length' "$TMP/found.json")"
  [ "$n" -le 1 ] || die 3 "ambiguous: $(jq -r '[.[] | "!\(.iid)"] | join(",")' "$TMP/found.json") $3 for $1"
}

op_find() {
  local src="" dest="" st=opened
  while [ $# -gt 0 ]; do
    [ $# -ge 2 ] || usage
    case "$1" in --source) src="$2" ;; --dest) dest="$2" ;; --state) st="$2" ;; *) usage ;; esac
    shift 2
  done
  [ -n "$src" ] || usage
  case "$st" in opened|merged) ;; *) usage ;; esac
  if [ -n "$dest" ]; then select_one "$src" "$dest" "$st"; else find_mrs "$src" "$st"; fi
  jq -c '.' "$TMP/found.json"
}

STATE_JQ='
  .mr as $m | .project as $p
  | ($m.detailed_merge_status // "") as $d
  | (if ($m.head_pipeline | type) == "object" then $m.head_pipeline.status else null end) as $ps
  | (if $m.state == "merged" then "merged"
     elif ($m.state == "closed" or $m.state == "locked" or $d == "not_open") then "closed"
     elif $m.merge_when_pipeline_succeeds == true then "armed"
     elif ($m.draft == true or $d == "draft_status") then "draft"
     elif ($d | IN("checking", "unchecked", "preparing", "approvals_syncing")) then "wait — host computing"
     elif $d == "ci_still_running" then "wait — pipeline \($ps // "running")"
     elif $d == "ci_must_pass" then "refuse — required pipeline \($ps // "missing")"
     elif $d == "conflict" then "refuse — conflicts — merge \($m.target_branch) into the branch, push, re-run"
     elif $d == "need_rebase" then "refuse — needs a rebase — rebase the branch, push, re-run"
     elif $d == "not_approved" then "refuse — needs an approval — approve on the host, then re-run"
     elif $p.merge_trains_enabled == true then "refuse — the project merges through a merge train — merge on the host"
     elif $d == "discussions_not_resolved" then "refuse — unresolved discussions — resolve the blocking threads on the host, then re-run"
     elif $d == "requested_changes" then "refuse — a reviewer requested changes — address them on the host, then re-run"
     elif $d != "mergeable" then "refuse — \(if $d == "" then "unknown status" else $d end)"
     elif $p.only_allow_merge_if_pipeline_succeeds == true then
       (if $ps == "success" or ($ps == "skipped" and $p.allow_merge_on_skipped_pipeline == true) then "mergeable"
        elif ($ps | IN("created", "waiting_for_resource", "preparing", "pending", "running", "scheduled")) then "wait — pipeline \($ps)"
        elif $ps == null then "refuse — required pipeline not readable"
        else "refuse — required pipeline \($ps)" end)
     else "mergeable" end) as $dec
  | {iid: $m.iid, title: $m.title, state: $m.state, draft: ($m.draft == true), sha: $m.sha,
     source_branch: $m.source_branch, target_branch: $m.target_branch,
     source_project_id: $m.source_project_id, target_project_id: $m.target_project_id,
     detailed_merge_status: $d, pipeline: $ps,
     force_remove_source_branch: ($m.force_remove_source_branch == true),
     squash_on_merge: (($m.squash_on_merge // $m.squash // false) == true),
     merge_when_pipeline_succeeds: ($m.merge_when_pipeline_succeeds == true),
     merge_commit_sha: $m.merge_commit_sha, squash_commit_sha: $m.squash_commit_sha,
     lock_version: $m.lock_version, web_url: $m.web_url,
     project: {id: $p.id, merge_method: $p.merge_method, squash_option: $p.squash_option,
       only_allow_merge_if_pipeline_succeeds: $p.only_allow_merge_if_pipeline_succeeds,
       allow_merge_on_skipped_pipeline: $p.allow_merge_on_skipped_pipeline,
       merge_trains_enabled: $p.merge_trains_enabled},
     decision: $dec,
     landed_sha: (if $m.state == "merged" then ($m.merge_commit_sha // $m.squash_commit_sha // "") else "" end)}'

# read_state <iid> → $TMP/state.json (MR + project settings, read fresh).
read_state() {
  api "$TMP/mr.json" "projects/$PROJECT/merge_requests/$1" \
    || { host_err; die 4 "cannot read !$1 — recoverable"; }
  api "$TMP/project.json" "projects/$PROJECT" \
    || { host_err; die 4 "cannot read project $RPATH — recoverable"; }
  jq -n --slurpfile m "$TMP/mr.json" --slurpfile p "$TMP/project.json" \
    '{mr: $m[0], project: $p[0]}' 2>/dev/null | jq "$STATE_JQ" > "$TMP/state.json" 2>/dev/null \
    && [ "$(jq -r '.iid | tostring' "$TMP/state.json")" = "$1" ] \
    || die 4 "the read of !$1 is not parseable"
}
sv() { jq -r "$1 | if . == null then \"\" else tostring end" "$TMP/state.json"; }

norm_iid() { [[ "${1:-}" =~ ^[0-9]+$ ]] || die 2 "merge request iid '${1:-}' must be a number"; }

op_state() { norm_iid "${1:-}"; read_state "$1"; jq -c '.' "$TMP/state.json"; }

# check_owner <iid> — fork, team and own-work guard before any write; leaves $TMP/state.json.
check_owner() {
  local src tgt sha t local_sha
  read_state "$1"
  src="$(sv .source_branch)"; tgt="$(sv .target_branch)"; sha="$(sv .sha)"
  if [ "$(sv .source_project_id)" != "$(sv .target_project_id)" ] || [ "$(sv .target_project_id)" != "$PID" ]; then
    die 3 "a fork's MR — not merged from here"
  fi
  [ ! -f "$ROOT/.agents/team/session.json" ] \
    || die 3 "a team role never merges — the Supervisor merges team PRs (team-mode.md §9)"
  if [ -f "$ROOT/.agents/team/team.json" ] \
     && [ "$(jq -r '.branch // ""' "$ROOT/.agents/team/team.json" 2>/dev/null)" = "$src" ]; then
    die 3 "this checkout is a team clone of $src — team MRs merge through team-merge-check.sh → team-integrate.sh"
  fi
  if [ -d "$ROOT/.agents/team/anchors" ]; then
    t="$(find "$ROOT/.agents/team/anchors" -maxdepth 1 -name '*.json' -exec \
      jq -r --arg b "$src" 'select(.branch == $b) | .team' {} + 2>/dev/null | head -n 1)"
    [ -z "$t" ] || die 3 "MR of team $t — team MRs merge through team-merge-check.sh → team-integrate.sh"
  fi
  if [ "$(sv .state)" != merged ]; then
    local_sha="$(git -C "$ROOT" rev-parse --verify -q "refs/heads/$src" 2>/dev/null)"
    if [ "$local_sha" != "$sha" ]; then
      if [ -n "$local_sha" ] && git -C "$ROOT" merge-base --is-ancestor "$sha" "refs/heads/$src" 2>/dev/null; then
        die 3 "local $src is ahead of the MR head — run /push, then re-run"
      fi
      die 3 "$src is not this checkout's branch at the MR head ($sha) — a team MR from another machine, or unpulled work; pull it or merge it where it was made"
    fi
  fi
  OWN_LINE="ok $src $tgt $sha"
}

op_check() { norm_iid "${1:-}"; check_owner "$1"; printf '%s\n' "$OWN_LINE"; }

# ---- writes ---------------------------------------------------------------------------------------

op_create() {
  local src="" dest="" title="" body="" draft="" qa
  while [ $# -gt 0 ]; do
    case "$1" in
      --draft) draft=1; shift; continue ;;
      --source|--dest|--title|--body-file) [ $# -ge 2 ] || usage ;;
      *) usage ;;
    esac
    case "$1" in --source) src="$2" ;; --dest) dest="$2" ;; --title) title="$2" ;; --body-file) body="$2" ;; esac
    shift 2
  done
  [ -n "$src" ] && [ -n "$dest" ] && [ -n "$title" ] && [ -n "$body" ] || usage
  [ -r "$body" ] || die 2 "the body file $body is not readable"
  select_one "$src" "$dest" opened
  if [ "$(jq -r 'length' "$TMP/found.json")" = 1 ]; then
    jq -c '.[0] | {iid, web_url, draft, outcome: "existing"}' "$TMP/found.json"
    return 0
  fi
  # GitLab runs quick actions (/target_branch, /draft, …) found in a description on create.
  qa="$(grep -m 1 -E '^/[a-z_]+' "$body" || true)"
  [ -z "$qa" ] || die 3 "quick actions: the description holds GitLab quick actions (${qa%% *}) — remove them with Edit, then Create"
  [ -z "$draft" ] || title="Draft: $title"
  local rc=0
  # The description goes as a file (`@`): one argv word may not exceed 128 KiB on Linux.
  api "$TMP/create.json" -X POST "projects/$PROJECT/merge_requests" -f "source_branch=$src" \
    -f "target_branch=$dest" -f "title=$title" -F "description=@$body" -F remove_source_branch=false || rc=$?
  cp "$TMP/err" "$TMP/create.err" 2>/dev/null || : > "$TMP/create.err"
  # A create that succeeded and lost its answer must not lead to a second MR.
  select_one "$src" "$dest" opened
  if [ "$(jq -r 'length' "$TMP/found.json")" = 1 ]; then
    # created only when this POST succeeded and its answer names the MR the lookup found; the draft
    # state is printed only when the answer and the lookup agree on a boolean (else null: unknown).
    local outcome=recovered pd
    pd="$(jq -c 'if (.draft | type) == "boolean" then .draft
      elif (.work_in_progress | type) == "boolean" then .work_in_progress else null end' "$TMP/create.json" 2>/dev/null | head -n 1)"
    [ -n "$pd" ] || pd=null
    if [ "$rc" -eq 0 ] && [ "$(jq -r '.iid // empty' "$TMP/create.json" 2>/dev/null | head -n 1)" = "$(jq -r '.[0].iid' "$TMP/found.json")" ]; then
      outcome=created
    fi
    jq -c --arg o "$outcome" --argjson pd "$pd" '.[0] | .draft as $l
      | {iid, web_url, draft: (if ($pd | type) == "boolean" and ($l | type) == "boolean" and $pd == $l then $l else null end),
         outcome: $o}' "$TMP/found.json"
    return 0
  fi
  cp "$TMP/create.err" "$TMP/err"; host_err
  die 4 "the merge request was not created (glab exit $rc)"
}

# method_ok <method> — the Branch model's method against the project's merge settings.
method_ok() {
  local mm so
  mm="$(sv .project.merge_method)"; so="$(sv .project.squash_option)"
  case "$1" in
    squash) [ "$so" != never ] ;;
    merge) { [ "$mm" = merge ] || [ "$mm" = rebase_merge ]; } && [ "$so" != always ] ;;
    rebase) [ "$mm" = ff ] && [ "$so" != always ] ;;
    *) return 1 ;;
  esac || die 3 "the project's merge settings ($mm, squash $so) cannot produce the Branch model's $1 — change Settings → Merge requests or the Branch model"
}

# same_coords — the last read still names the checked head, branches and project.
same_coords() {
  [ "$(sv .sha)" = "$A_SHA" ] && [ "$(sv .source_branch)" = "$A_SRC" ] \
    && [ "$(sv .target_branch)" = "$A_TGT" ] && [ "$(sv .source_project_id)" = "$PID" ] \
    && [ "$(sv .target_project_id)" = "$PID" ] \
    || die 3 "the MR moved after the ownership check — re-run"
}

refuse_decision() {  # refuse_decision <iid> <decision>
  case "$2" in
    armed) die 3 "auto-merge is armed on !$1 — cancel it on the host, then re-run (source deletion on merge: $(sv .force_remove_source_branch))" ;;
    *) die 3 "!$1: $2" ;;
  esac
}

A_SHA="" A_SRC="" A_TGT="" A_METHOD=""
write_args() {  # write_args <args…> after the iid
  while [ $# -gt 0 ]; do
    [ $# -ge 2 ] || usage
    case "$1" in
      --sha) A_SHA="$2" ;; --source) A_SRC="$2" ;; --target) A_TGT="$2" ;; --method) A_METHOD="$2" ;;
      *) usage ;;
    esac
    shift 2
  done
  [ -n "$A_SHA" ] && [ -n "$A_SRC" ] && [ -n "$A_TGT" ] || usage
  case "$A_METHOD" in merge|squash|rebase) ;; *) usage ;; esac
}

strip_draft() {
  jq -rn --arg t "$1" '$t | sub("^(\\s*(draft:|\\[draft\\]|\\(draft\\)))+\\s*"; ""; "i")'
}

op_ready() {
  local iid="${1:-}" title new dec lv
  norm_iid "$iid"; shift
  write_args "$@"
  check_owner "$iid"
  same_coords
  method_ok "$A_METHOD"
  dec="$(sv .decision)"
  case "$dec" in draft) ;; *) refuse_decision "$iid" "$dec" ;; esac
  title="$(sv .title)"; new="$(strip_draft "$title")"; lv="$(sv .lock_version)"
  local lock=""
  if [ -n "$lv" ]; then
    lock="lock_version=$lv"
  else
    # No lock_version (GitLab before 19.7): re-read right before the PUT; the seconds after are open.
    read_state "$iid"
    same_coords
    [ "$(sv .title)" = "$title" ] || die 3 "the MR changed while publishing — re-run"
  fi
  api "$TMP/upd.json" -X PUT "projects/$PROJECT/merge_requests/$iid" -f "title=$new" ${lock:+-F "$lock"} \
    || { grep -q '409' "$TMP/err" && die 3 "the MR changed while publishing — re-run"
         host_err; die 4 "publishing !$iid failed"; }
  read_state "$iid"
  [ "$(sv .draft)" = false ] || die 3 "could not publish the draft — mark it ready on the host"
  printf 'published !%s\n' "$iid"
}

# preconditions <iid> — everything the merge call needs, on the last read.
preconditions() {
  local dec
  same_coords
  dec="$(sv .decision)"
  [ "$dec" = mergeable ] || refuse_decision "$1" "$dec"
  method_ok "$A_METHOD"
}

op_merge() {
  local iid="${1:-}" squash=false i st tgt
  norm_iid "$iid"; shift
  write_args "$@"
  check_owner "$iid"
  preconditions "$iid"
  if [ "$(sv .force_remove_source_branch)" = true ]; then
    api "$TMP/upd.json" -X PUT "projects/$PROJECT/merge_requests/$iid" -F remove_source_branch=false \
      || { host_err; die 4 "clearing the source deletion of !$iid failed"; }
    read_state "$iid"
    [ "$(sv .force_remove_source_branch)" = false ] \
      || die 3 "the MR still deletes its source on merge — clear \"Delete source branch\" on the MR, then re-run"
  fi
  if [ "$A_METHOD" != squash ] && [ "$(sv .squash_on_merge)" = true ]; then
    # GitLab honours only a truthy merge-time `squash`: a stored choice on the MR would win.
    api "$TMP/upd.json" -X PUT "projects/$PROJECT/merge_requests/$iid" -F squash=false \
      || { host_err; die 4 "clearing the squash choice of !$iid failed"; }
    read_state "$iid"
    [ "$(sv .squash_on_merge)" = false ] \
      || die 3 "the MR is set to squash on merge — clear \"Squash commits\" on the MR, then re-run"
  fi
  # One final read after every preparatory update: the whole precondition at once.
  read_state "$iid"
  preconditions "$iid"
  [ "$(sv .force_remove_source_branch)" = false ] \
    || die 3 "the MR still deletes its source on merge — clear \"Delete source branch\" on the MR, then re-run"
  if [ "$A_METHOD" != squash ] && [ "$(sv .squash_on_merge)" = true ]; then
    die 3 "the MR is set to squash on merge — clear \"Squash commits\" on the MR, then re-run"
  fi
  [ "$A_METHOD" != squash ] || squash=true
  api "$TMP/merge.json" -X PUT "projects/$PROJECT/merge_requests/$iid/merge" -f "sha=$A_SHA" \
    -F "squash=$squash" -F should_remove_source_branch=false -F auto_merge=false \
    || { host_err; die 4 "the merge of !$iid was refused — nothing retried"; }
  for i in 1 2 3 4 5; do
    read_state "$iid"
    st="$(sv .state)"
    [ "$st" != merged ] || break
    [ "$i" = 5 ] || sleep 2
  done
  [ "$st" = merged ] \
    || die 3 "merge accepted but !$iid is not merged (auto-merge $(sv .merge_when_pipeline_succeeds)) — nothing cleaned up; resolve it on the host"
  tgt="$(sv .target_branch)"
  [ "$tgt" = "$A_TGT" ] \
    || die 3 "merged into $tgt, not $A_TGT — tracker and cleanup skipped; check it on the host"
  jq -c '{landed_sha, target_branch}' "$TMP/state.json"
}

# ---- cleanup --------------------------------------------------------------------------------------

op_cleanup_check() {
  local iid="${1:-}" head="" src out rc keep prot b open fkey u live
  norm_iid "$iid"; shift
  while [ $# -gt 0 ]; do
    [ $# -ge 2 ] || usage
    case "$1" in --head-sha) head="$2" ;; *) usage ;; esac
    shift 2
  done
  [ -n "$head" ] || usage
  read_state "$iid"
  [ "$(sv .state)" = merged ] || die 3 "!$iid is not merged — nothing is deleted"
  src="$(sv .source_branch)"

  out="$(cd "$ROOT" && bash .claude/lib/branch-model.sh fields 2>/dev/null)"; rc=$?
  if [ "$rc" -ne 0 ] && [ "$rc" -ne 3 ]; then echo "keep-both — Branch model unreadable"; return 0; fi
  keep="$(printf '%s\n' "$out" | sed -n -e 's/^trunk=//p' -e 's/^integration=//p' -e 's/^maintenance=//p')"
  prot="$(printf '%s\n' "$out" | sed -n 's/^protected=//p')"
  [ -n "$prot" ] || prot="main master trunk develop"
  for b in $keep $prot; do
    [ "$b" != "$src" ] || { echo "keep-both — long-lived"; return 0; }
  done

  # Any open MR of this project's branch, into any target project (not `find`, which selects MRs to act on).
  if ! api "$TMP/open.raw" -X GET merge_requests -f scope=all -f state=opened -f "source_branch=$src" \
       -f per_page=100 --paginate; then
    echo "keep-both — open-MR lookup failed"; return 0
  fi
  open="$(jq -rs --argjson id "$PID" --arg b "$src" \
    '[add // [] | .[] | select(.source_project_id == $id and .source_branch == $b) | "!\(.iid)"] | join(",")' \
    "$TMP/open.raw" 2>/dev/null)" || { echo "keep-both — open-MR lookup failed"; return 0; }
  [ -z "$open" ] || { echo "keep-both — source of open MR $open"; return 0; }

  fkey="$(addr_key "$(git -C "$ROOT" remote get-url origin 2>/dev/null)")"
  while IFS= read -r u; do
    [ -n "$fkey" ] && [ "$(addr_key "$u")" = "$fkey" ] \
      || { echo "keep-remote — push destination differs"; return 0; }
  done < <(git -C "$ROOT" remote get-url --push --all origin 2>/dev/null || echo "-")

  live="$(git -C "$ROOT" ls-remote --exit-code origin "refs/heads/$src" 2>/dev/null)"; rc=$?
  if [ "$rc" -eq 2 ]; then echo "nothing-remote"; return 0; fi
  [ "$rc" -eq 0 ] || { echo "keep-remote — origin unreadable"; return 0; }
  [ "${live%%[[:space:]]*}" = "$head" ] || { echo "keep-remote — moved after the merge"; return 0; }
  echo "delete-remote $src"
}

# ---- dispatch -------------------------------------------------------------------------------------

op="${1:-}"
[ $# -eq 0 ] || shift
case "$op" in
  coords|identity|find|create|state|check|ready|merge|cleanup-check) ;;
  *) usage ;;
esac
coords
case "$op" in
  coords) jq -nc --arg w "$WEB" --arg h "$HOST" --arg p "$RPATH" --arg e "$PROJECT" --arg i "$PID" \
            '{web: $w, host: $h, path: $p, project: $e, id: ($i | tonumber)}' ;;
  identity) op_identity ;;
  find) op_find "$@" ;;
  create) op_create "$@" ;;
  state) op_state "$@" ;;
  check) op_check "$@" ;;
  ready) op_ready "$@" ;;
  merge) op_merge "$@" ;;
  cleanup-check) op_cleanup_check "$@" ;;
esac
