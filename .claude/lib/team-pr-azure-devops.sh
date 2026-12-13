#!/usr/bin/env bash
# team-pr-adapter: azure-devops
# The PR adapter for `pr_provider=azure-devops`, reached through team-pr.sh (the dispatcher). It wraps
# the team-lib.sh helpers (team_ado_coords, team_pr_json, team_pr_identity) without changing them.
#
# Usage: bash .claude/lib/team-pr.sh create --draft|--ready --head <b> --base <b> --title <t>
#          --body-file <f>                                                     → pr=<n>
#        bash .claude/lib/team-pr.sh publish <pr>                              → pr=<n>
#        bash .claude/lib/team-pr.sh by-branch <b>          → `none` or PR ids, any state (read-only)
#        bash .claude/lib/team-pr.sh state <pr> [--identity <source> <target>]
#                                    → the common state document, with `host_merge` (read-only)
#        bash .claude/lib/team-pr.sh identity <pr> <source branch> <target branch>
#        bash .claude/lib/team-pr.sh facts | url | preflight
#                                    → provider facts · https://dev.azure.com/<org> · problems
# Every other verb (coords, readiness, body-get, body-set, prs, files, merged) is not offered (exit 5,
# `error: not offered — …`) before any origin read; an unknown verb is exit 2.
#
# create is idempotent like the github path: the active PRs of the head branch are looked up before
# the create and again after it, and the answer of `az repos pr create` itself is never trusted — a
# create that succeeded and lost its answer must not lead to a second PR. A found PR is settled:
# --draft never reverts a published PR (exit 3), --ready publishes a found draft. An active PR of
# the head branch that targets another line, or two of them, is refused (exit 3); a fork's PR of the
# same branch name is never a candidate. The body is the PR description: at most 4000 characters
# (Azure DevOps' cap) and no `NAME=value` line for a key, token, secret or password.
#
# state, identity and url pass team_ado_coords' own error through (exit 2); a failed
# `az repos pr show` exits with az's status (1 when az says 2 or 3) and adds no text — the callers
# keep the diagnostics they printed before. A fork or identity refusal is exit 3, only after a
# successful read; `state --identity` judges the one response it read and prints nothing on a refusal.
#
# This file never merges and never forces.
#
# Exit codes: 0 ok · 1 (or az's status) PR read failed · 2 usage/profile/body/coordinates ·
#   3 refusal (published, ambiguous, other target, fork, identity) · 4 recoverable (az failed, no PR
#   after the create) · 5 not offered (the last stderr line starts "error: not offered — ").
# A reader takes exit 5 only together with that line as not offered; any other non-zero exit, a bare 5 included (jq exits 5 on an error), is a failed read.
# Bash 3.2 compatible (macOS /bin/bash).
set -euo pipefail

LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$LIB/team-profile.sh"
team_profile_load "${TEAM_PR_PROFILE_ROOT:-$(git rev-parse --show-toplevel)}"
. "$LIB/team-lib.sh"

die() { echo "error: $2" >&2; exit "$1"; }
[ "$TEAM_PR_PROVIDER" = azure-devops ] || die 2 "team-pr-azure-devops.sh is for pr_provider=azure-devops"

op="${1:-}"; [ $# -eq 0 ] || shift
case "$op" in
  create|publish|by-branch|state|identity|url|facts|preflight) ;;
  coords|readiness|body-get|body-set|prs|files|merged)
    die 5 "not offered — azure-devops does not offer $op (the team-lib.sh helpers cover Azure DevOps)" ;;
  *) die 2 "azure-devops uses the team-lib.sh helpers (team-pr.sh is github-only)" ;;
esac
case "$op" in facts|url|preflight) [ $# -eq 0 ] || die 2 "$op takes no arguments" ;; esac
case "$op" in
  facts)
    jq -nc '{"provider":"azure-devops","merge_mode":"host","deny":["Bash(az repos pr update*)"],"label":"Azure DevOps org"}'
    exit 0 ;;
  preflight)
    if command -v az >/dev/null 2>&1 && ! az account show >/dev/null 2>&1; then
      echo "az is not logged in — run: az login"
    fi
    exit 0 ;;
esac
# The PR writers resolve the origin before their options (today's error order); state, identity and
# url check their arguments first and pass team_ado_coords' own error through, in their arms below.
case "$op" in
  create|publish|by-branch)
    team_ado_coords 2>/dev/null || die 2 "cannot resolve the Azure DevOps org/project/repo from origin" ;;
esac

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# Every `az` call goes through here, so the stub-vs-real surface is one line.
azc() { az "$@"; }
norm_pr() { [[ "${1:-}" =~ ^[0-9]+$ ]] || die 2 "pr number '${1:-}' must be a number"; }

# ado_find_open <head> <base> → FOUND / FOUND_DRAFT (empty when none). Only this repo's PRs of
# exactly this source branch count; one that targets another line is refused, never returned.
FOUND=""; FOUND_DRAFT=""
ado_find_open() {
  local c other
  azc repos pr list --org "$ADO_ORG_URL" --project "$ADO_PROJECT" --repository "$ADO_REPO" \
    --source-branch "$1" --status active -o json > "$TMP/list.json" 2>"$TMP/err" \
    || { sed 's/^/  | /' "$TMP/err" >&2; die 4 "az repos pr list for $1 failed — recoverable"; }
  jq -c --arg r "$ADO_REPO" --arg h "refs/heads/$1" \
    '[.[] | select(.repository.name == $r and .sourceRefName == $h and .status == "active"
       and (.forkSource == null))]' \
    "$TMP/list.json" > "$TMP/cand.json" || die 4 "the PR list for $1 is not parseable"
  other="$(jq -r --arg b "refs/heads/$2" '[.[] | select(.targetRefName != $b)
    | "#\(.pullRequestId) → \(.targetRefName)"] | join(", ")' "$TMP/cand.json")"
  [ -z "$other" ] || die 3 "an active PR of $1 targets another line: $other — not $2"
  c="$(jq -r 'length' "$TMP/cand.json")"
  [ "$c" -le 1 ] || die 3 "ambiguous: $(jq -r '[.[].pullRequestId | tostring] | join(",")' \
    "$TMP/cand.json") active for $1 → $2"
  FOUND="$(jq -r '.[0].pullRequestId // "" | tostring' "$TMP/cand.json")"
  FOUND_DRAFT="$(jq -r 'if (.[0] | type) != "object" then "" else (.[0].isDraft | tostring) end' \
    "$TMP/cand.json")"
}

# ado_publish <pr> — idempotent: `--draft false` on a published PR changes nothing; the re-read
# is the truth.
ado_publish() {
  azc repos pr update --org "$ADO_ORG_URL" --id "$1" --draft false -o json > /dev/null 2>"$TMP/err" \
    || true
  [ "$(team_pr_json "$1" 2>/dev/null | jq -r '.isDraft' 2>/dev/null)" = false ] \
    || { sed 's/^/  | /' "$TMP/err" >&2; die 4 "PR #$1 is still a draft after the update — recoverable"; }
}

settle_found() {  # settle_found draft|ready
  case "$1/$FOUND_DRAFT" in
    draft/true|ready/false) echo "pr=$FOUND" ;;
    draft/false) die 3 "PR #$FOUND is already published — not reverting" ;;
    ready/true)  ado_publish "$FOUND"; echo "pr=$FOUND" ;;
    *) die 4 "az repos pr list gave no draft flag for PR #$FOUND" ;;
  esac
}

# The description the reviewers read: within the cap, and never a secret value.
check_body() {
  local n
  [ -r "$1" ] || die 2 "--body-file '$1' is not readable"
  n="$(LC_ALL=en_US.UTF-8 wc -m < "$1" | tr -d ' ')"
  [ "$n" -le 4000 ] || die 2 "the PR body has $n characters — Azure DevOps keeps 4000; trim prose, never the checklist"
  ! grep -Eiq '^[[:space:]]*[A-Za-z0-9_]*(KEY|TOKEN|SECRET|PASSWORD|PASSWD)[A-Za-z0-9_]*[[:space:]]*[=:][[:space:]]*[^[:space:]]' "$1" \
    || die 2 "the PR body carries a secret-like NAME=value line — remove it"
}

op_create() {  # op_create draft|ready <head> <base> <title> <body file>
  local mode="$1" head="$2" base="$3" title="$4" bf="$5" args
  check_body "$bf"
  ado_find_open "$head" "$base"
  if [ -n "$FOUND" ]; then settle_found "$mode"; return 0; fi
  args=(repos pr create --org "$ADO_ORG_URL" --project "$ADO_PROJECT" --repository "$ADO_REPO"
    --source-branch "$head" --target-branch "$base" --title "$title" --description "@$bf" -o json)
  [ "$mode" != draft ] || args+=(--draft true)
  # Deliberately ignored: the truth is the list after it.
  azc "${args[@]}" > "$TMP/created" 2>&1 || true
  ado_find_open "$head" "$base"
  [ -n "$FOUND" ] || { sed 's/^/  | /' "$TMP/created" >&2
    die 4 "az repos pr create left no active PR for $head → $base — recoverable"; }
  settle_found "$mode"
}

# pr_read <pr> → the raw PR JSON in $J. A failed read exits with az's status and no text of its own:
# the callers print what they printed when they called team_pr_json themselves. 2 and 3 (argument
# errors, impossible here) become 1, so a read failure never passes for a coordinate failure or a
# refusal.
J=""
pr_read() {
  local rc=0
  J="$(team_pr_json "$1")" || rc=$?
  [ "$rc" = 0 ] || { case "$rc" in 2|3) rc=1 ;; esac; exit "$rc"; }
}

# The fork rule of the adapter contract, first and on its own text: a fork's PR with the right refs
# must not read as a plain identity match or mismatch.
refuse_fork() {  # refuse_fork <pr>
  ! jq -e '.forkSource != null' <<<"$J" >/dev/null \
    || die 3 "PR #$1 is from a fork ($(jq -r '.forkSource.repository.name // "?"' <<<"$J"))"
}

# The common state document; `draft` keeps a missing flag as null, never false.
state_doc() {
  jq -c '{id: .pullRequestId,
    status: (if (.status | IN("active", "completed", "abandoned")) then .status else "unknown" end),
    draft: .isDraft,
    repo: (.forkSource.repository.name // .repository.name // ""),
    source_ref: (.sourceRefName // ""), target_ref: (.targetRefName // ""),
    source_sha: (.lastMergeSourceCommit.commitId // ""),
    host_merge: {status: (.mergeStatus // "notSet"),
                 settled: ((.mergeStatus // "notSet") | IN("queued", "notSet") | not),
                 source_sha: (.lastMergeSourceCommit.commitId // ""),
                 target_sha: (.lastMergeTargetCommit.commitId // ""),
                 commit: (.lastMergeCommit.commitId // "")}}' <<<"$J" \
    || die 4 "the state of PR #$1 is not parseable"
}

MODE=""; HEAD=""; BASE=""; TITLE=""; BODY_FILE=""; IDENT=""; IDENT_S=""; IDENT_T=""; POS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --draft)     MODE=draft; shift ;;
    --ready)     MODE=ready; shift ;;
    --head)      HEAD="${2:-}"; shift 2 || die 2 "--head needs a branch" ;;
    --base)      BASE="${2:-}"; shift 2 || die 2 "--base needs a branch" ;;
    --title)     TITLE="${2:-}"; shift 2 || die 2 "--title needs a value" ;;
    --body-file) BODY_FILE="${2:-}"; shift 2 || die 2 "--body-file needs a path" ;;
    --identity)  IDENT=1; IDENT_S="${2:-}"; IDENT_T="${3:-}"
                 shift 3 || die 2 "--identity needs <source> <target>" ;;
    -*)          die 2 "unknown option '$1'" ;;
    *)           POS+=("$1"); shift ;;
  esac
done
[ -z "$IDENT" ] || [ "$op" = state ] || die 2 "unknown option '--identity'"
set -- ${POS[@]+"${POS[@]}"}

case "$op" in
  create)
    [ $# -eq 0 ] || die 2 "create takes no positional arguments"
    [ -n "$MODE" ] || die 2 "create needs --draft or --ready"
    [ -n "$HEAD" ] || die 2 "create needs --head <branch>"
    [ -n "$BASE" ] || die 2 "create needs --base <branch>"
    [ -n "$TITLE" ] || die 2 "create needs --title <t>"
    [ -n "$BODY_FILE" ] || die 2 "create needs --body-file <f>"
    op_create "$MODE" "$HEAD" "$BASE" "$TITLE" "$BODY_FILE" ;;
  publish)
    [ $# -eq 1 ] || die 2 "usage: publish <pr>"
    norm_pr "$1"; ado_publish "$1"; echo "pr=$1" ;;
  by-branch)
    [ $# -eq 1 ] && [ -n "$1" ] || die 2 "usage: by-branch <branch>"
    azc repos pr list --org "$ADO_ORG_URL" --project "$ADO_PROJECT" --repository "$ADO_REPO" \
      --source-branch "$1" --status all -o json > "$TMP/list.json" 2>"$TMP/err" \
      || { sed 's/^/  | /' "$TMP/err" >&2; die 4 "az repos pr list for $1 failed — recoverable"; }
    ids="$(jq -r --arg r "$ADO_REPO" --arg h "refs/heads/$1" '[.[] | select(.repository.name == $r
      and .sourceRefName == $h) | .pullRequestId | tostring] | join(" ")' "$TMP/list.json")" \
      || die 4 "the PR list for $1 is not parseable"
    echo "${ids:-none}" ;;
  state)
    [ $# -eq 1 ] || die 2 "usage: state <pr> [--identity <source> <target>]"
    norm_pr "$1"; team_ado_coords || exit 2
    pr_read "$1"
    if [ -n "$IDENT" ]; then
      refuse_fork "$1"
      team_pr_identity "$J" "$IDENT_S" "$IDENT_T" || exit 3
    fi
    state_doc "$1" ;;
  identity)
    [ $# -eq 3 ] || die 2 "usage: identity <pr> <source branch> <target branch>"
    norm_pr "$1"; team_ado_coords || exit 2
    pr_read "$1"
    refuse_fork "$1"
    team_pr_identity "$J" "$2" "$3" || die 3 "PR #$1 identity mismatch" ;;
  url)
    team_ado_coords || exit 2
    printf '%s\n' "$ADO_ORG_URL" ;;
esac
