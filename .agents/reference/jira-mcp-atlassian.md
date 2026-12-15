# Reference: `mcp-atlassian` for Jira Cloud

Distilled reference used by the `jira` skill. Authoritative, project-local summary — consult this first; only fall back to upstream docs when something here is marked `TBD` or a behavior diverges at runtime.

---

## 1. Setup

### Prerequisites

- **`uv` / `uvx`** (Astral) — runtime for the MCP server.
  - macOS install: `curl -LsSf https://astral.sh/uv/install.sh | sh`
  - Binaries land at `~/.local/bin/uv` and `~/.local/bin/uvx`.
  - Verify: `uvx --version`
- **Atlassian API token** (Jira Cloud):
  - Obtain at `https://id.atlassian.com/manage-profile/security/api-tokens`.
  - Token begins with `ATATT3xFfGF...` (legacy) or `atatt_...` (newer).

### Configuration files

Two files, separate concerns:

| File | Gitignored? | Content | Read by |
|---|---|---|---|
| `.env` | yes | MCP-server env: `JIRA_URL`, `JIRA_USERNAME`, `JIRA_API_TOKEN` — loaded by `.mcp.json` → `--env-file .env` | MCP server process |
| `.claude/settings.local.json` | yes | Skill defaults env: `JIRA_DEFAULT_PROJECT`, `JIRA_DEFAULT_COMPONENTS`, `JIRA_DEFAULT_LABELS`, `JIRA_BUG_EPIC` (catch-all Epic for Bugs with no matching feature Epic; empty → the skill asks) | Claude Code / skill |

Template for new clones: `.env.example` (committed, placeholder values). Copy to `.env` and fill real values. `.mcp.json` is committed and holds no secrets — only the server list.

### First run

Claude Code must be **restarted** after creating or editing `.env` (the MCP server reads the file at startup, not per call). After restart, `/mcp` shows the `atlassian` server as connected.

---

## 2. Auth matrix

| Deployment | Env variables | Notes |
|---|---|---|
| **Jira Cloud** (this project) | `JIRA_URL`, `JIRA_USERNAME`, `JIRA_API_TOKEN` | `USERNAME` = Atlassian account email. Basic auth. |
| Jira Data Center / Server | `JIRA_URL`, `JIRA_PERSONAL_TOKEN` | PAT auth. Do NOT set `JIRA_USERNAME` or `JIRA_API_TOKEN` — those force Cloud mode and will fail. |

Switching deployments = swap the env set; no code change.

---

## 3. Markdown-to-ADF conversion

Jira Cloud REST API v3 requires **ADF (Atlassian Document Format)** — a JSON structure — for `description` and `comment` fields.

**`mcp-atlassian` performs this conversion server-side.** Callers (us) pass plain markdown in `description` and `comment`, and the server converts to ADF before sending to Jira.

**Safe markdown subset** (verified reliably converts):
- Headings `#`, `##`, `###`
- Bold `**text**`, italic `*text*`
- Fenced code blocks with language tag
- Inline code \`code\`
- Bullet lists (one level deep)
- Numbered lists (one level deep)
- Links `[text](url)`

**Risky** — may fail ADF conversion, test case-by-case:
- Nested tables
- Deeply nested lists (3+ levels)
- HTML-in-markdown (`<details>`, `<br>`, etc.)
- Task lists `- [ ]` / `- [x]`

**Do NOT use** Jira wiki markup (`h3.`, `{{code}}`, `*bold*` with Jira semantics). That's Server/DC syntax and will be treated as literal markdown in Cloud, rendering wrong.

**Key-shaped text becomes a link.** Jira turns text shaped like an issue key into an issue link, so a criterion id such as `AC-3` in a comment is written `AC3` (`/qa-verify`'s record does this — `qa-evidence-families.md` §7b). Ids that are not key-shaped as a whole token (`E1-2.AC3`) stay.

---

## 4. Tool catalog

Focus on tools the `jira` skill uses. Parameter notation: `name: type [required|optional]`.

### Create / modify

**`jira_create_issue`**(`project_key: string [required]`, `summary: string [required]`, `issue_type: string [required]`, `assignee: string [optional]`, `description: string [optional — markdown]`, `components: string [optional — comma-separated]`, `additional_fields: string [optional — JSON string]`)

**`jira_update_issue`**(`issue_key: string [required]`, `fields: string [required — JSON string]`, `additional_fields: string [optional — JSON string]`, `components: string [optional]`, `attachments: string [optional]`)

**`jira_batch_create_issues`**(`issues: string [required — JSON string, array of create payloads]`, `validate_only: boolean [optional — default false]`)
- `validate_only: true` → **client-side** shape check only, NO issues created and no call to Jira — it does not prove Jira will accept the payload (see Known transport limits below).
- `validate_only: false` → executes. Per-issue atomicity (partial success possible). Drops `parent` and `additional_fields` — not usable where those matter.

**`jira_delete_issue`**(`issue_key: string [required]`) — not used by the skill (out of scope).

### Read

**`jira_get_issue`**(`issue_key: string [required]`, `fields: string [optional — comma-separated]`, `expand: string [optional]`, `comment_limit: integer [optional]`, `properties: string [optional]`, `update_history: boolean [optional]`)

**`jira_search`**(`jql: string [required]`, `fields: string [optional — comma-separated]`, `limit: integer [optional — 1–50 per page]`, `start_at: integer [optional — Server/DC only; ignored on Cloud]`, `page_token: string [optional — Cloud: the `next_page_token` of the previous page]`)

**`jira_get_all_projects`**(`include_archived: boolean [optional]`)

**`jira_get_project_issues`**(`project_key: string [required]`, `limit: integer [optional]`, `start_at: integer [optional]`)

### Metadata (create-screen probing)

**`jira_get_project_issue_types`**(`project_key: string [required]`) — returns the project's issue types with their ids; the id is what `jira_get_create_fields` needs.

**`jira_get_create_fields`**(`project_key: string [required]`, `issue_type_id: string [required]`) — every field on the create screen for that type (id, name, required, schema).

**`jira_search_fields`**(`keyword: string [optional — fuzzy; empty lists the first `limit` fields]`, `limit: integer [optional — default 10]`, `refresh: boolean [optional]`) — instance-wide field lookup; there is **no** `project_key` parameter.

### Comments

**`jira_add_comment`**(`issue_key: string [required]`, `comment: string [required — markdown]`)

### Transitions (two-call pattern)

**`jira_get_transitions`**(`issue_key: string [required]`) — returns array of `{id, name, to: {name, id}, ...}`. The `id` is what `jira_transition_issue` needs.

**`jira_transition_issue`**(`issue_key: string [required]`, `transition_id: string [required]`, `fields: string [optional — JSON string for transition-required fields like resolution]`, `comment: string [optional]`)

### Links (two-call pattern)

**`jira_get_link_types`**() — returns array of link types, e.g. `{id, name: "Blocks", inward: "is blocked by", outward: "blocks"}`. Names vary per instance — cache in-session.

**`jira_create_issue_link`**(`link_type: string [required — the type *name*, e.g. "Blocks"]`, `inward_issue_key: string [required]`, `outward_issue_key: string [required]`, `comment: string [optional]`, `comment_visibility: object [optional]`)

Direction: *A blocks B* → `inward_issue_key` = A (the blocker), `outward_issue_key` = B (the
blocked). mcp-atlassian 0.23.1 passes the two keys straight through as REST `inwardIssue` /
`outwardIssue`, and Jira renders `inwardIssue=A, outwardIssue=B` with type Blocks as "A blocks B".
Verify after the first link: `jira_get_issue(B, fields="issuelinks")` must list A under the type's
`inward` phrase (`"is blocked by"`). A mismatch means the instance reads the direction the other
way — stop and report, never auto-flip an existing link.

### Estimates

- **Original Estimate** — `additional_fields='{"timetracking": {"originalEstimate": "8h"}}'`. Accepted
  only when time tracking is enabled on the instance **and** the field sits on the project's create
  screen; otherwise the create returns 400.
- **Story points** — a custom field whose id **differs per instance** (`customfield_10016`,
  `customfield_10026`, …). Resolve it, never hardcode:
  `jira_search_fields(keyword="story points")`, then pass
  `additional_fields='{"customfield_10016": 8}'`.
- **Prove before, verify after.** `jira_get_create_fields(project_key, issue_type_id)` confirms the
  field is on the create screen *before* creating; `jira_get_issue(key, fields="timetracking,<field id>")`
  confirms Jira actually stored the value *after*. A create that returns `success` is not evidence
  the estimate landed.
- Record the working field id per project in `.agents/memory/domain/jira.md` so later runs skip the probe.

### Paging

- **Jira Cloud pages by token only.** mcp-atlassian (0.23.1 and main) calls
  `rest/api/3/search/jql`: the response carries `next_page_token` while more pages exist, the next
  call passes it back as `page_token`, and its absence means the last page. `start_at` is ignored
  on Cloud — every call without a token returns page one — and `total` is always `-1`.
- **Server/DC pages by offset:** `start_at` + `limit` (max 50); `total` is the real count.
- **Stop rules** — the read is complete only when the paging ends normally: a token that repeats,
  a page whose keys were all seen before, an empty page that still carries a token, or an offset
  read that stops short of `total` is an **incomplete read**, never a short complete one.
- **The reader** `.claude/lib/jira-search-read.mjs` applies these rules deterministically:
  `jql --project <KEY> …` builds a project-scoped query (`ORDER BY key ASC`, no status clause);
  `page --state <file> --page <saved result>` prints the next call (`next page_token=<t>` /
  `next start_at=<n>`) or the outcome (`done keys=<n>` · `incomplete reason=<r> page=<n> keys=<n>`
  · `capped keys=<n>`, exit 3 for the last two); `fail` records an MCP error; `summary` prints the
  unique keys. `/brainstorm-ba` Step 1 uses it.
- **Requested keys** — `jql --key <KEY-n>` (repeatable, at most 50, keys of `--project` only) adds
  `key in (…)` to the OR clauses, so one paged search returns both the text matches and the live
  state of the history candidates; `/brainstorm-ba`'s history route uses it and reconciles the
  requested keys with the `keys` of `summary` (`.agents/reference/tracker-history.md` → BA intake).
  Jira refuses the whole JQL when a listed key does not exist or is not visible (an error naming the
  key): rerun the search without those keys, with a new state file, and read them directly.
- **Counting** — `jql --project <KEY> --all` with `page … --max-keys <threshold>`: `capped` means
  "more than the threshold", `done keys=<n>` is exact only for a token read, a single page shorter than the page size (duplicates counted), or an offset read that reached its first `total` — anything else is a lower bound (see Known limits).
  `/setup:start` step 10 counts each client project this way and records the state through `tracker-history.mjs` — the threshold, states and record: `.agents/reference/tracker-history.md`.
- **Known limits** (TeamLead decision, #461): a Server/DC response without `total` is serialised
  as `total: -1` and cannot be told from Cloud, so its full first page reads as the last one; and
  an offset read cannot see a swap in the result set that leaves `total` unchanged (one issue
  leaves, another joins before the next page) — a key can be skipped. Both are Server/DC only.

### Known transport limits (mcp-atlassian 0.23.1)

- **`jira_batch_create_issues` drops `additional_fields` and `parent`.** Each issue dict goes straight
  to `_process_additional_fields` (`jira/issues.py:1864-1929`, `:1001+`), which ignores a nested
  `additional_fields` **string** and explicitly skips `parent`. A batch therefore creates Tasks with
  no parent, no labels and no custom fields. Use sequential `jira_create_issue` whenever any of those
  matter.
- **`validate_only=true` validates locally only.** It logs on the client side and never asks Jira, so
  a batch can "validate clean" and then fail — or succeed while silently dropping fields. It is not a
  dry-run.
- **`jira_search` simplifies `status`** to `{name, category, color}` — there is **no** raw
  `statusCategory` key. Machine-readable mapping must go through `color` (`green` / `yellow` /
  `blue-gray`) first, then the `category` name.

---

## 5. Parent / Epic link convention

**This is an mcp-atlassian wrapper concept, not a Jira REST concept.** Don't look for `additional_fields` in Atlassian docs — it's how `mcp-atlassian` lets you pass arbitrary issue fields that aren't first-class tool parameters.

Route the parent Epic through `additional_fields` as a **JSON string** (not a dict literal — literally a stringified JSON):

```
additional_fields = '{"parent": "PROJ-100"}'
```

**Fallback for legacy Cloud** (pre-2023 instances that still use the Epic-Link custom field):

```
additional_fields = '{"epic_link": "PROJ-100"}'
```

**Recommended sequence** on first create in a new instance:
1. Try `{"parent": "EPIC-KEY"}` first.
2. On 400 with message about `parent` field not available → retry with `{"epic_link": "EPIC-KEY"}`.
3. Record the working variant to `.agents/memory/domain/jira.md` so subsequent calls skip the probe.

**Shape ambiguity** — upstream docs show both `{"parent": "EPIC-KEY"}` (flat string) and `{"parent": {"key": "EPIC-KEY"}}` (nested object) in different places. Try flat first; fall back to nested on shape error. Record which worked.

---

## 6. Components convention

`components` is a **comma-separated string**, NOT an array:

- ✓ `components: "backend,api"`
- ✗ `components: ["backend", "api"]`
- ✗ `components: "backend, api"` (space after comma — some instances are strict)

Same convention applies to:
- `fields` parameter in `jira_search` and `jira_get_issue` — comma-separated field names.
- `JIRA_DEFAULT_COMPONENTS` and `JIRA_DEFAULT_LABELS` env values — comma-separated strings.

---

## 7. Transitions (detail)

Status names are NOT directly usable — every `jira_transition_issue` call needs a `transition_id`.

```
1. jira_get_transitions(issue_key="PROJ-123")
   → [{"id":"11","name":"Start Progress","to":{"name":"In Progress"}},
      {"id":"21","name":"Done","to":{"name":"Done"}}, ...]

2. Match the user's desired status to a transition's `name` or `to.name` (case-insensitive).

3. jira_transition_issue(issue_key="PROJ-123", transition_id="11")
```

Some transitions require fields (e.g. Close → `resolution`). The response from step 1 often flags them; if not, the transition call fails with a message naming the required field. Ask the user, retry with `fields='{"resolution": {"name": "Done"}}'`.

---

## 8. Known limitations

- **No transaction / rollback.** A failed create-during-batch leaves previously-created issues in Jira. Plan for partial success explicitly.
- **Rate limiting.** Jira Cloud throttles at ~100 requests/second per user. Not a concern for normal use; can bite during large bulk ops. `mcp-atlassian` surfaces 429 as an error — retry is the caller's responsibility (we do not retry automatically).
- **Custom fields not in `additional_fields`-form.** If a project has a mandatory custom field that isn't discoverable from tool schemas, the first create returns 400 with the field id (e.g. `customfield_10011`). Capture it to `.agents/memory/domain/jira.md` with the project key + field meaning.
- **Description/comment ADF conversion edge cases.** See section 3 — stick to the safe subset unless you've verified something works in this instance.

---

## 9. Authoritative sources

- [sooperset/mcp-atlassian — GitHub](https://github.com/sooperset/mcp-atlassian) — source of truth for tool names, env variables, install.
- [mcp-atlassian — Jira Issues tools reference](https://mcp-atlassian.soomiles.com/docs/tools/jira-issues) — parameter schemas (source for this file's tool catalog).
- [mcp-atlassian — tools reference index](https://mcp-atlassian.soomiles.com/docs/tools-reference) — full 72-tool catalog.
- [Jira Cloud REST API v3](https://developer.atlassian.com/cloud/jira/platform/rest/v3/intro/) — the REST API `mcp-atlassian` calls under the hood.
- [Jira Cloud REST v3 — Issues group](https://developer.atlassian.com/cloud/jira/platform/rest/v3/api-group-issues/) — ADF requirement for description/comment.
- [Atlassian Community — Epic parent via REST API](https://community.atlassian.com/forums/Jira-questions/Create-an-Issue-with-Epic-as-parent-using-REST-API/qaq-p/1409874) — context on legacy Epic-Link vs modern `parent`.

---

*Update this file when first-use probes reveal the working variants of `additional_fields` shape, Epic-Link vs `parent`, or when a new Jira instance surfaces a mandatory custom field.*
