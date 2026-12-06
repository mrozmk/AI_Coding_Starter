---
status: populated
populated_by: /setup:map-codebase
---

## Source layout
```
src/
## not a heading
```

## Module roles
| src | the application |

## Topology
One deployable unit: the web app.
Postgres runs beside it.
````text
```
## inside a fence
````
Monolith (inferred).

## Service & Integration Map
```mermaid
flowchart LR
  app --> db
```

## Infrastructure
Existing infrastructure — every fact with its source and status: see [domain/infrastructure.md](domain/infrastructure.md).

## Naming rules
- kebab-case file names

## Data Model
Persistence schema: see [domain/data-model.md](domain/data-model.md).
