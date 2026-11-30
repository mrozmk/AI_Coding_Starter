# PRD — Reading list

**Date:** 2026-01-05 · **Mode:** interview · **Discovery:** `docs/discovery.md` ·
**Sources:** conversation only
**Status:** reviewed (critic: ship · codex: skipped — fixture)
**Baseline:** v1.0 (2026-01-05) · **Approved by:** product owner on 2026-01-05 · **Current:** v1.1 (2026-01-10)

## 3. Goals

- **G-1** — Readers keep track of the books they want to read and have read. Added: v1.0

## 5. Functional requirements

### Reading list

- **R-1** — WHEN a reader adds a book, the system shall put it on that reader's list. Traces: G-1 · Added: v1.0
- **R-2** — WHEN a reader marks a book as read, the system shall show it as read. Traces: G-1 · Added: v1.0
- **R-3** — The system shall show a reading list only to its owner. Traces: G-1 · Added: v1.1
- **R-4** — WHEN a reader asks for it, the system shall export their list as a CSV file. Traces: G-1 · Added: v1.0
- **R-5** — WHEN a reader rates a finished book, the system shall record a rating from 1 to 5 stars. Traces: G-1 · Added: v1.0

## Change log

### D-1 — 2026-01-10 — Lists stay private
**Kind:** scope
**Sources:** BA direct decision
**Decision:** Reading lists are private to their owner; no sharing of any kind in this product.
**Approval:** approved by product owner on 2026-01-10
**Affects:** R-3 added
**Impact:** E1-3 added
**Tasks:** E1-3
**Jira refresh:** —
