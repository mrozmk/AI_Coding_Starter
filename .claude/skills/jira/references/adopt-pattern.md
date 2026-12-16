# Adopt pattern — one named Jira Epic and its children → a staging file (`/jira adopt`)

A client's Jira project already holds the work; the local backlog adopts one named slice of it — one
Epic and its children — so the order author can place, size and order that work locally while the
client keeps its tickets. This flow is **read-only toward Jira**: it reads the slice, writes one
staging file `.agents/backlog/adoption/<EPIC-KEY>.md`, and stops. Publishing is
`/update-backlog <that file>`; the contract is
[jira-adoption.md → Adopting a named slice](../../../../.agents/reference/jira-adoption.md#adopting-a-named-slice).

Invocation: `/jira adopt <EPIC-KEY> [--epic-field parent|epic-link]`.

**No mutating `mcp__atlassian__*` call anywhere in this flow.** Jira links, rank and estimates are
evidence for the order author, never copied (SKILL.md → Delivery order). Team runs never run this
flow — the order author is a person.

---

## Preconditions

1. `bash .claude/lib/backlog-source.sh owner` — `tracker`, `none` or `invalid` → stop (plan owner R2:
   adoption writes the local plan; `invalid` prints its `repair=` line). `local` and `legacy` go on.
2. The rest is `stage`'s own preflight, which refuses with one line each: a backlog that is not the
   new format (`/setup:create-backlog`, or `node .claude/lib/backlog-migrate.mjs --write`); no
   `.agents/backlog/adoption.md` (the agreement is a person's, written by hand from
   [jira-adoption.md → The format](../../../../.agents/reference/jira-adoption.md), with an empty
   `## Adopted rows` table when nothing is adopted yet); an invalid one; a full-detail backlog with
   local criteria; an `.agents/.pending-update/` of another run.
3. **A restage of a slice with published bindings** (its receipt exists and `## Published` holds
   rows): `node .claude/lib/jira-triage.mjs seeded --slice <EPIC-KEY>` must exit 0 — the triage
   baseline holds every binding of the slice and its dependencies, because a restage rewrites
   `## Edges` from live links. Exit 1 → stop, quoting it (`run /jira triage <EPIC-KEY> first: a
   restage rewrites ## Edges`). A first stage of a new slice is unaffected.

## Reads

Each MCP result is **Written to the scratchpad** as a file, never printed (summaries are the client's
text). `<P>` is the key's project; `<fields>` =
`summary,issuetype,status,project,parent,issuelinks,resolution,updated` on every issue read — the
connector's default omits `parent`, `issuelinks` and `resolution`.

1. **Issue types** — `jira_get_project_issue_types(project_key=<P>)` → `types.json`. The only source
   of a type's subtask flag (the simplified issue carries the type name only).
2. **The slice root** — `jira_get_issue(issue_key=<EPIC-KEY>, fields=<fields>)` → `slice.json`. It
   must be an Epic of `<P>`; a Done Epic is fine.
3. **Its children** — `node .claude/lib/jira-search-read.mjs jql --project <P> --epic <EPIC-KEY>
   [--epic-field epic-link]` prints the JQL (all statuses); then
   `jira_search(jql=…, fields=<fields>, limit=50)` → `children-<n>.json`, each page fed to
   `node .claude/lib/jira-search-read.mjs page --state <scratch>/children-state.json --page <file>`,
   paged until it prints `done`. `incomplete` or `capped` → stop: nothing is staged from a partial
   read.
4. **Link targets without an embedded status** — `jira_get_issue(issue_key=<target>,
   fields="summary,issuetype,status")` → `link-<KEY>.json`, passed as `--link`. A target nobody can
   read is staged `unreadable`, never as absent.

## Stage

```bash
node .claude/lib/jira-adopt.mjs stage --slice <scratch>/slice.json --types <scratch>/types.json \
  --state <scratch>/children-state.json --page <scratch>/children-1.json [--page …] [--link …] \
  [--epic-field epic-link] --on <today> --out .agents/backlog/adoption/<EPIC-KEY>.md
```

The script writes every child once — its immutable id, type, status, `updated` — and pre-fills the
rows a rule keeps outside (`done`, `defect`, `support`, `subtask`, `duplicate of <KEY>`), plus every
link of an adoptable child as one directed edge (a Done target `resolved — Done`). A rerun keeps the
author's cells by id, follows a moved key (`**Moved since last stage:**`), marks a vanished id
`left the slice`, and copies `## Published` byte for byte. Same reads → the same bytes. A published
`adopt` row stays `adopt` when its issue later closes or leaves the slice: the fresh `Rule` cell records
it, and `check` does not refuse it.

On the first use in a project, confirm one `Blocks` link reads "is blocked by" on the dependent's
side in the staged edges before trusting the rest.

## Author

The order author fills, by hand, the author cells: `Disposition` (`adopt` · `outside` with a
`Reason` such as `unplanned` · `duplicate <KEY>`), and for each `adopt` row a local `Title`, `Epic`,
`Type`, `Size`, `Scope`, `Depends on` (Task ids or other `adopt` keys), `Node`, `Traces`; the header's
`**Local Epic:**` (an existing `E<n>`, or `new` with `**New Epic:** <title> · Outcome: … · Key
assumption: …`); and every edge's `resolution:` (`external — owner <who>`, `not a dependency —
<why>`, `adopt in a later slice`), unless the dependent's `Depends on` already names the other
`adopt` row. Then:

```bash
node .claude/lib/jira-adopt.mjs check --stage .agents/backlog/adoption/<EPIC-KEY>.md
```

lists every problem, one line each, until it prints `check: clean — …`. A slice that needs
requirement ids the PRD lacks → `/discover --import` first, then fill `Traces`; the publish
reconciles that pending decision in the same run.

## Hand-off

Publish with `/update-backlog .agents/backlog/adoption/<EPIC-KEY>.md` — it reads the identities
fresh, verifies, builds the candidate, shows the preview and installs on approval. Adopted rows are
bare keys: `/jira sync` creates no link on them, and `/jira send` writes no Epic scope onto an
adopted Epic.
