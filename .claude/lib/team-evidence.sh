#!/usr/bin/env bash
# Operator evidence in a supervised session's transcript. Sourced, never executed. Bash 3.2 + jq.
# The three typed-reply readers accept only human rows (TEAM_EVIDENCE_ROW below, #620); a failed
# scan yields nothing (fail closed).
#   team_evidence_match <transcript> <text> <since> <id> <used uuids> [exact]
#     → the uuid of the newest human row at or after <since> (fraction dropped) that contains
#       <text> (with `exact`: equals it, both trimmed — every TeamLead-window answer); a uuid
#       already used by another answer (space-separated list) counts only when that message names
#       <id>. Nothing when no match. The lineage consent reads through it too: human rows only.
#   team_evidence_latest <transcript> <team> <d-n> <since>
#     → "<uuid>\t<trimmed message>" of the newest human row at or after <since> addressed to that
#       decision (`<team> <d-n>` first); nothing when none. A newest addressed row that is not
#       well-formed or not one-line text prints an empty field: it still wins, so no older reply matches.
#   team_evidence_msg_at <transcript> <uuid> <since> → the trimmed text of that row when it is a
#     well-formed, one-line human row at or after <since>; nothing otherwise (the hook's re-check).
#   team_evidence_typed_rows <transcript> → every human row in transcript order, whatever its time, one
#     compact JSON line {uuid, ts, m, ok} each: m the trimmed text, ok false for a row off the shape
#     (no id or time, not one-line text), which still counts as the newest; rc 1 and nothing when the
#     transcript does not read whole (#639: the caller picks the newest row and judges it itself).
#   team_evidence_machine_line <text> → 0 when the text is a machine line.
#   team_evidence_tool_call <transcript> <since> <main> <args> → the uuid of the session's newest
#     own Bash tool call that is the standalone `bash [<main>/].claude/lib/team-lead.sh <args>…"`
#   team_evidence_dialog_extract <transcript> <since> → the AskUserQuestion calls and answer entries
#     at or after <since>, one compact JSON line each (a half-written last line is dropped)
#   team_evidence_dialog_norm <dialog json> <d-n> → the call's <d-n> questions in full and in order,
#     or nothing when the input is not exactly {"questions": […]} (e.g. the hook-supplied `answers`)
#   team_evidence_dialog_find <transcript> <d-n> <since> <dialog json> → the uuid of the newest
#     answer entry of a dialog equal to the stored one; nothing when dialogs naming <d-n> differ
#   team_evidence_dialog_read <transcript> <uuid> <d-n> <since> <dialog json> → {reply, map} of that
#     entry under the same checks: one question → reply "<d-n> <answer>"; several → map keyed by the
#     stage question texts, reply a display string only
#   team_evidence_dialog_raised <transcript> <since> → the d-<n> ids any AskUserQuestion call named
#   team_evidence_ask_hooks <main> <clone> <config dir> [lead-profile] [<start rev>] → "clean <digest>" (rc 0) or
#     "unclean <cause>" (rc 1): the effective AskUserQuestion hook registrations of a lead session,
#     with the hooks of every enabled plugin (team_evidence_plugins) in the digest; `lead-profile`
#     (team-lead.sh preflight only) takes the plugin directories materialize will write (""); with
#     <start rev> the clone's mods are judged as a switch to that commit leaves them (main's object
#     store, plus the clone's ignored files), read through team_evidence_git
#     (TEAM_EVIDENCE_SAFE=1: a hook registration's command reads `<hook command>`)
#   team_evidence_fix <cause> → one line naming who changes what makes that cause go away
#   team_evidence_cause_safe <cause> → that cause on one line, cut at 200 characters
#   team_evidence_snapshot <ask hooks line> → {clean, digest, cause, safe_cause}: that line as a
#     launch snapshot (safe_cause: no hook command)
#   team_evidence_anchor <main> <clone> → the main checkout's anchor of that clone (by physical path)
#   team_evidence_provenance <main> <clone> <run> <session id> → "<config dir>" (rc 0) when that
#     session's launch snapshot is clean and the registrations still match it, else the cause (rc 1),
#     safe to quote (never a hook command)
#   team_evidence_sup_hooks <main> <config dir> [launch] → "clean <digest>" | "unclean <cause>": what
#     can rewrite a prompt typed in the Supervisor window (#633: plugins, plugin directories, synced
#     content, user mods); `launch` (the SessionStart hook) also counts the environment's directories
#   team_evidence_sup_msg <transcript> <uuid> <since> → "<time>\t<text>" of that row, under the rules
#     of team_evidence_msg_at; nothing when more than one row of the file carries the uuid
#   team_evidence_sup_put <main> <session id> <proc> <config dir> <ask hooks line> → appends that
#     inventory result to the Supervisor's snapshot store; rc 1 when it cannot
#   team_evidence_sup_boundary <main> <session id> [<proc> <config dir>] → the same for the unfinished
#     line of a new Supervisor process
#   team_evidence_sup_provenance <main> <session id> <config dir> [<message time>] → rc 0 when the
#     Supervisor process that message was typed in had a clean launch snapshot and the profile is
#     clean now, else one safe cause (rc 1); without a time: the conversation's newest line
#   team_evidence_sup_fix <cause> → that cause with the recovery, one line, no command
# Callers: team-lead-decision.sh d_evidence (the TeamLead window), the dialog and decision relay
# (the Supervisor window), team-lineage.sh consent (the Supervisor window), team-ask-hook.sh
# (re-verification), the runner (snapshot, reminder), team-lead-lib.sh team_decision_channel,
# session-registry.sh and roles.sh resume (the Supervisor's snapshot), session-host-lib.sh sh_send /
# sh_type (the [peer] marker). It raises the bar; it is not proof (team-lead.md §7).
# Its own file: team-lib.sh has no room, and the callers run from the clone and the main checkout.

# Every line a script or a peer session puts into a supervised window starts with one of these.
TEAM_EVIDENCE_MACHINE_RE='^(stop |gate |prompt |ask |attention |unasked |inbox:|relaunched: |human-only |rejected |continue granted |round |close refused: |relayed: |handed back: |stage-error |health |relaunch refused |stale health verdict |resume not delivered |\[peer\] |\[team-run\]|\[team-watch |<hc from=)'

team_evidence_machine_line() { [[ "$1" =~ $TEAM_EVIDENCE_MACHINE_RE ]]; }

# The row a typed-reply reader accepts (#620), three parts kept apart. Origin — ishuman: a row the
# transcript marks as typed by a person at the terminal (origin.kind human, promptSource typed or
# queued; no sidechain, meta, compaction summary or transcript-only row) and no machine line; any
# other row is skipped as if absent. Shape — wellformed, onetext: a uuid, a UTC timestamp, text-only
# content of one line without control characters (a NUL would vanish in Bash's $(…)); a human row
# off this shape is never evidence. anytext: every string text block, to see whom a row addresses.
TEAM_EVIDENCE_ROW='
  def trim: sub("^\\s+"; "") | sub("\\s+$"; "");
  def anytext: .message.content | if type == "string" then .
    elif type == "array" then (map(select(type == "object" and .type == "text" and (.text | type) == "string") | .text) | join(" "))
    else "" end;
  def ishuman($re): type == "object" and .type == "user" and ((.isSidechain // false) | not) and ((.isMeta // false) | not)
    and ((.isCompactSummary // false) | not) and ((.isVisibleInTranscriptOnly // false) | not)
    and ((.origin | type) == "object") and .origin.kind == "human"
    and (.promptSource == "typed" or .promptSource == "queued")
    and (anytext | sub("^\\s+"; "") | test($re) | not);
  def tsok: (.timestamp | type) == "string" and (.timestamp | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]+)?Z$"));
  def wellformed: ((.uuid | type) == "string") and .uuid != "" and tsok;
  def tetext: .message.content | if type == "string" then .
    elif type == "array" and length > 0 and all(.[]; type == "object" and .type == "text" and (.text | type) == "string")
    then (map(.text) | join(" ")) else null end;
  def onetext: tetext as $m | if $m == null then false
    else ($m | trim) as $t | $t != "" and ($t | contains("\n") | not) and ($t | explode | all((. >= 32 and . != 127) or . == 9)) end;
  # a transcript time against a whole-second floor: the fraction dropped first (".5Z" sorts before "Z")
  def tsn: if type == "string" then sub("\\.[0-9]+Z$"; "Z") else "" end;'

# Every reader scans the whole transcript or prints nothing: a record jq cannot read (a broken line
# between an older reply and a newer one) must not let the older one through.
team_evidence_match() {
  local out
  out="$(jq -r --arg x "$2" --arg since "$3" --arg id "$4" \
    --arg used "$5" --arg mode "${6:-}" --arg re "$TEAM_EVIDENCE_MACHINE_RE" "$TEAM_EVIDENCE_ROW"'
    ($used | split(" ") | map(select(. != ""))) as $u
    | select(ishuman($re) and wellformed and onetext and ((.timestamp | tsn) >= $since))
    | .uuid as $uid | (tetext | trim) as $m
    | select(if $mode == "exact" then $m == ($x | trim) else ($m | contains($x)) end)
    | select((($u | index($uid)) == null) or ($m | test("(^|[^A-Za-z0-9-])" + $id + "([^0-9]|$)")))
    | $uid' "$1" 2>/dev/null)" || return 0
  [ -z "$out" ] || printf '%s\n' "${out##*$'\n'}"
}

team_evidence_latest() {
  local out
  out="$(jq -r --arg team "$2" --arg id "$3" --arg since "$4" --arg re "$TEAM_EVIDENCE_MACHINE_RE" "$TEAM_EVIDENCE_ROW"'
    select(ishuman($re))
    | select(anytext | trim | test("^" + $team + "[[:space:]]+" + $id + "([[:space:]]|$)"))
    | select((tsok | not) or ((.timestamp | tsn) >= $since))
    | "\(if wellformed then .uuid else "" end)\t\(if wellformed and onetext then (tetext | trim) else "" end)"' "$1" 2>/dev/null)" \
    || return 0
  [ -z "$out" ] || printf '%s\n' "${out##*$'\n'}"
}

team_evidence_msg_at() {
  local out
  out="$(jq -r --arg u "$2" --arg since "$3" --arg re "$TEAM_EVIDENCE_MACHINE_RE" "$TEAM_EVIDENCE_ROW"'
    select(ishuman($re) and .uuid == $u and wellformed and onetext and ((.timestamp | tsn) >= $since))
    | tetext | trim' "$1" 2>/dev/null)" || return 0
  [ -z "$out" ] || printf '%s\n' "${out%%$'\n'*}"
}

team_evidence_sup_msg() {
  [ -n "$2" ] || return 0
  jq -rn --arg u "$2" --arg since "$3" --arg re "$TEAM_EVIDENCE_MACHINE_RE" "$TEAM_EVIDENCE_ROW"'
    [inputs | select(type == "object" and .uuid == $u)] | select(length == 1) | .[0]
    | select(ishuman($re) and wellformed and onetext and ((.timestamp | tsn) >= $since))
    | "\(.timestamp | tsn)\t\(tetext | trim)"' "$1" 2>/dev/null || return 0
}

team_evidence_typed_rows() {
  local out
  out="$(jq -c --arg re "$TEAM_EVIDENCE_MACHINE_RE" "$TEAM_EVIDENCE_ROW"'
    select(ishuman($re)) | {uuid: (.uuid // ""), ts: (if tsok then (.timestamp | tsn) else "" end),
      m: (anytext | trim), ok: (wellformed and onetext)}' "$1" 2>/dev/null)" || return 1
  [ -z "$out" ] || printf '%s\n' "$out"
}

# team_evidence_tool_call <transcript> <since> <main> <args> → the uuid of the newest assistant
# entry of the session itself (no sub-agent) at or after <since> whose Bash tool call IS the
# standalone invocation of the main checkout's team-lead.sh with exactly that argv: the whole
# command, trimmed, reads `bash .claude/lib/team-lead.sh <args><why>"` with the entry's cwd the
# main checkout, or `bash <main>/.claude/lib/team-lead.sh <args><why>"` — <args> the canonical
# text up to the opening of the last option (team_delegate_args) and <why> free of quotes, `$`,
# backticks, backslashes and newlines, so nothing follows the closing quote. A compound command,
# another directory's script of the same name, a quoted invocation, a longer or different argv
# does not match. Nothing when none. A delegated answer's evidence (the writer and the stage
# hook): the Supervisor session's own call, never a typed message, so it can never read as the
# Operator's words. A half-written last line is skipped (jq stops there). An optional fifth argument
# names another script of the main checkout's .claude/lib (#578: the merge-policy script's delegated
# answer); the default is team-lead.sh.
team_evidence_tool_call() {
  local mp
  [ -f "$1" ] && [ -n "$3" ] && [ -n "$4" ] || return 0
  mp="$(cd "$3" 2>/dev/null && pwd -P)" || mp="$3"
  jq -r --arg since "$2" --arg main "$3" --arg mp "$mp" --arg args "$4" --arg s "${5:-team-lead.sh}" '
    ("bash .claude/lib/" + $s + " ") as $rel
    | select(type == "object" and .type == "assistant" and ((.isSidechain // false) | not)
      and ((.timestamp // "") >= $since)) | . as $e
    | first(($e.message.content // []) | if type == "array" then .[] else empty end
        | select(type == "object" and .type == "tool_use" and .name == "Bash")
        | (.input.command // "" | tostring | sub("^\\s+"; "") | sub("\\s+$"; "")) as $c
        | (if ($c | startswith($rel)) and (($e.cwd // "") == $main or ($e.cwd // "") == $mp) then $c[($rel | length):]
           elif ($c | startswith("bash " + $main + "/.claude/lib/" + $s + " ")) then $c[(("bash " + $main + "/.claude/lib/" + $s + " ") | length):]
           elif ($c | startswith("bash " + $mp + "/.claude/lib/" + $s + " ")) then $c[(("bash " + $mp + "/.claude/lib/" + $s + " ") | length):]
           else null end) as $r
        | select($r != null and ($r | startswith($args)))
        | select($r[($args | length):] | test("^[^\"$`\\\\\n]*\"$")))
    | $e.uuid // empty' "$1" 2>/dev/null | tail -n 1
}

# The normalised <d-n> questions of a call input: exactly {"questions": [...]}, every field the
# Operator saw (question, header, multiSelect, each option's label and description), in order.
TEAM_EVIDENCE_NORM='def tenorm($d): if type == "object" and keys == ["questions"] and (.questions | type) == "array"
  then [.questions[] | select(type == "object" and ((.question // "") | type) == "string"
      and ((.question // "") | startswith($d)))
    | {question: .question, header: (.header // null), multiSelect: (.multiSelect // false),
       options: [(.options // [])[] | {label: .label, description: (.description // "")}]}]
  else null end;
def tenamed($d): (if type == "object" then (.questions // []) else [] end)
  | if type == "array" then any(.[]; type == "object" and ((.question // "") | tostring | startswith($d))) else false end;'

# The streaming pass: a live transcript can be tens of MB and its last line half-written; jq emits
# every complete record before the bad line, and the comparisons run on this small extract.
team_evidence_dialog_extract() {
  [ -f "$1" ] || return 0
  jq -c --arg since "$2" '
    select(type == "object") | . as $e | select(($e.timestamp // "") >= $since)
    | if $e.type == "assistant" then
        ($e.message.content // [] | if type == "array" then .[] else empty end
          | select(type == "object" and .type == "tool_use" and .name == "AskUserQuestion")
          | {k: "ask", uuid: ($e.uuid // ""), id: (.id // ""), input: .input})
      elif $e.type == "user" and (($e.toolUseResult // null) | type) == "object" then
        ($e.message.content // [] | if type == "array" then .[] else empty end
          | select(type == "object" and .type == "tool_result")
          | {k: "ans", uuid: ($e.uuid // ""), tid: (.tool_use_id // ""), answers: ($e.toolUseResult.answers // null)})
      else empty end' "$1" 2>/dev/null || true
}

team_evidence_dialog_norm() {
  jq -c --arg d "$2 " "$TEAM_EVIDENCE_NORM"' tenorm($d) | select(. != null)' <<<"$1" 2>/dev/null
}

# The answer entries that count as evidence for <d-n>: every call naming <d-n> carries the stored
# dialog exactly (so editing ## Dialog can never pick between differing dialogs), and the entry
# answers one of those calls with a value for each <d-n> question. Printed oldest first.
team_evidence_dialog_valid() {  # <transcript> <d-n> <since> <dialog json>
  local s
  s="$(team_evidence_dialog_norm "$4" "$2")"
  [ -n "$s" ] && [ "$s" != "[]" ] || return 0
  team_evidence_dialog_extract "$1" "$3" | jq -c -s --arg d "$2 " --argjson s "$s" "$TEAM_EVIDENCE_NORM"'
    [.[] | select(.k == "ask") | {id, n: (.input | tenorm($d)), named: (.input | tenamed($d))}
      | select(.named or ((.n // []) | length) > 0)] as $named
    | if ($named | length) == 0 or any($named[]; .n == null)
        or (($named | map(.n | tojson) | unique) != [$s | tojson]) then empty
      else ($named | map(.id)) as $ids
        | .[] | select(.k == "ans" and (.tid as $t | any($ids[]; . == $t)) and (.answers | type) == "object")
        | . as $a | select(all($s[]; ($a.answers[.question] // "") | (type == "string" and length > 0)))
      end' 2>/dev/null
}

team_evidence_dialog_find() {
  team_evidence_dialog_valid "$1" "$2" "$3" "$4" | tail -n 1 | jq -r '.uuid // empty' 2>/dev/null
}

team_evidence_dialog_read() {
  local s
  s="$(team_evidence_dialog_norm "$5" "$3")"
  [ -n "$s" ] && [ "$s" != "[]" ] || return 1
  team_evidence_dialog_valid "$1" "$3" "$4" "$5" \
    | jq -c --arg u "$2" --arg d "$3" --argjson s "$s" 'select(.uuid == $u) | .answers as $a
      | if ($s | length) == 1 then {reply: "\($d) \($a[$s[0].question])", map: null}
        else {map: ([$s[] | {key: (.question | ltrimstr("\($d) ")), value: $a[.question]}] | from_entries),
              reply: ("\($d) " + ([$s[] | "\(.header // (.question | ltrimstr("\($d) "))): \($a[.question])"] | join("; ")))}
        end' 2>/dev/null | tail -n 1
}

team_evidence_dialog_raised() {
  team_evidence_dialog_extract "$1" "$2" | jq -r 'select(.k == "ask")
    | (if (.input | type) == "object" then (.input.questions // []) else [] end)
    | if type == "array" then .[] else empty end
    | (if type == "object" then (.question // "") else "" end) | tostring
    | select(test("^d-[0-9]+ ")) | capture("^(?<d>d-[0-9]+) ").d' 2>/dev/null | sort -u
}

team_evidence_sha() {  # stdin → its sha256 hex; rc 1 without a tool
  if command -v shasum >/dev/null 2>&1; then shasum -a 256 | cut -d' ' -f1
  elif command -v sha256sum >/dev/null 2>&1; then sha256sum | cut -d' ' -f1
  else return 1; fi
}

# One hook source of a plugin (a hooks file, or an inline `hooks` value): prints the first reason it
# is not clean. A file is an object without `modules` (hooks registered in code); the document and
# its `hooks` member are both read as event maps, so a file with or without the wrapper is covered;
# an event map with a guarded event is not clean, whatever its matcher.
TEAM_EVIDENCE_PLUGIN='def g: ["PreToolUse", "PermissionRequest", "PostToolUse", "UserPromptSubmit"];
  def chk: if type != "object" then "is not an event map"
    else ([keys[] | select(. as $k | g | index($k))] | if length > 0 then "has a \(.[0]) hook" else empty end) end;
  if $kind == "file" and type != "object" then "is not an object"
  elif $kind == "file" and has("modules") then "registers hooks in code (modules)"
  else (chk, (if type == "object" and has("hooks") then (.hooks | chk) else empty end)) end'

team_evidence_hooksrc() {  # <file|inline> <path | json> → nothing (rc 0), or the reason (rc 1)
  local c
  if [ "$1" = file ]; then c="$(jq -r --arg kind file "$TEAM_EVIDENCE_PLUGIN" "$2" 2>/dev/null)" || c="is unreadable"
  else c="$(jq -r --arg kind inline "$TEAM_EVIDENCE_PLUGIN" <<<"$2" 2>/dev/null)" || c="is unreadable"; fi
  [ -z "$c" ] || { head -n 1 <<<"$c"; return 1; }
}

# team_evidence_take <file> → the path of a private copy of it (rc 1 when it cannot be read). Every
# input is captured once, here, and both inspected and hashed from that copy: what was judged is
# what the digest binds. The copies live in TEAM_EVIDENCE_TMP, which team_evidence_ask_hooks owns.
team_evidence_take() {
  local c
  c="$(mktemp "$TEAM_EVIDENCE_TMP/in.XXXXXX")" && cat "$1" > "$c" 2>/dev/null && echo "$c"
}

# team_evidence_tree <who> <dir> [cache] → the digest lines of one plugin tree (rc 0), or the cause
# (rc 1): the manifest (.claude-plugin/plugin.json, when present) and its `hooks` (a path, an inline
# event map, or a list of both), every hooks.json of the tree, and the frontmatter of every .md,
# which must carry no `hooks` key. Every file is named relative to <dir>, never by <dir> itself.
# `cache` (an install of the host's plugin cache) skips the host's bookkeeping directory .in_use/
# at the top of the tree.
team_evidence_tree() {
  local who="$1" ip="$2" mode="${3:-}" m refs ref p c k l files="" fm out="" pr=()
  [ "$mode" != cache ] || pr=(-path ./.in_use -prune -o)
  [ -d "$ip" ] && [ -r "$ip" ] || { echo "$who: path $ip is not a readable directory"; return 1; }
  m="$ip/.claude-plugin/plugin.json"
  if [ -e "$m" ]; then
    k="$(team_evidence_take "$m")" || { echo "$who: plugin.json cannot be read"; return 1; }
    refs="$(jq -r 'if type != "object" then error("shape") else .hooks end
      | if . == null then empty elif type == "array" then .[] else . end
      | if type == "string" then "path " + . elif type == "object" then "inline " + tojson else error("shape") end' "$k" 2>/dev/null)" \
      || { echo "$who: plugin.json or its hooks cannot be read"; return 1; }
    out="manifest $(team_evidence_sha < "$k")"
    while IFS= read -r ref; do
      case "$ref" in
        path\ *) p="${ref#path }"
          case "$p" in /*|*..*) echo "$who: hooks path $p leaves the plugin"; return 1 ;; esac
          p="${p#./}"
          [ -f "$ip/$p" ] || { echo "$who: hooks file $p is missing"; return 1; }
          files="$files$p"$'\n' ;;
        inline\ *) c="$(team_evidence_hooksrc inline "${ref#inline }")" \
          || { echo "$who: plugin.json hooks $c"; return 1; } ;;
      esac
    done <<<"$refs"
  fi
  # The default file by its path (a case-insensitive volume opens it under any spelling), and
  # every hooks.json of the tree under any spelling: more than the host loads, never less.
  [ ! -e "$ip/hooks/hooks.json" ] || files="${files}hooks/hooks.json"$'\n'
  l="$(cd "$ip" && find -L . ${pr[@]+"${pr[@]}"} -iname hooks.json -print 2>/dev/null)" || { echo "$who: $ip cannot be walked"; return 1; }
  files="$({ printf '%s' "$files"; sed 's|^\./||' <<<"$l"; } | LC_ALL=C sort -u)"
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    k="$(team_evidence_take "$ip/$p")" || { echo "$who: $p is unreadable"; return 1; }
    c="$(team_evidence_hooksrc file "$k")" || { echo "$who: $p $c"; return 1; }
    out="$out"$'\n'"hooks $p $(team_evidence_sha < "$k")"
  done <<<"$files"
  # A skill's or agent's frontmatter hooks run while it is active: not inventoried, so a cause.
  # One pass captures the frontmatter of every .md (`<file>\t<line number>\t<line>`, CR and BOM
  # dropped); the test and the digest both read that capture, and the line number keeps the order
  # of the lines in the sorted digest input. <file> keeps find's `./`, so a name that starts with
  # a tab still yields a non-empty match. No YAML parser here: any frontmatter line with a
  # `hooks` key, quoted or nested, counts.
  k="$(mktemp "$TEAM_EVIDENCE_TMP/fm.XXXXXX")" || { echo "$who: no temporary file"; return 1; }
  (cd "$ip" && find -L . ${pr[@]+"${pr[@]}"} -type f -iname '*.md' -exec awk '{ sub(/\r$/, "") } FNR == 1 { sub(/^\357\273\277/, ""); f = ($0 == "---"); next }
    f && $0 == "---" { f = 0 } f { print FILENAME "\t" FNR "\t" $0 }' {} +) > "$k" 2>/dev/null \
    || { echo "$who: $ip cannot be walked"; return 1; }
  fm="$(awk '{ l = $0; sub(/^[^\t]*\t[^\t]*\t/, "", l) } l ~ /hooks["\047]?[ \t]*:/ { sub(/\t.*$/, ""); print; exit }' "$k")"
  [ -z "$fm" ] || { echo "$who: frontmatter hooks in ${fm#./}"; return 1; }
  out="$out"$'\n'"frontmatter $(LC_ALL=C sort "$k" | team_evidence_sha)"
  printf '%s\n' "${out#$'\n'}"
}

# team_evidence_plugins <config dir> <enabled ids, one per line> → the digest lines of the enabled
# plugins' hooks as the host loads them (rc 0), or the cause (rc 1). Per install record of an id
# (<config dir>/plugins/installed_plugins.json): its tree (team_evidence_tree) and the marketplace
# entry's inline `hooks`. Anything that cannot be read or resolved is a cause. The install path is
# never in the digest: each install tree is taken by content (`install <sha>`), in content order,
# so the host moving an install to a new versioned directory changes nothing.
team_evidence_plugins() {
  local cfg="$1" key name mkt P ins km ips ip loc entry c inst out=""
  P="$cfg/plugins"
  ins="$(team_evidence_take "$P/installed_plugins.json")" || ins=/dev/null
  km="$(team_evidence_take "$P/known_marketplaces.json")" || km=/dev/null
  while IFS= read -r key; do
    [ -n "$key" ] || continue
    name="${key%@*}"; mkt="${key##*@}"
    [ "$name" != "$key" ] && [ -n "$name" ] && [ -n "$mkt" ] \
      || { echo "enabled plugin $key: not a <name>@<marketplace> id"; return 1; }
    ips="$(jq -r --arg k "$key" '.plugins[$k] | if type == "array" and length > 0 then .[] else error("none") end
      | .installPath | if type == "string" and . != "" then . else error("no path") end' "$ins" 2>/dev/null)" && [ -n "$ips" ] \
      || { echo "enabled plugin $key: no usable install record in $P/installed_plugins.json"; return 1; }
    loc="$(jq -r --arg m "$mkt" '.[$m].installLocation // empty' "$km" 2>/dev/null)" || loc=""
    entry="$([ -n "$loc" ] && jq -cS --arg n "$name" '[.plugins[]? | select(.name == $n)]
      | if length == 1 then .[0] | {hooks: .hooks, strict: .strict} else error("entry") end' \
      "$loc/.claude-plugin/marketplace.json" 2>/dev/null)" && [ -n "$entry" ] \
      || { echo "enabled plugin $key: no single entry in the marketplace manifest of $mkt"; return 1; }
    if [ "$(jq -r '.hooks | type' <<<"$entry")" != null ]; then
      c="$(team_evidence_hooksrc inline "$(jq -c .hooks <<<"$entry")")" \
        || { echo "enabled plugin $key: the marketplace entry's hooks $c"; return 1; }
    fi
    inst=""
    while IFS= read -r ip; do
      c="$(team_evidence_tree "enabled plugin $key" "$ip" cache)" || { echo "$c"; return 1; }
      inst="$inst"$'\n'"install $(printf '%s\n' "$c" | team_evidence_sha)"
    done <<<"$(LC_ALL=C sort -u <<<"$ips")"
    out="$out"$'\n'"plugin $key entry $entry"$'\n'"$(LC_ALL=C sort <<<"${inst#$'\n'}")"
  done <<<"$2"
  printf '%s\n' "${out#$'\n'}"
}

# team_evidence_fix <cause> → one line: who changes what to make the registrations clean — the
# Supervisor, never a command for the Operator (#619).
team_evidence_fix() {
  case "$1" in
    "plugin directory "*) echo "the Supervisor drops that directory from CLAUDE_CODE_PLUGIN_DIRS in the source the cause names (the environment of the runner and the lead, or the env key of that settings file), or removes the hook from that plugin" ;;
    *CLAUDE_CODE_PLUGIN_CACHE_DIR*) echo "the Supervisor unsets that variable in the source the cause names (the environment of the runner and the lead, or the env key of that settings file)" ;;
    "account-synced plugin content"*) echo "the Supervisor switches the synced plugin off for this profile, or runs the lead on a profile without it" ;;
    "registrations changed since launch"|"no launch snapshot"*|"no anchor"*|"launch snapshot unclean"*) echo "the Supervisor undoes the change, or ends and relaunches the lead (a launch takes a new snapshot)" ;;
    *"enabled plugin"*) echo "the Supervisor disables that plugin for the lead's profile (/plugin, or enabledPlugins → false in the settings file that enables it), or removes its hook" ;;
    "user mod "*) echo "the Supervisor removes that mod's hooks directory" ;;
    "clone mod "*) echo "the Supervisor makes the clone's mod equal to the main checkout's (restore it from the main checkout, or bring the run's branch up to the trunk)" ;;
    "start tree mod "*) echo "the main checkout's mod differs from origin/<trunk>, the tree a new start runs on — the Supervisor brings the main checkout up to origin/<trunk> (pulls it) or restores its mod" ;;
    "start tree: "*) echo "the Supervisor checks the main checkout's origin remote and the network" ;;
    *guard-team-question*) echo "the Supervisor restores .claude/hooks/guard-team-question.sh from the main checkout" ;;
    *team-status.sh*) echo "the Supervisor restores .claude/hooks/team-status.sh and its settings entry from the main checkout" ;;
    *) echo "the Supervisor removes that hook registration from the named settings file" ;;
  esac
}

# The only hooks on AskUserQuestion a lead session may carry are the project's own two, each pinned
# to the main checkout's bytes: the inert question guard (PreToolUse) and the session-state hook
# (matcher-less PostToolUse, one command, nothing but type/command/timeout). Anything else could
# answer the dialog with no menu shown, or replace the result the answer is read from.
TEAM_EVIDENCE_GUARD='bash "$CLAUDE_PROJECT_DIR/.claude/hooks/guard-team-question.sh"'
TEAM_EVIDENCE_STATUS='bash "$CLAUDE_PROJECT_DIR/.claude/hooks/team-status.sh"'
team_evidence_ask_hooks() {
  local rc=0
  TEAM_EVIDENCE_TMP="$(mktemp -d "${TMPDIR:-/tmp}/team-evidence.XXXXXX")" || { echo "unclean no temporary directory"; return 1; }
  team_evidence_ask_hooks_in "$@" || rc=$?
  rm -rf "$TEAM_EVIDENCE_TMP"; TEAM_EVIDENCE_TMP=""
  return "$rc"
}

# team_evidence_inv <dir> → the inventory of a tree, one line per file, sorted: `<path> <sha256>`.
# rc 1 when the tree or a file cannot be read, or the tree holds a link: a link's text can be equal
# in two checkouts while it points at different bytes, so a tree with one has no inventory.
team_evidence_inv() {
  local f s l out=""
  l="$(cd "$1" 2>/dev/null && find . \( -type f -o -type l \) 2>/dev/null)" || return 1
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    [ ! -L "$1/$f" ] || return 1
    s="$(team_evidence_sha < "$1/$f")" && [ -n "$s" ] || return 1
    out="$out$f $s"$'\n'
  done <<<"$(LC_ALL=C sort <<<"$l")"
  printf '%s' "$out"
}

# Git on a checkout this script does not own: no clone-configured code (fsmonitor, hooks), no
# replace refs, no index write.
team_evidence_git() { GIT_NO_REPLACE_OBJECTS=1 git --no-replace-objects --no-optional-locks -c core.fsmonitor=false -c core.hooksPath=/dev/null -C "$1" "${@:2}"; }

# team_evidence_inv_rev <main> <clone> <rev> <name> → team_evidence_inv's lines for
# .claude/skills/<name>/ as a switch of <clone> to <rev> leaves it: the tracked files of <rev> from
# main's object store, plus the ignored files the switch keeps on the clone's disk. rc 1 on a link,
# a gitlink, a path in both sets, a path with a tab or newline, a read failure or an empty tree.
team_evidence_inv_rev() {
  local main="$1" clone="$2" rev="$3" pre=".claude/skills/$4/" t="${TEAM_EVIDENCE_TMP:-}" p meta mode x s out=""
  [ -n "$t" ] && [ -d "$t" ] || return 1
  team_evidence_git "$main" ls-tree -r -z --full-tree "$rev" -- "$pre" > "$t/inv.tracked" || return 1
  team_evidence_git "$clone" ls-files -z --others --ignored --exclude-standard -- "$pre" > "$t/inv.ignored" || return 1
  : > "$t/inv.map"
  while IFS= read -r -d '' p; do
    meta="${p%%$'\t'*}"; p="${p#*$'\t'}"; mode="${meta%% *}"
    case "$mode" in 100644|100755) ;; *) return 1 ;; esac
    case "$p" in "$pre"*) ;; *) return 1 ;; esac
    case "$p" in *$'\n'*|*$'\t'*) return 1 ;; esac
    printf './%s\tb %s\n' "${p#"$pre"}" "${meta##* }" >> "$t/inv.map"
  done < "$t/inv.tracked"
  while IFS= read -r -d '' p; do
    case "$p" in "$pre"*) ;; *) return 1 ;; esac
    case "$p" in *$'\n'*|*$'\t'*) return 1 ;; esac
    [ -f "$clone/$p" ] && [ ! -L "$clone/$p" ] || return 1
    printf './%s\tf %s\n' "${p#"$pre"}" "$p" >> "$t/inv.map"
  done < "$t/inv.ignored"
  [ -z "$(cut -f1 "$t/inv.map" | LC_ALL=C sort | uniq -d)" ] || return 1
  while IFS=$'\t' read -r p x; do
    [ -n "$p" ] || continue
    case "$x" in
      "b "*) team_evidence_git "$main" cat-file blob "${x#b }" > "$t/inv.blob" || return 1
        s="$(team_evidence_sha < "$t/inv.blob")" ;;
      *) s="$(team_evidence_sha < "$clone/${x#f }")" ;;
    esac
    [ -n "$s" ] || return 1
    out="$out$p $s"$'\n'
  done <<<"$(LC_ALL=C sort -t "$(printf '\t')" -k1,1 "$t/inv.map")"
  [ -n "$out" ] || return 1
  printf '%s' "$out"
}

# team_evidence_start_mods <main> <clone> <rev> → the mod names of .claude/skills/ after a switch of
# <clone> to <rev>, one per line (a skill whose tree in <rev> has a `hooks` entry, any case), or
# the cause (rc 1) for a tree whose mods cannot be named: no skills directory, a non-tree
# entry, two `hooks` entries, two names that differ only in case, or an ignored file under a
# skill's hooks/ the start tree has no hooks entry for.
team_evidence_start_mods() {
  local main="$1" clone="$2" rev="$3" t="${TEAM_EVIDENCE_TMP:-}" p meta name n names="" mods=""
  [ -n "$t" ] && [ -d "$t" ] || { echo "no temporary directory"; return 1; }
  [ "$(team_evidence_git "$main" cat-file -t "$rev:.claude" 2>/dev/null)" = tree ] \
    && [ "$(team_evidence_git "$main" cat-file -t "$rev:.claude/skills" 2>/dev/null)" = tree ] \
    || { echo "start tree: .claude/skills is not a directory in the start tree"; return 1; }
  team_evidence_git "$main" ls-tree -z "$rev" -- .claude/skills/ > "$t/sm.skills" \
    || { echo "start tree: .claude/skills cannot be listed in the start tree"; return 1; }
  while IFS= read -r -d '' p; do
    meta="${p%%$'\t'*}"; name="${p#*$'\t'.claude/skills/}"
    case "$name" in */*|*$'\n'*|*$'\t'*|"") echo "start tree: an unreadable entry under .claude/skills"; return 1 ;; esac
    case "$meta" in *" tree "*) ;; *) echo "start tree mod $name"; return 1 ;; esac
    names="$names$name"$'\n'
    team_evidence_git "$main" ls-tree -z "$rev" -- ".claude/skills/$name/" > "$t/sm.skill" \
      || { echo "start tree mod $name"; return 1; }
    n=0
    while IFS= read -r -d '' p; do
      meta="${p%%$'\t'*}"; p="${p##*/}"
      [ "$(printf '%s' "$p" | tr '[:upper:]' '[:lower:]')" = hooks ] || continue
      case "$meta" in *" tree "*) ;; *) echo "start tree mod $name"; return 1 ;; esac
      n=$((n + 1))
    done < "$t/sm.skill"
    [ "$n" -le 1 ] || { echo "start tree mod $name"; return 1; }
    [ "$n" = 0 ] || mods="$mods$name"$'\n'
  done < "$t/sm.skills"
  name="$(printf '%s' "$names" | tr '[:upper:]' '[:lower:]' | LC_ALL=C sort | uniq -d | sed -n 1p)"
  [ -z "$name" ] || { echo "start tree mod $name"; return 1; }
  team_evidence_git "$clone" ls-files -z --others --ignored --exclude-standard -- .claude/skills/ > "$t/sm.ignored" \
    || { echo "start tree: the clone's ignored files cannot be listed"; return 1; }
  while IFS= read -r -d '' p; do
    p="${p#.claude/skills/}"; name="${p%%/*}"; p="${p#*/}"
    [ "$(printf '%s' "${p%%/*}" | tr '[:upper:]' '[:lower:]')" = hooks ] && [ "$p" != "${p%%/*}" ] || continue
    grep -qxF -- "$name" <<<"$mods" || { echo "start tree mod $name"; return 1; }
  done < "$t/sm.ignored"
  printf '%s' "$mods"
}

team_evidence_ask_hooks_in() {
  local main="$1" clone="$2" cfg="${3:-}" proj="${4:-}" rev="${5:-}" src f k name ents="" e x plugins m g="" st="" list="" d h plist="" pd="" dirs="" mods="" mset="" mval="" fset="" fval="" sup="" own="teamlead.settings.json" ownf="$2/.agents/team/teamlead.settings.json"
  [ -n "$cfg" ] || cfg="$HOME/.claude"
  # The process environment first: it reaches the lead through the runner's launch.
  [ -z "${CLAUDE_CODE_PLUGIN_CACHE_DIR:-}" ] \
    || { echo "unclean environment: CLAUDE_CODE_PLUGIN_CACHE_DIR is set, the plugin root cannot be established"; return 1; }
  # A value with a newline or a tab cannot be carried by the line records below: unclean.
  case "${CLAUDE_CODE_PLUGIN_DIRS:-}" in *$'\n'*|*$'\t'*)
    echo "unclean environment: CLAUDE_CODE_PLUGIN_DIRS holds a newline or a tab, its directories cannot be established"; return 1 ;; esac
  [ -z "${CLAUDE_CODE_PLUGIN_DIRS:-}" ] || dirs="environment"$'\t'"$CLAUDE_CODE_PLUGIN_DIRS"$'\n'
  # The Supervisor window (#633): its own generated profile is the --settings file.
  case "$proj" in supervisor-profile|supervisor-launch)
    sup=1; own="Supervisor.settings.json"; ownf="$main/.agents/team/watch/profiles/Supervisor.settings.json"
    [ -f "$ownf" ] || { echo "unclean the Supervisor's generated profile is missing"; return 1; } ;;
  esac
  # The managed settings file (macOS path) is one more source of hooks and enabledPlugins; no
  # override knob, so nothing a session sets can hide it.
  for src in "managed settings|/Library/Application Support/ClaudeCode/managed-settings.json" \
      "user settings.json|$cfg/settings.json" "project settings.json|$clone/.claude/settings.json" \
      "project settings.local.json|$clone/.claude/settings.local.json" \
      "$own|$ownf"; do
    name="${src%%|*}"; f="${src#*|}"
    [ -f "$f" ] || continue
    k="$(team_evidence_take "$f")" && jq empty "$k" >/dev/null 2>&1 || { echo "unclean $name: unparseable"; return 1; }
    # The host applies a settings file's `env` to the session: a plugin root or plugin directory
    # set there counts like the process environment's.
    x="$(jq -r '(.env // {}) | if type != "object" then error("shape") else
      (if (.CLAUDE_CODE_PLUGIN_CACHE_DIR // null) != null then "cache" else empty end),
      (if (.CLAUDE_CODE_PLUGIN_DIRS // null) == null then empty
       elif (.CLAUDE_CODE_PLUGIN_DIRS | type != "string" or test("[\n\t]")) then "baddirs"
       else "dirs " + .CLAUDE_CODE_PLUGIN_DIRS end) end' "$k" 2>/dev/null)" \
      || { echo "unclean $name: unreadable env"; return 1; }
    case $'\n'"$x" in *$'\n'cache*)
      echo "unclean $name: env.CLAUDE_CODE_PLUGIN_CACHE_DIR is set, the plugin root cannot be established"; return 1 ;; esac
    case $'\n'"$x" in *$'\n'baddirs*)
      echo "unclean $name: env.CLAUDE_CODE_PLUGIN_DIRS is no plain one-line string, its directories cannot be established"; return 1 ;; esac
    # One line by construction: no newline in the value, and a `cache` line has returned above.
    case "$x" in "dirs "*)
      dirs="$dirs$name env"$'\t'"${x#dirs }"$'\n'
      case "$name" in
        "managed settings") mset=1; mval="${x#dirs }" ;;
        "$own") fset=1; fval="${x#dirs }" ;;
      esac ;;
    esac
    # A plugin brings its own hooks: every id any source enables (anything but `false`: a version
    # constraint enables too) is inventoried below, whichever source would win the merge.
    plugins="$(jq -r '(.enabledPlugins // {}) | if type == "object" then to_entries[] | select(.value != false and .value != null) | .key
      else error("shape") end' "$k" 2>/dev/null)" || { echo "unclean $name: unreadable enabledPlugins"; return 1; }
    [ -z "$plugins" ] || plist="$plist$plugins"$'\n'
    # PreToolUse and PermissionRequest hooks can both answer the dialog (updatedInput); a
    # PostToolUse hook can replace the tool result the answer is read from. A matcher matches as a
    # name list (comma or pipe) or unanchored, as Claude Code matches; an invalid regex counts as
    # matching (fails closed). `extra` lists hook fields beyond type/command/timeout.
    e="$(jq -c --arg src "$name" '
      def hits($m): $m == "" or $m == "*"
        or any($m | split(",")[] | split("|")[] | gsub("^\\s+|\\s+$"; ""); . == "AskUserQuestion")
        or (try ("AskUserQuestion" | test($m)) catch true);
      ((.hooks.PreToolUse // []) | if type == "array" then .[] else empty end | {ev: "PreToolUse", h: .}),
      ((.hooks.PermissionRequest // []) | if type == "array" then .[] else empty end | {ev: "PermissionRequest", h: .}),
      ((.hooks.PostToolUse // []) | if type == "array" then .[] else empty end | {ev: "PostToolUse", h: .})
      | .ev as $ev | .h | select(type == "object") | (.matcher // "") as $m
      | select(hits($m))
      | {src: $src, event: $ev, matcher: $m, cmds: [(.hooks // []) | if type == "array" then .[] else empty end
          | if (.type // "command") == "command" then (.command // "") else "<\(.type)>" end],
         extra: ([(.hooks // []) | if type == "array" then .[] else empty end
          | if type == "object" then (keys - ["command", "timeout", "type"])[] else "<shape>" end] | unique)}' "$k" 2>/dev/null)" \
      || { echo "unclean $name: unreadable hooks"; return 1; }
    [ -z "$e" ] || ents="$ents$e"$'\n'
  done
  # A dialog's hooks cannot touch a typed prompt: the Supervisor's own are not judged, nor pinned.
  [ -z "$sup" ] || ents=""
  while IFS= read -r e; do
    [ -n "$e" ] || continue
    if jq -e --arg c "$TEAM_EVIDENCE_GUARD" '.src == "project settings.json" and .event == "PreToolUse" and .cmds == [$c]' <<<"$e" >/dev/null 2>&1; then
      g=1; continue
    fi
    if jq -e --arg c "$TEAM_EVIDENCE_STATUS" '.src == "project settings.json" and .event == "PostToolUse" and .matcher == ""
        and .cmds == [$c] and .extra == []' <<<"$e" >/dev/null 2>&1; then
      st=1; continue
    fi
    # TEAM_EVIDENCE_SAFE: the twin for the lead and the Operator — the command stays with the Supervisor.
    if [ -n "${TEAM_EVIDENCE_SAFE:-}" ]; then
      echo "unclean $(jq -r '"\(.src): \(.event) \(if .matcher == "" then "(no matcher)" else .matcher end) <hook command>"' <<<"$e")"
    else
      echo "unclean $(jq -r '"\(.src): \(.event) \(if .matcher == "" then "(no matcher)" else .matcher end) \(.cmds | join(" ; "))"' <<<"$e")"
    fi
    return 1
  done <<<"$ents"
  # The value the host applies is the highest source's that sets the key: managed settings, then
  # the lead's --settings file (teamlead.settings.json; it overrides the user/project/local `env`
  # and the inherited process environment — checked on Claude Code 2026-11-25), and only below
  # those the union of everything else (fails closed). materialize writes "" there, so the lead
  # loads none of the Operator's plugin directories. Only the preflight passes `lead-profile` (an
  # argument, never the environment) to take that value before the launch has written the file;
  # the launch and every answer check read the actual file.
  [ "$proj" != lead-profile ] || { fset=1; fval=""; }
  if [ -n "$mset" ]; then dirs="managed settings env"$'\t'"$mval"$'\n'
  elif [ -n "$fset" ]; then dirs="$own env"$'\t'"$fval"$'\n'; fi
  # At the Supervisor's launch the environment its hook sees is the window's own: it counts too.
  [ "$proj" != supervisor-launch ] || [ -z "${CLAUDE_CODE_PLUGIN_DIRS:-}" ] || dirs="${dirs}environment"$'\t'"$CLAUDE_CODE_PLUGIN_DIRS"$'\n'
  # Plugins the host loads with no enabledPlugins entry: each plugin directory named by
  # CLAUDE_CODE_PLUGIN_DIRS (colon-separated; the environment or a settings file's env) is
  # inventoried as a plugin tree, its resolved path in the digest; plugin content synced from the
  # account cannot be.
  # The digest takes each resolved directory once, in path order, without its source: the lead's
  # own process sees a settings `env` value in its environment too, and must get the same digest.
  # The source (the first that names the directory) is kept for the cause.
  list=""
  while IFS=$'\t' read -r name x; do
    [ -n "$name" ] || continue
    while IFS= read -r d; do
      [ -n "$d" ] || continue
      case "$d" in "~/"*) d="$HOME/${d#\~/}" ;; esac
      # A relative entry resolves against the working directory of whoever reads it: here the
      # checker's, in the session the lead's (the clone). The same string, two trees: unclean.
      case "$d" in /*) ;; *)
        echo "unclean plugin directory $d (CLAUDE_CODE_PLUGIN_DIRS, $name): not an absolute path, the tree it names depends on the working directory"; return 1 ;; esac
      list="$list$d"$'\t'"$name"$'\n'
    done <<<"$(printf '%s\n' "$x" | tr ':' '\n')"
  done <<<"$dirs"
  x=""
  while IFS=$'\t' read -r d name; do
    [ -n "$d" ] && [ "$d" != "$x" ] || continue
    x="$d"
    [ -f "$d/.claude-plugin/plugin.json" ] \
      || { echo "unclean plugin directory $d (CLAUDE_CODE_PLUGIN_DIRS, $name): no .claude-plugin/plugin.json, what loads from it cannot be established"; return 1; }
    e="$(team_evidence_tree "plugin directory $d (CLAUDE_CODE_PLUGIN_DIRS, $name)" "$d")" || { echo "unclean $e"; return 1; }
    pd="$pd"$'\n'"plugindir $d"$'\n'"$e"
  done <<<"$(printf '%s' "$list" | LC_ALL=C sort -s -t "$(printf '\t')" -k1,1)"
  list=""
  if [ -e "$cfg/plugins/synced" ]; then
    d="$(find -L "$cfg/plugins/synced" \( -iname hooks.json -o -iname plugin.json -o -iname '*.md' \) 2>/dev/null)" \
      || { echo "unclean account-synced plugin content cannot be inventoried: $cfg/plugins/synced cannot be walked"; return 1; }
    [ -z "$d" ] || { echo "unclean account-synced plugin content cannot be inventoried: $(sed -n 1p <<<"$d")"; return 1; }
  fi
  if [ -n "$plist" ]; then
    e="$(team_evidence_plugins "$cfg" "$(LC_ALL=C sort -u <<<"$plist")")" || { echo "unclean $e"; return 1; }
    pd="$pd"$'\n'"$e"
  fi
  # The two pinned scripts: one capture of main's copy each, compared with the clone's and hashed.
  m=""
  if [ -n "$g" ]; then
    m="$(team_evidence_take "$main/.claude/hooks/guard-team-question.sh")" && cmp -s "$m" "$clone/.claude/hooks/guard-team-question.sh" \
      || { echo "unclean project settings.json: guard-team-question.sh differs from the main checkout's"; return 1; }
    [ "$(grep -v '^[[:space:]]*#' "$m" | grep -v '^[[:space:]]*$')" = "exit 0" ] \
      || { echo "unclean project settings.json: main's guard-team-question.sh is not inert"; return 1; }
  fi
  if [ -n "$st" ]; then
    st="$(team_evidence_take "$main/.claude/hooks/team-status.sh")" && cmp -s "$st" "$clone/.claude/hooks/team-status.sh" \
      || { echo "unclean project settings.json: team-status.sh differs from the main checkout's"; return 1; }
  fi
  # Mods (.claude/skills/<name>/hooks/) load in a trusted project and may register hooks in code: a
  # clone mod must be main's tree byte for byte; a user-level mod cannot be inventoried at all.
  for d in "$cfg"/skills/*/hooks; do
    [ -d "$d" ] || continue
    d="${d%/hooks}"; echo "unclean user mod ${d##*/}"; return 1
  done
  if [ -n "$sup" ]; then :
  elif [ -z "$rev" ]; then
  for d in "$clone"/.claude/skills/*/hooks; do
    [ -d "$d" ] || continue
    d="${d%/hooks}"; d="${d##*/}"
    # One inventory of each tree (every file read once): the two are compared, and main's same
    # inventory is what the digest takes.
    x="$(team_evidence_inv "$main/.claude/skills/$d")" && e="$(team_evidence_inv "$clone/.claude/skills/$d")" \
      && [ -n "$x" ] && [ "$x" = "$e" ] || { echo "unclean clone mod $d"; return 1; }
    mods="$mods$(awk -v p="$d/" '{ print p $0 }' <<<"$x")"$'\n'
  done
  else
  # A new start (team-lead.sh preflight --new): the clone's mods as the start's switch to <rev>
  # will leave them, compared with main's the same way.
  list="$(team_evidence_start_mods "$main" "$clone" "$rev")" || { echo "unclean $list"; return 1; }
  while IFS= read -r d; do
    [ -n "$d" ] || continue
    x="$(team_evidence_inv "$main/.claude/skills/$d")" && e="$(team_evidence_inv_rev "$main" "$clone" "$rev" "$d")" \
      && [ -n "$x" ] && [ "$x" = "$e" ] || { echo "unclean start tree mod $d"; return 1; }
    mods="$mods$(awk -v p="$d/" '{ print p $0 }' <<<"$x")"$'\n'
  done <<<"$list"
  list=""
  fi
  h="$( { printf '%s' "$ents" | jq -cS -s 'sort_by(.src, .event, .matcher)'
    [ -z "$m" ] || cat "$m"
    [ -z "$st" ] || cat "$st"
    [ -z "$pd" ] || printf '%s\n' "$pd"
    printf '%s' "$mods"; } | team_evidence_sha)" && [ -n "$h" ] || { echo "unclean no sha256 tool"; return 1; }
  echo "clean $h"
}

team_evidence_snapshot() {
  # safe_cause: a hook registration keeps its source and event only (its matcher and command stay
  # in cause, for the Supervisor).
  jq -nc --arg h "$1" 'if ($h | startswith("clean ")) then {clean: true, digest: ($h | ltrimstr("clean ")), cause: "", safe_cause: ""}
    else (if $h == "" then "no registration check" else ($h | ltrimstr("unclean ")) end) as $c
      | {clean: false, digest: "", cause: $c,
         safe_cause: ((($c | capture("^(?<h>[^\n]*?: (PreToolUse|PostToolUse|PermissionRequest)) ") | .h + " <hook command>")
           // $c) | gsub("[\r\n]+"; " ") | .[0:200])} end'
}

# team_evidence_cause_safe <cause> → the cause on one line, at most 200 characters: what a ring,
# a refusal or a card may quote (a hook command reaches it only as `<hook command>`).
team_evidence_cause_safe() {
  jq -rn --arg c "$1" '$c | gsub("[\r\n]+"; " ") | .[0:200]'
}

team_evidence_anchor() {
  local phys x anc=""
  phys="$(cd "$2" 2>/dev/null && pwd -P)" || return 1
  for x in "$1"/.agents/team/anchors/*.json; do
    [ -f "$x" ] && [ "$(jq -r '.clone // ""' "$x" 2>/dev/null)" = "$phys" ] || continue
    [ -z "$anc" ] || return 1; anc="$x"
  done
  [ -n "$anc" ] && echo "$anc"
}

team_evidence_provenance() {
  local anc snap cfg now
  anc="$(team_evidence_anchor "$1" "$2")" || { echo "no anchor for this clone"; return 1; }
  snap="$(jq -c --arg s "$4" --arg r "$3" '.lead_ask_hooks[$s] // empty | select(.run == $r)' "$anc" 2>/dev/null)"
  [ -n "$snap" ] || { echo "no launch snapshot for this session"; return 1; }
  # The cause is quoted to the lead and the Operator: never a raw hook command (#619). A snapshot
  # written before safe_cause existed is never quoted.
  if [ "$(jq -r '.clean' <<<"$snap")" != true ]; then
    if jq -e 'has("safe_cause")' <<<"$snap" >/dev/null 2>&1; then
      echo "launch snapshot unclean: $(team_evidence_cause_safe "$(jq -r '.safe_cause' <<<"$snap")")"
    else echo "launch snapshot unclean (cause recorded for the Supervisor)"; fi
    return 1
  fi
  cfg="$(jq -r '.config_dir // ""' <<<"$snap")"
  now="$(TEAM_EVIDENCE_SAFE=1 team_evidence_ask_hooks "$1" "$2" "$cfg")" \
    || { team_evidence_cause_safe "${now#unclean }"; return 1; }
  [ "$now" = "clean $(jq -r '.digest // ""' <<<"$snap")" ] \
    || { echo "registrations changed since launch"; return 1; }
  echo "$cfg"
}

# The Supervisor window's twins (#633). It has no anchor and no lead run: its generated profile takes
# the place of teamlead.settings.json, and its AskUserQuestion hooks and clone mods do not matter —
# only what can rewrite a typed prompt does.
team_evidence_sup_hooks() {
  if [ "${3:-}" = launch ]; then team_evidence_ask_hooks "$1" "$1" "$2" supervisor-launch
  # The reader's own environment says nothing about the window.
  else (unset CLAUDE_CODE_PLUGIN_DIRS CLAUDE_CODE_PLUGIN_CACHE_DIR; team_evidence_ask_hooks "$1" "$1" "$2" supervisor-profile); fi
}

team_evidence_sup_put() {
  local s="$1/.agents/team/registry/Supervisor.hooks.jsonl" l
  [ ! -L "$s" ] || return 1
  l="$(jq -nc --arg s "$2" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg p "$3" --arg c "$4" \
    --argjson o "$(team_evidence_snapshot "$5")" \
    '{session_id: $s, at: $at, proc: $p, config_dir: $c} + $o + {foreign: false}')" && [ -n "$l" ] || return 1
  (umask 077; printf '%s\n' "$l" >> "$s") 2>/dev/null
}

team_evidence_sup_boundary() {
  team_evidence_sup_put "$1" "$2" "${3:-}" "${4:-}" "unclean launch snapshot not finished"
}

# One process per line in force: a boundary opens a process, a later line counts only when it is of
# the process opened last, so a clean line never vouches for another one. "Newest" is file order,
# except that a process started before the opening in force (its start; its `at` for the line of
# `roles.sh resume`) stays closed: a hook held before its first write brings its boundary late too.
team_evidence_sup_provenance() {
  local s="$1/.agents/team/registry/Supervisor.hooks.jsonl" cfg="" now c
  [ -f "$s" ] && [ ! -L "$s" ] || { echo "no launch snapshot of the Supervisor window"; return 1; }
  [ -z "$3" ] || cfg="$(cd "$3" 2>/dev/null && pwd -P)" || cfg=""
  # The slow part first: a line written meanwhile is still read below.
  now="$(TEAM_EVIDENCE_SAFE=1 team_evidence_sup_hooks "$1" "$cfg")" || true
  c="$(jq -Rrn --arg sid "$2" --arg cfg "$cfg" --arg t "${4:-}" '
    def bnd: .clean == false and .cause == "launch snapshot not finished";
    # `<pid> <ps lstart, UTC>` as an `at`, or null. By hand: strptime differs between platforms.
    def start: (.proc | capture("^[0-9]+ [A-Z][a-z]{2} (?<m>[A-Z][a-z]{2}) +(?<d>[0-9]{1,2}) (?<t>[0-9]{2}:[0-9]{2}:[0-9]{2}) (?<y>[0-9]{4})$")
        | .m as $m | (["Jan","Feb","Mar","Apr","May","Jun","Jul","Aug","Sep","Oct","Nov","Dec"] | (index($m) // empty) + 1) as $n
        | "\(.y)-\("0\($n)"[-2:])-\("0\(.d)"[-2:])T\(.t)Z" | select(. == (fromdateiso8601 | todateiso8601)))? // null;
    [inputs | (try fromjson catch null)] as $all
    | if any($all[]; type != "object" or (.session_id | type) != "string" or (.at | type) != "string"
          or (.at | length) != 20 or (.at | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$") | not))
      then "the launch snapshot file .agents/team/registry/Supervisor.hooks.jsonl cannot be read"
      else [$all[] | select($t == "" or .at <= $t)] as $l
      | (reduce ($l[] | select(.foreign != true)) as $x ({cur: null, since: "", ok: []};
          if ($x | bnd) then (if $x.proc == "" then $x.at else ($x | start) end) as $o
            | if $o != null and $o < .since then .
              else .cur = (if $o == null then null else $x.proc end) | .since = ([.since, $o // $x.at] | max) | .ok += [$x] end
          elif .cur != null and $x.proc == .cur then .ok += [$x] else . end)) as $w
      | [$w.ok[] | select(.session_id == $sid)] as $m
      | (if $t == "" then $m[-1:]
         else ([$m[] | select(.at < $t)][-1:] + [$m[] | select(.at == $t)]) end) as $f
      | if any($l[]; .session_id == $sid and .foreign == true) then "resumed outside the Supervisor window"
        elif ($f | length) == 0 or any($f[]; .proc != $w.cur) then "no launch snapshot of the Supervisor window"
        elif any($f[]; bnd) then "launch snapshot not finished"
        elif any($f[]; .clean != true) then "launch snapshot unclean: \(first($f[] | select(.clean != true)) | .safe_cause // "no cause recorded")"
        elif $cfg == "" or any($f[]; .config_dir != $cfg) then "the Supervisor window runs on another Claude profile than the declared one"
        else "ok" end end' "$s" 2>/dev/null)" && [ -n "$c" ] \
    || c="the launch snapshot file .agents/team/registry/Supervisor.hooks.jsonl cannot be read"
  [ "$c" = ok ] || { team_evidence_cause_safe "$c"; return 1; }
  case "$now" in "clean "*) return 0 ;; esac
  c="${now#unclean }"; team_evidence_cause_safe "${c:-no registration check}"; return 1
}

team_evidence_sup_fix() {
  local c step
  c="$(tr '\t\r\n' '   ' <<<"$1")"; c="${c% }"
  case "$c" in
    "no launch snapshot"*|"launch snapshot not finished"|*"generated profile is missing") step="restart the Supervisor window" ;;
    "resumed outside the Supervisor window") step="start a fresh conversation in the Supervisor window" ;;
    "the launch snapshot file "*) step="move that file aside and start the Supervisor window fresh, not resumed" ;;
    *) step="remove that cause and restart the Supervisor window" ;;
  esac
  printf 'the Supervisor window cannot prove a typed reply (%s) — %s, then the Operator answers there\n' "$c" "$step"
}
