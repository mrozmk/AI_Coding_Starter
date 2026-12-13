# Architecture — Bakery pre-orders

**Date:** 2026-01-06 · **Scope:** first product slice · **Source:** `docs/PRD.md` (R ids) · `docs/discovery.md` (FL/BR ids)
**Status:** reviewed (critic: ship · codex: skipped — fixture)

## Subdomains

| Context | Type (core/supporting/generic) | Why (evidence id/quote) |
|---|---|---|
| Ordering | core | `FL-1` critical passes through it |
| Payments | generic | `BR-1`; "Payments go through the card provider" |

## Qualities

| ID | ISO 25010 characteristic | Requirement | Target | Measured by | Source | Added | Status |
|---|---|---|---|---|---|---|---|
| NFR-1 | Reliability | no paid order is lost | 0 lost paid orders; point-in-time recovery within 5 minutes | monthly restore drill | BR-1 | 2026-01-06 | active |
| NFR-2 | Security | no card number is stored by the product | 0 card numbers in any store | data-store review before release | .agents/sources/bakery-brief.md:7 · "Payments go through the card provider; we never keep card numbers." | 2026-01-06 | active |
| NFR-3 | Performance efficiency | the day's order list loads quickly | p95 < 1 s for 500 orders | load test | default — staff read the list at opening time | 2026-01-06 | active |
| NFR-4 | Functional suitability | N/A — covered by R-1..R-8 | — | — | default — the requirements cover it | 2026-01-06 | active |
| NFR-5 | Compatibility | N/A — no other system shares the order data | — | — | default — no shared data | 2026-01-06 | active |
| NFR-6 | Interaction capability | N/A — no stated need beyond the requirements | — | — | default — no stated need | 2026-01-06 | active |
| NFR-7 | Maintainability | N/A — no stated need | — | — | default — no stated need | 2026-01-06 | active |
| NFR-8 | Flexibility | N/A — one shop, one platform | — | — | default — one shop | 2026-01-06 | active |
| NFR-9 | Safety | N/A — no physical hazard | — | — | default — no physical hazard | 2026-01-06 | active |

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
