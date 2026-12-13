#!/usr/bin/env node
// The tracker-history record: how many issues the client's Jira projects hold, whether the
// private history index is required (THRESHOLD, defined only here), and the client's agreement
// that the index may read them. /setup:start counts through jira-search-read.mjs and calls
// `record`; a human records the agreement with `consent`; history-index.mjs refreshes the count.
// The record holds project and space keys, counts, dates, closed codes, a method string and site
// fingerprints — never a host, an issue key, a summary or connector text
// (.agents/reference/tracker-history.md).
//
//   node tracker-history.mjs threshold
//   node tracker-history.mjs record --limit <n> --project <KEY>=<reader state file>…
//   node tracker-history.mjs record --failed <code> [--project <KEY>]…
//   node tracker-history.mjs consent --permitted-by <t> --on <YYYY-MM-DD> --reader <t>…
//        --site <jira|confluence>=<URL>… [--space <KEY>]…
//   node tracker-history.mjs show
//
// Record: <git toplevel>/.agents/tracker-history.json. Exit 0 ok · 2 usage, refusal or an
// unreadable record.
import { readFileSync, writeFileSync, renameSync, chmodSync, existsSync, mkdirSync, realpathSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { createHash } from 'node:crypto';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { JIRA_PROJECT_KEY_SOURCE } from './backlog-check.mjs';

export const THRESHOLD = 500;
const SELF = fileURLToPath(import.meta.url);
const READER = join(dirname(SELF), 'jira-search-read.mjs');
const REL = '.agents/tracker-history.json';
const PROJECT_KEY = new RegExp(`^${JIRA_PROJECT_KEY_SOURCE}$`);
const SPACE_RE = /^~?[A-Za-z0-9_]+$/;
const DEFINITE = new Set(['required', 'optional']);

export const CODES = ['scope-not-confirmed', 'mcp-not-connected', 'node-missing', 'mcp-error', 'unreadable-page',
  'reader-failed', 'repeated-token', 'repeated-page', 'empty-page-with-token', 'offset-mismatch', 'total-changed',
  'short-read'];
const validCode = (c) => CODES.includes(c) || /^http-[0-9]{3}$/.test(c);

const READER_REASONS = {
  'repeated token': 'repeated-token', 'repeated page': 'repeated-page', 'empty page with token': 'empty-page-with-token',
  'offset mismatch': 'offset-mismatch', 'total changed': 'total-changed', 'short read': 'short-read',
  'unreadable page': 'unreadable-page', 'MCP error': 'mcp-error',
};
// Free `fail --reason` text can carry a host, a key or a token: it is mapped, never echoed.
function readerCode(reason) {
  if (typeof reason !== 'string') return 'reader-failed';
  if (Object.hasOwn(READER_REASONS, reason)) return READER_REASONS[reason];
  const m = /^HTTP ([0-9]{3})$/.exec(reason);
  return m ? `http-${m[1]}` : 'reader-failed';
}

const die = (msg) => { process.stderr.write(`tracker-history: ${msg}\n`); process.exit(2); };
const flag = (args, name) => { const i = args.indexOf(name); return i >= 0 ? args[i + 1] : undefined; };
const flags = (args, name) => args.flatMap((a, i) => (a === name && i + 1 < args.length ? [args[i + 1]] : []));
const uniqSorted = (xs) => [...new Set(xs)].sort();
export const isoNow = () => new Date().toISOString().replace(/\.[0-9]{3}Z$/, 'Z');
export const today = () => new Date().toISOString().slice(0, 10);
export const sha16 = (s) => createHash('sha256').update(s).digest('hex').slice(0, 16);

function realDate(s) {
  if (typeof s !== 'string' || !/^[0-9]{4}-[0-9]{2}-[0-9]{2}$/.test(s)) return false;
  const d = new Date(`${s}T00:00:00Z`);
  return !Number.isNaN(d.getTime()) && d.toISOString().slice(0, 10) === s;
}

export function repoRoot() {
  try {
    return execFileSync('git', ['rev-parse', '--show-toplevel'], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim();
  } catch { return die('not inside a git work tree'); }
}

export const recordPath = (root) => join(root, REL);

export function readRecord(root) {
  const path = recordPath(root);
  if (!existsSync(path)) return null;
  let rec;
  try { rec = JSON.parse(readFileSync(path, 'utf8')); } catch { rec = null; }
  if (!rec || typeof rec !== 'object' || Array.isArray(rec) || rec.schema !== 1) die(`the record ${REL} is unreadable — restore it from git or remove it, then rerun /setup:start`);
  return rec;
}

export function writeRecord(root, rec) {
  const path = recordPath(root);
  mkdirSync(dirname(path), { recursive: true });
  const tmp = `${path}.tmp.${process.pid}`;
  writeFileSync(tmp, JSON.stringify(rec, null, 2) + '\n', { mode: 0o644 });
  chmodSync(tmp, 0o644);
  renameSync(tmp, path);
}

// A persisted agreement is checked where it is used: a hand-edited or mis-merged record must not
// pass the sync gate. Returns what is wrong, or null.
export function checkAccess(rec) {
  const a = rec?.access;
  if (!a || typeof a !== 'object' || Array.isArray(a)) return 'no agreement';
  const texts = (xs) => Array.isArray(xs) && xs.length > 0 && xs.every((x) => typeof x === 'string' && x.trim());
  if (typeof a.permitted_by !== 'string' || !a.permitted_by.trim()) return 'permitted_by is empty';
  if (!realDate(a.permitted_on)) return 'permitted_on is not a date';
  if (!texts(a.readers)) return 'readers are missing';
  if (!Array.isArray(a.jira_projects) || !a.jira_projects.every((k) => typeof k === 'string' && PROJECT_KEY.test(k))) return 'jira_projects are malformed';
  if (!Array.isArray(a.confluence_spaces) || !a.confluence_spaces.every((k) => typeof k === 'string' && SPACE_RE.test(k))) return 'confluence_spaces are malformed';
  if (!Array.isArray(a.sites) || !a.sites.length || !a.sites.every((s) => typeof s === 'string' && /^[0-9a-f]{16}$/.test(s))) return 'sites are malformed';
  return null;
}

// The one state function. lastDecided: the last definitive state (required | optional), if any.
export function evaluate({ count, bound }, lastDecided) {
  if (bound === 'none' || count === null || count === undefined) return { state: 'count unknown' };
  if (count >= THRESHOLD) return { state: 'required' };
  if (bound !== 'exact') return { state: 'count unknown' };
  if (lastDecided === 'required') return { state: 'required', review: `count fell to ${count} on ${today()} — review; the index stays required` };
  return { state: 'optional' };
}

// perProject: {KEY: {status: exact|lower|failed|not run, keys, code}}. total overrides the sum (the
// index passes its union of ids); scope replaces the recorded scope (setup's record does).
export function applyCount(root, perProject, method, total, scope) {
  const old = readRecord(root);
  const vals = Object.values(perProject);
  const bound = !vals.length || vals.every((p) => p.status === 'not run') ? 'none'
    : vals.every((p) => p.status === 'exact') ? 'exact' : 'lower';
  const count = bound === 'none' ? null : (total ?? vals.reduce((s, p) => s + p.keys, 0));
  const lastDecided = DEFINITE.has(old?.state) ? old.state : old?.previous?.state;
  const ev = evaluate({ count, bound }, lastDecided);
  const rec = {
    schema: 1, tracker: 'jira', threshold: THRESHOLD, state: ev.state, count, bound, counted_at: isoNow(), method,
    scope: scope ?? old?.scope ?? { jira_projects: uniqSorted(Object.keys(perProject)) },
    per_project: perProject,
  };
  if (ev.state === 'count unknown') {
    if (DEFINITE.has(old?.state)) {
      const { state, count: c, bound: b, counted_at, method: m } = old;
      rec.previous = { state, count: c, bound: b, counted_at, method: m };
    } else if (old?.previous) rec.previous = old.previous;
  }
  if (ev.review) rec.review = ev.review;
  if (old?.access) rec.access = old.access;
  writeRecord(root, rec);
  return rec;
}

export function normalizeSite(url) {
  const u = new URL(url);
  if (u.protocol !== 'https:' && u.protocol !== 'http:') throw new Error('not an http(s) URL');
  // URL already lower-cases the scheme and host and drops a default port.
  return `${u.protocol}//${u.hostname.toLowerCase()}${u.port ? `:${u.port}` : ''}${u.pathname.replace(/\/+$/, '')}`;
}

// The full site (port and context path kept) and its service, so two installations on one host
// and swapped Jira/Confluence URLs never match.
export const siteFingerprint = (service, url) => sha16(`${service}\n${normalizeSite(url)}`);

function readerEntry(file, limit) {
  let s;
  try {
    s = JSON.parse(execFileSync(process.execPath, [READER, 'summary', '--state', file],
      { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }));
  } catch { return { status: 'failed', keys: 0, code: 'reader-failed' }; }
  const n = Array.isArray(s?.keys) ? s.keys.length : 0;
  if (s?.status === 'complete') {
    let exact = false;
    if (s.mode === 'token') exact = true;
    else if (s.mode === 'offset') {
      // A later page with total -1 finishes an offset read before its first total is reached.
      let ft = null;
      try { ft = JSON.parse(readFileSync(file, 'utf8')).first_total; } catch { ft = null; }
      exact = Number.isInteger(ft) && n >= ft;
    } else if (s.mode === 'single') exact = n + (Number.isInteger(s.overlap) ? s.overlap : 0) < limit;
    return { status: exact ? 'exact' : 'lower', keys: n, code: '' };
  }
  if (s?.status === 'capped') return { status: 'lower', keys: n, code: '' };
  if (s?.status === 'incomplete') return { status: 'failed', keys: n, code: readerCode(s.reason) };
  return { status: 'failed', keys: 0, code: 'reader-failed' };
}

function record(args) {
  const root = repoRoot();
  const failed = flag(args, '--failed');
  const projects = flags(args, '--project');
  let rec;
  if (args.includes('--failed')) {
    if (failed === undefined || !validCode(failed)) die(`--failed takes a closed code (${CODES.join(', ')}, http-<3 digits>)`);
    if (projects.some((k) => !PROJECT_KEY.test(k))) die('--project must be a Jira project key such as PROJ');
    const keys = projects.length ? uniqSorted(projects) : (readRecord(root)?.scope?.jira_projects ?? []);
    const per = Object.fromEntries(keys.map((k) => [k, { status: 'not run', keys: 0, code: failed }]));
    rec = applyCount(root, per, `not run — ${failed}`, undefined, { jira_projects: keys });
  } else {
    const lim = flag(args, '--limit');
    if (!lim || !/^[1-9][0-9]*$/.test(lim)) die('--limit <n> (the page size of the read) is required');
    if (!projects.length) die('record needs --project <KEY>=<reader state file> or --failed <code>');
    const per = {};
    for (const p of projects) {
      const i = p.indexOf('=');
      const key = i > 0 ? p.slice(0, i) : '';
      const file = i > 0 ? p.slice(i + 1) : '';
      if (!PROJECT_KEY.test(key) || !file) die('--project takes <KEY>=<reader state file>, KEY such as PROJ');
      if (Object.hasOwn(per, key)) die('--project names a key twice');
      per[key] = readerEntry(file, Number(lim));
    }
    const keys = uniqSorted(Object.keys(per));
    const sorted = Object.fromEntries(keys.map((k) => [k, per[k]]));
    rec = applyCount(root, sorted, 'mcp jira_search, unique keys', undefined, { jira_projects: keys });
  }
  console.log(`tracker history: ${rec.state} — ${rec.count ?? '?'} ${rec.bound}`);
}

function consent(args) {
  const root = repoRoot();
  // The record comes first: without confirmed projects no agreement can be bound, whatever the flags.
  const rec = readRecord(root);
  const projects = rec?.scope?.jira_projects;
  if (!Array.isArray(projects) || !projects.length) die('no Jira projects recorded — confirm them with /setup:start --rerun');
  const by = flag(args, '--permitted-by');
  if (typeof by !== 'string' || !by.trim()) die('--permitted-by needs a non-empty text');
  const on = flag(args, '--on');
  if (!realDate(on)) die('--on must be a real date YYYY-MM-DD');
  const readers = flags(args, '--reader').map((r) => r.trim());
  if (!readers.length || readers.some((r) => !r)) die('--reader needs at least one non-empty name or role');
  const sites = [];
  const services = new Set();
  for (const s of flags(args, '--site')) {
    const m = /^(jira|confluence)=(.+)$/.exec(s);
    let fp = null;
    if (m) { try { fp = siteFingerprint(m[1], m[2]); } catch { fp = null; } }
    if (!fp) die('--site takes jira=<JIRA_URL> or confluence=<CONFLUENCE_URL> with an http(s) URL');
    services.add(m[1]);
    if (!sites.includes(fp)) sites.push(fp);
  }
  if (!services.has('jira')) die('--site jira=<JIRA_URL> is required');
  const spaces = flags(args, '--space');
  if (spaces.some((k) => !SPACE_RE.test(k))) die('--space must be a Confluence space key');
  if (spaces.length && !services.has('confluence')) die('--space needs --site confluence=<CONFLUENCE_URL>');
  rec.access = {
    permitted_by: by.trim(), permitted_on: on, readers, jira_projects: [...projects],
    confluence_spaces: uniqSorted(spaces), sites, recorded_at: isoNow(),
  };
  writeRecord(root, rec);
  console.log(`consent: recorded for ${projects.length} project(s), ${rec.access.confluence_spaces.length} space(s), ${sites.length} site(s)`);
}

function show() {
  const rec = readRecord(repoRoot()) ?? { state: 'count unknown', bound: 'none', method: 'not evaluated' };
  const lines = [
    `state=${rec.state}`, `count=${rec.count ?? ''}`, `bound=${rec.bound}`, `counted_at=${rec.counted_at ?? ''}`,
    `method=${rec.method}`, `threshold=${rec.threshold ?? THRESHOLD}`, `scope=${(rec.scope?.jira_projects ?? []).join(',')}`,
    `access=${rec.access ? `agreed ${rec.access.permitted_on}` : 'missing'}`,
  ];
  if (rec.review) lines.push(`review=${rec.review}`);
  console.log(lines.join('\n'));
}

const isMain = (() => {
  try { return realpathSync.native(process.argv[1]) === realpathSync.native(SELF); } catch { return false; }
})();
if (isMain) {
  const [cmd, ...args] = process.argv.slice(2);
  if (cmd === 'threshold') console.log(String(THRESHOLD));
  else if (cmd === 'record') record(args);
  else if (cmd === 'consent') consent(args);
  else if (cmd === 'show') show();
  else die('usage: tracker-history.mjs threshold|record|consent|show …');
}
