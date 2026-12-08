// Unit tests of .claude/lib/discover-coverage.mjs (plan, filter, record) and the /discover Phase 4a
// texts, over temp-dir fixtures. No network; the DOCX fixtures are built with `zip`.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { spawnSync, execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { KINDS } from '../discover-coverage.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const SCRIPT = path.resolve(HERE, '..', 'discover-coverage.mjs');
const REPO = path.resolve(HERE, '..', '..', '..');

// ---------------------------------------------------------------------------------------------
// Fixture helpers
// ---------------------------------------------------------------------------------------------

const sha12 = (b) => crypto.createHash('sha256').update(b).digest('hex').slice(0, 12);
const norm = (s) => s.normalize('NFC').replace(/\s+/g, ' ').trim();
const keyOf = (q) => sha12(norm(q));

const DISC = '# Discovery — x\n\n**Date:** 2026-01-01\n**Runs:**\n'
  + '- run 1 · 2026-01-01 · interview · PRD written · .agents/sources/kickoff.md@aaaaaaaaaaaa\n\n'
  + '## Open questions\n\n- **Q-1** — Is a partial refund allowed? owner: product owner · blocks slice 1: no\n\n'
  + '## Definition of Ready\n- [ ] x\n';
const PRD = '# PRD\n\n## 5. Requirements\n\n'
  + '- **R-1** — When a customer asks for a refund, the system shall accept it within 14 days of purchase.\n'
  + '- **R-2** — (withdrawn per D-1) The system shall ship orders on Fridays only.\n';

function write(root, rel, text) {
  const abs = path.join(root, rel);
  fs.mkdirSync(path.dirname(abs), { recursive: true });
  fs.writeFileSync(abs, text);
  return abs;
}

/** A project `<base>/proj` with discovery and PRD, drafts in `<base>/draft`, coverage output in `<base>/cov`. */
function project({ disc = DISC, prd = PRD } = {}) {
  const base = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'dcov-')));
  const d = path.join(base, 'proj');
  const drafts = path.join(base, 'draft');
  write(d, 'docs/discovery.md', disc);
  write(d, 'docs/PRD.md', prd);
  write(drafts, 'docs/discovery.md', disc);
  write(drafts, 'docs/PRD.md', prd);
  return { base, d, drafts, cov: path.join(base, 'cov') };
}

function run(args, cwd) {
  return spawnSync(process.execPath, [SCRIPT, ...args], { cwd, encoding: 'utf8', maxBuffer: 256 * 1024 * 1024, timeout: 60000 });
}
const ok = (r) => assert.equal(r.status, 0, `exit ${r.status}\n${r.stdout}\n${r.stderr}`);
const has = (out, line) => out.split('\n').includes(line);
const lines = (out, word) => out.split('\n').filter((l) => l.startsWith(`${word} `));

function setFile(P, paths, name = 'set.txt') {
  return write(P.base, name, `${paths.join('\n')}\n`);
}
function plan(P, { set = 'set.txt', out = P.cov, extra = [] } = {}) {
  return run(['plan', '--set', path.join(P.base, set), '--out', out, ...extra], P.d);
}
const planJson = (P, out = P.cov) => JSON.parse(fs.readFileSync(path.join(out, 'plan.json'), 'utf8'));
const fileOf = (P, rel, out = P.cov) => planJson(P, out).files.find((f) => f.path === rel);

let candN = 0;
function cand(P, obj) {
  candN += 1;
  return write(P.base, `cand-${candN}.json`, JSON.stringify(obj));
}
const stmt = (line, quote, covered = 'none', kind = 'business-rule') => ({ line, kind, quote, covered_by: covered, internal: false });
const result = (range, sha, statements) => ({ ranges: [{ range, sha12: sha, statements }] });

function filter(P, cands, { out = P.cov } = {}) {
  return run(['filter', '--plan', path.join(out, 'plan.json'), '--drafts', P.drafts,
    ...cands.flatMap((c) => ['--cand', c]), '--out', path.join(out, 'filter.json')], P.d);
}
function record(P, n, disp, { out = P.cov, extra = [] } = {}) {
  const f = write(P.base, 'disp.tsv', disp.length ? `${disp.join('\n')}\n` : '');
  return run(['record', '--run', String(n), '--plan', path.join(out, 'plan.json'), '--filter', path.join(out, 'filter.json'),
    '--disp', f, ...extra], P.d);
}
const disc = (P) => fs.readFileSync(path.join(P.d, 'docs/discovery.md'), 'utf8');
function addRun(P, n) {
  const f = path.join(P.d, 'docs/discovery.md');
  const text = fs.readFileSync(f, 'utf8');
  const next = text.replace(/(- run \d+ [^\n]*\n)(?!- run )/, `$1- run ${n} · 2026-01-0${n} · interview · PRD written · x.md@aaaaaaaaaaaa\n`);
  assert.notEqual(next, text);
  fs.writeFileSync(f, next);
}

function needZip() {
  const z = spawnSync('zip', ['-v'], { encoding: 'utf8' });
  assert.equal(z.status, 0, 'zip is required to build the DOCX fixtures (macOS ships it)');
}
const para = (t) => `<w:p><w:pPr><w:pStyle w:val="Normal"/></w:pPr><w:r><w:t xml:space="preserve">${t}</w:t></w:r></w:p>`;
function docx(P, rel, body) {
  needZip();
  const dir = fs.mkdtempSync(path.join(P.base, 'docx-'));
  write(dir, '[Content_Types].xml', '<?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"/>');
  const xml = `<?xml version="1.0" encoding="UTF-8" standalone="yes"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>${body}</w:body></w:document>`;
  write(dir, 'word/document.xml', xml);
  const out = path.join(P.d, rel);
  fs.mkdirSync(path.dirname(out), { recursive: true });
  execFileSync('zip', ['-q', '-r', out, '[Content_Types].xml', 'word'], { cwd: dir });
  return Buffer.byteLength(xml);
}

const SRC = '.agents/sources/kickoff.md';
const REFUND = 'Zwrot możliwy tylko do 14 dni od zakupu.';

// ---------------------------------------------------------------------------------------------
// plan · filter · record
// ---------------------------------------------------------------------------------------------

test('raises a statement the PRD lacks once and never again after a dismissal', () => {
  const P = project();
  write(P.d, SRC, `# Kickoff\n\n${REFUND}\n`);
  setFile(P, [SRC]);
  let r = plan(P);
  ok(r);
  const f = fileOf(P, SRC);
  assert.equal(lines(r.stdout, 'extract').length, 1);
  assert.ok(has(r.stdout, `extract ${SRC} ${f.sha12} f1-1 lines 1-3`), r.stdout);
  r = filter(P, [`first:f1-1=${cand(P, result('f1-1', f.sha12, [stmt(3, REFUND)]))}`]);
  ok(r);
  const K = keyOf(REFUND);
  assert.deepEqual(lines(r.stdout, 'raise'), [`raise ${K} ${SRC}:3 business-rule "${REFUND}"`]);
  r = record(P, 1, [`${K}\t${SRC}\tdismissed — not a commitment`]);
  ok(r);
  let text = disc(P);
  assert.ok(has(text, `- \`${K}\` · ${SRC}:3 · business-rule · "${REFUND}" → dismissed — not a commitment`), text);
  assert.ok(has(text, `- read ${SRC}@${f.sha12} · run 1 · first ok · second pending`), text);

  r = plan(P);
  ok(r);
  assert.ok(has(r.stdout, `second ${SRC} ${f.sha12} f1-1 lines 1-3`), r.stdout);
  assert.equal(lines(r.stdout, 'extract').length, 0);
  r = filter(P, [`second:${cand(P, result('f1-1', f.sha12, [stmt(3, REFUND)]))}`]);
  ok(r);
  assert.equal(lines(r.stdout, 'raise').length, 0, r.stdout);
  addRun(P, 2);
  r = record(P, 2, []);
  ok(r);
  text = disc(P);
  assert.ok(has(text, `- read ${SRC}@${f.sha12} · run 2 · first ok · second ok`), text);
  assert.ok(!text.includes('second pending'));
  r = plan(P);
  ok(r);
  assert.ok(has(r.stdout, `known ${SRC} ${f.sha12} run 2`), r.stdout);

  fs.appendFileSync(path.join(P.d, SRC), 'Spotkanie zakończone o 11:00.\n');
  r = plan(P);
  ok(r);
  const f2 = fileOf(P, SRC);
  assert.notEqual(f2.sha12, f.sha12);
  assert.ok(has(r.stdout, `extract ${SRC} ${f2.sha12} f1-1 lines 1-4`), r.stdout);
  r = filter(P, [`first:f1-1=${cand(P, result('f1-1', f2.sha12, [stmt(3, REFUND)]))}`]);
  ok(r);
  assert.ok(has(r.stdout, `known ${K} ${SRC} dismissed — not a commitment`), r.stdout);
  assert.equal(lines(r.stdout, 'raise').length, 0);
});

test('reads a docx transcript behind a full note once', () => {
  const P = project();
  write(P.d, SRC, '# Kickoff\n\nNothing decided.\n');
  const INVOICE = 'Faktura wysyłana jest w dniu zamówienia & mailem.';
  docx(P, '.agents/sources/call.docx', para('Kickoff call')
    + para('Faktura wysyłana jest w dniu zamówienia &amp; mailem.')
    + `<w:tbl><w:tr><w:tc>${para('Termin')}</w:tc><w:tc>${para('14 dni.')}${para('Od zakupu.')}</w:tc></w:tr></w:tbl>`);
  write(P.d, '.agents/sources/old.docx', 'not a zip archive\n');
  write(P.d, '.agents/meeting-notes/2026-01-02-call.md',
    '# Call\n**Source:** .agents/sources/old.docx\n**Coverage:** full\n\n## Decisions\n- Invoices by email\n');
  write(P.d, '.agents/meeting-notes/2026-01-02-call-correction.md',
    '# Correction — Call\n**Corrects:** .agents/meeting-notes/2026-01-02-call.md\n**Source:** BA review\n\n'
    + '## Metadata\n- Source: .agents/sources/call.docx ⟵ was: ".agents/sources/old.docx"\n');
  setFile(P, [SRC]);
  let r = plan(P, { extra: ['--with-full-notes'] });
  ok(r);
  assert.ok(!r.stdout.includes('old.docx'), r.stdout);
  const call = fileOf(P, '.agents/sources/call.docx');
  assert.ok(call, r.stdout);
  assert.ok(has(r.stdout, `extract .agents/sources/call.docx ${call.sha12} f2-1 lines 1-3`), r.stdout);
  assert.equal(call.loc, 'para');
  assert.ok(path.resolve(P.d, call.textPath).startsWith(path.join(P.cov, 'text') + path.sep), call.textPath);
  assert.equal(fs.readFileSync(path.resolve(P.d, call.textPath), 'utf8'), `Kickoff call\n${INVOICE}\nTermin — 14 dni. Od zakupu.\n`);
  const kick = fileOf(P, SRC);
  r = filter(P, [
    `first:f1-1=${cand(P, result('f1-1', kick.sha12, []))}`,
    `first:f2-1=${cand(P, result('f2-1', call.sha12, [stmt(2, INVOICE, 'none', 'behaviour')]))}`,
  ]);
  ok(r);
  const K = keyOf(INVOICE);
  assert.ok(has(r.stdout, `raise ${K} .agents/sources/call.docx:¶2 behaviour "${INVOICE}"`), r.stdout);
  r = record(P, 1, [`${K}\t.agents/sources/call.docx\tdismissed — already how billing works`]);
  ok(r);
  r = plan(P, { extra: ['--with-full-notes'] });
  ok(r);
  assert.ok(has(r.stdout, `second .agents/sources/call.docx ${call.sha12} f2-1 lines 1-3`), r.stdout);
  r = filter(P, [
    `second:${cand(P, { ranges: [{ range: 'f1-1', sha12: kick.sha12, statements: [] }, { range: 'f2-1', sha12: call.sha12, statements: [] }] })}`,
  ]);
  ok(r);
  addRun(P, 2);
  ok(record(P, 2, []));
  r = plan(P, { extra: ['--with-full-notes'] });
  ok(r);
  assert.ok(has(r.stdout, `known .agents/sources/call.docx ${call.sha12} run 2`), r.stdout);

  // A transcript whose document.xml is past Node's default 1 MiB exec buffer.
  const DELIVERY = 'Dostawa zawsze w ciągu 48 godzin.';
  let body = '';
  for (let i = 1; i <= 20000; i += 1) body += para(`Linia ${i} rozmowy bez ustaleń, tylko kontekst spotkania.`);
  const size = docx(P, '.agents/sources/big.docx', body + para(DELIVERY));
  assert.ok(size > 1.5 * 1024 * 1024, `document.xml is ${size} bytes`);
  setFile(P, ['.agents/sources/big.docx'], 'set-big.txt');
  const out = path.join(P.base, 'cov-big');
  r = plan(P, { set: 'set-big.txt', out });
  ok(r);
  const big = fileOf(P, '.agents/sources/big.docx', out);
  assert.equal(big.lines, 20001);
  const last = big.ranges[big.ranges.length - 1];
  assert.equal(last.to, 20001);
  r = filter(P, [`first:${last.id}=${cand(P, result(last.id, big.sha12, [stmt(20001, DELIVERY)]))}`], { out });
  ok(r);
  assert.ok(has(r.stdout, `raise ${keyOf(DELIVERY)} .agents/sources/big.docx:¶20001 business-rule "${DELIVERY}"`), r.stdout);

  // A text box holds paragraphs of its own inside its host paragraph; its VML fallback repeats them.
  const box = `<w:txbxContent>${para('Box text.')}</w:txbxContent>`;
  docx(P, '.agents/sources/box.docx', `<w:p><w:r><w:t>Before box.</w:t></w:r><w:r><mc:AlternateContent><mc:Choice Requires="wps">`
    + `<w:drawing><wps:txbx>${box}</wps:txbx></w:drawing></mc:Choice><mc:Fallback><w:pict><v:textbox>${box}</v:textbox></w:pict>`
    + `</mc:Fallback></mc:AlternateContent></w:r><w:r><w:t xml:space="preserve"> ${REFUND}</w:t></w:r></w:p>${para('Next paragraph.')}`);
  setFile(P, ['.agents/sources/box.docx'], 'set-box.txt');
  const boxOut = path.join(P.base, 'cov-box');
  ok(plan(P, { set: 'set-box.txt', out: boxOut }));
  const boxed = fileOf(P, '.agents/sources/box.docx', boxOut);
  assert.equal(fs.readFileSync(path.resolve(P.d, boxed.textPath), 'utf8'), `Before box. ${REFUND}\nBox text.\nNext paragraph.\n`);
});

test('rejects a quote that is not verbatim at its line and a result for an unplanned range', () => {
  const P = project();
  const body = Array.from({ length: 30 }, (_, i) => `Linia ${i + 1} kontekstu.`);
  body[1] = '';
  body[2] = 'Klient płaci z góry za każdy miesiąc.';
  body[3] = 'Rabat obowiązuje od trzeciego zamówienia.';
  body[19] = 'Zamówienie przyjęte do realizacji jest';
  body[20] = 'wiążące dla obu stron.';
  write(P.d, SRC, `${body.join('\n')}\n`);
  setFile(P, [SRC]);
  let r = plan(P, { extra: ['--chunk', '20', '--overlap', '5'] });
  ok(r);
  const f = fileOf(P, SRC);
  assert.deepEqual(f.ranges.map((x) => `${x.id} ${x.from}-${x.to}`), ['f1-1 1-20', 'f1-2 16-30']);
  const A = cand(P, result('f1-1', f.sha12, [
    stmt(3, 'Klient płaci z góry co miesiąc.'),
    stmt(3, 'Rabat obowiązuje od trzeciego zamówienia.'),
    stmt(2, 'Klient płaci z góry za każdy miesiąc.'),
    stmt(20, 'Zamówienie przyjęte do realizacji jest wiążące dla obu stron.'),
    stmt(25, 'Linia 25 kontekstu.'),
    stmt(4, 'Rabat obowiązuje od trzeciego zamówienia.'),
  ]));
  const S = cand(P, { ranges: [
    { range: 'f9-1', sha12: f.sha12, statements: [] },
    { range: 'f1-2', sha12: '000000000000', statements: [] },
  ] });
  r = filter(P, [`first:f1-1=${A}`, `second:${S}`]);
  ok(r);
  const rej = lines(r.stdout, 'reject');
  assert.equal(rej.filter((l) => l === `reject ${SRC}:3 — not verbatim at its line`).length, 2, r.stdout);
  assert.ok(rej.includes(`reject ${SRC}:2 — not verbatim at its line`), r.stdout);
  assert.ok(rej.includes(`reject ${SRC}:20 — not verbatim at its line`), r.stdout);
  assert.ok(rej.includes(`reject ${SRC}:25 — outside range f1-1`), r.stdout);
  assert.ok(rej.includes('reject range f9-1 — unplanned'), r.stdout);
  assert.ok(rej.includes('reject range f1-2 — sha changed'), r.stdout);
  assert.deepEqual(lines(r.stdout, 'raise'), [`raise ${keyOf('Rabat obowiązuje od trzeciego zamówienia.')} ${SRC}:4 business-rule "Rabat obowiązuje od trzeciego zamówienia."`]);

  const B = cand(P, { ranges: [
    { range: 'f1-1', sha12: f.sha12, statements: [] },
    { range: 'f1-2', sha12: f.sha12, statements: [] },
  ] });
  r = filter(P, [`first:f1-1=${B}`]);
  ok(r);
  assert.ok(has(r.stdout, 'reject range f1-2 — not assigned'), r.stdout);
  assert.ok(has(r.stdout, 'range f1-1 first missing'), r.stdout);
  assert.ok(has(r.stdout, 'range f1-2 first missing'), r.stdout);
  ok(record(P, 1, []));
  assert.ok(!disc(P).includes('- read '), disc(P));
});

test('treats a withdrawn or undefined covered_by id as uncovered', () => {
  const P = project();
  const SHIP = 'Wysyłka tylko w piątki.';
  const PLN = 'Faktury wyłącznie w PLN.';
  write(P.d, SRC, `# Kickoff\n\n${REFUND}\n${SHIP}\n${PLN}\n`);
  setFile(P, [SRC]);
  ok(plan(P));
  const f = fileOf(P, SRC);
  const r = filter(P, [`first:f1-1=${cand(P, result('f1-1', f.sha12, [stmt(3, REFUND, 'R-1'), stmt(4, SHIP, 'R-2'), stmt(5, PLN, 'R-9')]))}`]);
  ok(r);
  assert.ok(has(r.stdout, `covered ${keyOf(REFUND)} ${SRC} R-1 "${REFUND}"`), r.stdout);
  assert.ok(has(r.stdout, `raise ${keyOf(SHIP)} ${SRC}:4 business-rule "${SHIP}"`), r.stdout);
  assert.ok(has(r.stdout, `raise ${keyOf(PLN)} ${SRC}:5 business-rule "${PLN}"`), r.stdout);
  assert.equal(lines(r.stdout, 'covered').length, 1);
});

test('plans overlapping ranges and merges one statement reported twice', () => {
  const P = project();
  const CARD = 'Płatność kartą jest obowiązkowa.';
  const body = Array.from({ length: 1300 }, (_, i) => `Linia ${i + 1}.`);
  body[589] = CARD;
  write(P.d, SRC, `${body.join('\n')}\n`);
  setFile(P, [SRC]);
  let r = plan(P);
  ok(r);
  const f = fileOf(P, SRC);
  assert.deepEqual(lines(r.stdout, 'extract'), [
    `extract ${SRC} ${f.sha12} f1-1 lines 1-600`,
    `extract ${SRC} ${f.sha12} f1-2 lines 581-1180`,
    `extract ${SRC} ${f.sha12} f1-3 lines 1161-1300`,
  ]);
  r = filter(P, [
    `first:f1-1=${cand(P, result('f1-1', f.sha12, [stmt(590, CARD)]))}`,
    `first:f1-2=${cand(P, result('f1-2', f.sha12, [stmt(590, CARD)]))}`,
    `first:f1-3=${cand(P, result('f1-3', f.sha12, []))}`,
    `second:${cand(P, result('f1-1', f.sha12, [stmt(590, CARD, 'none', 'constraint')]))}`,
  ]);
  ok(r);
  const K = keyOf(CARD);
  assert.equal(r.stdout.split('\n').filter((l) => l.includes(K)).length, 1, r.stdout);
  assert.ok(has(r.stdout, `raise ${K} ${SRC}:590 business-rule "${CARD}"`), r.stdout);
  for (const bad of [['--chunk', '20', '--overlap', '20'], ['--chunk', '20', '--overlap', '30']]) {
    r = plan(P, { extra: bad });
    assert.equal(r.status, 2, `${bad.join(' ')}: ${r.stdout}${r.stderr}`);
    assert.match(r.stderr, /^discover-coverage: /);
  }
});

test('keeps a missing range unread and a missing second pass pending', () => {
  const P = project();
  const body = Array.from({ length: 30 }, (_, i) => `Linia ${i + 1}.`);
  const LIMIT = 'Limit zamówienia to 50 sztuk.';
  body[6] = LIMIT;
  write(P.d, SRC, `${body.join('\n')}\n`);
  setFile(P, [SRC]);
  const opts = { extra: ['--chunk', '20', '--overlap', '5'] };
  ok(plan(P, opts));
  const f = fileOf(P, SRC);
  let r = filter(P, [`first:f1-1=${cand(P, result('f1-1', f.sha12, []))}`]);
  ok(r);
  assert.ok(has(r.stdout, 'range f1-1 first ok'), r.stdout);
  assert.ok(has(r.stdout, 'range f1-2 first missing'), r.stdout);
  ok(record(P, 1, []));
  assert.ok(!disc(P).includes('- read '));

  r = plan(P, opts);
  ok(r);
  assert.equal(lines(r.stdout, 'extract').length, 2, r.stdout);
  r = filter(P, [`first:f1-1=${cand(P, result('f1-1', f.sha12, []))}`, `first:f1-2=${cand(P, result('f1-2', f.sha12, []))}`]);
  ok(r);
  assert.ok(has(r.stdout, 'range f1-1 second missing'), r.stdout);
  addRun(P, 2);
  ok(record(P, 2, []));
  assert.ok(has(disc(P), `- read ${SRC}@${f.sha12} · run 2 · first ok · second pending`), disc(P));

  r = plan(P, opts);
  ok(r);
  assert.deepEqual(r.stdout.split('\n').filter((l) => /^(extract|second|known) /.test(l)), [
    `second ${SRC} ${f.sha12} f1-1 lines 1-20`,
    `second ${SRC} ${f.sha12} f1-2 lines 16-30`,
  ]);
  r = filter(P, [`second:${cand(P, { ranges: [
    { range: 'f1-1', sha12: f.sha12, statements: [stmt(7, LIMIT, 'none', 'constraint')] },
    { range: 'f1-2', sha12: f.sha12, statements: [] },
  ] })}`]);
  ok(r);
  const K = keyOf(LIMIT);
  assert.deepEqual(lines(r.stdout, 'raise'), [`raise ${K} ${SRC}:7 constraint "${LIMIT}"`]);
  addRun(P, 3);
  ok(record(P, 3, [`${K}\t${SRC}\topen → Q-1`]));
  const text = disc(P);
  assert.ok(has(text, `- read ${SRC}@${f.sha12} · run 3 · first ok · second ok`), text);
  assert.ok(has(text, `- \`${K}\` · ${SRC}:7 · constraint · "${LIMIT}" → open → Q-1`), text);
  assert.equal(text.split('\n').filter((l) => l.startsWith(`- read ${SRC}@`)).length, 1);
  r = plan(P, opts);
  ok(r);
  assert.ok(has(r.stdout, `known ${SRC} ${f.sha12} run 3`), r.stdout);
});

test('record refuses when the run line is not n or the file changed, and never rewrites a line', async () => {
  const { commitRecord } = await import('../discover-coverage.mjs');
  const P = project();
  const SHIP = 'Wysyłka tylko w piątki.';
  write(P.d, SRC, `# Kickoff\n\n${REFUND}\n${SHIP}\n`);
  setFile(P, [SRC]);
  ok(plan(P));
  const f = fileOf(P, SRC);
  ok(filter(P, [`first:f1-1=${cand(P, result('f1-1', f.sha12, [stmt(3, REFUND), stmt(4, SHIP)]))}`]));
  const K1 = keyOf(REFUND);
  const K2 = keyOf(SHIP);
  const both = [`${K1}\t${SRC}\tdismissed — not a commitment`, `${K2}\t${SRC}\tdismissed — chit-chat`];
  const before = disc(P);

  let r = record(P, 2, both);
  assert.equal(r.status, 4, r.stderr);
  assert.match(r.stderr, /record moved — last run is 1, expected 2/);
  assert.equal(disc(P), before);

  const lock = path.join(P.d, 'docs/.discover-runs.lock');
  fs.mkdirSync(lock);
  r = record(P, 1, both);
  assert.equal(r.status, 3, r.stderr);
  fs.rmdirSync(lock);
  assert.equal(disc(P), before);

  const file = path.join(P.d, 'docs/discovery.md');
  assert.equal(commitRecord({ file, snapshot: `${before}changed`, next: 'x\n' }), 4);
  assert.equal(disc(P), before);
  assert.deepEqual(fs.readdirSync(path.join(P.d, 'docs')).filter((n) => n.startsWith('.discovery.md.')), []);

  r = record(P, 1, [`${K1}\t${SRC}\tmaybe`, both[1]]);
  assert.equal(r.status, 2, r.stderr);
  r = record(P, 1, [both[0]]);
  assert.equal(r.status, 2, r.stderr);
  assert.match(r.stderr, new RegExp(`unjudged: ${K2} ${SRC.replace(/\./g, '\\.')}`));
  assert.equal(disc(P), before);

  ok(record(P, 1, [both[0], `${K2}\t${SRC}\tdrop — not a statement`]));
  const one = disc(P);
  assert.ok(!one.includes(K2));

  const PLN = 'Faktury wyłącznie w PLN.';
  fs.appendFileSync(path.join(P.d, SRC), `${PLN}\n`);
  ok(plan(P));
  const g = fileOf(P, SRC);
  const r2 = filter(P, [`first:f1-1=${cand(P, result('f1-1', g.sha12, [stmt(3, REFUND), stmt(4, SHIP), stmt(5, PLN)]))}`]);
  ok(r2);
  assert.ok(has(r2.stdout, `known ${K1} ${SRC} dismissed — not a commitment`), r2.stdout);
  addRun(P, 2);
  const mid = disc(P);
  const K3 = keyOf(PLN);
  ok(record(P, 2, [`${K2}\t${SRC}\tdrop — not a statement`, `${K3}\t${SRC}\tout of scope → non-goal (PRD §4: one currency)`]));
  const after = disc(P).split('\n');
  const prior = mid.split('\n');
  assert.deepEqual(after.filter((l) => !prior.includes(l)), [
    `- read ${SRC}@${g.sha12} · run 2 · first ok · second pending`,
    `- \`${K3}\` · ${SRC}:5 · business-rule · "${PLN}" → out of scope → non-goal (PRD §4: one currency)`,
  ]);
  assert.deepEqual(prior.filter((l) => !after.includes(l)), [`- read ${SRC}@${f.sha12} · run 1 · first ok · second pending`]);
});

test('stores a quote from an internal line with the internal token', () => {
  const P = project();
  const Q = 'Rabat 5% dla stałych klientów.';
  write(P.d, SRC, `# Kickoff\n\n- [internal] ${Q}\n`);
  setFile(P, [SRC]);
  ok(plan(P));
  const f = fileOf(P, SRC);
  const r = filter(P, [`first:f1-1=${cand(P, result('f1-1', f.sha12, [stmt(3, Q)]))}`]);
  ok(r);
  const K = keyOf(Q);
  ok(record(P, 1, [`${K}\t${SRC}\tdismissed — internal note`]));
  const line = disc(P).split('\n').find((l) => l.includes(K));
  assert.ok(line.includes(`· [internal] "${Q}"`), line);
  const fj = JSON.parse(fs.readFileSync(path.join(P.cov, 'filter.json'), 'utf8'));
  assert.equal(fj.statements[0].internal, true);
});

test('a DoR stop stores no read line and no PRD-bound disposition', () => {
  const disc2 = DISC.replace('\n\n## Definition of Ready',
    '\n- **Q-2** — Are Friday shipments a promise? owner: product owner\n  blocks slice 1: no → D-3 decided in session\n\n## Definition of Ready');
  const P = project({ disc: disc2 });
  const SHIP = 'Wysyłka tylko w piątki.';
  write(P.d, SRC, `# Kickoff\n\n${REFUND}\n${SHIP}\n`);
  setFile(P, [SRC]);
  const KA = keyOf(REFUND);
  const KB = keyOf(SHIP);
  const pass = () => {
    ok(plan(P));
    const f = fileOf(P, SRC);
    const r = filter(P, [`first:f1-1=${cand(P, result('f1-1', f.sha12, [stmt(3, REFUND), stmt(4, SHIP)]))}`]);
    ok(r);
    return { f, r };
  };
  let { f, r } = pass();
  ok(record(P, 1, [`${KA}\t${SRC}\tin scope → R-3`, `${KB}\t${SRC}\tdismissed — chit-chat`], { extra: ['--dor'] }));
  let text = disc(P);
  assert.ok(!text.includes('- read '), text);
  assert.ok(!text.includes(KA), text);
  assert.ok(text.includes(`\`${KB}\``), text);
  r = plan(P);
  assert.ok(has(r.stdout, `extract ${SRC} ${f.sha12} f1-1 lines 1-4`), r.stdout);

  addRun(P, 2);
  ({ f, r } = pass());
  assert.ok(has(r.stdout, `known ${KB} ${SRC} dismissed — chit-chat`), r.stdout);
  ok(record(P, 2, [`${KA}\t${SRC}\tsettled by D-1`], { extra: ['--dor'] }));
  text = disc(P);
  assert.ok(!text.includes(KA) && !text.includes('- read '), text);
  r = plan(P);
  assert.ok(has(r.stdout, `extract ${SRC} ${f.sha12} f1-1 lines 1-4`), r.stdout);

  addRun(P, 3);
  pass();
  const before = disc(P);
  for (const [disp, id] of [['in scope → R-9', 'R-9'], ['covered — R-2', 'R-2'], ['open → Q-2', 'Q-2']]) {
    const x = record(P, 3, [`${KA}\t${SRC}\t${disp}`]);
    assert.equal(x.status, 2, `${disp}: ${x.stderr}`);
    assert.match(x.stderr, new RegExp(`stale disposition: ${KA} .* — ${id}`));
    assert.equal(disc(P), before);
  }
  ok(record(P, 3, [`${KA}\t${SRC}\tsettled by D-1`]));
  text = disc(P);
  assert.ok(has(text, `- \`${KA}\` · ${SRC}:3 · business-rule · "${REFUND}" → settled by D-1`), text);
  assert.ok(has(text, `- read ${SRC}@${f.sha12} · run 3 · first ok · second pending`), text);
});

test('keeps identical files and a shared sentence apart and refuses a path outside the project', (t) => {
  const P = project();
  const A = '.agents/sources/a.md';
  const B = '.agents/sources/b.md';
  write(P.d, A, `# Notes\n\n${REFUND}\n`);
  write(P.d, B, `# Notes\n\n${REFUND}\n`);
  write(P.base, 'outside.md', `${REFUND}\n`);
  fs.mkdirSync(path.join(P.d, '.agents/sources/links'), { recursive: true });
  fs.symlinkSync(path.join(P.base, 'outside.md'), path.join(P.d, '.agents/sources/links/out.md'));
  setFile(P, [A, B, '../outside.md', '.agents/sources/links/out.md']);
  let r = plan(P);
  ok(r);
  const fa = fileOf(P, A);
  const fb = fileOf(P, B);
  assert.equal(fa.sha12, fb.sha12);
  assert.deepEqual([fa.ranges[0].id, fb.ranges[0].id], ['f1-1', 'f2-1']);
  assert.ok(has(r.stdout, 'unsupported ../outside.md — outside the project'), r.stdout);
  assert.ok(has(r.stdout, 'unsupported .agents/sources/links/out.md — outside the project'), r.stdout);
  assert.ok(!fs.existsSync(path.join(P.cov, 'text')) || fs.readdirSync(path.join(P.cov, 'text')).length === 0);
  const cands = () => [
    `first:f1-1=${cand(P, result('f1-1', fa.sha12, [stmt(3, REFUND)]))}`,
    `first:f2-1=${cand(P, result('f2-1', fb.sha12, [stmt(3, REFUND)]))}`,
  ];
  r = filter(P, cands());
  ok(r);
  const K = keyOf(REFUND);
  assert.deepEqual(lines(r.stdout, 'raise'), [`raise ${K} ${A}:3 business-rule "${REFUND}"`, `raise ${K} ${B}:3 business-rule "${REFUND}"`]);
  ok(record(P, 1, [`${K}\t${A}\tdismissed — not a commitment`, `${K}\t${B}\tdrop — judged with a.md next run`]));
  r = filter(P, cands());
  ok(r);
  assert.ok(has(r.stdout, `known ${K} ${A} dismissed — not a commitment`), r.stdout);
  assert.ok(has(r.stdout, `known-elsewhere ${K} ${B} dismissed — not a commitment ${A}`), r.stdout);

  const upper = path.join(P.d, 'DOCS/Discovery.md');
  if (!fs.existsSync(upper)) { t.skip('case-sensitive temp volume'); return; }
  setFile(P, ['DOCS/Discovery.md']);
  r = plan(P);
  ok(r);
  assert.ok(has(r.stdout, 'unsupported DOCS/Discovery.md — outside the project'), r.stdout);
});

test('strips correction annotations and reads notes with the initialised fence mask', () => {
  const P = project();
  const N = '.agents/meeting-notes';
  write(P.d, `${N}/2026-01-03-plan.md`, '# Plan\n**Source:** .agents/sources/plan.txt\n**Coverage:** partial — shipping\n\n## Decisions\n- Use carrier X\n- Ship on Fridays\n');
  const C = `${N}/2026-01-03-plan-correction.md`;
  write(P.d, C, `# Correction — Plan\n**Corrects:** ${N}/2026-01-03-plan.md\n**Source:** BA review\n\n## Decisions\n`
    + '- Use carrier Y ⟵ was: "Use carrier X"\n- ⟵ removed: "Ship on Fridays"\n- Pack in recycled boxes ⟵ added\n');
  setFile(P, [C]);
  let r = plan(P);
  ok(r);
  const f = fileOf(P, C);
  const text = fs.readFileSync(path.resolve(P.d, f.textPath), 'utf8').split('\n');
  assert.equal(f.lines, 8);
  assert.equal(text[5], '- Use carrier Y');
  assert.equal(text[6], '');
  assert.equal(text[7], '- Pack in recycled boxes');
  r = filter(P, [`first:f1-1=${cand(P, result('f1-1', f.sha12, [stmt(6, 'Use carrier X'), stmt(6, 'Use carrier Y'), stmt(7, 'Ship on Fridays')]))}`]);
  ok(r);
  assert.ok(has(r.stdout, `reject ${C}:6 — not verbatim at its line`), r.stdout);
  assert.ok(has(r.stdout, `reject ${C}:7 — not verbatim at its line`), r.stdout);
  assert.ok(has(r.stdout, `raise ${keyOf('Use carrier Y')} ${C}:6 business-rule "Use carrier Y"`), r.stdout);

  docx(P, '.agents/sources/current.docx', para('Current transcript.'));
  docx(P, '.agents/sources/example.docx', para('Example transcript.'));
  write(P.d, `${N}/2026-01-04-ship.md`, '# Ship\n**Source:** .agents/sources/orig.docx\n**Coverage:** full\n');
  write(P.d, `${N}/2026-01-04-ship-correction.md`, `# Correction — Ship\n**Corrects:** ${N}/2026-01-04-ship.md\n\nThe format:\n\n`
    + '```md\n## Metadata\n- Source: .agents/sources/example.docx ⟵ was: ".agents/sources/orig.docx"\n```\n\n'
    + '## Metadata\n- Source: .agents/sources/current.docx ⟵ was: ".agents/sources/orig.docx"\n');
  setFile(P, []);
  r = plan(P, { extra: ['--with-full-notes'] });
  ok(r);
  assert.equal(lines(r.stdout, 'extract').filter((l) => l.startsWith('extract .agents/sources/current.docx ')).length, 1, r.stdout);
  assert.ok(!r.stdout.includes('example.docx'), r.stdout);
});

// ---------------------------------------------------------------------------------------------
// Texts
// ---------------------------------------------------------------------------------------------

test('discover names Phase 4a, the four options and record after the run line', () => {
  const read = (rel) => fs.readFileSync(path.join(REPO, rel), 'utf8');
  const text = read('.claude/commands/discover.md');
  const L = text.split('\n');
  const at = (prefix) => L.findIndex((l) => l.startsWith(prefix));
  const p4 = at('## Phase 4 — ');
  const p4a = at('## Phase 4a — Source coverage');
  const p5 = at('## Phase 5 — ');
  assert.ok(p4 >= 0 && p4a > p4 && p5 > p4a, `Phase 4 ${p4}, 4a ${p4a}, 5 ${p5}`);
  for (const s of ['discover-coverage.mjs plan', '--with-full-notes', 'discover-coverage.mjs filter', 'discover-coverage.mjs record',
    '--dor', '@source-extractor', '**in scope**', '**out of scope**', '**open**', '**not a commitment — dismiss**',
    'a quote never expands scope by itself']) {
    assert.ok(text.includes(s), `discover.md lacks ${s}`);
  }
  const runLine = L.findIndex((l) => l.startsWith('**The run line**'));
  let end = runLine;
  while (end < L.length && L[end].trim() !== '') end += 1;
  const paragraph = L.slice(runLine, end).join('\n');
  const append = paragraph.indexOf('STEP=append');
  const rec = paragraph.indexOf('discover-coverage.mjs record');
  assert.ok(append >= 0 && rec > append, 'record is called after STEP=append in **The run line**');
  const between = (a, b) => text.slice(text.indexOf(a), text.indexOf(b));
  const p6 = between('## Phase 6 — ', '## Phase 7 — ');
  const spawn = p6.slice(p6.indexOf('```'), p6.indexOf('```', p6.indexOf('```') + 3));
  const prompt = between('## Phase 7 — ', '## Phase 8 — ').split('\n').filter((l) => l.startsWith('>')).join('\n');
  for (const [name, block] of [['Phase 6 spawn block', spawn], ['Phase 7 prompt', prompt]]) {
    assert.ok(block.includes('disp.tsv') && block.includes('filter.json'), `${name} names disp.tsv and filter.json`);
  }
  const coverage = read('.claude/skills/discover/coverage.md');
  assert.ok(coverage.includes('13. **Source coverage.**'));
  const s6 = coverage.slice(coverage.indexOf('## 6. Question eligibility'));
  const item1 = s6.slice(s6.indexOf('1. **Scope.**'), s6.indexOf('2. **Search space.**'));
  assert.ok(item1.includes('Phase 4a'), 'coverage.md §6 item 1 names Phase 4a');
  const template = read('.claude/skills/discover/discovery-template.md');
  assert.ok(template.includes('## Source coverage'));
  assert.ok(template.includes('basis: source coverage — '));
});

test('the extractor schema closes every object', () => {
  const text = fs.readFileSync(path.join(REPO, '.claude/agents/source-extractor.md'), 'utf8');
  const blocks = [...text.matchAll(/^```json\n([\s\S]*?)^```$/gm)];
  assert.equal(blocks.length, 1, 'one fenced json block');
  const schema = JSON.parse(blocks[0][1]);
  const range = schema.properties.ranges.items;
  const st = range.properties.statements.items;
  for (const [name, o] of [['top', schema], ['range', range], ['statement', st]]) {
    assert.equal(o.additionalProperties, false, `${name}: additionalProperties`);
    assert.deepEqual([...o.required].sort(), Object.keys(o.properties).sort(), `${name}: required`);
  }
  assert.deepEqual([...st.properties.kind.enum].sort(), ['behaviour', 'business-rule', 'constraint', 'data', 'exclusion', 'integration']);
  assert.deepEqual([...st.properties.kind.enum].sort(), [...KINDS].sort(), 'the schema and the filter accept the same kinds');
});
