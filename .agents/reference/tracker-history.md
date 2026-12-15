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
- **Output** — `jira <P>: complete rows=<n> new=<n> updated=<n>` (a row whose stored `updated`
  changed; an unchanged re-read inside the 24 h overlap counts in neither) · `jira <P>: incomplete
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

## Distillation

`/setup:distil-history` (#465) turns one approved area of the indexed history into a wiki topic
page of cited, `inferred` claims and owned `Q-n`. The command owns the checkpoint and the
sequence, the Workflow `.claude/workflows/distil-history.js` reads the issues (readers per 10
keys, one synthesizer), and `node .claude/lib/history-distil.mjs` owns every check and write:

| Operation | Does | Writes |
|---|---|---|
| select | ranks the area's indexed rows by the predicates; `--list-components` lists components and row counts | a new file outside the repository |
| approve | records the two-party approval, bound to the read set by `read_sha256` | the coverage record |
| args | rechecks agreement, site, partition, read set and page slot; writes the Workflow input | a new file outside the repository |
| render | checks every claim against the contract below; builds the page, the routing and the questions | the coverage record, `concepts/<topic>.md`, `index.md`, `log.md` |
| ledger | appends the ranked business questions as `Q-n`, mirrored into PRD §13 | `docs/discovery.md`, `docs/PRD.md` §13, the coverage record |

Exit codes: 0 ok · 2 usage or refusal, nothing written · 3 a lock held or a symlinked or
non-regular target · 4 a file changed during the write. stdout carries counts, ids and reason
codes only — never a statement, a quote or an issue key list.

**Selection.** An item is read when one predicate holds and the cap (default 100) leaves room;
the age-free predicates rank first, then `recent`. Predicates: `decision` (the type or a label
matches decision|adr), `integration` (a component, label or type matches
integration|interface|api|webhook), `incident-cluster` (a defect in a component × month with at
least 3 defects), `discussed` (comments ≥ max(10, the area's 90th percentile)), `link-hub` (at
least 5 links), `recent` (updated on or after `--since`, default one year back). `reopened` is
unavailable: the index records no reopen count. The follow cap (default 20) bounds the links all
readers follow, shared floor-plus-remainder; a followed key must lie in the agreed projects.

**Approval.** `approve` needs `--approved-by` (the developer) and `--client` (the client's
approver) and reruns the selection: a proposal that no longer matches is refused. The approved
read set, modules, allowlist and follow cap are bound by `read_sha256`; `args` and `render` refuse
when it no longer matches.

**Claim contract.** Every claim is checked in this order; the first failing code refuses it. A
refused item keeps only its id (a generated `x<n>` when the supplied id is not
`/^[a-z][a-z0-9_-]{0,31}$/` or matches a secret pattern) and its code:

| Code | Refuses |
|---|---|
| `unknown kind` | a kind outside decision, rule, term, integration, defect, or no statement |
| `state not allowed` | a state outside observed, historical exception, superseded |
| `uncited` | no citation |
| `citation incomplete` | a citation without key, version or date |
| `source unsupported` | a Confluence citation outside the allowlisted spaces |
| `citation outside the selection` | a key neither read nor followed in this run |
| `version mismatch` | a version other than the live `updated` the reader saw |
| `outside the allowlist` | a followed key outside the agreed projects |
| `follow cap exceeded` | a followed key past the follow cap |
| `followed from unapproved key` | a follow whose `from` is not an approved key |
| `no code anchor` | no `{path, sha}` |
| `code path not at sha` | not a full commit sha, or the path is not one regular file at that commit |
| `outside the module roots` | a non-canonical path, or one outside the approved modules |
| `decision without reason` | a decision without a reason (`reason missing` is a reason and a question) |
| `integration incomplete` | an integration without contract and owner (`unknown` owner is a question) |
| `defect not recurring` | a defect cited by fewer than two records |
| `superseded without successor` | a superseded claim without a surviving successor id |
| `secret pattern` | any text field matching the secret scan |
| `quote too long` | a quote over 200 characters |
| `conflict claim refused` | a conflict naming a refused or unknown claim |
| `PRD quote not found` | a PRD conflict whose quote is not in `docs/PRD.md` |
| `settled reference not found` | a `settled_by` that does not name a settled record |
| `question without candidate` | a qualification matching no candidate |
| `keyword without claim` | a keyword in no surviving statement or the area name |

Fewer than five keywords survive → exit 2, nothing written. Every claim refused → nothing written
(`notWritten: "nothing survived"`).

**Developer wiki only [D9].** `render` refuses a wiki whose `SCHEMA.md` `## Who reads this wiki`
names a runtime reader (Scenario B or C): `history pages need a developer-only wiki (Scenario A)`.
A page is written only into a free slot or over its own last write (`generator: history-distil`,
sha256 recorded); a hand-edited page blocks the topic.

**Questions [D10].** `render` builds one candidate per `reason missing`, `unknown` owner, claim
conflict and PRD conflict, keyed `class|claim ids|PRD quote`; the synthesizer only qualifies them
(subject, `settled_by`, `same_as`, `blocks_reason`). Two qualifications of one candidate → held
`question qualification ambiguous`; none → held `question unqualified`. Routing: `settled_by` a
settled record (an active register id, a closed `Q-n`, its defining `file:line`, or the
`**Chosen**` line of a dated `decisions.md` entry) → settled; `technical` → a handoff on the page;
`same_as` an open `Q-n` → linked; otherwise the ledger, ranked PRD conflict > conflict > gap, then
distinct cited keys. Each ledger line carries `ref hq-<12 hex>` (sha256 of topic and candidate),
so a rerun reuses its id; issue wording rides in quotes and never closes or parks an entry.
`blocks slice 1: yes` only with a verbatim quote of the PRD's slice-1 scope. `ledger` refuses
with `deciding records changed since render` when PRD, discovery or decisions changed since
`render` and the topic wrote no id yet; otherwise it recovers its own ids only.

**Coverage record** `.agents/wiki/meta/history-coverage.json` (committed): per topic the approval
(`approved_by`, `client`, `approved_on`, area, since, caps, allowlist, `read`, `read_sha256`,
excluded counts, predicates, estimate, site and partition fingerprints), then after `render`
`status: distilled`, `page {path, sha256}`, `reads` (counts and per-key status), `refused`
(`{id, reason}`), `handoffs`, `questions` (`ref, class, claims, text, basis, blocks, routing,
id, linked, settled_by, keys`), `deciding_sha256` and `measure` (items read, followed, claims,
refused, tokens, `client_minutes: null`). For the claim refresh (#466) `render` also records
`claims` (`{id, kind, cites: [{key, version}]}` — no statement), `claims_sha256` (of that map),
`claims_page_sha256` (the page the map was bound to), and the durable `question_keys`
(`{ref: [keys]}`, the first binding kept — [D-Q]); `invalidate` adds `invalidated`
(`{on, claims: [{id, state, key}], redistil?}`) with `status: stale`.

**Readiness** (`node .claude/lib/history-readiness.mjs`, the `/prime` knowledge line and the
`/prime-ba` `OWNER` row; first match wins; no page body, no private store):

| # | State | Line |
|---|---|---|
| 1 | no record | `knowledge: wiki present` / `knowledge: no wiki (/setup:createwikillm)` |
| 2 | record unreadable | `knowledge: history record unreadable — restore it from git or remove it, then /setup:start --rerun` |
| 3 | `count unknown` | `knowledge: history count unknown · next: /setup:start --rerun (recount)` |
| 4 | no wiki | `knowledge: history <state> · no wiki · next: /setup:createwikillm` |
| 5 | no agreement | `… · next: record the client agreement (tracker-history.mjs consent)` |
| 6 | no topic | `… · next: ! node .claude/lib/history-index.mjs sync, then /setup:distil-history` |
| 6a | an answer round unfinished (`pending_answer`) | `… · next: ! node .claude/lib/history-distil.mjs answer --resume` |
| 7 | a topic selected | `… · <t> topics, <c> claims (<inferred \| n inferred, m client-confirmed>), <q> open questions · next: /setup:distil-history --resume <topic>` |
| 8 | a ledger question without an id | `… · next: /setup:distil-history --resume <topic> (ledger)` |
| 9 | an open history `Q-n` never shown | `… · next: /discover --fault-lines` |
| 9a | every open one shown, unanswered | `… · next: waiting for the client's answer (shown in /discover)` |
| 10 | only parked ones | `… · next: /discover (a full run writes the parked answers)` |
| 11 | none open | `… · next: /setup:distil-history <next area>` |

**Honest limit.** The index partition is bound to the account of the sync's `.env`; the
Workflow readers read through the Jira MCP, which must run under the same account, or the live
versions will not match and the claims are refused as `version mismatch`.

## Claim refresh

`/setup:distil-history --refresh` (#466) rechecks every distilled topic's citations against the
private index — offline, never the tracker — and marks the claims whose sources changed or
vanished. Two ops of `node .claude/lib/history-distil.mjs`:

| Operation | Does | Writes |
|---|---|---|
| verify | classifies every citation and claim, and reports per cited scope whether a sync or a sweep is due | nothing |
| invalidate | marks the stale claims on the page and in the coverage record | the coverage record, `concepts/<topic>.md`, `log.md` |

Both take `[--topic <name>] [--date YYYY-MM-DD]`; exit codes as in Distillation (2 refusal,
3 lock or unsafe target, 4 changed during the write). Every read and every refusal comes before
any lock; the store is opened only after the same containment preflight `sync` runs (no symlink,
outside every git work tree, only single-link regular files), and a partition that a sync is rewriting (its lock
present, or its manifest changed during the read) is read as unverifiable. stdout carries topic
names, claim ids, counts and codes — never a statement, a quote or an issue key.

**Citation states**, first match wins:

| State | Condition |
|---|---|
| `unverifiable` | a Confluence citation, a citation without a version, a scope the index does not hold or cannot read, a row without `updated`, or a gone row under an `unindexed after sweep` gap |
| `withdrawn` | the row is marked gone by a sweep |
| `absent` | the scope is indexed but holds no row for the key |
| `changed` | the row's `updated` is later than the cited version |
| `behind` | the row's `updated` is earlier than the cited version — the index lags the reader |
| `current` | the row's `updated` equals the cited version |

Versions compare as instants (`Z` and `+0000` agree), as strings when either does not parse. A
claim takes the first of `withdrawn`, `changed`, `unverifiable`, `absent`, `behind`, `current`
among its citations; it is **stale** when that is `withdrawn` or `changed`.

**Due.** `SWEEP_DAYS = 30`. A cited scope's `sweep_due` holds when it was never swept, carries a
`not swept` gap (a run started after the last sweep), was swept more than 30 days ago, or was
swept before a citing topic was distilled. `sync_due` holds when any of its citations is
`behind`. A topic with a blocking note — not distilled, site changed, outside the current
agreement, claims not recorded, claim map unreadable, an interrupted write, page edited by hand
or missing — is reported with the note and not classified.

**Page mark.** `invalidate` rewrites the claim line's `inferred` field to
`· invalidated (<state> <date>) —` (the line found by position, exactly one match, or the topic
is skipped), sets `status: stale` in the frontmatter and writes one
`**Invalidated**: <n> claims on <date> — /setup:distil-history --resume <topic> re-distils the topic`
line after `**Last updated**:`. A page not at its recorded sha, or a product wiki, is skipped
with its reason.

**Write order and recovery.** Under the wiki lock, after rechecking that nothing changed since
the reads: 1. the coverage record with `page.pending_sha256` and `pending_op: invalidate`, 2. the
page, 3. the `## [<date>] invalidate | <topic> — <n> claims` log line (skipped when present),
4. the final record (`status: stale`, `invalidated`, the new page sha as `page.sha256` and
`claims_page_sha256`). An interrupted run is finished by the next `invalidate`; until then
`args`, `render` and `ledger` refuse with `interrupted invalidate — rerun /setup:distil-history --refresh`.

**Question identity** [D-Q]. A re-render reuses the `Q-n` of a question whose cited keys are the
keys first bound to its ref in `question_keys`; a question whose keys differ is held as
`question evidence changed`.

**Re-distil.** `/setup:distil-history --resume <topic>` on a stale topic runs `args`, the
Workflow, `render` and `ledger`. Only a page-producing render clears `stale` and `invalidated`;
`nothing survived` keeps the marked page, records `redistil`, and leaves the topic unresolved —
retiring it is a human decision.

**Honest limit.** The index holds no Confluence versions: a Confluence citation is always
`unverifiable`, never marked stale.

## Answers

`/discover --fault-lines` (#623) records the client's answers to history `Q-n` through one
deterministic writer, offline: `node .claude/lib/history-distil.mjs answer --round <file>`, or
`answer --resume` to finish an interrupted round from the coverage record alone. Exit codes as in
Distillation (2 refusal, 3 lock or unsafe target, 4 changed during the write). stdout is one JSON
line of ids and counts (`round`, `shown`, `answered`, `closed`, `parked`, `confirmed`, `routes`,
`resumed` on a recovery; `{"round": <sha12>, "unchanged": true}` for a round already recorded) —
never an answer, a subject or a respondent. A refusal is `<Q-n|topic|round|page>: <code>`.

**The round file** (JSON, written by `/discover` into the session scratchpad):

| Field | Holds |
|---|---|
| `session` | the `/discover` session date — the Clarifications block `### Session <session> (fault-lines)` |
| `on` | the interview date, `YYYY-MM-DD` |
| `respondent` | who answered (≤ 120 characters, one line) |
| `minutes` | the client minutes of the round, an integer 0–1440 |
| `shown` | every history `Q-n` the round showed, answered or not |
| `answers[]` | `{q, route, subject, answer, confirms[], respondent?}` — `route` one of `vocabulary`, `rule`, `intent`, `decision`; `subject` ≤ 120 (empty only for `intent`); `answer` ≤ 500, one line; `confirms` the claim ids the answer confirms |

**Reason codes** — the first failing check refuses the round (a refusal names one code, not the
first of this table); the round writes nothing on any of them:

| Code | When |
|---|---|
| `answer without date` | `on` or `session` is not a real `YYYY-MM-DD` date |
| `answer without respondent` | no respondent for the round or an answer |
| `minutes missing` | `minutes` absent, not an integer, or outside 0–1440 |
| `not a history question` | a shown id is not a ledger `Q-n` whose ref one topic binds in `question_keys` |
| `question not open` | an answered `Q-n` is closed or parked |
| `answer not shown` | an answered `Q-n` is not in `shown` |
| `answered twice` | one `Q-n` answered twice in the round |
| `unknown route` | a route outside the four |
| `text missing` | an empty answer, or an empty subject outside `intent` |
| `text too long` | over the length caps, or a line break or control character |
| `secret pattern` | an id, a respondent, a subject or an answer matches the secret patterns |
| `claim not confirmable` | a confirmed id is not a claim of that question (below) |
| `topic page not writable` | the topic page fails the preflight (below) |
| `reference page not written by history-answers` | the vocabulary or rules page exists without `generator: history-answers` |
| `history pages need a developer-only wiki (Scenario A)` | the wiki takes no history pages (as in Distillation) |
| `no decision log` | a `decision` answer and no `.agents/memory/decisions.md` |

**Confirmable claims.** The `Q-n` resolves through its ledger line's own ref (outside quoted
spans) to the one topic whose `question_keys` binds it. A claim id is confirmable when the topic
is `distilled`, its current `questions` entry with that ref and `id` lists the claim, the ledger
line still words that question, and the cited keys of the question's claims are the keys bound to
the ref. A held question confirms nothing; a reworded one confirms nothing.

**Page preflight.** The topic page is at its recorded sha, no write is pending on it, its claim
map and invalidation record are consistent — as `verify` requires. A stale topic still takes an
answer with `confirms: []`.

**Routes and targets.**

| Route | Writes |
|---|---|
| every answer | `- **Q-n** · <on> · "<who>" · <route> · confirms <ids \| none> — "<answer>"` under `## Client answers` on the topic page; each confirmed claim's `<state> · inferred` (the state field and the marker together) becomes `client-confirmed · confirmed <on> (Q-n)`, so its state field reads `client-confirmed` |
| `vocabulary` | `- **<subject>** — "<answer>" · client-confirmed <on> by "<who>" · Q-n · history <topic>` under `## Terms` of `.agents/wiki/reference/client-vocabulary.md`, and its `index.md` line under `## Reference` |
| `rule` | the same line under `## Rules` of `.agents/wiki/reference/client-rules.md`, and its `index.md` line |
| `decision` | one entry appended to `.agents/memory/decisions.md` (`## <on> — <subject>`, `**Decision:**`, `**Why:** "<answer>" — client answer to Q-n by "<who>", <on>`, `**Alternatives considered:**`, `**Impact:**`) |
| `intent` | the `Q-n` stays open, parked ` · decided in session <on>: "<answer>" — a full /discover run writes it` |

The reference pages carry `generator: history-answers` in their frontmatter; a page without it is
never written. In `docs/discovery.md` an answered non-`intent` `Q-n` closes
` → answered in session <on>` and leaves PRD §13; every shown `Q-n` gets one Clarifications row
under `### Session <session> (fault-lines)` (`discovery-template.md` → Clarifications). One
`## [<on>] answer | <topic> — <a> answers, <c> claims confirmed` line goes to `log.md` per topic.

**Coverage fields.** Per topic: `answers[]` (each answer with its ref, session and route),
`measure.client_minutes` (the sum over the rounds that showed one of its questions) and
`measure.confirmed` (the count of claims whose page line carries `client-confirmed`); top-level:
`rounds[]` (`session`, `on`, `respondent`, `minutes`, `shown`, `answered`, `sha256`) and, during
a write, `pending_answer`. A re-render keeps `answers` and their page section byte for byte,
renders every claim `inferred` again and resets `measure.confirmed` to 0; `invalidate` marks a
`client-confirmed` claim like any other.

**Write order and recovery.** Under the wiki lock, then the discover lock: 1. the coverage record
with `pending_answer` (the whole validated round, the ledger bindings and the page shas) and each
topic's `page.pending_op: answer`, 2. the topic pages, 3. the reference pages and `index.md`,
4. `.agents/memory/decisions.md`, 5. `docs/discovery.md`, 6. PRD §13, 7. `log.md`, 8. the final
record. Each step skips by its marker, so `answer --resume` repeats nothing; until it runs,
`render`, `ledger` and `invalidate` refuse the topic with
`interrupted answer — run node .claude/lib/history-distil.mjs answer --resume`, and `/discover`
stops before any ledger write.

**Write set** (the `/discover` hard-gate exception): the coverage record, `concepts/<topic>.md`,
`reference/client-vocabulary.md`, `reference/client-rules.md`, the wiki `index.md` and `log.md`,
`.agents/memory/decisions.md`, `docs/discovery.md` and PRD §13 — each through the symlink and
containment check.

**Readiness.** The counts line reads `<c> claims (inferred)` until a claim is confirmed, then
`<c> claims (<n> inferred, <m> client-confirmed)`; a pending round is row 6a of the readiness
table.

## Known limits

- The Jira `comment` field's `total` may be "the number of items returned"; the count is kept as
  read, no per-issue comment request is made.
- The order of a JQL key range is not documented; the first-key guard ends a walk incomplete
  rather than skipping issues.
- A Cloud project of exactly 50 issues reads `count unknown` at setup (a full single page) until a
  sync counts it.
- Confluence Data Center is unsupported (`source unsupported`); reopen counts are not computed.
- A partition manifest records the host and the account, not the full site: a partition synced for
  another installation on the same host (a context path) with the same project keys can be chosen
  by `history-intake.mjs` (#467). Every candidate is still confirmed live against the current site,
  so a wrong partition adds noise, not a wrong verdict; several covering partitions need `--partition`.

## BA intake

`/brainstorm-ba` reads the history through `.claude/lib/history-intake.mjs` (#467; no network, no
client text on stdout). Step 0 runs `gate`; Step 1 takes the history route under `intake=index`.

**Gate** — `gate --tracker <jira|github|none> [--partition <fp>]`, first match wins; exit 0 for
`live` and `index`, 3 for `stop`, 2 for usage:

| # | Condition | Line |
|---|---|---|
| 1 | tracker not `jira` | `intake=live reason=tracker-not-jira` |
| 2 | no record, profile `mode: brownfield` | `intake=stop reason=count-unknown next=/setup:start --rerun (recount)` |
| 3 | no record otherwise | `intake=live reason=no-record` |
| 4 | record not JSON, not an object or not schema 1 | `intake=stop reason=record-unreadable next=restore it from git or remove it, then /setup:start --rerun` |
| 5 | state outside `required` / `optional` (`count unknown`) | `intake=stop reason=count-unknown next=/setup:start --rerun (recount)` |
| 6 | `optional`, its `count` a non-negative integer, and its own `count` / `bound` evaluate to `optional` (else row 5's line) | `intake=live reason=optional` |
| 7 | no `.agents/wiki/SCHEMA.md` or `index.md` | `intake=stop reason=no-wiki next=/setup:createwikillm` |
| 8 | no `access` | `intake=stop reason=no-agreement next=record the client agreement (tracker-history.mjs consent)` |
| 9 | the agreement or `.env` refused (`agreedJira`) | `intake=stop reason=no-agreement next=<its refusal>` |
| 10 | agreed site with a port or path | `intake=stop reason=site-not-root next=site with a port or path — the index partition cannot be bound to it offline` |
| 11 | store preflight refused (home or partition) | `intake=stop reason=store-refused next=<the preflight's repair>` |
| 12 | the host's sync lock held | `intake=stop reason=sync-running next=a sync is running — wait and rerun` |
| 13 | no `JIRA_URL` partition whose every agreed scope has a `watermark` and `swept_at` timestamp (or `--partition` names none) | `intake=stop reason=no-index next=! node .claude/lib/history-index.mjs sync` |
| 14 | several covering partitions, no `--partition` | `intake=stop reason=several-partitions next=pass --partition <fp> \| <fp>` |
| 15 | no usable topic (`topicNote` null, Confluence spaces still agreed) | `intake=stop reason=no-topic next=<the first blocked topic's step \| /setup:distil-history>` |
| 16 | otherwise | `intake=index partition=<fp> topics=<n>` |

A topic that is only `selected` names `/setup:distil-history --resume <topic>`; a malformed topic is
named `topic <ordinal>: topic record unreadable`, never by its key.

**Candidates** — `candidates --term <t>… [--component <c>…] [--epic <KEY-n>] [--partition <fp>]
[--cap <n>] --out <file>` re-runs the gate (a stop prints its line, exit 3; `live` → exit 2), then
reads the partition's rows of the agreed projects as one snapshot: every row of its scope and in the
writer's shape, live and gone counts equal to the manifest's `rows` and `gone`, no sync lock and an
unchanged manifest after the read — else exit 3 `index inconsistent — ! node
.claude/lib/history-index.mjs sync --sweep`.

- Tier 1 `index`: a row whose summary, a label or a component holds every word of a term
  (case-insensitive), whose component equals a `--component`, or whose Epic or parent is `--epic`;
  score = terms matched + components and Epic matched.
- Tier 2 `wiki:<topic>#<claim>`: the Jira keys cited by the surviving (not invalidated) claims of a
  usable topic whose name, page keywords or area components match a term.
- Tier 3 `link`: the one-hop links of a tier-1 hit.
- Every source: a key outside the agreed projects is `dropped`, a gone row is `gone` (never a
  candidate, its links never followed). Order: tier, score, `updated` descending, key; cut at
  `--cap` (default 50) → `capped`.
- Out file (new, `0600`, outside the repository and the store): `{schema, partition, projects,
  scopes: {P: {watermark, swept_at, gaps}}, conf_scopes: {space: {gaps}}, candidates: [{key,
  project, sources, tier, score}], topics: {used: [{name, status, claims12, invalidated}], blocked:
  [{name, note}]}, dropped, gone, capped}` — gap kinds only, never a detail, no summary or title.
- stdout: `candidates=<n> index=<n> wiki=<n> link=<n> dropped=<n> gone=<n> capped=<yes|no> gaps=<n>`.

**Route** — `/brainstorm-ba` Step 1 → The history route: the candidate set is the union of the
known issues, the candidates file and one all-dates scoped live search per searched project whose
JQL carries the candidates as `--key`; every requested key the search does not return is read
directly — a key Jira refuses (it does not exist or is not visible, so the whole JQL fails) is taken
out of `--key`, the search rerun with a new state file, and the key read directly; the directly affected issues and the code are read live before any verdict; every gap is
named under *Not verified* and an absence verdict a gap can hide is held.

### Measured

`eval --cases <file> --primary <P> [--partition <fp>]` runs `candidates` in-process per labelled
case and prints its figures. Synthetic labelled set (`.claude/lib/tests/fixtures/history-intake/`);
tokens are the `1500 + 300 × comments` heuristic, not measured. `search_pages` counts one page per
50 offline-or-live keys of each searched project (at least one; a known key is a direct read);
`sweep_pages` is what a full enumeration of the agreed projects would read.

| case | offline | live | known | union | found_offline | found_union | recall | recall_offline | dropped | search_pages | sweep_pages | tokens |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| summary | 1 | 1 | 0 | 1 | 1 | 1 | 1 | 1 | 0 | 3 | 3 | 2700 |
| rename | 1 | 0 | 0 | 1 | 1 | 1 | 1 | 1 | 0 | 3 | 3 | 2100 |
| link | 2 | 0 | 0 | 2 | 1 | 1 | 1 | 1 | 0 | 3 | 3 | 4200 |
| description | 0 | 1 | 0 | 1 | 0 | 1 | 1 | 0 | 0 | 3 | 3 | 1500 |
| redacted | 1 | 0 | 0 | 1 | 1 | 1 | 1 | 1 | 0 | 3 | 3 | 1500 |
| gone | 0 | 0 | 0 | 0 | 0 | 0 | n/a | n/a | 0 | 3 | 3 | 0 |
| second-project | 1 | 1 | 0 | 1 | 1 | 1 | 1 | 1 | 0 | 3 | 3 | 2100 |
| foreign-link | 1 | 0 | 0 | 1 | 1 | 1 | 1 | 1 | 1 | 3 | 3 | 1800 |
| known-only | 0 | 0 | 1 | 1 | 0 | 1 | 1 | 0 | 0 | 3 | 3 | 1500 |
| known-live-overlap | 0 | 1 | 1 | 1 | 0 | 1 | 1 | 0 | 0 | 3 | 3 | 1500 |
| page-boundary | 0 | 51 | 0 | 51 | 0 | 1 | 1 | 0 | 0 | 4 | 3 | 76500 |
| known-plus-fifty | 0 | 50 | 1 | 51 | 0 | 1 | 1 | 0 | 0 | 3 | 3 | 76500 |
| none | 0 | 0 | 0 | 0 | 0 | 0 | n/a | n/a | 0 | 3 | 3 | 0 |
| total | 7 | 105 | 3 | 112 | 6 | 11 | 1 | 0.55 | 1 | 40 | 39 | 171900 |

Recall over the union is 1.0 on every duplicate case; the offline share alone is 0.55 — the
description-only, known-only and large live cases are found only by the live search or a direct
read, which is why the route keeps the live text search ([D1]).
