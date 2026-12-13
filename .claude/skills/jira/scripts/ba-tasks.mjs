#!/usr/bin/env node
// Extract the Jira creates of an approved /brainstorm-ba requirements spec: one jira_create_issue
// payload per ready Task block of its `## Tasks`, the description being the bytes between the
// block's body markers, unchanged (#462). Read by /jira create --ba-spec (references/ba-create-pattern.md).
// Each Task block may carry a `- **Key:**` receipt (#463): `pending <UTC> <nonce>` before the create,
// `<KEY> (unverified)` once the key is back, `<KEY>` after verify. A Task with a receipt is never
// creatable again; `receipt` and `verify` are the only writers, one line, under `<spec>.ba-lock`.
//
//   node ba-tasks.mjs <spec> [--task <id>]
//   node ba-tasks.mjs receipt <spec> <id> pending --sha <sha> | <KEY> --attempt <nonce> | <KEY> --existing | clear --attempt <nonce>
//   node ba-tasks.mjs jql <spec> <id>
//   node ba-tasks.mjs match <spec> <id> --read <summary.json> --search <page.json> [--search <page.json>]…
//   node ba-tasks.mjs verify <spec> <id> --issue <issue.json> [--candidate <KEY>]
//   node ba-tasks.mjs criteria <markdown>
//
// Exits 0 ok (JSON on stdout) · 1 refusal (every problem on stderr, nothing on stdout) · 2 usage /
// unreadable input · 3 mismatch or an incomplete search (JSON on stdout). No network.
import {
  readFileSync, writeFileSync, renameSync, chmodSync, statSync, lstatSync, realpathSync, mkdirSync, rmSync,
} from 'node:fs';
import { createHash, randomBytes } from 'node:crypto';
import { join } from 'node:path';
import { fenceScanner, JIRA_ISSUE_KEY_SOURCE } from '../../../lib/backlog-check.mjs';

const usage = 'usage: node ba-tasks.mjs [receipt|jql|match|verify|criteria] <spec> … (see the header)';
const die = (msg) => { process.stderr.write(`ba-tasks: ${msg}\n`); process.exit(2); };
const refuse = (problems) => {
  for (const p of problems) process.stderr.write(`ba-tasks: ${p}\n`);
  process.exit(1);
};
// Thrown instead of die/refuse inside the locked section, so the lock is released before the exit.
class Refusal extends Error {
  constructor(problems, code = 1) { super(problems.join('; ')); this.problems = problems; this.code = code; }
}

const ISSUE_KEY = new RegExp(`^${JIRA_ISSUE_KEY_SOURCE}$`);
const KEY_VALUE = new RegExp(`^(?:pending (\\d{4}-\\d\\d-\\d\\dT\\d\\d:\\d\\d:\\d\\dZ) ([0-9a-f]{8})|(${JIRA_ISSUE_KEY_SOURCE})( \\(unverified\\))?)$`);
const HEADING = /^### (T\d+) — (.+)$/;
const FIELD = /^- \*\*(State|Size|Target|Key):\*\* ?(.*)$/;
const BODY_FIELD = /^- \*\*Body:\*\*\s*$/;
const TARGET = new RegExp(`^jira (Task|Bug) · parent (${JIRA_ISSUE_KEY_SOURCE}) · labels (.+)$`);
const ACCEPTANCE = /^#{1,6}\s+acceptance(\s+criteria)?\s*:?\s*$/i;
const ACCEPTANCE_TEXT = /^acceptance(\s+criteria)?\s*:?$/i;
// URLs go first (any-case file:// stays), so a path after a URL's field separator is still checked.
const URL = /\b(?!file:)[a-z][a-z0-9+.-]*:\/\/[^\s|,)\]>"'`]+/gi;
const WS = /(^|[\s"'`*_([<=:;,|])(\/Users\/|\/home\/|\/root\/|\/private\/|\/Volumes\/|\/var\/folders\/|\/tmp\/|~\/|[A-Za-z]:[\\/]|file:\/\/|\\\\[^\\\s]+\\)/mi;

const workstationPath = (s) => WS.test(s.replace(URL, ' '));

function parseKey(value) {
  const m = KEY_VALUE.exec(value);
  if (!m) return null;
  if (m[1]) return { kind: 'pending', since: m[1], attempt: m[2], value };
  return { kind: 'key', key: m[3], unverified: Boolean(m[4]), value };
}

// The whole spec: blocks, problems and the extract's lists. Never exits.
function parseSpec(text) {
  const raw = text.split('\n');
  const starts = [];
  for (let i = 0, off = 0; i < raw.length; off += raw[i].length + 1, i += 1) starts.push(off);
  const lines = raw.map((l) => l.replace(/\r$/, ''));

  const problems = [];
  const blocks = [];
  const scan = fenceScanner();
  let headerEnd = lines.length;
  let tasksSections = 0;
  let inTasks = false;
  let tasksEnd = null;
  let cur = null;
  let body = null; // { block, start } while inside an open body

  for (let i = 0; i < lines.length; i += 1) {
    const line = lines[i];
    const fenced = scan(raw[i]);
    if (body) {
      if (!fenced && line === `<!-- /body:${body.block.id} -->`) {
        body.block.description = text.slice(body.start, starts[i]);
        body.block.closed = true;
        body = null;
      }
      continue;
    }
    if (!fenced && inTasks && /^## T\d+\b/.test(line)) {
      // a Task heading one level too high must not end ## Tasks and drop the Tasks after it
      problems.push(`stray line ${i + 1}: "${line.slice(0, 40)}"`);
      cur = null;
      continue;
    }
    if (!fenced && /^## /.test(line)) {
      if (headerEnd === lines.length) headerEnd = i;
      if (inTasks && tasksEnd === null) tasksEnd = i;
      inTasks = /^## Tasks\s*$/.test(line);
      if (inTasks) {
        tasksSections += 1;
        if (tasksSections > 1) inTasks = false;
      }
      cur = null;
      continue;
    }
    if (!inTasks || line.trim() === '') continue;
    const stray = () => problems.push(`stray line ${i + 1}: "${line.slice(0, 40)}"`);
    if (fenced) { stray(); continue; }
    const h = HEADING.exec(line);
    if (h) {
      cur = { id: h[1], title: h[2].trimEnd(), State: [], Size: [], Target: [], Key: [], keyIdx: [], Body: 0,
        bodyIdx: null, headIdx: i, opened: false, closed: false };
      blocks.push(cur);
      continue;
    }
    if (!cur || cur.opened) { stray(); continue; }
    const f = FIELD.exec(line);
    if (f) {
      cur[f[1]].push(f[2].trimEnd());
      if (f[1] === 'Key') cur.keyIdx.push(i);
      continue;
    }
    if (BODY_FIELD.test(line)) { cur.Body += 1; cur.bodyIdx = i; continue; }
    if (line === `<!-- body:${cur.id} -->`) {
      cur.opened = true;
      body = { block: cur, start: i + 1 < starts.length ? starts[i + 1] : text.length };
      continue;
    }
    stray();
  }
  const sectionEnd = tasksEnd ?? lines.length;
  blocks.forEach((b, n) => {
    // The dry-run's fingerprint: the block's raw lines up to the next block or the end of ## Tasks,
    // the receipt left out (it changes on purpose).
    const end = n + 1 < blocks.length ? blocks[n + 1].headIdx : sectionEnd;
    const kept = [];
    for (let i = b.headIdx; i < end; i += 1) if (!b.keyIdx.includes(i)) kept.push(raw[i]);
    b.sha = createHash('sha256').update(kept.join('\n')).digest('hex');
  });

  // Header: everything before the first section heading.
  const header = lines.slice(0, headerEnd);
  const kinds = header.filter((l) => l.startsWith('**Kind:** '));
  const statuses = header.filter((l) => l.startsWith('**Status:** '));
  const headerProblems = [];
  if (kinds.length !== 1 || !/^\*\*Kind:\*\* requirements\s*$/.test(kinds[0])) {
    headerProblems.push('not a requirements spec (no single **Kind:** requirements in the header)');
  }
  if (statuses.length !== 1 || !/^\*\*Status:\*\* Approved\b/.test(statuses[0])) {
    headerProblems.push('status is not Approved (or not a single **Status:** line) — approve it in /brainstorm-ba first');
  }

  if (tasksSections === 0) problems.push('no ## Tasks section');
  if (tasksSections > 1) problems.push('more than one ## Tasks section');
  if (tasksSections > 0 && blocks.length === 0) {
    problems.push('## Tasks has no "### T<n> — <title>" block — not a Task-block spec (written before #462 or with a backlog)');
  }

  const seen = new Set();
  const tasks = [];
  const held = [];
  const created = [];
  const unverified = [];
  const pending = [];
  const ready = new Map();
  for (const b of blocks) {
    const p = (msg) => problems.push(`${b.id}: ${msg}`);
    if (seen.has(b.id)) p('duplicate id');
    seen.add(b.id);
    if (b.title === '') p('empty title');
    for (const k of ['State', 'Size', 'Target']) {
      if (b[k].length === 0) p(`missing - **${k}:** line`);
      if (b[k].length > 1) p(`more than one - **${k}:** line`);
    }
    if (b.Body === 0) p('missing - **Body:** line');
    if (b.Body > 1) p('more than one - **Body:** line');
    if (!b.opened) p(`no <!-- body:${b.id} --> marker`);
    else if (!b.closed) p(`no closing <!-- /body:${b.id} --> marker`);
    else if (b.description.trim() === '') p('empty body');
    b.receipt = null;
    if (b.Key.length > 1) p('more than one - **Key:** line');
    else if (b.Key.length === 1) {
      b.receipt = parseKey(b.Key[0]);
      if (!b.receipt) p('bad - **Key:** line');
    }
    const size = b.Size.length === 1 ? b.Size[0] : null;
    if (size !== null && !/^(M|H|XH)$/.test(size)) p(`size "${size}" is not M, H or XH`);
    let isReady = false;
    let ref = null;
    if (b.State.length === 1) {
      const s = b.State[0];
      const hm = /^held — (.+)$/.exec(s);
      if (s === 'ready') isReady = true;
      else if (hm) ref = hm[1];
      else p(`state "${s}" is not "ready" or "held — <ref>"`);
    }
    if (ref !== null) {
      if (b.Key.length) p('a held Task has a receipt');
      held.push({ id: b.id, title: b.title, size, held: ref });
      continue;
    }
    if (!isReady || b.Target.length !== 1) continue;
    const t = TARGET.exec(b.Target[0]);
    if (!t) { p('target is not "jira Task|Bug · parent <KEY> · labels …"'); continue; }
    const labels = t[3].trim() === '—' ? [] : t[3].split(',').map((l) => l.trim());
    const bad = labels.filter((l) => !/^\S+$/.test(l));
    for (const l of bad) p(`bad label "${l}"`);
    if (bad.length) continue;
    if (workstationPath(b.title)) p('workstation path in title');
    if (labels.some(workstationPath)) p('workstation path in label');
    if (b.closed && workstationPath(b.description)) p('workstation path in body');
    const parent = t[2];
    Object.assign(b, { type: t[1], parent });
    ready.set(b.id, b);
    const r = b.receipt;
    if (r?.kind === 'pending') pending.push({ id: b.id, title: b.title, since: r.since, attempt: r.attempt });
    else if (r?.kind === 'key') (r.unverified ? unverified : created).push({ id: b.id, title: b.title, key: r.key });
    else if (b.Key.length === 0) {
      tasks.push({
        id: b.id,
        title: b.title,
        size,
        sha: b.sha,
        create: {
          project_key: parent.slice(0, parent.lastIndexOf('-')),
          summary: b.title,
          issue_type: t[1],
          description: b.description,
          additional_fields: JSON.stringify({ parent, ...(labels.length ? { labels } : {}) }),
        },
      });
    }
  }
  return { raw, blocks, seen, problems, headerProblems, tasks, held, created, unverified, pending, ready };
}

// ---- acceptance criteria -------------------------------------------------------------------------
// One criterion as plain text: code spans literal (delimiters dropped); escapes, strong emphasis and
// link syntax removed outside them; whitespace collapsed.
function toText(item) {
  const plain = (s) => s.replace(/\\([!-/:-@[-`{-~])/g, '$1').replace(/\*\*|__/g, '').replace(/\[([^\]]*)\]\([^)]*\)/g, '$1');
  let out = '';
  let rest = '';
  let i = 0;
  while (i < item.length) {
    if (item[i] !== '`') { rest += item[i]; i += 1; continue; }
    let n = 0;
    while (item[i + n] === '`') n += 1;
    let close = -1;
    for (let j = i + n; j < item.length;) {
      if (item[j] !== '`') { j += 1; continue; }
      let m = 0;
      while (item[j + m] === '`') m += 1;
      if (m === n) { close = j; break; }
      j += m;
    }
    if (close < 0) { rest += item.slice(i, i + n); i += n; continue; }
    let span = item.slice(i + n, close);
    if (span.length > 1 && span.startsWith(' ') && span.endsWith(' ') && span.trim() !== '') span = span.slice(1, -1);
    out += plain(rest) + span;
    rest = '';
    i = close + n;
  }
  out += plain(rest);
  return out.replace(/\s+/g, ' ').trim();
}

// The `## Acceptance` / `## Acceptance Criteria` section of a Markdown body and its top-level items.
function criteriaOf(markdown) {
  const raw = markdown.split('\n');
  const lines = raw.map((l) => l.replace(/\r$/, ''));
  const scan = fenceScanner();
  const fenced = raw.map((l) => scan(l));
  const start = lines.findIndex((l, i) => !fenced[i] && ACCEPTANCE.test(l));
  if (start < 0) return { criteria: null, nextHeading: null, unreadable: false };
  let end = start + 1;
  while (end < lines.length && (fenced[end] || !/^#{1,6}\s/.test(lines[end]))) end += 1;
  const nextHeading = end < lines.length ? lines[end].replace(/^#{1,6}\s+/, '').replace(/\s+#+\s*$/, '').trim() : null;
  const section = lines.slice(start + 1, end);
  const MARKER = /^( {0,3})(?:[-*+]|\d+[.)])\s+/;
  const indents = section.map((l) => MARKER.exec(l)?.[1].length).filter((n) => n !== undefined);
  const items = [];
  if (indents.length) {
    const top = Math.min(...indents);
    let cur = null;
    for (const l of section) {
      if (l.trim() === '') continue;
      const m = MARKER.exec(l);
      const indent = l.length - l.trimStart().length;
      if (m && m[1].length === top) {
        cur = [l.slice(m[0].length).replace(/^\[[ xX]\]\s+/, '')];
        items.push(cur);
      } else if (cur && indent > top) cur.push(l.trim());
      else cur = null;
    }
  }
  const criteria = items.map((parts) => toText(parts.join(' ')));
  const unreadable = criteria.length === 0 && section.some((l) => l.trim() !== '');
  return { criteria, nextHeading, unreadable };
}

// ---- shared helpers ------------------------------------------------------------------------------
const flag = (args, name) => { const i = args.indexOf(name); return i >= 0 ? args[i + 1] : undefined; };
const flags = (args, name) => args.flatMap((a, i) => (a === name && i + 1 < args.length ? [args[i + 1]] : []));
const lit = (s) => `"${s.replace(/\\/g, '\\\\').replace(/"/g, '\\"')}"`;

function readText(path) {
  try { return readFileSync(path, 'utf8'); } catch { return die(`cannot read ${path}`); }
}
function readLocked(path) {
  try { return readFileSync(path, 'utf8'); } catch { throw new Refusal([`cannot read ${path}`], 2); }
}
// A saved MCP result: plain JSON, a JSON string, or {result: "<json>"}.
function readJson(path, what) {
  const parse = (s) => { try { return JSON.parse(s); } catch { return undefined; } };
  let x = parse(readText(path));
  if (typeof x === 'string') x = parse(x);
  if (x && typeof x === 'object' && !Array.isArray(x) && typeof x.result === 'string') x = parse(x.result);
  if (x === undefined) die(`${what} ${path} is not readable JSON`);
  return x;
}
function now() {
  const v = process.env.BA_TASKS_NOW;
  const d = v ? new Date(v) : new Date();
  if (Number.isNaN(d.getTime())) die(`BA_TASKS_NOW "${v}" is not a date`);
  return d;
}
const iso = (d) => `${d.toISOString().slice(0, 19)}Z`;

// A spec the extractor refuses is never judged or written.
function checkedSpec(text) {
  const a = parseSpec(text);
  if (a.headerProblems.length) throw new Refusal(a.headerProblems);
  if (a.problems.length) throw new Refusal(a.problems);
  return a;
}
function readyBlock(a, id) {
  const b = a.ready.get(id);
  if (b) return b;
  const h = a.held.find((x) => x.id === id);
  if (h) throw new Refusal([`${id} is held — ${h.held}`]);
  if (!a.seen.has(id)) throw new Refusal([`${id}: no such Task in ## Tasks`]);
  throw new Refusal([`${id} is not a ready jira Task`]);
}
function pendingBlock(a, id) {
  const b = readyBlock(a, id);
  if (b.receipt?.kind !== 'pending') throw new Refusal([`${id} is not pending`]);
  return b;
}
const recordedKeys = (a) => new Map(a.blocks.filter((b) => b.receipt?.kind === 'key').map((b) => [b.receipt.key, b.id]));

// Run fn; a Refusal becomes stderr lines and its exit code — after the finally of any lock.
function settle(fn) {
  let caught = null;
  let result;
  try { result = fn(); } catch (e) { caught = e; }
  return { result, caught };
}
function exitOn(caught) {
  if (!caught) return;
  if (!(caught instanceof Refusal)) throw caught;
  for (const p of caught.problems) process.stderr.write(`ba-tasks: ${p}\n`);
  process.exit(caught.code);
}
const guarded = (fn) => { const { result, caught } = settle(fn); exitOn(caught); return result; };

// The spec's real path: a symlink or a hard link would let the lock guard another name.
function realSpec(specPath) {
  let st;
  try { st = lstatSync(specPath); } catch { return die(`cannot read ${specPath}`); }
  if (st.isSymbolicLink()) refuse([`${specPath} is a symlink — run on the spec file itself`]);
  if (st.nlink > 1) refuse([`${specPath} has a hard link — copy it to a file of its own first`]);
  return realpathSync(specPath);
}

function withLock(real, fn) {
  const lock = `${real}.ba-lock`;
  const owner = join(lock, 'owner');
  const nonce = randomBytes(8).toString('hex');
  try { mkdirSync(lock, { mode: 0o700 }); } catch (e) {
    if (e.code !== 'EEXIST') return die(`cannot create ${lock}: ${e.code}`);
    let pid = '?';
    try { const o = JSON.parse(readFileSync(owner, 'utf8')); if (Number.isInteger(o?.pid)) pid = o.pid; } catch { /* unreadable */ }
    return refuse([`lock held by pid ${pid}: ${lock} — remove it when no /jira create --ba-spec run is active`]);
  }
  let out;
  try {
    out = settle(() => {
      const tmp = join(lock, `owner.tmp.${process.pid}`);
      writeFileSync(tmp, `${JSON.stringify({ pid: process.pid, nonce })}\n`, { mode: 0o600 });
      renameSync(tmp, owner);
      return fn();
    });
  } finally {
    // Release only our own lock.
    try { if (JSON.parse(readFileSync(owner, 'utf8'))?.nonce === nonce) rmSync(lock, { recursive: true, force: true }); } catch { /* not ours */ }
  }
  exitOn(out.caught);
  return out.result;
}

// Replace, insert or remove the block's Key line; every other byte stays.
function writeKey(real, a, b, value) {
  const raw = a.raw.slice();
  const eol = raw[b.bodyIdx].endsWith('\r') ? '\r' : '';
  const line = `- **Key:** ${value}${eol}`;
  if (b.keyIdx.length === 0) raw.splice(b.bodyIdx, 0, line);
  else if (value === null) raw.splice(b.keyIdx[0], 1);
  else raw[b.keyIdx[0]] = line;
  const mode = statSync(real).mode & 0o7777;
  const tmp = `${real}.tmp.${process.pid}`;
  writeFileSync(tmp, raw.join('\n'), { mode });
  chmodSync(tmp, mode);
  renameSync(tmp, real);
}

// ---- receipt -------------------------------------------------------------------------------------
function receipt(args) {
  const [specPath, id, value, ...rest] = args;
  if (!specPath || !/^T\d+$/.test(id ?? '') || !value) die(usage);
  if (value !== 'pending' && value !== 'clear' && !ISSUE_KEY.test(value)) die(`"${value}" is not pending, clear or an issue key`);
  for (let i = 0; i < rest.length; i += 1) {
    if (rest[i] === '--existing') continue;
    if ((rest[i] === '--sha' || rest[i] === '--attempt') && rest[i + 1] !== undefined) { i += 1; continue; }
    die(usage);
  }
  const sha = flag(rest, '--sha');
  const attempt = flag(rest, '--attempt');
  const existing = rest.includes('--existing');
  const envNonce = process.env.BA_TASKS_NONCE;
  if (envNonce !== undefined && !/^[0-9a-f]{8}$/.test(envNonce)) die('BA_TASKS_NONCE must be 8 lowercase hex digits');
  const at = iso(now());
  const real = realSpec(specPath);
  const written = withLock(real, () => {
    const a = checkedSpec(readLocked(real));
    const b = readyBlock(a, id);
    const r = b.receipt;
    const current = r ? r.value : 'no - **Key:** line';
    let next;
    if (value === 'pending') {
      if (sha === undefined) throw new Refusal([`${id}: pending needs --sha <sha> from the dry-run extraction`]);
      if (sha !== b.sha) throw new Refusal([`${id} changed since the dry-run — extract again`]);
      if (r) throw new Refusal([`${id} already has - **Key:** ${r.value}`]);
      next = `pending ${at} ${envNonce ?? randomBytes(4).toString('hex')}`;
    } else if (value === 'clear') {
      if (r?.kind === 'key') throw new Refusal([`${id} holds the key ${r.key} — a key is never cleared`]);
      if (attempt === undefined || r?.attempt !== attempt) throw new Refusal([`${id}: attempt ${attempt ?? '(none)'} does not match ${current}`]);
      next = null;
    } else {
      if (existing) {
        if (r) throw new Refusal([`${id} already has - **Key:** ${r.value}`]);
      } else if (attempt === undefined || r?.kind !== 'pending' || r.attempt !== attempt) {
        throw new Refusal([`${id}: attempt ${attempt ?? '(none)'} does not match ${current}`]);
      }
      const other = recordedKeys(a).get(value);
      if (other !== undefined && other !== id) throw new Refusal([`${value} is held by ${other}`]);
      next = `${value} (unverified)`;
    }
    writeKey(real, a, b, next);
    return next;
  });
  if (written !== null) process.stdout.write(`${written}\n`);
}

// ---- jql / match ---------------------------------------------------------------------------------
function jql(args) {
  const [specPath, id] = args;
  if (args.length !== 2 || !/^T\d+$/.test(id ?? '')) die(usage);
  const b = guarded(() => pendingBlock(checkedSpec(readText(specPath)), id));
  const minutes = Math.ceil((now().getTime() - Date.parse(b.receipt.since)) / 60000) + 10;
  const project = b.parent.slice(0, b.parent.lastIndexOf('-'));
  process.stdout.write(`project = ${lit(project)} AND reporter = currentUser() AND created >= "-${minutes}m" ORDER BY created ASC\n`);
}

function match(args) {
  const [specPath, id, ...rest] = args;
  const read = flag(rest, '--read');
  const searches = flags(rest, '--search');
  if (!specPath || !/^T\d+$/.test(id ?? '') || !read || !searches.length) die(usage);
  const summary = readJson(read, 'summary');
  const pages = searches.map((f) => readJson(f, 'page'));
  const a = guarded(() => checkedSpec(readText(specPath)));
  const b = guarded(() => pendingBlock(a, id));
  const summaryOf = (i) => i?.summary ?? i?.fields?.summary;
  const issues = pages.flatMap((p) => (p && Array.isArray(p.issues) ? p.issues : []));
  const pageKeys = new Set(issues.map((i) => i?.key));
  const keys = Array.isArray(summary?.keys) ? new Set(summary.keys) : null;
  const complete = summary?.status === 'complete' && keys !== null
    && pages.every((p) => p && Array.isArray(p.issues))
    && issues.every((i) => i && typeof i.key === 'string' && typeof summaryOf(i) === 'string')
    && pageKeys.size === keys.size && [...keys].every((k) => pageKeys.has(k));
  const recorded = recordedKeys(a);
  const candidates = [];
  if (complete) {
    for (const i of issues) {
      if (summaryOf(i) !== b.title || recorded.has(i.key) || candidates.some((c) => c.key === i.key)) continue;
      candidates.push({ key: i.key, summary: summaryOf(i) });
    }
  }
  process.stdout.write(`${JSON.stringify({ complete, candidates }, null, 2)}\n`);
  process.exit(complete ? 0 : 3);
}

// ---- verify --------------------------------------------------------------------------------------
const textOf = (node) => (node?.type === 'text' && typeof node.text === 'string' ? node.text
  : Array.isArray(node?.content) ? node.content.map(textOf).join('') : '');
// ADF block nodes in document order: a heading, or a leaf block with its joined text.
function adfEntries(node, out = []) {
  for (const c of node.content ?? []) {
    if (c?.type === 'heading') out.push({ kind: 'heading', text: textOf(c) });
    else if (Array.isArray(c?.content) && c.content.some((x) => x?.type !== 'text' && x?.type !== 'hardBreak')) adfEntries(c, out);
    else out.push({ kind: 'block', text: textOf(c) });
  }
  return out;
}

const WORD = /[\p{L}\p{N}]/u;
// Each criterion in order, from the end of the previous match, never inside a longer word or number.
function missingInOrder(text, criteria) {
  const missing = [];
  let pos = 0;
  for (const c of criteria) {
    let at = text.indexOf(c, pos);
    while (at >= 0) {
      const okBefore = !WORD.test(c[0]) || !WORD.test(text[at - 1] ?? '');
      const okAfter = !WORD.test(c[c.length - 1]) || !WORD.test(text[at + c.length] ?? '');
      if (okBefore && okAfter) break;
      at = text.indexOf(c, at + 1);
    }
    if (at < 0) missing.push(c);
    else pos = at + c.length;
  }
  return missing;
}

function compareIssue(b, issue) {
  const differences = [];
  const notes = [];
  const diff = (field, spec, got) => differences.push({ field, spec, issue: got });
  const summary = issue.summary ?? issue.fields?.summary ?? null;
  if (summary !== b.title) diff('summary', b.title, summary);
  const parent = issue.fields?.parent?.key ?? issue.parent?.key ?? (typeof issue.parent === 'string' ? issue.parent : null);
  if (parent === null) { notes.push('parent field empty — check the Epic Link by hand'); diff('parent', b.parent, null); }
  else if (parent !== b.parent) diff('parent', b.parent, parent);
  const typeName = (t) => (typeof t === 'string' ? t : t?.name);
  const type = typeName(issue.issue_type) ?? typeName(issue.issuetype) ?? typeName(issue.fields?.issuetype) ?? null;
  if (type !== b.type) diff('type', b.type, type);

  const { criteria, nextHeading, unreadable } = criteriaOf(b.description);
  if (criteria === null) { notes.push('no criteria section in the approved body'); return { differences, notes }; }
  if (unreadable) { diff('criteria', 'acceptance section', 'section not readable'); return { differences, notes }; }
  const desc = issue.description ?? issue.fields?.description;
  let region = null;
  if (typeof desc === 'string') {
    const lines = desc.split('\n').map((l) => l.trim());
    const start = lines.findIndex((l) => ACCEPTANCE_TEXT.test(l));
    if (start < 0) diff('criteria', 'acceptance section', 'acceptance heading not found in the issue');
    else if (nextHeading === null) region = lines.slice(start + 1);
    else {
      const end = lines.findIndex((l, i) => i > start && l === nextHeading);
      if (end < 0) diff('criteria', `acceptance section up to "${nextHeading}"`, 'section end not found in the issue');
      else region = lines.slice(start + 1, end);
    }
  } else if (desc && typeof desc === 'object' && Array.isArray(desc.content)) {
    const entries = adfEntries(desc);
    const start = entries.findIndex((e) => e.kind === 'heading' && ACCEPTANCE_TEXT.test(e.text.trim()));
    if (start < 0) diff('criteria', 'acceptance section', 'acceptance heading not found in the issue');
    else {
      const end = entries.findIndex((e, i) => i > start && e.kind === 'heading');
      region = entries.slice(start + 1, end < 0 ? entries.length : end).map((e) => e.text);
    }
  } else {
    notes.push('description unreadable — criteria not checked');
    diff('description', 'the approved body', null);
  }
  if (region !== null) {
    const text = region.join(' ').replace(/`/g, '').replace(/\s+/g, ' ').trim();
    for (const c of missingInOrder(text, criteria)) diff('criteria', c, 'not found in the acceptance section');
  }
  return { differences, notes };
}

function verify(args) {
  const [specPath, id, ...rest] = args;
  const issueFile = flag(rest, '--issue');
  const candidate = flag(rest, '--candidate');
  if (!specPath || !/^T\d+$/.test(id ?? '') || !issueFile) die(usage);
  if (rest.includes('--candidate') && !ISSUE_KEY.test(candidate ?? '')) die('--candidate needs an issue key');
  const j = readJson(issueFile, 'issue');
  const issue = j?.issue ?? j;
  if (!issue || typeof issue !== 'object' || Array.isArray(issue)) die(`issue ${issueFile} is not an issue object`);
  const key = typeof issue.key === 'string' ? issue.key : null;
  const report = (b) => {
    const { differences, notes } = compareIssue(b, issue);
    return { key, verified: differences.length === 0, differences, notes };
  };
  let r;
  if (candidate !== undefined) {
    // An adopt check: read-only, no lock.
    r = guarded(() => {
      const b = pendingBlock(checkedSpec(readText(specPath)), id);
      if (key !== candidate) throw new Refusal([`issue file is ${key}, candidate is ${candidate}`]);
      return report(b);
    });
  } else {
    const real = realSpec(specPath);
    r = withLock(real, () => {
      const a = checkedSpec(readLocked(real));
      const b = readyBlock(a, id);
      const rc = b.receipt;
      if (rc?.kind !== 'key' || key !== rc.key) throw new Refusal([`issue file is ${key}, receipt is ${rc?.value ?? 'none'}`]);
      const out = report(b);
      if (out.verified && rc.unverified) writeKey(real, a, b, rc.key);
      return out;
    });
  }
  process.stdout.write(`${JSON.stringify(r, null, 2)}\n`);
  process.exit(r.verified ? 0 : 3);
}

// ---- criteria / extract --------------------------------------------------------------------------
function criteria(args) {
  if (args.length !== 1) die(usage);
  process.stdout.write(`${JSON.stringify({ criteria: criteriaOf(readText(args[0])).criteria }, null, 2)}\n`);
}

function extract(args) {
  let specPath;
  let only;
  for (let i = 0; i < args.length; i += 1) {
    if (args[i] === '--task') {
      only = args[i + 1];
      if (!/^T\d+$/.test(only ?? '')) die(usage);
      i += 1;
    } else if (args[i].startsWith('-') || specPath !== undefined) {
      die(usage);
    } else {
      specPath = args[i];
    }
  }
  if (specPath === undefined) die(usage);
  const a = parseSpec(readText(specPath));
  if (a.headerProblems.length) refuse(a.headerProblems);
  const { problems } = a;
  let picked = a.tasks;
  let { created, unverified, pending } = a;
  if (only !== undefined) {
    const h = a.held.find((x) => x.id === only);
    const b = a.ready.get(only);
    if (h) problems.push(`${only} is held — ${h.held}`);
    else if (!a.seen.has(only)) problems.push(`--task ${only}: no such Task in ## Tasks`);
    else if (b?.Key.length) {
      problems.push(`${only} has a receipt (${b.Key[0]}) — run /jira create --ba-spec ${specPath} without --task to recover it`);
    }
    picked = a.tasks.filter((x) => x.id === only);
    created = [];
    unverified = [];
    pending = [];
  }
  if (problems.length) refuse(problems);
  process.stdout.write(`${JSON.stringify({ spec: specPath, tasks: picked, held: a.held, created, unverified, pending }, null, 2)}\n`);
}

const [cmd, ...rest] = process.argv.slice(2);
if (cmd === 'receipt') receipt(rest);
else if (cmd === 'jql') jql(rest);
else if (cmd === 'match') match(rest);
else if (cmd === 'verify') verify(rest);
else if (cmd === 'criteria') criteria(rest);
else extract(process.argv.slice(2));
