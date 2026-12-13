# PRD shape and trace contract — legacy (v1) and new (v2)

The one statement of what `docs/PRD.md` looks like, what its ids trace and where a quality
(`NFR-n`) is defined. `/discover` and `/architect` read it through their templates; the backlog
checker (`.claude/lib/backlog-check.mjs`), BA priming and the downstream texts are built against
it. A rule here changes only with a decision recorded against this file.

## 1. Scope and status

This contract governs: the shape of `docs/PRD.md`; the trace lines of `docs/discovery.md` that
`/architect` and the PRD read (flows `FL-n`, activities `FL-n.Ak`, rules `BR-n`, the handoff
notes); the qualities in `docs/architecture.md`; and the trace rule of `.agents/backlog.md`.

Status: both halves landed — `/architect` with #511 (it writes `## Qualities`, reads the handoff
notes) and #539 (§9/§10 digests), `/discover` with #512 (its templates write the new shape). This
file is the reference those tickets implement; what it states is the target, and §9 says who checks each rule
today.

## 2. Reading a PRD

A consumer reads a PRD **per element, never by a marker** — there is no `**Shape:**` header:

- a `- **G-n** — …` line is a legacy goal, wherever it stands. The legacy template writes goals
  under §2, but an existing PRD may hold them elsewhere (the starter's `check-backlog-design`
  fixture has `G-1` under `## 3. Goals`); a `Traces: G-n` field resolves against the PRD's `G-n`
  definition, never against a section number;
- a §6 table with `NFR-n` rows is legacy quality rows; they stay valid with their register rules;
- a §6 that is a pointer is the new shape — the qualities live in `docs/architecture.md`.

A PRD can be **mixed** — a legacy PRD that a new run extends. Every rule below reads element by
element, so a mixed PRD is valid.

## 3. Legacy shape (v1)

The section list of the template before #512, headings verbatim, with the elements only a legacy
PRD carries. A legacy PRD stays valid as written.

- Header block — `**Date:**`, `**Mode:**`, `**Discovery:**`, `**Sources:**`, `**Status:**`,
  `**Baseline:** · **Approved by:** · **Current:**`.
- Register rules (a quoted block) — the field table names `G-n` / `R-n` lines; `Traces: G-n`
  required on every `R-n`.
- `## 1. Executive Summary` — the problem, who has it, the product, why now, what slice 1 must
  prove.
- `## 2. Goals` — measurable outcomes, one `- **G-n** — <outcome>: <metric> … · Added: vX.Y` line
  each.
- `## 3. Users & stakeholders` — personas, the stakeholder map (`| Role | Uses | Pays | Approves | Operates | Name (if known) |`),
  `**Decision owner:**` with a latency, a `**Source precedence**` block.
- `## 4. Scope` — capabilities each `— traces G-n`, non-goals with reasons, `**Appetite:**` and
  `**Cut first when over:**`.
- `## 5. Functional requirements` — EARS `R-n` lines `Traces: G-n`, with optional `Flow:` /
  `Rule:` fields naming `FL-n` / `BR-n`.
- `## 6. Non-functional requirements` — the `NFR-n` table owned by `/discover`, one row per
  ISO/IEC 25010 characteristic (`N/A — <reason>` for one that does not apply).
- `## 7. Core Architecture & Patterns`, `## 8. Technology Stack` — digests written by
  `/architect`.
- `## 9. Security & Configuration`, `## 10. API` — written by `/discover`.
- `## 11. Success criteria` — points at the goals (`G-n` — how and when read).
- `## 12. Risks` — a risk table resting on `A-n`.
- `## 13. Open questions`, `## 14. Assumptions index` — `Q-n` / `A-n` indexes.
- `## Release intent` — the critical flow and the `G-n` evidence.
- `## Change log` — `D-n` entries; `**Impact:**` names `G-n moved`.
- `## 15. Appendix`.

Recognition rules — any one of these marks a legacy element: a `- **G-n**` line; a §6 table with
`NFR-n` rows; a `Traces: G-n` field; a `Flow:` or `Rule:` field on an `R-n` line.

Worked example (in the starter repository): `.claude/lib/tests/fixtures/prd-contract/legacy/docs/PRD.md`.

## 4. New shape (v2)

Section by section; headings and numbers are kept, so heading-keyed readers need no renumbering.

| § | New shape |
|---|---|
| header | unchanged (Date, Mode, Discovery, Sources, Status, Baseline / Approved by / Current) |
| Register rules | `Traces:` on `R-n` names `FL-n.Ak`, `FL-n` or `BR-n`; `G-n` rows gone from the field table; `NFR-n` register rows apply to legacy §6 rows only |
| 1. Executive Summary | the problem, who has it, the product in one sentence, what slice 1 must deliver — no "why now" |
| 2. Purpose | prose, no ids (replaces `## 2. Goals`) |
| 3. Users & roles | personas and the roles that act in the flows; no stakeholder map, no decision owner, no latency; a **Source precedence** block only when the sources state one (never asked, never defaulted) |
| 4. Scope | in scope: each capability names the flow it serves (`— serves FL-n`); out of scope (non-goals), each with a reason; no appetite, no cut order, no priority |
| 5. Functional requirements | EARS `R-n` with `Traces:` per the trace rule (§5); an optional `Design: <path>#<screen>` free field |
| 6. Non-functional requirements | a pointer, like §7–§8: *Defined by `/architect` in `docs/architecture.md` → `## Qualities`.* Legacy rows already here stay |
| 7. / 8. | unchanged digests written by `/architect` |
| 9. Security & Configuration | a digest written by `/architect` (auth approach, configuration surface), citing `AD-n`; who may see or do what and every compliance duty are `BR-n` in `docs/discovery.md`, named here by id |
| 10. API | a digest written by `/architect`; the business half of an external exchange (which system, at which flow step, what the user sees on failure) is an `R-n` |
| 11. Success criteria | slice 1 is done when the critical flow works end to end and every in-scope capability is delivered — no metric |
| 12. Risks | one line: not part of discovery — scope uncertainties are `Q-n` (§13), assumed business behaviour `A-n` (§14), technical risks live in `docs/architecture.md` |
| 13. Open questions | unchanged; `owner product owner` |
| 14. Assumptions index | unchanged |
| Release intent | what slice 1 must deliver, for whom, through which critical flow `FL-n` — no `G-n` evidence |
| Change log | unchanged format; `**Impact:**` says `flows touched` instead of `G-n moved` |
| 15. Appendix | unchanged |

## 5. Requirement traces

Every active `R-n` carries `Traces: <id>[, <id>…]`; the field ends at the next ` · ` or at the end
of the line. It names at least one of:

- `FL-n.Ak` — preferred: the activity the requirement serves;
- `FL-n` — a requirement that spans a whole flow (e.g. a `WHILE` sentence over it);
- `BR-n` — a business rule.

A requirement on a flow traces its `FL-n.Ak` (or `FL-n`) and names, after it, every `BR-n` it
enforces — that pair is the edge `--impact` follows from a changed rule to its requirements and
Tasks (#510). A `BR-n` alone is used only for a rule with no flow — one that holds everywhere,
such as an invoicing duty or the product language. A new or rewritten `R-n` writes flows and rules
into `Traces:` and uses no `Flow:` / `Rule:` field. Every `FL-` / `BR-` target is defined in
`docs/discovery.md` and active; a trace to a withdrawn flow, activity or rule is an error.

**Legacy lines stay valid as written:** an existing `Traces: G-n` (resolved against the PRD's `G-n` definition, §2) and its optional `Flow:` / `Rule:` fields are kept and read as before. `G-n` is never written into a new or rewritten `R-n`, and no existing line is rewritten to satisfy this rule.

**Reverse rule, new shape only:** in a PRD with no `G-n` definition in any state, every active activity of a critical flow is traced by at least one active `R-n`. A withdrawn goal keeps its line, so withdrawing the last goal leaves the PRD legacy. A legacy or mixed PRD (one `G-n` definition or more) is not graded on this rule — adding one new `R-n` to an old PRD never makes unchanged rows invalid. Direct backlog coverage of critical activities (§6) holds for both shapes.

## 6. Backlog traces

A story Task that delivers an activity of a critical flow traces **both** that activity
(`FL-n.Ak`) and the `R-n` it delivers, directly — never the activity through its requirement.
An activity no active `R-n` delivers — possible only in a legacy or mixed PRD, which §5 does not
grade on the reverse rule — is traced by its story alone; no `R-n` is invented for the pair.
Two layers, stated apart:

- **The checker enforces only the aggregate:** every active activity of a critical flow is traced by some CORE or MUST Task (`checkBacklog` in `backlog-check.mjs`; it never follows an `R-n` to its flow), and, when the register holds at least one `R-n`, every active `R-n` and `NFR-n` by some Task or outside row (the same function).
- **The same-story pair is a rubric rule:** the activity and its `R-n` on one story row — `backlog-rubric.md` → Trace contract grades it (K10); an activity-only story stays valid off the critical flow.

A tech Task traces `NFR-n` / `AD-n`. A quality Task (a marker of
`.claude/skills/backlog/quality-tasks.md`) keeps `Traces —` by default; an `NFR-n` the PRD — or now
the architecture — states for security or accessibility may be traced, never required
(`.claude/skills/backlog/quality-tasks.md:21-23`); `create-backlog.md` and `backlog-rubric.md`
→ Trace contract state the same option.

## 7. Qualities

New `NFR-n` are defined in `docs/architecture.md` under `## Qualities`, placed before
`## Decisions` (decisions cite them). The table has the PRD §6 columns, so the `N/A — <reason>`
rule and the `Status` grammar work unchanged:

```markdown
## Qualities

| ID | ISO 25010 characteristic | Requirement | Target | Measured by | Source | Added | Status |
|---|---|---|---|---|---|---|---|
| NFR-1 | Reliability | no paid order is lost | 0 lost paid orders | monthly restore drill | BR-1 | 2026-01-06 | active |
| NFR-4 | Functional suitability | N/A — covered by the functional requirements | — | — | default — no stated need | 2026-01-06 | active |
```

- `Source` names the origin — `BR-n`, `R-n`, `FL-n.Ak`, a quoted handoff note
  (`<file>:<line> · "<quote>"`) or `default — <reason>`.
- `Added` is the architecture's date, never a PRD scope version: a quality never bumps the
  business baseline.
- `Status`: `active` · `withdrawn` · `superseded by NFR-m` (the reason in the row's Requirement or
  the binding `AD-n`); no PRD `D-n` is needed.

**Legacy rows stay.** Legacy `NFR-n` rows in PRD §6 stay where they are, with their register
rules. Creating an architecture quality alone never touches the PRD or its baseline. Retiring a
legacy row is still a register change: `/architect` publishes the successor under `## Qualities`
first (a reviewed architecture, so the successor is defined) and proposes the retirement; the PRD
row is marked `superseded by NFR-m per D-k` only by the register owner through an approved scope `D-n` (`/update-backlog`, which bumps `Current` per the register rules) — `/architect` never writes a PRD register line.
Before a backlog exists, retiring a legacy row goes through the `/discover` update mode's register
change (`discover.md:89-99`, a `D-n`), since `/update-backlog` needs `.agents/backlog.md`.
"Before a backlog exists" holds while the plan owner is not `local` (legacy: while no backlog exists) —
`bash .claude/lib/backlog-source.sh owner`, rules: `.agents/reference/plan-owner.md`.

**One definition:** an id is defined in exactly one of the two files (PRD §6 or `## Qualities`).

**One sequence:** a new id is the next number after the highest `NFR-n` in either file, every state counted; ids are never reused.

**The map cites.** `## NFR → decision map` cites, never defines: it lists every active `NFR-n` of both homes and names only defined ids; it stays after `## Qualities` in the file.

**Draft defines nothing.** A draft architecture (`**Status:** draft`) defines nothing — its
`NFR-n` and `AD-n` are not binding until it is reviewed
(`ARCHITECTURE_DRAFT` and `loadInventory` in `backlog-check.mjs`).
Re-run hazard: updating `docs/architecture.md` in place and leaving it `draft` while a review
holds would drop every published `NFR-n` and `AD-n` (backlog traces turn into `unknown trace`). Rule: the last reviewed definitions stay binding until
their successor is published; mechanism: `/architect` authors into a staging root and promotes it
only on publication; a held update run writes `docs/architecture.draft.md` and leaves the reviewed
pair in place (the `# architect:publish` block in `.claude/commands/architect.md`).

**Backlog handoff.** A quality added, superseded or withdrawn in a reviewed architecture after a
backlog exists needs a Task (the checker reports an untraced active `NFR-n` at once —
`checkBacklog` in `backlog-check.mjs`, once the register holds an `R-n`). Rule: publishing a
quality never bumps the PRD baseline; `/architect` reports the changed `NFR-n` ids; the backlog
owner reconciles them through `/update-backlog` Phase 0 → reconcile mode (architecture reconcile)
(#531): it reads a reviewed architecture only (`**Status:** reviewed` in the header; a draft is
not a source), records the architecture's digest and re-checks it before the install, and writes
one `D-n` of kind `scope` (bumping `Current`, `update-backlog.md` → Phase 6, **Register:**
bullet). A Task protected by its row keeps an inactive `NFR-n` / `AD-n` trace as history; a
`delta-linked` Task carries the successor. The legacy retirement is written there too: the PRD §6
row becomes `superseded by NFR-m per D-k` through an approved `scope` `D-n`. Producer #511,
consumer #531 (§9).

## 8. Discovery handoff

A technical constraint or a quality stated in a source ("must run on the client's Azure", "99.9 %
uptime") is never asked about and never classified by `/discover`: it is quoted under `## Handoff notes for /architect` in `docs/discovery.md` — the statement and where it stands, nothing more:

```markdown
## Handoff notes for /architect

- "<verbatim statement>" — <file>:<line|row>
```

`/architect` reads them and decides what each one is (a constraint on the stack, a quality,
nothing). Business promises and legal duties stay `BR-n` with their source and no number.

## 9. Enforcement

| Rule | Checked today by | Added by |
|---|---|---|
| §5 `Traces:` grammar on new `R-n` (`FL-n.Ak` / `FL-n` / `BR-n`, targets defined and active) | `prd-rubric.md` P3 / P6 · `prd-template.md` §5 | #512 (PRD template, PRD rubric) |
| §5 reverse rule, new shape only | `prd-rubric.md` P3 · DoR (`coverage.md` §4) | #512 (PRD rubric, DoR) |
| §5 typed `R-n` → flow / rule edges for `--impact` | `backlog-check.mjs` `requirementEdges`, `impactOf` (`--impact`) | #510 |
| §6 aggregate: every critical activity traced by a CORE or MUST Task | `backlog-check.mjs` `checkBacklog` | — |
| §6 aggregate: every active `R-n` / `NFR-n` traced by a Task or outside row | `backlog-check.mjs` `checkBacklog`, when the register holds an `R-n` | — |
| §6 the same-story pair | `backlog-rubric.md` Trace contract | #515 (backlog rubric, downstream texts) |
| §7 one definition: an architecture `NFR-n` shadowed by a PRD row | `backlog-check.mjs` `loadInventory` — the collision is a `checkBacklog` error; `prime-ba.mjs` `extractRegister` prints it as a problem | #510 (collision diagnostic) |
| §7 one sequence across both files | `backlog-check.mjs` `nfrReservations`, `nextIds` (`--next-ids` allocates the next number); a skipped number: `architecture-rubric.md` A10 | #510 (cross-file allocator) |
| §7 the map cites, never defines | `backlog-check.mjs` `loadInventory` — a map row defines nothing, a map id defined in neither home is an error; an active `NFR-n` missing from the map: `architecture-rubric.md` A4 | #510 |
| §7 BA priming reads qualities from both homes | `prime-ba.mjs` `extractRegister` | #510 |
| §7 the `## Qualities` section and its writer, the re-run hazard, the reported `NFR-n` ids | `architecture-rubric.md` A10 · `architect.md` Phase 1b / 4 / 7 / 10 | #511 (qualities step, template sections) |
| §7 legacy-row retirement hand-off | `architect.md` Phase 1b and Phase 10 (producer) · `update-backlog.md` Phase 0 (consumer) | #511 (producer), #531 (consumer) |
| §7 backlog handoff reconciled | `backlog-drift.mjs` `arch` · `update-backlog.md` Phase 0 | #531 |
| §7 history: a row-protected Task keeps an inactive `NFR-n` / `AD-n` trace | `backlog-check.mjs` `checkBacklog` | #531 |
| §7 draft architecture defines nothing | `backlog-check.mjs` `ARCHITECTURE_DRAFT`, `loadInventory` | — |
| §4 new PRD template sections | `prd-template.md` · `prd-contract-test.sh` cases 24–25 | #512 |
| §8 handoff section written by `/discover`, read by `/architect` | `discovery-template.md` · `discover.md` Phases 0 / 2 / Import (writer) · `architect.md` Phase 0, `architecture-rubric.md` A8 / A10 (reader) | #512 (writer), #511 (reader) |
| the split of the PRD and architecture rules, offline | nobody | #516 (offline split test) |

## 10. Example projects

Two example projects, paths in the starter repository (`mrozmk/AI_Coding_Starter`; not shipped to
downstream projects — `.claude/team/manifest.txt` and the sync playbook exclude
`.claude/lib/tests/**`):

- `.claude/lib/tests/fixtures/prd-contract/legacy/` — a bakery's pickup pre-orders in the legacy
  shape: `G-1`, the stakeholder map, `R-n … Traces: G-1 · Flow: FL-n`, nine §6 rows (three active,
  six `N/A`), an architecture mapping the PRD §6 ids.
- `.claude/lib/tests/fixtures/prd-contract/new/` — the same product in the new shape: no `G-n`,
  `R-n` tracing `FL-n.Ak`, `FL-n` and `BR-n` (one on a rule with no flow), §6 a pointer, the same
  nine `NFR-n` under `## Qualities` of a reviewed architecture, the map citing them, a handoff note.

Both carry the same brief, discovery flows and backlog; both pass
`node .claude/lib/backlog-check.mjs --root <example>`. Copy an example to a scratch directory
before running a command on it; `prd-contract-test.sh` pins the facts it asserts.
