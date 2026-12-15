// Tests of the discovery coverage gate (#528): backlog-coverage.mjs on scratch copies of the
// fixtures/backlog-coverage project. Every case spawns the real CLI; expected gaps are literals.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(HERE, '../../..');
const SCRIPT = path.join(ROOT, '.claude/lib/backlog-coverage.mjs');
const CHECKER = path.join(ROOT, '.claude/lib/backlog-check.mjs');
const FIX = path.join(HERE, 'fixtures/backlog-coverage');

const BACKLOG = '.agents/backlog.md';
const E1 = '.agents/backlog/E1-shop.md';
const PRD = 'docs/PRD.md';
const DISC = 'docs/discovery.md';

function copy() {
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'backlogcoverage-')));
  fs.cpSync(FIX, dir, { recursive: true });
  return dir;
}
function edit(dir, rel, from, to) {
  const p = path.join(dir, rel);
  const text = fs.readFileSync(p, 'utf8');
  assert.ok(text.includes(from), `${rel} lacks ${JSON.stringify(from)}`);
  fs.writeFileSync(p, text.replace(from, to));
}
const structure = (dir) => edit(dir, BACKLOG, '**Detail:** full', '**Detail:** structure');
const outOfScope = (dir, ...lines) => edit(dir, BACKLOG, '## Consciously out of scope\n', `## Consciously out of scope\n${lines.map((l) => `${l}\n`).join('')}`);
const designRow = (design, status, screen, serves) => `| \`${design}\` | 9a1b2c3d4e5f | ${status} | ${screen} | ${serves} | — |`;
const addDesignRow = (dir, row) => edit(dir, DISC, '| current | Legacy cart | — | — |\n', `| current | Legacy cart | — | — |\n${row}\n`);
function addTask(dir, id, title, traces, criterion, { type = 'story' } = {}) {
  edit(dir, BACKLOG, '| R-4, BR-3, FL-2.A1 | TODO | — | — |\n',
    `| R-4, BR-3, FL-2.A1 | TODO | — | — |\n| ${id} | E1 | ${title} | ${type} | M | 4 | E1-1 | MUST | — | ${traces} | TODO | — | — |\n`);
  if (criterion === null) return;
  fs.appendFileSync(path.join(dir, E1), `\n## ${id} — ${title}\n**Summary:** ${title}.\n**Goal:** g.\n**In scope:** s.\n**Out of scope:** o.\n### Acceptance criteria\n- **${id}.AC1** — ${criterion}\n`);
}
const run = (dir, ...flags) => spawnSync(process.execPath, [SCRIPT, '--root', dir, ...flags], { encoding: 'utf8' });
function json(res) {
  assert.ok(res.stdout.trim() !== '', `no stdout; stderr: ${res.stderr}`);
  return JSON.parse(res.stdout);
}
const keys = (out) => out.gaps.map((g) => `${g.kind} ${g.key}`).sort();

test('green fixture: no gap and exit 0', () => {
  const dir = copy();
  assert.equal(fs.existsSync(path.join(dir, '.agents/sources')), false);
  const res = run(dir, '--json');
  const out = json(res);
  assert.equal(res.status, 0, res.stdout + res.stderr);
  assert.deepEqual(out.gaps, []);
  assert.deepEqual(out.cite['E1-2'], ['BR-1', 'BR-2', 'R-2', 'R-3']);
  assert.deepEqual(out.cite['E1-3'], ['R-5']);
  assert.ok(!keys(out).includes('rule BR-1'));
  const chk = spawnSync(process.execPath, [CHECKER, '--root', dir], { encoding: 'utf8' });
  assert.equal(chk.status, 0, chk.stdout + chk.stderr);
});

test('a structure cut with summaries and no criteria raises no cite gap', () => {
  const dir = copy();
  structure(dir);
  for (const rel of [E1, '.agents/backlog/E0-foundation.md']) {
    const p = path.join(dir, rel);
    fs.writeFileSync(p, fs.readFileSync(p, 'utf8').replace(/### Acceptance criteria\n(- \*\*.*\n)+/g, ''));
  }
  assert.ok(!fs.readFileSync(path.join(dir, E1), 'utf8').includes('.AC1'));
  const res = run(dir, '--json');
  const out = json(res);
  assert.equal(res.status, 0, res.stdout);
  assert.deepEqual(out.gaps, []);
  assert.deepEqual(out.cite['E1-2'], ['BR-1', 'BR-2', 'R-2', 'R-3']);
});

const dropBr3 = (dir) => edit(dir, BACKLOG, '| R-4, BR-3, FL-2.A1 |', '| R-4, FL-2.A1 |');

test('a business rule no Task carries is a rule gap and exit 1', () => {
  const dir = copy();
  dropBr3(dir);
  const res = run(dir, '--json');
  assert.equal(res.status, 1);
  assert.ok(keys(json(res)).includes('rule BR-3'));
});

test('an excluded business rule clears the rule gap', () => {
  const dir = copy();
  dropBr3(dir);
  outOfScope(dir, '- BR-3 — a manual mail desk process');
  const res = run(dir, '--json');
  const out = json(res);
  assert.equal(res.status, 0, res.stdout);
  assert.deepEqual(out.excluded.map((x) => x.key), ['BR-3']);
});

test('an exclusion of an unknown, withdrawn, non-excludable or reasonless id is an exclusion gap', () => {
  const dir = copy();
  outOfScope(dir, '- BR-9 — x', '- BR-4 — x', '- R-1 — x', '- FL-1.A2 — x', '- BR-1');
  const res = run(dir, '--json');
  assert.equal(res.status, 1);
  assert.deepEqual(keys(json(res)), ['exclusion BR-1', 'exclusion BR-4', 'exclusion BR-9', 'exclusion FL-1.A2', 'exclusion R-1']);
});

test('a PRD non-goal without its carrier line is a non-goal gap', () => {
  const dir = copy();
  edit(dir, BACKLOG, '- non-goal (PRD §4: Gift cards)\n', '');
  let out = json(run(dir, '--json'));
  assert.deepEqual(keys(out), ['non-goal Gift cards']);
  edit(dir, PRD, '- Wish lists shared with friends — because lists stay private\n',
    '- Wish lists shared with friends — because lists stay private\n- Login (SSO) — because accounts are out of slice 1\n');
  outOfScope(dir, '- non-goal (PRD §4: Login (SSO)) — PRD');
  out = json(run(dir, '--json'));
  assert.ok(!keys(out).includes('non-goal Login (SSO)'), keys(out).join(', '));
  assert.deepEqual(keys(out), ['non-goal Gift cards']);
});

test('a feeding screen no Task serves is a screen gap; Screen actions and the Design field carry', () => {
  const dir = copy();
  addDesignRow(dir, designRow('.agents/specs/design/Ready/shop/Wishlist.html', 'target', 'Wishlist', '—'));
  const res = run(dir, '--json');
  assert.equal(res.status, 1);
  assert.deepEqual(keys(json(res)), ['screen Wishlist']);
});

test('two design rows of one screen are one key, carried by either row', () => {
  const mobile = designRow('.agents/specs/design/Ready/shop/BasketMobile.html', 'target', 'Basket', '—');
  const after = copy();
  addDesignRow(after, mobile);
  assert.deepEqual(keys(json(run(after, '--json'))), []);
  const before = copy();
  edit(before, DISC, '| `.agents/specs/design/Ready/shop/Basket.html`', `${mobile}\n| \`.agents/specs/design/Ready/shop/Basket.html\``);
  assert.deepEqual(keys(json(run(before, '--json'))), []);
  const neither = copy();
  addDesignRow(neither, mobile);
  edit(neither, DISC, '| target | Basket | FL-1.A1 |', '| target | Basket | — |');
  assert.deepEqual(keys(json(run(neither, '--json'))), ['screen Basket']);
});

test('an identical Figma frame URL in the design row and the tie carries the screen', () => {
  const dir = copy();
  const url = 'https://www.figma.com/design/AbC123/Shop?node-id=7-8';
  addDesignRow(dir, `| ${url} | — | target | Wrap | — | — |`);
  edit(dir, E1, '**Out of scope:** saved favourites.\n', `**Out of scope:** saved favourites.\n**Mockups:** ${url}\n`);
  const out = json(run(dir, '--json'));
  assert.ok(!keys(out).includes('screen Wrap'), keys(out).join(', '));
  assert.deepEqual(keys(out), []);
});

test('a fenced example table and a quoted Design field are not read', () => {
  const dir = copy();
  const ghost = ['```', '## Designs', '', '| Design | sha12 | Status | Screen | Serves | States seen |', '|---|---|---|---|---|---|',
    designRow('x.html', 'target', 'Ghost', '—'), '```', ''].join('\n');
  edit(dir, DISC, '## Designs\n', `${ghost}\n## Designs\n`);
  addDesignRow(dir, designRow('.agents/specs/design/Ready/shop/Wishlist.html', 'target', 'Wishlist', '—'));
  edit(dir, PRD, 'Traces: FL-1.A1\n', 'Traces: FL-1.A1 · Quote: "Design: .agents/specs/design/Ready/shop/Wishlist.html#Wishlist"\n');
  const out = json(run(dir, '--json'));
  assert.ok(!keys(out).includes('screen Ghost'));
  assert.deepEqual(keys(out), ['screen Wishlist']);
});

test('a screen carried only by an admitted mockup tie is carried; a rejected tie is not', () => {
  const dir = copy();
  edit(dir, DISC, '| target | Basket | FL-1.A1 |', '| target | Basket | — |');
  edit(dir, E1, '**Out of scope:** saved favourites.\n', '**Out of scope:** saved favourites.\n**Mockups:** .agents/specs/design/Ready/shop/Basket.html\n');
  assert.deepEqual(keys(json(run(dir, '--json'))), []);
  const nope = copy();
  addDesignRow(nope, designRow('.agents/specs/design/Ready/shop/Nope.html', 'target', 'Nope', '—'));
  edit(nope, E1, '**Out of scope:** saved favourites.\n', '**Out of scope:** saved favourites.\n**Mockups:** .agents/specs/design/Ready/shop/Nope.html\n');
  assert.deepEqual(keys(json(run(nope, '--json'))), ['screen Nope']);
});

test('a current design row feeds only in an extension project', () => {
  const dir = copy();
  edit(dir, DISC, '**Project type:** greenfield product', '**Project type:** existing codebase extension');
  assert.deepEqual(keys(json(run(dir, '--json'))), ['screen Legacy cart']);
});

const stripR3 = (dir) => edit(dir, E1, 'the basket keeps its items (R-3, BR-2)', 'the basket keeps its items');

test('a missing cite is a criterion gap under full and with --criteria, never under structure', () => {
  const dir = copy();
  stripR3(dir);
  let res = run(dir, '--json');
  assert.equal(res.status, 1);
  assert.deepEqual(keys(json(res)), ['criterion BR-2', 'criterion R-3']);
  structure(dir);
  res = run(dir, '--json');
  const out = json(res);
  assert.equal(res.status, 0, res.stdout);
  assert.deepEqual(out.gaps, []);
  assert.ok(out.cite['E1-2'].includes('R-3'));
  assert.deepEqual(keys(json(run(dir, '--criteria', '--json'))), ['criterion BR-2', 'criterion R-3']);
});

test('an activity no requirement delivers needs its FL-n.Ak cite', () => {
  const dir = copy();
  edit(dir, PRD, '## 4. Scope\n', '## 3. Goals\n\n- **G-1** — Shoppers buy online.\n\n## 4. Scope\n');
  edit(dir, PRD, '- **R-5** — WHEN', '- **R-5** — (withdrawn) WHEN');
  edit(dir, BACKLOG, '| R-5, FL-1.A3 |', '| FL-1.A3 |');
  edit(dir, E1, 'the order confirmation shows (R-5)', 'the order confirmation shows');
  assert.deepEqual(keys(json(run(dir, '--json'))), ['criterion FL-1.A3']);
  edit(dir, E1, 'the order confirmation shows', 'the order confirmation shows (FL-1.A3)');
  assert.deepEqual(keys(json(run(dir, '--json'))), []);
});

test('a whole-flow requirement over two activities needs a cite on each carrying Task', () => {
  const dir = copy();
  edit(dir, DISC, '## Business rules\n', '### FL-3 — Return\n\n**Critical:** yes\n\n- **FL-3.A1** — Send back\n- **FL-3.A2** — Get refund\n\n## Business rules\n');
  fs.appendFileSync(path.join(dir, PRD), '\n- **R-6** — WHEN a shopper returns an item, the system shall refund it. Traces: FL-3\n');
  addTask(dir, 'E1-5', 'Send back an item', 'R-6, FL-3.A1', 'Given an order, when the shopper sends an item back, then the return is logged (R-6)');
  addTask(dir, 'E1-6', 'Refund a return', 'R-6, FL-3.A2', 'Given a logged return, when it arrives, then the refund is paid');
  const out = json(run(dir, '--json'));
  assert.deepEqual(keys(out), ['criterion FL-3.A2']);
  assert.match(out.gaps[0].need, /E1-6/);
});

test('one activity split over two Tasks is settled by one citing criterion', () => {
  const dir = copy();
  addTask(dir, 'E1-9', 'Pay with a saved card', 'R-2, FL-1.A2', 'Given a saved card, when the shopper pays, then the card is charged');
  const res = run(dir, '--json');
  assert.equal(res.status, 0, res.stdout);
  assert.ok(!keys(json(res)).includes('criterion FL-1.A2'));
});

test("a prose-only Exceptions line is an exception gap", () => {
  const dir = copy();
  edit(dir, DISC, 'Exceptions: a bounced receipt email is retried once (BR-3).', 'Exceptions: a bounced email is retried once.');
  assert.deepEqual(keys(json(run(dir, '--json'))), ['exception FL-2']);
});

test('an Exceptions line stating none is no gap', () => {
  for (const none of ['Exceptions: none.', 'Exceptions: None', 'Exceptions: NONE.']) {
    const dir = copy();
    edit(dir, DISC, 'Exceptions: a bounced receipt email is retried once (BR-3).', none);
    const res = run(dir, '--json');
    assert.equal(res.status, 0, res.stdout);
    assert.ok(!keys(json(res)).includes('exception FL-2'), none);
  }
  const prose = copy();
  edit(prose, DISC, 'Exceptions: a bounced receipt email is retried once (BR-3).', 'Exceptions: none known yet.');
  assert.deepEqual(keys(json(run(prose, '--json'))), ['exception FL-2']);
});

test('a withdrawn id on an Exceptions line adds no obligation', () => {
  const dir = copy();
  edit(dir, DISC, 'Exceptions: a bounced receipt email is retried once (BR-3).', 'Exceptions: a bounced email is retried once (BR-3); free gift wrap (BR-4).');
  const res = run(dir, '--json');
  const k = keys(json(res));
  assert.equal(res.status, 0, res.stdout);
  assert.ok(!k.includes('criterion BR-4') && !k.includes('exception FL-2'));
});

test("a non-critical flow's exception id without a citing criterion is a criterion gap", () => {
  const dir = copy();
  edit(dir, E1, 'it is sent once more (BR-3)', 'it is sent once more');
  assert.deepEqual(keys(json(run(dir, '--json'))), ['criterion BR-3']);
});

test('a wrapped Exceptions line carries the ids on its continuation lines', () => {
  const dir = copy();
  edit(dir, DISC, 'Exceptions: a failed payment leaves the basket intact (BR-2).', 'Exceptions: a failed payment leaves the basket\n  intact (BR-2).');
  edit(dir, DISC, 'Exceptions: a bounced receipt email is retried once (BR-3).', 'Exceptions: a full mailbox is reported (R-4);\n  a bounced receipt email is retried once (BR-3).');
  edit(dir, E1, 'it is sent once more (BR-3)', 'it is sent once more');
  const res = run(dir, '--json');
  assert.deepEqual(keys(json(res)), ['criterion BR-3']);
  assert.equal(res.status, 1, res.stdout);
  const bold = copy();
  edit(bold, DISC, 'Exceptions: a bounced receipt email is retried once (BR-3).', 'Exceptions: a full mailbox is reported (R-4);\n**a bounced receipt email** is retried once (BR-3).');
  edit(bold, E1, 'it is sent once more (BR-3)', 'it is sent once more');
  assert.deepEqual(keys(json(run(bold, '--json'))), ['criterion BR-3']);
});

function outsideOnly(dir) {
  edit(dir, BACKLOG, '| R-2, R-3, FL-1.A2 |', '| R-2, FL-1.A2 |');
  edit(dir, BACKLOG, '|----|-------|------|-----------|--------------|--------|-------|\n',
    '|----|-------|------|-----------|--------------|--------|-------|\n| X-1 | payments-team | refund on failure | E1-2 | — | R-3 | — |\n');
}

test('an obligation only an outside row carries is a criterion gap at the cut', () => {
  const dir = copy();
  structure(dir);
  outsideOnly(dir);
  const res = run(dir, '--json');
  assert.equal(res.status, 1);
  assert.ok(keys(json(res)).includes('criterion R-3'));
});

test('a Task with no supporting trace is unsupported; architecture-only and quality Tasks are supported', () => {
  const dir = copy();
  addTask(dir, 'E1-7', 'Polish the footer', '—', null);
  addTask(dir, 'E1-8', '[audit:security] Run /audit-security', '—', null, { type: 'tech' });
  assert.deepEqual(keys(json(run(dir, '--json'))), ['unsupported E1-7']);
});

test('a PRD or Ref path under .agents/sources exits 2 before opening it', () => {
  const dirs = [];
  const prep = () => {
    const dir = copy();
    fs.mkdirSync(path.join(dir, '.agents/sources'));
    const notes = path.join(dir, '.agents/sources/notes.md');
    fs.writeFileSync(notes, '# secret notes\n');
    fs.chmodSync(notes, 0o000);
    dirs.push(notes);
    return dir;
  };
  const refused = (res) => {
    assert.equal(res.status, 2, res.stdout + res.stderr);
    assert.match(res.stderr, /\.agents\/sources/);
    assert.doesNotMatch(res.stderr, /EACCES/);
  };
  try {
    const ref = prep();
    edit(ref, BACKLOG, '| R-1, FL-1.A1 | TODO | — | — |', '| R-1, FL-1.A1 | TODO | — | .agents/sources/notes.md |');
    refused(run(ref, '--json'));
    const link = prep();
    fs.symlinkSync('../.agents/sources/notes.md', path.join(link, 'docs/link.md'));
    edit(link, BACKLOG, '| R-1, FL-1.A1 | TODO | — | — |', '| R-1, FL-1.A1 | TODO | — | docs/link.md |');
    refused(run(link, '--json'));
    const prd = prep();
    refused(run(prd, '--prd', '.agents/sources/notes.md', '--json'));
    const disc = prep();
    fs.rmSync(path.join(disc, DISC));
    fs.symlinkSync('../.agents/sources/notes.md', path.join(disc, DISC));
    refused(run(disc, '--json'));
    // A symlinked --root: a PRD path that climbs out of it is checked where the reader opens it.
    const real = prep();
    const parent = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'backlogcoverage-link-')));
    fs.symlinkSync(real, path.join(parent, 'proj'));
    fs.symlinkSync(path.join(real, '.agents/sources/notes.md'), path.join(parent, 'prd.md'));
    refused(spawnSync(process.execPath, [SCRIPT, '--root', path.join(parent, 'proj'), '--prd', '../prd.md', '--json'], { encoding: 'utf8' }));
  } finally {
    for (const f of dirs) fs.chmodSync(f, 0o644);
  }
});

test('a legacy backlog exits 2 with the checker\'s message', () => {
  const dir = copy();
  fs.writeFileSync(path.join(dir, BACKLOG), '# Backlog\n\n## Work packages\n\n| WP | Dependencies |\n|---|---|\n| WP-1 | — |\n');
  const res = run(dir, '--json');
  assert.equal(res.status, 2);
  assert.match(res.stderr, /legacy WP backlog/);
});

test('without docs/discovery.md the rule, screen and exception kinds are skipped', () => {
  const dir = copy();
  fs.rmSync(path.join(dir, DISC));
  const out = json(run(dir, '--json'));
  const skipped = out.skipped.map((s) => s.what);
  for (const what of ['rule', 'screen', 'exception']) assert.ok(skipped.includes(what), `skipped lacks ${what}`);
  assert.deepEqual(out.gaps.filter((g) => ['rule', 'screen', 'exception'].includes(g.kind)), []);
});

test('text mode prints one gap line per gap and the count', () => {
  const dir = copy();
  dropBr3(dir);
  const res = run(dir);
  assert.equal(res.status, 1);
  assert.ok(res.stdout.includes('gap: rule BR-3 — '), res.stdout);
  assert.ok(res.stdout.includes('backlog-coverage: '));
});

test('--cut checks carriers only, whatever the header says', () => {
  const cited = copy();
  stripR3(cited);
  const res = run(cited, '--cut', '--json');
  assert.equal(res.status, 0, res.stdout);
  assert.ok(!keys(json(res)).includes('criterion R-3'));
  const outside = copy();
  outsideOnly(outside);
  assert.ok(keys(json(run(outside, '--cut', '--json'))).includes('criterion R-3'));
});

test('a bad flag or --criteria with --cut is a usage error', () => {
  const dir = copy();
  let res = run(dir, '--nope');
  assert.equal(res.status, 2);
  assert.match(res.stderr, /usage/);
  res = run(dir, '--criteria', '--cut');
  assert.equal(res.status, 2);
  assert.match(res.stderr, /usage/);
});

// Adoption (#468): a Task adopted with client-owned criteria carries no local criterion to cite.
const ADOPTION_MD = fs.readFileSync(path.join(HERE, 'fixtures/adoption/client/.agents/backlog/adoption.md'), 'utf8');
/** Bind `task` to `key` in its Jira cell, record it in adoption.md (criteria client) and make the plan owner local. */
function adopt(dir, task, key) {
  const p = path.join(dir, BACKLOG);
  const lines = fs.readFileSync(p, 'utf8').split('\n');
  const i = lines.findIndex((l) => l.startsWith(`| ${task} |`));
  assert.ok(i >= 0, `no row ${task}`);
  const cells = lines[i].split('|');
  assert.equal(cells[cells.length - 3].trim(), '—', `${task} Jira cell is not empty`);
  cells[cells.length - 3] = ` ${key} `;
  lines[i] = cells.join('|');
  fs.writeFileSync(p, lines.join('\n'));
  fs.writeFileSync(path.join(dir, '.agents/backlog/adoption.md'), ADOPTION_MD.replace('| E1-1 | PAY_CORE-3 | 2026-12-01 |', `| ${task} | ${key} | 2026-12-01 |`));
  fs.mkdirSync(path.join(dir, '.claude'), { recursive: true });
  fs.writeFileSync(path.join(dir, '.claude/project-profile.json'), JSON.stringify({ workflow: { backlog_source: 'local' } }));
}
const BR1_WARNING = 'BR-1 carried by client-owned criteria of PAY-2 — not checked locally';

test('a criterion obligation carried only by a client-criteria adopted Task warns, not a gap', () => {
  const dir = copy();
  adopt(dir, 'E1-2', 'PAY-2');
  const res = run(dir);
  assert.equal(res.status, 0, res.stdout + res.stderr);
  assert.match(res.stdout, /backlog-coverage: 0 gap\(s\)/);
  assert.ok(res.stdout.includes(`warning: ${BR1_WARNING}`), res.stdout);
  assert.ok(!/^cite: E1-2 /m.test(res.stdout), res.stdout);
  const out = json(run(dir, '--json'));
  assert.ok(out.warnings.includes(BR1_WARNING), JSON.stringify(out.warnings));
  assert.equal('E1-2' in out.cite, false);
});

test('a local holder citing the obligation clears the client-criteria warning', () => {
  const dir = copy();
  adopt(dir, 'E1-2', 'PAY-2');
  addTask(dir, 'E1-5', 'Check limits', 'BR-1', 'Given BR-1 applies, when a payment is made, then BR-1 holds.');
  const res = run(dir);
  assert.equal(res.status, 0, res.stdout + res.stderr);
  assert.ok(!res.stdout.includes('BR-1 carried by'), res.stdout);
});

test('a trace-level gap stays a gap with an adopted Task present', () => {
  const gapLines = (adopted) => {
    const dir = copy();
    edit(dir, BACKLOG, '| R-2, R-3, FL-1.A2 |', '| R-3, FL-1.A2 |');
    if (adopted) adopt(dir, 'E1-2', 'PAY-2');
    const res = run(dir);
    assert.equal(res.status, 1, res.stdout + res.stderr);
    return res.stdout.split('\n').filter((l) => l.startsWith('gap: '));
  };
  const plain = gapLines(false);
  assert.ok(plain.length > 0);
  assert.deepEqual(gapLines(true), plain);
});

test('without adoption.md the JSON has exactly the four keys', () => {
  assert.deepEqual(Object.keys(json(run(copy(), '--json'))).sort(), ['cite', 'excluded', 'gaps', 'skipped']);
});

test('an adoption.md resolving under .agents/sources is refused before any read', () => {
  const dir = copy();
  fs.mkdirSync(path.join(dir, '.agents/sources'));
  fs.writeFileSync(path.join(dir, '.agents/sources/a.md'), ADOPTION_MD);
  fs.symlinkSync(path.join(dir, '.agents/sources/a.md'), path.join(dir, '.agents/backlog/adoption.md'));
  const res = run(dir, '--json');
  assert.equal(res.status, 2, res.stdout + res.stderr);
  assert.match(res.stderr, /\.agents\/backlog\/adoption\.md/);
});

test('an invalid adoption.md on a keyed holder is a gap, not a green report', () => {
  const dir = copy();
  adopt(dir, 'E1-2', 'PAY-2');
  edit(dir, '.agents/backlog/adoption.md', '**Order author:** Dev Lead\n', '');
  const res = run(dir);
  assert.equal(res.status, 1, res.stdout + res.stderr);
  assert.ok(res.stdout.split('\n').some((l) => l.startsWith('gap: ') && l.includes('E1-2') && l.includes('adoption.md is invalid — adoption.md line 0: ')), res.stdout);
  assert.ok(!res.stdout.includes('BR-1 carried by'), res.stdout);
});
