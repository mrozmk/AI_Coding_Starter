#!/usr/bin/env bash
# Is the Operator's /delegate grant in force? (#616) — one JSON line for the status line and for
# the Supervisor, from the same authority team-delegate.sh show reads: the governing instruction of
# the registered Supervisor session's history (mandate_governing) and the verified record
# (mandate_verified). Reads only — safe to poll: no file, marker, lock or ledger is written, and
# team-delegate.sh (whose top level writes the overlap scope marker) is never sourced.
# Usage: bash .claude/lib/team-delegate-status.sh
#   reason — active: the grant in force (mandate_verified, its uuid the governing row's);
#     paused: the governing line is a grant in its term that no usable record names (paused, or
#     grant not yet run); expired: its term ended (session "previous" for the record of an
#     earlier Supervisor session); revoked: any other governing instruction (`revoke delegation`),
#     here or in the earlier session's history; previous-session: no instruction here, and a
#     usable record of an earlier Supervisor session, not expired — confirmed true when that
#     session's history (under the current profile) still holds it as its governing row, false
#     when that history is not found or does not read whole; none: a readable history with no
#     instruction and no such record; unknown: anything that cannot be read — a history that does
#     not read whole, a profile or library that does not resolve, a registration or history that
#     changed during the read, an end that cannot be computed. Never `none` for an unreadable read.
#   keys — reason, at, session_id (the registered one); grant {id, form (grant|standing|mandate),
#     what, scope, teams ([] = all), standing, granted_at, expires_at, expires_local, session_id,
#     session (current|previous)} for active, paused, expired, previous-session and a revoke in the
#     earlier session; confirmed (previous-session only); detail (every reason but active);
#     ended_at (#631; expired: the grant's end; revoked: the end of the last grant before the first
#     cancel after it — its term or that cancel, whichever came first; absent when it cannot be read).
#   The revoke end and an earlier session's answer are read history first: the record's session,
#     the Supervisor sessions of the last 8 days (registry/Supervisor.sessions.jsonl, at most 10)
#     and the current one, so a revoke typed in an intervening session is seen and a repeated or
#     later revoke never moves the end.
# Exit 0 whenever a reason is printed (unknown too) · 2 usage, no git checkout, a team clone
# (message on stderr, nothing on stdout).
set -uo pipefail

case "${1:-}" in
  "") [ $# -eq 0 ] || { echo "usage: bash .claude/lib/team-delegate-status.sh" >&2; exit 2; } ;;
  -h|--help) sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2 ;;
  *) echo "usage: bash .claude/lib/team-delegate-status.sh" >&2; exit 2 ;;
esac
MAIN="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "error: not inside a git checkout" >&2; exit 2; }
[ ! -f "$MAIN/.agents/team/team.json" ] || { echo "error: team clone — the delegation lives in the main checkout" >&2; exit 2; }

# The registration, read once before anything else and compared again before printing.
REGF="$MAIN/.agents/team/registry/Supervisor.json"
REG0="$(cat "$REGF" 2>/dev/null)" || REG0=""
SID="$(printf '%s' "$REG0" | jq -r '.session_id // empty' 2>/dev/null)" || SID=""
RCWD="$(printf '%s' "$REG0" | jq -r '.cwd // empty' 2>/dev/null)" || RCWD=""
[ -n "$RCWD" ] || RCWD="$MAIN"

# The grant object of the output, from a derived row or a record ($s: current | previous).
GOBJ='def gobj($s): {id, form: (if .form == "grant" then "grant" elif .standing == true then "standing" else "mandate" end),
  what: (.what // null), scope: (.what // ((.classes // []) | join(","))), teams: (.teams // []),
  standing: (.expires_at == null), granted_at, expires_at,
  expires_local: (if .expires_at == null then null else (.expires_at | fromdateiso8601 | strflocaltime("%Y-%m-%d %H:%M %Z")) end),
  session_id, session: $s};'

# emit <reason> <detail> [<grant json> <session: current|previous> [<confirmed: true|false>]
# [<ended_at>]] — prints the one line and exits 0; "" for an unused slot. ended_at is kept only in
# the ISO form and only for a final expired or revoked. Needs jq only, so it also answers when a
# library is missing.
emit() {
  local r="$1" d="$2" g="${3:-null}" s="${4:-current}" c="${5:-}" ea="${6:-}" reg1 out
  reg1="$(cat "$REGF" 2>/dev/null)" || reg1=""
  if [ "$reg1" != "$REG0" ]; then
    r=unknown; d="the Supervisor session changed during the read"; g=null; c=""
  fi
  [[ "$ea" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] && { [ "$r" = expired ] || [ "$r" = revoked ]; } || ea=""
  out="$(jq -cn --arg r "$r" --arg d "$d" --arg sid "$SID" --arg s "$s" --arg c "$c" --arg ea "$ea" --argjson g "$g" "$GOBJ"'
    {reason: $r, at: (now | floor | todateiso8601), session_id: $sid}
    + (if $g != null then {grant: ($g | gobj($s))} else {} end)
    + (if $r == "previous-session" then {confirmed: ($c == "true")} else {} end)
    + (if $d != "" then {detail: $d} else {} end)
    + (if $ea != "" then {ended_at: $ea} else {} end)' 2>/dev/null)" \
    || out="$(jq -cn --arg sid "$SID" '{reason: "unknown", at: (now | floor | todateiso8601), session_id: $sid,
         detail: "the grant record cannot be read"}' 2>/dev/null)" \
    || out='{"reason":"unknown","detail":"the grant record cannot be read"}'
  printf '%s\n' "$out"
  exit 0
}

LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
{ . "$LIB/team-lib.sh" && . "$LIB/team-lead-lib.sh" && . "$LIB/team-evidence.sh" && . "$LIB/team-mandate.sh"; } 2>/dev/null \
  || emit unknown "a team library is missing (team-lib.sh, team-lead-lib.sh, team-evidence.sh or team-mandate.sh)"
MF="$(mandate_file "$MAIN")"
# mandate_transcript's rc 1 covers a missing transcript and an unresolvable profile alike: resolve
# the profile here, so the two answer differently.
CFG="$(team_supervisor_home "$MAIN" 2>/dev/null)" || emit unknown "the Supervisor's Claude profile cannot be resolved"

# rec_ok — mandate.json is a usable record: a regular file, no symlink, a JSON object.
rec_ok() { [ -f "$MF" ] && [ ! -L "$MF" ] && jq -e 'type == "object"' "$MF" >/dev/null 2>&1; }

SESSF="$MAIN/.agents/team/registry/Supervisor.sessions.jsonl"

# chain_sessions — the Supervisor sessions whose histories the revoke end is read from, in order,
# each once: the record's session, the sessions of the last 8 days (a term is at most 7 days, plus
# the 24 h the status line shows an ended grant; the last 10), the registered one. A missing,
# symlinked or unreadable session list adds none.
chain_sessions() {
  {
    ! rec_ok || jq -r '.session_id // empty | strings' "$MF" 2>/dev/null
    if [ -f "$SESSF" ] && [ ! -L "$SESSF" ] && [ -r "$SESSF" ]; then
      jq -rR --argjson since "$(( $(date +%s) - 8 * 86400 ))" '(try fromjson catch null) | select(type == "object")
        | select((try ((.at // "") | fromdateiso8601) catch 0) >= $since) | .session_id // empty | strings' "$SESSF" 2>/dev/null \
        | tail -n 10
    fi
    printf '%s\n' "$SID"
  } | grep -E '^[A-Za-z0-9_-]{1,64}$' | awk '!seen[$0]++'
}

# load_chain — CHAIN: every mandate instruction of those histories, one {uuid, ts, m, sid} row per
# line, ordered by time (stable). A history that does not read whole is skipped, never half-read.
CHAIN=""; CHAIN_LOADED=""
load_chain() {
  local id t rows row out=""
  [ -z "$CHAIN_LOADED" ] || return 0
  CHAIN_LOADED=1
  while IFS= read -r id; do
    t="$(team_role_transcript "$RCWD" "$id" "$CFG")"
    [ -f "$t" ] || continue
    rows="$(mandate_instructions "$MAIN" "$t" 2>/dev/null)" || continue
    while IFS= read -r row; do
      [ -n "$row" ] || continue
      case " $(mandate_switches "$(jq -r .m <<<"$row")") " in *" mandate "*) ;; *) continue ;; esac
      out="$out$(jq -c --arg s "$id" '. + {sid: $s}' <<<"$row")"$'\n'
    done <<<"$rows"
  done < <(chain_sessions)
  CHAIN="$(printf '%s' "$out" | jq -sc 'sort_by(.ts) | .[]' 2>/dev/null)" || CHAIN=""
}

# chain_end [<record end epoch> <record uuid>] — the end of the last grant line of the chain: the
# first cancel after it, or its term when that came first; with no grant line, the first cancel.
# The record's end bounds it too when the record names that grant line. Prints an ISO time or
# nothing.
chain_end() {
  local row m p h rows=""
  load_chain
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    m="$(jq -r .m <<<"$row")"; h=""
    if delegate_parse "$m" >/dev/null; then h=standing
    elif p="$(grant_parse "$m")"; then h="$(cut -f2 <<<"$p")"
    elif p="$(mandate_parse "$m")"; then h="$(cut -f2 <<<"$p")"
    fi
    rows="$rows$(jq -c --arg h "$h" '{ts, uuid, h: $h}' <<<"$row")"$'\n'
  done <<<"$CHAIN"
  printf '%s' "$rows" | jq -rs --arg ce "${1:-}" --arg cu "${2:-}" "$GRANT_JQ"'. as $r
    | ([range(0; length) | select($r[.].h != "")] | last) as $g
    | (if $g == null then [$r[] | select(.h == "")][0] else [$r[$g + 1:][] | select(.h == "")][0] end) as $c
    | select($c != null)
    | [($c.ts | fromdateiso8601),
       (if $g != null and $r[$g].h != "standing" then grant_expiry($r[$g].ts; $r[$g].h) else empty end),
       (if $g != null and $ce != "" and $r[$g].uuid == $cu then ($ce | tonumber) else empty end)]
    | min | floor | todateiso8601' 2>/dev/null \
    | grep -E '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' | head -n 1
}

# prev_branch — the record of an earlier Supervisor session, checked first against the sessions
# after it (an intervening one or this one), then against its own history. Emits, or returns 1
# when no such record qualifies.
prev_branch() {
  local rec osid uuid e ea ga g w ot og past=""
  rec_ok || return 1
  rec="$(cat "$MF" 2>/dev/null)" || return 1
  printf '%s' "$rec" | jq -e --arg sid "$SID" "$GRANT_JQ"'session_bound and (.paused // false) != true
    and ((.session_id // "") | length > 0) and .session_id != $sid and ((.uuid // "") | length > 0)' >/dev/null 2>&1 || return 1
  osid="$(printf '%s' "$rec" | jq -r .session_id)"; uuid="$(printf '%s' "$rec" | jq -r .uuid)"
  e="$(printf '%s' "$rec" | jq -r 'if .expires_at == null then "standing"
    else (try (.expires_at | fromdateiso8601 | floor | tostring) catch "bad") end' 2>/dev/null)" || e=bad
  if [ "$e" != standing ]; then
    [[ "$e" =~ ^[0-9]+$ ]] || emit unknown "the grant record's end cannot be read"
    [ "$e" -gt "$(date +%s)" ] || past=1
  fi
  ea="$(printf '%s' "$rec" | jq -r '.expires_at // empty | strings' 2>/dev/null)"
  ga="$(printf '%s' "$rec" | jq -r '.granted_at // "" | strings' 2>/dev/null)"
  load_chain
  g="$(printf '%s' "$CHAIN" | jq -c --arg ga "$ga" --arg o "$osid" 'select(.ts >= $ga and .sid != $o)' 2>/dev/null | tail -n 1)"
  if [ -n "$g" ]; then
    w="$(jq -r '.m // ""' <<<"$g")"
    if ! { delegate_parse "$w" >/dev/null || grant_parse "$w" >/dev/null || mandate_parse "$w" >/dev/null; }; then
      emit revoked "a later Supervisor session revoked it" "$rec" previous "" "$(chain_end "${e#standing}" "$uuid")"
    fi
    [ "$(jq -r '.uuid // ""' <<<"$g")" = "$uuid" ] || emit none "a later Supervisor session typed another grant"
  fi
  ot="$(team_role_transcript "$RCWD" "$osid" "$CFG")"
  if [ -f "$ot" ] && og="$(mandate_governing "$MAIN" mandate "$ot" 2>/dev/null)"; then
    [ -n "$og" ] || emit none "the earlier session's grant was replaced there"
    if [ "$(printf '%s' "$og" | jq -r '.uuid // ""')" = "$uuid" ]; then
      [ -z "$past" ] || emit expired "the grant of the earlier Supervisor session $osid has ended" "$rec" previous "" "$ea"
      emit previous-session "the grant ended with the earlier Supervisor session $osid" "$rec" previous true
    fi
    w="$(printf '%s' "$og" | jq -r '.m // ""')"
    delegate_parse "$w" >/dev/null || grant_parse "$w" >/dev/null || mandate_parse "$w" >/dev/null \
      || emit revoked "the earlier session's grant was revoked there: $(printf '%s' "$w" | head -n 1 | cut -c1-80)" "$rec" previous "" "$(chain_end)"
    emit none "the earlier session's grant was replaced there"
  fi
  [ -z "$past" ] || emit expired "the grant of the earlier Supervisor session $osid has ended" "$rec" previous "" "$ea"
  emit previous-session "the grant of the earlier Supervisor session $osid is off here — its history is not found or does not read whole" "$rec" previous false
}

[ -n "$SID" ] || emit none "no Supervisor session is registered"
T="$(team_role_transcript "$RCWD" "$SID" "$CFG")"
[ -f "$T" ] || { prev_branch || emit unknown "the Supervisor session's history cannot be located"; }

# Verify first, govern last: no answer is classified without the final whole read.
V="$(mandate_verified "$MAIN" 2>/dev/null)"; VRC=$?
GOV="$(mandate_governing "$MAIN" mandate "$T" 2>/dev/null)" || emit unknown "the Supervisor session's history cannot be read whole"
if [ "$VRC" = 0 ]; then
  [ -z "$GOV" ] || [ "$(printf '%s' "$GOV" | jq -r '.uuid // ""')" != "$(printf '%s' "$V" | jq -r '.uuid // ""')" ] \
    || emit active "" "$V" current
  emit unknown "the history changed during the read"
fi
[ -n "$GOV" ] || { prev_branch || emit none "no grant in the Supervisor session's history"; }

W="$(printf '%s' "$GOV" | jq -r '.m // ""')"; TS="$(printf '%s' "$GOV" | jq -r '.ts // ""')"; U="$(printf '%s' "$GOV" | jq -r '.uuid // ""')"
FORM=""; WHAT=""; CLS=""; TM=""; H=""
if P="$(delegate_parse "$W")"; then
  FORM=standing; H=standing; TM=all
  CLS="$(printf '%s\n' "$P" | tr ',' '\n' | grep -vx clearance | paste -sd, -)"
elif P="$(grant_parse "$W")"; then
  FORM=grant; WHAT="$(printf '%s\n' "$P" | cut -f1)"; H="$(printf '%s\n' "$P" | cut -f2)"; TM="$(printf '%s\n' "$P" | cut -f3)"
elif P="$(mandate_parse "$W")"; then
  FORM=mandate; CLS="$(printf '%s\n' "$P" | cut -f1)"; H="$(printf '%s\n' "$P" | cut -f2)"; TM="$(printf '%s\n' "$P" | cut -f3)"
else
  # The record's end bounds the revoke end only when the record names the chain's last grant line.
  RE=""; RU=""
  if rec_ok; then
    RE="$(jq -r 'try (.expires_at // empty | fromdateiso8601 | floor | tostring) catch empty' "$MF" 2>/dev/null)" || RE=""
    RU="$(jq -r '.uuid // empty | strings' "$MF" 2>/dev/null)" || RU=""
  fi
  emit revoked "$(printf '%s' "$W" | head -n 1 | cut -c1-80)" "" "" "" "$(chain_end "$RE" "$RU")"
fi
E="$(jq -nr --arg ts "$TS" --arg h "$H" "$GRANT_JQ"'try (if $h == "standing" then "standing"
  else (grant_expiry($ts; $h) | floor | tostring) end) catch "bad"' 2>/dev/null)" || E=bad
[ "$E" = standing ] || [[ "$E" =~ ^[0-9]+$ ]] || emit unknown "the grant's end cannot be computed"
OBJ="$(jq -cn --arg u "$U" --arg sid "$SID" --arg ts "$TS" --arg e "$E" --arg f "$FORM" --arg w "$WHAT" \
  --arg c "$CLS" --arg t "$TM" '{id: ("m-" + $u), uuid: $u, session_id: $sid, granted_at: $ts, form: $f,
    standing: ($e == "standing"), expires_at: (if $e == "standing" then null else ($e | tonumber | todateiso8601) end),
    teams: (if $t == "" or $t == "all" then [] else ($t | split(",")) end)}
  + (if $w != "" then {what: $w} else {classes: ($c | split(",") | map(select(. != "")))} end)' 2>/dev/null)" \
  || emit unknown "the grant cannot be read"
[ "$E" = standing ] || [ "$E" -gt "$(date +%s)" ] \
  || emit expired "the grant's term ended" "$OBJ" current "" "$(jq -nr --arg e "$E" '$e | tonumber | todateiso8601' 2>/dev/null)"
if rec_ok && [ "$(jq -r '.id // ""' "$MF" 2>/dev/null)" = "m-$U" ] && jq -e '(.paused // false) != true' "$MF" >/dev/null 2>&1; then
  emit unknown "the record matches but verification failed"
fi
emit paused "not recorded (paused, or grant not yet run)" "$OBJ" current
