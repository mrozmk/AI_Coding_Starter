# Corner shop — Backlog (Epics + Tasks)
**Date:** 2026-02-04 · **Sizes:** M=4 · H=8 · XH=16 points (currency, not hours)
**Source PRD:** `docs/PRD.md`
**Scope rev:** v1.0
**Detail:** full

## Epic map
| Epic | Title | Outcome | Key assumption | Pts | Depends on | Jira |
|------|-------|---------|----------------|-----|------------|------|
| E0 | Foundation | one deployable that keeps paid orders | one shop | 8 | — | — |
| E1 | Shop | shoppers buy online and get a receipt | one basket per shopper | 16 | E0 | — |

## Task table
| ID | Epic | Task | Type | Size | Pts | Depends on | Scope | Node | Traces | Status | Jira | Ref |
|----|------|------|------|------|-----|------------|-------|------|--------|--------|------|-----|
| E0-1 | E0 | Set up the deployable | tech | M | 4 | — | CORE | — | AD-1 | TODO | — | — |
| E0-2 | E0 | Durable paid orders | tech | M | 4 | E0-1 | MUST | — | NFR-1 | TODO | — | — |
| E1-1 | E1 | Add to basket | story | M | 4 | E0-1 | CORE | — | R-1, FL-1.A1 | TODO | — | — |
| E1-2 | E1 | Pay for the basket | story | M | 4 | E1-1 | MUST | — | R-2, R-3, FL-1.A2 | TODO | — | — |
| E1-3 | E1 | Confirm the order | story | M | 4 | E1-2 | MUST | — | R-5, FL-1.A3 | TODO | — | — |
| E1-4 | E1 | Email the receipt | story | M | 4 | E1-3 | MUST | — | R-4, BR-3, FL-2.A1 | TODO | — | — |

## Outside the dev backlog
| ID | Owner | Item | Needed by | Starts after | Traces | Notes |
|----|-------|------|-----------|--------------|--------|-------|

## Consciously out of scope
- non-goal (PRD §4: Gift cards)
- non-goal (PRD §4: Wish lists shared with friends)

## Story map
<!-- storymap:begin -->
### FL-1 — Buy (critical)

| Scope | FL-1.A1 Add to basket | FL-1.A2 Pay | FL-1.A3 Confirm order |
|-------|---|---|---|
| CORE | E1-1 | — | — |
| MUST | — | E1-2 | E1-3 |

### FL-2 — Receipt

| Scope | FL-2.A1 Email receipt |
|-------|---|
| CORE | — |
| MUST | E1-4 |
<!-- storymap:end -->
