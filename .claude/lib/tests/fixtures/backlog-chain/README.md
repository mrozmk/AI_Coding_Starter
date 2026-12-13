# Fixture: backlog-chain

Two example projects for the end-to-end proof of the backlog chain (#532,
`.claude/lib/tests/backlog-chain.test.mjs`, suite step `backlog-chain-test`): the bakery
pre-orders product of `fixtures/prd-contract`, completed so every model-free gate of the chain
passes. Each is what `/discover`, `/architect` and `/setup:create-backlog` would leave behind; the
model commands themselves are not run. Neither holds `.agents/sources/`.

**`new/`** — today's shapes: a PRD tracing flows and rules, a discovery with `## Designs` (five
Ready mockups under `.agents/specs/design/Ready/orders/`, each tied by a live Task's
`**Mockups:**` line), an architecture with `## Qualities`, a system map `docs/map/system.yaml`
(Nodes with `code` globs `src/<node>/**`, the critical flow `FL-1`), and a rendered backlog in the
current producer's 15-column table — an `E0 Foundation` Epic with the `E0-1` scaffold first, every
`Node` cell filled, criteria citing the ids of the coverage `cite:` map, both PRD non-goals under
`## Consciously out of scope`, `**Detail:** full`, CORE / MUST only. Plan owner `local`; the
delivery block in the machines shape.

**`legacy/`** — the older shapes an existing project still carries: the legacy PRD (`G-1`, `R-n`
with `Traces: G-1`), a pre-Scope Task table (`Wave` / `Slice`, `## Parallel plan`) with every
Task's `**Summary:**` / `**Goal:**` / `**In scope:**` / `**Out of scope:**` lines and criteria in a
`## Acceptance criteria` section of `backlog.md`, no `.agents/backlog/` directory, no system map,
`Node` cells `—`, no `## Designs`, the legacy delivery block (people and sessions) and no
`workflow.backlog_source` (the legacy plan owner).

Copy an example to a scratch directory before running any writer on it — the test copies each
one, `git init`s the copy and walks it there; the checked-in files are never written. Neutral
bakery text only: no project, person, host or machine name.

## Links

The test walks the chain table of `.agents/specs/2026-12-13-prove-backlog-chain-end-to-end.md`
(`## Solution`), one subtest per link, and runs every writer a second time (`repeat: …`):

| # | Link | new | legacy |
|---|---|---|---|
| 0 | older shapes are refused until migrated | — | checker and review gate exit 1 with the pre-Scope line |
| 1 | migration | — | `backlog-migrate.mjs --write`; the repeat says `already migrated — nothing to do` |
| 2 | discovery and architecture reach the backlog | checker, `--system-only`, coverage `--cut` / `--criteria` / default | the same without a system map |
| 3 | design ties | five mockups, every screen of `## Designs` tied | an empty set |
| 4 | the review is recorded | `--design ran:5` | `--design skipped`, the map key `absent` |
| 5 | plan with waves | profile machines | legacy warning, then `--print-profile` → `--set-profile`: same waves, no warning |
| 6 | a batch lands | wave 1 merged, one `--no-ff` merge per Task | the same |
| 7 | the drift check | count, report (sync-only), sync, commit, record, count `merges=0` | the same, plus one landing without a Task (below) |
| 8 | the plan again | the next waves | the same |

The legacy example's migration, review record and profile conversion are committed together
before the batch; that commit touches `.claude/project-profile.json`, so the drift count lists it
as one more landing (no Task, no record, no signal) — `merges=2 records=1`.

## Allowed checker warnings

Both examples (legacy after the migration) — exactly this one `warning:` line of
`node .claude/lib/backlog-check.mjs --root <copy>`:

```
warning: quality Tasks not planned: [audit:security], [audit:seo-geo], [audit:wcag], [upkeep:architecture-review], [upkeep:cleanup-workflow] — add them with /update-backlog (.claude/skills/backlog/quality-tasks.md); only [audit:seo-geo] and [audit:wcag] may be ruled out under ## Consciously out of scope
```

## Capacity

| Example | Machines |
|---|---|
| `new` | M1 tech-lead, CORE, 2 teams, confirmed 2026-12-01 · M2 developer, 1 team, what-if |
| `legacy` | the legacy block (1 developer, 2 tech-lead sessions, 1 developer session) read as M1 tech-lead CORE 2 teams + M2 developer 1 team, both unconfirmed; the conversion writes the same two machines |

## Expected waves

| Example | Wave 1 (landed as the batch) | Replanned after the sync |
|---|---|---|
| `new` | `E0-1` | wave 1 `E1-1`, wave 2 `E1-2`, `E1-3`, `E1-7` (M1 twice, M2 once) |
| `legacy` | `E1-1` | wave 1 `E1-2`, `E1-3`, `E1-7` (M1 twice, M2 once) |

Every replanned wave 1 is exactly the set of Tasks whose dependencies are all DONE; `E1-2`,
`E1-3` and `E1-7` sit on three different Nodes in `new/`, so they start together.
