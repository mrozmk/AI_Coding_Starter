#!/usr/bin/env bash
# Offline contract test of the GitLab merge-request path of /pr-create Step 7a and /pr-merge
# `## GitLab path` (#483): runs .claude/lib/gitlab-mr.sh as the command texts spell its calls (the
# `# gitlab-mr:<op>` marker blocks, placeholders replaced) against a `glab` stub that answers from
# documented response shapes, and a local bare remote reached through a fake ssh, so `origin` keeps
# its real ssh URL. Every refusal asserts the absence of the write it guards. Then text checks of
# the step order in both commands. Temp dirs only; no network.
#
# Usage: bash .claude/lib/tests/pr-gitlab-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"

PRC=.claude/commands/pr-create.md
PRM=.claude/commands/pr-merge.md
FXS="$ROOT/.claude/lib/tests/fixtures/gitlab-mr"
W="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$W"' EXIT
FAILS=()
N=0
check() {  # check <rc> <case>
  N=$((N + 1))
  if [ "$1" -eq 0 ]; then echo "PASS $2"; else echo "FAIL [$2]"; FAILS+=("$2"); fi
}
finish() {
  [ "${#FAILS[@]}" -eq 0 ] || exit 1
  echo "pr-gitlab-test: OK ($N checks)"
  exit 0
}
# extract <file> <marker> <out> → the marker line and the lines after it up to the next bare fence
# (a block inside a list item is indented: the indentation is dropped, the text kept as written)
extract() {
  [ -f "$ROOT/$1" ] || return 1
  awk -v m="$2" '{ s = $0; sub(/^[ \t]+/, "", s) } s == m { f = 1 } f && s == "```" { exit } f { print s }' \
    "$ROOT/$1" > "$3"
  [ "$(wc -l < "$3")" -gt 1 ]
}

# ---- environment: no user git config, no network ----
export HOME="$W/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL="$W/gitconfig"; : > "$GIT_CONFIG_GLOBAL"
export GIT_CONFIG_NOSYSTEM=1
export GIT_SSH_COMMAND="$W/bin/fake-ssh" GIT_SSH_VARIANT=ssh
unset GITLAB_SUBFOLDER GLAB_SUBFOLDER GLAB_CONFIG_FAIL GLAB_IGNORE_UPDATE GLAB_TITLE_CONFLICT \
  GLAB_REARM_DELETE GLAB_LOST_ANSWER GLAB_FAIL_GLOBAL GITLAB_TOKEN GITLAB_HOST
mkdir -p "$W/bin"
export PATH="$W/bin:$PATH"

# Fake ssh: runs the requested pack program on the bare repo serving that port.
cat > "$W/bin/fake-ssh" <<'EOF'
#!/usr/bin/env bash
port=22
while [ $# -gt 1 ]; do
  case "$1" in -p) port="$2"; shift 2 ;; -o) shift 2 ;; *) shift ;; esac
done
prog="${1%% *}"
case "$port" in
  2222) bare="$FAKE_BARE" ;;
  2223) bare="$FAKE_BARE2" ;;
  *) echo "fake-ssh: nothing on port $port" >&2; exit 128 ;;
esac
case "$prog" in
  git-upload-pack) exec git upload-pack "$bare" ;;
  git-receive-pack) exec git receive-pack "$bare" ;;
  *) echo "fake-ssh: $prog refused" >&2; exit 128 ;;
esac
EOF

# glab stub: logs every call, answers from $FIX (one copy of the fixtures per case).
cat > "$W/bin/glab" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GLAB_LOG"
P='projects/group%2Fsub%2Frepo'
if [ "${1:-}" = config ]; then
  [ -z "${GLAB_CONFIG_FAIL:-}" ] || { echo "glab: config unreadable" >&2; exit 1; }
  case "${3:-}" in
    api_host) v="${GLAB_API_HOST:-}" ;;
    api_protocol) v="${GLAB_API_PROTOCOL:-}" ;;
    subfolder) v="${GLAB_SUBFOLDER:-}" ;;
    *) v="" ;;
  esac
  [ -z "$v" ] || printf '%s\n' "$v"
  exit 0
fi
[ "${1:-}" = api ] || { echo "glab stub: unexpected call: $*" >&2; exit 1; }
shift
M="" EP="" PAG=""
FIELDS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --hostname) [ "$2" = gl.example.com ] || { echo "glab stub: wrong host $2" >&2; exit 1; }; shift 2 ;;
    -X|--method) M="$2"; shift 2 ;;
    -f|--raw-field|-F|--field) FIELDS+=("$2"); shift 2 ;;
    --paginate) PAG=1; shift ;;
    -*) echo "glab stub: unknown flag $1" >&2; exit 1 ;;
    *) EP="$1"; shift ;;
  esac
done
[ -n "$M" ] || { if [ "${#FIELDS[@]}" -gt 0 ]; then M=POST; else M=GET; fi; }
fv() { local f; for f in "${FIELDS[@]}"; do case "$f" in "$1="*) printf '%s' "${f#*=}"; return 0 ;; esac; done; return 1; }
jqi() { jq "$@" "$FIX/mr.json" > "$FIX/mr.tmp" && mv "$FIX/mr.tmp" "$FIX/mr.json"; }
paged() {  # page one, and page two only with --paginate; filtered by state and source like the API
  local s b f
  s="$(fv state || echo all)"; b="$(fv source_branch || true)"
  for f in "$FIX/$1.json" ${PAG:+"$FIX/$1.p2.json"}; do
    if [ ! -f "$f" ]; then [ "$f" != "$FIX/$1.json" ] || echo '[]'; continue; fi
    jq -c --arg s "$s" --arg b "$b" \
      '[.[] | select(($s == "all" or .state == $s) and ($b == "" or .source_branch == $b))]' "$f"
  done
}
mr_get() {  # numbered answers of mr.seq/ first, one per call, then mr.json
  local n
  if [ -d "$FIX/mr.seq" ]; then
    n=$(( $(cat "$FIX/mr.seq/n" 2>/dev/null || echo 0) + 1 ))
    if [ -f "$FIX/mr.seq/$n.json" ]; then echo "$n" > "$FIX/mr.seq/n"; cat "$FIX/mr.seq/$n.json"; return; fi
  fi
  cat "$FIX/mr.json"
}
case "$M $EP" in
  "GET user") cat "$FIX/user.json" ;;
  "GET $P") cat "$FIX/project.json" ;;
  "GET $P/merge_requests") paged list ;;
  "POST $P/merge_requests")
    d="$(fv description)"
    case "$d" in @*) cp "${d#@}" "$FIX/description.out" ;; *) printf '%s' "$d" > "$FIX/description.out" ;; esac
    new="$(jq -c --arg t "$(fv title)" --arg s "$(fv source_branch)" --arg g "$(fv target_branch)" \
      '.title = $t | .draft = ($t | startswith("Draft: ")) | .source_branch = $s | .target_branch = $g' "$FIX/created.json")"
    # GLAB_STORE_JQ shapes only what the later lookup lists, GLAB_ANSWER_JQ only the POST answer.
    jq -c --argjson e "$new" ". + [\$e | ${GLAB_STORE_JQ:-.}]" "$FIX/list.json" > "$FIX/list.tmp" && mv "$FIX/list.tmp" "$FIX/list.json"
    [ -z "${GLAB_LOST_ANSWER:-}" ] || { echo "500 Internal Server Error" >&2; exit 1; }
    printf '%s\n' "$new" | jq -c "${GLAB_ANSWER_JQ:-.}" ;;
  "GET $P/merge_requests/7") mr_get ;;
  "PUT $P/merge_requests/7")
    [ -z "${GLAB_IGNORE_UPDATE:-}" ] || { cat "$FIX/mr.json"; exit 0; }
    if t="$(fv title)"; then
      [ -z "${GLAB_TITLE_CONFLICT:-}" ] || { echo "409 Conflict" >&2; exit 1; }
      jqi --arg t "$t" '.title = $t | .draft = ($t | test("^\\s*(draft:|\\[draft\\]|\\(draft\\))"; "i"))
        | if .draft == false and .detailed_merge_status == "draft_status" then .detailed_merge_status = "mergeable" else . end'
    fi
    [ "$(fv remove_source_branch)" != false ] || jqi '.force_remove_source_branch = false'
    if [ "$(fv squash)" = false ]; then
      jqi --arg r "${GLAB_REARM_DELETE:-}" '.squash_on_merge = false | if $r != "" then .force_remove_source_branch = true else . end'
    fi
    cat "$FIX/mr.json" ;;
  "PUT $P/merge_requests/7/merge") cp "$FIX/mr-merged.json" "$FIX/mr.json"; cat "$FIX/mr.json" ;;
  "GET merge_requests")
    [ -z "${GLAB_FAIL_GLOBAL:-}" ] || { echo "502 Bad Gateway" >&2; exit 1; }
    paged global ;;
  *) echo "404 Not Found" >&2; exit 1 ;;
esac
EOF
chmod +x "$W/bin/fake-ssh" "$W/bin/glab"

# ---- the fixture template: repo, bare remotes, the helper and its imports ----
G() { git -c user.name=t -c user.email=t@t -c init.defaultBranch=main -c commit.gpgsign=false "$@"; }
T="$W/tpl"
mkdir -p "$T"
SETUP=0
G init -q "$T/repo" || SETUP=1
echo a > "$T/repo/a"; G -C "$T/repo" add a && G -C "$T/repo" commit -qm base || SETUP=1
G -C "$T/repo" switch -qc feat/7-x && echo b > "$T/repo/b" && G -C "$T/repo" add b \
  && G -C "$T/repo" commit -qm "Add x" || SETUP=1
FIXTURE_SHA="$(git -C "$T/repo" rev-parse HEAD)"
G -C "$T/repo" switch -q main && G -C "$T/repo" merge -q --no-ff -m "Merge x" feat/7-x || SETUP=1
FIXTURE_MERGE="$(git -C "$T/repo" rev-parse HEAD)"
G init -q --bare "$T/bare.git" && G -C "$T/repo" push -q "$T/bare.git" main feat/7-x || SETUP=1
cp -R "$T/bare.git" "$T/bare2.git"
git -C "$T/repo" remote add origin ssh://git@gl.example.com:2222/group/sub/repo.git
mkdir -p "$T/repo/.claude/lib" "$T/repo/.claude/hooks/lib"
for f in .claude/lib/gitlab-mr.sh .claude/lib/git_origin.py .claude/lib/branch-model.sh \
  .claude/hooks/lib/git_address.py .claude/lib/team-tracker-merged.sh .claude/lib/team-profile.sh; do
  cp "$ROOT/$f" "$T/repo/$f" 2>/dev/null || { echo "setup: $f missing"; SETUP=1; }
done
PROFILE='{"schema":1,"git_host":"gitlab","git_web":{"scheme":"https","host":"gl.example.com","port":8443}}'
printf '%s\n' "$PROFILE" > "$T/repo/.claude/project-profile.json"
for f in user project mr-opened mr-merged created; do [ -f "$FXS/$f.json" ] || { echo "setup: fixture $f.json missing"; SETUP=1; }; done
if [ "$SETUP" -ne 0 ]; then check 1 "setup: the fixture repo, the helper and its fixtures are present"; finish; fi

CASEN=0
fresh() {  # a copy of the template; R, C, FIX, GLAB_LOG and a valid glab binding
  CASEN=$((CASEN + 1))
  C="$W/case$CASEN"
  cp -R "$T" "$C"
  R="$C/repo"
  export FAKE_BARE="$C/bare.git" FAKE_BARE2="$C/bare2.git" FIX="$C/fix" GLAB_LOG="$C/glab.log"
  mkdir -p "$FIX"; : > "$GLAB_LOG"
  local f
  for f in user project mr-opened mr-merged created; do
    sed -e "s/<FIXTURE_SHA>/$FIXTURE_SHA/g" -e "s/<FIXTURE_MERGE>/$FIXTURE_MERGE/g" "$FXS/$f.json" > "$FIX/$f.json"
  done
  cp "$FIX/mr-opened.json" "$FIX/mr.json"
  echo '[]' > "$FIX/list.json"
  export GLAB_API_HOST=gl.example.com:8443 GLAB_API_PROTOCOL=https
  unset GITLAB_SUBFOLDER GLAB_SUBFOLDER GLAB_CONFIG_FAIL GLAB_IGNORE_UPDATE GLAB_TITLE_CONFLICT \
    GLAB_REARM_DELETE GLAB_LOST_ANSWER GLAB_FAIL_GLOBAL
}
jset() { jq "$2" "$FIX/$1" > "$FIX/$1.tmp" && mv "$FIX/$1.tmp" "$FIX/$1"; }
gl() { (cd "$R" && bash .claude/lib/gitlab-mr.sh "$@") > "$C/out" 2> "$C/err"; RC=$?; }
# blk <file> <marker> [<PLACEHOLDER>=<value> …] — run the block as the command text spells it.
blk() {
  local f="$1" m="$2" kv k v
  shift 2
  extract "$f" "$m" "$C/blk.sh" || { RC=99; : > "$C/out"; : > "$C/err"; return 1; }
  for kv in "$@"; do
    k="${kv%%=*}"; v="${kv#*=}"
    sed "s#<$k>#$v#g" "$C/blk.sh" > "$C/blk.tmp" && mv "$C/blk.tmp" "$C/blk.sh"
  done
  [ -z "${BLK_SUFFIX:-}" ] || { sed "/gitlab-mr.sh/s/\$/$BLK_SUFFIX/" "$C/blk.sh" > "$C/blk.tmp" && mv "$C/blk.tmp" "$C/blk.sh"; }
  (cd "$R" && bash "$C/blk.sh") > "$C/out" 2> "$C/err"; RC=$?
}
WARGS=("IID=7" "HEAD_SHA=$FIXTURE_SHA" "HEAD=feat/7-x" "BASE=main")
no_api() { ! grep -q '^api' "$GLAB_LOG"; }
no_put() { ! grep -qF -- '-X PUT' "$GLAB_LOG"; }
no_post() { ! grep -qF -- '-X POST' "$GLAB_LOG"; }
no_merge_put() { ! grep -qF 'merge_requests/7/merge' "$GLAB_LOG"; }
out_has() { grep -qF -- "$1" "$C/out"; }
err_has() { grep -qF -- "$1" "$C/err"; }
decision() { jq -r '.decision' "$C/out" 2>/dev/null; }
bare_has() { git -C "$1" rev-parse --verify -q "$2" > /dev/null; }

# ---- 1. coords ----
ok=0
fresh
printf '%s\n' '{"git_host":"gitlab"}' > "$R/.claude/project-profile.json"
gl coords; [ "$RC" -eq 2 ] && err_has '/setup:start --rerun' && no_api || ok=1
printf '%s\n' '{"git_host":"gitlab","git_web":{"scheme":"http","host":"gl.example.com","port":8443}}' > "$R/.claude/project-profile.json"
gl coords; [ "$RC" -eq 2 ] && no_api || ok=1
printf '%s\n' "$PROFILE" > "$R/.claude/project-profile.json"
for v in gl.example.com:9443 other.example.com:8443; do
  GLAB_API_HOST="$v"; gl coords; [ "$RC" -eq 2 ] && err_has 'glab auth login --hostname gl.example.com --api-host gl.example.com:8443' && no_api || ok=1
done
GLAB_API_HOST=gl.example.com:8443
GLAB_API_PROTOCOL=http; gl coords; [ "$RC" -eq 2 ] && no_api || ok=1; GLAB_API_PROTOCOL=https
export GITLAB_SUBFOLDER=/gl; gl coords; [ "$RC" -eq 2 ] && no_api || ok=1; unset GITLAB_SUBFOLDER
export GLAB_SUBFOLDER=gl; gl coords; [ "$RC" -eq 2 ] && no_api || ok=1; unset GLAB_SUBFOLDER
export GLAB_CONFIG_FAIL=1; gl coords; [ "$RC" -eq 2 ] && no_api || ok=1; unset GLAB_CONFIG_FAIL
gl coords; [ "$RC" -eq 0 ] && jq -e '.id == 42 and .project == "group%2Fsub%2Frepo" and .web == "https://gl.example.com:8443"' "$C/out" > /dev/null || ok=1
check "$ok" "coords: missing web, http web or a foreign API host refuses before any request"

# ---- 2. create ----
ok=0
fresh
awk 'BEGIN { for (i = 0; i < 3600; i++) printf "line %d of the description, padded with text to make it long\n", i }' > "$C/body.md"
[ "$(wc -c < "$C/body.md")" -gt 204800 ] || ok=1
CARGS=("BRANCH=feat/7-x" "DEST=main" "TITLE=Add x" "path from 4=$C/body.md")
blk "$PRC" '# gitlab-mr:create' "${CARGS[@]}"
[ "$RC" -eq 0 ] || ok=1
[ "$(grep -c -- '-X POST projects/group%2Fsub%2Frepo/merge_requests' "$GLAB_LOG")" = 1 ] || ok=1
L="$(grep -F -- '-X POST' "$GLAB_LOG")"
for p in '--hostname gl.example.com' '-f source_branch=feat/7-x' '-f target_branch=main' \
  '-F remove_source_branch=false' '-f title=Add x -F'; do
  case "$L" in *"$p"*) ;; *) ok=1 ;; esac
done
jq -e '.iid == 7 and (.web_url | contains(":8443/group/sub/repo/"))' "$C/out" > /dev/null || ok=1
cmp -s "$C/body.md" "$FIX/description.out" || ok=1
fresh
printf 'x\n' > "$C/body.md"
BLK_SUFFIX=' --draft' blk "$PRC" '# gitlab-mr:create' "BRANCH=feat/7-x" "DEST=main" "TITLE=Add x" "path from 4=$C/body.md"
grep -F -- '-X POST' "$GLAB_LOG" | grep -qF -- '-f title=Draft: Add x' && jq -e '.draft == true' "$C/out" > /dev/null || ok=1
fresh
printf 'Intro\n/target_branch develop\nmore\n' > "$C/body.md"
blk "$PRC" '# gitlab-mr:create' "BRANCH=feat/7-x" "DEST=main" "TITLE=Add x" "path from 4=$C/body.md"
[ "$RC" -eq 3 ] && err_has 'quick actions' && no_post || ok=1
check "$ok" "create: opens the MR after the preview against the recorded address"

# ---- 3. existing open MR ----
ok=0
fresh
jq -s '.' "$FIX/mr-opened.json" > "$FIX/list.json"
printf 'body\n' > "$C/body.md"
blk "$PRC" '# gitlab-mr:find' "BRANCH=feat/7-x" "DEST=main"
[ "$RC" -eq 0 ] && jq -e 'length == 1 and .[0].iid == 7' "$C/out" > /dev/null || ok=1
gl create --source feat/7-x --dest main --title 'Add x' --body-file "$C/body.md"
[ "$RC" -eq 0 ] && jq -e '.iid == 7 and .outcome == "existing"' "$C/out" > /dev/null && no_post || ok=1
check "$ok" "create: an existing open MR is reported, no second create"

# ---- 4. lost create answer ----
ok=0
fresh
printf 'body\n' > "$C/body.md"
export GLAB_LOST_ANSWER=1
gl create --source feat/7-x --dest main --title 'Add x' --body-file "$C/body.md"
[ "$RC" -eq 0 ] && jq -e '.iid == 7' "$C/out" > /dev/null || ok=1
[ "$(grep -c -- '-X POST' "$GLAB_LOG")" = 1 ] || ok=1
unset GLAB_LOST_ANSWER
check "$ok" "create: a lost create answer is found by the second lookup"

# ---- 5. open MR to another target ----
ok=0
fresh
jq -s '.[0].target_branch = "develop"' "$FIX/mr-opened.json" > "$FIX/list.json"
gl find --source feat/7-x --dest main --state opened
[ "$RC" -eq 3 ] && err_has 'develop' || ok=1
check "$ok" "create: an open MR of the branch to another target refuses"

# ---- 5b. create provenance (#611): only this POST's own answer makes `created` ----
ok=0
fresh
printf 'body\n' > "$C/body.md"
gl create --source feat/7-x --dest main --title 'Add x' --body-file "$C/body.md"
[ "$RC" -eq 0 ] && jq -e '.iid == 7 and .outcome == "created" and .draft == false' "$C/out" > /dev/null || { ok=1; echo "  clean: $(cat "$C/out")"; }
fresh
printf 'body\n' > "$C/body.md"
export GLAB_LOST_ANSWER=1
gl create --source feat/7-x --dest main --title 'Add x' --body-file "$C/body.md"
unset GLAB_LOST_ANSWER
[ "$RC" -eq 0 ] && jq -e '.iid == 7 and .outcome == "recovered" and .draft == null' "$C/out" > /dev/null || { ok=1; echo "  lost: $(cat "$C/out")"; }
if [ "$ok" -eq 0 ]; then N=$((N + 1)); echo "PASS gitlab create outcome created/recovered"
else check 1 "gitlab create outcome created/recovered"; fi

ok=0
glo() {  # glo <answer jq> <store jq> <expected outcome> <expected draft json>
  fresh
  printf 'body\n' > "$C/body.md"
  GLAB_ANSWER_JQ="$1" GLAB_STORE_JQ="$2" gl create --source feat/7-x --dest main --title 'Add x' --body-file "$C/body.md"
  [ "$RC" -eq 0 ] && jq -e --arg o "$3" --argjson d "$4" '.outcome == $o and .draft == $d' "$C/out" > /dev/null \
    || { ok=1; echo "  [$1 | $2]: rc $RC $(cat "$C/out") $(cat "$C/err")"; }
}
glo '.iid = 99' . recovered false
glo . '.draft = true' created null
glo '.draft = true' . created null
glo . 'del(.draft)' created null
glo 'del(.draft) | .work_in_progress = false' . created false
glo 'del(.draft)' . created null
if [ "$ok" -eq 0 ]; then N=$((N + 1)); echo "PASS gitlab create outcome needs the same id and a known draft state"
else check 1 "gitlab create outcome needs the same id and a known draft state"; fi

ok=0
fresh
printf 'Intro\n/draft\n' > "$C/body.md"
gl create --source feat/7-x --dest main --title 'Add x' --body-file "$C/body.md"
[ "$RC" -eq 3 ] && grep -q 'quick actions:' "$C/err" && no_post || ok=1
fresh
printf 'body\n' > "$C/body.md"
jq -s '.[0].target_branch = "develop"' "$FIX/mr-opened.json" > "$FIX/list.json"
gl create --source feat/7-x --dest main --title 'Add x' --body-file "$C/body.md"
[ "$RC" -eq 3 ] && ! grep -q 'quick actions:' "$C/err" && no_post || { ok=1; echo "  other target: rc $RC $(cat "$C/err")"; }
fresh
printf 'body\n' > "$C/body.md"
jq -s '[.[0], (.[0] | .iid = 8 | .id = 1008)]' "$FIX/mr-opened.json" > "$FIX/list.json"
gl create --source feat/7-x --dest main --title 'Add x' --body-file "$C/body.md"
[ "$RC" -eq 3 ] && err_has 'ambiguous' && ! grep -q 'quick actions:' "$C/err" && no_post || { ok=1; echo "  several: rc $RC $(cat "$C/err")"; }
check "$ok" "create: only the quick-action refusal carries the quick actions: prefix"

# ---- 6. draft publish, pinned squash merge ----
ok=0
fresh
jset mr.json '.draft = true | .title = "Draft: Add x" | .detailed_merge_status = "draft_status"'
blk "$PRM" '# gitlab-mr:ready' "${WARGS[@]}" "METHOD=squash"
[ "$RC" -eq 0 ] && grep -qF -- '-X PUT projects/group%2Fsub%2Frepo/merge_requests/7 -f title=Add x' "$GLAB_LOG" || ok=1
blk "$PRM" '# gitlab-mr:state' "IID=7"
[ "$RC" -eq 0 ] && [ "$(decision)" = mergeable ] || ok=1
blk "$PRM" '# gitlab-mr:merge' "${WARGS[@]}" "METHOD=squash"
[ "$RC" -eq 0 ] || ok=1
[ "$(grep -c 'merge_requests/7/merge' "$GLAB_LOG")" = 1 ] || ok=1
L="$(grep -F 'merge_requests/7/merge' "$GLAB_LOG")"
for p in "-f sha=$FIXTURE_SHA" '-F squash=true' '-F should_remove_source_branch=false' '-F auto_merge=false'; do
  case "$L" in *"$p"*) ;; *) ok=1 ;; esac
done
case "$L" in *merge_when_pipeline_succeeds*) ok=1 ;; esac
jq -e --arg m "$FIXTURE_MERGE" '.landed_sha == $m and .target_branch == "main"' "$C/out" > /dev/null || ok=1
! grep -qE 'mr merge|should_remove_source_branch=true|auto_merge=true' "$GLAB_LOG" || ok=1
fresh
jset mr-merged.json '.target_branch = "develop"'
blk "$PRM" '# gitlab-mr:merge' "${WARGS[@]}" "METHOD=squash"
[ "$RC" -eq 3 ] && err_has 'merged into develop, not main — tracker and cleanup skipped' || ok=1
check "$ok" "merge: publishes a draft, then merges pinned with squash and no source deletion"

# ---- 7. source deletion cleared; publish guarded ----
ok=0
fresh
jset mr.json '.force_remove_source_branch = true'
gl merge 7 --sha "$FIXTURE_SHA" --source feat/7-x --target main --method squash
CL="$(grep -nF -- '-F remove_source_branch=false' "$GLAB_LOG" | head -n 1 | cut -d: -f1)"
ML="$(grep -nF 'merge_requests/7/merge' "$GLAB_LOG" | head -n 1 | cut -d: -f1)"
[ "$RC" -eq 0 ] && [ -n "$CL" ] && [ -n "$ML" ] && [ "$CL" -lt "$ML" ] || ok=1
fresh
jset mr.json '.force_remove_source_branch = true'
export GLAB_IGNORE_UPDATE=1
gl merge 7 --sha "$FIXTURE_SHA" --source feat/7-x --target main --method squash
[ "$RC" -eq 3 ] && no_merge_put || ok=1
unset GLAB_IGNORE_UPDATE
fresh
jset project.json '.merge_method = "ff"'
jset mr.json '.squash_on_merge = true'
export GLAB_REARM_DELETE=1
gl merge 7 --sha "$FIXTURE_SHA" --source feat/7-x --target main --method rebase
[ "$RC" -eq 3 ] && grep -qF -- '-F squash=false' "$GLAB_LOG" && no_merge_put || ok=1
unset GLAB_REARM_DELETE
fresh
jset mr.json '.draft = true | .title = "Draft: Add x" | .detailed_merge_status = "draft_status" | .lock_version = 3'
gl ready 7 --sha "$FIXTURE_SHA" --source feat/7-x --target main --method squash
[ "$RC" -eq 0 ] && grep -qF -- '-F lock_version=3' "$GLAB_LOG" || ok=1
fresh
jset mr.json '.draft = true | .title = "Draft: Add x" | .detailed_merge_status = "draft_status" | .lock_version = 3'
export GLAB_TITLE_CONFLICT=1
gl ready 7 --sha "$FIXTURE_SHA" --source feat/7-x --target main --method squash
[ "$RC" -eq 3 ] && err_has 'changed while publishing' && jq -e '.title == "Draft: Add x"' "$FIX/mr.json" > /dev/null || ok=1
unset GLAB_TITLE_CONFLICT
check "$ok" "merge: a flagged source deletion is cleared before the merge"

# ---- 7b. approval, conflicts, discussions ----
ok=0
for pair in 'not_approved|refuse — needs an approval — approve on the host' \
  'conflict|refuse — conflicts — merge main into the branch' \
  'discussions_not_resolved|refuse — unresolved discussions — resolve the blocking threads'; do
  fresh
  jset mr.json ".detailed_merge_status = \"${pair%%|*}\""
  blk "$PRM" '# gitlab-mr:state' "IID=7"
  out_has "${pair#*|}" || ok=1
  blk "$PRM" '# gitlab-mr:merge' "${WARGS[@]}" "METHOD=squash"
  [ "$RC" -eq 3 ] && err_has "${pair#*|}" && no_merge_put || ok=1
done
check "$ok" "merge: missing approval, conflicts and unresolved discussions stop with their fix"

# ---- 8. team requests ----
ok=0
for t in session team anchor; do
  fresh
  mkdir -p "$R/.agents/team/anchors"
  case "$t" in
    session) echo '{"role":"coder"}' > "$R/.agents/team/session.json" ;;
    team) echo '{"branch":"feat/7-x"}' > "$R/.agents/team/team.json" ;;
    anchor) echo '{"team":"kappa","branch":"feat/7-x"}' > "$R/.agents/team/anchors/kappa.json" ;;
  esac
  blk "$PRM" '# gitlab-mr:check' "IID=7"
  [ "$RC" -eq 3 ] || ok=1
  [ "$t" != anchor ] || err_has kappa || ok=1
  gl ready 7 --sha "$FIXTURE_SHA" --source feat/7-x --target main --method squash; [ "$RC" -eq 3 ] || ok=1
  gl merge 7 --sha "$FIXTURE_SHA" --source feat/7-x --target main --method squash; [ "$RC" -eq 3 ] || ok=1
  no_put || ok=1
done
check "$ok" "merge: a team request is refused before any write"

# ---- 9. fork ----
ok=0
fresh
jset mr.json '.source_project_id = 99'
gl check 7; [ "$RC" -eq 3 ] && err_has fork || ok=1
gl merge 7 --sha "$FIXTURE_SHA" --source feat/7-x --target main --method squash; [ "$RC" -eq 3 ] && no_put || ok=1
check "$ok" "merge: a fork MR is refused before any write"

# ---- 10. local tip ----
ok=0
fresh
AHEAD="$(G -C "$R" commit-tree -p "$FIXTURE_SHA" -m more "$FIXTURE_SHA^{tree}")"
git -C "$R" update-ref refs/heads/feat/7-x "$AHEAD"
gl check 7; [ "$RC" -eq 3 ] && err_has '/push' || ok=1
git -C "$R" update-ref -d refs/heads/feat/7-x
gl check 7; [ "$RC" -eq 3 ] && err_has 'another machine' || ok=1
no_put || ok=1
check "$ok" "merge: a local tip other than the MR head is refused"

# ---- 11. pending pipeline ----
ok=0
fresh
jset mr.json '.detailed_merge_status = "ci_still_running" | .head_pipeline = {"status": "running"}'
blk "$PRM" '# gitlab-mr:state' "IID=7"
case "$(decision)" in "wait — pipeline running"*) ;; *) ok=1 ;; esac
gl merge 7 --sha "$FIXTURE_SHA" --source feat/7-x --target main --method squash; [ "$RC" -eq 3 ] && no_merge_put || ok=1
fresh
jset mr.json '.head_pipeline = {"status": "pending"}'
gl state 7; case "$(decision)" in "wait — pipeline pending"*) ;; *) ok=1 ;; esac
gl merge 7 --sha "$FIXTURE_SHA" --source feat/7-x --target main --method squash; [ "$RC" -eq 3 ] && no_merge_put || ok=1
check "$ok" "merge: a pending pipeline sends no merge request"

# ---- 12. missing or failed required pipeline ----
ok=0
fresh
jset mr.json 'del(.head_pipeline)'; gl state 7
[ "$(decision)" = "refuse — required pipeline not readable" ] || ok=1
jset mr.json '.head_pipeline = {"status": "failed"}'; gl state 7
[ "$(decision)" = "refuse — required pipeline failed" ] || ok=1
jset mr.json '.head_pipeline = {"status": "skipped"}'; jset project.json '.allow_merge_on_skipped_pipeline = true'; gl state 7
[ "$(decision)" = mergeable ] || ok=1
jset mr.json '.head_pipeline = {"status": "failed"}'; jset project.json '.only_allow_merge_if_pipeline_succeeds = false'; gl state 7
[ "$(decision)" = mergeable ] || ok=1
check "$ok" "merge: a missing or failed required pipeline refuses"

# ---- 13. armed ----
ok=0
fresh
jset mr.json '.merge_when_pipeline_succeeds = true'
gl state 7; [ "$(decision)" = armed ] || ok=1
gl ready 7 --sha "$FIXTURE_SHA" --source feat/7-x --target main --method squash; [ "$RC" -eq 3 ] && err_has 'auto-merge is armed' || ok=1
gl merge 7 --sha "$FIXTURE_SHA" --source feat/7-x --target main --method squash; [ "$RC" -eq 3 ] || ok=1
no_put || ok=1
check "$ok" "merge: an MR armed for auto-merge refuses before any write"

# ---- 14. retarget ----
ok=0
fresh
jset mr.json '.target_branch = "develop"'
gl merge 7 --sha "$FIXTURE_SHA" --source feat/7-x --target main --method squash
[ "$RC" -eq 3 ] && err_has moved && no_merge_put || ok=1
jset mr.json '.draft = true | .title = "Draft: Add x" | .detailed_merge_status = "draft_status"'
gl ready 7 --sha "$FIXTURE_SHA" --source feat/7-x --target main --method squash
[ "$RC" -eq 3 ] && no_put || ok=1
check "$ok" "merge: a retarget at the same sha refuses"

# ---- 15. merge method vs project settings ----
ok=0
for row in 'squash merge never' 'merge ff default_off' 'merge merge always' 'rebase merge default_off' 'rebase ff always'; do
  set -- $row
  for draft in no yes; do
    fresh
    jset project.json ".merge_method = \"$2\" | .squash_option = \"$3\""
    if [ "$draft" = yes ]; then
      jset mr.json '.draft = true | .title = "Draft: Add x" | .detailed_merge_status = "draft_status"'
      gl ready 7 --sha "$FIXTURE_SHA" --source feat/7-x --target main --method "$1"
    else
      gl merge 7 --sha "$FIXTURE_SHA" --source feat/7-x --target main --method "$1"
    fi
    [ "$RC" -eq 3 ] && err_has "merge settings ($2, squash $3)" && no_put || ok=1
  done
done
fresh
gl merge 7 --sha "$FIXTURE_SHA" --source feat/7-x --target main --method squash
[ "$RC" -eq 0 ] && grep -F 'merge_requests/7/merge' "$GLAB_LOG" | grep -qF -- '-F squash=true' || ok=1
fresh
jset project.json '.merge_method = "ff" | .squash_option = "default_off"'
jset mr.json '.squash_on_merge = true'
gl merge 7 --sha "$FIXTURE_SHA" --source feat/7-x --target main --method rebase
SL="$(grep -nF -- '-F squash=false' "$GLAB_LOG" | grep -v '/merge ' | head -n 1 | cut -d: -f1)"
ML="$(grep -nF 'merge_requests/7/merge' "$GLAB_LOG" | head -n 1 | cut -d: -f1)"
[ "$RC" -eq 0 ] && [ -n "$SL" ] && [ -n "$ML" ] && [ "$SL" -lt "$ML" ] || ok=1
fresh
jset project.json '.merge_method = "ff" | .squash_option = "default_off"'
jset mr.json '.squash_on_merge = true'
export GLAB_IGNORE_UPDATE=1
gl merge 7 --sha "$FIXTURE_SHA" --source feat/7-x --target main --method rebase
[ "$RC" -eq 3 ] && no_merge_put || ok=1
unset GLAB_IGNORE_UPDATE
check "$ok" "merge: an incompatible merge method refuses before any write"

# ---- 16. landed commit ----
ok=0
fresh
cp "$FIX/mr-merged.json" "$FIX/mr.json"
gl state 7; jq -e --arg m "$FIXTURE_MERGE" '.decision == "merged" and .landed_sha == $m' "$C/out" > /dev/null || ok=1
jset mr.json '.merge_commit_sha = null | .squash_commit_sha = "abc123"'
gl state 7; jq -e '.landed_sha == "abc123"' "$C/out" > /dev/null || ok=1
jset mr.json '.squash_commit_sha = null'; jset project.json '.merge_method = "ff"'
gl state 7; jq -e '.landed_sha == ""' "$C/out" > /dev/null || ok=1
check "$ok" "state: a merged MR reports its landed commit"

# ---- 17. not merged ----
ok=0
fresh
blk "$PRM" '# gitlab-mr:cleanup-check' "IID=7" "HEAD_SHA=$FIXTURE_SHA"
[ "$RC" -eq 3 ] && err_has 'not merged' && ! out_has delete-remote || ok=1
bare_has "$FAKE_BARE" refs/heads/feat/7-x || ok=1
check "$ok" "cleanup: nothing is deleted before merged"

# ---- 18. merged at the head ----
ok=0
fresh
cp "$FIX/mr-merged.json" "$FIX/mr.json"
git -C "$FAKE_BARE" tag feat/7-x main
TAGOBJ="$(git -C "$FAKE_BARE" rev-parse refs/tags/feat/7-x)"
G -C "$R" tag -a -m local localtag main
git -C "$R" config push.followTags true
blk "$PRM" '# gitlab-mr:cleanup-check' "IID=7" "HEAD_SHA=$FIXTURE_SHA"
[ "$RC" -eq 0 ] && [ "$(cat "$C/out")" = "delete-remote feat/7-x" ] || ok=1
blk "$PRM" '# gitlab-mr:delete-remote' "HEAD=feat/7-x"
[ "$RC" -eq 0 ] || ok=1
! bare_has "$FAKE_BARE" refs/heads/feat/7-x || ok=1
[ "$(git -C "$FAKE_BARE" rev-parse refs/tags/feat/7-x 2>/dev/null)" = "$TAGOBJ" ] || ok=1
blk "$PRM" '# gitlab-mr:delete-remote' "HEAD=feat/7-x"
[ "$(git -C "$FAKE_BARE" rev-parse refs/tags/feat/7-x 2>/dev/null)" = "$TAGOBJ" ] || ok=1
! bare_has "$FAKE_BARE" refs/tags/localtag || ok=1
check "$ok" "cleanup: merged at the head deletes the remote branch"

# ---- 19. keep rules ----
ok=0
OPEN8='{"iid":8,"state":"opened","source_branch":"feat/7-x","source_project_id":42,"target_project_id":42}'
keep_case() {  # keep_case <expected line prefix>
  blk "$PRM" '# gitlab-mr:cleanup-check' "IID=7" "HEAD_SHA=$FIXTURE_SHA"
  [ "$RC" -eq 0 ] && case "$(cat "$C/out")" in "$1"*) true ;; *) false ;; esac && ! out_has delete-remote || ok=1
}
fresh; cp "$FIX/mr-merged.json" "$FIX/mr.json"; echo "[$OPEN8]" > "$FIX/global.json"; keep_case 'keep-both — source of open MR !8'
fresh; cp "$FIX/mr-merged.json" "$FIX/mr.json"; echo "[$OPEN8]" | jq '.[0].target_project_id = 77' > "$FIX/global.json"; keep_case 'keep-both'
fresh; cp "$FIX/mr-merged.json" "$FIX/mr.json"; echo '[]' > "$FIX/global.json"; echo "[$OPEN8]" > "$FIX/global.p2.json"; keep_case 'keep-both'
fresh; cp "$FIX/mr-merged.json" "$FIX/mr.json"; export GLAB_FAIL_GLOBAL=1; keep_case 'keep-both — open-MR lookup failed'; unset GLAB_FAIL_GLOBAL
fresh; cp "$FIX/mr-merged.json" "$FIX/mr.json"; git -C "$FAKE_BARE" update-ref refs/heads/feat/7-x "$FIXTURE_MERGE"; keep_case 'keep-remote — moved after the merge'
fresh; jq '.source_branch = "main"' "$FIX/mr-merged.json" > "$FIX/mr.json"; keep_case 'keep-both — long-lived'
fresh; cp "$FIX/mr-merged.json" "$FIX/mr.json"
git -C "$R" config remote.origin.pushurl ssh://git@gl.example.com:2222/group/other.git; keep_case 'keep-remote — push destination differs'
fresh; cp "$FIX/mr-merged.json" "$FIX/mr.json"
git -C "$R" config remote.origin.pushurl ssh://git@gl.example.com:2223/group/sub/repo.git; keep_case 'keep-remote — push destination differs'
bare_has "$FAKE_BARE2" refs/heads/feat/7-x || ok=1
fresh; cp "$FIX/mr-merged.json" "$FIX/mr.json"
git -C "$R" config remote.origin.url ssh://git@gl.example.com:2223/group/sub/repo.git
printf 'body\n' > "$C/body.md"
gl cleanup-check 7 --head-sha "$FIXTURE_SHA"; [ "$RC" -eq 2 ] && err_has 'origin is not the API project' && ! out_has delete-remote || ok=1
gl create --source feat/7-x --dest main --title 'Add x' --body-file "$C/body.md"; [ "$RC" -eq 2 ] && err_has 'origin is not the API project' || ok=1
cp "$FIX/mr-opened.json" "$FIX/mr.json"
gl ready 7 --sha "$FIXTURE_SHA" --source feat/7-x --target main --method squash; [ "$RC" -eq 2 ] && err_has 'origin is not the API project' || ok=1
gl merge 7 --sha "$FIXTURE_SHA" --source feat/7-x --target main --method squash; [ "$RC" -eq 2 ] && err_has 'origin is not the API project' || ok=1
no_put && no_post || ok=1
bare_has "$FAKE_BARE2" refs/heads/feat/7-x || ok=1
check "$ok" "cleanup: shared head, moved branch, long-lived branch or another push destination keep it"

# ---- text: body lines of a command ----
body_of() { awk 'NR == 1 && /^---$/ { f = 1; next } f && /^---$/ { f = 0; b = 1; next } b' "$ROOT/$1"; }
front_tools() { awk 'NR == 1 && /^---$/ { f = 1; next } f && /^---$/ { exit } f' "$ROOT/$1" | sed -n 's/^allowed-tools: //p'; }
first_line() {  # first_line <body file> <fixed string> [after] → first line number containing it
  awk -v p="$2" -v from="${3:-0}" 'NR > from && index($0, p) { print NR; exit }' "$1"
}
exact_line() {  # exact_line <body file> <line> [after] — leading indentation ignored
  awk -v p="$2" -v from="${3:-0}" '{ s = $0; sub(/^[ \t]+/, "", s) } NR > from && s == p { print NR; exit }' "$1"
}

# ---- 20. /pr-create ----
ok=0
body_of "$PRC" > "$W/prc.body"
OPT="$(first_line "$W/prc.body" '**Opt-in:** `workflow.pr_open`')"
[ -n "$OPT" ] || ok=1
sed -n "${OPT:-1},$(( ${OPT:-1} + 3 ))p" "$W/prc.body" | grep -qF 'Team mode' || ok=1
MARKS="$(grep -nE '^[[:space:]]*# gitlab-mr:' "$W/prc.body" | cut -d: -f1)"
[ -n "$MARKS" ] || ok=1
for l in $MARKS; do [ "$l" -gt "${OPT:-999999}" ] || ok=1; done
NOC="$(first_line "$W/prc.body" 'Create → no create call.' "${OPT:-0}")"
CRE="$(exact_line "$W/prc.body" '# gitlab-mr:create')"
[ -n "$NOC" ] && [ -n "$CRE" ] && [ "$CRE" -gt "$NOC" ] || ok=1
UNA="$(first_line "$W/prc.body" 'create_question=skip' "${OPT:-0}")"
[ -n "$UNA" ] && [ "$UNA" -gt "$OPT" ] && [ "$UNA" -lt "$CRE" ] || ok=1
TOOLS="$(front_tools "$PRC")"
for t in 'Bash(bash .claude/lib/gitlab-mr.sh coords:*)' 'Bash(bash .claude/lib/gitlab-mr.sh identity:*)' 'Bash(bash .claude/lib/gitlab-mr.sh find:*)'; do
  case "$TOOLS" in *"$t"*) ;; *) ok=1 ;; esac
done
case "$TOOLS" in *'gitlab-mr.sh create'*|*'gitlab-mr.sh merge'*|*'gitlab-mr.sh ready'*) ok=1 ;; esac
check "$ok" "pr-create: opt-in off and team mode make no GitLab call"

# ---- 21. /pr-merge order ----
ok=0
body_of "$PRM" > "$W/prm.body"
GH="$(exact_line "$W/prm.body" '## GitHub path')"
GL="$(exact_line "$W/prm.body" '## GitLab path')"
[ -n "$GH" ] && [ -n "$GL" ] && [ "$GL" -gt "$GH" ] || ok=1
GL="${GL:-1}"
GL_END="$(awk -v s="$GL" 'NR > s && /^## / { print NR; exit }' "$W/prm.body")"
[ -n "$GL_END" ] || GL_END="$(wc -l < "$W/prm.body" | tr -d ' ')"
sed -n "${GL},${GL_END}p" "$W/prm.body" > "$W/gl.sec"
prev=0
for p in '# gitlab-mr:check' '# gitlab-mr:ready' '# gitlab-mr:merge' 'team-tracker-merged.sh plan --pr <IID>' \
  '# gitlab-mr:cleanup-check' '# gitlab-mr:delete-remote' 'git branch -D' 'batch-gate.sh due'; do
  case "$p" in '# '*) l="$(exact_line "$W/gl.sec" "$p")" ;; *) l="$(first_line "$W/gl.sec" "$p")" ;; esac
  [ -n "$l" ] && [ "$l" -gt "$prev" ] || { ok=1; echo "  order: $p (${l:-absent}) not after $prev"; }
  prev="${l:-$prev}"
done
BD="$(first_line "$W/gl.sec" 'git branch -D')"
sed -n "${BD:-1}p" "$W/gl.sec" | grep -qF 'keep-both' && sed -n "${BD:-1}p" "$W/gl.sec" | grep -qF 'HEAD_SHA' || ok=1
BG="$(first_line "$W/gl.sec" 'batch-gate.sh due')"
sed -n "$(( ${BG:-2} - 1 )),${BG:-1}p" "$W/gl.sec" | grep -qF 'non-empty `MERGE_SHA`' || ok=1
grep -qF '.agents/reference/tracker-merged.md' "$W/gl.sec" || ok=1
PV="$(exact_line "$W/prm.body" '## Provider')"
awk -v s="${PV:-0}" 'NR > s && /^## / && NR > s + 1 { exit } NR > s' "$W/prm.body" > "$W/pv.sec"
grep -F '`gitlab`' "$W/pv.sec" | grep -qF '`## GitLab path`' || ok=1
grep -qF 'merging is supported for azure-devops, github, gitlab and bitbucket only' "$W/pv.sec" || ok=1
TOOLS="$(front_tools "$PRM")"
for op in coords identity find state check cleanup-check; do
  case "$TOOLS" in *"Bash(bash .claude/lib/gitlab-mr.sh $op:*)"*) ;; *) ok=1 ;; esac
done
case "$TOOLS" in *'gitlab-mr.sh merge'*|*'gitlab-mr.sh ready'*|*'gitlab-mr.sh create'*) ok=1 ;; esac
GR="$(exact_line "$W/prm.body" '## Guardrails')"
awk -v s="${GR:-0}" 'NR > s && /^## / { exit } NR > s' "$W/prm.body" | grep -F 'glab mr merge' > "$W/gr.lines"
[ -s "$W/gr.lines" ] || ok=1
while IFS= read -r line; do case "$line" in *never*) ;; *) ok=1 ;; esac; done < "$W/gr.lines"
check "$ok" "pr-merge: the GitLab path refuses, merges, then runs the tracker step, the cleanup and the batch-gate line in order"

# ---- 22. wait, then merge; merged rerun to cleanup ----
ok=0
fresh
mkdir -p "$FIX/mr.seq"
jq '.detailed_merge_status = "ci_still_running" | .head_pipeline = {"status": "running"}' "$FIX/mr-opened.json" > "$FIX/mr.seq/1.json"
cp "$FIX/mr.seq/1.json" "$FIX/mr.seq/2.json"
cp "$FIX/mr-opened.json" "$FIX/mr.seq/3.json"
D=""
for i in 1 2 3; do blk "$PRM" '# gitlab-mr:state' "IID=7"; D="$D|$(decision)"; done
[ "$D" = "|wait — pipeline running|wait — pipeline running|mergeable" ] || { ok=1; echo "  decisions: $D"; }
blk "$PRM" '# gitlab-mr:merge' "${WARGS[@]}" "METHOD=squash"
[ "$RC" -eq 0 ] && [ "$(grep -c 'merge_requests/7/merge' "$GLAB_LOG")" = 1 ] || ok=1
fresh
jq '.title = "ABC-12: Add x"' "$FIX/mr-merged.json" > "$FIX/mr.json"
jq -s '.' "$FIX/mr.json" > "$FIX/list.json"
jq '.tracker = "jira"' "$R/.claude/project-profile.json" > "$C/p.json" && mv "$C/p.json" "$R/.claude/project-profile.json"
blk "$PRM" '# gitlab-mr:find-merged' "BRANCH=feat/7-x"
[ "$RC" -eq 0 ] && jq -e 'length == 1 and .[0].iid == 7' "$C/out" > /dev/null || ok=1
blk "$PRM" '# gitlab-mr:state' "IID=7"
LANDED="$(jq -r '.landed_sha' "$C/out" 2>/dev/null)"
[ "$(decision)" = merged ] && [ "$LANDED" = "$FIXTURE_MERGE" ] || ok=1
blk "$PRM" '# gitlab-mr:tracker' "IID=7" "MERGE_SHA=$LANDED" "TITLE=ABC-12: Add x" "HEAD=feat/7-x"
[ "$RC" -eq 0 ] && out_has 'move: ABC-12' && out_has 'pr=7' \
  && out_has "comment=Merged in PR #7, merge commit $FIXTURE_MERGE" || ok=1
blk "$PRM" '# gitlab-mr:cleanup-check' "IID=7" "HEAD_SHA=$FIXTURE_SHA"
[ "$(cat "$C/out")" = "delete-remote feat/7-x" ] || ok=1
no_merge_put || ok=1
check "$ok" "pr-merge: a pending pipeline turns mergeable and an already merged MR reruns to cleanup, as the blocks spell them"

finish
