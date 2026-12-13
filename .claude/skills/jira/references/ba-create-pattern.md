# BA create pattern — `/jira create --ba-spec`

Flow A's path for the Tasks of an approved `/brainstorm-ba` requirements spec: one `jira_create_issue`
per ready Task, its approved body sent byte for byte, under its parent Epic, with its labels (#462).
Entered from `SKILL.md` → Flow A. Every HARD-GATE invariant of `SKILL.md` holds.

The deterministic part is the extractor `.claude/skills/jira/scripts/ba-tasks.mjs`: it reads the
spec's Task blocks and prints one `create` payload per ready Task. Passing that payload into the MCP
call is this text's job — the steps below bind each field to it.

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
   - Exit 1 → print its stderr verbatim and stop (nothing created).
   - Exit 0 with an empty `tasks` → "nothing ready to create", list `held` with their questions, stop.
   - Exit 0 otherwise → the `tasks` array, in spec order, is the walk.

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

and the description printed under it is **`create.description`, whole** — never a summary or an
excerpt. Then ask `Tworzę? [y/n/edit]`:

- `edit` changes only components, labels, assignee and queued files (the re-printed table shows
  them). For summary, body or parent say "to jest zatwierdzony tekst specu — zmień go w specu, nie
  tutaj" and re-ask.
- `y` → step 7's call, bound to the payload:
  `jira_create_issue(project_key=create.project_key, summary=create.summary, issue_type=create.issue_type, description=create.description, components=<as confirmed>, assignee=<as confirmed, omitted when none>, additional_fields=<create.additional_fields with the confirmed labels>)`;
  then Flow A steps 8–9 (attachments on the new key).
- `n` → skip this Task, go to the next.

Never `jira_batch_create_issues` — it drops the parent and the labels, and the walk confirms each
Task on its own.

**Step 3 — Definite 400s (one retry each, after a re-printed dry-run and a new `y`).**

Flow A step 7's two remedies, adapted:

- "parent field not available" → replace only the `parent` key with `epic_link` (same value) inside
  the same `additional_fields` — labels stay.
- A required custom field → ask for the value, add only that field.

A second failure, or any other error → stop the walk (Step 5 reports what was reached).

**Step 4 — After a key.** A failed attachment upload is reported on the created key and finished
there, never by a rerun (`SKILL.md` Flow A steps 8–9).

**Step 5 — Report (Polish), four lists.**

- `Utworzone` — id → key + `$JIRA_URL/browse/<key>`.
- `Odrzucone` — a definite 4xx: rerun `--task <id>` after fixing the cause.
- **unknown** — `Nieznany wynik`: the call errored without a definite rejection; check Jira for the
  summary under the parent before any rerun.
- `Pominięte / nieosiągnięte` — answered `n`, or not reached after a stop.

Close with: "Ponowne uruchomienie całego specu utworzy duplikaty — dla brakujących użyj
`--task <id>`" (receipts and resume: #463).
