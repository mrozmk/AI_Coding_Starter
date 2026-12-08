---
description: Say which control mechanisms the gates rely on are configured and proven, fill empty launch data of the runtime environment, and prove it once through an environment pool slot
allowed-tools: Bash(bash .claude/lib/checks-verification.sh:*), Bash(node .claude/lib/arch-environments.mjs:*), Bash(bash .claude/lib/costs/runtime-mark.sh stage end *)
---

# /maintain:checks-verification — prove the project side of the control mechanisms

The gates rely on what the project provides: launch data for a running app (`.claude/qa-env.json →
env_pool`), a Validation block, a cross-model reviewer, a browser driver. `/prime` names this command
(an upkeep row per mechanism not in order); run it then, never by the calendar. Contract:
[.agents/reference/checks-verification.md](../../../.agents/reference/checks-verification.md).

## Step 1 — Where it runs

Stop with one line when `.agents/team/session.json` exists: "a team role session never fills or
proves the environment — run `/maintain:checks-verification` from the main checkout". The script
refuses there too (exit 4), and also in a checkout whose pool is bound to another main checkout — say
which one and stop.

## Step 2 — The state

`bash .claude/lib/checks-verification.sh state --all --format line` → show every line as the report's
first block. Lines read `<label>: <state>`; `not applicable` and the two info checks (regression
setup, design reference) need nothing.

## Step 3 — Fill (runtime environment `not configured`, empty keys)

Only when launch data is missing: the runtime environment reads plain `not configured` (no `start`),
`not configured — the contract needs start, stop and url` or `not configured — ready_path must be …`
(a contract with empty keys):

1. Read the repo's own launch material: `package.json` scripts, `docker-compose*.yml` / `compose*.yml`,
   `playwright.config.*` and any existing e2e config, `Makefile`, `Procfile`, and, when
   `docs/architecture.md` is published, the reader's local block (`node .claude/lib/arch-environments.mjs`
   → `local.address`, `local.deploy_method`, `local.local_setup_note`; its `state` `draft` or
   `absent` → no local block, skip it). Name each source the proposal draws on. Never `.env`.
2. Propose values for the **empty** `env_pool` keys only — `start`, `stop`, `url`, `ready_path`, and
   optionally `proof_path`, `proof_expect`, `contract_files` — following the checklist of
   [local-env-pool.md](../../../.agents/reference/local-env-pool.md) §2 and §5 (per-slot ports from
   `$ENV_POOL_SLOT`, a `stop` that ends every process of the slot, a readiness route that is not `/`).
   A serve command like `npm run dev` vs `npm run preview` decides what the proof proves: say which
   one you chose and why.
3. Show the proposal, then one `AskUserQuestion`: write and prove · adjust · stop.
4. Write through the script only — never edit `qa-env.json` by hand:
   `bash .claude/lib/checks-verification.sh fill --set start=<…> --set stop=<…> --set url=<…> --set ready_path=<…>`
   (`contract_files` as a JSON array: `--set 'contract_files=["compose.yml"]'`). A `kept <key>
   (already set)` line means the key was filled before — it stays as it is.

Nothing runnable in the repo → one line: "nothing to start yet — come back after the first Task that
leaves something runnable", and write nothing. Any other refusal of the contract (`not configured —
<why>` about a filled key) → show the reason and what to change; the script never overwrites a filled key.

## Step 4 — Prove

When the runtime environment reads `configured, unproven`, `stale` or `blocked: …` (or Step 3 wrote a
contract): run `bash .claude/lib/checks-verification.sh prove runtime-env` **always as a background
Bash task** (`run_in_background: true`) and wait for its notification — a foreground Bash call is
killed at its timeout in the middle of start or readiness; never retry it in the foreground
([local-env-pool.md](../../../.agents/reference/local-env-pool.md) §3 item 2).

- `proven <date> @<sha> — <path> (<mode>)` → report it; the state line clears.
- `busy — …` (exit 4) → every slot is taken; say so, nothing was recorded — retry later.
- `blocked: <step> — <reason>` (exit 1) → Step 5.

## Step 5 — Blocked

List what is missing: the failing step's reason plus the matching items of
[local-env-pool.md](../../../.agents/reference/local-env-pool.md) §5 (a taken port, a `stop` that
leaves a process, a readiness route that never answers 2xx, a secret the start needs). Offer them as
tasks in one question; each accepted item becomes one task through `/create-task`.

## Step 6 — The other checks

One "what to do" line per check not in order:

- `validation gates` → fill the Validation block with `/setup:create-CLAUDE_MD`.
- `cross-model reviewer` → install `codex`, or fix the directory `.claude/codex-profile` declares.
- `browser driver` → add Playwright ≥ 1.49 to the project, or declare the browser MCP in the MCP config.

Close with the state line after this run (`state --format line`, or "all in order"). `/setup:start`
never runs this command — the `/prime` row is the reminder.

## Stage end marker (token usage)

At this command's definitive end — its work is done, or it stops for good (STOP, refusal, blocker) —
run exactly this once, as its own Bash call from the repo root with nothing chained before or after
it, as the last step **before** the final report (or handback):

`bash .claude/lib/costs/runtime-mark.sh stage end checks-verification`

Never at a pause that waits for the user (a question, an approval): the stage goes on after the
answer, and a plain reply records no new start. The call writes nothing itself; when the team
harness has registered the stage hook, the hook records it as this stage's end for
`cost.py report --by-stage` (`.agents/reference/token-usage.md` → Stages). Without the hook, and
inside a sub-agent, it does nothing.
