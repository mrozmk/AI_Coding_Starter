// Tests of .claude/lib/backlog-drift.mjs (#531): the drift report, the Status / Ref sync, the
// architecture reconcile and the watermark, through the CLI on scratch git repos built from the
// prd-contract examples. No test calls gh: PR bodies come from a --prs file.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { buildCandidate } from '../backlog-drift.mjs';
import { carryCapture, carryReview } from '../backlog-check.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const LIB = path.join(HERE, '..');
const SCRIPT = path.join(LIB, 'backlog-drift.mjs');
const CHECK = path.join(LIB, 'backlog-check.mjs');
const LEDGER = path.join(LIB, 'qa-ledger.sh');
const EXAMPLES = path.join(HERE, 'fixtures', 'prd-contract');
const GIT = ['-c', 'user.name=Drift Test', '-c', 'user.email=drift@example.invalid', '-c', 'commit.gpgsign=false', '-c', 'init.defaultBranch=main'];

function g(dir, ...args) {
  const r = spawnSync('git', [...GIT, '-C', dir, ...args], { encoding: 'utf8' });
  if (r.status !== 0) throw new Error(`git ${args.join(' ')}: ${r.stderr}`);
  return r.stdout.trim();
}
const tmp = (prefix) => fs.mkdtempSync(path.join(os.tmpdir(), prefix));
const read = (dir, rel) => fs.readFileSync(path.join(dir, rel), 'utf8');
function write(dir, rel, text) {
  fs.mkdirSync(path.dirname(path.join(dir, rel)), { recursive: true });
  fs.writeFileSync(path.join(dir, rel), text);
}
function rewrite(dir, rel, fn) {
  const before = read(dir, rel);
  const after = fn(before);
  assert.notEqual(after, before, `${rel}: the rewrite applied`);
  write(dir, rel, after);
}
/** `text` with the table row whose first cell is `id` passed through `fn(cells)`. */
const editRow = (text, id, fn) => text.split('\n').map((l) => (l.startsWith(`| ${id} |`) ? `| ${fn(l.slice(2, -2).split(' | ')).join(' | ')} |` : l)).join('\n');
const setCell = (i, v) => (c) => c.map((x, k) => (k === i ? v : x));
const STATUS = 10;
const JIRA = 11;
const REF = 12;
const ARCH_STATUS = 7;
const row = (dir, id) => read(dir, '.agents/backlog.md').split('\n').find((l) => l.startsWith(`| ${id} |`)).slice(2, -2).split(' | ');
const sha7 = (s) => s.slice(0, 7);

/**
 * A scratch git repo (branch main) from one prd-contract example, with a profile naming the
 * backlog owner (`source` null = no key, a legacy profile); `edit(dir)` runs before the first
 * commit, which adds the backlog.
 */
function project({ fixture = 'new', source = 'local', profile = {}, edit } = {}) {
  const dir = tmp('backlog-drift-');
  g(dir, 'init', '-q', '-b', 'main');
  fs.cpSync(path.join(EXAMPLES, fixture), dir, { recursive: true });
  const workflow = { trunk: 'main', ...(source === null ? {} : { backlog_source: source }) };
  write(dir, '.claude/project-profile.json', `${JSON.stringify({ ...profile, workflow }, null, 2)}\n`);
  edit?.(dir);
  g(dir, 'add', '-A');
  g(dir, 'commit', '-q', '-m', 'add the backlog');
  return dir;
}

function run(op, dir, ...args) {
  const r = spawnSync(process.execPath, [SCRIPT, op, '--root', dir, ...args], { encoding: 'utf8', cwd: dir });
  return { code: r.status, out: r.stdout, err: r.stderr };
}
const ok = (r) => { assert.equal(r.code, 0, `${r.out}\n${r.err}`); return r; };

/** A valid qa-ledger:v1 record of the branch tip for `plan` (built and checked by qa-ledger.sh itself). */
function qaRecord(dir, plan, { met = 3, unconfirmed = 0, deferred = 0, unmet = 0, markerPlan = plan } = {}) {
  const st = spawnSync('bash', [LEDGER, 'state', 'HEAD'], { encoding: 'utf8', cwd: dir }).stdout.trim();
  assert.match(st, /^[0-9a-f]{12}$/);
  const build = g(dir, 'rev-parse', 'HEAD');
  const rows = [
    ...Array.from({ length: met }, (_, i) => `- AC-${i + 1} [abcdef] — met — test — x-test.sh :: case ${i + 1}`),
    ...Array.from({ length: unconfirmed }, (_, i) => `- AC-U${i + 1} [abcdef] — unconfirmed — manual — not observed`),
    ...Array.from({ length: deferred }, (_, i) => `- AC-D${i + 1} [abcdef] — deferred — scenario — deferred — R1 not run`),
    ...Array.from({ length: unmet }, (_, i) => `- AC-M${i + 1} [abcdef] — unmet — test — x-test.sh :: red`),
  ];
  return `## QA ledger — ${plan}

- Run: 2026-12-12 · solo
- Build: ${build} · clean · state ${st}
- Environment: checkout (solo) — no host
- Criteria from: .agents/plans/active/${markerPlan} (${rows.length} criteria)

### Criteria
${rows.join('\n')}

### Checks
- Runtime check: SKIPPED — not configured
- Design comparison: not run — no reference design
- Code gate: APPROVE · Tests: passed=3 failed=0

qa-ledger:v1 record run=20261212T120000Z plan=${markerPlan} state=${st} build=${build} met=${met} unconfirmed=${unconfirmed} deferred=${deferred} unmet=${unmet}
`;
}

let branchNo = 0;
/**
 * Land `files` ({ rel: text }) on main through a branch and a `--no-ff` merge; `qa` ({ plan, …opts })
 * adds that plan's QA record on the branch after the first commit; `after` adds a later branch
 * commit. Returns the merge commit.
 */
function land(dir, files, { qa, after, msg = 'land a change', mergeMsg } = {}) {
  const b = `work-${branchNo += 1}`;
  g(dir, 'checkout', '-q', '-b', b, 'main');
  for (const [rel, text] of Object.entries(files)) write(dir, rel, text);
  g(dir, 'add', '-A');
  g(dir, 'commit', '-q', '-m', msg);
  if (qa) {
    write(dir, `.agents/qa/${qa.plan}`, qaRecord(dir, qa.plan, qa));
    g(dir, 'add', '-A');
    g(dir, 'commit', '-q', '-m', 'record the QA ledger');
  }
  if (after) {
    for (const [rel, text] of Object.entries(after)) write(dir, rel, text);
    g(dir, 'add', '-A');
    g(dir, 'commit', '-q', '-m', 'a change after the record');
  }
  g(dir, 'checkout', '-q', 'main');
  g(dir, 'merge', '-q', '--no-ff', b, '-m', mergeMsg ?? `Merge ${b}`);
  return g(dir, 'rev-parse', 'HEAD');
}
/** A direct commit of `files` on main. */
function commit(dir, files, msg = 'a direct commit') {
  for (const [rel, text] of Object.entries(files)) write(dir, rel, text);
  g(dir, 'add', '-A');
  g(dir, 'commit', '-q', '-m', msg);
  return g(dir, 'rev-parse', 'HEAD');
}
const plan = (tasks, spec = '.agents/specs/s1.md') => `# Plan\n\n**Source spec:** \`${spec}\`\n**Tasks:** ${tasks}\n`;
const E13_SPEC = '# Design: pay\n\n**Date:** 2026-02-01\n**Status:** Approved\n\n## Acceptance Criteria\n\n- **E1-3.AC1** — Given a pre-order with items, when the customer pays, then the provider\'s checkout takes the payment.\n';
/** Land plan `name` delivering `tasks` with its spec, a code file and a valid QA record. */
const landPlan = (dir, name, tasks = 'E1-3', { spec = '.agents/specs/s1.md', qa = {}, code = 'src/pay.js', extra = {} } = {}) => land(dir, {
  [`.agents/plans/done/${name}`]: plan(tasks, spec),
  ...(spec.startsWith('.agents/specs/') ? { [spec]: E13_SPEC } : {}),
  [code]: `// ${name}\n`,
  ...extra,
}, { qa: qa === false ? undefined : { plan: name, ...qa } });

/** A --prs file for every first-parent merge of main: `bodies[sha]`, else `Backlog impact: none`. */
function prsFile(dir, bodies = {}) {
  const merges = g(dir, 'rev-list', '--first-parent', '--merges', 'main').split('\n').filter(Boolean);
  const file = path.join(tmp('drift-prs-'), 'prs.json');
  fs.writeFileSync(file, JSON.stringify(merges.map((sha, i) => ({ merge_commit: sha, number: i + 1, body: bodies[sha] ?? '## Wrap-up\nBacklog impact: none\nFollow-ups: none' }))));
  return file;
}
/** `report --json --out` into a scratch file: `{ file, data }`. */
function report(dir, prs, ...extra) {
  const file = path.join(tmp('drift-report-'), 'r.json');
  ok(run('report', dir, '--json', '--out', file, '--prs', prs, ...extra));
  return { file, data: JSON.parse(fs.readFileSync(file, 'utf8')) };
}
const signals = (data) => data.roots.flatMap((r) => r.signals ?? []);
const kinds = (data) => [...new Set(signals(data).map((s) => s.kind))].sort();
const status = (dir) => g(dir, 'status', '--porcelain');
const archJson = (dir, ...extra) => JSON.parse(ok(run('arch', dir, '--json', ...extra)).out);

// ---------------------------------------------------------------------------------------------
// Refusals
// ---------------------------------------------------------------------------------------------

test('refuses a tracker-owned backlog with the reason', () => {
  const none = project({ source: 'none' });
  for (const op of ['count', 'report', 'arch']) {
    const r = run(op, none);
    assert.equal(r.code, 3, `${op}: ${r.out}${r.err}`);
    assert.match(r.err, /^refused: plan owner none — /m, r.err);
    assert.equal(r.out, '', `${op}: no drift line`);
  }
  const tracker = run('count', project({ source: 'tracker', profile: { tracker: 'jira' } }));
  assert.equal(tracker.code, 3, tracker.err);
  assert.match(tracker.err, /^refused: plan owner tracker — /m, tracker.err);
  assert.equal(tracker.out, '');
  const invalid = run('count', project({ source: 'bogus' }));
  assert.equal(invalid.code, 3, invalid.err);
  assert.match(invalid.err, /^refused: plan owner invalid — /m, invalid.err);
});

test('a legacy owner may write, so count and the Phase 0 arch call run', () => {
  const dir = project({ source: null });
  ok(run('count', dir));
  ok(run('arch', dir, '--json'));
});

test('a nested --root is judged by its own profile', () => {
  const parent = tmp('backlog-drift-parent-');
  write(parent, '.claude/project-profile.json', '{"tracker":"jira","workflow":{"backlog_source":"tracker"}}\n');
  g(parent, 'init', '-q', '-b', 'main');
  const child = path.join(parent, 'child');
  fs.cpSync(project(), child, { recursive: true });
  ok(run('count', child));
  const legacyParent = project({ source: null });
  const trackerChild = path.join(legacyParent, 'child');
  fs.cpSync(project({ source: 'tracker', profile: { tracker: 'jira' } }), trackerChild, { recursive: true });
  const r = run('count', trackerChild);
  assert.equal(r.code, 3, r.out + r.err);
  assert.match(r.err, /^refused: plan owner tracker — /m, r.err);
});

test('the CLI runs through a symlinked path', () => {
  const link = path.join(tmp('backlog-drift-link-'), 'lib');
  fs.symlinkSync(LIB, link);
  const r = spawnSync(process.execPath, [path.join(link, 'backlog-drift.mjs'), 'count', '--root', project({ source: 'none' })], { encoding: 'utf8' });
  assert.equal(r.status, 3, r.stdout + r.stderr);
  assert.match(r.stderr, /^refused: plan owner none — /m, r.stderr);
});

test('a carry refuses at write time when the owner changed after the capture', () => {
  const dir = project();
  const snap = path.join(tmp('drift-snap-'), 'snap.json');
  const shot = spawnSync(process.execPath, [CHECK, '--root', dir, '--review-snapshot', '--out', snap], { encoding: 'utf8' });
  assert.equal(shot.status, 0, shot.stdout + shot.stderr);
  const rec = spawnSync(process.execPath, [CHECK, '--root', dir, '--record-review', '--mode', 'detail', '--scope', 'all', '--verdict', 'ship', '--design', 'skipped', '--snapshot', snap, '--by', '/check-backlog'], { encoding: 'utf8' });
  assert.equal(rec.status, 0, rec.stdout + rec.stderr);
  const capture = carryCapture(dir);
  write(dir, '.agents/backlog.md', editRow(read(dir, '.agents/backlog.md'), 'E1-3', setCell(STATUS, 'DONE')));
  const baseline = read(dir, '.agents/backlog/review-baseline.json');
  write(dir, '.claude/project-profile.json', '{"tracker":"jira","workflow":{"backlog_source":"tracker"}}\n');
  const r = carryReview(dir, capture, { kinds: ['status'], tasks: ['E1-3'], by: '/update-backlog' });
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, /^refused: plan owner tracker — no backlog write \(backlog-check --carry-review\)/, r.out);
  assert.equal(read(dir, '.agents/backlog/review-baseline.json'), baseline, 'the baseline is unchanged');
});

test('refuses in a team clone', () => {
  const dir = project();
  write(dir, '.agents/team/session.json', '{"role":"coder"}\n');
  const r = run('count', dir);
  assert.equal(r.code, 2, r.err);
});

test('record and sync --write wait for a pending /update-backlog, named as the checker names it', () => {
  const { dir, prs } = deliveredE13();
  const { file } = report(dir, prs);
  write(dir, '.agents/.pending-update/manifest.json', '{}\n');
  for (const r of [run('record', dir, '--code-root', '.', '--rev', g(dir, 'rev-parse', 'HEAD')), run('sync', dir, '--from', file, '--write')]) {
    assert.equal(r.code, 3, r.out + r.err);
    assert.ok(r.err.includes('an interrupted /update-backlog is pending — rerun /update-backlog first'), r.err);
  }
  fs.rmSync(path.join(dir, '.agents/.pending-update/manifest.json'));
  const building = run('record', dir, '--code-root', '.', '--rev', g(dir, 'rev-parse', 'HEAD'));
  assert.equal(building.code, 3, building.err);
  assert.ok(building.err.includes('candidate build is in progress'), building.err);
});

test('usage: an unknown op or flag exits 2', () => {
  const dir = project();
  const op = run('nosuchop', dir);
  assert.equal(op.code, 2);
  assert.ok(op.err.includes('usage'), op.err);
  const flag = run('count', dir, '--nosuch');
  assert.equal(flag.code, 2);
  assert.ok(flag.err.includes('usage'), flag.err);
  const apply = run('arch', dir, '--apply');
  assert.equal(apply.code, 2, 'apply needs a candidate');
});

// ---------------------------------------------------------------------------------------------
// count, report, sync
// ---------------------------------------------------------------------------------------------

test('count prints merges, records and since', () => {
  const dir = project();
  const start = g(dir, 'rev-parse', 'HEAD');
  landPlan(dir, 'p1.md', 'E1-3', { qa: false });
  const r = ok(run('count', dir));
  assert.equal(r.out, `root=. merges=1 records=1 since=${sha7(start)} (backlog-added)\n`);
});

/** The new example with plan p1 landed for E1-3 (spec, code, valid QA record) and its --prs file. */
function deliveredE13(opts = {}) {
  const dir = project(opts);
  const merge = landPlan(dir, 'p1.md', 'E1-3');
  return { dir, merge, prs: prsFile(dir) };
}

test('a landed Task whose row says TODO is synced without a model call', () => {
  const { dir, prs } = deliveredE13();
  const { file, data } = report(dir, prs);
  assert.deepEqual(kinds(data), ['landed-unsynced'], JSON.stringify(signals(data), null, 2));
  assert.deepEqual([...new Set(signals(data).flatMap((s) => s.tasks))], ['E1-3']);
  assert.equal(data.syncOnly, true);
  assert.equal(data.clean, false);

  const before = read(dir, '.agents/backlog.md');
  const dry = ok(run('sync', dir, '--from', file));
  assert.ok(dry.out.includes('E1-3'), dry.out);
  assert.equal(status(dir), '', 'a dry run writes nothing');

  const wrote = ok(run('sync', dir, '--from', file, '--write'));
  const cells = row(dir, 'E1-3');
  assert.equal(cells[STATUS], 'DONE');
  assert.ok(cells[REF].includes('.agents/plans/done/p1.md') && cells[REF].includes('.agents/specs/s1.md'), cells[REF]);
  const changed = read(dir, '.agents/backlog.md').split('\n').filter((l, i) => l !== before.split('\n')[i]);
  assert.equal(changed.length, 1, changed.join('\n'));
  assert.ok(changed[0].startsWith('| E1-3 |'));
  assert.ok(wrote.out.includes('Review: not carried — no review baseline'), wrote.out);
  assert.ok(!/check-backlog/.test(wrote.out), 'no review is started');
});

test('a sync in a CRLF backlog keeps the line ending and carries the review', () => {
  const crlf = (d) => { for (const rel of ['.agents/backlog.md', ...fs.readdirSync(path.join(d, '.agents/backlog')).map((f) => `.agents/backlog/${f}`)]) rewrite(d, rel, (t) => t.replace(/\r?\n/g, '\r\n')); };
  const { dir, prs } = deliveredE13({ edit: crlf });
  const snap = path.join(tmp('drift-snap-'), 'snap.json');
  const shot = spawnSync(process.execPath, [CHECK, '--root', dir, '--review-snapshot', '--out', snap], { encoding: 'utf8' });
  assert.equal(shot.status, 0, shot.stdout + shot.stderr);
  const rec = spawnSync(process.execPath, [CHECK, '--root', dir, '--record-review', '--mode', 'detail', '--scope', 'all', '--verdict', 'ship', '--design', 'skipped', '--snapshot', snap, '--by', '/check-backlog'], { encoding: 'utf8' });
  assert.equal(rec.status, 0, rec.stdout + rec.stderr);
  const { file } = report(dir, prs);
  const wrote = ok(run('sync', dir, '--from', file, '--write'));
  const line = read(dir, '.agents/backlog.md').split('\n').find((l) => l.startsWith('| E1-3 |'));
  assert.ok(line.endsWith('\r'), 'the rewritten row keeps its CRLF');
  assert.ok(wrote.out.includes('Review: carried (light: status,ref E1-3)'), wrote.out);
});

test('--prs auto without the team harness says no Wrap-up is read', () => {
  // A core-only install: the lib without team-pr.sh.
  const lib = path.join(fs.realpathSync(tmp('drift-core-')), 'lib');
  fs.cpSync(LIB, lib, { recursive: true, filter: (src) => path.basename(src) !== 'team-pr.sh' && path.basename(src) !== 'tests' });
  const { dir } = deliveredE13();
  const r = spawnSync(process.execPath, [path.join(lib, 'backlog-drift.mjs'), 'report', '--root', dir, '--prs', 'auto'], { encoding: 'utf8', cwd: dir });
  assert.equal(r.status, 0, r.stdout + r.stderr);
  assert.ok(r.stdout.includes('prs: team harness not installed — no Wrap-up to read'), r.stdout);
  assert.ok(!r.stdout.includes('impact unread'), r.stdout);
});

test('--prs off without the team harness raises no impact unread', () => {
  // A core-only install has no producer of the Wrap-up line, whatever --prs says.
  const lib = path.join(fs.realpathSync(tmp('drift-core-')), 'lib');
  fs.cpSync(LIB, lib, { recursive: true, filter: (src) => path.basename(src) !== 'team-pr.sh' && path.basename(src) !== 'tests' });
  const { dir } = deliveredE13();
  const r = spawnSync(process.execPath, [path.join(lib, 'backlog-drift.mjs'), 'report', '--root', dir], { encoding: 'utf8', cwd: dir });
  assert.equal(r.status, 0, r.stdout + r.stderr);
  assert.ok(!r.stdout.includes('impact unread'), r.stdout);
});

test('a done plan with a non-ASCII name is read as landed', () => {
  const dir = project();
  landPlan(dir, 'płatność.md', 'E1-3', { qa: false });
  const { data } = report(dir, prsFile(dir));
  const landed = signals(data).find((s) => s.kind === 'landed-unsynced');
  assert.ok(landed && landed.tasks.includes('E1-3'), JSON.stringify(signals(data)));
  assert.deepEqual(landed.plans, ['.agents/plans/done/płatność.md']);
});

test('sync ignores a done plan that is not on the line', () => {
  const { dir, prs } = deliveredE13();
  write(dir, '.agents/plans/done/p9.md', plan('E1-4'));
  const { file, data } = report(dir, prs);
  assert.ok(!signals(data).some((s) => s.tasks.includes('E1-4')), JSON.stringify(signals(data)));
  const e14 = row(dir, 'E1-4').join(' | ');
  ok(run('sync', dir, '--from', file, '--write'));
  assert.equal(row(dir, 'E1-4').join(' | '), e14);

  const moved = deliveredE13();
  const r = report(moved.dir, moved.prs);
  landPlan(moved.dir, 'p2.md', 'E1-5', { spec: '.agents/specs/s2.md' });
  const before = read(moved.dir, '.agents/backlog.md');
  const stale = run('sync', moved.dir, '--from', r.file, '--write');
  assert.equal(stale.code, 1, stale.out + stale.err);
  assert.equal(read(moved.dir, '.agents/backlog.md'), before);
});

test('a partly delivered Task is synced to WIP with every plan in Ref', () => {
  const dir = project();
  landPlan(dir, 'p1.md', 'E1-3', { extra: { '.agents/plans/active/a1.md': plan('E1-3') } });
  const { file } = report(dir, prsFile(dir));
  ok(run('sync', dir, '--from', file, '--write'));
  assert.equal(row(dir, 'E1-3')[STATUS], 'WIP');

  const two = project();
  landPlan(two, 'p1.md', 'E1-3');
  // p1 is synced by hand (Ref only) and recorded: the next interval holds p2 alone.
  rewrite(two, '.agents/backlog.md', (t) => editRow(t, 'E1-3', setCell(REF, '.agents/plans/done/p1.md, .agents/specs/s1.md')));
  ok(run('record', two, '--code-root', '.', '--rev', commit(two, {}, 'sync p1 by hand')));
  commit(two, {}, 'record the drift watermark');
  landPlan(two, 'p2.md', 'E1-3', { spec: '.agents/specs/s2.md', code: 'src/pay2.js' });
  const r2 = report(two, prsFile(two));
  ok(run('sync', two, '--from', r2.file, '--write'));
  const ref = row(two, 'E1-3')[REF];
  for (const p of ['.agents/plans/done/p1.md', '.agents/plans/done/p2.md', '.agents/specs/s1.md', '.agents/specs/s2.md']) assert.ok(ref.includes(p), ref);
});

test('a source path named as a plan\'s spec is never added', () => {
  const dir = project();
  landPlan(dir, 'p1.md', 'E1-3', { spec: '.agents/sources/bakery-brief.md' });
  const { file } = report(dir, prsFile(dir));
  const r = ok(run('sync', dir, '--from', file, '--write'));
  assert.ok(r.out.includes('skipped spec outside .agents/specs/'), r.out);
  assert.ok(!row(dir, 'E1-3')[REF].includes('.agents/sources/'), row(dir, 'E1-3')[REF]);

  const src = path.join(dir, '.agents/sources/bakery-brief.md');
  const refusedEverywhere = (named) => {
    for (const [op, ...args] of [['count'], ['report'], ['arch'], ['sync', '--from', file], ['record', '--code-root', '.', '--rev', 'HEAD']]) {
      const x = run(op, dir, ...args);
      assert.equal(x.code, 3, `${op}: ${x.out}${x.err}`);
      assert.ok(x.err.includes(named), `${op}: ${x.err}`);
    }
  };
  fs.chmodSync(src, 0o000);
  try {
    rewrite(dir, '.agents/backlog.md', (t) => editRow(t, 'E1-5', setCell(REF, '.agents/sources/bakery-brief.md')));
    refusedEverywhere('.agents/sources/bakery-brief.md');
    rewrite(dir, '.agents/backlog.md', (t) => editRow(t, 'E1-5', setCell(REF, '.agents/specs/x.md')));
    fs.mkdirSync(path.join(dir, '.agents/specs'), { recursive: true });
    fs.symlinkSync('../sources/bakery-brief.md', path.join(dir, '.agents/specs/x.md'));
    refusedEverywhere('.agents/specs/x.md');
  } finally {
    fs.chmodSync(src, 0o644);
  }
});

test('sync writes only a sync-only report', () => {
  const { dir, merge } = deliveredE13();
  const mixed = report(dir, prsFile(dir, { [merge]: '## Wrap-up\nBacklog impact: split E1-3 — pickup slots moved to E1-11\nFollow-ups: none' }));
  assert.equal(mixed.data.syncOnly, false);
  const before = read(dir, '.agents/backlog.md');
  const refused = run('sync', dir, '--from', mixed.file, '--write');
  assert.equal(refused.code, 3, refused.out + refused.err);
  assert.equal(read(dir, '.agents/backlog.md'), before);

  const { file } = report(dir, prsFile(dir));
  rewrite(dir, '.agents/backlog.md', (t) => t.replace('Prices with VAT', 'Prices with VAT shown'));
  const moved = run('sync', dir, '--from', file);
  assert.equal(moved.code, 1, moved.out + moved.err);

  const jira = project({ edit: (d) => rewrite(d, '.agents/backlog.md', (t) => editRow(t, 'E1-4', setCell(JIRA, 'BAK-4'))) });
  landPlan(jira, 'p1.md', 'E1-3');
  landPlan(jira, 'p3.md', 'E1-4', { spec: '.agents/specs/s3.md', code: 'src/confirm.js' });
  const r = report(jira, prsFile(jira));
  assert.equal(r.data.syncOnly, true, JSON.stringify(signals(r.data)));
  const e14 = row(jira, 'E1-4').join(' | ');
  const out = ok(run('sync', jira, '--from', r.file, '--write')).out;
  assert.equal(row(jira, 'E1-3')[STATUS], 'DONE');
  assert.equal(row(jira, 'E1-4').join(' | '), e14);
  assert.ok(out.includes('note: E1-4 (BAK-4)'), out);
  assert.ok(!/check-backlog/.test(out), out);
});

test('an unanalysed code root blocks clean', () => {
  const app = tmp('drift-app-');
  g(app, 'init', '-q', '-b', 'main');
  commit(app, { 'src/a.js': '// a\n' });
  const dir = project({ profile: { ba: { code_repos: [{ name: 'app', path: app }] } } });
  const { data } = report(dir, 'off');
  assert.equal(data.clean, false);
  assert.equal(data.syncOnly, false);
  assert.equal(data.roots.find((r) => r.name === 'app').state, 'refused');
  assert.equal(data.roots.find((r) => r.name === '.').state, 'analysed');
});

test('a Jira-keyed landed row is left unchanged with a note', () => {
  for (const key of ['BAK-3', 'APP2-17 (unverified)']) {
    const { dir, prs } = deliveredE13({ edit: (d) => rewrite(d, '.agents/backlog.md', (t) => editRow(t, 'E1-3', setCell(JIRA, key))) });
    const before = read(dir, '.agents/backlog.md');
    const { file } = report(dir, prs);
    const r = ok(run('sync', dir, '--from', file, '--write'));
    assert.equal(read(dir, '.agents/backlog.md'), before, key);
    assert.ok(r.out.includes(`note: E1-3 (${key.split(' ')[0]}) landed`), r.out);
  }
});

test('a Task delivered by two plans is reported as split in practice', () => {
  const dir = project();
  landPlan(dir, 'p1.md', 'E1-3');
  landPlan(dir, 'p2.md', 'E1-3', { spec: '.agents/specs/s2.md', code: 'src/pay2.js' });
  const { data } = report(dir, prsFile(dir));
  const many = signals(data).filter((s) => s.kind === 'task-many-plans');
  assert.equal(many.length, 1, JSON.stringify(signals(data)));
  assert.deepEqual(many[0].tasks, ['E1-3']);
  assert.deepEqual(many[0].plans, ['.agents/plans/done/p1.md', '.agents/plans/done/p2.md']);
});

test('a clean interval records only the watermark', () => {
  const { dir, prs } = deliveredE13();
  const first = report(dir, prs);
  ok(run('sync', dir, '--from', first.file, '--write'));
  const head = commit(dir, {}, 'sync E1-3');
  const { data } = report(dir, prs);
  assert.deepEqual(signals(data), [], JSON.stringify(signals(data)));
  assert.equal(data.clean, true);
  ok(run('record', dir, '--code-root', '.', '--rev', head));
  assert.deepEqual(status(dir).split('\n').map((l) => l.slice(3)), ['.agents/backlog/drift.json']);
  const wm = JSON.parse(read(dir, '.agents/backlog/drift.json'));
  assert.equal(wm.roots['.'].rev, head);
  commit(dir, {}, 'record the drift watermark');
  const c = ok(run('count', dir));
  assert.ok(c.out.startsWith(`root=. merges=0 records=0 since=${sha7(head)} (watermark)`), c.out);
});

test('qa-open and impact keep an interval from being clean', () => {
  const qaOpen = (opts, after) => {
    const dir = project();
    if (opts === null) landPlan(dir, 'p1.md', 'E1-3', { qa: false });
    else land(dir, { '.agents/plans/done/p1.md': plan('E1-3'), '.agents/specs/s1.md': E13_SPEC, 'src/pay.js': '//\n' }, { qa: { plan: 'p1.md', ...opts }, after });
    const { data } = report(dir, prsFile(dir));
    assert.equal(data.clean, false);
    const s = signals(data).filter((x) => x.kind === 'qa-open');
    assert.equal(s.length, 1, JSON.stringify(signals(data)));
    return s[0].detail;
  };
  assert.match(qaOpen({ unconfirmed: 1 }), /unconfirmed=1/);
  assert.match(qaOpen(null), /qa record missing/);
  assert.match(qaOpen({ markerPlan: 'px.md' }), /invalid — record is for plan px\.md/);
  assert.match(qaOpen({}, { 'src/late.js': '// after the record\n' }), /invalid — state/);

  const { dir, merge } = deliveredE13();
  const impact = report(dir, prsFile(dir, { [merge]: '## Wrap-up\nBacklog impact: split E1-3 — pickup slots moved to E1-11\nFollow-ups: none' })).data;
  assert.ok(signals(impact).some((s) => s.kind === 'impact' && s.detail.includes('split E1-3')), JSON.stringify(signals(impact)));
  assert.equal(impact.clean, false);

  const unknown = project();
  landPlan(unknown, 'p1.md', 'E9-9');
  const u = report(unknown, prsFile(unknown)).data;
  assert.ok(signals(u).some((s) => s.kind === 'untracked' && s.detail.includes('unknown Task E9-9')), JSON.stringify(signals(u)));
  assert.equal(u.clean, false);
});

test('a merge of the line into the branch after the QA record keeps the record valid', () => {
  // The branch records its QA ledger, then merges main (the merge-check resolution), then lands.
  const qaOpenAfterLineMerge = (after) => {
    const dir = project();
    g(dir, 'checkout', '-q', '-b', 'work-line', 'main');
    write(dir, '.agents/plans/done/p1.md', plan('E1-3'));
    write(dir, '.agents/specs/s1.md', E13_SPEC);
    write(dir, 'src/pay.js', '//\n');
    g(dir, 'add', '-A');
    g(dir, 'commit', '-q', '-m', 'deliver E1-3');
    write(dir, '.agents/qa/p1.md', qaRecord(dir, 'p1.md'));
    g(dir, 'add', '-A');
    g(dir, 'commit', '-q', '-m', 'record the QA ledger');
    g(dir, 'checkout', '-q', 'main');
    commit(dir, { 'src/other.js': '// another landing on the line\n' });
    g(dir, 'checkout', '-q', 'work-line');
    g(dir, 'merge', '-q', '--no-ff', 'main', '-m', 'merge main into the branch');
    if (after) commit(dir, after, 'a change after the line merge');
    g(dir, 'checkout', '-q', 'main');
    g(dir, 'merge', '-q', '--no-ff', 'work-line', '-m', 'Merge work-line');
    return signals(report(dir, prsFile(dir)).data).filter((s) => s.kind === 'qa-open');
  };
  assert.deepEqual(qaOpenAfterLineMerge(), []);
  const late = qaOpenAfterLineMerge({ 'src/late.js': '// after the line merge\n' });
  assert.equal(late.length, 1, JSON.stringify(late));
  assert.match(late[0].detail, /invalid — state/);
});

test('a PR closing a Task\'s GitHub issue maps the landing; a bulleted wrap-up is read', () => {
  const dir = project({ edit: (d) => rewrite(d, '.agents/backlog.md', (t) => editRow(t, 'E1-3', setCell(JIRA, '#42'))) });
  const merge = land(dir, { 'src/pay.js': '// pay\n' });
  const prs = (body) => {
    const file = path.join(tmp('drift-prs-'), 'prs.json');
    fs.writeFileSync(file, JSON.stringify([{ merge_commit: merge, number: 7, closes: [42], body }]));
    return file;
  };
  const { data } = report(dir, prs('## Wrap-up\n\n- Backlog impact: none\n- Follow-ups: none\n- Full summary: GitHub issue #42'));
  assert.deepEqual(data.roots[0].landings[0].tasks, ['E1-3']);
  assert.deepEqual(signals(data), [], JSON.stringify(signals(data)));
  assert.equal(data.clean, true);

  const split = report(dir, prs('## Wrap-up\n\n- Backlog impact: split E1-3 — refunds left out\n- Follow-ups: #43')).data;
  assert.ok(signals(split).some((s) => s.kind === 'impact' && s.detail.endsWith('Backlog impact: split E1-3 — refunds left out')), JSON.stringify(signals(split)));
  assert.ok(signals(split).some((s) => s.kind === 'follow-up' && s.detail.endsWith('follow-up #43')), JSON.stringify(signals(split)));

  const missing = report(dir, prs('## Wrap-up\n\n- Follow-ups: none')).data;
  assert.ok(signals(missing).some((s) => s.kind === 'impact' && s.detail === '#7: ## Wrap-up without a Backlog impact: line'), JSON.stringify(signals(missing)));
  const empty = report(dir, prs('## Wrap-up\n\n- Backlog impact:\n- Follow-ups: none')).data;
  assert.ok(signals(empty).some((s) => s.kind === 'impact' && s.detail === '#7: Backlog impact: '), JSON.stringify(signals(empty)));
});

test('a code root keeps its own interval and watermark', () => {
  const bare = tmp('drift-bare-');
  g(bare, 'init', '-q', '--bare', '-b', 'main');
  const seed = tmp('drift-seed-');
  g(seed, 'init', '-q', '-b', 'main');
  const c1 = commit(seed, { 'src/a.js': '// 1\n' });
  g(seed, 'remote', 'add', 'origin', bare);
  g(seed, 'push', '-q', 'origin', 'main');
  const parent = tmp('drift-clone-');
  spawnSync('git', [...GIT, 'clone', '-q', bare, path.join(parent, 'app')]);
  const app = path.join(parent, 'app');
  commit(seed, { 'src/b.js': '// 2\n' });
  commit(seed, { 'src/c.js': '// 3\n' });
  g(seed, 'push', '-q', 'origin', 'main');
  g(app, 'fetch', '-q', 'origin');
  assert.equal(g(app, 'rev-parse', 'main'), c1, 'the local main stays behind');

  const dir = project({ profile: { ba: { code_repos: [{ name: 'app', path: app }] } } });
  const before = ok(run('count', dir)).out;
  assert.ok(before.includes('root=app refused — no watermark'), before);
  ok(run('record', dir, '--code-root', 'app', '--rev', c1));
  const after = ok(run('count', dir)).out;
  assert.ok(after.includes(`root=app merges=2 records=0 since=${sha7(c1)} (watermark)`), after);
});

const SYSTEM = `schema: 1
nodes:
  - id: platform-core
    name: Platform Core
    kind: trunk
  - id: ordering
    name: Ordering
    kind: leaf
    parent: platform-core
    code: [src/orders/**]
`;

test('unmapped implementation paths are reported, record paths are not', () => {
  const dir = project({ edit: (d) => write(d, 'docs/map/system.yaml', SYSTEM) });
  land(dir, { 'src/billing/x.js': '// billing\n' });
  const a = report(dir, prsFile(dir)).data;
  assert.ok(signals(a).some((s) => s.kind === 'unmapped-paths' && s.paths.includes('src/billing/x.js')), JSON.stringify(signals(a)));

  const rec = project({ edit: (d) => write(d, 'docs/map/system.yaml', SYSTEM) });
  land(rec, { '.agents/memory/decisions.md': '# Decisions\n\n- a decision\n' });
  const b = report(rec, prsFile(rec)).data;
  assert.deepEqual(kinds(b), ['decision'], JSON.stringify(signals(b)));
});

// ---------------------------------------------------------------------------------------------
// arch — the architecture reconcile
// ---------------------------------------------------------------------------------------------

const NFR10 = '| NFR-10 | Reliability | orders survive a restart | 0 lost orders after a restart | restart drill | conversation | 2026-02-01 | active |';
const NFR10_MAP = '| `NFR-10` | `AD-2` | |';
/** The new example with NFR-10 added to ## Qualities and the map; `nfr3` sets NFR-3's Status. */
function withNfr10(d, { nfr3 } = {}) {
  rewrite(d, 'docs/architecture.md', (t) => {
    let out = t.replace(/(\| NFR-9 \|[^\n]*\n)/, `$1${NFR10}\n`).replace(/(\| `NFR-9` \|[^\n]*)/, `$1\n${NFR10_MAP}`);
    if (nfr3) out = editRow(out, 'NFR-3', setCell(ARCH_STATUS, nfr3));
    return out;
  });
}
const E1_11_ROW = '| E1-11 | E1 | Orders survive a restart | tech | M | 4 | E1-4 | MUST | — | NFR-10, AD-2 | TODO | — | — |';
const E1_11_BLOCK = `
## E1-11 — Orders survive a restart
> Size M (4) · Scope MUST · Depends on E1-4 · Traces NFR-10, AD-2
**Summary:** Paid orders survive a restart of the application.
**Goal:** no order is lost on a restart.
**In scope:** a restart drill.
**Out of scope:** multi-region failover.
### Acceptance criteria
- **E1-11.AC1** — Given paid orders, when the application restarts, then every paid order is still listed.
`;

test('the architecture reconcile picks up an added quality', () => {
  const dir = project({ edit: (d) => withNfr10(d) });
  const first = archJson(dir);
  assert.deepEqual(first.intents, [{ kind: 'add', nfr: 'NFR-10' }]);
  assert.match(first.digest, /^sha256:[0-9a-f]{12}$/);
  rewrite(dir, '.agents/backlog.md', (t) => t.replace(/(\| E1-10 \|[^\n]*\n)/, `$1${E1_11_ROW}\n`).replace('| one shop | 44 |', '| one shop | 48 |'));
  rewrite(dir, '.agents/backlog/E1-pre-orders.md', (t) => `${t.trimEnd()}\n${E1_11_BLOCK}`);
  assert.deepEqual(archJson(dir).intents, []);
  const c = spawnSync(process.execPath, [CHECK, '--root', dir], { encoding: 'utf8' });
  assert.equal(c.status, 0, c.stdout + c.stderr);
});

test('a superseded quality re-traces unprotected Tasks; protected Tasks stay', () => {
  const dir = project({ edit: (d) => withNfr10(d, { nfr3: 'superseded by NFR-10' }) });
  assert.deepEqual(archJson(dir).intents, [{ kind: 'retrace', target: 'E1-10', from: 'NFR-3', to: 'NFR-10' }]);
  const cand = path.join(tmp('drift-cand-'), 'c');
  buildCandidate(dir, cand);
  ok(run('arch', dir, '--candidate', cand, '--apply'));
  const c = spawnSync(process.execPath, [CHECK, '--root', dir, '--candidate', cand], { encoding: 'utf8' });
  assert.equal(c.status, 0, c.stdout + c.stderr);
  assert.deepEqual(archJson(dir, '--candidate', cand).intents, []);
  assert.ok(fs.readFileSync(path.join(cand, 'backlog/E1-pre-orders.md'), 'utf8').includes('> Size M (4) · Scope MUST · Depends on E1-5 · Traces NFR-10, AD-1'));

  const wip = project({ edit: (d) => { withNfr10(d, { nfr3: 'superseded by NFR-10' }); rewrite(d, '.agents/backlog.md', (t) => editRow(t, 'E1-10', setCell(STATUS, 'WIP'))); } });
  assert.deepEqual(archJson(wip).intents, [{ kind: 'delta-linked', relates: 'E1-10', traces: 'NFR-10' }]);
  const wc = path.join(tmp('drift-cand-'), 'c');
  buildCandidate(wip, wc);
  const rowBefore = fs.readFileSync(path.join(wc, 'backlog.md'), 'utf8');
  const blockBefore = fs.readFileSync(path.join(wc, 'backlog/E1-pre-orders.md'));
  ok(run('arch', wip, '--candidate', wc, '--apply'));
  assert.equal(fs.readFileSync(path.join(wc, 'backlog.md'), 'utf8'), rowBefore);
  assert.deepEqual(fs.readFileSync(path.join(wc, 'backlog/E1-pre-orders.md')), blockBefore);

  // A Task this interval delivered: the candidate holds the sync cells, so it is protected now.
  const delivered = project({ edit: (d) => withNfr10(d, { nfr3: 'superseded by NFR-10' }) });
  const dc = path.join(tmp('drift-cand-'), 'c');
  buildCandidate(delivered, dc);
  rewrite(dc, 'backlog.md', (t) => editRow(t, 'E1-10', (x) => setCell(REF, '.agents/plans/done/p10.md')(setCell(STATUS, 'DONE')(x))));
  assert.deepEqual(archJson(delivered, '--candidate', dc).intents, [{ kind: 'delta-linked', relates: 'E1-10', traces: 'NFR-10' }]);

  const refusedAt = (cand) => { const r = run('arch', dir, '--candidate', cand); assert.equal(r.code, 2, `${cand}: ${r.out}${r.err}`); };
  refusedAt('.agents');
  const link = path.join(tmp('drift-link-'), 'agents');
  fs.symlinkSync(path.join(dir, '.agents'), link);
  refusedAt(link);
});

const X1_ROW = (traces) => `| X-1 | Ops | Restart drill on the hosting side | E1-4 | — | ${traces} | — |`;
/** `## Outside the dev backlog` with row X-1 tracing `traces`, appended to the backlog. */
const withOutside = (d, traces) => rewrite(d, '.agents/backlog.md', (t) => `${t.trimEnd()}\n\n## Outside the dev backlog\n\n| ID | Owner | Item | Needed by | Starts after | Traces | Notes |\n|----|-------|------|-----------|--------------|--------|-------|\n${X1_ROW(traces)}\n`);

test('an outside row covers a quality and is re-traced like an unprotected Task', () => {
  const covered = project({ edit: (d) => { withNfr10(d); withOutside(d, 'NFR-10'); } });
  assert.deepEqual(archJson(covered).intents, []);

  const dir = project({ edit: (d) => { withNfr10(d, { nfr3: 'superseded by NFR-10' }); withOutside(d, 'NFR-3'); } });
  assert.deepEqual(archJson(dir).intents, [
    { kind: 'retrace', target: 'E1-10', from: 'NFR-3', to: 'NFR-10' },
    { kind: 'retrace', target: 'X-1', from: 'NFR-3', to: 'NFR-10' },
  ]);
  const cand = path.join(tmp('drift-cand-'), 'c');
  buildCandidate(dir, cand);
  ok(run('arch', dir, '--candidate', cand, '--apply'));
  assert.ok(read(cand, 'backlog.md').includes(X1_ROW('NFR-10')), read(cand, 'backlog.md'));
  assert.deepEqual(archJson(dir, '--candidate', cand).intents, []);
  const c = spawnSync(process.execPath, [CHECK, '--root', dir, '--candidate', cand], { encoding: 'utf8' });
  assert.equal(c.status, 0, c.stdout + c.stderr);

  // The row is found under the section heading, never by columns: an earlier table with an
  // `Owner` column and an `X-1` row is not the outside table and stays as it was.
  const decoyRow = '| X-1 | Ops | NFR-3 drill noted here |';
  const decoy = project({ edit: (d) => {
    withNfr10(d, { nfr3: 'superseded by NFR-10' });
    rewrite(d, '.agents/backlog.md', (t) => `${t.trimEnd()}\n\n## Handover notes\n\n| ID | Owner | Note |\n|----|-------|------|\n${decoyRow}\n`);
    withOutside(d, 'NFR-3');
  } });
  const dc = path.join(tmp('drift-cand-'), 'c');
  buildCandidate(decoy, dc);
  ok(run('arch', decoy, '--candidate', dc, '--apply'));
  assert.ok(read(dc, 'backlog.md').includes(X1_ROW('NFR-10')), read(dc, 'backlog.md'));
  assert.ok(read(dc, 'backlog.md').includes(`\n${decoyRow}\n`), read(dc, 'backlog.md'));
});

test('a Jira-keyed unstarted Task is left to the command\'s live check', () => {
  const dir = project({ edit: (d) => { withNfr10(d, { nfr3: 'superseded by NFR-10' }); rewrite(d, '.agents/backlog.md', (t) => editRow(t, 'E1-10', setCell(JIRA, 'BAK-10'))); } });
  assert.deepEqual(archJson(dir).intents, [{ kind: 'retrace', target: 'E1-10', from: 'NFR-3', to: 'NFR-10', tracker: 'BAK-10' }]);
  const cand = path.join(tmp('drift-cand-'), 'c');
  buildCandidate(dir, cand);
  const before = fs.readFileSync(path.join(cand, 'backlog.md'), 'utf8');
  ok(run('arch', dir, '--candidate', cand, '--apply'));
  assert.equal(fs.readFileSync(path.join(cand, 'backlog.md'), 'utf8'), before, '--apply skips a tracker intent');

  const gh = project({ edit: (d) => { withNfr10(d, { nfr3: 'superseded by NFR-10' }); rewrite(d, '.agents/backlog.md', (t) => editRow(t, 'E1-10', setCell(JIRA, '#10'))); } });
  assert.deepEqual(archJson(gh).intents, [{ kind: 'retrace', target: 'E1-10', from: 'NFR-3', to: 'NFR-10', tracker: '#10' }]);
  const gc = path.join(tmp('drift-cand-'), 'c');
  buildCandidate(gh, gc);
  const ghBefore = fs.readFileSync(path.join(gc, 'backlog.md'), 'utf8');
  ok(run('arch', gh, '--candidate', gc, '--apply'));
  assert.equal(fs.readFileSync(path.join(gc, 'backlog.md'), 'utf8'), ghBefore, '--apply skips a GitHub-keyed tracker intent');
});

test('a draft architecture produces no intent', () => {
  const variants = [
    (t) => t.replace('**Status:** reviewed', '**Status:** draft'),
    (t) => t.replace(/\*\*Status:\*\* reviewed[^\n]*\n/, ''),
    (t) => t.replace(/\*\*Status:\*\* reviewed[^\n]*\n/, '').replace('## Subdomains', '## Subdomains\n\n**Status:** reviewed'),
  ];
  for (const v of variants) {
    const dir = project({ edit: (d) => { withNfr10(d, { nfr3: 'superseded by NFR-10' }); rewrite(d, 'docs/architecture.md', v); } });
    const r = ok(run('arch', dir));
    assert.ok(r.out.includes('architecture not reviewed — not a source'), r.out);
    assert.deepEqual(archJson(dir).intents, []);
  }
});

test('arch --apply re-traces the meta line of a CRLF Epic file', () => {
  const dir = project({ edit: (d) => { withNfr10(d, { nfr3: 'superseded by NFR-10' }); rewrite(d, '.agents/backlog/E1-pre-orders.md', (t) => t.replace(/\r?\n/g, '\r\n')); } });
  const cand = path.join(tmp('drift-cand-'), 'c');
  buildCandidate(dir, cand);
  ok(run('arch', dir, '--candidate', cand, '--apply'));
  const epic = fs.readFileSync(path.join(cand, 'backlog/E1-pre-orders.md'), 'utf8');
  assert.ok(epic.includes('> Size M (4) · Scope MUST · Depends on E1-5 · Traces NFR-10, AD-1\r\n'), 'the CRLF meta line is re-traced');
  assert.ok(!/[^\r]\n/.test(epic), 'every line keeps its CRLF');
});

test('the legacy retirement is proposed for a pending successor', () => {
  const qualities = (req) => `\n## Qualities\n\n| ID | ISO 25010 characteristic | Requirement | Target | Measured by | Source | Added | Status |\n|---|---|---|---|---|---|---|---|\n| NFR-10 | Performance efficiency | ${req} | p95 < 0.5 s | load test | conversation | 2026-02-01 | active |\n`;
  const legacy = (req) => project({ fixture: 'legacy', edit: (d) => rewrite(d, 'docs/architecture.md', (t) => t.replace('\n## Decisions', `${qualities(req)}\n## Decisions`)) });

  const active = legacy('the order list loads at once (supersedes PRD §6 NFR-3, pending retirement — new target)');
  assert.ok(archJson(active).intents.some((i) => i.kind === 'retire-legacy' && i.prd === 'NFR-3' && i.successor === 'NFR-10'), JSON.stringify(archJson(active).intents));
  const na = legacy('N/A — no longer a target (supersedes PRD §6 NFR-3, pending retirement — dropped)');
  assert.ok(archJson(na).intents.some((i) => i.kind === 'retire-legacy' && i.prd === 'NFR-3' && i.successor === 'NFR-10'), JSON.stringify(archJson(na).intents));

  const cand = path.join(tmp('drift-cand-'), 'c');
  buildCandidate(active, cand);
  rewrite(cand, 'PRD.md', (t) => editRow(t, 'NFR-3', setCell(7, 'superseded by NFR-10 per D-9')));
  const after = archJson(active, '--candidate', cand).intents;
  assert.ok(after.some((i) => i.kind === 'retrace' && i.target === 'E1-10' && i.from === 'NFR-3' && i.to === 'NFR-10'), JSON.stringify(after));
  assert.ok(!after.some((i) => i.kind === 'retire-legacy'), JSON.stringify(after));
  ok(run('arch', active, '--candidate', cand, '--apply'));
  assert.deepEqual(archJson(active, '--candidate', cand).intents.filter((i) => i.kind === 'retrace' || i.kind === 'drop-trace'), []);
});

test('the kind check covers architecture ids only; a register id may move to another kind', () => {
  // prd-template.md allows `(superseded by X-m per D-k)` on a G-n / R-n line: no new error.
  const register = project({ fixture: 'legacy', edit: (d) => rewrite(d, 'docs/PRD.md', (t) => t.replace(/(- \*\*G-1\*\*[^\n]*\n)/, '$1- **G-2** — (superseded by R-1 per D-1) Customers order by phone · Added: v1.0\n')) });
  const ok1 = spawnSync(process.execPath, [CHECK, '--root', register], { encoding: 'utf8' });
  assert.ok(!/G-2: superseded by R-1, a different kind/.test(ok1.stdout + ok1.stderr), ok1.stdout + ok1.stderr);
  const arch = project({ edit: (d) => rewrite(d, 'docs/architecture.md', (t) => editRow(t, 'AD-2', setCell(ARCH_STATUS, 'superseded by NFR-1'))) });
  const bad = spawnSync(process.execPath, [CHECK, '--root', arch], { encoding: 'utf8' });
  assert.match(bad.stdout + bad.stderr, /AD-2: superseded by NFR-1, a different kind/);
});

test('arch applies the kind rule to architecture ids only, as the checker does', () => {
  // A PRD §6 NFR-n may name a successor of another kind (prd-template.md: superseded by X-m).
  const dir = project({ fixture: 'legacy', edit: (d) => rewrite(d, 'docs/PRD.md', (t) => editRow(t, 'NFR-3', setCell(7, 'superseded by R-1 per D-1'))) });
  const a = archJson(dir);
  assert.ok(!(a.errors ?? []).some((e) => /a different kind/.test(e)), JSON.stringify(a));
  const { data } = report(dir, prsFile(dir));
  assert.ok(!signals(data).some((s) => /a different kind/.test(s.detail)), JSON.stringify(signals(data)));
});

test('a successor chain resolves to its terminal row', () => {
  const AD4 = '| AD-4 | Ordering | data ownership | continuous backup | every order write | a lost paid order | Write before confirming. | superseded by AD-5 | `NFR-1` |';
  const AD5 = (st) => `| AD-5 | Ordering | data ownership | replicated store | every order write | a lost paid order | Write before confirming. | ${st} | \`NFR-1\` |`;
  const chain = (ad5) => project({ edit: (d) => rewrite(d, 'docs/architecture.md', (t) => editRow(t, 'AD-2', setCell(ARCH_STATUS, 'superseded by AD-4')).replace(/(\| AD-3 \|[^\n]*\n)/, `$1${AD4}\n${AD5(ad5)}\n`)) });
  assert.deepEqual(archJson(chain('active')).intents, [{ kind: 'retrace', target: 'E1-8', from: 'AD-2', to: 'AD-5' }]);
  const cycle = run('arch', chain('superseded by AD-4'), '--json');
  const data = JSON.parse(cycle.out);
  assert.deepEqual(data.intents, []);
  assert.ok(data.errors.some((e) => /cycle/.test(e)), JSON.stringify(data.errors));
});

test('a broken successor chain keeps the interval from being clean', () => {
  const AD4 = '| AD-4 | Ordering | data ownership | continuous backup | every order write | a lost paid order | Write before confirming. | superseded by AD-2 | `NFR-1` |';
  const dir = project({ edit: (d) => rewrite(d, 'docs/architecture.md', (t) => editRow(t, 'AD-2', setCell(ARCH_STATUS, 'superseded by AD-4')).replace(/(\| AD-3 \|[^\n]*\n)/, `$1${AD4}\n`)) });
  const { data } = report(dir, prsFile(dir));
  assert.equal(data.clean, false);
  assert.ok(signals(data).some((s) => s.kind === 'architecture' && /^architecture error: .*cycle/.test(s.detail)), JSON.stringify(signals(data)));
});

test('a delta-linked Task is proposed once, and only for a successor no row traces', () => {
  const protectedE111 = E1_11_ROW.replace('NFR-10, AD-2 | TODO', 'NFR-3, AD-2 | WIP');
  const both = project({ edit: (d) => { withNfr10(d, { nfr3: 'superseded by NFR-10' }); rewrite(d, '.agents/backlog.md', (t) => editRow(t, 'E1-10', setCell(STATUS, 'WIP')).replace(/(\| E1-10 \|[^\n]*\n)/, `$1${protectedE111}\n`)); } });
  assert.deepEqual(archJson(both).intents, [{ kind: 'delta-linked', relates: 'E1-10', traces: 'NFR-10' }]);
  const covered = project({ edit: (d) => { withNfr10(d, { nfr3: 'superseded by NFR-10' }); rewrite(d, '.agents/backlog.md', (t) => editRow(t, 'E1-10', setCell(STATUS, 'WIP')).replace(/(\| E1-10 \|[^\n]*\n)/, `$1${E1_11_ROW}\n`)); } });
  assert.deepEqual(archJson(covered).intents, []);
});

test('a commit message naming a Task\'s tracker key maps the landing', () => {
  const dir = project({ edit: (d) => rewrite(d, '.agents/backlog.md', (t) => editRow(editRow(t, 'E1-3', setCell(JIRA, 'BAK-3')), 'E1-4', setCell(JIRA, '#44'))) });
  land(dir, { 'src/pay.js': '// pay\n' }, { msg: 'take the card payment (BAK-3)' });
  commit(dir, { 'src/confirm.js': '// confirm\n' }, 'send the confirmation, closes #44');
  const { data } = report(dir, prsFile(dir));
  assert.deepEqual(data.roots[0].landings.map((l) => l.tasks), [['E1-3'], ['E1-4']]);
  assert.ok(!signals(data).some((s) => s.kind === 'untracked'), JSON.stringify(signals(data)));
});

test('a watermark that is not an ancestor is refused', () => {
  const dir = project();
  g(dir, 'checkout', '-q', '--orphan', 'other');
  const stray = commit(dir, { 'x.txt': 'x\n' }, 'an unrelated commit');
  g(dir, 'checkout', '-q', '-f', 'main');
  const r = run('record', dir, '--code-root', '.', '--rev', stray);
  assert.equal(r.code, 3, r.out + r.err);
  assert.ok(r.err.includes('record --code-root . --rev'), r.err);
});

/** A copy of the lib whose team-pr.sh is `script` (no gh call); `{ lib, report(dir, prs) }`. */
function fakePrLib(script) {
  const lib = path.join(fs.realpathSync(tmp('drift-fakepr-')), 'lib');
  fs.cpSync(LIB, lib, { recursive: true, filter: (src) => path.basename(src) !== 'tests' });
  fs.writeFileSync(path.join(lib, 'team-pr.sh'), script);
  return (dir, prs) => {
    const file = path.join(tmp('drift-report-'), 'r.json');
    ok((() => {
      const r = spawnSync(process.execPath, [path.join(lib, 'backlog-drift.mjs'), 'report', '--root', dir, '--json', '--out', file, '--prs', prs], { encoding: 'utf8', cwd: dir });
      return { code: r.status, out: r.stdout, err: r.stderr };
    })());
    return JSON.parse(fs.readFileSync(file, 'utf8'));
  };
}

/** A code repo `app` (main, watermark c1) with one merge titled `Merge pull request #12 …`, and a records project whose E1-3 is `#12`. */
function codeRootProject() {
  const app = fs.realpathSync(tmp('drift-app-'));
  g(app, 'init', '-q', '-b', 'main');
  const c1 = commit(app, { 'src/a.js': '// 1\n' });
  const merge = land(app, { 'src/x.js': '// x\n' }, { mergeMsg: 'Merge pull request #12 from org/feature' });
  const dir = project({
    profile: { ba: { code_repos: [{ name: 'app', path: app }] } },
    edit: (d) => rewrite(d, '.agents/backlog.md', (t) => editRow(t, 'E1-3', setCell(JIRA, '#12'))),
  });
  ok(run('record', dir, '--code-root', 'app', '--rev', c1));
  return { dir, app, merge };
}
const appSignals = (data) => (data.roots.find((r) => r.name === 'app')?.signals ?? []);

test('a #n in a code repo\'s merge subject is that repo\'s PR, never a records Task', () => {
  const { dir } = codeRootProject();
  const { data } = report(dir, 'off');
  const app = data.roots.find((r) => r.name === 'app');
  assert.deepEqual(app.landings.map((l) => l.tasks), [[]], JSON.stringify(app.landings));
  assert.ok(appSignals(data).some((s) => s.kind === 'untracked'), JSON.stringify(appSignals(data)));
});

test('a failed merged list still resolves the PR from the subject and reads its body', () => {
  const dir = project();
  land(dir, {
    '.agents/plans/done/p1.md': plan('E1-3'),
    '.agents/specs/s1.md': E13_SPEC,
    'src/pay.js': '// p1\n',
  }, { qa: { plan: 'p1.md' }, mergeMsg: 'Merge pull request #7 from org/pay' });
  const reportFake = fakePrLib([
    '#!/usr/bin/env bash',
    'case "$1" in',
    '  merged) echo "more than 200 merged PRs" >&2; exit 4 ;;',
    '  body-get) [ "$2" = 7 ] || exit 1; printf \'## Wrap-up\\nBacklog impact: split E1-3 — refunds left out\\nFollow-ups: none\\n\'; exit 0 ;;',
    'esac',
    'exit 2',
    '',
  ].join('\n'));
  const data = reportFake(dir, 'auto');
  assert.ok(!signals(data).some((s) => s.kind === 'impact unread'), JSON.stringify(signals(data)));
  assert.ok(signals(data).some((s) => s.kind === 'impact' && s.detail === '#7: Backlog impact: split E1-3 — refunds left out'), JSON.stringify(signals(data)));
});

/** The E1-3 landing merged as `Merge pull request #7`, and a fake team-pr.sh with this `merged` arm. */
function mergedArmReport(mergedArm, bodyLog) {
  const dir = project();
  land(dir, {
    '.agents/plans/done/p1.md': plan('E1-3'),
    '.agents/specs/s1.md': E13_SPEC,
    'src/pay.js': '// p1\n',
  }, { qa: { plan: 'p1.md' }, mergeMsg: 'Merge pull request #7 from org/pay' });
  const reportFake = fakePrLib([
    '#!/usr/bin/env bash',
    'case "$1" in',
    `  ${mergedArm}`,
    `  body-get) ${bodyLog ? `echo "$*" >> '${bodyLog}'; ` : ''}[ "$2" = 7 ] || exit 1; printf '## Wrap-up\\nBacklog impact: split E1-3 — refunds left out\\nFollow-ups: none\\n'; exit 0 ;;`,
    'esac',
    'exit 2',
    '',
  ].join('\n'));
  return reportFake(dir, 'auto');
}
const SUBJECT_IMPACT = '#7: Backlog impact: split E1-3 — refunds left out';

test('a not-offered merged reads as no PR read and calls no body-get', () => {
  const log = path.join(fs.realpathSync(tmp('drift-bodylog-')), 'calls');
  const data = mergedArmReport('merged) echo "error: not offered — teams.pr_provider=none: the PR layer is off" >&2; exit 5 ;;', log);
  assert.ok(signals(data).some((s) => s.kind === 'impact unread' && s.detail === 'provider has no PR read (teams.pr_provider=none: the PR layer is off)'), JSON.stringify(signals(data)));
  assert.ok(!fs.existsSync(log), 'body-get was called');
});

test('a merged exit 5 without the marker keeps the subject fallback', () => {
  const data = mergedArmReport('merged) echo "jq: error: boom" >&2; exit 5 ;;');
  assert.ok(signals(data).some((s) => s.kind === 'impact' && s.detail === SUBJECT_IMPACT), JSON.stringify(signals(data)));
});

test('a merged exit 2 keeps the subject fallback', () => {
  const data = mergedArmReport('merged) echo "error: origin acme/x is not teams.github.repo acme/y" >&2; exit 2 ;;');
  assert.ok(signals(data).some((s) => s.kind === 'impact' && s.detail === SUBJECT_IMPACT), JSON.stringify(signals(data)));
});

test('a marker that is not the last stderr line keeps the subject fallback', () => {
  const data = mergedArmReport('merged) echo "error: not offered — x" >&2; echo "" >&2; exit 5 ;;');
  assert.ok(signals(data).some((s) => s.kind === 'impact' && s.detail === SUBJECT_IMPACT), JSON.stringify(signals(data)));
});

test('a code root reads its PRs from a --prs file and is never clean under an unread auto', () => {
  const { dir, merge } = codeRootProject();
  const file = path.join(tmp('drift-prs-'), 'prs.json');
  fs.writeFileSync(file, JSON.stringify([{ merge_commit: merge, number: 12, body: '## Wrap-up\nBacklog impact: split E1-3 — refunds left out\nFollow-ups: none' }]));
  const fromFile = report(dir, file).data;
  assert.ok(appSignals(fromFile).some((s) => s.kind === 'impact' && s.detail === '#12: Backlog impact: split E1-3 — refunds left out'), JSON.stringify(appSignals(fromFile)));

  const auto = fakePrLib('#!/usr/bin/env bash\n[ "$1" = merged ] && { echo "[]"; exit 0; }\nexit 1\n')(dir, 'auto');
  const unresolved = appSignals(auto).filter((s) => s.kind === 'pr unresolved');
  assert.equal(unresolved.length, 1, JSON.stringify(appSignals(auto)));
  assert.equal(unresolved[0].landing, merge);
  assert.match(unresolved[0].detail, /^pr unresolved — PRs of app not read/);
  assert.equal(auto.clean, false);
});
