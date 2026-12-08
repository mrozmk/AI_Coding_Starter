# Question bank — what `/discover` may ask

This is a **bank, not a script**. `.claude/skills/discover/coverage.md` decides which questions are
asked, in which order and how many per round; this file only holds the questions and what each
answer feeds. Before asking anything from here: derive the answer from `.agents/sources/`, the repo
and existing `docs/` first — **never ask a question whose answer is already on disk**. A question
that is skipped because the answer was derived still fills its target section; a question that is
skipped because nobody can answer it becomes an `A-n` (assumption) or `Q-n` (open question) in
`docs/discovery.md`.

Every question line ends with `→ feeds: <artifact section / id prefix>` so the asker knows which
artifact goes unfilled if the question is skipped. Each question, when asked, is phrased as a full
sentence with a one-line "why it matters" and a **Recommended** option first (`coverage.md` →
Asking rules), and only when `coverage.md` §6 admits it.

Condensed from the discovery method of GitHub spec-kit `/clarify` and Kiro EARS requirements.

The bank holds business questions only: qualities, hosting, platform and every other technical
choice are `/architect`'s; goals, stakeholders, time, budget and priority are not asked at all. A
technical constraint or a quality a source states is quoted under `## Handoff notes for /architect`
in `docs/discovery.md` — never asked.

---

## Tier 0

Always covered — by derivation where possible; a question only for a gap `coverage.md` §6 admits.
The three questions plus Q0.

**Q0 — Project type (derived and printed, never asked).** From the sources, the repo and the
conversation, classify the project as one of: *greenfield product* · *internal tool* ·
*integration* · *data / AI* · *existing codebase extension*. The type is printed with its evidence
in the derivation printout (`/discover` Phase 0) — printed, never asked — and selects the Tier 1
pack. Evidence that splits between two types (an internal tool that is mostly an integration)
opens both packs, the dominant one first. With no material, the printout reads
`Q0: pending — no material yet` and the type is printed once the first Tier 0 answer allows it,
citing that answer.
`→ feeds: discovery header (type), question selection`

1. **Problem, who has it, today's workaround.** What problem does this solve, who has it, and how
   do they cope today (manual process, spreadsheet, competitor, nothing)? `→ feeds: PRD §1
   Executive Summary, PRD §2 Purpose, PRD §3 Users & roles, discovery Flows (as-is FL-n)`
2. **The NOT list.** What will this deliberately not do, even though someone will ask for it?
   Each item gets a one-line reason. `→ feeds: PRD §4 Scope (Out), non-goals`
3. **The one end-to-end scenario that must work.** Walk through the single flow that, if it fails,
   the product has failed — trigger, steps, outcome; the actor and the roles in it are derived from
   the steps and handoffs, never asked as a list. `→ feeds: discovery FL-n (critical), PRD Release
   intent`

**Gate G1** (checked after Tier 0): problem and the must-work scenario are *Clear* in the coverage
table. If either is *Missing*, Tier 1 does not start.

---

## Tier 1

One pack per project type (Q0). Ask only the questions whose answers are not derivable; a pack holds
business questions only — do not pad it.

### Greenfield product

1. **Segment and channel.** Which specific user segment is first, and through which channel do
   they find and start using the product? `→ feeds: PRD §3 Users & roles`
2. **Smallest useful release.** What is the smallest release a real user can use end to end?
   `→ feeds: PRD §4 In scope, PRD Release intent`

### Internal tool

1. **The replaced process.** Which process does this replace — which steps, who does them, what
   goes wrong? `→ feeds: discovery FL-n (as-is)`
2. **Roles and permissions.** Who may see, do, approve and undo what? `→ feeds: discovery BR-n,
   PRD §3`
3. **Systems of record.** Which existing systems hold the data this tool reads or writes, and
   which one wins when they disagree? `→ feeds: discovery Entities (source of truth)`
4. **Manual exceptions.** Which cases are handled by hand today and must stay handleable by hand
   (overrides, escalations, corrections)? `→ feeds: discovery FL-n (exceptions), discovery BR-n`

### Integration

1. **Systems and exchanges.** Which systems are connected, which business exchange happens with
   each, and at which flow step? `→ feeds: discovery Entities, PRD R-n`
2. **Source of truth per entity.** For each shared entity, which system is authoritative, and what
   happens on conflict? `→ feeds: discovery Entities, discovery BR-n`

### Data / AI

1. **The decision produced and the worse error.** What decision or output does the system
   produce, and which error is worse — a false positive or a false negative? `→ feeds: PRD R-n,
   discovery BR-n`
2. **Data inventory and PII.** Which data sources feed it, who owns them, and do they contain
   personal or sensitive data? `→ feeds: discovery Entities, compliance flag (Tier 2)`
3. **Human in the loop and fallback.** Where does a human review or override the output, and what
   does the system do when the model is unavailable or unsure? `→ feeds: discovery FL-n, PRD R-n`
4. **EU AI Act tier.** Does the use case fall into a prohibited, high-risk, limited-risk
   (transparency) or minimal-risk tier under Regulation (EU) 2024/1689? `→ feeds: discovery BR-n,
   compliance flag (Tier 2)`

### Existing codebase extension

1. **Touched flows and must-not-break.** Which existing user flows does this change touch, and
   which of them must keep working exactly as today? `→ feeds: discovery FL-n, PRD R-n`
2. **Existing domain terms.** Which terms does the codebase and the team already use for the
   things this feature handles — the glossary must reuse them. `→ feeds: discovery Glossary`

---

## Tier 2

Opened by a **flag** raised during intake, Tier 0 or Tier 1. A pack is opened as a whole but each
question still obeys the derive-first rule.

| Pack | Opened by |
|---|---|
| Users / JTBD | more than one user role named, or a role whose motivation is unclear |
| Process | the product replaces or changes a human process (any as-is flow) |
| Data | any entity with a lifecycle, identity question or retention need |
| Integrations | any external system named anywhere |
| Compliance | personal data, payments, health, children, regulated industry, cross-border data, or an AI output that affects people |

### Users / JTBD

1. **Job to be done.** When a user "hires" this product, what job are they trying to get done, in
   what situation, and what does "done well" look like for them? `→ feeds: PRD §3, discovery
   FL-n`
2. **Alternatives considered.** What else did they try or consider for the same job? `→ feeds:
   PRD §1, discovery A-n (usability)`
3. **Frequency and stakes.** How often does the job occur, and what is at stake when it goes
   wrong? `→ feeds: discovery FL-n (Critical)`

### Process

1. **Trigger and steps.** What starts the process and what are its steps? (the roles are derived
   from the steps and handoffs) `→ feeds: discovery FL-n, Mermaid swimlane lanes`
2. **Steps and handoffs.** What are the steps in order, and where does work pass between roles or
   systems? `→ feeds: discovery FL-n.Ak`
3. **Exceptions.** What goes wrong today, how often, and who fixes it? `→ feeds: discovery FL-n
   (exceptions), discovery BR-n`
4. **Business time limits.** Which time limits does the business set on a step? `→ feeds:
   discovery BR-n`
5. **Five whys.** Why is the process shaped this way — ask until a business rule or a historical
   accident appears. `→ feeds: discovery BR-n, discovery A-n`

### Data

1. **Entities and identity.** What are the main things the system tracks, and what uniquely
   identifies each? `→ feeds: discovery Entities (erDiagram)`
2. **Lifecycle.** How does each entity come into being, change and end? `→ feeds: discovery
   BR-n, PRD R-n (state EARS)`
3. **Retention and deletion.** How long is each entity kept, and who may delete it? `→ feeds:
   discovery BR-n, compliance flag`

### Integrations

1. **What the user sees when it fails.** For each external system: what does the user see when it
   is down, slow, or returns garbage? `→ feeds: PRD R-n (unwanted-behaviour EARS)`

### Compliance

1. **Regimes in scope.** Which regulations apply (GDPR, AI Act, PCI DSS, HIPAA, sector rules,
   accessibility law)? `→ feeds: discovery BR-n, compliance flag`
2. **Data subjects and lawful basis.** Whose personal data is processed, and on what lawful basis?
   `→ feeds: discovery BR-n`

---

## Walkthrough

Not questions: the four checks of `/discover` Phase 3, rules in `.claude/skills/discover/coverage.md`
§5 (inputs, exceptions, settling, owner, closing).

1. **Critical-flow steps** — every activity of a critical flow has a drafted requirement and the
   failure paths the material makes applicable.
2. **Competing rules** — two rules or requirements that give different outcomes for one case.
3. **Missing branches** — an exception or an entity lifecycle state nothing handles.
4. **Source conflicts** — two sources that state different things, routed by subject.
