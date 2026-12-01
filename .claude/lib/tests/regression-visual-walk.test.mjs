// CLI tests of the runtime walk's look (.claude/lib/regression/visual-walk.mjs): capture and
// compare through the fake visual runner on temp git copies of the visual fixture root, the slot
// rule (D1), the loopback refusal, the checkout lock, the kept project report and the capture key.
// REGRESSION_LOCK_DIR in a temp dir — never the real ~, no browser, no network.
// Contract: .agents/reference/runtime-smoke.md → The walk; regression.md §13.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { treeDigest } from '../regression/visual.mjs';

const HERE = path.dirname(fs.realpathSync(fileURLToPath(import.meta.url)));
const VW = path.join(HERE, '../regression/visual-walk.mjs');
const WALK = path.join(HERE, '../runtime-walk/walk.mjs');
const FIX = path.join(HERE, 'fixtures/regression/visual');
const FAKE = path.join(FIX, 'fake-visual-runner.mjs');
const URL_1 = 'http://127.0.0.1:4001';
const SCREENS = ['- S1 — screen `/a` — unchanged', '- S2 — screen `/b` — changed: `.card`'];

const tmp = (p = 'visual-walk-') => fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), p)));
const configFile = (root) => path.join(root, '.claude/regression.json');
function editConfig(root, fn) {
  const cfg = JSON.parse(fs.readFileSync(configFile(root), 'utf8'));
  fn(cfg);
  fs.writeFileSync(configFile(root), `${JSON.stringify(cfg, null, 2)}\n`);
}
const useVisual = (root, scenario) => editConfig(root, (cfg) => { cfg.visual.command = `"${process.execPath}" "${FAKE}" ${scenario}`; });

/** A git copy of the fixture root whose visual report directory is ignored. */
function copyRoot(scenario = 'same') {
  const root = tmp('visual-walk-root-');
  fs.cpSync(path.join(FIX, 'root'), root, { recursive: true });
  fs.writeFileSync(path.join(root, '.gitignore'), 'e2e/.results/\nrunner-calls.log\n');
  spawnSync('git', ['init', '-q'], { cwd: root });
  useVisual(root, scenario);
  return root;
}

function cli(script, args, { locks, cwd } = {}) {
  return new Promise((resolve) => {
    const child = spawn(process.execPath, [script, ...args], { cwd: cwd ?? os.tmpdir(), env: { ...process.env, REGRESSION_LOCK_DIR: locks ?? tmp('visual-walk-locks-') } });
    let stdout = '';
    let stderr = '';
    child.stdout.on('data', (d) => { stdout += d; });
    child.stderr.on('data', (d) => { stderr += d; });
    child.on('close', (status) => resolve({ status, stdout, stderr, out: stdout + stderr }));
  });
}

async function walkFile(lines = SCREENS) {
  const dir = tmp('visual-walk-plan-');
  fs.writeFileSync(path.join(dir, 'plan.md'), ['# x', '', '## RUNTIME WALK', '', ...lines, '', '## ACCEPTANCE CRITERIA', ''].join('\n'));
  const w = path.join(dir, 'walk.json');
  const r = await cli(WALK, ['parse', '--plan', path.join(dir, 'plan.md'), '--out', w]);
  assert.equal(r.status, 0, r.out);
  return w;
}

const capture = (root, walk, outDir, slot, locks, url = URL_1) => cli(VW, ['capture', '--url', url, '--walk', walk, '--out', outDir, '--slot', String(slot), '--root', root], { locks });
const compare = (root, walk, outDir, results, slot, locks, url = URL_1) => cli(VW, ['compare', '--url', url, '--walk', walk, '--out', outDir, '--results', results, '--slot', String(slot), '--root', root], { locks });
const screen = (results, id) => JSON.parse(fs.readFileSync(path.join(results, `${id}.json`), 'utf8'));


// ---------------------------------------------------------------------------------------------

test('capture then compare: differs is a finding, same is none', async () => {
  const root = copyRoot('differs:walk-s1@compare');
  const walk = await walkFile();
  const outDir = tmp('visual-walk-out-');
  const results = tmp('visual-walk-results-');
  const locks = tmp('visual-walk-locks-');
  let r = await capture(root, walk, outDir, 1, locks);
  assert.equal(r.status, 0, r.out);
  assert.equal(JSON.parse(fs.readFileSync(path.join(outDir, 'capture.json'), 'utf8')).complete, true, r.out);
  r = await compare(root, walk, outDir, results, 1, locks);
  assert.equal(r.status, 0, r.out);
  const s1 = screen(results, 'S1');
  assert.deepEqual(Object.keys(s1.devices).sort(), ['desktop-chrome', 'mobile-safari']);
  for (const d of Object.values(s1.devices)) {
    assert.equal(d.outcome, 'differs');
    assert.ok(d.diff, 'names the diff image');
  }
  for (const d of Object.values(screen(results, 'S2').devices)) assert.equal(d.outcome, 'same');
  const v = await cli(WALK, ['verdict', '--walk', walk, '--results', results]);
  assert.match(v.stdout, /^Walk: S1 \/a — desktop-chrome differs \(12 px, diff .+\).* — FINDING$/m, v.out);
  assert.match(v.stdout, /^Walk: S2 \/b — desktop-chrome same · mobile-safari same$/m, v.out);
  assert.match(v.stdout, /^Runtime smoke: FAIL$/m, v.out);
});

test('a moved planned-change container, a blocked request or a renderer change is not comparable', async () => {
  const root = copyRoot('same');
  const walk = await walkFile();
  const outDir = tmp('visual-walk-out-');
  const locks = tmp('visual-walk-locks-');
  assert.equal((await capture(root, walk, outDir, 1, locks)).status, 0);
  useVisual(root, 'changed-box:walk-s2:0/0/20/10@compare,blocked:walk-s1@compare');
  let results = tmp('visual-walk-results-');
  let r = await compare(root, walk, outDir, results, 1, locks);
  assert.equal(r.status, 0, r.out);
  for (const d of Object.values(screen(results, 'S2').devices)) assert.deepEqual([d.outcome, d.reason], ['not-comparable', 'planned-change container moved']);
  for (const d of Object.values(screen(results, 'S1').devices)) assert.deepEqual([d.outcome, d.reason], ['error', 'guard blocked a request']);
  useVisual(root, 'renderer:fonts@compare');
  results = tmp('visual-walk-results-');
  r = await compare(root, walk, outDir, results, 1, locks);
  assert.equal(r.status, 0, r.out);
  for (const id of ['S1', 'S2']) {
    for (const d of Object.values(screen(results, id).devices)) {
      assert.equal(d.outcome, 'not-comparable');
      assert.match(d.reason, /fonts/);
    }
  }
  const v = await cli(WALK, ['verdict', '--walk', walk, '--results', results]);
  assert.doesNotMatch(v.stdout, /FINDING/, v.out);
  assert.doesNotMatch(v.stdout, /^Runtime smoke: PASS$/m, v.out);
});

test('a compare pass without a report or a guard attestation is not comparable, never same', async () => {
  const root = copyRoot('same');
  const walk = await walkFile();
  const outDir = tmp('visual-walk-out-');
  const locks = tmp('visual-walk-locks-');
  assert.equal((await capture(root, walk, outDir, 1, locks)).status, 0);
  useVisual(root, 'no-report@compare');
  let results = tmp('visual-walk-results-');
  let r = await compare(root, walk, outDir, results, 1, locks);
  assert.equal(r.status, 0, r.out);
  for (const id of ['S1', 'S2']) {
    for (const d of Object.values(screen(results, id).devices)) assert.deepEqual([d.outcome, d.reason], ['not-comparable', 'visual report missing or unparseable']);
  }
  const v = await cli(WALK, ['verdict', '--walk', walk, '--results', results]);
  assert.match(v.stdout, /^Runtime smoke: SKIPPED — nothing ran$/m, v.out);
  useVisual(root, 'no-attest:walk-s1@compare');
  results = tmp('visual-walk-results-');
  r = await compare(root, walk, outDir, results, 1, locks);
  assert.equal(r.status, 0, r.out);
  for (const d of Object.values(screen(results, 'S1').devices)) assert.deepEqual([d.outcome, d.reason], ['not-comparable', 'guard not attested']);
  for (const d of Object.values(screen(results, 'S2').devices)) assert.equal(d.outcome, 'same');
});

test('compare on another slot than the capture skips the look naming both slots', async () => {
  const root = copyRoot('same');
  const walk = await walkFile();
  const outDir = tmp('visual-walk-out-');
  const results = tmp('visual-walk-results-');
  const locks = tmp('visual-walk-locks-');
  assert.equal((await capture(root, walk, outDir, 1, locks)).status, 0);
  const r = await compare(root, walk, outDir, results, 2, locks, 'http://127.0.0.1:4002');
  assert.equal(r.status, 3, r.out);
  assert.equal(r.stdout.trim(), 'SKIPPED — base captured on slot 1, head on slot 2');
  for (const id of ['S1', 'S2']) assert.equal(screen(results, id).skipped, 'base captured on slot 1, head on slot 2');
});

test('refuses a non-loopback url, writes no baselines or run record, keeps the project report', async () => {
  const root = copyRoot('same');
  const walk = await walkFile();
  const outDir = tmp('visual-walk-out-');
  const results = tmp('visual-walk-results-');
  const locks = tmp('visual-walk-locks-');
  for (const url of ['https://example.com', 'http://localhost']) {
    const r = await capture(root, walk, outDir, 1, locks, url);
    assert.equal(r.status, 3, r.out);
    assert.equal(r.stdout.trim(), 'SKIPPED — not a loopback slot URL');
  }
  const baselines = path.join(root, 'e2e/visual-baselines');
  const before = treeDigest(baselines);
  const report = path.join(root, 'e2e/.results/visual-report.json');
  fs.mkdirSync(path.dirname(report), { recursive: true });
  fs.writeFileSync(report, '{"marker":1}\n');
  assert.equal((await capture(root, walk, outDir, 1, locks)).status, 0);
  assert.equal((await compare(root, walk, outDir, results, 1, locks)).status, 0);
  assert.equal(treeDigest(baselines), before, 'no baseline written');
  assert.equal(fs.existsSync(path.join(root, '.agents/regression/runs')), false, 'no run record');
  assert.equal(fs.readFileSync(report, 'utf8'), '{"marker":1}\n', 'the project report is kept');
  const prev = process.env.REGRESSION_LOCK_DIR;
  process.env.REGRESSION_LOCK_DIR = locks;
  const { acquireLock, checkoutLockName } = await import('../regression/run.mjs');
  const held = acquireLock(checkoutLockName(root), { pid: process.pid, pgid: null, run_id: 'test' });
  try {
    assert.ok(held.lock, held.error);
    const r = await capture(root, walk, outDir, 1, locks);
    assert.equal(r.status, 5, r.out);
    assert.equal(r.stdout.trim(), 'SKIPPED — regression checkout lock held');
  } finally {
    held.lock?.release();
    if (prev === undefined) delete process.env.REGRESSION_LOCK_DIR; else process.env.REGRESSION_LOCK_DIR = prev;
  }
});

test('the look needs the visual lane adopted and a complete capture', async () => {
  const bare = copyRoot('same');
  editConfig(bare, (cfg) => { delete cfg.visual; });
  const walk = await walkFile();
  const locks = tmp('visual-walk-locks-');
  let r = await capture(bare, walk, tmp('visual-walk-out-'), 1, locks);
  assert.equal(r.status, 3, r.out);
  assert.equal(r.stdout.trim(), 'SKIPPED — visual lane not adopted (/setup:regression --visual)');
  const root = copyRoot('no-attest:walk-s1@capture');
  const outDir = tmp('visual-walk-out-');
  r = await capture(root, walk, outDir, 1, locks);
  assert.equal(r.status, 0, r.out);
  assert.equal(JSON.parse(fs.readFileSync(path.join(outDir, 'capture.json'), 'utf8')).complete, false);
  r = await compare(root, walk, outDir, tmp('visual-walk-results-'), 1, locks);
  assert.equal(r.status, 3, r.out);
  assert.equal(r.stdout.trim(), 'SKIPPED — base capture incomplete');
});

test('the capture key changes with the base, the screens and the lane config', async () => {
  const root = copyRoot('same');
  const walk = await walkFile();
  const key = async (base, w = walk) => {
    const r = await cli(VW, ['key', '--base', base, '--walk', w, '--root', root]);
    assert.equal(r.status, 0, r.out);
    assert.match(r.stdout.trim(), /^[0-9a-f]{16}$/);
    return r.stdout.trim();
  };
  const a = await key('a'.repeat(40));
  assert.equal(await key('a'.repeat(40)), a, 'stable for the same inputs');
  assert.notEqual(await key('b'.repeat(40)), a);
  assert.notEqual(await key('a'.repeat(40), await walkFile([SCREENS[0]])), a);
  editConfig(root, (cfg) => { cfg.visual.tolerance = { threshold: 0.1, max_diff_pixels: 5 }; });
  assert.notEqual(await key('a'.repeat(40)), a);
});
