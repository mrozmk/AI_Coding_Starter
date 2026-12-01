# Reference: local environment pool (core kit)

The contract for `.claude/lib/env-pool/` — a machine-wide pool of N local test environments of one
project, handed out one slot per runtime check. Inert until the project's `qa-env.json` has an
`env_pool` contract: without one every verb reports `SKIPPED` and starts nothing. Engine:
`env_pool.py` (queue and lock primitives shared with the gate lock: `.claude/lib/lockq/lockq.py`).

## 1. What and why

Team stages may not start the app on their own (team-mode.md §9): two clones on one machine would
fight over its ports, its database and its queues, and nothing would stop what they left running. So
the runtime check (`runtime-smoke.md`) got `SKIPPED` in every team stage, and a solo session without
a running app skipped it too. The pool is the one way to get a running app there: a fixed number of
environments per project **per machine** (not per team — the Docker VM, the ports and the memory
are the machine's), shared by every clone and team of that project, each started for one check,
reset on every reservation and stopped afterwards — also when its holder dies or forgets.

## 2. The contract

- **`qa-env.json → env_pool`** (read from the **main checkout** only, never a team clone — a ticket
  that edits it is checked with main's version until merged):
  - `start` — starts slot `$ENV_POOL_SLOT` from `$ENV_POOL_CLONE`; empty = no contract (`SKIPPED`);
  - `stop` — ends every process and container of the slot; `url` — prints the slot's base URL;
  - `ready_path` — the route appended to the URL (`<url><ready_path>`; a path in the URL is kept:
    `/app` + `/ready` → `/app/ready`) that answers **2xx, no redirect** once the app is ready — a
    route the check needs, never `/`; one leading `/`, no `?`, `#` or `..`;
  - `ready_timeout_s` (120, 1–3600; also the limit of `start` itself), `stop_timeout_s` (60),
    `max_hold_min` (30, 1–1440: a reservation ends by itself after it);
  - `needs_secret: true` → `SKIPPED` (secrets are not in v1). `start` set with `stop` or `url`
    blank → refused (exit 6);
  - optional, for `/maintain:checks-verification` only (the pool ignores them): `proof_path` — the
    route its proof checks, same rule as `ready_path` (absent → the readiness route); `proof_expect`
    — text the proof route's body must contain; `contract_files` — paths, relative to the main
    checkout, whose change makes the proof `stale` (files the commands read implicitly, such as a
    compose file) ([checks-verification.md](checks-verification.md) §4).
- **`project-profile.json → workflow.env_pool.slots`** — N, the Operator's number (0 = off,
  absent = 1, at most 9); read from the main checkout too.
- **Every command** runs with cwd = the bound main checkout and a minimal env: `PATH`, `HOME`,
  `LANG`, `TMPDIR`, `ENV_POOL_SLOT` (1..N), `ENV_POOL_SLOTS`, `ENV_POOL_CLONE` (the checkout whose
  code to serve), `ENV_POOL_WHAT` (who asked, e.g. `alfa-qa`). Output goes to the slot's
  `cmd.log` in the state dir.
- **The URL** is one line: `http`/`https`, host `localhost`, `127.0.0.1` or `[::1]`, an explicit
  port. Anything else is refused after `stop`.
- **One main checkout per project.** The pool key comes from `origin` (ssh, https and Azure DevOps
  forms of one repo share it; without an origin the git common dir). The first mutating call binds
  the pool to its main checkout (`pool.json`); another checkout of the same origin gets
  `SKIPPED — the pool of this project is bound to <main>` and sets `HARNESS_MAIN` instead. A bound
  main that is gone is rebound only when the pool has no slot and no waiter.
- **Which code runs.** Always the bound main's engine (a clone's copy of `env-pool.sh` re-execs
  main's), and every stop runs main's **current** `stop` — a slot record stores no command. So
  change `stop` only on an idle pool, or keep it able to end slots its previous version started.
- **State:** `~/.agent-ops/env-pool/<key>/` (`ENV_POOL_DIR`): `pool.json`, `queue/`,
  `slots/<n>/state.json` (JSON, mode 600), `control.lock`; log `~/.agent-ops/env-pool.log`
  (`ENV_POOL_LOG`), one line `<UTC> <event> slot=<n> key=<key> <text>` per event.

## 3. Reserving for a check

When the pool applies — team mode, or solo with no running app and a contract — after the UI-path
condition of `runtime-smoke.md`:

1. Launcher, never clone-relative:
   `P="${HARNESS_MAIN:-$(git rev-parse --show-toplevel)}/.claude/lib/env-pool/env-pool.sh"`.
2. One admission attempt:
   - **lead run** (team mode and `.agents/team/teamlead.json` names this run):
     `bash "$P" reserve --no-wait --what "<team>-<role>"`; exit 4 (busy) → one question "No
     environment is free (<status line>) — wait for a slot, or go on without the runtime check?"
     (the TeamLead answers through the ask channel); wait → `bash "$P" reserve --wait 1800 --what …`;
   - **otherwise** (no lead, solo): `bash "$P" reserve --wait 1800 --what "<label>"`.
   A waiting `reserve` runs **once as a background Bash task** (`run_in_background: true` —
   foreground Bash is capped at 10 min) and is never retried in the foreground: a retry loses the
   queue place.
3. Exit 3 → `SKIPPED — <its reason>`; 4 → `SKIPPED — no environment free within 30 min` (or
   `— TeamLead chose not to wait`); 5 or 6 → `SKIPPED — environment did not start: <reason>` — an
   environment gap, never `FAIL`.
4. On success keep `url` and `token` from `reserved slot=<n> url=<url> token=<t> waited=<s>`; `url`
   is the base of every step of the check.
5. Before the report: `bash "$P" held <token>` — exit ≠ 0 → discard baseline and delta,
   `SKIPPED — reservation lost (time limit)`.
6. Always end with `bash "$P" release <token>` — after a `FAIL` too.
7. The report line gains `Environment: slot <n> <url>` (or `running app <url>`).
8. A runtime walk ([runtime-smoke.md](runtime-smoke.md) → The walk) with screens makes
   **two reservations** in sequence — the base revision first (`reserve --clone <base worktree>
   --what <label>-base`), released before the head's (`--clone` = the checkout under review); the
   TeamLead's busy answer covers both. Page and endpoint flows and screens use a slot only — never
   a running app (solo too).

## 3a. Verbs and exit codes

`bash <main>/.claude/lib/env-pool/env-pool.sh [--main <dir>] <verb>`:

| Verb | Does |
|---|---|
| `reserve [--what <l>] [--wait <s>\|--no-wait] [--holder-pid <pid>] [--clone <dir>]` | queue (FIFO), claim a free slot, `start`, `url`, readiness → `held` with a deadline; `--clone <dir>`: the checkout `start` serves (`ENV_POOL_CLONE`), default the caller's work tree |
| `release <token>` | the holder's slot only: `stop`, then free; an old token → `not the holder — nothing released`, exit 0 |
| `held <token>` | exit 0 iff that token holds its slot within the time limit |
| `status [--json]` | read-only (no lock file, no pruning): `environments: <busy>/<N>`, a line per slot, the waiters |
| `sweep [--all]` | take over dead, expired and abandoned slots of this host, retry blocked stops — a line per slot `1..N` (`slot <n>: free`, `kept`, `freed`, `blocked`), and one per leftover record; `--all` also stops every slot of an idle pool |

Exit: 0 ok · 1 not held · 2 usage · 3 `SKIPPED — <reason>` (stdout) · 4 not reserved (busy, timeout,
holder gone) · 5 a start or stop failed (a slot may be blocked) · 6 refused contract · 130
cancelled. `sweep` never exits 3: without a contract it still processes existing records.

The holder is `--holder-pid`, else the nearest `claude` ancestor, else the caller; it is recorded
with its start time, so a reused pid never counts as alive.

## 4. Lifecycle

- **reserve → held → release.** A claim writes `starting`, spawns the slot's **watchdog** and waits
  for its acknowledgement before any project command runs; every command starts behind a gate that
  opens only once its pid is recorded. Any failure (start, URL, readiness, the holder gone)
  runs `stop` before the exit.
- **The watchdog** ends a `held` slot at its deadline and takes over a `starting`/`stopping` claim
  whose helper died — with no further pool command.
- **Takeover** (admission, sweep, watchdog): a slot held by a dead holder of this host, past its
  deadline, or abandoned mid-transition is marked `stopping` under the lock — whoever writes it
  first owns the stop — its recorded command group is ended and drained, then main's `stop` runs.
  Records of another host are never touched (`foreign host — left alone`).
- **Blocked.** A `stop` that fails, times out or leaves the URL answering keeps the slot `blocked`
  (never handed out); the next successful `sweep` frees it.
- **Sweeps** — nothing rests on memory: the runner's stage end (`end_session`, a dead stage),
  `team-lead.sh finalize` and a closed run (`sweep --all`, detached), `/roles` restore and the
  Supervisor bootstrap (`sweep`, synchronous).
- **The Supervisor is told.** An expired slot, a dead holder's slot stopped, an abandoned claim and
  every failed stop send an `environment` message to its inbox (`--from env-pool`, team-lead.md §3)
  and a log line; a blocked slot is an Operator line until it is free.
- **Proof record.** `proof.json` in the state dir: `last_ok` on every reservation that reaches
  `held` (`via` = its `--what` label), `last_failed` on a start, url or readiness failure and on a
  stop that leaves the slot blocked — never a change to an exit code or message. Read by
  `checks-verification.sh state` ([checks-verification.md](checks-verification.md) §5).

## 5. Project checklist

- **Ports** derived from the slot number and free machine-wide — two projects on one Mac collide
  (e.g. Audit AI's Redis port held by the .NET app's); `start` **fails clearly on a taken port**
  (before any side effect) and **resets the slot's data** every time.
- **`stop`** ends every process and container of the slot, workers included; idempotent; never by
  process name (record pids with their start time, or a compose project name per slot).
- **A team-safe environment**: test keys, external sends off, never a copy of a developer's real
  local file. A flow that needs a secret is `SKIPPED` (v1).
- **A ticket editing the env script** is checked with main's version until merged.
- **Detach long-running processes portably** — macOS has no `setsid` binary: use
  `python3 -c 'import os,sys; os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])' <cmd…>` or the
  project's own process manager. A child left in `start`'s own process group is ended when `start`
  returns.

## 6. Worked examples

None of the three can start a full local run today; each names what the project must change first.

**a .NET line-of-business app** (.NET + SQL Server + Redis + Azurite + Angular). Slot N: compose
project `app-slot-$N`, host ports `51N0…51N9`, database `app_slot_N`, Redis db index N, Azurite
queue prefix `slotN-`; `start` = `docker compose -p app-slot-$N up -d` + the API and the Angular dev
server on the slot's ports; `stop` = `docker compose -p app-slot-$N down -v` + the recorded pids.
The Docker VM's memory limits N. *First:* a seed for an empty database (none today), every port
from configuration, the queue prefix honoured by the workers.

**poezja-dent-www** (Astro + a Worker). Slot N: dev ports `43N1`, inspector `92N9`; the hard-coded
proxy target becomes a variable fed from the slot. The shared external test account stays on
staging — no write flows in a slot. *First:* the proxy variable, a `ready_path` page that needs the
Worker.

**Audit AI** (Next.js + Postgres + Redis + a Chromium worker). Slot N: compose project per slot,
Redis off the default 6379, BullMQ prefix `slotN:`, external sends off. *First:* every port and
prefix from the environment, a stop that also ends the browser worker.

## 7. Not in v1

Secrets for a slot; heavy slots for a test runner's own app (#375's E2E proof stays outside the
pool); the design-parity audit on a slot; `/setup:teams` asking for the slot count; pool queue
tickets carrying a host (a state dir shared across machines could let one host prune another's
waiter).
