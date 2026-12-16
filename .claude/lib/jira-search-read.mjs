#!/usr/bin/env node
// Scoped JQL builder and deterministic page reader for a paged jira_search (mcp-atlassian). The MCP
// call stays the model's; this script takes every paging decision from the saved results, so a
// connector that ignores start_at or repeats a token ends an incomplete read, never a short
// complete one (.agents/reference/jira-mcp-atlassian.md → Paging). The state file is owner-only
// and holds keys and tokens only — never an issue's text.
//
//   node jira-search-read.mjs jql --project <KEY> [--term <t>]… [--component <c>]… [--epic <KEY-n>]
//        [--epic-field parent|epic-link] [--key <KEY-n>]… [--all] [--order key|rank]
//   node jira-search-read.mjs page --state <file> --page <result.json> [--limit 50] [--max-keys 500]
//   node jira-search-read.mjs fail --state <file> --reason <text>
//   node jira-search-read.mjs summary --state <file>
//
// page / fail print one line: next page_token=<t> · next start_at=<n> · done keys=<n> ·
// incomplete reason=<r> page=<n> keys=<n> · capped keys=<n>.
// Exit 0 next / done · 3 incomplete / capped · 2 usage or an unreadable input file.
import { readFileSync, writeFileSync, renameSync, chmodSync, existsSync } from 'node:fs';
import { JIRA_PROJECT_KEY_SOURCE, JIRA_ISSUE_KEY_SOURCE } from './backlog-check.mjs';

const PROJECT_KEY = new RegExp(`^${JIRA_PROJECT_KEY_SOURCE}$`);
const ISSUE_KEY = new RegExp(`^${JIRA_ISSUE_KEY_SOURCE}$`);

const die = (msg) => { process.stderr.write(`jira-search-read: ${msg}\n`); process.exit(2); };
const readJson = (path, what) => {
  try { return JSON.parse(readFileSync(path, 'utf8')); } catch { return die(`${what} ${path} is not readable JSON`); }
};
const flag = (args, name) => { const i = args.indexOf(name); return i >= 0 ? args[i + 1] : undefined; };
const flags = (args, name) => args.flatMap((a, i) => (a === name && i + 1 < args.length ? [args[i + 1]] : []));

function writePrivate(path, data) {
  const tmp = `${path}.tmp.${process.pid}`;
  writeFileSync(tmp, JSON.stringify(data, null, 2) + '\n', { mode: 0o600 });
  chmodSync(tmp, 0o600);
  renameSync(tmp, path);
}

function jql(args) {
  const project = flag(args, '--project');
  if (!project || !PROJECT_KEY.test(project)) die('--project must be a Jira project key such as PROJ');
  const field = flag(args, '--epic-field') ?? 'parent';
  if (field !== 'parent' && field !== 'epic-link') die('--epic-field is parent or epic-link');
  const lit = (s) => `"${s.replace(/\\/g, '\\\\').replace(/"/g, '\\"')}"`;
  const clauses = [];
  for (const t of flags(args, '--term')) {
    // Lucene-reserved characters and quotes cannot be escaped reliably inside text ~ — drop them.
    const clean = t.replace(/[+\-&|!(){}[\]^~*?:\\/"]/g, ' ').replace(/\s+/g, ' ').trim();
    if (clean) clauses.push(`text ~ ${lit(clean)}`);
  }
  const comps = flags(args, '--component').filter((c) => c.trim());
  if (comps.length) clauses.push(`component in (${comps.map(lit).join(', ')})`);
  const epic = flag(args, '--epic');
  if (epic !== undefined) {
    if (!ISSUE_KEY.test(epic)) die('--epic must be an issue key such as PROJ-7');
    clauses.push(field === 'parent' ? `parent = ${epic}` : `"Epic Link" = ${epic}`);
  }
  const keys = [...new Set(flags(args, '--key'))];
  for (const k of keys) {
    if (!ISSUE_KEY.test(k) || !k.startsWith(`${project}-`)) die('--key must be an issue key of --project');
  }
  if (keys.length > 50) die('--key takes at most 50 keys per call');
  if (keys.length) clauses.push(`key in (${keys.join(', ')})`);
  const order = flag(args, '--order') ?? 'key';
  if (order !== 'key' && order !== 'rank') die('--order is key or rank');
  const by = order === 'rank' ? 'ORDER BY Rank ASC' : 'ORDER BY key ASC';
  const scope = `project = "${project}"`;
  if (clauses.length) console.log(`${scope} AND (${clauses.join(' OR ')}) ${by}`);
  else if (args.includes('--all')) console.log(`${scope} ${by}`);
  else die('no narrowing clause — pass --term/--component/--epic, or --all for the whole project');
}

const intFlag = (args, name, dflt) => {
  const v = flag(args, name);
  if (v === undefined) return dflt;
  if (!/^[1-9][0-9]*$/.test(v)) die(`${name} must be a positive integer`);
  return Number(v);
};

function readState(path) {
  const st = readJson(path, 'state');
  if (!st || st.v !== 1 || !Array.isArray(st.keys)) die(`state ${path} is not a jira-search-read state`);
  return st;
}

function loadState(args) {
  const path = flag(args, '--state');
  if (!path) die('--state <file> is required');
  if (existsSync(path)) return [path, readState(path)];
  return [path, { v: 1, limit: intFlag(args, '--limit', 50), max_keys: intFlag(args, '--max-keys', 500),
    mode: 'offset', next_start: 0, first_total: null, pages: 0, tokens: [], keys: [], overlap: 0, final: null }];
}

function replay(st) { console.log(st.final.line); process.exit(st.final.code); }

function finish(path, st, status, reason = null) {
  const n = st.keys.length;
  const line = status === 'complete' ? `done keys=${n}`
    : status === 'capped' ? `capped keys=${n}` : `incomplete reason=${reason} page=${st.pages} keys=${n}`;
  st.final = { line, code: status === 'complete' ? 0 : 3, status, reason };
  writePrivate(path, st);
  replay(st);
}

function next(path, st, line) {
  // The cap replaces only a further request: a read that finishes at max_keys is still done.
  if (st.keys.length > st.max_keys) return finish(path, st, 'capped');
  writePrivate(path, st);
  console.log(line);
  process.exit(0);
}

function unwrap(x) {
  const parse = (s) => { try { return JSON.parse(s); } catch { return die('the page wraps a result that is not JSON'); } };
  if (typeof x === 'string') x = parse(x);
  if (x && typeof x === 'object' && !Array.isArray(x) && typeof x.result === 'string') x = parse(x.result);
  return x;
}

function page(args) {
  const [path, st] = loadState(args);
  if (st.final) replay(st);
  const file = flag(args, '--page');
  if (!file) die('--page <result.json> is required');
  const x = unwrap(readJson(file, 'page'));
  const obj = x && typeof x === 'object' && !Array.isArray(x) ? x : {};
  const issues = obj.issues;
  const tok = obj.next_page_token;
  const hasTok = tok !== undefined && tok !== null;
  st.pages += 1;
  if (!Array.isArray(issues) || issues.some((i) => !i || typeof i.key !== 'string' || !i.key)
    || (hasTok && (typeof tok !== 'string' || !tok))) return finish(path, st, 'incomplete', 'unreadable page');

  const seen = new Set(st.keys);
  const fresh = [];
  let dup = 0;
  for (const { key } of issues) {
    if (seen.has(key)) dup += 1;
    else { seen.add(key); fresh.push(key); }
  }
  const add = () => { st.keys.push(...fresh); st.overlap += dup; };

  if (hasTok && st.tokens.includes(tok)) { add(); return finish(path, st, 'incomplete', 'repeated token'); }
  if (issues.length && !fresh.length) return finish(path, st, 'incomplete', 'repeated page');
  if (!issues.length && hasTok) return finish(path, st, 'incomplete', 'empty page with token');
  if (!hasTok && st.mode === 'offset' && Number.isInteger(obj.start_at) && obj.start_at !== st.next_start)
    return finish(path, st, 'incomplete', 'offset mismatch');
  add();

  if (hasTok) {
    st.mode = 'token';
    st.tokens.push(tok);
    return next(path, st, `next page_token=${tok}`);
  }
  // Cloud enhanced search: the token is the only paging, so its absence is the last page.
  if (st.mode === 'token' || obj.total === -1) return finish(path, st, 'complete');
  const total = Number.isInteger(obj.total) && obj.total >= 0 ? obj.total : null;
  if (total !== null && st.first_total !== null && total !== st.first_total)
    return finish(path, st, 'incomplete', 'total changed');
  st.first_total ??= total;
  if (st.first_total !== null) {
    if (st.keys.length >= st.first_total) return finish(path, st, 'complete');
    if (!issues.length) return finish(path, st, 'incomplete', 'short read');
  } else if (issues.length < st.limit) return finish(path, st, 'complete');
  st.next_start += issues.length;
  return next(path, st, `next start_at=${st.next_start}`);
}

function fail(args) {
  const [path, st] = loadState(args);
  if (st.final) replay(st);
  const reason = String(flag(args, '--reason') ?? '').replace(/\s+/g, ' ').trim() || 'unknown error';
  finish(path, st, 'incomplete', reason);
}

function summary(args) {
  const path = flag(args, '--state');
  if (!path || !existsSync(path)) die('summary needs an existing --state <file>');
  const st = readState(path);
  console.log(JSON.stringify({
    status: st.final ? st.final.status : 'in-progress',
    reason: st.final ? st.final.reason : null,
    pages: st.pages,
    mode: st.pages <= 1 && st.mode === 'offset' ? 'single' : st.mode,
    overlap: st.overlap,
    keys: st.keys,
  }));
}

const [cmd, ...args] = process.argv.slice(2);
if (cmd === 'jql') jql(args);
else if (cmd === 'page') page(args);
else if (cmd === 'fail') fail(args);
else if (cmd === 'summary') summary(args);
else die('usage: jira-search-read.mjs jql|page|fail|summary …');
