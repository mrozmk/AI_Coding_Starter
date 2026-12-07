#!/usr/bin/env bash
# Record validation for team-run.sh (moved out to keep the runner under 500 lines).
# Sourced from the main checkout; uses the runner's globals (TD, BRANCH, LINE, RUN, MODE) and
# helpers (rec, artifact, accepted_record, run_ref, round_field, cancel_exit). Contract: .agents/reference/team-mode.md
# Bash 3.2 compatible (macOS /bin/bash): no mapfile, no associative arrays.

# REJECT_WHY keeps the reason for reject_record (team-run-stop.sh), which hands it to the stage.
fail() { REJECT_WHY="$*"; echo "validation failed: $*" >&2; return 1; }

check_common() {
  local r="$1"
  [ -f "$TD/session.json" ] || fail "no session.json — record has no launched attempt" || return 1
  [ "$(rec "$r" run)" = "$(session_json run)" ] && [ "$(rec "$r" role)" = "$(session_json role)" ] \
    && [ "$(rec "$r" attempt)" = "$(session_json attempt)" ] \
    && [ "$(jq -r '.round // 1' "$r")" = "$(jq -r '.round // 1' "$TD/session.json")" ] \
    || fail "record is not for the launched run/round/role/attempt" || return 1
  [ "$(rec "$r" input_rev)" = "$(session_json input_rev)" ] || fail "input_rev differs from session.json" || return 1
  [ "$(git rev-parse --abbrev-ref HEAD)" = "$BRANCH" ] || fail "clone is not on $BRANCH" || return 1
  [ "$(rec "$r" output_rev)" = "$(git rev-parse HEAD)" ] || fail "output_rev is not the clone HEAD" || return 1
  [ -z "$(git status --porcelain)" ] || fail "working tree is not clean"
}

check_planner() {
  local r="$1" rev a specs=0 plans=0 plan=""
  rev="$(rec "$r" output_rev)"
  for a in $(rec "$r" artifacts | tr ',' ' '); do
    [ "$(git cat-file -t "$rev:$a" 2>/dev/null)" = blob ] || fail "artifact $a not in $rev" || return 1
    case "$a" in
      .agents/specs/*.md) specs=$((specs + 1)) ;;
      .agents/plans/active/*.md) plans=$((plans + 1)); plan="$a" ;;
    esac
  done
  [ "$specs" -ge 1 ] || [ "$MODE" = quick ] || fail "no spec (.agents/specs/*.md) among the artifacts" || return 1
  [ "$plans" -ge 1 ] || fail "no plan (.agents/plans/active/*.md) among the artifacts" || return 1
  if [ "$plans" -gt 1 ] || [ -n "$(git show "$rev:$plan" | grep '^## Execution Plan')" ]; then
    fail "team handoff needs one standalone plan — resolve the split with the developer in the planner session"
  fi
}

# The host lags a push: right after it the PR can still show the old commit, and a host that merges
# itself (merge mode host) computes its merge asynchronously. The wait decides on plain reads, the
# verdict on ONE final read (`state --identity`): every judgment below reads that single response.
# Every intermediate check ends in `|| fail … || return 1`: `fail` only returns 1, and
# validate_record runs inside an AND/OR list (team-run.sh), so errexit is OFF here — without the
# `return 1` a later passing check would turn this refusal back into a success.
check_pr() {
  local pr="$1" rev="$2" draft="$3" f mm j src ms rc waited=0
  f="$(TEAM_PR_PROFILE_ROOT="$root" bash "$root/.claude/lib/team-pr.sh" facts)" \
    || fail "cannot read the PR provider facts" || return 1
  mm="$(jq -r '.merge_mode' <<<"$f")"
  # closed (Bitbucket until #496) closes the merge only — a run's PR records are judged like push.
  case "$mm" in push|host) ;; closed) mm=push ;; *) fail "unknown merge mode '$mm'" || return 1 ;; esac
  while :; do
    team_cancelled && cancel_exit
    rc=0; j="$(TEAM_PR_PROFILE_ROOT="$root" bash "$root/.claude/lib/team-pr.sh" state "$pr")" || rc=$?
    if [ "$rc" != 0 ]; then
      # host: exit 2 is the coordinate failure, its error already printed by the adapter.
      [ "$mm" != host ] || [ "$rc" != 2 ] || return 1
      if [ "$mm" = push ]; then fail "team-pr.sh state $pr failed" || return 1
      else fail "az repos pr show $pr failed" || return 1; fi
    fi
    src="$(jq -r '.source_sha // ""' <<<"$j")"
    if { [ "$src" != "$rev" ] || [ "$(jq -r '.host_merge.settled' <<<"$j")" = false ]; } \
      && [ "$waited" -lt "$ADO_WAIT" ]; then
      sleep "$ADO_POLL"; waited=$((waited + ADO_POLL)); continue
    fi
    break
  done
  rc=0
  j="$(TEAM_PR_PROFILE_ROOT="$root" bash "$root/.claude/lib/team-pr.sh" state "$pr" --identity "$BRANCH" "$LINE")" \
    || rc=$?
  if [ "$rc" != 0 ]; then
    # push: every failure of the judged read is the identity text, as the separate identity call was.
    if [ "$mm" = push ] || [ "$rc" = 3 ]; then fail "PR identity mismatch (#$pr)" || return 1; fi
    [ "$rc" != 2 ] || return 1
    fail "az repos pr show $pr failed" || return 1
  fi
  [ "$(jq -r '.draft' <<<"$j")" = "$draft" ] || fail "PR #$pr isDraft is not $draft" || return 1
  src="$(jq -r '.source_sha // ""' <<<"$j")"
  if [ "$mm" = push ]; then
    [ "$src" = "$rev" ] || fail "PR #$pr head $src is not $rev"
  else
    ms="$(jq -r '.host_merge.status' <<<"$j")"
    [ "$src" = "$rev" ] || fail "PR #$pr lastMergeSourceCommit $src is not $rev (mergeStatus $ms)"
  fi
}

check_pushed() {
  local tip
  tip="$(git ls-remote origin "refs/heads/$BRANCH" | cut -f1)"
  [ "$tip" = "$1" ] || fail "origin $BRANCH is '${tip:-absent}', not $1"
}

check_qa_report() {
  local f="$1" r="$2" g line val out
  [ -f "$f" ] || fail "qa report $f missing" || return 1
  grep -qxF "run: $(rec "$r" run)" "$f" && grep -qxF "attempt: $(rec "$r" attempt)" "$f" \
    && grep -qxF "output_rev: $(rec "$r" output_rev)" "$f" || fail "qa report header does not match the record" || return 1
  grep -Eqx 'Verdict: (ready|ready-with-warnings)' "$f" || fail "qa report Verdict must be ready or ready-with-warnings" || return 1
  for g in code design cross-model final-build; do
    line="$(grep -m1 "^Gate $g: " "$f")" || fail "qa report missing Gate $g" || return 1
    val="${line#Gate $g: }"; out="${val%% *}"
    case "$out" in
      passed|warn) ;;
      skipped|substituted|not-verified) case "$val" in "$out — "?*) ;; *) fail "qa report Gate $g $out needs a reason" || return 1 ;; esac ;;
      *) fail "qa report Gate $g has unknown outcome '$out'" || return 1 ;;
    esac
  done
  grep -Eq '^Gate final-build: passed( |$)' "$f" || fail "qa report Gate final-build must be passed" || return 1
  line="$(grep -Ex 'Tests: passed=[0-9]+ failed=[0-9]+ skipped=[0-9]+ baseline=[0-9]+' "$f")" \
    || fail "qa report Tests line malformed" || return 1
  set -- $(tr -c '0-9\n' ' ' <<<"$line")
  # passed=0 is honest only when there is no test gate. TEAM_TEST_GATE comes from the MAIN checkout's
  # profile, loaded by the runner before it enters the clone — never from the clone QA can edit.
  [ "$1" -gt 0 ] || [ "${TEAM_TEST_GATE:-}" = none ] || fail "qa report Tests: passed=0 — no tests ran" || return 1
  [ "$2" -le "$4" ] || fail "qa report Tests: failed=$2 exceeds baseline=$4" || return 1
  grep -qx 'Rethink signals: none' "$f" || fail "qa report needs 'Rethink signals: none'" || return 1
  check_qa_ac "$f" || return 1
  check_qa_checks "$f" "$r"
}

# The optional Runtime check:, Design comparison: and Record: lines (team-mode.md §7), absent in an
# older clone's report. Each key is counted through its colon, so `Record:x` is a second line, not a
# skipped one. A Record path is checked at output_rev with the MAIN checkout's qa-ledger.sh (cwd is
# the clone), against the planner's plan, so a record of another plan never passes.
check_qa_checks() {
  local f="$1" r="$2" key n line rev path st plan lib tmp out
  for key in 'Runtime check' 'Design comparison' 'Record'; do
    n="$(grep -c "^$key:" "$f" || true)"
    [ "$n" -le 1 ] || fail "qa report has $n $key: lines" || return 1
  done
  line="$(grep '^Runtime check:' "$f" || true)"
  if [ -n "$line" ]; then
    printf '%s\n' "$line" | grep -Eqx 'Runtime check: (PASS|FAIL|WARN) — .+ — .+|Runtime check: SKIPPED — .+' \
      || fail "qa report Runtime check malformed" || return 1
  fi
  line="$(grep '^Design comparison:' "$f" || true)"
  if [ -n "$line" ]; then
    printf '%s\n' "$line" | grep -Eqx 'Design comparison: (live render|partial render|static only|not run) — .+' \
      || fail "qa report Design comparison malformed" || return 1
    case "$line" in
      'Design comparison: live render — '*) ;;
      *) ! grep -Eq '^Gate design: passed( |$)' "$f" \
           || fail "qa report Gate design: passed needs Design comparison: live render" || return 1 ;;
    esac
  fi
  line="$(grep '^Record:' "$f" || true)"
  [ -n "$line" ] || return 0
  printf '%s\n' "$line" | grep -Eqx 'Record: none — .+' && return 0
  printf '%s\n' "$line" | grep -Eqx 'Record: \.agents/qa/[^ ]+ · state [0-9a-f]{12}' \
    || fail "qa report Record malformed" || return 1
  path="${line#Record: }"; path="${path%% · state *}"; st="${line##* state }"
  rev="$(rec "$r" output_rev)"
  [ "$(git cat-file -t "$rev:$path" 2>/dev/null)" = blob ] || fail "qa report Record $path not in output_rev" || return 1
  plan="$(basename "$(artifact "$(accepted_record planner)" .agents/plans/active/)")"
  [ -n "$plan" ] && [ "$plan" != . ] || fail "qa report Record $path: no accepted planner plan to check it against" || return 1
  lib="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  tmp="$(mktemp)" || fail "qa report Record $path: mktemp failed" || return 1
  if ! git show "$rev:$path" > "$tmp" 2>/dev/null; then
    rm -f "$tmp"; fail "qa report Record $path not readable at output_rev"; return 1
  fi
  out="$(bash "$lib/qa-ledger.sh" check "$tmp" --rev "$rev" --plan "$plan" 2>&1)"
  rm -f "$tmp"
  [ "$out" = "valid state=$st" ] || fail "qa report Record $path invalid — $(printf '%s' "$out" | head -n 1)"
}

# The optional AC: line (team-mode.md §7). Absent → accepted: this validator comes from the main
# checkout while the QA prompt and the gate come from the clone, and an older clone writes none.
# Counts read base 10 (`08` is an octal error in $(( )) otherwise); a count longer than 9 digits
# once its leading zeros are dropped is refused as malformed, as §7 says (no real ledger is that
# long, and it keeps the sum far from a 64-bit wrap).
# unconfirmed > 0 is judged on the first Verdict: line — the one team-verdict.sh acceptance reads.
check_qa_ac() {
  local f="$1" n line x t m u d
  n="$(grep -c '^AC:' "$f" || true)"
  [ "$n" -le 1 ] || fail "qa report has $n AC: lines" || return 1
  [ "$n" = 1 ] || return 0
  line="$(grep -Ex 'AC: total=[0-9]+ met=[0-9]+ unconfirmed=[0-9]+ deferred=[0-9]+' "$f")" \
    || fail "qa report AC line malformed" || return 1
  set -- $(tr -c '0-9\n' ' ' <<<"$line")
  for x in "$@"; do
    x="${x#"${x%%[!0]*}"}"
    [ "${#x}" -le 9 ] || fail "qa report AC line malformed (a count over 9 digits)" || return 1
  done
  t=$((10#$1)); m=$((10#$2)); u=$((10#$3)); d=$((10#$4))
  [ $((m + u + d)) -eq "$t" ] || fail "qa report AC counts do not sum to total ($m+$u+$d != $t)" || return 1
  [ "$u" -eq 0 ] || [ "$(sed -n 's/^Verdict: //p' "$f" | head -n 1)" = ready-with-warnings ] \
    || fail "qa report AC unconfirmed=$u needs Verdict: ready-with-warnings"
}

# The coder must hand over the planner's own plan, moved to done/ by /execute.
check_coder_plan() {
  local r="$1" rev="$2" want
  want=".agents/plans/done/$(basename "$(artifact "$(accepted_record planner)" .agents/plans/active/)")"
  [ "$(artifact "$r" .agents/plans/done/)" = "$want" ] || fail "coder artifact is not $want" || return 1
  [ "$(git cat-file -t "$rev:$want" 2>/dev/null)" = blob ] || fail "$want not in $rev"
}

# A rework coder (round ≥ 2) continues round 1's PR on the same branch, on top of the qa revision the
# rework was ordered for; the PR keeps the draft state it had then (round_field pr_published). The
# plan already sits in plans/done/, so check_coder_plan does not apply.
check_rework_coder() {  # check_rework_coder <pr> <rev>
  local c1 prev draft=true
  c1="$(team_accepted_record "$RUN" coder)"
  [ -n "$c1" ] && [ "$1" = "$(rec "$c1" pr_id)" ] || fail "rework coder PR ${1:-none} is not round 1's PR" || return 1
  prev="$(round_input_rev)"
  [ -n "$prev" ] && git merge-base --is-ancestor "$prev" "$2" 2>/dev/null \
    || fail "rework coder output_rev $2 does not descend from the previous qa revision ${prev:-none}" || return 1
  [ "$(round_field pr_published)" != true ] || draft=false
  check_pushed "$2" && check_pr "$1" "$2" "$draft"
}

check_coder_pr() {  # check_coder_pr <role> <pr_id> — the role must report the coder's PR
  local coder
  coder="$(accepted_record coder)"
  [ -n "$coder" ] && [ "$2" = "$(rec "$coder" pr_id)" ] || fail "PR identity mismatch ($1 pr_id ${2:-none} is not the coder's)"
}

# The trusted identity of THIS run's tracker target — never taken from wrapup-state.json, which is
# the very file being judged. RUN is the runner's global, the key comes from the clone's team.json,
# repo and project_id from the profile that team-profile.sh already validated.
wrapup_target_identity() {  # → "<run>\t<ticket>\t<repo>\t<project_id>" on stdout, or rc 1
  local key
  key="$(team_json ticket)" || return 1
  [ -n "${RUN:-}" ] && [ -n "$key" ] && [ -n "${TEAM_GH_REPO:-}" ] \
    && [ -n "${TEAM_GH_PROJECT_ID:-}" ] || return 1
  printf '%s\t%s\t%s\t%s' "$RUN" "$key" "$TEAM_GH_REPO" "$TEAM_GH_PROJECT_ID"
}

# "Never Done" for tracker=github: the runner, not the prompt, refuses a wrapup that did not post
# its comment, deliver its status, or finish an accepted follow-up. jira/none (and a pre-2b
# team.json) keep today's validation. `$s` binds the ROOT before `all` — without it `.intents`
# inside the loop resolves against the draft entry and every accepted follow-up loses.
#
# Done also requires the state's own `target` to BE this run's target. Without it a wrapup-state.json
# holding a PREVIOUS run's or another ticket's finished intents validates — Reviewer reproduced exactly
# that in the issue #4 acceptance review (run=OLD-RUN, ticket=999, repo=other/repo → rc 0).
# `target` is checked together with the markers of the `done` intents: a foreign state whose `target`
# was merely rewritten to this run (codex, fix round 4b) is still refused, because its markers name
# the old run. The marker must match EXACTLY, not merely contain the run — Reviewer's second reproducer
# (issue #4 fix review) got rc 0 from a `done` comment with no marker at all, and from the foreign
# marker `[wrapup RUN-10 comment-1]` under RUN-1, which `contains` happily accepted as a substring.
check_wrapup_tracker() {  # check_wrapup_tracker <state-file> <tracker>
  local sf="$1" t="${2:-}" ident run key repo proj bad
  case "$t" in github) ;; *) return 0 ;; esac
  ident="$(wrapup_target_identity)" \
    || fail "tracker=github: cannot resolve this run's tracker target (run/ticket/repo/project)" \
    || return 1
  # `cut` on a tab-joined line: Bash 3.2 has no `read -a`, and a pipe into `read` loses the values.
  run="$(printf '%s' "$ident" | cut -f1)"; key="$(printf '%s' "$ident" | cut -f2)"
  repo="$(printf '%s' "$ident" | cut -f3)"; proj="$(printf '%s' "$ident" | cut -f4)"
  jq -e --arg run "$run" --arg key "$key" --arg repo "$repo" --arg proj "$proj" \
    '(.target // {}) as $tg
     | ($tg.run == $run and (($tg.ticket // null) | tostring) == $key
        and $tg.repo == $repo and $tg.project_id == $proj)' \
    "$sf" >/dev/null 2>&1 \
    || fail "tracker=github: wrapup-state.json target is not this run's (run $run, ticket $key, repo $repo, project $proj)" \
    || return 1
  # `target` alone is cheap to forge: rewriting it over a previous run's state would relabel that
  # run's finished intents as this one's. So every `done` comment / create intent must carry the
  # marker it was actually written with — a STRING exactly `[wrapup <RUN> <intent id>]`, the format
  # github-wrapup.md emits (`comment-1`, `create-<draft id>`), keyed by the intent's own id.
  # No `contains`: `RUN-1` is a substring of `RUN-10`. No skipping marker-less intents either —
  # that was the hole, since the completeness check below would then accept them as done.
  # `set-status` carries no marker and keeps its own rules.
  bad="$(jq -r --arg run "$run" \
    '[(.intents // {}) | to_entries[]
      | select(.value.state == "done" and (.value.op == "comment" or .value.op == "create"))
      | select((.value.marker | type) != "string"
               or .value.marker != ("[wrapup " + $run + " " + .key + "]"))
      | .key + " marker=" + ((.value.marker // "<none>") | tostring)] | join(", ")' \
    "$sf" 2>/dev/null)" \
    || fail "tracker=github: wrapup-state.json is not readable JSON" || return 1
  [ -z "$bad" ] \
    || fail "tracker=github: done intent(s) without the exact marker [wrapup $run <intent id>]: $bad" \
    || return 1
  jq -e '. as $s
    | (any(($s.intents // {})[]; .op == "comment" and .state == "done"))
      and (any(($s.intents // {})[]; .op == "set-status" and .logical == "delivered"
               and .state == "done"))
      and (all(($s.drafts // {}) | to_entries[] | select(.value.accepted == true);
               .key as $k | any(($s.intents // {})[];
                 .op == "create" and .draft_id == $k and .state == "done")))' \
    "$sf" >/dev/null 2>&1 \
    || fail "tracker=github: wrapup-state.json lacks done comment/set-status delivered or an accepted follow-up"
}

# With this run's TeamLead the wrapup applies only what the lead accepted (#104): every accepted
# draft and every create intent has an accept in a teamlead-wrapup verdict, every changed memory file
# is the target of an accepted memory item, and no decided proposals file changed after the decision.
check_wrapup_lead() {  # check_wrapup_lead <qa rev> <wrapup rev>
  local acc sf="$TD/runs/$(run_ref)/wrapup-state.json" bad mem f p v
  [ "$(jq -r '.run // empty' "$TD/teamlead.json" 2>/dev/null)" = "$RUN" ] || return 0
  for v in "$TD/runs/$RUN"/teamlead-wrapup-*.json; do
    [ -f "$v" ] || continue
    p="$TD/runs/$RUN/$(jq -r '.for // empty' "$v")"
    [ -f "$p" ] && [ "$(shasum -a 256 "$p" | cut -d' ' -f1)" = "$(jq -r '.proposals_sha256 // empty' "$v")" ] \
      || fail "$(basename "$p") changed after the TeamLead decided it ($(basename "$v"))" || return 1
  done
  acc="$(team_lead_accepts "$TD/runs/$RUN")"
  # A draft key and an intent's draft_id are create-<n>; an older bare <n> is read the same way.
  bad="$(jq -r --argjson acc "${acc:-[]}" '
    def cid: tostring | if startswith("create-") then . else "create-" + . end;
    ([$acc[] | select(.kind == "ticket") | .id]) as $ok
    | [((.drafts // {}) | to_entries[] | select(.value.accepted == true) | .key | cid),
       ((.intents // {}) | to_entries[] | select(.value.op == "create" or (.key | startswith("create-")))
        | (.value.draft_id // .key) | cid)]
    | unique | map(select(. as $i | $ok | index($i) | not)) | join(", ")' "$sf" 2>/dev/null)" || bad=""
  [ -z "$bad" ] || fail "wrapup created or accepted ticket(s) the TeamLead did not accept: $bad" || return 1
  mem="$(git diff --no-renames --name-only "$1" "$2" -- .agents/memory/)" || mem=""
  for f in $mem; do
    # The pointer of an accepted promotion, already verified byte for byte by check_wrapup_standards.
    [ "$f" = .agents/memory/patterns.md ] && [ "${STD_PATTERNS_OK:-0}" = 1 ] && continue
    jq -e --arg f "$f" 'any(.[]; .kind == "memory" and .target == $f)' <<<"${acc:-[]}" >/dev/null \
      || fail "wrapup changed $f without a TeamLead memory accept for that file" || return 1
  done
}

# The wrapup changes docs/coding-standards.md only as this run's TeamLead accepted it (team-lead.md
# §10): one base per file chosen by rule (the target_rev version when the line changed the file
# since the team base, else the QA version), the accepted item re-rendered on it, bytes compared.
# Sets STD_PATTERNS_OK=1 only when an accepted promotion was applied and its patterns.md change is
# verified here; a refused promotion leaves patterns.md to check_wrapup_lead.
# The render base is the target_rev the writer recorded for this QA revision in
# runs/<run>/standards-render.json (team_standards_render_rev), else the summary's target_rev; both
# must lie on the line after the team base. An unreadable git object is an error, never "absent".
check_wrapup_standards() {  # <qa rev> <wrapup rev> <target_rev> <base_sha> <line ref>
  local qa="$1" rev="$2" trev="$3" base="$4" line="$5" std=docs/coding-standards.md
  local pat=.agents/memory/patterns.md lib n=0 promo=0 lead=0 f e_qa e_w b out rc=0 acc
  local rb="" sb r t l rp ri rf
  local -a files=()
  STD_PATTERNS_OK=0
  lib="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  if [ "$(jq -r '.run // empty' "$TD/teamlead.json" 2>/dev/null)" = "$RUN" ]; then
    lead=1
    acc="$(team_lead_accepts "$TD/runs/$RUN")"
    n="$(jq --arg t "$std" '[.[] | select(.target == $t)] | length' <<<"$acc")" || n=0
    promo="$(jq --arg t "$std" '[.[] | select(.target == $t and has("promotes"))] | length' <<<"$acc")" || promo=0
  fi
  if [ "${n:-0}" = 0 ]; then
    e_qa="$(git ls-tree "$qa" -- "$std" 2>/dev/null)" || { fail "cannot read $qa:$std" || return 1; }
    e_w="$(git ls-tree "$rev" -- "$std" 2>/dev/null)" || { fail "cannot read $rev:$std" || return 1; }
    [ "$e_qa" = "$e_w" ] && return 0
    [ "$lead" = 1 ] || fail "wrapup changed $std without this run's TeamLead" || return 1
    fail "wrapup changed $std without an accepted standards item"; return 1
  fi
  for f in "$std" $([ "${promo:-0}" = 0 ] || echo "$pat"); do
    e_qa="$(git ls-tree "$qa" -- "$f")"; e_w="$(git ls-tree "$rev" -- "$f")"
    [ -z "$e_qa" ] || [ -n "$e_w" ] || fail "wrapup removed $f" || return 1
    [ -z "$e_w" ] || [ "$(echo "$e_w" | cut -d' ' -f2)" = blob ] || fail "wrapup made $f a non-file" || return 1
    [ -z "$e_qa" ] || [ -z "$e_w" ] || [ "${e_qa%% *}" = "${e_w%% *}" ] \
      || fail "wrapup changed the mode of $f" || return 1
  done
  git merge-base --is-ancestor "$base" "$trev" 2>/dev/null && git merge-base --is-ancestor "$trev" "$line" 2>/dev/null \
    || fail "target_rev $trev is not on the target line after the team base" || return 1
  rb="$(team_standards_render_rev "$TD/runs/$RUN" "$qa" 2>&1)" \
    || { fail "${rb:-standards render base unreadable}" || return 1; }
  if [ -n "$rb" ]; then
    rf="$TD/runs/$RUN/standards-render.json"
    rp="$(jq -r .promotes "$rf")"; ri="$(jq -r .item "$rf")"
    if [ "$rp" != "$([ "${promo:-0}" = 0 ] && echo false || echo true)" ] \
        || ! jq -e --arg t "$std" --arg i "$ri" 'any(.[]; .target == $t and .id == $i)' <<<"$acc" >/dev/null; then
      fail "standards render base does not match the accepted item"; return 1
    fi
    git merge-base --is-ancestor "$base" "$rb" 2>/dev/null && git merge-base --is-ancestor "$rb" "$line" 2>/dev/null \
      || fail "standards render base $rb is not on the target line after the team base" || return 1
  fi
  sb="${rb:-$trev}"
  for f in "$std" "$pat"; do
    rc=0; git diff --quiet "$base" "$sb" -- "$f" 2>/dev/null || rc=$?
    case "$rc" in
      0) b="$qa" ;;
      1) l="$(git ls-tree "$sb" -- "$f" 2>/dev/null)" \
           || { team_rm_blobs ${files[@]+"${files[@]}"}; fail "cannot read $sb:$f" || return 1; }
         if [ -n "$l" ]; then b="$sb"; else b="$qa"; fi ;;
      *) team_rm_blobs ${files[@]+"${files[@]}"}; fail "cannot compare $base..$sb for $f" || return 1 ;;
    esac
    for r in "$b" "$qa" "$rev"; do
      t="$(team_blob_tmp "$r" "$f" 2>/dev/null)" \
        || { team_rm_blobs ${files[@]+"${files[@]}"}; fail "cannot read $r:$f" || return 1; }
      files+=("$t")
    done
  done
  rc=0
  out="$(python3 -I "$lib/team_wrapup.py" standards-verify "$TD/runs/$RUN" "${files[@]}" 2>&1)" || rc=$?
  team_rm_blobs "${files[@]}"
  [ "$rc" = 0 ] || fail "wrapup changed $std beyond the TeamLead's accepted standards item: ${out#error: }" || return 1
  [ "$out" != promoted ] || STD_PATTERNS_OK=1
}

# Wrapup may only add memory (and an accepted standards item) on top of the QA revision, so QA's
# build/test result still holds.
check_wrapup() {
  local r="$1" pr="$2" rev="$3" qa_rev bad f
  check_coder_pr wrapup "$pr" || return 1
  qa_rev="$(rec "$(accepted_record qa)" output_rev)"
  [ -n "$qa_rev" ] || fail "no accepted qa record" || return 1
  bad="$(team_non_memory_files "$qa_rev" "$rev")" || fail "cannot diff $qa_rev..$rev" || return 1
  [ -z "$bad" ] || fail "wrapup changed files outside .agents/memory/ and docs/coding-standards.md: $(echo $bad)" || return 1
  f="$TD/runs/$(run_ref)/wrapup-$(rec "$r" attempt).md"
  [ -s "$f" ] || fail "wrapup summary $f missing or empty" || return 1
  grep -Eq '^target_rev: [0-9a-f]{40}$' "$f" || fail "wrapup summary lacks 'target_rev: <sha>'" || return 1
  check_wrapup_standards "$qa_rev" "$rev" "$(sed -n 's/^target_rev: //p' "$f")" \
    "$(team_json base_sha)" "refs/remotes/origin/$(team_json line)" || return 1
  check_wrapup_tracker "$TD/runs/$(run_ref)/wrapup-state.json" "$(team_json tracker || true)" || return 1
  check_wrapup_lead "$qa_rev" "$rev" || return 1
  check_pushed "$rev" && check_pr "$pr" "$rev" false
}

validate_record() {
  local r="$1" role pr rev coder
  REJECT_WHY=""
  role="$(rec "$r" role)"; pr="$(rec "$r" pr_id)"; rev="$(rec "$r" output_rev)"
  check_common "$r" || return 1
  case " $(team_mode_roles "$MODE" "${CLONE:-}") " in
    *" $role "*) ;;
    *) fail "role $role does not run in mode $MODE"; return 1 ;;
  esac
  case "$role" in
    planner) check_planner "$r" ;;
    coder)
      [ -n "$pr" ] || fail "coder record has no pr_id" || return 1
      if [ "$(jq -r '.round // 1' "$r")" != 1 ]; then check_rework_coder "$pr" "$rev"; return; fi
      check_coder_plan "$r" "$rev" || return 1
      check_pushed "$rev" && check_pr "$pr" "$rev" true ;;
    qa)
      check_coder_pr qa "$pr" || return 1
      rec "$r" evidence | tr ',' '\n' | grep "qa-report-$(rec "$r" attempt)\.md\$" >/dev/null || fail "evidence lacks qa-report-$(rec "$r" attempt).md" || return 1
      check_qa_report "$TD/runs/$(run_ref)/qa-report-$(rec "$r" attempt).md" "$r" || return 1
      check_pushed "$rev" && check_pr "$pr" "$rev" false ;;
    wrapup) check_wrapup "$r" "$pr" "$rev" ;;
    cli)
      [ -n "$pr" ] || fail "cli record has no pr_id" || return 1
      # A cli PR skips QA, so the role publishes it itself.
      check_pushed "$rev" && check_pr "$pr" "$rev" false ;;
    *) fail "unknown role $role" ;;
  esac
}
