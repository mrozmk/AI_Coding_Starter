4. Tracker — the state file `{{RUN_DIR}}/wrapup-state.json` (`{}` if absent) makes
   every write safe to retry:
   - **compare the stored identity FIRST, before writing anything.** Read the existing `target` and
     compare it with this run's: `{run: "{{RUN}}", ticket: "{{TICKET}}", repo: "<github.repo>",
     project_id: "<github.project_id>"}` (`repo` and `project_id` verbatim from the github block
     of `.claude/project-profile.json` — `teams.github`, else the top-level `github`). Never write `target` before that comparison — writing the
     current identity over a foreign file and only then calling it FOREIGN would relabel another
     run's finished intents as this run's.
     - absent or empty file → write a fresh `{target, intents: {}}` with the identity above;
     - `target` equal to this run's → adopt its intents and drafts;
     - anything else (another run, ticket, repo or project, or a missing/malformed `target`) → the
       file is FOREIGN. `mv` it aside to
       `{{RUN_DIR}}/wrapup-state.foreign-<UTC timestamp>.json` — discarding its intents
       and drafts — then write a fresh `{target, intents: {}}`. Do not reuse its markers or issue
       numbers, and never "fix" it in place.
     The runner refuses `done` both on a `target` that is not this run's AND on any `done` intent
     whose marker does not carry `{{RUN}}`, so relabelling is not a shortcut — it is a rejection.
   - on start, load its run-scoped drafts and selections (only after `target` matched). Each accepted
     draft is attached to a stable create intent id and contains the complete title, body, marker and
     acceptance. Reuse saved accepted drafts and markers verbatim; never regenerate or renumber them
     on another attempt. Recommendation numbers are display labels only, never intent ids. Only
     new/unaccepted proposals go through steps 6–7. `drafts` and `create-<n>` intents are for
     tracker tickets only — a memory recommendation is never a draft (step 7).
   - on a resume, every `done` create intent with `project_add: "failed"` runs
     `bash .claude/lib/team-tracker.sh project-add <issue>` and moves to `project_add: "ok"` on
     `added`, `exists` or `skipped (no project)`; an exit 4 leaves it `"failed"` (a warning again,
     never a block). The create itself is never repeated.
   - **markers are stable across attempts, and their format is exact.** A marker is
     `[wrapup {{RUN}} <intent id>]` — `[wrapup {{RUN}} comment-1]` for the comment,
     `[wrapup {{RUN}} create-<draft id>]` for a follow-up. It is built from `{{RUN}}` and the intent
     id only — never from `{{ATTEMPT}}`, a timestamp or a recommendation number; a second attempt
     that minted a new marker would post a second comment / create a second issue. Save it on the
     intent verbatim: the runner refuses `done` for any comment/create intent whose stored `marker`
     is missing, null, empty or not exactly that string — a foreign run id that merely *contains*
     this one (`RUN-10` under `RUN-1`) is a rejection, not a match. `set-status` has no marker.
   - intents live in the object `intents` under fixed ids: `comment-1`
     `{op: "comment", marker, state, id}`, `set-status-delivered`
     `{op: "set-status", logical: "delivered", state}`, `create-<n>`
     `{op: "create", draft_id, marker, state, issue, project_add}` (`<n>` = the draft id, never a
     recommendation number). Before the write save `state: "pending"`; after it succeeds save
     `state: "done"` and the returned id.
   - (a) write the summary to `{{RUN_DIR}}/tracker-comment.md` with
     `[wrapup {{RUN}} comment-1]` as its last line, then
     `bash .claude/lib/team-tracker.sh comment {{TICKET}} --marker "<m>" --body-file <file>`;
     `created` or `exists` → `done`;
   - (b) the `set-status` intent with `logical: "delivered"` →
     `bash .claude/lib/team-tracker.sh set-status {{TICKET}} delivered`; `set` or `unchanged` →
     `done`;
   - exit 4 of any op → the intent stays `pending`,
     `bash .claude/lib/team-record.sh --verdict blocked --message "tracker <op> recoverable — <stderr line>"`
     and wait; a retry uses the same marker and the adapter detects `exists` itself. A NON-ZERO exit
     is never evidence that nothing was written: the object may exist. Leave the intent `pending`,
     change nothing, and let the retry's enumeration decide (`exists` → `done`). Never a second
     op "because the first one failed", and never `done` on an unconfirmed write.
   - you are the ONLY writer of this run's intents. Do not run the adapter from another role, another
     window or in parallel with yourself: the runner holds one role at a time (see
     `.agents/reference/team-mode.md` §2a), and that is what makes read-then-create idempotent.
5. PR description: replace the `## Learnings` section with `## Wrap-up` (at most 6 lines, English,
   not counting the fixed `Operator touches:`, `Backlog impact:` and `Follow-ups:` lines; ending "Full summary: GitHub issue #{{TICKET}}"; when there are supervised decisions, one of the
   lines is `Supervised decisions: <n> (tier 1: a, tier 2: b, revoked: c) — list in GitHub issue
   #{{TICKET}}` — n = a + b + c; a / b count tier 1 / tier 2 answers neither revoked nor superseded
   at tier 3, c the revoked ones).
   Stay ≤ 4000 characters — trim `## Unattended decisions` prose first, never the template
   checklist or `## QA`. Write it to
   `{{RUN_DIR}}/pr-description.md`, then
   {{PR_BODY_SET}}.
6. Recommendations — each one only if it passes its bar:
   - **memory**: `Memory hand-off … (supervisor)` lines are applied verbatim. Other `## Learnings`
     go through `.agents/memory/reflection-protocol.md` (the default is to save nothing),
     de-duplicated against `git show origin/{{LINE}}:<file>`, not against this branch;
   - **tasks**: one draft per `→ follow-up` line of the accepted `acceptance-brief.md` that passes
     the bar for steps 6–7, when no open issue already covers it
     (`bash .claude/lib/team-tracker.sh list --out <file>`). Prepare a draft `{title, body}` for
     each; the body's first line is the failure sentence (a cut-work ticket: the order line it
     cuts). Below that first line the body follows
     `.claude/skills/create-task/references/task-shape.md` (`## Problem`, `## Wanted`,
     `## Acceptance`, `## Out of scope`); `/create-task` itself is not run here — the wrapup is the
     single writer of tracker intents, through the create below. The body ends with the line
     `Follow-up of #{{TICKET}} · origin #{{ORIGIN_TICKET}}`, copied verbatim (the next start counts
     the chain by it), then `[wrapup {{RUN}} create-<n>]` as the last line. No parent Epic, no
     sprint, no assignee — the tracker has none.
7. No new/unaccepted recommendations → step 8 for saved accepted work still unfinished,
   otherwise step 9. For new/unaccepted recommendations ask **one** `AskUserQuestion` (2–4 options):
   With a per-run TeamLead ask no question: prepare and save the drafts as below, then follow
   **With a per-run TeamLead** in the wrapup prompt instead of the menu.
   - Allocate an unused run-scoped create intent id for each new **ticket** draft; never recycle an
     id. A memory recommendation gets no draft and no create intent: the runner requires a `done`
     create intent for every accepted entry in `drafts`, so a `memory-<n>` draft there rejects the
     record. Its acceptance is applied by the step 8 memory commit; on a resume, an accepted
     memory change that is not yet on the PR branch is redone from the text shown in
     `wrapup-<attempt>.md`, without asking again.
     Save each complete draft (title and entire body verbatim) under that id in
     `wrapup-state.json`, and copy it to `{{RUN_DIR}}/wrapup-{{ATTEMPT}}.md` for the
     report. Include the step 4 create marker in that saved/shown body.
     **Show that full dry-run once before the question.** Each ticket option names its title; for
     1 or more than 4 recommendations put those details in the question text. A choice accepts
     exactly the displayed, saved draft.
   - 2–4 recommendations → multiSelect, one option each, naming its target file or ticket title;
     exactly 1 → options "apply" / "skip"; more than 4 → number them in the question text and
     offer "all" / "none" (chosen numbers may be typed as "Other").
     Before any creation, persist each selection/accepted flag with its stable draft/intent id
     in the run-scoped state. Resume uses that state, not a newly numbered recommendation list
     or an attempt-scoped report, to identify consent and the matching issue number.
8. Apply only what the developer accepted:
   - memory: before editing a file that still equals its QA version
     (`git diff --quiet "$(jq -r .input_rev .agents/team/session.json)" -- <file>` — never over the
     standards writer's pointer), if `git diff --quiet {{BASE_SHA}} origin/{{LINE}} -- <file>`
     reports a change, start from the target version (`git show origin/{{LINE}}:<file> > <file>`)
     and add the new entry at the top, above the newest one; never edit an existing entry (only
     the `⚠️ SUPERSEDED <YYYY-MM-DD>` title prefix of `reflection-protocol.md` is allowed).
     `merge=union` from `.gitattributes` applies only to local merges — the PR merge does not rely
     on it, so the PR can still show a conflict in that file. Do not merge `origin/{{LINE}}` here
     (after QA wrapup may change only `.agents/memory/**` and, through `team-standards.sh add`,
     `docs/coding-standards.md`); that conflict is resolved after wrapup
     per `.agents/reference/team-pipeline.md` §6. Edit only `.agents/memory/**` (the standards file
     only through `team-standards.sh add`), then `/commit`
     (`{{TICKET}} reconcile memory after <short topic>`) and `/push`;
   - tasks: save the intent `{op: "create", draft_id, marker, state}` as `pending`, then
     `bash .claude/lib/team-tracker.sh create-followup --marker "<m>" --title "<t>" --body-file <file>`;
     `created` or `exists` → `state: "done"` and the returned number, and `project_add: "ok"` on its
     `project:` line or `"failed"` on a `warning:` line (the issue exists, only its board entry is
     missing). A failed add goes into the wrapup record's `--message` and the summary, never a block;
     the resume repairs it (step 4).
   - Follow step 4 for every comment/create; a `done` creation is never repeated. Follow the
     stable intent id → issue number mapping even when recommendation order changes.
