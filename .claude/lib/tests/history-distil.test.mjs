// Offline tests of the tracker-history distillation (#465): history-distil.mjs (select, approve, args,
// render, ledger), history-readiness.mjs, discovery-ledger.mjs and the distil-history workflow under a
// stub harness. Every CLI runs by a relative path from inside a temp git repo; the index store lives in a
// HISTORY_INDEX_HOME outside it. No network.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { spawnSync, execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

import { siteFingerprint, sha16 } from '../tracker-history.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const LIB = path.resolve(HERE, '..');
const REPO = path.resolve(HERE, '..', '..', '..');
const FIX = path.join(HERE, 'fixtures', 'history-distil');
const WORKFLOW = path.join(REPO, '.claude', 'workflows', 'distil-history.js');
const BASE_ENV = Object.fromEntries(Object.entries(process.env).filter(([k]) => !k.startsWith('GIT_')));
const ENV = { ...BASE_ENV, GIT_CONFIG_GLOBAL: '/dev/null', GIT_CONFIG_NOSYSTEM: '1' };
const LIBS = ['history-distil.mjs', 'history-readiness.mjs', 'discovery-ledger.mjs', 'history-index.mjs', 'tracker-history.mjs',
  'backlog-check.mjs', 'yaml-subset.mjs', 'plan-owner.mjs', 'coding-standards-render.mjs', 'backlog-source.sh'];
const DATE = '2026-12-15';
const SINCE = '2025-12-15';
const SITE = 'https://acme.atlassian.net';
const CONF_SITE = 'https://acme.atlassian.net/wiki';
const PART = sha16(`${SITE}\nacc-1`);
const AKIA = `AKIA${'Q'.repeat(16)}`;

// ---------------------------------------------------------------------------------------------
// Fixture helpers
// ---------------------------------------------------------------------------------------------

function git(cwd, ...args) {
  return execFileSync('git', ['-c', 'user.email=t@t', '-c', 'user.name=t', '-c', 'init.defaultBranch=main',
    '-c', 'commit.gpgsign=false', ...args], { cwd, encoding: 'utf8', env: ENV, stdio: ['ignore', 'pipe', 'pipe'] });
}
const tmp = (name) => fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), name)));
const fx = (name) => fs.readFileSync(path.join(FIX, name), 'utf8');
const read = (d, rel) => fs.readFileSync(path.join(d, rel), 'utf8');
const exists = (d, rel) => fs.existsSync(path.join(d, rel));
const sha256 = (s) => crypto.createHash('sha256').update(s).digest('hex');
function write(d, rel, text) {
  fs.mkdirSync(path.dirname(path.join(d, rel)), { recursive: true });
  fs.writeFileSync(path.join(d, rel), text);
}
const json = (d, rel) => JSON.parse(read(d, rel));
const writeJson = (d, rel, v) => write(d, rel, `${JSON.stringify(v, null, 2)}\n`);
const COVERAGE = '.agents/wiki/meta/history-coverage.json';
const PAGE = '.agents/wiki/concepts/billing.md';
const out = (name = 'o.json') => path.join(tmp('hdistil-out-'), name);

/** A temp git repo with the libraries, a wiki, a PRD and a discovery file. */
function repo({ schema = 'dev' } = {}) {
  const d = tmp('hdistil-');
  git(d, 'init', '-q');
  fs.mkdirSync(path.join(d, '.claude', 'lib'), { recursive: true });
  for (const f of LIBS) fs.copyFileSync(path.join(LIB, f), path.join(d, '.claude', 'lib', f));
  write(d, '.agents/wiki/SCHEMA.md', fx(`SCHEMA-${schema}.md`));
  write(d, '.agents/wiki/index.md', fx('index.md'));
  write(d, '.agents/wiki/log.md', fx('log.md'));
  write(d, 'docs/PRD.md', fx('PRD.md'));
  write(d, 'docs/discovery.md', fx('discovery.md'));
  write(d, '.env', `JIRA_URL=${SITE}\nJIRA_USERNAME=u\nJIRA_API_TOKEN=x\n`);
  return d;
}

/** Commits the module code the claims cite; returns the full sha. */
function codeCommit(d) {
  write(d, 'src/billing/invoice.js', 'export const invoice = () => 1;\n');
  write(d, 'src/other.js', 'export const other = 1;\n');
  git(d, 'add', 'src');
  git(d, 'commit', '-q', '-m', 'code');
  return git(d, 'rev-parse', 'HEAD').trim();
}

function record(d, over = {}) {
  const rec = {
    schema: 1, tracker: 'jira', threshold: 500, state: 'required', count: 612, bound: 'exact',
    counted_at: '2026-12-01T00:00:00Z', method: 'index sync (REST), unique ids', scope: { jira_projects: ['PROJ'] },
    per_project: { PROJ: { status: 'exact', keys: 612, code: '' } },
    access: {
      permitted_by: 'Client CTO', permitted_on: '2026-12-01', readers: ['distillation readers'], jira_projects: ['PROJ'],
      confluence_spaces: [], sites: [siteFingerprint('jira', SITE)], recorded_at: '2026-12-01T00:00:00Z',
    },
    ...over,
  };
  writeJson(d, '.agents/tracker-history.json', rec);
  return rec;
}

const iso = (day) => `${day}T10:00:00.000+0000`;
const pad = (n) => String(n).padStart(2, '0');

/** 120 rows: 80 Billing (30 recent, 10 decision, 8 clustered bugs, 4 discussed, 3 link hubs, 1 gone, 24 plain), 40 Auth. */
function buildRows() {
  const rows = [];
  const expect = {};
  const row = (n, over, preds) => {
    const key = `PROJ-${n}`;
    const r = {
      id: String(10000 + n), key, project: 'PROJ', type: 'Story', status: 'Done', status_category: 'done',
      created: iso('2023-05-01'), updated: iso('2024-06-01'), resolved: null, epic: null, parent: null,
      components: ['Billing'], labels: [], links: [], comments: 1, summary: `fixture summary ${n}`, ...over,
    };
    rows.push(r);
    if (preds) expect[key] = preds;
  };
  let n = 0;
  // Real calendar days only (a citation date is checked): the day stops at 28, the order stays the same.
  for (let i = 0; i < 30; i += 1) row(++n, { updated: iso(`2026-${pad((i % 9) + 1)}-${pad(Math.min(i + 1, 28))}`), comments: 2 }, ['recent']);
  for (let i = 0; i < 10; i += 1) row(++n, { labels: ['decision'], updated: iso(`2024-02-${pad(i + 1)}`) }, ['decision']);
  for (let i = 0; i < 8; i += 1) row(++n, { type: 'Bug', created: iso(`2024-03-${pad(i + 1)}`), updated: iso(`2024-04-${pad(i + 1)}`) }, ['incident-cluster']);
  for (let i = 0; i < 4; i += 1) row(++n, { comments: 40, updated: iso(`2024-05-${pad(i + 1)}`) }, ['discussed']);
  for (let i = 0; i < 3; i += 1) row(++n, { links: Array.from({ length: 6 }, (_, j) => ({ type: 'relates', dir: 'out', key: `PROJ-${j + 1}` })), updated: iso(`2024-07-${pad(i + 1)}`) }, ['link-hub']);
  row(++n, { gone: '2026-11-01' });
  for (let i = 0; i < 24; i += 1) row(++n, { updated: iso(`2023-08-${pad(i + 1)}`) });
  for (let i = 0; i < 40; i += 1) row(++n, { components: ['Auth'], updated: iso(`2026-02-${pad((i % 27) + 1)}`) });
  return { rows, expect };
}

function partition(home, { host = 'acme.atlassian.net', fp = PART, scopes = null, rows = null, gaps = [] } = {}) {
  const dir = path.join(home, host, fp);
  fs.mkdirSync(path.join(dir, 'jira'), { recursive: true });
  const built = rows ?? buildRows().rows;
  const sc = scopes ?? { 'jira/PROJ': { watermark: '2026-12-01T00:00:00.000Z', progress: null, last_run: { outcome: 'complete' }, swept_at: '2026-12-01T00:00:00.000Z', rows: 119, gone: 1 } };
  fs.writeFileSync(path.join(dir, 'manifest.json'), JSON.stringify({ schema: 1, host, deployment: 'cloud', account: fp, scopes: sc, gaps, redactions: [] }));
  for (const scope of Object.keys(sc)) {
    const p = scope.split('/')[1];
    fs.writeFileSync(path.join(dir, 'jira', `${p}.jsonl`), built.filter((r) => r.project === p).map((r) => `${JSON.stringify(r)}\n`).join(''));
  }
  return dir;
}

/** A repo with the record, the agreement and one partition. */
function fixture(opts = {}) {
  const d = repo(opts);
  record(d, opts.record);
  const sha = codeCommit(d);
  const home = tmp('hdistil-home-');
  partition(home, opts.partition);
  return { d, home, sha };
}

function cli(d, script, args, env = {}) {
  const r = spawnSync(process.execPath, [`.claude/lib/${script}`, ...args], { cwd: d, env: { ...ENV, ...env }, encoding: 'utf8' });
  return { status: r.status, stdout: r.stdout, stderr: r.stderr };
}
const distil = (f, args, env = {}) => cli(f.d, 'history-distil.mjs', args, { HISTORY_INDEX_HOME: f.home, ...env });

const SELECT = ['--area', 'billing=Billing', '--module', 'src/billing', '--date', DATE];
function selectTo(f, extra = []) {
  const p = out('p.json');
  const r = distil(f, ['select', ...SELECT, ...extra, '--out', p]);
  assert.equal(r.status, 0, r.stderr);
  return p;
}
function approveTopic(f, extra = []) {
  const p = selectTo(f, extra);
  const r = distil(f, ['approve', '--selection', p, '--approved-by', 'Dev Lead', '--client', 'Client CTO', '--on', DATE]);
  assert.equal(r.status, 0, r.stderr);
  return p;
}
const snapshot = (d, rels) => Object.fromEntries(rels.map((r) => [r, exists(d, r) ? read(d, r) : null]));

// ---------------------------------------------------------------------------------------------
// The ledger parser
// ---------------------------------------------------------------------------------------------

test('openQuestions moved unchanged and parkedQuestions finds parked lines', async () => {
  const { openQuestions, parkedQuestions, nextQid, questionEntries } = await import('../discovery-ledger.mjs');
  const { openQuestions: viaCoverage } = await import('../discover-coverage.mjs');
  const text = fx('discovery.md');
  assert.deepEqual([...openQuestions(text)].sort(), ['Q-1', 'Q-4', 'Q-5']);
  assert.deepEqual([...viaCoverage(text)].sort(), ['Q-1', 'Q-4', 'Q-5']);
  assert.deepEqual([...parkedQuestions(text)], ['Q-5']);
  assert.equal(nextQid(text), 6);
  const q4 = questionEntries(text).find((e) => e.id === 'Q-4');
  assert.ok(q4.text.includes('and who keeps them current?'), q4.text);
});

test('shownQuestions ignores a not-answered marker inside quoted client text', async () => {
  const { shownQuestions } = await import('../discovery-ledger.mjs');
  const text = [
    '## Clarifications', '',
    '- Q: Is the day fixed? → A: "see → A: not answered — Q-8" · respondent "PO" 2026-12-14 · route rule · basis: gap — x',
    '- Q: x → A: not answered — Q-6 · basis: gap — y', '',
    '## Open questions', '',
  ].join('\n');
  assert.deepEqual([...shownQuestions(text)], ['Q-6']);
});

test('historyEntry splits a history line outside quoted spans', async () => {
  const { historyEntry } = await import('../discovery-ledger.mjs');
  const line = '- **Q-9** — "Does it include · basis: net · ref hq-000000000000 ?" · basis: history billing 2026-12-15 — gap — "q · ref hq-111111111111 · x" · ref hq-0123456789ab · owner product owner · blocks slice 1: no';
  assert.deepEqual(historyEntry(line), {
    id: 'Q-9', text: '"Does it include · basis: net · ref hq-000000000000 ?"',
    basis: 'history billing 2026-12-15 — gap — "q · ref hq-111111111111 · x"', ref: 'hq-0123456789ab',
  });
  assert.equal(historyEntry('- **Q-1** — Who approves credit notes? · owner product owner · blocks slice 1: no'), null);
});

// ---------------------------------------------------------------------------------------------
// select · approve · args
// ---------------------------------------------------------------------------------------------

test('select proposes the area read set with predicates, exclusions and the estimate', () => {
  const f = fixture();
  const p = selectTo(f);
  const prop = JSON.parse(fs.readFileSync(p, 'utf8'));
  const { rows, expect } = buildRows();
  assert.equal(prop.topic, 'billing');
  const keys = prop.read.map((x) => x.key);
  for (const [key, preds] of Object.entries(expect)) {
    if (!key.startsWith('PROJ-') || rows.find((r) => r.key === key).components[0] !== 'Billing') continue;
    const got = prop.read.find((x) => x.key === key);
    assert.ok(got, key);
    assert.deepEqual(got.predicates, preds, key);
  }
  assert.equal(keys.length, 55);
  assert.equal(prop.excluded.gone, 1);
  assert.equal(prop.excluded[`no predicate — older than ${SINCE}`], 24);
  assert.equal(prop.unread, 24);
  assert.ok(prop.predicates_unavailable[0].startsWith('reopened'), prop.predicates_unavailable[0]);
  assert.deepEqual(prop.allowlist, { jira_projects: ['PROJ'], confluence_spaces: [] });
  assert.equal(prop.follow_cap, 20);
  assert.equal(prop.estimate.items, keys.length);
  assert.equal(prop.estimate.agents, Math.ceil(55 / 10) + 1);
  const auth = new Set(rows.filter((r) => r.components[0] === 'Auth').map((r) => r.key));
  assert.ok(!keys.some((k) => auth.has(k)));
  assert.ok(prop.components_without_area.includes('Auth'));
  // Age-independent predicates rank first, the recent-only rows after them.
  const firstRecent = prop.read.findIndex((x) => x.predicates.includes('recent'));
  assert.equal(firstRecent, 25);
});

test('select caps the read set and lists the rest as over cap', () => {
  const f = fixture();
  const prop = JSON.parse(fs.readFileSync(selectTo(f, ['--cap', '20']), 'utf8'));
  assert.equal(prop.read.length, 20);
  assert.ok(prop.read.every((x) => x.predicates.some((p) => p !== 'recent')));
  assert.equal(prop.excluded['over cap'], 35);
});

test('select prints counts only', () => {
  const f = fixture();
  const r = distil(f, ['select', ...SELECT, '--out', out()]);
  assert.equal(r.status, 0, r.stderr);
  const all = r.stdout + r.stderr;
  assert.ok(!all.includes('PROJ-'), all);
  assert.ok(!all.includes('fixture summary'), all);
  assert.ok(/^read=55$/m.test(r.stdout), r.stdout);
  assert.ok(/^estimate items=55 agents=7 tokens=\d+/m.test(r.stdout), r.stdout);
});

test('select refuses without the client agreement', () => {
  const f = fixture();
  const rec = json(f.d, '.agents/tracker-history.json');
  delete rec.access;
  writeJson(f.d, '.agents/tracker-history.json', rec);
  const o = out();
  const r = distil(f, ['select', ...SELECT, '--out', o]);
  assert.equal(r.status, 2);
  assert.ok(r.stderr.startsWith('history-distil: no client agreement'), r.stderr);
  assert.ok(!fs.existsSync(o));
});

test('select refuses an unagreed site', () => {
  const f = fixture();
  write(f.d, '.env', 'JIRA_URL=https://other.atlassian.net\n');
  const r = distil(f, ['select', ...SELECT, '--out', out()]);
  assert.equal(r.status, 2);
  assert.ok(r.stderr.includes('site not agreed'), r.stderr);
});

test('select refuses several matching partitions without --partition', () => {
  const f = fixture();
  const second = sha16(`${SITE}\nacc-2`);
  partition(f.home, { fp: second });
  const r = distil(f, ['select', ...SELECT, '--out', out()]);
  assert.equal(r.status, 2);
  assert.ok(r.stderr.includes(PART) && r.stderr.includes(second), r.stderr);
  assert.equal(distil(f, ['select', ...SELECT, '--partition', second, '--out', out()]).status, 0);
});

test('select lists components to a private file and prints counts only', () => {
  const f = fixture();
  const o = out('c.json');
  const r = distil(f, ['select', '--list-components', '--date', DATE, '--out', o]);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.stdout, 'components=2\n');
  const list = JSON.parse(fs.readFileSync(o, 'utf8'));
  // 80 Billing rows, one of them gone: a gone row is never read, so it is not counted either.
  assert.deepEqual(list.find((c) => c.component === 'Billing'), { component: 'Billing', rows: 79 });
  assert.deepEqual(list.find((c) => c.component === 'Auth'), { component: 'Auth', rows: 40 });
  const g = fixture();
  write(g.d, '.env', 'JIRA_URL=https://other.atlassian.net\n');
  const bad = distil(g, ['select', '--list-components', '--out', out('c.json')]);
  assert.equal(bad.status, 2);
  assert.ok(bad.stderr.includes('site not agreed'), bad.stderr);
});

test('select refuses an output path inside the repository', () => {
  const f = fixture();
  const inside = distil(f, ['select', ...SELECT, '--out', path.join(f.d, 'tmp', 'p.json')]);
  assert.equal(inside.status, 2);
  assert.equal(inside.stderr, 'history-distil: --out must be outside the repository\n');
  const upper = path.join(path.dirname(f.d), path.basename(f.d).toUpperCase());
  if (fs.existsSync(upper)) {
    const r = distil(f, ['select', ...SELECT, '--out', path.join(upper, 'p.json')]);
    assert.equal(r.status, 2);
    assert.ok(r.stderr.includes('--out must be outside the repository'), r.stderr);
  }
  const taken = out();
  fs.writeFileSync(taken, 'x');
  const r = distil(f, ['select', ...SELECT, '--out', taken]);
  assert.equal(r.status, 2);
  assert.ok(r.stderr.includes('--out exists'), r.stderr);
  assert.equal(fs.readFileSync(taken, 'utf8'), 'x');
});

test('select refuses a site with a port or a path', () => {
  const url = 'https://jira.acme.test:8443/jira';
  const f = fixture({ record: { access: { permitted_by: 'c', permitted_on: '2026-12-01', readers: ['r'], jira_projects: ['PROJ'], confluence_spaces: [], sites: [siteFingerprint('jira', url)] } } });
  write(f.d, '.env', `JIRA_URL=${url}\n`);
  partition(f.home, { host: 'jira.acme.test' });
  const r = distil(f, ['select', ...SELECT, '--out', out()]);
  assert.equal(r.status, 2);
  assert.ok(r.stderr.includes('site with a port or path'), r.stderr);
});

test('approve records both confirmations bound to the read set', () => {
  const f = fixture();
  const p = approveTopic(f);
  const prop = JSON.parse(fs.readFileSync(p, 'utf8'));
  const t = json(f.d, COVERAGE).topics.billing;
  assert.equal(t.status, 'selected');
  assert.equal(t.approved_by, 'Dev Lead');
  assert.equal(t.client, 'Client CTO');
  assert.equal(t.approved_on, DATE);
  assert.deepEqual(t.read, prop.read);
  assert.deepEqual(t.area, { components: ['Billing'], modules: ['src/billing'] });
  const keys = prop.read.map((x) => x.key);
  const canon = JSON.stringify({ keys, modules: ['src/billing'], allowlist: { jira_projects: ['PROJ'], confluence_spaces: [] }, follow_cap: 20 });
  assert.equal(t.read_sha256, sha256(canon));
  assert.equal(t.excluded.gone, 1);
  assert.equal(t.unread, 24);
  assert.ok(t.predicates_unavailable[0].startsWith('reopened'));
  assert.equal(t.estimate.items, 55);
  const again = distil(f, ['approve', '--selection', p, '--approved-by', 'Dev Lead', '--client', 'Client CTO', '--on', DATE]);
  assert.equal(again.status, 2);
  assert.ok(again.stderr.includes('topic already recorded'), again.stderr);
});

test('approve refuses a proposal that no longer matches the index', () => {
  const f = fixture();
  const p = selectTo(f);
  const prop = JSON.parse(fs.readFileSync(p, 'utf8'));
  prop.read.pop();
  prop.read.push({ key: 'PROJ-90', predicates: ['recent'] });
  fs.writeFileSync(p, JSON.stringify(prop));
  const r = distil(f, ['approve', '--selection', p, '--approved-by', 'Dev Lead', '--client', 'Client CTO', '--on', DATE]);
  assert.equal(r.status, 2);
  assert.equal(r.stderr, 'history-distil: proposal does not match a fresh selection\n');
  assert.ok(!exists(f.d, COVERAGE));
});

test('approve refuses without the client confirmation', () => {
  const f = fixture();
  const p = selectTo(f);
  const before = snapshot(f.d, [COVERAGE]);
  for (const args of [
    ['--selection', p, '--approved-by', 'Dev Lead', '--on', DATE],
    ['--selection', p, '--client', 'Client CTO', '--on', DATE],
  ]) {
    const r = distil(f, ['approve', ...args]);
    assert.equal(r.status, 2, r.stderr);
    assert.ok(/--client|--approved-by/.test(r.stderr), r.stderr);
    assert.deepEqual(snapshot(f.d, [COVERAGE]), before);
  }
  const prop = JSON.parse(fs.readFileSync(p, 'utf8'));
  prop.read = [];
  fs.writeFileSync(p, JSON.stringify(prop));
  const r = distil(f, ['approve', '--selection', p, '--approved-by', 'Dev Lead', '--client', 'Client CTO', '--on', DATE]);
  assert.equal(r.status, 2);
  assert.ok(r.stderr.includes('nothing to approve'), r.stderr);
  assert.deepEqual(snapshot(f.d, [COVERAGE]), before);
});

test('select refuses when no partition covers the agreed projects', () => {
  const home = tmp('hdistil-home-');
  const d = repo();
  record(d);
  codeCommit(d);
  partition(home, { scopes: { 'jira/OTHER': { watermark: null, progress: null, swept_at: '2026-12-01T00:00:00.000Z', rows: 0, gone: 0 } } });
  const r = distil({ d, home }, ['select', ...SELECT, '--out', out()]);
  assert.equal(r.status, 2);
  assert.ok(r.stderr.includes('no index partition covers the agreed projects'), r.stderr);
});

test('select refuses an index whose first walk did not finish', () => {
  const f = fixture({ partition: {
    scopes: { 'jira/PROJ': { watermark: null, progress: { lower: null, after_key: 'PROJ-40', run_started: '2026-12-01T00:00:00.000Z' }, swept_at: null, rows: 40, gone: 0 } },
    gaps: [{ scope: 'jira/PROJ', kind: 'run incomplete', detail: 'timeout page 3', since: '2026-12-01T00:00:00Z' }],
  } });
  const o = out();
  const r = distil(f, ['select', ...SELECT, '--out', o]);
  assert.equal(r.status, 2);
  assert.ok(r.stderr.includes('index incomplete for PROJ'), r.stderr);
  assert.ok(!fs.existsSync(o));
});

test('select refuses a topic whose page already exists', () => {
  const f = fixture();
  write(f.d, PAGE, '---\ntitle: Billing\nkeywords: [bill]\nsources: []\nupdated: 2026-11-01\n---\n\n# Billing\n');
  const r = distil(f, ['select', ...SELECT, '--out', out()]);
  assert.equal(r.status, 2);
  assert.ok(r.stderr.includes('page exists — choose another topic name'), r.stderr);
  const ok = distil(f, ['select', '--area', 'billing-history=Billing', '--module', 'src/billing', '--date', DATE, '--out', out()]);
  assert.equal(ok.status, 0, ok.stderr);
});

test('args refuses after the agreement narrows or the site changes', () => {
  const CONF_FP = siteFingerprint('confluence', CONF_SITE);
  const access = (over) => ({ permitted_by: 'Client CTO', permitted_on: '2026-12-01', readers: ['r'], jira_projects: ['PROJ'],
    confluence_spaces: ['DOC'], sites: [siteFingerprint('jira', SITE), CONF_FP], recorded_at: '2026-12-01T00:00:00Z', ...over });
  const setup = () => {
    const f = fixture({ record: { access: access() } });
    write(f.d, '.env', `JIRA_URL=${SITE}\nCONFLUENCE_URL=${CONF_SITE}\n`);
    approveTopic(f);
    assert.deepEqual(json(f.d, COVERAGE).topics.billing.allowlist, { jira_projects: ['PROJ'], confluence_spaces: ['DOC'] });
    return f;
  };
  let f = setup();
  record(f.d, { access: access({ confluence_spaces: [] }) });
  let r = distil(f, ['args', '--topic', 'billing', '--date', DATE, '--out', out()]);
  assert.equal(r.status, 2);
  assert.ok(r.stderr.includes('approved space outside the current agreement'), r.stderr);

  f = setup();
  record(f.d, { scope: { jira_projects: ['OTHER'] }, access: access({ jira_projects: ['OTHER'] }) });
  r = distil(f, ['args', '--topic', 'billing', '--date', DATE, '--out', out()]);
  assert.equal(r.status, 2);
  assert.ok(r.stderr.includes('approved keys outside the current agreement'), r.stderr);

  f = setup();
  const second = 'https://acme2.atlassian.net';
  record(f.d, { access: access({ sites: [siteFingerprint('jira', SITE), siteFingerprint('jira', second), CONF_FP] }) });
  write(f.d, '.env', `JIRA_URL=${second}\nCONFLUENCE_URL=${CONF_SITE}\n`);
  r = distil(f, ['args', '--topic', 'billing', '--date', DATE, '--out', out()]);
  assert.equal(r.status, 2);
  assert.ok(r.stderr.includes('site changed since approval'), r.stderr);
});

test('args writes the Workflow input from the approved record only', () => {
  const f = fixture();
  const p = approveTopic(f);
  const approved = JSON.parse(fs.readFileSync(p, 'utf8')).read.map((x) => x.key);
  fs.unlinkSync(p);
  const o = out('a.json');
  const r = distil(f, ['args', '--topic', 'billing', '--date', DATE, '--out', o]);
  assert.equal(r.status, 0, r.stderr);
  const a = JSON.parse(fs.readFileSync(o, 'utf8'));
  assert.deepEqual(a.keys, approved);
  assert.equal(a.topic, 'billing');
  assert.equal(a.followCap, 20);
  assert.deepEqual(a.modules, ['src/billing']);
  assert.equal(a.today, DATE);
  assert.ok(!r.stdout.includes('PROJ-'), r.stdout);

  const cov = json(f.d, COVERAGE);
  cov.topics.billing.read[0].key = 'PROJ-99';
  writeJson(f.d, COVERAGE, cov);
  r.edited = distil(f, ['args', '--topic', 'billing', '--date', DATE, '--out', out()]);
  assert.equal(r.edited.status, 2);
  assert.ok(r.edited.stderr.includes('approved read set changed'), r.edited.stderr);

  const rec = json(f.d, '.agents/tracker-history.json');
  delete rec.access;
  writeJson(f.d, '.agents/tracker-history.json', rec);
  const g = distil(f, ['args', '--topic', 'billing', '--date', DATE, '--out', out()]);
  assert.equal(g.status, 2);
  assert.ok(g.stderr.includes('no client agreement'), g.stderr);
});

// ---------------------------------------------------------------------------------------------
// render
// ---------------------------------------------------------------------------------------------

const LIVE = iso('2026-12-14');
const VERSIONS = Object.fromEntries(buildRows().rows.map((r) => [r.key, r.updated]));

/** An approved topic `billing` with its keys (proposal order) on the fixture. */
function distilled(opts = {}) {
  const f = fixture(opts);
  approveTopic(f);
  f.keys = json(f.d, COVERAGE).topics.billing.read.map((x) => x.key);
  f.failed = f.keys[54];
  f.truncated = f.keys[53];
  f.edited = f.keys[52];
  return f;
}
const ver = (f, k) => (k === f.edited ? LIVE : VERSIONS[k]);
const cite = (f, k, quote = `quote of ${k}`) => ({ key: k, version: ver(f, k), date: ver(f, k).slice(0, 10), quote });
const code = (f, p = 'src/billing/invoice.js') => [{ path: p, sha: f.sha }];
const claim = (f, id, kind, statement, keys, extra = {}) => ({
  id, kind, statement, state: 'observed', citations: keys.map((k) => cite(f, k)), code: code(f), ...extra,
});

/** The valid Workflow result of the fixture topic (render builds the title and summary). */
function result(f) {
  const K = f.keys;
  const reads = K.map((k) => {
    if (k === f.failed) return { key: k, status: 'failed', version: null, comments: { returned: 0, total: null, start_at: null, status: 'unknown' } };
    const status = k === f.truncated ? 'possibly-truncated' : 'complete';
    return { key: k, status: 'read', version: ver(f, k), comments: { returned: 1, total: 1, start_at: 0, status } };
  });
  return {
    reads,
    followed: [{ key: 'PROJ-200', from: K[0], version: iso('2025-01-01'), status: 'read' }],
    claims: [
      claim(f, 'd1', 'decision', 'Invoices are issued on the first day of each month.', [K[0]], { reason: 'The bank batch runs then.' }),
      claim(f, 'd2', 'decision', 'Multi-currency invoices are rejected at checkout.', [K[1]], { reason: 'reason missing' }),
      claim(f, 'd3', 'decision', 'The invoice day is fixed to the first.', [K[2]], { reason: 'reason missing' }),
      claim(f, 'd4', 'decision', 'Credit notes need an approver.', [K[3]], { reason: 'reason missing' }),
      claim(f, 'r1', 'rule', 'Invoice numbers are sequential per year.', [K[4]]),
      claim(f, 'r2', 'rule', 'Invoice numbers are sequential per customer.', [K[5]]),
      claim(f, 'r3', 'rule', 'Enterprise accounts get weekly invoices.', [K[6]]),
      claim(f, 't1', 'term', 'A proforma is an invoice draft sent before payment.', [K[7]]),
      claim(f, 'i1', 'integration', 'The ledger receives every issued invoice.', [K[8]], { contract: 'POST /ledger/entries with the total', owner: 'unknown' }),
      claim(f, 'f1', 'defect', 'Rounding drops one cent on split invoices.', [K[9], K[10]]),
      { ...claim(f, 's1', 'rule', 'Invoice numbers restart every month.', [K[11]]), state: 'superseded', superseded_by: 'r1' },
    ],
    conflicts: [{ claims: ['r1', 'r2'] }, { claims: ['r3'], prd_quote: 'Invoices are issued monthly.' }],
    questions: [
      { class: 'prd-conflict', for: ['r3'], prd_quote: 'Invoices are issued monthly.', subject: 'business', blocks_reason: 'Invoices are issued monthly.' },
      { class: 'conflict', for: ['r1', 'r2'], subject: 'business' },
      { class: 'gap', for: ['d2'], subject: 'business', blocks_reason: 'Multi-currency invoices — because later.' },
      { class: 'gap', for: ['d3'], subject: 'business', settled_by: 'Q-3' },
      { class: 'gap', for: ['d4'], subject: 'business', same_as: 'Q-1' },
      { class: 'gap', for: ['i1'], subject: 'technical' },
      { class: 'gap', for: ['zz'], subject: 'business' },
    ],
    keywords: ['invoice', 'ledger', 'proforma', 'rounding', 'approver', 'billing'],
    tokens: 4200,
  };
}

function renderWith(f, res, extra = []) {
  const p = out('result.json');
  fs.writeFileSync(p, JSON.stringify(res));
  f.resultFile = p;
  const date = extra.includes('--date') ? [] : ['--date', DATE];
  const r = distil(f, ['render', '--topic', 'billing', '--result', p, ...date, ...extra]);
  return { ...r, summary: r.status === 0 ? JSON.parse(r.stdout) : null };
}
const WIKI_FILES = [PAGE, '.agents/wiki/index.md', '.agents/wiki/log.md', COVERAGE];
const written = (f) => WIKI_FILES.map((r) => (exists(f.d, r) ? read(f.d, r) : '')).join('\n');
const refusedOf = (f) => Object.fromEntries(json(f.d, COVERAGE).topics.billing.refused.map((x) => [x.id, x.reason]));
const claimLine = (page, id) => page.split('\n').find((l) => l.startsWith(`- **${id}** · `));
/** A result with one valid claim and five keywords from it; `claims` are added beside it. */
function minimal(f, claims = [], over = {}) {
  return {
    reads: result(f).reads, followed: [],
    claims: [claim(f, 'd1', 'decision', 'Invoices are issued on the first day of each month.', [f.keys[0]], { reason: 'The bank batch runs then.' }), ...claims],
    conflicts: [], questions: [], keywords: ['issued', 'first', 'day', 'month', 'billing'], tokens: 100, ...over,
  };
}

test('render writes the cited topic page in the schema format', () => {
  const f = distilled();
  const r = renderWith(f, result(f));
  assert.equal(r.status, 0, r.stderr);
  const page = read(f.d, PAGE);
  const fm = /^---\n([\s\S]*?)\n---\n/.exec(page)[1].split('\n');
  const field = (k) => fm.find((l) => l.startsWith(`${k}: `))?.slice(k.length + 2);
  assert.ok(field('title').includes('History: billing'), field('title'));
  assert.equal(JSON.parse(field('keywords')).length, 6);
  const cited = f.keys.slice(0, 12);
  assert.deepEqual(JSON.parse(field('sources')), cited.map((k) => `jira:${k}@${ver(f, k)}`).sort());
  assert.equal(field('updated'), DATE);
  assert.equal(field('generator'), 'history-distil');
  assert.equal(field('status'), 'inferred');
  const body = page.slice(page.indexOf('\n---\n', 4) + 5);
  const head = body.split('\n').filter(Boolean);
  assert.equal(head[0], '# History: billing');
  assert.equal(head[1], '**Summary**: 11 claims from 12 issue records (inferred) — decision 4, rule 4, term 1, integration 1, defect 1');
  assert.ok(head[2].startsWith('**Sources**:'), head[2]);
  assert.equal(head[3], `**Last updated**: ${DATE}`);
  assert.equal(head[4], '---');
  for (const c of result(f).claims) {
    const line = claimLine(page, c.id);
    assert.ok(line, c.id);
    for (const part of [` · ${c.kind} · `, ` · ${c.state} · `, 'inferred', `src/billing/invoice.js@${f.sha}`]) assert.ok(line.includes(part), `${c.id}: ${part} in ${line}`);
    for (const x of c.citations) assert.ok(line.includes(`${x.key}@${x.version} (${x.date})`), line);
  }
  assert.ok(/^## Selection$/m.test(page) && page.includes('reopened') && page.includes('unread'), page);
  const index = read(f.d, '.agents/wiki/index.md');
  const concepts = index.slice(index.indexOf('## Concepts'), index.indexOf('## Reference'));
  assert.ok(concepts.includes('- [History: billing](concepts/billing.md) — history topic · 11 claims · inferred'), concepts);
  const log = read(f.d, '.agents/wiki/log.md').split('\n');
  const after = log.slice(log.indexOf('---') + 1).find((l) => l.trim());
  assert.ok(after.startsWith(`## [${DATE}] distil | billing — 11 claims, `), after);
  const t = json(f.d, COVERAGE).topics.billing;
  assert.equal(t.status, 'distilled');
  assert.deepEqual({ read: t.reads.read, failed: t.reads.failed, no_result: t.reads.no_result, comments_truncated: t.reads.comments_truncated },
    { read: 54, failed: 1, no_result: 0, comments_truncated: 1 });
  assert.equal(t.reads.keys.find((x) => x.key === f.failed).status, 'failed');
  assert.equal(t.reads.keys.find((x) => x.key === f.truncated).comments, 'possibly-truncated');
  assert.equal(t.measure.tokens, 4200);
  assert.equal(t.measure.client_minutes, null);
  assert.equal(t.measure.items_read, 54);
  assert.equal(t.page.sha256, sha256(page));
  assert.ok(!('pending_sha256' in t.page));
  assert.equal(t.distilled_on, DATE);
});

test('render keeps refused claim text out of every written file', () => {
  const f = distilled();
  const bad = { ...claim(f, 'r9', 'rule', 'Zebra discounts apply to wholesale partners.', []), citations: [] };
  const res = minimal(f, [bad], { keywords: ['issued', 'first', 'day', 'month', 'billing', 'zebra'], questions: [{ class: 'gap', for: ['r9'], subject: 'business' }] });
  const r = renderWith(f, res);
  assert.equal(r.status, 0, r.stderr);
  assert.ok(!/zebra/i.test(written(f)), 'refused text written');
  const reasons = json(f.d, COVERAGE).topics.billing.refused.map((x) => x.reason);
  assert.ok(reasons.includes('uncited') && reasons.includes('keyword without claim') && reasons.includes('question without candidate'), reasons.join());
});

test('render finishes its own interrupted page', () => {
  const f = distilled();
  assert.equal(renderWith(f, result(f)).status, 0);
  const cov = json(f.d, COVERAGE);
  const t = cov.topics.billing;
  t.page = { path: 'concepts/billing.md', pending_sha256: t.page.sha256 };
  t.status = 'selected';
  writeJson(f.d, COVERAGE, cov);
  const r = renderWith(f, result(f), ['--date', '2026-12-16']);
  assert.equal(r.status, 0, r.stderr);
  const page = read(f.d, PAGE);
  assert.ok(page.includes('updated: 2026-12-16'), page.slice(0, 300));
  const after = json(f.d, COVERAGE).topics.billing;
  assert.equal(after.page.sha256, sha256(page));
  assert.ok(!('pending_sha256' in after.page));
});

test('render refuses while another history write holds the wiki lock', () => {
  const f = distilled();
  const p = out('p2.json');
  assert.equal(distil(f, ['select', '--area', 'billing-two=Billing', '--module', 'src/billing', '--date', DATE, '--out', p]).status, 0);
  fs.mkdirSync(path.join(f.d, '.agents/wiki/meta/.history-distil.lock'));
  const before = snapshot(f.d, WIKI_FILES);
  const r = renderWith(f, result(f));
  assert.equal(r.status, 3);
  assert.ok(r.stderr.includes('.agents/wiki/meta/.history-distil.lock'), r.stderr);
  const a = distil(f, ['approve', '--selection', p, '--approved-by', 'Dev Lead', '--client', 'Client CTO', '--on', DATE]);
  assert.equal(a.status, 3);
  assert.deepEqual(snapshot(f.d, WIKI_FILES), before);
});

test('render refuses a page with fewer than five keywords', () => {
  const f = distilled();
  const before = snapshot(f.d, WIKI_FILES);
  const r = renderWith(f, { ...result(f), keywords: ['invoice', 'ledger', 'proforma', 'rounding', 'zzz'] });
  assert.equal(r.status, 2);
  assert.ok(r.stderr.includes('fewer than 5 keywords'), r.stderr);
  assert.deepEqual(snapshot(f.d, WIKI_FILES), before);
});

test('render refuses a code path that leaves its module', () => {
  const f = distilled();
  const paths = ['src/billing/../other.js', '/abs/src/billing/invoice.js', 'src/billing/./invoice.js'];
  const bad = paths.map((p, i) => ({ ...claim(f, `p${i + 1}`, 'rule', `Path case ${i + 1}.`, [f.keys[1]]), code: code(f, p) }));
  const r = renderWith(f, minimal(f, bad));
  assert.equal(r.status, 0, r.stderr);
  const refused = refusedOf(f);
  for (const id of ['p1', 'p2', 'p3']) assert.ok(['code path not at sha', 'outside the module roots'].includes(refused[id]), `${id}: ${refused[id]}`);
  const page = read(f.d, PAGE);
  for (const id of ['p1', 'p2', 'p3']) assert.ok(!claimLine(page, id), id);
});

test('render keys each candidate by class and evidence', () => {
  const f = distilled();
  const d5 = claim(f, 'd5', 'decision', 'Invoices are issued on the first day of each month.', [f.keys[1]], { reason: 'reason missing' });
  const res = minimal(f, [d5], {
    conflicts: [{ claims: ['d5'], prd_quote: 'Invoices are issued monthly.' }, { claims: ['d5'], prd_quote: 'Multi-currency invoices — because later.' }],
    questions: [
      { class: 'gap', for: ['d5'], subject: 'technical' },
      { class: 'prd-conflict', for: ['d5'], prd_quote: 'Invoices are issued monthly.', subject: 'technical' },
      { class: 'prd-conflict', for: ['d5'], prd_quote: 'Invoices are issued monthly.', subject: 'technical' },
    ],
  });
  const r = renderWith(f, res);
  assert.equal(r.status, 0, r.stderr);
  const qs = json(f.d, COVERAGE).topics.billing.questions.filter((q) => q.claims.includes('d5'));
  assert.equal(qs.length, 3);
  assert.equal(new Set(qs.map((q) => q.ref)).size, 3);
  assert.equal(qs.find((q) => q.class === 'gap').routing, 'handoff');
  const prd = qs.filter((q) => q.class === 'prd-conflict');
  assert.deepEqual(prd.map((q) => q.held).sort(), ['question qualification ambiguous', 'question unqualified']);
  assert.equal(r.summary.held, 2);
  const before = read(f.d, 'docs/discovery.md');
  const l = distil(f, ['ledger', '--topic', 'billing', '--date', DATE]);
  assert.equal(l.status, 0, l.stderr);
  assert.equal(read(f.d, 'docs/discovery.md'), before);
});

test('render cites the live version a reader saw', () => {
  const f = distilled();
  const kept = claim(f, 'c1', 'rule', 'Edited issues keep their live version.', [f.edited]);
  const stale = { ...claim(f, 'c2', 'rule', 'Stale citation.', [f.edited]), citations: [{ ...cite(f, f.edited), version: VERSIONS[f.edited] }] };
  const r = renderWith(f, minimal(f, [kept, stale]));
  assert.equal(r.status, 0, r.stderr);
  assert.ok(claimLine(read(f.d, PAGE), 'c1'));
  assert.equal(refusedOf(f).c2, 'version mismatch');
  assert.equal(json(f.d, COVERAGE).topics.billing.reads.keys.find((x) => x.key === f.edited).version, LIVE);
});

test("render keeps a refused item's id and git output out of every output", () => {
  const f = distilled();
  const secretId = { ...claim(f, AKIA, 'rule', 'Secret id claim.', []), citations: [] };
  const magic = { ...claim(f, 'm1', 'rule', 'Magic path claim.', [f.keys[1]]), code: code(f, ':(top)SENTINEL-465') };
  const r = renderWith(f, minimal(f, [secretId, magic]));
  assert.equal(r.status, 0, r.stderr);
  const refused = json(f.d, COVERAGE).topics.billing.refused;
  assert.ok(refused.some((x) => x.id === 'x1' && x.reason === 'uncited'), JSON.stringify(refused));
  assert.equal(refusedOf(f).m1, 'code path not at sha');
  for (const s of [AKIA, 'SENTINEL-465']) {
    assert.ok(!written(f).includes(s), s);
    assert.ok(!(r.stdout + r.stderr).includes(s), s);
  }
});

test('render keeps a valid claim when only its conflict or qualification is refused', () => {
  const f = distilled();
  const res = result(f);
  res.conflicts.push({ claims: ['r1'], prd_quote: 'Not in the PRD at all.' });
  res.questions.find((q) => q.for[0] === 'd3').settled_by = 'D-99';
  res.followed.push({ key: 'PROJ-201', from: 'PROJ-120', version: iso('2025-01-01'), status: 'read' });
  res.claims.push({ ...claim(f, 'c9', 'rule', 'Followed from nowhere.', []), citations: [{ key: 'PROJ-201', version: iso('2025-01-01'), date: '2025-01-01', quote: 'q' }] });
  const r = renderWith(f, res);
  assert.equal(r.status, 0, r.stderr);
  const page = read(f.d, PAGE);
  assert.ok(claimLine(page, 'r1') && claimLine(page, 'd3'));
  const t = json(f.d, COVERAGE).topics.billing;
  const reasons = t.refused.map((x) => x.reason);
  for (const c of ['PRD quote not found', 'settled reference not found', 'followed from unapproved key']) assert.ok(reasons.includes(c), c);
  assert.equal(t.questions.filter((q) => q.class === 'prd-conflict').length, 1);
  assert.equal(t.questions.find((q) => q.claims[0] === 'd3').held, 'settled reference not found');
  assert.equal(refusedOf(f).c9, 'citation outside the selection');
});

test('render refuses a settled_by that is not a settled record', () => {
  const f = distilled();
  write(f.d, 'docs/PRD.md', `${read(f.d, 'docs/PRD.md')}
## 5. Functional requirements

- **BR-1** — Credit notes are never "superseded" by refunds.
- **BR-2** — (withdrawn per D-2) Refunds go to the original card.

## 6. Non-functional requirements

| ID | Requirement | Status |
|---|---|---|
| NFR-1 | Invoices render within 2 s | withdrawn |

## Change log

### D-2 — Refund rule withdrawn
`);
  write(f.d, '.agents/memory/decisions.md', '# Decisions\n\n## [2025-03-02] Invoice numbering (imported from ADR: docs/adr/0007.md)\n\n**Chosen**: sequential numbers per year.\n**Why**: the auditor requires it.\n**Consequences**: a reset needs a new series.\n');
  write(f.d, 'docs/other.md', '- **BR-1** — a copy\n');
  const disc = read(f.d, 'docs/discovery.md').split('\n');
  const q1Line = disc.findIndex((l) => l.startsWith('- **Q-1**')) + 1;
  const refs = {
    g1: 'Q-99', g2: 'Q-1', g3: 'Q-2', g4: `docs/discovery.md:${q1Line}`, g5: 'docs/other.md:1', g6: 'BR-2', g7: 'NFR-1',
    g8: 'BR-1', g9: '.agents/memory/decisions.md:5', g10: '.agents/memory/decisions.md:6',
  };
  const claims = Object.keys(refs).map((id) => claim(f, id, 'decision', `Settled case ${id}.`, [f.keys[1]], { reason: 'reason missing' }));
  const questions = Object.entries(refs).map(([id, s]) => ({ class: 'gap', for: [id], subject: 'business', settled_by: s }));
  const r = renderWith(f, minimal(f, claims, { questions }));
  assert.equal(r.status, 0, r.stderr);
  const t = json(f.d, COVERAGE).topics.billing;
  const q = (id) => t.questions.find((x) => x.claims[0] === id);
  for (const id of ['g1', 'g2', 'g3', 'g4', 'g5', 'g6', 'g7', 'g10']) {
    assert.equal(q(id).held, 'settled reference not found', `${id} ${refs[id]}`);
    assert.ok(claimLine(read(f.d, PAGE), id), id);
  }
  for (const id of ['g8', 'g9']) {
    assert.equal(q(id).routing, 'settled', `${id} ${refs[id]}`);
    assert.equal(q(id).settled_by, refs[id]);
  }
});

test('render refuses a Scenario C wiki', () => {
  const f = distilled({ schema: 'both' });
  const before = snapshot(f.d, WIKI_FILES);
  const r = renderWith(f, result(f));
  assert.equal(r.status, 2);
  assert.equal(r.stderr, 'history-distil: history pages need a developer-only wiki (Scenario A)\n');
  assert.deepEqual(snapshot(f.d, WIKI_FILES), before);
  // The scenario table's own wording for C, copied into the section.
  const g = distilled({ schema: 'both' });
  write(g.d, '.agents/wiki/SCHEMA.md', read(g.d, '.agents/wiki/SCHEMA.md').replace(/^Both$/m, 'Both (Claude Code + product LLM)'));
  const was = snapshot(g.d, WIKI_FILES);
  const r2 = renderWith(g, result(g));
  assert.equal(r2.status, 2, r2.stderr);
  assert.ok(r2.stderr.includes('developer-only wiki'), r2.stderr);
  assert.deepEqual(snapshot(g.d, WIKI_FILES), was);
});

test('render refuses a quote that is not text', () => {
  const f = distilled();
  const K = f.keys;
  const res = minimal(f, [
    { ...claim(f, 'n1', 'rule', 'Array quote.', [K[1]]), citations: [{ ...cite(f, K[1]), quote: ['token', 'x'.repeat(300)] }] },
    claim(f, 'n2', 'rule', 'Text quote.', [K[1]]),
  ]);
  const r = renderWith(f, res);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(refusedOf(f).n1, 'citation incomplete');
  assert.ok(!claimLine(read(f.d, PAGE), 'n1'));
  assert.ok(claimLine(read(f.d, PAGE), 'n2'));
});

test('render refuses an uncited claim', () => {
  const f = distilled();
  const r = renderWith(f, minimal(f, [{ ...claim(f, 'u1', 'rule', 'Uncited rule.', []), citations: [] }]));
  assert.equal(r.status, 0, r.stderr);
  assert.ok(!claimLine(read(f.d, PAGE), 'u1'));
  assert.equal(refusedOf(f).u1, 'uncited');
});

test('render refuses each claim-contract violation with its code', () => {
  const f = distilled();
  fs.symlinkSync('invoice.js', path.join(f.d, 'src/billing/link.js'));
  git(f.d, 'add', 'src');
  git(f.d, 'commit', '-q', '-m', 'link');
  const linkSha = git(f.d, 'rev-parse', 'HEAD').trim();
  const K = f.keys;
  const base = (id) => claim(f, id, 'rule', `Contract case ${id}.`, [K[1]]);
  const followed = [{ key: 'OTHER-1', from: K[0], version: iso('2025-01-01'), status: 'read' },
    ...Array.from({ length: 21 }, (_, i) => ({ key: `PROJ-${300 + i}`, from: K[0], version: iso('2025-01-01'), status: 'read' }))];
  const fcite = (key) => [{ key, version: iso('2025-01-01'), date: '2025-01-01', quote: 'q' }];
  const rows = [
    ['v1', 'unknown kind', { kind: 'opinion' }],
    ['v2', 'state not allowed', { state: 'client-confirmed' }],
    ['v3', 'citation incomplete', { citations: [{ key: K[1], version: ver(f, K[1]) }] }],
    ['v4', 'citation outside the selection', { citations: [cite(f, 'PROJ-119')] }],
    ['v5', 'version mismatch', { citations: [{ ...cite(f, K[1]), version: iso('2020-01-01') }] }],
    ['v6', 'outside the allowlist', { citations: fcite('OTHER-1') }],
    ['v7', 'follow cap exceeded', { citations: fcite('PROJ-320') }],
    ['v8', 'no code anchor', { code: [] }],
    ['v9', 'code path not at sha', { code: [{ path: 'src/billing/invoice.js', sha: f.sha.slice(0, 7) }] }],
    ['v10', 'code path not at sha', { code: [{ path: 'src/billing', sha: f.sha }] }],
    ['v11', 'code path not at sha', { code: [{ path: 'src/billing/invoice.js', sha: 'main' }] }],
    ['v12', 'code path not at sha', { code: [{ path: 'src/billing/link.js', sha: linkSha }] }],
    ['v13', 'outside the module roots', { code: [{ path: 'src/other.js', sha: f.sha }] }],
    ['v14', 'decision without reason', { kind: 'decision' }],
    ['v15', 'integration incomplete', { kind: 'integration', contract: 'POST /x' }],
    ['v16', 'defect not recurring', { kind: 'defect' }],
    ['v17', 'superseded without successor', { state: 'superseded' }],
    ['v18', 'secret pattern', { citations: [cite(f, K[1], `token ${AKIA}`)] }],
    ['v19', 'quote too long', { citations: [cite(f, K[1], 'q'.repeat(201))] }],
    ['v20', 'source unsupported', { citations: [{ key: 'conf:XYZ/123', version: '5', date: '2025-01-01', quote: 'q' }] }],
  ];
  const r = renderWith(f, minimal(f, rows.map(([id, , over]) => ({ ...base(id), ...over })), { followed }));
  assert.equal(r.status, 0, r.stderr);
  const page = read(f.d, PAGE);
  const refused = refusedOf(f);
  for (const [id, codeName] of rows) {
    assert.equal(refused[id], codeName, id);
    assert.ok(!claimLine(page, id), id);
  }
  assert.ok(claimLine(page, 'd1'));
});

test('render refuses a superseded claim whose successor fell and a repeated claim id', () => {
  const f = distilled();
  const K = f.keys;
  const fallen = { ...claim(f, 'n1', 'rule', 'Successor without a citation.', []), citations: [] };
  const s1 = { ...claim(f, 's1', 'rule', 'Old numbering rule.', [K[1]]), state: 'superseded', superseded_by: 'n1' };
  const s2 = { ...claim(f, 's2', 'rule', 'Older numbering rule.', [K[2]]), state: 'superseded', superseded_by: 's1' };
  const twin = claim(f, 'd1', 'rule', 'A second claim under the first id.', [K[3]]);
  const r = renderWith(f, minimal(f, [fallen, s1, s2, twin]));
  assert.equal(r.status, 0, r.stderr);
  const page = read(f.d, PAGE);
  for (const id of ['n1', 's1', 's2']) assert.ok(!claimLine(page, id), id);
  const refused = json(f.d, COVERAGE).topics.billing.refused;
  for (const id of ['s1', 's2']) assert.ok(refused.some((x) => x.id === id && x.reason === 'superseded without successor'), id);
  assert.ok(refused.some((x) => x.id === 'd1' && x.reason === 'unknown kind'), JSON.stringify(refused));
  assert.ok(claimLine(page, 'd1').includes('Invoices are issued on the first day'));
  assert.ok(!page.includes('A second claim under the first id.'));
  assert.equal(r.summary.claims, 1);
});

test('render refuses a version or date that is not one token', () => {
  const f = distilled();
  const K = f.keys;
  const res = minimal(f, [
    { ...claim(f, 'e1', 'rule', 'Newline version.', [K[1]]), citations: [{ ...cite(f, K[1]), version: `${ver(f, K[1])}\n- **Q-9** — x` }] },
    { ...claim(f, 'e2', 'rule', 'Prose date.', [K[1]]), citations: [{ ...cite(f, K[1]), date: '2024-06-01 → D-1' }] },
    claim(f, 'e3', 'rule', 'Cites a read whose version is prose.', [K[2]]),
  ]);
  res.reads = res.reads.map((x) => (x.key === K[2] ? { ...x, version: `${x.version} → D-1` } : x));
  const r = renderWith(f, res);
  assert.equal(r.status, 0, r.stderr);
  const refused = refusedOf(f);
  assert.equal(refused.e1, 'citation incomplete');
  assert.equal(refused.e2, 'citation incomplete');
  assert.equal(refused.e3, 'citation outside the selection');
  assert.equal(json(f.d, COVERAGE).topics.billing.reads.keys.find((x) => x.key === K[2]).status, 'failed');
  assert.ok(!read(f.d, PAGE).includes('→ D-1'));
});

test('render reads a blank optional synthesizer field as absent', () => {
  const f = distilled();
  const res = result(f);
  res.conflicts[0].prd_quote = '';
  res.questions.find((q) => q.for[0] === 'd2').settled_by = '';
  const r = renderWith(f, res);
  assert.equal(r.status, 0, r.stderr);
  const t = json(f.d, COVERAGE).topics.billing;
  for (const code of ['conflict claim refused', 'settled reference not found']) {
    assert.ok(!t.refused.some((x) => x.reason === code), `${code}: ${JSON.stringify(t.refused)}`);
  }
  const q = (id) => t.questions.find((x) => x.claims.join() === id);
  assert.equal(q('r1,r2').routing, 'ledger');
  assert.equal(q('d2').routing, 'ledger');
});

test('render finishes its own interrupted re-render', () => {
  const f = distilled();
  assert.equal(renderWith(f, result(f)).status, 0);
  const first = read(f.d, PAGE);
  const concepts = path.join(f.d, '.agents/wiki/concepts');
  fs.chmodSync(concepts, 0o555);
  let r;
  try { r = renderWith(f, result(f), ['--date', '2026-12-16']); } finally { fs.chmodSync(concepts, 0o755); }
  assert.notEqual(r.status, 0, 'the page write fails after the pending coverage write');
  assert.equal(read(f.d, PAGE), first);
  assert.ok(json(f.d, COVERAGE).topics.billing.page.pending_sha256);
  r = renderWith(f, result(f), ['--date', '2026-12-16']);
  assert.equal(r.status, 0, r.stderr);
  const page = read(f.d, PAGE);
  assert.ok(page.includes('updated: 2026-12-16'), page.slice(0, 300));
  assert.equal(json(f.d, COVERAGE).topics.billing.page.sha256, sha256(page));
});

test('render counts reads per key and never a missing result as read', () => {
  const f = distilled();
  const res = minimal(f, [claim(f, 'n1', 'rule', 'No result claim.', [f.keys[20]])]);
  res.reads = res.reads.filter((x) => x.key !== f.keys[20]);
  const r = renderWith(f, res);
  assert.equal(r.status, 0, r.stderr);
  const t = json(f.d, COVERAGE).topics.billing;
  assert.equal(t.reads.no_result, 1);
  assert.equal(t.reads.keys.find((x) => x.key === f.keys[20]).status, 'unread — no reader result');
  assert.equal(refusedOf(f).n1, 'citation outside the selection');
  assert.equal(t.measure.items_read, t.reads.read);
  assert.equal(t.reads.read, 53);
});

test('render refuses a product wiki', () => {
  const f = distilled({ schema: 'product' });
  const before = snapshot(f.d, WIKI_FILES);
  const r = renderWith(f, result(f));
  assert.equal(r.status, 2);
  assert.equal(r.stderr, 'history-distil: history pages need a developer-only wiki (Scenario A)\n');
  assert.deepEqual(snapshot(f.d, WIKI_FILES), before);
});

test('render never overwrites a hand-written page', () => {
  let f = distilled();
  write(f.d, PAGE, '---\ntitle: Billing\n---\n\n# Billing\n');
  let r = renderWith(f, result(f));
  assert.equal(r.status, 2);
  assert.equal(read(f.d, PAGE), '---\ntitle: Billing\n---\n\n# Billing\n');
  f = distilled();
  assert.equal(renderWith(f, result(f)).status, 0);
  assert.equal(renderWith(f, result(f)).status, 0);
  write(f.d, PAGE, `${read(f.d, PAGE)}\nHand note.\n`);
  r = renderWith(f, result(f));
  assert.equal(r.status, 2);
  assert.ok(read(f.d, PAGE).endsWith('Hand note.\n'));
});

test('render writes nothing when every claim is refused', () => {
  const f = distilled();
  const before = snapshot(f.d, WIKI_FILES);
  const res = minimal(f);
  res.claims = res.claims.map((c) => ({ ...c, citations: [] }));
  const r = renderWith(f, res);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.summary.notWritten, 'nothing survived');
  assert.equal(r.summary.refused.uncited, 1);
  assert.deepEqual(snapshot(f.d, WIKI_FILES), before);
  assert.equal(json(f.d, COVERAGE).topics.billing.status, 'selected');
  assert.ok(!exists(f.d, PAGE));
});

test('render routes technical and settled questions away from the ledger', () => {
  const f = distilled();
  const r = renderWith(f, result(f));
  assert.equal(r.status, 0, r.stderr);
  const t = json(f.d, COVERAGE).topics.billing;
  assert.ok(t.handoffs.some((h) => h.claims.includes('i1')), JSON.stringify(t.handoffs));
  const q = (id) => t.questions.find((x) => x.claims.join() === id);
  assert.equal(q('d3').settled_by, 'Q-3');
  assert.equal(q('d3').id, null);
  assert.equal(q('d4').linked, 'Q-1');
  const ledger = t.questions.filter((x) => x.routing === 'ledger');
  assert.deepEqual(ledger.map((x) => [x.claims.join(','), x.class, x.blocks]),
    [['r3', 'prd-conflict', 'yes'], ['r1,r2', 'conflict', 'no'], ['d2', 'gap', 'no']]);
  for (const x of ledger) for (const k of ['ref', 'class', 'claims', 'text', 'basis', 'blocks', 'routing']) assert.ok(k in x, k);
  assert.ok(ledger.every((x) => /^hq-[0-9a-f]{12}$/.test(x.ref)));
  assert.ok(t.refused.some((x) => x.reason === 'question without candidate'));
  assert.ok(!t.questions.some((x) => x.claims.includes('zz')));
});

test('no refused text reaches stdout or stderr', () => {
  const f = distilled();
  const res = result(f);
  res.claims.push({ ...claim(f, 'z1', 'rule', 'Refused statement alpha.', []), citations: [] });
  res.claims.push({ ...claim(f, 'z2', 'rule', 'Refused statement beta.', [f.keys[1]]), citations: [cite(f, f.keys[1], `leak ${AKIA}`)] });
  const a = renderWith(f, res);
  assert.equal(a.status, 0, a.stderr);
  const g = distilled({ schema: 'product' });
  const b = renderWith(g, result(g));
  const all = [a.stdout, a.stderr, b.stdout, b.stderr].join('\n');
  for (const c of res.claims) {
    assert.ok(!all.includes(c.statement), c.statement);
    for (const x of c.citations) assert.ok(!all.includes(x.quote), x.quote);
  }
  assert.ok(!all.includes(AKIA));
});

// ---------------------------------------------------------------------------------------------
// ledger
// ---------------------------------------------------------------------------------------------

const LEDGER_LINE = /^- \*\*Q-\d+\*\* — .+ · basis: history billing \d{4}-\d{2}-\d{2} — .+ · ref hq-[0-9a-f]{12} · owner product owner · blocks slice 1: (yes|no)$/;
const DECIDING_FILES = ['docs/discovery.md', 'docs/PRD.md', COVERAGE];
const DISC = 'docs/discovery.md';
const PRD = 'docs/PRD.md';

/** A rendered topic; `before(f)` runs between approve and render. */
function rendered(opts = {}, before = () => {}, res = result) {
  const f = distilled(opts);
  before(f);
  const r = renderWith(f, res(f));
  assert.equal(r.status, 0, r.stderr);
  return f;
}
function ledger(f) {
  const r = distil(f, ['ledger', '--topic', 'billing', '--date', DATE]);
  return { ...r, summary: r.status === 0 ? JSON.parse(r.stdout) : null };
}
const qLine = (text, id) => text.split('\n').find((l) => l.startsWith(`- **${id}** — `));
const prdLine = (text, id) => text.split('\n').find((l) => l.startsWith(`- \`${id}\` — `));
const qOf = (f, claims) => json(f.d, COVERAGE).topics.billing.questions.find((x) => x.claims.join() === claims);

test('ledger appends ranked Q-n and mirrors PRD 13', () => {
  const f = rendered();
  fs.rmSync(f.resultFile);
  const l = ledger(f);
  assert.equal(l.status, 0, l.stderr);
  assert.deepEqual(l.summary.written, ['Q-6', 'Q-7', 'Q-8']);
  assert.deepEqual(l.summary.linked, ['Q-1']);
  const disc = read(f.d, DISC);
  const lines = disc.split('\n');
  const at = (id) => lines.indexOf(qLine(disc, id));
  assert.ok(lines.indexOf('## Open questions') < at('Q-6') && at('Q-6') < at('Q-7') && at('Q-7') < at('Q-8'));
  const blocks = { 'Q-6': 'yes', 'Q-7': 'no', 'Q-8': 'no' };
  const owners = { 'Q-6': 'r3', 'Q-7': 'r1,r2', 'Q-8': 'd2' };
  for (const [id, b] of Object.entries(blocks)) {
    const line = qLine(disc, id);
    assert.match(line, LEDGER_LINE);
    assert.ok(line.endsWith(`blocks slice 1: ${b}`), line);
    const q = qOf(f, owners[id]);
    assert.equal(q.id, id);
    assert.ok(line.includes(`· ref ${q.ref} ·`), line);
    const p = prdLine(read(f.d, PRD), id);
    assert.ok(p && p.endsWith(`· owner product owner · blocks slice 1: ${b}`), p);
  }
  assert.equal(lines.filter((x) => x.includes(' · ref hq-')).length, 3);
  for (const c of ['d3', 'd4', 'i1']) assert.equal(qOf(f, c)?.id ?? null, null, c);
  assert.equal(qOf(f, 'd4').linked, 'Q-1');
});

test('ledger is idempotent and recovers after an interrupted write', () => {
  const f = rendered();
  assert.equal(ledger(f).status, 0);
  const once = snapshot(f.d, DECIDING_FILES);
  const again = ledger(f);
  assert.equal(again.status, 0, again.stderr);
  assert.deepEqual(again.summary.written, []);
  assert.deepEqual(snapshot(f.d, DECIDING_FILES), once);
  write(f.d, PRD, read(f.d, PRD).split('\n').filter((x) => !/^- `Q-[678]` — /.test(x)).join('\n'));
  const cov = json(f.d, COVERAGE);
  for (const q of cov.topics.billing.questions) q.id = null;
  writeJson(f.d, COVERAGE, cov);
  const third = ledger(f);
  assert.equal(third.status, 0, third.stderr);
  assert.deepEqual(third.summary.written, []);
  assert.deepEqual(third.summary.reused, ['Q-6', 'Q-7', 'Q-8']);
  assert.deepEqual(snapshot(f.d, DECIDING_FILES), once);
});

test('ledger does not reopen a question /discover closed', async () => {
  const { openQuestions, parkedQuestions } = await import('../discovery-ledger.mjs');
  const f = rendered();
  assert.equal(ledger(f).status, 0);
  const disc = read(f.d, DISC).split('\n').map((x) => {
    if (x.startsWith('- **Q-7** — ')) return `${x} → answered in session 2026-12-16`;
    if (x.startsWith('- **Q-8** — ')) return `${x} · decided in session 2026-12-16: no — a full /discover run writes it`;
    return x;
  }).join('\n');
  write(f.d, DISC, disc);
  write(f.d, PRD, read(f.d, PRD).split('\n').filter((x) => !x.startsWith('- `Q-7` — ')).join('\n'));
  const l = ledger(f);
  assert.equal(l.status, 0, l.stderr);
  assert.equal(prdLine(read(f.d, PRD), 'Q-7'), undefined);
  assert.equal(qOf(f, 'r1,r2').id, 'Q-7');
  assert.equal(read(f.d, DISC), disc);
  assert.ok(!openQuestions(disc).has('Q-7'));
  assert.ok(parkedQuestions(read(f.d, DISC)).has('Q-8'));
});

test('ledger creates discovery.md under the lock when absent', () => {
  const f = rendered({}, (g) => fs.rmSync(path.join(g.d, DISC)));
  const l = ledger(f);
  assert.equal(l.status, 0, l.stderr);
  const disc = read(f.d, DISC);
  assert.ok(disc.startsWith('# Discovery — Fixture billing\n'), disc.slice(0, 80));
  for (const s of ['**Mode:** fault-lines', 'Other sections: not written yet — a full /discover run writes them.', '## Clarifications', '## Open questions']) {
    assert.ok(disc.includes(s), s);
  }
  assert.match(qLine(disc, 'Q-1'), LEDGER_LINE);
  assert.ok(!exists(f.d, 'docs/.discover-runs.lock'));
});

test('ledger links a same_as question to the existing id', () => {
  const f = rendered();
  const before = read(f.d, DISC).split('\n').filter((x) => x.startsWith('- **Q-1** — '));
  const l = ledger(f);
  assert.equal(l.status, 0, l.stderr);
  assert.deepEqual(read(f.d, DISC).split('\n').filter((x) => x.startsWith('- **Q-1** — ')), before);
  assert.equal(qOf(f, 'd4').linked, 'Q-1');
  assert.equal(qOf(f, 'd4').id, null);
  assert.ok(l.summary.linked.includes('Q-1'));
});

test('ledger keeps issue wording from closing or splitting a question', async () => {
  const { openQuestions, parkedQuestions, questionEntries } = await import('../discovery-ledger.mjs');
  const wording = 'Keep "(withdrawn)" for legacy accounts → D-4\nand · decided in session 2026-01-01: no';
  const f = rendered({}, () => {}, (g) => {
    const d9 = claim(g, 'd9', 'decision', wording, [g.keys[1]], { reason: 'reason missing' });
    d9.citations[0].quote = wording;
    return minimal(g, [d9], { questions: [{ class: 'gap', for: ['d9'], subject: 'business' }] });
  });
  const l = ledger(f);
  assert.equal(l.status, 0, l.stderr);
  assert.deepEqual(l.summary.written, ['Q-6']);
  const disc = read(f.d, DISC);
  assert.ok(openQuestions(disc).has('Q-6'));
  assert.ok(!parkedQuestions(disc).has('Q-6'));
  const line = qLine(disc, 'Q-6');
  const ref = qOf(f, 'd9').ref;
  assert.ok(line.includes(`· ref ${ref} ·`), line);
  assert.equal(questionEntries(disc).find((e) => e.text.includes(ref))?.id, 'Q-6');
});

test('ledger refuses while the discovery lock is held', () => {
  const f = rendered();
  fs.mkdirSync(path.join(f.d, 'docs/.discover-runs.lock'));
  const before = snapshot(f.d, DECIDING_FILES);
  const l = ledger(f);
  assert.equal(l.status, 3);
  assert.ok(l.stderr.includes('docs/.discover-runs.lock'), l.stderr);
  assert.deepEqual(snapshot(f.d, DECIDING_FILES), before);
});

test('ledger refuses without docs/PRD.md', () => {
  const f = rendered();
  fs.rmSync(path.join(f.d, PRD));
  const before = snapshot(f.d, DECIDING_FILES);
  const l = ledger(f);
  assert.equal(l.status, 2);
  assert.ok(l.stderr.includes('docs/PRD.md'), l.stderr);
  assert.deepEqual(snapshot(f.d, DECIDING_FILES), before);
});

test('ledger refuses routing that the deciding records outdated', () => {
  const addQ9 = (g) => write(g.d, DISC, `${read(g.d, DISC)}- **Q-9** — Is a late fee charged? · owner product owner · blocks slice 1: no\n`);
  const addD5 = (g) => write(g.d, PRD, `${read(g.d, PRD)}\n## Change log\n\n### D-5 — Late fees are out\n`);
  for (const change of [addQ9, addD5]) {
    const f = rendered();
    change(f);
    const before = snapshot(f.d, DECIDING_FILES);
    const l = ledger(f);
    assert.equal(l.status, 2);
    assert.ok(l.stderr.includes('deciding records changed since render'), l.stderr);
    assert.deepEqual(snapshot(f.d, DECIDING_FILES), before);
  }
  for (const change of [addQ9, addD5]) {
    const f = rendered();
    assert.equal(ledger(f).status, 0);
    change(f);
    const before = snapshot(f.d, DECIDING_FILES);
    const l = ledger(f);
    assert.equal(l.status, 0, l.stderr);
    assert.deepEqual(l.summary.written, []);
    assert.deepEqual(l.summary.reused, ['Q-6', 'Q-7', 'Q-8']);
    assert.deepEqual(snapshot(f.d, DECIDING_FILES), before);
  }
});

// ---------------------------------------------------------------------------------------------
// Claim refresh (#466)
// ---------------------------------------------------------------------------------------------

const reindex = (f, edit = (r) => r, opts = {}) => partition(f.home, { rows: buildRows().rows.map(edit), ...opts });
const opRun = (op, key) => (f, extra = []) => {
  const r = distil(f, [op, ...(extra.includes('--date') ? [] : ['--date', DATE]), ...extra]);
  return { ...r, [key]: r.status === 0 ? JSON.parse(r.stdout) : null };
};
const verify = opRun('verify', 'report');
const invalidate = opRun('invalidate', 'summary');
const topicOf = (rep, t = 'billing') => rep.topics.find((x) => x.topic === t);
const cov = (f) => json(f.d, COVERAGE).topics.billing;
const CLAIM_IDS = ['d1', 'd2', 'd3', 'd4', 'r1', 'r2', 'r3', 't1', 'i1', 'f1', 's1'];
const allCurrent = (over = {}) => ({ ...Object.fromEntries(CLAIM_IDS.map((id) => [id, 'current'])), ...over });
/** Edits the coverage claim map of `billing` in place and re-binds its digest. */
function rebind(f, edit) {
  const c = json(f.d, COVERAGE);
  const t = c.topics.billing;
  edit(t);
  t.claims_sha256 = sha256(JSON.stringify(t.claims));
  writeJson(f.d, COVERAGE, c);
}

test('render records the claim map bound to the final page', () => {
  const f = rendered();
  const t = cov(f);
  assert.deepEqual(t.claims.map((c) => c.id), CLAIM_IDS);
  assert.deepEqual(t.claims[0], { id: 'd1', kind: 'decision', cites: [{ key: f.keys[0], version: VERSIONS[f.keys[0]] }] });
  assert.deepEqual(t.claims.find((c) => c.id === 'f1').cites.map((x) => x.key), [f.keys[9], f.keys[10]]);
  const page = read(f.d, PAGE);
  assert.equal(t.claims_page_sha256, t.page.sha256);
  assert.equal(t.page.sha256, sha256(page));
  assert.equal(t.claims_sha256, sha256(JSON.stringify(t.claims)));
  const map = JSON.stringify(t.claims);
  assert.ok(!map.includes('Invoices') && !map.includes('quote of'), map);

  // An interrupted re-render keeps the map bound to the page still on disk.
  const concepts = path.join(f.d, '.agents/wiki/concepts');
  fs.chmodSync(concepts, 0o555);
  let r;
  try { r = renderWith(f, result(f), ['--date', '2026-12-16']); } finally { fs.chmodSync(concepts, 0o755); }
  assert.notEqual(r.status, 0);
  const pending = cov(f);
  assert.ok(pending.page.pending_sha256);
  assert.equal(pending.claims_page_sha256, sha256(page));
  assert.equal(pending.page.sha256, sha256(page));

  // Two interruptions: after the page write (the index and log blocked), then before the page write.
  assert.equal(renderWith(f, result(f)).status, 0, 'a clean render first');
  const wiki = path.join(f.d, '.agents/wiki');
  fs.chmodSync(wiki, 0o555);
  try { r = renderWith(f, result(f), ['--date', '2026-12-16']); } finally { fs.chmodSync(wiki, 0o755); }
  assert.notEqual(r.status, 0);
  assert.ok(read(f.d, PAGE).includes('updated: 2026-12-16'), 'the first interruption wrote its page');
  fs.chmodSync(concepts, 0o555);
  try { r = renderWith(f, result(f), ['--date', '2026-12-17']); } finally { fs.chmodSync(concepts, 0o755); }
  assert.notEqual(r.status, 0);
  assert.equal(cov(f).page.sha256, sha256(read(f.d, PAGE)), 'the record names the page on disk');
  r = renderWith(f, result(f), ['--date', '2026-12-17']);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(cov(f).claims_page_sha256, sha256(read(f.d, PAGE)));
});

test('a re-render reuses the Q-n of an unchanged question', () => {
  const f = rendered();
  assert.equal(ledger(f).status, 0);
  const id = qOf(f, 'd2').id;
  assert.ok(id, 'd2 has a Q-n');
  assert.deepEqual(qOf(f, 'r1,r2').keys, [f.keys[4], f.keys[5]].sort());
  assert.equal(renderWith(f, result(f), ['--date', '2026-12-16']).status, 0);
  assert.equal(qOf(f, 'd2').routing, 'ledger');
  const l = ledger(f);
  assert.equal(l.status, 0, l.stderr);
  assert.deepEqual(l.summary.written, []);
  assert.ok(l.summary.reused.includes(id), JSON.stringify(l.summary));
});

test('a re-render holds a question whose cited keys changed', () => {
  const f = rendered();
  assert.equal(ledger(f).status, 0);
  const old = qOf(f, 'd2');
  const disc = read(f.d, DISC);
  const changed = (g) => {
    const res = result(g);
    res.claims = res.claims.map((c) => (c.id === 'd2' ? { ...c, citations: [cite(g, g.keys[12])] } : c));
    return res;
  };
  const held = () => {
    const q = qOf(f, 'd2');
    assert.equal(q.routing, 'held');
    assert.equal(q.held, 'question evidence changed');
    assert.equal(q.id, null);
    assert.deepEqual(q.keys, [f.keys[12]]);
  };
  let r = renderWith(f, changed(f), ['--date', '2026-12-16']);
  assert.equal(r.status, 0, r.stderr);
  held();
  assert.equal(r.summary.held, 1);
  const l = ledger(f);
  assert.equal(l.status, 0, l.stderr);
  assert.deepEqual(l.summary.written, []);
  assert.ok(!l.summary.reused.includes(old.id), JSON.stringify(l.summary));
  assert.equal(read(f.d, DISC), disc);

  r = renderWith(f, changed(f), ['--date', '2026-12-16']);
  assert.equal(r.status, 0, r.stderr);
  held();
  // An omitted question does not unbind its ref.
  const omitted = result(f);
  omitted.claims = omitted.claims.map((c) => (c.id === 'd2' ? { ...c, reason: 'Checkout cannot convert.' } : c));
  assert.equal(renderWith(f, omitted).status, 0);
  assert.equal(qOf(f, 'd2'), undefined);
  assert.equal(renderWith(f, changed(f)).status, 0);
  held();
  assert.deepEqual(cov(f).question_keys[old.ref], [f.keys[1]]);
});

const later = (r) => ({ ...r, updated: iso('2026-12-14') });
const goneRow = (r) => ({ ...r, gone: '2026-12-10' });
/** An index edit: `edits` maps a key to the row change. */
const rowsWith = (edits) => (r) => (edits[r.key] ? edits[r.key](r) : r);
const SCOPE = { watermark: '2026-12-01T00:00:00.000Z', progress: null, last_run: { outcome: 'complete' }, swept_at: '2026-12-01T00:00:00.000Z', rows: 119, gone: 1 };
const scopeWith = (over) => ({ 'jira/PROJ': { ...SCOPE, ...over } });

test('verify reports exactly the claims citing an edited issue as changed', () => {
  const f = rendered();
  reindex(f, rowsWith({ [f.keys[0]]: later }));
  let v = verify(f);
  assert.equal(v.status, 0, v.stderr);
  assert.deepEqual(topicOf(v.report).claims, allCurrent({ d1: 'changed' }));
  assert.deepEqual(topicOf(v.report).stale, ['d1']);
  assert.equal(topicOf(v.report).note, null);
  // The same instant spelled with Z instead of +0000 is the same version.
  const zulu = (r) => ({ ...r, updated: VERSIONS[r.key].replace('+0000', 'Z') });
  reindex(f, rowsWith({ [f.keys[0]]: later, [f.keys[1]]: zulu }));
  v = verify(f);
  assert.deepEqual(topicOf(v.report).claims, allCurrent({ d1: 'changed' }));

  // f1 cites two keys: the claim's state and its evidence key follow the first matching citation.
  for (const [edits, state, at] of [
    [{ 10: later }, 'changed', 10],
    [{ 9: later, 10: goneRow }, 'withdrawn', 10],
    [{ 9: goneRow, 10: later }, 'withdrawn', 9],
  ]) {
    const g = rendered();
    reindex(g, rowsWith(Object.fromEntries(Object.entries(edits).map(([i, e]) => [g.keys[i], e]))));
    assert.equal(topicOf(verify(g).report).claims.f1, state);
    const s = invalidate(g);
    assert.equal(s.status, 0, s.stderr);
    assert.deepEqual(cov(g).invalidated.claims.find((x) => x.id === 'f1'), { id: 'f1', state, key: g.keys[at] });
    assert.ok(claimLine(read(g.d, PAGE), 'f1').includes(`· invalidated (${state} ${DATE}) —`), claimLine(read(g.d, PAGE), 'f1'));
    assert.equal(topicOf(verify(g).report).claims.f1, state);
  }
});

test('verify reports a gone row as withdrawn and a missing row as absent', () => {
  const f = distilled();
  const r8 = claim(f, 'r8', 'rule', 'Issued invoices follow the ledger.', [], {
    citations: [{ key: 'PROJ-200', version: iso('2025-01-01'), date: '2025-01-01', quote: 'quote of PROJ-200' }],
  });
  const r = renderWith(f, minimal(f, [r8], { followed: result(f).followed }));
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.summary.claims, 2, JSON.stringify(r.summary.refused));
  reindex(f, rowsWith({ [f.keys[0]]: goneRow }));
  let t = topicOf(verify(f).report);
  assert.deepEqual(t.claims, { d1: 'withdrawn', r8: 'absent' });
  assert.deepEqual(t.stale, ['d1']);
  // A gone row under an `unindexed after sweep` gap may be a returning id whose fetch failed.
  reindex(f, rowsWith({ [f.keys[0]]: goneRow }), { gaps: [{ scope: 'jira/PROJ', kind: 'unindexed after sweep', detail: '1', since: '2026-12-10T00:00:00Z' }] });
  t = topicOf(verify(f).report);
  assert.deepEqual(t.claims, { d1: 'unverifiable', r8: 'absent' });
  assert.deepEqual(t.stale, []);
  const before = snapshot(f.d, WIKI_FILES);
  const s = invalidate(f);
  assert.equal(s.status, 0, s.stderr);
  assert.deepEqual(s.summary, { invalidated: [], skipped: [], unchanged: ['billing'] });
  assert.deepEqual(snapshot(f.d, WIKI_FILES), before);
});

/** The fixture record with `projects` agreed (scope and access alike). */
function agreeProjects(f, projects) {
  const rec = json(f.d, '.agents/tracker-history.json');
  record(f.d, { scope: { jira_projects: projects }, access: { ...rec.access, jira_projects: projects } });
}

test('verify classifies behind and unverifiable citations', () => {
  const f = distilled();
  const r = renderWith(f, minimal(f, [claim(f, 'r8', 'rule', 'Edited issues keep their live version.', [f.edited])]));
  assert.equal(r.status, 0, r.stderr);
  agreeProjects(f, ['PROJ', 'OTHER']);
  rebind(f, (t) => t.claims.push(
    { id: 'c1', kind: 'rule', cites: [{ key: 'conf:DOC/123', version: '7' }] },
    { id: 'n1', kind: 'rule', cites: [{ key: f.keys[1], version: null }] },
    { id: 'o1', kind: 'rule', cites: [{ key: 'OTHER-1', version: '2026-01-01T10:00:00.000+0000' }] },
  ));
  let v = verify(f);
  assert.equal(v.status, 0, v.stderr);
  assert.deepEqual(topicOf(v.report).claims, { d1: 'current', r8: 'behind', c1: 'unverifiable', n1: 'unverifiable', o1: 'unverifiable' });
  assert.deepEqual(topicOf(v.report).stale, []);
  fs.appendFileSync(path.join(f.home, 'acme.atlassian.net', PART, 'jira', 'PROJ.jsonl'), '{"id":');
  v = verify(f);
  assert.equal(v.status, 0, v.stderr);
  assert.deepEqual(topicOf(v.report).claims, { d1: 'unverifiable', r8: 'unverifiable', c1: 'unverifiable', n1: 'unverifiable', o1: 'unverifiable' });
  assert.deepEqual(topicOf(v.report).stale, []);
});

test('verify states when a sweep is due', () => {
  const f = rendered();
  const line = (extra = []) => {
    const v = verify(f, extra);
    assert.equal(v.status, 0, v.stderr);
    assert.ok(!v.stdout.includes(AKIA), v.stdout);
    return v.report.index[0];
  };
  let l = line();
  assert.equal(l.scope, 'jira/PROJ');
  assert.equal(l.partition, PART);
  assert.equal(l.swept, '2026-12-01');
  assert.equal(l.sweep_due, true, 'swept before the distillation');
  const at20 = ['--date', '2026-12-20'];
  const swept16 = { swept_at: '2026-12-16T00:00:00.000Z' };
  reindex(f, undefined, { scopes: scopeWith(swept16) });
  assert.equal(line(at20).sweep_due, false);
  assert.equal(line(['--date', '2027-01-20']).sweep_due, true, 'older than SWEEP_DAYS');
  reindex(f, undefined, { scopes: scopeWith(swept16), gaps: [{ scope: 'jira/PROJ', kind: 'not swept', detail: 'since 2026-12-16', since: '2026-12-17T00:00:00Z' }] });
  l = line(at20);
  assert.equal(l.sweep_due, true);
  assert.ok(l.gaps.includes('not swept'), JSON.stringify(l));
  reindex(f, undefined, { scopes: scopeWith({ swept_at: null }) });
  assert.equal(line(at20).sweep_due, true, 'never swept');
  reindex(f, undefined, { scopes: scopeWith({ ...swept16, last_run: { started: '2026-12-18T00:00:00.000Z', outcome: 'complete' } }) });
  l = line(at20);
  assert.equal(l.sweep_due, true, 'a delta after the sweep');
  assert.ok(l.gaps.includes('not swept'), JSON.stringify(l));
  reindex(f, undefined, { scopes: scopeWith({ ...swept16, progress: { lower: null, after_key: 'PROJ-40', run_started: '2026-12-18T00:00:00.000Z' } }),
    gaps: [{ scope: 'jira/PROJ', kind: `x ${AKIA}`, detail: '1', since: '2026-12-18T00:00:00Z' }] });
  l = line(at20);
  assert.ok(l.gaps.includes('run incomplete'), JSON.stringify(l));
  assert.ok(!l.gaps.some((g) => g.startsWith('x ')), JSON.stringify(l));

  const g = distilled();
  assert.equal(renderWith(g, minimal(g, [claim(g, 'r8', 'rule', 'Edited issues keep their live version.', [g.edited])])).status, 0);
  reindex(g, undefined, { scopes: scopeWith(swept16) });
  const v = verify(g, at20);
  assert.equal(v.report.index[0].sweep_due, false);
  assert.equal(v.report.index[0].sync_due, true, 'a citation ahead of the index');
});

test('verify refuses a claim map it cannot trust', () => {
  const f = rendered();
  const covText = read(f.d, COVERAGE);
  const page = read(f.d, PAGE);
  const restore = () => { write(f.d, COVERAGE, covText); write(f.d, PAGE, page); };
  const edit = (fn) => { const c = JSON.parse(covText); fn(c.topics.billing, c); writeJson(f.d, COVERAGE, c); };
  const noted = (note, label) => {
    const v = verify(f);
    assert.equal(v.status, 0, `${label}: ${v.stderr}`);
    assert.ok(!v.stdout.includes(AKIA), `${label}: ${v.stdout}`);
    const t = topicOf(v.report);
    assert.equal(t.note, note, label);
    assert.deepEqual(t.claims, {}, label);
    assert.deepEqual(t.stale, [], label);
    restore();
    return v;
  };
  const MAP = 'claim map unreadable — re-render';
  const INTERRUPTED = 'interrupted write — rerun /setup:distil-history --resume billing';
  rebind(f, (t) => { t.claims[0].id = 'BAD ID'; });
  noted(MAP, 'bad id');
  edit((t) => { [t.claims[0].cites, t.claims[1].cites] = [t.claims[1].cites, t.claims[0].cites]; });
  reindex(f, rowsWith({ [f.keys[0]]: later, [f.keys[1]]: later }));
  const before = snapshot(f.d, WIKI_FILES);
  const s = invalidate(f);
  assert.equal(s.status, 0, s.stderr);
  assert.deepEqual(snapshot(f.d, WIKI_FILES), before, 'a mis-merged map is never written from');
  noted(MAP, 'swapped cites');
  reindex(f);
  fs.rmSync(path.join(f.d, PAGE));
  noted('page missing — rerun /setup:distil-history --resume billing', 'page deleted');
  partition(f.home, { scopes: { 'jira/PROJ': { ...SCOPE, watermark: [`x ${AKIA}`] } } });
  const v = verify(f);
  assert.equal(v.report.index[0].watermark, null);
  assert.ok(!v.stdout.includes(AKIA), v.stdout);
  reindex(f);
  rebind(f, (t) => { t.claims[0].cites[0].key = AKIA; });
  noted(MAP, 'secret key');
  edit((t) => { t.page.pending_sha256 = sha256('x'); });
  noted(INTERRUPTED, 'pending hash');
  edit((t) => { t.claims_page_sha256 = sha256('x'); });
  noted(INTERRUPTED, 'unbound map');
  edit((t) => { delete t.claims; });
  noted('claims not recorded — re-render', 'no map');
  edit((t) => { t.site_fp = sha256('x').slice(0, 16); });
  noted('unverifiable — site changed', 'site');
  edit((t) => { t.partition = '../x'; });
  noted('unverifiable — site changed', 'partition traversal');
  write(f.d, PAGE, `${page}\nHand note.\n`);
  noted('page edited by hand — restore it from git or remove it', 'hand edit');
  const rec = read(f.d, '.agents/tracker-history.json');
  agreeProjects(f, ['OTHER']);
  const partDir = path.join(f.home, 'acme.atlassian.net', PART);
  fs.chmodSync(partDir, 0o000);
  try { noted('unverifiable — outside the current agreement', 'agreement narrowed'); } finally { fs.chmodSync(partDir, 0o755); }
  write(f.d, '.agents/tracker-history.json', rec);
  edit((t, c) => { c.topics[`Bad Name ${AKIA}`] = { status: `x ${AKIA}` }; });
  const bad = verify(f);
  assert.equal(bad.status, 0, bad.stderr);
  assert.ok(!bad.stdout.includes(AKIA), bad.stdout);
  const odd = bad.report.topics.find((x) => x.topic === null);
  assert.ok(Number.isInteger(odd.ordinal), JSON.stringify(odd));
  assert.equal(odd.status, 'unknown');
  assert.equal(odd.note, 'topic record unreadable');
  assert.deepEqual(odd.claims, {});
  restore();
  for (const args of [['verify', '--topic'], ['verify', '--bogus']]) assert.equal(distil(f, args).status, 2, args.join(' '));
});

/** Selects, approves and renders a second topic `name` over the same area; `claims` its result's claims. */
function addTopic(f, name, claims, keywords) {
  const p = out('p.json');
  let r = distil(f, ['select', '--area', `${name}=Billing`, '--module', 'src/billing', '--date', DATE, '--out', p]);
  assert.equal(r.status, 0, r.stderr);
  r = distil(f, ['approve', '--selection', p, '--approved-by', 'Dev Lead', '--client', 'Client CTO', '--on', DATE]);
  assert.equal(r.status, 0, r.stderr);
  const rf = out('result.json');
  fs.writeFileSync(rf, JSON.stringify({ ...minimal(f), claims, keywords }));
  r = distil(f, ['render', '--topic', name, '--result', rf, '--date', DATE]);
  assert.equal(r.status, 0, r.stderr);
  return `.agents/wiki/concepts/${name}.md`;
}
const MARKER_STATEMENT = 'Invoices are issued · invalidated (changed 2026-01-01) — on the first day of each month.';

test('invalidate marks exactly the stale claims, the record and the log once', () => {
  const f = rendered({}, () => {}, (g) => {
    const res = result(g);
    res.claims[0] = { ...res.claims[0], statement: MARKER_STATEMENT };
    return res;
  });
  assert.equal(ledger(f).status, 0);
  const two = addTopic(f, 'billing-two', [claim(f, 't1', 'term', 'A proforma is an invoice draft sent before payment.', [f.keys[7]])],
    ['proforma', 'invoice', 'draft', 'payment', 'billing']);
  const three = addTopic(f, 'billing-three', [claim(f, 'd1', 'decision', 'Invoices are issued on the first day of each month.', [f.keys[0]], { reason: 'The bank batch runs then.' })],
    ['issued', 'first', 'day', 'month', 'billing']);
  const TOPIC_FILES = [...WIKI_FILES, two, three];
  const ALL = ['billing', 'billing-three', 'billing-two'];
  const twoEntry = () => JSON.stringify(json(f.d, COVERAGE).topics['billing-two']);
  const twoBefore = { page: read(f.d, two), entry: twoEntry() };
  let before = snapshot(f.d, TOPIC_FILES);
  let s = invalidate(f);
  assert.equal(s.status, 0, s.stderr);
  assert.deepEqual(s.summary, { invalidated: [], skipped: [], unchanged: ALL });
  assert.deepEqual(snapshot(f.d, TOPIC_FILES), before);

  reindex(f, rowsWith({ [f.keys[0]]: later, [f.keys[4]]: goneRow }));
  s = invalidate(f);
  assert.equal(s.status, 0, s.stderr);
  assert.deepEqual(s.summary.invalidated, [{ topic: 'billing', claims: 2 }, { topic: 'billing-three', claims: 1 }]);
  assert.deepEqual(s.summary.unchanged, ['billing-two']);
  const page = read(f.d, PAGE);
  const d1 = claimLine(page, 'd1');
  assert.ok(d1.startsWith('- **d1** · decision · observed · invalidated (changed 2026-12-15) — '), d1);
  assert.ok(d1.includes(MARKER_STATEMENT), d1);
  assert.ok(!d1.includes('· inferred —'), d1);
  assert.ok(claimLine(page, 'r1').includes('· invalidated (withdrawn 2026-12-15) —'), claimLine(page, 'r1'));
  assert.ok(claimLine(page, 'd2').includes('· inferred —'), claimLine(page, 'd2'));
  assert.ok(/^---\n[\s\S]*?^status: stale$[\s\S]*?\n---\n/m.test(page), page.slice(0, 400));
  assert.ok(page.split('\n').includes('**Invalidated**: 2 claims on 2026-12-15 — /setup:distil-history --resume billing re-distils the topic'), page);
  const t = cov(f);
  assert.equal(t.status, 'stale');
  assert.deepEqual(t.invalidated, { on: DATE, claims: [{ id: 'd1', state: 'changed', key: f.keys[0] }, { id: 'r1', state: 'withdrawn', key: f.keys[4] }] });
  assert.equal(t.page.sha256, sha256(page));
  assert.equal(t.claims_page_sha256, sha256(page));
  assert.ok(!('pending_sha256' in t.page) && !('pending_op' in t.page), JSON.stringify(t.page));
  const logLines = (line) => read(f.d, '.agents/wiki/log.md').split('\n').filter((l) => l === line).length;
  assert.equal(logLines('## [2026-12-15] invalidate | billing — 2 claims'), 1);
  assert.equal(logLines('## [2026-12-15] invalidate | billing-three — 1 claims'), 1);
  assert.equal(json(f.d, COVERAGE).topics['billing-three'].status, 'stale');

  before = snapshot(f.d, TOPIC_FILES);
  const again = invalidate(f);
  assert.equal(again.status, 0, again.stderr);
  assert.deepEqual(again.summary, { invalidated: [], skipped: [], unchanged: ALL });
  assert.deepEqual(snapshot(f.d, TOPIC_FILES), before);
  assert.equal(read(f.d, two), twoBefore.page);
  assert.equal(twoEntry(), twoBefore.entry);
  for (const r of [s, again]) {
    assert.ok(!r.stdout.includes('Invoices'), r.stdout);
    assert.ok(!/PROJ-[0-9]/.test(r.stdout), r.stdout);
  }
  for (const extra of [['--topic'], ['--topik', 'billing']]) {
    const r = invalidate(f, extra);
    assert.equal(r.status, 2, extra.join(' '));
    assert.deepEqual(snapshot(f.d, TOPIC_FILES), before);
  }
  const v = topicOf(verify(f).report);
  assert.equal(v.claims.d1, 'changed');
  assert.equal(v.status, 'stale');
  assert.equal(v.note, null);
  assert.deepEqual(v.invalidated, ['d1', 'r1']);
});

test('invalidate completes its own interrupted write', () => {
  const f = rendered();
  const first = read(f.d, PAGE);
  reindex(f, rowsWith({ [f.keys[0]]: later }));
  const concepts = path.join(f.d, '.agents/wiki/concepts');
  fs.chmodSync(concepts, 0o555);
  let r;
  try { r = invalidate(f); } finally { fs.chmodSync(concepts, 0o755); }
  assert.notEqual(r.status, 0);
  assert.equal(read(f.d, PAGE), first);
  assert.equal(cov(f).page.pending_op, 'invalidate');
  assert.ok(cov(f).page.pending_sha256);
  assert.ok(!exists(f.d, '.agents/wiki/meta/.history-distil.lock'));
  assert.equal(topicOf(verify(f).report).note, 'interrupted invalidate — rerun /setup:distil-history --refresh');
  const decided = snapshot(f.d, [DISC, PRD]);
  const o = out('args.json');
  for (const x of [distil(f, ['args', '--topic', 'billing', '--date', DATE, '--out', o]), renderWith(f, result(f)), ledger(f)]) {
    assert.equal(x.status, 2, x.stderr);
    assert.ok(x.stderr.includes('interrupted invalidate'), x.stderr);
  }
  assert.ok(!fs.existsSync(o));
  assert.deepEqual(snapshot(f.d, [DISC, PRD]), decided);

  r = invalidate(f);
  assert.equal(r.status, 0, r.stderr);
  assert.deepEqual(r.summary.invalidated, [{ topic: 'billing', claims: 1 }]);
  const page = read(f.d, PAGE);
  assert.ok(claimLine(page, 'd1').includes('· invalidated (changed 2026-12-15) —'));
  const LOG = '## [2026-12-15] invalidate | billing — 1 claims';
  const logCount = () => read(f.d, '.agents/wiki/log.md').split('\n').filter((l) => l === LOG).length;
  assert.equal(logCount(), 1);
  let t = cov(f);
  assert.equal(t.status, 'stale');
  assert.deepEqual(t.invalidated, { on: DATE, claims: [{ id: 'd1', state: 'changed', key: f.keys[0] }] });
  assert.equal(t.page.sha256, sha256(page));
  assert.equal(t.claims_page_sha256, sha256(page));
  assert.ok(!('pending_sha256' in t.page) && !('pending_op' in t.page));

  // Interrupted after the page write: the next day's rerun finishes the record, not a second log line.
  const c = json(f.d, COVERAGE);
  Object.assign(c.topics.billing, {
    page: { path: 'concepts/billing.md', sha256: sha256(first), pending_sha256: sha256(page), pending_op: 'invalidate' },
    claims_page_sha256: sha256(first), status: 'distilled',
  });
  writeJson(f.d, COVERAGE, c);
  r = invalidate(f, ['--date', '2026-12-16']);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(read(f.d, PAGE), page);
  assert.equal(logCount(), 1);
  t = cov(f);
  assert.equal(t.status, 'stale');
  assert.equal(t.page.sha256, sha256(page));
  assert.equal(t.claims_page_sha256, sha256(page));
  assert.ok(!('pending_op' in t.page));
});

test('invalidate skips a runtime-reader wiki and a page not at its sha', () => {
  const f = rendered();
  reindex(f, rowsWith({ [f.keys[0]]: later }));
  write(f.d, '.agents/wiki/SCHEMA.md', fx('SCHEMA-both.md'));
  let before = snapshot(f.d, WIKI_FILES);
  let s = invalidate(f);
  assert.equal(s.status, 0, s.stderr);
  assert.deepEqual(s.summary, { invalidated: [], skipped: [{ topic: 'billing', reason: 'history pages need a developer-only wiki (Scenario A)' }], unchanged: [] });
  assert.deepEqual(snapshot(f.d, WIKI_FILES), before);
  assert.ok(!exists(f.d, '.agents/wiki/meta/.history-distil.lock'));
  write(f.d, '.agents/wiki/SCHEMA.md', fx('SCHEMA-dev.md'));
  write(f.d, PAGE, `${read(f.d, PAGE)}\nHand note.\n`);
  before = snapshot(f.d, WIKI_FILES);
  s = invalidate(f);
  assert.equal(s.status, 0, s.stderr);
  assert.deepEqual(s.summary.skipped, [{ topic: 'billing', reason: 'page edited by hand — restore it from git or remove it' }]);
  assert.deepEqual(snapshot(f.d, WIKI_FILES), before);
});

test('verify and invalidate refuse an unsafe store path and leave no lock', () => {
  const f = rendered();
  reindex(f, rowsWith({ [f.keys[0]]: later }));
  const before = snapshot(f.d, WIKI_FILES);
  const refused = (want, env = {}) => {
    for (const op of ['verify', 'invalidate']) {
      const r = distil(f, [op, '--date', DATE], env);
      assert.equal(r.status, 2, `${op}: ${r.stdout}${r.stderr}`);
      assert.ok(r.stderr.includes(want), `${op}: ${r.stderr}`);
      assert.ok(!exists(f.d, '.agents/wiki/meta/.history-distil.lock'), op);
      assert.deepEqual(snapshot(f.d, WIKI_FILES), before, op);
    }
  };
  const dir = path.join(f.home, 'acme.atlassian.net', PART);
  const copy = path.join(tmp('hdistil-copy-'), PART);
  fs.cpSync(dir, copy, { recursive: true });
  fs.rmSync(dir, { recursive: true });
  fs.symlinkSync(copy, dir);
  refused('symlink');
  refused('git work tree', { HISTORY_INDEX_HOME: path.join(f.d, 'store') });
});

test('render clears staleness only when it writes a page', () => {
  const f = rendered();
  reindex(f, rowsWith({ [f.keys[0]]: later }));
  assert.equal(invalidate(f).status, 0);
  const marked = read(f.d, PAGE);
  let before = snapshot(f.d, [COVERAGE, PAGE]);
  let r = renderWith(f, { ...result(f), keywords: ['invoice'] });
  assert.equal(r.status, 2, r.stderr);
  assert.deepEqual(snapshot(f.d, [COVERAGE, PAGE]), before);

  r = renderWith(f, { ...result(f), claims: [], conflicts: [], questions: [] });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.summary.notWritten, 'nothing survived');
  assert.equal(read(f.d, PAGE), marked);
  assert.equal(cov(f).status, 'stale');
  assert.deepEqual(cov(f).invalidated.redistil, { on: DATE, outcome: 'nothing survived' });
  assert.equal(topicOf(verify(f).report).note, 'stale — nothing survived; the marked page stays');
  const l = ledger(f);
  assert.equal(l.status, 2);
  assert.ok(l.stderr.includes('topic not distilled'), l.stderr);

  const o = out('args.json');
  const a = distil(f, ['args', '--topic', 'billing', '--date', DATE, '--out', o]);
  assert.equal(a.status, 0, a.stderr);
  assert.deepEqual(JSON.parse(fs.readFileSync(o, 'utf8')).keys, f.keys);
  const NEW = iso('2026-12-14');
  const res = result(f);
  res.reads = res.reads.map((x) => (x.key === f.keys[0] ? { ...x, version: NEW } : x));
  res.claims[0] = { ...res.claims[0], citations: [{ ...res.claims[0].citations[0], version: NEW, date: '2026-12-14' }] };
  r = renderWith(f, res, ['--date', '2026-12-16']);
  assert.equal(r.status, 0, r.stderr);
  const t = cov(f);
  assert.equal(t.status, 'distilled');
  assert.ok(!('invalidated' in t), JSON.stringify(t.invalidated));
  assert.deepEqual(t.claims[0].cites, [{ key: f.keys[0], version: NEW }]);
  const page = read(f.d, PAGE);
  assert.ok(!page.includes('invalidated ('), page);
  assert.ok(page.split('\n').includes('status: inferred'));
  before = topicOf(verify(f).report);
  assert.deepEqual(before.claims, allCurrent());
});

test('verify writes nothing and prints no claim text', () => {
  const f = rendered();
  reindex(f, rowsWith({ [f.keys[0]]: later }));
  const files = [...WIKI_FILES, DISC, PRD];
  const before = snapshot(f.d, files);
  const v = verify(f);
  assert.equal(v.status, 0, v.stderr);
  assert.deepEqual(snapshot(f.d, files), before);
  assert.ok(!exists(f.d, '.agents/wiki/meta/.history-distil.lock'));
  for (const s of ['Invoices', 'quote of']) assert.ok(!v.stdout.includes(s), s);
  assert.ok(!/PROJ-[0-9]/.test(v.stdout), v.stdout);
});

// ---------------------------------------------------------------------------------------------
// readiness
// ---------------------------------------------------------------------------------------------

const readinessOf = (d, env = {}) => cli(d, 'history-readiness.mjs', [], env);
const lineOf = (d, env) => { const r = readinessOf(d, env); assert.equal(r.status, 0, r.stderr); return r.stdout.replace(/\n$/, ''); };
const HQ_IDS = ['Q-6', 'Q-7', 'Q-8'];
/** docs/discovery.md with every history id's line passed through `edit`. */
const editHistory = (text, edit) => text.split('\n').map((x) => (HQ_IDS.some((id) => x.startsWith(`- **${id}** — `)) ? edit(x) : x)).join('\n');

test('readiness prints each state line', () => {
  const H = 'knowledge: history required';
  let d = repo();
  assert.equal(lineOf(d), 'knowledge: wiki present');
  fs.rmSync(path.join(d, '.agents/wiki/index.md'));
  assert.equal(lineOf(d), 'knowledge: no wiki (/setup:createwikillm)');
  d = repo();
  write(d, '.agents/tracker-history.json', '{"schema": 1,');
  assert.equal(lineOf(d), 'knowledge: history record unreadable — restore it from git or remove it, then /setup:start --rerun');
  record(d, { schema: 2 });
  assert.equal(lineOf(d), 'knowledge: history record unreadable — restore it from git or remove it, then /setup:start --rerun');
  record(d, { state: 'count unknown' });
  assert.equal(lineOf(d), 'knowledge: history count unknown · next: /setup:start --rerun (recount)');
  record(d);
  fs.rmSync(path.join(d, '.agents/wiki/SCHEMA.md'));
  assert.equal(lineOf(d), `${H} · no wiki · next: /setup:createwikillm`);
  d = repo();
  record(d, { access: undefined });
  assert.equal(lineOf(d), `${H} · next: record the client agreement (tracker-history.mjs consent)`);
  record(d, { state: 'optional' });
  assert.equal(lineOf(d), 'knowledge: history optional · next: ! node .claude/lib/history-index.mjs sync, then /setup:distil-history');
  write(d, COVERAGE, '{');
  assert.equal(lineOf(d), 'knowledge: history coverage record unreadable — restore it from git');

  const f = distilled();
  assert.equal(lineOf(f.d), `${H} · 0 topics, 0 claims (inferred), 0 open questions · next: /setup:distil-history --resume billing`);
  assert.equal(renderWith(f, result(f)).status, 0);
  assert.equal(lineOf(f.d), `${H} · 1 topics, 11 claims (inferred), 0 open questions · next: /setup:distil-history --resume billing (ledger)`);
  assert.equal(ledger(f).status, 0);
  const counts = `${H} · 1 topics, 11 claims (inferred), 3 open questions`;
  assert.equal(lineOf(f.d), `${counts} · next: /discover --fault-lines`);
  const base = read(f.d, DISC);
  const shown = HQ_IDS.map((id) => `- Q: history question ${id} → A: not answered — ${id}`).join('\n');
  write(f.d, DISC, base.replace('\n## Open questions\n', `\n### Session 2026-12-16 (fault-lines)\n\n${shown}\n\n## Open questions\n`));
  assert.equal(lineOf(f.d), `${counts} · next: waiting for the client's answer (shown in /discover)`);
  write(f.d, DISC, editHistory(base, (x) => `${x} · decided in session 2026-12-16: yes — a full /discover run writes it`));
  assert.equal(lineOf(f.d), `${H} · 1 topics, 11 claims (inferred), 0 open questions · next: /discover (a full run writes the parked answers)`);
  write(f.d, DISC, editHistory(base, (x) => `${x} → answered in session 2026-12-16`));
  assert.equal(lineOf(f.d), `${H} · 1 topics, 11 claims (inferred), 0 open questions · next: /setup:distil-history <next area>`);
});

test('readiness reads no page body and no private store', () => {
  const f = rendered();
  assert.equal(ledger(f).status, 0);
  const want = 'knowledge: history required · 1 topics, 11 claims (inferred), 3 open questions · next: /discover --fault-lines';
  const locked = tmp('hdistil-locked-');
  const pages = fs.readdirSync(path.join(f.d, '.agents/wiki/concepts')).map((n) => path.join(f.d, '.agents/wiki/concepts', n));
  const root = process.getuid?.() === 0;
  if (!root) {
    for (const p of pages) fs.chmodSync(p, 0o000);
    fs.chmodSync(locked, 0o000);
  }
  try {
    const r = readinessOf(f.d, { HISTORY_INDEX_HOME: locked });
    assert.equal(r.status, 0, r.stderr);
    assert.equal(r.stdout, `${want}\n`);
  } finally {
    if (!root) {
      for (const p of pages) fs.chmodSync(p, 0o644);
      fs.chmodSync(locked, 0o755);
    }
  }
});

// ---------------------------------------------------------------------------------------------
// answer (#623)
// ---------------------------------------------------------------------------------------------

const DEC = '.agents/memory/decisions.md';
const DEC_HEAD = '# Memory: Decisions\n\nAdd newest entries at the **END**.\n\n---\n';
const VOCAB = '.agents/wiki/reference/client-vocabulary.md';
const RULES = '.agents/wiki/reference/client-rules.md';
const LOG = '.agents/wiki/log.md';
const ANSWER_FILES = [PAGE, COVERAGE, DISC, PRD, DEC, '.agents/wiki/index.md', LOG, VOCAB, RULES];
const WHO = 'Anna Nowak, ACME product owner';
const SAID = 'Yes, monthly — the board agreed';
const ON = '2026-12-14';
const RESUME_NEXT = 'next: ! node .claude/lib/history-distil.mjs answer --resume';
const withLog = (f) => write(f.d, DEC, DEC_HEAD);
/** A rendered topic with Q-6 (prd-conflict r3), Q-7 (conflict r1,r2) and Q-8 (gap d2) open, and a decision log. */
function answerable(opts = {}, before = () => {}, res = result) {
  const f = rendered(opts, before, res);
  assert.equal(ledger(f).status, 0);
  withLog(f);
  return f;
}
const ans = (over = {}) => ({ q: 'Q-8', route: 'decision', subject: 'Invoices are issued monthly', answer: SAID, confirms: ['d2'], ...over });
function roundFile(over = {}) {
  const p = out('round.json');
  fs.writeFileSync(p, JSON.stringify({ session: DATE, on: ON, respondent: WHO, minutes: 25, shown: ['Q-8'], answers: [ans()], ...over }));
  return p;
}
function answerOp(f, args) {
  const r = distil(f, ['answer', ...args]);
  return { ...r, summary: r.status === 0 ? JSON.parse(r.stdout) : null };
}
const answerRound = (f, over) => answerOp(f, ['--round', roundFile(over)]);
const noText = (r, texts = ['Anna', 'monthly', 'board']) => {
  for (const x of texts) assert.ok(!`${r.stdout}${r.stderr}`.includes(x), `${x}: ${r.stdout}${r.stderr}`);
};
const noLock = (f) => {
  assert.ok(!exists(f.d, '.agents/wiki/meta/.history-distil.lock'), 'wiki lock left');
  assert.ok(!exists(f.d, 'docs/.discover-runs.lock'), 'discover lock left');
};
/** The lines from `heading` up to the next heading of the same or a higher level. */
function sectionOf(body, heading) {
  const lines = body.split('\n');
  const at = lines.indexOf(heading);
  if (at < 0) return [];
  const level = /^#+/.exec(heading)[0].length;
  const end = lines.findIndex((l, i) => i > at && /^#+ /.test(l) && /^#+/.exec(l)[0].length <= level);
  return lines.slice(at, end < 0 ? undefined : end);
}
const refOf = (disc, id) => / · ref (hq-[0-9a-f]{12}) · /.exec(qLine(disc, id))[1];
const closeQ = (text, id, suffix) => text.split('\n').map((x) => (x.startsWith(`- **${id}** — `) ? `${x}${suffix}` : x)).join('\n');
/** An answer round refused with `code`: exit 2, no file changed, no lock, no client text. */
function refuses(f, over, code, label = code) {
  const before = snapshot(f.d, ANSWER_FILES);
  const r = answerRound(f, over);
  assert.equal(r.status, 2, `${label}: ${r.stdout}${r.stderr}`);
  assert.ok(r.stderr.includes(code), `${label}: ${r.stderr}`);
  assert.deepEqual(snapshot(f.d, ANSWER_FILES), before, label);
  noLock(f);
  noText(r);
  assert.ok(!r.stderr.includes(AKIA), `${label}: ${r.stderr}`);
  return r;
}
/** Runs an answer round with `.agents/memory` read-only, so the round stops at decisions.md (after the page). */
function interrupted(f, over) {
  const p = roundFile(over);
  const mem = path.join(f.d, '.agents/memory');
  fs.chmodSync(mem, 0o555);
  let r;
  try { r = answerOp(f, ['--round', p]); } finally { fs.chmodSync(mem, 0o755); }
  assert.notEqual(r.status, 0, 'the round was interrupted');
  noText(r);
  return p;
}

test('answer confirms a claim and writes the dated attributed answer line', () => {
  const f = answerable();
  const ref = refOf(read(f.d, DISC), 'Q-8');
  const r = answerRound(f);
  assert.equal(r.status, 0, r.stderr);
  noText(r);
  const page = read(f.d, PAGE);
  assert.ok(claimLine(page, 'd2').includes('· client-confirmed · confirmed 2026-12-14 (Q-8) — '), claimLine(page, 'd2'));
  for (const id of CLAIM_IDS.filter((x) => x !== 'd2')) assert.ok(claimLine(page, id).includes('· inferred — '), id);
  const lines = page.split('\n');
  const at = lines.indexOf('## Client answers');
  assert.ok(at > 0 && at < lines.indexOf('## Selection'), page);
  if (lines.includes('## Handoffs — technical')) assert.ok(at < lines.indexOf('## Handoffs — technical'), page);
  assert.deepEqual(sectionOf(page, '## Client answers').filter((l) => l.startsWith('- ')),
    [`- **Q-8** · 2026-12-14 · "${WHO}" · decision · confirms d2 — "${SAID}"`]);
  const t = cov(f);
  assert.deepEqual(t.answers, [{
    q: 'Q-8', ref, session: DATE, on: ON, respondent: WHO, route: 'decision', subject: 'Invoices are issued monthly', answer: SAID, confirms: ['d2'],
  }]);
  const disc = read(f.d, DISC);
  assert.ok(qLine(disc, 'Q-8').endsWith(' → answered in session 2026-12-14'), qLine(disc, 'Q-8'));
  const rows = sectionOf(disc, `### Session ${DATE} (fault-lines)`).filter((l) => l.startsWith('- Q: '));
  assert.equal(rows.length, 1, disc);
  assert.ok(rows[0].includes(`→ A: "${SAID}" · respondent "${WHO}" 2026-12-14 · route decision · basis: `), rows[0]);
  assert.ok(sectionOf(disc, '## Clarifications').includes(`### Session ${DATE} (fault-lines)`), disc);
  assert.equal(prdLine(read(f.d, PRD), 'Q-8'), undefined);
  assert.equal(t.page.sha256, sha256(page));
  assert.equal(t.claims_page_sha256, sha256(page));
  assert.equal(t.measure.confirmed, 1);
  assert.ok(read(f.d, LOG).split('\n').includes('## [2026-12-14] answer | billing — 1 answers, 1 claims confirmed'));
  noLock(f);
});

test('answer refuses a round without a respondent or a date and writes nothing', () => {
  const f = answerable();
  for (const [over, code] of [
    [{ respondent: '' }, 'answer without respondent'], [{ respondent: '   ' }, 'answer without respondent'],
    [{ respondent: undefined }, 'answer without respondent'], [{ on: undefined }, 'answer without date'],
    [{ on: '2026-02-30' }, 'answer without date'], [{ on: '2026-13-01' }, 'answer without date'],
    [{ session: '2026-13-01' }, 'answer without date'], [{ session: undefined }, 'answer without date'],
  ]) refuses(f, over, code, `${code} ${JSON.stringify(over)}`);
});

test('answer refuses every invalid round with its reason code and writes nothing', () => {
  const f = answerable();
  const keep = (rel, edit, over, code, label) => {
    const was = read(f.d, rel);
    edit();
    try { refuses(f, over, code, label); } finally { write(f.d, rel, was); }
  };
  const editCov = (fn) => () => { const c = json(f.d, COVERAGE); fn(c.topics.billing); writeJson(f.d, COVERAGE, c); };
  refuses(f, { answers: [ans({ route: 'lore' })] }, 'Q-8: unknown route');
  refuses(f, { answers: [ans({ confirms: ['r1'] })] }, 'Q-8: claim not confirmable');
  refuses(f, { shown: ['Q-1'], answers: [ans({ q: 'Q-1' })] }, 'Q-1: not a history question');
  keep(DISC, () => write(f.d, DISC, closeQ(read(f.d, DISC), 'Q-8', ' → answered in session 2026-12-01')), {}, 'Q-8: question not open', 'closed');
  refuses(f, { answers: [ans({ answer: `leak ${AKIA}` })] }, 'Q-8: secret pattern');
  keep(PAGE, () => write(f.d, PAGE, `${read(f.d, PAGE)}hand edit\n`), {}, 'billing: topic page not writable', 'hand edit');
  refuses(f, { answers: [ans({ q: 'Q-7' })] }, 'answer not shown');
  refuses(f, { answers: [ans(), ans()] }, 'answered twice');
  refuses(f, { answers: [ans({ subject: '' })] }, 'text missing');
  refuses(f, { answers: [ans({ answer: '' })] }, 'text missing', 'empty answer');
  refuses(f, { answers: [ans({ answer: 'x'.repeat(501) })] }, 'text too long');
  refuses(f, { answers: [ans({ answer: 'Yes\nmonthly' })] }, 'text too long', 'two lines');
  refuses(f, { answers: [ans({ subject: 'y'.repeat(121) })] }, 'text too long', 'long subject');
  for (const minutes of [-1, 2.5, 1441, undefined]) refuses(f, { minutes }, 'minutes missing', `minutes ${minutes}`);
  keep(DEC, () => fs.rmSync(path.join(f.d, DEC)), {}, 'no decision log', 'no decision log');
  refuses(f, { respondent: `PO ${AKIA}`, answers: [] }, 'round: secret pattern', 'secret respondent, no answer');
  refuses(f, { respondent: `PO ${AKIA}`, answers: [ans({ respondent: 'Clean Person' })] }, 'round: secret pattern', 'secret respondent, overridden');
  refuses(f, { answers: [ans({ respondent: `PO ${AKIA}` })] }, 'Q-8: secret pattern', 'secret override');
  refuses(f, { shown: ['Q-8', `leak-${AKIA}`] }, 'round: secret pattern', 'secret id');
  refuses(f, { shown: ['Q-8', 'Q-x8'] }, 'round: not a history question', 'odd id');
  for (const schema of ['SCHEMA-product.md', 'SCHEMA-both.md']) {
    keep('.agents/wiki/SCHEMA.md', () => write(f.d, '.agents/wiki/SCHEMA.md', fx(schema)), {},
      'history pages need a developer-only wiki (Scenario A)', schema);
  }
  keep(COVERAGE, editCov((t) => { [t.claims[0].cites, t.claims[1].cites] = [t.claims[1].cites, t.claims[0].cites]; }),
    { answers: [ans({ confirms: [] })] }, 'billing: topic page not writable', 'swapped citations');
  keep(COVERAGE, editCov((t) => { t.invalidated = { on: 'x' }; }), {}, 'billing: topic page not writable', 'unreadable invalidated');
  keep(COVERAGE, editCov((t) => { t.questions.find((q) => q.id === 'Q-8').claims = ['d1']; }),
    { answers: [ans({ confirms: ['d1'] })] }, 'Q-8: claim not confirmable', 'mis-merged question claims');
  for (const [over, label] of [
    [{ answers: [ans({ answer: ['leak', AKIA] })] }, 'array answer'],
    [{ answers: [ans({ route: 'intent', subject: { s: AKIA } })] }, 'object subject'],
    [{ respondent: [AKIA] }, 'array respondent'],
  ]) refuses(f, over, '--round is not a round object', label);

  // A stale topic records an answer without flips and refuses a flip.
  const g = answerable();
  reindex(g, rowsWith({ [g.keys[0]]: later }));
  assert.equal(invalidate(g).status, 0);
  refuses(g, {}, 'Q-8: claim not confirmable', 'stale topic');
  const r = answerRound(g, { answers: [ans({ confirms: [] })] });
  assert.equal(r.status, 0, r.stderr);
  assert.ok(read(g.d, PAGE).includes('· invalidated ('));
  assert.ok(!claimLine(read(g.d, PAGE), 'd2').includes('client-confirmed'));
  assert.equal(cov(g).status, 'stale');
});

test('answer records the round minutes in the coverage record', () => {
  const f = answerable();
  assert.equal(answerRound(f).status, 0);
  const page = read(f.d, PAGE);
  const prd = read(f.d, PRD);
  const r = answerRound(f, { shown: ['Q-6', 'Q-7'], answers: [], minutes: 10 });
  assert.equal(r.status, 0, r.stderr);
  const rounds = json(f.d, COVERAGE).rounds;
  assert.deepEqual(rounds.map((x) => x.minutes), [25, 10]);
  for (const x of rounds) {
    for (const k of ['session', 'on', 'respondent', 'shown', 'answered']) assert.ok(k in x, k);
    assert.match(x.sha256, /^[0-9a-f]{64}$/);
  }
  assert.deepEqual(rounds[1].answered, []);
  assert.equal(cov(f).measure.client_minutes, 35);
  const disc = read(f.d, DISC);
  for (const id of ['Q-6', 'Q-7']) assert.equal(disc.split('\n').filter((l) => l.includes(`→ A: not answered — ${id} · basis: `)).length, 1, id);
  assert.equal(read(f.d, PAGE), page);
  assert.equal(read(f.d, PRD), prd);

  const g = answerable();
  assert.equal(answerRound(g, { shown: ['Q-6'], answers: [ans({ q: 'Q-6', route: 'intent', subject: '', confirms: [] })] }).status, 0);
  assert.equal(answerRound(g, { shown: ['Q-7'], answers: [ans({ q: 'Q-7', subject: 'Invoice numbers run per year', confirms: [] })] }).status, 0);
  assert.equal(read(g.d, LOG).split('\n').filter((l) => l === '## [2026-12-14] answer | billing — 1 answers, 0 claims confirmed').length, 2);
});

test('answer resumes an interrupted round without the round file', () => {
  const f = answerable();
  const p = interrupted(f);
  assert.ok(claimLine(read(f.d, PAGE), 'd2').includes('· client-confirmed · confirmed 2026-12-14 (Q-8) — '));
  assert.equal(cov(f).page.pending_op, 'answer');
  assert.equal(json(f.d, COVERAGE).pending_answer.round.answers.length, 1);
  noLock(f);
  assert.ok(lineOf(f.d).endsWith(RESUME_NEXT), lineOf(f.d));
  let r = answerRound(f, { minutes: 30 });
  assert.equal(r.status, 2, r.stderr);
  assert.ok(r.stderr.includes('an earlier answer round is unfinished — run answer --resume'), r.stderr);

  fs.rmSync(p);
  r = answerOp(f, ['--resume']);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.summary.resumed, true);
  noText(r);
  assert.equal(read(f.d, DEC).split('\n').filter((l) => l.includes('client answer to Q-8 by')).length, 1);
  assert.ok(qLine(read(f.d, DISC), 'Q-8').endsWith(' → answered in session 2026-12-14'));
  assert.ok(!('pending_answer' in json(f.d, COVERAGE)));
  assert.ok(!('pending_op' in cov(f).page) && !('pending_sha256' in cov(f).page), JSON.stringify(cov(f).page));
  assert.equal(cov(f).page.sha256, sha256(read(f.d, PAGE)));
  assert.equal(read(f.d, LOG).split('\n').filter((l) => l === '## [2026-12-14] answer | billing — 1 answers, 1 claims confirmed').length, 1);

  let before = snapshot(f.d, ANSWER_FILES);
  r = answerRound(f);
  assert.equal(r.status, 0, r.stderr);
  assert.ok(r.stdout.includes('"unchanged":true'), r.stdout);
  assert.deepEqual(snapshot(f.d, ANSWER_FILES), before);
  r = answerOp(f, ['--resume']);
  assert.equal(r.status, 2);
  assert.ok(r.stderr.includes('no unfinished answer round'), r.stderr);

  // Round A done, round B interrupted: replaying A is refused, the resume finishes B.
  interrupted(f, { shown: ['Q-7'], answers: [ans({ q: 'Q-7', subject: 'Invoice numbers run per year', confirms: [] })] });
  before = snapshot(f.d, ANSWER_FILES);
  r = answerRound(f);
  assert.equal(r.status, 2);
  assert.ok(r.stderr.includes('an earlier answer round is unfinished'), r.stderr);
  assert.deepEqual(snapshot(f.d, ANSWER_FILES), before);
  r = answerOp(f, ['--resume']);
  assert.equal(r.status, 0, r.stderr);
  assert.ok(qLine(read(f.d, DISC), 'Q-7').endsWith(' → answered in session 2026-12-14'));
  assert.equal(json(f.d, COVERAGE).rounds.length, 2);

  for (const [label, tamper, code] of [
    ['edited round', (g) => {
      const c = json(g.d, COVERAGE);
      c.pending_answer.round.answers[0].answer = 'something else';
      writeJson(g.d, COVERAGE, c);
    }, 'the pending answer round is unreadable'],
    ['closed by hand', (g) => write(g.d, DISC, closeQ(read(g.d, DISC), 'Q-8', ' → answered in session 2026-12-01')), 'Q-8: question not open'],
    ['wording edited', (g) => write(g.d, DISC, read(g.d, DISC).replace(/^(- \*\*Q-8\*\* — ")/m, '$1Really: ')), 'Q-8: question not open'],
  ]) {
    const g = answerable();
    interrupted(g);
    tamper(g);
    before = snapshot(g.d, ANSWER_FILES);
    r = answerOp(g, ['--resume']);
    assert.equal(r.status, 2, `${label}: ${r.stderr}`);
    assert.ok(r.stderr.includes(code), `${label}: ${r.stderr}`);
    assert.deepEqual(snapshot(g.d, ANSWER_FILES), before, label);
    assert.ok(json(g.d, COVERAGE).pending_answer, label);
    assert.equal(qLine(read(g.d, DISC), 'Q-8').split(' → answered in session ').length - 1, label === 'closed by hand' ? 1 : 0, label);
    noLock(g);
  }
});

test('answer appends a decision answer to the decision log', () => {
  const f = answerable();
  const earlier = '\n## 2026-12-01 — Earlier choice\n\n**Decision:** Earlier choice\n**Why:** "note: client answer to Q-8 by someone" — client answer to Q-1 by "PO", 2026-12-01\n**Alternatives considered:** none\n**Impact:** none\n';
  write(f.d, DEC, `${DEC_HEAD}${earlier}`);
  const r = answerRound(f);
  assert.equal(r.status, 0, r.stderr);
  const dec = read(f.d, DEC);
  assert.ok(dec.startsWith(`${DEC_HEAD}${earlier}`), dec);
  assert.ok(dec.endsWith(`\n## 2026-12-14 — Invoices are issued monthly\n\n**Decision:** Invoices are issued monthly\n**Why:** "${SAID}" — client answer to Q-8 by "${WHO}", 2026-12-14\n**Alternatives considered:** not recorded — see Q-8\n**Impact:** history topic billing — .agents/wiki/concepts/billing.md (claims d2)\n`), dec);
  assert.equal(dec.split('\n## ').length - 1, 2, dec);
});

test('answer parks an intent answer and readiness waits for a full discover run', () => {
  const said = 'Monthly, but enterprise accounts weekly';
  const intent = { shown: ['Q-6'], answers: [ans({ q: 'Q-6', route: 'intent', subject: '', answer: said, confirms: [] })] };
  const suffix = ` · decided in session 2026-12-14: "${said}" — a full /discover run writes it`;
  const f = answerable();
  const dec = read(f.d, DEC);
  let r = answerRound(f, intent);
  assert.equal(r.status, 0, r.stderr);
  assert.deepEqual(r.summary.parked, ['Q-6']);
  let disc = read(f.d, DISC);
  assert.ok(qLine(disc, 'Q-6').endsWith(suffix), qLine(disc, 'Q-6'));
  assert.equal(disc.split(suffix).length - 1, 1);
  assert.ok(prdLine(read(f.d, PRD), 'Q-6'));
  assert.ok(!exists(f.d, VOCAB) && !exists(f.d, RULES));
  assert.equal(read(f.d, DEC), dec);
  assert.ok(lineOf(f.d).endsWith('next: /discover --fault-lines'), lineOf(f.d));
  r = answerRound(f, { shown: ['Q-7', 'Q-8'], answers: [ans({ q: 'Q-7', subject: 'Invoice numbers run per year', confirms: [] }), ans()] });
  assert.equal(r.status, 0, r.stderr);
  assert.ok(lineOf(f.d).endsWith('next: /discover (a full run writes the parked answers)'), lineOf(f.d));

  const g = answerable();
  const wiki = path.join(g.d, '.agents/wiki');
  fs.chmodSync(wiki, 0o555);
  try { r = answerRound(g, intent); } finally { fs.chmodSync(wiki, 0o755); }
  assert.notEqual(r.status, 0);
  assert.ok(qLine(read(g.d, DISC), 'Q-6').endsWith(suffix), 'the discovery write ran before the log');
  r = answerOp(g, ['--resume']);
  assert.equal(r.status, 0, r.stderr);
  disc = read(g.d, DISC);
  assert.equal(disc.split(suffix).length - 1, 1);
  assert.equal(read(g.d, LOG).split('\n').filter((l) => l === '## [2026-12-14] answer | billing — 1 answers, 0 claims confirmed').length, 1);
});

/** A topic whose re-render holds Q-8's question (d2 cites another key). */
function heldQ8() {
  const f = answerable();
  const changed = (g) => {
    const res = result(g);
    res.claims = res.claims.map((c) => (c.id === 'd2' ? { ...c, citations: [cite(g, g.keys[12])] } : c));
    return res;
  };
  const r = renderWith(f, changed(f), ['--date', '2026-12-16']);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(qOf(f, 'd2').routing, 'held');
  assert.equal(qOf(f, 'd2').id, null);
  return f;
}

test('answer records a held question without confirmations', () => {
  let f = heldQ8();
  const r = answerRound(f, { answers: [ans({ confirms: [] })] });
  assert.equal(r.status, 0, r.stderr);
  assert.ok(sectionOf(read(f.d, PAGE), '## Client answers').some((l) => l.startsWith('- **Q-8** · ') && l.includes(' · decision · confirms none — ')));
  assert.ok(qLine(read(f.d, DISC), 'Q-8').endsWith(' → answered in session 2026-12-14'));
  f = heldQ8();
  refuses(f, {}, 'Q-8: claim not confirmable', 'held');
});

test('answer refuses to confirm a claim whose question wording changed', () => {
  const f = answerable();
  const flipped = (g) => {
    const res = result(g);
    res.claims = res.claims.map((c) => (c.id === 'd2' ? { ...c, statement: 'Multi-currency invoices are accepted at checkout.' } : c));
    return res;
  };
  assert.equal(renderWith(f, flipped(f), ['--date', '2026-12-16']).status, 0);
  assert.equal(ledger(f).status, 0);
  assert.equal(qOf(f, 'd2').id, 'Q-8');
  refuses(f, {}, 'Q-8: claim not confirmable', 'reworded');
  const r = answerRound(f, { answers: [ans({ confirms: [] })] });
  assert.equal(r.status, 0, r.stderr);
});

const TERM = 'A credit note reverses an invoice';
const vocabAnswer = () => ans({ q: 'Q-7', route: 'vocabulary', subject: 'credit note', answer: TERM, confirms: [] });
const fmOf = (text) => /^---\n([\s\S]*?)\n---\n/.exec(text)?.[1] ?? '';

test('answer routes vocabulary and rule answers to their reference pages', () => {
  const f = answerable();
  const r = answerRound(f, { shown: ['Q-7', 'Q-8'], answers: [vocabAnswer(), ans({ route: 'rule', subject: 'Invoices go out on the 1st' })] });
  assert.equal(r.status, 0, r.stderr);
  noText(r, ['Anna', 'monthly', 'credit note', 'Invoices go out']);
  const vocab = read(f.d, VOCAB);
  const rules = read(f.d, RULES);
  for (const page of [vocab, rules]) assert.ok(fmOf(page).split('\n').includes('generator: history-answers'), page);
  assert.deepEqual(sectionOf(vocab, '## Terms').filter((l) => l.startsWith('- ')),
    [`- **credit note** — "${TERM}" · client-confirmed 2026-12-14 by "${WHO}" · Q-7 · history billing`]);
  assert.deepEqual(sectionOf(rules, '## Rules').filter((l) => l.startsWith('- ')),
    [`- **Invoices go out on the 1st** — "${SAID}" · client-confirmed 2026-12-14 by "${WHO}" · Q-8 · history billing`]);
  const index = sectionOf(read(f.d, '.agents/wiki/index.md'), '## Reference');
  for (const link of ['](reference/client-vocabulary.md)', '](reference/client-rules.md)']) {
    assert.equal(index.filter((l) => l.includes(link)).length, 1, `${link}: ${index.join('\n')}`);
  }
  assert.ok(!index.some((l) => l.startsWith('(empty —')), index.join('\n'));
  const disc = read(f.d, DISC);
  for (const id of ['Q-7', 'Q-8']) {
    assert.ok(qLine(disc, id).endsWith(' → answered in session 2026-12-14'), id);
    assert.equal(prdLine(read(f.d, PRD), id), undefined, id);
  }

  const g = answerable();
  write(g.d, RULES, '# Client rules\n\nHand-written.\n');
  refuses(g, { answers: [ans({ route: 'rule', subject: 'Invoices go out on the 1st' })] }, 'reference page not written by history-answers');
});

test('answer resume adds the index line of a reference page created before the interruption', () => {
  const f = answerable();
  fs.mkdirSync(path.join(f.d, '.agents/wiki/reference'));
  const wiki = path.join(f.d, '.agents/wiki');
  let r;
  fs.chmodSync(wiki, 0o555);
  try { r = answerRound(f, { shown: ['Q-7'], answers: [vocabAnswer()] }); } finally { fs.chmodSync(wiki, 0o755); }
  assert.notEqual(r.status, 0);
  assert.ok(exists(f.d, VOCAB), 'the page was created before the index write');
  assert.ok(!read(f.d, '.agents/wiki/index.md').includes('](reference/client-vocabulary.md)'));
  r = answerOp(f, ['--resume']);
  assert.equal(r.status, 0, r.stderr);
  const index = read(f.d, '.agents/wiki/index.md').split('\n');
  assert.equal(index.filter((l) => l.includes('](reference/client-vocabulary.md)')).length, 1, index.join('\n'));
  assert.equal(sectionOf(read(f.d, VOCAB), '## Terms').filter((l) => l.startsWith('- ')).length, 1);
});

test('invalidate marks a client-confirmed claim', () => {
  const f = answerable();
  assert.equal(answerRound(f).status, 0);
  const k = cov(f).claims.find((c) => c.id === 'd2').cites[0].key;
  reindex(f, rowsWith({ [k]: later }));
  const s = invalidate(f);
  assert.equal(s.status, 0, s.stderr);
  assert.deepEqual(s.summary.invalidated, [{ topic: 'billing', claims: 1 }]);
  const line = claimLine(read(f.d, PAGE), 'd2');
  assert.ok(line.includes('· client-confirmed · invalidated (changed 2026-12-15) — '), line);
  assert.equal(cov(f).status, 'stale');
  assert.equal(cov(f).measure.confirmed, 1);
  const r = answerRound(f, { shown: ['Q-7'], answers: [ans({ q: 'Q-7', subject: 'Invoice numbers run per year', confirms: [] })] });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(cov(f).measure.confirmed, 1);
});

test('re-render keeps the client answers and renders every claim inferred', () => {
  const f = answerable();
  assert.equal(answerRound(f).status, 0);
  const kept = sectionOf(read(f.d, PAGE), '## Client answers').join('\n');
  assert.ok(kept.includes('**Q-8**'), kept);
  const r = renderWith(f, result(f));
  assert.equal(r.status, 0, r.stderr);
  const page = read(f.d, PAGE);
  assert.equal(sectionOf(page, '## Client answers').join('\n'), kept);
  assert.ok(!page.split('\n').some((l) => l.includes('client-confirmed')), page);
  const t = cov(f);
  assert.equal(t.answers.length, 1);
  assert.equal(t.measure.client_minutes, 25);
  assert.equal(t.measure.confirmed, 0);
});

test('render, ledger and invalidate refuse a topic with a pending answer', () => {
  const f = answerable();
  interrupted(f);
  const PENDING = 'interrupted answer — run node .claude/lib/history-distil.mjs answer --resume';
  const before = snapshot(f.d, ANSWER_FILES);
  for (const [label, r] of [['render', renderWith(f, result(f))], ['ledger', ledger(f)]]) {
    assert.equal(r.status, 2, `${label}: ${r.stderr}`);
    assert.ok(r.stderr.includes(PENDING), `${label}: ${r.stderr}`);
  }
  const s = invalidate(f);
  assert.equal(s.status, 0, s.stderr);
  assert.deepEqual(s.summary.skipped, [{ topic: 'billing', reason: PENDING }]);
  assert.equal(topicOf(verify(f).report).note, PENDING);
  assert.deepEqual(snapshot(f.d, ANSWER_FILES), before);
  noLock(f);
});

test('ledger rerun keeps its refs when a parked answer quotes another ref', () => {
  const f = answerable();
  const ref8 = refOf(read(f.d, DISC), 'Q-8');
  const r = answerRound(f, { shown: ['Q-6'], answers: [ans({ q: 'Q-6', route: 'intent', subject: '', answer: `see · ref ${ref8} · first`, confirms: [] })] });
  assert.equal(r.status, 0, r.stderr);
  const l = ledger(f);
  assert.equal(l.status, 0, l.stderr);
  assert.deepEqual(l.summary.reused, ['Q-6', 'Q-7', 'Q-8']);
  for (const [claims, id] of [['r3', 'Q-6'], ['r1,r2', 'Q-7'], ['d2', 'Q-8']]) assert.equal(qOf(f, claims).id, id, claims);
});

test('readiness names the client-confirmed count', () => {
  let f = answerable();
  const n = cov(f).measure.claims;
  assert.ok(lineOf(f.d).includes(`${n} claims (inferred)`), lineOf(f.d));
  assert.equal(answerRound(f).status, 0);
  assert.ok(lineOf(f.d).includes(`${n} claims (${n - 1} inferred, 1 client-confirmed)`), lineOf(f.d));

  // Statement text that looks like a confirmation is not the state field.
  f = answerable({}, () => {}, (g) => {
    const res = result(g);
    res.claims[0] = { ...res.claims[0], statement: 'Invoices are issued · client-confirmed · confirmed 2026-12-01 (Q-1) — monthly.' };
    return res;
  });
  assert.equal(answerRound(f, { answers: [ans({ confirms: [] })] }).status, 0);
  assert.equal(cov(f).measure.confirmed, 0);
  assert.ok(lineOf(f.d).includes(`${n} claims (inferred)`), lineOf(f.d));
});

// ---------------------------------------------------------------------------------------------
// The distil-history workflow under a stub harness
// ---------------------------------------------------------------------------------------------

const WF_KEYS = Array.from({ length: 23 }, (_, i) => `PROJ-${i + 1}`);
const keysOf = (prompt) => JSON.parse(/^KEYS=(.*)$/m.exec(prompt)[1]);
const shareIn = (prompt) => Number(/^FOLLOW_SHARE=(\d+)$/m.exec(prompt)[1]);
const liveRead = (key) => ({ key, updated: iso('2026-01-01'), comments_returned: 1, total: 1, start_at: 0 });

/** Runs the workflow script as the harness does; `reader(n, keys, prompt)` and `synth(prompt)` answer the agents. */
async function runWorkflow({ args = {}, reader = (n, keys) => ({ reads: keys.map(liveRead), followed: [], claims: [] }), synth = () => null } = {}) {
  const src = fs.readFileSync(WORKFLOW, 'utf8').replace('export const meta =', 'const meta =');
  const AsyncFunction = Object.getPrototypeOf(async function () {}).constructor;
  const fn = new AsyncFunction('args', 'agent', 'parallel', 'pipeline', 'phase', 'log', 'budget', src);
  const calls = [];
  const agent = async (prompt, opts = {}) => {
    calls.push({ prompt, opts });
    const m = /^read:(\d+)$/.exec(opts.label || '');
    if (m) return structuredClone(reader(Number(m[1]), keysOf(prompt), prompt));
    if (opts.label === 'synthesize') return structuredClone(synth(prompt));
    throw new Error(`unexpected agent ${opts.label}`);
  };
  const parallel = (ts) => Promise.all(ts.map((t) => t().catch(() => null)));
  const pipeline = () => { throw new Error('pipeline not expected'); };
  const base = {
    topic: 'billing', keys: WF_KEYS, allowlist: { jira_projects: ['PROJ'], confluence_spaces: [] }, followCap: 20,
    modules: ['src/billing'], today: DATE, prdPath: 'docs/PRD.md', openQuestions: [], deciding: ['docs/PRD.md'],
  };
  const input = typeof args === 'string' ? args : { ...base, ...args };
  const result = await fn(input, agent, parallel, pipeline, () => {}, () => {}, { spent: () => 4200 });
  return { result, calls };
}
const readers = (calls) => calls.filter((c) => /^read:\d+$/.test(c.opts.label));

test('workflow fans out readers per batch and returns per-key reads', async () => {
  const { result, calls } = await runWorkflow({ synth: () => ({ claims: [], conflicts: [], questions: [], keywords: [] }) });
  const rs = readers(calls);
  assert.deepEqual(rs.map((c) => c.opts.label), ['read:1', 'read:2', 'read:3']);
  assert.ok(rs.every((c) => keysOf(c.prompt).length <= 10));
  assert.deepEqual(rs.map((c) => shareIn(c.prompt)), [7, 7, 6]);
  assert.equal(rs.reduce((s, c) => s + shareIn(c.prompt), 0), 20);
  assert.equal(calls.filter((c) => c.opts.label === 'synthesize').length, 1);
  assert.equal(result.reads.length, 23);
  assert.deepEqual(result.reads.map((x) => x.key).sort(), [...WF_KEYS].sort());
  assert.equal(result.tokens, 4200);
  const { KINDS, STATES } = await import('../history-distil.mjs');
  for (const c of [rs[0], calls.find((x) => x.opts.label === 'synthesize')]) {
    const claimProps = c.opts.schema.properties.claims.items.properties;
    assert.deepEqual(claimProps.kind.enum, KINDS, 'the schema and render accept the same kinds');
    assert.deepEqual(claimProps.state.enum, STATES, 'the schema and render accept the same states');
  }
});

test('workflow never hands out more follows than the cap', async () => {
  let { calls } = await runWorkflow({ args: { followCap: 1 } });
  assert.deepEqual(readers(calls).map((c) => shareIn(c.prompt)), [1, 0, 0]);
  ({ calls } = await runWorkflow({ args: { followCap: 0 } }));
  assert.deepEqual(readers(calls).map((c) => shareIn(c.prompt)), [0, 0, 0]);
  for (const c of readers(calls)) assert.ok(c.prompt.includes('Follow no link'), c.prompt);
});

test("workflow counts a dead reader's keys as failed", async () => {
  const claimOf = (n) => ({ id: `c${n}`, kind: 'rule', statement: `claim from read:${n}`, state: 'observed', citations: [], code: [] });
  const { result, calls } = await runWorkflow({
    reader: (n, keys) => { if (n === 2) throw new Error('reader died'); return { reads: keys.map(liveRead), followed: [], claims: [claimOf(n)] }; },
  });
  const dead = keysOf(readers(calls)[1].prompt);
  for (const k of dead) assert.equal(result.reads.find((x) => x.key === k).status, 'failed', k);
  assert.equal(result.reads.filter((x) => x.status === 'read').length, 13);
  const s = calls.find((c) => c.opts.label === 'synthesize').prompt;
  assert.ok(s.includes('claim from read:1') && s.includes('claim from read:3'));
  assert.ok(!s.includes('claim from read:2'));
});

test('workflow pins the Jira read and classifies comment completeness', async () => {
  const shapes = {
    'PROJ-1': { comments_returned: 12, total: 12, start_at: 0 },
    'PROJ-2': { comments_returned: 50, total: null, start_at: null },
    'PROJ-3': { comments_returned: 0, total: null, start_at: null },
    'PROJ-4': { comments_returned: 7, total: null, start_at: null },
  };
  const { result, calls } = await runWorkflow({
    args: { keys: Object.keys(shapes) },
    reader: (n, keys) => ({ reads: keys.map((key) => ({ key, updated: iso('2026-02-02'), ...shapes[key] })), followed: [], claims: [] }),
  });
  for (const c of readers(calls)) {
    assert.ok(c.prompt.includes('include="comments", comment_limit=50'), c.prompt);
    assert.ok(c.prompt.includes('jira_get_issue(issue_key=<KEY>, fields="summary,description,updated,status,resolution,issuelinks", include="comments", comment_limit=50)'));
  }
  const want = { 'PROJ-1': 'complete', 'PROJ-2': 'possibly-truncated', 'PROJ-3': 'unknown', 'PROJ-4': 'complete' };
  for (const [key, status] of Object.entries(want)) {
    const e = result.reads.find((x) => x.key === key);
    assert.deepEqual(e, {
      key, status: 'read', version: iso('2026-02-02'),
      comments: { returned: shapes[key].comments_returned, total: shapes[key].total, start_at: shapes[key].start_at, status },
    });
  }
});

test('workflow output renders through the CLI', async () => {
  const f = distilled();
  const o = out('args.json');
  const a = distil(f, ['args', '--topic', 'billing', '--date', DATE, '--out', o]);
  assert.equal(a.status, 0, a.stderr);
  const args = JSON.parse(fs.readFileSync(o, 'utf8'));
  const made = [];
  const reader = (n, keys) => {
    const claims = keys.map((k) => {
      const c = claim(f, `r${made.length + 1}`, 'rule', `Billing invoice numbering rule stays sequential for ${k}.`, [k]);
      made.push(c);
      return c;
    });
    return { reads: keys.map((key) => ({ key, updated: ver(f, key), comments_returned: 1, total: 1, start_at: 0 })), followed: [], claims };
  };
  const synth = () => ({ claims: made, conflicts: [], questions: [], keywords: ['billing', 'invoice', 'numbering', 'rule', 'sequential'] });
  const { result } = await runWorkflow({ args: JSON.stringify(args), reader, synth });
  assert.notEqual(VERSIONS[f.edited], LIVE);
  const r = renderWith(f, result);
  assert.equal(r.status, 0, r.stderr);
  const page = read(f.d, PAGE);
  const edited = page.split('\n').filter((l) => l.startsWith('- **') && l.includes(`${f.edited}@`));
  assert.equal(edited.length, 1);
  assert.ok(edited[0].includes(`${f.edited}@${LIVE}`), edited[0]);
  assert.equal(r.summary.claims, f.keys.length, JSON.stringify(r.summary.refused));
});

// ---------------------------------------------------------------------------------------------
// Command and reference texts
// ---------------------------------------------------------------------------------------------

test('command and reference texts pin the distillation contract', async () => {
  const text = (rel) => fs.readFileSync(path.join(REPO, rel), 'utf8');
  const onOneLine = (rel, lit) => assert.ok(text(rel).split('\n').some((l) => l.includes(lit)), `${rel}: ${lit}`);
  const CMD = '.claude/commands/setup/distil-history.md';
  for (const lit of [
    'node .claude/lib/history-distil.mjs select', 'node .claude/lib/history-distil.mjs approve',
    'node .claude/lib/history-distil.mjs select --list-components', 'node .claude/lib/history-distil.mjs args',
    '--approved-by <who> --client <who>', 'node .claude/lib/history-distil.mjs render', 'node .claude/lib/history-distil.mjs ledger',
    "scriptPath: '.claude/workflows/distil-history.js'", '/setup:distil-history --resume <topic>',
    'history pages need a developer-only wiki (Scenario A)', '/discover --fault-lines',
  ]) onOneLine(CMD, lit);
  onOneLine('.claude/commands/prime.md', 'node .claude/lib/history-readiness.mjs');
  const fm = /^---\n([\s\S]*?)\n---\n/.exec(text('.claude/commands/prime.md'))[1];
  const tools = fm.split('\n').find((l) => l.startsWith('allowed-tools:')) ?? '';
  assert.ok(tools.split(/,\s*/).map((s) => s.replace(/^allowed-tools:\s*/, '').trim()).includes('Bash(node .claude/lib/history-readiness.mjs)'), tools);
  assert.ok(text('.agents/reference/security-egress.md').split('\n')
    .some((l) => l.startsWith('| `.claude/commands/setup/distil-history.md` → `.claude/lib/history-distil.mjs`')));
  onOneLine('.claude/commands/prime-ba.md', 'history-readiness');
  onOneLine('.claude/commands/setup/map-codebase.md', '/setup:distil-history');
  onOneLine('.agents/reference/tracker-history.md', '## Distillation');
  onOneLine('.claude/docs/guide.md', '/setup:distil-history');
  onOneLine('.claude/starter-sync-playbook.md', 'history-distil.mjs');
  const ref = text('.agents/reference/tracker-history.md');
  const section = ref.slice(ref.indexOf('## Distillation'));
  const body = section.slice(0, section.indexOf('\n## ', 3) < 0 ? undefined : section.indexOf('\n## ', 3));
  const codes = body.split('\n').map((l) => /^\| `([^`]+)` \|/.exec(l)?.[1]).filter(Boolean);
  const { REASONS } = await import('../history-distil.mjs');
  assert.deepEqual(codes, REASONS);
});

test('command, template and reference texts pin the claim refresh contract', async () => {
  const text = (rel) => fs.readFileSync(path.join(REPO, rel), 'utf8');
  /** The lines from `heading` up to the next heading of the same or a higher level. */
  const section = (body, heading) => {
    const lines = body.split('\n');
    const at = lines.findIndex((l) => l === heading || l.startsWith(`${heading} `));
    assert.ok(at >= 0, heading);
    const level = /^#+/.exec(heading)[0].length;
    const end = lines.findIndex((l, i) => i > at && /^#+ /.test(l) && /^#+/.exec(l)[0].length <= level);
    return lines.slice(at, end < 0 ? undefined : end);
  };
  const onOneLine = (lines, ...lits) => assert.ok(lines.some((l) => lits.every((x) => l.includes(x))), lits.join(' + '));

  const CMD = text('.claude/commands/setup/distil-history.md');
  const refresh = section(CMD, '## --refresh');
  const order = [
    'node .claude/lib/history-distil.mjs verify', '! node .claude/lib/history-index.mjs sync --sweep',
    'node .claude/lib/history-distil.mjs invalidate', '/setup:distil-history --resume <topic>',
  ].map((lit) => refresh.findIndex((l) => l.includes(lit)));
  assert.ok(order.every((i) => i >= 0), JSON.stringify(order));
  assert.deepEqual([...order].sort((a, b) => a - b), order);
  const resume = section(CMD, '## --resume <topic>');
  onOneLine(resume, 'stale', 'args', 'Workflow', 'render', 'ledger');
  onOneLine(resume, 'nothing survived');
  onOneLine(resume, 'skip `ledger`');
  const fm = /^---\n([\s\S]*?)\n---\n/.exec(CMD)[1];
  assert.ok(fm.split('\n').some((l) => l.startsWith('argument-hint:') && l.includes('--refresh')), fm);

  const WIKI = text('.claude/commands/setup/createwikillm.md').split('\n');
  const from = WIKI.findIndex((l) => l.startsWith('### 5.3'));
  const to = WIKI.findIndex((l, i) => i > from && l.startsWith('## Step 6'));
  assert.ok(from >= 0 && to > from);
  const lint = WIKI.slice(from, to);
  onOneLine(lint, 'allowed-tools: Bash(node .claude/lib/history-distil.mjs verify)');
  const claims = lint.slice(lint.findIndex((l) => l.startsWith('**History claims**')));
  const block = claims.slice(0, claims.findIndex((l, i) => i > 0 && /^\*\*[A-Z]/.test(l)));
  assert.ok(block.length > 1, 'History claims block');
  onOneLine(block, 'history-coverage.json', 'node .claude/lib/history-distil.mjs verify');
  onOneLine(block, 'stale', 'invalidated', 'critical');
  onOneLine(block, 'sweep_due', 'warning');
  onOneLine(block, 'never a statement or a quote');
  assert.ok(!block.some((l) => l.includes('critical') && l.includes('sweep_due')), 'sweep_due maps to warning, not critical');
  const ingest = WIKI.slice(WIKI.findIndex((l) => l.startsWith('### 5.1')), WIKI.findIndex((l) => l.startsWith('### 5.2')));
  onOneLine(ingest, 'never edits a `generator: history-distil` page');
  onOneLine(section(lint.join('\n'), '### 2.'), 'generator: history-distil', 'every other category');
  onOneLine(section(lint.join('\n'), '### 4.'), 'never edits a `generator: history-distil` page');
  onOneLine(section(lint.join('\n'), '## CRITICAL rules'), 'Never hand-edit a `generator: history-distil` page');

  const ref = text('.agents/reference/tracker-history.md');
  const heads = ref.split('\n').filter((l) => /^## /.test(l));
  const pos = (h) => heads.indexOf(h);
  assert.ok(pos('## Distillation') >= 0 && pos('## Distillation') < pos('## Claim refresh') && pos('## Claim refresh') < pos('## Known limits'), heads.join(' | '));
  const states = section(ref, '## Claim refresh').map((l) => /^\| `([^`]+)` \|/.exec(l)?.[1]).filter(Boolean);
  const { CLAIM_STATES } = await import('../history-distil.mjs');
  assert.deepEqual(states, CLAIM_STATES);
  for (const lit of ['SWEEP_DAYS = 30', 'question_keys', 'claims_page_sha256']) assert.ok(ref.includes(lit), lit);

  const row = text('.agents/reference/security-egress.md').split('\n')
    .find((l) => l.startsWith('| `.claude/commands/setup/distil-history.md` → `.claude/lib/history-distil.mjs`')) ?? '';
  for (const lit of ['`verify`', '`invalidate`', 'Bash(node .claude/lib/history-distil.mjs verify)']) assert.ok(row.includes(lit), lit);
});

test('command, template and reference texts pin the answer routing contract', async () => {
  const text = (rel) => fs.readFileSync(path.join(REPO, rel), 'utf8');
  /** The lines from `heading` up to the next heading of the same or a higher level. */
  const section = (body, heading) => {
    const lines = body.split('\n');
    const at = lines.findIndex((l) => l === heading || l.startsWith(`${heading} `));
    assert.ok(at >= 0, heading);
    const level = /^#+/.exec(heading)[0].length;
    const end = lines.findIndex((l, i) => i > at && /^#+ /.test(l) && /^#+/.exec(l)[0].length <= level);
    return lines.slice(at, end < 0 ? undefined : end);
  };
  const onOneLine = (lines, ...lits) => assert.ok(lines.some((l) => lits.every((x) => l.includes(x))), lits.join(' + '));

  const DISCOVER = text('.claude/commands/discover.md');
  const fm = /^---\n([\s\S]*?)\n---\n/.exec(DISCOVER)[1];
  const tools = (fm.split('\n').find((l) => l.startsWith('allowed-tools:')) ?? '').replace(/^allowed-tools:\s*/, '').split(/,\s*/).map((s) => s.trim());
  for (const grant of ['Bash(node .claude/lib/history-distil.mjs answer:*)', 'Bash(bash .claude/lib/backlog-source.sh owner)']) {
    assert.ok(tools.includes(grant), `${grant}: ${tools.join(' | ')}`);
  }
  const lines = DISCOVER.split('\n');
  const gateAt = lines.findIndex((l) => l.startsWith('**HARD GATE'));
  const gateEnd = lines.findIndex((l, i) => i > gateAt && !l.trim());
  const gate = lines.slice(gateAt, gateEnd);
  onOneLine(gate, 'node .claude/lib/history-distil.mjs answer');
  onOneLine(gate, '`.agents/reference/tracker-history.md` → Answers');
  const fault = section(DISCOVER, '### Fault-line mode (`--fault-lines`)');
  for (const lit of [
    'node .claude/lib/history-distil.mjs answer --round <file>', 'bookkeeping prompt', 'does not count against the five',
    'recompute the Definition of Ready after the answer call', 'Propose `confirms` only from that entry\'s claims',
    'the question is not re-asked', 'gets route `intent` whatever the claim kind',
    '| a PRD conflict | `intent` |', '| a question about a `decision` claim | `decision` |',
    '| a question about a `term` | `vocabulary` |', '| a question about a `rule`, `integration` or `defect` | `rule` |',
  ]) onOneLine(fault, lit);
  onOneLine(lines, 'open — history question: /discover --fault-lines asks it');
  onOneLine(lines, 'an answer round is unfinished — run node .claude/lib/history-distil.mjs answer --resume');

  const DISTIL = text('.claude/commands/setup/distil-history.md');
  onOneLine(DISTIL.split('\n'), 'client_minutes: <measure.client_minutes from the coverage record');
  onOneLine(section(DISTIL, '## --resume <topic>'), 'page.pending_op: answer', 'node .claude/lib/history-distil.mjs answer --resume');

  // coverage.md §5 items 6 and 8 (numbered items restart per section).
  const walk = section(text('.claude/skills/discover/coverage.md'), '## 5. Walkthrough');
  const items = (n) => {
    const at = walk.findIndex((l) => l.startsWith(`${n}. **`));
    assert.ok(at >= 0, `coverage.md §5 item ${n}`);
    const end = walk.findIndex((l, i) => i > at && /^[0-9]+\. \*\*/.test(l));
    return walk.slice(at, end < 0 ? undefined : end);
  };
  onOneLine(items(6), 'open — history question: /discover --fault-lines asks it');
  onOneLine(items(8), 'node .claude/lib/history-distil.mjs answer');

  onOneLine(text('.claude/skills/discover/discovery-template.md').split('\n'),
    '→ A: "<answer>" · respondent "<who>" <on> · route <route> · basis:');

  const REF = text('.agents/reference/tracker-history.md');
  const heads = REF.split('\n').filter((l) => /^## /.test(l));
  const pos = (h) => heads.indexOf(h);
  assert.ok(pos('## Claim refresh') >= 0 && pos('## Claim refresh') < pos('## Answers') && pos('## Answers') < pos('## Known limits'), heads.join(' | '));
  const answers = section(REF, '## Answers');
  // The reason table: from its `**Reason codes**` lead-in to the first non-table line after the rows.
  const from = answers.findIndex((l) => l.startsWith('**Reason codes**'));
  assert.ok(from >= 0, '**Reason codes**');
  const top = answers.findIndex((l, i) => i > from && l.startsWith('|'));
  const end = answers.findIndex((l, i) => i > top && !l.startsWith('|'));
  const codes = answers.slice(top, end < 0 ? undefined : end).map((l) => /^\| `([^`]+)` \|/.exec(l)?.[1]).filter(Boolean);
  const { ANSWER_REASONS } = await import('../history-distil.mjs');
  assert.deepEqual(codes, ANSWER_REASONS);
  for (const lit of ['pending_answer', 'client_minutes', 'generator: history-answers', '.agents/memory/decisions.md']) onOneLine(answers, lit);

  const row = text('.agents/reference/security-egress.md').split('\n')
    .find((l) => l.startsWith('| `.claude/commands/setup/distil-history.md` → `.claude/lib/history-distil.mjs`')) ?? '';
  for (const lit of ['`answer`', 'Bash(node .claude/lib/history-distil.mjs answer:*)']) assert.ok(row.includes(lit), lit);
});
