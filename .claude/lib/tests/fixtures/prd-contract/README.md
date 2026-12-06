# Fixture: prd-contract

Two example projects for the PRD shape and trace contract
(`.claude/skills/discover/prd-contract.md`): the same small product — a bakery's pickup
pre-orders — in both shapes, so a diff between them shows only the shape change. Both hold the
same client brief (`.agents/sources/bakery-brief.md`), a discovery, a PRD, a reviewed
architecture, a backlog and one Epic file.

**`legacy/`** — today's shape: `G-1` under `## 2. Goals`, the stakeholder map and decision owner,
§4 capabilities tracing `G-1` with an appetite, every `R-n` with `Traces: G-1` and a `Flow:` or
`Rule:` field, nine §6 `NFR-n` rows (three active, six `N/A`) and an architecture whose
`## NFR → decision map` maps the PRD's §6 ids.

**`new/`** — the new shape: no `G-n`, §3 Users & roles, §4 capabilities serving flows, `R-n`
tracing activities (`FL-1.A1`), a whole flow (`FL-1`) and rules (`BR-n`, `R-8` on `BR-3` with no
flow), §6 a pointer, the same nine `NFR-n` under `## Qualities` of the reviewed architecture with
the decision map citing them, and a `## Handoff notes for /architect` line in the discovery.

Both pass `node .claude/lib/backlog-check.mjs --root <example>` (exit 0, the inherited
`quality Tasks not planned` warning only). Copy one to a scratch directory before running
`/discover`, `/architect` or any writer on it; `.claude/lib/tests/prd-contract-test.sh` pins the
facts it asserts.
