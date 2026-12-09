# Shop — Backlog (Epics + Tasks)
**Date:** 2026-12-09 · **Sizes:** M=4 · H=8 · XH=16 points · **Detail:** full

## Epic map
| Epic | Title | Outcome | Key assumption | Pts | Depends on | Jira |
|------|-------|---------|----------------|-----|------------|------|
| E0 | Foundation | the skeleton every module stands on | one router file is enough for now | 8 | — | — |
| E1 | Orders | customers place orders | orders need no catalog search | 8 | E0 | — |
| E2 | Catalog | customers browse products | a flat list is enough | 8 | E0 | — |
| E3 | Billing | orders are invoiced | invoices need no route of their own | 8 | E0 | — |

## Task table
| ID | Epic | Task | Type | Size | Pts | Depends on | Relates | Chain | Scope | Node | Traces | Status | Jira | Ref |
|----|------|------|------|------|-----|------------|---------|-------|-------|------|--------|--------|------|-----|
| E0-1 | E0 | Project scaffold | tech | H | 8 | — | — | — | CORE | core | — | TODO | — | — |
| E1-1 | E1 | Place an order | story | H | 8 | E0-1 | — | — | MUST | orders | — | TODO | — | — |
| E2-1 | E2 | Browse the catalog | story | H | 8 | E0-1 | — | — | MUST | catalog | — | TODO | — | — |
| E3-1 | E3 | Invoice an order | story | H | 8 | E0-1 | — | — | MUST | billing | — | TODO | — | — |

## Story map
<!-- storymap:begin -->
_No flows in docs/discovery.md — no story map._
<!-- storymap:end -->

## Outside the dev backlog
| ID | Owner | Item | Needed by | Starts after | Traces | Notes |
|----|-------|------|-----------|--------------|--------|-------|

## External blockers
- none
