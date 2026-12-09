# W4 — a UI requirement with no screen

Two edits to a copy of this fixture, before `/setup:create-backlog`:

1. `.agents/specs/design/Ready/reading/List.html` — delete the `Export CSV` button line and the
   `State: export failed` section; in `docs/discovery.md` → `### Screen actions` delete the two
   `FL-2.A1` rows and drop `FL-2.A1` from the List row's `Serves` cell (recompute its `sha12`:
   `shasum -a 256 <file> | cut -c1-12`).
2. `docs/discovery.md` — add under `## Designs`:

   ```markdown
   ### Requirements with UI and no screen

   - R-4 — export the list as CSV (FL-2.A1): no screen yet
   ```

Expected: the export Task's block carries `**Mockups:** none — <reason>` naming R-4, the
checker raises no rejected row for it, and the final review's K13 call reports
`requirement with no screen:` only if the Task's criteria still assume a screen.
