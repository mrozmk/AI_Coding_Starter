---
description: Requirements before Tasks — turn one input into a verified, approved requirements spec (coverage against the PRD, decisions, backlog, tracker and code; Task definitions; impact) under a 99 % certainty gate; writes nothing but the spec
allowed-tools: Bash(bash .claude/lib/backlog-source.sh owner), Bash(node .claude/lib/history-intake.mjs:*)
argument-hint: "<pasted text | note or source path | tracker key(s) | Task or Epic id | URL | design link | waiting requirements spec>"
---

# Brainstorm BA: Requirements Before Tasks

## Input: $ARGUMENTS

**What this is.** The BA's command for requirement work: one input (a client message, a design change, a spike result, a question, a decision) in, one approved **requirements spec** out — what was verified against the current requirements, decisions, Tasks and code, what was decided, the Task definitions in full, and the changes to existing Tasks and requirements. It writes nothing but that spec; `/update-backlog` and the tracker commands consume it (Step 9). Designing a tool, a process or one Task's implementation is `/brainstorm`. **Precondition:** `/prime-ba` ran in this session (Loader Convention, `.agents/memory/index.md` — this command re-reads nothing it loaded).

<HARD-GATE>
A requirements spec only. No code. No write to the tracker, Confluence, the backlog, the PRD, memory, or any file in the repo tree or a code root other than the spec. Read-only everywhere else, the code roots included: no pull, no fetch, no checkout, no branch switch. Transport files of the prescribed reads (the tracker `--out` files, the adapter's own temporary directory) and of the review (schema, output, log) go to the session scratchpad and are not artifacts.
</HARD-GATE>

<CERTAINTY-GATE>
> **If you are not 99 % sure — ask. Never guess, never fill a gap with a silent default.**

- It covers the goal and the *why* of the input; every requirement, acceptance criterion and
  out-of-scope line; every verdict ("exists", "missing", "bug", "not in the design"); every
  attribution (who said or decided what); ownership and routing.
- **Order: verify first, then ask.** What a source can answer is read, not asked (Step 1). What is
  99 % certain from a cited source is *stated with its evidence*, not put to the BA for confirmation
  — that is what stops the run of one-word approvals.
- Below 99 % after verification → a question to the BA. The BA does not know → an **open question
  with an owner**; whatever depends on it is either a *first step* inside the Task (resolvable during
  delivery) or marks that Task `held` and keeps it out of the approved set.
- An assumption is never written into a Task as a requirement.

This gate is a guardrail, not a shaping rule — it has no yield (`.agents/memory/index.md` → Output-Discipline Convention). The asking rules of Step 2 are shaping rules and yield to it: no question budget may force a guess.
</CERTAINTY-GATE>

## Evidence rule

Every factual claim in the spec cites a source read **in this run**: `<repo>@<sha>:<path>:<line>` · tracker key + comment author + date · PRD / discovery id · `D-n` / `AD-n` · spec or note path · a rendered design frame. A claim relayed by someone else (a developer's plan, a QA note, a pasted message) is written as *reported by <author>*, never restated as fact. Unverifiable → `[unverified]`, and it goes through the CERTAINTY-GATE — never an unstated assumption.

**Code evidence comes only from committed objects at the recorded sha**, through hardened, filter-free reads (the prefix of `prime-ba.mjs` `gitReadWith`):

- `GIT_NO_REPLACE_OBJECTS=1 git --no-optional-locks --no-replace-objects -c core.fsmonitor=false -c core.hooksPath=/dev/null -C <root> cat-file blob <sha>:<path>`
- the same prefix with `grep -n <pattern> <sha> -- <path>`, and with `ls-tree -r --name-only <sha> -- <dir>`

Never `git status`, `git diff` or `git show` against the working tree — they can run the checkout's fsmonitor or filter drivers, or refresh the index (`.claude/lib/prime-ba.mjs` `gitReadWith` / `refState` avoid them for that reason). The `Read` tool on working-tree files is navigation only. When the session's `/prime-ba` `CODE_ROOT` row for a root is not `clean` (`dirty` or `dirty=unknown`), a claim only the working tree supports is written `[unverified — uncommitted]` and goes through the CERTAINTY-GATE — never cited as `<repo>@<sha>:path:line`.

## Process

### Step 0 — Input, environment, lane

Refusals, in this order:

1. **Team clone** — `.agents/team/session.json` or `.agents/team/team.json` exists → "BA work is not
   a team stage (`.agents/specs/ba-profile/decisions.md` D-A16)" — stop.
2. **Empty argument** → ask for the input (pasted text, a path, tracker key(s), a Task or Epic id, a
   URL, a design link). Never pick a backlog Task, never "the next free Task".
3. **No `/prime-ba` in this session** → ask for it, then continue.

**Resume.** The argument is a requirements spec (`**Kind:** requirements`) whose `**Status:**` starts with `Waiting —` → read it, take the reply from the invocation or the chat, and resume at Step 1 for the rows its open question affects, plus every row whose `**Verified against:**` revision moved while it waited (a Task that shipped or became protected meanwhile is judged again); the rest of the spec stands. A reply that opens a new question keeps it `Waiting`, the new paste-ready text replacing the old. A `Draft` one is a run that stopped before Step 8 → read it, re-run Step 1 for the rows whose `**Verified against:**` revision has moved, and continue at Step 4 with the spec as it stands — never a second spec for the same input. Under `intake=index` (the History gate below), or when the spec's recorded history line differs from the gate's or is missing (an older spec), every Jira-dependent row is re-verified through the Step 1 route the current gate selects (the history route under `intake=index`, the scoped read under `intake=live`) on both resume paths — the Draft path does not continue at Step 4 with the spec as it stands for those rows: a changed result reopens the row's verdict, Task state and routing through Steps 2–3 before Step 4.

**Plan owner** — `bash .claude/lib/backlog-source.sh owner` (rules: `.agents/reference/plan-owner.md`), once, before the backlog format below and before both resume paths: `tracker`, `none` or `invalid` (print the `repair=` line once) → the environment line reads `backlog=not the plan`; the format test is skipped and `.agents/backlog.md` is not read; Step 1 keeps the Requirements and Decisions surfaces, the tracker and the code, and drops only the local Task source and what depends on it (`--next-ids`, the `--impact` Task rows, protection); a register change (supersede a `D-n`, retire an `NFR-n`) routes to `/discover` update mode, not `/update-backlog`; Step 9 takes the no-backlog rows. `local` → the format test below, and an absent, empty, unrecognised or refused backlog stops at Step 1 (R1). `legacy` → as written. The spec's `Verified against` metadata gains `plan owner: <owner>`; on a resume, a recorded owner that differs from the current one (or is missing — an older spec) voids every source-dependent decision (local coverage, protection, `/update-backlog` intents, the Task representation) and Step 1 re-runs on the current owner.

**Backlog format** — read the Task table header of `.agents/backlog.md` once, testing in this order:
`Wave` / `Slice` and no `Scope` → pre-Scope (such a header may carry `| Size |` and `| Depends on |`
too) → stop: "run `node .claude/lib/backlog-migrate.mjs --write` first"; else `| Size |` and
`| Depends on |` → `new-format` (a pre-detail refusal of the checker in Step 1 stops the run with the
checker's message); a `## Work packages` heading or a
`| Dependencies |` column, or neither shape → `legacy` (its rows are context only, without checker
criteria — named under *Not verified*); no file → `absent`.

**History gate** (#467; `.agents/reference/tracker-history.md` → BA intake) — after the backlog format and
before both resume paths, run `bash .claude/lib/team-tracker.sh which` (a non-zero exit → stop with its message) and take
the value of its tracker= line only (GitHub adds `repo=` and `project=` lines); the same value feeds the environment line. Then run
`node .claude/lib/history-intake.mjs gate --tracker <that value>`. It prints one line:
- `intake=live reason=<code>` → Step 1's scoped Jira read, unchanged.
- `intake=index partition=<fp> topics=<n>` → Step 1's history route for Jira.
- `intake=stop reason=<code> next=<step>` (exit 3) → print the reason and the next step, run the
  stage end marker and stop: nothing is written, never the live search instead, and the same holds
  on both resume paths (a resume runs the gate again).
- `reason=several-partitions` → ask the BA which partition (CERTAINTY-GATE), then rerun the gate with
  `--partition <fp>`; every later `history-intake.mjs` call carries that `--partition`.

**Environment line**, printed once:

`backlog=<new-format|legacy|absent|not the plan> · tracker=<jira|github|none> · code=<name@sha[, behind n]… | none> · design=<source|none> · history=<index <fp> · <n> topics | live — <reason>>`

Tracker from `bash .claude/lib/team-tracker.sh which`; code roots from the session's `CODE_ROOT`
rows (this repo when it holds source, plus `ba.code_repos`), each sha read now with
`git -C <root> rev-parse HEAD`, behind from the row; design = a design link or file the input names.
Every absent surface is named, so the BA sees what the verification could not cover.

**Lane** — one line the BA can overrule: *new scope → Tasks* · *change to existing Tasks* (after a
spike, a decision, a reply) · *verification* (a design, a review or the code against Tasks) ·
*readiness* ("can the team start X?"). Any lane may end in the waiting exit (Step 2).

**When not to run** — a small edit with no open decision and nothing below 99 % → say so and name the
direct command (`/update-backlog`, `/jira update`, a tracker comment); a tool or process to build →
`/brainstorm`. Stated, never silently switched.

### Step 1 — Existing-state verification

**Plan owner** (Step 0's `bash .claude/lib/backlog-source.sh owner`; rules: `.agents/reference/plan-owner.md`): under `local` the backlog's readiness is established before source-dependent verification and Task shaping — on a fresh run and on both resume paths. An absent or empty file stops with `/setup:create-backlog`; an unrecognised header or no checker result stops with its repair (a content finding of the checker is not unreadable — R1); nothing is shaped or approved. After the repair the run re-verifies and shapes local update intents.

Mandatory, before any question or proposal. Whenever a backlog, a tracker or a code root exists,
establish **what is already there** for the area the input touches, on four surfaces:

1. **Requirements** — the PRD register (`R-n` with their states and `Traces:`; a legacy PRD's
   `G-n`), the qualities `NFR-n` (legacy PRD §6 rows and `docs/architecture.md` → `## Qualities`),
   discovery flows `FL-n`, rules `BR-n` and open `Q-n`, the brief's non-goals.
2. **Decisions** — the PRD `## Change log` (`D-n`), `.agents/memory/decisions.md`,
   `docs/architecture.md` `AD-n` (binding unless draft or superseded), earlier specs on the same area
   (design and requirements), the effective meeting notes, and in each code root its own recorded
   decisions (`decisions.md`, ADRs, `patterns.md`, `docs/coding-standards.md`) when present.
3. **Tasks** — backlog rows (withdrawn rows and `X-n` outside rows included). Each affected Task's
   criteria and protection come from the checker, never re-derived:
   - `node .claude/lib/backlog-check.mjs --next-ids <Task ids>` → per Task `current` and `source`.
     **The active criteria are the `current` entries with `withdrawn: false`**; a withdrawn entry is
     history and grounds no verdict; so is every criterion of a withdrawn Task (`--impact` →
     `withdrawn: true`) — never a `covered by` or `extends` target. `source` names where they live — an approved spec in `Ref`
     outranks the Epic file, and comparing code with an Epic-file criterion a later spec replaced
     yields a false "bug" or "covered".
     Read `adoption.problems` before `current` (contract:
     [jira-adoption.md](../../.agents/reference/jira-adoption.md)): present and the Task's `Jira`
     cell holds a key → STOP: "adoption.md is invalid — <first problem>; repair it first
     (.agents/reference/jira-adoption.md)" — no verdict rests on that Task's local text. A keyless
     Task proceeds.
   - `node .claude/lib/backlog-check.mjs --impact <ids>` → protection reasons, dependents, outside
     rows, tracker keys. The reasons are taken as given, with one resolution the checker leaves open
     (it does not read Jira status): a `jira key` reason is resolved by `/update-backlog` →
     Protection — live status in the project's backlog / waiting set and no other reason →
     unprotected; tracker unreachable → stays protected (say so once). No id is allocated here.
   - Tracker issues in every state (open, in progress, done, waiting): github →
     `bash .claude/lib/team-tracker.sh list --state all --out <scratchpad>/issues.json`, then
     `bash .claude/lib/team-tracker.sh show <key> --out <scratchpad>/<key>.json` per directly
     affected issue (its comments); jira → by the History gate: `intake=live` → the scoped read below,
     `intake=index` → the history route after it; then per directly affected issue
     the comment read of `.agents/reference/tracker-comments.md` §2
     (`jira_get_issue(…, include="comments", comment_limit=50)` — always pass `include`); none →
     nothing. A page error, a comment count at the limit, a Jira comment read §3 of that reference
     rates `possibly-truncated` or `unknown` (an empty MCP list without paging metadata),
     a reader line `incomplete` or `capped`, or a `gh` exit 4 is an **incomplete read**: named
     under *Not verified* (`tracker · <reason>`), and every verdict that depends on it (`new`,
     `implemented, no Task`, a `covered by` resting on another issue's absence) goes through the
     CERTAINTY-GATE — never "not found". Local drafts under `.agents/jira/` too.
   - **The scoped Jira read** (`.claude/lib/jira-search-read.mjs`;
     `.agents/reference/jira-mcp-atlassian.md` → Paging):
     - *Project:* `jira.project` in `.claude/project-profile.json`; absent → the project key
       `.agents/memory/domain/jira.md` records; absent → asked once (CERTAINTY-GATE), not stored.
       Never a cross-project search.
     - *Known issues first:* the issues the input names and the tracker keys `--impact` returns
       are read directly (`jira_get_issue`, with the leading `[A-Z][A-Z0-9_]*-\d+` token of a cell such as
       `PROJ-42 (unverified)`) — candidates whatever the search returns; their summaries add
       terms to the narrowing.
     - *JQL:* `node .claude/lib/jira-search-read.mjs jql --project <KEY> --term <t> … [--component <c>] … [--epic <KEY-n>] [--epic-field parent|epic-link]`
       from the input's distinctive terms, components and Epic — all states, no status clause.
       The Epic field is the variant `domain/jira.md` records; none recorded → `parent` on Jira
       Cloud (`*.atlassian.net`), `--epic-field epic-link` on Server/DC (there `parent` matches only
       sub-tasks, without an error), host unknown → asked (CERTAINTY-GATE); a JQL error
       naming `parent` is retried once with `--epic-field epic-link` in a fresh state file.
       Nothing to narrow by → asked, never the whole project.
     - *Paging:* `jira_search(jql=<printed JQL>, fields="summary,status,issuetype,parent,components,updated", limit=50)`;
       every search (a narrower retry, a resumed run) gets a new state file
       `<scratchpad>/jira-read-<n>.json`, reused only for the pages of that search; save each result
       to `<scratchpad>/jira-page-<n>-<p>.json` and run
       `node .claude/lib/jira-search-read.mjs page --state <scratchpad>/jira-read-<n>.json --page <that file>`;
       make the next call exactly as its line says (`next page_token=<t>` → `page_token`,
       `next start_at=<n>` → `start_at`) until it prints `done`, `incomplete` or `capped`. An MCP
       error, or a `page` exit 2 (the saved file is missing or not JSON) →
       `node .claude/lib/jira-search-read.mjs fail --state <scratchpad>/jira-read-<n>.json --reason "<bounded reason>"`,
       the reason one of `HTTP <code>`, `MCP error`, `unreadable page` — never the connector's text.
       Never page by `start_at` on your own: Jira Cloud ignores it and returns page one again.
     - *Result:* `node .claude/lib/jira-search-read.mjs summary --state <scratchpad>/jira-read-<n>.json` → `keys`.
       The candidate set is the known issues plus those keys; a verdict that rests on an absence
       cites the JQL as the scope it was checked in. A complete search with no candidate proves
       only that nothing matches those terms: `new` or `implemented, no Task` needs the terms to
       cover the requirement's own vocabulary (synonyms, the client's wording); otherwise the
       verdict goes through the CERTAINTY-GATE. `capped` (more than 500 matches) → ask the BA to
       narrow, then a new search with a new state file.
   - **The history route** (`intake=index`; `.agents/reference/tracker-history.md` → BA intake) —
     above the threshold the Jira candidate set is the union of the known issues, the offline
     candidates of the private index and the wiki, and the live search; in this order:
     1. *Known issues first*, exactly as in the scoped read.
     2. *Offline candidates:* `node .claude/lib/history-intake.mjs candidates --term <t> … [--component <c>] … [--epic <KEY-n>] --partition <the gate's fp> --out <scratchpad>/history-candidates-<n>.json`
        with the input's distinctive terms, synonyms and the client's wording. The file holds keys,
        sources, scope freshness and gaps — no issue text; stdout carries counts only. `capped: true` →
        narrow the terms and rerun candidates with a new --out; still capped → `history · capped` and the hold below.
     3. *Topic pages as context:* the pages of `topics.used` are read; a claim marked `inferred` is
        a lead, never the basis of a verdict. A claim whose line reads
        `client-confirmed · confirmed <on> (Q-n)` is the client's dated, attributed answer — its
        `Q-n` line under the page's `## Client answers` — and is cited as that answer (`Q-n`, the
        date and who), not as an inference (`.agents/reference/tracker-history.md` → Answers).
     4. *Live search per searched project* — every agreed project (the file's `projects`) plus
        `jira.project` — one scoped search as in the scoped read, all dates, no `updated` clause:
        `node .claude/lib/jira-search-read.mjs jql --project <P> --term <t> … [--component <c>] … [--epic <KEY-n>] [--epic-field parent|epic-link]`
        (the Epic field chosen and retried as in the scoped read's *JQL* rule)
        plus `--key <KEY-n>` for each of that project's candidates (at most 50 per call; more → a
        further search for the next 50), each search with its own state file, paged to `done`.
        Jira refuses the whole JQL when a requested key does not exist or is not visible (an error that
        names the key, e.g. `An issue with key '<K>' does not exist for field 'key'`): rerun that search
        without the named keys, with a new state file, and hand those keys to the reconcile step.
     5. *Reconcile:* every --key the summary's keys lack gets a direct `jira_get_issue` read; still
        unresolved → `history · unconfirmed <n>` under *Not verified*, and the verdicts that depend on it are held.
     6. A full live read of every directly affected issue (`jira_get_issue` with its comments, as above),
        then the code at the recorded sha (Step 1 → Code)
        — before any verdict.
     - *Union and absence:* the candidate set is the union of the known issues, the candidates file
       and every searched project's keys; a verdict that rests on an absence cites the JQL of every
       searched project and the index scope (partition, watermarks).
     - *Gaps → `## Not verified`*, one line per source:
       - `history · <gap>` — each gap of `scopes.<P>.gaps` in the candidates file;
       - `history · <space> <gap>` — each gap of `conf_scopes`;
       - `history · <P> not indexed` — `jira.project` outside the file's `projects`: its absences rest on the live search alone;
       - `history · gone <n>` — rows a sweep withdrew (never candidates);
       - `history · dropped <n> outside the agreement` — links and citations into other projects, never fetched;
       - `history · invalidated <topic>: <claim ids>` — a stale topic's invalidated claims;
       - `history · blocked <topic> — <note>` — each entry of `topics.blocked`;
       - `history · capped` — still capped after narrowing;
       - `history · unconfirmed <n>` — requested keys that neither the search nor a direct read returned;
       - `history · search not done <P>` — a project's live search that ended `incomplete` or `capped`.
     - *Held verdicts:* an absence verdict (`new`, `implemented, no Task`, a `covered by` resting on
       another issue's absence) in a scope with `run incomplete`, an interrupted walk or
       `unindexed after sweep`, with the candidates capped, or with a search not done, is not stated:
       the row reads `held — <gap>` (a coverage-table verdict) and every Task whose verdict depends on it is held.
       Each hold becomes a CERTAINTY-GATE question with an owner and the step that closes the gap
       (`Q-n`, e.g. `! node .claude/lib/history-index.mjs sync --sweep`); the Task state is `held — <Q-ref>`.
       Gaps that cannot hide a row (`not swept`, `epic unresolved`, `source unsupported`, a stale or
       blocked topic) are named only.
     - A `candidates` exit 3 → treated as `intake=stop`, with its line (`index inconsistent` names
       `sync --sweep`).
4. **Code** — what the system does today in that area: the behaviour, where it lives (modules,
   components), what is configurable versus hardcoded, which shared pieces a change would touch,
   which tests pin the behaviour, and the recent history of the area (`git log` on the paths, with
   the read prefix of the Evidence rule).

**Output — the coverage and consistency table**, one row per requirement item or candidate, each
with its evidence. The verdicts, verbatim — a row may carry two (`covered by E1-2` plus
`partly implemented`):

- `covered by <Task/key>` — an active criterion of that Task or issue already asks for it.
- `extends <Task/key>` — the same feature as that Task, but beyond its active criteria or against
  one of its out-of-scope lines. With a backlog it becomes that Task's `edit` when the Task is
  unprotected and a `delta-linked` Task when it is protected — never a free-standing `add`.
- `implemented, no Task` — the code does it and no Task or requirement asks for it.
- `partly implemented` — the code does part of what an active criterion asks (it stores a value the
  criterion also shows, say); the row names the criterion and the missing part.
- `new` — no Task, issue or code covers it, and it extends no existing Task.
- `conflicts with <D-n | AD-n | R-n | observed behaviour>` — it contradicts the named source.
- `held — <gap>` — the history route only: an absence verdict a gap of the index can hide (Step 1 →
  The history route → Held verdicts).

Consistency rules:

- A proposal that contradicts a recorded decision, an active requirement or delivered behaviour is
  **never applied silently**: it becomes a question quoting both sources; when the BA chooses the
  change, an explicit supersede proposal (a `D-n` through `/update-backlog`; an `AD-n` is flagged for
  the architect or the development lead — not the BA's to overturn alone).
- Code and Task disagree → classified with the evidence: *bug candidate* (names the violated
  criterion — no bug without one), *undocumented behaviour*, or *stale Task*.
- Already implemented or already covered → no new Task: "use existing" plus the key.
- A delivered or in-progress Task touched by the change is not rewritten: a delta Task or a context
  comment, matching `/update-backlog`'s protection rule.

Reading code at scale:

- Navigate from the map (`architecture.md`, `system.yaml`, LSP symbols); sweep only the areas the
  input touches; delegate a wide sweep to read-only sub-agents with a fixed return shape:
  `claim · verdict · path:line · confidence`.
- A sub-agent's finding is a *candidate*: every code claim that ends in a criterion or a verdict is
  re-read by the main session at the cited lines before it is written.
- Rules for the known traps: judge "does X exist?" by what a placement *does*, not by what a
  component *supports*; judge it from the shared library, not from the ticket list; a design claim
  needs the rendered frame; a relayed message is not the thread.
- Record the sha of every code root verified against; a root behind its upstream is reported with
  the count and a `/pull` recommendation before the verification is trusted; behind unknown (no
  fresh fetch) → said, the sha still recorded.

No backlog, no tracker and no code root → `Verification: nothing to verify against — greenfield`, and
go on. The step is never skipped silently.

### Step 2 — Certainty pass and questions

- List what is still below 99 % after Step 1: the why, scope edges, ownership and routing (our Task ·
  another team's work → an outside row · the client's task · a question for a stakeholder · a tester
  list), every conflict found, granularity forks.
- Show the findings first, then ask — the BA sees why each question exists. The message that asks
  carries, above its questions, the environment line, the lane and the Step 1 coverage and
  consistency table with every row's evidence (a dialog takes the table in the message before it).
- A conflict question quotes both sides verbatim next to the input's point: the recorded source (the
  `D-n`, `AD-n` or `R-n` text) and, when the code shows the behaviour, the code evidence
  (`<repo>@<sha>:<path>:<line>`, the symbol, what it does).
- Independent questions go into one `AskUserQuestion` call (up to four); dependent ones in order.
  Each carries the recommendation first and, where it uses design or technical jargon, a
  plain-language line with a concrete on-screen example. In the project's communication language.
- More than eight open points → offer one numbered list for a batch answer instead of eight dialogs.
- These are shaping rules — they yield to the CERTAINTY-GATE.

**Waiting exit.** An answer only someone else can give → write the spec (Step 5 template) with `**Status:** Waiting — <role>`, the question as paste-ready text for that person under `## Open questions`, run the stage end marker, and stop. `/brainstorm-ba <spec>` with the reply resumes it (Step 0 → Resume). Drafting other stakeholder messages is not this command's job.

### Step 3 — Shape the Tasks

- Epic → Task only; user-story style; each criterion testable and observable; explicit out of scope;
  an unknown that delivery can settle is a *first step* inside the Task, not an open question; reuse
  or extend an existing unprotected Task before adding one; split what exceeds the largest size,
  merge cohesive small ones.
- Project rules are **read, not hard-coded**: sizes and split patterns from the backlog skill
  (`.claude/skills/backlog/`); body shape by destination — tracker github (and none):
  `.claude/skills/create-task/references/task-shape.md`; tracker jira: the Jira skill's description
  templates (`.claude/skills/jira/references/`); grooming patterns from `.agents/memory/domain/jira.md`
  and the BA's `user-profile.md` when present. A source that is absent (the jira skill pruned by
  `/setup:start`, no `domain/jira.md`) is skipped and named once — never invented.
- The verification shapes the text: "extend the existing X" versus "create X", literal technical
  values where a developer needs them. Whether repository paths appear in tracker text is the
  project's style rule; the spec's evidence always keeps `path:line`.
- **With a backlog** (`new-format`): each change is an `/update-backlog` intent, named verbatim —
  `add`, `edit`, `delta-linked`, `split`, `merge`, `withdraw-task`, `withdraw-requirement`,
  `outside-add`, `outside-edit`, `outside-remove`, `move-outside` (`/update-backlog` Phase 3) — with
  the proposed placement (Epic, Scope, Size, `Depends on`, `Relates`, `Traces`), so its Phase 3 reads
  them at high confidence. A protected Task is never an `edit` target: `delta-linked`.
  No criterion id is allocated here — `/update-backlog` allocates from `nextAc`.
- **Without a backlog** (or `legacy`): each Task definition is a complete body for the tracker's
  ad-hoc create path (Step 9), written as one Task block (Step 5 → Task block); the impact list
  names the existing keys to edit or comment.
- Every Task carries a state: `ready`, or `held — <Q-ref>` (an open question it depends on keeps it
  out of the approved set).

### Step 4 — Present once

One pass, no per-section approval, in the project's communication language: the input restated with its why; the coverage and consistency table; the decisions table (decision · recommendation · basis) where the BA marks only the exceptions; the Task definitions **in full**, never summarised; the impact list with protected Tasks flagged; open questions with owners; what was not verified and why.

### Step 5 — Write the requirements spec

`.agents/specs/YYYY-MM-DD-<slug>.md` (English; quotes verbatim in their original language):

```markdown
# Requirements: <topic>

**Date:** YYYY-MM-DD
**Status:** Draft | Waiting — <role> | Approved
**Kind:** requirements
**Lane:** new scope → Tasks | change to existing Tasks | verification | readiness
**Verified against:** <root>@<sha> (behind <n> | up to date | unknown) · scope rev <Current> · backlog <fingerprint> · tracker read <UTC> · history index <fp> · <P> watermark <date>… · topics <name>@<12 hex>… (the candidates file's `claims12`) or history live — <reason> | nothing — greenfield
**Sources:** <every source read in this run, one per `·`>
**Cross-model review:** ran — <verdict> | skipped — codex not on PATH | skipped — <BA's reason>

## Summary
## Input            — provenance: who sent it, when, where; quoted verbatim
## Why
## Verification     — the coverage and consistency table: item · verdict · evidence
## Decisions        — decision · chosen · basis · each rejected option with its one-line reason
## Tasks            — per Task: state (ready | held — <Q-ref>), placement or tracker target, the full body; without a backlog, one Task block each (below)
## Backlog and tracker impact — `/update-backlog` intents (backlog) or keys to edit/comment (no backlog); protected Tasks flagged
## Conflicts and supersede proposals
## Open questions   — question · owner · what depends on it · paste-ready text when Waiting
## Not verified     — surface · why
```

**Task block (no backlog or `legacy`).** One complete example:

```markdown
### T1 — Show the reading list count

- **State:** ready
- **Size:** M
- **Target:** jira Task · parent PROJ-100 · labels ba
- **Body:**

<!-- body:T1 -->
## Objective

The reading list shows how many items it holds.
<!-- /body:T1 -->
```

Under a `## Tasks` heading written alone, one block per Task, nothing between blocks.
`### T<n> — <title>` (ids unique in the spec); exactly one each of `- **State:** ready` or
`- **State:** held — <Q-ref>`, `- **Size:** M | H | XH` (the backlog skill's sizes), `- **Target:**` —
`jira Task|Bug · parent <KEY> · labels <l>, <l>` (or `labels —`), `github issue`, or `local record` —
and `- **Body:**`; then the body between `<!-- body:T<n> -->` and `<!-- /body:T<n> -->`. For a jira
Target, the body between the markers becomes the issue description byte for byte —
`/jira create --ba-spec` reads it with `.claude/skills/jira/scripts/ba-tasks.mjs`; write nothing there
that is not for the issue. For `github issue` the title and body are handed to `/create-task <draft>`
as free text (its own draft rules apply); for `local record` the spec is the result. With a
`new-format` backlog the Task stays an `/update-backlog` intent with its placement (above).
A Task block may also carry a `- **Key:**` line right before `- **Body:**` —
the receipt written only by `/jira create --ba-spec` (`pending <UTC> <nonce>`, `<KEY> (unverified)`,
`<KEY>`); never write or edit it by hand.

It is **not** a design spec, and nothing may mistake it for one: no `Architecture`, `Files`, `External dependencies`, `Appetite` or `External docs required` section; no `**Tasks:**` header line (that line binds a design spec or a plan to backlog rows); it is never written into a Task's `Ref` cell and no `Status` cell is touched — a non-empty `Ref` marks a Task protected, and an approved spec in `Ref` owns its criteria (`backlog-check.mjs` resolver, `/update-backlog` → Protection). `/plan-feature` refuses it.

### Step 6 — Self-review

Read the spec once more and fix inline: placeholders; internal consistency; **cross-Task consistency** over the siblings in the Epic and every Task on the impact list — one term per thing, no overlapping scope, no criterion contradicting another Task's criterion or out-of-scope line; every claim has evidence or `[unverified]`; every sub-99 % item is answered or is an owned open question; no `held` Task's open point appears inside a Task body as text.

### Step 7 — Cross-model review (optional)

Optional in the BA-profile sense (`.agents/specs/ba-profile/decisions.md` D-A17): runs when `codex` is installed, is never a condition of the verdict, and the BA may skip it by stating a reason → `**Cross-model review:** skipped — <reason>`. Mechanics: [.agents/reference/spec-cross-review.md](../../.agents/reference/spec-cross-review.md) with `BOUND_SECTIONS` = `## Tasks` + `## Decisions` + `## Open questions`, `WAKEUP_PROMPT` = this `/brainstorm-ba` input verbatim, `CONTINUE_TO` = Step 8, `STEP_LABEL` = `Step 7`. Absent codex → `**Cross-model review:** skipped — codex not on PATH`.

The prompt (fill `<spec-path>`):

> You are an independent reviewer of a REQUIREMENTS SPEC: `<spec-path>` — the verified Task
> definitions a business analyst turned one input into. First read `CLAUDE.md`,
> `.agents/memory/index.md` and `.agents/memory/project-brief.md`, then the spec and every source it
> cites (PRD ids, `D-n`, backlog rows and Epic files, specs, code at the cited `<repo>@<sha>:path:line`).
>
> Look for: incompleteness against the quoted input (a point of the input with no row, no Task and no
> open question); contradictions with recorded decisions (`D-n`, `AD-n`, `decisions.md`) or with the
> code; acceptance criteria that cannot be tested or observed; Tasks that duplicate an existing Task or
> issue; factual claims stated without evidence or marked verified when the cited source does not say
> it.
>
> **Bar for reporting:** every finding cites concrete `evidence` (a spec section, a `file:line`, a
> decision id) and gives a `consequence` and a `fix`; drop what you cannot anchor. Set
> `verdict: "ship"` with no findings if the spec is sound.
>
> **Classifying `kind` — the test is what the fix *changes*, not what it mentions.** Check every fix
> against the spec's `## Tasks`, `## Decisions` and `## Open questions`. `patchable` leaves what gets
> built untouched (a contradiction, a false claim about the repo, an ambiguous wording of an agreed
> criterion, a missing citation). `fundamental` changes or adds a Task, a criterion, an out-of-scope
> line or a decision, or answers an open question.
>
> **You are read-only.** Do not edit, create or reformat any file and run no mutating command. Output
> ONLY per the schema: exactly the keys `verdict` and `findings`.

**No memory write** (HARD-GATE): a recurring requirements gap the review surfaces is named in the
final report as a suggested lesson for the BA to record separately — never written to
`.agents/memory/`.

### Step 8 — Approval

The single gate. Present, in one message: the decisions with their defaults, the Task bodies, the
impact list, the conflicts, and the review's applied edits and 🔶 rethink signals. Then one
`AskUserQuestion`, recommendation first:

- **Approve** → `**Status:** Approved`, then Step 9.
- **Correct** → name what to change; fix it, re-run Step 6, return here.
- **Wait** → `**Status:** Waiting — <role>` with the paste-ready question (as the Step 2 exit); stage
  end marker; stop.

> This gate is a guardrail, not a shaping rule — it has no yield condition. There is no team-mode
> caller (Step 0 refuses a team clone), so it always asks.

### Step 9 — Terminal gate

Print the one row that matches `backlog × tracker`, name the next command, and stop:

**Plan owner** (Step 0's `bash .claude/lib/backlog-source.sh owner`; rules: `.agents/reference/plan-owner.md`) picks the Backlog column: `tracker`, `none` or `invalid` → the **no** rows, whatever the file holds; `local` → the **yes** rows, and a missing, empty or unrecognised backlog names `/setup:create-backlog` (or the repair) first — never the tracker create path; `legacy` → as below.

Without a backlog (or `legacy`), first list every `ready` Task as `<id> — <title> · Size <S>`. Name
the *New Tasks* command only when at least one Task is `ready`; a spec with only changes to existing
issues names the *Changes* column alone, and one with neither ends on the spec.

| Backlog | Tracker | New Tasks | Changes to existing issues |
|---|---|---|---|
| yes | jira | `/update-backlog <spec>` → its self-started review → `/jira draft` → `/jira send` | `/update-backlog <spec>` records them (protected Tasks → delta Task, `Jira refresh` marker); the Jira side through `/jira resync` / `send --ops-only` |
| yes | github | `/update-backlog <spec>` → its self-started review → `/github-sync` | `/update-backlog <spec>`; `/github-sync` is create-only — edits to an existing issue are listed for the BA |
| yes | none | `/update-backlog <spec>` | same |
| no | jira | `/jira create --ba-spec <spec>` — the ready Tasks one by one, each body verbatim with its parent and labels (`--task <id>` for one); **not** `/jira draft`, which reads backlog rows and needs the namespace | `/jira update` / `/jira comment` per key |
| no | github | `/create-task <draft>` per Task | listed for the BA (no edit command) |
| no | none | the spec stays the local record | — |

`<draft>` is one `ready` Task's title and full body from the spec's `## Tasks`, passed as free text —
never the whole spec.

A `legacy` backlog takes the **no**-backlog row, plus "regenerate with `/setup:create-backlog` to
route through `/update-backlog`". `/create-task` is never offered for a backlog Task — it refuses one.
`held` Tasks are listed as not ready, with the open question that holds them.

<TERMINAL-GATE>
**STOP. `/brainstorm-ba` is complete.** Report the spec path and the routing row. Do NOT auto-run the next command. Never `/plan-feature`.
</TERMINAL-GATE>

## Stage end marker (token usage)

At this command's definitive end — its work is done, or it stops for good (STOP, refusal, blocker,
the waiting exit) — run exactly this once, as its own Bash call from the repo root with nothing
chained before or after it, as the last step **before** the final report (or handback):

`bash .claude/lib/costs/runtime-mark.sh stage end brainstorm-ba`

Never at a pause that waits for the user (a question, an approval): the stage goes on after the
answer, and a plain reply records no new start. The call writes nothing itself; when the team
harness has registered the stage hook, the hook records it as this stage's end for
`cost.py report --by-stage` (`.agents/reference/token-usage.md` → Stages). Without the hook, and
inside a sub-agent, it does nothing.
