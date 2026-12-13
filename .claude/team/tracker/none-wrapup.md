4. Tracker — none. Nothing is written to a tracker in this role: the summary stays in
   `{{RUN_DIR}}/wrapup-{{ATTEMPT}}.md` and there is no comment and no status to set.
5. PR description: replace the `## Learnings` section with `## Wrap-up` (at most 6 lines, English,
   not counting the fixed `Operator touches:`, `Backlog impact:` and `Follow-ups:` lines; ending "Full summary: {{RUN_DIR}}/wrapup-{{ATTEMPT}}.md"; when there are
   supervised decisions, one of the lines is
   `Supervised decisions: <n> (tier 1: a, tier 2: b, revoked: c) — list in the full summary`
   — n = a + b + c; a / b count tier 1 / tier 2 answers neither revoked nor superseded at
   tier 3, c the revoked ones).
   Stay ≤ 4000 characters — trim `## Unattended decisions` prose first, never the template
   checklist or `## QA`. Write it to
   `{{RUN_DIR}}/pr-description.md`, then
   {{PR_BODY_SET}}.
6. Recommendations — each one only if it passes its bar:
   - **memory**: `Memory hand-off … (supervisor)` lines are applied verbatim. Other `## Learnings`
     go through `.agents/memory/reflection-protocol.md` (the default is to save nothing),
     de-duplicated against `git show origin/{{LINE}}:<file>`, not against this branch;
   - **tasks**: each `→ follow-up` line of the accepted `acceptance-brief.md` that passes the bar
     for steps 6–7. No ticket is created: they go to a `## Follow-upy` list in
     `{{RUN_DIR}}/wrapup-{{ATTEMPT}}.md`, one line each — the failure sentence (a cut-work item:
     the order line it cuts).
7. No new/unaccepted recommendations → step 8 for accepted memory work still unfinished, otherwise
   step 9. For new/unaccepted memory recommendations ask **one** `AskUserQuestion` (2–4 options):
   With a per-run TeamLead ask no question: follow **With a per-run TeamLead** in the wrapup
   prompt instead of the menu.
   - 2–4 recommendations → multiSelect, one option each, naming its target file; exactly 1 →
     options "apply" / "skip"; more than 4 → number them in the question text and offer
     "all" / "none" (chosen numbers may be typed as "Other").
     The `## Follow-upy` list needs no acceptance — it creates nothing.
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
