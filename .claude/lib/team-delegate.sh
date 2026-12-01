#!/usr/bin/env bash
# The Operator's one /delegate grant to the Supervisor (#437): questions, permissions or both, for a
# term or standing, for all teams of this machine or named ones.
# Usage: bash .claude/lib/team-delegate.sh grant | show | pause | teams
#   The grant IS the Operator's typed message in the registered Supervisor window — the whole
#   message, exactly (any case; at most 7 days; `all` only alone; one final period at most):
#       delegate <questions|permissions|both> for <N>h|<N>d team <all|name[,name…]>
#       delegate <questions|permissions|both> standing team <all|name[,name…]>
#   /delegate asks the scope and prints that line; the Operator types it. It governs both switches
#   (team-mandate.sh, team-clearance.sh): questions — the mandate part for the TeamLead's
#   no-rule / lead-unsure escalations of a question, a plan, a stop (text) ask and an unbound
#   decision (an open item); permissions — the mandate part for a lead-tier permission ask and the
#   clearance part; both — all of it. `revoke delegation` ends it for good; any later instruction
#   of the three families governs again.
#   grant: reads that governing message and records both parts at once — mandate.json and, for
#   permissions / both, clearance.json unless this line's is in force (no Operator grant, no floor);
#   for questions it removes clearance.json. A later `clearance enforce …` governing the clearance
#   switch keeps its own record: grant records the mandate part only and says so. Then prints show.
#   show: the grant in force — what, term, teams, both parts — or why there is none.
#   pause: removes both records (reversible: grant records the same message again); the durable
#   end is the Operator's typed `revoke delegation`.
#   teams: the anchored teams of this machine, one per line (the /delegate team question).
#   Supervisor only, from the main checkout; a team clone is refused.
# Exit 0 ok · 1 refused · 2 usage · 4 state · 7 the Operator's binding is missing
# Limit: the same-account model (.agents/reference/roles/supervisor.md → Mandate).
LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$LIB/team-lib.sh" && . "$LIB/team-lead-lib.sh" && . "$LIB/team-evidence.sh" \
  && . "$LIB/team-mandate.sh" && . "$LIB/team-clearance.sh" \
  || { echo "error: team-lib.sh, team-lead-lib.sh, team-evidence.sh, team-mandate.sh or team-clearance.sh missing" >&2; exit 4; }
set -euo pipefail

usage() { sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
die() { echo "error: $2" >&2; exit "$1"; }
[ $# -eq 1 ] || usage
MAIN="$(git rev-parse --show-toplevel 2>/dev/null)" || die 2 "not inside a git checkout"
[ ! -f "$MAIN/.agents/team/team.json" ] || die 2 "team clone — the delegation lives in the main checkout"
MF="$(mandate_file "$MAIN")"; CF="$(clearance_file "$MAIN")"
WHY="${TMPDIR:-/tmp}/delegate-why.$$"
trap 'rm -f "$WHY"' EXIT
NEED="the Operator runs /delegate and types the line it prints, as a whole message in the Supervisor window"

# show_grant — the grant in force, or why there is none.
show_grant() {
  local m c sid old
  if m="$(mandate_verified "$MAIN" 2> "$WHY")" && [ "$(jq -r '.form // ""' <<<"$m")" = grant ]; then
    jq -r "$GRANT_JQ"'"delegation \(.id): \(.what) \(term) team \(team_names)"
      + "\nquestions: " + ([.kinds[] | select(. != "permission")] | if length == 0 then "off" else "covered — " + join(", ") end)
      + "\npermissions: " + (if (.kinds | index("permission")) != null then "lead-tier asks covered" else "off" end)' <<<"$m"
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
  teams)
    for f in "$MAIN"/.agents/team/anchors/*.json; do
      if [ -f "$f" ]; then basename "$f" .json; fi
    done | sort ;;
  *) usage ;;
esac
