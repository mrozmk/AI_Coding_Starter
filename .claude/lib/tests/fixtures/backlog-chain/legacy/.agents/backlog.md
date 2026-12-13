# Bakery pre-orders — Backlog (Epics + Tasks)
**Date:** 2026-01-07 · **Source PRD:** `docs/PRD.md` · **Sizes:** M=4 · H=8 · XH=16 points (currency, not hours)
**Scope rev:** v1.0
**Jira namespace:** bakery-pre-orders
Wave 0 is the walking skeleton; Slice WS / R1 are the release slices.

## Epic map
| Epic | Title | Outcome | Key assumption | Pts | Depends on | Jira |
|------|-------|---------|----------------|-----|------------|------|
| E1 | Pre-orders | customers pre-order and staff prepare (G-1) | one shop | 44 | — | — |

## Task table
| ID | Epic | Task | Type | Size | Pts | Depends on | Wave | Slice | Node | Traces | Status | Jira | Ref |
|----|------|------|------|------|-----|------------|------|-------|------|--------|--------|------|-----|
| E1-1 | E1 | Build a pre-order | story | H | 8 | — | 0 | WS | — | R-1, R-5, FL-1.A1 | TODO | — | — |
| E1-2 | E1 | Pick a pickup day | story | M | 4 | E1-1 | 1 | WS | — | R-2, BR-2, FL-1.A2 | TODO | — | — |
| E1-3 | E1 | Pay for a pre-order | story | M | 4 | E1-1 | 1 | WS | — | R-3, FL-1.A3 | TODO | — | — |
| E1-4 | E1 | Confirm a paid order | story | M | 4 | E1-3 | 1 | WS | — | R-4, BR-1, FL-1.A4 | TODO | — | — |
| E1-5 | E1 | See the day's orders | story | M | 4 | E1-4 | 2 | R1 | — | R-6, BR-4, FL-2.A1 | TODO | — | — |
| E1-6 | E1 | Mark an order ready | story | M | 4 | E1-5 | 2 | R1 | — | R-7, FL-2.A2 | TODO | — | — |
| E1-7 | E1 | Prices with VAT | story | M | 4 | E1-1 | 1 | WS | — | R-8 | TODO | — | — |
| E1-8 | E1 | Durable paid orders | tech | M | 4 | E1-4 | 2 | R1 | — | NFR-1, AD-2 | TODO | — | — |
| E1-9 | E1 | Card data stays with the provider | tech | M | 4 | E1-3 | 2 | R1 | — | NFR-2, AD-3 | TODO | — | — |
| E1-10 | E1 | Fast order list | tech | M | 4 | E1-5 | 2 | R1 | — | NFR-3, AD-1 | TODO | — | — |

## Acceptance criteria

### E1-1 — Build a pre-order
**Summary:** A customer puts items into a pre-order that survives leaving the page.
**Goal:** customers can collect what they want for a pickup day.
**In scope:** adding items and keeping an open pre-order across visits.
**Out of scope:** saved favourites.
- **E1-1.AC1** — Given a customer on the shop page, when they add a loaf, then the loaf shows in their pre-order (R-1, FL-1.A1)
- **E1-1.AC2** — Given an open pre-order with a loaf, when the customer leaves and returns, then the loaf is still in the pre-order (R-5)

### E1-2 — Pick a pickup day
**Summary:** A customer picks a pickup day whose cut-off has not passed.
**Goal:** no order is taken for a day the bakery can no longer prepare.
**In scope:** the day picker and the cut-off rule.
**Out of scope:** pickup time slots.
- **E1-2.AC1** — Given it is 18:01 on Monday, when the customer opens the day picker, then Tuesday is not offered (R-2, BR-2, FL-1.A2)

### E1-3 — Pay for a pre-order
**Summary:** A customer pays through the card provider's hosted checkout.
**Goal:** a pre-order is paid before the bakery prepares it.
**In scope:** the hand-off to the provider and the payment reference.
**Out of scope:** other payment methods.
- **E1-3.AC1** — Given a pre-order with items, when the customer pays, then the provider's checkout takes the payment (R-3, FL-1.A3)

### E1-4 — Confirm a paid order
**Summary:** A successful payment shows and sends an order confirmation.
**Goal:** the customer knows the order stands.
**In scope:** the confirmation page and message.
**Out of scope:** reminders before pickup.
- **E1-4.AC1** — Given a payment that succeeded, when the provider returns, then a confirmation shows and is sent (R-4, BR-1, FL-1.A4)

### E1-5 — See the day's orders
**Summary:** Staff see every paid order for the day.
**Goal:** staff know what to prepare at opening time.
**In scope:** the staff-only order list.
**Out of scope:** printing.
- **E1-5.AC1** — Given three paid orders for today, when staff open the day's orders, then all three are listed (BR-4)

### E1-6 — Mark an order ready
**Summary:** Staff mark an order ready.
**Goal:** staff see which orders are left to prepare.
**In scope:** the ready mark on the order list.
**Out of scope:** notifying the customer.
- **E1-6.AC1** — Given an order on the day's list, when staff mark it ready, then it shows as ready.

### E1-7 — Prices with VAT
**Summary:** Every price is shown with VAT included.
**Goal:** prices meet the VAT display rule.
**In scope:** every price on every page.
**Out of scope:** invoices.
- **E1-7.AC1** — Given any item, when its price is shown, then the price includes VAT.

### E1-8 — Durable paid orders
**Summary:** Paid orders live in a managed database with point-in-time recovery.
**Goal:** no paid order is ever lost.
**In scope:** the database setup and a restore drill.
**Out of scope:** multi-region replication.
- **E1-8.AC1** — Given a restore drill, when the database is restored to five minutes ago, then every paid order up to that point is present.

### E1-9 — Card data stays with the provider
**Summary:** The product stores only the provider's payment reference.
**Goal:** no card number is stored by the product.
**In scope:** the payment data model and a data-store review.
**Out of scope:** provider certification.
- **E1-9.AC1** — Given a completed payment, when the data stores are reviewed, then no card number is found.

### E1-10 — Fast order list
**Summary:** The day's order list loads quickly.
**Goal:** staff are not kept waiting at opening time.
**In scope:** a load test of the order list.
**Out of scope:** caching layers.
- **E1-10.AC1** — Given 500 orders for a day, when staff open the list, then it loads within 1 s at p95.

## Story map
<!-- storymap:begin -->
(generated by backlog-check --write)
<!-- storymap:end -->

## Parallel plan
<!-- lanes:begin -->
| Lane | Tasks |
|------|-------|
| 1 | E1-1, E1-2, E1-5 |
| 2 | E1-3, E1-4 |
<!-- lanes:end -->

## External blockers
- none

## Open questions
- none

## Consciously out of scope
- non-goal (PRD §4: Delivery to the door)
- non-goal (PRD §4: Loyalty points)
