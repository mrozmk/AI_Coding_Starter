import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { DEFAULTS, buildPlan, renderPlan, simulate } from './delivery-plan.mjs';
import { epicFileName, NO_CORE_WARNING, parseBacklog, backlogFingerprint, readBacklogFiles } from './backlog-check.mjs';

const SCRIPT = fileURLToPath(import.meta.url).replace(/\.test\.mjs$/, '.mjs');
const CHECKER = path.join(path.dirname(SCRIPT), 'backlog-check.mjs');

// ---------------------------------------------------------------------------------------------
// Fixtures — a neutral "Shop" backlog built from a compact Task list; every case writes its own.
// Optimal velocity 96 → 9.6 pts per team per day; pessimistic 64 → 6.4.
// ---------------------------------------------------------------------------------------------

const SIZE = { 4: 'M', 8: 'H', 16: 'XH' };
const TASK_HEADER = `| ID | Epic | Task | Type | Size | Pts | Depends on | Relates | Chain | Scope | Node | Traces | Status | Jira | Ref |
|----|------|------|------|------|-----|------------|---------|-------|-------|------|--------|--------|------|-----|`;
const OUTSIDE_HEADER = `| ID | Owner | Item | Needed by | Starts after | Traces | Notes |
|----|-------|------|-----------|--------------|--------|-------|`;

const T = (id, scope, pts, deps = [], extra = {}) => ({ id, scope, pts, deps, ...extra });

function backlogMd(tasks, { outside = [] } = {}) {
  const epics = [...new Set(tasks.map((t) => t.id.split('-')[0]))];
  const epicRows = epics.map((e) => {
    const pts = tasks.filter((t) => t.id.startsWith(`${e}-`)).reduce((a, t) => a + t.pts, 0);
    return `| ${e} | Epic ${e} | outcome ${e} | assumption | ${pts} | — | — |`;
  });
  const rows = tasks.map((t) => `| ${t.id} | ${t.id.split('-')[0]} | ${t.title ?? `Task ${t.id}`}${t.withdrawn ? ' (withdrawn)' : ''} | ${t.type ?? 'story'} | ${SIZE[t.pts]} | ${t.pts} | ${t.deps.join(', ') || '—'} | — | ${t.chain ?? '—'} | ${t.scope} | ${t.node ?? '—'} | ${(t.traces ?? []).join(', ') || '—'} | ${t.status ?? 'TODO'} | ${t.jira ?? '—'} | — |`);
  return `# Shop — Backlog (Epics + Tasks)
**Date:** 2026-10-10 · **Sizes:** M=4 · H=8 · XH=16 points · **Detail:** full

## Epic map
| Epic | Title | Outcome | Key assumption | Pts | Depends on | Jira |
|------|-------|---------|----------------|-----|------------|------|
${epicRows.join('\n')}

## Task table
${TASK_HEADER}
${rows.join('\n')}

## Story map
<!-- storymap:begin -->
<!-- storymap:end -->

## Outside the dev backlog
${OUTSIDE_HEADER}
${outside.join('\n')}

## External blockers
- none
`;
}

const DISCOVERY = `# Discovery — Shop

## Flows

### FL-1 — Place order

**Critical:** yes

- **FL-1.A1** — Sign in
- **FL-1.A2** — Place order
`;

/**
 * One Epic file per Epic of the Task table: per live Task its heading, a Summary and one criterion;
 * `touches` (keyed by Task id) adds a `**Touches:**` line under that Task's Summary.
 */
function epicFilesFor(md, { touches = {} } = {}) {
  const parsed = parseBacklog(md);
  return parsed.epics.map((e) => {
    const blocks = parsed.tasks.filter((t) => t.epic === e.id && !t.withdrawn)
      .map((t) => `## ${t.id} — ${t.title}\n**Summary:** ${t.title} for the shop.\n${Object.hasOwn(touches, t.id) ? `**Touches:** ${touches[t.id]}\n` : ''}### Acceptance criteria\n- **${t.id}.AC1** — Given a shop, when ${t.id} is used, then it works.\n`);
    return { name: epicFileName(e.id, e.title), text: `# ${e.id} — ${e.title}\n\n${blocks.join('\n')}` };
  });
}

/** A project with `backlog` and its Epic files (default: derived from the backlog's Task table). */
function project({ backlog, epicFiles = epicFilesFor(backlog), discovery = null, profile = null, architecture = null } = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'delivery-plan-'));
  fs.mkdirSync(path.join(dir, '.agents'));
  fs.mkdirSync(path.join(dir, 'docs'));
  fs.mkdirSync(path.join(dir, '.claude'));
  fs.writeFileSync(path.join(dir, '.agents', 'backlog.md'), backlog);
  if (epicFiles.length) fs.mkdirSync(path.join(dir, '.agents', 'backlog'));
  for (const f of epicFiles) fs.writeFileSync(path.join(dir, '.agents', 'backlog', f.name), f.text);
  if (discovery !== null) fs.writeFileSync(path.join(dir, 'docs', 'discovery.md'), discovery);
  if (architecture !== null) fs.writeFileSync(path.join(dir, 'docs', 'architecture.md'), architecture);
  if (profile !== null) fs.writeFileSync(path.join(dir, '.claude', 'project-profile.json'), typeof profile === 'string' ? profile : JSON.stringify(profile));
  return dir;
}

function run(dir, ...flags) {
  const r = spawnSync(process.execPath, [SCRIPT, '--root', dir, ...flags], { encoding: 'utf8' });
  return { code: r.status, out: r.stdout + r.stderr, stdout: r.stdout, stderr: r.stderr };
}

const profileOf = (machines, extra = {}) => ({ schema: 1, delivery: { machines, ...extra } });
const profilePath = (dir) => path.join(dir, '.claude', 'project-profile.json');

/** A directory holding only `.claude/project-profile.json` (or nothing) — no backlog. */
function bareDir(profileText = null) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'delivery-profile-'));
  if (profileText !== null) {
    fs.mkdirSync(path.join(dir, '.claude'));
    fs.writeFileSync(profilePath(dir), typeof profileText === 'string' ? profileText : JSON.stringify(profileText));
  }
  return dir;
}

/** An answers file for `--set-profile`, outside the project root. */
function answersFile(answers) {
  const file = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'delivery-answers-')), 'answers.json');
  fs.writeFileSync(file, JSON.stringify(answers));
  return file;
}

/** Every path under `dir`, sorted — a "nothing written" check. */
const listing = (dir) => fs.readdirSync(dir, { recursive: true }).map(String).sort();

/** A project from a compact Task list; a Task's `touches` becomes its Epic-file line (the table has no Touches column). */
const planDir = (tasks, opts = {}) => {
  const touches = Object.fromEntries(tasks.filter((t) => t.touches).map((t) => [t.id, t.touches]));
  const md = backlogMd(tasks, opts);
  return project({ backlog: md, epicFiles: epicFilesFor(md, { touches }), ...opts });
};

const planOf = (tasks, { flags = [], ...opts } = {}) => {
  const dir = planDir(tasks, opts);
  const r = run(dir, '--json', ...flags);
  assert.equal(r.code, 0, r.out);
  return JSON.parse(r.stdout);
};

const close = (actual, expected, msg) => assert.ok(Math.abs(actual - expected) < 0.01, `${msg ?? ''} expected ${expected}, got ${actual}`);
const entry = (plan, id) => plan.schedule.find((s) => s.id === id);
const planFile = (dir) => path.join(dir, '.agents', 'backlog', 'delivery-plan.md');

// ---------------------------------------------------------------------------------------------
// 1. One machine, three teams
// ---------------------------------------------------------------------------------------------

test('one machine: CORE 0.83 d, MUST done 1.67 d (two Tasks run side by side on two teams); pessimistic × 1.5', () => {
  const p = planOf([T('E1-1', 'CORE', 8), T('E1-2', 'MUST', 8, ['E1-1']), T('E1-3', 'MUST', 8, ['E1-1'])], { flags: ['--machines', '3'] });
  assert.deepEqual(p.config.machines.map((m) => [m.id, m.teams]), [['M1', 3]]);
  close(p.summary.optimal.core.days, 0.833);
  close(p.summary.optimal.development.days, 1.667);
  close(p.summary.optimal.total.days, 1.667);
  close(p.summary.pessimistic.core.days, 1.25);
  close(p.summary.pessimistic.development.days, 2.5);
  close(p.summary.pessimistic.total.days, 2.5);
  // E1-2 and E1-3 run side by side at 9.6 pts/day each — every team is a full-rate slot.
  close(entry(p, 'E1-2').optimal.start, 0.833);
  close(entry(p, 'E1-3').optimal.start, 0.833);
  close(entry(p, 'E1-2').optimal.end, 1.667);
  assert.equal(p.summary.coreCompare, null);
  assert.equal(p.summary.optimal.join, null);
});

// ---------------------------------------------------------------------------------------------
// 2. Teams, the CORE machine and the one-or-two comparison
// ---------------------------------------------------------------------------------------------

test('teams: throughput adds per team — two independent 8-pt MUST Tasks on two teams end together', () => {
  const p = planOf([T('E1-1', 'CORE', 8), T('E2-1', 'MUST', 8, ['E1-1'], { node: 'a' }), T('E2-2', 'MUST', 8, ['E1-1'], { node: 'b' })], { flags: ['--machines', '2'] });
  close(entry(p, 'E2-1').optimal.end, 1.667);
  close(entry(p, 'E2-2').optimal.end, 1.667);
  close(p.summary.optimal.development.days, 1.667);
});

test('core machine: CORE runs on the designated machine only; core: true on M2 moves it', () => {
  const tasks = [T('E1-1', 'CORE', 8), T('E1-2', 'CORE', 8),
    ...['n1', 'n2', 'n3', 'n4'].map((node, i) => T(`E2-${i + 1}`, 'MUST', 4, ['E1-1', 'E1-2'], { node }))];
  const a = planOf(tasks, { profile: profileOf([{ id: 'M1', teams: 2 }, { id: 'M2', teams: 2 }]) });
  for (const s of a.schedule.filter((x) => x.scope === 'CORE')) assert.equal(s.machine, 'M1', s.id);
  assert.deepEqual([...new Set(a.schedule.filter((x) => x.scope === 'MUST').map((s) => s.machine))].sort(), ['M1', 'M2']);
  const b = planOf(tasks, { profile: profileOf([{ id: 'M1', teams: 2 }, { id: 'M2', teams: 2, core: true }]) });
  for (const s of b.schedule.filter((x) => x.scope === 'CORE')) assert.equal(s.machine, 'M2', s.id);
});

test('compare-core: one vs two machines with the 0.8 rule, schedule unchanged; null without the flag', () => {
  const tasks = [...['a', 'b', 'c', 'd'].map((node, i) => T(`E1-${i + 1}`, 'CORE', 8, [], { node })), T('E2-1', 'MUST', 4, ['E1-1', 'E1-2', 'E1-3', 'E1-4'])];
  const profile = profileOf([{ id: 'M1', teams: 2 }, { id: 'M2', teams: 2 }]);
  const plain = planOf(tasks, { profile });
  assert.equal(plain.summary.coreCompare, null);
  const cmp = planOf(tasks, { profile, flags: ['--compare-core'] });
  close(cmp.summary.coreCompare.one.optimal.days, 1.667);
  close(cmp.summary.coreCompare.two.optimal.days, 0.833);
  assert.equal(cmp.summary.coreCompare.recommendation, 'two');
  assert.deepEqual(cmp.schedule, plain.schedule);

  const single = planOf(tasks, { flags: ['--machines', '2', '--compare-core'] });
  assert.equal(single.summary.coreCompare.two, null);
  assert.match(single.summary.coreCompare.reason, /only one machine/);

  const noCore = planOf([T('E1-1', 'MUST', 8), T('E1-2', 'MUST', 4)], { flags: ['--machines', '2,2', '--compare-core'] });
  assert.equal(noCore.summary.coreCompare.recommendation, 'one');
  assert.match(noCore.summary.coreCompare.reason, /no CORE Task left/);

  const flags = ['--machines', '1,1', '--compare-core'];
  const longer = planOf([T('E1-1', 'CORE', 16, [], { node: 'a' }), T('E1-2', 'CORE', 16, ['E1-1'], { node: 'a' }), T('E1-3', 'CORE', 4, [], { node: 'b' })], { flags });
  assert.equal(longer.summary.coreCompare.one.units, 36);
  assert.equal(longer.summary.coreCompare.two.units, 32);
  assert.equal(longer.summary.coreCompare.recommendation, 'one');
  const edge = planOf([T('E1-1', 'CORE', 8, [], { node: 'a' }), T('E1-2', 'CORE', 8, ['E1-1'], { node: 'a' }), T('E1-3', 'CORE', 4, [], { node: 'b' })], { flags });
  assert.equal(edge.summary.coreCompare.one.units, 20);
  assert.equal(edge.summary.coreCompare.two.units, 16);
  assert.equal(edge.summary.coreCompare.recommendation, 'two');
});

test('node rule: two ready Tasks on one Node never run together — the second waits, the hold is warned', () => {
  const flags = ['--machines', '2'];
  const p = planOf([T('E1-1', 'CORE', 8), T('E2-1', 'MUST', 8, ['E1-1'], { node: 'orders' }), T('E2-2', 'MUST', 8, ['E1-1'], { node: 'orders' })], { flags });
  assert.ok(entry(p, 'E2-2').start >= entry(p, 'E2-1').end - 1e-9, JSON.stringify(p.schedule));
  assert.equal(entry(p, 'E2-2').start, 16);
  close(p.summary.optimal.development.days, 2.5);
  assert.ok(p.warnings.includes('Node orders: E2-2 waits for E2-1 (same Node) while a team slot is free — split the Node or add a dependency'), p.warnings.join('\n'));
  assert.deepEqual(p.phases[1].holds, [{ node: 'orders', id: 'E2-2', behind: 'E2-1' }]);

  // Work under way holds its Node first, even against the longer chain.
  const wip = planOf([T('E1-1', 'MUST', 16, [], { node: 'orders' }), T('E1-2', 'MUST', 4, [], { node: 'orders', status: 'WIP' })], { flags });
  assert.equal(entry(wip, 'E1-2').start, 0);
  assert.equal(entry(wip, 'E1-1').start, 4);
  assert.deepEqual(wip.phases[1].holds, [{ node: 'orders', id: 'E1-1', behind: 'E1-2' }]);

  // A WIP MUST Task on the Node of an open CORE Task: reported, not scheduled around.
  const across = planOf([T('E1-1', 'CORE', 8, [], { node: 'orders' }), T('E2-1', 'MUST', 4, [], { node: 'orders', status: 'WIP' })], { flags });
  assert.deepEqual(across.phases[0].holds, [{ node: 'orders', id: 'E1-1', behind: 'E2-1' }]);
  assert.ok(across.warnings.includes('Node orders: CORE Task E1-1 shares its Node with E2-1, which is WIP in MUST — finish or pause E2-1 before E1-1 starts'), across.warnings.join('\n'));
  assert.deepEqual([entry(across, 'E1-1').start, entry(across, 'E1-1').end, entry(across, 'E2-1').start, entry(across, 'E2-1').end], [0, 8, 8, 12]);
});

test('confirmed only: row computed without the what-if machine; unavailable while CORE work sits on an unconfirmed CORE machine; no confirmed machine warns', () => {
  const must = ['n1', 'n2', 'n3', 'n4'].map((node, i) => T(`E2-${i + 1}`, 'MUST', 8, ['E1-1'], { node }));
  const a = planOf([T('E1-1', 'CORE', 8), ...must], { profile: profileOf([{ id: 'M1', teams: 2, confirmed: '2026-12-01' }, { id: 'M2', teams: 2 }]) });
  close(a.summary.optimal.development.days, 1.667);
  assert.deepEqual(a.summary.confirmedOnly.machines, ['M1']);
  assert.equal(a.summary.confirmedOnly.reason, null);
  close(a.summary.confirmedOnly.optimal.development.days, 2.5);

  const coreUnconfirmed = profileOf([{ id: 'M1', teams: 2 }, { id: 'M2', teams: 2, confirmed: '2026-12-01' }]);
  const b = planOf([T('E1-1', 'CORE', 8), ...must], { profile: coreUnconfirmed });
  assert.equal(b.summary.confirmedOnly.reason, 'CORE machine M1 is not confirmed');
  assert.equal(b.summary.confirmedOnly.optimal, null);
  assert.equal(b.summary.confirmedOnly.pessimistic, null);
  const bDone = planOf([T('E1-1', 'CORE', 8, [], { status: 'DONE' }), ...must], { profile: coreUnconfirmed });
  assert.equal(bDone.summary.confirmedOnly.reason, null);
  assert.deepEqual(bDone.summary.confirmedOnly.machines, ['M2']);
  close(bDone.summary.confirmedOnly.optimal.development.days, 1.667);

  const c = planOf([T('E1-1', 'CORE', 8), ...must]);
  assert.equal(c.summary.confirmedOnly.reason, 'no machine is confirmed');
  assert.ok(c.warnings.some((w) => w.startsWith("no machine's team limit is confirmed")), c.warnings.join('\n'));

  const d = planOf([T('E1-1', 'CORE', 8), ...must], { profile: profileOf([{ id: 'M1', teams: 2, confirmed: '2026-12-01' }, { id: 'M2', teams: 2, confirmed: '2026-12-02' }]) });
  assert.equal(d.summary.confirmedOnly, null);
});

// ---------------------------------------------------------------------------------------------
// 5. Invariants on a ~12-Task fixture
// ---------------------------------------------------------------------------------------------

const TWELVE = [
  T('E1-1', 'CORE', 8, [], { node: 'platform' }),
  T('E1-2', 'CORE', 4, ['E1-1'], { node: 'auth' }),
  T('E1-3', 'CORE', 8, [], { node: 'catalog', status: 'DONE' }),
  T('E2-1', 'MUST', 8, ['E1-2'], { node: 'auth' }),
  T('E2-2', 'MUST', 16, ['E1-1'], { node: 'orders' }),
  T('E2-3', 'MUST', 4, ['E2-2'], { node: 'orders' }),
  T('E2-4', 'MUST', 8, ['E1-3'], { node: 'catalog' }),
  T('E2-5', 'MUST', 4, ['E2-1', 'E2-4']),
  T('E2-6', 'MUST', 8, ['E1-1'], { withdrawn: true }),
  T('E3-1', 'MUST', 8, ['E2-3'], { node: 'reporting' }),
  T('E3-2', 'MUST', 4, ['E2-6']),
  T('E3-3', 'MUST', 16, [], { node: 'reporting' }),
];

test('invariants: dependencies, strict phases, determinism, DONE and withdrawn Tasks, pessimistic = optimal × 1.5', () => {
  const dir = project({ backlog: backlogMd(TWELVE) });
  const r1 = run(dir, '--json', '--machines', '2,2');
  const r2 = run(dir, '--json', '--machines', '2,2');
  assert.equal(r1.code, 0, r1.out);
  assert.equal(r1.stdout, r2.stdout, 'two runs give identical JSON');
  const p = JSON.parse(r1.stdout);
  const ids = p.schedule.map((s) => s.id);
  assert.ok(!ids.includes('E1-3'), 'a DONE Task is not scheduled');
  assert.ok(!ids.includes('E2-6'), 'a withdrawn Task is not scheduled');
  assert.equal(ids.length, 10);
  const byId = new Map(p.schedule.map((s) => [s.id, s]));
  for (const t of TWELVE) {
    const s = byId.get(t.id);
    if (!s) continue;
    for (const d of t.deps) if (byId.has(d)) assert.ok(s.start >= byId.get(d).end - 1e-6, `${t.id} starts before ${d} ends`);
  }
  const coreEnd = p.summary.units.core;
  for (const s of p.schedule.filter((x) => x.scope !== 'CORE')) assert.ok(s.start >= coreEnd - 1e-6, `${s.id} starts before CORE ends`);
  // E2-4 depends only on the DONE E1-3: ready at the join.
  close(byId.get('E2-4').start, coreEnd);
  // E3-2 depends only on the withdrawn E2-6: it starts exactly as it would with no dependency.
  const free = TWELVE.map((t) => (t.id === 'E3-2' ? { ...t, deps: [] } : t));
  const q = JSON.parse(run(project({ backlog: backlogMd(free) }), '--json', '--machines', '2,2').stdout);
  for (const s of p.schedule) {
    assert.match(s.machine, /^M[12]$/, s.id);
    assert.ok([1, 2].includes(s.team), s.id);
    assert.ok(!('person' in s) && !('session' in s), s.id);
  }
  close(byId.get('E3-2').start, q.schedule.find((s) => s.id === 'E3-2').start);
  for (const s of p.schedule) {
    close(s.pessimistic.start, s.optimal.start * 1.5, `${s.id} start`);
    close(s.pessimistic.end, s.optimal.end * 1.5, `${s.id} end`);
  }
  for (const k of ['core', 'development', 'total']) close(p.summary.pessimistic[k].days, p.summary.optimal[k].days * 1.5, k);
});

// ---------------------------------------------------------------------------------------------
// 6. Node avoidance
// ---------------------------------------------------------------------------------------------

test('node avoidance: two sessions take different Nodes first', () => {
  const flags = ['--machines', '2'];
  const a = planOf([T('E1-1', 'MUST', 8, [], { node: 'orders' }), T('E1-2', 'MUST', 8, [], { node: 'orders' }), T('E1-3', 'MUST', 16, [], { node: 'auth' })], { flags });
  // E1-3 outlasts E1-1, so E1-2 starts only after E1-1 ends — the Nodes never meet.
  assert.equal(entry(a, 'E1-1').start, 0);
  assert.equal(entry(a, 'E1-3').start, 0);
  close(entry(a, 'E1-2').start, entry(a, 'E1-1').end);
  assert.deepEqual(a.phases.flatMap((x) => x.holds), []);
});

test('node avoidance: Tasks with Node — never collide and are never listed as holds', () => {
  const c = planOf([
    T('E1-1', 'MUST', 4, [], { traces: ['FL-1.A1'] }),
    T('E1-2', 'MUST', 4, [], { traces: ['FL-1.A2'] }),
    T('E1-3', 'MUST', 16, [], { node: 'orders' }),
  ], { flags: ['--machines', '2'], discovery: DISCOVERY });
  assert.ok(entry(c, 'E1-1').critical && entry(c, 'E1-2').critical);
  assert.equal(entry(c, 'E1-1').start, 0);
  assert.equal(entry(c, 'E1-2').start, 0);
  assert.ok(entry(c, 'E1-3').start > 0, 'the lower-priority Task waits');
  assert.deepEqual(c.phases.flatMap((x) => x.holds), []);
});

// ---------------------------------------------------------------------------------------------
// 7. Gate
// ---------------------------------------------------------------------------------------------

const PRE_SCOPE = `# Shop — Backlog (Epics + Tasks)

## Epic map
| Epic | Title | Outcome | Key assumption | Pts | Depends on | Jira |
|------|-------|---------|----------------|-----|------------|------|
| E1 | Foundation | skeleton | monolith | 8 | — | — |

## Task table
| ID | Epic | Task | Type | Size | Pts | Depends on | Wave | Slice | Node | Traces | Status | Jira | Ref |
|----|------|------|------|------|-----|------------|------|-------|------|--------|--------|------|-----|
| E1-1 | E1 | Project scaffold | tech | H | 8 | — | 0 | WS | — | — | TODO | — | — |
`;

const LEGACY = `# Old — Backlog
## Work packages — pipeline inputs
| Package | Task scope | Depends on | Entry | Status |
|---|---|---|---|---|
| MVP | E0-1 | — | /brainstorm | TODO |
`;

// Criteria still in a `## Acceptance criteria` section of backlog.md: the pre-detail shape.
const PRE_DETAIL = backlogMd([T('E1-1', 'CORE', 8)]).replace('## Story map', '## Acceptance criteria\n### E1-1 — Task E1-1\n- **E1-1.AC1** — Given a shop, when E1-1 is used, then it works.\n\n## Story map');

test('gate: checker error, pre-Scope, pre-detail and legacy backlogs exit 1 with nothing written and no schedule', () => {
  const broken = backlogMd([T('E1-1', 'CORE', 8), T('E1-2', 'MUST', 8, ['E9-9'])]);
  const cases = [['checker error', broken, /unknown dependency E9-9/], ['pre-Scope', PRE_SCOPE, /pre-Scope backlog/],
    ['pre-detail', PRE_DETAIL, /acceptance criteria still in \.agents\/backlog\.md — run: node \.claude\/lib\/backlog-migrate\.mjs --write/], ['legacy', LEGACY, /legacy WP backlog/]];
  for (const [label, backlog, re] of cases) {
    for (const flags of [['--write'], ['--json', '--write']]) {
      const dir = project({ backlog, epicFiles: [] });
      const r = run(dir, ...flags);
      assert.equal(r.code, 1, `${label} ${flags}: ${r.out}`);
      assert.match(r.out, re, label);
      assert.ok(!fs.existsSync(planFile(dir)), `${label}: nothing written`);
      assert.ok(!fs.existsSync(path.join(dir, '.agents', 'backlog')), `${label}: no directory`);
      assert.doesNotMatch(r.out, /## Task schedule|"schedule"/, label);
    }
  }
  const json = JSON.parse(run(project({ backlog: PRE_DETAIL, epicFiles: [] }), '--json').stdout);
  assert.equal(json.preDetail, true);
  assert.equal(json.errors.length, 1);
  // A Detail: full backlog whose Epic files are missing names the missing criteria.
  const bare = run(project({ backlog: backlogMd([T('E1-1', 'CORE', 8)]), epicFiles: [] }));
  assert.equal(bare.code, 1, bare.out);
  assert.match(bare.out, /Task E1-1: no acceptance criterion/);
  const plain = run(project({ backlog: broken }));
  assert.match(plain.out, /^delivery-plan: the backlog has errors — fix them first:/);
});

test('gate: an invalid config value or profile exits 2', () => {
  const backlog = backlogMd([T('E1-1', 'CORE', 8)]);
  const teams = run(project({ backlog, profile: profileOf([{ id: 'M1', teams: 13 }]) }));
  assert.equal(teams.code, 2, teams.out);
  assert.match(teams.out, /delivery\.machines\[0\]\.teams/);
  const machines = run(project({ backlog }), '--machines', '0');
  assert.equal(machines.code, 2, machines.out);
  const mode = run(project({ backlog }), '--mode', 'crowd');
  assert.equal(mode.code, 2);
  assert.match(mode.out, /--machines/);
  const negative = run(project({ backlog, profile: { schema: 1, delivery: { velocity: { optimal: -1 } } } }));
  assert.equal(negative.code, 2, negative.out);
  assert.match(negative.out, /delivery\.velocity\.optimal/);
  const notJson = run(project({ backlog, profile: '{ not json' }));
  assert.equal(notJson.code, 2);
  assert.match(notJson.out, /not valid JSON/);
  assert.equal(run(project({ backlog }), '--bogus').code, 2);
  const swapped = run(project({ backlog, profile: { schema: 1, delivery: { velocity: { pessimistic: 120, optimal: 60 } } } }));
  assert.equal(swapped.code, 2, swapped.out);
  assert.match(swapped.out, /delivery\.velocity\.pessimistic.*must not exceed velocity\.optimal/);
});

// ---------------------------------------------------------------------------------------------
// Config, CLI and profile operations (machines and teams, #530)
// ---------------------------------------------------------------------------------------------

const ONE_CORE = [T('E1-1', 'CORE', 8)];

test('config: machines profile — neutral ids, teams 1–12, one core, role, confirmed date; refused values exit 2', () => {
  const backlog = backlogMd(ONE_CORE);
  const refused = [
    [[{ id: 'MacStudio', teams: 2 }], 'machine ids are neutral (M1, M2 …) — private names stay in user-profile.md'],
    [[{ id: 'M1', teams: 2 }, { id: 'M1', teams: 2 }], 'duplicate'],
    [[{ id: 'M1', teams: 0 }], 'delivery.machines[0].teams'],
    [[{ id: 'M1', teams: 13 }], 'delivery.machines[0].teams'],
    [[{ id: 'M1', teams: 2, core: true }, { id: 'M2', teams: 2, core: true }], 'at most one'],
    [[{ id: 'M1', teams: 2, role: 'boss' }], 'tech-lead or developer'],
    [[{ id: 'M1', teams: 2, confirmed: 'yesterday' }], 'false or a YYYY-MM-DD date'],
  ];
  for (const [machines, fragment] of refused) {
    const r = run(project({ backlog, profile: profileOf(machines) }), '--json');
    assert.equal(r.code, 2, `${JSON.stringify(machines)}: ${r.out}`);
    assert.ok(r.out.includes(fragment), `${JSON.stringify(machines)}: expected "${fragment}" in ${r.out}`);
  }
  const ok = run(project({ backlog, profile: profileOf([{ id: 'M1', teams: 2, confirmed: '2026-12-01' }, { id: 'M2', teams: 3 }]) }), '--json');
  assert.equal(ok.code, 0, ok.out);
  assert.deepEqual(JSON.parse(ok.stdout).config.machines, [
    { id: 'M1', role: 'tech-lead', teams: 2, core: true, confirmed: '2026-12-01' },
    { id: 'M2', role: 'developer', teams: 3, core: false, confirmed: false },
  ]);
  // No machine says core: true — the first one builds CORE, an explicit core: false on it included.
  const noCore = run(project({ backlog, profile: profileOf([{ id: 'M1', teams: 2, core: false }, { id: 'M2', teams: 2, core: false }]) }), '--json');
  assert.equal(noCore.code, 0, noCore.out);
  assert.deepEqual(JSON.parse(noCore.stdout).config.machines.map((m) => [m.id, m.core, m.role]), [['M1', true, 'tech-lead'], ['M2', false, 'developer']]);
});

test('config: legacy team and solo profiles plan as machines with the legacy warning; a mixed block exits 2', () => {
  const backlog = backlogMd(ONE_CORE);
  const team = run(project({ backlog, profile: { schema: 1, delivery: { mode: 'team', team: { developers: 2, developer_sessions: 3, tl_core_sessions: 3, tl_scale_share: 0.5 } } } }), '--json');
  assert.equal(team.code, 0, team.out);
  const p = JSON.parse(team.stdout);
  assert.deepEqual(p.config.machines, [
    { id: 'M1', role: 'tech-lead', teams: 3, core: true, confirmed: false },
    { id: 'M2', role: 'developer', teams: 3, core: false, confirmed: false },
    { id: 'M3', role: 'developer', teams: 3, core: false, confirmed: false },
  ]);
  const legacy = p.warnings.find((w) => w.startsWith('legacy delivery profile (people and sessions) read as 3 machines'));
  assert.ok(legacy, p.warnings.join('\n'));
  assert.match(legacy, /tl_scale_share/);

  const solo = JSON.parse(run(project({ backlog, profile: { schema: 1, delivery: { mode: 'solo', solo: { sessions: 2 } } } }), '--json').stdout);
  assert.deepEqual(solo.config.machines, [{ id: 'M1', role: 'tech-lead', teams: 2, core: true, confirmed: false }]);

  const mixed = run(project({ backlog, profile: { schema: 1, delivery: { mode: 'team', machines: [{ id: 'M1', teams: 2 }] } } }));
  assert.equal(mixed.code, 2, mixed.out);
  assert.match(mixed.out, /both the legacy keys/);
  const zero = run(project({ backlog, profile: { schema: 1, delivery: { mode: 'team', team: { developers: 0 } } } }));
  assert.equal(zero.code, 2, zero.out);

  const crowd = { schema: 1, delivery: { mode: 'crowd' } };
  const plan = run(project({ backlog, profile: crowd }));
  assert.equal(plan.code, 2, plan.out);
  assert.match(plan.out, /delivery\.mode/);
  const printed = run(bareDir(crowd), '--print-profile');
  assert.equal(printed.code, 2, printed.out);
  assert.match(printed.out, /delivery\.mode/);
  const dir = bareDir(crowd);
  const before = fs.readFileSync(profilePath(dir), 'utf8');
  const set = run(dir, '--set-profile', answersFile({ machines: [{ id: 'M1', teams: 3 }], today: '2026-12-08' }));
  assert.equal(set.code, 2, set.out);
  assert.match(set.out, /delivery\.mode/);
  assert.equal(fs.readFileSync(profilePath(dir), 'utf8'), before);
});

test('config: velocity basis — assumption label by default, calibrated needs calibrated_from', () => {
  const backlog = backlogMd(ONE_CORE);
  const plain = JSON.parse(run(project({ backlog }), '--json').stdout);
  assert.deepEqual(plain.config.velocity, { pessimistic: 64, optimal: 96, sprint_days: 10, basis: 'assumption' });
  const machines = [{ id: 'M1', teams: 3 }];
  const noNote = run(project({ backlog, profile: profileOf(machines, { velocity: { basis: 'calibrated' } }) }));
  assert.equal(noNote.code, 2, noNote.out);
  const strayNote = run(project({ backlog, profile: profileOf(machines, { velocity: { basis: 'assumption', calibrated_from: 'batches 1-3' } }) }));
  assert.equal(strayNote.code, 2, strayNote.out);
  const calibrated = run(project({ backlog, profile: profileOf(machines, { velocity: { basis: 'calibrated', calibrated_from: 'batches 1-3' } }) }), '--json');
  assert.equal(calibrated.code, 0, calibrated.out);
});

test('cli: retired flags exit 2 naming --machines / --compare-core; --machines 3,2 plans two what-if machines', () => {
  const dir = project({ backlog: backlogMd(ONE_CORE) });
  for (const flags of [['--mode', 'team'], ['--developers', '2'], ['--sessions', '2'], ['--tl-share', '1']]) {
    const r = run(dir, ...flags);
    assert.equal(r.code, 2, `${flags}: ${r.out}`);
    assert.ok(r.out.includes('--machines'), `${flags}: ${r.out}`);
  }
  const core = run(dir, '--core-developers', '1');
  assert.equal(core.code, 2, core.out);
  assert.ok(core.out.includes('--compare-core'), core.out);
  const two = run(dir, '--machines', '3,2', '--json');
  assert.equal(two.code, 0, two.out);
  const { machines } = JSON.parse(two.stdout).config;
  assert.deepEqual(machines.map((m) => [m.id, m.teams, m.confirmed]), [['M1', 3, false], ['M2', 2, false]]);
  assert.equal(run(dir, '--machines', '0').code, 2);
  assert.equal(run(dir, '--machines', 'x').code, 2);
});

const LEGACY_TEAM = { schema: 1, delivery: { mode: 'team', team: { developers: 2, developer_sessions: 3, tl_core_sessions: 3, tl_scale_share: 0.5 } } };

test('print-profile: converts a legacy block with no backlog present and writes nothing', () => {
  const dir = bareDir(LEGACY_TEAM);
  const before = fs.readFileSync(profilePath(dir), 'utf8');
  const files = listing(dir);
  const r = run(dir, '--print-profile');
  assert.equal(r.code, 0, r.out);
  const block = JSON.parse(r.stdout);
  assert.equal(block.machines.length, 3);
  for (const k of ['mode', 'team', 'solo']) assert.ok(!(k in block), `no ${k} key`);
  assert.match(r.stderr, /legacy delivery block \(people and sessions\) converted/);
  assert.equal(fs.readFileSync(profilePath(dir), 'utf8'), before);
  assert.deepEqual(listing(dir), files);

  const same = run(bareDir({ schema: 1, delivery: block }), '--print-profile');
  assert.equal(same.code, 0, same.out);
  assert.deepEqual(JSON.parse(same.stdout), block);
  assert.doesNotMatch(same.stderr, /legacy/);
});

// A hand-formatted profile: --set-profile must change the `delivery` member's text only.
const BASE = '{\n  "schema": 1,\n  "teams": { "own_repos": ["acme/one"] },\n  "workflow": {\n    "trunk": "main",\n    "protected": ["main"]\n  }';
const PRE = `${BASE},\n  "delivery": `;
const POST = ',\n  "upkeep": { "refresh_brief": true }\n}\n';
const STORED = {
  velocity: { pessimistic: 50, optimal: 70, sprint_days: 10, basis: 'assumption' },
  machines: [
    { id: 'M1', role: 'tech-lead', teams: 2, core: true, confirmed: '2026-11-01' },
    { id: 'M2', role: 'developer', teams: 2, core: false, confirmed: '2026-11-02' },
    { id: 'M3', role: 'developer', teams: 1, core: false, confirmed: '2026-11-03' },
    { id: 'M4', role: 'developer', teams: 3, core: false, confirmed: false },
  ],
};

test('set-profile: keeps a confirmation only for an unchanged machine, dates the confirmed one, leaves other blocks and refuses a private id', () => {
  const text = PRE + JSON.stringify(STORED, null, 2).replace(/\n/g, '\n  ') + POST;
  const dir = bareDir(text);
  const answers = { machines: [{ id: 'M1', teams: 2, core: true }, { id: 'M2', teams: 6 }, { id: 'M3', teams: 1 }, { id: 'M4', teams: 6 }], confirm: 'M4', today: '2026-12-08' };
  const r = run(dir, '--set-profile', answersFile(answers));
  assert.equal(r.code, 0, r.out);
  const written = fs.readFileSync(profilePath(dir), 'utf8');
  assert.ok(written.startsWith(PRE), written);
  assert.ok(written.endsWith(POST), written);
  const d = JSON.parse(written).delivery;
  assert.deepEqual(d.machines.map((m) => [m.id, m.teams, m.confirmed]), [['M1', 2, '2026-11-01'], ['M2', 6, false], ['M3', 1, '2026-11-03'], ['M4', 6, '2026-12-08']]);
  assert.equal(d.velocity.pessimistic, 50);
  assert.equal(d.velocity.optimal, 70);

  const privateId = run(dir, '--set-profile', answersFile({ ...answers, machines: [{ id: 'MacStudio', teams: 2 }], confirm: undefined }));
  assert.equal(privateId.code, 2, privateId.out);
  assert.equal(fs.readFileSync(profilePath(dir), 'utf8'), written);

  const bare = bareDir(`${BASE}\n}\n`);
  const inserted = run(bare, '--set-profile', answersFile({ machines: [{ id: 'M1', teams: 3 }], today: '2026-12-08' }));
  assert.equal(inserted.code, 0, inserted.out);
  const withMember = fs.readFileSync(profilePath(bare), 'utf8');
  assert.ok(withMember.startsWith(`${BASE},\n  "delivery": `), withMember);
  assert.ok(withMember.endsWith('\n}\n'), withMember);
  assert.deepEqual(JSON.parse(withMember).delivery.machines, [{ id: 'M1', role: 'tech-lead', teams: 3, core: true, confirmed: false }]);

  const none = bareDir();
  const created = run(none, '--set-profile', answersFile({ machines: [{ id: 'M1', teams: 3 }], today: '2026-12-08' }));
  assert.equal(created.code, 0, created.out);
  const fresh = JSON.parse(fs.readFileSync(profilePath(none), 'utf8'));
  assert.equal(fresh.schema, 1);
  assert.equal(fresh.delivery.machines.length, 1);

  const missing = run(none, '--set-profile', path.join(none, 'no-such-answers.json'));
  assert.equal(missing.code, 2, missing.out);
  assert.ok(missing.stderr.startsWith('delivery-plan: cannot read'), missing.stderr);
});

test('set-profile: velocity back to assumption drops the inherited calibration note; a note sent with assumption exits 2', () => {
  const stored = profileOf([{ id: 'M1', teams: 3 }], { velocity: { pessimistic: 64, optimal: 96, sprint_days: 10, basis: 'calibrated', calibrated_from: 'batches 1-3' } });
  const dir = bareDir(stored);
  const r = run(dir, '--set-profile', answersFile({ machines: [{ id: 'M1', teams: 3 }], velocity: { basis: 'assumption' }, today: '2026-12-08' }));
  assert.equal(r.code, 0, r.out);
  const v = JSON.parse(fs.readFileSync(profilePath(dir), 'utf8')).delivery.velocity;
  assert.equal(v.basis, 'assumption');
  assert.ok(!('calibrated_from' in v), JSON.stringify(v));
  const dir2 = bareDir(stored);
  const bad = run(dir2, '--set-profile', answersFile({ machines: [{ id: 'M1', teams: 3 }], velocity: { basis: 'assumption', calibrated_from: 'x' }, today: '2026-12-08' }));
  assert.equal(bad.code, 2, bad.out);
});

test('print-profile: a velocity-only delivery block is a legacy block and converts with its velocity', () => {
  const r = run(bareDir({ schema: 1, delivery: { velocity: { optimal: 80 } } }), '--print-profile');
  assert.equal(r.code, 0, r.out);
  const block = JSON.parse(r.stdout);
  assert.equal(block.velocity.optimal, 80);
  assert.equal(block.velocity.basis, 'assumption');
  assert.deepEqual(block.machines.map((m) => [m.id, m.teams, m.core]), [['M1', 3, true], ['M2', 3, false], ['M3', 3, false]]);
});

// ---------------------------------------------------------------------------------------------
// 8. Render
// ---------------------------------------------------------------------------------------------

const HEADINGS = ['# Delivery plan', '## Summary', '## Waves', '## Warnings', '## Needed from other teams', '## Sprints', '## Order per machine and team', '## Task schedule', '## Chains', '## Analysis'];

/** The plan file with every Ticket cell of the `## Waves` tables blanked (a ticket key may look like a year). */
function withoutTickets(md) {
  let inWaves = false;
  return md.split('\n').map((line) => {
    if (line.startsWith('## ')) inWaves = line === '## Waves';
    if (!inWaves || !line.startsWith('| ') || line.startsWith('| Merge ') || line.startsWith('|---')) return line;
    const cells = line.split('|');
    cells[3] = ' ';
    return cells.join('|');
  }).join('\n');
}

const RENDER_TASKS = [
  T('E1-1', 'CORE', 8, [], { node: 'platform' }),
  T('E2-1', 'MUST', 8, ['E1-1'], { node: 'orders', chain: 'order-flow' }),
  T('E2-2', 'MUST', 4, ['E2-1'], { node: 'orders', chain: 'order-flow' }),
  T('E2-3', 'MUST', 4, ['E1-1'], { jira: '#2026 (unverified)' }),
];
const HEADER = (label) => new RegExp(`^\\*\\*Backlog:\\*\\* sha256 [0-9a-f]{12} · \\*\\*Velocity:\\*\\* 64 \\/ 96 pts per team per sprint \\(10 working days\\) — ${label}$`, 'm');

test('render: --write creates the file with the headings in order, the analysis markers, no year and no currency', () => {
  const dir = project({ backlog: backlogMd(RENDER_TASKS, { outside: ['| X-1 | DevOps | Deployment pipeline | E1-1 | — | — | — |', '| X-2 | QA | Test data | E2-1 | — | — | — |'] }) });
  const flags = ['--machines', '3,2'];
  const r = run(dir, '--write', ...flags);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /wrote \.agents\/backlog\/delivery-plan\.md/);
  const md = fs.readFileSync(planFile(dir), 'utf8');
  let at = -1;
  for (const h of HEADINGS) {
    const i = md.split('\n').indexOf(h);
    assert.ok(i > at, `${h} missing or out of order`);
    at = i;
  }
  assert.match(md, /^> Generated by delivery-plan\.mjs — do not edit; rerun \/setup:delivery-plan\.$/m);
  assert.match(md, HEADER('assumption, not calibrated'));
  // The header cites the status-sensitive fingerprint of the whole set, not the review one.
  const { md: backlog, epicFiles } = readBacklogFiles(path.join(dir, '.agents', 'backlog.md'));
  const fp = backlogFingerprint(backlog, epicFiles);
  assert.match(md, new RegExp(`^\\*\\*Backlog:\\*\\* sha256 ${fp} · `, 'm'));
  assert.match(md, /<!-- analysis:begin -->\n_Not written — run \/setup:delivery-plan\._\n<!-- analysis:end -->/);
  // A ticket key is rendered verbatim, in Markdown and in JSON; outside the Ticket cells no year.
  assert.match(md, /\| E2-3 \| #2026 \(unverified\) \| TODO \|/);
  const json = JSON.parse(run(dir, '--json', ...flags).stdout);
  assert.equal(json.waves.flatMap((w) => w.tasks).find((t) => t.id === 'E2-3').ticket, '#2026 (unverified)');
  assert.doesNotMatch(withoutTickets(md), /\b(19|20)\d\d\b/, 'no four-digit year');
  assert.doesNotMatch(md, /[$€£¥]/, 'no currency sign');
  assert.match(md, /\| order-flow \| E2-1 → E2-2 \| 12 \|/);
  assert.match(md, /### Before CORE[\s\S]*\| X-1 \| DevOps \|/);
  assert.match(md, /### During scale[\s\S]*\| X-2 \| QA \|/);
  assert.match(md, /outside X-1 \(DevOps: Deployment pipeline\) is needed by CORE Task E1-1/);
  assert.match(md, /^### Optimal \(96 pts per team per sprint\)$/m);
  assert.match(md, /^### Pessimistic \(64 pts per team per sprint\)$/m);
  // stdout render = the written file; reruns are byte-identical.
  assert.equal(run(dir, ...flags).stdout, md);
  run(dir, '--write', ...flags);
  assert.equal(fs.readFileSync(planFile(dir), 'utf8'), md);

  // --compare-core adds the comparison rows and line; without it none of them.
  for (const s of ['CORE — one machine', 'CORE — two machines', '**CORE comparison:**']) assert.ok(!md.includes(s), s);
  run(dir, '--write', '--compare-core', ...flags);
  const cmp = fs.readFileSync(planFile(dir), 'utf8');
  for (const s of ['CORE — one machine', 'CORE — two machines', '**CORE comparison:**']) assert.ok(cmp.includes(s), s);

  // A confirmed date and a calibration note are stored, never rendered.
  const backlogText = backlogMd(RENDER_TASKS);
  const confirmed = project({ backlog: backlogText, profile: profileOf([{ id: 'M1', teams: 3, confirmed: '2026-12-01' }, { id: 'M2', teams: 2 }]) });
  assert.equal(run(confirmed, '--write').code, 0);
  assert.ok(!fs.readFileSync(planFile(confirmed), 'utf8').includes('2026-12-01'));
  const calibrated = project({ backlog: backlogText, profile: profileOf([{ id: 'M1', teams: 3 }], { velocity: { pessimistic: 64, optimal: 96, sprint_days: 10, basis: 'calibrated', calibrated_from: 'batches 1-3' } }) });
  assert.equal(run(calibrated, '--write').code, 0);
  const cal = fs.readFileSync(planFile(calibrated), 'utf8');
  assert.match(cal, HEADER('calibrated'));
  assert.ok(!cal.includes('batches 1-3'));
  assert.ok(!cal.includes('Durations are an assumption until calibrated from finished batches.'));
  const back = run(calibrated, '--set-profile', answersFile({ machines: [{ id: 'M1', teams: 3 }], velocity: { basis: 'assumption' }, today: '2026-12-08' }));
  assert.equal(back.code, 0, back.out);
  assert.equal(run(calibrated, '--write').code, 0);
  assert.match(fs.readFileSync(planFile(calibrated), 'utf8'), HEADER('assumption, not calibrated'));
});

/** The text of `### Wave <k> — …` up to the next heading. */
function waveSection(md, k) {
  const lines = md.split('\n');
  const start = lines.findIndex((l) => l.startsWith(`### Wave ${k} — `));
  assert.ok(start >= 0, `wave ${k} missing`);
  const end = lines.findIndex((l, i) => i > start && /^#{2,3} /.test(l));
  return lines.slice(start, end < 0 ? undefined : end).join('\n');
}

/** `[merge, id]` of the rows of a wave section, in table order. */
const waveRows = (section) => section.split('\n').filter((l) => /^\| \d+ \| E\d+-\d+ \|/.test(l)).map((l) => l.split('|').map((c) => c.trim()));

test('acceptance example: CORE on M1, then waves across M1 and M2, M2 what-if, durations labelled', () => {
  const tasks = [
    T('E1-1', 'CORE', 8, [], { node: 'platform' }), T('E1-2', 'CORE', 8, [], { node: 'auth' }),
    T('E2-1', 'MUST', 8, ['E1-1'], { node: 'orders' }), T('E2-2', 'MUST', 8, ['E1-1'], { node: 'catalog' }),
    T('E2-3', 'MUST', 8, ['E1-2'], { node: 'billing' }), T('E2-4', 'MUST', 4, ['E2-1'], { node: 'orders' }),
  ];
  const profile = profileOf([{ id: 'M1', role: 'tech-lead', teams: 2, core: true, confirmed: '2026-12-01' }, { id: 'M2', role: 'developer', teams: 2, confirmed: false }]);
  const dir = project({ backlog: backlogMd(tasks), profile });
  const r = run(dir, '--write', '--json');
  assert.equal(r.code, 0, r.out);
  const p = JSON.parse(r.stdout);
  assert.equal(p.summary.units.development, 20);
  close(p.summary.optimal.development.days, 2.083);
  close(p.summary.confirmedOnly.optimal.development.days, 2.5);

  const md = fs.readFileSync(planFile(dir), 'utf8');
  assert.match(md, /^\| Development done \(CORE \+ MUST\) \| [^|]+ \| 2\.1 d · /m);
  assert.match(md, /^\| Development done — confirmed machines only \| [^|]+ \| 2\.5 d · /m);
  assert.ok(md.includes('**Velocity:** 64 / 96 pts per team per sprint (10 working days) — assumption, not calibrated'), md);
  assert.ok(md.includes('**Machines:** M1 (Tech Lead, CORE) × 2 teams — confirmed · M2 (developer) × 2 teams — what-if'), md);
  assert.ok(md.includes('**Phases:** CORE on M1, then M1 + M2'), md);
  assert.ok(md.includes('### Wave 1 — CORE · day 0.0 / 0.0 (pessimistic / optimal)'), md);
  const w1 = waveRows(waveSection(md, 1));
  assert.deepEqual(w1.map((c) => [c[1], c[2]]), [['1', 'E1-1'], ['2', 'E1-2']]);
  for (const c of w1) assert.match(c[7], /^M1 · \d$/);
  const s2 = waveSection(md, 2);
  assert.match(s2, /^### Wave 2 — MUST /);
  assert.deepEqual(waveRows(s2).map((c) => [c[1], c[2]]), [['1', 'E2-1'], ['2', 'E2-2'], ['3', 'E2-3']]);
  assert.ok(s2.includes('| M2 · 1 (what-if) |'), s2);
  const s3 = waveSection(md, 3);
  assert.match(s3, /^### Wave 3 — MUST /);
  assert.deepEqual(waveRows(s3).map((c) => c[2]), ['E2-4']);
  for (const w of p.waves.filter((x) => x.phase === 'CORE')) for (const t of w.tasks) assert.equal(t.machine, 'M1', t.id);
  assert.ok(md.includes('Durations are an assumption until calibrated from finished batches.'), md);
});

test('waves: same planned start groups a wave; each row keeps its own after; JSON equals Markdown', () => {
  const dir = project({ backlog: backlogMd([
    T('E1-1', 'CORE', 4, [], { node: 'a' }), T('E1-2', 'CORE', 4, [], { node: 'b' }),
    T('E2-1', 'MUST', 4, ['E1-1'], { node: 'c' }), T('E2-2', 'MUST', 4, ['E1-2'], { node: 'd' }),
  ]) });
  const r = run(dir, '--write', '--json', '--machines', '2,2');
  assert.equal(r.code, 0, r.out);
  const p = JSON.parse(r.stdout);
  const w = p.waves[1];
  assert.deepEqual(w.tasks.map((t) => [t.id, t.after]), [['E2-1', ['E1-1']], ['E2-2', ['E1-2']]]);
  assert.deepEqual(w.after, ['E1-1', 'E1-2']);
  const md = fs.readFileSync(planFile(dir), 'utf8');
  for (const wave of p.waves) {
    const rows = waveRows(waveSection(md, wave.wave));
    assert.deepEqual(rows.map((c) => [Number(c[1]), c[2], c[8]]), [...wave.tasks].sort((a, b) => a.merge - b.merge).map((t) => [t.merge, t.id, t.after.join(', ') || '—']));
  }
});

test('waves: merge order by planned end, then dependents; status TODO / WIP / BLOCKED shown', () => {
  const dir = project({ backlog: backlogMd([
    T('E1-1', 'CORE', 4, [], { node: 'z' }),
    T('E2-1', 'MUST', 16, ['E1-1'], { node: 'a' }),
    T('E2-2', 'MUST', 4, ['E1-1'], { node: 'b', status: 'WIP' }),
    T('E2-6', 'MUST', 4, ['E1-1'], { node: 'f', status: 'BLOCKED' }),
    T('E2-3', 'MUST', 4, ['E2-2'], { node: 'c' }),
    T('E2-4', 'MUST', 4, ['E2-1'], { node: 'd' }),
    T('E2-5', 'MUST', 4, ['E2-1'], { node: 'e' }),
  ]) });
  const r = run(dir, '--write', '--json', '--machines', '3');
  assert.equal(r.code, 0, r.out);
  const p = JSON.parse(r.stdout);
  const w2 = p.waves[1];
  assert.equal(w2.start, 4);
  const byMerge = [...w2.tasks].sort((a, b) => a.merge - b.merge);
  assert.deepEqual(byMerge.map((t) => [t.merge, t.id, t.status]), [[1, 'E2-2', 'WIP'], [2, 'E2-6', 'BLOCKED'], [3, 'E2-1', 'TODO']]);
  assert.equal(entry(p, 'E2-3').start, entry(p, 'E2-2').end);
  const md = fs.readFileSync(planFile(dir), 'utf8');
  assert.deepEqual(waveRows(waveSection(md, 2)).map((c) => [c[1], c[2], c[4]]), [['1', 'E2-2', 'WIP'], ['2', 'E2-6', 'BLOCKED'], ['3', 'E2-1', 'TODO']]);
  assert.ok(md.includes('the TODO Tasks of one wave can start together'), md);
});

// Two machines: an outside row needed by MUST work is "during scale" (one machine labels it "after CORE").
const TWO_MACHINES = () => ({ ...structuredClone(DEFAULTS), machines: [
  { id: 'M1', role: 'tech-lead', teams: 3, core: true, confirmed: false },
  { id: 'M2', role: 'developer', teams: 2, core: false, confirmed: false },
] });

test('outside rows: Starts after gives the day the other team can begin; a non-positive window and BLOCKED Tasks are warned', () => {
  const tasks = [
    T('E1-1', 'CORE', 8),
    T('E2-1', 'MUST', 8, ['E1-1']),
    T('E2-2', 'MUST', 8, ['E1-1'], { status: 'BLOCKED' }),
    T('E2-3', 'MUST', 8, ['E2-1']),
    T('E3-1', 'MUST', 4, ['E1-1'], { status: 'DONE' }),
  ];
  const outside = [
    '| X-1 | QA | End-to-end suite | — | E2-1, E2-3 | — | — |',     // follows developer work
    '| X-2 | QA | Test data | E2-3 | E2-1 | — | — |',                // E2-3 starts the moment E2-1 ends: no window
    '| X-3 | DevOps | Review environment | E2-3 | E1-1 | — | — |',   // E1-1 ends before E2-3 starts: fine
    '| X-4 | QA | Smoke run | — | E3-1 | — | — |',                   // everything it waited for is done
    '| X-5 | Design | Icons | — | — | — | — |',
  ];
  const plan = buildPlan({ backlog: parseBacklog(backlogMd(tasks, { outside })), flows: [], config: TWO_MACHINES() });
  const slot = new Map(plan.schedule.map((s) => [s.id, s]));
  const row = new Map(plan.outside.map((x) => [x.id, x]));
  assert.deepEqual(plan.outside.map((x) => [x.id, x.when]), [['X-1', 'follows developer work'], ['X-2', 'during scale'], ['X-3', 'during scale'], ['X-4', 'follows developer work'], ['X-5', 'no Task named']]);
  assert.deepEqual(row.get('X-1').startsAfter, ['E2-1', 'E2-3']);
  assert.equal(row.get('X-1').canStart, Math.max(slot.get('E2-1').end, slot.get('E2-3').end));
  assert.deepEqual(row.get('X-1').canStartDay, { pessimistic: slot.get('E2-3').pessimistic.end, optimal: slot.get('E2-3').optimal.end });
  assert.equal(row.get('X-1').firstStart, null);
  assert.equal(row.get('X-2').canStart, slot.get('E2-1').end);
  assert.equal(row.get('X-3').canStart, slot.get('E1-1').end);
  assert.deepEqual([row.get('X-4').startsAfter, row.get('X-4').canStart], [[], 0], 'a done Task no longer delays the item');
  assert.deepEqual([row.get('X-5').canStart, row.get('X-5').canStartDay], [null, null]);

  assert.ok(slot.get('E2-3').start <= slot.get('E2-1').end + 1e-9, 'fixture: E2-3 starts when E2-1 ends');
  const windowless = plan.warnings.filter((w) => /can start only on/.test(w));
  assert.equal(windowless.length, 1, plan.warnings.join('\n'));
  assert.match(windowless[0], /^outside X-2 \(QA: Test data\) can start only on day [\d.]+ \/ [\d.]+ \(pessimistic \/ optimal — after E2-1\), yet E2-3 needs it from day [\d.]+ \/ [\d.]+ — no time left for it; the plan does not wait for other teams$/);
  assert.ok(plan.warnings.includes("1 BLOCKED Task is scheduled as if unblocked: E2-2 — the plan assumes each blocker is cleared before the Task's start day"), plan.warnings.join('\n'));
  assert.ok(slot.has('E2-2'), 'a BLOCKED Task stays in the schedule');

  const md = renderPlan(plan);
  assert.match(md, /### Follows developer work\n\n\| ID \| Owner \| Item \| Needed by \| First start — pessimistic \| First start — optimal \| Starts after \| Can start — pessimistic \| Can start — optimal \|/);
  assert.match(md, /\| X-1 \| QA \| End-to-end suite \| — \| — \| — \| E2-1, E2-3 \| day [\d.]+ \| day [\d.]+ \|/);
  assert.match(md, /\| X-4 \| QA \| Smoke run \| — \| — \| — \| — \| now \| now \|/);
  assert.match(md, /\| X-5 \| Design \| Icons \| — \| — \| — \| — \| — \| — \|/);
  const clean = buildPlan({ backlog: parseBacklog(backlogMd(tasks.map((t) => ({ ...t, status: t.status === 'BLOCKED' ? 'TODO' : t.status })))), flows: [], config: TWO_MACHINES() });
  assert.equal(clean.warnings.some((w) => /BLOCKED/.test(w)), false);
});

test('outside rows: an item needed by CORE that waits for a CORE Task is "during CORE", not "before CORE"', () => {
  const tasks = [T('E1-1', 'CORE', 8), T('E1-2', 'CORE', 8, ['E1-1']), T('E1-3', 'CORE', 8, ['E1-2']), T('E2-1', 'MUST', 8, ['E1-3'])];
  const outside = [
    '| X-1 | DevOps | Cluster access | E1-1 | — | — | — |',       // before CORE
    '| X-2 | DevOps | Seed data | E1-3 | E1-1 | — | — |',         // a window: E1-2 runs in between
    '| X-3 | QA | Contract review | E1-2 | E1-1 | — | — |',       // no window
  ];
  const plan = buildPlan({ backlog: parseBacklog(backlogMd(tasks, { outside })), flows: [], config: TWO_MACHINES() });
  assert.deepEqual(plan.outside.map((x) => [x.id, x.when]), [['X-1', 'before CORE'], ['X-2', 'during CORE'], ['X-3', 'during CORE']]);
  const about = (id) => plan.warnings.filter((w) => w.startsWith(`outside ${id} `));
  assert.deepEqual(about('X-1'), ['outside X-1 (DevOps: Cluster access) is needed by CORE Task E1-1 — it must be ready before CORE starts']);
  assert.equal(about('X-2').length, 1, plan.warnings.join('\n'));
  assert.match(about('X-2')[0], /^outside X-2 \(DevOps: Seed data\) is needed by CORE work \(E1-3\) from day [\d.]+ \/ [\d.]+ and can start on day [\d.]+ \/ [\d.]+ \(pessimistic \/ optimal — after E1-1\) — it must be done in between$/);
  assert.equal(about('X-3').length, 1, plan.warnings.join('\n'));
  assert.match(about('X-3')[0], /can start only on .* yet E1-2 needs it from .* — no time left for it/);
  assert.match(renderPlan(plan), /### During CORE\n\n\| ID \|/);
});

test('render: renderPlan is pure and lists an outside row only while its Task is open', () => {
  const tasks = [T('E1-1', 'CORE', 8, [], { status: 'DONE' }), T('E2-1', 'MUST', 8, ['E1-1'])];
  const parsed = parseBacklog(backlogMd(tasks, { outside: ['| X-1 | DevOps | Deployment pipeline | E1-1 | — | — | — |'] }));
  const plan = buildPlan({ backlog: parsed, flows: [], config: structuredClone(DEFAULTS) });
  assert.deepEqual(plan.outside, []);
  assert.equal(renderPlan(plan), renderPlan(plan));
});

// ---------------------------------------------------------------------------------------------
// 9. Empty parts
// ---------------------------------------------------------------------------------------------

test('empty parts: no CORE Task → CORE 0 days and the warning; everything DONE → all zeros', () => {
  const a = planOf([T('E1-1', 'MUST', 8), T('E1-2', 'MUST', 4)]);
  assert.equal(a.summary.units.core, 0);
  assert.equal(a.summary.optimal.core.days, 0);
  assert.equal(a.summary.coreCompare, null);
  assert.ok(a.waves.every((w) => w.phase !== 'CORE'));
  assert.ok(a.warnings.includes(NO_CORE_WARNING), a.warnings.join('\n'));
  close(entry(a, 'E1-1').start, 0);

  const b = planOf([T('E1-1', 'CORE', 8, [], { status: 'DONE' }), T('E1-2', 'MUST', 8, ['E1-1'], { status: 'DONE' })]);
  assert.deepEqual(b.summary.units, { core: 0, development: 0, total: 0 });
  for (const v of ['optimal', 'pessimistic']) {
    assert.equal(b.summary[v].total.days, 0);
    assert.deepEqual(b.sprints[v], []);
  }
  assert.deepEqual(b.schedule, []);
});

test('simulate: an empty set ends where it starts', () => {
  assert.deepEqual(simulate([], [{ name: 'M1 · 1', share: 1, sessions: 1 }], 5), { end: 5, records: [], holds: [], shares: [], intervals: [] });
});

// ---------------------------------------------------------------------------------------------
// 10. Utilisation counts progress
// ---------------------------------------------------------------------------------------------

test('utilisation counts progress: eight chains that cross the first sprint keep every team slot busy', () => {
  // Per chain 4 + 6 × 16 = 100 pts > 96 units: 4 + 5 × 16 = 84 finish inside sprint 1.
  const tasks = [];
  for (let e = 1; e <= 8; e += 1) {
    tasks.push(T(`E${e}-1`, 'MUST', 4));
    for (let k = 2; k <= 7; k += 1) tasks.push(T(`E${e}-${k}`, 'MUST', 16, [`E${e}-${k - 1}`]));
  }
  const p = planOf(tasks, { flags: ['--machines', '4,4'] });
  const first = p.sprints.optimal[0];
  assert.equal(first.sprint, 1);
  assert.equal(first.done, 672);
  close(first.progress, 768);
  close(first.capacity, 768);
  close(first.utilisation, 1);
  assert.ok(!p.warnings.some((w) => /first scale sprint/.test(w)), p.warnings.join('\n'));
  assert.ok(!p.warnings.some((w) => /ready for/.test(w)), p.warnings.join('\n'));
});

test('first scale sprint: time after the plan ends is not idle capacity; a starved scale team still warns', () => {
  // CORE 8 on M1 · 1, then two MUST 8 on M1 · 1 and M2 · 1: progress 24 of capacity 16 + 8.
  const short = planOf([T('E1-1', 'CORE', 8), T('E2-1', 'MUST', 8, ['E1-1']), T('E2-2', 'MUST', 8, ['E1-1'])], { flags: ['--machines', '1,1'] });
  assert.ok(!short.warnings.some((w) => /first scale sprint/.test(w)), short.warnings.join('\n'));
  // One serial MUST chain on one team slot while M1's two and M2's one are on the plan: 56 of 2 × 56 + 48.
  const serial = planOf([T('E1-1', 'CORE', 8), T('E2-1', 'MUST', 16, ['E1-1']), T('E2-2', 'MUST', 16, ['E2-1']), T('E2-3', 'MUST', 16, ['E2-2'])], { flags: ['--machines', '2,1'] });
  const w = serial.warnings.find((x) => /first scale sprint/.test(x));
  assert.ok(w, serial.warnings.join('\n'));
  assert.match(w, /35 % used — progress 56\.0 of capacity 160\.0 pts/);
});

test('plan: two phases and no COULD tail', () => {
  const dir = project({ backlog: backlogMd([T('E1-1', 'CORE', 8), T('E2-1', 'MUST', 8, ['E1-1'])]) });
  const p = JSON.parse(run(dir, '--json').stdout);
  assert.deepEqual(p.phases.map((x) => x.name), ['CORE', 'MUST']);
  assert.ok(!('couldTail' in p.summary.units), JSON.stringify(p.summary.units));
  assert.deepEqual(p.summary.optimal.total, p.summary.optimal.development);
  const r = run(dir, '--write');
  assert.equal(r.code, 0, r.out);
  assert.doesNotMatch(fs.readFileSync(planFile(dir), 'utf8'), /COULD tail/);
});

// ---------------------------------------------------------------------------------------------
// Quality Tasks — .claude/skills/backlog/quality-tasks.md
// ---------------------------------------------------------------------------------------------

const occ = (marker, command, k) => ({ type: 'tech', title: `[upkeep:${marker}] Run ${command} — occurrence ${k}` });

test('quality: closing audits start after the last product Task; a ready occurrence runs before later product work on one session', () => {
  // P = 36, n = 2: the prefix to 18 is E0-1…E1-2 → occurrence 1 waits for sink E1-2.
  const p = planOf([
    T('E0-1', 'CORE', 4), T('E1-1', 'MUST', 8, ['E0-1']), T('E1-2', 'MUST', 8, ['E1-1']), T('E1-3', 'MUST', 8, ['E1-2']), T('E1-4', 'MUST', 8, ['E1-3']),
    T('E9-1', 'MUST', 4, ['E1-2'], occ('architecture-review', '/architecture-review', 1)),
    T('E9-2', 'MUST', 4, ['E1-2', 'E9-1'], occ('cleanup-workflow', '/maintain:cleanup-workflow', 1)),
    T('E9-3', 'MUST', 4, ['E1-4', 'E9-2'], occ('architecture-review', '/architecture-review', 2)),
    T('E9-4', 'MUST', 4, ['E1-4', 'E9-3'], occ('cleanup-workflow', '/maintain:cleanup-workflow', 2)),
    T('E9-5', 'MUST', 8, ['E1-4'], { type: 'tech', title: '[audit:security] Run /audit-security' }),
  ], { flags: ['--machines', '1'] });
  assert.ok(entry(p, 'E9-1').end <= entry(p, 'E1-3').start + 1e-9, JSON.stringify(p.schedule));
  assert.ok(entry(p, 'E9-2').end <= entry(p, 'E1-3').start + 1e-9, JSON.stringify(p.schedule));
  assert.ok(entry(p, 'E9-5').start >= entry(p, 'E1-4').end - 1e-9, JSON.stringify(p.schedule));
});

test('quality: the join-readiness warning counts product Tasks only', () => {
  // E9-2 deliberately lacks the E9-1 edge: both occurrences are ready at the join, and only the filter keeps the count at 1.
  const p = planOf([
    T('E0-1', 'CORE', 8), T('E1-1', 'MUST', 8, ['E0-1']),
    T('E9-1', 'MUST', 4, ['E0-1'], occ('architecture-review', '/architecture-review', 1)),
    T('E9-2', 'MUST', 4, ['E0-1'], occ('cleanup-workflow', '/maintain:cleanup-workflow', 1)),
  ], { flags: ['--machines', '2,2'] });
  assert.ok(p.warnings.includes('CORE unlocks too little parallel work: 1 ready for 4 team slots at the join — teams will idle'), p.warnings.join('\n'));
});

// ---------------------------------------------------------------------------------------------
// Shared places and the width at the join (#529)
// ---------------------------------------------------------------------------------------------

const DECISIONS = `## Decisions

| AD | Context | Dimension | Decision | Binds | Prevents | Rule | Status | Evidence |
|---|---|---|---|---|---|---|---|---|
| AD-1 | all | deployment unit | modular monolith | … | … | … | active | — |
`;
const archOf = (rows) => `# Architecture — Shop

${DECISIONS}
## Shared places

| Place | Path | Rule | Decided by | Note |
|---|---|---|---|---|
${rows.join('\n')}
`;
const ROUTER = '| router | `src/routes.ts` | one file | — | |';
const ARCH = archOf([ROUTER, '| i18n | `locales/` | per module | AD-1 | |', '| schema | `db/migrations/` | generated | AD-1 | |']);
const FIXTURE = path.join(path.dirname(SCRIPT), 'tests', 'fixtures', 'shared-places');
const scaffold = (extra = {}) => T('E0-1', 'CORE', 8, [], { type: 'tech', ...extra });
const ROUTER_PAIR = { a: 'E1-1', b: 'E2-1', nodes: [], places: ['router'] };

test('shared place: E1-1 and E2-1 on router never start together while E3-1 is ready; width names the pair', () => {
  const p = planOf([
    scaffold(),
    T('E1-1', 'MUST', 8, ['E0-1'], { node: 'orders', touches: 'router' }),
    T('E2-1', 'MUST', 8, ['E0-1'], { node: 'catalog', touches: 'router' }),
    T('E3-1', 'MUST', 8, ['E0-1'], { node: 'billing', touches: 'none' }),
  ], { flags: ['--machines', '2'], architecture: ARCH });
  assert.deepEqual([entry(p, 'E1-1').start, entry(p, 'E3-1').start, entry(p, 'E2-1').start], [8, 8, 16]);
  assert.deepEqual(p.width, { ready: 3, together: 2, slots: 2, pairs: [ROUTER_PAIR], coverage: 'register', untouched: 0 });
  const w = p.warnings.find((x) => x.includes('E1-1 × E2-1 (place router)'));
  assert.ok(w, p.warnings.join('\n'));
  assert.ok(w.includes('2 collision-free of 3 ready product Tasks for 2 team slots'), w);
});

test('shared place: with nothing else ready the router pair starts together and a warning names pair, place and path', () => {
  const tasks = (touches) => [
    scaffold(),
    T('E1-1', 'MUST', 8, ['E0-1'], { node: 'orders', touches }),
    T('E2-1', 'MUST', 8, ['E0-1'], { node: 'catalog', touches }),
  ];
  const p = planOf(tasks('router'), { flags: ['--machines', '2'], architecture: ARCH });
  assert.deepEqual([entry(p, 'E1-1').start, entry(p, 'E2-1').start], [8, 8]);
  assert.ok(p.warnings.includes('shared place router: E2-1 runs alongside E1-1 because nothing else was ready — expect a merge conflict in src/routes.ts; make router per module in CORE (an AD-n)'), p.warnings.join('\n'));
  assert.deepEqual(p.phases[1].holds, []);

  // Two shared places of one pair: one warning naming both places and both paths.
  const two = planOf(tasks('router, deps'), { flags: ['--machines', '2'], architecture: archOf([ROUTER, '| deps | `package.json` | one file | — | |']) });
  const shared = two.warnings.filter((x) => x.startsWith('shared place'));
  assert.equal(shared.length, 1, shared.join('\n'));
  for (const s of ['router', 'deps', 'src/routes.ts', 'package.json', 'E2-1 runs alongside E1-1']) assert.ok(shared[0].includes(s), shared[0]);
});

test('shared place: per module and generated places never collide; per module collides until a CORE Task traces its AD-n', () => {
  const flags = ['--machines', '2'];
  const pair = (touches, extra = []) => [
    scaffold(), T('E1-1', 'MUST', 8, ['E0-1'], { node: 'orders', touches }), T('E2-1', 'MUST', 8, ['E0-1'], { node: 'catalog', touches }), ...extra,
  ];
  const third = [T('E3-1', 'MUST', 8, ['E0-1'], { node: 'billing', touches: 'none' })];

  const genDir = planDir(pair('schema'), { architecture: ARCH });
  assert.ok(fs.readFileSync(path.join(genDir, '.agents', 'backlog', epicFileName('E1', 'Epic E1')), 'utf8').includes('**Touches:** schema'));
  const r = run(genDir, '--json', ...flags);
  assert.equal(r.code, 0, r.out);
  const gen = JSON.parse(r.stdout);
  assert.deepEqual([entry(gen, 'E1-1').start, entry(gen, 'E2-1').start], [8, 8]);
  assert.deepEqual(gen.width.pairs, []);
  assert.deepEqual(gen.phases[1].shares, []);

  const i18nPair = { a: 'E1-1', b: 'E2-1', nodes: [], places: ['i18n'] };
  const waits = planOf(pair('i18n', third), { flags, architecture: ARCH });
  assert.deepEqual(waits.width.pairs, [i18nPair]);
  assert.equal(entry(waits, 'E2-1').start, 16);
  const alone = planOf(pair('i18n'), { flags, architecture: ARCH });
  assert.deepEqual([entry(alone, 'E1-1').start, entry(alone, 'E2-1').start], [8, 8]);
  assert.deepEqual(alone.phases[1].shares, [{ place: 'i18n', id: 'E2-1', alongside: 'E1-1', wip: [false, false] }]);

  const done = planOf(pair('i18n', [T('E4-1', 'MUST', 4, [], { node: 'billing', traces: ['AD-1'], status: 'DONE' })]), { flags, architecture: ARCH });
  assert.deepEqual(done.width.pairs, []);
  assert.deepEqual(done.phases[1].shares, []);

  const core = planOf([scaffold({ traces: ['AD-1'] }), ...pair('i18n').slice(1)], { flags, architecture: ARCH });
  assert.deepEqual(core.width.pairs, []);
});

test('shared place: two WIP Tasks sharing a place both keep their claim ahead of a TODO', () => {
  const flags = ['--machines', '2'];
  const p = planOf([
    T('E1-1', 'MUST', 8, [], { node: 'orders', touches: 'router', status: 'WIP' }),
    T('E2-1', 'MUST', 8, [], { node: 'catalog', touches: 'router', status: 'WIP' }),
    T('E3-1', 'MUST', 4, [], { node: 'billing', touches: 'none' }),
  ], { flags, architecture: ARCH });
  assert.deepEqual([entry(p, 'E1-1').start, entry(p, 'E2-1').start, entry(p, 'E3-1').start], [0, 0, 8]);
  assert.ok(p.warnings.includes('shared place router: E2-1 and E1-1 are both under way (WIP) — expect a merge conflict in src/routes.ts'), p.warnings.join('\n'));

  // One side WIP: the WIP Task starts next to a running TODO Task on the same place.
  const mixed = planOf([
    T('E1-1', 'MUST', 16, [], { node: 'orders', touches: 'router' }),
    T('E2-1', 'MUST', 4, [], { node: 'catalog', touches: 'none' }),
    T('E3-1', 'MUST', 8, ['E2-1'], { node: 'billing', touches: 'router', status: 'WIP' }),
  ], { flags, architecture: ARCH });
  assert.deepEqual([entry(mixed, 'E1-1').start, entry(mixed, 'E2-1').start, entry(mixed, 'E3-1').start], [0, 0, 4]);
  assert.ok(mixed.warnings.includes('shared place router: E3-1 is under way (WIP) and E1-1 starts alongside it — expect a merge conflict in src/routes.ts'), mixed.warnings.join('\n'));
});

test('width: one machine reports ready, together, slots and pairs; five independent Tasks on three slots give together 5', () => {
  const five = (nodes) => [scaffold(), ...nodes.map((node, i) => T(`E${i + 1}-1`, 'MUST', 8, ['E0-1'], { node, touches: 'none' }))];
  const nodes = ['orders', 'catalog', 'billing', 'search', 'email'];
  const p = planOf(five(nodes));
  assert.deepEqual(p.width, { ready: 5, together: 5, slots: 3, pairs: [], coverage: 'no register', untouched: 0 });
  const md = run(planDir(five(nodes))).stdout;
  assert.match(md, /^\*\*Width at the join:\*\* 5 collision-free of 5 ready product Tasks for 3 team slots \(shared places not recorded — no ## Shared places register\)\.?$/m);

  const noneArch = '# Architecture — Shop\n\n## Shared places\n\nNone — no shared file\n';
  const none = planOf(five(nodes), { architecture: noneArch });
  assert.equal(none.width.coverage, 'register');
  const noneMd = run(planDir(five(nodes), { architecture: noneArch })).stdout;
  assert.match(noneMd, /^\*\*Width at the join:\*\* 5 collision-free of 5 ready product Tasks for 3 team slots\.$/m);

  // Two MUST Tasks without a Touches line: the register is incomplete and `untouched` counts them.
  const partial = [scaffold(), ...nodes.map((node, i) => T(`E${i + 1}-1`, 'MUST', 8, ['E0-1'], { node, ...(i < 3 ? { touches: 'none' } : {}) }))];
  const part = planOf(partial, { architecture: noneArch });
  assert.deepEqual([part.width.coverage, part.width.untouched], ['incomplete', 2]);

  const shared = planOf(five(['orders', 'orders', 'billing', 'search', 'email']));
  assert.equal(shared.width.together, 4);
  assert.deepEqual(shared.width.pairs, [{ a: 'E1-1', b: 'E2-1', nodes: ['orders'], places: [] }]);
});

test('fixture: the shared-places fixture names the router pair through the CLI', () => {
  const r = run(FIXTURE, '--json', '--machines', '2');
  assert.equal(r.code, 0, r.out);
  const p = JSON.parse(r.stdout);
  assert.deepEqual(p.width.pairs, [ROUTER_PAIR]);
  assert.ok(entry(p, 'E2-1').start >= Math.min(entry(p, 'E1-1').end, entry(p, 'E3-1').end) - 1e-9, JSON.stringify(p.schedule));
});
