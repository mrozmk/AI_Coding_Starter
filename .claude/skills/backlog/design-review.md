# Design review — K13: the mockups against the requirements

Read by `@start-critic` as `METHOD` in the `/check-backlog` design step (`RULES: K13`), and by the
step 8 Codex pass when the design set is non-empty. The rule and its severities sit in
`.claude/skills/backlog/backlog-rubric.md` (K13); this file is how to sweep it.

## The set

- `node .claude/lib/backlog-check.mjs --mockups [--dir <path>]` builds it — the spawn's `MOCKUPS`
  is its `mockups[].path` list, every admitted mockup in every scope.
- Admission (one rule for a discovered and a tied path): the real path (symlinks followed) is
  inside the repo and outside `.agents/sources/`, a regular file, with an extension of
  `.html .htm .png .jpg .jpeg .webp`. The default dir is the one `/design-ui` Phase 0 uses:
  `.agents/specs/design/Ready/`; a project that keeps its mockups elsewhere names the dir in
  `CLAUDE.md` or `.agents/memory/architecture.md`. The dir walk never lists a file under
  `.agents/sources/` (a `--dir` there adds nothing) and never a PDF.
- **A PDF page** — a tie `<repo path>.pdf#page=<n>` (`n` ≥ 1, tie only): admitted when the file is an
  in-repo regular `.pdf`; it stays in `MOCKUPS` with its `#page=<n>`, is read with the Read tool's
  page selection (that page only) and is hashed as its file. A `.pdf` tie without a valid page is
  rejected `a PDF tie needs #page=<n>`.
- **A Figma frame** — an `https://www.figma.com/` or `https://figma.com/` link of kind `design`,
  `file` or `proto` with a `node-id`: admitted by its syntax into the set's `external` list
  (`[{ locator, tasks }]`, canonical `https://www.figma.com/design/<fileKey>?node-id=<id>`), never
  into `MOCKUPS` — not read, not hashed. A Figma link with no `node-id` is rejected
  `a Figma tie needs a frame (node-id)`; any other URL `not a mockup type`.
- **`none — <reason>`** (also `none – …`, `none - …`) on the line ties nothing: no tie, no rejected
  row — the Task says why it has no screen.
- A tie whose real path is under `.agents/sources/` is rejected
  `inside .agents/sources — the backlog never reads the sources`: no source byte is read, hashed or
  handed to Codex.
- A tied path the checker rejected (`rejected`: `not found` · `outside the repo` ·
  `not a regular file` · `unsupported name` · `not a mockup type` · and the three reasons above)
  arrives in `PRIOR` as checker context. It is **never a finding**.

## The tie

- A Task's block in its Epic file may carry one line `**Mockups:** <path>[, <path>…]` —
  repo-relative paths, PDF pages and Figma frame links (The set), backticks allowed, or one
  `none — <reason>` — after the Task's other label lines (below its `>` meta line, never between
  the heading and it). `--mockups` lists each admitted path with the live Tasks tying it
  (`tasks: []` = untied), and each Figma frame under `external`.
- Written by the Epic author at creation (`/setup:create-backlog` stage 2, from
  `docs/discovery.md` → `## Designs`, feeding designs only), by `/update-backlog` (`link` intent)
  or by hand — never by this review. A locator is recorded or found, never guessed from a screen
  name. A tie is a pointer, not proof: a tied mockup is judged by its content like an untied one.

## Reading

- An HTML file: read it whole as text; judge every visible element — headings, labels, fields,
  buttons, links, badges, messages, list rows. The `/design-ui` frontmatter is metadata, never a
  screen element.
- An image: look at it before judging it.
- A PDF page (`<path>.pdf#page=<n>`): read that page with the Read tool's page selection and judge
  it like an image. The step 8 Codex pass gets it as a file to open at that page, never an
  `IMAGES` line; a page Codex could not open is named `unreviewed by Codex`.
- An external locator (a Figma frame in `external`): never read. A Task tied to one counts as
  having a screen for kind 1; kinds 2–4 are not judged for it; the report names it
  `<locator> not reviewed — external`, never an `unreadable mockup:` finding.
- Inventory each screen first: its fields, its actions, the states it shows (the default one plus
  any empty, error, loading or no-permission variant).

## Requirements → screens (kinds 1, 3, 4)

- **Whole-backlog run** (`SCOPE: all`) — the starting set: every active UI-bearing `R-n` of the PRD
  and every activity of a discovery flow (`FL-n.Ak`), also one traced only by an outside row or by
  no Task, plus the current criteria of every live Task.
- **Scoped run** — the in-scope Tasks' current criteria and the `R-n` / `FL-n.Ak` they trace.
- Cite the Task id when one exists, else the `R-n` / `FL-n.Ak` itself. A Task with several
  uncovered requirements or criteria gets one `requirement with no screen:` finding that names
  each of them — two findings with the same `where` and label are one after the dedup.
- A requirement with no user-visible outcome (backend, data, ops) is not UI-bearing: it raises
  nothing.
- The current view of every live Task and every approved spec in a live Task's `Ref` are in the
  spawn so coverage is judged against the whole backlog; `SCOPE` still decides what is reported.

## Screens → requirements (kind 2)

- Every field, action and state a mockup shows → a live Task whose Summary, scope lines
  (`In scope` / `Out of scope`) or current criteria cover it.
- **Outside rows cover too:** an element is covered by an `X-n` row of `## Outside the dev backlog`
  whose Owner, Item and traced requirement actually deliver that element. A shared trace alone is
  not enough.
- In a scoped run, report kind 2 only for a mockup tied to an in-scope Task, or for an untied one
  you propose to tie to an in-scope Task. The recorder pays for this narrowing: a scoped review
  over a non-empty design set maintains no baseline once a Task of the baseline changed or went
  away (`/check-backlog` step 10).

## The labels

Each finding's `problem` starts with exactly one label; `where` takes the shape of its kind, with
no invented side:

| Label | `where` |
|---|---|
| `requirement with no screen:` | `<Task id \| R-n \| FL-n.Ak> · no mockup of the design set` |
| `screen with no requirement:` | `<mockup path> · <element>` |
| `contradiction:` | `<Task id \| R-n> · <mockup path> · <element or state>` |
| `missing state:` | `<Task id \| R-n> · <mockup path> · <element or state>` |
| `untied mockup:` | `<mockup path> · <Task id>` — its `fix` starts `tie to <Task id>` |
| `unreadable mockup:` | `<mockup path> · <reason>` |

- `rule` is `K13` on every finding.
- An admitted mockup you cannot open or decode is reported as `unreadable mockup:`, never skipped:
  the review is then incomplete (`/check-backlog` step 3 records no review).
- An untied mockup whose content matches no Task is judged by kinds 1–4 only; propose a tie only
  when one live Task's behaviour is what the screen shows.

## States

`empty, error, loading, no permission` — judged where the requirement assumes them: a list that
can be empty, a save that can fail, a fetch that takes time, a resource another user may not see.
A state no requirement and no criterion assumes is no finding.

## Severities

| Kind | Finding | Severity |
|---|---|---|
| 1 requirement with no screen | an `R-n`, `FL-n.Ak` or current criterion with a user-visible outcome that no mockup shows | `major` on a critical flow (a CORE / MUST Task's, or a critical activity), else `minor` |
| 2 screen with no requirement | a field, action or state a mockup shows that no live Task's Summary, scope lines or current criteria cover | `major` when it is an input or action a developer would have to build (hidden work), else `minor` (static copy, decoration) |
| 3 contradiction | a mockup shows something differently from a current criterion or an `R-n` (a value, a rule, a flow order, a label that carries meaning) | `major` |
| 4 missing state | a screen exists but an empty, error, loading or no-permission state the requirement assumes is not shown | `major` when a current criterion names that state, else `minor` |
| tie proposal | a mockup tied to no live Task whose content matches a Task | `minor`, `fix`: `tie to <Task id>` |

Every K13 finding is `patchable`.

## Modes

- Existing current, non-withdrawn criteria are graded in **both** modes.
- Under `MODE: structure` a Task with no criteria yet is judged by its Summary and the `R-n` /
  `FL-n.Ak` it traces. A missing criterion is never a K13 finding.

## Fixes

- A fix that only changes a mockup is a design action — `fix`: `/design-ui <screen>` — never a
  backlog intent.
- A backlog fix routes as `/check-backlog` step 5 states: `add`, `edit`, withdraw + new id, a
  spec-owned criterion → "revise `<spec>`", `outside-add` for a design deliverable another team
  owns, a tie → `link`.

## Examples (a reading-list product)

- `requirement with no screen:` — `E1-4 · no mockup of the design set` — R-4 exports the list as
  CSV, but no screen offers an Export action. Fix: `/design-ui List` (add the action).
- `screen with no requirement:` — `.agents/specs/design/Ready/reading/List.html · "Suggest a
  book" button` — no Task builds suggestions. Fix: drop it from the mockup, or `add` a Task
  tracing a new requirement.
- `contradiction:` — `E1-2 · .agents/specs/design/Ready/reading/Book.html · due-date field` — the
  screen asks for a due date, E1-2.AC2 stores the read date. Fix: the mockup or a criterion rewrite.
- `missing state:` — `E1-1 · .agents/specs/design/Ready/reading/List.html · empty list` — E1-1.AC3
  names a message for an empty list; the screen shows only a full one. Fix: `/design-ui List`.
- `untied mockup:` — `.agents/specs/design/Ready/reading/Stats.html · E1-5` — the screen shows the
  reading statistics E1-5 delivers. Fix: `tie to E1-5`.
