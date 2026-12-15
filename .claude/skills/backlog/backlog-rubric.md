# Backlog rubric — what `@start-critic` grades `.agents/backlog.md` and its Epic files against (`/check-backlog`, `/setup:create-backlog`)

Every rule has an id; a finding cites one (`rule: "K2"`) or `other:<named principle>`. The rubric
judges **judgement calls** the mechanical checker cannot make. It grades **live** Tasks and their
**current** acceptance criteria — the file `/check-backlog` passes next to the backlog
(`$SCRATCH/check-backlog-current.md`, produced by `backlog-check.mjs --next-ids`), because a Task's
current criteria may live in an approved spec, not in the Task's block in its Epic file
(`.agents/backlog/E<n>-<slug>.md`). Withdrawn Tasks and withdrawn criteria are history.

**Do not report what `backlog-check.mjs` already checks** (its warnings are passed to you as known
context): ids and their syntax, the DAG (unknown ids, cycles), the `Scope` cell, a CORE Task
depending on later work, sizes ↔ points and Epic sums, AC ids
and their placement, trace existence, mandatory coverage of active `R-n` / `NFR-n` (by a Task or an
outside row), a critical activity with no CORE / MUST Task, outside rows' ids, `Needed by`,
`Starts after` (their ids, a withdrawn Task named there, a wait cycle through outside rows) and
traces, no CORE Task, a CORE Task nothing outside CORE depends on, XH stories with more than 5 AC,
a tech Task without a trace, a leaf without a Task, `Relates` / `Chain` validity, a live Task
without its block or its Summary in its Epic file, a `full` backlog Task without criteria. Quality Tasks (`.claude/skills/backlog/quality-tasks.md`): their markers, type / size / scope, a closing audit not waiting for all product work, the occurrence count, an occurrence without prerequisites, a marker neither planned nor ruled out. Regression (`quality-tasks.md` → Regression): the tag form, a critical flow without a `[reg P0]` criterion, the `[regression:*]` markers planned / ruled out / missing. A tied mockup path the checker rejected (`--mockups` `rejected`). Shared places: the `**Touches:**` syntax and its place ids against the `## Shared places` register, a Task without the line while a register exists, a `per module` place no CORE Task sets up. What `backlog-coverage.mjs` reports (its gaps are passed to you as known context too): a business rule, a PRD non-goal or a feeding screen not carried, a missing criterion cite on the critical flow or a stated exception, an unsupported Task, an invalid exclusion line.

**Modes** (`MODE` in the spawn, from the backlog header's `**Detail:**`). **Structure**
(`structure` — after `/setup:create-backlog`): Tasks carry a one-line `**Summary:**` and criteria
may be missing. The criteria-based rules are deferred — K5 and K12 entirely, and the criteria parts of K1
(testable), K2 (modules named in the AC; an "installed / configured" AC) and K9 (a dependency the AC
imply). A missing criterion is never a finding in this mode. The Summary is graded in their place
for K1: does it name an outcome a user or system can observe (not a method, not a component list)?
Criteria that already exist are still graded by every rule. **Detail** (`full` — after
`/setup:create-backlog` stage 2 details the Epics): every rule, every part. K13 grades the existing current
criteria in both modes; under structure mode a Task without criteria is judged by its Summary and
traces. **Client-owned** (both modes): a Task the current view lists with `criteria: client-owned
(<KEY>)` (source `jira:<KEY>`, `.agents/backlog/adoption.md`) has its criteria in the client's Jira
— the criteria-based rules and parts are not applied to it (never a "no criteria" or K5 finding),
and a description the record marks client-owned is not graded either; its Summary, traces, size,
order and Mockups are graded by every rule.

**Trace contract** (decisions D-A15): a `story` traces an active `R-n` and/or `FL-n.Ak`; a `tech`
Task traces an active `AD-n` and/or `NFR-n` (an `R-n` is allowed too). **Same-story pair**
(`prd-contract.md` §6): a story that delivers an activity of a critical flow traces both that
`FL-n.Ak` and the `R-n` it delivers on the same row — an activity-only story there is a K10 drift
finding. An activity-only story stays valid off the critical flow, and for an activity no active
`R-n` delivers (possible only in a legacy or mixed PRD — never invent an `R-n` for it); a
requirement-only story for a global rule stays valid. A **quality Task** (a marker of `.claude/skills/backlog/quality-tasks.md`) traces nothing by default (it may trace a security or accessibility `NFR-n` — `quality-tasks.md`): that file justifies it, its criteria come from its templates, and K1 (valuable), K6 and K10 do not grade its missing trace.

---

## K — the thirteen rules

| Rule | Checks |
|---|---|
| **K1 INVEST per Task** | independent in substance (not just "no cycle"), negotiable (not an implementation recipe), valuable (its trace **justifies** the work), small for its size, testable (*criteria-based*: its current AC are testable; structure mode: its Summary names an observable outcome) |
| **K2 Size honesty** | an `H` whose current AC name three or more modules / components (*criteria-based*); a `tech` Task whose only AC is "installed / configured" (*criteria-based*); an `XH` whose obvious split pattern (create-backlog Phase 3 order) is unused |
| **K3 CORE sufficiency and minimality** | each CORE Task answers "which sessions are blocked without it"; a Task many others need that is not CORE is a gap (an infrastructure Task other than the local setup is `MUST` by the `create-backlog.md` Phase 3 rule — never a K3 gap); a CORE Task nothing outside CORE needs → candidate to leave CORE |
| **K4 Critical-flow coverage and MUST honesty** | each critical activity covered once by CORE / MUST; extra Tasks on one activity need a reason; a `MUST` whose requirement the PRD marks optional |
| **K5 AC quality** (*criteria-based* — structure mode grades only the criteria that exist) | outcome, not verification method; no bracket labels — a valid leading `[reg P0|P1|P2]` tag is regression metadata, not a bracket label; an id cite at the end of a criterion, e.g. (R-5, BR-4), is a trace, not a bracket label; no vague adjectives; ≥1 unwanted-behaviour criterion per story; **no time estimates** (sizes / points are fine) |
| **K6 Trace substance** | a trace that does not justify the work; trace padding (many `R-n` one Task cannot deliver); an **unprotected** Task (Status `TODO`, empty `Ref`, no key) tracing a superseded id |
| **K7 Epic is an outcome** | `Outcome`, `Key assumption` specific; 3–12 live Tasks is the healthy band — outside it, explain (one deliverable in disguise, or two outcomes) — the `Quality & upkeep` Epic is exempt from the band (its size follows the cadence) |
| **K8 Parallel plausibility** | Tasks that will edit the same file despite different Nodes: a `**Touches:**` line that misses a shared place the Task's Summary or criteria plainly edit, or names one it does not; a `one file` place many Tasks touch that the architecture could make `per module` (a `/architect` proposal); a `Depends on` whose only reason is a shared place (the plan keeps such Tasks apart); without a register, shared config, tokens and routing tables as before |
| **K9 Relation sanity** | a `Depends on` that is really `Relates`; a dependency the AC imply but the DAG lacks (*criteria-based*); a `Chain` that should be one Task |
| **K10 Scope drift** | a Task whose traces do not justify it under the trace contract above; a Task whose `R-n` a later `D-n` touched while the Task did not change |
| **K11 Owner-driven placement** (`create-backlog.md` Phase 3 rule 2) | a Task whose deliverable happens in an account (domain, DNS, hosting or monitoring account, secret values, provisioning) or belongs to another team (test plan / QA run, design) → move it to `Outside the dev backlog` with its owner; a repository-side infrastructure deliverable held as an outside row (container file, local setup, pipeline file, platform config, infrastructure code, health route) → a Task; a placement that contradicts the architecture's `Owner` cell for that item; a `shared` row not cut in two (its `(dev)` part a Task, its `(client-ops)` part an outside row naming that Task); an infrastructure Task other than the local setup in `CORE`; a **mixed** Task — part of its Summary, scope lines or criteria is developer work, part only another team can satisfy → split it: the developer part stays a Task, the rest becomes an outside row naming that Task under `Starts after` or `Needed by`; an outside row a developer must in fact build → a Task; an outside row that plainly waits for developer work (a test run, an audit, a rehearsal) with an empty `Starts after`; an audit the team runs with a workflow command is a quality Task, never an outside row or an external blocker; a `[regression:*]` Task is developer work |
| **K12 Regression tags** (only when `.claude/regression.json` is among the SOURCES; *criteria-based*) | a tag on a criterion with no user-visible (browser-observable) outcome; a browser-observable outcome with no tag; a priority that contradicts quality-tasks.md → Regression (P0 off a critical flow, a critical-flow path not P0) |
| **K13 Mockups against requirements** (only when the spawn carries a non-empty `MOCKUPS`; method: `.claude/skills/backlog/design-review.md`) | the four kinds — requirement with no screen, screen with no requirement, contradiction, missing state — and an untied mockup that matches a Task |

K13 is swept only when the spawn carries a non-empty `MOCKUPS` — a call without it (every K1–K12
call) never grades K13; `/setup:create-backlog`'s final review spawns its K13 call like `/check-backlog` step 3.

Calibration from a previous BA engagement: a healthy Task was one UI component or one runtime
primitive (one service, one integration step); Epics held 3–12 Tasks.

---

## Severity and verdict

| Condition | severity | kind |
|---|---|---|
| K4 gap or K10 drift on the critical flow | `blocker` | `patchable` |
| K1, K2, K3 or K11 broken | `major` | `fundamental` when the Epic cut itself is wrong, else `patchable` |
| K12 broken | `major` | `patchable` |
| K13 requirement with no screen on a critical flow (CORE / MUST Task, critical activity) | `major` | `patchable` |
| K13 contradiction, a screen input or action no Task covers, or a missing state a current criterion names | `major` | `patchable` |
| any other K13 finding (incl. an untied mockup) | `minor` | `patchable` |
| two rules thin on one Task | `major` | `patchable` |
| any other rule thin | `minor` | `patchable` |

Verdict: `ship` = no blocker and no major; `revise` = at least one patchable blocker / major;
`rethink` = any `fundamental` finding — `rethink` wins. A clean backlog gets `ship` with an empty
list; never manufacture findings.
