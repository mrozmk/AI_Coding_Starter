#!/usr/bin/env bash
# Project values for the team harness, read from `.claude/project-profile.json` → `teams`.
# Sourced, never executed; the caller sets `set -euo pipefail`.
# Bash 3.2 compatible (macOS /bin/bash): no mapfile, no associative arrays.
#
# The profile carries VALUES (tracker, trunk, tools, gates, clone parent, provider blocks) and the
# refusals that must come before any side effect: `team_profile_require_supported` refuses what has
# no merge path at all and binds origin to the provider block (github, gitlab, bitbucket), and
# `team_profile_preflight` names gitlab's host-tool problems (glab, its endpoint and login, the
# certificate) — both before the first clone, tmux or team.json. Provider BEHAVIOUR lives
# elsewhere: tracker behaviour is `team-tracker.sh` (github/none; jira stays on the session's MCP),
# PR behaviour is the adapter `team-pr-<provider>.sh` behind the dispatcher `team-pr.sh`.
#
# Values are read with `jq -r` only: the profile is never `eval`ed or sourced.

team_profile_die() { echo "error: $*" >&2; exit 2; }

# The effective github block, as one jq expression for every reader (profile, base checks, prompts):
# `teams.github` when present, else the top-level `github` that the single-session path also uses.
TEAM_GH_BLOCK='(.teams.github // .github // {})'

# The effective gitlab block, the same rule: `teams.gitlab` when present, else the top-level `gitlab`
# that /setup:start writes — the whole block wins, never a per-field merge.
TEAM_GL_BLOCK='(.teams.gitlab // .gitlab // {})'
# The one address normalisation (loader, base check, /setup:start's profile write): host lower-cased,
# a port equal to its scheme's default folded to null; a non-object never equals an address.
TEAM_GL_WEB_NORM='def gl_web_norm: if type == "object" then {scheme: .scheme, host: (.host | if type == "string" then ascii_downcase else . end), port: (if .port == null or (.scheme == "https" and .port == 443) or (.scheme == "http" and .port == 80) then null else .port end)} else {not_an_address: .} end;'
# True unless a GitLab platform's recorded git_web names another address than the block's web.
TEAM_GL_WEB_CHECK="$TEAM_GL_WEB_NORM"' if .git_host == "gitlab" and .git_web != null then ((.git_web | gl_web_norm) == ('"$TEAM_GL_BLOCK"'.web | gl_web_norm)) else true end'

# The effective bitbucket block, the same rule: `teams.bitbucket` when present, else the top-level
# `bitbucket` — the whole block wins, never a per-field merge.
TEAM_BB_BLOCK='(.teams.bitbucket // .bitbucket // {})'

# Usage: team_profile_gh_req <file> <jq path> <field> [regex] [why] [block] → value in
# $TEAM_PROFILE_GH_V. `block` is the name the refusal shows (default `teams.github`).
# A global, not stdout: `$(…)` would run team_profile_die in a subshell and the caller would sail
# on with an empty value. Missing block, empty field and bad format are the same refusal.
# `why` names the setting that made the field required: `repo` is also required by pr_provider=github
# on its own (a live rig runs tracker=none + pr_provider=github), and pointing at the tracker there
# would send the reader to a setting they never touched.
team_profile_gh_req() {
  local f="$1" path="$2" field="$3" re="${4:-}" why="${5:-tracker=github}" blk="${6:-teams.github}"
  TEAM_PROFILE_GH_V="$(jq -r "$path | if . == null then \"\" else tostring end" "$f" \
    2>/dev/null || true)"
  [ -n "$TEAM_PROFILE_GH_V" ] \
    || team_profile_die "$blk.$field is required for $why"
  if [ -n "$re" ]; then
    [[ "$TEAM_PROFILE_GH_V" =~ $re ]] \
      || team_profile_die "$blk.$field is required for $why"
  fi
}

# Usage: team_profile_gh_project <file> <block jq expr> <block name> <why> — the six Project fields,
# in this order, into TEAM_GH_PROJECT_* / TEAM_GH_STATUS_*; the first missing one is the refusal.
team_profile_gh_project() {
  local f="$1" b="$2" n="$3" why="$4"
  team_profile_gh_req "$f" "$b.project_owner" project_owner '' "$why" "$n"
  TEAM_GH_PROJECT_OWNER="$TEAM_PROFILE_GH_V"
  team_profile_gh_req "$f" "$b.project_number" project_number '^[0-9]+$' "$why" "$n"
  TEAM_GH_PROJECT_NUMBER="$TEAM_PROFILE_GH_V"
  team_profile_gh_req "$f" "$b.project_id" project_id '' "$why" "$n"
  TEAM_GH_PROJECT_ID="$TEAM_PROFILE_GH_V"
  team_profile_gh_req "$f" "$b.status_field_id" status_field_id '' "$why" "$n"
  TEAM_GH_STATUS_FIELD_ID="$TEAM_PROFILE_GH_V"
  team_profile_gh_req "$f" "$b.status_options.started" status_options.started '' "$why" "$n"
  TEAM_GH_STATUS_STARTED="$TEAM_PROFILE_GH_V"
  team_profile_gh_req "$f" "$b.status_options.delivered" status_options.delivered '' "$why" "$n"
  TEAM_GH_STATUS_DELIVERED="$TEAM_PROFILE_GH_V"
}

# Usage: team_profile_int <file> <key under teams.teamlead> <default> <min> → $TEAM_PROFILE_INT_V.
# A global for the same reason as team_profile_gh_req: a die inside `$(…)` would not stop the caller.
team_profile_int() {
  local f="$1" key="$2" def="$3" min="$4"
  TEAM_PROFILE_INT_V="$(jq -r --arg k "$key" 'getpath(["teams", "teamlead"] + ($k | split(".")))
    | if . == null then "" else tostring end' "$f" 2>/dev/null || echo '!')"
  TEAM_PROFILE_INT_V="${TEAM_PROFILE_INT_V:-$def}"
  if ! [[ "$TEAM_PROFILE_INT_V" =~ ^[0-9]+$ ]] || [ "$TEAM_PROFILE_INT_V" -lt "$min" ]; then
    if [ "$min" -gt 0 ]; then
      team_profile_die "teams.teamlead.$key=$TEAM_PROFILE_INT_V must be a positive integer"
    fi
    team_profile_die "teams.teamlead.$key=$TEAM_PROFILE_INT_V must be a non-negative integer"
  fi
}

# `~` or `~/…` prefix → $HOME; every other value is verbatim (paths may contain spaces).
team_profile_expand() { printf '%s' "${1/#\~/$HOME}"; }

# Usage: team_pr_adapter <provider> → the adapter path on stdout. A provider is the suffix of a
# `team-pr-<provider>.sh` beside this file whose line 2 is `# team-pr-adapter: <provider>`; anything
# else (none included) is refused with exit 2, naming none and every marked adapter.
team_pr_adapter() {
  local p="${1:-}" d f m list=none
  d="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  if [[ "$p" =~ ^[a-z][a-z0-9-]*$ ]] && [ "$p" != none ]; then
    f="$d/team-pr-$p.sh"
    if [ -f "$f" ] && [ "$(sed -n 2p "$f")" = "# team-pr-adapter: $p" ]; then echo "$f"; return 0; fi
  fi
  for f in "$d"/team-pr-*.sh; do
    [ -f "$f" ] || continue
    m="$(sed -n 2p "$f")"
    case "$m" in "# team-pr-adapter: "*) list="$list|${m#\# team-pr-adapter: }" ;; esac
  done
  team_profile_die "teams.pr_provider=${p:-<missing>} must be $list"
}

# Usage: team_profile_gl_coords <file> — the block's address and project (web, project) into
# TEAM_GL_SCHEME/HOST/PORT/WEB/PROJECT; the field rules of the loader, also run by /setup:teams'
# project-id block on its proposed values. A missing or malformed field dies 2, naming it.
team_profile_gl_coords() {
  local f="$1" v why='pr_provider=gitlab' blk=teams.gitlab
  team_profile_gh_req "$f" "$TEAM_GL_BLOCK.web.scheme" web.scheme '^https$' "$why (https)" "$blk"
  TEAM_GL_SCHEME="$TEAM_PROFILE_GH_V"
  team_profile_gh_req "$f" "$TEAM_GL_BLOCK.web.host" web.host \
    '^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$' "$why" "$blk"
  TEAM_GL_HOST="$(printf '%s' "$TEAM_PROFILE_GH_V" | tr '[:upper:]' '[:lower:]')"
  v="$(jq -r "$TEAM_GL_BLOCK.web.port | if . == null then \"null\"
    elif type == \"number\" and . == floor and . >= 1 and . <= 65535 then tostring else \"!\" end" \
    "$f" 2>/dev/null || echo '!')"
  [ "$v" != '!' ] || team_profile_die "$blk.web.port must be null or 1-65535"
  TEAM_GL_PORT=""; [ "$v" = null ] || TEAM_GL_PORT="$v"
  team_profile_gh_req "$f" "$TEAM_GL_BLOCK.project" project \
    '^[A-Za-z0-9_.][A-Za-z0-9_.-]*(/[A-Za-z0-9_.][A-Za-z0-9_.-]*)+$' "$why" "$blk"
  case "$TEAM_PROFILE_GH_V" in *.git) team_profile_die "$blk.project is required for $why" ;; esac
  TEAM_GL_PROJECT="$TEAM_PROFILE_GH_V"
  TEAM_GL_WEB="https://$TEAM_GL_HOST"
  [ -z "$TEAM_GL_PORT" ] || [ "$TEAM_GL_PORT" = 443 ] || TEAM_GL_WEB="$TEAM_GL_WEB:$TEAM_GL_PORT"
}

# Usage: team_profile_gl_load <file> — the effective gitlab block into TEAM_GL_* (pr_provider=gitlab).
# A missing block, an empty field and a bad format are the same refusal, as for github.
team_profile_gl_load() {
  local f="$1" v why='pr_provider=gitlab' blk=teams.gitlab
  team_profile_gl_coords "$f"
  team_profile_gh_req "$f" "$TEAM_GL_BLOCK.project_id" project_id '^[1-9][0-9]*$' "$why" "$blk"
  TEAM_GL_PROJECT_ID="$TEAM_PROFILE_GH_V"
  v="$(jq -r "$TEAM_GL_BLOCK.merge_mode | if . == null then \"\" else tostring end" "$f" \
    2>/dev/null || true)"
  case "$v" in
    push|host-ff) TEAM_GL_MERGE_MODE="$v" ;;
    *) team_profile_die "$blk.merge_mode=${v:-<missing>} must be push|host-ff" ;;
  esac
  jq -e "$TEAM_GL_WEB_CHECK" "$f" >/dev/null 2>&1 \
    || team_profile_die "$blk.web differs from git_web — the solo commands and the team layer would use two addresses"
}

# Usage: team_profile_bb_coords <file> — the block's workspace and repo into TEAM_BB_WORKSPACE /
# TEAM_BB_REPO, lower-cased (Bitbucket slugs compare case-insensitively); the loader's field rules,
# also run by /setup:teams' uuid block on its proposed values.
team_profile_bb_coords() {
  local f="$1" k why='pr_provider=bitbucket' blk=teams.bitbucket
  for k in workspace repo; do
    team_profile_gh_req "$f" "$TEAM_BB_BLOCK.$k" "$k" '^[A-Za-z0-9_.-]+$' "$why" "$blk"
    case "$TEAM_PROFILE_GH_V" in *.git) team_profile_die "$blk.$k is required for $why" ;; esac
    TEAM_PROFILE_GH_V="$(printf '%s' "$TEAM_PROFILE_GH_V" | tr '[:upper:]' '[:lower:]')"
    if [ "$k" = workspace ]; then TEAM_BB_WORKSPACE="$TEAM_PROFILE_GH_V"; else TEAM_BB_REPO="$TEAM_PROFILE_GH_V"; fi
  done
}

# Usage: team_profile_bb_load <file> — the effective bitbucket block into TEAM_BB_* (pr_provider=
# bitbucket). The recorded repository uuid guards a slug reused by another repository.
team_profile_bb_load() {
  local f="$1" v
  team_profile_bb_coords "$f"
  team_profile_gh_req "$f" "$TEAM_BB_BLOCK.repository_uuid" repository_uuid \
    '^\{[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\}$' pr_provider=bitbucket teams.bitbucket
  TEAM_BB_UUID="$TEAM_PROFILE_GH_V"
  v="$(jq -r '.teams.starter_root // "" | tostring' "$f" 2>/dev/null || true)"
  [ -z "$v" ] || team_profile_die "teams.starter_root is not supported with pr_provider=bitbucket — team merges on Bitbucket are closed (#496) and the starter lander has no closed-merge gate"
}

# Usage: team_profile_load [root] — parse + validate the `teams` block once per process.
team_profile_load() {
  [ -z "${TEAM_PROFILE_LOADED:-}" ] || return 0
  local root f v
  root="${1:-$(git rev-parse --show-toplevel)}"
  f="$root/.claude/project-profile.json"
  [ -f "$f" ] || team_profile_die "no teams profile — run /setup:teams"
  jq -e '.teams | type == "object"' "$f" >/dev/null 2>&1 \
    || team_profile_die "no teams profile — run /setup:teams"

  TEAM_TRACKER="$(jq -r '.teams.tracker // empty' "$f" 2>/dev/null || true)"
  case "$TEAM_TRACKER" in
    # Jira key = backlog-check.mjs JIRA_ISSUE_KEY_SOURCE ([A-Z][A-Z0-9_]*-\d+), #478
    jira)   TEAM_KEY_REGEX='^[A-Z][A-Z0-9_]*-[0-9]+$' ;;
    github) TEAM_KEY_REGEX='^[0-9]+$' ;;
    none)   TEAM_KEY_REGEX='^L[0-9]+$' ;;
    *) team_profile_die "teams.tracker=${TEAM_TRACKER:-<missing>} must be jira|github|none" ;;
  esac

  TEAM_PR_PROVIDER="$(jq -r '.teams.pr_provider // empty' "$f" 2>/dev/null || true)"
  # Not in $( ): the resolver's exit 2 must end the caller.
  [ "$TEAM_PR_PROVIDER" = none ] || team_pr_adapter "$TEAM_PR_PROVIDER" >/dev/null

  TEAM_GATES="$(jq -r '.teams.gates // empty' "$f" 2>/dev/null || true)"
  case "$TEAM_GATES" in
    auto|manual-mql5) ;;
    *) team_profile_die "teams.gates=${TEAM_GATES:-<missing>} must be auto|manual-mql5" ;;
  esac

  TEAM_TRUNK="$(jq -r '.teams.trunk // empty' "$f" 2>/dev/null || true)"
  [ -n "$TEAM_TRUNK" ] || team_profile_die "teams.trunk is required"

  TEAM_BUILD_CHECK="$(jq -r '.teams.build_check // empty' "$f" 2>/dev/null || true)"
  [ -n "$TEAM_BUILD_CHECK" ] || team_profile_die "teams.build_check is required"

  # A script path (run as `bash <path>`) or the literal `none` (the gate step is skipped).
  v="$(jq -r '.teams.test_gate // empty' "$f" 2>/dev/null || true)"
  [ -n "$v" ] || team_profile_die "teams.test_gate is required (a path or none)"
  if [ "$v" = none ]; then
    TEAM_TEST_GATE=none          # a sentinel, never a file — no expansion
  else
    TEAM_TEST_GATE="$(team_profile_expand "$v")"
  fi

  # `// empty` would swallow a legitimate `false` — jq treats it as an empty alternative.
  v="$(jq -r '.teams.env_file_required | if . == null then "" else tostring end' "$f" \
    2>/dev/null || true)"
  case "$v" in
    true|false) TEAM_ENV_REQUIRED="$v" ;;
    *) team_profile_die "teams.env_file_required=${v:-<missing>} must be true|false" ;;
  esac

  # Optional: absent → clones are siblings of the repo (today's behaviour).
  v="$(jq -r '.teams.clone_parent // empty' "$f" 2>/dev/null || true)"
  TEAM_CLONE_PARENT="$(team_profile_expand "$v")"

  # Optional clone-directory template; absent → `<repo dir>-{team}`, today's behaviour. The team
  # placeholder must END the template and be the only one: the clone glob is a PREFIX
  # (team_clone_dirs, the collision scan in team_ticket_checks), so anything after the team name
  # would make every clone invisible to its own harness.
  v="$(jq -r '.teams.clone_name // empty' "$f" 2>/dev/null || true)"
  if [ -z "$v" ]; then
    TEAM_CLONE_NAME="$(basename "$root")-{team}"
  else
    case "$v" in
      *'{team}'|*'{Team}') ;;
      *) team_profile_die "teams.clone_name=$v must end with {team} or {Team} (no '/')" ;;
    esac
    # The prefix left once the trailing placeholder is gone: non-empty, no second placeholder,
    # no path separator.
    case "${v%\{[tT]eam\}}" in
      ''|*'{team}'*|*'{Team}'*|*/*)
        team_profile_die "teams.clone_name=$v must end with {team} or {Team} (no '/')" ;;
    esac
    TEAM_CLONE_NAME="$v"
  fi

  # The per-run TeamLead's keys (always read: the lead runs in every brainstorm and quick run).
  # The old switch: absent or true is a no-op, false names the removal.
  v="$(jq -r '.teams.teamlead.enabled | if . == null then "true" else tostring end' "$f" \
    2>/dev/null || true)"
  case "$v" in
    true) ;;
    false) team_profile_die "teams.teamlead.enabled was removed — the global TeamLead is retired; the per-run TeamLead is always on in brainstorm and quick mode. Delete the key." ;;
    *) team_profile_die "teams.teamlead.enabled=${v:-<invalid>} — the key was removed. Delete it." ;;
  esac
  team_profile_int "$f" revise_limit 3 1; TEAM_LEAD_REVISE_LIMIT="$TEAM_PROFILE_INT_V"
  team_profile_int "$f" rework_budget.brainstorm 2 0
  TEAM_LEAD_BUDGET_BRAINSTORM="$TEAM_PROFILE_INT_V"
  team_profile_int "$f" rework_budget.quick 1 0; TEAM_LEAD_BUDGET_QUICK="$TEAM_PROFILE_INT_V"
  # Rule-group tokens only the Operator decides; absent = the two default groups.
  TEAM_LEAD_HUMAN_ONLY="$(jq -r '.teams.teamlead.human_only
    | if . == null then "settings-profiles\nprod-ask"
      elif type == "array" and length > 0 and all(.[]; type == "string" and length > 0)
      then join("\n") else "!" end' "$f" 2>/dev/null || echo '!')"
  [ "$TEAM_LEAD_HUMAN_ONLY" != '!' ] \
    || team_profile_die "teams.teamlead.human_only must be a non-empty list of rule-group names"
  # The per-run launcher's model/effort (teams.sessions.TeamLead, a standing:false role in
  # roles-lib.sh; its defaults here are the per-run ones).
  TEAM_LEAD_MODEL="$(jq -r '.teams.sessions.TeamLead.model // empty | strings' "$f" \
    2>/dev/null || true)"
  TEAM_LEAD_MODEL="${TEAM_LEAD_MODEL:-fable}"
  [[ "$TEAM_LEAD_MODEL" =~ ^[A-Za-z0-9][A-Za-z0-9._:-]{0,63}(\[[0-9a-z]+\])?$ ]] \
    || team_profile_die "teams.sessions.TeamLead.model=$TEAM_LEAD_MODEL is not a model name"
  TEAM_LEAD_EFFORT="$(jq -r '.teams.sessions.TeamLead.effort // empty | strings' "$f" \
    2>/dev/null || true)"
  TEAM_LEAD_EFFORT="${TEAM_LEAD_EFFORT:-medium}"
  case "$TEAM_LEAD_EFFORT" in
    low|medium|high|xhigh|max) ;;
    *) team_profile_die \
      "teams.sessions.TeamLead.effort=$TEAM_LEAD_EFFORT must be low|medium|high|xhigh|max" ;;
  esac

  # Bash 3.2: no mapfile — read the jq lines into the array by hand.
  TEAM_BRANCH_TYPES=()
  while IFS= read -r v; do [ -z "$v" ] || TEAM_BRANCH_TYPES+=("$v"); done \
    < <(jq -r '.teams.branch_types[]? // empty' "$f" 2>/dev/null)
  [ ${#TEAM_BRANCH_TYPES[@]} -gt 0 ] || team_profile_die "teams.branch_types must not be empty"

  TEAM_REQUIRED_TOOLS=()
  while IFS= read -r v; do [ -z "$v" ] || TEAM_REQUIRED_TOOLS+=("$v"); done \
    < <(jq -r '.teams.required_tools[]? // empty' "$f" 2>/dev/null)
  [ ${#TEAM_REQUIRED_TOOLS[@]} -gt 0 ] || team_profile_die "teams.required_tools must not be empty"

  # May be empty: a project that seeds nothing into its clones.
  TEAM_SEED_FILES=()
  while IFS= read -r v; do [ -z "$v" ] || TEAM_SEED_FILES+=("$v"); done \
    < <(jq -r '.teams.seed_files[]? // empty' "$f" 2>/dev/null)

  # The github block: `teams.github`, else the top-level `github` (TEAM_GH_BLOCK — the whole block
  # wins, never a per-field merge). `repo` is required by EITHER tracker=github (the issue/project board)
  # or pr_provider=github (the PR layer) — the live rig combines tracker=none with pr_provider=github.
  # The Project fields stay tracker-only: a PR provider never writes a board. Always initialized —
  # the callers run under `set -u`.
  TEAM_GH_REPO=""; TEAM_GH_PROJECT_OWNER=""; TEAM_GH_PROJECT_NUMBER=""
  TEAM_GH_PROJECT_ID=""; TEAM_GH_STATUS_FIELD_ID=""
  TEAM_GH_STATUS_STARTED=""; TEAM_GH_STATUS_DELIVERED=""
  TEAM_PROFILE_GH_V=""
  if [ "$TEAM_TRACKER" = github ] || [ "$TEAM_PR_PROVIDER" = github ]; then
    if [ "$TEAM_TRACKER" = github ]; then
      team_profile_gh_req "$f" "$TEAM_GH_BLOCK"'.repo' repo '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$'
    else
      team_profile_gh_req "$f" "$TEAM_GH_BLOCK"'.repo' repo \
        '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' 'pr_provider=github'
    fi
    TEAM_GH_REPO="$TEAM_PROFILE_GH_V"
  fi
  [ "$TEAM_TRACKER" != github ] || team_profile_gh_project "$f" "$TEAM_GH_BLOCK" teams.github tracker=github

  # The gitlab block is read only for pr_provider=gitlab; always initialized for `set -u` callers.
  TEAM_GL_SCHEME=""; TEAM_GL_HOST=""; TEAM_GL_PORT=""; TEAM_GL_WEB=""; TEAM_GL_PROJECT=""
  TEAM_GL_PROJECT_ID=""; TEAM_GL_MERGE_MODE=""; TEAM_GL_ORIGIN=""
  [ "$TEAM_PR_PROVIDER" != gitlab ] || team_profile_gl_load "$f"

  # The bitbucket block, the same way.
  TEAM_BB_WORKSPACE=""; TEAM_BB_REPO=""; TEAM_BB_UUID=""; TEAM_BB_ORIGIN=""
  [ "$TEAM_PR_PROVIDER" != bitbucket ] || team_profile_bb_load "$f"

  TEAM_PROFILE_LOADED=1
}

# Usage: team_tracker_profile_load [root] — what `team-tracker.sh` needs, for a project with OR
# without teams. A `teams` block → team_profile_load, full validation, unchanged. None → only the
# top-level `tracker` (jira|github|none, missing = none) and, for github, the top-level `github`
# block: `repo` required; the Project fields all present (validated) or all absent (no Project).
# Its own flag: TEAM_PROFILE_LOADED means "the whole teams block was validated", and setting it
# here would let a later team_profile_load skip that.
team_tracker_profile_load() {
  [ -z "${TEAM_TRACKER_PROFILE_LOADED:-}" ] || return 0
  local root f n
  root="${1:-$(git rev-parse --show-toplevel)}"
  f="$root/.claude/project-profile.json"
  if [ -f "$f" ] && jq -e '.teams | type == "object"' "$f" >/dev/null 2>&1; then
    team_profile_load "$root"
    TEAM_TRACKER_TEAMS=1; TEAM_TRACKER_PROFILE_LOADED=1
    return 0
  fi
  TEAM_TRACKER_TEAMS=""
  TEAM_TRACKER="$( [ ! -f "$f" ] || jq -r '.tracker // empty' "$f" 2>/dev/null || true)"
  case "${TEAM_TRACKER:=none}" in
    # Jira key = backlog-check.mjs JIRA_ISSUE_KEY_SOURCE ([A-Z][A-Z0-9_]*-\d+), #478
    jira)   TEAM_KEY_REGEX='^[A-Z][A-Z0-9_]*-[0-9]+$' ;;
    github) TEAM_KEY_REGEX='^[0-9]+$' ;;
    none)   TEAM_KEY_REGEX='^L[0-9]+$' ;;
    *) team_profile_die "tracker=$TEAM_TRACKER must be jira|github|none" ;;
  esac
  TEAM_GH_REPO=""; TEAM_GH_PROJECT_OWNER=""; TEAM_GH_PROJECT_NUMBER=""
  TEAM_GH_PROJECT_ID=""; TEAM_GH_STATUS_FIELD_ID=""
  TEAM_GH_STATUS_STARTED=""; TEAM_GH_STATUS_DELIVERED=""
  if [ "$TEAM_TRACKER" = github ]; then
    team_profile_gh_req "$f" '.github.repo' repo '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' \
      tracker=github github
    TEAM_GH_REPO="$TEAM_PROFILE_GH_V"
    n="$(jq -r '[.github.project_owner, .github.project_number, .github.project_id,
                 .github.status_field_id, .github.status_options.started,
                 .github.status_options.delivered] | map(select(. != null and . != "")) | length' \
      "$f" 2>/dev/null || echo 0)"
    if [ "$n" != 0 ]; then
      # A partial Project is a typo, not "no Project": refuse it, naming the first missing field.
      team_profile_gh_project "$f" '.github' github 'a github Project'
    fi
  fi
  TEAM_TRACKER_PROFILE_LOADED=1
}

# Usage: team_cost_key <root> <short key> — the key cost records are bound to. The short key stays
# in the branch and team.json; costs need one that is unique across projects (same `#4` elsewhere).
team_cost_key() {
  local root="$1" key="$2"
  [ -n "${TEAM_PROFILE_LOADED:-}" ] || team_profile_load "$root"
  case "$TEAM_TRACKER" in
    github) printf '%s#%s' "$TEAM_GH_REPO" "$key" ;;
    none)   # `-` LAST in the tr set: `.-\n` would be a reversed range and tr would fail.
            printf '%s:%s' "$(printf '%s' "$(basename "$root")" | tr -c 'A-Za-z0-9_.-' '-')" "$key" ;;
    *)      printf '%s' "$key" ;;
  esac
}

# Usage: team_claude_home <repo root> → the Claude config dir this project's sessions run on: the
# first value line of <root>/.claude/claude-profile (`~/` → $HOME), else the caller's
# CLAUDE_CONFIG_DIR (empty = Claude's default). A declared dir that does not resolve → message, rc 1.
# Launchers pass it per session: a tmux session inherits the server's environment, which may be
# another project's.
team_claude_home() {
  local want real
  want="$(sed -n '/^[[:space:]]*$/d; /^#/d; p; q' "$1/.claude/claude-profile" 2>/dev/null || true)"
  if [ -z "$want" ]; then printf '%s' "${CLAUDE_CONFIG_DIR:-}"; return 0; fi
  case "$want" in "~/"*) want="$HOME/${want#\~/}" ;; esac
  real="$(cd "$want" 2>/dev/null && pwd -P || true)"
  if [ -z "$real" ]; then
    echo "error: Claude profile $want from .claude/claude-profile does not resolve — no session launched"
    return 1
  fi
  printf '%s' "$real"
}

# Usage: team_gh_origin_require [root] → the origin's owner/repo in $TEAM_GH_ORIGIN.
# The ONE parser of the origin URL, shared with `team-pr.sh coords`: if these two disagree, a team
# clones, runs, and only at PR time finds out its origin is not the repo the profile names. Globals,
# not stdout: `$(…)` would run team_profile_die in a subshell and the caller would sail on.
TEAM_GH_ORIGIN=""
team_gh_origin_require() {
  local root="${1:-}" url o
  if [ -n "$root" ]; then url="$(git -C "$root" remote get-url origin 2>/dev/null || true)"
  else url="$(git remote get-url origin 2>/dev/null || true)"; fi
  url="${url%.git}"
  case "$url" in
    https://github.com/*)   o="${url#https://github.com/}" ;;
    https://*@github.com/*) o="${url#*@github.com/}" ;;
    git@github.com:*)       o="${url#git@github.com:}" ;;
    ssh://git@github.com/*) o="${url#ssh://git@github.com/}" ;;
    *) team_profile_die "origin is not a github.com repo" ;;
  esac
  [[ "$o" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] \
    || team_profile_die "origin is not a github.com repo"
  [ "$o" = "$TEAM_GH_REPO" ] \
    || team_profile_die "origin $o is not teams.github.repo $TEAM_GH_REPO"
  TEAM_GH_ORIGIN="$o"
}

# Usage: team_gl_origin_require [root] → "<host>/<project>" in $TEAM_GL_ORIGIN. The fetch URL and
# EVERY push URL must name the block's host and project (`--push` alone returns only the first), read
# with the core parser (git_origin.py, the egress guard's grammar). An SSH port is the SSH daemon's
# and is not compared here; an https URL must use the web's port. URLs are printed only redacted.
team_gl_origin_require() {
  local root="${1:-}" d url urls u rc=0
  local -a g=(git)
  [ -z "$root" ] || g=(git -C "$root")
  d="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  url="$("${g[@]}" remote get-url origin 2>/dev/null || true)"
  [ -n "$url" ] || team_profile_die "origin is not a readable git address"
  urls="$("${g[@]}" remote get-url --push --all origin 2>/dev/null)" || rc=$?
  [ "$rc" = 0 ] && [ -n "$urls" ] || team_profile_die "origin has no readable push URL"
  team_gl_origin_one origin "$url" "$d"
  while IFS= read -r u; do
    [ -z "$u" ] || team_gl_origin_one "origin push URL" "$u" "$d"
  done <<<"$urls"
  TEAM_GL_ORIGIN="$TEAM_GL_HOST/$TEAM_GL_PROJECT"
}

# Usage: team_gl_origin_one <label> <url> <lib dir> — one URL against the block (dies 2 on a mismatch).
team_gl_origin_one() {
  local j fam host port path disp
  j="$(python3 -I "$3/git_origin.py" parse "$2" 2>/dev/null)" \
    || team_profile_die "origin is not a readable git address"
  fam="$(jq -r '.family // ""' <<<"$j")"
  host="$(jq -r '.host // ""' <<<"$j" | tr '[:upper:]' '[:lower:]')"
  port="$(jq -r '.port // "" | tostring' <<<"$j")"
  path="$(jq -r '.path // ""' <<<"$j")"
  disp="$(jq -r '.display // ""' <<<"$j")"
  path="${path#/}"; path="${path#\~/}"
  case "$fam" in ssh|https) ;; *) fam="" ;; esac
  if [ -z "$fam" ] || [ "$host" != "$TEAM_GL_HOST" ] || [ "$path" != "$TEAM_GL_PROJECT" ] \
    || { [ "$fam" = https ] && [ "$port" != "${TEAM_GL_PORT:-443}" ]; }; then
    team_profile_die "$1 $disp is not teams.gitlab $TEAM_GL_HOST/$TEAM_GL_PROJECT"
  fi
}

# Usage: team_bb_addr_key <url> → "<family> <host> <port> <path>" on stdout, empty when unreadable:
# the one address key the adapter's bind, /setup:teams' uuid block and the probe compare. An SSH
# host bitbucket.org reads as ssh.bitbucket.org (the API's clone link may still name the old host);
# a missing port is the family's default; the path lower-cased without `/`, `~/` or `.git`.
team_bb_addr_key() {
  local d
  d="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  python3 -I "$d/git_origin.py" parse "$1" 2>/dev/null \
    | jq -r '(.host // "" | ascii_downcase) as $h
      | [.family, (if .family == "ssh" and $h == "bitbucket.org" then "ssh.bitbucket.org" else $h end),
         (.port // (if .family == "ssh" then 22 elif .family == "https" then 443 else "" end) | tostring),
         (.path // "" | ascii_downcase | sub("^/"; "") | sub("^~/"; "") | sub("\\.git$"; ""))]
      | join(" ")' 2>/dev/null || true
}

# Usage: team_bb_clone_link_problem <repository json> [root] → nothing and rc 0 when origin's fetch
# URL and every push URL have the address key of the API's clone link of their family; else one
# line naming the first that differs (address keys only, never a raw URL) and rc 1.
team_bb_clone_link_problem() {
  local j="$1" u k link
  local -a g=(git)
  [ -z "${2:-}" ] || g=(git -C "$2")
  while IFS= read -r u; do
    [ -n "$u" ] || continue
    k="$(team_bb_addr_key "$u")"
    link="$(jq -r --arg f "${k%% *}" 'first(.links.clone[]? | select(.name == $f) | .href | strings) // ""' \
      "$j" 2>/dev/null || true)"
    if [ -z "$k" ] || [ -z "$link" ] || [ "$k" != "$(team_bb_addr_key "$link")" ]; then
      printf 'origin %s is not the %s clone link of %s/%s (%s)\n' "${k:-?}" "${k%% *}" \
        "$TEAM_BB_WORKSPACE" "$TEAM_BB_REPO" "${link:+$(team_bb_addr_key "$link")}"
      return 1
    fi
  done <<EOF
$("${g[@]}" remote get-url origin 2>/dev/null)
$("${g[@]}" remote get-url --push --all origin 2>/dev/null)
EOF
  return 0
}

# Usage: team_bb_origin_require [root] → "bitbucket.org/<ws>/<repo>" in $TEAM_BB_ORIGIN. The fetch
# URL and EVERY push URL must be https on bitbucket.org (port 443) or ssh on ssh.bitbucket.org (port
# 22) with the block's path, case-insensitive. URLs are printed only redacted.
team_bb_origin_require() {
  local root="${1:-}" d url urls u rc=0
  local -a g=(git)
  [ -z "$root" ] || g=(git -C "$root")
  d="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  url="$("${g[@]}" remote get-url origin 2>/dev/null || true)"
  [ -n "$url" ] || team_profile_die "origin is not a readable git address"
  urls="$("${g[@]}" remote get-url --push --all origin 2>/dev/null)" || rc=$?
  [ "$rc" = 0 ] && [ -n "$urls" ] || team_profile_die "origin has no readable push URL"
  team_bb_origin_one origin "$url" "$d"
  while IFS= read -r u; do
    [ -z "$u" ] || team_bb_origin_one "origin push URL" "$u" "$d"
  done <<<"$urls"
  TEAM_BB_ORIGIN="bitbucket.org/$TEAM_BB_WORKSPACE/$TEAM_BB_REPO"
}

# Usage: team_bb_origin_one <label> <url> <lib dir> — one URL against the block (dies 2 on a mismatch).
team_bb_origin_one() {
  local j fam host port path disp ok=""
  j="$(python3 -I "$3/git_origin.py" parse "$2" 2>/dev/null)" \
    || team_profile_die "origin is not a readable git address"
  fam="$(jq -r '.family // ""' <<<"$j")"
  host="$(jq -r '.host // ""' <<<"$j" | tr '[:upper:]' '[:lower:]')"
  port="$(jq -r '.port // "" | tostring' <<<"$j")"
  path="$(jq -r '.path // ""' <<<"$j" | tr '[:upper:]' '[:lower:]')"
  disp="$(jq -r '.display // ""' <<<"$j")"
  path="${path#/}"; path="${path#\~/}"; path="${path%.git}"
  if [ "$path" = "$TEAM_BB_WORKSPACE/$TEAM_BB_REPO" ]; then
    case "$fam/$host/${port:-default}" in
      https/bitbucket.org/443|https/bitbucket.org/default) ok=1 ;;
      ssh/ssh.bitbucket.org/22|ssh/ssh.bitbucket.org/default) ok=1 ;;
      ssh/bitbucket.org/*) team_profile_die "$1 $disp is not teams.bitbucket bitbucket.org/$TEAM_BB_WORKSPACE/$TEAM_BB_REPO — Bitbucket Cloud serves SSH only on ssh.bitbucket.org since 2026-12-10" ;;
    esac
  fi
  [ -n "$ok" ] || team_profile_die "$1 $disp is not teams.bitbucket bitbucket.org/$TEAM_BB_WORKSPACE/$TEAM_BB_REPO"
}

# Usage: team_bb_cred_load <root> → TEAM_BB_TOKEN / TEAM_BB_EMAIL, never echoed. The team's own
# credential only — never the /pr-comments variables BITBUCKET_TOKEN / BITBUCKET_EMAIL: from the
# environment when BITBUCKET_TEAM_TOKEN is set there, else both from <root>/.env (the last
# occurrence wins, quotes stripped — pr-api.sh's rule, restated; the file is never sourced).
team_bb_cred_load() {
  local env="$1/.env"
  if [ -n "${BITBUCKET_TEAM_TOKEN:-}" ]; then
    TEAM_BB_TOKEN="$BITBUCKET_TEAM_TOKEN"; TEAM_BB_EMAIL="${BITBUCKET_TEAM_EMAIL:-}"
  else
    TEAM_BB_TOKEN=""; TEAM_BB_EMAIL=""
    if [ -f "$env" ]; then
      TEAM_BB_TOKEN="$(grep -E '^BITBUCKET_TEAM_TOKEN=' "$env" 2>/dev/null | tail -1 | cut -d= -f2- | tr -d '"'"'" || true)"
      TEAM_BB_EMAIL="$(grep -E '^BITBUCKET_TEAM_EMAIL=' "$env" 2>/dev/null | tail -1 | cut -d= -f2- | tr -d '"'"'" || true)"
    fi
  fi
  case "$TEAM_BB_TOKEN$TEAM_BB_EMAIL" in
    *$'\r'*|*$'\n'*) TEAM_BB_TOKEN=""; TEAM_BB_EMAIL=""
      team_profile_die "BITBUCKET_TEAM_TOKEN or BITBUCKET_TEAM_EMAIL holds a line break (a CRLF .env?)" ;;
  esac
  [ -n "$TEAM_BB_TOKEN" ] \
    || team_profile_die "BITBUCKET_TEAM_TOKEN not found (environment or .env) — pr_provider=bitbucket needs the team's token"
}

# The curl config for TEAM_BB_TOKEN / TEAM_BB_EMAIL, on stdout: Basic with an email, else Bearer (a
# repository access token). Builtins only — the token never reaches a process argument or a file.
team_bb_curl_cfg() {
  local t="${TEAM_BB_TOKEN//\\/\\\\}" e="${TEAM_BB_EMAIL//\\/\\\\}"
  t="${t//\"/\\\"}"; e="${e//\"/\\\"}"
  if [ -n "$e" ]; then printf 'user = "%s:%s"\n' "$e" "$t"
  else printf 'header = "Authorization: Bearer %s"\n' "$t"; fi
}
# Every Bitbucket request: -q first (no .curlrc), https only, no redirect, the config on stdin.
team_bb_curl() { team_bb_curl_cfg | curl -q -sS --proto =https --max-redirs 0 --connect-timeout 10 --max-time 30 -K - "$@"; }

# A copy of team-lib.sh's pr_timebox: this core file may not source the team-only team-lib.sh.
team_profile_timebox() {  # <secs> <cmd...> → exit 124 on timeout, 128+n when killed by signal n
  perl -e '$t = shift; $p = fork // exit 1;
    if (!$p) { setpgrp(0, 0); exec @ARGV or exit 127 }
    $SIG{ALRM} = sub { kill "KILL", -$p; waitpid $p, 0; exit 124 };
    alarm $t; waitpid $p, 0; exit($? & 127 ? 128 + ($? & 127) : $? >> 8)' "$@"
}

# Usage: team_gl_endpoint_problem → nothing and rc 0 when glab's effective endpoint for the block's
# host is the block's web address over verified https; else one problem line and rc 1. Local reads
# only: a stale config for the same host name could send the token to another instance or port.
# Stricter than gitlab-mr.sh: api_host must be host[:port] as a whole and is never echoed.
team_gl_endpoint_problem() {
  local fix ah ap sf sk h p
  command -v glab >/dev/null 2>&1 || { echo "glab not on PATH — required for pr_provider=gitlab"; return 1; }
  fix="glab auth login --hostname $TEAM_GL_HOST --api-host $TEAM_GL_HOST:${TEAM_GL_PORT:-443} --api-protocol https"
  if ! ah="$(glab config get api_host --host "$TEAM_GL_HOST" 2>/dev/null)" \
    || ! ap="$(glab config get api_protocol --host "$TEAM_GL_HOST" 2>/dev/null)" \
    || ! sf="$(glab config get subfolder --host "$TEAM_GL_HOST" 2>/dev/null)"; then
    echo "cannot read glab's configuration for $TEAM_GL_HOST — run: $fix"; return 1
  fi
  sk="$(glab config get skip_tls_verify --host "$TEAM_GL_HOST" 2>/dev/null || true)"
  if [ -n "${GITLAB_SUBFOLDER:-}" ] || [ -n "$sf" ]; then
    echo "glab has a subfolder for $TEAM_GL_HOST (or GITLAB_SUBFOLDER is set) — $TEAM_GL_WEB is a root origin; run: $fix"
    return 1
  fi
  # Every spelling Go's strconv.ParseBool reads as true (1, t, true in any case), not `true` alone.
  case "$(printf '%s' "$sk" | tr '[:upper:]' '[:lower:]')" in 1|t|true) sk=on ;; *) sk="" ;; esac
  if [ -n "$sk" ] || [ -n "${GLAB_SKIP_TLS_VERIFY:-}" ] || [ -n "${SKIP_TLS_VERIFY:-}" ]; then
    echo "glab skips TLS verification for $TEAM_GL_HOST — set a CA instead: glab config set ca_cert <pem> --host $TEAM_GL_HOST"
    return 1
  fi
  ah="$(printf '%s' "$ah" | tr '[:upper:]' '[:lower:]')"
  ap="$(printf '%s' "$ap" | tr '[:upper:]' '[:lower:]')"
  if [ -z "$ah" ]; then
    h="$TEAM_GL_HOST"; p=443
  elif [[ "$ah" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?(:[0-9]{1,5})?$ ]]; then
    h="${ah%%:*}"
    case "$ah" in *:*) p="${ah##*:}" ;; *) p=443 ;; esac
  else
    echo "glab's api_host for $TEAM_GL_HOST is not a host[:port] — run: $fix"; return 1
  fi
  if [ "$h" != "$TEAM_GL_HOST" ] || [ "$p" != "${TEAM_GL_PORT:-443}" ] \
    || { [ -n "$ap" ] && [ "$ap" != https ]; }; then
    echo "glab is configured for ${ah:-$TEAM_GL_HOST} over ${ap:-https}, not $TEAM_GL_WEB — run: $fix"
    return 1
  fi
}

# Usage: team_profile_preflight [root] — the profile's own start problems, one per line on stdout,
# always rc 0 (github and azure-devops: nothing — their tool checks are their adapters' preflight).
# gitlab: glab on PATH, its endpoint bound to the web address, its login, and a certificate that
# git, glab and curl trust — named before the first git ls-remote of a start.
team_profile_preflight() {
  local root="${1:-}" d out rc url fam list="" glab_cert=""
  if [ -z "${TEAM_PROFILE_LOADED:-}" ]; then team_profile_load ${root:+"$root"}; fi
  case "$TEAM_PR_PROVIDER" in gitlab) ;; *) return 0 ;; esac
  root="${root:-$(git rev-parse --show-toplevel)}"
  d="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  if ! command -v glab >/dev/null 2>&1; then
    echo "glab not on PATH — required for pr_provider=gitlab"
  elif ! out="$(team_gl_endpoint_problem)"; then
    printf '%s\n' "$out"
  else
    rc=0; out="$(team_profile_timebox 15 glab auth status --hostname "$TEAM_GL_HOST" 2>&1)" || rc=$?
    if [ "$rc" != 0 ]; then
      if printf '%s' "$out" | grep -qiE 'x509|certificate'; then
        glab_cert=1
      else
        echo "glab is not logged in to $TEAM_GL_HOST (or cannot reach it) — run: glab auth login --hostname $TEAM_GL_HOST --api-host $TEAM_GL_HOST:${TEAM_GL_PORT:-443} --api-protocol https"
      fi
    fi
  fi
  url="$(git -C "$root" remote get-url origin 2>/dev/null || true)"
  fam=""
  [ -z "$url" ] || fam="$(python3 -I "$d/git_origin.py" parse "$url" 2>/dev/null \
    | jq -r '.family // ""' 2>/dev/null || true)"
  if [ "$fam" = https ]; then
    rc=0
    out="$(team_profile_timebox 15 env GIT_TERMINAL_PROMPT=0 git -C "$root" ls-remote origin HEAD 2>&1 >/dev/null)" || rc=$?
    if [ "$rc" != 0 ] && printf '%s' "$out" \
      | grep -qE 'SSL certificate problem|server certificate verification failed|certificate verify failed'; then
      list="git"
    fi
  fi
  [ -z "$glab_cert" ] || list="${list:+$list, }glab"
  # -q first: no .curlrc, so no configured header and no disabled verification. No token is sent.
  rc=0
  team_profile_timebox 15 curl -q -sS -o /dev/null --max-time 10 "$TEAM_GL_WEB/api/v4/version" \
    >/dev/null 2>&1 || rc=$?
  case "$rc" in 60|77) list="${list:+$list, }curl" ;; esac
  [ -z "$list" ] || echo "the certificate of $TEAM_GL_HOST is not trusted by $list — an internal CA? add it to the system trust store (glab: glab config set ca_cert <pem> --host $TEAM_GL_HOST; git: http.sslCAInfo)"
  return 0
}

# Refuses a profile with no merge path at all — before any side effect.
team_profile_require_supported() {
  [ -n "${TEAM_PROFILE_LOADED:-}" ] || team_profile_load
  # Every tracker runs (jira via MCP, github/none via team-tracker.sh) and every PR provider that has
  # an adapter runs (team_pr_adapter, checked by the load). `none` is a valid profile —
  # the PR layer is off (setup, channel, kit and supervision work) — but every caller of this
  # check publishes or merges a PR, so it is refused here, not halfway through a run.
  case "$TEAM_PR_PROVIDER" in
    azure-devops) ;;
    # Checked HERE, before the clone: a profile pointing at another repo would open the team's PRs
    # somewhere else, and finding that out after the clone/tmux/team.json is already a mess.
    github) team_gh_origin_require ;;
    gitlab) team_gl_origin_require ;;
    bitbucket) team_bb_origin_require ;;
    none) team_profile_die "teams.pr_provider=none: the PR layer is off — team runs, PRs and merges need github, gitlab, bitbucket or azure-devops" ;;
  esac
}

# Usage: team_clone_glob [root] — the `<parent>/<prefix>` every clone path starts with, where
# <prefix> is `teams.clone_name` minus its trailing {team}/{Team} placeholder.
# The caller appends the glob itself: `for d in "$(team_clone_glob "$root")"*/…`.
team_clone_glob() {
  local root parent prefix
  root="${1:-$(git rev-parse --show-toplevel)}"
  team_profile_load "$root"
  if [ -n "${TEAM_CLONE_PARENT:-}" ]; then
    parent="$TEAM_CLONE_PARENT"
  else
    parent="$(dirname "$root")"
  fi
  prefix="${TEAM_CLONE_NAME%\{team\}}"
  prefix="${prefix%\{Team\}}"
  printf '%s' "$parent/$prefix"
}

# Usage: team_clone_dir <team> [root] — the single source of truth for a clone's path.
# A separate, checked assignment: `printf "%s" "$(team_clone_glob …)$team"` would mask the
# resolver's exit status and hand the caller the bare team name as a path.
team_clone_dir() {
  local team="$1" root prefix
  root="${2:-$(git rev-parse --show-toplevel)}"
  # In THIS shell, not only inside the `$(…)` below: the template is read here, and a load that
  # happened in the subshell would leave TEAM_CLONE_NAME unset in the caller (`set -u`).
  team_profile_load "$root"
  prefix="$(team_clone_glob "$root")" || return $?
  [ -n "$prefix" ] || { echo "error: clone path unresolved — no teams profile" >&2; return 2; }
  # `{Team}` capitalizes the first letter — Bash 3.2 has no `${t^}`.
  case "$TEAM_CLONE_NAME" in
    *'{Team}') team="$(printf '%s' "${team%"${team#?}"}" | tr '[:lower:]' '[:upper:]')${team#?}" ;;
  esac
  printf '%s\n' "$prefix$team"
}

# Usage: team_base_ref [root] — the line every new team branch is cut from.
team_base_ref() {
  team_profile_load "${1:-$(git rev-parse --show-toplevel)}"
  printf '%s\n' "origin/$TEAM_TRUNK"
}

# Usage: team_gate_sentence — the test-gate step as a prompt/report sentence, already quoted.
team_gate_sentence() {
  [ -n "${TEAM_PROFILE_LOADED:-}" ] || team_profile_load
  if [ "$TEAM_TEST_GATE" = none ]; then
    printf '%s' "test gate: none — skip"
  else
    # %q, not "%s": double quotes still expand $(…), backticks and $VAR inside the path. The
    # wrapper queues the run behind the machine gate lock; the project gate follows as a comment.
    printf 'bash .claude/lib/test-gate.sh  # runs bash %q under the machine gate lock' \
      "$TEAM_TEST_GATE"
  fi
}
