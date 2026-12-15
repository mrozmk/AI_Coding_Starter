#!/usr/bin/env bash
# The PR delivery resolver (#611) — the ONLY reader of workflow.pr_open, workflow.solo_merge and
# .claude/pr.local.json. /setup:start writes the two keys; /pr-create, /pr-merge, /push and /hot-fix
# ask this script; no command parses them itself.
#
# Usage: bash .claude/lib/pr-delivery.sh [show] [--branch <name>] [--root <dir>]
#        bash .claude/lib/pr-delivery.sh setup --pr-required true|false --pr-commands true|false
#             --provider github|azure-devops|gitlab|bitbucket|bitbucket-dc|other|none [--root <dir>]
#   show   (default) classify the checkout, then resolve each key: the local file when it holds the
#          key, else the project's workflow.<key>, else false
#          → context=solo|team|worker
#            reason=none|role-session|team-clone|anchor <team>|worker-clone
#            pr_required=true|false|unset
#            pr_open=true|false            pr_open_source=project|local|default|team
#            solo_merge=true|false         solo_merge_source=project|local|default|team|worker
#            local_file=absent|valid|ignored
#            path=direct-push|prepare|open|open-merge|merge-deferred|team
#          --branch: the branch the anchors are matched against (default: the checkout's branch).
#          A team context (role session, team clone, anchored branch) reads neither key nor the
#          local file; a worker clone resolves pr_open and forces solo_merge off.
#   setup  whether /setup:start asks Q12/Q13 and what a recorded value does; reads only the project
#          profile, never the local file
#          → applies=yes|no
#            reason=ok|direct-push|pr-commands-off|pr-layer-off|unsupported-host <p>
#            pr_open=ask|keep true|keep false|drop
#            solo_merge=ask|keep true|keep false|drop
#
# The local file (.claude/pr.local.json) is per clone and must be an untracked, ignored regular file
# holding one JSON object with only boolean pr_open / solo_merge members; anything else is refused.
#
# Exit codes: 0 ok · 2 usage, missing jq, an invalid profile or local file — each with an
#   `error: … — repair: …` line on stderr and nothing on stdout.
# Read-only: writes no project file, makes no network call. Bash 3.2 compatible (macOS /bin/bash).
set -uo pipefail

USAGE="usage: pr-delivery.sh [show] [--branch <name>] [--root <dir>] | setup --pr-required true|false --pr-commands true|false --provider <host> [--root <dir>]"
LOCAL_REL=.claude/pr.local.json
LOCAL_REPAIR="fix or delete $LOCAL_REL"

die() { echo "error: $1 — repair: $2" >&2; exit 2; }
usage() { die "$1" "$USAGE"; }

command -v jq > /dev/null 2>&1 || die "jq is not installed" "install jq (brew install jq)"

OP=show
case "${1:-}" in
  show|setup) OP="$1"; shift ;;
  ''|--*) ;;
  *) usage "unknown op '$1'" ;;
esac
BRANCH=""; ROOT_ARG=""; PRQ_ARG=""; PRC_ARG=""; PROV_ARG=""
while [ $# -gt 0 ]; do
  case "$1" in
    --branch|--root|--pr-required|--pr-commands|--provider) [ $# -ge 2 ] || usage "$1 needs a value" ;;
    *) usage "unknown argument '$1'" ;;
  esac
  case "$1" in
    --root) ROOT_ARG="$2" ;;
    --branch) [ "$OP" = show ] || usage "--branch is a show flag"
      BRANCH="$2" ;;
    --pr-required|--pr-commands) [ "$OP" = setup ] || usage "$1 is a setup flag"
      case "$2" in true|false) ;; *) usage "$1 $2 (true or false)" ;; esac
      if [ "$1" = --pr-required ]; then PRQ_ARG="$2"; else PRC_ARG="$2"; fi ;;
    --provider) [ "$OP" = setup ] || usage "--provider is a setup flag"
      case "$2" in github|azure-devops|gitlab|bitbucket|bitbucket-dc|other|none) PROV_ARG="$2" ;;
        *) usage "--provider $2" ;; esac ;;
  esac
  shift 2
done
if [ "$OP" = setup ] && { [ -z "$PRQ_ARG" ] || [ -z "$PRC_ARG" ] || [ -z "$PROV_ARG" ]; }; then
  usage "setup needs --pr-required, --pr-commands and --provider"
fi

if [ -n "$ROOT_ARG" ]; then
  ROOT="$(cd "$ROOT_ARG" 2>/dev/null && pwd -P)" || usage "--root $ROOT_ARG is not a directory"
else
  ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd -P)"
fi

# One snapshot per file: every jq below reads these copies, never the live files.
PSNAP="$(mktemp)"; LSNAP="$(mktemp)"
trap 'rm -f "$PSNAP" "$LSNAP"' EXIT
P="$ROOT/.claude/project-profile.json"
if [ -f "$P" ]; then cp "$P" "$PSNAP" 2>/dev/null || die "$P cannot be read" "fix its permissions"
else printf '{}\n' > "$PSNAP"; fi
PROFILE_OK=0
jq -se 'length == 1 and (.[0] | type == "object")' "$PSNAP" > /dev/null 2>&1 && PROFILE_OK=1
profile_valid() {
  [ "$PROFILE_OK" -eq 1 ] \
    || die ".claude/project-profile.json is not valid JSON (one JSON object expected)" "fix the file, or run /setup:start --rerun"
}
# wf <jq on the workflow object> → its raw output (the workflow read as {} when absent or not an object)
wf() { jq -r "(.workflow | if type == \"object\" then . else {} end) | $1" "$PSNAP"; }
# recorded <key> → true|false when the project records a boolean, else nothing
recorded() { wf "if (.$1 | type) == \"boolean\" then .$1 else empty end"; }

PR_REQUIRED=unset
[ "$PROFILE_OK" -eq 0 ] || PR_REQUIRED="$(wf 'if (.pr_required | type) == "boolean" then .pr_required else "unset" end')"

if [ "$OP" = setup ]; then
  profile_valid
  APPLIES=yes; REASON=ok
  if [ "$PRQ_ARG" = false ]; then REASON=direct-push
  elif [ "$PRC_ARG" = false ]; then REASON=pr-commands-off
  elif [ "$PROV_ARG" = none ]; then REASON=pr-layer-off
  else case "$PROV_ARG" in github|azure-devops|gitlab|bitbucket) ;; *) REASON="unsupported-host $PROV_ARG" ;; esac
  fi
  [ "$REASON" = ok ] || APPLIES=no
  echo "applies=$APPLIES"
  echo "reason=$REASON"
  for k in pr_open solo_merge; do
    if [ "$APPLIES" = no ]; then echo "$k=drop"; continue; fi
    v="$(recorded "$k")"
    if [ -n "$v" ]; then echo "$k=keep $v"; else echo "$k=ask"; fi
  done
  exit 0
fi

# ---- show: classify the checkout first ----
CONTEXT=solo; REASON=none
T="$ROOT/.agents/team"
if [ -e "$T/session.json" ]; then CONTEXT=team; REASON=role-session
elif [ -e "$T/team.json" ]; then CONTEXT=team; REASON=team-clone
else
  [ -n "$BRANCH" ] || BRANCH="$(git -C "$ROOT" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
  if [ -n "$BRANCH" ] && [ -d "$T/anchors" ]; then
    for a in "$T"/anchors/*.json; do
      [ -f "$a" ] || continue
      if [ "$(jq -r '.branch // empty' "$a" 2>/dev/null)" = "$BRANCH" ]; then
        CONTEXT=team; REASON="anchor $(basename "$a" .json)"; break
      fi
    done
  fi
  if [ "$CONTEXT" = solo ]; then
    GD="$(git -C "$ROOT" rev-parse --absolute-git-dir 2>/dev/null || true)"
    if [ -n "$GD" ] && [ -f "$GD/team-worker/provisioned.json" ]; then CONTEXT=worker; REASON=worker-clone; fi
  fi
fi

out() {  # out <pr_open> <source> <solo_merge> <source> <local_file> <path>
  echo "context=$CONTEXT"
  echo "reason=$REASON"
  echo "pr_required=$PR_REQUIRED"
  echo "pr_open=$1"
  echo "pr_open_source=$2"
  echo "solo_merge=$3"
  echo "solo_merge_source=$4"
  echo "local_file=$5"
  echo "path=$6"
  exit 0
}
[ "$CONTEXT" != team ] || out false team false team ignored team

# ---- the project profile, strictly ----
profile_valid
for k in pr_open solo_merge; do
  [ "$(wf "has(\"$k\") and (.$k | type) != \"boolean\"")" = false ] \
    || die "workflow.$k in .claude/project-profile.json must be true or false" "run /setup:start --rerun, or set the key by hand"
done

# ---- the local file, strictly ----
L="$ROOT/$LOCAL_REL"
LOCAL_FILE=absent
if [ -e "$L" ] || [ -L "$L" ]; then
  [ ! -L "$ROOT/.claude" ] || die ".claude is a symbolic link, so $LOCAL_REL is not read" "$LOCAL_REPAIR inside a real .claude directory"
  [ ! -L "$L" ] || die "$LOCAL_REL is a symbolic link" "replace it with a regular file, or delete it"
  [ -f "$L" ] || die "$LOCAL_REL is not a regular file" "$LOCAL_REPAIR"
  if git -C "$ROOT" ls-files --error-unmatch "$LOCAL_REL" > /dev/null 2>&1; then
    die "$LOCAL_REL is tracked by git (it is per clone)" "git rm --cached $LOCAL_REL, commit, keep the file local"
  fi
  git -C "$ROOT" check-ignore -q "$LOCAL_REL" 2>/dev/null \
    || die "$LOCAL_REL is not ignored by git" "add $LOCAL_REL to .gitignore"
  cp "$L" "$LSNAP" 2>/dev/null || die "$LOCAL_REL cannot be read" "fix its permissions"
  if ! jq -se 'length == 1 and (.[0] | type == "object")' "$LSNAP" > /dev/null 2>&1; then
    die "$LOCAL_REL is not one JSON object" "$LOCAL_REPAIR"
  fi
  BADKEY="$(jq -r '.[0] | keys_unsorted | map(select(. != "pr_open" and . != "solo_merge")) | first // empty | tojson' -s "$LSNAP")"
  [ -z "$BADKEY" ] || die "$LOCAL_REL holds the unknown key $BADKEY (only pr_open and solo_merge)" "$LOCAL_REPAIR"
  BADVAL="$(jq -r '.[0] | to_entries | map(select(.value | type != "boolean")) | first // empty | .key' -s "$LSNAP")"
  [ -z "$BADVAL" ] || die "$LOCAL_REL: $BADVAL must be true or false" "$LOCAL_REPAIR"
  # jq keeps the last of repeated members; the stream form still sees each one. A nested value
  # (an earlier repeated member holding an object or array) is refused before the count.
  if [ -n "$(jq -c --stream 'select(length == 2 and (.[0] | length) > 1)' "$LSNAP" | head -n 1)" ]; then
    die "$LOCAL_REL holds a nested value (only true or false)" "$LOCAL_REPAIR"
  fi
  DUP="$(jq -c --stream 'select(length == 2 and (.[0] | length) == 1) | .[0][0]' "$LSNAP" | sort | uniq -d | head -n 1)"
  [ -z "$DUP" ] || die "$LOCAL_REL repeats the key $DUP" "$LOCAL_REPAIR"
  LOCAL_FILE=valid
else
  printf '{}\n' > "$LSNAP"
fi

# resolve <key> → "<value> <source>"
resolve() {
  local v
  v="$(jq -r --arg k "$1" 'if has($k) then .[$k] else empty end' "$LSNAP")"
  if [ -n "$v" ]; then echo "$v local"; return; fi
  v="$(recorded "$1")"
  if [ -n "$v" ]; then echo "$v project"; return; fi
  echo "false default"
}
set -- $(resolve pr_open) $(resolve solo_merge)
PO="$1"; POS="$2"; SM="$3"; SMS="$4"
[ "$CONTEXT" != worker ] || { SM=false; SMS=worker; }

if [ "$PR_REQUIRED" = false ]; then PATH_LABEL=direct-push
else
  case "$PO/$SM" in
    false/false) PATH_LABEL=prepare ;;
    true/false) PATH_LABEL=open ;;
    true/true) PATH_LABEL=open-merge ;;
    false/true) PATH_LABEL=merge-deferred ;;
  esac
fi
out "$PO" "$POS" "$SM" "$SMS" "$LOCAL_FILE" "$PATH_LABEL"
