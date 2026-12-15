// Tests of the catalog cross-checks (.claude/lib/regression/crosscheck.mjs) through the catalog.mjs
// entry: `--backlog [--candidate <dir>]` and `--delta <rev|none> [--spec | --plan [--planning]]`.
// Every root is a fresh temp git repo (user/email per command, never the global config).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

import { extractFingerprintBlock, fingerprint, currentFingerprint, loadCatalog, automationState } from '../regression/catalog.mjs';
import { validateConfig, loadConfig } from '../regression/config.mjs';
import { lintSpec } from '../regression/speclint.mjs';
import { digestFiles, sha256 } from '../regression/policy.mjs';
import { runEvidence } from '../regression/proof.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const REPO = path.join(HERE, '../../..');
const CATALOG = path.join(HERE, '../regression/catalog.mjs');
const FIX = path.join(HERE, 'fixtures/regression');
const FP_REF = path.join(REPO, '.agents/reference/qa-evidence-families.md');
const CAT = '.agents/regression/scenarios';
const SPEC = '.agents/specs/2026-11-27-cart.md';
const PLAN = '.agents/plans/active/cart.md';
const CAND = '.agents/.pending-update';
const CONFIG = { version: 1, catalog: { areas: { CART: 'Cart' } } };
const GIT = ['-c', 'user.name=t', '-c', 'user.email=t@example.invalid', '-c', 'commit.gpgsign=false', '-c', 'init.defaultBranch=main'];

const FPB = extractFingerprintBlock(REPO).block;
const tok = (id, text) => `${id} [${fingerprint(FPB, `- **${id}** ${text}`)}]`;
const keyTok = (key, text) => `${key} [${fingerprint(FPB, `- ${text}`)}]`;
const digest = (text) => crypto.createHash('sha256').update(text.replace(/\s+/g, ' ').trim()).digest('hex').slice(0, 12);

const A1 = '[reg P0] Given one line in the cart, when the quantity is raised to the maximum, then the line total follows.';
const B1 = '[reg P1] Given a valid voucher, when it is applied, then the discount shows.';
const U1 = 'Given an empty cart, when the cart opens, then the empty state shows.';
const T1 = tok('E1-1.AC1', A1);
const T2 = tok('E1-2.AC1', B1);

function write(root, rel, text) {
  fs.mkdirSync(path.dirname(path.join(root, rel)), { recursive: true });
  fs.writeFileSync(path.join(root, rel), typeof text === 'string' ? text : `${JSON.stringify(text, null, 2)}\n`);
}
const read = (root, rel) => fs.readFileSync(path.join(root, rel), 'utf8');
const remove = (root, rel) => fs.rmSync(path.join(root, rel), { recursive: true, force: true });

function git(root, ...args) {
  const r = spawnSync('git', ['-C', root, ...GIT, ...args], { encoding: 'utf8' });
  assert.equal(r.status, 0, `git ${args.join(' ')}: ${r.stderr}`);
  return r.stdout.trim();
}
function commit(root, msg = 'change') { git(root, 'add', '-A'); git(root, 'commit', '-qm', msg); }

/** A temp git repo: the `valid` fixture's backlog, the §7c reference, the catalog-only config, `files`, one base commit. */
function mkRepo(files = {}, { adopted = true } = {}) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'crosscheck-test-'));
  for (const rel of ['.agents/backlog.md', '.agents/backlog/E1-cart.md']) write(root, rel, fs.readFileSync(path.join(FIX, 'valid', rel), 'utf8'));
  write(root, '.agents/reference/qa-evidence-families.md', fs.readFileSync(FP_REF, 'utf8'));
  if (adopted) write(root, '.claude/regression.json', CONFIG);
  for (const [rel, text] of Object.entries(files)) write(root, rel, text);
  git(root, 'init', '-q');
  commit(root, 'base');
  return root;
}

const cli = (root, ...args) => spawnSync(process.execPath, [CATALOG, '--root', root, ...args], { encoding: 'utf8' });
const out = (r) => `${r.stdout}${r.stderr}`;
const has = (r, s) => assert.ok(out(r).includes(s), `expected "${s}" in:\n${out(r)}`);
const lacks = (r, s) => assert.ok(!out(r).includes(s), `unexpected "${s}" in:\n${out(r)}`);
const exit = (r, code) => assert.equal(r.status, code, out(r));

function block(id, o = {}) {
  return [
    `### ${id} — ${o.title ?? 'A cart scenario'}`,
    `- **Priority:** ${o.priority ?? 'P0'} · **Viewport:** both · **Status:** ${o.status ?? 'READY'} · **Effect:** read`,
    '- **Goal:** Check the cart.',
    '- **Steps:**',
    '  1. Open the cart.',
    `- **Expected:** ${o.expected ?? 'The cart shows its lines.'}`,
    `- **Source:** ${o.source ?? 'live'} · **Spec:** —`,
  ].join('\n');
}
const cat = (...blocks) => `# Cart\n\n${blocks.join('\n\n')}\n`;
const spec = (criteria, extra = '') => `# Design: cart\n\n**Status:** Approved (auto — team mode)\n\n## Acceptance Criteria\n\n${criteria.join('\n')}\n${extra}`;
const crit = (head, ...proofs) => [head, ...proofs.map((p) => `  - Proof: ${p}`)].join('\n');
function plan({ source = `\`${SPEC}\``, parent, scenarios, criteria = [], tasks = '' } = {}) {
  const head = ['# Feature: cart', ''];
  if (parent) head.push(`**Parent:** ${parent}`);
  else if (source !== null) head.push(`**Source spec:** ${source}`);
  if (scenarios) head.push(`**Scenarios:** ${scenarios}`);
  return `${head.join('\n')}\n\n## STEP-BY-STEP TASKS\n\n${tasks}\n\n## ACCEPTANCE CRITERIA\n\n${criteria.join('\n')}\n\n## NOTES\n\n- none\n`;
}
const epic = (ac1 = `- **E1-1.AC1** — ${A1}`, ac2 = `- **E1-1.AC2** — ${U1}`, more = '') => `# E1 — Cart

## E1-1 — Change quantity
**Summary:** Change quantity for the shop.
**Goal:** deliver change quantity.
**In scope:** the happy path and its errors.
**Out of scope:** admin tooling.
### Acceptance criteria
${ac1}
${ac2}
${more}
## E1-2 — Vouchers
**Summary:** Vouchers for the shop.
**Goal:** deliver vouchers.
**In scope:** the happy path and its errors.
**Out of scope:** admin tooling.
### Acceptance criteria
- **E1-2.AC1** — ${B1}
`;
const backlogMd = (root, edit) => edit(read(root, '.agents/backlog.md'));
const setStatus = (md, task, status) => md.replace(new RegExp(`(\\| ${task} \\|.*\\| )(TODO|WIP|DONE)( \\|)`), `$1${status}$3`);
const withdrawTask = (md, task) => md.replace(new RegExp(`(\\| ${task} \\| E1 \\| )([^|]+?)( \\|)`), '$1$2 (withdrawn)$3');
/** The candidate set of /update-backlog: backlog.md, the Epic file, the catalog files given. */
function candidate(root, { backlog, epicText, catalog = {} }) {
  write(root, `${CAND}/backlog.md`, backlog ?? read(root, '.agents/backlog.md'));
  write(root, `${CAND}/backlog/E1-cart.md`, epicText ?? read(root, '.agents/backlog/E1-cart.md'));
  for (const [name, text] of Object.entries(catalog)) write(root, `${CAND}/regression/${name}`, text);
}

// The green proof (regression.md §16.4): a lint-clean spec of the speclint fixture, bound to T1.
const SL = path.join(FIX, 'speclint');
const SPEC4 = 'e2e/regression/cart/cart-004.spec.ts';
const HELPER4 = 'e2e/regression/cart/helpers/cart.ts';
const RUN_ID = 'test-20261129T120000Z-abcd';
const block4 = (viewport = 'desktop') => [
  '### CART-004 — Open the cart',
  `- **Priority:** P0 · **Viewport:** ${viewport} · **Status:** READY · **Effect:** read`,
  '- **Goal:** Open the cart page and see it.',
  '- **Steps:**',
  '  1. Open the cart.',
  '- **Expected:** The cart heading is visible.',
  `- **Source:** ${T1} · **Spec:** ${SPEC4} › CART-004 — Open the cart`,
].join('\n');
const SPEC5 = 'e2e/regression/cart/cart-005.spec.ts';
const block5 = [
  '### CART-005 — See the cart badge',
  '- **Priority:** P1 · **Viewport:** desktop · **Status:** READY · **Effect:** read',
  '- **Goal:** See the badge.',
  '- **Steps:**',
  '  1. Open the cart.',
  '- **Expected:** The badge is visible.',
  `- **Source:** live · **Spec:** ${SPEC5} › CART-005 — See the cart badge`,
].join('\n');
const spec5 = `import { test, expect } from '../../fixtures';

test.use({ account: null });

// regression: CART-005 · source: live
test('CART-005 — See the cart badge', { tag: ['@regression'] }, async ({ page }) => {
  await page.goto('/cart');
  await expect(page.getByRole('status')).toBeVisible();
});
`;
const cfgOf = (root) => loadConfig(root).config;
const editJson = (root, rel, fn) => { const v = JSON.parse(read(root, rel)); fn(v); write(root, rel, v); };
/** Make a helper import `rel` (repo-relative) — the closure then reaches it. */
const importInHelper = (root, rel) => write(root, HELPER4, `import { X } from '../../../../${rel}';\n${read(root, HELPER4)}`);

/**
 * A committed repo whose CART-004 proof is green once `writeRecord` runs: `o.viewport`, `o.blocks`
 * (more catalog blocks), `o.before(root)` (edits before the commit), `o.untracked` (paths dropped
 * from the index after the commit, so they stay on disk untracked).
 */
function greenRepo(o = {}) {
  const root = mkRepo({ [SPEC]: spec([`- **E1-1.AC1** — ${A1}`]) });
  write(root, '.claude/regression.json', read(SL, '.claude/regression.json'));
  fs.cpSync(path.join(SL, 'e2e'), path.join(root, 'e2e'), { recursive: true });
  write(root, SPEC4, read(root, SPEC4).replace('// regression: CART-004 · source: live', `// regression: CART-004 · source: ${T1}`));
  write(root, 'e2e/playwright.config.ts', 'export default {};\n');
  write(root, `${CAT}/cart.md`, cat(block4(o.viewport), ...(o.blocks ?? [])));
  write(root, PLAN, plan({ criteria: [crit(`- **E1-1.AC1** — ${A1}`, 'scenario — CART-004')] }));
  write(root, '.agents/regression/runs/.gitignore', '*\n');
  o.before?.(root);
  commit(root, 'green');
  if (o.untracked?.length) { git(root, 'rm', '-q', '--cached', '--', ...o.untracked); git(root, 'commit', '-qm', 'untrack'); }
  // A broken fixture must fail here, not read as a deferred proof.
  const pre = cli(root);
  assert.equal(pre.status, 0, out(pre));
  const cfg = cfgOf(root);
  assert.deepEqual(validateConfig(cfg), []);
  assert.equal(automationState(root, loadCatalog(root, cfg).blocks.find((b) => b.id === 'CART-004')).state, 'verified');
  assert.deepEqual(lintSpec(root, cfg, SPEC4, 'CART-004').violations, []);
  return root;
}

/** A run record of the current inputs (`o` overrides a field; `o.edit(rec)` changes it last). */
function writeRecord(root, o = {}) {
  const cfg = cfgOf(root);
  const head = git(root, 'rev-parse', 'HEAD');
  const run = o.run ?? RUN_ID;
  const rec = {
    schema: 2, run_id: run, env: 'test', mode: o.mode ?? 'smoke', ended_at: o.ended_at ?? '2026-11-29T12:00:00.000Z', verdict: o.verdict ?? 'GREEN',
    build_sha: o.build ?? head, head_sha: o.head ?? head,
    digests: { catalog: digestFiles(root, loadCatalog(root, cfg).files), config: sha256(fs.readFileSync(path.join(root, '.claude/regression.json'))), plan: 'x' },
    evidence: runEvidence(root, cfg, o.ids ?? ['CART-004']),
    cases: o.cases ?? [{ id: 'CART-004', project: 'desktop-chrome', result: 'passed', duration_ms: 1 }],
  };
  o.edit?.(rec);
  write(root, `.agents/regression/runs/${run}/record.json`, rec);
  return rec;
}
const proofCli = (root) => cli(root, '--delta', 'none', '--plan', PLAN);
const isGreen = (r, run = RUN_ID) => { exit(r, 0); has(r, `proof CART-004 green ${run}`); lacks(r, 'deferred'); };
const isDeferred = (r, code = 0) => { exit(r, code); has(r, 'proof CART-004 deferred'); lacks(r, 'green'); };
/** A commit on a side branch `deploy` (left again for `main`): its sha. */
function sideCommit(root, files) {
  git(root, 'switch', '-q', '-c', 'deploy');
  for (const [rel, text] of Object.entries(files)) write(root, rel, text);
  commit(root, 'deploy side');
  const sha = git(root, 'rev-parse', 'HEAD');
  git(root, 'switch', '-q', 'main');
  return sha;
}

// ---------------------------------------------------------------------------------------------

test('crosscheck: not adopted — --backlog and --delta print nothing and exit 0', () => {
  const root = mkRepo({}, { adopted: false });
  for (const args of [['--backlog'], ['--delta', 'HEAD'], ['--delta', 'HEAD', '--spec', 'x.md']]) {
    const r = cli(root, ...args);
    assert.equal(r.stdout, '', args.join(' '));
    assert.equal(r.status, 0, args.join(' '));
  }
  assert.equal(cli(root).stdout, 'regression not adopted\n');
  // A GREEN record on disk changes nothing once the config is gone.
  const green = greenRepo();
  writeRecord(green);
  remove(green, '.claude/regression.json');
  const r = proofCli(green);
  assert.equal(r.stdout, '');
  assert.equal(r.status, 0);
});

test('crosscheck: --backlog reports unknown, withdrawn and superseded Source ids', () => {
  const ac3 = '[reg P0] Given two lines, when one is raised, then only its total follows.';
  const root = mkRepo({
    '.agents/backlog/E1-cart.md': epic('- **E1-1.AC1** — (withdrawn) superseded by E1-1.AC3', `- **E1-1.AC2** — ${U1}`,
      `- **E1-1.AC3** — ${ac3}\n- **E1-1.AC4** — (withdrawn) no longer needed\n`),
    'docs/discovery.md': '# Discovery\n\n## Flows\n\n### FL-1 — Checkout\n- **FL-1.A1** — Open the cart\n- **FL-1.A2** — (withdrawn) Old step\n\n'
      + '### FL-2 — Old flow (withdrawn)\n- **FL-2.A1** — A step\n\n### FL-3 — Account\n- **FL-3.A1** — (superseded by FL-4)\n\n### FL-4 — Account v2\n- **FL-4.A1** — Sign in\n',
    [`${CAT}/cart.md`]: cat(
      block('CART-001', { source: 'E9-1.AC1 [abcdef]' }), block('CART-002', { source: 'E1-1.AC9 [abcdef]' }),
      block('CART-003', { source: T1 }), block('CART-004', { source: 'E1-1.AC4 [abcdef]' }),
      block('CART-005', { source: 'FL-9' }), block('CART-006', { source: 'FL-1.A2' }), block('CART-007', { source: 'FL-2.A1' }),
      block('CART-008', { source: 'FL-3.A1' }), block('CART-009', { source: `FL-1.A1 · ${tok('E1-1.AC3', ac3)}` }),
      block('CART-010', { status: 'DROPPED (D-1)', source: 'E9-9.AC1 [abcdef]' })),
  });
  const r = cli(root, '--backlog');
  exit(r, 1);
  has(r, 'CART-001: unknown E9-1.AC1 [abcdef] — Task E9-1 absent');
  has(r, "CART-002: unknown E1-1.AC9 [abcdef] — not among E1-1's current criteria");
  has(r, `CART-003: withdrawn ${T1} — superseded by E1-1.AC3`);
  has(r, 'CART-004: withdrawn E1-1.AC4 [abcdef]');
  has(r, 'CART-005: unknown FL-9 — not in docs/discovery.md');
  has(r, 'CART-006: withdrawn FL-1.A2');
  has(r, 'CART-007: withdrawn FL-2.A1');
  has(r, 'CART-008: withdrawn FL-3.A1 — superseded by FL-4');
  lacks(r, 'CART-009');
  lacks(r, 'CART-010');
});

test('crosscheck: --backlog reports a DONE Task with a tagged criterion and no scenario', () => {
  const root = mkRepo({ [`${CAT}/cart.md`]: cat(block('CART-001', { source: 'live' })) });
  write(root, '.agents/backlog.md', backlogMd(root, (md) => setStatus(md, 'E1-1', 'DONE')));
  let r = cli(root, '--backlog');
  exit(r, 1);
  has(r, '.agents/backlog.md: E1-1: DONE with tagged criterion E1-1.AC1 and no scenario');
  lacks(r, 'E1-2:');
  write(root, `${CAT}/cart.md`, cat(block('CART-001', { source: T1 })));
  r = cli(root, '--backlog');
  exit(r, 0);
});

test('crosscheck: --backlog warns on an old fingerprint without failing', () => {
  const root = mkRepo({ [`${CAT}/cart.md`]: cat(block('CART-001', { source: 'E1-1.AC1 [000000]' })) });
  const r = cli(root, '--backlog');
  exit(r, 0);
  has(r, `warning: ${CAT}/cart.md:`);
  has(r, `CART-001: E1-1.AC1 [000000] cites an old fingerprint — re-point the Source (current [${T1.slice(-7, -1)}])`);
});

test('crosscheck: --backlog --candidate reads the candidate backlog and catalog overlay', () => {
  const root = mkRepo({ [`${CAT}/cart.md`]: cat(block('CART-001', { source: T1 })) });
  const before = read(root, `${CAT}/cart.md`);
  candidate(root, { backlog: backlogMd(root, (md) => setStatus(md, 'E1-2', 'DONE')) });
  let r = cli(root, '--backlog', '--candidate', CAND);
  exit(r, 1);
  has(r, 'E1-2: DONE with tagged criterion E1-2.AC1 and no scenario');
  candidate(root, { backlog: backlogMd(root, (md) => setStatus(md, 'E1-2', 'DONE')), catalog: { 'cart.md': cat(block('CART-001', { source: T1 }), block('CART-002', { priority: 'P1', source: T2 })) } });
  r = cli(root, '--backlog', '--candidate', CAND);
  exit(r, 0);
  write(root, `${CAND}/regression/cart.md`, cat(block('CART-001', { source: T1, priority: 'P9' })));
  r = cli(root, '--backlog', '--candidate', CAND);
  exit(r, 1);
  has(r, `${CAT}/cart.md:4: unknown Priority value P9`);
  assert.equal(read(root, `${CAT}/cart.md`), before);
  assert.equal(git(root, 'status', '--porcelain', '--', CAT), '');
});

test('crosscheck: a shared scenario keeps the citation of a live Task', () => {
  const root = mkRepo({ [`${CAT}/cart.md`]: cat(block('CART-001', { source: `${T1} · ${T2}` })) });
  const retired = backlogMd(root, (md) => setStatus(withdrawTask(md, 'E1-1'), 'E1-2', 'DONE'));
  candidate(root, { backlog: retired, catalog: { 'cart.md': cat(block('CART-001', { source: T2 })) } });
  exit(cli(root, '--backlog', '--candidate', CAND), 0);
  candidate(root, { backlog: retired, catalog: { 'cart.md': cat(block('CART-001', { status: 'DROPPED (D-1)', source: T2 })) } });
  const r = cli(root, '--backlog', '--candidate', CAND);
  exit(r, 1);
  has(r, 'E1-2: DONE with tagged criterion E1-2.AC1 and no scenario');
  // A block whose only criterion is retired becomes DROPPED and keeps that token as history.
  const two = mkRepo({ [`${CAT}/cart.md`]: cat(block('CART-001', { priority: 'P1', source: T2 }), block('CART-002', { source: T1 })) });
  candidate(two, { backlog: backlogMd(two, (md) => setStatus(withdrawTask(md, 'E1-1'), 'E1-2', 'DONE')),
    catalog: { 'cart.md': cat(block('CART-001', { priority: 'P1', source: T2 }), block('CART-002', { status: 'DROPPED (D-1)', source: T1 })) } });
  exit(cli(two, '--backlog', '--candidate', CAND), 0);
});

test('crosscheck: --delta --spec prints uncovered tokens and exits 1, then 0 once cited', () => {
  const root = mkRepo({ [SPEC]: spec([`- **E1-1.AC1** — ${A1}`, `- **E1-2.AC1** — ${B1}`, `- **E1-1.AC2** — ${U1}`]) });
  let r = cli(root, '--delta', 'HEAD', '--spec', SPEC);
  exit(r, 1);
  has(r, `uncovered ${T1} (P0) — Given one line in the cart`);
  has(r, `uncovered ${T2} (P1)`);
  lacks(r, 'E1-1.AC2');
  write(root, `${CAT}/cart.md`, cat(block('CART-001', { source: T1 }), block('CART-002', { priority: 'P1', source: T2 })));
  r = cli(root, '--delta', 'HEAD', '--spec', SPEC);
  exit(r, 0);
  has(r, 'added CART-001, CART-002');
});

test('crosscheck: --delta --spec cites an unnumbered criterion with the ticket key', () => {
  const text = '[reg P1] Given a guest, when the cart opens, then it is empty.';
  const root = mkRepo({ [SPEC]: spec([`- ${text}`]) });
  let r = cli(root, '--delta', 'HEAD', '--spec', SPEC, '--key', '#7');
  exit(r, 1);
  has(r, `uncovered ${keyTok('#7', text)} (P1)`);
  r = cli(root, '--delta', 'HEAD', '--spec', SPEC);
  exit(r, 1);
  has(r, 'tagged criterion without a backlog id — pass --key <KEY>');
  write(root, `${CAT}/cart.md`, cat(block('CART-001', { priority: 'P1', source: keyTok('#7', text) })));
  exit(cli(root, '--delta', 'HEAD', '--spec', SPEC, '--key', '#7'), 0);
});

test('crosscheck: --key takes an underscore Jira key, refuses a lower-case one (#478)', () => {
  const text = '[reg P1] Given a guest, when the cart opens, then it is empty.';
  const root = mkRepo({ [SPEC]: spec([`- ${text}`]) });
  let r = cli(root, '--delta', 'HEAD', '--spec', SPEC, '--key', 'OPS_CORE-42');
  exit(r, 1);
  has(r, `uncovered ${keyTok('OPS_CORE-42', text)} (P1)`);
  write(root, `${CAT}/cart.md`, cat(block('CART-001', { priority: 'P1', source: keyTok('OPS_CORE-42', text) })));
  exit(cli(root, '--delta', 'HEAD', '--spec', SPEC, '--key', 'OPS_CORE-42'), 0);
  r = cli(root, '--delta', 'HEAD', '--spec', SPEC, '--key', 'ops_core-42');
  exit(r, 2);
  has(r, 'is no tracker key');
});

test('crosscheck: --delta --plan reports undeclared, removed and Expected changes', () => {
  const crits = [crit(`- **E1-1.AC2** — ${U1}`, 'manual — the cart')];
  const root = mkRepo({
    [SPEC]: spec([`- **E1-1.AC2** — ${U1}`]),
    [`${CAT}/cart.md`]: cat(block('CART-001', { expected: 'Old text.' }), block('CART-002')),
  });
  write(root, PLAN, plan({ criteria: crits }));
  write(root, `${CAT}/cart.md`, cat(block('CART-001', { expected: 'New text.' }), block('CART-003')));
  let r = cli(root, '--delta', 'HEAD', '--plan', PLAN);
  exit(r, 1);
  has(r, 'undeclared CART-003');
  has(r, 'undeclared CART-001');
  has(r, 'CART-002: removed — ids are never deleted; mark it DROPPED');
  has(r, 'Expected of CART-001 changed without the recorded human yes');
  write(root, `${CAT}/cart.md`, cat(block('CART-001', { expected: 'New text.' }), block('CART-002'), block('CART-003')));
  const d = digest('New text.');
  const section = (line) => `\n## Regression scenarios\n\n- base: abc1234 (main)\n- ${line}\n`;
  const variant = (decl, approved) => {
    write(root, PLAN, plan({ criteria: crits, scenarios: `added CART-003 · changed ${decl}` }));
    write(root, SPEC, spec([`- **E1-1.AC2** — ${U1}`], section(approved)));
    return cli(root, '--delta', 'HEAD', '--plan', PLAN);
  };
  exit(variant(`CART-001 (Expected ${d})`, `changed: CART-001 (Expected) — Expected ${d} approved by Operator`), 0);
  const other = digest('Other text.');
  r = variant(`CART-001 (Expected ${other})`, `changed: CART-001 (Expected) — Expected ${other} approved by Operator`);
  exit(r, 1);
  has(r, 'Expected of CART-001 differs from the approved text');
  r = variant('CART-001', `changed: CART-001 (Expected) — Expected ${d} approved by Operator`);
  has(r, 'Expected of CART-001 changed without the recorded human yes');
  r = variant(`CART-001 (Expected ${d})`, `changed: CART-001 (Expected) — Expected ${other} approved by Operator`);
  has(r, 'Expected of CART-001 changed without the recorded human yes');
  r = variant(`CART-001 (Expected ${d})`, 'CART-001 — Expected change declined');
  exit(r, 1);
  has(r, 'Expected of CART-001 changed without the recorded human yes');
});

test('crosscheck: a prefixed scenario id neither approves nor revokes; an underscore id approves under its id_pattern (#478)', () => {
  const crits = [crit(`- **E1-1.AC2** — ${U1}`, 'manual — the cart')];
  const d = digest('New text.');
  const section = (...lines) => `\n## Regression scenarios\n\n- base: abc1234 (main)\n${lines.map((l) => `- ${l}\n`).join('')}`;
  const setup = (id, config) => {
    const files = { [SPEC]: spec([`- **E1-1.AC2** — ${U1}`]), [`${CAT}/cart.md`]: cat(block(id, { expected: 'Old text.' })) };
    if (config) files['.claude/regression.json'] = config;
    const root = mkRepo(files);
    write(root, `${CAT}/cart.md`, cat(block(id, { expected: 'New text.' })));
    return (...lines) => {
      write(root, PLAN, plan({ criteria: crits, scenarios: `changed ${id} (Expected ${d})` }));
      write(root, SPEC, spec([`- **E1-1.AC2** — ${U1}`], section(...lines)));
      return cli(root, '--delta', 'HEAD', '--plan', PLAN);
    };
  };
  const approve = (id) => `changed: ${id} (Expected) — Expected ${d} approved by Operator`;
  const variant = setup('CART-001');
  for (const prefixed of ['ops_CART-001', 'OTHER-CART-001', 'OPS.CART-001']) {
    const r = variant(approve(prefixed));
    exit(r, 1);
    has(r, 'Expected of CART-001 changed without the recorded human yes');
    exit(variant(approve('CART-001'), `${prefixed} — Expected change declined`), 0);
  }
  let r = variant(approve('CART-001'), 'CART-001 — Expected change declined');
  exit(r, 1);
  has(r, 'Expected of CART-001 changed without the recorded human yes');

  const under = setup('OPS_CART-001', { version: 1, catalog: { id_pattern: '^[A-Z][A-Z0-9_]*-[0-9]{3}$' } });
  exit(under(approve('OPS_CART-001')), 0);
  r = under(approve('OPS_CART-001'), 'OPS_CART-001 — Expected change declined');
  exit(r, 1);
  has(r, 'Expected of OPS_CART-001 changed without the recorded human yes');
  exit(under(approve('ops_cart-001')), 1);
});

test('crosscheck: --delta --plan binds each Proof: scenario to its criterion', () => {
  const root = mkRepo({
    [SPEC]: spec([`- **E1-1.AC1** — ${A1}`, `- **E1-2.AC1** — ${B1}`]),
    [`${CAT}/cart.md`]: cat(block('CART-001', { source: T1 }), block('CART-002', { priority: 'P1', source: T2 })),
  });
  write(root, PLAN, plan({ criteria: [crit(`- **E1-1.AC1** — ${A1}`, 'scenario — CART-002'), crit(`- **E1-2.AC1** — ${B1}`, 'scenario — CART-001')] }));
  let r = cli(root, '--delta', 'none', '--plan', PLAN);
  exit(r, 1);
  has(r, `Proof: scenario — CART-002 under E1-1.AC1: does not cite ${T1}`);
  has(r, `Proof: scenario — CART-001 under E1-2.AC1: does not cite ${T2}`);
  write(root, PLAN, plan({ criteria: [crit(`- **E1-1.AC1** — ${A1}`, 'scenario — CART-009'), crit(`- **E1-2.AC1** — ${B1}`)] }));
  r = cli(root, '--delta', 'none', '--plan', PLAN);
  has(r, 'Proof: scenario — CART-009 under E1-1.AC1: no such scenario');
  has(r, `no Proof: scenario under ${T2}`);
  write(root, PLAN, plan({ criteria: [crit(`- **E1-1.AC1** — ${A1}`, 'scenario — CART-001'), crit(`- **E1-2.AC1** — ${B1}`, 'scenario — CART-002')] }));
  exit(cli(root, '--delta', 'none', '--plan', PLAN), 0);
});

test("crosscheck: --delta --plan requires the source spec's tagged criteria", () => {
  const root = mkRepo({
    [SPEC]: spec([`- **E1-1.AC1** — ${A1}`, `- **E1-2.AC1** — ${B1}`]),
    [`${CAT}/cart.md`]: cat(block('CART-001', { source: T1 }), block('CART-002', { priority: 'P1', source: T2 })),
  });
  write(root, PLAN, plan({ criteria: [crit(`- **E1-1.AC1** — ${A1}`, 'scenario — CART-001')] }));
  let r = cli(root, '--delta', 'none', '--plan', PLAN);
  exit(r, 1);
  has(r, `tagged criterion ${T2} missing from the plan`);
  write(root, PLAN, plan({ criteria: [crit(`- **E1-1.AC1** — ${A1}`, 'scenario — CART-001'), crit(`- **E1-2.AC1** — ${B1.replace('[reg P1] ', '')}`, 'manual — x')] }));
  has(cli(root, '--delta', 'none', '--plan', PLAN), `tagged criterion ${T2} missing from the plan`);
  write(root, PLAN, plan({ source: '`.agents/specs/2026-01-01-absent.md`', criteria: [crit(`- **E1-1.AC1** — ${A1}`, 'scenario — CART-001')] }));
  r = cli(root, '--delta', 'none', '--plan', PLAN);
  exit(r, 1);
  has(r, 'source spec .agents/specs/2026-01-01-absent.md not found');
});

test('crosscheck: --delta --plan --planning accepts an id a catalog task adds', () => {
  const root = mkRepo({ [SPEC]: spec([`- **E1-1.AC1** — ${A1}`]) });
  const task = (implement) => `### Task 1 — UPDATE ${CAT}/cart.md\n\n- [ ]\n\n- **IMPLEMENT**: ${implement}\n- **EXPECT**: contains — ${CAT}/cart.md :: ### CART-005 — \n- **VALIDATE**: x\n`;
  write(root, PLAN, plan({ scenarios: 'added CART-005 · changed —', criteria: [crit(`- **E1-1.AC1** — ${A1}`, 'scenario — CART-005')], tasks: task(`add CART-005 citing \`${T1}\`.`) }));
  let r = cli(root, '--delta', 'HEAD', '--plan', PLAN, '--planning');
  exit(r, 0);
  r = cli(root, '--delta', 'HEAD', '--plan', PLAN);
  exit(r, 1);
  has(r, 'Proof: scenario — CART-005 under E1-1.AC1: no such scenario');
  has(r, `uncovered ${T1} (P0)`);
  write(root, PLAN, plan({ scenarios: 'added CART-005 · changed —', criteria: [crit(`- **E1-1.AC1** — ${A1}`, 'scenario — CART-005')], tasks: task('add CART-005.') }));
  r = cli(root, '--delta', 'HEAD', '--plan', PLAN, '--planning');
  exit(r, 1);
  has(r, 'Proof: scenario — CART-005 under E1-1.AC1: no such scenario');
});

test("crosscheck: --delta checks the covering scenario's priority against the tag", () => {
  const root = mkRepo({ [SPEC]: spec([`- **E1-1.AC1** — ${A1}`]), [`${CAT}/cart.md`]: cat(block('CART-001', { priority: 'P2', source: T1 })) });
  let r = cli(root, '--delta', 'none', '--spec', SPEC);
  exit(r, 1);
  has(r, 'priority CART-001 is P2, its criteria need P0');
  write(root, SPEC, spec([`- **E1-2.AC1** — ${B1}`]));
  write(root, `${CAT}/cart.md`, cat(block('CART-001', { priority: 'P0', source: T2 })));
  r = cli(root, '--delta', 'none', '--spec', SPEC);
  exit(r, 0);
  lacks(r, 'priority');
});

test("crosscheck: --delta uses the plan family's declarations", () => {
  const crits = [crit(`- **E1-1.AC2** — ${U1}`, 'manual — the cart')];
  const root = mkRepo({
    [SPEC]: spec([`- **E1-1.AC2** — ${U1}`]),
    '.agents/plans/done/cart-old.md': plan({ scenarios: 'added CART-009 · changed —', criteria: crits }),
  });
  write(root, '.agents/plans/active/cart-1-a.md', plan({ scenarios: 'added CART-001 · changed —', criteria: crits }));
  write(root, '.agents/plans/active/cart-2-b.md', plan({ scenarios: 'added CART-002 · changed —', criteria: crits }));
  write(root, `${CAT}/cart.md`, cat(block('CART-001'), block('CART-002')));
  const r = cli(root, '--delta', 'HEAD', '--plan', '.agents/plans/active/cart-1-a.md');
  exit(r, 0);
  lacks(r, 'undeclared');
  lacks(r, 'declared but unchanged');
  remove(root, '.agents/plans/active/cart-2-b.md');
  has(cli(root, '--delta', 'HEAD', '--plan', '.agents/plans/active/cart-1-a.md'), 'undeclared CART-002');
});

test('crosscheck: --delta none skips only the historical checks', () => {
  const root = mkRepo({ [SPEC]: spec([`- **E1-1.AC1** — ${A1}`]), [`${CAT}/cart.md`]: cat(block('CART-001')) });
  remove(root, `${CAT}/cart.md`);
  const r = cli(root, '--delta', 'none', '--spec', SPEC);
  exit(r, 1);
  has(r, 'delta: not evaluated — no base');
  has(r, `uncovered ${T1}`);
  lacks(r, 'removed');
});

test('crosscheck: a GREEN record bound to the current inputs makes the proof green', () => {
  const root = greenRepo();
  isDeferred(proofCli(root));
  writeRecord(root);
  isGreen(proofCli(root));
});

test('crosscheck: a spec, helper or fixtures module changed after the run leaves the proof deferred', () => {
  for (const rel of [SPEC4, HELPER4, 'e2e/fixtures.ts']) {
    const root = greenRepo();
    writeRecord(root);
    fs.appendFileSync(path.join(root, rel), '// changed after the run\n');
    commit(root, `edit ${rel}`);
    isDeferred(proofCli(root));
  }
});

test('crosscheck: no record, a record not GREEN or a record without spec digests leaves the proof deferred', () => {
  isDeferred(proofCli(greenRepo()));
  const red = greenRepo();
  writeRecord(red, { verdict: 'RED' });
  isDeferred(proofCli(red));
  const old = greenRepo();
  writeRecord(old, { edit: (rec) => { delete rec.evidence; rec.schema = 1; } });
  isDeferred(proofCli(old));
  const noKey = greenRepo();
  writeRecord(noKey, { edit: (rec) => { rec.evidence.scenarios = {}; } });
  isDeferred(proofCli(noKey));

  const LATER = '2026-11-29T13:00:00.000Z';
  const newerRed = greenRepo();
  writeRecord(newerRed);
  writeRecord(newerRed, { run: 'test-20261129T130000Z-beef', ended_at: LATER, verdict: 'RED' });
  isDeferred(proofCli(newerRed));
  const visual = greenRepo();
  writeRecord(visual);
  writeRecord(visual, { run: 'test-20261129T130000Z-beef', ended_at: LATER, mode: 'visual', cases: [] });
  isGreen(proofCli(visual));
  const truncated = greenRepo();
  writeRecord(truncated);
  write(truncated, '.agents/regression/runs/test-20261129T130000Z-beef/record.json', '{"schema": 2, "run_id": "test-');
  isDeferred(proofCli(truncated));
  for (const edit of [(rec) => { rec.cases = null; }, (rec) => { rec.ended_at = 'garbage'; }]) {
    const bad = greenRepo();
    writeRecord(bad);
    writeRecord(bad, { run: 'test-20261129T130000Z-beef', ended_at: LATER, edit });
    isDeferred(proofCli(bad));
  }

  const inputs = [
    (root) => fs.appendFileSync(path.join(root, 'e2e/playwright.config.ts'), '// changed\n'),
    (root) => editJson(root, '.claude/regression.json', (c) => { c._doc_x = 'x'; }),
    (root) => fs.appendFileSync(path.join(root, `${CAT}/cart.md`), `\n${block('CART-005')}\n`),
  ];
  for (const change of inputs) {
    const root = greenRepo();
    writeRecord(root);
    change(root);
    commit(root, 'input changed after the run');
    exit(cli(root), 0);
    isDeferred(proofCli(root));
  }
});

test('crosscheck: the evaluated code must be the deployed code', () => {
  // (a) an application commit after the deployed build.
  const after = greenRepo();
  writeRecord(after);
  write(after, 'src/app.js', 'export const fix = 1;\n');
  commit(after, 'app change');
  isDeferred(proofCli(after));
  // (b) the deployed build carries an application change HEAD lacks.
  const ahead = greenRepo();
  writeRecord(ahead, { build: sideCommit(ahead, { 'src/app.js': 'export const fix = 1;\n' }) });
  isDeferred(proofCli(ahead));
  // (c) an untracked application file; (d) the run's own report is not one.
  const untracked = greenRepo();
  writeRecord(untracked);
  write(untracked, 'src/x.js', 'export const x = 1;\n');
  isDeferred(proofCli(untracked));
  const report = greenRepo();
  writeRecord(report);
  write(report, 'e2e/.results/report.json', '{}\n');
  isGreen(proofCli(report));
  // (e) the spec authored untracked, run, then committed alone.
  const authored = greenRepo({ untracked: [SPEC4] });
  writeRecord(authored);
  isGreen(proofCli(authored));
  git(authored, 'add', '--', SPEC4);
  git(authored, 'commit', '-qm', 'spec');
  isGreen(proofCli(authored));
  // (f) two specs authored and run together bind each other's files.
  const batch = greenRepo({ blocks: [block5], before: (root) => write(root, SPEC5, spec5), untracked: [SPEC4, SPEC5] });
  writeRecord(batch, { ids: ['CART-004', 'CART-005'], cases: [{ id: 'CART-004', project: 'desktop-chrome', result: 'passed' }, { id: 'CART-005', project: 'desktop-chrome', result: 'passed' }] });
  commit(batch, 'both specs');
  isGreen(proofCli(batch));
  // (g) an application module in the closure changed on the deploy side only.
  const limits = (root) => { write(root, 'src/limits.js', 'export const X = 9;\n'); importInHelper(root, 'src/limits.js'); };
  const deployLimits = greenRepo({ before: limits });
  writeRecord(deployLimits, { build: sideCommit(deployLimits, { 'src/limits.js': 'export const X = 10;\n' }) });
  isDeferred(proofCli(deployLimits));
  // (h) the same module edited in the working tree, unstaged and staged.
  for (const stage of [false, true]) {
    const local = greenRepo({ before: limits });
    write(local, 'src/limits.js', 'export const X = 11;\n');
    if (stage) git(local, 'add', '--', 'src/limits.js');
    writeRecord(local);
    isDeferred(proofCli(local));
  }
  // (i) an untracked module the helper imports; (k) an ignored one.
  const fresh = greenRepo({ before: (root) => { write(root, 'src/new.js', 'export const X = 1;\n'); importInHelper(root, 'src/new.js'); }, untracked: ['src/new.js'] });
  writeRecord(fresh);
  isDeferred(proofCli(fresh));
  const ignored = greenRepo({ before: (root) => { write(root, '.gitignore', 'dist/\n'); write(root, 'dist/gen.js', 'export const X = 1;\n'); importInHelper(root, 'dist/gen.js'); } });
  writeRecord(ignored);
  isDeferred(proofCli(ignored));
  // (l) a symbolic build revision is no build sha; a 7-hex abbreviation is.
  const symbolic = greenRepo();
  writeRecord(symbolic, { build: 'HEAD' });
  isDeferred(proofCli(symbolic));
  const short = greenRepo();
  writeRecord(short, { build: git(short, 'rev-parse', 'HEAD').slice(0, 7) });
  isGreen(proofCli(short));
  // (m) the run was made from another checkout with other test-side code.
  const otherHead = greenRepo();
  writeRecord(otherHead, { head: sideCommit(otherHead, { 'e2e/test-data/adapter.sh': 'echo other\n' }) });
  isDeferred(proofCli(otherHead));
  // (n) a configured trailing slash on runner.spec_dir.
  const slash = greenRepo({ before: (root) => editJson(root, '.claude/regression.json', (c) => { c.runner.spec_dir = 'e2e/regression/'; }), untracked: [SPEC4] });
  writeRecord(slash);
  isGreen(proofCli(slash));
  // (j) the /execute bookkeeping: the plan moved, a new spec, both uncommitted.
  const moved = greenRepo();
  writeRecord(moved);
  fs.mkdirSync(path.join(moved, '.agents/plans/done'), { recursive: true });
  git(moved, 'mv', PLAN, '.agents/plans/done/cart.md');
  write(moved, '.agents/specs/x.md', '# x\n');
  isGreen(proofCli(moved));
});

test('crosscheck: an unobservable clause, a missing device case or a wrongly bound second use defers the proof', () => {
  const unobservable = greenRepo({ before: (root) => write(root, SPEC4, read(root, SPEC4).replace(/(\/\/ regression: CART-004 .*\n)/, '$1// regression-unobservable: CART-004 · The cart heading is visible — not observable\n')) });
  writeRecord(unobservable);
  isDeferred(proofCli(unobservable));
  const both = greenRepo({ viewport: 'both' });
  writeRecord(both);
  isDeferred(proofCli(both));
  const oneProject = greenRepo({ viewport: 'both', before: (root) => editJson(root, '.claude/regression.json', (c) => { c.runner.devices.mobile = 'desktop-chrome'; }) });
  writeRecord(oneProject);
  isDeferred(proofCli(oneProject));
  const second = greenRepo();
  writeRecord(second);
  write(second, PLAN, plan({ criteria: [crit(`- **E1-1.AC1** — ${A1}`, 'scenario — CART-004'), crit(`- **E1-2.AC1** — ${B1}`, 'scenario — CART-004')] }));
  const r = proofCli(second);
  isDeferred(r, 1);
  has(r, 'does not cite');
});

test('crosscheck: an invalid catalog stops both modes with its validation errors', () => {
  const root = mkRepo({ [SPEC]: spec([`- **E1-1.AC1** — ${A1}`]), [`${CAT}/cart.md`]: cat(block('CART-001', { priority: 'P9', source: T1 })) });
  for (const args of [['--backlog'], ['--delta', 'HEAD'], ['--delta', 'none', '--spec', SPEC]]) {
    const r = cli(root, ...args);
    exit(r, 1);
    has(r, `${CAT}/cart.md:4: unknown Priority value P9`);
    lacks(r, 'uncovered');
  }
});

test('crosscheck: --delta --plan resolves a plan moved from active to done', () => {
  const root = mkRepo({ [SPEC]: spec([`- **E1-1.AC1** — ${A1}`]) });
  write(root, PLAN, plan({ criteria: [crit(`- **E1-1.AC1** — ${A1}`, 'scenario — CART-001')] }));
  const before = cli(root, '--delta', 'none', '--plan', PLAN);
  fs.mkdirSync(path.join(root, '.agents/plans/done'), { recursive: true });
  fs.renameSync(path.join(root, PLAN), path.join(root, '.agents/plans/done/cart.md'));
  const after = cli(root, '--delta', 'none', '--plan', PLAN);
  assert.equal(after.status, before.status);
  assert.equal(after.stdout.replaceAll('/plans/done/', '/plans/active/'), before.stdout);
  has(after, 'no such scenario');
});

test('crosscheck: a quick plan with no source spec is checked on its own declarations', () => {
  const root = mkRepo({});
  write(root, PLAN, plan({ source: 'none (quick mode)', criteria: [crit(`- **AC-1** — ${U1}`, 'manual — the cart')] }));
  exit(cli(root, '--delta', 'HEAD', '--plan', PLAN), 0);
  write(root, `${CAT}/cart.md`, cat(block('CART-001')));
  const r = cli(root, '--delta', 'HEAD', '--plan', PLAN);
  exit(r, 1);
  has(r, 'undeclared CART-001');
});

test('crosscheck: a multiline criterion is hashed with its continuation lines', () => {
  const head = '[reg P0] Given one line in the cart, when the quantity is raised,';
  const cont = 'then the line total follows the new quantity.';
  const root = mkRepo({ '.agents/backlog/E1-cart.md': epic(`- **E1-1.AC1** — ${head}\n  ${cont}`) });
  const old = tok('E1-1.AC1', head);
  const cur = currentFingerprint(root, 'E1-1.AC1').fp;
  const now = `E1-1.AC1 [${cur}]`;
  assert.notEqual(old, now);
  assert.equal(now, tok('E1-1.AC1', `${head} ${cont}`));
  write(root, SPEC, spec([`- **E1-1.AC1** — ${head}`, `  ${cont}`]));
  write(root, PLAN, plan({ criteria: [`- **E1-1.AC1** — ${head}\n  ${cont}\n  - Proof: scenario — CART-001`] }));
  write(root, `${CAT}/cart.md`, cat(block('CART-001', { source: old })));
  let r = cli(root, '--delta', 'none', '--spec', SPEC);
  has(r, `uncovered ${now}`);
  r = cli(root, '--delta', 'none', '--plan', PLAN);
  has(r, `does not cite ${now}`);
  r = cli(root, '--backlog');
  has(r, `current [${cur}]`);
});

test('crosscheck: --delta reads the base catalog path from the base regression.json', () => {
  const root = mkRepo({
    '.claude/regression.json': { version: 1, catalog: { path: 'cat-a', areas: { CART: 'Cart' } } },
    'cat-a/cart.md': cat(block('CART-001', { expected: 'Old text.' }), block('CART-002')),
    [SPEC]: spec([`- **E1-1.AC2** — ${U1}`]),
  });
  write(root, '.claude/regression.json', { version: 1, catalog: { path: 'cat-b', areas: { CART: 'Cart' } } });
  remove(root, 'cat-a');
  write(root, 'cat-b/more.md', cat(block('CART-001', { expected: 'New text.' })));
  const r = cli(root, '--delta', 'HEAD', '--spec', SPEC);
  exit(r, 1);
  has(r, 'changed CART-001 (Expected)');
  has(r, 'Expected of CART-001 changed without the recorded human yes');
  has(r, 'CART-002: removed');
  lacks(r, 'added');
});

test('crosscheck: --delta reads a ./-prefixed catalog path on the base like the tree', () => {
  const root = mkRepo({
    '.claude/regression.json': { version: 1, catalog: { path: `./${CAT}/`, areas: { CART: 'Cart' } } },
    [`${CAT}/cart.md`]: cat(block('CART-001')),
  });
  let r = cli(root, '--delta', 'HEAD');
  exit(r, 0);
  lacks(r, 'added');
  write(root, `${CAT}/cart.md`, cat(block('CART-002')));
  r = cli(root, '--delta', 'HEAD');
  exit(r, 1);
  has(r, 'added CART-002');
  has(r, 'CART-001: removed — ids are never deleted; mark it DROPPED');
});

test('crosscheck: a scenario citing two criteria of one ticket covers both', () => {
  const t1 = '[reg P1] Given a guest, when the cart opens, then it is empty.';
  const t2 = '[reg P1] Given a guest, when a line is added, then the badge counts it.';
  const root = mkRepo({ [SPEC]: spec([`- ${t1}`, `- ${t2}`]) });
  write(root, `${CAT}/cart.md`, cat(block('CART-001', { priority: 'P1', source: `${keyTok('#7', t1)} · ${keyTok('#7', t2)}` })));
  exit(cli(root, '--delta', 'none', '--spec', SPEC, '--key', '#7'), 0);
  write(root, `${CAT}/cart.md`, cat(block('CART-001', { priority: 'P1', source: keyTok('#7', t1) })));
  const r = cli(root, '--delta', 'none', '--spec', SPEC, '--key', '#7');
  exit(r, 1);
  has(r, `uncovered ${keyTok('#7', t2)}`);
});

test('crosscheck: a catalog path outside the repository is refused', () => {
  for (const p of ['../outside', '/abs/scenarios']) {
    const root = mkRepo({ '.claude/regression.json': { version: 1, catalog: { path: p, areas: { CART: 'Cart' } } } });
    for (const args of [['--backlog'], ['--delta', 'HEAD']]) {
      const r = cli(root, ...args);
      exit(r, 2);
      has(r, 'catalog.path must be a repo-relative path inside the repository');
    }
    assert.ok(!fs.existsSync(path.resolve(root, '../outside')));
  }
});

test("crosscheck: nested Proof lines do not change a criterion's token", () => {
  const head = '[reg P0] Given one line in the cart, when the quantity is raised,';
  const cont = 'then the line total follows.';
  const root = mkRepo({ [SPEC]: spec([`- **E1-1.AC1** — ${head}`, `  ${cont}`]) });
  write(root, PLAN, plan({ criteria: [`- **E1-1.AC1** — ${head}\n  ${cont}\n  - Proof: test — t.test.mjs :: a case\n    that wraps\n  - Proof: scenario — CART-001`] }));
  const want = tok('E1-1.AC1', `${head} ${cont}`);
  has(cli(root, '--delta', 'none', '--spec', SPEC), `uncovered ${want}`);
  has(cli(root, '--delta', 'none', '--plan', PLAN), `uncovered ${want}`);
});

test('crosscheck: --backlog --candidate refuses dropping a citation of an active criterion', () => {
  const root = mkRepo({ [`${CAT}/cart.md`]: cat(block('CART-001', { source: `${T1} · ${T2}` })) });
  const retired = backlogMd(root, (md) => setStatus(withdrawTask(md, 'E1-1'), 'E1-2', 'WIP'));
  candidate(root, { backlog: retired, catalog: { 'cart.md': cat(block('CART-001', { source: T1 })) } });
  let r = cli(root, '--backlog', '--candidate', CAND);
  exit(r, 1);
  has(r, `CART-001: candidate drops the citation of active ${T2}`);
  candidate(root, { backlog: retired, catalog: { 'cart.md': cat(block('CART-001', { status: 'DROPPED (D-1)', source: `${T1} · ${T2}` })) } });
  r = cli(root, '--backlog', '--candidate', CAND);
  exit(r, 1);
  has(r, `CART-001: candidate drops a scenario still citing active ${T2}`);
});

test("crosscheck: completeness spans the split's peer plans", () => {
  const root = mkRepo({
    [SPEC]: spec([`- **E1-1.AC1** — ${A1}`, `- **E1-2.AC1** — ${B1}`]),
    [`${CAT}/cart.md`]: cat(block('CART-001', { source: T1 }), block('CART-002', { priority: 'P1', source: T2 })),
  });
  write(root, '.agents/plans/active/cart-1-a.md', plan({ criteria: [crit(`- **E1-1.AC1** — ${A1}`, 'scenario — CART-001')] }));
  write(root, '.agents/plans/active/cart-2-b.md', plan({ criteria: [crit(`- **E1-2.AC1** — ${B1}`, 'scenario — CART-002')] }));
  let r = cli(root, '--delta', 'none', '--plan', '.agents/plans/active/cart-1-a.md');
  exit(r, 0);
  lacks(r, 'missing from the plan');
  remove(root, '.agents/plans/active/cart-2-b.md');
  r = cli(root, '--delta', 'none', '--plan', '.agents/plans/active/cart-1-a.md');
  exit(r, 1);
  has(r, `tagged criterion ${T2} missing from the plan`);
});

test('crosscheck: a malformed tag in a tracker-only spec is an error', () => {
  const root = mkRepo({ [SPEC]: spec(['- [reg P0]Given a guest, when the cart opens, then it is empty.']) });
  remove(root, '.agents/backlog.md');
  remove(root, '.agents/backlog');
  const r = cli(root, '--delta', 'none', '--spec', SPEC, '--key', '#7');
  exit(r, 1);
  has(r, `${SPEC}:7: the tag must be followed by a space`);
});

test('crosscheck: --backlog --candidate refuses a removed block or a changed Expected', () => {
  const root = mkRepo({ [`${CAT}/cart.md`]: cat(block('CART-001', { source: T1 }), block('CART-002')) });
  candidate(root, { catalog: { 'cart.md': cat(block('CART-001', { source: T1 })) } });
  let r = cli(root, '--backlog', '--candidate', CAND);
  exit(r, 1);
  has(r, 'CART-002: candidate removes a scenario — ids are never deleted');
  candidate(root, { catalog: { 'cart.md': cat(block('CART-001', { source: T1 }), block('CART-002', { expected: 'Something else.' })) } });
  r = cli(root, '--backlog', '--candidate', CAND);
  exit(r, 1);
  has(r, 'CART-002: candidate changes Expected — /update-backlog never does');
});

test('crosscheck: a plain sub-bullet stays in the criterion text for every reader', () => {
  const root = mkRepo({ [SPEC]: spec([`- **E1-1.AC1** — ${A1}`, '  - and the badge shows the new count']) });
  write(root, '.agents/backlog.md', backlogMd(root, (md) => md.replace(/(\| E1-1 \|.*\| TODO \| — \| )— \|/, `$1${SPEC} |`)));
  commit(root);
  const cur = currentFingerprint(root, 'E1-1.AC1').fp;
  const want = `E1-1.AC1 [${cur}]`;
  // Fixed vector, independent of fingerprint(): sha256 of the normalised joined text (tag stripped), first six hex.
  assert.equal(want, 'E1-1.AC1 [92b1a3]');
  write(root, PLAN, plan({ criteria: [`- **E1-1.AC1** — ${A1}\n  - and the badge shows the new count\n  - Proof: scenario — CART-001`] }));
  has(cli(root, '--delta', 'none', '--spec', SPEC), `uncovered ${want}`);
  has(cli(root, '--delta', 'none', '--plan', PLAN), `uncovered ${want}`);
});

test("crosscheck: the plan's tag must equal the source spec's", () => {
  const root = mkRepo({ [SPEC]: spec([`- **E1-1.AC1** — ${A1}`]), [`${CAT}/cart.md`]: cat(block('CART-001', { priority: 'P2', source: T1 })) });
  write(root, PLAN, plan({ criteria: [crit(`- **E1-1.AC1** — ${A1.replace('[reg P0]', '[reg P2]')}`, 'scenario — CART-001')] }));
  const r = cli(root, '--delta', 'none', '--plan', PLAN);
  exit(r, 1);
  has(r, `tag of ${T1} is P2 in the plan, P0 in the source spec`);
});

test("crosscheck: a merge of the line into the branch attributes only the Task's own changes", () => {
  const crits = [crit(`- **E1-1.AC2** — ${U1}`, 'manual — the cart')];
  const root = mkRepo({ [SPEC]: spec([`- **E1-1.AC2** — ${U1}`]), [`${CAT}/cart.md`]: cat(block('CART-001')) });
  git(root, 'checkout', '-qb', 'task');
  write(root, `${CAT}/cart.md`, cat(block('CART-001'), block('CART-011')));
  write(root, PLAN, plan({ scenarios: 'added CART-011 · changed —', criteria: crits }));
  commit(root, 'task');
  git(root, 'checkout', '-q', 'main');
  write(root, `${CAT}/more.md`, cat(block('CART-010', { expected: 'First text.' })));
  commit(root, 'line adds CART-010');
  write(root, `${CAT}/more.md`, cat(block('CART-010', { expected: 'Second text.' })));
  commit(root, 'line edits CART-010');
  git(root, 'checkout', '-q', 'task');
  git(root, 'merge', '-q', '--no-edit', 'main');
  const r = cli(root, '--delta', 'main', '--plan', PLAN);
  exit(r, 0);
  lacks(r, 'CART-010');
  has(r, 'added CART-011');
});

test('crosscheck: a catalog directory behind a symlink outside the repository is refused', () => {
  const outside = fs.mkdtempSync(path.join(os.tmpdir(), 'crosscheck-outside-'));
  const root = mkRepo({ '.claude/regression.json': { version: 1, catalog: { path: 'link/scenarios', areas: { CART: 'Cart' } } } });
  fs.symlinkSync(outside, path.join(root, 'link'));
  for (const args of [['--backlog'], ['--delta', 'HEAD']]) {
    const r = cli(root, ...args);
    exit(r, 2);
    has(r, 'catalog path resolves outside the repository: link/scenarios');
  }
  assert.deepEqual(fs.readdirSync(outside), []);
});

test('crosscheck: an umbrella sub-step resolves its source spec through its parent', () => {
  const root = mkRepo({
    [SPEC]: spec([`- **E1-1.AC1** — ${A1}`, `- **E1-2.AC1** — ${B1}`]),
    [`${CAT}/cart.md`]: cat(block('CART-001', { source: T1 })),
  });
  write(root, '.agents/plans/active/cart.md', plan({ criteria: [] }));
  write(root, '.agents/plans/active/cart-1-a.md', plan({ parent: '[cart.md](./cart.md)', criteria: [crit(`- **E1-1.AC1** — ${A1}`, 'scenario — CART-001')] }));
  const r = cli(root, '--delta', 'none', '--plan', '.agents/plans/active/cart-1-a.md');
  exit(r, 1);
  has(r, `tagged criterion ${T2} missing from the plan`);
  lacks(r, 'uncovered');
});

test('crosscheck: two tagged criteria with the same token are ambiguous', () => {
  const root = mkRepo({ [SPEC]: spec(['- [reg P1] Open [the cart](a.md) page.', '- [reg P1] Open [the cart](b.md) page.']) });
  const r = cli(root, '--delta', 'none', '--spec', SPEC, '--key', '#7');
  exit(r, 1);
  has(r, `ambiguous ${keyTok('#7', '[reg P1] Open the cart page.')} — criteria at 7, 8 hash the same; reword one`);
  lacks(r, 'uncovered');
});

test('crosscheck: --backlog reports an invalid adoption.md on a keyed Task', () => {
  const root = mkRepo({ [`${CAT}/cart.md`]: cat(block('CART-001', { source: 'live' })) });
  const adoption = fs.readFileSync(path.join(HERE, 'fixtures/adoption/client/.agents/backlog/adoption.md'), 'utf8').replace('**Order author:** Dev Lead\n', '');
  write(root, '.agents/backlog.md', backlogMd(root, (md) => setStatus(md, 'E1-1', 'DONE').replace(/^(\| E1-1 \|.*\| DONE \| )—( \| — \|)$/m, '$1CART-1$2')));
  assert.match(read(root, '.agents/backlog.md'), /\| DONE \| CART-1 \|/);
  write(root, '.agents/backlog/adoption.md', adoption);
  const r = cli(root, '--backlog');
  exit(r, 1);
  has(r, '.agents/backlog.md: E1-1: adoption.md is invalid — adoption.md line 0: ');
  lacks(r, 'DONE with tagged criterion E1-1.AC1');
});
