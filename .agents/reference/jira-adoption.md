# Reference: adopted Jira rows — each field from its owner

The contract of `.agents/backlog/adoption.md`: a record that binds local backlog Tasks to a client's
**existing** Jira issues and says, per field, who owns it. It is **not** a slash command — the
resolver (`.claude/lib/backlog-check.mjs`), the reader (`.claude/lib/jira-criteria.mjs`) and the
commands below point here and apply it.

**Why it exists.** A local backlog that mirrors a client's Jira used to resolve an adopted row's
acceptance criteria from the local Epic file — so `/brainstorm`, `/quick-change` and `/qa-verify`
designed and verified against a local copy while the client kept editing the live issue. The record
names the owner of each field once; every consumer takes a client-owned field from the live issue
and refuses to write it from local text.

## When it is read

Only under plan owner `local` or `legacy` (`.agents/reference/plan-owner.md`; no profile reads as
`legacy`). Under `tracker`, `none` or `invalid` the tracker issue is already the source and the file
is never read. No file → nothing is adopted and every Task resolves as before, byte for byte.

## The format

```markdown
# Adoption agreement
**Agreed with:** Client PO
**Agreed on:** 2026-12-01
**Order author:** Dev Lead
**Record:** meeting note 2026-12-01

## Ownership
| Field | Owner |
|-------|-------|
| criteria | client |
| description | client |
| order | local |
| status | jira |

## Adopted rows
| Task | Jira | Adopted on |
|------|------|------------|
| E1-1 | PAY_CORE-3 | 2026-12-01 |
```

- Header: `**Agreed with:**`, `**Agreed on:**` (a `YYYY-MM-DD` date), `**Order author:**` (the person
  who authors order, dependencies and sizes locally) and `**Record:**` (where the agreement is
  written down) — each once, none empty.
- `## Ownership` — one row per field. Allowed owners: `criteria` → `client` | `local`;
  `description` (the Goal, In scope and Out of scope lines) → `client` | `local`; `order` →
  `local`; `status` → `jira`.
- `## Adopted rows` — one row per adopted Task: its id, the Jira key (`KEY-n`, the project part may
  hold digits and `_`), the date. The key must lead that Task's `Jira` cell (a `KEY (unverified)`
  cell counts by its leading token); one key, one Task.

## Validation

The checker reports each problem as `adoption.md line <n>: <problem>` (line 0 = the file as a
whole); one problem per row:

- a missing, repeated or empty header line; `**Agreed on:**` not a date;
- `## Ownership`: an unknown field, a field twice, an owner outside the allowed set, a missing field;
- `## Adopted rows` missing, a second table under a heading, a table row outside a table, a row of
  the wrong width;
- per adopted row: a Task not in the Task table, a key that is not a Jira key, a Task or a key
  adopted twice, a key that is not the Task's `Jira` cell, a key that also leads another Task's
  `Jira` cell;
- the path resolving inside `.agents/sources/` — the backlog never reads the sources.

Any problem → nothing is adopted (the rows are dropped) and `backlog-check.mjs` exits 1.

## The failure contract

An invalid record never silently falls back to local text. A consumer resolving a Task whose `Jira`
cell holds a key stops with:

```
adoption.md is invalid — <first problem>; repair it first (.agents/reference/jira-adoption.md)
```

A keyless Task proceeds — no adoption could apply to it. The regression catalog reports a keyed
criterion as `criterion <id> not resolvable — adoption.md is invalid — …` (state `stale`), the
cross-check and `backlog-coverage.mjs` list the Task as an error / an `adoption` gap.

## The resolver

`node .claude/lib/backlog-check.mjs --next-ids [<id>]`:

- an adopted Task carries `adopted: { key, criteria, description }` (the owners);
- `criteria` `client` → `current: []` and `source: jira:<KEY>`; its `missing` list never holds
  `criteria`; `description` `client` → `missing` never holds `goal` / `inScope` / `outOfScope`;
- an invalid record → the JSON carries `adoption: { problems }`.

## The reader — `node .claude/lib/jira-criteria.mjs --issue <file> --key <KEY> [--description-only]`

Reads one saved `jira_get_issue` response (markdown or ADF description, the raw issue, its `fields`
or a `result` envelope) and prints `{ key, updated, sha, criteria, description, dropped, revision }`:

- `criteria` — the bullets under `## Acceptance` / `## Acceptance Criteria`, normalised (checkbox,
  code, links and emphasis unwrapped, whitespace collapsed); `description` — the text outside that
  section; `dropped` — ADF blocks it could not decode.
- `--description-only` — for local criteria with a client description: only the description is
  required, the acceptance section may be absent.
- the agreed revision: `<KEY> rev <updated> · criteria sha <sha12>` — the sha is over the
  normalised criteria, so a spec can record which client text it was designed against.
- exit 1 with one line on a missing key, a key mismatch, no `updated`, no description, no
  acceptance heading or bullet, an undecodable ADF node in the read part. A consumer quotes it and
  stops — never the local text.

## Consumers

| Consumer | What it does with an adopted Task |
|---|---|
| `/brainstorm` Step 0 | live read + reader; spec `Source: <revision> — client-owned (.agents/backlog/adoption.md)` with unnumbered criteria, or `Source: <path> — local-owned (adopted <KEY>)` with ids |
| `/quick-change` Phase 0 | the same source step before the no-criteria stop; the plan and the review brief carry the `Source:` line |
| `/brainstorm-ba` Step 1 | reads `adoption.problems` with `--next-ids`: a keyed Task under an invalid record stops with the failure-contract line before any coverage verdict; a keyless Task proceeds |
| `/qa-verify` item 6 | client criteria from the live issue, stamped with the revision; `criteria changed since design:` when the spec's `criteria sha` differs from the live one |
| `/setup:create-backlog`, `@backlog-epic-author`, `@backlog-epic-fixer` | client-owned fields are never written; findings on them are `not applied — client-owned` |
| `/update-backlog` | an intent on a client-owned field is refused; `adoption.md` is a read-only manifest input |
| `/check-backlog`, `backlog-rubric.md` | `criteria: client-owned (<KEY>)` — not graded locally |
| `jira` skill (Flow B, send, resync) | a client-owned field is never written to Jira from local text |
| `/jira triage` (Flow K) | compares the adopted bindings with the client's live issues against the reviewed baseline; drift becomes a refresh or a decision for the Order author (below) |
| `/jira send` (compare) | with `adoption.md` present, compares each Task draft with fresh client children of its Epic before the create; a possible duplicate is held (`held_by`) |

## The write guard

`backlog-check.mjs` (and `--candidate`) errors when local text exists for a client-owned field:
live criteria in the Epic block or an approved `Ref` spec of a Task with client criteria
(`Task <id>: criteria are client-owned (adoption.md, <KEY>) — remove the live criteria in <path>,
or record criteria local`), or a Goal / In scope / Out of scope line of a Task with a client
description. Withdrawn criteria may stay.

## Coverage and regression

`backlog-coverage.mjs` and the regression-tag check cannot see client-owned criteria: an id or a
flow carried only by such criteria is a warning — `… carried by client-owned criteria of <KEY> —
not checked locally` — never a gap or an error.

## Adopting a named slice

One Jira Epic and its children become adopted rows in two steps, with the order author deciding in
between (#469):

- **Stage** — `/jira adopt <EPIC-KEY>` (the `jira` skill's Flow J,
  `.claude/skills/jira/references/adopt-pattern.md`) reads the Epic, its children and their links
  read-only and runs `node .claude/lib/jira-adopt.mjs stage`, which writes the **staging file**
  `.agents/backlog/adoption/<EPIC-KEY>.md` (outside the Epic-file pattern, so no backlog reader
  takes it for one). Its `## Candidates` table holds one row per child: the facts are the script's
  (`Key`, the immutable `Id`, `Jira type`, `Jira status`, `Updated`, `Rule`, `Task`); the decisions
  are the order author's (`Disposition`, `Title`, `Epic`, `Type`, `Size`, `Scope`, `Depends on`,
  `Node`, `Traces`, `Reason`) together with the header's `**Local Epic:**` / `**New Epic:**` and
  every edge's `resolution:`. A rerun keeps the author's cells by id, follows a moved key and marks
  a vanished id `left the slice`; the `## Published` section is history, copied byte for byte.
- **Rules** — pre-filled `outside`, and `check` refuses `adopt` on them: `done` (status category
  Done), `defect` (`Bug`, `Defect`), `support` (`Support`, `Service Request`, `Incident`,
  `Problem`), `subtask` (a subtask type in the project's type list), `duplicate of <KEY>`
  (resolution Duplicate or a Duplicate link). Unplanned work has no Jira marker: it is the author's
  `outside` with the reason `unplanned`.
- **Edges** — every link of an adoptable child is one directed edge, never dropped: a Done target is
  `resolved — Done`; any other edge with an `adopt` endpoint needs the dependent's `Depends on` (both
  ends adopted) or the author's resolution (`external — owner <who>`, `not a dependency — <why>`,
  `adopt in a later slice`). `node .claude/lib/jira-adopt.mjs check` lists every gap.
- **Publish** — `/update-backlog <staging file>` (→ Adoption source): fresh identity reads, then
  `jira-adopt.mjs verify` (same ids, keys, project, membership, not Done, not rule-excluded, no key
  already in the plan, no id bound under another key — a moved key is #470), `jira-adopt.mjs build`
  (the Task rows, the slice Epic's `Jira` cell, recomputed `Pts`, the Epic-file headings, appended
  rows of this file's `## Adopted rows`, the receipt), the checker with `--candidate … --adoption`
  (a candidate may only add adopted rows), and the install through
  `node .claude/lib/backlog-install.mjs install` — `adoption.md` and the receipt last, so an
  installed record never names a Task the table lacks.
- **Replay** — a published staging file has nothing to adopt: `verify` reports `already adopted`
  per row and the run ends without a write.
- **Interruption** — Phase 0 runs `backlog-install.mjs recover` before any adoption precondition:
  it rolls a partly installed candidate forward to the candidate state, even when the installed
  `adoption.md` is ahead of the table.
- **One key, one row** — a Jira key leads the `Jira` cell of at most one row (Epic map and Task
  table, withdrawn rows included); the checker errors otherwise.
- **Bindings** — `node .claude/lib/jira-adopt.mjs bound --json` lists every published Task and Epic
  binding of every receipt. `/jira sync` creates no link on an adopted row (`skipped (adopted — no
  links on the client's issues)`), and `/jira send` writes no Epic scope onto an adopted Epic
  (`skipped (adopted Epic — its description is the client's)`).

## Triage after adoption

The client keeps editing its tickets after a slice is adopted. `/jira triage [<EPIC-KEY>…]`
(Flow K, [triage-pattern.md](../../.claude/skills/jira/references/triage-pattern.md)) reads every
binding (the receipts' `## Published` rows and every `adoption.md` row), the dependencies it
watches and each slice's children — read-only toward Jira — and
`node .claude/lib/jira-triage.mjs triage` writes a dated report `.agents/jira/triage/<UTC>.md`
(gitignored; never overwritten).

**The reviewed baseline** `.agents/backlog/adoption-reviewed.json` (committed; written only by
`jira-triage.mjs accept`, under the plan-owner re-check, a lock and a compare-and-swap) holds, keyed
by the issue's immutable id, what the Order author has reviewed: key, status and its Done flag,
resolution, parent, criteria and prose shas, links; the watched dependencies (`deps`); and the
decision ledger. A decision id is `<issue id>:<signal>` (`:<target key>` for a dependency signal);
each change of the observed value opens an **occurrence**, re-raised with its first `raised_at`
until the Order author closes it (`accept --decision … --by <Order author>`); a closed occurrence
suppresses the same observation later, and a recovered one is superseded so a recurrence is raised
again. A team role session never closes a decision.

| Signal | Class |
|---|---|
| `prose`, `status`, `links` | refresh — the baseline advances, nothing local is rewritten |
| `criteria` (vs the baseline or the newest approved spec's `Source:` sha), `criteria unreadable` | decision |
| `parent` (not its slice Epic), `closed` (Done or a cancellation resolution) | decision |
| `new prerequisite` (a new inbound blocker), `reopened dependency` | decision |
| `moved`, `identity`, `unreadable` (never "deleted") | decision |

**Intake.** A child of a covered slice whose key leads no backlog `Jira` cell, is no binding and no
receipt candidate is listed with its age and queue: `ad-hoc — <rule>` (the adoption rules), or
`pending — <Order author>` → `/jira adopt <EPIC>`. **Order.** Board rank is shown beside the local
order as evidence; the rule stays `order | local` — never a decision, never adopted.

**Comparison before create.** With `adoption.md` present, `/jira send` compares each Task draft
with a fresh read of its Epic's children (`jira-triage.mjs compare`, a deterministic token match)
before the confirm and again before each create; a possible duplicate is held — `held_by: "<KEY>"`
in the draft — until its key is in the draft's `duplicate_waivers` or the row is withdrawn.

**Restage precondition.** A restage of a slice with published bindings rewrites `## Edges` from
live links, so `/jira adopt` first needs `jira-triage.mjs seeded --slice <EPIC>` to exit 0 (the
baseline holds the slice's bindings and dependencies).

## Boundaries

This contract resolves criteria and descriptions by owner, adopts one named slice at a time and
triages drift and intake on the adopted rows (the two sections above). The rebinding of a moved key — a
structural write of the Task table, `adoption.md` and the receipt — remains open work; until then
the id-keyed baseline keeps a moved key traceable.
