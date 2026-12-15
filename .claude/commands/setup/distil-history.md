---
description: Distil one approved area of the client's tracker history into a cited, inferred wiki topic page and owned open questions in the /discover ledger
argument-hint: "[<area>] | --resume <topic> | --refresh"
allowed-tools: Bash(node .claude/lib/history-distil.mjs:*), Bash(node .claude/lib/history-readiness.mjs:*)
---

# /setup:distil-history — Tracker history → cited wiki claims

Turn one area of the client's tracker history (the Jira issues `/setup:start` counted and
`history-index.mjs sync` indexed) into a wiki topic page whose every claim cites an issue at the
version a reader saw and a code path at a commit, plus owned `Q-n` for what the history leaves
undecided. Every claim stays `inferred` until the client answers it.

The split mirrors `/setup:map-codebase`: **this command owns interaction (one checkpoint) and
sequencing**; the parallel reading runs inside the `Workflow` script
[`.claude/workflows/distil-history.js`](../../workflows/distil-history.js); every check and every
write is deterministic, in `node .claude/lib/history-distil.mjs` (rules:
[tracker-history.md → Distillation](../../../.agents/reference/tracker-history.md#distillation)).

> Running this command is itself the explicit opt-in to multi-agent orchestration — it is allowed
> to invoke the `Workflow` tool.

**Arguments:** an area name (optional — Phase 0 proposes one), or
`/setup:distil-history --resume <topic>` to continue a topic the coverage record already holds, or
`/setup:distil-history --refresh` — checks every distilled topic's citations against the index and
marks stale claims.

## Preconditions

Stop with the text named when one fails:

1. `docs/PRD.md` exists — else: "no PRD — run /setup:map-codebase first".
2. `.agents/tracker-history.json` reads `required` or `optional` — else: "tracker history count
   not settled — rerun /setup:start".
3. The record holds the client agreement — else: "no client agreement — record it with
   ! node .claude/lib/tracker-history.mjs consent …".
4. `.agents/wiki/SCHEMA.md` and `.agents/wiki/index.md` exist — else: "no wiki — run
   /setup:createwikillm (Scenario A) first".
5. The wiki is developer-only — `render` refuses a product wiki with
   `history pages need a developer-only wiki (Scenario A)`; say that text and stop [D9].

`select` and `args` recheck 2–3 and the index partition themselves; their refusal text is the stop.

## Phase 0 — Areas and the proposal (deterministic)

1. `node .claude/lib/history-distil.mjs select --list-components --out <scratchpad>/distil/components.json`
   — a new path every run (the script refuses an existing file and any path inside the
   repository). Read that file: component names and their row counts.
2. Propose areas from those component names and counts, with module roots from
   `.agents/memory/architecture.md`. Component names are shown at the checkpoint; issue text never
   is. The pilot default is **one area, cap 100**.
3. `node .claude/lib/history-distil.mjs select --area <name>=<component>[,<component>…] --module <dir> [--module <dir>…] [--cap <n>] [--follow-cap <n>] --out <scratchpad>/distil-<topic>/proposal.json`
   — keep its stdout count lines (`read=`, `excluded <k>=`, `unread=`, `components without area=`,
   `predicates unavailable=`, `index gaps=`, `estimate …`).

## 🛑 Checkpoint — two-party approval

`AskUserQuestion`, one screen:

- `select`'s count lines verbatim, the predicates and their rules
  (tracker-history.md → Distillation), `reopened` unavailable, the follow cap and the estimate
  (a heuristic);
- the honest limit: the Jira MCP the readers use must run under the same `.env` site and account
  as the sync. `args` checks the `.env` file, not the running MCP session, and a version check
  does not tell two sites with the same keys apart — after a `.env` change, restart the session
  before the Workflow;
- ask for the developer's name and the client's name who approve this read set.

Then `node .claude/lib/history-distil.mjs approve --selection <proposal> --approved-by <who> --client <who> --on <today>`
records the approval, bound to the read set (`read_sha256`). Refused → show its message and stop.

## Workflow

1. `node .claude/lib/history-distil.mjs args --topic <topic> --out <scratchpad>/distil-<topic>/args-<n>.json`
   — a new `<n>` every run; it rechecks the agreement, the site, the partition, the approved read
   set and the page slot.
2. Read that file and call the `Workflow` tool with `scriptPath: '.claude/workflows/distil-history.js'`
   and the file's content as `args` — a real JSON value, not a string.
3. Write the returned object to `<scratchpad>/distil-<topic>/result.json` with the Write tool.
   Never write it into the repository and never print its text.

## Render

`node .claude/lib/history-distil.mjs render --topic <topic> --result <scratchpad>/distil-<topic>/result.json`
— it checks every claim against the claim contract, writes the topic page, `index.md`, `log.md`
and the coverage record, and prints a summary of counts and reason codes only. Show the counts and
every refused code **loudly**. Exit 2 → report its message; nothing was written.
`notWritten: "nothing survived"` → report "not written — nothing survived".

## Ledger

`node .claude/lib/history-distil.mjs ledger --topic <topic>` — appends the ranked business
questions as `Q-n` to `docs/discovery.md` `## Open questions` and mirrors each into PRD §13. It
creates `docs/discovery.md` itself, under the discovery lock, when absent. Settled, linked and
technical items get no `Q-n`; technical ones are the page's handoffs.

## --refresh

Offline: it reads the private index, never the tracker (rules:
[tracker-history.md → Claim refresh](../../../.agents/reference/tracker-history.md#claim-refresh)).

1. Run `node .claude/lib/history-distil.mjs verify`. Report each index line (scope, watermark,
   swept, gaps). When a line has `sweep_due`, tell the human to run
   `! node .claude/lib/history-index.mjs sync --sweep` (a `!` line — never run it yourself,
   tracker-history.md → Egress), then rerun `--refresh`; when only `sync_due`, the same with
   `! node .claude/lib/history-index.mjs sync` (no `--sweep`).
2. Run `node .claude/lib/history-distil.mjs invalidate`. Report the invalidated topics with their
   claim counts, the skipped topics with their reasons, and the unchanged ones.
3. List each stale topic as `/setup:distil-history --resume <topic>`.
4. Exit 2/3/4 → report the message. Topics whose note is `stale — nothing survived` are listed as
   unresolved: their marked page stays, and retiring them is a human decision.

## --resume <topic>

Read the topic's state from `node .claude/lib/history-readiness.mjs` and the coverage record. A
pending operation goes before the status:

- `page.pending_op: answer` → `node .claude/lib/history-distil.mjs answer --resume` (it finishes the round from the coverage record), then the topic's state below;
- `page.pending_op: invalidate` → `/setup:distil-history --refresh` (it finishes the write),
  nothing else;
- another `page.pending_sha256` → rerun `render` from the kept `result.json` (a new Workflow run
  when it is gone), and only then `ledger`;
- `selected` → `args`, then the Workflow, render and ledger as above — from the committed
  approval; the scratchpad proposal may be gone;
- stale → args, then the Workflow, render and ledger, as for selected. A render exit 2, or
  `notWritten: "nothing survived"` → report the topic as unresolved with the render's reason,
  and skip `ledger`. Only a page-producing render clears `stale`;
- `distilled` whose `verify` note is `page missing`, `claims not recorded` or `claim map
  unreadable` → `args`, the Workflow, `render`, `ledger` (a hand-edited page stays refused);
- `distilled` with a ledger question without an id → `ledger`. On `deciding records changed
  since render`, rerun `render` from the kept `result.json` (a new Workflow run when it is gone),
  then `ledger`.

## Final report

```
## /setup:distil-history — <topic>

**Page:** .agents/wiki/concepts/<topic>.md — <claims> claims (<the readiness counts: inferred | n inferred, m client-confirmed>)
**Refused:** <code: n, …> | none
**Handoffs (technical):** <n>
**Questions:** written <Q-n…> · reused <Q-n…> · linked <Q-n…>
**Measure:** items read <n> · followed <n> · tokens <n | unknown> · client_minutes: <measure.client_minutes from the coverage record | null — measured when the client answers>

**Next:** <the line of node .claude/lib/history-readiness.mjs> — usually /discover --fault-lines to put the questions to the client.
```

Both the claim states and `client_minutes` come from the topic's coverage record. The client's
answers come back through `/discover --fault-lines`, which records them with
`node .claude/lib/history-distil.mjs answer` (`.agents/reference/tracker-history.md` → Answers).

The refresh variant — ids, counts and codes only:

```
## /setup:distil-history --refresh

**Index:** <scope> · watermark <date> · swept <date | never> · <sweep due | sync due | current>, …
**Invalidated:** <topic: n claims, …> | none
**Skipped:** <topic: reason, …> | none
**Unchanged:** <topic, …> | none
**Next:** <! node .claude/lib/history-index.mjs sync --sweep, then --refresh | /setup:distil-history --resume <topic> per stale topic | none>
```

## Critical rules

- **Never print a statement or a quote** — the summary, the report and every message carry
  counts, ids and reason codes only.
- **Never write the Workflow result into the repository** — the scratchpad only.
- **Never edit a `generator: history-distil` page by hand** — `render` refuses to overwrite a page
  it did not write or that changed since; a hand edit blocks the next run of that topic.
- **Never mark or unmark a claim by hand** — `invalidate` owns the marks, and a re-render clears
  them.
- **The checkpoint is two-party** — no approval without the developer's and the client's names.
- **Checkpoint 2 of `/setup:map-codebase` does not wait for this command** [D5] — the knowledge
  pass runs after the client agreement and the sync, whenever they happen.
- **`today` is injected through `args`** — the Workflow cannot call `new Date()`.
