# Discovery — Corner shop

**Date:** 2026-02-01 · **Mode:** interview · **Project type:** greenfield product
**Sources:** conversation only

## Designs

| Design | sha12 | Status | Screen | Serves | States seen |
|---|---|---|---|---|---|
| `.agents/specs/design/Ready/shop/Basket.html` | 0a1b2c3d4e5f | target | Basket | FL-1.A1 | empty |
| `.agents/specs/design/Ready/shop/Pay.html` | 1a1b2c3d4e5f | target | Pay | — | error |
| `.agents/specs/design/Ready/shop/Receipt.html` | 2a1b2c3d4e5f | target | Receipt | — | — |
| `.agents/specs/design/Ready/shop/Old.html` | 3a1b2c3d4e5f | current | Legacy cart | — | — |

### Screen actions

| Screen | Element or action | Maps to |
|---|---|---|
| Receipt | "Resend" link | FL-2.A1 |

## Flows

### FL-1 — Buy

**Critical:** yes

- **FL-1.A1** — Add to basket
- **FL-1.A2** — Pay
- **FL-1.A3** — Confirm order

Exceptions: a failed payment leaves the basket intact (BR-2).

### FL-2 — Receipt

**Critical:** no

- **FL-2.A1** — Email receipt

Exceptions: a bounced receipt email is retried once (BR-3).

## Business rules

- **BR-1** — Prices include VAT · source: owner · example: a loaf shows 4.20 incl. VAT · exceptions: none
- **BR-2** — A failed payment leaves the basket intact · source: owner · example: a declined card keeps the basket · exceptions: none
- **BR-3** — A bounced receipt email is retried once · source: owner · example: a full mailbox gets a second try · exceptions: none
- **BR-4** — (withdrawn) Gift wrapping is free · source: owner · example: — · exceptions: none
