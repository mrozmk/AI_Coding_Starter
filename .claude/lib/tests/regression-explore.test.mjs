// Unit tests of the regression explore lane: the `explore` config section (config.mjs), the
// explore plan (plan.mjs — filters, pairs, batches, waves, digest), the generated slot agents
// (agents-gen.mjs) and the run lifecycle (explore.mjs — start, hold, assign, result, repro, report,
// finish). Every CLI runs against a temp copy of the run fixture root (--root) with
// REGRESSION_LOCK_DIR in a temp dir — never the real ~. Expected values are derived by hand from
// the fixture catalog (cart.md, pdp.md) and config (test: workers 2; prod: workers 1).
import { test, after } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

import { validateConfig, exploreSettings } from '../regression/config.mjs';
import { buildExplorePlan } from '../regression/plan.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const REPO = path.join(HERE, '../../..');
const LIB = path.join(HERE, '../regression');
const PLAN = path.join(LIB, 'plan.mjs');
const FIX = path.join(HERE, 'fixtures/regression/run');
const LOCKS = fs.mkdtempSync(path.join(os.tmpdir(), 'regression-explore-locks-'));

// ---------------------------------------------------------------------------------------------
// Helpers

function copyRoot() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'regression-explore-'));
  fs.cpSync(path.join(FIX, 'root'), root, { recursive: true });
  return root;
}

const readConfig = (root) => JSON.parse(fs.readFileSync(path.join(root, '.claude/regression.json'), 'utf8'));
function editConfig(root, fn) {
  const cfg = readConfig(root);
  fn(cfg);
  fs.writeFileSync(path.join(root, '.claude/regression.json'), `${JSON.stringify(cfg, null, 2)}\n`);
  return cfg;
}

function cli(script, args, root, env = {}) {
  const r = spawnSync(process.execPath, [script, ...args, '--root', root], {
    encoding: 'utf8', env: { ...process.env, REGRESSION_LOCK_DIR: LOCKS, ...env },
  });
  return { status: r.status, stdout: r.stdout, stderr: r.stderr, out: `${r.stdout}${r.stderr}` };
}

const lines = (text, prefix) => text.split('\n').filter((l) => l.startsWith(prefix));

// ---------------------------------------------------------------------------------------------
// Config

test('explore config: defaults and validation', () => {
  assert.deepEqual(exploreSettings({}), { max_agents: 3, batch_size: 3, devices: { desktop: 'Desktop Chrome', mobile: 'Pixel 7' } });
  assert.deepEqual(exploreSettings({ explore: { devices: { mobile: 'iPhone 15' } } }).devices, { desktop: 'Desktop Chrome', mobile: 'iPhone 15' });
  const base = readConfig(copyRoot());
  assert.deepEqual(validateConfig({ ...base, explore: { max_agents: 2, batch_size: 1, devices: { desktop: 'Desktop Chrome' } } }), []);
  const errs = validateConfig({ ...base, explore: { max_agents: 0, batch_size: '3', devices: { tablet: 'iPad' } } });
  assert.ok(errs.some((e) => e.startsWith('explore.max_agents: must be a positive integer')), errs.join('\n'));
  assert.ok(errs.includes('explore.devices.tablet: unknown device (desktop|mobile)'), errs.join('\n'));
  assert.ok(errs.includes('explore.batch_size: must be a positive integer'), errs.join('\n'));
  assert.ok(validateConfig({ ...base, explore: { max_agents: 9 } }).some((e) => e.startsWith('explore.max_agents:')));
  assert.deepEqual(validateConfig({ ...base, explore: [] }), ['explore: must be an object']);
});

// ---------------------------------------------------------------------------------------------
// Plan

test('explore plan: same arguments give the same plan', () => {
  const root = copyRoot();
  const a = cli(PLAN, ['plan', '--env', 'test'], root);
  const b = cli(PLAN, ['plan', '--env', 'test'], root);
  assert.equal(a.status, 0, a.out);
  assert.equal(a.stdout, b.stdout);
  const digests = lines(a.stdout, 'plan: ');
  assert.equal(digests.length, 1);
  assert.match(digests[0], /^plan: [0-9a-f]{64}$/);
});

test('explore plan: pairs, batches and waves on test', () => {
  const root = copyRoot();
  const r = cli(PLAN, ['plan', '--env', 'test'], root);
  assert.equal(r.status, 0, r.out);
  assert.deepEqual(lines(r.stdout, 'pair: '), [
    'pair: CART-001 desktop desktop-chrome · batch 1 · wave 1 · anonymous',
    'pair: CART-003 desktop desktop-chrome · batch 1 · wave 1 · anonymous',
    'pair: CART-007 desktop desktop-chrome · batch 1 · wave 1 · anonymous',
    'pair: CART-002 desktop desktop-chrome · batch 2 · wave 1 · account:shopper',
    'pair: CART-002 mobile mobile-safari · batch 3 · wave 2 · account:shopper',
    'pair: CART-004 mobile mobile-safari · batch 4 · wave 2 · anonymous',
    'pair: PDP-003 mobile mobile-safari · batch 4 · wave 2 · anonymous',
  ]);
  assert.deepEqual(lines(r.stdout, 'not run — '), [
    'not run — policy: PDP-001 — price-call not declared for test',
    'not run — policy: PDP-002 — price-unbounded not declared for test',
  ]);
  assert.deepEqual(lines(r.stdout, 'target: '), ['target: test (test) https://test.shop.example.com · explore · 7 pairs in 4 batches, 2 waves, 2 agents']);
  assert.deepEqual(lines(r.stdout, 'counted: '), ['counted: ready-without-spec 1 · blocked 1 · dropped 1']);
});

test('explore plan: an explicit id never waives a filter', () => {
  const root = copyRoot();
  const r = cli(PLAN, ['plan', 'PDP-002', 'CART-005', 'CART-006', '--env', 'test'], root);
  assert.equal(r.status, 1, r.out);
  assert.ok(r.stdout.includes('not run — policy: PDP-002 — price-unbounded not declared for test'), r.out);
  assert.ok(r.stdout.includes('not run — readiness: CART-005 — BLOCKED (#12)'), r.out);
  assert.ok(r.stdout.includes('not run — readiness: CART-006 — DROPPED (badge removed)'), r.out);
  assert.deepEqual(lines(r.stdout, 'pair: '), []);

  const p = cli(PLAN, ['plan', 'CART-001', '--priority', 'P1', '--env', 'test'], root);
  assert.equal(p.status, 1, p.out);
  assert.ok(p.stdout.includes('not run — lane: CART-001 — priority P0 not in P1'), p.out);

  const u = cli(PLAN, ['plan', 'NOPE-001', '--env', 'test'], root);
  assert.equal(u.status, 2, u.out);
  assert.ok(u.stderr.includes('plan: unknown scenario NOPE-001'), u.out);

  // An id listed twice is one candidate: its pair is planned once.
  const twice = cli(PLAN, ['plan', 'CART-001', 'CART-001', '--env', 'test'], root);
  assert.equal(twice.status, 0, twice.out);
  assert.deepEqual(lines(twice.stdout, 'pair: '), ['pair: CART-001 desktop desktop-chrome · batch 1 · wave 1 · anonymous']);

  // A device whose runner project is missing is filtered for that device only.
  editConfig(root, (cfg) => { delete cfg.runner.devices.mobile; });
  const d = cli(PLAN, ['plan', 'CART-002', '--env', 'test'], root);
  assert.equal(d.status, 0, d.out);
  assert.deepEqual(lines(d.stdout, 'pair: '), ['pair: CART-002 desktop desktop-chrome · batch 1 · wave 1 · account:shopper']);
  assert.ok(d.stdout.includes('not run — lane: CART-002 — no device mobile'), d.out);

  // Two accounts in one scenario: the lane filter (one agent, one account).
  const cart = path.join(root, '.agents/regression/scenarios/cart.md');
  fs.writeFileSync(cart, fs.readFileSync(cart, 'utf8').replace('- **Needs:** account:shopper', '- **Needs:** account:shopper · account:admin'));
  editConfig(root, (cfg) => { cfg.environments.test.means.push('account:admin'); });
  const two = buildExplorePlan(root, readConfig(root), 'test', { ids: ['CART-002'] });
  assert.deepEqual(two.pairs, []);
  assert.deepEqual(two.not_run, [{ id: 'CART-002', filter: 'lane', reason: 'more than one account' }]);
});

test('explore plan: production selection and one agent', () => {
  const root = copyRoot();
  const r = cli(PLAN, ['plan', '--env', 'prod'], root);
  assert.equal(r.status, 0, r.out);
  assert.match(lines(r.stdout, 'target: ')[0], /^target: prod \(production\) https:\/\/shop\.example\.com · explore · .* 1 agents$/);
  for (const l of [
    'not run — policy: CART-003 — no safe means named',
    'not run — policy: CART-004 — payment:sandbox not declared for prod',
    'not run — policy: PDP-002 — price-unbounded has no declared backend upper bound',
  ]) assert.ok(r.stdout.includes(l), `${l}\n${r.out}`);
  const pairs = lines(r.stdout, 'pair: ').map((l) => /· batch (\d+) · wave (\d+) ·/.exec(l).slice(1).map(Number));
  assert.ok(pairs.length > 0);
  for (const [batch, wave] of pairs) assert.equal(batch, wave, 'one batch per wave with one agent');
});

test('explore plan: two batches of one account never share a wave', () => {
  const root = copyRoot();
  editConfig(root, (cfg) => { cfg.explore = { batch_size: 1 }; cfg.environments.test.workers = 3; });
  const plan = buildExplorePlan(root, readConfig(root), 'test');
  assert.equal(plan.concurrency, 3);
  const shopper = plan.batches.filter((b) => b.account === 'shopper');
  assert.equal(shopper.length, 2);
  assert.notEqual(shopper[0].wave, shopper[1].wave);
  for (let w = 1; w <= plan.waves; w += 1) assert.ok(plan.batches.filter((b) => b.wave === w).length <= plan.concurrency);
});

// ---------------------------------------------------------------------------------------------
// Generated slot agents

const AGENTS_GEN = path.join(LIB, 'agents-gen.mjs');
const REFS = '.claude/skills/regression/references';

function withRefs(root) {
  fs.mkdirSync(path.join(root, REFS), { recursive: true });
  for (const f of ['run-contract.md', 'charters.md']) fs.copyFileSync(path.join(REPO, REFS, f), path.join(root, REFS, f));
  return root;
}
const agentFile = (root, k) => path.join(root, `.claude/agents/regression-explorer-${k}.md`);

test('agents-gen: write then check is clean', () => {
  const root = withRefs(copyRoot());
  const w = cli(AGENTS_GEN, ['write'], root);
  assert.equal(w.status, 0, w.out);
  assert.deepEqual(lines(w.stdout, 'wrote: '), [1, 2, 3].map((k) => `wrote: .claude/agents/regression-explorer-${k}.md`));
  const contract = fs.readFileSync(path.join(root, REFS, 'run-contract.md'), 'utf8');
  const charters = fs.readFileSync(path.join(root, REFS, 'charters.md'), 'utf8');
  for (const k of [1, 2, 3]) {
    const text = fs.readFileSync(agentFile(root, k), 'utf8');
    const front = text.split('\n---\n')[0];
    assert.ok(front.includes(`name: regression-explorer-${k}\n`), front);
    assert.ok(front.includes(`  - explore-${k}:\n`), front);
    assert.ok(front.includes('      command: node\n'), front);
    assert.ok(front.includes(`      args: [".claude/lib/regression/explore-browser.mjs", "--slot", "${k}"]`), front);
    const tools = /^tools: (.*)$/m.exec(front)[1].split(', ');
    assert.ok(tools.length > 0);
    for (const t of tools) assert.match(t, new RegExp(`^mcp__explore-${k}__browser_[a-z_]+$`));
    assert.ok(!tools.some((t) => /browser_(evaluate|file_upload|install|close|drag|pdf_save)$/.test(t)), 'no script, file or lifecycle tool');
    assert.ok(text.includes(contract.trim()) && text.includes(charters.trim()), 'both references inlined');
  }
  const c = cli(AGENTS_GEN, ['check'], root);
  assert.equal(c.status, 0, c.out);
  assert.equal(c.stdout.trim(), 'agents: 3 in sync');
  const again = cli(AGENTS_GEN, ['write'], root);
  assert.deepEqual(lines(again.stdout, 'unchanged: ').length, 3, again.out);
});

test('agents-gen: check reports drift and missing files', () => {
  const root = withRefs(copyRoot());
  assert.equal(cli(AGENTS_GEN, ['write'], root).status, 0);
  fs.appendFileSync(agentFile(root, 2), 'edited by hand\n');
  fs.rmSync(agentFile(root, 3));
  const c = cli(AGENTS_GEN, ['check'], root);
  assert.equal(c.status, 1, c.out);
  assert.ok(c.stdout.includes('drifted: .claude/agents/regression-explorer-2.md'), c.out);
  assert.ok(c.stdout.includes('missing: .claude/agents/regression-explorer-3.md'), c.out);

  assert.equal(cli(AGENTS_GEN, ['write'], root).status, 0);
  editConfig(root, (cfg) => { cfg.explore = { max_agents: 2 }; });
  const x = cli(AGENTS_GEN, ['check'], root);
  assert.equal(x.status, 1, x.out);
  assert.ok(x.stdout.includes('extra: .claude/agents/regression-explorer-3.md'), x.out);
  const w = cli(AGENTS_GEN, ['write'], root);
  assert.ok(w.stdout.includes('removed: .claude/agents/regression-explorer-3.md'), w.out);
  assert.ok(!fs.existsSync(agentFile(root, 3)));
  assert.equal(cli(AGENTS_GEN, ['check'], root).stdout.trim(), 'agents: 2 in sync');

  // A reference edit is drift too: the agents carry the contract inline.
  fs.appendFileSync(path.join(root, REFS, 'charters.md'), '\nA new rule.\n');
  assert.equal(cli(AGENTS_GEN, ['check'], root).status, 1);
});

test('agents-gen: not adopted is silent', () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'regression-explore-'));
  fs.cpSync(path.join(HERE, 'fixtures/regression/not-adopted'), root, { recursive: true });
  for (const sub of ['check', 'write']) {
    const r = cli(AGENTS_GEN, [sub], root);
    assert.equal(r.status, 0, r.out);
    assert.equal(r.out, '');
  }
});

// ---------------------------------------------------------------------------------------------
// The run (explore.mjs)

const EXPLORE = path.join(LIB, 'explore.mjs');
const RUNS = '.agents/regression/runs';
const holds = new Set();

function installFakeMcp(root, version = '0.0.40') {
  fs.writeFileSync(path.join(root, 'package.json'), `${JSON.stringify({ devDependencies: { '@playwright/mcp': version } }, null, 2)}\n`);
  const dir = path.join(root, 'node_modules/@playwright/mcp');
  fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(path.join(dir, 'package.json'), `${JSON.stringify({ name: '@playwright/mcp', version: '0.0.40', main: 'index.js' })}\n`);
  fs.writeFileSync(path.join(dir, 'index.js'), 'module.exports = {};\n');
  return root;
}

/** A root an explore run can start in: fixture, references, a pinned fake @playwright/mcp, agents written. */
function ready(edit = null) {
  const root = withRefs(copyRoot());
  if (edit) editConfig(root, edit);
  installFakeMcp(root);
  assert.equal(cli(AGENTS_GEN, ['write'], root).status, 0);
  return root;
}

/** One lock directory per case: a hold left by one case never blocks the next. */
const lockEnv = () => ({ REGRESSION_LOCK_DIR: fs.mkdtempSync(path.join(os.tmpdir(), 'regression-explore-locks-')) });

function start(root, args, env) {
  const r = cli(EXPLORE, ['start', ...args], root, env);
  const run = /^run: (.+)$/m.exec(r.stdout)?.[1] ?? null;
  if (run) {
    const hold = JSON.parse(fs.readFileSync(path.join(root, run, 'hold.json'), 'utf8'));
    holds.add(hold.pid);
  }
  return { ...r, run };
}

const ex = (root, env, ...args) => cli(EXPLORE, args, root, env);
const readJsonAt = (root, ...p) => JSON.parse(fs.readFileSync(path.join(root, ...p), 'utf8'));
const exploreDirs = (root) => (fs.existsSync(path.join(root, RUNS)) ? fs.readdirSync(path.join(root, RUNS)).filter((d) => d.startsWith('explore-') && !d.endsWith('.json')) : []);
const alive = (pid) => { try { process.kill(pid, 0); return true; } catch { return false; } };

function writeResult(root, name, value) {
  const file = path.join(root, `${name}.json`);
  fs.writeFileSync(file, typeof value === 'string' ? value : JSON.stringify(value));
  return file;
}

const pass = (spawn, pairs) => ({ spawn, pairs: pairs.map(([id, device]) => ({ id, device, outcome: 'pass', notes: '', findings: [] })) });
const BATCH1 = [['CART-001', 'desktop'], ['CART-003', 'desktop'], ['CART-007', 'desktop']];

test('explore start: refusals', () => {
  const env = lockEnv();
  const team = ready();
  fs.mkdirSync(path.join(team, '.agents/team'), { recursive: true });
  fs.writeFileSync(path.join(team, '.agents/team/session.json'), '{}\n');
  const t = start(team, ['--env', 'test'], env);
  assert.equal(t.status, 3, t.out);
  assert.ok(t.out.includes('refused: a team clone never runs regression'), t.out);

  const noMcp = withRefs(copyRoot());
  assert.equal(cli(AGENTS_GEN, ['write'], noMcp).status, 0);
  const m = start(noMcp, ['--env', 'test'], env);
  assert.equal(m.status, 3, m.out);
  assert.ok(m.out.includes('refused: @playwright/mcp not installed in the project'), m.out);

  const ranged = ready();
  installFakeMcp(ranged, '^0.0.40');
  const r = start(ranged, ['--env', 'test'], env);
  assert.equal(r.status, 3, r.out);
  assert.ok(r.out.includes('refused: @playwright/mcp must be pinned to an exact version'), r.out);

  const drifted = ready();
  fs.appendFileSync(agentFile(drifted, 1), 'edited\n');
  const d = start(drifted, ['--env', 'test'], env);
  assert.equal(d.status, 3, d.out);
  assert.ok(d.out.includes('refused: drifted: .claude/agents/regression-explorer-1.md — run agents-gen.mjs write'), d.out);

  const empty = ready();
  const z = start(empty, ['PDP-002', '--env', 'test'], env);
  assert.equal(z.status, 1, z.out);
  assert.ok(z.out.includes('explore: nothing to explore'), z.out);
  assert.ok(z.out.includes('not run — policy: PDP-002'), z.out);
  assert.deepEqual(exploreDirs(empty), []);
  for (const root of [team, noMcp, ranged, drifted, empty]) assert.deepEqual(exploreDirs(root), [], 'no run directory after a refusal');

  const badMinutes = ready();
  const bm = start(badMinutes, ['--env', 'test', '--max-minutes', 'abc'], env);
  assert.equal(bm.status, 2, bm.out);
  assert.ok(bm.out.includes('--max-minutes needs a whole number of minutes from 1 to 1440'), bm.out);
  assert.deepEqual(exploreDirs(badMinutes), [], 'no run directory after a usage error');
});

test('explore start: production needs the confirmation', () => {
  const env = lockEnv();
  const root = ready();
  const first = start(root, ['--env', 'prod'], env);
  assert.equal(first.status, 3, first.out);
  assert.ok(first.stdout.includes('mode: explore'), first.out);
  assert.ok(first.stdout.includes('explore is optional and never a gate'), first.out);
  const token = /^confirmation-required: ([0-9a-f]{32})$/m.exec(first.stdout)?.[1];
  assert.ok(token, first.out);
  assert.ok(fs.existsSync(path.join(root, RUNS, '.confirm/prod.explore.json')));
  assert.deepEqual(exploreDirs(root), [], 'nothing opened before the confirmation');

  const ok = start(root, ['--env', 'prod', '--confirm', token], env);
  assert.equal(ok.status, 0, ok.out);
  assert.ok(ok.run);
  assert.equal(readJsonAt(root, ok.run, 'explore.json').confirmed, true);
  assert.equal(ex(root, env, 'finish', '--run', ok.run).status, 0);

  const again = start(root, ['--env', 'prod', '--confirm', token], env);
  assert.equal(again.status, 3, again.out);
  assert.ok(again.out.includes('confirmation invalid:'), again.out);
});

test('explore start: one run per environment', async () => {
  const env = lockEnv();
  const root = ready();
  const a = start(root, ['--env', 'test'], env);
  assert.equal(a.status, 0, a.out);
  const runId = path.basename(a.run);
  assert.match(runId, /^explore-test-\d{8}T\d{6}Z-[0-9a-f]{4}$/);
  assert.equal(readJsonAt(root, RUNS, 'explore-current.json').run_id, runId);
  const b = start(root, ['--env', 'test'], env);
  assert.equal(b.status, 3, b.out);
  assert.ok(b.out.includes(`refused: explore run ${runId} is open — finish it first`), b.out);

  const hold = readJsonAt(root, a.run, 'hold.json').pid;
  const f = ex(root, env, 'finish', '--run', a.run);
  assert.equal(f.status, 0, f.out);
  assert.ok(f.stdout.includes(`finished: ${runId}`), f.out);
  assert.ok(!alive(hold), 'the hold process is gone');
  assert.equal(readJsonAt(root, a.run, 'explore.json').state, 'closed');
  assert.ok(!fs.existsSync(path.join(root, RUNS, 'explore-current.json')));
  // Releasing the lock stops every slot browser of the run, without blocking its outcome.
  assert.equal(readJsonAt(root, a.run, 'stop.json').reason, 'explore run ended — environment lock released');
  const closed = ex(root, env, 'report', '--run', a.run);
  assert.equal(closed.status, 4, closed.out);
  assert.ok(closed.stdout.includes('outcome: INCOMPLETE'), closed.out);
  assert.ok(readJsonAt(root, a.run, 'report.json').pairs.every((p) => p.not_run === 'not assigned'));

  const c = start(root, ['--env', 'test'], env);
  assert.equal(c.status, 0, c.out);
  assert.equal(ex(root, env, 'finish', '--run', c.run).status, 0);

  // A deterministic run holding the environment blocks an explore run (one lock name for both).
  const { acquireLock, envLockName } = await import('../regression/run.mjs');
  const before = exploreDirs(root).length;
  const prev = process.env.REGRESSION_LOCK_DIR;
  process.env.REGRESSION_LOCK_DIR = env.REGRESSION_LOCK_DIR;
  const held = acquireLock(envLockName('https://test.shop.example.com'), { pid: process.pid, pgid: null, run_id: 'x' });
  try {
    assert.ok(held.lock, held.error);
    const d = start(root, ['--env', 'test'], env);
    assert.equal(d.status, 3, d.out);
    assert.match(d.out, /refused: lock env-[0-9a-f]{16} held by pid \d+/);
    assert.equal(exploreDirs(root).length, before, 'no run directory left');
  } finally {
    held.lock?.release();
    if (prev === undefined) delete process.env.REGRESSION_LOCK_DIR; else process.env.REGRESSION_LOCK_DIR = prev;
  }
});

test('explore assign: waves, slots and prompts', async () => {
  const env = lockEnv();
  const root = ready();
  const s = start(root, ['--env', 'test'], env);
  assert.equal(s.status, 0, s.out);
  const R = s.run;
  const a = ex(root, env, 'assign', '--run', R, '--wave', '1');
  assert.equal(a.status, 0, a.out);
  assert.deepEqual(lines(a.stdout, 'assign: '), [
    `assign: slot 1 · spawn s1 · batch 1 · desktop · anonymous · prompt ${R}/slots/1.prompt.md`,
    `assign: slot 2 · spawn s2 · batch 2 · desktop · account:shopper · prompt ${R}/slots/2.prompt.md`,
  ]);
  const prompt = fs.readFileSync(path.join(root, R, 'slots/1.prompt.md'), 'utf8');
  const { blockTexts } = await import('../regression/catalog.mjs');
  const texts = blockTexts(root, ['.agents/regression/scenarios/cart.md']);
  assert.ok(prompt.includes(`run: ${path.basename(R)}`), prompt);
  assert.ok(prompt.includes('spawn: s1'), prompt);
  for (const id of ['CART-001', 'CART-003', 'CART-007']) assert.ok(prompt.includes(texts.get(id).text), `${id} verbatim`);
  assert.ok(!prompt.includes('CART-002'), 'only its own batch');
  assert.deepEqual(readJsonAt(root, R, 'slots/2.assign.json'), { spawn: 's2', kind: 'charter', batch: 2, device: 'desktop', project: 'desktop-chrome', account: 'shopper' });

  const twice = ex(root, env, 'assign', '--run', R, '--wave', '1');
  assert.equal(twice.status, 1, twice.out);
  assert.ok(twice.out.includes('explore: wave 1 already assigned'), twice.out);
  assert.equal(ex(root, env, 'assign', '--run', R, '--wave', '3').status, 2);
  assert.equal(ex(root, env, 'finish', '--run', R).status, 0);
});

test('explore result: exactly once and only its own batch', () => {
  const env = lockEnv();
  const root = ready();
  const { run: R } = start(root, ['--env', 'test'], env);
  assert.equal(ex(root, env, 'assign', '--run', R, '--wave', '1').status, 0);
  const s1 = writeResult(root, 's1', pass('s1', BATCH1));
  const ok = ex(root, env, 'result', '--run', R, '--spawn', 's1', '--file', s1);
  assert.equal(ok.status, 0, ok.out);
  assert.ok(ok.stdout.includes('recorded: s1 · 3 pairs'), ok.out);
  const dup = ex(root, env, 'result', '--run', R, '--spawn', 's1', '--file', s1);
  assert.equal(dup.status, 1, dup.out);
  assert.ok(dup.out.includes('refused: s1 already recorded'), dup.out);

  const foreign = writeResult(root, 'foreign', pass('s2', [['CART-001', 'desktop']]));
  const f = ex(root, env, 'result', '--run', R, '--spawn', 's2', '--file', foreign);
  assert.equal(f.status, 1, f.out);
  assert.ok(f.out.includes('refused: CART-001 desktop is not in batch 2'), f.out);

  const bare = writeResult(root, 'bare', { spawn: 's2', pairs: [{ id: 'CART-002', device: 'desktop', outcome: 'fail', notes: 'broken', findings: [] }] });
  const b = ex(root, env, 'result', '--run', R, '--spawn', 's2', '--file', bare);
  assert.equal(b.status, 1, b.out);
  assert.ok(b.out.includes('refused: CART-002 desktop: fail without a bug finding'), b.out);

  const bad = writeResult(root, 'bad', '{"spawn": "s2", "pairs": [');
  const m = ex(root, env, 'result', '--run', R, '--spawn', 's2', '--file', bad);
  assert.equal(m.status, 1, m.out);
  assert.ok(!fs.existsSync(path.join(root, R, 'results/s2.json')), 'nothing stored');
  assert.equal(ex(root, env, 'finish', '--run', R).status, 0);
});

test('explore report: every planned pair exactly once, interrupted run incomplete', () => {
  const env = lockEnv();
  const root = ready();
  const { run: R } = start(root, ['--env', 'test'], env);
  assert.equal(ex(root, env, 'assign', '--run', R, '--wave', '1').status, 0);
  assert.equal(ex(root, env, 'result', '--run', R, '--spawn', 's1', '--file', writeResult(root, 's1', pass('s1', BATCH1))).status, 0);
  const hold = readJsonAt(root, R, 'hold.json').pid;
  process.kill(hold, 'SIGKILL');
  for (let i = 0; i < 100 && alive(hold); i += 1) spawnSync('sleep', ['0.05']);

  const r = ex(root, env, 'report', '--run', R);
  assert.equal(r.status, 4, r.out);
  assert.ok(r.stdout.includes('outcome: INCOMPLETE'), r.out);
  assert.ok(r.stdout.includes(`report: ${R}/report.md`), r.out);
  const rep = readJsonAt(root, R, 'report.json');
  assert.equal(rep.interrupted, true);
  assert.equal(rep.pairs.length, 7);
  const keys = rep.pairs.map((p) => `${p.id} ${p.device}`);
  assert.equal(new Set(keys).size, 7, 'no pair twice');
  assert.equal(rep.pairs.filter((p) => p.spawn === 's1' && p.outcome === 'pass').length, 3);
  assert.equal(rep.pairs.find((p) => p.id === 'CART-002' && p.device === 'desktop').not_run, 'agent result missing');
  assert.deepEqual(rep.pairs.filter((p) => p.not_run === 'not assigned').map((p) => `${p.id} ${p.device}`).sort(), ['CART-002 mobile', 'CART-004 mobile', 'PDP-003 mobile']);
  assert.deepEqual(rep.not_run.map((n) => n.id), ['PDP-001', 'PDP-002']);
  assert.equal(ex(root, env, 'finish', '--run', R).status, 0);
  assert.equal(readJsonAt(root, R, 'explore.json').state, 'closed');
  assert.equal(ex(root, env, 'report', '--run', R).status, 4, 'a finished interrupted run stays incomplete');
});

test('explore report: a stop makes it BLOCKED/ENV', async () => {
  const env = lockEnv();
  const root = ready();
  const { run: R } = start(root, ['--env', 'test'], env);
  assert.equal(ex(root, env, 'assign', '--run', R, '--wave', '1').status, 0);
  const { stopRun } = await import('../regression/guard.mjs');
  stopRun('budget reached', readJsonAt(root, R, 'manifest.json'));
  const r = ex(root, env, 'report', '--run', R);
  assert.equal(r.status, 5, r.out);
  assert.ok(r.stdout.includes('outcome: BLOCKED/ENV'), r.out);
  const rep = readJsonAt(root, R, 'report.json');
  assert.ok(rep.pairs.every((p) => p.not_run === 'stopped'));
  assert.equal(rep.guard.stop.reason, 'budget reached');
  const w = ex(root, env, 'assign', '--run', R, '--wave', '2');
  assert.equal(w.status, 3, w.out);
  assert.ok(w.out.includes('refused: the run is stopped'), w.out);
  assert.equal(ex(root, env, 'repro', '--run', R).status, 3);
  assert.equal(ex(root, env, 'finish', '--run', R).status, 0);
});

test('explore repro: a claim is a bug candidate only after a fresh agent reproduces it', () => {
  const env = lockEnv();
  const root = ready();
  const { run: R } = start(root, ['--env', 'test'], env);
  assert.equal(ex(root, env, 'assign', '--run', R, '--wave', '1').status, 0);
  const bug = (title) => ({ kind: 'bug', title, steps: ['Open the cart.', 'Add a product.'], expected: 'The cart shows one item.', observed: 'FINDER-OBSERVED-TEXT' });
  const s2 = { spawn: 's2', pairs: [{ id: 'CART-002', device: 'desktop', outcome: 'fail', notes: 'FINDER-NOTES', findings: [bug('Cart stays empty')] }] };
  assert.equal(ex(root, env, 'result', '--run', R, '--spawn', 's2', '--file', writeResult(root, 's2', s2)).status, 0);
  const s1 = pass('s1', BATCH1);
  // Keys the script owns, written by an agent: dropped, never trusted.
  const forged = { ...bug('Heading missing'), id: 'F9', repro_spawn: 's9', repro: { spawn: 's9', reproduced: true, observed: 'forged' } };
  s1.pairs[0] = { ...s1.pairs[0], outcome: 'fail', findings: [forged] };
  assert.equal(ex(root, env, 'result', '--run', R, '--spawn', 's1', '--file', writeResult(root, 's1', s1)).status, 0);

  const r = ex(root, env, 'repro', '--run', R);
  assert.equal(r.status, 0, r.out);
  const repros = lines(r.stdout, 'repro: ');
  assert.equal(repros.length, 2, r.out);
  assert.ok(repros[0].startsWith('repro: F1 · CART-002 desktop · from s2 · spawn s3 · slot 1 · prompt '), repros[0]);
  assert.ok(repros[1].startsWith('repro: F2 · CART-001 desktop · from s1 · spawn s4 · slot 2 · prompt '), repros[1]);
  const prompt = fs.readFileSync(path.join(root, R, 'slots/1.prompt.md'), 'utf8');
  assert.ok(prompt.includes('Cart stays empty') && prompt.includes('Add a product.') && prompt.includes('The cart shows one item.'), prompt);
  assert.ok(!prompt.includes('FINDER-OBSERVED-TEXT') && !prompt.includes('FINDER-NOTES') && !prompt.includes('s2'), 'the reproducer never sees what the finder saw');
  assert.deepEqual(readJsonAt(root, R, 'slots/1.assign.json'), { spawn: 's3', kind: 'repro', finding: 'F1', batch: 2, device: 'desktop', project: 'desktop-chrome', account: 'shopper' });
  assert.equal(ex(root, env, 'repro', '--run', R).stdout.trim(), 'repro: none');

  const own = ex(root, env, 'result', '--run', R, '--spawn', 's2', '--file', writeResult(root, 'own', { spawn: 's2', finding: 'F1', reproduced: true }));
  assert.equal(own.status, 1, own.out);
  assert.ok(own.out.includes('refused: F1 must be reproduced by a fresh spawn (found by s2)'), own.out);
  assert.equal(ex(root, env, 'result', '--run', R, '--spawn', 's3', '--file', writeResult(root, 's3', { spawn: 's3', finding: 'F1', reproduced: true, observed: 'empty cart' })).status, 0);
  assert.equal(ex(root, env, 'result', '--run', R, '--spawn', 's4', '--file', writeResult(root, 's4', { spawn: 's4', finding: 'F2', reproduced: false, observed: 'heading shown' })).status, 0);

  assert.equal(ex(root, env, 'report', '--run', R).status, 4);
  const rep = readJsonAt(root, R, 'report.json');
  assert.deepEqual(rep.bug_candidates.map((f) => f.id), ['F1']);
  assert.deepEqual(rep.unconfirmed.map((f) => f.id), ['F2']);
  assert.equal(rep.bug_candidates[0].reproduced_by, 's3');
  assert.equal(ex(root, env, 'finish', '--run', R).status, 0);
});

test('explore report: scenario candidates, cost block, no record', () => {
  const env = lockEnv();
  const root = ready();
  const catalogBefore = ['cart.md', 'pdp.md'].map((f) => fs.readFileSync(path.join(root, '.agents/regression/scenarios', f)));
  const { run: R } = start(root, ['--env', 'test'], env);
  assert.equal(ex(root, env, 'assign', '--run', R, '--wave', '1').status, 0);
  const s1 = pass('s1', BATCH1);
  s1.pairs[0].findings = [{ kind: 'path', title: 'Sort the cart by price', steps: ['Open the cart.', 'Choose sort by price.'], observed: 'The items are sorted by price.', effect: 'read' }];
  assert.equal(ex(root, env, 'result', '--run', R, '--spawn', 's1', '--file', writeResult(root, 's1', s1)).status, 0);
  assert.equal(ex(root, env, 'assign', '--run', R, '--wave', '2').status, 0);

  const r = ex(root, env, 'report', '--run', R, '--usage', 's1=120000:60000', '--usage', 's2=90000:45000');
  assert.equal(r.status, 4, r.out);
  const rep = readJsonAt(root, R, 'report.json');
  const block = rep.scenario_candidates[0].block;
  for (const s of ['### CART-??? — Sort the cart by price', '**Status:** READY', '**Viewport:** desktop', '**Effect:** read', '**Source:** live', '**Spec:** —', '**Expected:** The items are sorted by price.']) {
    assert.ok(block.includes(s), `${s}\n${block}`);
  }
  assert.deepEqual(['cart.md', 'pdp.md'].map((f) => fs.readFileSync(path.join(root, '.agents/regression/scenarios', f))), catalogBefore, 'the catalog is never written');
  assert.deepEqual(rep.cost.spawns, [
    { spawn: 's1', tokens: 120000, duration_ms: 60000 },
    { spawn: 's2', tokens: 90000, duration_ms: 45000 },
    { spawn: 's3', tokens: null, duration_ms: null },
    { spawn: 's4', tokens: null, duration_ms: null },
  ]);
  assert.equal(rep.cost.total_tokens, 210000);
  assert.equal(rep.cost.complete, false);
  assert.ok(Number.isInteger(rep.cost.wall_ms) && rep.cost.wall_ms >= 0);
  assert.equal(rep.guard.budget.ceiling, null);
  const md = fs.readFileSync(path.join(root, R, 'report.md'), 'utf8');
  assert.ok(md.includes('never a gate'), md);
  assert.ok(md.includes('## Cost') && md.includes('unknown'), md);
  assert.ok(md.includes('Sort the cart by price'), md);
  assert.ok(!md.includes('{{'), 'every placeholder filled');

  const walk = (dir) => fs.readdirSync(dir, { withFileTypes: true }).flatMap((d) => (d.isDirectory() ? walk(path.join(dir, d.name)) : [d.name]));
  assert.ok(!walk(path.join(root, RUNS)).includes('record.json'), 'an explore run writes no record');
  const st = cli(path.join(LIB, 'run.mjs'), ['status', '--env', 'test'], root, env);
  assert.equal(st.status, 0, st.out);
  assert.equal(st.stdout.trim(), 'test no run recorded on this machine');
  assert.equal(ex(root, env, 'finish', '--run', R).status, 0);
  const status = ex(root, env, 'status');
  assert.ok(status.stdout.includes(`test explore INCOMPLETE ${path.basename(R)}`), status.out);
});

test('explore report: redaction', () => {
  const env = lockEnv();
  const root = ready((cfg) => { cfg.environments.test.redact = ['LIC-[0-9]+']; });
  const { run: R } = start(root, ['--env', 'test'], env);
  assert.equal(ex(root, env, 'assign', '--run', R, '--wave', '1').status, 0);
  const s1 = pass('s1', BATCH1);
  s1.pairs[1].notes = 'the licence LIC-12345 shows in the footer';
  // A secret across the 400-character cut: redacted before the cut, so no prefix is left.
  s1.pairs[2].notes = `${'x'.repeat(397)}LIC-67890`;
  assert.equal(ex(root, env, 'result', '--run', R, '--spawn', 's1', '--file', writeResult(root, 's1', s1)).status, 0);
  const cut = readJsonAt(root, R, 'results/s1.json').pairs[2].notes;
  assert.equal(cut.length, 400);
  assert.ok(!cut.includes('LIC'), cut);
  ex(root, env, 'report', '--run', R);
  for (const f of ['results/s1.json', 'report.json', 'report.md']) {
    const text = fs.readFileSync(path.join(root, R, f), 'utf8');
    assert.ok(!text.includes('LIC-12345'), f);
  }
  assert.ok(fs.readFileSync(path.join(root, R, 'report.json'), 'utf8').includes('the licence ‹redacted› shows'));
  assert.equal(ex(root, env, 'finish', '--run', R).status, 0);
});

after(() => {
  for (const pid of holds) { try { process.kill(pid, 'SIGTERM'); } catch { /* already finished */ } }
});
