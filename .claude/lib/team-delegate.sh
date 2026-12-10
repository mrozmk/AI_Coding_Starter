#!/usr/bin/env bash
# The Operator's one /delegate grant to the Supervisor (#437): questions, permissions, both,
# everything or no-human-needed, for a term or standing, for all teams of this machine or named ones.
# Usage: bash .claude/lib/team-delegate.sh grant | show | pause | teams | summary [m-<id>|--ended]
#        bash .claude/lib/team-delegate.sh ledger [<team>] [--grant m-<id>]
#        bash .claude/lib/team-delegate.sh ledger result <team> <entry id> --text "<line>"
#        bash .claude/lib/team-delegate.sh not-done <team> --item "<x>" --missing "<y>" [--ref d-<n>|merge-<n>] [--run <run>]
#        bash .claude/lib/team-delegate.sh batch <team> d-<n>
#   The grant IS the Operator's typed message in the registered Supervisor window — the whole
#   message, exactly (any case; at most 7 days; `all` only alone; one final period at most):
#       delegate <questions|permissions|both|everything|no-human-needed> for <N>h|<N>d team <all|name[,name…]>
#       delegate <questions|permissions|both|everything> standing team <all|name[,name…]>
#   no-human-needed (#578) is time-bound only — at most 7 days, no standing form.
#   /delegate asks the scope and prints that line; the Operator types it. It governs both switches
#   (team-mandate.sh, team-clearance.sh): questions — the mandate part for the TeamLead's
#   no-rule / lead-unsure escalations of a question, a plan, a stop (text) ask and an unbound
#   decision (an open item); permissions — the mandate part for a lead-tier permission ask and the
#   clearance part; both — all of it. everything (#517) — both, plus class operator: every other
#   decision a TeamLead opens (an operator-tier ask the checker calls delegable, a human-only
#   escalation, a plan gate, an abandon decision, an attention item), never a batch; under it
#   every delegated reply is the decision's recommendation, else the Supervisor hands it back.
#   `revoke delegation` ends it for good; any later instruction of the three families governs again.
#   grant: reads that governing message and records both parts at once — mandate.json and, for
#   permissions / both, clearance.json unless this line's is in force (no Operator grant, no floor);
#   for questions it removes clearance.json. A later `clearance enforce …` governing the clearance
#   switch keeps its own record: grant records the mandate part only and says so. Then prints show.
#   show: the grant in force — what, term, teams, both parts — or why there is none.
#   pause: removes both records (reversible: grant records the same message again); the durable
#   end is the Operator's typed `revoke delegation`.
#   teams: the anchored teams of this machine, one per line (the /delegate team question).
#   summary [m-<id>]: every answer the Supervisor gave as a delegate under that grant (default: the
#   one in force, else the newest in the ledger), one row each — time, team and ticket, decision,
#   question, recommended, answered, class (human-only: class operator). show ends with it.
#   summary --ended: the registered Supervisor session only — under a lock, with a history that
#   reads whole (else exit 4, nothing printed or marked), the rows of every grant that no longer
#   governs, each answer once: printed answers are marked in delegated/reported.
#   ledger [<team>] [--grant m-<id>]: the decision ledgers of a no-human-needed grant (#578), every
#   run's — open items first (not done, unreachable, an interrupted answer), then the decisions,
#   each with its result or `result: pending`. show and summary print the ledger of such a grant in
#   force first; summary --ended reports each ledger entry of an ended grant once, before its rows.
#   ledger result <team> <entry id> --text "<line>": the observed effect (a commit, PR or issue) of
#   an entry, added once known — works after the grant ended.
#   not-done <team> --item … --missing …: an item left undone because the session lacks the tool
#   (an MCP server, a credential, a command the rules or guards refuse), recorded on the team's
#   active run under the no-human-needed grant in force (--run, when given, must be that run; --ref
#   names its decision or merge card); the run goes on and the item stays open for the Operator.
#   batch <team> d-<n>: the entries of a batch decision as the delegated answer binds them — one
#   read of its copy, and its sha256 (review this, never the decision's Markdown list).
#   Supervisor only, from the main checkout; a team clone is refused. The writers (summary --ended,
#   ledger result, not-done) are the registered Supervisor session's only.
# Exit 0 ok · 1 refused · 2 usage · 4 state · 7 the Operator's binding is missing
# Limit: the same-account model (.agents/reference/roles/supervisor.md → Mandate).
LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$LIB/team-lib.sh" && . "$LIB/team-lead-lib.sh" && . "$LIB/team-evidence.sh" \
  && . "$LIB/team-mandate.sh" && . "$LIB/team-clearance.sh" \
  || { echo "error: team-lib.sh, team-lead-lib.sh, team-evidence.sh, team-mandate.sh or team-clearance.sh missing" >&2; exit 4; }
set -euo pipefail

usage() { sed -n '2,52p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
die() { echo "error: $2" >&2; exit "$1"; }
case "${1:-}" in
  grant|show|pause|teams) [ $# -eq 1 ] || usage ;;
  summary) [ $# -le 2 ] || usage ;;
  ledger) [ $# -le 4 ] || { [ $# -eq 6 ] && [ "$2" = result ] && [ "$5" = --text ]; } || usage ;;
  not-done) [ $# -ge 6 ] && [ $# -le 10 ] || usage ;;
  batch) [ $# -eq 3 ] || usage ;;
  *) usage ;;
esac
# The writer is the registered Supervisor session's only — refused before anything is looked up.
[ "$*" != "summary --ended" ] || [ "${TEAM_SESSION_ROLE:-}" = Supervisor ] \
  || die 1 "summary --ended is the registered Supervisor session's only — it marks the answers it prints as reported"
MAIN="$(git rev-parse --show-toplevel 2>/dev/null)" || die 2 "not inside a git checkout"
[ ! -f "$MAIN/.agents/team/team.json" ] || die 2 "team clone — the delegation lives in the main checkout"
MF="$(mandate_file "$MAIN")"; CF="$(clearance_file "$MAIN")"
WHY="${TMPDIR:-/tmp}/delegate-why.$$"
trap 'rm -f "$WHY"' EXIT
NEED="the Operator runs /delegate and types the line it prints, as a whole message in the Supervisor window"

DD_L="$MAIN/.agents/team/delegated"
# One summary row of a ledger entry (#517).
SUMMARY_JQ='def row: (.decision + " ") as $d
  | "\(.answered_at) · \(.team) #\(.ticket // "") · \(.decision) · \(.question // "") · recommended "
    + (if (.recommendation // "") == "" then "—" else .recommendation end)
    + (if (.stage_recommendation // "") == "" then "" else " (stage: \(.stage_recommendation))" end)
    + " · answered \((.reply // "") | ltrimstr($d)) · \(.class)"
    + (if .class == "operator" then " · human-only" else "" end);'

# ledger_all → every delegated answer (the -d-<n>.json entries, never a .mandated marker or the
# reported file) as one JSON array, each with its file name.
ledger_all() {
  local x
  for x in "$DD_L"/*-d-*.json; do
    [ -f "$x" ] && jq -c --arg f "$(basename "$x")" '. + {file: $f}' "$x" 2>/dev/null || true
  done | jq -cs .
}

# One rendered line of a ledger entry (#578), given every result row; open items before decisions.
LEDGER_JQ='def dash: if (. // "") == "" then "—" else . end;
def lres($rs): .id as $i | ([$rs[] | select(.of == $i)] | sort_by(.at) | last | .text) // "pending";
def lline($rs):
  if .type == "decision" then
    "decision \(.id): \(.at) · \(.team) #\(.ticket // "") · \(.ref) · \(.tier) · asked \(.asked) · options \(.options)"
    + " · chose \(.chosen) · recommended \(.recommendation | dash) · why \(.why) · did \(.action) · result: \(lres($rs))"
  elif .type == "interrupted" then "open \(.id): \(.at) · \(.team) #\(.ticket // "") · \(.ref) · interrupted — answer not recorded"
  else "open \(.id): \(.at) · \(.team) #\(.ticket // "") · \(.ref | dash) · "
    + (if .unreachable == true then .missing else "not done — no tool: \(.missing)" end) + " — \(.item) · result: \(lres($rs))" end;
def lorder: (map(select(.type != "decision")) | sort_by(.at)) + (map(select(.type == "decision")) | sort_by(.at));'

# ledger_entries → every ledger entry of every run as one JSON array (a line that does not parse is
# skipped), plus an `interrupted` entry for each no-human-needed pin its decision never recorded.
ledger_entries() {
  local x
  { for x in "$DD_L"/*.ledger.jsonl; do
      [ -f "$x" ] && jq -cR 'fromjson? | objects' "$x" 2>/dev/null || true
    done
    for x in "$DD_L"/*-d-*.json; do
      [ -f "$x" ] && [ ! -e "$x.committed" ] || continue
      jq -c 'select(.what == "no-human-needed") | {id: .uuid, type: "interrupted", at: .answered_at, team, run,
        ticket: (.ticket // ""), mandate, ref: .decision}' "$x" 2>/dev/null || true
    done; } | jq -cs .
}

# ledger_lines <team|""> <grant id|""> — the rendered ledger, open items first. Reconciles first.
ledger_lines() {
  mandate_ledger_reconcile "$MAIN" >/dev/null 2>&1 || true
  jq -r --arg t "$1" --arg g "$2" "$LEDGER_JQ"'[.[] | select(.type == "result")] as $rs
    | [.[] | select(.type != "result" and ($t == "" or .team == $t) and ($g == "" or .mandate == $g))]
    | lorder | .[] | lline($rs)' <<<"$(ledger_entries)"
}

# sup_session <what> — the registered Supervisor session only (TEAM_SESSION_ROLE and its session id).
sup_session() {
  local sid
  sid="$(jq -r '.session_id // empty' "$MAIN/.agents/team/registry/Supervisor.json" 2>/dev/null || true)"
  [ "${TEAM_SESSION_ROLE:-}" = Supervisor ] && [ -n "$sid" ] && [ "${CLAUDE_CODE_SESSION_ID:-}" = "$sid" ] \
    || die 1 "$1 is the registered Supervisor session's only"
}

new_id() { uuidgen 2>/dev/null | tr '[:upper:]' '[:lower:]'; }

# not_done <team> --item <x> --missing <y> [--ref d-<n>|merge-<n>] [--run <run>] — one open item.
not_done() {
  local team="$1" item="" missing="" ref="" nrun="" m run tk id e
  shift
  while [ $# -gt 0 ]; do
    [ $# -ge 2 ] || usage
    case "$1" in --item) item="$2" ;; --missing) missing="$2" ;; --ref) ref="$2" ;; --run) nrun="$2" ;; *) usage ;; esac
    shift 2
  done
  [ -n "$item" ] && [ -n "$missing" ] && [[ "$item$missing" != *$'\n'* ]] || usage
  case "$ref" in ""|d-[0-9]*|merge-[0-9]*) ;; *) usage ;; esac
  sup_session "not-done"
  m="$(mandate_verified "$MAIN" 2>/dev/null)" && mandate_no_human "$m" \
    || die 1 "not-done records under a no-human-needed grant only"
  run="$(mandate_active_run "$MAIN" "$team")" || die 1 "team $team has no active run"
  [ -z "$nrun" ] || [ "$nrun" = "$run" ] || die 1 "team $team is on run $run, not $nrun — nothing recorded"
  mandate_bound "$MAIN" "$team" "$run" "$m" \
    || die 1 "the grant $(jq -r .id <<<"$m") does not cover team $team's run $run — nothing recorded"
  case "$ref" in
    d-*) [ -f "$DD_L/$team-$run-$ref.json" ] || die 1 "$ref is no delegated decision of run $run — nothing recorded" ;;
    merge-*) jq -e --arg c "$ref" '[(.cards // [])[] | .id] | index($c) != null' "$MAIN/.agents/team/merge-policy/$team-$run.json" >/dev/null 2>&1 \
               || die 1 "$ref is no merge card of run $run — nothing recorded" ;;
  esac
  tk="$(jq -r '.ticket // ""' "$MAIN/.agents/team/anchors/$team.json" 2>/dev/null || true)"
  id="$(new_id)"; [ -n "$id" ] || die 4 "no id could be made (uuidgen)"
  e="$(jq -cn --arg i "$id" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg t "$team" --arg r "$run" --arg tk "$tk" \
    --arg m "$(jq -r .id <<<"$m")" --arg ref "$ref" --arg it "$item" --arg mi "$missing" \
    '{id: $i, type: "not-done", at: $at, team: $t, run: $r, ticket: $tk, mandate: $m, ref: $ref, item: $it, missing: $mi}')"
  mandate_ledger_append "$MAIN" "$e" 2> "$WHY" || die 4 "nothing recorded — $(head -n 1 "$WHY")"
  echo "not done — no tool: $missing — recorded $id"
}

# ledger_result <team> <entry id> <line> — the observed effect of an entry.
ledger_result() {
  local team="$1" of="$2" text="$3" src e id
  [ -n "$text" ] && [[ "$text" != *$'\n'* ]] || usage
  sup_session "ledger result"
  src="$(jq -c --arg t "$team" --arg i "$of" '[.[] | select(.team == $t and .id == $i and .type != "result" and .type != "interrupted")] | first // empty' <<<"$(ledger_entries)")"
  [ -n "$src" ] || die 1 "no ledger entry $of of team $team"
  id="$(new_id)"; [ -n "$id" ] || die 4 "no id could be made (uuidgen)"
  e="$(jq -c --arg i "$id" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg x "$text" \
    '{id: $i, type: "result", at: $at, team, run, ticket: (.ticket // ""), mandate, of: .id, text: $x}' <<<"$src")"
  mandate_ledger_append "$MAIN" "$e" 2> "$WHY" || die 4 "nothing recorded — $(head -n 1 "$WHY")"
  echo "result recorded: $of — $text"
}

# batch_show <team> <d-n> — a batch decision's entries from one read of its copy in the team's
# clone (the active run), and the sha256 its delegated answer's digest binds. A reader.
batch_show() {
  local team="$1" d="$2" run clone
  [[ "$d" =~ ^d-[0-9]+$ ]] || usage
  run="$(mandate_active_run "$MAIN" "$team")" || die 1 "team $team has no active run"
  clone="$(jq -r '.clone // empty' "$MAIN/.agents/team/anchors/$team.json" 2>/dev/null || true)"
  [ -n "$clone" ] || die 1 "team $team's anchor names no clone"
  python3 -I "$LIB/team_batch.py" show --dir "$clone/.agents/team/runs/$run/decisions" --id "$d" \
    || die 1 "$d of team $team's run $run has no readable batch copy"
}

# ledger_block <grant json> — under a no-human-needed grant, its ledger first (show, summary).
ledger_block() {
  mandate_no_human "$1" || return 0
  echo "ledger (open items first):"
  ledger_lines "" "$(jq -r .id <<<"$1")"
}

# summary_rows [<grant id>] — the rows of the answers given under that grant (default: the grant in
# force, else the newest grant in the ledger), by time. Side-effect free.
summary_rows() {
  local id="${1:-}" all
  all="$(ledger_all)"
  [ -n "$id" ] || id="$(mandate_verified "$MAIN" 2>/dev/null | jq -r '.id // empty' 2>/dev/null || true)"
  [ -n "$id" ] || id="$(jq -r 'sort_by(.answered_at) | last | .mandate // empty' <<<"$all")"
  [ -n "$id" ] || return 0
  jq -r --arg m "$id" "$SUMMARY_JQ"'[.[] | select(.mandate == $m)] | sort_by(.answered_at) | .[] | row' <<<"$all"
}

# summary_ended — the writer: the answers of every grant that no longer governs, reported once.
summary_ended() {
  local sid rep="$DD_L/reported" i=0 rc=0 gid="" all sel lall lsel
  SUMMARY_LOCK="$DD_L/.summary.lock"
  sid="$(jq -r '.session_id // empty' "$MAIN/.agents/team/registry/Supervisor.json" 2>/dev/null || true)"
  [ "${TEAM_SESSION_ROLE:-}" = Supervisor ] && [ -n "$sid" ] && [ "${CLAUDE_CODE_SESSION_ID:-}" = "$sid" ] \
    || die 1 "summary --ended is the registered Supervisor session's only — it marks the answers it prints as reported"
  ( umask 077; mkdir -p "$DD_L" )
  until mkdir "$SUMMARY_LOCK" 2>/dev/null; do
    [ "$i" -lt 25 ] || die 4 "another summary --ended holds $SUMMARY_LOCK — nothing printed or marked"
    sleep 0.2; i=$((i + 1))
  done
  trap 'rm -f "$WHY"; rmdir "$SUMMARY_LOCK" 2>/dev/null || true' EXIT
  # Only a determinate state is reported: a history that does not read whole may hold the grant.
  mandate_instructions "$MAIN" >/dev/null 2>&1 || rc=$?
  [ "$rc" = 0 ] || die 4 "the Supervisor session's history cannot be read whole — nothing printed or marked; the next pass retries"
  gid="$(mandate_verified "$MAIN" 2>/dev/null | jq -r '.id // empty' 2>/dev/null || true)"
  # The ledger entries of every ended grant first (#578), each once by its id.
  mandate_ledger_reconcile "$MAIN" >/dev/null 2>&1 || true
  lall="$(ledger_entries)"
  lsel="$(jq -c --arg g "$gid" --rawfile r <(cat "$rep" 2>/dev/null || true) '
    ($r | split("\n") | map(select(. != ""))) as $done
    | [.[] | select((.type == "decision" or .type == "not-done") and .mandate != $g and (.id as $i | $done | index($i) | not))]' <<<"$lall")"
  if [ -n "$lsel" ] && [ "$lsel" != "[]" ]; then
    jq -r --argjson s "$lsel" "$LEDGER_JQ"'[.[] | select(.type == "result")] as $rs
      | $s | group_by(.mandate) | sort_by(map(.at) | min) | .[]
      | "delegation \(.[0].mandate) ended — ledger:", (lorder | .[] | lline($rs))' <<<"$lall"
  fi
  all="$(ledger_all)"
  sel="$(jq -c --arg g "$gid" --rawfile r <(cat "$rep" 2>/dev/null || true) '
    ($r | split("\n") | map(select(. != ""))) as $done
    | [.[] | select(.mandate != $g and (.file as $f | $done | index($f) | not))] | sort_by(.answered_at)' <<<"$all")"
  if [ -n "$sel" ] && [ "$sel" != "[]" ]; then
    jq -r "$SUMMARY_JQ"'group_by(.mandate) | sort_by(.[0].answered_at) | .[]
      | "delegation \(.[0].mandate) ended — answers given under it:", (.[] | row)' <<<"$sel"
  else sel="[]"; fi
  [ "$lsel" != "[]" ] && [ -n "$lsel" ] || lsel="[]"
  [ "$sel$lsel" != "[][]" ] || return 0
  ( umask 077; { jq -r '.[].id' <<<"$lsel"; jq -r '.[].file' <<<"$sel"; } >> "$rep" )
}

# show_grant — the grant in force, or why there is none.
show_grant() {
  local m c sid old
  if m="$(mandate_verified "$MAIN" 2> "$WHY")" && [ "$(jq -r '.form // ""' <<<"$m")" = grant ]; then
    jq -r "$GRANT_JQ"'"delegation \(.id): \(.what) \(term) team \(team_names)"
      + "\nquestions: " + ([.kinds[] | select(. != "permission")] | if length == 0 then "off" else "covered — " + join(", ") end)
      + "\npermissions: " + (if (.kinds | index("permission")) != null then "lead-tier asks covered" else "off" end)
      + "\n" + (if .what == "everything" then "human-only: covered — every decision a TeamLead opens (except a batch), answered with its recommendation"
        elif .what == "no-human-needed" then "human-only: covered — every decision a TeamLead opens but an overlap decision, batch decisions and the merge-policy card included, decided freely — no handback\nledger: .agents/team/delegated/<team>-<run>.ledger.jsonl — shown first\ntool boundary: what needs a tool this session lacks is recorded not done — no tool"
        else "human-only: off" end)' <<<"$m"
    if c="$(clearance_verified "$MAIN" 2> "$WHY")"; then
      if [ "$(jq -r .uuid <<<"$c")" = "$(jq -r .uuid <<<"$m")" ]; then
        jq -r "$GRANT_JQ$CLEARANCE_GRANT_LINE"'grant_line' <<<"$c"
      else
        jq -r '"clearance: a later instruction governs it — "
          + (if .standing == true then "enforcing claude standing" else "enforcing \(.hosts | join(",")) until \(.expires_at)" end)
          + " — switch \(.id): \(.words)"' <<<"$c"
      fi
      echo "clearance enforces in each stage from its next launch (the launch seal)"
    elif [ "$(jq -r .what <<<"$m")" = questions ]; then
      echo "clearance: off — the line delegates questions only"
    else
      echo "clearance: shadow — $(head -n 1 "$WHY")"
    fi
    mandate_supervisor_live "$MAIN" \
      || echo "the registered Supervisor session is not alive — the grant covers nothing until it is back"
    jq -r '"words: \(.words)"' <<<"$m"
    ledger_block "$m"
    summary_rows "$(jq -r .id <<<"$m")" | sed 's/^/answered: /'
    return 0
  fi
  echo "no delegation in force — run /delegate"
  sid="$(jq -r '.session_id // empty' "$MAIN/.agents/team/registry/Supervisor.json" 2>/dev/null || true)"
  old="$(jq -r "$GRANT_JQ"'select(session_bound) | .session_id // empty' "$MF" 2>/dev/null || true)"
  if [ -n "$old" ] && [ "$old" != "$sid" ]; then
    echo "the delegation of Supervisor session $old ended with that session — the Operator types it again"
  elif [ -n "${m:-}" ]; then
    echo "an older mandate form is in force: bash .claude/lib/team-mandate.sh show"
  fi
}

case "$1" in
  grant)
    m="$(mandate_derive "$MAIN" 2> "$WHY")" || die 7 "nothing recorded — $(head -n 1 "$WHY"). $NEED"
    [ "$(jq -r '.form // ""' <<<"$m")" = grant ] \
      || die 7 "nothing recorded — the governing instruction is no /delegate line ($(jq -r .words <<<"$m" | cut -c1-120)): record it with team-mandate.sh grant / team-clearance.sh grant, or $NEED"
    # A later instruction of another form governing the clearance switch (`clearance enforce …`)
    # replaces only that switch: its record stays, and only the mandate part is recorded here.
    cl="$(mandate_governing "$MAIN" clearance 2>/dev/null)" || cl=""
    if [ -n "$cl" ] && [ "$(jq -r .uuid <<<"$cl")" != "$(jq -r .uuid <<<"$m")" ]; then
      echo "recorded: the mandate part ($(jq -r .what <<<"$m")) only — not recorded: the clearance part, governed by a later instruction ($(jq -r .m <<<"$cl" | head -n 1 | cut -c1-120)); its own record is left as it is"
    elif [ "$(jq -r .what <<<"$m")" = questions ]; then
      rm -f "$CF"
    else
      c="$(clearance_derive "$MAIN" 2> "$WHY")" && [ "$(jq -r '.form // ""' <<<"$c")" = grant ] \
        || die 4 "nothing recorded — the clearance part does not derive: $(head -n 1 "$WHY")"
      # The switch in force is already this line's: rewriting it would change the record's bytes,
      # and with them the seal every running stage was launched under (clearance_mode → shadow).
      if v="$(clearance_verified "$MAIN" 2>/dev/null)" && [ "$(jq -r .id <<<"$v")" = "$(jq -r .id <<<"$c")" ]; then
        echo "clearance part already recorded — its record is left as it is"
      else
        lv="$(clearance_list_version "$MAIN")" && [ -n "$lv" ] || die 4 "nothing recorded — the list version cannot be computed"
        clearance_record "$MAIN" "$c" "$lv"
      fi
    fi
    mandate_record "$MAIN" "$m"
    show_grant ;;
  show) show_grant ;;
  pause)
    # Both records, whatever their form: an older clearance switch left behind would keep enforcing.
    rm -f "$MF" "$CF"
    echo "delegation paused — nothing is in force now. For the durable end the Operator types: revoke delegation" ;;
  summary)
    case "${2:-}" in
      --ended) summary_ended ;;
      "")
        ledger_block "$(mandate_verified "$MAIN" 2>/dev/null || true)"
        summary_rows ;;
      m-*) summary_rows "$2" ;;
      *) usage ;;
    esac ;;
  ledger)
    shift
    if [ "${1:-}" = result ]; then
      ledger_result "$2" "$3" "$5"
    else
      lt=""; lg=""
      while [ $# -gt 0 ]; do
        case "$1" in
          --grant) [ $# -ge 2 ] || usage; lg="$2"; shift 2 ;;
          -*) usage ;;
          *) [ -z "$lt" ] || usage; lt="$1"; shift ;;
        esac
      done
      ledger_lines "$lt" "$lg"
    fi ;;
  not-done) shift; not_done "$@" ;;
  batch) batch_show "$2" "$3" ;;
  teams)
    for f in "$MAIN"/.agents/team/anchors/*.json; do
      if [ -f "$f" ]; then basename "$f" .json; fi
    done | sort ;;
  *) usage ;;
esac
