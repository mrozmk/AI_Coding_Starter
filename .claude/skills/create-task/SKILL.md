---
name: create-task
description: Open one well-formed task in the project's tracker — a GitHub issue on the Project, a Jira issue through /jira, or a refusal naming the way when the tracker is none. One task shape, drafted to a file and printed before any write; on GitHub every write goes through the tracker adapter with no permission prompt.
when_to_use: |
  Triggered by "/create-task …", "open a task / ticket / issue for …", "file this as a task",
  "załóż task", "otwórz ticket". First argument: free text or a draft file path; then flags.
argument-hint: "<text | draft file> [--type bug|enhancement|none] [--status todo|started] [--label <l>]… [--parent <key>] [--overlap <team> <run> d-<n>] [--proposal <n> --text \"<words>\"] [--review] [--dry-run]"
allowed-tools: Bash(bash .claude/lib/team-tracker.sh which), Bash(bash .claude/lib/team-tracker.sh create-issue:*), Bash(bash .claude/lib/team-tracker.sh add-labels:*), Bash(bash .claude/lib/team-tracker.sh set-status:*), Bash(bash .claude/lib/team-tracker.sh add-sub-issue:*), Bash(bash .claude/lib/team-tracker.sh item-status:*), Bash(bash .claude/lib/backlog-source.sh owner), Bash(bash .claude/lib/team-delegate.sh ticket-gate:*), Bash(bash .claude/lib/team-delegate.sh proposal:*), Write, Skill, AskUserQuestion
---

# create-task skill

One ad-hoc task, one shape (`references/task-shape.md`), drafted to a file and printed before any
write. The skill never runs `gh` itself: on GitHub every write goes through the tracker adapter
(`team-tracker.sh`, the one place the harness calls `gh`), allowed by this skill's frontmatter
while it runs, so neither the egress guard nor Claude Code prompts. Jira goes through `/jira`.

## 1. Refusals — stop before anything is written

Each refusal ends the skill: no draft, no adapter call.

- **A team clone** — `.agents/team/session.json` or `.agents/team/team.json` exists:
  - a TeamLead (`TEAM_SESSION_ROLE=TeamLead` — checked first, a running stage's `session.json` sits
    in the same clone — or no `session.json`):
    "ask the Supervisor or the Advisor (`.agents/reference/team-decision-model.md` §3)";
  - a stage (any other session, a `session.json` is there): "record it under `## Follow-ups` in the
    run notes" — the wrapup decides tickets.
- **A backlog Task** — the input names an `E<n>-<m>` id, quotes a row of `.agents/backlog.md`, or
  holds a standalone `<!-- backlog:` correlation marker line (Epic or Task, e.g. copied from a
  synced issue): "a backlog Task is created by `/github-sync` (github) or `/jira sync` (jira), which
  bind it to its row". A plain link to related work is not a marker. `/create-task` is the ad-hoc
  path.
  **Plan owner** — `bash .claude/lib/backlog-source.sh owner` (rules: `.agents/reference/plan-owner.md`),
  run before this refusal: under `local` and `legacy` it stands exactly as written; under `tracker`,
  `none` or `invalid` an `E<n>-<m>` reference or a copied correlation marker is not a local row — no
  sync cue (R2): point to the existing issue by its tracker key, or ask what the new task is.

## 2. Arguments

- First: free text, or a draft file path.
- `--type bug|enhancement|none` — default from the content (`references/task-shape.md`); `none` =
  no type label (a Supervisor / Advisor recommendation,
  whose labels come only from the profile — except `operator-start`, added whenever the task
  shape's Operator start rule marks the task and kept in the saved intent's `labels=`).
- `--status todo|started` — default `todo`; `started` is a board edit only, no claim — for work
  started now, create at `todo` and run `/start-task <n>`.
- `--label <l>` — repeatable.
- `--parent <key>` — github: the new issue becomes its sub-issue; jira: the Epic.
- `--overlap <team> <run> d-<n>` — the Supervisor's follow-up of a verified merge-with-follow-up
  overlap answer (§4a).
- `--proposal <n> --text "<words>"` — the Supervisor creates proposal `<n>` the Operator chose,
  with the Operator's words verbatim (§4a).
- `--review` — one `AskUserQuestion` (approve / edit / cancel) before any write.
- `--dry-run` — draft and print only.

## 3. Resolve the tracker

```bash
bash .claude/lib/team-tracker.sh which
```

Local and read-only → `tracker=github|jira|none`, and for github `repo=<owner/repo>` and
`project=<n|none>`. Runs before the draft, so the intent records the destination.

## 4. Draft

Read `references/task-shape.md`, then write `<scratch>/create-task/<YYYY-MM-DD>-<slug>-<nonce>.md`
with the Write tool (`<scratch>` = the session's scratchpad directory, else `${TMPDIR:-/tmp}`):

```
<!-- create-task-intent: tracker=<t> repo=<r|-> type=<type> status=<s> labels=<l1,l2|-> parent=<p|-> -->
# <title>

## Problem
…
<!-- create-task:<YYYY-MM-DD>:<slug>:<nonce> -->
```

The marker is the last line, github only (`references/github.md` → Marker).

- **Retry** — a draft file is a retry only when its first line is a valid intent line **and** its
  last line a `<!-- create-task:` marker (the one rule, also in `references/github.md`). Then its
  intent wins over the ticket flags given now (`--type`, `--status`, `--label`, `--parent` — say
  so), while the execution controls of this invocation (`--dry-run`, `--review`) always apply; its
  `tracker`/`repo` must equal `which`'s, or the skill refuses ("this draft was written for <repo>");
  its `# ` title is stripped and its marker kept. Retry is github only: a draft file whose first
  line is a valid intent line with `tracker=jira` is refused whatever its last line (a Jira draft
  carries no marker) — "a Jira draft is not replayable — finish the follow-up step on the key the
  first run reported".
- **Any other draft file** is a new draft from that text — strip every `<!-- create-task:` line
  and every `<!-- create-task-intent:` line from it first.
- **Labels are validated before any write**: a label containing `,` or starting with `-` is refused
  up front, so the intent's comma-separated `labels=` is lossless and no label reaches the adapter's
  option parser. A label may hold spaces (`good first issue`): the intent's `labels=` value runs up
  to ` parent=` and splits at `,` only. On github `--parent` must be an issue number (an optional
  leading `#`), checked before any write — also when it comes from a retried intent.

## 4a. The Supervisor's night gate

Only when this session is the Supervisor (the role contract you run under,
`.agents/reference/roles/supervisor.md`); any other caller skips this section. After the draft and
before any tracker write:

```bash
bash .claude/lib/team-delegate.sh ticket-gate --draft '<draft>' [--overlap <team> <run> d-<n> | --proposal <n> --text '<words>'] [--check]
```

- Add `--check` under `--dry-run` and before a `--review` approval (it writes nothing); after the
  approval, run it again without `--check`.
- Exit 0 (`create: …`) → go on. `create: … — jira: …` → §6's jira note.
- Exit 7 (`proposed <n> — …`, `would propose — …`, `refused: …`) → print its line and stop; no
  tracker write.
- A missing script, or exit 2 or 4 → stop: `the night gate cannot run — nothing created`.

**Creating a proposal the Operator chose.** Work on a copy, never the stored file (the GitHub route
writes `<draft>.body.md` beside its draft, and the delegated store is guarded):
`bash .claude/lib/team-delegate.sh proposal copy <n> --to '<scratch>/proposal-<n>.md'` — a plain `cp`
asks, and the no-wait hook denies it under the grant. GitHub: pass the copy as the draft with
`--proposal <n> --text '<the Operator's words verbatim>'`. Jira: a saved Jira draft is not
replayable (§4's retry rule), so pass the proposal's title and body as free text with the same
`--proposal`/`--text`; the new draft keeps that title, which is what the gate binds. Under a
no-human-needed grant a Jira create asks and the hook denies it — the Operator revokes or pauses
the grant first.

**Retries keep the reference — before a key only.** A retry line printed while the creation outcome
is unknown (no confirmed key — §7, `references/github.md` → Create and Partial failure)
carries the invocation's `--overlap <team> <run> d-<n>` or `--proposal <n> --text '<words>'` as given; without it
the gate would turn the retry into a proposal under the grant. The same marker passes the follow-up
check again and `create-issue` answers `exists` for an issue already made. After a confirmed key (a
failed board, label, status or parent step) the report prints the adapter's repair commands against
that key (the adapter's `project-add <key>` rerun line first, when the board step failed, then
`team-tracker.sh add-labels <key> …`, `set-status`, `add-sub-issue`),
never a `/create-task` replay — the proposal is already closed and the gate would refuse it.

## 5. Print

Print the title and the published body verbatim — github: the content of `<draft>.body.md` (without
the intent line); jira: the description handed to Flow A — and the calls:

- github: the exact `create-issue` command, then the follow-up commands with `<n>` for the number it
  returns, in their two variants — `created <n>`: status, labels, parent, read; `exists <n>`:
  labels, parent, read (no status);
- jira: the Flow A field table (`references/jira.md`).

`--dry-run` → stop here: nothing created on any tracker. `--review` → one `AskUserQuestion`:
approve → route; edit → apply, re-print, ask again; cancel → stop, nothing written (a retry too).

## 6. Route

- `tracker=github` → `references/github.md`.
- `tracker=jira` → `references/jira.md` — `/jira` Flow A; its confirmation, required fields and
  permission prompt stay (the no-prompt guarantee is github's). Under a no-human-needed grant (the
  gate said `create: overlap answer … — jira: …`) Flow A's confirmation and the create tool's ask are
  refused by the Supervisor's no-wait hook: run `bash .claude/lib/team-delegate.sh not-done <team>
  --item "follow-up of overlap <run> d-<n>: <draft path>" --missing "a Jira create needs the
  Operator" --ref d-<n>`, keep the draft, and leave the overlap unrecorded.
- `tracker: none` → no write. With `.agents/backlog.md` and `docs/PRD.md`: "run `/update-backlog`
  and state the printed task as the decision in chat"; otherwise: "no tracker — keep the draft,
  start it with `/brainstorm <draft file>`". The backlog branch holds only under plan owner `local`
  or `legacy` (§1's owner); `none` or `invalid` → always the draft branch.

## 7. Report

- **github** — the key, the URL, the board status (from the final `item-status`), the type label and
  labels, the parent, the draft path, and the line `created via team-tracker.sh create-issue`
  (`already existed (retry of <draft file>)` on `exists`); each partial failure with its retry
  `/create-task '<draft file>'`.
- **jira** — the key `/jira` returned and `created via /jira Flow A`; a failed follow-up step
  (attachment, transition) is reported with what to finish **on that key** — never a retry of the
  draft (it would create a second issue).
- **A chosen proposal** (`--proposal <n>`) — after the confirmed key run
  `bash .claude/lib/team-delegate.sh proposal done <n> --key <key> --words '<the words>'`; the
  report says the proposal is closed.

Never raw `gh` — no `gh` command appears in this skill; `team-tracker.sh` stays the one place the
harness calls `gh`.
