<!-- The layout of an explore run's report.md (regression.md §18). explore.mjs report fills every
{{placeholder}} and drops this comment; the command relays the report in the project's language. -->
# Explore report — {{run_id}}

- Environment: {{env}} ({{kind}}) — {{base_url}}
- Plan digest: {{plan_digest}}
- Started: {{started_at}} · ended: {{ended_at}} · interrupted: {{interrupted}}

**Outcome: {{outcome}}**

Explore is optional and never a gate — no result here changes a release decision.

## Pairs

| Scenario | Device | Project | Spawn | Outcome |
|---|---|---|---|---|
{{pairs}}

Not run before the waves (filters): {{not_run}}

## Bug candidates (reproduced)

{{bug_candidates}}

## Unconfirmed claims

{{unconfirmed}}

## Scenario candidates

Drafts for a human to take into the catalog (`/brainstorm` or a manual edit) — never written by this run.

{{scenario_candidates}}

## Guard

{{guard}}

## Cost

{{cost}}
