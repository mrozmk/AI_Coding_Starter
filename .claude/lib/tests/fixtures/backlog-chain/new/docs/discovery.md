# Discovery — Bakery pre-orders

**Date:** 2026-01-04 · **Mode:** interview · **Sources:** `.agents/sources/bakery-brief.md`

## Flows

### FL-1 — Pre-order for pickup

**Critical:** yes
**Actor:** customer · **Trigger:** the customer wants bread for a later day · **Outcome:** a paid pre-order for a pickup day

- **FL-1.A1** — Choose items
- **FL-1.A2** — Pick a pickup day
- **FL-1.A3** — Pay
- **FL-1.A4** — Receive confirmation

### FL-2 — Prepare orders

**Critical:** no
**Actor:** staff · **Trigger:** the shop opens · **Outcome:** every order of the day is ready for pickup

- **FL-2.A1** — See the day's orders
- **FL-2.A2** — Mark an order ready

## Business rules

- **BR-1** — A paid order is never lost · source: .agents/sources/bakery-brief.md:5 · example: a payment that succeeded always shows in the day's orders · exceptions: none
- **BR-2** — Orders close at 18:00 the day before pickup · source: .agents/sources/bakery-brief.md:4 · example: at 18:01 on Monday, Tuesday is no longer offered · exceptions: none
- **BR-3** — Every price is shown with VAT included · source: .agents/sources/bakery-brief.md:6 · example: a loaf shows 4.20 incl. VAT · exceptions: none
- **BR-4** — Only staff see the list of orders · source: .agents/sources/bakery-brief.md:9 · example: a customer sees only their own order · exceptions: none

## Handoff notes for /architect

- "Payments go through the card provider; we never keep card numbers." — .agents/sources/bakery-brief.md:7

## Designs

| Design | sha12 | Status | Screen | Serves | States seen |
|---|---|---|---|---|---|
| `.agents/specs/design/Ready/orders/PreOrder.html` | e2a169ff080d | target | PreOrder | FL-1.A1 | — |
| `.agents/specs/design/Ready/orders/PickupDay.html` | 71c5b08260f4 | target | PickupDay | FL-1.A2 | — |
| `.agents/specs/design/Ready/orders/Checkout.html` | 91f4d3e686fa | target | Checkout | FL-1.A3 | — |
| `.agents/specs/design/Ready/orders/Confirmation.html` | 27fe5921ee45 | target | Confirmation | FL-1.A4 | — |
| `.agents/specs/design/Ready/orders/DayOrders.html` | 71f96fa4fdc5 | target | DayOrders | FL-2.A1 | — |
