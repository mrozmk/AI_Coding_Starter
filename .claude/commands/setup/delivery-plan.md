---
description: Plan parallel sessions from the reviewed .agents/backlog.md — the order per person and session, the CORE phase (Tech Lead alone or + 1) and working days / weeks / sprints at two velocities; no calendar, no money
argument-hint: "[plan] [--unchecked]"
---

# Delivery Plan: Order per Person and Session

## Input: $ARGUMENTS

## What this produces

One generated file, computed and analysed: `.agents/backlog/delivery-plan.md` — who builds which
Task in which order, how long CORE takes for "Tech Lead alone" and "Tech Lead + 1", the day the
team scales, when the development is done (CORE + MUST), each in
working days, weeks and sprints at a pessimistic and an optimal velocity.
`.claude/lib/delivery-plan.mjs` computes it; `@delivery-analyst` writes its `## Analysis` region.

The Tech Lead runs it, after `/setup:create-backlog` (which details and reviews the backlog) — and
after `/check-backlog` when the backlog changed since. It runs steps 0, 1, 3, 4, 5; a `plan`
argument is accepted and ignored. `--unchecked` proceeds past a missing or stale review and records
the skip (step 0.3).

<HARD-GATE>
This command writes the skip field step 0.3 writes under --unchecked, the generated regions of
`delivery-plan.mjs --write`, `.agents/backlog/delivery-plan.md` and the `delivery` block of
`.claude/project-profile.json` — never an Epic file, the Task table, the Epic map, a heading, the
`**Detail:**` value or a review record, never code. A finding about the backlog goes through
`/update-backlog`.
</HARD-GATE>

---

## 0. Preconditions

1. `/prime` ran and `.agents/backlog.md` exists — otherwise say which and stop.
2. `node .claude/lib/backlog-check.mjs` exits 0. Errors → print them verbatim and stop; a
   `regression tag:` error → stop: run /setup:create-backlog — it tags the criteria. A pre-Scope
   backlog (`Wave` / `Slice` columns, no `Scope`) and a backlog with its criteria still in
   `backlog.md` are among those errors: print the checker's message, which names
   `node .claude/lib/backlog-migrate.mjs --write`, and stop. `COULD is retired` from the checker →
   stop: run `/update-backlog` (it retires the COULD Tasks in one reviewed change). Warnings → keep
   them for the report.
3. **Review gate.** `node .claude/lib/backlog-check.mjs --review-gate /setup:delivery-plan` (add
   `--unchecked` when the argument has it). Exit 1 → print its output verbatim and stop: the
   review is **none** (no review baseline, a partial review without one, or a `revise` /
   `rethink` review) or **stale** (the backlog or an input it read changed since the baseline), or
   the backlog's format is refused. Exit 0 → continue; with `--unchecked` on a none or stale review
   the helper has written ` · unchecked: <date> by <who> via /setup:delivery-plan` onto the
   `**Last check:**` line, and the state stays none / stale for step 3. Fresh means a recorded
   review baseline (`.agents/backlog/review-baseline.json`): a whole `detail` review that ended
   `ship`, unchanged since; a `structure` backlog has none (run `/setup:create-backlog`, it resumes
   at the criteria). A scoped review that found no baseline authorizes
   nothing, a `revise` / `rethink` one clears it, a stale one is refused — each like a missing one;
   a scoped review that maintained an existing baseline leaves it fresh (the last line's `scope:`
   is only the audit of that run).

## 1. Team mode

Read `.claude/project-profile.json` → `delivery` (absent file or block = the script's defaults).
Ask once with `AskUserQuestion` — two questions in the one call. Each label shows the effective
numbers — the stored ones, else the defaults below.

**Team mode** — the recommended option is the stored `mode`, else `team`:

- **Team** — the Tech Lead alone builds CORE on up to 3 sessions (with one developer when that cuts
  CORE by at least 20 %); then 2 developers × 3 sessions, the Tech Lead on 2 sessions at the share
  answered in the second question.
- **Solo** — one person, 3 sessions, all phases.
- **Other numbers** — free text: mode, developers, sessions per person, velocity (points per person
  per sprint, pessimistic / optimal), sprint length in working days.

**The Tech Lead's share after CORE** (team mode; a Solo answer ignores it) — how much of a full
developer the Tech Lead still builds once the developers join. The recommended option is the stored
`team.tl_scale_share`, else Half:

- **Half (0.5)** — building and leading (reviews, decisions, unblocking) in equal parts; the usual
  case with two or more developers.
- **Full (1)** — the Tech Lead builds like any developer; a Tech Lead + 1 team.
- **Quarter (0.25)** — mostly leading; a larger team.
- Other — a number above 0 and at most 1.

Write the answer into the profile with `jq --arg/--argjson`, merging into the existing object and
keeping `schema` and every other block (the `/setup:teams` rule). **Team** writes `delivery.mode`
and `delivery.team.tl_scale_share`; **Solo** writes only `delivery.mode`; other stored numbers
stay. **Other numbers** writes `mode`, the share from the second question (team mode) plus the
keys the answer names, into their place in the block — `velocity.pessimistic`,
`velocity.optimal`, `velocity.sprint_days`, `solo.sessions`, `team.developers`,
`team.developer_sessions`, `team.tl_core_sessions`, `team.tl_scale_sessions`,
`team.core_developers` (`auto`, `0` or `1`). The share has one source: the second question. An answer that does not map to these keys → ask again
for that value only.

```bash
jq --arg mode team --argjson developers 3 \
  '.delivery = ((.delivery // {}) * {mode: $mode, team: {developers: $developers}})' \
  .claude/project-profile.json > "$SCRATCH/profile.json" && mv "$SCRATCH/profile.json" .claude/project-profile.json
```

No profile file → create `{"schema":1,"delivery":{…}}` with the answered keys only. `$SCRATCH` =
the session scratchpad, never `/tmp`, never the repo.

## 3. Plan

```bash
node .claude/lib/delivery-plan.mjs --write
```

Exit ≠ 0 → print its output verbatim and stop (exit 1 = the backlog has errors or is a legacy
work-package backlog; exit 2 = a profile that is not valid JSON or an invalid `delivery` value, named
in the message — fix the profile and rerun from step 1). Nothing is written in either case.

When step 0.3 found the review state **none** or **stale**, add one line directly under
the `**Backlog:** …` header line of the plan file (Edit):

```
**Backlog review:** none | stale
```

Then the analyst's input:

```bash
node .claude/lib/delivery-plan.mjs --json > "$SCRATCH/delivery-plan.json"
```

The JSON carries `config`, `summary`, `warnings`, `phases`, `schedule`, `sprints` and `outside`
(per open outside row: `firstDay` — the day the first Task that needs it starts — and
`canStartDay` — the day the last Task it waits for ends).

## 4. Analysis

Spawn `@delivery-analyst` (read-only) with:

```
PLAN:    $SCRATCH/delivery-plan.json
BACKLOG: .agents/backlog.md
```

Write its returned Markdown between `<!-- analysis:begin -->` and `<!-- analysis:end -->` of
`.agents/backlog/delivery-plan.md` (Edit; the markers stay, the placeholder line goes). Agent
failed, unavailable or returned something other than the four headings → the region reads
`_Analysis not written — <reason>._` and the report says so.

## 5. Report

In the project's communication language:

- mode and team (one line per phase, with the Tech Lead's share after CORE);
- CORE duration for "Tech Lead alone" and "Tech Lead + 1", the recommendation and the rule or
  override that decided it;
- the join day;
- the closing audits' start days and each recurring occurrence's day (pessimistic / optimal), from
  the schedule — none planned → one line saying so;
- development done (CORE + MUST) — days / weeks / sprints, pessimistic and
  optimal;
- what other teams need to know, from the plan's `## Needed from other teams`: per outside row
  the day it is first needed and the day it can start (none → one line saying so);
- every warning of the plan verbatim, then the checker warnings from step 0;
- the backlog review state when it is not fresh;
- the three most useful points of the analysis;
- one closing line: the plan is a forecast computed from the Task sizes and the stated velocity,
  not a commitment.

Shape cap: this skeleton — unless a warning needs its Task ids, which are never compressed.

---

## Notes

- Re-run after every structural backlog change (`/update-backlog`, a resize, a Scope move). The
  plan file is generated and never hand-edited; its header carries the backlog's full fingerprint
  (`backlog.md` with its `Status` cells, and the Epic files — not the review fingerprint), so a plan older than the backlog is visible.
- The script is the only scheduler of the workflow; the backlog itself holds no lanes, waves or
  durations.
- To compare team variants without touching the profile, run the script with flags and no
  `--write` — `--mode`, `--developers`, `--core-developers`, `--sessions`, `--tl-share`.
- A `BLOCKED` Task is scheduled like any other and named in a warning: the plan assumes its
  blocker is cleared before the Task's start day. An outside row is never scheduled: the plan
  only prints when it is needed and when it can start, and warns when the two leave no time.
- This command only plans. `/setup:create-backlog` details the Tasks; a Task added later by
  `/update-backlog` under `**Detail:** full` gets its criteria in that run.
