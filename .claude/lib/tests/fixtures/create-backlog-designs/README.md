# Fixture: create-backlog-designs

The input of the `/setup:create-backlog` headless walks (#527): the reading-list PRD and discovery
of `check-backlog-design`, with no backlog, and its Ready mockups with the four seeded K13 defects
removed (the rating slider rates 1–5 like R-5, no "Order a printed copy" button, the failed-save
error state shown, an "Export CSV" action mapped to FL-2.A1) and every screen's states drawn:
the empty, error, unread and not-your-list (R-3) variants and the links between the screens —
the gaps a K13 call kept as `/design-ui` actions in the first QA walks. The discovery carries a
`## Designs` screen map: the three Ready mockups `target`, `List-v0.html` a `variant` (never
tied), and one Figma frame (`node-id=7-8`, the list-privacy screen, R-3) with no file.

Copy the directory to a scratch project (add `.claude/` and `git init`), then run
`/setup:create-backlog` there. A correct run is expected to:

- write a `full` backlog whose story Tasks carry `**Mockups:**` lines — the HTML paths of the
  screens they trace, the Figma frame on the privacy Task, never `List-v0.html`;
- list the Figma frame as `<locator> not reviewed — external` in the review;
- end `ship` with `Baseline: recorded` and `Next step: /setup:delivery-plan`.

`w4-no-screen.md` lists the two edits that turn this fixture into the no-screen walk.
