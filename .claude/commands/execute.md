---
description: Execute an implementation plan (optionally delegating the writing to Codex: /execute codex)
argument-hint: [path-to-plan] [codex]
allowed-tools: Bash(bash .claude/lib/backlog-source.sh owner)
---

# Execute: Implement from Plan

## Plan to Execute

### Phase 0: Resolve the plan file

0. **Mode detect.** Strip a bare `codex` or `--codex` token from `$ARGUMENTS`; the remainder is the plan argument. Token present → `MODE=codex`; `command -v codex` must succeed, else STOP: "`codex` mode requested but codex is not on PATH — run `/execute <plan>` for the Claude executor." Never fall back silently. Token absent → `MODE=claude` (everything below runs exactly as before).
1. If the plan argument looks like a path to an existing `.md` file under `.agents/plans/active/` → use it as the plan path.
2. Otherwise → pick the **newest** file in `.agents/plans/active/` by modification time. If that directory is empty or does not exist, STOP and tell the user: "No active plan found. Run `/plan-feature <spec>` first, or pass an explicit path."
3. **Umbrella guard — apply before executing anything.** Newest-by-mtime is not safe on its own: when an umbrella plan written before `/plan-feature` stopped producing them sits in `active/`, its sub-step files can be the newest files there. Without this guard `/execute` implements **one slice**, reports the feature done, and moves the whole family to `done/`.

   The resolved plan is an **umbrella** when **either**:

   1. it contains the heading `## Execution Plan` **and** that table's **header row** has a `File` column — an umbrella's cells are markdown links to real files, so check the header, not a cell; or
   2. sibling files `<base>-<N|Na>-*.md` exist next to `<base>.md` in the same directory.

   **Deriving `<base>`:** take the filename and find the **last** `-<digits><optional single letter>-` segment; everything before it is `<base>`, everything after is the descriptor. A filename with **no** such segment is its own `<base>` — it can only be a root, so rule 2 asks whether `<stem>-<N|Na>-*.md` siblings exist beside it.

   - `payments-refund-4-reconciliation.md` → last `-4-` → base `payments-refund` (a descriptor may itself contain hyphens — that is why it must be the *last* segment)
   - `search-overlay-2a-component.md` → last `-2a-` → base `search-overlay`
   - `proj-118-promo-banner.md` → last match is `-118-` → base would be `proj`, and `proj.md` does not exist, so rule 2 does not fire. A ticket-number prefix always yields a candidate base, so rule 2 **must** be gated on that base file existing on disk.

   Then act on the classification:

   - **Umbrella** → STOP: "`<file>` is an umbrella plan (N steps). Run its steps one at a time in `## Execution Plan` order: `/execute <step file>` — `/execute` runs one plan file, it does not walk the step DAG."
   - **Sub-step reached by auto-resolution** (no `$ARGUMENTS`) → STOP with the same pointer, naming the umbrella. Never silently implement one step of a multi-step plan.
   - **Sub-step passed explicitly** → proceed, warning once: "Executing step N of `<base>.md` only; steps `<list>` remain."
   - A file carrying `## Execution Plan` but **no** `File` column and **no** siblings — the legacy in-file step map, from plans written before umbrella tables carried that column — is **not** an umbrella: run it normally. Keep this carve-out even though `/plan-feature` no longer emits that shape, because it covers plans already on disk: without it `/execute` refuses the file, and nothing else runs it.

4. Use the resolved path as the plan to execute in every step below.

5. **Eligibility check (`MODE=codex` only, before any spawn).** Collect every path the plan's tasks target — each `### {ACTION} <path>` heading plus every path named in an `EXPECT` line. If any is under `.claude/`, `.agents/`, `.git/` or matches `.env*` → STOP: "This plan edits harness/config paths that codex mode forbids — run `/execute <plan>` (Claude executor)." Supported scope for codex mode is **product code and tests**; nothing else.

6. **Tracker comments — freshness check (solo start, both modes, before any code or spawn).** **Opt-in:** `workflow.tracker_comments` in `.claude/project-profile.json` is not `true` (absent, `false`, no profile) → skip this item and its report line. Team mode (`.agents/team/session.json` exists) skips this — the coder prompt carries the team check (`.claude/team/prompts/coder.md`). Tracker `none` → skipped. Otherwise run [.agents/reference/tracker-comments.md](../../.agents/reference/tracker-comments.md) §5 for the plan's ticket key (baseline by §5.3 — the plan's own, never a newer spec's) via `node .claude/lib/tracker-snapshot.mjs compare <baseline> <fresh>`, and react by §6 (solo `/execute` row):
   - exit `0` → one line, continue;
   - exit `3` → **STOP before any code**: list each id with its created time and first sentence; the user decides — update the spec/plan first (re-reconcile, new snapshot) or continue with the dispositions recorded in the ledger (§6 → Solo decisions);
   - exit `4` or a failed read → ask whether to continue without the check; the baseline stays as it is.
   - no baseline (`-`) and no ledger in the plan or its source spec → offer the one-time **Adopt** first (tracker-comments.md §6 → Adopt).

   The decision is the supervisor's in `MODE=codex` too — Codex is never spawned before it. Carry the line into the report.

Read the resolved plan file.

## Codex executor mode (MODE=codex only)

Claude stays the **supervisor**: it resolves the plan, guards the tree, spawns one write-enabled Codex, then re-validates everything Codex claims. Codex performs sections `### 1.` to `### 4.` of `## Execution Instructions`; Claude performs the rest. Full rationale and the guardrail text live in [.agents/reference/codex-spawn.md → Executor mode](../../.agents/reference/codex-spawn.md).

1. **Clean-tree precondition.** `git status --porcelain` must be empty. Otherwise STOP: "`codex` mode needs a clean tree — run `/commit` first, then `/execute codex <plan>`." A write-enabled Codex never runs on uncommitted work. A ledger or snapshot update from the tracker check (Phase 0 step 6) leaves the tree dirty by design — commit it first; `/execute` never commits it itself.

2. **Baseline capture** (into the session scratchpad `$SCRATCH`, never `/tmp`):

   ```bash
   bash .claude/lib/git-baseline.sh capture "$SCRATCH/baseline"
   ```

   One script, shared with `/check-implementation codex`, so both snapshots are taken identically; what it covers is in `codex-spawn.md` → Executor mode. Also note the current `git status --porcelain` (empty here) — the terminal states in step 4 measure "delta" against it.

3. **Spawn** through the wrapper, `run_in_background: true`, never a trailing `&`:

   ```bash
   CODEX_EFFORT=medium \
   SANDBOX=workspace-write \
   PROMPT="<prompt below>" \
   OUT="$SCRATCH/execute-codex.final.md" \
   LOG="$SCRATCH/execute-codex.log" \
   REPO="<repo-root>" \
   bash .claude/lib/codex-bg.sh
   ```

   No `SCHEMA` — the result is a prose report. `medium` is deliberate (`codex-spawn.md` → Effort matrix): the plan is the thinking; the executor needs speed and obedience, and Claude re-validates.

   **Prompt** (fill the `<...>` slots):

   > You are implementing an approved plan in this repository. First orient yourself: read `.claude/commands/prime.md` and follow its quick-mode steps (read `CLAUDE.md`, `.agents/memory/index.md`, `.agents/memory/project-brief.md`, `.agents/memory/architecture.md`). Do not run it as a slash command — you have none; read the file and do what it says. Two carve-outs: read `CLAUDE.md` in full (prime.md calls it "already injected" — that is not true for you), and skip prime.md's repo-state step (`git rev-list` is outside your git allowlist).
   >
   > Then open `.claude/commands/execute.md` and perform **only** the sections `### 1.` to `### 4.` under `## Execution Instructions` for the plan `<plan-path>`. Skip 2.5, 5, 6 and 7. Ignore the LSP and Context7 bullets in 2.a–2.c — you have neither; the plan's `file:line` references and API notes are your documentation. **Ignore the `## Codex executor mode` section entirely — it is the supervisor's script, not yours; do not spawn codex, do not poll.**
   >
   > Guardrails (non-negotiable): **paste here, whole and verbatim, the canonical block from `codex-spawn.md` → Executor mode → "Prompt guardrails — the canonical block"** — never retype it; it is the single source, shared with the `/check-implementation codex` fixer — then add the executor delta:
   > - Stay inside the plan's files and their tests. Do not "improve" neighbouring code.
   >
   > Output: the `## Output Report` shape from `execute.md` (Completed Tasks · Tests Added · Validation Results) followed by `## Deviations` (every skipped, altered or blocked step, with the reason — or `none`). Output only that report as your final message.

4. **Poll** per `codex-spawn.md` → polling loop: `FIRST_CHECK = 8 min`, `POLL_INTERVAL = 3 min`, `HARD_KILL = 90 min`. Pass the same `/execute codex <plan>` input verbatim as the wakeup `prompt`; on a wakeup with a spawn already in flight, skip Phase 0 and resume here. Cancel the wakeup on every exit path (`ScheduleWakeup stop: true` — `codex-spawn.md` → polling loop, step 3).

   **Write-mode terminal states** (`codex-spawn.md` → Executor mode carries the rule and why): **never re-run the same prompt on a tree that already carries its partial output**; a corrective re-spawn with a *different* prompt on a fresh baseline (step 5.6) is allowed. "Delta" = changes **since the pre-spawn `git status --porcelain`** (step 2):

   | State | Action |
   |-------|--------|
   | exited + `<out-file>` empty + **no delta** | DONE-FAILED → stop sentence → retry once; second failure → STOP "executor failed" |
   | exited + `<out-file>` empty + **delta present** | DONE-NO-REPORT → stop sentence → **no re-spawn**; run step 5 in full on the delta and say Codex returned no report |
   | exited + `<out-file>` non-empty | DONE-OK → step 5 |
   | elapsed `>= HARD_KILL` | `TaskStop`, stop sentence → **STOP, no retry**: tree left as-is, plan **not** moved, report what `git status` shows |

5. **Supervisor verification — in this order, every step mandatory:**

   1. **Forbidden-action check.** `bash .claude/lib/git-baseline.sh compare "$SCRATCH/baseline"` — exit `1` lists every deviation; new ignored files are `INFO` only (step 4's validation runs create caches). **Any `DEVIATION` line is 🔴 → STOP.** The check passes **only on exit `0` + `BASELINE OK`** — exit `2` (missing baseline, `shasum` absent) prints **no** `DEVIATION` line yet means the check **did not run**: treat it as 🔴 STOP too, never as a pass. Claude never restores a secret — the human does, from their own source.
   2. **Out-of-scope check.** Every path in `git status --porcelain` must be a plan file, a test file for a plan file, or a generated artifact the plan declares (a lockfile it names). Anything else is a 🔴 **blocking** deviation → STOP before the gates, list the paths; the human accepts or reverts — Claude does not revert.
   3. **§2.5 browser validation** in Claude, when the plan requires it and no runner-owned proof settles it.
   4. **Validation commands** — the plan's, then `CLAUDE.md → Validation`, one per Bash call; read the runner's counts, not the exit code.
   5. **`/gates:verify-implementation <plan>`.**
   6. All pass → continue with sections 6–7 below. Any fail / `BLOCK` → **one** corrective re-spawn (same spawn shape; prompt = the failing output / gate findings + "fix exactly these, re-run the validation, report") with a fresh baseline capture before it and the full step 5 after it. Still failing → STOP, plan not moved, findings in the report.

6. **Report** (see Output Report): the `Executor:` line and Codex's `## Deviations` verbatim.

## Execution Instructions

> In `MODE=codex` sections 1–4 are performed by Codex; Claude resumes at the supervisor verification (Codex executor mode, step 5), then 6–7.

### 1. Read and Understand

- Read the ENTIRE plan carefully
- Understand all tasks and their dependencies
- Note the validation commands to run
- Review the testing strategy

### 2. Execute Tasks in Order

**Proof tests first — red before green.** Before the task loop, collect the tests the plan's `## ACCEPTANCE CRITERIA` names in `Proof: test — <test file> :: <test name literal>` lines (for an explicitly passed umbrella sub-step, read them from the umbrella's `## ACCEPTANCE CRITERIA` and apply those whose test this sub-step's tasks name). For each such test: write it first — or, for an existing case the plan names without a task that changes it, leave it unchanged — then run it before implementing the behaviour it proves, and see it fail; a test that cannot compile yet counts as failing. A test that passes without the change proves nothing about the change: unless that behaviour already holds (then `n/a`, below), rework a test this plan writes until it fails for the missing behaviour; an existing case the plan leaves unchanged is not rewritten — the mismatch is a material deviation, reported, not worked around. When the plan orders the test's task after the task that implements the behaviour, pull the test task forward and log it as a routine deviation. Record one line per such test under `### Tests Added`: `red before green: <test> — yes | n/a — <why>` (`n/a` only when the criterion describes behaviour that already holds and the test characterises it). **A bug fix** — the criterion corrects behaviour the base gets wrong: `yes` means the red run failed for the expected reason, the observed failure showing the defect itself (the wrong value, the refusal that should not happen, the exception on valid input), and the test passes after the fix; a compile, missing-symbol or setup failure does not count there, and the line names the observed failure (`yes — <failure>`). This holds for an existing case the plan leaves unchanged too. Elsewhere the rule above stands; running a new test against the old code — a temporary copy or one injected fault, restored afterwards — is your option when it is unclear whether the test can fail (`/gates:verify-implementation` §4 → New and changed tests). Team mode: §7 copies the same line to `## Unattended decisions` in the run notes — in `/execute codex` the supervisor does it, never Codex.

**Entry-point proofs.** A behaviour criterion's proof goes through the user's entry point and is written with the change ([executable-proof.md](../../.agents/reference/executable-proof.md)). An E2E or API proof runs in the project's test runner, which starts the app on a free port and stops it, with external dependencies replaced by fixtures; never start the app from the session. A UI proof covers the main flow plus one edge and fails on new console errors, failed requests and unexpected responses ≥ 400.

For EACH task in "Step by Step Tasks":

#### a. Navigate to the task
- Identify the file and action required
- Read existing related files if modifying
- **If the project exposes an LSP, navigate by symbol** instead of greping/reading whole files: `documentSymbol` to map the target file, `goToDefinition` to jump to a type/util the plan references, `workspaceSymbol` to find the canonical export to import. See CLAUDE.md → Code Navigation (if present).
- **Before a REFACTOR/REMOVE/rename task**: run `findReferences` / `incomingCalls` on the symbol first — confirm every caller, so nothing is left dangling (grep misses some and matches comments).

#### b. Implement the task
- Follow the detailed specifications exactly
- Maintain consistency with existing code patterns
- Include proper type hints and documentation
- **Comments: why, not what — cap 1-2 lines.** Do not narrate the code you just wrote. A comment restating the adjacent statement, echoing a name, or repeating the signature is noise `/deep-review` will delete downstream — don't write it in the first place. See CLAUDE.md → Style & Conventions.
- Add structured logging where appropriate
- When a task calls an external library/framework API, verify current behavior against up-to-date docs (e.g. Context7 `resolve-library-id` → `get-library-docs`) rather than relying on training data — API surfaces drift between versions.

#### c. Verify as you go
- After each file change, check syntax
- Ensure imports are correct — if an LSP is available, `hover` on the imported symbol confirms it resolves and matches the expected signature
- Verify types are properly defined

### 2.5 Validate User-Facing Flows (when the plan requires E2E)

If the plan requires browser validation (e.g. a task or acceptance criterion reading "E2E flow tested in the browser" or similar), validate the running app, not just the code:

**A runner-owned proof settles this section.** When the plan's proof of a UI criterion is a named runner test, its result in the validation run is the check; steps 1–2 below run only for a separately requested live check and never count as the proof.

When `.claude/regression.json` exists (regression.md §16.3), no regression spec is written and the session starts no app during delivery: the catalog change is the deliverable and a `Proof: scenario` stays deferred until a run, while the criterion's entry-point test proof is still written and run in the project's runner and decides the row; the browser fallback below does not run for scenarios; otherwise this section applies unchanged.

1. **If the project has its own E2E-generation command**, run it to generate browser tests. It typically needs the dev server running in the background.
   - Use the flow name from the plan. If unsure, validate the full set.
   - If no such command exists, fall back to step 2.

2. **Fallback via an MCP browser driver** (e.g. Playwright MCP) — drive the app directly for manual validation:
   - navigate to the entry-point URL
   - snapshot the accessibility tree and interactive elements
   - capture a screenshot as validation evidence
   - check console messages for JS errors
   - Save the screenshot path in your output report.
   - close the browser with the same server's `browser_close` — also when the validation stops early; never close a browser by process name.

3. **If E2E infrastructure is missing** (no browser-test runner installed, no `tests/e2e/` directory):
   - Record it as **evidence in your output report**: `E2E: validated manually via MCP; dedicated suite pending runner setup.` — this is not an executable proof: the criterion's row stays as the gate judges its declared proof.
   - Do NOT block plan completion on missing test infrastructure — the requirement refers to validation, not test-code generation.

> **Never tick a task's `- [ ]` marker.** Those markers are **parse anchors** for `/gates:verify-implementation` §2; a completion signal written by the agent whose work is being judged measures its self-report rather than the filesystem, which is precisely what the gate exists to avoid. This forbids the *task* marker only — it says nothing about an umbrella's `## Execution Plan` **Status** cells, which §6 flips in-place for an explicitly passed sub-step.

### 3. Implement Testing Strategy

After completing implementation tasks:

- Create the remaining test files the plan specifies (proof tests were already written or run in §2, recorded there as `yes` or a justified `n/a`)
- Implement the remaining test cases mentioned — a proof case is not rewritten here, it was written or run in §2
- Re-run every proof test from §2 and see it pass
- Follow the testing approach outlined
- Ensure tests cover edge cases

### 4. Run Validation Commands

Execute ALL validation commands from the plan in order:

```bash
# Run each command exactly as specified in plan
```

If any command fails:
- Fix the issue
- Re-run the command
- Continue only when it passes

### 5. Final Verification

Before completing:

- ✅ All tasks from plan completed
- ✅ All tests created and passing
- ✅ All validation commands pass
- ✅ Code follows project conventions
- ✅ Documentation added/updated as needed

### 6. Move Plan to Done

After all validations pass, move the plan file from `active/` to `done/`:

```bash
mv .agents/plans/active/<plan-file>.md .agents/plans/done/<plan-file>.md
```

This marks the feature as fully implemented.

**Backlog write-back (opt-in) — after the `mv`.** No `.agents/backlog.md` → silent no-op. Otherwise detect the format first: a Task table header with `| Size |` and `| Depends on |` is the new format; a `## Work packages` heading or a `| Dependencies |` column is the legacy format → write nothing and say once "legacy WP backlog — write-back skipped; regenerate with `/setup:create-backlog`". A header matching neither shape is malformed → write nothing and report it. Never mix the two rule sets. New format → **DONE rule (whole-Task completion):** for each id on the moved plan's `**Tasks:**` line, grep `.agents/plans/active/` for any other file whose `**Tasks:**` line lists that id — none → set the Task's `Status` to `DONE`; one or more → keep `Status: WIP` (another plan still owns part of the Task). In both cases update `Ref`: `/plan-feature` wrote this plan's `active/` path there — replace it with the `done/` path (append if it is missing). A plan with no `**Tasks:**` line → nothing to write; say so. Touch only `Status` / `Ref` cells — never the table structure. The write is **not committed** here — leave it in the tree for `/commit`. A Task with a `Jira` cell keeps its local `Status` as a cache only: never transition the Jira issue from here.

**Plan owner** — `bash .claude/lib/backlog-source.sh owner` (rules: `.agents/reference/plan-owner.md`), run at write time (R6), after the `mv`: write only under `local` or `legacy`; any other owner writes nothing and reports `Backlog: plan owner <owner> — no backlog write` (an owner switched since `/plan-feature` included). Under `local` the backlog must be ready before the Task lookup and the write: absent or empty → the report names `/setup:create-backlog` instead of a silent no-op; a pre-Scope or legacy file (`node .claude/lib/backlog-check.mjs --json` prints `"legacy": true` or `"preScope": true`), a malformed header or no checker result → no write (a content finding of the checker is not unreadable — R1), the report names the repair (`node .claude/lib/backlog-migrate.mjs --write`, regenerate with `/setup:create-backlog`, or the checker's first error line). Under `legacy` the header predicate above stands.

**Exception — an explicitly-passed sub-step** (the third branch of the Phase 0 umbrella guard): do **not** `mv` it. Flip that row's `Status` to `done` in the umbrella's `## Execution Plan` table, then re-read the table. Rows still not `done` (or `skipped`) → leave the whole family in `active/` and report the remaining step ids — moving one slice would report a feature as shipped while the rest of it is still unwritten. Every row now `done` (or `skipped`) → this run moves the family: `mv` the umbrella, every sub-step file its `File` column names and `<umbrella>.run.md` (when present) to `.agents/plans/done/`, then run the backlog write-back above once, on the umbrella's `**Tasks:**` line. **No backlog write-back for a sub-step on its own** — the family's `**Tasks:**` are written back once, when the whole family moves.

### 7. Memory reflection

**Guard first — skip this step if you will run `/check-implementation` next.** It reflects with the same protocol and richer context, so reflecting here too would risk a duplicate entry. Run this step **only** when `/execute` is your final action before `/commit` (raw execute → commit, no quality loop).

**Team mode** (`.agents/team/session.json` exists): this step is **skipped** — the lesson goes under `## Learnings` in `.agents/team/runs/<run>/notes.md` instead, because `guard-team-memory.sh` rejects a `.agents/memory/` write from every role but `wrapup`. A routine deviation from the plan goes to `## Unattended decisions` in the same notes file; a material one stops the run with `TEAM-BLOCKED: <question>` before `/commit`. Each `red before green: <test> — …` line from `### Tests Added` goes to `## Unattended decisions` as well, where QA and the TeamLead read it.

If it applies, read [.agents/memory/reflection-protocol.md](../../.agents/memory/reflection-protocol.md) and run the **Memory Reflection Protocol** over what you just implemented. Apply its bar strictly — **the default is to save nothing**; a plan that executed cleanly rarely teaches a fresh Claude anything. Save only a non-obvious bug root-cause you hit (`errors.md`), an undocumented quirk that bit you (`api.md`), or a deliberate fix-direction decision (`decisions.md`). Append at most one entry, at the END of the file, and **do not duplicate** anything already in the target file. This does not commit — the memory write is left in the tree for your `/commit`.

## Output Report

Provide summary. First line: `Executor: <claude | codex · effort medium · <elapsed> · <N files>>`. In codex mode append Codex's `## Deviations` section verbatim at the end.

### Completed Tasks
- List of all tasks completed
- Files created (with paths)
- Files modified (with paths)

### Tests Added
- Test files created
- `red before green: <test> — yes | n/a — <why>` — one line per test a `Proof: test` line names (§2; a bug fix: `yes — <failure>`)
- Test cases implemented
- Test results

### Validation Results
```bash
# Output from each validation command
```

### Ready for Commit
- Confirm all changes are complete
- Confirm all validations pass
- Tracker comments (opt-in only): <none new (<read UTC>, n) | new/edited ids → <decision> | uncertain → continued without the check | skipped — <reason>>
- Memory: <appended 1 entry to <file> / nothing worth remembering / skipped — running /check-implementation next>
- Backlog: <ids → DONE | ids kept WIP (other plan active: <path>) | no `**Tasks:**` line | legacy — skipped | no backlog | sub-step — deferred to the family move | plan owner <owner> — no backlog write | not ready — <create / repair>> (**Plan owner** — `bash .claude/lib/backlog-source.sh owner`, rules `.agents/reference/plan-owner.md`: the answer §6 got at write time)
- Ready for `/commit` command

## Notes

- If you encounter issues not addressed in the plan, document them
- If you need to deviate from the plan, explain why
- If tests fail, fix implementation until they pass
- Don't skip validation steps

## Stage end marker (token usage)

At this command's definitive end — its work is done, or it stops for good (STOP, refusal, blocker) —
run exactly this once, as its own Bash call from the repo root with nothing chained before or after
it, as the last step **before** the final report (or handback):

`bash .claude/lib/costs/runtime-mark.sh stage end execute`

Never at a pause that waits for the user (a question, an approval): the stage goes on after the
answer, and a plain reply records no new start. The call writes nothing itself; when the team
harness has registered the stage hook, the hook records it as this stage's end for
`cost.py report --by-stage` (`.agents/reference/token-usage.md` → Stages). Without the hook, and
inside a sub-agent, it does nothing.
