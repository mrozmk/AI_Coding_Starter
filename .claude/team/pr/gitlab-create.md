Create the draft PR against `{{LINE}}`: write a short body (what changed, why, the
   template checklist if the repo has one) to `{{RUN_DIR}}/pr-body.md`, then run
   `bash .claude/lib/team-pr.sh create --draft --head {{BRANCH}} --base {{LINE}} --title '<ticket
   title>' --body-file {{RUN_DIR}}/pr-body.md`.
   It prints pr=<id>; an open PR for this branch is returned, never duplicated.
   Do not run /pr-create and never run glab mr merge.
   No line of the body may start with "/" — GitLab runs such a line as a quick action, and the
   adapter refuses the body.
