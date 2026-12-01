---
description: Verify implementation correctness and code quality after executing a plan
argument-hint: "[plan-name] [--base <rev>]"
allowed-tools: Bash(bash .claude/lib/branch-model.sh fields), Bash(git merge-base:*), Bash(git cat-file:*), Bash(node .claude/lib/regression/catalog.mjs:*)
---

# /gates:verify-implementation — Verify Plan Execution & Code Quality

Run after `/execute` completes a plan. Validates task completion, runs quality gates, performs deep semantic code review, and checks design compliance. Do NOT modify code — only report findings.

> **Stack note:** The semantic review below has the most depth for **TypeScript/JavaScript** (the most common stack in projects using this starter). Sections explicitly tagged *"TypeScript/JavaScript only"*, *"Node.js only"*, or *"React only"* run conditionally based on the stack detection in Step 0. For other languages (Python/Go/Rust/etc.), the language-agnostic rules (Security, Error Handling, Performance, Best Practices) apply; per-language deep checks would need to be extended in this command.

## 0. Detect Stack

Run a cheap probe to find which manifests are present. It lists only the files that exist and **exits 0 by construction** — `find` returns success whether or not it matches, so an empty stack (a docs-only repo, or this starter template itself) is a valid answer rather than a non-zero exit that aborts the whole skill load. Do not rewrite this as `ls <list>`, `[ -f x ]`, or a `for` loop: each of those exits non-zero when a candidate is missing, and the trailing `|| true` that papers over it is one careless edit away from being dropped.

!`find . -maxdepth 1 -type f \( -name package.json -o -name tsconfig.json -o -name pyproject.toml -o -name Cargo.toml -o -name go.mod -o -name composer.json \)`

Set flags from the output:

| Flag | Condition |
|------|-----------|
| `IS_NODE` | `package.json` exists |
| `IS_TS` | `tsconfig.json` exists OR `package.json` lists `typescript` in deps |
| `IS_REACT` | `package.json` lists `react` in deps |
| `IS_NEXT` | `package.json` lists `next` in deps |
| `IS_PYTHON` | `pyproject.toml` exists |
| `IS_GO` | `go.mod` exists |
| `IS_RUST` | `Cargo.toml` exists |

Use these flags in Steps 3-5 to skip irrelevant sections. Report the detected stack in the final verdict.

## 1. Resolve Plan Context

0. **Base for the existing-test check.** Strip `--base <rev>` from `$ARGUMENTS` (→ `BASE`) before resolving the plan. `git cat-file -e "<rev>^{commit}"` fails → `BASE = none (base <rev> is not a commit)`. No `--base` → `BASE` = `git merge-base HEAD <ref>`, where `<ref>` is the first that resolves: `origin/<trunk>` with `<trunk>` = the `trunk=` value of `bash .claude/lib/branch-model.sh fields`; on an empty value or exit 3, the ref `git symbolic-ref --short refs/remotes/origin/HEAD` prints, used as is (it already reads `origin/<name>`); then `origin/main`; then `origin/master`. Unresolvable → `BASE = none (no base)`. Only §4's Existing tests and New and changed tests read `BASE`; `none` never stops the gate.
1. If `$ARGUMENTS` looks like a plan name (e.g. `phase-3b-ui-hero-score`) → resolve the file under `.agents/plans/active/` or `.agents/plans/done/`.
2. If no argument given → use the **most recently modified** plan file in `.agents/plans/active/`.
3. If no plan found → **diff-only mode** (no spec to compare against). Do **not** STOP. Set `PLAN = none`, derive the scope from the working tree (`git status --porcelain` + `git diff`), skip the checklist/acceptance-criteria/spec axes (Steps 2 and the spec-dependent checks in Step 6), and run only the stack-detected quality gates and the semantic review over the changed files. Tell the user once: `No plan found — running in diff-only mode (checklist skipped; quality gates + semantic review over the working-tree diff).` This mode is what `/check-implementation` invokes when it has no plan; it must not abort here.
4. If a plan was found, read the plan file. Extract:
   - **Tasks** — `## STEP-BY-STEP TASKS`, each with its `- [ ]` marker, `EXPECT` assertions and `VALIDATE` command
   - **Acceptance criteria** — every criterion of `## ACCEPTANCE CRITERIA` with its id (`**E1-2.AC1**`, or the plan-local `**AC-n**` label) and the `Proof:` lines nested under it (`static`, `test`, `manual`, `none` — `/plan-feature` → `## ACCEPTANCE CRITERIA`; plus `scenario` when `.claude/regression.json` exists, regression.md §16.4); mark each `(withdrawn)` criterion; the `Technical checks` sub-list is not a criterion. A criterion without an id gets the label `AC-n` in document order, skipping numbers already used (the same `/plan-feature` rule), so a plan written before the labels still gets stable row ids. A plan that is an umbrella sub-step (`<base>-<N|Na>-*.md` with `<base>.md` in the same directory, `<base>` derived as in `/execute` Phase 0) **and has no active criteria of its own** → §6 reports `Acceptance criteria: n/a (umbrella sub-step — judged on <base>.md)`; a sub-step that carries local criteria gets rows for those, and the feature-wide criteria stay with the umbrella.
   - **Design references** (Figma links, `design.md`, or `.agents/memory/domain/design.md` if the project has one)
   - **Test commands** (from Testing Strategy section) and the **Level 1 proof invocations** — the commands `## VALIDATION COMMANDS` → Level 1 names for the entry-point proof cases
   - **Files expected** to be created or modified

## 2. Task Validation

**The counted list is `## STEP-BY-STEP TASKS`, not `## ACCEPTANCE CRITERIA`.** The acceptance criteria are prose assertions naming no file and no content — they are judged semantically in the review axis (Step 6), never turned into a percentage.

For each task in `## STEP-BY-STEP TASKS`:

- Verify **every** one of its `EXPECT` assertions:
  - `present` / `absent` — `Glob` the named path.
  - `contains` / `not-contains` — **fixed-string** search on the named literal (`rg -F`), never a regex and never an improvised query of your own. The assertion is what the plan declared; substituting a broader query verifies something the plan did not claim.
- Run its `VALIDATE` command. **Contract: exit 0 on success, non-zero on failure.** (The exit-zero-by-construction rule in `.agents/memory/index.md` → Probe Convention governs `!`-prefixed *skill-load* probes only — applying it here would make a failing check indistinguishable from a passing one.)
- Are tests mentioned in the plan present and passing?

**100% of tasks must pass.** One unimplemented task is a `BLOCK`, never a warning — every task in a plan is mandatory, so a partial score describes a feature that was not built.

**Malformed or legacy plans BLOCK — they do not fail open.** If `## STEP-BY-STEP TASKS` contains task headings that carry no `- [ ]` marker or no `EXPECT`, report a **contract error** and `BLOCK`. Reading a pre-contract plan as "zero tasks" would silently make this axis a no-op on exactly the plans that need it.

**`M` is the task count.** Every task is mandatory; the only exclusion is at the umbrella level, where rows whose `Status` is `manual` or `skipped` are not counted. Whenever `M` reaches zero — no tasks at all, or every umbrella row excluded — report `Plan Compliance: n/a (no mandatory tasks)` and fall through to the semantic and quality-gate axes. Never report `0%`.

**Umbrella plans aggregate.** Collect tasks from every sub-step file named in the `File` column of the umbrella's `## Execution Plan` table (links are relative to the umbrella's own directory) and report a single combined `X/Y` across all of them — **excluding rows whose `Status` is `manual` or `skipped`**, which are reported separately rather than counted. A `manual` step is by definition one the pipeline cannot verify from the filesystem (external forms, interactive logins, human judgment); counting it mechanically would fail every umbrella that legitimately contains one. The `n/a` path is only for plans with neither own tasks nor sub-steps.

Report:
```
Plan Compliance: X/Y tasks verified
Missing: [list if any — per task: which EXPECT or VALIDATE failed, and the path or command]
```

If any mandatory task fails, STOP and report as **BLOCK**.

The report then also carries `Acceptance criteria: not evaluated — gate stopped at §2 task <n>` — followed by `— the failed task backs the proof of <id>` for each active criterion whose `Proof: test — <test file> :: <test name literal>` that task backs: its `EXPECT` is `contains — <test file> :: <test name literal>`, or its `IMPLEMENT` / `GOTCHA` names that `<test file> :: <test name literal>` pair (an existing case the plan runs first) — and claims no ledger row (§6 never ran); §4's Existing tests did not run either, nor did its New and changed tests. When a plan-contract error (above) ends the gate at §2, the line reads `Acceptance criteria: not evaluated — gate stopped at §2 plan contract`.

## 3. Quality Gates

**Source of truth: `CLAUDE.md` → `Validation` section.** That section is filled per-project by `/setup:create-CLAUDE_MD` with the actual commands the project uses. Read it and run those commands in sequence.

If `CLAUDE.md` has no `Validation` section, or the section still contains placeholders, fall back to a stack-detected default:

| Stack flag | Fallback commands (run in order, fail fast) |
|------------|---------------------------------------------|
| `IS_TS` + `IS_NODE` | `npm run typecheck` (or `tsc --noEmit`), `npm run lint`, `npm run build`, `npm test` |
| `IS_NODE` (no TS) | `npm run lint`, `npm run build`, `npm test` |
| `IS_PYTHON` | `ruff check .`, `mypy .`, `pytest` |
| `IS_GO` | `go vet ./...`, `go build ./...`, `go test ./...` |
| `IS_RUST` | `cargo clippy`, `cargo build`, `cargo test` |
| (none detected) | Skip Quality Gates with a note; checklist + semantic review still run |

**Level 1 proof invocations.** Then run each Level 1 proof invocation of the plan that the commands above did not already cover, one per Bash call, with its fixtures, and keep its per-case output for §6. Before the first run of an API or UI proof — here or in a task's `VALIDATE` — read the runner configuration or fixture it uses: an invocation that targets a deployed or already-running app instead of one the runner starts from this checkout is not run; it is reported and its row is `unconfirmed` (no executable proof). One the project cannot run here (a missing runner) is reported, never skipped silently.

If any command fails, STOP (fail fast) and report which gate failed.

The report then also carries `Acceptance criteria: not evaluated — gate stopped at §3 <command>` and claims no ledger row; §4's Existing tests did not run either, nor did its New and changed tests.

**Red before you touched anything?** Prove it before blaming the change: `git stash push -u` → re-run the failing gate → `git stash pop`. Still red → pre-existing, report it as such (stale gitignored build output is the recurring cause — never "fix" it with `git clean -f*`). Green after stash → the change did break it.

**Exit 0 is not green.** Read the runner's own "N tests / N files" line; 0 tasks executed means nothing ran, not that everything passed.

**A gate finding describes the target state, not the delta contract.** When a finding is applied as a fix, re-check the fixed code against the plan's acceptance criteria — a fix that satisfies the linter can still remove behaviour the task required.

**Runtime walk.** When the plan has a `## RUNTIME WALK` section with entries, perform `.agents/reference/runtime-smoke.md` → `The walk` after the shell gates instead of the smoke — whatever the Validation paragraph says; its `Runtime smoke:`, `Screen:`, `Environment:` lines and the `Walk:` block go into the report; every `FINDING` row is a gate finding (Critical, or High for a screen `differs`), `WARN`/`SKIPPED` never turn the gate red. Without the section, with `none — …`, or in diff-only mode the reload smoke runs unchanged.

**Conditional runtime smoke.** If the Validation section carries the *Runtime smoke* paragraph and its conditions hold (change touches the named UI paths, an app is reachable — running, or a slot of the environment pool: in team mode, or solo with an `env_pool` contract in `qa-env.json` and no running app, get the app through `.agents/reference/local-env-pool.md` → Reserving for a check **before** judging the condition — in team mode whatever the project's Validation paragraph says about a running app), perform `.agents/reference/runtime-smoke.md` after the shell gates and add its `Runtime smoke:` and `Screen:` lines to the report (and the slot's `Environment:` line when it ran on a pool slot — `/check-implementation` reads the entry point from `Screen:`); a reserved slot is released on every exit (`env-pool.sh release <token>`), a FAIL included. Conditions not met → `Runtime smoke: SKIPPED — <reason>`; a skipped smoke never turns the gate red and never counts as a pass.

Report:
```
Quality Gates: [PASS / FAIL / SKIPPED]
Runtime smoke: [PASS / WARN / FAIL / SKIPPED — <reason> / not configured]
Screen: <route or screen>   Baseline errors: <N>   New after reload: <M>   ← only when the smoke ran (PASS, WARN or FAIL)
Environment: <slot <n> <url> | running app <url>>   ← only when the smoke ran on an environment-pool slot
Walk: …   ← the walk's block, only when the walk ran (runtime-smoke.md → Report)
Source: [CLAUDE.md Validation section / stack-detected fallback / skipped — no manifest]
Details: [which gate failed, if any]
```

## 4. Semantic Code Review

Review **only** files created or modified for this plan. Read context as needed.

Do NOT refactor or rewrite — report findings only.

### CRITICAL — Security (Block if any found, language-agnostic)

These apply to every project regardless of stack:

- `eval` / `new Function` / dynamic code execution with user input
- Unsanitized user input rendered as HTML (`innerHTML`, `dangerouslySetInnerHTML`, `document.write`, template-string interpolation in HTML)
- SQL/NoSQL injection — string concatenation in queries; must use parameterized queries / prepared statements / ORM
- Path traversal — file APIs without `path.resolve` + allowlist prefix validation
- Hardcoded secrets (API keys, tokens, passwords) — must use env vars or a secret manager
- **SSR: server-only secrets embedded into the rendered HTML payload** (any SSR framework) — a value read on the server and serialized into the page, hydration state, or an inlined script reaches the client even though it never appears in client source. Distinct from the bullet above: the secret *is* correctly held in an env var, and still ships.
- Prototype pollution / unsafe object merging from untrusted sources (JS); equivalent in other langs (e.g. Python `pickle.loads` on untrusted data, YAML unsafe load)
- User input passed to subprocess / shell without strict allowlist validation

### HIGH — Type Safety *(TypeScript/JavaScript only — skip if `!IS_TS`)*

Block if ≥3, Warn if 1-2:

- Unjustified `any` — disables type checking. Use `unknown` and narrow, or use precise types
- Non-null assertions (`value!`) without prior guard
- `as` casts that bypass checks — fix the type instead
- `tsconfig.json` changes that weaken strictness
- Implicit `any` from missing return types on public functions

> **Other languages — generalize the principle:** every typed language has its own escape hatches from type/contract guarantees. Flag use of those without justification. Examples: Python — missing type hints on public functions, `# type: ignore`, `Any` from `typing`. Go — bare `interface{}` in public APIs, type assertions without comma-ok pattern. Rust — `unsafe` blocks without invariant comments.

### HIGH — Async Correctness *(TypeScript/JavaScript focus)*

- Unhandled promise rejections — `async` functions called without `await` or `.catch()`
- Sequential `await` inside loops for independent work — use `Promise.all`
- Floating promises in event handlers or constructors
- `array.forEach(async fn)` — does not await; use `for...of` or `Promise.all`

> **General principle for any language:** concurrent operations must be joined or awaited; errors must surface, not silently drop. Equivalents — Python: `asyncio.gather` vs naked `await` in loops; Go: goroutines without `sync.WaitGroup` / channel join; Rust: unawaited `Future`s.

### HIGH — Error Handling

**Generic (any language):**
- Swallowed errors — empty `catch` blocks (or equivalent) that log and re-raise nothing
- Parsing external input (JSON, YAML, query strings, CLI args) without handling malformed data
- Throwing primitives instead of error types — e.g. `throw "message"` (JS) or `raise "..."` (Python)

**TypeScript/JavaScript specific *(skip if `!IS_NODE` and `!IS_TS`)*:**
- `JSON.parse` without try/catch
- React: missing `<ErrorBoundary>` around async / data-fetching subtrees *(only if `IS_REACT`)*

### HIGH — Silent Failure Patterns (language-agnostic)

The most dangerous defects are not thrown exceptions — they are code that silently did nothing (or the wrong thing) while every green signal (test / lint / build) confirmed "success". Flag:

- **Two-state completion that should be three-state.** A boolean `done` / `ready` that collapses "work hasn't started" and "work finished but produced nothing" into one value. A polled/async result should expose a terminal `empty` state distinct from `ready`, and consumers must exit on **every** terminal state (including `empty`), not only on success — otherwise a poller spins forever on a legitimately-empty result. If a paid/critical operation can legally yield zero artifacts, the surface must say so explicitly.
- **Stub-beside-real.** Two similarly-named functions where one is a stub/`TODO` (`send` / `sendReal`, `process` / `processFull`) and the caller is wired to the stub → the feature silently no-ops. A green test that asserts the **stub** was called is a false signal — it encodes the bug. Before trusting a feature works, grep which implementation the caller actually imports; require a real end-to-end check for any "X happens on event Y" claim, not just a unit test.
- **Fire-and-forget on a critical path.** A side effect that **is** the business outcome (email, payment, webhook, queue enqueue) dispatched without awaiting its result and without surfacing failure (`.send().catch(log)` then return success). If the effect is the outcome, await it and propagate a non-success result; reserve fire-and-forget for genuinely best-effort work. Every form/action needs a visible error state for the failure branch — a silent success looks like a stuck button.

### HIGH — Existing tests (language-agnostic)

A test that existed at the base is a regression guard for a criterion an earlier task delivered; making it pass by weakening it removes that guarantee silently.

- **Scope:** files present at `BASE` (§1 item 0) that are tests by this project's own conventions (its test directories, `*test*` / `*spec*` names), plus every file a `Proof: test` line names, plus the runner configuration and selection files the diff changes or adds, untracked ones included (a changed or new selector can stop an unchanged base case from running; `git status --porcelain` lists a new untracked file — read it from the working tree). Read `git diff -M <BASE> -- <those files>` — the working tree against the base, so an uncommitted fix counts.
- **Moved, not removed.** Before judging a removed case or file, look for where it went: rename pairs in `git diff -M --name-status <BASE>` over the **whole** tree (a path filter drops a destination that is not a test path at the base), and the untracked files in `git status --porcelain` (an unstaged move leaves its destination untracked, invisible to `git diff`). A case found intact at the destination was moved — no finding — but only when the project's runner still discovers it there (its configuration or case listing shows the destination is collected); a move out of discovery is judged like an added skip.
- **Finding:** the diff deletes, skips or loosens a test case present at the base — a removed case or file, a removed or weakened assertion (an exact check made looser, an assertion turned into a no-op, an expected value changed to match the new output), an added skip / only / xfail marker or filter — **and** no plan task names that test file with that intent (update, remove or rewrite that case) — a task of this plan, of a sub-step of the same umbrella whose `## Execution Plan` row is `done` (sub-steps stay in `active/` until the whole family moves), or of another plan whose file `git diff -M --name-status <BASE> -- .agents/plans/` shows added or moved (an earlier step of the same umbrella, committed on this branch before this one, say). Adding cases to an existing test file is not this finding.
- **Severity:** High (→ `BLOCK`) with a plan; with no plan (diff-only mode) Medium — reported, not blocking.
- **Regression specs** — only when `.claude/regression.json` exists (regression.md §16.4): files under `runner.spec_dir` — the current config's and the one at `BASE` (`git show <BASE>:.claude/regression.json`), renames followed as in **Moved, not removed** — that exist at `BASE` are in scope; a removed or loosened assertion, or an added `skip` / `fixme` / `fail` marker, there is High in both modes, with no plan-task exemption.
- **Row:** the file, the case, and the edit that weakened it or stopped it running; fix direction `restore the base case (back to its text at the base, and undo any skip, filter or selector change that stopped it running) and fix the code until it passes; if it cannot pass without changing behaviour the plan asked for, it is a decision, not a fix`.
- `BASE = none` → `Existing tests: not evaluated — <why>`; never a pass claim.

### HIGH — New and changed tests (language-agnostic)

A green test proves something only if it would go red on a wrong product. Every test case the change adds or changes is judged here — named by a `Proof:` line or not, with a plan or in diff-only mode — from the read alone: no run, no edit of the tree.

- **Scope:** the test cases added or changed in files that are tests by this project's own conventions (its test directories, `*test*` / `*spec*` names, and the helpers and stubs those cases call). With a plan, or with `--base`: compared with `BASE` (§1 item 0) — `git diff <BASE>` plus the untracked files of `git status --porcelain`, read from the working tree. Diff-only mode without `--base`, or `BASE = none`: the working-tree change set — `git diff HEAD` plus those untracked files (said once on the report line). An unchanged case a `Proof: test` line names is judged by the same rule in its §6 row.
- **The rule:** for each case, name one concrete wrong result of the product at which a reachable assertion of that case fails, and say where the expected value comes from — a literal, a worked example, the spec or the plan, a fixed vector; never a value the code under test produces. For a case a `Proof: test` line names, the wrong result must violate that criterion, and the line names the assertion that catches it. One example is enough. A case for which this cannot be said is a finding.
- **Findings — the kinds:**
  - *tautological* — the expected value is produced the same way as the code: a helper shared by the test and the product, a result compared with itself;
  - *assertion never reached* — an empty collection in the loop, a skip counted as a pass, a missing tool that turns the case into a pass;
  - *success on any failure* — "non-zero exit" accepted where one specific refusal is meant, so a crashed helper passes too;
  - *empty output as the only check* — no exit status asserted, so a call that failed silently passes;
  - *the stub answers for the product* — reading back what the stub was told to answer; a stub that accepts what the real tool rejects (Stub-beside-real above covers a caller wired to a stub; this is the test's own stub);
  - *a text check presented as a behaviour proof* — a fixed-string pin on a document or source text cited as proof of what runs.
- **Passes:** a text check whose claim is the text itself (its wrong result: the required text is missing or changed) — it proves that text and nothing more; a test characterising behaviour that already holds (`red before green: <test> — n/a — <why>`), when its wrong result can be named; an assertion on a call where sending that call is the effect; an invariant the spec or the plan states between two runs of the product (idempotence: a second call leaves the first result unchanged), when the wrong result names the state the second call would change.
- **Severity:** High (→ `BLOCK`) with a plan; with no plan (diff-only mode) Medium — reported, not blocking.
- **Row:** the file, the case, the kind, and the fix direction — the independent expected value, the specific refusal or status to assert, the assertion that must be reached; for a text check cited as a behaviour proof, a test that runs the behaviour, or — only when the criterion is itself a text or structural fact — the proof re-declared as `static`.
- **Report:** one line per judged case, `<file> :: <case> — fails if <wrong result>; expected from <source>`; a case that fails the rule gets its finding row instead.

### HIGH — Idiomatic Patterns *(JavaScript/TypeScript only — skip if `!IS_NODE`)*

- Module-level mutable shared state — prefer immutable data and pure functions
- `var` usage — default to `const`, use `let` only for reassignment
- Callback-style async mixed with promises — standardize on async/await
- `==` instead of `===` — strict equality everywhere

### HIGH — Node.js *(only if `IS_NODE`)*

- Synchronous `fs` inside request handlers — blocks event loop
- Missing input validation on external data — use schema validation (zod, joi, ajv)
- Unvalidated `process.env` access — validate at startup with fallbacks
- Mixing `require()` and ESM without explicit intent

### MEDIUM — React / Next.js *(only if `IS_REACT`)* (Warn only)

- Missing dependency arrays in `useEffect` / `useCallback` / `useMemo`
- Direct state mutation — return new objects instead
- `key={index}` in dynamic lists — use stable unique IDs
- Derived state computed inside `useEffect` — compute during render instead
- Server-only modules imported into client components *(extra weight if `IS_NEXT`)*

### MEDIUM — Performance (Warn only)

**Generic (any language):**
- N+1 queries in loops — batch or parallelize
- Expensive computations recomputed every render/request without memoization
- Large barrel imports — prefer named imports or tree-shakeable alternatives

**React-specific *(only if `IS_REACT`)*:**
- Inline objects/arrays passed as props — cause unnecessary re-renders
- Missing `useMemo` / `React.memo` for expensive renders

### MEDIUM — Best Practices (Warn only, language-agnostic)

- `console.log` / `print` left in production code — use a structured logger
- Magic numbers / strings — use named constants or enums
- Deep optional chaining without fallback (`a?.b?.c?.d`) — add `?? fallback`
- Inconsistent naming — follow language convention (camelCase JS/TS, snake_case Python/Rust, etc.)

### MEDIUM — Comment noise (Warn only, language-agnostic)

Report narration added by this change: a comment restating the adjacent statement, echoing a variable / constant / function name, or repeating what the signature already says. Also flag a multi-line justification attached to a one-line change — that reasoning belongs in `.agents/memory/` or the spec, with a one-line pointer from the code.

**Do not flag** a comment that records a genuine *why* — a vendor quirk, a rejected alternative, a non-obvious invariant, or a workaround with a ticket reference. Those are the comments the rule exists to protect, and a warning on one trains the reader to ignore this whole section.

> Warn only, deliberately: this command is read-only. `/deep-review` standard 8 is what deletes the noise, and `guard-comments.sh` is what nudges at write time. See CLAUDE.md → Style & Conventions.

## 5. Design Compliance (UI plans only)

Skip this section if the plan has no design references.

- **Design tokens**: No hardcoded literal values for colors, spacing, fonts, or radii. Use whatever the project standardized on — read it from CLAUDE.md → Style & Conventions rather than guessing: utility classes, CSS custom properties, theme tokens, or design-system components. Judge against the convention the codebase actually uses.

  **Audit both directions.** Checking only "does the referenced token exist and match?" misses the most common real drift — writing `#1a1a1a` where a token already holds `#1a1a1a`:

  - A raw literal where a **same-value token already exists** is a defect.
  - A literal is allowed only when **no token exists** for that value, and only with a one-line justification.
  - Do not mix token references and literals for the **same property** in one component.
  - Token sourcing must stay **consistent across breakpoints**.

  > **Over-correction guard:** a genuinely token-less literal that carries its justification is **not** a defect — do not flag it. Flagging those is how a team learns to ignore this section.
- **Animations**: No `transition: all`. Use explicit properties with named easing curves. If the project has a documented animation language (e.g. `.agents/memory/domain/design.md`), follow it.
- **Accessibility**: ARIA labels, focus management, keyboard navigation, color contrast (WCAG AA minimum).
- **Reduced motion**: Respect `prefers-reduced-motion` for all animations.
- **Responsive**: Proper breakpoints for all layouts, expressed the way this project expresses them — utility-framework breakpoint prefixes, media queries, or container queries. Flag a layout that hardcodes one viewport, not the syntax it chose.

## 6. Plan-Specific Validation (Spec axis)

This is the **spec axis**: distinct from the semantic review above (which judged whether the code is *correct*), this judges whether the change implements the *right thing* — what the plan asked for, no more and no less. Correct code that builds the wrong feature still fails here. Check the diff against the plan along three independent lines, and **quote the plan/spec** for every finding:

- **(a) Missing / partial requirements** — a requirement or task in the plan that is not implemented, or only partially. Name it verbatim. Acceptance criteria are judged in the ledger below, never twice.
- **(b) Unasked-for behavior / scope creep** — code that does something the plan did **not** ask for (extra endpoints, options, side effects, abstractions built "for later"). Unrequested scope is a risk, not a bonus — flag it so the user decides whether it belongs.
- **(c) Wrong implementation** — a requirement that *is* addressed, but in a way that contradicts the plan's intent or contract (different shape, different semantics, different edge-case behavior than the spec describes).

Then the concrete checks:

- The **acceptance-criteria ledger** below — one row per active criterion.
- **Regression catalog** — only when `.claude/regression.json` exists (regression.md §16.4): run `node .claude/lib/regression/catalog.mjs --delta <CBASE> --plan <plan>`, `CBASE` = `git merge-base HEAD origin/<line>` with `<line>` from the source spec's `## Regression scenarios` `base: <sha> (<line>)` entry (resolved now; the recorded `<sha>` is approval provenance only), else `BASE`; diff-only mode `--delta <BASE>`; no base → `--delta none` (report `delta: not evaluated — no base`); exit 1 → each error line is a High finding, exit 2 → `BLOCK`.
- Are all **dependencies** declared in the plan actually imported and used?
- If the plan specified **test files** — do they exist, run, and pass?
- If the plan specified **i18n keys** — are they present in all locale files?
- If the plan required **E2E** — was it validated? Use the project's test runner, a browser driven through MCP Playwright — close it with that server's `browser_close` when the check is done; the named runner test of the plan's Level 1 invocation is the check (executable-proof.md) — a manual observation is not an executable proof.

If there is no plan (diff-only mode), skip (a)-(c) and the ledger — there is no spec to compare against — report `Acceptance criteria: n/a (no plan)`, and run only the concrete checks that apply.

### Acceptance-criteria ledger

One row per active criterion of the plan — id, verdict, effect, evidence. It replaces a single judgement over all criteria: a criterion nobody judged shows as a row, it never disappears.

| Verdict | When | Effect |
|---|---|---|
| `met` | the declared proof holds: static evidence cited `file:line`; or the named test exists, **that named case ran and passed** in the §3 run (not skipped, not filtered out — a green file is not enough) and its assertions exercise the criterion — a wrong result that violates the criterion fails a reachable assertion (§4 New and changed tests); for a behaviour criterion the test goes through the user's entry point and ran in this session's §3 run; with `.claude/regression.json` present, a `Proof: scenario — <ID>` for which the §6 Regression catalog run printed `proof <ID> green <run_id>` (evidence `green run <run_id>`, regression.md §16.4) | `—` |
| `unmet` | the code contradicts or misses the criterion; a declared `static` literal is absent | `BLOCK` (High) |
| `unconfirmed` (declared `test`) | the declared test is missing, failing, or does not assert the criterion — or fails §4's New and changed tests rule for it (an empty proof: no wrong result of the criterion fails it) | `BLOCK` (High) |
| `unconfirmed` (no executable proof) | a behaviour criterion proven only by `static`; a `Proof: manual` line without ` — reason: `, or whose reason is not one of executable-proof.md §6 (empty, "it is UI", "it takes time"); a behaviour criterion proven by `Proof: none — <why>`; with .claude/regression.json present, a behaviour criterion whose only proof is a scenario, tagged or not, and a tagged behaviour criterion without an entry-point `test` — a scenario beside a justified `manual`, whatever its other lines (decided before the weakest-verdict rule combines the proofs); a `test` that stays below the entry point when an entry-point test is possible; an API or UI test whose invocation does not start the app from this checkout (it targets an app already running — read the runner configuration or fixture the invocation uses); an executable UI proof that does not fail on new console errors, failed requests or unexpected responses ≥ 400, or whose main flow or planned edge is not asserted — evidence `re-declare the proof` when the plan's own line is the cause | `BLOCK` (High) |
| `unconfirmed` (declared manual) | a `Proof: manual — … — reason: …` line whose reason is one of executable-proof.md §6 and says why this criterion's entry point cannot be exercised (e.g. no E2E runner configured, for a UI criterion) — evidence `manual — <what-and-where> — reason: <reason>` | `WARN` (Medium) |
| `unconfirmed` (other) | a test that exists but whose run cannot be shown; a bug-fix criterion whose test passed but whose red before is not declared `yes — <failure>` (`unconfirmed — repro not shown red`) | `WARN` (Medium) |
| `deferred` | with `.claude/regression.json` present, `Proof: scenario — <ID>` without that line on a criterion that is not behavioural (evidence `deferred — <ID>`, regression.md §16.4) | `—` — informational: listed, no warning, verdict unchanged |

- **That named case ran.** First read the §3 commands themselves and their effective selectors: a selection that excludes the named case (a step list, a filter, a skip flag) settles the row once no §3 command that could run it admits it (one command excluding it while another ran it is no exclusion) — filtered out, `unconfirmed` with effect `BLOCK` against a declared `test` — even when the log prints no skip line. Then read the §3 run's detailed output for the named case (a suite's per-step log, not only its summary line). When the selection admitted the case but the output does not list cases, run once more only when the project's supported invocation can **identify that case** — select it, or report per case — with its fixture setup and isolation (never a direct file call that bypasses them), and only when no standing restriction forbids test runs (an order suspending them, say); one such run serves every criterion backed by the same invocation. A step that reruns a whole group with the same summary-only output shows nothing new: skip it. No such invocation, or a forbidden run → `unconfirmed — test exists, run not shown` (`WARN`), never a direct file call that bypasses its isolation. A run that shows the named case skipped, filtered out or failing is not "not shown": against a declared `test` it is `unconfirmed` with effect `BLOCK`.
- **Entry point.** A behaviour criterion is `met` only through a test that goes through the user's entry point (executable-proof.md §2) and ran in this session's §3 run (or its targeted rerun under **That named case ran.**) — a CI log or an earlier session is not that run; §3 runs the plan's Level 1 proof invocation.
- **UI main flow and edge.** A UI behaviour criterion's row names the executed case(s) and a reachable assertion for both the main flow and the planned edge; one case may cover both.
- **Scenario beside a test.** With `.claude/regression.json` present, a criterion that carries both an entry-point `test` and a `Proof: scenario`: the test decides, the scenario's status is evidence only and is left out of the weakest-verdict rule (regression.md §16.4).
- **Re-declare the proof.** A `BLOCK` row caused by the plan's own `Proof:` line carries evidence `re-declare the proof`: the caller's fix loop replaces the invalid `Proof:` line — never adds a test beside it, since the weakest-verdict rule would pick the old line again — keeps a scenario the criterion must carry, may add the Level 1 proof invocation the new test needs, and never edits the criterion text.
- **Several proofs, one row.** The weakest verdict wins: `unmet` › `unconfirmed` › `deferred` › `met`. Between two `unconfirmed` proofs the one with effect `BLOCK` wins over `WARN`, and the row keeps that proof's file, case and reason as its evidence.
- **`Proof: scenario` rows** (only when `.claude/regression.json` exists): `met` with evidence `green run <run_id>` only on the script's `proof <ID> green <run_id>` line — the newest run record on this machine that ran the scenario is GREEN and bound to the current catalog, config, spec closure and evaluated code (regression.md §16.4); otherwise the row stays `deferred — <ID>`.
- **Evidence of a `deferred` row** carries the plan's own words: the what-and-where of a `Proof: manual` line, or the reason of a `Proof: none` line — it is the manual-check list a reader acts on without reopening the plan. A declared-manual row's evidence carries the plan's what-and-where and its reason the same way.
- **Red before.** A `met` row proven by a test shows the coder's declaration — `red before: declared yes | n/a | not recorded` — read from the `red before green: <test> — …` line (`/execute` → `### Tests Added`; in team mode the run notes' `## Unattended decisions`). It changes the verdict only for a bug-fix criterion whose test row would otherwise be `met` (ran, through the entry point, every required assertion reached): no `declared yes — <failure>` → `unconfirmed — repro not shown red` (`WARN`); a row already `BLOCK` stays `BLOCK`.
- **Completeness.** On a complete audit every active criterion appears exactly once; a missing or duplicated id is reported at the top of the block, never dropped. Before the verdict, compare the rows with the plan's active criteria and add a row for any the ledger lacks. Two active criteria that share an id each get their own row (`<id> (1)`, `<id> (2)`) — one row never stands for two criteria — and the notice names the id. Withdrawn criteria get no row and are not counted.
- **Legacy plan — no `Proof:` line anywhere.** It does not block: classify each criterion yourself — a structural one is judged as `static` (cite `file:line`), a behavioural one is `met` only through a test as above, else `unconfirmed — no executable proof` (`WARN`).
- **A criterion without a valid `Proof:` line in a plan that has them**: a structural one is judged as `static`; a behavioural one is `unconfirmed — no proof declared` with effect `BLOCK` and evidence `re-declare the proof` — the compatibility warning above is only for a plan with no `Proof:` line anywhere.
- **No plan** → `Acceptance criteria: n/a (no plan)`; an umbrella sub-step without local criteria → the §1 `n/a (umbrella sub-step …)` line.

## 7. Final Verdict

```markdown
## Verification Report: [plan-name]

### Detected Stack
[e.g. "TypeScript + Next.js + Tailwind" / "Python + FastAPI" / "Go" / "unknown"]

### Plan Compliance
X/Y tasks verified | Missing: [list or "none"]
[or, when M is zero:] n/a (no mandatory tasks)

### Quality Gates
Source: [CLAUDE.md Validation / stack-detected fallback / skipped]
- [Each gate command]: [✅ / ❌ / N/A]
Runtime smoke: [PASS / WARN / FAIL / SKIPPED — <reason> / not configured]
Screen: <route or screen>   Baseline errors: <N>   New after reload: <M>   ← only when the smoke ran
Environment: <slot <n> <url> | running app <url>>   ← only when the smoke ran on an environment-pool slot
Walk: …   ← the walk's block, only when the walk ran (runtime-smoke.md → Report)

### Semantic Review
Critical: [N] | High: [N] | Medium: [N]

[If issues found, list in table:]
| Severity | File | Line | Issue | Fix |
|----------|------|------|-------|-----|

Existing tests: [<n> findings | none | not evaluated — <why>]
New tests: [<n> judged · <k> findings | none in scope][ · scope: working tree]
[one line per judged case — §4 New and changed tests → Report]
Regression catalog: ok | <n> findings[ · delta: not evaluated — no base]   ← only when .claude/regression.json exists (regression.md §16.4)

### Acceptance Criteria
[Completeness: missing <ids> | duplicated <ids>]   ← only when not complete
Acceptance criteria: total=<n> met=<n> unmet=<n> unconfirmed=<n> deferred=<n>
| Id | Verdict | Effect | Evidence |
|----|---------|--------|----------|
[or the single line:] Acceptance criteria: n/a (no plan) | n/a (umbrella sub-step — judged on <base>.md) | not evaluated — gate stopped at <§2 task <n> | §2 plan contract | §3 <command>>

### Design Compliance
[✅ Pass / ⚠️ Warn / N/A]

### Verdict
[✅ APPROVE / ⚠️ WARN / ❌ BLOCK]

Next steps: [ready for commit / fix listed issues / ask user]
```

> **Diff-only mode (`PLAN = none`):** there is no plan, so report `Plan Compliance: N/A` and **drop every task clause below** — the verdict is decided by quality gates + semantic-review severity **only** — there is no ledger (`Acceptance criteria: n/a (no plan)`), and the Existing-tests and New-tests findings are Medium (except a weakened spec under `runner.spec_dir` when `.claude/regression.json` exists — High, regression.md §16.4). Read each rule as if its task clause were absent (e.g. Approve = no Critical/High issues and all gates pass; Warn = only Medium issues; Block = any Critical/High issue, or any gate fails).

The two axes are decided separately. **Task axis** (`## STEP-BY-STEP TASKS`, §2): any mandatory task failing → `Block`; all passing, or `n/a`, → no objection from this axis — there is no warn band here, because a task is either done or it is not. **Semantic axis** (the acceptance-criteria ledger + review issues): the warn band lives here — Medium issues and `WARN` ledger rows — where a finding is a matter of judgement. `deferred` rows are listed and change no verdict.

**Approve**: No Critical/High issues, all gates pass, all mandatory tasks pass or `n/a`, and no `unmet` or `unconfirmed` ledger row *(task and ledger clauses N/A in diff-only)*.
**Warn**: Only Medium issues and/or `unconfirmed` ledger rows with effect `WARN`, with the task axis clean *(task clause N/A in diff-only)*. **Report** the Medium issues in the verdict and stop there — this gate is read-only (see CRITICAL Rules). Recording them in `.agents/memory/errors.md` and any user decision belong to the caller (`/check-implementation`'s memory-reflection / escalation steps), not to the judge.
**Block**: Any Critical issue, or **any High issue**, or any gate fails, or **any mandatory task fails**, or a plan-contract error, or any `unmet` ledger row, or any `unconfirmed` ledger row with effect `BLOCK`, or an Existing-tests High finding, or a New-tests High finding *(task and ledger clauses N/A in diff-only)*. (Any High blocks — this closes the 1–2 High gap so every gates-pass outcome maps to exactly one of `APPROVE`/`WARN`/`BLOCK`, which the caller requires; it also aligns with Approve's "no Critical/High". The earlier "≥3 High" threshold left 1–2 High with no verdict once the task clause is N/A.)

## CRITICAL Rules

- **NEVER auto-fix or rewrite code** — report only.
- If quality gates fail, skip semantic review and the ledger (fail fast) — report `Acceptance criteria: not evaluated — gate stopped at …`.
- If E2E infrastructure is missing, do NOT block — note it and continue.
- Respect the project's actual toolchain as defined in `CLAUDE.md` (especially the `Validation` section) and the plan.
