# Reference: checks verification (the state of the control mechanisms)

The contract of `.claude/lib/checks-verification.sh` (engine `checks_verification.py`) and of
`/maintain:checks-verification`. Core — synced from the starter in every project; it holds no
project content (the traps live in the project's `CLAUDE.md`, the launch data in `.claude/qa-env.json`).

---

## 1. What and why

The gates rely on mechanisms the project must provide: launch data for a running app, a Validation
block, a cross-model reviewer, a browser driver. When one is missing, each run says so only inside
itself (`SKIPPED`, a default) — this script turns that into one static state line per project and
machine, printed where sessions already look.

## 2. The registry

One entry per check (the script holds the same table as data — `REGISTRY` in `checks_verification.py`).

| id | label | kind | applies when | what it reads | in order when | how it is proven | its record |
|---|---|---|---|---|---|---|---|
| `runtime-env` | runtime environment | live | `CLAUDE.md → Validation` has the **Runtime smoke** paragraph, or `qa-env.json → env_pool.start` is set | the pool contract (`env_pool` of the main checkout's `qa-env.json`), the proof record | the newest proof is `ok` and its contract digest equals the current one | `prove runtime-env` through a pool slot; every team `reserve` that reaches `held` | `<pool state dir>/proof.json` (§5) |
| `validation-gates` | validation gates | static | always | the first fenced block of `CLAUDE.md → Validation` | the block is non-empty and holds no `{…}` placeholder | read each time | none |
| `cross-model` | cross-model reviewer | present | always | `codex` on PATH, `.claude/codex-profile` | `codex` on PATH and the profile resolves (comments only, or a declared directory that exists — the rule of `codex-bg.sh`) | read each time | none |
| `browser-driver` | browser driver | present | `runtime-env` applies or a design reference is configured — unless `.claude/agents/qa-runtime-app.md` (the non-browser app verifier) exists and no design reference is configured | `qa-env.json → browser_driver`, `node_modules`, the MCP config | driver `script` (default): the project's `playwright` or `@playwright/test` ≥ 1.49 under the checkout's `node_modules` (package.json read as data), else a browser MCP declared in `mcp_config_file`; `mcp` / `subagent`: that MCP declared | read each time | none |
| `regression` | regression setup | static, info | always | `.claude/regression.json` | the file exists | — | none |
| `design-reference` | design reference | static, info | always | `.agents/specs/design/Ready/`, `.mcp.json` | a file in `Ready/`, or an MCP server whose name contains `figma` | — | none |

## 3. States and "in order"

- `runtime-env`: `not applicable` · `not configured[ — <why>]` (no `qa-env.json`, empty `start`, a
  contract the pool would refuse — its refusal text, `workflow.env_pool.slots: 0`, `needs_secret`) ·
  `configured, unproven` · `proven <YYYY-MM-DD> @<sha7>` · `stale` · `blocked: <step> <YYYY-MM-DD> @<sha7>`
  (`<step>` ∈ `start | url | ready | check | stop`).
- Static and present checks: `in order`, or `not configured — <what is missing>`.
- Info checks: `configured` / `not configured` — listed only by `state --all`; their absence is a
  normal state of a project, never "not in order".
- Not in order = an applicable, non-info check whose state is not `proven` / `in order`. A check that
  does not apply prints nothing. A check that throws reads `unknown — <exception class>`.

## 4. The contract digest (`stale`)

`env_pool.contract_digest(main)` — sha256 over the canonical JSON of the `env_pool` fields `start`,
`stop`, `url`, `ready_path`, `proof_path`, `proof_expect`, `contract_files`, `ready_timeout_s`,
`needs_secret`, plus `<path>\0<sha256 of bytes>` of every contract file: each `contract_files` entry
(relative to the main checkout; a missing one enters as `missing`) and every `shlex` token of
`start` / `stop` / `url` that names a regular file inside the main checkout. Other keys of
`qa-env.json` never stale the proof. The newest record's digest ≠ the current one → `stale`.

## 5. The proof record

`<ENV_POOL_DIR, default ~/.agent-ops/env-pool>/<pool key>/proof.json` — per project per machine,
shared by every clone (the pool key of `local-env-pool.md` §2), never in a checkout.

```json
{"schema": 1, "seq": 7,
 "last_ok": {"at": "<UTC ISO>", "sha": "<40 hex>", "contract": "<digest>", "path": "/health",
             "mode": "pool slot — start: <the start command>", "via": "checks-verification", "host": "<host>", "seq": 7},
 "last_failed": {"…": "…", "step": "start", "reason": "<why>"}}
```

- **By-product (the pool):** a `reserve` that reaches `held` writes `last_ok` (`path` = `ready_path`,
  `sha` = the reserving clone's HEAD, `via` = the reserving label); a `start`, `url` or readiness
  failure writes `last_failed` with that step; a stop that leaves the slot blocked (start cleanup,
  `release`, a takeover, `sweep --all`) writes `last_failed` step `stop`. The pool's exit codes and
  messages are unchanged; a record that cannot be written is a `proof-unwritten` log line only.
- **The command:** `prove runtime-env` writes its own entry after the check (§6).
- Each write replaces one entry under the pool's control lock (atomic); the newer `at` decides,
  ties by `seq`. A corrupt file reads as absent and is replaced on the next write.

## 6. Verbs and exit codes

| Verb | What | Exit |
|---|---|---|
| `state [--all] [--format line\|rows\|json]` | static — never starts an app, never touches the network. `line`: `<label>: <state>`; `rows`: `CHECKS_STATE<TAB><id><TAB><label><TAB><state>`; `json`: `{schema: 1, checks: [{id, label, kind, applies, in_order, state}]}` (every check). Default: not-in-order checks only; `--all`: every check | 0 always; silent outside a git work tree or without `python3` |
| `prove runtime-env [--wait <s>]` (default 600) | `env-pool.sh reserve --what checks-verification` (the engine is the holder) → `GET <url><proof_path or ready_path>` 2xx without a redirect (body contains `proof_expect` when set) → `held` → `release` → confirms the slot is neither held nor blocked and the URL no longer answers → records. Prints `proven <date> @<sha7> — <path> (<mode>)` or `blocked: <step> — <reason>` | 0 proven · 1 blocked · 3 not configured · 4 refused (team role session, pool bound to another main) or busy (nothing recorded) |
| `fill --set <key>=<value> …` | writes only `env_pool` keys from `start, stop, url, ready_path, proof_path, proof_expect, contract_files` (a JSON array), only where absent / `""` / `[]`; a filled key prints `kept <key> (already set)`; `ready_path` / `proof_path` pass the pool's route rule; a missing `qa-env.json` is created with `env_pool` alone; atomic, nothing written when nothing changes | 0 · 2 usage or an unreadable file · 4 refused |
| `traps [--env local\|slot\|deployed]` | §7 | 0 always |

Main checkout: `HARNESS_MAIN`, else the main the project's pool is bound to (`pool.json`), else
this checkout. `CLAUDE.md` and traps are read from this checkout. `prove` and `fill` run only in the
main checkout and never in a team role session (`.agents/team/session.json`).

## 7. Verification traps

A paragraph in `CLAUDE.md → Validation` (not a heading), opened by a line starting
`**Verification traps**`, followed by bullets, one per trap: `- <the trap> — <what to do>`, optionally
ending `` (skip on `<word>`) `` when a check against a server started with that word is no proof.

- Placeholder bullets (holding `{…}`) are ignored; the first ten are taken, then
  `traps: <n> more ignored (limit 10)`; a bullet without ` — ` prints `trap <n>: MALFORMED — no " — "`.
- Each trap prints `trap: <the trap> — <what to do>` (context for the check).
- The serve command of `--env`: `local` → `qa-env.json → local_serve_command`; `slot` → the main
  checkout's `env_pool.start`; `deployed` → none. When it contains the skip word as a whole word
  (`dev` matches `npm run dev`, not `devtools`), the trap also prints
  `SKIPPED — trap: <the trap> — <what to do>` — the verdict of that live check, verbatim.
- Readers: the runtime smoke (`runtime-smoke.md` step 0) and `/qa-verify` before a live row.

## 8. Where it runs and who prints the state

- **`/prime`** — through the existing probe `upkeep.sh due --format prime`: one
  `UPKEEP_DUE<TAB>/maintain:checks-verification<TAB><label>: <state>` row per mechanism not in order
  (the checkout's own script; switch `upkeep.checks_verification: false`; silent in a team clone).
- **`qa-probe.sh`** — `checks: in order` or `checks <label>: <state>` lines.
- **`/check-implementation` Step 3** — the `- Checks:` line and the gate-line suffix rule.
- **`/maintain:cleanup-workflow`** Phase 3 signal 3.7 — static only.
- `state` and `traps` run anywhere (team clones included); `/setup:start` never runs the command.

## 9. Adding a check

Add one entry to `REGISTRY` with `id`, `label`, `kind` (`live`, `static`, `present`, `static, info`),
`applies(ctx)` and `evaluate(ctx) → (in_order, state)`, a row to §2 and a case to
`.claude/lib/tests/checks-verification-test.sh`. Keep `state` static: a check that needs a running
app records its proof (like §5) and `state` only reads the record.
