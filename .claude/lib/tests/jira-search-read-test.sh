#!/usr/bin/env bash
# Offline test for .claude/lib/jira-search-read.mjs: the scoped JQL builder and the page reader —
# token and offset paging, every stop rule (repeated token or page, offset mismatch, total change,
# short read), the cap, fail, summary, the {result} wrapper and an owner-only state without issue
# text. Pages are generated with jq; their summaries are dummy text no output may echo.
set -euo pipefail

ST=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
. "$ST/.claude/lib/portable-lib.sh"
jr() { node "$ST/.claude/lib/jira-search-read.mjs" "$@"; }
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
fail() { echo "jira-search-read-test: FAIL — $*"; exit 1; }
N=0
run() {  # run <args…> → RC, OUT (stdout+stderr); fails the test if a page's summary text leaks
  set +e; OUT=$(jr "$@" 2>&1); RC=$?; set -e; N=$((N + 1))
  case "$OUT" in *SECRETWORD*) fail "output echoed issue text: $OUT" ;; esac
}
pg() { run page --state "$1" --page "$2" "${@:3}"; }  # pg <state> <page file> [--limit/--max-keys …]
is() {  # is <expected line> <rc> <label>
  [ "$OUT" = "$1" ] && [ "$RC" -eq "$2" ] || fail "$3: expected '$1' (rc $2), got '$OUT' (rc $RC)"
}
starts() {  # starts <prefix> <rc> <label>
  case "$OUT" in "$1"*) ;; *) fail "$3: expected '$1…', got '$OUT'" ;; esac
  [ "$RC" -eq "$2" ] || fail "$3: expected rc $2, got $RC"
}
sj() {  # sj <state> <jq filter> <label> — a check on the summary JSON
  run summary --state "$1"
  [ "$RC" -eq 0 ] || fail "$3: summary rc $RC: $OUT"
  jq -e "$2" <<<"$OUT" >/dev/null || fail "$3: summary check '$2' failed: $OUT"
}
pass() { echo "PASS $1"; }

mkpage() {  # mkpage <file> <first> <count> [token] [total|-] [start_at]
  local tok=${4:-} total=${5:-} start=${6:-}
  [ -n "$total" ] || total=-1
  [ -n "$start" ] || start=0
  jq -n --argjson first "$2" --argjson count "$3" --arg tok "$tok" --arg total "$total" \
    --argjson start "$start" '
    {start_at: $start, max_results: 50,
     issues: [range($first; $first + $count) | {key: "PROJ-\(.)", fields: {summary: "SECRETWORD s\(.)"}}]}
    + (if $total == "-" then {} else {total: ($total | tonumber)} end)
    + (if $tok == "" then {} else {next_page_token: $tok} end)' > "$1"
}
addkey() {  # addkey <file> <key>
  jq --arg k "$2" '.issues += [{key: $k, fields: {summary: "SECRETWORD extra"}}]' "$1" > "$1.tmp"
  mv "$1.tmp" "$1"
}

# ---- 1. token paging ---------------------------------------------------------------------------
L='token-paged read finds a later-page duplicate'
S1="$WORK/s1.json"
mkpage "$WORK/t1.json" 1 50 t1
mkpage "$WORK/t2.json" 51 50 t2
mkpage "$WORK/t3.json" 101 30
addkey "$WORK/t3.json" PROJ-140
pg "$S1" "$WORK/t1.json"; is 'next page_token=t1' 0 "$L"
pg "$S1" "$WORK/t2.json"; is 'next page_token=t2' 0 "$L"
pg "$S1" "$WORK/t3.json"; is 'done keys=131' 0 "$L"
sj "$S1" '.status == "complete" and .mode == "token" and ([.keys[] | select(. == "PROJ-140")] | length == 1)' "$L"
pass "$L"

# ---- 2. offset paging --------------------------------------------------------------------------
L='offset-paged read finds a later-page duplicate'
S="$WORK/s2.json"
mkpage "$WORK/o1.json" 1 50 '' 130 0
mkpage "$WORK/o2.json" 51 50 '' 130 50
mkpage "$WORK/o3.json" 101 29 '' 130 100
addkey "$WORK/o3.json" PROJ-140
pg "$S" "$WORK/o1.json"; is 'next start_at=50' 0 "$L"
pg "$S" "$WORK/o2.json"; is 'next start_at=100' 0 "$L"
pg "$S" "$WORK/o3.json"; is 'done keys=130' 0 "$L"
sj "$S" '.status == "complete" and .mode == "offset" and ([.keys[] | select(. == "PROJ-140")] | length == 1)' "$L"
pass "$L"

# ---- 3. repeated token -------------------------------------------------------------------------
L='repeated token stops the read and is reported'
S="$WORK/s3.json"
mkpage "$WORK/r2.json" 51 10 t1
pg "$S" "$WORK/t1.json"; is 'next page_token=t1' 0 "$L"
pg "$S" "$WORK/r2.json"; starts 'incomplete reason=repeated token page=2' 3 "$L"
sj "$S" '.status == "incomplete" and .reason == "repeated token" and ([.keys[] | select(. == "PROJ-55")] | length == 1)' "$L"
pg "$S" "$WORK/t2.json"; starts 'incomplete reason=repeated token page=2' 3 "$L"
sj "$S" '.pages == 2 and ([.keys[] | select(. == "PROJ-55")] | length == 1)' "$L"
pass "$L"

# ---- 3b. malformed or skipped paging fields ----------------------------------------------------
L='malformed or skipped paging fields are unreadable or incomplete'
S="$WORK/s3b.json"
mkpage "$WORK/m2.json" 51 10
jq '. + {next_page_token: 7}' "$WORK/m2.json" > "$WORK/m2n.json"
pg "$S" "$WORK/t1.json"; is 'next page_token=t1' 0 "$L"
pg "$S" "$WORK/m2n.json"; starts 'incomplete reason=unreadable page' 3 "$L"
S="$WORK/s3c.json"
mkpage "$WORK/k1.json" 1 50 '' - 0
mkpage "$WORK/k2.json" 101 20 '' - 100
pg "$S" "$WORK/k1.json"; is 'next start_at=50' 0 "$L"
pg "$S" "$WORK/k2.json"; starts 'incomplete reason=offset mismatch' 3 "$L"
pass "$L"

# ---- 4. connector ignoring start_at ------------------------------------------------------------
L='connector ignoring start_at is a repeated page, never done'
S="$WORK/s4.json"
pg "$S" "$WORK/k1.json"; is 'next start_at=50' 0 "$L"
pg "$S" "$WORK/k1.json"; starts 'incomplete reason=repeated page page=2' 3 "$L"
pass "$L"

# ---- 5. exactly 50 / 100 on Cloud --------------------------------------------------------------
L='cloud read of exactly 50 or 100 ends done'
mkpage "$WORK/c50.json" 1 50
pg "$WORK/s5a.json" "$WORK/c50.json"; is 'done keys=50' 0 "$L"
mkpage "$WORK/c100.json" 51 50
pg "$WORK/s5b.json" "$WORK/t1.json"; is 'next page_token=t1' 0 "$L"
pg "$WORK/s5b.json" "$WORK/c100.json"; is 'done keys=100' 0 "$L"
pass "$L"

# ---- 6. offset short page ----------------------------------------------------------------------
L='offset short page advances; empty short read is incomplete'
S="$WORK/s6.json"
mkpage "$WORK/h1.json" 1 20 '' 80 0
mkpage "$WORK/h2.json" 21 20 '' 80 20
mkpage "$WORK/h3.json" 41 0 '' 80 40
pg "$S" "$WORK/h1.json"; is 'next start_at=20' 0 "$L"
pg "$S" "$WORK/h2.json"; is 'next start_at=40' 0 "$L"
pg "$S" "$WORK/h3.json"; starts 'incomplete reason=short read' 3 "$L"
pass "$L"

# ---- 7. {result} wrapper -----------------------------------------------------------------------
L='result-wrapped page reads like the bare object'
jq -n --arg r "$(cat "$WORK/t1.json")" '{result: $r}' > "$WORK/w1.json"
pg "$WORK/s7.json" "$WORK/w1.json"; is 'next page_token=t1' 0 "$L"
pass "$L"

# ---- 8. fail -----------------------------------------------------------------------------------
L='fail marks the read incomplete'
S="$WORK/s8.json"
pg "$S" "$WORK/t1.json"; is 'next page_token=t1' 0 "$L"
run fail --state "$S" --reason "HTTP 403"; starts 'incomplete reason=HTTP 403 page=1' 3 "$L"
sj "$S" '.status == "incomplete" and (.keys | length == 50)' "$L"
pass "$L"

# ---- 8b. total change --------------------------------------------------------------------------
L='offset total change during the read is incomplete'
S="$WORK/s8b.json"
mkpage "$WORK/g1.json" 1 50 '' 100 0
mkpage "$WORK/g2.json" 52 49 '' 99 50
pg "$S" "$WORK/g1.json"; is 'next start_at=50' 0 "$L"
pg "$S" "$WORK/g2.json"; starts 'incomplete reason=total changed' 3 "$L"
pass "$L"

# ---- 9. the cap --------------------------------------------------------------------------------
L='cap: capped above max-keys, done at exactly max-keys'
mkpage "$WORK/q2.json" 51 50 t2
pg "$WORK/s9a.json" "$WORK/t1.json" --max-keys 60; is 'next page_token=t1' 0 "$L"
pg "$WORK/s9a.json" "$WORK/q2.json"; is 'capped keys=100' 3 "$L"
pg "$WORK/s9b.json" "$WORK/c50.json" --max-keys 50; is 'done keys=50' 0 "$L"
mkpage "$WORK/e2.json" 51 0 '' - 50
mkpage "$WORK/e3.json" 51 1 '' - 50
pg "$WORK/s9c.json" "$WORK/k1.json" --max-keys 50; is 'next start_at=50' 0 "$L"
pg "$WORK/s9c.json" "$WORK/e2.json"; is 'done keys=50' 0 "$L"
pg "$WORK/s9d.json" "$WORK/k1.json" --max-keys 50; is 'next start_at=50' 0 "$L"
pg "$WORK/s9d.json" "$WORK/e3.json"; is 'done keys=51' 0 "$L"
pass "$L"

# ---- 9b. total kept --------------------------------------------------------------------------
L='offset total kept when a later page omits it'
S="$WORK/s9e.json"
echo '{"issues": []}' > "$WORK/bare-empty.json"
pg "$S" "$WORK/g1.json"; is 'next start_at=50' 0 "$L"
pg "$S" "$WORK/bare-empty.json"; starts 'incomplete reason=short read' 3 "$L"
sj "$S" '.keys | length == 50' "$L"
pass "$L"

# ---- 9c. partial overlap -----------------------------------------------------------------------
L='partial overlap is deduplicated and counted'
S="$WORK/s9f.json"
mkpage "$WORK/v2.json" 50 50 '' 100 50
pg "$S" "$WORK/g1.json"; is 'next start_at=50' 0 "$L"
pg "$S" "$WORK/v2.json"; is 'next start_at=100' 0 "$L"
sj "$S" '.overlap == 1 and (.keys | length == 99) and .keys[49] == "PROJ-50" and .keys[50] == "PROJ-51"' "$L"
pass "$L"

# ---- 10. unreadable page / not JSON ------------------------------------------------------------
L='unreadable page is incomplete; non-JSON file is a usage error'
echo '{"issues": "x"}' > "$WORK/bad.json"
pg "$WORK/s10a.json" "$WORK/bad.json"; starts 'incomplete reason=unreadable page' 3 "$L"
echo 'not json' > "$WORK/notjson.json"
pg "$WORK/s10b.json" "$WORK/notjson.json"
[ "$RC" -eq 2 ] || fail "$L: a non-JSON page must exit 2, got $RC: $OUT"
pass "$L"

# ---- 11. owner-only state without issue text ---------------------------------------------------
L='state file is owner-only and holds no issue text'
[ "$(file_mode "$S1")" = 600 ] || fail "$L: state mode is $(file_mode "$S1")"
! grep -q SECRETWORD "$S1" || fail "$L: the state holds issue text"
N=$((N + 1))
pass "$L"

# ---- 12. jql -----------------------------------------------------------------------------------
L='jql builds a scoped query and refuses an unscoped one'
cat > "$WORK/jql1.txt" <<'EOF'
project = "PROJ" AND (text ~ "reading list" OR text ~ "C export" OR component in ("Web UI") OR parent = PROJ-7) ORDER BY key ASC
EOF
run jql --project PROJ --term 'reading "list"' --term 'C++ (export)' --component 'Web UI' --epic PROJ-7
[ "$RC" -eq 0 ] && [ "$OUT" = "$(cat "$WORK/jql1.txt")" ] || fail "$L: got '$OUT' (rc $RC)"
case "$OUT" in *status*) fail "$L: the JQL carries a status clause: $OUT" ;; esac
run jql --project PROJ --term x --epic PROJ-7 --epic-field epic-link
case "$OUT" in *'"Epic Link" = PROJ-7'*) ;; *) fail "$L: epic-link variant: $OUT" ;; esac
run jql --project PROJ; [ "$RC" -eq 2 ] || fail "$L: no clause must exit 2, got $RC"
run jql --project PROJ --all; is 'project = "PROJ" ORDER BY key ASC' 0 "$L"
run jql --project proj --term x; [ "$RC" -eq 2 ] || fail "$L: lowercase project must exit 2, got $RC"
run jql --project PROJ --epic PROJ7; [ "$RC" -eq 2 ] || fail "$L: malformed epic must exit 2, got $RC"
run jql --project PROJ --component 'a"b\c'
case "$OUT" in *'component in ("a\"b\\c")'*) ;; *) fail "$L: component escaping: $OUT" ;; esac
pass "$L"

# ---- 12b. jql takes the one Jira key shape (#478) ----------------------------------------------
L='jql'
run jql --project OPS_CORE --epic OPS_CORE-42
is 'project = "OPS_CORE" AND (parent = OPS_CORE-42) ORDER BY key ASC' 0 "$L: OPS_CORE-42 epic accepted (#478)"
pass "$L: OPS_CORE-42 epic accepted (#478)"
run jql --project OPS_CORE --epic ops_core-42
[ "$RC" -eq 2 ] || fail "$L: lower-case underscore epic must exit 2 (#478), got $RC"
pass "$L: lower-case underscore epic refused (#478)"
run jql --project A --epic A-1
is 'project = "A" AND (parent = A-1) ORDER BY key ASC' 0 "$L: one-letter project and epic accepted (#478)"
pass "$L: one-letter project and epic accepted (#478)"
run jql --project ops_core --all
[ "$RC" -eq 2 ] || fail "$L: lower-case underscore project must exit 2 (#478), got $RC"
pass "$L: lower-case underscore project must exit 2 (#478)"

# ---- 12c. jql --key (#467) ---------------------------------------------------------------------
L='jql --key'
run jql --project PROJ --term reading --key PROJ-12 --key PROJ-3 --key PROJ-12
is 'project = "PROJ" AND (text ~ "reading" OR key in (PROJ-12, PROJ-3)) ORDER BY key ASC' 0 "$L"
run jql --project PROJ --key PROJ-12
is 'project = "PROJ" AND (key in (PROJ-12)) ORDER BY key ASC' 0 "$L"
run jql --project PROJ --key OTHER-1
[ "$RC" -eq 2 ] || fail "$L: a key of another project must exit 2, got $RC"
case "$OUT" in *'--key must be an issue key of --project'*) ;; *) fail "$L: refusal text: $OUT" ;; esac
run jql --project PROJ --key proj-1
[ "$RC" -eq 2 ] || fail "$L: a lower-case key must exit 2, got $RC"
case "$OUT" in *'--key must be an issue key of --project'*) ;; *) fail "$L: refusal text: $OUT" ;; esac
KEYS=()
for i in $(seq 1 51); do KEYS+=(--key "PROJ-$i"); done
run jql --project PROJ "${KEYS[@]}"
[ "$RC" -eq 2 ] || fail "$L: 51 keys must exit 2, got $RC"
case "$OUT" in *'at most 50'*) ;; *) fail "$L: refusal text: $OUT" ;; esac
pass "$L"

# ---- 12d. jql --order rank (#470) --------------------------------------------------------------
L='jql --order rank orders by Rank'
run jql --project PAY --epic PAY-7 --order rank
is 'project = "PAY" AND (parent = PAY-7) ORDER BY Rank ASC' 0 "$L"
run jql --project PAY --epic PAY-7 --order key
is 'project = "PAY" AND (parent = PAY-7) ORDER BY key ASC' 0 "$L"
run jql --project PAY --epic PAY-7
is 'project = "PAY" AND (parent = PAY-7) ORDER BY key ASC' 0 "$L"
run jql --project PAY --epic PAY-7 --order other
[ "$RC" -eq 2 ] || fail "$L: --order other must exit 2, got $RC"
pass "$L"

echo "jira-search-read-test: OK ($N checks)"
