#!/usr/bin/env bash
# Offline test of the plan-owner resolver (.claude/lib/backlog-source.sh show | recommend | effect),
# of `backlog-check.mjs --mapped` and of the /setup:start contract for workflow.backlog_source: runs
# the resolver from inside fixture git repos (through the real team-tracker.sh which), runs the
# shipped `# setup-start:profile-fresh` and `# setup-start:profile-write` blocks the way the command
# runs them, then literal checks of the command files. Nothing touches this checkout's profile.
#
# Usage: bash .claude/lib/tests/backlog-source-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"

START=.claude/commands/setup/start.md
RES="$ROOT/.claude/lib/backlog-source.sh"
W="$(mktemp -d)"
trap 'chmod -R u+rwx "$W" 2>/dev/null; rm -rf "$W"' EXIT
FAILS=()
N=0
check() {  # check <rc> <case>
  N=$((N + 1))
  if [ "$1" -eq 0 ]; then echo "PASS $2"; else echo "FAIL [$2]"; FAILS+=("$2"); fi
}
finish() {
  [ "${#FAILS[@]}" -eq 0 ] || exit 1
  echo "backlog-source-test: OK ($N checks)"
  exit 0
}
has() { grep -qF -- "$2" "$ROOT/$1"; }
# extract <file> <marker> <out> → the marker line and the lines after it up to the next bare fence
extract() {
  [ -f "$ROOT/$1" ] || return 1
  grep -qxF -- "$2" "$ROOT/$1" || return 1
  awk -v m="$2" '$0 == m { f = 1 } f && $0 == "```" { exit } f { print }' "$ROOT/$1" > "$3"
  [ "$(wc -l < "$3")" -gt 1 ]
}
fx() {  # fx <name> [<profile text>] → a fixture git repo root, holding the profile when given
  local d="$W/$1"
  mkdir -p "$d/.claude/lib"
  cp "$ROOT/.claude/lib/team-profile.sh" "$d/.claude/lib/"  # the profile write sources it (core)
  git -C "$d" init -q
  [ $# -lt 2 ] || printf '%s\n' "$2" > "$d/.claude/project-profile.json"
  printf '%s' "$d"
}
run() {  # run <dir> <op> [args…] → OUT, ERR, RC (the resolver runs with cwd = the fixture)
  local d="$1"; shift
  OUT="$(cd "$d" && bash "$RES" "$@" 2> "$W/err")"; RC=$?
  ERR="$(cat "$W/err")"
}
line() { printf '%s\n' "$OUT" | grep -qxF -- "$1"; }
eline() { printf '%s\n' "$ERR" | grep -qF -- "$1"; }
nlines() { printf '%s\n' "$OUT" | wc -l | tr -d ' '; }
snap() { (cd "$1" && find . -type f -not -path '*/.git/*' -exec shasum {} + | sort); }

backlog() {  # backlog <root> [<E1 key> <E1-1 key> <E1-2 key>] → a current-format backlog: E1 mapped, E2 not; Tasks E1-1, E1-2 mapped
  local epic="${2:-PROJ-1}" t1="${3:-PROJ-2}" t2="${4:-#7 (unverified)}"
  mkdir -p "$1/.agents"
  cat > "$1/.agents/backlog.md" <<EOF
# Backlog

## Epic map

| Epic | Title | Outcome | Key assumption | Pts | Depends on | Jira |
|---|---|---|---|---|---|---|
| E1 | One | o | a | 8 | — | $epic |
| E2 | Two | o | a | 4 | — | — |

## Tasks

| ID | Epic | Task | Type | Size | Pts | Depends on | Scope | Node | Traces | Status | Jira | Ref |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| E1-1 | E1 | a | story | M | 4 | — | CORE | — | — | TODO | $t1 | — |
| E1-2 | E1 | b | story | M | 4 | — | CORE | — | — | TODO | $t2 | — |
| E2-1 | E2 | c | tech | M | 4 | — | MUST | — | — | TODO | — | — |
EOF
}

# ---- 1 ----
C1="show: key set prints the value with source profile"
ok=0
d="$(fx c1 '{"tracker":"jira","workflow":{"backlog_source":"tracker"}}')"; run "$d" show
[ "$RC" -eq 0 ] && line backlog_source=tracker && line source=profile && line tracker=jira && line backlog_file=absent || ok=1
d="$(fx c1b '{"workflow":{"backlog_source":"local"}}')"; run "$d" show
[ "$RC" -eq 0 ] && line backlog_source=local && line tracker=none || ok=1
d="$(fx c1c '{"workflow":{"backlog_source":"none"}}')"; run "$d" show
[ "$RC" -eq 0 ] && line backlog_source=none || ok=1
check "$ok" "$C1"

# ---- 2 ----
ok=0
d="$(fx c2 '{"tracker":"github","github":{"repo":"o/r"},"workflow":{"preset":"trunk"}}')"; run "$d" show
[ "$RC" -eq 0 ] && line backlog_source=unset && line source=legacy && line tracker=github || ok=1
check "$ok" "show: key absent prints unset with source legacy"

# ---- 3 ----
ok=0
d="$(fx c3)"; run "$d" show
[ "$RC" -eq 0 ] && line backlog_source=unset && line source=legacy && line tracker=none || ok=1
check "$ok" "show: no profile file prints unset with source legacy and tracker none"

# ---- 4 ----
ok=0
VALS=('"jira"' 'null' '""' '3' '"unset"' '"a\nb"' '"\n"')
EXPS=('backlog_source=jira' 'backlog_source=null' 'backlog_source=""' 'backlog_source=3' 'backlog_source=unset' 'backlog_source="a\nb"' 'backlog_source="\n"')
i=0
while [ "$i" -lt "${#VALS[@]}" ]; do
  d="$(fx "c4-$i" "{\"workflow\":{\"backlog_source\":${VALS[$i]}}}")"; run "$d" show
  [ "$RC" -eq 2 ] && line "${EXPS[$i]}" && line source=profile && [ "$(nlines)" -eq 4 ] \
    && eline 'must be tracker, local or none — repair: run /setup:start --rerun' || { ok=1; echo "  value ${VALS[$i]}: rc=$RC out=$OUT"; }
  i=$((i + 1))
done
check "$ok" "show: an invalid value prints the raw value, exits 2 and names the repair"

# ---- 5 ----
ok=0
d="$(fx c5 '{"tracker":"none","workflow":{"backlog_source":"tracker"}}')"; run "$d" show
[ "$RC" -eq 2 ] && line backlog_source=tracker && line source=profile && line tracker=none \
  && eline 'needs a tracker, but the effective tracker is none — repair:' || ok=1
check "$ok" "show: tracker with tracker none exits 2 and names the repair"

# ---- 6 ----
ok=0
p="$(jq -c '{tracker:"none", workflow:{backlog_source:"tracker"}, teams:(.teams|del(.github)|.tracker="jira"|.pr_provider="none")}' "$ROOT/.claude/project-profile.json.example")"
d="$(fx c6 "$p")"; run "$d" show
[ "$RC" -eq 0 ] && line tracker=jira || { ok=1; echo "  teams jira: rc=$RC err=$ERR"; }
p="$(printf '%s\n' "$p" | jq -c '.tracker = "jira" | .teams.tracker = "none"')"
d="$(fx c6b "$p")"; run "$d" show
[ "$RC" -eq 2 ] && line tracker=none || { ok=1; echo "  teams none: rc=$RC err=$ERR"; }
check "$ok" "show: the teams block decides the effective tracker"

# ---- 7 ----
ok=0
C7P='{"tracker":"github","workflow":{"backlog_source":"local"}}'
d="$(fx c7 "$C7P")"; run "$d" show
[ "$RC" -eq 2 ] && line backlog_source=local && line tracker=unresolved && eline github.repo || ok=1
d="$(fx c7b '{"tracker":"github","workflow":{"backlog_source":"jira"}}')"; run "$d" show
[ "$RC" -eq 2 ] && line tracker=unresolved && eline 'must be tracker, local or none' && eline github.repo || ok=1
check "$ok" "show: an unloadable tracker profile exits 2 with tracker unresolved"

# ---- 8 ----
ok=0
i=0
for t in '{' '{}{}' '[]'; do
  i=$((i + 1))
  d="$(fx "c8-$i" "$t")"; run "$d" show
  [ "$RC" -eq 2 ] && eline 'is not valid JSON' && [ -z "$OUT" ] || ok=1
done
check "$ok" "show: an invalid JSON profile exits 2"

# ---- 9 ----
ok=0
d="$(fx c9 '{"tracker":"jira"}')"; run "$d" recommend --mode brownfield --tracker jira
[ "$RC" -eq 0 ] && line options=tracker,local,none && line recommended=tracker && line reason=default \
  && line evidence=none && line current=unset && line current_source=legacy || ok=1
check "$ok" "recommend: brownfield with a tracker recommends tracker"

# ---- 10 ----
ok=0
run "$d" recommend --mode greenfield --tracker jira
[ "$RC" -eq 0 ] && line recommended=local || ok=1
run "$d" recommend --mode brownfield --tracker none
[ "$RC" -eq 0 ] && line options=local,none && line recommended=local || ok=1
check "$ok" "recommend: greenfield or tracker none recommends local"

# ---- 11 ----
ok=0
d="$(fx c11 '{"tracker":"jira","workflow":{"backlog_source":"none"}}')"; run "$d" recommend --mode brownfield --tracker jira
[ "$RC" -eq 0 ] && line recommended=none && line reason=recorded && line current_source=profile || ok=1
check "$ok" "recommend: a valid recorded value is recommended as recorded"

# ---- 12 ----
ok=0
d="$(fx c12 '{"tracker":"github","github":{"repo":"o/r"}}')"; mkdir -p "$d/.agents"; printf '# Backlog\n' > "$d/.agents/backlog.md"
C12="$d"
run "$d" recommend --mode brownfield --tracker github
[ "$RC" -eq 0 ] && line recommended=tracker && line reason=default \
  && line 'evidence=.agents/backlog.md exists — it may hold a local plan or retained history; answer explicitly' || ok=1
check "$ok" "recommend: a backlog file is evidence beside the tracker default"

# ---- 13 ----
ok=0
d="$(fx c13 '{"tracker":"jira","workflow":{"backlog_source":"jira"}}')"; run "$d" recommend --mode brownfield --tracker jira
[ "$RC" -eq 0 ] && line current=jira && line current_source=invalid && line recommended=tracker || ok=1
d="$(fx c13b '{"tracker":"none","workflow":{"backlog_source":"tracker"}}')"; run "$d" recommend --mode brownfield --tracker none
[ "$RC" -eq 0 ] && line current_source=invalid && line recommended=local || ok=1
d="$(fx c13c "$C7P")"; run "$d" recommend --mode brownfield --tracker github
[ "$RC" -eq 0 ] && line current_source=profile && line recommended=local && line reason=recorded || ok=1
check "$ok" "recommend: the Keep disposition follows the owner, not the tracker profile"

# ---- 14 ----
ok=0
d="$(fx c14 '{}')"
run "$d" recommend --mode x --tracker jira; [ "$RC" -eq 2 ] && eline usage || ok=1
run "$d" recommend --mode brownfield; [ "$RC" -eq 2 ] && eline usage || ok=1
run "$d" effect --to jira; [ "$RC" -eq 2 ] && eline usage || ok=1
run "$d" effect; [ "$RC" -eq 2 ] && eline usage || ok=1
run "$d" bogus; [ "$RC" -eq 2 ] && eline usage || ok=1
run "$d" show --root .; [ "$RC" -eq 2 ] && eline usage || ok=1
check "$ok" "recommend and effect: bad arguments exit 2"

# ---- 15 ----
ok=0
d="$(fx c15 '{}')"; backlog "$d"; C15="$d"
run "$d" effect --to tracker
[ "$RC" -eq 0 ] && line from=unset && line to=tracker && line mapped_epics=1 && line mapped_tasks=2 \
  && line mapped_check=complete && line writes=none || { ok=1; echo "  backlog: $OUT / $ERR"; }
e="$(fx c15b '{}')"; run "$e" effect --to local
[ "$RC" -eq 0 ] && line mapped_epics=0 && line mapped_tasks=0 && line mapped_check=complete || ok=1
OUT="$(cd "$d" && BACKLOG_SOURCE_NODE=no-such-node bash "$RES" effect --to tracker 2> "$W/err")"; RC=$?
[ "$RC" -eq 0 ] && line mapped_epics=unknown && line mapped_tasks=unknown \
  && line 'mapped_check=unknown — node not on PATH' && printf '%s\n' "$OUT" | grep -q '^open_runs=' && line writes=none || ok=1
ln -s "$ROOT" "$W/link"
OUT="$(cd "$d" && bash "$W/link/.claude/lib/backlog-source.sh" effect --to tracker 2> "$W/err")"; RC=$?
[ "$RC" -eq 0 ] && line mapped_epics=1 && line mapped_tasks=2 || { ok=1; echo "  symlink: $OUT"; }
check "$ok" "effect: counts mapped epics and tasks"

# ---- 16 ----
ok=0
d="$(fx c16 '{}')"; mkdir -p "$d/.agents"
printf '# Backlog\n\n## Work packages\n\n| WP | Title | Dependencies |\n|---|---|---|\n| WP1 | x | — |\n' > "$d/.agents/backlog.md"
run "$d" effect --to tracker
[ "$RC" -eq 0 ] && line mapped_epics=unknown && line mapped_tasks=unknown \
  && line 'mapped_check=unknown — legacy, pre-Scope or pre-detail backlog' || { ok=1; echo "  legacy: $OUT"; }
d="$(fx c16b '{}')"; backlog "$d"; mkdir -p "$d/.agents/backlog"; printf '# E1\n' > "$d/.agents/backlog/E1-x.md"
chmod 000 "$d/.agents/backlog/E1-x.md"
run "$d" effect --to tracker
[ "$RC" -eq 0 ] && line mapped_epics=1 && line mapped_tasks=2 || ok=1
chmod 600 "$d/.agents/backlog/E1-x.md"
check "$ok" "effect: an unreadable backlog table reports unknown"

# ---- 17 ----
ok=0
d="$(fx c17 '{}')"; A="$d/.agents/team/anchors"; mkdir -p "$A"; C17="$d"
clone() {  # clone <name> [<run file text>] → a fixture clone dir with .agents/team (and its run file)
  local c="$W/clones/$1"
  mkdir -p "$c/.agents/team"
  [ $# -lt 2 ] || printf '%s\n' "$2" > "$c/.agents/team/run"
  printf '%s' "$c"
}
c="$(clone a a-1)"; jq -n --arg c "$c" '{team:"a", ticket:"1", run:"a-1", clone:$c}' > "$A/a.json"
c="$(clone h h-1)"; jq -n --arg c "$c" '{team:"h", ticket:8, lead_sessions:{run:"h-1"}, clone:$c}' > "$A/h.json"
c="$(clone b b-1)"; jq -n --arg c "$c" '{team:"b", ticket:"2", run:"b-1", closed:{run:"b-1"}, clone:$c}' > "$A/b.json"
c="$(clone c c-1)"; mkdir -p "$c/.agents/team/runs/c-1"; printf '{}\n' > "$c/.agents/team/runs/c-1/closed.json"
jq -n --arg c "$c" '{team:"c", ticket:"3", run:"c-1", clone:$c}' > "$A/c.json"
c="$(clone m m-1)"; mkdir -p "$c/.agents/team/runs/m-1"; printf 'merged 2026-12-03T00:00:00Z\n' > "$c/.agents/team/runs/m-1/finalized"
jq -n --arg c "$c" '{team:"m", ticket:"4", run:"m-1", clone:$c}' > "$A/m.json"
c="$(clone d d-1)"; jq -n --arg c "$c" '{team:"d", ticket:"5", run:"d-2", clone:$c}' > "$A/d.json"
c="$(clone e)"; jq -n --arg c "$c" '{team:"e", ticket:"6", run:"e-1", clone:$c}' > "$A/e.json"
run "$d" effect --to tracker
[ "$RC" -eq 0 ] && line open_runs=2 && line 'run=a 1 a-1' && line 'run=h 8 h-1' && line open_runs_check=complete \
  || { ok=1; echo "  runs: $OUT / $ERR"; }
check "$ok" "effect: counts open runs and skips closed ones"

# ---- 18 ----
ok=0
d="$W/c18"; cp -R "$C17" "$d"; A="$d/.agents/team/anchors"
printf '{\n' > "$A/f.json"
jq -n '{team:"g", ticket:"7", run:"g-1"}' > "$A/g.json"
jq -n '{team:"n", ticket:"9", run:"n-1", clone:"/nonexistent/moved-clone"}' > "$A/n.json"
run "$d" effect --to tracker
[ "$RC" -eq 0 ] && line open_runs=2 && line 'open_runs_check=incomplete — 3 anchor(s) or clone file(s) unreadable' \
  || { ok=1; echo "  incomplete: $OUT"; }
d="$(fx c18b '{}')"; mkdir -p "$d/.agents/team"; printf '{}\n' > "$d/.agents/team/team.json"
run "$d" effect --to local
[ "$RC" -eq 0 ] && line open_runs=0 && line 'open_runs_check=incomplete — a team clone; the anchors live in the main checkout' || ok=1
check "$ok" "effect: an unreadable anchor makes the count incomplete"

# ---- 19 ----
ok=0
for d in "$C12" "$C15" "$C17"; do
  before="$(snap "$d")"
  run "$d" show; run "$d" recommend --mode brownfield --tracker github; run "$d" effect --to none
  [ "$(snap "$d")" = "$before" ] || ok=1
done
check "$ok" "read-only: no op changes the fixture tree"

# ---- the owner op (#460) ----
oline3() {  # oline3 <owner> <backlog_file> → RC 0 and exactly three lines in the contract order
  [ "$RC" -eq 0 ] && [ "$(nlines)" -eq 3 ] \
    && [ "$(printf '%s\n' "$OUT" | sed -n 1p)" = "owner=$1" ] \
    && [ "$(printf '%s\n' "$OUT" | sed -n 2p)" = "backlog_file=$2" ] \
    && printf '%s\n' "$OUT" | sed -n 3p | grep -q '^repair='
}
REP_VALUE='must be tracker, local or none — repair: run /setup:start --rerun'
REP_NONE='needs a tracker, but the effective tracker is none — repair:'
REP_JSON='is not valid JSON (one JSON object expected) — repair:'

# ---- 30 ----
ok=0
d="$(fx o1)"; run "$d" owner
oline3 legacy absent && line repair=none || { ok=1; echo "  no profile: $OUT / $ERR"; }
d="$(fx o1b '{"tracker":"jira","workflow":{"preset":"trunk"}}')"; run "$d" owner
oline3 legacy absent && line repair=none || ok=1
mkdir -p "$W/o1c"; run "$W/o1c" owner
oline3 legacy absent && line repair=none || { ok=1; echo "  not a repo: $OUT / $ERR"; }
check "$ok" "owner: no key gives legacy with exit 0"

# ---- 31 ----
ok=0
d="$(fx o2 '{"workflow":{"backlog_source":"local"}}')"; backlog "$d"; O2="$d"; run "$d" owner
oline3 local present && line repair=none || ok=1
d="$(fx o2b '{"workflow":{"backlog_source":"none"}}')"; run "$d" owner
oline3 none absent && line repair=none || ok=1
d="$(fx o2c '{"tracker":"jira","workflow":{"backlog_source":"tracker"}}')"; backlog "$d"; O2C="$d"; run "$d" owner
oline3 tracker present && line repair=none || { ok=1; echo "  tracker jira: $OUT / $ERR"; }
p="$(jq -c '{tracker:"none", workflow:{backlog_source:"tracker"}, teams:(.teams|del(.github)|.tracker="jira"|.pr_provider="none")}' "$ROOT/.claude/project-profile.json.example")"
d="$(fx o2d "$p")"; run "$d" owner
oline3 tracker absent && line repair=none || { ok=1; echo "  teams jira: $OUT / $ERR"; }
d="$(fx o2e '{"workflow":{"backlog_source":"local"}}')"; mkdir -p "$d/.agents"; : > "$d/.agents/backlog.md"; run "$d" owner
oline3 local absent || ok=1
check "$ok" "owner: local, none and tracker give their owner with exit 0"

# ---- 32 ----
ok=0
d="$(fx o3 '{"tracker":"none","workflow":{"backlog_source":"tracker"}}')"; run "$d" owner
oline3 invalid absent && printf '%s\n' "$OUT" | grep -q "^repair=.*$REP_NONE" || { ok=1; echo "  $OUT"; }
check "$ok" "owner: tracker with tracker none gives invalid and the repair line"

# ---- 33 ----
ok=0
d="$(fx o4 '{"tracker":"github","workflow":{"backlog_source":"tracker"}}')"; run "$d" owner
oline3 tracker absent && ! line repair=none && ! line repair= && printf '%s\n' "$OUT" | grep -q '^repair=.*github.repo' \
  || { ok=1; echo "  $OUT / $ERR"; }
check "$ok" "owner: tracker whose tracker does not resolve keeps tracker with the adapter message"

# ---- 34 ----
ok=0
for v in '"jira"' 'null' '""' '3'; do
  d="$(fx "o5-$v" "{\"workflow\":{\"backlog_source\":$v}}")"; run "$d" owner
  oline3 invalid absent && printf '%s\n' "$OUT" | grep -qF "$REP_VALUE" || { ok=1; echo "  value $v: $OUT"; }
done
d="$(fx o5j '{')"; run "$d" owner
oline3 invalid absent && printf '%s\n' "$OUT" | grep -qF "repair=.claude/project-profile.json $REP_JSON" \
  && ! printf '%s\n' "$OUT" | grep -q 'error:' || { ok=1; echo "  json: $OUT / $ERR"; }
check "$ok" "owner: other values and bad JSON give invalid with exit 0"

# ---- 35 ----
ok=0
OUT="$(cd "$W" && bash "$RES" owner --root "$O2" 2> "$W/err")"; RC=$?
oline3 local present || { ok=1; echo "  --root: $OUT"; }
OUT="$(cd "$W" && bash "$RES" owner --root "$W/no-such-dir" 2> "$W/err")"; RC=$?
oline3 invalid absent && line "repair=--root $W/no-such-dir is not a directory" || { ok=1; echo "  missing root: $OUT"; }
par="$(fx o6 '{}')"; mkdir -p "$par/child/.claude"
printf '%s\n' '{"tracker":"jira","workflow":{"backlog_source":"tracker"}}' > "$par/child/.claude/project-profile.json"
OUT="$(cd "$par" && bash "$RES" owner --root "$par/child" 2> "$W/err")"; RC=$?
child="$(cd "$par/child" && pwd -P)"
oline3 tracker absent && line "repair=tracker not verifiable — $child is not a git toplevel" || { ok=1; echo "  nested: $OUT"; }
run "$par" owner
oline3 legacy absent || ok=1
check "$ok" "owner: --root reads the given directory and a non-toplevel tracker is not verifiable"

# ---- 36 ----
ok=0
d="$(fx o7 '{}')"
run "$d" owner extra; [ "$RC" -eq 2 ] && eline usage || ok=1
run "$d" owner --to local; [ "$RC" -eq 2 ] && eline usage || ok=1
run "$d" owner --root; [ "$RC" -eq 2 ] && eline usage || ok=1
run "$d" effect --to local --root .; [ "$RC" -eq 2 ] && eline usage || ok=1
check "$ok" "owner: an extra argument exits 2"

# ---- 37 ----
ok=0
for d in "$O2" "$O2C" "$C17"; do
  before="$(snap "$d")"
  run "$d" owner; run "$d" owner --root "$d"
  [ "$(snap "$d")" = "$before" ] || ok=1
done
check "$ok" "read-only: owner changes no fixture file"

# ---- the /setup:start blocks ----
ok=0
extract "$START" '# setup-start:profile-fresh' "$W/fresh.sh" || ok=1
extract "$START" '# setup-start:profile-write' "$W/write.sh" || ok=1
OWN="$(sed -n 's/.*The `workflow` keys A\.3 owns — `\([^`]*\)`.*/\1/p' "$ROOT/$START" 2>/dev/null | head -n 1)"
OWN="$(printf '%s' "$OWN" | jq -Rc 'split(" ") | map(select(. != ""))' 2>/dev/null)" || ok=1
[ "$ok" -eq 0 ] || { check 1 "setup: the profile blocks and the owned-keys list are present"; finish; }
DJ() {  # DJ <Q9 answer | ""> → the derived keys of the fixture interview (Q4 jira, preset feature-branch)
  if [ -n "$1" ]; then
    printf '{"tracker":"jira","commands":{"jira":true},"workflow":{"preset":"feature-branch","backlog_source":"%s"}}' "$1"
  else
    printf '{"tracker":"jira","commands":{"jira":true},"workflow":{"preset":"feature-branch"}}'
  fi
}
fresh() { printf '%s\n' "$2" > "$1/derived.json"; (cd "$1" && D=derived.json bash "$W/fresh.sh") > /dev/null 2>&1; }
prepare() {  # prepare <dir> <derived json> → PRC, PDIR
  printf '%s\n' "$2" > "$1/derived.json"
  PDIR="$(cd "$1" && STEP=prepare D=derived.json OWN="$OWN" bash "$W/write.sh" 2> /dev/null)"
  PRC=$?
  PDIR="$(printf '%s\n' "$PDIR" | tail -n 1)"
}
commit() { (cd "$1" && STEP=commit DIR="$2" bash "$W/write.sh") > /dev/null 2>&1; }
leftover() { ls -A "$1/.claude" | grep -q '^\.profile-fresh\.\|^\.profile-write\.'; }  # 0 = a temp file is left

# ---- 20 ----
ok=0
d="$(fx c20)"; C20="$d"
run "$d" recommend --mode brownfield --tracker jira
line recommended=tracker || ok=1
Q9=tracker
fresh "$d" "$(DJ "$Q9")" || ok=1
run "$d" show
[ "$RC" -eq 0 ] && line backlog_source=tracker && line source=profile || { ok=1; echo "  fresh: $OUT / $ERR"; }
cp "$d/.claude/project-profile.json" "$W/c20.before"
fresh "$d" "$(DJ local)"; rc=$?
[ "$rc" -eq 2 ] && cmp -s "$d/.claude/project-profile.json" "$W/c20.before" || ok=1
leftover "$d" && ok=1
check "$ok" "setup: a first run with existing code and tracker jira writes tracker"

# ---- 21 ----
ok=0
d="$C20"; cp "$d/.claude/project-profile.json" "$W/c21.before"
run "$d" recommend --mode brownfield --tracker jira
line reason=recorded && line recommended=tracker || ok=1
prepare "$d" "$(DJ tracker)"; [ "$PRC" -eq 0 ] && commit "$d" "$PDIR" || ok=1
cmp -s "$d/.claude/project-profile.json" "$W/c21.before" || ok=1
d="$(fx c21b)"
run "$d" recommend --mode brownfield --tracker jira
line recommended=tracker || ok=1
Q9=local
fresh "$d" "$(DJ "$Q9")" || ok=1
run "$d" recommend --mode brownfield --tracker jira
line recommended=local && line reason=recorded || ok=1
cp "$d/.claude/project-profile.json" "$W/c21b.before"
prepare "$d" "$(DJ local)"; [ "$PRC" -eq 0 ] && commit "$d" "$PDIR" || ok=1
cmp -s "$d/.claude/project-profile.json" "$W/c21b.before" && jq -e '.workflow.backlog_source == "local"' "$d/.claude/project-profile.json" > /dev/null || ok=1
check "$ok" "setup: a rerun keeps the recorded value"

# ---- 22 ----
ok=0
LEG='{"schema":1,"tracker":"jira","commands":{"jira":true},"workflow":{"preset":"feature-branch"}}'
d="$(fx c22 "$LEG")"
prepare "$d" "$(DJ "")"; [ "$PRC" -eq 0 ] && commit "$d" "$PDIR" || ok=1
jq -e '.workflow | has("backlog_source") | not' "$d/.claude/project-profile.json" > /dev/null || ok=1
d="$(fx c22b "$LEG")"
prepare "$d" "$(DJ tracker)"
[ "$PRC" -eq 0 ] && jq -e '.workflow.backlog_source == "tracker"' "$d/$PDIR/candidate.json" > /dev/null \
  && jq -e '.workflow | has("backlog_source") | not' "$d/.claude/project-profile.json" > /dev/null || ok=1
run "$d" effect --to tracker
line from=unset && line to=tracker || ok=1
check "$ok" "setup: a legacy rerun leaves the key absent or previews the chosen owner"

# ---- 23 ----
ok=0
printf '%s\n' "$OWN" | jq -e 'index("backlog_source") != null' > /dev/null || ok=1
check "$ok" "setup: the owned workflow keys include backlog_source"

# ---- 24 ----
ok=0
for lit in 'allowed-tools: Bash(bash .claude/lib/backlog-source.sh:*)' \
  '**Kto prowadzi plan pracy?** / **Who owns the work plan?**' \
  '→ `workflow.backlog_source` (`tracker` | `local` | `none`)' \
  'bash .claude/lib/backlog-source.sh recommend --mode' \
  'bash .claude/lib/backlog-source.sh effect --to' \
  '`/prime-ba` → `/brainstorm-ba` → `/jira create`' \
  'Zostaw bez zmian / Leave unset (legacy)' \
  'Keep is not offered for Q9 whenever recommend prints current_source=invalid' \
  'After every Q4 change on Screen 3, run recommend again' \
  'asked right after Screen 2, before A.3 prepares the candidate' \
  '# setup-start:profile-fresh' \
  'Jira · GitHub issues · Brak zewnętrznego trackera / Jira · GitHub issues · No external tracker'; do
  has "$START" "$lit" || { ok=1; echo "  missing: $lit"; }
done
has "$START" 'Lokalny backlog: zadania prowadzimy w pliku' && ok=1
has "$START" 'Komendy, które pytają, czy jest backlog' && ok=1
check "$ok" "setup: start.md carries Q9, the frontmatter permission and the Phase C branch"

# ---- 25 ----
ok=0
for f in .claude/commands/setup/teams.md .claude/lib/team-setup.sh; do
  [ -f "$ROOT/$f" ] || ok=1
  grep -q backlog_source "$ROOT/$f" && ok=1
done
check "$ok" "setup: teams.md and team-setup.sh never name backlog_source"

# ---- 26 ----
ok=0
jq -e '.workflow.backlog_source == "local" and (.workflow._backlog_source_doc | test("only writer")) and (._tracker_doc | test("backlog_source"))' \
  "$ROOT/.claude/project-profile.json.example" > /dev/null 2>&1 || ok=1
check "$ok" "setup: the profile example documents backlog_source"

# ---- 27 ----
ok=0
j="$(node "$ROOT/.claude/lib/backlog-check.mjs" --mapped --root "$C15" 2> /dev/null)"; rc=$?
[ "$rc" -eq 0 ] && [ "$(printf '%s\n' "$j" | wc -l | tr -d ' ')" -eq 1 ] \
  && printf '%s\n' "$j" | jq -e '.epics == 1 and .tasks == 2 and .reason == null' > /dev/null 2>&1 || ok=1
node "$ROOT/.claude/lib/backlog-check.mjs" --mapped --json --root "$C15" > /dev/null 2>&1; rc=$?
[ "$rc" -eq 2 ] || ok=1
check "$ok" "backlog-check: --mapped prints the counts as JSON and refuses other flags"

# ---- 28 ----  (#476: Jira allows `_` after the first letter of a project key)
ok=0
C28="$(fx c28 '{}')"; backlog "$C28" OPS_CORE-41 OPS_CORE-42 'OPS_CORE-42 (unverified)'
j="$(node "$ROOT/.claude/lib/backlog-check.mjs" --mapped --root "$C28" 2> /dev/null)"; rc=$?
[ "$rc" -eq 0 ] && [ "$(printf '%s\n' "$j" | wc -l | tr -d ' ')" -eq 1 ] \
  && printf '%s\n' "$j" | jq -e '.epics == 1 and .tasks == 2 and .reason == null' > /dev/null 2>&1 || ok=1
check "$ok" "backlog-check: --mapped counts a Jira key with an underscore"

finish
