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
