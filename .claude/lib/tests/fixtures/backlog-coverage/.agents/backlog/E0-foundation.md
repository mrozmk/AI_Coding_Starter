# E0 — Foundation

## E0-1 — Set up the deployable
> Size M (4) · Scope CORE · Depends on — · Traces AD-1
**Summary:** The shop ships as one deployable application.
**Goal:** every later Task has one place to land.
**In scope:** the application skeleton and its deploy.
**Out of scope:** a second service.
### Acceptance criteria
- **E0-1.AC1** — Given a fresh checkout, when the deploy runs, then one application answers on its health route.

## E0-2 — Durable paid orders
> Size M (4) · Scope MUST · Depends on E0-1 · Traces NFR-1
**Summary:** A paid order survives a restart.
**Goal:** no paid order is lost.
**In scope:** the order store and its restore drill.
**Out of scope:** cross-region copies.
### Acceptance criteria
- **E0-2.AC1** — Given a paid order, when the application restarts, then the order is still listed.
