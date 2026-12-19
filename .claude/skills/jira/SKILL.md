---
name: jira
description: Create, edit, search, comment, link, and transition Jira Cloud Epics, Tasks, and Bugs via mcp-atlassian. Use when the user mentions Jira, a PROJ-XXX issue key, or asks to create/update/search/comment/transition tasks, epics, or bugs. Supports bulk creation under a parent Epic, and `/jira sync` to mirror .agents/backlog.md (Epics/Tasks) into Jira.
when_to_use: |
  Triggered by phrases in Polish or English like "stwórz task", "create epic", "edytuj bug", "zaktualizuj", "dodaj komentarz", "add comment", "pokaż moje bugi", "show my bugs", "zmień status", "transition", "zablokuj przez", "blocked by", "powiąż z", "link to", or any reference to a Jira issue key (regex [A-Z]+-\d+). Also via explicit /jira invocation with optional subcommand as first argument: /jira bulk, /jira sync, /jira search, /jira transition, /jira comment, /jira link, /jira create, /jira update, /jira adopt, /jira triage. Handles Epic / Task / Bug only — no sub-tasks.
argument-hint: "[subcommand] [args...]"
allowed-tools: mcp__atlassian__jira_get_issue mcp__atlassian__jira_search mcp__atlassian__jira_search_fields mcp__atlassian__jira_get_project_issue_types mcp__atlassian__jira_get_create_fields mcp__atlassian__jira_create_issue mcp__atlassian__jira_update_issue mcp__atlassian__jira_add_comment mcp__atlassian__jira_transition_issue mcp__atlassian__jira_get_transitions mcp__atlassian__jira_create_issue_link mcp__atlassian__jira_get_link_types mcp__atlassian__jira_get_all_projects mcp__atlassian__jira_batch_create_issues Bash(node .claude/skills/jira/scripts/ba-tasks.mjs:*) Bash(bash .claude/lib/team-tracker.sh which) Bash(bash .claude/lib/backlog-source.sh owner) Bash(node .claude/lib/jira-search-read.mjs:*) Bash(node .claude/lib/jira-adopt.mjs:*) Bash(node .claude/lib/jira-triage.mjs:*)
---

# Jira skill

Single entry point for all Jira Cloud operations on Epics, Tasks, and Bugs. All MCP I/O goes through `mcp__atlassian__*` tools declared in `allowed-tools` above.

For parameter shapes and deeper protocol detail, defer to `.agents/reference/jira-mcp-atlassian.md`.

**Delivery order — when `.agents/backlog.md` exists.** In projects that have a backlog, it is the **planning source of truth**: Epics, Tasks, sizes and the dependency DAG live there, and each Task's acceptance criteria live in its Epic file `.agents/backlog/E<n>-<slug>.md` (read through `node .claude/lib/backlog-check.mjs --next-ids`, which prefers an approved spec in the Task's `Ref`). Jira **mirrors** it one-way via `/jira sync` — create-only, idempotent by the row's `Jira` cell, keys written back into the backlog (Flow H). Never reconstruct backlog ordering, structure or sizes from Jira, and never treat Jira as a second, parallel delivery map. Order, dependencies and sizes are authored locally by the person the adoption record names as `**Order author:**`, never derived from Jira; board rank, links and estimates are evidence for that person; an adopted row binds an existing key; create-only sync stays. **Adopted rows** (`.agents/backlog/adoption.md`, [jira-adoption.md](../../../.agents/reference/jira-adoption.md)): a row adopted from a client's existing issue has client-owned fields (its criteria, its description) — invariant: they are never written to Jira from local text.

The one thing Jira **does** own is the **workflow status of a synced Task** (umbrella decision D7): a Task row with a `Jira` key takes its `Status` from Jira, and `/brainstorm` Step 0 refreshes those cells **read-only**. A Task without a key keeps its local `Status` as authoritative. `/jira sync` itself never reads or writes `Status` and never transitions anything.

`/jira bulk` stays for **ad-hoc batches outside the backlog** — issues that have no backlog row. The backlog is optional: in a project without one none of this applies, and every flow below — create, update, search, comment, link, transition — works exactly as documented. `/jira bulk` is never the path for a `/brainstorm-ba` requirements spec — its Tasks go one by one through `/jira create --ba-spec` (Flow A).

---

<HARD-GATE>
Three invariants — they hold for every invocation, every turn, for the duration of the session. Never relax them.

1. **Dry-run first.** Every mutating operation (create, update, transition, comment, link, bulk-create) MUST present the plan as a markdown table or diff and wait for explicit user confirmation (`y`) before the mutating MCP call. Even if the user seemed to pre-approve in an earlier turn — re-display and re-ask. Jira has no transactions and no undo.

   **The printed draft is complete or it is not a draft.** Print the field table **and the entire rendered description body, verbatim** — never a summary, a list of section names, or "description as discussed above" — plus the list of files queued for upload. This binds hardest on Bugs, whose descriptions are long enough to tempt abbreviation. On `edit`, apply the user's corrections and re-print the whole draft again before asking.

   **Narrow team-wrapup exception (Flow A only).** `.agents/team/session.json` must exist with
   `role: "wrapup"`. The current run's `wrapup-state.json` holds the complete displayed draft
   and its acceptance under a stable create intent id; `wrapup-<attempt>.md` is a report copy.
   The developer or an authorized supervisor selected that recommendation in the wrapup step 7.
   Resume reuses that saved draft, marker and intent id without regeneration or renumbering.
   That selection replaces `y`: create exactly that accepted draft without a second dry-run or
   `Tworzę? [y/n/edit]`. It also authorizes only its listed uploads and the project's
   assignee / active-sprint defaults. Follow the wrapup prompt's separate intents/recovery for
   each write; a completed creation is not repeated to finish those operations. A changed draft
   returns to wrapup step 7 for acceptance. This exception does not waive preflight, required
   fields or parent verification. All other contexts and mutations retain the full dry-run and
   explicit `y`.

2. **No default creation.** If any of these is missing, STOP and ask — do not guess or fabricate:
   - `project_key` (fall back to `$JIRA_DEFAULT_PROJECT` only if set; otherwise ask)
   - `parent_epic_key` for Task and Bug (always required — no Task / Bug is created "free-floating"). For **Bug** the skill resolves a candidate itself and proposes it — see Flow A step 2.
   - `summary`
   - `issue_type` (Epic / Task / Bug only)
   - `components` when `$JIRA_DEFAULT_COMPONENTS` is empty AND user did not supply

   The local draft flows (H1 — `draft`, `drafts`, `edit`, `discard`, `export`) create nothing in
   Jira: there only `project_key` is required; `parent_epic_key` and `components` are enforced when
   `send` creates the issue.

3. **No sub-tasks.** Never emit `issue_type: "Sub-task"`. If the user asks for sub-tasks, explain the skill handles Epic / Task / Bug only, and offer to create Tasks under the same parent Epic instead.

4. **Backlog-driven creation goes through draft files.** Every Epic / Task that has a backlog row is created by `send` from its draft file (`draft` → groom → `send`). Direct paths exist only for issues with **no** backlog row: Flow A `--ba-spec` for the Tasks of an approved `/brainstorm-ba` requirements spec, and `bulk` for other ad-hoc batches. For `send`, invariant 1's "printed draft is complete" is met by the confirm showing the field table, the file list (path, size, AC count, `[internal]` spans stripped) and the **exact outgoing text** of every section that will leave — the user may open any file; `edit` re-prints.
</HARD-GATE>

---

## Step 1 — Environment preflight

The first MCP call of a session validates the environment — no shell probe. The `JIRA_*` credentials live in `.env` and reach only the MCP server process; they are invisible to this shell, so a shell check proves nothing. If any read-only tool (the flow's own first `jira_get_issue` / `jira_search`, or `mcp__atlassian__jira_get_user_profile`) returns `success: true`, the server is connected and authenticated. If the session already completed a successful MCP call, skip preflight entirely.

**On MCP error** — server disconnected, `401`, `403`, or an error about missing/blank `JIRA_*` env (`.env` absent or not loaded): hard-stop. Tell the user in Polish:

> MCP atlassian nie odpowiada poprawnie. Sprawdź:
>
> 1. Czy istnieje lokalny `.env` z realnymi wartościami `JIRA_URL`, `JIRA_USERNAME`, `JIRA_API_TOKEN` (skopiuj `.env.example` → `.env`). `.mcp.json` jest commitowany i bez sekretów — tylko wskazuje serwerowi `.env` przez `--env-file .env`.
> 2. Czy token jest ważny — nowy wygenerujesz na [id.atlassian.com/manage-profile/security/api-tokens](https://id.atlassian.com/manage-profile/security/api-tokens).
> 3. Czy Claude Code został **w pełni** zrestartowany po ostatniej edycji `.env` — serwer MCP czyta plik przy starcie, nie przy każdym wywołaniu.
>
> Szczegóły: [.agents/reference/jira-mcp-atlassian.md](../../../.agents/reference/jira-mcp-atlassian.md) sekcja "Setup".

**Skill-level defaults** (`JIRA_DEFAULT_PROJECT`, `JIRA_DEFAULT_COMPONENTS`, `JIRA_DEFAULT_LABELS`, `JIRA_BUG_EPIC`) live in `.claude/settings.local.json`, not `.env` — the MCP-server env never reaches the skill. UNSET is NOT a blocker — the skill asks when it needs a value.

---

## Step 2 — Subcommand dispatch

Inspect `$0` (first word of `$ARGUMENTS`). Route to the matching flow below:

| `$0` | Action |
|---|---|
| *(empty)* | Interactive assistant — ask what to do |
| `create` | Single-issue create (see Flow A); `create --ba-spec <spec> [--task <id>]` — the ready Tasks of an approved `/brainstorm-ba` spec, one by one (Flow A → `references/ba-create-pattern.md`) |
| `update` | Single-issue edit (Flow B) |
| `bulk` | Bulk create under parent (Flow C → `references/bulk-pattern.md`) |
| `sync [E<n>] [--unchecked]` | `draft` (silent for already-drafted rows) then `send` — one confirm per Epic group (Flow H1 + Flow H2) — refused while the backlog has no fresh review baseline (`--unchecked` records the skip) |
| `send [E<n> \| --all] [--ops-only] [--unchecked]` | Publish draft files: validate, recover, confirm the exact outgoing text, create sequentially, then each recorded post-create operation (Flow H2 → `references/send-pattern.md`) — refused while the backlog has no fresh review baseline (`--unchecked` records the skip) |
| `draft [E<n>]` — and `sync draft [E<n>]`, which is matched **before** plain `sync` | Backlog rows without a key → local draft files under `.agents/jira/inprogress/` — no MCP call (Flow H1 → `references/draft-pattern.md`) |
| `drafts` | List and validate draft files (AC vs the resolver, scope revision, duplicates) — local |
| `edit <path>` | Edit a draft file under `inprogress/` — local |
| `discard <E<n>>` | Delete an unsent draft folder after confirm — local |
| `export <dir>` | Back up `.agents/jira/` outside the repo — local |
| `resync <E<n> \| --all> [--dry-run] [--export <dir>]` | Read groomed Jira text back into `sent/` (approved sections only), report structural and AC drift, learn grooming patterns — read-only toward Jira (Flow I → `references/resync-pattern.md`) |
| `adopt <EPIC-KEY> [--epic-field parent\|epic-link]` | Stage one Jira Epic and its children read-only into `.agents/backlog/adoption/<EPIC-KEY>.md` for the order author; publish with `/update-backlog <that file>` (Flow J → `references/adopt-pattern.md`) |
| `triage [<EPIC-KEY>…]` | Compare adopted rows with the client's live issues, list the intake queue and the order view; decisions go to the Order author — read-only toward Jira (Flow K → `references/triage-pattern.md`) |
| `search` | JQL search (Flow D) |
| `comment` | Add comment (Flow E) |
| `link` | Create issue link (Flow F) |
| `transition` | Status change (Flow G → `references/transition-pattern.md`) |
| *anything else* | Treat entire `$ARGUMENTS` as natural-language intent — infer the verb, then route |

**Natural-language auto-trigger** (no `/jira` prefix, skill loaded by description match): same inference step as the last row above. Identify the verb (create / update / search / comment / link / transition), identify the issue key(s) if any, route to the matching flow. If intent is ambiguous, ask.

---

## Flow A — Create (single issue)

**`--ba-spec <spec>`** — the approved Task bodies of a `/brainstorm-ba` requirements spec, one create per ready Task: delegate entirely to [`references/ba-create-pattern.md`](references/ba-create-pattern.md). The extractor's summary, description and parent are used unchanged; every invariant above holds. Each Task's key is written back into its block as a `- **Key:**` receipt (`pending` → `KEY (unverified)` → `KEY` after the issue is checked against the spec), so a rerun of the same command recovers the interrupted creates with the BA's confirmation and creates only the Tasks still without a receipt.

1. **Identify** the target issue type: `Epic`, `Task`, or `Bug`. If user didn't say, ask.
2. **Gather required fields** per `references/field-matrix.md`:
   - Epic: `project_key` (or `$JIRA_DEFAULT_PROJECT`), `summary`.
   - Task: above + `parent_epic_key` — ask the user for it.
   - Bug: above, but **resolve the parent Epic yourself** instead of asking:

     ```
     jira_search(
         jql="project = <project_key> AND issuetype = Epic AND resolution = Unresolved",
         fields="summary",
         limit=50
     )
     ```

     Match the bug's subject area against the epic summaries and carry the best candidate into the dry-run **with a one-line rationale**. Decision rule, so "clear match" is not left to taste: a candidate wins only when it is the single epic whose subject area contains the bug's. When a runner-up is equally defensible, or the bug's symptom and root cause sit under different epics, that **is** the multi-epic case.

     Multi-epic or no match → fall back to the catch-all bug Epic `$JIRA_BUG_EPIC` and say so in the dry-run. Sanity-check the fallback by fetching its summary rather than trusting the key blindly; if `$JIRA_BUG_EPIC` is unset or does not resolve, ask the user.

     If the result set hits the 50-row cap, paginate with `start_at` — never silently truncate. The proposal is never applied silently: the user confirms it or overrides with any Epic key.
   - If any required field missing → stop and ask per HARD-GATE invariant 2.
3. **Fill optional fields** from `$JIRA_DEFAULT_COMPONENTS`, `$JIRA_DEFAULT_LABELS` if set; otherwise skip.
4. **Generate description** from the appropriate template in `references/description-templates.md`. Skip sections the user didn't provide content for — don't leave placeholders. For a **Bug**, also ask for screenshot paths proving the defect, and read `references/attachments.md` before the dry-run. A description handed over already rendered by `/create-task` is used verbatim — no template; a parent Epic it hands over (also for a Bug) is verified and kept instead of discovered; labels it hands over are kept, merged with `$JIRA_DEFAULT_LABELS` unless it hands them over as complete (a recommendation: exactly those, none when it hands over none); every other step (required fields, components, attachments, the dry-run with the whole description, the `y`) runs as usual.
5. **Components validation** — if any component name was provided:
   ```
   jira_get_issue(issue_key="<parent-or-first-issue-in-project>", fields="components")
   ```
   Build a valid-components set; drop unknowns from the plan with a note.
6. **Dry-run table** — add an `Attachments` row only when files are queued:
   ```markdown
   Tworzę <type> w projekcie <project_key>:

   | Field       | Value                                 |
   |-------------|---------------------------------------|
   | Summary     | ...                                   |
   | Type        | Bug                                   |
   | Parent      | PROJ-100 — <why this epic was chosen> |
   | Components  | backend                               |
   | Labels      | from-claude                           |
   | Attachments | shot-1.png, shot-2.png                |
   | Assignee    | (none)                                |
   | Priority    | (default)                             |

   Description:
   <the entire rendered markdown, verbatim — see HARD-GATE invariant 1>

   Tworzę? [y/n/edit]
   ```
7. On `y`:
   ```
   jira_create_issue(
       project_key="...",
       summary="...",
       issue_type="Task",
       description="<markdown>",
       components="backend",
       additional_fields='{"parent": "PROJ-100", "labels": ["from-claude"]}'
   )
   ```
   - On 400 "parent field not available" → retry with `'{"epic_link": "PROJ-100"}'`.
   - On 400 about a required custom field → show error, ask user for value, retry once with the field added. Offer to capture the pattern to `.agents/memory/domain/jira.md`.
8. **Attach queued files**, if any — per `references/attachments.md`: stage into `.jira-attachments/`, `jira_update_issue(..., fields="{}", attachments=...)`, then verify against `uploaded[]` / `failed[]`. **Never trust the response's `success` flag** — it returns `true` even when every file failed.
9. **Report** — the key first, then the attachment outcome:
   ```
   Utworzone: <NEW-KEY> — $JIRA_URL/browse/<NEW-KEY>
   Załączone: shot-1.png · Nieudane: shot-2.png (<error>)
   ```
   A failed upload never invalidates the created issue.

---

## Flow B — Update (single issue)

1. **Fetch current state** for diff:
   ```
   jira_get_issue(issue_key="$1", fields="summary,status,priority,labels,components,assignee,description,parent")
   ```
2. **Apply user's change** to the fetched state — produce a diff.
   **Adopted rows** (plan owner `local` / `legacy` only, with `.agents/backlog.md` present), before the dry-run table: when the diff changes `description` and `$1` leads some Task row's `Jira` cell, run `node .claude/lib/backlog-check.mjs --next-ids <Task id>`. `adoption.problems` present → refuse the `description` change: "adoption.md is invalid — <first problem>; repair it first (.agents/reference/jira-adoption.md)"; `adopted.criteria` or `adopted.description` is `client` → refuse the `description` change: "`$1`'s description is client-owned (adoption.md) — the client changes it in Jira". Every other field of the diff proceeds.
3. **Dry-run table** showing before/after:
   ```markdown
   Zmiany dla $1:

   | Field     | Before      | After       |
   |-----------|-------------|-------------|
   | Priority  | Medium      | High        |
   | Labels    | ...         | ..., urgent |

   Kontynuować? [y/n]
   ```
4. On `y`:
   ```
   jira_update_issue(
       issue_key="$1",
       fields='<JSON-string of changed fields only>',
       components="<if components changed>",
       additional_fields='<if additional_fields changed>'
   )
   ```
   - **Labels are replaced wholesale.** If user said "add label X", merge with existing (from step 1) before passing.
   - **Components are replaced wholesale** — same merging rule.
5. **Report**: `Zaktualizowane: $1`.
6. **Refresh markers** — when the PRD `## Change log` has `**Jira refresh:** $1 pending` entries,
   offer (previewed, per entry) to close those **whose decision this update realises** — the live
   AC / description now carries the resolver's current text for the Tasks that `D-n` names (verified
   by a read). An unrelated update (priority, labels) never closes an entry.

**Status changes are NOT done via update.** Delegate to Flow G.

---

## Flow C — Bulk create

Delegate entirely to [`references/bulk-pattern.md`](references/bulk-pattern.md). Read that file when entering this flow.

Summary of invariants carried through: validate parent is Epic → `validate_only=true` pre-flight → confirm table → `validate_only=false` execute → full/partial report.

---

## Flow D — Search (JQL)

1. **Resolve input**:
   - If `$1` matches a cookbook id (keyword like `open-bugs`, `my-recent`, `high-prio-bugs` etc. from [`references/jql-cookbook.md`](references/jql-cookbook.md)) → use the mapped JQL.
   - If `$ARGUMENTS` looks like raw JQL (contains `=`, `~`, `AND`, `OR`) → use as-is.
   - Otherwise (natural language like `"moje bugi"`, `"open tasks"`) → translate to JQL:
     ```
     Interpretuję jako: project = $JIRA_DEFAULT_PROJECT AND type = Bug AND assignee = currentUser() AND resolution = Unresolved
     Użyć? [y/edit]
     ```
     Wait for confirmation — search is safe but misinterpreted JQL wastes the turn.
2. **Ensure project clause**: if the JQL has no `project =` and `$JIRA_DEFAULT_PROJECT` is set, prepend `project = $JIRA_DEFAULT_PROJECT AND (...)`.
3. **Execute**:
   ```
   jira_search(
       jql="<resolved>",
       fields="summary,status,assignee,priority,issuetype,parent",
       limit=50
   )
   ```
4. **Render** a markdown table:
   ```
   | Key       | Type | Summary            | Status      | Assignee  | Priority |
   |-----------|------|--------------------|-------------|-----------|----------|
   | PROJ-123  | Bug  | Login returns 500  | In Progress | j.smith   | High     |
   ```
5. If `total > 50` → note the total count and ask: `Pokaż następne 50 czy zawęzić query? [next/narrow/skip]`.

---

## Flow E — Comment

1. **Gather**: issue key (`$1` or from prompt), comment body (rest of prompt). Both required.
2. **Dry-run**:
   ```
   Dodaję komentarz do <KEY>:

   <rendered markdown>

   Dodać? [y/n]
   ```
3. On `y`:
   ```
   jira_add_comment(issue_key="<KEY>", comment="<markdown>")
   ```
4. **Report**: `Dodany komentarz do <KEY>`.

Comments are public in Jira — the dry-run is important even for short text.

---

## Flow F — Link

Two-phase:

1. **Discover link types** (cache in-session after first call):
   ```
   jira_get_link_types()
   ```
   Each result has `name` (e.g. "Blocks"), `inward` (e.g. "is blocked by"), `outward` (e.g. "blocks").
2. **Resolve the user's phrasing** to a link type + direction. Examples:
   - `"PROJ-1 blocks PROJ-2"` → link-type=`Blocks`, inward=`PROJ-1`, outward=`PROJ-2`
   - `"PROJ-1 is blocked by PROJ-2"` → link-type=`Blocks`, inward=`PROJ-2`, outward=`PROJ-1`
   - Ambiguous → ask.

   The blocker is the **inward** issue: mcp-atlassian passes `inward_issue_key` / `outward_issue_key`
   straight through as REST `inwardIssue` / `outwardIssue`, and Jira renders
   `inwardIssue=A, outwardIssue=B` with type Blocks as "A blocks B".
3. **Dry-run**:
   ```
   Tworzę link: <inward-KEY> <outward-phrase> <outward-KEY>

   Kontynuować? [y/n]
   ```
4. On `y`:
   ```
   jira_create_issue_link(
       link_type="<type-name>",
       inward_issue_key="<blocker KEY>",
       outward_issue_key="<blocked KEY>"
   )
   ```
5. **Verify** with `jira_get_issue(<blocked KEY>, fields="issuelinks")`: the blocker must appear
   under the type's `inward` phrase (`"is blocked by"`). If it shows under `"blocks"` instead, report
   the mismatch and stop — never auto-flip or delete the link.
6. **Report**: `Utworzony link: ...`.

---

## Flow G — Transition

Delegate entirely to [`references/transition-pattern.md`](references/transition-pattern.md). Read that file when entering this flow.

Summary of invariants carried through: `jira_get_transitions` first → pick id → fetch current status → confirm diff → execute with required fields if any.

---

## Flow H — Sync (backlog → Jira) = H1 draft + H2 send

**Plan owner** — `bash .claude/lib/backlog-source.sh owner` (rules: `.agents/reference/plan-owner.md`), first in Flows H, H1, H2 and I: `tracker` → stop: "plan owner is tracker — the tracker owns the plan; take requirement work to /brainstorm-ba"; `none` → stop: "plan owner is none — this project keeps no plan; record a local owner with /setup:start --rerun first"; `invalid` → stop with the `repair=` line; `local` and `legacy` → the flow as written. R6: the op runs again after the user's confirmation and before each sequential write-back of a key into the backlog; on a switch the flow stops, writes nothing more and lists the issues already created for recovery. The ad-hoc flows (A–G: create, update, search, comment, link, transition) do not depend on the owner.

First — before H1 writes any draft — `sync` runs `node .claude/lib/backlog-check.mjs` and then the
review gate `node .claude/lib/backlog-check.mjs --review-gate "/jira sync"` (add `--unchecked` when
the argument has it). Exit 1 → print its output verbatim and stop. The H2 send of this run then
skips its own gate, and only after this check passed in the same run.

`sync` runs Flow H1 (draft, silent for rows already drafted) and then Flow H2 (send) for every
folder. The shared primitives — correlation label, Step 0 recovery, the Step 2 estimate resolver,
the Step 4 metadata check, the Step 6 create/verify primitive, Step 7 link reconciliation, the
Step 8 report shape — live in [`references/sync-pattern.md`](references/sync-pattern.md).

## Flow H2 — Send (draft files → Jira)

Delegate entirely to [`references/send-pattern.md`](references/send-pattern.md): validate locally
(revisions, row match, AC vs the resolver) → checker → recover (labels + pending `ops`) → strip
draft-only sections and `[internal]` → metadata → confirm the exact outgoing text → create the Epic,
then the Tasks sequentially (key written back before verification) → each post-create operation
recorded in the draft's `ops` (pending → verify → done) → move each finished issue to `sent/` →
close the `D-n` refresh markers the run realised → report.

### Summary of the sync primitives

Summary of invariants carried through: `node .claude/lib/backlog-check.mjs` must pass → recover orphans by the `<namespace>:<row id>` correlation label → `jira_get_project_issue_types` + `jira_get_create_fields` prove `parent` / `labels` / estimate are on the create screen (there is no Jira-side dry-run for this flow) → confirm table + every description verbatim per Epic group → **sequential** `jira_create_issue`, each key written back as `KEY (unverified)` immediately and promoted to `KEY` only after `jira_get_issue` verifies it → `Blocks` links reconciled against existing `issuelinks` → report with skipped / deferred / failed rows.

**Creation is create-only, and only `Jira` cells are written** (plus the ` · unchecked:` skip field on the `**Last check:**` line when the run passed `--unchecked`). Post-create operations (Epic Scope links, attachments, initial transition, open-questions comment, links, AC repair) are separate, recorded in the draft's `ops` before execution and marked `done` after verification; nothing else edits an issue. `Status` is never touched and batch create is never used (`sync-pattern.md` → Why sequential creates explains why that transport loses `parent`, labels and the estimate).

## Flow H1 — Draft (backlog → local files)

Delegate entirely to [`references/draft-pattern.md`](references/draft-pattern.md). Covers `draft`,
`drafts`, `edit`, `discard`, `export`. **No MCP call in any of them** — they read the backlog, the
specs and the files, and write only under `.agents/jira/` (`export` also writes to the backup
directory the user names, outside the repo). Identity is the frontmatter
`backlog_row`; AC come verbatim from the resolver and are read-only in the draft; re-drafting
refreshes only machine-owned sections, so grooming survives.

## Flow I — Resync (Jira → `sent/`, drift, patterns)

Delegate entirely to [`references/resync-pattern.md`](references/resync-pattern.md). **Read-only
toward Jira.** Content changes are applied to `sent/` only after a per-issue approval; remote
structure (links, parent) and AC changes are reported as drift with a suggested `/update-backlog`
intent or a queued `send --ops-only` operation — never adopted; grooming patterns go to memory
(appended at the END) and, once confirmed in two runs, to a proposed diff of the editable style
defaults.

## Flow J — Adopt (a named Jira slice → staging file)

Delegate entirely to [`references/adopt-pattern.md`](references/adopt-pattern.md). **Read-only
toward Jira.** Refused under plan owner `tracker`, `none` or `invalid` (it writes the local plan's
staging file). It reads one Epic and its children and stages them with
`node .claude/lib/jira-adopt.mjs stage` for the order author, who decides every row; the publish is
`/update-backlog <staging file>`. Adopted rows are bare keys: `/jira sync` creates no link on them
(Step 7), and `/jira send` writes no Epic scope onto an adopted Epic.

## Flow K — Triage (adopted rows ↔ the client's Jira)

Delegate entirely to [`references/triage-pattern.md`](references/triage-pattern.md). **Read-only
toward Jira.** Refused under plan owner `tracker`, `none` or `invalid` (nothing is adopted there).
It reads the adopted bindings, their watched dependencies and the slices' children, and
`node .claude/lib/jira-triage.mjs triage` classifies them against the reviewed baseline
`.agents/backlog/adoption-reviewed.json`: drift becomes a refresh or a decision for the
`adoption.md` Order author, new children an intake queue, board rank an order view. It writes the
local report `.agents/jira/triage/<UTC>.md` and, through `jira-triage.mjs accept`, the committed
baseline; a team role session closes no decision.

---

## Field conventions (quick reference)

- **`components`**: comma-separated string, no spaces — `"backend,api"`.
- **`parent`** (Task/Bug under Epic): via `additional_fields='{"parent": "EPIC-KEY"}'`. Fall back to `{"epic_link": "..."}` on error.
- **`description` and `comment`**: markdown. `mcp-atlassian` converts to ADF.
- **`labels`**: inside `additional_fields` as array of strings — `'{"labels": ["x","y"]}'`.
- **`additional_fields`**: a JSON **string** (stringified JSON), not a dict literal.
- **`attachments`**: comma-separated paths on `jira_update_issue`, after the issue exists. Paths must resolve **inside the project root** — see [`references/attachments.md`](references/attachments.md).

Full matrix: [`references/field-matrix.md`](references/field-matrix.md).

---

## Error handling

- **4xx / 5xx from MCP**: show the raw error body to the user. No automatic retry. No swallowing.
- **400 about required custom field**: show error, ask user for value, offer to capture the field-id → project mapping to `.agents/memory/domain/jira.md` so future calls pre-populate.
- **401**: `JIRA_API_TOKEN` likely expired. Tell user to regenerate at `id.atlassian.com`.
- **403**: permissions issue. Name the project key and `$JIRA_USERNAME`.
- **404 on issue key**: do not retry with different casing — just report not-found.
- **429 rate limit**: show error, suggest waiting. Do not auto-retry.
- **Missing required user input**: HARD-GATE invariant 2 — stop and ask.

---

## Language

User-facing prompts, confirmations, and reports: **Polish**. Skill internals (this file, references): **English**.

Example confirm prompt: `"Tworzę? [y/n/edit]"` — not `"Create? [y/n/edit]"`.
