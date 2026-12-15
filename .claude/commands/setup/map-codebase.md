---
description: Bootstrap the full AI knowledge layer for a large existing codebase — fan-out comprehension → architecture.md + reconstructed PRD → refresh-brief → create-CLAUDE_MD
---

# /setup:map-codebase — Brownfield Comprehension Orchestrator

Make this template's AI workflow usable inside a **large existing codebase that never had AI** (tutorial Scenario 4: existing project / brownfield). One run drives the entire brownfield Phase-1 bootstrap: it comprehends the code at scale via a parallel fan-out, then produces `architecture.md` + a reconstructed `docs/PRD.md`, and cascades into `/maintain:refresh-brief` and `/setup:create-CLAUDE_MD`.

**Anti-flooding principle:** the analysis sub-agents return **distilled structured summaries (~1-2k each), never raw source**. The aggregator only ever holds summaries — so codebase size scales the *number of agents*, not the context. The heavy parallel work runs inside the `Workflow` script [`.claude/workflows/map-codebase.js`](../../workflows/map-codebase.js); **this command owns interaction (two checkpoints) and sequencing (the cascade)** because `Workflow` is non-interactive and has no filesystem access.

> Running this command is itself the explicit opt-in to multi-agent orchestration — it is allowed to invoke the `Workflow` tool.

---

## Preconditions

- Must be a git repository. If not → stop: "Not a git repo — initialize first."
- **Worktree redirect.** If running inside an ephemeral git worktree (`git rev-parse --git-dir` ≠ `git rev-parse --git-common-dir`), redirect all output to the **main repo root** (parent of `--git-common-dir`). Otherwise `architecture.md`/`docs/PRD.md` land in a worktree destroyed when the session ends — taking the knowledge layer with it. (Practice borrowed from Understand-Anything.)
- **If the codebase is small** (rough guide: < ~50 source files after filtering) → stop and recommend: "Codebase is small enough — run `/setup:create-CLAUDE_MD` directly; fan-out is unnecessary." Do not spin up the Workflow for a tiny repo.
- **Loader Convention:** if project context isn't primed in this session, ask the user to run `/prime` first. Do NOT re-load `CLAUDE.md` / `architecture.md` / `project-brief.md` here.

---

## Phase 0 — Scan & filter (deterministic, no LLM)

Build the work-list cheaply with shell tools. *(These steps are deliberately NOT done by an LLM — pure rule-lookup over the file tree would be billed at LLM rates and add minutes of latency; this is the UA lesson. Determinism throughout: sort paths with a stable order; on any per-file read/stat failure, warn loudly and drop that file, never abort the scan.)*

1. **Enumerate (NUL-safe)** — `git ls-files -z -co --exclude-standard` (NUL-terminated; the `-z` matters — without it paths with emoji/CJK/accents get C-escaped and silently dropped). Respects `.gitignore`. If not a git repo, fall back to a recursive walk that hard-skips `node_modules/ .git/ .svn/ .hg/ __pycache__/` before any other filtering.
2. **Ignore config (auto-generate + review).** Ensure `.claude/map-codebase-ignore` exists. If absent, generate a **starter** from `.gitignore` (minus built-in defaults) plus detected excludable dirs (`tests/ __tests__/ fixtures/ docs/ examples/ scripts/ migrations/`), with all lines **commented out** and a header explaining `!`-negation, grouped under four commented section headers: **secrets** (active, never a candidate — no analyzer should even attempt the read), **generated artifacts** (codegen output, no design intent to extract), **platform projects & binary assets** (with `!` re-includes for the few config files worth a look, e.g. build flavors), **review at Checkpoint 1** (candidates such as `tools/`, docs generators, test dirs). The user reviews/uncomments it at Checkpoint 1. Apply built-in defaults + this file (negation supported) to filter the enumeration.
3. **Detect stack(s), workspaces & deployable units** — read root manifests (`package.json`, `pyproject.toml`, `go.mod`, `pom.xml`/`build.gradle*`, `Cargo.toml`, `*.csproj`, `pubspec.yaml`, …). **Monorepo:** detect workspaces (`pnpm-workspace.yaml`, `turbo.json`, Nx, Cargo/Gradle multi-module) and partition by package FIRST. Note **deployable-unit signals** (`Dockerfile`, `docker-compose*.yml`, per-service manifests/entrypoints, `k8s/`) — feeds `serviceInterface.isService` + topology.
4. **Categorize every kept file** (priority-ordered, specific→general; UA taxonomy): `code | config | docs | infra | data | script | markup`. Rules: `LICENSE`→code · infrastructure files → **infra** (`node .claude/lib/infra-facts.mjs route` decides, step 6) · `*.sql`/`.prisma`/`.graphql`/`.proto`/schema·model defs→**data** · `README*`/`docs/`/`*.md`/ADRs→**docs** · shell→script · the rest of source→**code**.
5. **Drop the noise** (SKIP): tests (`*test*`,`*spec*`,`__tests__/`,`e2e/`), **migration history** (incremental `migrations/` files) + seeds, generated/vendored (`*.min.*`, lockfiles, `*_pb2.py`, `*.generated.*`, codegen), framework boilerplate, assets/binaries. Note: keep **consolidated** schema (`schema.prisma`, `db/schema.rb`) — that's `data`, not migration history.
6. **Route categories:** `code`+`data`(schema/model) → **modules**; `docs` → `docFiles`; infra, `config` and `script` → write the kept list to a scratch file NUL-delimited (as `git ls-files -z` gave it; the same for the final approved list and the `--keep` list) and run `node .claude/lib/infra-facts.mjs route --files-from <list> --repo <root>`; its `infraFiles` (each `{path, kind}`, capped at 60 by kind priority) is the **preview** for Checkpoint 1, its `skipped` counts (secret / config / script) and `truncated` join the skip report, `droppedNotFile` is reported. `.env` files are never routed; env templates are, for key names only. `docFiles` also gains `CLAUDE.md`, `AGENTS.md` and the `.agents/memory/patterns.md` / `decisions.md` whose `status:` is not `empty` — prose rules to compare with the code, read for comparison only.
7. **Coarse import graph + in-degree** (the light neighborMap). Grep import/require/use/include statements across `code` files and map each resolved target to its owning module → build `module → {imports:[modules], importedBy:[modules]}`. Compute **in-degree** (how many modules import it); flag the top modules (high in-degree) as `isCore=true`. Within each module, **prioritize** files by incoming-import count when capping.
8. **Partition into modules** — group by directory/package; record each module's directories as `roots` (a merged module has several). **Cap files per module** (≤ ~25 high-signal); on overflow keep the top by in-degree and note the truncation (loud).
9. **Grounding capture** (UA practice): `readmeHead` = first ~3000 chars of `README*`; primary manifest content; `entryPoint` = first match of common patterns (`src/index.*`,`src/main.*`,`main.py`,`manage.py`,`app.py`,`main.go`,`cmd/*/main.go`,`src/main.rs`,`Program.cs`,`index.php`, …).
10. **Skip report** — counts + reasons (e.g. "4,180 skipped: 3,100 tests, 900 generated, 180 vendored").
11. **Seed preflight** — `.agents/reference/coding-standards.md.example` exists with four `## ` sections, else stop before any fan-out: "seed missing — sync `.agents/reference/coding-standards.md.example` from the starter, then rerun".

Produce: `modules = [{ name, files, imports, importedBy, isCore, roots }]`, `docFiles`, `infraFiles` (preview, with kinds), `readmeHead`, `entryPoint`, and the skip report.

---

## 🛑 Checkpoint 1 — confirm scope

Present, via `AskUserQuestion`:
- the modules to be analyzed (count + names; flag `isCore` hubs),
- the **skip-list with reasons** (loud — never let a silent cap read as "analyzed everything"),
- the infrastructure files by kind (preview), with the route's skip counts and any truncation;
- if `.claude/map-codebase-ignore` was just auto-generated, point the user at it to **review/uncomment** exclusions before the scan is final,
- options to **include** skipped categories/modules or **exclude** some,
- **recommended default = the computed partition**.

Wait for approval. Only then spend tokens on the fan-out.

After the scope edits, rerun `infra-facts.mjs route` over the final approved list (the list the config scan below uses), with `--keep <list>` naming the infrastructure files the Operator explicitly included at this checkpoint (the cap never cuts them; a refusal over the cap → show it and ask which to drop); that output is the final `infraFiles` manifest — pass it to the Workflow and to the renderer, never the preview. Report its `truncated` list again.

---

## Config scan (deterministic)

Write the approved file list (the Phase-0 enumeration after the ignore file and the Checkpoint-1
changes) to a scratch file, one path per line, then run
`node .claude/lib/standards-tools.mjs scan --repo <root> --files-from <list>` and keep its JSON as
`toolScan`. It lists what each lint / format / analyzer / compiler config enforces and which script,
hook or CI run checks it (harness paths ignored, nothing outside the repo opened) — the only source of
`Enforced by: tool` rules.

---

## Phase 1-3 — Invoke the Workflow

Call the **`Workflow`** tool via **`scriptPath`** (a `name:`-based call depends on a named-workflow
registry that is not guaranteed to resolve `map-codebase` at runtime; `scriptPath` is self-contained):

```
Workflow({
  scriptPath: '.claude/workflows/map-codebase.js',
  args: {
    modules:     <approved partition — each { name, files, imports, importedBy, isCore, roots }>,
    docFiles:    <discovered docs/ADRs>,
    infraFiles:  <the final route manifest — each { path, kind }>,
    readmeHead:  '<first ~3000 chars of README, for analyzer grounding>',
    entryPoint:  '<detected entry point, or empty>',
    today:       '<inject today's date, YYYY-MM-DD>',   // the script cannot call new Date()
    projectName: '<detected from manifest, else the repo dir name>',
    toolScan:    <the scan JSON>,
    root:        '<absolute analyzed checkout>',   // only when the session's cwd is not the analyzed root; file lists stay repo-relative
  }
})
```

> **`args` MUST be a real JSON value, never a JSON-encoded string.** Pass `modules` (and every
> other field) as the actual array/object/string — `args: { modules: [ {…}, {…} ], … }`, NOT
> `args: '{"modules": …}'`. The Workflow tool delivers `args` to the script verbatim as structured
> data; a stringified blob arrives as `typeof args === "string"`, so `args.modules` is `undefined`
> and the script's `modules.length === 0` guard aborts the run with a misleading "No modules" error.
> This is a call-site contract. The script still tolerates a stringified payload (it parses **only**
> when `typeof args === "string"`, and a malformed blob throws) because that shape was observed in
> practice — the tolerance is a safety net, not permission to pass a string.

The script fans out one `module-analyzer` per module (parallel, capped concurrency, schema-validated summaries), then synthesizes — **from the summaries only, never re-reading source** — an architecture body and a reconstructed-PRD body, and one standards synthesizer drafts the coding standards, which the script checks against the analyzers' observations. It returns `{ architectureBody, prdBody, unanalyzed, analyzed, total, standardsDraft, rejected, writtenNotFollowed, toolsNamedNotPresent, standardsSkipped }` (plus `standardsInputChars`) and `infraAnalysis` — always `{ readerStatus, facts }` (`ok`, `failed` or `skipped`). Track progress in `/workflows`.

When the Workflow returns `error` with `modules = []` (every module was excluded) — whatever `infraAnalysis.readerStatus` is (`skipped` renders the ten defaults under "no infrastructure files routed") — run item 3a, then only the infrastructure part of Checkpoint 2, then stop — never 3b (no pointer, no index row), no architecture, PRD or standards write, no cascade. Report it as an infrastructure-only run.

---

## Write artifacts

**Preamble strip (apply to every `*Body` before writing).** A synthesizer occasionally prefixes its
output with a conversational lead-in ("I'll synthesize the architecture.md body…", "Let me work
through…") instead of starting at the first heading. Before persisting any body, check its first
non-empty line: if it does **not** start with `#` (a heading) or `>` (the PRD banner blockquote),
drop every leading line until the first line that does. This guarantees artifacts begin at their
real content (`## Source layout`, `## Entities`, or the PRD banner), not at a model aside.

On return:

1. **`.agents/memory/architecture.md`** — write `architectureBody` (after the preamble strip) with this frontmatter (matches `/setup:create-CLAUDE_MD`'s format), then the body:
   ```yaml
   ---
   status: populated
   populated_by: /setup:map-codebase
   description: Cross-cutting map of the repository — directory structure, file roles, naming rules
   ---
   ```
2. **`docs/PRD.md`** — write `prdBody` (create `docs/` if absent).
   - **Guard:** if `docs/PRD.md` already exists, write `docs/PRD.reconstructed.md` instead and flag it — never clobber an existing PRD.
3. **`.agents/memory/domain/data-model.md`** — only if `hasDataModel` (i.e. `dataModelBody` is non-empty): write it with frontmatter:
   ```yaml
   ---
   status: populated
   populated_by: /setup:map-codebase
   description: Database/persistence schema — entities, fields, relations extracted from the codebase
   ---
   ```
   Then add a brief **`## Data Model`** section to `architecture.md` that points to it: "Persistence schema: see [domain/data-model.md](domain/data-model.md)." If `hasDataModel` is false, skip both (the project has no detected persistence layer) and say so in the report.
3a. **`.agents/memory/domain/infrastructure.md`** — every run: write `infraAnalysis` and the final manifest to scratch files, run `node .claude/lib/infra-facts.mjs render --analysis <f> --infra-files <f> --repo <analyzed checkout> --out-root <destination root> --date <today>`; keep its summary (`path`, `sha256`, `reconstructed`, counts, `dropped`, `uncited`, `unknownItems` with ids). `reconstructed: true` → the draft is `docs/infrastructure.reconstructed.md`: say so loudly; the existing file stays the record until a person reconciles it. Exit 2 → report the message; nothing was written.
   Branch on the render result: exit 0 → its summary feeds Checkpoint 2 and its `--update` pass; exit 2 (refused — a collision, an unsafe output) → no current-run file exists: Checkpoint 2 shows the refusal instead of unknowns and runs no `--update`; item 3b still follows its own rule below.
3b. **`## Infrastructure` pointer** — whenever this run wrote `architecture.md` (item 1) and `.agents/memory/domain/infrastructure.md` exists after item 3a, whatever the render's exit (written now, or kept from before — a draft or a collision leaves the canonical file in place, and item 1 has just replaced the old pointer): add a brief **`## Infrastructure`** section to it: `Existing infrastructure — every fact with its source and status: see [domain/infrastructure.md](domain/infrastructure.md).` and one `When to Read` row to the project's `.agents/memory/index.md`: `| Infrastructure, hosting, CI/CD, environments, deploy | domain/infrastructure.md |` (skip the row when already present).
4. **Seed knowledge layers from `docsAnalysis`** (only the non-empty parts):
   - **`.agents/memory/decisions.md`** — for each `documentedDecisions` entry, **append** (newest at end) an entry in the file's format (`## [<date>] <title>` + **Chosen/Why/Consequences**), tagged `(imported from ADR: <source>)`. These are real, sourced decisions — appropriate to seed at brownfield bootstrap; they are reviewable at Checkpoint 2.
   - **`.agents/memory/patterns.md`** — for each `documentedPatterns` entry whose `kind` is `trap` or `note`, **append** in the patterns format, tagged with its `source`. A `kind: rule` entry feeds the standards synthesis only, never `patterns.md`.
   - Never append an entry whose `source` is under `.agents/memory/` — it was read from memory for comparison (the same rule holds for `decisions.md`).
   - Infrastructure facts go only to `domain/infrastructure.md` (item 3a); the architecture synthesizer uses the routed, well-formed `found` facts (not yet checked on disk — that is the renderer's check) for Topology and the Map only.
   - If `docsAnalysis` is null (no docs/ADRs found), skip and note it in the report.
5. **Coding standards** — when `standardsDraft` is non-null or `toolScan` has a tool with `enforced: true`: write the draft and the scan to scratch files and run `node .claude/lib/coding-standards-render.mjs render --draft <f> --scan <f> --repo <analyzed checkout> --out-root <destination root> --date <today> --by /setup:map-codebase` (`--out-root` = the main repo root under the worktree redirect, else the same root; without a draft: `--tools-only` in place of `--draft <f>`). With a draft, also pass `--files-from <the approved file list of the config scan> --modules <the approved modules JSON>`: the renderer searches the whole list for the consumers of the draft's `helperCandidates` — helpers whose call sites lie outside the module samples — and writes a helper row for each used from at least two other modules, every consumer `path:line` checked on disk (`helperSearch` in its summary: the consumers found and the result per candidate). It re-checks every cited `path:line` on disk, drops what fails, and writes `docs/coding-standards.md` with the four sections `## Rules`, `## Shared helpers`, `## One shape per problem`, `## Open — pick one` — or `docs/coding-standards.reconstructed.md` when `docs/coding-standards.md` exists; say which. When nothing survives it writes no file (`path: null`, `notWritten: "nothing survived"`) — report "not written — nothing survived". Exit 2 → report its message and write nothing else for the standards file.
   **Report assembly** (every run, file or not): the scan diagnostics straight from `toolScan` — unwired (tools with `enforced: false`, with their configs), `unattributed`, `notLoaded`, `scopeUnknown`, each config's `notEnforced`, `unparsed`; the workflow's `rejected`, `writtenNotFollowed`, `toolsNamedNotPresent`, `standardsSkipped` (+ `standardsInputChars`); and — only when the renderer ran — its summary (path, counts, `dropped`, `overSoftLimit`). Then reconcile: a documented id of the draft that is in no `renderedDocumentedIds` and only in `dropped` entries joins "written but not followed" with its source and the reason `evidence failed: <drop reason>`.
6. If `unanalyzed` is non-empty, surface those module names **loudly** in the next step.

---

## 🛑 Checkpoint 2 — validate the PRD before it propagates

Present a short summary of `architecture.md` + the path to the written PRD. Ask the user to **review and edit the PRD on disk** (it is inferred from code — code shows *what*, not *why*; `project-brief.md` and `CLAUDE.md` will inherit its content). Confirm to proceed.

Also show the standards file's path (or "not written — <why>"), the rule counts by `Enforced by` (tool / review), the helper rows, the shape rows, the `## Open — pick one` list, and the diagnostics: dropped and rejected items, unwired tools ("configured, no run found — not written as enforced"), unattributed nested configs, config rules a run does not select (`notEnforced`), tools named in docs but absent, `standardsSkipped`, `overSoftLimit`. Ask the user to review the standards file on disk like the PRD.

Also show the infrastructure file's path (or the reconstructed draft), its counts (found / stated / unknown), the dropped facts with reasons, the routed files no fact cites, and **every `unknown` row** with its id (`u<n>` or `d<n>` — item, aspect, who could resolve it). Ask the Operator to answer any they know as `<id>: <fact> — <person or runbook>, <YYYY-MM-DD>`; a person's word is recorded as `stated`, never as verified. Write the answers as a JSON array `[{item, answers: "<id>", fact, who, date}]` (the item of that id) and run `render` again with `--stated <f> --update <the path the first render wrote> --expect-sha <its sha256>`; exit 2 (a missing name or date, or the file changed since) → show the message and ask again or leave those rows `unknown`. Unanswered rows stay `unknown`.

- **Decline / not now** → stop here. `architecture.md` and the PRD are already persisted; the user can resume by running the cascade commands manually.

---

## Phase 4 — Cascade

After approval, run in order:

1. **`/maintain:refresh-brief`** — distills the (now validated) `docs/PRD.md` → `project-brief.md` (+ `business-model.md` if the PRD has pricing).
2. **`/setup:create-CLAUDE_MD`** — consumes the produced `architecture.md` and generates `CLAUDE.md` + project `README.md` (it asks its own git-workflow / language questions). Invoke it **with its step 3.7 skipped** and say so: this run already handled `docs/coding-standards.md`, with or without output.

If a cascade step fails, **stop and report** — the artifacts from earlier phases are already on disk, so nothing is lost; the user reruns the failed step.

---

## Final report

```markdown
## /setup:map-codebase — complete

**Phase-1 AI layer produced:**
- .agents/memory/architecture.md         (status: populated — incl. Topology, Service & Integration Map, Infrastructure pointer)
- .agents/memory/domain/data-model.md    (if persistence detected; else skipped — noted below)
- .agents/memory/domain/infrastructure.md   (<found> found / <stated> stated / <unknown> unknown; dropped <n>; or "draft: docs/infrastructure.reconstructed.md")
- .agents/memory/decisions.md            (+N entries imported from ADRs, if any)
- .agents/memory/patterns.md             (+N entries from docs, if any)
- docs/PRD.md                            (reconstructed — validated at Checkpoint 2)
- docs/coding-standards.md (or .reconstructed.md) — <n> rules (<t> tool / <r> review), <h> helpers, <s> shapes, <o> open
- .agents/memory/project-brief.md        (via /maintain:refresh-brief)
- CLAUDE.md + README.md                  (via /setup:create-CLAUDE_MD)

**Written but not followed:** <rule — source — reason, or none>.
**Tools named in docs, not found:** <tool — source, or none>.
**Infrastructure unknowns:** <item — who could resolve it, or none>.
**Coverage:** analyzed <analyzed>/<total> modules.
**Skipped:** <loud skip stats with reasons>.
**Unanalyzed (if any):** <module names> — rerun or inspect manually.

**Next:** run /prime, then the normal cycle — /brainstorm → /plan-feature → /execute. Optional: `/discover --fault-lines` lists the scope `docs/PRD.md` leaves undecided as owned open questions. When `.agents/tracker-history.json` reads `required`: after the client agreement and `! node .claude/lib/history-index.mjs sync`, run `/setup:distil-history` (the knowledge pass; Checkpoint 2 does not wait for it).
```

---

## Critical rules

- **Never let the aggregator read source** — only the analyzers read files; synthesis works from summaries. This is the scale guarantee.
- **Both checkpoints are command-level** — they cannot live inside the `Workflow` (it is non-interactive).
- **Never overwrite an existing `docs/PRD.md`** — write `docs/PRD.reconstructed.md` instead.
- **Never overwrite an existing `docs/coding-standards.md`** — write `docs/coding-standards.reconstructed.md` instead.
- **Never overwrite an existing `.agents/memory/domain/infrastructure.md`** — the renderer writes `docs/infrastructure.reconstructed.md` and refuses when that draft exists too.
- **No infrastructure fact without a source** — `found` needs a checked `path:line`, `stated` a person or runbook and a date; everything else is `unknown`, never "absent".
- **Every standards entry rests on evidence a script checked;** an `Enforced by: tool` rule only for a tool shown to run.
- **Checkpoint 2 is mandatory before the cascade** — downstream inherits the PRD's inferences.
- **No silent caps** — always report what was skipped/truncated, with counts.
- **`today` must be injected into `args`** — the script cannot call `new Date()`.
