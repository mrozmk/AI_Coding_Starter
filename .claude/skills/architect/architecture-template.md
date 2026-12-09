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

**Infrastructure.** `## Infrastructure and delivery` and `## Environments` follow `.claude/skills/architect/infrastructure.md` (Phase 3b): ten checklist rows in a fixed order, one row per environment.

**Shared places.** The `## Shared places` table header is **byte-exact** too — `backlog-check.mjs` reads the register by it, and the delivery plan reads its rules.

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
| AD-5 | all | infrastructure | tool path 2 — the house build: Cloudflare in front, one Docker image local / staging / production, compose.yml locally, Sentry | edge, packaging, local setup, operations | a second build or edge per environment | Every deployed server runs the one Docker image built by the pipeline; another packaging needs a new `AD-n`. | active | user decision 2026-01-06 |
| AD-6 | all | infrastructure | accounts owned by the client; the team works with delegated access | ownership and access, config and secrets | bills and secrets in the team's accounts after hand-over | Every hosting, DNS, CI and monitoring account is the client's; the team holds delegated access only. | active | user decision 2026-01-06 |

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
(A8); on an existing system the hosting row takes the item's brownfield form instead, e.g.
`existing — see .agents/memory/domain/infrastructure.md` (A11).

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

## Infrastructure and delivery

One row per item, in this order (`.claude/skills/architect/infrastructure.md` §1–§2): `Decided by`
is active `AD-n`, `N/A — <reason>`, `deferred — until <trigger>` or, on an existing system, the
item's brownfield form; `Owner` is `dev`, `client-ops` or `shared` — a `shared` row's `Note` gives
each part its party in parentheses.

| Item | Decided by | Owner | Note |
|---|---|---|---|
| hosting | `AD-4` | dev | region eu-central-1; EU residency `NFR-n` |
| edge | `AD-5` | shared | DNS move to Cloudflare with the client's consent (client-ops); SPF/DKIM/DMARC for the order e-mails (dev); Cloudflare under its signed DPA for the EU residency `NFR-n` |
| packaging | `AD-5` | dev | one image built by the pipeline; the scheduled jobs run in the same image |
| local setup | `AD-5` | dev | `docker compose up`; stop with `docker compose down`; http://localhost:8080; readiness `/health` |
| delivery pipeline | `AD-3`, `AD-5` | dev | gates = the Validation block; staging on a merge to `main`, production by promoting the same image; rollback = redeploy the previous image; migrations forward-compatible |
| config and secrets | `AD-6` | shared | `.env.example` kept current in the repository (dev); values entered and rotated in the platform's secret store, one path per environment (client-ops) |
| operations | `AD-4`, `AD-5` | shared | logs to stdout, uptime check, Sentry alerts to the team and the monthly restore test (dev); daily backup with 30-day retention on the database tier `AD-4` names, paid on the client's account (client-ops) (`NFR-1`) |
| infrastructure as code | N/A — no cloud account, the platform's config file is in the repo | dev | |
| ownership and access | `AD-6` | client-ops | hosting, registrar / DNS, CI and Sentry accounts are the client's; production reached by two named developers |
| environments | `AD-3` | shared | test data and one test account per role seeded by the team (dev); the payment provider's sandbox account opened by the client for every environment outside production (client-ops) |

## Environments

One row per environment of the environments `AD-n` (`infrastructure.md` §8). `Test target` is
`yes` on exactly one deployed non-production environment; with `local + production` no row is
`yes`; the line under the table records the accepted loss.

| Environment | Purpose | Address | Deploys from | Deploy method | Config and secrets | Data | Third-party mode | Test target |
|---|---|---|---|---|---|---|---|---|
| local | development | http://localhost:8080 | the working tree | `docker compose up` | local `.env` from `.env.example` | seed script, one account per role | sandbox | no |
| staging | QA and regression before a release | https://staging.<domain> | a merge to `main` | the pipeline deploys the image | the platform's secret store, staging path | seeded test data, one account per role | sandbox | yes |
| production | the users | https://<domain> | promotion of the staging image | the pipeline promotes the image | the platform's secret store, production path | real data | live | no |

## Shared places

The files two or more Tasks on different Nodes would edit — the route table, migrations, translation
catalogues, the dependency manifest. `Place` is the id a backlog Task names on its `**Touches:**` line.
`Rule` answers what two feature branches write: `one file` — Tasks that touch it collide;
`per module` — each `system.yaml` Node registers in its own file, decided by an active `AD-n` that CORE
sets up (a file per bounded context while several leaves sit in it is `one file`); `generated` — built
from per-module sources and never committed by feature branches (a committed generated output is `one file`).

| Place | Path | Rule | Decided by | Note |
|---|---|---|---|---|
| router | `src/routes/` | per module | `AD-7` | each module registers its routes in `src/<module>/routes.ts`; set up by E0-1 |
| schema | `db/migrations/` | per module | `AD-2` | one timestamped migration file per change |
| deps | `package.json` | one file | — | every new dependency edits it |
| i18n | `locales/en.json` | one file | — | |

A product with no shared file writes `None — <why>` in place of the table.

## NFR → decision map

Every **active** `NFR-n` of both homes — `## Qualities` above and legacy rows of `docs/PRD.md` §6 —
maps to at least one `AD-n`, or says `N/A — <reason>` (A4). The map cites; it defines nothing.
On an existing system a quality the system already meets is covered by citing the checklist item's
`existing — see .agents/memory/domain/infrastructure.md` row and the facts-file line — no baseline `AD-n` (A4).

| NFR | Decided by | Note |
|---|---|---|
| `NFR-1` | `AD-3` | p95 target drives the caching decision |
| `NFR-2` | `AD-1`, `AD-5` | |
| `NFR-3` | N/A — <reason> | |
| `NFR-4` | existing — see .agents/memory/domain/infrastructure.md | existing system only: the `hosting` row; facts file "region eu-west-1" — found, meets EU residency |
