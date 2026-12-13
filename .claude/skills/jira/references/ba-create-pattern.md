# BA create pattern — `/jira create --ba-spec`

Flow A's path for the Tasks of an approved `/brainstorm-ba` requirements spec: one `jira_create_issue`
per ready Task, its approved body sent byte for byte, under its parent Epic, with its labels (#462).
Entered from `SKILL.md` → Flow A. Every HARD-GATE invariant of `SKILL.md` holds.

The deterministic part is the extractor `.claude/skills/jira/scripts/ba-tasks.mjs`: it reads the
spec's Task blocks and prints one `create` payload per ready Task. Passing that payload into the MCP
call is this text's job — the steps below bind each field to it. The extractor also writes the
Task's `- **Key:**` receipt in the spec, through `ba-tasks.mjs receipt|verify` under a lock
(`<spec>.ba-lock`), and nothing else (#463): `pending <UTC> <nonce>` before the create,
`<KEY> (unverified)` once the key is back, `<KEY>` after the issue is checked against the spec. A Task
with a receipt is never created again; a rerun recovers it first.

---

## Input

`/jira create --ba-spec <spec> [--task <id>]`

- `<spec>` — an approved `/brainstorm-ba` requirements spec (`**Kind:** requirements`,
  `**Status:** Approved`) of a project without a backlog row for its Tasks, written with Task blocks
  (`/brainstorm-ba` Step 5 → Task block).
- `--task <id>` — only that ready Task (a rerun after a rejection, or one Task on purpose).

---

## Flow

**Step 1 — Route check, then extract.**

1. Run `bash .claude/lib/team-tracker.sh which` (the command `/brainstorm-ba` routes by).
   Anything but `tracker=jira` → stop before any Jira call: "the project's tracker is now `<t>` —
   use the current `/brainstorm-ba` Step 9 row, not `--ba-spec`".
2. If `.agents/backlog.md` exists with a new-format Task table header (`| Size |` and `| Depends on |`)
   → stop before any Jira call: "this project now has a backlog — run `/update-backlog <spec>`,
   then `/jira draft` → `/jira send`; `--ba-spec` is only for a project without one" (a Task created
   here would have no backlog row key, and `send` would create it again).
   **Plan owner** — `bash .claude/lib/backlog-source.sh owner` (rules: `.agents/reference/plan-owner.md`),
   before item 2, which applies only under `legacy`: under `tracker`, `none` or `invalid` the flow
   proceeds whatever `.agents/backlog.md` holds (it is not the plan). Under a local plan owner /jira create --ba-spec always stops before extraction:
   backlog absent or empty → "run `/setup:create-backlog` first"; unreadable or a legacy WP backlog →
   the checker's repair; readable → item 2's `/update-backlog` stop. Under `legacy` item 2 stays
   exactly as written.
3. Run `node .claude/skills/jira/scripts/ba-tasks.mjs <spec> [--task <id>]`.
   - Exit 1 → print its stderr verbatim and stop (nothing created). A `--task` on a Task with a
     receipt is refused here, naming the run without `--task` that recovers it.
   - Exit 0 → `tasks` (no receipt; each with its `sha`, in spec order), `created`, `unverified`,
     `pending` and `held`. Step 1b runs next; the "nothing ready to create" stop is at its end.

   A run on a spec with no `- **Key:**` line at all asks once, before Step 1b:
   "Was this spec created in Jira by an earlier /jira create --ba-spec run — even partly? (tak/nie)".
   - `tak` → the BA names the key of each Task already in Jira. Check the whole list before any
     write: every id is a ready Task in `tasks` and every key is named once — else re-ask. Then for each,
     `node .claude/skills/jira/scripts/ba-tasks.mjs receipt <spec> <id> <KEY> --existing` (writes
     `<KEY> (unverified)`; a refusal → stop, nothing created, and print the `receipt … --existing`
     commands of the keys not yet written: a spec with a receipt is never asked again, so they are
     recorded before the next run); then run the extractor once more
     (extract again), and Step 1b checks those keys like any unverified receipt.
   - `nie` → continue.

   A spec with any receipt is never asked: its history is settled in the spec.

**Step 1b — Recover (before any create).**

No Task is created while any receipt below is open. Scratchpad files only; the spec changes only
through `ba-tasks.mjs`.

- Each `unverified` Task: `jira_get_issue(<KEY>, fields="summary,parent,issuetype,description")`
  saved to `<scratchpad>/ba-issue-<id>.json`, then
  `node .claude/skills/jira/scripts/ba-tasks.mjs verify <spec> <id> --issue <file>`. Exit 0 → the
  receipt reads `<KEY>`; exit 3 → it stays flagged `(unverified)`: print the differences. Such a
  Task is never created again.
- Each `pending` Task (a create was claimed, its key never written back):
  1. `node .claude/skills/jira/scripts/ba-tasks.mjs jql <spec> <id>` prints the JQL (the parent's
     project, `reporter = currentUser()`, created since the attempt). Page it exactly as
     `/brainstorm-ba`'s scoped Jira read does, in a fresh directory per search
     `<scratchpad>/ba-search-<id>-<n>/` (`<n>` counts this session's searches; a retried search
     never reuses a state — the reader replays a finished one):
     `jira_search(jql=<printed>, fields="summary,created,parent,issuetype", limit=50)` saved to
     `<dir>/page-<p>.json`, then
     `node .claude/lib/jira-search-read.mjs page --state <dir>/state.json --page <that file>`;
     make the next call exactly as its line says until it prints `done`, `capped` or `incomplete`.
     An MCP error → `node .claude/lib/jira-search-read.mjs fail --state <dir>/state.json --reason "<HTTP <code> | MCP error>"`.
     Then `node .claude/lib/jira-search-read.mjs summary --state <dir>/state.json` saved to
     `<dir>/summary.json`. A `capped` read may be repeated once in a new directory with
     `page --max-keys <2 × the cap>`; until a read is complete, only `stop` is offered.
  2. `node .claude/skills/jira/scripts/ba-tasks.mjs match <spec> <id> --read <dir>/summary.json --search <page> [--search <page>]…`
     — every saved page of that search. It writes nothing and prints `{complete, candidates}`:
     the issues whose summary equals the Task's title and whose key no receipt holds.
  3. Each candidate: `jira_get_issue(<KEY>, fields="summary,parent,issuetype,description")` saved to
     `<scratchpad>/ba-issue-<id>-<KEY>.json`, then
     `node .claude/skills/jira/scripts/ba-tasks.mjs verify <spec> <id> --issue <file> --candidate <KEY>`
     (read-only: it checks the candidate, it writes nothing).
  4. Print the table `| Task | Próba od | Wyszukiwanie | Kandydat | Zgodny |`.
  5. Ask one question per pending Task, offering only what its search allows:
     - `adopt <KEY>` — only for a candidate whose verify exits 0, after a complete search;
     - `create` (only after a complete search: "w Jira nie ma issue z tej próby i no other /jira create --ba-spec run on this spec is in progress");
     - `stop`.

     An incomplete search (exit 3) offers only `stop`. One exception for `adopt`: a candidate
     whose only difference is `parent` with `issue: null` (verify adds the note `parent field
     empty`; the `epic_link` remedy) is offered once the BA confirms its Epic Link by hand; its receipt then stays unverified
     (Epic Link confirmed by the BA) and is never promoted.
  6. The answers: `adopt <KEY>` → `node .claude/skills/jira/scripts/ba-tasks.mjs receipt <spec> <id> <KEY> --attempt <attempt>`,
     then the `verify` above, as for an unverified Task. `create` →
     `node .claude/skills/jira/scripts/ba-tasks.mjs receipt <spec> <id> clear --attempt <attempt>`
     (the Task is creatable again). `stop` → end the walk; nothing is written.
  7. When the attempt is only minutes old and nothing was found, say so ("wyszukiwanie mogło
     jeszcze nie zindeksować issue — rozważ `stop` i ponowienie później"). An empty search never
     clears a receipt by itself.
- Then run the extractor again (with the same --task when the run has one; a scoped run has no
  receipts to recover); its `tasks` is the walk. An empty `tasks` on that fresh extraction →
  "nothing ready to create", list `created`, `unverified`, `pending` and `held` (with their
  questions), stop.

**Step 2 — Per Task, in order (one at a time).**

No second implementation of the per-issue write: each Task runs **Flow A steps 2–9** of `SKILL.md`
(preflight on the first MCP call), with these approved fields fixed and the hand-over rules of Flow A
step 4 applying:

- `project_key`, `summary`, `issue_type`, `description` and the parent come from `create`.
- The parent is verified and kept as Flow A verifies a handed-over parent — an Epic whose project
  equals `create.project_key`; a mismatch is the existing stop and ask.
- The description is used verbatim, with no template.
- Labels are the spec's (in `create.additional_fields`) merged with `$JIRA_DEFAULT_LABELS` — only
  the labels array changes.
- Components, a Bug's screenshots and attachments are gathered by Flow A as usual, before the dry-run.

The step 6 dry-run table gains one row:

    | Size | <size> (printed only — not sent) |

A Task cleared by `create` in Step 1b also gets the row
`| Poprzednia próba | pending od <since> — potwierdzone: brak issue |`.

The description printed under the table is **`create.description`, whole** — never a summary or an
excerpt. Then ask `Tworzę? [y/n/edit]`:

- `edit` changes only components, labels, assignee and queued files (the re-printed table shows
  them). For summary, body or parent say "to jest zatwierdzony tekst specu — zmień go w specu, nie
  tutaj" and re-ask.
- `y` →
  1. `node .claude/skills/jira/scripts/ba-tasks.mjs receipt <spec> <id> pending --sha <sha>` with the
     Task's `sha` from the extraction the dry-run showed. Exit ≠ 0 → stop, nothing created; "changed
     since the dry-run" → extract again and re-show the dry-run. Keep the last word it prints as
     `<attempt>`.
  2. Step 7's call, bound to the payload:
     `jira_create_issue(project_key=create.project_key, summary=create.summary, issue_type=create.issue_type, description=create.description, components=<as confirmed>, assignee=<as confirmed, omitted when none>, additional_fields=<create.additional_fields with the confirmed labels>)`.
  3. A key → `node .claude/skills/jira/scripts/ba-tasks.mjs receipt <spec> <id> <KEY> --attempt <attempt>`.
     If this fails, stop and print the key first (the receipt stays `pending`; the next run
     recovers it).
  4. `jira_get_issue(<KEY>, fields="summary,parent,issuetype,description")` → `ba-tasks.mjs verify`
     as in Step 1b; then Flow A steps 8–9 (attachments on the new key).
- `n` → skip this Task, go to the next.

Never `jira_batch_create_issues` — it drops the parent and the labels, and the walk confirms each
Task on its own.

**Step 3 — Definite 400s (one retry each, after a re-printed dry-run and a new `y`).**

**Definite rejection** is only a 400 whose message
names a create-payload field: the two remedies below, or a field-validation error naming `summary`,
`description`, `issuetype`, `project`, `labels`, `components` or `parent`.

Flow A step 7's two remedies, adapted:

- "parent field not available" → replace only the `parent` key with `epic_link` (same value) inside
  the same `additional_fields` — labels stay.
- A required custom field → ask for the value, add only that field.

Labels, edited components and a required custom-field value given for the retry go through the
workstation-path rule (a typed value holding a local path → re-ask) before the re-printed dry-run.
The one retry reuses the same attempt; nothing is written before it. A final definite rejection, or
an `n` at the re-printed dry-run (the first rejection was already definite) →
`node .claude/skills/jira/scripts/ba-tasks.mjs receipt <spec> <id> clear --attempt <attempt>` → `Odrzucone`.

Anything else is **unknown**, and the receipt `pending` stays: an error after which the issue may
exist (mcp-atlassian reads the issue back after its POST), a timeout, a retry with no definite
answer. Stop the walk (Step 5 reports what was reached).

**Step 4 — After a key.** A failed attachment upload is reported on the created key and finished
there, never by a rerun (`SKILL.md` Flow A steps 8–9).

**Step 5 — Report (Polish).**

- `Utworzone` — id → key + `$JIRA_URL/browse/<key>`.
- `Już utworzone (z poprzedniego uruchomienia)` — `created` from the extraction.
- `Adoptowane` — pending Tasks adopted in Step 1b.
- `Oflagowane (unverified)` — with the differences `verify` named.
- `Odrzucone` — a definite rejection: rerun `--task <id>` after fixing the cause.
- `Wstrzymane (pending)` — an **unknown** outcome (`Nieznany wynik`) or a `stop`: the next run
  recovers it in Step 1b.
- `Pominięte / nieosiągnięte` — answered `n`, or not reached after a stop.

Close with: "Spec zmienił się (linie `- **Key:**`) — zacommituj go. Ponowne uruchomienie
`/jira create --ba-spec <spec>` wznowi pracę: najpierw odzyskanie, potem brakujące Taski."
