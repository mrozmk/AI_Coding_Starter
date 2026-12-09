# PRD — Corner shop

**Date:** 2026-02-02 · **Mode:** interview · **Discovery:** `docs/discovery.md` ·
**Sources:** conversation only
**Status:** reviewed (critic: ship · codex: skipped — fixture)
**Baseline:** v1.0 (2026-02-02) · **Approved by:** owner on 2026-02-02 · **Current:** v1.0 (2026-02-02)

## 1. Executive Summary

Customers of one corner shop buy online and get a receipt by email.

## 4. Scope

**In scope (slice 1)**

- Buying items online and paying for them — serves FL-1

**Out of scope (non-goals)**

- Gift cards — because the payment provider is not contracted
- Wish lists shared with friends — because lists stay private

## 5. Functional requirements

### Buying

- **R-1** — WHEN a shopper adds an item, the system shall put it in the basket. Traces: FL-1.A1
- **R-2** — WHEN a shopper pays, the system shall charge the basket total. Traces: FL-1.A2, BR-1 · Design: .agents/specs/design/Ready/shop/Pay.html#Pay
- **R-3** — IF the payment fails THEN the system shall keep the basket intact. Traces: FL-1.A2, BR-2
- **R-4** — WHEN an order is placed, the system shall email a receipt. Traces: FL-2.A1
- **R-5** — WHEN a payment succeeds, the system shall show the order confirmation. Traces: FL-1.A3

## 6. Non-functional requirements

> Defined by `/architect` in `docs/architecture.md` → `## Qualities`.

## Change log

_No decisions yet — baseline v1.0._
