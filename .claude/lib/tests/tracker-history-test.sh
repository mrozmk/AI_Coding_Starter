#!/usr/bin/env bash
# Offline test for .claude/lib/tracker-history.mjs: the setup count through the real reader
# (jira-search-read.mjs), the exactness rules, the state table with previous and review, the
# closed failure codes, consent and its site fingerprints, show — and the contract literals of
# /setup:start, the egress settlement and the references. Every fixture is a throwaway git repo;
# no output may carry issue text, a host, an issue key or a token.
set -euo pipefail

ST=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
. "$ST/.claude/lib/portable-lib.sh"
TH="$ST/.claude/lib/tracker-history.mjs"
jr() { node "$ST/.claude/lib/jira-search-read.mjs" "$@"; }
jrq() { jr "$@" >/dev/null 2>&1 || true; }  # fixture setup: the reader's own lines are not checked
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
fail() { echo "tracker-history-test: FAIL — $*"; exit 1; }
N=0
run() {  # run <repo> <tracker-history args…> → RC, OUT (stdout+stderr)
  local r=$1; shift
  set +e; OUT=$(cd "$r" && node "$TH" "$@" 2>&1); RC=$?; set -e; N=$((N + 1))
  case "$OUT" in *SECRETWORD*|*127.0.0.1*|*acme.example*|*PROJ-*|*tok_LEAK*) fail "output leaked: $OUT" ;; esac
}
rjq() {  # rjq <repo> <jq filter> <label> — a check on the committed record
  N=$((N + 1))
  jq -e "$2" "$1/.agents/tracker-history.json" >/dev/null || fail "$3: record check '$2' failed: $(cat "$1/.agents/tracker-history.json")"
}
rc_is() { [ "$RC" -eq "$1" ] || fail "$2: expected rc $1, got $RC: $OUT"; }
has() { case "$OUT" in *"$1"*) ;; *) fail "$2: expected '$1' in: $OUT" ;; esac; }
pass() { echo "PASS $1"; }
sha16() { if command -v shasum >/dev/null 2>&1; then shasum -a 256 | cut -c1-16; else sha256sum | cut -c1-16; fi; }
TODAY=$(date -u +%F)

fixrepo() { mkdir -p "$1"; git -C "$1" init -q; mkdir -p "$1/.agents"; }
mkpage() {  # mkpage <file> <first> <count> [token] [total] [start_at] — keys <PFX>-n (PFX defaults to PROJ)
  local tok=${4:-} total=${5:-} start=${6:-0}
  [ -n "$total" ] || total=-1
  jq -n --arg p "${PFX:-PROJ}" --argjson first "$2" --argjson count "$3" --arg tok "$tok" --arg total "$total" \
    --argjson start "$start" '
    {start_at: $start, max_results: 50,
     issues: [range($first; $first + $count) | {key: "\($p)-\(.)", fields: {summary: "SECRETWORD s\(.)"}}]}
    + (if $total == "-" then {} else {total: ($total | tonumber)} end)
    + (if $tok == "" then {} else {next_page_token: $tok} end)' > "$1"
}
addkey() { jq --arg k "$2" '.issues += [{key: $k, fields: {summary: "SECRETWORD extra"}}]' "$1" > "$1.tmp"; mv "$1.tmp" "$1"; }
CAP=$(node "$TH" threshold)
[ "$CAP" = 500 ] || fail "threshold prints '$CAP'"

# tokread <state> <keys> [max-keys] — a token-paged read of <keys> keys in pages of 50; the last page
# has no token. Stops where the reader stops (capped / done).
tokread() {
  local s=$1 n=$2 mk=${3:-$CAP} i=1 p=0 left tok line
  while :; do
    p=$((p + 1)); left=$((n - i + 1))
    if [ "$left" -gt 50 ]; then tok="t$p"; mkpage "$s.p$p" "$i" 50 "$tok"; i=$((i + 50))
    else tok=""; mkpage "$s.p$p" "$i" "$left"; i=$((i + left)); fi
    set +e; line=$(jr page --state "$s" --page "$s.p$p" --max-keys "$mk"); set -e
    case "$line" in next*) ;; *) LAST="$line"; return 0 ;; esac
  done
}

# ---- 1. 600 issues → required ------------------------------------------------------------------
L='600-issue count through the reader records required'
R1="$WORK/r1"; fixrepo "$R1"; S="$WORK/s1.json"
i=1
for p in $(seq 1 12); do
  if [ "$p" -lt 12 ]; then mkpage "$WORK/c1.$p" "$i" 50 "t$p"; else mkpage "$WORK/c1.$p" "$i" 50; fi
  i=$((i + 50))
  set +e; line=$(jr page --state "$S" --page "$WORK/c1.$p" --max-keys "$(node "$TH" threshold)"); prc=$?; set -e
  if [ "$p" -le 10 ]; then
    case "$line" in "next page_token=t$p") ;; *) fail "$L: page $p printed '$line'" ;; esac
  else
    [ "$line" = 'capped keys=550' ] && [ "$prc" -eq 3 ] || fail "$L: page 11 printed '$line' rc $prc"
    break
  fi
done
run "$R1" record --limit 50 --project "PROJ=$S"; rc_is 0 "$L"; has 'tracker history: required — 550 lower' "$L"
rjq "$R1" '.state=="required" and .bound=="lower" and .count==550 and .scope.jira_projects==["PROJ"] and (.counted_at|test("Z$")) and .method=="mcp jira_search, unique keys" and .threshold==500 and .schema==1' "$L"
pass "$L"

# ---- 2. 499 exact → optional --------------------------------------------------------------------
L='499-issue exact count records optional'
R2="$WORK/r2"; fixrepo "$R2"; S="$WORK/s2.json"
tokread "$S" 499; [ "$LAST" = 'done keys=499' ] || fail "$L: reader ended '$LAST'"
run "$R2" record --limit 50 --project "PROJ=$S"; rc_is 0 "$L"
rjq "$R2" '.state=="optional" and .bound=="exact" and .count==499 and .per_project.PROJ.status=="exact"' "$L"
pass "$L"

# ---- 3. fail → count unknown --------------------------------------------------------------------
L='a read ended by fail records count unknown'
R3="$WORK/r3"; fixrepo "$R3"; S="$WORK/s3.json"
mkpage "$WORK/c3.1" 1 20 t1; jrq page --state "$S" --page "$WORK/c3.1"
jrq fail --state "$S" --reason "MCP error"
run "$R3" record --limit 50 --project "PROJ=$S"; rc_is 0 "$L"
rjq "$R3" '.state=="count unknown" and .bound=="lower" and .per_project.PROJ=={status:"failed", keys:20, code:"mcp-error"}' "$L"
pass "$L"

# ---- 4. a single full page is a lower bound -----------------------------------------------------
L='a single full page without a token is a lower bound'
R4="$WORK/r4"; fixrepo "$R4"
S="$WORK/s4a.json"; mkpage "$WORK/c4a" 1 50
line=$(jr page --state "$S" --page "$WORK/c4a" || true); [ "$line" = 'done keys=50' ] || fail "$L: '$line'"
run "$R4" record --limit 50 --project "PROJ=$S"; rc_is 0 "$L"
rjq "$R4" '.bound=="lower" and .state=="count unknown" and .count==50' "$L"
S="$WORK/s4b.json"; mkpage "$WORK/c4b" 1 30; jrq page --state "$S" --page "$WORK/c4b"
run "$R4" record --limit 50 --project "PROJ=$S"; rc_is 0 "$L"
rjq "$R4" '.bound=="exact" and .count==30 and .state=="optional"' "$L"
S="$WORK/s4c.json"; mkpage "$WORK/c4c" 1 49; addkey "$WORK/c4c" PROJ-1
line=$(jr page --state "$S" --page "$WORK/c4c" || true); [ "$line" = 'done keys=49' ] || fail "$L: dup page '$line'"
R4b="$WORK/r4b"; fixrepo "$R4b"
run "$R4b" record --limit 50 --project "PROJ=$S"; rc_is 0 "$L"
rjq "$R4b" '.bound=="lower" and .count==49 and .state=="count unknown"' "$L"
S="$WORK/s4d.json"; mkpage "$WORK/c4d1" 1 50 '' 600 0; mkpage "$WORK/c4d2" 51 50 '' -1 50
jrq page --state "$S" --page "$WORK/c4d1"
line=$(jr page --state "$S" --page "$WORK/c4d2" || true); [ "$line" = 'done keys=100' ] || fail "$L: offset read '$line'"
R4c="$WORK/r4c"; fixrepo "$R4c"
run "$R4c" record --limit 50 --project "PROJ=$S"; rc_is 0 "$L"
rjq "$R4c" '.bound=="lower" and .count==100 and .state=="count unknown"' "$L"
pass "$L"

# ---- 5. a lower bound below the threshold -------------------------------------------------------
L='a lower bound below the threshold is count unknown'
R5="$WORK/r5"; fixrepo "$R5"; S="$WORK/s5.json"
mkpage "$WORK/c5" 1 11 t1
set +e; line=$(jr page --state "$S" --page "$WORK/c5" --max-keys 10); set -e
[ "$line" = 'capped keys=11' ] || fail "$L: '$line'"
run "$R5" record --limit 50 --project "PROJ=$S"; rc_is 0 "$L"
rjq "$R5" '.bound=="lower" and .count==11 and .state=="count unknown"' "$L"
pass "$L"

# ---- 6. falling exact count keeps required ------------------------------------------------------
L='an exact recount below the threshold keeps required with review'
S="$WORK/s6.json"; tokread "$S" 499
run "$R1" record --limit 50 --project "PROJ=$S"; rc_is 0 "$L"
rjq "$R1" ".state==\"required\" and .bound==\"exact\" and .count==499 and .review==\"count fell to 499 on $TODAY — review; the index stays required\"" "$L"
pass "$L"

# ---- 7. failed recount keeps previous -----------------------------------------------------------
L='a failed recount keeps the earlier outcome under previous'
R7="$WORK/r7"; fixrepo "$R7"; S="$WORK/s7a.json"; mkpage "$WORK/c7a" 1 30; jrq page --state "$S" --page "$WORK/c7a"
run "$R7" record --limit 50 --project "PROJ=$S"; rc_is 0 "$L"
run "$R7" record --failed mcp-not-connected --project PROJ; rc_is 0 "$L"
rjq "$R7" '.state=="count unknown" and .bound=="none" and .count==null and .previous.state=="optional" and .previous.count==30 and .per_project.PROJ=={status:"not run", keys:0, code:"mcp-not-connected"}' "$L"
cp "$R7/.agents/tracker-history.json" "$WORK/r7.prev"
run "$R7" record --failed mcp-error --project PROJ; rc_is 0 "$L"
rjq "$R7" '.previous.state=="optional" and .previous.count==30 and .previous.bound=="exact"' "$L"
S="$WORK/s7b.json"; mkpage "$WORK/c7b" 1 20 t1; jrq page --state "$S" --page "$WORK/c7b"; jrq fail --state "$S" --reason "MCP error"
run "$R7" record --limit 50 --project "PROJ=$S"; rc_is 0 "$L"
rjq "$R7" '.state=="count unknown" and .bound=="lower" and .previous.state=="optional" and .previous.count==30' "$L"
# required survives an unknown, and two incomplete reads
for path in once twice; do
  R="$WORK/r7$path"; fixrepo "$R"; S="$WORK/s7$path.json"; tokread "$S" 600
  run "$R" record --limit 50 --project "PROJ=$S"; rc_is 0 "$L"
  if [ "$path" = once ]; then
    run "$R" record --failed mcp-error --project PROJ; rc_is 0 "$L"
  else
    for k in 1 2; do
      S="$WORK/s7$path$k.json"; mkpage "$WORK/c7$path$k" 1 20 t1; jrq page --state "$S" --page "$WORK/c7$path$k"
      jrq fail --state "$S" --reason "unreadable page"
      run "$R" record --limit 50 --project "PROJ=$S"; rc_is 0 "$L"
    done
  fi
  rjq "$R" '.state=="count unknown" and .previous.state=="required"' "$L"
  S="$WORK/s7${path}x.json"; tokread "$S" 499
  run "$R" record --limit 50 --project "PROJ=$S"; rc_is 0 "$L"
  rjq "$R" '.state=="required" and .count==499 and (.review|startswith("count fell to 499")) and (has("previous")|not)' "$L"
done
pass "$L"

# ---- 8. two projects ----------------------------------------------------------------------------
L='two projects sum, exact only when both are exact'
R8="$WORK/r8"; fixrepo "$R8"
SA="$WORK/s8a.json"; tokread "$SA" 300; [ "$LAST" = 'done keys=300' ] || fail "$L: PROJ '$LAST'"
SB="$WORK/s8b.json"
for p in 1 2 3; do PFX=OTHR mkpage "$WORK/c8b.$p" $(( (p - 1) * 50 + 1 )) 50 "t$p"; jrq page --state "$SB" --page "$WORK/c8b.$p"; done
jrq fail --state "$SB" --reason "HTTP 503"
run "$R8" record --limit 50 --project "PROJ=$SA" --project "OTHR=$SB"; rc_is 0 "$L"
rjq "$R8" '.bound=="lower" and .count==450 and .state=="count unknown" and .scope.jira_projects==["OTHR","PROJ"] and .per_project.OTHR.code=="http-503"' "$L"
SC="$WORK/s8c.json"; PFX=OTHR tokread "$SC" 100
run "$R8" record --limit 50 --project "PROJ=$SA" --project "OTHR=$SC"; rc_is 0 "$L"
rjq "$R8" '.bound=="exact" and .count==400 and .state=="optional"' "$L"
pass "$L"

# ---- 9. closed codes ----------------------------------------------------------------------------
L='record --failed accepts only the closed codes'
R9="$WORK/r9"; fixrepo "$R9"
for c in scope-not-confirmed mcp-not-connected node-missing mcp-error http-503 unreadable-page reader-failed repeated-token; do
  run "$R9" record --failed "$c" --project PROJ; rc_is 0 "$L ($c)"
  rjq "$R9" ".method == \"not run — $c\" and .bound==\"none\" and .state==\"count unknown\"" "$L ($c)"
done
cp "$R9/.agents/tracker-history.json" "$WORK/r9.before"
for c in bogus http-5x "HTTP 503"; do
  run "$R9" record --failed "$c" --project PROJ; rc_is 2 "$L ($c)"; has 'tracker-history: --failed' "$L ($c)"
  cmp -s "$WORK/r9.before" "$R9/.agents/tracker-history.json" || fail "$L: '$c' changed the record"
done
pass "$L"

# ---- 10. a reader failure reason never leaks ----------------------------------------------------
L='a reader failure reason never leaks host, key or token'
R10="$WORK/r10"; fixrepo "$R10"
S="$WORK/s10a.json"; jrq fail --state "$S" --reason "HTTP 503 from 127.0.0.1 PROJ-7 tok_LEAKxyz"
run "$R10" record --limit 50 --project "PROJ=$S"; rc_is 0 "$L"
rjq "$R10" '.per_project.PROJ.code == "reader-failed"' "$L"
run "$R10" show; rc_is 0 "$L"
for w in 127.0.0.1 PROJ-7 tok_LEAK; do
  ! grep -qF -- "$w" "$R10/.agents/tracker-history.json" || fail "$L: the record holds '$w'"
done
S="$WORK/s10b.json"; jrq fail --state "$S" --reason "HTTP 404"
run "$R10" record --limit 50 --project "PROJ=$S"; rc_is 0 "$L"
rjq "$R10" '.per_project.PROJ.code == "http-404"' "$L"
pass "$L"

# ---- 11. consent --------------------------------------------------------------------------------
L='consent binds projects, spaces and site fingerprints'
R11="$WORK/r11"; fixrepo "$R11"; S="$WORK/s11.json"; mkpage "$WORK/c11" 1 30; jrq page --state "$S" --page "$WORK/c11"
run "$R11" record --limit 50 --project "PROJ=$S"; rc_is 0 "$L"
FPJ=$(printf 'jira\n%s' https://acme.example.com | sha16)
FPC=$(printf 'confluence\n%s' https://acme.example.com/wiki | sha16)
run "$R11" consent --permitted-by "Client CTO" --on 2026-12-12 --reader "BA team" --reader "Claude" \
  --site jira=https://Acme.Example.com/ --site confluence=https://acme.example.com/wiki/ --space DOC
rc_is 0 "$L"
[ "$OUT" = 'consent: recorded for 1 project(s), 1 space(s), 2 site(s)' ] || fail "$L: stdout '$OUT'"
rjq "$R11" ".access.jira_projects == [\"PROJ\"] and .access.confluence_spaces == [\"DOC\"] and .access.sites == [\"$FPJ\", \"$FPC\"] and .access.readers == [\"BA team\", \"Claude\"] and .access.permitted_by == \"Client CTO\" and .access.permitted_on == \"2026-12-12\" and (.access.recorded_at|test(\"Z$\"))" "$L"
! grep -qi acme "$R11/.agents/tracker-history.json" || fail "$L: the record holds the host"
cp "$R11/.agents/tracker-history.json" "$WORK/r11.saved"
R11b="$WORK/r11b"; fixrepo "$R11b"; cp "$WORK/r11.saved" "$R11b/.agents/tracker-history.json"
FPP=$(printf 'jira\n%s' https://acme.example.com:8443/jira | sha16)
run "$R11b" consent --permitted-by x --on 2026-12-12 --reader y --site jira=https://acme.example.com:8443/jira; rc_is 0 "$L"
rjq "$R11b" ".access.sites == [\"$FPP\"] and .access.sites[0] != \"$FPJ\"" "$L"
FPX=$(printf 'confluence\n%s' https://acme.example.com | sha16)
[ "$FPX" != "$FPJ" ] || fail "$L: the service does not change the fingerprint"
run "$R11b" consent --permitted-by x --on 2026-12-12 --reader y --site jira=https://acme.example.com:443/ ; rc_is 0 "$L"
rjq "$R11b" ".access.sites == [\"$FPJ\"]" "$L"
cp "$R11b/.agents/tracker-history.json" "$WORK/r11b.before"
for bad in https://acme.example.com wiki=https://acme.example.com jira=ftp://acme.example.com jira=notaurl; do
  run "$R11b" consent --permitted-by x --on 2026-12-12 --reader y --site "$bad"; rc_is 2 "$L ($bad)"; has 'tracker-history: --site' "$L ($bad)"
done
run "$R11b" consent --permitted-by x --on 2026-12-12 --reader y --site jira=https://a.example.org --space DOC
rc_is 2 "$L (space without a confluence site)"; has 'tracker-history: --space' "$L"
run "$R11b" consent --permitted-by x --on 2026-12-12 --reader y --site confluence=https://a.example.org/wiki
rc_is 2 "$L (no jira site)"; has 'tracker-history: --site' "$L"
cmp -s "$WORK/r11b.before" "$R11b/.agents/tracker-history.json" || fail "$L: a refusal changed the record"
pass "$L"

# ---- 12. consent refusals -----------------------------------------------------------------------
L='consent refuses without recorded Jira projects'
R12="$WORK/r12"; fixrepo "$R12"
run "$R12" consent --permitted-by x --on 2026-12-12 --reader y --site jira=https://a.example.org
rc_is 2 "$L"; has 'tracker-history: no Jira projects recorded — confirm them with /setup:start --rerun' "$L"
# The missing record is named before any flag is judged (the plan's runtime walk F2 edge).
run "$R12" consent --permitted-by x --on 2026-12-12 --reader y --site example.com
rc_is 2 "$L"; has 'tracker-history: no Jira projects recorded' "$L"
[ ! -e "$R12/.agents/tracker-history.json" ] || fail "$L: a refusal wrote a record"
cp "$WORK/r11.saved" "$R12/.agents/tracker-history.json"
run "$R12" consent --permitted-by x --on 2026-13-40 --reader y --site jira=https://a.example.org
rc_is 2 "$L"; has 'tracker-history: --on' "$L"
run "$R12" consent --permitted-by x --on 2026-02-30 --reader y --site jira=https://a.example.org
rc_is 2 "$L"; has 'tracker-history: --on' "$L"
run "$R12" consent --permitted-by x --on 2026-12-12 --site jira=https://a.example.org
rc_is 2 "$L"; has 'tracker-history: --reader' "$L"
run "$R12" consent --permitted-by "" --on 2026-12-12 --reader y --site jira=https://a.example.org
rc_is 2 "$L"; has 'tracker-history: --permitted-by' "$L"
cmp -s "$WORK/r11.saved" "$R12/.agents/tracker-history.json" || fail "$L: a refusal changed the record"
pass "$L"

# ---- 13. show -----------------------------------------------------------------------------------
L='show prints the record without client content'
R13="$WORK/r13"; fixrepo "$R13"
run "$R13" show; rc_is 0 "$L"; has 'state=count unknown' "$L"; has 'method=not evaluated' "$L"; has 'access=missing' "$L"
run "$R11" show; rc_is 0 "$L"
for k in 'state=optional' 'count=30' 'bound=exact' 'counted_at=' 'method=mcp jira_search, unique keys' 'threshold=500' 'scope=PROJ' 'access=agreed 2026-12-12'; do has "$k" "$L"; done
case "$OUT" in *review=*) fail "$L: review printed while unset" ;; esac
run "$R1" show; rc_is 0 "$L"; has "review=count fell to 499 on $TODAY" "$L"
printf '{' > "$R13/.agents/tracker-history.json"
run "$R13" show; rc_is 2 "$L"; has 'rerun /setup:start' "$L"; has 'remove it' "$L"
# setup's step 10 records through the same read, so the message names the repair that works first.
run "$R13" record --failed mcp-error; rc_is 2 "$L"; has 'restore it from git or remove it' "$L"
printf '{"schema": 2}\n' > "$R13/.agents/tracker-history.json"
run "$R13" show; rc_is 2 "$L"; has 'rerun /setup:start' "$L"
pass "$L"

fhas() { N=$((N + 1)); grep -qF -- "$2" "$1" || fail "$3: '$2' missing in ${1#"$ST"/}"; }
fnot() { N=$((N + 1)); ! grep -qF -- "$2" "$1" || fail "$3: '$2' present in ${1#"$ST"/}"; }
START="$ST/.claude/commands/setup/start.md"

# ---- 14. /setup:start wiring --------------------------------------------------------------------
L='setup start wires Q11, step 10 and the frontmatter'
FM=$(awk 'NR>1 && /^---$/{exit} /^allowed-tools:/' "$START")
for g in 'Bash(node .claude/lib/tracker-history.mjs record:*)' 'Bash(node .claude/lib/tracker-history.mjs threshold:*)' 'Bash(node .claude/lib/jira-search-read.mjs:*)'; do
  N=$((N + 1)); case "$FM" in *"$g"*) ;; *) fail "$L: frontmatter lacks $g" ;; esac
done
for g in 'tracker-history.mjs consent' 'tracker-history.mjs:*' 'history-index'; do
  N=$((N + 1)); case "$FM" in *"$g"*) fail "$L: frontmatter grants $g" ;; esac
done
for lit in "**Które projekty Jira trzymają historię klienta?** / **Which Jira projects hold the client's history?**" \
  '**10. Tracker history count.**' 'Eleven ordered steps (0–10).' 'node .claude/lib/jira-search-read.mjs jql --project <KEY> --all' \
  '--max-keys <the threshold output>' '<scratchpad>/count-<attempt>/<KEY>.json' 'a new directory for every count, retries included' \
  'node .claude/lib/tracker-history.mjs record --limit 50 --project <KEY>=<state file>' 'record --failed scope-not-confirmed' \
  'record --failed mcp-not-connected' 'skipped(node not on PATH — the count needs the reader)' \
  'Q11 is asked right after Screen 2 even when every screen is kept' 'A Q1 or Q4 change on Screen 3 recomputes brownfield with Jira' \
  '! node .claude/lib/history-index.mjs sync' 'then /setup:distil-history'; do
  fhas "$START" "$lit" "$L"
done
# why a fresh state directory per count: the reader replays an existing state's result
R14="$WORK/r14"; fixrepo "$R14"; SCR="$WORK/scratch14"; mkdir -p "$SCR/count-1" "$SCR/count-2"
jrq fail --state "$SCR/count-1/PROJ.json" --reason "MCP error"
mkpage "$SCR/count-2/PROJ-1.json" 1 30; jrq page --state "$SCR/count-2/PROJ.json" --page "$SCR/count-2/PROJ-1.json"
jrq page --state "$SCR/count-1/PROJ.json" --page "$SCR/count-2/PROJ-1.json"
run "$R14" record --limit 50 --project "PROJ=$SCR/count-2/PROJ.json"; rc_is 0 "$L"; rjq "$R14" '.state == "optional"' "$L"
run "$R14" record --limit 50 --project "PROJ=$SCR/count-1/PROJ.json"; rc_is 0 "$L"; rjq "$R14" '.state == "count unknown"' "$L"
pass "$L"

# ---- 15. the Phase C jq read --------------------------------------------------------------------
L="setup start's tracker-history line reads the record with jq"
BLK="$WORK/line.jq"
awk '/^ *# setup-start:tracker-history-line$/{f=1} f && /^ *```$/{exit} f' "$START" > "$BLK"
[ -s "$BLK" ] || fail "$L: no # setup-start:tracker-history-line block"
line() { jq -r --arg node "$1" -f "$BLK" "$2"; }
jq -n '{schema: 1, state: "required", count: 612, bound: "exact", counted_at: "2026-12-12T19:40:00Z", method: "mcp jira_search, unique keys"}' > "$WORK/l1.json"
jq -n '{schema: 1, state: "optional", count: 30, bound: "exact", counted_at: "2026-12-12T19:40:00Z", method: "mcp jira_search, unique keys"}' > "$WORK/l2.json"
jq -n '{schema: 1, state: "count unknown", count: null, bound: "none", counted_at: "2026-12-12T19:40:00Z", method: "not run — mcp-not-connected"}' > "$WORK/l3.json"
starts_with() { N=$((N + 1)); case "$1" in "$2"*) ;; *) fail "$L: expected '$2…', got '$1'" ;; esac; }
starts_with "$(line yes "$WORK/l1.json")" 'tracker history: required (612 exact, 2026-12-12)'
starts_with "$(line yes "$WORK/l1.json")" 'tracker history: required (612 exact, 2026-12-12) — after the map-codebase cascade: agree the client'
starts_with "$(line yes "$WORK/l2.json")" 'tracker history: optional ('
N=$((N + 1)); case "$(line yes "$WORK/l1.json")" in *'! node .claude/lib/history-index.mjs sync, then /setup:distil-history'*) ;; *) fail "$L: required line does not name /setup:distil-history after the sync" ;; esac
[ "$(line yes "$WORK/l3.json")" = 'tracker history: count unknown — not run — mcp-not-connected; never treat it as small — rerun /setup:start once the reason is fixed' ] || fail "$L: count unknown line '$(line yes "$WORK/l3.json")'"
[ "$(line no "$WORK/l2.json")" = 'tracker history: count unknown — node not on PATH; the recorded optional of 2026-12-12 was not re-evaluated' ] || fail "$L: no-node line '$(line no "$WORK/l2.json")'"
N=$((N + 2))
fhas "$START" 'no record → count unknown — not evaluated' "$L"
pass "$L"

# ---- 16. egress ---------------------------------------------------------------------------------
L='the egress settlement is recorded'
EG="$ST/.agents/reference/security-egress.md"
fhas "$EG" '`.claude/commands/setup/start.md` → `.claude/lib/tracker-history.mjs`' "$L"
fhas "$EG" '`history-index.mjs` is deliberately not allow-listed' "$L"
fnot "$ST/.claude/settings.json" 'history-index' "$L"
pass "$L"

# ---- 17. references and the suite ---------------------------------------------------------------
L='the references and the suite name the new scripts'
REF="$ST/.agents/reference/tracker-history.md"
[ -f "$REF" ] || fail "$L: no .agents/reference/tracker-history.md"
for lit in 'THRESHOLD = 500' '## Refresh' '## Egress'; do fhas "$REF" "$lit" "$L"; done
fhas "$ST/.agents/reference/jira-mcp-atlassian.md" 'tracker-history.md' "$L"
fhas "$ST/.claude/starter-sync-playbook.md" '`.agents/reference/tracker-history.md` — **the same explicit exception**' "$L"
fhas "$ST/.claude/lib/tests/team-suite.sh" 'pr-gitlab-test tracker-history-test history-index-test' "$L"
pass "$L"

# ---- 18. one project-key shape ------------------------------------------------------------------
L='a one-letter project key is the shared Jira shape'
R18="$WORK/r18"; fixrepo "$R18"; S="$WORK/s18.json"
PFX=X mkpage "$WORK/c18" 1 30; jrq page --state "$S" --page "$WORK/c18"
run "$R18" record --limit 50 --project "X=$S"; rc_is 0 "$L"
rjq "$R18" '.scope.jira_projects == ["X"] and .per_project.X.status == "exact" and .count == 30' "$L"
run "$R18" consent --permitted-by x --on 2026-12-12 --reader y --site jira=https://a.example.org; rc_is 0 "$L"
rjq "$R18" '.access.jira_projects == ["X"]' "$L"
# The module and the record go by environment: a module path in argv[1] would run its CLI on import.
access() {
  TH="$TH" REC="$1" node -e 'const { readFileSync } = require("node:fs");
import(process.env.TH).then((m) => console.log(m.checkAccess(JSON.parse(readFileSync(process.env.REC, "utf8"))) ?? "ok"));'
}
[ "$(access "$R18/.agents/tracker-history.json")" = ok ] || fail "$L: checkAccess refused the one-letter key"
jq '.access.jira_projects = ["x"]' "$R18/.agents/tracker-history.json" > "$WORK/r18-lower.json"
[ "$(access "$WORK/r18-lower.json")" = 'jira_projects are malformed' ] || fail "$L: checkAccess took a lower-case key"
N=$((N + 2))
cp "$R18/.agents/tracker-history.json" "$WORK/r18.saved"
run "$R18" record --limit 50 --project "x=$S"; rc_is 2 "$L"; has 'tracker-history: --project takes <KEY>=<reader state file>' "$L"
run "$R18" record --failed mcp-error --project x; rc_is 2 "$L"; has 'tracker-history: --project must be a Jira project key' "$L"
cmp -s "$WORK/r18.saved" "$R18/.agents/tracker-history.json" || fail "$L: a refusal changed the record"
# A fresh repo, so no recorded scope stands in for the argument.
R18b="$WORK/r18b"; fixrepo "$R18b"
run "$R18b" record --failed mcp-error --project X; rc_is 0 "$L"
rjq "$R18b" '.scope.jira_projects == ["X"] and .per_project.X == {status: "not run", keys: 0, code: "mcp-error"}' "$L"
set +e; OUT=$(jr jql --project X --all 2>&1); RC=$?; set -e; N=$((N + 1))
rc_is 0 "$L"; has 'project = "X"' "$L"
set +e; OUT=$(jr jql --project x --all 2>&1); RC=$?; set -e; N=$((N + 1))
rc_is 2 "$L"; has 'jira-search-read: --project must be a Jira project key' "$L"
fhas "$TH" 'JIRA_PROJECT_KEY_SOURCE' "$L"
fnot "$TH" 'KEY_RE' "$L"
fnot "$TH" '[A-Z][A-Z0-9_]' "$L"
fhas "$START" '(keys checked against `^[A-Z][A-Z0-9_]*$`, the `JIRA_PROJECT_KEY_SOURCE` export of `.claude/lib/backlog-check.mjs`; an invalid key is asked again)' "$L"
fnot "$START" 'checked against `^[A-Z][A-Z0-9_]+$`' "$L"
pass "$L"

echo "tracker-history-test: OK ($N checks)"
