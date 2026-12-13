#!/usr/bin/env bash
# The runner's stage health: a stage the host reports in `error` with a transient API error is
# resumed by the runner itself (one fixed line under the send lock, at most twice per attempt, after
# TEAM_RESUME_BACKOFF); any other error, a usage limit, a third error or a resume undeliverable for
# TEAM_RESUME_SEND_GRACE_SECS is escalated once per episode (a stage-error attention line, the
# episode's state file, a lead ring, the Supervisor event stage_error). A stage not working with
# nothing else owning its wait wakes the lead every TEAM_LEAD_WAKE_SECS and reaches the Supervisor
# (stage_idle) past TEAM_STAGE_IDLE_EVENT_SECS. The lead's health verdicts (continue, relaunch,
# close on a stage-error or stage-stall line) are carried out here or acked as stale. Everything is
# derived from files under runs/<run>/<rp> (stage-health.log, health-<role>-<attempt>.json, the
# .health-<role>-<attempt>.* markers, relaunch-request) and runs/<run>/health-verdicts, so a
# restarted runner picks up where the last one stopped. tmux reports no `error`: there only the
# observational wake runs (with a lead).
# Sourced by team-run.sh from the MAIN checkout, never executed; uses the runner's globals (TEAM,
# RUN, TD, CLONE, root, BRANCH, EXIT_WAIT, sess_name, rec, launch) and team-run-lead.sh's and
# team-run-asks.sh's helpers. Bash 3.2. Contract: .agents/reference/team-lead.md §6 (Stage health)

HEALTH_RESUME_LINE='[team-run] continue — resume the work where it stopped.'
HEALTH_NOW="" HEALTH_SID="" HEALTH_WHY="" HEALTH_RELAUNCHED=0 HS_STATE="" HS_MSG="" HS_SRC=""

health_dir() { echo "$TD/runs/$(run_ref)"; }
hmk() { echo "$(health_dir)/.health-$1-$2.$3"; }              # hmk <role> <attempt> <marker>
hsf() { echo "$(health_dir)/health-$1-$2.json"; }             # the episode's state file
health_log() {  # health_log <line> — one UTC- and epoch-stamped line in stage-health.log
  mkdir -p "$(health_dir)" && printf '%s @%s %s\n' "$(team_utc)" "${HEALTH_NOW:-$(date +%s)}" "$1" >> "$(health_dir)/stage-health.log"
}
# health_msg <msg> → the host message on one line, spaces squeezed, at most 200 characters.
health_msg() { printf '%s' "$1" | tr '\n\t\r' '   ' | tr -s ' ' | sed 's/^ //; s/ $//' | cut -c1-200; }

# health_error_class <msg> → limit | transient | other. The one list of patterns; limit first.
health_error_class() {
  local m; m="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
  case "$m" in *"usage limit"*|*"rate limit"*|*rate_limit*|*"limit reached"*|*429*|*quota*|*"credit balance"*)
    echo limit; return 0 ;; esac
  case "$m" in *"connection lost"*|*"connection error"*|*"connection reset"*|*econnreset*|*"socket hang up"*|*overloaded*|*"internal server error"*|*"bad gateway"*|*"service unavailable"*|*"gateway timeout"*|*"timed out"*|*timeout*)
    echo transient; return 0 ;; esac
  if [[ "$m" =~ api\ error:\ 5[0-9][0-9] ]]; then echo transient; else echo other; fi
}
health_backoff() { local b=(${TEAM_RESUME_BACKOFF:-60 300}); echo "${b[$1]:-${b[${#b[@]}-1]}}"; }

# health_resumes <role> <attempt> → automatic resumes spent: typed ones, plus an intent with no
# outcome after it (a runner that died mid-send never types it again).
health_resumes() {
  awk -v r="$1" -v a="$2" '$4 == r && $5 == a { n = $6; sub(/:$/, "", n); if (n !~ /^[0-9]+$/) next
      if ($3 == "resume") { d[n] = 1; c++ } else if ($3 == "resume-intent") i[n] = 1
      else if ($3 == "resume-failed") delete i[n] }
    END { for (k in i) if (!(k in d)) c++; print c + 0 }' "$(health_dir)/stage-health.log" 2>/dev/null || echo 0
}
# health_spent <role> <attempt> <d-n> → 0 when that granted resume was typed or its intent has no
# failure after it.
health_spent() {
  awk -v r="$1" -v a="$2" -v d="$3" '$4 == r && $5 == a { n = $6; sub(/:$/, "", n)
      if ($3 == "resume" && $6 == "granted:" && $7 == d) s = 1
      else if ($3 == "resume-intent" && n == d) s = 1
      else if ($3 == "resume-failed" && n == d) s = 0 }
    END { exit !s }' "$(health_dir)/stage-health.log" 2>/dev/null
}

# health_revise_acked <role> <attempt> → 0 when the attempt's acked record was sent back by a plan
# revise that was delivered (its verdict is in verdict-acked): the stage has the turn again.
health_revise_acked() {
  local a f
  a="$(cat "$TD/acked" 2>/dev/null)" || return 1
  case "$a" in "$(rp)$1-$2-"*) ;; *) return 1 ;; esac
  for f in "$TD/runs/$RUN"/teamlead-plan-*.json; do
    [ -f "$f" ] && [ "$(rec "$f" for)" = "$a" ] && [ "$(rec "$f" verdict)" = revise ] \
      && grep -qxF "$(basename "$f")" "$TD/verdict-acked" 2>/dev/null && return 0
  done
  return 1
}
# health_eligible <role> <attempt> → 0 when no other wait owns the stage: no open ask, no gate or
# stop waiting on the lead (unless a delivered plan revise gave the stage its turn back).
health_eligible() {
  team_lead_on || return 0
  ! lead_open_ask "$1" "$2" || return 1
  lead_waiting "$1" "$2" || return 0
  health_revise_acked "$1" "$2"
}

# health_read <role> → HS_STATE, HS_MSG, HS_SRC (herdr|tmux) of the stage, one read: Herdr's own
# program status; on tmux the hook's state file (only with a lead — tmux has no error state, the
# wake needs a lead), never the screen and no liveness probe (wait_loop has its own).
health_read() {
  local a j b
  a="$(sess_name "$1")"; HS_STATE="" HS_MSG="" HS_SRC=""
  b="$(sh_record_get "$root" "$a" backend)"
  if [ "$b" = herdr ]; then
    HS_SRC=herdr; j="$(sh_status "$a" 2>/dev/null)" || j=""
  else
    team_lead_on || return 0
    HS_SRC=tmux; j="$(sh_state "$root" "$a" 2>/dev/null)" || j=""
    [ -n "$j" ] || { HS_STATE=starting; return 0; }
  fi
  HS_STATE="$(jq -r '.state // ""' <<<"$j" 2>/dev/null)" || HS_STATE=""
  HS_MSG="$(jq -r '.msg // "" | tostring' <<<"$j" 2>/dev/null)" || HS_MSG=""
}

health_state_get() { jq -r --arg k "$3" '.[$k] // empty | tostring' "$(hsf "$1" "$2")" 2>/dev/null; }
health_state_set() {  # health_state_set <role> <attempt> <jq update> — tmp + mv
  local f; f="$(hsf "$1" "$2")"
  [ -f "$f" ] && jq "$3" "$f" > "$f.tmp" && mv "$f.tmp" "$f"
}
# health_resolve <role> <attempt> [<kind>] — an open episode (of that kind) is over: resolved.
health_resolve() {
  [ -f "$(hsf "$1" "$2")" ] && [ "$(health_state_get "$1" "$2" status)" = open ] || return 0
  [ -z "${3:-}" ] || [ "$(health_state_get "$1" "$2" kind)" = "$3" ] || return 0
  health_state_set "$1" "$2" '.status = "resolved"' || { echo "warn: $(hsf "$1" "$2") not resolved"; return 0; }
  health_log "resolved $1 $2 e$(health_state_get "$1" "$2" episode)" || true
}
# health_state_write <role> <attempt> <episode> <kind> <line> <available> <why>
health_state_write() {
  local f; f="$(hsf "$1" "$2")"
  jq -n --argjson e "$3" --arg k "$4" --argjson l "$5" --argjson r "$(cur_round)" --arg role "$1" \
    --argjson a "$2" --arg s "$HEALTH_SID" --argjson av "$6" --arg w "$7" \
    '{episode: $e, kind: $k, line: $l, round: $r, role: $role, attempt: $a, session_id: $s,
      relaunch: {available: $av, why: $w}, status: "open"}' > "$f.tmp" && mv "$f.tmp" "$f"
}
# health_attention_line <identity> <detail> → the number of the attention line carrying that
# identity, appended when absent. Found by identity, never by line count: hooks append on their own.
health_attention_line() {
  local f="$TD/runs/$RUN/attention" l n
  n="$(grep -nF -- " $1" "$f" 2>/dev/null | tail -n 1 | cut -d: -f1)"
  if [ -z "$n" ]; then
    l="$(team_utc) $1$2"
    mkdir -p "$TD/runs/$RUN" && printf '%s\n' "$l" >> "$f" || return 1
    n="$(grep -nF -- " $1" "$f" | tail -n 1 | cut -d: -f1)"
    [ -n "$n" ] && [ "$(sed -n "${n}p" "$f")" = "$l" ] || return 1
  fi
  echo "$n"
}
health_relaunch_word() { if [ "$1" = true ]; then echo "available — no trace left"; else echo "not available — $2"; fi; }
health_episode() { cat "$(hmk "$1" "$2" episode)" 2>/dev/null || echo 0; }

# health_tick <role> <attempt> → 0 while the stage is in `error` (wait_loop pauses its clock), else 1.
# Called as `! health_tick … || waiting=1`: every write inside is checked explicitly.
health_tick() {
  local role="$1" att="$2"
  HEALTH_NOW="$(team_now)"; HEALTH_SID="$(session_json session_id 2>/dev/null || true)"
  health_read "$role"
  [ -n "$HS_SRC" ] || return 1
  if [ "$HS_STATE" != error ]; then
    rm -f "$(hmk "$role" "$att" onset)" "$(hmk "$role" "$att" sendfail)"
    health_resolve "$role" "$att" stage-error
    health_stall "$role" "$att"
    return 1
  fi
  if ! health_eligible "$role" "$att"; then
    # Another wait owns the stage: the episode ends; when that wait ends in `error`, a new one opens.
    rm -f "$(hmk "$role" "$att" onset)" "$(hmk "$role" "$att" sendfail)" "$(hmk "$role" "$att" escalated)"
    health_resolve "$role" "$att"; health_stall_end "$role" "$att"
    return 0
  fi
  health_error "$role" "$att" || echo "warn: stage health of $role $att not written — retried next poll"
  health_stall "$role" "$att"
  return 0
}

health_error() {
  local role="$1" att="$2" o ep n cls t why
  o="$(hmk "$role" "$att" onset)"
  if [ ! -s "$o" ]; then
    ep=$(( $(health_episode "$role" "$att") + 1 ))
    mkdir -p "$(health_dir)" && echo "$ep" > "$(hmk "$role" "$att" episode)" && echo "$HEALTH_NOW" > "$o" || return 1
  fi
  ep="$(health_episode "$role" "$att")"
  # The escalation is a durable barrier: nothing is typed automatically in that episode again.
  [ "$(cat "$(hmk "$role" "$att" escalated)" 2>/dev/null)" != "$ep" ] || return 0
  cls="$(health_error_class "$HS_MSG")"; n="$(health_resumes "$role" "$att")"
  if [ "$cls" = transient ] && [ "$n" -lt 2 ]; then
    if read -r t why < "$(hmk "$role" "$att" sendfail)" 2>/dev/null \
        && [ $((HEALTH_NOW - t)) -ge "${TEAM_RESUME_SEND_GRACE_SECS:-300}" ]; then
      health_escalate "$role" "$att" "$HS_MSG" "$n" "$why"; return
    fi
    [ $((HEALTH_NOW - $(cat "$o"))) -ge "$(health_backoff "$n")" ] || return 0
    health_send auto "$role" "$att" $((n + 1)) || true
    return 0
  fi
  health_escalate "$role" "$att" "$HS_MSG" "$n"
}

# health_sendfail <role> <attempt> <tag> <why> — the first retryable delivery failure of the episode
# (a granted resume: of that decision), kept with the newest reason.
health_sendfail() {
  local f t="$HEALTH_NOW"; f="$(hmk "$1" "$2" sendfail)"
  case "$3" in d-*) f="$f-$3" ;; esac
  [ ! -s "$f" ] || read -r t _ < "$f" || true
  printf '%s %s\n' "$t" "$4" > "$f" || echo "warn: $f not written"
}
# health_send_why <auto|granted> <role> <attempt> → why the send's preconditions no longer hold, or
# nothing. Run under the send lock.
health_send_why() {
  local ep
  ! team_cancelled || { echo "the run is cancelled"; return 0; }
  [ "$(session_json role)" = "$2" ] && [ "$(session_json attempt)" = "$3" ] \
    && [ "$(session_json session_id)" = "$HEALTH_SID" ] || { echo "the stage session changed"; return 0; }
  [ -z "$(new_record "$2" "$3")" ] || { echo "a new record arrived"; return 0; }
  health_eligible "$2" "$3" || { echo "another wait owns the stage"; return 0; }
  health_read "$2"
  if [ "$1" = auto ]; then
    [ "$HS_STATE" = error ] && [ "$(health_error_class "$HS_MSG")" = transient ] \
      || { echo "the stage is ${HS_STATE:-unreadable} now"; return 0; }
    ep="$(health_episode "$2" "$3")"
    [ "$(cat "$(hmk "$2" "$3" escalated)" 2>/dev/null)" != "$ep" ] || echo "the episode was escalated"
  else
    case "$HS_STATE" in error|idle|done) ;; *) echo "the stage is ${HS_STATE:-unreadable} now"; return 0 ;; esac
    [ "$(health_state_get "$2" "$3" status)" = open ] || echo "the episode is no longer open"
  fi
}
# health_send <auto|granted> <role> <attempt> <n|d-n> → 0 typed, 1 a retryable delivery failure,
# 3 a precondition gone. The send protocol: lock, re-check, intent, type, outcome, unlock.
health_send() {
  local mode="$1" role="$2" att="$3" tag="$4" own="runner pid=$$ resume" h why rc=0 st=error
  [ "$mode" = auto ] || st="error|idle|done"
  if ! h="$(team_send_lock "$TD" "$role" "${TEAM_SEND_LOCK_WAIT:-30}" "$own")"; then
    health_log "resume-skipped $role $att: send lock held by $h" || true
    health_sendfail "$role" "$att" "$tag" "send lock held by $h"; return 1
  fi
  why="$(health_send_why "$mode" "$role" "$att")"
  if [ -n "$why" ]; then
    team_send_unlock "$TD" "$role"; health_log "resume-skipped $role $att: $why" || true; return 3
  fi
  health_log "resume-intent $role $att $tag" || { team_send_unlock "$TD" "$role"; return 1; }
  sh_type "$(sess_name "$role")" "$HEALTH_RESUME_LINE" --team-dir "$TD" --lock-held "$own" --if-state "$st" \
    >/dev/null 2>&1 || rc=$?
  team_send_unlock "$TD" "$role"
  if [ "$rc" = 0 ]; then
    if [ "$mode" = auto ]; then h="resume $role $att $tag: $(health_msg "$HS_MSG")"; else h="resume $role $att granted: $tag"; fi
    health_log "$h" || echo "warn: stage-health.log not written: $h"
    echo "$h"
    rm -f "$(hmk "$role" "$att" onset)" "$(hmk "$role" "$att" sendfail)"
    return 0
  fi
  health_log "resume-failed $role $att $tag: host refused (rc $rc)" || true
  health_sendfail "$role" "$att" "$tag" "host refused (rc $rc)"; return 1
}

# health_escalate <role> <attempt> <msg> <n resumes> [<undelivered why>] — once per episode: the
# attention line and the state file first (a lost doorbell loses nothing), then the ring and event.
health_escalate() {
  local role="$1" att="$2" m n="$4" why="${5:-}" ep ln av w txt
  m="$(health_msg "$3")"; ep="$(health_episode "$role" "$att")"
  [ "$(cat "$(hmk "$role" "$att" escalated)" 2>/dev/null)" != "$ep" ] || return 0
  ln="$(health_attention_line "stage-error $role $att r$(cur_round) ${HEALTH_SID:-none} e$ep " "$n $m")" \
    || { echo "warn: stage-error line of $role $att not written — retried next poll"; return 1; }
  av=false; ! health_relaunch_ok "$role" "$att" || av=true; w="$HEALTH_WHY"
  health_state_write "$role" "$att" "$ep" stage-error "$ln" "$av" "$w" || { echo "warn: $(hsf "$role" "$att") not written"; return 1; }
  echo "$ep" > "$(hmk "$role" "$att" escalated)" || return 1
  txt="stage-error $role: $m ($n resumes${why:+; resume not delivered: $why})"
  if team_lead_on; then
    team_session_doorbell "$TD" lead "$txt — attention:$ln; relaunch $(health_relaunch_word "$av" "$w")"
    echo "$txt — attention:$ln (the TeamLead decides)"
  else
    echo "$txt — attach: $(sh_hint "$(sess_name "$role")" 2>/dev/null || echo "$(sess_name "$role")")"
  fi
  lead_event stage_error "runs/$RUN/attention" "attention:$ln $role $att: $m"
  health_log "stage-error $role $att e$ep: $m" || true
}

# health_stall <role> <attempt> — the wake (lead runs only): a stage not working with nothing else
# owning its wait rings the lead every TEAM_LEAD_WAKE_SECS; past TEAM_STAGE_IDLE_EVENT_SECS the
# Supervisor gets stage_idle once per episode.
health_stall() {
  local role="$1" att="$2" s o m tl ln
  team_lead_on || return 0
  case "$HS_STATE" in
    working) health_stall_end "$role" "$att"; return 0 ;;
    idle|done) ;;
    blocked) health_resolve "$role" "$att" stage-stall ;;   # a permission prompt: the Operator's
    # An error below its back-off or resume budget is the auto-resume's, not a stall.
    error) [ "$(cat "$(hmk "$role" "$att" escalated)" 2>/dev/null)" = "$(health_episode "$role" "$att")" ] || return 0 ;;
    *) return 0 ;;
  esac
  health_eligible "$role" "$att" || { health_stall_end "$role" "$att"; return 0; }
  s="$(hmk "$role" "$att" stall)"
  [ -s "$s" ] || { mkdir -p "$(health_dir)" && echo "$HEALTH_NOW" > "$s"; } || return 1
  o="$(cat "$s")"; m=$(( (HEALTH_NOW - o) / 60 ))
  if TEAM_ASK_RERING_SECS="${TEAM_LEAD_WAKE_SECS:-600}" lead_ring_due "$(health_dir)/.wake-$role-$att" \
      $((o + ${TEAM_LEAD_WAKE_SECS:-600})); then
    tl="$(health_stall_tail "$role" "$att")" || tl="check the stage from its files; never type into it"
    team_session_doorbell "$TD" lead "health $role $att: $HS_STATE for $m min, no ask open — $tl"
    health_log "stall $role $att: $HS_STATE for $m min" || true
  fi
  if [ $((HEALTH_NOW - o)) -ge "${TEAM_STAGE_IDLE_EVENT_SECS:-1800}" ] && [ ! -e "$(hmk "$role" "$att" idle-sent)" ]; then
    ln=""; [ "$(health_state_get "$role" "$att" status)" != open ] || ln="$(health_state_get "$role" "$att" line)"
    lead_event stage_idle "runs/$RUN/attention" "$role $att: $HS_STATE for $m min${ln:+ attention:$ln}"
    touch "$(hmk "$role" "$att" idle-sent)" || true
  fi
}
# health_stall_tail <role> <attempt> → the wake ring's tail. Herdr idle|done: the first ring adds the
# stage-stall line and its state file, a decision binds to it; tmux and blocked: observe only.
health_stall_tail() {
  local role="$1" att="$2" ep ln av w
  [ "$HS_SRC" = herdr ] || { echo "observe only — tmux: no health decision on tmux"; return 0; }
  case "$HS_STATE" in
    blocked) echo "observe only — blocked: a permission prompt is the Operator's"; return 0 ;;
    error) echo "its stage-error is open — attention:$(health_state_get "$role" "$att" line); decide on it"; return 0 ;;
  esac
  ep="$(cat "$(hmk "$role" "$att" stall-ep)" 2>/dev/null)" || ep=""
  if [ -z "$ep" ] || [ "$(health_state_get "$role" "$att" kind):$(health_state_get "$role" "$att" episode):$(health_state_get "$role" "$att" status)" != "stage-stall:$ep:open" ]; then
    ep=$(( $(health_episode "$role" "$att") + 1 ))
    echo "$ep" > "$(hmk "$role" "$att" episode)" && echo "$ep" > "$(hmk "$role" "$att" stall-ep)" || return 1
    ln="$(health_attention_line "stage-stall $role $att r$(cur_round) ${HEALTH_SID:-none} e$ep " "$HS_STATE")" || return 1
    av=false; ! health_relaunch_ok "$role" "$att" || av=true; w="$HEALTH_WHY"
    health_state_write "$role" "$att" "$ep" stage-stall "$ln" "$av" "$w" || return 1
  fi
  echo "attention:$(health_state_get "$role" "$att" line); check the stage (session-host.sh status $(sess_name "$role"), the run's records and notes); never type into it"
}
health_stall_end() {
  rm -f "$(hmk "$1" "$2" stall)" "$(hmk "$1" "$2" idle-sent)" "$(hmk "$1" "$2" stall-ep)" "$(health_dir)/.wake-$1-$2"
  health_resolve "$1" "$2" stage-stall
}

# health_covers <role> <attempt> <attention line no> → 0 when health owns that line: its own kinds,
# or an idle/stop-failed notice while the stage is in error or within 120 s of a resume.
health_covers() {
  local l at
  l="$(sed -n "${3}p" "$TD/runs/$RUN/attention" 2>/dev/null)"
  case "$(cut -d' ' -f2 <<<"$l")" in
    stage-error|stage-stall) return 0 ;;
    idle_prompt|stop-failed) ;;
    *) return 1 ;;
  esac
  [ "$HS_STATE" != error ] || return 0
  at="$(team_epoch "${l%% *}")"
  awk -v r="$1" -v a="$2" -v t="$at" '$3 == "resume" && $4 == r && $5 == a {
      d = substr($2, 2) - t; if (d < 0) d = -d; if (d <= 120) f = 1 } END { exit !f }' \
    "$(health_dir)/stage-health.log" 2>/dev/null
}
# health_attention <role> <attempt> <seen> <n> — the attention lines seen+1 … n in order (on a
# wait_loop's first poll, seen -1, only the last: old lines are not replayed against a new stage):
# health's own skipped, the rest rung as before.
health_attention() {
  local i="$3"
  [ "$4" -gt 0 ] || return 0
  [ "$i" != -1 ] || i=$(( $4 - 1 ))
  while [ "$i" -lt "$4" ]; do
    i=$((i + 1))
    ! health_covers "$1" "$2" "$i" || continue
    echo "needs attention: $(sh_hint "$(sess_name "$1")")"
    ! team_lead_on || lead_attention "$1" "$i"
  done
}

# health_episode_live <role> <attempt> → 0 while the open episode still stands: a stage-error while
# the host reads error, a stage-stall while Herdr reads idle|done; both only when eligible. An episode
# that no longer stands is set resolved.
health_episode_live() {
  local k; k="$(health_state_get "$1" "$2" kind)"
  health_read "$1"
  if health_eligible "$1" "$2"; then
    case "$k:$HS_STATE" in stage-error:error) return 0 ;; esac
    [ "$k:$HS_SRC" != stage-stall:herdr ] || case "$HS_STATE" in idle|done) return 0 ;; esac
  fi
  health_resolve "$1" "$2"; return 1
}
# health_verdict_stale <verdict file> <role> <attempt> <line no> <line> <decision file> <verdict> →
# why the verdict cannot be carried out now, or nothing.
health_verdict_stale() {
  local f="$1" role="$2" att="$3" n="$4" df="$6" v="$7" lr la lround lsid lep
  read -r _ _ lr la lround lsid lep _ <<<"$5"
  ! grep -qxF "$(basename "$f")" "$TD/runs/$RUN/health-verdicts" 2>/dev/null || { echo "already carried out"; return 0; }
  [ -f "$df" ] && [ "$(lfm "$df" source)" = "attention:$n" ] && [ "$(lfm "$df" answer_outcome)" = "$v" ] \
    && sed -n '/^## Options$/,/^## /s/^- //p' "$df" | grep -qxF -- "$v" \
    || { echo "its decision does not bind attention:$n with $v"; return 0; }
  [ "$(team_epoch "$(rec "$f" written_at)" 2>/dev/null || echo 0)" -ge "$(team_epoch "${5%% *}" 2>/dev/null || echo 0)" ] \
    || { echo "the verdict predates attention:$n"; return 0; }
  [ "$lr $la" = "$role $att" ] || { echo "the line is $lr $la's, the stage is $role $att"; return 0; }
  [ "$lround" = "r$(cur_round)" ] || { echo "the line is of round ${lround#r}, the run is in round $(cur_round)"; return 0; }
  [ "$lsid" = "$HEALTH_SID" ] || { echo "the line is of another session ($lsid)"; return 0; }
  [ -f "$(hsf "$role" "$att")" ] && [ "$(health_state_get "$role" "$att" line)" = "$n" ] \
    && [ "e$(health_state_get "$role" "$att" episode)" = "$lep" ] || { echo "the line is not the current episode's"; return 0; }
  [ "$(health_state_get "$role" "$att" status)" != open ] || health_episode_live "$role" "$att" || true
  [ "$(health_state_get "$role" "$att" status)" = open ] || echo "the episode is $(health_state_get "$role" "$att" status)"
}
# health_verdict <verdict file> <role> <attempt> → 0 handled (the caller acks it), 1 retry next poll,
# 2 not a health verdict (the caller goes on as before).
health_verdict() {
  local f="$1" role="$2" att="$3" for v n l d df why rc=0 t w q
  [ "$(rec "$f" gate)" = decision ] || return 2
  for="$(rec "$f" for)"; v="$(rec "$f" verdict)"
  case "$for" in attention:*) ;; *) return 2 ;; esac
  case "$v" in continue|relaunch|close) ;; *) return 2 ;; esac
  n="${for#attention:}"; l="$(sed -n "${n}p" "$TD/runs/$RUN/attention" 2>/dev/null)"
  case "$(cut -d' ' -f2 <<<"$l")" in stage-error|stage-stall) ;; *) return 2 ;; esac
  HEALTH_NOW="$(team_now)"; HEALTH_SID="$(session_json session_id 2>/dev/null || true)"
  d="$(rec "$f" decision)"; df="$TD/runs/$RUN/decisions/$d.md"
  why="$(health_verdict_stale "$f" "$role" "$att" "$n" "$l" "$df" "$v")"
  if [ -n "$why" ]; then
    team_session_doorbell "$TD" lead "stale health verdict $(basename "$f"): $why"
    health_log "stale-verdict $(basename "$f"): $why" || true
    return 0
  fi
  case "$v" in
    close) close_run abandon ".agents/team/runs/$RUN/$(basename "$f")" ;;
    relaunch)
      q="$(health_dir)/relaunch-request"
      [ -f "$q" ] || jq -n --arg v "$(basename "$f")" --arg d "$d" --argjson r "$(cur_round)" --arg role "$role" \
        --argjson a "$att" --arg s "$HEALTH_SID" --argjson e "$(health_state_get "$role" "$att" episode)" \
        '{verdict: $v, decision: $d, round: $r, role: $role, attempt: $a, session_id: $s, episode: $e, phase: "requested"}' \
        > "$q.tmp" && mv "$q.tmp" "$q" || return 1
      health_log "relaunch-requested $role $att: $d" || true
      return 0 ;;
  esac
  # continue: one granted resume, never typed twice.
  if health_spent "$role" "$att" "$d"; then
    health_log "granted resume $d already spent" || true
    health_acted "$role" "$att" "$f"; return 0
  fi
  health_send granted "$role" "$att" "$d" || rc=$?
  case "$rc" in
    0) health_acted "$role" "$att" "$f"; return 0 ;;
    3) team_session_doorbell "$TD" lead "stale health verdict $(basename "$f"): the stage moved on before the resume"; return 0 ;;
  esac
  read -r t w < "$(hmk "$role" "$att" sendfail)-$d" 2>/dev/null || return 1
  [ $((HEALTH_NOW - t)) -ge "${TEAM_RESUME_SEND_GRACE_SECS:-300}" ] || return 1
  team_session_doorbell "$TD" lead "resume not delivered $d: $w — open a new decision"
  echo "$(basename "$f")" >> "$TD/runs/$RUN/health-verdicts" || return 1
  return 0
}
health_acted() {  # health_acted <role> <attempt> <verdict file> — carried out: never again
  health_state_set "$1" "$2" '.status = "acted"' || echo "warn: $(hsf "$1" "$2") not set acted"
  echo "$(basename "$3")" >> "$TD/runs/$RUN/health-verdicts" || echo "warn: health-verdicts not written"
}
# health_gate_verdict <verdict file> <role> <attempt> — lead_gate's one call: 0 the caller goes to
# its next verdict (acked when handled), 2 not a health verdict.
health_gate_verdict() {
  local rc=0
  health_verdict "$@" || rc=$?
  case "$rc" in
    0) echo "$(basename "$1")" >> "$TD/verdict-acked"; return 0 ;;
    1) return 0 ;;
    *) return 2 ;;
  esac
}
# health_close_stage <role> <attempt> — a new stage launches: every other open episode of the round
# is over (a finished coder's episode never shows in pending while QA runs). Never fails.
health_close_stage() {
  local f
  for f in "$(health_dir)"/health-*-*.json; do
    [ -f "$f" ] && [ "$(jq -r '.status // ""' "$f" 2>/dev/null)" = open ] || continue
    [ "$(jq -r '"\(.role)-\(.attempt)"' "$f" 2>/dev/null)" != "$1-$2" ] || continue
    jq '.status = "resolved"' "$f" > "$f.tmp" 2>/dev/null && mv "$f.tmp" "$f" || echo "warn: $f not resolved"
  done
  return 0
}

# health_starter_wt → 0 and "<path>\t<HEAD>" of the team's starter worktree (empty: none), 2 no
# teams.starter_root, 1 the registry is unreadable or ambiguous. Found as the automerge check finds it.
health_starter_wt() {
  local sr reg l p="" h="" recs="" hits
  sr="$(jq -r '.teams.starter_root // empty' "$root/.claude/project-profile.json" 2>/dev/null)" || true
  [ -n "$sr" ] || return 2
  case "$sr" in /*) ;; *) sr="$root/$sr" ;; esac
  [ -d "$sr" ] && sr="$(cd "$sr" && pwd -P)" || return 1
  reg="$(git -C "$sr" worktree list --porcelain -z 2>/dev/null | tr '\0' '\n')" || return 1
  while IFS= read -r l; do
    case "$l" in
      "worktree "*) p="${l#worktree }" ;;
      "HEAD "*) h="${l#HEAD }" ;;
      "") [ -z "$p" ] || recs="$recs$p"$'\t'"$h"$'\n'; p=""; h="" ;;
    esac
  done <<<"$reg"
  [ -z "$p" ] || recs="$recs$p"$'\t'"$h"$'\n'
  hits="$(printf '%s' "$recs" | awk -F'\t' -v t="$(basename "$sr")-$TEAM-$(team_json ticket)" \
    '{ n = split($1, s, "/") } s[n] == t')"
  [ "$(printf '%s' "$hits" | grep -c . || true)" -le 1 ] || return 1
  printf '%s\n' "$hits"
}
# health_starter_head → the starter worktree's HEAD for session.json: the sha, none, or unknown.
health_starter_head() {
  local w rc=0
  w="$(health_starter_wt)" || rc=$?
  case "$rc" in
    0) if [ -n "$w" ]; then echo "${w#*$'\t'}"; else echo none; fi ;;
    2) echo none ;;
    *) echo unknown ;;
  esac
}
# health_relaunch_ok <role> <attempt> → 0 when the attempt left no trace (dead_attempt's test, each
# step checked: an unreadable step refuses), else 1 with HEALTH_WHY.
health_relaunch_ok() {
  local input head st tip w rc=0 want
  HEALTH_WHY=""
  [ "$2" = 1 ] || { HEALTH_WHY="attempt $2 is not the first"; return 1; }
  input="$(session_json input_rev)"
  head="$(git -C "$CLONE" rev-parse HEAD 2>/dev/null)" || { HEALTH_WHY="the clone HEAD is unreadable"; return 1; }
  [ "$head" = "$input" ] || { HEALTH_WHY="the clone has commits past its input revision"; return 1; }
  st="$(git -C "$CLONE" status --porcelain 2>/dev/null)" || { HEALTH_WHY="the clone status is unreadable"; return 1; }
  [ -z "$st" ] || { HEALTH_WHY="the clone has uncommitted changes"; return 1; }
  tip="$(git -C "$CLONE" ls-remote origin "refs/heads/$BRANCH" 2>/dev/null)" || { HEALTH_WHY="remote unreadable"; return 1; }
  tip="${tip%%[[:space:]]*}"
  [ -z "$tip" ] || [ "$tip" = "$input" ] || { HEALTH_WHY="the branch was pushed"; return 1; }
  w="$(health_starter_wt)" || rc=$?
  [ "$rc" != 2 ] || return 0
  [ "$rc" = 0 ] || { HEALTH_WHY="the starter worktree registry is unreadable"; return 1; }
  want="$(session_json starter_head)"
  case "$want" in ""|unknown) HEALTH_WHY="the attempt's starter head was not recorded"; return 1 ;; esac
  if [ -z "$w" ]; then
    [ "$want" = none ] || { HEALTH_WHY="the starter worktree is gone"; return 1; }
    return 0
  fi
  [ "${w#*$'\t'}" = "$want" ] || { HEALTH_WHY="the starter worktree moved"; return 1; }
  st="$(git -C "${w%%$'\t'*}" status --porcelain 2>/dev/null)" || { HEALTH_WHY="the starter worktree status is unreadable"; return 1; }
  [ -z "$st" ] || { HEALTH_WHY="the starter worktree has uncommitted changes"; return 1; }
}
# health_relaunch_fence <role> <attempt> <request> → why the request no longer fits the stage, or nothing.
health_relaunch_fence() {
  local q="$3"
  [ "$(jq -r '"\(.role) \(.attempt) \(.round) \(.session_id) \(.episode)"' "$q" 2>/dev/null)" \
    = "$1 $2 $(cur_round) $HEALTH_SID $(health_state_get "$1" "$2" episode)" ] \
    || { echo "the request is not for the current stage session and episode"; return 0; }
  [ "$(health_state_get "$1" "$2" status)" = open ] || { echo "the episode is $(health_state_get "$1" "$2" status)"; return 0; }
  ! team_cancelled || { echo "the run is cancelled"; return 0; }
  [ -z "$(new_record "$1" "$2")" ] || { echo "a new record arrived"; return 0; }
  health_eligible "$1" "$2" || echo "another wait owns the stage"
}
# health_relaunch_refuse <role> <attempt> <request> <why> [notrace] — terminal: ring, record, drop.
health_relaunch_refuse() {
  local v f; v="$(jq -r '.verdict // ""' "$3" 2>/dev/null)"; f="$(hsf "$1" "$2")"
  if team_lead_on; then
    team_session_doorbell "$TD" lead "relaunch refused $1 $2: $4 — the stage keeps its session; open a new decision (continue or close)"
  fi
  echo "relaunch refused $1 $2: $4"
  if [ -n "${5:-}" ] && [ -f "$f" ]; then
    jq --arg w "$4" '.relaunch = {available: false, why: $w}' "$f" > "$f.tmp" && mv "$f.tmp" "$f" || echo "warn: $f not written"
  fi
  [ -z "$v" ] || echo "$v" >> "$TD/runs/$RUN/health-verdicts" || true
  health_log "relaunch-refused $1 $2: $4" || true
  rm -f "$3"
}
# health_relaunch <role> <attempt> — every poll, called plain (errexit holds): a recorded relaunch
# request is carried out — no-trace probes, fence, send lock, kill, attempt 2 — or refused. Always
# 0; HEALTH_RELAUNCHED=1 after a launch. A probe that cannot tell gone from alive keeps the request.
health_relaunch() {
  local role="$1" att="$2" q own="runner pid=$$ relaunch" why h rc=0 d live=0
  HEALTH_RELAUNCHED=0; q="$(health_dir)/relaunch-request"
  [ -f "$q" ] || return 0
  HEALTH_NOW="$(team_now)"; HEALTH_SID="$(session_json session_id 2>/dev/null || true)"
  d="$(jq -r '.decision // ""' "$q" 2>/dev/null || true)"
  health_relaunch_ok "$role" "$att" || { health_relaunch_refuse "$role" "$att" "$q" "$HEALTH_WHY" notrace; return 0; }
  why="$(health_relaunch_fence "$role" "$att" "$q")"
  [ -z "$why" ] || { health_relaunch_refuse "$role" "$att" "$q" "$why"; return 0; }
  sh_alive "$(sess_name "$role")" >/dev/null 2>&1 || live=$?
  case "$live" in
    3) health_relaunch_launch "$role" "$att" "$q" "$d"; return 0 ;;
    0) ;;
    *) echo "warn: relaunch of $role $att waits — the session's liveness cannot be read"; return 0 ;;
  esac
  h="$(team_send_lock "$TD" "$role" "${TEAM_SEND_LOCK_WAIT:-30}" "$own")" \
    || { health_relaunch_refuse "$role" "$att" "$q" "send lock held by $h"; return 0; }
  why="$(health_relaunch_fence "$role" "$att" "$q")"
  health_read "$role"
  case "$HS_STATE" in error|idle|done) ;; *) why="${why:-the stage is ${HS_STATE:-unreadable} again}" ;; esac
  if [ -n "$why" ]; then team_send_unlock "$TD" "$role"; health_relaunch_refuse "$role" "$att" "$q" "$why"; return 0; fi
  jq '.phase = "ending"' "$q" > "$q.tmp" && mv "$q.tmp" "$q" || { team_send_unlock "$TD" "$role"; echo "warn: $q not written"; return 0; }
  health_log "relaunch-intent $role $att: $d" || true
  sh_kill "$(sess_name "$role")" --team-dir "$TD" --owner "$own" --graceful "$EXIT_WAIT" --lock-held "$own" \
    --if-state "error|idle|done" >/dev/null 2>&1 || rc=$?
  team_send_unlock "$TD" "$role"
  [ "$rc" != 4 ] || { health_relaunch_refuse "$role" "$att" "$q" "the stage is working again"; return 0; }
  live=0; sh_alive "$(sess_name "$role")" >/dev/null 2>&1 || live=$?
  case "$live" in
    3) health_relaunch_launch "$role" "$att" "$q" "$d" ;;
    0) health_relaunch_refuse "$role" "$att" "$q" "session did not end" ;;
    *) echo "warn: relaunch of $role $att waits — the session's liveness cannot be read" ;;
  esac
  return 0
}
health_relaunch_launch() {  # the session is confirmed gone: attempt 2 (launch dies on its own failure)
  health_acted "$1" "$2" "$(jq -r '.verdict // "relaunch"' "$3")"
  launch "$1" 2
  rm -f "$3"
  health_log "relaunch $1 $2: $4" || true
  echo "relaunch $1 $2: $4"
  HEALTH_RELAUNCHED=1
}
