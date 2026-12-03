#!/usr/bin/env bash
# Offline test for .claude/skills/jira/scripts/ba-tasks.mjs — the extractor /jira create --ba-spec
# runs on an approved /brainstorm-ba requirements spec: one create payload per ready Task with the
# approved body byte for byte, the parent and the labels; held Tasks and quoted or fenced examples
# stay out; every malformed or non-approved spec is refused with nothing on stdout. Nothing reaches
# Jira — the CLI is run on fixture files.
set -euo pipefail

ST=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
FX="$ST/.claude/lib/tests/fixtures/jira-ba-create"
bt() { node "$ST/.claude/skills/jira/scripts/ba-tasks.mjs" "$@"; }
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
N=0
NAME=""
fail() { echo "jira-ba-create-test: FAIL — $NAME: $*"; exit 1; }
pass() { echo "PASS $NAME"; }
run() {  # run <args…> → RC; stdout in $WORK/out, stderr in $WORK/err
  set +e; bt "$@" >"$WORK/out" 2>"$WORK/err"; RC=$?; set -e; N=$((N + 1))
}
q() { jq -e "$@" "$WORK/out" >/dev/null || fail "jq $* on: $(head -c 400 "$WORK/out")"; }
refused() {  # refused <args…> — RC 1, nothing on stdout, stderr only `ba-tasks: ` problems (a crash fails)
  run "$@"
  [ "$RC" -eq 1 ] || fail "$* → rc $RC, want 1"
  [ ! -s "$WORK/out" ] || fail "$* printed on stdout"
  [ -s "$WORK/err" ] && ! grep -qv '^ba-tasks: ' "$WORK/err" || fail "$* → stderr is not a refusal: $(cat "$WORK/err")"
}
err_has() { grep -qF -- "$1" "$WORK/err" || fail "stderr lacks '$1': $(cat "$WORK/err")"; }

NAME="two ready Tasks give two creates with verbatim bodies and the parent"
run "$FX/approved-spec.md"
[ "$RC" -eq 0 ] || fail "rc $RC: $(cat "$WORK/err")"
q '.tasks | length == 2'
q '.tasks | map(.id) == ["T1","T2"]'
for i in 0 1; do
  id=$(jq -r ".tasks[$i].id" "$WORK/out")
  jq -j ".tasks[$i].create.description" "$WORK/out" >"$WORK/desc-$id.md"
  cmp -s "$WORK/desc-$id.md" "$FX/expected/$id.md" || fail "$id description differs from expected/$id.md"
  q ".tasks[$i].create.additional_fields | fromjson | .parent == \"PROJ-100\""
  q ".tasks[$i].create.project_key == \"PROJ\" and .tasks[$i].create.issue_type == \"Task\""
done
q '.tasks[0].create.additional_fields | fromjson | .labels == ["ba","checkout"]'
q '.tasks[1].create.additional_fields | fromjson | has("labels") | not'
q '.tasks[0].create.summary == "Show the reading list count"'
q '.tasks[1].create.summary == "Export the reading list"'
pass

NAME="held Task and quoted example stay out of the creates"
q --argjson h '[{"id":"T3","title":"Share the list","size":"XH","held":"Q-1"}]' '.held == $h'
! grep -qF 'T9' "$WORK/out" || fail "T9 appears in stdout"
pass

NAME="each Task carries its Size"
q '.tasks[0].size == "M" and .tasks[1].size == "H"'
pass

NAME="--task picks one ready Task and refuses a held one"
run "$FX/approved-spec.md" --task T2
[ "$RC" -eq 0 ] || fail "--task T2 rc $RC"
q '.tasks | map(.id) == ["T2"]'
refused "$FX/approved-spec.md" --task T3
err_has T3; err_has Q-1
refused "$FX/approved-spec.md" --task T7
err_has 'no such Task'
pass

NAME="refuses a Draft or non-requirements spec"
refused "$FX/draft-spec.md"
err_has Approved
refused "$FX/design-spec.md"
err_has requirements
pass

NAME="refuses a free-form Tasks section"
refused "$FX/freeform-spec.md"
err_has 'has no "### T<n> — <title>" block'
refused "$FX/empty-tasks-spec.md"
err_has 'has no "### T<n> — <title>" block'
pass

NAME="refuses a malformed Task block"
refused "$FX/malformed-spec.md"
for id in T1 T2 T3 T4 T5 T7; do err_has "$id:"; done
err_has 'T8: empty title'
refused "$FX/malformed-spec.md" --task T6
err_has 'T1: missing - **Size:** line'; err_has 'T8: empty title'
refused "$FX/stray-spec.md"
err_has 'stray line 25'
refused "$FX/stray-spec.md" --task T1
err_has 'stray line 25'
refused "$FX/twohash-spec.md"
err_has 'stray line 25: "## T2 — Second"'
refused "$FX/twostatus-spec.md"
err_has 'status is not Approved'
refused "$FX/twotasks-spec.md"
err_has 'more than one ## Tasks section'
refused "$FX/twotasks-spec.md" --task T1
err_has 'more than one ## Tasks section'
pass

NAME="a longer fence hides an example Tasks section"
run "$FX/longfence-spec.md"
[ "$RC" -eq 0 ] || fail "rc $RC: $(cat "$WORK/err")"
q '.tasks | map(.id) == ["T1"]'
pass

NAME="the brainstorm-ba Task block example extracts"
awk 'index($0, "**Task block (no backlog or `legacy`).**") {seen=1; next}
     seen && !on && /^```/ {on=1; next}
     on && /^```[ \t]*$/ {exit}
     on' "$ST/.claude/commands/brainstorm-ba.md" >"$WORK/block.md"
[ -s "$WORK/block.md" ] || fail "no example block found in brainstorm-ba.md"
printf '# Requirements: example\n\n**Status:** Approved\n**Kind:** requirements\n\n## Tasks\n\n' >"$WORK/example.md"
cat "$WORK/block.md" >>"$WORK/example.md"
awk '/^<!-- \/body:T1 -->$/ {exit} on; /^<!-- body:T1 -->$/ {on=1}' "$WORK/block.md" >"$WORK/example-body.md"
run "$WORK/example.md"
[ "$RC" -eq 0 ] || fail "rc $RC: $(cat "$WORK/err")"
q '.tasks | map(.id) == ["T1"]'
jq -j '.tasks[0].create.description' "$WORK/out" >"$WORK/example-desc.md"
cmp -s "$WORK/example-desc.md" "$WORK/example-body.md" || fail "example description differs from its body"
pass

NAME="held-only spec exits 0 with no create"
run "$FX/held-only-spec.md"
[ "$RC" -eq 0 ] || fail "rc $RC: $(cat "$WORK/err")"
q '.tasks == [] and (.held | length) == 1'
pass

NAME="a parent key with an underscore is accepted"
sed 's/parent PROJ-100/parent OPS_CORE-42/' "$FX/approved-spec.md" >"$WORK/underscore-spec.md"
run "$WORK/underscore-spec.md"
[ "$RC" -eq 0 ] || fail "rc $RC: $(cat "$WORK/err")"
q '.tasks | map(.id) == ["T1","T2"]'
for i in 0 1; do
  q ".tasks[$i].create.additional_fields | fromjson | .parent == \"OPS_CORE-42\""
  q ".tasks[$i].create.project_key == \"OPS_CORE\""
done
pass

NAME="usage error exits 2"
run
[ "$RC" -eq 2 ] || fail "no argument → rc $RC"
run "$WORK/missing.md"
[ "$RC" -eq 2 ] || fail "missing file → rc $RC"
run "$FX/approved-spec.md" --task
[ "$RC" -eq 2 ] || fail "--task without id → rc $RC"
pass

echo "jira-ba-create-test: OK ($N checks)"
