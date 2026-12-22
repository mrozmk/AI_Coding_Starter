#!/usr/bin/env bash
# Wrapup, transcript and role-override checks with an independent fixture.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/team-smoke-lib.sh"
. "$SRC/.claude/lib/portable-lib.sh"
unset HARNESS_MAIN  # a role session running this suite has one; the merge check must supply it
smoke_init
smoke_team AB-792 feature/AB-792-next

# ---- retry after a failed /start-team roles override ---------------------------------------------
case_mark "retry after a failed /start-team roles o"
cp "$TD/team.json" "$WORK/retry-team.json"
RETRY_HEAD="$(git -C "$CLONE" rev-parse HEAD)"
run "$MAIN" $TR alfa roles planner=claude-fable-5-2/high
expect 0 "roles override:" "retry fixture initial roles"
cp "$TD/roles.override.json" "$WORK/retry-roles.json"
RUN_ID=alfa-retry-fixture
printf '%s\n' "$RUN_ID" > "$TD/run"; mkdir -p "$TD/runs/$RUN_ID"
echo preserved > "$TD/runs/$RUN_ID/notes.md"
run "$MAIN" $TR alfa roles 'planner=x;y'
expect 1 "bad model" "start-team step 4a failure"
for retry_branch in feature/AB-792-next feature/AB-792-retry; do
  run "$MAIN" bash .claude/lib/team-next.sh alfa AB-792 "$retry_branch" origin/develop brainstorm
  expect 1 "resume with /start-team alfa" "same-ticket retry $retry_branch"
  cmp -s "$TD/team.json" "$WORK/retry-team.json" || fail "retry changed team.json"
  cmp -s "$TD/roles.override.json" "$WORK/retry-roles.json" || fail "retry changed roles"
  has "$RUN_ID" "$TD/run" && has preserved "$TD/runs/$RUN_ID/notes.md" || fail "retry archived run state"
  [ ! -e "$TD/archive" ] || fail "retry created an archive"
  [ "$(git -C "$CLONE" rev-parse HEAD)" = "$RETRY_HEAD" ] || fail "retry changed HEAD"
  [ "$(git -C "$CLONE" branch --show-current)" = feature/AB-792-next ] || fail "retry switched branch"
  ! git -C "$CLONE" rev-parse --verify --quiet refs/heads/feature/AB-792-retry >/dev/null \
    || fail "retry created a branch"
done
run "$MAIN" $TR alfa roles planner=claude-fable-5-2/xhigh
expect 0 "roles override:" "resume applies corrected roles"
run "$MAIN" $TR alfa status
expect 0 '"ticket":"AB-792"' "resume keeps ticket identity"
: > "$STUB_LOG"
run "$MAIN" env -u AGENT_COSTS_HOME $TR alfa
expect 5 "dead attempt 1 of planner" "resume launches existing clone"
has "new-session -d -s smk-alfa-planner" "$STUB_LOG" || fail "resume did not launch planner"
has "--effort 'xhigh'" "$STUB_LOG" || fail "resume ignored corrected roles"
! has "AGENT_COSTS_HOME=" "$STUB_LOG" || fail "role launch forwarded an unset AGENT_COSTS_HOME"
rm -f "$TD/session.json" "$TD/run"; rm -rf "$TD/runs/$RUN_ID"
: > "$STUB_LOG"
run "$MAIN" env AGENT_COSTS_HOME="$WORK/costs" $TR alfa
expect 5 "dead attempt 1 of planner" "relaunch with AGENT_COSTS_HOME"
has "-e AGENT_COSTS_HOME=$WORK/costs" "$STUB_LOG" || fail "role launch dropped AGENT_COSTS_HOME"
RUN_ID="$(cat "$TD/run")"
[ -n "$RUN_ID" ] || fail "relaunch wrote no run id"
rm -f "$TD/session.json" "$TD/run"; rm -rf "$TD/runs/$RUN_ID"
run "$MAIN" $TR alfa roles --clear
expect 0 "roles override cleared" "retry fixture clears override"

commit_file wip.txt wip

# ---- (14) wrapup role ----------------------------------------------------------------------------
case_mark "(14) wrapup role"
BR="$(jq -r .branch "$TD/team.json")"
RUN_ID=alfa-20261004-000000; echo "$RUN_ID" > "$TD/run"; mkdir -p "$TD/runs/$RUN_ID"
RD="$TD/runs/$RUN_ID"
rm -f "$TD/session.json"; rm -rf "$TD/lock" "$TD/acked"
git -C "$CLONE" push --quiet origin "$BR"
Q="$(git -C "$CLONE" rev-parse HEAD)"
TGT0="$(git -C "$CLONE" ls-remote origin refs/heads/develop | cut -f1)"
summary() { printf 'target_rev: %s\n## Planowanie\nok\n' "$1" > "$RD/wrapup-1.md"; }
mkrec coder "$Q"; mkrec qa "$Q"
session wrapup 1 "$Q"
commit_file .agents/memory/errors.md "lesson"
W1="$(git -C "$CLONE" rev-parse HEAD)"; point "$W1"
summary "$TGT0"; pr_w "$W1"
R=$(record --verdict done --pr 8371 --artifacts "$RD/wrapup-1.md")
run "$MAIN" $TR alfa check "$R"
expect 0 "valid:" "wrapup memory-only commit"
summary ""
run "$MAIN" $TR alfa check "$R"
expect 4 "target_rev" "wrapup summary without target_rev"
summary "$TGT0"
jq '.pr_id = null' "$R" > "$WORK/r.json" && mv "$WORK/r.json" "$R"
run "$MAIN" $TR alfa check "$R"
expect 4 "PR identity mismatch" "wrapup record without --pr"
commit_file src2.txt code
W2="$(git -C "$CLONE" rev-parse HEAD)"; point "$W2"; pr_w "$W2"
R=$(record --verdict done --pr 8371 --artifacts "$RD/wrapup-1.md")
run "$MAIN" $TR alfa check "$R"
expect 4 "outside .agents/memory/" "wrapup touched code"
# The standards file without this run's TeamLead, and another docs path: each a wrapup commit on Q.
point "$Q"; commit_file docs/coding-standards.md "# Coding standards"
W3="$(git -C "$CLONE" rev-parse HEAD)"; point "$W3"; pr_w "$W3"
R=$(record --verdict done --pr 8371 --artifacts "$RD/wrapup-1.md")
run "$MAIN" $TR alfa check "$R"
expect 4 "docs/coding-standards.md without this run's TeamLead" "wrapup touched the standards file without a lead"
point "$Q"; commit_file docs/other.md "other"
W4="$(git -C "$CLONE" rev-parse HEAD)"; point "$W4"; pr_w "$W4"
R=$(record --verdict done --pr 8371 --artifacts "$RD/wrapup-1.md")
run "$MAIN" $TR alfa check "$R"
expect 4 "outside .agents/memory/" "wrapup touched another docs path"
point "$Q"; pr_w "$Q"
R=$(record --verdict done --pr 8371 --artifacts "$RD/wrapup-1.md")
run "$MAIN" $TR alfa check "$R"
expect 0 "valid:" "wrapup with nothing to save"
rm -f "$RD"/wrapup-1-*.json "$TD/session.json"

# ---- (15) team-merge-check with wrapup -----------------------------------------------------------
case_mark "(15) team-merge-check with wrapup"
MC="bash .claude/lib/team-merge-check.sh"
run "$MAIN" $MC alfa
expect 3 "wrapup not done" "merge-check before wrapup"
session wrapup 1 "$Q"
run "$MAIN" $MC alfa
expect 3 "still live" "merge-check while a role is live"
rm -f "$TD/session.json"
point "$W1"; mkrec wrapup "$W1"; summary "$TGT0"; merge_at "$W1"
run "$MAIN" $MC alfa
expect 0 "VERDICT: ok" "merge-check after wrapup"
grep -qxF "HARNESS_MAIN=$(git -C "$MAIN" rev-parse --show-toplevel)" "$TD/merge-check-build.log" \
  || fail "build_check did not see HARNESS_MAIN = the main checkout: $(cat "$TD/merge-check-build.log")"
# The line gains the same memory file after the wrapup's target_rev.
mkdir -p "$MAIN/.agents/memory" && echo "other team" > "$MAIN/.agents/memory/errors.md"
git -C "$MAIN" add .agents/memory/errors.md && git -C "$MAIN" commit --quiet -m "other team memory"
git -C "$MAIN" push --quiet origin HEAD:develop
TGT1="$(git -C "$MAIN" rev-parse HEAD)"
merge_at "$W1" "$TGT1"
run "$MAIN" $MC alfa
expect 3 "memory overlap: .agents/memory/errors.md" "merge-check memory overlap"
ov_review alfa "file: .agents/memory/errors.md"
run "$MAIN" $MC alfa --memory-reviewed
expect 0 "memory overlap reviewed" "merge-check overlap reviewed"
echo "PASS [merge-check overlap reviewed]"
summary 0000000000000000000000000000000000000000
run "$MAIN" $MC alfa --memory-reviewed
expect 3 "unknown or not comparable" "merge-check unknown target_rev"
summary "$TGT0"
commit_file .agents/memory/errors.md "supervisor fix"
F1="$(git -C "$CLONE" rev-parse HEAD)"; point "$F1"; merge_at "$F1" "$TGT1"
run "$MAIN" $MC alfa
expect 3 "not the wrapup revision" "merge-check fix on top without flag"
ov_review alfa "file: .agents/memory/errors.md"
run "$MAIN" $MC alfa --memory-reviewed
expect 0 "supervisor memory fix after wrapup" "merge-check fix on top reviewed"
commit_file src3.txt code
F2="$(git -C "$CLONE" rev-parse HEAD)"; point "$F2"; merge_at "$F2" "$TGT1"
run "$MAIN" $MC alfa --memory-reviewed
expect 3 "outside .agents/memory/" "merge-check code on top of wrapup"
run "$MAIN" $MC alfa --bogus
expect 2 "Usage:" "merge-check bad flag"
# A supervisor fix touching the standards file, with no accepted standards item: still refused.
point "$F1"; commit_file docs/coding-standards.md "# Coding standards"
F3="$(git -C "$CLONE" rev-parse HEAD)"; point "$F3"; merge_at "$F3" "$TGT1"
run "$MAIN" $MC alfa --memory-reviewed
expect 3 "outside .agents/memory/" "merge-check standards fix without an accepted item"
# This run's lead accepted a rule `x` with a promotion; the wrapup wrote it as CS-2 with its pointer.
rule() { printf '### CS-%s — %s\n- Enforced by: review\n- Applies to: all\n- Example: a.sh:1\n- Why: %s' "$1" "$2" "$3"; }
std() { printf '# Coding standards\n\n## Rules\n\n'; rule 1 a a; printf '\n\n'; rule "$1" x y; }
pat() { printf '# Memory: Patterns\n\n## Format\n\n## Old (2026-01-01) — promoted to docs/coding-standards.md CS-%s' "$1"; }
jq -n --arg t "$(printf 'x\n- Enforced by: review\n- Applies to: all\n- Example: a.sh:1\n- Why: y')" \
  '{run: "alfa-20261004-000000", for: "wrapup_proposals-1_1.json",
    items: [{id: "memory-1", kind: "memory", decision: "accept", why: "w", group: "B",
             target: "docs/coding-standards.md", section: "Rules", text: $t, evidence: "a.sh:1",
             promotes: "## Old (2026-01-01)", promotes_sha256: ("0" * 64)}]}' > "$RD/teamlead-wrapup-1.json"
point "$Q"; commit_file docs/coding-standards.md "$(std 2)"; commit_file .agents/memory/patterns.md "$(pat 2)"
W5="$(git -C "$CLONE" rev-parse HEAD)"; point "$W5"; mkrec wrapup "$W5"; summary "$TGT0"
mkdir -p "$MAIN/docs"
{ printf '# Coding standards\n\n## Rules\n\n'; rule 1 a a; printf '\n\n'; rule 2 y y; printf '\n'; } > "$MAIN/docs/coding-standards.md"
git -C "$MAIN" add docs/coding-standards.md && git -C "$MAIN" commit --quiet -m "other team standard"
git -C "$MAIN" push --quiet origin HEAD:develop
TGT2="$(git -C "$MAIN" rev-parse HEAD)"
merge_at "$W5" "$TGT2"
run "$MAIN" $MC alfa
expect 3 "memory overlap: docs/coding-standards.md" "merge-check standards overlap"
commit_file docs/coding-standards.md "$(std 3)"
F5="$(git -C "$CLONE" rev-parse HEAD)"; point "$F5"; merge_at "$F5" "$TGT2"
ov_review alfa "file: docs/coding-standards.md" "symbol: Coding standards" "symbol: Rules" "symbol: CS-1 — a"
run "$MAIN" $MC alfa --memory-reviewed
expect 3 "standards item not intact after the merge" "merge-check renumbered rule with a stale pointer"
commit_file .agents/memory/patterns.md "$(pat 3)"
F6="$(git -C "$CLONE" rev-parse HEAD)"; point "$F6"; merge_at "$F6" "$TGT2"
run "$MAIN" $MC alfa --memory-reviewed
expect 0 "VERDICT: ok" "merge-check renumbered rule with its pointer"
echo "PASS [merge-check renumbered rule with its pointer]"
# The wrapup rendered on TGT2 (standards-render.json); the line then changed both standards paths
# (TGS2) and a resumed attempt's summary says TGS2: the overlap is judged from the recorded base.
printf '\n- line edit\n' >> "$MAIN/docs/coding-standards.md"; printf 'line patterns\n' > "$MAIN/.agents/memory/patterns.md"
git -C "$MAIN" add docs/coding-standards.md .agents/memory/patterns.md
git -C "$MAIN" commit --quiet -m "line standards again"; git -C "$MAIN" push --quiet origin HEAD:develop
TGS2="$(git -C "$MAIN" rev-parse HEAD)"
rrec() { jq -n --arg r "$RUN_ID" --arg q "$Q" --arg t "$TGT2" --argjson p "$1" \
  '{run: $r, qa_rev: $q, item: "memory-1", target_rev: $t, promotes: $p}' > "$RD/standards-render.json"; }
point "$W5"; mkrec wrapup "$W5"; summary "$TGS2"; merge_at "$W5" "$TGS2"
ov_review alfa "file: .agents/memory/patterns.md" "file: docs/coding-standards.md" \
  "symbol: Coding standards" "symbol: Rules" "symbol: CS-1 — a"
run "$MAIN" $MC alfa
expect 0 "VERDICT: ok" "merge-check without standards-render.json judges on the summary's target_rev"
rrec true
run "$MAIN" $MC alfa
expect 3 "memory overlap: .agents/memory/patterns.md docs/coding-standards.md changed" \
  "merge-check standards overlap from standards-render.json (promotion)"
rrec false
run "$MAIN" $MC alfa
expect 3 "memory overlap: docs/coding-standards.md changed" "merge-check standards overlap from standards-render.json (no promotion)"
rm -f "$RD/standards-render.json"; summary "$TGT0"
git -C "$MAIN" push --quiet --force origin "$TGT2:refs/heads/develop"
git -C "$MAIN" switch --quiet -C "$(git -C "$MAIN" branch --show-current)" "$TGT2"
rm -f "$RD/teamlead-wrapup-1.json"
unset MERGE_SHA; rm -f "$RD"/wrapup-1-1.json*; point "$Q"

# ---- (15b) ADO cross-run overlap (#410) ----------------------------------------------------------
# The team edits line 2 of two seeded prompt files, the line appends to them: a clean merge, but a
# place both changed. Refused with the pinned record command, this run's auto-merge gate result
# dropped; a record clears exactly the reviewed places.
case_mark "(15b) ADO overlap refusal"
AM="bash .claude/lib/team-automerge-check.sh"
OF1=.claude/team/prompts/retro-run.md; OF2=.claude/team/prompts/cli.md
STORE="$MAIN/.agents/team/watch/automerge/alfa.json"
line_push() {  # line_push <path> <text> — the line appends <text> to <path>
  printf '%s\n' "$2" >> "$MAIN/$1"
  git -C "$MAIN" add "$1" && git -C "$MAIN" commit --quiet -m "line edit $1"
  git -C "$MAIN" push --quiet origin HEAD:develop
}
merges_clean() {  # merges_clean <target sha> — the team side and the line still merge
  git -C "$CLONE" fetch --quiet origin develop
  git -C "$CLONE" merge-tree --write-tree "$W6" "$1" >/dev/null || fail "(15b) fixture conflicts"
}
point "$Q"
for f in "$OF1" "$OF2"; do
  [ "$(wc -l < "$CLONE/$f")" -ge 6 ] || fail "(15b) fixture: $f is not a seeded file of 6+ lines"
  awk 'NR == 2 {$0 = "ov team edit"} 1' "$CLONE/$f" > "$WORK/ov.tmp" && mv "$WORK/ov.tmp" "$CLONE/$f"
done
git -C "$CLONE" commit --quiet -am "ov edits"
Q2="$(git -C "$CLONE" rev-parse HEAD)"; mkrec qa "$Q2"
commit_file .agents/memory/ov.md lesson
W6="$(git -C "$CLONE" rev-parse HEAD)"; point "$W6"; mkrec wrapup "$W6"
TGB="$(git -C "$MAIN" rev-parse HEAD)"; summary "$TGB"

line_push ov-line.txt x
TG1="$(git -C "$MAIN" rev-parse HEAD)"; merge_at "$W6" "$TG1"
run "$MAIN" $MC alfa
expect 0 "VERDICT: ok" "(15b) ADO disjoint run passes"
grep -qx 'overlap: none' "$WORK/out" || fail "(15b) ADO disjoint run passes: no 'overlap: none' line"
echo "PASS [(15b) ADO disjoint run passes]"

line_push "$OF1" "ov line edit"
TG2="$(git -C "$MAIN" rev-parse HEAD)"; merges_clean "$TG2"; merge_at "$W6" "$TG2"
mkdir -p "$(dirname "$STORE")"
jq -n --arg s "$W6" --arg t "$TG2" --arg r "$RUN_ID" \
  '{pr_id: 8371, source: $s, target: $t, run: $r, at: "x"}' > "$STORE"
run "$MAIN" $AM alfa --recheck 8371
expect 0 "RECHECK: ok" "(15b) the earlier gate result is usable"
run "$MAIN" $MC alfa
expect 3 "overlap: review due — 1 places — refused; record a review" "(15b) ADO overlap refusal"
has "file: $OF1" "$WORK/out" || fail "(15b) ADO overlap refusal: the place is not named"
has "project:cand: $OF1" "$WORK/out" || fail "(15b) ADO overlap refusal: no candidate location"
has "project:line:develop: $OF1" "$WORK/out" || fail "(15b) ADO overlap refusal: no line location"
has "list: " "$WORK/out" || fail "(15b) ADO overlap refusal: no list digest"
has "bash .claude/lib/team-overlap.sh record alfa --source $W6 --target $TG2 --list" "$WORK/out" \
  || fail "(15b) ADO overlap refusal: the record command is not pinned"
[ ! -f "$STORE" ] || fail "(15b) refusal kept this run's auto-merge gate result"
run "$MAIN" $AM alfa --recheck 8371
expect 1 "RECHECK: no — no gate result for run" "(15b) recheck after a refused overlap"
echo "PASS [(15b) ADO overlap refusal]"
echo "PASS [(15b) recheck after a refused overlap]"
# Another run's gate result is not this run's to drop.
jq -n --arg s "$W6" --arg t "$TG2" '{pr_id: 8371, source: $s, target: $t, run: "other-run", at: "x"}' > "$STORE"
run "$MAIN" $MC alfa
expect 3 "overlap: review due" "(15b) refusal with another run's gate result"
[ -f "$STORE" ] || fail "(15b) refusal removed another run's auto-merge gate result"
rm -f "$STORE"

# rec_printed <label> — run the record command the last refusal printed, as is.
rec_printed() {
  local c
  c="$(grep -m1 'bash .claude/lib/team-overlap.sh record alfa ' "$WORK/out" | sed -e 's/^ *//' \
    -e 's/<who>/smoke/' -e 's/"<what you read>"/"read both edits"/')"
  [ -n "$c" ] || fail "$1: no record command printed"
  run "$MAIN" bash -c "$c"
  expect 0 "recorded" "$1"
}
rec_printed "(15b) the printed record command"
run "$MAIN" $MC alfa
expect 0 "VERDICT: ok" "(15b) a recorded review passes"
has "overlap: reviewed — 1 places" "$WORK/out" || fail "(15b) a recorded review passes: no reviewed line"
echo "PASS [(15b) a recorded review passes]"

line_push "$OF2" "ov line edit"
TG3="$(git -C "$MAIN" rev-parse HEAD)"; merges_clean "$TG3"; merge_at "$W6" "$TG3"
run "$MAIN" $MC alfa
expect 3 "overlap: review due — 1 places" "(15b) a new place is due again"
has "file: $OF2" "$WORK/out" || fail "(15b) a new place is due again: the new place is not named"
grep -q "^file: $OF1 .*\[reviewed\]\$" "$WORK/out" \
  || fail "(15b) a new place is due again: the reviewed place is not shown [reviewed]"
echo "PASS [(15b) a new place is due again]"
rec_printed "(15b) record the new place"

# A discoverable peer clone with no runner anchor: a side the check cannot read.
GHOST="$WORK/main-ghost"
[ ! -e "$MAIN/.agents/team/anchors/ghost.json" ] || fail "(15b) fixture: ghost has an anchor"
mkdir -p "$GHOST/.agents/team"
jq -n '{team: "ghost", ticket: "G-1", branch: "feature/G-1-x", line: "develop"}' > "$GHOST/.agents/team/team.json"
run "$MAIN" $MC alfa
expect 3 "overlap: unresolved — peer ghost: clone" "(15b) ADO unresolved peer"
has "has no runner anchor" "$WORK/out" || fail "(15b) ADO unresolved peer: no cause"
has "record a review" "$WORK/out" || fail "(15b) ADO unresolved peer: no record hint"
GD="$(sed -n 's/^list: //p' "$WORK/out")"
[ -n "$GD" ] || fail "(15b) ADO unresolved peer: no list digest"
has "bash .claude/lib/team-overlap.sh record alfa --source $W6 --target $TG3 --list $GD" "$WORK/out" \
  || fail "(15b) ADO unresolved peer: the record command is not pinned"
rec_printed "(15b) record the unresolved peer"
run "$MAIN" $MC alfa
expect 0 "VERDICT: ok" "(15b) a recorded unresolved entry passes"
echo "PASS [(15b) ADO unresolved peer]"
rm -r "$GHOST"

# ---- (15c) ADO recheck under an enforced merge policy (#453) ---------------------------------------
# The recheck right before the completion runs the merge policy gate: an unanswered ask refuses; the
# Operator's typed approve, recorded by the Supervisor, passes. The (16) reset below drops the policy.
case_mark "(15c) ADO recheck under enforce"
jq '.teams.policy.merge = {"mode": "enforce"}' "$MAIN/.claude/project-profile.json" > "$WORK/prof.15c" \
  && mv "$WORK/prof.15c" "$MAIN/.claude/project-profile.json"
git -C "$MAIN" add .claude/project-profile.json && git -C "$MAIN" commit --quiet -m "policy: enforce"
git -C "$MAIN" push --quiet origin HEAD:develop
TG4="$(git -C "$MAIN" rev-parse HEAD)"
commit_file .github/w.yml "on: push"
Q3="$(git -C "$CLONE" rev-parse HEAD)"; point "$Q3"; mkrec qa "$Q3"; mkrec wrapup "$Q3"
# The runner's anchor fields the evaluator checks (team-run.sh writes run and mode at a launch).
AF="$MAIN/.agents/team/anchors/alfa.json"
jq --slurpfile t "$TD/team.json" --arg r "$RUN_ID" '.ticket = $t[0].ticket | .branch = $t[0].branch
  | .line = $t[0].line | .run = $r | .mode = ($t[0].mode // "brainstorm") | del(.mismatch)' "$AF" > "$WORK/anc" \
  && mv "$WORK/anc" "$AF"
jq -n --arg s "$Q3" --arg t "$TG4" --arg r "$RUN_ID" '{pr_id: 8371, source: $s, target: $t, run: $r, at: "x"}' > "$STORE"
run "$MAIN" $AM alfa --recheck 8371
expect 1 "RECHECK: no — merge policy: refused — ask" "(15c) enforce: recheck refuses an unanswered ask"
echo "PASS [(15c) enforce: recheck refuses an unanswered ask]"
CID="$(jq -r '.cards[-1].id' "$MAIN/.agents/team/merge-policy/alfa-$RUN_ID.json")"
smoke_operator_types u-15c "alfa $CID approve"
run "$MAIN" env TEAM_SESSION_ROLE=Supervisor bash .claude/lib/team-merge-policy.sh alfa answer --text "alfa $CID approve"
expect 0 "recorded: alfa $CID approve" "(15c) the Operator's typed approve is recorded"
run "$MAIN" $AM alfa --recheck 8371
expect 0 "RECHECK: ok" "(15c) enforce: recheck passes an approved revision"
echo "PASS [(15c) enforce: recheck passes an approved revision]"
# #639: under always-ask the stored result is not enough — a later gate that failed leaves it in place.
L="level 3: recheck refuses when the newest gate attempt is not green"
ATT="$MAIN/.agents/team/watch/automerge/alfa.attempt.json"; rm -f "$ATT"
run "$MAIN" $AM alfa --recheck 8371
expect 0 "RECHECK: ok" "$L (no level file, no attempt: as before)"
printf '.claude/personal.local.json\n' >> "$MAIN/.git/info/exclude"
printf '{"level":3}\n' > "$MAIN/.claude/personal.local.json"
run "$MAIN" $AM alfa --recheck 8371
expect 1 "RECHECK: no — merge policy: refused — ask" "$L (unanswered)"
CID="$(jq -r '.cards[-1].id' "$MAIN/.agents/team/merge-policy/alfa-$RUN_ID.json")"
run "$MAIN" env TEAM_SESSION_ROLE=Supervisor bash .claude/lib/team-merge-policy.sh alfa sent "$CID"
smoke_operator_types u-15d merge human
run "$MAIN" env TEAM_SESSION_ROLE=Supervisor bash .claude/lib/team-merge-policy.sh alfa answer --text merge
expect 0 "recorded: alfa $CID approve" "$L (the word)"
attempt15() { jq -n --arg r "$1" --arg s "$2" --arg w "$3" '{id: "x", run: $r, state: $s, reason: $w}' > "$ATT"; }
run "$MAIN" $AM alfa --recheck 8371
expect 1 "RECHECK: no — newest gate attempt is not green (no attempt of this run)" "$L (no attempt)"
attempt15 "$RUN_ID" no "merge-check: VERDICT: fail"
run "$MAIN" $AM alfa --recheck 8371
expect 1 "RECHECK: no — newest gate attempt is not green (merge-check: VERDICT: fail)" "$L"
# That refusal cleared nothing, so the Operator can still hold the card.
smoke_operator_types u-15e hold human
run "$MAIN" env TEAM_SESSION_ROLE=Supervisor bash .claude/lib/team-merge-policy.sh alfa answer --text hold
expect 0 "recorded: alfa $CID hold" "$L (a hold after the refusal)"
smoke_operator_types u-15f merge human
run "$MAIN" env TEAM_SESSION_ROLE=Supervisor bash .claude/lib/team-merge-policy.sh alfa answer --text merge
expect 0 "recorded: alfa $CID approve" "$L (the word again)"
attempt15 other-run yes ""
run "$MAIN" $AM alfa --recheck 8371
expect 1 "RECHECK: no — newest gate attempt is not green" "$L (another run)"
attempt15 "$RUN_ID" yes ""
run "$MAIN" $AM alfa --recheck 8371
expect 0 "RECHECK: ok" "$L (green)"
echo "PASS [$L]"
rm -f "$ATT" "$MAIN/.claude/personal.local.json"
rm -f "$STORE" "$MAIN/.claude/claude-profile" "$MAIN/.agents/team/registry/Supervisor.json"

# Reset for (16), as the (15) reset does.
git -C "$MAIN" push --quiet --force origin "$TGB:refs/heads/develop"
git -C "$MAIN" switch --quiet -C "$(git -C "$MAIN" branch --show-current)" "$TGB"
mkrec qa "$Q"; rm -f "$RD"/wrapup-1-1.json*; unset MERGE_SHA; summary "$TGT0"; point "$Q"

# ---- (16) hook, notes, unlock, static checks -----------------------------------------------------
case_mark "(16) hook, notes, unlock, static checks"
session wrapup 1 "$Q"
hook "$CLONE" '{"tool_input":{"file_path":".agents/memory/errors.md"}}'
expect 0 "" "guard lets wrapup write memory"
session coder 1 "$Q"
hook "$CLONE" '{"tool_input":{"file_path":".agents/memory/errors.md"}}'
expect 2 "written by the wrapup role only" "guard still blocks coder"
rm -f "$TD/session.json"
NF="$(cd "$CLONE" && . .claude/lib/team-lib.sh && team_notes_init alfa-notes-check)"
[ "$(grep '^## ' "$NF" | tr '\n' '|')" = "## Unattended decisions|## Learnings|## Follow-ups|## Blockers|" ] \
  || fail "notes headings: $(grep '^## ' "$NF" | tr '\n' '|')"
mkdir "$TD/lock"
run "$MAIN" $TR alfa unlock
expect 1 "no pid recorded" "unlock without a pid"
echo $$ > "$TD/lock/pid"
run "$MAIN" $TR alfa unlock
expect 1 "is alive" "unlock a live runner"
echo 999999 > "$TD/lock/pid"; touch -t "$(epoch_fmt "$(( $(date +%s) - 60 ))" +%Y%m%d%H%M.%S)" "$TD/lock"
# No reader of the lock's age (stat failing, Python refusing st_mtime): refused, the lock stays.
PY3="$(command -v python3)"
printf '#!/bin/sh\nexit 1\n' > "$WORK/bin/stat"
printf '#!/bin/sh\ncase "$*" in *st_mtime*) exit 1 ;; esac\nexec "%s" "$@"\n' "$PY3" > "$WORK/bin/python3"
chmod +x "$WORK/bin/stat" "$WORK/bin/python3"
run "$MAIN" $TR alfa unlock
rm -f "$WORK/bin/stat" "$WORK/bin/python3"
expect 1 "its age cannot be read" "(u) unlock refuses an unreadable lock age"
[ -f "$TD/lock/pid" ] || fail "(u) unlock refuses an unreadable lock age: the lock is gone"
run "$MAIN" $TR alfa unlock
expect 0 "removed stale lock" "unlock a dead runner"
[ ! -e "$TD/lock" ] || fail "unlock left the lock"
run "$MAIN" bash .claude/lib/team-run.sh
expect 2 "Exit:" "team-run usage prints exit codes"
[ "$(wc -l < "$SRC/.claude/lib/team-snapshot.sh")" -lt 500 ] || fail "team-snapshot.sh reached 500 lines"
bad="$(grep -o '{{[A-Z_]*}}' "$SRC/.claude/team/prompts/wrapup.md" | sort -u \
  | grep -vxE '\{\{(TEAM|TICKET|BRANCH|LINE|BASE_SHA|RUN|ATTEMPT|PLAN|SPEC|PR|ORG_URL|QA_REPORT|BUILD_CHECK|TEST_GATE|TRACKER_READ|TRACKER_WRAPUP|TRACKER_TASK|PR_HOST_KIND|PR_HOST|PR_CREATE|PR_CREATE_READY|PR_PUBLISH|PR_BODY_GET|PR_BODY_SET|PR_TOOL|GATES_NOTE|RUN_DIR|ROUND|REWORK|ORIGIN_TICKET)\}\}' || true)"
[ -z "$bad" ] || fail "wrapup prompt has unrendered keys: $bad"
! grep -nE -- "-t =[a-z<]" "$SRC/.agents/reference/team-pipeline.md" \
  || fail "unquoted tmux -t =NAME in docs"

# ---- (17) snapshot: skill trail, sub-agent runs, role transcript, resume hint ---------------------
case_mark "(17) snapshot: skill trail, sub-agent ru"
CL2="$WORK/claude2"; mkdir -p "$CL2/s2/subagents" "$MAIN/.claude/agents"
cp "$SRC/.claude/agents/correctness-reviewer.md" "$MAIN/.claude/agents/"
skill_line() {  # skill_line <ts> <skill>
  jq -cn --arg t "$1" --arg s "$2" '{type: "assistant", timestamp: $t,
    message: {model: "m", content: [{type: "tool_use", name: "Skill", input: {skill: $s}}]}}'
}
{ jq -cn '{type: "user", timestamp: "2026-10-04T10:00:00Z",
    message: {content: "<command-message>prime</command-message>\n<command-name>/prime</command-name>"}}'
  skill_line 2026-10-04T10:01:00Z check-implementation
  skill_line 2026-10-04T10:02:00Z gates:verify-implementation; } > "$CL2/s2.jsonl"
echo '{"type":"assistant","message":{"model":"m","stop_reason":"end_turn"}}' > "$CL2/s2/subagents/agent-b1.jsonl"
echo '{"agentType":"correctness-reviewer","description":"finder"}' > "$CL2/s2/subagents/agent-b1.meta.json"
echo '{"type":"assistant","message":{"model":"m"}}' > "$CL2/s3.jsonl"
export TEAM_DASH_PROJECT_DIR="$CL2" TEAM_DASH_SESSION=s2
snap "skill trail" '(.supervisor.skills | map(.skill)) == ["/prime","/check-implementation","/gates:verify-implementation"]
  and (.subagents[] | select(.id == "b1") | .owner == "/check-implementation"
       and .runs[0] == {skill: "/code-review", how: "preloaded"})'
TEAM_DASH_SESSION=s3 snap "no skill starts" '.supervisor.skills == [] and (.errors | all(test("skill") | not))'
chmod 000 "$CL2/s3.jsonl"
TEAM_DASH_SESSION=s3 snap "unreadable transcript" '(.supervisor.skills // null) == null and (.errors | length > 0)'
chmod 644 "$CL2/s3.jsonl"

sub_tool() {  # <id> <tool> <result id | ->
  { jq -cn '{type: "assistant", timestamp: "2026-10-06T00:00:00Z",
      message: {model: "m", content: [{type: "thinking", thinking: "checking"}]}}'
    jq -cn --arg id "call-$1" --arg tool "$2" '{type: "assistant",
      message: {model: "m", stop_reason: "tool_use",
        content: [{type: "tool_use", id: $id, name: $tool, input: {}}]}}'
    if [ "$3" != - ]; then
      jq -cn --arg id "$3" '{type: "user", message: {
        content: [{type: "tool_result", tool_use_id: $id, content: "returned"}]}}'
    fi; } > "$CL2/s2/subagents/agent-$1.jsonl"
}
sub_stale() { touch -t "$(epoch_fmt "$(( $(date +%s) - $2 ))" +%Y%m%d%H%M.%S)" "$CL2/s2/subagents/agent-$1.jsonl"; }
sub_tool handback SubagentHandback call-handback
snap "fresh handback" 'any(.subagents[]; .id == "handback" and .status == "done")'
sub_stale handback 600
snap "stale handback" 'any(.subagents[]; .id == "handback" and .status == "done")
  and any(.events[]; .text == "finished agent")'
sub_tool unreturned SubagentHandback -
snap "fresh unreturned handback" 'any(.subagents[]; .id == "unreturned" and .status == "running")'
sub_stale unreturned 600
sub_tool failed SubagentHandback call-failed
jq -c 'if .type == "user" then .message.content[0].is_error = true else . end' \
  "$CL2/s2/subagents/agent-failed.jsonl" > "$WORK/failed-handback"
mv "$WORK/failed-handback" "$CL2/s2/subagents/agent-failed.jsonl"
snap "fresh failed handback" 'any(.subagents[]; .id == "failed" and .status == "running")'
sub_stale failed 600
sub_tool wrong-id SubagentHandback other-call; sub_stale wrong-id 600
sub_tool pending Bash -; sub_stale pending 600
echo '{"type":"assistant","message":{"model":"m","content":[]}}' \
  > "$CL2/s2/subagents/agent-abandoned.jsonl"
sub_stale abandoned 600
echo '{"type":"assistant","message":{"model":"m","content":[]}}' \
  > "$CL2/s2/subagents/agent-active.jsonl"
sub_tool resumed SubagentHandback call-resumed
echo '{"type":"assistant","message":{"model":"m","content":[]}}' \
  >> "$CL2/s2/subagents/agent-resumed.jsonl"
sub_stale resumed 600
sub_stale b1 600
snap "sub-agent status rules" '
  (.subagents | map({key: .id, value: .status}) | from_entries) as $s
  | $s.handback == "done" and $s.b1 == "done" and $s.unreturned == "idle"
    and $s["wrong-id"] == "idle" and $s.failed == "idle"
    and $s.abandoned == "idle" and $s.resumed == "idle"
    and $s.active == "running" and $s.pending == "running"'
sub_stale pending 3700
snap "expired pending tool" 'any(.subagents[]; .id == "pending" and .status == "idle")'
for n in $(seq 1 14); do
  sub_tool "finished-$n" SubagentHandback "call-finished-$n"
  sub_stale "finished-$n" "$((180 + n))"
done
# Finishes < 10 min always stay; only the two older ones fall beyond the cap.
snap "fresh finishes beat the cap" '
  (.subagents | map(select(.status == "done")) | length) == 14
  and (.subagents | map(select(.status != "done")) | length) == 7
  and any(.errors[]; . == "subagents: 2 older finished hidden")'
for n in $(seq 1 14); do rm -f "$CL2/s2/subagents/agent-finished-$n.jsonl"; done
# No snap below reads .subagents: point the dashboard at a small sibling (same parent as $CL2, where
# the snapshot looks for the clone's transcripts), so each snap parses one transcript, not ten.
CL2S="$WORK/claude2s"; mkdir -p "$CL2S"; cp "$CL2/s2.jsonl" "$CL2S/"; export TEAM_DASH_PROJECT_DIR="$CL2S"

# The clone's transcripts live beside the supervisor's project dir, named after the clone path.
WR='(.teams[0].roles[] | select(.role == "wrapup")'
# The snapshot sees the clone path git resolves (/private/var on macOS), not the mktemp spelling.
CP="$WORK/$(. "$SRC/.claude/lib/team-lib.sh" && team_project_slug "$(cd "$CLONE" && pwd -P)")"; mkdir -p "$CP"
role_t() {  # role_t <file> <first prompt>
  { jq -cn --arg p "$2" '{type: "user", timestamp: "2026-10-03T00:00:00.5Z", message: {content: $p}}'
    skill_line 2026-10-03T00:01:00Z execute; } > "$CP/$1.jsonl"
}
# coder and qa are accepted in this run, so the live role is the wrapup.
session wrapup 1 "$Q"
role_t r1 "You are the wrapup of team alfa working on AB-792. Context: run \`$RUN_ID\`,
attempt \`1\`, plan x."
STUB_TMUX_ALIVE=0 STUB_PANE= snap "role transcript" "$WR"' | .skills | map(.skill)) == ["/execute"]'
role_t r2 "You are the wrapup of team alfa. run \`$RUN_ID\`, attempt \`1\`"
STUB_TMUX_ALIVE=0 STUB_PANE= snap "two role transcripts" \
  "$WR"' | .skills) == null and any(.errors[]; test("transcript not identified \\(2 candidates\\)"))'
rm -f "$CP/r2.jsonl"; role_t r1 "Unrelated session in the clone"
STUB_TMUX_ALIVE=0 STUB_PANE= snap "foreign transcript" "$WR"' | .skills) == null'
rm -f "$TD/session.json"; mkrec coder "$Q" blocked
STUB_TMUX_ALIVE=1 snap "resume hint" '.teams[0].resume_hint == "/start-team alfa"'
rm -f "$RD/coder-1-1.json"; unset TEAM_DASH_PROJECT_DIR TEAM_DASH_SESSION

# ---- (18) per-ticket roles override -------------------------------------------------------------
case_mark "(18) per-ticket roles override"
OV="$TD/roles.override.json"
RUN_ID=alfa-20261005-000000; echo "$RUN_ID" > "$TD/run"; RD="$TD/runs/$RUN_ID"; mkdir -p "$RD"
rm -f "$TD/session.json"; rm -rf "$TD/lock" "$TD/acked"
run "$MAIN" $TR alfa roles planner=claude-fable-5-2/high
expect 0 'roles override: {"planner":{"model":"claude-fable-5-2","effort":"high"}}' "roles writes"
run "$MAIN" $TR alfa roles coder=/xhigh
expect 0 '"coder":{"effort":"xhigh"}' "roles merges"
has '"model": "claude-fable-5-2"' "$OV" || fail "roles merge dropped planner"
cp "$OV" "$WORK/ov.bak"
for bad in "planner=x;y" planer=opus planner= planner "planner coder=opus" \
  coder=/hihg coder=/HIGH coder=//bypassPermissions coder=//AUTO coder=/// cli=/HIGH; do
  : > "$STUB_LOG"
  run "$MAIN" $TR alfa roles "$bad"
  expect 1 "error:" "roles rejects $bad"
  cmp -s "$OV" "$WORK/ov.bak" || fail "rejected roles entry $bad changed the file"
done
# The cli path is the TeamLead's session: its model/effort come from teams.sessions.TeamLead.
run "$MAIN" $TR alfa roles cli=opus/medium
expect 1 "the cli path is the TeamLead's session" "roles refuses a cli model/effort"
cmp -s "$OV" "$WORK/ov.bak" || fail "a refused cli entry changed the file"
run "$MAIN" $TR alfa roles cli=//manual
expect 0 '"cli":{"permission":"manual"}' "roles takes a cli permission"
cp "$WORK/ov.bak" "$OV"
run "$MAIN" $TR alfa status
expect 0 'roles override: {"planner"' "status shows the override"
for args in '' '--clear coder=/high'; do
  : > "$STUB_LOG"
  run "$MAIN" $TR alfa roles $args
  expect 2 "usage:" "roles refuses usage $args"
  cmp -s "$OV" "$WORK/ov.bak" || fail "usage refusal changed override"
done
run "$MAIN" $TR alfa roles coder=/hihg coder=/high
expect 0 '"coder":{"effort":"high"}' "validate final candidate, not intermediate entries"
echo '{"coder":{"effort":"hihg"}}' > "$OV"
run "$MAIN" $TR alfa roles coder=/xhigh
expect 0 '"effort":"xhigh"' "overwrite repairs old invalid value"
for bad in '{"planer":{"model":"opus"}}' '{"qa":{"modle":"opus"}}' '{' '{} {}' \
  '{"coder":"opus"}' '{"coder":null}'; do
  printf '%s\n' "$bad" > "$OV"; cp "$OV" "$WORK/invalid-ov.bak"; : > "$STUB_LOG"
  run "$MAIN" $TR alfa roles coder=/high
  expect 1 "roles --clear" "existing invalid override $bad"
  cmp -s "$OV" "$WORK/invalid-ov.bak" || fail "refusal rewrote old invalid override"
done
echo '{"coder":"opus"}' > "$OV"
run "$MAIN" $TR alfa roles coder=/high
expect 1 "coder is not an object" "non-object role reaches candidate validation"
cp "$WORK/ov.bak" "$OV"
cp "$CLONE/.claude/lib/team-lib.sh" "$WORK/team-lib.bak"
sed 's/TEAM_ROLES="planner coder qa wrapup"/TEAM_ROLES="planner coder qa"/' \
  "$WORK/team-lib.bak" > "$CLONE/.claude/lib/team-lib.sh"
run "$MAIN" $TR alfa roles wrapup=/high
expect 1 "unknown role wrapup" "override keys still follow old clone roles"
cmp -s "$OV" "$WORK/ov.bak" || fail "unknown clone role changed override"
mv "$CLONE/.claude/lib/team-roles.sh" "$WORK/team-roles.sh"; : > "$STUB_LOG"
run "$MAIN" $TR alfa
expect 5 "dead attempt 1 of planner" "planner launch with override"
has "-n alfa-planner --model 'claude-fable-5-2' --effort 'high' --permission-mode 'auto' -- " \
  "$STUB_LOG" || fail "planner launch lacks the override model/effort or roles.json permission"
mv "$WORK/team-roles.sh" "$CLONE/.claude/lib/team-roles.sh"
cp "$WORK/team-lib.bak" "$CLONE/.claude/lib/team-lib.sh"
rm -f "$TD/session.json"; mkrec planner "$Q"; session coder 1 "$Q"; : > "$STUB_LOG"
cp "$TD/session.json" "$WORK/session.bak"
echo '{"coder":{"model":"x; rm -rf y"}}' > "$OV"
run "$MAIN" $TR alfa
expect 1 'bad model "x; rm -rf y" for coder in ' "override value validated at launch"
has "roles.override.json" "$WORK/out" || fail "override error does not name the file"
[ "$(jq -r .attempt "$TD/session.json")" = 1 ] || fail "rejected override recorded an attempt"
has "new-session" "$STUB_LOG" && fail "rejected override launched a session"
cmp -s "$TD/session.json" "$WORK/session.bak" || fail "bad override model changed session.json"
cp "$WORK/ov.bak" "$OV"; : > "$STUB_LOG"
run "$MAIN" $TR alfa
expect 5 "dead attempt 2 of coder" "resume after fixing the override"
has "-n alfa-coder --model 'opus[1m]' --effort 'xhigh' --permission-mode 'auto' --disallowedTools" \
  "$STUB_LOG" || fail "coder lacks roles.json model/permission + override effort"
for effort in low medium high xhigh max; do
  run "$MAIN" $TR alfa roles "coder=/$effort"
  expect 0 "roles override:" "write valid effort $effort"
  session coder 1 "$Q"; : > "$STUB_LOG"
  run "$MAIN" $TR alfa
  expect 5 "dead attempt 2 of coder" "launch valid effort $effort"
  has "--effort '$effort' --permission-mode 'auto'" "$STUB_LOG" \
    || fail "launch dropped valid effort $effort"
done
# ---- (18b) permission mode: override grammar, launch line, auto preflight ------------
case_mark "(18b) permission mode: override grammar"
cp "$OV" "$WORK/effort-ov.bak"; rm -f "$OV"
run "$MAIN" $TR alfa roles coder=//manual
expect 0 'roles override: {"coder":{"permission":"manual"}}' "roles writes a permission"
run "$MAIN" $TR alfa roles coder=opus/high/auto
expect 0 '"coder":{"permission":"auto","model":"opus","effort":"high"}' "roles merges a permission"
echo '{"coder":{"permission":"dontAsk"}}' > "$OV"; cp "$OV" "$WORK/perm-ov.bak"
run "$MAIN" $TR alfa roles coder=/high
expect 1 'bad permission "dontAsk" for coder' "override file with a foreign permission"
cmp -s "$OV" "$WORK/perm-ov.bak" || fail "refusal rewrote the dontAsk override"
perm_launch() {  # perm_launch <permission> <label> [env assignment] — coder launch from a fresh attempt
  session coder 1 "$Q"; : > "$STUB_LOG"
  run "$MAIN" env "${3:-TT_SMOKE=1}" $TR alfa
  expect 5 "dead attempt 2 of coder" "$2"
  has "--permission-mode '$1' --disallowedTools" "$STUB_LOG" || fail "$2: launch lacks '$1'"
  [ "$(jq -r .permission_mode "$TD/session.json")" = "$1" ] \
    || fail "$2: session.json permission_mode $(jq -r .permission_mode "$TD/session.json")"
}
rm -f "$OV"
perm_launch auto "roles.json default auto"
! has "manual mode" "$WORK/out" || fail "auto preflight warned with the hook present"
echo '{"coder":{"permission":"manual"}}' > "$OV"
perm_launch manual "override manual"
has "--effort 'medium' --permission-mode 'manual' --disallowedTools" "$STUB_LOG" \
  || fail "override manual did not replace the roles.json auto"
! has "manual mode" "$WORK/out" || fail "an explicit manual override warned"
rm -f "$OV"
# skip-worktree: a dirty clone would read as partial work instead of a dead attempt.
git -C "$CLONE" update-index --skip-worktree .claude/hooks/guard-team-egress.sh .claude/settings.json
H="$CLONE/.claude/hooks/guard-team-egress.sh"; mv "$H" "$WORK/egress.bak"
perm_launch manual "preflight: clone without the egress hook"
has "warn: coder launches in manual mode — the clone has no guard-team-egress hook" "$WORK/out" \
  || fail "missing hook gave no manual-mode warning"
mv "$WORK/egress.bak" "$H"
# The core parser is a transitive import the guard_* loop does not see (#485).
A="$CLONE/.claude/hooks/lib/git_address.py"
git -C "$CLONE" update-index --skip-worktree .claude/hooks/lib/git_address.py
mv "$A" "$WORK/git_address.bak"
perm_launch manual "preflight: clone without the core git address parser"
has "warn: coder launches in manual mode — the clone's egress guard lacks lib/git_address.py" "$WORK/out" \
  || fail "missing git address parser gave no manual-mode warning"
mv "$WORK/git_address.bak" "$A"
git -C "$CLONE" update-index --no-skip-worktree .claude/hooks/lib/git_address.py
S="$CLONE/.claude/settings.json"; cp "$S" "$WORK/settings.bak"
jq 'del(.hooks.PreToolUse[1].hooks[0].onFailure)' "$WORK/settings.bak" > "$S"
perm_launch manual "preflight: Bash hook without onFailure block"
has 'warn: coder launches in manual mode — the clone settings.json lacks' "$WORK/out" \
  || fail "missing onFailure gave no manual-mode warning"
cp "$WORK/settings.bak" "$S"
perm_launch manual "preflight: claude 2.1.200" STUB_CLAUDE_VERSION=2.1.200
has "warn: coder launches in manual mode — claude is older than 2.1.295" "$WORK/out" \
  || fail "old claude gave no manual-mode warning"
perm_launch auto "preflight: claude 2.1.301" STUB_CLAUDE_VERSION=2.1.301
git -C "$CLONE" update-index --no-skip-worktree .claude/hooks/guard-team-egress.sh .claude/settings.json
cp "$WORK/effort-ov.bak" "$OV"
for f in '{"planer":{"model":"opus"}}' '{' '{} {}' '{"qa":{"modle":"opus"}}' \
  '{"coder":{"permission":"auto "}}' '{"cli":{"effort":"HIGH"}}' \
  '{"coder":{"effort":"hihg"}}' '{"coder":{"effort":"high\n"}}' \
  '{"coder":{"model":"opus\n"}}' '{"coder":{"effort":7}}'; do
  printf '%s\n' "$f" > "$OV"; rm -f "$TD/session.json"; session coder 1 "$Q"
  cp "$TD/session.json" "$WORK/session.bak"; : > "$STUB_LOG"
  run "$MAIN" $TR alfa; expect 1 "roles.override.json" "invalid override file $f"
  cmp -s "$TD/session.json" "$WORK/session.bak" || fail "invalid override changed session.json"
  has "new-session" "$STUB_LOG" && fail "invalid override launched a session"
  run "$MAIN" $TR alfa status
  expect 0 "roles override: invalid — " "status diagnoses invalid override $f"
  case "$f" in *'\n'*)
    has '\n" for coder' "$WORK/out" || fail "status did not JSON-escape invalid value" ;;
  esac
done
rm -f "$TD/session.json"; cp "$WORK/ov.bak" "$OV"
PL='(.teams[0].roles[] | select(.role == "planner"))'
snap "override in dashboard" "$PL"' | .model == "claude-fable-5-2" and .effort == "high"'
BASE_ROLES="$MAIN/.claude/team/roles.json"; CLONE_ROLES="$CLONE/.claude/team/roles.json"
cp "$BASE_ROLES" "$WORK/dashboard-base.bak"; cp "$CLONE_ROLES" "$WORK/dashboard-clone.bak"
jq '.teams[0].roles | map({role, model, effort})' "$WORK/snap.json" > "$WORK/config.before"
for overlay in without with; do
  if [ "$overlay" = without ]; then rm -f "$OV"; else cp "$WORK/ov.bak" "$OV"; fi
  for fixture in '{"coder":{"effort":"hihg"}}|bad effort "hihg" for coder' \
    '{"planer":{"model":"opus"}}|unknown role planer' \
    '{"plan\ner":{}}|unknown role plan er' \
    '{"qa":{"modle":"opus"}}|unknown field qa.modle' \
    '{"coder":{"model":"x;y"}}|bad model "x;y" for coder' \
    '{|not a single JSON object' '{} {}|not a single JSON object' \
    '{"coder":7}|coder is not an object' \
    '{"qa":{"effort":7}}|bad effort for qa: not a string'; do
    printf '%s\n' "${fixture%%|*}" > "$BASE_ROLES"
    reason="$(jq -Rn --arg msg "${fixture#*|}" '$msg')"
    snap "invalid base $overlay: ${fixture#*|}" \
      "(.teams[0].roles | length == 4 and all(.model == null and .effort == null))
       and any(.errors[]; startswith(\"alfa: invalid \") and contains(\"roles.json\")
         and contains($reason))"
  done
done
cp "$WORK/dashboard-base.bak" "$BASE_ROLES"
snap "base restored" '.errors | all(contains("roles.json") | not)'
jq '.teams[0].roles | map({role, model, effort})' "$WORK/snap.json" > "$WORK/config.after"
cmp -s "$WORK/config.before" "$WORK/config.after" || fail "restored base changed role config"
rm -f "$BASE_ROLES"
snap "clone base fallback" '.errors | all(contains("roles.json") | not)'
jq '.teams[0].roles | map({role, model, effort})' "$WORK/snap.json" > "$WORK/config.after"
cmp -s "$WORK/config.before" "$WORK/config.after" || fail "clone fallback changed role config"
echo '{"coder":{"effort":"hihg"}}' > "$CLONE_ROLES"
snap "bad clone base fallback" \
  '(.teams[0].roles | length == 4 and all(.model == null and .effort == null))
   and any(.errors[]; contains("main-alfa/.claude/team/roles.json") and contains("bad effort"))'
rm -f "$CLONE_ROLES"
snap "both bases missing with override" "($PL"' | .model == "claude-fable-5-2")
  and (.teams[0].roles[] | select(.role == "coder") | .model == null and .effort == "xhigh")
  and (.errors | all(contains("roles.json") | not))'
rm -f "$OV"
snap "both bases and override missing" \
  '(.teams[0].roles | length == 4 and all(.model == null and .effort == null))
   and (.errors | all(contains("roles.json") | not))'
cp "$WORK/dashboard-base.bak" "$BASE_ROLES"; cp "$WORK/dashboard-clone.bak" "$CLONE_ROLES"
cp "$WORK/ov.bak" "$OV"
echo '{' > "$OV"
snap "invalid override in dashboard" "($PL"' | .model == "opus[1m]")
  and any(.errors[]; test("roles.override.json"))'
run "$MAIN" $TR alfa roles --clear; expect 0 "roles override cleared" "roles --clear"
[ ! -e "$OV" ] || fail "roles --clear left the file"
run "$MAIN" $TR alfa roles --clear; expect 0 "cleared" "roles --clear is idempotent"
rm -f "$TD/session.json" "$RD"/planner-1-1.json*

echo "team-smoke-2: OK"
