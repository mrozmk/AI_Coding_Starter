---
name: seo-geo-audit
description: Technical on-site audit of a live website for classic SEO and GEO (readiness for AI search engines and agents — ChatGPT, Claude, Perplexity, Gemini). Use when the user asks for "audyt SEO", "audyt GEO", "audyt strony pod AI", "AI readiness", "czy AI widzi moją stronę", "sprawdź stronę pod kątem SEO", "SEO + GEO audit", "GEO audit", "AEO", "LLM visibility", or gives a URL and wants to know what to fix. Probes robots.txt, sitemap, llms.txt, bot access, rendering, headings, schema, security headers; optionally pulls a scored Audit AI engine report over MCP; samples the sitemap; optionally reads the owner's crawl, Search Console and PageSpeed files; writes a Polish report to .agents/handoffs/ and recommends next steps. Scope is the technical on-site layer only — not content-marketing strategy, citations or off-site presence.
argument-hint: <url> [more urls…] [--pages <csv>] [--links <csv>] [--gsc <folder>] [--psi <json>]… [--url-list <txt>] [--psi-api] [--no-sample] [--enrich [<report>]] [--fresh] [--no-engine] [--no-browser] [--en]
---

# /seo-geo-audit — SEO + GEO on-site audit

Audit a live site the way Audit AI's engine does, plus the classic on-page SEO checks, and turn the evidence into a prioritized, Polish-language report. **Evidence only** — every finding cites the probe field, header, or rendered DOM it came from. No ranking statistics, no "studies show", no guessed verdicts.

Materials (full paths — this file lives in `commands/`):

- `.claude/skills/seo-geo-audit/checklist.md` — the check table, verdict rules, priorities
- `.claude/skills/seo-geo-audit/fetch-site.mjs` — deterministic GET/HEAD probe (robots, sitemap, llms.txt + its links, headers, HTML signals, snippet eligibility, bot-UA differential, soft-404, canonical target, markdown negotiation, redirect round, internal links, hreflang return links, 404 back-links, side files; `--page` for extra pages)
- `.claude/skills/seo-geo-audit/auditai-mcp.mjs` — scored engine report via the public Audit AI MCP server
- `.claude/skills/seo-geo-audit/sitemap-sample.mjs` — bounded sitemap sample (≤ 25 pages, ≤ 40 requests, ≤ 60 s, GET only, agreed host) → `sample.json` + `sitemap-urls.txt`
- `.claude/skills/seo-geo-audit/owner-data.mjs` — local importer of the owner's files (page and link exports, Search Console export, PageSpeed results, URL lists); no network code; → `owner-data.json`
- `.claude/skills/seo-geo-audit/pagespeed-api.mjs` — opt-in PageSpeed Insights API v5 caller (`--psi-api`, ≤ 4 calls, keyless, mobile)
- `checklist.md` ends with an appendix mapping engine checkpoint ids to their meaning

## Preconditions

- `node` ≥ 20 on PATH (both helpers use global `fetch`).
- Network access to the target site and, unless `--no-engine`, to `https://auditai.cc`; with `--psi-api` also to `https://pagespeedonline.googleapis.com`.
- The helpers use Node `fetch` for every request (including the MCP POSTs) — do not reimplement them with `curl`; many projects deny-list `curl` POST.

## Process

### 0. Parse arguments and set up

- Collect every URL in `$ARGUMENTS` (bare domains get `https://`). The first is the **primary** page; the rest are extra pages to probe. If no URL → ask for one and stop.
- Flags: `--no-engine` skips Step 2; `--no-browser` skips Step 3; `--en` writes the report in English (default Polish); `--no-sample` skips Step 1c; `--psi-api` lets the PageSpeed step call the API.
- **Owner file inputs** (each optional, any subset, local files only): `--pages <csv>` a crawler's page export, `--links <csv>` a crawler's link export (Screaming Frog *All Inlinks* or the neutral `source,target[,anchor,status]` columns), `--gsc <folder>` the Search Console Page indexing export **unzipped** (a folder or its CSV files; a `.zip` is refused), `--psi <json>` a PageSpeed Insights API v5 response or a Lighthouse JSON report (repeatable), `--url-list <txt>` an owner URL list (one per line, an independent page list for orphans). Neutral columns and the alias table are in `owner-data.mjs`; an export with unrecognised headers is refused with the expected column names, never guessed.
- `SCRATCH=<session scratchpad dir>/seo-geo-audit/<domain>` — probe JSON goes there, never into the repo.
- **Mode resolution — before any request and before any report write:**
  - No file input → an ordinary run (Steps 1–6).
  - File inputs, no `--enrich`, no `--fresh`, and a report `.agents/handoffs/seo-geo-audit-*-<domain>.md` exists → **enrich** the newest one (automatic). No such report → an ordinary run that also reads the files.
  - `--enrich <report>` names the report: missing, unreadable, or of another domain than a URL also passed → refuse with the reason and stop (never a fallback to a live run). `--enrich` without a path → the newest report for the domain, else refuse.
  - Refused combinations (one line with the reason, then stop): `--enrich` with `--fresh`, `--enrich` with `--psi-api`, `--enrich` without any file input.
  - `--fresh` with files → a new full run (probe + files together), never an enrich.
  - A refused enrich is a message and a stop, not a question.
- **Enrich reads the report, not the scratchpad:** `## Rama biznesowa` (strategic URLs and classes), the `Adres główny:`, `Adres końcowy:` and `Sprawdzona strona:` lines under `## Dane`, and the `Pliki właściciela:` lines (kept kinds' files). It skips Steps 1, 1b, 1c, 2, 3 and `--psi-api`, runs Step 1d and merges in Step 5. **Rebuild the probe's indexability** from the `Sprawdzona strona: … — indeksowalna tak|nie|nieznane (<podstawa>)` lines: the `tak` URLs go to `--indexable`. An older report without these lines: no `Adres główny:` / `Adres końcowy:` → click depth `unknown` ("raport bez adresu głównego"); no template per page → PageSpeed results labelled template `nieznany`; no `## Rama biznesowa` → strategic pages taken as none, strategic-only rows `unknown` ("raport bez ramy biznesowej — uruchom pełny audyt"). Nothing is inferred from a scratch file name.
- **Report path guard — before any write, a fresh run and an enrich alike:** the report path must be git-ignored (`git check-ignore -q <report path>` exits 0) and not tracked (`git ls-files --error-unmatch <report path>` fails); an existing report file must not be a symlink (`test -L <report path>` fails); and the real directory of the report (`realpath` of its parent) must be the repository's real `.agents/handoffs`. Otherwise stop with one line naming the reason — for a missing exclude add the one-time setup from `handoff.md` (`.agents/handoffs/*` in `.git/info/exclude`) — and write nothing.
- Read `.claude/skills/seo-geo-audit/checklist.md` now; it drives Step 4.
- Site context (optional): if `.agents/product-marketing.md` or `.claude/product-marketing.md` exists, read it. Otherwise infer the site type (local business, e-commerce, SaaS, blog, corporate) from the probe and say which you assumed.
- **Business frame** (`Rama biznesowa`) — goal, strategic pages, market, CMS. Sources in order: the context file above; the URLs passed (they are selected for inspection — each one's class is decided from what the page is); else inferred after the primary probe from `title`, the nav `links`, `schemaTypes`, `lang` / hreflang / TLD and `cmsHints` (plus `security.poweredBy`) — stated in the report as `(wywnioskowana)`. **Never a question for a bare URL.**
- **Page classes** (`strategic`, `content`, `utility`, `legal-or-generated` — defined in `checklist.md`): the context file wins; else path, title and schema type decide (`/oferta`, `/uslugi`, `Product`, `Service` → `strategic`; `/blog`, `Article` → `content`; `/kontakt`, `/o-nas`, listings → `utility`; `/polityka-prywatnosci`, `/regulamin`, tag / author / date archives → `legal-or-generated`); unmatched → `content`.

### 1. Probe the pages (deterministic)

```bash
node .claude/skills/seo-geo-audit/fetch-site.mjs <primary-url> "$SCRATCH/home.json"
node .claude/skills/seo-geo-audit/fetch-site.mjs <extra-url> "$SCRATCH/<slug>.json" --page
```

The primary page runs the full probe; every extra page runs `--page` (page evidence only — host evidence such as robots, sitemap, llms.txt, bot access, soft-404 and well-known comes from `home.json` only). Then pick **up to 3 extra pages** when the user gave none: the strategic page (service/product), one article/blog page if the site has one, and the contact page — take candidates from `page.links` and `sitemaps[].sampleUrls`, only URLs on the primary's agreed host (its host and its www/apex twin; the probe already drops off-host `<loc>` values, check a user-passed or link-derived candidate the same way and list a rejected one as "poza uzgodnionym hostem — nie pobrano"). Probe the strategic page by the href its category page links with. More pages only when the user asks; this is a technical on-site audit, not a crawl.

Read each JSON with the Read tool. Each run with an output path also writes `<slug>.txt` (visible text) and `<slug>.html` (raw HTML) next to it — the trust round and the offer check read those, never `bodyTextSample` alone. The probe uses GET/HEAD, stays on the agreed host (input host and its www/apex twin); off-host targets are recorded as `offHost`, never requested. It does not run JavaScript — a `jsonLdBlocks: 0` or `emptyAppShell: true` here is a **hypothesis**, confirmed in Step 3.

### 1b. Path to the offer

One strategic page S and a category page C among the fetched pages (a listing page when one was fetched, else the primary). Walk, from evidence already fetched — no new request:

1. Is there a link in C's `page.links` to S (or to a URL S's redirect chain resolves to)?
2. Is its anchor descriptive?
3. Where does it lead — S's `redirects` chain, `page.status`, canonical / `canonicalTarget`?
4. Are the offer and the next action in the raw HTML — S's `.txt`, `page.cta` (forms, `tel:`, `mailto:`)? Render only on a raw/render gap (Step 3).

One evidence line per observation: `źródło <C url> · anchor "<text>" · cel <href> · <observation>`. A negative only after searching every fetched page's `links` and, when `linksTruncated`, its `.html` (ignoring comments and scripts): "nie znaleziono w próbie (sprawdzone: …)" — never "orphan"; this is a sample, not a crawl.

### 1c. Sitemap sample (bounded)

Unless `--no-sample` or an enrich:

```bash
node .claude/skills/seo-geo-audit/sitemap-sample.mjs "$SCRATCH/home.json" "$SCRATCH/sample.json"
```

It re-reads the sitemaps `home.json` found, collects their on-host `<loc>` list (M, written to `$SCRATCH/sitemap-urls.txt`), picks N by an even stride and GETs each without following redirects. Caps: 25 pages / 40 HTTP requests (at most 15 of them map reads) / 60 s / 10 s per request, GET only, agreed host only, sequential — every HTTP attempt counts, redirect hops of a sitemap included. Read `sample.json`: findings say "N z M w próbie" (`mLowerBound: true` → "M co najmniej"), `capHit` is reported when set, nothing is extrapolated to the site. `unknown` in `sample.json` (no readable sitemap) → the two sample rows are `unknown` with that reason.

### 1d. Owner files (local, when any file input is given)

Runs after Step 3 (and the PageSpeed step) in an ordinary run, and alone in an enrich:

```bash
node .claude/skills/seo-geo-audit/owner-data.mjs --out "$SCRATCH/owner-data.json" --host <primary> \
  --start <home.json page.finalUrl — the probe's final URL, recorded as `Adres końcowy:`> \
  --strategic <frame URLs, comma-separated> --indexable <probed indexable URLs> \
  [--sitemap-urls "$SCRATCH/sitemap-urls.txt"] [--pages <csv>] [--links <csv>] [--gsc <folder>]… [--psi <json>]… [--url-list <txt>]
```

Read only `owner-data.json`, never the raw files. Each `inputs[]` entry carries the file's scope, date (`dateSource: mtime` → write `(data pliku)`), rows read / kept, duplicates folded and rows of another host; an `unread` or `refused` input is reported with its reason and the expected columns. Rules: the owner's files stay local — no copy into the repo, never sent to the engine or the PageSpeed API; the Search Console export is passed unzipped. In an enrich, `--pages` / `--links` / `--url-list` / `--gsc` not given this time are passed from the kept kind's last file (every recorded `gsc` path) under `Pliki właściciela:` when it still exists with the same `odcisk` (fingerprint), and `--sitemap-urls` from the `Próba mapy:` list on the same condition; `--start` comes from `Adres końcowy:`.

### 2. Engine report (scored second opinion) — in the background

Unless `--no-engine`:

```bash
node .claude/skills/seo-geo-audit/auditai-mcp.mjs <primary-url> "$SCRATCH/auditai.json" pl
```

Run it with `run_in_background: true` and carry on with Step 3 — a fresh audit takes 1–5 minutes; a `cached: true` answer returns at once. Exit code `3` or a non-`COMPLETED` status means **no engine report** (site blocks the crawler, rate limit, worker failure). That is a fact about the engine run, not about the site: say "raport silnika niedostępny: <reason>" in the report and continue with Steps 1 + 3 only. Never invent a grade.

When it succeeds, read `auditai.json` and use: `overallGrade`, `overallScore`, `categoryGrades`, `checkpoints[].{id,name,result.status,result.message}`, `topBlockers`, `quickWins`, `retrievalScore`, `agentUnderstandability`, `aiProvenance`. When the engine and the probe disagree: a **fresh** engine run (`cached: false` in the script output) wins — it runs a headless browser and the full RFC 9309 robots evaluation. A **cached** run (`cached: true`; the engine clones any COMPLETED audit of the same URL from the last 24 h, and MCP cannot force a fresh one) may predate a fix or a new block, so the **probe wins** and the report says "raport silnika z cache (<completedAt>), rozbieżność: …". Note every disagreement either way. `reportUrl` goes into the report as the public link.

**Engine sanity check — a bad engine result may be a block, not a verdict.** Before quoting the engine, run this when **any** of these holds: the script exited 3, `overallGrade` is `D` or `F`, more than 5 checkpoints have `result.status: "unknown"`, or `discovery.waf-not-blocking` is not `pass`:

1. Look at `probe.wafProbeAsAuditAiBot` (the probe already fetched the page with the engine's own UA `AuditAI/1.0`) and `probe.wafProbeAsRetrievalBot`. `blocked: true`, or `textChars` far below the browser-UA `bodyTextChars`, means the site serves bots a challenge / empty page.
2. If blocked: the engine grade is **unreliable** — report it as "ocena silnika zaniżona/niedostępna przez blokadę botów (WAF/CDN)", move the block itself to **P1** (it also hides the site from real AI retrieval bots, checkpoint 1.8), and base every other verdict on the browser-UA probe and the Playwright render. Do not list the engine's `fail` checkpoints as site findings.
3. If not blocked (bots get the same 200 and similar text): the D/F grade stands — say explicitly that the block hypothesis was checked and ruled out.
4. If the engine failed for another reason (`server_busy`, rate limit, timeout): say that, and offer a rerun; it says nothing about the site.

Local engine: `AUDITAI_BASE=http://localhost:3000` when a dev server with worker is running; default is production.

### 3. Rendered check (Playwright MCP, optional) — confirm what GET cannot see

This step needs the Playwright MCP server (`mcp__playwright__*` tools). It is **optional**: when `--no-browser` is given or the tools are not available in this project, write "render check skipped" in the report, treat Step 1 results as unconfirmed, and continue. Otherwise:

Render **one page per template** — each probed page that stands for a distinct template (no new probe, no new page). Render only pages whose probe read an allowed final URL (`page.status` > 0, no `offHost`):

- `mcp__playwright__browser_navigate` to that page's **final URL** (`page.finalUrl`), wait for network idle.
- `mcp__playwright__browser_evaluate` once per page, returning in one object: `location.href`; per JSON-LD block `{valid: <JSON.parse ok on the full textContent>, chars, text: <first 20000 chars>, truncated: <chars > 20000>}` (validity is judged before cutting; a truncated block the fix would extend is read whole with one more evaluate of that block); `document.body.innerText.length`; `document.querySelectorAll('h1').length`; rendered `forms` / `a[href^="tel:"]` / `a[href^="mailto:"]` counts and up to 20 visible labels of `button, a[role=button], input[type=submit]` (the next action); on the strategic page, when raw and rendered text differ, the rendered `main` (or `body`) innerText cut to 3000 chars for the offer; `document.documentElement.scrollWidth > window.innerWidth` after `browser_resize` to 390×844 (mobile horizontal scroll, primary only); and `navigator.modelContext !== undefined`.
- When `location.href`'s host is not on the agreed host, discard that render: its verdicts are `unknown` ("render opuścił uzgodniony host").
- Compare each page with **its own** probe JSON: rendered JSON-LD > raw JSON-LD → schema is JS-injected (still counts, note that non-rendering crawlers miss it); rendered text ≫ raw text → SSR finding confirmed for that template. Without a render, verdicts that need it stay `unknown`.
- Console errors via `mcp__playwright__browser_console_messages` (errors only) — report only if they affect content rendering.

Close the browser with `mcp__playwright__browser_close` when done — also when this step aborts after the browser was opened. Do not browse beyond the probed pages.

### 3b. PageSpeed — the supplied file first

When `--psi` files are given, run the importer on them alone first and read only that summary (never the raw files):

```bash
node .claude/skills/seo-geo-audit/owner-data.mjs --out "$SCRATCH/psi-supplied.json" --host <primary> --psi <file>…
```

Match each result's URL (normalised) to the probed pages and through them to templates; several results for one template → the newest by date is reported, the others named; a result for a URL not in the run → reported under its own URL, template `nieznany`. **`--psi-api`** then calls the API **tylko dla szablonów bez wyniku** — one representative URL per uncovered template, at most 4:

```bash
node .claude/skills/seo-geo-audit/pagespeed-api.mjs <primary> "$SCRATCH/psi" <uncovered template URLs>
```

Its files join the `--psi` inputs of Step 1d. A `limit` / `timeout` / `redirect` answer leaves that URL `unknown` ("limit API PageSpeed — dostarcz plik wyniku"). Without `--psi` and `--psi-api` the PageSpeed rows stay `unknown`.

### 4. Evaluate against the checklist

Walk `checklist.md` sections A → J (J only from `sample.json` / `owner-data.json`). **Host rows** (robots, sitemap, llms.txt, bot access / WAF, soft-404 and the 404 back-links, well-known, the four-variant redirect round, markdown) run once, from `home.json`. **Page rows** (status, meta robots / snippet eligibility, canonical, hreflang, headings, title, description, schema, security headers, links, the page's own redirect chain, trust) run on **every** probed page where the row applies — so a P1 on a selling page and a template fault on two pages are found. For every row produce `pass` / `warn` / `fail` / `unknown` with the evidence value. Rules that override everything else:

- **Retrieval vs training bots.** Only OAI-SearchBot, Claude-SearchBot, Claude-User, PerplexityBot (and Googlebot/Bingbot for classic search) decide visibility. A blocked GPTBot/ClaudeBot/CCBot/Meta-ExternalAgent is the owner's policy — report it as information, **never** recommend allowing a training crawler, never count it against the site. Google-Extended is a Gemini-training opt-out, not an AI Overviews switch.
- **`unknown` is a valid verdict.** If a WAF returned 403 to the probe or a page could not be fetched, say so instead of guessing.
- **Bot-UA differential is a heuristic.** Real crawlers are IP-verified; a spoofed UA can get a different answer than the genuine bot. Report differences as "wskazanie" and recommend checking CDN bot-management logs, never as proven cloaking.
- **llms.txt, Content-Signal, Link headers, OKF** are cheap hygiene with **no confirmed ranking effect** — recommend, but label them that way.
- **No numbers you did not measure.** TTFB, counts, lengths and header values from the probe are fine; "+40% visibility" style claims are not.
- **Protocols go last.** WebMCP, MCP server card, A2A, agents.json, OpenAPI, NLWeb, DNS-AID, commerce protocols live only in the final "Do rozważenia później" block — never in blockers, never in quick wins, even when the engine marks them `fail`.
- **Landmarks, alt and `lang` (checklist section D)** are three SEO-side hints, not an accessibility audit — run `/wcag-audit <url>` for WCAG 2.2 AA.
- **Finding shape.** Every finding names a real example URL (`Przykład`), its evidence (`Dowód`) and its scope (`Zasięg`): `strona | szablon | serwis` plus "N z M sprawdzonych stron", M = the pages on which that check ran. `serwis` only for robots.txt, sitemap, llms.txt and well-known files; headers and redirects are per URL → `strona` / `szablon`. Group one template's faults into one finding before writing. Never extrapolate from the sample to the whole site.
- **Deliberate `noindex`.** `noindex` / `none` on a `legal-or-generated` page is intentional: no finding, in both the meta robots and the snippet-eligibility rows and for engine checkpoint 1.7 — the engine score is quoted unchanged.
- **Trust (checklist section F)** is decided from the side files (`.txt` / `.html`) and `links`, never from `bodyTextSample` alone; owner-only facts go to "Do uzupełnienia przez właściciela".
- **Wording.** Probability, not promises: "zwiększa szansę", "utrudnia" — never a ranking position or a guaranteed citation.
- **Site-wide rows (checklist section J)** come only from `owner-data.json` (`rows.<name>`) and `sample.json`, per checklist J. A file-derived count names the file's scope and date (`Zasięg: serwis (plik) — N z M adresów w <plik> (<zakres>, <data>)`), a sample count says "N z M w próbie"; graph rows are stated "w zakresie pliku". A row whose input is absent stays `unknown` and the closing block names the file.
- **"Orphan"** only per the checklist rule: a link export, an independent page list and indexability evidence; a candidate without evidence is "brak dowodu indeksowalności", never an orphan.
- **Search Console absence** of a URL "nie dowodzi stanu" (the export lists up to 1000 examples per reason) — never a verdict; an expected-alternate reason is a status, not a finding.
- **PageSpeed:** Lighthouse lab, CrUX for the URL and CrUX for the origin are never mixed; one URL per template; one line per opportunity with ≤ 5 resources.
- **Priorities for section J** per checklist J (Search Console not-indexed intended target → P1; strategic orphan / link to an error / strategic depth or inbound `fail` → P2; the rest P3).

Then assign priorities (P1 blokery → P4 do rozważenia) per the checklist. Inside each bucket rank by page class (`strategic` → `utility` → `content` → `legal-or-generated`), then by impact, then by fix cost — the class orders findings, it never moves one to another bucket.

### 5. Write the report

Path: **`.agents/handoffs/seo-geo-audit-YYYY-MM-DD-<domain>.md`** — the same local scratchpad `/handoff` uses (per-clone excluded via `.git/info/exclude`, see `handoff.md` for the one-time setup; create the directory if missing, never commit the report; the Step 0 report path guard runs before the write). Language: Polish (English with `--en`).

**Enrich merge rule** (an enrich edits the existing report in place):

- Every file-derived finding and section J row carries `Źródło: plik <kind> <file> (<date>)`, `<kind>` ∈ `strony | linki | gsc | psi | lista-url | mapa`; a row built from several kinds lists them all (`rows.<name>.source`).
- Replace by kind: every finding and row of each kind given this time is replaced; those of kinds not given are kept. `psi` is merged per measured URL: a new result replaces only the earlier result for the same URL or the same template's representative; results for other templates stay.
- Findings from the probe, the sample and the engine are never touched.
- Rows that need several kinds (links + pages; the orphan row also every independent list in its `Źródło:` — `lista-url`, `gsc`, `mapa`) are recomputed whenever one of their kinds is given, from the new file and each kept kind's last file under `Pliki właściciela:` (the sitemap list under `Próba mapy:`) when it still exists with the same fingerprint; when any of them is gone or changed they stay as they were, with their old value, date and `Źródło:` line.
- Replaying the same file changes nothing but the `Wzbogacono:` line; a corrected crawl removes the finding it no longer supports.
- Recompute the `## Werdykt` table and the closing block from the merged result (a decided `unknown` names the file that decided it) and add `- Wzbogacono: <date> — <files>` under `## Dane`.

Structure — keep headings exactly, fill with facts:

```markdown
# Audyt SEO + GEO — <domain> (<date>)

## Werdykt
<2–4 sentences: what the site does well, what blocks it, the single most important move.>

| Obszar | Status | Najważniejszy problem |
| Indeksowanie i crawl | ✅/⚠️/❌ | … |
| Dostęp botów AI | … | … |
| Pliki dla AI (llms.txt itd.) | … | … |
| Renderowanie i semantyka | … | … |
| On-page SEO | … | … |
| Dane strukturalne | … | … |
| Nagłówki bezpieczeństwa | … | … |
| Zaufanie (E-E-A-T) | … | … |

**Silnik Audit AI:** <grade> (<score>/100), typ strony <siteType>, <N> checkpointów: <fails> fail / <warns> warn — <reportUrl>
(or: raport silnika niedostępny — <reason>)

## Rama biznesowa
- **Źródło:** plik kontekstu | podane URL-e | wywnioskowana
- **Cel i strony strategiczne:** <url — klasa, one line each>
- **Rynek:** <język / kraj / TLD>
- **CMS:** <generator / wskazówki albo "nie rozpoznano">

## P1 — Blokery
### <finding title>
- **Problem:** …
- **Przykład:** <url>
- **Dowód:** `<probe field>` = `<value>` / nagłówek / DOM
- **Zasięg:** strona | szablon | serwis — N z M sprawdzonych stron (section J: `serwis (plik) — N z M adresów w <plik> (<zakres>, <data>)` or `N z M w próbie`)
- **Źródło:** plik <kind> <file> (<date>) — only on a file-derived finding
- **Wpływ:** SEO | GEO | oba — one sentence
- **Fix:** concrete change (snippet when it is a one-liner: robots.txt group, meta tag, JSON-LD skeleton)
- **Weryfikacja po wdrożeniu:** <how to check the fix — P1 and the top 3–5 only>

## P2 — Duży wpływ
(same shape)

## P3 — Quick wins
(same shape, shorter)

## Ścieżka do oferty
<one evidence line per observation: źródło <url> · anchor "<text>" · cel <href> · <observation>; or "nie znaleziono w próbie (sprawdzone: …)">

## Zaufanie (E-E-A-T)
<the section F rows: verdict, example URL, evidence>

### Do uzupełnienia przez właściciela
<owner-only facts the audit could not read: credentials, the real author, a reviewer — or "brak">

## Retrieval Score / AI Vision (z silnika, jeśli dostępne)
<quote the engine's findings; do not re-derive>

## Serwis — pliki właściciela i próba mapy
<one line per section J row: verdict, count with scope and date or "N z M w próbie", `Źródło:` kinds — or `unknown → <file that would decide it>`>

## Wydajność (PageSpeed)
<per URL / template: Lighthouse lab block (score, five metrics, form factor, date) · CrUX URL block · CrUX origin block — a missing block says "brak danych CrUX"; then one line per opportunity: savings · ≤ 5 resource URLs; or "brak wyniku PageSpeed → `--psi <plik>` albo `--psi-api`">

## Do rozważenia później — protokoły agentowe
<what exists, what is missing, in maturity order; one line each; explicit "wdrażać po P1–P3">

## Czego ten audyt nie mierzy
<the list from checklist.md, verbatim>

## Dane
- Probe: <SCRATCH paths: home.json + <slug>.json, with their .txt / .html side files>
- Engine JSON: <path or "brak">
- Render check: wykonany (<pages>) / pominięty
- Adres główny: <primary url>
- Adres końcowy: <home.json page.finalUrl — the click-depth start an enrich reuses>
- Sprawdzona strona: <url> — klasa <class> — szablon <template label> — indeksowalna tak|nie|nieznane (<podstawa: status, meta robots, canonical>)   ← one line per probed page, render or not
- Próba mapy: sample.json (N z M) · lista <absolute path of sitemap-urls.txt> · odcisk <size:mtime> / pominięta (<reason>)
- Pliki właściciela: <kind> <absolute path> · odcisk <fingerprint> (<zakres>, <data>)   ← one line per `owner-data.json` input, or "brak"
- Wzbogacono: <date> — <files>   ← one line per enrich

## Co rozstrzygnie otwarte punkty
<one line per `unknown`: <punkt> → <plik/raport z tabeli "What decides an unknown" w checklist.md>>
```

The report is a local, git-excluded file, so the full paths under `Pliki właściciela:` and `Próba mapy:` are allowed there — they are what lets a later enrich find a kept kind's file; a missing file or a changed fingerprint means a row built from several kinds keeps its old value and source. Every finding must have a **Przykład**, a **Dowód** and a **Zasięg** line. A section with nothing in it says "brak" — do not pad. A JSON-LD fix gives one block per page type in the sample, with only facts visible on that page; owner-only fields are `"DO UZUPEŁNIENIA"`, a valid existing block is kept and extended, and no `AggregateRating` / `Review` is added without reviews visible on the page.

### 6. Chat summary and next step

In the chat, print only:

1. The `Obszar | Status` table and the engine grade line.
2. Top 3–5 concrete problems (one line each, with the fix and how to verify it in a few words).
3. The report path (and "wzbogacono" for an enrich).
4. One line naming the owner files read (kind + file name) — or, when none, the files that would decide the open section J rows.
5. **Rekomendacja dalszych kroków**, pick one:
   - P1/P2 findings need design decisions (SSR migration, CMS change, schema model for many page types) → `/brainstorm <topic>` with the report path as input.
   - Only template-level fixes → propose a task list (one line per task, grouped P1→P3) the user can paste into their tracker.
   - Site is clean except P4 → say so; protocols as an optional follow-up.

No procedural narration. Ask nothing unless a URL is missing. An engine/probe disagreement is resolved by Step 2's rules (fresh vs cached vs blocked) or reported as `unknown` with the evidence that would decide it — never a question.

## Rules

- **Read-only on the target.** GET/HEAD requests on the agreed host and one browser render per template; the sitemap sample is capped at 25 pages / 40 requests / 60 s, GET only. Never submit forms, never POST to the audited site.
- **Nothing is written to the repo** except the report in `.agents/handoffs/` and nothing in `/tmp`; the owner's files and the importer output stay in the scratchpad (`owner-data.mjs` refuses an `--out` inside the repository).
- **PageSpeed API only with `--psi-api`**, only the run's own URLs on the agreed host, only the endpoint `pagespeedonline.googleapis.com`; the owner's files are never sent anywhere.
- **Audit AI rules beat generic SEO lore** where they conflict (bots, llms.txt, schema partial credit, training policy). Checklist rows cite the engine checkpoint so the mapping is auditable.
- **Engine failure ≠ site failure.** Report it as unavailable and continue.
- **One run, one report file** — a fresh run the same day overwrites it (say so); an enrich edits the existing report in place.
- Report language PL by default; code, snippets, field names stay English.
