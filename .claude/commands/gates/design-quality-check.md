---
description: Pixel-perfect audit of an implemented UI section vs its reference design
argument-hint: [section-name] [reference-file?]
---

# /gates:design-quality-check — Design-Parity Audit

Compare a section of the live application against its **reference design** in `.agents/specs/design/Ready/`. Find **every** deviation — visual, structural, semantic, behavioral, responsive, accessibility. Do NOT modify code. Report findings only.

This command is the inverse of `/gates:verify-implementation`: that one checks code quality against a plan; this one checks **design fidelity** after any implementation pass (initial build, fix-up, redesign).

> **Stack-neutral.** This skill audits parity for any UI stack — HTML/CSS, React/Vue/Svelte, native, etc. It names dimensions to check (layout, type, color, motion, a11y, …), not the syntax of one framework. Where a concept needs a concrete form (a class name, a token, a unit), resolve it in **the project's own stack** and compare values, not spellings. If your project standardized on a specific toolchain (a CSS framework, an icon set, an i18n format), apply that knowledge when locating and resolving values — but the audit categories below are the same regardless.

---

## Core principle

**There are no minor differences in design.** If the reference has a value (a color, a padding, a font weight, a letter-spacing, a transition timing, a shadow opacity, an aria attribute, a gradient stop) and the implementation has a different value — that is a **defect**. Period.

Design quality = perfection. "Similar" is not "identical." If you find yourself thinking "this difference is small, maybe skip it" — **list it anyway**. The user decides what is acceptable, not the auditor.

Only differences explicitly authorized by the user (documented in the plan or in conversation) may be omitted — and even then, record them under "Authorized deviations" so the report is complete.

---

## 0. The reference-design contract

The reference design lives in **`.agents/specs/design/Ready/`** *or* in a **live Figma file exposed via Figma MCP** (`mcp__figma__*`). At least one must exist — if neither does, there is nothing to audit against (and `/check-implementation` skips the design gate entirely). A reference artifact may be any of:

- a **live Figma node via Figma MCP** (`mcp__figma__*`) — the canonical source when the design tool is connected (see the priority rule below),
- a **standalone HTML/CSS mockup** (the most precise *static* form — every value is inspectable),
- an **exported design** (e.g. a Figma/Sketch export, a design-tokens JSON, a style guide),
- **annotated screenshots** plus a spec of tokens/spacing,
- a **component storybook** entry treated as canonical.

Whatever the form, it defines the **expected** model. Read it in full before auditing.

### Reference-source priority (Figma MCP vs. static artifact)

Detect whether **Figma MCP** is connected to this session: check the available tools for any `mcp__figma__*` tool (e.g. `get_code` / `get_variable_defs` / `get_image` / `get_metadata` / `get_code_connect_map` — exact names vary by server).

- **Figma MCP is available** → it is the **canonical** source of the expected model. Pull the design live from Figma (see §3) rather than relying on a possibly-stale HTML export. You still need a target node: prefer a Figma node URL/ID passed as the reference argument; otherwise use the user's current Figma selection if the server exposes it; if neither is resolvable, **ask** for the node link instead of falling back silently. Any static artifact in `Ready/` then serves only as a secondary cross-check, and Figma wins on conflict.
- **Figma MCP is NOT available** → fall back to the static artifact in `.agents/specs/design/Ready/` exactly as before. Do **not** invent or assume Figma values — audit only against what exists on disk.

Either way, state in the report's **Scope** which source was used (Figma MCP node vs. static file path) so the audit is reproducible.

---

## 1. Resolve scope

Parse `$ARGUMENTS`:

1. **Section / component name** (required): the area to audit (e.g. a page section, a component, a screen). May also be a filename.
2. **Reference** (optional): either a **Figma node URL/ID** (when Figma MCP is the source) or an explicit **path** to a static artifact. If omitted, resolve the source per the §0 priority rule:
   - **Figma MCP available** → this is the source. Use the Figma node from the argument; else the user's current Figma selection if the server exposes it; else **ask** for the node link. Do **not** STOP, and do **not** silently fall back to a static file — Figma is canonical when connected.
   - **Figma MCP not available** → default to the most recent / best-matching artifact in `.agents/specs/design/Ready/`. If multiple plausible artifacts exist, ask the user which to use.

If no section provided → STOP and ask which section to audit.
If **neither** source is resolvable — Figma MCP is not connected **and** no artifact exists at `.agents/specs/design/Ready/` — → STOP and tell the user: "No reference design found: Figma MCP is not connected and `.agents/specs/design/Ready/` is empty. Connect Figma MCP (and pass a node link), pass an explicit reference path, or add an artifact to `Ready/`."

---

## 2. Locate the live implementation

Find the files that render this section in the project's UI stack, following the project's own conventions (consult `architecture.md` / `patterns.md` if primed):

1. `Glob` for the section's component/template/view files (and their adjacent sub-components, cards, partials).
2. `Grep` for the section's identifying class names, ids, test-ids, or component names.
3. Walk the import/include graph: read the section file, follow every child it composes (sub-components, shared widgets, icons).
4. Read the **content/localization** sources the section consumes (i18n message files, CMS fixtures, content constants).
5. Read the **style/token** sources the section depends on (global stylesheet, theme/token definitions, design-system entry points).
6. Read the **layout/shell** the section renders inside (root layout, global font/typography setup, providers).

Build a **list of in-scope files** and print it before auditing, so the user knows the surface being checked.

---

## 3. Parse the reference → the expected model

> **If Figma MCP is the source** (per §0 priority rule): build the expected model from the live file instead of parsing static markup. Typical flow (adapt to the server's actual tool names):
> 1. `mcp__figma__get_metadata` (or equivalent) on the target node → the structure tree: every layer, its name/type, and nesting.
> 2. `mcp__figma__get_variable_defs` (or equivalent) → resolve every design token / variable the node references to its **concrete value** (hex/rgba, px, ms). These are the authoritative token values to diff against §5.14.
> 3. `mcp__figma__get_code` (or equivalent) → the generated representation of the node, to read exact spacing, typography, radii, shadows, and per-state styles.
> 4. `mcp__figma__get_image` (or equivalent) → a render of the node for the side-by-side visual comparison in §6 (this is the "reference render" — you don't need to re-render an HTML artifact).
> 5. `get_code_connect_map` (if present) → maps Figma components to real code components, so you audit the right live files in §2.
>
> Map the same five dimensions below onto what Figma exposes. If a dimension Figma can't express (e.g. a runtime `aria-live`) isn't in the file, audit it against the project's design conventions and note the gap — don't treat its absence as "no requirement."

From the reference artifact, extract for the target section:

1. **Markup / structure tree** — every element/node, its identity (class/role/type), attributes, and children.
2. **Every style rule** that applies — including pseudo-elements, pseudo-classes (hover/focus/active), and responsive/conditional rules (media/container queries).
3. **Every content string** the section renders (in the design's locale).
4. **Every animation / transition** the section's elements reference (keyframes + timing).
5. **Every design token** the section reads (resolve each to its concrete value).

This is the **expected** model.

**Geometry rules for the expected model** (a design file is the source of layout; the ticket owns behaviour):

- **Geometry comes from the frame, behaviour from the ticket.** On a layout disagreement between the two, the frame wins and the contradiction is reported in the findings — never implemented around.
- **Enumerate the reference's per-state variant frames** (hover / active / error / empty …) before routing states through one component. A ticket's collective phrase ("the card states") does not mean one render channel — each variant frame is its own expected model.
- **An inter-element gap = the sum of paddings up to the common auto-layout parent + that parent's `gap`.** Verify it in the actual model by `getBoundingClientRect()` deltas between the two elements, never by reading one frame's padding alone.
- **A frame whose height equals a standard viewport** (the project's sweep heights, or 900 / 812 by default) **is a full-screen surface**, not a component — audit it against the viewport, including its overflow behaviour.

---

## 4. Build the actual model

Read each in-scope file. For every visible element, extract the same dimensions:

- Tag/node type, identity (classes, component name), inline styles, and any arbitrary/one-off style values.
- **Resolved** style values — convert framework shorthands or token references to concrete values (px, hex/rgba, ms) before comparing. A shorthand that resolves to the right value is fine; one that resolves to a different value is a defect.
- Transitions, animations, transforms.
- `aria-*`, `role`, `data-*`, and other semantic/behavioral attributes.
- For form/interactive elements: input type, input mode, autocomplete, validation attributes, labels, and the visible side-effects of handlers.
- For dynamic content: which content/i18n key feeds which slot.
- For icons: the exact icon identity (two glyphs with similar names are different glyphs), weight/variant, size, and color.

Resolve every token reference to its concrete value and compare against the design's tokens.

This is the **actual** model.

---

## 5. Diff every dimension — exhaustive checklist

Compare expected vs actual. Walk the structure depth-first. For **every element**, check **every dimension** below. **Do not skip a category** because it "looks obviously fine" — verify.

### 5.1 Layout & box model
`display` / flex / grid properties (direction, alignment, wrap, template, gaps), `position` + offsets, `z-index` (and stacking context), sizing (`width`/`height` + min/max), viewport units (`vh`/`dvh`/`svh` are not interchangeable), padding & margin **per side** (asymmetric values matter), `box-sizing`, `overflow`.

### 5.2 Typography
`font-family` (and fallback chain), `font-size` (exact; if fluid, all clamp args must match), `font-weight` (700 ≠ 800 ≠ 900), `line-height`, `letter-spacing`, `text-transform`, `text-align`, text wrapping/balancing, font-feature/variant settings (they change glyph shapes), `font-style` resets, smoothing/rendering hints.

### 5.3 Colors
`color`, background color, gradients (every stop, position %, and angle — a 2-stop gradient is not a 3-stop gradient), border color, placeholder color (alpha differences are visible). Resolve every token to its concrete value and compare hex/rgba.

### 5.4 Borders
`border-width` / `style` / `color` per side, `border-radius` per corner (a full pill ≠ a fixed radius), outline + offset (focus rings).

### 5.5 Shadows & filters
`box-shadow` (each layer: offsets, blur, spread, color, alpha, inset), text-shadow, `backdrop-filter`, `filter`, blend modes, mask images, base `opacity` (independent of any animated opacity).

### 5.6 Transforms & animations
`transform` (translate/scale/rotate — and order), transform-origin, `transition` (every property, duration, easing, delay — `transition: all` is a smell, not equivalence), `animation` (name, duration, easing, iteration, direction, fill-mode), compare **keyframe definitions** not just names, motion-reduction overrides.

### 5.7 Interactive states
`:hover`, `:focus` / `:focus-visible` / `:focus-within` (ring color, glow, background), `:active` (tactile micro-feedback like a slight scale), `:disabled` (opacity, cursor), placeholder styling, selection styling.

### 5.8 Content & localization
Compare **every visible string** literal-for-literal: ellipsis vs three dots, em-dash vs en-dash vs hyphen, smart vs straight quotes, locale-specific characters/diacritics, trailing arrows, spacing around punctuation. For non-default locales: is the translation faithful to the design? Flag rephrasings/additions/omissions. Check for dead, duplicated, or missing content keys.

### 5.9 Markup structure & semantics
Tag/element choice (a semantic landmark vs a generic container), heading levels (exactly one top-level heading per page), presence of structural wrappers that carry layout intent (max-width, stacking) even when visually similar at one viewport, inline-semantic elements and their resets, sibling order, intentional line breaks, correct list/definition structures.

### 5.10 Accessibility (a11y)
`aria-label` / `labelledby` / `describedby`, `aria-live` + atomic (rotating/async content), `aria-hidden` on decorative elements, state attributes (`aria-pressed`/`expanded`/`controls`), `role`, focus order + `tabindex`, skip-links + landmarks, image alt text, form label association + `aria-required`/`aria-invalid`.

### 5.11 Form / interactive attributes
Input type, input mode, autocomplete, validation attributes (pattern/min/max/step/maxlength), placeholder text + color, disabled/readonly behavior, submit behavior (Enter vs click), error display (position, color, alert role, live region).

### 5.12 Responsive
For **every** responsive rule in the design, verify the implementation has an equivalent override. Match breakpoints exactly. Check padding/gap shifts, layout shifts (row→column, multi-col→single), hidden/shown elements, width shifts, and font-size shifts. Desktop-only matching is not enough.

### 5.13 Icons
Exact icon identity (similarly-named glyphs are different), weight/variant, size in concrete units, color, and position relative to text. Verify the import/source, not just the rendered name.

### 5.14 Design tokens
For every token the section references: does it exist in the live app, and does its **value** match the design's? Naming differences are not defects if values match; value differences always are.

**Audit both directions.** Checking only "does the referenced token exist and match?" misses the most common real drift — writing `#1a1a1a` where a token already holds `#1a1a1a`:

- A raw literal where a **same-value token already exists** is a defect.
- A literal is allowed only when **no token exists** for that value, and only with a one-line justification.
- Do not mix token references and literals for the **same property** in one component.
- Token sourcing must stay **consistent across breakpoints**.

> **Over-correction guard:** a genuinely token-less literal that carries its justification is **not** a defect — do not flag it. Flagging those is how a team learns to ignore this section.
>
> This wording is deliberately identical to `/gates:verify-implementation` → §5 Design Compliance. Two gates stating the same rule differently is how one of them stops being believed — change both or neither.

### 5.15 Animations & keyframes
Keyframe names (or intentional aliases) match, each step's property values match, animation timing/iteration/direction/delay/fill-mode match, compound animations preserve order.

### 5.16 Browser-specific & edge cases
Vendor prefixes where the design uses them, mobile viewport-unit handling, subpixel hints, print styles (if relevant), and any theme/dark-mode handling.

---

## 6. Live visual validation

The live comparison is part of the gate, not an extra: the static audit of §2–§5 always runs, and a verdict of `passed` also needs the live comparison below to have fully run (§9). The browser-driver contract belongs to `/qa-verify` — this section **cites** its sections by name and restates none of them.

1. **Who runs this.** The spawned `@orchestrator-designer` inside `/check-implementation`, or the main session on a manual `/gates:design-quality-check`. The auditor never starts a server — no running app → static only.
2. **Driver.** Run `bash .claude/lib/qa-probe.sh --browser-only` once (no network request — it skips the deployed, build-sha, local and readiness probes; read its `browser-driver:`, `playwright:`, `browser-launch:`, sweep-width and artifacts-dir lines). The effective driver follows `/qa-verify` Phase 0 step 3b and its Driver sections, with two design-gate readings: configured `subagent` → `mcp` (the auditor already is the sub-agent), and the roster checked for `mcp__playwright__*` is the auditor's own tools. No driver → `LIVE: static only — no browser driver: <the playwright line> and no browser MCP tools`.
3. **Live targets.** `LIVE_URLS` (`<section>=<url>`, one per audited section) from the caller; a manual run may ask the user. Never `base_url` (the deployed host does not serve the working tree), never a guessed route; a section without one is missing — `no live URL for <section>`. **Locales:** a section rendered in several locales the plan or the content sources name is captured once per locale.
4. **Required capture set** — derived before the first navigation: section × locale × sweep/width key (`pointer/w1440`, `touch/w768` — the sweep is part of the key, so one width in both lists is two entries; this key is the `<tag>` of the `LIVE:` forms), plus, per section, the matching **reference view**: the node image from §3 (`mcp__figma__get_image`) when Figma MCP is the source, else the static artifact rendered at the same viewports (item 7's `…-ref` script), or an existing rendered PNG of the reference. A reference view that cannot be obtained is a missing entry like a missing capture (`LIVE: partial — missing reference <section> — <reason>`). Obtain every reference view after item 6 has reserved `ARTIFACTS_DIR` (a render writes into it) and before the first live capture. Under `mcp` a local `file://` mockup may be blocked by the server (the pinned `@playwright/mcp` blocks `file://` by default): render it with `bash .claude/lib/design-render.sh <mockup.html> <ARTIFACTS_DIR>/ref-s<i>` (its fixed 1440 / 390 shots stand in for the nearest sweep width, and the report says so) or use an existing PNG.
5. **Provenance.** For each URL's port: `lsof -nP -iTCP:<port> -sTCP:LISTEN -t` → every pid listening on it → `lsof -a -p <pid> -d cwd -Fn` for each. **Every** listener's cwd at or under the worktree root → `provenance worktree`; two listeners on one port (IPv4 and IPv6 loopback, two addresses) whose checkouts differ or cannot be read → `provenance not verified`; anything else (another checkout, a container, a non-local host, no `lsof`) → `provenance not verified` (the captures are still taken and compared). The limit: the cwd proves **which checkout** runs the server, not that its build is fresh — a watch/HMR dev server serves the working tree, a preview server of an earlier build does not, so `LIVE_URLS` names the dev server (`qa-env.json → local_serve_command`), and a capture that visibly lacks the audited change is a finding, never a pass. **Findings observed only on a `provenance not verified` server** (a live-only delta, a console error) are listed under `UNVERIFIED:` with their source URL — never under `GAPS:`: they may belong to another checkout, so no fixer acts on them. Static findings stay in `GAPS:`.
6. **Before the first capture** — `/qa-verify` → Lane S → "Before the first browser row" steps 1–2 (the owner-aware committable-directory guard, including the browser MCP server's `--output-dir` under `mcp`, then the atomic reservation), with `ARTIFACTS_DIR = <artifacts_dir>/design-<UTC yyyymmdd-hhmmss>`. A refusal → `LIVE: static only — artifacts dir <dir> is committable` (or the guard's own reason), no file written.
7. **Driver `script`.** Write each script with the Write tool into `ARTIFACTS_DIR` from the `/qa-verify` skeleton (between the `qa-script:begin` / `qa-script:end` markers of `qa-verify.md`) and run it with `node --no-global-search-paths <script> > <script without .mjs>.json` (Bash timeout = the script's hard limit + 30000 ms), one at a time. Every skeleton rule holds (isolated context, `browser_launch`, timeouts, hard-limit timer, the main-response check, the mount predicate before and after the wait, the browser closed by the script). The gate adapts the skeleton in **exactly three declared deltas**: (a) the observation block — wait for the section's locator, viewport screenshot, the section's aria snapshot, the section crop, no criterion assertions; (b) `page.on('console')` and `page.on('pageerror')` installed right after `newPage()`, their messages into `result.observed["<tag>.console"]`; (c) the viewport height — one script per section, locale and sweep, at height 900 for the pointer sweep and 812 for the touch sweep.
   **File names are index-based and path-safe:** before the first navigation give each section/locale pair an index (`s<i>`, `l<j>`) and name every artifact `design-s<i>[-l<j>]-<pointer|touch>[-ref]` (+ `.mjs` / `.json` / `-<tag>.png`); the report maps each index to its section and locale label — a section given as a filename (`components/Footer`) or two labels that would collide never produce a subdirectory or an overwrite. Two screenshots per capture, under both drivers, with the skeleton's suffixes: `<base>-<tag>-viewport.png` (before anything scrolls) and `<base>-<tag>.png` (the element crop).
   **Locales:** each required locale is selected by the URL or switch the plan names, applied in every fresh context (the skeleton opens one per width) before the capture. A direct locale URL is the capture's own mount target; a switch is used only when it keeps the pathname (a cookie, a query, an in-page toggle), because the skeleton's mount predicate compares one pathname before and after the wait; a switch that navigates to another path needs the plan to name that localized URL, else the locale is missing. The rendered locale is checked (`document.documentElement.lang` or the visible locale marker the plan names) before the capture counts; selection not establishable → that locale's captures are missing. A static HTML reference is rendered the same way (`…-ref.mjs`, a `file://` target).
8. **Driver `mcp`.** First `/qa-verify`'s `` `browser_launch — every driver` `` check (also after a `script` → `mcp` fallback; a key not established → `LIVE: static only — browser_launch.<key> not established in the mcp browser (<observed>)`). Then per section and locale: navigate, the mount rule of `/qa-verify` Driver `mcp`, each pointer width × 900 and each touch width × 812; **per width a fresh navigation** after the resize (and the mount check again), so a previous crop's scroll never shows in the next viewport; after each navigation the locale is selected and checked as in item 7's **Locales** (not establishable → that capture is missing); then `browser_snapshot` first, locate the section in it (its ref), then a viewport screenshot (before anything scrolls) and an element screenshot of that ref, each to a full path under `ARTIFACTS_DIR` (`qa-runtime-ui.md` → Artifacts; the index-based names of item 7). A section not found in the snapshot → that capture is missing (never a viewport image counted as the section). `browser_console_messages` per capture.
9. **Bounds — no unattended wait.** Under `script` every run is one Bash call with the hard-limit timeout above; a permission prompt for it is the intended human gate (`qa-verify.md` Driver `script`). Under `mcp` every wait carries the tool's own timeout argument where it has one, a navigation or wait timeout ends that capture, a profile reported in use stops the live comparison (`qa-runtime-ui.md` → Browser hazards) — never a retry loop. The accepted residual risk: one MCP call in flight is bounded only by the server's own timeouts; the spawn runs in the foreground of the calling session, where the Operator can interrupt it. **Unavailable vs refused:** no driver, no server, no URL, a guard refusal → `LIVE: static only — <reason>` and nothing else; a **denied** permission prompt or a **classifier refusal** of a browser action → `LIVE: static only — browser action refused: <reason>` **and** a `BLOCKERS:` line `browser action refused: <action> — <reason>` (a denial is a material question — `team-mode.md` §4) — never retried in another spelling.
10. **Sweep widths.** Each width in `.claude/qa-env.json → pointer_sweep_widths` (height **900**) and `touch_sweep_widths` (height **812**) — the config carries widths only; heights are fixed so runs are comparable. Both unset → 1440×900 and 375×812, and the report states `widths: fallback (qa-env.json sweep widths unset)`. Only one list set → only that sweep runs, the other reported `unset`.
11. **Evidence.** Every screenshot the comparison cites is opened (Read the image) before it is compared — `/qa-verify`'s "a visual row is never decided from computed values alone". The console is reported per capture (`console: <n> errors, <n> warnings`); every error and page error is a finding (§5.16), warnings are listed.
12. **Compare.** Side-by-side against the reference view of item 4; note every visible difference (alignment, color saturation, spacing, rendering). If the reference uses external resources (web fonts, CDNs) that won't load offline, note rendering caveats — the audit of values is unaffected.
13. `mcp__playwright__browser_close` — after the comparison, and also when §6 stops early (the dev server is gone, a navigation fails) after a browser was opened. It closes only the browser this session's MCP server started; a "no open browser" answer is fine. Never close a browser by process name. A script closes its own browser.
14. **The `LIVE:` line** — one machine-readable line under `VERDICT:` (§9), in one of three forms:
    - `LIVE: <driver> — <n>/<n> captures (<section>: <tags>; …) — screenshots opened <n> — console <n> errors — provenance <worktree|not verified>`
    - `LIVE: partial — missing <section>[/<locale>]/<tag>, … — <reason>`
    - `LIVE: static only — <reason>`

    The first navigation of a section failing (connection refused, timeout, status ≥ 400, mount predicate false) → that section's captures are missing — `dev server unreachable at <url>: <error>`.

---

## 7. Catalog every finding

Number every defect sequentially. Do not collapse, deduplicate, or summarize. Group by element/component for readability, but **each property delta is its own line item**.

For each finding capture: **ID**, **Element**, **Property**, **Expected (design)**, **Actual (live)**, **Source (design)** (file:line), **Source (live)** (file:line), **Fix** (the concrete change).

Use a **stable per-element ID scheme** (e.g. group elements as `A`, `B`, `C` … and number within each: `A1`, `A2`). Reuse the same scheme across audits of the same section so reports are diffable over time.

---

## 8. Output format by volume

Count total findings. APPROVE is reserved for `VERDICT: passed` (§9): a `not-verified` report keeps the count-based layout below but never reads APPROVE — with 0 findings it reads ⚠️ NOT VERIFIED with the `LIVE:` reason.

- **0** → APPROVE (only with `VERDICT: passed`). Single-paragraph report inline.
- **1–10** → WARN. Inline table in chat. Brief per-finding fix.
- **11–25** → BLOCK. Full table inline. End with: "Recommend saving this to `.agents/plans/active/<section>-design-fixes.md` for the implementer."
- **26+** → BLOCK. Do **not** dump all findings into chat. Instead:
  1. Write the full report to `.agents/plans/active/<section>-design-fixes-YYYY-MM-DD.md` (today's date).
  2. In chat: total count, breakdown by category, top 5 most impactful defects, and the file path.
  3. Recommend `/execute` against the new plan once the user approves.

  The 26+ plan file applies to a **manual** run only. A spawned designer returns every finding in its `GAPS:` / `BLOCKERS:` / `UNVERIFIED:` lists at any volume and writes nothing outside `ARTIFACTS_DIR` — its caller owns the fix loop.

On a manual run the fixes plan file and its `/execute` recommendation are built from `GAPS` only — `UNVERIFIED:` observations stay in the report with their URLs; no `GAPS` → no fix plan and no `/execute` recommendation.

The threshold exists because dumping 50+ findings into chat buries the conclusion and burns context. The plan file is the artifact the implementer (and `/execute`) actually consumes.

---

## 9. Output template

> **`VERDICT:` line — the machine-readable token inline callers and `@orchestrator-designer` parse.**
> - `passed` — the full required capture set (§6) was taken and every screenshot opened, provenance is `worktree`, and there are zero findings.
> - `failed` — at least one finding **and** the live comparison was complete with provenance `worktree` (static and live findings alike).
> - `not-verified` — UI in scope but parity could not be checked: the reference tool not connected or errored / empty payload, no resolvable node or artifact, or the live comparison is `static only`, `partial` or `provenance not verified` — **whatever the findings**; the findings are still listed in full. Emit it with the reason instead of inventing values or falling back to a weaker source — it is **not checked, never a pass**.
> - `skipped` — no UI surface in scope.
>
> The `LIVE:` line (§6 item 14) follows `VERDICT:` on the next line.

```markdown
## Design Quality Check: <section> vs <reference>

### Scope
- Live files audited: [list]
- Reference design: [Figma MCP node URL/ID — or — static path + line range]
- Viewports tested: [the captured tags, e.g. pointer/w1440, touch/w375 — from the captures, not the config / ⏭️ static only — reason]
- Locales tested: [list / ⏭️]
- Section/locale index: [s1 = <section>, l1 = <locale>, …]

VERDICT: passed | failed | not-verified | skipped
LIVE: <driver> — <n>/<n> captures (…) — screenshots opened <n> — console <n> errors — provenance <worktree|not verified> | partial — … | static only — <reason>

### Summary
Total findings: N
- Layout & box model: X
- Typography: X
- Colors & gradients: X
- Borders, shadows, filters: X
- Transitions & animations: X
- Interactive states: X
- Content & localization: X
- Markup structure: X
- Accessibility: X
- Forms: X
- Responsive: X
- Icons: X
- Tokens: X

### Findings
[If ≤ 25, full table inline:]

| ID | Element | Property | Expected | Actual | Design source | Live source | Fix |
| -- | ------- | -------- | -------- | ------ | ------------- | ----------- | --- |
| A1 | ...     | ...      | ...      | ...    | ...           | ...         | ... |

[If > 25, write to .md and link:]
Full report saved to `.agents/plans/active/<section>-design-fixes-YYYY-MM-DD.md` (N findings).
Top 5 most impactful:
1. [ID] — [one-line summary]
2. ...

### Unverified (server of unverified provenance)
[`UNVERIFIED:` observations with their source URL, or N/A.]

### Authorized deviations
[Anything the user explicitly accepted, or N/A.]

### Verdict
[✅ APPROVE (passed only) / ⚠️ WARN / ❌ BLOCK / ⚠️ NOT VERIFIED — <LIVE reason>]

### Next steps
- [If APPROVE: ready for next section / commit / deploy]
- [If WARN/BLOCK: implement fixes (or run /execute on the linked plan), then re-run /gates:design-quality-check]
```

---

## CRITICAL rules

- **Never modify code.** This is a read-only audit.
- **A live comparison that did not fully run is never `passed`** — static only, partial or provenance not verified is `not-verified`.
- **Never collapse findings.** Two visually-similar deltas are still two deltas. The user decides what to act on.
- **Never assume a difference is acceptable** because it "looks close enough." Pixel-perfect means exact values match.
- **Never skip a category** because the section "doesn't seem to use it." Verify, don't assume.
- **Resolve every token / shorthand to its concrete value** before comparing — naming differences are not value differences, but unresolved comparisons hide real defects.
- **Icon identities are not interchangeable.** Similarly-named glyphs differ — check the import/source, not just the rendered name.
- **Diacritics, smart quotes, em-dashes, and ellipses are content, not formatting.** A wrong character is a defect.
- **For responsive, check every breakpoint in the design** — desktop matching is not enough.
- **Missing `aria-live` on rotating/async content is a defect**, even though it's invisible.
- **If you can't tell whether a property matches**, list it as a finding with "needs verification" rather than skipping.
- **Bias toward over-reporting.** A perfect audit lists every delta. The user prunes; the auditor does not.
- **Do not hardcode hosts, paths, or stack assumptions** from any one project — resolve them from the project at hand.
