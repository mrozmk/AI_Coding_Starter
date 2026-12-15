# Reference: the plan owner — who decides what the backlog file means

The rules every backlog-aware command applies once the project has recorded who owns its work plan
(`workflow.backlog_source` in `.claude/project-profile.json`). It is **not** a slash command — the
commands, skills, team prompts and Node helpers that read or write `.agents/backlog.md` point here
and apply it.

**Why it exists.** Before these rules every consumer branched on the *presence* of
`.agents/backlog.md`. A project that recorded "the tracker owns the plan" but still had a backlog
file on disk (a leftover, a copy, an old run) got local Task lookups, sync cues and write-backs the
owner had ruled out; a project with a local plan but a missing file silently fell back to the
tracker. The owner is now read once, through one op, and decides.

## The op — `bash .claude/lib/backlog-source.sh owner [--root <dir>]`

One `key=value` per line, in this order:

```
owner=<local|tracker|none|legacy|invalid>
backlog_file=<present|absent>
repair=<none|<one line>>
```

**Root.** `owner [--root <dir>]` reads exactly `<dir>/.claude/project-profile.json` and
`<dir>/.agents/backlog.md` — the directory the consumer works on (a Node script passes its own
`--root`; a command text passes nothing and gets the git toplevel of the working directory, as
`show`). For the `tracker` row the effective tracker comes from `team-tracker.sh which` run in
`<dir>`; when `<dir>` is not its own git toplevel, `which` would read another profile, so the op
keeps `owner=tracker` and sets `repair=tracker not verifiable — <dir> is not a git toplevel` (both
values block backlog use alike, so the mismatch can never enable a write).

| Recorded state | `owner` | `repair` |
|---|---|---|
| no profile, or no `workflow.backlog_source` key | `legacy` | `none` |
| `local` | `local` | `none` |
| `none` | `none` | `none` |
| `tracker`, effective tracker `jira` / `github` | `tracker` | `none` |
| `tracker`, effective tracker `none` | `invalid` | the `show` repair line |
| `tracker`, `team-tracker.sh which` fails | `tracker` | the adapter's message (first line) |
| any other present value (`"jira"`, `null`, `""`, a number) | `invalid` | the `show` repair line |
| profile not valid JSON | `invalid` | the `show` JSON repair line |

- Exit 0 in every row; exit 2 only for a usage error (an extra argument). `backlog_file` is `show`'s
  definition (`.agents/backlog.md` exists and is non-empty).
- Read-only, no network, like every op.

Node helpers read it through `.claude/lib/plan-owner.mjs` (`planOwner`, `refuseUnlessLocal`), which
spawns the op with `--root`. A refusing script exits 1 with one stderr line
`refused: plan owner <owner> — no backlog write (<what>)` and writes nothing.

## Rules

- **R1 `local`** — the backlog is the plan. File present and readable → today's behaviour. File
  absent → the step names `/setup:create-backlog` (create) and stops where it would have used the
  file; never falls back to the tracker or to an ad-hoc topic. File present but unreadable
  (malformed header — a table the checker cannot find or a missing column —, pre-Scope, legacy,
  no checker result) → today's repair message (migrate, regenerate, `/update-backlog`), never a
  fallback. Content findings of the checker (any other error it reports on a file it parsed) are
  not "unreadable": the file is the plan and today's behaviour holds, the findings shown as today. R1 decides **before** any of the command's own
  fallbacks: a missing, empty or unreadable source stops with create / repair even where today's
  text treats such a file as absent and moves on (`/brainstorm` 3a, `/quick-change` "malformed →
  absent", `/brainstorm-ba` "unrecognised → legacy → tracker create", `/prime`'s next free Task).
  Only a **readable** backlog without a matching row keeps today's per-command fallback (a key with
  no `Jira` cell → the issue itself, `/qa-verify` item 2, `/brainstorm` path 2).
- **R2 `tracker`** — the backlog file plays no part: not read for selection, criteria or
  suggestions, never written. Work comes from the tracker by key; requirement work goes to
  `/brainstorm-ba`. No `MISSING backlog`, no `/setup:create-backlog`, `/check-backlog`,
  `/update-backlog`, `/setup:delivery-plan`, `/jira sync|draft|send|resync` or `/github-sync` cue.
  Ad-hoc issue operations stay (`/jira create|update|search|comment|link|transition`,
  `/create-task`).
- **R3 `none`** — no plan anywhere: as R2 for the backlog, and no tracker queue is offered as the
  plan; topics are explicit. Ad-hoc keys still work when a tracker is configured.
- **R4 `legacy`** — today's file-presence behaviour, byte-for-byte where the contract tests pin it.
- **R5 `invalid`** — as R3 for the backlog (no read, no write) plus the `repair` line, printed once.
- **R6 writes** — every write to `.agents/backlog.md` or `.agents/backlog/**` re-runs the op at write
  time and writes only under `local` or `legacy`; otherwise the report line reads
  `Backlog: plan owner <owner> — no backlog write`.

**Fail-safe.** Only a well-formed `owner` answer can confirm `legacy`. A missing resolver, a
non-zero exit, or output without the three lines (a pre-#460 `backlog-source.sh` refuses the
unknown op `owner`; a partial `/maintain:sync-from-starter` may keep or skip single files) → the
consumer treats the owner as `invalid` with
`repair=plan-owner resolver missing or older than this command — run /maintain:sync-from-starter`
(R5: no backlog read or write). `plan-owner.mjs` does this for every script; a command text that
gets no well-formed answer does the same.

## The gate paragraph

Every decision site in a command text carries one paragraph of one shape:

**Plan owner** — `bash .claude/lib/backlog-source.sh owner` (rules: `.agents/reference/plan-owner.md`): `<site-specific consequence per owner>`.

A command with an `allowed-tools` frontmatter line lists `Bash(bash .claude/lib/backlog-source.sh owner)`
in it. The gate is added next to the existing text, which stays as the `local` / `legacy` behaviour.
`.claude/lib/tests/plan-owner-contract-test.sh` checks every site and reruns the inventory of
files naming `.agents/backlog.md`.

## Consumers

| Consumer | Sites | Under `tracker` | Under `none` / `invalid` | Under `local` |
|---|---|---|---|---|
| `/setup:start` Phase C | plan-owner paragraph, greenfield 6–11, brownfield 4–5 | the saved route: `/prime-ba` → `/brainstorm-ba` → `/jira create` (tracker jira) or `/create-task` (github) → `/start-task <KEY>` → `/maintain:checks-verification` → `/qa-verify <KEY>`, in place of the *(local plan)* steps | the *(local plan)* steps omitted; `/brainstorm <topic>` named | today |
| Generated `CLAUDE.md` route (`/setup:create-CLAUDE_MD`) | `**Flow:**` line | the Jira-led Flow line | the Flow line without the backlog and sync steps | template line as today |
| `/prime` | Step 7, report | one `Plan owner` line: owner, knowledge readiness, next `/start-task <KEY>` | owner, readiness, next `/brainstorm <topic>`; `invalid` → repair line under Warnings | owner, readiness, next `/brainstorm` (next free Task); file missing or unreadable → next `/setup:create-backlog` or the repair (R1) |
| `/prime-qa` | report | criteria source: the live issue | spec paths (and ad-hoc keys) | the Task's current criteria |
| `/prime-ba` + `prime-ba.mjs` | load, cues, `MISSING` | an `OWNER` row; no backlog layer, no `backlog-file` item, no `MISSING backlog`; next `/brainstorm-ba`; `extract backlog` prints `plan owner tracker — .agents/backlog.md is not the plan` | same with `none` / the repair line | today; absent → `MISSING backlog — /setup:create-backlog` (R1) |
| `/brainstorm` | format detection, paths 0/2/3/3a, a′ write, write-back promise, split-off, product-fit skip, AC | paths 0 and 3 off; a Task id stops; a key → the issue itself, no write-back; empty → 3a's tracker branch whatever the file | paths 0 and 3 off; empty → ask for the topic | today; absent → name `/setup:create-backlog`, not 3a |
| `/recon` | selection, agent D | as `/brainstorm`; agent D answers from the tracker | agent D skipped | today; absent → name `/setup:create-backlog` |
| `/quick-change` | Task entry, Phase 6 write | Task entry off (Task id stops); no write-back | Task entry off; no write-back | today |
| `/brainstorm-ba` | format, env line, verification, register changes, Step 9 table | `backlog=not the plan` in the env line; Step 1 keeps the Requirements and Decisions surfaces and the tracker and code — only the local Task source and the reads that depend on it drop; a register change routes to `/discover` update mode; Step 9 takes the no-backlog rows | same | today; a missing, empty or unrecognised file → `/setup:create-backlog` (or the repair) first (R1) |
| `/meeting-notes` | next step | `/brainstorm-ba <note>`, not `/update-backlog` | `/brainstorm-ba <note>` | today |
| `/discover`, `/architect`, `prd-contract.md` §7 | the "before a backlog exists" register exception, reconcile lines, Next steps | the exception reads "while the plan owner is not `local` (legacy: while no backlog exists)"; no `/setup:create-backlog` / `/update-backlog` cue; next `/brainstorm-ba` | same | today |
| `/setup:create-backlog`, `/check-backlog`, `/update-backlog`, `/setup:delivery-plan` | precondition; re-check before each write phase, agent spawn and hand edit of `delivery-plan.md` | refuse: `plan owner is tracker — the tracker owns the plan; take requirement work to /brainstorm-ba` | refuse naming `none` / the repair line | today |
| Backlog scripts: `backlog-check.mjs` (`--write` on the repo backlog, `--record-review`, `--review-gate … --unchecked`, `--carry-capture`, `--carry-review`), `backlog-migrate.mjs --write`, `delivery-plan.mjs --write` and `--set-profile`; `backlog-drift.mjs` (every op, exit 3); `jira-adopt.mjs stage`, `backlog-install.mjs install` / `recover` | write entry points (`--candidate` writes, read modes and `--print-profile` stay open; `jira-adopt.mjs verify` / `build` write only into the candidate) | exit 1, `refused: …`, nothing written | same | today |
| `/jira` sync, draft, send, resync, adopt, ba-create | Flow H/H1/H2/I/J, ba-create | Flows H, H1, H2, I, J refuse (R2); ba-create proceeds whatever the file | same | today; ba-create stops (`/update-backlog`), also when absent → name `/setup:create-backlog` |
| `/github-sync` + `github-sync.mjs` | every mode | refuse (command and script, exit 1) | same | today |
| Late writes: `/plan-feature`, `/execute`, coder prompt | write-back | R6: no write; report `Backlog: plan owner tracker — no backlog write` | same | today; absent → report names `/setup:create-backlog` instead of a silent no-op |
| `/plan-feature` reads | requirements-spec stop, `Relates` read, the title fallback of the write-back | the `Relates` rows and the title match are not read; a requirements spec's Tasks go to the tracker | same; "no plan — design them as topics" | today |
| `/qa-verify` | AC source items 1, 3, 6 | items 1, 3, 6 off; keys → live issue criteria; a Task id stops | same | today |
| `/setup:regression` + `regression/catalog.mjs` (`backlogOf`), `regression/crosscheck.mjs` | `MODE=gaps`, claim resolution, baseline Tasks | `MODE=full`; `backlogOf` → null with reason `plan owner tracker`; baseline Tasks via `/create-task` | same | today |
| `/tasks-status` | tracker `none` branch | tracker list as today; local rows never joined | owner `none`/`invalid` + tracker `none` → no tracker part, teams only | tracker `none` → backlog rows as today |
| `/start-task` | github synced row | always the issue | same | today |
| `/start-team` | none | no change (reads no backlog file) | — | — |
| `/create-task` | backlog refusal, tracker `none` route | no sync cue for a Task id or marker | owner `none`/`invalid`: keep the draft, `/brainstorm <draft>` | today (`/update-backlog`) |
