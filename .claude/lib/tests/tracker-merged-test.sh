#!/usr/bin/env bash
# Offline test of the tracker move after a merge: team-tracker-merged.sh (plan, guard, pick) driven
# the way .agents/reference/tracker-merged.md prescribes, with fixture files for the Jira reads and
# a recording stand-in for the one transition write; plus the docs that name the step.
# Bash 3.2 compatible (macOS /bin/bash).
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/team-smoke-lib.sh"
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
TM="bash $SRC/.claude/lib/team-tracker-merged.sh"
R="$WORK/main"
git init -q "$R"
mkdir -p "$R/.claude" "$R/.agents/team/anchors" "$R/.agents/team/integrate" "$R/.agents/memory/domain"

fail() { echo "tracker-merged-test: FAIL — $*"; [ ! -f "$WORK/out" ] || sed 's/^/  | /' "$WORK/out"; exit 1; }
N=0
ok() { N=$((N + 1)); }

GH_BLOCK='.teams.github = {repo: "owner/repo", project_owner: "owner", project_number: 2,
  project_id: "PVT_x", status_field_id: "PVTSSF_x",
  status_options: {started: "opt-started", delivered: "opt-delivered"}}'
JIRA_GH=".teams.tracker = \"jira\" | .teams.pr_provider = \"github\" | $GH_BLOCK"

prof() { smoke_profile "$1" > "$R/.claude/project-profile.json"; }
anchor() {  # anchor <team> <ticket> <run> <branch> [mismatch]
  jq -n --arg t "$1" --arg k "$2" --arg r "$3" --arg b "$4" --arg m "${5:-}" \
    '{team: $t, ticket: $k, branch: $b, run: $r} + (if $m == "" then {} else {mismatch: true} end)' \
    > "$R/.agents/team/anchors/$1.json"
}
intent() {  # intent <team> <run> <state> <pr> <merge_sha>
  jq -n --arg t "$1" --arg r "$2" --arg s "$3" --argjson p "$4" --arg m "$5" \
    '{team: $t, run: $r, repo: "owner/repo", pr: $p, base: "main", target_sha: "t1", source_sha: "s1",
      merge_sha: $m, records_digest: "d1", state: $s, at: "2026-12-04T22:00:00Z", note: ""}' \
    > "$R/.agents/team/integrate/$1-$2.json"
}
trans() { printf '%s\n' "$1" > "$WORK/trans.json"; }
# The Jira issue reads, one per shape the guard decodes; ISTATUS is the status the session reads.
mcp_json() { local s="$1"; shift; jq -n --arg s "$s" '{key: "ABC-12", fields: {status: {name: $s}},
  comments: [$ARGS.positional[] | {body: .}]}' --args "$@"; }
issue_mcp() { ISTATUS="$1"; mcp_json "$@" > "$WORK/issue.json"; }
issue_raw() { local s="$1"; shift; ISTATUS="$s"; jq -n --arg s "$s" '{key: "ABC-12",
  fields: {status: {name: $s}, comment: {comments: [$ARGS.positional[] | {body: .}]}}}' --args "$@" > "$WORK/issue.json"; }
issue_wrapped() { ISTATUS="$1"; jq -n --arg r "$(mcp_json "$@")" '{result: $r}' > "$WORK/issue.json"; }
issue_adf() { ISTATUS="$1"; jq -n --arg s "$1" --arg t "$2" '{key: "ABC-12", fields: {status: {name: $s}},
  comments: [{body: {type: "doc", version: 1, content: [{type: "paragraph", content: [{type: "text", text: $t}]}]}}]}' \
  > "$WORK/issue.json"; }
issue_adf_quote() { ISTATUS="$1"; jq -n --arg s "$1" --arg t "$2" '{key: "ABC-12", fields: {status: {name: $s}},
  comments: [{body: {type: "doc", version: 1, content: [{type: "blockquote",
    content: [{type: "paragraph", content: [{type: "text", text: $t}]}]}]}}]}' > "$WORK/issue.json"; }
issue_nocomments() { ISTATUS="$1"; jq -n --arg s "$1" '{key: "ABC-12", fields: {status: {name: $s}}}' > "$WORK/issue.json"; }

q() { printf '%s' "$1" | sed "s/'/'\\\\''/g"; }  # a value for a single-quoted command-line word
writes() { if [ -f "$WORK/writes" ]; then wc -l < "$WORK/writes" | tr -d ' '; else echo 0; fi; }
reads() { if [ -f "$WORK/reads" ]; then wc -l < "$WORK/reads" | tr -d ' '; else echo 0; fi; }
val() { sed -n "s/^$1//p" "$WORK/plan.out"; }

# The session stand-in: tracker-merged.md's procedure, step by step. jira_transition_issue is the
# append to $WORK/writes.
session() {
  : > "$WORK/guard.out"
  run "$R" $TM plan "$@"
  cp "$WORK/out" "$WORK/plan.out"
  [ "$RC" = 0 ] || return 0
  ! grep -q '^skip:' "$WORK/plan.out" || return 0
  local key t p c id
  key=$(val 'move: '); t=$(val 'target='); p=$(val 'pr='); c=$(val 'comment=')
  run "$R" bash -c "$TM guard --target '$(q "$t")' --status '$(q "$ISTATUS")' --pr '$(q "$p")' --comments '$WORK/issue.json'"
  cp "$WORK/out" "$WORK/guard.out"
  [ "$RC" = 0 ] && [ "$(cat "$WORK/guard.out")" = eligible ] || return 0
  echo transitions-read >> "$WORK/reads"
  run "$R" bash -c "$TM pick --target '$(q "$t")' --transitions '$WORK/trans.json'"
  case "$(cat "$WORK/out")" in
    'transition '*) id=$(sed -n 's/^transition //p' "$WORK/out"); echo "$key|$id|$c" >> "$WORK/writes" ;;
  esac
}
guard_is() { [ "$(cat "$WORK/guard.out")" = "$1" ] || fail "$2: guard said '$(cat "$WORK/guard.out")', expected '$1'"; ok; }
refused() {  # refused <label> — the last session's plan refused, nothing written
  [ "$RC" = 3 ] || fail "$1: exit $RC, expected 3"
  head -1 "$WORK/plan.out" | grep -q '^refused:' || fail "$1: no refused: line"
  [ "$(writes)" = 0 ] || fail "$1: wrote"
  ok
}

case_mark "the merge order names the tracker step"
D="$SRC/.agents/reference"
TMD="$D/tracker-merged.md"
in_doc() { grep -qF -- "$2" "$1" || fail "$(basename "$1") lacks: $2"; ok; }
in_doc "$D/team-pipeline.md" '6. **Tracker** — '
in_doc "$D/team-pipeline.md" 'bash .claude/lib/team-tracker-merged.sh plan --team <team> --run <run>'
for p in 'team-tracker-merged.sh plan --team' 'only after the tracker step reported' \
  'report the stale event and run no recovery command' 'a leadless cli run'; do
  in_doc "$D/roles/supervisor.md" "$p"
done
in_doc "$D/supervisor-sessions.md" 'team-tracker-merged.sh plan --team'
in_doc "$D/team-mode.md" 'tracker-merged.md'
! grep -qF 'set by the supervisor by hand' "$D/team-mode.md" || fail "team-mode.md still sets the status by hand"; ok
[ "$(grep -cF '.agents/reference/tracker-merged.md' "$SRC/.claude/starter-sync-playbook.md")" -ge 2 ] \
  || fail "the sync playbook does not name tracker-merged.md twice"; ok
grep -qx '!.claude/lib/team-tracker-merged.sh' "$SRC/.claude/team/manifest.txt" || fail "manifest lacks the ! line"; ok
[ -f "$TMD" ] || fail "no tracker-merged.md"
for p in 'mcp__atlassian__jira_get_issue(issue_key=<KEY>, fields="status", include="comments", comment_limit=100)' \
  'mcp__atlassian__jira_get_transitions(issue_key=<KEY>)' \
  'mcp__atlassian__jira_transition_issue(issue_key=<KEY>, transition_id=<id>, comment=<comment>)'; do
  [ "$(grep -cF -- "$p" "$TMD")" = 1 ] || fail "tracker-merged.md does not hold exactly one: $p"; ok
done
GL=$(grep -nF 'team-tracker-merged.sh guard' "$TMD" | head -1 | cut -d: -f1)
TL=$(grep -nF 'mcp__atlassian__jira_get_transitions(issue_key=<KEY>)' "$TMD" | cut -d: -f1)
[ -n "$GL" ] && [ "$GL" -lt "$TL" ] || fail "tracker-merged.md: the guard does not precede the transitions read"; ok

case_mark "the playbook's Team harness bullet names team-tracker-merged.sh"
grep -F -- '- **Team harness (manifest-driven)**' "$SRC/.claude/starter-sync-playbook.md" | grep -qF '`team-tracker-merged.sh`' || fail "the playbook's Team harness bullet does not name team-tracker-merged.sh"; ok

case_mark "push-mode team merge moves the ticket once"
prof "$JIRA_GH"
anchor alfa ABC-12 alfa-1 fix/ABC-12-x
intent alfa alfa-1 done 42 m1234567
issue_mcp "In Progress" "unrelated"
TRANS='[{"id":"11","name":"Start","to":{"name":"In Progress"}},{"id":"31","name":"Resolve","to":{"name":"Done"}}]'
trans "$TRANS"
session --team alfa --run alfa-1
[ "$(writes)" = 1 ] || fail "push-mode merge: $(writes) writes"
[ "$(cat "$WORK/writes")" = 'ABC-12|31|Merged in PR #42, merge commit m1234567' ] || fail "write: $(cat "$WORK/writes")"; ok
echo 'Merged status: `Ready for Release`' > "$R/.agents/memory/domain/jira.md"
trans '[{"id":"31","name":"Resolve","to":{"name":"Done"}},{"id":"51","name":"Ship","to":{"name":"Ready for Release"}}]'
rm -f "$WORK/writes"
session --team alfa --run alfa-1
[ "$(writes)" = 1 ] && grep -q '^ABC-12|51|' "$WORK/writes" || fail "multi-word target: $(cat "$WORK/writes" 2>/dev/null)"; ok
rm -f "$R/.agents/memory/domain/jira.md"
trans "$TRANS"

case_mark "a rerun does not comment twice"
MARK='Merged in PR #42, merge commit m1234567'
UNAV='Merged in PR #42, merge commit unavailable'
echo "ABC-12|31|$MARK" > "$WORK/writes"
issue_mcp "Done"
before=$(reads)
session --team alfa --run alfa-1
guard_is "already Done" "at the target"
[ "$(writes)" = 1 ] && [ "$(reads)" = "$before" ] || fail "at the target: writes $(writes), reads $(reads)"; ok
issue_mcp "In Progress" "$MARK"
session --team alfa --run alfa-1
guard_is "already commented — status In Progress" "reopened"
[ "$(writes)" = 1 ] || fail "reopened wrote"; ok
issue_mcp "In Progress" "$UNAV"
session --team alfa --run alfa-1
guard_is "already commented — status In Progress" "sha unavailable on the first run"
for shape in issue_raw issue_wrapped issue_adf; do
  "$shape" "In Progress" "$UNAV"
  session --team alfa --run alfa-1
  guard_is "already commented — status In Progress" "$shape"
done
[ "$(writes)" = 1 ] || fail "a shape wrote"; ok
rm -f "$WORK/writes"
issue_wrapped "In Progress" "unrelated"
session --team alfa --run alfa-1
[ "$(writes)" = 1 ] || fail "the MCP envelope did not yield a move"; ok
issue_mcp "In Progress" "> $MARK"
session --team alfa --run alfa-1
guard_is eligible "a quoted marker"
issue_adf_quote "In Progress" "$MARK"
session --team alfa --run alfa-1
guard_is eligible "an ADF blockquote"
rm -f "$WORK/writes"
issue_nocomments "In Progress"
session --team alfa --run alfa-1
guard_is "comments unreadable — not transitioned" "no comments key"
[ "$(writes)" = 0 ] || fail "no comments key wrote"; ok

case_mark "tracker github and none skip"
issue_mcp "In Progress" "unrelated"
prof ".teams.tracker = \"github\" | $GH_BLOCK"
rm -f "$R/.agents/team/anchors/alfa.json"
session --team alfa --run alfa-1
[ "$RC" = 0 ] && head -1 "$WORK/plan.out" | grep -q '^skip: tracker github' || fail "tracker github: exit $RC"; ok
echo '{"schema":1,"tracker":"none"}' > "$R/.claude/project-profile.json"
session --pr 1 --commit x --title 'ABC-1 t'
[ "$RC" = 0 ] && grep -q '^skip: tracker none' "$WORK/plan.out" || fail "tracker none: exit $RC"; ok
rm -f "$R/.claude/project-profile.json"
session --pr 1 --commit x --title 'ABC-1 t'
[ "$RC" = 0 ] && grep -q '^skip: tracker none' "$WORK/plan.out" || fail "no profile: exit $RC"; ok
[ "$(writes)" = 0 ] || fail "a skip wrote"; ok

case_mark "refused team input writes nothing"
prof "$JIRA_GH"
anchor alfa ABC-12 alfa-1 fix/ABC-12-x
intent alfa alfa-1 published 42 m1234567
session --team alfa --run alfa-1; refused "intent published"
rm -f "$R/.agents/team/integrate/alfa-alfa-1.json"
session --team alfa --pr 42 --commit m1234567; refused "no intent, no --source"
intent alfa alfa-1 done 42 m1234567
anchor alfa ABC-12 alfa-1 fix/ABC-12-x mismatch
session --team alfa --run alfa-1; refused "anchor mismatch"
anchor alfa ABC-12 alfa-1 fix/ABC-12-x
session --team alfa --run alfa-0; refused "another run"
session --team alfa --run alfa-1 --pr 43; refused "--pr disagrees"
anchor alfa L3 alfa-1 fix/ABC-12-x
session --team alfa --run alfa-1; refused "ticket L3 under jira"
anchor alfa ABC-12 alfa-1 fix/ABC-12-x

case_mark "effective tracker on every path"
echo '{"schema":1,"tracker":"jira"}' > "$R/.claude/project-profile.json"
run "$R" $TM plan --pr 7 --commit c1 --title 'Fix ABC-9 bug' --source refs/heads/fix/x
expect 0 'move: ABC-9' "top-level jira"; ok
smoke_profile ".teams.tracker = \"github\" | $GH_BLOCK | .tracker = \"jira\"" > "$R/.claude/project-profile.json"
run "$R" $TM plan --pr 7 --commit c1 --title 'Fix ABC-9 bug' --source refs/heads/fix/x
expect 0 'skip: tracker github' "teams block wins"; ok
echo '{"schema":1,"tracker":"jira"}' > "$R/.claude/project-profile.json"
run "$R" $TM plan --pr 7 --commit c1 --title 'Fix a bug' --source refs/heads/fix/x
expect 0 'skip: no ticket key — not transitioned' "no key"; ok
run "$R" $TM plan --pr 7 --commit '' --title 'Fix ABC-9 bug'
expect 0 'comment=Merged in PR #7, merge commit unavailable' "empty commit"; ok

case_mark "the PR form takes the one Jira key shape (#478)"
pr_form() {  # pr_form <title> <source> <expected line> <label>
  run "$R" $TM plan --pr 7 --commit c1 --title "$1" --source "$2"
  expect 0 "$3" "$4"; ok; echo "PASS $4"
}
pr_form 'Fix OPS_CORE-42 bug' refs/heads/fix/x 'move: OPS_CORE-42' 'underscore key, not its suffix (#478)'
pr_form 'B-2 for OPS_CORE-42' refs/heads/fix/x 'move: OPS_CORE-42' 'a key of two characters or more wins over B-2 (#478)'
pr_form '' refs/heads/fix/OPS_CORE-42-x 'move: OPS_CORE-42' 'source ref underscore key (#478)'
pr_form 'Part B-2' refs/heads/fix/x 'skip: no ticket key — not transitioned' 'one-letter key alone is no key (#478)'
pr_form 'fix ops_core-42' refs/heads/fix/x 'skip: no ticket key — not transitioned' 'lower-case key is no key (#478)'
pr_form 'Fix ops_OPS_CORE-42' refs/heads/fix/x 'skip: no ticket key — not transitioned' 'a key glued to a word on the left is no key (#478)'
pr_form 'Fix OPS_CORE-42x' refs/heads/fix/ABC-9-y 'move: ABC-9' 'a key glued to a word on the right is no key, the source key wins (#478)'
pr_form '' refs/heads/fix/ABC-12_login 'move: ABC-12' 'a key followed by _ is a key, as on the base (#478)'
L='a title key wins over a source key (D7, #478)'
run "$R" $TM plan --pr 7 --commit c1 --title 'Fix OPS_CORE-42' --source refs/heads/fix/ABC-9-x
expect 0 '' "$L"; [ "$(head -n 1 "$WORK/out")" = 'move: OPS_CORE-42' ] || fail "$L: $(head -n 1 "$WORK/out")"; ok
echo "PASS $L"

case_mark "the team form takes the run's ticket"
prof "$JIRA_GH"
rm -f "$R/.agents/team/integrate/alfa-alfa-1.json"
run "$R" $TM plan --team alfa --pr 9 --commit c9 --source refs/heads/fix/ABC-12-x --title 'OPS-34 other'
expect 0 'move: ABC-12' "the anchor's ticket"; ok
! grep -q 'OPS-34' "$WORK/out" || fail "the title reached the team form"; ok
run "$R" $TM plan --team alfa --pr 9 --commit c9 --source refs/heads/other
expect 3 'refused:' "another source branch"; ok
anchor 2a ABC-13 2a-1 fix/ABC-13-y
intent 2a 2a-1 done 5 msha5
run "$R" $TM plan --team 2a --run 2a-1
expect 0 'move: ABC-13' "a digit-first team"; ok

case_mark "the guard and the transition match"
g() { run "$R" bash -c "$TM guard --target 'Done' --status '$(q "$1")' --pr '42' --comments '$WORK/issue.json'"; }
p() { trans "$1"; run "$R" $TM pick --target Done --transitions "$WORK/trans.json"; }
is() { [ "$RC" = 0 ] && [ "$(cat "$WORK/out")" = "$1" ] || fail "$2: '$(cat "$WORK/out")'"; ok; }
issue_mcp "In Review" "unrelated"
g "In Review"; is "not transitioned — status In Review" "sideways"
prof "$JIRA_GH | .jira.started_status = \"In Development\""
g "In Development"; is eligible "started_status"
g "in progress"; is eligible "case-insensitive"
p '[{"id":"11","name":"Start","to":{"name":"In Progress"}},{"id":"21","name":"Review","to":{"name":"In Review"}}]'
is "no Done transition — available: Start, Review" "no target"
p '[{"id":"31","name":"Resolve","to":{"name":"Done"}},{"id":"41","name":"Close","to":{"name":"done"}}]'
is "ambiguous Done transitions: 31 41" "two ids"
p '[{"id":"21","name":"Done","to":{"name":"Closed"}}]'
is "no Done transition — available: Done" "destination wins over name"
p '[{"id":"61","name":"Finish","to_status":"Done"}]'
is "transition 61" "to_status"
p '[{"id":"71","name":"done"}]'
is "transition 71" "name only"
p '{"result":"[{\"id\":\"81\",\"name\":\"Finish\",\"to\":{\"name\":\"Done\"}}]"}'
is "transition 81" "MCP envelope"
p '"[{\"id\":\"91\",\"name\":\"Finish\",\"to\":{\"name\":\"Done\"}}]"'
is "transition 91" "JSON string"
run "$R" $TM pick --target Done --transitions "$WORK/none.json"
[ "$RC" = 2 ] && grep -q 'transitions unreadable' "$WORK/out" || fail "missing transitions file: exit $RC"; ok

echo "tracker-merged-test: OK ($N checks)"
