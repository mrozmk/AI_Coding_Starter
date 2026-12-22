#!/usr/bin/env bash
# Shared per-run TeamLead helpers: the doorbell (the one transport seam a session driver replaces)
# and ending a role session safely. Sourced after team-lib.sh, never executed; the caller sets its
# own shell options. Sourced from the MAIN checkout by team-run.sh; team-lead.sh and the hooks
# source their own checkout's copy. Bash 3.2. Contract: .agents/reference/team-lead.md
TEAM_LEAD_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$TEAM_LEAD_LIB/team-send-lock.sh"

# The per-run TeamLead's identity: field of teamlead.json, and the caller check — role env
# TeamLead + teamlead.json of the current run (+ the hook's session_id, when given).
team_lead_json() { jq -r --arg f "$1" '.[$f] // empty' "$(team_dir)/teamlead.json" 2>/dev/null; }
team_lead_caller() {
  local d r; [ "${TEAM_SESSION_ROLE:-}" = TeamLead ] && d="$(team_dir 2>/dev/null)" || return 1
  r="$(cat "$d/run" 2>/dev/null)"; [ -n "$r" ] && [ "$(team_lead_json run)" = "$r" ] || return 1
  [ -z "${1:-}" ] || [ "$1" = "$(team_lead_json session_id)" ]
}

# team_pane_idle <tmux name> → 0 when the pane shows a recognised empty idle input. On an open
# prompt Enter would approve the focused option, so keys go only on this.
team_pane_idle() {
  team_pane "$1" 40 | python3 -I "$TEAM_LEAD_LIB/team_prompt.py" parse \
    | jq -e '.complete and .kind == "none" and .input_empty == true' >/dev/null 2>&1
}

# team_end_session <team dir> <tmux name> <lock role> <exit wait secs> → 0 ended (or never ran),
# 1 still alive. /exit + Enter only on an idle input and under the send lock, else a kill.
team_end_session() {
  # The driver's graceful kill (session-host-lib.sh sh_kill): the same lock, log and messages; the
  # lock role is the address's role, which every caller passes as <lock role>.
  sh_kill "$2" --team-dir "$1" --owner "runner pid=$$" --graceful "$4"
}

# team_session_doorbell <team dir> <role> <one line> — wake a role session. First Claude's
# messaging socket from the session's own registration (draft- and dialog-safe); else send-keys
# on an idle empty input under the send lock; else skip and log. Pending work is derived from
# files, so a lost doorbell only delays. Always returns 0.
team_session_doorbell() {
  local td="$1" role="$2" name
  name="$(team_tmux_name "$(jq -r '.team // empty' "$td/team.json" 2>/dev/null)" "$role")"
  # The driver's doorbell (sh_send): socket → idle input under the send lock → skip and log.
  sh_send "$name" "$3" --team-dir "$td" >/dev/null 2>&1 || true
  return 0
}

# team_lead_trusted <main> <clone> <run> [session id] → "<session id>\t<config dir>" of a lead
# session of <run> recorded by the runner in the main checkout's anchor (found by the clone's
# physical path, never by a clone-written name); no id → the anchor's current_id. rc 1 otherwise.
team_lead_trusted() {
  local phys anc="" x sess
  phys="$(cd "$2" 2>/dev/null && pwd -P)" || return 1
  for x in "$1"/.agents/team/anchors/*.json; do
    [ -f "$x" ] && [ "$(jq -r '.clone // ""' "$x" 2>/dev/null)" = "$phys" ] || continue
    [ -z "$anc" ] || return 1; anc="$x"
  done
  # A run launched by a runner from before lead_sessions (no anchor here, or another run):
  # the clone's teamlead.json, marked legacy. It is no evidence any more (#620): every caller —
  # the typed window, the dialog, the decision channel, the hook's re-check — refuses a legacy line.
  if [ -z "$anc" ] || ! jq -e --arg r "$3" '.lead_sessions.run == $r' "$anc" >/dev/null 2>&1; then
    jq -er '"\(.session_id)\t\(.claude_config_dir // "")\tlegacy"' "$2/.agents/team/teamlead.json" 2>/dev/null
    return
  fi
  sess="${4:-$(jq -r '.lead_sessions.current_id // ""' "$anc")}"
  jq -er --arg s "$sess" 'select(.lead_sessions.ids | index($s)) | "\($s)\t\(.lead_sessions.config_dir // "")"' "$anc"
}

# team_anchor_team <main> <clone> → "<team>\t<run>" of the one anchor in the main checkout whose
# clone is this clone's physical path (<run>: the anchor's active run); rc 1 on none or several.
team_anchor_team() {
  local phys anc="" x
  phys="$(cd "$2" 2>/dev/null && pwd -P)" || return 1
  for x in "$1"/.agents/team/anchors/*.json; do
    [ -f "$x" ] && [ "$(jq -r '.clone // ""' "$x" 2>/dev/null)" = "$phys" ] || continue
    [ -z "$anc" ] || return 1; anc="$x"
  done
  [ -n "$anc" ] || return 1
  # .run is set at a stage launch; before the mode choice only the lead's launch named the run.
  jq -er 'select((.team // "") != "") | "\(.team)\t\(if (.run // "") != "" then .run else (.lead_sessions.run // "") end)"' "$anc" 2>/dev/null
}

# team_supervisor_home <main> → the Claude config dir of the Supervisor's transcript: the declared
# .claude/claude-profile, else ~/.claude — never the caller's CLAUDE_CONFIG_DIR. rc 1: unresolvable.
team_supervisor_home() {
  local c; c="$(CLAUDE_CONFIG_DIR="" team_claude_home "$1")" || return 1
  printf '%s\n' "${c:-$HOME/.claude}"
}

# team_run_floor <run id> [<created_at>] → the later of <created_at> and the run's start
# (YYYY-MM-DDTHH:MM:SSZ, from <team>-<YYYYMMDD>-<HHMMSS>); either alone when the other is empty or
# the id carries no such suffix — the relay's evidence floor, for the writer and the hook alike.
team_run_floor() {
  local f="${2:-}" rf=""
  if [[ "$1" =~ -([0-9]{4})([0-9]{2})([0-9]{2})-([0-9]{2})([0-9]{2})([0-9]{2})$ ]]; then
    rf="${BASH_REMATCH[1]}-${BASH_REMATCH[2]}-${BASH_REMATCH[3]}T${BASH_REMATCH[4]}:${BASH_REMATCH[5]}:${BASH_REMATCH[6]}Z"
  fi
  [[ ! "$rf" > "$f" ]] || f="$rf"
  [ -z "$f" ] || printf '%s\n' "$f"
}

# team_relay_pins <ledger> <team> <run> <d-n> <ask> [<uuid>] — the relay ledger pins this team, run,
# decision and ask (and this uuid when given); the relay writer and the stage hook share it.
team_relay_pins() {
  jq -e --arg t "$2" --arg r "$3" --arg d "$4" --arg a "$5" --arg u "${6:-}" \
    '.team == $t and .run == $r and .decision == $d and .ask == $a and ($u == "" or .uuid == $u)' \
    "$1" >/dev/null 2>&1
}

# team_delegate_args <team> <d-n> <run> <ask> <attempt> <stage session> <request digest> <text>
# <mandate id> <class> — the canonical argument text of the Supervisor's delegated answer
# (`team-lead.sh decision answer … --delegated`), up to the opening of --why: what its own tool
# call must read, binding the run, the decision, the ask, the stage's attempt and session, the
# request, the mandate it answers under (m-<uuid of the Operator's message>), the class and the
# reply. One spelling
# for the inbox message, the writer and the stage hook's re-check. An empty <ask> (a decision bound
# to no ask, #437) leaves out --ask, --attempt and --session.
team_delegate_args() {
  if [ -z "$4" ]; then
    printf 'decision answer %s %s --delegated --run %s --request %s --mandate %s --class %s --text "%s" --why "' \
      "$1" "$2" "$3" "$7" "$9" "${10}" "$8"
    return
  fi
  printf 'decision answer %s %s --delegated --run %s --ask %s --attempt %s --session %s --request %s --mandate %s --class %s --text "%s" --why "' \
    "$1" "$2" "$3" "$4" "$5" "$6" "$7" "$9" "${10}" "$8"
}

# team_lead_shell_word <path> — the path as the lead types it and as its permission rules spell it:
# single-quoted when it holds a character a word would split on; rc 1 on an embedded quote.
team_lead_shell_word() {
  case "$1" in
    *"'"*) return 1 ;;
    *[!A-Za-z0-9._/+@-]*) printf "'%s'" "$1" ;;
    *) printf '%s' "$1" ;;
  esac
}

# team_lead_lib_prefix <main> — the main checkout's .claude/lib/ as a shell word.
team_lead_lib_prefix() { team_lead_shell_word "$1/.claude/lib/"; }

# ---- the decision route (#619): where the Operator answers a pending decision -------------------
# Never a shell command for the Operator: the lead's dialog while its provenance is clean, else the
# Supervisor window (decision relay), else nothing until a trusted channel is back.

# team_reply_keys <ask json file> → one key per question of the ask (its header, else its question
# text): the keys of a typed `<key>: <label>; …` reply (team-ask.sh ask_reply_map).
team_reply_keys() { jq -r '.payload.tool_input.questions[] | (.header // .question)' "$1"; }

# team_decision_fm <decision file> <key> → one frontmatter value.
team_decision_fm() { sed -n '/^---$/,/^---$/p' "$1" | sed -n "s/^$2: *//p" | head -n 1; }

# team_relay_reply <decision file> <asks dir> → line 1 the recommended reply (after `<team> d-<n> `),
# line 2 the reply forms joined ` | ` (empty for several questions).
team_relay_reply() {
  local f="$1" ad="$2" ask kind rec deny r="" forms="" k first=1 part labels
  command -v ask_parse_reply >/dev/null 2>&1 || . "$TEAM_LEAD_LIB/team-ask.sh"
  ask="$(team_decision_fm "$f" bind_ask)"; kind="$(team_decision_fm "$f" ask_kind)"
  rec="$(sed -n '/^## Recommendation$/{n;p;q;}' "$f")"
  if { [ -n "$ask" ] && { [ "$kind" = permission ] || [ "$kind" = plan ]; }; } \
      || [ "$(team_decision_fm "$f" kind)" = batch ]; then
    deny="deny: <co zamiast>"; [ "$(team_decision_fm "$f" kind)" != batch ] || deny=deny
    if [ "$rec" = deny ]; then r="$deny"; forms="$deny | allow"; else r=allow; forms="allow | $deny"; fi
  elif [ -n "$ask" ] && [ "$(jq -r '.payload.tool_input.questions // [] | length' "$ad/$ask.json" 2>/dev/null)" -gt 1 ] 2>/dev/null; then
    # The first question takes the lead's recommendation when it is one of its labels.
    while IFS= read -r k; do
      part="$k: <etykieta>"
      if [ -n "$first" ] && [ -n "$rec" ] && jq -e --arg r "$rec" "$ASK_LABEL_JQ"'any(.payload.tool_input.questions[0].options[]?; (.label | unrec) == $r)' \
          "$ad/$ask.json" >/dev/null 2>&1; then part="$k: $rec"; fi
      first=""; r="${r:+$r; }$part"
    done < <(team_reply_keys "$ad/$ask.json" 2>/dev/null)
  else
    if [ -n "$ask" ]; then
      labels="$(sed -n '/^## Dialog$/{n;p;q;}' "$f" | jq -r "$ASK_LABEL_JQ"'.questions[0].options[]?.label | unrec' 2>/dev/null)"
    else
      labels="$(sed -n '/^## Options$/,/^## /s/^- //p' "$f")"
      [ -z "$rec" ] || ! grep -qxF -- "$rec" <<<"$labels" || labels="$rec"$'\n'"$(grep -vxF -- "$rec" <<<"$labels")"
    fi
    labels="$(sed '/^$/d' <<<"$labels")"
    r="$(head -n 1 <<<"$labels")"; forms="$(paste -sd '|' - <<<"$labels" | sed 's/|/ | /g')"
  fi
  printf '%s\n%s\n' "${r:-<odpowiedź>}" "$forms"
}

# team_relay_line <team> <d-n> <decision file> <asks dir> → the one line the Operator follows.
team_relay_line() {
  local o
  o="$(team_relay_reply "$3" "$4")"
  team_relay_line_of "$1" "$2" "$(sed -n 1p <<<"$o")" "$(sed -n 2p <<<"$o")"
}
# team_relay_line_of <team> <d-n> <reply> <forms> — the same line from a route's fields.
team_relay_line_of() {
  local line="W oknie Supervisora wpisz \`$1 $2 $3\`"
  [ -z "$4" ] || line="$line (odpowiedzi: $4)"
  printf '%s\n' "$line"
}

# team_decision_channel <main> <clone> <run> → one line, rc 0: `dialog` (the lead's live session is
# one the anchor records and its ask provenance is clean) | `relay<TAB><safe cause>` (the Supervisor
# window can take the reply: decision relay's prerequisites hold, the window's own launch snapshot
# (#633) included) | `pending<TAB><reason><TAB><cause>`. It only routes: every writer keeps its own evidence checks.
team_decision_channel() {
  local main="$1" clone="$2" run="$3" td="$2/.agents/team" lid x cause="" team sreg sid cwd cfg tx pl
  local ASK_TD="" ASK_RUN="" ASK_D=""
  command -v team_evidence_provenance >/dev/null 2>&1 || . "$TEAM_LEAD_LIB/team-evidence.sh" 2>/dev/null \
    || { printf 'pending\tno evidence reader (team-evidence.sh)\t\n'; return 0; }
  command -v ask_init >/dev/null 2>&1 || . "$TEAM_LEAD_LIB/team-ask.sh"
  # The live id only: an empty one would let team_lead_trusted fall back to an older session.
  lid="$(jq -r --arg r "$run" 'select(.run == $r) | .session_id // empty' "$td/teamlead.json" 2>/dev/null)"
  [ -n "$lid" ] || { printf 'pending\tno live TeamLead session id for run %s\t\n' "$run"; return 0; }
  if x="$(team_lead_trusted "$main" "$clone" "$run" "$lid")" && [ "$(cut -f1 <<<"$x")" = "$lid" ] \
      && [ "$(cut -f3 <<<"$x")" != legacy ]; then
    cause="$(team_evidence_provenance "$main" "$clone" "$run" "$lid")" && { echo dialog; return 0; }
  else cause="the TeamLead session is not one the anchor records"; fi
  cause="$(team_evidence_cause_safe "$cause")"
  team="$(jq -r '.team // empty' "$td/team.json" 2>/dev/null)"
  ask_init "$td" && [ "$ASK_RUN" = "$run" ] || { team_route_pend "team $team's session is not on run $run" "$cause"; return 0; }
  sreg="$main/.agents/team/registry/Supervisor.json"
  sid="$(jq -r '.session_id // empty' "$sreg" 2>/dev/null)"
  cwd="$(jq -r '.cwd // empty' "$sreg" 2>/dev/null)"; cwd="${cwd:-$main}"
  cfg="$(team_supervisor_home "$main" 2>/dev/null)" || cfg=""
  tx="$(team_role_transcript "$cwd" "${sid:--}" "$cfg")"
  [ -n "$sid" ] && [ -n "$cfg" ] && [ -f "$tx" ] || { team_route_pend "no Supervisor session recorded" "$cause"; return 0; }
  bash "$main/.claude/lib/session-host.sh" alive Supervisor --main "$main" >/dev/null 2>&1 \
    || { team_route_pend "the Supervisor session is not running" "$cause"; return 0; }
  x="$(team_anchor_team "$main" "$clone")" && [ "$x" = "$team"$'\t'"$run" ] \
    || { team_route_pend "the anchor does not hold team $team on run $run" "$cause"; return 0; }
  pl="$(ls "$td/runs/$run" 2>/dev/null | sed -n 's/^lead-\([0-9]*\)\.prompt\.md$/\1/p' | sort -n | tail -n 1 || true)"
  [ -n "$pl" ] && grep -q 'Relayed by the Supervisor' "$td/runs/$run/lead-$pl.prompt.md" 2>/dev/null \
    || { team_route_pend "the TeamLead's prompt has no Supervisor relay rule" "$cause"; return 0; }
  # Last: the slowest prerequisite, and the runner asks on every poll of a degraded lead.
  x="$(team_evidence_sup_provenance "$main" "$sid" "$cfg")" \
    || { team_route_pend "$(team_evidence_sup_fix "$x")" "$cause"; return 0; }
  printf 'relay\t%s\n' "$cause"
}

# team_route_pend <reason> <cause> → a pending route line: why the relay is closed, why the dialog is.
team_route_pend() { printf 'pending\t%s\t%s\n' "$1" "$2"; }

# team_decision_route <main> <clone> <run> <decision file> [<channel line>] → the route of that
# decision: `dialog` | `relay<TAB><safe cause><TAB><reply line 1><TAB><forms>` |
# `pending<TAB><reason><TAB><cause>`. On relay the reply is built and checked with the ask's own
# parser; one it would refuse is never offered. A caller routing several decisions of one run may
# pass the run's channel line, computed once.
team_decision_route() {
  local ch="${5:-}" ASK_D="$2/.agents/team/runs/$3/asks" o r forms ask cause
  [ -n "$ch" ] || ch="$(team_decision_channel "$1" "$2" "$3")"
  case "${ch%%$'\t'*}" in
    dialog) echo dialog; return 0 ;;
    relay) ;;
    *) printf '%s\n' "$ch"; return 0 ;;
  esac
  cause="${ch#relay$'\t'}"
  command -v ask_parse_reply >/dev/null 2>&1 || . "$TEAM_LEAD_LIB/team-ask.sh"
  o="$(team_relay_reply "$4" "$ASK_D")"; r="$(sed -n 1p <<<"$o")"; forms="$(sed -n 2p <<<"$o")"
  ask="$(team_decision_fm "$4" bind_ask)"
  if [ -n "$ask" ] && [ "$(team_decision_fm "$4" ask_kind)" != permission ] && [ "$(team_decision_fm "$4" ask_kind)" != plan ]; then
    [ -f "$ASK_D/$ask.json" ] && ask_parse_reply "$ask" d-0 "d-0 $r" >/dev/null 2>&1 \
      || { printf 'pending\tthe reply cannot be typed in one line\t%s\n' "$cause"; return 0; }
  fi
  printf 'relay\t%s\t%s\t%s\n' "$cause" "$r" "$forms"
}
