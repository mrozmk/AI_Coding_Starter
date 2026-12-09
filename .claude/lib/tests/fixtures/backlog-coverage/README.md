# Fixture: backlog-coverage

A green project for the discovery coverage gate (`.claude/lib/backlog-coverage.mjs`, #528): a corner
shop with a v2 PRD (no `G-n`, two non-goals, `R-1…R-5`, `R-2` carrying a `Design:` field), a
discovery (critical `FL-1` with `A1…A3` and an `Exceptions:` line naming `BR-2`, non-critical `FL-2`
naming `BR-3`, `BR-1…BR-3` active and `BR-4` withdrawn, four `## Designs` rows and one
`### Screen actions` row), a reviewed architecture (`NFR-1`, `AD-1`), a `**Detail:** full` backlog
and its two Epic files. The criteria cite their ids, e.g. `(R-2, BR-1)`.

`node .claude/lib/backlog-coverage.mjs --root <copy>` exits 0, and `node .claude/lib/backlog-check.mjs
--root <copy>` exits 0 (the `quality Tasks not planned` warning only). There is no `.agents/sources/`
directory. `.claude/lib/tests/backlog-coverage.test.mjs` copies the project to a temporary root per
case and varies one thing:

| Case | What it varies |
|---|---|
| green | nothing; checks the `cite` map (`E1-2` → `BR-1, BR-2, R-2, R-3`) |
| structure cut | `**Detail:** structure`, every criterion removed |
| rule / excluded rule | `BR-3` dropped from `E1-4`'s Traces; then `- BR-3 — <reason>` |
| exclusion | exclusion lines for an unknown, a withdrawn, an `R-n`, an activity and a reasonless id |
| non-goal | the Gift cards carrier line removed; a `Login (SSO)` non-goal with its carrier |
| screen | a `Wishlist` target row; a second `Basket` row; a Figma row tied by URL; a fenced table and a quoted `Design:`; an admitted and a rejected `**Mockups:**` tie; an extension project's `current` row |
| criterion | a cite stripped (full, structure, `--criteria`, `--cut`); an activity-only story; a whole-flow `R-6` over `FL-3.A1`/`A2`; one activity split over two Tasks; an obligation only an outside row carries |
| exception | a prose-only `Exceptions:` line; a withdrawn id on it; a non-critical exception id without a cite |
| unsupported | a story with no trace and a quality Task |
| read boundary | a `Ref`, a symlinked `Ref`, `--prd` and a symlinked discovery under `.agents/sources` |
| inputs | a legacy backlog; no `docs/discovery.md`; text output; usage errors |

`.agents/specs/design/Ready/shop/Basket.html` exists so the admitted-tie case has a real file.
