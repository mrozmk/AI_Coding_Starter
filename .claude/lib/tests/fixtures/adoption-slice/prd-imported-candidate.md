# PRD — Payments pilot

**Date:** 2026-12-01 · **Mode:** interview · **Discovery:** `docs/discovery.md` ·
**Sources:** conversation only
**Status:** reviewed (critic: ship · codex: skipped — fixture)
**Baseline:** v1.0 (2026-12-01) · **Approved by:** product owner on 2026-12-01 · **Current:** v1.3 (2026-12-15)

## 5. Functional requirements

### Payments

- **R-1** — WHEN a shopper pays by card, the system shall take the payment through the card provider. Added: v1.0
- **R-2** — WHEN a checkout fails, the system shall show how many retries are left. Added: v1.2

## Change log

### D-1 — 2026-12-05 — Card payments first
**Kind:** scope
**Sources:** BA direct decision
**Decision:** Card payments come before any other payment method.
**Approval:** approved by product owner on 2026-12-05
**Affects:** R-1 reworded
**Impact:** E1-1 unchanged
**Tasks:** —
**Jira refresh:** —

### D-2 — 2026-12-12 — Import the checkout export
**Kind:** scope
**Sources:** .agents/sources/checkout-export.md
**Decision:** The retry count joins the scope.
**Approval:** approved by product owner on 2026-12-12
**Affects:** R-2 added
**Impact:** E1-4 added (adopted PAY-10, reconciled with D-3)
**Tasks:** E1-4
**Jira refresh:** —

### D-3 — 2026-12-15 — Adopt the checkout slice PAY-7
**Kind:** scope
**Sources:** .agents/backlog/adoption/PAY-7.md (sha256 recorded at publish)
**Decision:** Adopt PAY-8 and PAY-10 into E1; the other children of PAY-7 stay outside with their reasons.
**Approval:** approved by Dev Lead on 2026-12-15
**Affects:** —
**Impact:** E1-3, E1-4 added
**Tasks:** E1-3, E1-4
**Jira refresh:** —
