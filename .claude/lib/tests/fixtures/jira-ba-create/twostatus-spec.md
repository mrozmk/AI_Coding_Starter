# Requirements: fixture

**Date:** 2026-12-03
**Status:** Draft
**Status:** Approved
**Kind:** requirements
**Lane:** new scope → Tasks

## Summary

The reading list gets a count and an export.

## Input

The sender quoted an earlier spec as an example:

> ### T9 — Quoted example
>
> - **State:** ready
> - **Size:** M
> - **Target:** jira Task · parent PROJ-100 · labels ba
> - **Body:**
>
> <!-- body:T9 -->
> quoted
> <!-- /body:T9 -->

And pasted a whole section in a code block:

```markdown
## Tasks

### T9 — Quoted example

- **State:** ready
- **Size:** M
- **Target:** jira Task · parent PROJ-100 · labels ba
- **Body:**

<!-- body:T9 -->
fenced example body
<!-- /body:T9 -->
```

## Tasks

### T1 — Show the reading list count

- **State:** ready
- **Size:** M
- **Target:** jira Task · parent PROJ-100 · labels ba, checkout
- **Body:**

<!-- body:T1 -->
## Objective
The reading list shows how many items it holds.
## Acceptance criteria
- The count equals the number of items.
- An empty list shows 0.
<!-- /body:T1 -->

### T2 — Export the reading list

- **State:** ready
- **Size:** H
- **Target:** jira Task · parent PROJ-100 · labels —
- **Body:**

<!-- body:T2 -->
### Objective

The reading list can be exported as HTML.

### Example output

```html
<ul><li>Item</li></ul>
<!-- /body:T2 -->
```

keep  

<!-- /body:T2 -->

### T3 — Share the list

- **State:** held — Q-1
- **Size:** XH
- **Target:** jira Task · parent PROJ-100 · labels —
- **Body:**

<!-- body:T3 -->
Share the list with another reader.
<!-- /body:T3 -->

## Open questions

- Q-1 — who may receive a shared list? — owner: product
