# Reading list — Backlog (Epics + Tasks)
**Date:** 2026-01-10 · **Sizes:** M=4 · H=8 · XH=16 points (currency, not hours)
**Scope rev:** v1.1
**Detail:** full

## Epic map
| Epic | Title | Outcome | Key assumption | Pts | Depends on | Jira |
|------|-------|---------|----------------|-----|------------|------|
| E1 | Reading list | readers keep their list of books | one list per reader | 16 | — | — |

## Task table
| ID | Epic | Task | Type | Size | Pts | Depends on | Scope | Node | Traces | Status | Jira | Ref |
|----|------|------|------|------|-----|------------|-------|------|--------|--------|------|-----|
| E1-1 | E1 | Add a book | story | M | 4 | — | CORE | — | R-1, FL-1.A1 | DONE | — | — |
| E1-2 | E1 | Mark a book as read | story | M | 4 | E1-1 | MUST | — | R-2, R-5, FL-1.A2, FL-1.A3 | WIP | — | — |
| E1-3 | E1 | Private lists | story | M | 4 | E1-1 | MUST | — | R-3 | DONE | — | — |
| E1-4 | E1 | Export the list | story | M | 4 | E1-1 | COULD | — | R-4, FL-2.A1 | TODO | — | — |

## Story map
<!-- storymap:begin -->
### FL-1 — Keep a reading list (critical)

| Scope | FL-1.A1 Add a book | FL-1.A2 Mark as read | FL-1.A3 Rate a book |
|-------|---|---|---|
| CORE | E1-1 | — | — |
| MUST | — | E1-2 | E1-2 |
| COULD | — | — | — |

### FL-2 — Export

| Scope | FL-2.A1 Export the list |
|-------|---|
| CORE | — |
| MUST | — |
| COULD | E1-4 |
<!-- storymap:end -->
