#!/usr/bin/env node
// The private tracker-history index (Pass 0): issue and page METADATA of the client's agreed Jira
// projects and Confluence spaces, kept outside every git work tree, one partition per site and
// account. It reads .env itself and talks REST with its own HTTP client, so it is never
// allow-listed: it runs as a human `!` step, and its gate is its own precondition — no request
// without the client agreement recorded by `tracker-history.mjs consent`
// (.agents/reference/tracker-history.md).
//
//   node history-index.mjs sync [--source jira|confluence|all] [--sweep]
//   node history-index.mjs status
//
// Store: ${HISTORY_INDEX_HOME:-$HOME/.agent-ops/history}/<host>/<account fingerprint>/ — dirs 0700,
// files 0600. Privacy: no description, comment body, assignee, reporter, page body or author is
// stored; every stored name and text (summary, title, labels, type, status, component and link
// type names) passes the secret scan, while ids, keys and dates are stored as the server returns
// them; output never carries issue or page text, and no .env value is printed, logged, written or
// passed on. Read-only exports for history-distil.mjs: storePreflight and readRowsStrict.
// Exit 0 every scope complete · 3 a scope ended incomplete (gaps written) · 2 usage or a refusal
// (before any request and any write).
import {
  readFileSync, writeFileSync, renameSync, chmodSync, existsSync, mkdirSync, realpathSync, lstatSync, readdirSync,
  openSync, closeSync, writeSync, fstatSync, rmSync, rmdirSync, unlinkSync, constants,
} from 'node:fs';
import { join, dirname, resolve, sep } from 'node:path';
import { randomBytes } from 'node:crypto';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { homedir } from 'node:os';
import {
  THRESHOLD, repoRoot, readRecord, checkAccess, applyCount, normalizeSite, siteFingerprint, isoNow, today, sha16,
} from './tracker-history.mjs';

// LEAK_HIGH_RE of .claude/hooks/lib/leak-patterns.sh, verbatim but for [:space:] → \s (the
// history-index test compares the two).
export const LEAK_HIGH_SRC = String.raw`-----BEGIN[A-Z ]*PRIVATE KEY-----|AKIA[0-9A-Z]{16}|ASIA[0-9A-Z]{16}|gh[pousr]_[0-9A-Za-z]{36}|github_pat_[0-9A-Za-z_]{82}|xox[baprs]-[0-9A-Za-z-]{10,}|xapp-[0-9A-Za-z-]{10,}|glpat-[0-9A-Za-z_-]{20}|AIza[0-9A-Za-z_-]{35}|sk-ant-[0-9A-Za-z_-]{20,}|sk-proj-[0-9A-Za-z_-]{20,}|(sk|rk)_live_[0-9A-Za-z]{20,}|shp(at|ss)_[0-9a-fA-F]{32}|SG\.[0-9A-Za-z_-]{22}\.[0-9A-Za-z_-]{43}|ATATT[0-9A-Za-z_=.-]{20,}|npm_[0-9A-Za-z]{36}|eyJ[0-9A-Za-z_-]{8,}\.eyJ[0-9A-Za-z_-]{8,}\.[0-9A-Za-z_-]{8,}|(postgres(ql)?|mysql|mongodb(\+srv)?|redis|amqps?|ftp)://[^:@/\s]+:[^@/\s]+@|SK[0-9a-f]{32}`;
// Import-only: the lowercase Atlassian token prefix (jira-mcp-atlassian.md), which LEAK_HIGH_RE misses.
export const ATLASSIAN_TOKEN_SRC = String.raw`atatt_[0-9A-Za-z_=.-]{20,}`;
const LEAK_HIGH = new RegExp(LEAK_HIGH_SRC);
const ATLASSIAN_TOKEN = new RegExp(ATLASSIAN_TOKEN_SRC);

export function redactText(s) {
  if (typeof s !== 'string') return { text: s, hit: false, class: null };
  if (LEAK_HIGH.test(s)) return { text: '[redacted]', hit: true, class: 'leak-high' };
  if (ATLASSIAN_TOKEN.test(s)) return { text: '[redacted]', hit: true, class: 'atlassian-token' };
  return { text: s, hit: false, class: null };
}

export function jqlFor(project, lower, afterKey, keys) {
  let q = `project = "${project}"`;
  if (lower) q += ` AND updated >= "${lower}"`;
  if (afterKey) q += ` AND key > ${afterKey}`;
  if (keys) q += ` AND key in (${keys.join(', ')})`;
  return `${q} ORDER BY key ASC`;
}

const SELF = fileURLToPath(import.meta.url);
const METHOD = 'index sync (REST), unique ids';
const JIRA_FIELDS = ['summary', 'issuetype', 'status', 'created', 'updated', 'resolutiondate', 'parent', 'components',
  'labels', 'issuelinks', 'comment'];
const JIRA_ROW = ['id', 'key', 'project', 'type', 'status', 'status_category', 'created', 'updated', 'resolved', 'epic',
  'parent', 'components', 'labels', 'links', 'comments', 'summary', 'gone'];
const CONF_ROW = ['id', 'space', 'title', 'status', 'parent_id', 'created', 'updated', 'version', 'gone'];
const EPIC_LINK = 'com.pyxis.greenhopper.jira:gh-epic-link';
const PAGE = 100;
const DAY = 86400000;

const die = (msg) => { process.stderr.write(`history-index: ${msg}\n`); process.exit(2); };
const flag = (args, name) => { const i = args.indexOf(name); return i >= 0 ? args[i + 1] : undefined; };
// Run and sweep starts keep milliseconds: two runs in one second must still order (not swept).
const stamp = () => new Date().toISOString();
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const sleepSync = (ms) => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
const pad = (n) => String(n).padStart(2, '0');
// JQL date literal, written in UTC: Jira reads it in the account's zone and the 24 h overlap absorbs it.
const jqlDate = (ms) => { const d = new Date(ms); return `${d.getUTCFullYear()}/${pad(d.getUTCMonth() + 1)}/${pad(d.getUTCDate())} ${pad(d.getUTCHours())}:${pad(d.getUTCMinutes())}`; };

export function keyCmp(a, b) {
  const i = a.lastIndexOf('-'); const j = b.lastIndexOf('-');
  const pa = a.slice(0, i); const pb = b.slice(0, j);
  if (pa !== pb) return pa < pb ? -1 : 1;
  return Number(a.slice(i + 1)) - Number(b.slice(j + 1));
}

export function parseEnv(text) {
  const env = {};
  for (const raw of text.split(/\r?\n/)) {
    const line = raw.trim();
    if (!line || line.startsWith('#')) continue;
    const m = /^(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*)$/.exec(line);
    if (!m) continue;
    let v = m[2];
    if (v.length >= 2 && (v[0] === '"' || v[0] === "'") && v[v.length - 1] === v[0]) v = v.slice(1, -1);
    env[m[1]] = v;
  }
  return env;
}

// git's own answer, with every GIT_* variable removed: a hook-set GIT_DIR would make it lie.
function insideGit(dir) {
  const env = Object.fromEntries(Object.entries(process.env).filter(([k]) => !k.startsWith('GIT_')));
  try {
    const out = execFileSync('git', ['-C', dir, 'rev-parse', '--is-inside-work-tree', '--is-inside-git-dir'],
      { env, encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] });
    return out.split('\n').some((l) => l.trim() === 'true');
  } catch { return false; }
}

export function nearestExisting(p) {
  let cur = p;
  while (!existsSync(cur)) {
    const up = dirname(cur);
    if (up === cur) return cur;
    cur = up;
  }
  return cur;
}

// A store file is no symlink and a regular file with one link (a hard link could reach a checkout).
function refuseUnsafe(st, fail = die) {
  if (st.isSymbolicLink()) fail('symlink in the store path — remove it');
  if (!st.isFile() || st.nlink !== 1) fail('unsafe file in the store path — remove it');
}

// Every existing path under <home>/<host>: no symlink, no git work tree, only single-link regular files.
function checkTree(p, fail = die) {
  let st;
  try { st = lstatSync(p); } catch (e) { if (e.code === 'ENOENT') return; throw e; }
  if (st.isDirectory()) {
    if (insideGit(p)) fail('store path is inside a git work tree');
    let names = [];
    try { names = readdirSync(p); } catch (e) { if (e.code !== 'ENOENT') throw e; }
    for (const n of names) checkTree(join(p, n), fail);
  } else refuseUnsafe(st, fail);
}

function safeTarget(path) {
  let st;
  try { st = lstatSync(path); } catch (e) { if (e.code === 'ENOENT') return; throw e; }
  refuseUnsafe(st);
}

function writePrivate(path, text) {
  safeTarget(path);
  const tmp = `${path}.tmp.${process.pid}.${randomBytes(4).toString('hex')}`;
  const fd = openSync(tmp, 'wx', 0o600);
  try { writeSync(fd, text); } finally { closeSync(fd); }
  chmodSync(tmp, 0o600);
  renameSync(tmp, path);
}
const writeJson = (path, data) => writePrivate(path, JSON.stringify(data, null, 2) + '\n');

function appendLines(path, rows) {
  if (!rows.length) return;
  const fd = openSync(path, constants.O_WRONLY | constants.O_APPEND | constants.O_CREAT | constants.O_NOFOLLOW, 0o600);
  try {
    refuseUnsafe(fstatSync(fd));
    writeSync(fd, rows.map((r) => JSON.stringify(r) + '\n').join(''));
  } finally { closeSync(fd); }
}

function readJsonFile(path) {
  safeTarget(path);
  if (!existsSync(path)) return null;
  try { return JSON.parse(readFileSync(path, 'utf8')); } catch { return die(`unreadable store file ${path} — remove it and run sync again`); }
}

// Every parsed row with a string id, in file order; none when the file does not exist yet.
function* jsonlRows(path) {
  safeTarget(path);
  if (!existsSync(path)) return;
  for (const line of readFileSync(path, 'utf8').split('\n')) {
    if (!line) continue;
    let r;
    try { r = JSON.parse(line); } catch { continue; }
    if (r && typeof r.id === 'string') yield r;
  }
}

export function loadRows(path) {
  const rows = new Map();
  for (const r of jsonlRows(path)) rows.set(r.id, r);
  return rows;
}

const counts = (sc, rows) => { sc.rows = [...rows.values()].filter((r) => !r.gone).length; sc.gone = rows.size - sc.rows; };

// ---- network ----------------------------------------------------------------------------------
class Fail extends Error { constructor(code) { super(code); this.code = code; } }

async function req(url, auth, body) {
  for (let attempt = 0; ; attempt += 1) {
    let res;
    try {
      res = await fetch(url, {
        method: body ? 'POST' : 'GET',
        headers: { Authorization: auth, Accept: 'application/json', ...(body ? { 'Content-Type': 'application/json' } : {}) },
        body: body ? JSON.stringify(body) : undefined,
        redirect: 'manual',
        signal: AbortSignal.timeout(60000),
      });
    } catch (e) { throw new Fail(e?.name === 'TimeoutError' ? 'timeout' : 'network'); }
    if (res.status === 429 && attempt < 3) {
      const h = res.headers.get('retry-after');
      const s = h !== null && /^[0-9]+$/.test(h.trim()) ? Number(h.trim()) : 5;
      await res.arrayBuffer().catch(() => null);
      await sleep(Math.min(s, 60) * 1000);
      continue;
    }
    if (res.status < 200 || res.status >= 300) {
      await res.arrayBuffer().catch(() => null);
      throw new Fail(res.status >= 300 && res.status < 400 ? 'redirect' : `http-${res.status}`);
    }
    const text = await res.text().catch(() => null);
    try { return JSON.parse(text); } catch { throw new Fail('unreadable-page'); }
  }
}

// ---- lock ---------------------------------------------------------------------------------------
const LOCKS = [];

function withGuard(hostDir, fn) {
  const guard = join(hostDir, '.lock.guard');
  const until = Date.now() + 5000;
  for (;;) {
    try { mkdirSync(guard, { mode: 0o700 }); break; } catch (e) {
      if (e.code !== 'EEXIST') throw e;
      if (Date.now() >= until) return { guardHeld: guard };
      sleepSync(100);
    }
  }
  try { return fn(); } finally { try { rmdirSync(guard); } catch { /* already gone */ } }
}

function readOwner(lock) {
  try { const o = JSON.parse(readFileSync(join(lock, 'owner'), 'utf8')); return Number.isInteger(o?.pid) && o.pid > 0 ? o : null; } catch { return null; }
}

function acquireLock(hostDir) {
  const lock = join(hostDir, '.lock');
  const nonce = randomBytes(8).toString('hex');
  const r = withGuard(hostDir, () => {
    let stale = null;
    try { mkdirSync(lock, { mode: 0o700 }); } catch (e) {
      if (e.code !== 'EEXIST') throw e;
      const owner = readOwner(lock);
      if (!owner) return { held: true };  // no owner yet: a lock being created
      try { process.kill(owner.pid, 0); return { held: true }; } catch (k) { if (k.code !== 'ESRCH') return { held: true }; }
      rmSync(lock, { recursive: true, force: true });
      mkdirSync(lock, { mode: 0o700 });
      stale = owner.pid;
    }
    const tmp = join(lock, `owner.tmp.${process.pid}`);
    writeFileSync(tmp, JSON.stringify({ pid: process.pid, nonce }) + '\n', { mode: 0o600 });
    renameSync(tmp, join(lock, 'owner'));
    LOCKS.push({ hostDir, nonce });
    return { held: false, stale };
  });
  if (r.guardHeld) die(`store guard held — remove ${r.guardHeld} if no sync runs`);
  if (r.held) die('locked by a running sync — wait for it to end');
  if (r.stale) console.log(`lock: stale lock of pid ${r.stale} taken over`);
}

function releaseLocks() {
  while (LOCKS.length) {
    const { hostDir, nonce } = LOCKS.pop();
    const lock = join(hostDir, '.lock');
    withGuard(hostDir, () => { if (readOwner(lock)?.nonce === nonce) rmSync(lock, { recursive: true, force: true }); });
  }
}

// ---- partition ----------------------------------------------------------------------------------
export function storeHome() {
  return resolve(process.env.HISTORY_INDEX_HOME || join(homedir(), '.agent-ops', 'history'));
}

export function precheckStore(home, host, fail = die) {
  const anc = realpathSync.native(nearestExisting(home));
  if (insideGit(anc)) fail('store home is inside a git work tree — set HISTORY_INDEX_HOME outside every checkout');
  checkTree(join(home, host), fail);
}

// The containment preflight of a reader (history-distil verify / invalidate): the sync's own rules,
// read-only — nothing is created. Returns the partition dir and whether its manifest exists.
export function storePreflight(host, fp, fail = die) {
  const home = storeHome();
  precheckStore(home, host, fail);
  const dir = join(home, host, fp);
  if (existsSync(dir)) {
    const realHome = realpathSync.native(home);
    for (const d of [join(home, host), dir, join(dir, 'jira')]) {
      if (!existsSync(d)) continue;
      const real = realpathSync.native(d);
      if (!real.startsWith(realHome + sep) || insideGit(real)) fail('store path escapes the store home or lies in a git work tree');
    }
  }
  return { dir, exists: existsSync(join(dir, 'manifest.json')) };
}

// The rows of one store file read strictly: a Map by issue key (last row of an id wins, `gone` rows
// included), or null when the file is absent, not a single-link regular file, or holds a malformed row.
export function readRowsStrict(path) {
  let st;
  try { st = lstatSync(path); } catch { return null; }
  if (!st.isFile() || st.nlink !== 1) return null;
  let text;
  try { text = readFileSync(path, 'utf8'); } catch { return null; }
  const byId = new Map();
  for (const line of text.split('\n')) {
    if (!line) continue;
    let r;
    try { r = JSON.parse(line); } catch { return null; }
    if (!r || typeof r !== 'object' || typeof r.id !== 'string' || typeof r.key !== 'string') return null;
    byId.set(r.id, r);
  }
  return new Map([...byId.values()].map((r) => [r.key, r]));
}

// side: {base, host} of one service; the account partition is keyed by its full site and identity.
function openPartition(home, side, who, deployment) {
  const { host } = side;
  const fp = sha16(`${side.base}\n${who}`);
  const dir = join(home, host, fp);
  for (const d of [dir, join(dir, 'jira'), join(dir, 'confluence')]) {
    mkdirSync(d, { recursive: true, mode: 0o700 });
    chmodSync(d, 0o700);
  }
  const realHome = realpathSync.native(home);
  for (const d of [join(home, host), dir, join(dir, 'jira'), join(dir, 'confluence')]) {
    const real = realpathSync.native(d);
    if (!real.startsWith(realHome + sep) || insideGit(real)) die('store path escapes the store home or lies in a git work tree');
  }
  checkTree(dir);
  const mpath = join(dir, 'manifest.json');
  const m = readJsonFile(mpath) ?? { schema: 1, scopes: {}, gaps: [], redactions: [] };
  m.scopes ??= {}; m.gaps ??= []; m.redactions ??= [];
  Object.assign(m, { schema: 1, host, deployment, account: fp, fields: { jira: JIRA_ROW, confluence: CONF_ROW } });
  return { dir, m, save() { m.written_at = isoNow(); writeJson(mpath, m); } };
}

function setGap(m, scope, kind, detail) {
  const old = m.gaps.find((g) => g.scope === scope && g.kind === kind);
  const g = { scope, kind, detail: String(detail), since: old?.since ?? isoNow() };
  m.gaps = m.gaps.filter((x) => x !== old).concat(g);
}
const clearGap = (m, scope, kind) => { m.gaps = m.gaps.filter((g) => !(g.scope === scope && g.kind === kind)); };

function scopeOf(m, name) {
  m.scopes[name] ??= { watermark: null, progress: null, last_run: null, swept_at: null, rows: 0, gone: 0 };
  return m.scopes[name];
}

// ---- rows ---------------------------------------------------------------------------------------
function redactor(part, source, counter) {
  return (rowId, ref, field, value) => {
    const r = redactText(value);
    if (r.hit) {
      counter.n += 1;
      const entry = { source, id: rowId, ...ref, field, class: r.class };
      part.m.redactions = part.m.redactions.filter((x) => !(x.source === source && x.id === rowId && x.field === field)).concat(entry);
    }
    return r.text;
  };
}

function jiraRow(issue, project, dep, epicField, red) {
  const f = issue.fields && typeof issue.fields === 'object' ? issue.fields : {};
  const id = String(issue.id);
  const ref = { key: issue.key };
  const str = (v) => (typeof v === 'string' ? v : null);
  const links = (Array.isArray(f.issuelinks) ? f.issuelinks : []).flatMap((l) => {
    const out = l?.outwardIssue?.key; const inn = l?.inwardIssue?.key;
    const type = red(id, ref, 'links.type', str(l?.type?.name));
    if (typeof out === 'string') return [{ type, dir: 'out', key: out }];
    if (typeof inn === 'string') return [{ type, dir: 'in', key: inn }];
    return [];
  });
  const epic = dep === 'cloud'
    ? (f.parent?.fields?.issuetype?.name === 'Epic' && typeof f.parent.key === 'string' ? f.parent.key : null)
    : (epicField && typeof f[epicField] === 'string' ? f[epicField] : null);
  let comments = null;
  if (Number.isInteger(f.comment?.total)) comments = f.comment.total;
  else if (Array.isArray(f.comment?.comments)) comments = f.comment.comments.length;
  return {
    id, key: issue.key, project,
    type: red(id, ref, 'type', str(f.issuetype?.name)),
    status: red(id, ref, 'status', str(f.status?.name)),
    status_category: red(id, ref, 'status_category', str(f.status?.statusCategory?.key)),
    created: str(f.created), updated: str(f.updated), resolved: str(f.resolutiondate),
    epic, parent: typeof f.parent?.key === 'string' ? f.parent.key : null,
    components: (Array.isArray(f.components) ? f.components : []).map((c) => c?.name).filter((n) => typeof n === 'string')
      .map((n) => red(id, ref, 'components', n)),
    labels: (Array.isArray(f.labels) ? f.labels : []).filter((n) => typeof n === 'string').map((n) => red(id, ref, 'labels', n)),
    links, comments,
    summary: red(id, ref, 'summary', str(f.summary)),
  };
}

// ---- Jira ---------------------------------------------------------------------------------------
function issuesOf(data, project, dep) {
  if (!data || typeof data !== 'object' || !Array.isArray(data.issues)) return null;
  if (dep === 'cloud' ? typeof data.isLast !== 'boolean' : !Number.isInteger(data.total)) return null;
  const keyRe = new RegExp(`^${project}-[0-9]+$`);
  if (!data.issues.every((i) => i && typeof i === 'object' && typeof i.id === 'string' && i.id && typeof i.key === 'string' && keyRe.test(i.key))) return null;
  return data.issues;
}
const emptyAgrees = (data, dep) => (dep === 'cloud' ? data.isLast === true : data.total === 0);

function makeJira(ctx) {
  const { base, auth, dep, part, runStart } = ctx;
  const m = part.m;
  const fields = dep === 'dc' && ctx.epicField ? [...JIRA_FIELDS, ctx.epicField] : JIRA_FIELDS;
  const search = (jql, flds) => (dep === 'cloud'
    ? req(`${base}/rest/api/3/search/jql`, auth, { jql, fields: flds, maxResults: PAGE })
    : req(`${base}/rest/api/2/search`, auth, { jql, startAt: 0, maxResults: PAGE, fields: flds }));
  const file = (p) => join(part.dir, 'jira', `${p}.jsonl`);
  const enumFile = (p) => join(part.dir, 'jira', `${p}.enum.json`);
  const openGeneration = () => { m.enum_generation ??= runStart; return m.enum_generation; };
  const writeRows = (p, rows) => writePrivate(file(p), [...rows.values()].sort((a, b) => keyCmp(a.key, b.key)).map((r) => JSON.stringify(r) + '\n').join(''));

  // One keyset page past `after`: its validated issues ([] = the end), or Fail('unreadable-page') for a
  // malformed page, an empty page its metadata contradicts, or a key not past `after` (a server that
  // ignored the key clause would loop or skip).
  async function nextPage(p, lower, after, flds) {
    const data = await search(jqlFor(p, lower, after), flds);
    const issues = issuesOf(data, p, dep);
    if (!issues || (!issues.length && !emptyAgrees(data, dep))) throw new Fail('unreadable-page');
    if (after && issues.some((i) => keyCmp(i.key, after) <= 0)) throw new Fail('unreadable-page');
    return issues;
  }

  async function walk(p, red) {
    const name = `jira/${p}`;
    const sc = scopeOf(m, name);
    const rows = loadRows(file(p));
    const before = new Set(rows.keys());
    const resumed = !!sc.progress;
    let lower; let after; let chain;
    if (resumed) ({ lower, after_key: after, run_started: chain } = sc.progress);
    else { lower = sc.watermark ? jqlDate(Date.parse(sc.watermark) - DAY) : null; after = null; chain = runStart; }
    let en = null; let ids = null;
    if (lower === null) {
      const gen = openGeneration();
      const old = readJsonFile(enumFile(p));
      en = resumed && old && old.generation === gen ? old : { generation: gen, complete: false, ids: [], lost: resumed };
      ids = new Set(en.ids);
    }
    const saveEnum = () => { if (en) { en.ids = [...ids].sort(); writeJson(enumFile(p), en); } };
    const added = new Set(); const updated = new Set();
    let pageNo = 0; let code = null;
    for (;;) {
      pageNo += 1;
      let issues;
      try { issues = await nextPage(p, lower, after, fields); } catch (e) { code = e.code; break; }
      if (!issues.length) break;
      const out = issues.map((i) => jiraRow(i, p, dep, ctx.epicField, red));
      appendLines(file(p), out);
      for (const r of out) {
        // An overlap re-read of an unchanged row (same stored `updated`) counts in neither.
        const prev = rows.get(r.id);
        if (!before.has(r.id)) added.add(r.id);
        else if (prev?.updated !== r.updated) updated.add(r.id);
        rows.set(r.id, r);
        if (ids) ids.add(r.id);
      }
      after = out.map((r) => r.key).sort(keyCmp).pop();
      sc.progress = { lower, after_key: after, run_started: chain };
      saveEnum();
      part.save();
    }
    const outcome = code ? 'incomplete' : 'complete';
    sc.last_run = { started: runStart, ended: isoNow(), outcome, code, pages: pageNo, rows_new: added.size, rows_updated: updated.size };
    if (code) {
      setGap(m, name, 'run incomplete', `${code} page ${pageNo}`);
      saveEnum();
      counts(sc, rows); part.save();
      return { line: `jira ${p}: incomplete code=${code} page=${pageNo}`, complete: false, enumerated: !!en };
    }
    writeRows(p, rows);
    sc.watermark = chain;
    if (en) { sc.swept_at = chain; en.complete = !en.lost; }
    saveEnum();
    sc.progress = null;
    clearGap(m, name, 'run incomplete');
    counts(sc, rows); part.save();
    return { line: `jira ${p}: complete rows=${sc.rows} new=${added.size} updated=${updated.size}`, complete: true, enumerated: !!en };
  }

  // pairs: [{id, key}] — fetched by key, upserted only when the returned id was asked for.
  async function fetchKeys(p, pairs, red, rows) {
    const got = new Set();
    for (let i = 0; i < pairs.length; i += 50) {
      const batch = pairs.slice(i, i + 50);
      let data;
      try { data = await search(jqlFor(p, null, null, batch.map((x) => x.key)), fields); } catch { continue; }
      const issues = issuesOf(data, p, dep);
      if (!issues) continue;
      const want = new Set(batch.map((x) => x.id));
      const out = issues.filter((x) => want.has(x.id)).map((x) => jiraRow(x, p, dep, ctx.epicField, red));
      appendLines(file(p), out);
      for (const r of out) { rows.set(r.id, r); got.add(r.id); }
    }
    return got;
  }

  async function doSweep(p, red) {
    const name = `jira/${p}`;
    const sc = scopeOf(m, name);
    const start = stamp();
    const gen = openGeneration();
    const seen = new Map();
    let after = null; let pageNo = 0; let code = null;
    for (;;) {
      pageNo += 1;
      let issues;
      try { issues = await nextPage(p, null, after, ['key']); } catch (e) { code = e.code; break; }
      if (!issues.length) break;
      for (const i of issues) seen.set(i.id, i.key);
      after = issues.map((i) => i.key).sort(keyCmp).pop();
    }
    const ids = [...seen.keys()].sort();
    if (code) {
      setGap(m, name, 'run incomplete', `sweep ${code}`);
      // A complete enumeration of this generation (a first walk earlier in this run) outranks a partial sweep.
      const old = readJsonFile(enumFile(p));
      if (!(old?.generation === gen && old.complete === true)) writeJson(enumFile(p), { generation: gen, complete: false, ids });
      part.save();
      return { line: `jira ${p}: sweep incomplete code=${code} page=${pageNo}`, complete: false };
    }
    const rows = loadRows(file(p));
    const day = today();
    for (const [id, r] of rows) if (!seen.has(id) && !r.gone) rows.set(id, { ...r, gone: day });
    const missing = [...seen].filter(([id, key]) => !rows.has(id) || rows.get(id).gone || rows.get(id).key !== key)
      .map(([id, key]) => ({ id, key }));
    let left = missing;
    for (let round = 0; round < 2 && left.length; round += 1) {
      const got = await fetchKeys(p, left, red, rows);
      left = left.filter((x) => !got.has(x.id));
    }
    if (left.length) setGap(m, name, 'unindexed after sweep', left.length); else clearGap(m, name, 'unindexed after sweep');
    writeRows(p, rows);
    sc.swept_at = start;
    counts(sc, rows);
    writeJson(enumFile(p), { generation: gen, complete: true, ids });
    part.save();
    return { line: null, complete: true };
  }

  return { walk, doSweep, enumFile };
}

// ---- refresh ------------------------------------------------------------------------------------
function refresh(ctx, jira, enumRan) {
  if (!enumRan) return 'threshold: not re-evaluated — run sync --sweep';
  const gen = ctx.part.m.enum_generation;
  const sets = Object.fromEntries(ctx.projects.map((p) => {
    const e = readJsonFile(jira.enumFile(p));
    return [p, e && e.generation === gen && Array.isArray(e.ids) ? e : null];
  }));
  const union = new Set();
  for (const e of Object.values(sets)) for (const id of e?.ids ?? []) union.add(id);
  const allComplete = Object.values(sets).every((e) => e?.complete === true);
  if (!allComplete && union.size < THRESHOLD) return 'threshold: not re-evaluated — enumeration incomplete';
  const now = readRecord(ctx.root);
  if (JSON.stringify(now?.scope) !== JSON.stringify(ctx.rec.scope) || JSON.stringify(now?.access) !== JSON.stringify(ctx.rec.access))
    return 'threshold: not re-evaluated — the record changed during the sync';
  const status = allComplete ? 'exact' : 'lower';
  const per = Object.fromEntries(ctx.projects.map((p) => [p, { status, keys: sets[p]?.ids.length ?? 0, code: '' }]));
  const r = applyCount(ctx.root, per, METHOD, union.size);
  if (allComplete) {
    for (const p of ctx.projects) { try { unlinkSync(jira.enumFile(p)); } catch { /* gone */ } }
    ctx.part.m.enum_generation = null;
    ctx.part.save();
    return `threshold: ${r.state} (${r.count} exact)`;
  }
  return `threshold: ${r.state} (${r.count} lower)`;
}

// ---- stats --------------------------------------------------------------------------------------
function jiraStats(part, projects) {
  // Prototype-free: a component may be named `constructor` or `__proto__`.
  const byComp = Object.create(null); const all = [];
  for (const p of projects) for (const r of loadRows(join(part.dir, 'jira', `${p}.jsonl`)).values()) if (!r.gone) all.push(r);
  for (const r of all) {
    const month = typeof r.created === 'string' ? r.created.slice(0, 7) : 'unknown';
    const defect = /bug|defect/i.test(r.type ?? '');
    for (const c of r.components?.length ? r.components : ['(none)']) {
      byComp[c] ??= Object.create(null); byComp[c][month] ??= { issues: 0, defects: 0 };
      byComp[c][month].issues += 1;
      if (defect) byComp[c][month].defects += 1;
    }
  }
  const top = (score) => all.map((r) => ({ key: r.key, n: score(r) })).filter((x) => x.n > 0)
    .sort((a, b) => b.n - a.n || keyCmp(a.key, b.key)).slice(0, 20);
  writeJson(join(part.dir, 'jira', 'stats.json'), {
    by_component_month: byComp,
    most_discussed: top((r) => r.comments ?? 0).map((x) => ({ key: x.key, comments: x.n })),
    link_hubs: top((r) => r.links?.length ?? 0).map((x) => ({ key: x.key, links: x.n })),
  });
}

function confStats(part, spaces) {
  const by = {};
  for (const s of spaces) {
    for (const r of loadRows(join(part.dir, 'confluence', `${s}.jsonl`)).values()) {
      if (r.gone) continue;
      const month = typeof r.updated === 'string' ? r.updated.slice(0, 7) : 'unknown';
      by[s] ??= {}; by[s][month] = (by[s][month] ?? 0) + 1;
    }
  }
  writeJson(join(part.dir, 'confluence', 'stats.json'), { by_space_month: by });
}

function finishGaps(m, projects) {
  for (const p of projects) {
    const name = `jira/${p}`;
    const sc = m.scopes[name];
    if (!sc) continue;
    if (!sc.swept_at) setGap(m, name, 'not swept', 'never');
    else if (sc.last_run?.started && sc.swept_at < sc.last_run.started) setGap(m, name, 'not swept', `since ${sc.swept_at.slice(0, 10)}`);
    else clearGap(m, name, 'not swept');
  }
}

// ---- Confluence ---------------------------------------------------------------------------------
async function confluenceSpace(c, part, key, spaceId, red) {
  const m = part.m;
  const name = `confluence/${key}`;
  const sc = scopeOf(m, name);
  const lfile = join(part.dir, 'confluence', `${key}.listing.json`);
  const file = join(part.dir, 'confluence', `${key}.jsonl`);
  const fresh = () => ({ started: isoNow(), cursor: null, seen: [], cursors: [] });
  let gen = readJsonFile(lfile) ?? fresh();
  let resumedCursor = gen.cursor;
  let restarted = false;
  const seen = new Set(gen.seen);
  const url = (cursor) => `${c.base}/api/v2/spaces/${encodeURIComponent(spaceId)}/pages?${cursor ? `cursor=${encodeURIComponent(cursor)}&` : ''}limit=250&status=current`;
  let pageNo = 0; let code = null; let cursor = gen.cursor;
  for (;;) {
    pageNo += 1;
    let data;
    try { data = await req(url(cursor), c.auth); } catch (e) {
      if (e.code === 'http-400' && resumedCursor && cursor === resumedCursor && !restarted) {
        restarted = true; resumedCursor = null; gen = fresh(); seen.clear(); cursor = null;
        writeJson(lfile, gen);
        continue;
      }
      code = e.code; break;
    }
    if (!data || typeof data !== 'object' || !Array.isArray(data.results)
      || !data.results.every((x) => x && typeof x === 'object' && typeof x.id === 'string' && x.id)) { code = 'unreadable-page'; break; }
    const out = data.results.map((x) => ({
      id: x.id, space: key, title: red(x.id, { space: key }, 'title', typeof x.title === 'string' ? x.title : null),
      status: red(x.id, { space: key }, 'status', typeof x.status === 'string' ? x.status : null),
      parent_id: typeof x.parentId === 'string' ? x.parentId : null,
      created: typeof x.createdAt === 'string' ? x.createdAt : null,
      updated: typeof x.version?.createdAt === 'string' ? x.version.createdAt : null,
      version: Number.isInteger(x.version?.number) ? x.version.number : null,
    }));
    appendLines(file, out);
    for (const r of out) seen.add(r.id);
    gen.seen = [...seen];
    const next = data._links?.next;
    if (next === undefined || next === null) { gen.cursor = null; writeJson(lfile, gen); break; }
    let nc = null;
    try { nc = typeof next === 'string' ? new URL(next, 'http://next.invalid').searchParams.get('cursor') : null; } catch { nc = null; }
    if (!nc) { code = 'unreadable-page'; writeJson(lfile, gen); break; }
    if (gen.cursors.includes(nc)) { code = 'repeated-token'; writeJson(lfile, gen); break; }
    gen.cursors.push(nc); gen.cursor = nc; cursor = nc;
    writeJson(lfile, gen);
    sc.progress = { cursor: nc };
    part.save();
  }
  const started = gen.started;
  sc.last_run = { started: c.runStart, ended: isoNow(), outcome: code ? 'incomplete' : 'complete', code, pages: pageNo, rows_new: 0, rows_updated: 0 };
  if (code) {
    setGap(m, name, 'run incomplete', `${code} page ${pageNo}`);
    counts(sc, loadRows(file));
    part.save();
    return { line: `confluence ${key}: incomplete code=${code} page=${pageNo}`, complete: false };
  }
  // Compact: the highest version wins; nothing is marked gone from an incomplete generation. A space
  // with no current page never created its file: it compacts to an empty one.
  const best = new Map();
  for (const r of jsonlRows(file)) {
    const o = best.get(r.id);
    if (!o || (r.version ?? -1) >= (o.version ?? -1)) best.set(r.id, { ...r, gone: r.gone ?? o?.gone });
  }
  const day = today();
  for (const r of best.values()) {
    if (seen.has(r.id)) delete r.gone;
    else r.gone ??= day;
  }
  writePrivate(file, [...best.values()].sort((a, b) => (a.id < b.id ? -1 : 1)).map((r) => JSON.stringify(r) + '\n').join(''));
  try { unlinkSync(lfile); } catch { /* gone */ }
  counts(sc, best);
  sc.watermark = started; sc.swept_at = started; sc.progress = null;
  clearGap(m, name, 'run incomplete');
  part.save();
  return { line: `confluence ${key}: complete pages=${sc.rows} gone=${sc.gone}`, complete: true };
}

// ---- preconditions ------------------------------------------------------------------------------
const LOOPBACK = new Set(['localhost', '127.0.0.1', '[::1]']);

function checkUrl(name, value, fail = die) {
  let u;
  try { u = new URL(value); } catch { return fail(`${name} in .env is not a URL`); }
  if (!(u.protocol === 'https:' || (u.protocol === 'http:' && LOOPBACK.has(u.hostname)))) fail(`insecure URL in ${name} — use https`);
  return u;
}

function authFor(env, prefix) {
  if (env[`${prefix}_PERSONAL_TOKEN`]) return `Bearer ${env[`${prefix}_PERSONAL_TOKEN`]}`;
  for (const k of [`${prefix}_USERNAME`, `${prefix}_API_TOKEN`]) if (!env[k]) die(`missing ${k} in .env`);
  return `Basic ${Buffer.from(`${env[`${prefix}_USERNAME`]}:${env[`${prefix}_API_TOKEN`]}`).toString('base64')}`;
}

// The agreement half of the precondition (shared with history-distil.mjs): returns the recorded
// projects; `fail` reports a refusal and never returns.
function agreement(rec, source, fail) {
  const wantJira = source !== 'confluence';
  if (!rec) fail('no tracker-history record — run /setup:start');
  const projects = rec.scope?.jira_projects;
  if (wantJira && (!Array.isArray(projects) || !projects.length)) fail('no tracker-history record with Jira projects — run /setup:start');
  if (!rec.access) fail('no client agreement — run tracker-history.mjs consent');
  const bad = checkAccess(rec);
  if (bad) fail(`the client agreement is malformed — ${bad} — record a new consent`);
  // Every source, Confluence alone included: a changed scope needs a new consent.
  const a = [...new Set(rec.access.jira_projects)].sort().join(',');
  const s = [...new Set(projects ?? [])].sort().join(',');
  if (a !== s) fail('the agreed Jira projects differ from the recorded scope — record a new consent');
  return projects;
}

// The agreement plus the agreed `.env` JIRA_URL, read offline (no auth read): {projects, spaces, host, base, env}.
export function agreedJira(root, rec, fail = die) {
  const projects = agreement(rec, 'jira', fail);
  const envPath = join(root, '.env');
  if (!existsSync(envPath)) fail('missing .env at the repository root');
  const env = parseEnv(readFileSync(envPath, 'utf8'));
  if (!env.JIRA_URL) fail('missing JIRA_URL in .env');
  const u = checkUrl('JIRA_URL', env.JIRA_URL, fail);
  if (!new Set(rec.access.sites).has(siteFingerprint('jira', env.JIRA_URL))) fail('site not agreed for JIRA_URL — record a new consent');
  return {
    projects: [...projects].sort(), spaces: [...rec.access.confluence_spaces], host: u.hostname.toLowerCase(),
    base: normalizeSite(env.JIRA_URL), env,
  };
}

function preconditions(source) {
  const root = repoRoot();
  const rec = readRecord(root);
  const wantJira = source !== 'confluence';
  const projects = agreement(rec, source, die);
  const spaces = rec.access.confluence_spaces;
  if (source === 'confluence' && !spaces.length) die('space not agreed — record a consent with --space');
  const wantConf = source !== 'jira' && spaces.length > 0;
  const envPath = join(root, '.env');
  if (!existsSync(envPath)) die('missing .env at the repository root');
  const env = parseEnv(readFileSync(envPath, 'utf8'));
  const sites = new Set(rec.access.sites);
  const side = (prefix, service) => {
    const name = `${prefix}_URL`;
    if (!env[name]) die(`missing ${name} in .env`);
    const auth = authFor(env, prefix);
    const u = checkUrl(name, env[name]);
    if (!sites.has(siteFingerprint(service, env[name]))) die(`site not agreed for ${name} — record a new consent`);
    return { base: normalizeSite(env[name]), host: u.hostname.toLowerCase(), auth };
  };
  const jira = wantJira ? { ...side('JIRA', 'jira'), projects: [...projects].sort() } : null;
  const conf = wantConf ? { ...side('CONFLUENCE', 'confluence'), spaces: [...spaces] } : null;
  const home = storeHome();
  for (const h of new Set([jira?.host, conf?.host].filter(Boolean))) precheckStore(home, h);
  return { root, rec, jira, conf, home, skippedConf: source === 'all' && !spaces.length };
}

// ---- sync ---------------------------------------------------------------------------------------
// The first non-empty string of `fields` in the identity answer, else null.
async function whoAmI(base, auth, path, fields) {
  try {
    const me = await req(`${base}${path}`, auth);
    for (const f of fields) if (typeof me?.[f] === 'string' && me[f]) return me[f];
  } catch { /* falls through */ }
  return null;
}

// run: {runStart, sweep, lines, counter} — shared by both sources. Returns {incomplete, part}.
async function syncJira(pre, run) {
  const j = pre.jira;
  let incomplete = false;
  let info = null;
  try { info = await req(`${j.base}/rest/api/2/serverInfo`, j.auth); } catch { info = null; }
  if (typeof info?.deploymentType !== 'string') die('identity unresolved for JIRA_URL');
  const dep = info.deploymentType === 'Cloud' ? 'cloud' : 'dc';
  const who = (await whoAmI(j.base, j.auth, '/rest/api/2/myself', [dep === 'cloud' ? 'accountId' : 'name']))
    ?? die('identity unresolved for JIRA_URL');
  const part = openPartition(pre.home, j, who, dep);
  let epicField = null;
  if (dep === 'dc') {
    try {
      const list = await req(`${j.base}/rest/api/2/field`, j.auth);
      const arr = Array.isArray(list) ? list : [];
      const f = arr.find((x) => x?.schema?.custom === EPIC_LINK) ?? arr.find((x) => x?.name === 'Epic Link');
      epicField = typeof f?.id === 'string' ? f.id : null;
    } catch { epicField = null; }
  }
  for (const p of j.projects) {
    if (dep === 'dc' && !epicField) setGap(part.m, `jira/${p}`, 'epic unresolved', 'no Epic Link field');
    else clearGap(part.m, `jira/${p}`, 'epic unresolved');
  }
  const ctx = { base: j.base, auth: j.auth, dep, part, root: pre.root, rec: pre.rec, projects: j.projects, runStart: run.runStart, epicField };
  const jira = makeJira(ctx);
  const red = redactor(part, 'jira', run.counter);
  let enumRan = false;
  for (const p of j.projects) {
    const w = await jira.walk(p, red);
    run.lines.push(w.line);
    if (w.enumerated) enumRan = true;
    if (!w.complete) { incomplete = true; continue; }
    if (run.sweep) {
      enumRan = true;
      const s = await jira.doSweep(p, red);
      if (!s.complete) { incomplete = true; run.lines.push(s.line); }
    }
  }
  finishGaps(part.m, j.projects);
  jiraStats(part, j.projects);
  part.save();
  run.lines.push(refresh(ctx, jira, enumRan));
  return { incomplete, part };
}

// Records one gap per agreed space in `part`, replacing the other Confluence gap of the space.
function confGaps(part, spaces, kind, detail) {
  for (const k of spaces) {
    clearGap(part.m, `confluence/${k}`, kind === 'source unsupported' ? 'run incomplete' : 'source unsupported');
    setGap(part.m, `confluence/${k}`, kind, detail);
  }
  part.save();
}

// jiraPart: the Jira partition of this sync, if any. Without a Confluence identity it holds the
// Confluence gaps, so a failure after the Jira side has synced ends the run incomplete, not refused.
async function syncConfluence(pre, run, jiraPart) {
  const c = { ...pre.conf, runStart: run.runStart };
  let incomplete = false;
  let probe = null; let unsupported = false; let probeFail = null;
  try { probe = await req(`${c.base}/api/v2/spaces?keys=${encodeURIComponent(c.spaces[0])}`, c.auth); } catch (e) {
    if (e.code === 'http-404') unsupported = true; else probeFail = e.code;
  }
  if (unsupported) {
    for (const k of c.spaces) run.lines.push(`confluence ${k}: unsupported (not Confluence Cloud)`);
    // A Data Center site answers its identity with userKey / username, not accountId.
    const who = jiraPart ? null : await whoAmI(c.base, c.auth, '/rest/api/user/current', ['accountId', 'userKey', 'username']);
    if (!jiraPart && !who) die('identity unresolved for CONFLUENCE_URL');
    confGaps(jiraPart ?? openPartition(pre.home, c, who, 'dc'), c.spaces, 'source unsupported', 'not Confluence Cloud');
    return { incomplete };
  }
  const who = probeFail ? null : await whoAmI(c.base, c.auth, '/rest/api/user/current', ['accountId']);
  if (!who) {
    if (!jiraPart) die('identity unresolved for CONFLUENCE_URL');
    const code = probeFail ?? 'identity-unresolved';
    for (const k of c.spaces) run.lines.push(`confluence ${k}: incomplete code=${code} page=0`);
    confGaps(jiraPart, c.spaces, 'run incomplete', `${code} page 0`);
    return { incomplete: true };
  }
  const part = openPartition(pre.home, c, who, 'cloud');
  const red = redactor(part, 'confluence', run.counter);
  if (jiraPart) {
    for (const k of c.spaces) for (const kind of ['source unsupported', 'run incomplete']) clearGap(jiraPart.m, `confluence/${k}`, kind);
    jiraPart.save();
  }
  for (const k of c.spaces) {
    clearGap(part.m, `confluence/${k}`, 'source unsupported');
    let res = k === c.spaces[0] ? probe : null;
    if (!res) { try { res = await req(`${c.base}/api/v2/spaces?keys=${encodeURIComponent(k)}`, c.auth); } catch (e) { res = { failed: e.code }; } }
    const hit = Array.isArray(res?.results) ? res.results.find((s) => s?.key === k && (typeof s.id === 'string' || Number.isInteger(s.id))) : null;
    if (!hit) {
      const code = res?.failed ?? 'space-not-found';
      setGap(part.m, `confluence/${k}`, 'run incomplete', `${code} page 0`);
      run.lines.push(`confluence ${k}: incomplete code=${code} page=0`);
      incomplete = true; continue;
    }
    const r = await confluenceSpace(c, part, k, String(hit.id), red);
    run.lines.push(r.line);
    if (!r.complete) incomplete = true;
  }
  confStats(part, c.spaces);
  part.save();
  return { incomplete };
}

async function sync(args) {
  const source = flag(args, '--source') ?? 'all';
  if (!['jira', 'confluence', 'all'].includes(source)) die('--source is jira, confluence or all');
  const known = new Set(['--source', source, '--sweep']);
  if (args.some((a) => !known.has(a))) die('usage: history-index.mjs sync [--source jira|confluence|all] [--sweep]');
  const pre = preconditions(source);
  const hosts = [...new Set([pre.jira?.host, pre.conf?.host].filter(Boolean))].sort();
  for (const h of hosts) {
    const hostDir = join(pre.home, h);
    mkdirSync(hostDir, { recursive: true, mode: 0o700 });
    chmodSync(hostDir, 0o700);
    acquireLock(hostDir);
  }
  const run = { runStart: stamp(), sweep: args.includes('--sweep'), lines: [], counter: { n: 0 } };
  let incomplete = false;
  let jiraPart = null;
  if (pre.jira) ({ incomplete, part: jiraPart } = await syncJira(pre, run));
  if (pre.skippedConf) run.lines.push('confluence: skipped — no agreed space');
  if (pre.conf && (await syncConfluence(pre, run, jiraPart)).incomplete) incomplete = true;
  run.lines.push(`redactions: ${run.counter.n}`);
  console.log(run.lines.join('\n'));
  return incomplete ? 3 : 0;
}

// ---- status -------------------------------------------------------------------------------------
// The partitions of the `.env` sites, without the network: one entry per partition
// {name, host, fp, dir, manifest|null}, or {name, host: null|<host>, fp: null} when a site has none
// (an unparsable URL has no host). A host shared by both URLs is listed once.
export function findPartitions(root) {
  const envPath = join(root, '.env');
  const env = existsSync(envPath) ? parseEnv(readFileSync(envPath, 'utf8')) : {};
  const home = storeHome();
  const out = [];
  const done = new Set();
  for (const name of ['JIRA_URL', 'CONFLUENCE_URL']) {
    if (!env[name]) continue;
    let host;
    try { host = new URL(env[name]).hostname.toLowerCase(); } catch { out.push({ name, host: null, fp: null }); continue; }
    if (done.has(host)) continue;
    done.add(host);
    const hostDir = join(home, host);
    const parts = existsSync(hostDir) ? readdirSync(hostDir).filter((d) => !d.startsWith('.') && existsSync(join(hostDir, d, 'manifest.json'))) : [];
    if (!parts.length) { out.push({ name, host, fp: null }); continue; }
    for (const fp of parts.sort()) {
      let manifest;
      try { manifest = JSON.parse(readFileSync(join(hostDir, fp, 'manifest.json'), 'utf8')); } catch { manifest = null; }
      out.push({ name, host, fp, dir: join(hostDir, fp), manifest });
    }
  }
  return out;
}

function status() {
  const lines = [];
  for (const { name, fp, manifest: m } of findPartitions(repoRoot())) {
    if (!fp) { lines.push(`no index for ${name}`); continue; }
    if (!m) { lines.push(`partition ${fp}: unreadable manifest`); continue; }
    lines.push(`partition ${fp}:`);
    for (const [scope, sc] of Object.entries(m.scopes ?? {}).sort()) {
      const [src, key] = scope.split('/');
      lines.push(`${src} ${key}: rows=${sc.rows ?? 0} gone=${sc.gone ?? 0} watermark=${sc.watermark ?? 'none'} last=${sc.last_run?.outcome ?? 'none'} swept=${sc.swept_at ? sc.swept_at.slice(0, 10) : 'never'}`);
    }
    for (const g of m.gaps ?? []) lines.push(`gap ${g.scope} ${g.kind} ${g.detail}`);
    lines.push(`redactions: ${(m.redactions ?? []).length}`);
  }
  if (!lines.length) lines.push('no index for JIRA_URL');
  console.log(lines.join('\n'));
}

const isMain = (() => {
  try { return realpathSync.native(process.argv[1]) === realpathSync.native(SELF); } catch { return false; }
})();
if (isMain) {
  if (Number(process.versions.node.split('.')[0]) < 22) die('needs Node 22 or later');
  process.on('exit', releaseLocks);
  const [cmd, ...args] = process.argv.slice(2);
  if (cmd === 'sync') {
    sync(args).then((code) => process.exit(code), (e) => die(`internal error — ${e?.name ?? 'Error'}`));
  } else if (cmd === 'status') status();
  else die('usage: history-index.mjs sync [--source jira|confluence|all] [--sweep] | status');
}
