#!/usr/bin/env bash
# Offline contract test of /brainstorm-ba: the certainty gate carries its sentence verbatim and has no
# yield, the command refuses a team clone and an empty call, verifies Tasks through the checker and
# the tracker in every state (Jira through the project-scoped, token-paged reader), routes through
# the six-row table and allocates no criterion id; the wiring in /update-backlog, /plan-feature,
# /brainstorm, /prime-ba and the shared review reference holds; the worked-proof fixture is
# complete and checker-clean. Text checks only — nothing is spawned, no tracker is called; the
# fixture is checked in a temporary copy.
#
# Usage: bash .claude/lib/tests/brainstorm-ba-contract-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"

CMD=.claude/commands/brainstorm-ba.md
REF=.agents/reference/spec-cross-review.md
JREF=.agents/reference/jira-mcp-atlassian.md
FX=.claude/lib/tests/fixtures/brainstorm-ba
SK=.claude/skills/jira/SKILL.md
BCP=.claude/skills/jira/references/ba-create-pattern.md
BP=.claude/skills/jira/references/bulk-pattern.md
FAILS=()
N=0
check() {  # check <rc> <what>
  N=$((N + 1))
  if [ "$1" -eq 0 ]; then echo "PASS $2"; else FAILS+=("$2"); fi
}
has() { grep -qF -- "$2" "$ROOT/$1" 2>/dev/null; }
lacks() { [ -f "$ROOT/$1" ] && ! grep -qF -- "$2" "$ROOT/$1"; }
row() { grep -F -- "$2" "$ROOT/$1" 2>/dev/null; }
# in_order <text> <lit>… — each literal's first line in <text> strictly after the previous one
in_order() {
  local text="$1" prev=0 n lit
  shift
  for lit in "$@"; do
    n=$(printf '%s\n' "$text" | grep -nF -- "$lit" | head -1 | cut -d: -f1)
    [ -n "$n" ] && [ "$n" -gt "$prev" ] || return 1
    prev=$n
  done
}
# slice <file> <a> <b> — lines from the one holding <a> up to before the next holding <b>; empty when
# either is missing, never a slice widened to the end of the file
slice() {
  awk -v a="$2" -v b="$3" 'index($0,a){on=1} on&&index($0,b)&&!index($0,a){f=1; exit} on{buf=buf $0 "\n"}
    END{if(f) printf "%s", buf}' "$ROOT/$1" 2>/dev/null
}

# ---- the command ----------------------------------------------------------------------------
has "$CMD" '> **If you are not 99 % sure — ask. Never guess, never fill a gap with a silent default.**'
check $? "certainty sentence verbatim"
has "$CMD" 'it has no yield'
check $? "it has no yield"
has "$CMD" '<HARD-GATE>' && has "$CMD" '<CERTAINTY-GATE>' && has "$CMD" '<TERMINAL-GATE>'
check $? "three gate blocks"
has "$CMD" '.agents/team/session.json' && has "$CMD" '.agents/team/team.json' && has "$CMD" 'D-A16'
check $? "team clone refused (session.json, team.json, D-A16)"
has "$CMD" 'Never pick a backlog Task'
check $? "empty call asks, never picks"
has "$CMD" 'with `Waiting —`' && has "$CMD" 'never a second spec for the same input' \
  && has "$CMD" 'revision moved while'
check $? "resume covers a Waiting and a Draft requirements spec and re-judges stale rows"
has "$CMD" 'testing in this order:'
check $? "pre-Scope is tested before new-format"
has "$CMD" 'never the whole spec'
check $? "create-task gets one ready Task, never the whole spec"
has "$CMD" 'list --state all' && has "$CMD" 'start_at'
check $? "tracker read in every state (github list --state all, jira paged with start_at)"
has "$CMD" 'jira-search-read.mjs jql --project' && has "$CMD" 'jira-search-read.mjs page --state' \
  && has "$CMD" '`jira.project`'
check $? "jira read is project-scoped and paged through jira-search-read.mjs"
lacks "$CMD" 'until a page returns fewer than 50'
check $? "jira read no longer pages by start_at until a short page"
has "$CMD" 'a reader line `incomplete` or `capped`'
check $? "a reader incomplete or capped line is an incomplete read"
has "$CMD" 'cites the JQL as the scope' && has "$CMD" 'needs the terms to'
check $? "an absence verdict cites the JQL scope"
has "$CMD" 'PROJ-42 (unverified)'
check $? "known issue keys are read by their leading key"
has "$CMD" 'every search (a narrower retry, a resumed run) gets a new state file' && has "$CMD" 'never the connector'
check $? "each search has its own state file and bounded fail reasons"
has "$JREF" '### Paging' && has "$JREF" '`page_token`' && has "$JREF" '`next_page_token`' \
  && has "$JREF" 'jira-search-read.mjs'
check $? "jira reference documents token paging"
has .claude/project-profile.json.example 'project: the Jira project key of the client'
check $? "profile example documents jira.project"
has "$CMD" 'withdrawn: false' && has "$CMD" '--next-ids' && has "$CMD" '--impact'
check $? "criteria and protection from the checker"
has "$CMD" '--no-replace-objects' && has "$CMD" '[unverified — uncommitted]'
check $? "hardened committed-object reads; uncommitted claims unverified"
has "$CMD" '`/update-backlog <spec>` → its self-started review → `/jira draft`' && has "$CMD" '`/update-backlog <spec>` → its self-started review → `/github-sync`' \
  && row "$CMD" '| no | jira |' | grep -qF '`/jira create --ba-spec <spec>`' \
  && has "$CMD" '`/create-task <draft>`' && has "$CMD" 'the spec stays the local record'
check $? "six routing rows"
lacks "$CMD" '/jira bulk' && lacks .claude/commands/prime-ba.md '/jira bulk' \
  && ! row "$CMD" '| no | jira |' | grep -qi bulk
check $? "no /jira bulk offered for BA output"
row "$CMD" '| no | jira |' | grep -qF '`/jira create --ba-spec <spec>`'
check $? "jira row hands off to /jira create --ba-spec"
has "$CMD" '<!-- body:T1 -->' && has "$CMD" '<!-- /body:T1 -->' && has "$CMD" '- **Size:** M | H | XH'
check $? "no-backlog Task block carries markers and Size"
has "$CMD" '<id> — <title> · Size <S>'
check $? "Step 9 lists ready Tasks with Size"
has "$CMD" 'No criterion id is allocated here'
check $? "No criterion id is allocated here"
has "$CMD" '**Kind:** requirements'
check $? "spec header carries Kind requirements"
has "$CMD" 'runtime-mark.sh stage end brainstorm-ba'
check $? "stage end marker"
lacks "$CMD" '!`'
check $? "no skill-load probe"
lacks "$CMD" '/plan-feature <' && has "$CMD" 'Never `/plan-feature`'
check $? "never hands off to /plan-feature"

# ---- the jira skill's --ba-spec path --------------------------------------------------------
has "$SK" 'Bash(node .claude/skills/jira/scripts/ba-tasks.mjs:*)' && has "$SK" 'create --ba-spec <spec> [--task <id>]' \
  && has "$SK" 'references/ba-create-pattern.md'
check $? "jira skill grants the extractor and routes --ba-spec"
has "$SK" 'Flow A `--ba-spec` for the Tasks of an approved `/brainstorm-ba` requirements spec' \
  && lacks "$SK" '`bulk` is the only direct path'
check $? "invariant 4 admits the --ba-spec path"
S2=$(slice "$BCP" '**Step 2 — Per Task' '**Step 3 — ')
in_order "$S2" 'Flow A steps 2–9' '| Size |' 'create.description' 'Tworzę? [y/n/edit]' 'jira_create_issue(' \
  && printf '%s\n' "$S2" | grep -qF 'summary=create.summary' \
  && printf '%s\n' "$S2" | grep -qF 'description=create.description' \
  && printf '%s\n' "$S2" | grep -qF 'Never `jira_batch_create_issues`'
check $? "ba-create walk: Size row, whole description, y before a create bound to the payload"
S3=$(slice "$BCP" '**Step 3 — ' '**Step 4 — ')
printf '%s\n' "$S3" | grep -qF 'epic_link' && printf '%s\n' "$S3" | grep -qF 'labels stay' \
  && has "$BCP" '**unknown**' && has "$BCP" '`Odrzucone`'
check $? "ba-create retries keep labels; report separates rejected and unknown"
has "$BP" '/jira create --ba-spec'
check $? "bulk points BA output to --ba-spec"
S1=$(slice "$BCP" '**Step 1 — ' '**Step 2 — ')
in_order "$S1" 'team-tracker.sh which' 'tracker=jira' '| Depends on |' '/update-backlog <spec>' 'ba-tasks.mjs'
check $? "ba-create refuses a project that now has a backlog before extracting"
# #463: Key receipts and the recover step
S1o=$(slice "$BCP" '**Step 1 — ' '**Step 1b — ')
S1b=$(slice "$BCP" '**Step 1b — ' '**Step 2 — ')
in_order "$S1o" 'created in Jira by an earlier /jira create --ba-spec run' '<KEY> --existing' 'extract again' \
  && printf '%s\n' "$S1o" | grep -qF 'never asked'
check $? "ba-create asks before a full run on a spec without receipts"
s1b_conditions() {  # s1b_conditions — Step 1b of $ROOT/$BCP states every condition of adopt and create
  local s
  s=$(slice "$BCP" '**Step 1b — ' '**Step 2 — ')
  printf '%s\n' "$s" | grep -qF 'only for a candidate whose verify exits 0' \
    && printf '%s\n' "$s" | grep -qF 'incomplete search (exit 3) offers only' \
    && printf '%s\n' "$s" | grep -qF '(only after a complete search' \
    && printf '%s\n' "$s" | grep -qF 'Epic Link confirmed by the BA' \
    && printf '%s\n' "$s" | grep -qF 'until a read is complete, only `stop`'
}
# each clause bites: a copy that drops one of them fails the check
bites=0
PT=$(mktemp -d)
mkdir -p "$PT/$(dirname "$BCP")"
for clause in 'whose verify exits 0' 'offers only' 'only after a complete search'; do
  sed "s/$clause//" "$ROOT/$BCP" >"$PT/$BCP"
  ! ROOT="$PT" s1b_conditions || bites=1
done
rm "$PT/$BCP"
s1b_conditions && [ "$bites" -eq 0 ]
check $? "ba-create offers adopt and create only on their conditions"
in_order "$S1b" 'ba-tasks.mjs jql' 'fresh directory per search' 'jira-search-read.mjs page' 'ba-tasks.mjs match' \
    '--candidate <KEY>' 'adopt <KEY>' 'extractor again' 'nothing ready to create' \
  && printf '%s\n' "$S1b" | grep -qF 'offers only' \
  && printf '%s\n' "$S1b" | grep -qF 'no other /jira create --ba-spec run' \
  && printf '%s\n' "$S1b" | grep -qF 'same --task'
check $? "ba-create recovers pending Tasks with the BA's adopt, create or stop before any create"
in_order "$S2" 'receipt <spec> <id> pending --sha <sha>' 'jira_create_issue(' 'receipt <spec> <id> <KEY> --attempt <attempt>' 'ba-tasks.mjs verify' \
  && ! printf '%s\n' "$S2" | grep -qF 'clear --attempt'
check $? "ba-create writes receipts around the create and verifies the key"
in_order "$S3" '**Definite rejection** is only' 'names a create-payload field' 'clear --attempt <attempt>' 'Anything else is **unknown**' \
  && printf '%s\n' "$S3" | grep -qF 'pending` stays' \
  && printf '%s\n' "$S3" | grep -qF 'custom-field value' \
  && lacks "$BCP" 'utworzy duplikaty' && has "$BCP" 'wznowi pracę'
check $? "ba-create clears only after a definite rejection and says a rerun resumes"
has "$CMD" 'the receipt written only by `/jira create --ba-spec`'
check $? "Task block names the Key receipt line"
has "$SK" 'written back into its block as a `- **Key:**` receipt' \
  && has "$SK" 'Bash(node .claude/lib/jira-search-read.mjs:*)'
check $? "Flow A --ba-spec names receipts and may page the recovery search"

# ---- wiring ---------------------------------------------------------------------------------
has .claude/commands/update-backlog.md 'resume it with `/brainstorm-ba <path>`' \
  && has .claude/commands/update-backlog.md 'never becomes `[Assumption — to verify]`'
check $? "update-backlog skips an unapproved requirements spec and keeps its open questions"
has .claude/commands/plan-feature.md 'is a requirements spec (`/brainstorm-ba`)' \
  && has .claude/commands/plan-feature.md 'holds only requirements specs'
check $? "plan-feature refuses a requirements spec and stops when only those remain"
has .claude/commands/brainstorm.md 'this is `/brainstorm-ba` work'
check $? "brainstorm points requirement work at /brainstorm-ba"
has .claude/commands/prime-ba.md 'WAITING' && has .claude/commands/prime-ba.md '/brainstorm-ba <spec>' \
  && has .claude/lib/prime-ba.mjs 'WAITING\t'
check $? "prime-ba lists a waiting requirements spec"

# The shared review reference
has "$REF" 'BOUND_SECTIONS' && has "$REF" 'WAKEUP_PROMPT' && has "$REF" 'CONTINUE_TO' \
  && has "$REF" '`/brainstorm` Step 8' && has "$REF" '`/brainstorm-ba` Step 7'
check $? "spec-cross-review names its parameters and both callers"
has .claude/commands/brainstorm.md 'spec-cross-review.md' && has "$CMD" 'spec-cross-review.md' \
  && has .claude/commands/brainstorm.md '#### Step 8.3' && has .claude/commands/brainstorm.md '#### Step 8.8'
check $? "both commands link the reference; brainstorm keeps 8.3 and 8.8"

# ---- the worked-proof fixture ---------------------------------------------------------------
ok=0
for f in .claude/project-profile.json docs/PRD.md .agents/backlog.md .agents/backlog/E1-reading-list.md \
    .agents/specs/2026-01-12-mark-read.md src/list.js inputs/input.md README.md; do
  [ -f "$ROOT/$FX/$f" ] || { echo "  missing $FX/$f"; ok=1; }
done
check $ok "fixture has its eight files"
! grep -rqF --exclude=README.md 'publisher catalogue' "$ROOT/$FX" 2>/dev/null
check $? "the stage-2 reply lives only in the fixture README"

TMP="$(mktemp -d)"
cp -R "$ROOT/$FX/." "$TMP/"
node "$ROOT/.claude/lib/backlog-check.mjs" --root "$TMP" >/dev/null 2>&1
check $? "fixture is checker-clean (exit 0)"
node "$ROOT/.claude/lib/backlog-check.mjs" --root "$TMP" --next-ids E1-2 2>/dev/null \
  | jq -e '.tasks["E1-2"] | .source == ".agents/specs/2026-01-12-mark-read.md"
      and any(.current[]; .id == "E1-2.AC2" and .withdrawn)
      and any(.current[]; .id == "E1-2.AC3" and (.withdrawn | not))' >/dev/null 2>&1
check $? "E1-2 resolves to the spec in Ref, AC2 withdrawn, AC3 active"
rm -r "$TMP"

# ---- #467: history gate and route ------------------------------------------------------------
# contains <text> <lit>… — every literal occurs in <text>
contains() {
  local text="$1" lit
  shift
  for lit in "$@"; do printf '%s\n' "$text" | grep -qF -- "$lit" || return 1; done
}
S0=$(slice "$CMD" '**History gate**' '**Environment line**')
SL=$(slice "$CMD" '**The scoped Jira read**' '**The history route**')
SH=$(slice "$CMD" '**The history route**' '4. **Code**')
has "$CMD" 'Bash(node .claude/lib/history-intake.mjs:*)'
check $? "frontmatter grants history-intake"
in_order "$S0" 'bash .claude/lib/team-tracker.sh which' 'the value of its tracker= line' \
    'history-intake.mjs gate --tracker <that value>' 'intake=stop' 'stage end marker' \
  && contains "$S0" 'never the live search' 'on both resume paths' '--partition'
check $? "Step 0 runs the gate and stops on intake=stop"
has "$CMD" 'history=<index <fp> · <n> topics | live — <reason>>'
check $? "the environment line carries the history value"
contains "$SL" 'cites the JQL as the scope' 'needs the terms to' 'jira-search-read.mjs page --state' 'PROJ-42 (unverified)'
check $? "live route unchanged"
in_order "$SH" 'history-intake.mjs candidates' 'inferred' 'jira-search-read.mjs jql' '--key' 'every --key the summary' \
    'full live read of every directly affected issue' 'the code at the recorded sha' 'before any verdict' \
  && contains "$SH" 'all dates' 'every agreed project' 'the union' "--partition <the gate's fp>"
check $? "index route is the union of the live search and the candidates"
contains "$SH" "every --key the summary's keys lack" 'jira_get_issue' 'history · unconfirmed <n>'
check $? "requested keys are reconciled with the returned keys"
contains "$SH" 'Jira refuses the whole JQL when a requested key does not exist' \
  'without the named keys, with a new state file' 'hand those keys to the reconcile step'
check $? "a key Jira refuses is taken out of the search and read directly"
contains "$SH" '[--epic <KEY-n>] [--epic-field parent|epic-link]' "the Epic field chosen and retried as in the scoped read's *JQL* rule"
check $? "the history route searches with the scoped read's Epic field"
contains "$(row "$CMD" '**Resume.**')" 'through the Step 1 route the current gate selects' \
  'the history route under `intake=index`, the scoped read under `intake=live`'
check $? "a resume re-verifies through the route the current gate selects"
contains "$SH" 'capped' 'narrow the terms and rerun candidates with a new --out'
check $? "capped candidates are narrowed and rerun"
sh_holds() {  # the history route of $ROOT/$CMD names the gaps and holds the absence verdicts they touch
  contains "$(slice "$CMD" '**The history route**' '4. **Code**')" 'history · <gap>' '## Not verified' 'held — <gap>' \
    'run incomplete' 'unindexed after sweep' 'a search not done' 'every Task whose verdict depends on it is held' \
    'coverage-table verdict' 'a CERTAINTY-GATE question with an owner and the step that closes the gap' 'held — <Q-ref>'
}
gap_names() {  # every gap source of the candidates file has its own line under Not verified
  contains "$(slice "$CMD" '**The history route**' '4. **Code**')" 'history · <gap>' 'history · <space> <gap>' \
    'history · <P> not indexed' 'history · gone <n>' 'history · dropped <n> outside the agreement' \
    'history · invalidated <topic>: <claim ids>' 'history · blocked <topic> — <note>' 'history · capped' \
    'history · unconfirmed <n>' 'history · search not done <P>'
}
resume_holds() {  # a resume under the index route, or with a changed or missing history line, re-verifies
  contains "$(row "$CMD" '**Resume.**')" 'intake=index' "differs from the gate's or is missing" 'every Jira-dependent row' \
    "a changed result reopens the row's verdict, Task state and routing through Steps 2–3 before Step 4"
}
# each clause bites: a copy that drops one of them fails its check
HB=0
HT=$(mktemp -d)
mkdir -p "$HT/$(dirname "$CMD")"
for clause in 'every Task whose verdict depends on it is held' 'unindexed after sweep' \
    'a CERTAINTY-GATE question with an owner and the step that closes the gap'; do
  sed "s/$clause//g" "$ROOT/$CMD" >"$HT/$CMD"
  ! ROOT="$HT" sh_holds || HB=1
done
GB=0
for clause in 'not indexed' 'unconfirmed'; do
  sed "s/$clause//g" "$ROOT/$CMD" >"$HT/$CMD"
  ! ROOT="$HT" gap_names || GB=1
done
RB=0
sed 's/before Step 4//g' "$ROOT/$CMD" >"$HT/$CMD"
! ROOT="$HT" resume_holds || RB=1
rm -r "$HT"
sh_holds && [ "$HB" -eq 0 ]
check $? "gaps under Not verified and held absence verdicts"
gap_names && [ "$GB" -eq 0 ]
check $? "every gap source is named under Not verified"
resume_holds && [ "$RB" -eq 0 ]
check $? "resume re-verifies under the index route"
contains "$(row "$CMD" '**Verified against:**')" 'history index <fp>' 'topics <name>@<12 hex>' 'history live — <reason>'
check $? "Verified against carries the history line"

for f in "${FAILS[@]+"${FAILS[@]}"}"; do echo "FAIL [$f]"; done
[ "${#FAILS[@]}" -eq 0 ] || exit 1
echo "brainstorm-ba-contract-test: OK ($N checks)"
