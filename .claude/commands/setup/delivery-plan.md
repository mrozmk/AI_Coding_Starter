---
description: Plan agent teams on machines from the reviewed .agents/backlog.md — waves (which Tasks start together, on which machine, in what merge order), CORE on one machine, and working days / weeks / sprints labelled as an assumption; no calendar, no money
argument-hint: "[plan] [--unchecked]"
allowed-tools: Bash(bash .claude/lib/backlog-source.sh owner)
---

# Delivery Plan: Waves per Machine and Team

## Input: $ARGUMENTS

## What this produces

One generated file, computed and analysed: `.agents/backlog/delivery-plan.md` — the waves (which
Tasks can start together, on which machine and team, in what merge order — a proposal for the
Supervisor's batches), CORE on the designated machine, the join day and when the development is
done (CORE + MUST), in working days, weeks and sprints at a pessimistic and an optimal velocity per
team, labelled as an assumption until calibrated.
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

**Plan owner** — `bash .claude/lib/backlog-source.sh owner` (rules: `.agents/reference/plan-owner.md`), first, and again before every write — `--set-profile`, `--write` and any hand edit of `.agents/backlog/delivery-plan.md` (R6; the script refuses too): `tracker` → stop: "plan owner is tracker — the tracker owns the plan; take requirement work to /brainstorm-ba"; `none` → stop: "plan owner is none — this project keeps no plan; record a local owner with /setup:start --rerun first"; `invalid` → stop with the `repair=` line; `local` and `legacy` → the preconditions below.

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

## 1. Machines and teams

The plan models agent teams on machines: each machine runs up to its team limit of teams, every
team is a full-rate slot (throughput adds per team), CORE runs on the one CORE machine, then MUST
on every machine. Machine ids in the committed profile are neutral — `M1`, `M2` … — private
machine and team names stay in each clone's `.agents/memory/user-profile.md`.

1. **Read the block.** `node .claude/lib/delivery-plan.mjs --print-profile` prints the effective
   `delivery` block in the machines shape — a legacy block (people and sessions: `mode`, `solo`,
   `team`) converted; it reads no backlog, so it works while step 0 still reports errors. Exit 2
   → print its output and stop: fix the profile first. Relay the stderr conversion notice
   (`legacy delivery block … converted — dropped: …`) when it prints one.
2. **This machine's limit.** When `.agents/memory/user-profile.md` has a `## This machine` section
   with a `Team limit: <n>` line, take only the number `n` — never a host or team name; nothing
   from that file is written or printed.
3. **Ask once** with `AskUserQuestion`, two questions in the one call:
   - **Machines** — the recommended option keeps the stored or converted list, shown as
     `M1 (Tech Lead, CORE) × 3 teams — confirmed · M2 (developer) × 2 teams — what-if`;
     **One machine** — this machine alone with `n` teams (or 3); **Other** — free text: team counts
     per machine, the CORE machine, roles, velocity pessimistic / optimal (points per team per
     sprint), sprint days, and whether the velocity is calibrated (then from which finished
     batches).
   - **Which machine is this one?** — options the stored or converted ids (at most three, plus
     **Do not confirm now**); with more machines, or a machine the first answer adds, the owner
     types the id through **Other** — the question text lists every id.

   Resolve the typed or chosen id against the **final** list from the first answer: an id not in
   it → ask that one question again; an id whose limit the question did not show (a new machine, no
   `Team limit` line) → ask once to confirm the exact pair (`M4 × 6 teams`); declined →
   unconfirmed.
4. **The confirmed pair.** The machine confirmed in the second answer is written with **the limit
   shown in that answer** (`teams` = `n`, or the count of the pair confirmed in step 3 when there
   is no `Team limit` line), whatever the first answer listed for it:
   the confirmed machine's teams are the limit its owner confirmed.
   Print the pair to be dated before writing.
5. **Write.** Put the answers into `$SCRATCH/delivery-answers.json` —
   `{ "machines": [{ "id", "role", "teams", "core" }], "velocity"?: {…}, "confirm"?: "M<k>", "today": "<date +%F>" }`,
   ids `M1…` only — and run
   `node .claude/lib/delivery-plan.mjs --set-profile "$SCRATCH/delivery-answers.json"`. Exit 2 →
   print it and ask again for the named value only. Never edit the `delivery` block by hand or
   with `jq`: the script keeps every other profile block byte for byte.

A machine keeps its confirmation only while its id and team count are unchanged; only its owner,
on that machine, confirms it. An unconfirmed machine is planned as **what-if**. `$SCRATCH` = the
session scratchpad, never `/tmp`, never the repo.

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

The JSON carries `config`, `summary`, `warnings`, `phases`, `schedule`, `sprints`, `outside`
(per open outside row: `firstDay` — the day the first Task that needs it starts — and
`canStartDay` — the day the last Task it waits for ends), `waves` (per wave its Tasks with
machine · team, status, own predecessors and merge order) and `width` (the ready, collision-free and slot counts at the join and the colliding pairs, with `coverage` of the `## Shared places` register and `untouched`, the MUST product Tasks without a `**Touches:**` line); `summary.confirmedOnly` (null,
durations, or an unavailable reason) and `summary.coreCompare` (only with `--compare-core`).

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

- machines and teams (one line, what-if machines marked);
- the CORE machine and the CORE duration;
- the waves — how many, and the first two with their Tasks and machines;
- the join day;
- the closing audits' start days and each recurring occurrence's day (pessimistic / optimal), from
  the schedule — none planned → one line saying so;
- development done (CORE + MUST) — days / weeks / sprints, pessimistic and
  optimal — on all machines and on the confirmed machines only;
- the duration label (assumption or calibrated);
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
- To compare machine counts without touching the profile, run the script with `--machines
  <teams,…>` (every such machine is what-if) and no `--write`; `--compare-core` adds CORE on one
  machine vs two.
- The waves are a proposal for the Supervisor's batches; `/start-team` checks claims and
  availability at each start. Starting teams is never automatic.
- A `BLOCKED` Task is scheduled like any other and named in a warning: the plan assumes its
  blocker is cleared before the Task's start day. An outside row is never scheduled: the plan
  only prints when it is needed and when it can start, and warns when the two leave no time.
- This command only plans. `/setup:create-backlog` details the Tasks; a Task added later by
  `/update-backlog` under `**Detail:** full` gets its criteria in that run.
