# Discovery template — `docs/discovery.md`

`/discover` Phase 5 fills this skeleton first; the PRD is derived from it. It is the working
record of discovery — coverage, every answer, the flows, the rules, the glossary, the
assumptions, the handoff notes for `/architect` — and the file `backlog-check.mjs` (and later `/architect`) reads for `FL-n` /
`FL-n.Ak` / `BR-n` / `A-n` / `Q-n` ids.
`/discover --fault-lines` on a project without this file writes only the header,
`## Clarifications`, `## Open questions` and the line
`Other sections: not written yet — a full /discover run writes them.`
A full run that writes the other sections into such a file removes that line.

Id syntax is umbrella D5 exactly:

- flows: heading `### FL-1 — <name>` followed by a line `**Critical:** yes|no`;
- backbone activities: one per line, `- **FL-1.A1** — <activity>` — this list is what the story
  map in the backlog is built from, so keep one activity per line and the bold id shape exact;
- everything else: list item `- **BR-1** — …` / `- **A-1** — …` / `- **Q-1** — …`.

Ids are never renumbered; a retired id keeps its line with `(withdrawn)` appended.

The `**Runs:**` record in the header is written only by `/discover`'s `# discover:runs` block — one
line per full run, at its end or where it stops (`--fault-lines` writes none). Phase 5 never copies the skeleton's
two `**Runs:**` lines (they show the shape); an existing record keeps its bytes. `prime-ba.mjs` and `/update-backlog`
fingerprint this file without that block, so a run that only adds its line leaves a processed
discovery processed.

The `## Source coverage` section is written only by `.claude/lib/discover-coverage.mjs record`,
after `/discover` appends its run line — never by Phase 5 and never by hand. Phase 5 never copies
the skeleton's section (it shows the shape); an existing section keeps its bytes. One `read` line
per file read (a re-read replaces that file's line); statement lines are appended, never
rewritten; `[internal]` before a quote marks the rest of the line. `prime-ba.mjs` and
`/update-backlog` fingerprint this file without the section, like the `**Runs:**` block.

The skeleton — copy from the first `---` to the end into `docs/discovery.md`:

---

# Discovery — <Project name>

**Date:** YYYY-MM-DD · **Mode:** interview | import | fault-lines · **Project type:** greenfield
product | internal tool | integration | data / AI | existing codebase extension
**Sources:** <`.agents/sources/<file>`, imported `<path>` (rows n), or "conversation only">
**Runs:**
- run 1 · YYYY-MM-DD · interview | import · PRD written | PRD not written — DoR | PRD not written — G1 · <path>@<sha12> · … · argument@<sha12>

## Coverage

| Category | Status (Clear/Partial/Missing/Deferred) | Notes |
|---|---|---|
| Functional scope & behaviour ★ | | |
| Domain & data model ★ | | |
| Interaction & UX flow (incl. error / empty / loading) | | |
| Integrations (business half) ★ | | |
| Edge cases & failure handling | | |
| Scope boundary & business constraints | | |
| Terminology | | |
| Misc / placeholders & vague adjectives | | |

## Clarifications

### Session YYYY-MM-DD (run <n>)

- Q: <question as asked> → A: <answer as given> · basis: gap — searched <path>@<sha12>, <path>@<sha12>
- Q: <question as asked> → A: <answer as given> · basis: conflict — "<quote>" <loc>@<sha12> vs "<quote>" <loc>@<sha12>
- Q: <question as asked> → A: <answer as given> · basis: source coverage — "<quote>" <path>:<loc>@<sha12>
- Q: <question as asked> → A: not answered — Q-n · basis: <gap — … | conflict — …>
- Derived: <Q0 | Tier 0 question> → <answer> · source: <file:line | opening idea: "…" | session YYYY-MM-DD (run <n>): "…">
- …

One block per full run that shows a question or logs a new derivation, numbered as the run line it
records (`--fault-lines` heads its block `### Session YYYY-MM-DD (fault-lines)`); a run with no shown
question and no new derivation writes no session block. A conversation location carries no sha. A
`Derived:` line is written the first time an answer is derived or when it changes. A line the critic
found answered by the material carries ` · source states it: <cite>` (`prd-rubric.md` C1).

A history `Q-n` (written by `/setup:distil-history`, its line carries `ref hq-…`) is logged by
`node .claude/lib/history-distil.mjs answer`, in the fault-lines block, in two shapes:

- Q: <question text> → A: "<answer>" · respondent "<who>" <on> · route <route> · basis: <the entry's basis>
- Q: <question text> → A: not answered — Q-n · basis: <the entry's basis>

## Designs

| Design | sha12 | Status | Screen | Serves | States seen |
|---|---|---|---|---|---|
| `.agents/specs/design/Ready/orders/List.html` | 3f2a9c1b0d4e | target | Order list | FL-1.A1, FL-1.A2 | empty, error |
| https://www.figma.com/file/… | — | unreachable — export asked | — | — | — |

Design-first brief: docs/design-brief.md@<sha12> — accepted in session YYYY-MM-DD (run <n>): <path>@<sha12>, …

One row per design file or design link the run found (`/discover` Phase 0 step 2a); a reference
link never gets a row. Status is one of `current` · `target` · `variant` · `outdated` ·
`provisional` · `unreachable`; only `target` — and `current` for an extension's as-is — feeds
requirements. The `Design-first brief:` line is written by the run that accepted designs made
from a design-first brief, and every later run keeps it verbatim. No UI → one line `no UI — <cite>` in place of the table; a design
question the gate did not admit → `design question not asked — <reason>` under the table.

### Screen actions

| Screen | Element or action | Maps to |
|---|---|---|
| Order list | row click → order detail | FL-1.A2 |
| Order list | "Archive" link | non-goal (PRD §4: archiving) |

One row per visible element group or action of a feeding design; `Maps to` is an `FL-n.Ak`, an
`R-n`, `non-goal (PRD §4: <item>)` or a `Q-n`.

### Requirements with UI and no screen

- R-7, R-9 → Q-5   (or: none)

No first cell and no bold list item in this section is an id, so `backlog-check.mjs` reads no
definition from it.

## Flows

One `### FL-n` per flow. The critical flow is the one end-to-end scenario that must work. When the
product replaces a process, draw the as-is first, then the to-be; the backbone activities are
taken from the to-be.

### FL-1 — <name>

**Critical:** yes
**Actor:** <primary role> · **Trigger:** <what starts it> · **Outcome:** <what is true at the end>

Backbone activities (left to right in the story map):

- **FL-1.A1** — <activity>
- **FL-1.A2** — <activity>
- **FL-1.A3** — <activity>

To-be:

```mermaid
flowchart LR
  subgraph User
    A1[<activity 1>] --> A2[<activity 2>]
  end
  subgraph System
    S1[<system step>]
  end
  subgraph <Other role / external system>
    X1[<step>]
  end
  A2 --> S1 --> X1 --> A3[<activity 3>]
```

As-is (only when replacing a process):

```mermaid
flowchart LR
  subgraph <Role>
    B1[<manual step>] --> B2[<wait / handoff>]
  end
```

Exceptions: <what goes wrong, how often, who handles it — each with its `BR-n` or `R-n` id written on this line; `none` when the flow has no exception>.

### FL-2 — <name>

**Critical:** no
…

## Glossary

| Term | Definition | Avoided synonyms |
|---|---|---|
| <term> | <one sentence> | <words not to use for this> |

## Business rules

- **BR-1** — <rule> · source: <who said it / which source file:row> · example: <concrete case> ·
  exceptions: <when it does not apply, or "none">
- …

## Entities

```mermaid
erDiagram
  ENTITY_A ||--o{ ENTITY_B : has
  ENTITY_A {
    string id PK
    string name
  }
```

Source of truth per entity:

| Entity | Source of truth | Identity | Lifecycle (created / changed / ends) | Retention |
|---|---|---|---|---|
| <entity> | <system / this product> | <key> | <…> | <…> |

## Assumptions

- **A-1** — <assumption> · confidence H/M/L · owner product owner · validate by <date | event>
- …

## Open questions

- **Q-1** — <question> · owner product owner · blocks slice 1: yes | no · <accepted as open by
  product owner, when applicable>
- **Q-2** — <question> · owner product owner · blocks slice 1: no → D-3
- **Q-3** — <gap or conflict> · basis: <the step and the sources searched | both quotes with their
  locations> · owner product owner · blocks slice 1: yes | no
- …

A question answered in a `--fault-lines` session whose answer would change a section that mode
does not write stays open with ` · decided in session YYYY-MM-DD: <answer> — a full /discover run
writes it` appended (`coverage.md` §5). A parked history answer quotes the client:
` · decided in session <on>: "<answer>" — a full /discover run writes it`.

This file owns every `Q-n`'s text and state. Closing a question appends ` → D-n` (the scope
decision in `docs/PRD.md` → `## Change log`) or ` → answered in session YYYY-MM-DD` to its line —
the line is never deleted. One that an existing record decides closes with
` → resolved by <file id | file:line>`. A legacy `Fault line (<lens>)` line keeps its text; only
its owner and state change. PRD §13 mirrors the **open** ids only.

## Handoff notes for /architect

A technical constraint or a quality a source states, quoted — never asked, never classified
(`/architect` decides what each one is). A conflict between two such statements lists both, each
with its location.

- "<verbatim statement>" — <file>:<line|row>

## Source coverage

Text sources read by `/discover` Phase 4a and the statements shown or routed, with what was decided — written only by `.claude/lib/discover-coverage.mjs record`; never edited by hand.

**Coverage read:**
- read <path>@<sha12> · run <n> · first ok · second ok|pending

**Statements:**
- `<key>` · <path>:<loc> · <kind> · "<quote>" → <disposition>

## Definition of Ready

The checklist from `.claude/skills/discover/coverage.md` §4, ticked honestly. An item satisfied
by an owner accepting an open question names that `Q-n`.

- [ ] Problem, the roles acting in the flows and today's alternative are stated.
- [ ] A NOT list — non-goals, each with a one-line rationale.
- [ ] Key journey drawn as a to-be `FL-n` with `FL-n.Ak` activities, `**Critical:** yes` on at
      least one flow, `BR-n` for the rules it depends on.
- [ ] Every active activity of a critical flow has at least one drafted requirement — checked for a
      new-shape PRD only (contract §5 reverse rule).
- [ ] Glossary consistent.
- [ ] Entity sketch with a source of truth per entity.
- [ ] Every promise or legal duty a source states is a `BR-n` with its source; compliance flags
      resolved or an owned `Q-n`.
- [ ] Every technical constraint or quality a source states is quoted under
      `## Handoff notes for /architect`.
- [ ] Every design is classified; every element or action of a feeding design maps to a flow step,
      a requirement, a non-goal or a `Q-n`; every requirement with UI names its screen (`Design:`)
      or is listed under `### Requirements with UI and no screen` — a product with no UI, or one
      continuing without a design, says so in one line.
- [ ] No critical category (★) is Missing.
- [ ] Every open question is an owned `Q-n` (owner product owner), and none blocks slice 1 unless
      `accepted as open by product owner` — a legacy `Q-n` reported `not asked — outside
      discovery` does not count here.
