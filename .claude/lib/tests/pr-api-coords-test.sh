#!/usr/bin/env bash
# Offline test of the /pr-comments helper on a self-hosted platform (#485): the platform comes
# from `git_origin.py resolve` (profile `git_host` / `git_web`, else the public host of origin),
# `coords` prints the API base it would use, a token goes only to an https address on the origin's
# host, and no error text repeats URL user info. Each case runs the shipped helper inside a temp
# git repo with PR_API_FIXTURE_DIR (the helper's own offline seam) and no real token.
#
# Usage: bash .claude/lib/tests/pr-api-coords-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"
PRAPI="$ROOT/.claude/skills/pr-comments/references/pr-api.sh"

W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
FAILS=()
N=0
check() {  # check <rc> <case>
  N=$((N + 1))
  if [ "$1" -eq 0 ]; then echo "PASS $2"; else echo "FAIL [$2]"; FAILS+=("$2"); fi
}
finish() {
  [ "${#FAILS[@]}" -eq 0 ] || exit 1
  echo "pr-api-coords-test: OK ($N checks)"
  exit 0
}
repo() {  # repo <name> <origin url> [profile json] → a temp repo dir with an empty fixture dir
  local d="$W/$1"
  mkdir -p "$d/.claude" "$d.fx"
  git -C "$d" init -q
  git -C "$d" remote add origin "$2"
  [ -z "${3:-}" ] || printf '%s\n' "$3" > "$d/.claude/project-profile.json"
  printf '%s' "$d"
}
fx() { printf '%s\n' "$3" > "$1.fx/$2"; }  # fx <repo> <fixture file> <body>
# run <repo> [VAR=value ...] -- <helper args...> → OUT, ERR, RC
run() {
  local d="$1" envs=()
  shift
  while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do envs+=("$1"); shift; done
  shift
  OUT="$(cd "$d" && env -u GITHUB_TOKEN -u GITLAB_TOKEN -u BITBUCKET_TOKEN -u BITBUCKET_EMAIL -u GITHUB_API_URL \
    PR_API_FIXTURE_DIR="$d.fx" ${envs[@]+"${envs[@]}"} bash "$PRAPI" "$@" 2> "$W/err")"
  RC=$?
  ERR="$(cat "$W/err")"
}
has() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }
jqe() { printf '%s\n' "$1" | jq -e "$2" > /dev/null 2>&1; }

GL='{"git_host":"gitlab","git_web":{"scheme":"https","host":"git.example.com","port":8443}}'
MRS='GET_projects_group_2Fsub_2Frepo_merge_requests_state_opened_per_page_100.json'
MR_BODY='[{"iid":7,"title":"t","source_branch":"feat/ABC-1-x","author":{"username":"u"},"user_notes_count":1,"web_url":"https://git.example.com:8443/group/sub/repo/-/merge_requests/7"}]'

# ---- repro: the Operator's instance form ----
ok=0
R1="$(repo r1 ssh://git@git.example.com:2222/group/sub/repo.git "$GL")"
fx "$R1" "$MRS" "$MR_BODY"
run "$R1" GITLAB_TOKEN=dummy -- resolve-pr ABC-1
[ "$RC" -eq 0 ] && jqe "$OUT" 'length == 1 and .[0].id == 7' || ok=1
[ "$ok" -eq 0 ] || echo "  observed: exit $RC — $ERR"
check "$ok" "repro: resolve-pr on the ssh instance form reads the instance endpoint"

ok=0
R2="$(repo r2 https://git.example.com:8443/group/sub/repo.git "$GL")"
fx "$R2" "$MRS" "$MR_BODY"
run "$R2" GITLAB_TOKEN=dummy -- resolve-pr ABC-1
[ "$RC" -eq 0 ] && jqe "$OUT" 'length == 1 and .[0].id == 7' || ok=1
[ "$ok" -eq 0 ] || echo "  observed: exit $RC — $ERR"
check "$ok" "repro: resolve-pr on the https instance form"

ok=0
run "$R1" -- coords
[ "$RC" -eq 0 ] && jqe "$OUT" '.kind == "gitlab" and .api_base == "https://git.example.com:8443/api/v4"
  and .project == "group%2Fsub%2Frepo" and .web == "https://git.example.com:8443"' || ok=1
check "$ok" "coords: the instance form"

ok=0
fx "$R1" GET_projects_group_2Fsub_2Frepo_merge_requests_7_discussions_per_page_100.json '[{"id":"d1","notes":[{"id":99}]}]'
fx "$R1" POST_projects_group_2Fsub_2Frepo_merge_requests_7_discussions_d1_notes.json '{"id":100,"created_at":"2026-12-04T00:00:00Z"}'
printf 'thanks\n' > "$W/body.txt"
run "$R1" GITLAB_TOKEN=dummy -- reply 7 99 "$W/body.txt"
[ "$RC" -eq 0 ] && jqe "$OUT" '.url == "https://git.example.com:8443/group/sub/repo/-/merge_requests/7#note_100"' || ok=1
check "$ok" "reply: the note link keeps the web port"

# ---- refusals before any token is read ----
ok=0
d="$(repo r5 ssh://git@git.example.com:2222/group/sub/repo.git '{"git_host":"gitlab","git_web":{"scheme":"http","host":"git.example.com","port":8080}}')"
run "$d" -- resolve-pr X
[ "$RC" -eq 7 ] && has "$ERR" http && ! has "$ERR" "GITLAB_TOKEN not found" || ok=1
check "$ok" "refuse: an http web address reads no token"

ok=0
d="$(repo r6 ssh://git@git.example.com:2222/group/sub/repo.git '{"git_host":"gitlab","git_web":{"scheme":"https","host":"evil.example.net","port":null}}')"
run "$d" -- resolve-pr X
[ "$RC" -eq 7 ] && has "$ERR" evil.example.net && has "$ERR" git.example.com && ! has "$ERR" "not found" || ok=1
check "$ok" "refuse: a web host other than the origin's reads no token"

ok=0
d="$(repo r7 ssh://git@git.example.com:2222/group/sub/repo.git '{"git_host":"gitlab"}')"
run "$d" -- coords
[ "$RC" -eq 7 ] && has "$ERR" "/setup:start --rerun" || ok=1
run "$d" -- resolve-pr X
[ "$RC" -eq 7 ] && has "$ERR" "/setup:start --rerun" || ok=1
check "$ok" "refuse: a legacy self-hosted profile without git_web"

GHE_URL=https://ghe.example.com/o/r.git
GHE_API=https://ghe.example.com/api/v3
GHE_PULLS=GET_repos_o_r_pulls_state_open_per_page_100.json

ok=0
d="$(repo r7b "$GHE_URL" '{"git_host":"other"}')"
fx "$d" "$GHE_PULLS" '[]'
run "$d" GITHUB_API_URL="$GHE_API" GITHUB_TOKEN=dummy -- resolve-pr X
[ "$RC" -eq 0 ] && [ "$OUT" = "[]" ] || ok=1
check "$ok" "legacy: an Enterprise origin recorded as another platform"

ok=0
d="$(repo r8 git@git.example.com:group/sub/repo.git)"
run "$d" -- resolve-pr X
[ "$RC" -eq 7 ] && has "$ERR" "run /setup:start" || ok=1
check "$ok" "refuse: an unknown host without a recorded platform"

R9="$(repo r9 "$GHE_URL")"
ok=0
run "$R9" GITHUB_API_URL="$GHE_API" -- coords
[ "$RC" -eq 0 ] && jqe "$OUT" '.kind == "github" and .api_base == "https://ghe.example.com/api/v3" and .project == "o/r"' || ok=1
check "$ok" "legacy: GITHUB_API_URL on an unknown host"

ok=0
d="$(repo r10 https://ci:s3cr3t@unknown.example.com/a/b.git)"
run "$d" -- resolve-pr X
[ "$RC" -eq 7 ] && [ -n "$ERR" ] && ! has "$ERR" s3cr3t && ! has "$OUT" s3cr3t || ok=1
check "$ok" "redact: error text carries no user info"

R11="$(repo r11 git@github.com:o/r.git)"
ok=0
run "$R11" -- coords
[ "$RC" -eq 0 ] && jqe "$OUT" '.kind == "github" and .api_base == "https://api.github.com" and .project == "o/r"' || ok=1
check "$ok" "public: github.com unchanged"

ok=0
run "$R11" GITHUB_API_URL="$GHE_API" -- coords
[ "$RC" -eq 0 ] && jqe "$OUT" '.api_base == "https://api.github.com"' || ok=1
check "$ok" "public: an inherited GITHUB_API_URL does not move github.com"

ok=0
run "$R9" GITHUB_API_URL=http://ghe.example.com/api/v3 -- resolve-pr X
[ "$RC" -eq 7 ] && has "$ERR" https && ! has "$ERR" "GITHUB_TOKEN not found" || ok=1
check "$ok" "refuse: an http GITHUB_API_URL reads no token"

ok=0
run "$R9" GITHUB_API_URL=https://evil.example.net/api/v3 -- resolve-pr X
[ "$RC" -eq 7 ] && has "$ERR" evil.example.net && has "$ERR" ghe.example.com || ok=1
check "$ok" "refuse: a GITHUB_API_URL on another host reads no token"

ok=0
d="$(repo r18 https://acme.ghe.com/o/r.git)"
fx "$d" "$GHE_PULLS" '[]'
run "$d" GITHUB_API_URL=https://api.acme.ghe.com -- coords
[ "$RC" -eq 0 ] && jqe "$OUT" '.kind == "github" and .api_base == "https://api.acme.ghe.com"' || ok=1
run "$d" GITHUB_API_URL=https://api.acme.ghe.com GITHUB_TOKEN=dummy -- resolve-pr X
[ "$RC" -eq 0 ] && [ "$OUT" = "[]" ] || ok=1
[ "$ok" -eq 0 ] || echo "  observed: exit $RC — $ERR"
check "$ok" "legacy: Enterprise Cloud data residency (api.<origin host>) reads the endpoint"

ok=0
run "$d" GITHUB_API_URL=https://api.evil.example.net -- resolve-pr X
[ "$RC" -eq 7 ] && has "$ERR" api.evil.example.net && has "$ERR" api.acme.ghe.com && ! has "$ERR" "GITHUB_TOKEN not found" || ok=1
check "$ok" "refuse: a GITHUB_API_URL on a foreign host of the data-residency path reads no token"

ok=0
fx "$R9" "$GHE_PULLS" '[]'
run "$R9" GITHUB_API_URL="$GHE_API" GITHUB_TOKEN=dummy -- resolve-pr X
[ "$RC" -eq 0 ] && [ "$OUT" = "[]" ] || ok=1
check "$ok" "legacy: GitHub Enterprise reads the endpoint"

ok=0
d="$(repo r16 "$GHE_URL" '{"git_host":"github"}')"
run "$d" GITHUB_API_URL="$GHE_API" -- coords
[ "$RC" -eq 0 ] && jqe "$OUT" '.api_base == "https://ghe.example.com/api/v3"' || ok=1
run "$d" -- resolve-pr X
[ "$RC" -eq 7 ] && has "$ERR" GITHUB_API_URL && ! has "$ERR" "GITHUB_TOKEN not found" || ok=1
check "$ok" "legacy: a recorded github on a private host takes the Enterprise path"

ok=0
d="$(repo r17 https://bb.example.com/o/r.git '{"git_host":"bitbucket"}')"
run "$d" -- resolve-pr X
[ "$RC" -eq 7 ] && has "$ERR" bitbucket.org && ! has "$ERR" "not found" || ok=1
check "$ok" "refuse: a recorded bitbucket on a private host"

ok=0
for c in coords "resolve-pr X"; do
  # shellcheck disable=SC2086
  run "$R9" GITHUB_API_URL=https://u:s3cr3t@ghe.example.com/api/v3 -- $c
  [ "$RC" -eq 7 ] && ! has "$ERR" s3cr3t && ! has "$OUT" s3cr3t || ok=1
done
check "$ok" "redact: a GITHUB_API_URL with user info is never printed"

finish
