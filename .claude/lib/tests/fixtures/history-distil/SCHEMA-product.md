# Wiki Schema — Fixture billing

## Purpose
Domain knowledge the billing assistant answers customers from.

## Who maintains this wiki
Claude Code — on developer request via /wiki-ingest

## Who reads this wiki
Billing bot at runtime, via context injection

## Directory structure
.agents/wiki/
  SCHEMA.md       — this file
  index.md        — catalog of all pages (update after every ingest)
  log.md          — append-only operation log (append after every operation)
  concepts/       — synthesized domain knowledge, strategies, cross-references
  meta/           — system/project-level knowledge (events, integrations, quirks)
