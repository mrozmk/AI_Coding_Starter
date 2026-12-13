# Bakery pre-orders — Backlog (Epics + Tasks)
**Date:** 2026-01-07 · **Detail:** full · **Source PRD:** `docs/PRD.md` · **Scope rev:** v1.0 · **Architecture:** `docs/architecture.md` · **Jira namespace:** bakery-pre-orders · **Sizes:** M=4 · H=8 · XH=16 points (currency, not hours)
**Last check:** —

## Epic map
| Epic | Title | Outcome | Key assumption | Pts | Depends on | Jira |
|------|-------|---------|----------------|-----|------------|------|
| E0 | Foundation | one deployable every later Task lands in | one shop | 8 | — | — |
| E1 | Pre-orders | customers pre-order and staff prepare | one shop | 44 | E0 | — |

## Task table
| ID | Epic | Task | Type | Size | Pts | Depends on | Relates | Chain | Scope | Node | Traces | Status | Jira | Ref |
|----|------|------|------|------|-----|------------|---------|-------|-------|------|--------|--------|------|-----|
| E0-1 | E0 | Project scaffold | tech | H | 8 | — | — | — | CORE | platform-core | AD-1 | TODO | — | — |
| E1-1 | E1 | Build a pre-order | story | H | 8 | E0-1 | — | — | CORE | shop-web | R-1, R-5, FL-1.A1 | TODO | — | — |
| E1-2 | E1 | Pick a pickup day | story | M | 4 | E1-1 | — | — | MUST | orders-api | R-2, FL-1.A2 | TODO | — | — |
| E1-3 | E1 | Pay for a pre-order | story | M | 4 | E1-1 | — | — | MUST | payments-adapter | R-3, FL-1.A3 | TODO | — | — |
| E1-4 | E1 | Confirm a paid order | story | M | 4 | E1-3 | — | — | MUST | orders-api | R-4, FL-1.A4 | TODO | — | — |
| E1-5 | E1 | See the day's orders | story | M | 4 | E1-4 | — | — | MUST | order-store | R-6, FL-2.A1 | TODO | — | — |
| E1-6 | E1 | Mark an order ready | story | M | 4 | E1-5 | — | — | MUST | order-store | R-7, FL-2.A2 | TODO | — | — |
| E1-7 | E1 | Prices with VAT | story | M | 4 | E1-1 | E1-3 | — | MUST | shop-web | R-8 | TODO | — | — |
| E1-8 | E1 | Durable paid orders | tech | M | 4 | E1-4 | — | — | MUST | order-store | NFR-1, AD-2 | TODO | — | — |
| E1-9 | E1 | Card data stays with the provider | tech | M | 4 | E1-3 | — | — | MUST | payments-adapter | NFR-2, AD-3 | TODO | — | — |
| E1-10 | E1 | Fast order list | tech | M | 4 | E1-5 | — | — | MUST | order-store | NFR-3, AD-1 | TODO | — | — |

## Story map
<!-- storymap:begin -->
### FL-1 — Pre-order for pickup (critical)

| Scope | FL-1.A1 Choose items | FL-1.A2 Pick a pickup day | FL-1.A3 Pay | FL-1.A4 Receive confirmation |
|-------|---|---|---|---|
| CORE | E1-1 | — | — | — |
| MUST | — | E1-2 | E1-3 | E1-4 |

### FL-2 — Prepare orders

| Scope | FL-2.A1 See the day's orders | FL-2.A2 Mark an order ready |
|-------|---|---|
| CORE | — | — |
| MUST | E1-5 | E1-6 |
<!-- storymap:end -->

## Outside the dev backlog
| ID | Owner | Item | Needed by | Starts after | Traces | Notes |
|----|-------|------|-----------|--------------|--------|-------|

## External blockers
none

## Open questions
none

## Consciously out of scope
- non-goal (PRD §4: Delivery to the door)
- non-goal (PRD §4: Loyalty points)
