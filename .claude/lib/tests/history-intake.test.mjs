// Offline tests of the BA intake over the tracker history (#467): history-intake.mjs gate, candidates and
// eval. Every CLI runs by a relative path from inside a temp git repo; the index store lives in a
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
import { topicNote } from '../history-distil.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const LIB = path.resolve(HERE, '..');
const REPO = path.resolve(HERE, '..', '..', '..');
const FIX = path.join(HERE, 'fixtures', 'history-intake');
const BASE_ENV = Object.fromEntries(Object.entries(process.env).filter(([k]) => !k.startsWith('GIT_')));
const ENV = { ...BASE_ENV, GIT_CONFIG_GLOBAL: '/dev/null', GIT_CONFIG_NOSYSTEM: '1' };
const LIBS = ['history-intake.mjs', 'history-distil.mjs', 'history-readiness.mjs', 'discovery-ledger.mjs', 'history-index.mjs',
  'tracker-history.mjs', 'backlog-check.mjs', 'yaml-subset.mjs', 'plan-owner.mjs', 'coding-standards-render.mjs', 'backlog-source.sh'];
const DATE = '2026-12-15';
const SITE = 'https://acme.atlassian.net';
const CONF_SITE = 'https://acme.atlassian.net/wiki';
const HOST = 'acme.atlassian.net';
const PART = sha16(`${SITE}\nacc-1`);
const PART2 = sha16(`${SITE}\nacc-2`);
const STAMP = '2026-12-01T08:30:00.000Z';
const COVERAGE = '.agents/wiki/meta/history-coverage.json';
const RECOUNT = 'intake=stop reason=count-unknown next=/setup:start --rerun (recount)\n';
const INCONSISTENT = 'index inconsistent — ! node .claude/lib/history-index.mjs sync --sweep';
const RACE_HOOK = '.claude/lib/tests/fixtures/history-intake/race-hook.mjs';

// ---------------------------------------------------------------------------------------------
// Fixture helpers
// ---------------------------------------------------------------------------------------------

function git(cwd, ...args) {
  return execFileSync('git', ['-c', 'user.email=t@t', '-c', 'user.name=t', '-c', 'init.defaultBranch=main',
    '-c', 'commit.gpgsign=false', ...args], { cwd, encoding: 'utf8', env: ENV, stdio: ['ignore', 'pipe', 'pipe'] });
}
const tmp = (name) => fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), name)));
const read = (d, rel) => fs.readFileSync(path.join(d, rel), 'utf8');
const sha256 = (s) => crypto.createHash('sha256').update(s).digest('hex');
function write(d, rel, text) {
  fs.mkdirSync(path.dirname(path.join(d, rel)), { recursive: true });
  fs.writeFileSync(path.join(d, rel), text);
}
const writeJson = (d, rel, v) => write(d, rel, `${JSON.stringify(v, null, 2)}\n`);
const out = (name = 'o.json') => path.join(tmp('hintake-out-'), name);

/** A temp git repo with the libraries, a wiki and the agreed `.env`; `mode` goes to the profile. */
function repo({ mode, env = `JIRA_URL=${SITE}\nJIRA_USERNAME=u\nJIRA_API_TOKEN=x\n`, wiki = true } = {}) {
  const d = tmp('hintake-');
  git(d, 'init', '-q');
  fs.mkdirSync(path.join(d, '.claude', 'lib'), { recursive: true });
  for (const f of LIBS) fs.copyFileSync(path.join(LIB, f), path.join(d, '.claude', 'lib', f));
  if (mode !== undefined) writeJson(d, '.claude/project-profile.json', { mode });
  if (wiki) {
    write(d, '.agents/wiki/SCHEMA.md', '# Wiki schema\n');
    write(d, '.agents/wiki/index.md', '# Wiki index\n\n## Concepts\n');
  }
  write(d, '.env', env);
  return d;
}

function record(d, { projects = ['PROJ'], spaces = [], sites = [siteFingerprint('jira', SITE)], access = true, ...over } = {}) {
  const rec = {
    schema: 1, tracker: 'jira', threshold: 500, state: 'required', count: 612, bound: 'exact',
    counted_at: '2026-12-01T00:00:00Z', method: 'index sync (REST), unique ids', scope: { jira_projects: projects },
    per_project: Object.fromEntries(projects.map((p) => [p, { status: 'exact', keys: 306, code: '' }])),
    ...(access ? {
      access: {
        permitted_by: 'Client CTO', permitted_on: '2026-12-01', readers: ['distillation readers'], jira_projects: projects,
        confluence_spaces: spaces, sites, recorded_at: '2026-12-01T00:00:00Z',
      },
    } : {}),
    ...over,
  };
  writeJson(d, '.agents/tracker-history.json', rec);
  return rec;
}

/** One index row in the writer's shape (history-index.mjs jiraRow). */
function row(key, over = {}) {
  const [project, n] = key.split('-');
  return {
    id: String((project === 'PROJ' ? 10000 : 20000) + Number(n)), key, project, type: 'Story', status: 'Done',
    status_category: 'done', created: '2023-05-01T10:00:00.000+0000', updated: '2024-01-01T10:00:00.000+0000',
    resolved: null, epic: null, parent: null, components: [], labels: [], links: [], comments: 0,
    summary: `routine maintenance item ${n}`, ...over,
  };
}

const scopeOf = (rows) => ({
  watermark: STAMP, progress: null, last_run: { outcome: 'complete', started: STAMP }, swept_at: STAMP,
  rows: rows.filter((r) => !r.gone).length, gone: rows.filter((r) => r.gone).length,
});

/** A partition of `rows` (all projects named by their rows, or `projects`) under `home`. */
function partition(home, { fp = PART, rows = [row('PROJ-1')], projects = null, scopes = {}, gaps = [] } = {}) {
  const dir = path.join(home, HOST, fp);
  fs.mkdirSync(path.join(dir, 'jira'), { recursive: true });
  const names = projects ?? [...new Set(rows.map((r) => r.project))];
  const sc = {};
  for (const p of names) {
    const mine = rows.filter((r) => r.project === p);
    sc[`jira/${p}`] = { ...scopeOf(mine), ...scopes[`jira/${p}`] };
    fs.writeFileSync(path.join(dir, 'jira', `${p}.jsonl`), mine.map((r) => `${JSON.stringify(r)}\n`).join(''));
  }
  for (const [k, v] of Object.entries(scopes)) if (!k.startsWith('jira/')) sc[k] = v;
  fs.writeFileSync(path.join(dir, 'manifest.json'), JSON.stringify({ schema: 1, host: HOST, deployment: 'cloud', account: fp, scopes: sc, gaps, redactions: [] }));
  return dir;
}

/**
 * A topic as `render` leaves it: the coverage entry and the page. claims: [{id, cites: [key…]}];
 * invalidated: claim ids marked changed (the topic is then stale).
 */
function topicFixture(d, {
  name = 'reading-list', keywords = ['reading list'], claims = [{ id: 'c1', cites: ['PROJ-1'] }], invalidated = [],
  status, projects = ['PROJ'], spaces = [], confSiteFp = null, components = ['Library'], fp = PART,
} = {}) {
  const page = ['---', `title: ${JSON.stringify(`History: ${name}`)}`, `keywords: ${JSON.stringify(keywords)}`, 'sources: []',
    `updated: ${DATE}`, 'generator: history-distil', 'status: inferred', '---', '', `# History: ${name}`, ''].join('\n');
  write(d, `.agents/wiki/concepts/${name}.md`, page);
  const map = claims.map((c) => ({ id: c.id, kind: 'decision', cites: c.cites.map((key) => ({ key, version: '2024-01-01T10:00:00.000+0000' })) }));
  const pageSha = sha256(page);
  const keys = [...new Set(claims.flatMap((c) => c.cites))];
  const entry = {
    status: status ?? (invalidated.length ? 'stale' : 'distilled'), approved_by: 'Dev Lead', client: 'Client CTO', approved_on: DATE,
    area: { components, modules: ['src'] }, since: '2025-12-15', cap: 40, follow_cap: 0,
    allowlist: { jira_projects: projects, confluence_spaces: spaces }, read: keys.map((key) => ({ key, version: '2024-01-01T10:00:00.000+0000' })),
    read_sha256: 'x', site_fp: siteFingerprint('jira', SITE), conf_site_fp: confSiteFp, partition: fp,
    page: { path: `concepts/${name}.md`, sha256: pageSha }, claims: map, claims_sha256: sha256(JSON.stringify(map)),
    claims_page_sha256: pageSha,
    ...(invalidated.length ? {
      invalidated: { on: DATE, claims: invalidated.map((id) => ({ id, state: 'changed', key: claims.find((c) => c.id === id).cites[0] })) },
    } : {}),
  };
  const cov = fs.existsSync(path.join(d, COVERAGE)) ? JSON.parse(read(d, COVERAGE)) : { schema: 1, topics: {} };
  cov.topics[name] = entry;
  writeJson(d, COVERAGE, cov);
  return entry;
}

/** A repo whose knowledge is ready: record, agreement, one partition, one usable topic. */
function ready(opts = {}) {
  const d = repo(opts.repo);
  record(d, opts.record);
  const home = tmp('hintake-home-');
  partition(home, opts.partition);
  topicFixture(d, opts.topic);
  return { d, home };
}

function cli(d, args, env = {}, pre = []) {
  const r = spawnSync(process.execPath, [...pre, '.claude/lib/history-intake.mjs', ...args], { cwd: d, env: { ...ENV, ...env }, encoding: 'utf8' });
  return { status: r.status, stdout: r.stdout, stderr: r.stderr };
}
const gate = (f, args = [], env = {}) => cli(f.d, ['gate', '--tracker', 'jira', ...args], { HISTORY_INDEX_HOME: f.home, ...env });
const noHome = () => tmp('hintake-nohome-');

// ---------------------------------------------------------------------------------------------
// gate
// ---------------------------------------------------------------------------------------------

test('topic fixture is usable', () => {
  const f = ready();
  const cov = JSON.parse(read(f.d, COVERAGE));
  const note = topicNote(f.d, 'reading-list', cov.topics['reading-list'],
    { projects: new Set(['PROJ']), siteFp: siteFingerprint('jira', SITE), recover: false });
  assert.equal(note, null);
});

test('gate prints live for a tracker that is not jira', () => {
  const d = repo({ mode: 'brownfield' });
  const r = cli(d, ['gate', '--tracker', 'github'], { HISTORY_INDEX_HOME: noHome() });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.stdout, 'intake=live reason=tracker-not-jira\n');
});

test('gate stops a brownfield jira project with no record', () => {
  const d = repo({ mode: 'brownfield' });
  const r = cli(d, ['gate', '--tracker', 'jira'], { HISTORY_INDEX_HOME: noHome() });
  assert.equal(r.status, 3, r.stderr);
  assert.equal(r.stdout, RECOUNT);
});

test('gate prints live for a greenfield jira project with no record', () => {
  for (const d of [repo({ mode: 'greenfield' }), repo()]) {
    const r = cli(d, ['gate', '--tracker', 'jira'], { HISTORY_INDEX_HOME: noHome() });
    assert.equal(r.status, 0, r.stderr);
    assert.equal(r.stdout, 'intake=live reason=no-record\n');
  }
});

test('gate stops on an unreadable record', () => {
  const d = repo({ mode: 'brownfield' });
  write(d, '.agents/tracker-history.json', '{');
  const r = cli(d, ['gate', '--tracker', 'jira'], { HISTORY_INDEX_HOME: noHome() });
  assert.equal(r.status, 3, r.stderr);
  assert.equal(r.stdout, 'intake=stop reason=record-unreadable next=restore it from git or remove it, then /setup:start --rerun\n');
});

test('gate stops on count unknown even with a required previous state', () => {
  const f = ready({ record: { state: 'count unknown', previous: 'required', count: null, bound: 'none' } });
  const r = gate(f);
  assert.equal(r.status, 3, r.stderr);
  assert.equal(r.stdout, RECOUNT);
});

test('gate prints live for an optional record', () => {
  const f = ready({ record: { state: 'optional', count: 120, bound: 'exact' } });
  const r = gate(f);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.stdout, 'intake=live reason=optional\n');
});

test('gate stops an optional record its own count contradicts', () => {
  for (const over of [{ count: 612, bound: 'exact' }, { count: 120, bound: 'lower' }, { count: undefined, bound: 'exact' },
    { count: -1, bound: 'exact' }, { count: 'unknown', bound: 'exact' }, { count: false, bound: 'exact' }, { count: 1.5, bound: 'exact' }]) {
    const f = ready({ record: { state: 'optional', ...over } });
    const r = gate(f);
    assert.equal(r.status, 3, JSON.stringify(over));
    assert.equal(r.stdout, RECOUNT, JSON.stringify(over));
  }
});

test('gate stops required without a wiki', () => {
  const f = ready();
  fs.rmSync(path.join(f.d, '.agents/wiki/SCHEMA.md'));
  const r = gate(f);
  assert.equal(r.status, 3);
  assert.equal(r.stdout, 'intake=stop reason=no-wiki next=/setup:createwikillm\n');
});

test('gate stops required without the client agreement', () => {
  const f = ready({ record: { access: false } });
  const r = gate(f);
  assert.equal(r.status, 3);
  assert.equal(r.stdout, 'intake=stop reason=no-agreement next=record the client agreement (tracker-history.mjs consent)\n');
});

test('gate stops a site with a port or path', () => {
  const url = 'https://acme.atlassian.net/jira';
  const f = ready({ repo: { env: `JIRA_URL=${url}\n` }, record: { sites: [siteFingerprint('jira', url)] } });
  const r = gate(f);
  assert.equal(r.status, 3);
  assert.equal(r.stdout, 'intake=stop reason=site-not-root next=site with a port or path — the index partition cannot be bound to it offline\n');
});

test('gate stops when no partition covers the agreed projects', () => {
  const f = ready();
  const line = 'intake=stop reason=no-index next=! node .claude/lib/history-index.mjs sync\n';
  let r = gate(f, [], { HISTORY_INDEX_HOME: noHome() });
  assert.equal(r.status, 3);
  assert.equal(r.stdout, line);
  const home = tmp('hintake-home-');
  partition(home, { scopes: { 'jira/PROJ': { watermark: null } } });
  r = gate(f, [], { HISTORY_INDEX_HOME: home });
  assert.equal(r.status, 3);
  assert.equal(r.stdout, line);
});

test('gate skips a partition that does not cover the agreed projects', () => {
  const f = ready();
  const bad = path.join(f.home, HOST, PART2);
  fs.mkdirSync(bad, { recursive: true });
  fs.writeFileSync(path.join(bad, 'manifest.json'), '{');
  const r = gate(f);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.stdout, `intake=index partition=${PART} topics=1\n`);
});

test('gate stops on several partitions and takes --partition', () => {
  const f = ready();
  partition(f.home, { fp: PART2 });
  let r = gate(f);
  assert.equal(r.status, 3);
  assert.equal(r.stdout, `intake=stop reason=several-partitions next=pass --partition ${[PART, PART2].sort().join(' | ')}\n`);
  r = gate(f, ['--partition', PART]);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.stdout, `intake=index partition=${PART} topics=1\n`);
  r = gate(f, ['--partition', 'xyz']);
  assert.equal(r.status, 2);
  assert.match(r.stderr, /^history-intake: /);
});

test('gate stops when the store is inside a git work tree', () => {
  const f = ready();
  const r = gate(f, [], { HISTORY_INDEX_HOME: path.join(f.d, 'store') });
  assert.equal(r.status, 3);
  assert.equal(r.stdout, 'intake=stop reason=store-refused next=store home is inside a git work tree — set HISTORY_INDEX_HOME outside every checkout\n');
});

test('gate stops while a sync holds the lock', () => {
  const f = ready();
  fs.mkdirSync(path.join(f.home, HOST, '.lock'));
  const r = gate(f);
  assert.equal(r.status, 3);
  assert.equal(r.stdout, 'intake=stop reason=sync-running next=a sync is running — wait and rerun\n');
});

test('gate stops when no topic is usable', () => {
  const f = ready();
  fs.rmSync(path.join(f.d, COVERAGE));
  let r = gate(f);
  assert.equal(r.status, 3);
  assert.equal(r.stdout, 'intake=stop reason=no-topic next=/setup:distil-history\n');

  const g = ready();
  fs.appendFileSync(path.join(g.d, '.agents/wiki/concepts/reading-list.md'), 'a hand edit\n');
  r = gate(g);
  assert.equal(r.status, 3);
  assert.equal(r.stdout, 'intake=stop reason=no-topic next=page edited by hand — restore it from git or remove it\n');

  const h = ready();
  const cov = JSON.parse(read(h.d, COVERAGE));
  cov.topics = { '../X SECRETWORD': cov.topics['reading-list'] };
  writeJson(h.d, COVERAGE, cov);
  r = gate(h);
  assert.equal(r.status, 3);
  assert.equal(r.stdout, 'intake=stop reason=no-topic next=topic 1: topic record unreadable\n');
  assert.doesNotMatch(r.stdout + r.stderr, /SECRETWORD/);
});

test('gate stops on a selected topic with its resume step', () => {
  const f = ready({ topic: { status: 'selected' } });
  const r = gate(f);
  assert.equal(r.status, 3);
  assert.equal(r.stdout, 'intake=stop reason=no-topic next=/setup:distil-history --resume reading-list\n');
});

test('gate blocks a topic whose Confluence space left the agreement', () => {
  const env = `JIRA_URL=${SITE}\nCONFLUENCE_URL=${CONF_SITE}\n`;
  const sites = [siteFingerprint('jira', SITE), siteFingerprint('confluence', CONF_SITE)];
  const mixed = { spaces: ['DOCS'], confSiteFp: siteFingerprint('confluence', CONF_SITE) };
  const f = ready({ repo: { env }, record: { sites }, topic: mixed });
  let r = gate(f);
  assert.equal(r.status, 3);
  assert.equal(r.stdout, 'intake=stop reason=no-topic next=approved space outside the current agreement — approve the topic again\n');
  topicFixture(f.d, { name: 'billing', claims: [{ id: 'c1', cites: ['PROJ-1'] }] });
  r = gate(f);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.stdout, `intake=index partition=${PART} topics=1\n`);
});

test('gate refuses a partition whose dates are not timestamps', () => {
  const f = ready({ partition: { scopes: { 'jira/PROJ': { watermark: 'SECRETWORD' } } } });
  const r = gate(f);
  assert.equal(r.status, 3);
  assert.equal(r.stdout, 'intake=stop reason=no-index next=! node .claude/lib/history-index.mjs sync\n');
  assert.doesNotMatch(r.stdout + r.stderr, /SECRETWORD/);
});

test('gate prints index when the knowledge is ready', () => {
  const f = ready();
  const r = gate(f);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.stdout, `intake=index partition=${PART} topics=1\n`);
});

// ---------------------------------------------------------------------------------------------
// candidates
// ---------------------------------------------------------------------------------------------

const link = (key) => ({ type: 'relates', dir: 'out', key });
/** Two agreed projects; every summary carries SECRETWORD, which no output may echo. */
function cRows() {
  return [
    row('PROJ-1', { summary: 'Reading list export SECRETWORD', labels: ['ux'], components: ['Library'], updated: '2024-03-01T10:00:00.000+0000',
      links: [link('PROJ-3'), link('OTHER-9'), link('PROJ-4')] }),
    row('PROJ-2', { summary: 'Wishlist sharing SECRETWORD', components: ['Library'], epic: 'PROJ-50' }),
    row('PROJ-3', { summary: 'Plain row SECRETWORD' }),
    row('PROJ-4', { summary: 'Reading list import SECRETWORD', gone: '2026-11-01', links: [link('PROJ-5')] }),
    row('PROJ-5', { summary: 'Neighbour SECRETWORD' }),
    row('PROJ-6', { summary: 'Another plain SECRETWORD' }),
    row('OPS-1', { summary: 'Reading list mirror SECRETWORD', components: ['Sync'] }),
    row('OPS-2', { summary: 'Ops plain SECRETWORD' }),
  ];
}
const C_TOPIC = {
  keywords: ['bookshelf'], claims: [{ id: 'c1', cites: ['PROJ-6', 'PROJ-4'] }, { id: 'c2', cites: ['OPS-2'] }],
  invalidated: ['c2'], projects: ['PROJ', 'OPS'],
};
function cbase({ record: rec = {}, partition: part = {}, topic = {}, env } = {}) {
  const d = repo(env ? { env } : {});
  record(d, { projects: ['PROJ', 'OPS'], ...rec });
  const home = tmp('hintake-home-');
  partition(home, { rows: cRows(), ...part });
  const entry = topicFixture(d, { ...C_TOPIC, ...topic });
  return { d, home, entry };
}
const cand = (f, args, env = {}, pre = []) => cli(f.d, ['candidates', ...args], { HISTORY_INDEX_HOME: f.home, ...env }, pre);
/** Runs candidates into a fresh --out; returns the result and the parsed file. */
function run(f, args, env = {}) {
  const o = out();
  const r = cand(f, [...args, '--out', o], env);
  assert.equal(r.status, 0, r.stderr + r.stdout);
  return { r, o, file: JSON.parse(fs.readFileSync(o, 'utf8')) };
}
const keysOf = (file, source) => file.candidates.filter((c) => !source || c.sources.some((s) => s === source || s.startsWith(source))).map((c) => c.key);

test('candidates finds index rows by summary label and component terms', () => {
  const f = cbase();
  let { file } = run(f, ['--term', 'reading list', '--term', 'export']);
  const idx = file.candidates.filter((c) => c.sources.includes('index'));
  assert.deepEqual(idx.map((c) => [c.key, c.tier, c.score]), [['PROJ-1', 1, 2], ['OPS-1', 1, 1]]);
  ({ file } = run(f, ['--term', 'reading sharing']));
  assert.deepEqual(keysOf(file, 'index'), []);
  ({ file } = run(f, ['--term', 'UX']));
  assert.deepEqual(keysOf(file, 'index'), ['PROJ-1']);
  ({ file } = run(f, ['--term', 'sync']));
  assert.deepEqual(keysOf(file, 'index'), ['OPS-1']);
  ({ file } = run(f, ['--component', 'library']));
  assert.deepEqual(keysOf(file, 'index'), ['PROJ-1', 'PROJ-2']);
  ({ file } = run(f, ['--epic', 'PROJ-50']));
  assert.deepEqual(keysOf(file, 'index'), ['PROJ-2']);
  const r = cand(f, ['--out', out()]);
  assert.equal(r.status, 2);
});

test('candidates adds the cited keys of a matching topic and skips invalidated claims', () => {
  const f = cbase();
  const { file } = run(f, ['--term', 'bookshelf']);
  assert.deepEqual(file.candidates, [{ key: 'PROJ-6', project: 'PROJ', sources: ['wiki:reading-list#c1'], tier: 2, score: 1 }]);
  assert.deepEqual(file.topics.used, [{ name: 'reading-list', status: 'stale', claims12: f.entry.claims_sha256.slice(0, 12), invalidated: ['c2'] }]);
  assert.equal(file.gone, 1);
});

test('candidates names a blocked topic and never uses its claims', () => {
  const f = cbase();
  topicFixture(f.d, { name: 'atlas', keywords: ['bookshelf'], claims: [{ id: 'c1', cites: ['PROJ-5'] }] });
  fs.appendFileSync(path.join(f.d, '.agents/wiki/concepts/atlas.md'), 'a hand edit\n');
  const { file } = run(f, ['--term', 'bookshelf']);
  assert.ok(!keysOf(file).includes('PROJ-5'));
  assert.deepEqual(file.topics.blocked, [{ name: 'atlas', note: 'page edited by hand — restore it from git or remove it' }]);
});

test('candidates follows one hop of links inside the agreed projects only', () => {
  const f = cbase();
  const { file } = run(f, ['--term', 'export']);
  assert.deepEqual(file.candidates.map((c) => [c.key, c.sources, c.tier]), [['PROJ-1', ['index'], 1], ['PROJ-3', ['link'], 3]]);
  assert.equal(file.dropped, 1);
});

test('candidates never returns a gone key from any source', () => {
  const f = cbase();
  const { file } = run(f, ['--term', 'import', '--term', 'export', '--term', 'bookshelf']);
  assert.ok(!keysOf(file).includes('PROJ-4'));
  assert.equal(file.gone, 1);
});

test('candidates never expands links of a gone row', () => {
  const f = cbase();
  let { file } = run(f, ['--term', 'import']);
  assert.deepEqual(file.candidates, []);
  assert.equal(file.gone, 1);
  ({ file } = run(f, ['--term', 'reading list', '--term', 'export', '--term', 'bookshelf']));
  for (const c of file.candidates) for (const s of c.sources) assert.match(s, /^(index|link|wiki:[a-z0-9-]+#[a-z0-9_-]+)$/);
});

test('candidates uses only topics approved inside the current agreement', () => {
  const f = cbase({ record: { projects: ['PROJ'] } });
  const o = out();
  const r = cand(f, ['--term', 'bookshelf', '--out', o]);
  assert.equal(r.status, 3);
  assert.equal(r.stdout, 'intake=stop reason=no-topic next=unverifiable — outside the current agreement\n');
  assert.ok(!fs.existsSync(o));
  topicFixture(f.d, { name: 'billing', keywords: ['bookshelf'], claims: [{ id: 'c1', cites: ['PROJ-3'] }] });
  const { file } = run(f, ['--term', 'bookshelf']);
  assert.deepEqual(file.topics.blocked, [{ name: 'reading-list', note: 'unverifiable — outside the current agreement' }]);
  assert.deepEqual(keysOf(file), ['PROJ-3']);
});

test('candidates caps the set and says so', () => {
  const f = cbase();
  const { r, file } = run(f, ['--term', 'reading', '--cap', '2']);
  assert.equal(file.candidates.length, 2);
  assert.equal(file.capped, true);
  assert.match(r.stdout, / capped=yes /);
});

test('candidates reports scope gaps and freshness', () => {
  const gaps = [
    { scope: 'jira/PROJ', kind: 'not swept', detail: 'since 2026-11-01' },
    { scope: 'jira/PROJ', kind: 'mystery', detail: 'SECRETWORD' },
    { scope: 'confluence/DOCS', kind: 'source unsupported', detail: 'not Confluence Cloud' },
    { scope: 'confluence/WIKI', kind: 'run incomplete', detail: 'http-500 page 0' },
  ];
  const f = cbase({ record: { spaces: ['DOCS', 'WIKI'] }, partition: { gaps, scopes: { 'jira/PROJ': { progress: { lower: null, after_key: 'PROJ-2' } } } } });
  const { r, o, file } = run(f, ['--term', 'export']);
  assert.deepEqual(file.scopes, {
    OPS: { watermark: '2026-12-01', swept_at: '2026-12-01', gaps: [] },
    PROJ: { watermark: '2026-12-01', swept_at: '2026-12-01', gaps: ['not swept', 'run incomplete'] },
  });
  assert.deepEqual(file.conf_scopes, { DOCS: { gaps: ['source unsupported'] }, WIKI: { gaps: ['run incomplete'] } });
  assert.ok(file.candidates.every((c) => KEY_RE_TEST.test(c.key)));
  assert.doesNotMatch(fs.readFileSync(o, 'utf8'), /SECRETWORD/);
  assert.match(r.stdout, / gaps=4\n$/);
});
const KEY_RE_TEST = /^[A-Z][A-Z0-9_]*-[0-9]+$/;

test('candidates refuses rows that disagree with the manifest', () => {
  const jsonl = (f, p) => path.join(f.home, HOST, PART, 'jira', `${p}.jsonl`);
  const manifest = (f) => path.join(f.home, HOST, PART, 'manifest.json');
  const editManifest = (f, fn) => { const m = JSON.parse(fs.readFileSync(manifest(f), 'utf8')); fn(m); fs.writeFileSync(manifest(f), JSON.stringify(m)); };
  const editRow = (f, key, fn) => {
    const P = key.split('-')[0];
    const rows = fs.readFileSync(jsonl(f, P), 'utf8').trim().split('\n').map((l) => JSON.parse(l));
    fn(rows.find((x) => x.key === key));
    fs.writeFileSync(jsonl(f, P), rows.map((x) => `${JSON.stringify(x)}\n`).join(''));
  };
  const variants = {
    'total off by one': (f) => editManifest(f, (m) => { m.scopes['jira/PROJ'].rows += 1; }),
    'live and gone swapped': (f) => editManifest(f, (m) => { m.scopes['jira/PROJ'].rows -= 1; m.scopes['jira/PROJ'].gone += 1; }),
    'foreign row': (f) => {
      fs.appendFileSync(jsonl(f, 'PROJ'), `${JSON.stringify(row('OTHER-9', { project: 'PROJ', id: '99999' }))}\n`);
      editManifest(f, (m) => { m.scopes['jira/PROJ'].rows += 1; });
    },
    'row without summary': (f) => editRow(f, 'PROJ-3', (x) => { delete x.summary; }),
    'labels a string': (f) => editRow(f, 'PROJ-3', (x) => { x.labels = 'ux'; }),
    'link key with text': (f) => editRow(f, 'PROJ-3', (x) => { x.links = [{ type: 'relates', dir: 'out', key: 'PROJ-1 SECRETWORD' }]; }),
    'truncated line': (f) => fs.appendFileSync(jsonl(f, 'PROJ'), '{"id":'),
    'missing file': (f) => fs.rmSync(jsonl(f, 'OPS')),
  };
  for (const [name, mutate] of Object.entries(variants)) {
    const f = cbase();
    mutate(f);
    const o = out();
    const r = cand(f, ['--term', 'export', '--out', o]);
    assert.equal(r.status, 3, `${name}: ${r.stdout}${r.stderr}`);
    assert.equal(r.stderr, `history-intake: ${INCONSISTENT}\n`, name);
    assert.ok(!fs.existsSync(o), name);
    assert.doesNotMatch(r.stdout + r.stderr, /SECRETWORD/, name);
  }
});

test('candidates stops when the manifest moves or a sync starts', () => {
  for (const race of ['lock', 'manifest']) {
    const f = cbase();
    write(f.d, RACE_HOOK, fs.readFileSync(path.join(FIX, 'race-hook.mjs'), 'utf8'));
    const o = out();
    const r = cand(f, ['--term', 'export', '--out', o], { RACE: race }, ['--import', `./${RACE_HOOK}`]);
    assert.equal(r.status, 3, `${race}: ${r.stdout}${r.stderr}`);
    if (race === 'lock') assert.equal(r.stdout, 'intake=stop reason=sync-running next=a sync is running — wait and rerun\n');
    else assert.equal(r.stderr, `history-intake: ${INCONSISTENT}\n`);
    assert.ok(!fs.existsSync(o), race);
  }
});

test('candidates refuses an out path inside the repository or the store', () => {
  const f = cbase();
  const linkDir = tmp('hintake-link-');
  fs.symlinkSync(f.d, path.join(linkDir, 'l'));
  for (const o of [path.join(f.d, 'o.json'), path.join(linkDir, 'l', 'o.json'), path.join(f.home, 'o.json')]) {
    const r = cand(f, ['--term', 'export', '--out', o]);
    assert.equal(r.status, 2, o);
    assert.match(r.stderr, /--out must be outside the repository/, o);
    assert.ok(!fs.existsSync(o), o);
  }
  const existing = out();
  fs.writeFileSync(existing, 'keep');
  const r = cand(f, ['--term', 'export', '--out', existing]);
  assert.equal(r.status, 2);
  assert.equal(fs.readFileSync(existing, 'utf8'), 'keep');
  const nested = path.join(tmp('hintake-out-'), 'a', 'b', 'o.json');
  assert.equal(cand(f, ['--term', 'export', '--out', nested]).status, 0);
  assert.ok(fs.existsSync(nested));
});

test('candidates prints counts only', () => {
  const f = cbase();
  const { r, o, file } = run(f, ['--term', 'reading list', '--term', 'export', '--term', 'bookshelf']);
  assert.match(r.stdout, /^candidates=[0-9]+ index=[0-9]+ wiki=[0-9]+ link=[0-9]+ dropped=[0-9]+ gone=[0-9]+ capped=(yes|no) gaps=[0-9]+\n$/);
  assert.equal(r.stderr, '');
  const text = fs.readFileSync(o, 'utf8');
  assert.doesNotMatch(text, /SECRETWORD/);
  const rest = JSON.stringify({ ...file, candidates: file.candidates.map(({ key, ...c }) => c) });
  assert.doesNotMatch(rest, /PROJ-|OPS-/);
  const fields = [];
  const walk = (v) => { if (v && typeof v === 'object') for (const [k, x] of Object.entries(v)) { fields.push(k); walk(x); } };
  walk(file);
  assert.ok(!fields.includes('summary') && !fields.includes('title'));
  assert.equal(fs.statSync(o).mode & 0o777, 0o600);
});

test('candidates passes the gate partition through', () => {
  const f = cbase();
  partition(f.home, { fp: PART2, rows: cRows() });
  const r = cand(f, ['--term', 'export', '--out', out()]);
  assert.equal(r.status, 3);
  assert.equal(r.stdout, `intake=stop reason=several-partitions next=pass --partition ${[PART, PART2].sort().join(' | ')}\n`);
  const { file } = run(f, ['--term', 'export', '--partition', PART]);
  assert.equal(file.partition, PART);
});

test('candidates stops when the gate would stop', () => {
  const f = cbase({ record: { access: false } });
  let r = cand(f, ['--term', 'export', '--out', out()]);
  assert.equal(r.status, 3);
  assert.equal(r.stdout, 'intake=stop reason=no-agreement next=record the client agreement (tracker-history.mjs consent)\n');
  const g = cbase({ record: { state: 'optional', count: 120, bound: 'exact' } });
  r = cand(g, ['--term', 'export', '--out', out()]);
  assert.equal(r.status, 2);
  assert.match(r.stderr, /not above the threshold — use the scoped live read/);
});

// ---------------------------------------------------------------------------------------------
// eval — the labelled set (fixtures/history-intake), figures written by hand from its design
// ---------------------------------------------------------------------------------------------

const fixJson = (name) => JSON.parse(fs.readFileSync(path.join(FIX, name), 'utf8'));
function evalFixture() {
  const d = repo();
  record(d, { projects: ['PROJ', 'OPS'] });
  const home = tmp('hintake-home-');
  const { projects } = fixJson('index.json');
  partition(home, { rows: [...projects.PROJ, ...projects.OPS] });
  topicFixture(d, fixJson('topic.json'));
  return { d, home };
}
function evalRun(f, casesFile) {
  const r = cli(f.d, ['eval', '--cases', casesFile, '--primary', 'PRIM'], { HISTORY_INDEX_HOME: f.home });
  assert.equal(r.status, 0, r.stderr + r.stdout);
  assert.equal(r.stderr, '');
  return JSON.parse(r.stdout);
}

test('eval finds every labelled duplicate in the union', () => {
  const f = evalFixture();
  const cases = fixJson('cases.json');
  const res = evalRun(f, path.join(FIX, 'cases.json'));
  const byId = new Map(res.cases.map((c) => [c.id, c]));
  for (const c of cases.cases) {
    assert.equal(byId.get(c.id).found_union, c.expected.length, c.id);
    assert.equal(byId.get(c.id).forbidden_found, 0, c.id);
  }
  assert.equal(res.total.recall, 1);
  const bitten = structuredClone(cases);
  bitten.cases.find((c) => c.id === 'gone').live = { PROJ: ['PROJ-8'] };
  const file = out('cases.json');
  fs.writeFileSync(file, JSON.stringify(bitten));
  const again = evalRun(f, file);
  assert.equal(again.cases.find((c) => c.id === 'gone').forbidden_found, 1);
});

test('eval equals the recorded figures', () => {
  const f = evalFixture();
  const cases = fixJson('cases.json');
  const res = evalRun(f, path.join(FIX, 'cases.json'));
  assert.deepEqual(res.cases.map((c) => c.id), cases.cases.map((c) => c.id));
  for (const c of cases.cases) {
    const { id, ...figures } = res.cases.find((x) => x.id === c.id);
    assert.deepEqual(figures, c.recorded, id);
  }
  assert.deepEqual(res.total, cases.total);
  const bad = out('bad.json');
  fs.writeFileSync(bad, JSON.stringify({ ...cases, cases: [{ ...cases.cases[0], id: 'Bad Id' }] }));
  const r = cli(f.d, ['eval', '--cases', bad, '--primary', 'PRIM'], { HISTORY_INDEX_HOME: f.home });
  assert.equal(r.status, 2);
});

test('eval figures equal the reference table', () => {
  const ref = fs.readFileSync(path.join(REPO, '.agents/reference/tracker-history.md'), 'utf8');
  const at = ref.indexOf('\n### Measured\n');
  assert.ok(at >= 0, 'tracker-history.md has no ### Measured section');
  const lines = ref.slice(at).split('\n').filter((l) => l.startsWith('| '));
  const cells = (l) => l.split('|').slice(1, -1).map((c) => c.trim());
  const [head, ...body] = lines.map(cells);
  const cols = ['offline', 'live', 'known', 'union', 'found_offline', 'found_union', 'recall', 'recall_offline', 'dropped',
    'search_pages', 'sweep_pages', 'tokens'];
  assert.deepEqual(head, ['case', ...cols]);
  const cases = fixJson('cases.json');
  const want = [...cases.cases.map((c) => [c.id, c.recorded]), ['total', cases.total]];
  const shown = (v) => (v === null ? 'n/a' : String(v));
  assert.deepEqual(body, want.map(([id, rec]) => [id, ...cols.map((k) => shown(rec[k]))]));
});
