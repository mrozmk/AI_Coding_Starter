# E1 — Orders

## E1-1 — Place an order
> Size H (8) · Scope MUST · Depends on E0-1 · Traces —
**Summary:** A customer places an order; its route registers in the central router.
**Touches:** router
**Goal:** customers can order.
**In scope:** the order form and its route.
**Out of scope:** payment.
### Acceptance criteria
- **E1-1.AC1** — Given a cart, when the customer places the order, then it is confirmed.
