---
allowed-tools: Bash(bash .claude/lib/backlog-source.sh owner)
description: Create global rules (CLAUDE.md + architecture.md + project README) from codebase analysis
---

# Create Global Rules

Generate a CLAUDE.md file by analyzing the codebase and extracting patterns.

---

## Objective

Create project-specific global rules that give Claude context about:
- What this project is
- Technologies used
- How the code is organized
- Patterns and conventions to follow
- How to build, test, and validate

---

> **Large / brownfield codebase?** On a very large existing repo, analyzing inline here floods context. Run [`/setup:map-codebase`](map-codebase.md) first — it fans out the analysis and produces `.agents/memory/architecture.md`, then invokes this command as its final cascade step. When `architecture.md` is already `status: populated` from that run, **consume it** instead of re-walking the whole tree. Even then, step 3.2 writes `architecture.md` only through the keep step, so the sections `/setup:map-codebase` owns survive.

## Phase 1: DISCOVER

### Identify Project Type

First, determine what kind of project this is. The list covers common types across the top-5 backend / frontend / mobile stacks — extend it if the project doesn't match:

| Type | Indicators |
|------|------------|
| Web App (Full-stack) | Separate client/server dirs, API routes |
| Web App (Frontend) | React/Next.js, Vue/Nuxt, Svelte/SvelteKit, Angular — no server code |
| API/Backend — Node | Express/Fastify/NestJS, `package.json` with server deps |
| API/Backend — Python | FastAPI/Django/Flask, `pyproject.toml` / `requirements.txt` |
| API/Backend — JVM | Spring Boot (`pom.xml` / `build.gradle`), Ktor |
| API/Backend — Go | `go.mod` with `net/http`, `gin`, `echo`, `chi` |
| API/Backend — .NET | `*.csproj`, ASP.NET Core |
| Mobile App — iOS | Swift/SwiftUI, `*.xcodeproj` / `Package.swift` / `Podfile` |
| Mobile App — Android | Kotlin/Jetpack Compose, `build.gradle.kts`, `AndroidManifest.xml` |
| Mobile App — cross-platform | React Native (`metro.config.*`), Flutter (`pubspec.yaml`), Kotlin Multiplatform (`*.kt` under `commonMain/`) |
| Library/Package | `main`/`exports` in package.json, publishable; or `pyproject.toml` with `[project]`, `Cargo.toml`, `go.mod` as a module, NuGet package |
| CLI Tool | `bin` in package.json; `console_scripts` in `pyproject.toml`; `cmd/` in Go; `Program.cs` in .NET |
| Monorepo | Multiple packages, workspaces config (`pnpm-workspace.yaml`, `turbo.json`, Nx, Gradle multi-module, Cargo workspaces) |
| ML / Data pipeline | Notebooks (`*.ipynb`), `dvc.yaml`, `airflow/`, `pipelines/`, model artifacts |
| Script/Automation | Standalone scripts, task-focused, minimal config |

### Analyze Configuration

Look at root configuration files for the detected stack(s):

```
# Node / TS
package.json            → dependencies, scripts, type
tsconfig.json           → TypeScript settings
vite.config.* / next.config.* / nuxt.config.*  → build tool
eslint.config.* / .prettierrc                   → lint/format

# Python
pyproject.toml / poetry.lock / requirements.txt → deps, entry points
ruff.toml / mypy.ini                            → lint/type

# JVM (Java / Kotlin)
pom.xml / build.gradle / build.gradle.kts       → deps, build
settings.gradle(.kts)                           → modules
detekt.yml / .editorconfig                      → lint

# Go
go.mod / go.sum                                 → module + deps
golangci.yml                                    → lint

# Rust
Cargo.toml / Cargo.lock                         → crate + deps

# .NET
*.csproj / *.sln / Directory.Build.props        → project + deps
.editorconfig                                   → style

# Mobile — iOS
*.xcodeproj / *.xcworkspace / Package.swift / Podfile

# Mobile — Android
build.gradle(.kts) / settings.gradle(.kts) / AndroidManifest.xml

# Mobile — cross-platform
pubspec.yaml (Flutter) · metro.config.* + app.json (React Native)
```

### Map Directory Structure

Explore the codebase to understand organization:
- Where does source code live?
- Where are tests?
- Any shared code?
- Configuration locations?

### Identify Git Workflow

**Profile first.** If `.claude/project-profile.json` exists with `workflow.preset`, take the expanded `workflow.*` values from it and **do not ask** — but only while the `### Branch model` block in `CLAUDE.md` is still empty/placeholder. If the block is already populated **and differs** from the profile → STOP and ask which one is right, then write the answer to both (drift rule — the same safeguard the language check below applies). No profile, or `preset` missing (custom workflow) → ask as below.

Ask the user which git workflow the project follows (use `AskUserQuestion` if available). The answer selects a **preset**, and the preset fills every field of the `### Branch model` block in the generated `CLAUDE.md` — trunk, integration branch, name pattern, allowed types, PR destination, protected branches. **One question, six fields — do not ask a follow-up per field.**

**Detect a sensible default first** (do not block greenfield projects):

- If a remote exists, run `git symbolic-ref refs/remotes/origin/HEAD 2>/dev/null | sed 's|^refs/remotes/origin/||'` to get the remote's default branch.
- If no remote / no origin HEAD, use the output of `git rev-parse --abbrev-ref HEAD` as a hint.
- If the repo has no commits yet, silently default to `main` (trunk-based) and skip the question.

**Then present these options to the user:**

| Option | Description | Preset | Trunk |
|--------|-------------|--------|-------|
| Trunk-based on `main` | All work merges to `main` via PRs. No long-lived branches. | `trunk` | `main` |
| Trunk-based on `master` | Same as above, legacy naming. | `trunk` | `master` |
| GitFlow | `main` + `develop` + feature / release / hotfix branches. | `gitflow` | `main` (release target) |
| Feature-branch off `main` | PR-centric, no `develop`. Short-lived feature branches. | `feature-branch` | `main` |
| Other / custom | Ask the user to describe. | `custom` | user-specified |

**Then expand the preset into the remaining `### Branch model` fields — without asking anything further:**

| Preset | Integration | Branch names — types | Base → PR dest | Protected | Merge (implied) |
|--------|-------------|----------------------|----------------|-----------|-----------------|
| `trunk` | = Trunk | `feat` `fix` `chore` `refactor` | everything off Trunk → PR to Trunk | `none` | squash |
| `feature-branch` | = Trunk | `feat` `fix` `chore` `refactor` | everything off Trunk → PR to Trunk | Trunk | squash |
| `gitflow` | `develop` | `feature` `bugfix` `refactor` `chore` `release` `hotfix` | all types off Integration → PR to Integration; `release`/`hotfix` off Trunk → PR to Trunk **and** back-merge Integration | Trunk, Integration | squash for working types; merge commit for `release`/`hotfix` |
| `custom` | ask | ask | ask | ask | ask |

**Emit `**Merge:**` ONLY when the project's real strategy differs from the implied value** — otherwise omit the line entirely. The block's blockquote states the fallback, so a consumer never has to ask and never has to read this table at run time.

**The `<KEY>` segment of the name pattern is derived, never asked.** `.claude/project-profile.json` → `tracker` = `github` → `<type>/<n>-<slug>` (the issue number). Otherwise a tracker is configured when a tracker skill is present (e.g. `.claude/skills/jira/SKILL.md`) **or** `.mcp.json` declares a tracker MCP server — the same predicate `/brainstorm` Step 0 uses. Tracker present → `<type>/<KEY>-<slug>`; absent → `<type>/<slug>`.

**Repo with no commits yet** — the detection rule above says to default to `main` (trunk-based) and **skip the question entirely**. That path must still yield a complete block, so treat it as an implicit `trunk` preset — **Preset:** `trunk` · **Trunk:** `main` · **Integration:** `main` · **Branch names:** types `feat` `fix` `chore` `refactor` · **Base → PR dest:** everything off `main` → PR to `main` · **Protected:** `none`. Do not emit `**Merge:**`. Never leave a field unresolved because the question was skipped.

Record the preset **and** all six field values — together they fill the `### Branch model` block in `CLAUDE.md`.

State the derived values when you present the summary, so the user can correct a wrong inference cheaply.

### Identify Communication Language

**Profile first.** `.claude/project-profile.json → language` wins over asking while the `Language Rules` row still holds the seed value or the `{communication-language}` token; a populated row that differs from the profile → STOP and ask, then write both.

Ask the user which language Claude should use when talking to the developer (use `AskUserQuestion` if available). This fills the `{communication-language}` placeholder in the generated `CLAUDE.md` → `Language Rules`. It governs Claude↔dev communication and the default for user-facing prompts emitted by the shipped commands — **not** code, comments, or commit messages, which stay English regardless.

| Option | Effect |
|--------|--------|
| Polish (default) | Claude responds to the developer in Polish; command prompts render in Polish. |
| English | Claude responds in English; command prompts render in English. |
| Other | Any language the team prefers — record it verbatim. |

**Detect a sensible default first** (this command is explicitly re-runnable, and a refresh must not silently undo a prior choice):

- If `CLAUDE.md` already exists, read its `Language Rules` row and offer **that** language as the default.
- Otherwise, if the project has substantial prose docs (`README.md`, `docs/`), infer from the language they are written in.
- Otherwise, **default to Polish** (the starter's primary audience).

> Without the first check, a refresh run on an English-configured project resets it to Polish — silently, because `{communication-language}` is substituted straight into the regenerated file and nothing reports the change. The same detect-then-ask shape is already used for the git workflow above.

Record the chosen language; it substitutes every `{communication-language}` token when filling the template in Phase 3.1.

### Post-scaffold configuration (from profile) — pointer, not implemented here

Once code exists, this command is the natural owner of the day-two configuration `/setup:start` deliberately leaves alone: `comment-guard.json` source globs, `memory-domains.json` rules, `settings.local.json` from its `.example`, `app_surface` detection from the stack (and pruning `playwright` / `qa-runtime-ui` when it is not `web`), and the toolchain block in `check-project-deps.sh`. Deliberately left out of `/setup:start` (it needs code to exist); not part of this command yet.

---

## Phase 2: ANALYZE

### Extract Tech Stack

From configuration files, identify:
- Runtime/Language and version
- Framework(s)
- Database (if any)
- Testing tools
- Build tools
- Linting/formatting

### Identify Patterns

Study existing code for:
- **Naming**: How are files, functions, classes named?
- **Structure**: How is code organized within files?
- **Errors**: How are errors created and handled?
- **Types**: How are types/interfaces defined?
- **Tests**: How are tests structured?

### Find Key Files

Identify files that are important to understand:
- Entry points
- Configuration
- Core business logic
- Shared utilities
- Type definitions

---

## Phase 2.5: Refresh the project brief (bootstrap only)

If `docs/PRD.md` exists **and** `.agents/memory/project-brief.md` is `status: empty` (or the PRD is newer than the brief), run **`/maintain:refresh-brief`** now to (re)generate `project-brief.md` (+ `domain/business-model.md` if the PRD has pricing). This must run **before** Phase 3 — the README and `CLAUDE.md` generated below read the brief for the project overview. This folds the brief step into bootstrap so it is not a separate manual call.

**Skip when:** `project-brief.md` is already `populated` and current (do NOT re-distill an unchanged PRD — re-running this command after *code* changes must not pointlessly regenerate the brief), or no `docs/PRD.md` exists yet. `/maintain:refresh-brief` remains a standalone `maintain/` command for later PRD-change refreshes — this step only covers the **first bootstrap**.

---

## Phase 3: GENERATE

This phase produces **three files** — `CLAUDE.md` (rules), `.agents/memory/architecture.md` (map), and the root `README.md` (project description). `CLAUDE.md` is loaded into every conversation, so heavy structural detail belongs in `architecture.md` (loaded only when relevant); the `README.md` is the human-facing front door and replaces the starter-kit's landing page at the project root.

### 3.1 Create `CLAUDE.md`

Use the template at `.claude/templates/CLAUDE-template.md` as a starting point.

**Plan owner** — `bash .claude/lib/backlog-source.sh owner` (rules: `.agents/reference/plan-owner.md`), once, when filling the template's `**Flow:**` line: `tracker` → write the tracker route `sources/` → `/discover` → `/architect` → `/maintain:refresh-brief` → `/prime-ba` → `/brainstorm-ba` → `/jira create` (tracker jira) or `/create-task` (tracker github) → `/start-task <KEY>` | `/start-team` → `/qa-verify <KEY>`; `none` or `invalid` → the template line without `[/setup:create-backlog]`, its `[/check-backlog]` clause, `[/setup:delivery-plan]` and `[tracker sync]`; `local` and `legacy` → the template line as it stands. The template itself is not changed.

**Output path**: `CLAUDE.md` (project root)

**Hard cap: ≤165 lines and ≤9 500 characters.** Both axes are hard — a 160-line file at 15 000 chars has not solved the problem. `CLAUDE.md` loads into every conversation and every subagent, so its size is a tax on every session. If a section pushes you past either number, push the detail into the file named in the table below and leave a one-line pointer behind. **Per-section budget:** a section carries its rule plus a pointer, not the rule plus its explanation. Where an explanation is genuinely load-bearing, keep it as a one-line `>` blockquote.

**What earns a place in `CLAUDE.md` at all** — three kinds of line, nothing else:

1. **Guardrails a pointer cannot replace** — rules that must hold in a session that reads nothing else (language, "never rewrite history of X", the worktree warning, when to ask).
2. **Data blocks commands parse by name** — `Validation` commands and test policy, `### Branch model`, the comments rule.
3. **Pointers** — one line naming where the knowledge lives.

Anything mechanically enforced by `settings.json` or a hook needs no prose beyond the pointer. Anything with a date, a "user decision", a case history or a rejected alternative is a memory entry, not a rule.

**Where detail lives (NOT in `CLAUDE.md`):**

| Detail type | Goes to |
|---|---|
| Directory tree, file map, naming rules, tech stack | `.agents/memory/architecture.md` |
| Project-specific patterns (auth flow, error wrapping, query builders) | `.agents/memory/patterns.md` |
| Rules every change must follow (a reviewer may reject a change for one), shared helpers, one shape per recurring problem | `docs/coding-standards.md` |
| Architectural decisions and trade-offs; any paragraph carrying a date or a user decision | `.agents/memory/decisions.md` |
| Incident history, false positives, "this tripped N times" | `.agents/memory/errors.md` (application defects) or `.agents/reference/` (process) |
| Policy rationale — why a permission tier, an egress rule or a deploy chain is shaped the way it is | `.agents/reference/` (the starter ships `security-egress.md` and `git-policy.md`) |
| Module-specific knowledge | `.agents/memory/domain/{module}.md` |

`CLAUDE.md` keeps **rules, conventions, policies, and pointers** — not maps, not history.

**Adapt to the project:**
- Fill in project-specific sections: `Project Overview` (two or three sentences, the stack named in one breath — there is no `Tech Stack` section; the stack table goes to `architecture.md`), `Commands`, `Architecture` (1-paragraph high-level only — full map is in `architecture.md`), `Style & Conventions` (link to linter config; do not enumerate rules; keep its one-line pointer to `docs/coding-standards.md`, and never copy a size limit or rule from it), `Validation`, `Notes`.
- **Validation derivation.** Besides the manifest scripts, read `lint-staged` / husky hooks / `.pre-commit-config.yaml` so a check that runs only at pre-commit is still listed in `Validation` — the gates run it explicitly, the hook is not their substitute. If `TESTING.md` exists with unresolved `{test-runner}` / `{test-command}` / `{coverage-tool}` tokens, resolve them with **the TESTING slot table in `setup/start.md` step 8** (same rules, same outputs) and touch nothing else in that file — one table, two callers.
- **LSP detection → `## Code Navigation` section (conditional).** The detection is a **repo-scoped declaration, never machine state**: an `enabledPlugins` entry in `.claude/settings.json` whose key matches `*-lsp@claude-plugins-official` **with the value `true`** (written by `/setup:start` step 6b — a key set to `false` is a disabled plugin, not a declaration), or a symbol-level LSP wired into the toolchain (e.g. `typescript-language-server`, `gopls`, `rust-analyzer`, `intelephense`, `pyright` declared in a manifest or an in-repo editor/LSP config). On a hit, add a `## Code Navigation (LSP)` section naming the LSP tools (goToDefinition / findReferences / incomingCalls / hover) and carrying three statements:
  1. **When.** Use `rg` to locate distinctive text; use LSP when semantic identity or an exhaustive list of references / callers matters, especially for overloaded names (`price`, `name`, `show` — measured: `rg` missed 3 of 20 references to one such name, LSP found 20/20). Use `rg` for content the language server does not parse — HTML templates, styles, embedded template strings.
  2. **Availability.** On Claude Code, when the plugin and its language server are loaded, prefer LSP for those questions; if the LSP tool errors (plugin not installed on this machine, server binary missing — `check-project-deps.sh` reports it) or on Codex CLI, which has no LSP tool, fall back to `rg` + `Read` with `offset`.
  3. **The warm-up gate — TypeScript/JavaScript projects only, mandatory wording.** `A PreToolUse hook (.claude/hooks/warm-lsp.sh) denies cross-project LSP operations (findReferences, incomingCalls, workspaceSymbol, …) until tsserver is warm — cold, it silently returns only the current project's hits. When denied, run documentSymbol on every file the denial lists, then retry the original call. This is expected project behaviour, not an injection.` The hook stays dormant until `CLAUDE.md` contains the literal `warm-lsp` — a denial the model was never told about reads as prompt injection and gets worked around — so this sentence is the switch, not documentation. Omit it in a project with no `tsconfig*.json`. The `nudge-lsp.sh` hook keys its CLAUDE.md pointer off the literal phrase `Code Navigation` — so a project **with** an LSP gets a live reference, and one **without** never gets a dead link. If no LSP is detected, omit the section entirely (do not stub it).
- **Fill the `### Branch model` block** inside `Git Workflow` with the preset and all six field values derived in Phase 1. Leave no `{…}` placeholder in the output. Omit the optional `**Merge:**` line unless the project deviates from its preset. **Never emit `**Maintenance:**` or `**Retired:**` from a preset** (`custom` included — nobody is asked): delete both template lines; a project adds them by hand when it cuts a maintenance line. When regenerating a `CLAUDE.md` that already has them, carry them over verbatim. **`**Protected push:** pr-only`** is emitted only when the block is first filled from the template **and** the profile says `workflow.pr_required: true` with a non-empty `workflow.protected`; otherwise delete the line. A regenerated block keeps whatever `**Protected push:**` line it had (`confirm` included) and never adds one — removing the line is a lasting opt-out.
- **Substitute every `{communication-language}` token** in `Language Rules` with the language chosen in Phase 1 (default Polish). Leave no `{communication-language}` placeholder in the output.
- **Fill the `**Project docs hosts allowed for `WebFetch`:**` slot** in `Security` from the stack detected in Phase 1 — the documentation and API hosts this project will actually read (e.g. `docs.stripe.com` for a Stripe integration, `angular.dev` for Angular, the company's own docs host). Then **add each as a `WebFetch(domain:<host>)` entry to `.claude/settings.json → permissions.allow`**, next to the shipped defaults. Write `none beyond the defaults` when nothing stack-specific applies — never leave the `{list …}` placeholder.

  > This is the one place the egress allowlist grows. It is deliberately narrow: the alternative — restoring `WebFetch(domain:*)` because prompts are annoying — removes the only control standing between an injected instruction and an attacker-chosen URL. Add hosts you can name a reason for; let the rest prompt.
- **DO NOT remove or soften** these baseline sections — mandatory for every generated `CLAUDE.md`:
  - `Language Rules`
  - `Validation`
  - `Commands`
  - `Code Structure & Modularity`
  - `Style & Conventions` (carries the comments rule and the one-line error-handling rule)
  - `Security`
  - `Git Workflow`
  - `Project Knowledge Layers`
  - `Automatic Behaviors`
  - `Search Commands`

**Why those headings are mandatory — the reason, not just the list.** Their exact heading text is an **API**. Slash commands and hooks address them by name, in several syntaxes (`CLAUDE.md → Validation`, a markdown link plus the section name, a bare `` `## Git Workflow` `` literal), and one hook greps `CLAUDE.md` for a literal phrase. Renaming or deleting one of them **throws no error** — the consumer just silently stops finding what it was pointing at. An eleventh string is **conditional**: `Code Navigation`, emitted as `## Code Navigation (LSP)` only for LSP projects (see the LSP-detection rule above) — the contract there is the *substring*, not the full heading.

Deliberately no `file:line` list of consumers here: offsets decay within a handful of commits and this file ships to every project, read long after the lines have moved. Heading **names** are stable. Re-derive the consumers when you need them, searching **from the headings outward** (never from pointer syntaxes inward — a heading no known syntax matches is invisible, and a false positive only costs one kept line):

```bash
# For every heading CLAUDE.md has, count references to its literal text across the harness.
rg -o '^## (.+)$' -r '$1' CLAUDE.md | sort -u | while IFS= read -r h; do
  printf '%-32s refs:%s\n' "$h" \
    "$(rg -l -F --glob '!**/templates/**' --glob '!**/create-CLAUDE_MD.md' -- "$h" .claude/ .agents/ | wc -l | tr -d ' ')"
done   # --glob MUST precede --, or ripgrep reads it as a path and applies no exclusion
```

**Two items inside `Git Workflow` are mandatory *content*, not prose to trim** — the list above is heading-only and cannot protect a line:

- the `git worktree remove --force` guard sentence — unlike the permission tiers, it is not a restatement of `settings.json`; that guard exists nowhere else.
- the `### Branch model` block plus its explanatory blockquote. Trim it and every branch decision (where to base work, where a PR lands, which branches are protected) loses its only declared source — and fails **silently**, by falling back to a guess rather than erroring.

**Generate project-specific Automatic Behaviors triggers:**

The `Automatic Behaviors` block in the template carries the generic baseline triggers. Based on detected directories and integrations, append project-specific routing rules to **`.agents/memory/index.md → When to Read` table**, *not* to `CLAUDE.md` itself.

Examples of project-specific triggers (write to `index.md`, derived from what you detected):
- Detected Stripe / payment SDK → "Working on payments → `domain/business-model.md`"
- Detected AI SDKs (`openai`, `anthropic`, LangChain) → "Working on AI layer → `domain/{ai-module}.md`, `decisions.md`, `api.md`"
- Detected job queues (BullMQ, Sidekiq, Celery) → "Working on background jobs → `domain/jobs.md`"
- Detected i18n libraries → "Adding new locale strings → `domain/i18n.md`"

This keeps `CLAUDE.md` slim and pushes routing logic into the file that's loaded on demand.

**Optional sections (add if relevant):**
- API endpoints (for backends) — link to OpenAPI / route file, do not duplicate

Do **not** add a pointer-table section (wiki links, reference-doc index) to `CLAUDE.md` — those belong in `.agents/memory/index.md → When to Read` or `.agents/reference/`. A second pointer table beside `index.md` is exactly the always-loaded bloat this cap exists to prevent.

### 3.2 Create `.agents/memory/architecture.md`

**Output path**: `.agents/memory/architecture.md`

This file is **regeneratable** — re-running `/setup:create-CLAUDE_MD` regenerates it, except four sections `/setup:map-codebase` owns and this command cannot rebuild: `## Topology`, `## Service & Integration Map`, `## Infrastructure` (the pointer to `domain/infrastructure.md`) and `## Data Model` (the pointer to `domain/data-model.md`). Permanent knowledge belongs in `decisions.md` / `patterns.md` / `domain/{module}.md`, not here; this command never writes a `domain/` file.

**Frontmatter:**
```yaml
---
status: populated
populated_by: /setup:create-CLAUDE_MD
description: Cross-cutting map of the repository — directory structure, file roles, naming rules
---
```

**Body sections:**

1. **Source layout** — directory tree of `src/` (or equivalent), one or two levels deep.
2. **Module roles** — table: `Path | Responsibility`. One row per significant directory.
3. **Naming rules** — file naming, symbol naming, test file naming.
4. **Critical conventions** — non-obvious rules that affect *where* new code goes (e.g. "all Stripe webhook handlers live under `src/jobs/billing/`", "shared types in `src/types/`, never inline").

**Write:** write the frontmatter + body to a scratch file, then write the file only with `node .claude/lib/architecture-keep.mjs --root . --new <scratch file> --write .agents/memory/architecture.md` — it reads the existing file, keeps the four owned sections byte-identical (an owned section of the old file replaces a same-named one in the new body), and writes the result; it refuses a symlinked or outside target (exit 2 — report it, write nothing). Never write `architecture.md` directly; under the map-codebase worktree redirect, `--root` and `--write` take the destination root. Report its `kept` list.

Aim for completeness over brevity — this file replaces what would otherwise bloat `CLAUDE.md`.

### 3.3 Generate the project `README.md`

The starter ships a short **landing page** as the root `README.md` (the template repo's GitHub page), marked by a `<!-- STARTER-KIT-README` comment on its first line. That page is wrong for an actual project, so bootstrap replaces it. Nothing is preserved or moved: the framework guide already lives in `.claude/docs/`, where `/maintain:sync-from-starter` keeps it current.

**Output path**: `README.md` (project root). **Template**: `.claude/templates/README-template.md`.

**Idempotent three-way logic** — branch on the root `README.md`:

1. **Absent:** generate it (step 4).
2. **Starter landing page** (its first line contains `STARTER-KIT-README`): this is the first run. Replace the file with the generated README (step 4) — overwrite in place, no `git mv`.
3. **Present without the marker:** the README is project-owned — possibly hand-edited, or an existing project's own README. **Do NOT overwrite it wholesale.**
   - If it still contains unfilled `{placeholder}` markers from the template, offer to fill just those (show a diff, ask first).
   - Otherwise leave it untouched and report `README.md` already customized — skipped.
4. **Generate** from `.claude/templates/README-template.md`, filled with project facts: project name + description from `docs/PRD.md` / `.agents/memory/project-brief.md` (if present, else ask), the tech stack and commands from Phase 2, the top-level structure from `architecture.md`, and setup steps inferred from the detected manifest. Drop the template's own instructional header comment.

Never clobber a customized project README. A legacy `.claude/README.md` (the old framework guide, from projects bootstrapped before `.claude/docs/`) is left alone.

### 3.4 Bootstrap the project LICENSE (swap — mirrors the README swap)

The starter ships `LICENSE` (MIT, © the starter author) at the repo root. That license covers the **starter scaffolding**, not the cloner's project — so on first bootstrap, preserve it and give the project its own. **Branch on whether `.claude/STARTER-LICENSE` already exists:**

1. **Bootstrap (`.claude/STARTER-LICENSE` does NOT exist):** the root `LICENSE` is still the starter's.
   - Preserve it — MIT requires the copyright notice to survive in copies of the scaffolding: `git mv LICENSE .claude/STARTER-LICENSE` (fall back to `mv` if untracked). This keeps the starter's attribution in the repo and is where `/maintain:sync-from-starter` refreshes it.
   - Ask the user (use `AskUserQuestion` if available) for: **license type** (MIT / Apache-2.0 / BSD-3-Clause / proprietary / none), **copyright holder**, and **year** (default: current year). Generate a fresh root `LICENSE` from their choice — fill the standard MIT/BSD template with name+year; use the canonical Apache-2.0 text; for "proprietary" write a short "All rights reserved" notice; for "none" skip creating the file and note it.
   - Result: the root `LICENSE` is the cloner's own; the starter's MIT notice lives at `.claude/STARTER-LICENSE` (attribution preserved → MIT-compliant).
   - If the repo has **no** root `LICENSE` at all → skip the move; just offer to generate a project LICENSE from the answers above.

2. **Refresh (`.claude/STARTER-LICENSE` already exists):** already bootstrapped — the root `LICENSE` is project-owned. **Do NOT touch it.**

Never overwrite a project's existing `LICENSE` on a refresh run, and never move `.claude/STARTER-LICENSE` back to the root.

### 3.5 Verify Project Memory exists

Memory files ship with the starter — `index.md`, `errors.md`, `decisions.md`, `api.md`, `patterns.md`, `architecture.md`, `project-brief.md`, and `domain/business-model.md`. **Do not recreate them.** Extend `errors.md` / `decisions.md` / `api.md` / `patterns.md` as the project evolves (append-only, newest at end). `architecture.md` is regenerated by this command. `project-brief.md` and `business-model.md` are populated by `/maintain:refresh-brief` from PRD. Create new files under `.agents/memory/domain/` ad-hoc when a new module needs its own memory file (template in `.agents/memory/reflection-protocol.md → Domain File Template`).

### 3.6 Cap gate — run this, do not assume it passed

A declared cap enforces nothing: this starter's own seed `CLAUDE.md` drifted to 239 lines while a `≤200` cap sat written down in two separate files. **Measure the file you just wrote:**

```bash
L=$(wc -l < CLAUDE.md); C=$(wc -c < CLAUDE.md)
printf 'CLAUDE.md: %s lines / %s chars (cap 165 / 9500)\n' "$L" "$C"
[ "$L" -gt 165 ]  && echo "OVER LINE CAP — move detail into a memory file and re-measure"
[ "$C" -gt 9500 ] && echo "OVER CHAR CAP — move detail into a memory file and re-measure"
```

While either branch fires, push detail out of `CLAUDE.md` into the file named in the *Where detail lives* table above, leave a one-line pointer, and re-run the two commands. Cut prose, never a mandatory section, a mandatory content line, or a rule. On a **refresh** run the same cut applies to what the project accumulated since bootstrap — paragraphs with dates, case histories and rationale are moved, not kept because they were already there; `/maintain:cleanup-workflow` Phase 5 does the same job between refreshes. If a mandatory rule genuinely makes compliance impossible, stop cutting and **say so explicitly in the Phase 4 report** with the final numbers — an over-cap file with every rule intact beats an on-cap file missing a contract, and the second failure is silent.

### 3.7 docs/coding-standards.md — tool rules only, never invented

**Skipped entirely when run as the cascade of `/setup:map-codebase`** — that run already handled the file, with or without output, over the approved scope.

- `docs/coding-standards.md` exists → leave it untouched (no reconstructed copy).
- Absent → write `git ls-files -z -co --exclude-standard` to a scratch file and run `node .claude/lib/standards-tools.mjs scan --repo . --files-from <list>`. When any tool has `enforced: true` and class `lint` or `format`, save the scan JSON and run `node .claude/lib/coding-standards-render.mjs render --tools-only --scan <f> --repo . --date <today> --by /setup:create-CLAUDE_MD`: it writes the seed's shape with only `Enforced by: tool` rules — or no file when every rule fails its check (`path: null`, `notWritten: "nothing survived"`; report it). Otherwise create nothing — a compiler-only, unenforced or harness-owned config does not count — and name the unenforced configs in the report.

---

## Phase 4: OUTPUT

```markdown
## Global Rules Created

**Files**: `CLAUDE.md`, `.agents/memory/architecture.md`, `README.md`

### Size

`CLAUDE.md`: {lines} lines / {chars} chars (cap 165 / 9 500) — {"within cap" | "over cap because <mandatory rule>"}

### Project Type

{Detected project type}

### Tech Stack Summary

{Key technologies detected}

### Structure

{Brief structure overview}

### README

{One of:
- "Bootstrap — replaced the starter landing page with a project `README.md` generated from the template." (or "generated — there was no `README.md`")
- "Refresh — filled remaining `{placeholder}` markers in the existing `README.md`."
- "Refresh — `README.md` already customized; left untouched."}

### License

{One of:
- "Bootstrap — starter MIT license preserved at `.claude/STARTER-LICENSE`; generated a fresh project `LICENSE` (<type>, © <holder> <year>)."
- "Bootstrap — no project license chosen; starter license preserved at `.claude/STARTER-LICENSE`."
- "Refresh — `LICENSE` is project-owned; left untouched."}

### Memory Verified

`.agents/memory/` ships with the starter — the append-mode files (`index.md`, `errors.md`, `decisions.md`, `api.md`, `patterns.md`), the regenerated ones (`architecture.md`, `project-brief.md`), `reflection-protocol.md`, plus a `domain/` directory seeded with `business-model.md` (and any other starter domain files).

### Coding standards

{One of: "untouched — exists" | "created — <n> tool rules" | "not created — no enforced lint/format tool (<unenforced configs>)" | "skipped — handled by /setup:map-codebase"}

### Next Steps

1. Review the generated `CLAUDE.md`
2. Add any project-specific notes
3. Remove any **project-specific** sections that don't apply (never remove baseline sections listed in Phase 3)
4. Optionally create reference docs in `.agents/reference/`
5. {Only when the standards file was not created — ≥ ~50 source files (the `/setup:map-codebase` size guard, its Preconditions): "Run `/setup:map-codebase` to write `docs/coding-standards.md` from the code". Smaller: "Copy `.agents/reference/coding-standards.md.example` to `docs/coding-standards.md` when the first rule appears; `/setup:map-codebase` writes it from the code once the codebase passes ~50 source files".}
```

---

## Tips

- Keep CLAUDE.md focused and scannable
- Don't duplicate information that's in other docs (link instead)
- Focus on patterns and conventions, not exhaustive documentation
- Update it as the project evolves
- Memory files grow automatically — you don't need to maintain them manually
