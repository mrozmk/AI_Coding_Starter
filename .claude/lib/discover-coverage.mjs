// /discover Phase 4a source coverage: plans which text sources the extractors read (hash, text form,
// ranges, read-once against the record), filters their candidate statements deterministically
// (planned ranges, verbatim quotes, active ids, stored dispositions) and records the files read and
// the dispositions in docs/discovery.md → `## Source coverage`.
//
//   node .claude/lib/discover-coverage.mjs plan --set <file> --out <dir> [--with-full-notes] [--exclude <file>]
//        [--discovery <path>] [--chunk 600] [--overlap 20] [--root <dir>]
//   node .claude/lib/discover-coverage.mjs filter --plan <plan.json> --drafts <dir> [--cand first:<range id>=<json> …]
//        [--cand second:<json> …] --out <filter.json> [--discovery <path>] [--root <dir>]
//   node .claude/lib/discover-coverage.mjs record --run <n> --plan <plan.json> --filter <filter.json> --disp <disp.tsv>
//        [--dor] [--discovery <path>] [--root <dir>]
//
// plan and filter write only under their --out; record writes only the discovery file, under
// docs/.discover-runs.lock. Exit 0 ok · 2 usage (also a malformed or unknown --disp line, an unjudged
// statement, a stale disposition target) · 3 refusal (a symlinked or non-regular discovery file, the lock
// held, candidate JSON unreadable or off-shape) · 4 the record moved or the discovery file changed during
// the write.

import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { loadInventory, fenceMask, within, realPath, relPosix } from './backlog-check.mjs';
import {
  fullNoteSources, loadChecker, normPath, readText, sha12, CORRECTION_NAME, COVERAGE_HEADING as HEADING, coverageBounds,
} from './prime-ba.mjs';

export const KINDS = ['behaviour', 'business-rule', 'constraint', 'data', 'integration', 'exclusion'];
const TEXT_EXT = new Set(['.md', '.txt', '.csv', '.vtt', '.srt']);
const STORED = ['in scope → ', 'out of scope → non-goal (PRD §4: ', 'open → Q-', 'dismissed — ', 'handoff note', 'settled by '];
const JUDGED = ['covered — ', 'drop — '];
// What a run that stopped at the DoR gate may store: the targets live in docs/discovery.md.
const DOR_STORED = ['open → Q-', 'dismissed — ', 'handoff note'];
const ID = /\b(?:G|R|NFR|BR|A|Q|AD|FL|D)-\d+(?:\.A\d+)?\b/g;
const READ_LINE = /^- read (.+)@([0-9a-f]{12}) · run (\d+) · first ok · second (ok|pending)$/;
const STMT_LINE = /^- `([0-9a-f]{12})` · (.+?):((?:¶)?\d+) · ([a-z-]+) · (?:\[internal\] )?"(.*)" → (.+)$/;
const NOTE = 'Text sources read by `/discover` Phase 4a and the statements shown or routed, with what was decided — written only by `.claude/lib/discover-coverage.mjs record`; never edited by hand.';
const WINDOW = 20;

class Exit extends Error {
  constructor(code, msg) { super(msg); this.code = code; }
}
const die = (code, msg) => { throw new Exit(code, msg); };

const norm =(s) => String(s).normalize('NFC').replace(/\s+/g, ' ').trim();
const posix = (p) => p.split(path.sep).join('/');
const textLines = (text) => {
  const l = text.split('\n');
  if (l[l.length - 1] === '') l.pop();
  return l;
};

function readJson(file, what) {
  let text;
  try { text = fs.readFileSync(file, 'utf8'); } catch (e) { die(3, `${what} ${file} is not readable — ${e.code ?? e.message}`); }
  try { return JSON.parse(text); } catch (e) { die(3, `${what} ${file} is not JSON — ${e.message.split('\n')[0]}`); }
  return null;
}

function readList(file, flag) {
  let text;
  try { text = fs.readFileSync(file, 'utf8'); } catch { die(2, `${flag} ${file} is not a readable file`); }
  return text.split('\n').map(normPath).filter(Boolean);
}

// ---------------------------------------------------------------------------------------------
// The record
// ---------------------------------------------------------------------------------------------

/** The `## Source coverage` section of `text`: its bounds, the marker lines, the read and statement lines. */
function parseRecord(text) {
  const lines = text.split('\n');
  const fenced = fenceMask(lines);
  const [start, end] = coverageBounds(lines, fenced) ?? [-1, -1];
  const rec = { lines, fenced, start, end, readAt: -1, stmtAt: -1, reads: [], stmts: [] };
  if (start < 0) return rec;
  for (let i = start + 1; i < end; i += 1) {
    if (fenced[i]) continue;
    const l = lines[i];
    if (l === '**Coverage read:**') rec.readAt = i;
    if (l === '**Statements:**') rec.stmtAt = i;
    let m = READ_LINE.exec(l);
    if (m) { rec.reads.push({ i, path: m[1], sha: m[2], run: Number(m[3]), second: m[4] }); continue; }
    m = STMT_LINE.exec(l);
    if (m) rec.stmts.push({ i, key: m[1], path: m[2], loc: m[3], kind: m[4], quote: m[5], disposition: m[6] });
  }
  return rec;
}

/** The open `Q-n` of `## Open questions` — the predicate of discover.md `open_q()`. */
export function openQuestions(text) {
  const lines = text.split('\n');
  const fenced = fenceMask(lines);
  const open = new Set();
  let inSection = false;
  let id = '';
  let entry = '';
  const flush = () => {
    if (!id) return;
    const l = entry.replace(/"[^"]*"/g, '');
    if (!(l.includes(' → D-') || l.includes(' → answered in session ') || l.includes(' → resolved by ') || l.includes('(withdrawn)'))) open.add(`Q-${id}`);
    id = '';
  };
  lines.forEach((l, i) => {
    if (fenced[i]) { flush(); return; }
    if (l.startsWith('#')) { flush(); inSection = l === '## Open questions'; return; }
    if (id && /^[ \t]+[^ \t]/.test(l)) { entry += ` ${l.replace(/^[ \t]+/, '')}`; return; }
    flush();
    const m = /^- \*\*Q-(\d+)\*\* — /.exec(l);
    if (inSection && m) { entry = l; id = m[1]; }
  });
  flush();
  return open;
}

/** The number of the last `- run <n> ·` line of the first unfenced `**Runs:**` record, else null. */
function lastRun(text) {
  const lines = text.split('\n');
  const fenced = fenceMask(lines);
  const at = lines.findIndex((l, i) => !fenced[i] && l === '**Runs:**');
  if (at < 0) return null;
  let last = null;
  for (let i = at + 1; i < lines.length && lines[i].startsWith('- run '); i += 1) {
    const m = /^- run (\d+) ·/.exec(lines[i]);
    if (m) last = Number(m[1]);
  }
  return last;
}

// ---------------------------------------------------------------------------------------------
// plan
// ---------------------------------------------------------------------------------------------

const ENTITY = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'" };
const decode = (s) => s.replace(/&(#x[0-9a-fA-F]+|#\d+|amp|lt|gt|quot|apos);/g, (_, e) => (e[0] !== '#'
  ? ENTITY[e]
  : String.fromCodePoint(e[1] === 'x' || e[1] === 'X' ? parseInt(e.slice(2), 16) : Number(e.slice(1)))));
const runText = (xml) => norm(decode([...xml.matchAll(/<w:t(?:\s[^>]*)?>([^<]*)<\/w:t>|<w:(?:tab|br|cr)\b[^>]*\/>/g)]
  .map((m) => m[1] ?? ' ').join('')));
const PARA = /<w:p(?:\s[^>]*)?(?<!\/)>[\s\S]*?<\/w:p>/g;
const BOX_REF = /<w:txbxRef n="(\d+)"\/>/g;
/** A paragraph's own text, then the lines of each text box it anchors. */
const paraLines = (p, boxes) => [runText(p), ...[...p.matchAll(BOX_REF)].flatMap((b) => blockLines(boxes[b[1]], boxes))]
  .filter(Boolean);
/** A table cell's paragraphs, each read on its own and joined by a space, so two never run together. */
const cellText = (xml, boxes) => {
  const paras = [...xml.matchAll(PARA)].flatMap((p) => paraLines(p[0], boxes));
  return paras.length ? paras.join(' ') : runText(xml);
};

function blockLines(xml, boxes) {
  const out = [];
  for (const m of xml.matchAll(/<w:tbl(?:\s[^>]*)?>[\s\S]*?<\/w:tbl>|<w:p(?:\s[^>]*)?(?<!\/)>[\s\S]*?<\/w:p>/g)) {
    if (m[0].startsWith('<w:tbl')) {
      for (const r of m[0].matchAll(/<w:tr(?:\s[^>]*)?(?<!\/)>[\s\S]*?<\/w:tr>/g)) {
        const cells = [...r[0].matchAll(/<w:tc(?:\s[^>]*)?(?<!\/)>[\s\S]*?<\/w:tc>/g)].map((c) => cellText(c[0], boxes)).filter(Boolean);
        if (cells.length) out.push(cells.join(' — '));
      }
    } else {
      out.push(...paraLines(m[0], boxes));
    }
  }
  return out;
}

/**
 * One line per `<w:p>` paragraph and per `<w:tr>` table row (cells joined ` — `), empty ones dropped.
 * A text box holds paragraphs inside its host paragraph, which would end the host at the box's first
 * `</w:p>`: each box is cut out first and read as its own lines after its host; the VML fallback, a copy
 * of the same box, is dropped.
 */
function docxLines(xml) {
  const boxes = [];
  const body = xml.replace(/<mc:Fallback(?:\s[^>]*)?>[\s\S]*?<\/mc:Fallback>/g, '')
    .replace(/<w:txbxContent(?:\s[^>]*)?>([\s\S]*?)<\/w:txbxContent>/g, (_, inner) => `<w:txbxRef n="${boxes.push(inner) - 1}"/>`);
  return blockLines(body, boxes);
}

/** A correction's line without its annotation: a replacement or addition keeps its new text, a removal is empty. */
const stripAnnotation = (l) => (/⟵\s*removed:/.test(l) ? '' : l.replace(/\s*⟵\s*(?:was:\s*".*"|added)\s*$/, ''));

/** Real-path containment of one set path; `{ abs, buf }` or `{ reason }`. */
function contain(root, realRoot, rel) {
  const lexical = path.resolve(root, rel);
  if (!within(root, lexical)) return { reason: 'outside the project' };
  const real = realPath(lexical);
  if (!real) return { reason: 'not a readable file' };
  if (!within(realRoot, real)) return { reason: 'outside the project' };
  const p = relPosix(realRoot, real);
  if (p === 'docs' || p.startsWith('docs/')) return { reason: 'outside the project' };
  try {
    if (!fs.statSync(real).isFile()) return { reason: 'not a readable file' };
    return { abs: real, buf: fs.readFileSync(real) };
  } catch { return { reason: 'not a readable file' }; }
}

/** The text form of one source: `{ textPath, loc, lines }` or `{ reason }`. */
function textForm(rel, abs, buf, sha, out) {
  const ext = path.extname(rel).toLowerCase();
  const writeForm = (lines) => {
    const dir = path.join(out, 'text');
    fs.mkdirSync(dir, { recursive: true });
    const textPath = path.join(dir, `${sha}.txt`);
    fs.writeFileSync(textPath, lines.length ? `${lines.join('\n')}\n` : '');
    return textPath;
  };
  if (TEXT_EXT.has(ext)) {
    const lines = textLines(buf.toString('utf8'));
    if (!lines.some((l) => l.trim())) return { reason: 'holds no text' };
    const dir = posix(path.dirname(rel));
    if (dir === '.agents/meeting-notes' && CORRECTION_NAME.test(path.basename(rel))) {
      const stripped = lines.map(stripAnnotation);
      return { textPath: writeForm(stripped), loc: 'line', lines: stripped.length };
    }
    return { textPath: rel, loc: 'line', lines: lines.length };
  }
  if (ext === '.docx') {
    let xml;
    try {
      xml = execFileSync('unzip', ['-p', abs, 'word/document.xml'], { maxBuffer: 256 * 1024 * 1024, stdio: ['ignore', 'pipe', 'pipe'] }).toString('utf8');
    } catch (e) {
      const msg = (e.stderr?.toString() || e.message).trim().split('\n').pop();
      return { reason: msg || 'unzip failed' };
    }
    const lines = docxLines(xml);
    if (!lines.length) return { reason: 'holds only images' };
    return { textPath: writeForm(lines), loc: 'para', lines: lines.length };
  }
  return { reason: `${ext || 'no extension'}; export it as .txt or .md` };
}

function rangesOf(n, lines, chunk, overlap) {
  const out = [];
  let from = 1;
  for (let i = 1; ; i += 1) {
    const to = Math.min(from + chunk - 1, lines);
    out.push({ id: `f${n}-${i}`, from, to });
    if (to >= lines) return out;
    from += chunk - overlap;
  }
}

function cmdPlan(o) {
  const root = o.root;
  const realRoot = fs.realpathSync.native(root);
  const paths = readList(o.set, '--set');
  if (o.withFullNotes) paths.push(...[...fullNoteSources(root)].filter(Boolean));
  const excluded = new Set(o.exclude ? readList(o.exclude, '--exclude') : []);
  const seen = new Set();
  const set = paths.filter((p) => !excluded.has(p) && !seen.has(p) && seen.add(p));
  const rec = parseRecord(readText(root, o.discovery)?.text ?? '');
  fs.mkdirSync(o.out, { recursive: true });
  const files = [];
  const out = [];
  const count = { extract: 0, second: 0, known: 0, unsupported: 0 };
  set.forEach((rel, idx) => {
    const n = idx + 1;
    const c = contain(root, realRoot, rel);
    const unsupported = (reason) => {
      files.push({ path: rel, sha12: null, textPath: null, loc: null, lines: 0, status: 'unsupported', reason, ranges: [] });
      out.push(`unsupported ${rel} — ${reason}`);
      count.unsupported += 1;
    };
    if (c.reason) { unsupported(c.reason); return; }
    const sha = sha12(c.buf);
    const t = textForm(rel, c.abs, c.buf, sha, o.out);
    if (t.reason) { unsupported(t.reason); return; }
    const read = rec.reads.find((r) => r.path === rel && r.sha === sha);
    const status = !read ? 'extract' : (read.second === 'pending' ? 'second' : 'known');
    const ranges = status === 'known' ? [] : rangesOf(n, t.lines, o.chunk, o.overlap);
    files.push({ path: rel, sha12: sha, textPath: t.textPath, loc: t.loc, lines: t.lines, status, ...(read ? { run: read.run } : {}), ranges });
    if (status === 'known') out.push(`known ${rel} ${sha} run ${read.run}`);
    else for (const r of ranges) out.push(`${status} ${rel} ${sha} ${r.id} lines ${r.from}-${r.to}`);
    count[status] += 1;
  });
  fs.writeFileSync(path.join(o.out, 'plan.json'), `${JSON.stringify({ version: 1, files }, null, 2)}\n`);
  out.push(`plan: ${count.extract} to extract · ${count.second} second only · ${count.known} known · ${count.unsupported} unsupported`);
  process.stdout.write(`${out.join('\n')}\n`);
  return 0;
}

// ---------------------------------------------------------------------------------------------
// filter
// ---------------------------------------------------------------------------------------------

function checkShape(data, file) {
  const bad = (why) => die(3, `candidate ${file} is off-shape — ${why}`);
  if (!data || typeof data !== 'object' || !Array.isArray(data.ranges)) bad('no ranges array');
  for (const r of data.ranges) {
    if (!r || typeof r.range !== 'string' || typeof r.sha12 !== 'string' || !Array.isArray(r.statements)) bad('a range result needs range, sha12, statements');
    for (const s of r.statements) {
      if (!s || !Number.isInteger(s.line) || typeof s.quote !== 'string' || !KINDS.includes(s.kind) || typeof s.covered_by !== 'string') {
        bad(`a statement of range ${r.range} needs an integer line, a quote, a kind of ${KINDS.join('|')} and covered_by`);
      }
    }
  }
}

function cmdFilter(o) {
  const root = o.root;
  const planData = readJson(o.plan, 'plan');
  if (!planData || !Array.isArray(planData.files)) die(3, `plan ${o.plan} is off-shape`);
  const ranges = new Map();
  for (const f of planData.files) for (const r of f.ranges ?? []) ranges.set(r.id, { file: f, ...r });
  const ids = loadInventory(o.drafts).ids;
  const rec = parseRecord(readText(root, o.discovery)?.text ?? '');
  const textCache = new Map();
  const textOf = (f) => {
    if (!textCache.has(f.path)) textCache.set(f.path, textLines(fs.readFileSync(path.resolve(root, f.textPath), 'utf8')));
    return textCache.get(f.path);
  };
  const shaCache = new Map();
  const currentSha = (f) => {
    if (!shaCache.has(f.path)) {
      let s = null;
      try { s = sha12(fs.readFileSync(path.resolve(root, f.path))); } catch { s = null; }
      shaCache.set(f.path, s);
    }
    return shaCache.get(f.path);
  };
  const passOk = { first: new Set(), second: new Set() };
  const rejects = [];
  const merged = new Map();

  const takeStatement = (s, r) => {
    const f = r.file;
    const loc = f.loc === 'para' ? `¶${s.line}` : `${s.line}`;
    if (s.line < r.from || s.line > r.to) { rejects.push(`reject ${f.path}:${loc} — outside range ${r.id}`); return; }
    const lines = textOf(f);
    const q = norm(s.quote);
    const first = norm(lines[s.line - 1] ?? '');
    const win = norm(lines.slice(s.line - 1, Math.min(r.to, s.line + WINDOW)).join(' '));
    const i = q ? win.indexOf(q) : -1;
    if (!q || !first || i < 0 || i >= first.length) { rejects.push(`reject ${f.path}:${loc} — not verbatim at its line`); return; }
    const key = sha12(Buffer.from(q, 'utf8'));
    const id = s.covered_by.trim();
    const active = ids.get(id)?.state === 'active';
    const k = `${f.path}\0${key}`;
    const prev = merged.get(k);
    if (prev) {
      if (!active) prev.covered = false;
      return;
    }
    merged.set(k, {
      key, path: f.path, loc, kind: s.kind, quote: q, internal: (lines[s.line - 1] ?? '').includes('[internal]'),
      covered: active, id: active ? id : undefined,
    });
  };
  const takeRange = (r, pass) => {
    const planned = ranges.get(r.range);
    if (!planned) { rejects.push(`reject range ${r.range} — unplanned`); return; }
    if (r.sha12 !== planned.file.sha12 || currentSha(planned.file) !== planned.file.sha12) {
      rejects.push(`reject range ${r.range} — sha changed`);
      return;
    }
    passOk[pass].add(r.range);
    for (const s of r.statements) takeStatement(s, planned);
  };

  for (const c of o.cands) {
    const data = readJson(c.file, 'candidate');
    checkShape(data, c.file);
    if (c.pass === 'second') { for (const r of data.ranges) takeRange(r, 'second'); continue; }
    const wrong = data.ranges.filter((r) => r.range !== c.range);
    if (wrong.length) { for (const r of wrong) rejects.push(`reject range ${r.range} — not assigned`); continue; }
    if (data.ranges.length !== 1) {
      rejects.push(`reject range ${c.range} — ${data.ranges.length ? 'more than one result' : 'no result'}`);
      continue;
    }
    takeRange(data.ranges[0], 'first');
  }

  const out = [...rejects];
  const files = [];
  for (const f of planData.files) {
    if (f.status !== 'extract' && f.status !== 'second') continue;
    const passes = f.status === 'extract' ? ['first', 'second'] : ['second'];
    const all = { first: true, second: true };
    for (const r of f.ranges) {
      for (const p of passes) {
        const okd = passOk[p].has(r.id);
        if (!okd) all[p] = false;
        out.push(`range ${r.id} ${p} ${okd ? 'ok' : 'missing'}`);
      }
    }
    files.push({
      path: f.path, sha12: f.sha12,
      first: f.status === 'extract' ? (all.first ? 'ok' : 'missing') : 'n/a',
      second: all.second ? 'ok' : 'missing',
    });
  }

  const stored = rec.stmts.map((s) => ({ ...s, n: norm(s.quote) }));
  const statements = [];
  const count = { raise: 0, covered: 0, known: 0, elsewhere: 0 };
  for (const s of merged.values()) {
    const base = { key: s.key, path: s.path, loc: s.loc, kind: s.kind, quote: s.quote, internal: s.internal };
    const same = stored.find((x) => x.key === s.key && x.path === s.path);
    const other = stored.find((x) => x.key === s.key && x.path !== s.path);
    const near = stored.find((x) => x.key !== s.key && (x.n.includes(s.quote) || s.quote.includes(x.n)));
    if (same) {
      statements.push({ ...base, status: 'known', disposition: same.disposition });
      out.push(`known ${s.key} ${s.path} ${same.disposition}`);
      count.known += 1;
    } else if (other) {
      statements.push({ ...base, status: 'known-elsewhere', disposition: other.disposition, storedPath: other.path });
      out.push(`known-elsewhere ${s.key} ${s.path} ${other.disposition} ${other.path}`);
      count.elsewhere += 1;
    } else if (near) {
      statements.push({ ...base, status: 'near', storedKey: near.key });
      out.push(`near ${s.key} ${s.path} ~ ${near.key}`);
      count.elsewhere += 1;
    } else if (s.covered) {
      statements.push({ ...base, status: 'covered', id: s.id });
      out.push(`covered ${s.key} ${s.path} ${s.id} "${s.quote}"`);
      count.covered += 1;
    } else {
      statements.push({ ...base, status: 'raise' });
      out.push(`raise ${s.key} ${s.path}:${s.loc} ${s.kind} "${s.quote}"`);
      count.raise += 1;
    }
  }
  fs.mkdirSync(path.dirname(path.resolve(o.out)), { recursive: true });
  fs.writeFileSync(o.out, `${JSON.stringify({ version: 1, files, statements }, null, 2)}\n`);
  out.push(`filter: ${count.raise} raise · ${count.covered} covered · ${count.known} known · ${count.elsewhere} elsewhere/near · ${rejects.length} reject`);
  process.stdout.write(`${out.join('\n')}\n`);
  return 0;
}

// ---------------------------------------------------------------------------------------------
// record
// ---------------------------------------------------------------------------------------------

/** Compare-and-rename: `next` replaces `file` only while its bytes are still `snapshot`. Returns 0 or 4. */
export function commitRecord({ file, snapshot, next }) {
  const tmp = path.join(path.dirname(file), `.${path.basename(file)}.${process.pid}`);
  fs.writeFileSync(tmp, next, { mode: fs.statSync(file).mode & 0o7777 });
  fs.chmodSync(tmp, fs.statSync(file).mode & 0o7777);
  if (fs.readFileSync(file, 'utf8') !== snapshot) {
    fs.unlinkSync(tmp);
    return 4;
  }
  fs.renameSync(tmp, file);
  return 0;
}

function parseDisp(file, statements) {
  let text;
  try { text = fs.readFileSync(file, 'utf8'); } catch { die(2, `--disp ${file} is not a readable file`); }
  const byPair = new Map(statements.map((s) => [`${s.key}\0${s.path}`, s]));
  const disp = [];
  const seen = new Set();
  text.split('\n').forEach((line, i) => {
    if (!line.trim()) return;
    const f = line.split('\t');
    if (f.length !== 3 || !/^[0-9a-f]{12}$/.test(f[0]) || !f[1]) die(2, `malformed --disp line ${i + 1}: ${line}`);
    const [key, p, d] = f;
    if (![...STORED, ...JUDGED].some((x) => d.startsWith(x))) die(2, `--disp line ${i + 1}: unknown disposition "${d}"`);
    const pair = `${key}\0${p}`;
    if (!byPair.has(pair)) die(2, `--disp line ${i + 1}: ${key} ${p} is not a statement of the filter output`);
    if (seen.has(pair)) die(2, `--disp line ${i + 1}: ${key} ${p} judged twice`);
    seen.add(pair);
    disp.push({ key, path: p, disposition: d, stmt: byPair.get(pair) });
  });
  const unjudged = statements.filter((s) => ['raise', 'covered', 'known-elsewhere', 'near'].includes(s.status) && !seen.has(`${s.key}\0${s.path}`));
  if (unjudged.length) die(2, `unjudged: ${unjudged.map((s) => `${s.key} ${s.path}`).join(', ')}`);
  return disp;
}

function checkTargets(disp, root, snapshot, dor) {
  const ids = dor ? null : loadInventory(root).ids;
  const open = openQuestions(snapshot);
  for (const x of disp) {
    const stale = (id) => die(2, `stale disposition: ${x.key} ${x.path} — ${id}`);
    const d = x.disposition;
    if (d.startsWith('open → Q-')) {
      const q = /^open → (Q-\d+)/.exec(d)?.[1];
      if (!q || !open.has(q)) stale(q ?? d);
    }
    if (!dor && (d.startsWith('in scope → ') || d.startsWith('covered — '))) {
      const named = d.slice(d.indexOf(d.startsWith('in scope') ? '→' : '—') + 1).match(ID) ?? [];
      if (!named.length) stale('no id');
      for (const id of named) if (ids.get(id)?.state !== 'active') stale(id);
    }
  }
}

function cmdRecord(o) {
  const root = o.root;
  const planData = readJson(o.plan, 'plan');
  const filterData = readJson(o.filter, 'filter output');
  if (!planData || !Array.isArray(planData.files)) die(3, `plan ${o.plan} is off-shape`);
  if (!filterData || !Array.isArray(filterData.files) || !Array.isArray(filterData.statements)) die(3, `filter output ${o.filter} is off-shape`);
  const disp = parseDisp(o.disp, filterData.statements);

  const file = path.resolve(root, o.discovery);
  const dir = path.dirname(file);
  for (const p of [dir, file]) {
    let st;
    try { st = fs.lstatSync(p); } catch { die(3, `${path.relative(root, p) || p} does not exist`); }
    if (st.isSymbolicLink()) die(3, `${path.relative(root, p)} is a symlink`);
  }
  if (!fs.statSync(file).isFile()) die(3, `${path.relative(root, file)} is not a regular file`);
  const lock = path.join(dir, '.discover-runs.lock');
  try { fs.mkdirSync(lock); } catch {
    die(3, `another write is running (${path.relative(root, lock)}) — if no /discover run is active, remove that empty directory and retry`);
  }
  try {
    const snapshot = fs.readFileSync(file, 'utf8');
    const last = lastRun(snapshot);
    if (last !== o.run) die(4, `record moved — last run is ${last ?? 'none'}, expected ${o.run}`);
    checkTargets(disp, root, snapshot, o.dor);

    const rec = parseRecord(snapshot);
    const reads = [];
    if (!o.dor) {
      for (const f of planData.files) {
        const fr = filterData.files.find((x) => x.path === f.path && x.sha12 === f.sha12);
        if (!fr) continue;
        if (f.status === 'extract' && fr.first === 'ok') reads.push({ path: f.path, line: `- read ${f.path}@${f.sha12} · run ${o.run} · first ok · second ${fr.second === 'ok' ? 'ok' : 'pending'}` });
        if (f.status === 'second' && fr.second === 'ok') reads.push({ path: f.path, line: `- read ${f.path}@${f.sha12} · run ${o.run} · first ok · second ok` });
      }
    }
    const have = new Set(rec.stmts.map((s) => `${s.key}\0${s.path}`));
    const stmts = [];
    for (const x of disp) {
      const pair = `${x.key}\0${x.path}`;
      if (!(o.dor ? DOR_STORED : STORED).some((p) => x.disposition.startsWith(p)) || have.has(pair)) continue;
      have.add(pair);
      const s = x.stmt;
      stmts.push(`- \`${s.key}\` · ${s.path}:${s.loc} · ${s.kind} · ${s.internal ? '[internal] ' : ''}"${s.quote}" → ${x.disposition}`);
    }
    if (!reads.length && !stmts.length) {
      process.stdout.write(`recorded: run ${o.run} · read 0 · statements 0\n`);
      return 0;
    }

    let lines = [...rec.lines];
    if (rec.start >= 0) {
      if (rec.readAt < 0 || rec.stmtAt < 0 || rec.readAt > rec.stmtAt) die(3, `${HEADING} in ${path.relative(root, file)} lacks its **Coverage read:** or **Statements:** line`);
      const added = [];
      for (const r of reads) {
        const old = rec.reads.find((x) => x.path === r.path);
        if (old) lines[old.i] = r.line;
        else added.push(r.line);
      }
      const lastStmt = rec.stmts.length ? rec.stmts[rec.stmts.length - 1].i : rec.stmtAt;
      lines.splice(lastStmt + 1, 0, ...stmts);
      const lastRead = rec.reads.length ? rec.reads[rec.reads.length - 1].i : rec.readAt;
      lines.splice(lastRead + 1, 0, ...added);
    } else {
      const section = [HEADING, '', NOTE, '', '**Coverage read:**', ...reads.map((r) => r.line), '', '**Statements:**', ...stmts];
      const dor = lines.findIndex((l, i) => !rec.fenced[i] && l.startsWith('## Definition of Ready'));
      if (dor >= 0) lines = [...lines.slice(0, dor), ...section, '', ...lines.slice(dor)];
      else {
        const body = lines[lines.length - 1] === '' ? lines.slice(0, -1) : lines;
        lines = [...body, '', ...section, ''];
      }
    }
    if (commitRecord({ file, snapshot, next: lines.join('\n') }) !== 0) die(4, `${path.relative(root, file)} changed during the write — run /discover again`);
    process.stdout.write(`recorded: run ${o.run} · read ${reads.length} · statements ${stmts.length}\n`);
    return 0;
  } finally {
    fs.rmdirSync(lock);
  }
}

// ---------------------------------------------------------------------------------------------
// CLI
// ---------------------------------------------------------------------------------------------

const FLAGS = {
  plan: { value: ['--set', '--out', '--exclude', '--discovery', '--chunk', '--overlap', '--root'], bool: ['--with-full-notes'], need: ['--set', '--out'] },
  filter: { value: ['--plan', '--drafts', '--cand', '--out', '--discovery', '--root'], bool: [], need: ['--plan', '--drafts', '--out'] },
  record: { value: ['--run', '--plan', '--filter', '--disp', '--discovery', '--root'], bool: ['--dor'], need: ['--run', '--plan', '--filter', '--disp'] },
};

function parseArgs(sub, rest) {
  const spec = FLAGS[sub];
  const v = { cands: [] };
  for (let i = 0; i < rest.length; i += 1) {
    const a = rest[i];
    if (spec.bool.includes(a)) { v[a] = true; continue; }
    if (!spec.value.includes(a)) die(2, `${sub}: unknown argument "${a}"`);
    const val = rest[i + 1];
    if (val === undefined) die(2, `${a} needs a value`);
    i += 1;
    if (a === '--cand') {
      const first = /^first:([^=]+)=(.+)$/.exec(val);
      const second = /^second:(.+)$/.exec(val);
      if (first) v.cands.push({ pass: 'first', range: first[1], file: first[2] });
      else if (second) v.cands.push({ pass: 'second', file: second[1] });
      else die(2, `--cand must be first:<range id>=<json> or second:<json>, got "${val}"`);
    } else v[a] = val;
  }
  for (const n of spec.need) if (v[n] === undefined) die(2, `${sub} needs ${n}`);
  const int = (flag, dflt) => {
    if (v[flag] === undefined) return dflt;
    if (!/^\d+$/.test(v[flag])) die(2, `${flag} must be an integer, got "${v[flag]}"`);
    return Number(v[flag]);
  };
  const o = {
    root: path.resolve(v['--root'] ?? process.cwd()),
    discovery: v['--discovery'] ?? 'docs/discovery.md',
    set: v['--set'], out: v['--out'], exclude: v['--exclude'], withFullNotes: !!v['--with-full-notes'],
    plan: v['--plan'], drafts: v['--drafts'], cands: v.cands, filter: v['--filter'], disp: v['--disp'], dor: !!v['--dor'],
    chunk: int('--chunk', 600), overlap: int('--overlap', 20), run: v['--run'] === undefined ? undefined : int('--run', 0),
  };
  if (o.chunk <= 0 || o.overlap >= o.chunk) die(2, `--chunk must be > 0 and --overlap below it, got ${o.chunk} / ${o.overlap}`);
  if (sub === 'record' && o.run < 1) die(2, '--run must be a run number ≥ 1');
  return o;
}

export async function main(argv = process.argv.slice(2)) {
  try {
    await loadChecker();
    const [sub, ...rest] = argv;
    if (!FLAGS[sub]) die(2, sub ? `unknown subcommand "${sub}" — plan, filter or record` : 'missing subcommand — plan, filter or record');
    const o = parseArgs(sub, rest);
    if (sub === 'plan') return cmdPlan(o);
    if (sub === 'filter') return cmdFilter(o);
    return cmdRecord(o);
  } catch (e) {
    if (!(e instanceof Exit)) throw e;
    process.stderr.write(`discover-coverage: ${e.message}\n`);
    return e.code;
  }
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  main().then((code) => { process.exitCode = code; }, (err) => {
    process.stderr.write(`discover-coverage: ${err.message}\n`);
    process.exitCode = 1;
  });
}
