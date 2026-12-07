Create the draft pull request against `{{LINE}}`: write a short body (what changed, why, the
   template checklist if the repo has one) to `{{RUN_DIR}}/pr-body.md`, then run
   `bash .claude/lib/team-pr.sh create --draft --head {{BRANCH}} --base {{LINE}} --title '<ticket
   title>' --body-file {{RUN_DIR}}/pr-body.md`.
   It prints pr=<id>; an open pull request for this branch is returned, never duplicated.
   Do not run /pr-create and never merge or decline the pull request (no REST merge or decline call).
