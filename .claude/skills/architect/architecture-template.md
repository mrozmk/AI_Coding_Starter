# Architecture template — `docs/architecture.md`

`/architect` Phase 4 fills this skeleton. Keep the section headings **verbatim** and the
`## Decisions` table header **byte-exact** — `backlog-check.mjs` finds the `AD-n` inventory by that
header, and `/brainstorm` reads the `AD-n` rows for the nodes a feature touches. Ids follow
umbrella D5: the first cell of a decision row is `AD-n`, the `Status` cell is `active`, `withdrawn`
or `superseded by AD-m`; ids are never renumbered, a retired row stays.

`docs/architecture.md` is the **one maintained source**. `docs/map/system.yaml` is its machine
form (nodes / links / flows — `system-schema.md`), the PRD's `## 7. Core Architecture & Patterns`
and `## 8. Technology Stack` are its digest, `.agents/memory/decisions.md` carries one pointer per
active `AD-n`. Nothing is written twice in prose.

Mermaid note: Mermaid's C4 syntax (`C4Context`, `C4Container`) renders inconsistently across
viewers, so both C4 sections use a plain `flowchart` with C4 naming in the node labels
(`Person`, `System`, `Container`) — the same diagrams render everywhere Markdown does.

Depth follows the product: a single-context CLI tool gets a two-row subdomain table and three
decisions; a multi-tenant platform gets the full set. A section that does not apply says so in one
line rather than disappearing.

**Qualities contract.** [.claude/skills/discover/prd-contract.md](../discover/prd-contract.md) §7 states where an `NFR-n` is defined: new ones under `## Qualities` in this file, before `## Decisions`; one definition per id; one id sequence across this file and PRD §6; `## NFR → decision map` cites and never defines. The skeleton's `## Qualities` holds the qualities `/architect` Phase 1b derives; legacy PRD §6 rows stay in the PRD and are cited, never copied.

The skeleton — copy from the first `---` to the end into `docs/architecture.md`:

---

# Architecture — <Product name>

**Date:** YYYY-MM-DD · **Scope:** first product slice · **Source:** `docs/PRD.md` (R ids; legacy G / §6 NFR ids) ·
`docs/discovery.md` (FL/BR ids, handoff notes) · **Machine form:** `docs/map/system.yaml`
**Status:** draft | reviewed (critic: ship | revise | rethink | not-reviewed — <reason> · codex: ship | revise | rethink | skipped — <reason>)

## Subdomains

One row per subdomain, classified per `.claude/skills/architect/subdomains.md` §1. The `Why` cell
cites an id or quotes a discovery line — the critic (A1) checks the citation, not the label.

| Context | Type (core/supporting/generic) | Why (evidence id/quote) |
|---|---|---|
| <context> | core | `FL-1` critical passes through it; "<quoted discovery or source line>" |
| <context> | supporting | `BR-3` — no product satisfies it as written |
| <context> | generic | no differentiator in the flows; constrained by `NFR-4` (data residency) |

## Context map

Typed edges, kinds per `subdomains.md` §3 (`acl`, `ohs`, `customer-supplier`, `conformist`,
`events`, `calls`). Each edge label **is** exactly one relationship kind — the model relationship
when there is one, else the transport, never `acl, calls` — and every edge is the identical
`links[]` entry in `system.yaml` (A6 checks they agree). A transport worth recording on an
`acl`/`ohs`/… edge goes into the prose under the diagram, next to the edge's `FL-n.Ak` citation.

```mermaid
flowchart LR
  web[Web] -->|calls| authn[Authentication]
  web -->|calls| orders[Orders]
  orders -->|events| notification[Notification]
  identity[Identity & Access] -->|ohs| business[Business Core]
```

## C4 — context

The system as one box, the people and external systems around it (plain `flowchart`, C4 naming).

```mermaid
flowchart TB
  user([Person: <role>]) --> sys[System: <Product name>]
  sys --> ext1[External System: <name>]
  ext2[External System: <name>] --> sys
```

## C4 — containers

Deployable units and stores inside the system boundary. With the modular-monolith default this is
one application container plus its stores and the bought services; a separate deployable appears
here only with its `AD-n`.

```mermaid
flowchart TB
  subgraph sys[System: <Product name>]
    app[Container: <app> — modular monolith]
    db[(Container: <database>)]
    app --> db
  end
  user([Person: <role>]) --> app
  app --> saas[Container: <bought service> — SaaS]
```

## Qualities

The qualities `/architect` Phase 1b derives. Every ISO/IEC 25010 characteristic is covered by at
least one row across both homes — this table and the legacy rows of `docs/PRD.md` §6. A
characteristic an active PRD §6 row covers is not repeated here unless a source states a distinct,
separately measurable obligation; when the legacy rows cover all nine and no such obligation
exists, this section says so in one line. `Target` is observable (a threshold or a pass/fail
condition); `Source` names the origin, then ` · ` and the reason when the value is the
architect's. A successor of a legacy row ends its `Requirement` with
`(supersedes PRD §6 NFR-k, pending retirement — <reason>)`, the cell start staying free for
`N/A — `.

| ID | ISO 25010 characteristic | Requirement | Target | Measured by | Source | Added | Status |
|---|---|---|---|---|---|---|---|
| NFR-1 | Reliability | no paid order is lost | 0 lost paid orders | monthly restore drill | `BR-1` · daily backup is enough at this volume | YYYY-MM-DD | active |
| NFR-2 | Performance efficiency | the order list loads fast for staff | p95 < 1 s for 500 orders | load test in CI | default — staff work through the list during the morning peak | YYYY-MM-DD | active |
| NFR-3 | Safety | N/A — no physical or health effect | — | — | default — no stated need | YYYY-MM-DD | active |

## Decisions

One row per decision; fields per `.claude/skills/architect/decision-dimensions.md` §3. **Header
verbatim** — `backlog-check.mjs` parses it.

| AD | Context | Dimension | Decision | Binds | Prevents | Rule | Status | Evidence |
|---|---|---|---|---|---|---|---|---|
| AD-1 | all | deployment unit | modular monolith, one deployable | every context ships as a module in the one application | per-service ops cost before the product has users | A context ships as a separate deployable only with an `AD-n` naming an independent-scaling NFR, a separate team, compliance isolation or a differing release cadence. | active | `NFR-2` |
| AD-2 | <context> | data ownership | own schema | … | … | … | active | `BR-n` |
| AD-3 | all | ops envelope | environments: local + staging + production | every deploy path | an untested build reaching production | Every release reaches production through staging. | active | user decision 2026-01-06 |
| AD-4 | all | stack | hosting: <provider / service, region> | every deployed container | a second hosting platform per container | Every deployed container runs on <provider / service> in <region>; another host needs a new `AD-n`. | active | `NFR-n` (data residency); "<quoted handoff note>" |

## Deferred

Cells decided later, each with the observable trigger that reopens it (`decision-dimensions.md`
§2). Never a date alone.

| Context | Dimension | Trigger to reopen |
|---|---|---|
| <context> | deployment unit | first external consumer of its API appears, or p95 on `FL-1` exceeds `NFR-1` |

## Stack

The chosen stack, one line per layer, each with a confidence tag (`verified` · `likely` ·
`assumption` — `stack-research.md` §5) and the `AD-n` that binds it. Research behind it:
[`## Stack research`](#stack-research) below.

| Layer | Choice | Confidence | Binds via |
|---|---|---|---|
| language / runtime | … | verified | `AD-n` |
| web framework | … | likely | `AD-n` |
| persistence | … | verified | `AD-n` |
| hosting | … | assumption | `AD-n` (the hosting decision) |

`N/A — nothing is hosted` when nothing is deployed — the one row that carries no binding `AD-n`
(A8).

## Stack research

Sections per `.claude/skills/architect/stack-research.md` §4. The devil's advocate is **not**
written here — the critic (`architecture-rubric.md` A8) states the scenario in which the
recommendation is wrong, as a finding, if the recommendation does not already name it.

### Problem & constraints

Restated from `docs/PRD.md` / `docs/discovery.md`: the critical flow (`FL-n`), hard constraints
(the handoff notes, team, hosting, compliance `BR-n` — legacy `PRD §9`), scale (`## Qualities`
targets), already-decided tech; every handoff note that is not a quality is listed here or
dismissed with a reason.

### Landscape

What exists for each layer; what was ruled out early and the constraint that ruled it out.

### Comparison

| Criterion | <Option A> | <Option B> | <Option C> |
|---|---|---|---|
| language / runtime | | | |
| hosting model | | | |
| license | | | |
| learning curve for this team | | | |
| ecosystem maturity | | | |
| cost at stated scale (`NFR-n`) | | | |
| <constraint-specific criterion> | | | |

### Recommendation

Chosen option; each point tied to a constraint above. Name the scenario in which this
recommendation is the wrong call (the critic adds it as an A8 finding otherwise).

### Risks

| Risk | Likelihood | Impact | Mitigation | Owner |
|---|---|---|---|---|
| | H/M/L | H/M/L | | |

## NFR → decision map

Every **active** `NFR-n` of both homes — `## Qualities` above and legacy rows of `docs/PRD.md` §6 —
maps to at least one `AD-n`, or says `N/A — <reason>` (A4). The map cites; it defines nothing.

| NFR | Decided by | Note |
|---|---|---|
| `NFR-1` | `AD-3` | p95 target drives the caching decision |
| `NFR-2` | `AD-1`, `AD-5` | |
| `NFR-3` | N/A — <reason> | |
