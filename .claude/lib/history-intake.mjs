#!/usr/bin/env node
// BA intake over the tracker history (#467): decides whether /brainstorm-ba takes the history route and
// lists the offline Jira candidates of the private metadata index and the distilled wiki claims
// (.agents/reference/tracker-history.md → BA intake):
//
//   node history-intake.mjs gate --tracker <jira|github|none> [--partition <fp>]
//   node history-intake.mjs candidates --term <t>… [--component <c>…] [--epic <KEY-n>] [--partition <fp>]
//        [--cap <n>] --out <file>
//   node history-intake.mjs eval --cases <file> --primary <P> [--partition <fp>]
//
// No network. Reads the profile, the record, the wiki, the coverage record and — after the containment
// preflight — the index store; writes only `candidates --out`, a new owner-only file outside the
// repository and the store. stdout carries the one gate line, counts or (eval) case ids and figures —
// never an issue key, a summary, a title or a topic name that fails the slug check.
// Exit 0 live / index / ok · 3 intake=stop or an inconsistent index · 2 usage or refusal.
import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { Exit, readCoverage, topicNote, frontmatter, writeOutside, TOPIC_RE, GAP_KINDS } from './history-distil.mjs';
import { storeHome, storePreflight, readRowsStrict, agreedJira, nearestExisting, keyCmp } from './history-index.mjs';
import { siteFingerprint, evaluate } from './tracker-history.mjs';
import { within } from './backlog-check.mjs';

const SELF = fileURLToPath(import.meta.url);
const RECORD = '.agents/tracker-history.json';
const PROFILE = '.claude/project-profile.json';
const FP_RE = /^[0-9a-f]{16}$/;
const PROJECT_RE = /^[A-Z][A-Z0-9_]*$/;
const KEY_RE = /^([A-Z][A-Z0-9_]*)-[0-9]+$/;
const CASE_RE = /^[a-z0-9-]{1,32}$/;
const RECOUNT = '/setup:start --rerun (recount)';
const SYNC = '! node .claude/lib/history-index.mjs sync';
const INCONSISTENT = 'index inconsistent — ! node .claude/lib/history-index.mjs sync --sweep';
const CONF_NOTE = 'approved space outside the current agreement — approve the topic again';
const KEY_CAP = 50;

const fail = (msg, code = 2) => { throw new Exit(code, msg); };
/** A gate decision that ends the op: printed on stdout, exit 3. */
class Stop extends Error {
  constructor(d) { super('stop'); this.d = d; }
}

const readIf = (root, rel) => { try { return fs.readFileSync(path.join(root, rel), 'utf8'); } catch { return null; } };
const has = (root, rel) => fs.existsSync(path.join(root, rel));
const isObj = (v) => !!v && typeof v === 'object' && !Array.isArray(v);
// The sync writes ISO timestamps; anything else is not an indexed scope.
const isStamp = (v) => typeof v === 'string' && /^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}/.test(v) && Number.isFinite(Date.parse(v));

function repoRoot() {
  const env = Object.fromEntries(Object.entries(process.env).filter(([k]) => !k.startsWith('GIT_')));
  try {
    return execFileSync('git', ['rev-parse', '--show-toplevel'], { env, encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim();
  } catch { return fail('not inside a git work tree'); }
}

/** The flags of one op: {name: [values]}; an unknown flag or a missing value is a usage error. */
function parse(args, allowed, usage) {
  const got = {};
  for (let i = 0; i < args.length; i += 2) {
    const [name, value] = [args[i], args[i + 1]];
    if (!allowed.includes(name) || value === undefined) fail(usage);
    (got[name] ??= []).push(value);
  }
  return got;
}
const one = (got, name, usage) => {
  if ((got[name]?.length ?? 0) > 1) fail(usage);
  return got[name]?.[0];
};
function partitionArg(got, usage) {
  const fp = one(got, '--partition', usage);
  if (fp !== undefined && !FP_RE.test(fp)) fail('--partition must be 16 hex characters');
  return fp;
}

// ---- gate -----------------------------------------------------------------------------------------
const live = (reason) => ({ intake: 'live', reason });
const stop = (reason, next) => ({ intake: 'stop', reason, next });

export function line(d) {
  if (d.intake === 'live') return `intake=live reason=${d.reason}`;
  if (d.intake === 'stop') return `intake=stop reason=${d.reason} next=${d.next}`;
  return `intake=index partition=${d.partition} topics=${d.topics.usable.length}`;
}

function profileMode(root) {
  try { return JSON.parse(readIf(root, PROFILE))?.mode; } catch { return undefined; }
}

/** Runs `fn`; a refusal (Exit) becomes the stop `reason` with its own message as the next step. */
function guarded(reason, fn) {
  try { return { value: fn() }; } catch (e) {
    if (e instanceof Exit) return { stop: stop(reason, e.message) };
    throw e;
  }
}

/** The partition's manifest when every agreed project's scope carries a watermark and a sweep; else null. */
function covering(dir, projects) {
  let m;
  try { m = JSON.parse(fs.readFileSync(path.join(dir, 'manifest.json'), 'utf8')); } catch { return null; }
  if (!isObj(m) || !isObj(m.scopes)) return null;
  const ok = projects.every((P) => {
    const sc = m.scopes[`jira/${P}`];
    return isObj(sc) && isStamp(sc.watermark) && isStamp(sc.swept_at);
  });
  return ok ? m : null;
}

/** Confluence spaces approved for the topic are still agreed, on the agreed Confluence site (the `args` rule). */
function confAgreed(t, rec, agreed) {
  const spaces = t.allowlist?.confluence_spaces;
  if (spaces === undefined || (Array.isArray(spaces) && !spaces.length)) return true;
  if (!Array.isArray(spaces)) return false;
  let fp = null;
  try { if (agreed.env.CONFLUENCE_URL) fp = siteFingerprint('confluence', agreed.env.CONFLUENCE_URL); } catch { fp = null; }
  const agreedSpaces = Array.isArray(rec.access.confluence_spaces) ? rec.access.confluence_spaces : [];
  return spaces.every((s) => agreedSpaces.includes(s)) && !!fp && fp === t.conf_site_fp && rec.access.sites.includes(fp);
}

/** Every coverage topic, usable or blocked with its note; a malformed one is named by its ordinal only. */
function topicsOf(root, rec, agreed, cov) {
  const ctx = { projects: new Set(rec.access.jira_projects), siteFp: siteFingerprint('jira', agreed.env.JIRA_URL), recover: false };
  const usable = [];
  const blocked = [];
  Object.keys(cov.topics).sort().forEach((name, i) => {
    const t = cov.topics[name];
    if (!TOPIC_RE.test(name) || !isObj(t)) {
      blocked.push({ name: `topic ${i + 1}`, note: 'topic record unreadable', malformed: true });
      return;
    }
    let note = topicNote(root, name, t, ctx);
    if (note === null && !confAgreed(t, rec, agreed)) note = CONF_NOTE;
    if (note === null) usable.push({ name, t });
    else blocked.push({ name, note });
  });
  return { usable, blocked };
}

/** The intake decision: {intake, reason, next} or, for intake=index, {partition, manifest, agreed, rec, topics}. */
export function decide(root, { tracker, partition }) {
  if (tracker !== 'jira') return live('tracker-not-jira');
  const recText = readIf(root, RECORD);
  if (recText === null) return profileMode(root) === 'brownfield' ? stop('count-unknown', RECOUNT) : live('no-record');
  let rec;
  try { rec = JSON.parse(recText); } catch { rec = null; }
  if (!isObj(rec) || rec.schema !== 1) return stop('record-unreadable', 'restore it from git or remove it, then /setup:start --rerun');
  if (rec.state !== 'required' && rec.state !== 'optional') return stop('count-unknown', RECOUNT);
  if (rec.state === 'optional') {
    // A mis-merged or hand-edited record never opens the small route: its own count must say optional.
    return evaluate({ count: rec.count, bound: rec.bound }).state === 'optional' ? live('optional') : stop('count-unknown', RECOUNT);
  }
  if (!has(root, '.agents/wiki/SCHEMA.md') || !has(root, '.agents/wiki/index.md')) return stop('no-wiki', '/setup:createwikillm');
  if (!rec.access) return stop('no-agreement', 'record the client agreement (tracker-history.mjs consent)');
  const ag = guarded('no-agreement', () => agreedJira(root, rec, fail));
  if (ag.stop) return ag.stop;
  const agreed = ag.value;
  if (agreed.base !== `https://${agreed.host}` && agreed.base !== `http://${agreed.host}`) {
    return stop('site-not-root', 'site with a port or path — the index partition cannot be bound to it offline');
  }

  const pre = guarded('store-refused', () => storePreflight(agreed.host, '0'.repeat(16), fail));
  if (pre.stop) return pre.stop;
  const hostDir = path.join(storeHome(), agreed.host);
  if (fs.existsSync(path.join(hostDir, '.lock'))) return stop('sync-running', 'a sync is running — wait and rerun');
  let names = [];
  try { names = fs.readdirSync(hostDir).filter((n) => FP_RE.test(n)).sort(); } catch (e) { if (e.code !== 'ENOENT') throw e; }
  const parts = [];
  for (const fp of names) {
    const pf = guarded('store-refused', () => storePreflight(agreed.host, fp, fail));
    if (pf.stop) return pf.stop;
    const m = pf.value.exists ? covering(pf.value.dir, agreed.projects) : null;
    if (m) parts.push({ fp, manifest: m });
  }
  let part;
  if (partition !== undefined) part = parts.find((p) => p.fp === partition);
  else if (parts.length > 1) return stop('several-partitions', `pass --partition ${parts.map((p) => p.fp).join(' | ')}`);
  else [part] = parts;
  if (!part) return stop('no-index', SYNC);

  const cv = guarded('no-topic', () => readCoverage(root));
  if (cv.stop) return cv.stop;
  const topics = topicsOf(root, rec, agreed, cv.value.cov);
  if (!topics.usable.length) {
    const first = topics.blocked[0];
    let next = '/setup:distil-history';
    if (first?.malformed) next = `${first.name}: ${first.note}`;
    else if (first?.note === 'not distilled') next = `/setup:distil-history --resume ${first.name}`;
    else if (first) next = first.note;
    return stop('no-topic', next);
  }
  return { intake: 'index', partition: part.fp, manifest: part.manifest, agreed, rec, topics };
}

const GATE_USAGE = 'usage: history-intake.mjs gate --tracker <jira|github|none> [--partition <fp>]';
function gateOp(args) {
  const got = parse(args, ['--tracker', '--partition'], GATE_USAGE);
  const tracker = one(got, '--tracker', GATE_USAGE);
  if (!['jira', 'github', 'none'].includes(tracker)) fail(GATE_USAGE);
  const partition = partitionArg(got, GATE_USAGE);
  const d = decide(repoRoot(), { tracker, partition });
  console.log(line(d));
  return d.intake === 'stop' ? 3 : 0;
}

// ---- candidates -----------------------------------------------------------------------------------
const inconsistent = () => fail(INCONSISTENT, 3);
const strOrNull = (v) => v === null || typeof v === 'string';
const strings = (v) => Array.isArray(v) && v.every((x) => typeof x === 'string');
const FIELDS = ['summary', 'labels', 'components', 'links', 'updated', 'comments', 'epic', 'parent'];

/** The fields the matcher, the ranking and the cost read, in the writer's shape (history-index.mjs jiraRow). */
function rowShape(r) {
  if (!FIELDS.every((k) => Object.hasOwn(r, k))) return false;
  return strOrNull(r.summary) && strings(r.labels) && strings(r.components) && strOrNull(r.updated) && strOrNull(r.epic)
    && strOrNull(r.parent) && (r.comments === null || (Number.isInteger(r.comments) && r.comments >= 0))
    && Array.isArray(r.links) && r.links.every((l) => isObj(l) && typeof l.key === 'string' && KEY_RE.test(l.key));
}

/**
 * The partition's rows of the agreed projects as one consistent snapshot: every row of its scope and in
 * the writer's shape, live and gone counts equal to the manifest's, no sync lock and an unchanged
 * manifest after the rows were read. {manifest, rows: Map<P, Map<key, row>>}.
 */
function readSnapshot(d) {
  const { host } = d.agreed;
  const pf = storePreflight(host, d.partition, fail);
  const mpath = path.join(pf.dir, 'manifest.json');
  let mtext;
  try { mtext = fs.readFileSync(mpath, 'utf8'); } catch { inconsistent(); }
  let m;
  try { m = JSON.parse(mtext); } catch { m = null; }
  if (!isObj(m) || !isObj(m.scopes)) inconsistent();
  const rows = new Map();
  for (const P of d.agreed.projects) {
    const sc = m.scopes[`jira/${P}`];
    const byKey = readRowsStrict(path.join(pf.dir, 'jira', `${P}.jsonl`));
    if (!isObj(sc) || !byKey) inconsistent();
    const own = new RegExp(`^${P}-[0-9]+$`);
    let liveRows = 0;
    let goneRows = 0;
    for (const r of byKey.values()) {
      if (r.project !== P || !own.test(r.key) || !rowShape(r)) inconsistent();
      if (r.gone) goneRows += 1; else liveRows += 1;
    }
    if (liveRows !== sc.rows || goneRows !== sc.gone) inconsistent();
    rows.set(P, byKey);
  }
  if (fs.existsSync(path.join(path.dirname(pf.dir), '.lock'))) throw new Stop(stop('sync-running', 'a sync is running — wait and rerun'));
  let again;
  try { again = fs.readFileSync(mpath, 'utf8'); } catch { again = null; }
  if (again !== mtext) inconsistent();
  return { manifest: m, rows };
}

const words = (term) => term.toLowerCase().split(/\s+/).filter(Boolean);
const hits = (ws, field) => typeof field === 'string' && ws.every((w) => field.toLowerCase().includes(w));
const projectOf = (key) => KEY_RE.exec(key)?.[1];

/** The gap kinds of one scope (never a detail), plus `run incomplete` for an interrupted walk. */
function gapKinds(m, scope) {
  const kinds = new Set((Array.isArray(m.gaps) ? m.gaps : []).filter((g) => isObj(g) && g.scope === scope && GAP_KINDS.includes(g.kind)).map((g) => g.kind));
  if (isObj(m.scopes[scope]) && m.scopes[scope].progress) kinds.add('run incomplete');
  return [...kinds].sort();
}

function pageKeywords(root, name) {
  const fm = frontmatter(readIf(root, `.agents/wiki/concepts/${name}.md`) ?? '');
  const m = /^keywords: (.*)$/m.exec(fm);
  if (!m) return [];
  try { const v = JSON.parse(m[1]); return strings(v) ? v : []; } catch { return []; }
}

/** The ranked offline candidates of one query over a snapshot (no output). */
export function collect(root, d, snap, { terms, components, epic, cap }) {
  const termWords = terms.map(words).filter((ws) => ws.length);
  const comps = components.map((c) => c.toLowerCase());
  const agreedSet = new Set(d.agreed.projects);
  const found = new Map();
  const dropped = new Set();
  const gone = new Set();
  const rowOf = (key) => snap.rows.get(projectOf(key))?.get(key);
  const add = (key, source, tier, score) => {
    if (!agreedSet.has(projectOf(key))) { dropped.add(key); return; }
    if (rowOf(key)?.gone) { gone.add(key); return; }
    const c = found.get(key) ?? { key, project: projectOf(key), sources: new Set(), tier, score };
    c.sources.add(source);
    c.tier = Math.min(c.tier, tier);
    c.score = Math.max(c.score, score);
    found.set(key, c);
  };

  const direct = [];
  for (const byKey of snap.rows.values()) {
    for (const r of byKey.values()) {
      const fields = [r.summary, ...r.labels, ...r.components];
      let score = termWords.filter((ws) => fields.some((f) => hits(ws, f))).length;
      score += comps.filter((c) => r.components.some((x) => x.toLowerCase() === c)).length;
      if (epic !== undefined && (r.epic === epic || r.parent === epic)) score += 1;
      if (!score) continue;
      if (r.gone) { gone.add(r.key); continue; }
      direct.push(r);
      add(r.key, 'index', 1, score);
    }
  }

  const used = [];
  for (const { name, t } of d.topics.usable) {
    const fields = [name, ...pageKeywords(root, name), ...(strings(t.area?.components) ? t.area.components : [])];
    const score = termWords.filter((ws) => fields.some((f) => hits(ws, f))).length;
    if (!score) continue;
    const invalidated = [...new Set((t.invalidated?.claims ?? []).map((x) => x.id))];
    used.push({ name, status: t.status, claims12: t.claims_sha256.slice(0, 12), invalidated });
    for (const c of t.claims) {
      if (invalidated.includes(c.id)) continue;
      for (const x of c.cites) if (KEY_RE.test(x.key)) add(x.key, `wiki:${name}#${c.id}`, 2, score);
    }
  }

  for (const r of direct) for (const l of r.links) add(l.key, 'link', 3, 0);

  const updated = (key) => rowOf(key)?.updated ?? '';
  const ranked = [...found.values()].sort((a, b) => a.tier - b.tier || b.score - a.score
    || (updated(a.key) < updated(b.key) ? 1 : updated(a.key) > updated(b.key) ? -1 : 0) || keyCmp(a.key, b.key));
  const capped = ranked.length > cap;
  const m = snap.manifest;
  const scopes = {};
  for (const P of d.agreed.projects) {
    const sc = m.scopes[`jira/${P}`];
    scopes[P] = { watermark: sc.watermark.slice(0, 10), swept_at: sc.swept_at.slice(0, 10), gaps: gapKinds(m, `jira/${P}`) };
  }
  const confScopes = {};
  const gapScopes = new Set((Array.isArray(m.gaps) ? m.gaps : []).filter(isObj).map((g) => g.scope));
  for (const s of [...(d.rec.access.confluence_spaces ?? [])].sort()) {
    const scope = `confluence/${s}`;
    if (isObj(m.scopes[scope]) || gapScopes.has(scope)) confScopes[s] = { gaps: gapKinds(m, scope) };
  }
  return {
    schema: 1, partition: d.partition, projects: d.agreed.projects, scopes, conf_scopes: confScopes,
    candidates: ranked.slice(0, cap).map((c) => ({ key: c.key, project: c.project, sources: [...c.sources].sort(), tier: c.tier, score: c.score })),
    topics: { used, blocked: d.topics.blocked.map(({ name, note }) => ({ name, note })) },
    dropped: dropped.size, gone: gone.size, capped,
  };
}

/** The intake decision for an op that needs the index: a stop ends it, a live route is a refusal. */
function indexDecision(root, partition) {
  const d = decide(root, { tracker: 'jira', partition });
  if (d.intake === 'stop') throw new Stop(d);
  if (d.intake === 'live') fail('not above the threshold — use the scoped live read');
  return d;
}

/** --out is new and lies outside the repository and the store, checked before anything is read. */
function checkOut(root, file) {
  if (!file) fail('--out <file> is required');
  const abs = path.resolve(file);
  const real = fs.realpathSync.native(nearestExisting(abs));
  if (within(fs.realpathSync.native(root), real)) fail('--out must be outside the repository');
  const home = storeHome();
  if (within(fs.existsSync(home) ? fs.realpathSync.native(home) : home, real)) fail('--out must be outside the repository and the index store');
  if (fs.existsSync(abs)) fail('--out exists — pass a new path');
}

const CAND_USAGE = 'usage: history-intake.mjs candidates --term <t>… [--component <c>…] [--epic <KEY-n>] [--partition <fp>] [--cap <n>] --out <file>';
function candidatesOp(args) {
  const got = parse(args, ['--term', '--component', '--epic', '--partition', '--cap', '--out'], CAND_USAGE);
  const terms = (got['--term'] ?? []).filter((t) => t.trim());
  const components = (got['--component'] ?? []).filter((c) => c.trim());
  const epic = one(got, '--epic', CAND_USAGE);
  if (epic !== undefined && !KEY_RE.test(epic)) fail('--epic must be an issue key such as PROJ-7');
  if (!terms.length && !components.length && epic === undefined) fail('pass --term, --component or --epic');
  const capText = one(got, '--cap', CAND_USAGE) ?? String(KEY_CAP);
  if (!/^[1-9][0-9]*$/.test(capText)) fail('--cap must be a positive integer');
  const partition = partitionArg(got, CAND_USAGE);
  const file = one(got, '--out', CAND_USAGE);
  const root = repoRoot();
  checkOut(root, file);
  const d = indexDecision(root, partition);
  const res = collect(root, d, readSnapshot(d), { terms, components, epic, cap: Number(capText) });
  writeOutside(root, file, `${JSON.stringify(res, null, 2)}\n`);
  const n = (p) => res.candidates.filter((c) => c.sources.some(p)).length;
  const gaps = [...Object.values(res.scopes), ...Object.values(res.conf_scopes)].reduce((s, x) => s + x.gaps.length, 0);
  console.log(`candidates=${res.candidates.length} index=${n((s) => s === 'index')} wiki=${n((s) => s.startsWith('wiki:'))} `
    + `link=${n((s) => s === 'link')} dropped=${res.dropped} gone=${res.gone} capped=${res.capped ? 'yes' : 'no'} gaps=${gaps}`);
  return 0;
}

// ---- eval -----------------------------------------------------------------------------------------
// Cost model (tracker-history.md → BA intake → Measured): one search page per 50 keys of a searched
// project, at least one; a full enumeration reads every live row; tokens ≈ 1500 + 300 × comments per item
// (history-distil.mjs TOKEN_RULE) — a heuristic, not a measurement.
const FIGURES = ['offline', 'live', 'known', 'union', 'found_offline', 'found_union', 'forbidden_found', 'recall',
  'recall_offline', 'dropped', 'search_pages', 'sweep_pages', 'tokens'];
const round2 = (x) => Math.round(x * 100) / 100;
const keyList = (v) => Array.isArray(v) && v.every((k) => typeof k === 'string' && KEY_RE.test(k));

function readCases(file) {
  let doc;
  try { doc = JSON.parse(fs.readFileSync(file, 'utf8')); } catch { return fail('--cases is not readable JSON'); }
  if (!isObj(doc) || !Array.isArray(doc.cases)) fail('--cases holds no cases list');
  for (const c of doc.cases) {
    if (!isObj(c) || typeof c.id !== 'string' || !CASE_RE.test(c.id)) fail('a case id must match ^[a-z0-9-]{1,32}$');
    const live = c.live ?? {};
    if (!strings(c.terms ?? []) || !strings(c.components ?? []) || !keyList(c.known ?? []) || !keyList(c.expected ?? [])
      || !keyList(c.forbidden ?? []) || !isObj(live) || !Object.values(live).every(keyList)) {
      fail(`case ${c.id} is malformed`);
    }
  }
  return doc.cases;
}

function figures(root, d, snap, c, primary) {
  const res = collect(root, d, snap, { terms: c.terms ?? [], components: c.components ?? [], epic: undefined, cap: KEY_CAP });
  const offline = new Set(res.candidates.map((x) => x.key));
  const liveKeys = new Set(Object.values(c.live ?? {}).flat());
  const known = new Set(c.known ?? []);
  const union = new Set([...offline, ...known, ...liveKeys]);
  const expected = c.expected ?? [];
  const count = (keys, set) => keys.filter((k) => set.has(k)).length;
  const searched = new Set([...offline, ...liveKeys]);
  const searchPages = [...new Set([...d.agreed.projects, primary])]
    .reduce((s, P) => s + Math.max(1, Math.ceil([...searched].filter((k) => projectOf(k) === P).length / KEY_CAP)), 0);
  const sweepPages = d.agreed.projects.reduce((s, P) => s + Math.ceil(snap.manifest.scopes[`jira/${P}`].rows / KEY_CAP), 0);
  const tokens = [...union].reduce((s, k) => {
    const n = snap.rows.get(projectOf(k))?.get(k)?.comments;
    return s + 1500 + 300 * (Number.isInteger(n) ? n : 0);
  }, 0);
  const fo = count(expected, offline);
  const fu = count(expected, union);
  return {
    offline: offline.size, live: liveKeys.size, known: known.size, union: union.size, found_offline: fo, found_union: fu,
    forbidden_found: count(c.forbidden ?? [], union), recall: expected.length ? round2(fu / expected.length) : null,
    recall_offline: expected.length ? round2(fo / expected.length) : null, dropped: res.dropped, search_pages: searchPages,
    sweep_pages: sweepPages, tokens, expected: expected.length,
  };
}

const EVAL_USAGE = 'usage: history-intake.mjs eval --cases <file> --primary <P> [--partition <fp>]';
function evalOp(args) {
  const got = parse(args, ['--cases', '--primary', '--partition'], EVAL_USAGE);
  const file = one(got, '--cases', EVAL_USAGE);
  const primary = one(got, '--primary', EVAL_USAGE);
  if (!file || !primary || !PROJECT_RE.test(primary)) fail(EVAL_USAGE);
  const partition = partitionArg(got, EVAL_USAGE);
  const cases = readCases(file);
  const root = repoRoot();
  const d = indexDecision(root, partition);
  const snap = readSnapshot(d);
  const rows = cases.map((c) => ({ id: c.id, ...figures(root, d, snap, c, primary) }));
  const sum = (k) => rows.reduce((s, r) => s + r[k], 0);
  const expected = sum('expected');
  const total = Object.fromEntries(FIGURES.map((k) => [k, k.startsWith('recall') ? null : sum(k)]));
  total.recall = expected ? round2(sum('found_union') / expected) : null;
  total.recall_offline = expected ? round2(sum('found_offline') / expected) : null;
  const shown = rows.map((r) => Object.fromEntries([['id', r.id], ...FIGURES.map((k) => [k, r[k]])]));
  console.log(JSON.stringify({ cases: shown, total }, null, 2));
  return 0;
}

// ---- main -----------------------------------------------------------------------------------------
const USAGE = 'usage: history-intake.mjs gate|candidates|eval … (see the header)';
export function main(argv) {
  const [cmd, ...args] = argv;
  try {
    if (cmd === 'gate') return gateOp(args);
    if (cmd === 'candidates') return candidatesOp(args);
    if (cmd === 'eval') return evalOp(args);
    return fail(USAGE);
  } catch (e) {
    if (e instanceof Stop) { console.log(line(e.d)); return 3; }
    if (e instanceof Exit) { process.stderr.write(`history-intake: ${e.message}\n`); return e.code; }
    process.stderr.write(`history-intake: internal error — ${e?.name ?? 'Error'}\n`);
    return 2;
  }
}

const isMain = (() => {
  try { return fs.realpathSync.native(process.argv[1]) === fs.realpathSync.native(SELF); } catch { return false; }
})();
if (isMain) process.exitCode = main(process.argv.slice(2));
