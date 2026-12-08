# PRD template — `docs/PRD.md`

`/discover` Phase 5 fills this skeleton after the Definition of Ready gate
(`.claude/skills/discover/coverage.md` §4) passes. Keep the section headings **verbatim** —
`/maintain:refresh-brief` reads `## Technology Stack` and `## Core Architecture & Patterns`, and
`backlog-check.mjs` parses the id syntax (umbrella D5: a list item `- **R-1** — …`; legacy `G-n`
lines and §6 `NFR-n` table rows keep their syntax). Ids are never renumbered. A register id
(`R-n`; legacy `G-n`, `NFR-n`) leaving current scope keeps its line with `(superseded by X-m per D-k)` or
`(withdrawn per D-k)` right after the id's dash (see **Register rules**); discovery ids keep the
plain `(withdrawn)`. Scope decisions `D-n` are defined as `### D-n — …` headings under
`## Change log`. The literal token `[internal]` marks a span (to the end of its line) that must not
leave the repo — every outbound step (Jira send, wiki publish) strips it.

Depth follows the product: a CLI tool gets a short PRD, a multi-tenant platform a long one. Every
section is present; a section that does not apply says so in one line rather than disappearing.
Successor of the section list in the retired `/setup:create-PRD`; the delivery timeline that used
to live here belongs to `.agents/backlog.md`.

§6–§10 are written on the first write only; an update run never regenerates an existing body there
(`discover.md` Phase 5) — the one change it makes is a requested retirement of a legacy §6 `NFR-n`
before a backlog exists (contract §7): that row's `Status` cell and its `D-n`, nothing else.

**Shape contract.** [.claude/skills/discover/prd-contract.md](prd-contract.md) states the legacy and the new PRD shape, what an `R-n` traces (`FL-n.Ak`, `FL-n` or `BR-n`) and where an `NFR-n` is defined. The skeleton below is the new shape (v2); a legacy PRD stays valid as written (contract §3) and a re-run never rewrites its legacy sections.

The skeleton — copy from the first `---` to the end into `docs/PRD.md`:

---

# PRD — <Product name>

**Date:** YYYY-MM-DD · **Mode:** interview | import · **Discovery:** `docs/discovery.md` ·
**Sources:** <`.agents/sources/…`, or "conversation only">
**Status:** draft | reviewed (critic: ship | revise | rethink | not-reviewed — <reason> · codex: ship | revise | rethink | skipped — <reason>)
**Baseline:** v1.0 (YYYY-MM-DD) · **Approved by:** proposed | <role/name> on <date>[; <role/name> on <date>] · **Current:** v1.0 (YYYY-MM-DD)

> **Register rules** (the scope register lives inside this PRD — read before editing any id).
>
> | Field on an `R-n` line | Interview mode | Import mode |
> |---|---|---|
> | id + sentence | required | required |
> | `Traces: FL-n.Ak \| FL-n \| BR-n` | required | required |
> | `Source:` | optional — `conversation` or a `.agents/sources/` / `.agents/meeting-notes/` path | **required** — `<file>:<row\|line>` |
> | `Quote:` | optional | **required** — original wording, original language |
> | `Added: vX.Y` | required | required |
>
> - **States**, placed **immediately after** the `**ID** — ` prefix; the sentence is never deleted:
>   `- **R-37** — (superseded by R-52 per D-4) WHEN …` (meaning changed — `R-52` carries the current
>   text) · `- **R-41** — (withdrawn per D-4) WHEN …` (gone, no successor). The same words inside a
>   `Quote:` are content, not state. Legacy PRD §6 `NFR-n` rows carry the
>   state in their `Status` cell: `active` · `superseded by NFR-m per D-k` · `withdrawn per D-k`.
> - **Current vs history:** superseded and withdrawn ids are history — no new work is derived from
>   them. An existing Task may keep tracing a **superseded** id (the checker warns); a Task tracing
>   a **withdrawn** id is an error — withdraw or re-trace it.
> - **Immutability:** once `**Approved by:**` names an approver, a register sentence is frozen. A
>   change of meaning = supersede + new id. A wording fix with no change of meaning = edit in place
>   and record a `D-n` of kind `editorial` listing the ids.
> - **Versions:** baseline `v1.0`; every `D-n` of kind `scope` bumps `Current` to the next
>   `v1.N`; `editorial` and `confirmation` do not bump — `Current` is always `v1.<number of scope
>   D-n>`.
> - **Register adoption** (a PRD written before these rules): the first update adds this header as
>   `v1.0`, lists the existing ids in `**Pre-register ids:** <ranges>` (exempt from `Added:`) and
>   leaves their bare `(withdrawn)` markers as they are.

## 1. Executive Summary

Two or three paragraphs: the problem and who has it, the product in one sentence, and what slice 1
must deliver. Core value proposition in one line.

## 2. Purpose

Prose, no ids: what changes for the people in §3 when the product exists.

## 3. Users & roles

**Personas** (one short paragraph each): who they are, their technical comfort, the job they hire
the product for, today's workaround. Then the roles that act in the flows (each `FL-n` **Actor:**
and swimlane lane).

**Source precedence** — only when a source states one (never asked, never defaulted): the stated
rule, quoted, with its source.

## 4. Scope

**In scope (slice 1)**

- <capability> — serves FL-n
- …

**Out of scope (non-goals)** — each with a one-line rationale; this is the NOT list.

- <excluded thing> — because <reason>
- …

No priority, appetite or cut order — ordering belongs to delivery planning.

## 5. Functional requirements

EARS sentences, grouped by capability, each tracing the activity, flow or rule it serves (contract
§5). Patterns:

- ubiquitous — "The system shall <response>."
- event-driven — "WHEN <trigger>, the system shall <response>."
- state-driven — "WHILE <state>, the system shall <response>."
- unwanted behaviour — "IF <condition> THEN the system shall <response>."
- optional feature — "WHERE <feature is present>, the system shall <response>."

### <Capability A>

- **R-1** — WHEN <trigger>, the system shall <response>. Traces: FL-1.A1 · Source: <file>:<row> · Quote: "<verbatim>" · Added: v1.0
- **R-2** — IF <failure> THEN the system shall <response>. Traces: FL-1.A2, BR-1 · Added: v1.0
- …

### <Capability B>

- **R-3** — The system shall <response>. Traces: BR-2 · Added: v1.0
- **R-n** — …

`R-3` traces a rule alone — a rule with no flow. An optional `Design: <path>#<screen>` free field names the screen a requirement shows — every `R-n` with UI a design shows carries it (`/discover` Phase 5); there is no
`Flow:` / `Rule:` field.

## 6. Non-functional requirements

> Defined by `/architect` in `docs/architecture.md` → `## Qualities`.

## 7. Core Architecture & Patterns

> Written by `/architect` as a digest of `docs/architecture.md` — subdomains, bounded contexts,
> the binding `AD-n` decisions. Until then: *pending `/architect`*.

## 8. Technology Stack

> Written by `/architect` as a digest of `docs/architecture.md` — chosen stack per context with
> the `AD-n` that binds it. Until then: *pending `/architect`*.

## 9. Security & Configuration

> Written by `/architect` as a digest of `docs/architecture.md`.
> Until then: *pending `/architect`*.

## 10. API

> Written by `/architect` as a digest of `docs/architecture.md`.
> Until then: *pending `/architect`*.

## 11. Success criteria

Slice 1 is done when the critical flow `FL-n` works end to end and every in-scope capability is delivered.

## 12. Risks

Not part of discovery — scope uncertainties are `Q-n` (§13), assumed business behaviour `A-n` (§14), technical risks live in `docs/architecture.md`.

## 13. Open questions

Open `Q-n` only — text and closing state live in `docs/discovery.md`; a closed question leaves this
index.

- `Q-1` — <one line> · owner product owner · blocks slice 1: yes | no
- …

## 14. Assumptions index

Ids only; definitions in `docs/discovery.md` → `## Assumptions`.

- `A-1`, `A-2`, …

## Release intent

One paragraph: what slice 1 must deliver, for whom, through which critical flow (`FL-n`). Delivery
order lives in `.agents/backlog.md` and `.agents/backlog/delivery-plan.md`.

## Change log

_No decisions yet — baseline v1.0._

<!-- Entry format (newest first; D-n ids are append-only, never renumbered). Kind `confirmation`
records a processed source that changed nothing (`Affects: none`) or the baseline approval itself;
generation and a critic's `ship` are never approval.

### D-<n> — YYYY-MM-DD — <title>
**Kind:** scope | editorial | confirmation
**Sources:** <path> (sha256:<first 12 hex>) · <path> (sha256:…) · BA direct decision | conversation
**Decision:** <one or two sentences, the decider's wording>
**Approval:** proposed | approved by <role/name> on <date>
**Affects:** <R-37 superseded by R-52 · R-41 withdrawn · R-60 added · Q-7 closed | none>
**Impact:** <flows touched · scope · protected Tasks · Jira issues — `—` until a backlog exists>
**Tasks:** — <written by later commands>
**Jira refresh:** — <written by later commands>
-->

The first real decision replaces the placeholder line; keep the comment block as the format
reference.

## 15. Appendix

Related documents (`docs/discovery.md`, `docs/architecture.md` when written, source files),
external references, anything too long for the body.
