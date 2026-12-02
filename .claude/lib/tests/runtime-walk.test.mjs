// CLI tests of the runtime walk runner (.claude/lib/runtime-walk/walk.mjs): the plan section parser,
// the endpoint and command runs, skips, the look delta, the base worktree, the server-log watch and
// the verdict over the expected observation set. Every case runs the CLI by its real path in a temp
// root — never the real ~, no browser; the only network is a stub app on 127.0.0.1.
// Contract: .agents/reference/runtime-smoke.md → The walk.
import { test, after } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import http from 'node:http';
import { spawn, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fs.realpathSync(fileURLToPath(import.meta.url)));
const WALK = fs.realpathSync(path.join(HERE, '../runtime-walk/walk.mjs'));
const LEDGER = path.join(HERE, '../qa-ledger.sh');

const tmp = (p = 'runtime-walk-') => fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), p)));

function cli(args, { cwd, env } = {}) {
  return new Promise((resolve) => {
    const child = spawn(process.execPath, [WALK, ...args], { cwd: cwd ?? tmp(), env: env ?? process.env });
    let stdout = '';
    let stderr = '';
    child.stdout.on('data', (d) => { stdout += d; });
    child.stderr.on('data', (d) => { stderr += d; });
    child.on('close', (status) => resolve({ status, stdout, stderr, out: stdout + stderr }));
  });
}

const SPEC_EXAMPLE = [
  '- F1 — page `/orders/new` — action: fill name "A", Save → expect: 201 on POST /api/orders, toast "Saved" — edge: Save with empty name → expect: 422, field error "Required"',
  '- F2 — endpoint `POST /api/orders` — action: body {"name":"A"} → expect: 201 — edge: body {} → expect: 422',
  '- F3 — command `bash .claude/lib/foo.sh run x` — action: → expect: exit 0, stdout contains "done" — edge: `… run` (no arg) → expect: exit 2, stderr contains "usage"',
  '- R1 — repro of AC-3 (bug fix) — page `/orders/7` — action: open → expect after the fix: total "12.50"',
  '- S1 — screen `/orders` — unchanged',
  '- S2 — screen `/orders/new` — changed: `form .summary-card`',
];

function planWith(root, lines, { section = true } = {}) {
  const body = ['# Feature: x', '', '## VALIDATION COMMANDS', '', 'none', ''];
  if (section) body.push('## RUNTIME WALK', '', ...lines, '', '---', ''); // a plan's thematic break before the next heading
  body.push('## ACCEPTANCE CRITERIA', '', '- AC-1 — x', '');
  const file = path.join(root, 'plan.md');
  fs.writeFileSync(file, body.join('\n'));
  return file;
}

async function parsed(root, lines) {
  const plan = planWith(root, lines);
  const out = path.join(root, 'walk.json');
  const r = await cli(['parse', '--plan', plan, '--out', out], { cwd: root });
  assert.equal(r.status, 0, r.out);
  return { walk: out, data: JSON.parse(fs.readFileSync(out, 'utf8')) };
}

const writeResult = (dir, key, value) => {
  fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(path.join(dir, `${key}.json`), JSON.stringify(value));
};
const pageResult = (walkId, key, over = {}) => ({
  schema: 1, walk: walkId, key, surface: 'page', expected: 'x', actual: 'x', ok: true, errors: [], expected_statuses: [], ...over,
});
const verdict = (root, walk, results, extra = []) => cli(['verdict', '--walk', walk, '--results', results, ...extra], { cwd: root });

function git(cwd, ...args) {
  const r = spawnSync('git', args, { cwd, encoding: 'utf8' });
  assert.equal(r.status, 0, `git ${args.join(' ')}: ${r.stderr}`);
  return r.stdout.trim();
}
function repo() {
  const root = tmp('runtime-walk-repo-');
  git(root, 'init', '-q');
  git(root, 'config', 'user.email', 't@example.com');
  git(root, 'config', 'user.name', 't');
  git(root, 'config', 'commit.gpgsign', 'false');
  return root;
}
const ledgerState = (cwd) => {
  const r = spawnSync('bash', [LEDGER, 'state'], { cwd, encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  return r.stdout.trim();
};

const servers = [];
after(() => { for (const s of servers) s.close(); });

// ---------------------------------------------------------------------------------------------

test('parse turns a RUNTIME WALK section into the expected observation set', async () => {
  const root = tmp();
  const { data } = await parsed(root, SPEC_EXAMPLE);
  assert.deepEqual(data.entries.map((e) => e.id), ['F1', 'F2', 'F3', 'R1', 'S1', 'S2']);
  assert.deepEqual(data.expected, ['F1.action', 'F1.edge', 'F2.action', 'F2.edge', 'F3.action', 'F3.edge', 'R1.action', 'S1', 'S2']);
  assert.equal(data.entries.find((e) => e.id === 'S2').changed, 'form .summary-card');
  assert.equal(data.entries.find((e) => e.id === 'R1').criterion, 'AC-3');
  assert.match(data.id, /^[0-9a-f]{12}$/);
  const other = await parsed(tmp(), SPEC_EXAMPLE.slice(0, 5));
  assert.notEqual(other.data.id, data.id);
});

test('parse reports no section and none as no walk, and a malformed line as SKIPPED', async () => {
  const root = tmp();
  const noSection = planWith(root, [], { section: false });
  let r = await cli(['parse', '--plan', noSection, '--out', path.join(root, 'w.json')], { cwd: root });
  assert.equal(r.status, 4, r.out);
  assert.equal(r.stdout.trim(), 'walk: no section');
  // A section shown inside a code fence is no section.
  fs.writeFileSync(noSection, ['# x', '', '```markdown', '## RUNTIME WALK', '', '- S1 — screen `/a` — unchanged', '```', ''].join('\n'));
  r = await cli(['parse', '--plan', noSection, '--out', path.join(root, 'w.json')], { cwd: root });
  assert.equal(r.status, 4, r.out);
  assert.equal(r.stdout.trim(), 'walk: no section');
  r = await cli(['parse', '--plan', planWith(root, ['none — docs only']), '--out', path.join(root, 'w.json')], { cwd: root });
  assert.equal(r.status, 4, r.out);
  assert.equal(r.stdout.trim(), 'walk: none — docs only');
  r = await cli(['parse', '--plan', planWith(root, ['- F1 — page']), '--out', path.join(root, 'w.json')], { cwd: root });
  assert.equal(r.status, 3, r.out);
  assert.ok(r.stdout.startsWith('SKIPPED — RUNTIME WALK section malformed: '), r.out);
});

test('endpoint walk on a stub app: a 500 on the action is a finding', async () => {
  const server = http.createServer((req, res) => {
    let body = '';
    req.on('data', (d) => { body += d; });
    req.on('end', () => {
      const json = JSON.parse(body || '{}');
      if (req.method === 'POST' && req.url === '/api/orders') {
        res.writeHead(json.name ? 500 : 422, { 'content-type': 'application/json' });
        res.end(JSON.stringify({ error: json.name ? 'boom' : 'Required' }));
      } else { res.writeHead(404); res.end(); }
    });
  });
  servers.push(server);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const url = `http://127.0.0.1:${server.address().port}`;
  const root = tmp();
  const { walk } = await parsed(root, [SPEC_EXAMPLE[1]]);
  const results = path.join(root, 'results');
  const run = await cli(['run', '--walk', walk, '--results', results, '--url', url], { cwd: root });
  assert.equal(run.status, 0, run.out);
  const r = await verdict(root, walk, results);
  assert.match(r.stdout, /^Runtime smoke: FAIL$/m, r.out);
  const action = r.stdout.split('\n').find((l) => l.startsWith('Walk: F2 endpoint POST /api/orders — action → expected 201 · actual 500'));
  assert.ok(action, r.out);
  assert.ok(action.endsWith('— FINDING'), action);
  assert.ok(action.includes(`${url}/api/orders`), action);
  assert.ok(r.stdout.includes('Walk: F2 edge — expected 422 · actual 422 — ok'), r.out);
});

test('a page result with a console error after the action or on entry load is a finding; an ignored message is context', async () => {
  const root = tmp();
  const { walk, data } = await parsed(root, [SPEC_EXAMPLE[0]]);
  const run = async (phase, text, extra = []) => {
    const results = tmp('runtime-walk-results-');
    writeResult(results, 'F1.action', pageResult(data.id, 'F1.action', { errors: [{ kind: 'console', phase, text }] }));
    writeResult(results, 'F1.edge', pageResult(data.id, 'F1.edge'));
    return verdict(root, walk, results, extra);
  };
  let r = await run('action', 'TypeError: x');
  assert.match(r.stdout, /^Runtime smoke: FAIL$/m, r.out);
  assert.match(r.stdout, /^Walk: F1 page \/orders\/new — action → .* — FINDING$/m, r.out);
  assert.ok(r.stdout.includes('Walk: error — TypeError: x'), r.out);
  r = await run('entry', 'TypeError: x');
  assert.match(r.stdout, /^Runtime smoke: FAIL$/m, r.out);
  const qaEnv = path.join(root, 'qa-env.json');
  fs.writeFileSync(qaEnv, JSON.stringify({ runtime_walk: { ignore_errors: ['React DevTools'] } }));
  r = await run('entry', 'Download the React DevTools', ['--qa-env', qaEnv]);
  assert.match(r.stdout, /^Runtime smoke: PASS$/m, r.out);
  assert.doesNotMatch(r.stdout, /FINDING/, r.out);
  assert.match(r.stdout, /^Walk: errors — .*; ignored 1 \(runtime_walk\.ignore_errors\)$/m, r.out);
  assert.match(r.stdout, /^Walk: ignored — Download the React DevTools$/m, r.out);
});

test('a page result whose entry navigation failed after readiness is a finding, a launch failure is not run', async () => {
  const root = tmp();
  const { walk } = await parsed(root, [SPEC_EXAMPLE[0]]);
  const run = async (raw) => {
    const results = tmp('runtime-walk-results-');
    writeResult(results, 'F1.action', raw);
    writeResult(results, 'F1.edge', raw);
    return verdict(root, walk, results);
  };
  let r = await run({ status: 'error', step: 'navigate default', error: 'HTTP 500 at http://127.0.0.1:1/x' });
  assert.match(r.stdout, /^Runtime smoke: FAIL$/m, r.out);
  assert.match(r.stdout, /^Walk: F1 page \/orders\/new — action → .*HTTP 500 at http:\/\/127\.0\.0\.1:1\/x.* — FINDING$/m, r.out);
  r = await run({ status: 'error', step: 'launch', error: 'browserType.launch: no chromium' });
  assert.match(r.stdout, /^Walk: F1 page \/orders\/new — action → not run — browserType\.launch: no chromium$/m, r.out);
  assert.doesNotMatch(r.stdout, /FINDING/, r.out);
  r = await run({ status: 'hard-limit', step: 'observe default', error: 'hard limit 120000 ms reached at step observe default' });
  assert.match(r.stdout, /^Walk: F1 page \/orders\/new — action → not run — hard limit at observe default$/m, r.out);
});

test('a two-flow walk with one result file is WARN with the missing flow not run', async () => {
  const root = tmp();
  const { walk, data } = await parsed(root, SPEC_EXAMPLE.slice(0, 2));
  const results = tmp('runtime-walk-results-');
  writeResult(results, 'F2.action', { ...pageResult(data.id, 'F2.action'), surface: 'endpoint' });
  writeResult(results, 'F2.edge', { ...pageResult(data.id, 'F2.edge'), surface: 'endpoint' });
  let r = await verdict(root, walk, results);
  assert.match(r.stdout, /^Runtime smoke: WARN$/m, r.out);
  assert.match(r.stdout, /^Walk: F1 page \/orders\/new — action → not run — no result file$/m, r.out);
  writeResult(results, 'F1.action', pageResult('000000000000', 'F1.action'));
  r = await verdict(root, walk, results);
  assert.match(r.stdout, /^Runtime smoke: WARN$/m, r.out);
  assert.match(r.stdout, /^Walk: F1 page \/orders\/new — action → not run — result belongs to another walk$/m, r.out);
});

test('clean parts with a skipped part is WARN naming what did not run', async () => {
  const root = tmp();
  const { walk, data } = await parsed(root, [SPEC_EXAMPLE[0], SPEC_EXAMPLE[4]]);
  const results = tmp('runtime-walk-results-');
  writeResult(results, 'F1.action', pageResult(data.id, 'F1.action'));
  writeResult(results, 'F1.edge', pageResult(data.id, 'F1.edge'));
  const s = await cli(['skip', '--walk', walk, '--results', results, '--keys', 'look', '--reason', 'visual lane not adopted (/setup:regression --visual)'], { cwd: root });
  assert.equal(s.status, 0, s.out);
  const r = await verdict(root, walk, results);
  assert.match(r.stdout, /^Runtime smoke: WARN$/m, r.out);
  assert.ok(r.stdout.includes('Walk: S1 /orders — not run — visual lane not adopted (/setup:regression --visual)'), r.out);
});

test('skipped app parts reach the verdict; nothing run is SKIPPED, never PASS', async () => {
  const root = tmp();
  const { walk } = await parsed(root, [SPEC_EXAMPLE[0], SPEC_EXAMPLE[1], SPEC_EXAMPLE[4]]);
  const results = tmp('runtime-walk-results-');
  const s = await cli(['skip', '--walk', walk, '--results', results, '--keys', 'app', '--reason', 'no env_pool contract'], { cwd: root });
  assert.equal(s.status, 0, s.out);
  let r = await verdict(root, walk, results);
  assert.match(r.stdout, /^Runtime smoke: SKIPPED — no env_pool contract$/m, r.out);
  assert.doesNotMatch(r.stdout, /PASS/, r.out);
  r = await verdict(root, walk, tmp('runtime-walk-empty-'));
  assert.match(r.stdout, /^Runtime smoke: SKIPPED — nothing ran$/m, r.out);
});

test('a repro row shows before from the red line or not recorded, and after', async () => {
  const root = tmp();
  const { walk, data } = await parsed(root, [SPEC_EXAMPLE[3]]);
  const results = tmp('runtime-walk-results-');
  writeResult(results, 'R1.action', pageResult(data.id, 'R1.action', { actual: 'total "12.50"' }));
  let r = await verdict(root, walk, results);
  assert.ok(r.stdout.includes('Walk: R1 repro AC-3 — before: not recorded · after: total "12.50" — ok'), r.out);
  fs.writeFileSync(path.join(results, 'R1.before.txt'), 'expected "12.50", got "0.00"\n');
  r = await verdict(root, walk, results);
  assert.ok(r.stdout.includes('Walk: R1 repro AC-3 — before: expected "12.50", got "0.00" · after: total "12.50" — ok'), r.out);
});

test('a command flow runs in a disposable copy with a minimal env', async () => {
  const root = repo();
  fs.writeFileSync(path.join(root, 'tool.sh'), 'echo done\necho x > written.txt\necho "${ENV_POOL_DIR:-unset}"\n');
  git(root, 'add', 'tool.sh');
  git(root, 'commit', '-q', '-m', 'init');
  fs.writeFileSync(path.join(root, 'tool.sh'), 'echo done\necho x > written.txt\necho "${ENV_POOL_DIR:-unset}"\necho MARKER-UNCOMMITTED\n');
  const side = tmp('runtime-walk-side-');
  const { walk } = await parsed(side, [
    '- F3 — command `tool` — action: `sh tool.sh` → expect: exit 0, stdout contains "done" — edge: `sh tool.sh` → expect: exit 0, stdout contains "unset"',
  ]);
  const before = ledgerState(root);
  const results = path.join(side, 'results');
  const run = await cli(['run', '--walk', walk, '--results', results, '--root', root], { cwd: root, env: { ...process.env, ENV_POOL_DIR: '/should/not/leak' } });
  assert.equal(run.status, 0, run.out);
  const action = JSON.parse(fs.readFileSync(path.join(results, 'F3.action.json'), 'utf8'));
  const edge = JSON.parse(fs.readFileSync(path.join(results, 'F3.edge.json'), 'utf8'));
  assert.equal(action.ok, true, JSON.stringify(action));
  assert.equal(edge.ok, true, JSON.stringify(edge));
  assert.ok(action.actual.includes('MARKER-UNCOMMITTED'), action.actual);
  assert.ok(!fs.existsSync(path.join(root, 'written.txt')));
  assert.equal(ledgerState(root), before);
  const r = await verdict(side, walk, results);
  assert.match(r.stdout, /^Runtime smoke: PASS$/m, r.out);
  assert.match(r.stdout, /^Screen: tool$/m, r.out);
});

test('a command flow runs in a git work tree copy, and only in the run without a slot url', async () => {
  const root = repo();
  fs.writeFileSync(path.join(root, 'tool.sh'), 'git rev-parse --is-inside-work-tree\ngit status --porcelain | wc -l | tr -d " "\n');
  git(root, 'add', 'tool.sh');
  git(root, 'commit', '-q', '-m', 'init');
  const side = tmp('runtime-walk-side-');
  const { walk } = await parsed(side, [
    '- F3 — command `tool` — action: `sh tool.sh` → expect: exit 0, stdout contains "true" — edge: `sh tool.sh` → expect: exit 0, stdout contains "0"',
  ]);
  const results = path.join(side, 'results');
  let run = await cli(['run', '--walk', walk, '--results', results, '--root', root, '--url', 'http://127.0.0.1:1'], { cwd: root });
  assert.equal(run.status, 0, run.out);
  assert.equal(run.stdout.trim(), 'run: 0 observations');
  assert.ok(!fs.existsSync(path.join(results, 'F3.action.json')), 'a slot run leaves the commands to their own call');
  run = await cli(['run', '--walk', walk, '--results', results, '--root', root], { cwd: root });
  assert.equal(run.status, 0, run.out);
  const action = JSON.parse(fs.readFileSync(path.join(results, 'F3.action.json'), 'utf8'));
  assert.equal(action.ok, true, JSON.stringify(action));
  assert.equal(JSON.parse(fs.readFileSync(path.join(results, 'F3.edge.json'), 'utf8')).ok, true);
});

const put = (root, rel, text, mode) => {
  fs.mkdirSync(path.dirname(path.join(root, rel)), { recursive: true });
  fs.writeFileSync(path.join(root, rel), text);
  if (mode) fs.chmodSync(path.join(root, rel), mode);
};
const readResults = (results) => ['action', 'edge'].map((k) => JSON.parse(fs.readFileSync(path.join(results, `F3.${k}.json`), 'utf8')));
async function runCommandWalk(root, line) {
  const side = tmp('runtime-walk-side-');
  const { walk } = await parsed(side, [line]);
  const results = path.join(side, 'results');
  const run = await cli(['run', '--walk', walk, '--results', results, '--root', root], { cwd: root });
  assert.equal(run.status, 0, run.out);
  return { side, walk, results };
}

test('a command flow importing an installed node_modules dependency passes', async () => {
  const root = repo();
  put(root, '.gitignore', 'node_modules/\n');
  put(root, 'node_modules/dep/index.js', "module.exports = 'dep-ok';");
  put(root, 'packages/[a]/node_modules/dep2/index.js', "module.exports = 'dep2-ok';");
  put(root, 'tool.js', "console.log(require('dep'));\n");
  put(root, 'packages/[a]/tool.js', "console.log(require('dep2'));\n");
  git(root, 'add', '-A');
  git(root, 'commit', '-q', '-m', 'init');
  const before = ledgerState(root);
  const { side, walk, results } = await runCommandWalk(root,
    '- F3 — command `tool` — action: `node tool.js` → expect: exit 0, stdout contains "dep-ok" — edge: `node "packages/[a]/tool.js"` → expect: exit 0, stdout contains "dep2-ok"');
  for (const res of readResults(results)) assert.equal(res.ok, true, JSON.stringify(res));
  const r = await verdict(side, walk, results);
  assert.match(r.stdout, /^Runtime smoke: PASS$/m, r.out);
  assert.doesNotMatch(r.stdout, /FINDING/, r.out);
  assert.equal(fs.readFileSync(path.join(root, 'node_modules/dep/index.js'), 'utf8'), "module.exports = 'dep-ok';");
  assert.equal(ledgerState(root), before);
});

test("a command flow runs a linked virtualenv's program", async () => {
  const root = repo();
  put(root, '.gitignore', 'env-tools/\n');
  put(root, 'env-tools/pyvenv.cfg', 'home = /usr/bin\n');
  put(root, 'env-tools/bin/tool', '#!/bin/sh\necho venv-ok\n', 0o755);
  put(root, 'README', 'x\n');
  git(root, 'add', '-A');
  git(root, 'commit', '-q', '-m', 'init');
  const { results } = await runCommandWalk(root,
    "- F3 — command `venv` — action: `env-tools/bin/tool` → expect: exit 0, stdout contains \"venv-ok\" — edge: `echo \"b=$PYTHONDONTWRITEBYTECODE extra=$(env | cut -d= -f1 | grep -cvxE 'PATH|LANG|HOME|TMPDIR|PYTHONDONTWRITEBYTECODE|PWD|SHLVL|_|OLDPWD|__CF_USER_TEXT_ENCODING')\"` → expect: exit 0, stdout contains \"b=1 extra=0\"");
  for (const res of readResults(results)) assert.equal(res.ok, true, JSON.stringify(res));
});

test('the copy links only dependency directories and stays a clean work tree', async () => {
  const root = repo();
  put(root, '.gitignore', 'node_modules/\ndist/\n.venv/\n');
  put(root, 'node_modules/dep/index.js', "module.exports = 'dep-ok';");
  put(root, 'packages/[a]/node_modules/dep2/index.js', "module.exports = 'dep2-ok';");
  put(root, 'dist/out.txt', 'out\n');
  fs.mkdirSync(path.join(root, 'dist/pyvenv.cfg'));
  put(root, '.venv/bin/tool', '#!/bin/sh\n', 0o755);
  put(root, 'check.sh', [
    'test -e dist && echo "dist present" || echo "dist absent"',
    'test -e .venv && echo "venv present" || echo "venv absent"',
    'test -L node_modules && echo "nm linked"',
    'test -L "packages/[a]/node_modules" && test -f "packages/[a]/node_modules/dep2/index.js" && echo "ws linked"',
    's=$(git status --porcelain) && [ -z "$s" ] && echo "clean tree"',
    '',
  ].join('\n'));
  put(root, 'packages/a/keep.txt', 'keep\n');
  git(root, 'add', '-A');
  git(root, 'commit', '-q', '-m', 'init');
  const { results } = await runCommandWalk(root,
    '- F3 — command `copy` — action: `sh check.sh` → expect: exit 0, stdout contains "dist absent", stdout contains "venv absent", stdout contains "nm linked", stdout contains "ws linked", stdout contains "clean tree" — edge: `touch packages/a/node_modules && git status --porcelain` → expect: exit 0, stdout contains "?? packages/a/node_modules"');
  for (const res of readResults(results)) assert.equal(res.ok, true, JSON.stringify(res));
});

test('a command flow importing a dependency the checkout does not have stays a finding', async () => {
  const root = repo();
  put(root, '.gitignore', 'node_modules/\n');
  put(root, 'node_modules/dep/index.js', "module.exports = 'dep-ok';");
  put(root, 'tool.js', "console.log(require('absent'));\n");
  git(root, 'add', '-A');
  git(root, 'commit', '-q', '-m', 'init');
  const { side, walk, results } = await runCommandWalk(root,
    '- F3 — command `tool` — action: `node tool.js` → expect: exit 0, stdout contains "x" — edge: `node tool.js` → expect: exit 1, stderr contains "Cannot find module"');
  const r = await verdict(side, walk, results);
  assert.match(r.stdout, /^Runtime smoke: FAIL$/m, r.out);
  const lines = r.stdout.split('\n');
  const action = lines.find((l) => l.startsWith('Walk: F3 ') && l.includes('— action →'));
  assert.ok(action && action.endsWith('— FINDING'), r.out);
  const edge = lines.find((l) => l.startsWith('Walk: F3 edge'));
  assert.ok(edge && edge.endsWith('— ok'), r.out);
});

test('an ignored node_modules symlink is linked', async () => {
  const root = repo();
  put(root, '.gitignore', 'node_modules\nvendor-nm/\n');
  put(root, 'vendor-nm/dep/index.js', "module.exports = 'link-ok';");
  fs.symlinkSync('vendor-nm', path.join(root, 'node_modules'), 'dir');
  put(root, 'tool.js', "console.log(require('dep'));\n");
  git(root, 'add', '-A');
  git(root, 'commit', '-q', '-m', 'init');
  const { results } = await runCommandWalk(root,
    '- F3 — command `tool` — action: `node tool.js` → expect: exit 0, stdout contains "link-ok" — edge: `s=$(git status --porcelain) && [ -z "$s" ] && echo "clean tree"` → expect: exit 0, stdout contains "clean tree"');
  for (const res of readResults(results)) assert.equal(res.ok, true, JSON.stringify(res));
});

test('a dependency directory nested in a linked virtualenv is reached through it', async () => {
  const root = repo();
  put(root, '.gitignore', 'env/*\n');
  put(root, 'env/pyvenv.cfg', 'home = /usr/bin\n');
  put(root, 'env/bin/tool', '#!/bin/sh\necho env-ok\n', 0o755);
  put(root, 'env/node_modules/d/index.js', "module.exports = 'nested-ok';");
  put(root, 'README', 'x\n');
  git(root, 'add', '-A');
  git(root, 'commit', '-q', '-m', 'init');
  const { results } = await runCommandWalk(root,
    '- F3 — command `env` — action: `env/bin/tool` → expect: exit 0, stdout contains "env-ok" — edge: `node -e "console.log(require(\'./env/node_modules/d\'))"` → expect: exit 0, stdout contains "nested-ok"');
  for (const res of readResults(results)) assert.equal(res.ok, true, JSON.stringify(res));
  assert.equal(fs.readFileSync(path.join(root, 'env/node_modules/d/index.js'), 'utf8'), "module.exports = 'nested-ok';");
});

test('server-log lines matching the pattern are findings; unset is not watched', async () => {
  const root = tmp();
  const { walk, data } = await parsed(root, [SPEC_EXAMPLE[0]]);
  const results = tmp('runtime-walk-results-');
  writeResult(results, 'F1.action', pageResult(data.id, 'F1.action'));
  writeResult(results, 'F1.edge', pageResult(data.id, 'F1.edge'));
  let r = await verdict(root, walk, results);
  assert.match(r.stdout, /server log not watched — runtime_walk\.server_log not set/, r.out);
  assert.match(r.stdout, /^Runtime smoke: PASS$/m, r.out);
  const log = path.join(root, 'server.log');
  fs.writeFileSync(log, 'ERROR before the walk\n');
  const mark = await cli(['log-mark', '--file', log], { cwd: root });
  assert.equal(mark.status, 0, mark.out);
  const offset = mark.stdout.trim();
  assert.match(offset, /^\d+$/);
  fs.appendFileSync(log, 'GET / 200\nERROR boom\n');
  const read = await cli(['log-read', '--file', log, '--from', offset, '--walk', walk, '--results', results], { cwd: root });
  assert.equal(read.status, 0, read.out);
  r = await verdict(root, walk, results);
  assert.match(r.stdout, /^Runtime smoke: FAIL$/m, r.out);
  assert.ok(r.stdout.includes('server log: ERROR boom'), r.out);
  assert.ok(!r.stdout.includes('ERROR before the walk'), r.out);
  const qaEnv = path.join(root, 'qa-env.json');
  fs.writeFileSync(qaEnv, JSON.stringify({ runtime_walk: { ignore_errors: ['boom'] } }));
  r = await verdict(root, walk, results, ['--qa-env', qaEnv]);
  assert.match(r.stdout, /^Runtime smoke: PASS$/m, r.out);
  assert.match(r.stdout, /server log 0 errors; ignored 1 \(runtime_walk\.ignore_errors\)/, r.out);
  assert.match(r.stdout, /^Walk: ignored — ERROR boom$/m, r.out);
});

test('delta compares the working tree with the base, uncommitted changes included', async () => {
  const root = repo();
  fs.writeFileSync(path.join(root, 'a.txt'), 'a\n');
  git(root, 'add', 'a.txt');
  git(root, 'commit', '-q', '-m', 'A');
  const A = git(root, 'rev-parse', 'HEAD');
  let r = await cli(['delta', '--base', A, '--root', root], { cwd: root });
  assert.equal(r.status, 4, r.out);
  assert.equal(r.stdout.trim(), 'look: no change against the base');
  fs.writeFileSync(path.join(root, 'a.txt'), 'changed\n');
  r = await cli(['delta', '--base', A, '--root', root], { cwd: root });
  assert.equal(r.status, 0, r.out);
  assert.equal(r.stdout.trim(), 'look: compare');
});

test("base worktree lives under the invoking worktree's git dir and is locked", async () => {
  const root = repo();
  fs.writeFileSync(path.join(root, 'a.txt'), 'a\n');
  git(root, 'add', 'a.txt');
  git(root, 'commit', '-q', '-m', 'A');
  const A = git(root, 'rev-parse', 'HEAD');
  fs.writeFileSync(path.join(root, 'a.txt'), 'b\n');
  git(root, 'commit', '-q', '-am', 'B');
  const B = git(root, 'rev-parse', 'HEAD');
  const gitdir = git(root, 'rev-parse', '--absolute-git-dir');
  const dir = path.join(gitdir, 'runtime-walk/base');
  let r = await cli(['base', '--sha', A, '--root', root], { cwd: root });
  assert.equal(r.status, 0, r.out);
  assert.equal(r.stdout.trim(), `base: ${dir} @ ${A}`);
  assert.equal(git(dir, 'rev-parse', 'HEAD'), A);
  assert.equal(spawnSync('git', ['symbolic-ref', '-q', 'HEAD'], { cwd: dir }).status, 1, 'detached');
  r = await cli(['base', '--sha', A, '--root', root], { cwd: root });
  assert.equal(r.status, 5, r.out);
  assert.equal(r.stdout.trim(), 'SKIPPED — base worktree busy');
  r = await cli(['base-release', '--root', root], { cwd: root });
  assert.equal(r.status, 0, r.out);
  r = await cli(['base', '--sha', B, '--root', root], { cwd: root });
  assert.equal(r.status, 0, r.out);
  assert.equal(git(dir, 'rev-parse', 'HEAD'), B);
  r = await cli(['base-release', '--root', root], { cwd: root });
  assert.equal(r.status, 0, r.out);
  const linked = path.join(tmp('runtime-walk-linked-'), 'wt');
  git(root, 'worktree', 'add', '-q', '--detach', linked, B);
  const linkedGitdir = git(linked, 'rev-parse', '--absolute-git-dir');
  assert.notEqual(linkedGitdir, gitdir);
  r = await cli(['base', '--sha', A, '--root', linked], { cwd: linked });
  assert.equal(r.status, 0, r.out);
  assert.equal(r.stdout.trim(), `base: ${path.join(linkedGitdir, 'runtime-walk/base')} @ ${A}`);
  r = await cli(['base-release', '--root', linked], { cwd: linked });
  assert.equal(r.status, 0, r.out);
});
