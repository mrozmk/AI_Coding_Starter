# Requirements: three ready Tasks

**Date:** 2026-12-13
**Status:** Approved
**Kind:** requirements
**Lane:** new scope → Tasks

## Summary

The list gets a count, an export and a share.

## Tasks

### T1 — Add the count

- **State:** ready
- **Size:** M
- **Target:** jira Task · parent PROJ-100 · labels —
- **Body:**

<!-- body:T1 -->
## Objective
The list shows how many open items it holds.
## Acceptance Criteria
- The count shows the open items.
- The page size is 10
## Technical Notes
See https://example.com/home/x and https://example.org/_/home/x and src/home/x.ts.
<!-- /body:T1 -->

### T2 — Add the export

- **State:** ready
- **Size:** H
- **Target:** jira Task · parent PROJ-100 · labels —
- **Body:**

<!-- body:T2 -->
## Objective
The list can be exported as a file.
## Acceptance Criteria
- The export holds every item.
- The file name matches `a\.b` exactly
## Technical Notes
Config file: settings
<!-- /body:T2 -->

### T3 — Add the share

- **State:** ready
- **Size:** M
- **Target:** jira Task · parent PROJ-100 · labels —
- **Body:**

<!-- body:T3 -->
## Objective
The list can be shared with another reader.
## Acceptance Criteria
- A shared list opens read-only.
- The owner can stop sharing.
## Technical Notes
The share uses a link.
<!-- /body:T3 -->

## Open questions

none
