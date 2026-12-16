import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import {
  parseTables, parseBacklog, loadInventory, loadSystem, checkBacklog, checkSystem,
  renderStoryMap, replaceRegion, locateRegions, main, chainPaths, impactOf,
  loadPlanTasks, staleTaskWarnings, SCOPES, PRE_SCOPE_MESSAGE, NO_CORE_WARNING,
  PRE_DETAIL_MESSAGE, EPIC_DIR, readBacklogFiles, backlogFingerprint, epicSlug, epicFileName,
  renderMeta, renderEpicFile, checkAgainstRoot, fenceScanner, QUALITY_MARKERS, regressionTag,
  REGRESSION_TAG_PREFIX, reviewFingerprint, reviewState, reviewGateMessage, recordUnchecked, skipReview,
  resolveTask, collidingPlaces, readAdoption,
} from './backlog-check.mjs';

const SCRIPT = fileURLToPath(import.meta.url).replace(/\.test\.mjs$/, '.mjs');

// ---------------------------------------------------------------------------------------------
// Fixtures — a 3-epic, 7-task greenfield project; every negative case mutates one of these.
// ---------------------------------------------------------------------------------------------

const PRD = `# PRD — Shop

## 3. Goals
- **G-1** — first order placed within 2 minutes by 2026-12-01
- **G-2** — (withdrawn) legacy goal

## 5. Requirements
- **R-1** — WHEN a user signs in, the system shall issue a session. Traces: G-1
- **R-2** — WHEN an order is placed, the system shall confirm it. Traces: G-1
- **R-3** — (withdrawn) old export requirement

## 6. Non-functional
| NFR | Characteristic | What | Target | Method |
|---|---|---|---|---|
| NFR-1 | Performance | sign-in | p95 < 300 ms | k6 |
`;

const DISCOVERY = `# Discovery — Shop

## Flows

### FL-1 — Place order

**Critical:** yes

- **FL-1.A1** — Sign in
- **FL-1.A2** — Place order
- **FL-1.A3** — Receive confirmation

### FL-2 — Reporting

**Critical:** no

- **FL-2.A1** — View report

## Business rules

- **BR-1** — an order needs at least one line
`;

const ARCHITECTURE = `# Architecture — Shop

## Decisions

| AD | Context | Dimension | Decision | Binds | Prevents | Rule | Status | Evidence |
|---|---|---|---|---|---|---|---|---|
| AD-1 | all | deployment unit | modular monolith | … | … | … | active | \`NFR-1\` |
| AD-2 | identity | auth | sessions | … | … | … | active | \`R-1\` |
| AD-3 | orders | storage | document store | … | … | … | superseded by AD-5 | \`BR-1\` |
| AD-4 | orders | queue | self-hosted broker | … | … | … | withdrawn | — |
| AD-5 | orders | storage | relational | … | … | … | active | \`BR-1\` |
`;

const SYSTEM = `schema: 1
nodes:
  - id: platform-core
    name: Platform Core
    kind: trunk
  - id: identity
    name: Identity
    kind: branch
    parent: platform-core
    subdomain: generic
  - id: authn
    name: Authentication
    kind: leaf
    parent: identity
  - id: business-core
    name: Business Core
    kind: branch
    parent: platform-core
    subdomain: core
  - id: orders
    name: Orders
    kind: leaf
    parent: business-core
    criticality: critical
  - id: integration
    name: Integration
    kind: branch
    parent: platform-core
    subdomain: supporting
  - id: notification
    name: Notification
    kind: twig
    parent: integration
  - id: email
    name: Email
    kind: leaf
    parent: notification
  - id: data-analytics
    name: Data & Analytics
    kind: branch
    parent: platform-core
    subdomain: supporting
  - id: reporting
    name: Reporting
    kind: leaf
    parent: data-analytics
  - id: cloud
    name: Cloud
    kind: root
links:
  - from: orders
    to: notification
    kind: events
  - from: identity
    to: business-core
    kind: ohs
flows:
  - id: place-order
    name: Place order
    critical: true
    fl: FL-1
    steps: [authn, orders, email]
`;

const TASK_HEADER = `| ID | Epic | Task | Type | Size | Pts | Depends on | Scope | Node | Traces | Status | Jira | Ref |
|----|------|------|------|------|-----|------------|-------|------|--------|--------|------|-----|`;

const TASK_ROWS = [
  '| E0-1 | E0 | Project scaffold | tech | H | 8 | — | CORE | platform-core | AD-1 | TODO | — | — |',
  '| E0-2 | E0 | Auth skeleton | tech | M | 4 | E0-1 | CORE | authn | AD-2, NFR-1 | TODO | — | — |',
  '| E1-1 | E1 | Sign in | story | M | 4 | E0-2 | MUST | authn | R-1, FL-1.A1 | TODO | — | — |',
  '| E1-2 | E1 | Place order | story | H | 8 | E0-1 | MUST | orders | R-2, FL-1.A2, AD-5 | TODO | — | — |',
  '| E1-3 | E1 | Confirmation email | story | M | 4 | E1-2 | MUST | email | FL-1.A3, G-1 | TODO | — | — |',
  '| E2-1 | E2 | Report view | story | H | 8 | E1-2 | MUST | reporting | FL-2.A1, BR-1 | TODO | — | — |',
  '| E2-2 | E2 | Report export | story | M | 4 | E0-1 | MUST | — | FL-2.A1 | TODO | — | — |',
];

const ACS = `### E0-1 — Project scaffold
- **E0-1.AC1** — Given a clean clone, when \`npm test\` runs, then it passes.

### E0-2 — Auth skeleton
- **E0-2.AC1** — Given no session, when a protected route is hit, then 401.

### E1-1 — Sign in
- **E1-1.AC1** — Given valid credentials, when the user signs in, then a session is issued.
- **E1-1.AC2** — Given wrong credentials, when the user signs in, then no session and a generic error.

### E1-2 — Place order
- **E1-2.AC1** — Given a cart with one line, when the user places the order, then it is confirmed.
- **E1-2.AC2** — Given an empty cart, when the user places the order, then it is rejected (BR-1).

### E1-3 — Confirmation email
- **E1-3.AC1** — Given a confirmed order, when the event is published, then an email is sent.

### E2-1 — Report view
- **E2-1.AC1** — Given orders exist, when the report opens, then totals match.

### E2-2 — Report export
- **E2-2.AC1** — Given a report, when export is clicked, then a CSV downloads.`;

const OUTSIDE_HEADER = `| ID | Owner | Item | Needed by | Starts after | Traces | Notes |
|----|-------|------|-----------|--------------|--------|-------|`;
const OUTSIDE_ROWS = ['| X-1 | DevOps | Deployment pipeline | E0-1 | — | — | — |'];

function backlogMd({ rows = TASK_ROWS, epics, header, detail = 'full', markers = true, taskHeader = TASK_HEADER, outside = OUTSIDE_ROWS, outsideHeader = OUTSIDE_HEADER } = {}) {
  const epicRows = epics ?? [
    '| E0 | Foundation | skeleton everything stands on | monolith is enough | 12 | — | — |',
    '| E1 | Ordering | first order placed (G-1) | users accept email confirmation | 16 | E0 | — |',
    '| E2 | Reporting | owners see totals | daily granularity suffices | 12 | E1 | — |',
  ];
  return `# Shop — Backlog (Epics + Tasks)
${header ?? '**Date:** 2026-10-10 · **Source PRD:** `docs/PRD.md` · **Architecture:** `docs/architecture.md` · **Jira namespace:** `shop` · **Sizes:** M=4 · H=8 · XH=16 points (currency, not hours)'}
${detail === null ? '' : `**Detail:** ${detail}\n`}
## Epic map
| Epic | Title | Outcome | Key assumption | Pts | Depends on | Jira |
|------|-------|---------|----------------|-----|------------|------|
${epicRows.join('\n')}

**E0** — appetite: small · cut first: nothing
**E1** — appetite: medium · cut first: E1-3

## Task table
${taskHeader}
${rows.join('\n')}

## Story map
${markers ? '<!-- storymap:begin -->\n(generated by backlog-check --write)\n<!-- storymap:end -->' : '(no markers)'}

${outside === null ? '' : `## Outside the dev backlog
${outsideHeader}
${outside.join('\n')}

`}## External blockers
- none

## Open questions
- none

## Consciously out of scope
- payments
`;
}

const LEGACY_BACKLOG = `# Old — Backlog
## Epic map
| Epic | Title | Depends on |
|---|---|---|
| E0 | Foundation | — |
## Work packages — pipeline inputs
| Package | Task scope | Depends on | Entry | Status |
|---|---|---|---|---|
| MVP | E0-1 | — | /brainstorm | TODO |
## Task table
| ID | Epic | Task | Description | Dependencies | Difficulty | Type | Wave | Status | Ref |
|---|---|---|---|---|---|---|---|---|---|
| E0-1 | Foundation | scaffold | … | — | S | — | 1 | TODO | — |
`;

// Today's pre-Scope shape: Wave / Slice instead of Scope.
const PRE_SCOPE_BACKLOG = `# Shop — Backlog (Epics + Tasks)
**Date:** 2026-10-10 · **Source PRD:** \`docs/PRD.md\`

## Epic map
| Epic | Title | Outcome | Key assumption | Pts | Depends on | Jira |
|------|-------|---------|----------------|-----|------------|------|
| E0 | Foundation | skeleton | monolith is enough | 12 | — | — |

## Task table
| ID | Epic | Task | Type | Size | Pts | Depends on | Wave | Slice | Node | Traces | Status | Jira | Ref |
|----|------|------|------|------|-----|------------|------|-------|------|--------|--------|------|-----|
| E0-1 | E0 | Project scaffold | tech | H | 8 | — | 0 | WS | platform-core | AD-1 | TODO | — | — |
| E0-2 | E0 | Auth skeleton | tech | M | 4 | E0-1 | 0 | WS | authn | AD-2, NFR-1 | TODO | — | — |

## Acceptance criteria
### E0-1 — Project scaffold
- **E0-1.AC1** — Given a clean clone, when \`npm test\` runs, then it passes.

## Story map
<!-- storymap:begin -->
<!-- storymap:end -->

## Parallel plan
<!-- lanes:begin -->
<!-- lanes:end -->
`;

// Stage-B shape: a Scope backlog whose criteria still sit in its own `## Acceptance criteria` section.
const PRE_DETAIL_BACKLOG = backlogMd({ detail: null }).replace('## Story map', `## Acceptance criteria\n${ACS}\n\n## Story map`);

/** Criteria lines of an `ACS`-shaped text, keyed by the `### <Task id>` block they sit in (`null` = before any). */
function acsByBlock(acs) {
  const blocks = new Map();
  let block = null;
  for (const line of acs.split('\n')) {
    const h = /^###\s+(E\d+-\d+)\b/.exec(line);
    if (h) { block = h[1]; continue; }
    if (line.trim() === '') continue;
    blocks.set(block, [...(blocks.get(block) ?? []), line]);
  }
  return blocks;
}

/**
 * The Epic files that belong to a backlog `md`: one file per Epic prefix of its Task table rows, one
 * block per row (Summary, Goal, In scope, Out of scope, `### Acceptance criteria` + the lines of
 * `acs` under that Task's `###` heading). `drop` omits blocks, `plain` omits Goal / scope, `noSummary`
 * omits the Summary, `extra` appends text to a file by Epic id, `extraFiles` adds whole files,
 * `touches` writes `**Touches:**` lines under that Task's Summary (keyed by Task id; an array writes one line each).
 * Copyable by other tests: it needs only the Task table and the Epic map of `md`.
 */
function epicFilesFor(md, { acs = ACS, drop = [], plain = [], noSummary = [], extra = {}, extraFiles = [], touches = {} } = {}) {
  const tables = parseTablesLocal(md);
  const taskTable = tables.find((t) => ['ID', 'Epic', 'Size'].every((h) => t.header.includes(h)));
  const epicTable = tables.find((t) => ['Epic', 'Title', 'Pts'].every((h) => t.header.includes(h)) && !t.header.includes('ID'));
  const titles = new Map((epicTable?.rows ?? []).map((r) => [clean(r.Epic), clean(r.Title)]));
  const blocks = acsByBlock(acs);
  const byEpic = new Map();
  const seen = new Set();
  for (const r of taskTable?.rows ?? []) {
    const id = clean(r.ID);
    if (!/^E\d+-\d+$/.test(id) || seen.has(id)) continue;
    seen.add(id);
    const epic = id.split('-')[0];
    if (!byEpic.has(epic)) byEpic.set(epic, []);
    if (!drop.includes(id)) byEpic.get(epic).push({ id, title: clean(r.Task) });
  }
  const files = [...byEpic].map(([epic, tasks], i) => {
    const title = titles.get(epic) ?? 'Epic';
    const out = [`# ${epic} — ${title}`, ''];
    if (i === 0 && blocks.has(null)) out.push(...blocks.get(null), '');
    for (const t of tasks) {
      out.push(`## ${t.id} — ${t.title}`);
      if (!noSummary.includes(t.id)) out.push(`**Summary:** ${t.title} for the shop.`);
      if (Object.hasOwn(touches, t.id)) out.push(...[].concat(touches[t.id]).map((v) => `**Touches:** ${v}`));
      if (!plain.includes(t.id)) out.push(`**Goal:** deliver ${t.title.toLowerCase()}.`, '**In scope:** the happy path and its errors.', '**Out of scope:** admin tooling.');
      out.push('### Acceptance criteria', ...(blocks.get(t.id) ?? []), '');
    }
    if (extra[epic]) out.push(extra[epic], '');
    return { name: `${epic}-${title.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '')}.md`, text: out.join('\n') };
  });
  return [...files, ...extraFiles];
}
const clean = (cell) => (cell ?? '').replace(/[`*]/g, '').trim();
function parseTablesLocal(md) {
  const split = (line) => line.trim().replace(/^\|/, '').replace(/\|$/, '').split('|').map((c) => c.trim());
  const lines = md.split(/\r?\n/);
  const tables = [];
  for (let i = 0; i + 1 < lines.length; i += 1) {
    if (!lines[i].trim().startsWith('|') || !/^\s*\|?\s*:?-{3,}/.test(lines[i + 1])) continue;
    const header = split(lines[i]).map(clean);
    const rows = [];
    let j = i + 2;
    for (; j < lines.length && lines[j].trim().startsWith('|'); j += 1) {
      const cells = split(lines[j]);
      rows.push(Object.fromEntries(header.map((h, k) => [h, cells[k] ?? ''])));
    }
    tables.push({ header, rows });
    i = j - 1;
  }
  return tables;
}
/** The Shop fixture's Epic files (E0, E1, E2). */
const epicFiles = (opts = {}) => epicFilesFor(backlogMd(), opts);

function writeEpicFiles(dir, files) {
  fs.mkdirSync(dir, { recursive: true });
  for (const f of files) fs.writeFileSync(path.join(dir, f.name), f.text);
}

function project({ prd = PRD, prdName = 'docs/PRD.md', discovery = DISCOVERY, architecture = ARCHITECTURE, system = SYSTEM, backlog = backlogMd(), epicFiles: files } = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'backlog-check-'));
  fs.mkdirSync(path.join(dir, '.agents'));
  fs.mkdirSync(path.join(dir, 'docs', 'map'), { recursive: true });
  if (prd !== null) fs.writeFileSync(path.join(dir, prdName), prd);
  if (discovery !== null) fs.writeFileSync(path.join(dir, 'docs', 'discovery.md'), discovery);
  if (architecture !== null) fs.writeFileSync(path.join(dir, 'docs', 'architecture.md'), architecture);
  if (system !== null) fs.writeFileSync(path.join(dir, 'docs', 'map', 'system.yaml'), system);
  if (backlog !== null) fs.writeFileSync(path.join(dir, '.agents', 'backlog.md'), backlog);
  const set = files ?? (backlog === null ? [] : epicFilesFor(backlog));
  if (set.length) writeEpicFiles(path.join(dir, EPIC_DIR), set);
  return dir;
}

/** A `.agents/.pending-update` candidate: PRD + backlog + its Epic files under `backlog/`. */
function writeCandidate(dir, backlog, files = epicFilesFor(backlog), prd = PRD) {
  const cand = path.join(dir, '.agents', '.pending-update');
  fs.mkdirSync(cand, { recursive: true });
  fs.writeFileSync(path.join(cand, 'PRD.md'), prd);
  fs.writeFileSync(path.join(cand, 'backlog.md'), backlog);
  if (files.length) writeEpicFiles(path.join(cand, 'backlog'), files);
  return cand;
}

function run(dir, ...flags) {
  const r = spawnSync(process.execPath, [SCRIPT, '--root', dir, ...flags], { encoding: 'utf8' });
  return { code: r.status, out: r.stdout + r.stderr };
}

/**
 * Parse + check of a `project()` directory's backlog set (the directory carries the PRD and the
 * system map). The Epic files are the ones on disk; handed another backlog text, they are
 * re-derived from it (`epicFilesFor`) unless `epicFiles` is passed explicitly. Runs through
 * `checkAgainstRoot`, so the resolver-backed "≥ 1 criterion under full" rule is included.
 */
function check(dir, backlog, { epicFiles: files } = {}) {
  const onDisk = readBacklogFiles(path.join(dir, '.agents', 'backlog.md'));
  const md = backlog ?? onDisk.md;
  const set = files ?? (backlog === undefined ? onDisk.epicFiles : epicFilesFor(md));
  const parsed = parseBacklog(md, { epicFiles: set });
  return checkAgainstRoot(dir, parsed);
}
/** A project from one mutation: backlogMd options plus the epicFilesFor options, or `files(md)`. */
const shop = (mutation = {}, extra = {}) => {
  const md = backlogMd(mutation);
  return project({ backlog: md, epicFiles: mutation.files ? mutation.files(md) : epicFilesFor(md, mutation), ...extra });
};

const withRow = (id, replacement) => TASK_ROWS.map((r) => (r.startsWith(`| ${id} |`) ? replacement : r));
const hasError = (res, re) => res.errors.some((e) => re.test(e));

// ---------------------------------------------------------------------------------------------
// Parsing
// ---------------------------------------------------------------------------------------------

test('parseTables keys rows by header text and ignores prose', () => {
  const tables = parseTables('intro\n| A | **B** |\n|---|---|\n| 1 | x \\| y |\n\ntext\n| Only | header |\n');
  assert.equal(tables.length, 1);
  assert.deepEqual(tables[0].header, ['A', 'B']);
  assert.equal(tables[0].rows[0].A, '1');
  assert.equal(tables[0].rows[0].B, 'x \\| y');
});

test('parseBacklog reads epics, tasks, the Epic files\' criteria and details, and the header fields', () => {
  const b = parseBacklog(backlogMd(), { epicFiles: epicFiles() });
  assert.equal(b.legacy, false);
  assert.equal(b.preDetail, false);
  assert.deepEqual(b.epics.map((e) => e.id), ['E0', 'E1', 'E2']);
  assert.equal(b.tasks.length, 7);
  assert.deepEqual(b.tasks[3].traces, ['R-2', 'FL-1.A2', 'AD-5']);
  assert.equal(b.tasks[6].node, null);
  assert.equal(b.acs.length, 9);
  assert.equal(b.acs[2].block, 'E1-1');
  assert.equal(b.acs[2].file, 'E1-ordering.md');
  assert.equal(b.acs[2].inCriteria, true);
  assert.deepEqual(Object.keys(b.acs[2]).sort(), ['block', 'file', 'id', 'inCriteria', 'line', 'outText', 'task', 'text']);
  assert.equal(b.details.get('E1-1').summary, 'Sign in for the shop.');
  assert.equal(b.details.get('E1-1').file, 'E1-ordering.md');
  assert.equal(b.details.get('E1-1').goal, 'deliver sign in.');
  assert.deepEqual(b.files.map((f) => [f.name, f.epic, f.taskIds.length]), [['E0-foundation.md', 'E0', 2], ['E1-ordering.md', 'E1', 3], ['E2-reporting.md', 'E2', 2]]);
  assert.deepEqual(b.files.map((f) => f.text), epicFiles().map((f) => f.text), 'each Epic file keeps its text');
  assert.equal(b.detail, 'full');
  assert.equal(b.sourcePrd, 'docs/PRD.md');
  assert.equal(parseBacklog(backlogMd()).acs.length, 0, 'no Epic files → no criteria; the checker decides');
  assert.equal(parseBacklog(backlogMd({ detail: null })).detail, null);
});

test('parseEpicFile (through parseBacklog): label paragraphs, continuation lines, CRLF and meta lines', () => {
  const text = '# E1 — Ordering\r\n\r\n## E1-1 — Sign in\r\n> Size M (4) · stale\r\n**Summary:** one\r\n  more\r\n**Goal:** g\r\n### Acceptance criteria\r\n- **E1-1.AC1** — Given a,\r\n  When b, Then c.\r\n';
  const b = parseBacklog(backlogMd(), { epicFiles: [{ name: 'E1-ordering.md', text }] });
  assert.equal(b.details.get('E1-1').summary, 'one more', 'the meta line is no label text');
  assert.equal(b.details.get('E1-1').goal, 'g');
  assert.equal(b.acs[0].text, 'Given a, When b, Then c.');
  assert.deepEqual(b.problems, []);
});

test('outbound: an [internal] span is cut per source line before folding', () => {
  const text = '# E1 — Ordering\n\n## E1-1 — Sign in\n**Goal:** public [internal] secret\ncontinued public\n**In scope:** [internal] all private\n**Out of scope:** none\n';
  const d = parseBacklog(backlogMd(), { epicFiles: [{ name: 'E1-ordering.md', text }] }).details.get('E1-1');
  assert.equal(d.outbound.goal, 'public continued public');
  assert.equal(d.goal, 'public [internal] secret continued public', 'the raw text stays for the local readers');
  assert.equal(d.outbound.inScope, '', 'a fully private line publishes nothing');
  assert.equal(d.outbound.outOfScope, 'none');
});

test('outbound: an [internal] span in a criterion is cut per source line, from the Epic file and from a spec', () => {
  const crit = (id) => `- **${id}.AC1** — Given x [internal] secret\n  then public`;
  const fromEpic = shop({ acs: ACS.replace('- **E1-1.AC1** — Given valid credentials, when the user signs in, then a session is issued.', crit('E1-1')) });
  const fromSpec = withSpec('Approved', '.agents/specs/2026-11-02-place-order.md', crit('E1-2'));
  for (const [dir, id] of [[fromEpic, 'E1-1'], [fromSpec, 'E1-2']]) {
    const { md, epicFiles: files } = readBacklogFiles(path.join(dir, '.agents', 'backlog.md'));
    const parsed = parseBacklog(md, { epicFiles: files });
    const r = resolveTask(dir, parsed, parsed.tasks.find((t) => t.id === id));
    assert.equal(r.current[0].outText, 'Given x then public', id);
    assert.equal(r.current[0].text, 'Given x [internal] secret then public', id);
  }
});

test('parseEpicFile: criteria under a #### sub-heading inside ### Acceptance criteria count; the sub-heading ends a continuation', () => {
  const acs = ACS.replace('### E2-2 — Report export\n', '### E2-2 — Report export\n#### Happy path\n')
    + '\n#### Errors\n  not a continuation of AC1\n- **E2-2.AC2** — Given no orders, when export is clicked, then an empty CSV downloads.';
  const dir = shop({ acs });
  assert.deepEqual(check(dir).errors, []);
  const { md, epicFiles: files } = readBacklogFiles(path.join(dir, '.agents', 'backlog.md'));
  const mine = parseBacklog(md, { epicFiles: files }).acs.filter((a) => a.task === 'E2-2');
  assert.deepEqual(mine.map((a) => [a.id, a.block, a.inCriteria]), [['E2-2.AC1', 'E2-2', true], ['E2-2.AC2', 'E2-2', true]]);
  assert.equal(mine[0].text, 'Given a report, when export is clicked, then a CSV downloads.');
});

test('parseEpicFile: a fenced code sample in a criterion continuation is text — no heading, label or criterion inside it', () => {
  const sample = [
    '- **E2-2.AC1** — Given a report, when export is clicked, then a CSV downloads:',
    '  ```sh',
    '# comment',
    '## E0-9 — x',
    '**Goal:** not a label',
    '- **E2-2.AC7** — not a criterion',
    '  ```',
    '- **E2-2.AC2** — Given no orders, when export is clicked, then an empty CSV downloads.',
  ].join('\n');
  const acs = ACS.replace('- **E2-2.AC1** — Given a report, when export is clicked, then a CSV downloads.', sample);
  const dir = shop({ acs });
  assert.deepEqual(check(dir).errors, []);
  const { md, epicFiles: files } = readBacklogFiles(path.join(dir, '.agents', 'backlog.md'));
  const b = parseBacklog(md, { epicFiles: files });
  assert.deepEqual(b.problems, []);
  assert.deepEqual(b.files.find((f) => f.epic === 'E2').taskIds, ['E2-1', 'E2-2']);
  assert.deepEqual(b.acs.filter((a) => a.task === 'E2-2').map((a) => [a.id, a.inCriteria]), [['E2-2.AC1', true], ['E2-2.AC2', true]]);
  assert.equal(b.acs.find((a) => a.id === 'E2-2.AC1').text, 'Given a report, when export is clicked, then a CSV downloads: ```sh');
  assert.equal(b.details.get('E2-2').goal, 'deliver report export.');
});

test('loadInventory: D5 syntax, withdrawn and superseded states, flows with activities', () => {
  const dir = project();
  const inv = loadInventory(dir);
  assert.equal(inv.ids.get('G-1').state, 'active');
  assert.equal(inv.ids.get('G-2').state, 'withdrawn');
  assert.equal(inv.ids.get('R-3').state, 'withdrawn');
  assert.equal(inv.ids.get('NFR-1').source, 'prd');
  assert.equal(inv.ids.get('BR-1').source, 'discovery');
  assert.deepEqual(inv.ids.get('AD-3'), { source: 'architecture', state: 'superseded', successor: 'AD-5' });
  assert.equal(inv.ids.get('AD-4').state, 'withdrawn');
  assert.equal(inv.ids.get('FL-1.A2').state, 'active');
  assert.deepEqual(inv.flows.map((f) => [f.id, f.critical, f.activities.length]), [['FL-1', true, 3], ['FL-2', false, 1]]);
  assert.equal(inv.flows[0].activities[1].name, 'Place order');
});

test('loadSystem: null when absent, parsed when present, throws on a parse error', () => {
  assert.equal(loadSystem(project({ system: null })), null);
  assert.equal(loadSystem(project()).nodes.length, 11);
  assert.throws(() => loadSystem(project({ system: 'nodes:\n  - id: a\n      name: bad\n' })), /system\.yaml: yaml: unexpected indent/);
});

// ---------------------------------------------------------------------------------------------
// (1) clean fixture · (2) error classes
// ---------------------------------------------------------------------------------------------

test('(1) clean fixture → no errors', () => {
  const res = check(project());
  assert.deepEqual(res.errors, []);
});

const ERROR_CASES = [
  ['duplicate Epic id', { epics: ['| E0 | Foundation | a | b | 12 | — | — |', '| E0 | Again | a | b | 0 | — | — |', '| E1 | Ordering | a | b | 16 | E0 | — |', '| E2 | Reporting | a | b | 12 | E1 | — |'] }, /duplicate Epic id E0/],
  ['duplicate Task id', { rows: [...TASK_ROWS, '| E2-2 | E2 | Dup | story | M | 4 | — | MUST | — | FL-2.A1 | TODO | — | — |'] }, /duplicate Task id E2-2/],
  ['Task epic not in Epic map', { rows: withRow('E2-2', '| E2-2 | E9 | Report export | story | M | 4 | E0-1 | MUST | — | FL-2.A1 | TODO | — | — |') }, /Task E2-2: Epic E9 not in Epic map/],
  ['unknown dependency', { rows: withRow('E2-2', '| E2-2 | E2 | Report export | story | M | 4 | E7-7 | MUST | — | FL-2.A1 | TODO | — | — |') }, /Task E2-2: unknown dependency E7-7/],
  ['Size outside M/H/XH', { rows: withRow('E2-2', '| E2-2 | E2 | Report export | story | S | 4 | E0-1 | MUST | — | FL-2.A1 | TODO | — | — |') }, /Task E2-2: Size S not in M\/H\/XH/],
  ['Pts ≠ size points', { rows: withRow('E2-2', '| E2-2 | E2 | Report export | story | M | 5 | E0-1 | MUST | — | FL-2.A1 | TODO | — | — |') }, /Task E2-2: Pts 5 ≠ 4 for Size M/],
  ['Epic Pts ≠ sum of Tasks', { epics: ['| E0 | Foundation | a | b | 12 | — | — |', '| E1 | Ordering | a | b | 16 | E0 | — |', '| E2 | Reporting | a | b | 8 | E1 | — |'] }, /Epic E2: Pts 8 ≠ 12/],
  ['Task without AC under Detail: full', { acs: ACS.replace(/### E2-2 — Report export\n- \*\*E2-2\.AC1\*\*[^\n]*/, '') }, /^Task E2-2: no acceptance criterion \(expected - \*\*E2-2\.AC1\*\* — … in \.agents\/backlog\/E2-reporting\.md, or an approved spec in Ref\)$/],
  ['AC under the wrong Task heading', { acs: ACS.replace('- **E2-2.AC1**', '- **E2-1.AC2**') }, /^AC E2-1\.AC2 defined under ## E2-2 — expected ## E2-1 \(E2-reporting\.md\)$/],
  ['AC in the wrong Epic file', { extra: { E1: '- **E2-2.AC2** — Given x When y Then z' } }, /^AC E2-2\.AC2 defined under ## E1-3 — expected ## E2-2 \(E1-ordering\.md\)$/],
  ['AC outside a Task\'s ### Acceptance criteria', { extra: { E2: '### Notes\n- **E2-2.AC2** — Given x When y Then z' } }, /^E2-2\.AC2 defined outside a Task's ### Acceptance criteria \(E2-reporting\.md line \d+\)$/],
  ['duplicate AC definition id', { acs: ACS.replace('- **E1-2.AC2**', '- **E1-2.AC1**') }, /^duplicate AC definition E1-2\.AC1 \(E1-ordering\.md line \d+\)/],
  ['malformed AC id', { acs: ACS.replace('- **E2-2.AC1**', '- **E2-2.ACa**') }, /malformed AC id E2-2\.ACa/],
  ['AC for a Task not in the table', { extra: { E2: '## E2-9 — Ghost\n### Acceptance criteria\n- **E2-9.AC1** — Given x When y Then z' } }, /^AC E2-9\.AC1: Task E2-9 not in Task table$/],
  ['Task heading not in the Task table', { extra: { E2: '## E2-9 — Ghost\n**Summary:** gone' } }, /^E2-reporting\.md: Task E2-9 not in the Task table$/],
  ['Task heading in the wrong Epic file', { drop: ['E2-2'], extra: { E1: '## E2-2 — Report export\n**Summary:** x\n### Acceptance criteria\n- **E2-2.AC1** — Given x When y Then z' } }, /^E1-ordering\.md: Task E2-2 belongs to Epic E2$/],
  ['live Task without a heading', { drop: ['E2-2'] }, /^Task E2-2: no `## E2-2 — …` block in the Epic file of E2 \(\.agents\/backlog\/E2-reporting\.md\)$/],
  ['live Task of an Epic without a file', { files: (md) => epicFilesFor(md).filter((f) => !f.name.startsWith('E2-')) }, /^Task E2-1: no `## E2-1 — …` block in the Epic file of E2 \(\.agents\/backlog\/E2-reporting\.md\)$/],
  ['two Epic files for one Epic', { extraFiles: [{ name: 'E2-other.md', text: '# E2 — Other\n' }] }, /^Epic E2: two Epic files \(E2-other\.md, E2-reporting\.md\)$/],
  ['an Epic file for an Epic not in the map', { extraFiles: [{ name: 'E7-legacy.md', text: '# E7 — Legacy\n' }] }, /^Epic file E7-legacy\.md: Epic E7 not in the Epic map$/],
  ['an Epic file whose first line is not # E<n> — …', { files: (md) => epicFilesFor(md).map((f) => (f.name.startsWith('E2-') ? { ...f, text: f.text.replace('# E2 — Reporting', 'Reporting notes') } : f)) }, /^Epic file E2-reporting\.md: first line must be `# E2 — <title>`$/],
  ['an Epic file headed by another Epic', { files: (md) => epicFilesFor(md).map((f) => (f.name.startsWith('E2-') ? { ...f, text: f.text.replace('# E2 — Reporting', '# E3 — Reporting') } : f)) }, /^Epic file E2-reporting\.md: first line must be `# E2 — <title>`$/],
  ['a stray ## heading inside an Epic file', { extra: { E2: '## Notes' } }, /^Epic file E2-reporting\.md line \d+: unexpected heading `## Notes`/],
  ['a duplicate Task heading in one Epic file', { extra: { E2: '## E2-2 — Report export again\n**Summary:** x' } }, /^Epic file E2-reporting\.md: duplicate Task heading E2-2 \(line \d+\)$/],
  ['**Detail:** missing', { detail: null }, /^backlog header: \*\*Detail:\*\* must be `structure` or `full`$/],
  ['**Detail:** partial', { detail: 'partial' }, /^backlog header: \*\*Detail:\*\* must be `structure` or `full`$/],
  ['unknown Node', { rows: withRow('E2-2', '| E2-2 | E2 | Report export | story | M | 4 | E0-1 | MUST | exports | FL-2.A1 | TODO | — | — |') }, /Task E2-2: unknown Node exports/],
  ['unknown trace id', { rows: withRow('E2-2', '| E2-2 | E2 | Report export | story | M | 4 | E0-1 | MUST | — | FL-2.A1, R-99 | TODO | — | — |') }, /Task E2-2: unknown trace R-99/],
  ['active R- with no Task tracing it', { rows: withRow('E1-1', '| E1-1 | E1 | Sign in | story | M | 4 | E0-2 | MUST | authn | FL-1.A1 | TODO | — | — |') }, /^R-1: no Task and no outside row traces it/],
  ['critical backbone activity without a CORE / MUST Task', { rows: withRow('E1-3', '| E1-3 | E1 | Confirmation email (withdrawn) | story | M | 4 | E1-2 | COULD | email | FL-1.A3, G-1 | DONE | — | — |') }, /FL-1\.A3 \(critical flow FL-1\): no CORE or MUST Task traces it/],
  ['CORE Task depending on a MUST Task', { rows: withRow('E0-2', '| E0-2 | E0 | Auth skeleton | tech | M | 4 | E1-1 | CORE | authn | AD-2, NFR-1 | TODO | — | — |') }, /Task E0-2: CORE Task depends on E1-1 \(MUST\) — CORE cannot wait on later work/],
  ['Type outside story/tech', { rows: withRow('E2-2', '| E2-2 | E2 | Report export | bug | M | 4 | E0-1 | MUST | — | FL-2.A1 | TODO | — | — |') }, /Task E2-2: Type bug not in story\/tech/],
  ['Scope outside CORE/MUST', { rows: withRow('E2-2', '| E2-2 | E2 | Report export | story | M | 4 | E0-1 | MVP | — | FL-2.A1 | TODO | — | — |') }, /Task E2-2: Scope MVP must be CORE or MUST/],
  ['outside row: Needed by not a Task', { outside: ['| X-1 | DevOps | Deployment pipeline | E9-9 | — | — | — |'] }, /^outside X-1: Needed by E9-9 is not a Task$/],
  ['outside row: Starts after not a Task', { outside: ['| X-1 | QA | Regression run | — | E9-9 | — | — |'] }, /^outside X-1: Starts after E9-9 is not a Task$/],
  ['outside row: Starts after a Task that is in Needed by', { outside: ['| X-1 | QA | Regression run | E1-2 | E1-2 | — | — |'] }, /^outside rows: wait cycle E1-2 → X-1 → E1-2 — an item and the Tasks around it wait for each other$/],
  ['outside row: Starts after a Task that depends on a Needed by Task', { outside: ['| X-1 | QA | Regression run | E0-1 | E1-3 | — | — |'] }, /^outside rows: wait cycle E0-1 → X-1 → E1-3 → E1-2 → E0-1 — an item and the Tasks around it wait for each other$/],
  ['outside rows: two rows that wait for each other through Tasks', { outside: ['| X-1 | QA | Regression run | E2-2 | E2-1 | — | — |', '| X-2 | QA | Test data | E2-1 | E2-2 | — | — |'] }, /^outside rows: wait cycle E2-1 → X-2 → E2-2 → X-1 → E2-1 — an item and the Tasks around it wait for each other$/],
  ['outside row: unknown trace', { outside: ['| X-1 | DevOps | Deployment pipeline | E0-1 | — | R-99 | — |'] }, /^outside X-1: unknown trace R-99$/],
  ['outside row: withdrawn trace', { outside: ['| X-1 | DevOps | Deployment pipeline | E0-1 | — | R-3 | — |'] }, /^outside X-1: traces withdrawn R-3$/],
  ['outside row: duplicate id', { outside: ['| X-1 | DevOps | Deployment pipeline | E0-1 | — | — | — |', '| X-1 | QA | Test plan | E1-2 | — | — | — |'] }, /^duplicate outside id X-1$/],
  ['outside row: malformed id', { outside: ['| OPS-1 | DevOps | Deployment pipeline | E0-1 | — | — | — |'] }, /^outside OPS-1: id must match X-<n>$/],
  ['outside row: blank id on a filled row', { outside: ['| | DevOps | Deployment pipeline | E0-1 | — | — | — |'] }, /^outside row \(line \d+\): id must match X-<n>$/],
  ['outside section: renamed Needed by column', { outsideHeader: OUTSIDE_HEADER.replace('| Needed by |', '| Blocks |') }, /^Outside the dev backlog table \(line \d+\): missing column\(s\) `Needed by`/],
  ['outside section: heading with no table', { outside: [], outsideHeader: '- ask the platform team' }, /^Outside the dev backlog table not found/],
];

for (const [name, mutation, re] of ERROR_CASES) {
  test(`(2) error: ${name}`, () => {
    const res = check(shop(mutation));
    assert.ok(hasError(res, re), `expected ${re} in:\n${res.errors.join('\n')}`);
  });
}

test('(3) traces to a withdrawn id and to a superseded AD name the state / successor', () => {
  const rows = withRow('E2-2', '| E2-2 | E2 | Report export | story | M | 4 | E0-1 | MUST | — | FL-2.A1, R-3, AD-3 | TODO | — | — |');
  const res = check(project({ backlog: backlogMd({ rows }) }));
  assert.ok(hasError(res, /Task E2-2: traces withdrawn R-3/), res.errors.join('\n'));
  assert.ok(hasError(res, /Task E2-2: traces AD-3, superseded by AD-5 — trace AD-5 instead/), res.errors.join('\n'));
});

// --- scope register (ws-01)

const REGISTER_PRD = PRD.replace('# PRD — Shop\n', `# PRD — Shop
**Baseline:** v1.0 (2026-11-01) · **Approved by:** proposed · **Current:** v1.1 (2026-11-04)
`).replace('- **R-3** — (withdrawn) old export requirement', `- **R-3** — (withdrawn) old export requirement
- **R-4** — (superseded by R-5 per D-1) WHEN a user exports, the system shall send a PDF. Traces: G-1 · Added: v1.0
- **R-5** — WHEN a user exports, the system shall download a CSV. Traces: G-1 · Added: v1.1
- **R-6** — (withdrawn per D-1) WHEN a user filters, the system shall keep the filter. Traces: G-1 · Added: v1.0
- **R-7** — WHEN a user searches, the system shall rank results. Traces: G-1 · Source: scope.csv:R7 · Quote: "keep (superseded by R-9 per D-1) and (withdrawn) wording" · Added: v1.0`) + `
| ID | ISO 25010 characteristic | Requirement | Target | Measured by | Source | Added | Status |
|---|---|---|---|---|---|---|---|
| NFR-2 | Reliability | the audit view renders the literal label (withdrawn) | 99.9% | uptime probe | conversation | v1.1 | active |
| NFR-3 | Reliability | old uptime | 99% | uptime probe | conversation | v1.0 | superseded by NFR-2 per D-1 |

## Change log

### D-1 — 2026-11-04 — Export reworded
**Kind:** scope
`;

const registerRows = (e22Traces, { e21 = 'FL-2.A1, BR-1, R-5, R-7, NFR-2' } = {}) => withRow('E2-2', `| E2-2 | E2 | Report export | story | M | 4 | E0-1 | MUST | — | ${e22Traces} | TODO | — | — |`)
  .map((r) => (r.startsWith('| E2-1 |') ? `| E2-1 | E2 | Report view | story | H | 8 | E1-2 | MUST | reporting | ${e21} | TODO | — | — |` : r));
const checkRegister = (rows, { prd = REGISTER_PRD, header } = {}) => check(project({ prd, backlog: backlogMd({ rows, header }) }));

test('scope register: states from anchored markers and Status cells, D-n ids, Current version', () => {
  const inv = loadInventory(project({ prd: REGISTER_PRD }));
  assert.deepEqual(inv.ids.get('R-4'), { source: 'prd', state: 'superseded', successor: 'R-5', decision: 'D-1' });
  assert.equal(inv.ids.get('R-6').state, 'withdrawn');
  assert.equal(inv.ids.get('R-7').state, 'active', 'marker text inside Quote: is content, not state');
  assert.equal(inv.ids.get('NFR-2').state, 'active', 'an explicit Status wins over (withdrawn) in another cell');
  assert.deepEqual(inv.ids.get('NFR-3'), { source: 'prd', state: 'superseded', successor: 'NFR-2', decision: 'D-1' });
  assert.equal(inv.ids.get('D-1').state, 'active');
  assert.equal(inv.ids.get('R-3').state, 'withdrawn', 'legacy bare (withdrawn) still works');
  assert.equal(inv.scopeRev, 'v1.1');
  assert.deepEqual(inv.problems, []);
});

test('scope register: a superseded requirement trace warns; withdrawn errors; superseded AD still errors', () => {
  const res = checkRegister(registerRows('FL-2.A1, R-4, D-1'));
  assert.ok(res.warnings.some((w) => /^Task E2-2 traces R-4 \(superseded by R-5 per D-1\) — protected history or stale trace\?$/.test(w)), res.warnings.join('\n'));
  assert.ok(!hasError(res, /R-4/), res.errors.join('\n'));
  assert.ok(!hasError(res, /unknown trace D-1/), res.errors.join('\n'));
  assert.deepEqual(res.errors, []);
  const wd = checkRegister(registerRows('FL-2.A1, R-6, AD-3'));
  assert.ok(hasError(wd, /Task E2-2: traces withdrawn R-6/), wd.errors.join('\n'));
  assert.ok(hasError(wd, /Task E2-2: traces AD-3, superseded by AD-5 — trace AD-5 instead/), wd.errors.join('\n'));
});

test('scope register: coverage asks only for active ids — a quoted marker does not exempt R-7', () => {
  const res = checkRegister(registerRows('FL-2.A1', { e21: 'FL-2.A1, BR-1, R-5, NFR-2' }));
  assert.ok(hasError(res, /^R-7: no Task and no outside row traces it/), res.errors.join('\n'));
  assert.ok(!hasError(res, /^R-4: no Task/), res.errors.join('\n'));
  assert.ok(!hasError(res, /^NFR-3: no Task/), res.errors.join('\n'));
});

test('scope register: undefined and self successors are errors', () => {
  const prd = REGISTER_PRD.replace('### D-1', `- **R-8** — (superseded by R-99 per D-1) WHEN … Added: v1.0
- **R-9** — (superseded by R-9 per D-1) WHEN … Added: v1.0

### D-1`);
  const res = checkRegister(registerRows('FL-2.A1'), { prd });
  assert.ok(hasError(res, /^R-8: superseded by R-99, which is not defined$/), res.errors.join('\n'));
  assert.ok(hasError(res, /^R-9: superseded by itself$/), res.errors.join('\n'));
});

test('scope register: a malformed register Status is an error; an odd AD Status is not', () => {
  const typo = REGISTER_PRD.replace('superseded by NFR-2 per D-1 |', 'withdawn per D-1 |');
  assert.ok(hasError(checkRegister(registerRows('FL-2.A1'), { prd: typo }), /^NFR-3: malformed Status "withdawn per D-1"/));
  const junk = REGISTER_PRD.replace('superseded by NFR-2 per D-1 |', 'superseded by NFR-2oops |');
  assert.ok(hasError(checkRegister(registerRows('FL-2.A1'), { prd: junk }), /^NFR-3: malformed Status "superseded by NFR-2oops"/));
  const dir = project({ architecture: ARCHITECTURE.replace('| superseded by AD-5 |', '| retired |') });
  assert.deepEqual(loadInventory(dir).problems, []);
});

test('scope register: a legacy trailing (withdrawn) after a quote still withdraws; inside the quote it does not', () => {
  const discovery = DISCOVERY.replace('- **BR-1** — an order needs at least one line', '- **BR-1** — an order needs at least one line · Source: scope.csv:3 · Quote: "minimum one line" (withdrawn)\n- **BR-2** — keep · Quote: "this (withdrawn) word is quoted"');
  const inv = loadInventory(project({ discovery }));
  assert.equal(inv.ids.get('BR-1').state, 'withdrawn');
  assert.equal(inv.ids.get('BR-2').state, 'active');
});

test('scope register: Scope rev mismatch warns only when both sides carry a version', () => {
  const base = '**Date:** 2026-10-10 · **Source PRD:** `docs/PRD.md` · **Architecture:** `docs/architecture.md` · **Jira namespace:** `shop`';
  const rows = registerRows('FL-2.A1');
  const scopeWarn = (res) => res.warnings.filter((w) => /^backlog generated at scope/.test(w));
  assert.deepEqual(scopeWarn(checkRegister(rows, { header: `${base} · **Scope rev:** v1.0` })), ['backlog generated at scope v1.0, register is v1.1 — reconcile the backlog (/update-backlog)']);
  assert.deepEqual(scopeWarn(checkRegister(rows, { header: base })), []);
  assert.deepEqual(scopeWarn(check(project({ backlog: backlogMd({ header: `${base} · **Scope rev:** v1.0` }) }))), []);
});

// --- Relates / Chain (ws-02)

const WIDE_HEADER = TASK_HEADER.replace('| Depends on |', '| Depends on | Relates | Chain |').replace('|------------|', '|------------|---------|-------|');
const widen = (rows, cells = {}) => rows.map((r) => {
  const parts = r.split('|');
  const [rel, ch] = cells[parts[1].trim()] ?? ['—', '—'];
  parts.splice(8, 0, ` ${rel} `, ` ${ch} `);
  return parts.join('|');
});
const wide = (cells, rows = TASK_ROWS, extra = {}) => check(shop({ rows: widen(rows, cells), taskHeader: WIDE_HEADER, ...extra }));
const withdrawnE22 = withRow('E2-2', '| E2-2 | E2 | Report export (withdrawn) | story | M | 4 | E0-1 | COULD | — | FL-2.A1 | DONE | — | — |');

test('Relates/Chain: a table without the columns and one with both all — behave identically', () => {
  const narrow = backlogMd();
  const widened = backlogMd({ rows: widen(TASK_ROWS), taskHeader: WIDE_HEADER });
  const a = check(project({ backlog: narrow }));
  const b = check(project({ backlog: widened }));
  assert.deepEqual(b.errors, a.errors);
  assert.deepEqual(b.warnings, a.warnings);
  const flows = loadInventory(project()).flows;
  assert.equal(renderStoryMap(parseBacklog(widened).tasks, flows), renderStoryMap(parseBacklog(narrow).tasks, flows));
});

test('Relates: valid on one or both sides; self, unknown and Depends-on overlap are errors', () => {
  assert.deepEqual(wide({ 'E2-1': ['E2-2', '—'] }).errors, []);
  const both = wide({ 'E2-1': ['E2-2', '—'], 'E2-2': ['E2-1', '—'] });
  assert.deepEqual(both.errors, []);
  assert.ok(hasError(wide({ 'E2-1': ['E2-1', '—'] }), /^Task E2-1: Relates itself$/));
  assert.ok(hasError(wide({ 'E2-1': ['E9-9', '—'] }), /^Task E2-1: unknown Relates target E9-9$/));
  assert.ok(hasError(wide({ 'E1-3': ['E1-2', '—'] }), /^Tasks E1-2 and E1-3: both Depends on and Relates — one relation per pair$/));
  assert.ok(hasError(wide({ 'E1-2': ['E1-3', '—'] }), /^Tasks E1-2 and E1-3: both Depends on and Relates — one relation per pair$/));
});

test('Relates: a withdrawn endpoint warns exactly once however the pair is declared', () => {
  for (const cells of [{ 'E2-1': ['E2-2', '—'] }, { 'E2-2': ['E2-1', '—'] }, { 'E2-1': ['E2-2', '—'], 'E2-2': ['E2-1', '—'] }]) {
    const res = wide(cells, withdrawnE22);
    assert.deepEqual(res.warnings.filter((w) => /^Relates /.test(w)), ['Relates E2-1 ↔ E2-2: E2-2 is withdrawn'], JSON.stringify(cells));
  }
});

test('Chain: a linear chain is valid and ordered by Depends on', () => {
  const rows = withRow('E1-3', '| E1-3 | E1 | Confirmation email | story | M | 4 | E1-2 | MUST | orders | FL-1.A3, G-1 | TODO | — | — |');
  const reordered = [rows[0], rows[1], rows[2], rows[4], rows[3], rows[5], rows[6]];
  const res = wide({ 'E1-2': ['—', 'ord'], 'E1-3': ['—', 'ord'] }, reordered);
  assert.deepEqual(res.errors, []);
  const tasks = parseBacklog(backlogMd({ rows: widen(reordered, { 'E1-2': ['—', 'ord'], 'E1-3': ['—', 'ord'] }), taskHeader: WIDE_HEADER })).tasks;
  assert.deepEqual(chainPaths(tasks).get('ord').ids, ['E1-2', 'E1-3']);
});

test('Chain: spans of Epic or Node and non-linear paths are errors; malformed token is an error', () => {
  assert.ok(hasError(wide({ 'E1-3': ['—', 'x'], 'E2-1': ['—', 'x'] }), /^chain x: members span Epics E1, E2/));
  assert.ok(hasError(wide({ 'E1-2': ['—', 'x'], 'E1-3': ['—', 'x'] }), /^chain x: members span Nodes orders, email/));
  const twoHeads = withRow('E1-3', '| E1-3 | E1 | Confirmation email | story | M | 4 | E0-1 | MUST | orders | FL-1.A3, G-1 | TODO | — | — |');
  assert.ok(hasError(wide({ 'E1-2': ['—', 'x'], 'E1-3': ['—', 'x'] }, twoHeads), /^chain x: not one linear Depends on path \(2 heads\)/));
  assert.ok(hasError(wide({ 'E2-1': ['—', 'Ord_1'] }), /^Task E2-1: Chain Ord_1 must be a kebab token$/));
});

test('Chain: one head with a fork, a member with two inner deps and an unreachable member are each non-linear', () => {
  const row = (id, deps) => ({ id, epic: 'E9', node: 'n', deps, chain: 'c', withdrawn: false });
  const fork = chainPaths([row('E9-1', []), row('E9-2', ['E9-1']), row('E9-3', ['E9-1'])]).get('c');
  assert.match(fork.problems.join(';'), /not one linear Depends on path \(.*E9-1 is depended on by more than one member/);
  const join = chainPaths([row('E9-1', []), row('E9-2', ['E9-1']), row('E9-3', ['E9-1', 'E9-2'])]).get('c');
  assert.match(join.problems.join(';'), /E9-3 depends on more than one member/);
  const cut = chainPaths([row('E9-1', []), row('E9-2', ['E9-1']), row('E9-3', ['E9-4']), row('E9-4', ['E9-3'])]).get('c');
  assert.match(cut.problems.join(';'), /not one linear Depends on path \(path reaches 2 of 4 members\)/);
  assert.deepEqual(chainPaths([row('E9-1', []), row('E9-2', ['E9-1'])]).get('c').problems, []);
});

test('--chains prints the Depends-on order as JSON, whatever the table order', () => {
  const rows = withRow('E1-3', '| E1-3 | E1 | Confirmation email | story | M | 4 | E1-2 | MUST | orders | FL-1.A3, G-1 | TODO | — | — |');
  const reordered = [rows[0], rows[1], rows[2], rows[4], rows[3], rows[5], rows[6]];
  const dir = project({ backlog: backlogMd({ rows: widen(reordered, { 'E1-2': ['—', 'ord'], 'E1-3': ['—', 'ord'] }), taskHeader: WIDE_HEADER }) });
  const r = run(dir, '--chains');
  assert.equal(r.code, 0, r.out);
  assert.deepEqual(JSON.parse(r.out).chains.ord.ids, ['E1-2', 'E1-3']);
});

test('Chain: single member, long chains and withdrawn members warn; the path keeps a withdrawn member', () => {
  assert.ok(wide({ 'E2-1': ['—', 'solo'] }).warnings.includes('chain solo: single member'));
  const five = ['| E3-1 | E3 | S1 | tech | M | 4 | E0-1 | MUST | reporting | FL-2.A1 | TODO | — | — |', '| E3-2 | E3 | S2 | tech | M | 4 | E3-1 | MUST | reporting | FL-2.A1 | TODO | — | — |',
    '| E3-3 | E3 | S3 | tech | M | 4 | E3-2 | MUST | reporting | FL-2.A1 | TODO | — | — |', '| E3-4 | E3 | S4 | tech | M | 4 | E3-3 | MUST | reporting | FL-2.A1 | TODO | — | — |',
    '| E3-5 | E3 | S5 | tech | M | 4 | E3-4 | MUST | reporting | FL-2.A1 | TODO | — | — |'];
  const epics = ['| E0 | Foundation | a | b | 12 | — | — |', '| E1 | Ordering | a | b | 16 | E0 | — |', '| E2 | Reporting | a | b | 12 | E1 | — |', '| E3 | Steps | a | b | 20 | E0 | — |'];
  const cells = Object.fromEntries(['E3-1', 'E3-2', 'E3-3', 'E3-4', 'E3-5'].map((id) => [id, ['—', 'line']]));
  const acs = `${ACS}\n\n${['E3-1', 'E3-2', 'E3-3', 'E3-4', 'E3-5'].map((id) => `### ${id} — step\n- **${id}.AC1** — Given x When y Then z`).join('\n\n')}`;
  const res = wide(cells, [...TASK_ROWS, ...five], { epics, acs });
  assert.deepEqual(res.errors, []);
  assert.ok(res.warnings.includes('chain line: 5 members — consider one Task or a split'), res.warnings.join('\n'));
  const mid = five.map((r) => (r.startsWith('| E3-3 |') ? r.replace('| S3 |', '| S3 (withdrawn) |').replace('| TODO |', '| DONE |') : r));
  const tasks = parseBacklog(backlogMd({ rows: widen([...TASK_ROWS, ...mid], cells), taskHeader: WIDE_HEADER, epics })).tasks;
  assert.ok(wide(cells, [...TASK_ROWS, ...mid], { epics, acs }).warnings.includes('chain line: broken by withdrawal of E3-3'));
  assert.deepEqual(chainPaths(tasks).get('line').ids, ['E3-1', 'E3-2', 'E3-3', 'E3-4', 'E3-5']);
});

// --- writer helpers (ws-05)

const specFor = (status, acs) => `# Design: x\n\n**Date:** 2026-11-01\n**Status:** ${status}\n\n## Acceptance Criteria\n\n${acs}\n\n## Out of Scope\n- **E1-2.AC9** — not a criterion (outside the section)\n`;
const withSpec = (status, file = '.agents/specs/2026-11-02-place-order.md', acs = '- **E1-2.AC1** — Given a cart, When placed, Then confirmed.\n- **E1-2.AC2** — (withdrawn) superseded by E1-2.AC4\n- **E1-2.AC4** — Given an empty cart, When placed, Then rejected with a reason.', epic = {}) => {
  const rows = withRow('E1-2', `| E1-2 | E1 | Place order | story | H | 8 | E0-1 | MUST | orders | R-2, FL-1.A2, AD-5 | WIP | — | ${file} |`);
  const dir = shop({ rows, ...epic });
  fs.mkdirSync(path.join(dir, '.agents', 'specs'), { recursive: true });
  fs.writeFileSync(path.join(dir, file), specFor(status, acs));
  return dir;
};
const runJson = (dir, ...flags) => { const r = run(dir, ...flags); assert.equal(r.code, 0, r.out); return JSON.parse(r.out); };

test('--next-ids: an approved spec in Ref owns the current AC; nextAc spans every definition', () => {
  const out = runJson(withSpec('Approved'), '--next-ids');
  const t = out.tasks['E1-2'];
  assert.equal(t.source, '.agents/specs/2026-11-02-place-order.md');
  assert.deepEqual(t.current.map((a) => a.id), ['E1-2.AC1', 'E1-2.AC2', 'E1-2.AC4']);
  assert.equal(t.current[1].withdrawn, true);
  assert.equal(t.nextAc, 'E1-2.AC5', 'AC9 outside the section does not count');
  assert.deepEqual(out.next, { G: 'G-3', R: 'R-4', NFR: 'NFR-2', D: 'D-1', epic: 'E3' });
  assert.equal(out.taskNext.E1, 'E1-4');
});

test('--next-ids: a Draft spec does not own the current AC, but its ids still count for nextAc', () => {
  const t = runJson(withSpec('Draft'), '--next-ids').tasks['E1-2'];
  assert.equal(t.source, '.agents/backlog/E1-ordering.md');
  assert.deepEqual(t.current.map((a) => a.id), ['E1-2.AC1', 'E1-2.AC2']);
  assert.equal(t.nextAc, 'E1-2.AC5');
});

test('--next-ids: Task ids filter the output, unknown ids exit 2, continuation lines stay in the text', () => {
  const dir = withSpec('Approved', '.agents/specs/2026-11-02-place-order.md', '- **E1-2.AC1** — Given a cart,\n  When placed, Then confirmed.\n- **E1-2.AC4** — Given an empty cart, When placed, Then rejected.');
  const out = runJson(dir, '--next-ids', 'E1-2');
  assert.deepEqual(Object.keys(out.tasks), ['E1-2']);
  assert.equal(out.tasks['E1-2'].current[0].text, 'Given a cart, When placed, Then confirmed.');
  assert.equal(run(dir, '--next-ids', 'E9-9').code, 2);
  assert.equal(run(dir, 'E1-2').code, 2, 'positionals without --next-ids stay a usage error');
});

test('--candidate rejects a legacy backlog', () => {
  const dir = project();
  const cand = writeCandidate(dir, LEGACY_BACKLOG, []);
  assert.equal(run(dir, '--candidate', cand).code, 1);
});

test('--impact: tracing Tasks with protection reasons, transitive dependents, scopes and goals', () => {
  const dir = withSpec('Approved');
  const { impact } = runJson(dir, '--impact', 'R-2,E0-1');
  const r2 = impact.find((x) => x.id === 'R-2');
  assert.deepEqual(r2.goals, ['G-1']);
  assert.deepEqual(r2.tasks.map((t) => [t.id, t.protected]), [['E1-2', ['status WIP', 'ref']]]);
  assert.deepEqual(r2.dependents.map((d) => d.id), ['E1-3', 'E2-1']);
  assert.deepEqual(r2.epics.map((e) => e.id), ['E1', 'E2'], 'Epics over Tasks and dependents');
  assert.deepEqual(r2.scopes, ['MUST']);
  assert.equal(r2.tasks[0].scope, 'MUST');
  assert.deepEqual(r2.outside, []);
  assert.deepEqual(r2.epics[0], { id: 'E1' });
  const e01 = impact.find((x) => x.id === 'E0-1');
  assert.ok(e01.dependents.some((d) => d.id === 'E2-2') && e01.dependents.some((d) => d.id === 'E1-3'));
});

test('--candidate: validates a set outside the repo and rejects missing markers; the repo is never touched', () => {
  const dir = project();
  const repoEpic = readBacklogFiles(path.join(dir, '.agents', 'backlog.md')).epicFiles;
  const cand = writeCandidate(dir, backlogMd());
  assert.equal(run(dir, '--candidate', cand).code, 0);
  fs.writeFileSync(path.join(cand, 'backlog.md'), backlogMd({ markers: false }));
  const r = run(dir, '--candidate', cand);
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, /candidate: .*markers? missing/);
  fs.writeFileSync(path.join(cand, 'backlog.md'), backlogMd({ rows: withRow('E2-2', '| E2-2 | E2 | Report export | story | M | 4 | E7-7 | MUST | — | FL-2.A1 | TODO | — | — |') }));
  assert.match(run(dir, '--candidate', cand).out, /unknown dependency E7-7/);
  assert.equal(fs.readFileSync(path.join(dir, '.agents', 'backlog.md'), 'utf8'), backlogMd(), 'the repo backlog is never touched');
  assert.deepEqual(readBacklogFiles(path.join(dir, '.agents', 'backlog.md')).epicFiles, repoEpic, 'nor its Epic files');
});

test('--candidate reads <dir>/backlog/E*.md: an error in a candidate Epic file exits 1, the repo files stay valid', () => {
  const dir = project();
  const cand = writeCandidate(dir, backlogMd(), epicFiles({ drop: ['E2-2'] }));
  const r = run(dir, '--candidate', cand);
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, /error: Task E2-2: no `## E2-2 — …` block in the Epic file of E2/);
  assert.equal(run(dir).code, 0, 'the repo set is unaffected');
  const noEpicDir = writeCandidate(project(), backlogMd(), []);
  assert.match(run(path.dirname(path.dirname(noEpicDir)), '--candidate', noEpicDir).out, /Task E0-1: no `## E0-1 — …` block/, 'a candidate never falls back to the repo Epic files');
});

test('--candidate <dir> --write renders the candidate\'s own files; the repo files stay byte-identical', () => {
  const dir = project();
  const repoMd = fs.readFileSync(path.join(dir, '.agents', 'backlog.md'), 'utf8');
  const repoEpic = readBacklogFiles(path.join(dir, '.agents', 'backlog.md')).epicFiles;
  const cand = writeCandidate(dir, backlogMd());
  const r = run(dir, '--candidate', cand, '--write');
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /note: wrote the story map into \.agents\/\.pending-update\/backlog\.md and the meta lines of 3 Epic file\(s\)/);
  assert.match(fs.readFileSync(path.join(cand, 'backlog.md'), 'utf8'), /<!-- storymap:begin -->\n### FL-1 — Place order \(critical\)/);
  assert.match(fs.readFileSync(path.join(cand, 'backlog', 'E1-ordering.md'), 'utf8'), /^## E1-1 — Sign in\n> Size M \(4\) · Scope MUST · Depends on E0-2 · Traces R-1, FL-1\.A1\n\*\*Summary:\*\*/m);
  assert.equal(fs.readFileSync(path.join(dir, '.agents', 'backlog.md'), 'utf8'), repoMd);
  assert.deepEqual(readBacklogFiles(path.join(dir, '.agents', 'backlog.md')).epicFiles, repoEpic);
  const again = run(dir, '--candidate', cand, '--write');
  assert.match(again.out, /meta lines of 0 Epic file\(s\) \(unchanged\)/);
  const bad = writeCandidate(project(), backlogMd(), epicFiles({ drop: ['E2-2'] }));
  const before = fs.readFileSync(path.join(bad, 'backlog', 'E1-ordering.md'), 'utf8');
  const skipped = run(path.dirname(path.dirname(bad)), '--candidate', bad, '--write');
  assert.equal(skipped.code, 1);
  assert.match(skipped.out, /--write skipped/);
  assert.equal(fs.readFileSync(path.join(bad, 'backlog', 'E1-ordering.md'), 'utf8'), before);
});

test('(4) dependency cycle E1-1 → E1-2 → E1-1 is named', () => {
  const rows = withRow('E1-1', '| E1-1 | E1 | Sign in | story | M | 4 | E0-2, E1-2 | MUST | authn | R-1, FL-1.A1 | TODO | — | — |')
    .map((r) => (r.startsWith('| E1-2 |') ? '| E1-2 | E1 | Place order | story | H | 8 | E1-1 | MUST | orders | R-2, FL-1.A2, AD-5 | TODO | — | — |' : r));
  const res = check(project({ backlog: backlogMd({ rows }) }));
  assert.ok(hasError(res, /dependency cycle: E1-[12] → E1-[12] → E1-[12]/), res.errors.join('\n'));
});

test('(4a) a renamed `Depends on` header is a missing-column error, not an empty dependency list — the cycle cannot slip through', () => {
  const rows = withRow('E1-1', '| E1-1 | E1 | Sign in | story | M | 4 | E0-2, E1-2 | MUST | authn | R-1, FL-1.A1 | TODO | — | — |')
    .map((r) => (r.startsWith('| E1-2 |') ? '| E1-2 | E1 | Place order | story | H | 8 | E1-1 | MUST | orders | R-2, FL-1.A2, AD-5 | TODO | — | — |' : r));
  const renamed = backlogMd({ rows }).replace('| ID | Epic | Task | Type | Size | Pts | Depends on |', '| ID | Epic | Task | Type | Size | Pts | Deps |');
  const dir = project({ backlog: renamed });
  const r = run(dir, '--write');
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, /Task table \(line \d+\): missing column\(s\) `Depends on`/);
  assert.match(r.out, /backlog-check: 1 error\(s\), 0 warning\(s\)/, 'the missing column stands alone — no cascade from the dropped table');
  assert.doesNotMatch(r.out, /note: wrote/);
  assert.equal(fs.readFileSync(path.join(dir, '.agents', 'backlog.md'), 'utf8'), renamed);
  const epicRenamed = backlogMd().replace('| Epic | Title | Outcome | Key assumption | Pts | Depends on | Jira |', '| Epic | Title | Outcome | Key assumption | Pts | Needs | Jira |');
  const epicRes = check(project({ backlog: epicRenamed }));
  assert.equal(epicRes.errors.length, 1, epicRes.errors.join('\n'));
  assert.match(epicRes.errors[0], /Epic map table \(line \d+\): missing column\(s\) `Depends on`/);
  assert.deepEqual(epicRes.warnings, []);
});

test('a withdrawn Task keeps its ids but covers nothing and leaves the story map', () => {
  const rows = withRow('E1-3', '| E1-3 | E1 | Confirmation email (withdrawn) | story | M | 4 | E1-2 | MUST | email | FL-1.A3, G-1, R-3 | DONE | — | — |');
  const res = check(project({ backlog: backlogMd({ rows }) }));
  assert.ok(hasError(res, /FL-1\.A3 \(critical flow FL-1\): no CORE or MUST Task traces it/), res.errors.join('\n'));
  assert.ok(!hasError(res, /traces withdrawn R-3/), res.errors.join('\n'));
  assert.ok(hasError(res, /Task E1-3: unknown trace/) === false);
  const { tasks } = parseBacklog(backlogMd({ rows }));
  assert.equal(renderStoryMap(tasks, loadInventory(project()).flows).split('\n')[5], '| MUST | E1-1 | E1-2 | — |');
});

test('an NFR row whose Requirement starts with N/A keeps its id but is not mandatory coverage', () => {
  const prd = PRD.replace(
    /## 6\. Non-functional[\s\S]*$/,
    '## 6. Non-functional requirements\n| ID | ISO 25010 characteristic | Requirement | Target | Measured by |\n|---|---|---|---|---|\n| NFR-1 | Performance efficiency | N/A — single-user CLI, no latency budget | — | — |\n| NFR-2 | Security | secrets never logged | 0 findings | gitleaks |\n',
  );
  const rows = withRow('E0-2', '| E0-2 | E0 | Auth skeleton | tech | M | 4 | E0-1 | CORE | authn | AD-2, NFR-2 | TODO | — | — |');
  const dir = project({ prd, backlog: backlogMd({ rows }) });
  assert.equal(loadInventory(dir).ids.get('NFR-1').state, 'n/a');
  const res = check(dir);
  assert.deepEqual(res.errors, []);
  const untraced = check(project({ prd, backlog: backlogMd({ rows: withRow('E0-2', '| E0-2 | E0 | Auth skeleton | tech | M | 4 | E0-1 | CORE | authn | AD-2 | TODO | — | — |') }) }));
  assert.ok(hasError(untraced, /^NFR-2: no Task and no outside row traces it/), untraced.errors.join('\n'));
  assert.ok(!hasError(untraced, /^NFR-1:/), untraced.errors.join('\n'));
});

test('a draft architecture (**Status:** draft) contributes no AD ids and the run warns', () => {
  const draft = ARCHITECTURE.replace('## Decisions', '**Status:** draft\n\n## Decisions');
  const dir = project({ architecture: draft });
  const inv = loadInventory(dir);
  assert.equal(inv.architectureDraft, true);
  assert.equal(inv.ids.has('AD-1'), false);
  assert.equal(inv.ids.get('R-1').state, 'active');
  const r = run(dir);
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, /warning: docs\/architecture\.md is draft — AD ids not loaded/);
  assert.match(r.out, /Task E0-1: unknown trace AD-1/);
  const reviewed = project({ architecture: ARCHITECTURE.replace('## Decisions', '**Status:** reviewed (critic: ship · codex: skipped — offline)\n\n## Decisions') });
  assert.equal(loadInventory(reviewed).architectureDraft, false);
  assert.equal(run(reviewed).code, 0);
});

test('an AC defined outside a Task\'s ### Acceptance criteria is an error and does not count for its Task', () => {
  const moved = shop({ acs: ACS.replace('### E2-2 — Report export\n- **E2-2.AC1** — Given a report, when export is clicked, then a CSV downloads.', ''), extra: { E2: '### Notes\n- **E2-2.AC1** — Given a report, when export is clicked, then a CSV downloads.' } });
  const res = check(moved);
  assert.ok(hasError(res, /^E2-2\.AC1 defined outside a Task's ### Acceptance criteria \(E2-reporting\.md line \d+\)/), res.errors.join('\n'));
  assert.ok(hasError(res, /Task E2-2: no acceptance criterion/), res.errors.join('\n'));
  const noHeading = check(shop({ acs: ACS.replace('### E0-1 — Project scaffold\n', '') }));
  assert.ok(hasError(noHeading, /^E0-1\.AC1 defined outside a Task's ### Acceptance criteria \(E0-foundation\.md line 3\)/), noHeading.errors.join('\n'));
  assert.ok(hasError(noHeading, /Task E0-1: no acceptance criterion/), noHeading.errors.join('\n'));
  const beforeCriteria = check(shop({ files: (md) => epicFilesFor(md).map((f) => ({ ...f, text: f.text.replace('### Acceptance criteria\n- **E1-1.AC1**', '- **E1-1.AC1**') })) }));
  assert.ok(hasError(beforeCriteria, /^E1-1\.AC1 defined outside a Task's ### Acceptance criteria/), beforeCriteria.errors.join('\n'));
});

test('(4b) two different criteria both defined as E1-2.AC1 → error and exit 1', () => {
  const dir = shop({ acs: ACS.replace('- **E1-2.AC2**', '- **E1-2.AC1**') });
  const { code, out } = run(dir);
  assert.equal(code, 1);
  assert.match(out, /duplicate AC definition E1-2\.AC1/);
});

// ---------------------------------------------------------------------------------------------
// (5) Scope · (6)(7) warnings · (8) story map
// ---------------------------------------------------------------------------------------------

test('(5) SCOPES is the fixed order and parseBacklog reads a scope per Task', () => {
  assert.deepEqual(SCOPES, ['CORE', 'MUST']);
  const b = parseBacklog(backlogMd());
  assert.equal(b.preScope, false);
  assert.deepEqual(b.tasks.map((t) => t.scope), ['CORE', 'CORE', 'MUST', 'MUST', 'MUST', 'MUST', 'MUST']);
  assert.equal('wave' in b.tasks[0] || 'slice' in b.tasks[0], false);
  assert.deepEqual(b.outside, [{ id: 'X-1', owner: 'DevOps', item: 'Deployment pipeline', neededBy: ['E0-1'], startsAfter: [], traces: [], line: b.outside[0].line }]);
  assert.deepEqual(parseBacklog(backlogMd({ outside: null })).outside, [], 'the section is optional');
  assert.deepEqual(check(project({ backlog: backlogMd({ outside: null }) })).errors, []);
});

test('(5) a header with both Scope and a leftover Wave is not pre-Scope', () => {
  const header = TASK_HEADER.replace('| Depends on | Scope |', '| Depends on | Wave | Scope |').replace('|------------|', '|------------|------|');
  const rows = TASK_ROWS.map((r) => { const p = r.split('|'); p.splice(8, 0, ' 1 '); return p.join('|'); });
  const b = parseBacklog(backlogMd({ rows, taskHeader: header }));
  assert.equal(b.preScope, false);
  assert.deepEqual(check(project({ backlog: backlogMd({ rows, taskHeader: header }) })).errors, []);
});

test('(5) a withdrawn dependency or dependent raises no Scope-order error', () => {
  const rows = withRow('E2-2', '| E2-2 | E2 | Report export (withdrawn) | story | M | 4 | E0-1 | COULD | — | FL-2.A1 | DONE | — | — |')
    .map((r) => (r.startsWith('| E2-1 |') ? '| E2-1 | E2 | Report view | story | H | 8 | E2-2 | MUST | reporting | FL-2.A1, BR-1 | TODO | — | — |' : r));
  assert.ok(!hasError(check(project({ backlog: backlogMd({ rows }) })), /depends on E2-2/));
  const coreDep = withRow('E0-2', '| E0-2 | E0 | Auth skeleton (withdrawn) | tech | M | 4 | E1-2 | CORE | authn | AD-2, NFR-1 | DONE | — | — |');
  assert.ok(!hasError(check(project({ backlog: backlogMd({ rows: coreDep }) })), /CORE Task depends on/));
});

// --- COULD is retired (#525): CORE and MUST only; a withdrawn COULD row is history

const COULD_RETIRED = 'COULD is retired: E2-2 — run /update-backlog (started Tasks become MUST; it asks in or out per Epic for the rest)';
const couldRows = (title = 'Report export', status = 'TODO', scope = 'COULD') => withRow('E2-2', `| E2-2 | E2 | ${title} | story | M | 4 | E0-1 | ${scope} | — | FL-2.A1 | ${status} | — | — |`);

test('scope: a live COULD Task is refused with the retirement route', () => {
  const r = run(shop({ rows: couldRows() }));
  assert.equal(r.code, 1, r.out);
  assert.ok(r.out.includes(`error: ${COULD_RETIRED}`), r.out);
  assert.doesNotMatch(r.out, /Scope COULD must be/, 'one aggregated line, no per-Task scope error');
});

test('scope: a withdrawn COULD row is history, not an error', () => {
  const r = run(shop({ rows: couldRows('Report export (withdrawn)', 'DONE') }));
  assert.doesNotMatch(r.out, /error: .*COULD/, r.out);
});

test('scope: any other value must be CORE or MUST', () => {
  const r = run(shop({ rows: couldRows('Report export', 'TODO', 'WONT') }));
  assert.equal(r.code, 1, r.out);
  assert.ok(r.out.includes('error: Task E2-2: Scope WONT must be CORE or MUST'), r.out);
});

test('story map: CORE and MUST rows only', () => {
  const dir = project();
  const r = run(dir, '--write');
  assert.equal(r.code, 0, r.out);
  const map = readBacklogFiles(path.join(dir, '.agents', 'backlog.md')).md.split('<!-- storymap:begin -->')[1].split('<!-- storymap:end -->')[0];
  assert.match(map, /^\| CORE \|/m);
  assert.match(map, /^\| MUST \|/m);
  assert.doesNotMatch(map, /\| COULD \|/);
});

test('impact: Epics carry no cut line', () => {
  const { impact } = runJson(project(), '--impact', 'R-2');
  assert.ok(impact[0].epics.length > 0);
  for (const e of impact[0].epics) assert.deepEqual(Object.keys(e), ['id']);
});

test('queries still answer on a live COULD backlog', () => {
  const dir = shop({ rows: couldRows() });
  assert.ok(runJson(dir, '--next-ids', 'E2-2').tasks['E2-2']);
  assert.ok(runJson(dir, '--impact', 'E2-2').impact[0].tasks.length);
});

test('outside row: Starts after names the Tasks the item waits for; a later Task may need the item', () => {
  // The run starts after E1-2 and gates E2-1, which already depends on E1-2: no loop.
  const outside = ['| X-1 | QA | Regression run | E2-1 | E1-2, E0-2 | — | — |', '| X-2 | QA | Release sign-off | — | E1-3 | — | — |'];
  const md = backlogMd({ outside });
  assert.deepEqual(parseBacklog(md).outside.map((x) => [x.id, x.neededBy, x.startsAfter]), [['X-1', ['E2-1'], ['E1-2', 'E0-2']], ['X-2', [], ['E1-3']]]);
  assert.deepEqual(check(project({ backlog: md })).errors, []);
  // A withdrawn Task in either cell is a warning, and the wait graph does not run through it:
  // E1-3 depends on the withdrawn E1-2, so "needed by E0-1, starts after E1-3" is no loop.
  const withdrawnRows = withRow('E1-2', '| E1-2 | E1 | Place order (withdrawn) | story | H | 8 | E0-1 | MUST | orders | R-2, FL-1.A2, AD-5 | DONE | — | — |');
  const stale = check(project({ backlog: backlogMd({ rows: withdrawnRows, outside: ['| X-1 | QA | Regression run | E0-1, E1-2 | E1-3, E1-2 | R-2 | — |'] }) }));
  assert.equal(stale.errors.some((e) => /wait cycle/.test(e)), false, stale.errors.join('\n'));
  assert.ok(stale.warnings.includes('outside X-1: Needed by E1-2 is withdrawn — name the Task that replaces it, or drop the id'), stale.warnings.join('\n'));
  assert.ok(stale.warnings.includes('outside X-1: Starts after E1-2 is withdrawn — name the Task that replaces it, or drop the id'), stale.warnings.join('\n'));
  const renamed = check(project({ backlog: backlogMd({ outsideHeader: OUTSIDE_HEADER.replace('| Starts after |', '| After |') }) }));
  assert.ok(hasError(renamed, /^Outside the dev backlog table \(line \d+\): missing column\(s\) `Starts after`/), renamed.errors.join('\n'));
});

test('(6) coverage: a requirement traced only by an outside row passes and is reported as covered outside', () => {
  const rows = withRow('E1-1', '| E1-1 | E1 | Sign in | story | M | 4 | E0-2 | MUST | authn | FL-1.A1 | TODO | — | — |');
  const outside = ['| X-1 | DevOps | Session store provisioning | E1-1 | — | R-1 | — |'];
  const dir = project({ backlog: backlogMd({ rows, outside }) });
  const res = check(dir);
  assert.deepEqual(res.errors, []);
  assert.deepEqual(res.outsideCovered, ['R-1']);
  const r = run(dir);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /^covered outside the dev backlog: R-1$/m);
  const none = check(project({ backlog: backlogMd({ rows }) }));
  assert.ok(hasError(none, /^R-1: no Task and no outside row traces it$/), none.errors.join('\n'));
  assert.deepEqual(check(project()).outsideCovered, [], 'an id a Task traces is not counted as outside-only');
});

test('(6) a superseded requirement traced by an outside row is an error, not a warning', () => {
  const outside = ['| X-1 | DevOps | Export service | E2-2 | — | R-4 | — |'];
  const res = check(project({ prd: REGISTER_PRD, backlog: backlogMd({ rows: registerRows('FL-2.A1'), outside }) }));
  assert.ok(hasError(res, /^outside X-1: traces superseded R-4$/), res.errors.join('\n'));
});

test('(7) warnings: no CORE Task; a CORE Task nothing outside CORE depends on', () => {
  const noCore = TASK_ROWS.map((r) => r.replace('| CORE |', '| MUST |'));
  const a = check(project({ backlog: backlogMd({ rows: noCore }) }));
  assert.deepEqual(a.errors, []);
  assert.ok(a.warnings.includes(NO_CORE_WARNING), a.warnings.join('\n'));
  const idle = withRow('E1-1', '| E1-1 | E1 | Sign in | story | M | 4 | E0-1 | MUST | authn | R-1, FL-1.A1 | TODO | — | — |');
  const b = check(project({ backlog: backlogMd({ rows: idle }) }));
  assert.deepEqual(b.errors, []);
  assert.ok(b.warnings.includes('Task E0-2: CORE, but nothing outside CORE depends on it — candidate to leave CORE'), b.warnings.join('\n'));
  assert.ok(!b.warnings.some((w) => /Task E0-1: CORE, but/.test(w)));
  assert.ok(!check(project()).warnings.some((w) => /CORE/.test(w)), 'the base fixture is clean');
  const onlyCore = TASK_ROWS.map((r) => r.replace(/\| (MUST|COULD) \|/, '| CORE |'));
  assert.ok(!check(project({ backlog: backlogMd({ rows: onlyCore }) })).warnings.some((w) => /candidate to leave CORE/.test(w)), 'skipped without non-CORE Tasks');
});

test('--impact: outside rows join the impact of a requirement, and an X-n id is a target', () => {
  const rows = withRow('E1-1', '| E1-1 | E1 | Sign in | story | M | 4 | E0-2 | MUST | authn | FL-1.A1 | TODO | — | — |');
  const outside = ['| X-1 | DevOps | Session store provisioning | E1-2 | — | R-1 | — |'];
  const dir = project({ backlog: backlogMd({ rows, outside }) });
  const { impact } = runJson(dir, '--impact', 'R-1,X-1,R-99');
  const r1 = impact.find((x) => x.id === 'R-1');
  assert.deepEqual(r1.outside, [{ id: 'X-1', owner: 'DevOps', neededBy: ['E1-2'], startsAfter: [] }]);
  assert.deepEqual(r1.tasks.map((t) => t.id), ['E1-2']);
  assert.deepEqual(r1.dependents.map((t) => t.id), ['E1-3', 'E2-1']);
  const x1 = impact.find((x) => x.id === 'X-1');
  assert.deepEqual(x1.tasks.map((t) => t.id), ['E1-2']);
  assert.deepEqual(x1.dependents.map((t) => t.id), ['E1-3', 'E2-1']);
  assert.deepEqual(x1.scopes, ['MUST']);
  const none = impact.find((x) => x.id === 'R-99');
  assert.deepEqual([none.tasks, none.dependents, none.outside, none.scopes], [[], [], [], []]);
  const parsed = parseBacklog(backlogMd({ rows, outside }));
  assert.deepEqual(impactOf(['X-1'], parsed, '')[0].outside.map((x) => x.id), ['X-1']);
  // A Task id lists the rows that name it in either cell, so a split or a withdrawal shows them.
  const both = parseBacklog(backlogMd({ rows, outside: [...outside, '| X-2 | QA | Regression run | — | E1-2, E1-3 | — | — |'] }));
  assert.deepEqual(impactOf(['E1-2', 'E1-3', 'E2-2'], both, '').map((i) => i.outside.map((x) => x.id)), [['X-1', 'X-2'], ['X-2'], []]);
});

// --- qualities in the architecture (prd-contract.md §7)

const QUALITY_HEAD = '| ID | ISO 25010 characteristic | Requirement | Target | Measured by | Source | Added | Status |\n|---|---|---|---|---|---|---|---|';
const qualityRow = (id, req = 'orders survive a restart') => `| ${id} | Reliability | ${req} | 0 lost | restore drill | conversation | 2026-01-06 | active |`;
const DECISIONS = ARCHITECTURE.slice(ARCHITECTURE.indexOf('## Decisions'));
const qualArch = ({ status = 'reviewed', rows = [qualityRow('NFR-2'), qualityRow('NFR-3', 'N/A — no physical hazard')], before = '', map = ['NFR-1', 'NFR-2'], extra = '' } = {}) => `# Architecture — Shop

**Status:** ${status}

${extra}## Qualities

${before}${QUALITY_HEAD}
${rows.join('\n')}

${DECISIONS}
## NFR → decision map

| NFR | Decided by | Note |
|---|---|---|
${map.map((id) => `| \`${id}\` | \`AD-1\` | |`).join('\n')}
`;
const QUAL_ARCH = qualArch();
const collision = (id, prd) => `${id}: defined in both ${prd} and docs/architecture.md ## Qualities — one definition per NFR-n (prd-contract.md §7); the PRD row is read`;

test('inventory: a Qualities-section row defines an NFR-n; a map row, a discovery citation and a fenced example do not', () => {
  const inv = loadInventory(project({ architecture: QUAL_ARCH }));
  assert.equal(inv.ids.get('NFR-2').source, 'architecture');
  assert.equal(inv.ids.get('NFR-3').state, 'n/a');
  assert.deepEqual(inv.problems, []);
  const cited = loadInventory(project({ architecture: QUAL_ARCH, discovery: `${DISCOVERY}\n| ID | Note |\n|---|---|\n| NFR-2 | cited |\n` }));
  assert.equal(cited.ids.get('NFR-2').source, 'architecture', 'a discovery citation does not shadow the Qualities row');
  const fence = '```\n| ID | Requirement |\n|---|---|\n| NFR-2 | N/A — fenced example |\n| NFR-7 | example |\n```\n\n';
  const fenced = loadInventory(project({ architecture: qualArch({ before: fence }) }));
  assert.deepEqual([fenced.ids.get('NFR-2').source, fenced.ids.get('NFR-2').state], ['architecture', 'active']);
  assert.equal(fenced.ids.has('NFR-7'), false);
  const prdFence = loadInventory(project({ prd: `${PRD}\n\`\`\`\n| ID | Requirement |\n|---|---|\n| NFR-2 | fenced |\n\`\`\`\n`, architecture: QUAL_ARCH }));
  assert.equal(prdFence.ids.get('NFR-2').source, 'architecture');
  assert.ok(!prdFence.problems.some((p) => p.includes('defined in both')), prdFence.problems.join('\n'));
  const proposed = loadInventory(project({ architecture: QUAL_ARCH, discovery: `${DISCOVERY}\n| ID | Status |\n|---|---|\n| NFR-2 | proposed |\n` }));
  assert.equal(proposed.ids.get('NFR-2').source, 'architecture');
  assert.ok(!proposed.problems.some((p) => p.includes('malformed Status')), proposed.problems.join('\n'));
});

test('inventory: an NFR-n in both the PRD and the Qualities section is a problem naming the selected PRD; none for a draft architecture', () => {
  const both = qualArch({ rows: [qualityRow('NFR-1'), qualityRow('NFR-2')] });
  const inv = loadInventory(project({ architecture: both }));
  assert.ok(inv.problems.includes(collision('NFR-1', 'docs/PRD.md')), inv.problems.join('\n'));
  assert.equal(inv.ids.get('NFR-1').source, 'prd', 'the PRD row is read');
  const named = run(project({ prdName: 'docs/product.md', architecture: both }), '--prd', 'docs/product.md');
  assert.ok(named.out.includes(collision('NFR-1', 'docs/product.md')), named.out);
  const draft = loadInventory(project({ architecture: qualArch({ status: 'draft', rows: [qualityRow('NFR-1'), qualityRow('NFR-2')] }) }));
  assert.ok(!draft.problems.some((p) => p.includes('defined in both')), draft.problems.join('\n'));
});

test('inventory: a map row citing an NFR-n defined nowhere is a problem and defines nothing', () => {
  const inv = loadInventory(project({ architecture: qualArch({ map: ['NFR-1', 'NFR-2', 'NFR-12'] }) }));
  assert.ok(inv.problems.includes('NFR-12: cited by docs/architecture.md ## NFR → decision map but defined in neither docs/PRD.md §6 nor ## Qualities'), inv.problems.join('\n'));
  assert.equal(inv.ids.has('NFR-12'), false);
});

test('inventory: a fenced example flow in discovery is neither an id nor a flow', () => {
  const discovery = `${DISCOVERY}\n\`\`\`\n### FL-9 — Example\n\n**Critical:** yes\n\n- **FL-9.A1** — example activity\n\`\`\`\n`;
  const dir = project({ discovery });
  const inv = loadInventory(dir);
  assert.equal(inv.ids.has('FL-9'), false);
  assert.deepEqual(inv.flows.map((f) => f.id), ['FL-1', 'FL-2']);
  const res = check(dir);
  assert.ok(!res.errors.some((e) => e.includes('FL-9')), res.errors.join('\n'));
});

test('--next-ids: next.NFR spans the PRD, the architecture, a draft, a held draft and superseded successors', () => {
  const dir = project({ architecture: QUAL_ARCH });
  const nfr = () => runJson(dir, '--next-ids').next.NFR;
  const arch = path.join(dir, 'docs', 'architecture.md');
  assert.equal(nfr(), 'NFR-4');
  fs.writeFileSync(arch, qualArch({ status: 'draft', rows: [qualityRow('NFR-2'), qualityRow('NFR-3'), qualityRow('NFR-5')] }));
  assert.equal(nfr(), 'NFR-6');
  fs.writeFileSync(path.join(dir, 'docs', 'architecture.draft.md'), qualArch({ status: 'draft', rows: [qualityRow('NFR-8')] }));
  assert.equal(nfr(), 'NFR-9');
  const prd = path.join(dir, 'docs', 'PRD.md');
  fs.writeFileSync(prd, `${PRD}\n${QUALITY_HEAD}\n| NFR-4 | Reliability | old | 99% | probe | conversation | v1.0 | superseded by NFR-11 per D-1 |\n`);
  assert.equal(nfr(), 'NFR-12');
  fs.writeFileSync(prd, `${fs.readFileSync(prd, 'utf8')}\n- **R-9** — WHEN x, the system shall y. Traces: G-1 · Quote: "the old rule was superseded by NFR-80 later"\n`);
  assert.equal(nfr(), 'NFR-12', 'a quoted provenance reserves nothing');
  const cites = DECISIONS.replace('| AD-5 |', '| AD-6 | orders | audit | log | … | … | … | active | `NFR-20` |\n| AD-5 |');
  fs.writeFileSync(arch, qualArch({ rows: [qualityRow('NFR-2'), qualityRow('NFR-3'), qualityRow('NFR-5')] }).replace(DECISIONS, cites));
  assert.equal(nfr(), 'NFR-21');
  assert.equal(loadInventory(dir).ids.has('NFR-20'), false);
  const subdomains = '## Subdomains\n\n| Context | Type (core/supporting/generic) | Why (evidence id/quote) |\n|---|---|---|\n| Orders | core | constrained by `NFR-24` (data residency) |\n\n';
  fs.writeFileSync(arch, qualArch({ rows: [qualityRow('NFR-2'), qualityRow('NFR-3'), qualityRow('NFR-5')], extra: subdomains }).replace(DECISIONS, cites));
  assert.equal(nfr(), 'NFR-25');
  assert.equal(loadInventory(dir).ids.has('NFR-24'), false);
});

test('--next-ids: runs without .agents/backlog.md and still refuses a positional Task id', () => {
  const dir = project({ backlog: null });
  const out = runJson(dir, '--next-ids');
  assert.deepEqual([out.taskNext, out.tasks, out.next.epic], [{}, {}, 'E1']);
  assert.equal(run(dir, '--next-ids', 'E1-1').code, 2);
  const plain = run(dir);
  assert.equal(plain.code, 2);
  assert.ok(plain.out.includes('.agents/backlog.md not found'), plain.out);
  for (const flag of ['--fingerprint', '--chains']) {
    const r = run(dir, '--next-ids', flag);
    assert.equal(r.code, 2, flag);
    assert.ok(r.out.includes('.agents/backlog.md not found'), r.out);
  }
  const epicsOnly = project({ backlog: null, epicFiles: epicFiles() });
  assert.ok(fs.readdirSync(path.join(epicsOnly, EPIC_DIR)).length > 0);
  const e = run(epicsOnly, '--next-ids');
  assert.equal(e.code, 2);
  assert.ok(e.out.includes('.agents/backlog.md not found'), e.out);
  const blank = project({ backlog: '\n', epicFiles: [] });
  const b = run(blank, '--next-ids');
  assert.equal(b.code, 2);
  assert.ok(b.out.includes('.agents/backlog.md not found'), b.out);
});

// --- typed requirement edges in --impact (prd-contract.md §5)

const EDGE_PRD = `# PRD — Shop

## 3. Goals
- **G-1** — first order placed within 2 minutes by 2026-12-01

## 5. Requirements
- **R-1** — WHEN a user signs in, the system shall issue a session. Traces: FL-1.A1, BR-1
- **R-2** — WHILE an order is open, the system shall keep it. Traces: FL-1
- **R-6** — (withdrawn) WHEN a user signs out, the system shall end the session. Traces: FL-1.A1, BR-1
- **R-8** — The system shall show prices with VAT. Traces: G-1 · Rule: BR-2
- **R-9** — WHEN a report opens, the system shall show totals. Traces: G-1 · Flow: FL-2
`;
const EDGE_ROWS = TASK_ROWS.map((r) => {
  const traces = { 'E1-1': 'R-1', 'E1-2': 'R-2, AD-5', 'E1-3': 'R-8', 'E2-1': 'R-9' }[/^\| (E\d+-\d+) /.exec(r)[1]];
  return traces ? r.replace(/\| [^|]+ \| TODO \|/, `| ${traces} | TODO |`) : r;
});
const edgeProject = (prd = EDGE_PRD, outside = ['| X-1 | DevOps | Session store | E2-2 | — | R-1 | — |']) => project({ prd, backlog: backlogMd({ rows: EDGE_ROWS, outside }) });
const impactFor = (dir, id) => runJson(dir, '--impact', id).impact[0];
const via = (entry) => Object.fromEntries(entry.tasks.map((t) => [t.id, t.via]));

test('--impact: a changed BR-n names the Tasks of the active requirements that trace it, with via', () => {
  const dir = edgeProject();
  const br1 = impactFor(dir, 'BR-1');
  assert.deepEqual(br1.requirements, ['R-1']);
  assert.deepEqual(via(br1), { 'E1-1': ['R-1'], 'E2-2': ['R-1'] });
  assert.deepEqual(br1.outside.map((x) => x.id), ['X-1']);
  const br2 = impactFor(dir, 'BR-2');
  assert.deepEqual([br2.requirements, via(br2)], [['R-8'], { 'E1-3': ['R-8'] }]);
  const fl1 = impactFor(dir, 'FL-1');
  assert.deepEqual(fl1.requirements, ['R-1', 'R-2']);
  assert.deepEqual(via(fl1), { 'E1-1': ['R-1'], 'E1-2': ['R-2'], 'E2-2': ['R-1'] });
});

test('--impact: a flow covers its activities; an activity reaches a whole-flow Traces but never a legacy Flow:', () => {
  const dir = edgeProject();
  assert.deepEqual(impactFor(dir, 'FL-1.A1').requirements, ['R-1', 'R-2']);
  assert.deepEqual(impactFor(dir, 'FL-2.A1').requirements, []);
  const fl2 = impactFor(dir, 'FL-2');
  assert.deepEqual(fl2.requirements, ['R-9']);
  assert.deepEqual(via(fl2), { 'E2-1': ['R-9'], 'E2-2': ['FL-2'] });
});

test('--impact: an R-n reports its flows and rules; goals stay as before for a superseded R-n', () => {
  const r1 = impactFor(edgeProject(), 'R-1');
  assert.deepEqual([r1.flows, r1.rules, r1.requirements], [['FL-1.A1'], ['BR-1'], []]);
  assert.deepEqual(via(r1), { 'E1-1': ['R-1'], 'E2-2': ['R-1'] }, 'E2-2 joins through the outside row X-1');
  assert.deepEqual(Object.keys(r1), ['id', 'goals', 'flows', 'rules', 'requirements', 'tasks', 'dependents', 'outside', 'scopes', 'epics', 'jira']);
  assert.deepEqual(impactFor(project({ prd: REGISTER_PRD }), 'R-4').goals, ['G-1']);
});

test('--impact: a fenced example requirement is no edge', () => {
  const dir = edgeProject(`${EDGE_PRD}\n\`\`\`\n- **R-30** — Example. Traces: BR-1\n\`\`\`\n`);
  assert.deepEqual(impactFor(dir, 'BR-1').requirements, ['R-1']);
});

test('pre-Scope backlog: parsed as preScope; every CLI mode exits 1 with the migration message', () => {
  assert.equal(parseBacklog(PRE_SCOPE_BACKLOG).preScope, true);
  assert.deepEqual(check(project({ backlog: PRE_SCOPE_BACKLOG })).errors, [PRE_SCOPE_MESSAGE]);
  const dir = project({ backlog: PRE_SCOPE_BACKLOG });
  for (const flags of [[], ['--next-ids'], ['--chains'], ['--impact', 'R-1'], ['--write']]) {
    const r = run(dir, ...flags);
    assert.equal(r.code, 1, `${flags.join(' ')}: ${r.out}`);
    assert.ok(r.out.includes(`backlog-check: ${PRE_SCOPE_MESSAGE}`), `${flags.join(' ')}: ${r.out}`);
  }
  const j = run(dir, '--json');
  assert.equal(j.code, 1);
  assert.deepEqual(JSON.parse(j.out), { errors: [PRE_SCOPE_MESSAGE], warnings: [], preScope: true });
  assert.equal(fs.readFileSync(path.join(dir, '.agents', 'backlog.md'), 'utf8'), PRE_SCOPE_BACKLOG, '--write touches nothing');
  const cand = path.join(dir, '.agents', '.pending-update');
  fs.mkdirSync(cand, { recursive: true });
  fs.writeFileSync(path.join(cand, 'PRD.md'), PRD);
  fs.writeFileSync(path.join(cand, 'backlog.md'), PRE_SCOPE_BACKLOG);
  assert.equal(run(dir, '--candidate', cand).code, 1);
});

test('other warnings: tech without trace, leaf without Task, XH story with >5 ACs', () => {
  const rows = withRow('E0-1', '| E0-1 | E0 | Project scaffold | tech | H | 8 | — | CORE | platform-core | — | TODO | — | — |')
    .map((r) => (r.startsWith('| E2-2 |') ? '| E2-2 | E2 | Report export | story | XH | 16 | E0-1 | MUST | — | FL-2.A1 | TODO | — | — |' : r));
  const epics = ['| E0 | Foundation | a | b | 12 | — | — |', '| E1 | Ordering | a | b | 16 | E0 | — |', '| E2 | Reporting | a | b | 24 | E1 | — |'];
  const acs = `${ACS}\n${[2, 3, 4, 5, 6].map((k) => `- **E2-2.AC${k}** — more`).join('\n')}`;
  const res = check(shop({ rows, epics, acs }));
  assert.deepEqual(res.errors, []);
  assert.ok(res.warnings.some((w) => /Task E0-1: tech Task with no trace/.test(w)));
  assert.ok(res.warnings.some((w) => /leaf reporting: no Task targets it/.test(w)) === false);
  assert.ok(res.warnings.some((w) => /Task E2-2: XH story with 6 criteria/.test(w)), res.warnings.join('\n'));
  const noReporting = check(project({ backlog: backlogMd({ rows: TASK_ROWS.map((r) => r.replace('| reporting |', '| — |')) }) }));
  assert.ok(noReporting.warnings.some((w) => /leaf reporting: no Task targets it/.test(w)), noReporting.warnings.join('\n'));
});

test('(8) renderStoryMap: critical flow first, activities as columns, Scopes as rows', () => {
  const { tasks } = parseBacklog(backlogMd());
  const md = renderStoryMap(tasks, loadInventory(project()).flows);
  const lines = md.split('\n');
  assert.equal(lines[0], '### FL-1 — Place order (critical)');
  assert.equal(lines[2], '| Scope | FL-1.A1 Sign in | FL-1.A2 Place order | FL-1.A3 Receive confirmation |');
  assert.deepEqual(lines.slice(4, 7), ['| CORE | — | — | — |', '| MUST | E1-1 | E1-2 | E1-3 |', '']);
  assert.ok(lines.includes('### FL-2 — Reporting'));
  assert.ok(lines.includes('| MUST | E2-1, E2-2 |'));
  const noCore = renderStoryMap(tasks.filter((t) => t.scope !== 'CORE'), loadInventory(project()).flows);
  assert.ok(!/\| CORE \|/.test(noCore), 'only Scopes that occur among planned Tasks become rows');
  assert.equal(renderStoryMap(tasks, []), '');
  const noActs = renderStoryMap(tasks, [{ id: 'FL-3', name: 'Later', critical: false, withdrawn: false, activities: [] }]);
  assert.equal(noActs, '### FL-3 — Later\n\n_No backbone activities in docs/discovery.md._');
});

test('replaceRegion swaps only the body and throws on missing markers', () => {
  const md = 'a\n<!-- x:begin -->\nold\n<!-- x:end -->\nb';
  assert.equal(replaceRegion(md, 'x', 'new'), 'a\n<!-- x:begin -->\nnew\n<!-- x:end -->\nb');
  assert.throws(() => replaceRegion('a', 'x', 'new'), /markers missing/);
});

test('locateRegions rejects duplicated, inline, reversed and overlapping markers', () => {
  const ok = 'a\n<!-- x:begin -->\n1\n<!-- x:end -->\n<!-- y:begin -->\n2\n<!-- y:end -->\n';
  assert.deepEqual(Object.keys(locateRegions(ok, ['x', 'y'])), ['x', 'y']);
  assert.throws(() => locateRegions(ok.replace('1\n', '1\n<!-- x:begin -->\n'), ['x']), /appears 2 times/);
  assert.throws(() => locateRegions('text <!-- x:begin -->\n1\n<!-- x:end -->\n', ['x']), /alone on its own line/);
  assert.throws(() => locateRegions('<!-- x:end -->\n1\n<!-- x:begin -->\n', ['x']), /end --> appears before/);
  const nested = '<!-- x:begin -->\n<!-- y:begin -->\n2\n<!-- y:end -->\n<!-- x:end -->\n';
  assert.throws(() => locateRegions(nested, ['x', 'y']), /regions x and y overlap/);
  const crossed = '<!-- x:begin -->\n<!-- y:begin -->\n<!-- x:end -->\n<!-- y:end -->\n';
  assert.throws(() => locateRegions(crossed, ['x', 'y']), /regions x and y overlap/);
});

test('--write with a duplicated or reversed storymap marker → exit 1 and the file is byte-for-byte unchanged', () => {
  const duplicated = backlogMd().replace('## External blockers', '<!-- storymap:begin -->\n## External blockers');
  const reversed = backlogMd().replace('<!-- storymap:begin -->\n(generated by backlog-check --write)\n<!-- storymap:end -->', '<!-- storymap:end -->\nx\n<!-- storymap:begin -->');
  for (const [name, backlog, re] of [['duplicated', duplicated, /marker <!-- storymap:begin --> appears 2 times/], ['reversed', reversed, /<!-- storymap:end --> appears before/]]) {
    const dir = project({ backlog });
    const r = run(dir, '--write');
    assert.equal(r.code, 1, `${name}: ${r.out}`);
    assert.match(r.out, re, name);
    assert.doesNotMatch(r.out, /note: wrote/, name);
    assert.equal(fs.readFileSync(path.join(dir, '.agents', 'backlog.md'), 'utf8'), backlog, name);
  }
});

test('--write ignores a hand-kept lanes block in a Scope backlog', () => {
  const kept = backlogMd().replace('## External blockers', '## Parallel plan\n<!-- lanes:begin -->\nold lanes\n<!-- lanes:end -->\n\n## External blockers');
  const dir = project({ backlog: kept });
  const r = run(dir, '--write');
  assert.equal(r.code, 0, r.out);
  assert.match(fs.readFileSync(path.join(dir, '.agents', 'backlog.md'), 'utf8'), /<!-- lanes:begin -->\nold lanes\n<!-- lanes:end -->/);
});

// ---------------------------------------------------------------------------------------------
// (9)–(13) CLI behaviour
// ---------------------------------------------------------------------------------------------

test('(9) --write changes only the storymap region and is idempotent', () => {
  const dir = project();
  const before = fs.readFileSync(path.join(dir, '.agents', 'backlog.md'), 'utf8');
  const first = run(dir, '--write');
  assert.equal(first.code, 0, first.out);
  assert.match(first.out, /note: wrote the story map into \.agents\/backlog\.md/);
  const after = fs.readFileSync(path.join(dir, '.agents', 'backlog.md'), 'utf8');
  const strip = (s) => s.replace(/<!-- storymap:begin -->[\s\S]*?<!-- storymap:end -->/g, '<!-- storymap -->');
  assert.equal(strip(after), strip(before));
  assert.match(after, /<!-- storymap:begin -->\n### FL-1 — Place order \(critical\)/);
  const second = run(dir, '--write');
  assert.equal(second.code, 0);
  assert.equal(fs.readFileSync(path.join(dir, '.agents', 'backlog.md'), 'utf8'), after);
});

test('--write with missing markers reports "markers missing" and exits 1; with errors it is skipped', () => {
  const noMarkers = run(project({ backlog: backlogMd({ markers: false }) }), '--write');
  assert.equal(noMarkers.code, 1);
  assert.match(noMarkers.out, /markers missing/);
  const dir = shop({ acs: ACS.replace('- **E2-2.AC1**', '- **E2-2.ACa**') });
  const before = fs.readFileSync(path.join(dir, '.agents', 'backlog.md'), 'utf8');
  const r = run(dir, '--write');
  assert.equal(r.code, 1);
  assert.match(r.out, /--write skipped/);
  assert.equal(fs.readFileSync(path.join(dir, '.agents', 'backlog.md'), 'utf8'), before);
});

test('(10) legacy WP backlog → exit 0 with the legacy message, also under --json', () => {
  const dir = project({ backlog: LEGACY_BACKLOG });
  const r = run(dir);
  assert.equal(r.code, 0);
  assert.match(r.out, /legacy WP backlog — regenerate with \/setup:create-backlog to use Task checks/);
  const j = run(dir, '--json');
  assert.equal(j.code, 0);
  assert.equal(JSON.parse(j.out).legacy, true);
  assert.equal('lanes' in JSON.parse(j.out), false);
});

test('(11) no system.yaml → Node checks skipped, everything else runs', () => {
  const rows = withRow('E2-2', '| E2-2 | E2 | Report export | story | M | 4 | E0-1 | MUST | anything | FL-2.A1 | TODO | — | — |');
  const res = check(project({ system: null, backlog: backlogMd({ rows }) }));
  assert.deepEqual(res.errors, []);
  assert.ok(!res.warnings.some((w) => /leaf/.test(w)));
});

const SYSTEM_NEGATIVES = [
  ['duplicate node id', SYSTEM.replace('  - id: cloud\n    name: Cloud\n    kind: root\n', '  - id: cloud\n    name: Cloud\n    kind: root\n  - id: cloud\n    name: Cloud 2\n    kind: root\n'), /duplicate node id cloud/],
  ['two trunks', SYSTEM.replace('  - id: cloud\n    name: Cloud\n    kind: root\n', '  - id: cloud\n    name: Cloud\n    kind: trunk\n'), /exactly one trunk required \(found 2: platform-core, cloud\)/],
  ['self-parent', SYSTEM.replace('    parent: data-analytics\n', '    parent: reporting\n'), /node reporting: self-parent/],
  ['two-node parent cycle', SYSTEM.replace('  - id: data-analytics\n    name: Data & Analytics\n    kind: branch\n    parent: platform-core\n', '  - id: data-analytics\n    name: Data & Analytics\n    kind: branch\n    parent: reporting\n'), /parent cycle: (data-analytics → reporting → data-analytics|reporting → data-analytics → reporting)/],
  ['node unreachable from trunk', SYSTEM.replace('    kind: branch\n    parent: platform-core\n    subdomain: supporting\n  - id: reporting', '    kind: branch\n    parent: offgrid\n    subdomain: supporting\n  - id: reporting'), /node data-analytics: unknown parent offgrid|node reporting: not reachable from trunk platform-core/],
  ['bad kind', SYSTEM.replace('    kind: twig\n', '    kind: bough\n'), /node notification: kind "bough" not in trunk\/branch\/twig\/leaf\/root/],
  ['branch without subdomain', SYSTEM.replace('    parent: platform-core\n    subdomain: generic\n', '    parent: platform-core\n'), /node identity: branch without subdomain/],
  ['trunk with a parent', SYSTEM.replace('    kind: trunk\n', '    kind: trunk\n    parent: cloud\n'), /node platform-core: trunk must not have a parent/],
  ['leaf without a parent', SYSTEM.replace('    kind: leaf\n    parent: identity\n', '    kind: leaf\n'), /node authn: leaf requires a parent/],
  ['unknown link node', SYSTEM.replace('  - from: orders\n    to: notification\n', '  - from: orders\n    to: ghost\n'), /links\[0\]\.to: unknown node "ghost"/],
  ['bad link kind', SYSTEM.replace('    kind: ohs\n', '    kind: acl, calls\n'), /kind "acl, calls" not in/],
  ['unknown flow step', SYSTEM.replace('steps: [authn, orders, email]', 'steps: [authn, orders, sms]'), /flow place-order: unknown step node sms/],
  ['status key rejected', SYSTEM.replace('    criticality: critical\n', '    criticality: critical\n    status: done\n'), /status \/ progress keys are not stored in the map/],
  ['scalar item in nodes', SYSTEM.replace('  - id: cloud\n    name: Cloud\n    kind: root\n', '  - id: cloud\n    name: Cloud\n    kind: root\n  - stray-scalar\n'), /nodes\[11\] must be a map/],
  ['links as a list of scalars', SYSTEM.replace(/links:\n(?:  - .*\n|    .*\n)*/, 'links: [unknown-node]\n'), /links\[0\] must be a map/],
  ['flows as a map', SYSTEM.replace(/flows:\n[\s\S]*$/, 'flows:\n  id: place-order\n  steps: [authn, orders]\n'), /flows must be a list of maps/],
  ['nodes as a map', SYSTEM.replace(/nodes:\n[\s\S]*?links:/, 'nodes:\n  id: platform-core\n  kind: trunk\nlinks:'), /nodes must be a non-empty list of maps/],
];

for (const [name, system, re] of SYSTEM_NEGATIVES) {
  test(`(11b) system.yaml negative: ${name} → exit 1 under --system-only and in a normal run`, () => {
    const dir = project({ system });
    const only = run(dir, '--system-only');
    assert.equal(only.code, 1, only.out);
    assert.match(only.out, re);
    const full = run(dir);
    assert.equal(full.code, 1, full.out);
    assert.match(full.out, re);
  });
}

test('(11b) a system.yaml that does not parse is an error with a message, not a crash', () => {
  const dir = project({ system: 'nodes:\n  - id: a\n      name: bad\n' });
  for (const flags of [['--system-only'], []]) {
    const r = run(dir, ...flags);
    assert.equal(r.code, 1, r.out);
    assert.match(r.out, /error: docs\/map\/system\.yaml: yaml: unexpected indent/);
  }
});

test('full run: critical FL without a critical system flow, or a system flow naming an unknown FL', () => {
  const noCritical = check(project({ system: SYSTEM.replace('critical: true', 'critical: false') }));
  assert.ok(hasError(noCritical, /system\.yaml: critical FL-1 has no flow with critical: true/), noCritical.errors.join('\n'));
  const badFl = check(project({ system: SYSTEM.replace('fl: FL-1', 'fl: FL-9') }));
  assert.ok(hasError(badFl, /system\.yaml: flow place-order: fl FL-9 not in docs\/discovery\.md/), badFl.errors.join('\n'));
});

test('(11c) the header Source PRD is honoured; --prd overrides; a named PRD that is missing → exit 2', () => {
  const header = '**Date:** 2026-10-10 · **Source PRD:** `docs/product.md` · **Sizes:** M=4 · H=8 · XH=16 points';
  const dir = project({ prdName: 'docs/product.md', backlog: backlogMd({ header }) });
  assert.equal(run(dir).code, 0, run(dir).out);
  const noR1 = project({ prdName: 'docs/product.md', backlog: backlogMd({ header }), prd: PRD.replace('- **R-1**', '- **R-7**') });
  const r = run(noR1);
  assert.equal(r.code, 1);
  assert.match(r.out, /Task E1-1: unknown trace R-1/);
  assert.match(r.out, /R-7: no Task and no outside row traces it/);
  fs.writeFileSync(path.join(noR1, 'docs', 'other.md'), PRD);
  assert.equal(run(noR1, '--prd', 'docs/other.md').code, 0);
  const missing = run(noR1, '--prd', 'docs/nope.md');
  assert.equal(missing.code, 2);
  assert.match(missing.out, /PRD not found at docs\/nope\.md \(named by --prd\)/);
  const missingHeader = run(project({ prd: null, backlog: backlogMd() }));
  assert.equal(missingHeader.code, 2);
  assert.match(missingHeader.out, /named by the backlog header/);
});

test('(12) --system-only exits 0 / 1 / 2 for a valid / invalid / missing system.yaml', () => {
  assert.equal(run(project(), '--system-only').code, 0);
  assert.equal(run(project({ system: SYSTEM.replace('    kind: twig\n', '    kind: bough\n') }), '--system-only').code, 1);
  const missing = run(project({ system: null }), '--system-only');
  assert.equal(missing.code, 2);
  assert.match(missing.out, /system\.yaml not found/);
  const sysOnlyNoBacklog = run(project({ system: SYSTEM, backlog: null }), '--system-only');
  assert.equal(sysOnlyNoBacklog.code, 0);
});

test('(13) CLI exit codes 0 / 1 / 2 and the --json shape', () => {
  assert.equal(run(project()).code, 0);
  assert.equal(run(shop({ acs: ACS.replace('- **E2-2.AC1**', '- **E2-2.ACa**') })).code, 1);
  const empty = fs.mkdtempSync(path.join(os.tmpdir(), 'backlog-check-empty-'));
  const r = run(empty);
  assert.equal(r.code, 2);
  assert.match(r.out, /backlog\.md not found/);
  assert.equal(run(project(), 'stray-positional').code, 2);
  assert.equal(run(project(), '--bogus').code, 2);
  assert.equal(run(project(), '--prd', '--write').code, 2);
  assert.equal(run(project(), '--write', '--json').code, 0);
  const j = JSON.parse(run(project(), '--json').out);
  assert.deepEqual(Object.keys(j), ['errors', 'warnings', 'notes', 'outsideCovered']);
  assert.deepEqual(j.errors, []);
  assert.deepEqual(j.outsideCovered, []);
  const rows = withRow('E1-1', '| E1-1 | E1 | Sign in | story | M | 4 | E0-2 | MUST | authn | FL-1.A1 | TODO | — | — |');
  const covered = run(project({ backlog: backlogMd({ rows, outside: ['| X-1 | DevOps | Session store provisioning | E1-1 | — | R-1 | — |'] }) }), '--json');
  assert.equal(covered.code, 0, covered.out);
  assert.deepEqual(JSON.parse(covered.out).outsideCovered, ['R-1']);
});

test('main() is callable in-process with the same exit codes', () => {
  const dir = project();
  const log = console.log;
  console.log = () => {};
  try {
    assert.equal(main(['--root', dir]), 0);
    assert.equal(main(['--root', dir, '--system-only']), 0);
  } finally {
    console.log = log;
  }
});

test('checkSystem accepts the schema worked example shape without warnings about structure', () => {
  const res = checkSystem(loadSystem(project()));
  assert.deepEqual(res.errors, []);
});

// ---------------------------------------------------------------------------------------------
// Epic files (stage C): Detail modes, pre-detail, resolver, fingerprint, meta lines, loader, slug
// ---------------------------------------------------------------------------------------------

const ALL_IDS = ['E0-1', 'E0-2', 'E1-1', 'E1-2', 'E1-3', 'E2-1', 'E2-2'];

test('check(dir, backlog): another backlog text re-derives its Epic files; explicit epicFiles win', () => {
  const dir = project();
  const extraTask = backlogMd({ rows: [...TASK_ROWS, '| E2-3 | E2 | Report filter | story | M | 4 | E2-1 | MUST | — | FL-2.A1 | TODO | — | — |'], epics: ['| E0 | Foundation | a | b | 12 | — | — |', '| E1 | Ordering | a | b | 16 | E0 | — |', '| E2 | Reporting | a | b | 16 | E1 | — |'] });
  const derived = check(dir, extraTask);
  assert.ok(!hasError(derived, /block in the Epic file/), derived.errors.join('\n'));
  assert.ok(hasError(derived, /^Task E2-3: no acceptance criterion/), 'the derived block has no criterion for the new Task');
  const explicit = check(dir, extraTask, { epicFiles: epicFilesFor(backlogMd()) });
  assert.ok(hasError(explicit, /^Task E2-3: no `## E2-3 — …` block/), explicit.errors.join('\n'));
});

test('Detail: structure — a Summary without criteria passes; neither fails; a misplaced criterion still fails', () => {
  const noE22 = ACS.replace(/### E2-2 — Report export\n- \*\*E2-2\.AC1\*\*[^\n]*/, '');
  assert.deepEqual(check(shop({ detail: 'structure', acs: noE22, plain: ALL_IDS })).errors, []);
  const summaryOnly = check(shop({ detail: 'structure', acs: '', plain: ALL_IDS }));
  assert.deepEqual(summaryOnly.errors, [], 'a structure-only backlog: Summary lines, no criteria at all');
  assert.ok(!summaryOnly.warnings.some((w) => /without Goal/.test(w)), 'no detail warning under structure');
  const neither = check(shop({ detail: 'structure', acs: noE22, noSummary: ['E2-2'] }));
  assert.deepEqual(neither.errors, ['Task E2-2: no **Summary:** line (.agents/backlog/E2-reporting.md)']);
  assert.deepEqual(check(shop({ detail: 'structure', acs: ACS, noSummary: ['E2-2'] })).errors, [], 'a criterion stands in for the Summary');
  const wrong = check(shop({ detail: 'structure', acs: ACS.replace('- **E2-2.AC1**', '- **E2-1.AC2**') }));
  assert.ok(hasError(wrong, /^AC E2-1\.AC2 defined under ## E2-2 — expected ## E2-1/), wrong.errors.join('\n'));
  const missingHeading = check(shop({ detail: 'structure', drop: ['E2-2'] }));
  assert.ok(hasError(missingHeading, /^Task E2-2: no `## E2-2 — …` block/), 'a heading is required in every mode');
});

test('Detail: full — one aggregated warning names the Tasks without Goal / In scope / Out of scope', () => {
  const res = check(shop({ plain: ['E0-1', 'E0-2', 'E1-1', 'E1-2', 'E1-3', 'E2-1'] }));
  assert.deepEqual(res.errors, []);
  assert.deepEqual(res.warnings.filter((w) => /without Goal/.test(w)), ['6 Task(s) without Goal / In scope / Out of scope (E0-1, E0-2, E1-1, E1-2, E1-3, +1) — /setup:create-backlog details them']);
  const two = check(shop({ plain: ['E1-2', 'E2-2'] }));
  assert.deepEqual(two.warnings.filter((w) => /without Goal/.test(w)), ['2 Task(s) without Goal / In scope / Out of scope (E1-2, E2-2) — /setup:create-backlog details them']);
  const partial = check(shop({ files: (md) => epicFilesFor(md).map((f) => ({ ...f, text: f.text.replace('**Out of scope:** admin tooling.\n### Acceptance criteria\n- **E2-2', '### Acceptance criteria\n- **E2-2') })) }));
  assert.deepEqual(partial.warnings.filter((w) => /without Goal/.test(w)), ['1 Task(s) without Goal / In scope / Out of scope (E2-2) — /setup:create-backlog details them']);
  assert.ok(!check(project()).warnings.some((w) => /without Goal/.test(w)), 'the base fixture is fully detailed');
});

test('withdrawn Task: needs neither a heading nor a criterion; what it still carries is validated', () => {
  const rows = withRow('E2-2', '| E2-2 | E2 | Report export (withdrawn) | story | M | 4 | E0-1 | COULD | — | FL-2.A1 | DONE | — | — |');
  const noE22 = ACS.replace(/### E2-2 — Report export\n- \*\*E2-2\.AC1\*\*[^\n]*/, '');
  assert.deepEqual(check(shop({ rows, drop: ['E2-2'], acs: noE22 })).errors, []);
  assert.deepEqual(check(shop({ rows, acs: noE22, noSummary: ['E2-2'], plain: ['E2-2'] })).errors, [], 'an empty block is fine too');
  assert.ok(!check(shop({ rows, acs: noE22, plain: ['E2-2'] })).warnings.some((w) => /without Goal/.test(w)), 'not counted as undetailed');
  const misplaced = check(shop({ rows, acs: ACS.replace('- **E2-2.AC1**', '- **E2-1.AC2**') }));
  assert.ok(hasError(misplaced, /^AC E2-1\.AC2 defined under ## E2-2 — expected ## E2-1/), misplaced.errors.join('\n'));
  const wrongFile = check(shop({ rows, drop: ['E2-2'], extra: { E1: '## E2-2 — Report export\n**Summary:** x' } }));
  assert.ok(hasError(wrongFile, /^E1-ordering\.md: Task E2-2 belongs to Epic E2$/), wrongFile.errors.join('\n'));
});

test('Detail: full — a Task whose approved spec in Ref owns its criteria passes without an Epic-file criterion (CLI)', () => {
  const noE12 = ACS.replace(/### E1-2 — Place order\n(- \*\*E1-2[^\n]*\n?)+/, '');
  const owned = withSpec('Approved', undefined, undefined, { acs: noE12 });
  const ok = run(owned);
  assert.equal(ok.code, 0, ok.out);
  assert.deepEqual(check(owned).errors, []);
  const expected = 'error: Task E1-2: no acceptance criterion (expected - **E1-2.AC1** — … in .agents/backlog/E1-ordering.md, or an approved spec in Ref)';
  const draft = run(withSpec('Draft', undefined, undefined, { acs: noE12 }));
  assert.equal(draft.code, 1, 'a Draft spec exempts nothing');
  assert.ok(draft.out.includes(expected), draft.out);
  const other = run(withSpec('Approved', undefined, '- **E1-1.AC9** — Given x, When y, Then z.', { acs: noE12 }));
  assert.equal(other.code, 1, 'an approved spec without a criterion for the Task exempts nothing');
  assert.ok(other.out.includes(expected), other.out);
  const allWithdrawn = run(withSpec('Approved', undefined, '- **E1-2.AC1** — (withdrawn) gone', { acs: noE12 }));
  assert.equal(allWithdrawn.code, 1, 'only withdrawn criteria count as none');
  const gone = withSpec('Approved', undefined, undefined, { acs: noE12 });
  fs.rmSync(path.join(gone, '.agents/specs/2026-11-02-place-order.md'));
  const missing = run(gone);
  assert.equal(missing.code, 1, 'a Ref naming a missing spec file exempts nothing');
  assert.ok(missing.out.includes(expected), missing.out);
  const plain = run(shop({ acs: noE12 }));
  assert.equal(plain.code, 1);
  assert.ok(plain.out.includes(expected), plain.out);
  const rows = withRow('E1-2', '| E1-2 | E1 | Place order | story | H | 8 | E0-1 | MUST | orders | R-2, FL-1.A2, AD-5 | WIP | — | .agents/specs/2026-11-09-none.md |');
  assert.ok(hasError(check(shop({ rows, acs: noE12 })), /^Task E1-2: no acceptance criterion/), 'a spec path in Ref alone is no exemption');
  assert.deepEqual(checkBacklog({ backlog: parseBacklog(backlogMd(), { epicFiles: epicFiles({ acs: noE12 }) }), inventory: loadInventory(project()), system: loadSystem(project()) }).errors.filter((e) => /no acceptance criterion/.test(e)), [], 'the pure checkBacklog leaves this rule to checkAgainstRoot');
});

test('pre-detail backlog: parsed as preDetail; plain, --json, --next-ids and the other modes exit 1 with the migration message', () => {
  const b = parseBacklog(PRE_DETAIL_BACKLOG);
  assert.equal(b.preDetail, true);
  assert.deepEqual([b.tasks.length, b.acs.length, b.preScope], [0, 0, false]);
  assert.equal(parseBacklog(PRE_SCOPE_BACKLOG).preScope, true, 'pre-Scope wins over pre-detail');
  assert.deepEqual(checkBacklog({ backlog: b }).errors, [PRE_DETAIL_MESSAGE]);
  assert.equal(checkBacklog({ backlog: b }).preDetail, true);
  const dir = project({ backlog: PRE_DETAIL_BACKLOG, epicFiles: [] });
  for (const flags of [[], ['--next-ids'], ['--next-ids', 'E1-1'], ['--chains'], ['--impact', 'R-1'], ['--write']]) {
    const r = run(dir, ...flags);
    assert.equal(r.code, 1, `${flags.join(' ')}: ${r.out}`);
    assert.ok(r.out.includes(`backlog-check: ${PRE_DETAIL_MESSAGE}`), `${flags.join(' ')}: ${r.out}`);
  }
  const j = run(dir, '--json');
  assert.equal(j.code, 1);
  assert.deepEqual(JSON.parse(j.out), { errors: [PRE_DETAIL_MESSAGE], warnings: [], preDetail: true });
  assert.equal(fs.readFileSync(path.join(dir, '.agents', 'backlog.md'), 'utf8'), PRE_DETAIL_BACKLOG, '--write touches nothing');
  assert.equal(run(dir, '--candidate', writeCandidate(dir, PRE_DETAIL_BACKLOG, [])).code, 1);
});

test('--next-ids: the Epic file is the criteria source, with the Summary line', () => {
  const t = runJson(project(), '--next-ids', 'E1-1').tasks['E1-1'];
  assert.equal(t.source, '.agents/backlog/E1-ordering.md');
  assert.equal(t.summary, 'Sign in for the shop.');
  assert.deepEqual(t.current.map((a) => a.id), ['E1-1.AC1', 'E1-1.AC2']);
  assert.equal(t.nextAc, 'E1-1.AC3');
  assert.deepEqual(Object.keys(t), ['current', 'source', 'nextAc', 'summary', 'missing', 'mockups', 'publicMockups']);
  const owned = runJson(withSpec('Approved'), '--next-ids', 'E1-2').tasks['E1-2'];
  assert.equal(owned.source, '.agents/specs/2026-11-02-place-order.md', 'an approved spec still owns the criteria');
  assert.equal(owned.summary, 'Place order for the shop.');
});

test('--next-ids: missing for a detailed Task, a Summary-only Task and a Task an approved spec owns', () => {
  const detailed = runJson(project(), '--next-ids', 'E1-1').tasks['E1-1'];
  assert.deepEqual(detailed.missing, []);
  const md = backlogMd({ detail: 'structure' });
  const summaryOnly = runJson(project({ backlog: md, epicFiles: epicFilesFor(md, { acs: '', plain: ALL_IDS }) }), '--next-ids', 'E1-1').tasks['E1-1'];
  assert.deepEqual(summaryOnly.missing, ['goal', 'inScope', 'outOfScope', 'criteria']);
  assert.equal(summaryOnly.source, '.agents/backlog/E1-ordering.md');
  assert.deepEqual(summaryOnly.current, []);
  const noE12 = ACS.replace(/### E1-2 — Place order\n(- \*\*E1-2[^\n]*\n?)+/, '');
  const owned = runJson(withSpec('Approved', undefined, undefined, { acs: noE12, plain: ['E1-2'] }), '--next-ids', 'E1-2').tasks['E1-2'];
  assert.deepEqual(owned.missing, ['goal', 'inScope', 'outOfScope'], 'criteria resolved from the spec');
  const withdrawnOnly = runJson(withSpec('Approved', undefined, '- **E1-2.AC1** — (withdrawn) gone'), '--next-ids', 'E1-2').tasks['E1-2'];
  assert.ok(withdrawnOnly.missing.includes('criteria'), 'only withdrawn criteria count as none');
  const noBlock = runJson(project({ backlog: md, epicFiles: epicFilesFor(md, { drop: ['E2-2'] }) }), '--next-ids', 'E2-2');
  assert.equal(noBlock.tasks['E2-2'].source, '.agents/backlog/E2-reporting.md', 'no block → the Epic file the block belongs in');
  assert.equal(noBlock.tasks['E2-2'].summary, '');
});

test('--fingerprint: stable, covers the Epic files, ignores **Last check:**, refused with --candidate', () => {
  const dir = project();
  const a = run(dir, '--fingerprint');
  assert.equal(a.code, 0, a.out);
  assert.match(a.out, /^[0-9a-f]{12}\n$/);
  assert.equal(run(dir, '--fingerprint').out, a.out);
  const { md, epicFiles: files } = readBacklogFiles(path.join(dir, '.agents', 'backlog.md'));
  assert.equal(a.out.trim(), reviewFingerprint(md, files));
  assert.equal(backlogFingerprint(md, [...files].reverse()), backlogFingerprint(md, files), 'order-independent input');
  const backlogPath = path.join(dir, '.agents', 'backlog.md');
  fs.writeFileSync(backlogPath, md.replace('## Epic map', '**Last check:** 2026-11-21 · critic ship\n\n## Epic map'));
  assert.notEqual(run(dir, '--fingerprint').out, a.out, 'a blank line is content');
  fs.writeFileSync(backlogPath, md.replace('## Epic map', '**Last check:** 2026-11-21 · critic ship\n## Epic map'));
  assert.equal(run(dir, '--fingerprint').out, a.out, 'the **Last check:** line is ignored');
  const epicPath = path.join(dir, EPIC_DIR, 'E2-reporting.md');
  fs.appendFileSync(epicPath, '- **E2-2.AC2** — Given x When y Then z\n');
  assert.notEqual(run(dir, '--fingerprint').out, a.out, 'an Epic-file change changes the fingerprint');
  const delivery = path.join(dir, EPIC_DIR, 'delivery-plan.md');
  const before = run(dir, '--fingerprint').out;
  fs.writeFileSync(delivery, '# Delivery plan\n');
  assert.equal(run(dir, '--fingerprint').out, before, 'delivery-plan.md is not part of the set');
  const refused = run(dir, '--fingerprint', '--candidate', writeCandidate(dir, backlogMd()));
  assert.equal(refused.code, 2);
  assert.match(refused.out, /--fingerprint is refused with --candidate/);
  assert.equal(run(project({ backlog: PRE_SCOPE_BACKLOG }), '--fingerprint').code, 0, 'any backlog generation');
  assert.equal(run(project({ backlog: PRE_DETAIL_BACKLOG, epicFiles: [] }), '--fingerprint').code, 0);
  assert.equal(backlogFingerprint('a\n**Last check:** x\n', []), backlogFingerprint('a\n', []));
  assert.equal(backlogFingerprint('a', []), backlogFingerprint('a\n', []), 'trailing newline handling of the old backlog hash');
});

test('--write: inserts a missing meta line, replaces a stale one, keeps CRLF, and a second run is a no-op', () => {
  const md = backlogMd();
  const files = epicFilesFor(md).map((f) => (f.name === 'E1-ordering.md'
    ? { ...f, text: f.text.replace('## E1-2 — Place order\n', '## E1-2 — Place order\n> Size M (4) · stale\n\n> Withdrawn · Size H (8) · second stale line\n') }
    : f.name === 'E2-reporting.md' ? { ...f, text: f.text.replace(/\n/g, '\r\n') } : f));
  const dir = project({ backlog: md, epicFiles: files });
  const first = run(dir, '--write');
  assert.equal(first.code, 0, first.out);
  assert.match(first.out, /note: wrote the story map into \.agents\/backlog\.md and the meta lines of 3 Epic file\(s\)$/m);
  const read = (name) => fs.readFileSync(path.join(dir, EPIC_DIR, name), 'utf8');
  assert.match(read('E0-foundation.md'), /^## E0-1 — Project scaffold\n> Size H \(8\) · Scope CORE · Depends on — · Traces AD-1\n\*\*Summary:\*\*/m);
  const e1 = read('E1-ordering.md');
  assert.match(e1, /^## E1-2 — Place order\n> Size H \(8\) · Scope MUST · Depends on E0-1 · Traces R-2, FL-1\.A2, AD-5\n\*\*Summary:\*\*/m);
  assert.doesNotMatch(e1, /stale/);
  const e2 = read('E2-reporting.md');
  assert.match(e2, /## E2-2 — Report export\r\n> Size M \(4\) · Scope MUST · Depends on E0-1 · Traces FL-2\.A1\r\n/);
  assert.equal(e2.replace(/\r\n/g, '').includes('\n'), false, 'CRLF kept, no bare LF');
  const snapshot = ['E0-foundation.md', 'E1-ordering.md', 'E2-reporting.md'].map(read);
  const backlogAfter = fs.readFileSync(path.join(dir, '.agents', 'backlog.md'), 'utf8');
  const second = run(dir, '--write');
  assert.equal(second.code, 0, second.out);
  assert.match(second.out, /meta lines of 0 Epic file\(s\) \(unchanged\)/);
  assert.deepEqual(['E0-foundation.md', 'E1-ordering.md', 'E2-reporting.md'].map(read), snapshot);
  assert.equal(fs.readFileSync(path.join(dir, '.agents', 'backlog.md'), 'utf8'), backlogAfter);
  const parsed = parseBacklog(backlogAfter, { epicFiles: readBacklogFiles(path.join(dir, '.agents', 'backlog.md')).epicFiles });
  assert.equal(parsed.details.get('E1-2').summary, 'Place order for the shop.', 'the meta line is not part of the Summary');
});

test('--write with errors in an Epic file writes nothing', () => {
  const md = backlogMd();
  const dir = project({ backlog: md, epicFiles: epicFilesFor(md, { drop: ['E2-2'] }) });
  const before = readBacklogFiles(path.join(dir, '.agents', 'backlog.md'));
  const r = run(dir, '--write');
  assert.equal(r.code, 1);
  assert.match(r.out, /--write skipped/);
  assert.deepEqual(readBacklogFiles(path.join(dir, '.agents', 'backlog.md')), before);
});

test('renderMeta and renderEpicFile: table-derived line, withdrawn prefix, unknown headings untouched', () => {
  const { tasks } = parseBacklog(backlogMd());
  assert.equal(renderMeta(tasks[2]), '> Size M (4) · Scope MUST · Depends on E0-2 · Traces R-1, FL-1.A1');
  assert.equal(renderMeta({ ...tasks[6], withdrawn: true }), '> Withdrawn · Size M (4) · Scope MUST · Depends on E0-1 · Traces FL-2.A1');
  const history = parseBacklog(backlogMd({ rows: withRow('E2-2', '| E2-2 | E2 | Report export (withdrawn) | story | M | 4 | E0-1 | COULD | — | FL-2.A1 | DONE | — | — |') })).tasks[6];
  assert.equal(renderMeta(history), '> Withdrawn · Size M (4) · Scope COULD · Depends on E0-1 · Traces FL-2.A1', 'a withdrawn COULD row keeps its history');
  assert.equal(renderMeta({ ...tasks[0], deps: [], traces: [] }), '> Size H (8) · Scope CORE · Depends on — · Traces —');
  const text = '# E1 — Ordering\n\n## E1-1 — Sign in\n**Summary:** x\n\n## E1-9 — Unknown\n> keep\n';
  assert.equal(renderEpicFile(text, { tasks }), '# E1 — Ordering\n\n## E1-1 — Sign in\n> Size M (4) · Scope MUST · Depends on E0-2 · Traces R-1, FL-1.A1\n**Summary:** x\n\n## E1-9 — Unknown\n> keep\n');
  assert.equal(renderEpicFile(renderEpicFile(text, { tasks }), { tasks }), renderEpicFile(text, { tasks }));
});

test('fenceScanner: a fence closes only on the same character, at least as long, with nothing after it', () => {
  const scan = fenceScanner();
  const lines = ['text', '````md', '```', '```` x', '````', 'after', '~~~', '```', '~~~~', 'out', '```js', 'in'];
  assert.deepEqual(lines.map((l) => scan(l)), [false, true, true, true, true, false, true, true, true, false, true, true]);
  assert.equal(scan.openedAt(), 11, 'the open fence and the line that opened it');
  const indented = fenceScanner();
  assert.deepEqual(['   ```', 'x', '    ```', '```'].map((l) => indented(l)), [true, true, true, true]);
  assert.equal(indented.openedAt(), null);
  assert.equal(fenceScanner()('``` a`b'), false, 'a backtick info string with a backtick is no fence');
});

test('a fence holding a shorter or other-character fence line does not hide the criteria after it', () => {
  for (const [name, open, inner] of [['four backticks', '````md', '```'], ['tildes', '~~~', '```']]) {
    const sample = [
      '- **E0-1.AC1** — Given a clean clone, when `npm test` runs, then it passes:',
      `  ${open}`, `  ${inner}`, `  ${open.replace(/md$/, '')}`,
      '- **E0-1.AC2** — Given a second clone, when it builds, then it passes.',
    ].join('\n');
    const dir = shop({ acs: ACS.replace('- **E0-1.AC1** — Given a clean clone, when `npm test` runs, then it passes.', sample) });
    assert.deepEqual(check(dir).errors, [], name);
    const t = runJson(dir, '--next-ids', 'E0-1').tasks['E0-1'];
    assert.deepEqual(t.current.map((a) => a.id), ['E0-1.AC1', 'E0-1.AC2'], name);
    assert.equal(t.nextAc, 'E0-1.AC3', name);
  }
});

test('an unclosed code fence in an Epic file is a problem naming the line that opened it', () => {
  const files = epicFiles({ extra: { E2: '```sh\n# never closed\n- **E2-2.AC2** — hidden' } });
  const text = files.find((f) => f.name === 'E2-reporting.md').text;
  const at = text.split('\n').indexOf('```sh') + 1;
  const b = parseBacklog(backlogMd(), { epicFiles: files });
  assert.deepEqual(b.problems, [`Epic file E2-reporting.md: unclosed code fence opened on line ${at}`]);
});

test('a criterion definition left in backlog.md is an error with its line, and nextAc skips its id; one in a fenced example is not', () => {
  const md = backlogMd().replace('## Open questions\n- none', '## Open questions\n- **E2-2.AC99** — Given x, when y, then z.\n- **E9-1.AC1** — Given a ghost.');
  const lines = md.split('\n');
  const at = (id) => lines.findIndex((l) => l.includes(`**${id}**`)) + 1;
  const dir = project({ backlog: md });
  const errors = check(dir).errors;
  assert.ok(errors.includes(`E2-2.AC99 defined in .agents/backlog.md (line ${at('E2-2.AC99')}) — criteria live in the Task's block of its Epic file (.agents/backlog/E2-reporting.md)`), errors.join('\n'));
  assert.ok(errors.includes(`E9-1.AC1 defined in .agents/backlog.md (line ${at('E9-1.AC1')}) — criteria live in the Task's block of its Epic file (.agents/backlog/E<n>-<slug>.md)`), errors.join('\n'));
  const t = runJson(dir, '--next-ids', 'E2-2').tasks['E2-2'];
  assert.deepEqual(t.current.map((a) => a.id), ['E2-2.AC1'], 'a stray definition is no current criterion');
  assert.equal(t.nextAc, 'E2-2.AC100', 'the stray id is never re-issued');
  const fenced = backlogMd().replace('## Open questions\n- none', '## Open questions\n```md\n- **E2-2.AC99** — an example\n```');
  assert.deepEqual(check(project({ backlog: fenced })).errors, []);
});

test('renderEpicFile: a stale meta line after a blank line is replaced directly under the heading; a non-generated > note stays; idempotent', () => {
  const { tasks } = parseBacklog(backlogMd());
  const fresh = '> Size M (4) · Scope MUST · Depends on E0-2 · Traces R-1, FL-1.A1';
  const head = '# E1 — Ordering\n\n## E1-1 — Sign in\n';
  const stale = `${head}\n> Size H (8) · Scope COULD · Depends on — · Traces —\n**Summary:** x\n`;
  const once = renderEpicFile(stale, { tasks });
  assert.equal(once, `${head}${fresh}\n**Summary:** x\n`);
  assert.equal(renderEpicFile(once, { tasks }), once, 'a second render is a no-op');
  const note = `${head}> note: ask the product owner\n**Summary:** x\n`;
  const noted = renderEpicFile(note, { tasks });
  assert.equal(noted, `${head}${fresh}\n> note: ask the product owner\n**Summary:** x\n`);
  assert.equal(renderEpicFile(noted, { tasks }), noted);
  const blank = `${head}\n**Summary:** x\n`;
  const spaced = renderEpicFile(blank, { tasks });
  assert.equal(spaced, `${head}${fresh}\n\n**Summary:** x\n`, 'a blank line before content is kept');
  assert.equal(renderEpicFile(spaced, { tasks }), spaced);
  const fenced = '# E1 — Ordering\n\n```md\n## E1-1 — Sign in\n```\n';
  assert.equal(renderEpicFile(fenced, { tasks }), fenced, 'a heading inside a fence is no Task heading');
});

test('readBacklogFiles: Epic files in id order; delivery-plan.md, other files and directories ignored', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'backlog-files-'));
  const epicDir = path.join(dir, '.agents', 'backlog');
  fs.mkdirSync(path.join(epicDir, 'E3-dir.md'), { recursive: true });
  for (const name of ['E10-later.md', 'E2-reporting.md', 'E1-ordering.md', 'delivery-plan.md', 'notes.md', 'E4-x.md.tmp.1', 'E5.md']) fs.writeFileSync(path.join(epicDir, name), `# ${name}\n`);
  const missing = readBacklogFiles(path.join(dir, '.agents', 'backlog.md'));
  assert.equal(missing.md, null);
  assert.deepEqual(missing.epicFiles.map((f) => f.name), ['E1-ordering.md', 'E2-reporting.md', 'E10-later.md']);
  assert.equal(missing.epicFiles[0].text, '# E1-ordering.md\n');
  fs.writeFileSync(path.join(dir, '.agents', 'backlog.md'), 'x');
  assert.equal(readBacklogFiles(path.join(dir, '.agents', 'backlog.md'), path.join(dir, 'nope')).epicFiles.length, 0, 'a missing directory → no Epic files');
  assert.equal(readBacklogFiles(path.join(dir, '.agents', 'backlog.md')).md, 'x');
  assert.equal(EPIC_DIR, '.agents/backlog');
});

test('epicSlug: diacritics, ł, punctuation, empty titles and the 40-character cut at a hyphen', () => {
  assert.equal(epicSlug('Zamówienia i płatności – łańcuch'), 'zamowienia-i-platnosci-lancuch');
  assert.equal(epicSlug('Łódź Ćwiczenia ŻÓŁW'), 'lodz-cwiczenia-zolw');
  assert.equal(epicSlug('Checkout & payment'), 'checkout-payment');
  assert.equal(epicSlug('  --Café, crème brûlée!--  '), 'cafe-creme-brulee');
  assert.equal(epicSlug(''), 'epic');
  assert.equal(epicSlug('!!!'), 'epic');
  const sixty = 'Customer account management and self service portal features';
  assert.equal(sixty.length, 60);
  assert.equal(epicSlug(sixty), 'customer-account-management-and-self');
  assert.ok(epicSlug(sixty).length <= 40);
  assert.equal(epicSlug('a'.repeat(50)), 'a'.repeat(40), 'one word longer than the cap is cut mid-word');
  assert.equal(epicSlug(`${'b'.repeat(40)} tail`), 'b'.repeat(40), 'a cut exactly at a word end keeps the word');
  assert.equal(epicFileName('E5', 'Checkout & payment'), 'E5-checkout-payment.md');
});

// ---------------------------------------------------------------------------------------------
// Delivered-Task write-back
// ---------------------------------------------------------------------------------------------

const SPEC = '.agents/specs/2026-01-01-e1-1-sign-in.md';
const DONE_PLAN = '.agents/plans/done/e1-1-sign-in.md';

function writePlan(dir, rel, { tasks, spec = `\`${SPEC}\`` }) {
  const file = path.join(dir, rel);
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, `# Feature\n\n**Source spec:** ${spec}\n**Tasks:** ${tasks}\n\n## Body\n`);
}

const task = (over = {}) => ({ id: 'E1-1', status: 'TODO', ref: null, jira: null, withdrawn: false, ...over });

test('staleTaskWarnings: a TODO row on a done plan names the status, the plan and the spec', () => {
  const dir = project();
  writePlan(dir, DONE_PLAN, { tasks: 'E1-1' });
  const w = staleTaskWarnings([task()], loadPlanTasks(dir));
  assert.equal(w.length, 1);
  assert.match(w[0], /^Task E1-1: delivered by \.agents\/plans\/done\/e1-1-sign-in\.md but /);
  assert.match(w[0], /Status TODO, not DONE; Ref lacks a done plan \(.*e1-1-sign-in\.md\); /);
  assert.match(w[0], /; Ref lacks its spec \(/);
});

test('staleTaskWarnings: an id still on an active plan is not delivered yet', () => {
  const dir = project();
  writePlan(dir, DONE_PLAN, { tasks: 'E1-1' });
  writePlan(dir, '.agents/plans/active/e1-1-part-2.md', { tasks: 'E1-1, E1-2' });
  assert.deepEqual(staleTaskWarnings([task()], loadPlanTasks(dir)), []);
});

test('staleTaskWarnings: DONE + plan + spec in Ref is clean; plan only → lacks its spec', () => {
  const dir = project();
  writePlan(dir, DONE_PLAN, { tasks: 'E1-1' });
  const plans = loadPlanTasks(dir);
  assert.deepEqual(staleTaskWarnings([task({ status: 'DONE', ref: `${SPEC}, ${DONE_PLAN}` })], plans), []);
  const w = staleTaskWarnings([task({ status: 'DONE', ref: DONE_PLAN })], plans);
  assert.equal(w.length, 1);
  assert.match(w[0], /but Ref lacks its spec \(\.agents\/specs\/2026-01-01-e1-1-sign-in\.md\)$/);
});

test('staleTaskWarnings: a Jira-keyed Task reopened in the tracker keeps only the Ref checks', () => {
  const dir = project();
  writePlan(dir, DONE_PLAN, { tasks: 'E1-1' });
  const plans = loadPlanTasks(dir);
  assert.deepEqual(staleTaskWarnings([task({ jira: 'ABC-7', ref: `${SPEC}, ${DONE_PLAN}` })], plans), []);
  const w = staleTaskWarnings([task({ jira: 'ABC-7' })], plans);
  assert.equal(w.length, 1);
  assert.doesNotMatch(w[0], /Status/);
  assert.match(w[0], /Ref lacks a done plan/);
});

test('staleTaskWarnings: a GitHub issue number in the Jira cell keeps the Status check', () => {
  const dir = project();
  writePlan(dir, DONE_PLAN, { tasks: 'E1-1' });
  const w = staleTaskWarnings([task({ jira: '#42', ref: `${SPEC}, ${DONE_PLAN}` })], loadPlanTasks(dir));
  assert.equal(w.length, 1);
  assert.match(w[0], /Status TODO, not DONE/);
});

test('staleTaskWarnings: an underscore or one-letter Jira key excuses like ABC-7, a lower-case one does not (#478)', () => {
  const dir = project();
  writePlan(dir, DONE_PLAN, { tasks: 'E1-1' });
  const plans = loadPlanTasks(dir);
  for (const jira of ['OPS_CORE-42', 'OPS_CORE-42 (unverified)', 'A-1']) {
    assert.deepEqual(staleTaskWarnings([task({ jira, ref: `${SPEC}, ${DONE_PLAN}` })], plans), [], jira);
    const w = staleTaskWarnings([task({ jira })], plans);
    assert.equal(w.length, 1, jira);
    assert.doesNotMatch(w[0], /Status/, jira);
    assert.match(w[0], /Ref lacks a done plan/, jira);
  }
  const w = staleTaskWarnings([task({ jira: 'ops_core-42', ref: `${SPEC}, ${DONE_PLAN}` })], plans);
  assert.equal(w.length, 1);
  assert.match(w[0], /Status TODO, not DONE/);
});

test('CLI: a Task mapped to OPS_CORE-42 is excused from the delivered-by Status warning (#478)', () => {
  const e11 = TASK_ROWS.find((r) => r.startsWith('| E1-1 |'));
  const mapped = (key) => e11.replace('| TODO | — | — |', `| TODO | ${key} | — |`);
  const dir = project({ backlog: backlogMd({ rows: withRow('E1-1', mapped('OPS_CORE-42')) }) });
  writePlan(dir, DONE_PLAN, { tasks: 'E1-1' });
  const r = run(dir);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /warning: Task E1-1: delivered by/);
  assert.doesNotMatch(r.out, /Status TODO/);
  const lower = project({ backlog: backlogMd({ rows: withRow('E1-1', mapped('ops_core-42')) }) });
  writePlan(lower, DONE_PLAN, { tasks: 'E1-1' });
  const l = run(lower);
  assert.match(l.out, /but Status TODO/);
});

test('loadPlanTasks: quick-mode spec → null, non-Task id dropped; withdrawn Task skipped', () => {
  const dir = project();
  writePlan(dir, DONE_PLAN, { tasks: 'E1-1', spec: 'none (quick mode)' });
  writePlan(dir, '.agents/plans/done/139-filters.md', { tasks: '#139 (tracker issue, not a backlog Task)' });
  const plans = loadPlanTasks(dir);
  assert.deepEqual(plans.done.map((p) => [p.path, p.ids, p.spec]), [
    ['.agents/plans/done/139-filters.md', [], SPEC],
    [DONE_PLAN, ['E1-1'], null],
  ]);
  assert.deepEqual(staleTaskWarnings([task({ status: 'DONE', ref: DONE_PLAN })], plans), []);
  assert.deepEqual(staleTaskWarnings([task({ withdrawn: true })], plans), []);
});

test('loadPlanTasks: annotated ids keep their leading id; a later backtick is not the spec', () => {
  const dir = project();
  writePlan(dir, DONE_PLAN, { tasks: 'E1-1', spec: 'none (quick mode) — ticket `#158`' });
  writePlan(dir, '.agents/plans/active/e1-1-part-2.md', { tasks: '`E1-1` (umbrella), E1-2.' });
  const plans = loadPlanTasks(dir);
  assert.equal(plans.done[0].spec, null);
  assert.deepEqual(plans.active[0].ids, ['E1-1', 'E1-2']);
  assert.deepEqual(staleTaskWarnings([task({ status: 'WIP' })], plans), []);
});

test('CLI: no plans dir → no delivered-by warning; a done plan warns (exit 0) but never under --candidate', () => {
  const dir = project();
  assert.deepEqual(loadPlanTasks(dir), { done: [], active: [] });
  const clean = run(dir);
  assert.equal(clean.code, 0);
  assert.doesNotMatch(clean.out, /delivered by/);
  writePlan(dir, DONE_PLAN, { tasks: 'E1-1' });
  const stale = run(dir);
  assert.equal(stale.code, 0);
  assert.match(stale.out, /warning: Task E1-1: delivered by \.agents\/plans\/done\/e1-1-sign-in\.md but Status TODO/);
  const cand = writeCandidate(dir, backlogMd());
  const c = run(dir, '--candidate', cand);
  assert.equal(c.code, 0);
  assert.doesNotMatch(c.out, /delivered by/);
});

// ---------------------------------------------------------------------------------------------
// (Q) quality Tasks — .claude/skills/backlog/quality-tasks.md
// ---------------------------------------------------------------------------------------------

const BASE_EPICS = [
  '| E0 | Foundation | skeleton everything stands on | monolith is enough | 12 | — | — |',
  '| E1 | Ordering | first order placed (G-1) | users accept email confirmation | 16 | E0 | — |',
  '| E2 | Reporting | owners see totals | daily granularity suffices | 12 | E1 | — |',
];
const QUALITY_EPIC = '| E3 | Quality & upkeep | the committed scope ships audited | the audits run against the product as built | 40 | — | — |';
// Product P = 40 → n = 2; the prefix to 18 is E0-1…E1-2 (sinks E1-1, E1-2); the whole set's sinks are E1-1, E1-3, E2-1, E2-2.
const QUALITY_ROWS = [
  '| E3-1 | E3 | [upkeep:architecture-review] Run /architecture-review — occurrence 1 | tech | M | 4 | E1-1, E1-2 | MUST | — | — | TODO | — | — |',
  '| E3-2 | E3 | [upkeep:cleanup-workflow] Run /maintain:cleanup-workflow — occurrence 1 | tech | M | 4 | E1-1, E1-2, E3-1 | MUST | — | — | TODO | — | — |',
  '| E3-3 | E3 | [upkeep:architecture-review] Run /architecture-review — occurrence 2 | tech | M | 4 | E1-1, E1-3, E2-1, E3-2 | MUST | — | — | TODO | — | — |',
  '| E3-4 | E3 | [upkeep:cleanup-workflow] Run /maintain:cleanup-workflow — occurrence 2 | tech | M | 4 | E1-1, E1-3, E2-1, E3-3 | MUST | — | — | TODO | — | — |',
  '| E3-5 | E3 | [audit:security] Run /audit-security | tech | H | 8 | E1-1, E1-3, E2-1, E2-2 | MUST | — | — | TODO | — | — |',
  '| E3-6 | E3 | [audit:seo-geo] Run /seo-geo-audit | tech | H | 8 | E1-1, E1-3, E2-1, E2-2 | MUST | — | — | TODO | — | — |',
  '| E3-7 | E3 | [audit:wcag] Run /wcag-audit | tech | H | 8 | E1-1, E1-3, E2-1, E2-2 | MUST | — | — | TODO | — | — |',
];
const qepic = (pts) => QUALITY_EPIC.replace('| 40 |', `| ${pts} |`);
/** The backlog text of a quality fixture; `outOfScope` lines are appended under `## Consciously out of scope`. */
const qmd = (rows = QUALITY_ROWS, { epics = [...BASE_EPICS, QUALITY_EPIC], base = TASK_ROWS, outOfScope = [] } = {}) =>
  backlogMd({ rows: [...base, ...rows], epics, detail: 'structure' }).replace('- payments\n', ['- payments', ...outOfScope].join('\n') + '\n');
const quality = (rows = QUALITY_ROWS, opts = {}) => check(project({ backlog: qmd(rows, opts) }));
const qw = (res) => res.warnings.filter((w) => /quality|occurrence|\[(audit|upkeep):/.test(w));
const qrow = (id, cell) => QUALITY_ROWS.map((r) => (r.startsWith(`| ${id} |`) ? cell : r));
const qdrop = (rows, ...ids) => rows.filter((r) => !ids.some((id) => r.startsWith(`| ${id} |`)));
const auditError = (res, id) => res.errors.filter((e) => e.startsWith(`Task ${id} [audit:`));
const ALL_UNPLANNED = 'quality Tasks not planned: [audit:security], [audit:seo-geo], [audit:wcag], [upkeep:architecture-review], [upkeep:cleanup-workflow] — add them with /update-backlog (.claude/skills/backlog/quality-tasks.md); only [audit:seo-geo] and [audit:wcag] may be ruled out under ## Consciously out of scope';

test('audit:wcag names /wcag-audit', () => {
  assert.equal(QUALITY_MARKERS['audit:wcag'].command, '/wcag-audit');
});

test('quality: a fresh backlog with the full quality Epic raises no quality warning and no trace warning', () => {
  const res = quality();
  assert.deepEqual(res.errors, []);
  assert.deepEqual(qw(res), [], res.warnings.join('\n'));
  assert.ok(!res.warnings.some((w) => /^Task E3-\d+: tech Task with no trace/.test(w)), res.warnings.join('\n'));
  const base = check(project());
  assert.deepEqual(base.errors, []);
  assert.deepEqual(qw(base), [ALL_UNPLANNED], base.warnings.join('\n'));
});

test('quality: an open closing audit that misses a product sink is an error naming the sinks; WIP and DONE audits are not', () => {
  const short = (status) => qrow('E3-5', `| E3-5 | E3 | [audit:security] Run /audit-security | tech | H | 8 | E1-1, E1-3 | MUST | — | — | ${status} | — | — |`);
  const expected = 'Task E3-5 [audit:security]: a closing audit must wait for every live CORE/MUST product Task — add E2-1, E2-2 to Depends on';
  assert.deepEqual(quality(short('TODO')).errors, [expected]);
  assert.deepEqual(quality(short('BLOCKED')).errors, [expected]);
  assert.deepEqual(quality(short('WIP')).errors, []);
  assert.deepEqual(quality(short('DONE')).errors, []);

  // A withdrawn product Task is no work to wait for.
  const withdrawn = TASK_ROWS.map((r) => (r.startsWith('| E2-1 |') ? '| E2-1 | E2 | Report view (withdrawn) | story | H | 8 | E1-2 | MUST | reporting | FL-2.A1, BR-1 | DONE | — | — |' : r));
  assert.deepEqual(quality(QUALITY_ROWS, { base: withdrawn }).errors, []);

  // A path through DONE Tasks is no wait: a reopened E1-2 behind DONE E1-3 / E2-1 must be named.
  const reopened = TASK_ROWS.map((r) => (/^\| E(1-3|2-1) \|/.test(r) ? r.replace('| TODO |', '| DONE |') : r));
  const done = quality(QUALITY_ROWS, { base: reopened });
  assert.deepEqual(auditError(done, 'E3-5'), ['Task E3-5 [audit:security]: a closing audit must wait for every live CORE/MUST product Task — add E1-2 to Depends on'], done.errors.join('\n'));

  // A re-audit supersedes the earlier audit of its marker; the newest one is the one that must wait.
  const reaudit = (deps, status = 'TODO') => [...short('TODO'), `| E3-8 | E3 | [audit:security] Run /audit-security | tech | H | 8 | ${deps} | MUST | — | — | ${status} | — | — |`];
  const e48 = [...BASE_EPICS, qepic(48)];
  assert.deepEqual(quality(reaudit('E1-1, E1-3, E2-1, E2-2'), { epics: e48 }).errors, []);
  const late = quality(reaudit('E1-1'), { epics: e48 });
  assert.deepEqual(late.errors, ['Task E3-8 [audit:security]: a closing audit must wait for every live CORE/MUST product Task — add E1-3, E2-1, E2-2 to Depends on']);
  const fix = '| E2-3 | E2 | Report fix | story | M | 4 | E1-2 | MUST | reporting | FL-2.A1 | TODO | — | — |';
  const e2 = BASE_EPICS.map((e) => (e.startsWith('| E2 |') ? e.replace('| 12 |', '| 16 |') : e));
  const closed = quality(reaudit('E1-1, E1-3, E2-1, E2-2', 'DONE'), { base: [...TASK_ROWS, fix], epics: [...e2, qepic(48)] });
  assert.deepEqual(auditError(closed, 'E3-5'), [], closed.errors.join('\n'));
  assert.deepEqual(auditError(closed, 'E3-8'), [], closed.errors.join('\n'));
});

test('quality: the occurrence count follows max(2, ceil(P / 160)); unnumbered reminder Tasks are not counted', () => {
  const noE33 = qdrop(QUALITY_ROWS, 'E3-3').map((r) => (r.startsWith('| E3-4 |') ? r.replace('E2-1, E3-3', 'E2-1, E3-2') : r));
  const one = quality(noE33, { epics: [...BASE_EPICS, qepic(36)] });
  assert.deepEqual(one.errors, []);
  assert.deepEqual(qw(one), ['[upkeep:architecture-review]: 1 occurrence(s) planned, 2 expected for 40 CORE/MUST product points (one per 160, at least 2) — add or withdraw one with /update-backlog']);

  // Scaling: 280 bulk points + 40 = 320 → n = 2; one more M (324) → n = 3.
  const occurrences = QUALITY_ROWS.slice(0, 4);
  const bulk = (extraM) => [
    ...Array.from({ length: 17 }, (_, i) => `| E4-${i + 1} | E4 | Bulk ${i + 1} | tech | XH | 16 | E0-1 | MUST | — | AD-1 | TODO | — | — |`),
    ...Array.from({ length: 2 + extraM }, (_, i) => `| E4-${i + 18} | E4 | Bulk ${i + 18} | tech | M | 4 | E0-1 | MUST | — | AD-1 | TODO | — | — |`),
  ];
  const bulkEpic = (pts) => `| E4 | Bulk | bulk work | none | ${pts} | — | — |`;
  const at320 = quality(occurrences, { base: [...TASK_ROWS, ...bulk(0)], epics: [...BASE_EPICS, qepic(16), bulkEpic(280)] });
  assert.deepEqual(at320.errors, []);
  assert.ok(!at320.warnings.some((w) => /occurrence\(s\) planned/.test(w)), at320.warnings.join('\n'));
  const at324 = quality(occurrences, { base: [...TASK_ROWS, ...bulk(1)], epics: [...BASE_EPICS, qepic(16), bulkEpic(284)] });
  assert.deepEqual(at324.errors, []);
  assert.ok(at324.warnings.includes('[upkeep:architecture-review]: 2 occurrence(s) planned, 3 expected for 324 CORE/MUST product points (one per 160, at least 2) — add or withdraw one with /update-backlog'), at324.warnings.join('\n'));

  // A reminder's unnumbered Task neither counts nor needs prerequisites.
  const doneOcc = QUALITY_ROWS.map((r, i) => (i < 4 ? r.replace('| TODO |', '| DONE |') : r));
  const reminder = quality([...doneOcc, '| E3-8 | E3 | [upkeep:architecture-review] Run /architecture-review | tech | M | 4 | — | MUST | — | — | TODO | — | — |'], { epics: [...BASE_EPICS, qepic(44)] });
  assert.deepEqual(reminder.errors, []);
  assert.deepEqual(qw(reminder), [], reminder.warnings.join('\n'));
});

test('quality: an open numbered occurrence without Depends on warns', () => {
  const free = (status) => qrow('E3-1', `| E3-1 | E3 | [upkeep:architecture-review] Run /architecture-review — occurrence 1 | tech | M | 4 | — | MUST | — | — | ${status} | — | — |`);
  const open = quality(free('TODO'));
  assert.deepEqual(open.errors, []);
  assert.deepEqual(qw(open), ['Task E3-1 [upkeep:architecture-review]: occurrence 1 has no Depends on — it would be free on day one; place it after its share of the product work']);
  const done = quality(free('DONE'));
  assert.deepEqual(done.errors, []);
  assert.deepEqual(qw(done), [], done.warnings.join('\n'));
});

test('quality: a missing mandatory marker warns even when ruled out; a conditional one may be ruled out', () => {
  const conditionalOut = ['- [audit:seo-geo] — no public website', '- [audit:wcag] — no user interface'];
  const ruledRows = qdrop(QUALITY_ROWS, 'E3-6', 'E3-7');
  const ruledOpts = { epics: [...BASE_EPICS, qepic(24)], outOfScope: conditionalOut };
  const ruled = quality(ruledRows, ruledOpts);
  assert.deepEqual(ruled.errors, []);
  assert.ok(!ruled.warnings.some((w) => /quality Tasks not planned/.test(w)), ruled.warnings.join('\n'));
  assert.deepEqual(parseBacklog(qmd(ruledRows, ruledOpts)).ruledOut, ['audit:seo-geo', 'audit:wcag']);

  const noSecurity = quality(qdrop(QUALITY_ROWS, 'E3-5', 'E3-6', 'E3-7'), { epics: [...BASE_EPICS, qepic(16)], outOfScope: [...conditionalOut, '- [audit:security] — not needed'] });
  assert.deepEqual(noSecurity.errors, []);
  assert.deepEqual(noSecurity.warnings.filter((w) => /quality Tasks not planned/.test(w)), ['quality Tasks not planned: [audit:security] — add them with /update-backlog (.claude/skills/backlog/quality-tasks.md); only [audit:seo-geo] and [audit:wcag] may be ruled out under ## Consciously out of scope']);

  // A reminder's unnumbered Task alone does not plan the recurring command.
  const reminderOnly = qdrop(QUALITY_ROWS, 'E3-1', 'E3-3').map((r) => r.replace('E1-1, E1-2, E3-1', 'E1-1, E1-2').replace('E2-1, E3-3', 'E2-1, E3-2'));
  const reminder = quality([...reminderOnly, '| E3-8 | E3 | [upkeep:architecture-review] Run /architecture-review | tech | M | 4 | — | MUST | — | — | TODO | — | — |'], { epics: [...BASE_EPICS, qepic(36)] });
  assert.deepEqual(reminder.errors, []);
  assert.deepEqual(reminder.warnings.filter((w) => /quality Tasks not planned/.test(w)), ['quality Tasks not planned: [upkeep:architecture-review] — add them with /update-backlog (.claude/skills/backlog/quality-tasks.md); only [audit:seo-geo] and [audit:wcag] may be ruled out under ## Consciously out of scope']);
});

test('quality: off type/size/scope and unknown markers warn', () => {
  const resized = quality(qrow('E3-5', '| E3-5 | E3 | [audit:security] Run /audit-security | tech | M | 4 | E1-1, E1-3, E2-1, E2-2 | MUST | — | — | TODO | — | — |'), { epics: [...BASE_EPICS, qepic(36)] });
  assert.deepEqual(resized.errors, []);
  assert.ok(resized.warnings.includes('Task E3-5 [audit:security]: expected tech · H · MUST, found tech · M · MUST'), resized.warnings.join('\n'));
  const typo = quality(qrow('E3-5', '| E3-5 | E3 | [audit:securty] Run /audit-security | tech | H | 8 | E1-1, E1-3, E2-1, E2-2 | MUST | — | — | TODO | — | — |'));
  assert.deepEqual(typo.errors, []);
  assert.ok(typo.warnings.includes('Task E3-5: unknown quality marker [audit:securty] — use one of [audit:security], [audit:seo-geo], [audit:wcag], [upkeep:architecture-review], [upkeep:cleanup-workflow], [upkeep:refresh-brief], [regression:foundation], [regression:baseline], [regression:smoke]'), typo.warnings.join('\n'));
  const clean = quality();
  assert.ok(!clean.warnings.some((w) => /expected tech ·|unknown quality marker/.test(w)), clean.warnings.join('\n'));
});

test('quality: CORE minimality ignores quality consumers', () => {
  const flags = '| E0-3 | E0 | Feature flags | tech | M | 4 | E0-1 | CORE | platform-core | AD-1 | TODO | — | — |';
  const e0 = BASE_EPICS.map((e) => (e.startsWith('| E0 |') ? e.replace('| 12 |', '| 16 |') : e));
  const audits = QUALITY_ROWS.map((r) => (/^\| E3-[567] \|/.test(r) ? r.replace('| E1-1, E1-3, E2-1, E2-2 |', '| E0-3, E1-1, E1-3, E2-1, E2-2 |') : r));
  const res = quality(audits, { base: [...TASK_ROWS, flags], epics: [...e0, QUALITY_EPIC] });
  assert.deepEqual(res.errors, []);
  assert.ok(res.warnings.includes('Task E0-3: CORE, but nothing outside CORE depends on it — candidate to leave CORE'), res.warnings.join('\n'));
  assert.ok(!res.warnings.some((w) => /Task E0-[12]: CORE, but/.test(w)), res.warnings.join('\n'));
});

test('quality: reminder Tasks for every upkeep id need no trace and raise no quality warning', () => {
  const rows = [
    ...QUALITY_ROWS,
    '| E3-8 | E3 | [upkeep:refresh-brief] Run /maintain:refresh-brief | tech | M | 4 | — | MUST | — | — | TODO | — | — |',
    '| E3-9 | E3 | [upkeep:cleanup-workflow] Run /maintain:cleanup-workflow | tech | M | 4 | — | MUST | — | — | TODO | — | — |',
    '| E3-10 | E3 | [upkeep:architecture-review] Run /architecture-review | tech | M | 4 | — | MUST | — | — | TODO | — | — |',
  ];
  const res = quality(rows, { epics: [...BASE_EPICS, qepic(52)] });
  assert.deepEqual(res.errors, []);
  assert.deepEqual(qw(res), [], res.warnings.join('\n'));
  assert.ok(!res.warnings.some((w) => /^Task E3-(8|9|10): tech Task with no trace/.test(w)), res.warnings.join('\n'));
});

test('quality: a tech Task without a marker and no trace still warns', () => {
  const res = quality([...QUALITY_ROWS, '| E3-8 | E3 | Run the brief refresh | tech | M | 4 | — | MUST | — | — | TODO | — | — |'], { epics: [...BASE_EPICS, qepic(44)] });
  assert.ok(res.warnings.includes('Task E3-8: tech Task with no trace (AD-n / NFR-n)'), res.warnings.join('\n'));
});

test('quality: an unknown upkeep id is neither recognized nor trace-exempt', () => {
  const res = quality([...QUALITY_ROWS, '| E3-8 | E3 | [upkeep:foo] Run /foo | tech | M | 4 | — | MUST | — | — | TODO | — | — |'], { epics: [...BASE_EPICS, qepic(44)] });
  assert.ok(res.warnings.includes('Task E3-8: unknown quality marker [upkeep:foo] — use one of [audit:security], [audit:seo-geo], [audit:wcag], [upkeep:architecture-review], [upkeep:cleanup-workflow], [upkeep:refresh-brief], [regression:foundation], [regression:baseline], [regression:smoke]'), res.warnings.join('\n'));
  assert.ok(res.warnings.includes('Task E3-8: tech Task with no trace (AD-n / NFR-n)'), res.warnings.join('\n'));
});

test('quality: a refresh-brief reminder is never required and plans nothing', () => {
  const res = quality(['| E3-1 | E3 | [upkeep:refresh-brief] Run /maintain:refresh-brief | tech | M | 4 | — | MUST | — | — | TODO | — | — |'], { epics: [...BASE_EPICS, qepic(4)] });
  assert.deepEqual(res.errors, []);
  assert.deepEqual(qw(res), [ALL_UNPLANNED], res.warnings.join('\n'));
});

// ---------------------------------------------------------------------------------------------
// (R) regression — .claude/skills/backlog/quality-tasks.md → Regression
// ---------------------------------------------------------------------------------------------

/** A Shop project with `acs` in its Epic files; `adopted` writes `.claude/regression.json`, `surface` the profile's `app_surface`. */
function regProject({ acs = ACS, backlog, adopted = true, surface, discovery = DISCOVERY, detail = 'full', rows = TASK_ROWS } = {}) {
  const md = backlog ?? backlogMd({ rows, detail });
  const dir = project({ backlog: md, epicFiles: epicFilesFor(md, { acs }), discovery });
  if (adopted || surface) fs.mkdirSync(path.join(dir, '.claude'), { recursive: true });
  if (adopted) fs.writeFileSync(path.join(dir, '.claude', 'regression.json'), '{"version":1,"catalog":{}}');
  if (surface) fs.writeFileSync(path.join(dir, '.claude', 'project-profile.json'), JSON.stringify({ schema: 1, app_surface: surface }));
  return dir;
}
const regErrors = (res) => res.errors.filter((e) => e.startsWith(REGRESSION_TAG_PREFIX));
const regWarnings = (res) => res.warnings.filter((w) => /regression|\[reg /.test(w));
const ZERO_TAGS = 'regression adopted (.claude/regression.json) but no criterion carries a [reg P0|P1|P2] tag — /setup:create-backlog tags them';
const FL1_NO_P0 = 'regression tag: FL-1 (critical flow): no [reg P0] criterion on the Tasks that trace it (E1-1, E1-2, E1-3)';
/** `ACS` with the text after `- **<id>** — ` rewritten by `edits[id](text)`. */
const regAcs = (edits) => ACS.split('\n').map((line) => {
  const m = /^- \*\*(E\d+-\d+\.AC\d+)\*\* — (.*)$/.exec(line);
  return m && edits[m[1]] ? `- **${m[1]}** — ${edits[m[1]](m[2])}` : line;
}).join('\n');
const lead = (tag) => (text) => `${tag} ${text}`;
const FOUNDATION = '| E3-8 | E3 | [regression:foundation] Set up the regression run | tech | H | 8 | E1-1, E1-3, E2-1, E2-2 | MUST | — | — | TODO | — | — |';
const baseline = (k) => `| E3-${8 + k} | E3 | [regression:baseline] Write the regression baseline — part ${k} | tech | H | 8 | E3-8, E1-1, E1-3, E2-1, E2-2 | MUST | — | — | TODO | — | — |`;
/** A structure-mode quality backlog (no criteria checks) in a project with the given regression state. */
const regQuality = (rows, { adopted = true, surface, ...opts } = {}) => check(regProject({ backlog: qmd(rows, opts), adopted, surface }));

test('regression: regressionTag parses the leading tag after any separator', () => {
  const t = regressionTag;
  assert.equal(t('— [reg P0] x').priority, 'P0');
  assert.equal(t(': [reg P1] x').priority, 'P1');
  assert.equal(t('– [reg P2] x').priority, 'P2');
  assert.equal(t('[reg P1] x').problem, null);
  assert.deepEqual([t('Given x').priority, t('Given x').problem], [null, null]);
  assert.match(t('[reg p0] x').problem, /^malformed tag "\[reg p0\]" — use \[reg P0\], \[reg P1\] or \[reg P2\]$/);
  assert.equal(t('x [reg P1]').problem, 'the tag must lead the criterion text');
  assert.equal(t('[reg P0] [reg P1] x').problem, 'more than one regression tag');
  assert.equal(t('[reg P0]').problem, 'a tag with no criterion text');
  assert.deepEqual([t('`[reg P0]` x').priority, t('`[reg P0]` x').problem], [null, null]);
  const w = t('(withdrawn) [reg P0] x');
  assert.deepEqual([w.withdrawn, w.problem], [true, null]);
  assert.equal(t('[reg P0]Given x').problem, 'the tag must be followed by a space');
  assert.match(t('[regression P0] x').problem ?? '', /^malformed tag "\[regression P0\]"/);
  assert.match(t('[reg: P0] x').problem ?? '', /^malformed tag "\[reg: P0\]"/);
  // The `[regression:<id>]` marker exclusion does not reach the short form: `[reg:P0]` is a malformed tag.
  assert.match(t('[reg:P0] x').problem ?? '', /^malformed tag "\[reg:P0\]"/);
  assert.match(t('[reg:p1] x').problem ?? '', /^malformed tag "\[reg:p1\]"/);
  // A Markdown link label is prose, not a tag.
  assert.deepEqual([t('Given a run, the user opens the [regression report](/r)').priority, t('Given a run, the user opens the [regression report](/r)').problem], [null, null]);
  assert.equal(t('[reg P0] Given a run, the user opens the [regression report](/r)').priority, 'P0');
  assert.deepEqual([t('see [regression:foundation] x').priority, t('see [regression:foundation] x').problem], [null, null]);
  assert.deepEqual([t('the [region] x').priority, t('the [region] x').problem], [null, null]);
  // The tag sits between two spans; the triple run inside the double-backtick span does not close it.
  assert.match(t('Show ``foo```bar`` then [reg p0] and `x`').problem ?? '', /^malformed tag "\[reg p0\]"/);
  // An unclosed run makes the rest a span.
  assert.deepEqual([t('Run ` then [reg p0] x').priority, t('Run ` then [reg p0] x').problem], [null, null]);
});

test('regression: a malformed or misplaced tag is an error naming the criterion when adopted', () => {
  const acs = regAcs({ 'E1-2.AC1': lead('[reg p0]'), 'E1-2.AC2': (s) => `${s} [reg P1]` });
  const res = check(regProject({ acs }));
  assert.deepEqual(regErrors(res).filter((e) => e.startsWith('regression tag: E1-2')), [
    'regression tag: E1-2.AC1: malformed tag "[reg p0]" — use [reg P0], [reg P1] or [reg P2]',
    'regression tag: E1-2.AC2: the tag must lead the criterion text',
  ]);
});

test('regression: without regression.json no tag rule and no marker rule fires', () => {
  const acs = regAcs({ 'E1-2.AC1': lead('[reg p0]'), 'E1-2.AC2': (s) => `${s} [reg P1]`, 'E1-3.AC1': lead('[regression P0]') });
  for (const surface of ['none', undefined]) {
    const res = check(regProject({ acs, adopted: false, surface }));
    assert.deepEqual(regErrors(res), [], res.errors.join('\n'));
    assert.deepEqual(regWarnings(res), [], res.warnings.join('\n'));
  }
  const rows = [...QUALITY_ROWS, FOUNDATION.replace('| H | 8 |', '| M | 4 |'), baseline(1), baseline(2), baseline(3), baseline(4)];
  for (const surface of ['none', undefined]) {
    const res = regQuality(rows, { adopted: false, surface, epics: [...BASE_EPICS, qepic(76)] });
    assert.deepEqual(res.errors, []);
    assert.deepEqual(regWarnings(res), [], res.warnings.join('\n'));
  }
});

test('regression: [regression P0] is an error even when the flow is covered', () => {
  const acs = regAcs({ 'E1-1.AC1': lead('[reg P0]'), 'E1-2.AC1': lead('[regression P0]'), 'E1-2.AC2': lead('[reg: P0]') });
  const res = check(regProject({ acs }));
  assert.deepEqual(regErrors(res), [
    'regression tag: E1-2.AC1: malformed tag "[regression P0]" — use [reg P0], [reg P1] or [reg P2]',
    'regression tag: E1-2.AC2: malformed tag "[reg: P0]" — use [reg P0], [reg P1] or [reg P2]',
  ]);
});

test('regression: zero tags — critical-flow error plus the zero-tag warning', () => {
  const res = check(regProject());
  assert.deepEqual(regErrors(res), [FL1_NO_P0]);
  assert.ok(res.warnings.includes(ZERO_TAGS), res.warnings.join('\n'));
  assert.ok(!res.errors.some((e) => /FL-2/.test(e)), res.errors.join('\n'));
});

test('regression: partial tags — only the untagged critical flow errs', () => {
  const discovery = DISCOVERY.replace('## Business rules', '### FL-3 — Pay\n\n**Critical:** yes\n\n- **FL-3.A1** — Pay the order\n\n## Business rules');
  const rows = withRow('E2-1', '| E2-1 | E2 | Report view | story | H | 8 | E1-2 | MUST | reporting | FL-2.A1, FL-3.A1, BR-1 | TODO | — | — |');
  const res = check(regProject({ discovery, rows, acs: regAcs({ 'E1-1.AC1': lead('[reg P0]') }) }));
  assert.deepEqual(regErrors(res), ['regression tag: FL-3 (critical flow): no [reg P0] criterion on the Tasks that trace it (E2-1)']);
  assert.ok(!res.warnings.includes(ZERO_TAGS), res.warnings.join('\n'));
});

test('regression: fully tagged backlog is clean', () => {
  const res = check(regProject({ acs: regAcs({ 'E1-2.AC1': lead('[reg P0]'), 'E1-2.AC2': lead('[reg P2]') }) }));
  assert.deepEqual(regErrors(res), [], res.errors.join('\n'));
  assert.ok(!res.warnings.includes(ZERO_TAGS), res.warnings.join('\n'));
});

test('regression: structure backlog checks tag form only', () => {
  const clean = check(regProject({ detail: 'structure' }));
  assert.deepEqual(regErrors(clean), [], clean.errors.join('\n'));
  assert.ok(!clean.warnings.includes(ZERO_TAGS), clean.warnings.join('\n'));
  const bad = check(regProject({ detail: 'structure', acs: regAcs({ 'E1-2.AC1': lead('[reg p0]') }) }));
  assert.deepEqual(regErrors(bad), ['regression tag: E1-2.AC1: malformed tag "[reg p0]" — use [reg P0], [reg P1] or [reg P2]']);
});

test('regression: markers planned, ruled out and missing', () => {
  const NOT_PLANNED = 'regression Tasks not planned: [regression:foundation], [regression:baseline] — add them with /update-backlog (.claude/skills/backlog/quality-tasks.md → Regression)';
  const RULED_OUT = 'regression adopted (.claude/regression.json): the rule-out of [regression:foundation] under ## Consciously out of scope does not count — plan the regression Tasks';
  const NEITHER = 'regression neither planned nor ruled out — app_surface web and no .claude/regression.json: plan [regression:foundation] and [regression:baseline], or rule out [regression:foundation] under ## Consciously out of scope (.claude/skills/backlog/quality-tasks.md → Regression)';
  const ruleOut = ['- [regression:foundation] — regression not adopted (no .claude/regression.json); run /setup:regression, then /setup:create-backlog tags the criteria and /update-backlog adds the Tasks'];
  const plain = { epics: [...BASE_EPICS, QUALITY_EPIC] };

  const planned = regQuality([...QUALITY_ROWS, FOUNDATION, baseline(1)], { epics: [...BASE_EPICS, qepic(56)] });
  assert.deepEqual(planned.errors, []);
  assert.deepEqual(regWarnings(planned), [], planned.warnings.join('\n'));

  assert.deepEqual(regWarnings(regQuality(QUALITY_ROWS, plain)), [NOT_PLANNED]);
  assert.deepEqual(regWarnings(regQuality(QUALITY_ROWS, { ...plain, outOfScope: ruleOut })), [NOT_PLANNED, RULED_OUT]);
  assert.deepEqual(regWarnings(regQuality(QUALITY_ROWS, { ...plain, adopted: false, surface: 'web', outOfScope: ruleOut })), []);
  assert.deepEqual(regWarnings(regQuality(QUALITY_ROWS, { ...plain, adopted: false, surface: 'web' })), [NEITHER]);
  assert.deepEqual(regWarnings(regQuality(QUALITY_ROWS, { ...plain, adopted: false, surface: 'none' })), []);
  assert.deepEqual(regWarnings(regQuality(QUALITY_ROWS, { ...plain, adopted: false })), []);

  const four = regQuality([...QUALITY_ROWS, FOUNDATION, baseline(1), baseline(2), baseline(3), baseline(4)], { epics: [...BASE_EPICS, qepic(80)] });
  assert.deepEqual(regWarnings(four), ['[regression:baseline]: 4 live Tasks planned, at most 3']);

  const xh = regQuality([...QUALITY_ROWS, FOUNDATION.replace('| H | 8 |', '| XH | 16 |'), baseline(1)], { epics: [...BASE_EPICS, qepic(64)] });
  assert.deepEqual(regWarnings(xh), [], xh.warnings.join('\n'));
  const m = regQuality([...QUALITY_ROWS, FOUNDATION.replace('| H | 8 |', '| M | 4 |'), baseline(1)], { epics: [...BASE_EPICS, qepic(52)] });
  assert.deepEqual(regWarnings(m), ['Task E3-8 [regression:foundation]: expected tech · H or XH · MUST, found tech · M · MUST']);
});

test('regression: regression markers count as known quality markers', () => {
  const res = regQuality([...QUALITY_ROWS, FOUNDATION, baseline(1)], { epics: [...BASE_EPICS, qepic(56)] });
  assert.ok(!res.warnings.some((w) => /^Task E3-(8|9): (tech Task with no trace|unknown quality marker)/.test(w)), res.warnings.join('\n'));
});

// ---------------------------------------------------------------------------------------------
// Review gate (`--review-gate`): the review fingerprint, the states and the recorded skip
// ---------------------------------------------------------------------------------------------

const E0_2 = '| E0-2 | E0 | Auth skeleton | tech | M | 4 | E0-1 | CORE | authn | AD-2, NFR-1 | TODO | — | — |';
const backlogFile = (dir) => path.join(dir, '.agents', 'backlog.md');
const readBacklog = (dir) => fs.readFileSync(backlogFile(dir), 'utf8');
const withLine = (md, line) => md.replace(/^(\*\*Date:\*\*.*)$/m, `$1\n${line}`);
const reviewLine = (hash) => `**Last check:** 2026-11-29 · mode: detail · scope: all · verdict: ship · backlog sha256: ${hash}`;
const PLACEHOLDER = '**Last check:** — (written by `/check-backlog`, always on its own line)';
const SKIP_FIELD = / · unchecked: \d{4}-\d{2}-\d{2} by .+ via \/setup:delivery-plan$/m;

/** A project with a recorded review baseline (a whole detail ship review through the recorder). */
function reviewedProject() {
  const dir = project();
  const r = record(dir);
  assert.ok(r.out.includes('Baseline: recorded'), r.out);
  return dir;
}

test('review fingerprint ignores Status, Jira and Ref cells', () => {
  const md = backlogMd();
  const files = epicFilesFor(md);
  const base = reviewFingerprint(md, files);
  const same = [
    md.replace(E0_2, E0_2.replace('| TODO | — | — |', '| DONE | — | — |')),
    md.replace(E0_2, E0_2.replace('| TODO | — | — |', '| TODO | PROJ-9 | — |')),
    md.replace(E0_2, E0_2.replace('| TODO | — | — |', '| TODO | — | .agents/specs/x.md |')),
    md.replace('| monolith is enough | 12 | — | — |', '| monolith is enough | 12 | — | PROJ-1 |'),
  ];
  for (const edited of same) {
    assert.notEqual(edited, md, 'the edit applied');
    assert.equal(reviewFingerprint(edited, files), base, 'a tracking-cell edit keeps the review fingerprint');
  }
  const changed = [
    md.replace(E0_2, E0_2.replace('| M | 4 |', '| H | 8 |')),
    md.replace(E0_2, E0_2.replace('Auth skeleton', 'Auth core')),
    md.replace('| E1-1 | E1 | Sign in | story | M | 4 | E0-2 |', '| E1-1 | E1 | Sign in | story | M | 4 | E0-1 |'),
  ];
  for (const edited of changed) {
    assert.notEqual(edited, md, 'the edit applied');
    assert.notEqual(reviewFingerprint(edited, files), base, 'a content edit changes the review fingerprint');
  }
  const done = md.replace(E0_2, E0_2.replace('| TODO |', '| DONE |'));
  assert.notEqual(backlogFingerprint(done, files), backlogFingerprint(md, files), 'the plan header hash stays status-sensitive');
});

test('--review-gate refuses a backlog with no review and names /check-backlog', () => {
  const dir = project();
  const before = readBacklog(dir);
  const r = run(dir, '--review-gate', '/github-sync');
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, /backlog review: none — run \/check-backlog before \/github-sync/);
  assert.equal(readBacklog(dir), before, 'the refusal writes nothing');
  fs.writeFileSync(backlogFile(dir), withLine(before, PLACEHOLDER));
  const placeholder = run(dir, '--review-gate', '/github-sync');
  assert.equal(placeholder.code, 1, placeholder.out);
  assert.match(placeholder.out, /backlog review: none/);
  assert.equal(reviewState(readBacklog(dir), [], { root: dir }).state, 'none');
});

test('--review-gate passes a fresh review and refuses a structural change', () => {
  const dir = reviewedProject();
  const fresh = run(dir, '--review-gate', '/setup:delivery-plan');
  assert.equal(fresh.code, 0, fresh.out);
  assert.match(fresh.out, /backlog review: fresh — baseline \d{4}-\d{2}-\d{2}/);
  fs.writeFileSync(backlogFile(dir), readBacklog(dir).replace(E0_2, E0_2.replace('| TODO |', '| DONE |')));
  assert.equal(run(dir, '--review-gate', '/setup:delivery-plan').code, 0, 'a Status-only edit keeps the review fresh');
  fs.writeFileSync(backlogFile(dir), readBacklog(dir).replace('Auth skeleton', 'Auth core'));
  const stale = run(dir, '--review-gate', '/setup:delivery-plan');
  assert.equal(stale.code, 1, stale.out);
  assert.match(stale.out, /backlog review: stale — run \/check-backlog before \/setup:delivery-plan/);
});

test('--review-gate refuses a partial review', () => {
  const dir = project();
  assert.ok(record(dir, { scope: 'since D-4', tasks: 'E1-1' }).out.includes('Baseline: none'));
  const r = run(dir, '--review-gate', '/jira sync');
  assert.equal(r.code, 1, r.out);
  assert.ok(r.out.includes('backlog review: none — no review baseline'), r.out);
});

test('--review-gate --unchecked records the skip and keeps the hash', () => {
  const dir = project();
  fs.writeFileSync(backlogFile(dir), withLine(readBacklog(dir), reviewLine('000000000000')));
  const skipped = run(dir, '--review-gate', '/setup:delivery-plan', '--unchecked');
  assert.equal(skipped.code, 0, skipped.out);
  assert.match(skipped.out, /backlog review: none — skipped on record: unchecked: /);
  const line = () => readBacklog(dir).split('\n').find((l) => l.startsWith('**Last check:**'));
  assert.match(line(), SKIP_FIELD);
  assert.match(line(), / · backlog sha256: 000000000000 · unchecked: /, 'the recorded hash is unchanged');
  assert.equal(run(dir, '--review-gate', '/setup:delivery-plan').code, 1, 'still stale without --unchecked');
  assert.equal(run(dir, '--review-gate', '/setup:delivery-plan', '--unchecked').code, 0);
  assert.equal(line().split('unchecked:').length - 1, 1, 'a second skip replaces the field');

  const bare = project();
  assert.equal(run(bare, '--review-gate', '/setup:delivery-plan', '--unchecked').code, 0);
  const lines = readBacklog(bare).split('\n');
  const at = lines.findIndex((l) => l.startsWith('**Date:**'));
  assert.match(lines[at + 1], /^\*\*Last check:\*\* — · unchecked: \d{4}-\d{2}-\d{2} by .+ via \/setup:delivery-plan$/);

  const fresh = reviewedProject();
  const before = readBacklog(fresh);
  assert.equal(run(fresh, '--review-gate', '/setup:delivery-plan', '--unchecked').code, 0);
  assert.equal(readBacklog(fresh), before, 'a fresh review records no skip');

  const crlf = withLine(backlogMd(), reviewLine('000000000000')).replace(/\n/g, '\r\n');
  const out = recordUnchecked(crlf, { date: '2026-11-29', who: 'x', command: '/jira sync' });
  assert.ok(out.includes(`${reviewLine('000000000000')} · unchecked: 2026-11-29 by x via /jira sync\r\n`), 'CRLF kept');
  assert.equal(out.replace(/\r\n/g, '').includes('\n'), false, 'no bare LF');
});

test('--review-gate refusal says rerun the same command with --unchecked appended', () => {
  const msg = reviewGateMessage('stale', '/jira sync');
  assert.ok(msg.includes('or rerun the same command with --unchecked appended'), msg);
  assert.ok(!msg.includes('/jira sync --unchecked'), 'the invocation is never rebuilt');
});

test('--review-gate refuses a legacy backlog with its regeneration hint and writes nothing', () => {
  const dir = project({ backlog: LEGACY_BACKLOG });
  for (const extra of [[], ['--unchecked']]) {
    const r = run(dir, '--review-gate', '/github-sync', ...extra);
    assert.equal(r.code, 1, r.out);
    assert.match(r.out, /legacy WP backlog — regenerate with \/setup:create-backlog/);
    assert.equal(readBacklog(dir), LEGACY_BACKLOG);
  }
  const pre = run(project({ backlog: PRE_SCOPE_BACKLOG }), '--review-gate', '/github-sync', '--unchecked');
  assert.equal(pre.code, 1, pre.out);
  assert.ok(pre.out.includes(PRE_SCOPE_MESSAGE), pre.out);
});

test('review gate: a live COULD backlog is refused before freshness, with or without --unchecked', () => {
  const dir = shop({ rows: couldRows() });
  assert.ok(record(dir).out.includes('Baseline: recorded'), 'a fresh baseline for exactly this content');
  const before = readBacklog(dir);
  for (const extra of [[], ['--unchecked']]) {
    const r = run(dir, '--review-gate', '/github-sync', ...extra);
    assert.equal(r.code, 1, r.out);
    assert.ok(r.out.includes(COULD_RETIRED), r.out);
    assert.equal(readBacklog(dir), before, 'no unchecked: record');
  }
});

test('review: a baseline recorded before outText stays fresh', () => {
  // E1-1's criterion carries an [internal] span, so its outText differs from its text. The pinned
  // unit hash is the one the checker recorded before outText existed: the review hash must not see it.
  const dir = shop({ acs: ACS.replace('then a session is issued.', 'then a session is issued [internal] see the auth note.') });
  assert.ok(record(dir).out.includes('Baseline: recorded'));
  const stored = JSON.parse(fs.readFileSync(path.join(dir, '.agents', 'backlog', 'review-baseline.json'), 'utf8'));
  assert.equal(stored.units.tasks['E1-1'], 'fede70667b87');
  assert.equal(run(dir, '--review-gate', '/github-sync').code, 0);
});

test('--review-gate usage errors', () => {
  const dir = project();
  const before = readBacklog(dir);
  const cases = [
    ['--review-gate'],
    ['--unchecked'],
    ['--review-gate', '/github-sync', '--candidate', writeCandidate(dir, backlogMd())],
    ['--review-gate', '/other'],
    ['--review-gate', '/github-sync\n## injected', '--unchecked'],
  ];
  for (const c of cases) {
    const r = run(dir, ...c);
    assert.equal(r.code, 2, `${c.join(' ')} → ${r.out}`);
    assert.equal(readBacklog(dir), before);
  }
});

test('--review-gate is exclusive with the other operation modes', () => {
  const dir = project();
  const before = readBacklog(dir);
  for (const c of [['--system-only'], ['--fingerprint'], ['--write'], ['--json'], ['--next-ids'], ['--chains'], ['--impact', 'x']]) {
    const r = run(dir, '--review-gate', '/github-sync', ...c);
    assert.equal(r.code, 2, `${c.join(' ')} → ${r.out}`);
    assert.match(r.out, /--review-gate takes only --root and --unchecked/);
    assert.equal(readBacklog(dir), before);
  }
});

test('--review-gate --unchecked names the git user and refuses during a pending update', () => {
  const dir = project();
  spawnSync('git', ['init', '-q', dir]);
  spawnSync('git', ['-C', dir, 'config', 'user.name', 'gate-tester']);
  fs.writeFileSync(backlogFile(dir), withLine(readBacklog(dir), reviewLine('000000000000')));
  const env = { ...process.env, USER: 'someone-else' };
  const gate = (...flags) => {
    const r = spawnSync(process.execPath, [SCRIPT, '--root', dir, '--review-gate', '/setup:delivery-plan', ...flags], { encoding: 'utf8', env });
    return { code: r.status, out: r.stdout + r.stderr };
  };
  assert.equal(gate('--unchecked').code, 0);
  assert.match(readBacklog(dir), / · unchecked: \d{4}-\d{2}-\d{2} by gate-tester via \/setup:delivery-plan$/m);

  const stale = withLine(backlogMd(), reviewLine('000000000000'));
  fs.writeFileSync(backlogFile(dir), stale);
  const pending = path.join(dir, '.agents', '.pending-update');
  fs.mkdirSync(pending);
  const building = gate('--unchecked');
  assert.equal(building.code, 1, building.out);
  assert.match(building.out, /an \/update-backlog candidate build is in progress or was interrupted before its manifest/);
  assert.equal(readBacklog(dir), stale);
  fs.writeFileSync(path.join(pending, 'manifest.json'), '{}\n');
  const interrupted = gate('--unchecked');
  assert.equal(interrupted.code, 1, interrupted.out);
  assert.match(interrupted.out, /an interrupted \/update-backlog is pending — rerun \/update-backlog first/);
  assert.equal(readBacklog(dir), stale);
});

test('reviewState reads only the review fields', () => {
  const md = backlogMd();
  const files = epicFilesFor(md);
  const fp = reviewFingerprint(md, files);
  const tail = withLine(md, `${reviewLine('000000000000')} · unchecked: 2026-11-29 by x · backlog sha256: ${fp} via /jira sync`);
  assert.equal(reviewState(tail, files).recorded, '000000000000', 'audit text is not review metadata');
  assert.equal(reviewState(withLine(md, reviewLine(`${fp}0`)), files).recorded, null, 'a 13-hex value is no hash field');
  assert.equal(reviewState(withLine(md, reviewLine(fp)), files).recorded, fp);
  assert.equal(reviewState(withLine(md, reviewLine(fp)), files).state, 'none', 'no root, no baseline');
});

test('skipReview keeps a cell written after the caller read the backlog', () => {
  const dir = project();
  fs.writeFileSync(backlogFile(dir), withLine(readBacklog(dir), reviewLine('000000000000')));
  const md = readBacklog(dir);
  fs.writeFileSync(backlogFile(dir), md.replace(E0_2, E0_2.replace('| TODO |', '| DONE |')));
  const r = skipReview(dir, backlogFile(dir), '/jira send');
  assert.equal(r.ok, true);
  const after = readBacklog(dir);
  assert.ok(after.includes(E0_2.replace('| TODO |', '| DONE |')), 'the cell written meanwhile survives');
  assert.match(after, / · unchecked: \d{4}-\d{2}-\d{2} by .+ via \/jira send$/m);
});

test('a skip on a never-reviewed backlog never reads as fresh', () => {
  const dir = project();
  const { md, epicFiles: files } = readBacklogFiles(backlogFile(dir));
  const fp = reviewFingerprint(md, files);
  fs.writeFileSync(backlogFile(dir), withLine(md, `${PLACEHOLDER} · unchecked: 2026-11-29 by x · backlog sha256: ${fp} via /jira sync`));
  assert.equal(reviewState(readBacklog(dir), files, { root: dir }).state, 'none');
  assert.equal(run(dir, '--review-gate', '/jira sync').code, 1);
});

test('the header Last check line is the one read and written', () => {
  const example = '```\n**Last check:** 2026-11-29 · mode: detail · scope: all · verdict: ship · backlog sha256: 0123456789ab\n```';
  const md = backlogMd().replace('## Open questions\n- none', `## Open questions\n${example}`);
  const dir = project({ backlog: md });
  const { epicFiles: files } = readBacklogFiles(backlogFile(dir));
  assert.equal(reviewState(md, files, { root: dir }).recorded, null, 'a body example is content');
  assert.equal(run(dir, '--review-gate', '/setup:delivery-plan', '--unchecked').code, 0);
  const after = readBacklog(dir);
  const lines = after.split('\n');
  assert.match(lines[lines.findIndex((l) => l.startsWith('**Date:**')) + 1], SKIP_FIELD);
  assert.ok(after.includes(example), 'the fenced example stays byte-identical');
});

// ---------------------------------------------------------------------------------------------
// Mockups — the design set of /check-backlog K13 (`--mockups`) and the `**Mockups:**` tie line
// ---------------------------------------------------------------------------------------------

const READY = '.agents/specs/design/Ready';
/** Put `**Mockups:** <line>` right under each named Task heading of an Epic-file set. */
const tieFiles = (files, ties) => files.map((f) => ({
  ...f,
  text: Object.entries(ties).reduce((text, [id, line]) => text.replace(new RegExp(`^(## ${id} — [^\\n]*)$`, 'm'), `$1\n**Mockups:** ${line}`), f.text),
}));
const tied = (ties, md = backlogMd()) => project({ backlog: md, epicFiles: tieFiles(epicFilesFor(md), ties) });
function touch(dir, rel, body = '<p>x</p>') {
  fs.mkdirSync(path.dirname(path.join(dir, rel)), { recursive: true });
  fs.writeFileSync(path.join(dir, rel), body);
}

test('--mockups: lists the reference dir and tied paths with their live Tasks', () => {
  const md = backlogMd({ rows: withRow('E2-2', '| E2-2 | E2 | Report export (withdrawn) | story | M | 4 | E0-1 | COULD | — | FL-2.A1 | TODO | — | — |') });
  const dir = tied({
    'E1-2': `\`${READY}/a/List.html\`, docs/extra/Flow.webp`,
    'E1-3': `${READY}/a/List.html`,
    'E2-2': `${READY}/a/shot.png`,
  }, md);
  touch(dir, `${READY}/a/List.html`);
  touch(dir, `${READY}/a/shot.png`, 'png');
  touch(dir, `${READY}/a/tokens.css`, 'a{}');
  touch(dir, 'docs/extra/Flow.webp', 'webp');
  assert.deepEqual(runJson(dir, '--mockups'), {
    dir: READY,
    mockups: [
      { path: `${READY}/a/List.html`, tasks: ['E1-2', 'E1-3'] },
      { path: `${READY}/a/shot.png`, tasks: [] },
      { path: 'docs/extra/Flow.webp', tasks: ['E1-2'] },
    ],
    external: [],
    rejected: [],
    skipped: [],
  });
  const other = runJson(dir, '--mockups', '--dir', 'docs/extra');
  assert.equal(other.dir, 'docs/extra');
  assert.deepEqual(other.mockups.map((m) => m.path), [`${READY}/a/List.html`, 'docs/extra/Flow.webp']);
});

test('--mockups: rejects a missing, escaping, directory or unsupported tied path with its reason and a warning', () => {
  const dir = tied({ 'E1-2': `gone.html, ../outside.html, link.html, ${READY}/sub, docs/spec.pdf` });
  fs.writeFileSync(path.join(path.dirname(dir), 'outside.html'), '<p>out</p>');
  const away = fs.mkdtempSync(path.join(os.tmpdir(), 'mockup-outside-'));
  fs.writeFileSync(path.join(away, 'target.html'), '<p>x</p>');
  fs.symlinkSync(path.join(away, 'target.html'), path.join(dir, 'link.html'));
  fs.mkdirSync(path.join(dir, READY, 'sub'), { recursive: true });
  touch(dir, 'docs/spec.pdf', 'pdf');
  const out = runJson(dir, '--mockups');
  const rows = [
    ['gone.html', 'not found'],
    ['../outside.html', 'outside the repo'],
    ['link.html', 'outside the repo'],
    [`${READY}/sub`, 'not a regular file'],
    ['docs/spec.pdf', 'a PDF tie needs #page=<n>'],
  ];
  assert.deepEqual(out.rejected, rows.map(([p, reason]) => ({ task: 'E1-2', path: p, reason })));
  assert.deepEqual(out.mockups, []);
  const plain = run(dir).out;
  for (const [p, reason] of rows) assert.ok(plain.includes(`warning: Task E1-2: mockup ${p} ${reason}\n`), `${p}: ${plain}`);
  const linked = project();
  const elsewhere = fs.mkdtempSync(path.join(os.tmpdir(), 'mockup-ready-'));
  touch(elsewhere, 'List.html');
  fs.mkdirSync(path.join(linked, '.agents', 'specs', 'design'), { recursive: true });
  fs.symlinkSync(elsewhere, path.join(linked, READY));
  assert.deepEqual(runJson(linked, '--mockups').mockups, [], 'a Ready/ symlinked out of the repo is never walked');
});

test('--mockups: containment holds when a path is typed in another letter case', (t) => {
  const dir = tied({ 'E1-2': '.agents/specs/design/READY/a/LIST.html, ../OUTSIDE.html' });
  const upper = path.join(path.dirname(dir), path.basename(dir).toUpperCase());
  if (!fs.existsSync(upper)) { t.skip('case-sensitive volume'); return; }
  touch(dir, `${READY}/a/List.html`);
  fs.writeFileSync(path.join(path.dirname(dir), 'outside.html'), '<p>out</p>');
  const out = runJson(upper, '--mockups');
  assert.deepEqual(out.mockups, [{ path: `${READY}/a/List.html`, tasks: ['E1-2'] }]);
  assert.deepEqual(out.rejected, [{ task: 'E1-2', path: '../OUTSIDE.html', reason: 'outside the repo' }]);
});

test('--mockups: no dir and no tie lines → an empty set, exit 0', () => {
  const dir = project();
  assert.deepEqual(runJson(dir, '--mockups'), { dir: READY, mockups: [], external: [], rejected: [], skipped: [] });
  assert.doesNotMatch(run(dir).out, /mockup/);
});

const snapshotOf = (dir) => {
  const snap = path.join(dir, 'snap.json');
  const r = run(dir, '--review-snapshot', '--out', snap);
  assert.equal(r.code, 0, r.out);
  return JSON.parse(fs.readFileSync(snap, 'utf8'));
};

test('--mockups: a PDF page tie is admitted with its page and hashed as its file', () => {
  const dir = tied({ 'E1-2': 'docs/flows.pdf#page=2', 'E1-3': 'docs/flows.pdf#page=3, docs/flows.pdf#page=2' });
  touch(dir, 'docs/flows.pdf', '%PDF-1.4\nx\n');
  const out = runJson(dir, '--mockups');
  assert.deepEqual(out.mockups, [
    { path: 'docs/flows.pdf#page=2', tasks: ['E1-2', 'E1-3'] },
    { path: 'docs/flows.pdf#page=3', tasks: ['E1-3'] },
  ]);
  assert.deepEqual(out.rejected, []);
  assert.deepEqual(runJson(dir, '--mockups', '--dir', 'docs').mockups.map((m) => m.path), ['docs/flows.pdf#page=2', 'docs/flows.pdf#page=3'], 'the dir walk never adds the PDF itself');
  const inputs = snapshotOf(dir);
  assert.match(inputs['docs/flows.pdf'], /^[0-9a-f]{12}$/);
  assert.ok(!Object.keys(inputs).some((k) => k.includes('#page')), JSON.stringify(inputs));
  const bad = tied({ 'E1-2': 'docs/flows.pdf, docs/flows.pdf#page=0, docs/flows.pdf#p=2' });
  touch(bad, 'docs/flows.pdf', '%PDF-1.4\nx\n');
  const rej = runJson(bad, '--mockups');
  assert.deepEqual(rej.rejected, ['docs/flows.pdf', 'docs/flows.pdf#page=0', 'docs/flows.pdf#p=2']
    .map((p) => ({ task: 'E1-2', path: p, reason: 'a PDF tie needs #page=<n>' })));
  assert.deepEqual(rej.mockups, []);
});

test('--mockups: a Figma frame goes to external in canonical form; a file link or another URL is rejected', () => {
  const dir = tied({
    'E1-2': 'https://www.figma.com/design/AbC123/Shop?node-id=12-34&t=x, https://figma.com/file/AbC123/Shop?node-id=12%3A34',
    'E1-3': 'https://www.figma.com/proto/AbC123/Shop?node-id=5-6',
    'E2-1': 'https://www.figma.com/file/AbC123/Shop',
    'E2-2': 'https://example.com/a.html',
  });
  const out = runJson(dir, '--mockups');
  assert.deepEqual(out.external, [
    { locator: 'https://www.figma.com/design/AbC123?node-id=12-34', tasks: ['E1-2'] },
    { locator: 'https://www.figma.com/design/AbC123?node-id=5-6', tasks: ['E1-3'] },
  ]);
  assert.deepEqual(out.mockups, []);
  assert.deepEqual(out.rejected, [
    { task: 'E2-1', path: 'https://www.figma.com/file/AbC123/Shop', reason: 'a Figma tie needs a frame (node-id)' },
    { task: 'E2-2', path: 'https://example.com/a.html', reason: 'not a mockup type' },
  ]);
  const keys = Object.keys(snapshotOf(dir));
  assert.ok(!keys.some((k) => /figma|example\.com|^https?:/.test(k)), keys.join(', '));
});

test('--mockups: a Figma link must be https and its canonical locator round-trips', () => {
  const dir = tied({
    'E1-2': 'http://www.figma.com/design/AbC123/Shop?node-id=1-2',
    'E1-3': 'https://www.figma.com/design/AbC123/Shop?node-id=1-2%26x%3Dy',
    'E2-1': 'https://www.figma.com/design/AbC123?node-id=12-34',
  });
  const out = runJson(dir, '--mockups');
  assert.deepEqual(out.rejected, [
    { task: 'E1-2', path: 'http://www.figma.com/design/AbC123/Shop?node-id=1-2', reason: 'not a mockup type' },
    { task: 'E1-3', path: 'https://www.figma.com/design/AbC123/Shop?node-id=1-2%26x%3Dy', reason: 'a Figma tie needs a frame (node-id)' },
  ]);
  assert.deepEqual(out.external, [{ locator: 'https://www.figma.com/design/AbC123?node-id=12-34', tasks: ['E2-1'] }]);
});

test('--mockups: a none line yields no tie, no rejected row and no warning', () => {
  const dir = tied({ 'E1-2': 'none — R-7 has no screen (Q-5)', 'E1-3': 'none – x', 'E2-1': 'none - x' });
  const out = runJson(dir, '--mockups');
  assert.deepEqual(out.rejected, []);
  assert.deepEqual(out.mockups, []);
  assert.deepEqual(out.external, []);
  assert.doesNotMatch(run(dir).out, /mockup/);
});

test('--mockups: a tie or a dir inside .agents/sources is refused and never hashed', () => {
  const SRC = 'inside .agents/sources — the backlog never reads the sources';
  const dir = tied({ 'E1-2': '.agents/sources/a.html', 'E1-3': 'docs/s.html' });
  touch(dir, '.agents/sources/a.html');
  fs.symlinkSync(path.join(dir, '.agents', 'sources', 'a.html'), path.join(dir, 'docs', 's.html'));
  fs.mkdirSync(path.join(dir, READY, 'x'), { recursive: true });
  fs.symlinkSync(path.join(dir, '.agents', 'sources', 'a.html'), path.join(dir, READY, 'x', 'leak.html'));
  touch(dir, 'docs/flows.pdf', '%PDF-1.4\nx\n');
  fs.symlinkSync(path.join(dir, 'docs', 'flows.pdf'), path.join(dir, READY, 'x', 'preview.html'));
  const out = runJson(dir, '--mockups');
  assert.deepEqual(out.rejected, [
    { task: 'E1-2', path: '.agents/sources/a.html', reason: SRC },
    { task: 'E1-3', path: 'docs/s.html', reason: SRC },
  ]);
  assert.deepEqual(out.mockups, [], 'a Ready/ link into the sources or to a PDF is never listed');
  assert.deepEqual(runJson(dir, '--mockups', '--dir', '.agents/sources').mockups, []);
  const keys = Object.keys(snapshotOf(dir));
  assert.ok(!keys.some((k) => k.startsWith('.agents/sources') || k === 'docs/flows.pdf'), keys.join(', '));

  const linked = tied({ 'E1-2': 'docs/raw/a.html' });
  touch(linked, 'docs/raw/a.html');
  fs.symlinkSync(path.join(linked, 'docs', 'raw'), path.join(linked, '.agents', 'sources'));
  const viaLink = runJson(linked, '--mockups', '--dir', 'docs/raw');
  assert.deepEqual(viaLink.mockups, [], 'a symlinked sources dir is the sources');
  assert.deepEqual(viaLink.rejected, [{ task: 'E1-2', path: 'docs/raw/a.html', reason: SRC }]);
});

test('--mockups --candidate: changed lists the mockups of Tasks the candidate changes', () => {
  const ties = { 'E1-2': 'docs/m/A.html', 'E1-3': 'docs/m/C.html', 'E2-1': 'docs/m/F.html', 'E2-2': 'docs/m/B.html' };
  const dir = tied(ties);
  for (const n of ['A', 'B', 'C', 'D', 'F']) touch(dir, `docs/m/${n}.html`);
  const snapshot = (d) => [fs.readFileSync(path.join(d, 'backlog.md'), 'utf8'), ...readBacklogFiles(path.join(d, 'backlog.md')).epicFiles.map((f) => f.text)];
  const repoBefore = snapshot(path.join(dir, '.agents'));
  const md = backlogMd();
  const first = writeCandidate(dir, md, tieFiles(epicFilesFor(md), { ...ties, 'E1-1': 'docs/m/D.html' }));
  assert.deepEqual(runJson(dir, '--mockups', '--candidate', first).changed, [{ path: 'docs/m/D.html', tasks: ['E1-1'] }], 'a first link');
  const rows = TASK_ROWS.flatMap((r) => {
    if (r.startsWith('| E1-2 |')) {
      return [r.replace('Place order', 'Place order (withdrawn)'),
        '| E1-4 | E1 | Cart order | story | M | 4 | E0-1 | MUST | orders | R-2, FL-1.A2 | TODO | — | — |',
        '| E1-5 | E1 | Order confirm | story | M | 4 | E1-4 | MUST | orders | AD-5 | TODO | — | — |'];
    }
    return [r.startsWith('| E1-3 |') || r.startsWith('| E2-1 |') ? r.replace('| E1-2 |', '| E1-5 |') : r];
  });
  const splitMd = backlogMd({ rows });
  const cand = writeCandidate(dir, splitMd, tieFiles(epicFilesFor(splitMd), { ...ties, 'E1-4': 'docs/m/A.html', 'E1-5': 'docs/m/A.html' }));
  const candBefore = snapshot(cand);
  assert.deepEqual(runJson(dir, '--mockups', '--candidate', cand).changed, [
    { path: 'docs/m/A.html', tasks: ['E1-2', 'E1-4', 'E1-5'] },
    { path: 'docs/m/C.html', tasks: ['E1-3'] },
    { path: 'docs/m/F.html', tasks: ['E2-1'] },
  ], 'a split and both rewired dependents; the untouched E2-2 stays out');
  assert.deepEqual(snapshot(path.join(dir, '.agents')), repoBefore, '--mockups never writes the repo');
  assert.deepEqual(snapshot(cand), candBefore, 'nor the candidate');
  const staleFiles = tieFiles(epicFilesFor(md), ties).map((f) => (f.name === 'E1-ordering.md'
    ? { ...f, text: f.text.replace('## E1-2 — Place order\n', '## E1-2 — Place order\n> Size M (4) · stale\n\n> Withdrawn · Size H (8) · second stale line\n') }
    : f));
  const stale = project({ backlog: md, epicFiles: staleFiles });
  for (const n of ['A', 'B', 'C', 'F']) touch(stale, `docs/m/${n}.html`);
  const rendered = writeCandidate(stale, md, staleFiles);
  const w = run(stale, '--candidate', rendered, '--write');
  assert.equal(w.code, 0, w.out);
  assert.deepEqual(runJson(stale, '--mockups', '--candidate', rendered).changed, [], 'a --write re-render is no change');
});

test('--mockups --candidate: changed lists a Figma frame of a changed, split or untied Task', () => {
  const FRAME = 'https://www.figma.com/design/AbC123/Shop?node-id=7-8';
  const CANON = 'https://www.figma.com/design/AbC123?node-id=7-8';
  const md = backlogMd();
  const ties = { 'E1-2': FRAME };
  const want = [{ path: CANON, tasks: ['E1-2'] }];
  const summary = tied(ties);
  const edited = tieFiles(epicFilesFor(md), ties).map((f) => ({ ...f, text: f.text.replace('**Summary:** Place order for the shop.', '**Summary:** Place an order from the cart.') }));
  assert.deepEqual(runJson(summary, '--mockups', '--candidate', writeCandidate(summary, md, edited)).changed, want, 'a changed Summary');
  const withdrawn = tied(ties);
  const wMd = backlogMd({ rows: TASK_ROWS.map((r) => (r.startsWith('| E1-2 |') ? r.replace('Place order', 'Place order (withdrawn)') : r)) });
  assert.deepEqual(runJson(withdrawn, '--mockups', '--candidate', writeCandidate(withdrawn, wMd, tieFiles(epicFilesFor(wMd), ties))).changed, want, 'a withdrawn Task');
  const untied = tied(ties);
  assert.deepEqual(runJson(untied, '--mockups', '--candidate', writeCandidate(untied, md, epicFilesFor(md))).changed, want, 'the tie dropped');
});

test('--next-ids: each Task carries its mockups', () => {
  const md = backlogMd();
  const files = tieFiles(epicFilesFor(md), { 'E1-2': '`docs/m/B.html`, docs/m/A.html', 'E2-1': 'docs/m/C.html' })
    .map((f) => (f.name === 'E2-reporting.md' ? { ...f, text: f.text.replace(/\n/g, '\r\n') } : f));
  const out = runJson(project({ backlog: md, epicFiles: files }), '--next-ids');
  assert.deepEqual(out.tasks['E1-2'].mockups, ['docs/m/B.html', 'docs/m/A.html']);
  assert.deepEqual(out.tasks['E2-1'].mockups, ['docs/m/C.html'], 'a CRLF Epic file');
  assert.deepEqual(out.tasks['E1-1'].mockups, []);
});

test('--next-ids: publicMockups keeps only the admitted ties before an [internal] span', () => {
  const dir = tied({ 'E1-2': './docs/m/A.html, docs/m/gone.html, [internal] notes, docs/m/B.html' });
  touch(dir, 'docs/m/A.html');
  touch(dir, 'docs/m/B.html');
  const task = runJson(dir, '--next-ids', 'E1-2').tasks['E1-2'];
  assert.deepEqual(task.publicMockups, ['docs/m/A.html']);
  assert.ok(task.mockups.includes('docs/m/B.html'), 'the raw ties keep the private path');
  assert.ok(!task.mockups.some((p) => p.includes('[internal]')), 'an [internal] note is no tie');
  assert.deepEqual(runJson(dir, '--next-ids', 'E1-1').tasks['E1-1'].publicMockups, []);
  const r = run(dir);
  assert.ok(!r.out.includes('[internal]'), r.out);
  assert.ok(r.out.includes('mockup docs/m/gone.html not found'), r.out);
  assert.deepEqual(runJson(dir, '--mockups').mockups.map((m) => m.path).sort(), ['docs/m/A.html', 'docs/m/B.html']);
});

test('--next-ids: publicMockups carries an admitted PDF page and a Figma frame', () => {
  const dir = tied({ 'E1-2': 'https://www.figma.com/design/AbC123/Shop?node-id=1-2, docs/flows.pdf#page=2, https://www.figma.com/file/AbC123/Shop' });
  touch(dir, 'docs/flows.pdf', '%PDF-1.4\nx\n');
  assert.deepEqual(runJson(dir, '--next-ids', 'E1-2').tasks['E1-2'].publicMockups,
    ['https://www.figma.com/design/AbC123?node-id=1-2', 'docs/flows.pdf#page=2']);
});

test('review gate: the recorder writes the design field and reads fresh', () => {
  const empty = project();
  assert.ok(record(empty, { design: 'skipped' }).out.includes('Baseline: recorded'));
  assert.ok(lastCheck(empty)[0].includes('design: skipped — no mockups'), lastCheck(empty)[0]);
  assert.equal(run(empty, '--review-gate', '/github-sync').code, 0);

  const two = project();
  touch(two, 'docs/m/A.html');
  touch(two, 'docs/m/B.html');
  assert.ok(record(two, { design: 'ran:2', dir: 'docs/m' }).out.includes('Baseline: recorded'));
  assert.ok(lastCheck(two)[0].includes('design: ran (2 mockups)'), lastCheck(two)[0]);
  assert.equal(run(two, '--review-gate', '/github-sync').code, 0);
});

test('--mockups and --dir: usage refusals exit 2', () => {
  const dir = project();
  assert.equal(run(dir, '--dir', 'x').code, 2, '--dir needs --mockups');
  for (const flags of [['--fingerprint'], ['--next-ids'], ['--impact', 'R-1'], ['--write'], ['--chains'], ['--review-gate', '/github-sync']]) {
    assert.equal(run(dir, '--mockups', ...flags).code, 2, flags.join(' '));
  }
});

test('--next-ids: a Mockups line keeps its paths as written and takes no continuation', () => {
  const md = backlogMd();
  const dir = project({ backlog: md, epicFiles: tieFiles(epicFilesFor(md), { 'E1-2': 'docs/a*b.html\nThe list screen is the entry point.' }) });
  touch(dir, 'docs/a*b.html');
  assert.deepEqual(runJson(dir, '--next-ids', 'E1-2').tasks['E1-2'].mockups, ['docs/a*b.html']);
  touch(dir, `${READY}/x\ny.png`, 'png');
  touch(dir, `${READY}/Search, compact.png`, 'png');
  const out = runJson(dir, '--mockups');
  assert.deepEqual(out.mockups, [{ path: 'docs/a*b.html', tasks: ['E1-2'] }]);
  assert.deepEqual(out.rejected, []);
  assert.deepEqual(out.skipped, [
    { path: `${READY}/Search, compact.png`, reason: 'unsupported name' },
    { path: `${READY}/x\ny.png`, reason: 'unsupported name' },
  ]);
});

// ---------------------------------------------------------------------------------------------
// Review baseline (--record-review, --review-snapshot): units, inputs, scope, mode
// ---------------------------------------------------------------------------------------------

const DEFAULT_HEADER = '**Date:** 2026-10-10 · **Source PRD:** `docs/PRD.md` · **Architecture:** `docs/architecture.md` · **Jira namespace:** `shop` · **Sizes:** M=4 · H=8 · XH=16 points (currency, not hours)';
const sidecarFile = (dir) => path.join(dir, '.agents', 'backlog', 'review-baseline.json');
const GATED = ['/github-sync', '/jira sync', '/jira send', '/setup:delivery-plan'];

/** Snapshot the inputs, then record a review run — the two calls a review writer makes. */
function record(dir, { mode = 'detail', scope = 'all', verdict = 'ship', design = 'skipped', tasks, by = '/check-backlog', dir: mdir } = {}) {
  const snap = path.join(dir, 'snap.json');
  const s = run(dir, '--review-snapshot', '--out', snap, ...(mdir ? ['--dir', mdir] : []));
  assert.equal(s.code, 0, s.out);
  return run(dir, '--record-review', '--mode', mode, '--scope', scope, '--verdict', verdict, '--design', design, '--snapshot', snap, '--by', by,
    ...(tasks ? ['--tasks', tasks] : []), ...(mdir ? ['--dir', mdir] : []));
}
const gate = (dir, cmd = '/github-sync') => run(dir, '--review-gate', cmd);
function edit(dir, rel, from, to) {
  rewrite(dir, rel, (t) => t.replace(from, to));
}
/** The backlog, every Epic file and the sidecar (null when absent), as Buffers. */
function bytes(dir) {
  const epicDir = path.join(dir, EPIC_DIR);
  const epics = fs.readdirSync(epicDir).filter((n) => /^E\d+-.+\.md$/.test(n)).sort().map((n) => [n, fs.readFileSync(path.join(epicDir, n))]);
  return { backlog: fs.readFileSync(backlogFile(dir)), epics, sidecar: fs.existsSync(sidecarFile(dir)) ? fs.readFileSync(sidecarFile(dir)) : null };
}
const lastCheck = (dir) => readBacklog(dir).split('\n').filter((l) => /\*\*Last check:\*\*/.test(l));
/** Remove a Task: its row, its Epic-file block, and its points from the Epic's Pts. */
function dropTask(dir, id, epicRow, ptsFrom, ptsTo) {
  const md = readBacklog(dir).split('\n').filter((l) => !l.startsWith(`| ${id} |`)).join('\n');
  fs.writeFileSync(backlogFile(dir), md);
  edit(dir, '.agents/backlog.md', `${epicRow} | ${ptsFrom} |`, `${epicRow} | ${ptsTo} |`);
  edit(dir, `${EPIC_DIR}/E1-ordering.md`, new RegExp(`## ${id} — [\\s\\S]*?(?=\\n## |$)`), '');
}
const E1_ROW = '| E1 | Ordering | first order placed (G-1) | users accept email confirmation';

test('review baseline: a partial review never creates a baseline', () => {
  for (const opts of [{ scope: 'E1' }, { scope: 'since D-4', tasks: 'E1-1' }]) {
    const dir = project();
    const r = record(dir, opts);
    assert.equal(r.code, 0, r.out);
    assert.ok(r.out.includes('Baseline: none — a scoped review never creates one'), r.out);
    assert.equal(fs.existsSync(sidecarFile(dir)), false, 'no sidecar');
    for (const cmd of GATED) {
      const g = gate(dir, cmd);
      assert.equal(g.code, 1, g.out);
      assert.ok(g.out.includes('backlog review: none — no review baseline'), g.out);
      assert.ok(g.out.includes(`run /check-backlog before ${cmd}`), g.out);
    }
  }
});

test('review baseline: a revise or rethink review clears the baseline', () => {
  for (const [verdict, scope] of [['rethink', 'all'], ['revise', 'all'], ['revise', 'E1']]) {
    const dir = project();
    assert.ok(record(dir).out.includes('Baseline: recorded'));
    assert.equal(gate(dir).code, 0, gate(dir).out);
    const r = record(dir, { verdict, scope });
    assert.equal(r.code, 0, r.out);
    assert.ok(r.out.includes(`Baseline: cleared — the review ended ${verdict}`), r.out);
    const g = gate(dir);
    assert.equal(g.code, 1, g.out);
    assert.ok(g.out.includes(`the last review ended ${verdict}`), g.out);
    assert.equal(JSON.parse(fs.readFileSync(sidecarFile(dir), 'utf8')).baseline, null);
  }
});

test('review baseline: a whole detail ship review is fresh; Status, Jira and Scope rev edits keep it, a namespace edit does not', () => {
  const md = backlogMd({ header: `${DEFAULT_HEADER} · **Scope rev:** v1.0` });
  const dir = project({ backlog: md });
  const r = record(dir);
  assert.equal(r.code, 0, r.out);
  assert.ok(r.out.includes('Baseline: recorded'), r.out);
  assert.deepEqual(lastCheck(dir).length, 1);
  assert.match(readBacklog(dir), /^\*\*Last check:\*\* \d{4}-\d{2}-\d{2} · mode: detail · scope: all · verdict: ship · design: skipped — no mockups · backlog sha256: [0-9a-f]{12}$/m);
  assert.equal(JSON.parse(fs.readFileSync(sidecarFile(dir), 'utf8')).schema, 1);
  for (const cmd of GATED) {
    const g = gate(dir, cmd);
    assert.equal(g.code, 0, `${cmd}: ${g.out}`);
    assert.ok(g.out.includes('backlog review: fresh — baseline '), g.out);
  }
  edit(dir, '.agents/backlog.md', E0_2, E0_2.replace('| TODO | — | — |', '| DONE | PROJ-9 | — |'));
  assert.equal(gate(dir).code, 0, 'a Status / Jira edit keeps it fresh');
  edit(dir, '.agents/backlog.md', 'v1.0', 'v1.1');
  assert.equal(gate(dir).code, 0, 'a Scope rev edit keeps it fresh');
  edit(dir, '.agents/backlog.md', '`shop`', '`shop2`');
  const g = gate(dir);
  assert.equal(g.code, 1, g.out);
  assert.ok(g.out.includes('changed since the baseline: global'), g.out);
});

test('review baseline: a structure backlog reads none for every consumer and names /setup:create-backlog', () => {
  const NOT_DETAILED = 'backlog review: none — the backlog is not detailed yet — rerun /setup:create-backlog (it resumes at the criteria)';
  const dir = project({ backlog: backlogMd({ detail: 'structure' }) });
  const r = record(dir, { mode: 'structure' });
  assert.ok(r.out.includes('Baseline: recorded'), r.out);
  for (const cmd of GATED) {
    const g = gate(dir, cmd);
    assert.equal(g.code, 1, `${cmd}: ${g.out}`);
    assert.ok(g.out.includes(NOT_DETAILED), g.out);
    assert.ok(g.out.includes(`run /setup:create-backlog before ${cmd}`), g.out);
  }
  const skipped = run(dir, '--review-gate', '/setup:delivery-plan', '--unchecked');
  assert.equal(skipped.code, 0, skipped.out);
  assert.match(readBacklog(dir), SKIP_FIELD);
  edit(dir, '.agents/backlog.md', '**Detail:** structure', '**Detail:** full');
  const full = gate(dir, '/setup:delivery-plan');
  assert.equal(full.code, 1, full.out);
  assert.ok(full.out.includes('backlog review: stale — the baseline is a structure review; /setup:delivery-plan needs a detail review'), full.out);
  assert.ok(full.out.includes('run /check-backlog before /setup:delivery-plan'), full.out);
  // The converse: a detail baseline on a backlog restored to structure reads the same none line.
  const back = project();
  assert.ok(record(back).out.includes('Baseline: recorded'));
  edit(back, '.agents/backlog.md', '**Detail:** full', '**Detail:** structure');
  const restored = gate(back, '/setup:delivery-plan');
  assert.equal(restored.code, 1, restored.out);
  assert.ok(restored.out.includes(NOT_DETAILED), restored.out);
});

test('review baseline: --by /setup:create-backlog records; --by /setup:delivery-plan is refused', () => {
  const dir = project();
  const r = record(dir, { by: '/setup:create-backlog' });
  assert.ok(r.out.includes('Baseline: recorded'), r.out);
  assert.equal(JSON.parse(fs.readFileSync(sidecarFile(dir), 'utf8')).baseline.by, '/setup:create-backlog');
  const other = project();
  const refused = record(other, { by: '/setup:delivery-plan' });
  assert.equal(refused.code, 2, refused.out);
  assert.ok(refused.out.includes('--by must be one of /check-backlog, /setup:create-backlog'), refused.out);
  assert.equal(fs.existsSync(sidecarFile(other)), false, 'nothing recorded');
});

test('review baseline: a stored baseline by /setup:delivery-plan still reads fresh', () => {
  const dir = project();
  assert.ok(record(dir).out.includes('Baseline: recorded'));
  const data = JSON.parse(fs.readFileSync(sidecarFile(dir), 'utf8'));
  data.baseline.by = '/setup:delivery-plan';
  fs.writeFileSync(sidecarFile(dir), `${JSON.stringify(data, null, 2)}\n`);
  const g = gate(dir, '/setup:delivery-plan');
  assert.equal(g.code, 0, g.out);
  assert.ok(g.out.includes('backlog review: fresh — baseline '), g.out);
});

test('review baseline: a changed approved spec or a reordered same-day spec makes it stale', () => {
  const specProject = (ref, specs) => {
    const dir = shop({ rows: withRow('E1-2', `| E1-2 | E1 | Place order | story | H | 8 | E0-1 | MUST | orders | R-2, FL-1.A2, AD-5 | WIP | — | ${ref} |`) });
    fs.mkdirSync(path.join(dir, '.agents', 'specs'), { recursive: true });
    for (const [file, text] of Object.entries(specs)) fs.writeFileSync(path.join(dir, file), specFor('Approved', `- **E1-2.AC1** — ${text}`));
    return dir;
  };
  const A = '.agents/specs/2026-11-01-a.md';
  const B = '.agents/specs/2026-11-01-b.md';
  const dir = specProject(`${A}, ${B}`, { [A]: 'Given a cart, When placed, Then confirmed.', [B]: 'Given a cart, When placed, Then confirmed by email.' });
  assert.ok(record(dir).out.includes('Baseline: recorded'));
  assert.equal(gate(dir).code, 0);
  edit(dir, B, 'confirmed by email.', 'confirmed by text.');
  const changed = gate(dir);
  assert.equal(changed.code, 1, changed.out);
  assert.ok(changed.out.includes('E1-2'), changed.out);
  assert.ok(record(dir).out.includes('Baseline: recorded'));
  edit(dir, '.agents/backlog.md', `${A}, ${B}`, `${B}, ${A}`);
  const swapped = gate(dir);
  assert.equal(swapped.code, 1, swapped.out);
  assert.ok(swapped.out.includes('E1-2'), swapped.out);

  const C = '.agents/specs/2026-10-01-c.md';
  const D = '.agents/specs/2026-10-01-d.md';
  const losers = specProject(`${C}, ${D}, ${A}`, { [C]: 'Given c, When c, Then c.', [D]: 'Given d, When d, Then d.', [A]: 'Given a, When a, Then a.' });
  assert.ok(record(losers).out.includes('Baseline: recorded'));
  edit(losers, '.agents/backlog.md', `${C}, ${D}, ${A}`, `${D}, ${C}, ${A}`);
  const kept = gate(losers);
  assert.equal(kept.code, 0, `a reorder of losing specs keeps the unit: ${kept.out}`);
});

test('review baseline: a changed tied mockup or a new untied mockup makes it stale and blocks maintenance', () => {
  const dir = tied({ 'E1-1': 'docs/m/A.html' });
  touch(dir, 'docs/m/A.html');
  assert.ok(record(dir, { design: 'ran:1', dir: 'docs/m' }).out.includes('Baseline: recorded'));
  assert.equal(gate(dir).code, 0, gate(dir).out);
  touch(dir, 'docs/m/A.html', '<p>changed</p>');
  const a = gate(dir);
  assert.equal(a.code, 1, a.out);
  assert.ok(a.out.includes('docs/m/A.html'), a.out);
  const scoped = record(dir, { scope: 'E1', design: 'ran:1', dir: 'docs/m' });
  assert.ok(scoped.out.includes('Baseline: kept — changed outside the scope: global'), scoped.out);
  assert.equal(gate(dir).code, 1, 'still stale');
  assert.ok(record(dir, { design: 'ran:1', dir: 'docs/m' }).out.includes('Baseline: recorded'));
  touch(dir, 'docs/m/B.html');
  const b = gate(dir);
  assert.equal(b.code, 1, b.out);
  assert.ok(b.out.includes('docs/m/B.html'), b.out);

  for (const design of ['skipped', 'ran:0']) {
    const k = tied({ 'E1-1': 'docs/m/A.html' });
    touch(k, 'docs/m/A.html');
    const before = bytes(k).sidecar;
    const r = record(k, { design, dir: 'docs/m' });
    assert.ok(r.out.includes('Baseline: not recorded — the design set was not reviewed (K13)'), `${design}: ${r.out}`);
    assert.deepEqual(bytes(k).sidecar, before, 'the sidecar is unchanged');
  }

  fs.writeFileSync(path.join(dir, 'docs/m/C.png'), Buffer.from([0xff, 0xfe]));
  assert.ok(record(dir, { design: 'ran:3', dir: 'docs/m' }).out.includes('Baseline: recorded'));
  fs.writeFileSync(path.join(dir, 'docs/m/C.png'), Buffer.from([0xfe, 0xff]));
  const c = gate(dir);
  assert.equal(c.code, 1, c.out);
  assert.ok(c.out.includes('docs/m/C.png'), c.out);

  assert.ok(record(dir, { design: 'ran:3', dir: 'docs/m' }).out.includes('Baseline: recorded'));
  fs.rmSync(path.join(dir, 'docs/m/A.html'));
  const gone = gate(dir);
  assert.equal(gone.code, 1, gone.out);
  assert.ok(gone.out.includes('docs/m/A.html'), gone.out);
  assert.ok(record(dir, { design: 'ran:2', dir: 'docs/m' }).out.includes('Baseline: recorded'));
  assert.equal(JSON.parse(fs.readFileSync(sidecarFile(dir), 'utf8')).inputs['docs/m/A.html'], 'absent');
});

test('review baseline: a changed architecture or system map makes it stale', () => {
  const dir = project();
  assert.ok(record(dir).out.includes('Baseline: recorded'));
  fs.appendFileSync(path.join(dir, 'docs/architecture.md'), '\nOne more line.\n');
  const arch = gate(dir);
  assert.equal(arch.code, 1, arch.out);
  assert.ok(arch.out.includes('docs/architecture.md'), arch.out);
  assert.ok(record(dir).out.includes('Baseline: recorded'));
  fs.rmSync(path.join(dir, 'docs/map/system.yaml'));
  const map = gate(dir);
  assert.equal(map.code, 1, map.out);
  assert.ok(map.out.includes('docs/map/system.yaml'), map.out);
  assert.ok(record(dir).out.includes('Baseline: recorded'));
  assert.equal(gate(dir).code, 0, 'recorded with the map absent');
  fs.writeFileSync(path.join(dir, 'docs/map/system.yaml'), SYSTEM);
  assert.equal(gate(dir).code, 1, 'an input appearing is a change');
});

test('review baseline: a scoped ship review maintains only within its scope', () => {
  const since = { scope: 'since D-4', tasks: 'E1-1' };
  const dir = project();
  assert.ok(record(dir).out.includes('Baseline: recorded'));
  edit(dir, '.agents/backlog.md', '| E1-1 | E1 | Sign in |', '| E1-1 | E1 | Sign in v2 |');
  const stale = gate(dir);
  assert.equal(stale.code, 1, stale.out);
  assert.ok(stale.out.includes('E1-1'), stale.out);
  assert.ok(record(dir, since).out.includes('Baseline: maintained'));
  const fresh = gate(dir);
  assert.equal(fresh.code, 0, fresh.out);
  assert.ok(fresh.out.includes('maintained'), fresh.out);

  edit(dir, '.agents/backlog.md', '| E2-1 | E2 | Report view |', '| E2-1 | E2 | Report view v2 |');
  assert.ok(record(dir, since).out.includes('Baseline: kept — changed outside the scope: E2-1'));
  assert.ok(record(dir, { scope: 'E2' }).out.includes('Baseline: maintained'));

  edit(dir, '.agents/backlog.md', '| first order placed (G-1) |', '| first order placed fast (G-1) |');
  const epic = record(dir, since);
  assert.ok(epic.out.includes('Baseline: kept — changed outside the scope: E1;'), epic.out);
  assert.ok(record(dir, { scope: 'E1' }).out.includes('Baseline: maintained'));

  edit(dir, '.agents/backlog.md', '| E1-1 | E1 | Sign in v2 | story | M | 4 |', '| E1-1 | E1 | Sign in v2 | story | H | 8 |');
  edit(dir, '.agents/backlog.md', '| users accept email confirmation | 16 |', '| users accept email confirmation | 20 |');
  assert.ok(record(dir, since).out.includes('Baseline: maintained'), 'a resize moves no Epic unit');

  const lines = readBacklog(dir).split('\n');
  const i2 = lines.findIndex((l) => l.startsWith('| E1-2 |'));
  const i3 = lines.findIndex((l) => l.startsWith('| E1-3 |'));
  [lines[i2], lines[i3]] = [lines[i3], lines[i2]];
  fs.writeFileSync(backlogFile(dir), lines.join('\n'));
  const order = record(dir, { scope: 'since D-4', tasks: 'E1-2,E1-3' });
  assert.ok(order.out.includes('Baseline: kept'), order.out);
  assert.ok(order.out.includes('order'), order.out);

  const removed = project();
  assert.ok(record(removed).out.includes('Baseline: recorded'));
  dropTask(removed, 'E1-3', E1_ROW, 16, 12);
  assert.ok(record(removed, { scope: 'E1' }).out.includes('Baseline: maintained'));

  const outside = project();
  assert.ok(record(outside).out.includes('Baseline: recorded'));
  dropTask(outside, 'E1-3', E1_ROW, 16, 12);
  const kept = record(outside, { scope: 'E2' });
  assert.ok(kept.out.includes('Baseline: kept'), kept.out);
  assert.ok(kept.out.includes('E1-3'), kept.out);

  const inserted = project();
  assert.ok(record(inserted).out.includes('Baseline: recorded'));
  edit(inserted, '.agents/backlog.md', '| E1-2 | E1 | Place order |', '| E1-4 | E1 | Cancel order | story | M | 4 | E0-1 | MUST | orders | R-2 | TODO | — | — |\n| E1-2 | E1 | Place order |');
  edit(inserted, '.agents/backlog.md', `${E1_ROW} | 16 |`, `${E1_ROW} | 20 |`);
  edit(inserted, `${EPIC_DIR}/E1-ordering.md`, '## E1-2 — ', '## E1-4 — Cancel order\n**Summary:** Cancel order for the shop.\n### Acceptance criteria\n- **E1-4.AC1** — Given an order, when cancelled, then it is void.\n\n## E1-2 — ');
  const ins = record(inserted, { scope: 'E1' });
  assert.ok(ins.out.includes('Baseline: maintained'), `an in-scope insertion is no order change: ${ins.out}`);
});

const FAILED_SIGN_IN = 'Given wrong credentials, when the user signs in, then no session and a generic error.';
const RESEND = 'Given a pending sign-in, when the user taps Resend sign-in code, then a new code is sent.';
/** A mockup tied only to E2-1 whose one action only E1-1.AC2 covers, under a whole recorded review. */
function resendProject() {
  const dir = tied({ 'E2-1': 'docs/m/A.html' });
  touch(dir, 'docs/m/A.html', '<button>Resend sign-in code</button>');
  assert.deepEqual(runJson(dir, '--mockups', '--dir', 'docs/m').mockups, [{ path: 'docs/m/A.html', tasks: ['E2-1'] }]);
  edit(dir, `${EPIC_DIR}/E1-ordering.md`, FAILED_SIGN_IN, RESEND);
  assert.ok(record(dir, { design: 'ran:1', dir: 'docs/m' }).out.includes('Baseline: recorded'));
  assert.equal(gate(dir).code, 0, gate(dir).out);
  return dir;
}
const E1_4_ROW = '| E1-4 | E1 | Cancel order | story | M | 4 | E0-1 | MUST | orders | R-2 | TODO | — | — |';
const E1_4_BLOCK = '## E1-4 — Cancel order\n**Summary:** Cancel order for the shop.\n### Acceptance criteria\n- **E1-4.AC1** — Given an order, when cancelled, then it is void.\n\n## E1-2 — ';
/** Insert E1-4 between existing blocks: a Task the baseline never held. */
function insertE14(dir) {
  edit(dir, '.agents/backlog.md', '| E1-2 | E1 | Place order |', `${E1_4_ROW}\n| E1-2 | E1 | Place order |`);
  edit(dir, '.agents/backlog.md', `${E1_ROW} | 16 |`, `${E1_ROW} | 20 |`);
  edit(dir, `${EPIC_DIR}/E1-ordering.md`, '## E1-2 — ', E1_4_BLOCK);
}

test('review baseline: a scoped review keeps no baseline when a held Task changed over a non-empty design set', () => {
  const KEPT = 'Baseline: kept — Tasks changed over a non-empty design set: ';
  for (const opts of [{ scope: 'since D-4', tasks: 'E1-1' }, { scope: 'E1' }]) {
    const dir = resendProject();
    edit(dir, `${EPIC_DIR}/E1-ordering.md`, RESEND, FAILED_SIGN_IN);
    const before = bytes(dir).sidecar;
    const r = record(dir, { ...opts, design: 'ran:1', dir: 'docs/m' });
    assert.equal(r.code, 0, r.out);
    assert.ok(r.out.includes(`${KEPT}E1-1`), `${opts.scope}: ${r.out}`);
    assert.deepEqual(bytes(dir).sidecar, before, 'the sidecar is unchanged');
    const g = gate(dir);
    assert.equal(g.code, 1, g.out);
    assert.ok(g.out.includes('stale') && g.out.includes('E1-1'), g.out);
    const line = lastCheck(dir);
    assert.equal(line.length, 1, line.join('\n'));
    for (const part of [`scope: ${opts.scope}`, 'verdict: ship', 'design: ran (1 mockups)']) assert.ok(line[0].includes(part), `${part}: ${line[0]}`);
  }

  const dir3 = resendProject();
  insertE14(dir3);
  edit(dir3, `${EPIC_DIR}/E1-ordering.md`, RESEND, FAILED_SIGN_IN);
  const before3 = bytes(dir3).sidecar;
  const mixed = record(dir3, { scope: 'E1', design: 'ran:1', dir: 'docs/m' });
  assert.ok(mixed.out.includes(`${KEPT}E1-1;`), `only the held Task is listed: ${mixed.out}`);
  assert.deepEqual(bytes(dir3).sidecar, before3, 'the sidecar is unchanged');
  assert.equal(gate(dir3).code, 1, gate(dir3).out);

  const dir2 = resendProject();
  const epicFile = path.join(dir2, EPIC_DIR, 'E1-ordering.md');
  const expected = fs.readFileSync(epicFile, 'utf8').replace(/## E1-3 — [\s\S]*?(?=\n## |$)/, '').replace(/\n+$/, '\n');
  dropTask(dir2, 'E1-3', E1_ROW, 16, 12);
  fs.writeFileSync(epicFile, expected);
  const g2 = gate(dir2);
  assert.ok(g2.out.includes('E1-3') && !g2.out.includes('E1-2'), `only the removed Task moved: ${g2.out}`);
  const removed = record(dir2, { scope: 'E1', design: 'ran:1', dir: 'docs/m' });
  assert.ok(removed.out.includes(`${KEPT}E1-3;`), removed.out);
});

test('review baseline: added-only and Epic-only changes still maintain over a non-empty design set', () => {
  const dir = resendProject();
  const held = JSON.parse(fs.readFileSync(sidecarFile(dir), 'utf8')).units.tasks;
  insertE14(dir);
  const added = record(dir, { scope: 'E1', design: 'ran:1', dir: 'docs/m' });
  assert.ok(added.out.includes('Baseline: maintained'), added.out);
  const now = JSON.parse(fs.readFileSync(sidecarFile(dir), 'utf8')).units.tasks;
  for (const [id, h] of Object.entries(held)) assert.equal(now[id], h, `${id} kept its hash`);
  assert.equal(gate(dir).code, 0, gate(dir).out);

  edit(dir, '.agents/backlog.md', '| first order placed (G-1) |', '| first order placed fast (G-1) |');
  const epic = record(dir, { scope: 'E1', design: 'ran:1', dir: 'docs/m' });
  assert.ok(epic.out.includes('Baseline: maintained'), epic.out);
  assert.equal(gate(dir).code, 0, gate(dir).out);
});

test('review baseline: an input changed during the review leaves no new baseline', () => {
  const dir = project();
  assert.ok(record(dir).out.includes('Baseline: recorded'));
  const side = fs.readFileSync(sidecarFile(dir));
  const snap = path.join(dir, 'snap.json');
  assert.equal(run(dir, '--review-snapshot', '--out', snap).code, 0);
  const arch = path.join(dir, 'docs/architecture.md');
  const old = fs.readFileSync(arch, 'utf8');
  fs.appendFileSync(arch, '\nEdited mid-review.\n');
  const r = run(dir, '--record-review', '--mode', 'detail', '--scope', 'all', '--verdict', 'ship', '--design', 'skipped', '--snapshot', snap, '--by', '/check-backlog');
  assert.ok(r.out.includes('Baseline: not recorded — changed during the review: docs/architecture.md'), r.out);
  assert.deepEqual(fs.readFileSync(sidecarFile(dir)), side, 'the sidecar is unchanged');
  const g = gate(dir);
  assert.equal(g.code, 1, g.out);
  assert.ok(g.out.includes('backlog review: stale'), g.out);
  assert.ok(g.out.includes('docs/architecture.md'), g.out);
  fs.writeFileSync(arch, old);
  assert.equal(gate(dir).code, 0, 'the old baseline was kept');
});

test('review baseline: an old fresh line without a baseline file is none', () => {
  const dir = project();
  fs.writeFileSync(backlogFile(dir), withLine(readBacklog(dir), reviewLine(run(dir, '--fingerprint').out.trim())));
  const g = gate(dir);
  assert.equal(g.code, 1, g.out);
  assert.ok(g.out.includes('backlog review: none — no review baseline'), g.out);
  fs.writeFileSync(sidecarFile(dir), '{"schema":7}\n');
  const bad = gate(dir);
  assert.equal(bad.code, 1, bad.out);
  assert.ok(bad.out.includes('unreadable review baseline'), bad.out);
});

test('review baseline: --record-review refuses a wrong mode and a pending update', () => {
  for (const recorded of [false, true]) {
    const dir = project();
    if (recorded) assert.ok(record(dir).out.includes('Baseline: recorded'));
    const snap = path.join(dir, 'snap.json');
    assert.equal(run(dir, '--review-snapshot', '--out', snap).code, 0);
    const before = bytes(dir);
    const base = ['--record-review', '--scope', 'all', '--verdict', 'ship', '--design', 'skipped'];
    const wrong = run(dir, ...base, '--mode', 'structure', '--snapshot', snap, '--by', '/check-backlog');
    assert.equal(wrong.code, 2, wrong.out);
    assert.ok(wrong.out.includes('detail level'), wrong.out);
    assert.deepEqual(bytes(dir), before);
    for (const c of [
      [...base, '--mode', 'detail', '--by', '/check-backlog'],
      ['--record-review', '--scope', 'since D-4', '--verdict', 'ship', '--design', 'skipped', '--mode', 'detail', '--snapshot', snap, '--by', '/check-backlog'],
      [...base, '--mode', 'detail', '--snapshot', snap, '--by', '/github-sync'],
    ]) {
      const r = run(dir, ...c);
      assert.equal(r.code, 2, `${c.join(' ')} → ${r.out}`);
      assert.deepEqual(bytes(dir), before);
    }
    writeCandidate(dir, backlogMd());
    const pending = run(dir, ...base, '--mode', 'detail', '--snapshot', snap, '--by', '/check-backlog');
    assert.equal(pending.code, 1, pending.out);
    assert.ok(pending.out.includes('an /update-backlog candidate build is in progress'), pending.out);
    assert.deepEqual(bytes(dir), before);
  }
});

test('review baseline: --unchecked proceeds on none and on stale and records its skip', () => {
  const none = project();
  const a = run(none, '--review-gate', '/github-sync', '--unchecked');
  assert.equal(a.code, 0, a.out);
  assert.match(readBacklog(none), / · unchecked: \d{4}-\d{2}-\d{2} by .+ via \/github-sync$/m);

  const stale = project();
  assert.ok(record(stale).out.includes('Baseline: recorded'));
  fs.appendFileSync(path.join(stale, 'docs/architecture.md'), '\nChanged.\n');
  const b = run(stale, '--review-gate', '/github-sync', '--unchecked');
  assert.equal(b.code, 0, b.out);
  assert.match(readBacklog(stale), / · unchecked: \d{4}-\d{2}-\d{2} by .+ via \/github-sync$/m);
  const after = gate(stale);
  assert.equal(after.code, 1, after.out);
  assert.ok(after.out.includes('stale'), after.out);
});

test('review baseline: the first record moves an inline Last check field off the Date line', () => {
  const dir = project({ backlog: backlogMd({ header: `${DEFAULT_HEADER} · **Last check:** 2026-11-01 · mode: detail · scope: all · verdict: ship` }) });
  const r = record(dir);
  assert.ok(r.out.includes('Baseline: recorded'), r.out);
  const found = lastCheck(dir);
  assert.equal(found.length, 1, found.join('\n'));
  assert.ok(found[0].startsWith('**Last check:**'), found[0]);
  assert.ok(readBacklog(dir).split('\n').includes(DEFAULT_HEADER), 'the Date line keeps every other field');
  assert.equal(/backlog sha256: ([0-9a-f]{12})$/.exec(found[0])[1], run(dir, '--fingerprint').out.trim());
  assert.equal(gate(dir).code, 0, gate(dir).out);
});

test('review baseline: a matching partial or rethink line alone no longer passes the gate', () => {
  for (const fields of ['scope: E1 · verdict: ship', 'scope: all · verdict: rethink']) {
    const dir = project();
    const fp = run(dir, '--fingerprint').out.trim();
    fs.writeFileSync(backlogFile(dir), withLine(readBacklog(dir), `**Last check:** 2026-11-29 · mode: detail · ${fields} · backlog sha256: ${fp}`));
    const g = gate(dir);
    assert.equal(g.code, 1, `${fields}: ${g.out}`);
  }
});

test('review baseline: the review fingerprint keeps its value', () => {
  // The fixture as it was pinned (E2-2 still COULD): the hash algorithm, not the fixture, is under test.
  const pinned = backlogMd({ rows: withRow('E2-2', '| E2-2 | E2 | Report export | story | M | 4 | E0-1 | COULD | — | FL-2.A1 | TODO | — | — |') });
  const lf = project({ backlog: pinned });
  assert.equal(run(lf, '--fingerprint').out.trim(), '953a21d77d1e');
  const crlf = project({ backlog: pinned });
  fs.writeFileSync(backlogFile(crlf), readBacklog(crlf).replace(/\n/g, '\r\n'));
  assert.equal(run(crlf, '--fingerprint').out.trim(), '502e5aa27d20');
});

// ---------------------------------------------------------------------------------------------
// Shared places and **Touches:** (#529)
// ---------------------------------------------------------------------------------------------

const placesSection = (rows) => `
## Shared places

| Place | Path | Rule | Decided by | Note |
|---|---|---|---|---|
${rows.join('\n')}
`;
const PLACE_ROWS = [
  '| router | `src/routes.ts` | one file | — | |',
  '| i18n | `locales/` | per module | AD-1 | |',
  '| schema | `db/migrations/` | generated | AD-1 | |',
];
const archWith = (rows) => `${ARCHITECTURE}${placesSection(rows)}`;
const PLACES_ARCH = archWith(PLACE_ROWS);
const rulesOf = (register) => Object.fromEntries([...register.places].map(([id, p]) => [id, p.rule]));
const parsedOf = (dir) => {
  const f = readBacklogFiles(path.join(dir, '.agents', 'backlog.md'));
  return parseBacklog(f.md, { epicFiles: f.epicFiles });
};

test('shared places: the register is read from a published architecture; faulty rows warn and read as one file', () => {
  const places = loadInventory(project({ architecture: PLACES_ARCH })).places;
  assert.equal(places.present, true);
  assert.deepEqual(rulesOf(places), { router: 'one file', i18n: 'per module', schema: 'generated' });
  assert.equal(places.places.get('router').path, 'src/routes.ts');
  assert.deepEqual(places.warnings, []);

  const faulty = project({ architecture: archWith([...PLACE_ROWS,
    '| Bad_Id | `x/` | one file | — | |', '| cache | `cache/` | shared | — | |', '| tokens | `tokens.css` | per module | — | |'] ) });
  const fp = loadInventory(faulty).places;
  assert.equal(fp.places.has('Bad_Id'), false);
  assert.equal(fp.places.get('cache').rule, 'one file');
  assert.equal(fp.places.get('tokens').rule, 'one file');
  const r = run(faulty);
  assert.match(r.out, /warning: shared place row \(line \d+\): "Bad_Id" is not a place id — row skipped/);
  assert.match(r.out, /warning: shared place cache: unknown rule "shared" .*— read as one file/);
  assert.match(r.out, /warning: shared place tokens: per module names no active AD-n in Decided by — read as one file/);

  // The active state comes only from an explicit `active` row of the architecture's own ## Decisions.
  const variants = `${ARCHITECTURE.replace('| AD-5 |', '| AD-9 | orders | cache | redis | … | … | … | pending | — |\n| AD-5 |')}
## Notes

| AD | Note |
|---|---|
| AD-8 | outside the Decisions table |
${placesSection(['| i18n | `locales/` | per module | AD-3 | |', '| css | `dist/app.css` | generated | AD-9 | |', '| bundle | `dist/` | generated | AD-8 | |'])}`;
  const vp = loadInventory(project({ architecture: variants })).places;
  assert.deepEqual(rulesOf(vp), { i18n: 'one file', css: 'one file', bundle: 'one file' });
  assert.deepEqual(vp.warnings, [
    'shared place i18n: per module names no active AD-n in Decided by — read as one file',
    'shared place css: generated names no active AD-n in Decided by — read as one file',
    'shared place bundle: generated names no active AD-n in Decided by — read as one file',
  ]);

  const empty = loadInventory(project({ architecture: `${ARCHITECTURE}\n## Shared places\n\nNone — no file every feature edits\n` })).places;
  assert.equal(empty.present, true);
  assert.equal(empty.places.size, 0);
  assert.deepEqual(empty.warnings, []);
  // The template's prose paragraph may precede the `None — ` line.
  const prose = loadInventory(project({ architecture: `${ARCHITECTURE}\n## Shared places\n\nThe files two Tasks on different Nodes would edit.\n\nNone — no file every feature edits\n` })).places;
  assert.deepEqual([prose.present, prose.places.size, prose.warnings], [true, 0, []]);
  const reserved = loadInventory(project({ architecture: archWith(['| none | `x/` | one file | — | |']) })).places;
  assert.equal(reserved.places.size, 0);
  assert.match(reserved.warnings.join('\n'), /shared place row \(line \d+\): "none" is not a place id — row skipped/);

  const draft = loadInventory(project({ architecture: PLACES_ARCH.replace('## Decisions', '**Status:** draft\n\n## Decisions') })).places;
  assert.equal(draft.present, false);

  // --write renders the meta line and keeps the label line as content.
  const md = backlogMd();
  const dir = project({ architecture: PLACES_ARCH, backlog: md, epicFiles: epicFilesFor(md, { touches: { 'E1-2': 'router' } }) });
  const w = run(dir, '--write');
  assert.equal(w.code, 0, w.out);
  const text = fs.readFileSync(path.join(dir, EPIC_DIR, 'E1-ordering.md'), 'utf8');
  assert.match(text, /^> Size /m);
  assert.ok(text.split('\n').includes('**Touches:** router'), text);
});

test('shared places: a duplicated place id reads as one file in both row orders', () => {
  const perModule = '| router | `src/routes/` | per module | AD-1 | |';
  const oneFile = '| router | `src/routes.ts` | one file | — | |';
  for (const rows of [[perModule, oneFile], [oneFile, perModule]]) {
    const places = loadInventory(project({ architecture: archWith(rows) })).places;
    assert.equal(places.places.get('router').rule, 'one file');
    assert.ok(places.warnings.includes('shared place router: defined twice — read as one file'), places.warnings.join('\n'));
  }
});

test('touches: an unknown place id and none beside an id are errors', () => {
  const at = (touches) => shop({ touches }, { architecture: PLACES_ARCH });
  const cases = [
    ['cache', /^Task E1-2: unknown shared place cache \(not in docs\/architecture\.md ## Shared places\)$/],
    ['none, router', /^Task E1-2: \*\*Touches:\*\* none beside a place id$/],
    ['Router', /^Task E1-2: \*\*Touches:\*\* Router is not a place id/],
    [['router', 'none'], /^Epic file E1-ordering\.md: Task E1-2 has a second \*\*Touches:\*\* line \(line \d+\)$/],
    [['none', 'router'], /^Epic file E1-ordering\.md: Task E1-2 has a second \*\*Touches:\*\* line \(line \d+\)$/],
  ];
  for (const [value, re] of cases) {
    const dir = at({ 'E1-2': value });
    const res = check(dir);
    assert.ok(hasError(res, re), `${value}: ${res.errors.join('\n')}`);
    assert.equal(run(dir).code, 1, String(value));
  }
});

test('touches: a live product Task without a Touches line warns while a register exists', () => {
  const rows = [
    ...withRow('E2-2', '| E2-2 | E2 | Report export (withdrawn) | story | M | 4 | E0-1 | MUST | — | FL-2.A1 | TODO | — | — |')
      .map((r) => (r.startsWith('| E1-3 |') ? r.replace('| TODO |', '| DONE |') : r)),
    '| E2-3 | E2 | [audit:security] Security audit | tech | H | 8 | E2-1 | MUST | — | — | TODO | — | — |',
  ];
  const res = check(shop({ rows, touches: { 'E0-1': 'router' } }, { architecture: PLACES_ARCH }));
  assert.ok(res.warnings.includes('4 live Task(s) without a **Touches:** line while docs/architecture.md has ## Shared places (E0-2, E1-1, E1-2, E2-1) — write the places each edits, or none'), res.warnings.join('\n'));
  const bare = check(shop({ rows, touches: { 'E0-1': 'router' } }));
  assert.ok(!bare.warnings.some((w) => /without a \*\*Touches:\*\* line/.test(w)), bare.warnings.join('\n'));
});

test('touches: a per module place no CORE or DONE Task sets up warns', () => {
  const warning = /^shared place i18n is per module \(AD-1\) but no CORE or DONE Task traces AD-1 — set the registration up in CORE; until then the plan reads it as one file$/;
  const at = (rows) => shop({ rows, touches: { 'E1-2': 'i18n' } }, { architecture: PLACES_ARCH });
  const colliding = (dir) => collidingPlaces(parsedOf(dir), loadInventory(dir).places).get('E1-2') ?? [];
  const noCoreTrace = withRow('E0-1', '| E0-1 | E0 | Project scaffold | tech | H | 8 | — | CORE | platform-core | AD-2 | TODO | — | — |');

  const unset = at(noCoreTrace);
  const res = check(unset);
  assert.ok(res.warnings.some((w) => warning.test(w)), res.warnings.join('\n'));
  assert.deepEqual(colliding(unset), ['i18n']);

  const core = at(TASK_ROWS);
  assert.ok(!check(core).warnings.some((w) => warning.test(w)));
  assert.deepEqual(colliding(core), []);

  const done = at(noCoreTrace.map((r) => (r.startsWith('| E2-2 |') ? '| E2-2 | E2 | Report export | story | M | 4 | E0-1 | MUST | — | FL-2.A1, AD-1 | DONE | — | — |' : r)));
  assert.ok(!check(done).warnings.some((w) => warning.test(w)));
  assert.deepEqual(colliding(done), []);
});

test('touches: place names without a register warn and read as one file', () => {
  const dir = shop({ touches: { 'E1-2': 'router, cache' } });
  const res = check(dir);
  assert.ok(!res.errors.some((e) => /Touches|shared place/.test(e)), res.errors.join('\n'));
  assert.deepEqual(res.warnings.filter((w) => /shared place|Shared places|Touches/.test(w)),
    ['1 Task(s) name shared places but docs/architecture.md has no ## Shared places — every named place is read as one file']);
  assert.deepEqual(collidingPlaces(parsedOf(dir), loadInventory(dir).places).get('E1-2'), ['cache', 'router']);
});

// ---------------------------------------------------------------------------------------------
// History rule and AD successors (#531) — on scratch copies of the prd-contract `new` example
// ---------------------------------------------------------------------------------------------

const EXAMPLES = path.join(path.dirname(SCRIPT), 'tests', 'fixtures', 'prd-contract');
/** A scratch copy of one prd-contract example (`new` | `legacy`). */
function example(name = 'new') {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'backlog-example-'));
  fs.cpSync(path.join(EXAMPLES, name), dir, { recursive: true });
  return dir;
}
/** Rewrite one file of `dir` through `fn(text)`; asserts the text changed. */
function rewrite(dir, rel, fn) {
  const file = path.join(dir, rel);
  const before = fs.readFileSync(file, 'utf8');
  const after = fn(before);
  assert.notEqual(after, before, `${rel}: the rewrite applied`);
  fs.writeFileSync(file, after);
}
/** `text` with the table row whose first cell is `id` passed through `fn(cells)` (cells without the outer pipes). */
const editRow = (text, id, fn) => text.split('\n').map((l) => {
  if (!l.startsWith(`| ${id} |`)) return l;
  return `| ${fn(l.slice(2, -2).split(' | ')).join(' | ')} |`;
}).join('\n');
const setCell = (index, value) => (cells) => cells.map((c, i) => (i === index ? value : c));
// Column indexes: Task table Status 10, Ref 12; architecture Qualities and Decisions Status 7.
const STATUS = 10;
const REF = 12;
const ARCH_STATUS = 7;
const AD4_ROW = '| AD-4 | Ordering | data ownership | orders in a managed database with continuous backup | every order write | a lost paid order | Orders are written before the confirmation is shown. | active | `NFR-1` |';
const E1_11_ROW = '| E1-11 | E1 | Move orders to continuous backup | tech | M | 4 | E1-4 | MUST | — | AD-4 | TODO | — | — |';
const E1_11_BLOCK = `
## E1-11 — Move orders to continuous backup
> Size M (4) · Scope MUST · Depends on E1-4 · Traces AD-4
**Summary:** Orders move to a database with continuous backup.
**Goal:** the ordering store follows AD-4.
**In scope:** the store switch.
**Out of scope:** data archiving.
### Acceptance criteria
- **E1-11.AC1** — Given the switched store, when a paid order is written, then it is in the continuous backup.
`;

/** The history-rule example: AD-2 superseded by AD-4, NFR-2 withdrawn; `withE111` adds the Task tracing AD-4. */
function historyExample({ e18 = ['WIP', '—'], withE111 = true, ad2 = 'superseded by AD-4', withAd4 = true } = {}) {
  const dir = example('new');
  rewrite(dir, 'docs/architecture.md', (t) => {
    let out = editRow(t, 'AD-2', setCell(ARCH_STATUS, ad2));
    out = editRow(out, 'NFR-2', setCell(ARCH_STATUS, 'withdrawn'));
    if (withAd4) out = out.replace(/(\| AD-3 \|[^\n]*\n)/, `$1${AD4_ROW}\n`);
    return out;
  });
  rewrite(dir, '.agents/backlog.md', (t) => {
    let out = editRow(t, 'E1-8', (c) => setCell(REF, e18[1])(setCell(STATUS, e18[0])(c)));
    out = editRow(out, 'E1-9', setCell(REF, '.agents/specs/x.md'));
    if (withE111) out = out.replace(/(\| E1-10 \|[^\n]*\n)/, `$1${E1_11_ROW}\n`).replace('| one shop | 44 |', '| one shop | 48 |');
    return out;
  });
  if (withE111) rewrite(dir, '.agents/backlog/E1-pre-orders.md', (t) => `${t.trimEnd()}\n${E1_11_BLOCK}`);
  return dir;
}

test('history rule: a row-protected Task keeps a superseded or withdrawn architecture trace as a warning', () => {
  const res = check(historyExample());
  assert.ok(!res.errors.some((e) => /E1-8|E1-9/.test(e)), res.errors.join('\n'));
  assert.deepEqual(res.errors, [], res.errors.join('\n'));
  assert.ok(res.warnings.some((w) => w.includes('Task E1-8 (WIP) traces AD-2 (superseded) — history')), res.warnings.join('\n'));
  assert.ok(res.warnings.some((w) => w.includes('Task E1-9 (TODO) traces NFR-2 (withdrawn) — history')), res.warnings.join('\n'));

  // A protected predecessor never hides an uncovered active successor.
  const uncovered = historyExample({ withE111: false });
  rewrite(uncovered, 'docs/architecture.md', (t) => editRow(t, 'NFR-3', setCell(ARCH_STATUS, 'superseded by NFR-10'))
    .replace(/(\| NFR-9 \|[^\n]*\n)/, '$1| NFR-10 | Performance efficiency | the day\'s order list loads at once | p95 < 0.5 s | load test | conversation | 2026-02-01 | active |\n'));
  const cov = check(uncovered);
  assert.ok(cov.errors.includes('NFR-10: no Task and no outside row traces it'), cov.errors.join('\n'));
});

test('history rule: an unprotected TODO Task tracing a superseded AD is still an error', () => {
  const res = check(historyExample({ e18: ['TODO', '—'] }));
  assert.ok(res.errors.includes('Task E1-8: traces AD-2, superseded by AD-4 — trace AD-4 instead'), res.errors.join('\n'));
});

test('AD successor must be defined', () => {
  const res = check(historyExample({ ad2: 'superseded by AD-9', withAd4: false, withE111: false }));
  assert.ok(res.errors.includes('AD-2: superseded by AD-9, which is not defined'), res.errors.join('\n'));
});

// ---------------------------------------------------------------------------------------------
// Light-write carry (#531): --carry-capture / --carry-review on the prd-contract `new` example
// ---------------------------------------------------------------------------------------------

const EPIC_REL = '.agents/backlog/E1-pre-orders.md';
const MOCKUP_REL = '.agents/specs/design/Ready/orders.html';
/** A scratch `new` example with a fresh detail baseline recorded through the CLI. */
function carryExample({ prepare, design = 'skipped', mdir } = {}) {
  const dir = example('new');
  prepare?.(dir);
  const r = record(dir, { design, dir: mdir });
  assert.ok(r.out.includes('Baseline: recorded'), r.out);
  assert.equal(gate(dir).code, 0, gate(dir).out);
  return dir;
}
function capture(dir) {
  const out = path.join(dir, 'carry.json');
  const r = run(dir, '--carry-capture', '--out', out);
  assert.equal(r.code, 0, r.out);
  return out;
}
const carry = (dir, from, kinds, tasks, by = '/update-backlog') => run(dir, '--carry-review', '--from', from, '--kinds', kinds, '--tasks', tasks, '--by', by);
const syncRow = (dir, id, status, ref) => rewrite(dir, '.agents/backlog.md', (t) => editRow(t, id, (c) => setCell(REF, ref)(setCell(STATUS, status)(c))));
const retag = (dir, ac = 'E1-8.AC1') => rewrite(dir, EPIC_REL, (t) => t.replace(`**${ac}** — `, `**${ac}** — [reg P1] `));
const sidecarBytes = (dir) => fs.readFileSync(sidecarFile(dir));

test('carry: a Status and Ref sync keeps the review fresh', () => {
  const dir = carryExample();
  const cap = capture(dir);
  touch(dir, '.agents/plans/done/p.md', '# Plan\n\n**Tasks:** E1-3\n');
  syncRow(dir, 'E1-3', 'DONE', '.agents/plans/done/p.md');
  const r = carry(dir, cap, 'status,ref', 'E1-3');
  assert.equal(r.code, 0, r.out);
  assert.ok(r.out.includes('Review: carried (light: status,ref E1-3)'), r.out);
  assert.equal(gate(dir).code, 0, gate(dir).out);
});

test('carry: a retag keeps the review fresh', () => {
  const dir = carryExample();
  const cap = capture(dir);
  retag(dir);
  assert.equal(gate(dir).code, 1, 'a retag alone makes it stale');
  const r = carry(dir, cap, 'retag', 'E1-8');
  assert.equal(r.code, 0, r.out);
  assert.equal(gate(dir).code, 0, gate(dir).out);
});

test('carry: a link keeps the review fresh', () => {
  const dir = carryExample();
  const cap = capture(dir);
  touch(dir, MOCKUP_REL, '<p>orders</p>');
  rewrite(dir, EPIC_REL, (t) => t.replace('**Out of scope:** printing.', `**Out of scope:** printing.\n**Mockups:** ${MOCKUP_REL}`));
  const r = carry(dir, cap, 'link', 'E1-5');
  assert.equal(r.code, 0, r.out);
  assert.equal(gate(dir).code, 0, gate(dir).out);
});

test('carry: a retag and a link in CRLF Epic files keep the review fresh', () => {
  const crlf = (d) => { for (const rel of ['.agents/backlog.md', EPIC_REL]) rewrite(d, rel, (t) => t.replace(/\r?\n/g, '\r\n')); };
  const tagged = carryExample({ prepare: crlf });
  const cap = capture(tagged);
  retag(tagged);
  const r = carry(tagged, cap, 'retag', 'E1-8');
  assert.equal(r.code, 0, r.out);
  assert.equal(gate(tagged).code, 0, gate(tagged).out);

  const linked = carryExample({ prepare: crlf });
  const lcap = capture(linked);
  touch(linked, MOCKUP_REL, '<p>orders</p>');
  rewrite(linked, EPIC_REL, (t) => t.replace('**Out of scope:** printing.\r\n', `**Out of scope:** printing.\r\n**Mockups:** ${MOCKUP_REL}\r\n`));
  const l = carry(linked, lcap, 'link', 'E1-5');
  assert.equal(l.code, 0, l.out);
  assert.equal(gate(linked).code, 0, gate(linked).out);
});

test('carry: a criterion edit next to a retag is not carried', () => {
  const dir = carryExample();
  const cap = capture(dir);
  const before = sidecarBytes(dir);
  retag(dir);
  rewrite(dir, EPIC_REL, (t) => t.replace('restored to five minutes ago', 'restored to five days ago'));
  const r = carry(dir, cap, 'retag', 'E1-8');
  assert.equal(r.code, 1, r.out);
  assert.ok(r.out.includes('Review: not carried —'), r.out);
  assert.deepEqual(sidecarBytes(dir), before);
  assert.equal(gate(dir).code, 1, gate(dir).out);
});

test('carry: a Ref spec that changes the effective criteria is not carried', () => {
  const dir = carryExample();
  const cap = capture(dir);
  const spec = '.agents/specs/2026-02-01-pay.md';
  touch(dir, spec, '# Design: pay\n\n**Date:** 2026-02-01\n**Status:** Approved\n\n## Acceptance Criteria\n\n- **E1-3.AC1** — Given a pre-order, when the customer pays by card or wallet, then the payment is taken.\n');
  syncRow(dir, 'E1-3', 'TODO', spec);
  const r = carry(dir, cap, 'ref', 'E1-3');
  assert.equal(r.code, 1, r.out);
  assert.ok(r.out.includes('E1-3: the new Ref changes its effective criteria — run /check-backlog --since'), r.out);
  assert.equal(gate(dir).code, 1, gate(dir).out);
});

test('carry: a stale review is not carried', () => {
  const dir = carryExample();
  rewrite(dir, EPIC_REL, (t) => t.replace('whose cut-off has not passed', 'whose cut-off is still open'));
  const cap = capture(dir);
  syncRow(dir, 'E1-3', 'DONE', '—');
  const r = carry(dir, cap, 'status', 'E1-3');
  assert.equal(r.code, 1, r.out);
  assert.ok(r.out.includes('Review: not carried —'), r.out);
});

test('carry: a baseline replaced after the capture is not overwritten', () => {
  const dir = carryExample();
  const cap = capture(dir);
  const scoped = record(dir, { scope: 'E1' });
  assert.ok(scoped.out.includes('Baseline: maintained'), scoped.out);
  const before = sidecarBytes(dir);
  syncRow(dir, 'E1-3', 'DONE', '—');
  const r = carry(dir, cap, 'status', 'E1-3');
  assert.equal(r.code, 1, r.out);
  assert.ok(r.out.includes('Review: not carried —'), r.out);
  assert.deepEqual(sidecarBytes(dir), before);
});

test('carry: a changed reviewed mockup is not carried by a link', () => {
  const dir = carryExample({
    design: 'ran:1',
    prepare: (d) => {
      touch(d, MOCKUP_REL, '<p>orders</p>');
      rewrite(d, EPIC_REL, (t) => t.replace('**Out of scope:** printing.', `**Out of scope:** printing.\n**Mockups:** ${MOCKUP_REL}`));
    },
  });
  const cap = capture(dir);
  const before = sidecarBytes(dir);
  touch(dir, MOCKUP_REL, '<p>orders, changed</p>');
  touch(dir, '.agents/specs/design/Ready/list.html', '<p>list</p>');
  rewrite(dir, EPIC_REL, (t) => t.replace(`**Mockups:** ${MOCKUP_REL}`, `**Mockups:** ${MOCKUP_REL}, .agents/specs/design/Ready/list.html`));
  const r = carry(dir, cap, 'link', 'E1-5');
  assert.equal(r.code, 1, r.out);
  assert.ok(r.out.includes(MOCKUP_REL), r.out);
  assert.deepEqual(sidecarBytes(dir), before);
});

test('carry: a custom mockup directory survives the carry', () => {
  const dir = carryExample({ mdir: 'design/mockups' });
  const cap = capture(dir);
  syncRow(dir, 'E1-3', 'DONE', '—');
  const r = carry(dir, cap, 'status', 'E1-3');
  assert.equal(r.code, 0, r.out);
  assert.equal(JSON.parse(sidecarBytes(dir)).mockup_dir, 'design/mockups');
  assert.equal(gate(dir).code, 0, gate(dir).out);
});

test('carry: a retag and a Ref sync on one Task are carried together', () => {
  const both = (extra) => {
    const dir = carryExample();
    const cap = capture(dir);
    touch(dir, '.agents/plans/done/p8.md', '# Plan\n\n**Tasks:** E1-8\n');
    retag(dir);
    syncRow(dir, 'E1-8', 'TODO', '.agents/plans/done/p8.md');
    extra?.(dir);
    return { dir, r: carry(dir, cap, 'retag,ref', 'E1-8') };
  };
  const ok = both();
  assert.equal(ok.r.code, 0, ok.r.out);
  assert.equal(gate(ok.dir).code, 0, gate(ok.dir).out);
  const worded = both((dir) => rewrite(dir, EPIC_REL, (t) => t.replace('every paid order up to that point', 'every order up to that point')));
  assert.equal(worded.r.code, 1, worded.r.out);
});

test('carry: usage errors exit 2 and name the flag', () => {
  const dir = example('new');
  const r = run(dir, '--carry-review');
  assert.equal(r.code, 2, r.out);
  assert.ok(r.out.includes('--carry-review'), r.out);
  const bad = carry(dir, path.join(dir, 'x.json'), 'status,rename', 'E1-3');
  assert.equal(bad.code, 2, bad.out);
  const by = carry(dir, path.join(dir, 'x.json'), 'status', 'E1-3', '/check-backlog');
  assert.equal(by.code, 2, by.out);
});

test('carry: no baseline is reported, not an error', () => {
  const dir = example('new');
  const cap = capture(dir);
  syncRow(dir, 'E1-3', 'DONE', '—');
  const r = carry(dir, cap, 'status', 'E1-3', 'backlog-drift');
  assert.equal(r.code, 1, r.out);
  assert.ok(r.out.includes('Review: not carried — no review baseline'), r.out);
});

// ---------------------------------------------------------------------------------------------
// Adoption — Jira work adopted into a local backlog (#468, .agents/reference/jira-adoption.md)
// ---------------------------------------------------------------------------------------------

const ADOPTION_FIX = path.join(path.dirname(SCRIPT), 'tests', 'fixtures', 'adoption');
const ADOPTION_REL = '.agents/backlog/adoption.md';
const PAY_EPIC_REL = '.agents/backlog/E1-pay.md';
/** A scratch copy of fixtures/adoption/<name> (its real path, outside every git tree). */
function adoptionCopy(name) {
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'adoption-')));
  fs.cpSync(path.join(ADOPTION_FIX, name), dir, { recursive: true });
  return dir;
}
const setOwner = (dir, owner) => fs.writeFileSync(path.join(dir, '.claude', 'project-profile.json'), JSON.stringify({ workflow: { backlog_source: owner } }));

test('adoption: --next-ids resolves client criteria to the Jira source', () => {
  const out = runJson(adoptionCopy('client'), '--next-ids', 'E1-1', 'E1-2');
  const t = out.tasks['E1-1'];
  assert.deepEqual(t.adopted, { key: 'PAY_CORE-3', criteria: 'client', description: 'client' });
  assert.deepEqual(t.current, []);
  assert.equal(t.source, 'jira:PAY_CORE-3');
  for (const k of ['criteria', 'goal', 'inScope', 'outOfScope']) assert.ok(!t.missing.includes(k), `${k} in ${t.missing}`);
  assert.equal('adopted' in out.tasks['E1-2'], false);
  assert.equal('adoption' in out, false);
});

test('adoption: --next-ids keeps local criteria and marks them adopted', () => {
  const t = runJson(adoptionCopy('local'), '--next-ids', 'E1-1').tasks['E1-1'];
  assert.equal(t.current[0].id, 'E1-1.AC1');
  assert.equal(t.source, PAY_EPIC_REL);
  assert.deepEqual(t.adopted, { key: 'PAY_CORE-3', criteria: 'local', description: 'client' });
  assert.deepEqual(t.missing, []);
});

test('adoption: without adoption.md the output has no adoption fields', () => {
  const dir = adoptionCopy('client');
  fs.rmSync(path.join(dir, ADOPTION_REL));
  const out = runJson(dir, '--next-ids', 'E1-1');
  const t = out.tasks['E1-1'];
  assert.equal('adopted' in t, false);
  assert.equal('adoption' in out, false);
  assert.equal(t.source, PAY_EPIC_REL);
  assert.ok(t.missing.includes('criteria'), t.missing.join(', '));
});

test('adoption: an invalid adoption.md yields problems and no adopted Task', () => {
  const out = runJson(adoptionCopy('invalid'), '--next-ids');
  assert.equal(out.adoption.problems.length, 1, JSON.stringify(out.adoption));
  assert.match(out.adoption.problems[0], /adoption\.md line \d+: .*order/);
  for (const [id, t] of Object.entries(out.tasks)) assert.equal('adopted' in t, false, id);
});

test('adoption: a non-local plan owner never reads adoption.md', () => {
  for (const name of ['invalid', 'client']) {
    const dir = adoptionCopy(name);
    setOwner(dir, 'tracker');
    const out = runJson(dir, '--next-ids', 'E1-1');
    assert.equal('adoption' in out, false, name);
    assert.equal('adopted' in out.tasks['E1-1'], false, name);
  }
});

test('adoption: a withdrawn adopted Task keeps its history and gets the adopted field', () => {
  const dir = adoptionCopy('local');
  rewrite(dir, '.agents/backlog.md', (t) => t.replace('| Pay by card |', '| Pay by card (withdrawn) |'));
  rewrite(dir, PAY_EPIC_REL, (t) => t.replace('— Given a card,', '— (withdrawn) Given a card,'));
  const t = runJson(dir, '--next-ids', 'E1-1').tasks['E1-1'];
  assert.equal(t.current[0].withdrawn, true);
  assert.equal(t.source, PAY_EPIC_REL);
  assert.ok(t.adopted, JSON.stringify(t));
});

/** A `.agents/.pending-update` candidate of `dir`'s installed set (as /update-backlog builds it), with an optional edit. */
function adoptionCandidate(dir, { epic = (t) => t, adoption = null } = {}) {
  const files = [{ name: 'E1-pay.md', text: epic(fs.readFileSync(path.join(dir, PAY_EPIC_REL), 'utf8')) }];
  if (adoption !== null) files.push({ name: 'adoption.md', text: adoption });
  return writeCandidate(dir, fs.readFileSync(path.join(dir, '.agents', 'backlog.md'), 'utf8'), files, '# PRD\n');
}
const bytesOf = (...files) => files.map((f) => fs.readFileSync(f, 'utf8'));
const errorLines = (out) => out.split('\n').filter((l) => l.startsWith('error: '));
const E1_1_CRITERION = '### Acceptance criteria\n- **E1-1.AC1** — Given a card, when it is charged, then the payment succeeds.\n';
const underE11 = (text) => (t) => t.replace('**Summary:** Pay by card.\n', `**Summary:** Pay by card.\n${text}`);

test('adoption: a mixed full backlog passes the default check, --candidate and both write modes', () => {
  const dir = adoptionCopy('client');
  const r = run(dir);
  assert.equal(r.code, 0, r.out);
  assert.ok(!r.out.split('\n').some((l) => (l.startsWith('error: ') || /without Goal/.test(l)) && l.includes('E1-1')), r.out);
  assert.equal(run(dir, '--write').code, 0);
  const cand = adoptionCandidate(dir);
  const c = run(dir, '--candidate', cand);
  assert.equal(c.code, 0, c.out);
  const cw = run(dir, '--candidate', cand, '--write');
  assert.equal(cw.code, 0, cw.out);
});

test('adoption: the candidate is judged against the installed adoption.md', () => {
  const dir = adoptionCopy('client');
  const local = fs.readFileSync(path.join(dir, ADOPTION_REL), 'utf8').replace('| criteria | client |', '| criteria | local |');
  const cand = adoptionCandidate(dir, { epic: underE11(E1_1_CRITERION), adoption: local });
  const r = run(dir, '--candidate', cand);
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, /Task E1-1: criteria are client-owned \(adoption\.md, PAY_CORE-3\)/);
});

test('adoption: a local-owned Task with no criterion still errors', () => {
  const dir = adoptionCopy('local');
  rewrite(dir, PAY_EPIC_REL, (t) => t.replace(/- \*\*E1-1\.AC1\*\*.*\n/, ''));
  const r = run(dir);
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, /Task E1-1: no acceptance criterion/);
});

test('adoption: each malformed adoption.md problem is an error naming the line', () => {
  const ROW = '| E1-1 | PAY_CORE-3 | 2026-12-01 |';
  const cases = [
    ['no order author', (t) => t.replace('**Order author:** Dev Lead\n', ''), /no \*\*Order author:\*\* line/],
    ['agreed on not a date', (t) => t.replace('**Agreed on:** 2026-12-01', '**Agreed on:** soon'), /\*\*Agreed on:\*\* soon is not a date/],
    ['description row removed', (t) => t.replace('| description | client |\n', ''), /no description row in ## Ownership/],
    ['extra field', (t) => t.replace('| status | jira |\n', '| status | jira |\n| labels | local |\n'), /unknown field labels/],
    ['criteria twice', (t) => t.replace('| criteria | client |\n', '| criteria | client |\n| criteria | local |\n'), /field criteria twice/],
    ['description owner jira', (t) => t.replace('| description | client |', '| description | jira |'), /description owner jira \(client, local\)/],
    ['status owner local', (t) => t.replace('| status | jira |', '| status | local |'), /status owner local \(jira\)/],
    ['adopted rows removed', (t) => t.slice(0, t.indexOf('## Adopted rows')), /no ## Adopted rows table/],
    ['unknown Task', (t) => t.replace(ROW, '| E9-9 | PAY_CORE-3 | 2026-12-01 |'), /Task E9-9 not in the Task table/],
    ['key not the cell', (t) => t.replace(ROW, '| E1-1 | PAY_CORE-4 | 2026-12-01 |'), /key PAY_CORE-4 is not the Jira cell of E1-1 \(PAY_CORE-3\)/],
    ['key grammar', (t) => t.replace(ROW, '| E1-1 | pay-3 | 2026-12-01 |'), /pay-3 is not a Jira key/],
    ['Task twice', (t) => t.replace(ROW, `${ROW}\n${ROW}`), /Task E1-1 adopted twice/],
    ['key twice', (t) => t.replace(ROW, `${ROW}\n| E1-2 | PAY_CORE-3 | 2026-12-01 |`), /key PAY_CORE-3 adopted twice/],
    ['orphan row', (t) => t.replace(`|------------|\n${ROW}`, `|------------|\n\n${ROW}`), /table row outside a table/],
    ['two cells', (t) => t.replace(ROW, '| E1-1 | PAY_CORE-3 |'), /row has 2 cell\(s\) \(expected 3\)/],
  ];
  const expectOne = (dir, re, label) => {
    const r = run(dir);
    assert.equal(r.code, 1, `${label}: ${r.out}`);
    const hits = errorLines(r.out).filter((l) => /adoption\.md line \d+: /.test(l));
    assert.equal(hits.length, 1, `${label}: ${r.out}`);
    assert.match(hits[0], re, label);
  };
  for (const [label, fn, re] of cases) {
    const dir = adoptionCopy('client');
    rewrite(dir, ADOPTION_REL, fn);
    expectOne(dir, re, label);
  }
  // The key leading another Task's Jira cell.
  const other = adoptionCopy('client');
  rewrite(other, '.agents/backlog.md', (t) => t.replace('| TODO | — | — |', '| TODO | PAY_CORE-3 | — |'));
  expectOne(other, /key PAY_CORE-3 also leads the Jira cell of E1-2/, 'key leads another cell');
  // A record that resolves inside .agents/sources is never read.
  const src = adoptionCopy('client');
  fs.mkdirSync(path.join(src, '.agents', 'sources'));
  fs.renameSync(path.join(src, ADOPTION_REL), path.join(src, '.agents', 'sources', 'adoption.md'));
  fs.symlinkSync(path.join(src, '.agents', 'sources', 'adoption.md'), path.join(src, ADOPTION_REL));
  expectOne(src, /resolves inside \.agents\/sources/, 'symlink into sources');
  const out = runJson(src, '--next-ids', 'E1-1');
  assert.match(out.adoption.problems[0], /resolves inside \.agents\/sources/);
});

test('adoption: an invalid adoption.md never asks for local text on a keyed Task', () => {
  const dir = adoptionCopy('invalid');
  // The keyless E1-2 loses its Goal and its criterion: it still gets today's lines.
  rewrite(dir, PAY_EPIC_REL, (t) => t.replace('**Goal:** deliver refunds.\n', '').replace(/- \*\*E1-2\.AC1\*\*.*\n/, ''));
  const r = run(dir);
  assert.equal(r.code, 1, r.out);
  const lines = r.out.split('\n');
  assert.ok(errorLines(r.out).some((l) => /adoption\.md line \d+: /.test(l)), r.out);
  assert.ok(!lines.some((l) => /Task E1-1: no acceptance criterion/.test(l)), r.out);
  assert.ok(!lines.some((l) => /without Goal/.test(l) && l.includes('E1-1')), r.out);
  assert.ok(lines.some((l) => /^error: Task E1-2: no acceptance criterion/.test(l)), r.out);
  assert.ok(lines.some((l) => /^warning: .*without Goal \/ In scope \/ Out of scope \(E1-2\)/.test(l)), r.out);
});

test('adoption: a client-owned field written locally is an error and --write leaves the files unchanged', () => {
  const CRIT = /Task E1-1: criteria are client-owned \(adoption\.md, PAY_CORE-3\)/;
  const DESC = /Task E1-1: description is client-owned \(adoption\.md, PAY_CORE-3\)/;
  const variants = [
    ['local criterion', E1_1_CRITERION, CRIT],
    ['goal line', '**Goal:** pay.\n', DESC],
    ['blank in scope label', '**In scope:**\n', DESC],
    ['unnumbered bullet', '### Acceptance criteria\n- A card payment succeeds.\n', CRIT],
  ];
  for (const [label, text, re] of variants) {
    const dir = adoptionCopy('client');
    rewrite(dir, PAY_EPIC_REL, underE11(text));
    const r = run(dir);
    assert.equal(r.code, 1, `${label}: ${r.out}`);
    assert.match(r.out, re, label);
    const installed = [path.join(dir, '.agents', 'backlog.md'), path.join(dir, PAY_EPIC_REL)];
    const before = bytesOf(...installed);
    assert.equal(run(dir, '--write').code, 1, label);
    assert.deepEqual(bytesOf(...installed), before, label);
    const cand = adoptionCandidate(dir);
    const candFiles = [path.join(cand, 'backlog.md'), path.join(cand, 'backlog', 'E1-pay.md')];
    const candBefore = bytesOf(...candFiles);
    assert.equal(run(dir, '--candidate', cand, '--write').code, 1, label);
    assert.deepEqual(bytesOf(...candFiles), candBefore, label);
  }
  const history = adoptionCopy('client');
  rewrite(history, PAY_EPIC_REL, underE11('### Acceptance criteria\n- **E1-1.AC1** — (withdrawn) Given a card, when it is charged, then the payment succeeds.\n'));
  const h = run(history);
  assert.equal(h.code, 0, h.out);
});

test('adoption: a client-owned criterion in an approved Ref spec is an error', () => {
  const dir = adoptionCopy('client');
  const spec = '.agents/specs/2026-12-02-pay.md';
  fs.mkdirSync(path.join(dir, '.agents', 'specs'), { recursive: true });
  fs.writeFileSync(path.join(dir, spec), '# Design: pay\n\n**Status:** Approved\n\n## Acceptance Criteria\n\n- **E1-1.AC1** — Given a card, when it is charged, then the payment succeeds.\n');
  rewrite(dir, '.agents/backlog.md', (t) => t.replace('| TODO | PAY_CORE-3 (unverified) | — |', `| TODO | PAY_CORE-3 (unverified) | ${spec} |`));
  const r = run(dir);
  assert.equal(r.code, 1, r.out);
  assert.ok(errorLines(r.out).some((l) => /Task E1-1: criteria are client-owned \(adoption\.md, PAY_CORE-3\)/.test(l) && l.includes(spec)), r.out);
  const installed = [path.join(dir, '.agents', 'backlog.md'), path.join(dir, PAY_EPIC_REL)];
  const before = bytesOf(...installed);
  assert.equal(run(dir, '--write').code, 1);
  assert.deepEqual(bytesOf(...installed), before);
});

test('adoption: a critical flow carried only by client criteria warns, a local P0 holder clears it', () => {
  const discovery = DISCOVERY.replace('## Business rules', '### FL-3 — Pay\n\n**Critical:** yes\n\n- **FL-3.A1** — Pay the order\n\n## Business rules');
  const e21 = '| E2-1 | E2 | Report view | story | H | 8 | E1-2 | MUST | reporting | FL-2.A1, FL-3.A1, BR-1 | TODO | PAY-9 | — |';
  const noE21 = ACS.split('\n').filter((l) => !l.startsWith('- **E2-1.AC')).join('\n');
  const tagged = (e11) => regAcs({ ...(e11 ? { 'E1-1.AC1': lead('[reg P0]') } : {}), 'E1-2.AC1': lead('[reg P0]') }).split('\n').filter((l) => !l.startsWith('- **E2-1.AC')).join('\n');
  assert.notEqual(noE21, ACS);
  const adopt = (dir) => {
    fs.writeFileSync(path.join(dir, ADOPTION_REL), fs.readFileSync(path.join(ADOPTION_FIX, 'client', ADOPTION_REL), 'utf8')
      .replace('| description | client |', '| description | local |').replace('| E1-1 | PAY_CORE-3 | 2026-12-01 |', '| E2-1 | PAY-9 | 2026-12-01 |'));
    setOwner(dir, 'local');
    return dir;
  };
  const WARN = 'regression tag: FL-3 carried by client-owned criteria of PAY-9 — not checked locally';
  // Through the CLI the user runs; the generated project carries unrelated errors (exit 1), so the
  // case asserts the regression lines, as regErrors does in-process.
  const cli = (dir) => {
    const r = run(dir);
    assert.ok(r.code === 0 || r.code === 1, r.out);
    const lines = r.out.split('\n');
    return {
      errors: lines.filter((l) => l.startsWith(`error: ${REGRESSION_TAG_PREFIX}`)).map((l) => l.slice('error: '.length)),
      warnings: lines.filter((l) => l.startsWith('warning: ')).map((l) => l.slice('warning: '.length)),
      out: r.out,
    };
  };
  const only = cli(adopt(regProject({ discovery, rows: withRow('E2-1', e21), acs: tagged(true) })));
  assert.deepEqual(only.errors, [], only.out);
  assert.ok(only.warnings.includes(WARN), only.out);
  const e11 = '| E1-1 | E1 | Sign in | story | M | 4 | E0-2 | MUST | authn | R-1, FL-1.A1, FL-3.A1 | TODO | — | — |';
  const rows = withRow('E2-1', e21).map((r) => (r.startsWith('| E1-1 |') ? e11 : r));
  const held = cli(adopt(regProject({ discovery, rows, acs: tagged(true) })));
  assert.deepEqual(held.errors, [], held.out);
  assert.ok(!held.warnings.includes(WARN), held.out);
  const untagged = cli(adopt(regProject({ discovery, rows, acs: tagged(false) })));
  assert.deepEqual(untagged.errors, ['regression tag: FL-3 (critical flow): no [reg P0] criterion on the Tasks that trace it (E1-1, E2-1)'], untagged.out);
  assert.ok(!untagged.warnings.includes(WARN), untagged.out);
});

// ---------------------------------------------------------------------------------------------
// Adoption of a named Jira slice (#469): one key one row, --candidate --adoption
// ---------------------------------------------------------------------------------------------

const SLICE_REPO = path.join(path.dirname(SCRIPT), 'tests', 'fixtures', 'adoption-slice', 'repo');
/** A scratch copy of the #469 pilot project (its real path, outside every git tree). */
function sliceCopy() {
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'adoption-slice-')));
  fs.cpSync(SLICE_REPO, dir, { recursive: true });
  return dir;
}
/** `md` with the Jira cell of the Epic-map row (last cell) or Task row (before Ref) `id` set to `cell`. */
const setJira = (md, id, cell) => md.split('\n').map((l) => {
  if (!l.startsWith(`| ${id} |`)) return l;
  const parts = l.split('|');
  parts[/^E\d+$/.test(id) ? parts.length - 2 : parts.length - 3] = ` ${cell} `;
  return parts.join('|');
}).join('\n');
/** The candidate set of a slice copy under `.agents/.pending-update`: the installed files, passed through the edits. */
function sliceCandidate(dir, { backlog = (t) => t, adoption = (t) => t } = {}) {
  const cand = path.join(dir, '.agents', '.pending-update');
  fs.mkdirSync(path.join(cand, 'backlog'), { recursive: true });
  fs.copyFileSync(path.join(dir, 'docs', 'PRD.md'), path.join(cand, 'PRD.md'));
  fs.writeFileSync(path.join(cand, 'backlog.md'), backlog(fs.readFileSync(path.join(dir, '.agents', 'backlog.md'), 'utf8')));
  for (const f of ['E1-payments.md', 'E2-quality-upkeep.md']) fs.copyFileSync(path.join(dir, EPIC_DIR, f), path.join(cand, 'backlog', f));
  fs.writeFileSync(path.join(cand, 'backlog', 'adoption.md'), adoption(fs.readFileSync(path.join(dir, ADOPTION_REL), 'utf8')));
  return cand;
}
const ADDED_ROW = '| E1-1 | PAY-8 | 2026-12-15 |';
const appendRow = (row) => (t) => `${t}${row}\n`;
const CANDIDATE_CHANGED = 'adoption candidate changes the agreement —';
const ONLY_ADD = 'a candidate may only add adopted rows';

test('adoption: one Jira key in two rows is an error', () => {
  const dir = sliceCopy();
  rewrite(dir, '.agents/backlog.md', (t) => setJira(setJira(t, 'E1-1', 'PAY-8'), 'E1-2', 'PAY-8 (unverified)').replace('| Payment receipt |', '| Payment receipt (withdrawn) |'));
  let r = run(dir);
  assert.equal(r.code, 1, r.out);
  assert.ok(errorLines(r.out).includes('error: Jira key PAY-8 leads the Jira cells of E1-1 and E1-2 (one key, one row)'), r.out);
  const other = sliceCopy();
  rewrite(other, '.agents/backlog.md', (t) => setJira(setJira(t, 'E1', 'PAY-8'), 'E1-1', 'PAY-8'));
  r = run(other);
  assert.equal(r.code, 1, r.out);
  assert.ok(errorLines(r.out).includes('error: Jira key PAY-8 leads the Jira cells of E1 and E1-1 (one key, one row)'), r.out);
});

test('adoption: parseBacklog gives each Epic its Jira cell', () => {
  const md = fs.readFileSync(path.join(SLICE_REPO, '.agents', 'backlog.md'), 'utf8');
  const p = parseBacklog(setJira(md, 'E1', 'PAY-7'));
  assert.equal(p.epics[0].jira, 'PAY-7');
  assert.equal(p.epics[1].jira, null);
});

test('adoption: --candidate --adoption accepts a candidate that only adds adopted rows', () => {
  const dir = sliceCopy();
  sliceCandidate(dir, { backlog: (t) => setJira(t, 'E1-1', 'PAY-8'), adoption: appendRow(ADDED_ROW) });
  const r = run(dir, '--candidate', '.agents/.pending-update', '--adoption');
  assert.equal(r.code, 0, r.out);
  assert.ok(!r.out.includes('adoption candidate'), r.out);
});

test('adoption: --candidate --adoption refuses a candidate that changes the agreement or an installed row', () => {
  const refuses = (dir, line) => {
    const r = run(dir, '--candidate', '.agents/.pending-update', '--adoption');
    assert.equal(r.code, 1, r.out);
    const hit = errorLines(r.out).find((l) => l.includes(CANDIDATE_CHANGED));
    assert.ok(hit && hit.includes(ONLY_ADD) && hit.includes(`line ${line} differs from the installed record`), r.out);
  };
  let dir = sliceCopy();
  sliceCandidate(dir, { adoption: (t) => t.replace('| criteria | client |', '| criteria | local |') });
  refuses(dir, 10);
  dir = sliceCopy();
  sliceCandidate(dir, { adoption: (t) => t.replace('**Agreed with:** Client PO', '**Agreed with:** Client CTO') });
  refuses(dir, 2);
  dir = sliceCopy();
  rewrite(dir, '.agents/backlog.md', (t) => setJira(t, 'E1-1', 'PAY-8'));
  rewrite(dir, ADOPTION_REL, appendRow(ADDED_ROW));
  sliceCandidate(dir, { adoption: (t) => t.replace(`${ADDED_ROW}\n`, '') });
  refuses(dir, 18);
});

test('adoption: --candidate without --adoption judges by the installed record', () => {
  const dir = sliceCopy();
  sliceCandidate(dir, { adoption: (t) => t.replace('| criteria | client |', '| criteria | local |') });
  const r = run(dir, '--candidate', '.agents/.pending-update');
  assert.equal(r.code, 0, r.out);
  assert.ok(!r.out.includes('adoption candidate'), r.out);
});

test('adoption: --candidate --adoption feeds the candidate record to every nested check', () => {
  const discovery = DISCOVERY.replace('## Business rules', '### FL-3 — Pay\n\n**Critical:** yes\n\n- **FL-3.A1** — Pay the order\n\n## Business rules');
  const e21 = '| E2-1 | E2 | Report view | story | H | 8 | E1-2 | MUST | reporting | FL-2.A1, FL-3.A1, BR-1 | TODO | PAY-9 | — |';
  const acs = regAcs({ 'E1-1.AC1': lead('[reg P0]'), 'E1-2.AC1': lead('[reg P0]') }).split('\n').filter((l) => !l.startsWith('- **E2-1.AC')).join('\n');
  const dir = regProject({ discovery, rows: withRow('E2-1', e21), acs });
  const agreement = fs.readFileSync(path.join(ADOPTION_FIX, 'client', ADOPTION_REL), 'utf8').replace('| description | client |', '| description | local |');
  const installed = agreement.replace('| E1-1 | PAY_CORE-3 | 2026-12-01 |\n', '');
  assert.notEqual(installed, agreement);
  fs.writeFileSync(path.join(dir, ADOPTION_REL), installed);
  setOwner(dir, 'local');
  const backlogPath = path.join(dir, '.agents', 'backlog.md');
  const { md, epicFiles } = readBacklogFiles(backlogPath);
  const cand = writeCandidate(dir, md, epicFiles);
  fs.writeFileSync(path.join(cand, 'backlog', 'adoption.md'), `${installed}| E2-1 | PAY-9 | 2026-12-01 |\n`);
  const lines = (r) => r.out.split('\n');
  const regErr = (r) => lines(r).filter((l) => l.startsWith(`error: ${REGRESSION_TAG_PREFIX}`));
  const withRecord = run(dir, '--candidate', '.agents/.pending-update', '--adoption');
  assert.deepEqual(regErr(withRecord), [], withRecord.out);
  assert.ok(lines(withRecord).includes('warning: regression tag: FL-3 carried by client-owned criteria of PAY-9 — not checked locally'), withRecord.out);
  assert.ok(!withRecord.out.includes('Task E2-1: no acceptance criterion'), withRecord.out);
  const installedRecord = run(dir, '--candidate', '.agents/.pending-update');
  assert.deepEqual(regErr(installedRecord), ['error: regression tag: FL-3 (critical flow): no [reg P0] criterion on the Tasks that trace it (E2-1)'], installedRecord.out);
  const rec = readAdoption(dir, parseBacklog(md, { epicFiles }));
  assert.equal(rec.owners.criteria, 'client');
  assert.equal(rec.rows.size, 0);
});

test('adoption: --adoption without --candidate is a usage error', () => {
  const r = run(sliceCopy(), '--adoption');
  assert.equal(r.code, 2, r.out);
  assert.ok(r.out.includes('--adoption needs --candidate'), r.out);
});
