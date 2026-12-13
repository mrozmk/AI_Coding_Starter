# Infrastructure and delivery — the /architect Phase 3b method

Decides what the stack phase leaves open: how the product is put in front of users, built, shipped,
configured, operated and owned. Writes `## Infrastructure and delivery` and `## Environments` of
`docs/architecture.md` (`architecture-template.md`). Questions follow
`.claude/skills/discover/coverage.md` §2 (derive first, Recommended option first, a "why it
matters" line) — one round at most, the environments question last.

---

## 1. The ten items

One checklist row per item, in this order and with exactly these names:

| Item | What the row decides | Folded in |
|---|---|---|
| `hosting` | the platform and service every deployed container runs on | region and data residency, from the compliance `BR-n` and the Phase 1b qualities |
| `edge` | what sits in front of the product: CDN, WAF, DNS, TLS | domain and DNS ownership; sender-domain authentication (SPF / DKIM / DMARC) only when a flow sends e-mail |
| `packaging` | container image or the platform's own build | what builds it and what runs it in every environment; what runs background and scheduled work |
| `local setup` | how a developer runs the product | one start command, how to stop it, the local address, the readiness check |
| `delivery pipeline` | CI host and the path from a merge to production | gates = the project's Validation block; the deploy path per environment set; rollback; schema migration, forward-compatible so the previous build still runs |
| `config and secrets` | where configuration and secret values live | only `.env.example` in the repository, values from the platform's secret store, the path per environment |
| `operations` | how the running product is watched and recovered | logs, uptime check, error tracking, alerts and their owner, backup schedule, retention, restore test |
| `infrastructure as code` | whether the infrastructure is code in the repository | `N/A` off a cloud account |
| `ownership and access` | whose accounts these are | who owns the hosting, registrar / DNS, CI and monitoring accounts; who reaches production |
| `environments` | the environment set | test data incl. one test account per role, third-party sandbox mode, the test target |

The names and order are those of `ITEMS` in `.claude/lib/infra-facts.mjs` so a brownfield row maps one to one onto the facts file.

## 2. Row states and the Owner cell

`## Infrastructure and delivery` has the columns `Item | Decided by | Owner | Note`.

`Decided by` is exactly one of:

- one or more **active** `AD-n` — one `AD-n` may settle several items (the hosting `AD-n`, the
  environments `AD-n`, the path `AD-n`, the ownership `AD-n`, an item-specific one);
- `N/A — <reason>`;
- `deferred — until <observable trigger>` (never a date alone, `decision-dimensions.md` §2);
- on an existing system, or for an item a tracked file establishes (§7 table row 4), the item's
  **brownfield form** from the §7 table:
  `existing — see .agents/memory/domain/infrastructure.md`,
  `unknown — see .agents/memory/domain/infrastructure.md` or
  `unknown — capture with /setup:map-codebase`.

`Owner` is one of `dev` (built in the repository by the team) · `client-ops` (done in an account by
the client or their ops) · `shared` (both — the `Note` says which part is whose,
each part followed by its party in parentheses: "values entered and rotated in the platform's
secret store (client-ops); `.env.example` kept current (dev)"); `unknown` only on a
row in a brownfield form whose ownership the facts do not give. A client-owned domain's DNS move to
the edge provider is `shared`, the `Note` naming the client-side part and the client's consent.

`Note` states the item's folded-in points (the third column of §1) in one line, or why one does not
apply ("no flow sends e-mail — no SPF / DKIM / DMARC"). On an `existing` row it names every aspect
the facts file still holds as `unknown`, with its resolver — the row is never presented as complete.

A row that adds a provider handling personal data — the edge, error tracking, e-mail — is checked
against every quality whose target names stores or processors of personal data: its `Note` says how
the provider meets it (region, contracting entity or signed DPA), or that quality's target is
amended in the same run.

**Plan facts.** A value the provider's plan or tier sets — the backup window and retention, the
members who can hold delegated access, the region — names that tier in its deciding `AD-n`; the
`## Stack` hosting or persistence row names the same tier with its own confidence tag and source
(`stack-research.md` §5), and the rough monthly figure is that tier's. Never alternatives per
tier ("3 days on one plan, 7 on another") left for the backlog to choose.

New decisions are `AD-n` rows with `Context: all` and `Dimension: infrastructure`. The hosting
`AD-n` keeps `Dimension: stack` and the environments `AD-n` keeps `Dimension: ops envelope`
(`architecture-rubric.md` A11). A derived default (§5) is recorded the same way: inside the path
`AD-n` when the path decides the item, else in an `AD-n` whose `Evidence` takes a form A5 accepts:
the `R-n` / `NFR-n` / `BR-n` id that makes it the default, or the quoted line that does (the
profile's `"git_host": "github"` line) — never an `AD-n` id or a setting name alone; a default that
follows another `AD-n` cites that `AD-n`'s own `Evidence`.

## 3. The two paths

**Path 1 — platform-native, picked per need**: the chosen platform's own edge, build, deploy and
logs; a product (Cloudflare, Akamai, Docker, Terraform, …) only where a source or a requirement
calls for it.

**Path 2 — the recommended house build**: Cloudflare in front of a public site (CDN, WAF, DNS,
TLS); Docker for any long-running server, the same image local / staging / production;
`compose.yml` as the local setup; Terraform only on a cloud account; Sentry for errors.

Nothing is added twice where the platform already provides it — a managed host that already gives
CDN and deploy keeps them, the row cites the hosting `AD-n` and the `Note` says why the path's
product is not added.

| Item the path decides | Path 1 | Path 2 |
|---|---|---|
| edge | the platform's own CDN / TLS / DNS | Cloudflare in front of every public site |
| packaging | the platform's build | one Docker image per long-running server, built once by the pipeline |
| local setup | the framework's dev command | `docker compose up` from `compose.yml` |
| operations — error tracking | the platform's logs and alerts | Sentry |
| infrastructure as code | the platform's config file; Terraform only when a source asks | Terraform only on a cloud account, else `N/A` |

The path question shows each option's concrete list for this project with the rough monthly
figure of what it adds (`stack-research.md` §3); the answer is one `AD-n`
(`Dimension: infrastructure`) that settles the items the path decides.

## 4. Size — derived, never asked

- `large` — several deployables or contexts with their own release, a client cloud account or an
  ops team of the client's own, a compliance-isolation requirement, or an existing enterprise
  platform named in the sources;
- `small` — everything else.

Recommended: small → path 2, large → path 1. The size and the running cost are never asked; the
path question states the derived size with its evidence (the id or the quote), and each option
shows the rough monthly figure of what it adds.

## 5. Defaults — derived, never asked

Every row the question round does not settle is derived:

- TLS with automatic certificates;
- no secret in the repository — only `.env.example`, values from the platform's secret store;
- CI on the repository host the profile names (`git_host`); the gates = the project's Validation
  block;
- the deploy path follows the environment set — with staging: staging on a merge to the
  integration branch, production by promoting the same build; `local + production`: production
  from a tagged or promoted build of the integration branch, no staging step; a custom set: per
  its rows; nothing deployed: none;
- rollback = redeploy the previous build; schema migrations forward-compatible so the previous
  build still runs;
- logs to standard output; an uptime check plus error tracking;
- backup schedule, retention and a restore test from the reliability quality — one value each, on
  the tier §2 → Plan facts names; a retention shorter than the window in which a loss can be
  noticed says what covers the rest or records the loss as accepted (`N/A — no durable data` when
  there is none);
- local setup = one command;
- region and data residency from the compliance lines.

A constraint quoted in the sources ("hosting OVH") is Evidence — never asked, never re-chosen.

**Feedback to Phase 3.** When a row needs what the hosting cannot carry — a long-running worker,
the region, the path's container, the environment count:

- the hosting was chosen in Phase 3 → the run goes back to Phase 3 and re-decides it before Phase 4
  writes; the critic never receives a known incompatibility;
- a host fixed by a source is kept → the row takes what that host runs (its own build instead of
  the path's container, the `Note` saying why); only when a binding requirement also demands the
  conflicting thing is it surfaced to the user as a conflict, both quoted.

## 6. The question round

First the no-deployment branch: nothing is deployed → no ownership and no path question (the
Phase 3 hosting row reads `N/A — nothing is hosted` and the environments `AD-n` is
`local only — nothing is deployed`). The checklist then reads:

| Item | Decided by | Owner | Note |
|---|---|---|---|
| hosting | N/A — nothing is deployed | dev | the Phase 3 hosting row reads `N/A — nothing is hosted` |
| edge | N/A — nothing is deployed | dev | no public address |
| packaging | N/A — nothing is deployed | dev | the product runs from its own build on the user's machine |
| local setup | `AD-n` (the runtime's stack decision) | dev | one start command; stop, address and readiness as the runtime gives them |
| delivery pipeline | N/A — nothing is deployed | dev | CI runs the Validation block only; no deploy path |
| config and secrets | `AD-n` | dev | a local `.env` built from `.env.example`; no value in the repository |
| operations | N/A — nothing is deployed | dev | no running service to watch |
| infrastructure as code | N/A — nothing is deployed | dev | no account to describe |
| ownership and access | N/A — nothing is deployed | dev | no hosting, DNS or monitoring account |
| environments | N/A — nothing is deployed | dev | the environments `AD-n` records `local only — nothing is deployed`; `## Environments` holds one `local` row |

Otherwise at most three questions, in **one** `AskUserQuestion` call, in this order, each only
when it is a real fork — Recommended option first, a "why it matters" line:

1. **Account ownership** — asked only when no active ownership `AD-n` exists and the sources are
   silent. Options: the client owns the accounts (Recommended for a client project — it decides
   where secrets and bills live), we own them and hand over, split per account. The answer is the
   `ownership and access` `AD-n`.
2. **The path question** — asked when something is deployed, no active path `AD-n` exists and the
   sources do not settle every item the path decides. It states the derived size with its
   evidence (§4) and Recommends by it. A source naming a platform or a cloud account ("we deploy
   on the client's Azure") fixes the hosting and is a size signal — it does not settle the path:
   both paths can run there. Only a source naming the tooling (the edge, the packaging, the error
   tracking) settles the items it names.
3. **Environments** — last; the question, its options and its derivation are in `architect.md`
   Phase 3b. Its "why it matters" line keeps what `local + production` loses and adds that the
   test target (`base_url`) is never production.

Nothing is a fork → no round.

## 7. Existing system

Phase 0 recognises an existing system in two ways:

- the facts file `.agents/memory/domain/infrastructure.md` exists (written by
  `/setup:map-codebase`; `/architect` reads it, never writes it);
- no facts file, but the repository holds deployment files — the kinds
  `node .claude/lib/infra-facts.mjs route` routes (CI, platform, compose, container,
  infrastructure code) — for an item no active `AD-n` decides.

Only tracked files outside `.claude/` and `.agents/` count (`git ls-files -- ':!.claude' ':!.agents'`): the workflow tree ships test fixtures with deployment files (`.claude/lib/tests/fixtures/infra-facts/repo/`: `compose.yml`, `fly.toml`, `.gitlab-ci.yml`) that would turn every greenfield project into an existing system.

A file establishes only its own item:

- a platform config (`fly.toml`, `vercel.json`, `netlify.toml`, `render.yaml`, `app.yaml`,
  `Procfile`) → hosting;
- a CI file with a deploy step → the delivery pipeline (and, through its targets, environments);
- a test-only CI workflow → the pipeline's gates, nothing deployed;
- a `Dockerfile` / `compose.yml` → packaging / local setup;
- infrastructure code → infrastructure as code.

`.env.example`, a `Makefile` and lint or test configs establish nothing (the starter itself tracks
a root `.env.example`).

**The decision table** — applied once by Phase 0 (`architect.md` points here, never restates it):

*Mode.* Existing-system mode (no ownership, path or environments question) when the facts file
exists — whatever its statuses, ten `unknown` from a failed reader included: the codebase exists,
its infrastructure is merely not captured — or a tracked file establishes hosting or a deploying
pipeline. Otherwise greenfield; a file establishing another item does not switch the mode.

*Per-item state* — first match wins:

| # | When | The item's row |
|---|---|---|
| 1 | an active `AD-n` decides it | that `AD-n` |
| 2 | the facts file holds it `found` or `stated` | `existing — see .agents/memory/domain/infrastructure.md`, the `Note` naming every `unknown` aspect with its resolver |
| 3 | the facts file holds it `unknown` (or has no fact for it) | `unknown — see .agents/memory/domain/infrastructure.md` |
| 4 | no facts file and a tracked file establishes it — in greenfield mode never the `delivery pipeline` established only by a test-only CI workflow (row 6) | `unknown — capture with /setup:map-codebase`, the `Note` naming the file |
| 5 | existing-system mode, none of the above | `unknown — capture with /setup:map-codebase` |
| 6 | greenfield | decided by this phase (§3–§6) |

Row 4 is never `existing` — a file is evidence the item exists, not a captured fact.

A greenfield `delivery pipeline` whose only tracked file is a test-only CI workflow is row 6:
Phase 3b decides the deploy path, rollback and schema migration, and the `Note` records the
workflow as the gates that already exist — `/setup:map-codebase` cannot capture a deploy path that
does not exist.

These three spellings are the brownfield forms. Every consumer — the `## Stack` hosting row, the
checklist, the `## Environments` table, the PRD §8 line, the rubric rules that accept a brownfield form — takes the
item's form verbatim, so a cited facts file always exists.

Rules:

- working infrastructure is never re-chosen;
- the environments are listed from the facts, never asked as a choice; the path question is not
  asked;
- never a default over an `unknown` — the row stays `unknown` with its resolver
  (`/setup:map-codebase`'s stated answers);
- no baseline `AD-n` — an `AD-n` appears only for a change a requirement needs (a worker an `R-n`
  needs gets its `AD-n`; the other rows stay `existing`).

Example — the mixed facts of `.claude/lib/tests/infra-facts.test.mjs`: a found pipeline whose
rollback and migration-on-deploy are unknown → `delivery pipeline` reads
`existing — see .agents/memory/domain/infrastructure.md`, `Note`: "rollback unknown — ask <who>;
migration on deploy unknown — ask <who>"; ownership and environments, both unknown there, read
`unknown — see .agents/memory/domain/infrastructure.md`.

A greenfield re-run whose own path `AD-n` put the deployment files there is not this case — rule 1
matches first.

## 8. Environments table

`## Environments` has the columns `Environment | Purpose | Address | Deploys from | Deploy method |
Config and secrets | Data | Third-party mode | Test target`, one row per environment of the
environments `AD-n`:

- `Data` carries the test data — one test account per role — and `Third-party mode` the sandbox
  mode of each paid integration;
- `Test target` is `yes` on exactly one deployed non-production environment when one exists — the
  one QA and regression run against — and `no` everywhere else; never on production or local. A
  custom set with two deployed non-production environments picks one; the other's `Purpose` says
  why not;
- `local + production` → no row is `yes`, and one line under the table records the accepted loss
  (no regression test environment, no deployed build before a release); a `## Qualities`
  `Measured by` that would run on a deployed build before a release names where it runs instead
  (CI or the local stack, sized like the production instance) or measures on production after the
  release;
- nothing deployed → one `local` row (deploy method = the local start command, config and secrets
  = the local `.env` from `.env.example`), no production row;
- existing system → rows from the facts; a cell the facts leave unknown reads
  `unknown — see .agents/memory/domain/infrastructure.md`.

When the environment names are not known — the `environments` item is in one of the two `unknown`
forms of the §7 table — the table holds one row carrying that form verbatim
(`unknown — see .agents/memory/domain/infrastructure.md` with a facts file,
`unknown — capture with /setup:map-codebase` without one) and its resolver; the production-count
and test-target rules wait until the environment names are known (A13). Two no-facts examples:

- a tracked `Dockerfile` only → `packaging` reads `unknown — capture with /setup:map-codebase`; the
  mode stays greenfield, the environments are decided by the round;
- a deploying CI with no facts file → existing-system mode; the `environments` row and the single
  `## Environments` row read `unknown — capture with /setup:map-codebase`.

The same per-item state feeds the `## Stack` hosting row, the checklist, this table and the PRD §8
line — an `unknown` hosting item is never written as `existing`.

## 9. Re-run

- Ids are kept. An existing hosting `AD-n`, environments `AD-n` or per-context ops envelope row is
  cited as the row's decision, never duplicated; only rows with no decision are filled.
- An active ownership, path or environments `AD-n` is reused, not re-asked.
- A second identical run asks nothing and creates no ids — its reviews report their findings and apply none (`architect.md` Phase 4 step 4, an unchanged re-run).
- New `AD-n` reach an existing `.agents/backlog.md` through `/update-backlog` (Phase 10 says so).

## 10. `--stack <area>`

Phase 3b does not run. Every changed stack choice — an `AD-n` the run supersedes (hosting,
persistence, any layer) and a first `AD-n` that replaces a brownfield form (an
`existing — see …` hosting row a requirement now changes) — is checked against the checklist rows,
environment cells and `system.yaml` roots that cite it or depend on it (a database engine → backup,
restore, migration, the database root). The run re-points those citations only when the successor keeps every checklist note, environment cell and root true; any value that would change stops the
run (`architect.md` Phase 3).

## 11. `docs/map/system.yaml` roots

- `root` nodes stand for the infrastructure components the decided rows put in place — the hosting
  platform, the edge, a database, the CI/CD, the monitoring — not for checklist categories
  (ownership and environments get none).
- An existing root that denotes the component is reused with its id; an existing root is never
  removed or renamed (a backlog `Node` may point at it).
- `N/A`, `deferred` and `unknown` rows add no root.
- No link points at a root (`system-schema.md` §5).
