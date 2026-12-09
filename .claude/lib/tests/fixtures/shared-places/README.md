# Fixture: shared places (#529)

The acceptance's router example as a project on disk: CORE `E0-1` (Node `core`) is followed by
three MUST Tasks on different Nodes — `E1-1` (`orders`) and `E2-1` (`catalog`) both touch the
`one file` place `router` (`src/routes.ts`), `E3-1` (`billing`) touches none. On two team slots the
delivery plan starts `E1-1` and `E3-1` at the join, keeps `E2-1` back until one of them ends, and
reports the pair `E1-1 × E2-1 (place router)` in its width. Read by `delivery-plan.test.mjs`
(`fixture: the shared-places fixture names the router pair through the CLI`) and by the plan's
RUNTIME WALK flows F1 (`delivery-plan.mjs --root <this dir>`) and F2 (`backlog-check.mjs --root
<this dir>`, exit 0).
