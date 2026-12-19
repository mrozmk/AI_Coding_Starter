#!/usr/bin/env bash
# Offline unit test of team-scope.sh memory-only — the /start-team step 3a refusal of a ticket whose
# wanted change writes only under .agents/memory/: the path rule (guard-team-memory.sh's), the one
# refusal line and the exit codes. Nothing is spawned, no tracker is called.
#
# Usage: bash .claude/lib/tests/team-scope-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
FAILS=()
N=0
check() {  # check <rc> <what> — a passing check prints PASS <what> (the named proofs of #637)
  N=$((N + 1))
  if [ "$1" -eq 0 ]; then echo "PASS $2"; else FAILS+=("$2"); fi
}
sc() { bash "$ROOT/.claude/lib/team-scope.sh" "$@" > "$T/out" 2>&1; echo $?; }

LINE='refused: #342 — memory-only change (.agents/memory/index.md): no team stage may write .agents/memory/ (guard-team-memory.sh) — do it in a solo session or ask the Supervisor'
[ "$(sc memory-only 342 .agents/memory/index.md)" = 3 ] && [ "$(cat "$T/out")" = "$LINE" ]
check $? "all-memory paths refuse with the one line"

[ "$(sc memory-only 342 ../AI_Coding_Starter/.agents/memory/index.md .agents/memory/decisions.md)" = 3 ]
check $? "a starter-relative memory path is memory"

[ "$(sc memory-only 7 .agents/memory)" = 3 ] && [ "$(sc memory-only 7 .agents/memory/)" = 3 ]
check $? "the bare directory is memory"

[ "$(sc memory-only 7 .agents/memory/index.md .claude/lib/prime-ba.mjs)" = 0 ] && [ ! -s "$T/out" ]
check $? "one non-memory path passes"

[ "$(sc memory-only 7 .agents/memory-old/x)" = 0 ] && [ "$(sc memory-only 7 docs/.agents-memory)" = 0 ] \
  && [ "$(sc memory-only 7 x.agents/memory/y)" = 0 ]
check $? "look-alike paths are not memory"

[ "$(sc memory-only 7)" = 2 ] && [ "$(sc memory-only)" = 2 ] && [ "$(sc nosuch 7 a)" = 2 ]
check $? "usage errors exit 2"

[ "$(sc memory-only '#9' .agents/memory/x)" = 3 ] && grep -q '^refused: #9 —' "$T/out"
check $? "a leading # in the key is not doubled"

# operator-start (#637): /start-team step 3c holds a ticket marked by the label or the body line.
tk() { jq -n --argjson l "$1" --arg b "$2" '{key: "496", title: "t", labels: $l, body: $b}' > "$T/$3.json"; }   # tk <labels json> <body> <name>
DEF='held: #496 waits for you — touches an external service or real data'
tk '["operator-start"]' 'Deploy the report.' lab
[ "$(sc operator-start 496 --ticket-file "$T/lab.json")" = 3 ] && [ "$(cat "$T/out")" = "$DEF" ]
check $? 'operator-start holds a labelled ticket'

tk '[]' "$(printf 'Intro.\n**Operator start:** touches the production database\nMore.')" body
[ "$(sc operator-start 496 --ticket-file "$T/body.json")" = 3 ] \
  && [ "$(cat "$T/out")" = 'held: #496 waits for you — touches the production database' ]
check $? 'operator-start holds a ticket by its body line'

tk '[]' "$(printf 'Intro.\n**Operator start:**\n')" bare; tk '[]' '**Operator start:** the cloud bucket' nt
[ "$(sc operator-start 496 --ticket-file "$T/bare.json")" = 3 ] && [ "$(cat "$T/out")" = "$DEF" ] \
  && [ "$(sc operator-start '#496' --ticket-file "$T/nt.json")" = 3 ] \
  && [ "$(cat "$T/out")" = 'held: #496 waits for you — touches the cloud bucket' ]
check $? 'operator-start holds a ticket by the bare body prefix'

tk '["bug"]' 'An Operator start: is only mentioned here, **Operator start:** mid-line.' plain
[ "$(sc operator-start 496 --ticket-file "$T/plain.json")" = 0 ] && [ ! -s "$T/out" ]
check $? 'operator-start passes an unmarked ticket'

printf '{' > "$T/bad.json"
[ "$(sc operator-start 496)" = 2 ] && [ "$(sc operator-start 496 --ticket-file "$T/none.json")" = 2 ] \
  && [ "$(sc operator-start 496 --ticket-file "$T/bad.json")" = 2 ] && [ "$(sc operator-start --ticket-file "$T/lab.json")" = 2 ]
check $? 'operator-start usage errors exit 2'

for f in "${FAILS[@]+"${FAILS[@]}"}"; do echo "FAIL [$f]"; done
[ "${#FAILS[@]}" -eq 0 ] || exit 1
echo "team-scope-test: OK ($N checks)"
