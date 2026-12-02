# Reference: QA evidence families

The contract shared by `/qa-verify` (the router) and every verifier it spawns. A spawned sub-agent starts with fresh context and does **not** inherit the router's copy of this file — so each one reads it itself, and this file is the only thing that keeps them speaking the same protocol.

**Section numbering is a public contract.** `.claude/commands/qa-verify.md` and `.claude/agents/qa-contract.md` cite sections as `registry §N`. Do not renumber; append new sections at the end.

**Ownership.** Each `##` heading below is marked `[framework]` or `[project]`. Framework sections (§1, §3, §4, §6, §7) are overwritten wholesale by `/maintain:sync-from-starter`; project sections (§2, §5) are preserved across syncs. See `.claude/starter-sync-playbook.md` → Category B.

---

## 1. The evidence families  `[framework]`

An *evidence family* is the **kind of evidence** an acceptance criterion needs before anyone can say whether it holds. Families are not topics and not components — two ACs about the same button belong to different families when one is proven by reading types and the other only by watching the rendered page.

| Family | What it proves | Canonical verifier | Role |
|---|---|---|---|
| `runtime / behavior` | The system, when exercised, produces the required observable outcome — a returned value, a written record, a status code, a side effect | `qa-runtime` | verifier |
| `runtime-UI + a11y` | The rendered interface presents and behaves as required, including the accessibility tree, focus order and announced state | `qa-runtime-ui` | verifier |
| `design parity` | The implemented UI matches its reference design — spacing, type scale, tokens, states | `qa-design-parity` | collector |
| `contract / type / boundary` | Statically provable structure — exported surface, type contracts, layer/dependency direction, payload boundaries | `qa-contract` | verifier |
| `config / external` | Required configuration, environment wiring, or an integration with a system outside this repo is present and correctly addressed | `qa-config` | collector |
| `cross-device / viewport` | The rendered surface behaves as required at every width tier and under the input modality a real device carries — breakpoint layout, tap-target size, a `hover:`/`pointer:` branch, a `matchMedia` switch | `qa-runtime-device` | verifier |

**Role** is what the verifier is *allowed to conclude*:

- `verifier` — may decide the criterion autonomously **in this repo**, because the evidence is fully observable here.
- `collector` — gathers and presents evidence but must not emit `PASS` on its own; its rows arrive at the matrix as `NEEDS-HUMAN` unless a human judges them. Design parity ends in a human eye; `config / external` ends in a system this repo cannot reach.

`cross-device / viewport` is a sibling of `runtime-UI + a11y`, not a replacement: the latter judges the rendered surface, the former judges it **at every width and under a coarse pointer**.

### Tier coverage is split by input modality

A device profile carries `hover: none` at every width; a desktop context carries `hover: hover` at every width. So coverage is split by **modality**, one lane each: `qa-runtime-device` sweeps the touch-plausible tiers (`qa-env.json → touch_sweep_widths`), `qa-runtime-ui` sweeps the pointer tiers (`qa-env.json → pointer_sweep_widths`). One width per tier, taken at the tier's **lower edge** — where its `min-width` query first fires and the layout is tightest, which is where overflow and truncation actually break. A second width inside the same tier fires an identical set of queries and proves nothing new. Never produce a fictional combination — a touch device at a desktop width, or a mouse at a phone width: a `hover:`- or `pointer:`-gated branch judged on the wrong lane is a **guaranteed false FAIL**, because the branch under test never activates there.

### 1a. Project extensions  `[project]`

Add stack-specific families here. They participate in classification (§3), the roster (§2) and the merge rule (§6) exactly like framework families.

> Worked example — a family a web project would add:
>
> | Family | What it proves | Canonical verifier | Role |
> |---|---|---|---|
> | `SSR / hydration` | Server-rendered markup and the client hydration pass agree; no hydration mismatch, no client-only state assumed on the server | `qa-hydration` | verifier |
>
> SSR/hydration is deliberately **not** a framework family. This template also serves CLIs, libraries and backend services, and shipping it as framework would make every such project carry a row it can never fill — a permanently empty row reads as an unchecked gap rather than an inapplicable one.

*(Currently no project extensions are defined for this repo.)*

---

## 2. Verifier roster  `[project]`

Family → the verifier that owns it → the **execution lane** it must run in.

| Family | Verifier | Lane | Required tooling |
|---|---|---|---|
| `runtime / behavior` | `qa-runtime` | S | browser automation |
| `runtime-UI + a11y` | `qa-runtime-ui` | S | Playwright resolvable from the project (driver `script`) or browser automation (drivers `mcp`, `subagent`) |
| `design parity` | `qa-design-parity` | I | design-tool MCP |
| `contract / type / boundary` | `qa-contract` | P | none — filesystem only |
| `config / external` | `qa-config` | P | none — filesystem only |
| `cross-device / viewport` | `qa-runtime-device` | S | browser automation (device-mode server, `qa-env.json → device_mcp_server`) |

**Lanes** — forced by hard constraints, not by taste:

| Lane | Meaning | Why it exists |
|---|---|---|
| `P` | Parallel sub-agent, browser-free, non-mutating | Nothing it touches is a singleton, so any number may run at once |
| `S` | Sequential, owns the single browser / running app / working tree — the `qa-runtime-ui` binding observes in the main session by default (driver `script` or `mcp`) and is spawned only under driver `subagent`; other bindings in this lane (device, app) spawn as before | A browser session and a working tree are singletons; two concurrent drivers corrupt each other's evidence |
| `I` | Inline in the parent session | Some MCP servers (design tools, trackers) exist only in the parent session and are unreachable from a spawned sub-agent |

**The main-session browser lane.** For the rows the roster binds to `qa-runtime-ui`, `qa-env.json → browser_driver` decides who observes: `script` (the default — one self-terminating Playwright script per row, run with the project's own Playwright and kept under `artifacts_dir/<run>/`), `mcp` (the main session drives the browser MCP), or `subagent` (the agent is spawned). `script` falls back to `mcp`, then to `NEEDS-HUMAN`; an explicit `mcp` or `subagent` does not fall back. The observation rules are `qa-runtime-ui.md`'s under every driver; the procedure is `/qa-verify` → Phase 2 → Lane S. Families bound to another verifier keep their lane.

**Build status is derived, never declared here.** There is deliberately **no build-status column** in the table above. `/qa-verify` derives it in Phase 0 from an injected `ls .claude/agents/qa-*.md` and treats any family whose canonical verifier is absent from that listing as guarded. A hand-maintained column can lie at exactly the moment the guard exists to fire — the router spawns an agent whose file does not exist and the run errors out. The roster names the *intended* verifier; whether it *exists* is a fact read off the filesystem.

**Required tooling is a class, not a product.** The column names the *kind* of capability a family needs — "browser automation", "design-tool MCP" — never a specific server, so a project that swaps one browser MCP for another does not have to edit this table. It is checked at dispatch time exactly as build status is, and against the same principle: **a present agent file with an absent tool is the worst state in the system**, because the agent still produces a confident row that reads as observed evidence. When the class is unreachable this session, the family resolves to `NEEDS-HUMAN` (`design parity`: `not-verified`) with the missing class named — never to a pass, and never by spawning the agent anyway.

At the time of writing, `qa-contract` and `qa-runtime-ui` are built. The other three rows are declared and guarded — their ACs route to `NEEDS-HUMAN` with the missing verifier named.

**Non-browser apps (mobile / desktop / TUI) — tiers of running-app evidence.** When Lane S observes an app through an app-level MCP instead of a browser (archetype: `.claude/agents/qa-runtime-app.md.example`), the verifier must state which tier it ran in, per row:

| Tier | Needs | What it can settle |
|---|---|---|
| **1 — inspection** | the app running + an inspector connection | rendered element tree, runtime errors, device screenshots — *state*, never *change* |
| **2 — interaction** | Tier 1 + a driver extension (`qa-env.json → local_serve_command_tier1` starts the app *without* it; the default `local_serve_command` starts it *with* it, or vice-versa — the project decides) | tap · scroll · text entry · wait-for · semantics finders · before/after deltas |

A criterion that can only be settled by *doing something* to the app is `NEEDS-HUMAN` while the driver is absent — never a `PASS` inferred from the static tree. The verifier detects its own tier (a driver health call) and stamps it in every row's `notes`; a matrix row without a tier is not attributable. `MOUNT_TARGETS` for such apps is a navigation recipe, not a URL. **A Tier-2 run is worth more than its verdict**: the recorded call sequence is promotable into a regression test — a web app through `/regression-tests author --from-qa`; a non-browser app's sequence stays a manual hand-off to the developer (the regression kit is web-only).

---

## 3. Semantic classification signals  `[framework]`

**Classification is semantic reasoning, never keyword matching.** Do not implement, and do not imitate, `if AC contains "aria" → a11y`. An AC reading *"the API must not return the provider's raw `aria_label` field"* is a `contract / type / boundary` criterion despite the word. Ask what evidence would settle the criterion, then pick the family that produces it.

**One AC may map to several families**, and each mapping gets **its own row** with the same `ac_id`. Rows are merged only at the very end, per §6.

| Family | Reason toward it when the criterion… |
|---|---|
| `runtime / behavior` | asserts an outcome that only appears when something is executed — a value returned, a record written, an email queued, a status code, an idempotent retry, a rate limit. The proof is an observation of a run, not a reading of the source |
| `runtime-UI + a11y` | asserts what a person perceives or can operate — visible state, focus movement, keyboard reachability, screen-reader announcement, an error shown near its field. The proof requires a rendered tree |
| `design parity` | asserts likeness to a reference — spacing, scale, token, state styling, "matches the design". The proof is a comparison against an artifact outside the code |
| `contract / type / boundary` | asserts a structural fact provable without running anything — what a module exports, which types cross a boundary, which layer may import which, where an error type is constructed, whether an external payload shape leaks past its adapter |
| `config / external` | asserts something about an environment, a credential, a feature flag, a deployment target, or a third-party system's behaviour. The proof is partly or wholly outside this repo |
| `cross-device / viewport` | asserts behaviour that depends on **viewport width or input modality** — layout at a given breakpoint, touch-target size, a `hover:`/`pointer:` branch, a `matchMedia`-driven switch. The boundary against `runtime-UI + a11y`: that family answers *does it render correctly*, this family answers *at every width and on touch* |

**An AC that maps to no family is a legitimate outcome.** *"The code should be maintainable"* carries no evidence family at all. It gets one row with `family: "(unclassifiable)"` and `verdict: "NEEDS-HUMAN"`, and a note saying it carries no evidence family. Do **not** stretch a classification to fit — a forced family produces a confident answer to a question nobody asked.

---

## 4. Worked examples  `[framework]`

**Example A — single family, resolves cleanly.**

> AC-3: *"`createInvoice` must never accept a raw Stripe `PaymentIntent`; it takes the mapped domain `Payment` type."*

One family: `contract / type / boundary` — the claim is settled by reading the signature and the call sites, with nothing executed. One row, dispatched to `qa-contract` in lane P:

```json
[{ "ac_id": "AC-3", "family": "contract / type / boundary", "agent": "qa-contract",
   "verdict": "PASS",
   "methods": ["signature read at src/billing/invoice.ts:41", "call-site sweep: rg 'createInvoice\\(' → 4 hits, all pass Payment"],
   "evidence": ["createInvoice(p: Payment): Invoice — no Stripe type in the signature", "no PaymentIntent import in src/billing/"],
   "artifacts": [], "notes": "" }]
```

Merged verdict for AC-3: `PASS`.

**Example B — multi-family, one verifier unbuilt.**

> AC-7: *"The failed-payment banner shows the provider's decline reason and is announced to screen readers."*

Two families, two rows, same `ac_id`:

- `contract / type / boundary` — is the decline reason actually carried through to the component's props, or dropped at the adapter? Provable statically → `qa-contract`, lane P → returns `PASS`.
- `runtime-UI + a11y` — is it announced? Provable only against a rendered accessibility tree → `qa-runtime-ui`, which is **not present** in the Phase-0 listing → the row is guarded before anything is spawned:

```json
[{ "ac_id": "AC-7", "family": "runtime-UI + a11y", "agent": "(none)",
   "verdict": "NEEDS-HUMAN", "methods": [], "evidence": [], "artifacts": [],
   "notes": "canonical verifier qa-runtime-ui is not built in this repo — no row may be decided from static evidence alone" }]
```

Merged verdict for AC-7: **`NEEDS-HUMAN`** — the `PASS` does not carry the criterion, because it answers only half of it. **Both source rows survive into the matrix**; the merge produces an additional verdict, it never replaces the evidence that produced it.

---

## 5. Not observable in this repo  `[project]`

Criteria that **cannot** be settled here, whatever the family says. A match means the row is `NEEDS-HUMAN` with the entry's reason quoted — regardless of what any verifier would otherwise have concluded. This list exists to make a guessed `PASS` structurally impossible rather than a matter of the verifier's diligence.

| Pattern of criterion | Why it is not observable here | What would make it observable |
|---|---|---|
| *(template)* `<the shape of criterion this covers>` | `<the concrete missing capability — tooling, access, or environment>` | `<what would have to exist>` |
| Pixel-level visual difference from an accepted baseline — across environments, for an environment with no accepted baselines, or under another renderer than the baselines' | The visual lane compares one environment against its own baselines under the renderer that produced them; other cases have no baseline to compare with | /regression-tests visual update + accept on that environment and renderer (regression.md §13) |
| *(non-browser apps)* Content inside an embedded webview | The inspector sees one platform-view node with no children | A browser-automation lane pointed at the embedded page's URL |
| *(non-browser apps)* What a screen reader actually announces | A semantics/accessibility label being present and reachable is provable; VoiceOver / TalkBack output is not | A manual assistive-technology pass |
| *(non-browser apps)* Behaviour that exists only in a release build | QA runs debug/profile builds; stripped, obfuscated or flag-gated release paths never execute | A release-build QA target in `qa-env.json` |
| Behaviour gated by a remote feature flag or config the QA environment cannot toggle | The verifier observes whatever the flag currently serves; it cannot prove the other branch | A flag-override mechanism reachable from the QA build |
| iOS-Safari-only behaviour — `100vh` vs `dvh`/`svh` under collapsing browser chrome, `env(safe-area-inset-*)`, momentum scrolling, input-focus auto-zoom, `position: fixed` with the soft keyboard open | An automation engine's WebKit is not iOS Safari and cannot be made into it; the device lane emulates a viewport and a pointer, not the OS | A manual pass on a physical iOS device |
| Cross-engine (WebKit / Firefox) rendering deltas — "renders identically in Safari/Firefox" | Both QA browser lanes run one engine by design | An engine-matrix suite in CI |

**Absence must be proven.** Before any *"X does not exist"* claim — a missing export, an absent config key, an unimplemented handler — **enumerate the search surface you actually checked and cite it**: the globs, the commands, the paths. A bare "not found" is not presentable evidence. An absence claim resting on a **single** method is downgraded by the router's self-audit (`/qa-verify` Phase 2.5), and the downgrade is logged in the row's `notes`. Two traps in particular:

- `rg` honours `.gitignore` — a gitignored file (`.env`, build output) reports a **false absence**. Use `rg --no-ignore` or `ls`/`test -e` for those.
- A symbol may be re-exported, aliased, or generated. Search the barrel/entry point and the generator output, not only the file you expected it in.

---

## 6. Canonical output contract  `[framework]`

Every verifier ends its turn with **only** this JSON array — no prose before or after it. One object per `ac_id` it was handed, echoing the ids exactly as given.

```json
[
  {
    "ac_id": "AC-1",
    "family": "contract / type / boundary",
    "agent": "qa-contract",
    "verdict": "PASS",
    "methods": ["<one entry per independent method used, each naming what it inspected>"],
    "evidence": ["<concrete observed values — a signature, a line, a returned status — not a conclusion>"],
    "artifacts": ["<path to a file or capture backing the row; [] if none>"],
    "notes": "<caveats, downgrade trail, or why the verdict is what it is>"
  }
]
```

**Field rules:**

| Field | Rule |
|---|---|
| `ac_id` | Exactly as handed in. Never renumbered, never invented. The join key for the whole run |
| `family` | One of §1 / §1a, or `"(unclassifiable)"` |
| `agent` | The verifier's own name, or `"(none)"` for a row decided by the router (guarded or unclassifiable) |
| `verdict` | Exactly one of `PASS` · `FAIL` · `NEEDS-HUMAN`. No other value, no qualifiers |
| `methods` | One entry per **independent** method. Two greps over the same file are one method. This array is what the router's self-audit counts |
| `evidence` | Observed values, quoted. *"The signature is `createInvoice(p: Payment)`"* is evidence; *"the type is correct"* is not |
| `artifacts` | Paths only. Never inline a screenshot or a dump |
| `severity` | **Present only when `verdict` is `FAIL`; absent otherwise** — not `null`, not `""`. One of `blocker` · `major` · `minor`. A schema that *usually* carries a field produces rows that cannot be counted, and the blocker tally is a count |
| `notes` | Empty string when there is nothing to say. Always present |

**Multi-family merge rule.** When one `ac_id` has several rows, the merged verdict is the **worst** across them, in this order:

`FAIL` › `NEEDS-HUMAN` › `PASS`

- Any `FAIL` → merged `FAIL`, carrying the highest severity among the failing rows.
- Else any `NEEDS-HUMAN` → merged `NEEDS-HUMAN`. A `PASS` from another family never rescues it: that `PASS` answered a different question.
- Only all-`PASS` → merged `PASS`.

**Both source rows always survive into the matrix.** The merge adds a verdict; it never replaces or hides the rows that produced it.

---

## 7. Router dispositions and the run record  `[framework]`

### 7a. Dispositions

Verifiers return only §6 verdicts (`PASS` · `FAIL` · `NEEDS-HUMAN`) and never these. The router assigns three more:

| Disposition | Meaning | Assigned when |
|---|---|---|
| `CITED` | The criterion's static part is taken from a met row of the task ledger in a merged PR's `## QA` section | Only for a `contract / type / boundary` row whose criterion matches a `met` row of a `present` ledger (`/qa-verify` Phase 0 steps 1c and 4b); never for another family, never over registry §5 or an earlier QA `FAIL`; a run without a ledger never writes it |
| `DEFERRED → <KEY>` | The criterion cannot be settled until ticket `<KEY>` lands | The Operator confirms it for a `NEEDS-HUMAN` row in the one-pass decision; with no ticket to name, the row stays `NEEDS-HUMAN` |
| `ENV` | A failure whose cause is shown to be the environment, not the ticket's code | Only under the command's environment-evidence rule (`/qa-verify` Step 0.76 row 3 or its feature-path rule, Phase 2.5 question 4); without that evidence the row stays `FAIL` |

`DEFERRED` comes only from the Operator's one-pass decision on a `NEEDS-HUMAN` row — no key named, the row stays `NEEDS-HUMAN`. `CITED` and `ENV` are written only by a command step that states their evidence rule; a revision of the command without that step never writes them.

Merge order for one criterion: `FAIL` › `ENV` › `NEEDS-HUMAN` › `DEFERRED` › `PASS` / `CITED`.

Carried forms (re-check only): `PASS (carried from <YYYY-MM-DD>)` and `CITED (carried from <YYYY-MM-DD>)`.

In a deferral-result record (`/qa-verify` → deferrals) any disposition may carry `(carried from <YYYY-MM-DD>)`; elsewhere only `PASS` and `CITED` are carried, plus a charged feature-path `FAIL` (§7b).

### 7b. The record

One record per ticket per run, in exactly this shape:

```markdown
## QA verification — <ticket or feature title>

- Run: <UTC date> · <first | re-check of <date> | light> · group: <keys, or single>
- Environment: <host> (<reason>) · build: <sha | skew state>
- Criteria from: <ticket description | spec path> (<n> criteria)

### Criteria
- <id> [<fp>] — PASS — <family> — <observed value, one line>
- <id> [<fp>] — FAIL / <blocker|major|minor> — <family> — <observed value; the clause it contradicts>
- <id> [<fp>] — CITED — task ledger: met (PR #<n>)
- <id> [<fp>] — DEFERRED → <KEY> — <what must land there first>
- <id> [<fp>] — ENV — <what in the environment is not ready, and how that was shown>
- <id> [<fp>] — NEEDS-HUMAN — <reason>

### Feature path
- F1 — PASS — <steps in one line> (<from spec … | derived>)

### Outside the criteria
- <observation, with the ticket it concerns when known>

**Blockers: <n>.** <Acceptable — move the ticket yourself | Not acceptable | Not verifiable now — environment>
qa-verify:v1 record run=<utc> ticket=<KEY> mode=<first|recheck|light> group=<id|-> build=<sha|-> pass=<n> fail=<n> cited=<n> deferred=<n> env=<n> needs-human=<n>
```

Rules:

- Headings and one-level bullets only — no table, no task list (`jira-mcp-atlassian.md` §3).
- `<UTC date>` and every `<date>` are `YYYY-MM-DD`; `run=` is `YYYYMMDDTHHMMSSZ`, the run's start.
- One row per criterion, carrying its merged disposition (§7a merge order); `<family>` names the deciding family, several families joined with ` + `. A criterion carries more than one row (same id and fp) only where the command says so — readers group rows by fp. The one such place: a criterion with a `CITED` row and observed families carries the `CITED` row plus one row with its observed merged disposition (`/qa-verify` Phase 3); history comparisons count that pair as one criterion.
- `### Feature path` and `### Outside the criteria` are always present; an empty one holds `- none`. A single-ticket run writes `- none` under `### Feature path`, unless it carries an open charged feature-path `FAIL` (next rule).
- **Feature-path rows:** `- F<n> — <disposition>[ (carried from <YYYY-MM-DD>)][ / <severity>] — <steps, one line> (<from spec <path> | from epic <KEY> | derived>)[ — charged to <KEY>[+<KEY>…] (group <id>)]`. One row per F step on every ticket of the group. Feature-path rows are not fingerprinted and not in the marker counts. A feature-path `FAIL` counts in `Blockers` only on the tickets it is charged to. `(group <id>)` names the group that observed the row and travels with every carry. **A charged `FAIL` is carried** on that ticket's later records by any run whose group does not contain every key of `(group <id>)`; only a group run containing all of them, which derives and verifies the feature path again, replaces it.
- **A deferral-result record** (the verdict of a deferred row, posted on its source by another ticket's run) is a re-check-form record with `build=-`: it mixes observations from different builds. Its `### Outside the criteria` holds `<ids> verified in the run of group <group id> on record <comment id>` — the tracker comment id of the record it was built on. It is valid only while that base is the record candidate immediately before it on the ticket; another record posted in between (an ordinary re-check, a sibling result) makes it invalid — an older format, so the next run is a full run.
- The verdict line: `<n>` = `FAIL` rows with severity `blocker`. `n ≥ 1` → `Not acceptable`; `n = 0` and at least one `ENV` row → `Not verifiable now — environment`; otherwise `Acceptable — move the ticket yourself`. The three texts are fixed. "Acceptable" means nothing was found that stops the ticket, not that every criterion was observed — the `NEEDS-HUMAN` rows say what is left.
- The marker is the last line; fields in exactly that order, single spaces. Counts are **rows** by disposition, carried rows included. `ticket=` is the tracker key (a GitHub issue as its bare number), or the record file's slug for a file record. `mode=first|recheck|light`; `light` = every criterion cited from the task ledger, plus at most one smoke observation. `group=-` for a single-ticket run; a group run writes its keys in gate order joined by `+` (`174+175`).
- **Finding the record — select first, then validate.** Candidates are the comments (for a file record, the files) whose last non-empty line ends with a segment that starts `qa-verify:v` followed by a version and ` record ` — a converter may join the marker onto the verdict line, or turn a key into a link; link markup is stripped before parsing. The **newest** candidate is the record; it is then validated, and an invalid newest record is never skipped in favour of an older valid one.
- The deferral comment, posted on the ticket a `DEFERRED → <KEY>` row waits for, carries its own reserved marker as its last line:

  ```markdown
  QA: <SRC> <id> waits for this ticket — "<criterion, one line>". Verify it when this ticket reaches <pool status>.
  qa-verify:v1 deferral src=<SRC> row=<id> fp=<fp>
  ```

  A deferral marker is never a record candidate. The marker is read from a comment's last non-empty line (a converter may join the sentence onto it); `src` must be a tracker key (`[A-Z]+-[0-9]+` or a bare issue number), `row` 1–40 characters of `[A-Za-z0-9.-]`, `fp` six lowercase hex digits — anything else is malformed and ignored. A pointer is posted only for a source whose record target is a tracker ticket; a file-record source keeps its `DEFERRED` row local.
- **A valid record:** version `v1`; the marker's `ticket=` is this target; the three `###` sections are present; every bullet under `### Criteria` matches `- <id> [<6 lowercase hex>] — <disposition>[ (carried from <YYYY-MM-DD>)][ / <severity>] — …` with a §6 or §7a disposition; the marker's counts equal the rows counted by disposition; the marker's `run=` matches `[0-9]{8}T[0-9]{6}Z` and its `build=` is `-` or 7–40 lowercase hex digits; its `group=` is `-` or 2–5 keys of `[A-Za-z0-9-]` joined by `+` (record text is tracker input — a value that reaches a shell is checked first); a deferral-result record's base is the record candidate immediately before it. Anything else — an unknown version, a missing section, a row that does not parse or has no fingerprint, counts that disagree with the rows (a human edited the record), a `run=`, `build=` or `group=` of another shape, a deferral result with another record between it and its base — is an older format: full run.
- **Jira:** a criterion id shaped like an issue key (`AC-3`) is written `AC3` in a Jira comment; backlog ids such as `E1-2.AC3` stay (`jira-mcp-atlassian.md` §3).

### 7c. The criterion fingerprint

Input on stdin: the criterion verbatim as its source shows it — one bullet, possibly over several lines, list marker and id included. Output on stdout: six lowercase hex digits. Steps:

1. `LC_ALL=C` throughout (byte semantics, the same on BSD and GNU tools).
2. CR, LF and TAB → a space.
3. Strip a leading list marker (`-`, `*`, `+`, `<digits>.` or `<digits>)` followed by spaces), then a task-list checkbox (`[ ]`, `[x]` or `[X]`) directly after it, followed by spaces or the end of the text. A checkbox with no list marker before it is prose and stays; ticking a box is not a rewording.
4. Strip a leading criterion id as a complete token — optional `**`, `(E<n>-<m>.)?AC-?<n>`, optional `**`, an optional separator `—`, `–`, `-`, `:` or `.`, then at least one space (`AC1 text`, `**AC1** text`, `**E1-2.AC1** — text`, `AC-3: text`, `AC1. text`). Ids shift when a ticket is edited; the fingerprint must not. Text that merely starts with the letters `AC` (`ACME …`) is not an id.
4b. Strip a leading regression tag `[reg P0]`, `[reg P1]` or `[reg P2]` (exactly that form) followed by spaces or the end of the text. The tag is regression metadata (`regression.md` §7), not wording: adding, changing or removing it is no rewording. Any other bracket text stays.
5. Split the text into code spans by backtick **runs** — a run of N backticks opens a span that only a run of exactly N closes (so ``` ``a`b`` ``` is one span); an unclosed run makes the rest a span. **Inside a code span every character is kept literally** — only the delimiting runs go; a literal `[KEY](url)` there stays. **Outside**, links `[text](url)` → `text`, then every `*` is deleted, a `~~` pair is deleted (a single `~` stays), and an `_` is deleted unless it sits between two alphanumerics (so `foo_bar` keeps it, `_menu_` loses both).
6. Collapse runs of spaces to one; trim both ends; no trailing newline.
7. SHA-256 of the remaining bytes (`shasum -a 256`, else `sha256sum`); the first six hex digits.

<!-- qa-fingerprint:begin -->
```bash
set -o pipefail
LC_ALL=C tr '\r\n\t' '   ' \
| LC_ALL=C sed -E -e 's/^ *([-*+]|[0-9]+[.)]) +(\[[ xX]\]( +|$))?//' \
    -e 's/^\*{0,2}(E[0-9]+-[0-9]+\.)?AC-?[0-9]+\*{0,2}( *(—|–|-|:|\.))? +//' \
    -e 's/^\[reg P[0-2]\]( +|$)//' \
| LC_ALL=C awk 'function prose(s,   m, t, n, j, c, p, q) {
      while (match(s, /\[[^]]*\]\([^)]*\)/)) { m = substr(s, RSTART, RLENGTH)
        s = substr(s, 1, RSTART - 1) substr(m, 2, index(m, "](") - 2) substr(s, RSTART + RLENGTH) }
      t = ""; n = length(s)
      for (j = 1; j <= n; j++) { c = substr(s, j, 1)
        if (c == "*") continue
        if (c == "~" && substr(s, j + 1, 1) == "~") { j++; continue }
        if (c == "_") { p = (j > 1) ? substr(s, j - 1, 1) : ""; q = substr(s, j + 1, 1)
          if (!(p ~ /[[:alnum:]]/ && q ~ /[[:alnum:]]/)) continue }
        t = t c }
      return t }
    { o = ""; buf = ""; code = 0; i = 1; n = length($0)
      while (i <= n) { c = substr($0, i, 1)
        if (c != "`") { buf = buf c; i++; continue }
        k = i; while (k <= n && substr($0, k, 1) == "`") k++
        run = k - i; i = k
        if (!code) { o = o prose(buf); buf = ""; code = run }
        else if (run == code) { o = o buf; buf = ""; code = 0 }
        else { buf = buf substr($0, i - run, run) } }
      o = o (code ? buf : prose(buf))
      print o }' \
| LC_ALL=C sed -E -e 's/  */ /g' -e 's/^ //' -e 's/ $//' \
| LC_ALL=C tr -d '\n' \
| { if command -v shasum >/dev/null 2>&1; then shasum -a 256; else sha256sum; fi; } \
| cut -c1-6
```
<!-- qa-fingerprint:end -->

How to run it: extract the block **once** into a file with the anchored extractor `awk '/^<!-- qa-fingerprint:end -->$/{exit} f; /^<!-- qa-fingerprint:begin -->$/{f=1}' .agents/reference/qa-evidence-families.md | sed '/^```/d' > <scratchpad>/qa-fp.sh` (the markers match only as whole lines, so this sentence, which quotes them inside backticks, is never a start or an end; extraction stops at the end marker) and feed each criterion file to the whole block with `bash <scratchpad>/qa-fp.sh < <criterion file>` — never paste the block and append `< file` (that redirects only the final `cut`), and never pass criterion text through a shell argument (quotes and backticks would break it).

- Case is kept: a changed letter case is a rewording.
- Identical text in two criteria gives one fingerprint; re-check treats that as ambiguous.
- `set -o pipefail` makes a failing stage fail the whole block.
- `/qa-verify` Phase 0 step 1b checks the result at runtime before anything uses a fingerprint.

### 7d. The pre-merge ledger record (`qa-ledger:v1`)

`/check-implementation` Step 3a (solo, and team QA inside it) writes the gate's full acceptance
ledger to `.agents/qa/<plan basename>` — one file per checked plan, committed with the change,
overwritten on every run (git history keeps the older ones). Exactly this shape:

```markdown
## QA ledger — <plan title>

- Run: <UTC date> · <solo | team <team> run <run> attempt <n>>
- Build: <HEAD sha> · <clean | uncommitted changes> · state <12 hex>
- Environment: checkout (<solo | team clone>) — no host[ · runtime check on slot <slot name> at <url>]
- Criteria from: <plan path> (<n> criteria)

### Criteria
- <id> [<fp>] — <met | unconfirmed | deferred | unmet> — <proof kind[ + proof kind]> — <evidence>[ — source <run id> · build <sha> · env <name>]

### Checks
- Runtime check: <the report line's value>
- Design comparison: <the report line's value>
- Code gate: <APPROVE | WARN> · Tests: <the gate's counts>

### Runtime walk
- Walk: <each line of the final gate pass's Walk: block>

qa-ledger:v1 record run=<YYYYMMDDTHHMMSSZ> plan=<plan basename> state=<12 hex> build=<40 hex> met=<n> unconfirmed=<n> deferred=<n> unmet=<n>
```

Rules:

- One row per active criterion, in the gate's final `### Acceptance Criteria` order; `<id>` is the
  gate's id, a decorated duplicate `<id> (k)` included (team-mode.md §7).
- `<fp>` is the §7c fingerprint of the plan's criterion bullet (id included, its nested `Proof:`
  items left out), computed with the extracted §7c block — the same text `/qa-verify` Phase 0 step
  1c fingerprints from a ledger row.
- `<proof kind>` is the plan's `Proof:` kind (`static`, `test`, `scenario`, `manual`, `none`),
  several joined with ` + `; on a legacy plan with no `Proof:` line anywhere, or for a criterion
  without a valid `Proof:` line of its own, it is the kind the gate judged the row by, suffixed
  ` (inferred)` — never an invented declaration.
- `<evidence>` is the gate row's evidence verbatim. A proof the gate ran on this checkout takes the
  `Build:` line. A row whose evidence is `green run <run id>` (a `Proof: scenario` run recorded on
  this machine) adds `— source <run id> · build <sha> · env <name>` from that run's record, the same
  run id; a `deferred` scenario keeps its id and reason with no suffix, and a criterion met by its
  test keeps the test's evidence. A runtime check made on an environment-pool slot names the slot
  and URL on the `Environment:` line.
- `### Runtime walk` is optional, present only when the gate ran the walk
  (`runtime-smoke.md` → The walk): the final pass's `Walk:` block, each line as `- Walk: …`, after
  `### Checks`. `check` refuses it before `### Checks` and any line in it that is not `- Walk: …`.
- **The tree-state id** — `bash .claude/lib/qa-ledger.sh state [<rev>]`: SHA-256 over the
  `LC_ALL=C`-sorted `<mode> <object id> <path>` lines of every file of the working tree (tracked and
  untracked, not ignored; blob ids by `git hash-object` without `-w`, a symlink by its exact link
  text, a clean submodule by its checked-out `HEAD`) or of `<rev>`'s tree (`git ls-tree -r`), first
  12 hex digits. The same content gives the same id in a working tree and in the commit that
  records it, on any machine. It exits 2 with the reason, never an id, for a path containing a
  newline, an untracked nested repository, a submodule that is dirty or not initialized, and a path
  with an external filter driver (refused before any hashing, so no driver runs).
- **The post-check set** — `.agents/qa/`, `.agents/memory/` and `docs/coding-standards.md` — is left
  out of the id: exactly what may change after QA (the record itself; the wrapup's memory commit
  and its accepted standards item, team-mode.md §6; solo `/commit`'s memory checkpoint). Any other
  change changes the id; that is the invalidation. **A proof may not rest on the set:** a row whose
  text names a path in it would stay valid after that file changed, so `check` refuses the record
  (`row <id> cites <path>, outside the tree state`), and Step 3a writes none for such a criterion.
- **Validity** — `bash .claude/lib/qa-ledger.sh check <file> [--rev <rev>] [--plan <plan basename>]`:
  the heading, the four header bullets, `### Criteria` before `### Checks`, the three `### Checks`
  lines, every row in the grammar above, `(<n> criteria)` equal to the rows, the `Build:` line's
  sha and state equal to the marker's `build=` and `state=`, the marker's `plan=` equal to the
  `Criteria from:` basename, the record's own name under `.agents/qa/` and `--plan`, a `green run`
  row's source suffix, the marker as the last non-empty line in exactly that form with its counts
  equal to the rows by result, and its `state=` equal to `state [<rev>]`. Exit 0
  `valid state=<id>` · 1 `invalid — <reason>` · 2 could not run. An unknown `qa-ledger:v<N>`, a
  missing marker or any other shape is `invalid` — never a partial read.
- `bash .claude/lib/qa-ledger.sh target <plan basename>` prints `.agents/qa/<plan basename>` only
  when that path is safe to write or delete (no symlinked `.agents`, `.agents/qa` or leaf, the
  directory inside the checkout, an existing leaf a `qa-ledger` record); Step 3a writes and deletes
  only a path it prints.
- **The reader** — `/qa-verify` Step 0.75 → Task ledger, per merged PR: `S` = the merge's second
  parent, else the merge itself; the PR's records are the files under `.agents/qa/` that
  `git diff --name-only --diff-filter=d M^1...S` lists (a deleted record is no record). Exactly one,
  `check … --rev S` valid and no `unmet` row → it is the PR's ledger, matched by backlog id, else by
  its own `[<fp>]`; invalid, an unknown version, an `unmet` row, several records, a record that does
  not match the PR's `Record:` pointer, or a PR whose `## QA` says `Record: none — <reason>` →
  the PR's ledger is `unreadable` (a full check). Only a confirmed absence — a PR whose `## QA` names
  no `Record:` line — falls back to the prose reader.
- Citation is unchanged: `CITED` stays limited by §7a, and a record's `met` row is cited exactly as a
  prose `met` row. A `qa-ledger` row is a pre-merge check of the checkout, never a QA observation.

### 7e. The feature-group record

Written by `/qa-verify batch` (the feature check across merged tickets): one file per feature group
per run, `.agents/handoffs/qa-feature-<run>-<n>.md` — `<n>` the group's ordinal among the groups the
gate approved, `<m>` (the `Run:` line) their number; an existing file is never overwritten (`-2`,
`-3` appended). The file is the record: nothing is posted on a ticket. It records flows walked on
the merged build, not criteria — each ticket's criteria were proven before its merge.

```markdown
## QA feature check — group <group id>

- Run: <UTC date> · batch <from sha7>..<to sha7> on <L> · group <n> of <m>
- Environment: <host stamp> · build: <sha | skew state>
- Tickets: <KEY> (<plan basename>, merge <sha7>)[, …] — in merge order

### Flows
- <KEY>:<F|R><n> [<fp>] — <PASS | FAIL / <severity> | ENV | NEEDS-HUMAN> — <family> — <observed, one line>[ — <bug>]

### Feature path
- F<n> — <disposition>[ / <severity>] — <steps, one line> (<from spec <path> | from epic <KEY> | derived>)[ — charged to <KEY>[+<KEY>…] (group <id>)][ — <bug>]

### Outside the flows
- <KEY>: no walk — <none — <why> | no RUNTIME WALK section | malformed: <line> | no plan>
- scenario <ID> covers <KEY> — /regression-tests run

**Failed flows: <n>.** <Nothing failed — the group holds together | Bugs to file: <n> | Not verifiable now — environment>
qa-verify:v1 feature run=<utc> line=<L> from=<40 hex> to=<40 hex> group=<id> build=<sha|-> pass=<n> fail=<n> env=<n> needs-human=<n>
```

Rules:

- Headings and one-level bullets only (§7b). The three `###` sections are always present; an empty
  one holds `- none`.
- Dispositions are `PASS`, `FAIL`, `ENV` and `NEEDS-HUMAN` only — no `CITED`, no `DEFERRED`, no
  carried form: a batch observes, it never cites or defers.
- `<fp>` is §7c over the walk entry bullet verbatim; a feature-path row is fingerprinted over its
  steps text where a bug needs it.
- `<bug>` — the row's bug, one of: `bug #<n>` (opened by this run) · `bug #<n> (exists)` (an open
  bug from an earlier run) · `bug #<n> (new — regression of closed #<c>)` ·
  `bug #<n> (exists — regression of closed #<c>)` · `bug #<c> (closed <reason> — left for the Operator)` ·
  `bug <KEY> (closed — left for the Operator)` (Jira) · `bug lookup failed — <line>` ·
  `bug lookup changed — <prepared line> → <fresh line | create found #<n>>` (the tracker moved
  between the approval and `Post`; nothing was posted, the draft waits for the next run). A record
  written before the closed-hit check (#446) used `(exists)` for a closed issue too; old records
  are never rewritten.
- `<KEY>` is the ticket key (a GitHub issue as its bare number), else the plan's basename without
  `.md`, else `c<sha7>` of the unit's commit. A unit with two plans keys its rows
  `<KEY>:<plan stem>:<F|R><n>`.
- `group=` is 1–5 keys of `[A-Za-z0-9._-]` joined by `+`; `run=` is `YYYYMMDDTHHMMSSZ`; `from=` and
  `to=` are full commit ids — a `--spec` run has no range and writes `from=-` (and `-` for
  `<from sha7>`); `build=` is `-` or 7–40 lowercase hex digits.
- The verdict line: `Bugs to file: <n>` when `fail` > 0; `Not verifiable now — environment` when no
  `FAIL` and at least one `ENV`; otherwise `Nothing failed — the group holds together`. `<n>` in
  `Failed flows` is the `FAIL` rows of `### Flows` plus `### Feature path`.
- The marker is the last line; its counts are the rows of `### Flows` plus `### Feature path` by
  disposition. **A feature marker is never a record candidate** — §7b selection takes only
  ` record ` markers, so a ticket's record history never sees it. The default `from` of the next
  batch is the `to=` of this machine's newest complete run — a record for each group `1` to `<m>`,
  one `to=` — that was not a `--spec` run (`.claude/lib/qa-batch.mjs`): an interrupted run or a
  `--spec` run leaves the baseline where it was. The resolver's clean-tree check ignores these
  records, so a clone without the handoffs exclude still runs the next batch.
- **The walk-row evidence rule.** A walk observation's `expect` is a literal clause (a status,
  `exit <n>`, `contains`) and its result quotes the observed value. A failed observation runs once
  more — the ticket's walk again into a second results directory, a page script as `-2`. `FAIL`
  only when both runs fail the same clause; this meets Phase 2.5 question 1 for a walk row. One
  failure of two is `NEEDS-HUMAN — failed once of two runs`. The pre-merge record's
  `### Runtime walk` line for the same key is quoted as `passed at delivery <S7>` or
  `not walked at delivery` — context, never a verdict.
- **The bug ticket** of a `FAIL` row, opened only after the group's approval:

  ```markdown
  QA feature check (/qa-verify batch) — run <run> on <L> at <to sha7>, group <group id>.

  Flow: <the walk entry bullet verbatim | F<n>: <steps>>
  Expected: <clause> · Observed (twice): <observed>
  Host: <stamp> · build: <sha|->
  Crosses: <#n, #n | KEY-1, KEY-2>
  Record: <working file path> (local to the machine that ran it)

  [Regression of #<c> (closed as completed).]
  Follow-up of <parent> · origin <origin>
  qa-verify:v1 bug row=<row id> fp=<fp>[ after=<c>]
  ```

  `<row id>` is `<KEY>:<F|R><n>`, or `F<n>@<group id>` for a feature-path row. The marker is
  run-independent and the last line; `team-tracker.sh create-followup` matches it over every issue,
  open and closed, so B6 first reads the chain with `team-tracker.sh marker-chain` before the
  approval. An open hit is `bug #<n> (exists)`, nothing drafted. A hit closed as completed — a
  fixed bug that fails again — gets a new bug whose body carries the `Regression of` line and whose
  marker carries ` after=<c>`; a regression bug closed as completed in turn is walked past, so the
  new bug follows the newest closed issue of the chain. A hit closed for any other reason
  (`not_planned`, `duplicate`, none) is left for the Operator — a triage closure is no fix, and
  refiling it would reopen a decision. The command never reopens an issue. The `Follow-up of` line is omitted when the parent is not a tracker key. Title:
  `QA feature check: <row id> fails on <L> — <entry, ≤ 60 chars>`.
