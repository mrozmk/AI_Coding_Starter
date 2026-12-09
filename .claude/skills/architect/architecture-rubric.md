# Architecture rubric — what `@start-critic` grades `docs/architecture.md` + `docs/map/system.yaml` against

Every rule has an id; a critic finding cites one (`rule: "A3"`), and a finding that cites nothing is
taste and gets dropped. The rubric judges the **artifact**: is every decision evidenced, checkable
and consumable by `/setup:create-backlog`, `/brainstorm` and `backlog-check.mjs`? It never
re-litigates a choice the user made — a product or stack choice recorded as the user's decision is
out of bounds unless it contradicts a stated requirement (then the contradiction is the finding).

Sources the artifact must trace to: `docs/PRD.md` (`R-n`; legacy `G-n`, PRD §6 `NFR-n`),
`docs/discovery.md` (`FL-n` / `FL-n.Ak`, `BR-n`, `A-n`, `Q-n`, Clarifications quotes,
`## Handoff notes for /architect`), and the artifact's own `## Qualities` (the `NFR-n` it
defines). The critic receives both files as `SOURCES` and reads them before the artifact; on an
existing system `SOURCES` also names the facts file `.agents/memory/domain/infrastructure.md`
(`found` / `stated` / `unknown` per item — A16 grades against it).

Companion files: `.claude/skills/architect/subdomains.md` (A1, A6), `decision-dimensions.md` (A2,
A3, A5), `system-schema.md` (A6, A7), `stack-research.md` (A8, A11), `.claude/skills/discover/prd-template.md`
§7–§8 (A9), `.claude/skills/discover/prd-contract.md` §7 (A4, A10), `infrastructure.md` (A11–A16),
`architecture-template.md` → `## Shared places` (A17).
Severity mapping mirrors `.claude/skills/discover/prd-rubric.md`.

**Brownfield forms.** Where a rule below accepts an `existing — see …` or `unknown — see …` row, it
accepts the item's form from the `infrastructure.md` §7 decision table — any of
`existing — see .agents/memory/domain/infrastructure.md`,
`unknown — see .agents/memory/domain/infrastructure.md`, `unknown — capture with /setup:map-codebase`
— and finds a form that disagrees with that table (a `see` form while the facts file is absent, an
`existing` row for an item the facts hold only as `unknown`).

---

## A — the seventeen rules

### A1 Every subdomain classification cites evidence

Each `## Subdomains` row's `Why` cell names an id (`R-n`, `NFR-n`, `BR-n`, `FL-n`; legacy `G-n`)
that exists in the sources, or quotes a `docs/discovery.md` line verbatim — and the cited evidence
actually supports the type per `subdomains.md` §1 (a `core` row cites the critical flow passing
through it plus a legacy `G-n`, a quoted "why we win" line, or the PRD §1 statement of the product;
a `generic` row cites the absence of a differentiator plus its constraint).

- **finding when:** a row cites nothing, cites an id the sources do not define, or cites evidence
  that argues for a different type (quote both in `evidence`).
- **not a finding:** a classification the critic would have made differently when the cited
  evidence supports the author's — classification is the author's call, the citation is the rule.

### A2 Every context × dimension cell is decided, deferred or open

For every context in `## Subdomains` and every one of the seven dimensions in
`decision-dimensions.md` §1 there is an `AD-n` in `## Decisions`, a row in `## Deferred` with an
observable trigger, or an `open — Q-n (owner)` note. The stack dimension counts for the contexts
the stack binds.

A context's `ops envelope` cell is covered by citation: the environment set by the environments
`AD-n`, observability, backup and alerting by the checklist's `operations` row; Phase 2 writes
`shared — see ## Infrastructure and delivery` and Phase 4 resolves it. A context needs its own
`ops envelope` `AD-n` only for a recovery bound or alerting owner other than the shared one; a
context with no durable data reads `N/A — stateless` for the recovery part. An environments
`AD-n` alone never covers recovery or alerting. On an existing system the checklist's
`environments` and `operations` rows in a brownfield form (with the resolver in the `Note` when
`unknown`) cover their part of the cell in place of an `AD-n`, as in A11 and A14 — never a
baseline `AD-n`.

- **finding when:** a cell has none of the three; a deferred row has a date or "later" instead of
  a trigger; an open cell has no `Q-n` or no owner; an open cell sits on a core context or on the
  critical flow with no `accepted as open by <owner>` line; a stateful context whose recovery or
  alerting is covered neither by the `operations` row nor by its own `AD-n`; an `ops envelope`
  cell still reading `shared — see …` after Phase 4.

### A3 No separate deployable without a stated reason

Every `deployment unit` decision other than "module in the modular monolith" names, in its
`AD-n` `Evidence`/`Decision`, one of: an independent-scaling `NFR-n`, a separate owning team, a
compliance-isolation requirement (a `BR-n` or a quoted handoff note; legacy `PRD §9`), a differing
release cadence.

- **finding when:** a separate deployable (also a separate `own store` paired with one) has an
  `AD-n` that names none of the four, or names one without the id/quote behind it.
- **not a finding:** the monolith default itself, however large the product — the rule is about
  the reason for leaving it.

### A4 Every NFR maps to a decision

Every **active** `NFR-n` of both homes — `## Qualities` of the artifact and legacy rows of
`docs/PRD.md` §6 — appears in `## NFR → decision map` with at least one `active` `AD-n`, or with
`N/A — <reason>`. A successor marked pending retirement and its predecessor are both mapped.

- **finding when:** an `NFR-n` is absent from the map, maps only to a `withdrawn`/`superseded`
  `AD-n`, or maps to an `AD-n` whose `Decision`/`Rule` does not address the quality the NFR names
  (quote both). A superseded or withdrawn `NFR-n` (its `Status` cell) is history and needs no
  mapping; an existing map row for one is not a finding.
- **existing system:** a quality the system already meets (EU residency met by the found hosting
  region) is covered by a map row citing `existing — see .agents/memory/domain/infrastructure.md`
  with the checklist item and the facts-file line as evidence — no baseline `AD-n` (brownfield
  forms above). Finding when the cited fact is `unknown`, inferred, or does not meet the quality —
  then a change `AD-n` is needed.

### A5 Every `AD-n` has Binds, Prevents and a checkable Rule

Each `## Decisions` row has non-empty `Binds`, `Prevents`, `Rule`, `Status`, `Evidence`; the
`Rule` is **one imperative sentence a spec can be checked against** — a reviewer holding a
`/brainstorm` spec can answer yes/no without asking the architect.

- **finding when:** a cell is empty or a placeholder; the `Rule` hedges ("should consider", "where
  appropriate", "prefer"), states a goal instead of a constraint, or needs a judgement call to
  apply; `Status` is not `active` / `withdrawn` / `superseded by AD-m`; `Evidence` cites an id
  neither the sources nor the artifact's `## Qualities` define and is not a quoted line or
  `user decision <date>` (the date of the run that asked — a decision a later run keeps unchanged
  keeps its original date, a reused decision is not re-asked; a changed decision is a new `AD-m`
  with a new date); a `superseded by AD-m` row names an `AD-m` that does not exist.

### A6 Context-map edges use the allowed kinds and match `system.yaml`

Every edge label in `## Context map` is **exactly one** of `acl`, `ohs`, `customer-supplier`,
`conformist`, `events`, `calls` (the model relationship when there is one, else the transport —
`subdomains.md` §3; never a combined label such as `acl, calls`), and the set of edges equals the
set of `links[]` with those kinds in `docs/map/system.yaml` (same `from`, `to`, `kind`; direction
per `subdomains.md` §3). `realizedBy` never appears in the context map.

- **finding when:** an edge uses another or a combined label, an edge exists in one file and not
  the other, the direction is inverted against the kind's rule, or a core context `conformist`s
  to another model.

### A7 `system.yaml` flows and links touch only existing nodes; critical flows exist

Every `flows[].steps[]` entry and every `links[].from` / `to` is a declared node `id`; exactly one
`trunk`; every `branch` has a `subdomain`; every `parent` exists. Every `docs/discovery.md` flow
with `**Critical:** yes` has a `flows[]` entry with `critical: true` whose steps cover the
contexts its `FL-n.Ak` activities sit in; no status/progress key anywhere.

- **finding when:** any reference dangles, a critical `FL-n` has no flow, a flow's steps skip a
  context that owns one of the flow's backbone activities, or a `fl:` names an `FL-n` the
  discovery file does not define.

### A8 Stack recommendation tied to constraints, with the scenario where it is wrong

`## Stack research` → `### Recommendation` ties each point to a constraint stated in `### Problem
& constraints` (by id), and names a **concrete** scenario — an assumption or future state — in
which the recommendation is the wrong call. `## Stack` rows carry a confidence tag and a binding
`AD-n`.

- **finding when:** a recommendation point cites no constraint or a constraint not in the problem
  section; the comparison's criteria do not include the constraints the recommendation leans on;
  the "wrong when" scenario is absent or generic ("if requirements change") — in that case the
  critic **writes the concrete scenario it sees** into `fix` (this is the devil's-advocate role the
  author no longer plays); a `## Stack` row lacks a tag or an `AD-n` (except the hosting row
  `N/A — nothing is hosted`, `existing — see .agents/memory/domain/infrastructure.md` or
  `unknown — see .agents/memory/domain/infrastructure.md` — brownfield forms above); a `verified` tag has no source; a handoff note that is not a quality
  is neither restated in `### Problem & constraints` nor dismissed there with a reason (a silently
  dropped handoff note).
- **not a finding:** a confident recommendation that already names a concrete wrong-when scenario
  — confidence with a stated failure case is the goal, not a defect.

### A9 PRD digests agree with the architecture

`docs/PRD.md` `## 7. Core Architecture & Patterns` and `## 8. Technology Stack` summarise
`docs/architecture.md` — the same contexts, the same `AD-n` ids, the same stack choices — and end
with `Source of truth: docs/architecture.md`.

- **finding when:** a digest names a context, pattern, stack element or `AD-n` the architecture
  does not, omits one the architecture marks binding for slice 1, or is still the `/discover`
  placeholder (`pending /architect`) after Phase 8 ran; the pointer line is missing.
- **round 1 note:** the digests are written in Phase 8, after the critic loop — in round 1 and 2
  they may legitimately still be placeholders; grade A9 only when `ROUND: final` (the Codex pass)
  or when the digests already carry content.

### A10 Qualities

Every ISO/IEC 25010 characteristic is covered by at least one current row across both homes
(`## Qualities` and legacy PRD §6). Two current rows never state the same obligation: a further
row for a covered characteristic states a distinct, separately measurable obligation and cites the
source that states it; a successor marked `(supersedes PRD §6 NFR-k, pending retirement` and its
predecessor are the one allowed overlap. Each applicable `## Qualities` row has an observable
`Target` (a threshold or a pass/fail condition), a `Measured by`, an origin in `Source` (with the
reason after ` · ` when the value is the architect's), or reads `N/A — <reason>`. One definition
per id across both files; ids follow one sequence; every handoff note that states a quality lands
in a row.

Coverage, the no-duplicate rule, one definition and one sequence span both homes; the `Target` /
`Source` / reason requirements apply to rows of `## Qualities` only — a legacy PRD §6 row is graded
by its own register rules (`Source: conversation` and an unexplained recovery value, as in the
legacy example's `NFR-1` and `NFR-3`, are not A10 findings).

- **finding when:** a characteristic has no current row in either home; two current rows state the
  same obligation (outside the pending-retirement pair); a `## Qualities` row has no `Target`, an
  adjective with a tool as its target ("fast — Lighthouse"), no `Measured by`, no origin, or an
  architect's value without its reason; an id is defined in both files or skips the sequence; a
  handoff note that states a quality has no row (quote it).
- **not a finding:** a characteristic covered only by a legacy PRD §6 row; a target the critic
  would have set differently when it is observable and its reason is stated; a handoff note that
  conflicts with a legacy row whose value the user kept, quoted in that row's map `Note` cell with
  `kept — user decision <date>`.
- **not graded** in `--stack <area>` mode (`RUN: stack <area>`).

### A11 Hosting and environments decided

There is an active hosting `AD-n` (`Dimension: stack`) bound by the `## Stack` hosting row, or that
row reads `N/A — nothing is hosted`; and an active environments `AD-n` with `Context: all`
(`Dimension: ops envelope`; a local-only product: `local only — nothing is deployed`).

On an existing system the hosting row may read
`existing — see .agents/memory/domain/infrastructure.md` or
`unknown — see .agents/memory/domain/infrastructure.md` (no hosting `AD-n` needed), matching the
checklist's `hosting` row, and the environments `AD-n` may be absent when the checklist's
`environments` row reads `existing — see …` or `unknown — see …` (brownfield forms above); an
`AD-n` appears there only for a change a requirement needs.

- **finding when:** no hosting decision and no `N/A — nothing is hosted` row; the hosting row names
  no `AD-n` and no brownfield form; no environments `AD-n` (outside the existing-system reading),
  or one with a context other than `all`; the hosting row and the checklist's `hosting` row
  disagree.
- **not graded** in `--stack <area>` mode (`RUN: stack <area>`).

### A12 Every infrastructure item is decided

`## Infrastructure and delivery` holds all ten rows in the order of `infrastructure.md` §1, each
with a `Decided by` state of `infrastructure.md` §2 and an `Owner` (`dev` · `client-ops` ·
`shared`; `unknown` only on a row in a brownfield form). A deferred row has an observable trigger;
every cited `AD-n` is active; an `existing` row's `Note` names the unknown aspects the facts file
holds for that item, with their resolver; a new infrastructure `AD-n` has `Context: all`.

- **finding when:** a row is missing, empty or out of order; a `Decided by` outside the states; no
  `Owner`, or `unknown` on a decided row; a deferred row with a date or "later"; a cited `AD-n` that
  is not active; an `existing` row whose `Note` hides an unknown aspect; a brownfield form that
  disagrees with the §7 table; a `shared` row whose `Note` does not say which part is whose; a row
  adding a provider of personal data whose `Note` is silent on a quality that names such
  processors (`infrastructure.md` §2).
- **not graded** in `--stack <area>` mode (`RUN: stack <area>`).

### A13 Every environment has a deploy method and a secrets path

Every `## Environments` row has every cell filled (an `unknown — see …` cell only on an existing
system). Exactly one production row when something is deployed, none for a local-only product.
`Test target` is never `yes` on production or local, and exactly one row is `yes` when a deployed
non-production environment exists; `local + production` has the accepted-loss line under the
table. The `delivery pipeline` row's deploy path matches the set. On an existing system whose
environments are in an `unknown` brownfield form, the single row carrying that form with its
resolver passes; the production-count and test-target checks wait until the environment names are known.
On an existing system whose environment names are known, those two checks judge only what the facts
or an active `AD-n` establish: a production row or a test target the facts leave unknown is an
`unknown — see …` cell with its resolver, not a finding (never a guessed value, A16); a `yes` on
production or local is always a finding.

- **finding when:** a row without a deploy method or a config-and-secrets path; a wrong production
  count; `Test target: yes` on production or local, none or two among deployed non-production
  environments; `local + production` without the accepted-loss line; a deploy path that names an
  environment the set lacks (or skips one it has); with `local + production`, a `## Qualities`
  `Measured by` that runs on a deployed build before a release without naming where
  (`infrastructure.md` §8).
- **not graded** in `--stack <area>` mode (`RUN: stack <area>`).

### A14 What runs can be run, rolled back and restored

A container decision names what builds the image and what runs it in every environment; the
deploy has a rollback, including the schema-migration path; every durable store has a backup with
a schedule, a retention and a restore test with the point it is tested at ("backups enabled" is no
restore). Rollback and restore are graded only for what the architecture itself decides.

- **finding when:** a container with no builder or no runner for an environment; a deploy with no
  rollback or no migration path; a durable store with no backup, no retention or no restore test;
  a retention given as alternatives per plan or tier that no `AD-n` chooses, or a tier no `## Stack`
  row names with its tag and source (`infrastructure.md` §2 → Plan facts).
- **not a finding:** an unresolved aspect on an `existing` row, or a whole row in either `unknown`
  form (`unknown — see .agents/memory/domain/infrastructure.md`,
  `unknown — capture with /setup:map-codebase` — e.g. `operations` with backup and restore not yet
  captured), when the `Note` names its resolver; `N/A — no durable data` for the backup part.
- **not graded** in `--stack <area>` mode (`RUN: stack <area>`).

### A15 No secret in the repository or the artifact

A credential-like value in the artifact — a key, a token, a password, a connection string with a
password — or a secrets decision that lets a value into the repository or the built artifact.
Severity: `blocker`. A finding names the location and the key, never the value. An A15 value
finding is fixed in the stage before Phase 7 (the author replaces the value with the name of its
secret-store entry); the publish block refuses a staged pair that still holds one.

- **finding when:** a value in either file; a `config and secrets` row or an environment's
  `Config and secrets` cell that puts values in the repository, in the image or in a committed
  file other than `.env.example`.
- **not a finding:** the name of a secret-store entry, an `.env.example` key without a value.

### A16 Given is given, inferred is not proven

Graded only from what the critic receives — the artifact, the sources and the facts file: a
constraint quoted in the sources contradicted, or re-decided as a choice (an `AD-n` whose Evidence
is `user decision <date>` while a source quote already fixes the same thing); a default written
where the facts file says `unknown`; an inferred production fact (an `assumption` / `likely` one,
or one not in the facts file) presented as found or proven. Whether a question was asked is not
graded here.

- **finding when:** any of the three, quoting the source or the facts-file row beside the
  artifact's text.
- **not a finding:** a default on a greenfield row; an inferred value tagged `assumption` and
  carried as an `A-n`.

### A17 Every shared place has a rule

`## Shared places` (the template's register, read by `backlog-check.mjs` and the delivery plan) has a
row for each file or directory that two or more Tasks on different Nodes would edit, judged from the
stack and the containers — or the section says `None — <why>`. No row uses the reserved id `none`.
Each `Rule` passes the test of what two feature branches write: `per module` at Node granularity (a
file per bounded context with several leaves in it is `one file`), `generated` never committed by the
branches. A `per module` or `generated` row cites an active `AD-n`. Not swept in `--stack <area>`
mode: the scoped run only re-points citations, and the backlog checker warns on a stale `AD-n`.

- **finding when:** a shared file of the stack (route table, migrations, translation catalogues,
  dependency manifest, pipeline file, design tokens, a DI / config registry) has no row — a
  `None — <why>` section included; a row named `none`; a `Rule` that fails the two-branches test; a `per module` /
  `generated` row without an active `AD-n`; a `one file` place many leaves will edit while the stack
  allows a per-module scheme — propose `per module` with an `AD-n`.
- **not a finding:** a `one file` place only one leaf edits; a `None — <why>` on a single-leaf product.

---

## Severity mapping

| Condition | severity | kind |
|---|---|---|
| A7 dangling reference, missing trunk, or a critical `FL-n` with no flow (`backlog-check` would fail) | `blocker` | `patchable` |
| A2 open/undecided cell on a core context or the critical flow; A5 empty `Rule`/`Binds`/`Prevents`; A6 edge mismatch between the two files | `major` | `patchable` |
| A1 evidence contradicts the type, A3 separate deployable with no reason, A8 recommendation not tied to constraints | `major` | `fundamental` when the fix changes the context boundaries or the stack choice itself, else `patchable` |
| A4 unmapped NFR; A5 hedged Rule; A8 missing wrong-when scenario; A9 digest drift | `minor` (`major` when two or more rules are hit by the same row/section) | `patchable` |
| A1 citation missing on a row whose type is otherwise consistent with the sources; tag/pointer omissions | `minor` | `patchable` |
| A10 uncovered characteristic, missing target, two rows stating one obligation, a definition in two files, an id off the sequence, or a quality-stating handoff note with no row; A11 missing hosting or environments decision, a hosting row that names no `AD-n`, or an environments `AD-n` whose context is not `all` | `major` | `patchable` |
| A10 adjective target, missing `Measured by`, missing reason, missing provenance | `minor` (`major` when two hit one row) | `patchable` |
| A12 missing or empty row, deferred without trigger, cited `AD-n` not active; A13 environment without deploy method or secrets path, production count wrong, test target on production | `major` | `patchable` |
| A14 missing rollback, builder / runner or restore test on the critical flow's store | `major` (`minor` off the critical flow) | `patchable` |
| A12 a `shared` row without its split or a personal-data provider silent on the quality; A13 a pre-release measure with no place under `local + production`; A14 a retention left per tier or a tier without its `## Stack` tag | `minor` | `patchable` |
| A15 a credential-like value in the artifact or a secrets decision that lets one into the repository | `blocker` | `patchable` |
| A16 contradicted constraint, default over unknown, inferred fact presented as proven | `major` | `fundamental` when the fix changes the hosting, else `patchable` |
| A17 missing `## Shared places` section on a multi-leaf product, or a `per module` / `generated` row without an active `AD-n` | `major` | `patchable` |
| A17 a missing place, or a `one file` place that should be `per module` | `minor` | `patchable` |

Verdict: `ship` = no blocker and no major; `revise` = at least one patchable blocker/major;
`rethink` = any `fundamental` finding — `rethink` wins over `revise`. A clean architecture gets
`ship` with an empty list; never manufacture findings to look thorough, and never grade the
author's confidence — grade the evidence and the checkability.
