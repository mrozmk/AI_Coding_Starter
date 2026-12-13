#!/usr/bin/env bash
# The Operator's mandate to the Supervisor: which classes of which teams' pending decisions the
# Supervisor may answer as a delegate, and until when.
# Usage: bash .claude/lib/team-mandate.sh grant | show | pause | answers
#        bash .claude/lib/team-mandate.sh covers <class> <team> <run>
#   The mandate IS the Operator's typed message in the registered Supervisor window — the whole
#   message, exactly:
#       mandate <class>[,<class>…] for <N>h|<N>d team <name>[,<name>…]
#   (any case; at most 7 days; only trailing whitespace or one final period may follow — a
#   qualifier, a condition or any other word refuses, nothing is silently dropped). Classes:
#   no-rule, lead-unsure — a question the TeamLead escalated because no rule answers it or it will
#   not decide. An operator-tier request (settings, production ask, delete, a hard egress class), a
#   deny rule and anything else are never delegable; an operator-tier permission whose only cause
#   is an ask-kind egress the clearance checker does not call hard is (#323 T3). Each named team is
#   covered for the run it is on when
#   the message is typed; its next run is not.
#   The standing form (#421) — the whole message, exactly:
#       delegate standing <scope>[,<scope>…]
#   (scopes no-rule, lead-unsure, clearance; same whole-message rule) — covers its mandate
#   classes on every anchored team's active run of this machine, runs started after it included,
#   while the registered Supervisor session that holds it is alive; never a run its anchor records
#   closed or its clone marks finalized. It has no expiry and binds no run; it ends with
#   `revoke delegation` (both switches), `revoke mandate` (this part), a later instruction
#   governing the mandate, or a new Supervisor session. Its `clearance` scope is the clearance
#   switch's (team-clearance.sh).
#   The /delegate line (#437) — the whole message, exactly:
#       delegate <questions|permissions|both|everything> for <N>h|<N>d team <all|name[,name…]>
#       delegate <questions|permissions|both|everything> standing team <all|name[,name…]>
#   (same whole-message rule; at most 7 days; `all` only alone) governs both switches. Its mandate
#   part covers classes no-rule and lead-unsure for the kinds its what names — questions:
#   question, plan, text (a stop) and unbound (a decision bound to no ask: an open item);
#   permissions: permission (a lead-tier ask); both: all five — on the active run of each team it
#   names (all: every anchored team of this machine), runs started after it included, while the
#   registered Supervisor session that holds it is alive and before its expiry. everything (#517)
#   is both plus the class operator — every decision a TeamLead opens with no lead-tier class
#   (an operator-tier ask the checker allows a human to approve, a human-only escalation, a plan
#   gate, an abandon decision, an attention item, control options), never a batch; only this
#   line names that class, and under it every delegated reply is the decision's recommendation.
#   Its active run may be the pre-mode run of a new lead session (mandate_anchor_run). Its
#   clearance part (permissions, both, everything, no-human-needed) is team-clearance.sh's. The
#   Supervisor records it with team-delegate.sh grant; `grant` here refuses it (exit 7).
#   no-human-needed (#578, timed only — `standing` refuses) is everything plus the classes batch,
#   merge-policy and no-tool; under it any reply the decision's parser takes is accepted, a
#   handback refuses but --unreachable, and every decision and not-done item goes to the run's
#   ledger <main>/.agents/team/delegated/<team>-<run>.ledger.jsonl (mandate_ledger_append).
#   #584: it also lists class overlap (a ready run's overlap decision), covered only by a line
#   typed after the scope marker <main>/.agents/team/delegated/overlap-scope.since (written once by
#   the first team-delegate.sh run of that version) — a grant typed before it keeps the overlap
#   decision with the Operator; its answer is acted on only after mandate_overlap_verified.
#   One ordered pass over all three families (mandate, clearance, delegat) decides, per switch:
#   the latest instruction governing the mandate wins — a later `mandate …` or `delegate standing`
#   with a mandate class replaces an earlier one, the typed message `revoke mandate` or
#   `revoke delegation` cancels it for good, and any other message that starts with `mandate`,
#   `revoke mandate`, `delegate` or `revoke delegat` that is no grant cancels it too (an unclear
#   instruction grants nothing). A replaced Supervisor session, or a history that cannot be read
#   whole (a read error, any record that does not parse or is cut), means no mandate — never the
#   last grant that did read.
#   grant: reads that governing message, binds each team to its current run (an absent run
#   refuses; a standing grant binds none and leaves no marker), shows the result and writes <main>/.agents/team/mandate.json (git-ignored, mode
#   600, never in a clone). That file is the local record and a cache: every use of the mandate
#   derives it again from the transcript and needs the file to name the same message. The run id
#   shown is the binding: the mandate covers that exact run while it is the team's active one.
#   grant also leaves a marker per bound run (delegated/<team>-<run>.mandated): for the rest of
#   that run an Operator answer needs positive human evidence, whatever becomes of the mandate.
#   show: the mandate in force, or why there is none (a standing record of an ended Supervisor
#   session is named: the Operator types it again). pause: removes the file — reversible (grant
#   records the same message again); the durable cancel is the Operator's typed `revoke mandate`.
#   covers: exit 0 and the mandate id when the mandate in force names that class and is bound to
#   exactly that run of the team, else 1.
#   answers: every answer the Supervisor gave as a delegate (<main>/.agents/team/delegated/).
# Sourced by team-lead.sh, the runner, team-answer.sh and team-ask-hook.sh (after team-lib.sh and
# team-lead-lib.sh) for mandate_verified, mandate_covers and mandate_ask_class; by team-verdict.sh
# from the main checkout for mandate_control_verified (a control verdict on a class-operator answer).
# Exit 0 ok · 1 no mandate / not covered · 2 usage · 4 state · 7 the Operator's binding is missing
# Limit: the same-account model (.agents/reference/roles/supervisor.md → Mandate).
MANDATE_CLASSES="no-rule lead-unsure"
DELEGATE_SCOPES="$MANDATE_CLASSES clearance"
# jq defs shared by the readers of a mandate or clearance record (#437): a record bound to the
# registered Supervisor session (standing, or the /delegate line), a team it names (none named:
# every team), its term, its teams and its name as shown; and, from grant_parse's fields, the line's expiry
# (epoch seconds, null when standing), its team list and the record core both switches derive
# from it (empty once expired).
GRANT_JQ='def session_bound: .standing == true or .form == "grant";
def grant_expiry($ts; $h): if $h == "standing" then null else ($ts | fromdateiso8601) + ($h | tonumber) * 3600 end;
def grant_teams($t): if $t == "all" then [] else ($t | split(",")) end;
def grant_core($r; $s; $h; $t): grant_expiry($r.ts; $h) as $e | select($e == null or $e > now)
  | {uuid: $r.uuid, session_id: $s, form: "grant", standing: ($h == "standing"), teams: grant_teams($t),
     granted_at: $r.ts, expires_at: (if $e == null then null else ($e | todateiso8601) end), words: $r.m};
def names_team($t): (.teams // []) | length == 0 or ($t != "" and index($t) != null);
def term: if .expires_at == null then "standing" else "until \(.expires_at)" end;
def team_names: if ((.teams // []) | length) == 0 then "all" else (.teams | join(",")) end;
def grant_name: if .form == "grant" and .expires_at != null then "the timed /delegate grant \(.id) (\(term))"
  elif .form == "grant" then "the standing /delegate grant \(.id)" else "the standing delegation \(.id)" end;
'
MANDATE_MAX_HOURS=168
MANDATE_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

mandate_file() { printf '%s/.agents/team/mandate.json' "$1"; }

# mandate_parse <message> → "<classes>\t<hours>\t<teams>" (comma lists, sorted); rc 1 unless the
# WHOLE message, trimmed, is the grant phrase — a known class list, a term within the cap, a team
# list, at most one final period.
mandate_parse() {
  local lt re c hours
  case "$1" in *$'\n'*) return 1 ;; esac
  lt="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
  lt="${lt#"${lt%%[![:space:]]*}"}"; lt="${lt%"${lt##*[![:space:]]}"}"
  re='^mandate[[:space:]]+([a-z-]+(,[a-z-]+)*)[[:space:]]+for[[:space:]]+([1-9][0-9]{0,3})(h|d)[[:space:]]+team[[:space:]]+([a-z0-9-]+(,[a-z0-9-]+)*)\.?$'
  [[ "$lt" =~ $re ]] || return 1
  local list="${BASH_REMATCH[1]}" n="${BASH_REMATCH[3]}" unit="${BASH_REMATCH[4]}" teams="${BASH_REMATCH[5]}"
  hours="$n"; [ "$unit" = h ] || hours=$(( n * 24 ))
  [ "$hours" -le "$MANDATE_MAX_HOURS" ] || return 1
  for c in ${list//,/ }; do
    case " $MANDATE_CLASSES " in *" $c "*) ;; *) return 1 ;; esac
  done
  printf '%s\t%s\t%s\n' "$(printf '%s\n' ${list//,/ } | sort -u | paste -sd, -)" "$hours" \
    "$(printf '%s\n' ${teams//,/ } | sort -u | paste -sd, -)"
}

# delegate_parse <message> → "<scopes>" (comma list, sorted); rc 1 unless the WHOLE message,
# trimmed, is `delegate standing <scope>[,<scope>…]` with known scopes and at most one final period.
delegate_parse() {
  local lt re s list
  case "$1" in *$'\n'*) return 1 ;; esac
  lt="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
  lt="${lt#"${lt%%[![:space:]]*}"}"; lt="${lt%"${lt##*[![:space:]]}"}"
  re='^delegate[[:space:]]+standing[[:space:]]+([a-z-]+(,[a-z-]+)*)\.?$'
  [[ "$lt" =~ $re ]] || return 1
  list="${BASH_REMATCH[1]}"
  for s in ${list//,/ }; do
    case " $DELEGATE_SCOPES " in *" $s "*) ;; *) return 1 ;; esac
  done
  printf '%s\n' "$(printf '%s\n' ${list//,/ } | sort -u | paste -sd, -)"
}

# grant_parse <message> → "<what>\t<hours|standing>\t<all|teams>" (teams a sorted comma list); rc 1
# unless the WHOLE message, trimmed, is the /delegate line (#437): a known what, a term within the
# cap or `standing`, `team all` or a team list without `all`, at most one final period.
grant_parse() {
  local lt re n unit hours teams t
  case "$1" in *$'\n'*) return 1 ;; esac
  lt="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
  lt="${lt#"${lt%%[![:space:]]*}"}"; lt="${lt%"${lt##*[![:space:]]}"}"
  re='^delegate[[:space:]]+(questions|permissions|both|everything|no-human-needed)[[:space:]]+(for[[:space:]]+([1-9][0-9]{0,3})(h|d)|standing)[[:space:]]+team[[:space:]]+(all|[a-z0-9-]+(,[a-z0-9-]+)*)\.?$'
  [[ "$lt" =~ $re ]] || return 1
  n="${BASH_REMATCH[3]}"; unit="${BASH_REMATCH[4]}"; teams="${BASH_REMATCH[5]}"
  # no-human-needed (#578) is time-bound only.
  [ "${BASH_REMATCH[1]}" != no-human-needed ] || [ -n "$n" ] || return 1
  hours=standing
  if [ -n "$n" ]; then
    hours="$n"; [ "$unit" = h ] || hours=$(( n * 24 ))
    [ "$hours" -le "$MANDATE_MAX_HOURS" ] || return 1
  fi
  if [ "$teams" != all ]; then
    for t in ${teams//,/ }; do [ "$t" != all ] || return 1; done
    teams="$(printf '%s\n' ${teams//,/ } | sort -u | paste -sd, -)"
  fi
  printf '%s\t%s\t%s\n' "${BASH_REMATCH[1]}" "$hours" "$teams"
}

# grant_kinds <what> → the decision kinds the line's mandate part covers (comma list).
grant_kinds() {
  case "$1" in
    questions) echo question,plan,text,unbound ;;
    permissions) echo permission ;;
    both|everything|no-human-needed) echo question,plan,text,unbound,permission ;;
  esac
}

# mandate_instruction <message> [<word>] → 0 when the message is an instruction about the mandate
# (or the <word> switch, e.g. `clearance`) at all — it starts with `<word>` or `revoke <word>` —,
# whether or not it is a valid grant.
mandate_instruction() {
  local lt w="${2:-mandate}"
  lt="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"; lt="${lt#"${lt%%[![:space:]]*}"}"
  case "$lt" in "$w"|"$w"[[:space:]]*|"revoke $w"*) return 0 ;; esac
  return 1
}

# mandate_switches <message> → which switch(es) an instruction governs: `mandate`, `clearance`,
# `mandate clearance` or nothing. `revoke delegat…`, a /delegate line (grant_parse: its what decides
# each part, `questions` turns clearance off) and a `delegate…` message that is no valid grant
# govern both; a valid `delegate standing` governs the switch its scopes name.
mandate_switches() {
  local lt p out=""
  lt="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"; lt="${lt#"${lt%%[![:space:]]*}"}"
  case "$lt" in
    "revoke delegat"*) echo "mandate clearance" ;;
    delegate*)
      if p="$(delegate_parse "$1")"; then
        # Scopes are known and unique: anything beside `clearance` is a mandate class.
        [ "$p" = clearance ] || out=mandate
        case ",$p," in *,clearance,*) out="${out:+$out }clearance" ;; esac
        [ -z "$out" ] || echo "$out"
      else echo "mandate clearance"; fi ;;  # the /delegate line and anything unclear: both
    *) if mandate_instruction "$1" mandate; then echo mandate
       elif mandate_instruction "$1" clearance; then echo clearance; fi ;;
  esac
}

# mandate_run_start <run id> → the run's start as ISO UTC, from <team>-<YYYYMMDD>-<HHMMSS>; rc 1
# for an id without it (the run cannot be bound to a grant).
mandate_run_start() {
  [[ "$1" =~ -([0-9]{4})([0-9]{2})([0-9]{2})-([0-9]{2})([0-9]{2})([0-9]{2})$ ]] || return 1
  printf '%s-%s-%sT%s:%s:%sZ\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" \
    "${BASH_REMATCH[4]}" "${BASH_REMATCH[5]}" "${BASH_REMATCH[6]}"
}

# mandate_transcript <main> → the path of the registered Supervisor session's transcript: the
# registration (<main>/.agents/team/registry/Supervisor.json) and the declared Claude profile.
# rc 1 (reason on stderr): a clone, no registered session, no profile, no transcript; rc 3: a
# library not loaded.
mandate_transcript() {
  local sid cwd cfg t
  command -v team_evidence_machine_line >/dev/null 2>&1 || . "$MANDATE_LIB/team-evidence.sh" 2>/dev/null || true
  command -v team_supervisor_home >/dev/null 2>&1 && command -v team_role_transcript >/dev/null 2>&1 \
    && command -v team_evidence_machine_line >/dev/null 2>&1 \
    || { echo "team-lib.sh, team-lead-lib.sh or team-evidence.sh not loaded" >&2; return 3; }
  [ ! -f "$1/.agents/team/team.json" ] || { echo "a team clone holds no mandate" >&2; return 1; }
  sid="$(jq -r '.session_id // empty' "$1/.agents/team/registry/Supervisor.json" 2>/dev/null || true)"
  cwd="$(jq -r '.cwd // empty' "$1/.agents/team/registry/Supervisor.json" 2>/dev/null || true)"; cwd="${cwd:-$1}"
  [ -n "$sid" ] || { echo "no Supervisor session is registered" >&2; return 1; }
  cfg="$(team_supervisor_home "$1")" || { echo "the Supervisor's Claude profile cannot be resolved" >&2; return 1; }
  t="$(team_role_transcript "$cwd" "$sid" "$cfg")"
  [ -f "$t" ] || { echo "the registered Supervisor session has no transcript" >&2; return 1; }
  printf '%s\n' "$t"
}

# mandate_read <transcript> [<regex>] → the typed user messages naming it (default `mandate`;
# mandate_instructions reads `mandate|clearance|delegat`), one {uuid, ts, m} row per line; rc 1 unless the
# WHOLE transcript reads: every record parses (one value out per line in — a cut record, lines run
# together or a blank line change the count) and the last one ends its line. Every record is
# validated before any message is looked at.
mandate_read() {
  local out lines w="${2:-mandate}"
  [ -r "$1" ] || return 1
  [ -s "$1" ] || return 0
  [ -z "$(tail -c 1 "$1" 2>/dev/null)" ] || return 1
  lines="$(wc -l < "$1")" || return 1
  out="$(jq -c --arg w "$w" 'if type == "object" and .type == "user" and ((.isMeta // false) | not)
      and ((.toolUseResult // null) == null)
    then {uuid: (.uuid // "" | tostring), ts: ((.timestamp // "" | tostring) | sub("\\.[0-9]+Z$"; "Z")),
       m: (.message.content | if type == "string" then . elif type == "array"
         then (map(select(type == "object" and .type == "text") | .text | tostring) | join(" ")) else "" end)}
      | if (.m | test($w; "i")) then . else 0 end
    else 0 end' "$1" 2>/dev/null)" || return 1
  [ "$(printf '%s\n' "$out" | wc -l)" -eq "$lines" ] || return 1
  printf '%s\n' "$out" | grep -v '^0$' || true
}

# mandate_session_start <transcript> → the time of the session's first record (seconds, Z); rc 1
# when none can be read.
mandate_session_start() {
  local s
  s="$(head -n 40 "$1" 2>/dev/null | jq -r 'select(type == "object") | .timestamp // empty | tostring' 2>/dev/null | head -n 1)"
  [[ "$s" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2} ]] || return 1
  printf '%sZ\n' "${BASH_REMATCH[0]}"
}

# mandate_instructions <main> [<transcript>] → every instruction of the three families (mandate,
# clearance, delegat — a message mandate_switches names a switch for) the Operator typed in the
# registered Supervisor session, one compact JSON row {uuid, ts, m} per line, in transcript order. The
# transcript comes from the registration (<main>/.agents/team/registry/Supervisor.json) and the
# declared Claude profile — never from mandate.json. Typed user messages only (no machine line: a
# doorbell, runner, [peer] or <hc from=…> line). rc 1 (reason on stderr): no registered session
# or no transcript. rc 3: the history is unreadable or incomplete — a read error, ANY record of
# the transcript that does not parse (whatever it holds: a record cut before its message is one
# too), a last record with no line end, an instruction with no uuid or time, a library not
# loaded. Nothing is then taken from the part that did read: a record that cannot be read may be
# the revoke. A record still being written is retried briefly (TEAM_MANDATE_READ_TRIES, 0.3 s
# apart), and refuses until it reads whole.
mandate_instructions() {
  local t="${2:-}" n=0 rows row m
  local bad="the Supervisor session's history cannot be read whole — no mandate or clearance is taken from a partial history"
  # A caller that already resolved the registration passes its transcript: one lookup, not two.
  [ -n "$t" ] || t="$(mandate_transcript "$1")" || return
  while ! rows="$(mandate_read "$t" 'mandate|clearance|delegat')"; do
    n=$((n + 1)); [ "$n" -lt "${TEAM_MANDATE_READ_TRIES:-4}" ] || { echo "$bad" >&2; return 3; }
    sleep 0.3
  done
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    m="$(jq -r .m <<<"$row")"
    ! team_evidence_machine_line "$m" || continue
    [ -n "$(mandate_switches "$m")" ] || continue
    jq -e '.uuid != "" and (.ts | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$"))' <<<"$row" >/dev/null 2>&1 \
      || { echo "$bad" >&2; return 3; }
    printf '%s\n' "$row"
  done <<<"$rows"
}

# mandate_governing <main> <switch> [<transcript>] → the last instruction row that governs the
# switch (`mandate` | `clearance`, mandate_switches), or nothing; rc of mandate_instructions.
mandate_governing() {
  local rows row last=""
  rows="$(mandate_instructions "$1" "${3:-}")" || return
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    case " $(mandate_switches "$(jq -r .m <<<"$row")") " in *" $2 "*) last="$row" ;; esac
  done <<<"$rows"
  [ -z "$last" ] || printf '%s\n' "$last"
}

# mandate_derive <main> → the governing instruction of the registered Supervisor session as
# compact JSON {id, uuid, session_id, classes, teams, granted_at, expires_at, words} (a standing
# grant: standing true, teams [], expires_at null); rc 1 with the reason on stderr when there is
# none. The last instruction governing the mandate in a history that read whole wins; an
# unreadable or incomplete history grants nothing.
mandate_derive() {
  local sid m last p
  last="$(mandate_governing "$1" mandate)" || return 1
  sid="$(jq -r '.session_id // empty' "$1/.agents/team/registry/Supervisor.json" 2>/dev/null || true)"
  [ -n "$last" ] && [ -n "$sid" ] || { echo "no mandate message in the Supervisor window" >&2; return 1; }
  m="$(jq -r .m <<<"$last")"
  if p="$(delegate_parse "$m")"; then
    jq -cn --argjson r "$last" --arg s "$sid" --arg c "$p" '{id: ("m-" + $r.uuid), uuid: $r.uuid, session_id: $s,
      standing: true, classes: ($c | split(",") | map(select(. != "clearance"))),
      teams: [], granted_at: $r.ts, expires_at: null, words: $r.m}'
    return
  fi
  if p="$(grant_parse "$m")"; then
    jq -cen --argjson r "$last" --arg s "$sid" --arg w "$(cut -f1 <<<"$p")" --arg h "$(cut -f2 <<<"$p")" \
      --arg t "$(cut -f3 <<<"$p")" --arg k "$(grant_kinds "$(cut -f1 <<<"$p")")" "$GRANT_JQ"'
      grant_core($r; $s; $h; $t)
        + {id: ("m-" + $r.uuid), what: $w, kinds: ($k | split(",")),
           classes: (if $w == "everything" then ["lead-unsure", "no-rule", "operator"]
             elif $w == "no-human-needed" then ["lead-unsure", "no-rule", "operator", "batch", "merge-policy", "no-tool", "overlap"]
             else ["lead-unsure", "no-rule"] end)}' 2>/dev/null \
      || { echo "the Operator's latest mandate has expired" >&2; return 1; }
    return
  fi
  if printf '%s' "$m" | tr '[:upper:]' '[:lower:]' | grep -qE '^[[:space:]]*delegate[[:space:]]+no-human-needed[[:space:]]+standing([[:space:]]|\.|$)'; then
    echo "no-human-needed is time-bound only — at most 7 days, no standing form" >&2; return 1
  fi
  p="$(mandate_parse "$m")" || { echo "the Operator's latest mandate instruction is no grant: $(printf '%s' "$m" | head -n 1 | cut -c1-120)" >&2; return 1; }
  jq -cen --argjson r "$last" --arg s "$sid" --arg c "$(cut -f1 <<<"$p")" --argjson h "$(cut -f2 <<<"$p")" \
    --arg t "$(cut -f3 <<<"$p")" '
    (($r.ts | fromdateiso8601) + $h * 3600) as $e
    | select($e > now)
    | {id: ("m-" + $r.uuid), uuid: $r.uuid, session_id: $s, classes: ($c | split(",")),
       teams: ($t | split(",")), granted_at: $r.ts, expires_at: ($e | todateiso8601), words: $r.m}' 2>/dev/null \
    || { echo "the Operator's latest mandate has expired" >&2; return 1; }
}

# mandate_verified <main> → the mandate in force: the governing instruction (mandate_derive), and
# the local record names the very same message (grant was run for it, and it is not paused). A
# standing mandate also carries the registration's bytes read before the derive (mandate_bound).
mandate_verified() {
  local d f reg; f="$(mandate_file "$1")"
  reg="$(cat "$1/.agents/team/registry/Supervisor.json" 2>/dev/null)" || reg=""
  d="$(mandate_derive "$1")" || return 1
  [ -f "$f" ] && [ ! -L "$f" ] && [ "$(jq -r '.id // ""' "$f" 2>/dev/null)" = "$(jq -r .id <<<"$d")" ] \
    && jq -e '(.paused // false) != true' "$f" >/dev/null 2>&1 \
    || { echo "the mandate is not recorded (bash .claude/lib/team-mandate.sh grant) or is paused" >&2; return 1; }
  jq -c --slurpfile f "$f" --arg reg "$reg" "$GRANT_JQ"'. + {runs: (($f[0].runs // {}) | if type == "object" then . else {} end)}
    + (if session_bound then {registration: $reg} else {} end)' <<<"$d"
}

# mandate_supervisor_live <main> → 0 when a Supervisor session is registered and alive.
mandate_supervisor_live() {
  [ -f "$1/.agents/team/registry/Supervisor.json" ] \
    && bash "$MANDATE_LIB/session-host.sh" alive Supervisor --main "$1" >/dev/null 2>&1
}

# mandate_anchor_run <main> <team> <run> [<clone>] → 0 when <run> is the one active run of the
# team's anchor: its lead session's run (.lead_sessions.run) when that starts later than the stage
# run (.run) or there is none — a new lead's pre-mode run supersedes the older stage run — else
# .run. With <clone>, the anchor must name that clone's physical path.
mandate_anchor_run() {
  local a r phys
  a="$1/.agents/team/anchors/$2.json"
  [ -n "$3" ] && r="$(mandate_active_run "$1" "$2")" && [ "$r" = "$3" ] || return 1
  [ -z "${4:-}" ] && return 0
  phys="$(cd "$4" 2>/dev/null && pwd -P)" && [ -n "$phys" ] && [ "$(jq -r '.clone // ""' "$a" 2>/dev/null)" = "$phys" ]
}

# mandate_active_run <main> <team> → the one active run of the team's anchor, as mandate_anchor_run
# judges it; rc 1 when there is none.
mandate_active_run() {
  local a r l rs ls
  a="$1/.agents/team/anchors/$2.json"
  [ -n "$2" ] && [ -f "$a" ] || return 1
  r="$(jq -r '.run // empty' "$a" 2>/dev/null)"; l="$(jq -r '.lead_sessions.run // empty' "$a" 2>/dev/null)"
  if [ -n "$l" ] && { [ -z "$r" ] || { ls="$(mandate_run_start "$l")" && rs="$(mandate_run_start "$r")" && [[ "$ls" > "$rs" ]]; }; }; then
    r="$l"
  fi
  [ -n "$r" ] && echo "$r"
}

# mandate_bound <main> <team> <run> <mandate json> → 0 when that mandate names the team and is
# bound to exactly this run: the run id `grant` showed the Operator for the team (the record's
# runs), which is the team's active run now (the main checkout's anchor) and had started when
# the message was typed. An earlier or a later run of the team is not this one. A standing
# mandate is bound to the team's active run itself: not closed in the anchor, not finalized in
# the clone, while the registered Supervisor is alive and the registration is still the one the
# derive read (same bytes, same session). A /delegate line (form grant) is bound the same way, to a
# team it names (none named: every team) and before its expiry.
mandate_bound() {
  local start a clone reg
  [ -n "$2" ] && [ -n "$3" ] && start="$(mandate_run_start "$3")" || return 1
  a="$1/.agents/team/anchors/$2.json"
  # An everything or no-human-needed line (class operator) also covers the pre-mode run of a new
  # lead session (the order-brief close).
  if mandate_operator_scope "$4"; then
    mandate_anchor_run "$1" "$2" "$3" || return 1
  else
    [ "$(jq -r '.run // empty' "$a" 2>/dev/null)" = "$3" ] || return 1
  fi
  if jq -e "$GRANT_JQ"'session_bound' <<<"$4" >/dev/null 2>&1; then
    jq -e --arg t "$2" "$GRANT_JQ"'.form != "grant" or (names_team($t)
      and (.expires_at == null or (.expires_at | fromdateiso8601) > now))' <<<"$4" >/dev/null 2>&1 || return 1
    [ "$(jq -r '(.closed | objects | .run) // empty' "$a" 2>/dev/null)" != "$3" ] || return 1
    clone="$(jq -r '.clone // empty' "$a" 2>/dev/null)"
    [ -n "$clone" ] && [ ! -e "$clone/.agents/team/runs/$3/finalized" ] || return 1
    mandate_supervisor_live "$1" || return 1
    reg="$(cat "$1/.agents/team/registry/Supervisor.json" 2>/dev/null)" && [ -n "$reg" ] || return 1
    [ "$reg" = "$(jq -r '.registration // ""' <<<"$4")" ] \
      && [ "$(jq -r '.session_id // empty' <<<"$reg" 2>/dev/null)" = "$(jq -r '.session_id // ""' <<<"$4")" ]
    return
  fi
  jq -e --arg t "$2" --arg r "$3" --arg s "$start" '(.teams | index($t) != null)
    and ((.runs // {})[$t] // "") == $r and $s <= .granted_at' <<<"$4" >/dev/null 2>&1
}

# mandate_covers <main> <class> <team> <run> [<mandate id>] → the id of the mandate in force when
# it names that class and is bound to that team's run (mandate_bound: the exact run id, never the
# start time alone); with an id, only that mandate; with a kind (question, plan, text, unbound,
# permission), only a mandate whose kinds name it — a mandate without kinds covers every kind.
# rc 1 otherwise.
mandate_covers() {
  local m
  m="$(mandate_covering "$@")" && jq -er .id <<<"$m" 2>/dev/null
}

# mandate_covering <main> <class> <team> <run> [<mandate id>] [<kind>] → the covering mandate's
# JSON (the very derivation mandate_covers judged), so a caller reads its id and its fields from
# one read of the Operator's message (#517). rc 1 when it does not cover.
mandate_covering() {
  local m since=""
  [ -n "$2" ] || return 1
  m="$(mandate_verified "$1" 2>/dev/null)" && mandate_bound "$1" "$3" "$4" "$m" || return 1
  # Class overlap (#584): only a line typed after this version's scope marker (no marker: none).
  if [ "$2" = overlap ]; then since="$(mandate_overlap_scope_since "$1")" || return 1; fi
  jq -ec --arg c "$2" --arg i "${5:-}" --arg k "${6:-}" --arg s "$since" '
    select(($i == "" or .id == $i) and (.classes | index($c) != null)
      and ($k == "" or .kinds == null or (.kinds | index($k) != null))
      and ($s == "" or (.granted_at // "") > $s))' <<<"$m" 2>/dev/null || return 1
}

# mandate_overlap_scope_since <main> → the UTC second the scope marker of #584 names
# (<main>/.agents/team/delegated/overlap-scope.since); rc 1 when there is none or it does not read.
mandate_overlap_scope_since() {
  local f="$1/.agents/team/delegated/overlap-scope.since" s
  [ -f "$f" ] && [ ! -L "$f" ] || return 1
  s="$(head -n 1 "$f" 2>/dev/null)"
  [[ "$s" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || return 1
  echo "$s"
}

# mandate_everything <mandate json> → 0 for a /delegate line naming everything (#517).
mandate_everything() {
  jq -e '.form == "grant" and .what == "everything"' <<<"$1" >/dev/null 2>&1
}

# mandate_operator_scope <mandate json> → 0 for a /delegate line naming everything or
# no-human-needed: the lines that carry class operator (#517, #578).
mandate_operator_scope() {
  jq -e '.form == "grant" and (.what == "everything" or .what == "no-human-needed")' <<<"$1" >/dev/null 2>&1
}

# mandate_no_human <mandate json> → 0 for a /delegate line naming no-human-needed (#578).
mandate_no_human() {
  jq -e '.form == "grant" and .what == "no-human-needed"' <<<"$1" >/dev/null 2>&1
}

# mandate_run_capable <main> <team> <run> → 0 when the mandate in force is bound to that team's
# run, whatever the class: a run in which a delegated answer can exist now.
mandate_run_capable() {
  local m
  m="$(mandate_verified "$1" 2>/dev/null)" && mandate_bound "$1" "$2" "$3" "$m"
}

# mandate_run_ever <main> <team> <run> → 0 unless it is KNOWN that the run has never been
# delegation-capable. For the rest of a run that was, or may have been, the Operator's authority
# is taken only on positive human evidence (a typed message or a dialog answer), never from a
# marker a file carries — team-lead.md §7. Capable, by any one: the marker `grant` left for the
# run, a delegated answer on record for it, a mandate bound to it now, or a grant in the
# Supervisor session's history that names the team and was typed once the run had started
# (recorded or not), or a standing grant (`delegate standing` with a mandate class) typed once the
# run had started or still governing the mandate when it started, or a /delegate line naming the
# team (or all) typed once the run had started or still governing, unexpired, when it started.
# Uncertain, and counted the same:
# no registered Supervisor session, no
# transcript, a history that does not read whole, a run id with no start time, or a registered
# session that began in the run's start second or later (a rotation: what the earlier session held is not
# readable here, and markers may be gone), or a registration that changed while this ran. rc 1
# only when the registered session has been there since before the run started, its history
# reads whole and holds no such grant, and the registration is still the one read at the start.
# An empty <team> is read from the run id.
mandate_run_ever() {
  local team="$2" start rows row p x t s0 snap m ts pend reg="$1/.agents/team/registry/Supervisor.json"
  [ -n "$team" ] || team="${3%-*-*}"
  [ -n "$team" ] && [ -n "$3" ] || return 0
  [ ! -e "$1/.agents/team/delegated/$team-$3.mandated" ] || return 0
  for x in "$1/.agents/team/delegated/$team-$3"-d-*.json; do [ ! -e "$x" ] || return 0; done
  ! mandate_run_capable "$1" "$team" "$3" || return 0
  start="$(mandate_run_start "$3")" || return 0
  # One snapshot of the registration: its bytes and the transcript it names. The start time and
  # the history both come from that one transcript, and the registration must still read the
  # same when the answer is given — a session rotated in between is an uncertain lineage.
  snap="$(cat "$reg" 2>/dev/null)" && [ -n "$snap" ] || return 0
  t="$(mandate_transcript "$1" 2>/dev/null)" && rows="$(mandate_instructions "$1" "$t" 2>/dev/null)" || return 0
  # A session that began in the run's start second may have held a grant before it: uncertain.
  s0="$(mandate_session_start "$t")" && [[ "$s0" < "$start" ]] || return 0
  # pend: a standing grant typed before the start, not yet ended by a later mandate instruction.
  pend=""
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    m="$(jq -r .m <<<"$row")"; ts="$(jq -r .ts <<<"$row")"
    case " $(mandate_switches "$m") " in *" mandate "*) ;; *) continue ;; esac
    if [[ "$ts" < "$start" ]]; then
      pend=""; ! delegate_parse "$m" >/dev/null || pend=1
      # A /delegate line naming the team (or all) that had not expired when the run started.
      if p="$(grant_parse "$m")"; then
        case ",$(cut -f3 <<<"$p")," in ",all,"|*",$team,"*)
          if jq -en --arg ts "$ts" --arg s "$start" --arg h "$(cut -f2 <<<"$p")" \
            "$GRANT_JQ"'grant_expiry($ts; $h) as $e | $e == null or $e > ($s | fromdateiso8601)' >/dev/null 2>&1; then pend=1; fi ;;
        esac
      fi
      continue
    fi
    [ -z "$pend" ] || return 0
    ! delegate_parse "$m" >/dev/null || return 0
    if p="$(grant_parse "$m")"; then
      case ",$(cut -f3 <<<"$p")," in ",all,"|*",$team,"*) return 0 ;; esac
      continue
    fi
    p="$(mandate_parse "$m")" || continue
    case ",$(cut -f3 <<<"$p")," in *",$team,"*) return 0 ;; esac
  done <<<"$rows"
  [ -z "$pend" ] || return 0
  [ "$(cat "$reg" 2>/dev/null)" = "$snap" ] && [ "$(mandate_transcript "$1" 2>/dev/null)" = "$t" ] || return 0
  return 1
}

# mandate_ask_check <main> <clone> <ask file> [--delegable] → the main checkout's checker lines
# (team_prompt_check.py) for the filed request's payload, run now; nothing on any failure. With
# --delegable (#517) its one line: `delegable: yes` or `delegable: no — …`.
mandate_ask_check() {
  local tmp out=""
  tmp="$(mktemp "${TMPDIR:-/tmp}/mandate-ask.XXXXXX")" || return 0
  jq -c .payload "$3" > "$tmp" 2>/dev/null \
    && out="$(python3 -I "$1/.claude/lib/team_prompt_check.py" "$2" --input-json "$tmp" --main "$1" ${4:+"$4"} 2>/dev/null)" || out=""
  rm -f "$tmp"
  printf '%s\n' "$out"
}

# mandate_cause_delegable <checker cause> → 0 when a human may approve a request the checker gave
# that operator-tier cause (team_prompt_delegable.cause_delegable, the one allow-list).
mandate_cause_delegable() {
  [ "$(python3 -I "$MANDATE_LIB/team_prompt_check.py" --delegable-cause "$1" 2>/dev/null)" = "delegable: yes" ]
}

# mandate_ask_class <main> <clone> <ask file> <touch reason> → the mandate class of a decision
# bound to that ask, or nothing when no mandate can cover it. A lead-tier ask by the lead's
# escalation reason (no-rule, lead-unsure): a question, a plan or a stop (text) ask — a text ask
# has no live input at delivery, so the stage hook verifies it by its filed request's digest
# (#437); a permission only when the main checkout's checker, run now on the filed request, says
# `tier: lead` (never the ask file's own tier). Any other (#517): class operator — a question, a
# plan or a stop, and a permission only when the checker's --delegable mode, run now, says
# `delegable: yes` (a refusal-tier request or a failed checker never is). A reason argument
# `operator` (the stage hook passes the ledger class) asks for exactly that class. A permission the
# checker confirms as refused (`delegable: no — refused: …`, a hard refusal: a deny rule,
# destructive SQL, an egress deny) is class no-tool (#578) — only a no-human-needed grant lists it,
# and its only reply is deny; an unknown (a failed checker, an unreadable request or policy) is none.
mandate_ask_class() {
  local c d
  c="$(mandate_unbound_class "$4")"
  case "$(jq -r '.kind // ""' "$3" 2>/dev/null)" in
    question|plan|text) echo "${c:-operator}" ;;
    permission)
      if [ -n "$c" ] && [ "$(mandate_ask_check "$1" "$2" "$3" | sed -n 1p)" = "tier: lead" ]; then echo "$c"
      else
        d="$(mandate_ask_check "$1" "$2" "$3" --delegable | sed -n 1p)"
        case "$d" in
          "delegable: yes") echo operator ;;
          "delegable: no — refused: "*) echo no-tool ;;
        esac
      fi ;;
  esac
}

# mandate_unbound_class <touch reason> → the mandate class of a decision bound to no ask (an open
# item, #437): the lead's escalation reason when it is no-rule or lead-unsure, else nothing.
mandate_unbound_class() {
  case "$1" in no-rule|lead-unsure) echo "$1" ;; esac
}

# mandate_selected_option <options a|b> <reply value> → the option the reply selects: an option
# equal to the whole reply value (both trimmed), else nothing.
mandate_selected_option() {
  jq -rn --arg o "$1" --arg v "$2" 'def t: sub("^\\s+"; "") | sub("\\s+$"; "");
    ($v | t) as $v | [$o | split("|")[] | t | select(. != "" and . == $v)][0] // empty'
}

# mandate_control_outcome <option> → the option when it is a control outcome (continue, close,
# more-revise, approve, relaunch), else nothing.
mandate_control_outcome() {
  case "$1" in continue|close|more-revise|approve|relaunch) echo "$1" ;; esac
}

# mandate_control_verified <main> <clone> <team> <run> <d-n> <decision file> <outcome> <target> →
# 0 only when a control verdict (<outcome>, acting on <target>, the run-relative record or read)
# may ride the Supervisor's class-operator answer to that decision bound to no ask (#517): <main>
# is the real main checkout of <clone>, the run is the anchor's one active run, the main
# checkout's ledger pins the team, run and decision with class operator, the decision file names
# that ledger entry, the request digest recomputed now from its source and question is the
# pinned one, its source is <target>, the pinned reply selects exactly the pinned control outcome,
# which is <outcome>, the pinned mandate is in force for class operator, and the registered
# Supervisor transcript holds the call. Sourced from the main checkout, after team-lib.sh,
# team-lead-lib.sh and team-evidence.sh.
mandate_control_verified() {
  local main="$1" clone="$2" team="$3" run="$4" d="$5" f="$6" outcome="$7" target="$8"
  local lf src q dig opt mid sid cwd cfg t floor reply
  command -v team_evidence_tool_call >/dev/null 2>&1 && command -v team_relay_pins >/dev/null 2>&1 || return 1
  [ -d "$main/.claude/lib" ] && [ ! -f "$main/.agents/team/team.json" ] || return 1
  mandate_anchor_run "$main" "$team" "$run" "$clone" || return 1
  lf="$main/.agents/team/delegated/$team-$run-$d.json"
  [ -f "$lf" ] && [ ! -L "$lf" ] && team_relay_pins "$lf" "$team" "$run" "$d" "" || return 1
  [ "$(jq -r '.class // ""' "$lf")" = operator ] || return 1
  [ "$(mandate_dfm "$f" answered_via)" = "supervisor-delegated $(jq -r '.uuid // ""' "$lf")" ] || return 1
  src="$(mandate_dfm "$f" source)"; q="$(sed -n '/^## Question$/{n;p;q;}' "$f")"
  dig="$(mandate_unbound_digest "$src" "$q")"
  [ -n "$dig" ] && [ "$dig" = "$(jq -r '.request // ""' "$lf")" ] && [ "$src" = "$target" ] || return 1
  reply="$(jq -r '.reply // ""' "$lf")"
  opt="$(mandate_selected_option "$(jq -r '.options // ""' "$lf")" "${reply#"$d "}")"
  [ -n "$opt" ] && [ "$(mandate_control_outcome "$opt")" = "$opt" ] \
    && [ "$opt" = "$(jq -r '.outcome // ""' "$lf")" ] && [ "$opt" = "$outcome" ] || return 1
  mid="$(jq -r '.mandate // ""' "$lf")"
  [ -n "$mid" ] && [ "$(mandate_covers "$main" operator "$team" "$run" "$mid" unbound)" = "$mid" ] || return 1
  sid="$(jq -r '.session_id // empty' "$main/.agents/team/registry/Supervisor.json" 2>/dev/null)"
  cwd="$(jq -r '.cwd // empty' "$main/.agents/team/registry/Supervisor.json" 2>/dev/null)"; cwd="${cwd:-$main}"
  [ -n "$sid" ] && cfg="$(team_supervisor_home "$main")" || return 1
  t="$(team_role_transcript "$cwd" "$sid" "$cfg")"; [ -f "$t" ] || return 1
  floor="$(team_run_floor "$run" "$(mandate_dfm "$f" created_at)")"; [ -n "$floor" ] || return 1
  [ -n "$(team_evidence_tool_call "$t" "$floor" "$main" "$(team_delegate_args "$team" "$d" "$run" "" "" "" "$dig" "$reply" "$mid" operator)")" ]
}

# mandate_unbound_digest <source> <question> → the request digest of a decision bound to no ask,
# canonical: sha256 of the sorted compact JSON {question, source} (team_evidence_sha) — the one
# spelling the delegated answer's --request and its verification share (#437, #517).
mandate_unbound_digest() {
  local out
  out="$(jq -cnS --arg s "$1" --arg q "$2" '{source: $s, question: $q}' | team_evidence_sha)"
  [ -n "$out" ] && echo "$out"
}

# mandate_batch_digest <decision file> → the request digest of a batch decision (#578), canonical:
# sha256 of the sorted compact JSON {batch_sha256, question, source}, batch_sha256 recomputed now
# from the decision's copy (<decisions>/<id>.batch.json) — so the delegated answer binds the
# batch's contents, not only its question. rc 1 without a copy.
mandate_batch_digest() {
  local id copy bs out
  id="$(mandate_dfm "$1" id)"; copy="$(dirname "$1")/$id.batch.json"
  [ -n "$id" ] && [ -f "$copy" ] && [ ! -L "$copy" ] || return 1
  bs="$(team_evidence_sha < "$copy")" && [ -n "$bs" ] || return 1
  out="$(jq -cnS --arg q "$(sed -n '/^## Question$/{n;p;q;}' "$1")" --arg s "$(mandate_dfm "$1" source)" --arg b "$bs" \
    '{batch_sha256: $b, question: $q, source: $s}' | team_evidence_sha)"
  [ -n "$out" ] && echo "$out"
}

# mandate_batch_verified <main> <clone> <team> <run> <d-n> <decision file> → 0 only when the batch
# decision's entries may be claimed on the Supervisor's delegated allow (#578): <main> is the real
# main checkout of <clone>, the run is the anchor's one active run, the main checkout's pin of the
# decision is class batch with outcome allow, the decision file names that pin, the batch digest
# recomputed now from the copy is the pinned request, the pinned mandate still covers class batch
# for the team's run, and the registered Supervisor transcript holds the call. Prints the pin's
# batch_sha256 and answered_at (tab-separated) on success. Sourced from the main checkout, after
# team-lib.sh, team-lead-lib.sh and team-evidence.sh.
mandate_batch_verified() {
  local main="$1" clone="$2" team="$3" run="$4" d="$5" f="$6" lf dig mid t floor reply
  command -v team_evidence_tool_call >/dev/null 2>&1 && command -v team_relay_pins >/dev/null 2>&1 || return 1
  [ -d "$main/.claude/lib" ] && [ ! -f "$main/.agents/team/team.json" ] || return 1
  mandate_anchor_run "$main" "$team" "$run" "$clone" || return 1
  lf="$main/.agents/team/delegated/$team-$run-$d.json"
  [ -f "$lf" ] && [ ! -L "$lf" ] && team_relay_pins "$lf" "$team" "$run" "$d" "" || return 1
  [ "$(jq -r '.class // ""' "$lf")" = batch ] && [ "$(jq -r '.outcome // ""' "$lf")" = allow ] || return 1
  [ "$(mandate_dfm "$f" answered_via)" = "supervisor-delegated $(jq -r '.uuid // ""' "$lf")" ] || return 1
  dig="$(mandate_batch_digest "$f")" && [ -n "$dig" ] && [ "$dig" = "$(jq -r '.request // ""' "$lf")" ] || return 1
  mid="$(jq -r '.mandate // ""' "$lf")"; reply="$(jq -r '.reply // ""' "$lf")"
  [ -n "$mid" ] && [ "$(mandate_covers "$main" batch "$team" "$run" "$mid" unbound)" = "$mid" ] || return 1
  t="$(mandate_transcript "$main" 2>/dev/null)" || return 1
  floor="$(team_run_floor "$run" "$(mandate_dfm "$f" created_at)")"; [ -n "$floor" ] || return 1
  [ -n "$(team_evidence_tool_call "$t" "$floor" "$main" "$(team_delegate_args "$team" "$d" "$run" "" "" "" "$dig" "$reply" "$mid" batch)")" ] || return 1
  jq -r '"\(.batch_sha256 // "")\t\(.answered_at // "")"' "$lf"
}

# mandate_overlap_entry <main> <ledger> <entry id> → the overlap ledger entry with that id (compact
# JSON, the newest of that id) from <main>/<ledger>, a regular file under .agents/team/overlap/; rc 1
# otherwise.
mandate_overlap_entry() {
  local p="$1/$2"
  [[ "$2" =~ ^\.agents/team/overlap/[^/]+\.json$ ]] && [ -f "$p" ] && [ ! -L "$p" ] || return 1
  jq -ec --arg e "$3" '[(.reviews // [])[] | objects | select(.id == $e)] | last // empty' "$p" 2>/dev/null
}

# mandate_overlap_entry_ok <main> <ledger> <entry id> <ticket> → 0 when the entry is a reader entry
# with findings, no unresolved part, and a finding naming the ticket (#584).
mandate_overlap_entry_ok() {
  local e
  e="$(mandate_overlap_entry "$1" "$2" "$3")" || return 1
  jq -e --arg t "$4" 'def nt: tostring | gsub("^\\s+|\\s+$"; "") | ltrimstr("#") | ascii_downcase;
    (.reader | type) == "object" and .reader.outcome == "findings" and ((.unresolved // []) | length) == 0
    and any((.reader.findings // [])[]; any((.tickets // [])[]; nt == ($t | nt)))' <<<"$e" >/dev/null 2>&1
}

# mandate_overlap_digest <main> <decision file> → the request digest of an overlap decision (#584),
# canonical: sha256 of the sorted compact JSON {digest, entry, ledger, question, source} — the list
# digest the pinned ledger entry was read on, its id and ledger, the ## Question line and the
# source. rc 1 when a piece is missing.
mandate_overlap_digest() {
  local led ent e dg out
  led="$(mandate_dfm "$2" overlap_ledger)"; ent="$(mandate_dfm "$2" overlap_entry)"
  [ -n "$led" ] && [ -n "$ent" ] && e="$(mandate_overlap_entry "$1" "$led" "$ent")" || return 1
  dg="$(jq -r '.digest // ""' <<<"$e")"; [ -n "$dg" ] || return 1
  out="$(jq -cnS --arg d "$dg" --arg e "$ent" --arg l "$led" --arg q "$(sed -n '/^## Question$/{n;p;q;}' "$2")" \
    --arg s "$(mandate_dfm "$2" source)" '{digest: $d, entry: $e, ledger: $l, question: $q, source: $s}' | team_evidence_sha)"
  [ -n "$out" ] && echo "$out"
}

mandate_ov_refuse() { echo "$1 — $2" >&2; return 1; }

# mandate_overlap_verified <main> <clone> <team> <run> <d-n> <checked team> <list digest|""> →
# "<answer>\t<mandate>\t<digest>\t<ledger>\t<entry>\t<uuid>" when the Supervisor's delegated answer
# to that overlap decision may be acted on (#584); rc 1 with one stderr line `<check> — <why>`.
# Checks, in order: choice (the pin, class overlap, a reply close|merge-with-follow-up, the clone
# decision recording it), request (the digest recomputed now, the pinned finding), call (the
# registered Supervisor transcript holds the call), run (the answering team's and the checked
# team's active runs), grant (class overlap covers both runs now, the scope marker included), list
# (no unsubstantiated starter merge; with a digest: it is the pinned one and the pinned entry is the
# checked run's newest). Sourced from the main checkout, after team-lib.sh, team-lead-lib.sh and
# team-evidence.sh.
mandate_overlap_verified() {
  local main="$1" clone="$2" team="$3" run="$4" d="$5" ck="$6" list="$7"
  local lf f reply opt dig led ent e g mid t floor cr newest
  command -v team_evidence_tool_call >/dev/null 2>&1 && command -v team_relay_pins >/dev/null 2>&1 \
    || { mandate_ov_refuse choice "the evidence library is not loaded"; return 1; }
  [ -d "$main/.claude/lib" ] && [ ! -f "$main/.agents/team/team.json" ] \
    || { mandate_ov_refuse choice "not run from the main checkout"; return 1; }
  [[ "$d" =~ ^d-[0-9]+$ ]] || { mandate_ov_refuse choice "the decision id must be d-<n>"; return 1; }
  lf="$main/.agents/team/delegated/$team-$run-$d.json"; f="$clone/.agents/team/runs/$run/decisions/$d.md"
  [ -f "$lf" ] && [ ! -L "$lf" ] && team_relay_pins "$lf" "$team" "$run" "$d" "" \
    || { mandate_ov_refuse choice "no delegated answer of $team $run $d is pinned"; return 1; }
  [ "$(jq -r '.class // ""' "$lf")" = overlap ] \
    || { mandate_ov_refuse choice "the pinned answer of $d is class $(jq -r '.class // "?"' "$lf"), not overlap"; return 1; }
  reply="$(jq -r '.reply // ""' "$lf")"
  opt="$(mandate_selected_option "close|merge-with-follow-up" "${reply#"$d "}")"
  [ -n "$opt" ] && [ "$reply" = "$d $opt" ] \
    || { mandate_ov_refuse choice "the pinned reply is not $d close|merge-with-follow-up"; return 1; }
  [ -f "$f" ] && [ "$(mandate_dfm "$f" answered_via)" = "supervisor-delegated $(jq -r '.uuid // ""' "$lf")" ] \
    || { mandate_ov_refuse choice "the decision $d of run $run does not record the pinned answer"; return 1; }
  dig="$(mandate_overlap_digest "$main" "$f")" && [ "$dig" = "$(jq -r '.request // ""' "$lf")" ] \
    || { mandate_ov_refuse request "the request digest of $d recomputed now is not the pinned one"; return 1; }
  led="$(mandate_dfm "$f" overlap_ledger)"; ent="$(mandate_dfm "$f" overlap_entry)"
  e="$(mandate_overlap_entry "$main" "$led" "$ent")" && g="$(jq -r '.digest // ""' <<<"$e")" \
    && jq -e --arg i "$(mandate_dfm "$f" overlap_item)" --arg l "$led" --arg e "$ent" --arg g "$g" \
      '.overlap == {item: $i, ledger: $l, entry: $e, digest: $g}' "$lf" >/dev/null 2>&1 \
    || { mandate_ov_refuse request "the pinned finding is not the decision's ($led $ent)"; return 1; }
  mid="$(jq -r '.mandate // ""' "$lf")"
  t="$(mandate_transcript "$main" 2>/dev/null)" && floor="$(team_run_floor "$run" "$(mandate_dfm "$f" created_at)")" \
    && [ -n "$floor" ] \
    && [ -n "$(team_evidence_tool_call "$t" "$floor" "$main" "$(team_delegate_args "$team" "$d" "$run" "" "" "" "$dig" "$reply" "$mid" overlap)")" ] \
    || { mandate_ov_refuse call "the registered Supervisor transcript holds no call that answered $d"; return 1; }
  mandate_anchor_run "$main" "$team" "$run" "$clone" \
    || { mandate_ov_refuse run "team $team is not on run $run"; return 1; }
  cr="$(basename "$led" .json)"; cr="${cr#"$ck"-}"
  [ "$(basename "$led" .json)" = "$ck-$cr" ] && [ "$(jq -r '.team // ""' <<<"$e")" = "$ck" ] \
    && [ "$(jq -r '.run // ""' <<<"$e")" = "$cr" ] && [ "$(mandate_active_run "$main" "$ck" 2>/dev/null)" = "$cr" ] \
    || { mandate_ov_refuse run "the ledger $led is not team $ck's active run"; return 1; }
  [ -n "$mid" ] && [ "$(mandate_covers "$main" overlap "$team" "$run" "$mid" unbound)" = "$mid" ] \
    || { mandate_ov_refuse grant "the grant $mid no longer covers class overlap for team $team run $run"; return 1; }
  if [ "$ck" != "$team" ] || [ "$cr" != "$run" ]; then
    [ "$(mandate_covers "$main" overlap "$ck" "$cr" "$mid" unbound)" = "$mid" ] \
      || { mandate_ov_refuse grant "the grant $mid does not cover class overlap for team $ck run $cr"; return 1; }
  fi
  if jq -e '[(.sources // [])[] | tostring | select(test("^starter cand landed .* M "))] | length > 0' <<<"$e" >/dev/null 2>&1 \
     && [ ! -f "$main/.agents/team/overlap/$ck-$cr.starter.json" ]; then
    mandate_ov_refuse list "the finding was read on a resolved starter merge; the Operator decides"; return 1
  fi
  if [ -n "$list" ]; then
    [ "$list" = "$g" ] || { mandate_ov_refuse list "the current list $list is not the one answered ($g)"; return 1; }
    newest="$(jq -r --arg t "$ck" --arg r "$cr" '[(.reviews // [])[] | objects | select(.team == $t and .run == $r)] | last | .id // ""' "$main/$led" 2>/dev/null)"
    [ "$newest" = "$ent" ] || { mandate_ov_refuse list "a newer entry is on the ledger than $ent"; return 1; }
  fi
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$opt" "$mid" "$g" "$led" "$ent" "$(jq -r '.uuid // ""' "$lf")"
}

# mandate_dfm <file> <key> → one frontmatter value of a decision file.
mandate_dfm() { sed -n '/^---$/,/^---$/p' "$1" 2>/dev/null | sed -n "s/^$2: *//p" | head -n 1; }

# The decision ledger of a no-human-needed grant (#578): one append-only file per run,
# <main>/.agents/team/delegated/<team>-<run>.ledger.jsonl (mode 600, never written from a clone).
# Every entry: id (unique — the answering call's evidence uuid for a decision, a fresh uuid
# otherwise), type (decision | not-done | result), at, team, run, ticket, mandate (the grant it was
# taken under). decision: ref (d-<n> | merge-<n>), asked, tier, options, chosen, why,
# recommendation, action (what was observed when the answer was recorded). not-done: item, missing
# (rendered `not done — no tool: <missing>`), ref (optional), unreachable (true for a handback
# --unreachable). result: of (the id it completes), text. The #517 pins stay the binding evidence;
# the ledger is the report.
mandate_ledger_file() { printf '%s/.agents/team/delegated/%s-%s.ledger.jsonl' "$1" "$2" "$3"; }

# mandate_ledger_append <main> <entry json> — appends the entry once per id (a rerun is a no-op).
# rc 2: an incomplete entry (nothing written); rc 4: the file cannot be locked or written.
mandate_ledger_append() {
  local e="$2" f i=0 id rc=0
  jq -e 'def ne($k): (.[$k] | type) == "string" and .[$k] != "";
    type == "object" and ne("id") and ne("at") and ne("mandate") and has("ticket")
    and ((.team // "") | test("^[a-z0-9-]+$")) and ((.run // "") | test("^[a-z0-9-]+$"))
    and (if .type == "decision" then ne("ref") and ne("asked") and ne("tier") and ne("options")
           and ne("chosen") and ne("why") and ne("action") and has("recommendation")
         elif .type == "not-done" then ne("item") and ne("missing")
         elif .type == "result" then ne("of") and ne("text")
         else false end)' <<<"$e" >/dev/null 2>&1 \
    || { echo "the ledger entry is incomplete" >&2; return 2; }
  id="$(jq -r .id <<<"$e")"
  [ "$id" != "${TEAM_LEDGER_FAIL_ID:-}" ] || { echo "the ledger write failed (TEAM_LEDGER_FAIL_ID)" >&2; return 4; }
  f="$(mandate_ledger_file "$1" "$(jq -r .team <<<"$e")" "$(jq -r .run <<<"$e")")"
  ( umask 077; mkdir -p "$(dirname "$f")" ) 2>/dev/null || { echo "no ledger directory" >&2; return 4; }
  until mkdir "$f.lock" 2>/dev/null; do
    [ "$i" -lt 25 ] || { echo "the ledger $f is locked" >&2; return 4; }
    sleep 0.2; i=$((i + 1))
  done
  if ! jq -R --arg i "$id" 'fromjson? | select(type == "object" and .id == $i)' "$f" 2>/dev/null | grep -q .; then
    ( umask 077; jq -c . <<<"$e" >> "$f" ) 2>/dev/null || rc=4
  fi
  rmdir "$f.lock" 2>/dev/null || true
  [ "$rc" = 0 ] || echo "the ledger $f could not be written" >&2
  return "$rc"
}

# mandate_ledger_from_pin <main> <pin file> — the ledger rows of one delegated answer under a
# no-human-needed grant, built from the pin alone (its report fields were computed at the answer):
# the decision row (id = the pin's uuid) and, for class no-tool, the not-done row (id <uuid>-not-done).
# A pin of another grant writes nothing. rc of the last failed append.
mandate_ledger_from_pin() {
  local e rc=0
  jq -e '.what == "no-human-needed" and (.report | type) == "object"' "$2" >/dev/null 2>&1 || return 0
  e="$(jq -c '(.decision + " ") as $d | {id: .uuid, type: "decision", at: .answered_at, team, run,
    ticket: (.ticket // ""), mandate, ref: .decision, asked: .report.asked, tier: .report.tier,
    options: .report.options, chosen: ((.reply // "") | ltrimstr($d)), why, recommendation: (.recommendation // ""),
    action: .report.action}' "$2" 2>/dev/null)" || return 2
  mandate_ledger_append "$1" "$e" || rc=$?
  if [ "$(jq -r '.class // ""' "$2")" = no-tool ]; then
    e="$(jq -c '{id: (.uuid + "-not-done"), type: "not-done", at: .answered_at, team, run, ticket: (.ticket // ""),
      mandate, ref: .decision, item: .report.asked, missing: .report.missing}' "$2" 2>/dev/null)" || return 2
    mandate_ledger_append "$1" "$e" || rc=$?
  fi
  return "$rc"
}

# mandate_ledger_reconcile <main> — appends the missing rows of every committed delegated answer
# (a pin with its <pin>.committed marker, written once the decision recorded it), so a row lost
# to a failed write comes back on the next read, after the decision was consumed or the grant
# ended too.
mandate_ledger_reconcile() {
  local x rc=0
  for x in "$1"/.agents/team/delegated/*-d-*.json; do
    [ -f "$x" ] && [ ! -L "$x" ] && [ -e "$x.committed" ] || continue
    mandate_ledger_from_pin "$1" "$x" 2>/dev/null || rc=$?
  done
  for x in "$1"/.agents/team/merge-policy/*.json; do
    [ -f "$x" ] && [ ! -L "$x" ] || continue
    mandate_ledger_merge "$1" "$x" 2>/dev/null || rc=$?
  done
  return "$rc"
}

# mandate_ledger_merge <main> <merge-policy record> — one decision row per delegated answer on the
# record's cards (#578; the answer's call uuid is the row's id, so a rerun adds nothing). rc of the
# last failed append.
mandate_ledger_merge() {
  local row rc=0
  [ -f "$2" ] || return 0
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    mandate_ledger_append "$1" "$row" || rc=$?
  done < <(jq -c '. as $rec | (.answers // [])[] | objects | select(.via == "supervisor-delegated") | . as $a
    | ([($rec.cards // [])[] | objects | select(.id == $a.card) | (.obligations // [])[] | tostring | split("@")[0]]
       | unique | join(", ")) as $rl
    | {id: $a.uuid, type: "decision", at: $a.recorded_at, team: $rec.team, run: $rec.run,
       ticket: ($rec.ticket // "" | tostring), mandate: $a.mandate, ref: $a.card,
       asked: "merge of \($rec.team) #\($rec.ticket // "") run \($rec.run) — rules: \($rl)",
       tier: "merge-policy — \($rl)", options: "approve|close|hold", chosen: $a.answer, why: $a.why,
       recommendation: "",
       action: ({approve: "\($a.card) approved — the merge path may rerun",
                 close: "\($a.card) closed — the run will not merge",
                 hold: "\($a.card) held — the run waits"}[$a.answer] // "answer recorded")}' "$2" 2>/dev/null)
  return "$rc"
}

# mandate_record <main> <derived json> — writes <main>/.agents/team/mandate.json (mode 600) for a
# record that binds no run (standing, the /delegate line): the derived mandate plus recorded_at.
mandate_record() {
  local f; f="$(mandate_file "$1")"
  ( umask 077; mkdir -p "$(dirname "$f")"
    jq --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '. + {recorded_at: $at}' <<<"$2" > "$f.tmp.$$" && mv "$f.tmp.$$" "$f" )
}

[ "${BASH_SOURCE[0]}" = "$0" ] || return 0
set -euo pipefail

usage() { sed -n '2,67p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
die() { echo "error: $2" >&2; exit "$1"; }
[ $# -ge 1 ] || usage
MAIN="$(git rev-parse --show-toplevel 2>/dev/null)" || die 2 "not inside a git checkout"
[ ! -f "$MAIN/.agents/team/team.json" ] || die 2 "team clone — the mandate lives in the main checkout"
. "$MANDATE_LIB/team-lib.sh" && . "$MANDATE_LIB/team-lead-lib.sh" && . "$MANDATE_LIB/team-evidence.sh" \
  || die 4 "team-lib.sh, team-lead-lib.sh or team-evidence.sh missing"
F="$(mandate_file "$MAIN")"
NEED="the Operator types, as a whole message in the Supervisor window, the line /delegate prints (recorded with team-delegate.sh grant), or: mandate <class>[,<class>…] for <N>h|<N>d team <name>[,<name>…] (classes: $MANDATE_CLASSES; at most $(( MANDATE_MAX_HOURS / 24 )) days), or delegate standing <scope>[,<scope>…] (scopes: $DELEGATE_SCOPES)"

# mandate_line < <mandate json> → the human lines of a mandate (grant and show).
mandate_line() {
  jq -r --arg s "standing — every team's active run on this machine, until revoked or this Supervisor session ends" "$GRANT_JQ"'
    if .form == "grant" then
      "mandate \(.id): \(.what) \(term) team \(team_names) — kinds \(.kinds | join(","))"
    else
    "mandate \(.id): \(.classes | join(",")) "
    + (if .standing == true then $s
       else "until \(.expires_at)\n"
         + ((.runs // {}) | to_entries | map("  team \(.key) → run \(.value) (this run only)") | join("\n")) end)
    end
    + "\nwords: \(.words)"'
}

cmd="$1"; shift
case "$cmd" in
  grant)
    [ $# -eq 0 ] || usage
    d="$(mandate_derive "$MAIN" 2> "${TMPDIR:-/tmp}/mandate-why.$$")" || {
      why="$(cat "${TMPDIR:-/tmp}/mandate-why.$$" 2>/dev/null)"; rm -f "${TMPDIR:-/tmp}/mandate-why.$$"
      die 7 "no mandate written — $why. $NEED"; }
    rm -f "${TMPDIR:-/tmp}/mandate-why.$$"
    [ "$(jq -r '.form // ""' <<<"$d")" != grant ] \
      || die 7 "the governing instruction is a /delegate line — the Supervisor records it with: bash .claude/lib/team-delegate.sh grant"
    if jq -e '.standing == true' <<<"$d" >/dev/null 2>&1; then
      mandate_record "$MAIN" "$d"
      mandate_line < "$F"
      exit 0
    fi
    # Each team is bound to the run it is on now, which must have started before the message.
    runs='{}'
    for t in $(jq -r '.teams[]' <<<"$d"); do
      r="$(jq -r '.run // empty' "$MAIN/.agents/team/anchors/$t.json" 2>/dev/null || true)"
      [ -n "$r" ] && s="$(mandate_run_start "$r")" && [[ ! "$s" > "$(jq -r .granted_at <<<"$d")" ]] \
        || die 7 "no mandate written — team $t has no run that was going when the Operator typed the mandate (run: ${r:-none}); the Operator types it again once the run is on"
      runs="$(jq -c --arg t "$t" --arg r "$r" '. + {($t): $r}' <<<"$runs")"
    done
    # The marker of each bound run outlives the mandate (mandate_run_ever).
    ( umask 077; mkdir -p "$(dirname "$F")" "$MAIN/.agents/team/delegated"
      for t in $(jq -r 'keys[]' <<<"$runs"); do : > "$MAIN/.agents/team/delegated/$t-$(jq -r --arg t "$t" '.[$t]' <<<"$runs").mandated"; done
      jq --argjson runs "$runs" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '. + {runs: $runs, recorded_at: $at}' \
        <<<"$d" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F" )
    mandate_line < "$F" ;;
  show)
    [ $# -eq 0 ] || usage
    if m="$(mandate_verified "$MAIN" 2> "${TMPDIR:-/tmp}/mandate-why.$$")"; then
      # A standing mandate covers nothing while its Supervisor session is not alive (mandate_bound).
      if jq -e "$GRANT_JQ"'session_bound' <<<"$m" >/dev/null 2>&1 && ! mandate_supervisor_live "$MAIN"; then
        echo "no mandate in force — $(jq -r "$GRANT_JQ"'grant_name' <<<"$m") is recorded, but covers nothing while the registered Supervisor session is not alive"
      else
        mandate_line <<<"$m"
      fi
    else
      sid="$(jq -r '.session_id // empty' "$MAIN/.agents/team/registry/Supervisor.json" 2>/dev/null || true)"
      old="$(jq -r "$GRANT_JQ"'select(session_bound) | .session_id // empty' "$F" 2>/dev/null || true)"
      if [ -n "$old" ] && [ "$old" != "$sid" ]; then
        echo "no mandate in force — $(jq -r "$GRANT_JQ"'grant_name' "$F") of Supervisor session $old ended with that session — the Operator types it again"
      else
        echo "no mandate in force — $(cat "${TMPDIR:-/tmp}/mandate-why.$$" 2>/dev/null)"
      fi
    fi
    rm -f "${TMPDIR:-/tmp}/mandate-why.$$" ;;
  pause)
    [ $# -eq 0 ] || usage
    rm -f "$F"
    echo "mandate paused — the local record is removed; grant records the Operator's message again. Only the Operator's typed \"revoke mandate\" cancels it for good." ;;
  covers)
    [ $# -eq 3 ] || usage
    mandate_covers "$MAIN" "$1" "$2" "$3" ;;
  answers)
    [ $# -eq 0 ] || usage
    for f in "$MAIN"/.agents/team/delegated/*.json; do
      [ -f "$f" ] || continue
      jq -r '"\(.answered_at) \(.team) \(.run) \(.decision) [\(.class), \(.mandate)] \(.reply) — \(.why)"' "$f" 2>/dev/null || true
    done | sort ;;
  *) usage ;;
esac
