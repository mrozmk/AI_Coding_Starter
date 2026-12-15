#!/usr/bin/env bash
# The runner's half of the ask channel (team-lead.md §6): withdraw and re-ring asks, re-derive their
# follow-ups, ring attention lines no ask covers, and act on the lead's `run close`.
# Sourced by team-run.sh from the MAIN checkout after team-run-lead.sh and team-ask.sh, never
# executed: every function runs in the runner's shell and uses its globals (TEAM, RUN, TD, CLONE,
# root, ROLE, rec, sess_name, end_session) and team-run-lead.sh's helpers. Bash 3.2.

# lead_withdraw_asks all|stale <why> — withdraw the run's open asks (all, or those whose session or
# attempt is no longer the stage's) and every pending decision bound to one of them.
lead_withdraw_asks() {
  local scope="$1" why="$2" id sid att
  ask_init "$TD" 2>/dev/null || return 0
  sid="$(jq -r '.session_id // ""' "$TD/session.json" 2>/dev/null || true)"
  att="$(jq -r '.attempt // "" | tostring' "$TD/session.json" 2>/dev/null || true)"
  for id in $(ask_ids); do
    case "$(ask_get "$id" state)" in delivered|withdrawn) continue ;; esac
    if [ "$scope" = stale ]; then
      [ -n "$sid" ] || continue
      [ "$(ask_get "$id" session_id)" != "$sid" ] || [ "$(ask_get "$id" attempt)" != "$att" ] || continue
    fi
    ask_cas "$id" "waiting timed-out answered delivering" withdrawn || continue
    lead_withdraw_decisions "$id" "$why" || true
    team_session_doorbell "$TD" lead "ask $(ask_get "$id" role) $id withdrawn — $why"
  done
}

# lead_withdraw_decisions <a-n> <why> — withdraw and resolve every pending decision bound to that
# ask. → 0 when one was withdrawn. Under the ask lock, which every decision writer takes
# (team-lead-decision.sh): a relay or an answer racing the withdrawal sees one or the other.
lead_withdraw_decisions() {
  local f did rc=1 gone=""
  ask_lock || return 1
  for f in "$ASK_TD/runs/$ASK_RUN"/decisions/d-*.md; do
    [ -f "$f" ] && [ "$(lfm "$f" bind_ask)" = "$1" ] && [ "$(lfm "$f" status)" = pending ] || continue
    did="$(lfm "$f" id)"
    lfm_set "$f" status withdrawn; lfm_set "$f" withdrawn_at "$(team_utc)"
    printf '\n## Withdrawn\nask gone (the runner): %s\n' "$2" >> "$f"
    gone="$gone $did"; rc=0
  done
  ask_unlock
  for did in $gone; do lead_resolve "$did"; done
  return "$rc"
}

# lead_ring_due <stamp file> <first due epoch> — rc 0, and the stamp set to now, when a ring is due:
# no stamp yet → at the first due time; after that every TEAM_ASK_RERING_SECS since the last ring.
lead_ring_due() {
  local now last due
  now="$(team_now)"; last="$(cat "$1" 2>/dev/null || true)"
  if [[ "$last" =~ ^[0-9]+$ ]]; then due=$((last + ${TEAM_ASK_RERING_SECS:-300})); else due="$2"; fi
  [ "$now" -ge "$due" ] || return 1
  echo "$now" > "$1"
}

# lead_asks — every poll: follow-ups re-derived from every answer file (an interrupted sender, an
# answer before the ack), a decision named by an answer spent, stale asks withdrawn, an unhandled
# ask re-rung every TEAM_ASK_RERING_SECS, a blocked record that never got an ask rung once.
lead_asks() {
  local id a did f now every="${TEAM_ASK_RERING_SECS:-300}" pending acked r
  ask_init "$TD" 2>/dev/null || return 0
  for a in "$ASK_D"/a-*.answer.json; do
    [ -f "$a" ] || continue
    id="$(basename "$a" .answer.json)"; ask_follow_up "$id"
    did="$(jq -r '.decision // ""' "$a")"; f="$ASK_TD/runs/$ASK_RUN/decisions/$did.md"
    if [ -n "$did" ] && [ -f "$f" ] && [ "$(lfm "$f" status)" = answered ]; then
      lfm_set "$f" status dispatched; lfm_set "$f" dispatched_at "$(team_utc)"
    fi
  done
  lead_withdraw_asks stale "the stage session or attempt was replaced"
  now="$(team_now)"
  for id in $(ask_ids); do
    case "$(ask_get "$id" state)" in
      waiting|timed-out) ;;
      # A lead-tier (or unpinnable) permission ask withdrawn by its own hook's deadline, a
      # superseded or ambiguous operator ask: its decision goes with it.
      withdrawn) lead_withdraw_decisions "$id" "the ask was withdrawn; the stage's retry files a new ask" \
          && team_session_doorbell "$TD" lead "ask $(ask_get "$id" role) $id withdrawn — timed out, its decision withdrawn"
        continue ;;
      *) continue ;;
    esac
    [ ! -f "$ASK_D/$id.answer.json" ] || continue
    pending=""
    for f in "$ASK_TD/runs/$ASK_RUN"/decisions/d-*.md; do
      [ -f "$f" ] && [ "$(lfm "$f" bind_ask)" = "$id" ] && [ "$(lfm "$f" status)" = pending ] && pending=1
    done
    [ -z "$pending" ] || continue
    lead_ring_due "$ASK_D/.rung-$id" $(( $(team_epoch "$(ask_get "$id" filed_at)") + every )) || continue
    team_session_doorbell "$TD" lead "$(ask_ring_line "$id")"
  done
  # A blocked record the stage hook never turned into an ask (it failed open): ring it once.
  acked="$(cat "$TD/acked" 2>/dev/null)" || return 0
  r="$TD/runs/$RUN/$acked"
  [ -f "$r" ] && [ "$(rec "$r" verdict)" = blocked ] && [ ! -e "$r.answered" ] && [ ! -e "$r.noask" ] || return 0
  [ -z "$(ask_open_for_record "$acked")" ] || return 0
  [ $((now - $(team_epoch "$(rec "$r" written_at)"))) -ge 60 ] || return 0
  touch "$r.noask"
  team_session_doorbell "$TD" lead "stop $(rec "$r" role) $(rec "$r" attempt): ${r#"$CLONE"/} — $(rec "$r" message) (no ask filed)"
}

# lead_dialog_decision <decision file> — a pending decision with a ## Dialog, not delegated to the
# Supervisor (team-mandate.sh: no dialog is owed until the delegation lapses or is handed back).
lead_dialog_decision() {
  [ -f "$1" ] && [ "$(lfm "$1" status)" = pending ] && grep -qx '## Dialog' "$1" \
    && [ "$(lfm "$1" delegate)" != supervisor ]
}

lead_project_prefix() {  # the notify.sh project id, as every runner sender computes it
  team_channel_names "$root" 2>/dev/null || unset TEAM_CHANNEL_TMUX_PREFIX  # only for the prefix; a broken channel block → the dir slug
  printf '%s\n' "${TEAM_CHANNEL_TMUX_PREFIX:-$(basename "$root" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9._\n-' '-')}"
}

# lead_degraded_skip <d-n> <decision file> → `done` (its degraded variant was sent or is being
# sent: never the base event again, whatever the route later — markers survive a restart,
# LEAD_NOTIFIED does not) | `wait` (an ask_operator dialog decision on the relay route: the
# transition's variant is its notification) | nothing (lead_notify sends the base event).
lead_degraded_skip() {
  local rt dir="$TD/runs/$RUN/decisions"
  [ -n "$1" ] || return 0
  if [ -e "$dir/.degraded-sending-$1" ] || [ -e "$dir/.degraded-notified-$1" ]; then echo done; return 0; fi
  jq -e '.ask_operator == true' "$TD/teamlead.json" >/dev/null 2>&1 && lead_dialog_decision "$2" \
    && command -v team_decision_route >/dev/null 2>&1 || return 0
  rt="$(team_decision_route "$root" "$CLONE" "$RUN" "$2" 2>/dev/null)" || rt=""
  [ "${rt%%$'\t'*}" != relay ] || echo wait
}

# lead_escalated <d-n> — a teamlead verdict with notify names the decision: its open went through
# (a refused open leaves the decision file but no verdict, team-lead-decision.sh).
lead_escalated() {
  local g
  for g in "$TD/runs/$RUN"/teamlead-*-*.json; do
    [ -f "$g" ] && [ -n "$(jq -r '.notify // empty' "$g" 2>/dev/null)" ] \
      && [ "$(basename "$(jq -r '.ref // ""' "$g" 2>/dev/null)")" = "$1.md" ] && return 0
  done
  return 1
}

# lead_variant_sent <d-n> — the degraded notification variant of the decision is in the outbox.
lead_variant_sent() {
  local e want
  want="$(lead_project_prefix):$TEAM:$RUN:$1:degraded"
  for e in "$HOME/.agent-comms/outbox/events"/*.json; do
    [ -f "$e" ] && [ "$(jq -r '.id // ""' "$e" 2>/dev/null)" = "$want" ] && return 0
  done
  return 1
}

# degraded_notify <d-n> <relay line> <question> — the decision's one notification, addressed to the
# Supervisor window (#619); notify.sh resolves the lead-addressed base event. The sending marker
# comes first, so a crash between the publish and the notified marker is recovered
# (lead_degraded_recover); the notified marker only after notify.sh returned 0.
degraded_notify() {
  local f="$TD/runs/$RUN/decisions/$1.md" dir="$TD/runs/$RUN/decisions" ev rc=0
  ev="$(lfm "$f" notify)"; case "$ev" in human_decision|abandon_decision) ;; *) ev=human_decision ;; esac
  : > "$dir/.degraded-sending-$1"
  bash "$root/.claude/lib/notify.sh" "$ev" --project "$(lead_project_prefix)" --team "$TEAM" \
    --ticket "$(team_json ticket)" --run "$RUN" --decision "$1" --variant degraded --answer Supervisor \
    --summary "$2 — ${3:0:120}" --hint "okno Supervisor" --ref "$f" --source runner --main "$root" \
    >/dev/null 2>&1 || rc=$?
  [ "$rc" = 0 ] || return 0
  # Answered while the variant went out: the answer's own resolve may have run before it existed.
  [ "$(lfm "$f" status)" = pending ] || lead_resolve "$1"
  : > "$dir/.degraded-notified-$1"
}

# degraded_card <d-n> <cause> <relay line> — one Supervisor card for the decision's new route: a
# `decision` message whose body line starts with the token `[degraded <d-n> <run>]`. A message with
# the token already in new/ or done/ (scanned in that order) → the marker only.
degraded_card() {
  local f="$TD/runs/$RUN/decisions/$1.md" tok="[degraded $1 $RUN]" box m
  [ "$(lfm "$f" status)" = pending ] || return 0
  for box in new done; do
    for m in "$root/.agents/team/inbox/Supervisor/$box"/*.md; do
      [ -f "$m" ] && [ "$(lfm "$m" from)" = "$TEAM" ] && [ "$(lfm "$m" run)" = "$RUN" ] \
        && [ "$(basename "$(lfm "$m" ref)")" = "$1.md" ] \
        && awk -v t="$tok" 'index($0, t) == 1 { f = 1 } END { exit !f }' "$m" || continue
      : > "$TD/runs/$RUN/decisions/.degraded-carded-$1"; return 0
    done
  done
  bash "$root/.claude/lib/team-inbox.sh" --main "$root" write Supervisor decision --from "$TEAM" \
    --ticket "$(team_json ticket)" --run "$RUN" --ref "$f" \
    --message "$tok $2 — the Operator answers in your window: $3" >/dev/null 2>&1 \
    && : > "$TD/runs/$RUN/decisions/.degraded-carded-$1"
  return 0
}

# lead_degraded_recover — first in every poll: a `.degraded-sending-<d-n>` without its notified
# marker is a publication cut short. No longer pending → resolve its events; the variant is in the
# outbox → the marker; route relay → publish again; any other route → drop the sending marker, so
# lead_notify may send the base event (nothing was ever sent).
lead_degraded_recover() {
  local s id f dir="$TD/runs/$RUN/decisions" rt
  for s in "$dir"/.degraded-sending-d-*; do
    [ -e "$s" ] || continue
    id="${s##*/.degraded-sending-}"; f="$dir/$id.md"
    [ ! -e "$dir/.degraded-notified-$id" ] || continue
    if [ ! -f "$f" ] || [ "$(lfm "$f" status)" != pending ]; then
      lead_resolve "$id"; : > "$dir/.degraded-notified-$id"; continue
    fi
    if lead_variant_sent "$id"; then : > "$dir/.degraded-notified-$id"; continue; fi
    rt="$(team_decision_route "$root" "$CLONE" "$RUN" "$f" 2>/dev/null)" || rt=""
    if [ "${rt%%$'\t'*}" = relay ]; then
      degraded_notify "$id" "$(team_relay_line_of "$TEAM" "$id" "$(cut -f3 <<<"$rt")" "$(cut -f4 <<<"$rt")")" \
        "$(sed -n '/^## Question$/{n;p;q;}' "$f")"
    else rm -f "$s"; fi
  done
  return 0
}

# lead_unasked_decisions — every poll, for a lead launched with ask_operator: each pending,
# not-delegated decision with a ## Dialog goes by its route (team_decision_route, #619):
#   dialog  — not raised as AskUserQuestion yet → rung `unasked d-<n>: …` after
#             TEAM_UNASKED_GRACE_SECS, then every TEAM_ASK_RERING_SECS (never depends on notify.sh);
#   relay   — the dialog is unreliable (a hook may answer it with no menu shown). Once the open's
#             escalation is confirmed, on every poll and outside the ring interval: one warn, one
#             notification variant addressed to the Supervisor window, one Supervisor card; then
#             the ring names the Supervisor-window line;
#   pending — no trusted channel: the ring says the decision waits, nothing else.
# No ring carries a shell command for the Operator. Always returns 0.
lead_unasked_decisions() {
  local f id c oldest="" list="" ch rt cause reason line lid cfg t raised="" grace q dir
  jq -e '.ask_operator == true' "$TD/teamlead.json" >/dev/null 2>&1 || return 0
  . "$root/.claude/lib/team-evidence.sh" 2>/dev/null || return 0
  command -v team_evidence_provenance >/dev/null 2>&1 && command -v team_decision_route >/dev/null 2>&1 || return 0
  dir="$TD/runs/$RUN/decisions"
  for f in "$dir"/d-*.md; do
    lead_dialog_decision "$f" || continue
    list="$list $(lfm "$f" id)"; c="$(lfm "$f" created_at)"
    if [ -z "$oldest" ] || [[ "$c" < "$oldest" ]]; then oldest="$c"; fi
  done
  [ -n "$list" ] || return 0
  ch="$(team_decision_channel "$root" "$CLONE" "$RUN" 2>/dev/null)" || ch=""
  [ -n "$ch" ] || ch=$'pending\tthe channel could not be computed\t'
  if [ "${ch%%$'\t'*}" = dialog ]; then
    lid="$(jq -r '.session_id // empty' "$TD/teamlead.json" 2>/dev/null)"
    cfg="$(team_evidence_provenance "$root" "$CLONE" "$RUN" "$lid" 2>/dev/null)" || cfg=""
    t="$(team_role_transcript "$(git -C "$CLONE" rev-parse --show-toplevel 2>/dev/null || echo "$CLONE")" "$lid" "$cfg")"
    raised=" $(team_evidence_dialog_raised "$t" "$oldest" | tr '\n' ' ')"
  fi
  grace="${TEAM_UNASKED_GRACE_SECS:-60}"
  # Ids, not paths: a clone path with a space must not split.
  for id in $list; do
    f="$dir/$id.md"
    rt="$(team_decision_route "$root" "$CLONE" "$RUN" "$f" "$ch" 2>/dev/null)" || rt="$ch"
    q="$(sed -n '/^## Question$/{n;p;q;}' "$f")"
    case "${rt%%$'\t'*}" in
      dialog)
        case "$raised" in *" $id "*) continue ;; esac
        lead_ring_due "$dir/.unasked-$id" $(( $(team_epoch "$(lfm "$f" created_at)") + grace )) || continue
        team_session_doorbell "$TD" lead "unasked $id: no AskUserQuestion raised yet — run decision list --pending, then raise the ask-operator dialog of $id (team-lead.md §7) — ${q:0:120}" || true ;;
      relay)
        lead_escalated "$id" || continue
        cause="$(cut -f2 <<<"$rt")"
        line="$(team_relay_line_of "$TEAM" "$id" "$(cut -f3 <<<"$rt")" "$(cut -f4 <<<"$rt")")"
        if [ ! -e "$dir/.unclean-warned-$id" ]; then
          printf '%s\n' "$cause" > "$dir/.unclean-warned-$id"
          echo "warn: $id waits for the Operator's reply in the Supervisor window — dialog unreliable ($cause)"
        fi
        [ -e "$dir/.degraded-notified-$id" ] || degraded_notify "$id" "$line" "$q"
        [ -e "$dir/.degraded-carded-$id" ] || degraded_card "$id" "$cause" "$line"
        [ "$(lfm "$f" status)" = pending ] || continue
        lead_ring_due "$dir/.unasked-$id" $(( $(team_epoch "$(lfm "$f" created_at)") + grace )) || continue
        team_session_doorbell "$TD" lead "unasked $id: the dialog is unreliable here ($cause) — show the Operator the decision card (question, options with their effect, your recommendation) and this line, verbatim, no command: $line — ${q:0:120}" || true ;;
      *)
        reason="$(cut -f2 <<<"$rt")"; cause="$(cut -f3 <<<"$rt")"
        if [ ! -e "$dir/.pending-warned-$id" ]; then
          printf '%s\n' "$reason" > "$dir/.pending-warned-$id"
          echo "warn: $id waits — no trusted channel ($reason)"
        fi
        lead_ring_due "$dir/.unasked-$id" $(( $(team_epoch "$(lfm "$f" created_at)") + grace )) || continue
        team_session_doorbell "$TD" lead "unasked $id: the dialog is unreliable here (${cause:-no trusted TeamLead session}) and no trusted channel is open ($reason) — tell the Operator in one line that $id waits; no command, no typed reply" || true ;;
    esac
  done
  return 0
}

# lead_ask_near <role> <attempt> <epoch> <secs> [waiting] — an ask of that attempt filed or
# delivered within <secs> of <epoch> (with `waiting`: or one still waiting).
lead_ask_near() {
  local id t d
  ask_init "$TD" 2>/dev/null || return 1
  for id in $(ask_ids); do
    [ "$(ask_get "$id" role)" = "$1" ] && [ "$(ask_get "$id" attempt)" = "$2" ] || continue
    [ -z "${5:-}" ] || [ "$(ask_get "$id" state)" != waiting ] || return 0
    for t in "$(ask_get "$id" filed_at)" "$(ask_get "$id" delivered_at)"; do
      [ -n "$t" ] || continue
      d=$(( $3 - $(team_epoch "$t") )); d="${d#-}"
      [ "$d" -gt "$4" ] || return 0
    done
  done
  return 1
}

# lead_final_record <role> <attempt> — the attempt's newest record is final (done|failed) and newer
# than the last gate verdict that sent it back (a plan revise for that record).
lead_final_record() {
  local r a f
  r="$(team_records "$(run_ref)" "$1" "$2" | tail -n 1)"
  [ -n "$r" ] || return 1
  case "$(rec "$r" verdict)" in done|failed) ;; *) return 1 ;; esac
  a="$(ack_name "$r")"
  for f in "$TD/runs/$RUN"/teamlead-plan-*.json; do
    [ -f "$f" ] && [ "$(rec "$f" for)" = "$a" ] && [ "$(rec "$f" verdict)" = revise ] && return 1
  done
  return 0
}

# lead_attention <role> <line> — a new attention line with the lead on. No pane is read: the stage
# hook files every stop as an ask. An idle stage or a failed stop hook rings only when no ask covers
# it; a permission prompt rings only when no ask covers it after one poll's grace; other kinds ring
# as `attention <role>: <kind> — <message>`.
LEAD_ATT_DEFER=""
lead_attention() {
  local role="$1" line kind msg at
  line="$(sed -n "${2}p" "$TD/runs/$RUN/attention" 2>/dev/null || true)"
  kind="$(cut -d' ' -f2 <<<"$line")"; msg="$(cut -d' ' -f3- <<<"$line")"
  case "$kind" in stage-error|stage-stall) return 0 ;; esac  # the runner's own (team-run-health.sh)
  at="$(team_epoch "$(cut -d' ' -f1 <<<"$line")")"
  case "$kind" in
    idle_prompt|stop-failed)
      lead_final_record "$role" "$(session_json attempt)" && return 0
      lead_ask_near "$role" "$(session_json attempt)" "$at" 120 && return 0
      case "$msg" in *background*|*"Background"*) return 0 ;; esac
      team_session_doorbell "$TD" lead "attention $role: idle with no ask (the stop hook did not file one) — print it for the Operator" ;;
    permission_prompt)
      lead_ask_near "$role" "$(session_json attempt)" "$at" 10 waiting && return 0
      LEAD_ATT_DEFER="$LEAD_ATT_DEFER $2:$role" ;;
    *) team_session_doorbell "$TD" lead "attention $role: ${kind:-attention} — $msg" ;;
  esac
  return 0
}

# lead_attention_deferred — a permission prompt line seen one poll ago: still no ask → ring it.
lead_attention_deferred() {
  local e n role line at todo="$LEAD_ATT_DEFER"
  LEAD_ATT_DEFER=""
  for e in $todo; do
    n="${e%%:*}"; role="${e#*:}"
    line="$(sed -n "${n}p" "$TD/runs/$RUN/attention" 2>/dev/null || true)"
    at="$(team_epoch "$(cut -d' ' -f1 <<<"$line")")"
    lead_ask_near "$role" "$(session_json attempt)" "$at" 10 waiting && continue
    team_session_doorbell "$TD" lead "attention $role: permission prompt with no ask — $(cut -d' ' -f3- <<<"$line") (the channel did not see it; the Operator answers it in the window)"
  done
  return 0
}

# lead_close <verdict file> — act on the lead's `run close`: check, fence, quiesce, check again
# with trusted inputs (the main checkout's anchor and team-lib.sh), push, receipt, close. A refusal
# before the fence leaves the stage running; after it the stage is ended and nothing is relaunched
# (runs/<run>/close-refused) — the lead opens a decision.
lead_close() {
  local f="$TD/runs/$RUN/$1" rel=".agents/team/runs/$RUN/$1" reason anchor base br why sha
  reason="$(rec "$f" reason)"; anchor="$(team_anchor_file "$root" "$TEAM")"
  echo "$1" >> "$TD/verdict-acked"
  base="$(jq -r '.base_sha // empty' "$anchor" 2>/dev/null || true)"
  br="$(jq -r '.branch // empty' "$anchor" 2>/dev/null || true)"
  if [ -z "$base" ] || [ -z "$br" ] \
      || [ "$(jq -r '.clone // empty' "$anchor")" != "$(cd "$CLONE" && pwd -P)" ] \
      || [ "$(jq -r '.run // empty' "$anchor")" != "$RUN" ] \
      || [ "$br" != "$(git -C "$CLONE" branch --show-current)" ] || [ "$base" != "$(team_json base_sha)" ]; then
    lead_close_refused "the main checkout's anchor differs from this clone (clone, run, branch or base_sha)"
    return 0
  fi
  why="$(team_close_safe "$CLONE" "$base" "$RUN" "$(run_ref)" "$br" 2>&1)" \
    || { lead_close_refused "$why"; return 0; }
  touch "$TD/closing"
  lead_withdraw_asks all "run closing"
  end_session "$ROLE"
  why="$(team_close_safe "$CLONE" "$base" "$RUN" "$(run_ref)" "$br" 2>&1)" \
    || { lead_close_refused "$why" ended; return 0; }
  sha="$(git -C "$CLONE" rev-parse HEAD)"
  git -C "$CLONE" push origin "$br" >/dev/null 2>&1 || { lead_close_refused "push failed" ended; return 0; }
  [ "$(git -C "$CLONE" ls-remote origin "refs/heads/$br" 2>/dev/null | cut -f1)" = "$sha" ] \
    || { lead_close_refused "push failed: the remote tip is not $sha" ended; return 0; }
  team_anchor_closed "$root" "$TEAM" "$RUN" "$br" "$sha" "$reason" \
    || { lead_close_refused "the close receipt was not written to the anchor" ended; return 0; }
  close_run "lead-close:$reason" "$rel" "$br" "$sha"
}

# lead_close_hold <role> <attempt> — a lead close refused after the stage was ended: nothing is
# relaunched; the lead's decision (decision close) or a stop ends the run. → 0 while holding.
lead_close_hold() {
  [ -e "$TD/runs/$RUN/close-refused" ] || return 1
  ! team_lead_on || { lead_gate "$1" "$2" || true; lead_poll; }
  return 0
}

lead_close_refused() {  # lead_close_refused <why> [ended]
  rm -f "$TD/closing"
  [ -z "${2:-}" ] || touch "$TD/runs/$RUN/close-refused"
  team_session_doorbell "$TD" lead "close refused: $1${2:+ (the stage is ended — open a decision)}"
  echo "close refused: $1"
}

# stage_hooks_materialise — <clone>/.agents/team/stage-hooks.settings.json from the main checkout's
# template: every command an absolute path into the main checkout, every ask timeout (and the hook's
# TEAM_ASK_TIMEOUT) the measured hook wait (TEAM_ASK_TIMEOUT_SECS, 715 s: the hook answers by
# its own deadline 15 s earlier), {{SEAL}} the sha256 of the main checkout's clearance switch
# record at this launch, or off (#323). → 1 when the template cannot be rendered.
stage_hooks_materialise() {
  local seal
  . "$root/.claude/lib/team-clearance.sh" && seal="$(clearance_seal "$root")" || seal=off
  jq --arg m "$root" --argjson t "${TEAM_ASK_TIMEOUT_SECS:-715}" --arg s "$seal" 'del(._comment)
    | .hooks |= map_values(map(.hooks |= map(
        (if (.command | test("TEAM_ASK_TIMEOUT=")) then .timeout = $t
           | .command |= gsub("\\{\\{TIMEOUT\\}\\}"; ($t | tostring)) else . end)
        | .command |= (gsub("\\{\\{MAIN\\}\\}"; $m) | gsub("\\{\\{SEAL\\}\\}"; $s)))))' \
    "$root/.claude/team/stage-hooks.json" > "$TD/stage-hooks.settings.json.tmp" \
    && jq -e '.hooks.Stop' "$TD/stage-hooks.settings.json.tmp" >/dev/null \
    && mv "$TD/stage-hooks.settings.json.tmp" "$TD/stage-hooks.settings.json"
}
