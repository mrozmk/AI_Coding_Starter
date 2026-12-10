# Sourced by team-ask-hook.sh (main checkout), never executed: the hook's decision helpers kept apart
# so the hook stays one screenful. They read the hook's globals (MAIN, CLONE, RUN, TD, ASK_*, LIB,
# TMP, STAGE_SID, LIVEP) and its helpers (sj, stopped, verify_decision, reply_matches, dfm_h).
# Bash 3.2 + jq. Contract: .agents/reference/team-lead.md §6–§7.

# lead_egress_deny <id> <answer json> — #322: the lead's own deny of an unbound egress permission
# ask (team-answer.sh's rule): a deny grants nothing, so it needs no Operator verification. Under
# the run's ask lock: no decision bound to the ask that is not withdrawn. An allow never qualifies.
lead_egress_deny() {
  local f rc=0
  [ "$(jq -r '.authority // ""' <<<"$2")" = teamlead ] && [ "$(jq -r '.form // ""' <<<"$2")" = deny ] \
    && [ "$(jq -r '.decision // ""' <<<"$2")" = "" ] && [ "$(ask_get "$1" kind)" = permission ] \
    && [ -z "$(ask_get "$1" requires_decision)" ] || return 1
  case "$(ask_get "$1" tier_cause)" in "egress: "*) ;; *) return 1 ;; esac
  ask_lock || return 1
  for f in "$ASK_TD/runs/$ASK_RUN/decisions"/d-*.md; do
    [ -f "$f" ] && [ "$(dfm_h bind_ask)" = "$1" ] && [ "$(dfm_h status)" != withdrawn ] && { rc=1; break; }
  done
  ask_unlock
  return "$rc"
}

# batch_pin_verified <d-n> <decision file> — #578, called by verify_decision -batch: a batch with a
# delegated answer pinned in the main checkout is the Supervisor's, its provenance from there
# (mandate_batch_verified), whatever the clone's file says. First the batch frontmatter checks every
# batch claim needs (an allowed, unrevoked, unbound batch decision). 0 verified (sets BATCH_AUTH,
# BATCH_SHA, BATCH_AT), 1 refused, 2 no pin (the Operator's path goes on).
batch_pin_verified() {
  local x t r f="$2"
  [ "$(dfm_h kind)" = batch ] && [ "$(dfm_h answer_outcome)" = allow ] && [ -z "$(dfm_h revoked_at)" ] \
    && [ -z "$(dfm_h bind_ask)" ] || return 1
  for x in "$MAIN"/.agents/team/delegated/*-"$RUN-$1.json"; do
    [ -e "$x" ] || continue
    . "$LIB/team-mandate.sh" 2>/dev/null || return 1
    t="$(team_anchor_team "$MAIN" "$CLONE")" || return 1
    r="$(mandate_batch_verified "$MAIN" "$CLONE" "$(cut -f1 <<<"$t")" "$RUN" "$1" "$2")" || return 1
    BATCH_AUTH="supervisor (delegated batch $1)"; BATCH_SHA="$(cut -f1 <<<"$r")"; BATCH_AT="$(cut -f2 <<<"$r")"
    return 0
  done
  return 2
}

# batch_claim — #322: the live request ($TMP.in) against the run's allowed batch decisions. Each
# candidate (team_batch.py, the main checkout's) is verified like any Operator decision, then, under
# the run's ask lock: the team not stopped, the run current, the decision still allowed and
# unrevoked, no earlier ask of this session for this very request with an answer waiting (that
# answer wins: handle claims and delivers it), and only then the claim, which re-checks the copy,
# the pins, the use and the expiry. Claimed → allow, `operator (batch d-<n>)` in answers.md, no
# Operator touch (no human acted now). A batch the Supervisor answered as a delegate (#578,
# verify_decision's pin branch: BATCH_AUTH, BATCH_SHA, BATCH_AT) is verified again under the lock,
# right before the claim, which then checks the pinned copy sha and counts the expiry from the
# pinned answer; answers.md names `supervisor (delegated batch d-<n>)`.
batch_claim() {
  local dd="$ASK_TD/runs/$ASK_RUN/decisions" cand did k now f
  [ -d "$dd" ] || return 1
  cand="$(python3 -I "$LIB/team_batch.py" candidates --dir "$dd" --input "$TMP.in" --now "$(ask_utc)" 2>/dev/null)" || return 1
  while read -r did k; do
    [ -n "$did" ] && [ -n "$k" ] || continue
    BATCH_AUTH=""; BATCH_SHA=""; BATCH_AT=""
    verify_decision "$did" -batch "" || continue
    ask_lock || return 1
    f="$dd/$did.md"
    if stopped || [ "$(sj run)" != "$RUN" ] || [ "$(dfm_h answer_outcome)" != allow ] \
        || [ -n "$(dfm_h revoked_at)" ]; then
      ask_unlock; return 1
    fi
    if [ -n "$BATCH_AUTH" ]; then
      BATCH_AUTH=""; BATCH_SHA=""; BATCH_AT=""
      verify_decision "$did" -batch "" && [ -n "$BATCH_AUTH" ] && [ -n "$BATCH_SHA" ] || { ask_unlock; return 1; }
    fi
    prior_answer && { ask_unlock; return 1; }
    now="$(ask_utc)"
    if python3 -I "$LIB/team_batch.py" claim --dir "$dd" --id "$did" --entry "$k" --input "$TMP.in" --now "$now" \
        ${BATCH_SHA:+--sha "$BATCH_SHA"} ${BATCH_AT:+--approved-at "$BATCH_AT"}; then
      echo "$now batch $did entry $k — authority ${BATCH_AUTH:-operator (batch $did)}" >> "$ASK_TD/runs/$ASK_RUN/answers.md"
      ask_unlock
      jq -n '{hookSpecificOutput: {hookEventName: "PermissionRequest", decision: {behavior: "allow"}}}'
      return 0
    fi
    ask_unlock
  done <<<"$cand"
  return 1
}

# verify_delegated <id> <did> <form> <val> <answer json> — a decision the Supervisor answered as a
# delegate (team-lead-decision.sh decision_delegated). Nothing is taken from the clone or from the
# ledger as proof; every binding is rebuilt from what this hook holds now and looked up in the
# Supervisor's own call:
# - the team and its active run from the main checkout's anchor;
# - the live input of this very event (handle's payload: the question, the plan, the permission
#   request) — an event with none refuses delegation — and its canonical digest; a stop (text)
#   ask, delivered at a later Stop with no live input, its filed request's digest (#437);
# - the stage's active run, session and attempt, read from session.json now (after the wait,
#   never the values of this hook's entry), which must be the ask's;
# - the governing instruction now, derived from the Operator's message in the registered
#   Supervisor session: its id (m-<message uuid>) and the class, bound to this run;
# - the registered Supervisor session's transcript (registry + declared profile, never the
#   ledger) holds a standalone call whose argv is exactly run, decision, ask, attempt, session,
#   request digest, THAT mandate id, that class and the reply, made no earlier than the decision
#   opened or the run started — the call itself attests the grant it answered under, so a later
#   mandate of the same class approves nothing, whatever the files say and whatever the times;
# - that reply, parsed by the writer's parser, is this answer.
# The ledger only says which reply, class and mandate to look for and stops a second answer.
verify_delegated() {
  local x team lf cfg t floor cls reply sid cwd dig args ssid att mid kind
  . "$LIB/team-mandate.sh" 2>/dev/null && command -v mandate_covers >/dev/null 2>&1 || return 1
  x="$(team_anchor_team "$MAIN" "$CLONE")" || return 1
  team="$(cut -f1 <<<"$x")"; [ "$(cut -f2 <<<"$x")" = "$RUN" ] || return 1
  kind="$(ask_get "$1" kind)"
  if [ "$kind" = text ]; then
    # A stop (text) ask has no live input at its Stop delivery: the filed request's digest is the
    # one the Supervisor's call names (#437).
    dig="$(jq -cS .payload "$ASK_D/$1.json" 2>/dev/null | team_evidence_sha)" && [ -n "$dig" ] || return 1
    jq -c '{kind, payload}' "$ASK_D/$1.json" > "$TMP.mand" 2>/dev/null || return 1
  else
    # Live input, for every other event kind: the payload this hook process was given (handle's local).
    [ -n "${LIVEP:-}" ] && jq -e 'type == "object"' <<<"$LIVEP" >/dev/null 2>&1 || return 1
    dig="$(jq -cS . <<<"$LIVEP" 2>/dev/null | team_evidence_sha)" && [ -n "$dig" ] || return 1
    [ "$dig" = "$(jq -cS .payload "$ASK_D/$1.json" 2>/dev/null | team_evidence_sha)" ] || return 1
    jq -n --arg k "$kind" --argjson p "$LIVEP" '{kind: $k, payload: $p}' > "$TMP.mand" 2>/dev/null || return 1
  fi
  # The stage's run, session and attempt as they are now, and they are the ask's.
  ssid="$(sj session_id)"; att="$(sj attempt)"
  [ "$(sj run)" = "$RUN" ] && [ -n "$ssid" ] && [ -n "$att" ] && [ "$(ask_get "$1" session_id)" = "$ssid" ] \
    && [ "$(ask_get "$1" attempt)" = "$att" ] || return 1
  lf="$MAIN/.agents/team/delegated/$team-$RUN-$2.json"
  team_relay_pins "$lf" "$team" "$RUN" "$2" "$1" || return 1
  reply="$(jq -r '.reply // ""' "$lf")"; cls="$(jq -r '.class // ""' "$lf")"; mid="$(jq -r '.mandate // ""' "$lf")"
  [ -n "$reply" ] && [ -n "$cls" ] && [ -n "$mid" ] && [ "$mid" = "$(dfm_h delegate_mandate)" ] || return 1
  # The class from the main checkout's checker on the live input (a text ask: the filed one); the
  # answer's own mandate, in force for this kind.
  [ "$(mandate_ask_class "$MAIN" "$CLONE" "$TMP.mand" "$cls")" = "$cls" ] || return 1
  [ "$(mandate_covers "$MAIN" "$cls" "$team" "$RUN" "$mid" "$kind")" = "$mid" ] || return 1
  sid="$(jq -r '.session_id // empty' "$MAIN/.agents/team/registry/Supervisor.json" 2>/dev/null)"
  cwd="$(jq -r '.cwd // empty' "$MAIN/.agents/team/registry/Supervisor.json" 2>/dev/null)"; cwd="${cwd:-$MAIN}"
  [ -n "$sid" ] || return 1
  cfg="$(team_supervisor_home "$MAIN")" || return 1
  t="$(team_role_transcript "$cwd" "$sid" "$cfg")"
  [ -f "$t" ] || return 1
  floor="$(team_run_floor "$RUN" "$(dfm_h created_at)")"
  [ -n "$floor" ] || return 1
  args="$(team_delegate_args "$team" "$2" "$RUN" "$1" "$att" "$ssid" "$dig" "$reply" "$mid" "$cls")"
  [ -n "$(team_evidence_tool_call "$t" "$floor" "$MAIN" "$args")" ] || return 1
  reply_matches "$1" "$2" "$reply" "$3" "$4" "$5"
}

# prior_answer — 0 when an earlier ask of this session for this very request ($TMP.in) has an
# answer waiting (that answer wins, an Operator deny included: handle delivers it). Under ask_lock.
prior_answer() {
  local id req; req="$(jq -cS . "$TMP.in" 2>/dev/null)" || return 0
  for id in $(ask_ids); do
    [ "$(ask_get "$id" session_id)" = "$STAGE_SID" ] && [ -f "$ASK_D/$id.answer.json" ] || continue
    case "$(ask_get "$id" state)" in delivered|withdrawn) continue ;; esac
    [ "$(jq -cS .payload "$ASK_D/$id.json" 2>/dev/null)" = "$req" ] && return 0
  done
  return 1
}

# clearance_stage <class> — #323 carrier B (team-lead.md §6 → Supervisor clearance). 0 = answered
# here (allow, deny or the stop message), 1 = the existing path goes on (shadow, no answer, a
# precedence that wins, any failure). Reads the hook's EV, TOOL, PAYLOAD, ROLE, ATTEMPT, ENTRY,
# DEADLINE and out_refuse / out_perm_deny / STOP_MSG too.
clearance_stage() {
  local cls="$1" mode team ateam who wl dl id v d what
  . "$LIB/team-clearance.sh" 2>/dev/null || return 1
  # A team-scoped switch enforces only for the team the main checkout's anchor names; the clone's
  # own team.json names the request, never the mode (#437).
  ateam="$(team_anchor_team "$MAIN" "$CLONE" 2>/dev/null | cut -f1)"
  mode="$(clearance_mode claude "${TEAM_CLEARANCE_SEAL:-off}" "$MAIN" "$ateam")"
  team="$ateam"; [ -n "$team" ] || team="$(jq -r '.team // ""' "$TD/team.json")"
  what="$(clearance_what "$TMP.in")"
  if [ "$mode" != enforce ]; then
    clearance_log "$MAIN" shadow "$ROLE $STAGE_SID" "$what" "" "$(clearance_entry "$MAIN" would-clear "$cls" claude)"
    return 1
  fi
  ask_lock || return 1
  if stopped || [ "$(sj run)" != "$RUN" ] || prior_answer; then ask_unlock; return 1; fi
  ask_unlock
  clearance_supervisor_live "$MAIN" || return 1   # as carrier A: no request for an absent Supervisor
  wl=$(( (DEADLINE - ENTRY) / 2 )); [ "$wl" -le 240 ] || wl=240
  dl=$(( ENTRY + wl ))
  who="$(jq -nc --arg p "$CLONE" --arg r "$([ -f "$TD/stage-hooks.settings.json" ] && echo "$TD/stage-hooks.settings.json")" \
    --arg role "$ROLE" --arg s "$STAGE_SID" --arg t "$team" --arg run "$RUN" --arg a "$ATTEMPT" --arg k "$(sj ticket)" \
    --argjson w "$wl" --arg aid "$(jq -r '.agent_id // ""' <<<"$PAYLOAD")" --arg aty "$(jq -r '.agent_type // ""' <<<"$PAYLOAD")" \
    '{ctx: "stage", project: $p, rules: $r, role: $role, session_id: $s, team: $t, run: $run, attempt: $a,
      ticket: $k, host: "claude", wait: $w, agent_id: $aid, agent_type: $aty}')" || return 1
  id="$(clearance_open "$MAIN" "$TMP.in" "$who")" && [ -n "$id" ] || return 1
  clearance_ring "$MAIN" "$id" "${team:-$ROLE}"
  d="$(clearance_dir "$MAIN")"
  while :; do
    if stopped; then out_refuse "$STOP_MSG"; return 0; fi
    if [ -f "$d/answers/$id.json" ]; then
      [ "$(jq -r '.verdict // ""' "$d/answers/$id.json" 2>/dev/null)" != unsure ] || return 1
      # The existing delivery's checks, under the stage's ask lock, before anything is consumed.
      ask_lock || return 1
      if stopped; then ask_unlock; out_refuse "$STOP_MSG"; return 0; fi
      if [ "$(sj run)" != "$RUN" ] || [ "$(sj attempt)" != "$ATTEMPT" ] || [ "$(sj session_id)" != "$STAGE_SID" ] \
          || prior_answer; then
        ask_unlock; return 1
      fi
      if v="$(clearance_claim "$MAIN" "$id" "$TMP.in")"; then
        [ "$v" != allow ] || echo "$(ask_utc) clearance $id — authority supervisor (cleared)" >> "$ASK_TD/runs/$ASK_RUN/answers.md"
        ask_unlock
        clearance_log "$MAIN" cleared "$ROLE $STAGE_SID" "$what" "$v" \
          "$(clearance_entry "$MAIN" clearable "$cls" claude "$id" "supervisor (cleared)")"
        if [ "$v" = allow ]; then
          jq -n '{hookSpecificOutput: {hookEventName: "PermissionRequest", decision: {behavior: "allow"}}}'
        else
          out_perm_deny "the Supervisor denied this request ($id)"
        fi
        return 0
      fi
      ask_unlock
    fi
    [ "$(date +%s)" -lt "$dl" ] || return 1
    sleep "${TEAM_CLEARANCE_POLL:-2}"
  done
}
