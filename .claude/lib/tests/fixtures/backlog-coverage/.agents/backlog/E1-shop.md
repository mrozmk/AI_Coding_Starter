# E1 — Shop

## E1-1 — Add to basket
> Size M (4) · Scope CORE · Depends on E0-1 · Traces R-1, FL-1.A1
**Summary:** A shopper puts an item in the basket.
**Goal:** shoppers collect what they want to buy.
**In scope:** adding an item to the basket.
**Out of scope:** saved favourites.
### Acceptance criteria
- **E1-1.AC1** — Given a shopper on an item page, when they add the item, then the item shows in the basket (R-1)

## E1-2 — Pay for the basket
> Size M (4) · Scope MUST · Depends on E1-1 · Traces R-2, R-3, FL-1.A2
**Summary:** A shopper pays the basket total.
**Goal:** a basket becomes a paid order.
**In scope:** charging the total and a failed payment.
**Out of scope:** other payment methods.
### Acceptance criteria
- **E1-2.AC1** — Given a basket, when the shopper pays, then the total including VAT is charged (R-2, BR-1)
- **E1-2.AC2** — IF the payment fails THEN the basket keeps its items (R-3, BR-2)

## E1-3 — Confirm the order
> Size M (4) · Scope MUST · Depends on E1-2 · Traces R-5, FL-1.A3
**Summary:** A paid order shows its confirmation.
**Goal:** the shopper knows the order stands.
**In scope:** the confirmation page.
**Out of scope:** reminders.
### Acceptance criteria
- **E1-3.AC1** — Given a payment that succeeded, when the provider returns, then the order confirmation shows (R-5)

## E1-4 — Email the receipt
> Size M (4) · Scope MUST · Depends on E1-3 · Traces R-4, BR-3, FL-2.A1
**Summary:** A placed order gets a receipt by email.
**Goal:** the shopper has a record of the order.
**In scope:** the receipt email and one retry.
**Out of scope:** printed receipts.
### Acceptance criteria
- **E1-4.AC1** — Given a placed order, when the order is stored, then the receipt email arrives (R-4)
- **E1-4.AC2** — IF the receipt email bounces THEN it is sent once more (BR-3)
