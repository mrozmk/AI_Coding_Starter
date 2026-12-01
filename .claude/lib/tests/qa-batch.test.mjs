// CLI tests of the batch resolver of `/qa-verify batch` (.claude/lib/qa-batch.mjs): the first-parent
// units of `<from>..HEAD`, their files and added plans, the walk state and pre-merge record of each
// plan, the default `from` (feature record, tag), `--spec`, `--count` and the refusals. Every case
// builds its own fixture repo in a temp root and runs the CLI by its real path.
// Contract: .agents/reference/qa-evidence-families.md §7e and .claude/commands/qa-verify.md → Batch mode.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fs.realpathSync(fileURLToPath(import.meta.url)));
const BATCH = path.join(HERE, '../qa-batch.mjs');

const tmp = (p = 'qa-batch-') => fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), p)));

function git(cwd, ...args) {
  const r = spawnSync('git', ['-c', 'user.name=t', '-c', 'user.email=t@localhost', '-c', 'commit.gpgsign=false', ...args], { cwd, encoding: 'utf8' });
  assert.equal(r.status, 0, `git ${args.join(' ')}: ${r.stderr}`);
  return r.stdout.trim();
}

function write(root, rel, text) {
  const file = path.join(root, rel);
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, text);
}

function cli(args) {
  const r = spawnSync(process.execPath, [BATCH, ...args], { encoding: 'utf8' });
  return { status: r.status, stdout: r.stdout, stderr: r.stderr };
}

function resolved(root, extra = []) {
  const r = cli(['resolve', '--root', root, ...extra]);
  assert.equal(r.status, 0, r.stderr);
  return JSON.parse(r.stdout);
}

const WALK_PRESENT = ['## RUNTIME WALK', '', '- F1 — command `echo hi` — action: → expect: exit 0 — edge: `false` → expect: exit 1', ''];
const WALK_NONE = ['## RUNTIME WALK', '', '- none — docs only', ''];
const WALK_BAD = ['## RUNTIME WALK', '', '- bad line', ''];
const WALK_SCREENS = ['## RUNTIME WALK', '', '- S1 — screen `/orders` — unchanged', ''];

function plan(spec, walk) {
  return ['# Feature: x', '', `**Source spec:** \`${spec}\``, '', ...walk, '## ACCEPTANCE CRITERIA', '', '- AC-1 — x', ''].join('\n');
}

/** A repo on `main` with one base commit; returns { root, base }. */
function repo() {
  const root = tmp('qa-batch-repo-');
  git(root, 'init', '-q', '-b', 'main');
  write(root, 'README.md', 'base\n');
  git(root, 'add', '-A');
  git(root, 'commit', '-q', '-m', 'base');
  return { root, base: git(root, 'rev-parse', 'HEAD') };
}

/** A branch that adds `files` ({path: text}), merged into main with --no-ff; returns { merge, tip }. */
function mergeBranch(root, name, files) {
  git(root, 'checkout', '-q', '-b', name);
  for (const [rel, text] of Object.entries(files)) write(root, rel, text);
  git(root, 'add', '-A');
  git(root, 'commit', '-q', '-m', `work ${name}`);
  const tip = git(root, 'rev-parse', 'HEAD');
  git(root, 'checkout', '-q', 'main');
  git(root, 'merge', '-q', '--no-ff', '-m', `merge ${name}`, name);
  return { merge: git(root, 'rev-parse', 'HEAD'), tip };
}

function direct(root, rel, text) {
  write(root, rel, text);
  git(root, 'add', '-A');
  git(root, 'commit', '-q', '-m', `direct ${rel}`);
  return git(root, 'rev-parse', 'HEAD');
}

const marker = (run, from, to) =>
  `qa-verify:v1 feature run=${run} line=main from=${from} to=${to} group=x build=- pass=1 fail=0 env=0 needs-human=0`;

/** A §7e feature record of group `n` of `of` in run `run`. */
const record = (run, from, to, n = 1, of = 1) =>
  `## QA feature check — group x\n\n- Run: 2026-12-01 · batch ${from.slice(0, 7)}..${to.slice(0, 7)} on main · group ${n} of ${of}\n\n${marker(run, from, to)}\n`;

test('resolve lists merge and direct units with files and plans', () => {
  const { root, base } = repo();
  const { merge, tip } = mergeBranch(root, 'feat/1-a', {
    '.agents/plans/done/a.md': plan('.agents/specs/x.md', WALK_PRESENT),
    'src/a.js': 'a\n',
  });
  const d = direct(root, 'src/b.js', 'b\n');
  const out = resolved(root, ['--from', base]);
  assert.equal(out.schema, 1);
  assert.equal(out.from, base);
  assert.equal(out.from_source, 'arg');
  assert.equal(out.units.length, 2);
  const [m, c] = out.units;
  assert.equal(m.commit, merge);
  assert.equal(m.kind, 'merge');
  assert.equal(m.parent, base);
  assert.equal(m.delivered, tip);
  assert.ok(m.files.includes('.agents/plans/done/a.md'));
  assert.ok(m.files.includes('src/a.js'));
  assert.equal(m.plans[0].path, '.agents/plans/done/a.md');
  assert.equal(m.plans[0].spec, '.agents/specs/x.md');
  assert.equal(c.commit, d);
  assert.equal(c.kind, 'direct');
  assert.equal(c.delivered, d);
  assert.deepEqual(c.files, ['src/b.js']);
  assert.deepEqual(c.plans, []);
});

test('resolve marks walk present, none, absent and malformed', () => {
  const { root, base } = repo();
  mergeBranch(root, 'feat/1-p', { '.agents/plans/done/p.md': plan('.agents/specs/x.md', WALK_PRESENT) });
  mergeBranch(root, 'feat/2-n', { '.agents/plans/done/n.md': plan('.agents/specs/x.md', WALK_NONE) });
  mergeBranch(root, 'feat/3-a', { '.agents/plans/done/a.md': plan('.agents/specs/x.md', []) });
  mergeBranch(root, 'feat/4-m', { '.agents/plans/done/m.md': plan('.agents/specs/x.md', WALK_BAD) });
  const plans = resolved(root, ['--from', base]).units.map((u) => u.plans[0]);
  assert.equal(plans[0].walk, 'present');
  assert.equal(plans[0].walk_entries, 1);
  assert.equal(plans[1].walk, 'none');
  assert.equal(plans[2].walk, 'absent');
  assert.equal(plans[3].walk, 'malformed');
  assert.match(plans[3].walk_error, /bad line/);
});

test('resolve finds the pre-merge record at the delivered commit', () => {
  const { root, base } = repo();
  mergeBranch(root, 'feat/1-r', {
    '.agents/plans/done/r.md': plan('.agents/specs/x.md', WALK_PRESENT),
    '.agents/qa/r.md': '# record\n',
  });
  mergeBranch(root, 'feat/2-s', { '.agents/plans/done/s.md': plan('.agents/specs/x.md', WALK_PRESENT) });
  const [r, s] = resolved(root, ['--from', base]).units;
  assert.equal(r.plans[0].record, '.agents/qa/r.md');
  assert.equal(s.plans[0].record, null);
});

test("default from is the newest feature record's to", () => {
  const { root, base } = repo();
  const { merge: first } = mergeBranch(root, 'feat/1-a', { 'src/a.js': 'a\n' });
  mergeBranch(root, 'feat/2-b', { 'src/b.js': 'b\n' });
  git(root, 'checkout', '-q', '-b', 'side', base);
  const off = direct(root, 'src/off.js', 'off\n');
  git(root, 'checkout', '-q', 'main');
  const records = tmp('qa-batch-records-');
  write(records, 'qa-feature-20261130T100000Z-1.md', record('20261130T100000Z', base, base));
  write(records, 'qa-feature-20261201T100000Z-1.md', `${record('20261201T100000Z', base, first, 1, 2)}\n`);
  write(records, 'qa-feature-20261201T100000Z-2.md', record('20261201T100000Z', base, first, 2, 2));
  write(records, 'qa-feature-20261202T100000Z-1.md', record('20261202T100000Z', base, off));
  const out = resolved(root, ['--records', records]);
  assert.equal(out.from, first);
  assert.equal(out.from_source, 'record');
  assert.equal(out.units.length, 1);
});

test("a --spec run's record is not a baseline", () => {
  const { root, base } = repo();
  const { merge: first } = mergeBranch(root, 'feat/1-a', { 'src/a.js': 'a\n' });
  const { merge: second } = mergeBranch(root, 'feat/2-b', { 'src/b.js': 'b\n' });
  const records = tmp('qa-batch-records-');
  write(records, 'qa-feature-20261201T100000Z-1.md', record('20261201T100000Z', base, first));
  write(records, 'qa-feature-20261202T100000Z-1.md', record('20261202T100000Z', base, second).replace(`from=${base}`, 'from=-'));
  const out = resolved(root, ['--records', records]);
  assert.equal(out.from, first);
  assert.equal(out.units.length, 1);
});

test('a run missing a group record is not a baseline', () => {
  const { root, base } = repo();
  const { merge: first } = mergeBranch(root, 'feat/1-a', { 'src/a.js': 'a\n' });
  const { merge: second } = mergeBranch(root, 'feat/2-b', { 'src/b.js': 'b\n' });
  const records = tmp('qa-batch-records-');
  write(records, 'qa-feature-20261201T100000Z-1.md', record('20261201T100000Z', base, first));
  write(records, 'qa-feature-20261202T100000Z-1.md', record('20261202T100000Z', first, second, 1, 2));
  write(records, 'qa-feature-20261202T100000Z-3.md', record('20261202T100000Z', first, second, 3, 2));
  write(records, 'qa-feature-20261203T100000Z-1.md', `## QA feature check — group x\n\n${marker('20261203T100000Z', first, second)}\n`);
  const out = resolved(root, ['--records', records]);
  assert.equal(out.from, first);
  assert.equal(out.units.length, 1);
});

test('default from falls back to the newest tag', () => {
  const { root, base } = repo();
  git(root, 'tag', 'v1.0.0', base);
  mergeBranch(root, 'feat/1-a', { 'src/a.js': 'a\n' });
  const out = resolved(root, ['--records', tmp('qa-batch-records-')]);
  assert.equal(out.from, base);
  assert.equal(out.from_source, 'tag');
  assert.equal(out.units.length, 1);
});

test('no baseline refuses with exit 3', () => {
  const { root } = repo();
  mergeBranch(root, 'feat/1-a', { 'src/a.js': 'a\n' });
  const r = cli(['resolve', '--root', root, '--records', tmp('qa-batch-records-')]);
  assert.equal(r.status, 3);
  assert.match(r.stderr, /qa-batch: no baseline/);
  assert.equal(r.stdout, '');
});

test("from outside HEAD's history refuses with exit 3", () => {
  const { root, base } = repo();
  git(root, 'checkout', '-q', '-b', 'side', base);
  const off = direct(root, 'src/off.js', 'off\n');
  git(root, 'checkout', '-q', 'main');
  const r = cli(['resolve', '--root', root, '--from', off]);
  assert.equal(r.status, 3);
  assert.match(r.stderr, /is not in HEAD's history/);
});

test('a dirty tree refuses with exit 3', () => {
  const { root, base } = repo();
  write(root, 'README.md', 'changed\n');
  const r = cli(['resolve', '--root', root, '--from', base]);
  assert.equal(r.status, 3);
  assert.match(r.stderr, /commit or stash first/);
});

test("the run's own feature records leave the tree clean", () => {
  const { root, base } = repo();
  write(root, '.agents/handoffs/qa-feature-20261201T100000Z-1.md', record('20261201T100000Z', base, base));
  assert.equal(resolved(root, ['--from', base]).from, base);
  write(root, '.agents/handoffs/other.md', 'x\n');
  const r = cli(['resolve', '--root', root, '--from', base]);
  assert.equal(r.status, 3);
  assert.match(r.stderr, /commit or stash first/);
});

test('a team clone refuses with exit 2', () => {
  for (const file of ['team.json', 'session.json']) {
    const { root, base } = repo();
    write(root, `.agents/team/${file}`, '{}\n');
    const r = cli(['resolve', '--root', root, '--from', base]);
    assert.equal(r.status, 2, file);
    assert.match(r.stderr, /run the feature check from the main checkout/);
  }
});

test('--spec selects the units whose plan names the spec', () => {
  const { root } = repo();
  const { merge } = mergeBranch(root, 'feat/1-x', { '.agents/plans/done/x.md': plan('.agents/specs/x.md', WALK_PRESENT) });
  mergeBranch(root, 'feat/2-y', { '.agents/plans/done/y.md': plan('.agents/specs/y.md', WALK_PRESENT) });
  const out = resolved(root, ['--spec', '.agents/specs/x.md']);
  assert.equal(out.from_source, 'spec');
  assert.equal(out.from, null);
  assert.deepEqual(out.units.map((u) => u.commit), [merge]);
  const none = cli(['resolve', '--root', root, '--spec', '.agents/specs/z.md']);
  assert.equal(none.status, 3);
  assert.match(none.stderr, /qa-batch: no merged plan names/);
});

test('--count prints one line', () => {
  const { root, base } = repo();
  mergeBranch(root, 'feat/1-a', { '.agents/plans/done/a.md': plan('.agents/specs/x.md', WALK_PRESENT) });
  direct(root, 'src/b.js', 'b\n');
  const r = cli(['resolve', '--root', root, '--from', base, '--count']);
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /^units=2 walk=1 since=[0-9a-f]{7} \(arg\)\n$/);
  const outFile = path.join(tmp('qa-batch-out-'), 'batch.json');
  const both = cli(['resolve', '--root', root, '--from', base, '--count', '--out', outFile]);
  assert.equal(both.status, 0, both.stderr);
  assert.match(both.stdout, /^units=2 walk=1 /);
  assert.equal(JSON.parse(fs.readFileSync(outFile, 'utf8')).units.length, 2);
});

test('--count leaves out a walk of screens only', () => {
  const { root, base } = repo();
  mergeBranch(root, 'feat/1-s', { '.agents/plans/done/s.md': plan('.agents/specs/x.md', WALK_SCREENS) });
  const out = resolved(root, ['--from', base]);
  assert.equal(out.units[0].plans[0].walk, 'present');
  assert.equal(out.units[0].plans[0].walk_entries, 0);
  const r = cli(['resolve', '--root', root, '--from', base, '--count']);
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /^units=1 walk=0 /);
});

test('an empty batch is exit 0 with no units', () => {
  const { root } = repo();
  mergeBranch(root, 'feat/1-a', { 'src/a.js': 'a\n' });
  assert.deepEqual(resolved(root, ['--from', 'HEAD']).units, []);
  const r = cli(['resolve', '--root', root, '--from', 'HEAD', '--count']);
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /^units=0 walk=0 since=[0-9a-f]{7} \(arg\)\n$/);
});

test('an unknown command is a usage error', () => {
  const r = cli(['nosuch']);
  assert.equal(r.status, 2);
  assert.match(r.stderr, /usage/);
});
