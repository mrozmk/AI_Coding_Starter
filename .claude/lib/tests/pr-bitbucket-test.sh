#!/usr/bin/env bash
# Offline contract test of the Bitbucket Cloud pull-request path of /pr-create Step 7a and /pr-merge
# `## Bitbucket path` (#495): runs .claude/lib/bitbucket-pr.sh as the command texts spell its calls
# (the `# bitbucket-pr:<op>` marker blocks, placeholders replaced) against a `curl` stub that answers
# from documented REST 2.0 shapes, and a local bare remote reached through a fake ssh, so `origin`
# keeps its real Cloud URL. The stub reads its credential config from stdin only and fails on any
# Bitbucket secret in its environment; a `git` wrapper checks the helper's git calls the same way.
# Every refusal asserts the absence of the write it guards. Then text checks of both commands.
# Temp dirs only; no network.
#
# Usage: bash .claude/lib/tests/pr-bitbucket-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"

PRC=.claude/commands/pr-create.md
PRM=.claude/commands/pr-merge.md
FXS="$ROOT/.claude/lib/tests/fixtures/bitbucket-pr"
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
  echo "pr-bitbucket-test: OK ($N checks)"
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

# ---- environment: no user git config, no network, no inherited Bitbucket variables ----
REAL_GIT="$(command -v git)"
export REAL_GIT
export HOME="$W/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL="$W/gitconfig"; : > "$GIT_CONFIG_GLOBAL"
export GIT_CONFIG_NOSYSTEM=1
export GIT_SSH_COMMAND="$W/bin/fake-ssh" GIT_SSH_VARIANT=ssh
unset BITBUCKET_PR_TOKEN BITBUCKET_PR_EMAIL BITBUCKET_TOKEN BITBUCKET_EMAIL BITBUCKET_TEAM_TOKEN \
  BITBUCKET_TEAM_EMAIL TEAM_BB_TOKEN TEAM_BB_EMAIL _PR_TOK _PR_EMAIL
KNOBS="BB_CODE BB_FAIL_AT BB_BODY BB_LOSE_ANSWER BB_MERGE_CODE BB_MERGE_MSG BB_MERGE_HEAD BB_MERGE_TARGET
  BB_HEAD_MOVES BB_UUID_SWAP BB_PUT_IGNORE BB_PARENT_CODE BB_PARENT_RAW BB_STATUS_SEQ BB_STATUS_CODE
  BB_STATUS_HOOK BB_STATUS_MOVE BB_MERGE_SEQ BB_LANDED BB_LIST_RAW BB_COMMIT_CODE BB_EXTRA_ENV BLK_SUFFIX"
unset $KNOBS
mkdir -p "$W/bin"
export PATH="$W/bin:$PATH"

# Fake ssh: the default port serves the case's bare repository.
cat > "$W/bin/fake-ssh" <<'EOF'
#!/usr/bin/env bash
port=22
while [ $# -gt 1 ]; do
  case "$1" in -p) port="$2"; shift 2 ;; -o) shift 2 ;; *) shift ;; esac
done
prog="${1%% *}"
[ "$port" = 22 ] || { echo "fake-ssh: nothing on port $port" >&2; exit 128; }
case "$prog" in
  git-upload-pack) exec "$REAL_GIT" upload-pack "$FAKE_BARE" ;;
  git-receive-pack) exec "$REAL_GIT" receive-pack "$FAKE_BARE" ;;
  *) echo "fake-ssh: $prog refused" >&2; exit 128 ;;
esac
EOF

# git wrapper: inside a helper run, any Bitbucket secret in git's environment is a leak.
cat > "$W/bin/git" <<'EOF'
#!/usr/bin/env bash
if [ "${BB_IN_HELPER:-}" = 1 ]; then
  if env | grep -qE 'tok-(pr-''secret|comments|team)' \
     || [ -n "${TEAM_BB_TOKEN+x}${TEAM_BB_EMAIL+x}${BITBUCKET_PR_TOKEN+x}${BITBUCKET_TOKEN+x}${BITBUCKET_TEAM_TOKEN+x}" ]; then
    echo "env-leak git" >> "$BB_LOG"
  fi
fi
exec "$REAL_GIT" "$@"
EOF

# The PR list filter of the stub: state and the BBQL terms the helper sends, paged like the API.
cat > "$W/bin/bbstub_list.py" <<'PY'
import json, re, sys, urllib.parse as up
url, srcs = sys.argv[1], sys.argv[2:]
parts = up.urlsplit(url)
qs = up.parse_qs(parts.query, keep_blank_values=True)
rows = []
for f in srcs:
    try:
        d = json.load(open(f))
    except Exception:
        continue
    rows.extend(d if isinstance(d, list) else [d])
def g(r, *ks):
    for k in ks:
        r = r.get(k) if isinstance(r, dict) else None
    return r
states = qs.get("state", [])
q = qs.get("q", [""])[0]
def term(field):
    m = re.search(re.escape(field) + r' = "((?:[^"\\]|\\.)*)"', q)
    return None if m is None else re.sub(r"\\(.)", r"\1", m.group(1))
want = {("source", "branch", "name"): term("source.branch.name"),
        ("source", "repository", "uuid"): term("source.repository.uuid"),
        ("destination", "branch", "name"): term("destination.branch.name")}
def ok(r):
    if not isinstance(r, dict) or not isinstance(r.get("id"), int):
        return False
    if states and r.get("state") not in states:
        return False
    for path, v in want.items():
        if v is not None and g(r, *path) != v:
            return False
    return True
rows = sorted([r for r in rows if ok(r)], key=lambda r: r["id"])
pagelen = int(qs.get("pagelen", ["10"])[0]); page = int(qs.get("page", ["1"])[0])
doc = {"values": rows[(page - 1) * pagelen: page * pagelen], "pagelen": pagelen, "page": page,
       "size": len(rows)}
if page * pagelen < len(rows):
    q2 = [(k, v) for k, v in up.parse_qsl(parts.query, keep_blank_values=True) if k != "page"]
    doc["next"] = up.urlunsplit((parts.scheme, parts.netloc, parts.path,
                                 up.urlencode(q2 + [("page", str(page + 1))], quote_via=up.quote), ""))
print(json.dumps(doc))
PY

# Placeholder substitution for the marker blocks: every value written as the command text says
# (single-quoted, each `'` as `'\''`).
cat > "$W/bin/subst.py" <<'PY'
import sys
f = sys.argv[1]
t = open(f).read()
for kv in sys.argv[2:]:
    k, v = kv.split("=", 1)
    t = t.replace("<%s>" % k, v.replace("'", "'\\''"))
open(f, "w").write(t)
PY

# curl stub: Bitbucket Cloud REST 2.0 from $BB_DIR. The slug base answers only the repository read;
# every PR, commit and status request only under the uuid base. The credential config arrives on
# stdin and is compared in memory only; the log gets `curl <METHOD> <URL> <auth>[ keys=…]`.
cat > "$W/bin/curl" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$BB_ARGV"
if env | grep -qE 'tok-(pr-''secret|comments|team)' \
   || [ -n "${TEAM_BB_TOKEN+x}${TEAM_BB_EMAIL+x}${BITBUCKET_PR_TOKEN+x}${BITBUCKET_TOKEN+x}${BITBUCKET_TEAM_TOKEN+x}" ]; then
  echo "env-leak curl" >> "$BB_LOG"; exit 7
fi
method=GET; out=""; hdr=""; wfmt=""; data=""; url=""; cfg=""
while [ $# -gt 0 ]; do
  case "$1" in
    -q|-sS) shift ;;
    --proto|--max-redirs|--connect-timeout|--max-time|-H) shift 2 ;;
    -K) [ "${2:-}" = - ] || { echo "stub: curl -K ${2:-}" >&2; exit 2; }; cfg="$(cat)"; shift 2 ;;
    -X) method="$2"; shift 2 ;;
    -o) out="$2"; shift 2 ;;
    -D) hdr="$2"; shift 2 ;;
    -w) wfmt="$2"; shift 2 ;;
    --data-binary) data="${2#@}"; shift 2 ;;
    -*) echo "stub: curl option $1" >&2; exit 2 ;;
    *) url="$1"; shift ;;
  esac
done
auth=none
case "$cfg" in
  'user = "dev@example.com:tok-pr-''secret"') auth=basic; echo auth-ok >> "$BB_DIR/auth" ;;
  'user = "'*) auth=basic; echo auth-bad >> "$BB_DIR/auth" ;;
  'header = "Authorization: Bearer '*) auth=bearer; echo auth-bad >> "$BB_DIR/auth" ;;
esac
cfg=""
want="tok-pr-""secret"
grep -rlF --exclude=.env -- "$want" "$BB_SCAN_DIR" 2>/dev/null >> "$BB_DIR/scan.hits"
n=$(( $(cat "$BB_DIR/calls" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$BB_DIR/calls"
keys=""; [ -z "$data" ] || keys=" keys=$(jq -r 'keys | join(",")' "$data" 2>/dev/null)"
echo "curl $method $url $auth$keys" >> "$BB_LOG"
case "$url" in https://api.bitbucket.org/2.0/*) ;; *) echo "stub: wrong destination" >&2; exit 6 ;; esac
R="$BB_DIR/resp.$$"
respond() {  # respond <code> [<body file>]
  [ -z "$hdr" ] || printf 'HTTP/1.1 %s\r\n\r\n' "$1" > "$hdr"
  if [ -n "$out" ]; then if [ -n "${2:-}" ]; then cat "$2" > "$out"; else : > "$out"; fi
  elif [ -n "${2:-}" ]; then cat "$2"; fi
  case "$wfmt" in *http_code*) printf '%s' "$1" ;; esac
  rm -f "$R"; exit 0
}
err() { jq -n --arg m "$2" '{type: "error", error: {message: $m}}' > "$R"; respond "$1" "$R"; }
if [ -n "${BB_CODE:-}" ] && { [ -z "${BB_FAIL_AT:-}" ] || [ "$BB_FAIL_AT" = "$n" ]; }; then
  printf '%s\n' "${BB_BODY:-{\}}" > "$R"; respond "$BB_CODE" "$R"
fi
A=https://api.bitbucket.org/2.0/repositories
SL="$A/acme/widgets"; UB="$A/acme/%7B11111111-2222-3333-4444-555555555555%7D"
PB="$A/upstream/%7B99999999-8888-7777-6666-555555555555%7D"
path="${url%%\?*}"
jpr() { jq "$@" "$BB_DIR/pr-7.json" > "$BB_DIR/pr-7.t" && mv "$BB_DIR/pr-7.t" "$BB_DIR/pr-7.json"; }
case "$method $path" in
  "GET https://api.bitbucket.org/2.0/user") respond 200 "$BB_DIR/user.json" ;;
  "GET $SL")
    cp "$BB_DIR/repository.json" "$R"
    [ -z "${BB_UUID_SWAP:-}" ] || { jq '.uuid = "{00000000-0000-0000-0000-000000000000}"' "$R" > "$R.t" && mv "$R.t" "$R"; }
    respond 200 "$R" ;;
  "GET $UB/pullrequests")
    if [ -n "${BB_LIST_RAW:-}" ]; then respond 200 "$BB_LIST_RAW"; fi
    python3 -I "$(dirname "$0")/bbstub_list.py" "$url" "$BB_DIR"/pr-*.json > "$R"; respond 200 "$R" ;;
  "POST $UB/pullrequests")
    cp "$data" "$BB_DIR/post-body.json"
    jq --slurpfile b "$data" '.title = $b[0].title | .description = $b[0].description
      | .draft = ($b[0].draft == true) | .close_source_branch = $b[0].close_source_branch
      | .source.branch.name = $b[0].source.branch.name
      | .destination.branch.name = $b[0].destination.branch.name' "$BB_DIR/created.json" > "$BB_DIR/pr-8.json"
    # BB_ANSWER_JQ shapes only the POST answer, BB_STORE_JQ only what the later lookup lists.
    jq "${BB_ANSWER_JQ:-.}" "$BB_DIR/pr-8.json" > "$BB_DIR/answer.json"
    jq "${BB_STORE_JQ:-.}" "$BB_DIR/pr-8.json" > "$BB_DIR/pr-8.t" && mv "$BB_DIR/pr-8.t" "$BB_DIR/pr-8.json"
    [ -z "${BB_LOSE_ANSWER:-}" ] || { rm -f "$R"; exit 28; }
    respond 201 "$BB_DIR/answer.json" ;;
  "GET $UB/pullrequests/7")
    g=$(( $(cat "$BB_DIR/prgets" 2>/dev/null || echo 0) + 1 )); echo "$g" > "$BB_DIR/prgets"
    if [ -n "${BB_HEAD_MOVES:-}" ] && [ "$g" -ge "$BB_HEAD_MOVES" ]; then jpr '.source.commit.hash = "0123456789ab"'; fi
    if [ -n "${BB_MERGE_SEQ:-}" ] && [ -f "$BB_DIR/merged-posted" ]; then
      m=$(( $(cat "$BB_DIR/seqn" 2>/dev/null || echo 0) + 1 )); echo "$m" > "$BB_DIR/seqn"
      [ -f "$BB_MERGE_SEQ/$m.json" ] || m="$(ls "$BB_MERGE_SEQ" | grep -c '\.json$')"
      respond 200 "$BB_MERGE_SEQ/$m.json"
    fi
    respond 200 "$BB_DIR/pr-7.json" ;;
  "GET $UB/pullrequests/"*)
    id="${path#"$UB/pullrequests/"}"
    [[ "$id" =~ ^[0-9]+$ ]] && [ -f "$BB_DIR/pr-$id.json" ] || err 404 "Not found"
    respond 200 "$BB_DIR/pr-$id.json" ;;
  "PUT $UB/pullrequests/7")
    [ -z "${BB_PUT_IGNORE:-}" ] || respond 200 "$BB_DIR/pr-7.json"
    jq -s '.[0] + .[1]' "$BB_DIR/pr-7.json" "$data" > "$BB_DIR/pr-7.t" && mv "$BB_DIR/pr-7.t" "$BB_DIR/pr-7.json"
    respond 200 "$BB_DIR/pr-7.json" ;;
  "POST $UB/pullrequests/7/merge")
    cp "$data" "$BB_DIR/merge-body.json"
    : > "$BB_DIR/merged-posted"
    case "${BB_MERGE_CODE:-}" in
      400|409|503) err "$BB_MERGE_CODE" "${BB_MERGE_MSG:-refused}" ;;
    esac
    [ -z "${BB_MERGE_SEQ:-}" ] || respond 202
    case "$(jq -r '.merge_strategy' "$data")/${BB_LANDED:-ok}" in
      */wrong-parents|*/wrong-ff) land="$WRONG_SHA" ;;
      merge_commit/*) land="$FIXTURE_MERGE" ;;
      squash/*) land="$FIXTURE_SQUASH" ;;
      fast_forward/*) land="$FIXTURE_SHA" ;;
      *) err 400 "unknown strategy" ;;
    esac
    jpr --arg l "${land:0:12}" --arg h "${BB_MERGE_HEAD:-}" --arg t "${BB_MERGE_TARGET:-}" \
      '.state = "MERGED" | .merge_commit = {hash: $l}
       | if $h != "" then .source.commit.hash = $h else . end
       | if $t != "" then .destination.branch.name = $t else . end'
    case "${BB_MERGE_CODE:-}" in 202|555) respond "$BB_MERGE_CODE" ;; esac
    respond 200 "$BB_DIR/pr-7.json" ;;
  "GET $UB/commit/"*/statuses)
    [ -z "${BB_STATUS_CODE:-}" ] || err "$BB_STATUS_CODE" "status read failed"
    if [ -n "${BB_STATUS_SEQ:-}" ]; then
      s=$(( $(cat "$BB_DIR/stn" 2>/dev/null || echo 0) + 1 )); echo "$s" > "$BB_DIR/stn"
      if [ "$s" = 2 ] && [ -n "${BB_STATUS_HOOK:-}" ]; then jpr "$BB_STATUS_HOOK"; fi
      if [ "$s" = 2 ] && [ -n "${BB_STATUS_MOVE:-}" ]; then
        "$REAL_GIT" --git-dir "$FAKE_BARE" update-ref refs/heads/feat/7-x "$BB_STATUS_MOVE"
      fi
      [ -f "$BB_STATUS_SEQ/$s.json" ] || err 404 "Not found"
      respond 200 "$BB_STATUS_SEQ/$s.json"
    fi
    respond 200 "$BB_DIR/statuses.json" ;;
  "GET $UB/commit/"*)
    [ -z "${BB_COMMIT_CODE:-}" ] || err "$BB_COMMIT_CODE" "commit not found"
    h="${path#"$UB/commit/"}"
    for f in "$BB_DIR"/commit-*.json; do
      case "$(jq -r '.hash' "$f")" in "$h"*) respond 200 "$f" ;; esac
    done
    err 404 "Not found" ;;
  "GET $PB/pullrequests")
    [ -z "${BB_PARENT_CODE:-}" ] || err "$BB_PARENT_CODE" "denied"
    if [ -n "${BB_PARENT_RAW:-}" ]; then respond 200 "$BB_PARENT_RAW"; fi
    [ -f "$BB_DIR/parent-prs.json" ] || echo '[]' > "$BB_DIR/parent-prs.json"
    python3 -I "$(dirname "$0")/bbstub_list.py" "$url" "$BB_DIR/parent-prs.json" > "$R"; respond 200 "$R" ;;
  *) err 404 "Not found" ;;
esac
STUB
chmod +x "$W/bin/fake-ssh" "$W/bin/git" "$W/bin/curl"

# ---- the fixture template: repo, bare remote, the helper and its imports ----
G() { "$REAL_GIT" -c user.name=t -c user.email=t@t -c init.defaultBranch=main -c commit.gpgsign=false "$@"; }
T="$W/tpl"
mkdir -p "$T"
SETUP=0
G init -q "$T/repo" || SETUP=1
echo a > "$T/repo/a"; G -C "$T/repo" add a && G -C "$T/repo" commit -qm base || SETUP=1
BASE_SHA="$(G -C "$T/repo" rev-parse HEAD)"
G -C "$T/repo" switch -qc feat/7-x && echo b > "$T/repo/b" && G -C "$T/repo" add b \
  && G -C "$T/repo" commit -qm "Add x" || SETUP=1
FIXTURE_SHA="$(G -C "$T/repo" rev-parse HEAD)"
FIXTURE_SQUASH="$(G -C "$T/repo" commit-tree -p "$BASE_SHA" -m "Add x (squashed)" "$FIXTURE_SHA^{tree}")"
G -C "$T/repo" switch -q main && G -C "$T/repo" merge -q --no-ff -m "Merge x" feat/7-x || SETUP=1
FIXTURE_MERGE="$(G -C "$T/repo" rev-parse HEAD)"
WRONG_SHA="$(G -C "$T/repo" commit-tree -p "$BASE_SHA" -m "not the head" "$BASE_SHA^{tree}")"
export BASE_SHA FIXTURE_SHA FIXTURE_SQUASH FIXTURE_MERGE WRONG_SHA
G init -q --bare "$T/bare.git" && G -C "$T/repo" push -q "$T/bare.git" main feat/7-x || SETUP=1
# A ref whose tail is the branch name: ls-remote's pattern matches it too, an exact read never does.
G -C "$T/bare.git" update-ref refs/heads/a/refs/heads/feat/7-x "$FIXTURE_SHA" || SETUP=1
ORIGIN_SSH=ssh://git@ssh.bitbucket.org/acme/widgets.git
G -C "$T/repo" remote add origin "$ORIGIN_SSH"
mkdir -p "$T/repo/.claude/lib" "$T/repo/.claude/hooks/lib"
for f in .claude/lib/bitbucket-pr.sh .claude/lib/git_origin.py .claude/lib/branch-model.sh \
  .claude/hooks/lib/git_address.py .claude/lib/team-tracker-merged.sh .claude/lib/team-profile.sh; do
  cp "$ROOT/$f" "$T/repo/$f" 2>/dev/null || { echo "setup: $f missing"; SETUP=1; }
done
PROFILE='{"schema":1,"git_host":"bitbucket"}'
printf '%s\n' "$PROFILE" > "$T/repo/.claude/project-profile.json"
# The credential, written here at runtime (never a committed fixture: `.env` is git-ignored).
printf 'BITBUCKET_PR_EMAIL=dev@example.com\nBITBUCKET_PR_TOKEN=tok-pr-secret\n' > "$T/repo/.env"
FIXTURES="repository parent-repository user pr-open pr-merged created commit-landed commit-head commit-squash statuses-ok"
for f in $FIXTURES; do [ -f "$FXS/$f.json" ] || { echo "setup: fixture $f.json missing"; SETUP=1; }; done
if [ "$SETUP" -ne 0 ]; then check 1 "setup: the fixture repo, the helper and its fixtures are present"; finish; fi

UUID='{11111111-2222-3333-4444-555555555555}'
UB=https://api.bitbucket.org/2.0/repositories/acme/%7B11111111-2222-3333-4444-555555555555%7D
CASEN=0
fresh() {  # a copy of the template; R, C, BB_DIR and the stub's logs; the comments and team pairs set
  CASEN=$((CASEN + 1))
  C="$W/case$CASEN"
  cp -R "$T" "$C"
  R="$C/repo"
  export FAKE_BARE="$C/bare.git" BB_DIR="$C/fix" BB_LOG="$C/bb.log" BB_ARGV="$C/bb.argv" BB_SCAN_DIR="$C"
  mkdir -p "$BB_DIR" "$C/tmp"; : > "$BB_LOG"; : > "$BB_ARGV"; : > "$BB_DIR/scan.hits"
  local f
  for f in $FIXTURES; do
    sed -e "s/<FIXTURE_SHA_12>/${FIXTURE_SHA:0:12}/g" -e "s/<BASE_SHA_12>/${BASE_SHA:0:12}/g" \
      -e "s/<FIXTURE_MERGE_12>/${FIXTURE_MERGE:0:12}/g" -e "s/<FIXTURE_SHA>/$FIXTURE_SHA/g" \
      -e "s/<FIXTURE_MERGE>/$FIXTURE_MERGE/g" -e "s/<FIXTURE_SQUASH>/$FIXTURE_SQUASH/g" \
      -e "s/<BASE_SHA>/$BASE_SHA/g" "$FXS/$f.json" > "$BB_DIR/$f.json"
  done
  jq -n --arg w "$WRONG_SHA" --arg b "$BASE_SHA" '{hash: $w, parents: [{hash: $b}, {hash: $b}]}' > "$BB_DIR/commit-wrong.json"
  rm "$BB_DIR/parent-repository.json"
  cp "$BB_DIR/pr-open.json" "$BB_DIR/pr-7.json"
  rm "$BB_DIR/pr-open.json"
  mv "$BB_DIR/pr-merged.json" "$BB_DIR/merged.json"
  mv "$BB_DIR/statuses-ok.json" "$BB_DIR/statuses.json"
  unset $KNOBS BITBUCKET_PR_TOKEN BITBUCKET_PR_EMAIL
  export BITBUCKET_TOKEN=tok-comments BITBUCKET_EMAIL=comments@example.com BITBUCKET_TEAM_TOKEN=tok-team
}
merged() { cp "$BB_DIR/merged.json" "$BB_DIR/pr-7.json"; }
jset() { jq "$2" "$BB_DIR/$1" > "$BB_DIR/$1.tmp" && mv "$BB_DIR/$1.tmp" "$BB_DIR/$1"; }
# bb <op> … — the helper run from the repo root; every op but coords and identity gets the binding.
bb() {
  local -a u=()
  case "$1" in coords|identity) ;; *) [ -n "${NOUUID:-}" ] || u=(--repo-uuid "$UUID") ;; esac
  (cd "$R" && env ${BB_EXTRA_ENV:-} TMPDIR="$C/tmp" BB_IN_HELPER=1 bash .claude/lib/bitbucket-pr.sh "$@" ${u[@]+"${u[@]}"}) \
    > "$C/out" 2> "$C/err"; RC=$?
}
# blk <file> <marker> [<PLACEHOLDER>=<value> …] — run the block as the command text spells it.
blk() {
  local f="$1" m="$2"
  shift 2
  extract "$f" "$m" "$C/blk.sh" || { RC=99; : > "$C/out"; : > "$C/err"; return 1; }
  python3 -I "$W/bin/subst.py" "$C/blk.sh" "REPO_UUID=$UUID" "$@"
  [ -z "${BLK_SUFFIX:-}" ] || { sed "/bitbucket-pr.sh/s/\$/$BLK_SUFFIX/" "$C/blk.sh" > "$C/blk.tmp" && mv "$C/blk.tmp" "$C/blk.sh"; }
  (cd "$R" && TMPDIR="$C/tmp" BB_IN_HELPER=1 bash "$C/blk.sh") > "$C/out" 2> "$C/err"; RC=$?
}
WARGS=("ID=7" "HEAD_SHA=$FIXTURE_SHA" "HEAD=feat/7-x" "BASE=main")
MARGS=(--sha "$FIXTURE_SHA" --source feat/7-x --target main)
no_api() { ! grep -q '^curl' "$BB_LOG"; }
no_write() { ! grep -qE '^curl (POST|PUT) ' "$BB_LOG"; }
no_merge() { ! grep -qF 'pullrequests/7/merge ' "$BB_LOG"; }
merge_posts() { grep -c 'POST .*pullrequests/7/merge ' "$BB_LOG"; }
no_leak() {  # nothing carries a token value; no secret in a child's environment; stdin-only Basic
  ! grep -qF tok- "$BB_ARGV" "$BB_LOG" "$C/out" "$C/err" && ! grep -q env-leak "$BB_LOG" \
    && [ ! -s "$BB_DIR/scan.hits" ] && grep -q auth-ok "$BB_DIR/auth" && ! grep -q auth-bad "$BB_DIR/auth"
}
out_has() { grep -qF -- "$1" "$C/out"; }
err_has() { grep -qF -- "$1" "$C/err"; }
decision() { jq -r '.decision' "$C/out" 2>/dev/null; }
bare_has() { "$REAL_GIT" -C "$1" rev-parse --verify -q "$2" > /dev/null; }
statuses() {  # statuses <state>… — one page, one row per state (key and name ci<n>)
  local i=0 s rows=""
  for s in "$@"; do i=$((i + 1)); rows="$rows${rows:+,}{\"key\":\"ci$i\",\"name\":\"ci$i\",\"state\":\"$s\"}"; done
  printf '{"values":[%s],"pagelen":50,"page":1,"size":%d}\n' "$rows" "$i" > "$BB_DIR/statuses.json"
}
STATUS_URL="$UB/commit/$FIXTURE_SHA/statuses"

# ---- self-check: the in-flight scan sees a planted token ----
ok=0
fresh
printf 'tok-pr-secret\n' > "$C/tmp/probe"
bb identity
grep -qF "$C/tmp/probe" "$BB_DIR/scan.hits" || ok=1
rm -f "$C/tmp/probe"
check "$ok" "setup: the stub's leak scan is live"

# ---- 1. coords refusals ----
ok=0
fresh
G -C "$R" config remote.origin.url https://gitlab.com/acme/widgets.git
printf '{}\n' > "$R/.claude/project-profile.json"
bb coords; [ "$RC" -eq 2 ] && err_has 'not a Bitbucket Cloud origin' && no_api || ok=1
G -C "$R" config remote.origin.url git@bitbucket.org:acme/widgets.git
bb coords; [ "$RC" -eq 2 ] && err_has 'ssh.bitbucket.org since 2026-12-10' && no_api || ok=1
G -C "$R" config remote.origin.url "$ORIGIN_SSH"
bb coords; [ "$RC" -eq 2 ] && err_has 'git_host: bitbucket' && no_api || ok=1
printf '%s\n' "$PROFILE" > "$R/.claude/project-profile.json"
G -C "$R" config remote.origin.url https://bitbucket.org/acme/widgets/extra.git
bb coords; [ "$RC" -eq 2 ] && no_api || ok=1
G -C "$R" config remote.origin.url https://other.example.com/acme/widgets.git
bb coords; [ "$RC" -eq 2 ] && no_api || ok=1
G -C "$R" config remote.origin.url "$ORIGIN_SSH"
G -C "$R" config --add remote.origin.pushurl "$ORIGIN_SSH"
G -C "$R" config --add remote.origin.pushurl https://bitbucket.org/acme/other.git
bb coords; [ "$RC" -eq 2 ] && err_has 'origin push URL' && no_api || ok=1
G -C "$R" config --unset-all remote.origin.pushurl
printf '{"git_host":"bitbucket-dc"}\n' > "$R/.claude/project-profile.json"
bb coords; [ "$RC" -eq 2 ] && err_has 'kind bitbucket-dc' && no_api || ok=1
printf '%s\n' "$PROFILE" > "$R/.claude/project-profile.json"
rm "$R/.env"
bb coords; [ "$RC" -eq 2 ] && err_has BITBUCKET_PR_TOKEN && err_has BITBUCKET_PR_EMAIL && no_api || ok=1
printf 'BITBUCKET_PR_TOKEN=tok-pr-secret\n' > "$R/.env"
bb coords; [ "$RC" -eq 2 ] && err_has 'repository bot' && no_api || ok=1
printf 'BITBUCKET_PR_EMAIL=dev@example.com\r\nBITBUCKET_PR_TOKEN=tok-pr-secret\r\n' > "$R/.env"
bb coords; [ "$RC" -eq 2 ] && err_has 'line break' && no_api && ! err_has tok- || ok=1
check "$ok" "coords: a non-Cloud origin, a push URL elsewhere or a missing credential refuses before any request"

# ---- 2. coords binding ----
ok=0
fresh
bb coords
[ "$RC" -eq 0 ] && jq -e --arg u "$UUID" '.uuid == $u and .full_name == "acme/widgets" and .workspace == "acme"' "$C/out" > /dev/null || ok=1
G -C "$R" config remote.origin.url https://bitbucket.org/acme/widgets.git
bb coords; [ "$RC" -eq 0 ] || ok=1
jset repository.json '.links.clone[0].href = "https://bitbucket.org/acme/other.git"'
bb coords; [ "$RC" -eq 2 ] && err_has 'clone link' || ok=1
check "$ok" "coords: binds both Cloud origin forms by the repository read"

# ---- 3. credential ----
ok=0
cred_run() {  # one identity read and one state read, then every leak assertion
  bb identity; [ "$RC" -eq 0 ] && out_has 'Dana Dev (ddev)' || ok=1
  bb state 7; [ "$RC" -eq 0 ] || ok=1
  no_leak || { ok=1; echo "  leak: ${BB_EXTRA_ENV:-plain}"; }
}
fresh; cred_run
for extra in "" "SHELLOPTS=xtrace" "SHELLOPTS=allexport" "_PR_TOK=x"; do
  fresh
  rm "$R/.env"
  export BITBUCKET_PR_TOKEN=tok-pr-secret BITBUCKET_PR_EMAIL=dev@example.com
  BB_EXTRA_ENV="$extra"
  cred_run
  unset BB_EXTRA_ENV
done
check "$ok" "credential: the token reaches curl only on stdin, never the comments or team variables"

# ---- 4. create ----
ok=0
TITLE_IN='ABC-12: it'"'"'s "x" & $y'
for mode in ready draft; do
  fresh
  rm "$BB_DIR/pr-7.json"
  printf 'Intro line\n\n- item "quoted" & $z\n' > "$C/body.md"
  [ "$mode" = ready ] || BLK_SUFFIX=' --draft'
  blk "$PRC" '# bitbucket-pr:create' "BRANCH=feat/7-x" "DEST=main" "TITLE=$TITLE_IN" "path from 4=$C/body.md"
  unset BLK_SUFFIX
  [ "$RC" -eq 0 ] || ok=1
  [ "$(grep -c "^curl POST $UB/pullrequests basic keys=close_source_branch,description,destination,draft,source,title$" "$BB_LOG")" = 1 ] || ok=1
  D=false; [ "$mode" = ready ] || D=true
  jq -e --arg t "$TITLE_IN" --rawfile d "$C/body.md" --argjson dr "$D" '.title == $t and .description == $d
    and .source.branch.name == "feat/7-x" and .destination.branch.name == "main"
    and .close_source_branch == false and .draft == $dr' "$BB_DIR/post-body.json" > /dev/null || ok=1
  jq -e --argjson dr "$D" '.id == 8 and .draft == $dr and (.url | endswith("/pull-requests/8"))' "$C/out" > /dev/null || ok=1
done
check "$ok" "create: opens the PR after the preview with close_source_branch off"

# ---- 5. existing open PR ----
ok=0
fresh
printf 'body\n' > "$C/body.md"
blk "$PRC" '# bitbucket-pr:find' "BRANCH=feat/7-x" "DEST=main"
[ "$RC" -eq 0 ] && jq -e 'length == 1 and .[0].id == 7 and .[0].target_branch == "main"' "$C/out" > /dev/null || ok=1
bb create --source feat/7-x --dest main --title 'Add x' --body-file "$C/body.md"
[ "$RC" -eq 0 ] && jq -e '.id == 7' "$C/out" > /dev/null && no_write || ok=1
check "$ok" "create: an existing open PR is reported, no second create"

# ---- 6. lost create answer ----
ok=0
fresh
rm "$BB_DIR/pr-7.json"
printf 'body\n' > "$C/body.md"
export BB_LOSE_ANSWER=1
bb create --source feat/7-x --dest main --title 'Add x' --body-file "$C/body.md"
unset BB_LOSE_ANSWER
[ "$RC" -eq 0 ] && jq -e '.id == 8' "$C/out" > /dev/null || ok=1
[ "$(grep -c '^curl POST ' "$BB_LOG")" = 1 ] || ok=1
check "$ok" "create: a lost create answer is found by the second lookup"

# ---- 6b. create provenance (#611): only this POST's own answer makes `created` ----
ok=0
fresh
rm "$BB_DIR/pr-7.json"; printf 'body\n' > "$C/body.md"
bb create --source feat/7-x --dest main --title 'Add x' --body-file "$C/body.md"
[ "$RC" -eq 0 ] && jq -e '.id == 8 and .outcome == "created" and .draft == false' "$C/out" > /dev/null || { ok=1; echo "  clean: $(cat "$C/out")"; }
fresh
printf 'body\n' > "$C/body.md"
bb create --source feat/7-x --dest main --title 'Add x' --body-file "$C/body.md"
[ "$RC" -eq 0 ] && jq -e '.id == 7 and .outcome == "existing"' "$C/out" > /dev/null && no_write || { ok=1; echo "  existing: $(cat "$C/out")"; }
fresh
rm "$BB_DIR/pr-7.json"; printf 'body\n' > "$C/body.md"
export BB_LOSE_ANSWER=1
bb create --source feat/7-x --dest main --title 'Add x' --body-file "$C/body.md"
unset BB_LOSE_ANSWER
[ "$RC" -eq 0 ] && jq -e '.id == 8 and .outcome == "recovered" and .draft == null' "$C/out" > /dev/null || { ok=1; echo "  lost: $(cat "$C/out")"; }
if [ "$ok" -eq 0 ]; then N=$((N + 1)); echo "PASS bitbucket create outcome created/recovered/existing"
else check 1 "bitbucket create outcome created/recovered/existing"; fi

ok=0
bbo() {  # bbo <answer jq> <store jq> <expected outcome> <expected draft json> [--draft]
  fresh
  rm "$BB_DIR/pr-7.json"; printf 'body\n' > "$C/body.md"
  BB_ANSWER_JQ="$1" BB_STORE_JQ="$2" bb create --source feat/7-x --dest main --title 'Add x' --body-file "$C/body.md" ${5:+"$5"}
  [ "$RC" -eq 0 ] && jq -e --arg o "$3" --argjson d "$4" '.outcome == $o and .draft == $d' "$C/out" > /dev/null \
    || { ok=1; echo "  [$1 | $2]: rc $RC $(cat "$C/out") $(cat "$C/err")"; }
}
bbo '.id = 99' . recovered false
bbo 'del(.draft)' . recovered null
bbo '.draft = null' . recovered null
bbo '.draft = "false"' . recovered null
bbo . '.draft = true' created null
bbo '.draft = true' . created null
bbo . '.draft = false' created null --draft
bbo . 'del(.draft)' created null
bbo . . created true --draft
if [ "$ok" -eq 0 ]; then N=$((N + 1)); echo "PASS bitbucket create outcome needs the same id and a known draft state"
else check 1 "bitbucket create outcome needs the same id and a known draft state"; fi

# ---- 7. open PR to another target; the lookup trusts only its own filter ----
ok=0
fresh
jset pr-7.json '.destination.branch.name = "develop"'
printf 'body\n' > "$C/body.md"
bb find --source feat/7-x --dest main --state OPEN; [ "$RC" -eq 3 ] && err_has develop || { ok=1; echo "  other target: rc $RC $(cat "$C/err")"; }
bb create --source feat/7-x --dest main --title 'Add x' --body-file "$C/body.md"; [ "$RC" -eq 3 ] && no_write || ok=1
fresh
printf 'body\n' > "$C/body.md"
jq '{values: [.source.branch.name = "feat/other"], size: 1}' "$BB_DIR/pr-7.json" > "$C/raw.json"
export BB_LIST_RAW="$C/raw.json"
bb find --source feat/7-x --state OPEN; [ "$RC" -eq 0 ] && [ "$(cat "$C/out")" = '[]' ] || { ok=1; echo "  other branch: rc $RC $(cat "$C/out") $(cat "$C/err")"; }
jq '{values: [del(.source.repository)], size: 1}' "$BB_DIR/pr-7.json" > "$C/raw.json"
bb create --source feat/7-x --dest main --title 'Add x' --body-file "$C/body.md"
{ [ "$RC" -eq 4 ] || [ "$RC" -eq 2 ]; } && err_has 'unusable' && no_write || { ok=1; echo "  no source.repository: rc $RC $(cat "$C/err")"; }
unset BB_LIST_RAW
check "$ok" "create: an open PR of the branch to another target refuses"

# ---- 8. publish, then merge with each mapped strategy ----
ok=0
fresh
jset pr-7.json '.draft = true'
blk "$PRM" '# bitbucket-pr:ready' "${WARGS[@]}"
[ "$RC" -eq 0 ] && [ "$(grep -c "^curl PUT $UB/pullrequests/7 basic keys=draft$" "$BB_LOG")" = 1 ] || ok=1
jq -e '.draft == false' "$BB_DIR/pr-7.json" > /dev/null && no_merge || ok=1
for row in "squash squash $FIXTURE_SQUASH" "merge merge_commit $FIXTURE_MERGE" "rebase fast_forward $FIXTURE_SHA"; do
  set -- $row
  fresh
  blk "$PRM" '# bitbucket-pr:merge' "${WARGS[@]}" "METHOD=$1"
  [ "$RC" -eq 0 ] && [ "$(merge_posts)" = 1 ] || { ok=1; echo "  $1: rc $RC $(cat "$C/err")"; }
  jq -e --arg s "$2" '.type == "pullrequest_merge_parameters" and .merge_strategy == $s
    and .close_source_branch == false and (has("message") | not)' "$BB_DIR/merge-body.json" > /dev/null || ok=1
  jq -e --arg l "$3" '.landed_sha == $l and .target_branch == "main"' "$C/out" > /dev/null || ok=1
done
check "$ok" "merge: publishes a draft, then merges with the mapped strategy and close_source_branch off"

# ---- 9. close_source_branch cleared first ----
ok=0
fresh
jset pr-7.json '.close_source_branch = true'
bb merge 7 "${MARGS[@]}" --method squash
CL="$(grep -n "^curl PUT $UB/pullrequests/7 basic keys=close_source_branch$" "$BB_LOG" | head -n 1 | cut -d: -f1)"
ML="$(grep -n 'pullrequests/7/merge ' "$BB_LOG" | head -n 1 | cut -d: -f1)"
[ "$RC" -eq 0 ] && [ -n "$CL" ] && [ -n "$ML" ] && [ "$CL" -lt "$ML" ] || ok=1
fresh
jset pr-7.json '.close_source_branch = true'
export BB_PUT_IGNORE=1
bb merge 7 "${MARGS[@]}" --method squash; [ "$RC" -eq 3 ] && no_merge || ok=1
unset BB_PUT_IGNORE
check "$ok" "merge: a flagged close_source_branch is cleared before the merge"

# ---- 10. the head moved before the call ----
ok=0
fresh
export BB_HEAD_MOVES=2
bb merge 7 "${MARGS[@]}" --method squash; [ "$RC" -eq 3 ] && no_merge || ok=1
unset BB_HEAD_MOVES
fresh
MOVED="$(G -C "$R" commit-tree -p "$FIXTURE_SHA" -m more "$FIXTURE_SHA^{tree}")"
G -C "$R" push -q origin "$MOVED:refs/heads/feat/7-x"
bb merge 7 "${MARGS[@]}" --method squash; [ "$RC" -eq 3 ] && no_merge || ok=1
for hook in '.destination.branch.name = "develop"' '.source.commit.hash = "0123456789ab"' origin; do
  fresh
  mkdir -p "$C/st"
  jq -n --arg n "$STATUS_URL?pagelen=50&page=2" '{values: [{key: "ci1", name: "ci1", state: "SUCCESSFUL"}], next: $n, page: 1, pagelen: 1, size: 2}' > "$C/st/1.json"
  jq -n '{values: [{key: "ci2", name: "ci2", state: "SUCCESSFUL"}], page: 2, pagelen: 1, size: 2}' > "$C/st/2.json"
  export BB_STATUS_SEQ="$C/st"
  # `origin`: the branch on origin moves past the PR's hash while page two is served.
  if [ "$hook" = origin ]; then
    export BB_STATUS_MOVE="$(G -C "$R" commit-tree -p "$FIXTURE_SHA" -m later "$FIXTURE_SHA^{tree}")"
    G -C "$R" push -q "$FAKE_BARE" "$BB_STATUS_MOVE:refs/heads/side"
  else
    export BB_STATUS_HOOK="$hook"
  fi
  bb merge 7 "${MARGS[@]}" --method squash; [ "$RC" -eq 3 ] && no_merge || { ok=1; echo "  hook $hook: rc $RC"; }
  unset BB_STATUS_SEQ BB_STATUS_HOOK BB_STATUS_MOVE
done
check "$ok" "merge: a head that moved before the call sends no merge request"

# ---- 11. after-read mismatches ----
ok=0
for knob in "BB_MERGE_HEAD=0123456789ab|not the checked head" "BB_MERGE_TARGET=develop|merged into develop, not main"; do
  fresh
  export "${knob%%|*}"
  bb merge 7 "${MARGS[@]}" --method squash
  [ "$RC" -eq 3 ] && err_has "${knob#*|}" && ! out_has landed_sha || { ok=1; echo "  $knob: rc $RC"; }
  unset BB_MERGE_HEAD BB_MERGE_TARGET
done
fresh
export BB_LANDED=wrong-parents
blk "$PRM" '# bitbucket-pr:merge' "${WARGS[@]}" "METHOD=merge"
[ "$RC" -eq 3 ] && err_has 'not the checked head' && ! out_has landed_sha || ok=1
fresh
export BB_LANDED=wrong-ff
bb merge 7 "${MARGS[@]}" --method rebase
[ "$RC" -eq 3 ] && err_has 'not the checked head' && ! out_has landed_sha || ok=1
unset BB_LANDED
# The command stops there: the text right after the merge block says so.
awk '/^# bitbucket-pr:merge$/ { f = 1 } f' "$ROOT/$PRM" | sed -n '1,25p' > "$W/after-merge.txt"
grep -qF 'no tracker step, no cleanup' "$W/after-merge.txt" && grep -qF 'STOP' "$W/after-merge.txt" || ok=1
check "$ok" "merge: a merged head other than the checked one stops after the merge"

# ---- 12. build in progress ----
ok=0
fresh
statuses INPROGRESS
bb state 7; [ "$(decision)" = "wait — build ci1 in progress" ] || { ok=1; echo "  decision: $(decision)"; }
bb merge 7 "${MARGS[@]}" --method squash; [ "$RC" -eq 3 ] && no_merge || ok=1
check "$ok" "merge: a build in progress sends no merge request"

# ---- 13. failed, stopped or unreadable builds; requested changes ----
ok=0
refuse_case() {  # refuse_case <label> <expected decision prefix>
  bb state 7
  case "$(decision)" in "$2"*) ;; *) ok=1; echo "  $1: $(decision) $(cat "$C/err")" ;; esac
  bb merge 7 "${MARGS[@]}" --method squash
  [ "$RC" -eq 3 ] && no_merge || { ok=1; echo "  $1: merge rc $RC"; }
}
fresh; statuses SUCCESSFUL FAILED; refuse_case failed 'refuse — build ci2 failed'
fresh; statuses STOPPED; refuse_case stopped 'refuse — build ci1 stopped'
fresh; statuses WEIRD; refuse_case unknown 'refuse — builds not readable'
fresh; printf '{"values":[{"key":"ci"}],"size":1}\n' > "$BB_DIR/statuses.json"; refuse_case no-state 'refuse — builds not readable'
fresh; printf '{"values":[{"state":"SUCCESSFUL"}],"size":1}\n' > "$BB_DIR/statuses.json"; refuse_case no-key 'refuse — builds not readable'
fresh; jq -n '{values: [{key: "ci", state: "SUCCESSFUL"}], next: "https://api.bitbucket.org/2.0/repositories/acme/other/commit/x/statuses?page=2"}' > "$BB_DIR/statuses.json"
refuse_case foreign-next 'refuse — builds not readable'
fresh; printf '{"size":1,"values":[]}\n' > "$BB_DIR/statuses.json"; refuse_case short 'refuse — builds not readable'
for two in missing failed; do
  fresh
  mkdir -p "$C/st"
  jq -n --arg n "$STATUS_URL?pagelen=50&page=2" '{values: [{key: "ci1", state: "SUCCESSFUL"}], next: $n, size: 2}' > "$C/st/1.json"
  [ "$two" = missing ] || jq -n '{values: [{key: "ci2", name: "ci2", state: "FAILED"}], size: 2}' > "$C/st/2.json"
  export BB_STATUS_SEQ="$C/st"
  bb state 7
  case "$two/$(decision)" in
    "missing/refuse — builds not readable"|"failed/refuse — build ci2 failed") ;;
    *) ok=1; echo "  page two $two: $(decision)" ;;
  esac
  unset BB_STATUS_SEQ
done
fresh; export BB_STATUS_CODE=500; refuse_case status-500 'refuse — builds not readable'; unset BB_STATUS_CODE
fresh; jset pr-7.json '.participants = [{"user": {"display_name": "Rae Reviewer"}, "role": "REVIEWER", "approved": false, "state": "changes_requested"}]'
refuse_case changes 'refuse — changes requested by Rae Reviewer'
fresh; jset pr-7.json '.participants = {"oops": true}'; refuse_case reviews 'refuse — reviews not readable'
fresh; statuses FAILED
blk "$PRM" '# bitbucket-pr:merge' "${WARGS[@]}" "METHOD=squash"
[ "$RC" -eq 3 ] && err_has 'build ci1 failed' && no_merge || ok=1
check "$ok" "merge: a failed, stopped or unreadable build, or requested changes, refuse"

# ---- 14. host refusals ----
ok=0
fresh
export BB_MERGE_CODE=400 BB_MERGE_MSG="Fast-forward merge is not possible"
bb merge 7 "${MARGS[@]}" --method rebase
[ "$RC" -eq 3 ] && err_has 'Fast-forward merge is not possible' && err_has 'into the branch, push, re-run' \
  && [ "$(merge_posts)" = 1 ] || ok=1
fresh
export BB_MERGE_CODE=409 BB_MERGE_MSG="ref changed"
bb merge 7 "${MARGS[@]}" --method squash
[ "$RC" -eq 3 ] && err_has 'ref changed' && err_has 'moved while merging' && [ "$(merge_posts)" = 1 ] || ok=1
unset BB_MERGE_CODE BB_MERGE_MSG
check "$ok" "merge: a host refusal of the strategy stops verbatim, no retry"

# ---- 15. queued or slow merges ----
ok=0
fresh
export BB_MERGE_CODE=202
bb merge 7 "${MARGS[@]}" --method squash
[ "$RC" -eq 0 ] && jq -e --arg l "$FIXTURE_SQUASH" '.landed_sha == $l' "$C/out" > /dev/null || ok=1
unset BB_MERGE_CODE
fresh
mkdir -p "$C/ms"
cp "$BB_DIR/pr-7.json" "$C/ms/1.json"
export BB_MERGE_SEQ="$C/ms"
blk "$PRM" '# bitbucket-pr:merge' "${WARGS[@]}" "METHOD=squash"
[ "$RC" -eq 3 ] && err_has 'did not complete here' && err_has 're-run /pr-merge 7' && ! out_has landed_sha || ok=1
unset BB_MERGE_SEQ
fresh
jset pr-7.json '.queued = true'
bb state 7; [ "$(decision)" = "refuse — PR is in the merge queue" ] || ok=1
bb merge 7 "${MARGS[@]}" --method squash; [ "$RC" -eq 3 ] && no_merge || ok=1
check "$ok" "merge: a queued merge is read until MERGED, else stops with nothing cleaned"

# ---- 16. team requests ----
ok=0
for t in session team anchor; do
  fresh
  mkdir -p "$R/.agents/team/anchors"
  jset pr-7.json '.draft = true'
  case "$t" in
    session) echo '{"role":"coder"}' > "$R/.agents/team/session.json"
      blk "$PRM" '# bitbucket-pr:merge' "${WARGS[@]}" "METHOD=squash"; [ "$RC" -eq 3 ] || ok=1 ;;
    team) echo '{"branch":"feat/7-x"}' > "$R/.agents/team/team.json" ;;
    anchor) echo '{"team":"kappa","branch":"feat/7-x"}' > "$R/.agents/team/anchors/kappa.json" ;;
  esac
  bb check 7; [ "$RC" -eq 3 ] || ok=1
  [ "$t" != anchor ] || err_has kappa || ok=1
  bb ready 7 "${MARGS[@]}"; [ "$RC" -eq 3 ] || ok=1
  bb merge 7 "${MARGS[@]}" --method squash; [ "$RC" -eq 3 ] || ok=1
  no_write || ok=1
done
check "$ok" "merge: a team request is refused before any write"

# ---- 17. fork ----
ok=0
for src in '{"uuid": "{77777777-2222-3333-4444-555555555555}", "full_name": "someone/widgets"}' null; do
  fresh
  jset pr-7.json ".source.repository = $src"
  bb check 7; [ "$RC" -eq 3 ] && err_has fork || ok=1
  bb merge 7 "${MARGS[@]}" --method squash; [ "$RC" -eq 3 ] && no_write || ok=1
done
check "$ok" "merge: a fork PR is refused before any write"

# ---- 18. local tip ----
ok=0
fresh
AHEAD="$(G -C "$R" commit-tree -p "$FIXTURE_SHA" -m more "$FIXTURE_SHA^{tree}")"
G -C "$R" update-ref refs/heads/feat/7-x "$AHEAD"
bb check 7; [ "$RC" -eq 3 ] && err_has '/push' || ok=1
G -C "$R" update-ref refs/heads/feat/7-x "$BASE_SHA"
bb check 7; [ "$RC" -eq 3 ] && err_has 'another machine' || ok=1
G -C "$R" update-ref -d refs/heads/feat/7-x
G -C "$R" tag refs/heads/feat/7-x "$FIXTURE_SHA"
jset pr-7.json '.draft = true'
bb check 7; [ "$RC" -eq 3 ] && err_has 'another machine' || ok=1
bb ready 7 "${MARGS[@]}"; [ "$RC" -eq 3 ] || ok=1
jset pr-7.json '.draft = false'
bb merge 7 "${MARGS[@]}" --method squash; [ "$RC" -eq 3 ] || ok=1
no_write || ok=1
check "$ok" "merge: a local tip other than the PR head is refused"

# ---- 18b. declined or superseded PR, its branch gone: stops as closed, not as another machine's ----
ok=0
fresh
G -C "$R" update-ref -d refs/heads/feat/7-x
for s in DECLINED SUPERSEDED; do
  jset pr-7.json ".state = \"$s\""
  bb check 7; [ "$RC" -eq 3 ] && err_has 'declined or superseded, not merged' && ! err_has 'another machine' || ok=1
done
no_write || ok=1
check "$ok" "check: a declined or superseded PR stops as closed, not as another machine's branch"

# ---- 19. origin names another repository ----
ok=0
fresh
export BB_UUID_SWAP=1
bb state 7; [ "$RC" -eq 3 ] && err_has 'origin now names another repository' || ok=1
bb merge 7 "${MARGS[@]}" --method squash; [ "$RC" -eq 3 ] || ok=1
unset BB_UUID_SWAP
! grep -q 'pullrequests' "$BB_LOG" || ok=1
check "$ok" "merge: an origin that names another repository refuses before any PR request"

# ---- 20. merged state ----
ok=0
fresh
merged
bb state 7
jq -e --arg m "$FIXTURE_MERGE" '.decision == "merged" and .landed_sha == $m' "$C/out" > /dev/null || ok=1
bb check 7; [ "$RC" -eq 0 ] && [ "$(cat "$C/out")" = "ok feat/7-x main $FIXTURE_SHA" ] || ok=1
export BB_COMMIT_CODE=404
bb check 7; [ "$RC" -eq 0 ] && [ "$(cat "$C/out")" = "ok feat/7-x main -" ] || ok=1
bb state 7; jq -e '.decision == "merged" and .landed_sha == ""' "$C/out" > /dev/null || ok=1
unset BB_COMMIT_CODE
check "$ok" "state: a merged PR reports its landed commit and its full source head"

# ---- 21. not merged ----
ok=0
fresh
blk "$PRM" '# bitbucket-pr:cleanup-check' "ID=7" "HEAD_SHA=$FIXTURE_SHA"
[ "$RC" -eq 3 ] && err_has 'not merged' && ! out_has delete-remote || ok=1
bare_has "$FAKE_BARE" refs/heads/feat/7-x || ok=1
check "$ok" "cleanup: nothing is deleted before MERGED"

# ---- 22. merged at the head ----
ok=0
fresh
merged
blk "$PRM" '# bitbucket-pr:cleanup-check' "ID=7" "HEAD_SHA=$FIXTURE_SHA"
[ "$RC" -eq 0 ] && [ "$(cat "$C/out")" = "delete-remote feat/7-x" ] || { ok=1; echo "  $(cat "$C/out") $(cat "$C/err")"; }
blk "$PRM" '# bitbucket-pr:delete-remote' "HEAD=feat/7-x"
[ "$RC" -eq 0 ] || ok=1
! bare_has "$FAKE_BARE" refs/heads/feat/7-x || ok=1
bare_has "$FAKE_BARE" refs/heads/a/refs/heads/feat/7-x || ok=1
check "$ok" "cleanup: merged at the head deletes the remote branch"

# ---- 23. keep rules ----
ok=0
keep_case() {  # keep_case <label> <expected line> [<head sha>]
  bb cleanup-check 7 --head-sha "${3:-$FIXTURE_SHA}"
  [ "$RC" -eq 0 ] && [ "$(cat "$C/out")" = "$2" ] || { ok=1; echo "  $1: rc $RC $(cat "$C/out") $(cat "$C/err")"; }
  bare_has "$FAKE_BARE" refs/heads/a/refs/heads/feat/7-x || ok=1
}
fresh; merged; jq '.id = 9 | .state = "OPEN" | .merge_commit = null' "$BB_DIR/merged.json" > "$BB_DIR/pr-9.json"
keep_case shared 'keep-both — source of open PR #9'
fresh; merged
jq '.id = 9 | .state = "OPEN" | .merge_commit = null | .source.branch.name = "feat/8-y" | .destination.branch.name = "feat/7-x"' \
  "$BB_DIR/merged.json" > "$BB_DIR/pr-9.json"
keep_case stacked 'keep-both — target of open PR #9'
fresh; merged; cp "$FXS/parent-repository.json" "$BB_DIR/repository.json"
jq '[.id = 3 | .state = "OPEN" | .merge_commit = null]' "$BB_DIR/merged.json" > "$BB_DIR/parent-prs.json"
keep_case parent 'keep-both — source of open PR upstream/widgets#3'
fresh; merged; cp "$FXS/parent-repository.json" "$BB_DIR/repository.json"; export BB_PARENT_CODE=403
keep_case parent-403 'keep-both — open-PR lookup failed'; unset BB_PARENT_CODE
fresh; merged; G -C "$FAKE_BARE" update-ref refs/heads/feat/7-x "$FIXTURE_MERGE"
keep_case moved 'keep-remote — moved after the merge'
fresh; merged; G -C "$FAKE_BARE" update-ref -d refs/heads/feat/7-x
keep_case deleted 'nothing-remote'
fresh; merged; printf '# x\n\n### Branch model\n\n**Trunk:** `main` · **Protected:** `main`, `feat/7-x`\n' > "$R/CLAUDE.md"
keep_case long-lived 'keep-both — long-lived'
fresh; merged; keep_case unresolvable 'keep-both — source commit of the merged PR not resolvable' -
fresh; merged; G -C "$FAKE_BARE" update-ref refs/heads/feat/7-x "$FIXTURE_MERGE"
keep_case live-tip 'keep-both — source commit of the merged PR not resolvable' "$FIXTURE_MERGE"
fresh; merged; jq '.id = 9 | .state = "OPEN" | .merge_commit = null | del(.source.repository)' "$BB_DIR/merged.json" > "$BB_DIR/pr-9.json"
keep_case row-own 'keep-both — open-PR lookup failed'
fresh; merged; cp "$FXS/parent-repository.json" "$BB_DIR/repository.json"
jq '{values: [.id = 3 | .state = "OPEN" | del(.source.repository)], size: 1}' "$BB_DIR/merged.json" > "$C/praw.json"
export BB_PARENT_RAW="$C/praw.json"; keep_case row-parent 'keep-both — open-PR lookup failed'; unset BB_PARENT_RAW
bare_has "$FAKE_BARE" refs/heads/feat/7-x || ok=1
check "$ok" "cleanup: shared head, a parent PR, moved branch, long-lived branch or unresolvable head keep it"

# ---- text: body lines of a command ----
body_of() { awk 'NR == 1 && /^---$/ { f = 1; next } f && /^---$/ { f = 0; b = 1; next } b' "$ROOT/$1"; }
front_tools() { awk 'NR == 1 && /^---$/ { f = 1; next } f && /^---$/ { exit } f' "$ROOT/$1" | sed -n 's/^allowed-tools: //p'; }
first_line() {  # first_line <body file> <fixed string> [after] → first line number containing it
  awk -v p="$2" -v from="${3:-0}" 'NR > from && index($0, p) { print NR; exit }' "$1"
}
exact_line() {  # exact_line <body file> <line> [after] — leading indentation ignored
  awk -v p="$2" -v from="${3:-0}" '{ s = $0; sub(/^[ \t]+/, "", s) } NR > from && s == p { print NR; exit }' "$1"
}

# ---- 24. /pr-create ----
ok=0
body_of "$PRC" > "$W/prc.body"
OPT="$(first_line "$W/prc.body" '**Opt-in:** `workflow.pr_open`')"
[ -n "$OPT" ] || ok=1
sed -n "${OPT:-1},$(( ${OPT:-1} + 3 ))p" "$W/prc.body" | grep -qF 'Team mode' || ok=1
MARKS="$(grep -nE '^[[:space:]]*# bitbucket-pr:' "$W/prc.body" | cut -d: -f1)"
[ -n "$MARKS" ] || ok=1
for l in $MARKS; do [ "$l" -gt "${OPT:-999999}" ] || ok=1; done
NOC="$(first_line "$W/prc.body" 'Create → no create call.' "${OPT:-0}")"
CRE="$(exact_line "$W/prc.body" '# bitbucket-pr:create')"
[ -n "$NOC" ] && [ -n "$CRE" ] && [ "$CRE" -gt "$NOC" ] || ok=1
UNA="$(first_line "$W/prc.body" 'create_question=skip' "${OPT:-0}")"
[ -n "$UNA" ] && [ "$UNA" -gt "$OPT" ] && [ "$UNA" -lt "$CRE" ] || ok=1
grep -qF 'opening is supported for github, azure-devops, gitlab and bitbucket only' "$W/prc.body" || ok=1
TOOLS="$(front_tools "$PRC")"
for t in coords identity find; do
  case "$TOOLS" in *"Bash(bash .claude/lib/bitbucket-pr.sh $t:*)"*) ;; *) ok=1 ;; esac
done
case "$TOOLS" in *'bitbucket-pr.sh create'*|*'bitbucket-pr.sh merge'*|*'bitbucket-pr.sh ready'*) ok=1 ;; esac
check "$ok" "pr-create: opt-in off and team mode make no Bitbucket call"

# ---- 25. /pr-merge order ----
ok=0
body_of "$PRM" > "$W/prm.body"
GL="$(exact_line "$W/prm.body" '## GitLab path')"
BP="$(exact_line "$W/prm.body" '## Bitbucket path')"
[ -n "$GL" ] && [ -n "$BP" ] && [ "$BP" -gt "$GL" ] || ok=1
BP="${BP:-1}"
BP_END="$(awk -v s="$BP" 'NR > s && /^## / { print NR; exit }' "$W/prm.body")"
[ -n "$BP_END" ] || BP_END="$(wc -l < "$W/prm.body" | tr -d ' ')"
sed -n "${BP},${BP_END}p" "$W/prm.body" > "$W/bb.sec"
prev=0
for p in '# bitbucket-pr:check' '# bitbucket-pr:ready' '# bitbucket-pr:merge' 'team-tracker-merged.sh plan --pr <ID>' \
  '# bitbucket-pr:cleanup-check' '# bitbucket-pr:delete-remote' 'git branch -D' 'batch-gate.sh due'; do
  case "$p" in '# '*) l="$(exact_line "$W/bb.sec" "$p")" ;; *) l="$(first_line "$W/bb.sec" "$p")" ;; esac
  [ -n "$l" ] && [ "$l" -gt "$prev" ] || { ok=1; echo "  order: $p (${l:-absent}) not after $prev"; }
  prev="${l:-$prev}"
done
BD="$(first_line "$W/bb.sec" 'git branch -D')"
sed -n "${BD:-1}p" "$W/bb.sec" | grep -qF 'keep-both' && sed -n "${BD:-1}p" "$W/bb.sec" | grep -qF 'HEAD_SHA' || ok=1
BG="$(first_line "$W/bb.sec" 'batch-gate.sh due')"
sed -n "$(( ${BG:-2} - 1 )),${BG:-1}p" "$W/bb.sec" | grep -qF 'non-empty `MERGE_SHA`' || ok=1
grep -qF '.agents/reference/tracker-merged.md' "$W/bb.sec" || ok=1
PV="$(exact_line "$W/prm.body" '## Provider')"
awk -v s="${PV:-0}" 'NR > s && /^## / && NR > s + 1 { exit } NR > s' "$W/prm.body" > "$W/pv.sec"
grep -F '`bitbucket`' "$W/pv.sec" | grep -qF '`## Bitbucket path`' || ok=1
grep -qF 'merging is supported for azure-devops, github, gitlab and bitbucket only' "$W/pv.sec" || ok=1
TOOLS="$(front_tools "$PRM")"
for op in coords identity find state check cleanup-check; do
  case "$TOOLS" in *"Bash(bash .claude/lib/bitbucket-pr.sh $op:*)"*) ;; *) ok=1 ;; esac
done
case "$TOOLS" in *'bitbucket-pr.sh merge'*|*'bitbucket-pr.sh ready'*|*'bitbucket-pr.sh create'*) ok=1 ;; esac
GR="$(exact_line "$W/prm.body" '## Guardrails')"
awk -v s="${GR:-0}" 'NR > s && /^## / { exit } NR > s' "$W/prm.body" | grep -F '**Bitbucket:**' > "$W/gr.lines"
[ -s "$W/gr.lines" ] && grep -qF never "$W/gr.lines" && grep -qF close_source_branch "$W/gr.lines" || ok=1
check "$ok" "pr-merge: the Bitbucket path refuses, merges, then runs the tracker step, the cleanup and the batch-gate line in order"

# ---- 26. wait, then merge; merged rerun to cleanup, each block fed the previous block's output ----
ok=0
fresh
mkdir -p "$C/st"
for i in 1 2; do jq -n '{values: [{key: "ci", name: "ci", state: "INPROGRESS"}], size: 1}' > "$C/st/$i.json"; done
cp "$BB_DIR/statuses.json" "$C/st/3.json"
cp "$BB_DIR/statuses.json" "$C/st/4.json"
cp "$BB_DIR/statuses.json" "$C/st/5.json"
export BB_STATUS_SEQ="$C/st"
D=""
for i in 1 2 3; do blk "$PRM" '# bitbucket-pr:state' "ID=7"; D="$D|$(decision)"; done
[ "$D" = "|wait — build ci in progress|wait — build ci in progress|mergeable" ] || { ok=1; echo "  decisions: $D"; }
blk "$PRM" '# bitbucket-pr:merge' "${WARGS[@]}" "METHOD=squash"
[ "$RC" -eq 0 ] && [ "$(merge_posts)" = 1 ] || { ok=1; echo "  merge: rc $RC $(cat "$C/err")"; }
unset BB_STATUS_SEQ
fresh
merged
jq '.tracker = "jira"' "$R/.claude/project-profile.json" > "$C/p.json" && mv "$C/p.json" "$R/.claude/project-profile.json"
blk "$PRM" '# bitbucket-pr:find-merged' "BRANCH=feat/7-x"
[ "$RC" -eq 0 ] && jq -e 'length == 1' "$C/out" > /dev/null || ok=1
FID="$(jq -r '.[0].id' "$C/out" 2>/dev/null)"
blk "$PRM" '# bitbucket-pr:check' "ID=$FID"
set -- $(cat "$C/out")
HEAD_SHA_OUT="${4:-}"; HEAD_OUT="${2:-}"; BASE_OUT="${3:-}"
[ "$RC" -eq 0 ] && [ "$HEAD_SHA_OUT" = "$(G -C "$R" rev-parse refs/heads/feat/7-x)" ] || ok=1
blk "$PRM" '# bitbucket-pr:state' "ID=$FID"
LANDED="$(jq -r '.landed_sha' "$C/out" 2>/dev/null)"
TITLE_OUT="$(jq -r '.title' "$C/out" 2>/dev/null)"
[ "$(decision)" = merged ] && [ "$LANDED" = "$FIXTURE_MERGE" ] || ok=1
blk "$PRM" '# bitbucket-pr:tracker' "ID=$FID" "MERGE_SHA=$LANDED" "TITLE=$TITLE_OUT" "HEAD=$HEAD_OUT"
[ "$RC" -eq 0 ] && out_has 'move: ABC-12' && out_has "comment=Merged in PR #7, merge commit $FIXTURE_MERGE" \
  || { ok=1; echo "  tracker: $(cat "$C/out") $(cat "$C/err")"; }
blk "$PRM" '# bitbucket-pr:cleanup-check' "ID=$FID" "HEAD_SHA=$HEAD_SHA_OUT"
[ "$(cat "$C/out")" = "delete-remote $HEAD_OUT" ] || ok=1
blk "$PRM" '# bitbucket-pr:delete-remote' "HEAD=$HEAD_OUT"
! bare_has "$FAKE_BARE" refs/heads/feat/7-x || ok=1
[ "$BASE_OUT" = main ] && no_merge || ok=1
fresh
merged
export BB_COMMIT_CODE=404
blk "$PRM" '# bitbucket-pr:check' "ID=7"
set -- $(cat "$C/out")
[ "${4:-}" = - ] || ok=1
blk "$PRM" '# bitbucket-pr:state' "ID=7"
jq -e '.landed_sha == ""' "$C/out" > /dev/null || ok=1
blk "$PRM" '# bitbucket-pr:cleanup-check' "ID=7" "HEAD_SHA=-"
[ "$(cat "$C/out")" = 'keep-both — source commit of the merged PR not resolvable' ] || ok=1
unset BB_COMMIT_CODE
G -C "$FAKE_BARE" update-ref refs/heads/feat/7-x "$FIXTURE_MERGE"
LIVE="$(G -C "$R" ls-remote origin refs/heads/feat/7-x | awk '$2 == "refs/heads/feat/7-x" { print $1 }')"
blk "$PRM" '# bitbucket-pr:cleanup-check' "ID=7" "HEAD_SHA=$LIVE"
case "$(cat "$C/out")" in 'keep-both'*) ;; *) ok=1 ;; esac
bare_has "$FAKE_BARE" refs/heads/feat/7-x || ok=1
check "$ok" "pr-merge: a build in progress turns mergeable and an already merged PR reruns to cleanup, as the blocks spell them"

finish
