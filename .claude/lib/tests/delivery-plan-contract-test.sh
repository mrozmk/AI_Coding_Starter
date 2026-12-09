#!/usr/bin/env bash
# Offline contract test of the delivery plan's machine model (#530): agent teams on machines, CORE
# on one machine, waves per machine and team, neutral machine ids, the `delivery` block read through
# `delivery-plan.mjs --print-profile` and written only through `--set-profile`. No text still speaks
# of the Tech Lead's share or of sessions per person. The example profile block must validate.
#
# Usage: bash .claude/lib/tests/delivery-plan-contract-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"

DP=.claude/commands/setup/delivery-plan.md
DA=.claude/agents/delivery-analyst.md
PF=.claude/project-profile.json.example
GD=.claude/docs/guide.md
ST=.claude/commands/setup/start.md

FAILS=()
N=0
check() {  # check <rc> <what>
  N=$((N + 1))
  [ "$1" -eq 0 ] || FAILS+=("$2")
}
has() {  # has <file> <literal> — fails closed on a missing file
  [ -f "$ROOT/$1" ] && grep -qF -- "$2" "$ROOT/$1"
}
hasnt() {  # hasnt <file> <literal> — case-sensitive; a missing file fails too
  [ -f "$ROOT/$1" ] && ! grep -qF -- "$2" "$ROOT/$1"
}

for f in "$DP" "$DA" "$PF" "$GD" "$ST"; do
  [ -f "$ROOT/$f" ]; check $? "missing file $f"
done

# One literal per line: <file variable>|<literal>. The first `|` splits; the literal may hold more.
while IFS= read -r line; do
  [ -n "$line" ] || continue
  var=${line%%|*}; lit=${line#*|}
  has "${!var}" "$lit"; check $? "FAIL: $var has: $lit"
done <<'EOF'
DP|## 1. Machines and teams
DP|--print-profile
DP|--set-profile
DP|## This machine
DP|Team limit
DP|the confirmed machine's teams are the limit its owner confirmed
DP|--compare-core
DP|--machines
DP|and `width` (the ready, collision-free and slot counts at the join and the colliding pairs
DA|waves
DA|coreCompare
PF|"machines"
PF|"basis": "assumption"
GD|waves
ST|waves per machine and team
EOF

while IFS= read -r line; do
  [ -n "$line" ] || continue
  var=${line%%|*}; lit=${line#*|}
  hasnt "${!var}" "$lit"; check $? "FAIL: $var hasn't: $lit"
done <<'EOF'
DP|tl_scale_share
DP|Tech Lead + 1
DP|--tl-share
DP|--core-developers
DP|order per person and session
DA|Tech Lead alone or + 1
DA|session
PF|tl_scale_share
PF|developer_sessions
GD|Tech Lead's share after CORE
GD|order per person and session
ST|order per person and session
EOF

# example profile block validates: the shipped example must load through --print-profile.
tmp="$(mktemp -d)"
mkdir -p "$tmp/.claude"
cp "$ROOT/$PF" "$tmp/.claude/project-profile.json" 2>/dev/null
out="$(node "$ROOT/.claude/lib/delivery-plan.mjs" --root "$tmp" --print-profile 2>&1)"
rc=$?
if [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -qF '"M2"'; then
  echo "ok: example profile block validates"
  check 0 "example profile block validates"
else
  check 1 "FAIL: example profile block validates (exit $rc): $out"
fi

if [ "${#FAILS[@]}" -eq 0 ]; then
  echo "delivery-plan-contract-test: OK ($N checks)"
  exit 0
fi
printf '%s\n' "${FAILS[@]}"
echo "delivery-plan-contract-test: FAIL (${#FAILS[@]} of $N)"
exit 1
