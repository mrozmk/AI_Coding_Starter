# E3 — Billing

## E3-1 — Invoice an order
> Size H (8) · Scope MUST · Depends on E0-1 · Traces —
**Summary:** A confirmed order gets an invoice; billing has no route of its own.
**Touches:** none
**Goal:** every order is invoiced.
**In scope:** the invoice record.
**Out of scope:** sending the invoice.
### Acceptance criteria
- **E3-1.AC1** — Given a confirmed order, when billing runs, then an invoice exists.
