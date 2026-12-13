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
# JBC_ONLY=<name prefix> runs the cases written before the selector plus the selected new ones.
want() { [ -z "${JBC_ONLY:-}" ] || case "$NAME" in "$JBC_ONLY"*) return 0 ;; *) return 1 ;; esac; }
rc_is() { [ "$RC" -eq "$1" ] || fail "rc $RC, want $1: $(cat "$WORK/err") $(head -c 400 "$WORK/out")"; }
keyof() {  # keyof <spec> <id> → the value of the Task's - **Key:** line (empty when none)
  awk -v h="### $2 — " 'index($0, h) == 1 {on=1; next} on && /^### / {exit}
    on && /^- \*\*Key:\*\* / {sub(/^- \*\*Key:\*\* /, ""); sub(/\r$/, ""); print}' "$1"
}
key_is() { [ "$(keyof "$1" "$2")" = "$3" ] || fail "$2 key is '$(keyof "$1" "$2")', want '$3'"; }
same() { cmp -s "$1" "$2" || fail "$1 differs from $2"; }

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

# ---- #463: criteria reader, Key receipts, lock, workstation paths, verify, jql, match, resume ----

NAME="criteria: both acceptance headings give the same list"
if want; then
  run criteria "$FX/criteria-acceptance.md"
  rc_is 0
  cp "$WORK/out" "$WORK/crit-a.json"
  q '.criteria == ["The count shows the open items.","The export is bold now.","The name keeps _escaped_ underscores."]'
  run criteria "$FX/criteria-acceptance-criteria.md"
  rc_is 0
  q '.criteria == ["The count shows the open items.","The export is bold now.","The name keeps _escaped_ underscores."]'
  jq -e --slurpfile a "$WORK/crit-a.json" '.criteria == $a[0].criteria' "$WORK/out" >/dev/null || fail "the two headings give different lists"
  pass
fi

NAME="criteria: no acceptance heading gives null"
if want; then
  run criteria "$FX/criteria-none.md"
  rc_is 0
  q '.criteria == null'
  pass
fi

NAME="criteria: a code span stays literal"
if want; then
  run criteria "$FX/criteria-codespans.md"
  rc_is 0
  q '.criteria == ["Match a\\.b exactly","Match a\\.b exactly"]'
  pass
fi

NAME="criteria: an indented list still gives its top-level items"
if want; then
  awk '/^<!-- \/body:T1 -->$/ {exit} on; /^<!-- body:T1 -->$/ {on=1}' "$FX/indented-spec.md" >"$WORK/ind.md"
  run criteria "$WORK/ind.md"
  rc_is 0
  q '.criteria == ["The count shows the open items.","The page size is 10"]'
  pass
fi

# Taken once from the untouched fixture: every claim below passes these values.
SHA1=$(bt "$FX/three-ready-spec.md" | jq -r '.tasks[] | select(.id == "T1") | .sha')
SHA2=$(bt "$FX/three-ready-spec.md" | jq -r '.tasks[] | select(.id == "T2") | .sha')

NAME="receipt: pending and key forms around a create, other bytes unchanged"
if want; then
  cp "$FX/three-ready-spec.md" "$WORK/s.md"
  export BA_TASKS_NOW=2026-12-13T10:00:00Z BA_TASKS_NONCE=0a1b2c3d
  run receipt "$WORK/s.md" T1 pending --sha "$SHA1"
  rc_is 0
  [ "$(cat "$WORK/out")" = "pending 2026-12-13T10:00:00Z 0a1b2c3d" ] || fail "stdout: $(cat "$WORK/out")"
  key_is "$WORK/s.md" T1 "pending 2026-12-13T10:00:00Z 0a1b2c3d"
  grep -A1 -xF -- '- **Key:** pending 2026-12-13T10:00:00Z 0a1b2c3d' "$WORK/s.md" | tail -n 1 | grep -qxF -- '- **Body:**' \
    || fail "the pending line is not directly before T1's - **Body:**"
  run receipt "$WORK/s.md" T1 PROJ-201 --attempt 0a1b2c3d
  rc_is 0
  key_is "$WORK/s.md" T1 "PROJ-201 (unverified)"
  grep -v '^- \*\*Key:\*\* ' "$WORK/s.md" >"$WORK/s-nokey.md" || true
  same "$WORK/s-nokey.md" "$FX/three-ready-spec.md"
  awk '{printf "%s\r\n", $0}' "$FX/three-ready-spec.md" >"$WORK/crlf.md"
  cp "$WORK/crlf.md" "$WORK/crlf-orig.md"
  crlf_sha=$(bt "$WORK/crlf.md" | jq -r '.tasks[] | select(.id == "T1") | .sha')
  run receipt "$WORK/crlf.md" T1 pending --sha "$crlf_sha"
  rc_is 0
  grep -qxF -- $'- **Key:** pending 2026-12-13T10:00:00Z 0a1b2c3d\r' "$WORK/crlf.md" || fail "the CRLF line does not end in CRLF"
  grep -v '^- \*\*Key:\*\* ' "$WORK/crlf.md" >"$WORK/crlf-nokey.md" || true
  same "$WORK/crlf-nokey.md" "$WORK/crlf-orig.md"
  unset BA_TASKS_NOW BA_TASKS_NONCE
  pass
fi

NAME="receipt: a matching clear frees the Task and a fresh claim gets a new attempt"
if want; then
  cp "$FX/three-ready-spec.md" "$WORK/s.md"
  export BA_TASKS_NOW=2026-12-13T10:00:00Z BA_TASKS_NONCE=0a1b2c3d
  run receipt "$WORK/s.md" T1 pending --sha "$SHA1"
  rc_is 0
  run receipt "$WORK/s.md" T1 clear --attempt 0a1b2c3d
  rc_is 0
  same "$WORK/s.md" "$FX/three-ready-spec.md"
  run "$WORK/s.md"
  rc_is 0
  q '.tasks | map(.id) | index("T1") != null'
  export BA_TASKS_NONCE=11111111
  run receipt "$WORK/s.md" T1 pending --sha "$SHA1"
  rc_is 0
  key_is "$WORK/s.md" T1 "pending 2026-12-13T10:00:00Z 11111111"
  refused receipt "$WORK/s.md" T1 PROJ-201 --attempt 0a1b2c3d
  err_has 'attempt'
  unset BA_TASKS_NOW BA_TASKS_NONCE
  pass
fi

NAME="replay: no receipted Task is creatable and stale or second claims are refused"
if want; then
  cp "$FX/three-ready-spec.md" "$WORK/s.md"
  export BA_TASKS_NOW=2026-12-13T10:00:00Z BA_TASKS_NONCE=0a1b2c3d
  run receipt "$WORK/s.md" T1 pending --sha "$SHA1"
  rc_is 0
  refused receipt "$WORK/s.md" T1 pending --sha "$SHA1"
  err_has 'already has'
  cp "$FX/three-ready-spec.md" "$WORK/e.md"
  run receipt "$WORK/e.md" T1 PROJ-201 --existing
  rc_is 0
  key_is "$WORK/e.md" T1 "PROJ-201 (unverified)"
  refused receipt "$WORK/e.md" T1 PROJ-203 --existing
  err_has 'already has'
  refused receipt "$WORK/e.md" T2 PROJ-201 --existing
  err_has 'held by T1'
  refused receipt "$WORK/s.md" T1 PROJ-201 --attempt ffffffff
  err_has 'attempt'
  run receipt "$WORK/s.md" T1 PROJ-201 --attempt 0a1b2c3d
  rc_is 0
  refused receipt "$WORK/s.md" T1 clear --attempt 0a1b2c3d
  err_has 'key'
  refused receipt "$WORK/s.md" T1 PROJ-209 --attempt 0a1b2c3d
  key_is "$WORK/s.md" T1 "PROJ-201 (unverified)"
  export BA_TASKS_NONCE=22222222
  run receipt "$WORK/s.md" T2 pending --sha "$SHA2"
  rc_is 0
  refused receipt "$WORK/s.md" T2 PROJ-201 --attempt 22222222
  err_has 'held by T1'
  refused "$WORK/s.md" --task T1
  err_has 'has a receipt'; err_has 'without --task'
  cp "$FX/three-pending-spec.md" "$WORK/p.md"
  run "$WORK/p.md" --task T2
  rc_is 0
  q '.tasks | map(.id) == ["T2"]'
  q '.pending == [] and .unverified == [] and .created == []'
  sed 's/^The list can be exported as a file\.$/The list can be exported as a page./' "$FX/three-ready-spec.md" >"$WORK/stale.md"
  refused receipt "$WORK/stale.md" T2 pending --sha "$SHA2"
  err_has 'changed since the dry-run'
  key_is "$WORK/stale.md" T2 ""
  awk '/^### T2 — / {on=1} /^### T3 — / {on=0} on {sub(/parent PROJ-100/, "parent PROJ-101")} {print}' "$FX/three-ready-spec.md" >"$WORK/stale2.md"
  refused receipt "$WORK/stale2.md" T2 pending --sha "$SHA2"
  err_has 'changed since the dry-run'
  cp "$FX/three-pending-spec.md" "$WORK/pu.md"
  run receipt "$WORK/pu.md" T2 PROJ-202 --existing
  rc_is 0
  run "$WORK/pu.md"
  rc_is 0
  q '.tasks | map(.id) == ["T3"]'
  q '.pending[0] == {"id":"T1","title":"Add the count","since":"2026-12-13T10:00:00Z","attempt":"0a1b2c3d"}'
  q '.unverified[0].key == "PROJ-202"'
  awk '{print} $0 == "- **Key:** PROJ-201" {print "- **Key:** PROJ-202"}' "$FX/three-after-first-spec.md" >"$WORK/twokeys.md"
  refused "$WORK/twokeys.md"
  err_has 'T1: more than one - **Key:** line'
  sed 's/^- \*\*Key:\*\* PROJ-201$/- **Key:** banana/' "$FX/three-after-first-spec.md" >"$WORK/banana.md"
  refused "$WORK/banana.md"
  err_has 'T1: bad - **Key:** line'
  unset BA_TASKS_NOW BA_TASKS_NONCE
  pass
fi

NAME="lock: a held lock is refused, a refused write leaves no lock, a linked spec is refused"
if want; then
  cp "$FX/three-ready-spec.md" "$WORK/s.md"
  mkdir "$WORK/s.md.ba-lock"
  printf '{"pid":1,"nonce":"x"}\n' >"$WORK/s.md.ba-lock/owner"
  cp "$WORK/s.md.ba-lock/owner" "$WORK/owner.bak"
  refused receipt "$WORK/s.md" T1 pending
  err_has 'ba-lock'; err_has 'pid 1'
  same "$WORK/s.md.ba-lock/owner" "$WORK/owner.bak"
  [ "$(ls -A "$WORK/s.md.ba-lock")" = "owner" ] || fail "the held lock changed: $(ls -A "$WORK/s.md.ba-lock")"
  same "$WORK/s.md" "$FX/three-ready-spec.md"
  rm "$WORK/s.md.ba-lock/owner"; rmdir "$WORK/s.md.ba-lock"
  cp "$FX/three-pending-spec.md" "$WORK/pp.md"
  refused receipt "$WORK/pp.md" T1 pending --sha "$SHA1"
  [ ! -e "$WORK/pp.md.ba-lock" ] || fail "a refused write left its lock"
  ln -s "$WORK/s.md" "$WORK/link.md"
  refused receipt "$WORK/link.md" T1 pending --sha "$SHA1"
  err_has 'symlink'
  ln "$WORK/s.md" "$WORK/hard.md"
  refused receipt "$WORK/hard.md" T1 pending --sha "$SHA1"
  err_has 'hard link'
  same "$WORK/s.md" "$FX/three-ready-spec.md"
  rm "$WORK/link.md" "$WORK/hard.md"  # later cases reuse s.md
  pass
fi

NAME="extract: a workstation path in a title, label or body is refused; URLs and repo paths pass"
if want; then
  refused "$FX/workstation-title-spec.md"
  err_has 'T1: workstation path in title'
  refused "$FX/workstation-label-spec.md"
  err_has 'T1: workstation path in label'
  refused "$FX/workstation-body-spec.md"
  err_has 'T1: workstation path in body'; err_has 'T2: workstation path in body'
  refused "$FX/workstation-code-spec.md"
  for id in T1 T2 T3; do err_has "$id: workstation path in body"; done
  refused "$FX/workstation-separator-spec.md"
  for id in T1 T2 T3; do err_has "$id: workstation path in body"; done
  run "$FX/workstation-allowed-spec.md"
  rc_is 0
  q '.tasks | map(.id) == ["T1","T2","T3"]'
  pass
fi

unverified_copy() {  # unverified_copy <name> → $WORK/<name>: three-ready with T1 at PROJ-201 (unverified)
  cp "$FX/three-ready-spec.md" "$WORK/$1"
  bt receipt "$WORK/$1" T1 PROJ-201 --existing >/dev/null
}

NAME="resume: interrupted after the first of three creates leaves exactly two to create"
if want; then
  cp "$FX/three-ready-spec.md" "$WORK/s.md"
  export BA_TASKS_NOW=2026-12-13T10:00:00Z BA_TASKS_NONCE=0a1b2c3d
  run receipt "$WORK/s.md" T1 pending --sha "$SHA1"
  rc_is 0
  run receipt "$WORK/s.md" T1 PROJ-201 --attempt 0a1b2c3d
  rc_is 0
  run verify "$WORK/s.md" T1 --issue "$FX/issue-ok.json"
  rc_is 0
  # the interruption: the next run starts from the spec alone
  run "$WORK/s.md"
  rc_is 0
  q '.tasks | map(.id) == ["T2","T3"]'
  q '.created == [{"id":"T1","title":"Add the count","key":"PROJ-201"}]'
  q '.pending == [] and .unverified == []'
  grep -v '^- \*\*Key:\*\* ' "$WORK/s.md" >"$WORK/s-nokey.md" || true
  same "$WORK/s-nokey.md" "$FX/three-ready-spec.md"
  unset BA_TASKS_NOW BA_TASKS_NONCE
  pass
fi

NAME="verify: promotes only on a full match and names each difference"
if want; then
  unverified_copy v.md
  run verify "$WORK/v.md" T1 --issue "$FX/issue-ok.json"
  rc_is 0
  q '.verified == true and .key == "PROJ-201" and .differences == []'
  key_is "$WORK/v.md" T1 "PROJ-201"
  cp "$WORK/v.md" "$WORK/v-again.md"
  run verify "$WORK/v.md" T1 --issue "$FX/issue-ok.json"
  rc_is 0
  same "$WORK/v.md" "$WORK/v-again.md"
  for f in nested wrapped; do
    unverified_copy "v-$f.md"
    run verify "$WORK/v-$f.md" T1 --issue "$FX/issue-$f.json"
    rc_is 0
    key_is "$WORK/v-$f.md" T1 "PROJ-201"
  done
  printf 'not json\n' >"$WORK/notjson.json"
  unverified_copy v-nj.md
  cp "$WORK/v-nj.md" "$WORK/v-nj-before.md"
  run verify "$WORK/v-nj.md" T1 --issue "$WORK/notjson.json"
  rc_is 2
  same "$WORK/v-nj.md" "$WORK/v-nj-before.md"
  for pair in "parent parent" "summary summary" "type type"; do
    set -- $pair
    unverified_copy "v-w$1.md"
    run verify "$WORK/v-w$1.md" T1 --issue "$FX/issue-wrong-$1.json"
    rc_is 3
    q --arg f "$2" '(.differences | map(.field)) == [$f] and .verified == false'
    key_is "$WORK/v-w$1.md" T1 "PROJ-201 (unverified)"
  done
  unverified_copy v-nd.md
  run verify "$WORK/v-nd.md" T1 --issue "$FX/issue-no-description.json"
  rc_is 3
  q 'any(.notes[]; contains("description unreadable"))'
  key_is "$WORK/v-nd.md" T1 "PROJ-201 (unverified)"
  unverified_copy v-t2.md
  refused verify "$WORK/v-t2.md" T1 --issue "$FX/issue-t2-ok.json"
  err_has 'PROJ-202'
  key_is "$WORK/v-t2.md" T1 "PROJ-201 (unverified)"
  pass
fi

NAME="verify: flattened description passes, a lost criterion, a changed number or a changed code span fails"
if want; then
  for f in lost-criterion limit-100 outside-only; do
    unverified_copy "c-$f.md"
    run verify "$WORK/c-$f.md" T1 --issue "$FX/issue-$f.json"
    rc_is 3
    q '[.differences[] | select(.field == "criteria") | .spec] == ["The page size is 10"]'
    key_is "$WORK/c-$f.md" T1 "PROJ-201 (unverified)"
  done
  for f in no-heading adf-paragraph; do
    unverified_copy "c-$f.md"
    run verify "$WORK/c-$f.md" T1 --issue "$FX/issue-$f.json"
    rc_is 3
    grep -qF 'acceptance heading not found' "$WORK/out" || fail "$f: no 'acceptance heading not found'"
    key_is "$WORK/c-$f.md" T1 "PROJ-201 (unverified)"
  done
  unverified_copy c-noend.md
  run verify "$WORK/c-noend.md" T1 --issue "$FX/issue-no-end-heading.json"
  rc_is 3
  grep -qF 'section end not found' "$WORK/out" || fail "no 'section end not found'"
  key_is "$WORK/c-noend.md" T1 "PROJ-201 (unverified)"
  cp "$FX/indented-spec.md" "$WORK/ind-spec.md"
  bt receipt "$WORK/ind-spec.md" T1 PROJ-301 --existing >/dev/null
  run verify "$WORK/ind-spec.md" T1 --issue "$FX/issue-indented-lost.json"
  rc_is 3
  q '[.differences[] | select(.field == "criteria") | .spec] == ["The count shows the open items.","The page size is 10"]'
  cp "$FX/three-pending-spec.md" "$WORK/pe.md"
  run verify "$WORK/pe.md" T1 --issue "$FX/issue-epic-link.json" --candidate PROJ-201
  rc_is 3
  q '(.differences | map(.field)) == ["parent"]'
  q 'any(.notes[]; . == "parent field empty — check the Epic Link by hand")'
  run receipt "$WORK/pe.md" T1 PROJ-201 --attempt 0a1b2c3d
  rc_is 0
  run verify "$WORK/pe.md" T1 --issue "$FX/issue-epic-link.json"
  rc_is 3
  key_is "$WORK/pe.md" T1 "PROJ-201 (unverified)"
  for f in ok escape-lost; do
    cp "$FX/three-ready-spec.md" "$WORK/t2-$f.md"
    bt receipt "$WORK/t2-$f.md" T2 PROJ-202 --existing >/dev/null
    run verify "$WORK/t2-$f.md" T2 --issue "$FX/issue-t2-$f.json"
    if [ "$f" = ok ]; then rc_is 0; key_is "$WORK/t2-$f.md" T2 "PROJ-202"
    else rc_is 3; key_is "$WORK/t2-$f.md" T2 "PROJ-202 (unverified)"; fi
  done
  pass
fi

NAME="verify: an empty item, a nested item and a backtick in a code span still verify"
if want; then
  unverified_copy edge.md
  awk -v a='- The count shows ``a`b`` items.' -v b='  - also when the list is empty' \
    '!done && $0 == "- The count shows the open items." {print a; print b; print "- [ ] "; done=1; next} {print}' \
    "$WORK/edge.md" >"$WORK/edge-spec.md"
  awk '/^<!-- \/body:T1 -->$/ {exit} on; /^<!-- body:T1 -->$/ {on=1}' "$WORK/edge-spec.md" >"$WORK/edge-body.md"
  run criteria "$WORK/edge-body.md"
  rc_is 0
  q '.criteria == ["The count shows a`b items. also when the list is empty","The page size is 10"]'
  run verify "$WORK/edge-spec.md" T1 --issue "$FX/issue-edge-items.json"
  rc_is 0
  key_is "$WORK/edge-spec.md" T1 "PROJ-201"
  [ ! -e "$WORK/edge-spec.md.ba-lock" ] || fail "verify left its lock"
  pass
fi

NAME="verify: a body without acceptance criteria still needs a readable description"
if want; then
  unverified_copy nc.md
  awk '/^<!-- body:T1 -->$/ {on=1} /^<!-- \/body:T1 -->$/ {on=0}
    on && ($0 == "## Acceptance Criteria" || $0 == "- The count shows the open items." || $0 == "- The page size is 10") {next} {print}' \
    "$WORK/nc.md" >"$WORK/nc-spec.md"
  cp "$WORK/nc-spec.md" "$WORK/nc-ok.md"
  run verify "$WORK/nc-spec.md" T1 --issue "$FX/issue-no-description.json"
  rc_is 3
  q '(.differences | map(.field)) == ["description"] and any(.notes[]; contains("description unreadable"))'
  key_is "$WORK/nc-spec.md" T1 "PROJ-201 (unverified)"
  run verify "$WORK/nc-ok.md" T1 --issue "$FX/issue-ok.json"
  rc_is 0
  q 'any(.notes[]; . == "no criteria section in the approved body")'
  key_is "$WORK/nc-ok.md" T1 "PROJ-201"
  pass
fi

NAME="jql: quoted project and a window from the attempt"
if want; then
  export BA_TASKS_NOW=2026-12-13T10:07:30Z
  run jql "$FX/three-pending-spec.md" T1
  rc_is 0
  [ "$(cat "$WORK/out")" = 'project = "PROJ" AND reporter = currentUser() AND created >= "-18m" ORDER BY created ASC' ] \
    || fail "jql: $(cat "$WORK/out")"
  unset BA_TASKS_NOW
  pass
fi

NAME="match: an incomplete search writes nothing and exits 3"
if want; then
  cp "$FX/three-pending-spec.md" "$WORK/m.md"
  for pair in "summary-incomplete search-one" "summary-capped search-one" "summary-two search-one" "summary-one search-nosummary"; do
    set -- $pair
    run match "$WORK/m.md" T1 --read "$FX/$1.json" --search "$FX/$2.json"
    rc_is 3
    q '.complete == false and .candidates == []'
  done
  same "$WORK/m.md" "$FX/three-pending-spec.md"
  refused jql "$FX/three-ready-spec.md" T1
  err_has 'not pending'
  refused match "$FX/three-ready-spec.md" T1 --read "$FX/summary-one.json" --search "$FX/search-one.json"
  err_has 'not pending'
  refused verify "$FX/three-ready-spec.md" T1 --issue "$FX/issue-ok.json" --candidate PROJ-201
  err_has 'not pending'
  pass
fi

NAME="match: lists exact-summary candidates across pages that no receipt holds"
if want; then
  M="$FX/three-pending-spec.md"
  run match "$M" T1 --read "$FX/summary-one.json" --search "$FX/search-one.json"
  rc_is 0
  q '.complete == true and (.candidates | map(.key)) == ["PROJ-201"]'
  run match "$M" T1 --read "$FX/summary-two.json" --search "$FX/search-two.json"
  rc_is 0
  q '(.candidates | map(.key)) == ["PROJ-201","PROJ-205"]'
  cp "$M" "$WORK/m2.md"
  bt receipt "$WORK/m2.md" T2 PROJ-205 --existing >/dev/null
  run match "$WORK/m2.md" T1 --read "$FX/summary-two.json" --search "$FX/search-two.json"
  rc_is 0
  q '(.candidates | map(.key)) == ["PROJ-201"]'
  run match "$M" T1 --read "$FX/summary-pages.json" --search "$FX/search-p1.json" --search "$FX/search-p2.json"
  rc_is 0
  q '(.candidates | map(.key)) == ["PROJ-201"]'
  run match "$M" T1 --read "$FX/summary-none.json" --search "$FX/search-none.json"
  rc_is 0
  q '.complete == true and .candidates == []'
  jsr() { node "$ST/.claude/lib/jira-search-read.mjs" "$@" >/dev/null || true; }
  mkdir "$WORK/rd1" "$WORK/rd2"
  jsr page --state "$WORK/rd1/state.json" --page "$FX/search-p1.json" --limit 1 --max-keys 1
  jsr page --state "$WORK/rd1/state.json" --page "$FX/search-p2.json"
  node "$ST/.claude/lib/jira-search-read.mjs" summary --state "$WORK/rd1/state.json" >"$WORK/rd1/summary.json"
  jq -e '.status == "capped"' "$WORK/rd1/summary.json" >/dev/null || fail "reader: $(cat "$WORK/rd1/summary.json")"
  run match "$M" T1 --read "$WORK/rd1/summary.json" --search "$FX/search-p1.json" --search "$FX/search-p2.json"
  rc_is 3
  jsr page --state "$WORK/rd2/state.json" --page "$FX/search-p1.json" --limit 1 --max-keys 4
  jsr page --state "$WORK/rd2/state.json" --page "$FX/search-p2.json"
  jsr page --state "$WORK/rd2/state.json" --page "$FX/search-none.json"
  node "$ST/.claude/lib/jira-search-read.mjs" summary --state "$WORK/rd2/state.json" >"$WORK/rd2/summary.json"
  jq -e '.status == "complete"' "$WORK/rd2/summary.json" >/dev/null || fail "reader: $(cat "$WORK/rd2/summary.json")"
  run match "$M" T1 --read "$WORK/rd2/summary.json" --search "$FX/search-p1.json" --search "$FX/search-p2.json" --search "$FX/search-none.json"
  rc_is 0
  q '(.candidates | map(.key)) == ["PROJ-201"]'
  pass
fi

NAME="resume: an interrupted write-back is adopted after match and a passing candidate check"
if want; then
  cp "$FX/three-ready-spec.md" "$WORK/s.md"
  export BA_TASKS_NOW=2026-12-13T10:00:00Z BA_TASKS_NONCE=0a1b2c3d
  run receipt "$WORK/s.md" T1 pending --sha "$SHA1"
  rc_is 0
  # the crash: the issue was created, its key never written back
  run "$WORK/s.md"
  rc_is 0
  q '.pending[0].id == "T1" and (.tasks | map(.id)) == ["T2","T3"]'
  run match "$WORK/s.md" T1 --read "$FX/summary-one.json" --search "$FX/search-one.json"
  rc_is 0
  q '(.candidates | map(.key)) == ["PROJ-201"]'
  cp "$WORK/s.md" "$WORK/s-before.md"
  run verify "$WORK/s.md" T1 --issue "$FX/issue-ok.json" --candidate PROJ-201
  rc_is 0
  same "$WORK/s.md" "$WORK/s-before.md"
  refused verify "$WORK/s.md" T1 --issue "$FX/issue-ok.json" --candidate PROJ-205
  run receipt "$WORK/s.md" T1 PROJ-201 --attempt 0a1b2c3d
  rc_is 0
  run verify "$WORK/s.md" T1 --issue "$FX/issue-ok.json"
  rc_is 0
  run "$WORK/s.md"
  rc_is 0
  q '(.tasks | map(.id)) == ["T2","T3"] and .created[0].key == "PROJ-201"'
  unset BA_TASKS_NOW BA_TASKS_NONCE
  pass
fi

echo "jira-ba-create-test: OK ($N checks)"
