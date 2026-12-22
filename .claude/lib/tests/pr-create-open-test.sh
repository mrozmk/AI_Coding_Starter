#!/usr/bin/env bash
# Offline test of /pr-create's opt-in opener (Step 7a): off = no host call and no question; the
# create calls stay out of allowed-tools; the preview shows the full description first; the
# existing-PR lookup runs before and after the create with the fork-safe identity filter.
set -euo pipefail

ST=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
F="$ST/.claude/commands/pr-create.md"
fail() { echo "pr-create-open-test: FAIL — $*"; exit 1; }
has() { grep -qF -- "$1" "$F" || fail "pr-create.md lacks: $1"; }
N=0

FRONT=$(awk 'NR == 1 && /^---$/ { f = 1; next } f && /^---$/ { exit } f' "$F")
BODY=$(awk 'NR == 1 && /^---$/ { f = 1; next } f && /^---$/ { f = 0; b = 1; next } b' "$F")

# (1) allowed-tools: read-only probes only — never a create, merge or publish.
TOOLS=$(printf '%s\n' "$FRONT" | sed -n 's/^allowed-tools: //p')
[ -n "$TOOLS" ] || fail "no allowed-tools line"
case "$TOOLS" in *"pr create"*|*"pr merge"*|*"pr update"*|*"pr ready"*) fail "allowed-tools pre-approves a PR write: $TOOLS" ;; esac
case "$TOOLS" in *"gitlab-mr.sh create"*|*"gitlab-mr.sh merge"*|*"gitlab-mr.sh ready"*) fail "allowed-tools pre-approves a GitLab write: $TOOLS" ;; esac
case "$TOOLS" in *"bitbucket-pr.sh create"*|*"bitbucket-pr.sh merge"*|*"bitbucket-pr.sh ready"*) fail "allowed-tools pre-approves a Bitbucket write: $TOOLS" ;; esac
N=$((N + 2))

# (2) Off path: inside the body, the Step 7a opt-in skip rule comes before every executable host
#     call and before the Create question; the steps before 7a never call a host PR API.
S7A=$(printf '%s\n' "$BODY" | grep -n '^### Step 7a — Open the PR (opt-in)' | cut -d: -f1)
[ -n "$S7A" ] || fail "no Step 7a"
OPT=$(printf '%s\n' "$BODY" | grep -nF '**Opt-in:** `workflow.pr_open` resolved by `bash .claude/lib/pr-delivery.sh`' | head -1 | cut -d: -f1 || true)
[ -n "$OPT" ] && [ "$OPT" -gt "$S7A" ] || fail "the opt-in rule is not inside Step 7a"
FIRST_TEXT=$(printf '%s\n' "$BODY" | awk -v s="$S7A" 'NR > s && NF { print NR; exit }')
[ "$FIRST_TEXT" = "$OPT" ] || fail "the opt-in skip rule is not the first line of Step 7a"
printf '%s\n' "$BODY" | grep -qF 'no host API call, no question' || fail "the skip rule does not rule out calls and questions"
CALLS=$(printf '%s\n' "$BODY" | grep -nE '`(gh (api|pr) |az repos )' | cut -d: -f1)
for l in $CALLS; do [ "$l" -gt "$OPT" ] || fail "a host call at body line $l precedes the opt-in rule"; done
ASK=$(printf '%s\n' "$BODY" | grep -nF 'Create as draft** · **Edit**' | cut -d: -f1)
[ -n "$ASK" ] && [ "$ASK" -gt "$OPT" ] || fail "the Create question is not after the opt-in rule"
N=$((N + 5))

# (3) The preview: full description before Create; immediacy named.
has 'the user sees the
   **full** description before Create'
has 'Anything but
   Create → no create call.'
N=$((N + 2))

# (4) Create calls: the body file from the git dir, the lookup before and after, no retry flags.
has 'git rev-parse --git-path PR_DESCRIPTION.md'
has '--body-file <path from 4>'
has '--description @<path from 4>'
L5=$(printf '%s\n' "$BODY" | grep -n '^5\. \*\*Find the PR this branch already has\*\* (before the create, and again after it)' | cut -d: -f1)
L6=$(printf '%s\n' "$BODY" | grep -n '^6\. \*\*Create\*\*' | cut -d: -f1)
[ -n "$L5" ] && [ -n "$L6" ] && [ "$L5" -lt "$L6" ] || fail "the lookup does not precede the create"
has 'run step 5 again'
has 'headRepositoryOwner.login + "/" + headRepository.name'
has 'sourceRefName` = `refs/heads/<BRANCH>`'
has 'not the previewed `DEST`'
N=$((N + 8))

# (5) Bans appear only as prohibitions, never as instructions.
while IFS= read -r line; do
  case "$line" in *[Nn]ever*) ;; *) fail "a ban flag outside a prohibition: $line" ;; esac
done < <(printf '%s\n' "$BODY" | grep -E -- '--auto-complete|--bypass-policy|gh pr merge' || true)
N=$((N + 1))

# (6) Identity is never claimed for Azure; the profile example shows the recommended level-4 value.
has 'not verified — the identity behind your `az repos` credentials'
jq -e '.workflow.pr_open == true and (.workflow._pr_open_doc | length) > 0' \
  "$ST/.claude/project-profile.json.example" >/dev/null || fail "profile example: workflow.pr_open must be the recommended true, with a doc line"
N=$((N + 2))

# ---- #611: the resolver, the typed outcome, the solo merge handoff, /hot-fix ----
# sect <start line (fixed)> → the body lines from that heading up to the next `### ` heading or `---`
# (here-strings, not pipes: an early exit of awk or grep -q would fail the pipe under pipefail)
sect() { awk -v s="$1" '$0 == s { f = 1; print; next } f && (/^### / || /^---$/) { exit } f { print }' <<<"$BODY"; }
in_sect() { grep -qF -- "$3" <<<"$2" || fail "$1 lacks: $3"; }
S7A_TXT=$(sect '### Step 7a — Open the PR (opt-in)')
S7_TXT=$(sect '### Step 7 — Emit (prepare-only)')
GUARD=$(awk '/^## Guardrails/ { f = 1 } f && /^## Process/ { exit } f' <<<"$BODY")

# (7)
case "$TOOLS" in *'Bash(bash .claude/lib/pr-delivery.sh:*)'*) ;; *) fail "allowed-tools lacks the resolver" ;; esac
in_sect "Step 7a" "$S7A_TXT" 'pr-delivery.sh'
in_sect "Step 7a" "$S7A_TXT" 'its error line, then Step 7 only'
echo "PASS pr-create step 7a reads pr-delivery.sh"; N=$((N + 1))

# (8)
has '`Outcome: created <id> published | created <id> draft | recovered <id> | existing <id> | cancelled | stopped <why>`'
in_sect "Step 7a" "$S7A_TXT" '`created` only when the create call exited 0 and printed the PR the re-lookup finds'
in_sect "Step 7a" "$S7A_TXT" "the helper's \`outcome\`"
echo "PASS pr-create typed outcome"; N=$((N + 1))

# (9)
S7B=$(grep -n '^### Step 7b — Solo merge handoff' <<<"$BODY" | cut -d: -f1 || true)
[ -n "$S7B" ] && [ "$S7B" -gt "$S7A" ] || fail "no Step 7b after Step 7a"
S7B_TXT=$(sect '### Step 7b — Solo merge handoff')
for s in 'Re-run `bash .claude/lib/pr-delivery.sh`' '`Outcome: created <id> published`' '`path=open-merge`' \
         '`context=solo`' '**Create and merge after checks**' 'leave it open' '`.claude/commands/pr-merge.md`' \
         '`/pr-merge <id>`' '`existing`' '`recovered`' '`draft`' '`cancelled`' '`stopped`' \
         'headRefOid' 'lastMergeSourceCommit.commitId' 'hex prefix of the' '`context=worker`' 'from the main checkout' \
         '`Handoff: invoked`' '`Handoff: none — open path`' '`Handoff: refused — <reason>`' \
         '`Handoff: left to the main checkout`'; do
  in_sect "Step 7b" "$S7B_TXT" "$s"
done
in_sect "Step 3 of Step 7a" "$S7A_TXT" 'git rev-parse HEAD'
in_sect "Guardrails" "$GUARD" "Step 7b's read-only re-read of the PR"
in_sect "Guardrails" "$GUARD" 'never merge'
echo "PASS step 7b hands off only a created published open-merge PR"; N=$((N + 1))

# (10)
for s in 'Outcome: existing <id>' 'Outcome: cancelled' 'Outcome: stopped <' 'outcome: "existing"' \
         '`existing <iid>`' 'quick actions:'; do
  in_sect "Step 7a" "$S7A_TXT" "$s"
done
echo "PASS every pr-create exit reports an outcome"; N=$((N + 1))

# (11)
in_sect "Step 7" "$S7_TXT" 'merge deferred'
in_sect "Step 7" "$S7_TXT" '/pr-merge <id>'
echo "PASS merge-deferred hint"; N=$((N + 1))

# ---- #612: the unasked create (workflow.pr_open_unasked, create_question=skip) ----
# lno <fixed string> [after] → the first BODY line number after [after] that contains it
lno() { awk -v p="$1" -v from="${2:-0}" 'NR > from && index($0, p) { print NR; exit }' <<<"$BODY"; }
# span <from line> <to line> → the BODY lines between them (both included)
span() { awk -v a="$1" -v b="$2" 'NR >= a && NR <= b' <<<"$BODY"; }

# (14)
for s in 'create_question=skip' 'Create: unasked' 'workflow.pr_open_unasked is on (<source>); creating it published' \
         '; /pr-merge follows at once'; do
  in_sect "Step 7a" "$S7A_TXT" "$s"
done
POB=$(lno 'print one block' "$S7A")
UNB=$(lno '**Unasked branch**' "${POB:-0}")
QUB=$(lno '**Question branch**' "${UNB:-0}")
AED=$(awk -v from="${QUB:-0}" 'NR > from && /^4\. After Edit/ { print NR; exit }' <<<"$BODY")
[ -n "$POB" ] && [ -n "$UNB" ] && [ -n "$QUB" ] && [ -n "$AED" ] && [ "$POB" -lt "$UNB" ] \
  && [ "$UNB" -lt "$QUB" ] && [ "$QUB" -lt "$AED" ] || fail "step 7a order: preview $POB, unasked $UNB, question $QUB, item 4 $AED"
UN_TXT=$(span "$UNB" "$((QUB - 1))")
grep -qF 'create_question=skip' <<<"$UN_TXT" || fail "the unasked branch does not name create_question=skip"
! grep -qF 'AskUserQuestion' <<<"$UN_TXT" || fail "the unasked branch asks a question"
QU_TXT=$(span "$QUB" "$((AED - 1))")
grep -qF 'AskUserQuestion' <<<"$QU_TXT" || fail "the question branch lacks AskUserQuestion"
grep -qF '**Create as draft**' <<<"$QU_TXT" || fail "the question branch lacks Create as draft"
echo "PASS pr-create step 7a: unasked branch prints the preview, then creates with no question"; N=$((N + 1))

# (14b) the preview block, run with the real paths, prints exactly the files that are sent
PW=$(mktemp -d)
git init -q "$PW/r"
TP=$(git -C "$PW/r" rev-parse --path-format=absolute --git-path PR_TITLE.txt)
DP=$(git -C "$PW/r" rev-parse --path-format=absolute --git-path PR_DESCRIPTION.md)
printf '%s' "fix: it's \$(touch $PW/MARK) and \`touch $PW/MARK2\`" > "$TP"
printf 'Line one\n\n- [x] item with $(touch %s/MARK3)\nlast line\n' "$PW" > "$DP"
awk '/# pr-create:preview/ { f = 1; next } f && /```/ { exit } f' <<<"$BODY" > "$PW/block.sh"
grep -q "PR_TITLE.txt" "$PW/block.sh" && grep -q "PR_DESCRIPTION.md" "$PW/block.sh" || fail "no preview block with both files"
sed -e "/PR_TITLE\.txt/s|'<[^>]*>'|'$TP'|" -e "/PR_DESCRIPTION\.md/s|'<[^>]*>'|'$DP'|" "$PW/block.sh" > "$PW/run.sh"
(cd "$PW/r" && bash "$PW/run.sh") > "$PW/got" 2> /dev/null || fail "the preview block failed"
cat "$TP" "$DP" > "$PW/want"
cmp -s "$PW/got" "$PW/want" || fail "the preview block does not print the title then the description, byte for byte"
[ ! -e "$PW/MARK" ] && [ ! -e "$PW/MARK2" ] && [ ! -e "$PW/MARK3" ] || fail "the preview ran a command substitution"
rm -rf "$PW"
WRI=$(lno 'git rev-parse --git-path PR_DESCRIPTION.md' "$S7A")
PVB=$(lno '# pr-create:preview' "$S7A")
[ -n "$WRI" ] && [ -n "$PVB" ] && [ "$WRI" -lt "$PVB" ] && [ "$PVB" -lt "$UNB" ] \
  || fail "step 7a order: write $WRI, preview block $PVB, unasked $UNB"
echo "PASS pr-create step 7a: the preview block prints the files that are sent"; N=$((N + 1))

# (15)
for s in 'ask me first' 'as draft' 'leave it open' '`Create: unasked, leave open`' '`Create: asked — <answer>`' \
         'never from `$ARGUMENTS`'; do
  in_sect "Step 7a" "$S7A_TXT" "$s"
done
echo "PASS pr-create step 7a: per-action words and the action line"; N=$((N + 1))

# (16)
NOC=$(lno 'Create → no create call.' "$S7A")
[ -n "$NOC" ] && span "$NOC" "$((NOC + 2))" | grep -qF 'the question branch' \
  || fail "the no-create rule is not marked as the question branch's"
echo "PASS pr-create step 7a: no-create rule belongs to the question branch"; N=$((N + 1))

# (17)
for s in '`Create: unasked`' 'create_question=skip' 'leave it open' 'vetoes'; do
  in_sect "Step 7b" "$S7B_TXT" "$s"
done
echo "PASS step 7b hands off an unasked open-merge create, re-checks skip, honours leave-open"; N=$((N + 1))

# (18)
in_sect "Guardrails" "$GUARD" 'create_question=skip'
grep -qF 'pr_open_unasked' <<<"$FRONT" || fail "the description does not name pr_open_unasked"
INTRO=$(awk '/^# \/pr-create/ { f = 1 } f && /^## Guardrails/ { exit } f' <<<"$BODY")
grep -qF 'pr_open_unasked' <<<"$INTRO" || fail "the introduction does not name pr_open_unasked"
in_sect "Step 7a per-action rule" "$S7A_TXT" 'vetoes every handoff'
in_sect "Step 7a per-action rule" "$S7A_TXT" 'only when the resolver reports `create_question=skip`'
echo "PASS pr-create guardrails allow the unasked create"; N=$((N + 1))

# (19)
for s in 'quick actions:' 'the #611 question with the refusal line' 'the title marks a GitLab draft'; do
  in_sect "Step 7a" "$S7A_TXT" "$s"
done
echo "PASS pr-create step 7a: quick-actions refusal falls back to the question when unasked"; N=$((N + 1))

# (19b)
grep -F 'gh pr create' <<<"$S7A_TXT" | grep -qF -- "--title '<TITLE>'" || fail "the github create does not single-quote the title"
grep -F 'az repos pr create' <<<"$S7A_TXT" | grep -qF -- "--title '<TITLE>'" || fail "the azure-devops create does not single-quote the title"
in_sect "Step 7a" "$S7A_TXT" "'\\''"
! grep -qF -- '--title "<TITLE>"' <<<"$S7A_TXT" || fail "step 7a still double-quotes a title"
echo "PASS pr-create step 7a: create titles are single-quoted data"; N=$((N + 1))

# (20)
GROW=$(grep -F '| `/pr-create' "$ST/.claude/docs/guide.md" || true)
grep -qF 'pr_open_unasked' <<<"$GROW" && grep -qF 'gitlab' <<<"$GROW" || fail "guide.md /pr-create row lacks pr_open_unasked or gitlab"
echo "PASS guide row names the unasked create"; N=$((N + 1))

# (12)
H="$ST/.claude/commands/hot-fix.md"
for s in 'Create and merge after checks' 'never a raw' '--no-ship' 'context=worker' '/pr-merge <id>' \
         '`Outcome: created <id> published`' '`Handoff: none — open path`' '`Handoff: refused' \
         '`draft`' '`existing`' '`recovered`' 'leave it open'; do
  grep -qF -- "$s" "$H" || fail "hot-fix.md lacks: $s"
done
echo "PASS hot-fix follows pr_open, merges by consent, worker hands back"; N=$((N + 1))

# (21)
for s in 'create_question=skip' 'leave it open' 'ask me first' 'as draft' 'is not answered for you'; do
  grep -qF -- "$s" "$H" || fail "hot-fix.md lacks: $s"
done
echo "PASS hot-fix names the no-question case"; N=$((N + 1))

# (13)
jq -e '.workflow.solo_merge == true and (.workflow._solo_merge_doc | length) > 0 and (.workflow._pr_local_doc | test("Never local"))' \
  "$ST/.claude/project-profile.json.example" >/dev/null || fail "profile example: solo_merge and _pr_local_doc"
echo "PASS profile example documents solo_merge and pr.local.json"; N=$((N + 1))

# (22)
jq -e '.workflow.pr_open_unasked == false and (.workflow._pr_open_unasked_doc | test("pr.local.json") and test("Trunk") and test("permission") and test("/pr-merge")) and (.workflow._pr_local_doc | test("pr_open_unasked")) and (._workflow_doc | test("Q14"))' \
  "$ST/.claude/project-profile.json.example" >/dev/null || fail "profile example: pr_open_unasked and its docs"
echo "PASS profile example documents pr_open_unasked"; N=$((N + 1))

echo "pr-create-open-test: OK ($N checks)"
