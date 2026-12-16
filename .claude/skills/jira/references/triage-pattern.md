# Triage pattern — adopted rows ↔ the client's live Jira (`/jira triage`)

After a slice is adopted the client keeps editing its tickets: criteria change, a ticket closes or
moves, a new blocker appears, new children land under an adopted Epic. This flow reads the adopted
bindings and their slices, compares them with the **reviewed baseline**
`.agents/backlog/adoption-reviewed.json`, writes a dated report `.agents/jira/triage/<UTC>.md`
(gitignored), records what it observed and hands every decision to the `adoption.md` Order author.
The contract is [jira-adoption.md → Triage after adoption](../../../../.agents/reference/jira-adoption.md#triage-after-adoption).

Invocation: `/jira triage [<EPIC-KEY>…]` — no keys covers every slice with a receipt; with keys,
only those slices (an unknown key → `no receipt for <KEY>`, naming the slices that exist).

**Read-only toward Jira: no mutating `mcp__atlassian__*` call anywhere in this flow.** It writes the
report and, only through `node .claude/lib/jira-triage.mjs accept`, the committed baseline. Board
rank is evidence for the Order author, never adopted (`adoption.md` → `order | local`).

---

## Preconditions

1. `bash .claude/lib/backlog-source.sh owner` — `tracker`, `none` or `invalid` → stop (under those
   owners the tracker is the plan and nothing is adopted; `invalid` prints its `repair=` line).
   `local` and `legacy` go on.
2. `node .claude/lib/backlog-check.mjs --next-ids` — any `adoption.problems` → stop with
   `adoption.md is invalid — <first problem>; repair it first (.agents/reference/jira-adoption.md)`.
3. `node .claude/lib/jira-adopt.mjs bound --json` (the receipts' bindings) and the `## Adopted rows`
   of `.agents/backlog/adoption.md` — neither a binding nor a row → `nothing adopted — nothing to
   triage`. Rows without a receipt are triaged too; they have no slice to read.
4. No `.agents/.pending-update/` — an install in flight changes the bindings; finish
   `/update-backlog` first.

The script repeats every one of these checks and refuses with the same line.

## Reads

Each MCP result is **Written to the scratchpad** as a file, never printed (summaries and
descriptions are the client's text). **Every paged read gets its own fresh state file and is paged
to `done`** — a finished state is never reused. `<fields>` =
`summary,issuetype,status,project,parent,issuelinks,resolution,updated,description,created`.

1. **Keys** — `node .claude/lib/jira-triage.mjs keys --json [--slice <EPIC-KEY>]…` → per project the
   bound and watched keys in batches of ≤ 50, the published ids, the slices with their
   `epicField`, and `baseline_sha` (passed to `triage --baseline-sha`).
2. **Issue types** — `jira_get_project_issue_types(project_key=<P>)` → `types-<P>.json`, per project
   of a slice.
3. **Key batches** — per batch `node .claude/lib/jira-search-read.mjs jql --project <P> --key <K1>
   --key <K2> …` prints the JQL; `jira_search(jql=…, fields=<fields>, limit=50)` → `batch-<n>.json`,
   each page fed to `jira-search-read.mjs page --state <scratch>/batch-<n>-state.json --page <file>`
   until `done`. Jira refuses a whole JQL when one requested key does not exist or is not visible
   (an error naming the key): **rerun that batch without the named keys, with a new state file** —
   no key left — skip the rerun. Any other MCP error stops the run.
4. **Direct reads** — every requested key no batch returned (named by a rejection or missing from a
   complete read) gets one `jira_get_issue(issue_key=<KEY>, fields=<fields>)` → `--issue
   <KEY>=<file>`; not found or no permission → `--missing <KEY>=<reason>` — never "deleted" (a
   missing issue can be a permission loss).
5. **Slice children** — per slice `jira-search-read.mjs jql --project <P> --epic <EPIC-KEY>
   [--epic-field epic-link]` (the receipt's `**Epic field:**`), same fields, its own state, paged to
   `done` → `--slice <EPIC-KEY>=<state> --page <file>…`. The complete membership read the intake
   uses. A slice Epic answered under another key needs no children read: pass `--slice <EPIC-KEY>`
   alone and its intake and order read `unavailable — Epic moved to <KEY>`. No receipt (adopted
   rows only) → no `--slice` group.
6. **Board order (evidence only)** — the same JQL with `--order rank`, its own state →
   `--rank <EPIC-KEY>=<state> --page <file>…`. Jira or the connector rejects it →
   `--rank-unavailable <EPIC-KEY>=<reason>`; the run goes on.

## Triage

```bash
node .claude/lib/jira-triage.mjs triage --types <P>=<scratch>/types-<P>.json \
  --batch <scratch>/batch-1-state.json --page <scratch>/batch-1.json [--batch …] \
  [--issue <KEY>=<file>]… [--missing <KEY>=<reason>]… \
  --slice <EPIC-KEY>=<scratch>/children-state.json --page <scratch>/children-1.json [--slice …] \
  [--rank <EPIC-KEY>=<scratch>/rank-state.json --page <scratch>/rank-1.json] \
  --baseline-sha <from keys> --now <UTC> --out .agents/jira/triage/<UTC>.md
```

An `incomplete`, `capped` or mismatched batch or slice read, or a key no answer covers, refuses
with `incomplete read — nothing triaged` / `<KEY> not read — read it directly (jira_get_issue)` and
writes nothing. Otherwise it writes the report (an existing path gets `-2`, `-3`, … — never
overwritten) and prints `{ report, decisions }`. Same reads and baseline → the same bytes.

The report: `## Intake` (new client children of a covered slice, with their queue: `ad-hoc —
<rule>`, `pending — <Order author>` → `/jira adopt <EPIC>`, `staged — …`), `## Decisions` (open
occurrences, oldest first, with their routes), `## Refresh` (what the record advances), `## Order`
(board order beside the local order — evidence, never a decision), `## First read`,
`## Not observed`, then the `triage-observations` payload.

Then record what was observed:

```bash
node .claude/lib/jira-triage.mjs accept --report <report> --record
```

`baseline changed since this read — run /jira triage again` → another run recorded in between: rerun.

## The owner loop

Ask once (`AskUserQuestion`): **"Are you <Order author>, the owner of these decisions?"** In a team
role session (`.agents/team/session.json` exists) ask nothing. Not confirmed, or a team role
session → close nothing: print the report path and, per open occurrence, its closing command for
that owner. Confirmed → per open occurrence (new and carried) one `AskUserQuestion` (≤ 4 per call),
the report's first route first:

| Signal | Routes offered |
|---|---|
| `criteria` | client-owned → `/brainstorm <Task>` · `ack: no impact` · defer; local-owned → `/update-backlog` withdraw the changed id and add a new one (`D-n`) · ack · defer |
| `parent` | `/update-backlog` `move-outside` or `withdraw-task` · `ack: stays in our plan under <Epic>` · defer |
| `closed` | cancellation → `/update-backlog withdraw-task <Task>` · done → ack · defer |
| `new prerequisite` | target bound → `/update-backlog` `Depends on` edit · target outside → `/update-backlog outside-add` with the dependent Task in `Needed by` · `ack: not a dependency — <why>` · defer |
| `reopened dependency` | `/update-backlog` re-sequence or `outside-add` (dependent in `Needed by`) · ack · defer |
| `moved` | ack (rebinding is a follow-up) · defer |
| `identity` · `unreadable` · `criteria unreadable` | ask the client · ack · defer |

A protected Task (WIP, a `Ref`, or live outside To Do) gets `/update-backlog — protected: decide at
its Phase 3 (delta-linked)` instead of an edit. `ack` closes at once:

```bash
node .claude/lib/jira-triage.mjs accept --report <report> --decision <id> --by <name> --ref "ack: <reason>" --now <UTC>
```

A route prints its prepared intent and the same command with `--ref <D-n>` (after the
`/update-backlog` run lands) or `--ref "/brainstorm <Task>"`; the occurrence stays open until then.
`defer` changes nothing. The script refuses a `--by` other than the Order author, a report older
than the occurrence's last one, and any close from a team role session.

## End

```bash
node .claude/lib/jira-triage.mjs stats --now <UTC>
```

prints `reconciliation: closed <n> · median <h>h · max <h>h · open <m> (oldest <d>d)` — the owner's
reconciliation time.
