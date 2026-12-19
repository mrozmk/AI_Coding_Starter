// Tests of the adopted-rows triage (#470): jira-triage.mjs on the fixtures/adoption-triage pilot — a
// published PAY-7 slice with saved mcp-atlassian 0.23.1 reads — and scratch copies of its project.
// Every case spawns the real CLI; changed reads are built here from the saved ones (readOf runs the
// real jira-search-read.mjs page). Expected values are literals from the fixture and the spec.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { splitCells as cells } from '../backlog-check.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const LIB = path.resolve(HERE, '..');
const FIX = path.join(HERE, 'fixtures', 'adoption-triage');
const R = (rel) => path.join(FIX, rel);
const BASELINE = '.agents/backlog/adoption-reviewed.json';
const RECEIPT = '.agents/backlog/adoption/PAY-7.md';
const NOW = '2026-12-16T12:00:00Z';
const LATER = '2026-12-17T12:00:00Z';

const run = (...args) => spawnSync(process.execPath, ['jira-triage.mjs', ...args], { cwd: LIB, encoding: 'utf8' });
const both = (r) => r.stdout + r.stderr;
const scratch = () => fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'jira-triage-')));
function copy() {
  const dir = scratch();
  fs.cpSync(R('repo'), dir, { recursive: true });
  return dir;
}
const read = (file) => fs.readFileSync(file, 'utf8');
const readJson = (file) => JSON.parse(read(file));
const at = (dir, rel) => path.join(dir, rel);
const edit = (dir, rel, fn) => fs.writeFileSync(at(dir, rel), fn(read(at(dir, rel))));
const setOwner = (dir, owner) => fs.writeFileSync(at(dir, '.claude/project-profile.json'), JSON.stringify({ workflow: { backlog_source: owner } }));
const baseline = (dir) => readJson(at(dir, BASELINE));
const dropBaseline = (dir) => fs.rmSync(at(dir, BASELINE));
const sha12 = (lines) => crypto.createHash('sha256').update(lines.join('\n')).digest('hex').slice(0, 12);

/** A saved page of `issues` and its read state, made by the real jira-search-read.mjs page. */
function readOf(issues) {
  const dir = scratch();
  const page = path.join(dir, 'page.json');
  const state = path.join(dir, 'state.json');
  fs.writeFileSync(page, JSON.stringify({ total: issues.length, start_at: 0, max_results: 50, issues }));
  const r = spawnSync(process.execPath, ['jira-search-read.mjs', 'page', '--state', state, '--page', page], { cwd: LIB, encoding: 'utf8' });
  assert.match(r.stdout, /^done /, both(r));
  return { state, pages: [page] };
}
/** A token-paged read of `first` then `second` pages (a partial overlap is accepted by the reader). */
function pagedOf(first, second) {
  const dir = scratch();
  const state = path.join(dir, 'state.json');
  const p1 = path.join(dir, 'p1.json');
  const p2 = path.join(dir, 'p2.json');
  fs.writeFileSync(p1, JSON.stringify({ issues: first, next_page_token: 't1' }));
  fs.writeFileSync(p2, JSON.stringify({ issues: second }));
  for (const p of [p1, p2]) spawnSync(process.execPath, ['jira-search-read.mjs', 'page', '--state', state, '--page', p], { cwd: LIB, encoding: 'utf8' });
  assert.equal(readJson(state).final.status, 'complete');
  return { state, pages: [p1, p2] };
}
const writeJson = (obj) => { const p = path.join(scratch(), 'x.json'); fs.writeFileSync(p, JSON.stringify(obj)); return p; };

/** Every saved issue by key (fresh clones). */
function issues() {
  const all = ['reads/batch-1.json', 'reads/batch-ops.json', 'reads/children-1.json'].flatMap((f) => readJson(R(f)).issues);
  const map = {};
  for (const i of all) map[i.key] = structuredClone(i);
  return map;
}
const BATCH = ['PAY-7', 'PAY-8', 'PAY-10', 'PAY-11', 'PAY-15'];
const CHILDREN = ['PAY-8', 'PAY-9', 'PAY-10', 'PAY-11', 'PAY-12', 'PAY-15', 'PAY-16', 'PAY-20', 'PAY-21', 'PAY-22'];
const without = (k) => CHILDREN.filter((c) => c !== k);
const ST = {
  todo: { name: 'To Do', category: 'To Do', color: 'blue-gray' },
  prog: { name: 'In Progress', category: 'In Progress', color: 'yellow' },
  done: { name: 'Done', category: 'Done', color: 'green' },
};
const blockedBy = (linkId, key, id, status = ST.todo) => ({
  id: linkId, type: { name: 'Blocks', inward: 'is blocked by', outward: 'blocks' }, inward_issue: { id, key, fields: { summary: key, status } },
});
const setCriteria = (i, a, b) => { i.description = i.description.replace(/## Acceptance Criteria[\s\S]*$/, `## Acceptance Criteria\n- ${a}\n- ${b}`); };

/**
 * The triage call Flow K makes: `I` the issues by key (edited by the case), `batch` the PAY batch keys,
 * `ops` the OPS batch (false = not read), `issue` direct reads, `missing`, `slices` { EPIC: keys | null }.
 */
function triageArgs(dir, o = {}) {
  const I = o.I ?? issues();
  const args = ['triage', '--root', dir, '--types', `PAY=${R('reads/types.json')}`, '--now', o.now ?? NOW, '--out', o.out ?? at(dir, `.agents/jira/triage/${(o.now ?? NOW).replace(/:/g, '')}.md`)];
  const group = (flag, r, name) => { args.push(`--${flag}`, name ? `${name}=${r.state}` : r.state); for (const p of r.pages) args.push('--page', p); };
  const batch = o.batch ?? BATCH;
  if (batch.length) group('batch', o.batchRead ?? readOf(batch.map((k) => I[k])));
  if (o.ops !== false) group('batch', readOf((o.opsKeys ?? ['OPS-4']).map((k) => I[k])));
  for (const [k, v] of Object.entries(o.issue ?? {})) args.push('--issue', `${k}=${writeJson(v)}`);
  for (const [k, v] of Object.entries(o.missing ?? {})) args.push('--missing', `${k}=${v}`);
  for (const [epic, keys] of Object.entries(o.slices ?? { 'PAY-7': CHILDREN })) {
    if (keys === null) args.push('--slice', epic);
    else group('slice', o.sliceRead?.[epic] ?? readOf(keys.map((k) => I[k])), epic);
  }
  for (const [epic, r] of Object.entries(o.rank ?? {})) group('rank', r, epic);
  for (const [epic, why] of Object.entries(o.rankUnavailable ?? {})) args.push('--rank-unavailable', `${epic}=${why}`);
  if (o.baselineSha) args.push('--baseline-sha', o.baselineSha);
  return args;
}
/** Triage → `{ r, report, text, payload, summary }`; asserts exit 0 unless `o.fail`. */
function triage(dir, o = {}) {
  const r = run(...triageArgs(dir, o));
  if (o.fail) return { r };
  assert.equal(r.status, 0, both(r));
  const summary = JSON.parse(r.stdout);
  const text = read(summary.report);
  return { r, report: summary.report, text, payload: payloadOf(text), summary };
}
const payloadOf = (text) => JSON.parse(/```triage-observations\n([\s\S]*?)\n```/.exec(text)[1]);
const record = (dir, report) => run('accept', '--root', dir, '--report', report, '--record');
const close = (dir, report, id, { by = 'Dev Lead', ref = 'ack: no impact', now = LATER } = {}) => run('accept', '--root', dir, '--report', report, '--decision', id, '--by', by, '--ref', ref, '--now', now);
const ok = (r) => { assert.equal(r.status, 0, both(r)); return r; };
/** The body of section `## name` (up to the next `## ` or the payload fence). */
function section(text, name) {
  const start = text.indexOf(`\n## ${name}\n`);
  assert.notEqual(start, -1, `## ${name} in\n${text}`);
  const rest = text.slice(start + name.length + 5);
  const end = rest.search(/\n## |\n```triage-observations/);
  return end === -1 ? rest : rest.slice(0, end);
}
/** `## Decisions` rows by Id: { column: cell }. */
function decisions(text) {
  const body = section(text, 'Decisions').split('\n').filter((l) => l.startsWith('|'));
  if (!body.length) return new Map();
  const head = cells(body[0]);
  return new Map(body.slice(2).map((l) => { const c = cells(l); return [c[0], Object.fromEntries(head.map((h, j) => [h, c[j]]))]; }));
}
const occurrences = (dir, id) => baseline(dir).decisions.filter((d) => d.id === id);

// ---------------------------------------------------------------------------------------------
// keys · seeded
// ---------------------------------------------------------------------------------------------

test('keys lists bound and watched keys in batches', () => {
  const dir = copy();
  const k = JSON.parse(ok(run('keys', '--json', '--root', dir)).stdout);
  const pay = k.projects.PAY.batches.flat();
  for (const key of ['PAY-7', 'PAY-8', 'PAY-10', 'PAY-11', 'PAY-15']) assert.ok(pay.includes(key), key);
  assert.ok(!pay.includes('PAY-20'), 'PAY-20 is our own send, not a bound key');
  assert.deepEqual(k.projects.OPS.batches, [['OPS-4']]);
  assert.deepEqual(k.slices.map((s) => ({ key: s.key, epicField: s.epicField })), [{ key: 'PAY-7', epicField: 'parent' }]);
  assert.equal(k.ids['PAY-8'], '10008');
  assert.match(k.baseline_sha, /^[0-9a-f]{64}$/);
  const extra = Array.from({ length: 47 }, (_, n) => `| PAY-${100 + n} | ${20100 + n} | E1-3 | D-2 |`).join('\n');
  edit(dir, RECEIPT, (t) => `${t}${extra}\n`);
  const big = JSON.parse(ok(run('keys', '--json', '--root', dir)).stdout);
  assert.equal(big.projects.PAY.batches.length, 2);
  assert.equal(big.projects.PAY.batches[0].length, 50);
});

test('seeded refuses a slice with an unseeded binding', () => {
  const dir = copy();
  ok(run('seeded', '--slice', 'PAY-7', '--root', dir));
  const b = baseline(dir);
  delete b.keys['10010'];
  fs.writeFileSync(at(dir, BASELINE), JSON.stringify(b));
  const r = run('seeded', '--slice', 'PAY-7', '--root', dir);
  assert.equal(r.status, 1, both(r));
  assert.match(r.stderr, /run \/jira triage PAY-7 first: a restage rewrites ## Edges/);
  const missing = run('seeded', '--slice', 'PAY-99', '--root', dir);
  assert.equal(missing.status, 1);
  assert.match(missing.stderr, /no receipt for PAY-99/);
});

// ---------------------------------------------------------------------------------------------
// triage — signals
// ---------------------------------------------------------------------------------------------

test('triage raises criteria on a WIP task and keeps raised_at across reruns', () => {
  const dir = copy();
  const I = issues();
  setCriteria(I['PAY-8'], 'A declined checkout can be retried twice.', 'A retried checkout keeps the cart.');
  const t1 = triage(dir, { I });
  const row = decisions(t1.text).get('10008:criteria');
  assert.ok(row, t1.text);
  assert.equal(row['In progress'], 'yes');
  assert.equal(row.Was, 'e444c43aa547');
  assert.equal(row.Now, sha12(['A declined checkout can be retried twice.', 'A retried checkout keeps the cart.']));
  assert.deepEqual(t1.summary.decisions, ['10008:criteria']);
  ok(record(dir, t1.report));
  const t2 = triage(dir, { I, now: LATER });
  assert.ok(decisions(t2.text).get('10008:criteria'));
  ok(record(dir, t2.report));
  const occ = occurrences(dir, '10008:criteria');
  assert.equal(occ.length, 1);
  assert.equal(occ[0].occurrence, 1);
  assert.equal(occ[0].raised_at, NOW);
  assert.equal(occ[0].last_read_at, LATER);
  // Same reads and baseline → byte-identical report.
  const a = triage(dir, { I, now: LATER, out: path.join(scratch(), 'a.md') });
  const b = triage(dir, { I, now: LATER, out: path.join(scratch(), 'b.md') });
  assert.equal(a.text, b.text);
});

test('acknowledged criteria are suppressed until they change again', () => {
  const dir = copy();
  const I = issues();
  setCriteria(I['PAY-8'], 'A declined checkout can be retried twice.', 'A retried checkout keeps the cart.');
  const t1 = triage(dir, { I });
  ok(record(dir, t1.report));
  ok(close(dir, t1.report, '10008:criteria'));
  // The spec still names e444c43aa547: acknowledged against the older spec sha, so not asked again.
  const t2 = triage(dir, { I, now: LATER });
  assert.equal(decisions(t2.text).has('10008:criteria'), false, t2.text);
  ok(record(dir, t2.report));
  setCriteria(I['PAY-8'], 'A declined checkout can be retried three times.', 'A retried checkout keeps the cart.');
  const t3 = triage(dir, { I, now: '2026-12-18T12:00:00Z' });
  assert.ok(decisions(t3.text).has('10008:criteria'));
  ok(record(dir, t3.report));
  assert.deepEqual(occurrences(dir, '10008:criteria').map((o) => o.occurrence), [1, 2]);
});

test('triage reports a reopened dependency from the baseline and from a receipt edge', () => {
  const dir = copy();
  const I = issues();
  I['PAY-11'].status = ST.prog;
  assert.ok(decisions(triage(dir, { I }).text).has('10008:reopened-dependency:PAY-11'));
  const first = copy();
  dropBaseline(first);
  const t = triage(first, { I });
  assert.equal(t.payload.baseline_sha, 'none');
  assert.ok(decisions(t.text).has('10008:reopened-dependency:PAY-11'), t.text);
  const J = issues();
  J['PAY-15'].status = ST.todo;
  delete J['PAY-15'].resolution;
  assert.ok(decisions(triage(copy(), { I: J }).text).has('10010:reopened-dependency:PAY-15'));
  const fresh = copy();
  dropBaseline(fresh);
  assert.ok(decisions(triage(fresh, { I: J }).text).has('10010:reopened-dependency:PAY-15'));
});

test('reopened dependency survives a status refresh of the local cache', () => {
  const dir = copy();
  edit(dir, '.agents/backlog.md', (t) => t.replace('| MUST | — | — | DONE | PAY-15 |', '| MUST | — | — | WIP | PAY-15 |'));
  assert.match(read(at(dir, '.agents/backlog.md')), /\| WIP \| PAY-15 \|/);
  const I = issues();
  I['PAY-15'].status = ST.prog;
  delete I['PAY-15'].resolution;
  assert.ok(decisions(triage(dir, { I }).text).has('10010:reopened-dependency:PAY-15'));
});

test('closed is raised from the baseline even after a status refresh', () => {
  const dir = copy();
  edit(dir, '.agents/backlog.md', (t) => t.replace('| MUST | — | — | TODO | PAY-10 |', '| MUST | — | — | DONE | PAY-10 |'));
  const I = issues();
  I['PAY-10'].status = ST.done;
  I['PAY-10'].resolution = { name: "Won't Do" };
  const row = decisions(triage(dir, { I }).text).get('10010:closed');
  assert.ok(row);
  assert.match(row.Now, /Won't Do/);
});

test('prose change is a refresh with no decision', () => {
  const dir = copy();
  const I = issues();
  I['PAY-8'].description = I['PAY-8'].description.replace('A shopper whose card was declined can try again.', 'A shopper whose card was declined may try again.');
  const t = triage(dir, { I });
  assert.equal(decisions(t.text).size, 0, t.text);
  assert.match(section(t.text, 'Refresh'), /PAY-8 prose/);
  const before = baseline(dir).keys['10008'].prose_sha;
  ok(record(dir, t.report));
  const after = baseline(dir).keys['10008'].prose_sha;
  assert.notEqual(after, before);
  assert.equal(after, t.payload.keys['10008'].prose_sha);
});

test('parent new prerequisite moved identity unreadable each raise a decision', () => {
  const p = issues();
  p['PAY-10'].parent = { id: '10099', key: 'PAY-99' };
  assert.ok(decisions(triage(copy(), { I: p, slices: { 'PAY-7': without('PAY-10') } }).text).has('10010:parent'));
  const foreign = triage(copy(), { I: p, fail: true }).r;
  assert.equal(foreign.status, 1);
  assert.match(foreign.stderr, /incomplete read — nothing triaged \(slice PAY-7 children read holds PAY-10 under PAY-99\)/);

  const n = issues();
  n['PAY-10'].issuelinks.push(blockedBy('20090', 'OPS-9', '30009'));
  const row = decisions(triage(copy(), { I: n }).text).get('10010:new-prerequisite:OPS-9');
  assert.ok(row);
  assert.match(row.Routes, /outside-add/);
  assert.match(row.Routes, /Needed by E1-4/);

  const m = issues();
  const moved = { ...m['PAY-15'], key: 'PAY-30' };
  const tm = triage(copy(), { I: m, batch: BATCH.filter((k) => k !== 'PAY-15'), issue: { 'PAY-15': moved } });
  assert.equal(decisions(tm.text).get('10015:moved').Now, 'PAY-30');

  const dir = copy();
  const i = issues();
  i['PAY-15'].id = '99999';
  const ti = triage(dir, { I: i });
  assert.equal(decisions(ti.text).get('10015:identity').Now, '99999');
  const kept = baseline(dir).keys['10015'];
  ok(record(dir, ti.report));
  assert.deepEqual(baseline(dir).keys['10015'], kept);

  const tu = triage(copy(), { batch: BATCH.filter((k) => k !== 'PAY-15'), missing: { 'PAY-15': 'not found' } });
  assert.ok(decisions(tu.text).has('10015:unreadable'));
  assert.ok(!/deleted/i.test(tu.text), tu.text);
});

test('a key rejected by JQL is read directly and its batch still triaged', () => {
  const I = issues();
  setCriteria(I['PAY-10'], 'The retry count is shown after every decline.', 'No retry is offered after the limit.');
  I['PAY-8'].description = I['PAY-8'].description.replace('can try again', 'may try again');
  const t = triage(copy(), { I, batch: BATCH.filter((k) => k !== 'PAY-10'), issue: { 'PAY-10': I['PAY-10'] } });
  assert.ok(decisions(t.text).has('10010:criteria'));
  assert.match(section(t.text, 'Refresh'), /PAY-8 prose/);
});

test('every watched key must be read', () => {
  const dir = copy();
  const r = triage(dir, { ops: false, fail: true }).r;
  assert.equal(r.status, 1, both(r));
  assert.match(r.stderr, /OPS-4 not read/);
  const I = issues();
  triage(dir, { ops: false, issue: { 'OPS-4': I['OPS-4'] } });
  const dep = () => baseline(dir).deps.find((d) => d.dependent === 'PAY-8' && d.target === 'OPS-4');
  const before = dep();
  const t = triage(dir, { ops: false, missing: { 'OPS-4': 'no permission' } });
  assert.match(t.text, /OPS-4 unreadable — dependency not observed/);
  ok(record(dir, t.report));
  assert.deepEqual(dep(), before);
});

test('two blockers on one task are separate decisions', () => {
  const dir = copy();
  const I = issues();
  I['PAY-10'].issuelinks.push(blockedBy('20090', 'OPS-9', '30009'), blockedBy('20091', 'PAY-12', '10012'));
  const t1 = triage(dir, { I });
  const ds = decisions(t1.text);
  assert.match(ds.get('10010:new-prerequisite:OPS-9').Routes, /outside-add/);
  assert.match(ds.get('10010:new-prerequisite:PAY-12').Routes, /outside-add/);
  ok(record(dir, t1.report));
  I['PAY-10'].issuelinks = I['PAY-10'].issuelinks.filter((l) => l.id !== '20090');
  const t2 = triage(dir, { I, now: LATER });
  assert.equal(decisions(t2.text).get('10010:new-prerequisite:OPS-9').Now, 'no longer observed');
  ok(record(dir, t2.report));
  const ops9 = occurrences(dir, '10010:new-prerequisite:OPS-9');
  assert.equal(ops9.length, 1);
  assert.equal(ops9[0].closed_at, null);
  assert.equal(ops9[0].last_report, path.relative(dir, t2.report));
});

test('an epic-link slice uses membership not parent', () => {
  const dir = copy();
  edit(dir, RECEIPT, (t) => t.replace('**Epic field:** parent', '**Epic field:** epic-link'));
  const I = issues();
  for (const i of Object.values(I)) delete i.parent;
  const t = triage(dir, { I });
  assert.equal(decisions(t.text).has('10010:parent'), false, t.text);
  const t2 = triage(dir, { I, slices: { 'PAY-7': CHILDREN.filter((k) => k !== 'PAY-10') } });
  assert.ok(decisions(t2.text).has('10010:parent'), t2.text);
});

test('dependency signals follow blocking edges only', () => {
  const dir = copy();
  const I = issues();
  I['PAY-8'].issuelinks.push({ id: '20095', type: { name: 'Relates', inward: 'relates to', outward: 'relates to' }, outward_issue: { id: '10012', key: 'PAY-12', fields: { summary: 'x', status: ST.done } } });
  I['PAY-12'].status = ST.done;
  ok(record(dir, triage(dir, { I, batch: [...BATCH, 'PAY-12'] }).report));
  I['PAY-12'].status = ST.prog;
  const t = triage(dir, { I, batch: [...BATCH, 'PAY-12'], now: LATER });
  assert.equal([...decisions(t.text).keys()].some((id) => id.includes('reopened')), false, t.text);

  const nd = copy();
  dropBaseline(nd);
  edit(nd, RECEIPT, (x) => x.replace('resolution: resolved — Done', 'resolution: not a dependency'));
  const J = issues();
  J['PAY-11'].status = ST.prog;
  assert.equal([...decisions(triage(nd, { I: J }).text).keys()].some((id) => id.includes('reopened')), false);

  const ns = copy();
  const K = issues();
  delete K['PAY-11'].status;
  const before = baseline(ns).deps.find((d) => d.target === 'PAY-11');
  const tn = triage(ns, { I: K });
  assert.equal(decisions(tn.text).size, 0, tn.text);
  assert.match(tn.text, /PAY-11 status unavailable/);
  ok(record(ns, tn.report));
  assert.deepEqual(baseline(ns).deps.find((d) => d.target === 'PAY-11'), before);
});

test('a dependency answer with another id is not classified', () => {
  const I = issues();
  I['PAY-11'].id = '99999';
  I['PAY-11'].status = ST.todo;
  const t = triage(copy(), { I });
  assert.equal(decisions(t.text).has('10008:reopened-dependency:PAY-11'), false, t.text);
  assert.match(t.text, /PAY-11 identity mismatch — dependency not observed/);
  const J = issues();
  J['PAY-15'].id = '99999';
  J['PAY-15'].status = ST.todo;
  const t2 = triage(copy(), { I: J });
  assert.equal(decisions(t2.text).has('10010:reopened-dependency:PAY-15'), false, t2.text);
  assert.ok(decisions(t2.text).has('10015:identity'));
});

test('a recurrence after recovery is raised again', () => {
  const dir = copy();
  const I = issues();
  const step = (now) => { const t = triage(dir, { I, now }); ok(record(dir, t.report)); return t; };
  I['PAY-10'].status = ST.done;
  I['PAY-10'].resolution = { name: "Won't Do" };
  const t1 = step('2026-12-16T10:00:00Z');
  assert.ok(decisions(t1.text).has('10010:closed'));
  ok(close(dir, t1.report, '10010:closed', { now: '2026-12-16T11:00:00Z' }));
  I['PAY-10'].status = ST.todo;
  delete I['PAY-10'].resolution;
  assert.equal(decisions(step('2026-12-16T12:00:00Z').text).size, 0);
  I['PAY-10'].status = ST.done;
  I['PAY-10'].resolution = { name: "Won't Do" };
  assert.ok(decisions(step('2026-12-16T13:00:00Z').text).has('10010:closed'));
  assert.deepEqual(occurrences(dir, '10010:closed').map((o) => o.occurrence), [1, 2]);

  const d = copy();
  const J = issues();
  const stepD = (now) => { const t = triage(d, { I: J, now }); ok(record(d, t.report)); return t; };
  J['PAY-11'].status = ST.prog;
  const r1 = stepD('2026-12-16T10:00:00Z');
  ok(close(d, r1.report, '10008:reopened-dependency:PAY-11', { now: '2026-12-16T11:00:00Z' }));
  J['PAY-11'].status = ST.done;
  assert.equal(decisions(stepD('2026-12-16T12:00:00Z').text).size, 0);
  J['PAY-11'].status = ST.prog;
  assert.ok(decisions(stepD('2026-12-16T13:00:00Z').text).has('10008:reopened-dependency:PAY-11'));
  assert.deepEqual(occurrences(d, '10008:reopened-dependency:PAY-11').map((o) => o.occurrence), [1, 2]);
});

test('the newest approved spec gives the source sha', () => {
  const dir = copy();
  dropBaseline(dir);
  const A = ['A declined checkout can be retried twice.', 'A retried checkout keeps the cart.'];
  const spec = (status, sha) => `# Design\n\n**Status:** ${status}\n\n## Acceptance Criteria\n\nSource: PAY-8 rev 2026-12-05 10:00:00 UTC · criteria sha ${sha} — client-owned (.agents/backlog/adoption.md)\n\n- x\n`;
  fs.writeFileSync(at(dir, '.agents/specs/2026-12-12-checkout-retries-v2.md'), spec('Approved', sha12(A)));
  fs.writeFileSync(at(dir, '.agents/specs/2026-12-14-checkout-retries-v3.md'), spec('Draft', 'cccccccccccc'));
  edit(dir, '.agents/backlog.md', (t) => t.replace('| .agents/specs/2026-12-10-checkout-retries.md |', '| .agents/specs/2026-12-12-checkout-retries-v2.md, .agents/specs/2026-12-10-checkout-retries.md, .agents/specs/2026-12-14-checkout-retries-v3.md |'));
  const I = issues();
  setCriteria(I['PAY-8'], ...A);
  assert.equal(decisions(triage(dir, { I }).text).has('10008:criteria'), false);
  assert.ok(decisions(triage(dir, { I: issues() }).text).has('10008:criteria'));
});

test('a protected task gets the protected route', () => {
  const I = issues();
  I['PAY-10'].status = ST.prog;
  I['PAY-15'].status = ST.todo;
  delete I['PAY-15'].resolution;
  I['PAY-8'].issuelinks.push(blockedBy('20096', 'PAY-15', '10015', ST.todo));
  const ds = decisions(triage(copy(), { I }).text);
  assert.match(ds.get('10010:reopened-dependency:PAY-15').Routes, /protected: decide at its Phase 3/);
  assert.match(ds.get('10008:new-prerequisite:PAY-15').Routes, /protected: decide at its Phase 3/);
  for (const order of [['PAY-8', 'PAY-10'], ['PAY-10', 'PAY-8']]) {
    const dir = copy();
    dropBaseline(dir);
    const line = { 'PAY-8': 'Source: PAY-8 rev 2026-12-01 10:00:00 UTC · criteria sha e444c43aa547 — client-owned (.agents/backlog/adoption.md)', 'PAY-10': 'Source: PAY-10 rev 2026-12-01 10:00:00 UTC · criteria sha 000000000000 — client-owned (.agents/backlog/adoption.md)' };
    fs.writeFileSync(at(dir, '.agents/specs/2026-12-11-retries-shared.md'), `# Design\n\n**Status:** Approved\n\n## Acceptance Criteria\n\n${order.map((k) => line[k]).join('\n\n')}\n\n- x\n`);
    edit(dir, '.agents/backlog.md', (t) => t.replace('| .agents/specs/2026-12-10-checkout-retries.md |', '| .agents/specs/2026-12-11-retries-shared.md |').replace('| MUST | — | — | TODO | PAY-10 | — |', '| MUST | — | — | TODO | PAY-10 | .agents/specs/2026-12-11-retries-shared.md |'));
    const ds2 = decisions(triage(dir).text);
    assert.equal(ds2.has('10008:criteria'), false, order.join());
    assert.ok(ds2.has('10010:criteria'), order.join());
  }
});

test('receipt-less rows and moved epics', () => {
  const dir = copy();
  edit(dir, '.agents/backlog.md', (t) => t.replace('| MUST | — | R-1 | TODO | — | — |', '| MUST | — | R-1 | TODO | PAY-5 | — |'));
  edit(dir, '.agents/backlog/adoption.md', (t) => `${t}| E1-1 | PAY-5 | 2026-12-10 |\n`);
  const I = issues();
  I['PAY-5'] = { ...structuredClone(I['PAY-10']), id: '10005', key: 'PAY-5', summary: 'Pay by card' };
  const batch = ['PAY-5', ...BATCH];
  const t1 = triage(dir, { I, batch });
  assert.match(section(t1.text, 'First read'), /PAY-5/);
  assert.equal(section(t1.text, 'Intake').includes('PAY-5'), false);
  ok(record(dir, t1.report));
  assert.equal(baseline(dir).keys['10005'].key, 'PAY-5');
  setCriteria(I['PAY-5'], 'A card payment succeeds.', 'A declined card shows why.');
  assert.ok(decisions(triage(dir, { I, batch, now: LATER }).text).has('10005:criteria'));

  const m = copy();
  const J = issues();
  const tm = triage(m, { I: J, batch: BATCH.filter((k) => k !== 'PAY-7'), issue: { 'PAY-7': { ...J['PAY-7'], key: 'PAY-70' } } });
  assert.equal(decisions(tm.text).get('10007:moved').Now, 'PAY-70');
  assert.match(section(tm.text, 'Intake'), /unavailable — Epic moved to PAY-70/);

  const s = copy();
  const k = JSON.parse(ok(run('keys', '--json', '--root', s)).stdout);
  const p = issues();
  p['PAY-8'].description = `${p['PAY-8'].description}\n`.replace('can try again', 'may try again');
  ok(record(s, triage(s, { I: p }).report));
  const stale = triage(s, { baselineSha: k.baseline_sha, fail: true }).r;
  assert.equal(stale.status, 1, both(stale));
  assert.match(stale.stderr, /baseline changed since keys/);
});

test('adopted rows without a receipt are triaged with no slice read', () => {
  const dir = copy();
  fs.rmSync(at(dir, RECEIPT));
  dropBaseline(dir);
  const k = JSON.parse(ok(run('keys', '--json', '--root', dir)).stdout);
  assert.deepEqual(k.slices, []);
  assert.deepEqual(k.projects.PAY.batches.flat().sort(), ['PAY-10', 'PAY-15', 'PAY-8']);
  const t = triage(dir, { batch: ['PAY-8', 'PAY-10', 'PAY-15'], ops: false, slices: {} });
  assert.match(section(t.text, 'First read'), /PAY-8 \(10008, E1-3\) — id from this read/);
  assert.match(section(t.text, 'Intake'), /^none/);
  ok(record(dir, t.report));
  assert.deepEqual(Object.keys(baseline(dir).keys).sort(), ['10008', '10010', '10015']);
});

test('a moved receipt-less row keeps its identity check after the ack', () => {
  const dir = copy();
  edit(dir, '.agents/backlog.md', (t) => t.replace('| MUST | — | R-1 | TODO | — | — |', '| MUST | — | R-1 | TODO | PAY-5 | — |'));
  edit(dir, '.agents/backlog/adoption.md', (t) => `${t}| E1-1 | PAY-5 | 2026-12-10 |\n`);
  const I = issues();
  I['PAY-5'] = { ...structuredClone(I['PAY-10']), id: '10005', key: 'PAY-5', summary: 'Pay by card' };
  ok(record(dir, triage(dir, { I, batch: ['PAY-5', ...BATCH] }).report));
  const t = triage(dir, { I, batch: BATCH, issue: { 'PAY-5': { ...I['PAY-5'], key: 'PAY-50' } }, now: LATER });
  assert.equal(decisions(t.text).get('10005:moved').Now, 'PAY-50');
  ok(record(dir, t.report));
  ok(close(dir, t.report, '10005:moved', { ref: 'ack: moved' }));
  assert.equal(baseline(dir).keys['10005'].key, 'PAY-5');
  const other = triage(dir, { I, batch: BATCH, issue: { 'PAY-5': { ...I['PAY-5'], key: 'PAY-50', id: '99999' } }, now: '2026-12-18T12:00:00Z' });
  assert.ok(decisions(other.text).has('10005:identity'));
});

test('unreadable criteria keep the reviewed criteria sha', () => {
  const dir = copy();
  const before = baseline(dir).keys['10010'].criteria_sha;
  assert.match(before, /^[0-9a-f]{12}$/);
  const I = issues();
  I['PAY-10'].description = I['PAY-10'].description.replace(/## Acceptance Criteria[\s\S]*$/, 'No criteria here.');
  const t = triage(dir, { I });
  assert.ok(decisions(t.text).has('10010:criteria-unreadable'));
  ok(record(dir, t.report));
  assert.equal(baseline(dir).keys['10010'].criteria_sha, before);
  const again = triage(dir, { now: LATER });
  assert.equal(decisions(again.text).has('10010:criteria'), false);
});

test('an open closed decision is not reverted by a read without a status', () => {
  const dir = copy();
  const I = issues();
  I['PAY-10'].status = ST.done;
  I['PAY-10'].resolution = { name: "Won't Do" };
  const t1 = triage(dir, { I });
  assert.ok(decisions(t1.text).has('10010:closed'));
  ok(record(dir, t1.report));
  const J = issues();
  J['PAY-10'] = structuredClone(I['PAY-10']);
  delete J['PAY-10'].status;
  const t2 = triage(dir, { I: J, now: LATER });
  assert.match(decisions(t2.text).get('10010:closed').Now, /Won't Do/);
  ok(record(dir, t2.report));
  ok(close(dir, t2.report, '10010:closed', { ref: 'ack' }));
  assert.equal(baseline(dir).keys['10010'].status_done, false);
});

test('a first-read reopened dependency survives a status refresh after its record', () => {
  const dir = copy();
  dropBaseline(dir);
  const J = issues();
  J['PAY-15'].status = ST.todo;
  delete J['PAY-15'].resolution;
  const t1 = triage(dir, { I: J });
  assert.ok(decisions(t1.text).has('10010:reopened-dependency:PAY-15'), t1.text);
  ok(record(dir, t1.report));
  edit(dir, '.agents/backlog.md', (t) => t.replace('| MUST | — | — | DONE | PAY-15 |', '| MUST | — | — | WIP | PAY-15 |'));
  const t2 = triage(dir, { I: J, now: LATER });
  const row = decisions(t2.text).get('10010:reopened-dependency:PAY-15');
  assert.ok(row, t2.text);
  assert.equal(row.Now, 'To Do');
});

test('a status first seen after an unavailable one raises closed', () => {
  const dir = copy();
  dropBaseline(dir);
  const I = issues();
  I['PAY-10'].status = { name: 'Parked', category: '', color: '' };
  ok(record(dir, triage(dir, { I }).report));
  assert.equal(baseline(dir).keys['10010'].status_done, null);
  I['PAY-10'].status = ST.done;
  I['PAY-10'].resolution = { name: "Won't Do" };
  const row = decisions(triage(dir, { I, now: LATER }).text).get('10010:closed');
  assert.ok(row);
  assert.match(row.Now, /Won't Do/);
});

test('an accepted outside blocker is watched as a dependency', () => {
  const dir = copy();
  const I = issues();
  I['PAY-10'].issuelinks.push(blockedBy('20090', 'OPS-9', '30009', ST.done));
  const t1 = triage(dir, { I });
  ok(record(dir, t1.report));
  ok(close(dir, t1.report, '10010:new-prerequisite:OPS-9', { ref: 'D-9' }));
  const ops9 = (status) => ({ ...structuredClone(I['OPS-4']), id: '30009', key: 'OPS-9', status });
  const t2 = triage(dir, { I, now: LATER, issue: { 'OPS-9': ops9(ST.done) } });
  ok(record(dir, t2.report));
  assert.equal(baseline(dir).deps.find((d) => d.dependent === 'PAY-10' && d.target === 'OPS-9')?.status_done, true);
  const t3 = triage(dir, { I, now: '2026-12-18T12:00:00Z', issue: { 'OPS-9': ops9(ST.prog) } });
  assert.ok(decisions(t3.text).has('10010:reopened-dependency:OPS-9'), t3.text);
});

test('an unreadable criteria read does not reopen an acknowledged criteria change', () => {
  const dir = copy();
  const I = issues();
  setCriteria(I['PAY-8'], 'A declined checkout can be retried twice.', 'A retried checkout keeps the cart.');
  const t1 = triage(dir, { I });
  ok(record(dir, t1.report));
  ok(close(dir, t1.report, '10008:criteria'));
  const U = structuredClone(I);
  U['PAY-8'].description = U['PAY-8'].description.replace(/## Acceptance Criteria[\s\S]*$/, 'No criteria here.');
  ok(record(dir, triage(dir, { I: U, now: LATER }).report));
  const t3 = triage(dir, { I, now: '2026-12-18T12:00:00Z' });
  assert.equal(decisions(t3.text).has('10008:criteria'), false, t3.text);
  assert.deepEqual(occurrences(dir, '10008:criteria').map((o) => o.occurrence), [1]);
});

test('a new blocker adopted in another slice routes to a Depends on edit', () => {
  const dir = copy();
  const I = addSecondSlice(dir);
  I['PAY-10'].issuelinks.push(blockedBy('20092', 'PAY-31', '10031'));
  const row = decisions(triage(dir, { I }).text).get('10010:new-prerequisite:PAY-31');
  assert.ok(row);
  assert.match(row.Routes, /Depends on edit of E1-4 \(add E1-6\)/);
});

// ---------------------------------------------------------------------------------------------
// triage — intake · order · refusals · report path
// ---------------------------------------------------------------------------------------------

test('intake lists pending and ad-hoc children and skips plan keys', () => {
  const t = triage(copy(), { now: '2026-12-16T12:00:00Z' });
  const rows = new Map(section(t.text, 'Intake').split('\n').filter((l) => /^\| PAY-/.test(l)).map((l) => { const c = cells(l); return [c[0], c]; }));
  assert.ok(rows.get('PAY-21').includes('pending — Dev Lead'), JSON.stringify(rows.get('PAY-21')));
  assert.equal(rows.get('PAY-21')[5], '2');
  assert.ok(rows.get('PAY-22').includes('ad-hoc — defect'));
  assert.ok(rows.get('PAY-16').includes('staged — awaiting disposition'));
  for (const k of ['PAY-20', 'PAY-8', 'PAY-9', 'PAY-12']) assert.equal(rows.has(k), false, k);
});

test('order shows differs and unverified without a decision', () => {
  const I = issues();
  const RANK = ['PAY-10', 'PAY-8', 'PAY-9', 'PAY-11', 'PAY-12', 'PAY-15', 'PAY-16', 'PAY-20', 'PAY-21', 'PAY-22'];
  const t = triage(copy(), { rank: { 'PAY-7': readOf(RANK.map((k) => I[k])) } });
  const order = section(t.text, 'Order');
  assert.match(order, /differs/);
  assert.match(order, /Board: PAY-10, PAY-8, PAY-15/);
  assert.match(t.text, /Order: local — board rank is evidence for Dev Lead/);
  assert.equal(decisions(t.text).size, 0);
  const miss = triage(copy(), { rank: { 'PAY-7': readOf(RANK.filter((k) => k !== 'PAY-15').map((k) => I[k])) } });
  assert.match(section(miss.text, 'Order'), /board order unverified/);
  const overlap = pagedOf(RANK.slice(0, 6).map((k) => I[k]), RANK.slice(5).map((k) => I[k]));
  const tov = triage(copy(), { rank: { 'PAY-7': overlap } });
  assert.match(section(tov.text, 'Order'), /board order unverified/);
  assert.equal(decisions(tov.text).size, 0);
  const un = triage(copy(), { rankUnavailable: { 'PAY-7': 'Rank not a field' } });
  assert.match(section(un.text, 'Order'), /board order unavailable — Rank not a field/);
});

test('triage refuses an incomplete read and writes nothing', () => {
  const dir = copy();
  const I = issues();
  const bad = readOf(BATCH.map((k) => I[k]));
  const st = readJson(bad.state);
  st.final = { line: 'incomplete reason=x page=1 keys=5', code: 3, status: 'incomplete', reason: 'x' };
  fs.writeFileSync(bad.state, JSON.stringify(st));
  const out = at(dir, '.agents/jira/triage/x.md');
  const r = triage(dir, { batchRead: bad, out, fail: true }).r;
  assert.equal(r.status, 1, both(r));
  assert.match(r.stderr, /incomplete read — nothing triaged/);
  assert.equal(fs.existsSync(out), false);
});

test('triage refuses tracker none invalid owners invalid adoption and a pending update', () => {
  const cases = [
    (d) => setOwner(d, 'tracker'),
    (d) => setOwner(d, 'none'),
    (d) => setOwner(d, 'bogus'),
    (d) => edit(d, '.agents/backlog/adoption.md', (t) => `${t}| E1-6 | PAY-99 | 2026-12-10 |\n`),
    (d) => fs.mkdirSync(at(d, '.agents/.pending-update')),
  ];
  const expect = [/plan owner tracker/, /plan owner none/, /plan owner invalid/, /adoption\.md is invalid/, /\/update-backlog/];
  cases.forEach((prep, n) => {
    const dir = copy();
    prep(dir);
    const out = at(dir, '.agents/jira/triage/x.md');
    const r = triage(dir, { out, fail: true }).r;
    assert.equal(r.status, 1, `${n}: ${both(r)}`);
    assert.match(r.stderr, expect[n]);
    assert.equal(fs.existsSync(out), false);
  });
});

/** A second published slice PAY-30 with one Task E1-6 bound to PAY-31 (id 10031); returns the issues with PAY-31. */
function addSecondSlice(dir) {
  edit(dir, '.agents/backlog.md', (t) => t.replace('| TODO | PAY-20 |', '| TODO | PAY-31 |'));
  edit(dir, '.agents/backlog/adoption.md', (t) => `${t}| E1-6 | PAY-31 | 2026-12-12 |\n`);
  const second = read(at(dir, RECEIPT))
    .replace(/PAY-7\b/g, 'PAY-30').replace('id 10007', 'id 10030')
    .replace(/## Candidates[\s\S]*## Edges/, `## Candidates\n| Key | Id | Jira type | Jira status | Updated | Rule | Disposition | Task | Title | Epic | Type | Size | Scope | Depends on | Node | Traces | Reason |\n|-----|----|-----------|-------------|---------|------|-------------|------|-------|------|------|------|-------|------------|------|--------|--------|\n| PAY-31 | 10031 | Story | To Do | 2026-12-01 10:00:00 UTC | — | adopt | E1-6 | Refund notes | E1 | story | M | MUST | — | — | — | — |\n\n## Edges`)
    .replace(/- \[link[^\n]*\n/g, '')
    .replace(/(## Published\n[^\n]*\n[^\n]*\n)[\s\S]*$/, '$1| PAY-31 | 10031 | E1-6 | D-3 |\n');
  fs.writeFileSync(at(dir, '.agents/backlog/adoption/PAY-30.md'), second);
  const I = issues();
  I['PAY-31'] = { ...structuredClone(I['PAY-20']), id: '10031', key: 'PAY-31', parent: { id: '10030', key: 'PAY-30' } };
  return I;
}

test("a run on one slice keeps the other slice's ledger", () => {
  const dir = copy();
  const I = addSecondSlice(dir);
  const all ={ I, batch: [...BATCH, 'PAY-31'], slices: { 'PAY-7': CHILDREN, 'PAY-30': ['PAY-31'] } };
  ok(record(dir, triage(dir, { ...all, now: '2026-12-16T09:00:00Z' }).report));
  setCriteria(I['PAY-31'], 'A refund note is required.', 'The note shows in the order history.');
  setCriteria(I['PAY-8'], 'A declined checkout can be retried twice.', 'A retried checkout keeps the cart.');
  const rb = triage(dir, { ...all, now: '2026-12-16T10:00:00Z' });
  ok(record(dir, rb.report));
  const kept = JSON.stringify(baseline(dir).keys['10031']);
  const occ = JSON.stringify(occurrences(dir, '10031:criteria'));
  ok(record(dir, triage(dir, { I, now: '2026-12-16T11:00:00Z' }).report));
  assert.equal(JSON.stringify(baseline(dir).keys['10031']), kept);
  assert.equal(JSON.stringify(occurrences(dir, '10031:criteria')), occ);
  ok(close(dir, rb.report, '10031:criteria'));
  const r = triage(dir, { slices: { 'PAY-99': CHILDREN }, fail: true }).r;
  assert.equal(r.status, 1);
  assert.match(r.stderr, /no receipt for PAY-99/);
});

test('two triages never share a report path', async () => {
  const dir = copy();
  const out = at(dir, '.agents/jira/triage/same.md');
  const args = triageArgs(dir, { out });
  const go = () => new Promise((resolve) => {
    const p = spawn(process.execPath, ['jira-triage.mjs', ...args], { cwd: LIB });
    let stdout = '';
    p.stdout.on('data', (d) => { stdout += d; });
    p.on('close', (code) => resolve({ code, stdout }));
  });
  const [a, b] = await Promise.all([go(), go()]);
  assert.equal(a.code, 0);
  assert.equal(b.code, 0);
  const paths = [JSON.parse(a.stdout).report, JSON.parse(b.stdout).report].sort();
  assert.deepEqual(paths, [out, at(dir, '.agents/jira/triage/same-2.md')].sort());
  for (const p of paths) assert.equal(payloadOf(read(p)).v, 1);
});

test('a report path inside the repo is refused outside the triage dir', () => {
  const dir = copy();
  dropBaseline(dir);
  const bad = at(dir, BASELINE);
  const r = triage(dir, { out: bad, fail: true }).r;
  assert.equal(r.status, 1, both(r));
  assert.match(r.stderr, /report path outside \.agents\/jira\/triage\//);
  assert.equal(fs.existsSync(bad), false);
  assert.ok(fs.existsSync(triage(dir, { out: at(dir, '.agents/jira/triage/x.md') }).report));
  assert.ok(fs.existsSync(triage(dir, { out: path.join(scratch(), 'y.md') }).report));
});

// ---------------------------------------------------------------------------------------------
// accept · stats
// ---------------------------------------------------------------------------------------------

test('accept closes a decision and refuses a stale report', () => {
  const dir = copy();
  const I = issues();
  setCriteria(I['PAY-8'], 'A declined checkout can be retried twice.', 'A retried checkout keeps the cart.');
  const r1 = triage(dir, { I });
  ok(record(dir, r1.report));
  const r2 = triage(dir, { I, now: LATER });
  ok(record(dir, r2.report));
  const stale = close(dir, r1.report, '10008:criteria');
  assert.equal(stale.status, 1, both(stale));
  assert.ok(stale.stderr.includes(path.relative(dir, r2.report)), stale.stderr);
  ok(close(dir, r2.report, '10008:criteria', { ref: 'D-7', now: '2026-12-17T13:00:00Z' }));
  const [o] = occurrences(dir, '10008:criteria');
  assert.equal(o.closed_at, '2026-12-17T13:00:00Z');
  assert.equal(o.by, 'Dev Lead');
  assert.equal(o.ref, 'D-7');
  assert.equal(o.accepted, r2.payload.keys['10008'].criteria_sha);
  assert.equal(baseline(dir).keys['10008'].criteria_sha, r2.payload.keys['10008'].criteria_sha);
  assert.equal(close(dir, r2.report, '10008:criteria').status, 1);
});

test('record refuses a stale baseline sha', () => {
  const dir = copy();
  const I = issues();
  setCriteria(I['PAY-8'], 'A declined checkout can be retried twice.', 'A retried checkout keeps the cart.');
  const r1 = triage(dir, { I });
  const J = issues();
  J['PAY-10'].description = J['PAY-10'].description.replace('how many', 'how many more');
  ok(record(dir, triage(dir, { I: J, now: LATER }).report));
  const r = record(dir, r1.report);
  assert.equal(r.status, 1, both(r));
  assert.match(r.stderr, /baseline changed since this read/);
});

test('report record close runs from the report on disk', () => {
  const dir = copy();
  const I = issues();
  setCriteria(I['PAY-8'], 'A declined checkout can be retried twice.', 'A retried checkout keeps the cart.');
  const args = triageArgs(dir, { I });
  const r = ok(run(...args));
  for (let i = 0; i < args.length; i += 1) {
    if (!['--page', '--batch', '--slice'].includes(args[i])) continue;
    const v = args[i + 1];
    const f = v.includes('=') ? v.slice(v.indexOf('=') + 1) : v;
    fs.rmSync(f);
  }
  const report = JSON.parse(r.stdout).report;
  ok(record(dir, report));
  ok(close(dir, report, '10008:criteria'));
});

test('two decisions from one report close one by one', () => {
  const dir = copy();
  const I = issues();
  setCriteria(I['PAY-8'], 'A declined checkout can be retried twice.', 'A retried checkout keeps the cart.');
  I['PAY-8'].parent = { id: '10099', key: 'PAY-99' };
  const t = triage(dir, { I, slices: { 'PAY-7': without('PAY-8') } });
  ok(record(dir, t.report));
  ok(close(dir, t.report, '10008:criteria'));
  ok(close(dir, t.report, '10008:parent', { ref: 'ack: stays in our plan under E1' }));
  assert.ok(baseline(dir).decisions.every((d) => d.closed_at));
});

test('stats prints the reconciliation line', () => {
  const dir = copy();
  assert.equal(ok(run('stats', '--root', dir, '--now', NOW)).stdout.trim(), 'reconciliation: closed 0 · open 0');
  const I = issues();
  setCriteria(I['PAY-8'], 'A declined checkout can be retried twice.', 'A retried checkout keeps the cart.');
  I['PAY-10'].parent = { id: '10099', key: 'PAY-99' };
  I['PAY-15'].resolution = { name: "Won't Do" };
  const t = triage(dir, { I, now: '2026-12-10T08:00:00Z', slices: { 'PAY-7': without('PAY-10') } });
  ok(record(dir, t.report));
  ok(close(dir, t.report, '10008:criteria', { now: '2026-12-10T10:00:00Z' }));
  ok(close(dir, t.report, '10010:parent', { now: '2026-12-10T12:00:00Z' }));
  assert.equal(ok(run('stats', '--root', dir, '--now', '2026-12-16T12:00:00Z')).stdout.trim(), 'reconciliation: closed 2 · median 3h · max 4h · open 1 (oldest 6d)');
  assert.equal(ok(run('stats', '--root', dir, '--now', '2026-12-18T12:00:00Z')).stdout.trim(), 'reconciliation: closed 2 · median 3h · max 4h · open 1 (oldest 8d)');
});

test('accept refuses tracker owner and a pending update', () => {
  const dir = copy();
  const I = issues();
  setCriteria(I['PAY-8'], 'A declined checkout can be retried twice.', 'A retried checkout keeps the cart.');
  const t = triage(dir, { I });
  const bytes = read(at(dir, BASELINE));
  setOwner(dir, 'tracker');
  assert.equal(record(dir, t.report).status, 1);
  assert.equal(read(at(dir, BASELINE)), bytes);
  setOwner(dir, 'local');
  fs.mkdirSync(at(dir, '.agents/.pending-update'));
  const r = record(dir, t.report);
  assert.equal(r.status, 1, both(r));
  assert.equal(read(at(dir, BASELINE)), bytes);
});

test('accept refuses while another accept holds the lock', () => {
  const dir = copy();
  const I = issues();
  setCriteria(I['PAY-8'], 'A declined checkout can be retried twice.', 'A retried checkout keeps the cart.');
  I['PAY-10'].parent = { id: '10099', key: 'PAY-99' };
  const t = triage(dir, { I, slices: { 'PAY-7': without('PAY-10') } });
  const lock = at(dir, '.agents/backlog/.adoption-reviewed.lock');
  const bytes = read(at(dir, BASELINE));
  fs.writeFileSync(lock, '1');
  const r = record(dir, t.report);
  assert.equal(r.status, 1);
  assert.match(r.stderr, /another accept is running/);
  assert.equal(read(at(dir, BASELINE)), bytes);
  fs.rmSync(lock);
  ok(record(dir, t.report));
  fs.writeFileSync(lock, '1');
  const d = close(dir, t.report, '10008:criteria');
  assert.equal(d.status, 1);
  assert.match(d.stderr, /another accept is running/);
  fs.rmSync(lock);
  ok(close(dir, t.report, '10008:criteria'));
  ok(close(dir, t.report, '10010:parent'));
  assert.equal(baseline(dir).decisions.filter((x) => x.closed_at).length, 2);
});

test('an open occurrence keeps every observed value', () => {
  const dir = copy();
  const I = issues();
  const A = ['A declined checkout can be retried.', 'A retried checkout keeps the cart.'];
  const B = ['A declined checkout can be retried twice.', 'A retried checkout keeps the cart.'];
  const C = ['A declined checkout can be retried three times.', 'A retried checkout keeps the cart.'];
  const step = (crit, now) => { setCriteria(I['PAY-8'], ...crit); const t = triage(dir, { I, now }); ok(record(dir, t.report)); return t; };
  step(B, '2026-12-16T10:00:00Z');
  step(C, '2026-12-16T11:00:00Z');
  let occ = occurrences(dir, '10008:criteria');
  assert.equal(occ.length, 1);
  assert.deepEqual(occ[0].history, [sha12(B), sha12(C)]);
  assert.equal(occ[0].raised_at, '2026-12-16T10:00:00Z');
  const back = step(A, '2026-12-16T12:00:00Z');
  occ = occurrences(dir, '10008:criteria');
  assert.equal(occ.length, 1);
  assert.equal(occ[0].closed_at, null);
  assert.equal(occ[0].reverted, true);
  assert.equal(decisions(back.text).get('10008:criteria').Now, 'as reviewed');
});

test('accept refuses an edited report', () => {
  const dir = copy();
  const I = issues();
  setCriteria(I['PAY-8'], 'A declined checkout can be retried twice.', 'A retried checkout keeps the cart.');
  const t = triage(dir, { I });
  ok(record(dir, t.report));
  const now = t.payload.keys['10008'].criteria_sha;
  edit(dir, path.relative(dir, t.report), (x) => x.replace(new RegExp(`"criteria_sha": "${now}"`), '"criteria_sha": "aaaaaaaaaaaa"'));
  const r = close(dir, t.report, '10008:criteria');
  assert.equal(r.status, 1, both(r));
  assert.match(r.stderr, /report changed since it was recorded/);
});

test('accept closes only as the order author outside a team session', () => {
  const dir = copy();
  const I = issues();
  setCriteria(I['PAY-8'], 'A declined checkout can be retried twice.', 'A retried checkout keeps the cart.');
  const t = triage(dir, { I });
  ok(record(dir, t.report));
  const who = close(dir, t.report, '10008:criteria', { by: 'Someone Else' });
  assert.equal(who.status, 1);
  assert.match(who.stderr, /only Dev Lead closes decisions/);
  edit(dir, '.agents/backlog/adoption.md', (x) => x.replace('**Order author:** Dev Lead', '**Order author:** Ann'));
  assert.equal(close(dir, t.report, '10008:criteria').status, 1);
  edit(dir, '.agents/backlog/adoption.md', (x) => x.replace('**Order author:** Ann', '**Order author:** Dev Lead'));
  fs.mkdirSync(at(dir, '.agents/team'), { recursive: true });
  fs.writeFileSync(at(dir, '.agents/team/session.json'), '{"role":"coder"}');
  const t2 = triage(dir, { I, now: LATER });
  ok(record(dir, t2.report));
  const team = close(dir, t2.report, '10008:criteria');
  assert.equal(team.status, 1);
  assert.match(team.stderr, /a team role session never closes decisions/);
  assert.equal(baseline(dir).decisions.filter((x) => x.closed_at).length, 0);
});

// ---------------------------------------------------------------------------------------------
// compare · hold (/jira send)
// ---------------------------------------------------------------------------------------------

const DRAFT = (name) => R(`drafts/E1/${name}`);
const draftCopy = (name, fn = (t) => t) => { const p = path.join(scratch(), name); fs.writeFileSync(p, fn(read(DRAFT(name)))); return p; };
function compare(dir, drafts, kids, extra = []) {
  const r = kids.state ? kids : readOf(kids);
  const args = ['compare', '--root', dir, '--state', r.state, ...r.pages.flatMap((p) => ['--page', p]), ...extra];
  for (const d of drafts) args.push('--drafts', d);
  return run(...args);
}
const lines = (r) => { ok(r); return r.stdout.trim().split('\n'); };
const kidsOf = (keys, I = issues()) => keys.map((k) => I[k]);
const E7 = DRAFT('E1-7-checkout-retry-backoff.md');
const E8 = DRAFT('E1-8-audit-export.md');
const E9 = DRAFT('E1-9-held.md');
const bindPublished = (dir, row) => edit(dir, RECEIPT, (t) => `${t}${row}\n`);

test('compare holds a matching client ticket and creates the rest', () => {
  const out = lines(compare(copy(), [E7, E8], kidsOf(CHILDREN)));
  assert.equal(out[0], 'hold E1-7 PAY-21 — Checkout retry backoff (created 2026-12-14 09:30:00 UTC)');
  assert.equal(out[1], 'create E1-8');
  const I = issues();
  I['PAY-20'].summary = 'Audit export';
  assert.equal(lines(compare(copy(), [E8], kidsOf(CHILDREN, I)))[0], 'create E1-8');
});

test('compare holds a ticket that arrives after the first create', () => {
  const dir = copy();
  const pass1 = lines(compare(dir, [E7, E8], kidsOf(CHILDREN.filter((k) => k !== 'PAY-21'))));
  assert.deepEqual(pass1.slice(0, 2), ['create E1-7', 'create E1-8']);
  const pass2 = lines(compare(dir, [E7], kidsOf(CHILDREN)));
  assert.match(pass2[0], /^hold E1-7 PAY-21 — /);
});

test('compare keeps a held_by draft held until the key is waived', () => {
  const dir = copy();
  bindPublished(dir, '| PAY-21 | 10021 | E1-6 | D-3 |');
  assert.equal(lines(compare(dir, [E9], kidsOf(CHILDREN)))[0], 'hold E1-9 PAY-21 — held_by');
  const waived = draftCopy('E1-9-held.md', (t) => t.replace('duplicate_waivers: []', 'duplicate_waivers: ["PAY-21"]'));
  assert.equal(lines(compare(dir, [waived], kidsOf(CHILDREN)))[0], 'create E1-9');
});

test('a held draft stays held after the client ticket is adopted', () => {
  const dir = copy();
  bindPublished(dir, '| PAY-21 | 10021 | E1-6 | D-3 |');
  assert.equal(lines(compare(dir, [E9], kidsOf(CHILDREN)))[0], 'hold E1-9 PAY-21 — held_by');
  const waived = draftCopy('E1-9-held.md', (t) => t.replace('duplicate_waivers: []', 'duplicate_waivers: ["PAY-21"]'));
  assert.equal(lines(compare(dir, [waived], kidsOf(CHILDREN)))[0], 'create E1-9');
});

test('compare marks every draft unresolved on an incomplete read', () => {
  const dir = copy();
  const r = readOf(kidsOf(CHILDREN));
  const st = readJson(r.state);
  st.final = { line: 'incomplete reason=x page=1 keys=10', code: 3, status: 'incomplete', reason: 'x' };
  fs.writeFileSync(r.state, JSON.stringify(st));
  assert.deepEqual(lines(compare(dir, [E7, E8], r)).slice(0, 2), ['unresolved E1-7', 'unresolved E1-8']);
  const fin = readOf(kidsOf(CHILDREN));
  const extra = writeJson({ issues: [{ ...issues()['PAY-21'], key: 'PAY-23', id: '10023' }] });
  assert.deepEqual(lines(compare(dir, [E7, E8], { state: fin.state, pages: [...fin.pages, extra] })).slice(0, 2), ['unresolved E1-7', 'unresolved E1-8']);
});

test('compare match rule', () => {
  const pairs = [
    ['Café: Retries!', 'cafe retries', true],
    ['Checkout retries', 'Checkout: retries on failure', true],
    ['Audit export', 'Export audit log', true],
    ['Refund notes', 'Refund policy notes page', true],
    ['Retries', 'Retry', false],
    ['Payment receipts', 'Payment refunds', false],
  ];
  const dir = copy();
  for (const [a, b, match] of pairs) {
    const d = draftCopy('E1-8-audit-export.md', (t) => t.replace('summary: "Audit export"', `summary: "${a}"`));
    const kid = { ...issues()['PAY-21'], key: 'PAY-50', id: '10050', summary: b };
    const out = lines(compare(dir, [d], [kid]))[0];
    assert.equal(out.startsWith('hold E1-8 PAY-50'), match, `${a} / ${b}: ${out}`);
  }
});

test('compare refuses a malformed waiver list', () => {
  const dir = copy();
  const bad = draftCopy('E1-7-checkout-retry-backoff.md', (t) => t.replace('duplicate_waivers: []', 'duplicate_waivers: "PAY-21"'));
  const r = compare(dir, [bad], kidsOf(CHILDREN));
  assert.equal(r.status, 1, both(r));
  assert.ok(r.stderr.includes(bad), r.stderr);
  const twice = draftCopy('E1-7-checkout-retry-backoff.md', (t) => t.replace('held_by: ""', 'held_by: ""\nheld_by: ""'));
  assert.equal(compare(dir, [twice], kidsOf(CHILDREN)).status, 1);
});

test('compare reads quoted summaries whole', () => {
  const dir = copy();
  for (const s of ['Checkout #42 retry backoff', 'The "fast" retry flow']) {
    const d = draftCopy('E1-8-audit-export.md', (t) => t.replace('summary: "Audit export"', `summary: ${JSON.stringify(s)}`));
    const kid = { ...issues()['PAY-21'], key: 'PAY-50', id: '10050', summary: s };
    assert.match(lines(compare(dir, [d], [kid]))[0], /^hold E1-8 PAY-50 — /, s);
  }
});

test('compare is unresolved on a wrong-scope read', () => {
  const dir = copy();
  const I = issues();
  for (const k of CHILDREN) I[k].parent = { id: '10099', key: 'PAY-99' };
  assert.deepEqual(lines(compare(dir, [E7, E8], kidsOf(CHILDREN, I))).slice(0, 2), ['unresolved E1-7', 'unresolved E1-8']);
  const J = issues();
  delete J['PAY-22'].summary;
  assert.equal(lines(compare(dir, [E7], kidsOf(CHILDREN, J)))[0], 'unresolved E1-7');
});

test('compare counts unmatched client tickets', () => {
  const out = lines(compare(copy(), [E7], kidsOf(['PAY-21', 'PAY-22'])));
  assert.equal(out[out.length - 1], 'unmatched 1 — /jira triage');
});

test('hold writes held_by and refuses a sent draft', () => {
  const dir = copy();
  const d = draftCopy('E1-7-checkout-retry-backoff.md');
  const before = read(d);
  ok(run('hold', '--root', dir, '--draft', d, '--key', 'PAY-21'));
  assert.equal(read(d), before.replace('held_by: ""', 'held_by: "PAY-21"'));
  assert.equal(run('hold', '--root', dir, '--draft', d, '--key', 'PAY-22').status, 1);
  fs.writeFileSync(d, read(d).replace('duplicate_waivers: []', 'duplicate_waivers: ["PAY-21"]'));
  ok(run('hold', '--root', dir, '--draft', d, '--key', 'PAY-22'));
  assert.match(read(d), /^held_by: "PAY-22"$/m);
  bindPublished(dir, '| PAY-22 | 10022 | E1-6 | D-3 |');
  assert.equal(lines(compare(dir, [d], kidsOf(CHILDREN)))[0], 'hold E1-7 PAY-22 — held_by');
  const sent = draftCopy('E1-8-audit-export.md', (t) => t.replace('jira_key: ""', 'jira_key: "PAY-40"'));
  const bytes = read(sent);
  assert.equal(run('hold', '--root', dir, '--draft', sent, '--key', 'PAY-21').status, 1);
  assert.equal(read(sent), bytes);
});

test('compare honours send recovery', () => {
  const dir = copy();
  const I = issues();
  I['PAY-23'] = { ...structuredClone(I['PAY-21']), key: 'PAY-23', id: '10023', summary: 'Audit export' };
  const out = lines(compare(dir, [E7, E8], kidsOf([...CHILDREN, 'PAY-23'], I), ['--recovered', 'E1-8=PAY-23']));
  assert.equal(out.some((l) => /E1-8/.test(l)), false, out.join('\n'));
  assert.equal(out.some((l) => /PAY-23/.test(l)), false, out.join('\n'));
  const empty = draftCopy('E1-8-audit-export.md', (t) => t.replace('parent_epic_key: PAY-7', 'parent_epic_key: ""'));
  assert.equal(lines(compare(dir, [empty], kidsOf(CHILDREN), ['--epic-key', 'PAY-7']))[0], 'create E1-8');
  assert.equal(lines(compare(dir, [empty], kidsOf(CHILDREN), ['--epic-key', 'PAY-99']))[0], 'unresolved E1-8');
});
