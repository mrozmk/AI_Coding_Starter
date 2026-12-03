# Requirements: fixture

**Date:** 2026-12-03
**Status:** Approved
**Kind:** requirements
**Lane:** new scope → Tasks

## Summary

Every kind of malformed Task block, beside one valid block.

## Tasks

### T1 — No size

- **State:** ready
- **Target:** jira Task · parent PROJ-100 · labels —
- **Body:**

<!-- body:T1 -->
Body one.
<!-- /body:T1 -->

### T2 — No markers

- **State:** ready
- **Size:** M
- **Target:** jira Task · parent PROJ-100 · labels —
- **Body:**

### T3 — No parent

- **State:** ready
- **Size:** M
- **Target:** jira Task · labels ba
- **Body:**

<!-- body:T3 -->
Body three.
<!-- /body:T3 -->

### T4 — Bad size

- **State:** ready
- **Size:** L
- **Target:** jira Task · parent PROJ-100 · labels —
- **Body:**

<!-- body:T4 -->
Body four.
<!-- /body:T4 -->

### T5 — Two states

- **State:** held — Q-1
- **State:** ready
- **Size:** M
- **Target:** jira Task · parent PROJ-100 · labels —
- **Body:**

<!-- body:T5 -->
Body five.
<!-- /body:T5 -->

### T7 — No labels part

- **State:** ready
- **Size:** M
- **Target:** jira Task · parent PROJ-100
- **Body:**

<!-- body:T7 -->
Body seven.
<!-- /body:T7 -->

### T8 —  

- **State:** ready
- **Size:** M
- **Target:** jira Task · parent PROJ-100 · labels —
- **Body:**

<!-- body:T8 -->
Body eight.
<!-- /body:T8 -->

### T6 — Valid

- **State:** ready
- **Size:** M
- **Target:** jira Task · parent PROJ-100 · labels —
- **Body:**

<!-- body:T6 -->
Body six.
<!-- /body:T6 -->

## Open questions

- Q-1 — open — owner: product
