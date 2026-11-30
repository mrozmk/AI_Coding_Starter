#!/usr/bin/env bash
# team-suite: serial
# Offline test of .claude/lib/checks-verification.sh — state, prove, fill, traps — through the
# launcher, over fixture repos under one mktemp -d. The runtime proof runs on a stub app (a python
# http.server per pool slot, the env-pool-test shape); curl and codex are PATH stubs that log calls.
set -u
SRC="$(cd "$(dirname "$0")/../../.." && pwd)"
CV="$SRC/.claude/lib/checks-verification.sh"
[ -f "$CV" ] || { echo "checks-verification-test: FAIL — $CV missing"; exit 1; }
T=$(mktemp -d) || { echo "checks-verification-test: FAIL — mktemp"; exit 1; }
T="$(cd "$T" && pwd -P)"
cleanup() {
  local f p
  for f in "$T"/*/run/slot-*.pids; do
    [ -f "$f" ] || continue
    while read -r p _; do [ -z "$p" ] || kill -9 "$p" 2>/dev/null; done < "$f"
  done
  for f in "$T"/pools/*/slots/*/state.json; do
    [ -f "$f" ] || continue
    p="$(jq -r '.watchdog.pid // empty' "$f" 2>/dev/null)"; [ -z "$p" ] || kill -9 "$p" 2>/dev/null
  done
  rm -rf "$T"
}
trap cleanup EXIT
export HOME="$T/home" TMPDIR="$T/tmp" ENV_POOL_DIR="$T/pools" ENV_POOL_LOG="$T/pool.log" ENV_POOL_POLL=0.1
mkdir -p "$HOME" "$TMPDIR"
unset HARNESS_MAIN CLAUDE_PROJECT_DIR HARNESS_REGISTRY ENV_POOL_TEST_PAUSE ENV_POOL_TEST_HOLD_SECS
N=0; fail=0
ok() {  # <label> <exit status of the check>
  N=$((N + 1))
  if [ "$2" = 0 ]; then echo "PASS $1"; else fail=1; echo "FAIL $1"; fi
}

# PATH stubs: curl and codex log every call; a PATH without codex holds only what the engine needs.
STUBS="$T/stubs"; mkdir -p "$STUBS"
for c in curl codex; do printf '#!/bin/sh\necho "%s $*" >> "%s/calls"\n' "$c" "$T" > "$STUBS/$c"; chmod +x "$STUBS/$c"; done
NOCODEX="$T/nocodex"; mkdir -p "$NOCODEX"
for c in bash sh dirname git jq env cat; do p="$(command -v "$c")" && ln -s "$p" "$NOCODEX/$c"; done
ln -s "$(python3 -c 'import sys; print(sys.executable)')" "$NOCODEX/python3"
SPATH="$STUBS:$PATH"

cat > "$T/stub-env.sh" <<'EOF'
#!/bin/sh
# Stub project environment: stub-env.sh <start|stop|url>; cwd = the main checkout.
set -u
N="$ENV_POOL_SLOT"; PORT=$(( $(cat stub-base-port) + N )); D="data/slot-$N"; P="run/slot-$N.pids"
mkdir -p run
case "$1" in
  url) echo "http://127.0.0.1:$PORT" ;;
  start)
    [ ! -f "fail-start-$N" ] || { echo "start failed by flag" >&2; exit 1; }
    rm -rf "$D"; mkdir -p "$D"; echo ok > "$D/ready.html"; echo "healthy app" > "$D/health.html"
    nohup python3 -c 'import os,sys; os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])' \
      python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$D" >/dev/null 2>&1 &
    echo "$!" > "$P"
    i=0
    until python3 -c 'import urllib.request,sys; urllib.request.urlopen(sys.argv[1], timeout=1)' "http://127.0.0.1:$PORT/ready.html" 2>/dev/null; do
      i=$((i + 1)); [ "$i" -lt 50 ] || { echo "own server not up" >&2; exit 1; }; sleep 0.1
    done ;;
  stop)
    if [ -f "$P" ]; then
      while read -r pid; do [ -z "$pid" ] || kill -TERM "$pid" 2>/dev/null; done < "$P"
      i=0
      while read -r pid; do
        while [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
        [ -z "$pid" ] || kill -KILL "$pid" 2>/dev/null
      done < "$P"
      rm -f "$P"
    fi ;;
esac
exit 0
EOF

free_base() {
  python3 -I -c '
import random, socket
for _ in range(200):
    b = random.randrange(20000, 40000, 10)
    try:
        for p in range(b + 1, b + 3):
            s = socket.socket(); s.bind(("127.0.0.1", p)); s.close()
    except OSError:
        continue
    print(b); break'
}

RUNTIME_PARA='**Runtime smoke — conditional.** A change under `src/` with an app reachable → the check in runtime-smoke.md.'
STUB_CONTRACT='{"start": "sh stub-env.sh start", "stop": "sh stub-env.sh stop", "url": "sh stub-env.sh url",
  "ready_path": "/ready.html", "ready_timeout_s": 10, "stop_timeout_s": 10}'

# mkfix <dir> <origin> [runtime|plain] — a git repo holding the script, a CLAUDE.md, a profile
mkfix() {
  local d="$1"
  mkdir -p "$d/.claude/lib" || return 1
  git -C "$d" -c init.defaultBranch=main init -q
  git -C "$d" remote add origin "$2"
  cp "$SRC/.claude/lib/checks-verification.sh" "$SRC/.claude/lib/checks_verification.py" "$d/.claude/lib/"
  cp -R "$SRC/.claude/lib/env-pool" "$SRC/.claude/lib/lockq" "$d/.claude/lib/"
  rm -rf "$d/.claude/lib/env-pool/__pycache__" "$d/.claude/lib/lockq/__pycache__"
  printf '# Fixture\n\n## Validation\n\n```bash\nmake test\n```\n\n' > "$d/CLAUDE.md"
  [ "${3:-runtime}" = plain ] || printf '%s\n' "$RUNTIME_PARA" >> "$d/CLAUDE.md"
  printf '\n## Next\n' >> "$d/CLAUDE.md"
  printf '{"schema":1}\n' > "$d/.claude/project-profile.json"
  printf '# comments only: the plain starter behaviour\n' > "$d/.claude/codex-profile"
  cp "$T/stub-env.sh" "$d/stub-env.sh"
  free_base > "$d/stub-base-port"
  printf 'run/\ndata/\n' > "$d/.gitignore"
  git -C "$d" add -A && git -C "$d" -c user.name=t -c user.email=t@t commit -qm init
}
qa() { printf '%s\n' "$2" > "$1/.claude/qa-env.json"; }
OUT=""; RC=0
cv() {  # <dir> <args…> — the fixture's launcher from <dir>, stub PATH; stdout → OUT
  local d="$1"; shift
  OUT=$(cd "$d" && PATH="$SPATH" bash .claude/lib/checks-verification.sh "$@" 2>"$T/err"); RC=$?
}
has() { printf '%s\n' "$OUT" | grep -qF -- "$1"; }
pool_entries() { ls -A "$ENV_POOL_DIR" 2>/dev/null | grep -c . || true; }
sha7() { git -C "$1" rev-parse HEAD | cut -c1-7; }
TODAY="$(date -u +%F)"

# ---- 1–4. state: static, not configured ----------------------------------------------------------
F1="$T/f1"; mkfix "$F1" https://github.com/acme/f1.git
cp "$SRC/.claude/qa-env.json" "$F1/.claude/qa-env.json"
cv "$F1" state --format line
ok "state: default qa-env reads not configured" "$([ "$RC" = 0 ] && has 'runtime environment: not configured'; echo $?)"
F2="$T/f2"; mkfix "$F2" https://github.com/acme/f2.git
cv "$F2" state --format line
ok "state: missing qa-env reads not configured" "$([ "$RC" = 0 ] && has 'runtime environment: not configured'; echo $?)"
ok "state: starts nothing and touches no network" \
  "$(! grep -q '^curl' "$T/calls" 2>/dev/null && [ ! -e "$F1/run" ] && [ ! -e "$F2/run" ] && [ "$(pool_entries)" = 0 ]; echo $?)"
F4="$T/f4"; mkfix "$F4" https://github.com/acme/f4.git plain
cv "$F4" state --format line
ok "state: no runtime smoke paragraph and no contract prints nothing for the runtime environment" \
  "$([ "$RC" = 0 ] && ! has 'runtime environment'; echo $?)"

# ---- 5, 8, 7. prove on the stub app, the record, stale ------------------------------------------
F5="$T/f5"; mkfix "$F5" https://github.com/acme/f5.git
qa "$F5" "{\"env_pool\": $(printf '%s' "$STUB_CONTRACT" | jq -c '. + {proof_path: "/health.html", proof_expect: "healthy"}')}"
git -C "$F5" add -A && git -C "$F5" -c user.name=t -c user.email=t@t commit -qm contract
cv "$F5" prove runtime-env --wait 30
ok "prove: stub app ends proven" "$([ "$RC" = 0 ] \
  && has "proven $TODAY @$(sha7 "$F5") — /health.html (pool slot — start: sh stub-env.sh start)"; echo $?)"
cv "$F5" state --format line; L5="$OUT"
cv "$F5" state --all --format line
ok "prove: stub app ends proven (state)" "$(! printf '%s' "$L5" | grep -q 'runtime environment' \
  && has "runtime environment: proven $TODAY @$(sha7 "$F5")"; echo $?)"
PJ="$(ls -d "$ENV_POOL_DIR"/github-com-acme-f5-*)/proof.json"
ok "record: per machine, names path, mode and host" "$([ -f "$PJ" ] && [ ! -e "$F5/.agents/checks-verification.json" ] \
  && jq -e --arg h "$(python3 -c 'import socket; print(socket.gethostname())')" \
    '.last_ok.path == "/health.html" and (.last_ok.mode | startswith("pool slot — start: sh stub-env.sh start"))
     and .last_ok.host == $h and .last_ok.via == "checks-verification"' "$PJ" >/dev/null; echo $?)"
ok "prove: stub app ends proven (nothing left running)" \
  "$((cd "$F5" && HARNESS_MAIN="$F5" bash .claude/lib/env-pool/env-pool.sh status --json) | jq -e '.busy == 0' >/dev/null; echo $?)"
echo '# changed' >> "$F5/stub-env.sh"
cv "$F5" state --format line
ok "state: contract file change turns stale" "$(has 'runtime environment: stale'; echo $?)"
F7="$T/f7"; mkfix "$F7" https://github.com/acme/f7.git
printf 'services: {}\n' > "$F7/compose.yml"
qa "$F7" "{\"env_pool\": $(printf '%s' "$STUB_CONTRACT" | jq -c '. + {contract_files: ["compose.yml"]}')}"
git -C "$F7" add -A && git -C "$F7" -c user.name=t -c user.email=t@t commit -qm contract
cv "$F7" prove runtime-env --wait 30; P7=$RC
cv "$F7" state --format line; L7="$OUT"
echo '# changed' >> "$F7/compose.yml"
cv "$F7" state --format line
ok "state: contract file change turns stale (contract_files)" "$([ "$P7" = 0 ] \
  && ! printf '%s' "$L7" | grep -q 'runtime environment' && has 'runtime environment: stale'; echo $?)"

# ---- 6. prove: broken start ----------------------------------------------------------------------
F6="$T/f6"; mkfix "$F6" https://github.com/acme/f6.git
qa "$F6" "{\"env_pool\": $STUB_CONTRACT}"
touch "$F6/fail-start-1"
git -C "$F6" add -A && git -C "$F6" -c user.name=t -c user.email=t@t commit -qm contract
cv "$F6" prove runtime-env --wait 30; P6=$RC; O6="$OUT"
cv "$F6" state --format line
ok "prove: broken start gives blocked: start and leaves nothing running" "$([ "$P6" = 1 ] \
  && printf '%s' "$O6" | grep -q '^blocked: start — ' && [ ! -s "$F6/run/slot-1.pids" ] \
  && has "runtime environment: blocked: start $TODAY @$(sha7 "$F6")" \
  && (cd "$F6" && HARNESS_MAIN="$F6" bash .claude/lib/env-pool/env-pool.sh status --json) | jq -e '.busy == 0' >/dev/null; echo $?)"

# ---- 9–11. fill ----------------------------------------------------------------------------------
F9="$T/f9"; mkfix "$F9" https://github.com/acme/f9.git
cp "$SRC/.claude/qa-env.json" "$F9/.claude/qa-env.json"
cv "$F9" fill --set start=A --set url=B; R1=$RC
cv "$F9" fill --set start=C
ok "fill: writes only empty keys" "$([ "$R1" = 0 ] && [ "$RC" = 0 ] && has 'kept start (already set)' \
  && jq -e '.env_pool.start == "A" and .env_pool.url == "B" and .env_pool.stop == ""' "$F9/.claude/qa-env.json" >/dev/null; echo $?)"
cp "$F9/.claude/qa-env.json" "$T/f9.before"
cv "$F9" fill --set start=A --set url=B
ok "fill: rerun leaves qa-env.json byte-identical" "$([ "$RC" = 0 ] && cmp -s "$T/f9.before" "$F9/.claude/qa-env.json"; echo $?)"
F11="$T/f11"; mkfix "$F11" https://github.com/acme/f11.git
cv "$F11" fill --set start=A --set 'contract_files=["compose.yml"]'
ok "fill: missing qa-env.json created with env_pool only" "$([ "$RC" = 0 ] \
  && jq -e 'keys == ["env_pool"] and .env_pool.contract_files == ["compose.yml"]' "$F11/.claude/qa-env.json" >/dev/null; echo $?)"

# ---- 12. refuse in a team role session -----------------------------------------------------------
F12="$T/f12"; mkfix "$F12" https://github.com/acme/f12.git
cp "$SRC/.claude/qa-env.json" "$F12/.claude/qa-env.json"; cp "$F12/.claude/qa-env.json" "$T/f12.before"
mkdir -p "$F12/.agents/team"; echo '{"role":"coder"}' > "$F12/.agents/team/session.json"
n0="$(pool_entries)"
cv "$F12" prove runtime-env --wait 5; R12=$RC
cv "$F12" fill --set start=A
ok "refuse: prove and fill in a team role session" "$([ "$R12" = 4 ] && [ "$RC" = 4 ] \
  && cmp -s "$T/f12.before" "$F12/.claude/qa-env.json" && [ "$(pool_entries)" = "$n0" ]; echo $?)"

# ---- 13–14. traps --------------------------------------------------------------------------------
F13="$T/f13"; mkfix "$F13" https://github.com/acme/f13.git
{ printf '# Fixture\n\n## Validation\n\n```bash\nmake test\n```\n\n%s\n\n' "$RUNTIME_PARA"
  printf '%s\n' '**Verification traps** — read by the runtime smoke before a live check.'
  printf '%s\n' '- {placeholder trap — ignored (skip on `dev`)}'
  printf '%s\n' '- CSS is valid only on the build — run the smoke on a build (skip on `dev`)'
  printf '%s\n' '- One shared external test account — never run two QA sessions at once'
  printf '\n## Next\n'; } > "$F13/CLAUDE.md"
qa "$F13" '{"local_serve_command": "npm run dev"}'
cv "$F13" traps --env local
ok "traps: dev server skip quotes the trap" "$([ "$RC" = 0 ] \
  && has 'SKIPPED — trap: CSS is valid only on the build — run the smoke on a build' \
  && has 'trap: One shared external test account — never run two QA sessions at once' && ! has placeholder; echo $?)"
qa "$F13" '{"local_serve_command": "npm run preview"}'
cv "$F13" traps --env local; O14a="$OUT"
qa "$F13" '{"local_serve_command": "npm run devtools"}'
cv "$F13" traps --env local
ok "traps: build server prints no SKIPPED" "$(printf '%s' "$O14a" | grep -qF 'trap: CSS is valid only on the build' \
  && ! printf '%s' "$O14a" | grep -q SKIPPED && ! has SKIPPED; echo $?)"

# ---- 15–16. cross-model, validation gates --------------------------------------------------------
OUT=$(cd "$F4" && PATH="$NOCODEX" bash .claude/lib/checks-verification.sh state --format line 2>/dev/null); A15="$OUT"
cv "$F4" state --format line
ok "state: cross-model reviewer not configured without codex" \
  "$(printf '%s' "$A15" | grep -qxF 'cross-model reviewer: not configured — codex not on PATH' && ! has 'cross-model'; echo $?)"
F16="$T/f16"; mkfix "$F16" https://github.com/acme/f16.git plain
printf '# Fixture\n\n## Validation\n\n```bash\n{validation-commands}\n```\n' > "$F16/CLAUDE.md"
cv "$F16" state --format line
ok "state: validation gates placeholder reads not configured" "$(has 'validation gates: not configured — ' \
  && { cv "$F4" state --format line; ! has 'validation gates'; }; echo $?)"
printf '# Fixture\n\n## Validation\n\n```bash\nmake test ARGS=${PKG}\n```\n' > "$F16/CLAUDE.md"
cv "$F16" state --format line
ok "state: a shell variable in the Validation block is no placeholder" "$(! has 'validation gates'; echo $?)"

# ---- 17. texts -----------------------------------------------------------------------------------
ok "text: runtime smoke step 0 and the command's guards" \
  "$(grep -qF 'checks-verification.sh traps' "$SRC/.agents/reference/runtime-smoke.md" \
  && grep -qF '.agents/team/session.json' "$SRC/.claude/commands/maintain/checks-verification.md" \
  && grep -qF 'fill --set' "$SRC/.claude/commands/maintain/checks-verification.md"; echo $?)"
ok "no bytecode left under .claude/lib" "$([ ! -e "$F5/.claude/lib/__pycache__" ] && [ ! -e "$F5/.claude/lib/env-pool/__pycache__" ]; echo $?)"

echo "checks-verification-test: $N checks"
[ "$fail" = 0 ] || { echo "checks-verification-test: FAIL"; exit 1; }
echo "checks-verification-test: OK"
exit 0
