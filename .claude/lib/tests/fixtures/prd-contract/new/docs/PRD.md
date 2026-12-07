# PRD — Bakery pre-orders

**Date:** 2026-01-05 · **Mode:** interview · **Discovery:** `docs/discovery.md` ·
**Sources:** `.agents/sources/bakery-brief.md`
**Status:** reviewed (critic: ship · codex: skipped — fixture)
**Baseline:** v1.0 (2026-01-05) · **Approved by:** owner on 2026-01-05 · **Current:** v1.0 (2026-01-05)

> **Register rules** (the scope register lives inside this PRD — read before editing any id).
>
> | Field on an `R-n` line | Interview mode | Import mode |
> |---|---|---|
> | id + sentence | required | required |
> | `Traces: FL-n.Ak \| FL-n \| BR-n` | required | required |
> | `Added: vX.Y` | required | required |

## 1. Executive Summary

Customers of one bakery queue in the morning for bread that is often sold out. The product lets
them pre-order bread and pastries online and pick them up in the shop. Slice 1 must deliver a paid
pre-order for a pickup day and the staff's list of the day's orders.

## 2. Purpose

Regulars stop queueing for bread that may be gone: they order the evening before and collect a
prepared order; staff prepare exactly what was paid for.

## 3. Users & roles

**Personas:** the customer — a regular who orders on a phone the evening before; the staff member —
prepares the orders at opening time.

## 4. Scope

**In scope (slice 1)**

- Pre-ordering items for a pickup day and paying for them — serves FL-1
- The staff's daily order list — serves FL-2

**Out of scope (non-goals)**

- Delivery to the door — because the shop has no couriers
- Loyalty points — because the owner wants to see pre-order uptake first

## 5. Functional requirements

### Pre-orders

- **R-1** — WHEN a customer adds an item, the system shall put it in their pre-order. Traces: FL-1.A1 · Added: v1.0
- **R-2** — WHEN a customer picks a pickup day, the system shall offer only days whose order cut-off has not passed. Traces: FL-1.A2, BR-2 · Added: v1.0
- **R-3** — WHEN a customer pays, the system shall take the payment through the card provider. Traces: FL-1.A3 · Added: v1.0
- **R-4** — WHEN a payment succeeds, the system shall show and send an order confirmation. Traces: FL-1.A4, BR-1 · Added: v1.0
- **R-5** — WHILE a pre-order is open, the system shall keep its items when the customer leaves and returns. Traces: FL-1 · Added: v1.0

### Preparing orders

- **R-6** — WHEN staff open the day's orders, the system shall list every paid order for that day. Traces: FL-2.A1, BR-4 · Added: v1.0
- **R-7** — WHEN staff mark an order ready, the system shall show it as ready. Traces: FL-2.A2 · Added: v1.0

### Prices

- **R-8** — The system shall show every price with VAT included. Traces: BR-3 · Added: v1.0

## 6. Non-functional requirements

> Defined by `/architect` in `docs/architecture.md` → `## Qualities`.

## 7. Core Architecture & Patterns

Two contexts — Ordering (core) and Payments (generic) — in one modular monolith (`AD-1`); orders
in a managed database with point-in-time recovery (`AD-2`).

## 8. Technology Stack

A hosted card-provider checkout keeps card data out of the product (`AD-3`).

## 9. Security & Configuration

- Who may see or do what: `BR-4`.
- Payment data: `AD-3`.
- Compliance duty: `BR-3`.

## 10. API

No external API in slice 1; the card-provider exchange is `R-3`, its integration `AD-3`.

## 11. Success criteria

Slice 1 is done when `FL-1` works end to end and every in-scope capability is delivered.

## 12. Risks

Not part of discovery — scope uncertainties are `Q-n` (§13), assumed business behaviour `A-n` (§14), technical risks live in `docs/architecture.md`.

## 13. Open questions

_none_

## 14. Assumptions index

_none_

## Release intent

Slice 1 must deliver a paid pre-order for a pickup day to regular customers, through the critical
flow `FL-1`.

## Change log

_No decisions yet — baseline v1.0._

## 15. Appendix

`docs/discovery.md`, `docs/architecture.md`, `.agents/sources/bakery-brief.md`.
