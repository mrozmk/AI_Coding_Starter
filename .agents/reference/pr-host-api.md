# Reference: PR-host REST APIs (PR comments) — GitHub · Bitbucket Cloud · GitLab

Distilled, project-local reference for the `/pr-comments` skill and the PR facts `/qa-verify`
reads (§8). Covers just the pull-request comment surface per host: auth, the endpoints the
helper uses, pagination, the comment/thread model and its normalisation, and known gotchas. Consult this first; fall back to upstream docs only when
something here is marked **validate live** or a behaviour diverges at runtime.

The helper `.claude/skills/pr-comments/references/pr-api.sh` detects the host from `origin` and
prints the **same normalised JSON on every host** — the skill never branches on host. Everything
host-specific lives in the script and in this file.

> **Validation status:** the Bitbucket section carries live-verified facts; the GitHub and GitLab
> sections are written from the public API docs and are **not yet validated live** — see §5.

---

## 1. Normalised contract (what the skill sees)

| Subcommand | Output |
| --- | --- |
| `resolve-pr <KEY>` · `list-open-with-comments [--mine]` | `[{ id, title, branch, author, comment_count, url }]` |
| `whoami` | `{ id, login, name }` — `id` is what `--mine` compares against |
| `comments <PR>` | `[{ id, body, author, path, line, parent_id, resolved, created_at }]` |
| `diff <PR>` | raw unified diff (text) |
| `reply <PR> <PARENT_ID> <FILE>` | `{ id, created_at, url }` |

- `id` = PR number (GitHub), PR id (Bitbucket), MR **iid** (GitLab — not the global `id`).
- `author` = `user.login` (GitHub) · `display_name` (Bitbucket) · `username` (GitLab).
- `path == null` → general (non-inline) comment. `line` = new-side line, old-side as fallback.
- `parent_id == null` → thread root. **Threads are grouped by walking `parent_id` to the root**;
  the chain is multi-level on Bitbucket and flat (every reply → root) on GitHub and GitLab.
- `resolved` = `true|false`, or `null` when the host exposes no resolution flag over REST.
- `reply` targets the thread's **last comment id** on every host; the helper maps that to the
  host's own threading model (§2–4).

Exit codes: **2** bad args · **3** no token · **4** HTTP error · **5** `--mine` could not identify
you · **6** `BITBUCKET_EMAIL` missing · **7** unsupported platform or refused token destination
(the stderr line names the fix).

The platform comes from `.claude/lib/git_origin.py resolve`: the profile's `git_host` / `git_web`
(written together by `/setup:start`), else the public host of `origin` — never a guess from a host
name. A token goes only to an HTTPS web address on the origin's host. Two exit 7 wordings for a
self-hosted GitLab: `git_web is not recorded for <host> — run /setup:start --rerun to record the web
address.` and `refusing to send GITLAB_TOKEN to <web> — the web address must be https on the origin's
host (<host>).`

Credentials are read from the environment first, then the repo-root `.env` (**last** occurrence
wins, duplicates warned), and are sent **only as request headers** — never in a URL, never echoed.

> **Never probe `.env` with Bash** — not `ls`, not `stat`, not `rg`. To learn whether a key is set,
> read the helper's own error output (it names the key, never the value). To *change* `.env`, a
> human runs a `!`-prefixed command. A script invoked through the Bash tool **can** read `.env` —
> which is exactly why `pr-api.sh` works at all.

---

## 2. GitHub (github.com · GitHub Enterprise via `GITHUB_API_URL`)

### Auth

- **Token:** fine-grained personal access token — <https://github.com/settings/personal-access-tokens/new>.
  Repository access: the repo(s) you review on. Permissions: **Pull requests: Read and write**
  (write is what lets `reply` post; reads work with Read alone). Metadata: Read is added automatically.
- **Header:** `Authorization: Bearer <token>` + `Accept: application/vnd.github+json` +
  `X-GitHub-Api-Version: 2022-11-28`.
- **Base:** `https://api.github.com/repos/{owner}/{repo}`. GHE: export `GITHUB_API_URL=https://<host>/api/v3`
  in the helper's environment (it is not read from `.env`, unlike the token) — an unrecorded private host otherwise exits 7 ("run /setup:start"). The value must be
  `https` on the origin's host or on `api.<origin host>` (GitHub Enterprise Cloud with data residency:
  origin `<sub>.ghe.com`, `GITHUB_API_URL=https://api.<sub>.ghe.com`) and carry no user info, or the
  helper exits 7 before reading the token.
- `.env`: `GITHUB_TOKEN=<token>`.

### Endpoints used

| Purpose | Method + path | Notes |
| --- | --- | --- |
| List open PRs | `GET /pulls?state=open&per_page=100` | Paginated. **Carries no comment counts** → |
| PR detail | `GET /pulls/{n}` | `comments` (general) + `review_comments` (inline) — the helper fetches this per open PR to fill `comment_count`. One call per PR; fine for a handful of open PRs, noticeable on dozens. |
| Inline review comments | `GET /pulls/{n}/comments?per_page=100` | `path`, `line` (**null on outdated comments** → `original_line`), `in_reply_to_id` = the **root** comment (GitHub flattens). |
| General comments | `GET /issues/{n}/comments?per_page=100` | Flat, no threading, no `path`. |
| Diff | `GET /pulls/{n}` with `Accept: application/vnd.github.v3.diff` | Text. |
| Reply inline | `POST /pulls/{n}/comments` `{ body, in_reply_to: <id> }` | 201. `in_reply_to` must be a review-comment id. |
| Reply general | `POST /issues/{n}/comments` `{ body }` | 201. No threading exists for general comments. |
| Token owner | `GET /user` | `login`. |

### Thread / resolution model

- **Two id namespaces.** Review comments (`/pulls/comments/{id}`) and issue comments
  (`/issues/comments/{id}`) are different objects with different reply endpoints. `reply` probes
  `GET /pulls/comments/{PARENT_ID}` first: 200 → inline reply; otherwise → general comment.
- **No thread-resolved flag over REST.** "Resolve conversation" lives only in GraphQL
  (`reviewThread.isResolved`). The helper emits `resolved: null` for every GitHub comment, so the
  skill's triage relies on the last-author heuristic alone. *(A GraphQL lookup is a possible v2.)*
- Pagination: `Link: <url>; rel="next"` response header — absolute URL, follow verbatim.

### Failure modes

| Status | Means | Fix |
| --- | --- | --- |
| `401` | bad / expired token | rotate at the URL above |
| `404` on a repo that exists | fine-grained PAT not granted to this repository (GitHub hides, not forbids) | edit the token's repository access |
| `403` on `reply` only | token has Pull requests: Read only | add Write |
| `403` + `x-ratelimit-remaining: 0` | rate-limited | surface it; do not retry-hammer |

---

## 3. Bitbucket Cloud (bitbucket.org)

### Auth

Auth uses a **personal Atlassian API token with scopes**, sent as HTTP **Basic** auth.

- **Repository access token → Bearer.** With `BITBUCKET_TOKEN` set and `BITBUCKET_EMAIL` unset the helper sends `Authorization: Bearer` instead. Such a token has no `/user` — `whoami` and `--mine` exit **5** — and every `reply` posts as the repository bot, not as you.

**App Passwords are gone** (removed 2026-07-28). **A Repository Access Token is the wrong tool** even
though it works: it carries no personal identity, so every reply it posts is authored by a bot
avatar, permanently — the reason the skill's HARD-GATE 3 says "replies post as you".

1. Profile icon → **Account settings → Security → API tokens → Create API token with scopes**
   (<https://id.atlassian.com/manage-profile/security/api-tokens>). Name it, set an expiry (mandatory),
   select app **Bitbucket**.
2. Scopes:

   | Scope | Grants | Needed for |
   | --- | --- | --- |
   | `read:pullrequest:bitbucket` | view pull requests **and comment** | everything except `whoami` |
   | `read:user:bitbucket` | read your own account (`GET /user`) | `whoami`, and the precise `--mine` filter |
   | `write:pullrequest:bitbucket` | create, update, approve, decline, **merge** | nothing here — add only if `reply` returns 403 |

   `GET /2.0/user` sits on the account surface, so a PR-only token answers `403` there while every PR
   read succeeds (verified live on a downstream project). Omitting `read:user:bitbucket`
   costs `whoami` and demotes `--mine` to its `git config user.name` ↔ `display_name` fallback.
   The write scope grants **merge and decline** — stay on the read scopes unless a 403 forces it.
3. `.env`: `BITBUCKET_EMAIL=<atlassian-account-email>` + `BITBUCKET_TOKEN=<token>`. The email must be
   the Atlassian **account** address — accounts carry aliases (Personal settings → *Email Aliases*);
   an address from Jira or `git config` is a guess, not proof.

- **Base:** `https://api.bitbucket.org/2.0/repositories/{workspace}/{repo}`; `GET /2.0/user` at the root.
- **Header:** `curl -u '<email>:<token>'` + `Accept: application/json`. **Not** Bearer — a leftover
  Bearer header wins over `-u` and silently defeats the change.

### Endpoints used

| Purpose | Method + path | Notes |
| --- | --- | --- |
| List open PRs | `GET /pullrequests?state=OPEN&pagelen=50` | `comment_count`, `source.branch.name`, `links.html.href`. |
| PR comments | `GET /pullrequests/{id}/comments?pagelen=100` | Inline + general + replies; `deleted: true` tombstones are dropped. |
| Diff | `GET /pullrequests/{id}/diff` | text/plain, may **302** → the helper follows with `-L`. |
| Reply | `POST /pullrequests/{id}/comments` `{ content: { raw }, parent: { id } }` | 201. A reply **inherits the parent's inline anchor** — no `inline` block. *(Per API docs — **validate live before relying**; see §5.)* |
| Token owner | `GET /2.0/user` | `uuid`, `display_name`, `nickname`. |

### Thread / resolution model

- `parent.id` chains can be **several levels deep** — the helper passes `parent_id` through as-is.
- `resolution == null` → open; non-null → resolved. Normalised to `resolved: (resolution != null)`.
- `content.raw` holds `@{account-uuid}` mention tokens and escaped markdown — normalise for display,
  preserve verbatim on outbound replies.
- Pagination: `.next` in the body — absolute URL, follow verbatim, never rebuild from `page`.

### Failure modes

| Status | Means | Fix |
| --- | --- | --- |
| `401` | missing/expired token — **or an empty username**, which looks identical (the helper pre-checks the email and exits **6** instead) — or a wrong email alias | rotate the token; check `BITBUCKET_EMAIL` |
| `403` on `whoami` while PR reads succeed | token lacks `read:user:bitbucket` — **not** a broken token | add the scope, or accept the `--mine` fallback |
| `403` on `reply` while reads succeed | token lacks a write scope | add `write:pullrequest:bitbucket`; record it here |
| `403` on *every* call | token has no Bitbucket scopes | recreate with app = Bitbucket |
| `429` | rate-limited | surface it |

**Never guess a scope name — the `403` body tells you**, and the helper prints it:

```
{"type":"error","error":{"message":"Your credentials lack one or more required privilege scopes.",
 "detail":{"required":["read:user:bitbucket"],"granted":["read:pullrequest:bitbucket"]}}}
x-oauth-scopes: read:pullrequest:bitbucket        # what this token actually carries
x-accepted-oauth-scopes: account                  # LEGACY OAuth name — not selectable in the token UI
```

Trust `error.detail.required`; the header uses the old OAuth-app naming. `x-oauth-scopes` is the
quickest way to confirm a replacement token really carries the scopes you clicked.

### Pull requests (solo commands — bitbucket-pr.sh)

`/pr-create` Step 7a (opt-in `workflow.pr_open`) opens a pull request and `/pr-merge`
`## Bitbucket path` merges one; both send every Bitbucket request through `.claude/lib/bitbucket-pr.sh`
(REST 2.0 through `curl`). Decision (#495): the solo commands call this core helper, not the team
adapter — `team-pr-bitbucket.sh` ships only with the team harness, binds to `teams.bitbucket` and
the team's own token, and its merges stay `closed` until #496. The helper is core (no `team-` name,
no manifest entry) and sources the core `team-profile.sh` for `team_bb_addr_key` and `team_bb_curl`
(one copy of the stdin-config curl), never its team credential loader or origin check. Not
validated live — ⏳ (§5).

**Credential.** `BITBUCKET_PR_EMAIL` + `BITBUCKET_PR_TOKEN` — a personal Atlassian API token, separate
from the read-only `/pr-comments` pair above (that one travels in curl's argv and stays on read
scopes, because the write scope grants merge and decline); from the environment, else the repo
root's `.env` (last value wins, quotes stripped, never sourced). Scopes: `read:repository:bitbucket`,
`read:pullrequest:bitbucket`, `write:pullrequest:bitbucket`, `read:user:bitbucket`. A token without
an email (a repository access token, Bearer) is refused — the commands act as you, not as the
repository bot. The helper removes every Bitbucket variable from its environment before its first
external command (no child inherits one) and sends the credential only as a curl config on stdin.

**Binding.** `coords`: `git_origin.py resolve` must give `kind bitbucket` and a path of exactly
`<workspace>/<repo>`; origin's fetch URL and every push URL must be https on `bitbucket.org` (443)
or ssh on `ssh.bitbucket.org` (22) with that path (ssh on `bitbucket.org` is refused — Cloud serves
SSH only on `ssh.bitbucket.org` since 2026-12-10). Then `GET /2.0/repositories/<ws>/<repo>`:
`full_name` equal, each origin URL equal to the API's clone link of its family; later requests go to
`…/repositories/<ws>/{uuid}`. The command keeps `REPO_UUID` from `coords` and passes `--repo-uuid` to
every later op; an op whose fresh binding reads another uuid refuses before any PR request.

| Op | Request | Notes |
| --- | --- | --- |
| coords | `GET /2.0/repositories/<ws>/<repo>` | `uuid`, `full_name`, `links.clone`, `parent` |
| identity | `GET /2.0/user` | `display_name (nickname)` — the confirmed author |
| find | `GET …/pullrequests?state=…&pagelen=50&q=source.branch.name = "<B>"` | every page under the first request's path, ≤ 50 pages, a page's `size` = the row count; kept: source and destination repository uuid ours, branch and state re-checked locally |
| create | `POST …/pullrequests` `title, description, source, destination, close_source_branch: false, draft` | the lookup runs before and after the POST (a lost answer) |
| state | `GET …/pullrequests/<id>` · `git ls-remote origin refs/heads/<source>` · `GET …/commit/<live head>/statuses` | the statuses as a complete, validated collection (`key` string, `state` ∈ `SUCCESSFUL`/`INPROGRESS`/`FAILED`/`STOPPED`) |
| ready | `PUT …/pullrequests/<id>` `{"draft": false}` | then re-read: title, description, reviewers unchanged |
| clear flag | `PUT …/pullrequests/<id>` `{"close_source_branch": false}` | then re-read; still set → refuse |
| merge | `POST …/pullrequests/<id>/merge` `{type: pullrequest_merge_parameters, merge_strategy, close_source_branch: false}` | no `message`, never `async`; 400 / 409 → the host message verbatim, STOP; 202 / 555 → PR reads until `MERGED`, else STOP |
| landed / head | `GET …/commit/<hash>` | full `hash` (must start with the asked prefix), `parents` |
| open-PR check | `GET …/pullrequests?state=OPEN&q=…` · for a fork also the parent's `…/pullrequests?state=OPEN&q=source.repository.uuid = … AND source.branch.name = …` | any failure → keep the branch |

**`decision`** (first match): `merged` · `closed` (`DECLINED`, `SUPERSEDED`) · `refuse — a fork's PR`
· `draft` · `refuse — PR is in the merge queue` (`queued`) · `refuse — the PR head is not origin's
branch head` (the 12-character `source.commit.hash` is not a prefix of origin's live head) ·
`refuse — reviews not readable` (`participants` not an array of rows) · `refuse — changes
requested by <name>` · `refuse — builds not readable` (a failed read, an unusable page or row, a
state outside the four) · `refuse — build <name> failed|stopped` · `wait — build <names> in
progress` · `mergeable` (a verified empty or all-`SUCCESSFUL` collection). Every build on the head
gates — branch restrictions need an admin read, so this is stricter than GitHub's required-only
rule, never looser. `landed_sha` of a merged PR: `merge_commit.hash` expanded through the commit
endpoint, else empty.

**Method map:** merge commit → `merge_commit` (a merge commit whose parents include the head) ·
squash → `squash` (one squash commit) · rebase → `fast_forward` (the landed commit is the head). A
strategy the repository does not allow, or a branch that cannot fast-forward, is the host's refusal
— "merge `<BASE>` into the branch, push, re-run" for the fast-forward case, never a retry.

**The head pin.** The merge API takes no head sha. Before the call — after every status page — one
more PR read and one more `ls-remote`: `OPEN`, not draft, not queued, `close_source_branch` false,
both repositories ours, both branches, the PR hash a prefix of the checked head, no requested
changes, origin's branch at the checked head; any change → no merge request. After the call: the
merged PR's hash and destination unchanged, the landed commit's parents include the head (merge
commit) or the landed commit is the head (fast-forward); else exit 3 "merged, but not the checked
head" — the command stops with no tracker step and no cleanup. The seconds between the pin read and
the call are not covered (GitHub G5's window). A merged PR's head is its recorded hash expanded
through the commit endpoint — never the live branch tip; unresolvable → both branches kept.

**Accepted limits.** A team PR merged from a second machine that holds the team branch at its head
is not caught (anchors are machine-local — provider parity). A detached former parent of a fork is
not seen by the open-PR check. An `ssh.bitbucket.org` origin reaches the path only with
`git_host: bitbucket` in the profile (the shared parser maps only `bitbucket.org`). A destination
with a merge queue answers the merge call 202 and merges later: the command stops ("did not complete
here"), and a rerun after `MERGED` finishes the tracker step and the cleanup. The credential never
sits in a child's environment, a file or an argument.

### Pull requests (team adapter — team-pr-bitbucket.sh)

The team PR layer's Bitbucket Cloud adapter (#494), reached through `.claude/lib/team-pr.sh` with
`teams.pr_provider: bitbucket`. Coordinates: the profile root's block `teams.bitbucket // bitbucket`
(`workspace`, `repo`, `repository_uuid`), validated by the profile loader. Not validated live — ⏳ (§5).

**Credential.** The team's own, never the /pr-comments variables: `BITBUCKET_TEAM_TOKEN` (+
`BITBUCKET_TEAM_EMAIL`) from the environment, else the profile root's `.env` (last value wins). With an
email it is sent as Basic (a personal Atlassian API token), without one as Bearer (a repository access
token — recommended: this one repository, pull-request write and repository read). It reaches `curl`
only as a config on stdin (`-K -`) — never an argument, a file or a log. Scopes for an API token:
`read:repository:bitbucket`, `read:pullrequest:bitbucket`, `write:pullrequest:bitbucket`.

**Binding, per call, before any PR request:** `team_bb_origin_require` (origin's fetch and every push
URL on `bitbucket.org/<workspace>/<repo>` — https port 443, or SSH on `ssh.bitbucket.org` port 22;
Bitbucket Cloud serves SSH only there since 2026-12-10), the credential, then one read of the
repository **by uuid** (`/repositories/<ws>/%7B<uuid>%7D`): `uuid` equal to the block's, `full_name`
equal to `<ws>/<repo>`, and the clone link of each origin URL's family with the same address key.
Every later request is addressed by the uuid, never the slug. A mismatch is exit 2; a failed read exit
4. 401 and 403 are exit 2 (the 403 names `error.detail.required` and `granted`), 429 and 5xx exit 4.

| Verb | Request | Notes |
| --- | --- | --- |
| `state` / `identity` / `readiness` / `body-get` | `GET …/pullrequests/<id>` | the answer must be one PR of that id targeting the repository uuid; fork = `source.repository.uuid` ≠ ours (null = a deleted fork); `source.commit.hash` is 12 characters — `source_sha` is the live `git ls-remote` head only when it extends it (a merged PR: the hash expanded locally, else `""`) |
| `readiness` | the PR read + `git ls-remote` of both branches | `local`, `no-merge-ref`, both tips — the integrator builds the merge; `pending` `source-moved` / `no-target`, exit 4 |
| `create` | the open-PR list (`state=OPEN&q=source.branch.name = "…" AND destination.branch.name = "…"`), `POST …/pullrequests` `title, description, source, destination, close_source_branch: false, draft`, the list again | a lost answer falls through to the second lookup |
| `publish` | PR read, a re-read right before the PUT, `PUT …/pullrequests/<id>` `{"draft": false}` alone, re-read | title, effective description and reviewers must be unchanged; a 400 → exit 4 (#496 records the live shape) |
| `body-set` | PR read, a re-read, `PUT …/pullrequests/<id>` `{"description": …}` alone, re-read | the same comparison |
| `by-branch` | the four states with `q=source.branch.name = "…"`, then the parent's `state=OPEN` list by our uuid and branch | an open request into the parent → exit 4; accepted limit: a surviving PR into a detached former parent is not seen |
| `prs <KEY>` | the four states with `q=title ~ … OR description ~ … OR source.branch.name ~ …` | the boundary-safe match here; a number → exit 2 (the Bitbucket tracker is Jira) |
| `files` | PR read, `GET …/pullrequests/<id>/diffstat` (302), the Location checked and **rebuilt** under the uuid base, PR read | the revspec must be the PR's own two hashes; a `path` filter is refused; `truncated: false` only when both reads agree |
| `merged` | `state=MERGED&q=destination.branch.name = "…" AND updated_on >= <ISO>` | `merged_at` = `updated_on` (Bitbucket keeps no merge time); `merge_commit` expanded locally or `null` |

Every list follows `next` only when its path is the first request's; more than 50 pages, an unusable
page or row is a failed read (exit 4). **Merges are closed:** `facts.merge_mode` is `closed` — the
merge check and the integrator refuse it before any push, `team-validate.sh` judges a run's PR records
as push mode, and a team PR stays open with no hand-merge step. Why: whether Bitbucket accepts a
locally built merge commit pushed to a restricted branch, and marks the PR MERGED, was not run in
#494. The Operator's probe `.claude/lib/bitbucket-push-probe.sh` (a disposable private repository)
records it for #496: is the push accepted, does the PR read MERGED and after how long, is the source
branch kept, is a draft listed by `state=OPEN`, are the one-field PUTs accepted and the other fields
kept.

---

## 4. GitLab (gitlab.com and self-hosted)

### Auth

- **Token:** personal access token — <https://gitlab.com/-/user_settings/personal_access_tokens>
  (self-hosted: `https://<host>/-/user_settings/personal_access_tokens`). Scope: **`api`** (the only
  scope that allows writing notes; `read_api` covers everything except `reply`).
- **Header:** `PRIVATE-TOKEN: <token>`.
- **Base:** `<web>/api/v4/projects/{url-encoded owner/group/.../repo}` (`<web>` = `https://gitlab.com`,
  or the recorded `git_web`, port included) — nested groups are
  legal, so the whole path from `origin` is one URL-encoded project id. `GET /user` at the API root.
- `.env`: `GITLAB_TOKEN=<token>`.

### Endpoints used

| Purpose | Method + path | Notes |
| --- | --- | --- |
| List open MRs | `GET /merge_requests?state=opened&per_page=100` | `iid`, `source_branch`, `author.username`, `user_notes_count` (excludes system notes), `web_url`. |
| Discussions | `GET /merge_requests/{iid}/discussions?per_page=100` | Each discussion = `{ id: <sha>, notes: [...] }`. Notes carry `system`, `position.new_path/new_line` (inline only), `resolvable`, `resolved`. |
| Diff | `GET /merge_requests/{iid}/raw_diffs` | Text; GitLab ≥ 15.7. Older instances: the helper falls back to `GET …/changes` and assembles `diff --git` headers from `.changes[]`. |
| Reply | `POST /merge_requests/{iid}/discussions/{discussion_id}/notes` `{ body }` | 201. |
| Token owner | `GET /user` | `username`. |

### Thread / resolution model

- **The reply target is the discussion id (a sha), not a note id.** The normalised contract keeps
  comment ids as the currency, so `comments` emits `parent_id = <root note id>` for every non-root
  note, and `reply <PR> <PARENT_ID>` re-fetches the discussions and posts to the one that contains
  `PARENT_ID`. Unknown note → exit 2.
- System notes (`system: true` — "changed the description", pushes) are dropped.
- `resolved` is meaningful only when `resolvable` is true (diff notes); otherwise normalised to `null`.
- The reply `url` is constructed as `<web>/<project>/-/merge_requests/<iid>#note_<id>`.
- Pagination: `X-Next-Page` response header (a page number, empty on the last page) — the helper
  rewrites the `page=` query param.

### Failure modes

| Status | Means | Fix |
| --- | --- | --- |
| `401` | bad / expired token | rotate |
| `403` on `reply` only | token scoped `read_api` | recreate with `api` |
| `404` on the project | token owner is not a member, or the project path is wrong | check membership; the path is taken verbatim from `origin` |

### Merge requests (solo commands — gitlab-mr.sh)

`/pr-create` Step 7a (opt-in `workflow.pr_open`) opens a merge request and `/pr-merge`
`## GitLab path` merges one; both send every GitLab request through `.claude/lib/gitlab-mr.sh`
(REST through `glab api --hostname <web host>`, not `curl` + `GITLAB_TOKEN` as the comment kit
above). The solo commands call this core helper, not the team adapter. Why: `team-pr*.sh` ship
only with the team harness (`.claude/team/manifest.txt`) and are being split by #482; the helper is
core (no `team-` name, no manifest entry), so a solo GitLab project has it with the starter itself.
The team GitLab adapter (#490, below) binds through the team profile layer's checks and never
calls this helper: the helper resolves code and profile from the working checkout, a team clone.

**glab binding.** Before any request, `coords` resolves `kind gitlab`, the recorded `git_web` (null
→ "run /setup:start --rerun") and `auth_ok` (https on the origin's host), then reads glab's
per-host configuration — `glab config get api_host --host <host>`, `api_protocol`, `subfolder` — and
refuses locally unless the API endpoint is that host, the web address's port (443 when none) and
`https`, with no subfolder (also none in `GITLAB_SUBFOLDER`). The fix line: `glab auth login
--hostname <host> --api-host <host>:<port> --api-protocol https`. The per-host key names are the
ones `glab auth login --api-host/--api-protocol` writes — ⏳ (§5). Then one authenticated read of
the project binds `origin`'s fetch URL to its `ssh_url_to_repo` / `http_url_to_repo` (same family,
host, port and path), so no write runs against a checkout of another instance.

| Op | Request | Notes |
| --- | --- | --- |
| identity | `GET /user` | `username` — the confirmed author |
| project | `GET /projects/<path>` | `id`, `merge_method`, `squash_option`, `only_allow_merge_if_pipeline_succeeds`, `allow_merge_on_skipped_pipeline`, `merge_trains_enabled`, clone URLs |
| find | `GET /projects/<path>/merge_requests` `-X GET -f source_branch -f state -f per_page=100 --paginate` | kept: `source_project_id == target_project_id ==` the project id (fork-safe) |
| create | `POST /projects/<path>/merge_requests` `source_branch, target_branch, title, description=@<file>, remove_source_branch=false` | no `draft` field — draft by the `Draft: ` title prefix; the lookup runs again after the POST (a lost answer) |
| state | `GET /projects/<path>/merge_requests/<iid>` | `state, draft, sha, branches, project ids, detailed_merge_status, head_pipeline.status, force_remove_source_branch, squash_on_merge, merge_when_pipeline_succeeds, merge_commit_sha, squash_commit_sha, lock_version` |
| ready | `PUT …/merge_requests/<iid>` `title` (+ `lock_version` when read) | publish = the title without its draft prefix |
| clear flags | `PUT …/merge_requests/<iid>` `remove_source_branch=false` · `squash=false` | then re-read; still set → refuse |
| merge | `PUT …/merge_requests/<iid>/merge` `sha, squash, should_remove_source_branch=false, auto_merge=false` | never `merge_when_pipeline_succeeds` (deprecated 17.11); 405/409/422 → the error verbatim, STOP |
| open-MR check | `GET /merge_requests` `-X GET -f scope=all -f state=opened -f source_branch --paginate` | any target project; failure → keep the branch |

**`decision`** (first match): `merged` · `closed` (`closed`, `locked`, `not_open`) · `armed`
(`merge_when_pipeline_succeeds`) · `draft` · `wait — host computing` (`checking`, `unchecked`,
`preparing`, `approvals_syncing`) · `wait — pipeline <s>` (`ci_still_running`) · `refuse — …`
(`ci_must_pass`, `conflict`, `need_rebase`, `not_approved`, merge trains enabled,
`discussions_not_resolved`, `requested_changes`, any other non-`mergeable` value) · `mergeable`.
**Pipeline evidence** on `mergeable` when the project requires a pipeline: `success` (or `skipped`
with the allowance) → `mergeable`; `created`/`waiting_for_resource`/`preparing`/`pending`/`running`/
`scheduled` → `wait`; `head_pipeline` absent (also no pipeline visibility) → `refuse — required
pipeline not readable`; anything else → `refuse — required pipeline <s>`. `landed_sha` of a merged
MR: `merge_commit_sha`, else `squash_commit_sha`, else empty — never the source `sha`.

**Method vs project settings** (refused before any write when incompatible):

| Branch model | `merge_method` | `squash_option` | Sent |
| --- | --- | --- | --- |
| squash | any | not `never` | `squash=true` (on `merge`/`rebase_merge`: a squash commit plus a merge commit) |
| merge commit | `merge` / `rebase_merge` | not `always` | `squash=false` |
| rebase | `ff` | not `always` | `squash=false` |

**Facts the docs leave open** (the helper re-reads after each write, so a wrong assumption is a STOP,
never a silent merge): publishing a draft by the title; whether `should_remove_source_branch=false`
overrides the MR's `force_remove_source_branch` (the helper clears the MR flag first); a stored
`squash_on_merge` against a falsy merge-time `squash` (cleared first); the exit code and stream of
`glab api` on a 4xx (any non-zero exit is a failure, its stderr shown redacted).

### Merge requests (team adapter — team-pr-gitlab.sh)

The team PR layer's GitLab adapter (#490), reached through `.claude/lib/team-pr.sh` with
`teams.pr_provider: gitlab`. Every request is `glab api --hostname <web.host>` through one wrapper
`glc`; the coordinates are the profile root's GitLab block (`teams.gitlab` — `web`, `project`,
`project_id`, `merge_mode`), never `git_web` or glab's guess from the remote. The block is parsed
and validated by the team profile loader (`team_profile_load` → `TEAM_GL_*`, #486), which refuses a
bad one before the adapter runs; the adapter only reads the result. Not yet validated live — ⏳
(§5, #481).

**Binding, per call, before any MR request:** the profile layer's own checks, so the start
preflight and the adapter give one verdict — `team_gl_endpoint_problem` (glab's `api_host` /
`api_protocol` / `subfolder` / `skip_tls_verify` for the block's host must name that host, the web
port (443 when none), `https`, no subfolder (none in `GITLAB_SUBFOLDER` either) and TLS
verification on) and `team_gl_origin_require` (origin's fetch URL and every push URL must name the
block's host and project, an `https` URL also its port). Then the adapter's own check: one read of
`projects/<path>` must answer `id == project_id` and a clone URL of origin's family equal to every
origin URL — family, host, port (the SSH port included) and path. Any mismatch is exit 2 with no
MR request sent; a failed read exit 4.

| Verb | Request | Notes |
| --- | --- | --- |
| `state` / `identity` / `readiness` / `body-get` | `GET /projects/<path>/merge_requests/<iid>` | the answer must be one MR object of that `iid` targeting the project, else exit 4 / 3; fork = `source_project_id ≠ project_id` |
| `create` | the open-MR lookup, `POST …/merge_requests` `source_branch, target_branch, title, description=@<copy>, remove_source_branch=false`, the lookup again | draft by the `Draft: ` title prefix; a body line `/<word>` (quick action) → exit 3 before any write |
| `publish` | MR read, `PUT …/merge_requests/<iid>` `title` without the draft prefix (+ `lock_version` when read; without it a re-read right before the PUT), re-read | `pr=<iid>` only when the re-read shows `draft: false` |
| `body-set` | MR read, `PUT …/merge_requests/<iid>` `description=@<copy>` | the scanned copy is the one sent |
| `by-branch` | `GET …/merge_requests?source_branch&state=all`, then `GET /merge_requests?scope=all&state=opened&source_branch` | an open request of the branch to another project → exit 4; GitLab filters the instance-wide list by the token's read access, so an open request into a project the token cannot read is invisible and the call prints this project's iids or `none` instead of failing — a caller that deletes the source branch on this answer (#487) owns that risk |
| `prs <KEY>` | `GET …/merge_requests?search=<KEY>&in=title,description&state=all` + the full listing `state=all` | the GitHub rows; a number → exit 2 (the GitLab tracker is Jira) |
| `files` | MR read, `GET …/merge_requests/<iid>/diffs`, MR read | `truncated: false` only when one `sha` brackets the pages and `changes_count` (a string, capped `"1000+"`) equals the paths read |
| `merged` | `GET …/merge_requests?state=merged&target_branch&merged_after=<UTC>` | filtered and sorted on `merged_at`; `merge_commit` = `merge_commit_sha // squash_commit_sha // ""` |

Every list is paginated by the adapter (`per_page=100&page=<n>`, at most 50 pages) — never
`--paginate`, which follows the response's `Link` header and may name another host. An unusable
page or row is a failed read (exit 4), never filtered away.

---

## 5. Live-validation status

Nothing in this kit has been validated against a real host yet — the jq normalisation was tested
offline against fixtures (`PR_API_FIXTURE_DIR`, see the script header). Flip ⏳ → ✅ per project
once a path is exercised, and paste the response shape if it diverges.

| Path | GitHub | Bitbucket | GitLab |
| --- | --- | --- | --- |
| Auth (list PRs `200`) | ⏳ | ⏳ (Basic auth verified on the source project) | ⏳ |
| `GET /user` returns a personal identity | ⏳ | ⏳ (needs `read:user:bitbucket`) | ⏳ |
| Comment listing + pagination | ⏳ Link header | ⏳ `.next` | ⏳ `X-Next-Page` |
| Boundary-safe key match | tested offline (`abc-7` ≠ `ABC-79`) | same | same |
| POST reply threads correctly | ⏳ `in_reply_to` | ⏳ **inline anchor inherited from parent — validate before relying** | ⏳ discussion-id mapping |
| Does the documented read scope permit commenting? | n/a — write is explicit | ⏳ **open question** (scope catalogue says `read:pullrequest` covers "commenting") | n/a — `api` is explicit |
| Diff fallback (`/changes`) | n/a | n/a | ⏳ only on GitLab < 15.7 |
| glab per-host keys `api_host` / `api_protocol` (gitlab-mr.sh) | n/a | n/a | ⏳ #481 probes them |
| MR create / publish / merge (gitlab-mr.sh) | n/a | n/a | ⏳ #481 probes them |
| team adapter (team-pr-gitlab.sh) | n/a | n/a | ⏳ offline against the `glab` stub only |
| team adapter (team-pr-bitbucket.sh) | n/a | ⏳ offline against the `curl` stub only | n/a |
| PR create / publish / merge (bitbucket-pr.sh) | n/a | ⏳ #496 — offline against the `curl` stub only | n/a |
| merge strategies, async merge, draft listing (bitbucket-pr.sh) | n/a | ⏳ #496 (202 / 555 answers, `state=OPEN` listing drafts, a one-field PUT keeping the rest) | n/a |

---

## 6. Gotchas (all hosts)

- **`developer.atlassian.com` is a JS SPA** — `WebFetch` returns a truncated shell. Use
  `support.atlassian.com/bitbucket-cloud/docs/…` (server-rendered) for Bitbucket token/scope docs.
- **`resolved == false` ≠ "needs action".** A thread the PR **author already answered** ("Done") is
  still unresolved until a reviewer resolves it. The skill classifies by the thread's **last
  author** and treats `resolved` as a thread-**root** signal only.
- **Boundary-safe key matching is load-bearing.** Two live keys `ABC-7` and `ABC-79` are common; the
  enforced trailing hyphen is what stops the short key from resolving the long branch.
- **Diff is text, not JSON.** Never pipe `diff` output through `jq`.
- **GitHub's `comment_count` costs one extra request per open PR.** If a project keeps dozens of PRs
  open, consider filtering by author first (the helper already does for `--mine`) — recorded here so
  a slow `list-open-with-comments` is not mistaken for a hang.

---

## 7. Authoritative sources

- GitHub — [Pull request review comments](https://docs.github.com/en/rest/pulls/comments) ·
  [Issue comments](https://docs.github.com/en/rest/issues/comments) ·
  [Fine-grained PAT permissions](https://docs.github.com/en/rest/authentication/permissions-required-for-fine-grained-personal-access-tokens).
- Bitbucket — [Using API tokens](https://support.atlassian.com/bitbucket-cloud/docs/using-api-tokens/) ·
  [REST API scopes](https://developer.atlassian.com/cloud/bitbucket/bitbucket-cloud-rest-api-scopes/) (SPA) ·
  [App-password removal](https://www.atlassian.com/blog/bitbucket/bitbucket-cloud-transitions-to-api-tokens-enhancing-security-with-app-password-deprecation).
- GitLab — [Discussions API](https://docs.gitlab.com/ee/api/discussions.html) ·
  [Merge requests API](https://docs.gitlab.com/ee/api/merge_requests.html) ·
  [Personal access tokens](https://docs.gitlab.com/ee/user/profile/personal_access_tokens.html).

## 8. PR facts for `/qa-verify`

`/qa-verify` (Step 0.75) groups tickets by four PR facts. It reads them **only through
`.claude/lib/team-pr.sh`**; this section is documentation, not an input the command parses.

| Fact | GitHub | Bitbucket Cloud | GitLab | Azure DevOps |
|---|---|---|---|---|
| PRs of a ticket (merged and follow-up included) | `team-pr.sh prs <key>` | `team-pr.sh prs <KEY>` (team profile with `pr_provider: bitbucket`); solo — **unavailable** | `team-pr.sh prs <KEY>` (team profile with `pr_provider: gitlab`); solo — **unavailable** | `team-pr.sh prs` — **not offered (exit 5)** |
| Changed files | `team-pr.sh files <pr>` | `team-pr.sh files <id>` (team profile); solo — **unavailable** | `team-pr.sh files <iid>` (team profile); solo — **unavailable** | `team-pr.sh files` — **not offered (exit 5)** |
| Description | `team-pr.sh body-get <pr>` | `team-pr.sh body-get <id>` (team profile); solo — **unavailable** | `team-pr.sh body-get <iid>` (team profile); solo — **unavailable** | `team-pr.sh body-get` — **not offered (exit 5)** |
| Merge commit | `prs` → `merge_commit` | `prs` → `merge_commit` (team profile); solo — **unavailable** | `prs` → `merge_commit` (team profile); solo — **unavailable** | `team-pr.sh prs` — **not offered (exit 5)** |
| Merged PRs of a line (batch) | `team-pr.sh merged --base <L> --since <ISO>` | `team-pr.sh merged --base <L> --since <ISO>` (team profile); solo — **unavailable** | `team-pr.sh merged --base <L> --since <ISO>` (team profile); solo — **unavailable** | `team-pr.sh merged` — **not offered (exit 5)** |

`/qa-verify batch` maps its git units to tickets by `merge_commit`; any exit ≠ 0 leaves the batch
without ticket keys (grouping by files and spec only).

GitHub discovery (`prs`):

- **A GitHub issue number** — the issue's timeline cross-references from PRs of the same repo,
  united with the issue's `closedByPullRequestsReferences` (a closing PR that never
  cross-referenced the issue is still found).
- **A tracker key** (`ABC-175`) — GitHub search over title and body, plus the full PR listing
  matched on the head branch (`<type>/ABC-175-…`; search does not index branch names). The key is
  matched boundary-safe (`ABC-17` never matches `ABC-175`).
- Either door at its limit (search 200, listing 1000), or any failed read → exit 4: PR data
  unavailable for that ticket, never an empty or partial list.

`relation`: `closes` (a GitHub closing reference to this repo's issue, or `Closes|Fixes|Resolves
<KEY>` in the body) · `branch` (the head branch carries the key as a token) · `mentions` (any other
reference). A ticket's PRs are the `closes` and `branch` ones; `mentions` are shown, never used for
files or merge commits. `files` sets `truncated: true` at GitHub's 3000-file stop.

**Unavailable** — no `teams` block, or a not-offered answer (exit 5, last stderr line
`error: not offered — <reason>`: Azure DevOps, `pr_provider` none, a solo non-GitHub origin) —
makes `/qa-verify` say so once per run with its reason: grouping uses links, deferral edges, spec
and epic only, and a re-check verifies every observed row. Any other exit ≠ 0 is a failed read
for that ticket, stated per ticket. A bare exit 5 without the marker is a failed read, never not offered.
`pr-api.sh resolve-pr` lists open PRs only, so it does not fill the gap.

_Update §5 the moment a path is validated live. Update the relevant host section whenever a runtime
probe reveals a shape that diverges from what is documented._
