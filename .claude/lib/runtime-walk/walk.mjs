// The runtime walk runner: turns a plan's `## RUNTIME WALK` section into the expected observation
// set, runs its endpoint flows against a reserved slot URL and its command flows in a disposable
// copy of the tree under review (the checkout's ignored `node_modules` and virtualenv directories
// linked in), records skipped parts, and reconciles every expected observation
// with the result files (its own, the page scripts', the screen outcomes of visual-walk.mjs) into
// the gate's `Runtime smoke:` verdict and the `Walk:` evidence block. It never starts the app.
// Node builtins, `../regression/guard.mjs` (ownerLock, ownerAlive) and `../qa-ledger.sh state` only —
// ships to every downstream. Contract: .agents/reference/runtime-smoke.md → The walk.
//
//   node .claude/lib/runtime-walk/walk.mjs parse --plan <file> --out <walk.json>
//   node .claude/lib/runtime-walk/walk.mjs run --walk <w> --results <dir> [--url <slot url>] [--root <checkout>]
//     (with --url: the endpoint observations; without: the command observations)
//   node .claude/lib/runtime-walk/walk.mjs skip --walk <w> --results <dir> --keys <app|look|K1,K2…> --reason <text>
//   node .claude/lib/runtime-walk/walk.mjs delta --base <sha> [--root <dir>]
//   node .claude/lib/runtime-walk/walk.mjs base --sha <sha> [--root <dir>]
//   node .claude/lib/runtime-walk/walk.mjs base-release [--root <dir>]
//   node .claude/lib/runtime-walk/walk.mjs log-mark --file <log>
//   node .claude/lib/runtime-walk/walk.mjs log-read --file <log> --from <offset> --walk <w> --results <dir> [--qa-env <f>]
//   node .claude/lib/runtime-walk/walk.mjs verdict --walk <w> --results <dir> [--qa-env <f>] [--started <text>] [--environment <text>]
//
// exit: 0 ok · 2 usage · 3 `SKIPPED — <reason>` (a malformed section, a state error) · 4 no walk
//       (`walk: no section` / `walk: none — <why>`) or no look change · 5 base worktree busy

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createHash } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { ownerLock, ownerAlive } from '../regression/guard.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const LEDGER = path.join(HERE, '../qa-ledger.sh');
const SNIP = 200;
const DEFAULT_SERVER_ERROR = '\\b(ERROR|FATAL|Unhandled|Traceback)\\b';

class UsageError extends Error {}
class Stop extends Error {
  constructor(code, line) { super(line); this.code = code; }
}

const snip = (s) => String(s ?? '').replace(/\s+/g, ' ').trim().slice(0, SNIP);
const readJson = (file) => { try { return JSON.parse(fs.readFileSync(file, 'utf8')); } catch { return undefined; } };
const writeJson = (file, value) => { fs.mkdirSync(path.dirname(file), { recursive: true }); fs.writeFileSync(file, `${JSON.stringify(value, null, 2)}\n`); };

// ---------------------------------------------------------------------------------------------
// Plan section

/** The text of the `## RUNTIME WALK` section, or null; a heading inside a code fence is no section. */
export function sectionOf(text) {
  const lines = text.split('\n');
  let fence = false;
  let start = -1;
  const out = [];
  for (const line of lines) {
    if (/^\s*(```|~~~)/.test(line)) { fence = !fence; if (start >= 0) out.push(line); continue; }
    if (start < 0) {
      if (!fence && /^## RUNTIME WALK\s*$/.test(line)) start = out.length;
      continue;
    }
    if (!fence && /^## /.test(line)) break;
    out.push(line);
  }
  return start < 0 ? null : out.join('\n').trim();
}

/** Clauses split on commas outside double quotes. */
function splitClauses(text) {
  const parts = [];
  let cur = '';
  let quoted = false;
  for (const ch of text) {
    if (ch === '"') quoted = !quoted;
    if (ch === ',' && !quoted) { parts.push(cur.trim()); cur = ''; } else cur += ch;
  }
  if (cur.trim()) parts.push(cur.trim());
  return parts;
}

function parseClauses(text) {
  const clauses = { statuses: [], exit: null, contains: [] };
  for (const c of splitClauses(text)) {
    let m;
    if (/^\d{3}$/.test(c)) clauses.statuses.push(Number(c));
    else if ((m = /^exit (\d+)$/.exec(c))) clauses.exit = Number(m[1]);
    else if ((m = /^(stdout|stderr|body) contains "(.*)"$/.exec(c))) clauses.contains.push({ stream: m[1], text: m[2] });
    else return null;
  }
  return clauses;
}

const unquote = (s) => s.trim().replace(/^`+|`+$/g, '').trim();

/** One observation of a surface: `{do, expect, clauses?, body?, command?}`, or null when malformed. */
function observation(surface, entry, doText, expectText) {
  const obs = { do: doText.trim(), expect: expectText.trim() };
  if (surface === 'page') return obs;
  obs.clauses = parseClauses(obs.expect);
  if (!obs.clauses) return null;
  if (surface === 'endpoint') {
    const m = /^body\s+(.+)$/.exec(obs.do);
    if (m) {
      try { obs.body = JSON.parse(unquote(m[1])); } catch { return null; }
    } else if (obs.do) return null;
  } else {
    const m = /`([^`]+)`/.exec(obs.do);
    obs.command = m ? m[1] : entry;
  }
  return obs;
}

function entryOf(surface, entry) {
  if (surface !== 'endpoint') return {};
  const m = /^([A-Z]+)\s+(\S+)$/.exec(entry);
  return m ? { method: m[1], path: m[2] } : null;
}

const FLOW = /^(page|endpoint|command) `([^`]+)` — action:\s*(.*?)\s*→ expect:\s*(.*?) — edge:\s*(.*?)\s*→ expect:\s*(.*)$/;
const REPRO = /^repro of (\S+) \(bug fix\) — (page|endpoint|command) `([^`]+)` — action:\s*(.*?)\s*→ expect after the fix:\s*(.*)$/;
const SCREEN = /^screen `([^`]+)` — (?:(unchanged)|changed: `([^`]+)`)$/;

/** `{none}` | `{entries, expected}`; throws Stop(3) on a malformed line. */
export function parseSection(section) {
  // A thematic break (`---`) before the next heading is layout, not an entry.
  const lines = section.split('\n').map((l) => l.trim()).filter((l) => l && !/^(-{3,}|\*{3,}|_{3,})$/.test(l));
  if (lines.length === 1) {
    const m = /^(?:- )?none — (.+)$/.exec(lines[0]);
    if (m) return { none: m[1] };
  }
  const malformed = (line) => new Stop(3, `SKIPPED — RUNTIME WALK section malformed: ${line}`);
  const entries = [];
  for (const line of lines) {
    const head = /^- ([FRS])(\d+) — (.+)$/.exec(line);
    if (!head) throw malformed(line);
    const id = `${head[1]}${head[2]}`;
    if (entries.some((e) => e.id === id)) throw malformed(line);
    const rest = head[3];
    let m;
    if (head[1] === 'F' && (m = FLOW.exec(rest))) {
      const [, surface, entry, ad, ae, ed, ee] = m;
      const target = entryOf(surface, entry);
      const action = observation(surface, entry, ad, ae);
      const edge = observation(surface, entry, ed, ee);
      if (!target || !action || !edge) throw malformed(line);
      entries.push({ id, kind: 'flow', surface, entry, ...target, action, edge });
    } else if (head[1] === 'R' && (m = REPRO.exec(rest))) {
      const [, criterion, surface, entry, ad, ae] = m;
      const target = entryOf(surface, entry);
      const action = observation(surface, entry, ad, ae);
      if (!target || !action) throw malformed(line);
      entries.push({ id, kind: 'repro', criterion, surface, entry, ...target, action });
    } else if (head[1] === 'S' && (m = SCREEN.exec(rest))) {
      entries.push({ id, kind: 'screen', surface: 'screen', entry: m[1], path: m[1], changed: m[3] ?? null });
    } else throw malformed(line);
  }
  if (!entries.length) throw malformed('(empty)');
  return { entries, expected: keysOf({ entries }).map((o) => o.key) };
}

/** Every expected observation of the walk, in entry order: `{key, entry, obs, phase}` (`obs` null for a screen). */
function keysOf(walk) {
  const list = [];
  for (const e of walk.entries) {
    if (e.kind === 'flow') {
      list.push({ key: `${e.id}.action`, entry: e, obs: e.action, phase: 'action' });
      list.push({ key: `${e.id}.edge`, entry: e, obs: e.edge, phase: 'edge' });
    } else if (e.kind === 'repro') list.push({ key: `${e.id}.action`, entry: e, obs: e.action, phase: 'action' });
    else list.push({ key: e.id, entry: e, obs: null, phase: null });
  }
  return list;
}

function cmdParse(a) {
  need(a, 'plan', 'out');
  let text;
  try { text = fs.readFileSync(a.plan, 'utf8'); } catch { throw new Stop(3, `SKIPPED — plan unreadable: ${a.plan}`); }
  const section = sectionOf(text);
  if (section === null) throw new Stop(4, 'walk: no section');
  const parsed = parseSection(section);
  if (parsed.none) throw new Stop(4, `walk: none — ${parsed.none}`);
  const id = createHash('sha256').update(section).digest('hex').slice(0, 12);
  writeJson(a.out, { schema: 1, id, plan: a.plan, ...parsed });
  const count = (k) => parsed.entries.filter((e) => e.kind === k).length;
  out(`walk: ${count('flow')} flows, ${count('repro')} repros, ${count('screen')} screens`);
  return 0;
}

// ---------------------------------------------------------------------------------------------
// Running endpoint and command observations

function loadWalk(file) {
  const w = readJson(file);
  if (!w || w.schema !== 1 || !Array.isArray(w.entries)) throw new Stop(3, `SKIPPED — walk file unreadable: ${file}`);
  return w;
}

/** The flow and repro observations of the walk (no screens). */
const observations = (walk) => keysOf(walk).filter((o) => o.obs);

const containsOk = (clauses, streams) => clauses.contains.every((c) => String(streams[c.stream] ?? '').includes(c.text));

async function runEndpoint(walk, o, base) {
  const url = new URL(o.entry.path, base).href;
  const init = { method: o.entry.method, redirect: 'manual', signal: AbortSignal.timeout(30000), headers: {} };
  if (o.obs.body !== undefined) { init.body = JSON.stringify(o.obs.body); init.headers['content-type'] = 'application/json'; }
  const result = { schema: 1, walk: walk.id, key: o.key, surface: 'endpoint', expected: o.obs.expect, errors: [], expected_statuses: o.obs.clauses.statuses };
  try {
    const res = await fetch(url, init);
    const body = await res.text();
    const statusOk = o.obs.clauses.statuses.length ? o.obs.clauses.statuses.includes(res.status) : res.status < 400;
    result.ok = statusOk && containsOk(o.obs.clauses, { body });
    result.actual = result.ok ? `${res.status}` : `${res.status} at ${o.entry.method} ${url}${body ? `, body ${snip(body)}` : ''}`;
    if (res.status >= 400 && !o.obs.clauses.statuses.includes(res.status)) {
      result.errors.push({ kind: 'response', phase: o.phase, text: `${res.status} ${o.entry.method} ${url}` });
    }
  } catch (err) {
    result.ok = false;
    result.actual = `request failed at ${o.entry.method} ${url}: ${snip(err?.message ?? err)}`;
    result.errors.push({ kind: 'requestfailed', phase: o.phase, text: `${o.entry.method} ${url}: ${snip(err?.message ?? err)}` });
  }
  return result;
}

/** Copy the tree under review (tracked + untracked, not ignored, uncommitted changes included). */
function copyTree(root, dest) {
  const r = spawnSync('git', ['-C', root, 'ls-files', '-z', '-co', '--exclude-standard'], { encoding: 'utf8', maxBuffer: 256 * 1024 * 1024 });
  if (r.status !== 0) throw new Stop(3, `SKIPPED — cannot list the tree of ${root}: ${snip(r.stderr)}`);
  for (const rel of new Set(r.stdout.split('\0').filter(Boolean))) {
    const src = path.join(root, rel);
    let st;
    try { st = fs.lstatSync(src); } catch { continue; } // a deleted-but-tracked path
    if (!st.isFile() && !st.isSymbolicLink()) continue;
    fs.mkdirSync(path.dirname(path.join(dest, rel)), { recursive: true });
    fs.cpSync(src, path.join(dest, rel), { preserveTimestamps: true, verbatimSymlinks: true });
  }
}

const isFile = (p) => { try { return fs.statSync(p).isFile(); } catch { return false; } };

/** Link the checkout's ignored dependency directories (`node_modules`, a virtualenv) into the copy, excluded there. */
function linkDependencies(root, tree) {
  const r = spawnSync('git', ['-C', root, 'ls-files', '-z', '-o', '-i', '--exclude-standard', '--directory'], { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });
  if (r.status !== 0) throw new Stop(3, `SKIPPED — cannot list the ignored directories of ${root}: ${snip(r.stderr)}`);
  const linked = [];
  const rels = r.stdout.split('\0').filter(Boolean).map((e) => e.replace(/\/$/, '')).sort();
  for (const rel of rels) {
    if (linked.some((l) => rel.startsWith(`${l.rel}/`))) continue; // already reached through a linked ancestor
    const src = path.join(root, rel);
    let st;
    try { st = fs.statSync(src); } catch { continue; } // a dangling link
    if (!st.isDirectory()) continue; // an ignored file; a directory symlink is reported without its slash
    if (rel.includes('\n')) continue; // no literal exclude pattern can hold a line break
    if (path.basename(rel) !== 'node_modules' && !isFile(path.join(src, 'pyvenv.cfg'))) continue;
    try {
      fs.mkdirSync(path.dirname(path.join(tree, rel)), { recursive: true });
      fs.symlinkSync(src, path.join(tree, rel), 'dir');
    } catch (err) {
      throw new Stop(3, `SKIPPED — cannot link the dependency directory ${rel} into the command copy: ${snip(err?.message ?? err)}`);
    }
    linked.push({ rel, pattern: `/${rel.replace(/[\\*?[ ]/g, '\\$&')}` });
  }
  if (!linked.length) return;
  try {
    fs.mkdirSync(path.join(tree, '.git', 'info'), { recursive: true });
    fs.appendFileSync(path.join(tree, '.git', 'info', 'exclude'), `${linked.map((l) => l.pattern).join('\n')}\n`);
  } catch (err) {
    throw new Stop(3, `SKIPPED — cannot exclude the dependency links in the command copy: ${snip(err?.message ?? err)}`);
  }
}

function runCommand(walk, o, root) {
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'runtime-walk-cmd-'));
  try {
    const tree = path.join(work, 'tree');
    for (const d of ['tree', 'home', 'tmp']) fs.mkdirSync(path.join(work, d));
    copyTree(root, tree);
    const env = { PATH: process.env.PATH ?? '/usr/bin:/bin', LANG: process.env.LANG ?? 'C', HOME: path.join(work, 'home'), TMPDIR: path.join(work, 'tmp'), PYTHONDONTWRITEBYTECODE: '1' };
    // The copy is a git work tree with every copied file committed (no history, no remote): the
    // scripts under review mostly start with `git rev-parse` and would fail on a bare directory.
    for (const args of [['init', '-q'], ['add', '-A', '-f'], ['-c', 'user.name=walk', '-c', 'user.email=walk@localhost', '-c', 'commit.gpgsign=false', 'commit', '-q', '--no-verify', '--allow-empty', '-m', 'walk']]) {
      const g = spawnSync('git', args, { cwd: tree, env: { ...env, GIT_CONFIG_NOSYSTEM: '1' }, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });
      if (g.status !== 0) throw new Stop(3, `SKIPPED — cannot make the command copy a git work tree: ${snip(g.stderr)}`);
    }
    linkDependencies(root, tree); // after the commit: linked earlier, `add -A -f` would commit the links
    const r = spawnSync('sh', ['-c', o.obs.command], { cwd: tree, env, encoding: 'utf8', timeout: 120000, maxBuffer: 64 * 1024 * 1024 });
    const code = r.status ?? (r.signal ? `signal ${r.signal}` : 'none');
    const exitOk = o.obs.clauses.exit === null ? r.status === 0 : r.status === o.obs.clauses.exit;
    const ok = exitOk && containsOk(o.obs.clauses, { stdout: r.stdout, stderr: r.stderr });
    const actual = [`exit ${code}`];
    if (r.stdout) actual.push(`stdout "${snip(r.stdout)}"`);
    if (r.stderr) actual.push(`stderr "${snip(r.stderr)}"`);
    if (r.error) actual.push(`error ${snip(r.error.message)}`);
    const errors = exitOk ? [] : String(r.stderr ?? '').split('\n').filter((l) => /\b(error|fatal)\b/i.test(l))
      .map((l) => ({ kind: 'stderr', phase: o.phase, text: snip(l) }));
    return { schema: 1, walk: walk.id, key: o.key, surface: 'command', expected: o.obs.expect, actual: actual.join(', '), ok, errors, expected_statuses: [] };
  } finally {
    fs.rmSync(work, { recursive: true, force: true });
  }
}

async function cmdRun(a) {
  need(a, 'walk', 'results');
  const walk = loadWalk(a.walk);
  const root = path.resolve(a.root ?? process.cwd());
  let ran = 0;
  for (const o of observations(walk)) {
    let result = null;
    // With a slot URL only the endpoints run (inside the reservation); the commands run in their own call.
    if (o.entry.surface === 'endpoint' && a.url) result = await runEndpoint(walk, o, a.url);
    else if (o.entry.surface === 'command' && !a.url) result = runCommand(walk, o, root);
    if (!result) continue;
    writeJson(path.join(a.results, `${o.key}.json`), result);
    ran += 1;
  }
  out(`run: ${ran} observations`);
  return 0;
}

function cmdSkip(a) {
  need(a, 'walk', 'results', 'keys', 'reason');
  const walk = loadWalk(a.walk);
  const pick = (fn) => keysOf(walk).filter((o) => fn(o.entry)).map((o) => o.key);
  const keys = a.keys === 'app' ? pick((e) => e.surface !== 'command')
    : a.keys === 'look' ? pick((e) => e.kind === 'screen')
      : a.keys.split(',').map((k) => k.trim()).filter(Boolean);
  let written = 0;
  for (const key of keys) {
    if (!walk.expected.includes(key)) throw new UsageError(`unknown key ${key}`);
    const file = path.join(a.results, `${key}.json`);
    const cur = readJson(file);
    if (cur && cur.walk === walk.id && !cur.skipped) continue;
    writeJson(file, { schema: 1, walk: walk.id, key, skipped: a.reason });
    written += 1;
  }
  out(`skip: ${written} observations — ${a.reason}`);
  return 0;
}

// ---------------------------------------------------------------------------------------------
// Look delta and the base worktree

function cmdDelta(a) {
  need(a, 'base');
  const root = path.resolve(a.root ?? process.cwd());
  const state = (...rev) => spawnSync('bash', [LEDGER, 'state', ...rev], { cwd: root, encoding: 'utf8' });
  const head = state();
  const base = head.status === 0 ? state(a.base) : head;
  if (head.status !== 0 || base.status !== 0) throw new Stop(3, `SKIPPED — ${snip(base.stderr || base.stdout) || 'tree state failed'}`);
  if (head.stdout.trim() === base.stdout.trim()) throw new Stop(4, 'look: no change against the base');
  out('look: compare');
  return 0;
}

function gitDirOf(root) {
  const r = spawnSync('git', ['-C', root, 'rev-parse', '--absolute-git-dir'], { encoding: 'utf8' });
  if (r.status !== 0) throw new Stop(3, `SKIPPED — not a git work tree: ${root}`);
  return r.stdout.trim();
}

function cmdBase(a) {
  need(a, 'sha');
  const root = path.resolve(a.root ?? process.cwd());
  const home = path.join(gitDirOf(root), 'runtime-walk');
  const dir = path.join(home, 'base');
  fs.mkdirSync(home, { recursive: true });
  // The caller (the gate's shell) holds the lock until base-release; a dead caller's lock is reclaimed.
  const lock = ownerLock(path.join(home, 'base.lock'), { pid: process.ppid });
  if (!lock.acquire().ok) throw new Stop(5, 'SKIPPED — base worktree busy');
  const git = (...args) => spawnSync('git', args, { encoding: 'utf8' });
  const r = fs.existsSync(path.join(dir, '.git'))
    ? git('-C', dir, 'checkout', '--detach', '--quiet', a.sha)
    : git('-C', root, 'worktree', 'add', '--quiet', '--detach', dir, a.sha);
  if (r.status !== 0) {
    lock.release();
    throw new Stop(3, `SKIPPED — base worktree not ready: ${snip(r.stderr)}`);
  }
  out(`base: ${dir} @ ${a.sha}`);
  return 0;
}

function releaseBase(home) {
  const lock = path.join(home, 'base.lock');
  const owner = readJson(path.join(lock, 'owner.json'));
  if (!owner) return false;
  fs.rmSync(path.join(lock, 'owner.json'), { force: true });
  fs.rmdirSync(lock);
  return true;
}

function cmdBaseRelease(a) {
  const root = path.resolve(a.root ?? process.cwd());
  const home = path.join(gitDirOf(root), 'runtime-walk');
  const owner = readJson(path.join(home, 'base.lock', 'owner.json'));
  if (owner && owner.pid !== process.ppid && ownerAlive(owner)) throw new Stop(5, 'SKIPPED — base worktree held by another caller');
  out(releaseBase(home) ? 'base: released' : 'base: not held');
  return 0;
}

// ---------------------------------------------------------------------------------------------
// Server log

function cmdLogMark(a) {
  need(a, 'file');
  let size = 0;
  try { size = fs.statSync(a.file).size; } catch { /* absent: 0 */ }
  out(String(size));
  return 0;
}

const walkCfg = (file) => (file ? readJson(file)?.runtime_walk ?? {} : {});

function cmdLogRead(a) {
  need(a, 'file', 'from', 'walk', 'results');
  const walk = loadWalk(a.walk);
  const from = Number(a.from);
  if (!Number.isInteger(from) || from < 0) throw new UsageError('--from needs a byte offset');
  const pattern = new RegExp(walkCfg(a['qa-env']).server_error_pattern || DEFAULT_SERVER_ERROR);
  let text = '';
  try { text = fs.readFileSync(a.file).subarray(from).toString('utf8'); } catch { /* absent: nothing appended */ }
  const errors = text.split('\n').filter((l) => pattern.test(l)).map((l) => ({ kind: 'server-log', text: snip(l) }));
  writeJson(path.join(a.results, 'server-log.json'), { schema: 1, walk: walk.id, key: 'server-log', errors });
  out(`server log: ${errors.length} matching lines`);
  return 0;
}

// ---------------------------------------------------------------------------------------------
// Verdict

const LAUNCH = /^launch|not resolvable from|^browserType\.launch/;

/** `{r}` — the result file of one key — or the not-run verdict when there is none to judge. */
function loadResult(walk, results, key) {
  const file = path.join(results, `${key}.json`);
  if (!fs.existsSync(file)) return { state: 'not-run', reason: 'no result file' };
  const r = readJson(file);
  if (!r || typeof r !== 'object') return { state: 'not-run', reason: 'result unreadable' };
  if (r.walk !== undefined && r.walk !== walk.id) return { state: 'not-run', reason: 'result belongs to another walk' };
  if (r.skipped) return { state: 'not-run', reason: String(r.skipped), skipped: true };
  return { r };
}

/** `{state: 'ok'|'finding'|'not-run', reason?, actual?, errors, expected_statuses}` for one key. */
function judge(walk, results, key) {
  const loaded = loadResult(walk, results, key);
  if (!loaded.r) return loaded;
  const { r } = loaded;
  const errors = Array.isArray(r.errors) ? r.errors : [];
  const base = { errors, expected_statuses: Array.isArray(r.expected_statuses) ? r.expected_statuses : [] };
  if (r.status === 'hard-limit') return { state: 'not-run', reason: `hard limit at ${r.step ?? 'unknown step'}` };
  if (r.status === 'error') {
    const step = String(r.failed_step ?? r.step ?? '');
    const error = String(r.error ?? 'error');
    if (LAUNCH.test(step) || LAUNCH.test(error)) return { state: 'not-run', reason: snip(error) };
    return { ...base, state: 'finding', actual: `error at ${step || 'unknown step'}: ${snip(error)}` };
  }
  if (typeof r.ok === 'boolean') return { ...base, state: r.ok ? 'ok' : 'finding', actual: snip(r.actual), expected: r.expected };
  if (r.status === 'done' && Array.isArray(r.assertions)) {
    const bad = r.assertions.find((x) => !x.ok);
    return { ...base, state: bad ? 'finding' : 'ok', actual: snip(bad ? bad.actual : r.assertions.map((x) => x.actual).join('; ')) };
  }
  return { state: 'not-run', reason: 'result unreadable' };
}

const statusOf = (text) => Number(/^(\d{3})\b/.exec(String(text))?.[1]);

function cmdVerdict(a) {
  need(a, 'walk', 'results');
  const walk = loadWalk(a.walk);
  const ignore = (walkCfg(a['qa-env']).ignore_errors ?? []).map((s) => new RegExp(s));
  const flowRows = [];
  const screenRows = [];
  const counted = [];
  const warnings = [];
  const ignored = [];
  const notRun = [];
  const walked = new Set();
  let partial = false; // a screen with some device not comparable
  let findings = 0;
  let firstFinding = null;
  const row = (rows, text, finding) => {
    rows.push(`Walk: ${text}`);
    if (finding) { findings += 1; firstFinding ??= text; }
  };

  for (const { key, entry: e, phase } of observations(walk)) {
    const j = judge(walk, a.results, key);
    let finding = j.state === 'finding';
    if (j.state !== 'not-run') {
      walked.add(e.id);
      for (const err of j.errors) {
        if (err.kind === 'warning') { warnings.push(err); continue; }
        if (err.kind === 'response' && j.expected_statuses.includes(statusOf(err.text))) continue;
        if (ignore.some((rx) => rx.test(String(err.text)))) { ignored.push(err); continue; }
        counted.push(err);
        finding = true;
      }
    } else notRun.push(j);
    const result = j.state === 'not-run' ? `not run — ${j.reason}` : `expected ${e[phase].expect} · actual ${j.actual ?? ''}`;
    const verdictWord = j.state === 'not-run' ? '' : ` — ${finding ? 'FINDING' : 'ok'}`;
    if (e.kind === 'repro') {
      const before = firstLine(path.join(a.results, `${e.id}.before.txt`)) ?? 'not recorded';
      row(flowRows, `${e.id} repro ${e.criterion} — before: ${before} · after: ${j.state === 'not-run' ? result : `${j.actual ?? ''}${verdictWord}`}`, finding);
    } else if (phase === 'action') row(flowRows, `${e.id} ${e.surface} ${e.entry} — action → ${result}${verdictWord}`, finding);
    else row(flowRows, `${e.id} edge — ${result}${verdictWord}`, finding);
  }
  for (const e of walk.entries.filter((x) => x.kind === 'screen')) {
    const j = judgeScreen(walk, a.results, e);
    if (j.state === 'not-run') { notRun.push(j); row(screenRows, `${e.id} ${e.entry} — not run — ${j.reason}`, false); continue; }
    walked.add(e.id);
    row(screenRows, `${e.id} ${e.entry} — ${j.text}${j.finding ? ' — FINDING' : ''}`, j.finding);
    if (j.partial) partial = true;
  }

  const log = readJson(path.join(a.results, 'server-log.json'));
  const logRead = log && log.walk === walk.id && Array.isArray(log.errors) ? log.errors : null;
  const logErrors = logRead ? [] : null; // null: the log was not watched
  for (const err of logRead ?? []) (ignore.some((rx) => rx.test(String(err.text))) ? ignored : logErrors).push(err);
  const errorRows = [];
  for (const err of counted) errorRows.push(`Walk: error — ${err.text}`);
  for (const err of logErrors ?? []) {
    errorRows.push(`Walk: error — server log: ${err.text}`);
    findings += 1;
    firstFinding ??= `server log: ${err.text}`;
  }
  for (const w of warnings) errorRows.push(`Walk: warning — ${w.text}`);
  for (const i of ignored) errorRows.push(`Walk: ignored — ${i.text}`);
  const n = (kinds) => counted.filter((x) => kinds.includes(x.kind)).length;
  const stderr = n(['stderr']);
  const logPart = logErrors ? `server log ${logErrors.length} error${logErrors.length === 1 ? '' : 's'}` : 'server log not watched — runtime_walk.server_log not set';
  const errorsLine = `Walk: errors — console ${n(['console', 'pageerror'])} new, failed requests ${n(['requestfailed'])}, responses ≥400 ${n(['response'])} unexpected${stderr ? `, stderr ${stderr}` : ''}, ${logPart}${ignored.length ? `; ignored ${ignored.length} (runtime_walk.ignore_errors)` : ''}`;

  // A server-log error is a finding, so a walk with one never reaches the skipped branch.
  const skipped = !findings && walked.size === 0;
  let verdict;
  if (findings) verdict = 'FAIL';
  else if (skipped) {
    const reasons = new Set(notRun.map((j) => (j.skipped ? j.reason : null)));
    verdict = `SKIPPED — ${reasons.size === 1 && !reasons.has(null) ? [...reasons][0] : 'nothing ran'}`;
  } else if (notRun.length || partial || warnings.length) verdict = 'WARN';
  else verdict = 'PASS';

  out(`Runtime smoke: ${verdict}`);
  if (!skipped) out(`Screen: ${walk.entries.filter((e) => walked.has(e.id)).map((e) => e.entry).join(', ')}`);
  if (a.environment) out(`Environment: ${a.environment}`);
  out(`Walk: started — ${a.started || 'commands only'}`);
  for (const r of flowRows) out(r);
  out(errorsLine);
  for (const r of errorRows) out(r);
  for (const r of screenRows) out(r);
  const flows = walk.entries.filter((e) => e.kind !== 'screen' && walked.has(e.id)).length;
  const screens = walk.entries.filter((e) => e.kind === 'screen' && walked.has(e.id)).length;
  out(`Walk: summary — walked ${flows} flows · ${screens} screens · ${findings} findings${firstFinding ? ` — ${firstFinding}` : ''}`);
  return 0;
}

function firstLine(file) {
  try { return fs.readFileSync(file, 'utf8').split('\n')[0].trim() || null; } catch { return null; }
}

/** A screen from `<results>/S<n>.json` (visual-walk.mjs compare): `{state, text, finding, partial}`. */
function judgeScreen(walk, results, e) {
  const loaded = loadResult(walk, results, e.id);
  if (!loaded.r) return loaded;
  const { r } = loaded;
  const devices = typeof r.devices === 'object' && r.devices ? Object.entries(r.devices) : [];
  if (!devices.length) return { state: 'not-run', reason: 'no device outcome' };
  let finding = false;
  let comparable = 0;
  const parts = devices.map(([device, d]) => {
    if (d?.outcome === 'differs') {
      finding = true;
      comparable += 1;
      return `${device} differs${e.changed ? ` outside ${e.changed}` : ''} (${d.diff_pixels ?? '?'} px, diff ${d.diff ?? 'none'})`;
    }
    if (d?.outcome === 'same') { comparable += 1; return `${device} same`; }
    return `${device} not comparable — ${d?.reason ?? d?.outcome ?? 'no outcome'}`;
  });
  if (!comparable) return { state: 'not-run', reason: parts.join(' · ') };
  return { state: 'ran', text: parts.join(' · '), finding, partial: comparable < devices.length };
}

// ---------------------------------------------------------------------------------------------
// CLI

const out = (line) => process.stdout.write(`${line}\n`);

function need(a, ...keys) {
  for (const k of keys) if (a[k] === undefined) throw new UsageError(`${a.cmd} needs --${k}`);
}

const COMMANDS = {
  parse: cmdParse, run: cmdRun, skip: cmdSkip, delta: cmdDelta, base: cmdBase, 'base-release': cmdBaseRelease,
  'log-mark': cmdLogMark, 'log-read': cmdLogRead, verdict: cmdVerdict,
};
const FLAGS = ['plan', 'out', 'walk', 'results', 'url', 'root', 'keys', 'reason', 'base', 'sha', 'file', 'from', 'qa-env', 'started', 'environment'];

function parseArgs(argv) {
  const [cmd, ...rest] = argv;
  if (!Object.hasOwn(COMMANDS, cmd ?? '')) throw new UsageError(cmd ? `unknown command ${cmd}` : 'a command is required');
  const a = { cmd };
  for (let i = 0; i < rest.length; i += 1) {
    const flag = rest[i].startsWith('--') ? rest[i].slice(2) : null;
    if (!flag || !FLAGS.includes(flag)) throw new UsageError(`unknown argument ${rest[i]}`);
    if (i + 1 >= rest.length) throw new UsageError(`--${flag} needs a value`);
    a[flag] = rest[++i];
  }
  return a;
}

export async function main(argv = process.argv.slice(2)) {
  try {
    const a = parseArgs(argv);
    return await COMMANDS[a.cmd](a);
  } catch (err) {
    if (err instanceof UsageError) {
      process.stderr.write(`usage: walk.mjs ${err.message} — see the header of ${fileURLToPath(import.meta.url)}\n`);
      return 2;
    }
    if (err instanceof Stop) { out(err.message); return err.code; }
    throw err;
  }
}

const self = (p) => { try { return fs.realpathSync(p); } catch { return path.resolve(p); } };
if (process.argv[1] && self(process.argv[1]) === self(fileURLToPath(import.meta.url))) {
  try {
    process.exitCode = await main();
  } catch (err) {
    process.stderr.write(`walk: ${err.message}\n`);
    process.exitCode = 2;
  }
}
