// End-to-end proof of the backlog chain (#532): two example projects (fixtures/backlog-chain/new and
// legacy) walk every model-free link — migration, checker and coverage gate, design ties, the
// recorded review, the delivery plan, a landed wave, the drift count / report / sync / record, the
// plan again — each link fed by the previous one's real output, and every writer runs twice to prove
// the second identical run changes nothing. Spec: the chain table of
// .agents/specs/2026-12-13-prove-backlog-chain-end-to-end.md. No network: PRs come from a --prs file.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const LIB = path.join(HERE, '..');
const FIX = path.join(HERE, 'fixtures', 'backlog-chain');
const CHECK = path.join(LIB, 'backlog-check.mjs');
const COVER = path.join(LIB, 'backlog-coverage.mjs');
const MIGRATE = path.join(LIB, 'backlog-migrate.mjs');
const PLAN = path.join(LIB, 'delivery-plan.mjs');
const DRIFT = path.join(LIB, 'backlog-drift.mjs');
const SOURCE = path.join(LIB, 'backlog-source.sh');
const LEDGER = path.join(LIB, 'qa-ledger.sh');

const tmp = (prefix) => fs.realpathSync.native(fs.mkdtempSync(path.join(os.tmpdir(), prefix)));
// No inherited git override reaches a spawned process: the copy is the only repository in play.
const SCRATCH_HOME = tmp('backlog-chain-home-');
const ENV = {
  ...Object.fromEntries(Object.entries(process.env).filter(([k]) => !k.startsWith('GIT_'))),
  GIT_CONFIG_GLOBAL: '/dev/null', GIT_CONFIG_NOSYSTEM: '1', HOME: SCRATCH_HOME, XDG_CONFIG_HOME: SCRATCH_HOME,
};
const GIT = ['-c', 'user.name=Chain Test', '-c', 'user.email=chain@example.invalid', '-c', 'commit.gpgsign=false',
  '-c', 'init.defaultBranch=main', '-c', 'core.hooksPath=/dev/null'];

// Expected values, stated in fixtures/backlog-chain/README.md.
const WARNINGS = {
  new: ['warning: quality Tasks not planned: [audit:security], [audit:seo-geo], [audit:wcag], [upkeep:architecture-review], [upkeep:cleanup-workflow] — add them with /update-backlog (.claude/skills/backlog/quality-tasks.md); only [audit:seo-geo] and [audit:wcag] may be ruled out under ## Consciously out of scope'],
  legacy: ['warning: quality Tasks not planned: [audit:security], [audit:seo-geo], [audit:wcag], [upkeep:architecture-review], [upkeep:cleanup-workflow] — add them with /update-backlog (.claude/skills/backlog/quality-tasks.md); only [audit:seo-geo] and [audit:wcag] may be ruled out under ## Consciously out of scope'],
};
const CITES = {
  new: { 'E1-1': ['R-1', 'R-5'], 'E1-2': ['BR-2', 'R-2'], 'E1-3': ['R-3'], 'E1-4': ['BR-1', 'R-4'] },
  legacy: { 'E1-1': ['FL-1.A1', 'R-1', 'R-5'], 'E1-2': ['FL-1.A2', 'R-2'], 'E1-3': ['FL-1.A3', 'R-3'], 'E1-4': ['FL-1.A4', 'R-4'] },
};
const MACHINES = {
  new: [
    { id: 'M1', role: 'tech-lead', teams: 2, core: true, confirmed: '2026-12-01' },
    { id: 'M2', role: 'developer', teams: 1, core: false, confirmed: false },
  ],
  legacy: [
    { id: 'M1', role: 'tech-lead', teams: 2, core: true, confirmed: false },
    { id: 'M2', role: 'developer', teams: 1, core: false, confirmed: false },
  ],
};
const WAVE1 = { new: ['E0-1'], legacy: ['E1-1'] };
const REPLANNED = { new: [['E1-1'], ['E1-2', 'E1-3', 'E1-7']], legacy: [['E1-2', 'E1-3', 'E1-7']] };
const SPREAD = ['E1-2', 'E1-3', 'E1-7'];
const PRE_SCOPE = 'pre-Scope backlog (Wave / Slice columns) — run: node .claude/lib/backlog-migrate.mjs --write';
const LEGACY_PLAN_WARNING = 'legacy delivery profile (people and sessions) read as 2 machines';

function g(dir, ...args) {
  const r = spawnSync('git', [...GIT, '-C', dir, ...args], { encoding: 'utf8', env: ENV });
  if (r.status !== 0) throw new Error(`git ${args.join(' ')}: ${r.stderr}`);
  return r.stdout.trim();
}
const read = (dir, rel) => fs.readFileSync(path.join(dir, rel), 'utf8');
function write(dir, rel, text) {
  fs.mkdirSync(path.dirname(path.join(dir, rel)), { recursive: true });
  fs.writeFileSync(path.join(dir, rel), text);
}
/** Run a lib script (node, or bash for `.sh`) by its real path: `{ code, out, err }`. */
function run(script, args, { cwd } = {}) {
  const cmd = script.endsWith('.sh') ? ['bash', [script, ...args]] : [process.execPath, [script, ...args]];
  const r = spawnSync(cmd[0], cmd[1], { encoding: 'utf8', cwd, env: ENV });
  return { code: r.status, out: r.stdout, err: r.stderr };
}
const both = (r) => `${r.out}${r.err}`;
function ok(r, what) {
  assert.equal(r.code, 0, `${what} exit ${r.code}\n${both(r)}`);
  return r;
}

/** `{ rel: sha256 }` of every file of the copy except `.git/`. */
function snapshotTree(dir) {
  const out = {};
  const walk = (abs, rel) => {
    for (const e of fs.readdirSync(abs, { withFileTypes: true })) {
      if (!rel && e.name === '.git') continue;
      const r = rel ? `${rel}/${e.name}` : e.name;
      if (e.isDirectory()) walk(path.join(abs, e.name), r);
      else out[r] = crypto.createHash('sha256').update(fs.readFileSync(path.join(abs, e.name))).digest('hex');
    }
  };
  walk(dir, '');
  return out;
}
/** Only the time-dependent bytes the writers emit: the Last check date and JSON `date` values. */
const mask = (text) => text
  .replace(/\*\*Last check:\*\* \d{4}-\d{2}-\d{2}/g, '**Last check:** <date>')
  .replace(/"date": "[^"]*"/g, '"date": "<date>"');

/** The Task table, read by its header: `{ id: { column: cell } }`. */
function taskRows(dir) {
  const lines = read(dir, '.agents/backlog.md').split('\n');
  const h = lines.findIndex((l) => l.startsWith('| ID | Epic | Task |'));
  assert.ok(h !== -1, 'the Task table header is present');
  const cells = (l) => l.slice(2, -2).split(' | ');
  const cols = cells(lines[h]);
  const out = {};
  for (let i = h + 2; i < lines.length && lines[i].startsWith('|'); i += 1) {
    const c = cells(lines[i]);
    out[c[0]] = Object.fromEntries(cols.map((k, j) => [k, c[j]]));
  }
  return out;
}
const sorted = (xs) => [...xs].sort();
const json = (r, what) => {
  try { return JSON.parse(r.out); } catch (e) { throw new Error(`${what}: not JSON — ${e.message}\n${both(r)}`); }
};

/** A scratch git repo (branch main) holding a copy of FIX/<example>; `edit(dir)` runs before the first commit. */
function project(example, { edit } = {}) {
  const dir = path.join(tmp('backlog-chain-'), example);
  fs.cpSync(path.join(FIX, example), dir, { recursive: true });
  edit?.(dir);
  g(dir, 'init', '-q', '-b', 'main');
  assert.equal(fs.realpathSync.native(path.resolve(dir, g(dir, 'rev-parse', '--git-common-dir'))), path.join(dir, '.git'), 'the copy is its own repository');
  g(dir, 'add', '-A');
  g(dir, 'commit', '-q', '-m', 'fixture');
  return dir;
}

/** A valid qa-ledger:v1 record of the branch tip for `plan` (built and checked by qa-ledger.sh itself). */
function qaRecord(dir, plan) {
  const st = spawnSync('bash', [LEDGER, 'state', 'HEAD'], { encoding: 'utf8', cwd: dir, env: ENV }).stdout.trim();
  assert.match(st, /^[0-9a-f]{12}$/, 'qa-ledger state');
  const build = g(dir, 'rev-parse', 'HEAD');
  return `## QA ledger — ${plan}

- Run: 2026-12-13 · solo
- Build: ${build} · clean · state ${st}
- Environment: checkout (solo) — no host
- Criteria from: .agents/plans/active/${plan} (1 criteria)

### Criteria
- AC-1 [abcdef] — met — test — x-test.sh :: case 1

### Checks
- Runtime check: SKIPPED — not configured
- Design comparison: not run — no reference design
- Code gate: APPROVE · Tests: passed=1 failed=0

qa-ledger:v1 record run=20261213T120000Z plan=${plan} state=${st} build=${build} met=1 unconfirmed=0 deferred=0 unmet=0
`;
}

let branchNo = 0;
/** Land `files` ({ rel: text }) on main through a branch, the plan's QA record and a `--no-ff` merge. */
function land(dir, files, { qa }) {
  const b = `work-${branchNo += 1}`;
  g(dir, 'checkout', '-q', '-b', b, 'main');
  for (const [rel, text] of Object.entries(files)) write(dir, rel, text);
  g(dir, 'add', '-A');
  g(dir, 'commit', '-q', '-m', `deliver ${qa}`);
  write(dir, `.agents/qa/${qa}`, qaRecord(dir, qa));
  g(dir, 'add', '-A');
  g(dir, 'commit', '-q', '-m', 'record the QA ledger');
  g(dir, 'checkout', '-q', 'main');
  g(dir, 'merge', '-q', '--no-ff', b, '-m', `Merge ${b}`);
  return g(dir, 'rev-parse', 'HEAD');
}

/** A --prs file outside the copy for every first-parent merge of main, each `Backlog impact: none`. */
function prsFile(dir) {
  const merges = g(dir, 'rev-list', '--first-parent', '--merges', 'main').split('\n').filter(Boolean);
  const file = path.join(tmp('backlog-chain-prs-'), 'prs.json');
  fs.writeFileSync(file, JSON.stringify(merges.map((sha, i) => ({ merge_commit: sha, number: i + 1, body: '## Wrap-up\nBacklog impact: none\nFollow-ups: none' }))));
  return file;
}

/** The `### <id> — …` blocks of the legacy `## Acceptance criteria` section: `{ id: lines[] }`. */
function criteriaBlocks(text) {
  const lines = text.split('\n');
  const start = lines.indexOf('## Acceptance criteria');
  assert.ok(start !== -1, 'the legacy backlog holds ## Acceptance criteria');
  const out = {};
  let open = null;
  for (const l of lines.slice(start + 1)) {
    if (l.startsWith('## ')) break;
    const h = /^### (E\d+-\d+) — /.exec(l);
    if (h) { open = h[1]; out[open] = []; continue; }
    if (open && l.trim() !== '') out[open].push(l);
  }
  return out;
}

/** `delivery-plan.md`'s wave tables: `{ wave: ['<id> <machine> <team>', …] }`. */
function planWaves(text) {
  const out = {};
  let wave = null;
  for (const l of text.split('\n')) {
    const h = /^### Wave (\d+) — /.exec(l);
    if (h) { wave = Number(h[1]); out[wave] = []; continue; }
    if (l.startsWith('## ')) wave = null;
    const m = wave && /^\| \d+ \| (E\d+-\d+) \| .* \| (M\d+) · (\d+)(?: \(what-if\))? \| [^|]+ \|$/.exec(l);
    if (m) out[wave].push(`${m[1]} ${m[2]} ${m[3]}`);
  }
  return out;
}
const jsonWaves = (plan) => Object.fromEntries(plan.waves.map((w) => [w.wave, w.tasks.map((x) => `${x.id} ${x.machine} ${x.team}`)]));
const placement = (plan) => Object.fromEntries(plan.waves.flatMap((w) => w.tasks.map((x) => [x.id, `wave ${w.wave} ${x.machine}`])));

/**
 * One link as a subtest: a failure carries the link's name in its message and stops the walk (a
 * failed `t.test` does not reject the parent, and every later link reads this one's output).
 */
async function step(t, name, fn) {
  let failed = null;
  await t.test(name, async (tt) => {
    try { await fn(tt); } catch (e) { e.message = `${name}: ${e.message}`; failed = e; throw e; }
  });
  if (failed) throw failed;
}

function planJson(dir) {
  return json(ok(run(PLAN, ['--root', dir, '--json'], { cwd: dir }), 'delivery-plan --json'), 'delivery-plan --json');
}
function owner(dir) {
  return ok(run(SOURCE, ['owner', '--root', dir]), 'backlog-source owner').out.trim().split('\n');
}
function gateFresh(dir) {
  const r = ok(run(CHECK, ['--root', dir, '--review-gate', '/setup:delivery-plan']), 'review gate');
  assert.ok(r.out.includes('backlog review: fresh'), `the gate is fresh:\n${both(r)}`);
}
const reviewFiles = (dir) => mask(read(dir, '.agents/backlog.md')) + mask(read(dir, '.agents/backlog/review-baseline.json'));
const backlogFiles = (dir) => Object.fromEntries(Object.entries(snapshotTree(dir)).filter(([k]) => k === '.agents/backlog.md' || k.startsWith('.agents/backlog/')));

/** The plan's machines and waves, asserted per example; returns the JSON. */
function assertPlan(example, plan, dir) {
  assert.deepEqual(plan.config.machines, MACHINES[example], 'config.machines');
  const rows = taskRows(dir);
  const live = Object.keys(rows).filter((id) => rows[id].Status !== 'DONE');
  const ids = plan.waves.flatMap((w) => w.tasks.map((x) => {
    for (const k of ['id', 'machine', 'team']) assert.ok(x[k] !== undefined, `wave ${w.wave} task has ${k}: ${JSON.stringify(x)}`);
    return x.id;
  }));
  assert.deepEqual(sorted(ids), sorted(live), 'every live Task is in exactly one wave');
  return plan;
}

async function walk(example, t, { dir = project(example), until = 8 } = {}) {
  const legacy = example === 'legacy';
  const st = {};

  if (legacy) {
    await step(t, 'link 0 older shapes are refused until migrated', () => {
      const before = snapshotTree(dir);
      for (const args of [[], ['--review-gate', '/setup:delivery-plan']]) {
        const r = run(CHECK, ['--root', dir, ...args]);
        assert.equal(r.code, 1, `backlog-check ${args.join(' ')} exit\n${both(r)}`);
        assert.ok(both(r).includes(PRE_SCOPE), `backlog-check ${args.join(' ')} names the migration:\n${both(r)}`);
      }
      assert.deepEqual(snapshotTree(dir), before, 'nothing written');
    });

    await step(t, 'link 1 migration', () => {
      const blocks = criteriaBlocks(read(dir, '.agents/backlog.md'));
      const r = ok(run(MIGRATE, ['--root', dir, '--write']), 'backlog-migrate --write');
      assert.ok(r.out.includes('criteria moved: 11 in 10 Tasks'), r.out);
      const md = read(dir, '.agents/backlog.md');
      assert.ok(md.includes('| Scope |') && !md.includes('| Wave |') && !md.includes('| Slice |'), 'Scope replaces Wave / Slice');
      assert.ok(!md.includes('## Parallel plan'), '## Parallel plan is gone');
      assert.ok(!md.includes('## Acceptance criteria'), 'the criteria left backlog.md');
      assert.match(md, /\*\*Detail:\*\* full/, 'Detail full');
      const rows = taskRows(dir);
      for (const [id, row] of Object.entries(rows)) assert.equal(row.Scope, id === 'E1-1' ? 'CORE' : 'MUST', `${id} Scope`);
      const epic = read(dir, '.agents/backlog/E1-pre-orders.md');
      assert.deepEqual(sorted(Object.keys(blocks)), sorted(Object.keys(rows)), 'one block per Task');
      for (const [id, lines] of Object.entries(blocks)) {
        assert.ok(lines.some((l) => l.startsWith('**Goal:**')) && lines.some((l) => l.startsWith(`- **${id}.AC`)), `${id} block has its Goal and criteria`);
        assert.ok(epic.includes(lines.join('\n')), `${id}'s block is verbatim in the Epic file`);
      }
    });

    await t.test('repeat: the migration changes nothing', () => {
      const before = snapshotTree(dir);
      const r = ok(run(MIGRATE, ['--root', dir, '--write']), 'second backlog-migrate --write');
      assert.ok(r.out.includes('already migrated — nothing to do'), r.out);
      assert.deepEqual(snapshotTree(dir), before, 'every file byte-identical');
    });
  }

  await step(t, 'link 2 discovery and architecture reach the backlog', () => {
    const c = ok(run(CHECK, ['--root', dir]), 'backlog-check');
    assert.match(c.out, /^backlog-check: 0 error\(s\), \d+ warning\(s\)$/m, c.out);
    const warnings = both(c).split('\n').filter((l) => l.startsWith('warning:'));
    assert.deepEqual(sorted(warnings), sorted(WARNINGS[example]), 'the checker warnings are the README list');
    const rows = taskRows(dir);
    if (legacy) {
      assert.ok(!fs.existsSync(path.join(dir, 'docs/map/system.yaml')), 'legacy: no system map');
      for (const [id, row] of Object.entries(rows)) assert.equal(row.Node, '—', `${id} Node`);
    } else {
      ok(run(CHECK, ['--root', dir, '--system-only']), 'backlog-check --system-only');
      const nodes = new Set([...read(dir, 'docs/map/system.yaml').matchAll(/^ {2}- id: (\S+)$/gm)].map((m) => m[1]));
      for (const [id, row] of Object.entries(rows)) assert.ok(nodes.has(row.Node), `${id} Node ${row.Node} resolves in the system map`);
    }
    for (const args of [['--cut', '--json'], ['--criteria', '--json'], ['--json']]) {
      const r = run(COVER, ['--root', dir, ...args]);
      const res = json(r, `backlog-coverage ${args.join(' ')}`);
      assert.equal(r.code, 0, `backlog-coverage ${args.join(' ')} gaps ${JSON.stringify(res.gaps)}`);
      assert.deepEqual(res.gaps, [], `backlog-coverage ${args.join(' ')} gaps ${JSON.stringify(res.gaps)}`);
      assert.deepEqual(res.skipped, [], `backlog-coverage ${args.join(' ')} skipped`);
      if (args.length === 1) assert.deepEqual(res.cite, CITES[example], 'the cite map');
    }
  });
  if (until < 3) return;

  await t.test('repeat: the checker render changes nothing', () => {
    const before = backlogFiles(dir);
    ok(run(CHECK, ['--root', dir, '--write']), 'backlog-check --write');
    assert.deepEqual(backlogFiles(dir), before, 'backlog.md and the Epic files byte-identical');
  });

  await step(t, 'link 3 design ties', () => {
    const m = json(ok(run(CHECK, ['--root', dir, '--mockups']), 'backlog-check --mockups'), '--mockups');
    assert.deepEqual(m.rejected, [], 'rejected');
    if (legacy) {
      assert.deepEqual(m.mockups, [], 'legacy: no design set');
    } else {
      const ready = path.join(dir, '.agents/specs/design/Ready');
      const onDisk = fs.readdirSync(ready, { recursive: true }).filter((f) => f.endsWith('.html')).map((f) => `.agents/specs/design/Ready/${f}`);
      assert.deepEqual(sorted(m.mockups.map((x) => x.path)), sorted(onDisk), 'the set is every Ready mockup');
      const screens = [...read(dir, 'docs/discovery.md').matchAll(/^\| `([^`]+)` \| [0-9a-f]{12} \| target \|/gm)].map((x) => x[1]);
      assert.deepEqual(sorted(screens), sorted(onDisk), 'the screen map names every Ready mockup');
      const rows = taskRows(dir);
      for (const s of screens) {
        const tied = m.mockups.find((x) => x.path === s)?.tasks ?? [];
        assert.ok(tied.some((id) => rows[id] && rows[id].Status !== 'withdrawn'), `${s} is tied by a live Task`);
      }
    }
    st.mockups = m.mockups.length;
  });
  if (until < 4) return;

  const snapshot = () => {
    const file = path.join(tmp('backlog-chain-snap-'), 'snap.json');
    ok(run(CHECK, ['--root', dir, '--review-snapshot', '--out', file]), 'backlog-check --review-snapshot');
    return file;
  };
  const record = (snap) => ok(run(CHECK, ['--root', dir, '--record-review', '--mode', 'detail', '--scope', 'all', '--verdict', 'ship',
    '--design', legacy ? 'skipped' : `ran:${st.mockups}`, '--snapshot', snap, '--by', '/setup:create-backlog']), 'backlog-check --record-review');

  await step(t, 'link 4 the review is recorded', () => {
    const snap = JSON.parse(fs.readFileSync(snapshot(), 'utf8'));
    const hex = /^[0-9a-f]{12}$/;
    assert.match(snap['docs/architecture.md'] ?? '', hex, 'the snapshot hashes the architecture');
    const designs = Object.keys(snap).filter((k) => k.startsWith('.agents/specs/design/'));
    if (legacy) {
      assert.equal(snap['docs/map/system.yaml'], 'absent', 'legacy: the map key holds absent');
      assert.deepEqual(designs, [], 'legacy: no mockup in the snapshot');
    } else {
      assert.match(snap['docs/map/system.yaml'] ?? '', hex, 'the snapshot hashes the system map');
      assert.equal(designs.length, st.mockups, 'every Ready mockup is in the snapshot');
      for (const k of designs) assert.match(snap[k], hex, `${k} hash`);
    }
    st.snap = snapshot();
    const r = record(st.snap);
    assert.match(r.out, /^Baseline: recorded/m, r.out);
    const baseline = JSON.parse(read(dir, '.agents/backlog/review-baseline.json')).baseline;
    assert.equal(baseline.by, '/setup:create-backlog', 'baseline.by');
    gateFresh(dir);
  });

  await t.test('repeat: the review record changes nothing', () => {
    const before = reviewFiles(dir);
    record(snapshot());
    assert.equal(reviewFiles(dir), before, 'backlog.md and review-baseline.json identical (dates masked)');
    gateFresh(dir);
  });
  if (until < 5) return;

  const answers = path.join(tmp('backlog-chain-answers-'), 'answers.json');
  const convert = () => ok(run(PLAN, ['--root', dir, '--set-profile', answers], { cwd: dir }), 'delivery-plan --set-profile');
  const writePlan = () => ok(run(PLAN, ['--root', dir, '--write'], { cwd: dir }), 'delivery-plan --write');
  await step(t, 'link 5 plan with waves', () => {
    const plan = assertPlan(example, planJson(dir), dir);
    assert.equal(plan.config.source, legacy ? 'legacy' : 'profile', 'config.source');
    const legacyWarned = plan.warnings.some((w) => w.startsWith(LEGACY_PLAN_WARNING));
    assert.equal(legacyWarned, legacy, `the legacy profile warning: ${JSON.stringify(plan.warnings)}`);
    const w1 = plan.waves.find((w) => w.wave === 1);
    assert.deepEqual(sorted(w1.tasks.map((x) => x.id)), WAVE1[example], 'wave 1');
    const rows = taskRows(dir);
    for (const x of w1.tasks) {
      assert.equal(rows[x.id].Scope, 'CORE', `${x.id} in wave 1 is CORE`);
      assert.equal(x.machine, 'M1', `${x.id} runs on the CORE machine`);
    }
    const own = owner(dir);
    if (legacy) assert.deepEqual(own, ['owner=legacy', 'backlog_file=present', 'repair=none'], 'plan owner');
    else assert.equal(own[0], 'owner=local', 'plan owner');
    st.plan = plan;
    if (legacy) {
      fs.writeFileSync(answers, ok(run(PLAN, ['--root', dir, '--print-profile'], { cwd: dir }), 'delivery-plan --print-profile').out);
      convert();
      const profile = JSON.parse(read(dir, '.claude/project-profile.json'));
      assert.deepEqual(profile.delivery.machines, MACHINES.legacy, 'the converted machines');
      assert.equal(profile.workflow.backlog_source, undefined, 'the conversion records no plan owner');
      const converted = assertPlan(example, planJson(dir), dir);
      assert.equal(converted.config.source, 'profile', 'config.source after the conversion');
      assert.ok(!converted.warnings.some((w) => w.startsWith(LEGACY_PLAN_WARNING)), `no legacy warning: ${JSON.stringify(converted.warnings)}`);
      assert.deepEqual(placement(converted), placement(plan), 'the same waves on the same machines');
      st.plan = converted;
    }
    writePlan();
    assert.deepEqual(planWaves(read(dir, '.agents/backlog/delivery-plan.md')), jsonWaves(st.plan), 'delivery-plan.md waves match the JSON');
  });

  if (legacy) {
    await t.test('repeat: the profile conversion changes nothing', () => {
      const before = read(dir, '.claude/project-profile.json');
      convert();
      assert.equal(read(dir, '.claude/project-profile.json'), before, 'the profile byte-identical');
      assert.deepEqual(owner(dir), ['owner=legacy', 'backlog_file=present', 'repair=none'], 'plan owner after the repeat');
    });
  }
  await t.test('repeat: the plan changes nothing', () => {
    const before = read(dir, '.agents/backlog/delivery-plan.md');
    writePlan();
    assert.equal(read(dir, '.agents/backlog/delivery-plan.md'), before, 'delivery-plan.md byte-identical');
  });
  g(dir, 'add', '-A');
  g(dir, 'commit', '-q', '-m', 'record the backlog review and the delivery plan');
  if (until < 6) return;

  await step(t, 'link 6 a batch lands', () => {
    const rows = taskRows(dir);
    st.landed = st.plan.waves.find((w) => w.wave === 1).tasks.map((x) => x.id);
    st.before = {};
    for (const id of st.landed) {
      const nx = json(ok(run(CHECK, ['--root', dir, '--next-ids', id]), `--next-ids ${id}`), '--next-ids');
      const current = nx.tasks[id].current;
      assert.ok(current.length > 0, `${id} has criteria`);
      st.before[id] = current;
      const lower = id.toLowerCase();
      const spec = `.agents/specs/2026-12-13-${lower}.md`;
      land(dir, {
        [`.agents/plans/done/${id}-plan.md`]: `# Plan\n\n**Source spec:** \`${spec}\`\n**Tasks:** ${id}\n`,
        [spec]: `# Design: ${rows[id].Task}\n\n**Date:** 2026-12-13\n**Status:** Approved\n\n## Acceptance Criteria\n\n${current.map((c) => `- **${c.id}** — ${c.text}`).join('\n')}\n`,
        [legacy ? `src/${lower}.js` : `src/${rows[id].Node}/${lower}.js`]: `// ${id}\n`,
      }, { qa: `${id}-plan.md` });
    }
    const merges = g(dir, 'rev-list', '--first-parent', '--merges', 'main').split('\n').filter(Boolean);
    assert.equal(merges.length, st.landed.length, 'one --no-ff merge per wave-1 Task');
  });
  if (until < 7) return;

  const drift = (...args) => run(DRIFT, [args[0], '--root', dir, ...args.slice(1)], { cwd: dir });
  const report = (prs) => {
    const file = path.join(tmp('backlog-chain-report-'), 'r.json');
    ok(drift('report', '--json', '--out', file, '--prs', prs), 'backlog-drift report');
    return { file, data: JSON.parse(fs.readFileSync(file, 'utf8')) };
  };
  const signals = (data) => data.roots.flatMap((r) => r.signals ?? []);
  const countLine = (merges, records, since) => {
    const r = ok(drift('count'), 'backlog-drift count');
    assert.match(r.out, new RegExp(`^root=\\. merges=${merges} records=${records} since=[0-9a-f]{7} \\(${since}\\)\\n$`), r.out);
  };

  const recordWatermark = () => {
    const head = g(dir, 'rev-parse', 'HEAD');
    const r = ok(drift('record', '--code-root', '.', '--rev', head), 'backlog-drift record');
    assert.equal(r.out, `recorded: . ${head.slice(0, 7)} (main)\n`, r.out);
  };

  // The order is fixed: sync refuses a report whose HEAD or backlog moved, and a report after the
  // record covers an empty interval. The two repeats run inside the link, at their place in it.
  await step(t, 'link 7 the drift check', async (tt) => {
    // Legacy: the commit of the migration and the profile conversion touches .claude/, so the drift
    // counts it as one more landing — with no Task, no record and no signal.
    countLine(st.landed.length + (legacy ? 1 : 0), st.landed.length, 'backlog-added');
    st.prs = prsFile(dir);
    const r1 = report(st.prs);
    const setup = r1.data.roots[0].landings.filter((l) => l.tasks.length === 0);
    assert.deepEqual(setup.map((l) => l.subject), legacy ? ['record the backlog review and the delivery plan'] : [], 'landings without a Task');
    assert.equal(r1.data.syncOnly, true, `syncOnly: ${JSON.stringify(signals(r1.data), null, 2)}`);
    assert.equal(r1.data.clean, false, 'clean');
    assert.ok(!signals(r1.data).some((s) => s.kind === 'unmapped-paths'), 'no unmapped-paths signal');
    assert.deepEqual(sorted(new Set(signals(r1.data).flatMap((s) => s.tasks ?? []))), sorted(st.landed), 'the landed and unsynced Tasks');
    const s = ok(drift('sync', '--from', r1.file, '--write'), 'backlog-drift sync --write');
    const carried = /^Review: carried \(light: status,ref ([^)]+)\)$/m.exec(s.out);
    assert.ok(carried, `the review is carried:\n${s.out}`);
    assert.deepEqual(sorted(carried[1].split(',')), sorted(st.landed), 'the carried Tasks');
    const rows = taskRows(dir);
    for (const id of st.landed) {
      assert.equal(rows[id].Status, 'DONE', `${id} Status`);
      const spec = `.agents/specs/2026-12-13-${id.toLowerCase()}.md`;
      assert.ok(rows[id].Ref.includes(`.agents/plans/done/${id}-plan.md`) && rows[id].Ref.includes(spec), `${id} Ref: ${rows[id].Ref}`);
      const nx = json(ok(run(CHECK, ['--root', dir, '--next-ids', id]), `--next-ids ${id}`), '--next-ids').tasks[id];
      assert.equal(nx.source, spec, `${id} criteria resolve from the landed spec`);
      assert.deepEqual(nx.current, st.before[id], `${id} criteria unchanged`);
    }
    gateFresh(dir);

    await tt.test('repeat: the drift sync writes nothing twice', () => {
      const before = snapshotTree(dir);
      const r2 = report(st.prs);
      assert.equal(r2.data.clean, true, `a fresh report is clean: ${JSON.stringify(signals(r2.data), null, 2)}`);
      assert.deepEqual(signals(r2.data), [], 'no signal');
      assert.equal(r2.data.roots[0].landings.length, r1.data.roots[0].landings.length, 'the same interval');
      const again = drift('sync', '--from', r1.file, '--write');
      assert.equal(again.code, 1, `the replay is refused:\n${both(again)}`);
      assert.ok(again.err.includes('backlog-drift: .agents/backlog.md changed since the report — run report again'), both(again));
      assert.deepEqual(snapshotTree(dir), before, 'every file unchanged');
    });

    g(dir, 'add', '-A');
    g(dir, 'commit', '-q', '-m', 'sync the backlog after the batch');
    recordWatermark();
    countLine(0, 0, 'watermark');

    await tt.test('repeat: the watermark record changes nothing', () => {
      const before = mask(read(dir, '.agents/backlog/drift.json'));
      recordWatermark();
      assert.equal(mask(read(dir, '.agents/backlog/drift.json')), before, 'drift.json identical (date masked)');
      countLine(0, 0, 'watermark');
    });
  });
  if (until < 8) return;

  await step(t, 'link 8 the plan again', () => {
    const plan = assertPlan(example, planJson(dir), dir);
    const waveIds = plan.waves.flatMap((w) => w.tasks.map((x) => x.id));
    for (const id of st.landed) assert.ok(!waveIds.includes(id), `${id} is in no TODO wave`);
    const rows = taskRows(dir);
    const ready = Object.keys(rows).filter((id) => rows[id].Status !== 'DONE'
      && rows[id]['Depends on'].split(', ').every((d) => d === '—' || rows[d].Status === 'DONE'));
    const w = (n) => sorted(plan.waves.find((x) => x.wave === n).tasks.map((x) => x.id));
    assert.deepEqual(w(1), sorted(ready), 'wave 1 is every Task whose dependencies are done');
    REPLANNED[example].forEach((ids, i) => assert.deepEqual(w(i + 1), ids, `replanned wave ${i + 1}`));
    const spread = plan.waves.find((x) => SPREAD.every((id) => x.tasks.some((y) => y.id === id)));
    assert.ok(spread, `one wave holds ${SPREAD.join(', ')}`);
    const machines = sorted(spread.tasks.filter((x) => SPREAD.includes(x.id)).map((x) => x.machine));
    assert.deepEqual(machines, ['M1', 'M1', 'M2'], 'two on the CORE machine, one on M2');
    if (legacy) assert.deepEqual(owner(dir), ['owner=legacy', 'backlog_file=present', 'repair=none'], 'plan owner');
  });
}

test('new example walks the backlog chain end to end', (t) => walk('new', t));

test('legacy example walks the backlog chain end to end', (t) => walk('legacy', t));

test('a broken link fails with the link name', async () => {
  const dir = project('new', {
    edit: (d) => write(d, '.agents/backlog.md', read(d, '.agents/backlog.md').replace('- non-goal (PRD §4: Loyalty points)\n', '')),
  });
  assert.ok(!read(dir, '.agents/backlog.md').includes('Loyalty points'), 'the break is planted');
  const stub = { test: async (name, fn) => fn() };
  await assert.rejects(walk('new', stub, { dir, until: 2 }), (err) => {
    assert.ok(err.message.startsWith('link 2 discovery and architecture reach the backlog: '), err.message);
    assert.ok(err.message.includes('Loyalty points'), err.message);
    return true;
  });
});
