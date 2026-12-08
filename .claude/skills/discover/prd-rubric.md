# PRD rubric — what `@start-critic` grades `docs/PRD.md` + `docs/discovery.md` against

Every rule has an id; a critic finding cites one (`rule: "P4"`), and a finding that cites nothing
is taste and gets dropped. The rubric judges the **artifact**: is it decision-ready, honest and
usable downstream? It never re-litigates a product choice the user made — a choice is out of
bounds unless it contradicts another stated requirement (then the contradiction is the finding,
cited as B3).

Dimensions P1–P7 are the BMAD PRD rubric in our own words, P8 is approval honesty for the scope
register; B1–B5 are the Kiro / spec-kit requirement-bug classes; I1–I4 are id hygiene for the
umbrella D5 scheme and the register's change log; C1 checks the round record; S1 checks the screens.

Every rule reads the PRD per element (`.claude/skills/discover/prd-contract.md` §2): a legacy
element (`G-n` line, `Traces: G-n`, `Flow:` / `Rule:`, a §6 `NFR-n` row, a stakeholder map, an
appetite line, §9/§10 prose) is valid as written and is not graded by P- or B-rules.

**Current vs history.** A register id (`R`; legacy `G` `NFR`) marked `(superseded by …)` / `(withdrawn…)`
right after its dash, or with that state in its `Status` cell, is **history** — and so are the
legacy forms the checker still reads: a bare `(withdrawn)` on a list line outside its quoted
`Quote:` text, and `(withdrawn)` in a row of a table without a `Status` column. P- and B-rules judge
the **active** scope only; history is checked by the I-rules (identity, provenance, change log). A
superseded line differing from its successor is the recorded change, not a B3 inconsistency.
**Register-specific checks** (`per D-k`, `Added:`, `Pre-register ids`, `Current` arithmetic, P8)
apply only when the PRD carries a `**Baseline:**` header — a legacy PRD before adoption gets none
of them. Each dimension is rated
**strong / thin / broken**; only *thin* and *broken* produce findings.

Sources: the BMAD PRD rubric, GitHub spec-kit `/clarify` and Kiro specs.

---

## P — the seven dimensions

### P1 Decision-readiness

Could an engineer and a product owner start the first slice from this PRD without a meeting?

- **strong** — scope, the critical flow and the first slice's intent are all present; the open
  questions are owned and none blocks slice 1.
- **thin** — one of those is implied rather than stated; a reader would need to ask one question.
- **broken** — the PRD describes a wish, not a decision: no slice 1, no critical flow, or an
  unowned blocking question.

### P2 Substance over theater

Does every section carry information that changes a decision, or is it there to look complete?

- **strong** — personas say what the user does and needs today; the summary says what the product
  is, not what it believes in.
- **thin** — one section is padding (a persona with a name and a stock photo's worth of detail,
  a vision statement with no consequence).
- **broken** — *persona theater* or *vision theater* dominate: most of §3 is text that could be
  deleted without changing the backlog.

### P3 Requirements, flows and scope tell one story

Do the requirements, the flows they serve and the scope tell one story?

- **strong** — every active `R-n` whose `Traces:` names a `FL-` or `BR-` id has only defined,
  active targets (in a mixed PRD too); a line tracing only `G-n`, or carrying `Flow:` / `Rule:`,
  is a legacy line valid as written; every in-scope capability serves a flow (`— serves FL-n`),
  except a preserved legacy `— traces G-n` line; and — only in a PRD with no `G-n` definition in
  any state — every active activity of a critical flow is traced by an active `R-n` (the reverse
  rule; the presence of a goal disables that one check and nothing else).
- **thin** — a requirement or a capability is orphaned (it serves no flow or rule), a trace target
  is undefined or withdrawn, or a critical activity has no requirement where the reverse rule
  applies.
- **broken** — "a backlog with headings": a flat list of features with no flow behind them; the
  flows and the scope could belong to different products.

### P4 Slice 1 boundary clarity

Be unforgiving here. Is the slice 1 boundary unambiguous?

- **strong** — §11 and Release intent name the critical flow, and the in-scope and non-goal lists
  do not overlap. A preserved legacy §11 / Release intent naming `G-n` is accepted as written.
- **thin** — one of §11 and Release intent names no flow, or an item sits on both lists.
- **broken** — no critical flow, or "done" is undefined.

### P5 Scope honesty

Does the PRD admit what it does not know and will not do?

- **strong** — non-goals each carry a rationale; assumptions are logged with confidence. A finding
  names the specific unresolved decision or unsupported assumption in the material; empty §13 /
  §14 are honest when none can be cited.
- **thin** — non-goals present but unexplained, or assumptions hidden in requirement text ("users
  will have a stable connection").
- **broken** — no NOT list, or a specific unresolved decision the material raises is neither a
  `Q-n` nor an `A-n` (a quality or technical point quoted under
  `## Handoff notes for /architect` is `/architect`'s, not an unresolved discovery decision).
- **provenance** — an import-mode register id missing `Source:` or `Quote:` (for a legacy §6 row
  only: its `Source` cell `<file>:<row> · "<quote>"`) is a finding per id. No percentage thresholds.

### P6 Downstream usability

Can `/architect`, `/setup:create-backlog` and `/qa-verify` consume it mechanically?

- **strong** — stable ids on every requirement and rule; the glossary's terms are the ones the
  requirements use; every active `R-n` carries `Traces:` per the contract §5; `FL-n.Ak` activities
  exist for the critical flow.
- **thin** — one id prefix missing, a trace absent, or a `Traces:` target undefined or withdrawn; a
  glossary term unused or a used term undefined.
- **broken** — requirements without ids, or ids without the D5 definition syntax.

### P7 Shape fit

Is the PRD the right size and shape for the product?

- **strong** — depth follows complexity; a CLI tool's PRD is short, a platform's is long; sections
  that do not apply say so in one line.
- **thin** — a section is bloated relative to its stakes or truncated relative to them.
- **broken** — the template was filled mechanically (every section the same length regardless of
  relevance) or sections were dropped without a line saying why.

### P8 Approval honesty

Does the register say truthfully who agreed to what?

- **strong** — the header's `**Approved by:**` and every `D-n`'s `**Approval:**` match: an approver
  and a date wherever approval is claimed, `proposed` everywhere else.
- **thin** — `Approved by: proposed` in the header while a `D-n` claims `approved by …`. (An
  approved baseline followed by `proposed` decisions is the normal state after an update — not a
  finding.)
- **broken** — approval claimed with no approver named.

Generation and a critic's `ship` are never approval. How long a `D-n` has stayed `proposed` is
reported, never graded.

---

## B — requirement-bug checks

Sweep every **active** `R-n` and `BR-n` (history: see Current vs history; legacy `G-n` and PRD §6
rows are history-like for grading — not swept). B1–B5 judge
the normalised requirement sentence only — the verbatim `Quote:` / quoted `Source` text is the
owner's original wording and is never a B-finding.

- **B1 Wrong level of detail** — a requirement prescribes implementation ("store in Postgres",
  "use a modal") or is so abstract it cannot fail ("the system shall handle orders").
- **B2 Ambiguity** — two competent readers would implement it differently. Two plausible readings
  → finding, with both readings in `evidence`.
- **B3 Inconsistency** — two statements cannot both be true (a capability vs a non-goal, a rule vs a
  flow, a PRD sentence vs a discovery answer, a user choice vs another stated requirement).
- **B4 Incompleteness** — a flow step, actor, failure branch or state the requirements imply but
  never specify; an EARS sentence missing its trigger/response.
- **B5 Vague adjectives and placeholders** — "fast", "robust", "intuitive", "scalable",
  "user-friendly", "etc.", "TBD", "TODO" in any requirement line.

---

## I — id hygiene (umbrella D5)

- **I1 Duplicate id** — the same id defined twice in one or both files.
- **I2 Id without definition** — an id referenced (`Traces: FL-4.A2`, `Rests on A-2`) that no line
  defines in the D5 syntax.
- **I3 Renumbered or misused withdrawal** — ids out of sequence in a way that suggests
  renumbering, a `(withdrawn)` id still traced by a live requirement, or a withdrawn id's line
  deleted instead of kept. Register states count only in their position (right after the
  `**ID** — ` prefix, or the `Status` cell). Also: a register state marker without `per D-k` on an
  id that is not in `**Pre-register ids:**`; a superseded id whose successor is undefined; an id
  superseded by itself.
- **I4 Change-log integrity** — an id with `Added:` later than the baseline and no `D-n` naming it
  in `**Affects:**`; a register id with no `Added:` that is not listed in `**Pre-register ids:**` (a
  new id added without a decision); a `D-n` whose `Affects` names an unknown id; `**Current:**` ≠
  `v1.<number of D-n of kind scope>`.

---

## C — clarification checks

- **C1 Asked though the material states it** — a `- Q:` line in the session block of the run under
  review (`### Session YYYY-MM-DD (run <n>)` in `docs/discovery.md` → `## Clarifications`; `<n>` is
  the run number you are given — the run's own `**Runs:**` line is appended after the reviews, so
  it is not there yet; no such block → nothing to grade) whose answer a `SOURCES` file states, or
  the opening idea states (the `OPENING IDEA` input — a file holding the argument verbatim, or
  `(none)`), and whose basis is
  not a conflict naming that statement, nor `source coverage — "<quote>"` quoting that very
  statement (a Phase 4a question about a quote is its own basis). Fix: append ` · source states it: <cite>` to the line, and
  when the answer given differs from the stated one, a `Q-n` quoting both. A line already carrying
  ` · source states it:` is the recorded disposition, never a finding again. Lines of earlier runs'
  blocks are not graded.

---

## S — screen checks

- **S1 A visible action produced nothing** — an element or action of a feeding design (a
  `## Designs` row in `docs/discovery.md` with status `target`, or `current` for an extension's
  as-is) that `### Screen actions` lacks, or maps to nothing (no `FL-n.Ak`, `R-n`, non-goal or
  `Q-n`). Judge it from the `MOCKUPS` input: look at each image and render shot, read each HTML
  file whole. A remote screen without a capture in `MOCKUPS` is never graded (the run reports it
  `not independently reviewable`). No designs, or no feeding design → nothing to grade. Fix: a
  `### Screen actions` row mapping the element, with the flow step, requirement, non-goal or `Q-n`
  it needs.

---

## Severity mapping

| Condition | severity | kind |
|---|---|---|
| a Definition of Ready item unticked in `docs/discovery.md`, or ticked but visibly unmet | `blocker` | `patchable` (ask / log) |
| a P-dimension rated **broken** | `major` | `fundamental` when the fix is a rewrite of the section's approach (P3, P7), else `patchable` |
| a B-finding on an `R-n` of the critical flow | `major` | `patchable` |
| a P-dimension rated **thin** | `minor` (`major` if two or more dimensions are thin) | `patchable` |
| a B-finding elsewhere, any I-finding | `minor` (I1/I2 `major` — they break `backlog-check`) | `patchable` |
| I3 undefined or self successor, I4 `Affects` naming an unknown id | `major` | `patchable` |
| P5 missing provenance on an import-mode id | `minor` (`major` on the critical flow) | `patchable` |
| C1 — a logged question the material answers | `minor` | `patchable` (append ` · source states it: <cite>`; a differing answer → a `Q-n` quoting both) |
| S1 — a visible action of a feeding design maps to nothing | `major` on a screen of the critical flow, else `minor` | `patchable` |

Verdict: `ship` = no blocker and no major; `revise` = at least one patchable blocker/major;
`rethink` = any `fundamental` finding — `rethink` wins over `revise`. A clean PRD gets `ship` with
an empty list; never manufacture findings to look thorough.
