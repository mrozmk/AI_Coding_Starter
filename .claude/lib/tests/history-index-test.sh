#!/usr/bin/env bash
# Offline test for .claude/lib/history-index.mjs against a loopback fake Atlassian server
# (fixtures/history-index/fake-atlassian.mjs): full sync, interrupted run and resume by key, the
# agreement and containment refusals (zero requests, no write), nothing written in the checkout but
# the record, account partitions, minimised fields and secret redaction, the LEAK_HIGH_RE mirror,
# sweep and gone, the refresh table, Data Center, Confluence, the lock and the network faults.
# Every token-shaped sample is built at runtime, so no line of this file matches the leak patterns.
set -euo pipefail

ST=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
. "$ST/.claude/lib/portable-lib.sh"
HI="$ST/.claude/lib/history-index.mjs"
TH="$ST/.claude/lib/tracker-history.mjs"
FAKE="$ST/.claude/lib/tests/fixtures/history-index/fake-atlassian.mjs"
WORK=$(mktemp -d)
SRV_PID=""
trap '[ -z "$SRV_PID" ] || { kill "$SRV_PID" 2>/dev/null; wait "$SRV_PID" 2>/dev/null; } || true; rm -rf "$WORK"' EXIT
fail() { echo "history-index-test: FAIL — $*"; exit 1; }
N=0
WRAPPED=0
ok() { N=$((N + 1)); }
pass() { echo "PASS $1"; }
h256() { if command -v shasum >/dev/null 2>&1; then shasum -a 256 | cut -c1-64; else sha256sum | cut -c1-64; fi; }
sha16() { h256 | cut -c1-16; }
OLD="2024-06-01T10:00:00.000Z"
NOW=$(date -u +%Y-%m-%dT%H:%M:%S.000Z)

# ---- the fake server --------------------------------------------------------------------------
DATA="$WORK/data.json"; LOGF="$WORK/req.log"; PORTF="$WORK/port"; VER=0
ISSUES_JQ='[range(1; $n + 1) as $i | {id: (($base + $i) | tostring), key: "\($p)-\($i)", fields: {
  summary: "SUMMARYWORD \($i)",
  issuetype: {name: (if $i % 3 == 0 then "Bug" else "Story" end)},
  status: {name: "Done", statusCategory: {key: "done"}},
  created: "2024-0\(($i % 9) + 1)-01T10:00:00.000Z", updated: $upd, resolutiondate: null,
  components: [{name: (if $i % 2 == 0 then "Core" else "UI" end)}, {name: "Shared"}],
  labels: [],
  issuelinks: (if $i % 10 == 0 then [{type: {name: "Blocks"}, outwardIssue: {key: "\($p)-1"}}] else [] end),
  comment: {total: ($i % 7), comments: [{body: "BODYWORD"}]},
  description: "DESCWORD", assignee: {displayName: "ASSIGNEEWORD"}, reporter: {displayName: "REPORTERWORD"},
  parent: (if $i % 5 == 0 then {key: "\($p)-1", fields: {issuetype: {name: "Epic"}}} else null end)}}]'
mkdata() {  # mkdata <cloud|dc> [<PROJECT>:<count>]… — a fresh data file
  local m=$1 j b=10000 spec; shift
  j=$(jq -n --arg m "$m" '{mode: $m, accounts: {alice: {accountId: "acc-a"}, bob: {accountId: "acc-b"},
    "pat-dc": {name: "dcuser"}}, issues: {}, epic_field: true, confluence: {spaces: {DOC: {id: "9001", pages: []}}}, faults: {}}')
  for spec in "$@"; do
    j=$(jq --arg p "${spec%%:*}" --argjson n "${spec#*:}" --argjson base "$b" --arg upd "$OLD" ".issues[\$p] = $ISSUES_JQ" <<<"$j")
    b=$((b + 10000))
  done
  VER=$((VER + 1)); jq --argjson v "$VER" '.version = $v' <<<"$j" > "$DATA.tmp"; mv "$DATA.tmp" "$DATA"
}
tweak() {  # tweak <jq filter> [jq args…] — a new data version
  local f=$1; shift
  VER=$((VER + 1)); jq "$@" --argjson v "$VER" "$f | .version = \$v" "$DATA" > "$DATA.tmp"; mv "$DATA.tmp" "$DATA"
}
mkdata cloud
: > "$LOGF"
node "$FAKE" --data "$DATA" --log "$LOGF" --port-file "$PORTF" & SRV_PID=$!
for _ in $(seq 1 100); do [ -s "$PORTF" ] && break; sleep 0.1; done
[ -s "$PORTF" ] || fail "the fake server did not start"
PORT=$(cat "$PORTF"); BASE="http://127.0.0.1:$PORT"
nreq() { wc -l < "$LOGF" | tr -d ' '; }
since() { tail -n +"$(( $1 + 1 ))" "$LOGF"; }  # since <line count> — the log lines after it

# ---- fixture repos ------------------------------------------------------------------------------
writeenv() {  # writeenv <repo> <cloud|dc> [user] [jira url] [confluence url]
  local u=${3:-alice} ju=${4:-$BASE} cu=${5:-$BASE/wiki}
  if [ "$2" = dc ]; then
    printf 'JIRA_URL=%s\nJIRA_PERSONAL_TOKEN=%s\nCONFLUENCE_URL=%s\nCONFLUENCE_USERNAME=%s\nCONFLUENCE_API_TOKEN=%s\n' "$ju" pat-dc "$cu" "$u" "tok-$u" > "$1/.env"
  else
    printf 'JIRA_URL=%s\nJIRA_USERNAME=%s\nJIRA_API_TOKEN=%s\nCONFLUENCE_URL=%s\nCONFLUENCE_USERNAME=%s\nCONFLUENCE_API_TOKEN=%s\n' "$ju" "$u" "tok-$u" "$cu" "$u" "tok-$u" > "$1/.env"
  fi
}
th() { local r=$1; shift; (cd "$r" && node "$TH" "$@") >/dev/null; }
gitc() { git -C "$1" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null "${@:2}"; }
fixrepo() {  # fixrepo <dir> <projects, comma-separated> [cloud|dc] [user] — record, consent, commit
  local r=$1 mode=${3:-cloud} p a=()
  mkdir -p "$r/.agents"; git -C "$r" init -q
  writeenv "$r" "$mode" "${4:-alice}"
  echo .env >> "$r/.git/info/exclude"
  for p in ${2//,/ }; do a+=(--project "$p"); done
  th "$r" record --failed mcp-not-connected "${a[@]}"
  th "$r" consent --permitted-by "Client CTO" --on 2026-12-12 --reader "BA team" \
    --site "jira=$BASE" --site "confluence=$BASE/wiki" --space DOC
  gitc "$r" add -A; gitc "$r" commit -qm init
}
snap() {  # snap <dir> — every file and link with its hash or target (ignored files included)
  [ -e "$1" ] || { echo none; return 0; }
  (cd "$1" && find . \( -type f -o -type l \) -not -path './.git/*' | LC_ALL=C sort | while IFS= read -r f; do
    if [ -L "$f" ]; then printf 'L %s %s\n' "$(readlink "$f")" "$f"; else printf '%s %s\n' "$(h256 < "$f")" "$f"; fi
  done)
}
snapall() { [ -e "$1" ] || { echo none; return 0; }; (cd "$1" && find . | LC_ALL=C sort); snap "$1"; }
hi() {  # hi <args…> in $R → RC, OUT, ERR; the checkout must not change outside the record
  local b a
  b=$(snap "$R" | grep -v ' ./.agents/tracker-history.json$' || true)
  set +e; OUT=$(cd "$R" && node "$HI" "$@" 2>"$WORK/err"); RC=$?; set -e; ERR=$(cat "$WORK/err")
  a=$(snap "$R" | grep -v ' ./.agents/tracker-history.json$' || true)
  N=$((N + 1)); WRAPPED=$((WRAPPED + 1))
  [ "$b" = "$a" ] || fail "the checkout changed outside the record ($*)"
  case "$OUT$ERR" in *SUMMARYWORD*|*DESCWORD*|*BODYWORD*|*ASSIGNEEWORD*|*REPORTERWORD*|*TITLEWORD*) fail "output carries issue text: $OUT $ERR" ;; esac
}
rc_is() { [ "$RC" -eq "$1" ] || fail "$2: expected rc $1, got $RC: $OUT / $ERR"; ok; }
out_has() { case "$OUT" in *"$1"*) ok ;; *) fail "$2: expected '$1' in stdout: $OUT / $ERR" ;; esac; }
err_has() { case "$ERR" in *"$1"*) ok ;; *) fail "$2: expected '$1' in stderr: $ERR" ;; esac; }
check() { jq -e "$2" "$1" >/dev/null || fail "$3: '$2' failed on $1"; ok; }
checks() { jq -se "$2" "$1" >/dev/null || fail "$3: '$2' failed on $1"; ok; }
logged() {  # logged <line count> <jq filter over the later lines> <label> [jq args…]
  local l0=$1 f=$2 lab=$3; shift 3
  since "$l0" | jq -se "$@" "$f" >/dev/null || fail "$lab: request log check '$f' failed"; ok
}
jpart() { local f; f=$(ls -d "$HISTORY_INDEX_HOME/127.0.0.1"/*/jira/"$1".jsonl 2>/dev/null | head -1); [ -n "$f" ] || fail "no jira partition for $1"; dirname "$(dirname "$f")"; }
cpart() { local f; f=$(ls -d "$HISTORY_INDEX_HOME/127.0.0.1"/*/confluence/"$1".jsonl 2>/dev/null | head -1); [ -n "$f" ] || fail "no confluence partition for $1"; dirname "$(dirname "$f")"; }
gap() { jq -e --arg s "$2" --arg k "$3" 'any(.gaps[]; .scope == $s and .kind == $k)' "$1/manifest.json" >/dev/null; }
REC() { printf '%s/.agents/tracker-history.json' "$R"; }

# ---- 1. full Cloud sync -------------------------------------------------------------------------
L='full Cloud sync writes minimised rows, manifest and stats'
export HISTORY_INDEX_HOME="$WORK/h1"
mkdata cloud PROJ:120
R="$WORK/r1"; fixrepo "$R" PROJ; R1=$R
hi sync --source jira; rc_is 0 "$L"; out_has 'jira PROJ: complete rows=120 new=120 updated=0' "$L"
P=$(jpart PROJ); F="$P/jira/PROJ.jsonl"
[ "$(wc -l < "$F" | tr -d ' ')" = 120 ] || fail "$L: rows"
checks "$F" '(map(.id) | unique | length) == 120' "$L"
checks "$F" '(map(keys) | unique) == [["comments","components","created","epic","id","key","labels","links","parent","project","resolved","status","status_category","summary","type","updated"]]' "$L"
checks "$F" 'any(.[]; .epic == "PROJ-1") and any(.[]; .links == [{type: "Blocks", dir: "out", key: "PROJ-1"}]) and all(.[]; .comments >= 0)' "$L"
check "$P/manifest.json" '.scopes["jira/PROJ"].watermark != null and (any(.gaps[]; .kind == "not swept") | not) and .deployment == "cloud" and .schema == 1' "$L"
check "$P/jira/stats.json" '(.by_component_month.Shared | to_entries | all(.value | has("issues") and has("defects"))) and (.most_discussed | length > 0 and length <= 20) and (.link_hubs | length > 0 and length <= 20)' "$L"
for d in "$P" "$P/jira" "$P/confluence"; do [ "$(file_mode "$d")" = 700 ] || fail "$L: mode of $d"; done
for f in "$P"/manifest.json "$P"/jira/*; do [ "$(file_mode "$f")" = 600 ] || fail "$L: mode of $f"; done
# a component named like an Object property is counted on its own, never lost or shared
export HISTORY_INDEX_HOME="$WORK/h1c"
mkdata cloud PROJ:3; tweak '.issues.PROJ[0].fields.components = [{name: "constructor"}, {name: "__proto__"}]'
R="$WORK/r1c"; fixrepo "$R" PROJ
hi sync --source jira; rc_is 0 "$L"
check "$(jpart PROJ)/jira/stats.json" '([.by_component_month.constructor[].issues] | add) == 1 and ([.by_component_month["__proto__"][].issues] | add) == 1 and ([.by_component_month.Shared[].issues] | add) == 2' "$L"
ok; pass "$L"

# ---- 2. interrupted and resumed -----------------------------------------------------------------
L='an interrupted run exits 3, records the gap and resumes by key'
export HISTORY_INDEX_HOME="$WORK/h2"
mkdata cloud PROJ:260; tweak '.faults.fail_search_n = 3'
R="$WORK/r2"; fixrepo "$R" PROJ
L0=$(nreq)
hi sync --source jira; rc_is 3 "$L"; out_has 'jira PROJ: incomplete code=http-503 page=3' "$L"
logged "$L0" 'any(.[]; .status == 503)' "$L"
P=$(jpart PROJ)
check "$P/manifest.json" 'any(.gaps[]; .scope == "jira/PROJ" and .kind == "run incomplete") and .scopes["jira/PROJ"].progress.after_key == "PROJ-200"' "$L"
tweak '.faults = {}'
L0=$(nreq)
hi sync --source jira; rc_is 0 "$L"
logged "$L0" '(map(select(.jql))[0].jql) as $q | ($q | contains("key > PROJ-200")) and ($q | contains("updated >=") | not)' "$L"
checks "$P/jira/PROJ.jsonl" '(map(.id) | unique | length) == 260 and length == 260' "$L"
! gap "$P" jira/PROJ 'run incomplete' || fail "$L: gap not cleared"
ok; pass "$L"

# ---- 3. edited mid-walk -------------------------------------------------------------------------
L='an issue edited mid-walk never hides an unchanged issue'
export HISTORY_INDEX_HOME="$WORK/h3"
mkdata cloud PROJ:260; tweak '.faults.edit_after_n = {n: 1, key: "PROJ-5", updated: $u}' --arg u "$NOW"
R="$WORK/r3"; fixrepo "$R" PROJ
hi sync --source jira; rc_is 0 "$L"
P=$(jpart PROJ)
checks "$P/jira/PROJ.jsonl" '(map(.id) | unique | length) == 260 and length == 260' "$L"
WM=$(jq -r '.scopes["jira/PROJ"].watermark' "$P/manifest.json")
LOWER=$(jq -rn --arg w "$WM" '$w | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601 - 86400 | strftime("%Y/%m/%d %H:%M")')
L0=$(nreq)
hi sync --source jira; rc_is 0 "$L"; out_has 'jira PROJ: complete rows=260 new=0 updated=1' "$L"
logged "$L0" 'map(select(.jql))[0].jql | contains($l)' "$L" --arg l "updated >= \"$LOWER\""
checks "$P/jira/PROJ.jsonl" 'length == 260' "$L"
ok; pass "$L"

# ---- 4. agreement refusals ----------------------------------------------------------------------
L='sync refuses without an agreement, with zero requests'
export HISTORY_INDEX_HOME="$WORK/h4"
mkdata cloud PROJ:5
R="$WORK/r4"; mkdir -p "$R/.agents"; git -C "$R" init -q; writeenv "$R" cloud; echo .env >> "$R/.git/info/exclude"
refuse() {  # refuse <stderr text> <hi args…>
  local want=$1 n0 s0; shift
  n0=$(nreq); s0=$(snapall "$HISTORY_INDEX_HOME")
  hi "$@"; rc_is 2 "$L ($want)"; err_has "$want" "$L"
  [ "$(nreq)" = "$n0" ] || fail "$L ($want): a request was made"
  [ "$(snapall "$HISTORY_INDEX_HOME")" = "$s0" ] || fail "$L ($want): the store changed"
  ok
}
refuse 'history-index: no tracker-history record' sync --source jira
th "$R" record --failed mcp-not-connected --project PROJ
refuse 'no client agreement' sync --source jira
th "$R" consent --permitted-by x --on 2026-12-12 --reader y --site "jira=$BASE" --site "confluence=$BASE/wiki" --space DOC
cp "$(REC)" "$WORK/r4.agreed"
th "$R" record --failed mcp-not-connected --project PROJ --project NEWP
refuse 'the agreed Jira projects differ' sync --source jira
refuse 'the agreed Jira projects differ' sync --source confluence
cp "$WORK/r4.agreed" "$(REC)"
writeenv "$R" cloud alice "http://localhost:$PORT"
refuse 'site not agreed for JIRA_URL' sync --source jira
writeenv "$R" cloud alice "$BASE/other"
refuse 'site not agreed for JIRA_URL' sync --source jira
writeenv "$R" cloud alice "$BASE/wiki" "$BASE"
refuse 'site not agreed for JIRA_URL' sync
writeenv "$R" cloud alice "$BASE" "$BASE/wiki/x"
refuse 'site not agreed for CONFLUENCE_URL' sync --source confluence
writeenv "$R" cloud
th "$R" consent --permitted-by x --on 2026-12-12 --reader y --site "jira=$BASE"
refuse 'space not agreed' sync --source confluence
for edit in 'del(.access.readers)' '.access.permitted_on = "x"' '.access.sites = ["zz"]'; do
  jq "$edit" "$WORK/r4.agreed" > "$(REC)"
  refuse 'the client agreement is malformed' sync --source jira
done
pass "$L"

# ---- 5. containment -----------------------------------------------------------------------------
L='the store refuses a home inside a git work tree or a symlinked partition'
R=$R1
contain() {  # contain <home> <stderr text> [node script path]
  local n0 s0; n0=$(nreq); s0=$(snapall "$1")
  export HISTORY_INDEX_HOME="$1"
  hi sync --source jira; rc_is 2 "$L ($2)"; err_has "$2" "$L"
  [ "$(nreq)" = "$n0" ] || fail "$L ($2): a request was made"
  [ "$(snapall "$1")" = "$s0" ] || fail "$L ($2): the store changed"
}
contain "$R/not/yet" 'inside a git work tree'
[ ! -e "$R/not" ] || fail "$L: a directory was created in the checkout"
RU="$(dirname "$R")/$(basename "$R" | tr '[:lower:]' '[:upper:]')"
if [ -e "$RU" ]; then contain "$RU/not/yet" 'inside a git work tree'
else echo "note: case-sensitive volume — the letter-case line is skipped"; fi
ln -s "$ST/.claude/lib" "$WORK/lnlib"
RN="$WORK/r5none"; mkdir -p "$RN"; git -C "$RN" init -q
set +e; o=$(cd "$RN" && node "$WORK/lnlib/history-index.mjs" sync 2>&1); c=$?; set -e
[ "$c" -eq 2 ] && case "$o" in *'no tracker-history record'*) true ;; *) false ;; esac || fail "$L: symlinked script path: rc $c '$o'"
ok
OUTSIDE="$WORK/r5x"; mkdir -p "$OUTSIDE"; git -C "$OUTSIDE" init -q
mkdir -p "$WORK/s2"; ln -s "$OUTSIDE/x" "$WORK/s2/127.0.0.1"
contain "$WORK/s2" 'symlink'
mkdir -p "$WORK/s3/127.0.0.1"; ln -s "$OUTSIDE/y" "$WORK/s3/127.0.0.1/abc"
contain "$WORK/s3" 'symlink'
cp -R "$WORK/h1" "$WORK/s5"; P5=$(HISTORY_INDEX_HOME="$WORK/s5" jpart PROJ)
rm "$P5/jira/PROJ.jsonl"; ln -s "$OUTSIDE/leak.jsonl" "$P5/jira/PROJ.jsonl"
contain "$WORK/s5" 'symlink'
[ ! -e "$OUTSIDE/leak.jsonl" ] || fail "$L: the symlink target was written"
cp -R "$WORK/h1" "$WORK/s6"; P6=$(HISTORY_INDEX_HOME="$WORK/s6" jpart PROJ)
printf 'KEEP' > "$OUTSIDE/linked.txt"; rm "$P6/jira/PROJ.jsonl"; ln "$OUTSIDE/linked.txt" "$P6/jira/PROJ.jsonl"
contain "$WORK/s6" 'unsafe file'
[ "$(cat "$OUTSIDE/linked.txt")" = KEEP ] || fail "$L: the hard-linked file changed"
cp -R "$WORK/h1" "$WORK/s4"; P4=$(HISTORY_INDEX_HOME="$WORK/s4" jpart PROJ); git -C "$P4" init -q
contain "$WORK/s4" 'inside a git work tree'
pass "$L"

# ---- 6. nothing in the checkout but the record --------------------------------------------------
L='sync changes nothing in the checkout but the record'
R=$R1; export HISTORY_INDEX_HOME="$WORK/h1"
hi sync --source jira; rc_is 0 "$L"
[ "$WRAPPED" -gt 10 ] || fail "$L: too few wrapped calls ($WRAPPED)"
st=$(git -C "$R" status --porcelain)
[ -z "$st" ] || [ "$st" = ' M .agents/tracker-history.json' ] || fail "$L: git status '$st'"
! grep -qE '127\.0\.0\.1|PROJ-[0-9]|SUMMARYWORD' "$(REC)" || fail "$L: the record holds a host, key or summary"
ok; pass "$L"

# ---- 7. two accounts ----------------------------------------------------------------------------
L='two accounts write two partitions'
export HISTORY_INDEX_HOME="$WORK/h7"
mkdata cloud PROJ:10
tweak '.accounts.alice.visible = [range(1; 11) | "PROJ-\(.)"] | .accounts.bob.visible = [range(1; 6) | "PROJ-\(.)"]'
R="$WORK/r7"; fixrepo "$R" PROJ
hi sync --source jira; rc_is 0 "$L"
FA=$(printf 'http://127.0.0.1:%s\nacc-a' "$PORT" | sha16); FB=$(printf 'http://127.0.0.1:%s\nacc-b' "$PORT" | sha16)
PA="$HISTORY_INDEX_HOME/127.0.0.1/$FA"
[ "$(wc -l < "$PA/jira/PROJ.jsonl" | tr -d ' ')" = 10 ] || fail "$L: alice rows"
sleep 1; touch "$WORK/r7.mark"
writeenv "$R" cloud bob
hi sync --source jira; rc_is 0 "$L"
[ "$(wc -l < "$HISTORY_INDEX_HOME/127.0.0.1/$FB/jira/PROJ.jsonl" | tr -d ' ')" = 5 ] || fail "$L: bob rows"
[ "$(find "$HISTORY_INDEX_HOME/127.0.0.1" -mindepth 1 -maxdepth 1 -type d -not -name '.*' | wc -l | tr -d ' ')" = 2 ] || fail "$L: partitions"
[ -z "$(find "$PA" -newer "$WORK/r7.mark")" ] || fail "$L: bob's sync touched alice's partition"
ok; pass "$L"

# ---- 8. redaction and no issue text -------------------------------------------------------------
L='secrets are redacted and no output carries issue text'
export HISTORY_INDEX_HOME="$WORK/h8"
A=ATA; TOK="${A}TT$(printf 'q%.0s' $(seq 1 24))"
PG=postgres; URLS="${PG}://us""er:pw@db"
a=ata; NEWTOK="${a}tt_$(printf 'q%.0s' $(seq 1 24))"
mkdata cloud PROJ:10
tweak '.issues.PROJ[1].fields.summary = $t | .issues.PROJ[2].fields.summary = ("see " + $u) | .issues.PROJ[5].fields.labels = [$t]
  | .issues.PROJ[3].fields.status.name = $t | .issues.PROJ[4].fields.summary = $n' --arg t "$TOK" --arg u "$URLS" --arg n "$NEWTOK"
R="$WORK/r8"; fixrepo "$R" PROJ
hi sync --source jira; rc_is 0 "$L"; out_has 'redactions: 5' "$L"
for v in "$TOK" "$URLS" "$NEWTOK"; do ! grep -rqF -- "$v" "$HISTORY_INDEX_HOME" || fail "$L: a secret reached the store"; done
P=$(jpart PROJ)
checks "$P/jira/PROJ.jsonl" 'any(.[]; .key == "PROJ-2" and .summary == "[redacted]") and any(.[]; .key == "PROJ-4" and .status == "[redacted]") and any(.[]; .key == "PROJ-6" and .labels == ["[redacted]"])' "$L"
check "$P/manifest.json" 'any(.redactions[]; . == {source: "jira", id: "10002", key: "PROJ-2", field: "summary", class: "leak-high"}) and any(.redactions[]; .key == "PROJ-5" and .class == "atlassian-token") and (.redactions | length) == 5' "$L"
! grep -rqE 'DESCWORD|BODYWORD|ASSIGNEEWORD|REPORTERWORD' "$HISTORY_INDEX_HOME" || fail "$L: a personal or body field reached the store"
hi status; rc_is 0 "$L"; out_has "partition " "$L"; out_has 'redactions: 5' "$L"
pass "$L"

# ---- 9. the mirror of LEAK_HIGH_RE --------------------------------------------------------------
L='the secret scan mirrors LEAK_HIGH_RE'
(
  . "$ST/.claude/hooks/lib/leak-patterns.sh"
  want="${LEAK_HIGH_RE//\[:space:\]/\\s}"
  got=$(HI_PATH="$HI" node --input-type=module -e "import(process.env.HI_PATH).then((m) => process.stdout.write(m.LEAK_HIGH_SRC))")
  [ "$want" = "$got" ] || { echo "history-index-test: FAIL — $L: the JS source drifted from LEAK_HIGH_RE"; exit 1; }
  G="gh""p_$(printf 'a%.0s' $(seq 1 36))"; K="AK""IA$(printf 'B%.0s' $(seq 1 16))"
  for s in "$TOK" "$URLS" "$G" "$K" 'hello world' 'postgres://host/db' "${A}TTabcde"; do
    if printf %s "$s" | LC_ALL=C grep -Eq -- "$LEAK_HIGH_RE"; then g=true; else g=false; fi
    n=$(S="$s" HI_PATH="$HI" node --input-type=module -e "import(process.env.HI_PATH).then((m) => process.stdout.write(String(m.redactText(process.env.S).hit)))")
    [ "$g" = "$n" ] || { echo "history-index-test: FAIL — $L: grep says $g, the import says $n"; exit 1; }
  done
)
N=$((N + 8)); pass "$L"

# ---- 10. sweep ----------------------------------------------------------------------------------
L='a complete sweep marks gone; an interrupted sweep marks nothing'
export HISTORY_INDEX_HOME="$WORK/h10"
mkdata cloud PROJ:30
R="$WORK/r10"; fixrepo "$R" PROJ
hi sync --source jira; rc_is 0 "$L"
P=$(jpart PROJ); F="$P/jira/PROJ.jsonl"
jq '.issues.PROJ[] | select(.key == "PROJ-7")' "$DATA" > "$WORK/p7.json"
tweak '.issues.PROJ |= map(select(.key != "PROJ-7"))'
hi sync --source jira --sweep; rc_is 0 "$L"
checks "$F" 'any(.[]; .key == "PROJ-7" and (.gone | type) == "string") and ([.[] | select(.gone)] | length) == 1' "$L"
check "$P/manifest.json" '.scopes["jira/PROJ"].gone == 1 and (any(.gaps[]; .kind == "not swept") | not)' "$L"
tweak '.issues.PROJ |= map(select(.key != "PROJ-8")) | .faults.fail_keyonly_n = 1'
L0=$(nreq)
hi sync --source jira --sweep; rc_is 3 "$L"
logged "$L0" 'any(.[]; .status == 503)' "$L"
checks "$F" 'any(.[]; .key == "PROJ-8" and (has("gone") | not))' "$L"
gap "$P" jira/PROJ 'not swept' || fail "$L: an interrupted sweep cleared 'not swept'"
NEWI=$(jq -c --arg u "$OLD" '.issues.PROJ[0] | .id = "19900" | .key = "PROJ-900" | .fields.updated = $u' "$DATA")
tweak '.faults = {} | .issues.PROJ += [$i]' --argjson i "$NEWI"
hi sync --source jira --sweep; rc_is 0 "$L"
checks "$F" 'any(.[]; .key == "PROJ-900" and .summary != null and (has("gone") | not))' "$L"
! gap "$P" jira/PROJ 'unindexed after sweep' || fail "$L: unexpected unindexed gap"
NEWI=$(jq -c '.issues.PROJ[0] | .id = "19901" | .key = "PROJ-901"' "$DATA")
tweak '.faults = {fail_keyin: true} | .issues.PROJ += [$i]' --argjson i "$NEWI"
L0=$(nreq)
hi sync --source jira --sweep; rc_is 0 "$L"
logged "$L0" 'any(.[]; .status == 503)' "$L"
check "$P/manifest.json" 'any(.gaps[]; .kind == "unindexed after sweep" and .detail == "1")' "$L"
checks "$F" 'all(.[]; .key != "PROJ-901")' "$L"
check "$(REC)" '.count == 30 and .bound == "exact"' "$L"
NEWI=$(jq -c '.issues.PROJ[0] | .id = "19902" | .key = "PROJ-902"' "$DATA")
tweak '.faults = {key_in_drop: ["PROJ-902"]} | .issues.PROJ += [$i]' --argjson i "$NEWI"
hi sync --source jira --sweep; rc_is 0 "$L"
check "$P/manifest.json" 'any(.gaps[]; .kind == "unindexed after sweep" and .detail == "1")' "$L"
checks "$F" 'all(.[]; .key != "PROJ-902") and any(.[]; .key == "PROJ-901")' "$L"
check "$(REC)" '.count == 31' "$L"
tweak '.faults = {} | .issues.PROJ += [$i | .fields.summary = "SUMMARYWORD back"]' --argjson i "$(cat "$WORK/p7.json")"
hi sync --source jira --sweep; rc_is 0 "$L"
checks "$F" 'any(.[]; .key == "PROJ-7" and .summary == "SUMMARYWORD back" and (has("gone") | not))' "$L"
# a contradicting empty page: on a sweep (cloud), and on a first walk (cloud and dc)
GONE0=$(jq -s '[.[] | select(.gone)] | length' "$F"); cp "$(REC)" "$WORK/r10.rec"
tweak '.faults = {empty_contradicts: true}'
hi sync --source jira --sweep; rc_is 3 "$L"; out_has 'code=unreadable-page' "$L"
[ "$(jq -s '[.[] | select(.gone)] | length' "$F")" = "$GONE0" ] || fail "$L: a contradicting page marked rows gone"
cmp -s "$WORK/r10.rec" "$(REC)" || fail "$L: the record changed"
for mode in cloud dc; do
  export HISTORY_INDEX_HOME="$WORK/h10$mode"
  mkdata "$mode" PROJ:30; tweak '.faults = {empty_contradicts: true}'
  R="$WORK/r10$mode"; fixrepo "$R" PROJ "$mode"; cp "$(REC)" "$WORK/r10$mode.rec"
  hi sync --source jira; rc_is 3 "$L ($mode)"; out_has 'code=unreadable-page' "$L ($mode)"
  cmp -s "$WORK/r10$mode.rec" "$(REC)" || fail "$L ($mode): the record changed"
done
pass "$L"

# ---- 11. the refresh table ----------------------------------------------------------------------
L='the refresh follows its transition table'
export HISTORY_INDEX_HOME="$WORK/h11"
mkdata cloud PROJ:600
R="$WORK/r11"; fixrepo "$R" PROJ
hi sync --source jira; rc_is 0 "$L"; out_has 'threshold: required (600 exact)' "$L"
check "$(REC)" '.state == "required" and .bound == "exact" and .count == 600 and .method == "index sync (REST), unique ids"' "$L"
cp "$(REC)" "$WORK/r11.rec"
hi sync --source jira; rc_is 0 "$L"; out_has 'threshold: not re-evaluated — run sync --sweep' "$L"
cmp -s "$WORK/r11.rec" "$(REC)" || fail "$L: a delta changed the record"
export HISTORY_INDEX_HOME="$WORK/h11b"
mkdata cloud PROJ:501
R="$WORK/r11b"; fixrepo "$R" PROJ
hi sync --source jira; rc_is 0 "$L"; out_has 'threshold: required (501 exact)' "$L"
tweak '.issues.PROJ |= map(select(.key != "PROJ-2" and .key != "PROJ-3" and .key != "PROJ-4"))'
cp "$(REC)" "$WORK/r11b.rec"
hi sync --source jira; rc_is 0 "$L"
cmp -s "$WORK/r11b.rec" "$(REC)" || fail "$L: a delta after deletions changed the record"
hi sync --source jira --sweep; rc_is 0 "$L"
check "$(REC)" '.count == 498 and .bound == "exact" and .state == "required" and (.review | startswith("count fell to 498"))' "$L"
export HISTORY_INDEX_HOME="$WORK/h11c"
mkdata cloud PROJ:600; tweak '.faults.fail_search_n = 4'
R="$WORK/r11c"; fixrepo "$R" PROJ; cp "$(REC)" "$WORK/r11c.rec"
hi sync --source jira; rc_is 3 "$L"; out_has 'threshold: not re-evaluated — enumeration incomplete' "$L"
cmp -s "$WORK/r11c.rec" "$(REC)" || fail "$L: an incomplete enumeration below the threshold changed the record"
export HISTORY_INDEX_HOME="$WORK/h11d"
mkdata cloud PROJ:600; tweak '.faults.delay_ms = {serverInfo: 1500}'
R="$WORK/r11d"; fixrepo "$R" PROJ
(set +e; cd "$R"; node "$HI" sync --source jira > "$WORK/r11d.out" 2>&1; echo $? > "$WORK/r11d.rc") &
BG=$!
sleep 0.7
th "$R" record --failed mcp-error --project NEWP
wait "$BG"
[ "$(cat "$WORK/r11d.rc")" = 0 ] || fail "$L: the background sync failed: $(cat "$WORK/r11d.out")"
grep -qF 'threshold: not re-evaluated — the record changed during the sync' "$WORK/r11d.out" || fail "$L: no stale-record line"
check "$(REC)" '.scope.jira_projects == ["NEWP"] and .count == null' "$L"
export HISTORY_INDEX_HOME="$WORK/h11e"
mkdata cloud PROJ:300 PRJB:300; tweak '.faults.fail_search_n = 2'
R="$WORK/r11e"; fixrepo "$R" PROJ,PRJB; cp "$(REC)" "$WORK/r11e.rec"
hi sync --source jira; rc_is 3 "$L"; out_has 'jira PRJB: incomplete' "$L"
cmp -s "$WORK/r11e.rec" "$(REC)" || fail "$L: a split enumeration below the threshold changed the record"
tweak '.faults = {}'
hi sync --source jira; rc_is 0 "$L"; out_has 'threshold: required (600 exact)' "$L"
check "$(REC)" '.per_project.PROJ.keys == 300 and .per_project.PRJB.keys == 300 and .bound == "exact"' "$L"
# a first sync whose sweep fails keeps the walk's complete enumeration
export HISTORY_INDEX_HOME="$WORK/h11f"
mkdata cloud PROJ:30; tweak '.faults.fail_keyonly_n = 1'
R="$WORK/r11f"; fixrepo "$R" PROJ
hi sync --source jira --sweep; rc_is 3 "$L"; out_has 'jira PROJ: sweep incomplete' "$L"; out_has 'threshold: optional (30 exact)' "$L"
check "$(REC)" '.state == "optional" and .count == 30 and .bound == "exact"' "$L"
pass "$L"

# ---- 12. Data Center ----------------------------------------------------------------------------
L='Data Center pages by key and reads the Epic Link field'
export HISTORY_INDEX_HOME="$WORK/h12"
mkdata dc PROJ:20; tweak '.issues.PROJ[2].fields.customfield_10014 = "PROJ-1"'
R="$WORK/r12"; fixrepo "$R" PROJ dc
L0=$(nreq)
hi sync --source jira; rc_is 0 "$L"
logged "$L0" 'map(select(.method == "POST")) | length >= 2 and all(.path == "/rest/api/2/search" and .startAt == 0) and (.[1].jql | contains("key > PROJ-20"))' "$L"
P=$(jpart PROJ)
checks "$P/jira/PROJ.jsonl" 'any(.[]; .key == "PROJ-3" and .epic == "PROJ-1")' "$L"
! gap "$P" jira/PROJ 'epic unresolved' || fail "$L: epic gap with the field present"
tweak '.epic_field = false'
hi sync --source jira; rc_is 0 "$L"
gap "$P" jira/PROJ 'epic unresolved' || fail "$L: no epic unresolved gap"
ok; pass "$L"

# ---- 13. Confluence -----------------------------------------------------------------------------
L='Confluence pages list by cursor, mark gone and resume'
export HISTORY_INDEX_HOME="$WORK/h13"
mkdata cloud PROJ:5
R="$WORK/r13"; fixrepo "$R" PROJ
# A space with no current page completes empty (no store file was ever appended to).
hi sync --source confluence; rc_is 0 "$L"; out_has 'confluence DOC: complete pages=0 gone=0' "$L"
tweak '.confluence.spaces.DOC.pages = [range(1; 261) | {id: "p\(.)", status: "current", title: "TITLEWORD \(.)", parentId: null,
  createdAt: "2024-01-01T00:00:00Z", version: {number: 1, createdAt: "2024-0\((. % 9) + 1)-02T00:00:00Z"}}]'
L0=$(nreq)
hi sync --source confluence; rc_is 0 "$L"; out_has 'confluence DOC: complete pages=260 gone=0' "$L"
logged "$L0" 'map(select(.path | endswith("/pages"))) | length == 2 and (.[1].cursor != null)' "$L"
C=$(cpart DOC); CF="$C/confluence/DOC.jsonl"
checks "$CF" 'length == 260 and (map(keys) | unique) == [["created","id","parent_id","space","status","title","updated","version"]] and all(.[]; .title | startswith("TITLEWORD"))' "$L"
check "$C/confluence/stats.json" '.by_space_month.DOC | length > 0' "$L"
live() { jq -s '[.[] | select(.gone | not)] | length' "$CF"; }
goneids() { jq -sc '[.[] | select(.gone) | .id]' "$CF"; }
tweak '.confluence.spaces.DOC.pages |= map(select(.id != "p7"))'
hi sync --source confluence; rc_is 0 "$L"; out_has 'confluence DOC: complete pages=259 gone=1' "$L"
tweak '.faults.fail_search_n = 2'
hi sync --source confluence; rc_is 3 "$L"
gap "$C" confluence/DOC 'run incomplete' || fail "$L: no run incomplete gap"
check "$C/manifest.json" '.scopes["confluence/DOC"].progress.cursor == "250"' "$L"
tweak '.faults = {}'
L0=$(nreq)
hi sync --source confluence; rc_is 0 "$L"
logged "$L0" 'map(select(.path | endswith("/pages")))[0].cursor == "250"' "$L"
[ "$(live)" = 259 ] && [ "$(goneids)" = '["p7"]' ] || fail "$L: resume: live $(live) gone $(goneids)"
! gap "$C" confluence/DOC 'run incomplete' || fail "$L: the gap was not cleared"
tweak '.faults.fail_search_n = 2'
hi sync --source confluence; rc_is 3 "$L"
tweak '.faults = {bad_cursor: "250"}'
L0=$(nreq)
hi sync --source confluence; rc_is 0 "$L"
logged "$L0" 'map(select(.path | endswith("/pages"))) | (.[0].cursor == "250" and .[0].status == 400) and (.[1] | has("cursor") | not)' "$L"
[ "$(live)" = 259 ] && [ "$(goneids)" = '["p7"]' ] || fail "$L: restart: live $(live) gone $(goneids)"
tweak '.faults = {next_override: "/wiki/api/v2/spaces/9001/pages?cursor=250&limit=250&status=current"}'
L0=$(nreq)
hi sync --source confluence; rc_is 3 "$L"; out_has 'code=repeated-token' "$L"
logged "$L0" 'map(select(.path | endswith("/pages"))) | length <= 3' "$L"
[ "$(goneids)" = '["p7"]' ] || fail "$L: a repeated cursor marked pages gone"
for nx in '/wiki/api/v2/spaces/9002/pages?cursor=2' '/other/api/v2/spaces/9001/pages?cursor=2'; do
  tweak '.faults = {next_override: $n}' --arg n "$nx"
  L0=$(nreq)
  hi sync --source confluence
  logged "$L0" 'any(.[]; .path == "/wiki/api/v2/spaces/9001/pages" and .cursor == "2") and all(.[]; (.path | test("9002|/other")) | not)' "$L"
done
tweak '.confluence = "unsupported"'
hi sync; rc_is 0 "$L"; out_has 'confluence DOC: unsupported (not Confluence Cloud)' "$L"; out_has 'jira PROJ: complete' "$L"
gap "$(jpart PROJ)" confluence/DOC 'source unsupported' || fail "$L: no source unsupported gap"
pass "$L"

L='a Confluence-only sync records a 404 as source unsupported'
export HISTORY_INDEX_HOME="$WORK/h13u"
hi sync --source confluence; rc_is 0 "$L"; out_has 'confluence DOC: unsupported (not Confluence Cloud)' "$L"
hi status; rc_is 0 "$L"; out_has 'gap confluence/DOC source unsupported' "$L"
pass "$L"

L='a Confluence failure after the Jira side ends the run incomplete, not refused'
export HISTORY_INDEX_HOME="$WORK/h13f"
tweak '.confluence = {spaces: {DOC: {id: "9001", pages: []}}} | .faults = {fail_spaces: 503}'
hi sync; rc_is 3 "$L"; out_has 'jira PROJ: complete' "$L"; out_has 'threshold:' "$L"
out_has 'confluence DOC: incomplete code=http-503 page=0' "$L"; out_has 'redactions:' "$L"
gap "$(jpart PROJ)" confluence/DOC 'run incomplete' || fail "$L: no run incomplete gap"
hi status; out_has 'gap confluence/DOC run incomplete http-503 page 0' "$L"
tweak '.faults = {conf_identity: null}'
hi sync; rc_is 3 "$L"; out_has 'jira PROJ: complete' "$L"; out_has 'confluence DOC: incomplete code=identity-unresolved page=0' "$L"
tweak '.faults = {}'
hi sync; rc_is 0 "$L"; out_has 'confluence DOC: complete' "$L"
! gap "$(jpart PROJ)" confluence/DOC 'run incomplete' || fail "$L: the gap was not cleared"
pass "$L"

# ---- 14. the lock -------------------------------------------------------------------------------
L='a second sync refuses while a live lock is held'
export HISTORY_INDEX_HOME="$WORK/h14"
mkdata cloud PROJ:5
R="$WORK/r14"; fixrepo "$R" PROJ
LK="$HISTORY_INDEX_HOME/127.0.0.1/.lock"
mkdir -p "$LK"; printf '{"pid": %s, "nonce": "t"}\n' "$$" > "$LK/owner"
n0=$(nreq); hi sync --source jira; rc_is 2 "$L"; err_has 'locked by a running sync' "$L"; [ "$(nreq)" = "$n0" ] || fail "$L: a request under a live lock"
rm "$LK/owner"
hi sync --source jira; rc_is 2 "$L"; err_has 'locked by a running sync' "$L"
printf '{"pid": 99999999, "nonce": "t"}\n' > "$LK/owner"
hi sync --source jira; rc_is 0 "$L"; out_has 'lock: stale lock of pid 99999999 taken over' "$L"
[ ! -e "$LK" ] && [ ! -e "$LK.guard" ] || fail "$L: the lock was left behind"
mkdir -p "$LK"; printf '{"pid": 99999999, "nonce": "t"}\n' > "$LK/owner"
tweak '.faults.delay_ms = {serverInfo: 500}'
L0=$(nreq)
(set +e; cd "$R"; node "$HI" sync --source jira > "$WORK/c1.out" 2>&1; echo $? > "$WORK/c1.rc") &
B1=$!
(set +e; cd "$R"; node "$HI" sync --source jira > "$WORK/c2.out" 2>&1; echo $? > "$WORK/c2.rc") &
B2=$!
wait "$B1" "$B2"
rcs=$(cat "$WORK/c1.rc" "$WORK/c2.rc" | LC_ALL=C sort | tr '\n' ' ')
[ "$rcs" = '0 2 ' ] || fail "$L: contenders ended '$rcs'"
cat "$WORK/c1.out" "$WORK/c2.out" | grep -qF 'locked by a running sync' || fail "$L: the loser did not name the lock"
logged "$L0" 'map(select(.path == "/rest/api/2/serverInfo")) | length == 1' "$L"
mkdir -p "$LK.guard"
n0=$(nreq); hi sync --source jira; rc_is 2 "$L"; err_has 'store guard held' "$L"; [ "$(nreq)" = "$n0" ] || fail "$L: a request under a held guard"
rmdir "$LK.guard"
pass "$L"

# ---- 15. network faults, a missing key, identity ------------------------------------------------
L='429 is retried, a redirect ends the run incomplete, a missing key is named'
export HISTORY_INDEX_HOME="$WORK/h15"
mkdata cloud PROJ:5; tweak '.faults.rate_limit_n = 1'
R="$WORK/r15"; fixrepo "$R" PROJ
L0=$(nreq)
hi sync --source jira; rc_is 0 "$L"
logged "$L0" 'any(.[]; .status == 429)' "$L"
tweak '.faults = {redirect_n: 1}'
L0=$(nreq)
hi sync --source jira; rc_is 3 "$L"; out_has 'code=redirect' "$L"
logged "$L0" 'any(.[]; .status == 302)' "$L"
printf 'JIRA_URL=%s\nJIRA_USERNAME=alice\nCONFLUENCE_URL=%s/wiki\n' "$BASE" "$BASE" > "$R/.env"
hi sync --source jira; rc_is 2 "$L"; err_has 'JIRA_API_TOKEN' "$L"
case "$ERR" in *alice*|*127.0.0.1*) fail "$L: a .env value was printed" ;; esac
writeenv "$R" cloud
for mode in cloud dc conf; do
  export HISTORY_INDEX_HOME="$WORK/h15$mode"
  if [ "$mode" = dc ]; then mkdata dc PROJ:5; R="$WORK/r15dc"; fixrepo "$R" PROJ dc; else mkdata cloud PROJ:5; R="$WORK/r15"; fi
  tweak '.faults = {identity: null}'
  L0=$(nreq)
  if [ "$mode" = conf ]; then hi sync --source confluence; else hi sync --source jira; fi
  rc_is 2 "$L ($mode)"; err_has 'identity unresolved' "$L ($mode)"
  [ -z "$(find "$HISTORY_INDEX_HOME/127.0.0.1" -mindepth 1 -maxdepth 1 -not -name '.*' 2>/dev/null)" ] || fail "$L ($mode): a partition was created"
  logged "$L0" 'all(.[]; (.path | test("search|/pages")) | not)' "$L ($mode)"
done
pass "$L"

# ---- 16. a failed delta run keeps the watermark -------------------------------------------------
L='a failed delta run keeps the previous watermark and resumes'
export HISTORY_INDEX_HOME="$WORK/h21"
mkdata cloud PROJ:260; tweak '.issues.PROJ |= map(.fields.updated = $u)' --arg u "$NOW"
R="$WORK/r21"; fixrepo "$R" PROJ
hi sync --source jira; rc_is 0 "$L"
P=$(jpart PROJ)
WM=$(jq -r '.scopes["jira/PROJ"].watermark' "$P/manifest.json")
[ -n "$WM" ] && [ "$WM" != null ] || fail "$L: no watermark after a complete sync"
tweak '.faults.fail_search_n = 2'
hi sync --source jira; rc_is 3 "$L"; out_has 'jira PROJ: incomplete code=http-503 page=2' "$L"
jq -e --arg w "$WM" '.scopes["jira/PROJ"] | .watermark == $w and .progress.lower != null and .progress.after_key != null' \
  "$P/manifest.json" >/dev/null || fail "$L: the failed delta moved the watermark or kept no progress"
ok
gap "$P" jira/PROJ 'run incomplete' || fail "$L: no run incomplete gap"
ok
tweak '.faults = {}'
L0=$(nreq)
hi sync --source jira; rc_is 0 "$L"
logged "$L0" '(map(select(.jql))[0].jql) as $q | ($q | contains("key > ")) and ($q | contains("updated >="))' "$L"
jq -e --arg w "$WM" '.scopes["jira/PROJ"] | .watermark > $w and .progress == null' "$P/manifest.json" >/dev/null \
  || fail "$L: the resumed run did not advance the watermark"
ok
! gap "$P" jira/PROJ 'run incomplete' || fail "$L: gap not cleared"
ok; pass "$L"

# ---- 17. the overlap re-read is not counted -----------------------------------------------------
L='an overlap re-read of an unchanged row is not counted updated'
export HISTORY_INDEX_HOME="$WORK/h22"
mkdata cloud PROJ:30; tweak '.issues.PROJ |= map(.fields.updated = $u)' --arg u "$NOW"
R="$WORK/r22"; fixrepo "$R" PROJ
hi sync --source jira; rc_is 0 "$L"; out_has 'jira PROJ: complete rows=30 new=30 updated=0' "$L"
hi sync --source jira; rc_is 0 "$L"; out_has 'jira PROJ: complete rows=30 new=0 updated=0' "$L"
LATER=$(jq -rn --arg n "$NOW" '$n | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601 + 60 | strftime("%Y-%m-%dT%H:%M:%S.000Z")')
tweak '.issues.PROJ |= map(if .key == "PROJ-3" then .fields.updated = $l else . end)' --arg l "$LATER"
hi sync --source jira; rc_is 0 "$L"; out_has 'jira PROJ: complete rows=30 new=0 updated=1' "$L"
pass "$L"

echo "history-index-test: OK ($N checks)"
