#!/usr/bin/env bash
# Pending human decisions of the per-run TeamLead: runs/<run>/decisions/d-<n>.md. Sourced by
# team-lead.sh after resolve (TD, RUN, MAIN, LIB set), never executed. Bash 3.2.
#   decision open <team> --source <run file|attention:<n>> --question "<text>" [--options "<a|b>"]
#     [--recommend "<text>"] [--notify human_decision|abandon_decision] [--gate plan]
#     [--reason human-only|no-rule|lead-unsure|channel-failed|guard]
#     [--finding <overlap-finding item>]   (#584: --source teamlead-notes.md, --options
#     "close|merge-with-follow-up"; the base name of the Supervisor's routed item in the team's inbox)
#   decision open <team> --ask a-<n> [--question "<text>"] [--options "<a|b>"] [--recommend "<text>"]
#     [--reason human-only|no-rule|lead-unsure|channel-failed|guard]
#     (an operator-tier ask, or a workflow human gate in a question: bound to the ask; --question
#     is also the neutral dialog text of a single-question ask whose own text argues for an option)
#   decision answer <team> d-<n> --text "<Operator answer>" | --from-ask
#     [--outcome continue|close|more-revise|approve|relaunch|allow|deny]
#     [--tuning rule|TeamLead|none --why "<line>"]   (both required when the lead records the answer)
#   decision relay <team> d-<n> --text "<team> d-<n> <reply>"   (the Supervisor, main checkout)
#   decision answer <team> d-<n> --delegated --run <run> --ask a-<n> --attempt <n> --session <sid>
#     --request <digest> --mandate m-<uuid> --class <class> --text "d-<n> <reply>" --why "<line>"
#   decision answer <team> d-<n> --delegated --run <run> --request <digest> --mandate m-<uuid>
#     --class <class> --text "d-<n> <reply>" --why "<line>"   (#437: a decision bound to no ask;
#     <digest> = sha256 of the sorted compact JSON {question, source} — its ## Question line and
#     its source: — d_unbound_digest; the reply is plain words, never a control outcome)
#   decision handback <team> d-<n> [--unreachable] --why "<line>"   (both: the Supervisor, main checkout)
#   decision withdraw <team> d-<n> --why "<line>"     decision list <team> [--pending]
#   decision open <team> --batch <file> [--question "<line>"] [--recommend allow|deny] [--source …]
#     (#322: an Operator decision of kind batch — team_batch.py prepare copies the entries into
#     decisions/d-<n>.batch.json, its sha256 goes into batch_sha256 and the rendered entries into
#     the question and the dialog; the reply `d-<n> allow|deny` (d_batch_reply) sets answer_outcome;
#     each entry then answers its exact request once, team-ask-hook.sh)
#   decision revoke <team> d-<n> --why "<line>"       (lead or Supervisor: an answered batch grants no more)
#   decision channel <team> [d-<n>]   (#619) the run's channel — dialog | relay — <cause> | pending —
#     <reason> — or that decision's route — route: dialog | route: relay — <the Supervisor-window
#     line> | route: pending — <reason> (team-lead-lib.sh team_decision_route); open prints the route
#     after its [d-<n>] line. Read-only.
# Delegation (team-mandate.sh, team-lead.md §7): open marks an ask-bound decision whose class the
# Operator's mandate covers `delegate: supervisor` and files it in the Supervisor's inbox; the
# runner holds its Operator notification while that stands. answer --delegated records the
# Supervisor's own answer as `answered_via: supervisor-delegated <uuid>` — never the Operator's:
# no operator touch, no touch-log entry, no dialog evidence — pinned once in
# <main>/.agents/team/delegated/<team>-<run>-d-<n>.json and re-verified by the stage hook.
# handback returns a delegated decision to the Operator.
# #437, for a lead launched with the `Delegated beyond the ask` rule: a stop (text) ask and a
# decision bound to no ask (an open item: --source <run file>, --reason no-rule|lead-unsure, no gate,
# no abandon, never attention:<n> or a batch) route the same way when the mandate's kinds name
# them (text, unbound). An unbound delegated answer carries no answer_outcome; the lead applies it
# from the file. A source a handed-back unbound decision named is never delegated again.
# #517, for a lead launched with the `Delegated human-only` rule, under a /delegate line naming
# everything: every other decision is class operator (d_class) — an operator-tier ask the checker
# calls delegable, a human-only / channel-failed / guard escalation, a plan gate, an abandon
# decision, an attention item, an open item with control options — never a batch or an overlap
# decision. Under that line every delegated reply is the decision's recommendation
# (d_reply_follows); an unbound class-operator reply equal to a control option records it as
# answer_outcome, which team-verdict.sh accepts only after mandate_control_verified.
# #578, for a lead launched with the `No human needed` rule, under a /delegate line naming
# no-human-needed: class operator as under everything, plus class batch (a batch decision, its
# --request binding the copy's contents, mandate_batch_digest) and class no-tool (a permission the
# checker confirms as refused: the only reply is deny). Any reply the decision's parser takes is
# accepted (no recommendation rule); handback refuses but --unreachable; every answer writes its
# ledger rows (mandate_ledger_from_pin), a no-tool deny a not-done row too. An overlap decision
# stays the Operator's under every grant but no-human-needed (#584, class overlap).
# #584, for a lead launched with the `Delegated overlap` rule, under a no-human-needed line typed
# after the scope marker: a ready run's overlap decision opened with --finding <item> (the
# Supervisor's routed overlap-finding item for this run, its reader entry with findings naming this
# ticket, the runner's accepted event on file) is class overlap. Its reply is close or
# merge-with-follow-up (no answer_outcome); its --request binds the ledger entry's list digest
# (mandate_overlap_digest); the Supervisor acts on it only after team-delegate.sh overlap and
# team-overlap.sh record --delegated verify it (mandate_overlap_verified).
# A lead launched with teamlead.json ask_operator (the new path; an older lead keeps the contract
# below unchanged): open needs the Operator's choices — --options "a|b" (2–4), derived for an ask
# (permission/plan allow|deny, a question its labels), for --notify abandon_decision
# (continue|close) and for --gate plan (approve|revise|close) — and --recommend <one of them>; it
# stores the AskUserQuestion input under `## Dialog` and prints it as `ask-operator: <json>`. The
# lead raises that dialog verbatim; answer --from-ask then reads the Operator's answer entry from
# the lead's own transcript (team-evidence.sh: a dialog equal to ## Dialog, a lead session the
# anchor records, a clean registration snapshot) and records answered_via `teamlead-ask <uuid>`.
# open writes the file (status pending), then the escalate verdict with --notify, so the runner
# notifies the Operator once. answer asks for a human: from the TeamLead window, where the lead's
# own transcript must hold a row typed by a person (not a doorbell, at or after created_at) whose
# whole text equals the answer, in a recorded lead session with a clean launch snapshot (#620),
# or on a TTY (the id typed to confirm) — a maintainer route, never
# offered to the Operator: a refusal names the decision's route instead (#619, d_route_text). Both
# raise the bar; neither is proof (team-lead.md §7, "Limit of the human binding"). A decision bound to an ask (bind_ask)
# is answered by a fixed reply the Operator types — `d-<n> allow` | `d-<n> deny: <what instead>`
# (permission, plan) or `d-<n> <answer>` (question, text; several questions:
# `d-<n> <header>: <label>; <header>: <label>`) — and answer derives answer_outcome /
# answer_value / answer_map from it; team-answer.sh relays exactly those. A human answer appends
# `<utc> decision d-<n>` to runs/<run>/operator-touches and one entry to the project's touch log
# (`touches.sh add`, .agents/reference/operator-touches.md).
# relay: the Operator typed `<team> d-<n> <reply>` in the Supervisor window; the Supervisor passes
# that exact message. It must be the newest such message in the Supervisor's own transcript (typed,
# no machine or [peer] line, after the decision opened and never before the run started); the
# answer is recorded as answer would (answered_via: supervisor-window <uuid>, relayed_by,
# relayed_session), pinned once in <main>/.agents/team/relays/<team>-<run>-d-<n>.json, and the lead
# is rung to apply it. A run whose lead prompt predates the relay is refused (answer in its window).
# Every decision write takes the run's ask lock (team-ask.sh ask_lock), as the runner's do.

dfm() { sed -n '/^---$/,/^---$/p' "$1" | sed -n "s/^$2: *//p" | head -n 1; }
dfm_set() {  # dfm_set <file> <key> <value> — replace or add one frontmatter key, atomically
  # ENVIRON, not -v: awk -v expands backslash escapes, so `C:\tmp` or `\"` would be mangled.
  FM_K="$2" FM_V="$3" awk '/^---$/ { n++; if (n == 2 && !done) print ENVIRON["FM_K"] ": " ENVIRON["FM_V"]; print; next }
    n == 1 && index($0, ENVIRON["FM_K"] ": ") == 1 { print ENVIRON["FM_K"] ": " ENVIRON["FM_V"]; done = 1; next } { print }' "$1" > "$1.tmp"
  mv "$1.tmp" "$1"
}
d_bad() { echo "error: $2" >&2; exit "$1"; }
# d_batch_reply <d-n> <text> → allow | deny (rc 0): the one reply of a batch decision, keyed by its
# id — exactly `d-<n> allow` or `d-<n> deny[: …]`; rc 1 for anything else (another decision too).
d_batch_reply() {
  local t; t="$(jq -rn --arg m "$2" '$m | sub("^\\s+"; "") | sub("\\s+$"; "")')"
  case "$t" in "$1 allow") echo allow ;; "$1 deny"|"$1 deny:"*) echo deny ;; *) return 1 ;; esac
}
d_reply_shape() {  # d_reply_shape <a-n> — the reply form of a multi-question ask
  local k s=""
  while IFS= read -r k; do s="${s:+$s; }$k: <label>"; done < <(team_reply_keys "$ASK_D/$1.json")
  printf '%s\n' "$s"
}
# d_route_line <decision file> <d-n> → `route: dialog` | `route: relay — <the relay line>` |
# `route: pending — <reason>`: where the Operator answers that decision now (#619).
d_route_line() {
  local rt
  rt="$(team_decision_route "$MAIN" "${TD%/.agents/team}" "$RUN" "$1")"
  case "${rt%%$'\t'*}" in
    dialog) echo "route: dialog" ;;
    relay) echo "route: relay — $(team_relay_line_of "$(jq -r .team "$TD/team.json")" "$2" "$(cut -f3 <<<"$rt")" "$(cut -f4 <<<"$rt")")" ;;
    *) echo "route: pending — $(cut -f2 <<<"$rt")" ;;
  esac
}
# d_route_text <decision file> <d-n> [<relay suffix>] → the refusal's pointer to where the Operator
# answers now, never a command for the Operator (#619); the suffix is printed only on route relay (#636).
d_route_text() {
  local rt
  rt="$(team_decision_route "$MAIN" "${TD%/.agents/team}" "$RUN" "$1")"
  case "${rt%%$'\t'*}" in
    dialog) echo "the TeamLead's dialog is the channel — raise the decision's dialog again" ;;
    relay) echo "the Operator answers in the Supervisor window — show the decision card and this line: $(team_relay_line_of "$(jq -r .team "$TD/team.json")" "$2" "$(cut -f3 <<<"$rt")" "$(cut -f4 <<<"$rt")")${3:-}" ;;
    *) echo "the decision stays pending until a trusted channel is back ($(cut -f2 <<<"$rt"))" ;;
  esac
}
# decision_channel [d-<n>] — the run's channel (dialog | relay — <cause> | pending — <reason>), or
# that decision's route; read before every dialog, re-raise or relay line (the open output can be stale).
decision_channel() {
  local ch f
  if [ $# -ge 1 ]; then f="$(d_file "$1")" || return; d_route_line "$f" "$1"; return 0; fi
  ch="$(team_decision_channel "$MAIN" "${TD%/.agents/team}" "$RUN")"
  case "${ch%%$'\t'*}" in
    dialog) echo dialog ;;
    relay) echo "relay — $(cut -f2 <<<"$ch")" ;;
    *) echo "pending — $(cut -f2 <<<"$ch")" ;;
  esac
}
d_resolve() {  # d_resolve <file> — its Operator notification is answered or moot (#97); never fails
  [ -n "$(dfm "$1" notify)" ] || return 0
  bash "$LIB/notify.sh" resolve --team "$(jq -r .team "$TD/team.json")" --run "$RUN" \
    --decision "$(dfm "$1" id)" >/dev/null 2>&1 || true
}
# d_reason_default <a-n|""> <gate> <notify> — the touch-log reason when the lead names none: an
# operator-tier ask, a plan gate or an abandon decision is human-only, anything else no-rule.
d_reason_default() {
  if [ -n "$1" ] && ask_init "$TD" 2>/dev/null && [ "$(ask_get "$1" tier || true)" = operator ]; then
    echo human-only
  elif [ "$2" = plan ] || [ "$3" = abandon_decision ]; then echo human-only
  else echo no-rule; fi
}
d_touch_reason() {  # d_touch_reason <file> — its touch_reason, derived for a file an older copy opened
  local r; r="$(dfm "$1" touch_reason)"
  [ -n "$r" ] || r="$(d_reason_default "$(dfm "$1" bind_ask)" "$(dfm "$1" gate)" "$(dfm "$1" notify)")"
  echo "$r"
}
# d_touch_log <file> <d-n> <ask> <ask kind> <outcome> <answer value> <reply rest> <text>
# [<relay session>] — the answered decision as one entry of the project's touch log (a relayed one
# names the Supervisor and its session); a failure warns, the answer stands.
d_touch_log() {
  local f="$1" kind=decision ans c a ws="" stage inp=()
  # A bound permission ask: its masked tool input goes into the entry (operator-touches.md → input).
  [ -n "$3" ] && [ "$4" = permission ] && [ -f "$ASK_D/$3.json" ] && inp=(--input-file "$ASK_D/$3.json")
  if [ -n "$3" ]; then kind="${4:-decision}"; elif [ "$(dfm "$f" gate)" = plan ]; then kind=plan; fi
  case "$3:$4" in
    :*) ans="$8" ;;
    *:permission|*:plan) ans="$5"; [ -z "$6" ] || ans="deny: $6" ;;
    *) ans="$7" ;;
  esac
  c="$(team_epoch "$(dfm "$f" created_at)")"; a="$(team_epoch "$(dfm "$f" answered_at)")"
  [ "$c" -le 0 ] || [ "$a" -lt "$c" ] || ws=$(( a - c ))
  stage="$(dfm "$f" stage)"; case "$stage" in ""|-) stage=TeamLead ;; esac
  bash "$LIB/touches.sh" add --main "$MAIN" \
    --where "team $(jq -r .team "$TD/team.json") / $(jq -r .ticket "$TD/team.json") / $stage" \
    --kind "$kind" --reason "$(d_touch_reason "$f")" --what "$(sed -n '/^## Question$/{n;p;q;}' "$f")" \
    --answer "$ans" ${ws:+--wait-s "$ws"} ${9:+--relayed-by Supervisor --relayed-session "$9"} \
    ${inp[@]+"${inp[@]}"} >/dev/null 2>&1 || echo "warn: touch not recorded ($2)" >&2
}

# d_record <file> <d-n> <how> <outcome> <answer value> <answer map> <text> [<answered session>]
# [<relay session>] — publish the answered decision in one rename: the question part kept, every
# status/answered_*/answer_*/relayed_* key and any ## Answer body rewritten from the arguments, so
# `status: answered` never appears without its fields. The caller holds the ask lock.
d_record() {
  local tmp="$DD/.$2.md.rec.$$"
  R_HOW="$3" R_OUT="$4" R_VAL="$5" R_MAP="$6" R_TXT="$7" R_ES="${8:-}" R_RS="${9:-}" R_AT="$(team_utc)" awk '
    function e(k, v) { if (v != "") print k ": " v }
    /^---$/ && fm < 2 { fm++
      if (fm == 2) { print "status: answered"; e("answered_at", ENVIRON["R_AT"]); e("answered_via", ENVIRON["R_HOW"])
        e("answered_session", ENVIRON["R_ES"]); e("answer_outcome", ENVIRON["R_OUT"])
        e("answer_value", ENVIRON["R_VAL"]); e("answer_map", ENVIRON["R_MAP"])
        if (ENVIRON["R_RS"] != "") { print "relayed_by: Supervisor"; e("relayed_session", ENVIRON["R_RS"]) } }
      print; next }
    fm == 1 && /^(status|answered_[a-z_]*|answer_[a-z_]*|relayed_[a-z_]*):/ { next }
    fm == 2 && /^## Answer$/ { skip = 1; next }
    skip && /^## / { skip = 0 }
    skip { next }
    { print }
    END { printf "\n## Answer\n%s\n", ENVIRON["R_TXT"] }' "$1" > "$tmp" && mv "$tmp" "$1" \
    || { rm -f "$tmp"; return 1; }
}

# d_record_post <file> <d-n> <ask> <ask kind> <outcome> <answer value> <reply rest> <text>
# [<relay session>] — after the lock: the Operator touch, the touch-log entry, the notification resolved.
d_record_post() {
  echo "$(team_utc) decision $2" >> "$TD/runs/$RUN/operator-touches"
  d_touch_log "$1" "$2" "$3" "$4" "$5" "$6" "$7" "$8" "${9:-}"
  d_resolve "$1"
}

# d_lock — the run's ask lock (one lock for its asks and decisions); exit 4 when it cannot be taken.
d_lock() { ask_init "$TD" && ask_lock || d_bad 4 "cannot take the ask lock of run $RUN"; }
# d_ask_state <a-n> — ask_state for a caller holding the lock (ask_state takes it, not reentrant).
d_ask_state() { [ ! -f "$ASK_D/$1.json" ] || ask_reconcile "$1"; ask_get "$1" state; }
d_file() {  # d_file <d-n> → path, or exit 2/4
  [[ "$1" =~ ^d-[0-9]+$ ]] || d_bad 2 "decision id must be d-<n>"
  [ -f "$DD/$1.md" ] || d_bad 4 "no decision $1 in runs/$RUN/decisions/"
  echo "$DD/$1.md"
}
one_line() { [ -n "$1" ] && [[ "$1" != *$'\n'* ]]; }

# notes_add <heading> <line> — one line at the end of a section of the lead's notes (team-lead.md
# §10); the file gets its six headings first when absent.
notes_add() {
  local f="$TD/runs/$RUN/teamlead-notes.md" h
  [ -f "$f" ] || ( IFS='|'; for h in $NOTES_HEADINGS; do printf '%s\n\n' "$h"; done ) > "$f"
  grep -qxF "$1" "$f" || printf '\n%s\n' "$1" >> "$f"
  NH="$1" NL="$2" awk '
    s && /^## / { print ENVIRON["NL"]; print ""; s = 0; b = 0 }
    s && /^$/ { b++; next }
    s { for (; b > 0; b--) print ""; print; next }
    $0 == ENVIRON["NH"] { s = 1; print; next }
    { print }
    END { if (s) print ENVIRON["NL"] }' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
}

# notes_tune <d-n> <tuning> <why> — completes the decision's Operator-case line (added by open).
notes_tune() {
  local f="$TD/runs/$RUN/teamlead-notes.md" p="- $1 " t="— tuning: pending"
  if grep -q "^- $1 .*— tuning: pending\$" "$f" 2>/dev/null; then
    NP="$p" NT="$t" NR="— tuning: $2 — $3" awk '
      BEGIN { p = ENVIRON["NP"]; t = ENVIRON["NT"]; r = ENVIRON["NR"] }
      index($0, p) == 1 && substr($0, length($0) - length(t) + 1) == t {
        $0 = substr($0, 1, length($0) - length(t)) r }
      { print }' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
  else
    notes_add "## Operator cases" "- $1 (answered) — tuning: $2 — $3"
  fi
}

# The dialog's recommended option goes first, its description marked; every other text is kept.
D_RECFIRST='def recfirst($r): (map(select(.label == $r)) | map(.description = ("Recommended — " + .label
  + (if (.description // "") == "" then "" else ". " + .description end)))) + map(select(.label != $r));'
# A stage question carries one recommendation, the lead's: the option goes first with the label
# suffix; the stage's own markers are stripped (ASK_LABEL_JQ unrec) and its pitch is attributed.
D_REC_SUFFIX=' (Recommended)'
D_RECQ='def recq($r; $s): (map(select(.label == $r)) | map(.label += $s)) + map(select(.label != $r));
  def marked: test("[\\[(]\\s*recommended\\s*[\\])]"; "i");'
# The labels a stage marked recommended in one question (after ASK_LABEL_JQ): what the everything
# grant's eligibility, its reply check and the ledger's stage_recommendation read (#517).
D_MARKED='def stage_marked: [(.options // [])[].label | select(unrec != .)];'

# d_default_options <gate> <notify> → the Operator's choices of a decision opened without
# --options: an abandon decision continue|close, a plan gate approve|revise|close (past the revise
# limit the lead passes its own); nothing otherwise.
d_default_options() {
  if [ "$2" = abandon_decision ]; then echo "continue|close"
  elif [ "$1" = plan ]; then echo "approve|revise|close"; fi
}

# d_dialog <d-n> <ask|""> <kind> <dialog question> <options> <recommend> <gate> <notify>
# [<neutral question>] — the Operator's AskUserQuestion input of a new-path decision, built from
# the filed ask payload (never the shortened one-line summary); d_bad 2, nothing written, when it
# does not validate. The neutral question is the lead's own --question of a single-question ask.
d_dialog() {
  local d="$1" ask="$2" kind="$3" dq="$4" opts="$5" rec="$6" gate="$7" notify="$8" nq="${9:-}" j
  case "$kind" in
    permission|plan)
      # The target is what the Operator decides on: never cut (Bash the whole command, an MCP or
      # other tool its whole input).
      j="$(jq -c --arg d "$d" --arg a "$ask" --arg r "$rec" --arg k "$kind" "$D_RECFIRST"'
        .role as $role | .payload as $p | ($p.tool_name // "?") as $t | ($p.tool_input // {}) as $i
        | (if $t == "Bash" then ($i.command // "")
           elif ($t == "Edit" or $t == "Write" or $t == "NotebookEdit" or $t == "MultiEdit") then ($i.file_path // $i.notebook_path // "")
           elif $t == "WebFetch" then ($i.url // "")
           elif $t == "ExitPlanMode" then ((($i.plan // "") | split("\n") | map(select(test("\\S"))) | .[0] // "") + " (full plan: asks/\($a).json)")
           else ($i | tojson) end) as $target
        | {questions: [{question: "\($d) \($role): \($t) \($target)", header: $d, multiSelect: false,
            options: ([{label: "allow", description: (if $k == "plan" then "approve the plan as written" else "run it as asked" end)},
              {label: "deny", description: "type \"deny: <what instead>\" through Other"}] | recfirst($r))}]}' "$ASK_D/$ask.json")" ;;
    question)
      # One recommendation, the lead's: stage markers leave the labels, the text after the question
      # that argues for an option (or, with a neutral --question, the stage's whole text) moves to
      # a "<stage> recommends: …" line, and only the lead's option gets the suffix.
      j="$(jq -c --arg d "$d" --arg r "$rec" --arg nq "$nq" --arg s "$D_REC_SUFFIX" "$ASK_LABEL_JQ$D_RECQ"'
        .role as $role | (.payload.tool_input.questions // []) as $qs
        | [$qs | to_entries[] | .key as $k | .value as $q
            | (if $nq != "" and ($qs | length) == 1 then {h: $nq, p: ($q.question // "")}
               else (($q.question // "") | pitchcut) end) as $c
            | [($q.options // [])[] | .label | select(unrec != .) | unrec] as $m
            | (if $c.p == "" and ($m | length) == 0 then ""
               else "\n\n\($role) "
                 + (if ($m | length) > 0 or ($c.p | argues) then "recommends: " else "adds: " end)
                 + ([($m | join(" / ")), $c.p] | map(select(. != "")) | join(" — ")) end) as $line
            | {head: $c.h,
               q: {question: ("\($d) " + (if ($qs | length) == 1 then "\($role): " else "" end) + $c.h + $line),
                 header: (if ($qs | length) == 1 then $d else ($q.header // "\($d)/\($k + 1)") end),
                 multiSelect: ($q.multiSelect // false),
                 options: ([($q.options // [])[] | {label: (.label | unrec), description: (.description // "")}]
                   | if $k == 0 then recq($r; $s) else . end)}}]
        | {questions: map(.q), heads: map(.head)}' "$ASK_D/$ask.json")" ;;
    *)
      [ -n "$opts" ] || opts="$(d_default_options "$gate" "$notify")"
      [ -n "$opts" ] || d_bad 2 "decision open needs --options \"a|b\" (the Operator's dialog choices)"
      j="$(jq -cn --arg d "$d" --arg q "$dq" --arg o "$opts" --arg r "$rec" "$D_RECFIRST"'
        def desc: {continue: "keep the run going", close: "close the run without a merge",
          approve: "approve the plan", revise: "send the plan back for a revision",
          "more-revise": "grant one more plan revision past the limit",
          relaunch: "relaunch the stage attempt (no work left behind)"}[.] // "answer \(.)";
        {questions: [{question: "\($d) \($q)", header: $d, multiSelect: false,
          options: ([$o | split("|")[] | sub("^\\s+"; "") | sub("\\s+$"; "") | select(. != "")
            | {label: ., description: desc}] | recfirst($r))}]}')" ;;
  esac
  [ -n "$j" ] || d_bad 2 "the dialog of $d could not be built"
  if [ "$kind" = question ]; then
    jq -e --arg r "$rec$D_REC_SUFFIX" 'any(.questions[0].options[]; .label == $r)' <<<"$j" >/dev/null 2>&1 \
      || d_bad 2 "--recommend must name one of: $(jq -r '[.questions[0].options[].label] | sort | join("|")' <<<"$j")"
    # The rendered dialog, before anything is written or notified: exactly one recommended option
    # — the lead's, first — and a single question's text no longer argues for one.
    jq -e --arg r "$rec$D_REC_SUFFIX" "$D_RECQ"'
      ([.questions[].options[].label | select(marked)] == [$r]) and .questions[0].options[0].label == $r' \
      <<<"$j" >/dev/null 2>&1 \
      || d_bad 2 "the dialog of $d must carry exactly one recommended option, the lead's, first — its labels: $(jq -r '[.questions[].options[].label] | join("|")' <<<"$j")"
    jq -e "$ASK_LABEL_JQ"'all(.heads[]; argues | not)' <<<"$j" >/dev/null 2>&1 \
      || d_bad 2 "a question text of $ask argues for an option — $(if [ "$(jq -r '.heads | length' <<<"$j")" = 1 ]; then
        echo "pass a neutral one-line --question (the stage's own text moves to its \"recommends:\" line)"
      else echo "several questions take no --question: answer the ask with --text, asking the stage to ask again with the question text free of a recommendation"; fi)"
    j="$(jq -c 'del(.heads)' <<<"$j")"
  else
    jq -e --arg r "$rec" 'any(.questions[0].options[]; .label == $r)' <<<"$j" >/dev/null 2>&1 \
      || d_bad 2 "--recommend must name one of: $(jq -r '[.questions[0].options[].label] | sort | join("|")' <<<"$j")"
  fi
  jq -e '(.questions | length) >= 1 and (.questions | length) <= 4
    and all(.questions[]; (.options | length) >= 2 and (.options | length) <= 4
      and ((.header // "") | length) <= 12 and ((.options | map(.label) | unique | length) == (.options | length)))' \
    <<<"$j" >/dev/null 2>&1 \
    || d_bad 2 "the dialog of $d does not validate (1–4 questions, 2–4 distinct options each, a header of at most 12 characters)"
  printf '%s\n' "$j"
}

# d_lead_knows <marker> — the newest lead prompt of the run carries that rule (a lead launched
# before a rule existed cannot apply an answer that depends on it).
d_lead_knows() {
  local rd="$TD/runs/$RUN" pl
  pl="$(ls "$rd" 2>/dev/null | sed -n 's/^lead-\([0-9]*\)\.prompt\.md$/\1/p' | sort -n | tail -n 1 || true)"
  [ -n "$pl" ] && grep -q "$1" "$rd/lead-$pl.prompt.md" 2>/dev/null
}

# d_canon_source <source> → the run-relative path of an unbound decision's source file (the
# spelling team-verdict.sh's decision gate uses: no runs/<run>/ prefix, a bare record name of a
# rework round under its r<n>/), so one record has one spelling; attention:<n> and a batch copy
# pass unchanged. rc 2 for an absolute, empty or `..` path or a file that is not there.
d_canon_source() {
  local s="$1" ref
  case "$s" in attention:*|batch|decisions/*.batch.json) echo "$s"; return 0 ;; esac
  s="${s#"$TD/runs/$RUN/"}"; s="${s#.agents/team/runs/"$RUN"/}"; s="${s#./}"
  case "$s" in ''|/*|*..*) return 2 ;; esac
  ref="$(team_run_ref "$TD" "$RUN")"
  case "$s" in */*) ;; *) [ "$ref" = "$RUN" ] || [ ! -f "$TD/runs/$ref/$s" ] || s="${ref#"$RUN"/}/$s" ;; esac
  [ -f "$TD/runs/$RUN/$s" ] || return 2
  echo "$s"
}

# d_unbound_digest <decision file> → the sha256 of an unbound decision's request, canonical: the
# sorted compact JSON {question, source} of its `source:` and its ## Question line — what the
# Supervisor's delegated answer names in --request (#437).
d_unbound_digest() {
  . "$LIB/team-evidence.sh" 2>/dev/null || return 1
  mandate_unbound_digest "$(dfm "$1" source)" "$(sed -n '/^## Question$/{n;p;q;}' "$1")"
}

# d_issued_digest <decision file> → the --request digest a delegated answer names: the ask's filed
# request, a batch's contents (mandate_batch_digest, #578) or an unbound decision's source and question.
d_issued_digest() {
  local a; a="$(dfm "$1" bind_ask)"
  if [ -n "$a" ]; then d_request_digest "$ASK_D/$a.json"
  elif [ -n "$(dfm "$1" overlap_entry)" ]; then
    . "$LIB/team-evidence.sh" 2>/dev/null || return 1
    mandate_overlap_digest "$MAIN" "$1"
  elif [ "$(dfm "$1" kind)" = batch ]; then
    . "$LIB/team-evidence.sh" 2>/dev/null || return 1
    mandate_batch_digest "$1"
  else d_unbound_digest "$1"; fi
}

# The control outcomes — the Operator's alone, never a delegated answer to a decision bound to no ask.
D_CONTROL_RE='continue|close|more-revise|approve|relaunch'

# d_unbound_routable <decision file|-> <source> <touch reason> [<options a|b>] → 0 when a decision
# bound to no ask may go to the Supervisor (#437): a lead launched with the `Delegated beyond the
# ask` rule; a run file as its source (never attention:<n> or a batch); no control outcome among its
# options — the Supervisor may give none; a no-rule or lead-unsure escalation; and no decision on
# the same source the Supervisor handed back (that source is the Operator's for good). Checked at
# open (options as given) and again at the answer (options from the file's ## Options); a gate or
# abandon decision is refused by both callers before.
d_unbound_routable() {
  local o
  d_lead_knows 'Delegated beyond the ask' || return 1
  case "$2" in ''|attention:*|batch|decisions/*|/*|*..*) return 1 ;; esac
  [ -f "$TD/runs/$RUN/$2" ] || return 1
  [ "$1" = - ] || [ "$(dfm "$1" kind)" != batch ] || return 1
  if [ "$1" = - ]; then o="${4:-}"; else o="$(d_options "$1")"; fi
  ! tr '|' '\n' <<<"$o" | grep -qixE "[[:space:]]*($D_CONTROL_RE)[[:space:]]*" || return 1
  [ -n "$(mandate_unbound_class "$3")" ] || return 1
  ! d_source_handed_back "$2"
}

# d_source_handed_back <source> → 0 when a decision on that source was handed back by the
# Supervisor (the source is the Operator's for good).
d_source_handed_back() {
  local x
  for x in "$DD"/d-*.md; do
    [ -f "$x" ] && [ "$(dfm "$x" delegate)" = handed-back ] && [ "$(dfm "$x" source)" = "$1" ] && return 0
  done
  return 1
}

# d_is_batch <decision file|-> <source> [<kind>] → 0 for a batch decision, whatever its source spelling.
d_is_batch() {
  [ "${3:-}" != batch ] || return 0
  case "$2" in batch|decisions/*.batch.json) return 0 ;; esac
  [ "$1" != - ] && [ "$(dfm "$1" kind)" = batch ]
}

# d_overlap_item <item base name> → "<ledger>\t<entry id>" of the Supervisor's overlap-finding item
# routed to this team for this run (#584): <main>/.agents/team/inbox/<team>/{new,done}/<name>, its
# frontmatter event overlap-finding, from Supervisor, this ticket and run, a ref under
# .agents/team/overlap/ that exists, and its message line (after the generated summary,
# team-inbox.sh) starting `entry r<n>:`. rc 2 with the reason on stderr otherwise.
d_overlap_item() {
  local n="$1" team tk p="" x ref msg
  case "$n" in ''|*/*|*..*) echo "--finding takes the base name of an inbox item" >&2; return 2 ;; esac
  team="$(jq -r .team "$TD/team.json")"; tk="$(jq -r '.ticket // ""' "$TD/team.json")"
  for x in new done; do
    if [ -f "$MAIN/.agents/team/inbox/$team/$x/$n" ] && [ ! -L "$MAIN/.agents/team/inbox/$team/$x/$n" ]; then
      p="$MAIN/.agents/team/inbox/$team/$x/$n"; break
    fi
  done
  [ -n "$p" ] || { echo "no inbox item $n of team $team" >&2; return 2; }
  msg="$(awk '$0 == "---" { n++; if (n == 2) { getline; getline; print; exit } }' "$p")"
  ref="$(dfm "$p" ref)"
  [ "$(head -n 1 "$p")" = "---" ] && [ "$(dfm "$p" event)" = overlap-finding ] \
    && [ "$(dfm "$p" from)" = Supervisor ] \
    && [ "$(dfm "$p" ticket)" = "$tk" ] \
    && [ "$(dfm "$p" run)" = "$RUN" ] \
    && [[ "$ref" =~ ^\.agents/team/overlap/[^/]+\.json$ ]] && [ -f "$MAIN/$ref" ] \
    || { echo "$n is no overlap-finding item the Supervisor routed to team $team for run $RUN" >&2; return 2; }
  [[ "$msg" =~ ^entry\ (r[0-9]+): ]] || { echo "$n names no ledger entry (entry r<n>:)" >&2; return 2; }
  printf '%s\t%s\n' "$ref" "${BASH_REMATCH[1]}"
}

# d_run_accepted → 0 when the runner's accepted event of this team's run is in the Supervisor's
# inbox (new/ or done/): the run is ready (#584).
d_run_accepted() {
  local team x
  team="$(jq -r .team "$TD/team.json")"
  for x in "$MAIN"/.agents/team/inbox/Supervisor/new/*.md "$MAIN"/.agents/team/inbox/Supervisor/done/*.md; do
    [ -f "$x" ] || continue
    awk -v t="$team" -v r="$RUN" 'NR == 1 { if ($0 != "---") exit; next } $0 == "---" { d = 1; exit }
      $0 == "event: accepted" { e = 1 } $0 == ("from: " t) { f = 1 } $0 == ("run: " r) { u = 1 }
      END { exit !(d && e && f && u) }' "$x" && return 0
  done
  return 1
}

# d_class <decision file|-> <a-n|""> <touch reason> <gate> <notify> <source> <options a|b> <kind>
# → the mandate class of a decision, nothing when no mandate can cover it (#517). A batch: batch
# (#578 — only a no-human-needed grant lists it); an overlap decision (merge-with-follow-up):
# overlap (#584 — only a no-human-needed grant lists it, d_eligible needs its finding); a plan gate or
# an abandon decision: operator; an ask: mandate_ask_class (its lead-tier reason, operator, or
# no-tool for a refused permission); an
# unbound decision d_unbound_routable admits: its lead-tier reason; any other: operator. The same
# selection at open (file -) and at the delegated answer (the decision file).
d_class() {
  if d_is_batch "$1" "$6" "$8"; then echo batch; return 0; fi
  if tr '|' '\n' <<<"$7" | grep -qx '[[:space:]]*merge-with-follow-up[[:space:]]*'; then echo overlap; return 0; fi
  if [ -n "$4" ] || [ "$5" = abandon_decision ]; then echo operator; return 0; fi
  if [ -n "$2" ]; then
    mandate_ask_class "$MAIN" "${TD%/.agents/team}" "$ASK_D/$2.json" "$3"; return 0
  fi
  if d_unbound_routable "$1" "$6" "$3" "$7"; then mandate_unbound_class "$3"; else echo operator; fi
}

# d_eligible <class> <decision file|-> <a-n|""> <source> <recommendation> <mandate json>
# → 0 when a decision of that class may go to the Supervisor. Class operator: a lead launched with
# the `Delegated human-only` rule, no batch, an ask never handed back, a permission the main
# checkout's checker calls delegable now (a gate flag never routes a refused one), an unbound source
# never handed back. A lead-tier class: the lead's `Delegated to the Supervisor` rule (a stop also
# `Delegated beyond the ask`), an ask never handed back. Under the everything grant, for every
# class: a recommendation, and a stage question with several questions marks exactly one label of
# each question after the first (the reply must follow it). Class batch or no-tool (#578): a lead
# launched with the `No human needed` rule; a batch bound to no ask, a no-tool decision bound to a
# permission ask the main checkout's checker confirms as refused now.
d_eligible() {
  local cls="$1" f="$2" ask="$3" src="$4" kind="" oi ol oe x
  if [ -n "$ask" ]; then
    # An ask the Supervisor handed back is the Operator's for good.
    [ -z "$(ask_get "$ask" no_delegate)" ] || return 1
    kind="$(ask_get "$ask" kind)"
  fi
  if [ "$cls" = overlap ]; then
    # #584: the lead's rules, its finding still the routed item of this run, a reader entry with
    # findings naming this ticket, the run ready (the runner's accepted event), never handed back.
    d_lead_knows 'No human needed' && d_lead_knows 'Delegated overlap' && d_lead_knows 'Delegated to the Supervisor' || return 1
    [ -z "$ask" ] || return 1
    if [ "$f" = - ]; then oi="${D_OV_ITEM:-}"; ol="${D_OV_LEDGER:-}"; oe="${D_OV_ENTRY:-}"
    else oi="$(dfm "$f" overlap_item)"; ol="$(dfm "$f" overlap_ledger)"; oe="$(dfm "$f" overlap_entry)"; fi
    [ -n "$oi" ] && [ -n "$ol" ] && [ -n "$oe" ] || return 1
    x="$(d_overlap_item "$oi" 2>/dev/null)" && [ "$x" = "$ol"$'\t'"$oe" ] || return 1
    mandate_overlap_entry_ok "$MAIN" "$ol" "$oe" "$(jq -r '.ticket // ""' "$TD/team.json")" || return 1
    d_run_accepted || return 1
    ! d_source_handed_back "$src"
    return
  fi
  if [ "$cls" = batch ] || [ "$cls" = no-tool ]; then
    d_lead_knows 'No human needed' && d_lead_knows 'Delegated to the Supervisor' || return 1
    if [ "$cls" = batch ]; then
      [ -z "$ask" ] || return 1
    else
      [ "$kind" = permission ] \
        && [ "$(mandate_ask_class "$MAIN" "${TD%/.agents/team}" "$ASK_D/$ask.json" no-tool)" = no-tool ] || return 1
    fi
  elif [ "$cls" = operator ]; then
    d_lead_knows 'Delegated human-only' && d_lead_knows 'Delegated to the Supervisor' || return 1
    ! d_is_batch "$f" "$src" || return 1
    if [ "$kind" = permission ]; then
      [ "$(mandate_ask_class "$MAIN" "${TD%/.agents/team}" "$ASK_D/$ask.json" operator)" = operator ] || return 1
    fi
    [ -n "$ask" ] || ! d_source_handed_back "$src" || return 1
  elif [ -n "$ask" ]; then
    d_lead_knows 'Delegated to the Supervisor' || return 1
    # A stop (text) ask is answered by the lead with --text: a rule a lead learns with #437.
    [ "$kind" != text ] || d_lead_knows 'Delegated beyond the ask' || return 1
  fi
  mandate_everything "$6" || return 0
  [ -n "$5" ] || return 1
  if [ "$kind" = question ]; then
    jq -e "$ASK_LABEL_JQ$D_MARKED"'(.payload.tool_input.questions // [])[1:]
      | all(.[]; stage_marked | length == 1)' "$ASK_D/$ask.json" >/dev/null 2>&1 || return 1
  fi
  return 0
}

# d_route <a-n|""> <touch reason> <source> <options> <gate> <notify> <recommendation> [<kind>] →
# "<class>\t<mandate id>\t<free|>" when the Operator's mandate in force covers the decision's class
# (d_class) for its kind (the ask's, or unbound) and d_eligible admits it — `free` when that
# mandate is no-human-needed (#578: any reply its parser takes); rc 1 otherwise (no mandate, no
# class, an older lead) — the decision then goes to the Operator as before.
d_route() {
  local c m mj kind=unbound team free=""
  [ -n "${MAIN:-}" ] && command -v mandate_ask_class >/dev/null 2>&1 || return 1
  team="$(jq -r .team "$TD/team.json")"
  c="$(d_class - "$1" "$2" "$5" "$6" "$3" "$4" "${8:-}")"
  [ -n "$c" ] || return 1
  [ -z "$1" ] || kind="$(ask_get "$1" kind)"
  mj="$(mandate_covering "$MAIN" "$c" "$team" "$RUN" "" "$kind")" && m="$(jq -er .id <<<"$mj")" || return 1
  d_eligible "$c" - "$1" "$3" "$7" "$mj" || return 1
  ! mandate_no_human "$mj" || free=free
  printf '%s\t%s\t%s\n' "$c" "$m" "$free"
}

# d_options <decision file> → its ## Options as a|b.
d_options() { sed -n '/^## Options$/,/^## /s/^- //p' "$1" | paste -sd '|' -; }
# d_health <decision file> → 0 when its source is a stage-error or stage-stall attention line (#590).
d_health() {
  local s; s="$(dfm "$1" source)"
  case "$s" in attention:[1-9]*) ;; *) return 1 ;; esac
  sed -n "${s#attention:}p" "$TD/runs/$RUN/attention" 2>/dev/null | cut -d' ' -f2 | grep -qxE 'stage-error|stage-stall'
}

# d_reply_follows <decision file> <a-n|""> <text> <parsed reply json|""> → 0 when a delegated reply
# follows the decision's ## Recommendation (#517, the everything grant), labels compared without
# the stage's markers (unrec): a permission or plan by its outcome (a deny keeps its free words), a
# single question by its label, several questions by the first question's label and, for each
# other question, its one stage-marked label; a stop or an unbound decision by the whole reply
# value — a stop delivers the whole string, so any addition is an unrecommended instruction.
d_reply_follows() {
  local f="$1" ask="$2" id rec val
  id="$(dfm "$f" id)"; rec="$(sed -n '/^## Recommendation$/{n;p;q;}' "$f")"; val="${3#"$id "}"
  [ -n "$rec" ] || return 1
  [ -n "$ask" ] || { [ "$val" = "$rec" ]; return; }
  case "$(ask_get "$ask" kind)" in
    permission|plan) [ "$(jq -r '.outcome // ""' <<<"$4" 2>/dev/null)" = "$rec" ] ;;
    text) [ "$val" = "$rec" ] ;;
    question)
      jq -e --arg r "$rec" --argjson p "${4:-null}" "$ASK_LABEL_JQ$D_MARKED"'(.payload.tool_input.questions // []) as $qs
        | if ($qs | length) <= 1 then (($p.value // "") | unrec) == ($r | unrec)
          else (($p.map // {})[$qs[0].question] // "" | unrec) == ($r | unrec)
            and all(range(1; $qs | length); . as $i
              | ($qs[$i] | stage_marked) as $mk
              | ($mk | length) == 1 and ((($p.map // {})[$qs[$i].question] // "") | unrec) == ($mk[0] | unrec))
          end' "$ASK_D/$ask.json" >/dev/null 2>&1 ;;
    *) return 1 ;;
  esac
}

decision_open() {
  local src="" q="" opts="" rec="" notify=human_decision gate="" ask="" n f tmp v rel bind="" kind=""
  local reply="" reason="" new="" qgiven="" dq="" dialog="" dl="" dcls="" dman="" dfree="" batch="" bo="" bsha="" block="" dargs="" dsuf=""
  local finding=""
  while [ $# -gt 0 ]; do
    [ $# -ge 2 ] || usage
    case "$1" in
      --source) src="$2" ;; --question) q="$2" ;; --options) opts="$2" ;; --recommend) rec="$2" ;;
      --notify) notify="$2" ;; --gate) gate="$2" ;; --ask) ask="$2" ;;
      --reason) reason="$2" ;; --batch) batch="$2" ;; --finding) finding="$2" ;;
      *) usage ;;
    esac
    shift 2
  done
  team_lead_caller || d_bad 3 "only this run's TeamLead opens decisions"
  if [ -n "$batch" ]; then
    [ -z "$ask$gate" ] || d_bad 2 "--batch goes without --ask and --gate"
    [ -f "$batch" ] || d_bad 2 "no batch file $batch"
    kind=batch; opts="${opts:-allow|deny}"; [ "$opts" = "allow|deny" ] || d_bad 2 "a batch's options are allow|deny"
    [ -n "$q" ] || q="batch of $(jq -r '.entries | length' "$batch" 2>/dev/null || echo '?') network operations — allow each once?"
    src="${src:-batch}"
  fi
  case "$reason" in ""|human-only|no-rule|lead-unsure|channel-failed|guard) ;;
    *) d_bad 2 "--reason human-only|no-rule|lead-unsure|channel-failed|guard" ;; esac
  case "$notify" in human_decision|abandon_decision) ;; *) d_bad 2 "--notify human_decision|abandon_decision" ;; esac
  case "$gate" in ""|plan) ;; *) d_bad 2 "--gate plan" ;; esac
  # #584: an overlap decision names the Supervisor's routed finding item; it is validated now.
  if [ -n "$finding" ]; then
    [ -z "$ask$gate$batch" ] && [ "$notify" != abandon_decision ] \
      || d_bad 2 "--finding goes without --ask, --gate, --batch and --notify abandon_decision"
    [ "$opts" = "close|merge-with-follow-up" ] && [ "$src" = teamlead-notes.md ] \
      || d_bad 2 "--finding needs --source teamlead-notes.md and --options \"close|merge-with-follow-up\""
    v="$(d_overlap_item "$finding" 2>&1)" || d_bad 2 "$v"
    D_OV_ITEM="$finding"; D_OV_LEDGER="$(cut -f1 <<<"$v")"; D_OV_ENTRY="$(cut -f2 <<<"$v")"
  fi
  # The new path only for a lead the new runner launched: a reused older lead keeps its contract.
  ! jq -e '.ask_operator == true' "$TD/teamlead.json" >/dev/null 2>&1 || new=1
  qgiven="$q"
  if [ -n "$ask" ]; then
    ask_init "$TD" || d_bad 4 "no current run"
    ask_valid_id "$ask" && [ -f "$ASK_D/$ask.json" ] || d_bad 4 "no ask $ask in runs/$RUN/asks/"
    case "$(ask_state "$ask")" in waiting|timed-out) ;;
      *) d_bad 4 "ask $ask is $(ask_get "$ask" state), not open" ;; esac
    # An answer stored for this ask (a relay whose ring was lost) is applied, never asked again.
    for v in "$DD"/d-*.md; do
      if [ -f "$v" ] && [ "$(dfm "$v" bind_ask)" = "$ask" ] && [ "$(dfm "$v" status)" = answered ]; then
        d_bad 4 "$(dfm "$v" id) already answers ask $ask — relay it"
      fi
    done
    src="asks/$ask.json"; kind="$(ask_get "$ask" kind)"
    # #323 T3 / #387: an escalation reason never makes an operator-tier permission delegable.
    if [ "$kind" = permission ] && [ "$(ask_get "$ask" tier)" = operator ] \
        && { [ "$reason" = no-rule ] || [ "$reason" = lead-unsure ]; }; then
      d_bad 2 "an operator-tier ask stays human-only"
    fi
    [ -n "$q" ] || q="$(ask_get "$ask" role): $(ask_one_line "$ask")"
    bind="bind_ask: $ask
bind_session_id: $(ask_get "$ask" session_id)
bind_attempt: $(ask_get "$ask" attempt)
ask_kind: $kind"
    case "$kind" in
      permission|plan) reply="reply: \"d-<n> allow\" | \"d-<n> deny: <what instead>\"" ;;
      *) if [ "$(jq -r '.payload.tool_input.questions // [] | length' "$ASK_D/$ask.json")" -gt 1 ]; then
           reply="reply: \"d-<n> $(d_reply_shape "$ask")\""
         else reply="reply: \"d-<n> <answer>\""; fi ;;
    esac
  fi
  [ -n "$src" ] && one_line "$q" || d_bad 2 "decision open needs --source and a one-line --question"
  # One spelling per source (#437: a decision on a handed-back source is never delegated again); a
  # source it cannot place stays as given — the escalate verdict judges it, and it is never routed.
  if [ -z "$ask$batch" ]; then
    v="$(d_canon_source "$src")" && src="$v"
  fi
  [ -n "$reason" ] || reason="$(d_reason_default "$ask" "$gate" "$notify")"
  # The choices the dialog shows are the ones ## Options records and routing reads (#517).
  [ -n "$opts$ask" ] || opts="$(d_default_options "$gate" "$notify")"
  mkdir -p "$DD"
  n="$(ls "$DD" 2>/dev/null | sed -n 's/^d-\([0-9]*\)\.md$/\1/p' | sort -n | tail -n 1)"
  n=$(( ${n:-0} + 1 )); f="$DD/d-$n.md"; tmp="$DD/.d-$n.md.tmp"
  if [ -n "$batch" ]; then
    # The stored copy is the decision's own, validated before anything is published.
    d_lock
    bo="$(python3 -I "$LIB/team_batch.py" prepare --file "$batch" --project "${TD%/.agents/team}" \
      --out-dir "$DD" --id "d-$n" 2> "$DD/.d-$n.batch.err")" \
      || { v="$(cat "$DD/.d-$n.batch.err" 2>/dev/null)"; rm -f "$DD/.d-$n.batch.err"; ask_unlock; d_bad 3 "${v:-the batch was refused}"; }
    rm -f "$DD/.d-$n.batch.err"; ask_unlock
    bsha="$(sed -n 's/^sha256: //p' <<<"$bo")"; block="$(sed '/^sha256: /d' <<<"$bo")"
    [ -n "$bsha" ] || d_bad 1 "the batch copy has no sha256"
    [ "$src" != batch ] || src="decisions/d-$n.batch.json"
  fi
  if [ -n "$new" ]; then
    [ -n "$rec" ] || d_bad 2 "decision open needs --recommend <one of the Operator's options>"
    dq="$q"
    [ "$kind" != batch ] || dq="$q"$'\n'"$block"
    if [ "$kind" = text ] && [ -z "$qgiven" ]; then
      dq="$(ask_get "$ask" role): $(jq -r '.payload.text // ""' "$ASK_D/$ask.json")"
    fi
    # A stage question is recommended by its clean label; ## Recommendation stores that one.
    [ "$kind" != question ] || rec="$(jq -rn --arg r "$rec" "$ASK_LABEL_JQ"'$r | unrec')"
    dialog="$(d_dialog "d-$n" "$ask" "$kind" "$dq" "$opts" "$rec" "$gate" "$notify" "$qgiven")" || exit $?
  fi
  # A class the Operator's mandate covers goes to the Supervisor first; a gate or an abandon
  # decision only as class operator, under the everything grant (d_class).
  if dl="$(d_route "$ask" "$reason" "$src" "$opts" "$gate" "$notify" "$rec" "$kind")"; then
    IFS=$'\t' read -r dcls dman dfree <<<"$dl"
  fi
  { echo "---"; echo "id: d-$n"; echo "status: pending"
    echo "stage: $(jq -r '.role // "-"' "$TD/session.json" 2>/dev/null || echo -)"
    echo "attempt: $(jq -r '.attempt // "-"' "$TD/session.json" 2>/dev/null || echo -)"
    echo "source: $src"; echo "created_at: $(team_utc)"; echo "notify: $notify"
    echo "touch_reason: $reason"
    [ -z "$dcls" ] || { echo "delegate: supervisor"; echo "delegate_class: $dcls"; echo "delegate_mandate: $dman"; }
    [ -z "$gate" ] || echo "gate: $gate"
    [ -z "$bind" ] || printf '%s\n' "$bind"
    [ -z "$batch" ] || { echo "kind: batch"; echo "batch_sha256: $bsha"; }
    [ -z "$finding" ] || { echo "overlap_item: $D_OV_ITEM"; echo "overlap_ledger: $D_OV_LEDGER"; echo "overlap_entry: $D_OV_ENTRY"; }
    echo "---"; echo "## Question"; echo "$q"
    [ -z "$batch" ] || { echo; echo "$block"; }
    [ -z "$opts" ] || { echo; echo "## Options"; tr '|' '\n' <<<"$opts" | sed 's/^/- /'; }
    [ -z "$rec" ] || { echo; echo "## Recommendation"; echo "$rec"; }
    [ -z "$dialog" ] || { echo; echo "## Dialog"; echo "$dialog"; }
  } > "$tmp"
  if [ -n "$ask" ] && [ "$kind" = permission ]; then
    # #322: one locked section with the lead's own egress deny (team-answer.sh) — the ask still
    # open and unanswered, then the decision published.
    d_lock
    case "$(d_ask_state "$ask")" in waiting|timed-out) ;;
      *) ask_unlock; rm -f "$tmp"; d_bad 4 "ask $ask is $(ask_get "$ask" state), not open" ;; esac
    [ ! -e "$ASK_D/$ask.answer.json" ] || { ask_unlock; rm -f "$tmp"; d_bad 4 "ask $ask is already answered"; }
    [ ! -e "$f" ] || { ask_unlock; rm -f "$tmp"; d_bad 1 "$f already exists"; }
    mv "$tmp" "$f"; ask_unlock
  else
    [ ! -e "$f" ] || { rm -f "$tmp"; d_bad 1 "$f already exists"; }
    mv "$tmp" "$f"
  fi
  # From now on only the Operator's relay answers an escalated question or stop.
  if [ -n "$ask" ]; then
    case "$kind" in question|text)
      ask_lock && ask_set "$ask" '.requires_decision = $d' --arg d "d-$n"; ask_unlock ;;
    esac
  fi
  rel="${src#.agents/team/runs/"$RUN"/}"
  v="$( (cd "${TD%/.agents/team}" && bash "$LIB/team-verdict.sh" decision escalate --for "$rel" \
    --ref "$f" --notify "$notify" --message "d-$n: ${q:0:120}") )" \
    || d_bad 1 "decision d-$n written, but its escalate verdict was refused — see above"
  # The one-line question only, cut as in the verdict message — never a prompt or a file's content.
  notes_add "## Operator cases" "- d-$n ${q:0:120} — tuning: pending"
  # The Supervisor's inbox instead of the Operator: a message that cannot be filed hands the
  # decision straight back, so it is never left waiting on nobody.
  if [ -n "$dcls" ]; then
    # An unbound decision's call names no ask, attempt or session; its request is the decision's own.
    if [ -n "$ask" ]; then
      dargs="$(team_delegate_args "$(jq -r .team "$TD/team.json")" "d-$n" "$RUN" "$ask" "$(ask_get "$ask" attempt)" "$(ask_get "$ask" session_id)" "$(d_request_digest "$ASK_D/$ask.json")" "d-$n <reply>" "$dman" "$dcls")"
    else
      dargs="$(team_delegate_args "$(jq -r .team "$TD/team.json")" "d-$n" "$RUN" "" "" "" "$(d_issued_digest "$f")" "d-$n <reply>" "$dman" "$dcls")"
    fi
    # The rule the reply follows: free under no-human-needed (#578), the recommendation under everything.
    if [ "$dcls" = overlap ]; then
      dsuf=" — decide it — reply close or merge-with-follow-up; act only after: bash .claude/lib/team-delegate.sh overlap $(jq -r .team "$TD/team.json") $RUN d-$n"
    elif [ -n "$dfree" ]; then
      dsuf=" — decide it — any reply its parser takes; no handback (team-delegate.sh not-done for a missing tool)"
      [ "$dcls" != batch ] || dsuf="$dsuf — review its entries first: bash .claude/lib/team-delegate.sh batch $(jq -r .team "$TD/team.json") d-$n"
    elif [ "$dcls" = operator ]; then
      dsuf=" — answer with the recommendation ($rec) or hand it back"
    fi
    if ! bash "$MAIN/.claude/lib/team-inbox.sh" --main "$MAIN" write Supervisor delegated \
        --from "$(jq -r .team "$TD/team.json")" --ticket "$(jq -r '.ticket // ""' "$TD/team.json")" \
        --run "$RUN" --ref "$f" --message "d-$n [$dcls, mandate $dman]: ${q:0:120} — answer, from the main checkout, as one standalone command: bash .claude/lib/team-lead.sh $dargs<line>\"$dsuf" >/dev/null 2>&1; then
      dfm_set "$f" delegate lapsed; dcls=""
    fi
  fi
  # Every decision that waits for the Operator is also filed for the Supervisor, which shows it to
  # them as a decision card and relays their typed answer (roles/supervisor.md → Decision cards).
  # Never the answer path: a message that cannot be filed changes nothing.
  [ -n "$dcls" ] || bash "$MAIN/.claude/lib/team-inbox.sh" --main "$MAIN" write Supervisor decision \
    --from "$(jq -r .team "$TD/team.json")" --ticket "$(jq -r '.ticket // ""' "$TD/team.json")" \
    --run "$RUN" --ref "$f" --message "d-$n: ${q:0:120}" >/dev/null 2>&1 || true
  echo "[d-$n] $q"
  # Where the Operator answers: only `route: dialog` raises the dialog (#619).
  [ -n "$dcls" ] || d_route_line "$f" "d-$n"
  [ -z "$reply" ] || echo "${reply//d-<n>/d-$n}"
  echo "file: $f"; echo "verdict: $v"
  if [ -n "$dcls" ]; then
    echo "delegated: d-$n — to the Supervisor under the Operator's mandate $dman (class $dcls); raise no dialog, wait for \"relayed: d-$n\""
  else
    [ -z "$dialog" ] || echo "ask-operator: $dialog"
  fi
}

# The Operator's message in the lead's own transcript: a row typed by a person after created_at,
# no doorbell or runner line, whose whole text equals the answer (team_evidence_match exact, #620)
# → "<lead session> <uuid>". The session must be one the runner recorded for this run in the main
# checkout's anchor (team_lead_trusted, looked up from the checkout this script runs from; a legacy
# session → rc 3), its launch snapshot clean and the registrations unchanged since (rc 4, the cause
# on stdout): a mod could rewrite a typed prompt and keep its human origin. Its config dir
# is the snapshot's (empty: $HOME/.claude, never the caller's). A message already used as another
# decision's evidence counts again only when it names this decision's id.
d_evidence() {
  local sid t x cfg uuid trust clone
  # A base without the readers has no window evidence: the answer then needs the terminal.
  . "$LIB/team-evidence.sh" 2>/dev/null && command -v team_evidence_provenance >/dev/null 2>&1 || return 1
  sid="$(jq -r '.session_id // empty' "$TD/teamlead.json" 2>/dev/null)"
  trust="$(cd "$LIB/../.." && pwd -P)"; clone="${TD%/.agents/team}"
  x="$(team_lead_trusted "$trust" "$clone" "$RUN" "$sid")" && [ -n "$x" ] && [ "$(cut -f3 <<<"$x")" != legacy ] || return 3
  sid="$(cut -f1 <<<"$x")"
  cfg="$(team_evidence_provenance "$trust" "$clone" "$RUN" "$sid")" || { printf '%s\n' "$cfg"; return 4; }
  [ -n "$cfg" ] || cfg="$HOME/.claude"
  t="$(team_role_transcript "$clone" "$sid" "$cfg")"
  [ -f "$t" ] || return 1
  uuid="$(team_evidence_match "$t" "$2" "$(dfm "$1" created_at)" "$(basename "$1" .md)" "$(d_window_used "$1" | tr '\n' ' ')" exact)"
  [ -z "$uuid" ] || echo "$sid $uuid"
}

# d_window_used <file> → the uuids other decisions took as their TeamLead-window evidence, one a line.
d_window_used() {
  local f
  for f in "$DD"/d-*.md; do
    [ -f "$f" ] && [ "$f" != "$1" ] || continue
    dfm "$f" answered_via | sed -n 's/^teamlead-window //p'
  done
}

# d_from_ask <file> <d-n> → "<session>\t<uuid>\t{reply, map}": the Operator's answer to the
# decision's own dialog in the current lead session's transcript. Only a session the anchor records
# (never the legacy teamlead.json fallback), whose launch snapshot is clean and still matches the
# registrations: any other AskUserQuestion hook could answer with no menu shown. The writer searches
# only the current session; an answer left in an earlier session is asked again after a relaunch.
d_from_ask() {
  local f="$1" id="$2" dlg sid trust clone x cfg t uuid r
  dlg="$(sed -n '/^## Dialog$/{n;p;q;}' "$f")"
  [ -n "$dlg" ] || d_bad 7 "$id was opened without a dialog — $(d_route_text "$f" "$id")"
  . "$LIB/team-evidence.sh" 2>/dev/null && command -v team_evidence_provenance >/dev/null 2>&1 \
    || d_bad 7 "no dialog evidence — this checkout lacks the dialog reader; $(d_route_text "$f" "$id")"
  sid="$(jq -r '.session_id // empty' "$TD/teamlead.json" 2>/dev/null)"
  trust="$(cd "$LIB/../.." && pwd -P)"; clone="${TD%/.agents/team}"
  x="$(team_lead_trusted "$trust" "$clone" "$RUN" "$sid")" && [ -n "$x" ] && [ "$(cut -f3 <<<"$x")" != legacy ] \
    || d_bad 7 "no dialog evidence — the TeamLead session is not one the anchor records; $(d_route_text "$f" "$id")"
  sid="$(cut -f1 <<<"$x")"
  cfg="$(team_evidence_provenance "$trust" "$clone" "$RUN" "$sid")" \
    || d_bad 7 "no dialog evidence — $(team_evidence_cause_safe "$cfg"). Ask for no typed reply: $(d_route_text "$f" "$id") (fix, by the Supervisor: $(team_evidence_fix "$cfg"))"
  t="$(team_role_transcript "$clone" "$sid" "$cfg")"
  uuid="$(team_evidence_dialog_find "$t" "$id" "$(dfm "$f" created_at)" "$dlg")"
  [ -n "$uuid" ] && r="$(team_evidence_dialog_read "$t" "$uuid" "$id" "$(dfm "$f" created_at)" "$dlg")" && [ -n "$r" ] \
    || d_bad 7 "no AskUserQuestion answer for $id after $(dfm "$f" created_at) matching its dialog"
  printf '%s\t%s\t%s\n' "$sid" "$uuid" "$r"
}

decision_answer() {
  local id="${1:-}" text="" outcome="" tuning="" why="" f how ev c fromask="" uuid="" r esid=""
  local delegated="" drun="" dask="" datt="" dsess="" dreq="" dmand="" dclass=""
  [ -n "$id" ] || usage; shift
  while [ $# -gt 0 ]; do
    [ "$1" != --from-ask ] || { fromask=1; shift; continue; }
    [ "$1" != --delegated ] || { delegated=1; shift; continue; }
    [ $# -ge 2 ] || usage
    case "$1" in --text) text="$2" ;; --outcome) outcome="$2" ;; --tuning) tuning="$2" ;;
      --why) why="$2" ;; --run) drun="$2" ;; --ask) dask="$2" ;; --attempt) datt="$2" ;;
      --session) dsess="$2" ;; --request) dreq="$2" ;; --mandate) dmand="$2" ;; --class) dclass="$2" ;;
      *) usage ;; esac
    shift 2
  done
  if [ -n "$delegated" ]; then
    # The Supervisor's own answer under the Operator's mandate: its own path, none of the
    # Operator's evidence forms.
    [ -z "$fromask$outcome$tuning" ] || d_bad 2 "decision answer --delegated takes only its bindings, --text and --why"
    decision_delegated "$id" "$text" "$why" "$drun" "$dask" "$datt" "$dsess" "$dreq" "$dmand" "$dclass"; return
  fi
  [ -z "$drun$dask$datt$dsess$dreq$dmand$dclass" ] || d_bad 2 "--run, --ask, --attempt, --session, --request, --mandate and --class go with --delegated"
  if [ -n "$fromask" ]; then
    [ -z "$text" ] || d_bad 2 "decision answer takes --text or --from-ask, not both"
  else
    one_line "$text" || d_bad 2 "decision answer needs a one-line --text (or --from-ask)"
  fi
  case "$outcome" in ""|continue|close|more-revise|approve|relaunch|allow|deny) ;;
    *) d_bad 2 "--outcome continue|close|more-revise|approve|relaunch|allow|deny" ;; esac
  case "$tuning" in ""|rule|TeamLead|none) ;; *) d_bad 2 "--tuning rule|TeamLead|none" ;; esac
  # The tuning question (could a rule or the TeamLead have covered this?) is the lead's to answer.
  if team_lead_caller; then
    [ -n "$tuning" ] && one_line "$why" || d_bad 2 "the TeamLead records an answer with --tuning rule|TeamLead|none --why \"<line>\""
  fi
  [ -z "$tuning" ] || one_line "$why" || d_bad 2 "--tuning needs a one-line --why"
  f="$(d_file "$id")"
  if [ -n "$fromask" ]; then
    r="$(d_from_ask "$f" "$id")" || exit $?
    esid="$(cut -f1 <<<"$r")"; uuid="$(cut -f2 <<<"$r")"; r="$(cut -f3- <<<"$r")"
    text="$(jq -r .reply <<<"$r")"
  fi
  # Trimmed once, so a padded verbatim reply reads the same here and in the hook.
  text="$(jq -rn --arg m "$text" '$m | sub("^\\s+"; "") | sub("\\s+$"; "")')"
  # A multi-line dialog answer would not survive the one-line frontmatter: nothing is written.
  if [ -n "$fromask" ]; then
    one_line "$text" || d_bad 7 "the dialog answer of $id spans several lines — the decision stays pending; read the route (decision channel) and raise the dialog again on dialog, or follow the route"
  else
    one_line "$text" || d_bad 2 "decision answer needs a one-line --text"
  fi
  local ask kind p po aval="" amap="" nq ans labels unbound="" re w wuuid=""
  ask="$(dfm "$f" bind_ask)"
  if [ -n "$ask" ]; then
    # The Operator's reply names the decision, so two pending decisions never share one reply.
    case "$text" in "$id "*) ;; *) d_bad 7 "reply must start with \"$id \"" ;; esac
    kind="$(dfm "$f" ask_kind)"
    ask_init "$TD" || d_bad 4 "no current run"
    nq="$(jq -r '.payload.tool_input.questions // [] | length' "$ASK_D/$ask.json" 2>/dev/null)"
    if [ -n "$fromask" ] && [ "${nq:-0}" -gt 1 ]; then
      # Several questions: the dialog's structured answers as they are, never a text round-trip,
      # so a ";" or ":" inside an answer survives.
      # The dialog's map is keyed by the dialog's question texts and labels; the stage reads its
      # own, so each entry is re-keyed by position and its label read back (stagelabel).
      amap="$(ask_dialog_map "$ask" "$id" "$(sed -n '/^## Dialog$/{n;p;q;}' "$f")" \
        "$(jq -c 'select(type == "object") | .map // empty' <<<"$r")")" || amap=""
      jq -e --slurpfile a "$ASK_D/$ask.json" '(keys | sort) == ($a[0].payload.tool_input.questions | map(.question) | sort)
        and all(.[]; type == "string" and length > 0)' <<<"${amap:-null}" >/dev/null 2>&1 \
        || d_bad 7 "the dialog answer of $id does not answer every question of $ask"
      [ -z "$outcome" ] || d_bad 7 "--outcome does not apply to a $kind ask"
      p='{"outcome":"","value":"","map":null}'
    # ask_parse_reply is the hook's parser too: a reply it refuses is never recorded as answered.
    elif ! p="$(ask_parse_reply "$ask" "$id" "$text")"; then
      case "$kind" in
        permission|plan) d_bad 7 "reply must read $id allow|deny" ;;
        *) d_bad 7 "reply must read $id $(if [ "${nq:-0}" -gt 1 ]; then d_reply_shape "$ask"; else echo '<answer>'; fi)" ;;
      esac
    fi
    po="$(jq -r .outcome <<<"$p")"
    if [ -n "$po" ]; then
      [ -n "$outcome" ] || outcome="$po"
      [ "$outcome" = "$po" ] || d_bad 7 "the reply reads $po, not --outcome $outcome"
    else
      [ -z "$outcome" ] || d_bad 7 "--outcome does not apply to a $kind ask"
    fi
    aval="$(jq -r .value <<<"$p")"; [ -n "$amap" ] || amap="$(jq -c '.map // empty' <<<"$p")"
  elif [ "$(dfm "$f" kind)" = batch ]; then
    # #322: one reply parser for a batch, typed or from the dialog: `d-<n> allow|deny[: …]`.
    po="$(d_batch_reply "$id" "$text")" || d_bad 7 "reply must read $id allow|deny"
    [ -z "$outcome" ] || [ "$outcome" = "$po" ] || d_bad 7 "the reply reads $po, not --outcome $outcome"
    outcome="$po"; aval="${text#"$id deny"}"; aval="${aval#:}"; aval="${aval#"${aval%%[![:space:]]*}"}"
    [ "$po" = deny ] || aval=""
  elif [ -z "$fromask" ] && d_health "$f"; then
    # #590: a typed answer to a health decision is `<d-n> <verb>`, the verb one of its offered
    # control options; the evidence match is exact (d_evidence below), never a quoted phrase.
    ans="${text#"$id "}"; [ "$ans" != "$text" ] || d_bad 7 "reply must read $id $(d_options "$f")"
    grep -qxF -- "$ans" < <(d_options "$f" | tr '|' '\n') && grep -qxE "($D_CONTROL_RE)" <<<"$ans" \
      || d_bad 7 "reply must read $id $(d_options "$f") — the decision stays pending"
    [ -z "$outcome" ] || [ "$outcome" = "$ans" ] || d_bad 7 "--outcome $outcome does not fit the Operator's answer: $ans"
    outcome="$ans"; aval="$ans"
  elif [ -n "$fromask" ]; then
    ans="${text#"$id "}"
    labels="$(sed -n '/^## Dialog$/{n;p;q;}' "$f" | jq -r '.questions[0].options[].label' 2>/dev/null)"
    if [ "$(dfm "$f" gate)" = plan ] || [ "$(dfm "$f" notify)" = abandon_decision ] || d_health "$f"; then
      # A control decision acts on its label alone: a free text could read as any outcome.
      grep -qxF -- "$ans" <<<"$labels" \
        || d_bad 7 "a free-text answer to a control decision is not recorded — the decision stays pending; ask again with the options"
    fi
    aval="$ans"
    # An outcome comes only from an offered label in the outcome enum: never from free text.
    local onmenu=""; ! grep -qxF -- "$ans" <<<"$labels" || onmenu=1
    ! [[ "$ans" =~ ^($D_CONTROL_RE)$ ]] || [ -z "$onmenu" ] || outcome="${outcome:-$ans}"
    [ -z "$outcome" ] || { [ -n "$onmenu" ] && [ "$outcome" = "$ans" ]; } \
      || d_bad 7 "--outcome $outcome does not fit the Operator's answer: $ans"
  else
    # #620: an unbound typed answer takes its outcome only from the Operator's first word after the
    # id (the relay's grammar); the window evidence below holds an --outcome to that word.
    unbound=1; po=""; ans=""; re="^${id}([[:space:]]|\$)"
    if [[ "$text" =~ $re ]]; then
      ans="${text#"$id"}"; ans="${ans#"${ans%%[![:space:]]*}"}"
      w="${ans%%[[:space:]]*}"; w="${w%:}"
      ! [[ "$w" =~ ^($D_CONTROL_RE)$ ]] || po="$w"
    fi
  fi
  if [ "$(dfm "$f" status)" = withdrawn ]; then
    notes_add "## Late answers" "- $id (withdrawn $(dfm "$f" withdrawn_at)): ${text:0:120}"
  fi
  [ "$(dfm "$f" status)" = pending ] || d_bad 4 "$id is $(dfm "$f" status), not pending — nothing applied"
  if [ -n "$fromask" ]; then
    how="teamlead-ask $uuid"
  elif [ -t 0 ] && [ -r /dev/tty ]; then
    # A run that has been under the Operator's mandate at any point can hold delegated answers:
    # for the rest of it a terminal answer, which leaves no evidence a hook can read back, is not
    # taken as the Operator's.
    # The same when that cannot be ruled out (no Supervisor session on record, a rotated one, an
    # unreadable history, no mandate library).
    command -v mandate_run_ever >/dev/null 2>&1 \
        && ! mandate_run_ever "$MAIN" "$(jq -r .team "$TD/team.json")" "$RUN" \
      || d_bad 7 "run $RUN is, was or may have been under the Operator's mandate — an Operator answer needs evidence here: answer in the TeamLead's dialog or window, or relay it through the Supervisor (a terminal answer is refused)"
    printf 'Operator answer to %s: %s\nconfirm by typing %s: ' "$id" "$text" "$id" > /dev/tty
    IFS= read -r c < /dev/tty || c=""
    [ "$c" = "$id" ] || d_bad 7 "not confirmed — nothing applied"
    how="terminal"
  else
    local erc=0 nomsg
    nomsg="no Operator message in the TeamLead window after $(dfm "$f" created_at) contains this answer"
    ev="$(d_evidence "$f" "$text")" || erc=$?
    [ "$erc" != 3 ] || d_bad 7 "the TeamLead session is not one the runner recorded — $(d_route_text "$f" "$id")"
    [ "$erc" != 4 ] || d_bad 7 "$nomsg — ${ev:-launch provenance unverified} — $(d_route_text "$f" "$id" ", or relay the Operator's own words")"
    [ -n "$ev" ] || d_bad 7 "$nomsg — $(d_route_text "$f" "$id" ", or relay the Operator's own words")"
    set -- $ev; esid="$1"; wuuid="$2"; how="teamlead-window $2"
    if [ -n "$unbound" ]; then
      [ -z "$outcome" ] || [ "$outcome" = "$po" ] || d_bad 7 "--outcome $outcome does not fit the Operator's answer: ${ans:-$text}"
      outcome="${outcome:-$po}"
    fi
  fi
  # The confirmation and the evidence ran outside the lock; the state is re-checked under it.
  d_lock
  [ "$(dfm "$f" status)" = pending ] || { ask_unlock; d_bad 4 "$id is $(dfm "$f" status), not pending — nothing applied"; }
  if [ -n "$ask" ]; then
    case "$(d_ask_state "$ask")" in waiting|timed-out) ;;
      *) ask_unlock; d_bad 4 "ask $ask is $(ask_get "$ask" state), not open — nothing applied" ;; esac
  fi
  # One message answers one decision: a concurrent answer may have taken it since the scan.
  local named="(^|[^A-Za-z0-9-])${id}([^0-9]|\$)"
  if [ -n "$wuuid" ] && [[ ! "$text" =~ $named ]] && grep -qxF -- "$wuuid" <<<"$(d_window_used "$f")"; then
    ask_unlock; d_bad 7 "$nomsg"
  fi
  d_record "$f" "$id" "$how" "$outcome" "$aval" "$amap" "$text" "${esid:-}" \
    || { ask_unlock; d_bad 1 "$id could not be written"; }
  ask_unlock
  d_record_post "$f" "$id" "$ask" "${kind:-}" "$outcome" "$aval" "${rest:-}" "$text"
  [ -z "$tuning" ] || notes_tune "$id" "$tuning" "$why"
  echo "answered: $id${outcome:+ ($outcome)} via ${how%% *}"
}

d_relay_ring() {
  team_session_doorbell "$TD" lead "relayed: $1 — the Operator answered through the Supervisor; apply it"
}

decision_relay() {
  local id="${1:-}" text f team re reply rest="" ask kind lf rd u pl sid cwd cfg tx floor sel uuid row
  local p outcome="" aval="" amap="" w tmp x
  [ -n "$id" ] || usage; shift
  [ $# -eq 2 ] && [ "$1" = --text ] || usage; text="$2"
  [ "${TEAM_SESSION_ROLE:-}" = Supervisor ] && [ ! -f "$(team_root)/.agents/team/team.json" ] \
    || d_bad 3 "decision relay is the Supervisor's, from the main checkout"
  one_line "$text" || d_bad 2 "decision relay needs a one-line --text"
  text="$(jq -rn --arg m "$text" '$m | sub("^\\s+"; "") | sub("\\s+$"; "")')"
  one_line "$text" || d_bad 2 "decision relay needs a one-line --text"
  f="$(d_file "$id")"
  team="$(jq -r .team "$TD/team.json")"
  re="^${team}[[:space:]]+${id}([[:space:]]|\$)"
  [[ "$text" =~ $re ]] || d_bad 7 "reply must start with \"$team $id \""
  reply="${text#"$team"}"; reply="${reply#"${reply%%[![:space:]]*}"}"
  rest="${reply#"$id"}"; rest="${rest#"${rest%%[![:space:]]*}"}"
  [ -n "$rest" ] || d_bad 7 "reply must say something after \"$team $id\""
  # Every ask read and the lock use the run this team is on, never another session's.
  ask_init "$TD" && [ "$ASK_RUN" = "$RUN" ] || d_bad 4 "team $team's session is not on run $RUN"
  ask="$(dfm "$f" bind_ask)"; kind="$(dfm "$f" ask_kind)"
  lf="$MAIN/.agents/team/relays/$team-$RUN-$id.json"
  # A committed relay retried (a lost ring, an interrupted bookkeeping step): no transcript read.
  u="$(dfm "$f" answered_via)"
  if [ "$(dfm "$f" status)" = answered ] && [ "${u%% *}" = supervisor-window ] \
      && team_relay_pins "$lf" "$team" "$RUN" "$id" "$ask" "${u#supervisor-window }"; then
    pl="$(jq -r .reply "$lf")"
    [ "$text" = "$pl" ] || d_bad 4 "$id is already answered with \"$pl\" — a new answer needs a new decision"
    if ! grep -q " decision $id\$" "$TD/runs/$RUN/operator-touches" 2>/dev/null; then
      echo "$(team_utc) decision $id" >> "$TD/runs/$RUN/operator-touches"
      d_touch_log "$f" "$id" "$ask" "$kind" "$(dfm "$f" answer_outcome)" "$(dfm "$f" answer_value)" "$rest" \
        "$text" "$(dfm "$f" relayed_session)"
    fi
    d_resolve "$f"; d_relay_ring "$id"
    x="$(dfm "$f" answer_outcome)"; echo "answered: $id${x:+ ($x)} via supervisor-window"; return 0
  fi
  # The lead applies the stored answer by its prompt; a lead launched before the relay has no rule.
  rd="$TD/runs/$RUN"
  pl="$(ls "$rd" 2>/dev/null | sed -n 's/^lead-\([0-9]*\)\.prompt\.md$/\1/p' | sort -n | tail -n 1 || true)"
  [ -n "$pl" ] && grep -q 'Relayed by the Supervisor' "$rd/lead-$pl.prompt.md" 2>/dev/null \
    || d_bad 4 "team $team's TeamLead was launched before the Supervisor relay existed — the Operator answers in its window ($team-lead, \"$id …\"), or end it and then relaunch it (a relaunch of a running lead strips its authority): bash .claude/lib/team-lead.sh end $team, then bash .claude/lib/team-lead.sh relaunch $team"
  # The Supervisor's own transcript: the registry's session, the declared Claude profile (never the
  # caller's environment).
  sid="$(jq -r '.session_id // empty' "$MAIN/.agents/team/registry/Supervisor.json" 2>/dev/null || true)"
  cwd="$(jq -r '.cwd // empty' "$MAIN/.agents/team/registry/Supervisor.json" 2>/dev/null || true)"; cwd="${cwd:-$MAIN}"
  cfg="$(team_supervisor_home "$MAIN")" || cfg=""
  tx="$(team_role_transcript "$cwd" "$sid" "$cfg")"
  [ -n "$sid" ] && [ -n "$cfg" ] && [ -f "$tx" ] \
    || d_bad 7 "no Supervisor session recorded — no trusted channel: the decision stays pending until the Supervisor session is back (or the Operator answers in the TeamLead's dialog)"
  x="$(team_anchor_team "$MAIN" "${TD%/.agents/team}")" && [ "$x" = "$team"$'\t'"$RUN" ] \
    || d_bad 4 "team $team is not on run $RUN"
  floor="$(team_run_floor "$RUN" "$(dfm "$f" created_at)")"
  . "$LIB/team-evidence.sh" || d_bad 7 "no evidence matcher (team-evidence.sh)"
  # The reply's meaning: the ask's parser for a bound decision, else a control word or plain text.
  if [ -n "$ask" ]; then
    if ! p="$(ask_parse_reply "$ask" "$id" "$reply")"; then
      case "$kind" in
        permission|plan) d_bad 7 "reply must read $team $id allow|deny" ;;
        *) d_bad 7 "reply must read $team $id $(if [ "$(jq -r '.payload.tool_input.questions // [] | length' "$ASK_D/$ask.json" 2>/dev/null)" -gt 1 ]; then d_reply_shape "$ask"; else echo '<answer>'; fi)" ;;
      esac
    fi
    outcome="$(jq -r .outcome <<<"$p")"; aval="$(jq -r .value <<<"$p")"; amap="$(jq -c '.map // empty' <<<"$p")"
  elif [ "$(dfm "$f" kind)" = batch ]; then
    outcome="$(d_batch_reply "$id" "$reply")" || d_bad 7 "reply must read $team $id allow|deny"
  else
    w="${rest%%[[:space:]]*}"; w="${w%:}"
    ! [[ "$w" =~ ^($D_CONTROL_RE)$ ]] || outcome="$w"
    # #590: a health decision takes only one of its offered verbs; anything else stays pending.
    ! d_health "$f" || grep -qxF -- "$outcome" < <(d_options "$f" | tr '|' '\n') \
      || d_bad 7 "reply must read $team $id $(d_options "$f") — the decision stays pending"
  fi
  d_lock
  if [ "$(dfm "$f" status)" = withdrawn ]; then
    notes_add "## Late answers" "- $id (withdrawn $(dfm "$f" withdrawn_at)): ${text:0:120}"
  fi
  [ "$(dfm "$f" status)" = pending ] || { ask_unlock; d_bad 4 "$id is $(dfm "$f" status), not pending — nothing applied"; }
  if [ -n "$ask" ]; then
    case "$(d_ask_state "$ask")" in waiting|timed-out) ;;
      *) ask_unlock; d_bad 4 "ask $ask is $(ask_get "$ask" state), not open — nothing applied" ;; esac
  fi
  # Selected under the lock: a correction typed while the relay waited wins.
  sel="$(team_evidence_latest "$tx" "$team" "$id" "$floor" || true)"
  uuid="$(cut -f1 <<<"$sel")"
  [ -n "$sel" ] && [ "$(cut -f2- <<<"$sel")" = "$text" ] \
    || { ask_unlock; d_bad 7 "the newest Supervisor-window reply to $team $id is not this text"; }
  # #633: a hook in that window could have rewritten it. After the check nothing slow: what it judged
  # must still be what is there.
  row="$(team_evidence_sup_msg "$tx" "$uuid" "$floor")"
  [ -n "$row" ] && [ "${row#*$'\t'}" = "$text" ] \
    || { ask_unlock; d_bad 7 "the newest Supervisor-window reply to $team $id is not this text"; }
  x="$(team_evidence_sup_provenance "$MAIN" "$sid" "$cfg" "${row%%$'\t'*}")" \
    || { ask_unlock; d_bad 7 "$(team_evidence_sup_fix "$x"); the decision stays pending — the Operator types the reply again"; }
  [ "$(jq -r '.session_id // empty' "$MAIN/.agents/team/registry/Supervisor.json" 2>/dev/null || true)" = "$sid" ] \
    && [ "$(team_evidence_latest "$tx" "$team" "$id" "$floor" || true)" = "$sel" ] \
    && [ "$(team_evidence_sup_msg "$tx" "$uuid" "$floor")" = "$row" ] \
    || { ask_unlock; d_bad 7 "the Supervisor window changed during the check — the decision stays pending, relay the newest reply"; }
  for x in "$MAIN"/.agents/team/relays/*.json; do
    [ -f "$x" ] && [ "$x" != "$lf" ] || continue
    ! jq -e --arg u "$uuid" '.uuid == $u' "$x" >/dev/null 2>&1 \
      || { ask_unlock; d_bad 7 "that Supervisor message already answered another decision ($(basename "$x" .json))"; }
  done
  if [ -e "$lf" ]; then
    # An interrupted attempt is completed only with its own pinned values.
    team_relay_pins "$lf" "$team" "$RUN" "$id" "$ask" "$uuid" && [ "$(jq -r .reply "$lf")" = "$text" ] \
      || { ask_unlock; d_bad 4 "relay ledger already holds $id ($(jq -r '.ask // ""' "$lf"), $(jq -r '.uuid // ""' "$lf")) — a different answer needs a new decision"; }
  else
    mkdir -p "$(dirname "$lf")"; tmp="$lf.tmp.$$"
    jq -n --arg t "$team" --arg r "$RUN" --arg d "$id" --arg a "$ask" --arg s "$sid" --arg c "$cwd" \
      --arg cf "$cfg" --arg u "$uuid" --arg p "$text" --arg fl "$floor" --arg at "$(team_utc)" \
      '{team: $t, run: $r, decision: $d, ask: $a, session_id: $s, cwd: $c, config_dir: $cf, uuid: $u,
        reply: $p, created_at: $fl, relayed_at: $at}' > "$tmp" && ln "$tmp" "$lf" 2>/dev/null
    x=$?; rm -f "$tmp"
    [ "$x" = 0 ] || { ask_unlock; d_bad 4 "relay ledger $lf could not be written once"; }
  fi
  d_record "$f" "$id" "supervisor-window $uuid" "$outcome" "$aval" "$amap" "$text" "" "$sid" \
    || { ask_unlock; d_bad 1 "$id could not be written"; }
  ask_unlock
  d_record_post "$f" "$id" "$ask" "$kind" "$outcome" "$aval" "$rest" "$text" "$sid"
  d_relay_ring "$id"
  echo "answered: $id${outcome:+ ($outcome)} via supervisor-window"
}

# d_supervisor_caller — the Supervisor role, from the main checkout (never a team clone).
d_supervisor_caller() {
  [ "${TEAM_SESSION_ROLE:-}" = Supervisor ] && [ ! -f "$(team_root)/.agents/team/team.json" ]
}

# d_request_digest <ask file> → the sha256 of the ask's filed request, canonical (sorted keys): what
# a delegated answer names in its own argv and the stage hook recomputes from its live input.
d_request_digest() {
  . "$LIB/team-evidence.sh" 2>/dev/null || return 1
  jq -cS .payload "$1" 2>/dev/null | team_evidence_sha
}

# decision_delegated <d-n> <text> <why> <run> <ask> <attempt> <stage session> <request digest> —
# the Supervisor answers a decision the Operator's mandate covers, as a delegate. Its own call
# carries every binding in its argv, and each is checked or the answer is refused: the caller is
# the registered Supervisor session and its transcript holds this very call, standalone; the team
# is on the run named; the decision is pending, routed to the Supervisor and bound to the ask
# named, an open ask of the stage's active session and attempt, whose filed request has the digest
# named; the mandate the decision was routed under is in force (derived from the Operator's
# message now) and names the class, the team and this run; the reply is one the ask's parser
# accepts. Pinned once in <main>/.agents/team/delegated/ (never replaced), so a replayed, stale
# or conflicting answer is refused here and by the stage hook.
decision_delegated() {
  local id="$1" text="$2" why="$3" run="$4" aask="$5" aatt="$6" asess="$7" areq="$8" aman="$9" acls="${10}"
  local f team ask kind lf u sid cwd cfg tx floor uuid="" p cls m x i=0 tmp args mainp
  local outcome="" aval="" amap="" w="" wait="${TEAM_DELEGATE_WAIT_SECS:-6}" opts="" rec="" mj="" everything=""
  local tk q sq nhn="" what="" rep="null" bsha="" ovp="null"
  d_supervisor_caller || d_bad 3 "a delegated answer is the Supervisor's, from the main checkout"
  one_line "$text" && one_line "$why" || d_bad 2 "decision answer --delegated needs a one-line --text and --why"
  # The call's own text is the evidence, so every value is passed exactly as typed: nothing a
  # shell would rewrite, no padding.
  for x in "$text" "$why"; do
    case "$x" in *'"'*|*'$'*|*'`'*|*'\'*|" "*|*" ") d_bad 2 "--text and --why of a delegated answer take no quotes, \$, backticks or backslashes and no padding" ;; esac
  done
  [ -n "$run" ] && [ -n "$areq" ] && [ -n "$aman" ] && [ -n "$acls" ] \
    || d_bad 2 "decision answer --delegated needs --run, --request, --mandate and --class, and --ask, --attempt and --session for a decision bound to an ask (the delegated inbox message prints the command)"
  # The run the inbox message named: a d-<n> of the team's next run is never answered by an
  # answer meant for the last one.
  [ "$run" = "$RUN" ] || d_bad 4 "team $(jq -r .team "$TD/team.json") is on run $RUN, not $run — nothing applied"
  f="$(d_file "$id")"
  team="$(jq -r .team "$TD/team.json")"
  case "$text" in "$id "*) ;; *) d_bad 7 "reply must start with \"$id \"" ;; esac
  ask_init "$TD" && [ "$ASK_RUN" = "$RUN" ] || d_refuse_binding 4 "team $team's session is not on run $RUN"
  # Class operator, or any class under the everything or no-human-needed line: the anchor's one
  # active run, a new lead's pre-mode run included (#517) — the run predicate mandate_bound routed it by.
  if [ "$(dfm "$f" delegate_class)" = operator ] \
    || mandate_operator_scope "$(mandate_verified "$MAIN" 2>/dev/null || true)"; then
    mandate_anchor_run "$MAIN" "$team" "$RUN" "${TD%/.agents/team}" || d_refuse_binding 4 "team $team is not on run $RUN"
  else
    x="$(team_anchor_team "$MAIN" "${TD%/.agents/team}")" && [ "$x" = "$team"$'\t'"$RUN" ] \
      || d_refuse_binding 4 "team $team is not on run $RUN"
  fi
  ask="$(dfm "$f" bind_ask)"; kind="$(dfm "$f" ask_kind)"
  if [ -n "$ask" ]; then
    [ -f "$ASK_D/$ask.json" ] || d_refuse_binding 7 "$id is bound to ask $ask, which is not filed — nothing applied"
    [ -n "$aask" ] && [ -n "$aatt" ] && [ -n "$asess" ] \
      || d_bad 2 "$id is bound to ask $ask — --ask, --attempt and --session are required"
    [ "$aask" = "$ask" ] || d_bad 7 "$id is bound to ask $ask, not $aask — nothing applied"
  else
    [ -z "$aask$aatt$asess" ] || d_bad 7 "$id is bound to no ask — --ask, --attempt and --session do not apply"
    kind=unbound
  fi
  lf="$MAIN/.agents/team/delegated/$team-$RUN-$id.json"
  # A committed answer retried (a lost ring): no new evidence, the same text only.
  u="$(dfm "$f" answered_via)"
  case "$(dfm "$f" status)" in answered|dispatched)
    if [ "${u%% *}" = supervisor-delegated ] && team_relay_pins "$lf" "$team" "$RUN" "$id" "$ask" "${u#supervisor-delegated }"; then
      [ "$text" = "$(jq -r .reply "$lf")" ] \
        || d_bad 4 "$id is already answered with \"$(jq -r .reply "$lf")\" — a new answer needs a new decision"
      # The decision recorded it: complete a ledger row a failed write left out (#578).
      d_ledger_commit "$lf"
      d_delegated_ring "$id" "$(jq -r .mandate "$lf")" "$ask"
      x="$(dfm "$f" answer_outcome)"; echo "answered: $id${x:+ ($x)} via supervisor-delegated"; return 0
    fi ;;
  esac
  [ "$(dfm "$f" status)" = pending ] || d_bad 4 "$id is $(dfm "$f" status), not pending — nothing applied"
  [ "$(dfm "$f" delegate)" = supervisor ] \
    || d_bad 7 "$id is not delegated to the Supervisor — the Operator answers it"
  d_lead_knows 'Delegated to the Supervisor' \
    || d_bad 4 "team $team's TeamLead was launched before delegation existed — hand $id back: bash .claude/lib/team-lead.sh decision handback $team $id --why \"<line>\""
  [ "$(dfm "$f" delegate_class)" = operator ] || { [ -z "$(dfm "$f" gate)" ] && [ "$(dfm "$f" notify)" != abandon_decision ]; } \
    || d_bad 7 "$id is a gate or abandon decision — never delegated but as class operator; hand it back"
  if [ -n "$ask" ]; then
    [ "$kind" != text ] || [ "$(dfm "$f" delegate_class)" = operator ] || d_lead_knows 'Delegated beyond the ask' \
      || d_bad 4 "team $team's TeamLead was launched before a stop could be delegated — hand $id back: bash .claude/lib/team-lead.sh decision handback $team $id --why \"<line>\""
    # The ask's session and attempt: the ones the call names, the ones the decision recorded at
    # open, and still the stage's active ones (a replaced attempt is not answered).
    [ "$aatt" = "$(ask_get "$ask" attempt)" ] && [ "$asess" = "$(ask_get "$ask" session_id)" ] \
      && [ "$aatt" = "$(dfm "$f" bind_attempt)" ] && [ "$asess" = "$(dfm "$f" bind_session_id)" ] \
      || d_refuse_binding 7 "$id is not bound to session $asess, attempt $aatt of ask $ask — nothing applied"
    [ "$asess" = "$(jq -r '.session_id // ""' "$TD/session.json" 2>/dev/null)" ] \
      && [ "$aatt" = "$(jq -r '.attempt // "" | tostring' "$TD/session.json" 2>/dev/null)" ] \
      || d_refuse_binding 4 "ask $ask belongs to a replaced session or attempt — nothing applied"
    # The request the answer is for: the digest the call names is the filed request's.
    [ "$areq" = "$(d_request_digest "$ASK_D/$ask.json")" ] \
      || d_refuse_binding 7 "--request is not the digest of ask $ask's request — nothing applied"
  else
    # A batch's digest also binds its copy's contents (#578).
    [ "$areq" = "$(d_issued_digest "$f")" ] \
      || d_refuse_binding 7 "--request is not the digest of $id's source and question — nothing applied"
  fi
  # Every routing condition again, now, by the predicates open used (d_class, d_eligible): the
  # lead's rules, the main checkout's checker, a source never handed back, the escalation reason
  # (an attention source, human-only or a forged delegation fails here).
  opts="$(d_options "$f")"; rec="$(sed -n '/^## Recommendation$/{n;p;q;}' "$f")"
  cls="$(d_class "$f" "$ask" "$(d_touch_reason "$f")" "$(dfm "$f" gate)" "$(dfm "$f" notify)" "$(dfm "$f" source)" "$opts" "$(dfm "$f" kind)")"
  [ -n "$cls" ] || d_refuse_binding 7 "no mandate can cover $id — hand it back to the Operator"
  [ "$cls" = "$(dfm "$f" delegate_class)" ] \
    || d_refuse_binding 7 "no mandate can cover $id — it was routed as class $(dfm "$f" delegate_class) but now reads $cls; hand it back to the Operator"
  # The mandate: the very one the decision was routed under, derived again from the Operator's
  # message, naming the class, the kind, the team and this run.
  mj="$(mandate_covering "$MAIN" "$cls" "$team" "$RUN" "$(dfm "$f" delegate_mandate)" "$kind")" && m="$(jq -er .id <<<"$mj")" \
    || d_refuse_binding 7 "the mandate $id was routed under ($(dfm "$f" delegate_mandate)) is no longer in force for class $cls, kind $kind, team $team, run $RUN (bash .claude/lib/team-mandate.sh show) — hand $id back"
  d_eligible "$cls" "$f" "$ask" "$(dfm "$f" source)" "$rec" "$mj" \
    || d_refuse_binding 7 "no mandate can cover $id — it is no delegable decision; hand it back to the Operator"
  everything=""; ! mandate_everything "$mj" || everything=1
  ! mandate_no_human "$mj" || nhn=1
  what="$(jq -r '.what // ""' <<<"$mj")"
  # The mandate and the class the call itself names: the Supervisor's own argv attests which
  # grant it answers under, and it is the governing one.
  [ "$aman" = "$m" ] && [ "$acls" = "$cls" ] \
    || d_refuse_binding 7 "--mandate $aman --class $acls are not the mandate in force ($m) and the class ($cls) of $id — nothing applied"
  if [ -n "$ask" ]; then
    # The permitted resolution: only a reply the ask's own parser accepts.
    if ! p="$(ask_parse_reply "$ask" "$id" "$text")"; then
      case "$kind" in
        permission|plan) d_bad 7 "reply must read $id allow|deny" ;;
        *) d_bad 7 "reply must read $id $(if [ "$(jq -r '.payload.tool_input.questions // [] | length' "$ASK_D/$ask.json" 2>/dev/null)" -gt 1 ]; then d_reply_shape "$ask"; else echo '<answer>'; fi)" ;;
      esac
    fi
    outcome="$(jq -r .outcome <<<"$p")"; aval="$(jq -r .value <<<"$p")"; amap="$(jq -c '.map // empty' <<<"$p")"
    [ "$cls" != no-tool ] || [ "$outcome" = deny ] \
      || d_bad 7 "$id: class no-tool — the only reply is deny (a refused request has no tool behind it)"
  elif [ "$cls" = batch ]; then
    # #578: a batch's one reply, as the Operator's (d_batch_reply).
    outcome="$(d_batch_reply "$id" "$text")" || d_bad 7 "reply must read $id allow|deny"
    aval="${text#"$id deny"}"; aval="${aval#:}"; aval="${aval#"${aval%%[![:space:]]*}"}"
    [ "$outcome" = deny ] || aval=""
    p=""
  elif [ "$cls" = overlap ]; then
    # #584: exactly one of the two options, never an outcome — the Supervisor acts on it only after
    # team-delegate.sh overlap verifies it (close is a control word, so this runs first).
    aval="${text#"$id "}"; p=""
    [ -n "$aval" ] && [ "$(mandate_selected_option "$opts" "$aval")" = "$aval" ] \
      || d_bad 7 "reply must read $id close|merge-with-follow-up"
    outcome=""
  else
    aval="${text#"$id "}"; p=""
    # Class operator (#517): a reply equal to one of the decision's options selects it, and a
    # control option (continue, close, more-revise, approve) becomes its outcome — the verdict
    # script re-verifies the answer in the main checkout before any control verdict rides it.
    x=""; [ "$cls" != operator ] || x="$(mandate_selected_option "$opts" "$aval")"
    if [ -n "$x" ]; then
      outcome="$(mandate_control_outcome "$x")"
    else
      # A plain answer, never a control outcome: continue, close, more-revise and approve stay the
      # Operator's (a delegated answer carries no answer_outcome).
      # The first word starts at the first letter and ends at any character that is no letter or
      # hyphen (`Approve.`, `Continue,`, `(approve)`, `- close`).
      w="${aval#"${aval%%[A-Za-z]*}"}"; w="${w%%[!A-Za-z-]*}"
      ! grep -qixE "($D_CONTROL_RE)" <<<"$w" \
        || d_bad 7 "$id: a control outcome ($w) is the Operator's — the Supervisor answers an unbound decision in plain words, or hands it back"
    fi
  fi
  # Under the everything grant every reply is the recommendation, or the decision goes back.
  [ -z "$everything" ] || d_reply_follows "$f" "$ask" "$text" "$p" \
    || d_bad 7 "$id: under the everything grant the reply is the recommendation (${rec:-none}) — answer \"$id ${rec:-<rec>}\" or hand it back"
  # The sender: the registered Supervisor session, and this very call in its own transcript under
  # the declared Claude profile (never the caller's environment).
  sid="$(jq -r '.session_id // empty' "$MAIN/.agents/team/registry/Supervisor.json" 2>/dev/null || true)"
  cwd="$(jq -r '.cwd // empty' "$MAIN/.agents/team/registry/Supervisor.json" 2>/dev/null || true)"; cwd="${cwd:-$MAIN}"
  [ -n "$sid" ] && [ "${CLAUDE_CODE_SESSION_ID:-}" = "$sid" ] \
    || d_refuse_binding 7 "the caller is not the registered Supervisor session — nothing applied"
  cfg="$(team_supervisor_home "$MAIN")" || cfg=""
  tx="$(team_role_transcript "$cwd" "$sid" "$cfg")"
  [ -n "$cfg" ] && [ -f "$tx" ] || d_refuse_binding 7 "no Supervisor transcript to bind the answer to — nothing applied"
  floor="$(team_run_floor "$RUN" "$(dfm "$f" created_at)")"
  [ -n "$floor" ] || d_refuse_binding 7 "$id has no creation time to bind the answer to — nothing applied"
  . "$LIB/team-evidence.sh" && command -v team_evidence_tool_call >/dev/null 2>&1 \
    || d_bad 7 "no evidence matcher (team-evidence.sh)"
  args="$(team_delegate_args "$team" "$id" "$RUN" "$ask" "$aatt" "$asess" "$areq" "$text" "$m" "$cls")"
  # The call is written to the transcript as it starts; a short wait covers a late flush.
  while :; do
    uuid="$(team_evidence_tool_call "$tx" "$floor" "$MAIN" "$args")"
    [ -z "$uuid" ] && [ "$i" -lt $(( wait * 5 )) ] || break
    sleep 0.2; i=$((i + 1))
  done
  [ -n "$uuid" ] || d_refuse_binding 7 "the Supervisor session's transcript holds no standalone call that reads exactly: bash .claude/lib/team-lead.sh $args<line>\" — run it from the main checkout as one command, nothing before or after it — nothing applied"
  d_lock
  [ "$(dfm "$f" status)" = pending ] && [ "$(dfm "$f" delegate)" = supervisor ] \
    || { ask_unlock; d_bad 4 "$id is $(dfm "$f" status), no longer delegated — nothing applied"; }
  # The grant again, under the lock: a revoke or a narrower line typed during the evidence wait
  # leaves nothing written (#517).
  mj="$(mandate_covering "$MAIN" "$cls" "$team" "$RUN" "$m" "$kind")" && [ "$(jq -r .id <<<"$mj")" = "$m" ] \
    || { ask_unlock; d_refuse_binding 7 "the mandate $m is no longer in force for $id — nothing applied"; }
  if mandate_everything "$mj" && ! d_reply_follows "$f" "$ask" "$text" "$p"; then
    ask_unlock; d_bad 7 "$id: under the everything grant the reply is the recommendation (${rec:-none}) — nothing applied"
  fi
  if [ -n "$ask" ]; then
    case "$(d_ask_state "$ask")" in waiting|timed-out) ;;
      *) ask_unlock; d_bad 4 "ask $ask is $(ask_get "$ask" state), not open — nothing applied" ;; esac
  fi
  for x in "$MAIN"/.agents/team/delegated/*.json; do
    [ -f "$x" ] && [ "$x" != "$lf" ] || continue
    ! jq -e --arg u "$uuid" '.uuid == $u' "$x" >/dev/null 2>&1 \
      || { ask_unlock; d_bad 7 "that call already answered another decision ($(basename "$x" .json))"; }
  done
  if [ -e "$lf" ]; then
    # An interrupted attempt is completed only with its own pinned answer.
    team_relay_pins "$lf" "$team" "$RUN" "$id" "$ask" && [ "$(jq -r .reply "$lf")" = "$text" ] \
      && [ "$(jq -r .mandate "$lf")" = "$m" ] && [ "$(jq -r .request "$lf")" = "$areq" ] \
      || { ask_unlock; d_bad 4 "the delegation ledger already holds $id with another answer — a different answer needs a new decision"; }
    uuid="$(jq -r .uuid "$lf")"
  else
    ( umask 077; mkdir -p "$(dirname "$lf")" ); tmp="$lf.tmp.$$"
    # The summary's fields (#517): the ticket, the question, the lead's recommendation and, for a
    # stage question, the stage's own marked labels when they differ from it.
    tk="$(jq -r '.ticket // ""' "$TD/team.json" 2>/dev/null)"
    q="$(sed -n '/^## Question$/{n;p;q;}' "$f")"; q="${q:0:120}"; sq=""
    if [ "$kind" = question ]; then
      sq="$(jq -r --arg r "$rec" "$ASK_LABEL_JQ$D_MARKED"'[(.payload.tool_input.questions // [])[] | stage_marked[]
        | unrec] | if . == [] or . == [$r] then "" else join("; ") end' "$ASK_D/$ask.json" 2>/dev/null)"
    fi
    # Under no-human-needed (#578): the ledger's report fields, computed now, while the ask and the
    # decision are at hand; a batch also pins its copy's sha (the claim checks the bytes it reads).
    [ -z "$nhn" ] || rep="$(d_ledger_report "$f" "$ask" "$kind" "$cls" "$outcome" "$opts")" || rep="null"
    [ "$cls" != batch ] || bsha="$(team_evidence_sha < "$DD/$id.batch.json" 2>/dev/null)"
    # #584: the finding the answer is for — the item, the ledger entry and the list digest it was read on.
    ovp="null"
    if [ "$cls" = overlap ]; then
      ovp="$(jq -cn --arg i "$(dfm "$f" overlap_item)" --arg l "$(dfm "$f" overlap_ledger)" --arg e "$(dfm "$f" overlap_entry)" \
        --arg g "$(mandate_overlap_entry "$MAIN" "$(dfm "$f" overlap_ledger)" "$(dfm "$f" overlap_entry)" | jq -r '.digest // ""')" \
        '{item: $i, ledger: $l, entry: $e, digest: $g}')" || ovp="null"
    fi
    ( umask 077
      jq -n --arg t "$team" --arg r "$RUN" --arg d "$id" --arg a "$ask" --arg at "$aatt" --arg as "$asess" \
        --arg c "$cls" --arg m "$m" --arg s "$sid" --arg u "$uuid" --arg p "$text" --arg w "$why" \
        --arg q "$areq" --arg now "$(team_utc)" --arg tk "$tk" --arg k "$kind" --arg qq "$q" \
        --arg rc "$rec" --arg sr "$sq" --arg o "$opts" --arg oc "$outcome" --arg wh "$what" \
        --argjson rp "${rep:-null}" --arg bs "$bsha" --argjson ov "${ovp:-null}" \
        '{team: $t, run: $r, decision: $d, ask: $a, attempt: $at, ask_session: $as, class: $c, mandate: $m,
          session_id: $s, uuid: $u, reply: $p, why: $w, request: $q, answered_at: $now, ticket: $tk,
          kind: $k, question: $qq, recommendation: $rc, stage_recommendation: $sr, options: $o,
          outcome: $oc, what: $wh} + (if $rp == null then {} else {report: $rp} end)
          + (if $bs == "" then {} else {batch_sha256: $bs} end)
          + (if $ov == null then {} else {overlap: $ov} end)' > "$tmp" ) \
      && ln "$tmp" "$lf" 2>/dev/null
    x=$?; rm -f "$tmp"
    [ "$x" = 0 ] || { ask_unlock; d_bad 4 "delegation ledger $lf could not be written once"; }
  fi
  d_record "$f" "$id" "supervisor-delegated $uuid" "$outcome" "$aval" "$amap" "$text" \
    || { ask_unlock; d_bad 1 "$id could not be written"; }
  dfm_set "$f" delegated_by Supervisor; dfm_set "$f" delegated_session "$sid"
  dfm_set "$f" delegate_why "$why"
  ask_unlock
  d_ledger_commit "$lf"
  # Never the Operator's answer: no operator touch and no touch-log entry. Its held notification
  # (none was sent while it was delegated) is resolved all the same.
  d_resolve "$f"
  d_delegated_ring "$id" "$m" "$ask"
  echo "answered: $id${outcome:+ ($outcome)} via supervisor-delegated"
  # One line the Supervisor relays to the Operator in its next message (#517).
  jq -r '(.decision + " ") as $d | "report: \(.answered_at) · \(.team) #\(.ticket // "") · \(.decision) · \(.question // "") · recommended \(if (.recommendation // "") == "" then "—" else .recommendation end) · answered \(.reply | ltrimstr($d)) · \(.class)"' "$lf" 2>/dev/null || true
}

# d_delegated_ring <d-n> <mandate id> <ask|""> — the lead's doorbell for a delegated answer; one
# bound to no ask is applied from the decision file (no team-answer.sh).
d_delegated_ring() {
  if [ -z "${3:-}" ] && [ "$(dfm "$DD/$1.md" kind)" = batch ]; then
    if [ "$(dfm "$DD/$1.md" answer_outcome)" = deny ]; then
      team_session_doorbell "$TD" lead "relayed: $1 — the Supervisor denied the batch under mandate $2; nothing to apply (the stage runs none of its entries)"
    else
      team_session_doorbell "$TD" lead "relayed: $1 — the Supervisor answered the batch under mandate $2; nothing to apply (the stage claims its entries)"
    fi
    return
  fi
  [ -n "${3:-}" ] || {
    team_session_doorbell "$TD" lead "relayed: $1 — the Supervisor answered under the Operator's mandate $2; apply the stored answer (no team-answer.sh: it is bound to no ask)"
    return; }
  team_session_doorbell "$TD" lead "relayed: $1 — the Supervisor answered under the Operator's mandate $2; apply it with --authority delegated"
}

# d_ledger_report <decision file> <ask|""> <kind> <class> <outcome> <options a|b> → the report
# fields of a delegated answer under no-human-needed (#578) as compact JSON {asked, tier, options,
# action[, missing]} — what was observed when the answer was recorded, never a later effect.
d_ledger_report() {
  local f="$1" ask="$2" kind="$3" cls="$4" out="$5" opts="$6" asked tier o act miss="" cause=""
  asked="$(sed -n '/^## Question$/{n;p;q;}' "$f")"; asked="${asked:0:200}"
  [ -z "$ask" ] || cause="$(ask_get "$ask" tier_cause 2>/dev/null || true)"
  case "$cls" in
    operator)
      if [ "$(dfm "$f" gate)" = plan ]; then tier="operator — plan gate"
      elif [ "$(dfm "$f" notify)" = abandon_decision ]; then tier="operator — abandon decision"
      elif [ "${kind}" = permission ]; then tier="operator — operator-tier permission: ${cause:-unknown}"
      else case "$(dfm "$f" source)" in
        attention:*) tier="operator — attention item" ;;
        *) tier="operator — $(d_touch_reason "$f") escalation" ;; esac
      fi ;;
    batch) tier=batch ;;
    overlap) tier="overlap — $(dfm "$f" overlap_entry) $(dfm "$f" overlap_ledger)" ;;
    no-tool) tier="no-tool — ${cause:-refused}"; miss="${cause:-refused}" ;;
    *) tier="$cls — escalated by the lead" ;;
  esac
  case "$kind" in
    permission|plan) o="allow|deny" ;;
    question) o="$(jq -r "$ASK_LABEL_JQ"'[(.payload.tool_input.questions // [])[]
      | "\(.question): \([.options[]?.label | unrec] | join("|"))"] | join("; ")' "$ASK_D/$ask.json" 2>/dev/null)" ;;
    *) o="${opts:-free text}" ;;
  esac
  [ "$cls" != batch ] || o="allow|deny"
  [ -n "$o" ] || o="free text"
  if [ "$cls" = overlap ]; then act="answer recorded — the Supervisor acts on it once team-delegate.sh overlap verifies it"
  elif [ "$cls" = no-tool ]; then act="denied — not done"
  elif [ "$cls" = batch ] && [ "$out" = allow ]; then act="batch allowed — its entries are claimable"
  elif [ "$cls" = batch ]; then act="batch declined — no entry authorized"
  elif [ -n "$ask" ]; then act="answer recorded — the lead is rung to deliver it to ask $ask"
  elif [ -n "$out" ]; then act="answer recorded — the lead applies verdict $out"
  else act="answer recorded — the lead applies the stored answer"; fi
  jq -cn --arg a "$asked" --arg t "$tier" --arg o "$o" --arg x "$act" --arg m "$miss" \
    '{asked: $a, tier: $t, options: $o, action: $x} + (if $m == "" then {} else {missing: $m} end)'
}

# d_ledger_commit <pin> — the decision recorded the pinned answer: mark the pin committed and write
# its ledger rows (#578; a pin of another grant writes none). A failed write is named and the
# answer stands — the next read or a rerun of the same call completes it.
d_ledger_commit() {
  local why
  [ -e "$1.committed" ] || ( umask 077; : > "$1.committed" ) 2>/dev/null || true
  why="$(mandate_ledger_from_pin "$MAIN" "$1" 2>&1 >/dev/null)" \
    || echo "ledger: not written — ${why:-the ledger could not be written} (the next team-delegate.sh ledger completes it)"
}

# d_refuse_binding <rc> <message> — decision_delegated's refusal of a binding (its locals f, run,
# aask, aatt, asess, areq, aman, acls). A call whose arguments are exactly the bindings issued for
# the decision, under the no-human-needed grant it was routed by, is logged first in
# <main>/.agents/team/delegated/<team>-<run>-<d-n>.refusals — the evidence a handback --unreachable
# needs (#578). A reply-shape refusal is never logged.
d_refuse_binding() {
  local g rf
  if [ -n "${f:-}" ] && [ -f "$f" ] && [ "$aman" = "$(dfm "$f" delegate_mandate)" ] && [ "$acls" = "$(dfm "$f" delegate_class)" ] \
     && [ "$run" = "$RUN" ] && [ "$aask" = "$(dfm "$f" bind_ask)" ] && [ "$aatt" = "$(dfm "$f" bind_attempt)" ] \
     && [ "$asess" = "$(dfm "$f" bind_session_id)" ] && [ "$areq" = "$(d_issued_digest "$f" 2>/dev/null)" ] \
     && g="$(mandate_verified "$MAIN" 2>/dev/null)" && mandate_no_human "$g" && [ "$(jq -r .id <<<"$g")" = "$aman" ]; then
    rf="$MAIN/.agents/team/delegated/$(jq -r .team "$TD/team.json")-$RUN-$(dfm "$f" id).refusals"
    ( umask 077; mkdir -p "$(dirname "$rf")"; printf '%s\tbinding\t%s\n' "$(team_utc)" "$2" >> "$rf" ) 2>/dev/null || true
  fi
  d_bad "$1" "$2"
}

# decision_handback <d-n> --why <line> — the Supervisor returns a delegated decision to the
# Operator. The delegated decision is withdrawn for good and its ask is marked never to be
# delegated again: the lead opens a fresh decision on that ask, with a new id, which only human
# evidence answers. Under the no-human-needed grant the decision was routed by (#578) there is no
# handback: the Supervisor decides (a missing tool: team-delegate.sh not-done); --unreachable only
# when its answer command refused twice on the same binding (the .refusals log of
# d_refuse_binding) and --why names that refusal — then the handback stands and the ledger gets an
# `unreachable` item, listed with the open ones.
decision_handback() {
  local id="${1:-}" why="" f ask unr="" g rf n nhn="" e u
  [ -n "$id" ] || usage; shift
  [ "${1:-}" != --unreachable ] || { unr=1; shift; }
  [ $# -eq 2 ] && [ "$1" = --why ] && one_line "$2" || usage; why="$2"
  d_supervisor_caller || d_bad 3 "decision handback is the Supervisor's, from the main checkout"
  f="$(d_file "$id")"
  if g="$(mandate_verified "$MAIN" 2>/dev/null)" && mandate_no_human "$g" \
      && [ "$(jq -r .id <<<"$g")" = "$(dfm "$f" delegate_mandate)" ]; then
    [ -n "$unr" ] || d_bad 7 "$id: under no-human-needed you decide it — answer it (a missing tool: team-delegate.sh not-done); --unreachable only after your answer command refused twice on the same binding"
    rf="$MAIN/.agents/team/delegated/$(jq -r .team "$TD/team.json")-$RUN-$id.refusals"
    n="$(W="$why" awk -F'\t' '$2 == "binding" && ($3 == ENVIRON["W"] || "error: " $3 == ENVIRON["W"]) { c++ } END { print c + 0 }' "$rf" 2>/dev/null || echo 0)"
    [ "${n:-0}" -ge 2 ] \
      || d_bad 7 "$id: --unreachable needs your answer command refused twice on the same binding, and --why naming that refusal — answer it instead"
    nhn=1
  elif [ -n "$unr" ]; then
    d_bad 7 "$id: --unreachable is for a decision delegated under the no-human-needed grant in force"
  fi
  d_lock
  [ "$(dfm "$f" status)" = pending ] && [ "$(dfm "$f" delegate)" = supervisor ] \
    || { ask_unlock; d_bad 4 "$id is not a pending decision delegated to the Supervisor"; }
  ask="$(dfm "$f" bind_ask)"
  [ -z "$ask" ] || [ ! -f "$ASK_D/$ask.json" ] || ask_set "$ask" '.no_delegate = $d' --arg d "$id"
  dfm_set "$f" status withdrawn; dfm_set "$f" withdrawn_at "$(team_utc)"; dfm_set "$f" delegate handed-back
  printf '\n## Handed back\n%s\n' "$why" >> "$f"
  ask_unlock
  d_resolve "$f"
  if [ -n "$ask" ]; then
    team_session_doorbell "$TD" lead "handed back: $id — the Supervisor returns it to the Operator; open a new decision on $ask and raise its dialog"
  else
    team_session_doorbell "$TD" lead "handed back: $id — the Supervisor returns it to the Operator; open a new decision on $(dfm "$f" source) and raise its dialog — a decision on the same source is never delegated again"
  fi
  echo "handed back: $id — withdrawn; the lead opens a new decision for the Operator"
  [ -n "$nhn" ] || return 0
  u="$(new_uuid)" || u=""
  e="$(jq -cn --arg i "$u" --arg at "$(team_utc)" --arg t "$(jq -r .team "$TD/team.json")" --arg r "$RUN" \
    --arg tk "$(jq -r '.ticket // ""' "$TD/team.json")" --arg m "$(dfm "$f" delegate_mandate)" --arg d "$id" \
    --arg it "$id: $(sed -n '/^## Question$/{n;p;q;}' "$f" | cut -c1-200)" --arg mi "unreachable — $why" \
    '{id: $i, type: "not-done", at: $at, team: $t, run: $r, ticket: $tk, mandate: $m, ref: $d, item: $it,
      missing: $mi, unreachable: true}')"
  mandate_ledger_append "$MAIN" "$e" 2>/dev/null || echo "ledger: not written — the unreachable item of $id"
}

decision_withdraw() {
  local id="${1:-}" why="" f
  [ -n "$id" ] || usage; shift
  [ $# -eq 2 ] && [ "$1" = --why ] && one_line "$2" || usage; why="$2"
  team_lead_caller || d_bad 3 "only this run's TeamLead withdraws decisions"
  f="$(d_file "$id")"
  d_lock
  [ "$(dfm "$f" status)" = pending ] || { ask_unlock; d_bad 4 "$id is $(dfm "$f" status), not pending"; }
  dfm_set "$f" status withdrawn; dfm_set "$f" withdrawn_at "$(team_utc)"
  printf '\n## Withdrawn\n%s\n' "$why" >> "$f"
  ask_unlock
  d_resolve "$f"
  echo "withdrawn: $id"
}

decision_revoke() {  # #322: an answered batch grants no more uses (revoking only removes a grant)
  local id="${1:-}" why="" f
  [ -n "$id" ] || usage; shift
  [ $# -eq 2 ] && [ "$1" = --why ] && one_line "$2" || usage; why="$2"
  team_lead_caller || [ "${TEAM_SESSION_ROLE:-}" = Supervisor ] \
    || d_bad 3 "only this run's TeamLead or the Supervisor revokes a batch"
  f="$(d_file "$id")"
  [ "$(dfm "$f" kind)" = batch ] || d_bad 7 "$id is no batch decision"
  d_lock
  case "$(dfm "$f" status)" in answered|dispatched) ;;
    *) ask_unlock; d_bad 4 "$id is $(dfm "$f" status), not answered" ;; esac
  python3 -I "$LIB/team_batch.py" revoke --dir "$DD" --id "$id" --why "$why" \
    || { ask_unlock; d_bad 1 "$id could not be revoked"; }
  dfm_set "$f" revoked_at "$(team_utc)"
  printf '\n## Revoked\n%s\n' "$why" >> "$f"
  ask_unlock
  echo "revoked: $id"
}

decision_list() {
  local f st
  for f in "$DD"/d-*.md; do
    [ -f "$f" ] || continue
    st="$(dfm "$f" status)"
    [ "${1:-}" != --pending ] || [ "$st" = pending ] || continue
    # A delegated answer is listed as the Supervisor's, never as the Operator's.
    case "$(dfm "$f" answered_via)" in supervisor-delegated*) st="$st [supervisor (delegated)]" ;; esac
    [ "$st" != pending ] || [ "$(dfm "$f" delegate)" != supervisor ] || st="pending [delegated to the Supervisor]"
    echo "$(dfm "$f" id) $st — $(sed -n '/^## Question$/{n;p;q;}' "$f")"
  done | sort -t- -k2,2n
}

decision_main() {  # decision_main <op> <team> …
  local op="${1:-}"; shift || true
  [ $# -ge 1 ] || usage
  resolve "$1"; shift
  [ -n "$RUN" ] || d_bad 4 "no current run"
  DD="$TD/runs/$RUN/decisions"
  case "$op" in
    open) decision_open "$@" ;; answer) decision_answer "$@" ;; relay) decision_relay "$@" ;;
    withdraw) decision_withdraw "$@" ;; list) decision_list "$@" ;; handback) decision_handback "$@" ;;
    revoke) decision_revoke "$@" ;;
    channel) decision_channel "$@" ;;
    *) usage ;;
  esac
}
