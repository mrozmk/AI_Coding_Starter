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

# (6) Identity is never claimed for Azure; profile example defaults off.
has 'not verified — the identity behind your `az repos` credentials'
jq -e '.workflow.pr_open == false and (.workflow._pr_open_doc | length) > 0' \
  "$ST/.claude/project-profile.json.example" >/dev/null || fail "profile example: workflow.pr_open must default to false, with a doc line"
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

# (12)
H="$ST/.claude/commands/hot-fix.md"
for s in 'Create and merge after checks' 'never a raw' '--no-ship' 'context=worker' '/pr-merge <id>' \
         '`Outcome: created <id> published`' '`Handoff: none — open path`' '`Handoff: refused' \
         '`draft`' '`existing`' '`recovered`' 'leave it open'; do
  grep -qF -- "$s" "$H" || fail "hot-fix.md lacks: $s"
done
echo "PASS hot-fix follows pr_open, merges by consent, worker hands back"; N=$((N + 1))

# (13)
jq -e '.workflow.solo_merge == false and (.workflow._solo_merge_doc | length) > 0 and (.workflow._pr_local_doc | test("Never local"))' \
  "$ST/.claude/project-profile.json.example" >/dev/null || fail "profile example: solo_merge and _pr_local_doc"
echo "PASS profile example documents solo_merge and pr.local.json"; N=$((N + 1))

echo "pr-create-open-test: OK ($N checks)"
