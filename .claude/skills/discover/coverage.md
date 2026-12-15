# Coverage — what `/discover` must know before it writes

The coverage table is the control loop of `/discover`: eight categories, each *Clear*, *Partial*,
*Missing* or *Deferred*. Questions are asked to move a category, never to be thorough; the loop
stops when no **critical** category is *Missing*. Completeness is **this table**, never a numeric
score — a percentage hides which category is the hole.

Ported from spec-kit `/clarify` (coverage taxonomy, ≤5 questions, Recommended option, write-back)
and the discovery method of the BMAD PRD rubric, the pm-skills red team and Kiro specs.

---

## 1. The eight categories

Critical categories are marked ★ — the Definition of Ready (section 4) refuses a PRD while any of
them is *Missing*.

| # | Category | Clear | Partial | Missing | Produces |
|---|---|---|---|---|---|
| 1 ★ | Functional scope & behaviour | every in-scope capability names the flow it serves and the must-work scenario is walked end to end | capabilities listed but a flow has gaps or the scenario is implied | no agreed in-scope list or no must-work scenario | PRD §4 Scope, `R-n`, `FL-n`, Release intent, PRD §11 |
| 2 ★ | Domain & data model | main entities, identities and the source of truth for each are known | entities named but identity or ownership unclear for at least one | entities not identified | discovery Entities, `BR-n` |
| 3 | Interaction & UX flow (incl. error / empty / loading) | each `FL-n` has actor, trigger, steps and what the user sees on error, empty and waiting states, and each feeding design's screens mapped (`## Designs`) | happy path known, failure/empty states not | no flow drawn | `FL-n`, `FL-n.Ak` |
| 4 ★ | Integrations (business half) | every external system named with the business exchange, the flow step and what the user sees when it fails | systems named, failure behaviour not | an external system is implied but not identified | `R-n` (unwanted), discovery Entities, `BR-n` (protocol, auth, limits and SLA are `/architect`'s) |
| 5 | Edge cases & failure handling | the known exceptions and overrides are listed with their handling | exceptions named without handling | nobody has asked "what goes wrong" | `BR-n`, `R-n` (IF…THEN) |
| 6 | Scope boundary & business constraints | non-goals each with a reason; every promise or legal duty a source states is a `BR-n` with its source; every technical constraint or quality a source states is quoted under the handoff notes | a non-goal without a reason, or a stated duty not yet a `BR-n` | no NOT list | PRD §4 non-goals, `BR-n`, `## Handoff notes for /architect` |
| 7 | Terminology | every domain term has one definition and the synonyms to avoid | terms used consistently but undefined | the same thing has two names in the material | discovery Glossary |
| 8 | Misc / placeholders & vague adjectives | no TBD, TODO, "etc.", or unmeasured adjective ("robust", "intuitive", "scalable") left in a requirement | a few remain, each tracked as `Q-n` | requirements are mostly adjectives | `Q-n`, rewritten `R-n` |

*Deferred* is a legitimate fourth status: the category is consciously left for later, by a named
owner, with the reason on the row — never used for a critical category in slice 1.

Qualities are `/architect`'s (`.claude/skills/discover/prd-contract.md` §7); measurable goals, stakeholders, time, budget and
priority are not discovery's (Operator decisions 2026-12-06).

---

## 2. Asking rules

1. **Derive first.** Read `.agents/sources/`, the repo, existing `docs/PRD.md` / `docs/discovery.md`
   before asking anything. An answer that is on disk is written into the artifact and the question
   is never shown.
2. **Ask only when the answer changes an artifact.** If both plausible answers lead to the same
   PRD and discovery text, do not ask — assume, and log an `A-n` (section 3).
3. **Rank by Impact × Uncertainty.** Impact = how much of the artifact (or which critical category)
   the answer moves; Uncertainty = how far apart the plausible answers are. Highest product first;
   ties go to the critical category.
4. **≤5 questions per round.** One `AskUserQuestion` call holds at most 4 questions, so a round
   is at most two calls (4 + 1); never a third. Bundle only independent questions in one call —
   if an answer would change how a later question is phrased, the later one waits for the next
   round.
5. **Each question has one shape:**
   - a full sentence (not a label),
   - one line of **why it matters** (which category/artifact it moves),
   - a **Recommended** option *first* — the asker's own best guess with its reason — then 2–5
     options; or, for a short free answer, a **Suggested** value the user can accept as-is.
   The user replying "yes" / "ok" accepts the Recommended option.
6. **One disambiguation, free of charge.** An ambiguous reply gets one follow-up in the same round
   that does not count towards the five. A second ambiguity becomes a `Q-n`.
7. **Write-back is immediate**, in two places, before the next round:
   - the log: `- Q: <question> → A: <answer>` under `## Clarifications` / `### Session YYYY-MM-DD`
     in `docs/discovery.md`;
   - the target section: apply the answer to the section the question feeds (`→ feeds:` in
     `.claude/skills/discover/question-bank.md`), **replacing** any text it contradicts — never
     leave both versions.
8. **Stop conditions.** A round is the last when: no critical category is *Missing*, **or** the
   user says they are done. Remaining gaps become owned `Q-n` (blocking or not) or `A-n`, never
   silent.
9. **Never re-ask a product choice the user already made.** The bank is for gaps, not for second
   opinions.

---

## 3. Assumptions log

Anything not asked and not derivable is written down, never carried in the head:

```
- **A-n** — <assumption, one sentence> · confidence H/M/L · owner product owner · validate by <date | event>
```

- `confidence` — H: the sources imply it; M: a reasonable default; L: a guess that should be
  tested before slice 1 ships.
- `owner` — the product owner — the person running `/discover` owns every open item.
- `validate by` — a date or an event ("first user interview", "load test of the import").

Every `A-n` is listed in the PRD's Assumptions index (`prd-template.md` §14) by id
only — `docs/discovery.md` holds the text.

---

## 4. Definition of Ready for PRD

A **gate**, not a checklist to tick optimistically: `/discover` does not write `docs/PRD.md` while
any item is open. An item that cannot be satisfied gets either another question round or an owned
`Q-n` with an explicit line `accepted as open by product owner` — that line is what lets the item
count as satisfied for slice 1.

A run after the PRD exists (`/discover --fault-lines`) that leaves an open blocking `Q-n` not
accepted by the product owner (a `not asked — outside discovery` one excepted, §5 item 6)
unticks the last item and adds under it, once per `Q-n`,
`reopened by Q-n (fault-line run YYYY-MM-DD) — needs the product owner's decision`; an existing
line for that `Q-n` stays, its owner set to the product owner. Every run that writes
this list — a full run's Phase 5 too — removes a `reopened by` line once its `Q-n` is closed,
accepted, no longer `blocks slice 1: yes` or reported `not asked — outside discovery` (a DoR
annotation, not an id line — the `Q-n` itself stays as it is), and ticks the
item again only when its predicate holds and no such line remains.

- [ ] Problem, the roles acting in the flows and today's alternative are stated (category 1).
- [ ] A NOT list — non-goals, each with a one-line rationale (category 6).
- [ ] The key journey is drawn as a to-be `FL-n` with backbone activities `FL-n.Ak`, `**Critical:**
      yes` on at least one flow, and the business rules it depends on as `BR-n` (categories 1, 3).
- [ ] Every active activity of a critical flow has at least one drafted requirement — checked for a
      new-shape PRD only (contract §5 reverse rule).
- [ ] Glossary consistent — one name per concept, synonyms listed as avoided (category 7).
- [ ] Entity sketch with a source of truth per entity (category 2).
- [ ] Every promise or legal duty a source states is a `BR-n` with its source; compliance flags
      resolved or an owned `Q-n` (categories 4, 6).
- [ ] Every technical constraint or quality a source states is quoted under
      `## Handoff notes for /architect` (category 6).
- [ ] Every design is classified; every element or action of a feeding design maps to a flow step,
      a requirement, a non-goal or a `Q-n`; every requirement with UI names its screen (`Design:`)
      or is listed under `### Requirements with UI and no screen` — a product with no UI, or one
      continuing without a design, says so in one line (category 3).
- [ ] No critical category (★) is *Missing*.
- [ ] Every open question is an owned `Q-n` (owner product owner), and none blocks slice 1 unless
      `accepted as open by product owner` — a legacy `Q-n` reported `not asked — outside
      discovery` (§5 item 6) does not count here.

The ticked copy of this list lives at the end of `docs/discovery.md` (`## Definition of Ready`);
`prd-rubric.md` treats an unticked item as a `blocker`.

---

## 5. Walkthrough

Internal checks, not questions (`/discover` Phase 3, and alone under `/discover --fault-lines`):
the run looks for the real gaps and conflicts in the material and settles each from a source or a
deciding record, or writes it as a `Q-n`. The check names live in
`.claude/skills/discover/question-bank.md` → Walkthrough; these are its rules.

1. **Inputs.** A full run reads the working state of Phases 0–2 — the non-goals list, the flow
   drafts, `BR-n`, the drafted `R-n`, the handoff notes, imported rows and the user's
   corrections. `--fault-lines` reads `docs/PRD.md`, `docs/discovery.md` and the active `AD-n`
   of a published `docs/architecture.md` — never a superseded or withdrawn id; a PRD without ids
   (one `/setup:map-codebase` reconstructed) gives quoted lines.
2. **The four checks.**
   1. **Critical-flow steps** — every active activity of a critical flow has a drafted requirement
      (contract §5: active ids only; the reverse check is skipped in a PRD with a `G-n`
      definition), and its error, empty or waiting path where the material makes one applicable —
      an inapplicable state is never a gap.
   2. **Competing rules** — two `BR-n` / `R-n` that give different outcomes for one case.
   3. **Missing branches** — an exception in a flow's `Exceptions:` line, or an entity lifecycle
      state, that no `BR-n`, `R-n` or flow handles.
   4. **Source conflicts** — two sources (or a source and the conversation, or a source and a
      deciding record) that state different things. **Routed by subject first:** a conflict about
      a quality or a technical constraint (two uptime targets, two hosting statements) is never
      asked — both statements are quoted, each with its location, under
      `## Handoff notes for /architect`; a `Q-n` is written only for a distinct business
      consequence the sources raise. The same routing applies in Phase 0 intake and Import mode.
3. **Settle from a source or a deciding record.** A finding a source or a deciding record settles
   is written from it, citing it (file + id, or `file:line`) — in a full run; under
   `--fault-lines` it is listed in the report only. Records: an explicit in/out
   statement anywhere in `docs/PRD.md` (§4 scope lines, an active register id, a `D-n`, or a
   plain sentence elsewhere, cited by line); in `docs/discovery.md` active `BR-n`,
   `## Clarifications` lines and closed `Q-n`; the active `AD-n` of a published
   `docs/architecture.md` (an `AD-n` pointer in memory counts only through that current row);
   `.agents/memory/decisions.md`; the effective source set (`/discover` Phase 0 step 2) and, in a
   full run, the accepted `--import` rows (cite `<path>:<row>`, or the extract's row id) and an
   explicit in/out statement the user made in this session — the opening idea or an answer,
   cited verbatim with where it was said (a pre-filled derivation is not a statement); an
   **Approved** spec's `Assumed in scope despite the non-goal "<bullet>" (decided by <who>)` line,
   for that exact feature only. A later record that explicitly supersedes an earlier one wins; a
   record the project marks retired or replaced (a status note naming its replacement source)
   decides nothing — the named replacement does.
   Superseded or withdrawn ids, a draft architecture and any other spec content decide nothing;
   an inferred statement — hedged ("appears to", "likely") or describing what the code does, as
   a reconstructed PRD does — can raise a finding, never settle one. Two records that
   disagree decide nothing — keep one `Q-n` quoting both (a quality or technical disagreement is
   routed per item 2.4). An open `Q-n` of any kind asking the
   same decision for the same scope and horizon is not a new finding: no second id, its id and
   provenance stay. Settled findings are reported, never written as `Q-n`.
4. **A `Q-n` quotes its basis.** Every finding nothing settles becomes a `Q-n` (line shape:
   `discovery-template.md` → Open questions) that quotes what raised it — the step and the
   sources searched for a gap, both quotes with their locations for a conflict. A scope question
   ("in or out?") is written only when the material itself leaves the point open: a source names a
   capability, user or platform without placing it, or two sources disagree on scope. Nothing is
   drafted that no source raises. Every new `Q-n` is owned `product owner`.
5. **Owner normalisation.** At the start of every run (full, update, `--fault-lines`) every
   still-open `Q-n` is re-owned `product owner` before ranking, and its PRD §13 row and any
   `reopened by` DoR line are synced by id; closed `Q-n` keep their historical owner, and a
   still-open blocker needs `accepted as open by product owner`. This is bookkeeping over every
   open `Q-n`, separate from choosing what to ask.
6. **Who is asked.** The open `Q-n` — the new ones and the earlier ones still open — are asked in
   the session's question rounds under §2 (≤5 per round, `/discover` Phase 3 and the mode's
   step 4 say which), ranked with the other questions; on an update run only those
   `coverage.md` §6 admits; none when the user has said done (§2
   item 8). Leftovers stay open. The Phase 5 DoR round may ask a blocking one. First every earlier
   `Q-n` still open — a legacy `Fault line (<lens>)` one too — is rechecked against the current
   deciding records (item 3) and closed by item 8 when one decides it. Never put into a round:
   - a `Q-n` carrying ` · decided in session …` — it is already answered: a full run writes the
     parked answer to its target and then closes it ` → answered in session <the parked date>`;
   - a legacy `Q-n` whose subject is no longer discovery's (source precedence, a goal or metric, a
     stakeholder, a quality, hosting) — it stays open, re-owned per item 5 and otherwise
     untouched, does not count against the DoR's last item (§4), and is listed in the report as
     `not asked — outside discovery`;
   - an open `Q-n` §6 does not admit on this run — it stays open and is named in the printout and
     the report (`open — no new material since run <n>`);
   - a history `Q-n` (a line carrying `ref hq-…`) outside `--fault-lines` — a full run lists it
     `open — history question: /discover --fault-lines asks it` and still finalizes a parked
     history answer like any parked answer.
7. **`blocks slice 1`.** `yes` only when, without a decision, the slice 1 already agreed cannot
   be defined, delivered or verified. An optional extension is `no` even when one of its answers
   would touch the critical flow.
8. **Closing.** A full run writes the answer to its target section (§2 item 7) and closes the
   `Q-n` with ` → answered in session YYYY-MM-DD`, or ` → D-n` when a register id moves; a "yes"
   to the Recommended option is written out as that option, never as "Recommended accepted".
   An earlier `Q-n` a deciding record decides **and** whose target section already records the
   outcome closes ` → resolved by <file id | file:line>`; when applying the record would exceed
   the mode's write set, it stays open with the record cited in the report. Under
   `--fault-lines` the run writes only `Q-n`, `## Clarifications` and PRD §13: an answer that
   would change any other section leaves the `Q-n` open with
   ` · decided in session YYYY-MM-DD: <answer> — a full /discover run writes it`, and the next
   full run writes the change (register rules, a `D-n` when a register id moves) and closes it;
   a repeated `--fault-lines` run keeps that parked item. A technical or quality conflict a
   `--fault-lines` run finds is **not written** there: its report lists both quotes with their
   locations under `handoff conflicts — a full /discover run writes them`, and the next full run,
   which re-reads the sources, writes them under `## Handoff notes for /architect`. A project
   with a backlog reconciles a closed decision with `/update-backlog`, as that run's report says.
   PRD §13 follows `docs/discovery.md` by id for every `Q-n` a run touches: a closed one leaves
   it, an open one's row carries its current owner and `blocks slice 1`.
   A client answer to a history `Q-n` is recorded only by
   `node .claude/lib/history-distil.mjs answer` — its closing or parking, its Clarifications row and its PRD §13 row
   (`.agents/reference/tracker-history.md` → Answers). An answer to an already-shown, still-open
   history `Q-n` is recorded without re-asking it — the one exception to §6 item 8 — and an answer
   that would change another section is routed `intent` (parked).

---

## 6. Question eligibility

One gate in front of every question `/discover` can show, applied after §2's derive-first rule and
before §2's ranking. §2 is unchanged; `/architect` keeps §2 alone.

1. **Scope.** Every question `/discover` can show: the Phase 0 design question and
   provisional-acceptance question (`/discover` Phase 0 step 7), the Phase 1–2 rounds, the
   Phase 3–4 rounds (walkthrough `Q-n` and the clarify loop), the Phase 4a source-coverage round
   (item 13), the Phase 5 DoR round, the Phase 6
   critic-fix question and the rethink stop, the Phase 7 Codex-fix question, Import mode and
   `--fault-lines` step 4.
2. **Search space.** Everything `/discover` already treats as material: the effective source set
   (`/discover` Phase 0 step 2), every `--import` path, the deciding records of §5 item 3, and this
   session's conversation — the opening idea and every answer, on equal footing with files.
3. **Basis.** A candidate question is shown only with a basis:
   - **gap** — nothing in the search space answers it; the basis names what was searched;
   - **conflict** — two statements disagree; the basis quotes both with their locations (a
     quality or technical conflict stays routed to `## Handoff notes for /architect`, §5
     item 2.4 — never a question);
   - on an **update run** the gap or conflict must also be new: it comes from a source the run
     delta lists as added or changed, or it is a contradiction — between such a source and a
     record, or between two active deciding records (§5 item 3, e.g. a newly published `AD-n`
     against a recorded answer) — that no existing `Q-n` (open or closed, same decision and scope,
     §5 item 3) and no round-record line already carries. The question quotes the recorded answer
     it touches.
4. **Without a basis** a candidate is not shown: something in the search space answers it → the
   answer is written as a fact with its source — `<file>:<line|row>`, `opening idea: "<verbatim>"`
   or `session <YYYY-MM-DD> (run <n>): "<verbatim answer>"` (never the argument's hash); both
   plausible answers give the same artifact → an `A-n` (§2 item 2). A Recommended option is the
   asker's best guess for a gap, never a value the search space states.
5. **Q0 is printed, never asked.** The derived project type is printed with its evidence (the
   `/discover` Phase 0 printout); evidence that splits between two types opens both packs,
   dominant first. With no material at all the printout says `Q0: pending — no material yet` and
   the type is printed once the first Tier 0 answer allows it, citing that answer.
6. **Which records count as existing.** The `Q-n` and round-record lines present at intake
   (`/discover` Phase 0, before any write of this run). A contradiction first detected in this run
   (by Phases 0–3 — e.g. a new `AD-n` against a recorded answer with every source sha unchanged) is
   admitted once, under the single `Q-n` Phase 3 writes for it; on the next identical run that
   `Q-n` is an existing record and is not shown again.
7. **A new record against a recorded answer.** The newness test is on the pair of statements: a
   new deciding record (e.g. an `AD-n` published since the last run) that contradicts an answer
   recorded by a `- Q:` line, a `Derived:` line or a section is admitted once when no `Q-n` and no
   round-record line already quotes that pair, quoting both, whatever the source shas. Item 8
   governs only source-driven re-asks, never this case.
8. **Re-showing a recorded question** (any mode, `--fault-lines` included): only an **answered**
   one, and only when, against the shas its line records, a source was added or changed **and** the
   new content contradicts the recorded answer (a conflict quoting both). An edit elsewhere in the
   same file, or a new source on another subject, never re-opens it; a new source that contradicts
   the answer may, though the first search could not name it. An unanswered one is
   never re-shown by a source change: a changed or added source that now answers it → the answer is
   written as a fact with its source and its `Q-n` closes ` → resolved by <file:line>`; otherwise
   it stays open (`--fault-lines` still admits a `Q-n` never shown, with its stored basis).
9. **No run record** (`run-delta: no run record` — a discovery written before the run record, or a
   project with only `docs/PRD.md`): the artifacts are the record — filled sections are *Clear by
   record*, and a missing sha baseline is never read as new material: a question only for a gap or
   for a conflict between a source and a recorded answer.
10. **No new material** (`run-delta: no new material`) and no new contradiction (item 7): the gate
    admits nothing — no Phase 1–4 round, no DoR round (except item 11's re-admission after a
    stopped run, in its Tier 0 or DoR round), no Phase 6–7 fix question; `--fault-lines` still admits an open `Q-n` never
    shown, with its stored basis (item 8); other open `Q-n` stay
    open and the printout and the report name them (`open — no new material since run <n>`).
11. **After a stopped run** (`last-outcome: PRD not written — DoR` or `PRD not written — G1`): the
    round that stopped it re-admits the questions that stopped it, once per run, each quoting its
    earlier presentation — after a DoR stop the DoR round re-admits the blocking `Q-n` (the PRD can
    be written no other way; `--fault-lines` needs a PRD); after a G1 stop the Tier 0 round
    re-admits the unanswered *problem* and *must-work scenario* questions (Gate G1 can pass no
    other way), and the run delta compares the sources with the last run before the G1 stop, so
    material the stopped run never reached past Phase 1 is still new; nothing else is re-admitted.
12. **Round record.** Every shown question and every new derivation is logged in the run's session
    block; the line shapes are `.claude/skills/discover/discovery-template.md` → Clarifications.
13. **Source coverage.** A `/discover` Phase 4a question's basis is the quote with its location
    (`source coverage — "<quote>" <path>:<loc>@<sha12>`), after searching the drafted PRD and
    discovery and the item 2 search space. It is *new* when the record (`docs/discovery.md` →
    `## Source coverage`) holds no statement with that key for that file, and a pass the record
    has not marked `ok` for that file found it — a file never read at that sha12, or the second
    extraction of a file whose read line says `second pending`. A statement the record already
    disposes of for that file is an existing record and is never shown again; the same quote from
    another file, or an overlapping one, goes to the judge (`/discover` Phase 4a step 8). Item 10
    does not hold back a file the record never read at its sha12 — a project's first coverage
    run, or a transcript behind a `**Coverage:** full` note. A technical constraint or a quality is
    quoted under `## Handoff notes for /architect`, never asked (§5 item 2.4).
