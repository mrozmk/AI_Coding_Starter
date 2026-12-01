# Reference: executable proof of behaviour criteria

The rule behind every `Proof:` line on a criterion about behaviour. It is **not** a slash command —
`/plan-feature`, `/quick-change`, `/execute`, `/gates:verify-implementation`,
`/check-implementation` and the team prompts point here and apply it.

**Why it exists.** QA reads the code and runs the tests; a criterion proven `manual` used to stay a
silent `deferred` row that nobody ran before the merge. A defect found after the merge costs a new
ticket and a new run — the proof that would have caught it is cheaper written with the change.

**The rule in one line:** every behaviour criterion carries an executable proof through the user's
entry point, written by the coder with the change and run in the gate's own run; a bug fix starts
with a repro test; `manual` survives only with a stated reason and then shows as a warning.

---

## 1. Behaviour criterion

A criterion is **behavioural** when it asserts what happens when something runs: an output, an exit
code, a refusal, a response, a written record, a screen state. Such a criterion needs an executable
proof (§2).

A structural or text fact — what a module exports, a type at a boundary, a config value, a sentence
in a document — is not a behaviour criterion. It stays `Proof: static — <path>[ :: <literal>]`.

When in doubt, ask what a wrong implementation would change: if only running something would show
it, the criterion is behavioural.

## 2. Entry point per surface

The proof goes through the entry point the user (a person, a script, a client) actually uses:

| Surface | Entry point | The proof |
|---|---|---|
| CLI / script | the real command as the user types it, through its wrapper | a test that runs the command and asserts the exit code, the output and the files it writes |
| Hook | the hook invoked with its real event JSON, as the harness passes it | a test that feeds the event on stdin and asserts the decision and its message |
| API | an HTTP call to the endpoint | a test that calls the endpoint on a server the test runner starts (§3) and asserts status and body |
| UI | the screen in a browser | an E2E test of the main flow plus one edge, run by the project's E2E runner (§3, §4) |
| Library | its public API | a test that calls the exported function or class, never an internal helper |

A unit test below the entry point may add coverage, but it is not the proof: it can pass while the
wiring between the entry point and the unit is broken.

The form is `Proof: test — <test file> :: <test name literal>`. The plan's `## VALIDATION COMMANDS`
→ Level 1 names the invocation that runs the case with the project's fixtures — the E2E runner's own
command when the normal test command excludes that suite.

## 3. The test runner starts the app

An API or UI proof needs a running app, and the **test runner** brings it up:

- it starts the app for the test on a free port, waits for readiness and stops it at the end (for
  example a runner's own web-server option);
- external dependencies (payment, mail, third-party APIs) are replaced by fixtures;
- it never reuses an app that is already running, and never targets a deployed environment.

An app the runner starts inside a test is not a session starting the app (`team-mode.md` §9): it is
allowed, and outside the environment pool unless the project declares heavy slots (none in v1). A
session never starts the app itself — not to try the flow, not to help the test.

## 4. Errors count

An E2E proof fails on new console errors, failed requests and unexpected responses ≥ 400 during the
flow. The check is asserted in the case itself or in a shared fixture the case uses.

- A response ≥ 400 the flow expects — the edge that asserts a refusal — is listed in the test, so
  it is not counted as unexpected.
- "New" means not present before the flow started, the same reading as the baseline step of
  `runtime-smoke.md` → Baseline.

A UI proof that only checks the happy path's final screen, without this check, is not an executable
proof of the criterion.

## 5. Bug fix — repro first

The first test the plan orders for a bug-fix criterion reproduces the defect:
red for the defect before the fix, green after.

- The coder records `red before green: <test> — yes — <failure>` (`/execute` → Proof tests first);
  the failure named is the defect itself — the wrong value, the refusal that should not happen,
  the exception on valid input.
- A compile, missing-symbol or setup failure is not the red.
- A repro that passes before the fix proves nothing about the fix: rework it until it fails for
  the defect.

## 6. Manual — only with a reason

When no executable proof exists, the criterion is proven by:

```
Proof: manual — <what a human observes, and where> — reason: <why no executable proof exists>
```

The reason says why this criterion's entry point cannot be exercised. Valid reasons:

- the project has no E2E runner — only for a criterion that needs one (a UI flow), never for a CLI
  command the test can run directly; record a follow-up to add the runner;
- an external system or device the run cannot reach, with no fixture for it;
- a judgement no assertion can make (a visual impression, wording tone).

Not reasons: "it is UI", "it takes time", an empty reason, no reason. A `manual` line without a
valid reason is no executable proof — the gate blocks it.

`Proof: none — <why>` is read in older plans only — on a behaviour criterion: no executable proof.

A tagged behaviour criterion carries an entry-point `Proof: test` beside its scenario proof
(with `.claude/regression.json` present, `Proof: scenario`, regression.md §16.2): the test decides
its ledger row, the scenario's status is evidence only.

## 7. Who checks what

| Who | What |
|---|---|
| `/plan-feature` Step 5.1f items 7–9 | one 🟠 finding per criterion without an executable proof through the entry point, a UI criterion without the main flow plus one edge, a bug fix without a repro test ordered before the fix |
| `/quick-change` Phase 2 proof self-check | the same three checks, one line per criterion, with or without Codex |
| `/execute` | writes the proofs with the change; a bug fix's repro test first, red before green |
| `/gates:verify-implementation` §6 | `met` only through the entry point in this session's §3 run; `unconfirmed` (no executable proof) `BLOCK`; `unconfirmed` (declared manual) `WARN`; `unconfirmed — repro not shown red` `WARN`; `re-declare the proof` when the plan's own `Proof:` line is the cause |
| `/gates:verify-implementation` §3 runtime walk | walks the plan's RUNTIME WALK flows and screens on a reserved slot (runtime-smoke.md); a FINDING is a gate finding; never a pass when nothing ran |
| `/check-implementation` | loops on every `BLOCK` row; on a `re-declare the proof` row it may edit only the `Proof:` lines and the Level 1 invocation, never the criterion text |
| QA record | carries each `WARN` row as `Warnings: AC <id> unconfirmed` with its manual check and reason (`team-mode.md` §7) |
| TeamLead | decides each such open item at acceptance (`team-lead.md` §8) |
