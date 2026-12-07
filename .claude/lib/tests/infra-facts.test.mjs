// Tests of the brownfield infrastructure chain: the router and renderer (infra-facts.mjs), the
// architecture keep step (architecture-keep.mjs), the map-codebase workflow under a stub harness and
// the command texts that call them. Every behaviour case spawns the real CLI on a fixture copy.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath, pathToFileURL } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(HERE, '../../..');
const FIX = path.join(HERE, 'fixtures/infra-facts');
const REPO = path.join(FIX, 'repo');
const SCRIPT = '.claude/lib/infra-facts.mjs';
const SCRIPT_URL = pathToFileURL(path.join(ROOT, SCRIPT)).href;
const KEEP = '.claude/lib/architecture-keep.mjs';
const WORKFLOW = path.join(ROOT, '.claude/workflows/map-codebase.js');
const CANON = '.agents/memory/domain/infrastructure.md';
const DRAFT = 'docs/infrastructure.reconstructed.md';
const ITEM_NAMES = ['hosting', 'edge', 'packaging', 'local setup', 'delivery pipeline', 'config and secrets', 'operations', 'infrastructure as code', 'ownership and access', 'environments'];

const fx = (f) => path.join(FIX, f);
const json = (f) => JSON.parse(fs.readFileSync(fx(f), 'utf8'));
function tmp() { return fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'infrafacts-'))); }
function copyRepo() {
  const dir = path.join(tmp(), 'repo');
  fs.cpSync(REPO, dir, { recursive: true, verbatimSymlinks: true });
  return dir;
}
function listFiles(dir, base = dir, out = []) {
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    const abs = path.join(dir, e.name);
    if (e.isDirectory()) listFiles(abs, base, out);
    else out.push(path.relative(base, abs).split(path.sep).join('/'));
  }
  return out.sort();
}
const cli = (args) => spawnSync(process.execPath, [SCRIPT, ...args], { cwd: ROOT, encoding: 'utf8' });
const keepCli = (args) => spawnSync(process.execPath, [KEEP, ...args], { cwd: ROOT, encoding: 'utf8' });
const out = (r) => { assert.equal(r.status, 0, r.stderr); return JSON.parse(r.stdout); };
const sha = (f) => crypto.createHash('sha256').update(fs.readFileSync(f)).digest('hex');
const read = (f) => fs.readFileSync(f, 'utf8');
function writeTmp(name, text) { const f = path.join(tmp(), name); fs.writeFileSync(f, text); return f; }
const listFile = (paths, sep = '\n') => writeTmp('list.txt', paths.join(sep) + sep);
const jsonFile = (v) => writeTmp('in.json', JSON.stringify(v));
const paths = (o) => o.infraFiles.map((f) => f.path);
const rows = (text) => {
  const body = text.slice(text.indexOf('## Checklist'), text.indexOf('## Files read'));
  return body.split('\n').filter((l) => l.startsWith('| ') && !l.startsWith('| Item ') && !l.startsWith('|---'));
};
const cells = (row) => row.slice(2, -2).split(' | ');
const renderArgs = (repo, { analysis = fx('analysis-good.json'), infra = fx('route-good.json'), outRoot = repo, extra = [] } = {}) =>
  ['render', '--analysis', analysis, '--infra-files', infra, '--repo', repo, '--out-root', outRoot, '--date', '2026-12-06', ...extra];
const SEVENTY = [...Array.from({ length: 65 }, (_, i) => `k8s/m${String(i + 1).padStart(2, '0')}.yaml`), 'compose.yml', '.gitlab-ci.yml', 'fly.toml', 'nginx.conf', 'scripts/deploy.sh'];

// ---- route ----

test('route: compose, GitLab CI and a platform file are routed with their kinds', () => {
  const repo = copyRepo();
  const o = out(cli(['route', '--files-from', listFile(listFiles(REPO)), '--repo', repo]));
  for (const want of [{ path: 'compose.yml', kind: 'compose' }, { path: '.gitlab-ci.yml', kind: 'ci' }, { path: 'fly.toml', kind: 'platform' }]) {
    assert.ok(o.infraFiles.some((f) => f.path === want.path && f.kind === want.kind), JSON.stringify(want));
  }
});

test('route: GitHub, Bitbucket and Azure CI files are routed with kind ci', () => {
  const ci = ['.github/workflows/build.yml', 'bitbucket-pipelines.yml', 'azure-pipelines.yml'];
  const o = out(cli(['route', '--files-from', listFile(ci)]));
  for (const p of ci) assert.ok(o.infraFiles.some((f) => f.path === p && f.kind === 'ci'), p);
});

test('route: directory rules route only manifest-shaped files', () => {
  const list = ['src/components/charts/BarChart.tsx', 'charts/shop/values.yaml', 'charts/shop/templates/_helpers.tpl', 'k8s/deploy.yaml',
    'ansible/site.yml', 'ansible/README.md', 'ansible/library/check_port.py'];
  const o = out(cli(['route', '--files-from', listFile(list)]));
  const kind = (p) => (o.infraFiles.find((f) => f.path === p) || {}).kind;
  for (const p of ['src/components/charts/BarChart.tsx', 'ansible/README.md', 'ansible/library/check_port.py']) assert.ok(!paths(o).includes(p), p);
  for (const p of ['charts/shop/values.yaml', 'charts/shop/templates/_helpers.tpl', 'k8s/deploy.yaml']) assert.equal(kind(p), 'k8s', p);
  assert.equal(kind('ansible/site.yml'), 'iac');
});

test('route: .env is never routed; deploy.sh and the env template are, the rest is counted', () => {
  const creds = ['ansible/keys/deploy.key', 'charts/shop/kubeconfig'];
  const list = listFile([...listFiles(REPO), '.env', '.env.local', ...creds]);
  const o = out(cli(['route', '--files-from', list]));
  const kind = (p) => (o.infraFiles.find((f) => f.path === p) || {}).kind;
  assert.equal(kind('scripts/deploy.sh'), 'script');
  assert.equal(kind('.env.example'), 'env-template');
  assert.equal(kind('nginx.conf'), 'webserver');
  const leaked = (inf) => inf.filter((f) => (f.path.split('/').pop().startsWith('.env') && f.path !== '.env.example') || /deploy\.key|kubeconfig/.test(f.path));
  assert.deepEqual(leaked(o.infraFiles), []);
  assert.equal(o.skipped.secret, 4);
  assert.equal(o.skipped.script, 1);
  assert.equal(o.skipped.config, 3);
  const k = out(cli(['route', '--files-from', list, '--keep', listFile(creds)]));
  assert.deepEqual(leaked(k.infraFiles), []);
  assert.equal(k.skipped.secret, 4);
});

test('route: entries that are not regular files inside the repo are dropped', () => {
  const repo = copyRepo();
  fs.writeFileSync(path.join(repo, '..', 'outside.toml'), 'x = 1\n');
  fs.symlinkSync('../outside.toml', path.join(repo, 'netlify.toml'));
  fs.mkdirSync(path.join(repo, 'vercel.json'));
  fs.writeFileSync(path.join(repo, 'secret.txt'), 'SENTINEL\n');
  fs.symlinkSync('secret.txt', path.join(repo, 'render.yaml'));
  fs.mkdirSync(path.join(repo, 'real'));
  fs.writeFileSync(path.join(repo, 'real', 'fly.toml'), 'app = "x"\n');
  fs.symlinkSync('real', path.join(repo, 'k8s'));
  const bad = ['netlify.toml', 'vercel.json', 'render.yaml', 'k8s/fly.toml'];
  const o = out(cli(['route', '--files-from', listFile(bad), '--repo', repo]));
  for (const p of bad) {
    const d = o.droppedNotFile.find((x) => x.path === p);
    assert.ok(d, p);
    assert.match(d.reason, /symlink|not a file|outside/);
    assert.ok(!paths(o).includes(p), p);
  }
});

test('route: the cap keeps kind priority and reports the cut', () => {
  const o = out(cli(['route', '--files-from', listFile(SEVENTY)]));
  assert.equal(o.infraFiles.length, 60);
  for (const p of ['.gitlab-ci.yml', 'fly.toml', 'compose.yml']) assert.ok(paths(o).includes(p), p);
  assert.equal(o.infraFiles.filter((f) => f.kind === 'k8s').length, 57);
  const cut = Array.from({ length: 8 }, (_, i) => `k8s/m${58 + i}.yaml`);
  assert.equal(o.truncated.length, 10);
  assert.deepEqual([...o.truncated.map((f) => f.path)].sort(), [...cut, 'nginx.conf', 'scripts/deploy.sh'].sort());
});

test('route: files kept at Checkpoint 1 survive the cap', () => {
  const o = out(cli(['route', '--files-from', listFile(SEVENTY), '--keep', listFile(['scripts/deploy.sh'])]));
  assert.ok(paths(o).includes('scripts/deploy.sh'));
  assert.equal(o.infraFiles.length, 60);
  assert.equal(o.infraFiles.filter((f) => f.kind === 'k8s').length, 56);
  assert.ok(o.truncated.some((f) => f.path === 'k8s/m57.yaml'));
  const over = cli(['route', '--files-from', listFile(SEVENTY), '--keep', listFile(SEVENTY)]);
  assert.equal(over.status, 2);
  assert.match(over.stderr, /^infra-facts: .*cap/);
  const nul = writeTmp('nul.txt', 'fly.toml\0k8s/a\nb.yaml\0');
  const n = out(cli(['route', '--files-from', nul]));
  assert.deepEqual([...paths(n)].sort(), ['fly.toml', 'k8s/a\nb.yaml']);
  assert.ok(!paths(n).includes('b.yaml'));
});

// ---- render ----

test('render: every routed fixture file is the source of a found row', () => {
  const repo = copyRepo();
  const s = out(cli(renderArgs(repo)));
  const file = path.join(repo, CANON);
  assert.ok(fs.existsSync(file));
  const text = read(file);
  for (const ref of ['fly.toml:1-2', 'compose.yml:1-7', '.gitlab-ci.yml:10-15']) {
    assert.ok(rows(text).some((r) => cells(r)[1] === 'found' && cells(r)[3] === `\`${ref}\``), ref);
  }
  for (const p of ['compose.yml', '.gitlab-ci.yml', 'fly.toml']) {
    assert.match(text, new RegExp(`^- \`${p.replace(/\./g, '\\.')}\` \\([a-z-]+\\) — cited by [1-9]\\d* facts?$`, 'm'), p);
  }
  assert.match(text, /^- `scripts\/deploy\.sh` \(script\) — routed — no surviving citation$/m);
  assert.equal(s.path, file);
  assert.equal(s.sha256, sha(file));
});

test('render: an item with no fact is unknown, never absent', () => {
  const repo = copyRepo();
  const s = out(cli(renderArgs(repo)));
  const text = read(path.join(repo, CANON));
  const rs = rows(text);
  const order = rs.map((r) => cells(r)[0]).filter((v, i, a) => i === 0 || a[i - 1] !== v);
  assert.deepEqual(order, ITEM_NAMES);
  for (const item of ['ownership and access', 'operations', 'infrastructure as code', 'environments']) {
    assert.ok(rs.includes(`| ${item} | unknown | not visible in the repository | ask the Operator |`), item);
  }
  const dp = rs.filter((r) => cells(r)[0] === 'delivery pipeline');
  assert.equal(dp.length, 3);
  assert.equal(cells(dp[0])[1], 'found');
  assert.equal(dp[1], '| delivery pipeline | unknown | rollback procedure — not visible in the repository | ask the hosting account owner |');
  assert.equal(dp[2], '| delivery pipeline | unknown | migration on deploy — not visible in the repository | ask the development team |');
  for (const r of rs) {
    assert.doesNotMatch(r, /\babsent\b/i);
    assert.notEqual(cells(r)[2].toLowerCase(), 'none');
  }
  assert.deepEqual(s.unknownItems.map((u) => u.id), ['u1', 'u2', 'd7', 'd8', 'd9', 'd10']);
  assert.equal(s.unknownItems[0].fact, 'rollback procedure');
  assert.equal(s.unknownItems[4].item, 'ownership and access');
});

test('render: a reader failure says so and claims no read', () => {
  const repo = copyRepo();
  out(cli(renderArgs(repo, { analysis: jsonFile({ readerStatus: 'failed', facts: [] }) })));
  const text = read(path.join(repo, CANON));
  const rs = rows(text);
  assert.equal(rs.length, ITEM_NAMES.length);
  for (const r of rs) assert.deepEqual(cells(r).slice(1), ['unknown', 'not read — infra reader failed; rerun', 'ask the Operator']);
  const files = text.slice(text.indexOf('## Files read')).split('\n').filter((l) => l.startsWith('- '));
  assert.equal(files.length, json('route-good.json').length);
  for (const l of files) assert.match(l, /— routed — coverage unavailable \(reader failed\)$/);
  assert.ok(!text.includes('cited by'));
});

test('render: a fact that does not check on disk is dropped', () => {
  const repo = copyRepo();
  const s = out(cli(renderArgs(repo, { analysis: fx('analysis-bad.json') })));
  assert.deepEqual(s.dropped.map((d) => [d.evidence, d.reason]), [
    ['fly.toml:40', 'line past end'], ['src/app.js:1', 'not in the routed files'], ['', 'no path:line'], ['Procfile:1', 'line past end'],
  ]);
  const rs = rows(read(path.join(repo, CANON)));
  for (const item of ['hosting', 'operations', 'edge', 'packaging']) {
    assert.ok(rs.includes(`| ${item} | unknown | not visible in the repository | ask the Operator |`), item);
  }
  // symlink: a forged manifest cannot make the renderer read through a link
  const link = copyRepo();
  fs.writeFileSync(path.join(link, 'secret.txt'), 'SENTINEL\n');
  fs.symlinkSync('secret.txt', path.join(link, 'render.yaml'));
  const forged = jsonFile([{ path: 'render.yaml', kind: 'platform' }]);
  const an = jsonFile({ readerStatus: 'ok', facts: [{ item: 'hosting', status: 'found', fact: 'Render service', evidence: 'render.yaml:1', resolveBy: '' }] });
  const r = cli(renderArgs(link, { analysis: an, infra: forged }));
  const ls = out(r);
  assert.deepEqual(ls.dropped.map((d) => d.reason), ['symlink']);
  assert.ok(!read(path.join(link, CANON)).includes('SENTINEL'));
  assert.ok(!r.stdout.includes('SENTINEL'));
  // redirect: only the cited lines must match at the destination
  const a = copyRepo();
  const b = copyRepo();
  const fly = path.join(b, 'fly.toml');
  fs.writeFileSync(fly, read(fly).replace('primary_region = "waw"', 'primary_region = "fra"'));
  const rd = out(cli(renderArgs(a, { outRoot: b })));
  assert.deepEqual(rd.dropped.map((d) => [d.evidence, d.reason]), [['fly.toml:1-2', 'differs in destination']]);
  const text = read(path.join(b, CANON));
  assert.ok(text.includes('`fly.toml:6`'));
  assert.ok(!fs.existsSync(path.join(a, CANON)));
});

test('render: stated facts need who and date', () => {
  const repo = copyRepo();
  out(cli(renderArgs(repo, { extra: ['--stated', fx('stated-good.json')] })));
  const rs = rows(read(path.join(repo, CANON)));
  assert.ok(rs.includes("| ownership and access | stated | the client owns the Fly.io account | the client's admin, A. Nowak, 2026-12-06 |"));
  assert.ok(!rs.some((r) => r.startsWith('| ownership and access | unknown ')));
  for (const [f, field] of [['stated-no-who.json', 'who'], ['stated-no-date.json', 'date']]) {
    const c = copyRepo();
    const r = cli(renderArgs(c, { extra: ['--stated', fx(f)] }));
    assert.equal(r.status, 2, f);
    assert.match(r.stderr, /^infra-facts: /);
    assert.ok(r.stderr.includes(field), r.stderr);
    assert.ok(!fs.existsSync(path.join(c, CANON)), f);
  }
  // aspect: an answer replaces exactly the unknown row it names
  const asp = copyRepo();
  out(cli(renderArgs(asp, { extra: ['--stated', fx('stated-aspect.json')] })));
  const dp = rows(read(path.join(asp, CANON))).filter((r) => r.startsWith('| delivery pipeline '));
  assert.equal(dp.length, 3);
  assert.equal(cells(dp[0])[1], 'found');
  assert.equal(dp[1], '| delivery pipeline | stated | redeploy the previous Fly.io release | runbook deploy.md, 2026-12-01 |');
  assert.equal(dp[2], '| delivery pipeline | unknown | migration on deploy — not visible in the repository | ask the development team |');
  const badId = copyRepo();
  const bi = cli(renderArgs(badId, { extra: ['--stated', fx('stated-bad-id.json')] }));
  assert.equal(bi.status, 2);
  assert.match(bi.stderr, /^infra-facts: .*u99/);
  assert.ok(!fs.existsSync(path.join(badId, CANON)));
  // default id: answering d9 through --update replaces only that row
  const dflt = copyRepo();
  const first = out(cli(renderArgs(dflt)));
  const d9 = first.unknownItems.find((u) => u.id === 'd9');
  assert.equal(d9.item, 'ownership and access');
  const ans = jsonFile([{ item: 'ownership and access', answers: 'd9', fact: 'the client owns the account', who: 'the client', date: '2026-12-06' }]);
  const second = out(cli(renderArgs(dflt, { extra: ['--update', first.path, '--expect-sha', first.sha256, '--stated', ans] })));
  const drs = rows(read(first.path));
  assert.ok(drs.includes('| ownership and access | stated | the client owns the account | the client, 2026-12-06 |'));
  for (const item of ['operations', 'infrastructure as code', 'environments']) assert.ok(drs.includes(`| ${item} | unknown | not visible in the repository | ask the Operator |`), item);
  assert.deepEqual(second.unknownItems.map((u) => u.id), ['u1', 'u2', 'd7', 'd8', 'd10']);
  // env value: a fact quoting a template value is dropped and never written
  const env = copyRepo();
  fs.writeFileSync(path.join(env, '.env.example'), 'DATABASE_URL=postgres://SENTINEL@db/x\nSENTRY_DSN=\n');
  const envAn = jsonFile({ readerStatus: 'ok', facts: [
    { item: 'config and secrets', status: 'found', fact: 'DATABASE_URL=postgres://SENTINEL@db/x', evidence: '.env.example:1', resolveBy: '' },
    { item: 'config and secrets', status: 'found', fact: 'env key DATABASE_URL', evidence: '.env.example:1', resolveBy: '' },
  ] });
  const es = out(cli(renderArgs(env, { analysis: envAn })));
  assert.deepEqual(es.dropped.map((d) => d.reason), ['quotes an env value']);
  const envText = read(path.join(env, CANON));
  assert.ok(!envText.includes('SENTINEL'));
  assert.ok(envText.includes('env key DATABASE_URL'));
  // an inline comment is not part of the value: quoting the bare value is still caught
  const cmt = copyRepo();
  fs.writeFileSync(path.join(cmt, '.env.example'), 'DATABASE_URL=postgres://SENTINEL@db/x # dev only\nSENTRY_DSN="https://QUOTED@x/1" # prod\n');
  const cmtAn = jsonFile({ readerStatus: 'ok', facts: [
    { item: 'config and secrets', status: 'found', fact: 'database at postgres://SENTINEL@db/x', evidence: '.env.example:1', resolveBy: '' },
    { item: 'config and secrets', status: 'found', fact: 'sentry DSN https://QUOTED@x/1', evidence: '.env.example:2', resolveBy: '' },
  ] });
  const cs = out(cli(renderArgs(cmt, { analysis: cmtAn })));
  assert.deepEqual(cs.dropped.map((d) => d.reason), ['quotes an env value', 'quotes an env value']);
  const cmtText = read(path.join(cmt, CANON));
  assert.ok(!cmtText.includes('SENTINEL') && !cmtText.includes('QUOTED'));
  // id stability: ids come from the input, not from what survives the disk check
  const st = copyRepo();
  const f1 = out(cli(renderArgs(st)));
  const flyP = path.join(st, 'fly.toml');
  fs.writeFileSync(flyP, read(flyP).split('\n').slice(0, 5).join('\n') + '\n');
  const f2 = out(cli(renderArgs(st, { extra: ['--update', f1.path, '--expect-sha', f1.sha256, '--stated', fx('stated-aspect.json')] })));
  const ids = f2.unknownItems.map((u) => u.id);
  assert.ok(ids.includes('d2') && ids.includes('u2') && !ids.includes('u1'), ids.join(','));
  const srs = rows(read(f1.path));
  assert.ok(srs.includes('| delivery pipeline | stated | redeploy the previous Fly.io release | runbook deploy.md, 2026-12-01 |'));
  assert.ok(srs.includes('| delivery pipeline | unknown | migration on deploy — not visible in the repository | ask the development team |'));
});

test('render: a value of a CRLF env template is withheld', () => {
  const repo = copyRepo();
  fs.writeFileSync(path.join(repo, '.env.example'), 'DATABASE_URL=postgres://SENTINEL@db/x\r\nSENTRY_DSN=\r\n');
  const an = jsonFile({ readerStatus: 'ok', facts: [
    { item: 'config and secrets', status: 'found', fact: 'database at postgres://SENTINEL@db/x', evidence: '.env.example:1', resolveBy: '' },
    { item: 'config and secrets', status: 'found', fact: 'env key DATABASE_URL', evidence: '.env.example:1', resolveBy: '' },
  ] });
  const r = out(cli(renderArgs(repo, { analysis: an })));
  assert.deepEqual(r.dropped.map((d) => d.reason), ['quotes an env value']);
  const text = read(path.join(repo, CANON));
  assert.ok(!text.includes('SENTINEL'));
  assert.ok(text.includes('env key DATABASE_URL'));
});

test('render: never overwrites — reconstructed draft, collision refusal, stale update refusal', () => {
  const repo = copyRepo();
  const canon = path.join(repo, CANON);
  const draft = path.join(repo, DRAFT);
  const s1 = out(cli(renderArgs(repo)));
  const sha1 = sha(canon);
  assert.equal(s1.reconstructed, false);
  const s2 = out(cli(renderArgs(repo)));
  assert.equal(s2.reconstructed, true);
  assert.equal(s2.path, draft);
  assert.equal(sha(canon), sha1);
  const shaDraft = sha(draft);
  assert.notEqual(shaDraft, sha1);
  const r3 = cli(renderArgs(repo));
  assert.equal(r3.status, 2);
  assert.match(r3.stderr, /^infra-facts: .*reconcile docs\/infrastructure\.reconstructed\.md first/);
  assert.equal(sha(canon), sha1);
  assert.equal(sha(draft), shaDraft);
  const up = out(cli(renderArgs(repo, { extra: ['--update', canon, '--expect-sha', sha1, '--stated', fx('stated-good.json')] })));
  const sha2 = sha(canon);
  assert.notEqual(sha2, sha1);
  assert.equal(up.sha256, sha2);
  const stale = cli(renderArgs(repo, { extra: ['--update', canon, '--expect-sha', sha1] }));
  assert.equal(stale.status, 2);
  assert.match(stale.stderr, /^infra-facts: .*changed since/);
  assert.equal(sha(canon), sha2);
  const cross = cli(renderArgs(repo, { extra: ['--update', draft, '--expect-sha', sha2] }));
  assert.equal(cross.status, 2);
  assert.equal(sha(draft), shaDraft);
  fs.writeFileSync(path.join(repo, 'README.md'), '# readme\n');
  const foreign = cli(renderArgs(repo, { extra: ['--update', path.join(repo, 'README.md'), '--expect-sha', sha(path.join(repo, 'README.md'))] }));
  assert.equal(foreign.status, 2);
  assert.equal(read(path.join(repo, 'README.md')), '# readme\n');
  // containment: a symlinked domain directory pointing outside is never written through
  const c = copyRepo();
  const outside = tmp();
  fs.writeFileSync(path.join(outside, 'infrastructure.md'), 'KNOWN BYTES\n');
  const known = sha(path.join(outside, 'infrastructure.md'));
  fs.mkdirSync(path.join(c, '.agents/memory'), { recursive: true });
  fs.symlinkSync(outside, path.join(c, '.agents/memory/domain'));
  const cr = cli(renderArgs(c));
  assert.equal(cr.status, 2);
  assert.match(cr.stderr, /^infra-facts: unsafe output/);
  const cu = cli(renderArgs(c, { extra: ['--update', path.join(c, CANON), '--expect-sha', known] }));
  assert.equal(cu.status, 2);
  assert.equal(sha(path.join(outside, 'infrastructure.md')), known);
});

// ---- architecture keep ----

// The old fixture's owned sections, written out here so the test does not depend on the script's parser.
const OLD_SECTIONS = [
  '## Topology\nOne deployable unit: the web app.\nPostgres runs beside it.\n````text\n```\n## inside a fence\n````\nMonolith (inferred).\n\n',
  '## Service & Integration Map\n```mermaid\nflowchart LR\n  app --> db\n```\n\n',
  '## Infrastructure\nExisting infrastructure — every fact with its source and status: see [domain/infrastructure.md](domain/infrastructure.md).\n\n',
  '## Data Model\nPersistence schema: see [domain/data-model.md](domain/data-model.md).\n',
];
const headingCount = (text, h) => text.split('\n').filter((l) => l === h).length;

test('keep: a create-CLAUDE_MD refresh keeps the four owned sections', () => {
  const root = tmp();
  const mem = path.join(root, '.agents/memory');
  fs.mkdirSync(path.join(mem, 'domain'), { recursive: true });
  const arch = path.join(mem, 'architecture.md');
  fs.copyFileSync(fx('old-architecture.md'), arch);
  const dom = path.join(mem, 'domain/infrastructure.md');
  fs.writeFileSync(dom, 'domain bytes\n');
  const domSha = sha(dom);
  const r = keepCli(['--root', root, '--new', fx('new-architecture.md'), '--write', arch]);
  assert.equal(r.status, 0, r.stderr);
  const text = read(arch);
  assert.ok(text.startsWith('---\nstatus: populated\npopulated_by: /setup:create-CLAUDE_MD\n---\n'));
  for (const h of ['## Topology', '## Service & Integration Map', '## Infrastructure', '## Data Model']) assert.equal(headingCount(text, h), 1, h);
  for (const s of OLD_SECTIONS) assert.ok(text.includes(s), s);
  assert.ok(!text.includes('Runs on servers.'));
  assert.ok(text.indexOf('## Infrastructure\n') < text.indexOf('## Naming rules\n'));
  assert.ok(text.includes('## Critical conventions\n- new routes go under src/\n'));
  assert.ok(text.includes('## Source layout\n```\nsrc/   the application\n```\n'));
  assert.ok(!text.includes('## not a heading'));
  assert.equal(sha(dom), domSha);
  // an old file ending at the pointer line with no newline: the next heading stays a heading
  const old = read(fx('old-architecture.md'));
  const cut = old.slice(0, old.indexOf('\n\n## Naming rules'));
  assert.ok(cut.endsWith('(domain/infrastructure.md).'));
  const root2 = tmp();
  fs.mkdirSync(path.join(root2, '.agents/memory'), { recursive: true });
  const arch2 = path.join(root2, '.agents/memory/architecture.md');
  fs.writeFileSync(arch2, cut);
  assert.equal(keepCli(['--root', root2, '--new', fx('new-architecture.md'), '--write', arch2]).status, 0);
  assert.ok(read(arch2).includes('(domain/infrastructure.md).\n## Naming rules\n'));
  // no old file: the new body as is
  const root3 = tmp();
  const arch3 = path.join(root3, '.agents/memory/architecture.md');
  fs.mkdirSync(path.dirname(arch3), { recursive: true });
  assert.equal(keepCli(['--root', root3, '--new', fx('new-architecture.md'), '--write', arch3]).status, 0);
  assert.equal(read(arch3), read(fx('new-architecture.md')));
  // --new missing
  const miss = keepCli(['--root', root3, '--write', arch3]);
  assert.equal(miss.status, 2);
  assert.match(miss.stderr, /^architecture-keep: /);
  // containment: a symlinked memory directory pointing outside, and a target outside --root
  const root4 = tmp();
  const outside = tmp();
  fs.writeFileSync(path.join(outside, 'architecture.md'), 'KNOWN BYTES\n');
  const known = sha(path.join(outside, 'architecture.md'));
  fs.mkdirSync(path.join(root4, '.agents'));
  fs.symlinkSync(outside, path.join(root4, '.agents/memory'));
  const link = keepCli(['--root', root4, '--new', fx('new-architecture.md'), '--write', path.join(root4, '.agents/memory/architecture.md')]);
  assert.equal(link.status, 2);
  assert.match(link.stderr, /^architecture-keep: unsafe output/);
  assert.equal(sha(path.join(outside, 'architecture.md')), known);
  const away = keepCli(['--root', root4, '--new', fx('new-architecture.md'), '--write', path.join(outside, 'architecture.md')]);
  assert.equal(away.status, 2);
  assert.equal(sha(path.join(outside, 'architecture.md')), known);
});

// ---- workflow stub (own copy of coding-standards-gen.test.mjs's runner) ----

const MODULES = [{ name: 'src', files: ['src/app.js'], imports: [], importedBy: [], isCore: false }];
const SUMMARY = {
  module: 'src', purpose: 'The application.', keyFiles: [], publicAPI: ['app'], deps: [], domainConcepts: [], dataModel: [],
  externalIntegrations: [], serviceInterface: { isService: false, communicates: [] }, conventions: [], helpersDefined: [], helpersUsed: [], problemShapes: [],
};
const goodFacts = () => json('analysis-good.json').facts;

async function runWorkflow({ args = {}, infra = null } = {}) {
  const src = fs.readFileSync(WORKFLOW, 'utf8').replace('export const meta =', 'const meta =');
  const AsyncFunction = Object.getPrototypeOf(async function () {}).constructor;
  const fn = new AsyncFunction('args', 'agent', 'parallel', 'pipeline', 'phase', 'log', src);
  const calls = [];
  const agent = async (prompt, opts = {}) => {
    calls.push({ prompt, opts });
    const label = opts.label || '';
    if (label === 'analyze:infra') { if (infra === 'throw') throw new Error('reader died'); return structuredClone(infra); }
    if (label === 'analyze:src') return structuredClone(SUMMARY);
    if (label.startsWith('analyze:')) return null;
    if (label === 'synthesize:coding-standards') return null;
    return `## heading for ${label}`;
  };
  const parallel = (ts) => Promise.all(ts.map((t) => t().catch(() => null)));
  const pipeline = () => { throw new Error('pipeline not expected'); };
  const result = await fn({ modules: MODULES, docFiles: [], infraFiles: json('route-good.json'), today: '2026-12-06', projectName: 'fixture', ...args }, agent, parallel, pipeline, () => {}, () => {});
  return { result, calls };
}
const callsOf = (calls, label) => calls.filter((c) => c.opts.label === label);

test('workflow: the infra reader runs with no modules', async () => {
  const { ITEMS } = await import(SCRIPT_URL);
  const { result, calls } = await runWorkflow({ args: { modules: [] }, infra: { facts: goodFacts() } });
  const infra = callsOf(calls, 'analyze:infra');
  assert.equal(infra.length, 1);
  for (const p of ['compose.yml', '.gitlab-ci.yml', 'fly.toml']) assert.ok(infra[0].prompt.includes(p), p);
  assert.deepEqual(infra[0].opts.schema.properties.facts.items.properties.item.enum, ITEMS);
  assert.ok(result.error);
  assert.equal(result.infraAnalysis.readerStatus, 'ok');
  assert.deepEqual(result.infraAnalysis.facts, goodFacts());
  assert.equal(calls.filter((c) => (c.opts.label || '').startsWith('synthesize:')).length, 0);
  const none = await runWorkflow({ args: { modules: [], infraFiles: [] }, infra: { facts: goodFacts() } });
  assert.equal(callsOf(none.calls, 'analyze:infra').length, 0);
  assert.deepEqual(none.result.infraAnalysis, { readerStatus: 'skipped', facts: [] });
  for (const bad of [null, { facts: [] }]) {
    const f = await runWorkflow({ args: { modules: [] }, infra: bad });
    assert.equal(f.result.infraAnalysis.readerStatus, 'failed', JSON.stringify(bad));
  }
  const died = await runWorkflow({ args: { modules: [] }, infra: 'throw' });
  assert.equal(died.result.infraAnalysis.readerStatus, 'failed');
  const diedFull = await runWorkflow({ infra: 'throw' });
  assert.equal(diedFull.result.infraAnalysis.readerStatus, 'failed');
  assert.equal(callsOf(diedFull.calls, 'synthesize:architecture').length, 1);
});

test('workflow: the synthesizer gets only facts cited from routed files and is asked for no Infrastructure section', async () => {
  const extra = ['src/app.js:1', 'fly.toml:0', 'fly.toml:5-2'].map((evidence, i) => ({ item: 'hosting', status: 'found', fact: `stray fact ${i}`, evidence, resolveBy: '' }));
  const { calls } = await runWorkflow({ infra: { facts: [...goodFacts(), ...extra] } });
  const synth = callsOf(calls, 'synthesize:architecture');
  assert.equal(synth.length, 1);
  const p = synth[0].prompt;
  assert.ok(p.includes('flyctl deploy'));
  for (const s of ['src/app.js:1', 'fly.toml:0', 'fly.toml:5-2', '.env.example:1-2', 'rollback procedure']) assert.ok(!p.includes(s), s);
  assert.ok(!p.split('\n').includes('## Infrastructure'));
  assert.ok(p.includes('## Topology'));
  assert.ok(p.includes('## Service & Integration Map'));
});

// ---- command contract ----

const between = (text, a, b) => { const i = text.indexOf(a); assert.ok(i >= 0, a); const j = text.indexOf(b, i + a.length); assert.ok(j > i, b); return text.slice(i, j); };

test('contract: the commands call the helpers at their points', () => {
  const mc = read(path.join(ROOT, '.claude/commands/setup/map-codebase.md'));
  assert.ok(mc.split('infra-facts.mjs route').length - 1 >= 2);
  const cp1 = between(mc, '## 🛑 Checkpoint 1', '## Config scan');
  for (const s of ['route', 'final approved list', '--keep']) assert.ok(cp1.includes(s), s);
  for (const s of ['infra-facts.mjs render', '--expect-sha', '--stated', 'answers', 'domain/infrastructure.md']) assert.ok(mc.includes(s), s);
  const cp2 = between(mc, '## 🛑 Checkpoint 2', '## Phase 4');
  assert.ok(cp2.includes('unknown') && cp2.includes('stated'));
  const empty = mc.split(/\n\s*\n/).find((p) => p.includes('modules = []'));
  assert.ok(empty && empty.includes('3a') && empty.includes('never 3b'), empty);
  assert.ok(!mc.includes('Infrastructure needs no separate write'));
  assert.ok(mc.slice(mc.indexOf('## Critical rules')).includes('Never overwrite an existing `.agents/memory/domain/infrastructure.md`'));
  const a3 = between(mc, '\n3a. ', '\n3b. ');
  assert.ok(a3.includes('exit 2') && a3.includes('runs no `--update`'), a3);
  assert.ok(between(mc, '\n3b. ', '\n4. ').includes("whatever the render's exit"));
  const cc = read(path.join(ROOT, '.claude/commands/setup/create-CLAUDE_MD.md'));
  const s32 = between(cc, '### 3.2', '### 3.3');
  assert.ok(s32.includes('architecture-keep.mjs --root') && s32.includes('--write .agents/memory/architecture.md'));
  const attr = spawnSync('git', ['check-attr', 'merge', '--', '.agents/memory/domain/infrastructure.md'], { cwd: ROOT, encoding: 'utf8' });
  assert.match(attr.stdout.trim(), /merge: unspecified$/);
  const pb = read(path.join(ROOT, '.claude/starter-sync-playbook.md'));
  assert.ok(pb.split('\n').some((l) => l.startsWith('- `.gitattributes`') && l.includes('.agents/memory/domain/infrastructure.md')));
});
