# Reference: tracker history — the count and the private index

How a brownfield project with Jira learns how much client history it holds, records whether the
history index is required, and builds that index from issue and page **metadata** — privately,
outside every checkout, and only after the client agreed. Two scripts carry it:

- `.claude/lib/tracker-history.mjs` — the threshold, the state function and the committed record
  `.agents/tracker-history.json` (`threshold`, `record`, `consent`, `show`).
- `.claude/lib/history-index.mjs` — the private index (`sync`, `status`).

`/setup:start` step 10 counts; a human records the agreement and runs the sync later. The knowledge
pass stays off the setup critical path.

## States and threshold

`THRESHOLD = 500` is defined once, in `tracker-history.mjs`, with no override; `threshold` prints
it, and every record carries the value it was evaluated with. `evaluate({count, bound})` is the one
state function:

| bound | count vs threshold | state |
|---|---|---|
| `none` (failed, not run) | — | `count unknown` |
| `exact` | `< T` | `optional` — unless the last definitive state was `required`: stays `required` + `review` |
| `exact` or `lower` | `≥ T` | `required` |
| `lower` | `< T` | `count unknown` |

Only an exact count may select the small route; a lower bound below the threshold is never
`optional`. Several projects: the count is the sum, `exact` only when every project is exact.

Exactness of a reader summary (`jira-search-read.mjs summary`): `complete` with token paging;
`complete` with offset paging that reached its first `total`; a single page whose raw size (keys
plus duplicates) is below the page size. Everything else — a full single page without a token,
`capped`, an offset read finished early by a `total: -1` page — is a lower bound; `incomplete` is a
failed project counted as a lower bound.

Failure codes (closed set, the only reason text that reaches the record): `scope-not-confirmed`,
`mcp-not-connected`, `node-missing`, `mcp-error`, `http-<3 digits>`, `unreadable-page`,
`repeated-token`, `repeated-page`, `empty-page-with-token`, `offset-mismatch`, `total-changed`,
`short-read`, else `reader-failed`. A reader's free `fail --reason` text is mapped, never echoed.

## Record

`.agents/tracker-history.json` — committed, no client text:

```json
{
  "schema": 1, "tracker": "jira", "threshold": 500,
  "state": "required | optional | count unknown",
  "count": 612, "bound": "exact | lower | none", "counted_at": "2026-12-12T19:40:00Z",
  "method": "mcp jira_search, unique keys | index sync (REST), unique ids | not run — <code>",
  "scope": { "jira_projects": ["ABC"] },
  "per_project": { "ABC": { "status": "exact | lower | failed | not run", "keys": 612, "code": "" } },
  "previous": { "state": "…", "count": 0, "bound": "…", "counted_at": "…", "method": "…" },
  "review": "count fell to 450 on 2026-12-20 — review; the index stays required",
  "access": { "permitted_by": "…", "permitted_on": "YYYY-MM-DD", "readers": ["…"],
    "jira_projects": ["ABC"], "confluence_spaces": ["DOC"], "sites": ["<16 hex>"], "recorded_at": "…Z" }
}
```

- `previous` — the last definitive outcome (`required`/`optional`), kept while the state is
  `count unknown`; a new definitive state drops it. A failed recount therefore never erases the
  earlier figure.
- `review` — set while a recorded `required` meets an exact count below the threshold; a falling
  count calls for a review, never for retiring the index.
- `access` — the client agreement (Consent). `show` prints `state=`, `count=`, `bound=`,
  `counted_at=`, `method=`, `threshold=`, `scope=`, `access=agreed <date>|missing` and `review=` when
  set; an unreadable record exits 2 and names the repair (restore it from git or remove it, then
  rerun `/setup:start` — `record` reads it too).

## Count at setup

`/setup:start` step 10 (brownfield with Jira in use, Q11 names the projects): per project a fresh
reader state `<scratchpad>/count-<attempt>/<KEY>.json`; `jira-search-read.mjs jql --project <KEY>
--all`, then MCP `jira_search(…, fields="status", limit=50)` pages through `page --max-keys <the
threshold output>`; an MCP error becomes `fail --reason "<HTTP <code> | MCP error | unreadable
page>"`. Then `tracker-history.mjs record --limit 50 --project <KEY>=<state file> …` reads each
reader summary itself. No Q11 answer → `record --failed scope-not-confirmed`; no Jira MCP tools →
`record --failed mcp-not-connected`; no `node` → nothing is written and Phase C says the recorded
state was not re-evaluated. The command's frontmatter grants only `record`, `threshold` and the
reader.

## Consent

`tracker-history.mjs consent --permitted-by <who> --on <YYYY-MM-DD> --reader <name or role>…
--site jira=<JIRA_URL> [--site confluence=<CONFLUENCE_URL> --space <KEY>…]` — typed by the human,
never read from `.env`. It copies the record's current Jira projects (refuses without them), and
stores each site only as a fingerprint: the first 16 hex of the SHA-256 of `<service>\n<normalized
URL>` (scheme and host lower-cased, a default port dropped, a trailing `/` stripped, path kept), so
two installations on one host, or swapped Jira and Confluence URLs, never match. A space needs a
`confluence=` site. `history-index sync` re-validates the persisted agreement at the point of use.

## Store

`${HISTORY_INDEX_HOME:-$HOME/.agent-ops/history}/<host>/<account fingerprint>/` — directories 0700,
files 0600:

```
manifest.json        schema, host, deployment, account, fields, scopes, gaps, redactions, written_at
jira/<P>.jsonl       one row per issue (last row of an id wins; compacted when a walk completes)
jira/stats.json      per component × month of creation: issues, defects; most discussed (20); link hubs (20)
confluence/<S>.jsonl one row per page
confluence/stats.json per space × month of the last update: pages
../.lock/            the host lock (owner pid and nonce), guarded by ../.lock.guard
```

The account fingerprint is the first 16 hex of the SHA-256 of `<normalized site>\n<identity>`
(Cloud `accountId`, Data Center `name`, Confluence `accountId`): another account never reads a
partition it did not write. Containment fails closed: the nearest existing ancestor of the home is
resolved and refused inside a git work tree; every existing path under `<home>/<host>/` is refused
when it is a symlink, a git work tree, or a file that is not a single-link regular file; created
directories are resolved again and must lie under the home. Appends open with `O_NOFOLLOW` and
check the descriptor; every other write is tmp + rename.

## Sync

Preconditions, all before any request and any write (exit 2): a record with Jira projects (for
`jira|all`), an agreement that is well-formed and names the same projects, an agreed space for
Confluence, the `.env` keys (named, never shown), HTTPS or HTTP to loopback, the `.env` site
fingerprints agreed, store containment, no live lock.

- **Jira** — Cloud `POST /rest/api/3/search/jql`, Data Center `POST /rest/api/2/search`, both paged
  by key: every request is a first page of `project = "<P>" [AND updated >= "<L>"] [AND key > <K>]
  ORDER BY key ASC`; the walk ends on an empty page whose metadata agrees (`isLast: true`, `total:
  0`). A page whose keys are not past `K`, or a malformed page, is `unreadable-page`.
- **Overlap and resume** — `L` is the watermark minus 24 h, written in UTC; rows are upserted by id.
  An interrupted walk keeps `progress {lower, after_key, run_started}`; the next run resumes with
  the same `L` after the last written key. On completion the watermark is the chain's start, so an
  issue edited behind the walk is caught by the next delta.
- **Sweep** — `--sweep` enumerates every key in scope (key field only); rows no longer returned get
  `gone: <date>`; newly visible, returning or moved ids are fetched by `key in (…)`; what still
  fails is the gap `unindexed after sweep`. An incomplete sweep marks nothing.
- **Confluence** (Cloud v2 only) — `GET …/api/v2/spaces?keys=`, then `…/spaces/<id>/pages?limit=250
  &status=current` by cursor; only the cursor value of `_links.next` is used, every request is
  rebuilt from the agreed base. A listing generation resumes from its cursor, restarts once when the
  cursor is rejected, and marks pages gone only when complete. A 404 on the spaces call is the gap
  `source unsupported` — in the Jira partition of the run, or alone in a partition of the
  Confluence identity (`userKey`/`username`). Any other spaces or identity failure after the Jira
  side synced ends each space `incomplete` with the gap `run incomplete` in the Jira partition.
- **Rows** — Jira: `id, key, project, type, status, status_category, created, updated, resolved,
  epic, parent, components[], labels[], links[{type, dir, key}], comments, summary, gone?`. The Epic
  is `parent` with an Epic issue type (Cloud) or the "Epic Link" custom field (Data Center; missing
  → gap `epic unresolved`). Confluence: `id, space, title, status, parent_id, created, updated,
  version, gone?`. No description, comment body, assignee, reporter, page body or author.
- **Secret scan** — every stored name and text (summary, page title, labels, type, status, status
  category, component and link-type names; ids, keys and dates are stored as returned) passes the
  JS translation of `LEAK_HIGH_RE`
  (`.claude/hooks/lib/leak-patterns.sh`, `[:space:]` → `\s`) and the lowercase Atlassian token rule;
  a hit stores `[redacted]` and a manifest entry `{source, id, key|space, field, class}`.
- **Gaps** — `run incomplete`, `not swept` (never, or since the last sweep), `unindexed after
  sweep`, `epic unresolved`, `source unsupported`.
- **Network** — redirects are never followed (`redirect`), 429 is retried three times on
  `Retry-After` (default 5 s), other non-2xx are `http-<code>`.
- **Output** — `jira <P>: complete rows=<n> new=<n> updated=<n>` · `jira <P>: incomplete
  code=<code> page=<n>` · `confluence <S>: complete pages=<n> gone=<n>`, one `threshold:` line when
  Jira ran, `redactions: <n>`. Never a summary, title or bulk keys. Exit 0 complete, 3 a scope
  incomplete, 2 a refusal. `status` prints the partitions, scopes and gaps without the network.

## Refresh

After the Jira source, per sync — counts come only from ids a complete enumeration returned
(a first walk or a sweep), unioned across projects within one open enumeration generation:

| This sync's enumeration of the scope | Record |
|---|---|
| complete for every project | `count` = the union of enumerated ids (exact) → `evaluate`, method `index sync (REST), unique ids` |
| an enumeration ran, incomplete, ≥ threshold ids | `required`, bound `lower` |
| an enumeration ran, incomplete, below the threshold | untouched — `threshold: not re-evaluated — enumeration incomplete` |
| delta only | untouched — `threshold: not re-evaluated — run sync --sweep` |

The record is re-read right before the write; a scope or agreement changed during the sync is left
alone (`threshold: not re-evaluated — the record changed during the sync`).

## Egress

`/setup:start` is granted `tracker-history.mjs record` and `threshold` and the network-free reader
— a local write of the committed record, no egress (`security-egress.md` → Recorded exceptions).
`history-index.mjs` is deliberately not allow-listed: it reads `.env` and sends requests with its
own HTTP client, so it runs only as a human `! node .claude/lib/history-index.mjs sync` or on a
prompt. Its gate is its own precondition — no request outside the recorded client agreement —
which no permission mode bypasses. `.claude/settings.json` carries no entry for it.

## Known limits

- The Jira `comment` field's `total` may be "the number of items returned"; the count is kept as
  read, no per-issue comment request is made.
- The order of a JQL key range is not documented; the first-key guard ends a walk incomplete
  rather than skipping issues.
- A Cloud project of exactly 50 issues reads `count unknown` at setup (a full single page) until a
  sync counts it.
- Confluence Data Center is unsupported (`source unsupported`); reopen counts are not computed.
