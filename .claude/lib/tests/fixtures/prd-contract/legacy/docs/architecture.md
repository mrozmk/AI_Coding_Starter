# Architecture — Bakery pre-orders

**Date:** 2026-01-06 · **Scope:** first product slice · **Source:** `docs/PRD.md` (G/R/NFR ids) · `docs/discovery.md` (FL/BR ids)
**Status:** reviewed (critic: ship · codex: skipped — fixture)

## Subdomains

| Context | Type (core/supporting/generic) | Why (evidence id/quote) |
|---|---|---|
| Ordering | core | `FL-1` critical passes through it |
| Payments | generic | `BR-1`; "Payments go through the card provider" |

## Decisions

| AD | Context | Dimension | Decision | Binds | Prevents | Rule | Status | Evidence |
|---|---|---|---|---|---|---|---|---|
| AD-1 | all | deployment unit | modular monolith, one deployable | both contexts ship as modules of one application | per-service ops cost before the product has users | A context ships separately only with an `AD-n` naming its reason. | active | `NFR-3` |
| AD-2 | Ordering | data ownership | orders in a managed database with point-in-time recovery | every order write | a lost paid order | Orders are written to the managed database before the confirmation is shown. | active | `NFR-1`, `BR-1` |
| AD-3 | Payments | integration | hosted card-provider checkout; no card data in the product | the payment step | card numbers in any store | The product receives only the provider's payment reference. | active | `NFR-2` |

## Stack

| Layer | Choice | Confidence | Binds via |
|---|---|---|---|
| application | one web application | likely | `AD-1` |
| persistence | managed relational database with point-in-time recovery | verified | `AD-2` |

## NFR → decision map

| NFR | Decided by | Note |
|---|---|---|
| `NFR-1` | `AD-2` | |
| `NFR-2` | `AD-3` | |
| `NFR-3` | `AD-1` | |
| `NFR-4` | N/A — covered by R-1..R-8 | |
| `NFR-5` | N/A — no other system shares the order data | |
| `NFR-6` | N/A — no stated need beyond the requirements | |
| `NFR-7` | N/A — no stated need | |
| `NFR-8` | N/A — one shop, one platform | |
| `NFR-9` | N/A — no physical hazard | |
