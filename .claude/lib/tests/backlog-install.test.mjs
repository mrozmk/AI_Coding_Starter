// Tests of the adoption install transaction (#469): backlog-install.mjs snapshot / manifest / discard /
// install / recover on scratch copies of the fixtures/adoption-slice pilot, and the pilot publish end to
// end with jira-adopt.mjs. Every case spawns the real CLIs; the steps /update-backlog's text owns (the
// Phase 6 copy, the Phase 3 quality edits, the PRD D-n) are done here as the command names them.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { splitCells as cells } from '../backlog-check.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const LIB = path.resolve(HERE, '..');
const FIX = path.join(HERE, 'fixtures', 'adoption-slice');
const R = (rel) => path.join(FIX, rel);
const STAGE_REL = '.agents/backlog/adoption/PAY-7.md';
const PENDING_REL = '.agents/.pending-update';
const MANIFEST_REL = `${PENDING_REL}/manifest.json`;
const BACKLOG = '.agents/backlog.md';
const ADOPTION = '.agents/backlog/adoption.md';
const ORDER = ['docs/PRD.md', '.agents/backlog/E1-payments.md', '.agents/backlog/E2-quality-upkeep.md', BACKLOG, ADOPTION, STAGE_REL];

const spawn = (script, args) => spawnSync(process.execPath, [script, ...args], { cwd: LIB, encoding: 'utf8' });
const adopt = (...args) => spawn('jira-adopt.mjs', args);
const install = (...args) => spawn('backlog-install.mjs', args);
const checker = (dir, ...args) => spawn('backlog-check.mjs', ['--root', dir, ...args]);
const both = (r) => r.stdout + r.stderr;
const ok = (r) => { assert.equal(r.status, 0, both(r)); return r; };
const fails = (r, code, line) => { assert.equal(r.status, code, `${line}\n${both(r)}`); assert.ok(r.stderr.includes(line), `${line}\n${both(r)}`); };
const scratch = () => fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'backlog-install-')));
const read = (f) => fs.readFileSync(f, 'utf8');
const sha = (f) => (fs.existsSync(f) ? crypto.createHash('sha256').update(fs.readFileSync(f)).digest('hex') : 'absent');
const P = (dir, rel) => path.join(dir, rel);
const edit = (dir, rel, fn) => fs.writeFileSync(P(dir, rel), fn(read(P(dir, rel))));
const FILLED = () => read(R('stage-filled.md'));
const line =(md, id) => md.split('\n').find((l) => l.startsWith(`| ${id} |`));
const cell = (md, id, col) => {
  const lines = md.split('\n');
  const head = cells(lines.find((l) => l.startsWith('| ID | Epic | Task') || (/^E\d+$/.test(id) && l.startsWith('| Epic | Title'))));
  return cells(line(md, id))[head.indexOf(col)];
};
/** `md` with the `col` cell of row `id` (Task table or Epic map) set to `value`. */
function setCell(md, id, col, value) {
  const lines = md.split('\n');
  const head = cells(lines.find((l) => (/^E\d+$/.test(id) ? l.startsWith('| Epic | Title') : l.startsWith('| ID | Epic | Task'))));
  return lines.map((l) => { if (!l.startsWith(`| ${id} |`)) return l; const c = cells(l); c[head.indexOf(col)] = value; return `| ${c.join(' | ')} |`; }).join('\n');
}
/** The staging text with the Candidates row `key` given the `set` cells. */
function setRow(text, key, set) {
  const lines = text.split('\n');
  const h = lines.findIndex((l) => l.startsWith('| Key | Id | Jira type'));
  const head = cells(lines[h]);
  return lines.map((l, i) => {
    if (i <= h + 1 || !l.startsWith(`| ${key} |`)) return l;
    const c = cells(l);
    for (const [k, v] of Object.entries(set)) c[head.indexOf(k)] = v;
    return `| ${c.join(' | ')} |`;
  }).join('\n');
}

function copy() {
  const dir = scratch();
  fs.cpSync(R('repo'), dir, { recursive: true });
  return dir;
}
const setOwner = (dir, owner) => fs.writeFileSync(P(dir, '.claude/project-profile.json'), JSON.stringify({ workflow: { backlog_source: owner } }));
const staged = (dir, text = FILLED()) => { fs.mkdirSync(P(dir, '.agents/backlog/adoption'), { recursive: true }); fs.writeFileSync(P(dir, STAGE_REL), text); };

const snapshot = (dir) => { const out = path.join(scratch(), 'snapshot.json'); ok(install('snapshot', '--root', dir, '--stage', P(dir, STAGE_REL), '--out', out)); return out; };
const verify = (dir, batch = 'fresh/batch-1') => adopt('verify', '--root', dir, '--stage', P(dir, STAGE_REL),
  '--batch', R(`${batch}-state.json`), '--page', R(`${batch}.json`), '--members', R('fresh/members-state.json'), '--page', R('fresh/members.json'),
  '--context', R('fresh/context-ops-state.json'), '--page', R('fresh/context-ops.json'), '--types', R('reads/types.json'),
  '--out', P(dir, `${PENDING_REL}/adoption-verified.json`));
/** Phase 6 as update-backlog.md words it: PRD.md, backlog.md and a full copy of every Epic file — no receipt, no adoption.md (build writes those). */
function candidateSet(dir, prd = R('prd-candidate.md')) {
  const pend = P(dir, PENDING_REL);
  fs.copyFileSync(P(dir, BACKLOG), path.join(pend, 'backlog.md'));
  fs.mkdirSync(path.join(pend, 'backlog'), { recursive: true });
  for (const n of fs.readdirSync(P(dir, '.agents/backlog')).filter((x) => /^E\d+-.+\.md$/.test(x))) fs.copyFileSync(P(dir, `.agents/backlog/${n}`), path.join(pend, 'backlog', n));
  fs.copyFileSync(prd, path.join(pend, 'PRD.md'));
}
/** The `stage` call on the saved reads. */
const stage = (dir) => adopt('stage', '--root', dir, '--slice', R('reads/slice.json'), '--types', R('reads/types.json'), '--state', R('reads/children-state.json'),
  '--page', R('reads/children-1.json'), '--on', '2026-12-15', '--out', P(dir, STAGE_REL));
const build = (dir) => adopt('build', '--root', dir, '--stage', P(dir, STAGE_REL), '--verified', P(dir, `${PENDING_REL}/adoption-verified.json`),
  '--candidate', P(dir, PENDING_REL), '--on', '2026-12-15', '--dn', 'D-2');
/** Phase 3: the closing audit and the last upkeep occurrences wait for the new sink E1-4; the Scope rev follows the PRD. */
function phase3(dir, rev = 'v1.2') {
  edit(dir, `${PENDING_REL}/backlog.md`, (md) => {
    let m = md.replace('**Scope rev:** v1.1', `**Scope rev:** ${rev}`);
    for (const id of ['E2-1', 'E2-4', 'E2-5']) m = setCell(m, id, 'Depends on', `${cell(m, id, 'Depends on')}, E1-4`);
    return m;
  });
  ok(checker(dir, '--candidate', PENDING_REL, '--adoption', '--write'));
}
const manifest = (dir, snap, ...extra) => install('manifest', '--root', dir, '--stage', P(dir, STAGE_REL), '--originals', snap, ...extra);
/** A copy with a validated candidate set, before its manifest: `{ dir, snap }`. */
function prepared({ text = FILLED(), prd, rev, before } = {}) {
  const dir = copy();
  if (before) before(dir);
  staged(dir, text);
  const snap = snapshot(dir);
  ok(verify(dir));
  candidateSet(dir, prd);
  ok(build(dir));
  phase3(dir, rev);
  return { dir, snap };
}
/** A copy with a validated candidate set and its manifest: `{ dir, snap, m }`. */
function pending({ afterBuild, ...opts } = {}) {
  const { dir, snap } = prepared(opts);
  if (afterBuild) afterBuild(dir);
  ok(manifest(dir, snap));
  return { dir, snap, m: JSON.parse(read(P(dir, MANIFEST_REL))) };
}
const targetsAre = (dir, m, key) => m.targets.every((t) => sha(P(dir, t.path)) === t[key]);
const installed = (dir) => ORDER.map((p) => sha(P(dir, p)));
/** The first `k` targets of the install order installed by hand, the next one's temp file left behind. */
function cut(dir, m, k) {
  const byPath = new Map(m.targets.map((t) => [t.path, t]));
  ORDER.slice(0, k).forEach((p) => fs.copyFileSync(P(dir, `${PENDING_REL}/${byPath.get(p).from}`), P(dir, p)));
  if (k < ORDER.length) fs.writeFileSync(P(dir, `${ORDER[k]}.tmp.123`), 'half');
}
const writeManifest = (dir, fn) => edit(dir, MANIFEST_REL, (j) => JSON.stringify(fn(JSON.parse(j)), null, 2));

// ---------------------------------------------------------------------------------------------
// manifest / discard
// ---------------------------------------------------------------------------------------------

test('manifest: refuses an incomplete or ambiguous target set and discard keeps a touched candidate', () => {
  const { dir: a, snap } = prepared();
  fs.rmSync(P(a, `${PENDING_REL}/backlog/adoption/PAY-7.md`));
  fails(manifest(a, snap), 1, 'missing target backlog/adoption/PAY-7.md');
  assert.ok(!fs.existsSync(P(a, MANIFEST_REL)));

  const { dir, m } = pending();
  const before = installed(dir);
  writeManifest(dir, (x) => ({ ...x, targets: [...x.targets, x.targets[0]] }));
  fails(install('install', '--root', dir), 1, 'two targets on docs/PRD.md');
  assert.deepEqual(installed(dir), before);
  writeManifest(dir, () => ({ ...m, targets: m.targets.map((t) => (t.from === 'PRD.md' ? { ...t, path: 'docs/OTHER.md' } : t)) }));
  fails(install('install', '--root', dir), 1, 'target PRD.md does not map to docs/OTHER.md');
  assert.deepEqual(installed(dir), before);
  writeManifest(dir, () => m);
  cut(dir, m, 1);
  fails(install('discard', '--root', dir), 1, 'docs/PRD.md is installed — run recover instead');
  assert.ok(fs.existsSync(P(dir, PENDING_REL)));

  const fresh = pending();
  ok(install('discard', '--root', fresh.dir));
  assert.ok(!fs.existsSync(P(fresh.dir, PENDING_REL)));
});

test('manifest: originals come from the Phase 2 snapshot and only verified bindings pass', () => {
  const { dir: changed, snap } = prepared();
  edit(changed, BACKLOG, (md) => `${md}\n`);
  fails(manifest(changed, snap), 1, '.agents/backlog.md changed since Phase 2 — re-run /update-backlog');

  const bind = (fn, key) => {
    const { dir, snap: s } = prepared();
    fn(dir);
    fails(manifest(dir, s), 1, `unverified binding change: ${key}`);
    assert.ok(!fs.existsSync(P(dir, MANIFEST_REL)));
  };
  bind((dir) => {
    edit(dir, `${PENDING_REL}/backlog.md`, (md) => setCell(md, 'E1-1', 'Jira', 'PAY-99'));
    edit(dir, `${PENDING_REL}/backlog/adoption.md`, (md) => md.replace('| E1-4 | PAY-10 | 2026-12-15 |', '| E1-4 | PAY-10 | 2026-12-15 |\n| E1-1 | PAY-99 | 2026-12-15 |'));
  }, 'PAY-99');
  bind((dir) => edit(dir, `${PENDING_REL}/backlog/adoption/PAY-7.md`, (md) => md.replace('| PAY-8 | 10008 | E1-3 | D-2 |', '| PAY-8 | 10008 | E1-9 | D-2 |')), 'PAY-8');
  // A verified binding the candidate lost is named by its key, not by the Task it binds.
  bind((dir) => edit(dir, `${PENDING_REL}/backlog.md`, (md) => setCell(md, 'E1-3', 'Jira', '—')), 'PAY-8');
  // A verified Task whose cell, agreement row and receipt row are all gone keeps no binding to compare.
  bind((dir) => {
    edit(dir, `${PENDING_REL}/backlog.md`, (md) => setCell(md, 'E1-3', 'Jira', '—'));
    edit(dir, `${PENDING_REL}/backlog/adoption.md`, (md) => md.replace('| E1-3 | PAY-8 | 2026-12-15 |\n', ''));
    edit(dir, `${PENDING_REL}/backlog/adoption/PAY-7.md`, (md) => md.replace('| PAY-8 | 10008 | E1-3 | D-2 |\n', ''));
  }, 'PAY-8');

  const after = path.join(scratch(), 'after.json');
  fs.writeFileSync(after, JSON.stringify([{ action: 'record', mode: 'structure' }]));
  const { dir, snap: s2 } = pending();
  fs.writeFileSync(P(dir, `${PENDING_REL}/mockups.json`), '[]');
  ok(manifest(dir, s2, '--after', after));
  const m = JSON.parse(read(P(dir, MANIFEST_REL)));
  assert.deepEqual(m.targets.map((t) => t.path).sort(), [...ORDER].sort());
  assert.deepEqual(m.after, [{ action: 'record', mode: 'structure' }]);
  assert.deepEqual(m.adoption, { stage: STAGE_REL });
  assert.equal(m.targets.find((t) => t.from === 'backlog.md').original, JSON.parse(read(s2)).files[BACKLOG]);

  const { dir: noPrd, snap: s3 } = prepared();
  fs.rmSync(P(noPrd, `${PENDING_REL}/PRD.md`));
  fails(manifest(noPrd, s3), 1, 'missing target PRD.md');

  const before = installed(dir);
  writeManifest(dir, (x) => ({ ...x, targets: x.targets.filter((t) => t.from !== 'PRD.md') }));
  fails(install('install', '--root', dir), 1, 'missing target PRD.md');
  fails(install('recover', '--root', dir), 1, 'missing target PRD.md');
  assert.deepEqual(installed(dir), before);

  const inside = copy();
  staged(inside);
  const r = install('snapshot', '--root', inside, '--stage', P(inside, STAGE_REL), '--out', P(inside, 'snap.json'));
  fails(r, 2, '--out must be outside the repository');
  assert.ok(!fs.existsSync(P(inside, 'snap.json')));
});

test("manifest: another slice's installed receipt is no binding change", () => {
  const other = FILLED().replace('# Adoption stage: PAY-7', '# Adoption stage: OPS-1').replace('**Published:** —', '**Published:** D-1')
    .replace('|-----|----|-----|-----|\n', '|-----|----|-----|-----|\n| OPS-2 | 30002 | E1-1 | D-1 |\n');
  const { dir, m } = pending({ before: (d) => { fs.mkdirSync(P(d, '.agents/backlog/adoption'), { recursive: true }); fs.writeFileSync(P(d, '.agents/backlog/adoption/OPS-1.md'), other); } });
  assert.ok(!fs.existsSync(P(dir, `${PENDING_REL}/backlog/adoption/OPS-1.md`)));
  assert.ok(!m.targets.some((t) => t.path.endsWith('OPS-1.md')));
});

// ---------------------------------------------------------------------------------------------
// install
// ---------------------------------------------------------------------------------------------

test('install: installs every target in order and the checker passes', () => {
  const { dir, m } = pending();
  const r = ok(install('install', '--root', dir));
  assert.ok(r.stdout.includes('installed 6 target(s)'), both(r));
  assert.ok(targetsAre(dir, m, 'candidate'));
  ok(checker(dir));
  const ids = JSON.parse(ok(checker(dir, '--next-ids', 'E1-3')).stdout);
  assert.equal(ids.tasks['E1-3'].adopted.key, 'PAY-8');
});

test('install: a damaged candidate stops before any replacement', () => {
  const { dir } = pending();
  const before = installed(dir);
  edit(dir, `${PENDING_REL}/backlog.md`, (md) => md.replace('Checkout retries', 'Checkout retrieS'));
  fails(install('install', '--root', dir), 1, 'damaged candidate: backlog.md');
  assert.deepEqual(installed(dir), before);
});

test('install: a target changed during the run stops it', () => {
  const { dir } = pending();
  edit(dir, ADOPTION, (md) => md.replace('Client PO', 'Client P.O.'));
  const before = installed(dir);
  fails(install('install', '--root', dir), 1, 'changed during the run: .agents/backlog/adoption.md');
  assert.deepEqual(installed(dir), before);
});

test('install: adoption targets outside an adoption run are refused', () => {
  const { dir } = pending();
  const before = installed(dir);
  writeManifest(dir, ({ adoption, ...rest }) => rest);
  fails(install('install', '--root', dir), 2, 'adoption targets need an adoption run');
  assert.deepEqual(installed(dir), before);
});

// ---------------------------------------------------------------------------------------------
// recover
// ---------------------------------------------------------------------------------------------

test('recover: an interrupted install rolls forward to the candidate state', () => {
  for (let k = 1; k <= 5; k += 1) {
    const { dir, m } = pending();
    cut(dir, m, k);
    const r = ok(install('recover', '--root', dir));
    assert.match(r.stdout, /^rolled-forward \d+ target\(s\) — finish from Phase 8 step 6$/m, `k=${k} ${both(r)}`);
    assert.ok(targetsAre(dir, m, 'candidate'), `k=${k}`);
    assert.ok(!fs.existsSync(P(dir, `${ORDER[k]}.tmp.123`)), `k=${k}`);
    ok(checker(dir));
  }
  const zero = pending();
  cut(zero.dir, zero.m, 0);
  assert.match(ok(install('recover', '--root', zero.dir)).stdout, /^untouched — discard or redo$/m);
  const all = pending();
  cut(all.dir, all.m, 6);
  assert.match(ok(install('recover', '--root', all.dir)).stdout, /^installed — finish from Phase 8 step 6$/m);
});

test('recover: rolls forward even when the installed adoption.md fails its own validation', () => {
  const { dir, m } = pending();
  fs.copyFileSync(P(dir, `${PENDING_REL}/backlog/adoption.md`), P(dir, ADOPTION));
  assert.notEqual(checker(dir).status, 0, 'adoption.md ahead of the Task table is invalid on its own');
  const r = ok(install('recover', '--root', dir));
  assert.match(r.stdout, /^rolled-forward /m);
  assert.ok(targetsAre(dir, m, 'candidate'));
  ok(checker(dir));
});

test('recover: a damaged pending candidate or a changed architecture is handled before the checker', () => {
  const a = pending();
  cut(a.dir, a.m, 2);
  const before = installed(a.dir);
  edit(a.dir, `${PENDING_REL}/backlog.md`, (md) => md.replace('Checkout retries', 'Checkout retrieS'));
  fails(install('recover', '--root', a.dir), 1, 'damaged candidate: backlog.md');
  assert.deepEqual(installed(a.dir).slice(0, 2), before.slice(0, 2));
  assert.deepEqual(installed(a.dir), before);

  const arch = (dir) => fs.writeFileSync(P(dir, 'docs/architecture.md'), '# Architecture\n');
  const b = pending({ before: arch });
  assert.deepEqual(b.m.inputs.map((i) => i.path), ['docs/architecture.md']);
  edit(b.dir, 'docs/architecture.md', (md) => `${md}changed\n`);
  cut(b.dir, b.m, 2);
  const r = ok(install('recover', '--root', b.dir));
  assert.match(r.stdout, /^rolled-forward \d+ target\(s\) — architecture changed: close, then the architecture reconcile$/m);
  assert.ok(targetsAre(b.dir, b.m, 'candidate'));
  const c = pending({ before: arch });
  edit(c.dir, 'docs/architecture.md', (md) => `${md}changed\n`);
  fails(install('recover', '--root', c.dir), 1, 'architecture changed — discard and re-run /update-backlog');
  assert.ok(fs.existsSync(P(c.dir, PENDING_REL)));
});

test('recover: an unexpected target stops it naming the target', () => {
  const { dir } = pending();
  edit(dir, '.agents/backlog/E1-payments.md', (md) => `${md}\nedited by hand\n`);
  const before = installed(dir);
  fails(install('recover', '--root', dir), 1, 'unexpected: .agents/backlog/E1-payments.md');
  assert.deepEqual(installed(dir), before);
});

test('install and recover: a non-local plan owner refuses and keeps the pending directory', () => {
  const a = pending();
  setOwner(a.dir, 'none');
  fails(install('install', '--root', a.dir), 1, 'plan owner');
  assert.ok(fs.existsSync(P(a.dir, PENDING_REL)));
  for (const k of [0, 2, 6]) {
    const x = pending();
    cut(x.dir, x.m, k);
    setOwner(x.dir, 'none');
    const before = installed(x.dir);
    fails(install('recover', '--root', x.dir), 1, 'plan owner');
    assert.ok(fs.existsSync(P(x.dir, PENDING_REL)), `k=${k}`);
    assert.deepEqual(installed(x.dir), before, `k=${k}`);
  }
  const f = pending();
  cut(f.dir, f.m, 2);
  fs.writeFileSync(P(f.dir, '.agents/backlog.md.tmp.backup'), 'mine');
  ok(install('recover', '--root', f.dir));
  assert.equal(read(P(f.dir, '.agents/backlog.md.tmp.backup')), 'mine');
});

// ---------------------------------------------------------------------------------------------
// containment
// ---------------------------------------------------------------------------------------------

test('stage and build: a symlinked adoption directory is refused', () => {
  const dir = copy();
  const outside = scratch();
  fs.symlinkSync(outside, P(dir, '.agents/backlog/adoption'));
  fails(stage(dir), 2, '.agents/backlog/adoption/PAY-7.md resolves outside the repo');
  assert.deepEqual(fs.readdirSync(outside), []);

  const b = copy();
  staged(b);
  ok(verify(b));
  candidateSet(b);
  const target = scratch();
  fs.rmSync(P(b, `${PENDING_REL}/backlog/adoption`), { recursive: true, force: true });
  fs.symlinkSync(target, P(b, `${PENDING_REL}/backlog/adoption`));
  fails(build(b), 2, 'resolves outside the repo');
  assert.deepEqual(fs.readdirSync(target), []);
});

// ---------------------------------------------------------------------------------------------
// the pilot, end to end
// ---------------------------------------------------------------------------------------------

const AUTHOR = ['Disposition', 'Title', 'Epic', 'Type', 'Size', 'Scope', 'Depends on', 'Node', 'Traces', 'Reason'];
/** `stage` from the saved reads, then the author's decisions of stage-filled.md typed in. */
function stageAndFill(dir) {
  ok(stage(dir));
  const filled = FILLED().split('\n');
  const head = cells(filled.find((l) => l.startsWith('| Key | Id')));
  let text = read(P(dir, STAGE_REL)).replace('**Local Epic:** —', '**Local Epic:** E1')
    .replace('(In Progress, outside the slice) — resolution: —', '(In Progress, outside the slice) — resolution: external — owner Ops team');
  for (const l of filled.filter((x) => /^\| PAY-\d+ \|/.test(x))) {
    const c = cells(l);
    text = setRow(text, c[0], Object.fromEntries(AUTHOR.map((k) => [k, c[head.indexOf(k)]])));
  }
  fs.writeFileSync(P(dir, STAGE_REL), text);
}
// The Candidates rows only (17 cells) — the Published rows open with a key too.
const statusOf = (text) => new Map(text.split('\n').filter((l) => /^\| PAY-\d+ \|/.test(l) && cells(l).length === 17).map((l) => { const c = cells(l); return [c[0], { disp: c[6], task: c[7] }]; }));

test('pilot: stage, check, verify, build, validate and install publish the slice end to end', () => {
  const dir = copy();
  stageAndFill(dir);
  assert.equal(read(P(dir, STAGE_REL)), FILLED());
  ok(adopt('check', '--root', dir, '--stage', P(dir, STAGE_REL)));
  const snap = snapshot(dir);
  ok(verify(dir));
  candidateSet(dir);
  ok(build(dir));
  phase3(dir);
  ok(manifest(dir, snap));
  ok(install('install', '--root', dir));
  const md = read(P(dir, BACKLOG));
  assert.equal(cell(md, 'E2-1', 'Depends on'), 'E1-1, E1-2, E1-4');
  assert.equal(cell(md, 'E2-2', 'Depends on'), 'E1-1, E1-2');
  assert.equal(cell(md, 'E2-4', 'Depends on'), 'E2-3, E1-1, E1-2, E1-4');
  assert.equal(cell(md, 'E1', 'Jira'), 'PAY-7');
  const receipt = statusOf(read(P(dir, STAGE_REL)));
  assert.equal(receipt.size, 7);
  for (const [k, x] of receipt) assert.notEqual(x.disp, '—', k);
  assert.deepEqual([receipt.get('PAY-8').task, receipt.get('PAY-10').task], ['E1-3', 'E1-4']);
  assert.deepEqual(['PAY-9', 'PAY-11', 'PAY-12', 'PAY-13'].map((k) => receipt.get(k).disp), ['outside', 'outside', 'outside', 'outside']);
  assert.equal(receipt.get('PAY-14').disp, 'duplicate PAY-8');
  assert.equal(read(P(dir, ADOPTION)).split('\n').filter((l) => /^\| E\d+-\d+ \| PAY-/.test(l)).length, 2);
  assert.match(read(P(dir, 'docs/PRD.md')), /\*\*Current:\*\* v1\.2/);
  assert.match(md, /\*\*Scope rev:\*\* v1\.2/);
  const r = ok(checker(dir));
  assert.doesNotMatch(r.stdout, /audit|occurrence|quality/i, r.stdout);
});

test('pilot: a pending discover import is reconciled in the same publish', () => {
  const text = setRow(FILLED(), 'PAY-10', { Traces: 'R-2' });
  const { dir } = pending({ text, prd: R('prd-imported-candidate.md'), rev: 'v1.3', before: (d) => fs.copyFileSync(R('prd-imported.md'), P(d, 'docs/PRD.md')) });
  ok(install('install', '--root', dir));
  const md = read(P(dir, BACKLOG));
  const tracing = md.split('\n').filter((l) => /^\| E\d+-\d+ \|/.test(l) && cells(l)[11].split(', ').includes('R-2')).map((l) => cells(l)[0]);
  assert.deepEqual(tracing, ['E1-4']);
  const prd = read(P(dir, 'docs/PRD.md'));
  assert.match(prd, /\*\*Current:\*\* v1\.3/);
  assert.match(md, /\*\*Scope rev:\*\* v1\.3/);
  assert.match(prd, /D-2[^\n]*\n(?:[^\n]*\n)*?[^\n]*Tasks:\*?\*?\s*E1-4/);
  const r = ok(checker(dir));
  assert.doesNotMatch(r.stdout, /R-2/, r.stdout);
});

test('pilot: a Phase 7 staging correction republishes from a fresh snapshot', () => {
  const { dir, snap: old } = pending();
  ok(install('discard', '--root', dir));
  edit(dir, STAGE_REL, (t) => setRow(t, 'PAY-10', { Size: 'H' }));
  const snap = snapshot(dir);
  ok(adopt('check', '--root', dir, '--stage', P(dir, STAGE_REL)));
  ok(adopt('keys', '--root', dir, '--stage', P(dir, STAGE_REL)));
  ok(verify(dir));
  candidateSet(dir);
  ok(build(dir));
  phase3(dir);
  fails(manifest(dir, old), 1, STAGE_REL);
  ok(manifest(dir, snap));
  ok(install('install', '--root', dir));
  assert.equal(cell(read(P(dir, BACKLOG)), 'E1-4', 'Size'), 'H');
});

test('pilot: replaying the publish adds no row, no key and no adoption.md row', () => {
  const { dir } = pending();
  ok(install('install', '--root', dir));
  fs.rmSync(P(dir, PENDING_REL), { recursive: true });
  const bytes = [BACKLOG, ADOPTION].map((p) => read(P(dir, p)));
  assert.match(ok(verify(dir)).stdout, /nothing to adopt — every adopt row is published \(D-2\)/);
  fs.rmSync(P(dir, PENDING_REL), { recursive: true });
  ok(stage(dir));
  ok(adopt('check', '--root', dir, '--stage', P(dir, STAGE_REL)));
  ok(adopt('keys', '--root', dir, '--stage', P(dir, STAGE_REL)));
  assert.match(ok(verify(dir)).stdout, /nothing to adopt — every adopt row is published \(D-2\)/);
  assert.deepEqual([BACKLOG, ADOPTION].map((p) => read(P(dir, p))), bytes);
});
