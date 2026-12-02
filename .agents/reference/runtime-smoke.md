# Reference: runtime check — the walk and the reload smoke

The procedure behind the conditional runtime step of `/gates:verify-implementation` §3: **the
walk** when the plan names flows to walk, the **reload smoke** otherwise (the optional **Runtime
smoke** paragraph in `CLAUDE.md → Validation`). It is **not** a slash command — whoever runs the
gate (`/gates:verify-implementation`, `/check-implementation`) reads and performs it when its
conditions hold.

**Why it exists.** The shell gates (typecheck, lint, test) are static — none renders a frame.
None can see a layout overflow, a component whose render threw on the screen just edited, an
uncaught runtime error, or a broken import that only surfaces at load. And none tries the change
the way a person would: a button that renders while the save behind it answers HTTP 500 passes
every one of them. This step does what they cannot: it uses the running product after the change.

**It reports; it never fixes.** Findings go back through `/code-review --fix` like every other
gate finding.

---

## When it applies

- The plan has a `## RUNTIME WALK` section with entries → **[The walk](#the-walk)**, after the
  shell gates, on every gate pass — whatever the Validation paragraph says.
- No section, a section reading `none — <why>`, or a diff-only gate run →
  **[Fallback: reload smoke](#fallback-reload-smoke)**, unchanged.

`SKIPPED`, `WARN` and every `not run` row are never a pass — **never a pass when nothing ran.**

## The walk

The plan's section names the flows (`F<n>`: page, endpoint or command — the main action and one
edge), the repros of a bug fix (`R<n>`) and the screens (`S<n>`, `unchanged` or `changed:` a stable
container of the planned change). Grammar (one bullet per entry, or the single line `none — <why>`):

```markdown
## RUNTIME WALK

- F1 — page `/orders/new` — action: fill name "A", Save → expect: 201 on POST /api/orders, toast "Saved" — edge: Save with empty name → expect: 422, field error "Required"
- F2 — endpoint `POST /api/orders` — action: body `{"name":"A"}` → expect: 201 — edge: body `{}` → expect: 422
- F3 — command `foo run` — action: `bash .claude/lib/foo.sh run x` → expect: exit 0, stdout contains "done" — edge: `bash .claude/lib/foo.sh run` → expect: exit 2, stderr contains "usage"
- R1 — repro of AC-3 (bug fix) — page `/orders/7` — action: open → expect after the fix: total "12.50"
- S1 — screen `/orders` — unchanged
- S2 — screen `/orders/new` — changed: `form .summary-card`
```

Endpoint and command `expect` are comma-separated clauses: a status (`201`), `exit <n>`,
`stdout contains "<s>"`, `stderr contains "<s>"`, `body contains "<s>"`. A page `expect` is free
text the page script asserts. A `changed:` container is present on both revisions with the same
bounds; it is masked in both captures, and a container that moved or is missing makes the screen
`not comparable`, never `differs`.
An entry whose command names the plan file uses its `.agents/plans/done/` path, because the walk
runs after `/execute` moves the plan there.

**D2 — page and endpoint flows and screens run only on a reserved slot, solo too.** No pool
contract, a refused or busy pool → those parts are `SKIPPED — <reason>`; the walk never uses an
already-running app (it writes — a save, a POST — and that app may serve another checkout or a
developer's own data). Command flows need no slot.

**D1 — base and head screens are compared only when both captures ran on the same slot.** Slot
numbers drive ports, databases and queue prefixes ([local-env-pool.md](local-env-pool.md) §5–§6),
so a cross-slot difference is no evidence about the change: the look is then
`SKIPPED — base captured on slot <m>, head on slot <n>`.

Steps (one gate pass; `W` = the walk file, `A` = the artifacts directory, `RES` = `A/results`):

1. **Parse.** `A` = `qa-env.json → artifacts_dir` + `/walk-<UTC>`, reserved as `/qa-verify` →
   "Before the first browser row" steps 1–2 (the committable-directory guard, then an atomic
   `mkdir`). Then `node .claude/lib/runtime-walk/walk.mjs parse --plan <plan> --out A/walk.json` —
   exit 4 (`walk: no section` / `walk: none — …`) → the fallback smoke; exit 3
   (`SKIPPED — RUNTIME WALK section malformed: <line>`) → that line is the step's verdict, never a
   silent fallback.
2. **What runs.** Traps first, before any reservation: run
   `bash .claude/lib/checks-verification.sh traps --env slot` (step 0 of the
   [fallback smoke](#procedure); the walk's app parts run on a pool slot). A
   `SKIPPED — trap: …` line skips the app parts — `node .claude/lib/runtime-walk/walk.mjs skip
   --walk A/walk.json --results RES --keys app --reason "trap: …"` with the line's text after
   `SKIPPED — ` — and command flows still run; the `trap:` lines are context for the steps below.
   The script absent → go on ([checks-verification.md](checks-verification.md) §7).
   No pool contract → `node .claude/lib/runtime-walk/walk.mjs skip --walk A/walk.json
   --results RES --keys app --reason "no env_pool contract"`. Screens present but the visual lane
   not adopted (`.claude/regression.json` without `visual.config` / `visual.spec` /
   `visual.command`) → `walk.mjs skip … --keys look --reason "visual lane not adopted
   (/setup:regression --visual)"`. Then the look delta:
   `node .claude/lib/runtime-walk/walk.mjs delta --base <gate base>` — exit 4
   (`look: no change against the base`, the working tree's state equals the base tree's,
   uncommitted and untracked files included) → `walk.mjs skip … --keys look --reason "no change
   against the base"`.
3. **Look, base** (screens, the lane, a contract, a delta):
   `node .claude/lib/runtime-walk/walk.mjs base --sha <gate base>` → `base: <dir> @ <sha>` (exit 5
   `SKIPPED — base worktree busy` → skip the look with that reason). The capture directory is
   `$(git rev-parse --absolute-git-dir)/runtime-walk/captures/<key>`, key from
   `node .claude/lib/regression/visual-walk.mjs key --base <sha> --walk A/walk.json`; its
   `capture.json` with `"complete": true` is reused as it is. Otherwise reserve the base:
   `P="${HARNESS_MAIN:-$(git rev-parse --show-toplevel)}/.claude/lib/env-pool/env-pool.sh"`, then
   `bash "$P" reserve --clone <base dir> --what <label>-base` (admission as
   [local-env-pool.md](local-env-pool.md) §3 step 2 — in a lead run the busy question is asked once
   and its answer covers both reservations), then
   `node .claude/lib/regression/visual-walk.mjs capture --url <slot url> --walk A/walk.json --out <capture dir> --slot <n> --qa-env .claude/qa-env.json`,
   then `bash "$P" held <token>` (≠ 0 → delete `<capture dir>/capture.json`: never reused, the
   look skipped with `reservation lost (time limit)`), then `bash "$P" release <token>`. Finally
   `walk.mjs base-release`. A base slot that does not start → skip the look with
   `base environment did not start: <reason>`; the head walk goes on.
4. **Head** (page or endpoint flows, repros or screens that are not skipped): reserve with
   `bash "$P" reserve --clone <this checkout> --what <label>` — never a running app. In this order:
   - screens: `node .claude/lib/regression/visual-walk.mjs compare --url <slot url> --walk A/walk.json --out <capture dir> --results RES --slot <n> --qa-env .claude/qa-env.json`
     — on fresh data, before anything writes; a different slot than the capture's exits 3 with
     `base captured on slot <m>, head on slot <n>` and writes the skipped results itself;
   - when `qa-env.json → runtime_walk.server_log` is set: `walk.mjs log-mark --file <log, {slot}
     substituted>` → the offset;
   - each page flow and page repro: one script per observation key (`F<n>.action`, `F<n>.edge`,
     `R<n>.action`) from [Page flows](#page-flows--the-qa-verify-skeleton-with-exactly-four-declared-deltas),
     run one at a time;
   - `node .claude/lib/runtime-walk/walk.mjs run --walk A/walk.json --results RES --url <slot url>`
     (endpoint flows and endpoint repros);
   - `walk.mjs log-read --file <log> --from <offset> --walk A/walk.json --results RES --qa-env .claude/qa-env.json`;
   - `bash "$P" held <token>` — ≠ 0 → delete the head's results and
     `walk.mjs skip … --keys app --reason "reservation lost (time limit)"`;
   - `bash "$P" release <token>` — on every exit, a `FAIL` included.
   A reservation that does not come (exit 3–6, the TeamLead chose not to wait) →
   `walk.mjs skip … --keys app --reason "<the pool's reason>"`.
5. **Commands.** `node .claude/lib/runtime-walk/walk.mjs run --walk A/walk.json --results RES` (no
   `--url`, no reservation): each command runs in a disposable copy of the tree under review
   (tracked and untracked, not ignored, uncommitted changes included; a fresh git work tree with
   every copied file in one commit — no history, no remote) with only `PATH`, `LANG`, a fresh
   `HOME` and `TMPDIR`, and `PYTHONDONTWRITEBYTECODE=1` — no state override reaches it, and
   a relative write lands in the copy (a write through a linked directory: see below). The
   step-4 run with `--url` runs the endpoints only; this run, without it, runs the commands only.
   **Installed dependencies.** Every directory of the checkout that git reports as ignored
   (`git ls-files -o -i --exclude-standard --directory`), is a directory or a link to one, and
   is named `node_modules` or holds a `pyvenv.cfg` (a virtualenv) at its top is
   linked, not copied, into the copy at the same path and excluded there, so a command resolves
   its dependencies as in the checkout and a dependency the checkout lacks still fails as a
   `FINDING`. Limits: a command that writes or deletes inside a linked directory (an install, a
   tool cache) changes the checkout's installed dependencies, and a write through a link inside
   it reaches that link's target — a workspace package's tracked files in the checkout; a
   workspace package or an editable install reached through a linked directory
   runs the checkout's code, so a command that rebuilds one in the copy and imports it by name
   sees the checkout's version; a virtualenv inside a directory an ignore pattern matches as a
   whole (git does not list inside it), a dependency directory holding tracked files, and
   dependencies under `HOME` are not linked.
6. **Repros.** Before the verdict, write each repro's "before" — see [Repro](#repro).
7. **Verdict.** `node .claude/lib/runtime-walk/walk.mjs verdict --walk A/walk.json --results RES
   --qa-env .claude/qa-env.json --started "<head slot <n> <url> from <checkout> @ <sha> (+
   uncommitted); base slot <n> <url> from base worktree @ <sha> | commands only>" --environment
   "<slot <n> <url> | checkout (commands only)>"` — copy its lines **verbatim** into the gate
   report. Every expected observation of the section gets a row: `ok`, `FINDING`, or
   `not run — <reason>` (no result file, unreadable, another walk's result, a skip).

## Page flows — the /qa-verify skeleton with exactly four declared deltas

A page flow is a script written from the `/qa-verify` skeleton (`.claude/commands/qa-verify.md`,
the block between `<!-- qa-script:begin -->` and `<!-- qa-script:end -->`), named
`A/<key>.mjs` and run as its Driver `script` rules say — `node --no-global-search-paths <script>
> RES/<key>.json`, one at a time, the Bash timeout = the hard limit + 30000 ms. Every Driver
`script` rule holds: an isolated context, `qa-env.json → browser_launch`, the action and navigation
timeouts, the hard-limit timer, the main-response check, the mount predicate. `TARGET` = the slot
URL + the entry path. The walk adapts the skeleton in **exactly four declared deltas**:

- **(a) Error listeners before the first navigation.** Right after `newPage()`:
  `page.on('console')`, `page.on('pageerror')`, `page.on('requestfailed')` and
  `page.on('response')` each push `{kind, phase, text}` into `result.errors` — `kind` `console`
  (error messages), `warning` (console warnings), `pageerror`, `requestfailed`, `response` (status
  ≥ 400 only, text `<status> <METHOD> <url>`); `phase` is `entry` until the action starts, then
  `action` or `edge`.
- **(b) The observation block** replaces the skeleton's observe block: the flow's action steps,
  then the assertion of its expected result (the `expect` text). The edge runs in a fresh context
  with the same steps up to its own action.
- **(c) The result object** gains `walk` (the walk file's `id`), `key`, `surface: "page"`,
  `expected`, `actual`, `ok` and `expected_statuses` (the statuses the `expect` names — an edge's
  422 is not counted as an unexpected response), and keeps `step` at the failing step in the
  `catch` (store `result.failed_step = result.step` before the skeleton sets `close`) — a launch
  failure is `not run`, any other error a finding.
- **(d) `EXPECT_HTTP_ERROR` stays `false`.** Once the slot answered its readiness check, a failing
  entry navigation (status ≥ 400, a wrong final URL, a throw on first render) is a finding, not
  "unreachable" — that is the defect a repro that opens a page exists to show.

## Repro

A repro's "before" is the coder's line `red before green: <test> — yes — <failure>`
(`/execute` → Tests Added; in a team: the run notes' `## Unattended decisions`). Write `<failure>`
as the first line of `RES/R<n>.before.txt`; no such line → write nothing (`before: not recorded`).
The walk never checks out the base to re-run the defect; its "after" is the walk's own result.

## Config

`qa-env.json → runtime_walk` (read from this checkout):

| Key | Does | Default |
|---|---|---|
| `server_log` | path template of the slot app's log, relative to the main checkout, `{slot}` substituted; lines appended during the walk that match the pattern are findings | `""` → `server log not watched — runtime_walk.server_log not set` |
| `server_error_pattern` | the regex a log line must match | `\b(ERROR|FATAL|Unhandled|Traceback)\b` |
| `asset_hosts` | hosts a screen may load assets from besides the slot's exact origin | `[]` |
| `ignore_errors` | regexes of known noise that an unchanged app shows too; each match is listed as ignored context, never dropped silently | `[]` |

## Report

`walk.mjs verdict` prints, in this order:

```
Runtime smoke: <PASS | WARN | FAIL | SKIPPED — <reason>>
Screen: <entries walked>
Environment: <slot <n> <url> | checkout (commands only)>
Walk: started — head slot <n> <url> from <checkout> @ <sha> (+ uncommitted); base slot <n> <url> from base worktree @ <sha> | commands only
Walk: F1 page /orders/new — action → expected 201 … · actual 500 at POST http://127.0.0.1:4001/api/orders, body … — FINDING
Walk: F1 edge — expected 422 … · actual 422 — ok
Walk: F2 endpoint POST /api/orders — action → not run — no result file
Walk: R1 repro AC-3 — before: <red failure> · after: total "12.50" — ok
Walk: errors — console 1 new, failed requests 0, responses ≥400 1 unexpected, server log not watched — runtime_walk.server_log not set; ignored 2 (runtime_walk.ignore_errors)
Walk: error — <verbatim message, one per counted error>
Walk: ignored — <verbatim message, one per message runtime_walk.ignore_errors matched>
Walk: S1 /orders — desktop-chrome same · mobile-safari same
Walk: S2 /orders/new — desktop-chrome differs outside form .summary-card (<n> px, diff <path>) · mobile-safari same — FINDING
Walk: summary — walked <f> flows · <s> screens · <k> findings[ — <first finding>]
```

| Observation | Verdict |
|---|---|
| An unmet expectation, an unexpected response ≥ 400, a new uncaught error, a server-log error | `FAIL` — Critical |
| A screen `differs` outside the planned change | `FAIL` — High |
| A new console warning | `WARN` |
| A part that did not run (no slot, no lane, slot mismatch, no result file, a screen `error` / `missing` / not comparable) | `not run` — the step at best `WARN` |
| Nothing ran at all | `SKIPPED — <the shared reason, else "nothing ran">` |

## Fallback: reload smoke

The reload smoke runs when the plan has no walk (above) and the **Runtime smoke** paragraph of
`CLAUDE.md → Validation` applies.

### When the smoke applies

Both must hold, or the step is `SKIPPED`:

1. The change touches the project's UI paths (`{ui-paths}` in the Validation paragraph — e.g.
   `src/components`, `app/lib/pages`). A change confined to pure logic has nothing to show here.
2. An app is reachable — the running app (solo, as today: browser: Playwright MCP +
   `qa-env.json → local_url`; non-browser: an inspector connection — `qa-runtime-app.md.example`),
   or a slot of the environment pool ([local-env-pool.md](local-env-pool.md) →
   Reserving for a check); in team mode only a slot. With a slot, its URL is the base of every
   step below, `held` is checked before the report and the slot is released on every exit — the
   procedure is there.

**A missing device or server is `SKIPPED`, never `FAIL`.** That is an environment gap, not a
defect in the change. A gate that fails there makes Validation unpassable on a machine that
cannot run the app.

**Never report a pass when the check did not run.** `SKIPPED` with the reason named is the
honest verdict — a distinct state, not a lesser `PASS`.

### Procedure

0. **Traps.** Before the baseline — for a pool slot, before reserving — run
   `bash .claude/lib/checks-verification.sh traps --env <local | slot | deployed>` (the environment
   the check will use). A `SKIPPED — trap: …` line is the verdict, reported verbatim as
   `Runtime smoke: SKIPPED — trap: …`; the `trap:` lines are context for the steps below. The script
   absent → go on ([checks-verification.md](checks-verification.md) §7).
1. **Baseline.** Read the errors already present (browser: console errors + failed requests;
   app: runtime-error list) and clear or note them. **Keep the list** — context for the report,
   never a finding.
2. **Be on the screen being judged.** Reloading a screen nobody is looking at proves nothing.
   App elsewhere → navigate per the recipe, or `SKIPPED — app is on <screen>, change targets
   <screen>`.
3. **Reload** (browser: page reload; app: hot reload). A reload that cannot apply the change —
   `const` values, DI graph, entry point, build-time config — proves nothing: ask for a full
   restart or report `SKIPPED` quoting why. Reload rejected → `SKIPPED` with the message.
   - Source edits reach a running dev server through reload/HMR (the step above). **Serve/build
     config edits do not** — asset globs, proxy rules, env, `project.json`/`vite.config`-class
     files need a restart. When the diff touches such a file, confirm the server was started
     **after** that edit (`lsof -ti:<port>` → process start time vs. the config file's mtime);
     older → `SKIPPED — server predates a config change, restart it`. Never gate ordinary
     source edits on process age.
4. **Read the delta.** Everything raised after the baseline is attributable to the change.
   Confirm the changed subtree is **present** — a component whose render threw is replaced by
   an error boundary or blank, so an absence is a finding, not a quiet pass.
5. **Classify**, quoting framework messages **verbatim**:

| Finding | Verdict |
|---|---|
| New uncaught error / render exception on the edited screen | `FAIL` — Critical |
| Layout overflow / constraint warning introduced by the change | `FAIL` — High |
| Console warning the baseline did not have | `WARN` |
| Pre-existing error unchanged | not a finding; listed as context |

### Smoke report

```
Runtime smoke: [PASS / FAIL / SKIPPED — <reason>]
Screen: <route or screen>   Baseline errors: <N>   New after reload: <M>
<verbatim framework messages, one per line>
```
