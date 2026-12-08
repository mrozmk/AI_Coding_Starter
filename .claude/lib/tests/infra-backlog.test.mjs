// Tests of the infrastructure placement (#523): the architecture environments reader
// (arch-environments.mjs — show, fill-qa-env, check-environments) and the backlog checker on the
// owner-split fixture backlogs. Every case spawns the real CLI on files written to a tmp root.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { parseTables, findTaskTable } from '../backlog-check.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(HERE, '../../..');
const SCRIPT = path.join(ROOT, '.claude/lib/arch-environments.mjs');
const CHECKER = path.join(ROOT, '.claude/lib/backlog-check.mjs');
const FIX = path.join(HERE, 'fixtures/infra-backlog');

const STAGING = 'https://staging.shop.example';
const PROD = 'https://shop.example';
const HEAD = '| Environment | Purpose | Address | Deploys from | Deploy method | Config and secrets | Data | Third-party mode | Test target |\n|---|---|---|---|---|---|---|---|---|';
const env = (name, address, deploysFrom, method, target) =>
  `| ${name} | ${name} use | ${address} | ${deploysFrom} | ${method} | secrets | data | sandbox | ${target} |`;
const LOCAL = env('local', 'http://localhost:8080', 'the working tree', '`docker compose up`', 'no');
const STAGE = (address = STAGING, target = 'yes') => env('staging', address, 'a merge to `main`', 'the pipeline deploys the image', target);
const PRODROW = (address = PROD, target = 'no') => env('production', address, 'promotion of the staging image', 'the pipeline promotes the image', target);
const LOCAL_NOTE = '`docker compose up`; stop with `docker compose down`; http://localhost:8080; readiness `/health`';

function arch(rows, { draft = false } = {}) {
  return [
    '# Architecture', '',
    draft ? '**Status:** draft' : '**Status:** published', '',
    '## Infrastructure and delivery', '',
    '| Item | Decided by | Owner | Note |', '|---|---|---|---|',
    '| hosting | `AD-4` | dev | region eu-central-1 |',
    `| local setup | \`AD-5\` | dev | ${LOCAL_NOTE} |`,
    '| delivery pipeline | `AD-3`, `AD-5` | dev | gates = the Validation block |', '',
    '## Environments', '',
    HEAD, ...rows, '',
    '## NFR → decision map', '',
  ].join('\n');
}

function tmpRoot(archText) {
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'infrabacklog-')));
  if (archText !== undefined) {
    fs.mkdirSync(path.join(dir, 'docs'), { recursive: true });
    fs.writeFileSync(path.join(dir, 'docs/architecture.md'), archText);
  }
  return dir;
}
function withQaEnv(dir, patch = {}) {
  fs.mkdirSync(path.join(dir, '.claude'), { recursive: true });
  let text = fs.readFileSync(path.join(FIX, 'qa-env.json'), 'utf8');
  for (const [k, v] of Object.entries(patch)) text = text.replace(`"${k}": ""`, `"${k}": ${JSON.stringify(v)}`);
  const f = path.join(dir, '.claude/qa-env.json');
  fs.writeFileSync(f, text);
  return f;
}
const run = (args) => spawnSync(process.execPath, [SCRIPT, ...args], { encoding: 'utf8' });
function show(dir) {
  const r = run(['show', '--root', dir]);
  assert.equal(r.status, 0, r.stderr);
  return JSON.parse(r.stdout);
}
const fill = (dir, extra = []) => run(['fill-qa-env', '--root', dir, ...extra]);
function checkFragment(dir, environments) {
  const f = path.join(dir, 'fragment.json');
  fs.writeFileSync(f, JSON.stringify({ environments }));
  return run(['check-environments', '--root', dir, '--fragment', f]);
}
const noBaseUrl = (o) => assert.ok(!o.qa_env || o.qa_env.base_url === undefined, JSON.stringify(o.qa_env));
const hasUnresolved = (o, re) => assert.ok(o.unresolved.some((u) => re.test(u)), JSON.stringify(o.unresolved));
const noTest = (o) => assert.ok(!Object.values(o.regression_environments).some((e) => e.kind === 'test'), JSON.stringify(o.regression_environments));
const TARGET_ARCH = () => arch([LOCAL, STAGE(), PRODROW()]);
const UNKNOWN_ROW = '| unknown — see .agents/memory/domain/infrastructure.md | unknown | unknown | unknown | unknown | unknown | unknown | unknown | unknown |';
const KNOWN_UNKNOWN_TARGET = () => arch([STAGE(STAGING, 'unknown — see .agents/memory/domain/infrastructure.md'), PRODROW(PROD, 'unknown — see .agents/memory/domain/infrastructure.md')]);

// ---- show ----

test('reader: a target set proposes base_url, deployed_branch and a test regression entry', () => {
  const o = show(tmpRoot(TARGET_ARCH()));
  assert.equal(o.state, 'target');
  assert.equal(o.source, 'docs/architecture.md');
  assert.equal(o.qa_env.base_url, STAGING);
  assert.equal(o.qa_env.deployed_branch, 'main');
  assert.deepEqual(o.regression_environments.staging, { host: STAGING, kind: 'test' });
  assert.equal(o.regression_environments.production.kind, 'production');
  assert.equal(o.regression_environments.production.host, PROD);
  assert.ok(!('local' in o.regression_environments));
  assert.deepEqual(o.unresolved, []);
});

test('reader: local + production is no-target and proposes no base_url', () => {
  const o = show(tmpRoot(arch([LOCAL, PRODROW()])));
  assert.equal(o.state, 'no-target');
  assert.equal(o.no_target_reason, 'local + production');
  noBaseUrl(o);
  assert.deepEqual(o.unresolved, []);
  assert.deepEqual(o.regression_environments.production, { host: PROD, kind: 'production' });
});

test('reader: a single local row is no-target (nothing deployed)', () => {
  const o = show(tmpRoot(arch([LOCAL])));
  assert.equal(o.state, 'no-target');
  assert.equal(o.no_target_reason, 'nothing deployed');
  assert.deepEqual(o.regression_environments, {});
  assert.equal(o.local.address, 'http://localhost:8080');
  assert.equal(o.local.deploy_method, '`docker compose up`');
  assert.equal(o.local.local_setup_note, LOCAL_NOTE);
});

test('reader: a brownfield unknown environments row is unknown and lists the fact as unresolved', () => {
  const o = show(tmpRoot(arch([UNKNOWN_ROW])));
  assert.equal(o.state, 'unknown');
  assert.ok(o.unresolved.length > 0);
  noBaseUrl(o);
  assert.deepEqual(o.regression_environments, {});
});

test('reader: a draft architecture proposes nothing', () => {
  const o = show(tmpRoot(arch([LOCAL, STAGE(), PRODROW()], { draft: true })));
  assert.equal(o.state, 'draft');
  assert.ok(!o.qa_env || Object.keys(o.qa_env).length === 0, JSON.stringify(o.qa_env));
  assert.deepEqual(o.regression_environments, {});
});

test('reader: a test target equal to production (host case, default port) withholds both projections', () => {
  for (const target of ['https://Shop.example:443', 'https://shop.example.']) {
    const o = show(tmpRoot(arch([LOCAL, STAGE(target), PRODROW()])));
    noBaseUrl(o);
    noTest(o);
    hasUnresolved(o, /production/);
  }
  // A production row the writer refuses (trailing /) still guards a test target equal to it.
  const o = show(tmpRoot(arch([LOCAL, STAGE(PROD), PRODROW(`${PROD}/`)])));
  noBaseUrl(o);
  noTest(o);
  hasUnresolved(o, /^staging address equals production$/);
});

test('reader: a placeholder or local address is unresolved, never proposed', () => {
  let o = show(tmpRoot(arch([LOCAL, STAGE('http://localhost:3000'), PRODROW('https://<domain>')])));
  noBaseUrl(o);
  assert.deepEqual(o.regression_environments, {});
  hasUnresolved(o, /^staging address/);
  hasUnresolved(o, /^production address/);
  for (const target of [`${STAGING}/<stage>`, 'http://[::ffff:127.0.0.1]:8080']) {
    o = show(tmpRoot(arch([LOCAL, STAGE(target), PRODROW()])));
    noBaseUrl(o);
    noTest(o);
    hasUnresolved(o, /^staging address/);
    // The designated test target keeps its role while its address is unresolved.
    assert.equal(o.environments.find((e) => e.name === 'staging').kind, 'test', JSON.stringify(o.environments));
  }
  o = show(tmpRoot(arch([LOCAL, PRODROW('https://<domain>')])));
  assert.equal(o.state, 'no-target');
  assert.equal(o.no_target_reason, 'local + production');
  hasUnresolved(o, /^production address/);
});

test('reader: no architecture file is absent', () => {
  const r = run(['--root', tmpRoot()]);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(JSON.parse(r.stdout).state, 'absent');
});

test('reader: known hosts survive an unknown test target', () => {
  const o = show(tmpRoot(KNOWN_UNKNOWN_TARGET()));
  assert.equal(o.state, 'unknown');
  assert.deepEqual(o.regression_environments, { staging: { host: STAGING, kind: 'production' }, production: { host: PROD, kind: 'production' } });
  assert.ok(o.unresolved.length > 0);
  assert.ok(o.unresolved.every((u) => /^test target/.test(u)), JSON.stringify(o.unresolved));
  noBaseUrl(o);
});

// ---- fill-qa-env ----

test('fill-qa-env: fills an empty base_url and deployed_branch from the target and keeps the rest of the file', () => {
  const dir = tmpRoot(TARGET_ARCH());
  const f = withQaEnv(dir);
  const before = JSON.parse(fs.readFileSync(f, 'utf8'));
  const r = fill(dir);
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /^base_url: set https:\/\/staging\.shop\.example \(from docs\/architecture\.md\)$/m);
  assert.match(r.stdout, /^deployed_branch: set main \(from docs\/architecture\.md\)$/m);
  const text = fs.readFileSync(f, 'utf8');
  const after = JSON.parse(text);
  assert.equal(after.base_url, STAGING);
  assert.equal(after.deployed_branch, 'main');
  for (const k of Object.keys(before)) if (k !== 'base_url' && k !== 'deployed_branch') assert.deepEqual(after[k], before[k], k);
  assert.deepEqual(Object.keys(after), Object.keys(before));
  assert.match(text, /\n\n/);
});

test('fill-qa-env: a set base_url and deployed_branch are kept', () => {
  const dir = tmpRoot(TARGET_ARCH());
  const f = withQaEnv(dir, { base_url: 'https://qa.other.example', deployed_branch: 'develop' });
  const before = fs.readFileSync(f);
  const r = fill(dir);
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /^base_url: kept$/m);
  assert.match(r.stdout, /^deployed_branch: kept$/m);
  assert.ok(fs.readFileSync(f).equals(before));
});

test('fill-qa-env: no-target skips base_url with the reason', () => {
  for (const [rows, reason] of [[[LOCAL, PRODROW()], 'local + production'], [[LOCAL], 'nothing deployed']]) {
    const dir = tmpRoot(arch(rows));
    const f = withQaEnv(dir);
    const before = fs.readFileSync(f);
    const r = fill(dir);
    assert.equal(r.status, 0, r.stderr);
    assert.ok(r.stdout.split('\n').includes(`base_url: skipped(no test environment — docs/architecture.md records ${reason})`), r.stdout);
    assert.ok(fs.readFileSync(f).equals(before));
  }
});

test('fill-qa-env: a typed base_url equal to a production address is refused', () => {
  const dir = tmpRoot(TARGET_ARCH());
  const f = withQaEnv(dir);
  const before = fs.readFileSync(f);
  let r = fill(dir, ['--base-url', 'https://SHOP.example']);
  assert.equal(r.status, 3, r.stderr);
  assert.match(r.stderr, /refused/);
  assert.ok(fs.readFileSync(f).equals(before));
  r = fill(dir, ['--base-url', 'https://sentinel-user:sentinel-pass@qa.shop.example']);
  assert.equal(r.status, 3, r.stderr);
  assert.ok(!r.stdout.includes('sentinel') && !r.stderr.includes('sentinel'), r.stdout + r.stderr);
  assert.ok(fs.readFileSync(f).equals(before));
  const unk = tmpRoot(arch([UNKNOWN_ROW]));
  const g = withQaEnv(unk);
  r = fill(unk, ['--base-url', 'https://qa.shop.example']);
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /^base_url: set https:\/\/qa\.shop\.example \(typed\)$/m);
  assert.equal(JSON.parse(fs.readFileSync(g, 'utf8')).base_url, 'https://qa.shop.example');
});

test('fill-qa-env: an unknown set asks', () => {
  for (const text of [arch([UNKNOWN_ROW]), arch([LOCAL, STAGE(), PRODROW()], { draft: true })]) {
    const dir = tmpRoot(text);
    const f = withQaEnv(dir);
    const before = fs.readFileSync(f);
    const r = fill(dir);
    assert.equal(r.status, 0, r.stderr);
    assert.match(r.stdout, /^base_url: ask — .+$/m);
    assert.ok(fs.readFileSync(f).equals(before));
  }
});

test('fill-qa-env: deployed_branch follows only its own base_url', () => {
  let dir = tmpRoot(TARGET_ARCH());
  let f = withQaEnv(dir, { base_url: 'https://STAGING.shop.example' });
  let r = fill(dir);
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /^deployed_branch: set main \(from docs\/architecture\.md\)$/m);
  assert.equal(JSON.parse(fs.readFileSync(f, 'utf8')).deployed_branch, 'main');
  dir = tmpRoot(TARGET_ARCH());
  f = withQaEnv(dir, { base_url: 'https://qa.other.example' });
  const before = fs.readFileSync(f);
  r = fill(dir);
  assert.match(r.stdout, /^deployed_branch: empty$/m);
  assert.ok(fs.readFileSync(f).equals(before));
  dir = tmpRoot(TARGET_ARCH());
  withQaEnv(dir, { deployed_branch: 'release' });
  r = fill(dir);
  assert.match(r.stdout, /^deployed_branch: kept$/m);
});

// ---- check-environments ----

test('check-environments: a test entry equal to production is refused by name, never echoed', () => {
  const dir = tmpRoot(KNOWN_UNKNOWN_TARGET());
  const ok = (r) => { assert.equal(r.status, 0, r.stderr); assert.equal(r.stdout, 'ok\n'); assert.equal(r.stderr, ''); };
  const refused = (r, name) => {
    assert.equal(r.status, 3, r.stderr);
    assert.equal(r.stdout, '');
    if (name) assert.match(r.stderr, new RegExp(`refused: ${name}`));
  };
  ok(checkFragment(dir, { staging: { host: STAGING, kind: 'test' }, production: { host: PROD, kind: 'production' } }));
  let r = checkFragment(dir, { production: { host: PROD, kind: 'test' } });
  refused(r, 'production');
  assert.ok(!r.stdout.includes('shop.example') && !r.stderr.includes('shop.example'), r.stderr);
  refused(checkFragment(dir, { live: { host: PROD, kind: 'production' }, mirror: { host: PROD, kind: 'test' } }), 'mirror');

  const placeholder = tmpRoot(arch([LOCAL, PRODROW('https://<domain>')]));
  refused(checkFragment(placeholder, { production: { host: 'https://live.example', kind: 'test' } }), 'production');
  refused(checkFragment(tmpRoot(arch([LOCAL])), { live: { host: 'https://other-live.example', kind: 'production' }, qa: { host: 'https://Other-Live.example', kind: 'test' } }), 'qa');
  r = checkFragment(dir, { qa: { host: 'https://sentinel-u:sentinel-p@qa.shop.example', kind: 'test' } });
  refused(r, 'qa');
  assert.ok(!r.stdout.includes('sentinel') && !r.stderr.includes('sentinel'), r.stderr);

  const viaQa = (base) => { const d = tmpRoot(KNOWN_UNKNOWN_TARGET()); withQaEnv(d, base ? { base_url: base } : {}); return checkFragment(d, { qa: { host: 'qa-env', kind: 'test' } }); };
  ok(viaQa(STAGING));
  refused(viaQa(PROD), 'qa');
  refused(viaQa(''), 'qa');
  // A production-kind entry given as the `qa-env` token counts with the address it resolves to.
  const live = tmpRoot(KNOWN_UNKNOWN_TARGET());
  withQaEnv(live, { base_url: 'https://qa.shop.example' });
  refused(checkFragment(live, { live: { host: 'qa-env', kind: 'production' }, qa: { host: 'https://qa.shop.example', kind: 'test' } }), 'qa');
});

// ---- the backlog checker on the owner-split fixtures (backlog-check.mjs unchanged) ----

function checker(fixture) {
  const dir = path.join(fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'infrabacklog-'))), fixture);
  fs.cpSync(path.join(FIX, fixture), dir, { recursive: true });
  const r = spawnSync(process.execPath, [CHECKER, '--root', dir, '--json'], { encoding: 'utf8' });
  assert.equal(r.status, 0, r.stdout + r.stderr);
  return JSON.parse(r.stdout);
}
const backlogTables = (fixture) => parseTables(fs.readFileSync(path.join(FIX, fixture, '.agents/backlog.md'), 'utf8'));
const taskRows = (fixture) => findTaskTable(backlogTables(fixture)).rows;
const outsideRows = (fixture) => backlogTables(fixture).find((t) => t.header.includes('Needed by')).rows;

test('checker: pipeline MUST Task in E0 and a client-ops DNS-move outside row pass with no error or warning on them', () => {
  const r = checker('greenfield');
  assert.notEqual(r.legacy, true);
  assert.deepEqual(r.errors, []);
  assert.ok(!r.warnings.some((w) => /\bE0-[1-4]\b|\bX-1\b/.test(w)), JSON.stringify(r.warnings));
  const tasks = taskRows('greenfield');
  const pipeline = tasks.find((t) => t.ID === 'E0-2');
  assert.equal(pipeline.Scope, 'MUST');
  assert.equal(pipeline['Depends on'], 'E0-1');
  assert.equal(pipeline.Type, 'tech');
  assert.ok(tasks.filter((t) => t.Scope === 'CORE').every((t) => t.ID === 'E0-1'));
  const dns = outsideRows('greenfield').find((x) => x.ID === 'X-1');
  assert.equal(dns.Owner, 'client-ops');
  assert.match(dns['Needed by'], /\bE0-4\b/);
});

test('checker: a brownfield backlog without E0-1 and a pipeline Task depending on nothing passes', () => {
  const r = checker('brownfield');
  assert.notEqual(r.legacy, true);
  assert.deepEqual(r.errors, []);
  assert.ok(!r.warnings.some((w) => /unknown dependency/.test(w)), JSON.stringify(r.warnings));
  const tasks = taskRows('brownfield');
  assert.ok(!tasks.some((t) => t.ID === 'E0-1'));
  assert.equal(tasks.find((t) => t.ID === 'E0-2')['Depends on'], '—');
  assert.deepEqual(checker('brownfield-pre').errors, []);
});
