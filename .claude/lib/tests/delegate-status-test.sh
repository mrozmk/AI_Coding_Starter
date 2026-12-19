#!/usr/bin/env bash
# Offline test of #616: the read-only delegation status call (team-delegate-status.sh) — every
# reason code against a fixture main checkout whose registered Supervisor transcript the test
# appends typed messages to, the no-write proof and the agreement with team-delegate.sh show —
# and the status-line segment (statusline.cjs: render from a per-session cache, the detached
# --refresh child, its lock and timeout). No screen, no session, no network.
# Usage: bash delegate-status-test.sh [--section status|statusline]…   (default: both)
# Exit 1 on any FAIL, on a fixture setup error, or when the selected sections ran no PASS.
set -u
SRC="$(cd "$(dirname "$0")/../../.." && pwd)"
. "$SRC/.claude/lib/portable-lib.sh" || { echo "delegate-status-test: FAIL — portable-lib.sh"; exit 1; }
SECTIONS=""
while [ $# -gt 0 ]; do
  case "$1" in
    --section) [ $# -ge 2 ] || { echo "usage: $0 [--section status|statusline]…" >&2; exit 2; }; SECTIONS="$SECTIONS $2"; shift 2 ;;
    *) echo "usage: $0 [--section status|statusline]…" >&2; exit 2 ;;
  esac
done
want() { [ -n "$SECTIONS" ] || return 0; case " $SECTIONS " in *" $1 "*) return 0 ;; esac; return 1; }
T=$(mktemp -d "${TMPDIR:-/tmp}/delegate-status.XXXXXX") || { echo "delegate-status-test: FAIL — mktemp"; exit 1; }
T="$(cd "$T" && pwd -P)"
cleanup() { kill $(jobs -p) 2>/dev/null; pkill -9 -f "$T/" 2>/dev/null; wait 2>/dev/null
  [ -n "${DELEGATE_STATUS_KEEP:-}" ] && echo "kept: $T" || rm -rf "$T"; }
trap cleanup EXIT
die() { echo "delegate-status-test: FAIL — fixture setup: $1"; exit 1; }
unset ${!HARNESS_@} TEAM_SESSION_ROLE TEAM_RUN_TEAM TEAM_RUN_ROLE TEAM_RUN_ID TEAM_RUN_ATTEMPT TEAM_CLEARANCE_SEAL \
  TEAM_CLEARANCE_HOST TEAM_CLEARANCE_RULES TEAM_CLEARANCE_RESOLVER GH_REPO GH_HOST TOUCHES_BLOCK_OFF \
  CLAUDE_PROJECT_DIR CLAUDE_CONFIG_DIR CLAUDE_CODE_PLUGIN_DIRS CLAUDE_CODE_PLUGIN_CACHE_DIR CLAUDE_CODE_MESSAGING_SOCKET \
  CLAUDE_CODE_MESSAGING_TOKEN TMUX TMUX_PANE STUB_SLEEP DELEGATION_STATUS_TIMEOUT_S TEAM_MANDATE_READ_TRIES
export HOME="$T/home" GIT_CONFIG_GLOBAL="$T/gitconfig" GIT_CONFIG_NOSYSTEM=1
REAL_JQ="$(command -v jq)" || die "jq"
mkdir -p "$HOME" "$T/cc" "$T/st-tmp" || die "dirs"
# No background gc or maintenance: a pack written after the fixture commit would read as a write.
printf '[user]\n  name = t\n  email = t@example.invalid\n[init]\n  defaultBranch = main\n[gc]\n  auto = 0\n[maintenance]\n  auto = false\n' > "$GIT_CONFIG_GLOBAL"
n=0; fail=0; passed=0
ok() { n=$((n + 1)); if ! eval "$1"; then echo "FAIL [$2]"; [ -z "${3:-}" ] || echo "  detail: $3"; fail=1
  else echo "PASS [$2]"; passed=$((passed + 1)); fi; }

# ---- fixture: a main checkout with a registered Supervisor and its transcript -------------------
MAIN="$T/main"; MF="$MAIN/.agents/team/mandate.json"; REGF="$MAIN/.agents/team/registry/Supervisor.json"
export STUB_MAIN="$MAIN"
mkdir -p "$MAIN/.agents/team/registry" && cp -R "$SRC/.claude" "$MAIN/.claude" || die "main"
# The session-host driver is a stub: no Supervisor is alive, nothing reaches a real tmux or Herdr.
cat > "$MAIN/.claude/lib/session-host-lib.sh" <<'EOF' || die "driver stub"
SH_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
sh_main_root() { echo "$STUB_MAIN"; }
sh_send() { :; }
sh_kill() { :; }
sh_hint() { echo "hint $1"; }
sh_record_get() { :; }
sh_reg_dir() { echo "$STUB_MAIN/.agents/team/registry"; }
sh_inbox_session() { echo "$2"; }
sh_alive() { return 1; }
EOF
printf '%s\n' "$T/cc" > "$MAIN/.claude/claude-profile"
printf '.agents/team/\n' > "$MAIN/.gitignore"
git -C "$MAIN" init -q && git -C "$MAIN" add -A >/dev/null && git -C "$MAIN" commit -qm main >/dev/null || die "main git"
setreg() { jq -n --arg c "$MAIN" --arg s "$1" '{address: "Supervisor", session_id: $s, cwd: $c}' > "$REGF"; }
setreg sup-1
SUPD="$T/cc/projects/$(printf '%s' "$MAIN" | sed 's/[^A-Za-z0-9]/-/g')"; SUPT="$SUPD/sup-1.jsonl"; mkdir -p "$SUPD"
jq -nc '{type: "user", uuid: "u-start", timestamp: "2026-01-01T00:00:00Z", message: {role: "user", content: "hello"}}' > "$SUPT"
utc() { epoch_fmt -u $(( $(date +%s) + ${1:-0} )) +%Y-%m-%dT%H:%M:%SZ; }
umsg=0
say_sup() {  # say_sup <text> [<seconds from now>] — the Operator types a whole message in the Supervisor window
  umsg=$((umsg + 1))
  jq -nc --arg u "u-op-$umsg" --arg t "$1" --arg ts "$(utc "${2:-0}")" '{type: "user", uuid: $u, timestamp: $ts, message: {role: "user", content: $t}}' >> "$SUPT"
}
DG() { (cd "$MAIN" && env TEAM_SESSION_ROLE=Supervisor bash "$MAIN/.claude/lib/team-delegate.sh" "$@") > "$T/dg.out" 2>&1 < /dev/null; DGRC=$?; }
# #631 — the Supervisor's session history (session-registry.sh writes it) and fresh histories:
# addsess <sid> [<secs from now>] appends one session; fresh — no record, no session history, sup-1
# and sup-2 holding only a start line, sup-3 none, sup-1 registered and typing.
SESSF="$MAIN/.agents/team/registry/Supervisor.sessions.jsonl"
addsess() { jq -nc --arg s "$1" --arg at "$(utc "${2:-0}")" '{session_id: $s, at: $at}' >> "$SESSF"; }
hist() { jq -nc --arg u "u-start-$1" '{type: "user", uuid: $u, timestamp: "2026-01-01T00:00:00Z", message: {role: "user", content: "hello"}}' > "$SUPD/$1.jsonl"; }
fresh() { rm -f "$MF" "$SESSF" "$SUPD/sup-3.jsonl"; hist sup-1; hist sup-2; setreg sup-1; SUPT="$SUPD/sup-1.jsonl"; }
# backdate <secs> — the last row of $SUPT moved to <secs> from now, and the record with it when it
# names that row (granted_at, and expires_at by the same shift).
backdate() { local u ts; u="$(tail -n 1 "$SUPT" | jq -r .uuid)"; ts="$(utc "$1")"
  jq -c --arg u "$u" --arg ts "$ts" 'if .uuid == $u then .timestamp = $ts else . end' "$SUPT" > "$T/bd.tmp" && cat "$T/bd.tmp" > "$SUPT"
  if [ -f "$MF" ] && [ "$(jq -r '.uuid // ""' "$MF")" = "$u" ]; then
    jq --arg ts "$ts" '((($ts | fromdateiso8601) - (.granted_at | fromdateiso8601))) as $d | .granted_at = $ts
      | if .expires_at == null then . else .expires_at = ((.expires_at | fromdateiso8601) + $d | todateiso8601) end' "$MF" > "$T/mf.tmp" \
      && cat "$T/mf.tmp" > "$MF"
  fi; }
STPATH=""
ST() { (cd "$MAIN" && env ${STPATH:+PATH="$STPATH"} TMPDIR="$T/st-tmp" bash .claude/lib/team-delegate-status.sh) > "$T/st.out" 2> "$T/st.err" < /dev/null; STRC=$?; }
sj() { jq -r "$1" "$T/st.out" 2>/dev/null; }
sjc() { jq -c "$1" "$T/st.out" 2>/dev/null; }
# snap — every path and every regular file's digest of the main checkout, the Claude profile and
# the status call's TMPDIR; STW runs ST between two snapshots and records any difference.
snap() { local d; for d in "$MAIN" "$T/cc" "$T/st-tmp"; do
    find "$d" \( -type f -o -type d -o -type l \) | LC_ALL=C sort
    find "$d" -type f -exec shasum {} + | LC_ALL=C sort
  done; }
WFAIL=0; STWN=0
STW() { snap > "$T/snap.a"; ST; snap > "$T/snap.b"; STWN=$((STWN + 1))
  cmp -s "$T/snap.a" "$T/snap.b" || { WFAIL=1; diff "$T/snap.a" "$T/snap.b" | head -n 5 > "$T/snap.diff.$STWN"; }; }

if want status; then
  # 1 — nothing typed, nothing recorded; before any DG run (DG writes the overlap scope marker)
  STW; cp "$T/st.out" "$T/out-1"
  ok '[ "$STRC" = 0 ] && [ "$(wc -l < "$T/st.out" | tr -d " ")" = 1 ] && [ "$(sj .reason)" = none ] && [ "$(sj .session_id)" = sup-1 ] && [ ! -e "$MAIN/.agents/team/delegated" ]' \
    "status none: no grant ever" "rc $STRC; $(cat "$T/st.out" "$T/st.err" | head -c 300)"

  # 3 — an active timed grant agrees with show's first line
  say_sup "delegate questions for 24h team all"; DG grant; g3="$DGRC"; DG show; head -n 1 "$T/dg.out" > "$T/show3"
  STW; cp "$T/st.out" "$T/out-3"; GID3="$(sj .grant.id)"
  e3="$(jq -r '"delegation " + .grant.id + ": " + .grant.what + " until " + .grant.expires_at + " team all"' "$T/st.out" 2>/dev/null)"
  ok '[ "$g3" = 0 ] && [ "$(sj .reason)" = active ] && [ "$(sj .grant.form)" = grant ] && [ "$(sj .grant.what)" = questions ] && [ "$(sj .grant.standing)" = false ] && [ "$(sjc .grant.teams)" = "[]" ] && [ "$e3" = "$(cat "$T/show3")" ] && [ "$(sj .grant.expires_local)" != null ]' \
    "status active timed matches show" "grant $g3; $(cat "$T/st.out" | head -c 400); show: $(cat "$T/show3")"

  # 4 — a symlinked record is not a usable record (mandate_verified's rule)
  mv "$MF" "$MAIN/.agents/team/mandate.real" && ln -s mandate.real "$MF"
  STW; r4="$(sj .reason)"; DG show; s4="$(head -n 1 "$T/dg.out")"
  rm -f "$MF"; mv "$MAIN/.agents/team/mandate.real" "$MF"
  ok '[ "$r4" = paused ] && [[ "$s4" == "no delegation in force"* ]]' "status symlinked record is not active" "$r4 / $s4"

  # 5 — paused, and a named-team grant never recorded
  DG pause; STW; cp "$T/st.out" "$T/out-5a"
  say_sup "delegate questions for 8h team alpha,beta"; STW; cp "$T/st.out" "$T/out-5b"
  ok '[ "$(jq -r .reason "$T/out-5a")" = paused ] && [ "$(jq -r .grant.id "$T/out-5a")" = "$GID3" ] && jq -r .detail "$T/out-5a" | grep -q "not recorded" && [ "$(jq -r .grant.form "$T/out-5a")" = grant ] && [ "$(jq -r .grant.scope "$T/out-5a")" = questions ] && [ "$(jq -r .grant.standing "$T/out-5a")" = false ] && [ "$(jq -r .reason "$T/out-5b")" = paused ] && [ "$(jq -r .grant.form "$T/out-5b")" = grant ] && [ "$(jq -c .grant.teams "$T/out-5b")" = "[\"alpha\",\"beta\"]" ]' \
    "status paused" "$(cat "$T/out-5a") / $(cat "$T/out-5b")"

  # 6 — a standing grant
  say_sup "delegate questions standing team all"; DG grant; g6="$DGRC"; STW
  ok '[ "$g6" = 0 ] && [ "$(sj .reason)" = active ] && [ "$(sj .grant.standing)" = true ] && [ "$(sj .grant.expires_at)" = null ]' \
    "status active standing" "grant $g6; $(cat "$T/st.out")"

  # 7 — revoked
  say_sup "revoke delegation"; r7="$(tail -n 1 "$SUPT" | jq -r .timestamp)"; STW; cp "$T/st.out" "$T/out-7"
  ok '[ "$(sj .reason)" = revoked ] && sj .detail | grep -q "revoke delegation"' "status revoked" "$(cat "$T/st.out")"
  # #631: the end of the grant — the first cancel after the last grant line, never a later one.
  ok '[ "$(sj .ended_at)" = "$r7" ]' "status revoked carries the revoke time" "want $r7; $(cat "$T/st.out")"
  cp "$SUPT" "$T/supt.bak"; say_sup "revoke delegation" 120; STW; cp "$T/supt.bak" "$SUPT"
  ok '[ "$(sj .reason)" = revoked ] && [ "$(sj .ended_at)" = "$r7" ]' "status repeated revoke keeps the first end" "want $r7; $(cat "$T/st.out")"

  # 8 — expired: typed 25 h ago, for 24 h
  say_sup "delegate questions for 24h team all" -90000
  x8="$(tail -n 1 "$SUPT" | jq -r '.timestamp | fromdateiso8601 + 86400 | todateiso8601')"; STW
  ok '[ "$(sj .reason)" = expired ] && [ "$(sj .grant.expires_at)" = "$x8" ] && [ "$(sj .grant.session)" = current ] && [ "$(sj .grant.form)" = grant ] && [ "$(sj .grant.scope)" = questions ]' \
    "status expired" "want $x8; $(cat "$T/st.out")"
  ok '[ "$(sj .ended_at)" = "$x8" ]' "status expired carries ended_at" "want $x8; $(cat "$T/st.out")"
  # A revoke typed an hour after a 1 h term ran out: the term's end stays the end. Backdated rows
  # sort before the fixture's recent ones, so the history is set aside for the case.
  cp "$SUPT" "$T/supt.bak"; head -n 1 "$T/supt.bak" > "$SUPT"
  say_sup "delegate questions for 1h team all" -10800; x8b="$(tail -n 1 "$SUPT" | jq -r '.timestamp | fromdateiso8601 + 3600 | todateiso8601')"
  say_sup "revoke delegation" -3600; STW; cp "$T/supt.bak" "$SUPT"
  ok '[ "$(sj .reason)" = revoked ] && [ "$(sj .ended_at)" = "$x8b" ]' "status revoke after the term keeps the term's end" "want $x8b; $(cat "$T/st.out")"

  # 9 — a grant whose time cannot be read
  cp "$SUPT" "$T/supt.bak"
  jq -nc '{type: "user", uuid: "u-bad-ts", timestamp: "2026-13-15T09:00:00Z", message: {role: "user", content: "delegate questions for 24h team all"}}' >> "$SUPT"
  STW; cp "$T/supt.bak" "$SUPT"
  ok '[ "$(sj .reason)" = unknown ]' "status bad timestamp is unknown" "$(cat "$T/st.out")"

  # 10 — a history that does not read whole (a record cut mid-write)
  cp "$SUPT" "$T/supt.bak"; printf '%s' '{"type":"user"' >> "$SUPT"; STW; cp "$T/supt.bak" "$SUPT"
  ok '[ "$(sj .reason)" = unknown ]' "status unreadable history is unknown" "$(cat "$T/st.out")"

  # 11 — the Supervisor session was replaced; the old history holds the recorded grant
  say_sup "delegate questions for 24h team all"; DG grant; g11="$DGRC"; setreg sup-2; STW; cp "$T/st.out" "$T/out-11"
  ok '[ "$g11" = 0 ] && [ "$(sj .reason)" = previous-session ] && [ "$(sj .confirmed)" = true ] && [ "$(sj .grant.session)" = previous ] && [ "$(sj .session_id)" = sup-2 ]' \
    "status previous-session confirmed" "grant $g11; $(cat "$T/st.out")"

  # 12 — the old history is not found (another profile), with and without a new history
  mv "$SUPT" "$T/sup-1.away"; STW; cp "$T/st.out" "$T/out-12a"
  jq -nc '{type: "user", uuid: "u-start-2", timestamp: "2026-01-01T00:00:00Z", message: {role: "user", content: "hello"}}' > "$SUPD/sup-2.jsonl"
  STW; cp "$T/st.out" "$T/out-12b"; mv "$T/sup-1.away" "$SUPT"
  unconfirmed() { local f; for f in "$@"; do
      [ "$(jq -r .reason "$f")" = previous-session ] && [ "$(jq -r .confirmed "$f")" = false ] || return 1; done; }
  ok 'unconfirmed "$T/out-12a" "$T/out-12b"' \
    "status previous-session unconfirmed" "$(cat "$T/out-12a") / $(cat "$T/out-12b")"

  # 13 — the old session's history ends with a revoke
  say_sup "revoke delegation"; r13="$(tail -n 1 "$SUPT" | jq -r .timestamp)"; STW
  ok '[ "$(sj .reason)" = revoked ] && [ -n "$(sj ".detail // empty")" ]' "status previous session revoked there" "$(cat "$T/st.out")"
  ok '[ "$(sj .ended_at)" = "$r13" ]' "status previous session revoked there carries its time" "want $r13; $(cat "$T/st.out")"

  # 14 — the previous session's record is past its term, its history ends with the revoke
  jq --arg e "$(utc -7200)" '.expires_at = $e' "$MF" > "$T/mf.tmp" && cat "$T/mf.tmp" > "$MF"; STW
  ok '[ "$(sj .reason)" = revoked ] && [ "$(sj .grant.session)" = previous ] && [ "$(sj .ended_at)" = "$r13" ]' \
    "status previous revoke outlives the record's term" "want $r13; $(cat "$T/st.out")"
  # … and with that history out of reach the record's term decides
  x14="$(jq -r .expires_at "$MF")"; mv "$SUPT" "$T/sup-1.away"; STW; mv "$T/sup-1.away" "$SUPT"
  ok '[ "$(sj .reason)" = expired ] && [ "$(sj .grant.session)" = previous ] && [ "$(sj .ended_at)" = "$x14" ]' \
    "status previous record expired" "want $x14; $(cat "$T/st.out")"
  # A fresh grant of sup-1, past its term, still governing there; then one replaced there.
  setreg sup-1; say_sup "delegate questions for 24h team all"; DG grant; setreg sup-2
  x14b="$(utc -7200)"; jq --arg e "$x14b" '.expires_at = $e' "$MF" > "$T/mf.tmp" && cat "$T/mf.tmp" > "$MF"; STW
  ok '[ "$(sj .reason)" = expired ] && [ "$(sj .grant.session)" = previous ] && [ "$(sj .ended_at)" = "$x14b" ]' \
    "status previous record expired with its history" "want $x14b; $(cat "$T/st.out")"
  setreg sup-1; say_sup "delegate questions for 24h team all"; DG grant; say_sup "delegate permissions for 8h team all"; setreg sup-2; STW
  ok '[ "$(sj .reason)" = none ]' "status previous grant replaced there is none" "$(cat "$T/st.out")"
  setreg sup-1

  # 15 — no current transcript and no record of another session
  mv "$MF" "$T/mf.aside"; setreg sup-3; STW; cp "$T/st.out" "$T/out-15"; mv "$T/mf.aside" "$MF"; setreg sup-1
  ok '[ "$(sj .reason)" = unknown ]' "status missing transcript no record is unknown" "$(cat "$T/st.out")"

  # 16 — the registration or the history changes while the call reads (a jq wrapper on PATH)
  mkdir -p "$T/rot/bin"
  cat > "$T/rot/bin/jq" <<'EOF'
#!/bin/sh
n=$(cat "$ROT_DIR/n" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$ROT_DIR/n"
case "$ROT_MODE" in
  reg)
    if [ "$n" = 3 ] && [ ! -e "$ROT_DIR/done" ]; then
      : > "$ROT_DIR/done"
      "$REAL_JQ" '.session_id = "sup-9"' "$ROT_REG" > "$ROT_DIR/reg.tmp" && cat "$ROT_DIR/reg.tmp" > "$ROT_REG"
    fi
    exec "$REAL_JQ" "$@" ;;
  cut)
    "$REAL_JQ" "$@"; rc=$?
    if [ ! -e "$ROT_DIR/done" ]; then
      for a in "$@"; do
        if [ "$a" = "$ROT_FILE" ]; then : > "$ROT_DIR/done"; printf '%s' '{"type":"user"' >> "$ROT_FILE"; break; fi
      done
    fi
    exit "$rc" ;;
esac
exec "$REAL_JQ" "$@"
EOF
  chmod +x "$T/rot/bin/jq"
  export REAL_JQ ROT_DIR="$T/rot" ROT_REG="$REGF" ROT_FILE="$SUPT" ROT_MODE=reg
  STPATH="$T/rot/bin:$PATH"; ST; STPATH=""; cp "$T/st.out" "$T/out-16a"; setreg sup-1
  say_sup "revoke delegation"; cp "$SUPT" "$T/supt.bak"; rm -f "$T/rot/n" "$T/rot/done"; ROT_MODE=cut
  STPATH="$T/rot/bin:$PATH"; ST; STPATH=""; cp "$T/st.out" "$T/out-16b"; cp "$T/supt.bak" "$SUPT"; d16="$([ -e "$T/rot/done" ] && echo cut)"
  ok '[ "$(jq -r .reason "$T/out-16a")" = unknown ] && jq -r .detail "$T/out-16a" | grep -q "changed during the read" && [ "$(jq -r .reason "$T/out-16b")" = unknown ] && [ "$d16" = cut ] && jq -e "has(\"ended_at\") | not" "$T/out-16a" >/dev/null && jq -e "has(\"ended_at\") | not" "$T/out-16b" >/dev/null' \
    "status session change during read is unknown" "$(cat "$T/out-16a") / $(cat "$T/out-16b") / $d16"

  # 17 — a team clone is refused
  mkdir -p "$T/clone/.agents/team" "$T/clone/.claude" && cp -R "$MAIN/.claude/lib" "$T/clone/.claude/lib" \
    && echo '{}' > "$T/clone/.agents/team/team.json" && git -C "$T/clone" init -q || die "clone"
  (cd "$T/clone" && env TMPDIR="$T/st-tmp" bash .claude/lib/team-delegate-status.sh) > "$T/c17.out" 2> "$T/c17.err" < /dev/null; c17=$?
  ok '[ "$c17" = 2 ] && [ ! -s "$T/c17.out" ] && grep -q "team clone" "$T/c17.err"' "status refuses a team clone" "rc $c17; $(cat "$T/c17.out" "$T/c17.err")"

  # 18 — a committed delegated answer with no ledger row: reconcile would write it, the status does not
  DD="$MAIN/.agents/team/delegated"; mkdir -p "$DD"
  ( umask 077; jq -n --arg at "$(utc)" '{what: "no-human-needed", uuid: "u-led-1", decision: "d-1", reply: "d-1 a", answered_at: $at,
      team: "beta", run: "r1", mandate: "m-x", why: "fixture", report: {asked: "q", tier: "t", options: "a|b", action: "a"}}' > "$DD/beta-r1-d-1.json"
    : > "$DD/beta-r1-d-1.json.committed" ) || die "ledger pin"
  cp -R "$MAIN" "$T/ctl" || die "ctl copy"
  ( cd "$T/ctl" && L="$T/ctl/.claude/lib" && . "$L/team-lib.sh" && . "$L/team-lead-lib.sh" && . "$L/team-evidence.sh" \
      && . "$L/team-mandate.sh" && mandate_ledger_reconcile "$T/ctl" ) > "$T/ctl.out" 2>&1; c18=$?
  STW
  ok '[ "$c18" = 0 ] && jq -e "select(.id == \"u-led-1\" and .chosen == \"a\")" "$T/ctl/.agents/team/delegated/beta-r1.ledger.jsonl" >/dev/null 2>&1 && [ ! -e "$DD/beta-r1.ledger.jsonl" ]' \
    "status does not reconcile the ledger" "control rc $c18; $(cat "$T/ctl.out" | head -c 200)"
  rm -f "$DD/beta-r1-d-1.json" "$DD/beta-r1-d-1.json.committed"

  # 19 — a qualifying previous-session record, but the declared profile does not resolve
  jq --arg e "$(utc 7200)" '.expires_at = $e' "$MF" > "$T/mf.tmp" && cat "$T/mf.tmp" > "$MF"; setreg sup-2
  cp "$MAIN/.claude/claude-profile" "$T/profile.bak"; printf '%s\n' "$T/no-such-profile" > "$MAIN/.claude/claude-profile"
  STW; cp "$T/profile.bak" "$MAIN/.claude/claude-profile"
  ok '[ "$(sj .reason)" = unknown ]' "status unresolvable profile is unknown" "$(cat "$T/st.out")"
  setreg sup-1

  # 20 — a library is missing
  cp -R "$MAIN" "$T/nolib" && rm -f "$T/nolib/.claude/lib/team-evidence.sh" || die "nolib"
  (cd "$T/nolib" && env TMPDIR="$T/st-tmp" bash .claude/lib/team-delegate-status.sh) > "$T/c20.out" 2> "$T/c20.err" < /dev/null; c20=$?
  ok '[ "$c20" = 0 ] && [ "$(jq -r .reason "$T/c20.out")" = unknown ] && jq -r .detail "$T/c20.out" | grep -q library && [ "$(jq -r .session_id "$T/c20.out")" = "$(jq -r .session_id "$T/nolib/.agents/team/registry/Supervisor.json")" ] && [ -n "$(jq -r ".at // empty" "$T/c20.out")" ]' \
    "status missing library is unknown" "rc $c20; $(cat "$T/c20.out" "$T/c20.err" | head -c 300)"

  # #631 — the session chain: a revoke typed in another Supervisor session ends the grant, and no
  # later revoke moves its end. Each case starts from fresh histories.
  fresh; say_sup "delegate questions for 7d team all"; DG grant; backdate -100000; addsess sup-1
  setreg sup-2; addsess sup-2; SUPT="$SUPD/sup-2.jsonl"; say_sup "revoke delegation" -90000; ra="$(tail -n 1 "$SUPT" | jq -r .timestamp)"
  setreg sup-3; addsess sup-3; : > "$SUPD/sup-3.jsonl"; STW
  ok '[ "$(sj .reason)" = revoked ] && [ "$(sj .grant.session)" = previous ] && [ "$(sj .ended_at)" = "$ra" ]' \
    "status a revoke in an intervening session ends the grant" "want $ra; $(cat "$T/st.out")"

  fresh; say_sup "delegate questions for 24h team all"; DG grant; backdate -100000
  xp="$(tail -n 1 "$SUPT" | jq -r '.timestamp | fromdateiso8601 + 86400 | todateiso8601')"
  DG pause; setreg sup-2; addsess sup-1; addsess sup-2; SUPT="$SUPD/sup-2.jsonl"; say_sup "revoke delegation"; STW
  ok '[ "$(sj .reason)" = revoked ] && [ "$(sj .ended_at)" = "$xp" ]' "status pause then revoke keeps the grant's end" "want $xp; $(cat "$T/st.out")"

  # slrender <status file> → the status line rendered from that status as a fresh cache, no colour
  slrender() { local d="$T/slr" s; mkdir -p "$d"; s="$(jq -r .session_id "$1")"
    jq -c --argjson at "$(( $(date +%s) * 1000 ))" '{at: $at, session_id: .session_id, status: .}' "$1" > "$d/claude-delegation-status-$s.json"
    jq -nc --arg s "$s" --arg r "$MAIN" '{session_id: $s, workspace: {project_dir: $r}, model: {display_name: "M"}}' \
      | env TMPDIR="$d" node "$SRC/.claude/skills/cache-handoff/statusline.cjs" 2>/dev/null | sed "s/$(printf '\033')\[[0-9;]*m//g"; }
  fresh; say_sup "delegate questions for 24h team all"; DG grant
  jq --arg e "$(utc 3600)" '.expires_at = $e' "$MF" > "$T/mf.tmp" && cat "$T/mf.tmp" > "$MF"
  hist sup-1; say_sup "revoke delegation" -600; ro="$(tail -n 1 "$SUPT" | jq -r .timestamp)"; setreg sup-2; STW; cp "$T/st.out" "$T/out-ro"
  so="$(slrender "$T/out-ro")"
  ok '[ "$(jq -r .reason "$T/out-ro")" = revoked ] && [ "$(jq -r .ended_at "$T/out-ro")" = "$ro" ] && grep -q "grant revoked" <<<"$so"' \
    "status previous history with only a revoke" "want $ro; $(cat "$T/out-ro"); render: $so"

  fresh; say_sup "delegate questions standing team all"; DG grant; hist sup-1; say_sup "hello"; setreg sup-2; STW
  ok '[ "$(sj .reason)" = none ]' "status previous history with no instruction is none" "$(cat "$T/st.out")"

  fresh; say_sup "delegate questions for 24h team all"; DG grant; backdate -100000
  say_sup "revoke delegation" -95000; rf="$(tail -n 1 "$SUPT" | jq -r .timestamp)"; uf="$(tail -n 1 "$SUPT" | jq -r .uuid)"
  setreg sup-2; SUPT="$SUPD/sup-2.jsonl"; say_sup "revoke delegation"; STW; cp "$T/st.out" "$T/out-f1"
  jq -c --arg u "$uf" 'select(.uuid != $u)' "$SUPD/sup-1.jsonl" > "$T/f.tmp" && cat "$T/f.tmp" > "$SUPD/sup-1.jsonl"
  xf="$(utc -93000)"; jq --arg e "$xf" '.expires_at = $e' "$MF" > "$T/mf.tmp" && cat "$T/mf.tmp" > "$MF"; STW
  ok '[ "$(jq -r .reason "$T/out-f1")" = revoked ] && [ "$(jq -r .ended_at "$T/out-f1")" = "$rf" ] && [ "$(sj .reason)" = revoked ] && [ "$(sj .ended_at)" = "$xf" ]' \
    "status a fresh revoke in a later session keeps the earlier end" "want $rf then $xf; $(cat "$T/out-f1") / $(cat "$T/st.out")"

  fresh; say_sup "delegate everything for 24h team all"; DG grant; ge="$DGRC"; STW; DG show; cp "$T/dg.out" "$T/show-e"
  say_sup "delegate both for 24h team all"; DG grant; DG show; cp "$T/dg.out" "$T/show-b"
  ok '[ "$ge" = 0 ] && [ "$(sj .reason)" = active ] && [ "$(sj .grant.what)" = everything ] && grep -qF "scope everything is retired from /delegate (#631)" "$T/show-e" && grep -qF "human-only: covered — every decision a TeamLead opens (except a batch and an overlap decision)" "$T/show-e" && grep -qF "human-only: off — questions & permissions" "$T/show-b" && ! grep -q retired "$T/show-b"' \
    "status everything grant still records and show names its retirement" "grant $ge; $(cat "$T/st.out"); $(cat "$T/show-e") / $(cat "$T/show-b")"
  fresh

  # 21 — the JSON shape over several reasons
  shape_ok() { jq -e '(has("reason") and has("at") and has("session_id"))
      and (if .reason == "active" then true else ((.detail | type) == "string" and (.detail | length) > 0) end)
      and (has("confirmed") == (.reason == "previous-session"))
      and (((.grant | type) == "object") == (.reason as $r | ["active", "paused", "expired", "previous-session"] | index($r) != null))
      and (if has("ended_at") then ((.ended_at | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")) and (.reason == "expired" or .reason == "revoked")) else true end)' "$1" >/dev/null 2>&1; }
  shapes_ok() { local f; for f in 1 3 7 11 15 16a 16b; do shape_ok "$T/out-$f" || return 1; done; }
  ok 'shapes_ok' "status json shape" \
    "$(for f in 1 3 7 11 15 16a 16b; do cat "$T/out-$f"; done | head -c 600)"

  # 2 — checked last: no STW call changed a byte of the three snapped trees
  ok '[ "$WFAIL" = 0 ] && [ "$STWN" -ge 15 ]' "status writes nothing" "runs $STWN; $(cat "$T"/snap.diff.* 2>/dev/null | head -n 10)"
fi

if want statusline; then
  SL="$SRC/.claude/skills/cache-handoff/statusline.cjs"
  # A root with the registry and a stub of the status call: it logs its pid, optionally starts a
  # TERM-proof descendant, waits for a release (bounded) and sleeps, then prints stub.json.
  R="$T/slroot"; mkdir -p "$R/.agents/team/registry" "$R/.claude/lib" || die "slroot"
  echo '{"address": "Supervisor", "session_id": "sup-1"}' > "$R/.agents/team/registry/Supervisor.json"
  cat > "$R/.claude/lib/team-delegate-status.sh" <<'EOF'
#!/bin/bash
echo "$$" >> "$STUB_DIR/stub.log"
if [ -n "${STUB_CHILD:-}" ]; then sh -c 'trap "" TERM; sleep 60' > /dev/null 2>&1 & echo "$!" > "$STUB_DIR/child.pid"; fi
if [ -n "${STUB_GATE:-}" ]; then
  : > "$STUB_DIR/started"; i=0
  while [ ! -e "$STUB_DIR/release" ] && [ "$i" -lt 200 ]; do sleep 0.1; i=$((i + 1)); done
  : > "$STUB_DIR/done"
fi
sleep "${STUB_SLEEP:-0}"
cat "$STUB_DIR/stub.json"
EOF
  chmod +x "$R/.claude/lib/team-delegate-status.sh"
  ESC="$(printf '\033')"; RED_ESC="${ESC}[1;38;2;255;64;64m"; DIM_ESC="${ESC}[2m"
  nows() { date +%s; }
  # at_fmt <tz|""> <epoch> <format> — "" is the host zone (an empty TZ would mean UTC).
  at_fmt() { if [ -n "$1" ]; then TZ="$1" epoch_fmt "$2" "$3"; else epoch_fmt "$2" "$3"; fi; }
  today_in() { if [ -n "$1" ]; then TZ="$1" date +%F; else date +%F; fi; }
  # ends_of <tz|""> <epoch> — the expected end text: HH:MM, or <day> <Mon> HH:MM on another local date.
  ends_of() { local d; if [ "$(at_fmt "$1" "$2" +%F)" = "$(today_in "$1")" ]; then at_fmt "$1" "$2" +%H:%M
    else d="$(at_fmt "$1" "$2" +%d)"; d=$((10#$d)); echo "$d $(LC_ALL=C at_fmt "$1" "$2" +%b) $(at_fmt "$1" "$2" +%H:%M)"; fi; }
  # gt <expires epoch|+secs|-secs|standing> [<teams json>] [<scope word>] — a grant (±secs: from
  # now; Bash 3.2 misparses $(( … )) nested in a quoted $( … ), so callers pass the offset);
  # mkst <reason> [<grant|null>] [<extra>] — a status of sup-1
  gt() { local e="$1"; case "$e" in [+-]*) e=$(( $(nows) $e )) ;; esac
    if [ "$e" = standing ]; then
      jq -nc --argjson t "${2:-[]}" --arg w "${3:-questions}" '{id: "m-x", form: "grant", what: $w, scope: $w, teams: $t, standing: true, expires_at: null, session_id: "sup-1", session: "current"}'
    else
      jq -nc --argjson e "$e" --argjson t "${2:-[]}" --arg w "${3:-questions}" '{id: "m-x", form: "grant", what: $w, scope: $w, teams: $t, standing: false, expires_at: ($e | todateiso8601), session_id: "sup-1", session: "current"}'
    fi; }
  mkst() { local x="${3:-}"; [ -n "$x" ] || x='{}'
    jq -nc --arg r "$1" --argjson g "${2:-null}" --argjson x "$x" '{reason: $r, at: "2026-01-01T00:00:00Z", session_id: "sup-1"} + (if $g != null then {grant: $g} else {} end) + $x'; }
  # newcase <n> — its own dir, TMPDIR, stub log and stub.json (an active standing grant)
  newcase() { CT="$T/sl-$1"; TD="$CT/tmp"; mkdir -p "$TD"; CF="$TD/claude-delegation-status-sup-1.json"
    LK="$TD/claude-delegation-status-sup-1.lock"; CTL="$CF.ctl"; RROOT="$R"; RSID=sup-1; PX='{}'
    mkst active "$(gt standing)" > "$CT/stub.json"; }
  cache_put() {  # cache_put <status json> <age s> [<sid>] — a fixture that is no JSON object fails
    jq -e 'type == "object"' <<<"$1" >/dev/null 2>&1 || { echo "FAIL [fixture $(printf '%s' "$1" | head -c 80)]"; fail=1; }
    jq -nc --argjson s "$1" --argjson at "$(( ($(nows) - $2) * 1000 ))" --arg sid "${3:-sup-1}" '{at: $at, session_id: $sid, status: $s}' \
      > "$TD/claude-delegation-status-${3:-sup-1}.json"; }
  render() {  # render [<VAR=value>…] — raw output → $T/sl.out, without colour → $T/sl.txt
    jq -nc --arg s "$RSID" --arg r "$RROOT" --argjson x "$PX" '{session_id: $s, workspace: {project_dir: $r}, model: {display_name: "M"}} + $x' \
      | env TMPDIR="$TD" STUB_DIR="$CT" "$@" node "$SL" > "$T/sl.out" 2> "$T/sl.err"
    sed "s/${ESC}\[[0-9;]*m//g" "$T/sl.out" > "$T/sl.txt"; }
  renderq() {  # renderq [<VAR=value>…] — the same render, output discarded (for concurrent runs)
    jq -nc --arg s "$RSID" --arg r "$RROOT" '{session_id: $s, workspace: {project_dir: $r}, model: {display_name: "M"}}' \
      | env TMPDIR="$TD" STUB_DIR="$CT" "$@" node "$SL" > /dev/null 2>&1; }
  waitfor() { local i=0; while [ ! -e "$1" ] && [ "$i" -lt $(( ${2:-10} * 10 )) ]; do sleep 0.1; i=$((i + 1)); done; [ -e "$1" ]; }
  waitgone() { local i=0; while { [ -e "$1" ] || [ -L "$1" ]; } && [ "$i" -lt $(( ${2:-10} * 10 )) ]; do sleep 0.1; i=$((i + 1)); done; [ ! -e "$1" ] && [ ! -L "$1" ]; }
  lines() { if [ -f "$1" ]; then wc -l < "$1" | tr -d ' '; else echo 0; fi; }
  txt() { cat "$T/sl.txt"; }
  ago_stamp() { epoch_fmt $(( $(nows) - $1 )) +%Y%m%d%H%M.%S; }

  # 1 — another session: no segment, no refresh, nothing in TMPDIR
  newcase 1; RSID=other; render
  ok '! grep -q grant "$T/sl.txt" && [ ! -e "$CT/stub.log" ] && [ -z "$(ls -A "$TD")" ] && grep -q tokens "$T/sl.txt" && grep -q "M" "$T/sl.txt"' \
    "segment only in the Supervisor session" "$(txt); $(ls -A "$TD")"

  # 2 — a root with no registry, and one with no status script
  newcase 2; R2="$T/slroot2"; R3="$T/slroot3"
  mkdir -p "$R2/.claude/lib" "$R3/.agents/team/registry" && cp "$R/.claude/lib/team-delegate-status.sh" "$R2/.claude/lib/" \
    && cp "$R/.agents/team/registry/Supervisor.json" "$R3/.agents/team/registry/" || die "slroot2/3"
  RROOT="$R2"; render; t2a="$(txt)"; RROOT="$R3"; render; t2b="$(txt)"
  ok '! grep -q grant <<<"$t2a$t2b" && [ ! -e "$CT/stub.log" ] && [ -z "$(ls -A "$TD")" ]' "no segment without registry or script" "$t2a / $t2b"

  # 3 — a fresh cache renders its countdown and starts no refresh
  newcase 3; E3=$(( $(nows) + 5 * 3600 + 7 * 60 )); X3="$(ends_of Asia/Tokyo "$E3")"
  cache_put "$(mkst active "$(gt "$E3")")" 1; render TZ=Asia/Tokyo; sleep 1
  ok 'grep -qE "grant questions · 5h(6|7)m left · ends $X3 · team all( |$)" "$T/sl.txt" && grep -q tokens "$T/sl.txt" && grep -q " · M" "$T/sl.txt" && [ ! -e "$CT/stub.log" ] && [ ! -e "$LK" ]' \
    "fresh cache renders without a refresh" "want ends $X3; $(txt)"

  # 4 — the text of every reason, each from a fresh cache
  newcase 4; now4="$(nows)"; r4=""
  rr() {  # rr <status json> <grep -E pattern> [<must not contain>]
    cache_put "$1" 1; render
    if grep -qE "$2" "$T/sl.txt" && { [ -z "${3:-}" ] || ! grep -qF "$3" "$T/sl.txt"; }; then :; else r4="$r4 [$2: $(txt)]"; fi; }
  e4a=$((now4 - 600)); e4b=$((now4 - 60))
  rr "$(mkst active "$(gt standing)")" "grant questions · standing · team all"
  rr "$(mkst previous-session "$(gt +3600)" '{"confirmed": true, "detail": "x"}')" "⚠ grant questions ended with an earlier Supervisor session — type it again · team all"
  rr "$(mkst previous-session "$(gt +3600)" '{"confirmed": false, "detail": "x"}')" "⚠ grant questions of an earlier Supervisor session is off here — type it again if wanted · team all"
  rr "$(mkst expired "$(gt "$e4a")" '{"detail": "the grant\u0027s term ended"}')" "grant questions expired $(ends_of "" "$e4a") · team all"
  rr "$(mkst paused "$(gt +3600)" '{"detail": "not recorded"}')" "grant paused"
  rr "$(mkst paused "$(gt "$e4b")" '{"detail": "not recorded"}')" "grant questions expired $(ends_of "" "$e4b") · team all" "paused"
  rr "$(mkst revoked null '{"detail": "revoke delegation"}')" "grant revoked"
  rr "$(mkst unknown null '{"detail": "the Supervisor session\u0027s history cannot be read whole"}')" "grant \? history unreadable"
  rr "$(mkst unknown null '{"detail": "the Supervisor session changed during the read"}')" "grant \? session changed"
  rr "$(mkst unknown null '{"detail": "the history changed during the read"}')" "grant \? history changed" "session changed"
  rr "$(mkst unknown null '{"detail": "the record matches but verification failed"}')" "grant \? record unverified" "? failed"
  rr "$(mkst unknown null '{"detail": "the status call failed"}')" "grant \? failed"
  rr "$(mkst unknown null '{"detail": "the status call timed out"}')" "grant \? timed out"
  rr "$(mkst none null '{"detail": "no grant"}')" "no grant"
  rr "$(mkst active "$(gt "$e4b")")" "grant questions expired $(ends_of "" "$e4b") · team all" "left"
  rr "$(mkst active "$(gt +1800)")" "grant questions · (30|29)m left · ends [^·]+ · team all"
  ok '[ -z "$r4" ] && [ ! -e "$CT/stub.log" ]' "render reasons" "$r4"

  # 5 — no cache: two renders say checking, one refresh runs and its answer lands
  newcase 5; render STUB_SLEEP=2; t5a="$(txt)"; render STUB_SLEEP=2; t5b="$(txt)"
  waitfor "$CF" 10; waitgone "$LK" 10; l5="$(lines "$CT/stub.log")"; render; t5c="$(txt)"
  ok 'grep -q "grant ? checking" <<<"$t5a" && grep -q "grant ? checking" <<<"$t5b" && [ -f "$CF" ] && [ "$l5" = 1 ] && [ ! -e "$LK" ] && grep -q "grant questions" <<<"$t5c"' \
    "no cache shows checking and spawns one refresh" "$t5a / $t5b / $t5c; refreshes $l5"

  # 6 — a cache past 120 s while a refresh holds the lock
  newcase 6; cache_put "$(mkst active "$(gt standing)")" 200; mkdir "$LK"; render; sleep 1
  ok 'grep -q "grant ? stale" "$T/sl.txt" && [ ! -e "$CT/stub.log" ]' "stale cache shows stale" "$(txt)"
  rmdir "$LK"

  # 7 — the render's process group is killed once the refresh has started: the refresh lands anyway
  newcase 7; p7="$(jq -nc --arg r "$R" '{session_id: "sup-1", workspace: {project_dir: $r}, model: {display_name: "M"}}')"
  env TMPDIR="$TD" STUB_DIR="$CT" STUB_GATE=1 node -e '
    const { spawn } = require("child_process"); const fs = require("fs");
    const [sl, payload, dir] = process.argv.slice(1);
    const c = spawn(process.execPath, [sl], { detached: true, stdio: ["pipe", "ignore", "ignore"] });
    c.stdin.end(payload);
    const t0 = Date.now();
    (function poll() {
      if (fs.existsSync(dir + "/started")) {
        let how = "gone"; try { process.kill(-c.pid, "SIGKILL"); how = "killed"; } catch (e) {}
        fs.writeFileSync(dir + "/killed", how + " " + c.pid); process.exit(0);
      }
      if (Date.now() - t0 > 10000) process.exit(1);
      setTimeout(poll, 20);
    })();' "$SL" "$p7" "$CT"; c7=$?
  sp7="$(head -n 1 "$CT/stub.log" 2>/dev/null)"; rp7="$(cut -d' ' -f2 "$CT/killed" 2>/dev/null)"
  g7="$(ps -o pgid= -p "${sp7:-0}" 2>/dev/null | tr -d ' ')"; a7="$(kill -0 "${sp7:-0}" 2>/dev/null && echo alive)"
  touch "$CT/release"; waitfor "$CF" 10; waitgone "$LK" 10
  ok '[ "$c7" = 0 ] && [ -n "$rp7" ] && [ "$a7" = alive ] && [ -n "$g7" ] && [ "$g7" != "$rp7" ] && [ "$(jq -r .status.reason "$CF" 2>/dev/null)" = active ]' \
    "refresh survives a killed render" "harness $c7; render $rp7 ($(cat "$CT/killed" 2>/dev/null)); stub $sp7 group $g7 $a7; cache $(cat "$CF" 2>/dev/null)"

  # 8 — a status call that hangs is abandoned after the timeout
  newcase 8; render STUB_SLEEP=60 DELEGATION_STATUS_TIMEOUT_S=2; waitfor "$CF" 15; waitgone "$LK" 10
  ok '[ "$(jq -r .status.reason "$CF" 2>/dev/null)" = unknown ] && jq -r .status.detail "$CF" | grep -q "timed out" && [ ! -e "$LK" ]' \
    "hung status call is abandoned" "$(cat "$CF" 2>/dev/null)"

  # 9 — an answer for another session is not cached
  newcase 9; mkst active "$(gt standing)" | jq -c '.session_id = "sup-2"' > "$CT/stub.json"; render; sleep 3; waitgone "$LK" 5
  ok '[ ! -e "$CF" ] && [ ! -e "$LK" ] && [ "$(lines "$CT/stub.log")" = 1 ]' "answer for another session writes no cache" "$(ls -A "$TD")"

  # 10 — the real status call end to end, against the status fixture's main checkout
  newcase 10; RROOT="$MAIN"; setreg sup-1; rm -f "$SUPD/sup-2.jsonl"
  say_sup "delegate questions for 24h team all"; DG grant; g10="$DGRC"
  render; t10a="$(txt)"; waitfor "$CF" 30; waitgone "$LK" 10; render; t10b="$(txt)"
  E10="$(jq -r '.expires_at | fromdateiso8601' "$MF" 2>/dev/null)"; X10="$(ends_of "" "${E10:-0}")"
  ok '[ "$g10" = 0 ] && grep -q "grant ? checking" <<<"$t10a" && grep -qE "grant questions · 23h(59|58)m left · ends $X10 · team all( |$)" <<<"$t10b"' \
    "real status end to end" "grant $g10; $t10a / $t10b; want ends $X10; cache $(cat "$CF" 2>/dev/null)"

  # 11 — the real call after an account switch: the red alert, then a revoke in the old history clears it
  CF2="$TD/claude-delegation-status-sup-2.json"; LK2="$TD/claude-delegation-status-sup-2.lock"
  setreg sup-2; RSID=sup-2; render; waitfor "$CF2" 30; waitgone "$LK2" 10; render; cp "$T/sl.out" "$T/sl11a.out"
  say_sup "revoke delegation"; rm -f "$CF2"; render; waitfor "$CF2" 30; waitgone "$LK2" 10; render; t11b="$(txt)"
  setreg sup-1
  ok 'grep -qF "${RED_ESC}⚠ grant questions ended with an earlier Supervisor session — type it again" "$T/sl11a.out" && grep -q "grant revoked" <<<"$t11b" && ! grep -qF "⚠" <<<"$t11b"' \
    "real account switch alerts then revoke clears it" "$(cat -v "$T/sl11a.out") / $t11b"

  # 12 — the other segments are unchanged around the new one
  newcase 12; PX="$(jq -nc --argjson e "$(( $(nows) + 1800 ))" '{prompt_cache: {caching_observed: true, warm: true, ttl: "1h", expires_at: $e}}')"
  cache_put "$(mkst none null '{"detail": "no grant in the Supervisor session\u0027s history"}')" 1; render
  ok 'grep -qE "^[0-9.k]+ tokens · ▰▰▰ (29|30) min · no grant · M$" "$T/sl.txt" && grep -qF "${DIM_ESC}no grant" "$T/sl.out"' \
    "other segments unchanged" "$(txt) / $(cat -v "$T/sl.out")"

  # 13 — render returns while the refresh is still running (handshake, no wall-clock threshold)
  newcase 13; render STUB_GATE=1; t13="$(txt)"; d13="$([ -e "$CT/done" ] && echo done)"; c13="$([ -e "$CF" ] && echo cache)"
  waitfor "$CT/started" 10; touch "$CT/release"; waitfor "$CF" 10; waitgone "$LK" 10
  ok 'grep -q "grant ? checking" <<<"$t13" && [ -z "$d13" ] && [ -z "$c13" ] && [ -f "$CF" ] && [ -e "$CT/done" ]' \
    "render returns before the refresh ends" "$t13 / $d13 $c13"

  # 14 — a cache past the 20 s TTL still renders, and is refreshed once
  newcase 14; cache_put "$(mkst active "$(gt standing)")" 30; at14="$(jq -r .at "$CF")"; render; t14="$(txt)"
  i=0; while [ "$(jq -r .at "$CF" 2>/dev/null || echo 0)" = "$at14" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done; waitgone "$LK" 10
  ok 'grep -q "grant questions · standing" <<<"$t14" && ! grep -q stale <<<"$t14" && [ "$(jq -r .at "$CF")" -gt "$at14" ] && [ "$(lines "$CT/stub.log")" = 1 ]' \
    "stale cache refreshes" "$t14; at $at14 → $(jq -r .at "$CF" 2>/dev/null)"

  # 15 — an aged lock is taken over by exactly one of five renders; the control mutex
  newcase 15; mkdir "$LK" && echo tok-gone > "$LK/owner" && touch -t "$(ago_stamp 120)" "$LK"
  for i in 1 2 3 4 5; do renderq STUB_SLEEP=1 & done; wait
  waitfor "$CF" 10; waitgone "$LK" 10; l15a="$(lines "$CT/stub.log")"; x15a="$(ls -A "$TD" | grep -v '^claude-delegation-status-sup-1.json$')"
  rm -f "$CF"; mkdir "$CTL" && echo "$$ tok-live" > "$CTL/owner"; render; t15="$(txt)"; sleep 2; l15b="$(lines "$CT/stub.log")"
  sh -c 'exit 0' & dp=$!; wait "$dp"
  echo "$dp tok-dead" > "$CTL/owner"; touch -t "$(ago_stamp 120)" "$CTL"
  for i in 1 2 3 4 5; do renderq STUB_SLEEP=1 & done; wait
  waitfor "$CF" 10; waitgone "$LK" 10; l15c="$(lines "$CT/stub.log")"; x15c="$(ls -A "$TD" | grep -v '^claude-delegation-status-sup-1.json$')"
  ok '[ "$l15a" = 1 ] && [ -z "$x15a" ] && grep -q "grant ? checking" <<<"$t15" && [ "$l15b" = 1 ] && [ "$l15c" = 2 ] && [ -z "$x15c" ]' \
    "aged lock is taken over once" "refreshes $l15a/$l15b/$l15c; left [$x15a] [$x15c]; $t15"

  # 16 — a worker that lost its lock publishes nothing; a symlinked lock and a planted tmp are left alone
  newcase 16; mkdir "$LK" && echo tok-old > "$LK/owner"
  env TMPDIR="$TD" STUB_DIR="$CT" STUB_GATE=1 node "$SL" --refresh "$R" sup-1 tok-old > /dev/null 2>&1 & wp=$!
  waitfor "$CT/started" 10; echo tok-new > "$LK/owner"; touch "$CT/release"; wait "$wp"
  o16a="$(cat "$LK/owner" 2>/dev/null)"; c16a="$([ -e "$CF" ] && echo cache)"; rm -f "$LK/owner"; rmdir "$LK"
  mkdir -p "$CT/sentinel" && echo tok-s > "$CT/sentinel/owner" && ln -s "$CT/sentinel" "$LK"; l16="$(lines "$CT/stub.log")"
  render; sleep 2; s16="$(cat "$CT/sentinel/owner" 2>/dev/null)"; l16b="$(lines "$CT/stub.log")"; rm -f "$LK"
  rm -f "$CT/started" "$CT/release" "$CT/done"; mkdir "$LK" && echo tok-p > "$LK/owner"
  env TMPDIR="$TD" STUB_DIR="$CT" STUB_GATE=1 node "$SL" --refresh "$R" sup-1 tok-p > /dev/null 2>&1 & wp=$!
  PT="$CF.$wp.tok-p.tmp"; echo planted > "$PT"; waitfor "$CT/started" 10; touch "$CT/release"; wait "$wp"
  ok '[ "$o16a" = tok-new ] && [ -z "$c16a" ] && [ "$s16" = tok-s ] && [ "$l16b" = "$l16" ] && [ "$(cat "$PT" 2>/dev/null)" = planted ]' \
    "old worker cannot publish after losing the lock" "owner $o16a, cache $c16a, sentinel $s16, refreshes $l16/$l16b, planted $(cat "$PT" 2>/dev/null)"

  # 17 — a malformed cache is a miss: checking, and a refresh
  newcase 17; r17=""; n17=0; nm="$(( $(nows) * 1000 ))"
  bad17() {  # bad17 <cache json>
    n17=$((n17 + 1)); printf '%s\n' "$1" > "$CF"; render; local l0="$(lines "$CT/stub.log")"
    grep -q "grant ? checking" "$T/sl.txt" || r17="$r17 [$n17 text: $(txt)]"
    local i=0; while [ "$(lines "$CT/stub.log")" = "$l0" ] && [ "$(lines "$CT/stub.log")" -lt "$n17" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
    waitgone "$LK" 10; [ "$(lines "$CT/stub.log")" = "$n17" ] || r17="$r17 [$n17 no refresh]"; }
  bad17 '{"session_id":"sup-1","status":{"reason":"active","grant":{"standing":true,"scope":"x"}}}'
  bad17 "$(jq -nc --argjson s "$(mkst active "$(gt standing)")" --argjson at "$(( nm + 3600000 ))" '{at: $at, session_id: "sup-1", status: $s}')"
  bad17 "$(jq -nc --argjson s "$(mkst previous-session null '{"confirmed": true, "detail": "x"}')" --argjson at "$nm" '{at: $at, session_id: "sup-1", status: $s}')"
  bad17 "$(jq -nc --argjson s "$(mkst previous-session "$(gt standing)" '{"confirmed": "yes", "detail": "x"}')" --argjson at "$nm" '{at: $at, session_id: "sup-1", status: $s}')"
  bad17 "$(jq -nc --argjson s "$(mkst active "$(gt standing | jq -c '.teams = "a"')")" --argjson at "$nm" '{at: $at, session_id: "sup-1", status: $s}')"
  bad17 "$(jq -nc --argjson s "$(mkst active "$(gt +3600 | jq -c '.expires_at = "bad"')")" --argjson at "$nm" '{at: $at, session_id: "sup-1", status: $s}')"
  bad17 "$(jq -nc --argjson s "$(mkst expired "$(gt -600)" '{"detail": "x", "ended_at": "bad"}')" --argjson at "$nm" '{at: $at, session_id: "sup-1", status: $s}')"
  bad17 "$(jq -nc --argjson s "$(mkst expired "$(gt -600)" '{"detail": "x", "ended_at": "0"}')" --argjson at "$nm" '{at: $at, session_id: "sup-1", status: $s}')"
  bad17 "$(jq -nc --argjson s "$(mkst active "$(gt +3600 | jq -c '.scope = ""')")" --argjson at "$nm" '{at: $at, session_id: "sup-1", status: $s}')"
  ok '[ -z "$r17" ] && [ "$n17" = 9 ]' "malformed cache is a miss" "$r17"

  # 18 — an end on another local date shows that date
  newcase 18; E18=$(( $(nows) + 2 * 86400 )); X18="$(ends_of America/New_York "$E18")"
  cache_put "$(mkst active "$(gt "$E18")")" 1; render TZ=America/New_York
  ok 'grep -qF "ends $X18" "$T/sl.txt"' "ends shows the date past midnight" "want $X18; $(txt)"

  # 19 — the timeout kills the whole group, a TERM-proof descendant too
  newcase 19; render STUB_CHILD=1 STUB_SLEEP=60 DELEGATION_STATUS_TIMEOUT_S=2; waitfor "$CF" 15; waitgone "$LK" 10
  cp19="$(cat "$CT/child.pid" 2>/dev/null)"; i=0
  while [ -n "$cp19" ] && kill -0 "$cp19" 2>/dev/null && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
  ok '[ -n "$cp19" ] && ! kill -0 "$cp19" 2>/dev/null && [ "$(jq -r .status.reason "$CF" 2>/dev/null)" = unknown ]' \
    "hung status call leaves no process" "child $cp19; $(cat "$CF" 2>/dev/null)"

  # 20 — a previous-session alert whose grant has ended renders as expired
  newcase 20; r20=""
  e20=$(( $(nows) - 60 )); X20="$(ends_of "" "$e20")"
  for c20 in true false; do
    x20="{\"confirmed\": $c20, \"detail\": \"x\"}"; s20="$(mkst previous-session "$(gt "$e20")" "$x20")"; cache_put "$s20" 1; render
    grep -qF "grant questions expired $X20 · team all" "$T/sl.txt" && ! grep -qF "⚠" "$T/sl.txt" || r20="$r20 [$c20: $(txt)]"
  done
  ok '[ -z "$r20" ]' "expired previous-session alert turns to expired" "$r20"

  # #631 — an ended grant keeps its scope, end and teams; 24 h after it ended the line says no grant.
  newcase 21; e21=$(( $(nows) - 600 )); X21="$(ends_of "" "$e21")"
  cache_put "$(mkst expired "$(gt "$e21" '["alpha","beta"]' no-human-needed)" '{"detail": "x"}')" 1; render; t21a="$(txt)"
  cache_put "$(mkst expired "$(gt "$e21" '[]' no-human-needed)" '{"detail": "x"}')" 1; render; t21b="$(txt)"
  ok 'grep -qF "grant no-human-needed expired $X21 · team alpha,beta" <<<"$t21a" && grep -qF "grant no-human-needed expired $X21 · team all" <<<"$t21b"' \
    "expired names scope date and teams" "want $X21; $t21a / $t21b"

  # Two zones 12 h apart: an end 12 h ago is on the previous local date in exactly one of them.
  newcase 22; e22=$(( $(nows) - 43200 )); r22=""
  for st22 in expired paused true false; do
    case "$st22" in
      expired|paused) s22="$(mkst "$st22" "$(gt "$e22")" '{"detail": "x"}')" ;;
      *) s22="$(mkst previous-session "$(gt "$e22")" "{\"confirmed\": $st22, \"detail\": \"x\"}")" ;;
    esac
    m22=0
    for tz22 in Etc/UTC Etc/GMT-12; do
      w22="grant questions expired $(ends_of "$tz22" "$e22") · team all"
      cache_put "$s22" 1; render TZ="$tz22"
      grep -qF "$w22" "$T/sl.txt" || r22="$r22 [$st22 $tz22: want $w22; $(txt)]"
      ! grep -qE ' (Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec) ' <<<"$w22" || m22=$((m22 + 1))
    done
    [ "$m22" = 1 ] || r22="$r22 [$st22: $m22 dated texts]"
  done
  ok '[ -z "$r22" ]' "ended states dated in two zones" "$r22"

  newcase 23; r23=""
  for c23 in true false; do
    x23="{\"confirmed\": $c23, \"detail\": \"x\"}"  # a variable: Bash 3.2 brace-expands it inside "$( … )"
    cache_put "$(mkst previous-session "$(gt +3600 '["alpha"]' everything)" "$x23")" 1; render
    if [ "$c23" = true ]; then w23="⚠ grant everything ended with an earlier Supervisor session — type it again · team alpha"
    else w23="⚠ grant everything of an earlier Supervisor session is off here — type it again if wanted · team alpha"; fi
    grep -qF "$w23" "$T/sl.txt" || r23="$r23 [$c23: $(txt)]"
  done
  ok '[ -z "$r23" ]' "in-term previous-session alerts name scope and teams" "$r23"

  newcase 24; r24=""
  cache_put "$(mkst active "$(gt +7200 '[]' both)")" 1; render; grep -qF "grant Q&P · " "$T/sl.txt" || r24="$r24 [active: $(txt)]"
  cache_put "$(mkst expired "$(gt -600 '[]' both)" '{"detail": "x"}')" 1; render; grep -qF "grant Q&P expired " "$T/sl.txt" || r24="$r24 [expired: $(txt)]"
  cache_put "$(mkst previous-session "$(gt +3600 '[]' both)" '{"confirmed": true, "detail": "x"}')" 1; render
  grep -qF "⚠ grant Q&P ended with" "$T/sl.txt" || r24="$r24 [previous: $(txt)]"
  ok '[ -z "$r24" ] && ! grep -q "grant both" "$T/sl.txt"' "both shows as Q&P" "$r24"

  newcase 25; r25=""
  for w25 in questions permissions no-human-needed everything; do
    cache_put "$(mkst active "$(gt +7200 '[]' "$w25")")" 1; render; grep -qF "grant $w25 · " "$T/sl.txt" || r25="$r25 [active $w25: $(txt)]"
    cache_put "$(mkst expired "$(gt -600 '[]' "$w25")" '{"detail": "x"}')" 1; render; grep -qF "grant $w25 expired " "$T/sl.txt" || r25="$r25 [expired $w25: $(txt)]"
  done
  ok '[ -z "$r25" ]' "every scope word renders" "$r25"

  # One minute either side of the 24 h boundary (render reads the clock after the fixture).
  newcase 26; r26=""
  gone26() {  # gone26 <label> <status json> — the line says no grant and names no grant
    cache_put "$2" 1; render; grep -q "no grant" "$T/sl.txt" && ! grep -qE "grant (questions|revoked)" "$T/sl.txt" || r26="$r26 [$1: $(txt)]"; }
  gone26 expired "$(mkst expired "$(gt -86460)" '{"detail": "x"}')"
  gone26 active "$(mkst active "$(gt -86460)")"
  gone26 paused "$(mkst paused "$(gt -86460)" '{"detail": "x"}')"
  gone26 previous "$(mkst previous-session "$(gt -86460)" '{"confirmed": true, "detail": "x"}')"
  cache_put "$(mkst expired "$(gt -86340)" '{"detail": "x"}')" 1; render; grep -q "grant questions expired" "$T/sl.txt" || r26="$r26 [in 24 h: $(txt)]"
  cache_put "$(mkst active "$(gt +518400)")" 1; render; grep -q "left" "$T/sl.txt" || r26="$r26 [7 days: $(txt)]"
  x26="{\"detail\": \"x\", \"ended_at\": \"$(utc -90000)\"}"
  gone26 ended_at "$(mkst expired "$(gt -3600)" "$x26")"
  ok '[ -z "$r26" ]' "an ended grant leaves the line after 24 hours" "$r26"

  newcase 27; r27=""
  x27="{\"detail\": \"x\", \"ended_at\": \"$(utc -86460)\"}"
  cache_put "$(mkst revoked null "$x27")" 1; render
  grep -q "no grant" "$T/sl.txt" && ! grep -q "grant revoked" "$T/sl.txt" || r27="$r27 [a day: $(txt)]"
  x27="{\"detail\": \"x\", \"ended_at\": \"$(utc -3600)\"}"
  cache_put "$(mkst revoked null "$x27")" 1; render; grep -q "grant revoked" "$T/sl.txt" || r27="$r27 [an hour: $(txt)]"
  cache_put "$(mkst revoked null '{"detail": "x"}')" 1; render; grep -q "grant revoked" "$T/sl.txt" || r27="$r27 [no end: $(txt)]"
  ok '[ -z "$r27" ]' "revoked leaves the line 24 hours after the revoke" "$r27"

  newcase 28; cache_put "$(mkst expired null '{"detail": "x"}')" 1; render
  ok 'grep -qE "(^| · )grant expired · M$" "$T/sl.txt"' "an expired status with no grant renders bare" "$(txt)"

  # The real call: a 24 h grant revoked after 5 000 s, 26 h ago, read from a later Supervisor session.
  newcase 29; RROOT="$MAIN"; setreg sup-1; SUPT="$SUPD/sup-1.jsonl"; cp "$SUPT" "$T/sl29.bak"; hist sup-1; rm -f "$SUPD/sup-2.jsonl"
  say_sup "delegate questions for 24h team all"; DG grant; backdate -100000; say_sup "revoke delegation" -95000
  r29="$(tail -n 1 "$SUPT" | jq -r .timestamp)"
  jq --arg e "$(utc -3600)" '.expires_at = $e' "$MF" > "$T/mf.tmp" && cat "$T/mf.tmp" > "$MF"
  setreg sup-2; RSID=sup-2; CF29="$TD/claude-delegation-status-sup-2.json"; LK29="$TD/claude-delegation-status-sup-2.lock"
  render; waitfor "$CF29" 30; waitgone "$LK29" 10; render; t29="$(txt)"
  ok '[ "$(jq -r .status.reason "$CF29" 2>/dev/null)" = revoked ] && [ "$(jq -r .status.grant.session "$CF29" 2>/dev/null)" = previous ] && [ "$(jq -r .status.ended_at "$CF29" 2>/dev/null)" = "$r29" ] && grep -q "no grant" <<<"$t29" && ! grep -q "grant revoked" <<<"$t29" && ! grep -q expired <<<"$t29"' \
    "real early revoke shows no grant in a later session" "want $r29; $t29; cache $(cat "$CF29" 2>/dev/null)"
  cp "$T/sl29.bak" "$SUPT"; setreg sup-1; RSID=sup-1

  newcase 30; RROOT="$MAIN"; cp "$SUPT" "$T/sl30.bak"; hist sup-1
  say_sup "delegate questions for 24h team all" -100000; say_sup "revoke delegation" -90000
  render; waitfor "$CF" 30; waitgone "$LK" 10; render; t30="$(txt)"
  ok 'grep -q "no grant" <<<"$t30" && ! grep -q "grant revoked" <<<"$t30"' "real revoke a day old shows no grant" "$t30; cache $(cat "$CF" 2>/dev/null)"
  cp "$T/sl30.bak" "$SUPT"
fi

if [ "$fail" = 0 ] && [ "$passed" -gt 0 ]; then
  echo "delegate-status-test: OK ($n checks)"
else
  echo "delegate-status-test: FAIL ($passed of $n checks passed)"; exit 1
fi
