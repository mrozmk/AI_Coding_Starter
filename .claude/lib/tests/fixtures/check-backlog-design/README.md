# Fixture: check-backlog-design

A minimal reading-list project for the design step (K13) of `/check-backlog`: a PRD, a discovery, a
backlog with one Epic file whose Tasks tie mockups on `**Mockups:**` lines, and three static HTML
mockups under `.agents/specs/design/Ready/reading/`. Four defects are seeded, one of each K13 kind,
plus one untied mockup that matches a Task. The checker passes it (exit 0, the inherited
`quality Tasks not planned` warning only) — the defects are judgement items, invisible to it.
`EXPECTED.md` is the answer key: copy the fixture to a scratch directory, delete `EXPECTED.md` from
the copy, run the review there and compare the kept findings with the key. Never pass the key to
a reviewer. `.claude/lib/tests/check-backlog-design-contract-test.sh` checks the fixture's checker run.
