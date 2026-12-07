# E1 — Pre-orders

## E1-1 — Build a pre-order
> Size H (8) · Scope CORE · Depends on — · Traces R-1, R-5, FL-1.A1
**Summary:** A customer puts items into a pre-order that survives leaving the page.
**Goal:** customers can collect what they want for a pickup day.
**In scope:** adding items and keeping an open pre-order across visits.
**Out of scope:** saved favourites.
### Acceptance criteria
- **E1-1.AC1** — Given a customer on the shop page, when they add a loaf, then the loaf shows in their pre-order.

## E1-2 — Pick a pickup day
> Size M (4) · Scope MUST · Depends on E1-1 · Traces R-2, FL-1.A2
**Summary:** A customer picks a pickup day whose cut-off has not passed.
**Goal:** no order is taken for a day the bakery can no longer prepare.
**In scope:** the day picker and the cut-off rule.
**Out of scope:** pickup time slots.
### Acceptance criteria
- **E1-2.AC1** — Given it is 18:01 on Monday, when the customer opens the day picker, then Tuesday is not offered.

## E1-3 — Pay for a pre-order
> Size M (4) · Scope MUST · Depends on E1-1 · Traces R-3, FL-1.A3
**Summary:** A customer pays through the card provider's hosted checkout.
**Goal:** a pre-order is paid before the bakery prepares it.
**In scope:** the hand-off to the provider and the payment reference.
**Out of scope:** other payment methods.
### Acceptance criteria
- **E1-3.AC1** — Given a pre-order with items, when the customer pays, then the provider's checkout takes the payment.

## E1-4 — Confirm a paid order
> Size M (4) · Scope MUST · Depends on E1-3 · Traces R-4, FL-1.A4
**Summary:** A successful payment shows and sends an order confirmation.
**Goal:** the customer knows the order stands.
**In scope:** the confirmation page and message.
**Out of scope:** reminders before pickup.
### Acceptance criteria
- **E1-4.AC1** — Given a payment that succeeded, when the provider returns, then a confirmation shows and is sent.

## E1-5 — See the day's orders
> Size M (4) · Scope MUST · Depends on E1-4 · Traces R-6, FL-2.A1
**Summary:** Staff see every paid order for the day.
**Goal:** staff know what to prepare at opening time.
**In scope:** the staff-only order list.
**Out of scope:** printing.
### Acceptance criteria
- **E1-5.AC1** — Given three paid orders for today, when staff open the day's orders, then all three are listed.

## E1-6 — Mark an order ready
> Size M (4) · Scope COULD · Depends on E1-5 · Traces R-7, FL-2.A2
**Summary:** Staff mark an order ready.
**Goal:** staff see which orders are left to prepare.
**In scope:** the ready mark on the order list.
**Out of scope:** notifying the customer.
### Acceptance criteria
- **E1-6.AC1** — Given an order on the day's list, when staff mark it ready, then it shows as ready.

## E1-7 — Prices with VAT
> Size M (4) · Scope MUST · Depends on E1-1 · Traces R-8
**Summary:** Every price is shown with VAT included.
**Goal:** prices meet the VAT display rule.
**In scope:** every price on every page.
**Out of scope:** invoices.
### Acceptance criteria
- **E1-7.AC1** — Given any item, when its price is shown, then the price includes VAT.

## E1-8 — Durable paid orders
> Size M (4) · Scope MUST · Depends on E1-4 · Traces NFR-1, AD-2
**Summary:** Paid orders live in a managed database with point-in-time recovery.
**Goal:** no paid order is ever lost.
**In scope:** the database setup and a restore drill.
**Out of scope:** multi-region replication.
### Acceptance criteria
- **E1-8.AC1** — Given a restore drill, when the database is restored to five minutes ago, then every paid order up to that point is present.

## E1-9 — Card data stays with the provider
> Size M (4) · Scope MUST · Depends on E1-3 · Traces NFR-2, AD-3
**Summary:** The product stores only the provider's payment reference.
**Goal:** no card number is stored by the product.
**In scope:** the payment data model and a data-store review.
**Out of scope:** provider certification.
### Acceptance criteria
- **E1-9.AC1** — Given a completed payment, when the data stores are reviewed, then no card number is found.

## E1-10 — Fast order list
> Size M (4) · Scope COULD · Depends on E1-5 · Traces NFR-3, AD-1
**Summary:** The day's order list loads quickly.
**Goal:** staff are not kept waiting at opening time.
**In scope:** a load test of the order list.
**Out of scope:** caching layers.
### Acceptance criteria
- **E1-10.AC1** — Given 500 orders for a day, when staff open the list, then it loads within 1 s at p95.
