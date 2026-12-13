#!/usr/bin/env node
// Loopback fake of Jira Cloud, Jira Data Center and Confluence Cloud v2 for history-index-test.sh.
//   node fake-atlassian.mjs --data <file> --log <file> --port-file <file>
// It re-reads the data file on every request, so a test changes data or faults between runs on one
// port. Fault counters (`*_n`, counted over search and page-list requests) reset whenever the data
// file's mtime or its `version` changes, so each case counts from its own first request; each fault
// fires once per data version. One JSON line per request goes to the log — never the auth header.
import http from 'node:http';
import { readFileSync, writeFileSync, statSync, appendFileSync } from 'node:fs';

const arg = (n) => { const i = process.argv.indexOf(n); return i >= 0 ? process.argv[i + 1] : undefined; };
const DATA = arg('--data'); const LOG = arg('--log'); const PORT_FILE = arg('--port-file');
const EPIC = 'com.pyxis.greenhopper.jira:gh-epic-link';

let st = { mtime: null, version: undefined, n: 0, keyonly: 0, fired: new Set() };
function load() {
  const m = statSync(DATA).mtimeMs;
  const data = JSON.parse(readFileSync(DATA, 'utf8'));
  const version = data.version ?? data.faults?.version;
  if (m !== st.mtime || version !== st.version) st = { mtime: m, version, n: 0, keyonly: 0, fired: new Set() };
  return data;
}
function persist(data) { writeFileSync(DATA, JSON.stringify(data)); st.mtime = statSync(DATA).mtimeMs; }
const once = (name) => (st.fired.has(name) ? false : (st.fired.add(name), true));
const num = (k) => Number(k.slice(k.lastIndexOf('-') + 1));

function account(data, req) {
  const h = req.headers.authorization ?? '';
  let id = null;
  if (h.startsWith('Basic ')) id = Buffer.from(h.slice(6), 'base64').toString('utf8').split(':')[0];
  else if (h.startsWith('Bearer ')) id = h.slice(7);
  return id && data.accounts?.[id] ? data.accounts[id] : null;
}

function pick(issue, fields) {
  if (fields.length === 1 && fields[0] === 'key') return { id: issue.id, key: issue.key };
  const f = {};
  for (const k of fields) if (k in (issue.fields ?? {})) f[k] = issue.fields[k];
  return { id: issue.id, key: issue.key, fields: f };
}

function search(data, acct, body) {
  const jql = String(body.jql ?? '');
  const proj = /project = "([A-Z][A-Z0-9_]*)"/.exec(jql)?.[1];
  const upd = /updated >= "([0-9]{4})\/([0-9]{2})\/([0-9]{2}) ([0-9]{2}):([0-9]{2})"/.exec(jql);
  const after = /key > ([A-Z][A-Z0-9_]*-[0-9]+)/.exec(jql)?.[1];
  const inList = /key in \(([^)]*)\)/.exec(jql)?.[1];
  let list = [...(data.issues?.[proj] ?? [])];
  if (Array.isArray(acct.visible)) list = list.filter((i) => acct.visible.includes(i.key));
  if (upd) {
    const t = Date.UTC(+upd[1], +upd[2] - 1, +upd[3], +upd[4], +upd[5]);
    list = list.filter((i) => Date.parse(i.fields?.updated ?? 0) >= t);
  }
  if (after) list = list.filter((i) => num(i.key) > num(after));
  if (inList !== undefined) {
    const want = new Set(inList.split(',').map((s) => s.trim()));
    const drop = new Set(data.faults?.key_in_drop ?? []);
    list = list.filter((i) => want.has(i.key) && !drop.has(i.key));
  }
  list.sort((a, b) => num(a.key) - num(b.key));
  const max = Number.isInteger(body.maxResults) ? body.maxResults : 50;
  const fields = Array.isArray(body.fields) ? body.fields : ['id'];
  return { all: list, page: list.slice(0, max).map((i) => pick(i, fields)) };
}

const server = http.createServer((req, res) => {
  let raw = '';
  req.on('data', (c) => { raw += c; });
  req.on('end', async () => {
    const url = new URL(req.url, 'http://fake.invalid');
    const entry = { method: req.method, path: url.pathname };
    const send = (status, obj, headers = {}) => {
      entry.status = status;
      appendFileSync(LOG, JSON.stringify(entry) + '\n');
      res.writeHead(status, { 'content-type': 'application/json', ...headers });
      res.end(obj === undefined ? '' : JSON.stringify(obj));
    };
    let data;
    try { data = load(); } catch { return send(500, { error: 'data' }); }
    const f = data.faults ?? {};
    const acct = account(data, req);
    if (!acct) return send(401, { error: 'auth' });
    const p = url.pathname;
    let body = {};
    try { body = raw ? JSON.parse(raw) : {}; } catch { body = {}; }

    if (req.method === 'GET' && p === '/rest/api/2/serverInfo') {
      if (f.delay_ms?.serverInfo) await new Promise((r) => setTimeout(r, f.delay_ms.serverInfo));
      return send(200, { deploymentType: data.mode === 'cloud' ? 'Cloud' : 'DataCenter', version: '9.17.0' });
    }
    if (req.method === 'GET' && p === '/rest/api/2/myself') {
      if (f.identity === null) return send(200, {});
      const { visible, ...me } = acct;
      return send(200, me);
    }
    if (req.method === 'GET' && p === '/rest/api/2/field') {
      const base = [{ id: 'summary', name: 'Summary', schema: { type: 'string' } }];
      return send(200, data.epic_field ? [...base, { id: 'customfield_10014', name: 'Epic Link', schema: { type: 'any', custom: EPIC } }] : base);
    }
    const cloudSearch = p === '/rest/api/3/search/jql' && data.mode === 'cloud';
    const dcSearch = p === '/rest/api/2/search' && data.mode === 'dc';
    if (req.method === 'POST' && (cloudSearch || dcSearch)) {
      st.n += 1;
      entry.jql = body.jql; entry.fields = body.fields;
      if (body.startAt !== undefined) entry.startAt = body.startAt;
      const keyOnly = Array.isArray(body.fields) && body.fields.length === 1 && body.fields[0] === 'key';
      if (keyOnly) st.keyonly += 1;
      if (f.empty_contradicts && once('empty')) return send(200, cloudSearch ? { issues: [], isLast: false } : { startAt: 0, total: 5, issues: [] });
      if (f.rate_limit_n === st.n && once('429')) return send(429, { error: 'rate' }, { 'Retry-After': '0' });
      if (f.redirect_n === st.n && once('302')) return send(302, undefined, { Location: 'http://127.0.0.1:1/' });
      if (f.fail_search_n === st.n && once('fail')) return send(f.status ?? 503, { error: 'fail' });
      if (f.fail_keyonly_n === st.keyonly && keyOnly && once('failkey')) return send(f.status ?? 503, { error: 'fail' });
      if (f.fail_keyin && /key in \(/.test(String(body.jql))) return send(503, { error: 'fail' });
      const r = search(data, acct, body);
      if (f.edit_after_n && f.edit_after_n.n === st.n && once('edit')) {
        const e = f.edit_after_n;
        const proj = e.key.slice(0, e.key.lastIndexOf('-'));
        const issue = (data.issues[proj] ?? []).find((i) => i.key === e.key);
        if (issue) { issue.fields.updated = e.updated; persist(data); }
      }
      if (cloudSearch) return send(200, { issues: r.page, isLast: r.all.length <= r.page.length });
      return send(200, { startAt: 0, maxResults: body.maxResults, total: r.all.length, issues: r.page });
    }
    if (req.method === 'GET' && p === '/wiki/rest/api/user/current') {
      if (f.identity === null || f.conf_identity === null) return send(200, {});
      if (data.confluence === 'unsupported') return send(200, { username: 'u', userKey: 'k' });
      return send(200, { accountId: acct.accountId, type: 'known' });
    }
    if (req.method === 'GET' && p === '/wiki/api/v2/spaces') {
      if (data.confluence === 'unsupported' || !data.confluence) return send(404, { error: 'no v2' });
      if (f.fail_spaces) return send(f.fail_spaces, { error: 'fail' });
      const keys = (url.searchParams.get('keys') ?? '').split(',');
      const results = Object.entries(data.confluence.spaces ?? {}).filter(([k]) => keys.includes(k)).map(([k, s]) => ({ id: s.id, key: k }));
      return send(200, { results, _links: {} });
    }
    const pm = /^\/wiki\/api\/v2\/spaces\/([^/]+)\/pages$/.exec(p);
    if (req.method === 'GET' && pm && data.confluence && data.confluence !== 'unsupported') {
      st.n += 1;
      const cursor = url.searchParams.get('cursor');
      if (cursor !== null) entry.cursor = cursor;
      const space = Object.values(data.confluence.spaces ?? {}).find((s) => String(s.id) === pm[1]);
      if (!space) return send(404, { error: 'space' });
      if (f.fail_search_n === st.n && once('fail')) return send(f.status ?? 503, { error: 'fail' });
      if (f.bad_cursor !== undefined && cursor === f.bad_cursor && once('badcursor')) return send(400, { error: 'cursor' });
      const limit = Number(url.searchParams.get('limit') ?? 25);
      const off = cursor === null ? 0 : Number(cursor);
      const pages = (space.pages ?? []).filter((x) => (url.searchParams.get('status') ?? 'current') === 'current' ? x.status === 'current' : true);
      const results = pages.slice(off, off + limit);
      const links = {};
      if (f.next_override !== undefined) links.next = f.next_override;
      else if (off + limit < pages.length) links.next = `/wiki/api/v2/spaces/${pm[1]}/pages?cursor=${off + limit}&limit=${limit}&status=current`;
      return send(200, { results, _links: links });
    }
    return send(404, { error: 'route' });
  });
});

server.listen(0, '127.0.0.1', () => { writeFileSync(PORT_FILE, String(server.address().port)); });
