#!/usr/bin/env bash
# team-suite: serial
# Test of the machine-wide environment pool (.claude/lib/env-pool/): reserve, release, held, status,
# sweep, the watchdog, takeovers and the main-checkout contract, against a stub app (a python
# http.server per slot plus a URL-less worker). Order is driven by handshake files; no assertion
# bounds a duration. Every call goes through the documented "$HARNESS_MAIN/.claude/lib/env-pool/env-pool.sh".
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIBDIR="$(cd "$HERE/.." && pwd)"
WORK="$(mktemp -d)"
WORK="$(cd "$WORK" && pwd -P)"
unset HARNESS_MAIN HARNESS_REGISTRY HARNESS_ADDRESS HARNESS_BACKEND ENV_POOL_TEST_PAUSE ENV_POOL_TEST_HOLD_SECS
export HOME="$WORK/home" ENV_POOL_DIR="$WORK/pools" ENV_POOL_LOG="$WORK/pool.log" ENV_POOL_POLL=0.1
export ENV_POOL_NOTICE=1
mkdir -p "$HOME"
PIDS=()
CHECKS=0
HOST="$(python3 -I -c 'import socket; print(socket.gethostname())')"

( exec </dev/null >/dev/null 2>&1; sleep 400; touch "$WORK/watchdog"; kill -TERM $$ ) &
WD=$!

cleanup() {
  local p f
  exec 2>/dev/null  # bash reports every killed background job
  pkill -P "$WD" 2>/dev/null; kill "$WD" 2>/dev/null
  for p in ${PIDS[@]+"${PIDS[@]}"}; do kill -9 -- "-$p" 2>/dev/null; kill -9 "$p" 2>/dev/null; done
  # Stub servers and workers are their own session leaders: end them by their recorded pids.
  for f in "$WORK"/*/run/slot-*.pids "$WORK"/*/run/slot-*.hang "$WORK"/*/run/slot-*.linger; do
    [ -f "$f" ] || continue
    while read -r p _; do [ -z "$p" ] || kill -9 "$p" 2>/dev/null; done < "$f"
  done
  # Watchdogs of this test's pools (the engine spawns them in their own sessions).
  for f in "$ENV_POOL_DIR"/*/slots/*/state.json; do
    [ -f "$f" ] || continue
    p="$(jq -r '.watchdog.pid // empty' "$f" 2>/dev/null)"; [ -z "$p" ] || kill -9 "$p" 2>/dev/null
  done
  rm -rf "$WORK"
}
trap cleanup EXIT
trap '[ ! -f "$WORK/watchdog" ] || echo "env-pool-test: FAIL — watchdog (400s)" >&2; exit 1' TERM

fail() {
  local f
  echo "env-pool-test: FAIL — $1" >&2
  for f in "$WORK"/*.out "$WORK"/*.err; do [ ! -s "$f" ] || { echo "--- $f"; tail -5 "$f"; } >&2; done
  [ ! -s "$ENV_POOL_LOG" ] || { echo "--- pool log"; tail -15 "$ENV_POOL_LOG"; } >&2
  exit 1
}
# check <label> <cmd…> | check <label> '<shell expression>' (one argument: evaluated)
check() {
  local label="$1"; shift
  if [ $# -eq 1 ]; then eval "$1" || fail "$label"; else "$@" || fail "$label"; fi
  CHECKS=$((CHECKS + 1))
}
has() { grep -qF -- "$1" "$2" 2>/dev/null; }
wait_for() {  # wait_for <label> <cmd…> — poll every 0.1 s, give up after 300 polls (~30 s)
  local label="$1" i=0; shift
  until "$@"; do
    i=$((i + 1)); [ "$i" -lt 300 ] || fail "$label: not reached in 30s"
    sleep 0.1
  done
}
own_group() { [ "$(ps -o pgid= -p "$1" 2>/dev/null | tr -d ' ')" = "$1" ]; }
alive() { kill -0 "$1" 2>/dev/null; }
dead() { ! kill -0 "$1" 2>/dev/null; }
dead_pid() { sleep 0 & DEAD=$!; wait "$DEAD"; }

# ---- fixtures -------------------------------------------------------------------------------------
cat > "$WORK/stub-env.sh" <<'EOF'
#!/bin/sh
# Stub project environment: stub-env.sh <start|stop|url>; cwd = the main checkout, minimal env.
set -u
N="$ENV_POOL_SLOT"; PORT=$(( $(cat stub-base-port) + N )); D="data/slot-$N"; P="run/slot-$N.pids"
mkdir -p run
lst() { ps -o lstart= -p "$1" 2>/dev/null | tr -s ' ' | sed 's/^ //;s/ $//'; }
launch() {  # detached into its own session (macOS has no setsid binary)
  nohup python3 -c 'import os,sys; os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])' "$@" >/dev/null 2>&1 &
  echo "$! $(lst $!)" >> "$P"
}
case "$1" in
  url)
    if [ -f "url-override" ]; then cat url-override; else echo "http://127.0.0.1:$PORT"; fi ;;
  start)
    echo "start slot=$N cwd=$(pwd -P) clone=${ENV_POOL_CLONE:-} what=${ENV_POOL_WHAT:-}" >> run/stub.log
    # "gone" in the last log line: a failed start stays exit 5, never the holder-gone exit 4.
    [ ! -f "fail-start-$N" ] || { echo "start failed by flag: server has gone away" >&2; exit 1; }
    python3 -c 'import socket,sys; s=socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("127.0.0.1", int(sys.argv[1])))' "$PORT" 2>/dev/null \
      || { echo "port $PORT taken" >&2; exit 1; }
    rm -rf "$D"; mkdir -p "$D"
    echo "slot-$N $(basename "$ENV_POOL_CLONE")" > "$D/index.html"; echo ok > "$D/ready.html"
    : > "$P"
    if [ -f "hang-start-$N" ]; then
      launch sleep 600
      sleep 600 & echo $! > "run/slot-$N.hang"; wait; exit 0
    fi
    launch python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$D"
    launch sleep 600
    if [ -f "linger-start-$N" ]; then sleep 600 & echo $! > "run/slot-$N.linger"; fi
    i=0
    until python3 -c 'import urllib.request,sys; urllib.request.urlopen(sys.argv[1], timeout=1)' "http://127.0.0.1:$PORT/ready.html" 2>/dev/null; do
      i=$((i + 1)); [ "$i" -lt 50 ] || { echo "own server not up" >&2; exit 1; }; sleep 0.1
    done ;;
  stop)
    h=0; [ -f "run/slot-$N.hang" ] && kill -0 "$(cat "run/slot-$N.hang")" 2>/dev/null && h=1
    echo "stop slot=$N cwd=$(pwd -P) hang_alive=$h" >> run/stops.log
    rm -f "run/slot-$N.hang"
    [ ! -f "fail-stop-$N" ] || { echo "stop failed by flag" >&2; exit 1; }
    if [ -f "$P" ]; then
      while read -r pid rest; do
        [ -n "$pid" ] && [ "$(lst "$pid")" = "$rest" ] && kill -TERM "$pid" 2>/dev/null
      done < "$P"
      i=0
      while read -r pid rest; do
        while [ -n "$pid" ] && [ "$(lst "$pid")" = "$rest" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
        [ -z "$pid" ] || [ "$(lst "$pid")" != "$rest" ] || kill -KILL "$pid" 2>/dev/null
      done < "$P"
      rm -f "$P"
    fi
    if [ -f "wedge-stop-$N" ]; then  # exit 0, but leave a listener that accepts and never answers
      W="run/slot-$N.wedge"; rm -f "$W"
      nohup python3 -c 'import os,socket,sys,time; os.setsid(); s=socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("127.0.0.1", int(sys.argv[1]))); s.listen(8); open(sys.argv[2], "w").write(str(os.getpid())); time.sleep(600)' "$PORT" "$W" >/dev/null 2>&1 &
      i=0; until [ -s "$W" ] || [ "$i" -ge 50 ]; do sleep 0.1; i=$((i + 1)); done
    fi ;;
esac
exit 0
EOF

free_base() {  # a base port whose base+1..base+5 are bindable now
  python3 -I -c '
import random, socket
for _ in range(200):
    b = random.randrange(20000, 40000, 10)
    try:
        for p in range(b + 1, b + 6):
            s = socket.socket(); s.bind(("127.0.0.1", p)); s.close()
    except OSError:
        continue
    print(b); break'
}

CONTRACT='{"start": "sh stub-env.sh start", "stop": "sh stub-env.sh stop", "url": "sh stub-env.sh url",
  "ready_path": "/ready.html", "ready_timeout_s": 10, "stop_timeout_s": 10, "max_hold_min": 30, "needs_secret": false}'

mk_main() {  # mk_main <dir> <origin|-> <slots|-> [contract json]
  local d="$1" c="${4:-$CONTRACT}"
  mkdir -p "$d/.claude/lib" "$d/.agents/team/inbox/Supervisor/new" || fail "mk_main $d"
  git init -q "$d" || fail "git init $d"
  [ "$2" = - ] || git -C "$d" remote add origin "$2"
  cp -R "$LIBDIR/env-pool" "$d/.claude/lib/env-pool" || fail "copy env-pool kit"
  cp -R "$LIBDIR/lockq" "$d/.claude/lib/lockq" || fail "copy lockq"
  cp "$LIBDIR/team-inbox.sh" "$d/.claude/lib/" || fail "copy team-inbox.sh"
  rm -rf "$d/.claude/lib/env-pool/__pycache__" "$d/.claude/lib/lockq/__pycache__"
  printf '{"env_pool": %s}\n' "$c" > "$d/.claude/qa-env.json"
  if [ "$3" = - ]; then echo '{}'; else printf '{"workflow": {"env_pool": {"slots": %s}}}\n' "$3"; fi \
    > "$d/.claude/project-profile.json"
  cp "$WORK/stub-env.sh" "$d/stub-env.sh"
  free_base > "$d/stub-base-port"
  printf 'run/\ndata/\n' > "$d/.gitignore"
  { git -C "$d" add -A && git -C "$d" -c user.name=t -c user.email=t@t commit -qm init; } || fail "commit $d"
}
mk_clone() {  # mk_clone <main> <dir> [team]
  git clone -q "$1" "$2" || fail "clone $2"
  [ -z "${3:-}" ] || { mkdir -p "$2/.agents/team" && echo '{"team":"alfa"}' > "$2/.agents/team/team.json"; }
}
set_qa() { local f="$1/.claude/qa-env.json"; jq "$2" "$f" > "$f.tmp" && mv "$f.tmp" "$f"; }
set_slots() { printf '{"workflow": {"env_pool": {"slots": %s}}}\n' "$2" > "$1/.claude/project-profile.json"; }
keyof() { python3 -I "$LIBDIR/env-pool/env_pool.py" key "$1"; }
rootof() { echo "$ENV_POOL_DIR/$(keyof "$1")"; }

# ep <name> <main> <cwd> <args…> → RC; a foreground call of main's env-pool.sh from <cwd>
ep() {
  local name="$1" m="$2" cwd="$3"; shift 3
  (cd "$cwd" && HARNESS_MAIN="$m" bash "$m/.claude/lib/env-pool/env-pool.sh" "$@") \
    </dev/null >"$WORK/$name.out" 2>"$WORK/$name.err"
  RC=$?
}
# bg <name> <main> <cwd> [VAR=val…] -- <args…> → SPAWNED (own process group); exit code in <name>.rc
bg() {
  local name="$1" m="$2" cwd="$3"; shift 3
  local envs=()
  while [ $# -gt 0 ] && [ "$1" != -- ]; do envs+=("$1"); shift; done
  shift
  python3 -I -c 'import os,sys; os.setpgid(0,0); os.execvp(sys.argv[1], sys.argv[1:])' \
    env ${envs[@]+"${envs[@]}"} HARNESS_MAIN="$m" bash -c 'cd "$1" && shift && bash "$@"; echo $? > "$0"' \
    "$WORK/$name.rc" "$cwd" "$m/.claude/lib/env-pool/env-pool.sh" "$@" \
    </dev/null >"$WORK/$name.out" 2>"$WORK/$name.err" &
  SPAWNED=$!
  PIDS+=("$SPAWNED")
  wait_for "spawn $name" own_group "$SPAWNED"
}
holder() {  # a Claude stand-in → H
  python3 -I -c 'import os; os.setpgid(0,0); os.execvp("sleep", ["sleep", "600"])' </dev/null >/dev/null 2>&1 &
  H=$!; PIDS+=("$H")
}
res_fg() {  # res_fg <name> <main> <cwd> [args…] → RC, SLOT, URL, TOKEN; holder stand-in in H_<name>
  local name="$1" m="$2" cwd="$3"; shift 3
  holder; eval "H_$name=$H"
  ep "$name" "$m" "$cwd" reserve --holder-pid "$H" --what "$name" "$@"
  parse "$name"
}
parse() {
  SLOT="$(sed -n 's/^reserved slot=\([0-9]*\) .*/\1/p' "$WORK/$1.out")"
  URL="$(sed -n 's/^reserved .* url=\([^ ]*\) .*/\1/p' "$WORK/$1.out")"
  TOKEN="$(sed -n 's/^reserved .* token=\([^ ]*\) .*/\1/p' "$WORK/$1.out")"
}
reserved() { grep -q '^reserved slot=' "$WORK/$1.out" 2>/dev/null; }
rc_is() { [ -f "$WORK/$1.rc" ] && [ "$(cat "$WORK/$1.rc")" = "$2" ]; }
rc_set() { [ -s "$WORK/$1.rc" ]; }
get() { python3 -I -c 'import urllib.request,sys; print(urllib.request.urlopen(sys.argv[1], timeout=3).read().decode().strip())' "$1" 2>/dev/null; }
code() {
  python3 -I -c '
import urllib.request, urllib.error, sys
class N(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *a, **k):
        return None
try:
    print(urllib.request.build_opener(N).open(sys.argv[1], timeout=3).status)
except urllib.error.HTTPError as e:
    print(e.code)
except Exception:
    print(0)' "$1"
}
code_is() { [ "$(code "$1")" = "$2" ]; }
status_of() { (cd "$1" && HARNESS_MAIN="$1" bash "$1/.claude/lib/env-pool/env-pool.sh" status 2>&1); }
slot_free() { [ ! -f "$2/slots/$1/state.json" ]; }  # slot_free <n> <pool root>
state_is() { [ "$(jq -r .state "$3/slots/$1/state.json" 2>/dev/null)" = "$2" ]; }
helper_of() { jq -r '.helper.pid // empty' "$2/slots/$1/state.json" 2>/dev/null; }
pids_of() { [ -f "$1/run/slot-$2.pids" ] && awk '{print $1}' "$1/run/slot-$2.pids"; }
all_dead() { local p; for p in "$@"; do alive "$p" && return 1; done; return 0; }
all_alive() { local p; for p in "$@"; do dead "$p" && return 1; done; return 0; }
inbox_count() { ls "$1/.agents/team/inbox/Supervisor/new" 2>/dev/null | grep -c -- '-env-pool-environment' || true; }
inbox_has() { grep -lF -- "$2" "$1"/.agents/team/inbox/Supervisor/new/*-env-pool-environment*.md >/dev/null 2>&1; }
count() { if [ -f "$2" ]; then grep -c -- "$1" "$2" || true; else echo 0; fi; }
starts() { count '^start ' "$1/run/stub.log"; }
stops() { count '^stop ' "$1/run/stops.log"; }
last_stop() { tail -1 "$1/run/stops.log" 2>/dev/null; }
waiting() { status_of "$1" | grep -qF "waiting: $(basename "$2") $3 "; }
waiters() { status_of "$1" | sed -n 's/^waiting: [^ ]* \([^ ]*\) .*/\1/p' | tr '\n' ' '; }
nothing_started() {  # nothing_started <main> <origin> — no stub run, no starting line for its key
  [ ! -e "$1/run" ] && ! grep -q "starting slot=[0-9]* key=$(keyof "$2") " "$ENV_POOL_LOG" 2>/dev/null
}
plant() {  # plant <root> <n> <json> — a slot record as the engine writes it
  mkdir -p "$1/slots/$2" && printf '%s\n' "$3" > "$1/slots/$2/state.json" && chmod 600 "$1/slots/$2/state.json"
}
stub() { (cd "$1" && env -i PATH="$PATH" HOME="$HOME" ENV_POOL_SLOT="$2" ENV_POOL_CLONE="$1" sh stub-env.sh "$3" >/dev/null 2>&1); }

O_MAIN=https://github.com/acme/app.git
M="$WORK/main"; mk_main "$M" "$O_MAIN" 2
C1="$WORK/c1"; mk_clone "$M" "$C1" team
C2="$WORK/c2"; mk_clone "$M" "$C2"
C3="$WORK/c3"; mk_clone "$M" "$C3"
R="$(rootof "$O_MAIN")"
[ -n "$R" ] && [ "$R" != "$ENV_POOL_DIR/" ] || fail "no pool key (env_pool.py key)"

# ---- 1. two at once -----------------------------------------------------------------------------
L="pool of 2: two reserve at once on different slots and markers"
holder; H1=$H; holder; H2=$H
bg r1 "$M" "$C1" -- reserve --holder-pid "$H1" --what r1
bg r2 "$M" "$C2" -- reserve --holder-pid "$H2" --what r2
wait_for "r1 reserved" reserved r1
wait_for "r2 reserved" reserved r2
parse r1; S1=$SLOT; U1=$URL; T1=$TOKEN
parse r2; S2=$SLOT; U2=$URL; T2=$TOKEN
check "$L" '[ -n "$S1" ] && [ -n "$S2" ] && [ "$S1" != "$S2" ]'
check "$L" '[ "$(get "$U1")" = "slot-$S1 c1" ]'
check "$L" '[ "$(get "$U2")" = "slot-$S2 c2" ]'
# python3 -I still writes bytecode for imported modules: the kit must leave no __pycache__/ behind.
check "$L (no bytecode)" '[ ! -e "$M/.claude/lib/lockq/__pycache__" ] && [ ! -e "$M/.claude/lib/env-pool/__pycache__" ]'
wait_for "r1 exit" rc_is r1 0

# ---- 2. order ------------------------------------------------------------------------------------
L="third caller waits in order and gets the first freed slot"
holder; H3=$H; holder; H4=$H
bg r3 "$M" "$C3" -- reserve --holder-pid "$H3" --what r3
wait_for "r3 queued" waiting "$M" "$C3" r3
bg r4 "$M" "$C1" -- reserve --holder-pid "$H4" --what r4
wait_for "r4 queued" waiting "$M" "$C1" r4
check "$L" '[ "$(waiters "$M")" = "r3 r4 " ]'
check "$L" '! reserved r3 && ! reserved r4'
if [ "$S1" = 1 ]; then T_one=$T1; T_two=$T2; else T_one=$T2; T_two=$T1; fi
ep rel1 "$M" "$M" release "$T_one"
check "$L" '[ "$RC" = 0 ]'
wait_for "r3 reserved" reserved r3
parse r3; T3=$TOKEN
check "$L" '[ "$SLOT" = 1 ]'
check "$L" '[ "$(waiters "$M")" = "r4 " ] && ! reserved r4'
ep rel2 "$M" "$M" release "$T_two"
wait_for "r4 reserved" reserved r4
parse r4; T4=$TOKEN
check "$L" '[ "$SLOT" = 2 ]'

# ---- 3. data reset -------------------------------------------------------------------------------
L="data of one reservation is not visible to the next on the same slot"
parse r3; echo secret > "$M/data/slot-1/written"
check "$L" '[ "$(code "$URL/written")" = 200 ]'
ep rel3 "$M" "$M" release "$T3"
check "$L" '[ "$RC" = 0 ]'
res_fg r5 "$M" "$C2"
check "$L" '[ "$RC" = 0 ] && [ "$SLOT" = 1 ]'
check "$L" '[ "$(code "$URL/written")" = 404 ] && [ "$(get "$URL")" = "slot-1 c2" ]'
ep rel4 "$M" "$M" release "$TOKEN"; ep rel5 "$M" "$M" release "$T4"
check "$L" '[ "$(status_of "$M" | head -1)" = "environments: 0/2" ]'

# ---- 4. dead holder ------------------------------------------------------------------------------
L="dead holder loses the slot and the Supervisor is told"
res_fg r6 "$M" "$C1"; S6=$SLOT
P6="$(pids_of "$M" "$S6")"
check "$L" '[ "$RC" = 0 ] && [ -n "$P6" ]'
before="$(inbox_count "$M")"
kill -9 "$H_r6"; wait "$H_r6" 2>/dev/null
ep sw4 "$M" "$M" sweep
check "$L" '[ "$RC" = 0 ] && slot_free "$S6" "$R"'
check "$L" 'all_dead $P6 && [ ! -f "$M/run/slot-$S6.pids" ]'
check "$L" '[ "$(inbox_count "$M")" -gt "$before" ] && inbox_has "$M" "dead holder"'
check "$L" 'grep -q "dead holder" "$ENV_POOL_LOG"'

# ---- 5. time limit -------------------------------------------------------------------------------
L="time limit expires the slot without a further pool command"
holder; H7=$H
(cd "$C2" && ENV_POOL_TEST_HOLD_SECS=3 HARNESS_MAIN="$M" bash "$M/.claude/lib/env-pool/env-pool.sh" reserve --holder-pid "$H7" --what r7) \
  </dev/null >"$WORK/r7.out" 2>"$WORK/r7.err"
RC=$?
parse r7; S7=$SLOT; T7=$TOKEN; P7="$(pids_of "$M" "$S7")"
check "$L" '[ "$RC" = 0 ] && [ -n "$P7" ]'
dead_pid; printf 'pid_start=x\nclone=gone\nwhat=gone\n' > "$R/queue/00000000000000000001-$DEAD"
snap() { find "$R" -type f -exec cksum {} + | sort; }
s0="$(snap)"; status_of "$M" >/dev/null; status_of "$M" >/dev/null; s1="$(snap)"
check "$L" '[ "$s0" = "$s1" ] && [ -f "$R/queue/00000000000000000001-$DEAD" ]'
before="$(inbox_count "$M")"
wait_for "slot $S7 expired" slot_free "$S7" "$R"
check "$L" 'all_dead $P7 && alive "$H7"'
wait_for "time limit message" inbox_has "$M" "time limit"
MX="$WORK/mx"; mk_main "$MX" https://github.com/acme/never.git 1
status_of "$MX" >/dev/null
check "$L" '[ ! -e "$(rootof https://github.com/acme/never.git)" ]'

# ---- 6. stale token ------------------------------------------------------------------------------
L="old holder's release frees nothing and its held check fails"
res_fg r8 "$M" "$C3"; T8=$TOKEN
check "$L" '[ "$RC" = 0 ] && [ "$SLOT" = "$S7" ]'
ep rel7 "$M" "$C2" release "$T7"
check "$L" '[ "$RC" = 0 ] && has "not the holder" "$WORK/rel7.out"'
ep held8 "$M" "$C3" held "$T8"; check "$L" '[ "$RC" = 0 ]'
ep held7 "$M" "$C2" held "$T7"; check "$L" '[ "$RC" = 1 ]'
check "$L" 'state_is "$S7" held "$R"'
ep rel8 "$M" "$C3" release "$T8"

# ---- 7. failed stop ------------------------------------------------------------------------------
L="failed stop keeps the slot blocked and is reported"
res_fg r9 "$M" "$C1"; T9=$TOKEN
check "$L" '[ "$SLOT" = 1 ]'
touch "$M/fail-stop-1"
before="$(inbox_count "$M")"
WD9="$(jq -r '.watchdog.pid // empty' "$R/slots/1/state.json")"
ep rel9 "$M" "$C1" release "$T9"
check "$L" '[ "$RC" = 5 ]'
check "$L" 'status_of "$M" | grep -q "^slot 1: blocked"'
# A blocked slot has no deadline: its watchdog ends instead of polling until the next sweep.
check "$L (watchdog)" '[ -n "$WD9" ]'
wait_for "watchdog of the blocked slot exits" dead "$WD9"
res_fg r10 "$M" "$C2"; T10=$TOKEN
check "$L" '[ "$RC" = 0 ] && [ "$SLOT" = 2 ]'
res_fg r11 "$M" "$C3" --no-wait
check "$L" '[ "$RC" = 4 ] && [ -z "$SLOT" ]'
check "$L" '[ "$(inbox_count "$M")" -gt "$before" ] && inbox_has "$M" "stop failed"'
rm -f "$M/fail-stop-1"
ep sw7 "$M" "$M" sweep
check "$L" '[ "$RC" = 0 ] && slot_free 1 "$R"'
ep rel10 "$M" "$C2" release "$T10"

# ---- 8. failed / unready start -------------------------------------------------------------------
L="failed or unready start frees its slot"
touch "$M/fail-start-1"
res_fg r12 "$M" "$C1"
check "$L" '[ "$RC" = 5 ] && slot_free 1 "$R"'
rm -f "$M/fail-start-1"; touch "$M/hang-start-1"; set_qa "$M" '.env_pool.ready_timeout_s = 3'
res_fg r13 "$M" "$C1"
check "$L" '[ "$RC" = 5 ] && slot_free 1 "$R" && [ ! -f "$M/run/slot-1.pids" ]'
check "$L" 'last_stop "$M" | grep -q "hang_alive=0"'
rm -f "$M/hang-start-1"; set_qa "$M" '.env_pool.ready_timeout_s = 10'

# ---- 9. foreign listener -------------------------------------------------------------------------
L="foreign listener on the slot port is left running"
mkdir -p "$WORK/foreign" && echo ok > "$WORK/foreign/ready.html"
FP=$(( $(cat "$M/stub-base-port") + 1 ))
python3 -I -c 'import os,sys; os.setpgid(0,0); os.execvp(sys.argv[1], sys.argv[1:])' \
  python3 -m http.server "$FP" --bind 127.0.0.1 --directory "$WORK/foreign" </dev/null >/dev/null 2>&1 &
FOREIGN=$!; PIDS+=("$FOREIGN")
wait_for "foreign up" code_is "http://127.0.0.1:$FP/ready.html" 200
res_fg r14 "$M" "$C1"
check "$L" '[ "$RC" = 5 ] && slot_free 1 "$R"'
check "$L" 'alive "$FOREIGN" && code_is "http://127.0.0.1:$FP/ready.html" 200'
check "$L" '[ ! -f "$M/run/slot-1.pids" ]'
kill -9 "$FOREIGN"; wait "$FOREIGN" 2>/dev/null

# ---- 10. killed helpers --------------------------------------------------------------------------
L="helper killed while queued, starting or stopping does not strand the slot"
# (a) queued
holder; H15=$H; touch "$WORK/p10a"
bg r15 "$M" "$C1" ENV_POOL_TEST_PAUSE="queued:$WORK/p10a" -- reserve --holder-pid "$H15" --what r15
wait_for "r15 paused" test -s "$WORK/p10a.reached"
kill -9 "$(cat "$WORK/p10a.reached")"; rm -f "$WORK/p10a"
res_fg r16 "$M" "$C2" --wait 20
check "$L (a)" '[ "$RC" = 0 ] && alive "$H15"'
ep rel16 "$M" "$C2" release "$TOKEN"
# (b) starting, the start command running
touch "$M/hang-start-1"; holder; H17=$H
bg r17 "$M" "$C1" -- reserve --holder-pid "$H17" --what r17
wait_for "hang start running" test -s "$M/run/slot-1.hang"
wait_for "worker recorded" test -s "$M/run/slot-1.pids"
HANG="$(cat "$M/run/slot-1.hang")"; W17="$(pids_of "$M" 1)"
kill -9 "$(helper_of 1 "$R")"
ep sw10b "$M" "$M" sweep
check "$L (b)" '[ "$RC" = 0 ]'
wait_for "slot 1 freed (b)" slot_free 1 "$R"
check "$L (b)" 'dead "$HANG" && all_dead $W17 && alive "$H17"'
rm -f "$M/hang-start-1"
# (c) stopping
res_fg r18 "$M" "$C1"; T18=$TOKEN; W18="$(pids_of "$M" 1)"
touch "$WORK/p10c"
bg rel18 "$M" "$C1" ENV_POOL_TEST_PAUSE="stopping:$WORK/p10c" -- release "$T18"
wait_for "release paused" test -s "$WORK/p10c.reached"
kill -9 "$(cat "$WORK/p10c.reached")"; rm -f "$WORK/p10c"
# The record stays `stopping` with a dead helper: the sweep (or the slot's watchdog) completes it.
ep sw10c "$M" "$M" sweep
check "$L (c)" '[ "$RC" = 0 ]'
wait_for "slot 1 freed (c)" slot_free 1 "$R"
check "$L (c)" 'all_dead $W18'
# (d) spawned, before the start command's identity is published
s_before="$(starts "$M")"; holder; H19=$H; touch "$WORK/p10d"
bg r19 "$M" "$C1" ENV_POOL_TEST_PAUSE="spawned:$WORK/p10d" -- reserve --holder-pid "$H19" --what r19
wait_for "spawn paused" test -s "$WORK/p10d.reached"
kill -9 "$(cat "$WORK/p10d.reached")"; rm -f "$WORK/p10d"
wait_for "slot 1 freed by the watchdog (d)" slot_free 1 "$R"
sleep 2
check "$L (d)" '[ "$(starts "$M")" = "$s_before" ] && [ ! -f "$M/run/slot-1.pids" ]'
# (e) between claim and held, no sweep
holder; H20=$H; touch "$WORK/p10e"
bg r20 "$M" "$C1" ENV_POOL_TEST_PAUSE="starting:$WORK/p10e" -- reserve --holder-pid "$H20" --what r20
wait_for "starting paused" test -s "$WORK/p10e.reached"
kill -9 "$(cat "$WORK/p10e.reached")"; rm -f "$WORK/p10e"
wait_for "slot 1 freed by the watchdog (e)" slot_free 1 "$R"
wait_for "abandoned message" inbox_has "$M" "abandoned starting"
CHECKS=$((CHECKS + 1))
# (f) a signal held back by the lock while claiming: raised as the lock is released, the claim
# (no watchdog yet) is given back and nothing starts
s_before="$(starts "$M")"; holder; H10F=$H; touch "$WORK/p10f"
bg r10f "$M" "$C1" ENV_POOL_TEST_PAUSE="locked:$WORK/p10f" -- reserve --holder-pid "$H10F" --what r10f
wait_for "claim paused under the lock" test -s "$WORK/p10f.reached"
kill -TERM "$(cat "$WORK/p10f.reached")"; rm -f "$WORK/p10f"
wait_for "r10f exited" rc_set r10f
check "$L (f)" 'rc_is r10f 130 && slot_free 1 "$R" && slot_free 2 "$R" && [ "$(starts "$M")" = "$s_before" ]'
# (g) the same signal while taking over a dead holder's slot: the takeover is finished, not left
dead_pid; st_before="$(stops "$M")"
plant "$R" 1 "{\"state\":\"held\",\"token\":\"stale\",\"holder\":{\"pid\":$DEAD,\"start\":\"x\",\"pgid\":\"$DEAD\"},\"host\":\"$HOST\",\"clone\":\"$C1\",\"what\":\"old\",\"since\":\"2026-01-01T00:00:00Z\",\"deadline\":9999999999,\"url\":\"http://127.0.0.1:$(( $(cat "$M/stub-base-port") + 1 ))\",\"ready_ok\":1,\"helper\":null,\"cmd\":null,\"stop_sha\":\"\",\"main\":\"$M\",\"reason\":\"\",\"watchdog\":null}"
holder; H10G=$H; touch "$WORK/p10g"
bg r10g "$M" "$C1" ENV_POOL_TEST_PAUSE="locked:$WORK/p10g" -- reserve --holder-pid "$H10G" --what r10g
wait_for "takeover paused under the lock" test -s "$WORK/p10g.reached"
check "$L (g)" 'state_is 1 stopping "$R"'
kill -TERM "$(cat "$WORK/p10g.reached")"; rm -f "$WORK/p10g"
wait_for "r10g exited" rc_set r10g
check "$L (g)" 'rc_is r10g 130 && slot_free 1 "$R" && [ "$(stops "$M")" -gt "$st_before" ]'
# (h) the signal while the takeover's stop runs (outside the lock): the takeover is still finished
dead_pid; st_before="$(stops "$M")"
plant "$R" 1 "{\"state\":\"held\",\"token\":\"stale\",\"holder\":{\"pid\":$DEAD,\"start\":\"x\",\"pgid\":\"$DEAD\"},\"host\":\"$HOST\",\"clone\":\"$C1\",\"what\":\"old\",\"since\":\"2026-01-01T00:00:00Z\",\"deadline\":9999999999,\"url\":\"http://127.0.0.1:$(( $(cat "$M/stub-base-port") + 1 ))\",\"ready_ok\":1,\"helper\":null,\"cmd\":null,\"stop_sha\":\"\",\"main\":\"$M\",\"reason\":\"\",\"watchdog\":null}"
holder; H10H=$H; touch "$WORK/p10h"
bg r10h "$M" "$C1" ENV_POOL_TEST_PAUSE="stopping:$WORK/p10h" -- reserve --holder-pid "$H10H" --what r10h
wait_for "takeover stop paused" test -s "$WORK/p10h.reached"
kill -TERM "$(cat "$WORK/p10h.reached")"; rm -f "$WORK/p10h"
wait_for "r10h exited" rc_set r10h
check "$L (h)" 'rc_is r10h 130 && slot_free 1 "$R" && [ "$(stops "$M")" -gt "$st_before" ]'

# ---- 11. SKIPPED ---------------------------------------------------------------------------------
L="no contract, pool 0 or needs_secret is SKIPPED and nothing starts"
M11a="$WORK/m11a"; mk_main "$M11a" https://github.com/acme/m11a.git 1 '{"start": "", "stop": "", "url": ""}'
M11b="$WORK/m11b"; mk_main "$M11b" https://github.com/acme/m11b.git 0
M11c="$WORK/m11c"; mk_main "$M11c" https://github.com/acme/m11c.git 1 "$(jq -c '.needs_secret = true' <<<"$CONTRACT")"
M11d="$WORK/m11d"; mk_main "$M11d" https://github.com/acme/m11d.git 1 "$(jq -c '.url = "  "' <<<"$CONTRACT")"
for x in a b c; do
  eval "mm=\$M11$x"
  res_fg "r11$x" "$mm" "$mm"
  check "$L ($x)" '[ "$RC" = 3 ] && grep -q "^SKIPPED — " "$WORK/r11$x.out"'
  check "$L ($x)" 'nothing_started "$mm" "https://github.com/acme/m11$x.git"'
done
check "$L" 'has "no environment contract in qa-env.json" "$WORK/r11a.out"'
check "$L" 'has "workflow.env_pool.slots = 0" "$WORK/r11b.out"'
check "$L" 'has "needs a secret" "$WORK/r11c.out"'
res_fg r11d "$M11d" "$M11d"
check "$L (d)" '[ "$RC" = 6 ] && has "the contract needs start, stop and url" "$WORK/r11d.err"'
check "$L (d)" 'nothing_started "$M11d" https://github.com/acme/m11d.git'

# ---- 12. refused routes and urls -----------------------------------------------------------------
L="ready_path slash, non-loopback url and redirecting ready route are refused"
M12="$WORK/m12"; O12=https://github.com/acme/m12.git; mk_main "$M12" "$O12" 1; R12="$(rootof "$O12")"
set_qa "$M12" '.env_pool.ready_path = "/"'
res_fg r12a "$M12" "$M12"
check "$L" '[ "$RC" = 6 ] && has "a route the check needs, not /" "$WORK/r12a.err"'
for rp in "1/ready.html" "//evil/x" "/a/../b" "/r?x=1"; do
  set_qa "$M12" ".env_pool.ready_path = \"$rp\""
  res_fg r12b "$M12" "$M12"
  check "$L ($rp)" '[ "$RC" = 6 ] && nothing_started "$M12" "$O12"'
done
set_qa "$M12" '.env_pool.ready_path = "/ready.html"'
echo "http://example.com:80" > "$M12/url-override"
res_fg r12c "$M12" "$M12"
check "$L (non-loopback)" '[ "$RC" = 6 ] && slot_free 1 "$R12" && [ ! -f "$M12/run/slot-1.pids" ]'
echo "http://[::1:8080" > "$M12/url-override"  # malformed authority: refused after stop, no traceback
res_fg r12m "$M12" "$M12"
check "$L (malformed)" '[ "$RC" = 6 ] && slot_free 1 "$R12" && [ ! -f "$M12/run/slot-1.pids" ] && ! has Traceback "$WORK/r12m.err"'
RP="$(free_base)"; RP=$((RP + 1))
cat > "$WORK/redirect.py" <<'EOF'
import http.server, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(302); self.send_header('Location', 'http://127.0.0.1:1/'); self.end_headers()
    def log_message(self, *a):
        pass
http.server.HTTPServer(('127.0.0.1', int(sys.argv[1])), H).serve_forever()
EOF
python3 -I -c 'import os,sys; os.setpgid(0,0); os.execvp(sys.argv[1], sys.argv[1:])' python3 -I "$WORK/redirect.py" "$RP" </dev/null >/dev/null 2>&1 &
RDR=$!; PIDS+=("$RDR")
wait_for "redirect up" code_is "http://127.0.0.1:$RP/ready.html" 302
echo "http://127.0.0.1:$RP" > "$M12/url-override"; set_qa "$M12" '.env_pool.ready_timeout_s = 2'
res_fg r12d "$M12" "$M12"
check "$L (redirect)" '[ "$RC" = 5 ] && slot_free 1 "$R12"'
# <url><ready_path>: the url's path is kept — /app + /ready.html → /app/ready.html (absent: 404).
echo "http://127.0.0.1:$(( $(cat "$M12/stub-base-port") + 1 ))/app" > "$M12/url-override"
res_fg r12e "$M12" "$M12"
check "$L (path kept)" '[ "$RC" = 5 ] && slot_free 1 "$R12"'
rm -f "$M12/url-override"; set_qa "$M12" '.env_pool.ready_timeout_s = 10'
kill -9 "$RDR"; wait "$RDR" 2>/dev/null

# ---- 13. capacity from main ----------------------------------------------------------------------
L="capacity comes from the main checkout profile"
M13="$WORK/m13"; O13=https://github.com/acme/m13.git; mk_main "$M13" "$O13" 2
C13="$WORK/c13"; mk_clone "$M13" "$C13" team; set_slots "$C13" 5
res_fg r13a "$M13" "$C13"; T13a=$TOKEN
res_fg r13b "$M13" "$C13"; T13b=$TOKEN
res_fg r13c "$M13" "$C13" --no-wait
check "$L" '[ -n "$T13a" ] && [ -n "$T13b" ] && [ "$RC" = 4 ] && has "busy" "$WORK/r13c.out"'
OTH="$WORK/other"; mk_main "$OTH" "$O13" 5 "$(jq -c '.stop = "sh stub-env.sh stop; touch other-stop"' <<<"$CONTRACT")"
holder
(cd "$OTH" && bash "$OTH/.claude/lib/env-pool/env-pool.sh" reserve --holder-pid "$H" --what other) \
  </dev/null >"$WORK/oth.out" 2>"$WORK/oth.err"
RC=$?
check "$L (second checkout)" '[ "$RC" = 3 ] && has "SKIPPED — the pool of this project is bound to $M13" "$WORK/oth.out" && [ ! -e "$OTH/run" ]'
ep rel13a "$M13" "$C13" release "$T13a"; ep rel13b "$M13" "$C13" release "$T13b"

# ---- 14. restart -------------------------------------------------------------------------------
L="sweep after a restart frees a stale reservation"
res_fg r14a "$M" "$C1"; T14a=$TOKEN
check "$L" '[ "$SLOT" = 1 ]'
stub "$M" 2 start; P14="$(pids_of "$M" 2)"
check "$L" '[ -n "$P14" ] && all_alive $P14'
dead_pid
plant "$R" 2 "{\"state\":\"held\",\"token\":\"stale\",\"holder\":{\"pid\":$DEAD,\"start\":\"x\",\"pgid\":\"$DEAD\"},\"host\":\"$HOST\",\"clone\":\"$C1\",\"what\":\"old\",\"since\":\"2026-01-01T00:00:00Z\",\"deadline\":9999999999,\"url\":\"http://127.0.0.1:$(( $(cat "$M/stub-base-port") + 2 ))\",\"ready_ok\":1,\"helper\":null,\"cmd\":null,\"stop_sha\":\"\",\"main\":\"$M\",\"reason\":\"\",\"watchdog\":null}"
ep sw14 "$M" "$M" sweep
check "$L" '[ "$RC" = 0 ] && slot_free 2 "$R" && all_dead $P14'
check "$L (a line per slot)" 'has "slot 1: kept" "$WORK/sw14.out" && has "slot 2: freed" "$WORK/sw14.out"'
res_fg r14b "$M" "$C2"
check "$L" '[ "$RC" = 0 ] && [ "$SLOT" = 2 ] && [ "$(get "$URL")" = "slot-2 c2" ]'
ep rel14a "$M" "$C1" release "$T14a"; ep rel14b "$M" "$C2" release "$TOKEN"
# With a contract, sweep prints every slot 1..N — a free slot as `slot <n>: free`, not nothing.
ep sw14c "$M" "$M" sweep
check "$L (free slots listed)" '[ "$RC" = 0 ] && [ "$(grep -c "^slot " "$WORK/sw14c.out")" = 2 ] && has "slot 1: free" "$WORK/sw14c.out" && has "slot 2: free" "$WORK/sw14c.out"'

# ---- 15. sweep --all -----------------------------------------------------------------------------
L="sweep --all on an idle pool leaves no slot process alive"
stub "$M" 2 start; P15="$(pids_of "$M" 2)"
ep sw15a "$M" "$M" sweep --all
check "$L" '[ "$RC" = 0 ] && [ -n "$P15" ] && all_dead $P15'
res_fg r15a "$M" "$C1"; T15a=$TOKEN
stub "$M" 2 start; P15="$(pids_of "$M" 2)"
ep sw15b "$M" "$M" sweep --all
check "$L (not idle)" '[ "$RC" = 0 ] && has "skipped — pool not idle" "$WORK/sw15b.out" && all_alive $P15'
stub "$M" 2 stop
ep rel15a "$M" "$C1" release "$T15a"
touch "$WORK/p15"
bg sw15c "$M" "$M" ENV_POOL_TEST_PAUSE="stop-all:$WORK/p15" -- sweep --all
wait_for "sweep --all paused" test -s "$WORK/p15.reached"
holder; H15c=$H
bg r15c "$M" "$C2" -- reserve --holder-pid "$H15c" --what r15c
wait_for "r15c queued behind the sweep" waiting "$M" "$C2" r15c
check "$L (race)" '! reserved r15c'
rm -f "$WORK/p15"
wait_for "sweep --all done" rc_set sw15c
wait_for "r15c reserved" reserved r15c
parse r15c
check "$L (race)" 'rc_is sw15c 0 && [ "$(get "$URL")" = "slot-$SLOT c2" ]'
ep rel15c "$M" "$C2" release "$TOKEN"

# ---- 16. key -------------------------------------------------------------------------------------
L="pool key is shared by ssh and https origins and differs per repo"
k1="$(keyof git@github.com:acme/app.git)"
check "$L" '[ -n "$k1" ] && [ "$k1" = "$(keyof https://github.com/acme/app)" ] && [ "$k1" = "$(keyof ssh://git@github.com/acme/app.git)" ] && [ "$k1" = "$(keyof https://user:pw@github.com/acme/app.git)" ]'
check "$L" '[ "$(keyof https://github.com/acme/a-b)" != "$(keyof https://github.com/acme-a/b)" ]'
ka="$(keyof https://dev.azure.com/org/proj/_git/app)"
for o in https://org@dev.azure.com/org/proj/_git/app git@ssh.dev.azure.com:v3/org/proj/app \
         ssh://git@ssh.dev.azure.com/v3/org/proj/app \
         https://org.visualstudio.com/proj/_git/app https://org.visualstudio.com/DefaultCollection/proj/_git/app; do
  check "$L ($o)" '[ "$(keyof "$o")" = "$ka" ]'
done
check "$L" '[ "$ka" != "$(keyof https://dev.azure.com/org/proj/_git/other)" ]'

# ---- 17. sweep without a contract ----------------------------------------------------------------
L="sweep without a contract exits 0 and starts nothing"
ep sw17a "$M11a" "$M11a" sweep; r1=$RC
ep sw17b "$M11a" "$M11a" sweep --all
check "$L" '[ "$r1" = 0 ] && [ "$RC" = 0 ] && nothing_started "$M11a" https://github.com/acme/m11a.git'
ep sw17c "$M11b" "$M11b" sweep --all
check "$L" '[ "$RC" = 0 ] && nothing_started "$M11b" https://github.com/acme/m11b.git'

# ---- 18. admission reclaim -----------------------------------------------------------------------
L="a dead holder's slot is reclaimed at admission"
M18="$WORK/m18"; mk_main "$M18" https://github.com/acme/m18.git 1
res_fg r18a "$M18" "$C1"
check "$L" '[ "$RC" = 0 ]'
kill -9 "$H_r18a"; wait "$H_r18a" 2>/dev/null
st="$(stops "$M18")"
res_fg r18b "$M18" "$C2" --wait 20; T18b=$TOKEN
check "$L" '[ "$RC" = 0 ] && [ "$SLOT" = 1 ] && [ "$(stops "$M18")" -gt "$st" ] && [ "$(get "$URL")" = "slot-1 c2" ]'
holder; H18c=$H
bg r18c "$M18" "$C3" -- reserve --holder-pid "$H18c" --what r18c
wait_for "r18c queued" waiting "$M18" "$C3" r18c
s_before="$(starts "$M18")"
kill -9 "$H18c"; wait "$H18c" 2>/dev/null
wait_for "r18c gave up" rc_set r18c
check "$L (queued holder dies)" 'rc_is r18c 4 && has "holder gone" "$WORK/r18c.err" && [ "$(starts "$M18")" = "$s_before" ]'
ep rel18b "$M18" "$C2" release "$T18b"

# ---- 19. foreign host ----------------------------------------------------------------------------
L="foreign-host records are never taken over"
M19="$WORK/m19"; O19=https://github.com/acme/m19.git; mk_main "$M19" "$O19" 3; R19="$(rootof "$O19")"
dead_pid
for n in 1 2 3; do stub "$M19" "$n" start; done
P19="$(pids_of "$M19" 1) $(pids_of "$M19" 2) $(pids_of "$M19" 3)"
frec() { echo "{\"state\":\"$1\",\"token\":\"f$2\",\"holder\":{\"pid\":$DEAD,\"start\":\"x\",\"pgid\":\"$DEAD\"},\"host\":\"other-host\",\"clone\":\"/elsewhere/c\",\"what\":\"far\",\"since\":\"2026-01-01T00:00:00Z\",\"deadline\":$3,\"url\":\"\",\"ready_ok\":0,\"helper\":{\"pid\":$DEAD,\"start\":\"x\"},\"cmd\":null,\"stop_sha\":\"\",\"main\":\"$M19\",\"reason\":\"\",\"watchdog\":null}"; }
plant "$R19" 1 "$(frec held 1 9999999999)"; plant "$R19" 2 "$(frec held 2 1)"; plant "$R19" 3 "$(frec starting 3 9999999999)"
ep sw19a "$M19" "$M19" sweep; r1=$RC
ep sw19b "$M19" "$M19" sweep --all
check "$L" '[ "$r1" = 0 ] && [ "$RC" = 0 ] && [ "$(grep -c "foreign host — left alone" "$WORK/sw19a.out")" = 3 ]'
check "$L" 'all_alive $P19 && [ "$(stops "$M19")" = 0 ]'
check "$L" '[ "$(status_of "$M19" | head -1)" = "environments: 3/3" ]'
for n in 1 2 3; do stub "$M19" "$n" stop; rm -f "$R19/slots/$n/state.json"; done

# ---- 20. contract change -------------------------------------------------------------------------
L="a live reservation survives a contract change"
M20="$WORK/m20"; O20=https://github.com/acme/m20.git; mk_main "$M20" "$O20" 1; R20="$(rootof "$O20")"
C20="$WORK/c20"; mk_clone "$M20" "$C20" team
res_fg r20a "$M20" "$C20"; T20a=$TOKEN
set_slots "$M20" 0; set_qa "$M20" '.env_pool.url = ""'
check "$L" 'status_of "$M20" | grep -q "^slot 1: held by c20 r20a since "'
ep h20 "$M20" "$C20" held "$T20a"; check "$L" '[ "$RC" = 0 ]'
ep rel20a "$M20" "$C20" release "$T20a"
check "$L" '[ "$RC" = 0 ] && slot_free 1 "$R20" && [ "$(stops "$M20")" = 1 ]'
set_slots "$M20" 1; set_qa "$M20" '.env_pool.url = "sh stub-env.sh url"'
# Fields planted in the record are never executed: main's stop runs, in main.
res_fg r20b "$M20" "$C20"; T20b=$TOKEN
f="$R20/slots/1/state.json"
jq --arg w "$WORK" '. + {cwd: "/tmp", stop: ("touch " + $w + "/pwned"), command: ("touch " + $w + "/pwned")}' "$f" > "$f.t" && mv "$f.t" "$f"
ep rel20b "$M20" "$C20" release "$T20b"
check "$L (planted)" '[ "$RC" = 0 ] && [ ! -e "$WORK/pwned" ] && last_stop "$M20" | grep -qF "cwd=$M20 "'
# A clone's own kit never runs the engine: its env-pool.sh re-execs main's copy.
printf 'open(%s, "w").close()\nprint("reserved slot=9 url=http://fake token=fake waited=0")\n' "'$WORK/fake-ran'" \
  > "$C20/.claude/lib/env-pool/env_pool.py"
holder
(cd "$C20" && HARNESS_MAIN="$M20" bash "$C20/.claude/lib/env-pool/env-pool.sh" reserve --holder-pid "$H" --what own) \
  </dev/null >"$WORK/r20c.out" 2>"$WORK/r20c.err"
RC=$?; parse r20c
check "$L (clone kit)" '[ "$RC" = 0 ] && [ ! -e "$WORK/fake-ran" ] && [ "$SLOT" = 1 ] && [ "$(get "$URL")" = "slot-1 c20" ]'
ep rel20c "$M20" "$C20" release "$TOKEN"
# A waiter queued before the pool is switched off drops out without starting.
res_fg r20d "$M20" "$C20"; T20d=$TOKEN
holder; H20e=$H
bg r20e "$M20" "$C20" -- reserve --holder-pid "$H20e" --what r20e
wait_for "r20e queued" waiting "$M20" "$C20" r20e
s_before="$(starts "$M20")"
set_slots "$M20" 0
ep rel20d "$M20" "$C20" release "$T20d"
wait_for "r20e dropped out" rc_set r20e
check "$L (waiter)" 'rc_is r20e 3 && has "SKIPPED" "$WORK/r20e.out" && [ "$(starts "$M20")" = "$s_before" ]'
set_slots "$M20" 1
# TERM to the engine while start hangs: the start group is gone before stop runs.
touch "$M20/hang-start-1"; holder; H20f=$H
bg r20f "$M20" "$C20" -- reserve --holder-pid "$H20f" --what r20f
wait_for "r20f hang running" test -s "$M20/run/slot-1.hang"
kill -TERM "$(helper_of 1 "$R20")"
wait_for "r20f ended" rc_set r20f
wait_for "slot freed after TERM" slot_free 1 "$R20"
check "$L (TERM)" 'last_stop "$M20" | grep -q "hang_alive=0"'
rm -f "$M20/hang-start-1"
# A start whose shell exits while a non-detached child lingers: the child is gone at once.
touch "$M20/linger-start-1"
res_fg r20g "$M20" "$C20"
check "$L (linger)" '[ "$RC" = 0 ] && [ -s "$M20/run/slot-1.linger" ] && dead "$(cat "$M20/run/slot-1.linger")"'
ep rel20g "$M20" "$C20" release "$TOKEN"
rm -f "$M20/linger-start-1" "$M20/run/slot-1.linger"
# The bound main gone with a slot held: a second checkout is refused, no stop runs.
M20b="$WORK/m20b"; O20b=https://github.com/acme/m20b.git; mk_main "$M20b" "$O20b" 1
OTH20="$WORK/other20"; mk_main "$OTH20" "$O20b" 1
res_fg r20h "$M20b" "$M20b"; T20h=$TOKEN
check "$L (bound gone)" '[ "$RC" = 0 ]'
mv "$M20b" "$M20b.gone"
holder
(cd "$OTH20" && bash "$OTH20/.claude/lib/env-pool/env-pool.sh" reserve --holder-pid "$H" --what other20) \
  </dev/null >"$WORK/r20i.out" 2>"$WORK/r20i.err"
RC=$?
check "$L (bound gone)" '[ "$RC" = 3 ] && has "outstanding" "$WORK/r20i.out" && [ ! -e "$OTH20/run" ]'
mv "$M20b.gone" "$M20b"
ep rel20h "$M20b" "$M20b" release "$T20h"
check "$L (bound gone)" '[ "$RC" = 0 ]'

# ---- 21. key without an origin -------------------------------------------------------------------
L="pool key without an origin is the same from any caller directory"
M21="$WORK/m21"; mk_main "$M21" - 2; mkdir -p "$M21/sub/deeper"
n0="$(ls "$ENV_POOL_DIR" | wc -l)"
res_fg r21a "$M21" "$M21"; T21a=$TOKEN; S21a=$SLOT
res_fg r21b "$M21" "$M21/sub/deeper"; T21b=$TOKEN
check "$L" '[ -n "$T21a" ] && [ -n "$T21b" ] && [ "$S21a" != "$SLOT" ]'
check "$L" '[ "$(ls "$ENV_POOL_DIR" | wc -l)" -eq $((n0 + 1)) ]'
res_fg r21c "$M21" "$WORK" --no-wait
check "$L" '[ "$RC" = 4 ]'
ep rel21a "$M21" "$M21" release "$T21a"; ep rel21b "$M21" "$M21" release "$T21b"

# ---- 22. exit codes through the entry point ------------------------------------------------------
L="exit codes pass through env-pool.sh"
M22="$WORK/m22"; mk_main "$M22" https://github.com/acme/m22.git 1
res_fg r22a "$M22" "$M22"; T22=$TOKEN
res_fg r22b "$M22" "$M22" --no-wait; check "$L (busy)" '[ "$RC" = 4 ]'
ep h22 "$M22" "$M22" held nosuchtoken; check "$L (held)" '[ "$RC" = 1 ]'
ep rel22 "$M22" "$M22" release "$T22"
set_qa "$M22" '.env_pool.ready_path = "/"'
res_fg r22c "$M22" "$M22"; check "$L (refused)" '[ "$RC" = 6 ]'
ep u22 "$M22" "$M22" no-such-verb; check "$L (usage)" '[ "$RC" = 2 ]'
ep u22r "$M22" "$M22" release; check "$L (release without a token is usage)" '[ "$RC" = 2 ]'
ep u22h "$M22" "$M22" held; check "$L (held without a token is usage)" '[ "$RC" = 2 ]'

# ---- 23. listener left by stop ---------------------------------------------------------------------
L="a stop that leaves a listener accepting keeps the slot blocked"
res_fg r23 "$M" "$C1"; T23=$TOKEN; S23=$SLOT
check "$L" '[ "$RC" = 0 ] && [ -n "$S23" ]'
touch "$M/wedge-stop-$S23"
ep rel23 "$M" "$C1" release "$T23"
[ ! -s "$M/run/slot-$S23.wedge" ] || PIDS+=("$(cat "$M/run/slot-$S23.wedge")")
check "$L" '[ -s "$M/run/slot-$S23.wedge" ] && [ "$RC" = 5 ] && state_is "$S23" blocked "$R"'
kill -9 "$(cat "$M/run/slot-$S23.wedge")" 2>/dev/null; rm -f "$M/wedge-stop-$S23"
ep sw23 "$M" "$M" sweep
check "$L" '[ "$RC" = 0 ] && slot_free "$S23" "$R"'

# ---- 24. cancel during the readiness probe --------------------------------------------------------
L="a cancel during the readiness probe stops the slot and exits 130"
M24="$WORK/m24"; mk_main "$M24" https://github.com/acme/m24.git 1
set_qa "$M24" '.env_pool.ready_timeout_s = 20'
WP=$(( $(cat "$M24/stub-base-port") + 5 ))
# The ready URL: a listener that accepts and never answers, so the probe waits inside the request.
python3 -I -c 'import socket,sys
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", int(sys.argv[1]))); s.listen(8); keep = []
while True:
    keep.append(s.accept()[0]); open(sys.argv[2], "a").write("accepted\n")' "$WP" "$WORK/acc24" </dev/null >/dev/null 2>&1 &
PIDS+=("$!")
echo "http://127.0.0.1:$WP" > "$M24/url-override"
holder; H24=$H
bg r24 "$M24" "$M24" -- reserve --holder-pid "$H24" --what r24
wait_for "probe connected" test -s "$WORK/acc24"
E24="$(ps -axo pid=,command= | awk '/env_pool\.py reserve/ && /--what r24/ {print $1; exit}')"
check "$L (engine found)" '[ -n "$E24" ]'
kill -TERM "$E24"
wait_for "r24 exited" rc_set r24
check "$L" 'rc_is r24 130 && slot_free 1 "$(rootof https://github.com/acme/m24.git)" && [ "$(stops "$M24")" -ge 1 ]'

# ---- 25. proof record as a by-product (#385) -------------------------------------------------------
# pj <proof.json> <python expression over `d`> — exit 0 iff the expression is true
pj() { python3 -I -c 'import json,re,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if eval(sys.argv[2]) else 1)' "$1" "$2" 2>/dev/null; }
L="by-product: held reservation writes last_ok with its label"
O25=https://github.com/acme/m25.git; M25="$WORK/m25"; mk_main "$M25" "$O25" 1
P25="$(rootof "$O25")/proof.json"; SHA25="$(git -C "$M25" rev-parse HEAD)"
holder
ep r25 "$M25" "$M25" reserve --wait 30 --holder-pid "$H" --what alfa-qa
parse r25
check "$L" '[ "$RC" = 0 ] && [ -f "$P25" ]'
check "$L" 'pj "$P25" "d[\"schema\"] == 1 and d[\"last_ok\"][\"via\"] == \"alfa-qa\" and d[\"last_ok\"][\"path\"] == \"/ready.html\""'
check "$L" 'pj "$P25" "d[\"last_ok\"][\"sha\"] == \"$SHA25\" and re.fullmatch(\"[0-9a-f]{64}\", d[\"last_ok\"][\"contract\"]) is not None"'
check "$L" 'pj "$P25" "d[\"last_ok\"][\"mode\"].startswith(\"pool slot — start: \") and bool(d[\"last_ok\"][\"host\"]) and \"last_failed\" not in d"'
ep rel25 "$M25" "$M25" release "$TOKEN"
check "$L" '[ "$RC" = 0 ]'

L="by-product: failing start writes last_failed step start, exit and output unchanged"
O26=https://github.com/acme/m26.git; M26="$WORK/m26"; mk_main "$M26" "$O26" 1
P26="$(rootof "$O26")/proof.json"
touch "$M26/fail-start-1"
holder
ep r26 "$M26" "$M26" reserve --wait 30 --holder-pid "$H" --what alfa-qa
check "$L" '[ "$RC" = 5 ] && has "environment did not start" "$WORK/r26.err" && [ ! -s "$WORK/r26.out" ]'
check "$L" 'pj "$P26" "d[\"last_failed\"][\"step\"] == \"start\" and bool(d[\"last_failed\"][\"reason\"]) and d[\"last_failed\"][\"via\"] == \"alfa-qa\" and \"last_ok\" not in d"'
check "$L" 'slot_free 1 "$(rootof "$O26")" && [ "$(status_of "$M26" | head -1)" = "environments: 0/1" ]'

L="by-product: a contract unreadable after the start keeps the reservation and writes no proof"
O27=https://github.com/acme/m27.git; M27="$WORK/m27"
mk_main "$M27" "$O27" 1 "$(printf '%s' "$CONTRACT" | jq -c '.start = "sh stub-env.sh start && printf x >> .claude/qa-env.json"')"
holder
ep r27 "$M27" "$M27" reserve --wait 30 --holder-pid "$H" --what alfa-qa
parse r27
check "$L" '[ "$RC" = 0 ] && reserved r27 && [ ! -e "$(rootof "$O27")/proof.json" ] && grep -q "proof-unwritten slot=0 key=$(keyof "$O27") " "$ENV_POOL_LOG"'
git -C "$M27" checkout -q -- .claude/qa-env.json
ep rel27 "$M27" "$M27" release "$TOKEN"
check "$L" '[ "$RC" = 0 ] && slot_free 1 "$(rootof "$O27")"'

# ---- 28. reserve --clone (the runtime walk's base worktree) ---------------------------------------
L="reserve --clone serves the given checkout"
M28="$WORK/m28"; mk_main "$M28" https://github.com/acme/m28.git 1
C28="$WORK/c28"; mk_clone "$M28" "$C28"
res_fg r28 "$M28" "$M28" --no-wait --clone "$C28"; T28=$TOKEN
check "$L" '[ "$RC" = 0 ] && [ -n "$T28" ]'
check "$L" 'grep "^start " "$M28/run/stub.log" | tail -1 | grep -qF "clone=$C28 "'
ep rel28 "$M28" "$M28" release "$T28"
check "$L (release)" '[ "$RC" = 0 ]'

echo "env-pool-test: OK ($CHECKS checks)"
exit 0
