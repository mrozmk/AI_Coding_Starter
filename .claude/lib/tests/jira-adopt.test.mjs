// Tests of the named-slice adoption script (#469): jira-adopt.mjs on the fixtures/adoption-slice pilot
// (saved mcp-atlassian 0.23.1 reads) and scratch copies of its project. Every case spawns the real
// CLI; expected values are literals from the fixture and the spec.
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
const OUT_REL = '.agents/.pending-update/adoption-verified.json';

const run = (...args) => spawnSync(process.execPath, ['jira-adopt.mjs', ...args], { cwd: LIB, encoding: 'utf8' });
const both = (r) => r.stdout + r.stderr;
const scratch = () => fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'jira-adopt-')));
/** A scratch copy of the pilot project (its real path, outside every git tree). */
function copy() {
  const dir = scratch();
  fs.cpSync(R('repo'), dir, { recursive: true });
  return dir;
}
const read = (file) => fs.readFileSync(file, 'utf8');
const readJson = (file) => JSON.parse(read(file));
const setOwner = (dir, owner) => fs.writeFileSync(path.join(dir, '.claude', 'project-profile.json'), JSON.stringify({ workflow: { backlog_source: owner } }));

/** A saved page of `issues` and its read state, made by the real jira-search-read.mjs page. */
function readOf(issues, { project = 'PAY' } = {}) {
  const dir = scratch();
  const page = path.join(dir, 'page.json');
  const state = path.join(dir, 'state.json');
  fs.writeFileSync(page, JSON.stringify({ total: issues.length, start_at: 0, max_results: 50, issues }));
  const r = spawnSync(process.execPath, ['jira-search-read.mjs', 'page', '--state', state, '--page', page], { cwd: LIB, encoding: 'utf8' });
  assert.match(r.stdout, /^done /, `${project}: ${both(r)}`);
  return { page, state };
}
const children = () => readJson(R('reads/children-1.json')).issues;
const writeJson = (obj) => { const p = path.join(scratch(), 'x.json'); fs.writeFileSync(p, JSON.stringify(obj)); return p; };

function stageArgs(dir, { state = R('reads/children-state.json'), page = R('reads/children-1.json'), types = R('reads/types.json'), out = path.join(dir, STAGE_REL) } = {}) {
  return ['stage', '--root', dir, '--slice', R('reads/slice.json'), '--types', types, '--state', state, '--page', page, '--on', '2026-12-15', '--out', out];
}
const stageWith = (dir, issues) => { const r = readOf(issues); return run(...stageArgs(dir, r)); };

// The Candidates table of a staging file: Map key → { column: cell }.
function rows(text) {
  const lines = text.split('\n');
  const h = lines.findIndex((l) => l.startsWith('| Key | Id | Jira type'));
  assert.notEqual(h, -1, text);
  const head = cells(lines[h]);
  const out = new Map();
  for (let i = h + 2; i < lines.length && lines[i].startsWith('|'); i += 1) {
    const c = cells(lines[i]);
    out.set(c[0], Object.fromEntries(head.map((k, j) => [k, c[j]])));
  }
  return out;
}
/** `text` with the Candidates row `key` given the `set` cells (re-rendered in the script's row form). */
function setRow(text, key, set) {
  const lines = text.split('\n');
  const h = lines.findIndex((l) => l.startsWith('| Key | Id | Jira type'));
  const head = cells(lines[h]);
  let hit = false;
  for (let i = h + 2; i < lines.length && lines[i].startsWith('|'); i += 1) {
    const c = cells(lines[i]);
    if (c[0] !== key) continue;
    for (const [k, v] of Object.entries(set)) c[head.indexOf(k)] = v;
    lines[i] = `| ${c.join(' | ')} |`;
    hit = true;
  }
  assert.ok(hit, `row ${key}`);
  return lines.join('\n');
}
const dropRow = (text, key) => text.split('\n').filter((l) => !l.startsWith(`| ${key} |`)).join('\n');
const edgeLines = (text) => text.split('\n').filter((l) => l.startsWith('- [link '));
/** A copy of a staging text written to a scratch file. */
const stageFile = (text) => { const p = path.join(scratch(), 'PAY-7.md'); fs.writeFileSync(p, text); return p; };
const FILLED = () => read(R('stage-filled.md'));
const check = (dir, file) => run('check', '--root', dir, '--stage', file);

// ---------------------------------------------------------------------------------------------
// stage
// ---------------------------------------------------------------------------------------------

test('stage: writes every child once with its id, type, status and rule', () => {
  const dir = copy();
  const r = run(...stageArgs(dir));
  assert.equal(r.status, 0, both(r));
  assert.match(r.stdout, /^stage: 7 children · 4 outside by rule · 3 edges → \.agents\/backlog\/adoption\/PAY-7\.md$/m);
  const text = read(path.join(dir, STAGE_REL));
  const rs = rows(text);
  assert.deepEqual([...rs.keys()], ['PAY-8', 'PAY-9', 'PAY-10', 'PAY-11', 'PAY-12', 'PAY-13', 'PAY-14']);
  assert.deepEqual(Object.fromEntries([...rs].map(([k, x]) => [k, x.Rule])), {
    'PAY-8': '—', 'PAY-9': 'defect', 'PAY-10': '—', 'PAY-11': 'done', 'PAY-12': '—', 'PAY-13': 'subtask', 'PAY-14': 'duplicate of PAY-8',
  });
  assert.deepEqual([rs.get('PAY-8').Id, rs.get('PAY-8')['Jira type'], rs.get('PAY-8')['Jira status']], ['10008', 'Story', 'In Progress']);
  assert.equal(rs.get('PAY-14').Disposition, 'duplicate PAY-8');
  assert.equal(rs.get('PAY-9').Disposition, 'outside');
  assert.equal(rs.get('PAY-9').Reason, 'defect — stays Jira-led');
  assert.equal(rs.get('PAY-8').Disposition, '—');
  assert.equal(rs.get('PAY-8').Title, 'Retry a failed checkout');
  assert.ok(text.startsWith('# Adoption stage: PAY-7\n**Project:** PAY\n**Slice:** PAY-7 · id 10007 · Epic · Done ·'), text);
  assert.ok(text.includes('**Staged on:** 2026-12-15 · read complete · 7 children · 1 link targets\n'), text);
  assert.deepEqual(edgeLines(text), [
    '- [link 20010] PAY-8 is blocked by OPS-4 (In Progress, outside the slice) — resolution: —',
    '- [link 20011] PAY-8 is blocked by PAY-11 (Done, in the slice) — resolution: resolved — Done',
    '- [link 20001] PAY-10 is blocked by PAY-8 (In Progress, in the slice) — resolution: —',
  ]);
  assert.equal(text.split('[link 20001]').length, 2);
  assert.ok(text.endsWith('## Published\n| Key | Id | Row | D-n |\n|-----|----|-----|-----|\n'), text);
  const wrong = path.join(dir, '.agents/backlog/adoption/PAY-9.md');
  const bad = run(...stageArgs(dir, { out: wrong }));
  assert.equal(bad.status, 2, both(bad));
  assert.ok(!fs.existsSync(wrong));
  // Overlapping pages (the pager accepts a partly repeated page) stage each child once.
  const twice = copy();
  const r2 = run(...stageArgs(twice), '--page', R('reads/children-1.json'));
  assert.equal(r2.status, 0, both(r2));
  assert.deepEqual([...rows(read(path.join(twice, STAGE_REL))).keys()], ['PAY-8', 'PAY-9', 'PAY-10', 'PAY-11', 'PAY-12', 'PAY-13', 'PAY-14']);
  const page2 = writeJson({ issues: children().filter((i) => i.key === 'PAY-8').map((i) => ({ ...i, id: '19999' })) });
  const clash = run(...stageArgs(copy()), '--page', page2);
  assert.equal(clash.status, 1, both(clash));
  assert.ok(clash.stderr.includes('PAY-8 read with two ids (10008, 19999)'), both(clash));
});

test("stage: a rerun with the same reads writes the same bytes and keeps the author's cells", () => {
  const dir = copy();
  const file = path.join(dir, STAGE_REL);
  assert.equal(run(...stageArgs(dir)).status, 0);
  const first = fs.readFileSync(file);
  const again = run(...stageArgs(dir));
  assert.equal(again.status, 0, both(again));
  assert.ok(fs.readFileSync(file).equals(first));
  fs.writeFileSync(file, setRow(first.toString(), 'PAY-8', { Disposition: 'adopt', Title: 'Checkout retries', Epic: 'E1', Type: 'story', Size: 'H', Scope: 'MUST', Traces: 'R-1' }));
  const filled = fs.readFileSync(file);
  assert.equal(run(...stageArgs(dir)).status, 0);
  assert.ok(fs.readFileSync(file).equals(filled), read(file));
  assert.equal(rows(read(file)).get('PAY-8').Title, 'Checkout retries');
});

test('stage: an incomplete children read writes nothing', () => {
  const dir = copy();
  const file = path.join(dir, STAGE_REL);
  const r = run(...stageArgs(dir, { state: R('reads/children-incomplete-state.json') }));
  assert.equal(r.status, 1, both(r));
  assert.ok(r.stderr.includes('children read incomplete'), both(r));
  assert.ok(!fs.existsSync(file));
  assert.equal(run(...stageArgs(dir)).status, 0);
  const bytes = fs.readFileSync(file);
  assert.equal(run(...stageArgs(dir, { state: R('reads/children-incomplete-state.json') })).status, 1);
  assert.ok(fs.readFileSync(file).equals(bytes));
});

test('stage: an unknown issue type stops it and a subtask comes from the project type list', () => {
  const dir = copy();
  assert.equal(children().find((i) => i.key === 'PAY-13').issue_type.subtask, undefined);
  const types = writeJson(readJson(R('reads/types.json')).filter((t) => t.name !== 'Sub-task'));
  const r = run(...stageArgs(dir, { types }));
  assert.equal(r.status, 1, both(r));
  assert.ok(r.stderr.includes('unresolved issue type Sub-task'), both(r));
  assert.ok(!fs.existsSync(path.join(dir, STAGE_REL)));
  assert.equal(run(...stageArgs(dir)).status, 0);
  assert.equal(rows(read(path.join(dir, STAGE_REL))).get('PAY-13').Rule, 'subtask');
});

test('stage: refused under a non-local plan owner, the old file kept', () => {
  const dir = copy();
  const file = path.join(dir, STAGE_REL);
  assert.equal(run(...stageArgs(dir)).status, 0);
  const bytes = fs.readFileSync(file);
  setOwner(dir, 'none');
  const r = stageWith(dir, children().filter((i) => i.key !== 'PAY-12'));
  assert.equal(r.status, 1, both(r));
  assert.ok(r.stderr.includes('plan owner'), both(r));
  assert.ok(fs.readFileSync(file).equals(bytes));
});

test('stage: a rerun keeps the Published section byte for byte and marks a vanished id left the slice', () => {
  const dir = copy();
  const file = path.join(dir, STAGE_REL);
  assert.equal(run(...stageArgs(dir)).status, 0);
  let text = setRow(read(file), 'PAY-10', { Disposition: 'adopt', Epic: 'E1', Type: 'story', Size: 'M', Scope: 'MUST', 'Depends on': 'PAY-8' });
  text = text.replace('**Published:** —', '**Published:** D-1').replace('|-----|----|-----|-----|\n', '|-----|----|-----|-----|\n| PAY-5 | 10005 | E1-1 | D-1 |\n');
  fs.writeFileSync(file, text);
  const published = text.slice(text.indexOf('## Published'));
  const rename = (issues, from, to) => JSON.parse(JSON.stringify(issues).replaceAll(`"${from}"`, `"${to}"`));
  const gone = children().filter((i) => i.key !== 'PAY-12');
  let r = stageWith(dir, gone);
  assert.equal(r.status, 0, both(r));
  text = read(file);
  assert.equal(text.slice(text.indexOf('## Published')), published);
  assert.ok(text.includes('**Published:** D-1\n'), text);
  assert.deepEqual([rows(text).get('PAY-12').Rule, rows(text).get('PAY-12').Disposition], ['left the slice', 'outside']);
  const moved = rename(gone, 'PAY-10', 'PAY-30');
  r = stageWith(dir, moved);
  assert.equal(r.status, 0, both(r));
  text = read(file);
  const p30 = rows(text).get('PAY-30');
  assert.deepEqual([p30.Id, p30.Disposition, p30['Depends on'], p30.Size], ['10010', 'adopt', 'PAY-8', 'M']);
  assert.ok(!rows(text).has('PAY-10'));
  assert.ok(text.includes('**Moved since last stage:** PAY-10 → PAY-30 (id 10010)\n'), text);
  const bytes = fs.readFileSync(file);
  assert.equal(stageWith(dir, moved).status, 0);
  assert.ok(fs.readFileSync(file).equals(bytes));
  const twice = rename(moved, 'PAY-8', 'PAY-31');
  assert.equal(stageWith(dir, twice).status, 0);
  text = read(file);
  assert.equal(rows(text).get('PAY-30')['Depends on'], 'PAY-31');
  assert.ok(text.includes('**Moved since last stage:** PAY-10 → PAY-30 (id 10010), PAY-8 → PAY-31 (id 10008)\n'), text);
  assert.ok(text.includes('- [link 20011] PAY-31 is blocked by PAY-11 (Done, in the slice) — resolution: resolved — Done'), text);
  const reopened = twice.map((i) => (i.key === 'PAY-11' ? { ...i, status: { name: 'To Do', category: 'To Do', color: 'blue-gray' } } : i))
    .map((i) => JSON.parse(JSON.stringify(i).replace('"PAY-11","fields":{"summary":"Card form","status":{"name":"Done","category":"Done","color":"green"}', '"PAY-11","fields":{"summary":"Card form","status":{"name":"To Do","category":"To Do","color":"blue-gray"}')));
  assert.equal(stageWith(dir, reopened).status, 0);
  text = read(file);
  assert.ok(text.includes('- [link 20011] PAY-31 is blocked by PAY-11 (To Do, in the slice) — resolution: —'), text);
  assert.equal(text.slice(text.indexOf('## Published')), published);
});

// ---------------------------------------------------------------------------------------------
// check
// ---------------------------------------------------------------------------------------------

test('check: exits 0 only on a fully decided file', () => {
  const dir = copy();
  const ok = check(dir, R('stage-filled.md'));
  assert.equal(ok.status, 0, both(ok));
  assert.ok(ok.stdout.includes('check: clean — 2 adopt · 4 outside · 1 duplicate'), both(ok));
  assert.equal(run(...stageArgs(dir)).status, 0);
  const raw = check(dir, path.join(dir, STAGE_REL));
  assert.equal(raw.status, 1, both(raw));
  for (const k of ['PAY-8', 'PAY-10', 'PAY-12']) assert.ok(raw.stderr.includes(`${k}: no disposition`), both(raw));
  assert.ok(!raw.stderr.includes('PAY-9: no disposition'), both(raw));
});

test('check: refuses adopt on a rule-excluded row, an outside row without a reason and an unresolved edge', () => {
  const dir = copy();
  const refuses = (text, line) => {
    const r = check(dir, stageFile(text));
    assert.equal(r.status, 1, both(r));
    assert.ok(r.stderr.includes(line), `${line}\n${both(r)}`);
  };
  refuses(setRow(FILLED(), 'PAY-9', { Disposition: 'adopt', Epic: 'E1', Type: 'story', Size: 'M', Scope: 'MUST', Reason: '—' }), 'PAY-9: rule defect — cannot be adopted');
  refuses(setRow(FILLED(), 'PAY-12', { Reason: '—' }), 'PAY-12: outside needs a reason');
  refuses(read(R('stage-unresolved.md')), 'unresolved edge: PAY-8 is blocked by OPS-4');
  refuses(setRow(FILLED(), 'PAY-10', { 'Depends on': '—' }), 'unresolved edge: PAY-10 is blocked by PAY-8');
  refuses(setRow(FILLED(), 'PAY-10', { Disposition: 'outside', Reason: 'later slice' }), 'unresolved edge: PAY-10 is blocked by PAY-8');
  refuses(setRow(FILLED(), 'PAY-8', { Size: '—' }), 'PAY-8: Size missing');
  refuses(setRow(FILLED(), 'PAY-8', { Title: 'Checkout retries (withdrawn)' }), 'PAY-8: title carries a reserved marker');
  refuses(setRow(FILLED(), 'PAY-8', { Title: '[audit:security] Checkout retries' }), 'PAY-8: title carries a reserved marker');
  refuses(setRow(FILLED(), 'PAY-10', { 'Depends on': 'PAY-12' }), 'PAY-10: Depends on PAY-12 is neither a live Task nor an adopt row here');
  refuses(FILLED().replace('**Local Epic:** E1', '**Local Epic:** E9'), 'Epic: mixed or incomplete');
});

// ---------------------------------------------------------------------------------------------
// keys
// ---------------------------------------------------------------------------------------------

test('keys: batches of at most 50 keys, the root first', () => {
  const dir = copy();
  const extra = Array.from({ length: 60 }, (_, i) => `| PAY-${100 + i} | ${20100 + i} | Story | To Do | 2026-12-01 10:00:00 UTC | — | adopt | — | Item ${i} | E1 | story | M | MUST | — | — | — | — |`);
  const text = FILLED().replace(/(\| PAY-14 \|[^\n]*\n)/, `$1${extra.join('\n')}\n`);
  const r = run('keys', '--root', dir, '--stage', stageFile(text));
  assert.equal(r.status, 0, both(r));
  const out = JSON.parse(r.stdout);
  assert.equal(out.project, 'PAY');
  assert.equal(out.epicField, 'parent');
  assert.equal(out.fields, 'summary,issuetype,status,project,parent,issuelinks,resolution,updated');
  const all = out.batches.flat();
  assert.deepEqual(out.batches.map((b) => b.length), [50, all.length - 50]);
  assert.equal(out.batches[0][0], 'PAY-7');
  assert.equal(new Set(all).size, all.length);
  for (const k of ['PAY-8', 'PAY-10', 'PAY-11', 'PAY-100', 'PAY-159']) assert.ok(all.includes(k), k);
  assert.ok(!all.includes('PAY-12') && !all.includes('OPS-4'));
  assert.deepEqual(out.context, { OPS: ['OPS-4'] });
  const small = JSON.parse(run('keys', '--root', dir, '--stage', R('stage-filled.md')).stdout);
  assert.deepEqual(small.batches, [['PAY-7', 'PAY-8', 'PAY-10', 'PAY-11']]);
});

// ---------------------------------------------------------------------------------------------
// verify
// ---------------------------------------------------------------------------------------------

const BACKLOG = '.agents/backlog.md';
const ADOPTION = '.agents/backlog/adoption.md';
const batchIssues = () => readJson(R('fresh/batch-1.json')).issues;
const memberIssues = () => readJson(R('fresh/members.json')).issues;
/** A scratch copy with `text` (default: the filled stage) at the staging path. */
function staged(text = FILLED()) {
  const dir = copy();
  fs.mkdirSync(path.join(dir, '.agents/backlog/adoption'), { recursive: true });
  fs.writeFileSync(path.join(dir, STAGE_REL), text);
  return dir;
}
const edit = (dir, rel, fn) => { const f = path.join(dir, rel); fs.writeFileSync(f, fn(read(f))); };
/** The backlog line of row `id` with its Jira cell (the last but one cell of a Task row, the last of an Epic row) set. */
function setJira(md, id, key) {
  return md.split('\n').map((l) => {
    if (!l.startsWith(`| ${id} |`)) return l;
    const c = cells(l);
    c[TASK_ROW_RE.test(id) ? c.length - 2 : c.length - 1] = key;
    return `| ${c.join(' | ')} |`;
  }).join('\n');
}
const TASK_ROW_RE = /^E\d+-\d+$/;
const pick = (issues, key, fn) => issues.map((i) => (i.key === key ? fn(JSON.parse(JSON.stringify(i))) : i));
const STATUS = { done: { name: 'Done', category: 'Done', color: 'green' }, todo: { name: 'To Do', category: 'To Do', color: 'blue-gray' } };
/** verify on `dir` with the pilot's fresh reads; `batches` / `members` / `context` / `types` / `out` override them. */
function verify(dir, o = {}) {
  const batches = o.batches ?? [{ state: R('fresh/batch-1-state.json'), page: R('fresh/batch-1.json') }];
  const members = o.members ?? { state: R('fresh/members-state.json'), page: R('fresh/members.json') };
  const context = o.context ?? [{ state: R('fresh/context-ops-state.json'), page: R('fresh/context-ops.json') }];
  return run('verify', '--root', dir, '--stage', path.join(dir, STAGE_REL),
    ...batches.flatMap((b) => ['--batch', b.state, '--page', b.page]),
    '--members', members.state, '--page', members.page,
    ...context.flatMap((c) => ['--context', c.state, '--page', c.page]),
    '--types', o.types ?? R('reads/types.json'), '--out', o.out ?? path.join(dir, OUT_REL));
}
const batchOf = (issues) => [readOf(issues)];
function refusesVerify(o, line, text) {
  const dir = staged(text);
  if (o.prepare) o.prepare(dir);
  const r = verify(dir, o);
  assert.equal(r.status, 1, `${line}\n${both(r)}`);
  assert.ok(r.stderr.includes(line), `${line}\n${both(r)}`);
  assert.ok(!fs.existsSync(path.join(dir, OUT_REL)), line);
}

test('verify: accepts the closed slice Epic and refuses the moved, reparented and rule-excluded children', () => {
  const dir = staged();
  const ok = verify(dir);
  assert.equal(ok.status, 0, both(ok));
  assert.ok(ok.stdout.includes('slice Epic PAY-7 is Done in Jira'), both(ok));
  assert.ok(fs.existsSync(path.join(dir, OUT_REL)));
  refusesVerify({ batches: [{ state: R('fresh/batch-moved-state.json'), page: R('fresh/batch-moved.json') }] }, 'moved: PAY-10 → PAY-30 — rerun /jira adopt');
  refusesVerify({
    batches: [{ state: R('fresh/batch-reparented-state.json'), page: R('fresh/batch-reparented.json') }],
    members: { state: R('fresh/members-reparented-state.json'), page: R('fresh/members-reparented.json') },
  }, 'left the slice: PAY-10 now under PAY-99');
  refusesVerify({ batches: batchOf(pick(batchIssues(), 'PAY-10', (i) => ({ ...i, issue_type: { name: 'Bug' } }))) }, 'PAY-10 is now defect — rerun /jira adopt');
  refusesVerify({ batches: batchOf(pick(batchIssues(), 'PAY-10', (i) => ({ ...i, status: STATUS.done }))) }, 'PAY-10 is Done');
  refusesVerify({ batches: batchOf(pick(batchIssues(), 'PAY-10', (i) => ({ ...i, project: { key: 'OPS' } }))) }, 'PAY-10 moved to project OPS');
});

test('verify: refuses a key already in the plan and an id bound under another key', () => {
  refusesVerify({ prepare: (d) => edit(d, BACKLOG, (md) => setJira(md, 'E1-1', 'PAY-8')) }, 'already in the plan: PAY-8 (E1-1)');
  refusesVerify({
    prepare: (d) => fs.writeFileSync(path.join(d, '.agents/backlog/adoption/PAY-50.md'),
      '# Adoption stage: PAY-50\n\n## Published\n| Key | Id | Row | D-n |\n|-----|----|-----|-----|\n| PAY-5 | 10010 | E1-9 | D-1 |\n'),
  }, 'PAY-10 is PAY-5, already bound to E1-9 — a moved key; rebinding is #470');
  refusesVerify({
    prepare: (d) => fs.writeFileSync(path.join(d, '.agents/backlog/adoption/OPS-50.md'),
      '# Adoption stage: OPS-50\n\n## Published\n| Key | Id | Row | D-n |\n|-----|----|-----|-----|\n| OPS-50 | 10007 | E2 | D-1 |\n'),
  }, 'PAY-7 is OPS-50, already bound to E2 — a moved key; rebinding is #470');
  const pay5 = { ...JSON.parse(JSON.stringify(batchIssues().find((i) => i.key === 'PAY-10'))), key: 'PAY-5' };
  refusesVerify({
    prepare: (d) => edit(d, BACKLOG, (md) => setJira(md, 'E1-1', 'PAY-5')),
    batches: batchOf([...batchIssues(), pay5]),
  }, 'PAY-10 is PAY-5, already bound to E1-1');
});

test('verify: an unresolved existing binding refuses the publish', () => {
  refusesVerify({ prepare: (d) => edit(d, BACKLOG, (md) => setJira(md, 'E1-1', 'PAY-3')) },
    'unresolved identity PAY-3 — not returned under its key (moved, deleted or no permission)');
});

test('verify: across a batch boundary every key must be in a complete batch', () => {
  const extra = Array.from({ length: 60 }, (_, n) => {
    const i = JSON.parse(JSON.stringify(memberIssues().find((x) => x.key === 'PAY-12')));
    return { ...i, key: `PAY-${100 + n}`, id: String(20100 + n), summary: `Item ${n}`, issuelinks: [] };
  });
  const rowsText = extra.map((i, n) => `| ${i.key} | ${i.id} | Story | To Do | ${i.updated} | — | adopt | — | Item ${n} | E1 | story | M | MUST | — | — | — | — |`);
  const text = FILLED().replace(/(\| PAY-14 \|[^\n]*\n)/, `$1${rowsText.join('\n')}\n`);
  const dir0 = staged(text);
  const keys = JSON.parse(run('keys', '--root', dir0, '--stage', path.join(dir0, STAGE_REL)).stdout);
  assert.equal(keys.batches.length, 2);
  const byKey = new Map([...batchIssues(), ...extra].map((i) => [i.key, i]));
  const members = readOf([...memberIssues(), ...extra]);
  const batches = (drop = null) => keys.batches.map((b) => readOf(b.filter((k) => k !== drop).map((k) => byKey.get(k))));
  const ok = verify(dir0, { batches: batches(), members });
  assert.equal(ok.status, 0, both(ok));
  assert.ok(ok.stdout.includes('verify: 62 adopt verified'), both(ok));
  const incomplete = batches();
  const st = JSON.parse(read(incomplete[1].state));
  st.final = { ...st.final, status: 'incomplete', reason: 'connector error' };
  fs.writeFileSync(incomplete[1].state, JSON.stringify(st));
  refusesVerify({ batches: incomplete, members }, 'batch 2 read incomplete — nothing verified', text);
  refusesVerify({ batches: batches('PAY-159'), members }, 'not found: PAY-159', text);
  refusesVerify({ members: readOf(memberIssues().map((i) => ({ ...i, parent: { id: '10099', key: 'PAY-99' } }))) }, 'members read is not the slice: PAY-8 under PAY-99');
});

test('verify: refuses a staging file missing a child or an edge and re-derives rules from fresh types', () => {
  const ok = staged();
  assert.equal(verify(ok).status, 0, 'the reciprocal views of link 20001 are one staged edge');
  refusesVerify({}, 'stage incomplete: PAY-12 — rerun /jira adopt', dropRow(FILLED(), 'PAY-12'));
  refusesVerify({}, 'stage incomplete: link 20010 — rerun /jira adopt', FILLED().split('\n').filter((l) => !l.startsWith('- [link 20010]')).join('\n'));
  const types = writeJson(readJson(R('reads/types.json')).map((t) => (t.name === 'Story' ? { ...t, subtask: true } : t)));
  refusesVerify({ types }, 'PAY-10 is now subtask — rerun /jira adopt');
  const dir = staged();
  const r = verify(dir, { out: path.join(dir, '.agents/adoption-verified.json') });
  assert.equal(r.status, 2, both(r));
  assert.ok(!fs.existsSync(path.join(dir, '.agents/adoption-verified.json')));
  refusesVerify({}, 'run check first: PAY-12: outside needs a reason', setRow(FILLED(), 'PAY-12', { Reason: '—' }));
  refusesVerify({ batches: batchOf(pick(batchIssues(), 'PAY-10', (i) => ({ ...i, id: '10099' }))) }, 'identity changed: PAY-10 (10010 → 10099)');
  refusesVerify({ batches: batchOf(pick(batchIssues(), 'PAY-11', (i) => ({ ...i, status: STATUS.todo }))) }, 'edge 20011: PAY-11 reopened');
});

test('verify: an edited issue is reported, not refused, and the result carries the stage sha256', () => {
  const dir = staged();
  const r = verify(dir);
  assert.equal(r.status, 0, both(r));
  assert.ok(r.stdout.includes('changed since staging: PAY-10 (2026-12-01 10:00:00 UTC → 2026-12-10 09:00:00 UTC)'), both(r));
  assert.ok(r.stdout.includes('verify: 2 adopt verified'), both(r));
  const out = readJson(path.join(dir, OUT_REL));
  assert.equal(out.stage_sha256, crypto.createHash('sha256').update(fs.readFileSync(path.join(dir, STAGE_REL))).digest('hex'));
  assert.equal(out.stage, STAGE_REL);
  assert.equal(out.inventory.length, 7);
  assert.deepEqual(out.adopt.map((a) => [a.key, a.local_status, a.changed]), [['PAY-8', 'WIP', false], ['PAY-10', 'TODO', true]]);
});

// ---------------------------------------------------------------------------------------------
// build — and the published state a replay meets
// ---------------------------------------------------------------------------------------------

const PENDING_REL = '.agents/.pending-update';
/** The Phase 6 copy into `.agents/.pending-update/`: backlog.md, every Epic file and the candidate PRD (build writes adoption.md and the receipt). */
function candidateSet(dir) {
  const pend = path.join(dir, PENDING_REL);
  fs.mkdirSync(path.join(pend, 'backlog'), { recursive: true });
  fs.copyFileSync(path.join(dir, BACKLOG), path.join(pend, 'backlog.md'));
  for (const n of fs.readdirSync(path.join(dir, '.agents/backlog')).filter((x) => /^E\d+-.+\.md$/.test(x))) fs.copyFileSync(path.join(dir, '.agents/backlog', n), path.join(pend, 'backlog', n));
  fs.copyFileSync(R('prd-candidate.md'), path.join(pend, 'PRD.md'));
  return pend;
}
const build = (dir, extra = []) => run('build', '--root', dir, '--stage', path.join(dir, STAGE_REL), '--verified', path.join(dir, OUT_REL),
  '--candidate', path.join(dir, PENDING_REL), '--on', '2026-12-15', '--dn', 'D-2', ...extra);
/** stage → verify → candidate set → build on a fresh copy: `{ dir, pend, r }`. */
function built(text = FILLED(), { prepare } = {}) {
  const dir = staged(text);
  const v = verify(dir);
  assert.equal(v.status, 0, both(v));
  const pend = candidateSet(dir);
  if (prepare) prepare(dir, pend);
  return { dir, pend, r: build(dir) };
}
/** A built copy whose candidate backlog files are installed by hand and the pending directory gone. */
function published(text = FILLED()) {
  const { dir, pend, r } = built(text);
  assert.equal(r.status, 0, both(r));
  fs.copyFileSync(path.join(pend, 'backlog.md'), path.join(dir, BACKLOG));
  fs.cpSync(path.join(pend, 'backlog'), path.join(dir, '.agents/backlog'), { recursive: true });
  fs.rmSync(pend, { recursive: true });
  return dir;
}
const taskLine = (md, id) => md.split('\n').find((l) => l.startsWith(`| ${id} |`));

test('verify: a replayed publish has nothing to adopt', () => {
  const dir = published();
  const r = verify(dir);
  assert.equal(r.status, 0, both(r));
  assert.ok(r.stdout.includes('nothing to adopt — every adopt row is published (D-2)'), both(r));
  assert.ok(r.stdout.includes('already adopted PAY-8 (E1-3)'), both(r));
  assert.deepEqual(readJson(path.join(dir, OUT_REL)).adopt, []);
  const inconsistent = (fn) => {
    const d = scratch();
    fs.cpSync(dir, d, { recursive: true });
    fs.rmSync(path.join(d, PENDING_REL), { recursive: true });
    fn(d);
    const x = verify(d);
    assert.equal(x.status, 1, both(x));
    assert.ok(x.stderr.includes('inconsistent receipt PAY-10'), both(x));
  };
  inconsistent((d) => {
    edit(d, BACKLOG, (md) => md.split('\n').filter((l) => !l.startsWith('| E1-4 |')).join('\n'));
    edit(d, ADOPTION, (md) => md.split('\n').filter((l) => !l.startsWith('| E1-4 |')).join('\n'));
  });
  inconsistent((d) => edit(d, STAGE_REL, (md) => md.replace('| PAY-10 | 10010 | E1-4 | D-2 |', '| PAY-10 | 10099 | E1-4 | D-2 |')));
  inconsistent((d) => edit(d, STAGE_REL, (md) => md.replace('| PAY-10 | 10010 | E1-4 | D-2 |', '| PAY-10 | 10010 | E1-9 | D-2 |')));
});

test('build: writes the rows, the Epic binding, the recomputed Pts, adoption.md rows and the receipt', async () => {
  const { parseBacklog } = await import('../backlog-check.mjs');
  const installed = (dir) => ['.agents/backlog.md', '.agents/backlog/E1-payments.md', ADOPTION, STAGE_REL].map((f) => read(path.join(dir, f)));
  const dir0 = staged();
  const before = installed(dir0);
  const { dir, pend, r } = built();
  assert.equal(r.status, 0, both(r));
  assert.ok(r.stdout.includes('note: closing audit E2-1 [audit:security] — add E1-4 to Depends on (Phase 3)'), both(r));
  assert.ok(r.stdout.includes('build: 2 Task(s) added (E1-3, E1-4), E1 bound to PAY-7'), both(r));
  assert.deepEqual(installed(dir), before);
  const md = read(path.join(pend, 'backlog.md'));
  assert.equal(taskLine(md, 'E1-3'), '| E1-3 | E1 | Checkout retries | story | H | 8 | — | — | — | MUST | — | R-1 | WIP | PAY-8 | — |');
  assert.equal(taskLine(md, 'E1-4'), '| E1-4 | E1 | Show the retry count | story | M | 4 | E1-3 | — | — | MUST | — | — | TODO | PAY-10 | — |');
  assert.ok(md.indexOf('| E1-4 |') < md.indexOf('| E2-1 |'));
  const e1 = parseBacklog(md).epics.find((e) => e.id === 'E1');
  assert.deepEqual([e1.pts, e1.jira], [24, 'PAY-7']);
  const fields = (m, id) => { const t = parseBacklog(m).tasks.find((x) => x.id === id); return [t.title, t.type, t.size, t.pts, t.deps, t.scope, t.traces, t.status, t.jira]; };
  assert.deepEqual(fields(md, 'E1-3'), ['Checkout retries', 'story', 'H', 8, [], 'MUST', ['R-1'], 'WIP', 'PAY-8']);
  assert.deepEqual(fields(md, 'E1-4'), ['Show the retry count', 'story', 'M', 4, ['E1-3'], 'MUST', [], 'TODO', 'PAY-10']);
  const epic = read(path.join(pend, 'backlog/E1-payments.md'));
  assert.ok(epic.includes('\n## E1-3 — Checkout retries\n**Summary:** Checkout retries\n'), epic);
  assert.ok(epic.includes('\n## E1-4 — Show the retry count\n**Summary:** Show the retry count\n'), epic);
  const adoption = read(path.join(pend, 'backlog/adoption.md'));
  assert.ok(adoption.includes('| E1-3 | PAY-8 | 2026-12-15 |\n| E1-4 | PAY-10 | 2026-12-15 |'), adoption);
  const receipt = read(path.join(pend, 'backlog/adoption/PAY-7.md'));
  assert.ok(receipt.includes('**Published:** D-2\n'), receipt);
  assert.ok(receipt.endsWith('|-----|----|-----|-----|\n| PAY-8 | 10008 | E1-3 | D-2 |\n| PAY-10 | 10010 | E1-4 | D-2 |\n| PAY-7 | 10007 | E1 | D-2 |\n'), receipt);
  assert.equal(rows(receipt).get('PAY-8').Task, 'E1-3');
  const again = build(dir);
  assert.equal(again.status, 1, both(again));
  assert.ok(again.stderr.includes('candidate already built — rebuild from a fresh copy'), both(again));
  // A 13-column Task table (no Relates / Chain): the rows follow the candidate's own header.
  const narrow = (m) => {
    const t = m.split('\n');
    const h = t.findIndex((l) => l.startsWith('| ID | Epic | Task'));
    for (let i = h; i < t.length && t[i].startsWith('|'); i += 1) { const c = cells(t[i]); c.splice(7, 2); t[i] = `| ${c.join(' | ')} |`; }
    return t.join('\n');
  };
  const n = built(FILLED(), { prepare: (_d, p) => edit(p, 'backlog.md', narrow) });
  assert.equal(n.r.status, 0, both(n.r));
  const nmd = read(path.join(n.pend, 'backlog.md'));
  assert.equal(taskLine(nmd, 'E1-4'), '| E1-4 | E1 | Show the retry count | story | M | 4 | E1-3 | MUST | — | — | TODO | PAY-10 | — |');
  assert.deepEqual(fields(nmd, 'E1-4'), ['Show the retry count', 'story', 'M', 4, ['E1-3'], 'MUST', [], 'TODO', 'PAY-10']);
});

test('build: a new Epic goes before Quality & upkeep', async () => {
  const { parseBacklog, QUALITY_MARKERS } = await import('../backlog-check.mjs');
  let text = FILLED().replace('**Local Epic:** E1', '**Local Epic:** new').replace('**New Epic:** —', '**New Epic:** Checkout · Outcome: shoppers finish a failed checkout · Key assumption: a retry recovers most failures');
  text = setRow(setRow(text, 'PAY-8', { Epic: 'new' }), 'PAY-10', { Epic: 'new' });
  const { pend, r } = built(text);
  assert.equal(r.status, 0, both(r));
  const md = read(path.join(pend, 'backlog.md'));
  const b = parseBacklog(md);
  assert.deepEqual(b.epics.map((e) => e.id), ['E1', 'E3', 'E2']);
  const e3 = b.epics.find((e) => e.id === 'E3');
  assert.deepEqual([e3.title, e3.pts, e3.jira], ['Checkout', 12, 'PAY-7']);
  const tasks = b.tasks.filter((t) => t.epic === 'E3');
  assert.deepEqual(tasks.map((t) => [t.id, t.deps]), [['E3-1', []], ['E3-2', ['E3-1']]]);
  for (const t of tasks) {
    assert.equal(t.withdrawn, false);
    assert.ok(!Object.keys(QUALITY_MARKERS).some((m) => t.title.includes(`[${m}]`)), t.title);
  }
  const file = read(path.join(pend, 'backlog/E3-checkout.md'));
  assert.ok(file.startsWith('# E3 — Checkout\n'), file);
  assert.ok(file.includes('## E3-1 — Checkout retries\n') && file.includes('## E3-2 — Show the retry count\n'), file);
});

test('build: refuses a staging file changed since verify', () => {
  const { dir, pend, r } = built(FILLED(), { prepare: (d) => edit(d, STAGE_REL, (md) => md.replace('| unplanned |', '| unplanneD |')) });
  assert.equal(r.status, 1, both(r));
  assert.ok(r.stderr.includes('staging file changed since verify — run verify again (delete .agents/.pending-update/ first)'), both(r));
  assert.equal(read(path.join(pend, 'backlog.md')), read(path.join(dir, BACKLOG)));
  fs.rmSync(pend, { recursive: true });
  assert.equal(verify(dir).status, 0, 'the restart the refusal names works');
  const d2 = built(FILLED(), {
    prepare: (d) => edit(d, OUT_REL, (j) => { const o = JSON.parse(j); o.inventory = o.inventory.filter((x) => x.key !== 'PAY-12'); return JSON.stringify(o); }),
  });
  assert.equal(d2.r.status, 1, both(d2.r));
  assert.ok(d2.r.stderr.includes('stage and verified result differ: PAY-12'), both(d2.r));
  assert.equal(read(path.join(d2.pend, 'backlog.md')), read(path.join(d2.dir, BACKLOG)));
  assert.ok(!fs.existsSync(path.join(d2.pend, 'backlog/adoption/PAY-7.md')) || read(path.join(d2.pend, 'backlog/adoption/PAY-7.md')) === FILLED());
});

test('build: a second batch goes into the Epic the first batch declared and depends on its published rows', async () => {
  const { parseBacklog } = await import('../backlog-check.mjs');
  let text = FILLED().replace('**Local Epic:** E1', '**Local Epic:** new').replace('**New Epic:** —', '**New Epic:** Checkout · Outcome: shoppers finish a failed checkout · Key assumption: a retry recovers most failures');
  text = setRow(setRow(text, 'PAY-8', { Epic: 'new' }), 'PAY-10', { Epic: 'new' });
  const dir = published(text);
  edit(dir, STAGE_REL, (t) => setRow(t, 'PAY-12', { Disposition: 'adopt', Title: 'Gift wrap', Epic: 'new', Type: 'story', Size: 'M', Scope: 'MUST', 'Depends on': 'PAY-8', Reason: '—' }));
  const c = check(dir, path.join(dir, STAGE_REL));
  assert.equal(c.status, 0, both(c));
  const v = verify(dir, { batches: batchOf([...batchIssues(), ...memberIssues().filter((i) => i.key === 'PAY-12')]) });
  assert.equal(v.status, 0, both(v));
  const pend = candidateSet(dir);
  const r = run('build', '--root', dir, '--stage', path.join(dir, STAGE_REL), '--verified', path.join(dir, OUT_REL),
    '--candidate', pend, '--on', '2026-12-16', '--dn', 'D-3');
  assert.equal(r.status, 0, both(r));
  const b = parseBacklog(read(path.join(pend, 'backlog.md')));
  assert.deepEqual(b.epics.map((e) => e.id), ['E1', 'E3', 'E2']);
  assert.deepEqual(b.tasks.filter((t) => t.epic === 'E3').map((t) => [t.id, t.deps]), [['E3-1', []], ['E3-2', ['E3-1']], ['E3-3', ['E3-1']]]);
});

test('stage: a published adopt row stays adopted when its issue closes or leaves the slice', () => {
  const dir = published();
  const file = path.join(dir, STAGE_REL);
  const closed = pick(children(), 'PAY-8', (i) => ({ ...i, status: STATUS.done }));
  let r = stageWith(dir, closed);
  assert.equal(r.status, 0, both(r));
  let rs = rows(read(file));
  assert.deepEqual([rs.get('PAY-8').Rule, rs.get('PAY-8').Disposition, rs.get('PAY-8').Task], ['done', 'adopt', 'E1-3']);
  r = check(dir, file);
  assert.equal(r.status, 0, both(r));
  r = stageWith(dir, closed.filter((i) => i.key !== 'PAY-10'));
  assert.equal(r.status, 0, both(r));
  rs = rows(read(file));
  assert.deepEqual([rs.get('PAY-10').Rule, rs.get('PAY-10').Disposition, rs.get('PAY-10').Task], ['left the slice', 'adopt', 'E1-4']);
  r = check(dir, file);
  assert.equal(r.status, 0, both(r));
});

test('build: refuses an Epic bound to another key and a slice key bound to another Epic', () => {
  const a = built(FILLED(), { prepare: (_d, p) => edit(p, 'backlog.md', (md) => setJira(md, 'E1', 'PAY-99')) });
  assert.equal(a.r.status, 1, both(a.r));
  assert.ok(a.r.stderr.includes('E1 is bound to PAY-99, not PAY-7'), both(a.r));
  const b = built(FILLED(), { prepare: (_d, p) => edit(p, 'backlog.md', (md) => setJira(md, 'E2', 'PAY-7')) });
  assert.equal(b.r.status, 1, both(b.r));
  assert.ok(b.r.stderr.includes('PAY-7 already binds E2'), both(b.r));
});

// ---------------------------------------------------------------------------------------------
// bound
// ---------------------------------------------------------------------------------------------

test('bound: lists the published Task and Epic bindings', () => {
  const dir = published();
  const r = run('bound', '--root', dir, '--json');
  assert.equal(r.status, 0, both(r));
  assert.deepEqual(JSON.parse(r.stdout), {
    tasks: [{ key: 'PAY-8', id: '10008', task: 'E1-3' }, { key: 'PAY-10', id: '10010', task: 'E1-4' }],
    epics: [{ key: 'PAY-7', id: '10007', epic: 'E1' }],
  });
  const none = run('bound', '--root', copy(), '--json');
  assert.equal(none.status, 0, both(none));
  assert.deepEqual(JSON.parse(none.stdout), { tasks: [], epics: [] });
  fs.writeFileSync(path.join(dir, '.agents/backlog/adoption/PAY-60.md'), '# Adoption stage: PAY-60\n\nno table\n');
  const bad = run('bound', '--root', dir, '--json');
  assert.equal(bad.status, 1, both(bad));
  assert.ok(bad.stderr.includes('unreadable receipt .agents/backlog/adoption/PAY-60.md'), both(bad));
});
