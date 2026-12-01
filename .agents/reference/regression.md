# Reference: regression (opt-in kit)

The entry point of the regression system: a checked scenario catalog, specs written against a
deployed app, and a deterministic run. Off by default: **nothing happens until a project commits
`.claude/regression.json`** — without it every regression step is silent and `catalog.mjs` says
`regression not adopted`. Web projects only. Scripts: `.claude/lib/regression/`; adapter contract:
[regression-test-data.md](regression-test-data.md).

## 1. What it is

A project with a web frontend keeps a **scenario catalog**: one block per user path, with a stable
id, a priority, and the ids of the acceptance criteria it comes from. Scenarios are written when a
Task is designed. **Specs** (Playwright tests) are written later, against the deployed app. A plain
command runs the specs with no model in the loop; that run is the only pass/fail judge.

## 2. Lanes

| Lane | Role | Where it runs |
|---|---|---|
| **Catalog** | The core, built first: the link between the backlog and the tests; everything else reads it. | Inside task delivery; no browser. |
| **Deterministic run** | The only judge: a configured command plus a JSON report. | Against a deployed environment, by hand. |
| **Author** | Writes a spec per READY scenario without one. | Against the environment, by hand. |
| **Heal** | Repairs a red spec behind a mechanical never-weaken check. | Against the environment, after a red run. |
| **Visual** | Screenshot baselines per environment, compared in `run full` and `visual compare`; written only by `visual accept` (§13). | Against the environment. |
| **Explore** | Optional, never a gate: charter agents with guarded browsers report bug and scenario candidates (§18). | Against the environment. |

## 3. Invariants

| Invariant | How it is enforced |
|---|---|
| A model is never the sole judge | The run is a plain command; its record is written by a script from the runner's JSON report. |
| Independent reproduction | A new spec passes repeated runs with zero retries on every device project of the scenario; a critic that did not write it reviews it. |
| Never weaken | A removed or loosened assertion, or an added `skip` / `fixme` / `fail` marker, stops a spec change — enforced by `weaken-check.mjs` (§17) in heal and refresh, by `/gates:verify-implementation` §4 in a code change. |
| Two human decisions only | A changed `Expected` of an existing scenario, and a release waiver. A run against a production environment is confirmed by a human each time. |
| No auto-commit | Authoring and healing write to the working tree; committing stays `/commit`. |
| The catalog is the only list | A spec's title starts with its scenario id. |
| Three separate facts per scenario | *Readiness* (the hand-written `Status`), *automation* (computed, §7) and *run outcome* (from the run record). |
| Always against a named environment | A run targets one environment named in `regression.json`, from the developer's machine, never inside a team clone, never against an app the run starts itself. |
| Safe on production by default | Every scenario declares `Effect`; an environment is production unless declared `kind: "test"`, and a production environment is read-only, one worker, default-deny for mutating requests unless its policy says otherwise. `policy.mjs` selects (§10), `guard.mjs` blocks every request the policy does not allow (§11), and a production run needs a human confirmation each time (§12); the adapter contract refuses `provision` / `reset` on production. |
| Exclusive ownership of test data | One run per environment at a time; a run resets only what it owns. |
| `Expected` comes from approved criteria | Derived from the approved criteria, never from reading code (an inventory of an existing app is the exception: there `Expected` is what the live app does). |

## 4. Lifecycle

| Stage | Regression artifact | Shipped |
|---|---|---|
| `/architect` | `app_surface` in `.claude/project-profile.json` from the stack; `web` → the report names `/setup:regression`. | yes |
| `/setup:regression`, catalog stage | `.claude/regression.json` with the `catalog` section (area codes proposed from the system map or the route list). | yes |
| `/setup:create-backlog` | `[regression:foundation]`, 1–3 `[regression:baseline]`, optional `[regression:smoke]` (`quality-tasks.md` → Regression), or a rule-out line. | yes |
| `/setup:delivery-plan` | Every browser-observable criterion carries `[reg P0|P1|P2]`. | yes |
| `/brainstorm` | The scenario blocks for the Task's tagged criteria, written into the catalog on the Task's branch (§16.1). | yes |
| `/plan-feature`, `/execute` | The catalog change lands with the code; no regression spec is written, no app is started by the session (the entry-point test runs in the project's runner) (§16.2, §16.3). | yes |
| `/check-implementation` | The catalog validates; every tagged criterion has a scenario citing its current fingerprint (§16.4). | yes |
| `/setup:regression`, baseline stage | The `runner` and `environments` sections; Playwright config, fixtures and the test-data adapter from the templates; `@playwright/mcp` pinned. | yes |
| Inventory of an existing app (`/setup:regression --inventory`) | The whole catalog from the routes in the code and a guarded walk of the live app (`Source: live` / `code`), a critic, a proposed baseline split (§14). | yes |
| `/regression-tests author` | A spec per READY scenario without one — three green passes, a critic — and the `Spec` field written back (§15). | yes |
| `/regression-tests run [smoke\|full] [--env <name>]` | A per-machine run record for one environment and one build (§12). | yes |
| `/regression-tests status` | The catalog status matrix and the newest run record per environment. | yes |
| `/regression-tests heal` | A class per red spec after a critic-qualified probe; a `TEST` repair kept only behind `weaken-check`, 3 green passes and a critic (§17). | yes |
| `/regression-tests author --refresh` | A stale spec header re-authored under the same checks; installed only when the scenario then computes `verified` (§17). | yes |
| Pilot | `regression-pilot.md` (protocol, metrics, thresholds, record template) and `regression-runbook-existing-app.md`. | yes (template) |
| `/regression-tests visual compare \| update` | The visual lane on its own; `update` offers new baselines that only a human's `Accept baselines` writes (§13). | yes |
| `/regression-tests explore` | Candidates and a cost block in a per-machine `explore-*` directory; never a run record (§18). | yes |
| `/setup:regression`, Visual stage | The `visual` section; the visual config and spec from the templates. | yes |
| `/release` | The release gate: a green full record from a test environment for the exact build. | (not yet shipped) |

## 5. The config switch

`.claude/regression.json` (example: `.claude/regression.json.example`; committed, no secrets):

- **absent** — regression not adopted: every regression step is silent;
- **`catalog` only** — *catalog phase*: scenarios are written and validated, nothing runs;
- **`catalog` + `runner` + `environments`** — *baseline established*: the run and its lanes are active.

Sections: `catalog` (`path`, default `.agents/regression/scenarios`; `areas` `{CODE: name}`;
`id_pattern`, default `^[A-Z][A-Z0-9]{1,9}-[0-9]{3}$`; `smoke`, default `["P0"]`), `runner`
(`config`, `spec_dir`, `devices`, `commands.{smoke,full}`, `report`,
`test_data.{check,provision,reset,session}` — every path repo-root-relative, every command run from
the repo root), `environments.<name>` (`host`: an `http(s)://` URL without credentials or a trailing slash, or
`"qa-env"` = `base_url` of `.claude/qa-env.json`; a local server — `localhost`, `*.localhost`,
`127.0.0.0/8`, `::1`, `0.0.0.0`, from either source — is refused, a `.local` host is allowed;
`kind`: `test | production`, absent = `production`; the policy keys `writes`, `workers`, `means`,
`pacing`, `guard`, `consent`, `build_sha_url`, `redact` of §10; unknown keys are accepted for forward
compatibility), and the optional top-level `default_env` (it may name only a `kind: test`
environment).

The optional `visual` section (§13) turns the visual lane on: `config`, `spec`, `command`, `report`,
`baselines` (required, repo-relative), `policy` (`warn` default | `block`), `tolerance` (`threshold`
0.2, `max_diff_pixels` 0), `max_mask_ratio` (0.25), `timezone` (`UTC`), `mask` (`[]`), `routes`
(`id`, `path`, `title`, `devices` default both, `mask`, `full_page`, `wait_for`) and `storybook`
(`<env>: {url, ready, error?, exclude_tags?, build_sha_url?}` — allowed only on a `kind: test`
environment, its host on that environment's `guard.hosts`). With it, environment keys and runner
project names must be disk-safe (`[A-Za-z0-9-]`, unique case-insensitively) and no runner command
may set `--output`/`-o`.

The optional `explore` section (§18) tunes the explore lane: `max_agents` (3, at most 8 — the
number of generated slot agents and the upper bound of the run's concurrency), `batch_size` (3
pairs per agent spawn) and `devices.{desktop,mobile}` (the Playwright device names a slot's browser
emulates, defaults `Desktop Chrome` / `Pixel 7`).

## 6. Scenario block

The catalog is the `*.md` files directly in `catalog.path`, one file per area, `README.md` skipped.
One block per scenario (normative):

```markdown
### CART-004 — Change quantity up to the maximum
- **Priority:** P0 · **Viewport:** both · **Status:** READY · **Effect:** write
- **Data:** signed-in test account with one in-stock line in the cart
- **Goal:** Raise one cart line to the maximum quantity and confirm the totals follow.
- **Steps:**
  1. Open the cart with one line in it.
  2. Increase the quantity with the stepper until it stops.
- **Expected:** The stepper stops at the maximum, the increase control is disabled, and the line
  total equals unit price × quantity.
- **Source:** E2-3.AC2 [a1b2c3] · FL-2.A4 · **Spec:** —
```

- **Heading** `### <ID> — <title>`: the id matches `catalog.id_pattern` and, when `catalog.areas` is
  set, its prefix is an area code. A block ends at the next `#`, `##` or `###` heading.
- **Field lines** `- **<Label>:** <value>`; several fields share a line separated by a ` · ` that is
  directly followed by the next `**<Label>:**` (a ` · ` inside a value, as between `Source` tokens,
  belongs to the value). An indented or numbered line continues the field above; blank lines are
  allowed. An unknown or repeated label is an error.
- **Required:** `Priority` (`P0|P1|P2`), `Viewport` (`desktop|mobile|both`), `Status`, `Effect`
  (`read|write`), `Goal`, `Steps`, `Expected`, `Source`, `Spec`. **Optional:** `Data`, `Needs`.
  `Steps` and `Expected` may be `—` unless `Status: READY`.
- **`Status`:** `READY` · `BLOCKED (<Task id | tracker key | #n>)` · `BLOCKED (live: <reason>)` ·
  `DROPPED (<reason or D-n>)`. `BLOCKED (live: <reason>)` is an inventoried path that fails on the
  live app (§14): the reason quotes the walk's observation (`500 on /checkout`). `BLOCKED` without a
  reference, `BLOCKED (live: )` without a reason and `DROPPED` without a reason are rejected.
- **`Effect`:** `write` = anything that outlasts the browser session or reaches a person or a third
  party — an order, a payment, a new or changed account, any email, a subscription toggle, a review.
  `read` = navigation, search, filters, and state that dies with an anonymous session (a guest
  cart). A borderline case is `write`. A path that ends in a write is two scenarios: the `read` part
  up to the last step before the submit, and the `write` part.
- **`Data`** names a key (an account key, a test product), never a value.
- **Needs** (optional) — `- **Needs:** account:shopper · price-call`: the keys the scenario relies
  on, separated by ` · `, each matching `^[a-z0-9][a-z0-9:_-]*$` and listed once. A key is either a
  safe means an environment declares (`environments.<n>.means`) or a guard operation
  (`environments.<n>.guard.operations`). `catalog.mjs` checks only the grammar (a malformed or
  repeated key is a `<file>:<line>` error); whether a key is declared depends on the environment
  and is the selection's (§10). A catalog without the field stays valid; `--json` rows carry
  `needs: []`.
- **`Source`** — tokens separated by ` · `: a criterion id with its six-hex fingerprint as cited when
  the scenario was written, `E<n>-<m>.AC<k> [<fp>]` (qa-evidence-families.md §7c; an id without
  the fingerprint is rejected); a flow id `FL-<n>` or `FL-<n>.A<k>`; a tracker key
  `[A-Z][A-Z0-9]+-<n>` or `#<n>`, optional `[<fp>]`; the words `live` or `code` (an inventory).
  Flow ids are matched before tracker keys, so a tracker project literally called `FL` is not
  supported.
- **`Spec`:** `—` or `<repo-relative path> › <title>`, the title starting with the scenario id; an
  absolute path or a `..` segment is rejected.
- **Ids are never reused.** Never delete a `DROPPED` block — it keeps its id taken; a block that
  reuses the id of a `DROPPED` one is rejected, naming both places.
- **`Expected` is never translated copy** — it states observable behaviour, not UI strings in
  another language.

## 7. The spec header and the automation state

Every spec carries one header line per scenario, copying the `Source` it was written against:

```ts
// regression: CART-004 · source: E2-3.AC2 [a1b2c3] · FL-2.A4
```

The automation state is **computed, never stored** (there is no `Automation:` field):

- `missing` — `Spec: —`, or the spec file is absent.
- `stale` — the spec has no `// regression:` line for the id; its header cites other ids than the
  catalog `Source`; a cited criterion's **current** fingerprint differs from the header's; a cited
  criterion or its Task is withdrawn or no longer found; or the fingerprint cannot be computed
  (no current-format backlog, the §7c block or `bash` unavailable) — never `verified` on missing
  input. `automation_reason` says which.
- `verified` — header present and every cited criterion's current fingerprint equals the header's.

The current criterion is resolved by `resolveTask` of `.claude/lib/backlog-check.mjs` (an approved
spec in the Task's `Ref` wins over the Epic file — the resolver `/qa-verify` uses) and hashed by the
canonical §7c block of `qa-evidence-families.md`, run through `bash` (one implementation of the
hash). A tracker key is not readable offline: its fingerprint is compared catalog ↔ header. A
scenario citing only flows, `live` or `code` has nothing to go stale by: header present = `verified`.

**The `[reg Pn]` tag is outside the fingerprint** — §7c step 4b strips a leading tag, so tagging,
retagging or untagging a criterion changes no fingerprint: no spec goes `stale` and no QA record is
invalidated. Every other edit of the criterion text does.

## 8. Scripts and commands

```
node .claude/lib/regression/catalog.mjs [--root <dir>] [--config <path>] [--status | --json]
  exit 0 valid (or not adopted) · 1 validation errors · 2 usage / unreadable or invalid config
node .claude/lib/regression/catalog.mjs --backlog [--candidate <dir>] [--root <dir>]
node .claude/lib/regression/catalog.mjs --delta <rev|none> [--spec <file> [--key <KEY>] | --plan <file> [--planning]] [--root <dir>]
  exit 0 ok (or not adopted — no output at all) · 1 errors (an invalid catalog first) ·
  2 usage / invalid config / unknown <rev> / a catalog path outside the repository
node .claude/lib/regression/setup.mjs catalog  [--root <dir>] --areas CODE=Name,… [--path <dir>] [--smoke P0,…]
node .claude/lib/regression/setup.mjs baseline [--root <dir>] --fragment <json file, relative to --root>
node .claude/lib/regression/setup.mjs visual   [--root <dir>] --fragment <json file, relative to --root>
node .claude/lib/regression/setup.mjs check    [--root <dir>]
node .claude/lib/regression/setup.mjs env <name> [--root <dir>]
  exit 0 ok / nothing missing · 1 something missing / refused write · 2 usage / invalid config
node .claude/lib/regression/policy.mjs [--env <name>] [--mode smoke|full|visual] [--action compare|update] [--json] [--root <dir>]
  exit 0 ok (or not adopted) · 2 usage / config / invalid catalog / no target
node .claude/lib/regression/run.mjs run [smoke|full] [--env <name>] [--confirm <token>] [--root <dir>]
node .claude/lib/regression/run.mjs visual compare|update [--env <name>] [--confirm <token>] [--root <dir>]
  exit 0 GREEN · 1 RED · 2 usage / config / invalid catalog / baseline not established /
  visual not configured / widened tolerance · 3 refused (visual update: acceptance required) ·
  4 INCOMPLETE · 5 BLOCKED/ENV
node .claude/lib/regression/run.mjs visual accept --run <run id> --token <token> [--root <dir>]
  exit 0 written · 2 usage / config · 3 refused
node .claude/lib/regression/run.mjs status [--env <name>] [--json] [--root <dir>]
  exit 0
node .claude/lib/regression/run.mjs walk --routes <file> [--env <name>] [--confirm <token>] [--root <dir>]
  exit 0 COMPLETE · 2 usage / route list / no walk stub · 3 refused · 4 INCOMPLETE · 5 BLOCKED/ENV
node .claude/lib/regression/run.mjs verify <ID>=<spec>… [--env <name>] [--confirm <token>] [--heal <heal dir>] [--root <dir>]
  exit 0 every scenario verified · 1 some not verified · 2 usage / config · 3 refused (a candidate,
  retries, team clone, lock, not guard-integrated, confirmation) · 5 guard stop
node .claude/lib/regression/run.mjs probe <ID> --heal <heal dir> [--env <name>] [--confirm <token>] [--root <dir>]
  exit 0 recorded · 2 usage · 3 refused · 5 guard stop
node .claude/lib/regression/inventory.mjs stage [--root <dir>]
node .claude/lib/regression/inventory.mjs check-staged --routes <file> [--root <dir>]
node .claude/lib/regression/inventory.mjs check [--root <dir>]
node .claude/lib/regression/inventory.mjs apply --stage <dir> --walk <run dir> (--dry-run | --expect-proposal <digest>) [--root <dir>]
node .claude/lib/regression/inventory.mjs split [--root <dir>]
  exit 0 ok · 1 refused / gaps · 2 usage / config
node .claude/lib/regression/author.mjs select (<ID>… | --area <CODE[,CODE]> | --pending | --from-qa <file>) [--env <n>] [--json] [--root <dir>]
node .claude/lib/regression/author.mjs lint <spec> --id <ID> [--root <dir>]
node .claude/lib/regression/author.mjs draft <ID> --run <run dir> [--qa <ac_id>] [--root <dir>]
node .claude/lib/regression/author.mjs claim <ID> --spec <path> --verify <run dir> --critic <file> [--provenance <file>] [--root <dir>]
node .claude/lib/regression/author.mjs reject <ID> --run <run dir> [--root <dir>]
node .claude/lib/regression/author.mjs suggest --from-qa <file> [--root <dir>]
  exit 0 ok · 1 none eligible / violations / refused · 2 usage / config / no target (prints `environments:`)
node .claude/lib/regression/heal.mjs select (--run <run-id> | <spec>[ › <title>] | --refresh <ID>…) [--env <n>] [--root <dir>]
node .claude/lib/regression/heal.mjs start <ID> --env <n> [--from-run <run-id>] [--refresh] [--root <dir>]
node .claude/lib/regression/heal.mjs probe-key <ID> --run <heal dir> [--root <dir>]
node .claude/lib/regression/heal.mjs classify <ID> --run <heal dir> --probe <probe run dir> [--root <dir>]
node .claude/lib/regression/heal.mjs apply <ID> --run <heal dir> --verify <verify run dir> --critic <file> [--refresh] [--root <dir>]
node .claude/lib/regression/heal.mjs discard <ID> --run <heal dir> [--root <dir>]
  exit 0 ok · 1 refused / nothing eligible / a stop · 2 usage / config / no target (prints `environments:`) · 3 team clone
node .claude/lib/regression/weaken-check.mjs <before> <after> [--refresh] [--json]
  exit 0 ok · 1 weakened · 2 usage / unreadable file
node .claude/lib/regression/plan.mjs plan [<ID>…] [--area C[,C]] [--priority P0[,P1]] [--agents <n>] [--env <name>] [--json] [--root <dir>]
  exit 0 at least one pair (or not adopted) · 1 zero pairs · 2 usage / config / invalid catalog / unknown id / no target
node .claude/lib/regression/agents-gen.mjs write|check [--root <dir>]
  exit 0 written / in sync / not adopted (silent) · 1 missing, drifted or extra agent files · 2 usage / config
node .claude/lib/regression/explore.mjs start [<ID>…] [--area C] [--priority P] [--agents <n>] [--env <name>] [--confirm <token>] [--max-minutes <n>] [--root <dir>]
node .claude/lib/regression/explore.mjs assign --run <dir> --wave <w> [--root <dir>]
node .claude/lib/regression/explore.mjs result --run <dir> --spawn <id> --file <json> [--root <dir>]
node .claude/lib/regression/explore.mjs repro|finish --run <dir> [--root <dir>]
node .claude/lib/regression/explore.mjs report --run <dir> [--usage <spawn>=<tokens>:<ms>]… [--root <dir>]
node .claude/lib/regression/explore.mjs status [--root <dir>]
  exit 0 ok / COMPLETE · 1 nothing to explore / refused result / wave already assigned · 2 usage /
  config / invalid catalog / no target (prints `environments:`) · 3 refused (team clone, an open
  explore run, lock held, confirmation, agents drifted, @playwright/mcp missing or not pinned, run
  not open or stopped) · 4 INCOMPLETE · 5 BLOCKED/ENV
```

- `explore-browser.mjs --slot <k>` is the per-slot browser server Claude Code starts from a
  generated agent's inline `mcpServers` entry (§18); it is not a command for people.

- `walk.mjs` (the walk of one group, the route-list grammar) and `speclint.mjs` (the static spec
  scan shared with the run's pre-flight, and `lintSpec`) are libraries without a CLI.
- `catalog.mjs --status` also prints one `unobservable: <ID> — <clause> — <reason>` line per
  `// regression-unobservable:` line of a scenario's spec (`--json`: `unobservable` on the row).

- `policy.mjs` is a read-only dry run of the selection (§10): it prints the cases, the
  `not run — policy` reasons and, for production, the confirmation text — never a token.
- `run.mjs` is the deterministic run (§12); `/regression-tests` drives it and asks the two human
  questions (which environment, the production confirmation).
- `guard.mjs` is a library the runner config and the fixtures import (§11); it has no CLI.

- `catalog.mjs` validates (each error `<file>:<line>: <message>`); `--status` prints counts by
  `Status` × `Priority`, per priority planned / written / automated, the READY ids without a spec
  and the stale ids; `--json` prints the same numbers with every scenario row. Planned = `[reg Pn]`
  tags on the current, non-withdrawn criteria of the backlog's Tasks (`n/a` without a backlog) —
  the tag form and the critical-flow P0 rule are checked by `backlog-check.mjs`
  (`quality-tasks.md` → Regression);
  written = scenarios not `DROPPED`; automated = written scenarios whose state is `verified`.
- `catalog.mjs --backlog` cross-checks every scenario against the backlog (§16.5): `<file>:<line>:
  <ID>: unknown | withdrawn <token>[ — superseded by <id>]` errors, `.agents/backlog.md: <Task>:
  DONE with tagged criterion <id> and no scenario`, `warning:` lines for an old fingerprint; without
  a current-format backlog one `backlog cross-check: n/a — …` line. `--candidate <dir>` reads the
  backlog and the catalog files of `/update-backlog`'s candidate set instead, never writing the repo.
- `catalog.mjs --delta` compares the catalog with its base and a spec's or plan's tagged criteria
  (§16.1, §16.4): lines `added <ids>`, `changed <ID> (<labels>)`, `proof <ID> green <run_id>` |
  `proof <ID> deferred`,
  `delta: not evaluated — no base`; errors `uncovered <token> (<Pn>) — …`, `priority …`,
  `undeclared <ID>`, `<ID>: removed — …`, `Expected of <ID> …`, `Proof: scenario — …`.
- Both cross-checks print **nothing** and exit 0 when regression is not adopted, unlike the plain
  validator's `regression not adopted` line: they run inside other commands.
- `setup.mjs` is the only writer of `regression.json`: `catalog` never overwrites an existing file;
  `baseline` adds each absent section of `runner` / `environments` and never alters an existing
  key; `visual` adds an absent `visual` section the same way (baseline established first); `check` is static (never runs an adapter command, never reaches the network) and lists, one
  line per gap: config, catalog, the runner section and its files, environments and their hosts,
  the `test_data` program files (`<path> …` — an executable file — or `<interpreter> <script> …` with
  `node`, `bash`, `sh`, `python3`, `npx`), the `.mcp.json` pin.
- `/setup:regression` drives both stages and copies the templates of
  `.claude/templates/regression/` into the project's e2e directory, never over an existing file;
  `/setup:regression --check` runs only `setup.mjs check`.

## 9. Upgrade re-check

Exact pins the kit relies on — re-check them on an upgrade, never float them:

- `@playwright/mcp` in `.mcp.json` — an exact `@playwright/mcp@<x.y.z>`, never `@latest` or a range
  (`setup.mjs check` reports any other form).
- `@playwright/mcp` as an exact devDependency of the project (the explore browser server imports
  it, §18; `explore.mjs start` refuses a range) — re-check `createConnection`'s `contextGetter`
  parameter on every upgrade.

## 10. Environments and selection

Every `environments.<name>` entry carries a policy (`config.mjs` `envPolicy`); an absent key takes
the production-safe default:

| Key | Meaning | Default |
|---|---|---|
| `kind` | `test` \| `production` | `production` |
| `writes` | `refuse` \| `declared` \| `allowed` | `refuse` |
| `workers` | runner workers (positive integer) | `1` |
| `means` | the safe means the environment provides (`Needs` keys: `account:<key>`, `payment:sandbox`, …) | `[]` |
| `pacing` | `{action_delay_ms, requests_per_minute}` — `slowMo` and a request ceiling for the whole run (every worker shares it, `pace.json` in the run directory) enforced by delaying | `{0, 0}` (none) |
| `guard.hosts` | allowlist: exact hostnames or `*.domain` (subdomains only) | the environment's own host |
| `guard.header` | `{name, value}` added to every request the guard sends | none |
| `guard.operations.<name>` | a named request: `method`, `url` regex, optional `body` regex (matched against the **whole** payload), optional `cost` (> 0) and `backend_calls` (integer ≥ 1) | `{}` |
| `guard.rpc[]` | `{url, mutating}` — an RPC/GraphQL endpoint whose payload (body, or query string of a `GET`) can hide a write | `[]` |
| `guard.budget` | cost units per run; **required** on production when any operation has a `cost` | none |
| `guard.stop` | `statuses`, `watch_4xx` (url regexes), `challenge` (regexes on headers + body), `error_signals` (`{url, body}`) | `statuses: [403, 429]` |
| `consent` | `{strategy: decline \| accept \| none, cookies: [{name, value, domain, path?}]}` — cookies set before the first navigation (`path` defaults to `/`) | `decline`, no cookies (`consent: not applied` in the record) |
| `build_sha_url` | the endpoint the deployed build SHA is read from (`host: "qa-env"` falls back to `qa-env.json` `build_sha_url`) | none |
| `redact` | regexes (strings that compile) whose matches the inventory walk replaces with `‹redacted›` in every observation it persists, a sample route matching one is never committed (§14) | `[]` |

A `Needs` key may not be both a means and an operation name of one environment (config error).
`default_env` may name only a `kind: test` environment.

**Selection** (`policy.mjs`, for environment E and mode M). Candidates are `READY` scenarios with a
`Spec`; `smoke` keeps the priorities in `catalog.smoke`, `full` keeps all. For each candidate, in
order:

1. a `Needs` key not declared for E (neither a means nor a guard operation) → `not run — policy:
   <key> not declared for <E>`;
2. on production, a needed operation with a `cost` and no `backend_calls` → `not run — policy:
   <op> has no declared backend upper bound`;
3. `Effect: write` under `writes: refuse` → `not run — policy: writes refuse`;
4. `Effect: write` under `writes: declared` with no `Needs` → `not run — policy: no safe means named`;
5. otherwise selected: one case per runner project of its `Viewport` (`desktop` →
   `runner.devices.desktop`, `mobile` → `runner.devices.mobile`, `both` → both). A viewport with no
   project is `not run — no device` and makes the run `INCOMPLETE` (a config gap, not a policy).

A case is the triple **(scenario id, runner project, spec file)**. A `READY` scenario without a
spec, `BLOCKED` and `DROPPED` scenarios are counted in the summary, never run, never "not run —
policy". Policy-excluded scenarios are listed and never counted green. The plan carries the budget
(`ceiling`, each costed operation's `cost` / `backend_calls`, and the worst case of backend calls
`floor(budget × max over ops of (backend_calls / cost))` — an upper bound also for mixed
operations) and three digests: `config` (the raw `regression.json`), `catalog` (every catalog
file) and `plan` (environment, base URL, mode, both digests, the cases, the budget).

## 11. The request guard

`.claude/lib/regression/guard.mjs` is the one implementation; the copied runner config and
fixtures only wire it, so a guard fix reaches every project through sync. The fixtures install it in
**every browser context before its first navigation** — the test's `context`, any context a test
creates through `browser.newContext`, and Playwright's `request` fixture / `context.request` (which
context routing does not see). Service workers are blocked (they would bypass routing); the config
takes workers, the per-project selection `grep` and `slowMo` from the run manifest. A guarded
`request` call with `multipart` (or a `form` carrying files) is refused — the guard judges only the
bytes it sends; `fetch(request)` replays a captured request with its method, headers and body.

**Per hop.** The original request is hop 1, each redirect target the next, up to 10 hops (more →
abort, `redirect chain too long`). For each hop, **before it is sent**:

1. the run is already stopped → abort (`stopped`);
2. host not on the allowlist → abort (`foreign host`; on hop ≥ 2 `redirect to foreign host`);
3. production, mutating (a method other than `GET` / `HEAD` / `OPTIONS`, or a `guard.rpc` payload
   matching its `mutating` regex) and no named operation matches → abort (`unnamed mutating
   request` / `mutating RPC payload`); a 307/308 keeps the method and body and is judged as such,
   a 301/302/303 becomes a `GET` without a body;
4. production and a costed operation without `backend_calls` → abort **and stop** (`no backend
   upper bound`) — also when a read scenario reaches it indirectly;
5. a costed operation → reserve its cost in the run ledger (an owner lock shared by every worker);
   over the ceiling → abort **and stop** (`budget reached`);
6. wait for the request ceiling slot; **re-check the stop marker after the wait**; add the
   identifying header; send with redirects off. Headers are rebuilt per hop: an origin change drops
   `authorization`, `cookie` and `host`, a dropped body drops `content-type` / `content-length`.

The response is classified **before anything reaches the page**: a status in `guard.stop.statuses`
(403, 429), a watched 4xx, a challenge page or an error signal persists the stop and aborts the
request. A 3xx is the next hop; a final response is released to the page.

**Aborts vs stops.** An abort fails the **test** it happened in (the fixture throws after the test
when the ledger holds a `blocked` event for it — the case is `failed`, the run `RED`); a blocked
request outside any test makes the run `RED`. A **stop** ends the run as `BLOCKED/ENV`: every later
request is aborted, every later test fails fast, nothing is retried. A test or an adapter that
recognises an error state the guard cannot see calls `stopRun(reason)`.

**WebSockets.** On production every WebSocket is closed (fail-closed, logged `blocked`); a
Playwright without `context.routeWebSocket` stops the run (`websocket routing unavailable`) before
the first navigation — production is refused rather than run unguarded. On a test environment a
socket to a host off the allowlist is closed, one to an allowed host connects.

**Attestation.** The fixture writes one `installed` event per test (its test id, scenario id and
project) carrying the run's nonce; on production every executed case needs its own, else the run is
`BLOCKED/ENV` (`guard not attested for <id>/<project>`). Every account a test signs in needs a
`session` attestation from the adapter (regression-test-data.md), else `BLOCKED/ENV` (`session not
guard-attested for <account>`). On a test environment both are recorded warnings. A case skipped at
declaration (`test.skip()`) never runs its fixtures and needs no `installed` event; an adapter that
fails is logged `session-failed` by the fixture and fails its test (`RED`), not the attestation.

**Pre-flight (production).** Before the lock, the confirmation or any traffic, `run.mjs` refuses
(exit 3, `runner not guard-integrated — <file>: <reason>`) unless `runner.config` imports
`runnerOptions` from `.claude/lib/regression/guard.mjs`, every selected spec imports `test` from a
relative fixture module that imports `installGuard` from it, and none of those files sets
`extraHTTPHeaders` or `httpCredentials` (context defaults the guard's own redirect transport would
re-add on a cross-origin hop), and no selected spec or fixture module installs a route of its own
(`.route(`, `routeFromHAR`, `.routeWebSocket(` — a page route is matched before the guard's context
route, and its `continue()` would send the request unguarded), and `runner.config` sets
`testMatch: opts.testMatch` (Playwright loads every discovered file before it applies grep; without
the selected files an unclaimed draft beside them would load). On a test environment the same
finding is a warning for a run — a walk and a verify refuse it on both kinds (§14, §15).

**Migrating a #330 installation.** The copied config and fixtures are project code and never
synced: re-copy both templates (`/setup:regression` baseline, Step 2, fills `<guard-module-relative>`)
and drop any `--grep` from `runner.commands` — the manifest selects the cases. A config copied
before #332 lacks `testMatch: opts.testMatch`, and a fixtures file from before it signs in without
the case's test id (a verify of an account scenario then refuses: `fixture predates per-case
sessions`): re-copy both again.

**What it cannot see — stated limitations.**

- On production a redirected navigation is **collapsed**: the page receives the final response but
  keeps the first URL (logged `redirect-collapsed`). Assertions on a redirect target belong to a
  test environment, where the page gets a `302` to the verified final URL and the browser's
  follow-up `GET` is the one hop not routed (logged `followed-by-browser`, reserved again when
  costed).
- Server-to-server fan-out behind one browser request is invisible: declare `backend_calls` for an
  expensive operation (the confirmation states the worst case).
- A `200` with an error body is not a status: declare `error_signals`, or call `stopRun`.
- A load balancer serving mixed builds can make a run straddle two builds; pin the environment.
- The pre-flight is a static text check of the selected specs and their fixture module: a route
  installed through a helper module they import, or through a computed call (`page[name](…)`), is
  not seen — and such a route takes precedence over the guard. Keep request mocking out of
  production scenarios.
- The walk reads a collapsed redirect's final hop from the ledger: every guarded navigation records
  a `navigation` event (`url`, `final` reduced to origin + path, `status`, `hops`, `test`), and
  `redirect-collapsed` carries the same `final`. A page that leaves that URL by itself after load
  (an SPA guard's `history.pushState`) makes no request and no event: the walk then takes the
  page's own URL, so such a route is `redirected`, never `ok`.
- Every guarded response ≥ 500 records a `server-error` event (`url` reduced, `status`, `test`); it
  is evidence for heal, not a stop.

## 12. The run

`/regression-tests` drives `run.mjs`. The order of one `run`:

1. **Refusals:** not adopted, config errors, no `runner` / `environments` (baseline not established),
   an invalid catalog → exit 2; a team clone (`.agents/team/team.json` or `session.json`) → exit 3.
2. **Target:** `--env`, else `default_env`, else the only environment when it is `kind: test`;
   otherwise exit 2 listing the names — `/regression-tests` asks which one. Production is never
   reached without naming it.
3. **Production:** the pre-flight (§11), then the **two-phase confirmation** — phase 1 prints the
   confirmation text (environment and host, config and catalog digests, mode, case and scenario
   counts, the `not run — policy` count, budget and worst case, workers, pacing, consent) and a
   single-use 128-bit token bound to the plan digest, valid 10 minutes, stored per machine at
   `.agents/regression/runs/.confirm/<env>.<lane>.json` (`<lane>`: `run`, `walk` or `verify`), and exits 3; phase 2 is `--confirm <token>`,
   accepted once and only for the same plan. A changed config or catalog invalidates it. **No flag
   and no config key skips it** (unknown flags are usage errors).
4. **Locks:** `env-<sha256(base URL)[:16]>` (one run per environment on this machine), then
   `checkout-<sha256(realpath of the repo)[:16]>` (one run per checkout — every environment writes
   the same `runner.report`), under `${REGRESSION_LOCK_DIR:-~/.agent-ops/locks/regression}`. Each
   holds an owner (pid, the runner's process group, run id); a lock is reclaimed only when both are
   gone (with a printed line), never by age; a live one refuses (exit 3, naming the pid and run id).
   Released after the runner's process group ended and the report was read, on every exit path;
   SIGINT/SIGTERM are forwarded to the runner's group. One run per environment across machines
   stays a rule, not a lock.
5. **Run:** the build SHA is read, a new run directory `.agents/regression/runs/<env>-<UTC
   yyyymmddThhmmssZ>-<4 hex>/` gets `manifest.json` (the selection, the guard policy, pacing,
   consent, a nonce), the stale report is deleted, the configured command runs in its own process
   group with `REGRESSION_RUN`, `REGRESSION_ENV`, `REGRESSION_ENV_KIND`, `REGRESSION_BASE_URL`; the
   build SHA is read again. Zero selected cases skip the runner (`RED`, `zero executed cases`).
   With `visual` configured, `run full` runs the visual compare pass (§13) after the functional one
   — unless that pass stopped or was interrupted — inside the same locks and directory, and the
   closing build read follows the visual pass. Every run with `visual` configured first refuses
   overlapping baselines (§13) and digests the baselines tree at every runner boundary.
6. **Verdict** from the report and `guard.jsonl` only, by precedence **BLOCKED/ENV > RED >
   INCOMPLETE > GREEN**:
   - `BLOCKED/ENV` — a guard stop; on production a missing case or session attestation.
   - `RED` — a failed case (a case with a guard-aborted request included); a required case missing
     from a completed run; a case whose title has no catalog scenario id; a case outside the
     selection (another id, a `BLOCKED`/`DROPPED` scenario, or the right id from another spec
     file); a blocked request outside a test; zero executed cases.
   - `INCOMPLETE` — a skipped, flaky, duplicated or interrupted required case; an expected status
     other than `passed` or an unknown result status; a case missing because the run was
     interrupted; a missing, unparseable or invalid report; report-level `errors`; a runner exit
     other than 0 while nothing failed; a viewport with no device; no build SHA, or a build that
     changed during the run.
   - `GREEN` — runner exit 0, a valid report with no report-level errors, an actual `passed` result
     for every required case, the build SHA known and unchanged, no stop.
7. **Record** `record.json` (schema 2): `run_id, env, kind, base_url, mode, started_at, ended_at,
   head_sha` (informational for the verdict, read by the proof check of §16.4) `, build_sha,
   build_sha_after, build_sha_source, runner_exit, report_errors, digests, evidence, devices,
   command, versions{node, runner}, confirmed, cases[{id, project, result, duration_ms}], orphans,
   outside_selection, not_run_policy, no_device, guard{attested, blocked, budget, stop}, counts,
   visual, verdict, reasons, exit` — `visual` is the §13 block,
   `null` when the lane did not run (`run smoke`), `{integrity: [...]}` when it did not run but
   the baselines changed. `evidence` = `{runner_config_sha256, scenarios: {<ID>: {spec,
   spec_sha256, inputs_sha256, block_sha256}}}`: the `evidenceKey` of each run scenario over its
   `lintSpec` closure (spec, relative helpers, fixtures module) and block — the key verify and claim
   use — taken before the functional pass and kept only when unchanged after it; a scenario whose
   lint fails, or with a case that never installed the guard or lacks its account session, gets no
   key; never part of the verdict (a visual run records `scenarios: {}`). The file is published
   atomically (`record.json.tmp`, then a rename). No model output and no runner free
   text: statuses, ids, titles, durations, digests, SHAs, URLs reduced to origin + path.
   `.agents/regression/runs/` is **per machine** and ignores itself (its `.gitignore` holds `*`);
   it is never committed and never synced.
8. A `RED` run prints `next: /regression-tests heal --run <run-id>` and never starts it.

Exit codes: `0` GREEN · `1` RED · `2` usage / config / invalid catalog / baseline not established ·
`3` refused (team clone, lock held, not guard-integrated, confirmation required or invalid) · `4`
INCOMPLETE · `5` BLOCKED/ENV. `status` prints the newest record per environment and mode
(`smoke`, `full`, `visual` — `env mode verdict build_sha ended_at run_id`, or `<env> no run recorded
on this machine`), exit 0: a green visual record never hides a red full run.
Only `record.json` counts: a walk writes `walk.json` and a verify `verify.json`, so neither shows as a run.

## 13. The visual lane

Screenshots of configured routes and, on a `kind: test` environment, Storybook stories, compared
against **that environment's own accepted baselines** under the renderer that produced them.
Comparison across environments is not claimed. Recipe: `.claude/skills/regression/references/visual.md`.

**Sources.** One interface (`visual.mjs` `SOURCES`, `enumerate(ctx)` → `{state, targets, skipped,
index_digest}`): `routes` (the `visual.routes`, expanded by `policy.mjs` `visualPlan` — the confirmed
production cases are exactly the manifest's) and `storybook` (`<url>/index.json` read through
`guardedFetch`; v4+ `entries` or v3 `stories`; stories only; `exclude_tags` dropped; ids outside
`[a-z0-9-]` skipped). An unreachable or unknown index, or zero eligible stories, is a `failed`
source: no targets, and its baselines are never orphans or removals. Targets are `route:<id>` /
`story:<id>`, the image `<source>--<id>.png`, rendered on every runner project of their devices; a
device without a runner project is `not run — no device` and keeps its baselines.

**Layout.** `<baselines>/<env>/<project>/<file>` plus `<baselines>/<env>/index.json` (schema 1:
`tolerance`, `renderers{project: fingerprint}`, `images{"<project>/<file>": {sha256, run_id,
build_sha, stability, masked_ratio, renderer}}`). Per pass the run directory holds
`visual/<pass>/{manifest.json, output/}` plus `expected/` (compare — a **copy** of the baselines)
or the shared `visual/capture/candidates/` (capture, stability); evidence `visual.jsonl`; offer
`visual/offer.json`. The visual config collects exactly the configured spec; the manifest owns the
update mode (`all` on capture only, else `none`), repeats, output directory, snapshot path,
workers and retries — the config refuses those flags in `visual.command`.

**Evidence.** The worker (`visual-spec.mjs` `renderTarget`) writes one renderer line per worker and
project and exactly one outcome line per target × project × repeat: `{pass, id, project, file,
repeat, retry, test, outcome, diff_pixels, masked_ratio, reason, diff}`, `outcome` ∈ `same |
differs | missing | captured | error`. `differs` needs comparison evidence in the matcher's
diagnostic block (pixel count or size mismatch); any other matcher failure, a non-2xx navigation, a
story not ready / showing its error / rendering nothing, a mask over `max_mask_ratio` (the union of
the masked boxes) and an unstable render are `error`. The classifier joins every outcome to the
report entry and to the guard `installed` event **of the same pass** by test id.

**Verdict, in this order, under both policies first:** the §12 guard verdict over every pass — a
stop or, on production, a missing attestation → `BLOCKED/ENV`; a guard-aborted request in a visual
test or a blocked request outside a test → `RED`. Then the policy: differences (`differs`,
`missing`, `orphan`) → a `warning:` under `warn`, `RED` under `block`; an incomplete pass (errors,
`not-comparable`, no outcome, a failed source, a missing report, a non-zero runner exit with no
difference, a test-environment attestation gap) → a warning under `warn`, `INCOMPLETE` under
`block`. **Integrity reasons are `INCOMPLETE` under both:** a baseline whose sha256 differs from the
index (that target is an `error`, never `differs`), a PNG not in the index, an index key outside
the tree, a symlink, an interrupted accept, `baselines changed during the run (<pass>)`. A
standalone `visual compare` that compared nothing is `INCOMPLETE`; a build unknown or changed is
`INCOMPLETE`.

**Renderer.** A fingerprint per project: browser and version, Playwright, platform, OS major, arch,
a digest of the OS font listing, `host | container`. An image whose stored renderer differs from
this run's is `not-comparable`. Each project prints `visual portability: <project>: <baselines'
renderer> — this run same | differs in <fields>`.

**Disjointness.** Before any token, lock, report deletion or runner: the baselines (resolved,
nearest existing ancestor) must not overlap `runner.report`, `visual.report`, the functional
Playwright `outputDir` (the `test-results` defaults beside the config and the nearest
`package.json`, any literal `outputDir`; `runnerOptions(…).outputDir` or a variable bound to
`runnerOptions(…)` in the same file is the run directory; any other non-literal is refused) or the
runs directory —
else exit 3. The tolerance may never be wider than the accepted index's (or the defaults): exit 2.

**Update, offer, accept.** `visual update` runs a capture pass (`updateSnapshots: all` into the
candidates) and a stability pass (three read-only comparisons against the candidates, zero
retries). A candidate is offered only when it was captured, passed and attested, the three repeats
were each `same`, passed and attested, its bytes did not change after capture, the build was read
known and unchanged before and after, the guard found nothing, no integrity reason exists and —
for a story — the Storybook `build_sha_url` read the same build before and after. The offer
(`new | changed | unchanged | remove | unstable | error`) is printed line by line with a single-use
token (`acceptance-required:`, 30 minutes, `.agents/regression/runs/.confirm/visual-<env>.json`)
bound to the run, the offered index, the candidate hashes and the baselines tree; exit 3.
`visual accept --run <id> --token <t>` takes the checkout lock, recomputes the digest, stages the
next tree beside `<env>` (`.<env>.staging-<run>`), verifies it byte by byte, then swaps by two
renames (`<env>` → `.<env>.previous-<run>`, staging → `<env>`). It sends no request and renders
nothing. An interruption leaves a sibling the next run reports with its recovery.

**The human gate.** `/regression-tests` passes the token to `visual accept` only after an `Accept
baselines` answer in the same turn — conversational, like the production confirmation. The writer
cannot prove a human answered; what holds is: compare reads a copy, only `visual accept` writes
under `visual.baselines` and only with a token `visual update` issued, the tree is digested at
every runner boundary, and the index's sha256 per file turns a hand-copied PNG into an integrity
reason. No command widens a tolerance: a human edits `index.json` in a reviewed commit.

## 14. Inventory of an existing app

`/setup:regression --inventory` gives an app that already runs its first catalog. Models read code
and observations and write text; scripts touch the environment and the catalog. Nothing commits.

**The route list.** `.agents/regression/routes.json` (committed): `{schema: 1, routes: [{route,
source, sample?, match?, account?, submit?, scenarios?, exclusion?}]}` — `route` a unique key,
`source` the code that defines it (`file:line`), `sample` a path starting `/` (no query once
committed), `match` a regex for a parametric route, `account` a test-data account key, `submit[]`
`{form, action, method: 'GET', inputs: {name: value}}` (any other method: `only GET forms may be
allow-listed`). A committed entry has `scenarios[]` (ids) and/or a non-empty `exclusion`;
`inventory.mjs check` reports `route <r>: no scenario and no exclusion` and unknown or DROPPED ids.

**Staging.** `inventory.mjs stage` creates `.agents/regression/runs/inventory-<UTC>-<hex>/` (per
machine). It holds `routes.staged.json` (the staged list: no `scenarios`, no `exclusion`;
`check-staged` validates it), then `proposal.md` (the new blocks) and `proposal.json`
(`{routes: {<route>: {scenarios, exclusion?}}, sources: {<id>: {code, covered_by, submit}}}`).

**The walk** (`run.mjs walk --routes <staged file>`): the same refusals, target, policy, locks and
production confirmation as a run (the confirmation also names the routes, the groups and every
submit entry), with the pre-flight **strict on both kinds**. Desktop only. One test per group
`WALK<k> — <account | anonymous>` in the stub `<spec_dir>/_walk.spec.ts`
(`walk.spec.ts.template`): the anonymous group walks the routes without an `account`, each account
group its own; a group whose `account:<key>` is not a declared means is excluded by policy and its
routes are `not-walked`. Per route (static routes first, then parametric ones, whose sample is the
first same-host link path seen earlier that matches): status, final route, title, h1–h3, the ARIA
snapshot (capped, text-entry values removed), same-host link paths (capped), form shapes (control
names and types, never a value). Route identity is pathname + fragment; on production the final
route comes from this visit's `navigation` event (§11). Outcomes: `ok`, `failed` (status ≥ 400, a
navigation error, a guard block → `guard: <reason>`), `redirected` (`redirected to <path>`),
`unverified` (production without a final hop), `no-sample`, `not-walked` (the run stopped). An
allow-listed form of an `ok` route is submitted only when the deployed form matches its entry
exactly — name, GET, action on the base origin, and the complete entry list (hidden and prefilled
controls included) equal to the entry's inputs — and then by a native GET navigation the walk
builds itself, never `requestSubmit()`; a differing form is `skipped — form differs`. Every
persisted text is sanitized: no query string, no fragment in free text, no match of the
environment's `redact` patterns. The walk writes `walk/<key>.json` per group (`done: false` first),
`walk/observations.json` (one entry per route and group) and `walk.json` (`schema, run_id, env,
kind, base_url, routes_file, routes_digest, redacted_samples, groups, excluded, guard, verdict,
reasons`): `COMPLETE` (exit 0), `INCOMPLETE` (4 — a group not done, a route or a case missing, an
orphan, report errors, a block outside a test) or `BLOCKED/ENV` (5 — a guard stop, a missing case
or session attestation).

**Apply** (`inventory.mjs apply`) — under the checkout lock a run takes, every read and write in one
lock lifetime: the proposal's digest (sha256 of `proposal.md`, NUL, `proposal.json`) must equal
`--expect-proposal` (only a digest a critic round reviewed is published; `--dry-run` prints it);
the walk must be `COMPLETE`, run on exactly the staged bytes (`routes_digest`) and complete per
group. The best outcome of each route over its groups decides every id mapped to it — new,
existing or retained from `routes.json`: `failed` → only `BLOCKED (live: …)` citing `live`;
`ok` → a new block cites `live` (READY or BLOCKED) or `code` — a criterion-only new block is
refused — while an existing catalog id mapped to an `ok` route stays accepted whatever its
`Source` (gaps mode maps a route to the scenario that already covers it); anything else → `code`
only (cited, and never `live`). A block describing a submit path follows its submit's outcome. New blocks: a configured
area, `Spec: —`, never a rewrite of an existing block (byte-identical text is
`skipped: <id> (already applied)`, a DROPPED id is never reused), every new block reachable from a route. The merged catalog is validated before any
rename; `routes.json` is written last. A sample that needed redaction is never committed. A
re-apply of the same proposal changes nothing.

**The critic and the split.** `@start-critic` grades the proposal against
`.claude/skills/regression/catalog-rubric.md`, at most two rounds, no human gate; the open findings
of round 2 and every `C9` finding make up the suspicious list the report names (read once).
`inventory.mjs split` proposes 1–3 `[regression:baseline]` Tasks: N = READY scenarios whose `Spec`
is `—`, k = min(3, ceil(N / 30), areas with N > 0), areas assigned whole, largest first, each part
with its `/regression-tests author --area <codes>` line.

## 15. The author lane

`/regression-tests author (<ID>… | --area <CODE> | --pending | --from-qa <file>)` — procedure:
`.claude/skills/regression/references/author.md`; spec rules: `references/spec-rules.md`.

- **Select** (`author.mjs select`) refuses a scenario that is not READY, already has a `Spec`, is
  excluded by the environment's policy (a `write` under `writes: refuse`, a need not declared), has
  a viewport without a device project, or whose target file `<spec_dir>/<area>/<id>.spec.ts`
  exists. `draft` creates the target exclusively and registers it in `<run>/drafts.json`.
- **Lint** (`author.mjs lint`, `speclint.mjs` `lintSpec`): one `test(` titled `<ID> — `, the header
  equal to the catalog `Source`, `@regression` (`@smoke` exactly for a smoke priority), `test` from
  the relative fixtures module, the account from `Needs`, no non-relative import, no network or
  process access, no fixed wait, no CSS or XPath locator, no skip marker, no own route, no
  retries — over the spec and the transitive closure of its relative imports (the fixtures module
  exempt from the network rules). The closure is the candidate's executable surface.
- **Verify** (`run.mjs verify ID=spec…`): the run's refusals and confirmation (one token covers the
  verify's three passes), the pre-flight strict on both kinds, and refusals before the runner
  starts — a candidate's lint, `retries` other than a literal `0` anywhere in `runner.config` or
  `--retries` in `commands.full`, an account in `Data` that `Needs` lacks. Three passes of
  `commands.full`, each with its own nonce and manifest, the selection narrowed to the scenarios
  still qualifying. A case qualifies in a pass only with a `passed` result at its first attempt
  (`retry 0`), its own guard attestation and — for an account scenario — a `session-start` and a
  `session` event carrying its test id. A pass with report errors, an invalid report, a signal, an
  orphan or outside-selection entry, a block outside a test or an unexplained runner exit
  disqualifies every case of it; exit 1 with an identified failed case is explained, so a passing
  sibling goes on. `verify.json`: the passes, and per scenario `spec_sha256`, `inputs_sha256`
  (the lint closure), `block_sha256` (its catalog text), `projects`, `qualified`, `passes_ok`,
  `reason`, `context` (the failed results' attachments, copied to `<run dir>/context-<n>/` before the
  next pass's runner cleans its output); `guard` aggregates every pass's nonce.
- **The critic** (`@regression-critic`): per `Expected` clause the assertion that would fail if the
  clause were false, or an accepted `// regression-unobservable:` line; at most two rounds, each
  re-verified, at most four verify rounds in total. `--from-qa` adds the provenance pass
  (`MODE=provenance`): every interaction of the spec maps to a recorded QA step.
- **Claim** (`author.mjs claim`, under the checkout lock): the verify record names this spec, is
  qualified with `passes_ok [1, 2, 3]` over three passes with distinct nonces and a single passed
  attempt on each of the scenario's projects; the three digests equal the current files; the lint
  is clean; the critic verdict — and for a `--from-qa` draft (the newest registration of the spec
  that no reject has closed carries `qa`) the provenance verdict — is `pass` on the same three
  digests. Then the block's `Spec: —` becomes `<spec> › <title>`, only inside that block's span,
  and the catalog is re-validated before the rename.
- **Reject** (`author.mjs reject`, under the lock): moves a registered, unclaimed draft into
  `<run>/rejected/` — on every exit, `Cancel` at a confirmation included; a claimed draft is never
  moved. It closes the draft's `drafts.json` registration (`rejected_at`); a repeated reject prints
  `already rejected`.
- **`--from-qa`** joins a `/qa-verify` working file's record (`qa-evidence-families.md` §7b) onto
  the catalog: a criterion token with the same fingerprint as a fresh `PASS` row whose matrix row
  carries a recorded sequence (`driver: script` + an existing script, `driver: mcp` + an existing
  `.mcp.md` log, or a `qa-runtime-ui` row) → eligible; a `FAIL` row → `not promoted:`; a carried
  `PASS` → `skipped:`; a scenario citing only the ticket joins only when exactly one such row
  exists, else `ambiguous:`. `/qa-verify` prints `author.mjs suggest --from-qa`'s line.
- **Unobservable.** A clause a browser cannot observe is written
  `// regression-unobservable: <ID> · <clause> — <reason>` in the spec; `catalog.mjs --status`
  lists it.

## 16. Delivery — scenarios with every Task

Every step below applies **only when `.claude/regression.json` exists**. Without it no command
prints a line of this, writes a section, asks a question or runs a check — the scripts print nothing
and exit 0, and every command pointer says "otherwise skip it". The commands carry one guarded
pointer each; the rules live here. Every mechanical decision is a `catalog.mjs` result (§8): the
model never hashes, diffs or matches tokens by hand.

**The base.** Resolved once per Task, by the `/check-implementation` 1c chain: the team's
`team.json` `base_sha`, else the merge-base of the branch's **line** (`branch-model.sh line
<branch>` → … → `main`), never a bare trunk ref. No resolvable base → `none`. `/brainstorm` records
it in the spec section; the plan and the gate reuse it (the gate re-resolves the merge-base with the
line, §16.4).

**The token.** A tagged criterion is cited by `E<n>-<m>.AC<k> [<fp>]` (a backlog id) or `<KEY> [<fp>]`
(an unnumbered or plan-local `AC-n` criterion; `KEY` a tracker key — `--key`, or `key <KEY>` on the
plan's `**Scenarios:**` line). `fp` is the §7c fingerprint of the criterion — the bullet plus its
continuation lines, nested `Proof:` lines excluded — so the spec, the plan, the backlog and the
automation state hash the same text. A scenario covers a criterion only by citing that exact token.

### 16.1 /brainstorm

New Step 5.5, after the spec draft:

- **Citation first.** A topic with neither a backlog Task id nor a ticket key has no `Source` token
  (§6): its criteria are not tagged, the section reads `none — no criterion id or ticket key to
  cite`, and its criteria take their proofs as without regression ([executable-proof.md](executable-proof.md)).
- **Tag** the criteria the topic owns: a backlog Task's current criteria carry their tags already;
  criteria the spec adds, and every criterion of a ticket-file or tracker topic, are tagged per
  `quality-tasks.md` → Regression (browser-observable → `[reg Pn]`).
- **Check.** Resolve the base and run `node .claude/lib/regression/catalog.mjs --delta <base> --spec
  <spec> [--key <KEY>]`. For every `uncovered <token>` line write one or more blocks (§6) into the
  area file of `catalog.path` (created when absent, named by the id's area): `Expected` from the
  approved criterion text, never from the code; `Priority` = the highest tag it covers; `Status:
  READY` (`BLOCKED (<ref>)` when the path needs another unbuilt Task); the token verbatim in `Source`;
  `Spec: —`. An existing scenario on the same path is re-pointed or extended instead of duplicated;
  a `priority` error is fixed in the covering block. Write only under the validated `catalog.path`
  (the script refuses a path outside the repository before anything is written).
- **`Expected` of a block that exists on the base** — show id, old and new text and the criterion
  that drives it with `AskUserQuestion`; write it only on a yes, recorded with the digest `<d>` (the
  first 12 hex of the sha256 of the whitespace-normalised text shown). Any later edit of that text
  needs a fresh yes. A no leaves the block as on the base, records `<ID> — Expected change declined`
  and moves the mismatch to `## Open Questions` — the gate keeps blocking until the design changes.
  With base `none` no `Expected` of an existing block is edited: stop and say why. A block added on
  this branch is edited freely. In team mode the question reaches the TeamLead, who escalates it
  (§16.6).
- **Loop** until the script reports no `uncovered`, `priority` or other error. The spec then gets
  `## Regression scenarios` after `## Acceptance Criteria`:

  ```markdown
  ## Regression scenarios

  - base: <sha> (<line>)
  - added: CART-004, CART-005
  - changed: CART-001 (Expected, Steps) — Expected <d> approved by <who>
  - files: .agents/regression/scenarios/cart.md
  - key: <KEY>
  ```

  or the single line `none — <reason>` (no tagged criterion; or no criterion id and no ticket key).
- **Step 9** re-runs the check after the cross-model review — an auto-applied criterion edit changes
  a fingerprint — and re-points the blocks before approval.
- **HARD-GATE.** The catalog blocks are design output like the spec: the only file `/brainstorm`
  writes outside `.agents/specs/`.

### 16.2 /plan-feature and /quick-change

- **A fifth proof form:** `Proof: scenario — <ID>`, valid only with regression adopted. A tagged
  criterion carries at least one; the block must cite the token of the criterion it is nested under.
  The spec of the scenario is written later, against the deployed build, by `/regression-tests
  author` — the plan writes no spec and starts no app. A tagged behaviour criterion
  also carries an entry-point `Proof: test` ([executable-proof.md](executable-proof.md)); the test
  decides its ledger row.
- **The plan header** gets, under `**Tasks:**`, the declaration copied from the spec section plus any
  block a plan task adds:

  `**Scenarios:** added <ID>, … | — · changed <ID>[ (Expected <d>)], … | —[ · key <KEY>]`

  `(Expected <d>)` carries the digest the spec section recorded for that id; `key` is required when a
  tagged criterion has no backlog id. Absent when the plan family has no tagged criterion and changes
  no block.
- **One `UPDATE <catalog file>` task per catalog file** holding a declared id — IMPLEMENT: keep the
  blocks as the spec wrote them, bring `Steps` in line with the flow as built, never touch `Expected`,
  `Source` or `Priority` (a needed change is a material decision); EXPECT: `contains — <file> :: ###
  <ID> — ` per id; VALIDATE: `node .claude/lib/regression/catalog.mjs --delta <base> --plan <plan>`
  (the base sha from the spec section, literal).
- **Step 5.1f.** Finding 1 accepts the fifth form only when adopted; finding 6: `catalog.mjs --delta
  <base> --plan <plan> --planning` exits non-zero — a `Proof: scenario` id neither in the catalog
  nor added by a catalog task (`--planning` accepts an id whose `### UPDATE|CREATE <catalog file>`
  task EXPECTs `### <ID> — ` and names the criterion's token in its IMPLEMENT), a proof not bound to
  its criterion, a tagged criterion of the source spec missing from every plan with that source
  spec. Same 🟠 severity.
- **Executor.** A plan with a catalog task edits a path under `.agents/`: it is delivered by the
  Claude executor — `/execute codex` refuses any task path under `.agents/` — and the plan says so
  in its `## NOTES`.
- **`/quick-change`.** Phase 1 adds `Scenario: <ID> (READY) — <how the change touches its path>` for
  every READY scenario whose path the change touches (read from the catalog files), or `Scenario: no
  scenario path touched`. A change that would alter an existing scenario's `Expected` is a Phase 0
  hit — a human decision, routed to `/brainstorm`. A team quick planner puts the line under the plan's
  `## NOTES`.

### 16.3 /execute

No regression spec is written and no app is started by the session during delivery: the catalog
change is the deliverable, a `Proof: scenario` criterion stays `deferred` until a run, and §2.5's
browser fallback does not run for it; the entry-point test proofs run in the project's test runner,
which starts its own app (executable-proof.md §3).

### 16.4 /gates:verify-implementation

- **Regression catalog** (a §6 concrete check): `node .claude/lib/regression/catalog.mjs --delta
  <CBASE> --plan <plan>`. `CBASE` = `git merge-base HEAD origin/<line>`, `<line>` named in the
  source spec's `base: <sha> (<line>)` entry and resolved **now** — a merge of the line into the
  branch moves the attribution base, so the line's own catalog changes are not this Task's; else the
  gate's `BASE` (quick plans, specs without the entry). The recorded `<sha>` is the approval
  provenance only: a base block's `Expected` edit is checked against the spec-recorded digest
  whatever `<rev>` is. Diff-only mode: `--delta <BASE>` alone (validity and removals). No base →
  `--delta none`: validity, coverage and proof binding still block, and the report adds
  `delta: not evaluated — no base` — never a pass for the historical checks. Exit 1 → each error line is a High
  finding (→ `BLOCK`); exit 2 → `BLOCK` (config). Report line `Regression catalog: ok | <n> findings`.
- **What blocks**, by the script: an invalid catalog; a tagged criterion of the Task with no
  non-`DROPPED` scenario citing its current token; a covering scenario whose `Priority` is below the
  highest tag it covers (the source spec's tag counts); a `Proof: scenario` id absent or not citing
  its criterion; a tagged criterion of the source spec missing from every plan with that source spec;
  a catalog diff (`added` ∪ `changed`) unequal to the plan family's `**Scenarios:**` declarations
  (the family: plans with the same source spec that this branch added or changed since the base);
  a removed id; an `Expected` change without the spec-recorded yes or not matching its digest.
- **Ledger.** A `Proof: scenario — <ID>` proof is `met` with evidence `green run <run_id>` only on
  `catalog.mjs`'s `proof <ID> green <run_id>` line; otherwise `proof <ID> deferred` and the row stays
  `deferred` with evidence `deferred — <ID>`. The line is information: it never changes the exit.
  Beside an entry-point `test` proof on the same criterion, the scenario's status is evidence only:
  the test decides the row and the scenario's proof is left out of the weakest-verdict rule
  (verify-implementation §6 → Scenario beside a test).
  An id with an unbound use in the plan (no such scenario, a missing citation, a block only planned)
  is never green. The **deciding record** is the newest `record.json` (by `ended_at`) under
  `.agents/regression/runs/` whose `cases` hold the id; any `record.json` that does not parse, or has
  no `cases` array or parseable `ended_at`, defers every id (a later run of the scenario cannot be
  excluded). It proves the scenario when **every** condition holds:
  - verdict `GREEN`; `digests.catalog` and `digests.config` equal the current catalog files and
    `regression.json`; `evidence.runner_config_sha256` non-null and equal to `runner.config` now;
  - `evidence.scenarios[<ID>]` equals the scenario's key now (spec path, spec, `lintSpec` closure,
    block — §12 item 7), the lint is clean now, the automation state is `verified` and the spec has
    no `// regression-unobservable:` line for the id;
  - a `passed` case for every device project of the scenario's `Viewport`, the projects pairwise
    distinct (two devices on one project prove one run);
  - `build_sha` and `head_sha` are SHA-shaped (`^[0-9a-f]{7,40}$`), resolve to commits, and
    `git diff --name-only --no-renames <sha> HEAD` lists only **exempt** files; every **bound** file
    that is not exempt is tracked and identical in the build, in `HEAD` and on disk; every uncommitted
    path (staged, unstaged, untracked — ignored excluded) is exempt, `runner.report` or the visual
    report.
  **Bound** files: the catalog files, `regression.json`, `runner.config` and the closure of every
  scenario of the deciding record whose recorded key still equals its current key (specs authored
  and run together bind each other's files). **Exempt** files: the catalog files, `regression.json`,
  `runner.config`, the bound closure files under `runner.spec_dir`, each bound scenario's fixtures
  module and every path under `.agents/` (the workflow layer, never application code) — a closure
  file anywhere else (a relative import into application code) must match the build and the tree.
  Records are per machine (§12 item 7): a team clone or a fresh machine has none, so its rows stay
  `deferred`. A scenario added with the Task has no green record at the Task's own gate (its spec is
  authored after the deploy, §16.3); its row reads `met` at a gate re-run on the delivery branch once
  that branch's build is deployed and the spec authored and run.
- **Existing tests.** Files under `runner.spec_dir` — the current config's and the one at `BASE`,
  renames followed — that exist at `BASE` are in scope; a removed or loosened assertion, or an added
  `skip` / `fixme` / `fail` marker, there is **High in both modes, with no plan-task exemption**:
  specs change only through `/regression-tests author | heal` behind their never-weaken check (§3).
- `allowed-tools` carries `Bash(node .claude/lib/regression/catalog.mjs:*)`.

### 16.5 /check-backlog and /update-backlog

- **`/check-backlog`** step 1 also runs `node .claude/lib/regression/catalog.mjs --backlog`: errors
  stop like checker errors, `warning:` lines go to the critic as known context.
- **`/update-backlog`** Phase 5 / 7 — the impact preview lists, for every Task it withdraws, splits or
  merges, the scenarios citing it (`catalog.mjs --json` rows by `Source` Task id) and the edit each
  takes, **per `Source` token**: a token of a withdrawn criterion with no successor is removed from a
  block that keeps another live token; a superseded / split / merged one is re-pointed to the
  successor criterion with its current fingerprint (`Expected` unchanged; a meaning change is the
  reviewed intent's, shown in the preview); a block whose **last** live token is retired becomes
  `Status: DROPPED (D-n)` and **keeps** that token as history (a `Source` is never empty). The
  preview states, for every other Task the block still cites, that its coverage is kept.
- **Inside the candidate transaction.** Phase 2 hashes every catalog file of `catalog.path`; Phase 6
  writes a full copy of each catalog file the run edits to `.agents/.pending-update/regression/<file>`,
  validates the set with `catalog.mjs --backlog --candidate <dir>` (`<dir>` =
  `.agents/.pending-update`) next to the backlog checker — an error goes back to the preview, the
  repo unchanged — and lists those files in `manifest.json` with their original and candidate sha256
  like every other target. `--candidate` also refuses a removed id, a changed `Expected` and a
  dropped citation of a still-active criterion. Phase 7 shows each changed block; Phase 8 re-checks
  them in step 1, installs them atomically in step 3 after the Epic files and before `backlog.md`, and
  step 5 also runs `catalog.mjs --backlog` read-only. Phase 0 recovery classifies the catalog targets
  like every other manifest target and reruns the `--candidate` check (containment) before rolling
  forward. Writes go only under the validated `catalog.path`.

### 16.6 Team

- The planner's `/commit` carries the catalog files `/brainstorm` wrote, with the spec and the plan.
- The coder changes the catalog only — no spec under `runner.spec_dir`,
  no app started by the session; a tagged behaviour criterion's entry-point test is still written
  and runs in the project's runner; an `Expected` change of a base scenario is a material decision: ask, the lead escalates.
- `team-lead.md` §6 (escalated) and `teamlead.md` rule 2 (escalate) list a changed `Expected` of a
  regression scenario that exists on the base branch: an Operator-tier ask.
- `team-mode.md` §7: a `deferred` ledger row from `Proof: scenario` ends `manual check: regression
  scenario <ID> — /regression-tests author, then run`.
- No team stage, role or report line is added.

## 17. The heal lane

`/regression-tests heal (--run <run-id> | <spec>[ › <title>])` and `/regression-tests author --refresh
<ID>…` — procedure: `.claude/skills/regression/references/heal.md`. Every browser contact is a guarded
runner pass; the scripts own the files and the class; the model only writes spec text into files the
scripts created. Heal writes its candidate, its probe and its heal directory
(`.agents/regression/runs/heal-<stamp>-<hex>/`, per machine); it never writes the catalog, never calls
a visual writer, never commits, and every command refuses in a team clone (exit 3).

- **Select** (`heal.mjs select`): `--run` reads `record.json` — `RED` → the scenarios with a failed
  case and `env: <the record's environment>`; `BLOCKED/ENV` → nothing heal-able, each red scenario
  printed `env:` (a `verified` spec) or `stale:`; `GREEN` → `nothing to heal`. The spec form matches the
  `Spec` field's path (and title). Refused: not READY, no spec, excluded by the environment's policy,
  the spec file absent, a file with more than one `test(`, an open attempt for the id.
- **Start** (`heal.mjs start`, under the checkout lock) pins the attempt in `heal.json`: a random
  heal id, `env`, `kind`, `base_url`, `effect`, the spec and its title, a byte snapshot
  (`before/<file>`, `spec_sha256`), the sha256 of every other file of its lint closure, the block's
  sha256, the automation state, `source_run` with `--from-run` (which re-checks under the lock that
  the scenario failed there and that the target's name, kind and base URL are the record's). It
  refuses a spec with a screenshot assertion (a renamed candidate would change its snapshot path —
  the visual lane owns those) and a runner config that does not take `testMatch` from
  `runnerOptions` (a candidate or probe would load in ordinary runs). Then the **stale rules**, before
  any traffic, the catalog judged first (`catalog.mjs` `staleRule`): a cited criterion withdrawn, not
  found or with a fingerprint other than the catalog cites → class `catalog-outdated`; the spec's
  header missing, its ids not the catalog `Source`, its fingerprint not the current one (or a tracker
  key's not the catalog's) → stop `refresh needed`; any other unreadable evidence → stop
  `inconclusive`. A stale attempt is closed with no target. Otherwise it creates exclusively the
  candidate `<spec dir>/<id>.heal.spec.ts` (a byte copy) and the empty probe
  `<spec_dir>/_heal/<id>.probe.spec.ts`; a refusal after a target was created removes it.
- **The probe** is written by a sub-agent from the block without its `Spec` field, never from the
  spec; `heal.mjs probe-key` prints its evidence key, and `@regression-critic` `MODE=probe` must map
  every `Steps` item to an interaction and assert every clause (`<heal dir>/probe-critic-<ID>.json`).
- **`run.mjs probe <ID> --heal <dir>`** (`policy.mjs` `buildProbePlan`): the run's refusals, locks,
  strict pre-flight over both files and production confirmation (lane `probe`, one token for both
  passes). It refuses a target other than the pin (`pinProblem`), a closed or refresh attempt, a
  scenario no longer READY or excluded, a spec, block or helper changed since start, a lint
  violation in the spec or the probe, a probe screenshot assertion, a stale rule that now fires,
  retries, and a probe critic file that is absent, not `mode: probe` / `verdict: pass` for this id,
  maps no interaction to a `Steps` item, holds no clauses, names a clause without an
  `<file>:<line>` assertion or with `would_fail` other than `true` or an accepted unobservable, or
  predates the probe's current bytes. Pass 1 runs the claimed spec, pass 2 the probe, each with its
  own nonce; a guard stop or an interrupted pass 1 skips pass 2. The plan digest binds the
  environment, base URL, config, catalog, heal id, both passes' cases, both evidence keys and the
  budget. `probe.json`: `heal_id`, `plan_digest`, `build {before, after}` read through the guard on
  the run's ledger (none after a stop), and per pass the cases (`result`, `attempts`, `retries`,
  `attested`, `session_ok`, the failed results' attachments) and the **environment facts** — `stop`,
  `server_error`, `navigation_5xx`, `network_failed` and `blocked` events of the pass's own tests,
  `whole` (the verify lane's pass disqualifiers) and, on production, `attestation`.
- **Classify** (`heal.mjs classify`, `classifyProbe`): refuses unless the spec, block and closure
  still equal the snapshot (the live check precedes any diff) and `probe.json` carries this heal id,
  the pinned target and the plan digest `buildProbePlan` recomputes now. Per project `R_p` (pass 1)
  and `P_p` (pass 2): `APP` — no environment fact, no aborted request, every result passed or failed,
  every case qualified, some `R_p = P_p = failed`; `TEST` — the same, some `R_p` failed, every `P_p`
  passed, `Effect: read`; `catalog-outdated` — at start only; `env` — any environment fact (an unknown
  or changed build included). Stops: `not reproduced` (every `R_p` passed; `the spec may assert too
  little on <p>` per failed `P_p`) and `inconclusive` (an aborted request, pass 2 not run, another
  result, unqualified evidence, a `write` scenario, a crossed pairing). The probe moves into the heal
  directory; `APP` writes `bug-<ID>.md` (target, build, failing projects, `Expected` verbatim,
  context); every class but `TEST` closes the attempt and moves the candidate to `discarded/`.
- **`weaken-check.mjs <before> <after> [--refresh] [--json]`** — a token grammar over the stripped
  text: imports, the header and unobservable lines (raw), at most one literal `test.use({ account })`,
  exactly one `test(title, details, async (…) => { … })` whose body is `const` locator bindings,
  awaited actions and condition waits, and `expect` / `expect.soft` / `expect.poll` assertions on a
  known matcher (options at the matcher's options position only; every argument of a generic matcher
  is data). Refused: `removed-assertion`, `loosened-matcher` (another matcher, `.not`, `soft`/`poll`,
  `exact: true` dropped, a string name turned into a regex, an anchored regex relaxed), `changed-value`, `changed-tolerance`
  (any non-`timeout` option), `added-marker` (`.skip|.fixme|.fail|.only|.slow(` anywhere, `test.abort(`),
  `added-unobservable`, `changed-identity` (title, tags, header, `test.use`) and `unclassified`
  (anything else: a removed, reordered or changed statement, an assertion subject changed outside a locator, a dropped `await`, a new import, more
  control flow — `if`, `else`, `switch`, `try`, `catch`, `finally`, a loop, `?:`, `.catch(` —, `||` /
  `&&` / `??` in an assertion, an unknown matcher, a body outside the grammar). Allowed, each reported:
  `retargeted` (a locator changed, all else equal), `timeout`, `added-assertion`, `added-action`,
  `added-wait`, `added-binding`. `--refresh` allows the header and nothing else.
- **Repair and apply** (`TEST`): the model edits only the candidate; `run.mjs verify <ID>=<candidate>
  --heal <dir>` accepts exactly this attempt's candidate on its pin (the attempt open, `TEST` or a
  refresh, no screenshot assertion, the scenario's `Spec` still the pinned spec) and writes `heal_id`
  into `verify.json`; `@regression-critic` `MODE=heal` judges every `retargeted` and `added-action`
  entry. `heal.mjs apply` (under the lock) re-checks the class, the block, the stale rules, the claimed
  spec against the snapshot (else `conflict:` — both files kept), the snapshot copy, weaken-check
  (recomputed), the lint and title, the closure, the verify record (`author.mjs` `checkVerified` with
  the attempt: its heal id and pinned target), the digests and a `MODE=heal` critic pass with this
  heal id and snapshot sha256 on the same digests — then one rename of the candidate over the spec,
  `healed: <ID> — <spec>`. `heal.mjs discard` moves the candidate and the probe into `discarded/` and
  never touches the claimed spec.
- **Refresh** (`author --refresh`): `select --refresh` takes a scenario whose rule is `refresh
  needed`; `start --refresh` creates the candidate only; the header is rewritten, then verify
  `--heal`, the critic and `apply --refresh`, which also requires that the scenario computes
  `verified` over the candidate's bytes (`automationState` with `ctx.specText`) before the rename.
  A refresh that would change anything but the header is a changed `Expected`: `Spec: —`, remove the
  spec, `author <ID>`.

## 18. The explore lane

**Purpose.** `/regression-tests explore` sends charter agents into the live app around READY
scenarios, each through its own guarded browser, to find what the specs do not cover: reproduced
bug candidates, unconfirmed FAIL claims and scenario candidates for paths the catalog lacks, with a
cost block. It is optional and **never a gate**: no explore result changes a release decision, a
verdict or the catalog. Scripts decide everything mechanical; the model explores and describes.

**Plan** (`plan.mjs`, pure — the same config, catalog and arguments give the same plan and digest).
Candidates: the named ids, the named areas, else every block. Filters, in order, each reported as
`not run — <filter>: <ID> — <reason>`; an explicit id never waives one:
1. **readiness** — not READY (only an explicit id is listed; the default selection counts BLOCKED
   and DROPPED). A `Spec` is not required.
2. **lane** — priority outside `--priority`; more than one `account:` key (an agent holds one
   account); a device without a runner project or explore device (`no device <device>`, that
   device only).
3. **policy** — `exclusionReason` of §10, unchanged.

A pair is (scenario, device). Pairs sort by id, then `desktop` before `mobile`; batches group pairs
by (device, account) in order of first appearance, at most `batch_size` per batch. Concurrency =
min(`--agents` or `max_agents`, the environment's `workers`, `max_agents`). Waves fill greedily in
batch order: a batch goes to the first wave with fewer than `concurrency` batches and no batch of
the same account — two agents never share an account. The digest binds the environment, the base
URL, the arguments, the config and catalog digests, the pairs, the batches and the budget; the
production confirmation (lane `explore`, `.confirm/<env>.explore.json`) binds that digest and
covers the run's reproductions too.

**Slot agents** (`agents-gen.mjs`). One project agent file per slot,
`.claude/agents/regression-explorer-<k>.md` for k = 1..`max_agents`, each with an inline stdio server
`explore-<k>` (`node .claude/lib/regression/explore-browser.mjs --slot <k>`) and only that server's
browser tools — no script evaluation, upload, install, close, drag or PDF. Claude Code connects an
inline server when the sub-agent starts and disconnects it when the agent ends, so one file per slot
gives every agent its own browser. The agent has no file tools: the run contract and the charters
(`.claude/skills/regression/references/run-contract.md`, `charters.md`) are inlined, so an edit of
either is drift. `agents-gen.mjs write` regenerates (generated project files to commit); `check`
reports `missing:` / `drifted:` / `extra:` and `explore.mjs start` refuses until they are in sync.

**Browser server** (`explore-browser.mjs`). `@playwright/mcp`'s `createConnection(config,
contextGetter)` with a getter that: refuses outside an open run (no `explore-current.json`, state
not `open`, the holder process gone, no assignment for the slot); claims the slot
(`slots/<k>.live`) and refuses past the run's `workers` live claims; claims the assignment's account
(`accounts/<key>`), refusing one another slot holds; signs in through `runner.test_data.session` as
the fixture does (`session-start`, the adapter with `REGRESSION_RUN` and `REGRESSION_TEST_ID =
explore-<spawn>`; on production a `session` event from the guard's `attestSession` is required, else
the run stops); then launches its own headless browser and returns `newGuardedContext` with the
device descriptor and the storage state — never a plain context — and the consent cookies. Plain
`--allowed-origins` flags were rejected: `@playwright/mcp` documents them as no security boundary,
and they do not cover redirects. Budget, pacing and the stop live in the run directory's ledger
files, so every slot shares one budget and one stop. stdout is the MCP protocol channel.

**The run** (`explore.mjs`). `start` refuses (exit 3) in a team clone, while another explore run of
the checkout is open, without an exactly pinned `@playwright/mcp`, with drifted agents, and on
production until confirmed; zero pairs → exit 1, nothing opened. It then writes the run directory
`.agents/regression/runs/explore-<env>-<UTC yyyymmddThhmmssZ>-<4 hex>/` and starts a detached
`hold` process that takes the environment lock — the same `env-<h16(base URL)>` lock a run takes,
so a run and an explore run never overlap on one environment — and holds it until `finish` or the
deadline (`--max-minutes`, 1–1440, default 120; then the state is `interrupted`). When it releases
the lock it writes the guard stop `explore run ended — environment lock released`, so no slot
browser keeps sending requests once a run may take the environment; that stop alone does not make
the outcome `BLOCKED/ENV`. `assign --wave w` gives
each batch of the wave a slot and a spawn id (`s<n>`) and writes the slot's assignment and prompt
(the run header and the batch's catalog blocks verbatim). `result` accepts one result per spawn:
every pair of its batch exactly once, nothing outside it, `fail` only with a `bug` finding; every
string is redacted with the environment's `redact` patterns before it is stored; bug findings get
ids `F<n>`, path findings `P<n>`. `repro` allocates a fresh spawn per unreproduced bug finding —
its prompt carries the scenario block, the claim's title, steps and expected behaviour, never what
the finder observed. `finish`, then `report`, close the run; the command runs them on every stop.

**Reproduction rule.** A FAIL claim is a bug candidate only when a different, fresh spawn recorded
`reproduced: true` for it; a reproduction result under the finder's spawn is refused. Every other
claim is listed as unconfirmed.

**Scenario candidates.** A `path` finding becomes a draft block (`### <AREA>-??? — <title>`,
`Priority: P2`, `Status: READY`, `Source: live`, `Spec: —`) in the report, for a human to take with
`/brainstorm` or a manual edit. The lane never writes the catalog, a spec, `regression.json` or a
ticket.

**Valid inputs only.** On production an agent enters only valid inputs (the input charter's
boundaries of accepted values) — never malformed, guessed or injected input; the guard still aborts
any unnamed mutating request.

**Outcome** (`report`, exit code): `BLOCKED/ENV` (5) on a guard stop (other than the holder's own
at the lock release) or, on production, an
`explore-*` sign-in without its attestation; `INCOMPLETE` (4) when a planned pair has no result
(`stopped`, `agent result missing`, `not assigned`), the run was interrupted or its holder died
while open; else `COMPLETE` (0). Every planned pair appears exactly once in the report, with its
result or its reason.

**Cost block.** Per spawn the tokens and duration the command read from the agent's completion
notification (`--usage <spawn>=<tokens>:<ms>`), `unknown` when absent; the known total, agent time,
`complete: yes|no` and the wall time; the guard's budget reserved against its ceiling.

**Files** of the run directory (per machine, gitignored): `plan.json`, `manifest.json` (the guard
manifest, `mode: explore`, the explore devices), `explore.json` (state, spawns, waves, findings,
usage), `hold.json`, `slots/` (assignments, prompts, live claims), `accounts/`, `results/`,
`report.json`, `report.md`, and the guard's `guard.jsonl`, `budget.json`, `pace.json`, `stop.json`.
There is no run record: `run.mjs status` and the release gate never read an explore run;
`explore.mjs status` prints the newest explore run per environment.
