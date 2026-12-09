# Architecture — Shop

## Decisions

| AD | Context | Dimension | Decision | Binds | Prevents | Rule | Status | Evidence |
|---|---|---|---|---|---|---|---|---|
| AD-1 | all | deployment unit | modular monolith | every module | a service per module | one deployable | active | — |

## Shared places

| Place | Path | Rule | Decided by | Note |
|---|---|---|---|---|
| router | `src/routes.ts` | one file | — | every feature route registers here |
| deps | `package.json` | one file | — | every new dependency edits it |
