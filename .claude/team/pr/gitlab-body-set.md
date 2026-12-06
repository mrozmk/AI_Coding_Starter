`bash .claude/lib/team-pr.sh body-set {{PR}} {{RUN_DIR}}/pr-description.md`
   No line of the body may start with "/" — GitLab runs such a line as a quick action, and the
   adapter refuses the body.
