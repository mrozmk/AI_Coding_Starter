# PRD — Bakery pre-orders

**Date:** 2026-01-05 · **Mode:** interview · **Discovery:** `docs/discovery.md` ·
**Sources:** `.agents/sources/bakery-brief.md`
**Status:** reviewed (critic: ship · codex: skipped — fixture)
**Baseline:** v1.0 (2026-01-05) · **Approved by:** owner on 2026-01-05 · **Current:** v1.0 (2026-01-05)

> **Register rules** (the scope register lives inside this PRD — read before editing any id).
>
> | Field on a `G-n` / `R-n` line (NFR: table cells) | Interview mode | Import mode |
> |---|---|---|
> | id + sentence | required | required |
> | `Traces: G-n` (`R-n` only) | required | required |
> | `Added: vX.Y` | required | required |

## 1. Executive Summary

Customers of one bakery queue in the morning for bread that is often sold out. The product lets
them pre-order bread and pastries online and pick them up in the shop. Slice 1 must prove that
customers pre-order instead of queueing.

## 2. Goals

- **G-1** — Customers pre-order instead of queueing: share of loaves sold by pre-order from 0 % to 30 % by 2026-06-30 (read by owner) · Added: v1.0

## 3. Users & stakeholders

**Personas:** the customer — a regular who orders on a phone the evening before; the staff member —
prepares the orders at opening time.

**Stakeholder map**

| Role | Uses | Pays | Approves | Operates | Name (if known) |
|---|---|---|---|---|---|
| customer | ✓ | ✓ | – | – | — |
| staff | ✓ | – | – | ✓ | — |
| owner | – | ✓ | ✓ | – | — |

**Decision owner:** owner — answers open questions within 2 days.

## 4. Scope

**In scope (slice 1)**

- Pre-ordering items for a pickup day and paying for them — traces `G-1`
- The staff's daily order list — traces `G-1`

**Out of scope (non-goals)**

- Delivery to the door — because the shop has no couriers
- Loyalty points — because the owner wants to see pre-order uptake first

**Appetite:** 6 weeks. **Cut first when over:** order-ready marking, then the fast order list.

## 5. Functional requirements

### Pre-orders

- **R-1** — WHEN a customer adds an item, the system shall put it in their pre-order. Traces: G-1 · Flow: FL-1 · Added: v1.0
- **R-2** — WHEN a customer picks a pickup day, the system shall offer only days whose order cut-off has not passed. Traces: G-1 · Flow: FL-1 · Added: v1.0
- **R-3** — WHEN a customer pays, the system shall take the payment through the card provider. Traces: G-1 · Flow: FL-1 · Added: v1.0
- **R-4** — WHEN a payment succeeds, the system shall show and send an order confirmation. Traces: G-1 · Flow: FL-1 · Added: v1.0
- **R-5** — WHILE a pre-order is open, the system shall keep its items when the customer leaves and returns. Traces: G-1 · Flow: FL-1 · Added: v1.0

### Preparing orders

- **R-6** — WHEN staff open the day's orders, the system shall list every paid order for that day. Traces: G-1 · Flow: FL-2 · Added: v1.0
- **R-7** — WHEN staff mark an order ready, the system shall show it as ready. Traces: G-1 · Flow: FL-2 · Added: v1.0

### Prices

- **R-8** — The system shall show every price with VAT included. Traces: G-1 · Rule: BR-3 · Added: v1.0

## 6. Non-functional requirements

| ID | ISO 25010 characteristic | Requirement | Target | Measured by | Source | Added | Status |
|---|---|---|---|---|---|---|---|
| NFR-1 | Reliability | no paid order is lost | 0 lost paid orders; point-in-time recovery within 5 minutes | monthly restore drill | .agents/sources/bakery-brief.md:5 · "A paid order must never be lost." | v1.0 | active |
| NFR-2 | Security | no card number is stored by the product | 0 card numbers in any store | data-store review before release | .agents/sources/bakery-brief.md:7 · "Payments go through the card provider; we never keep card numbers." | v1.0 | active |
| NFR-3 | Performance efficiency | the day's order list loads quickly | p95 < 1 s for 500 orders | load test | conversation | v1.0 | active |
| NFR-4 | Functional suitability | N/A — covered by R-1..R-8 | — | — | conversation | v1.0 | active |
| NFR-5 | Compatibility | N/A — no other system shares the order data | — | — | conversation | v1.0 | active |
| NFR-6 | Interaction capability | N/A — no stated need beyond the requirements | — | — | conversation | v1.0 | active |
| NFR-7 | Maintainability | N/A — no stated need | — | — | conversation | v1.0 | active |
| NFR-8 | Flexibility | N/A — one shop, one platform | — | — | conversation | v1.0 | active |
| NFR-9 | Safety | N/A — no physical hazard | — | — | conversation | v1.0 | active |

## 7. Core Architecture & Patterns

Two contexts — Ordering (core) and Payments (generic) — in one modular monolith (`AD-1`); orders
in a managed database with point-in-time recovery (`AD-2`).

## 8. Technology Stack

A hosted card-provider checkout keeps card data out of the product (`AD-3`).

## 9. Security & Configuration

Only staff see the order list (`BR-4`); card data never reaches the product (`NFR-2`).

## 10. API

No external API in slice 1; the card-provider checkout is a hosted page (`AD-3`).

## 11. Success criteria

- `G-1` — read monthly from order data

## 12. Risks

| Risk | Likelihood | Impact | Rests on | Mitigation | Owner |
|---|---|---|---|---|---|
| customers miss the cut-off | M | M | — | show the cut-off on every page | owner |

## 13. Open questions

_none_

## 14. Assumptions index

_none_

## Release intent

Slice 1 must prove that regulars pre-order through `FL-1` instead of queueing; `G-1` says it
worked.

## Change log

_No decisions yet — baseline v1.0._

## 15. Appendix

`docs/discovery.md`, `docs/architecture.md`, `.agents/sources/bakery-brief.md`.
