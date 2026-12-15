---
description: Apply post-baseline scope changes (meeting notes, specs, discovery, decisions said in chat) to the PRD register AND .agents/backlog.md in one reviewed, validated write — protects work in progress, shows impact before acceptance, records one D-n
argument-hint: "[<note | spec | docs/discovery.md | .agents/backlog/adoption/<KEY>.md> …] — empty = every pending source | --drift"
allowed-tools: Bash(node .claude/lib/regression/catalog.mjs:*), Bash(node .claude/lib/backlog-migrate.mjs:*), Bash(bash .claude/lib/backlog-source.sh owner), Bash(node .claude/lib/backlog-drift.mjs:*), Bash(node .claude/lib/jira-adopt.mjs:*), Bash(node .claude/lib/backlog-install.mjs:*), Bash(node .claude/lib/jira-search-read.mjs:*), mcp__atlassian__jira_search, mcp__atlassian__jira_get_project_issue_types
---

# Update Backlog: Scope Change → Register + Backlog

## Input: $ARGUMENTS

<HARD-GATE>
No file is written until (a) the clarification loop resolved every intent, (b) the user approved
the preview, (c) the candidate set passed `node .claude/lib/backlog-check.mjs --candidate
.agents/.pending-update --write` (the COULD retirement's `backlog-migrate.mjs` runs only on that
candidate, never on the installed backlog), and (d) every target's original hash (or absence) is unchanged
since it was read. Cancel at any gate deletes `.agents/.pending-update/` and writes nothing else.
When `.claude/regression.json` exists, condition (c) also needs `node .claude/lib/regression/catalog.mjs --backlog --candidate .agents/.pending-update` to pass (regression.md §16.5).
Two writes of Drift mode are exempt, and only these: the watermark `record` of a clean or settled
interval, and the `sync --write` of a sync-only interval — the script validates that sync against
the candidate checker and re-reads `backlog.md` before its atomic write.
An adoption run (### Adoption source) also needs `jira-adopt.mjs verify` and `build` clean,
condition (c) with `--adoption`, and installs and recovers only through
`node .claude/lib/backlog-install.mjs`.
</HARD-GATE>

**What this is.** The **only** structural writer of the Task table and the Epic map of
`.agents/backlog.md` after it exists (and, for scope, of the register in `docs/PRD.md`). It also
writes the Epic files `.agents/backlog/E<n>-<slug>.md` — Task headings, Summary lines, Goal / scope
lines, criteria and `**Mockups:**` lines; `/setup:create-backlog`'s stage 2 writes Goal / scope lines, criteria and `**Mockups:**` lines
there too, never the table. `/check-backlog` and `/jira resync` route their changes through this
command's apply phase. It never writes `Status` of a row with a Jira key, any `Jira`
cell, `.agents/jira/`, or `**Last check:**` — except an adoption run (### Adoption source): the
verified bindings of an approved candidate — the adopted rows' and slice Epic's `Jira` cells,
appended `adoption.md` rows, the receipt; never a `Status` of another keyed row. It never
regenerates Epics, never renumbers an id and never puts emoji markers in table cells.
When `.claude/regression.json` exists, the catalog files of the scenarios it edits are a write target too, written only under the validated `catalog.path` (regression.md §16.5).

**Precondition:** `/prime` ran this session. `.agents/backlog.md` and its PRD exist (the backlog header's `**Source PRD:**`, `docs/PRD.md` only when the header has none — every `docs/PRD.md` below means that path) — else
point at `/setup:create-backlog` / `/discover` and stop.

Questions and the preview in the project's communication language; every artifact text in English
(source quotes verbatim, original language).

---

## Phase 0 — Pre-flight

**Plan owner** — `bash .claude/lib/backlog-source.sh owner` (rules: `.agents/reference/plan-owner.md`), first, before step 1, and again right before Phase 8's write (R6): `tracker` → stop: "plan owner is tracker — the tracker owns the plan; take requirement work to /brainstorm-ba"; `none` → stop: "plan owner is none — this project keeps no plan; record a local owner with /setup:start --rerun first"; `invalid` → stop with the `repair=` line; `local` and `legacy` → the update below. A register-only change under a non-local owner goes to `/discover` update mode.

1. **Interrupted write.** A manifest with an `adoption` key →
   `node .claude/lib/backlog-install.mjs recover` (a manifest with `regression/` targets: Phase 0's
   catalog containment check below first), before any adoption precondition or judging the
   installed `adoption.md`. A line ending
   `architecture changed: close, then the architecture reconcile` → delete the pending dir without
   the review or any `record`, then the architecture reconcile of the new version; otherwise by its
   first word: `untouched` → discard (`node .claude/lib/backlog-install.mjs discard`) or redo ·
   `installed` / `rolled-forward` → Phase 8 step 5's catalog check, then step 6 · `unexpected` /
   `damaged` → stop, keep the dir. Every other manifest:
   `.agents/.pending-update/manifest.json` exists → remove every leftover
   `<target>.tmp` first, then classify each target the manifest lists by its current hash:
   = `original` → untouched (absence counts as the original of a new Epic file); = `candidate` →
   installed (absence counts as the candidate of an Epic file the run removed); anything else →
   `unexpected`. A target whose original and candidate hashes are equal (an Epic file the run did
   not change) counts as either.
   - all `original` → offer *discard* or *redo*;
   - all `candidate` → **finish** from Phase 8 step 5 (verify, checker, remove the dir);
   - every finish reads the same `.agents/.pending-update/mockups.json` for its Phase 8 report, so a
     recovered run reports the list the interrupted one built (the installed tree can no longer
     show a removed link);
   - a mix of `original` and `candidate` → **finish** the install: Phase 8 steps 2–6 for every
     target still `original` — never discard (the candidate set is complete, validated and
     rendered, so rolling forward always reaches one consistent state);
   - any `unexpected` → stop, name each such target with manual instructions and keep the dir.
   - When `.claude/regression.json` exists, catalog targets are classified the same way; before rolling forward a manifest holding them, rerun `node .claude/lib/regression/catalog.mjs --backlog --candidate .agents/.pending-update` (containment; an error → stop and keep the dir — regression.md §16.5).
   - **Architecture digest.** A manifest that lists `docs/architecture.md` as a read-only input is
     re-checked against it only when the transaction is **untouched** (no installed target differs
     from its original): a different digest → stop and keep the dir, "the architecture changed
     during the run — discard and re-run `/update-backlog`". A partly or fully installed
     transaction is rolled forward by the rule above — never discarded; its step 5 then compares
     installed = candidate bytes only (the checker's coverage against the new architecture would
     block the recovery it must allow), the transaction closes, and the run continues straight
     into the architecture reconcile of the new version before any review or `record`.
   - **Adoption agreement.** The manifest's read-only `.agents/backlog/adoption.md` input is
     re-checked the same way. Untouched transaction + a changed agreement → stop and keep the dir,
     "the adoption agreement changed during the run — discard and re-run `/update-backlog`". A
     partly installed transaction + a changed agreement: before rolling forward, rerun
     `node .claude/lib/backlog-check.mjs --candidate .agents/.pending-update` against the current
     `adoption.md`; an error (a pending target writes a now client-owned field) → stop, keep the
     manifest and the dir, and name the conflicting targets: "the adoption agreement changed during
     an interrupted write — <targets> carry client-owned fields; resolve by hand
     (.agents/reference/jira-adoption.md)". No error, or a fully installed transaction → rolled
     forward by the rule above (never discarded), the transaction closes, and the run then stops
     before any review or new write: "the adoption agreement changed during an interrupted write —
     re-run `/update-backlog` against the new agreement".
   **Completion journal.** After `.pending-update`, `.agents/.update-after.json` exists → an earlier
   run installed its write and did not finish its after-actions: resume the ones not in `done`, in
   order carry → `record` → review (a carry that finds the baseline already maintained reports
   it; a `record` of the same rev rewrites the same entry; an unstarted review is offered, not
   started), then remove the journal and `.agents/.update-carry.json`. The scripts never read the journal — its actions are their
   own calls.
2. **Revisions.** Read the PRD header `**Current:**` and the backlog header `**Scope rev:**`. Register
   ahead, or `node .claude/lib/backlog-drift.mjs arch --json` has intents → **reconcile mode**
   (below) runs first.
3. **Pending Jira refreshes.** List every `**Jira refresh:** <key> pending` entry in the PRD
   `## Change log` (informational — closed by `/jira send` / `/jira update`, never here).
4. **COULD retirement.** The checker prints `COULD is retired` (a live Task still has `Scope`
   `COULD`; the scope is retired — Scope is `CORE` or `MUST`) → this route runs before any source:
   1. **Protection first**, by the Protection rule below, for every live `COULD` Task and every
      open closing audit — the live status read by key form: a Jira key through the `brainstorm.md`
      Step 0 a′ refresh; a GitHub `#n` cell (with or without ` (unverified)`) through
      `bash .claude/lib/team-tracker.sh item-status <key> --out <file>` (read-only; `state`
      `CLOSED` → protected whatever the board `status` says). A status that cannot be read → the
      Task counts as started / protected. Every protected id goes into `--started`.
   2. **Dry run:** `node .claude/lib/backlog-migrate.mjs --started <ids>` (no `--write`) lists the
      Epics still to decide, one line each (`E2: E2-3, E2-4 — decide in or out per Epic with
      /update-backlog`). The started Tasks become `MUST` with no question; list them.
   3. Ask **one question per Epic** with not-started `COULD` Tasks — **in** (every one becomes `MUST`)
      or **out** (every one is withdrawn). Recommend **in** when one of the Epic's Tasks is the only
      live tracer of an active `R-n` or `NFR-n`, **out** otherwise.
   4. **Coverage over all answers at once** (every surviving Task and outside row): an `R-n` an out
      answer leaves untraced → the `withdraw-requirement` question; withdrawn, the requirement goes
      to the PRD's non-goals with `dropped per D-k (COULD retirement)`. An `NFR-n` left untraced
      (an architecture quality — this command never writes one) → re-ask that Epic with the
      consequence named: in, or stop with "needs `/architect` first".
   5. **Phase 6 order:** the register edits, then
      `node .claude/lib/backlog-migrate.mjs --candidate .agents/.pending-update --started … --could-in … --could-out … --write`,
      then the checker's `--candidate --write`. A protected closing audit the migrator names (`closing audit <id> is
      BLOCKED` / `is protected`) → the existing protected-audit question (Quality Tasks below).
   6. **One `D-n`** of kind `scope`: `Decision` = the per-Epic answers, `Tasks` = every retired
      `COULD` id, `Jira refresh` = the keys of every keyed Task the retirement changes — promoted,
      withdrawn, or a closing audit whose `Depends on` it extends (the migrator prints them as
      `tracker refresh:`).
   **Joint route:** reconciliation pending too (step 2) → both go into one candidate: load the
   pending reconciliation first, collect the retirement decisions against the resulting Task set,
   fill the reconcile-mode `D-n` and add the retirement `D-n`; one validation, one install (a
   reconcile candidate that keeps a live `COULD` row fails the checker).

### Reconcile mode

Every `D-n` of kind `scope` above the backlog's `Scope rev` whose `**Tasks:**` line is `—` was
written by `/discover`, which never edits the backlog. Build intents from its `**Affects:**`,
**reusing the ids it already defined** (never supersede again): a superseded `R-n` → unprotected
Tasks tracing it re-trace to the successor, protected ones get a `delta-linked` Task, and every
`X-n` row of `## Outside the dev backlog` tracing it re-traces to the successor; a withdrawn `R-n`
→ a `withdraw-task` question per live Task and a question per `X-n` row tracing it (does the row
stay); an added `R-n` → an `add` Task (or an `outside-add` row when another team delivers it). This run then
fills that `D-n`'s `**Tasks:**` / `**Jira refresh:**` lines instead of writing a new `D-n` for it.

### Architecture reconcile

`docs/architecture.md` is a source only when its header (the lines before its first `## `
heading) reads `**Status:** reviewed`; a draft, a missing status line or `docs/architecture.draft.md`
is never read — `arch` prints `architecture not reviewed — not a source` and the reconcile adds
nothing. `node .claude/lib/backlog-drift.mjs arch --json` prints the digest (its `digest` field,
`sha256:<12 hex>`; text mode prints it as the `architecture:` line) and the intents; each maps to a
Phase 3 kind:

| `arch` intent | Phase 3 |
|---|---|
| intent `retrace` / `drop-trace` | `edit` of an unprotected Task (its `Traces` cell and its block's meta line) or of an `X-n` row — the successor chain resolved to its terminal row |
| intent `delta-linked` | `delta-linked` — a protected Task keeps its trace as history, a new Task `Relates:` it and traces the terminal |
| intent `add` | an active quality nothing traces → the placement question: a Task, or an outside row |
| intent `question` | a withdrawn quality on an unprotected Task, or a tech Task left with no trace → Phase 4 question |
| intent `retire-legacy` | a register intent, always asked: the PRD §6 row becomes `superseded by NFR-m per D-k` |
| a tracker-started Task — found by this command, not by `arch` (below) | a blocker in the preview, nothing written |

Protected Tasks stay byte-identical (the checker's history rule keeps their inactive `NFR-n` /
`AD-n` trace as a warning). An intent carrying `tracker: <key>` is resolved by the Protection rule
(Phase 3) on the live status first: not started → applied as for an unprotected Task; started (or
the tracker unreachable) → the history rule cannot keep its trace (it reads only the row), so the
run stops before the write with `<id>: protected by <key>, not by its row — the trace cannot be
kept as history`: the row's owner brings its `Status` / `Ref` in line with the tracker, then
`/update-backlog` runs again. After the Operator approves a `retire-legacy`, write the PRD row
into the candidate and run `node .claude/lib/backlog-drift.mjs arch --candidate .agents/.pending-update --apply`
(it writes the deterministic `retrace` / `drop-trace` intents and skips those carrying `tracker`),
then `arch --candidate .agents/.pending-update` again — it must print no `retrace` / `drop-trace` without `tracker`;
one carrying `tracker` appears only now, once the PRD row is written, and is resolved by the
live status as above (not started → made in the candidate as `--apply` makes it, then `arch` runs
again; started → the stop line above); the other intents go through Phases 3–4. A second `arch`
over the installed result prints none.

### Adoption source — a staging file

`/update-backlog .agents/backlog/adoption/<KEY>.md` publishes one named Jira slice staged by
`/jira adopt` ([jira-adoption.md → Adopting a named slice](../../.agents/reference/jira-adoption.md#adopting-a-named-slice)).
Phase 0 step 1 runs first, as always. Preconditions: plan owner `local` or `legacy`, a new-format
backlog, no other pending write — `jira-adopt.mjs` refuses each with one line.

An adoption is an already-placed structural intent: its Task rows and bindings come from `build`.
The ordinary story-add steps that allocate an `R-n`, default `Status` / `Jira`, or ask placement do
not run — no new R-n for an adopted Task; an adopted Task keeps its staged `Traces` (a traced
`R-n`, or `—`). Still run: the Quality-Tasks rules, protection, impact, the Phase 7 approval.

1. `node .claude/lib/jira-adopt.mjs check --stage <file>` — exit 1 → show its lines, stop (the
   order author fixes the staging file; this command never edits it).
2. `node .claude/lib/jira-adopt.mjs keys --stage <file>` → JSON `{ project, epicField, fields,
   batches, context }`. Per batch: `node .claude/lib/jira-search-read.mjs jql --project <P> --key …`
   and `jira_search(jql=…, fields=<fields>, limit=50)` paged with `jira-search-read.mjs page` to
   `done`, each batch with its own state file. The members read: `jql --project <P> --epic <KEY>`
   with the staged `**Epic field:**`, paged to `done`. Per `context` project: `jql --project <X>
   --key …`, paged to `done`. A fresh `jira_get_project_issue_types(<P>)` → `--types`. Every result
   is Written to the scratchpad, never printed.
3. `node .claude/lib/jira-adopt.mjs verify --stage <file> --types <f> --batch <state> --page <f>… [--batch …] --members <state> --page <f>… [--context <state> --page <f>…] --out .agents/.pending-update/adoption-verified.json`
   — before the Phase 6 copy. Exit 1 → show every refusal, stop (a refusing verify writes nothing).
   `nothing to adopt` (a replay: every `adopt` row already published)
   → delete `.agents/.pending-update/`, stop. Its reported lines (`changed since staging`, `slice
   Epic … is Done in Jira`, `already adopted`) go to the preview.
4. Phase 6 copy, then `node .claude/lib/jira-adopt.mjs build --stage <file> --verified .agents/.pending-update/adoption-verified.json --candidate .agents/.pending-update --on <today> --dn <next D>`
   — the Task rows, the Epic binding and recomputed `Pts`, the Epic-file headings, the appended
   `adoption.md` rows and the receipt. Its `note: closing audit` lines and the other Quality-Tasks
   rules run as Phase 3 for `add` intents (a protected audit → the Phase 4 question). Exit 1 →
   show its lines, delete `.agents/.pending-update/`, stop (a `staging file changed since verify`
   restarts from step 1).
5. A pending discovery `D-n` (Reconcile mode) is reconciled jointly: an `R-n` an adopted Task
   traces gets that Task — no keyless `add` Task is built for it — and `**Current:**` bumps once.
   The adoption's own `D-n`: kind `scope`, `Sources:` the staging file and its hash, `Tasks:` the
   new ids, `Decision:` the order author's approval words.
6. `node .claude/lib/backlog-check.mjs --candidate .agents/.pending-update --adoption --write` —
   condition (c) of an adoption run (the candidate's own `adoption.md` judged, which may only add
   adopted rows).
7. The preview adds: the new rows, the dispositions by class (adopted · outside by rule · outside by
   decision · duplicate · left the slice), every `changed since staging` line, every edge and its
   resolution, the Epic binding, the recomputed points and every quality-Task change.
8. A Phase 7 correction of the staging file → `node .claude/lib/backlog-install.mjs discard` first
   (own, untouched candidate only), the order author edits and saves the file, then the run
   restarts at Phase 2 — reload, a new `snapshot` — and from step 1 here again (`keys`, fresh
   reads, `verify`). A patch outside the staging file rebuilds with the same verified result.

Phase 6 writes the manifest through `backlog-install.mjs manifest` and Phase 8 installs through
`backlog-install.mjs install` (both below); a replay of a published file ends at step 3.

## Drift mode — `--drift`

What landed since the last check, reconciled with the backlog. Run only in the main checkout,
never in a role session or a team clone, and never by itself — the Supervisor proposes it, the
Operator starts it.

1. `node .claude/lib/backlog-drift.mjs report --json --prs auto --out <scratch>/drift.json`
   (`--drift --prs <file>` passes an offline PR file through instead of `auto`). A refusal (a plan
   owner other than `local` or `legacy` — the `refused: plan owner <owner>` line of Phase 0's gate —
   or a team clone) → print it and stop.
2. **Clean interval** (`clean: true`) → `node .claude/lib/backlog-drift.mjs record --code-root <name> --rev <head>`
   per root, report `clean interval — watermark <sha7>`, stop. **Sync-only interval**
   (`syncOnly: true`) → `node .claude/lib/backlog-drift.mjs sync --from <scratch>/drift.json --write`,
   then `record` per root, report its `Review:` line, stop — no `D-n`, no review started. These two
   are the only writes before a preview (the HARD-GATE exemption).
3. Otherwise the **targeted reading**: records first (the landed plans, specs, QA records,
   `decisions.md`, the PR `## Wrap-up` lines the report cites), code only as the signalled paths'
   `git show`, never `.agents/sources/**` — also not a source path a plan or spec names. Classify
   each signal:

   | Finding | Intent |
   |---|---|
   | satisfied — landed as planned | the sync cells only |
   | split in practice (two plans, or `Backlog impact: split …`) | the protected form of `split`: the landed row stays, a `delta-linked` Task carries the remainder and takes the dependents that wait for it |
   | merge in practice | `merge` of the unprotected rows, else a question |
   | new dependency / obsolete Task / contract shape | `edit` of the unprotected rows, `withdraw-task` question, or a note on the protected ones |
   | partly delivered | Phase 4 question: a `delta-linked` Task, or `WIP` stays |
   | decision bent, unmapped paths | restore the decision, or `needs /architect first` (held for that root) |
   | follow-up, untracked landing | `add` / `outside-add` question |

4. `node .claude/lib/backlog-drift.mjs sync --from <scratch>/drift.json` (dry run) —
   its cell edits join the candidate in Phase 6, and Protection (Phase 3) is judged on the post-sync rows. Phase 2
   takes the report's `backlogSha` as `backlog.md`'s original hash (different → stop, re-run
   `--drift`). Once the sync cells are in the candidate (and tracker-keyed Tasks resolved by the live
   Protection rule), recompute the architecture intents with
   `node .claude/lib/backlog-drift.mjs arch --json --candidate .agents/.pending-update`; they replace
   the earlier ones — a Task this interval delivered is protected now, so it gets `delta-linked`, not
   `retrace`. Phases 3–8 run with these intents as sources; `Sources:` names
   `commits <root>:<a7>..<b7>` and the cited records.
5. The post-install actions — carry, review, `record` of each root whose signals are all settled
   (`needs /architect first`, a held source and an `impact unread` or `pr unresolved` the run could
   not settle keep a root's watermark where it is) — go into the Phase 6 `manifest.json` as
   `after: [...]` with their inputs; Phase 8 step 6 runs them.

**Dispatch order after Phase 0 recovery:** (1) drift (`--drift`), (2) the architecture reconcile
(`arch` has intents), (3) the source queue (Phase 1) — all of them feed one candidate, one preview
and one `D-n`.

## Phase 1 — Sources

- **Arguments** → those paths. Allowed: `.agents/meeting-notes/*.md` (corrections included),
  `.agents/specs/*.md`, `docs/discovery.md`, and `.agents/backlog/adoption/<KEY>.md` — a staging
  file of `/jira adopt`, recognised by its `# Adoption stage:` first line → ### Adoption source.
  Raw `.agents/sources/` files are never a direct source here — they enter through notes or
  `/discover`; staging files are never pending sources (only an argument publishes one).
- **No arguments** → the **pending sources**: the effective source set (notes with their
  corrections applied, `/discover`'s rule) plus `.agents/specs/*.md` and `docs/discovery.md`,
  **minus** every file whose hash (`node .claude/lib/prime-ba.mjs hash <file>` — for
  `docs/discovery.md` the hash of the file without its `**Runs:**` block, for every other path the
  plain sha256 prefix) appears in a `D-n`
  `**Sources:**` line **whose `**Tasks:**` line is filled**. A source only `/discover` recorded is
  still pending (reconcile mode covers it). A changed file is pending again — say which `D-n`
  processed its earlier version.
- **Requirements specs** (`**Kind:** requirements`, written by `/brainstorm-ba`) are a source only
  when their `**Status:**` starts with `Approved`. A `Draft` or `Waiting — <role>` one is skipped —
  from the pending set and as an argument — with one line: "`<path>` is a requirements spec still
  `<status>` — resume it with `/brainstorm-ba <path>`". Design specs keep the rule above.
- **"BA direct decision"** — a decision the user states in chat is a source too; quote it.
- **Missing quality Tasks** — `node .claude/lib/backlog-check.mjs` (read-only) prints a `quality
  Tasks not planned`, a `regression Tasks not planned` or a `regression neither planned nor ruled
  out` warning → `.claude/skills/backlog/quality-tasks.md` is a source too (Phase 3 → Quality
  Tasks), with or without arguments.
- Nothing pending, no chat decision, no missing quality Tasks and no COULD retirement (Phase 0
  step 4) → "nothing to process", stop — unless `--drift` runs or `arch` has intents. A COULD retirement alone goes on to Phase 2 with its
  answers as the run's only change.

## Phase 2 — Load

Read the sources, `docs/PRD.md`, `.agents/backlog.md` and every Epic file in `.agents/backlog/`
(`E<n>-<slug>.md`; `delivery-plan.md` is not one); record every target's sha256. Run
`node .claude/lib/backlog-check.mjs --next-ids` and keep the JSON (next free ids; per Task the
current AC, its source and `nextAc`).
When `.claude/regression.json` exists, also record the sha256 of every catalog file of `catalog.path` (regression.md §16.5).
Record the sha256 of `.agents/backlog/adoption.md` (or `absent`) with the other original hashes — the adoption agreement the Ownership rule (Phase 3) read.
An adoption run records the hashes with `node .claude/lib/backlog-install.mjs snapshot --stage <file> --out <scratch>/adoption-snapshot.json` (the scratchpad, outside the repo — the helper refuses a path inside it).
When the architecture is a source (reconcile mode, Drift mode), record its digest from the
`digest` field of `arch --json`. When the run's intents may all be light (`retag`, `link`, a Status /
`Ref` sync), run `node .claude/lib/backlog-check.mjs --carry-capture --out .agents/.pending-update/carry.json`
as Phase 6 creates the dir — the capture the review carry compares against.
When a source asks to create or rewrite an `R-n`, also read the flow, activity and rule definitions of
`docs/discovery.md` as reference for its `Traces:` (an explicit-note run otherwise never loads
them).

## Phase 3 — Intents

Scan each source for backlog-actionable statements and build
`{kind, target, proposed, requirement, source, source_quote, confidence}`:

- a statement that merely mentions a Task as context is not an intent;
- two sources on one target merge; contradicting values → `confidence: low` + a question with both
  quotes;
- a note decision marked `→ scope` raises confidence; unmarked decisions are scanned the same way;
  a parked item never becomes an `add` without a question.

| Kind | Register (`docs/PRD.md`) | Backlog |
|---|---|---|
| `add` (story) | new `R-n` (next id, `Added: <new Current>`, `Source` / `Quote`) unless the source names an existing **untraced** active `R-n`; its `Traces:` per `prd-contract.md` §5 — active `FL-n.Ak` / `FL-n` / `BR-n` targets, never a new `G-n` | new Task (next id), `Traces` incl. that `R-n`, `Status: TODO`, `Jira: —`, AC from `nextAc`; a story for a critical activity traces that `FL-n.Ak` too (the same-story pair — a requirement-only story for a global rule stays valid) |
| `add` (tech) | none (traces `AD-n` / `NFR-n`; a quality Task — `.claude/skills/backlog/quality-tasks.md` — traces nothing by default (a security or accessibility `NFR-n` may be traced)) | new Task; a quality Task takes its row, Summary and (under `**Detail:** full`) criteria from that file |
| `retag` | none | the AC line's leading tag only, in place — no withdraw / new id, on any Task (protected included) whose criterion lives in its Epic file; a spec-owned criterion is refused with "revise <spec> — /brainstorm <Task id>" |
| `link` | none | add or remove a path on the Task's `**Mockups:**` line in its Epic file, in place (a path replaces a `none — …` line, which never stands beside a path), on any live Task (protected included) — a new line goes after the Task's other label lines, below its `>` meta line; a withdrawn Task → a Phase 4 question (tie to which live Task) |
| `edit` — same meaning | none, or an `editorial` `D-n` for a register wording fix | **unprotected** Task: prose / AC edited — AC text under an existing id is never edited: withdraw it and add a new id |
| `edit` — meaning changed | old `R-n` `(superseded by R-m per D-k)`, new `R-m` with `Traces:` per `prd-contract.md` §5 (untouched legacy lines stay as written) | unprotected Task: `Traces` → `R-m` (plus its `FL-n.Ak` when the story delivers a critical activity — the same-story pair), AC withdraw + new; **protected Task untouched** + a `delta-linked` intent |
| `delta-linked` | the `R-m` from the row above | new Task, `Relates: <protected id>`, `Traces: R-m` (plus its `FL-n.Ak` when the new Task delivers a critical activity — the same-story pair; the protected original's trace does not count for it) (a delta of a delta relates to the original protected Task) |
| `split` | none — replacements **share the original's active traces** | original → `withdraw-task`; k new Tasks with its `Traces`, AC per replacement from `nextAc`; the first replacement takes the original's `Depends on`; every dependent of the original is redirected to the replacement the intent names (default: the last); a redirect touching a protected dependent → question; an `X-n` row naming the original follows it — in `Starts after` → every replacement, in `Needed by` → the first replacement; every replacement takes the original's `**Mockups:**` line |
| `merge` | none — the union of the originals' active traces | originals → `withdraw-task`; one new Task with the union of their prerequisites; their dependents redirected to it; protected dependents → question; an `X-n` row naming an original in `Needed by` or `Starts after` → the new Task; the new Task takes the union of the originals' `**Mockups:**` paths (a `none — …` line is dropped when any original has a real tie; else the first original's line is kept) |
| `withdraw-task` | none | `Task` cell `(withdrawn)`; `Status` → `DONE` / `BLOCKED` **only when the row has no Jira key**; keyed → `Status` untouched + `Jira refresh: <key> pending`; an `X-n` row naming the Task in `Needed by` or `Starts after` drops the id (the checker warns on a withdrawn id left there — the plan would read it as done) |
| `withdraw-requirement` | `R-n` `(withdrawn per D-k)` only if no live Task traces it after this run — otherwise ask: withdraw those Tasks too, or keep the requirement | per the answer |
| `outside-add` / `outside-edit` / `outside-remove` | none (an `edit` meaning change of a traced `R-n` follows the rows above) | an `X-n` row in `## Outside the dev backlog` (next free `X-n`; never renumbered): `Owner`, `Item`, `Needed by` (Task ids or `—`), `Starts after` (the Task ids the item waits for, or `—`; never a wait cycle with `Needed by`), `Traces` (active `R-` / `NFR-` / `AD-` ids or `—`), `Notes`. Removing a row that is the only trace of an active `R-n` / `NFR-n` needs a Task or another row to take the trace, else the checker fails the candidate |
| `move-outside` | none | a non-developer Task leaves the plan by the removal rule above (`withdraw-task` for a protected or an unprotected Task alike); its dependents swap the dependency on it for the Task's own prerequisites, so the order between the remaining Tasks is kept (a swap touching a protected dependent → question), and the withdrawn row's `Chain` cell becomes `—`, so a chain it sat in stays one path; a new `X-n` row lists them under `Needed by`, the Task's own prerequisites under `Starts after`, and takes over the Task's `R-` / `NFR-` / `AD-` traces; the Epic's `Pts` follows the rows that remain |

**A split of a protected Task** — the protected form of `split`: the landed row and its block stay
as they are, and a `delta-linked` Task (`Relates:` the original) carries the remainder; the landed
Task's dependents that wait for the remainder take the `delta-linked` Task as their dependency
instead (a protected dependent → a Phase 4 question), while a dependency on the delivered part
stays; `split` as in the table above is for an unprotected Task only.

**Epic files.** A criterion edit (a withdrawn id, a new id) lands in the Task's block of its Epic
file. A new Task gets its `## <id> — <title>` block with a `**Summary:**` line in its Epic's file
and — when the backlog header reads `**Detail:** full` — its criteria in the same run (ids from
`nextAc`); under `**Detail:** structure` a Summary is enough (`/setup:create-backlog`, rerun, details it
later). A new Epic gets a new Epic file `<id>-<slug>.md`, the slug by the rule of `epicSlug` in
`backlog-check.mjs` (lowercase, diacritics dropped, non-alphanumerics → `-`, at most 40
characters); an existing file is never renamed, even when its Epic's title changes.
`withdraw-task` and `move-outside` keep the Task's block — the table row marks it; nothing is
deleted from an Epic file.
A Task block without its `**Summary:**` line (a criteria-migrated backlog; `/github-sync` and
`/jira` refuse such a Task and point here) takes one as an in-place edit of an unprotected Task —
one line in the intents table, written from the Task title and its traces.

**Held intents.** When an intent creates or rewrites an `R-n` and no active `FL-n.Ak` / `FL-n` / `BR-n` fits → hold that intent and
hand it to `/discover` update mode (`discover.md` → Phase 0, item 3); never invent a `BR-n` or trace an unrelated one.
A held intent holds its whole source: none of that source's intents is written and the source stays
out of the `D-n` `**Sources:**` line, so it stays pending for the run after `/discover`; the Phase 7
preview and the final report list it as
`held — no active flow, activity or rule fits; run /discover (update mode)`.
This is a read and a hand-off, not a new intent. Every source held and nothing else to process (no
missing quality Tasks, no COULD retirement) → report the `held — …` lines and stop: no candidate,
no `D-n`, nothing written.

**Outside rows and requirement edits.** An `X-n` row's `Traces` follow the same register edits as a
Task's: a superseded `R-n` → the row re-traces to the successor `R-m` (an outside row has no build
history, so it is never protected); a withdrawn `R-n` → a question whether the row stays.

**Protection.** A Task is **protected** when `Status ≠ TODO`, or `Ref` is non-empty (a spec or plan
exists), or its `Jira` key's live status is not in the project's backlog / waiting set — read
read-only with the refresh `brainstorm.md` Step 0 a′ uses; tracker unreachable → every keyed Task
counts as protected (say so once). A protected Task is never edited in place — `retag` and `link` are the in-place edits a protected Task takes (neither changes a criterion or a trace; quality-tasks.md → Regression: a retag keeps the fingerprint).

**Ownership.** A Task adopted from a client's Jira issue (`.agents/backlog/adoption.md`, [jira-adoption.md](../../.agents/reference/jira-adoption.md); `--next-ids` → `adopted`) has client-owned fields: `criteria` `client` → its criteria; `description` `client` → its Goal, In scope and Out of scope lines. An intent that writes a client-owned field is refused with `<Task>: <field> is client-owned (adoption.md, <KEY>)` — the client changes it in Jira; the Task's local fields (Summary, Traces, size, order, Mockups) take intents as usual. An invalid record (`adoption.problems`) stops the run before Phase 3 with `adoption.md is invalid — <first problem>; repair it first (.agents/reference/jira-adoption.md)`.

**Quality Tasks** (`.claude/skills/backlog/quality-tasks.md`). A change that adds a live `CORE` /
`MUST` product Task that is a new sink adds it to the `Depends on` of the open closing audit
each marker binds (its highest-id live audit, while `TODO` / `BLOCKED`) in the same run — the checker
refuses the candidate otherwise. Any change to the product points or order re-places every
open, unprotected upkeep occurrence by the placement rule for the new `P` and `n` in the same
candidate (adding or withdrawing `TODO` occurrences as `n` moves), so the last one still waits
for all product work. A
**protected** closing audit is never rewritten: the new work becomes a Phase 4 question with two
answers — defer the addition until the audit closes, or add it together with a re-audit Task (a
new id, the same marker, waiting for all product work — as the highest id it becomes the audit
the checker binds; the release outside row's `Starts after` or the `Release ← closing audits`
blocker line gets its id, and for `[audit:seo-geo]` so does the staging row's `Needed by`); the
impact preview names the audit either way. A protected occurrence keeps its number: the question
is defer, or add an unnumbered follow-up run (`[upkeep:<id>] Run <command>`, depending on the new
work and on the protected occurrence), which the cadence does not count — a numbered occurrence is
added only when the new `n` asks for one. A change that adds or removes a public website or a user
interface re-decides `[audit:seo-geo]` / `[audit:wcag]` by that file's **Planned or ruled out**
rule in the same candidate: plan the audit with its release and staging edges and drop the
rule-out line, or the reverse (withdraw a `TODO` audit, add the rule-out line). A backlog written before quality Tasks existed gets them through
`add (tech)` intents from that file, after the checker's `quality Tasks not planned` warning.
Regression Tasks and criterion tags follow that file's `## Regression`; new criteria written under
`**Detail:** full` carry their tag when `.claude/regression.json` exists.

## Phase 4 — Clarification loop

One `AskUserQuestion` per question, multiple choice, your recommendation first. Rules as in
`/meeting-notes` Phase 4: "you choose" → pick and state the assumption; bounced back → propose with a
reason; "don't know" → `[Assumption — to verify]`; more than 8 questions → offer to finish in the
preview. An open question of an approved requirements spec, and every Task it marks `held`, stays
open: it is never an intent and never becomes `[Assumption — to verify]` — the preview lists it as
`open — <owner>`. Always asked, even when the source is clear:

- every removal and withdrawal;
- placement of a new item: team work (a Task) or account-side work and work another team delivers
  (an `X-n` row in `## Outside the dev backlog`, with `Owner`, `Needed by` and `Starts after` asked
  here) — an infrastructure item is placed by the architecture's `Owner` cell
  (`.claude/commands/setup/create-backlog.md` Phase 3 rule 2: its placement and order bullets set
  `Scope` and `Depends on`, never on an `E0-1` the backlog omits); for a Task: Epic (an
  existing one, or "new Epic" → next `E<n>` with Title, Outcome, Key assumption asked here),
  `Scope` (`CORE` / `MUST`), Node, Size, `Depends on` / `Relates`;
- an intent whose impact touches `CORE` or a protected Task: **accept / reject**.

An upkeep reminder intent from `/check-backlog` step 5a arrives placed: its Epic, `Scope`, `Size`, `Node` and `Depends on` come from `.claude/skills/backlog/quality-tasks.md` → Reminder Tasks, and a missing `Quality & upkeep` Epic takes that file's Epic fields — the placement questions above are not asked for it (the **Add the Task** answer was that decision). Each time Phase 6 builds or rebuilds the candidate (a Phase 7 patch included), after the cadence placement, the intent is left out of that candidate when it already holds another Task with the same marker that step 5a counts as covering — its `Task` cell contains `[upkeep:<id>]`, does not contain `(withdrawn)`, and its `Status` is not `DONE` (a DONE occurrence never covers; the checker's own "live" includes DONE rows) — e.g. a numbered occurrence this run adds because the product points moved `n`; kept otherwise; the decision is remade on every rebuild, and `/check-backlog` reports `upkeep <id>: already planned as <Task id>` only after Phase 8 verified the write.

## Phase 5 — Impact

`node .claude/lib/backlog-check.mjs --impact <ids>` for each intent's targets → tracing Tasks with
their protection reasons, transitive dependents, `scopes`, the `outside` rows (`X-n`, owner,
`Needed by`) that trace the id, the goals (legacy PRD), flows and rules an `R-n` traces, Jira keys involved
(an `X-n` id is itself a valid target: its `Needed by` Tasks and their dependents; a Task id
lists the rows that name it in `Needed by` or `Starts after`). Shown per intent
in the preview — the `outside` rows next to the Tasks; summarised into the `D-n` `**Impact:**`.
When `.claude/regression.json` exists (regression.md §16.5), list for every Task an intent withdraws, splits or merges the scenarios citing it (`node .claude/lib/regression/catalog.mjs --json` rows by `Source` Task id) and the edit each takes, per `Source` token: a block keeping another live token loses only the retired one (a superseded, split or merged token is re-pointed to its successor criterion with the current fingerprint, `Expected` unchanged); a block losing its last live token becomes `Status: DROPPED (D-n)` and keeps that token; and state, for every other Task the block still cites, that its coverage is kept.

## Phase 6 — Build the candidate set

In `.agents/.pending-update/` (gitignored): `PRD.md`, `backlog.md` and `backlog/` with a **full copy
of every Epic file** — changed or not; an Epic file the run removes is absent, a new one is present.
`manifest.json` is written last (below).

- **Register:** the edits above + **one** `D-n` (or the reconcile-mode `D-n` lines filled). Kind:
  `scope` when any register id is added, superseded or withdrawn **or** any Task is added, withdrawn
  or restructured **or** any `X-n` row is added, edited or removed; else `editorial` when only register wording and/or `**Mockups:**` lines changed (the linked Task ids on `**Tasks:**`, no `**Current:**` bump; `Affects: none` when no register line changed — a wording fix plus a link is `editorial` too, never `confirmation`); else `confirmation`
  (`Affects: none`) for processed sources that changed nothing. Fields: `Sources` (paths + hashes from
  `node .claude/lib/prime-ba.mjs hash`, or `BA direct decision`), `Decision` (the user's words), `Approval: proposed`, `Affects`, `Impact`,
  `Tasks`, `Jira refresh` (keys of touched keyed Tasks and their keyed `Relates` / dependents). **Only
  `scope` bumps `**Current:**`**; the backlog's `**Scope rev:**` = `Current`.
  The architecture reconcile and Drift mode write a `scope` `D-n`: a pending discovery `D-n` is
  filled as reconcile mode says, the architecture / drift work gets one new `scope` `D-n`, and
  `Current` bumps once. Its `Sources:` carries `docs/architecture.md sha256:<12 hex>` (the Phase 2
  digest) and, for a drift run, `commits <root>:<a7>..<b7>`. A legacy retirement writes the PRD §6
  row `superseded by NFR-m per D-k`, and that `D-n` records `**Approval:** approved by <who> on
  <date>` with the Operator's words in `Decision`.
- **Backlog:** row changes and `## Outside the dev backlog` row changes in `backlog.md`; Task
  blocks and criteria in the Epic files (above); AC ids from `nextAc` (never renumber).
- `node .claude/lib/backlog-check.mjs --candidate .agents/.pending-update --write` — validates the
  set and, when it passes, renders the story map and the `>` meta lines inside the candidate
  directory (the repo files are never touched). An adoption run runs step 6 of ### Adoption source
  (`--adoption`) instead, on every validation and rebuild — never this plain call. Errors → back to the preview with the errors; the
  repo is unchanged.
- **Mockups to update or confirm:** `node .claude/lib/backlog-check.mjs --mockups --candidate .agents/.pending-update`
  (read-only) → its `changed` rows (a mockup tied, in the repo or the candidate, to a Task this run
  changes — a first link, a split's replacements and rewired dependents included) are the list.
  Save them as `.agents/.pending-update/mockups.json`, written right before `manifest.json` and
  replaced on every rebuild; it is not a manifest target.
- When `.claude/regression.json` exists (regression.md §16.5): a full copy of each catalog file the run edits goes to `.agents/.pending-update/regression/<file>`, validated with `node .claude/lib/regression/catalog.mjs --backlog --candidate .agents/.pending-update` next to the backlog checker (errors → back to the preview, the repo unchanged), and each is a `manifest.json` target with its original and candidate sha256.
- Then `manifest.json`: per target — `docs/PRD.md`, `.agents/backlog.md` and every
  `.agents/backlog/E<n>-<slug>.md` present in the repo or in the candidate — the original sha256
  from Phase 2 or `absent`, and the sha256 of the rendered candidate file or `absent`. The candidate
  hashes are the final hashes: nothing is generated after the install. When the architecture is a
  source, `docs/architecture.md` is listed as a **read-only input** (original = candidate = the
  Phase 2 digest). `.agents/backlog/adoption.md` is always listed as a **read-only input**
  (original = candidate = its Phase 2 sha256, or `absent`). `after: [...]` lists the post-install actions with their inputs — the review
  carry (the saved capture, its kinds and Task ids), each root's `record` (`--code-root`, `--rev`),
  the review to start (Phase 8 step 7).
  An adoption run writes it, after `mockups.json`, with
  `node .claude/lib/backlog-install.mjs manifest --stage <file> --originals <scratch>/adoption-snapshot.json --after <scratch>/after.json`,
  in this shape: `{ "v": 1, "adoption": { "stage": "<staging file>" }, "targets": [{ "path", "from",
  "original", "candidate" }], "inputs": [{ "path", "sha256" }], "after": [...] }` —
  `.agents/backlog/adoption.md` and the staging file are **targets** there (not inputs);
  `adoption-verified.json` is no target. The helper takes every original from the Phase 2 snapshot
  and refuses any binding change `verify` did not verify (`unverified binding change: <KEY>`).

## Phase 7 — Preview and review gate

Show: the `D-n`; each changed register line (old → new); each changed Task row; per Epic file
(new files by name), each changed Task block; each changed `X-n` row; the impact table; checker warnings verbatim; the Epics left untouched, by name; each held source's `held — …` line (Phase 3 → Held intents); `Mockups — update or confirm` — each `mockups.json` row as `<path> (<Task ids>)`, the section left out when the list is empty. Approve → Phase 8.
When `.claude/regression.json` exists, also each changed scenario block (regression.md §16.5).
Patch → rebuild the candidate (Phase 6) and show again. Cancel → delete `.agents/.pending-update/`,
nothing else written.

## Phase 8 — Write

Each install is atomic: copy the candidate file to `<target>.tmp` in the target's own directory,
then rename it over the target.

An adoption run performs steps 1–5 as `node .claude/lib/backlog-install.mjs install` (it checks
every candidate's bytes before the first replacement and installs `adoption.md` and the receipt
last; exit 1 → `changed during the run` deletes the pending dir as step 1 says; any other refusal
keeps it for Phase 0), then steps 6–7 as written.

1. Re-check every target against Phase 2 — its sha256, or its absence for a target that did not
   exist — changed → abort, delete the pending dir, write nothing ("the file changed during the run
   — re-run `/update-backlog`").
   When `.claude/regression.json` exists, the catalog targets are re-checked the same way (regression.md §16.5).
   A read-only `docs/architecture.md` input is re-checked against its digest before anything is
   installed — changed → stop and keep the dir: "the architecture changed during the run — discard
   and re-run `/update-backlog`".
   The read-only `.agents/backlog/adoption.md` input is re-checked against its Phase 2 sha256 (or
   absence) before anything is installed — changed → stop and keep the dir:
   "the adoption agreement changed during the run — discard and re-run `/update-backlog`".
2. Install the PRD.
3. Install the Epic files — the new and the changed ones, then remove the ones the candidate
   dropped.
   When `.claude/regression.json` exists, then the catalog files of the manifest, each atomically (regression.md §16.5).
4. Install `backlog.md`.
5. Verify every target against its candidate hash (or its absence), then run
   `node .claude/lib/backlog-check.mjs` (read-only) once. A mismatch or a checker error → stop,
   name the target or print the errors, keep the dir (Phase 0 resumes from it).
   When `.claude/regression.json` exists, also run `node .claude/lib/regression/catalog.mjs --backlog` (read-only; regression.md §16.5).
6. Read `.agents/.pending-update/mockups.json` for step 7. Write the completion journal
   `.agents/.update-after.json` atomically — the manifest's `after` list, each action's inputs,
   `done: []` — and, when a carry capture was taken, copy `.agents/.pending-update/carry.json` to
   `.agents/.update-carry.json` (it lives and goes with the journal); then remove
   `.agents/.pending-update/` — only after step 5 passed (`--carry-review` and `record` refuse while
   it exists). Run the actions in the order carry → `record` → review, appending each finished one
   to `done`:
   - **carry** — a run whose installed changes are only light (`retag`, `link`, a `Status` / `Ref`
     sync) runs `node .claude/lib/backlog-check.mjs --carry-review --from .agents/.update-carry.json --kinds <…> --tasks <…> --by /update-backlog`
     and reports its `Review:` line; it starts no review. A run that left `backlog.md` and the Epic
     files byte-identical (a confirmation-only or editorial `D-n`) keeps an existing fresh review
     too;
   - **record** — `node .claude/lib/backlog-drift.mjs record --code-root <name> --rev <head> --d <D-n>`
     for each root whose signals are all settled;
   - **review** — appended to `done` **before** it starts, and the journal (with
     `.agents/.update-carry.json`) is removed right then, so
     the self-started `/check-backlog` (whose step 6 apply re-enters this command's Phase 0) never
     meets an open journal.
7. Only after the writes returned, report: counts per intent kind, the `D-n`, each held source's `held — …` line, pending Jira refreshes,
   drafted-but-unsent Tasks that changed ("draft stale — `/jira draft E<n>` refreshes it"), and
   `Mockups to update or confirm: <path> (<Task ids>), …` from `mockups.json` (the line left out
   when the list is empty) — a list, no critic, no question; the full review is the one started
   below.
   **Offer (never run):** `/jira draft` when new rows exist, and **`/maintain:refresh-brief` —
   always**. After a structural write (`add`, `edit`, `split`, `merge`, `withdraw-task`,
   `delta-linked`, `move-outside`, any `X-n` change, a re-trace) the command **runs the review
   itself instead of printing `Next step:`** — `/check-backlog --since D-k`, where `D-k` is
   the earliest `D-n` this run wrote or amended, when the run changed Tasks only; a whole
   `/check-backlog` when it added, edited or removed any row of `## Outside the dev backlog`
   (`--since` selects only outside rows linked to its Tasks, so a changed outside row could miss
   both reviewers), when no `D-n` it touched names a Task, or when the review's global unit moved
   (architecture, system map). A scoped review that reports `Baseline: kept — …` → say the review
   gate stays stale and name `/check-backlog`; no second review is started. Light writes, a clean
   and a sync-only interval start none.
   `/setup:delivery-plan`, `/jira sync` and `/github-sync` refuse a backlog changed since its
   review baseline until a review covers the change (`/check-backlog --since D-k` maintains the
   baseline when the change is inside its scope and, over a non-empty design set,
   no Task held by the baseline changed or went away — otherwise run a whole `/check-backlog`).
   Leave the line out when this run is `/check-backlog`'s own apply (its step 6 or step 8) — nothing
   is started and no line printed; the calling review records its own line (its step 10).

---

## Notes

- One `D-n` per run by default; split into several only when the user asks to separate unrelated
  sources.
- `[internal]` spans in quotes stay in the `D-n` (the register is internal); outbound steps strip
  them.
- Hand edits of the backlog stay allowed; the next run (or the checker's `Scope rev` warning)
  surfaces them.
