#!/usr/bin/env bash
# The Operator's one /delegate grant to the Supervisor (#437): questions, permissions, both,
# everything or no-human-needed, for a term or standing, for all teams of this machine or named ones.
# Usage: bash .claude/lib/team-delegate.sh grant | show | pause | teams | summary [m-<id>|--ended]
#        bash .claude/lib/team-delegate.sh ledger [<team>] [--grant m-<id>]
#        bash .claude/lib/team-delegate.sh ledger result <team> <entry id> --text "<line>"
#        bash .claude/lib/team-delegate.sh not-done <team> --item "<x>" --missing "<y>" [--ref d-<n>|merge-<n>] [--run <run>]
#        bash .claude/lib/team-delegate.sh not-done supervisor --item "<x>" --missing "<y>" [--kind start]
#        bash .claude/lib/team-delegate.sh batch <team> d-<n>
#        bash .claude/lib/team-delegate.sh overlap <team> <run> d-<n>
#        bash .claude/lib/team-delegate.sh ticket-gate --draft <f> [--overlap <team> <run> d-<n> | --proposal <n> --text "<words>"] [--check]
#        bash .claude/lib/team-delegate.sh proposal note <n> --by <Advisor> --text "<line>" | proposal done <n> --key <key> [--words "<w>"]
#        bash .claude/lib/team-delegate.sh proposal list | proposal copy <n> --to <path>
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
#   overlap <team> <run> d-<n> (#584): run first on every `overlap finding answered` event. A
#   delegated answer (class overlap) is verified from the main checkout — the pinned choice, the
#   request, the call, both runs, the grant, the current list (team-overlap.sh check --current) —
#   then `verified: close …` names the run's PR and the host close step, or `verified:
#   merge-with-follow-up …` the follow-up and the `team-overlap.sh record --current … --delegated`
#   command; an Operator's answer prints `operator: …` (today's path); `already acted — …` when
#   the record or the close result is on file; anything else `refused: <check> — <why>` (exit 7).
#   Every run of this version writes the scope marker delegated/overlap-scope.since once: a
#   no-human-needed line typed before it never covers the overlap decision (ticket-gate excepted).
#   not-done supervisor (#637): an item of the Supervisor's own — an unattended start it held (kind
#   start) — on the grant's Supervisor ledger delegated/supervisor-<grant id>.ledger.jsonl (the
#   no-wait hook writes its kind ask rows there); under a no-human-needed grant only.
#   ticket-gate (#637): /create-task's night gate on the Supervisor path, after the draft and before
#   any tracker write. Outside the registered Supervisor session → `create: not the Supervisor
#   session`; no no-human-needed grant in force (none, paused, expired, revoked, an earlier
#   session's, another scope) → `create: no no-human-needed grant in force` (0); a grant that cannot
#   be read → exit 4, nothing created. Under the grant: --overlap passes only a verified
#   merge-with-follow-up answer (the overlap verb above) whose draft names the entry and every side
#   of its findings, one create marker per decision (delegated/<team>-<run>-<d-n>.followup; jira →
#   record it not done; none → refused); --proposal passes an open proposal whose draft title is its
#   own and whose words the Operator typed in the Supervisor window after it; anything else becomes
#   proposal <n> (delegated/proposals.jsonl, the draft in delegated/proposals/<n>.md) → exit 7.
#   A refusal prints `refused: <check> — <why>` (7). --check writes nothing.
#   proposal note|done|list|copy (#637): the registered Supervisor session's only — the Advisor's
#   one line; closed after a confirmed key (once); the open ones; a byte copy of a proposal's draft
#   to a new scratch path (under ${TMPDIR:-/tmp} or /tmp, outside the checkout; any other → exit 1). ledger, show and summary --ended print the open proposals
#   first (summary --ended: each once, `proposal:<n>` in delegated/reported), then the not-done
#   rows, the other open items, the decisions.
#   Supervisor only, from the main checkout; a team clone is refused. The writers (summary --ended,
#   ledger result, not-done, proposal) are the registered Supervisor session's only.
# Exit 0 ok · 1 refused · 2 usage · 4 state · 7 the Operator's binding is missing (ticket-gate:
# not created)
# Limit: the same-account model (.agents/reference/roles/supervisor.md → Mandate).
LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$LIB/team-lib.sh" && . "$LIB/team-lead-lib.sh" && . "$LIB/team-evidence.sh" \
  && . "$LIB/team-mandate.sh" && . "$LIB/team-clearance.sh" \
  || { echo "error: team-lib.sh, team-lead-lib.sh, team-evidence.sh, team-mandate.sh or team-clearance.sh missing" >&2; exit 4; }
set -euo pipefail

usage() { sed -n '2,86p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
die() { echo "error: $2" >&2; exit "$1"; }
case "${1:-}" in
  grant|show|pause|teams) [ $# -eq 1 ] || usage ;;
  summary) [ $# -le 2 ] || usage ;;
  ledger)
    if [ "${2:-}" = result ]; then [ $# -eq 6 ] && [ "$5" = --text ] || usage
    else [ $# -le 4 ] || usage; fi ;;
  not-done) [ $# -ge 6 ] && [ $# -le 10 ] || usage ;;
  batch) [ $# -eq 3 ] || usage ;;
  overlap) [ $# -eq 4 ] || usage ;;
  ticket-gate) [ $# -ge 3 ] && [ $# -le 9 ] || usage ;;
  proposal) [ $# -ge 2 ] && [ $# -le 7 ] || usage ;;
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
# #584: the scope marker, written once (ln: never replaced) — a no-human-needed line typed before
# this version's first run keeps the overlap decision with the Operator (mandate_covering).
# ticket-gate (#637) writes no delegation state of its own but a proposal and a follow-up marker.
if [ "$1" != ticket-gate ] && [ ! -e "$DD_L/overlap-scope.since" ]; then
  ( umask 077; mkdir -p "$DD_L" && date -u +%Y-%m-%dT%H:%M:%SZ > "$DD_L/.overlap-scope.$$" \
      && ln "$DD_L/.overlap-scope.$$" "$DD_L/overlap-scope.since"; rm -f "$DD_L/.overlap-scope.$$" ) 2>/dev/null || true
fi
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
  elif .type == "not-done" and .kind == "ask" then "open \(.id): \(.at) · Supervisor · not done — needs the Operator: \(.item) · result: \(lres($rs))"
  elif .type == "not-done" and .kind == "start" then "open \(.id): \(.at) · Supervisor · \(.missing): \(.item) · result: \(lres($rs))"
  else "open \(.id): \(.at) · \(.team) #\(.ticket // "") · \(.ref | dash) · "
    + (if .unreachable == true then .missing else "not done — no tool: \(.missing)" end) + " — \(.item) · result: \(lres($rs))" end;
# #637: the not-done rows (of the Supervisor and of the teams), then the other open items
# (unreachable, interrupted), then the decisions; by time within each.
def lrank: if .type == "decision" then 3 elif .unreachable == true then 2 elif .type == "not-done" then 1 else 2 end;
def lorder: sort_by([lrank, .at]);'

# The proposals of the night gate (#637): one JSON row per event in delegated/proposals.jsonl —
# proposal {n, at, sid, tline, mandate, tracker, title, draft}, assessment {of, by, text, at},
# done {of, key, words, at}.
PF="$DD_L/proposals.jsonl"
PROP_JQ='def popen($rs): . as $p | ([$rs[] | select(.type == "done" and .of == $p.n)] | length) == 0;
def pline($rs): . as $p | "proposal \(.n): \(.title) · advisor: "
  + (([$rs[] | select(.type == "assessment" and .of == $p.n)] | last | .text) // "pending") + " · draft \(.draft)";'
prop_rows() {  # every readable row of the proposals file, as one JSON array
  if [ -f "$PF" ]; then jq -cR 'fromjson? | objects' "$PF" 2>/dev/null | jq -cs . 2>/dev/null || echo '[]'; else echo '[]'; fi
}
prop_lock() {  # the proposals lock, held until the script exits
  local i=0
  ( umask 077; mkdir -p "$DD_L" ) 2>/dev/null || die 4 "no delegation directory — nothing written"
  until mkdir "$PF.lock" 2>/dev/null; do
    [ "$i" -lt 25 ] || die 4 "another writer holds $PF.lock — nothing written"
    sleep 0.2; i=$((i + 1))
  done
  trap 'rm -f "$WHY"; rmdir "$PF.lock" 2>/dev/null || true' EXIT
}
prop_append() { ( umask 077; jq -c . <<<"$1" >> "$PF" ) 2>/dev/null || die 4 "the proposals file could not be written"; }
# prop_open_lines <grant id|""> — one line per open proposal (of that grant).
prop_open_lines() {
  jq -r --arg g "$1" "$PROP_JQ"'. as $rs | [.[] | select(.type == "proposal" and ($g == "" or .mandate == $g)) | select(popen($rs))]
    | sort_by(.n) | .[] | pline($rs)' <<<"$(prop_rows)"
}
# proposals_block <grant id|""> — the open proposals (of that grant), under their heading.
proposals_block() {
  local out
  out="$(prop_open_lines "$1")"
  [ -z "$out" ] || { echo "proposals (open):"; printf '%s\n' "$out"; }
}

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

# is_sup_session — rc 0 in the registered Supervisor session only (TEAM_SESSION_ROLE and its session id).
is_sup_session() {
  local sid
  sid="$(jq -r '.session_id // empty' "$MAIN/.agents/team/registry/Supervisor.json" 2>/dev/null || true)"
  [ "${TEAM_SESSION_ROLE:-}" = Supervisor ] && [ -n "$sid" ] && [ "${CLAUDE_CODE_SESSION_ID:-}" = "$sid" ]
}
# sup_session <what> [<why>] — dies outside the registered Supervisor session.
sup_session() { is_sup_session || die 1 "$1 is the registered Supervisor session's only${2:+ — $2}"; }

# not_done <team> --item <x> --missing <y> [--ref d-<n>|merge-<n>] [--run <run>] — one open item.
not_done() {
  local team="$1" item="" missing="" ref="" nrun="" kind="" m run tk id e gid
  shift
  while [ $# -gt 0 ]; do
    [ $# -ge 2 ] || usage
    case "$1" in --item) item="$2" ;; --missing) missing="$2" ;; --ref) ref="$2" ;; --run) nrun="$2" ;; --kind) kind="$2" ;; *) usage ;; esac
    shift 2
  done
  [ -n "$item" ] && [ -n "$missing" ] && [[ "$item$missing" != *$'\n'* ]] || usage
  case "$ref" in ""|d-[0-9]*|merge-[0-9]*) ;; *) usage ;; esac
  if [ "$team" = supervisor ]; then
    [ -z "$ref" ] && [ -z "$nrun" ] && [ "${kind:-start}" = start ] || usage
  else
    [ -z "$kind" ] || usage
  fi
  sup_session "not-done"
  m="$(mandate_verified "$MAIN" 2>/dev/null)" && mandate_no_human "$m" \
    || die 1 "not-done records under a no-human-needed grant only"
  # #637: an item of the Supervisor's own, on the grant's Supervisor ledger (team supervisor, run = the grant id).
  if [ "$team" = supervisor ]; then
    gid="$(jq -r .id <<<"$m")"
    id="$(new_uuid)"; [ -n "$id" ] || die 4 "no id could be made (new_uuid)"
    e="$(jq -cn --arg i "$id" --arg at "$(team_utc)" --arg g "$gid" --arg it "$item" --arg mi "$missing" \
      '{id: $i, type: "not-done", kind: "start", at: $at, team: "supervisor", run: $g, ticket: "", mandate: $g, ref: "", item: $it, missing: $mi}')"
    mandate_ledger_append "$MAIN" "$e" 2> "$WHY" || die 4 "nothing recorded — $(head -n 1 "$WHY")"
    echo "not done — $missing: $item — recorded $id"
    return 0
  fi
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
  id="$(new_uuid)"; [ -n "$id" ] || die 4 "no id could be made (new_uuid)"
  e="$(jq -cn --arg i "$id" --arg at "$(team_utc)" --arg t "$team" --arg r "$run" --arg tk "$tk" \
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
  id="$(new_uuid)"; [ -n "$id" ] || die 4 "no id could be made (new_uuid)"
  e="$(jq -c --arg i "$id" --arg at "$(team_utc)" --arg x "$text" \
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
  proposals_block "$(jq -r .id <<<"$1")"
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
  local rep="$DD_L/reported" i=0 rc=0 gid="" all sel lall lsel prows psel
  SUMMARY_LOCK="$DD_L/.summary.lock"
  sup_session "summary --ended" "it marks the answers it prints as reported"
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
  # The open proposals of every ended grant first (#637), each once by proposal:<n>.
  prows="$(prop_rows)"
  psel="$(jq -c --arg g "$gid" --rawfile r <(cat "$rep" 2>/dev/null || true) "$PROP_JQ"'
    ($r | split("\n") | map(select(. != ""))) as $done | . as $rs
    | [.[] | select(.type == "proposal" and .mandate != $g and ("proposal:\(.n)" as $k | $done | index($k) | not))
       | select(popen($rs))] | sort_by(.n)' <<<"$prows")"
  if [ -n "$psel" ] && [ "$psel" != "[]" ]; then
    jq -r --argjson rs "$prows" "$PROP_JQ"'group_by(.mandate) | sort_by(map(.n) | min) | .[]
      | "delegation \(.[0].mandate) ended — proposals:", (.[] | pline($rs))' <<<"$psel"
  else psel="[]"; fi
  # The ledger entries of every ended grant (#578), each once by its id.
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
  [ "$sel$lsel$psel" != "[][][]" ] || return 0
  ( umask 077; { jq -r '.[] | "proposal:\(.n)"' <<<"$psel"; jq -r '.[].id' <<<"$lsel"; jq -r '.[].file' <<<"$sel"; } >> "$rep" )
}

# show_grant — the grant in force, or why there is none.
show_grant() {
  local m c sid old
  if m="$(mandate_verified "$MAIN" 2> "$WHY")" && [ "$(jq -r '.form // ""' <<<"$m")" = grant ]; then
    jq -r "$GRANT_JQ"'"delegation \(.id): \(.what) \(term) team \(team_names)"
      + "\nquestions: " + ([.kinds[] | select(. != "permission")] | if length == 0 then "off" else "covered — " + join(", ") end)
      + "\npermissions: " + (if (.kinds | index("permission")) != null then "lead-tier asks covered" else "off" end)
      + "\n" + (if .what == "everything" then "human-only: covered — every decision a TeamLead opens (except a batch and an overlap decision), answered with its recommendation\nscope everything is retired from /delegate (#631) — this line still works until it ends; /delegate offers no-human-needed or questions & permissions"
        elif .what == "no-human-needed" then "human-only: covered — every decision a TeamLead opens, batch decisions, the merge-policy card and the overlap decision of a ready run included, decided freely — no handback; an overlap answer is acted on only after team-delegate.sh overlap verifies it\nledger: .agents/team/delegated/<team>-<run>.ledger.jsonl — shown first\ntool boundary: what needs a tool this session lacks is recorded not done — no tool"
        elif .what == "both" then "human-only: off — questions & permissions"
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

ov_refuse() { echo "refused: $1"; exit 7; }

# overlap_verb <team> <run> <d-n> — #584: what the Supervisor may do with an answered overlap
# decision of the team's active run. A reader that names the next step; it never closes a PR.
overlap_verb() {
  local team="$1" run="$2" d="$3" ar clone f lf x e u via led ent ck out lst ans rref rec pr br ln
  [[ "$d" =~ ^d-[0-9]+$ ]] || ov_refuse "choice — the decision id must be d-<n>"
  ar="$(mandate_active_run "$MAIN" "$team" 2>/dev/null)" && [ "$ar" = "$run" ] \
    || ov_refuse "run — $run is not team $team's active run"
  clone="$(jq -r '.clone // empty' "$MAIN/.agents/team/anchors/$team.json" 2>/dev/null || true)"
  f="$clone/.agents/team/runs/$run/decisions/$d.md"
  [ -n "$clone" ] && [ -f "$f" ] || ov_refuse "choice — no decision $d in team $team's run $run"
  lf="$DD_L/$team-$run-$d.json"
  # Acted on already: its delegated overlap record, or a result row on the pinned answer.
  for x in "$MAIN"/.agents/team/overlap/*.json; do
    case "$x" in *.starter.json|*.list-*) continue ;; esac
    [ -f "$x" ] || continue
    e="$(jq -r --arg t "$team" --arg r "$run" --arg d "$d" '[(.reviews // [])[] | objects
      | select((.delegated | type) == "object" and .delegated.team == $t and .delegated.run == $r and .delegated.decision == $d)]
      | last | .id // empty' "$x" 2>/dev/null || true)"
    [ -z "$e" ] || { echo "already acted — $e ($(basename "$x"))"; return 0; }
  done
  if [ -f "$lf" ]; then
    u="$(jq -r '.uuid // ""' "$lf" 2>/dev/null || true)"
    e="$(jq -rR --arg u "$u" 'fromjson? | select(type == "object" and .type == "result" and .of == $u) | .text' \
      "$DD_L/$team-$run.ledger.jsonl" 2>/dev/null | tail -n 1 || true)"
    [ -z "$u" ] || [ -z "$e" ] || { echo "already acted — result: $e"; return 0; }
  fi
  via="$(mandate_dfm "$f" answered_via)"
  if [ ! -f "$lf" ]; then
    case "$via" in
      supervisor-delegated*) ov_refuse "inconsistent evidence — $d reads answered_via $via with no pinned delegated answer" ;;
      "teamlead-ask "*|"teamlead-window "*|terminal*|"supervisor-window "*)
        if [ "$(sed -n '/^## Options$/,/^## /s/^- //p' "$f" | paste -sd '|' -)" = "close|merge-with-follow-up" ] \
           && [ "$(mandate_dfm "$f" source)" = teamlead-notes.md ]; then
          case "$(mandate_dfm "$f" status)" in answered|resolved)
            echo "operator: $d has no delegated answer — act on the Operator's answer as today"; return 0 ;;
          esac
        fi ;;
    esac
    ov_refuse "inconsistent evidence — $d is no answered overlap decision (answered_via ${via:-none}, no pinned delegated answer)"
  fi
  case "$via" in "supervisor-delegated "*) ;;
    *) ov_refuse "inconsistent evidence — a delegated answer is pinned for $d, but the decision reads answered_via ${via:-none}" ;;
  esac
  led="$(mandate_dfm "$f" overlap_ledger)"; ent="$(mandate_dfm "$f" overlap_entry)"
  ck="$(mandate_overlap_entry "$MAIN" "$led" "$ent" 2>/dev/null | jq -r '.team // empty' 2>/dev/null || true)"
  [ -n "$ck" ] || ov_refuse "request — the finding of $d ($led $ent) is not on the overlap ledger"
  out="$(mandate_overlap_verified "$MAIN" "$clone" "$team" "$run" "$d" "$ck" "" 2> "$WHY")" || ov_refuse "$(head -n 1 "$WHY")"
  # The list the merge path computes now (its current tips): the check exits 3 or 4 on a due list.
  lst="$( { (cd "$MAIN" && bash "$LIB/team-overlap.sh" check "$ck" --current 2>/dev/null) || true; } | sed -n 's/^list: //p' | tail -n 1)"
  [ -n "$lst" ] || ov_refuse "list — team-overlap.sh check $ck --current printed no list"
  out="$(mandate_overlap_verified "$MAIN" "$clone" "$team" "$run" "$d" "$ck" "$lst" 2> "$WHY")" || ov_refuse "$(head -n 1 "$WHY")"
  ans="$(cut -f1 <<<"$out")"; u="$(cut -f6 <<<"$out")"
  if [ "$ans" = close ]; then
    rref="$(team_run_ref "$clone/.agents/team" "$run")"
    rec="$(cd "$clone" 2>/dev/null && team_accepted_record "$rref" qa || true)"
    [ -n "$rec" ] && [ -f "$rec" ] && [ "$(jq -r '.verdict // ""' "$rec" 2>/dev/null)" = done ] \
      || ov_refuse "pr — run $run has no accepted qa record"
    pr="$(jq -r '.pr_id // empty' "$rec" 2>/dev/null || true)"; [ -n "$pr" ] || ov_refuse "pr — the qa record of run $run names no PR"
    br="$(jq -r '.branch // ""' "$clone/.agents/team/team.json")"; ln="$(jq -r '.line // ""' "$clone/.agents/team/team.json")"
    (cd "$clone" && TEAM_PR_PROFILE_ROOT="$MAIN" bash "$LIB/team-pr.sh" identity "$pr" "$br" "$ln") > /dev/null 2> "$WHY" \
      || ov_refuse "pr — PR $pr is not run $run's open PR on $br → $ln ($(tail -n 1 "$WHY"))"
    echo "verified: close — team $team run $run PR $pr — close it unmerged on the host (gh pr close $pr | Azure DevOps Abandon), then: bash .claude/lib/team-delegate.sh ledger result $team $u --text \"PR $pr closed unmerged\""
  else
    echo "verified: merge-with-follow-up — file the follow-up (/create-task), then: bash .claude/lib/team-overlap.sh record $ck --current --list $lst --by Supervisor --note \"merge with follow-up <key> — $ent\" --delegated $team $run $d, then: bash .claude/lib/team-delegate.sh ledger result $team $u --text \"<record id> — follow-up <key>\""
  fi
}

# has_word <text> <word> — the text holds the word whole (no letter, digit or _ on either side).
has_word() {
  jq -Rse --arg w "$2" 'def esc: gsub("(?<c>[\\\\.^$|?*+()\\[\\]{}])"; "\\\(.c)");
    test("(^|[^A-Za-z0-9_])" + ($w | esc) + "([^A-Za-z0-9_]|$)")' <<<"$1" >/dev/null 2>&1
}
draft_title() { { sed -n 's/^# //p' "$1" | head -n 1 | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'; } 2>/dev/null || true; }
tracker_kind() { { (cd "$MAIN" && bash "$LIB/team-tracker.sh" which) 2>/dev/null | sed -n 's/^tracker=//p' | head -n 1; } || true; }

# gate_overlap <team> <run> <d-n> <draft> <check> — a follow-up of a verified merge-with-follow-up answer.
gate_overlap() {
  local team="$1" run="$2" d="$3" draft="$4" check="$5" out first pin led ent e pub s w tr mk fu tmp
  out="$( (overlap_verb "$team" "$run" "$d") 2>&1 )" || true
  first="$(head -n 1 <<<"$out")"
  case "$first" in "verified: merge-with-follow-up — "*) ;; *) ov_refuse "verify — ${first:-the overlap verifier printed nothing}" ;; esac
  # The published part: title and body, never the intent or the marker line.
  pub="$(grep -v -e '^<!-- create-task-intent:' -e '^<!-- create-task:' "$draft" || true)"
  pin="$DD_L/$team-$run-$d.json"
  led="$(jq -r '.overlap.ledger // empty' "$pin" 2>/dev/null || true)"; ent="$(jq -r '.overlap.entry // empty' "$pin" 2>/dev/null || true)"
  e="$(mandate_overlap_entry "$MAIN" "$led" "$ent" 2>/dev/null || true)"
  [ -n "$e" ] && jq -e '((.reader.findings // []) | length) > 0' <<<"$e" >/dev/null 2>&1 || ov_refuse "entry — no findings"
  has_word "$pub" "$ent" || ov_refuse "entry — the draft does not name the overlap entry $ent"
  while IFS= read -r s; do
    [ -n "$s" ] || continue
    case "$s" in *[!0-9]*) w="$s" ;; *) w="#$s" ;; esac
    has_word "$pub" "$w" || ov_refuse "tickets — the draft does not name $w"
  done < <(jq -r '[(.reader.findings // [])[] | (.tickets // [])[] | tostring | gsub("^\\s+|\\s+$"; "")] | unique | .[]' <<<"$e")
  tr="$(tracker_kind)"
  case "$tr" in
    jira) echo "create: overlap answer $team $run $d — jira: record it not done, the create needs the Operator"; return 0 ;;
    none) ov_refuse "tracker — none: /create-task refuses it before the gate" ;;
    github) ;;
    *) die 4 "the tracker cannot be read — not created" ;;
  esac
  mk="$(grep '^<!-- create-task:' "$draft" | tail -n 1 || true)"
  [ -n "$mk" ] || ov_refuse "marker — the draft has no <!-- create-task: line"
  fu="$DD_L/$team-$run-$d.followup"
  if [ -z "$check" ] && [ ! -f "$fu" ]; then
    # One creation identity per decision: written once (ln never replaces); the winner is whatever
    # the file holds after the link, compared below on every path.
    tmp="$DD_L/.followup.$$"
    ( umask 077; mkdir -p "$DD_L" && printf '%s\n' "$mk" > "$tmp" ) 2>/dev/null || die 4 "the follow-up marker could not be written — not created"
    ln "$tmp" "$fu" 2>/dev/null || true
    rm -f "$tmp"
    [ -f "$fu" ] || die 4 "the follow-up marker could not be written — not created"
  fi
  # After the reservation, so a call that lost the race to another marker is refused too; a retry
  # of the same draft passes.
  if [ -f "$fu" ] && [ "$(head -n 1 "$fu")" != "$mk" ]; then
    ov_refuse "followed-up — $d already has a follow-up draft ($(head -n 1 "$fu"))"
  fi
  echo "create: overlap answer $team $run $d"
}

# gate_proposal <n> <words> <draft> <session> — a proposal the Operator answered while present.
gate_proposal() {
  local n="$1" text="$2" draft="$3" sid="$4" rows row tr at psid tl since u ln
  [ -n "$(printf '%s' "$text" | tr -d '[:space:]')" ] || ov_refuse "words — --text holds no words"
  prop_lock
  rows="$(prop_rows)"
  row="$(jq -c --argjson n "$n" '[.[] | select(.type == "proposal" and .n == $n)] | first // empty' <<<"$rows")"
  [ -n "$row" ] || ov_refuse "proposal — no proposal $n"
  jq -e --argjson n "$n" 'any(.[]; .type == "done" and .of == $n)' <<<"$rows" >/dev/null && ov_refuse "proposal — proposal $n is done"
  [ "$(draft_title "$draft")" = "$(jq -r '.title // ""' <<<"$row")" ] \
    || ov_refuse "draft — the draft's title is not proposal $n's ($(jq -r '.title // ""' <<<"$row"))"
  tr="$(mandate_transcript "$MAIN" 2>/dev/null)" || die 4 "the Supervisor's history cannot be read — not created"
  at="$(jq -r '.at // ""' <<<"$row")"; psid="$(jq -r '.sid // ""' <<<"$row")"; tl="$(jq -r '.tline // 0' <<<"$row")"
  # The same session: after the proposal's line (its whole-second time alone lets an earlier message of
  # that second through); a later session: from the next second on.
  if [ "$psid" = "$sid" ]; then since="$at"
  else since="$(jq -rn --arg a "$at" '$a | fromdateiso8601 + 1 | todateiso8601' 2>/dev/null || true)"; fi
  [ -n "$since" ] || die 4 "proposal $n has no readable time — not created"
  u="$(team_evidence_match "$tr" "$text" "$since" "$n" "")"
  if [ -n "$u" ] && [ "$psid" = "$sid" ]; then
    ln="$(jq -rR '(fromjson? // {}) | if type == "object" then (.uuid // "" | tostring) else "" end' "$tr" 2>/dev/null \
      | grep -nxF -- "$u" | tail -n 1 | cut -d: -f1 || true)"
    [ -n "$ln" ] && [ "$ln" -gt "$tl" ] || u=""
  fi
  [ -n "$u" ] || ov_refuse "presence — no message the Operator typed after proposal $n holds those words"
  echo "create: proposal $n — the Operator's words on file"
}

# gate_propose <draft> <check> <session> <grant id> — anything else: a numbered proposal, not created.
gate_propose() {
  local draft="$1" n tr tl tk row
  [ -z "$2" ] || { echo "would propose — not created"; exit 7; }
  prop_lock
  n="$(jq -r '[.[] | select(.type == "proposal") | .n] | max // 0' <<<"$(prop_rows)")"; n=$((n + 1))
  ( umask 077; mkdir -p "$DD_L/proposals" && cp "$draft" "$DD_L/proposals/$n.md" ) 2>/dev/null \
    || die 4 "the draft could not be stored — not created"
  tl=0; tr="$(mandate_transcript "$MAIN" 2>/dev/null || true)"
  [ -z "$tr" ] || tl="$(wc -l < "$tr" | tr -d ' ')"
  tk="$(tracker_kind)"
  row="$(jq -cn --argjson n "$n" --arg at "$(team_utc)" --arg s "$3" --argjson tl "${tl:-0}" --arg m "$4" --arg tk "$tk" \
    --arg ti "$(draft_title "$draft")" --arg d ".agents/team/delegated/proposals/$n.md" \
    '{type: "proposal", n: $n, at: $at, sid: $s, tline: $tl, mandate: $m, tracker: $tk, title: $ti, draft: $d}')"
  prop_append "$row"
  echo "proposed $n — not created; the Operator decides in the morning report"
  exit 7
}

# ticket_gate <args> — /create-task's night gate on the Supervisor path (#637).
ticket_gate() {
  local draft="" ot="" orun="" od="" pn="" ptext="" hasp="" check="" m st
  while [ $# -gt 0 ]; do
    case "$1" in
      --draft) [ $# -ge 2 ] || usage; draft="$2"; shift 2 ;;
      --overlap) [ $# -ge 4 ] || usage; ot="$2"; orun="$3"; od="$4"; shift 4 ;;
      --proposal) [ $# -ge 2 ] || usage; pn="$2"; shift 2 ;;
      --text) [ $# -ge 2 ] || usage; ptext="$2"; hasp=1; shift 2 ;;
      --check) check=1; shift ;;
      *) usage ;;
    esac
  done
  [ -n "$draft" ] && { [ -z "$ot" ] || [ -z "$pn" ]; } || usage
  if [ -n "$pn" ]; then [[ "$pn" =~ ^[1-9][0-9]*$ ]] && [ -n "$hasp" ] || usage; else [ -z "$hasp" ] || usage; fi
  [ -f "$draft" ] && [ -r "$draft" ] || die 2 "no readable draft $draft"
  is_sup_session || { echo "create: not the Supervisor session"; return 0; }
  if m="$(mandate_verified "$MAIN" 2>/dev/null)"; then
    mandate_no_human "$m" || { echo "create: no no-human-needed grant in force"; return 0; }
  else
    # No grant verifies: only a determinate answer of the status reader lets the draft through.
    st="$( (cd "$MAIN" && bash "$LIB/team-delegate-status.sh") 2>/dev/null | jq -r '.reason // empty' 2>/dev/null || true)"
    case "$st" in
      none|paused|expired|revoked|previous-session) echo "create: no no-human-needed grant in force"; return 0 ;;
    esac
    die 4 "the grant cannot be read — not created"
  fi
  if [ -n "$ot" ]; then gate_overlap "$ot" "$orun" "$od" "$draft" "$check"
  elif [ -n "$pn" ]; then gate_proposal "$pn" "$ptext" "$draft" "$CLAUDE_CODE_SESSION_ID"
  else gate_propose "$draft" "$check" "$CLAUDE_CODE_SESSION_ID" "$(jq -r .id <<<"$m")"; fi
}

# proposal_verb note|done|list|copy … — the registered Supervisor session's proposal verbs (#637).
proposal_verb() {
  local v="$1" n="${2:-}" rows row
  sup_session "proposal"
  case "$v" in
    list) [ $# -eq 1 ] || usage
      prop_open_lines ""
      return 0 ;;
    note) [ $# -eq 6 ] && [ "$3" = --by ] && [ "$5" = --text ] && [ -n "$4" ] && [ -n "$6" ] && [[ "$4$6" != *$'\n'* ]] || usage ;;
    done) { [ $# -eq 4 ] || { [ $# -eq 6 ] && [ "$5" = --words ]; }; } && [ "$3" = --key ] && [ -n "$4" ] && [[ "$4${6:-}" != *$'\n'* ]] || usage ;;
    copy) [ $# -eq 4 ] && [ "$3" = --to ] && [ -n "$4" ] || usage ;;
    *) usage ;;
  esac
  [[ "$n" =~ ^[1-9][0-9]*$ ]] || usage
  if [ "$v" = copy ]; then
    local src="$DD_L/proposals/$n.md" dir tmp root ok=""
    [ -f "$src" ] || die 1 "no draft of proposal $n"
    [ ! -e "$4" ] && [ ! -L "$4" ] || die 1 "$4 exists — nothing copied"
    dir="$(cd "$(dirname "$4")" 2>/dev/null && pwd -P)" || die 1 "no directory for $4"
    # Only a scratch target: its physical directory under the physical ${TMPDIR:-/tmp} or /tmp, and
    # never inside the checkout (a checkout kept under /tmp included) — the Supervisor runs this
    # unprompted at night.
    for tmp in "${TMPDIR:-/tmp}" /tmp; do
      tmp="$(cd "$tmp" 2>/dev/null && pwd -P)" && [ "$tmp" != / ] || continue
      case "$dir/" in "$tmp/"*) ok=1 ;; esac
    done
    root="$(cd "$MAIN" && pwd -P)" || root="$MAIN"
    case "$dir/" in "$root/"*) ok="" ;; esac
    [ -n "$ok" ] || { echo "refused: target — $4 is not a scratch path under \${TMPDIR:-/tmp} or /tmp outside the checkout — nothing copied"; exit 1; }
    cp "$src" "$4" || die 4 "the copy failed"
    echo "copied: proposal $n → $4"
    return 0
  fi
  prop_lock
  rows="$(prop_rows)"
  row="$(jq -c --argjson n "$n" '[.[] | select(.type == "proposal" and .n == $n)] | first // empty' <<<"$rows")"
  [ -n "$row" ] || die 1 "no proposal $n"
  if jq -e --argjson n "$n" 'any(.[]; .type == "done" and .of == $n)' <<<"$rows" >/dev/null; then
    die 1 "already done — proposal $n ($(jq -r --argjson n "$n" '[.[] | select(.type == "done" and .of == $n)] | first | .key' <<<"$rows"))"
  fi
  if [ "$v" = note ]; then
    prop_append "$(jq -cn --argjson n "$n" --arg b "$4" --arg x "$6" --arg at "$(team_utc)" '{type: "assessment", of: $n, by: $b, text: $x, at: $at}')"
    echo "proposal $n: advisor line recorded"
  else
    prop_append "$(jq -cn --argjson n "$n" --arg k "$4" --arg w "${6:-}" --arg at "$(team_utc)" '{type: "done", of: $n, key: $k, words: $w, at: $at}')"
    echo "proposal $n done — $4"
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
      [ -n "$lt" ] || proposals_block "$lg"
      ledger_lines "$lt" "$lg"
    fi ;;
  not-done) shift; not_done "$@" ;;
  batch) batch_show "$2" "$3" ;;
  overlap) overlap_verb "$2" "$3" "$4" ;;
  ticket-gate) shift; ticket_gate "$@" ;;
  proposal) shift; proposal_verb "$@" ;;
  teams)
    for f in "$MAIN"/.agents/team/anchors/*.json; do
      if [ -f "$f" ]; then basename "$f" .json; fi
    done | sort ;;
  *) usage ;;
esac
