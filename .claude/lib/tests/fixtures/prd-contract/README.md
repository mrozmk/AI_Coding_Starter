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

## Cases added by #510

Cases 17–23 of `prd-contract-test.sh` run the checker and `prime-ba.mjs extract register` on
scratch copies under the test's temporary directory; the checked-in examples stay unchanged.

- **17** — `new/` with an `NFR-1` row added to PRD §6: the collision with `## Qualities` fails the
  checker and is a `problem:` line of the register.
- **18** — `legacy/` as is: its map cites the PRD §6 ids, no collision and no map error.
- **19** — `new/` with a map row citing `NFR-12` (defined nowhere): a map error; a Task tracing it
  then also gets `unknown trace NFR-12`.
- **20** — `legacy/` with a `## Qualities` section holding `NFR-10`, a map row and `E1-10` tracing
  it: the checker passes, the register lists it under its own heading, `next.NFR` is `NFR-11`.
- **21** — `new/` as is: the register lists the architecture qualities.
- **22** — `--impact` on both examples (`BR-2`, `R-2`, `BR-3`, `FL-1.A2`, `FL-1`), plus a `new/`
  copy whose PRD gains a fenced `R-30` example that defines nothing.
- **23** — `new/` without `.agents/backlog.md` and `.agents/backlog/` (`--next-ids` runs), and a
  copy without only the index (still refused).
