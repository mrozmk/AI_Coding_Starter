---
description: Build the reviewed .agents/backlog.md in one run — the cut (Epics and Tasks with sizes M/H/XH, dependency DAG, Scope CORE / MUST, team work only — account-side work and other teams' work in an outside-the-dev-backlog section, story map, one Epic file per Epic) with a width check and a cut review, then the criteria (Goal, scope lines, acceptance criteria and the Mockups tie per Task), then the one review engine of /check-backlog, recorded — the delivery map the pipeline and /jira sync consume
argument-hint: "[path-to-prd | optional — defaults to docs/PRD.md]"
allowed-tools: Bash(bash .claude/lib/backlog-source.sh owner)
---

# Create Backlog: Operationalize the PRD into a Delivery Map

## Input: $ARGUMENTS

## What this produces — and why it is NOT the PRD

This command builds the backlog in one run. **Stage 1 — the cut** writes the **structure**: `.agents/backlog.md` (the index — Epic map, Task table, story map, outside rows) and one Epic file per Epic, `.agents/backlog/E<n>-<slug>.md`, with a heading and a one-line `**Summary:**` per Task; a width check and a cut review judge it before any criterion exists. **Stage 2 — the criteria** details every Epic: per Task a Goal, In scope and Out of scope line, acceptance criteria and — when the discovery has a screen map — the `**Mockups:**` tie. **The final review** runs `/check-backlog`'s steps once on the finished backlog and records the review baseline, so the consumers can use it at once. The backlog is the **planning source of truth** for delivery — a pipeline-steering meta-artifact, not another planning document and not a spec.

There are two levels of "what to build" in this template, and the backlog turns the first into the second:

| Level | Artifact | Scope | Read by |
|-------|----------|-------|---------|
| Product intent | `docs/PRD.md` (+ `docs/discovery.md`, `docs/architecture.md`) | *what & why*, ids `R-/BR-/FL-/NFR-/AD-` (a legacy PRD adds `G-`) | human, `/brainstorm` |
| **Delivery map** | **`.agents/backlog.md` + `.agents/backlog/E<n>-<slug>.md` ← this command** | *in what structure to ship it* — Epics, Tasks with sizes, DAG, `Scope` CORE / MUST (CORE first, then parallel sessions), team work only — account-side work and other teams' work in an outside-the-dev-backlog section, a Summary, Goal, scope lines, criteria and design ties per Task | human, `/brainstorm` / `/quick-change` (per Task), `/jira sync` |

The PRD says *what & why*. The backlog **operationalizes** it into Epics and Tasks with dependencies and sizes. It **does not** restate the PRD — it traces to its ids. Jira mirrors the backlog 1:1 via `/jira sync` (create-only) and, for synced Tasks, owns workflow status (umbrella D7: a Task with a `Jira` key takes its `Status` from Jira; without one the local cell is authoritative).

> **The backlog is the input to `/brainstorm`, not the output.** `/brainstorm` designs ONE Task (or an explicitly listed few); the backlog decides *which* Tasks exist, how big they are, what must be built first (`CORE`) before several sessions can work at once, and what is committed (`MUST`). Who builds what in which order is `/setup:delivery-plan`'s job.

<HARD-GATE>
This command produces a backlog — never code, never a spec, never a plan. Do NOT scaffold files, write implementation, or call `/brainstorm`, `/plan-feature`, `/quick-change` or `/jira`. It writes `.agents/backlog.md` and the Epic files (through its agents; the main session only when an agent cannot be spawned or its checker errors persist), the `**Detail:**` header value, the `backlog-check.mjs --write` regions, the `**Last check:**` line and the review baseline `.agents/backlog/review-baseline.json` (through `--record-review`), and — in the final review — the `/update-backlog` apply of the structure findings the user accepted. The backlog is **opt-in**: a project that never runs this command has an untouched pipeline.
</HARD-GATE>

---

## Where it sits in the pipeline

```
/discover → /architect → /maintain:refresh-brief → /prime → [/setup:create-backlog] → (/setup:delivery-plan) → (/jira sync | /github-sync) → per Task: /start-team (teams) | /brainstorm → /plan-feature → /execute (H/XH) | /quick-change (M — ends there)
```

- **Greenfield:** run after `/discover` and `/architect`. The backlog traces every Task to the ids they produced; where architecture is still open it records the assumption and keeps going.
- **Brownfield (existing codebase):** run `/setup:map-codebase` **first** (it reconstructs `architecture.md` + a PRD). A DAG over an un-mapped codebase would be guesswork.
- **Later changes** go through `/update-backlog`, then `/check-backlog`; this command builds the backlog once (or resumes an unfinished build, Phase 0 item 3).

---

## Process

### Phase 0: Locate the inputs and guard the output

**Plan owner** — `bash .claude/lib/backlog-source.sh owner` (rules: `.agents/reference/plan-owner.md`), first, before step 1 (a resume included), and again before each write phase (Phase 6, the Phase 7 gate, S2.2 and S2.5) and before each `@backlog-author`, `@backlog-epic-author`, fixer or repair spawn (R6): `tracker` → stop: "plan owner is tracker — the tracker owns the plan; take requirement work to /brainstorm-ba"; `none` → stop: "plan owner is none — this project keeps no plan; record a local owner with /setup:start --rerun first"; `invalid` → stop with the `repair=` line; `local` and `legacy` → the run below. A refusal mid-run writes nothing more and names what was already written. Phase 8's next steps follow the same owner.

> **Loader Convention.** This command assumes `/prime` already loaded `CLAUDE.md`, `index.md`, `project-brief.md`, `architecture.md`. Do **not** re-read those "for context". The PRD, `docs/discovery.md`, `docs/architecture.md` and `docs/map/system.yaml` are this command's **sources of truth for transformation** — read them directly, in full, when present (like `/maintain:refresh-brief` does). If context isn't primed, ask the user to run `/prime` first.

1. **Resolve the PRD path once for the run:** `$ARGUMENTS` if it points to an existing `.md`, else an existing backlog header's `**Source PRD:**`, else `docs/PRD.md`. The resolved path is written into the backlog header (`**Source PRD:**`) — `backlog-check.mjs` and `/update-backlog` read it from there — and it goes to every author, critic, Codex prompt and nested /update-backlog apply of this run in place of `docs/PRD.md`. A resolved path whose real path is under `.agents/sources/` → STOP before reading it: "the backlog stage never reads the sources — run `/discover`, which turns them into `docs/PRD.md`". On an existing backlog, an argument naming another PRD than its header → STOP before any write: "the backlog's **Source PRD:** is `<header path>` — rerun without an argument, or rebuild from scratch" (one run never checks one register and details from another).
2. **PRD missing** → STOP, do not write anything:
   > "PRD not found at `<path>`. Run `/discover` first (greenfield), or `/setup:map-codebase` (existing codebase — it reconstructs a PRD), then rerun `/setup:create-backlog`."
3. **Backlog already exists** (`.agents/backlog.md` present and non-empty) → decided by its header and `node .claude/lib/backlog-check.mjs`; never a silent overwrite:
   - `**Detail:** structure` → **resume at Stage 2 after Phase 7a's resume width step**, in this one order: the Phase 7 gate, then Phase 7.1 (its `MODE: repair` repair), then Phase 7a's resume width step on the repaired cut, then S2.1 (stage 1 is not rerun; the final review grades the cut; a run whose Stage 2 never started also runs Phase 7b after the width step — Phase 7.1 → Resume).
   - `**Detail:** full` with a **detail gap** — the checker warning `<n> Task(s) without Goal / In scope / Out of scope (…)`, or `.claude/regression.json` exists and the checker holds a `regression tag:` error or the warning `… no criterion carries a [reg P0|P1|P2] tag …` → one `AskUserQuestion`: **complete the detail** (Recommended — Stage 2 for the Tasks with a gap, then the final review) / rebuild from scratch / cancel.
   - `**Detail:** full`, no gap → ask before a rebuild:
     > "`.agents/backlog.md` already exists. It is a living artifact with Status/Ref/Jira filled in by the pipeline, and its Epic files in `.agents/backlog/` carry acceptance criteria — regenerating wholesale would discard that progress. To change the structure (new Epic, re-shaped DAG), run `/update-backlog`. Re-run me only to rebuild from scratch: that replaces `.agents/backlog.md` and every `.agents/backlog/E*.md` (never `.agents/backlog/delivery-plan.md`) — confirm you want that."
     Only regenerate if the user explicitly confirms.

   Before the first write on an existing backlog (resume, complete the detail, or a confirmed rebuild — it would replace the files the manifest tracks): `.agents/.pending-update/` present → STOP, "an interrupted `/update-backlog` write — rerun `/update-backlog`, its Phase 0 recovers it"; on resume or complete the detail, the PRD's `**Current:**` differs from the backlog's `**Scope rev:**` → STOP, "run `/update-backlog` first" (the `/check-backlog` step 0 rule). Nothing is written on either stop. Items 2, 4 and 5 apply on every path.
4. Read `docs/discovery.md`, `docs/architecture.md` and `docs/map/system.yaml` when they exist. Missing ones are not an error: note each gap in "Open questions" (a missing discovery means no story map; a missing architecture means no `AD-n` traces and no `Node` cells).
5. **Architecture still a draft** (`docs/architecture.md` header carries `**Status:** draft` — `/architect`'s publication gate has not released it) → STOP, do not import its `AD-n` or nodes:
   > "`docs/architecture.md` is a draft — finish `/architect` first (or proceed without architecture by explicit user choice)."
   Only on that explicit choice continue as if the architecture were missing (no `AD-n` traces, no `Node` cells, the gap noted in "Open questions"). `backlog-check.mjs` enforces the same rule: it loads no `AD-n` from a draft and warns `docs/architecture.md is draft — AD ids not loaded`.

`$SCRATCH` = the session scratchpad, never `/tmp`, never the repo.

### Stage 1 — the cut

Phases 1–7, then the width check (7a) and the cut review (7b). At creation the author is the structure writer: nothing is protected and no `D-n` is due (a resumed run's Phase 7b repair computes `PROTECTED` — Phase 7b step 5); `/update-backlog` takes over only in the final review.

### Phase 1: Extract the raw material

From the PRD: `R-n` requirements (EARS) with their `Traces:` to flows, activities and rules, MVP scope (In / Out) with its capabilities and the flows they serve, and the Release intent (the seed for Epics — `prd-template.md` → `## Release intent`); implementation phases only when an older or imported PRD supplies them; a legacy PRD also its `G-n` goals and §6 `NFR-n` rows, still read as written. From `docs/discovery.md`: the flows `FL-n` with their backbone activities `FL-n.Ak` — the flow marked `**Critical:** yes` is the story-map backbone — and the `BR-n` rules. From `docs/architecture.md` + `system.yaml`: the qualities `NFR-n` under `## Qualities`, the active `AD-n` decisions and the node ids (`trunk`/`branch`/`twig`/`leaf`/`root`) that Tasks will target. Only `active` ids are raw material — a register id (`G` `R` `NFR`) is history when the text right after its `**ID** — ` prefix is `(withdrawn…)` or `(superseded by …)`, when its table row's `Status` cell is `withdrawn…` / `superseded by …`, or — legacy forms — when a list line carries a bare `(withdrawn)` outside its quoted `Quote:` text, or a row of a table without a `Status` column carries `(withdrawn)` outside a quoted `Source` cell; the same words inside `Quote:` or a quoted `Source` cell are content, not state; an `AD-n` row with `Status` `withdrawn` or `superseded by AD-m` is likewise out. History gets no new Task (an existing Task may keep tracing a superseded requirement; the checker warns).

Also load, on demand (per `index.md` → When to Read), only the domain memory the backlog will reference — not the whole memory layer.

### Phase 2: Decide the structure yourself; ask only about an optional requirement

**Default to deciding, not asking** (same contract as `/brainstorm`). Derive Epics, Tasks, sizes, the DAG and each Task's `Scope` from the sources and state your assumptions. Where CORE ends (which Tasks must exist before several sessions can build at once) and how the Epics split are decided here and stated as assumptions — in the author's `ANSWERS` and, verbatim, in the cut critic's `PRIOR` (Phase 7b); the cut reaches the user only through 7b.

One question stays, because the sources cannot settle it and no critic can judge it:
- **A requirement the PRD leaves optional** — in → a `MUST` Task; out → not in the backlog, and the PRD should list it as a non-goal (`/discover` or `/update-backlog`).

Ask it only when the answer is not discoverable from PRD/discovery/architecture/memory. Everything else (Task granularity, sizes, naming, the `Scope` of Tasks the sources settle) — decide and write the assumption into the backlog. One question per message, multiple choice via `AskUserQuestion`, lead with your pick. Zero questions is the right count for a PRD with no optional requirement.

### Phase 2.5: Hand the writing to `@backlog-author`

After the questions, the main session spawns `@backlog-author` once (pinned model; it writes, it does not ask). The spawn prompt carries:

| Input | Value |
|---|---|
| `SOURCES` | the resolved PRD path, `docs/discovery.md`, `docs/architecture.md`, `docs/map/system.yaml` — the ones that exist, plus the gaps Phase 0 noted |
| `ANSWERS` | the operator's answers from Phase 2 and the assumptions you stated (the CORE boundary and the Epic split among them), verbatim |
| `METHOD` | `.claude/commands/setup/create-backlog.md` — Phases 3–6 |
| `OUTPUT` | `.agents/backlog.md` and `.agents/backlog/E<n>-<slug>.md`, one per Epic |
| `REGRESSION` | `adopted` (.claude/regression.json exists) · `web — not adopted` (app_surface web, no regression.json) · `off` — computed by the main session: `test -f .claude/regression.json`, `jq -r '.app_surface // "unknown"' .claude/project-profile.json` |

The agent follows Phases 3–6 below and returns the list of files written and its open questions. The main session then runs the Phase 7 gate. Errors — and the quality warnings of Phase 4.5 and the `… without a **Touches:** line …` warning — go back to the same agent (`SendMessage`) with the checker output verbatim, at most twice; still red after that → the main session fixes the files itself. Agent unavailable (not installed, rate or usage limit, pinned model unavailable) → the main session writes Phases 3–6 itself, and the report says `**Author:** main session — @backlog-author unavailable`.

The Stage 1 writer — this spawn, no `MODE` — runs only on a new build or a confirmed rebuild; a resumed run never spawns it. Keep the id of every `@backlog-author` spawn: a `SendMessage` goes only to the id of the spawn that owns the current step, never to an author this run did not spawn. When this spawn failed and the main session wrote Phases 3–6, the main session owns every later Stage 1 fix of the run (Phase 7, 7.1, 7b) and sends no `SendMessage`. An author that answers `not spawned: no MODE and no Phase 2.5 inputs` counts as unavailable: its step's fallback applies the pending items under the same `LIMIT` and `PROTECTED`, and the report says so. An author that deferred every item (`needs /update-backlog:`) is not that answer.

### Phase 3: What a Task is

The hierarchy is **Epic → Task**, nothing in between. A Task is one of two things:

| Type | What it is | Must carry |
|------|-----------|------------|
| `story` | one **user story** — "As a <role> I want <capability> so that <outcome>", traced to what it delivers: the `R-n`, plus the `FL-n.Ak` when it delivers an activity of a critical flow (the same-story pair, `prd-contract.md` §6); the activity alone when no active `R-n` delivers it (a legacy or mixed PRD — never invent an `R-n`); a requirement-only story for a global rule stays valid (an `R-n` tracing a `BR-n` only — e.g. a product-wide VAT rule), and so does an activity-only story off the critical flow; a legacy PRD's `G-n` may be traced too. Never invent an activity for a requirement that traces none | a `**Summary:**` line naming the outcome a user can observe |
| `tech` | one **technical task** — scaffold, schema, contract, refactor, spike — traced to the `AD-n` / `NFR-n` that demands it | a `**Summary:**` line naming the observable result; a spike's Summary names the decision it produces |

**Three relations, one order.** `Depends on` is the hard order (Jira `Blocks`). `Relates` is shared context without order (Jira `Relates`) — one relation per pair: a pair is either a dependency or a relation, never both. `Chain` is an advisory name for "one developer, these Tasks, in this order": its members are already one line in `Depends on`, share the Epic and the `Node`, and the order is the `Depends on` path, never the table order. A chain of small Tasks on one file set is usually one Task.

**Size every Task** `M` (4 pts) · `H` (8 pts) · `XH` (16 pts) — a currency for planning, not hours. Anything bigger than `XH` is **split**, in this order of preference (Humanizing Work's patterns): **workflow steps** (one step of the flow each) → **CRUD operations** → **business-rule variations** → **data variations** → **data-entry methods** → **major effort first, the rest later** → **simple core now, complex cases later** → **defer performance** (make it work, then make it fast as its own Task) → **spike** (last resort — a timeboxed `tech` Task whose output is a decision). Epic points are the sum of their Tasks' points; the checker enforces it.

**Every Task gets a one-line `**Summary:**`** in its Epic file — what the Task delivers, in the PRD's words, as an outcome a user or system can observe; no technical approach. **Stage 1 writes no acceptance criteria.** Stage 2 details each Epic: Goal, In scope, Out of scope and criteria with ids `E<n>-<m>.AC<k>` (Gherkin or EARS), stable from then on — `/brainstorm` copies them into the spec, `/plan-feature` into the plan, `/qa-verify` keys its verdicts by them.

**Team work only.** Tasks are what the team builds and commits: application code, including auth, sessions and RBAC (security *is* a feature here; it goes through `/brainstorm` like any other Task), logging and metrics calls, caching code, queue consumers, performance work with a concrete deliverable in the code, and repository-side infrastructure (rule 2).

1. **Work another team delivers goes to `## Outside the dev backlog`, never to a Task** — test plans and QA execution by a QA team, designs, and the account-side infrastructure work of rule 2. Each is an `X-n` row: `Owner` (the team or party — `client-ops`, QA, Design, …), `Item`, `Needed by` (the Task ids that need it, or `—`), `Starts after` (the Task ids the item itself waits for — developer work that must be done before the other team can begin, e.g. the flow an end-to-end run exercises — or `—`), `Traces` (the `R-` / `NFR-` / `AD-` ids it delivers, or `—`), `Notes`. An outside row carries no points and no status and is never scheduled; the delivery plan prints the day its `Needed by` Tasks first start and the day its `Starts after` Tasks end. A requirement it traces counts as covered.
2. **Infrastructure follows the architecture's owner: repository-side infrastructure is a Task; account-side work is an outside row with its owner** (Operator decision 2026-12-06). Read `docs/architecture.md` → `## Infrastructure and delivery`, one row per item:

   | `## Infrastructure and delivery` row | Backlog |
   |---|---|
   | `Owner` `dev`, `Decided by` an `AD-n` | a `tech` Task traced to that `AD-n`, `Node` = the matching `system.yaml` root (or `—`) |
   | `Owner` `client-ops` | an `X-n` outside row: `Owner` `client-ops`, `Item` the account action, `Traces` the `AD-n`, `Needed by` the Tasks that use it, `Notes` the party the ownership `AD-n` names |
   | `Owner` `shared` | cut by the `Note`'s parentheses: the `(dev)` part is a Task, the `(client-ops)` part an outside row naming that Task under `Needed by` or `Starts after`; a `Note` without parentheses → one Task plus an `## Open questions` line asking who does the account part |
   | `N/A — …` | nothing — the state wins over the owner (also the `delivery pipeline` row of the no-deployment checklist, whose `Note` only records that CI runs the gates) |
   | `deferred — until <trigger>` | one line under `## Consciously out of scope` with the trigger |
   | `existing — see …` | nothing — it works today; only a change `AD-n` produces work |
   | `unknown — …`, or `Owner` `unknown` | one line under `## Open questions` naming the item and its resolver; no Task, no row |

   No such section (an architecture written before the checklist) → the same split judged from the deliverable: what the team commits to the repository (container file, local setup, pipeline file, platform config, infrastructure code, health route) is a Task; what happens in an account (domain, DNS, hosting or monitoring account, secret values, provisioning) is an outside row; a missing owner is an `## Open questions` line.

   **Placement and order:**
   - repository-side infrastructure Tasks belong to `E0 Foundation` — the pipeline, the staging deploy, operations, backup, the production deploy; when each may start is set by the bullets below.
   - CORE holds only the local setup — inside `E0-1`, or an `E0-2` that depends only on `E0-1`.
   - the pipeline Task sits in `E0`, is `MUST` and depends on `E0-1` (its gates are the Validation block). A mapped brownfield backlog that omits `E0-1` (rule 3) → it depends on its actual prerequisites (`—` when none), never on an invented scaffold.
   - the staging deploy and the build-revision / health route (when the architecture has a test target) are `MUST`; the `[regression:foundation]` Task depends on the staging deploy Task (`quality-tasks.md` → Regression).
   - operations (logs, uptime, error tracking, alerts), backup with its restore test, the production deploy and its rollback are `MUST`, and the release outside row lists them under `Starts after`.
   - the account work they need (the hosting account, DNS, secret values, a DNS move) is an outside row whose `Needed by` names the Task that needs it.
   - nothing deployed (`local only — nothing is deployed`, `.claude/skills/architect/infrastructure.md` §6) → the local setup and its `config and secrets` work are Tasks traced to their `AD-n`; the `delivery pipeline` row is `N/A`, so no pipeline Task comes from it — a gates-only CI Task is written only when an active `AD-n` or `NFR-n` traces it, else the gap is one `## Open questions` line; no outside rows.
3. **`E0 Foundation` stays the first Epic, and its scaffold Task (`E0-1`) MUST be the first Task with no dependencies** — on greenfield it is the literal entry point that creates the project skeleton everything else stands on. The HARD-GATE still holds: the backlog *describes* `E0-1`, it does not scaffold files — `E0-1` produces the skeleton later, when it runs through the pipeline like any other Task. (Brownfield exception: a mapped codebase already has a skeleton, so `E0-1` is "adopt/normalize existing scaffold" or omitted — record which.)
4. **Conditions one waits for stay OUTSIDE the DAG in `External blockers`**, not work you implement: a dependency security audit → *blocks release*; a pen-test → *blocks prod*; a legal/product decision → *blocks an Epic*. Record what each one gates ("Security audit → blocks E5+"). You don't "design and implement" an audit — you commission it and wait. An audit the team runs itself with a workflow command (`/audit-security`, `/seo-geo-audit`, `/wcag-audit`) is not such a condition: it is a quality Task (Phase 4.5); only an audit commissioned from outside stays a blocker.

> If the PRD has a "Security & Configuration" or "Deployment" section, mine it here: application work becomes Tasks; infrastructure follows the split above; work another team delivers becomes outside rows; sign-off-style items become external blockers.

### Phase 4: CORE first — the owner's rule, absolutely key

`CORE` is the project-specific pool of Tasks that must exist before many sessions can work at once: the `E0-1` scaffold, the shared data shapes and contracts other Tasks code against (a schema, an interface, an event schema, an API shape), and the one or two key capabilities everything hangs on.

1. **A CORE Task depends only on CORE Tasks** (checker error otherwise).
2. **Keep CORE sufficient** — after it, enough independent Tasks are ready for every session; the width check (Phase 7a) and `/setup:delivery-plan` measure it. **Keep CORE small** — every CORE Task delays the moment the team scales. A CORE Task nothing outside CORE depends on is not CORE (the checker warns).
3. **After CORE, cut for parallel work.** One Task per `Node` (bounded context / leaf of `system.yaml`) where possible, so two developers never edit the same module at the same time. **Contracts first:** when a producer and a consumer must both change, make the contract its own `tech` Task; it unblocks both sides to run in parallel. Prefer two `M` Tasks on different nodes over one `H` Task spanning both.
   **Shared places.** When `docs/architecture.md` has `## Shared places`, a `per module` place's `AD-n` is traced by a CORE Task (usually `E0-1`) whose Summary names the per-module registration — until then the plan reads the place as `one file`. Never add a `Depends on` only to separate two Tasks that touch one shared place: the plan keeps them apart, a dependency would serialise them for good.
4. **`MUST` = committed scope; there is no optional scope — what is not committed is out of the backlog.** Scope `CORE|MUST` is not an order inside a phase: Tasks with no mutual dependency run in parallel; encode every ordering need in `Depends on`.
5. **Each Epic carries its *why*** — **Outcome** (the product effect, traced to the flow or PRD section it serves — a legacy PRD's `G-n`) and **Key assumption** (the most load-bearing thing you're *not yet sure of*). One sentence each.
6. **The DAG is the only order.** `Chain` names a sequence for a human; nothing schedules by it. Encode a real ordering need in `Depends on`.

### Phase 4.5: Quality & upkeep — on every backlog

Every backlog plans the project's closing audits and its recurring upkeep as Tasks of one fixed
last Epic, `Quality & upkeep`, so they are sized, ordered and never forgotten. The markers,
sizes, applicability tests, cadence, placement, Summary lines and detail templates live in
[`.claude/skills/backlog/quality-tasks.md`](../../skills/backlog/quality-tasks.md) — read it and
apply it; do not restate it here. In short:

1. `[audit:security]` (`H`) and numbered occurrences of `[upkeep:architecture-review]` and
   `[upkeep:cleanup-workflow]` (`M`) are always planned; `[audit:seo-geo]` and `[audit:wcag]`
   (`H`) when the sources describe a public website / a user interface — otherwise one line each
   under `## Consciously out of scope` with the reason.
2. Every quality Task is `tech` · `MUST` · `Node` `—` · `Traces` `—` by default (an `NFR-n` stated for security or accessibility may be traced — `.claude/skills/backlog/quality-tasks.md`) — the one Task a backlog
   writes without a source id: the reference is its source.
3. Order is `Depends on` only: a closing audit waits for every live `CORE`/`MUST` product Task;
   occurrence `k` of `n = max(2, ceil(P / 160))` waits for its share of the product points.
   A release outside row waits for the closing audits.
4. `backlog-check.mjs` checks the markers, sizes, audit waits and the occurrence count, and warns
   on the regression markers (planned, ruled out, missing); on a
   fresh backlog its quality warnings are fixed like errors (Phase 2.5, Phase 7). Placement it
   does not check: after it passes, recompute `P`, `n`, the prefixes and their sinks yourself
   and send any occurrence whose `Depends on` differs back to the author with the errors.
5. **Regression** — `REGRESSION: adopted` → `[regression:foundation]` and 1–3
   `[regression:baseline]` (optional `[regression:smoke]`) by quality-tasks.md → Regression;
   `web — not adopted` → its rule-out line; `off` → nothing. The release row never waits for them.

### Phase 5: Story map

- **Backbone** = the `FL-n.Ak` activities of the critical flow(s), left to right. Every `story` Task that realises an activity traces it (`Traces: FL-1.A2`).
- **Every backbone activity of a critical flow is traced by a `CORE` or `MUST` Task.** A critical activity covered by none is a checker error.
- The story map's rows are the `Scope` values (`CORE`, `MUST`); the checker generates it.

### Phase 6: Write `.agents/backlog.md` and the Epic files

Create `.agents/` and `.agents/backlog/` if needed. Write `.agents/backlog.md` **exactly** in this structure — tables over prose, references over restatement. The header's `**Source PRD:**` is the path resolved in Phase 0; the marker-comment pair is mandatory and its body is generated in Phase 7 — never hand-write it. Sections not applicable to the project stay as a one-line "none" rather than disappearing, so readers and tooling find the same headings everywhere.

```markdown
# <Project> — Backlog (Epics + Tasks)
**Date:** YYYY-MM-DD · **Detail:** structure · **Source PRD:** `<resolved PRD path, default docs/PRD.md>` · **Scope rev:** `<the PRD's **Current:** version — omit this field when the PRD has none>` · **Architecture:** `docs/architecture.md` · **Jira namespace:** `<kebab slug>` · **Sizes:** M=4 · H=8 · XH=16 points (currency, not hours)
**Last check:** — (written by the final review or `/check-backlog`, always on its own line)

## Epic map
| Epic | Title | Outcome | Key assumption | Pts | Depends on | Jira |
|------|-------|---------|----------------|-----|------------|------|
| E0 | Foundation | … | … | 24 | — | — |

## Task table
| ID | Epic | Task | Type | Size | Pts | Depends on | Relates | Chain | Scope | Node | Traces | Status | Jira | Ref |
|----|------|------|------|------|-----|------------|---------|-------|-------|------|--------|--------|------|-----|
| E0-1 | E0 | Project scaffold | tech | H | 8 | — | — | — | CORE | platform-core | AD-1 | TODO | — | — |
| E0-2 | E0 | Delivery pipeline | tech | M | 4 | E0-1 | — | — | MUST | ci-cd | AD-3 | TODO | — | — |
| E9-5 | E9 | [audit:security] Run /audit-security | tech | H | 8 | E3-4, E5-2 | — | — | MUST | — | — | TODO | — | — |

## Story map
<!-- storymap:begin -->
(generated by backlog-check --write)
<!-- storymap:end -->

## Outside the dev backlog
| ID | Owner | Item | Needed by | Starts after | Traces | Notes |
|----|-------|------|-----------|--------------|--------|-------|
| X-1 | client-ops | DNS move to the edge provider | E0-3 | — | AD-5 | the client's consent |

## External blockers · ## Open questions · ## Consciously out of scope
(`## Consciously out of scope` also holds the rule-out line of a conditional audit, e.g. `- [audit:seo-geo] — no public website (PRD §2)`, and the regression rule-out, e.g. `- [regression:foundation] — regression not adopted (no .claude/regression.json); run /setup:regression, then /setup:create-backlog tags the criteria and /update-backlog adds the Tasks`)
(`## Consciously out of scope` also carries one `- non-goal (PRD §4: <item>)` line per PRD non-goal, and an excluded business rule as `- BR-n — <reason>` or screen as `- screen: <Screen> — <reason>`: the main session writes the exclusion line from the Operator's answer, never an author)
```

**Cell rules** (the checker enforces them): `Depends on` / `Traces` — comma-separated ids or `—`; `Relates` — Task ids or `—`, not itself, not a pair already in `Depends on` (either direction); `Chain` — a kebab token or `—`, members one linear `Depends on` path within one Epic and one `Node` (the two columns are optional for older backlogs — absent reads as `—`); `Type` `story|tech`; `Size` `M|H|XH`; `Pts` = size points; `Scope` `CORE|MUST`; `Node` a `system.yaml` node id or `—`; `Traces` — `R-/NFR-/BR-/FL-n.Ak/AD-` ids from the sources, and `G-` from a legacy PRD (every active `R-`/`NFR-` must be traced by some Task or outside row); `Status` `TODO|WIP|DONE|BLOCKED`; `Jira` key or `—`; `Ref` spec/plan paths or `—`. Ids are case-sensitive and never renumbered. Outside rows: `ID` `X-n`; `Needed by` — Task ids or `—`; `Starts after` — Task ids or `—`, never closing a wait cycle: a Task waits for its `Depends on` Tasks and for the items that list it under `Needed by`, an item for its `Starts after` Tasks (so not a Task named in the row's own `Needed by`, nor one that depends on such a Task); `Traces` — active `R-`/`NFR-`/`AD-` ids or `—` (an active `R-`/`NFR-` traced only here counts as covered). The section is optional for the checker, but write it — with an empty table when nothing falls outside. The last three headings are separate `##` sections in the real file (one line each when empty). `**Detail:** structure` says the Epic files carry Summary lines only; Stage 2 sets it to `full` once every live Task is detailed.

Then write **one Epic file per Epic**, `.agents/backlog/E<n>-<slug>.md` — the slug is the Epic title in lowercase kebab-case ASCII (diacritics dropped, at most 40 characters, cut at a `-`), written once and never renamed; the file's identity is its `E<n>` prefix. Per Task: its heading, a one-line `**Summary:**` and — when the architecture has `## Shared places` — a `**Touches:**` line, in Task-table order, nothing else:

```markdown
# E0 — Foundation

## E0-1 — Project scaffold
**Summary:** <one line — what the Task delivers, in the PRD's words>
**Touches:** <the shared place ids from docs/architecture.md ## Shared places this Task edits, comma-separated, or none>
```

No `**Goal:**`, `**In scope:**`, `**Out of scope:**` or `**Mockups:**` lines and no acceptance-criteria subsection here — Stage 2 writes them. No `>` meta line either — `backlog-check.mjs --write` generates it under each Task heading from the table. A withdrawn Task keeps its block.

### Phase 7: Gate — `backlog-check.mjs --write`

```bash
node .claude/lib/backlog-check.mjs --write
```

Run from the project root. It reads the PRD path from the header written in Phase 6, the Epic files in `.agents/backlog/`, and `docs/discovery.md`, `docs/architecture.md`, `docs/map/system.yaml` when present; validates ids, the DAG, sizes, trace coverage, `Node` cells, the system tree and the Epic files (every live Task has its block in its Epic's file with a `**Summary:**` — under `**Detail:** structure` criteria may be missing, and any that exist are validated); then — only when there are **no errors** — fills the `storymap` marker region and the `>` meta line under each Task heading in the Epic files (ordering and parallel work are `/setup:delivery-plan`'s job). **Fix every error and rerun until it exits 0** — through `@backlog-author` first, as Phase 2.5 says. Quote every warning verbatim in the report — except the quality warnings (Phase 4.5) and the `… without a **Touches:** line …` warning: they go back to `@backlog-author` with the errors first, and only one still there after that is quoted — a warning is a judgment call for the human, not something to silence by editing the checker's input into shape. Never hand-edit the marker region or a `>` meta line; `--write` owns them. If the script is missing (a workflow older than this command) record `backlog: not validated — backlog-check.mjs missing` in the report and stop before Stage 2; that line is never dropped.

**Resumed run, before any repair spawn of the run.** No author is running, so nothing goes to one. A checker error stops the run before any write — the report quotes it and names its recovery (`/update-backlog`, or a hand edit and then `node .claude/lib/backlog-check.mjs --write`), and the last line is `Next step: /setup:create-backlog`. A `regression tag:` error the resumed backlog already carried stays no stop (Phase 7.1 → Resume).

**Resumed run, every gate run.** The Phase 4.5 quality warnings are quoted in the report and passed to the cut critic's `PRIOR`, never sent to an author; the `… without a **Touches:** line …` warning waits for Phase 7a's resume width step. After a repair (Phase 7.1 or 7b), only the gate's errors go to that repair's owner — the id of its spawn, or the main session when the spawn failed — with its two-tries-then-main-session rule; a main-session takeover keeps the repair's `LIMIT` and `PROTECTED`. A `regression tag:` error the backlog already carried before any repair is never a repair error: note those diagnostics at the first gate run, keep them out of every repair message and retry count, and leave them to S2.1–S2.3. Phase 4.5's placement check (the occurrence `Depends on` the main session computes after a green gate) follows the same line: a placement edit an accepted fix requires is part of that item and its `PROTECTED` check; pre-existing placement drift is reported, never sent to an author.

### Phase 7.1: Discovery coverage gate

```bash
node .claude/lib/backlog-coverage.mjs --cut --json
```

Carriers only, whatever the header says: every active `BR-n`, every PRD non-goal and every feeding screen carried, the critical flow and every flow's stated exceptions on a CORE/MUST Task, no unsupported Task (cites wait for Stage 2). It reads the PRD, discovery, architecture and the backlog only — never `.agents/sources/`.

**Exit codes at every creation call** (this one, the criterion gate in S2.4, the check before step 10 of the final review): advance only on exit 0 with parseable JSON. Exit 1 → the repair path of that call. Exit 2 or output that is not JSON → stop with the script's first stderr line, reported as `Discovery coverage: not checked — <line>`; at the check before step 10 that also means no record.

**Order with the width check:** Phase 7a always measures the cut after Phase 7.1's last repair. On 7b's rerun the order is Phase 7, then Phase 7.1, then 7a again. On a resumed `**Detail:** structure` run the order is the Phase 7 gate, then Phase 7.1, then Phase 7a's resume width step, then S2.1.

1. **Repair** — the gaps go to `@backlog-author` (`SendMessage`, verbatim), at most twice: add the trace, the Task, the outside row or the non-goal line; give an obligation only an outside row carries a CORE/MUST Task for its developer part; trace or remove an unsupported Task. After each repair the Phase 7 gate, then the script again.
2. **Ask** — what is still open becomes grouped `AskUserQuestion`s, at most 8: a rule or screen — carry it (a Task or trace) / exclude it (`- BR-n — <reason>`, `- screen: <Screen> — <reason>`); an unsupported Task — trace it to `<id>` / drop it; an obligation only an outside row carries — a Task for the developer part / exclude the rule. The main session writes an exclusion line from the answer; a carry answer goes to `@backlog-author`, then the Phase 7 gate and the script again.
3. **Stop** — Any gap still open stops the run before Phase 7a: the header stays `structure`, the report lists the gaps on its `**Discovery coverage:**` line, and the last line is `Next step: /setup:create-backlog`. An `exception` gap names `/discover` — the discovery gives the stated exception its `BR-n` or `R-n`; the backlog cannot carry it.

**Resume.** A resumed run runs Phase 7.1 before S2.1 — also "complete the detail" on a `full` backlog. On a resumed `**Detail:** structure` run it runs after the Phase 7 gate and before Phase 7a's resume width step, which measures the repaired cut; then S2.1. It is still `--cut`, so missing cites wait for S2.1. It spawns a fresh `@backlog-author` with `MODE: repair` and `LIMIT: non-structural`: change only the rows and lines the gaps name — `REPAIR` the gaps verbatim, except an `exception` gap, which stays the caller's `/discover` stop (step 3), `PROTECTED` every Task the **Protection** rule below marks and every Task whose Epic block already holds Stage 2 detail (a `**Goal:**`, `**In scope:**`, `**Out of scope:**` or `**Mockups:**` line, or any criterion, withdrawn included), `SOURCES`, `METHOD` and `OUTPUT` as in Phase 2.5 (the Phase 2.5 fallback when the agent is unavailable). Its later tries (step 1) and carry answers (step 2) go to the repair's owner — the id of its spawn (`SendMessage`), or the main session when the spawn failed. On a resumed run the author repairs only non-structural cells and lines: a `Traces` cell or a non-goal line; an exclusion line is the main session's, written from the Operator's answer.

- A gap that needs a structural change — a new Task, a split, a new dependency, a points change — is never written here: on a resumed run a structural repair goes to /update-backlog. The gap is listed with that way and the run stops before S2.1; `/update-backlog` owns the table after creation (impact, protected audits, candidate validation), and the next `/setup:create-backlog` reruns the gate.
- When the Phase 7 gate runs or reruns on a resumed run, a `regression tag:` error the resumed backlog already carried before any repair is no stop — S2.1–S2.3 own it. Any new error still blocks.
- No live Task has a criterion yet (every `--next-ids` `missing` list holds `criteria`, counting only Tasks not adopted with criteria `client` — an adopted Task's criteria are client-owned and never in `missing` — and at least one such Task exists; when every live Task's criteria are client-owned, Stage 2 has no criteria to write and this rule does not apply) → Stage 2 never started: the previous run stopped at Phase 7.1 or earlier, so a resumed run whose Stage 2 never started runs Phase 7a and 7b after Phase 7.1 (green), then S2.1 — its 7a is the resume width step, and 7b's step 5 keeps its order.
- It repairs no `PROTECTED` Task (the set above: the **Protection** rule of `.claude/commands/update-backlog.md` Phase 3, or Stage 2 detail). A gap only a protected Task could carry — an item the author defers as `needs /update-backlog:` — is listed with its way, `/update-backlog`, and the run stops before S2.1; it is never resent (step 1) or asked (step 2).

Script missing (a workflow older than this command) → the report line `Discovery coverage: not checked — backlog-coverage.mjs missing`, and the run stops before Stage 2.

### Phase 7a: Width check

```bash
node .claude/lib/delivery-plan.mjs --json
```

Read-only — the profile's `delivery` block or the script's defaults; it writes nothing. Its `warnings` array is the width check: quote each entry in the report and pass the whole list to the cut critic (7b) as known context. No phrase of a warning is matched — the whole list travels. The JSON's `width` object (ready, collision-free and slot counts, the colliding pairs, `coverage`) goes to the cut critic with the warnings. Exit ≠ 0 → the report line `Width: not checked — <first line of the output>`, and the run goes on.

When an accepted 7b fix writes, run 7a again after its Phase 7 gate and Phase 7.1. A run resumed at Stage 2 (Phase 0 item 3) runs this **resume width step** after Phase 7.1's last repair and before S2.1: `node .claude/lib/backlog-check.mjs`, then 7a. If the checker warns `… without a **Touches:** line …` (it lists every id), spawn a fresh `@backlog-author` for this job alone — a separate spawn from Phase 7.1's `MODE: repair` one — with `MODE: touches`, `SOURCES` as in Phase 2.5, `OUTPUT` the Epic files of the listed Tasks, the full id list and the warning verbatim; then rerun the checker before 7a. Lines still missing after that → the `**Width:**` report line reads `incomplete — <n> Task(s) without **Touches:**` and the warning goes to the final review's `PRIOR`. The last measurement is the one reported.

### Phase 7b: Cut review

1. **Current view** — as `/check-backlog` step 2, the view file only (no snapshot in Stage 1): `$SCRATCH/check-backlog-current.md` from `node .claude/lib/backlog-check.mjs --next-ids`, every live Task with its Summary (`criteria: none yet`).
2. **Critic** — `@start-critic` (read-only) with `/check-backlog` step 3's spawn block and its partition rule (one call up to ~25 live Tasks, else the per-Epic and global calls), the resolved PRD path in `SOURCES`, `MODE: structure`, `SCOPE: all`, `ROUND: 1`, `RULES` as step 3's structural calls, and `PRIOR` = the Phase 7 checker warnings + the 7a width warnings and the JSON's `width` object + the Phase 2 assumptions (CORE boundary, Epic split), verbatim. No design call and no Codex here — the final review runs both.
3. **Judge** — by `/check-backlog` step 4.
4. **Ask** — each kept `blocker` / `major` finding is one `AskUserQuestion`, at most 8 (the rest listed as open), with the Epic map, the CORE Tasks and the width warnings in the message: the critic's `fix` (Recommended) / keep as is — the reason recorded in the report.
5. **Apply** — every kept `minor` finding and every accepted fix, the findings verbatim, each with its `fix`: on a new build or a confirmed rebuild → the Phase 2.5 `@backlog-author` (`SendMessage` to its id; the main session when it wrote the cut); on a resumed run → a fresh `@backlog-author` spawn for this job alone with `MODE: repair` and `LIMIT: cut fixes`, `REPAIR` the findings, `PROTECTED` as in Phase 7.1 → Resume, `SOURCES`, `METHOD` and `OUTPUT` as in Phase 2.5 — never a `SendMessage` to an author this run did not spawn, and never the Phase 2.5 spawn (agent unavailable → the main session applies the same items under the same `LIMIT` and `PROTECTED`). An item the author defers (`needs /update-backlog:`) goes on the report's `**Cut review:**` line with that way. Then the Phase 7 gate again — its errors to whoever applied the fix: on a new build the Phase 2.5 author's id, or the main session when it wrote the cut; on a resumed run the repair's owner (Phase 7) — with its two-tries-then-main-session rule, then Phase 7.1 again, then 7a again. No second cut round: the final review grades the cut again. A K8 finding that corrects a `**Touches:**` line is Epic-file text and goes to `@backlog-author` like any other; one that asks to change a register rule or an `AD-n` is never applied here — it is listed in the report as a `/architect` proposal.

Critic unavailable (not installed, rate or usage limit, pinned model unavailable) → `Cut review: not reviewed — <reason>`; the run goes on to Stage 2.

### Stage 2 — the criteria

The Epic files get, per Task, a `**Goal:**`, `**In scope:**` and `**Out of scope:**` line, acceptance criteria and the `**Mockups:**` tie, written by one `@backlog-epic-author` per Epic. A resumed run (Phase 0 item 3) starts here — resume at Stage 2 after Phase 7a's resume width step, which runs after Phase 7.1's last repair (the Phase 7 gate, then Phase 7.1, then the resume width step, then S2.1).

#### S2.1 What to detail

Run `node .claude/lib/backlog-check.mjs --next-ids` and keep the JSON. Read `**Detail:**` from the
backlog header:

- `.claude/regression.json` exists and the checker output holds a `regression tag:` error or the
  warning `… no criterion carries a [reg P0|P1|P2] tag …` → **tag pass**, no question: every Epic
  with a live, non-spec-owned Task that has Epic-file criteria; those Tasks get `missing: ["tags"]`
  (added to whatever else they miss). Tags, retags and the repair of a bad token follow
  `.claude/skills/backlog/quality-tasks.md` → Regression (only a retag keeps the fingerprint and
  is allowed on a protected or cited criterion; a malformed, misplaced or duplicate token repair is a
  rewrite).
- `structure` → detail every Epic with a live Task whose `missing` list is not empty — a missing
  Goal, In scope or Out of scope line counts exactly like a missing criterion.
- `full` (complete the detail, Phase 0 item 3) → detail the Epics whose Tasks have the gap.

**Adopted Tasks** (`.agents/backlog/adoption.md`, [jira-adoption.md](../../../.agents/reference/jira-adoption.md)): the `--next-ids` JSON carries `adoption.problems` → stop before any author spawn: "adoption.md is invalid — <first problem>; repair it first (.agents/reference/jira-adoption.md)". A Task with `adopted.criteria` `client` gets no `criteria`, `tags` or `cite` gap — its criteria are client-owned and live in Jira — and goes to its author as `client-owned: [criteria]`; `adopted.description` `client` → no `goal` / `inScope` / `outOfScope` gap, `client-owned: [description]` (both → `client-owned: [criteria, description]`). Its Summary, Traces and Mockups stay local. The coverage warnings `… carried by client-owned criteria of <KEY> — not checked locally` are listed in the Stage 2 report, never sent to an author.

With `DESIGNS` (S2.2), a live Task the design postcondition (S2.4) names and that has no
`**Mockups:**` line gets `mockups` in its `missing` list.

Next to `--next-ids`, run `node .claude/lib/backlog-coverage.mjs --criteria --json` and keep its
`cite` map. An editable Task with a `criterion` gap gets `missing: ["cite"]` (added to whatever else
it misses, like `tags` and `mockups`) and its `cite` list — the ids its criteria must cite. A
spec-owned or protected Task's cite gap joins the S2.5 list with its way (`/brainstorm <Task id>`
or `/update-backlog`).

Per Task to detail, note from `--next-ids` its `missing` list, `source` and `nextAc`, and the marks:

- **spec-owned** — its `source` is an approved spec, not its Epic file. The spec owns its
  criteria: it gets the three lines and no criterion.
- **protected** — by the **Protection** rule of `.claude/commands/update-backlog.md` (Phase 3):
  read it there and apply it; do not restate it. Its acceptance contract is frozen: it gets the
  three descriptive lines only. A criterion it seems to lack is a proposal for `/update-backlog`
  (a `delta-linked` Task), never an edit. A protected Task's Epic-file criteria may still be
  tagged, retagged or untagged (the tag is outside the fingerprint) — its mark for the fixer is
  `protected — tags only`.
- **cited** — only when `.claude/regression.json` exists: a criterion a regression scenario cites
  (`node .claude/lib/regression/catalog.mjs --json`, `scenarios[].source`). That call must exit 0 —
  exit 1 returns an empty `scenarios` list, so a non-zero exit stops the run before any author
  spawn, naming the catalog errors. A cited criterion is `cited — tags only` for the author and for
  S2.3's main-session fallback, exactly like a protected criterion: a retag in place; a repair that
  changes its id is never made in place (S2.3).

#### S2.2 Authors

Spawn one `@backlog-epic-author` per Epic to detail, all in one message — at most 8 at a time; more
Epics → batches of 8, the next batch after the previous one returned. Each gets:

```
EPIC:    E<n>
FILE:    .agents/backlog/E<n>-<slug>.md
SOURCES: <the run's PRD path> docs/discovery.md docs/architecture.md docs/map/system.yaml (those that exist)
BACKLOG: .agents/backlog.md
TASKS:   per Task id to detail — missing: [...], source: <path>, nextAc: <id>[, protected: true][, cited: [<ids>]][, cite: [<ids>]][, client-owned: [criteria, description]]
         (missing may hold "tags" — the Task's criteria need their regression tags — "mockups" and "cite" — the ids its criteria must cite)
REGRESSION: on | off   (on when .claude/regression.json exists)
DESIGNS: docs/discovery.md   (only when it has a ## Designs section; else omit the line)
```

Each author writes only its own `FILE`. Keep each agent's id — S2.3 and S2.4 send it more work. Do
not edit a file an author is writing while it runs: wait for the whole batch. An author that cannot be spawned (unknown agent type) →
the main session details that Epic in place by the agent's method and rules, and the report says
which Epics.

#### S2.3 Check

`node .claude/lib/backlog-check.mjs` — errors in an Epic file go back to that Epic's author once
(`SendMessage`, the errors verbatim); still failing → the main session fixes the file.

After a tag pass the checker must exit 0. A `regression tag:` error still there after the author's
second try → the main session fixes it **only when the fix is a retag or the criterion is
unprotected, uncited and backlog-owned** (quality-tasks.md → Regression; a fingerprint-changing repair of an
unprotected criterion is withdraw + new id). A fingerprint-changing repair on a protected, cited or
spec-owned criterion goes to the proposals list (S2.5) as a blocker — stop before the final review and list
every error still open with its way (`/update-backlog`, which re-points a citing scenario, or `/brainstorm <Task id>`).

#### S2.4 Postcondition

Run `--next-ids` again: every live Task has an empty `missing` list. Otherwise the Epic's author
gets the remaining ids once more (protected Tasks that lack only criteria excepted — they wait for
`/update-backlog`); what is still missing after that is listed in the report, and the header stays
`structure`.

**The design postcondition** — only with `DESIGNS`; the main session checks it from the
`## Designs` tables: every live Task that traces an `R-n` / `FL-n.Ak` the screen map serves, maps
in `### Screen actions` or lists under `### Requirements with UI and no screen` has a
`**Mockups:**` line (ties or `none — …`). A resumed Task whose four detail fields are complete but
lacks that line goes to its Epic's author for the line alone. A Task still without the line after
that one more try — for example a backend Task the author leaves without a line — is listed in the
report and joins the S2.5 list as an untied screen, for the final review's K13 to judge; it does
not hold the header at `structure` (only a detail miss of the first paragraph does). No `## Designs` section → no line is written and the report says
`Design ties: not written — docs/discovery.md has no ## Designs` (the final review's K13
untied-mockup findings tie through the fixer).

**The criterion gate** — before S2.6 publishes `**Detail:** full`, run
`node .claude/lib/backlog-coverage.mjs --criteria --json` (exit codes as Phase 7.1). Its
`criterion` gaps go to the Epic's author once (`SendMessage`, the gaps and the Task's `cite` list
verbatim). A gap still open after that, or any other gap, means
the header stays structure and the run stops before the final review,
with the gaps listed on the report's `**Discovery coverage:**` line. A run that started from a
`full` backlog ("complete the detail") still holds `full` here:
on any stop at the criterion gate write **Detail:** structure (Edit), then rerun
`node .claude/lib/backlog-check.mjs --write`. A protected Task's cite gap stops here with its way
(`/update-backlog`).

#### S2.5 Structure proposals

Every finding that needs the table — a Task to split, a size that does not match the criteria, a
missing dependency — and every criterion repair on a spec-owned, protected or cited criterion is collected,
never applied here. What the authors reported joins the list: a missing trace
(`<Task id>: add trace AD-n`), an outside-row proposal (work another team delivers, with the
Task it waits for or that waits for it) and every untied screen. The list goes into the final
review's judging (step 4) as known context; its items follow the creation routing there.

#### S2.6 Close

S2.4's detail check and the criterion gate held (a design-postcondition miss is listed, never a stop) → set `**Detail:** full` in the header (Edit; a tag pass on
a `full` backlog keeps it `full`). Then `node .claude/lib/backlog-check.mjs --write`. Errors → fix
them; they cannot be fixed → put `**Detail:** structure` back, rerun `--write`, say so and stop
before the final review — never leave `full` on a red checker. A Task still missing detail after
S2.4 → the header stays `structure`; the run stops before the final review and the report lists
what is missing (`Next step: /setup:create-backlog` resumes here).

### Final review — the one engine

`/check-backlog`'s steps run against the finished backlog, referenced, never copied — read them in
`.claude/commands/check-backlog.md` and follow them with the differences below. The resolved PRD
path stands for `docs/PRD.md` in every critic `SOURCES`, the Codex prompt and every nested apply.

- **step 0** again before step 1 (the PRD `**Current:**` against the backlog's `**Scope rev:**`).
- **step 1** — the checker and, with `.claude/regression.json`, the regression catalog.
- **step 2** — the snapshot (`node .claude/lib/backlog-check.mjs --review-snapshot [--dir <path>] --out $SCRATCH/review-snapshot.json`, once per run, with the run's `--dir`) and the current view.
- **step 2a** — the design set; its `external` locators are reported, never read.
- **step 3** — the critic calls in `MODE: detail`, `SCOPE: all`, `ROUND: 1`, `PRIOR` = the checker warnings, the width warnings and `width` and the S2.5 list (K12 under step 3's condition — it grades product criteria); plus the design call K13 when the set is non-empty.
- **step 4** — judge. A Task whose `source` is `jira:<KEY>` (criteria client-owned, `adoption.md`) is exempt from the criterion grading — no "no criteria" or criterion finding is kept on it (`backlog-rubric.md`); its local fields are judged as usual. A K13 `tie to` proposal for a mockup whose `## Designs` row is not feeding (`variant`, `outdated`, `provisional`, `unreachable`) is dropped — reason `not a feeding design`; a mockup with no `## Designs` row is judged by content as in `/check-backlog`.
- **step 5a** (upkeep) is skipped at creation: the backlog was just planned with its upkeep.

**The creation routing** — the kept findings of round 1, of step 7 and of the Codex pass (step 8,
in place of its "through `/update-backlog` only"):

- Epic-file text of a Task that is neither spec-owned nor protected, and whose criteria no
  regression scenario cites — Goal, scope lines, criteria, the `**Mockups:**` line, a K13
  `tie to <Task id>` → `@backlog-epic-fixer` per Epic, all in one message, in place, no question
  (`FILE`, `FINDINGS` verbatim, `SOURCES` as in step 3, `FROZEN` = the Epic's spec-owned,
  protected and cited marks, plus per adopted Task its `client-owned: [criteria, description]`
  fields). A finding on a client-owned field is filtered out before dispatch and listed as
  `not applied — client-owned (adoption.md, <KEY>)`; its mockup and `**Touches:**` findings still
  go. The main-session fallback applies the same filter. After every fixer batch run
  `node .claude/lib/backlog-check.mjs` and, with `.claude/regression.json`,
  `node .claude/lib/regression/catalog.mjs --backlog`; an error goes back to that fixer once, then
  the finding stays open. A fixer that cannot be spawned → the main session applies the findings
  by the fixer's rules, and the report says so.
- A tag-only finding on a protected or cited Task's Epic-file criterion → the fixer, mark
  `protected — tags only` (or `cited — tags only`).
- A K13 fix that changes only a mockup → a design action `/design-ui <screen>`, listed.
- A K8 finding that corrects a `**Touches:**` line is Epic-file text → `@backlog-epic-fixer`, under
  the same protection marks; one that asks to change a register rule or an `AD-n` is never applied
  here — it is listed in the report as a `/architect` proposal.
- Everything else — a structure finding (split, resize, dependency, scope, outside row), a
  finding on a spec-owned or other protected criterion, or on a criterion a regression scenario
  cites (`/update-backlog` re-points the scenario) → `/check-backlog` **step 5** (grill: kept
  `blocker` / `major` asked, at most 8) and **step 6** (the accepted ones as intents through
  `/update-backlog`, one `D-n` titled `create-backlog review <date>`); kept `minor` ones listed
  open. Every nested apply is followed by `node .claude/lib/backlog-check.mjs` and, with
  `.claude/regression.json`, `node .claude/lib/regression/catalog.mjs --backlog`. A nested apply
  that ends with recovery pending (`/update-backlog` keeps its manifest) stops the run at once — no
  fixer, no later round, no record — and the report names the recovery command.

Then:

- **step 7** — once, after the round-1 fixer batches and nested applies (whenever any of them
  wrote, not only after a structural write): `SCOPE` = the Tasks they changed; its K13 round 2 by
  step 7's own rule, or when a fixer changed a tie or a criterion of a tied Task. Its kept
  findings follow the creation routing with the checker and catalog only —
  never another critic round.
- **step 8** — Codex once (K1–K13, with the mockups when the set is non-empty). Before it, when
  anything was written after step 2, regenerate the whole-backlog current view (and K13's all-Task
  view) from the written tree. Its kept findings follow the creation routing, checker and catalog
  after each batch. **Then the Codex re-check, once** (in place of step 8's "an accepted Codex
  `blocker` / `major` lowers the reported verdict to `revise`"), only when a Codex fix wrote: one
  `@start-critic` call, `MODE: detail`, `ROUND: 3`, `SCOPE` = the Tasks the Codex fixes changed,
  `PRIOR` = those accepted Codex findings verbatim, with a K13 call by step 7's rule; it is judged
  like step 4, applies nothing and spawns no Codex. A Codex `blocker` / `major` whose fix it
  confirms (no kept `blocker` / `major` on its Tasks) no longer lowers the verdict; a kept
  `blocker` / `major` there, a Codex finding left open (a `/design-ui` action, an unapplied
  finding) or a failed re-check call → `revise`; an accepted `fundamental` → `rethink`. No Codex
  write → step 8's rule as it stands.
- **step 9** — the report lines, with one `<locator> not reviewed — external` line per step 2a
  external locator.
- **The coverage check** — before step 10, the discovery coverage gate once more on the written tree:
  `node .claude/lib/backlog-coverage.mjs --json` (exit codes as Phase 7.1). Any gap → no record,
  the report says `Baseline: not recorded — coverage gaps`; put `**Detail:** structure` back (Edit),
  rerun `node .claude/lib/backlog-check.mjs --write`, list the gaps on the `**Discovery coverage:**`
  line, and the last line is `Next step: /setup:create-backlog`.
- **step 10** — the record, after every write of this run and by step 10's rule (whole, `ship`,
  design run on a non-empty set, no input changed since the snapshot, nothing pending recovery,
  and the checker — with `.claude/regression.json` also the catalog — green after the last write;
  a fixer error still open after its retry → no record, the report says
  `Last check: not recorded — checker errors` and names them):
  `node .claude/lib/backlog-check.mjs --record-review --mode detail --scope all --verdict <ship|revise|rethink> --design <ran:<n>|skipped> [--dir <path>] --snapshot $SCRATCH/review-snapshot.json --by /setup:create-backlog`
  (`--design ran:<n>` with `<n>` = round 1's set; `--dir` as in step 2). Report its `Baseline:`
  line verbatim.

### Phase 8: Report

```markdown
## Backlog created

**Source PRD:** `<path>` · **Written:** `.agents/backlog.md` + <N> Epic files in `.agents/backlog/` · **Detail:** <full | structure>
**Author:** @backlog-author <or "main session — @backlog-author unavailable">
**Epics:** <N> · **Tasks:** <K> (<stories> story · <tech> tech) · **Points:** E0 <p> · E1 <p> · … · total <P>
**Scope:** CORE <T> Tasks / <p> pts · MUST <p> pts
**Outside the dev backlog:** <N> rows (<owners>)
**Chains:** <token: E1-2 → E1-3 (12 pts), … — or "none">
**Quality & upkeep:** <E<n>> — audits <ids> · <n> occurrences of each recurring command (<P> product pts) · ruled out: <marker — reason, or "none">
**backlog-check warnings:** <each one verbatim, or "none">
**Width:** <together> collision-free of <ready> ready product Tasks for <slots> team slots (at the cut)<coverage qualifier> — pairs: <a × b (…)>, or "none"; <each 7a warning verbatim, or "not checked — <first line>"> (the coverage qualifier comes straight from the last `width.coverage`, also when `pairs` is empty: ` — shared places not recorded (no ## Shared places register)` · ` — incomplete: <n> Task(s) without **Touches:**` (`<n>` is `width.untouched`) · nothing for `register`)
**Cut review:** <kept / dropped per rule · asked: <finding → answer> · applied by @backlog-author — or "not reviewed — <reason>">
**Criteria:** <k> written in <n> Epics · Tasks still missing detail: <ids or "none"> · Epics done by the main session: <ids or "none">
**Design ties:** <n> Tasks tied · <m> `none — …` lines · untied screens: <Task id: screen — why, or "none"> — or "not written — docs/discovery.md has no ## Designs"
**Discovery coverage:** <none | the gaps verbatim> · excluded: <keys or "none"> · skipped: <what — reason, or "none"> · cites: <n Tasks> — a skipped kind is never shown as `none`; or "not checked — <line>"
**Review:** the `/check-backlog` step 9 lines — Mode, per rule kept / dropped, fixes (fixer · `D-n`), open findings, Codex, Design (with every `<locator> not reviewed — external`), design actions
**Baseline:** <the recorder's `Baseline:` line verbatim, or "not recorded — <reason>">

**Next steps:**
1. `/setup:delivery-plan` — computes who builds what in which order and how many working days it takes; it needs the recorded baseline.
2. Tracker: `/jira sync` or `/github-sync` mirrors Epics and Tasks (create-only, writes keys back).
3. Start the first Task: `/start-team <team> <key>` with AI teams (`/setup:teams` once), or `/brainstorm <Task id>` for H/XH Tasks, `/quick-change <Task id>` for M Tasks. The size is a suggestion — the destination command's own guard decides (`/quick-change` Phase 0 may still send an `M` Task to `/brainstorm`).
   When a backlog exists, the pipeline writes `Status`/`Ref` back into it automatically.
4. Later scope changes: `/update-backlog`, then `/check-backlog`.

Next step: /setup:delivery-plan
```

The last line is `Next step: /setup:delivery-plan` when the final review recorded a baseline;
otherwise `Next step: /check-backlog` with the reason on the line before it (critic not reviewed,
a `revise` / `rethink` verdict, an input changed since the snapshot) — or
`Next step: /setup:create-backlog` when the run stopped before the final review (detail
incomplete; it resumes at the criteria) or on a discovery coverage stop (Phase 7.1, the criterion
gate, the coverage check before step 10), or the recovery command when a nested apply is pending
recovery.

Keep the report to this skeleton — add lines only for a blocker the user must act on (a missing source file, an unresolved fork), which is never compressed.

---

## Maintenance contract (how the backlog stays honest)

- **`Status`, `Ref` and `Jira` cells are written by the pipeline** — `/plan-feature` (Status → `WIP`, Ref → spec + plan), `/execute` (Status → `DONE` per the whole-Task rule: only when no active plan still lists the Task), `/quick-change` (`DONE` on completion), `/brainstorm` Step 0 (read-only status refresh from Jira for Tasks with a key), `/jira sync` (keys) — **but only if `.agents/backlog.md` exists.** No backlog → those steps are silent no-ops. This is the *only* automation on the file's content; it is mechanical and safe.
- **Structural change (new Epic, new or re-sized Task, re-shaped DAG) goes through `/update-backlog`** (one exception: a resumed run's Phase 7b repair before Stage 2 applies accepted cut fixes in place, Phase 7b step 5; a structural coverage gap of Phase 7.1 still goes to `/update-backlog`) (and `/check-backlog` through it): it previews every change, shows its impact, protects work in progress, records one `D-n` in the PRD change log and validates the candidate before writing; a Task it adds under `**Detail:** full` gets its criteria in that run. A hand edit stays allowed — then run `node .claude/lib/backlog-check.mjs --write`; the next `/update-backlog` (or the checker's `Scope rev` warning) surfaces it. No other automated step rewrites the DAG; that is how a backlog starts "pretending to be the truth".
- **Quality Tasks follow `.claude/skills/backlog/quality-tasks.md`.** `/update-backlog` keeps open closing audits waiting for new product work and the occurrence count in step with the product points; the checker warns when they drift.
- **Ids are append-only.** A removed Task keeps its row with `(withdrawn)` in the `Task` cell and `Status` `DONE` or `BLOCKED`; its block in the Epic file and its AC ids stay. The checker still validates its ids but leaves it out of the story map, the delivery plan and trace coverage. Jira issues are never deleted by the pipeline.
- The backlog is **short, tabular, referential**. If it grows narrative, it has drifted from its job — prune it back to tables + references.

## Notes

- Same language policy as the PRD (technical content in English per repo conventions).
- Do not invent content with no source. (Quality Tasks, Phase 4.5, are the one exception.) If a Task has no `R-`/`FL-`/`AD-` to trace, either the sources have a gap (record it in "Open questions") or the Task should not exist.
- This command does not call `/brainstorm`, `/quick-change`, `/plan-feature` or `/jira` — it only produces the map that feeds them.
- The backlog never reads `.agents/sources/` — the raw inputs of `/discover`. A design kept only there is not tied (Stage 2) and never reviewed.
- The discovery coverage gate (Phase 7.1, the criterion gate, the check before the record) refuses only here; /check-backlog runs the same script report-only (Operator decision 2026-12-09).
