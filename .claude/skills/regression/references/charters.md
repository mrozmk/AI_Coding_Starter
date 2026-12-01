# Explore charters — how a slot agent explores one pair

A pair is one scenario on one device. For each pair of your batch, in order:

## 1. The scenario itself

Walk the scenario's `Steps` from the base URL and check every clause of its `Expected`. This alone
decides between `pass` and `fail` for the pair.

## 2. Three charters, inside the pair's Effect

- **Detours** — back and forward mid-flow, a reload at each step, the same flow in a second tab, a
  deep link straight into a later step.
- **Inputs** — the boundaries of valid inputs only: the shortest and longest accepted value, the
  smallest and largest accepted quantity, an accepted value with surrounding spaces.
  **Valid inputs only** on production (regression.md §10 and §18): never a malformed, guessed or
  injected value, never a value meant to make the server fail.
- **Device** — on mobile: controls that only the small viewport shows (menus, drawers, sticky
  bars), and an orientation change by resizing the viewport. On desktop: skip.

A `read` scenario never submits a form that changes data. A `write` scenario changes only what its
own Steps change.

## What counts as a FAIL claim

A `bug` finding, and the pair's outcome `fail`, when either holds:

- a clause of the scenario's `Expected` is false after its `Steps`;
- an error state tied to your action: a 5xx response, an error page, or a console error raised by
  the action you just took.

Write the steps so that a fresh agent can follow them from the base URL, and the expected
behaviour as the scenario or the page promises it. A slow page, a visual nit or a guard block is
not a bug — put it in `notes`.

## What counts as a new path

A `path` finding: a user path you reached that no scenario in your prompt covers and that a user
would follow on purpose (a filter, a second way to the same goal, a step the scenario skips). Give
its title, the steps, what you observed at its end, and its effect (`read` or `write`). It becomes a
scenario candidate for a human — it is never written to the catalog.

## Time box

About 15 tool calls per pair. When it runs out, report what you have; leave the rest unexplored.
