#!/usr/bin/env node
// Tracker-history distillation (#465): turns one approved area of the client's tracker history into a
// cited wiki topic page and owned `Q-n` in the /discover ledger. The Workflow readers fetch the issues;
// this script owns every check and every write (.agents/reference/tracker-history.md → Distillation):
//
//   node history-distil.mjs select --area <name>=<component>[,<component>…] --module <dir>… [--since YYYY-MM-DD]
//        [--cap <n>] [--follow-cap <n>] [--partition <fp>] [--date YYYY-MM-DD] --out <file>
//   node history-distil.mjs select --list-components [--partition <fp>] --out <file>
//   node history-distil.mjs approve --selection <file> --approved-by <who> --client <who> --on <YYYY-MM-DD>
//   node history-distil.mjs args --topic <name> --out <file> [--date YYYY-MM-DD]
//   node history-distil.mjs render --topic <name> --result <file> [--date YYYY-MM-DD]
//   node history-distil.mjs ledger --topic <name> [--date YYYY-MM-DD]
//   node history-distil.mjs verify [--topic <name>] [--date YYYY-MM-DD]
//   node history-distil.mjs invalidate [--topic <name>] [--date YYYY-MM-DD]
//   node history-distil.mjs answer --round <file>
//   node history-distil.mjs answer --resume
//
// No network. `select` and `args` write only a new file outside the repository; `approve`, `render` and
// `ledger` write the coverage record, the topic page, the wiki index and log, docs/discovery.md and
// PRD §13, each through a symlink and containment check. `verify` (#466) reads the private index
// read-only and writes nothing; `invalidate` writes only the coverage record, the topic page and log.md.
// `answer` (#623) records one client round over history `Q-n` and writes the coverage record, the topic
// pages, .agents/wiki/reference/client-vocabulary.md and client-rules.md, the wiki index and log,
// .agents/memory/decisions.md, docs/discovery.md and PRD §13. stdout carries counts, ids and reason codes —
// never a statement, a quote, a summary, a client answer, a respondent or an issue key list.
// Exit 0 ok · 2 usage or refusal (nothing written) · 3 a lock held or a symlinked / non-regular target ·
// 4 a file changed during the write.
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { readRecord, today, siteFingerprint } from './tracker-history.mjs';
import {
  findPartitions, agreedJira, loadRows, redactText, keyCmp, nearestExisting, storePreflight, readRowsStrict,
} from './history-index.mjs';
import { writeReplace } from './coding-standards-render.mjs';
import {
  questionEntries, openQuestions, parkedQuestions, nextQid, isClosed, historyEntry,
} from './discovery-ledger.mjs';
import { loadInventory, sha256, within } from './backlog-check.mjs';

export const KINDS = ['decision', 'rule', 'term', 'integration', 'defect'];
export const STATES = ['observed', 'historical exception', 'superseded'];
// A topic page claim line: `- **<id>** · <kind> · <state> · <marker> — <statement>`.
const DAY_RE = '[0-9]{4}-[0-9]{2}-[0-9]{2}';
const CONFIRMED_MARK = `confirmed ${DAY_RE} \\(Q-[0-9]+\\)`;
const INVALIDATED_MARK = `invalidated \\((?:changed|withdrawn) ${DAY_RE}\\)`;
const ANY_MARK = `inferred|${CONFIRMED_MARK}|${INVALIDATED_MARK}`;
const INVALIDATED_RE = new RegExp(`^(?:${INVALIDATED_MARK})$`);
/** The head of `id`'s claim line — groups: 1 id and kind, 2 the state field, 3 the marker; `state` and `marker` are regex sources. */
const claimHead = (id, state, marker, flags = '') => new RegExp(`^(- \\*\\*${id}\\*\\* · (?:${KINDS.join('|')}) · )((?:${state}) · )(${marker}) — `, flags);
// The closed reason codes of a refused item, in the order of the Claim contract table, then the codes of
// the associations (followed entries, conflicts, qualifications, keywords).
export const REASONS = [
  'unknown kind', 'state not allowed', 'uncited', 'citation incomplete', 'source unsupported',
  'citation outside the selection', 'version mismatch', 'outside the allowlist', 'follow cap exceeded',
  'followed from unapproved key', 'no code anchor', 'code path not at sha', 'outside the module roots',
  'decision without reason', 'integration incomplete', 'defect not recurring', 'superseded without successor',
  'secret pattern', 'quote too long', 'conflict claim refused', 'PRD quote not found', 'settled reference not found',
  'question without candidate', 'keyword without claim',
];
const PREDICATES = {
  decision: 'the type or a label matches decision|adr',
  integration: 'a component, label or type matches integration|interface|api|webhook',
  'incident-cluster': 'a defect in a component × month of creation with at least 3 defects',
  discussed: 'comments ≥ max(10, the area\'s 90th percentile)',
  'link-hub': 'at least 5 links',
  recent: 'updated on or after --since',
};
const AGE_FREE = ['decision', 'integration', 'incident-cluster', 'discussed', 'link-hub'];
const REOPENED = 'reopened — the index records no reopen count';
const TOKEN_RULE = 'tokens ≈ Σ(1500 + 300 × comments) per item — a heuristic';
const COVERAGE = '.agents/wiki/meta/history-coverage.json';
const WIKI_LOCK = '.agents/wiki/meta/.history-distil.lock';
const DISCOVER_LOCK = 'docs/.discover-runs.lock';
const DECIDING = ['docs/PRD.md', 'docs/discovery.md', '.agents/memory/decisions.md'];
export const TOPIC_RE = /^[a-z0-9][a-z0-9-]{0,62}$/;
const KEY_RE = /^([A-Z][A-Z0-9_]*)-[0-9]+$/;
const CONF_RE = /^conf:(~?[A-Za-z0-9_]+)\/([0-9]+)$/;
const ID_RE = /^[a-z][a-z0-9_-]{0,31}$/;
// A Jira `updated` value or a Confluence page version: one token, never prose.
const VERSION_RE = /^[0-9A-Za-z:.+-]{1,40}$/;
const SELF = fileURLToPath(import.meta.url);

export class Exit extends Error {
  constructor(code, msg) { super(msg); this.code = code; }
}
const fail = (msg, code = 2) => { throw new Exit(code, msg); };
const flag = (args, name) => { const i = args.indexOf(name); return i >= 0 ? args[i + 1] : undefined; };
const flags = (args, name) => args.flatMap((a, i) => (a === name && i + 1 < args.length ? [args[i + 1]] : []));
const realDate = (s) => typeof s === 'string' && /^[0-9]{4}-[0-9]{2}-[0-9]{2}$/.test(s)
  && new Date(`${s}T00:00:00Z`).toISOString().slice(0, 10) === s;
const dateArg = (args) => {
  const d = flag(args, '--date') ?? today();
  if (!realDate(d)) fail('--date must be a real date YYYY-MM-DD');
  return d;
};

function git(root, args) {
  const env = Object.fromEntries(Object.entries(process.env).filter(([k]) => !k.startsWith('GIT_')));
  try {
    return execFileSync('git', ['--literal-pathspecs', '-C', root, ...args], { env, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] });
  } catch { return null; }
}

export const repoRoot = () => git(process.cwd(), ['rev-parse', '--show-toplevel'])?.trim() ?? fail('not inside a git work tree');

/** A scratch output: outside the repository (resolved on both sides) and new (`wx`). */
export function writeOutside(root, file, text) {
  if (!file) fail('--out <file> is required');
  const abs = path.resolve(file);
  if (within(fs.realpathSync.native(root), fs.realpathSync.native(nearestExisting(abs)))) fail('--out must be outside the repository');
  if (fs.existsSync(abs)) fail('--out exists — pass a new path');
  fs.mkdirSync(path.dirname(abs), { recursive: true });
  const fd = fs.openSync(abs, 'wx', 0o600);
  try { fs.writeSync(fd, text); } finally { fs.closeSync(fd); }
}

/**
 * A write target inside the repository: no symlinked or non-directory component from the root down, the
 * nearest existing ancestor resolved under the root, an existing target a regular file; the missing
 * parents are created. Returns the absolute path.
 */
function safeTarget(root, rel, { dir = false } = {}) {
  const parts = rel.split('/');
  let cur = root;
  for (let i = 0; i < parts.length; i += 1) {
    cur = path.join(cur, parts[i]);
    let st;
    try { st = fs.lstatSync(cur); } catch (e) { if (e.code === 'ENOENT') break; throw e; }
    if (st.isSymbolicLink()) fail(`${parts.slice(0, i + 1).join('/')} is a symlink`, 3);
    const last = i === parts.length - 1;
    if ((!last || dir) ? !st.isDirectory() : !st.isFile()) fail(`${parts.slice(0, i + 1).join('/')} is not a regular ${(!last || dir) ? 'directory' : 'file'}`, 3);
  }
  const abs = path.join(root, rel);
  if (!within(fs.realpathSync.native(root), fs.realpathSync.native(nearestExisting(abs)))) fail(`${rel} lies outside the repository`, 3);
  fs.mkdirSync(dir ? abs : path.dirname(abs), { recursive: true });
  return abs;
}

/** An mkdir lock, removed by the returned release (call it in `finally`). */
function lock(root, rel, what) {
  const abs = path.join(safeTarget(root, path.posix.dirname(rel), { dir: true }), path.posix.basename(rel));
  try { fs.mkdirSync(abs); } catch {
    fail(`another ${what} is running (${rel}) — if none is active, remove that empty directory and retry`, 3);
  }
  return () => { try { fs.rmdirSync(abs); } catch { /* already gone */ } };
}

/** Compare-and-rename: `next` replaces `abs` only while its bytes are still `snapshot` (null: create new). */
function commitFile(abs, snapshot, next) {
  if (snapshot === null) {
    let fd;
    try { fd = fs.openSync(abs, 'wx', 0o644); } catch { fail(`${path.basename(abs)} appeared during the write — rerun`, 4); }
    try { fs.writeSync(fd, next); } finally { fs.closeSync(fd); }
    return;
  }
  if (next === snapshot) return;
  const mode = fs.statSync(abs).mode & 0o7777;
  const tmp = path.join(path.dirname(abs), `.${path.basename(abs)}.${process.pid}.${crypto.randomBytes(4).toString('hex')}`);
  fs.writeFileSync(tmp, next, { mode, flag: 'wx' });
  if (fs.readFileSync(abs, 'utf8') !== snapshot) {
    fs.unlinkSync(tmp);
    fail(`${path.basename(abs)} changed during the write — rerun`, 4);
  }
  fs.renameSync(tmp, abs);
}

export const readIf = (root, rel) => { try { return fs.readFileSync(path.join(root, rel), 'utf8'); } catch { return null; } };

export function readCoverage(root) {
  const text = readIf(root, COVERAGE);
  if (text === null) return { text: null, cov: { schema: 1, topics: {} } };
  let cov;
  try { cov = JSON.parse(text); } catch { cov = null; }
  if (!cov || typeof cov !== 'object' || cov.schema !== 1 || !cov.topics || typeof cov.topics !== 'object') {
    fail(`the coverage record ${COVERAGE} is unreadable — restore it from git`);
  }
  return { text, cov };
}
const coverageText = (cov) => `${JSON.stringify(cov, null, 2)}\n`;

/** The canonical approved read set: keys in proposal order, the module roots, the allowlist, the follow cap. */
const readSha = ({ keys, modules, allowlist, follow_cap: fc }) => sha256(JSON.stringify({
  keys, modules, allowlist: { jira_projects: allowlist.jira_projects, confluence_spaces: allowlist.confluence_spaces }, follow_cap: fc,
}));
const entrySha = (t) => readSha({ keys: t.read.map((x) => x.key), modules: t.area.modules, allowlist: t.allowlist, follow_cap: t.follow_cap });

const pageRel = (topic) => `.agents/wiki/concepts/${topic}.md`;
export const frontmatter = (text) => {
  const m = /^---\n([\s\S]*?)\n---\n/.exec(text);
  return m ? m[1] : '';
};

/** null when the topic's page slot is free or holds the page this script wrote for it; else the reason. */
function pageSlot(root, topic, entry) {
  const text = readIf(root, pageRel(topic));
  if (text === null) return null;
  const ours = /^generator: history-distil$/m.test(frontmatter(text));
  const sha = sha256(text);
  if (ours && entry?.page && (sha === entry.page.sha256 || sha === entry.page.pending_sha256)) return null;
  if (!entry?.page) return 'page exists — choose another topic name';
  return ours ? 'page edited by hand — restore it from git or remove it' : 'page exists — not written by history-distil';
}

/** A canonical repo-relative path: no empty, `.` or `..` segment, no backslash, not absolute. */
const canonical = (p) => typeof p === 'string' && p.length > 0 && !p.includes('\\') && !p.startsWith('/')
  && p.split('/').every((s) => s && s !== '.' && s !== '..');

// ---- select ---------------------------------------------------------------------------------------
function minusYear(day) {
  const [y, m, d] = day.split('-').map(Number);
  const last = new Date(Date.UTC(y - 1, m, 0)).getUTCDate();
  return `${y - 1}-${String(m).padStart(2, '0')}-${String(Math.min(d, last)).padStart(2, '0')}`;
}

/** The record with its client agreement and the agreed root site: {rec, agreed}. */
function agreedSite(root) {
  const rec = readRecord(root);
  if (!rec) fail('no tracker-history record — run /setup:start');
  if (!rec.access) fail('no client agreement — record it with ! node .claude/lib/tracker-history.mjs consent …');
  const agreed = agreedJira(root, rec, fail);
  if (agreed.base !== `https://${agreed.host}` && agreed.base !== `http://${agreed.host}`) {
    fail('site with a port or path — the index partition cannot be bound to it offline');
  }
  return { rec, agreed };
}

/** The agreed site and the covering partition: {agreed, part, unavailable}. */
function agreedIndex(root, partitionFp) {
  const { agreed } = agreedSite(root);
  const parts = findPartitions(root).filter((p) => p.name === 'JIRA_URL' && p.fp && p.host === agreed.host && p.manifest
    && agreed.projects.every((P) => p.manifest.scopes?.[`jira/${P}`]));
  if (!parts.length) fail('no index partition covers the agreed projects — run ! node .claude/lib/history-index.mjs sync');
  let part;
  if (partitionFp) {
    part = parts.find((p) => p.fp === partitionFp);
    if (!part) fail(`partition ${partitionFp} does not cover the agreed projects`);
  } else if (parts.length > 1) {
    fail(`several index partitions cover the agreed projects — pass --partition ${parts.map((p) => p.fp).join(' | ')}`);
  } else [part] = parts;
  const unavailable = [];
  for (const P of agreed.projects) {
    const scope = `jira/${P}`;
    const sc = part.manifest.scopes[scope];
    const gaps = (part.manifest.gaps ?? []).filter((g) => g.scope === scope);
    if (!sc.swept_at || sc.progress || gaps.some((g) => g.kind === 'run incomplete')) {
      fail(`index incomplete for ${P} — rerun ! node .claude/lib/history-index.mjs sync`);
    }
    for (const g of gaps) unavailable.push({ scope, kind: g.kind });
  }
  return { agreed, part, unavailable };
}

function allRows(part, projects) {
  const rows = [];
  for (const P of projects) rows.push(...loadRows(path.join(part.dir, 'jira', `${P}.jsonl`)).values());
  return rows;
}

/** The predicates one index row matches. */
function predicatesOf(row, ctx) {
  const t = row.type ?? '';
  const labels = Array.isArray(row.labels) ? row.labels : [];
  const comps = Array.isArray(row.components) ? row.components : [];
  const out = [];
  if (/decision|adr/i.test(t) || labels.some((l) => /decision|adr/i.test(l))) out.push('decision');
  if ([t, ...labels, ...comps].some((s) => /integration|interface|api|webhook/i.test(s))) out.push('integration');
  if (/bug|defect/i.test(t) && comps.some((c) => (ctx.clusters.get(`${c}\0${(row.created ?? '').slice(0, 7)}`) ?? 0) >= 3)) out.push('incident-cluster');
  if ((row.comments ?? 0) >= ctx.discussed) out.push('discussed');
  if ((row.links?.length ?? 0) >= 5) out.push('link-hub');
  if (typeof row.updated === 'string' && row.updated.slice(0, 10) >= ctx.since) out.push('recent');
  return out;
}

function parseSelectOptions(args, root) {
  const date = dateArg(args);
  const area = flag(args, '--area');
  const m = /^([^=]+)=(.+)$/.exec(area ?? '');
  if (!m) fail('--area <name>=<component>[,<component>…] is required');
  const topic = m[1];
  if (!TOPIC_RE.test(topic)) fail('--area name must be lower-case letters, digits and hyphens');
  const components = [...new Set(m[2].split(',').map((c) => c.trim()).filter(Boolean))];
  if (!components.length) fail('--area names no component');
  const modules = flags(args, '--module');
  if (!modules.length) fail('--module <dir> is required (a repo-relative directory)');
  const realRoot = fs.realpathSync.native(root);
  for (const mod of modules) {
    let st = null;
    try { st = fs.statSync(path.join(root, mod)); } catch { st = null; }
    if (!canonical(mod) || !st?.isDirectory() || !within(realRoot, fs.realpathSync.native(path.join(root, mod)))) {
      fail('--module must name an existing repo-relative directory');
    }
  }
  const since = flag(args, '--since') ?? minusYear(date);
  if (!realDate(since)) fail('--since must be a real date YYYY-MM-DD');
  const int = (name, def, min) => {
    const v = flag(args, name);
    if (v === undefined) return def;
    if (!/^[0-9]+$/.test(v) || Number(v) < min) fail(`${name} must be an integer ≥ ${min}`);
    return Number(v);
  };
  return {
    area: topic, components, modules: [...new Set(modules)], since, cap: int('--cap', 100, 1),
    follow_cap: int('--follow-cap', 20, 0), partition: flag(args, '--partition') ?? null, date,
  };
}

/** The proposal of `opts` (the select options), or a refusal. */
function selection(root, opts) {
  const { agreed, part, unavailable } = agreedIndex(root, opts.partition);
  const slot = pageSlot(root, opts.area, readCoverage(root).cov.topics[opts.area]);
  if (slot) fail(slot);
  const all = allRows(part, agreed.projects);
  const live = all.filter((r) => !r.gone);
  const want = new Set(opts.components);
  const areaAll = all.filter((r) => (r.components ?? []).some((c) => want.has(c)));
  const area = areaAll.filter((r) => !r.gone);
  const clusters = new Map();
  for (const r of area) {
    if (!/bug|defect/i.test(r.type ?? '')) continue;
    for (const c of r.components ?? []) {
      const k = `${c}\0${(r.created ?? '').slice(0, 7)}`;
      clusters.set(k, (clusters.get(k) ?? 0) + 1);
    }
  }
  const counts = area.map((r) => r.comments ?? 0).sort((a, b) => a - b);
  const p90 = counts.length ? counts[Math.max(0, Math.ceil(0.9 * counts.length) - 1)] : 0;
  const ctx = { since: opts.since, clusters, discussed: Math.max(10, p90) };
  const scored = area.map((r) => ({ r, preds: predicatesOf(r, ctx) }));
  const updated = (x) => x.r.updated ?? '';
  const byUpdated = (a, b) => (updated(a) < updated(b) ? 1 : updated(a) > updated(b) ? -1 : keyCmp(a.r.key, b.r.key));
  const aged = scored.filter((x) => x.preds.some((p) => AGE_FREE.includes(p)))
    .sort((a, b) => b.preds.length - a.preds.length || byUpdated(a, b));
  const recent = scored.filter((x) => x.preds.length && !x.preds.some((p) => AGE_FREE.includes(p))).sort(byUpdated);
  const none = scored.filter((x) => !x.preds.length).length;
  const ranked = [...aged, ...recent];
  const picked = ranked.slice(0, opts.cap);
  const excluded = {};
  if (areaAll.length - area.length) excluded.gone = areaAll.length - area.length;
  if (none) excluded[`no predicate — older than ${opts.since}`] = none;
  if (ranked.length > picked.length) excluded['over cap'] = ranked.length - picked.length;
  const unclaimed = [...new Set(live.flatMap((r) => (r.components?.length ? r.components : ['(none)'])))]
    .filter((c) => !want.has(c)).sort();
  const tokens = picked.reduce((s, x) => s + 1500 + 300 * (x.r.comments ?? 0), 0);
  return {
    schema: 1, topic: opts.area, options: opts,
    read: picked.map((x) => ({ key: x.r.key, predicates: x.preds })),
    excluded, unread: area.length - picked.length, components_without_area: unclaimed,
    predicates: PREDICATES, predicates_unavailable: [REOPENED], unavailable,
    allowlist: { jira_projects: agreed.projects, confluence_spaces: [...agreed.spaces].sort() },
    follow_cap: opts.follow_cap, modules: opts.modules, partition: part.fp,
    estimate: { items: picked.length, agents: Math.ceil(picked.length / 10) + 1, tokens, heuristic: TOKEN_RULE },
  };
}

function select(args) {
  const root = repoRoot();
  if (args.includes('--list-components')) {
    dateArg(args);
    const { agreed, part } = agreedIndex(root, flag(args, '--partition') ?? null);
    const by = new Map();
    for (const r of allRows(part, agreed.projects)) {
      if (r.gone) continue;
      for (const c of r.components?.length ? r.components : ['(none)']) by.set(c, (by.get(c) ?? 0) + 1);
    }
    const list = [...by].sort((a, b) => b[1] - a[1] || (a[0] < b[0] ? -1 : 1)).map(([component, rows]) => ({ component, rows }));
    writeOutside(root, flag(args, '--out'), `${JSON.stringify(list, null, 2)}\n`);
    console.log(`components=${list.length}`);
    return 0;
  }
  const opts = parseSelectOptions(args, root);
  const outFile = flag(args, '--out');
  if (!outFile) fail('--out <file> is required');
  const prop = selection(root, opts);
  writeOutside(root, outFile, `${JSON.stringify(prop, null, 2)}\n`);
  const lines = [`read=${prop.read.length}`];
  for (const [k, v] of Object.entries(prop.excluded)) lines.push(`excluded ${k}=${v}`);
  lines.push(`unread=${prop.unread}`, `components without area=${prop.components_without_area.length}`,
    `predicates unavailable=${prop.predicates_unavailable.length}`, `index gaps=${prop.unavailable.length}`,
    `estimate items=${prop.estimate.items} agents=${prop.estimate.agents} tokens=${prop.estimate.tokens} (heuristic)`);
  console.log(lines.join('\n'));
  return 0;
}

// ---- approve --------------------------------------------------------------------------------------
export function confSiteFp(agreed) {
  const url = agreed.env.CONFLUENCE_URL;
  if (!url) return null;
  try { return siteFingerprint('confluence', url); } catch { return null; }
}

function approve(args) {
  const root = repoRoot();
  const need = (name) => { const v = flag(args, name); if (typeof v !== 'string' || !v.trim()) fail(`${name} <…> is required`); return v.trim(); };
  const file = need('--selection');
  const by = need('--approved-by');
  const client = need('--client');
  const on = need('--on');
  if (!realDate(on)) fail('--on must be a real date YYYY-MM-DD');
  let prop;
  try { prop = JSON.parse(fs.readFileSync(path.resolve(file), 'utf8')); } catch { fail('--selection is not a readable proposal'); }
  if (!prop || !Array.isArray(prop.read) || !prop.options || typeof prop.options !== 'object') fail('--selection is not a proposal of select');
  if (!prop.read.length) fail('nothing to approve — the proposal reads no key');
  const release = lock(root, WIKI_LOCK, 'history-distil write');
  try {
    const { text, cov } = readCoverage(root);
    const topic = prop.options.area;
    if (Object.hasOwn(cov.topics, topic)) fail('topic already recorded — choose another name or --resume it');
    const fresh = selection(root, { ...prop.options, partition: prop.partition ?? prop.options.partition });
    const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);
    if (!same(fresh.read.map((x) => x.key), prop.read.map((x) => x.key)) || !same(fresh.modules, prop.modules)
      || !same(fresh.allowlist, prop.allowlist) || fresh.follow_cap !== prop.follow_cap) {
      fail('proposal does not match a fresh selection');
    }
    const { agreed } = agreedIndex(root, fresh.partition);
    cov.topics[topic] = {
      status: 'selected', approved_by: by, client, approved_on: on,
      area: { components: fresh.options.components, modules: fresh.modules }, since: fresh.options.since,
      cap: fresh.options.cap, follow_cap: fresh.follow_cap, allowlist: fresh.allowlist,
      read: fresh.read, read_sha256: readSha({ keys: fresh.read.map((x) => x.key), modules: fresh.modules, allowlist: fresh.allowlist, follow_cap: fresh.follow_cap }),
      excluded: fresh.excluded, unread: fresh.unread, components_without_area: fresh.components_without_area,
      predicates: PREDICATES, predicates_unavailable: fresh.predicates_unavailable, unavailable: fresh.unavailable,
      estimate: fresh.estimate, site_fp: siteFingerprint('jira', agreed.env.JIRA_URL),
      conf_site_fp: fresh.allowlist.confluence_spaces.length ? confSiteFp(agreed) : null, partition: fresh.partition,
    };
    commitFile(safeTarget(root, COVERAGE), text, coverageText(cov));
    console.log(`approved topic=${topic} read=${fresh.read.length}`);
  } finally { release(); }
  return 0;
}

// ---- args -----------------------------------------------------------------------------------------
function topicEntry(cov, topic) {
  if (!TOPIC_RE.test(topic ?? '')) fail('--topic <name> is required');
  const t = cov.topics[topic];
  if (!t || typeof t !== 'object') fail(`topic not recorded — run /setup:distil-history ${topic}`);
  return t;
}

function workflowArgs(args) {
  const root = repoRoot();
  const topic = flag(args, '--topic');
  const date = dateArg(args);
  const t = topicEntry(readCoverage(root).cov, topic);
  if (t.page?.pending_op === 'invalidate') fail(PENDING_INVALIDATE);
  const { rec, agreed } = agreedSite(root);
  if (siteFingerprint('jira', agreed.env.JIRA_URL) !== t.site_fp) fail('site changed since approval — approve the topic again under this site');
  const projects = new Set(rec.access.jira_projects);
  const keyProject = (k) => KEY_RE.exec(k)?.[1];
  if (!t.read.every((x) => projects.has(keyProject(x.key))) || !t.allowlist.jira_projects.every((p) => projects.has(p))) {
    fail('approved keys outside the current agreement — approve the topic again');
  }
  const spaces = new Set(rec.access.confluence_spaces);
  if (t.allowlist.confluence_spaces.length) {
    const fp = confSiteFp(agreed);
    if (!t.allowlist.confluence_spaces.every((s) => spaces.has(s)) || !fp || fp !== t.conf_site_fp || !rec.access.sites.includes(fp)) {
      fail('approved space outside the current agreement — approve the topic again');
    }
  }
  const part = findPartitions(root).find((p) => p.name === 'JIRA_URL' && p.fp === t.partition && p.host === agreed.host && p.manifest);
  if (!part) fail('site changed since approval — the approved index partition is gone');
  if (entrySha(t) !== t.read_sha256) fail('approved read set changed — restore the coverage record from git');
  const slot = pageSlot(root, topic, t);
  if (slot) fail(slot);
  const disc = readIf(root, 'docs/discovery.md') ?? '';
  const payload = {
    topic, keys: t.read.map((x) => x.key), allowlist: t.allowlist, followCap: t.follow_cap, modules: t.area.modules,
    today: date, prdPath: 'docs/PRD.md', openQuestions: questionEntries(disc).map((e) => e.text),
    deciding: DECIDING.filter((rel) => readIf(root, rel) !== null),
  };
  writeOutside(root, flag(args, '--out'), `${JSON.stringify(payload, null, 2)}\n`);
  console.log(`args topic=${topic} keys=${payload.keys.length} follow_cap=${payload.followCap}`);
  return 0;
}

// ---- render ---------------------------------------------------------------------------------------
const RUNTIME_READER = /at runtime|context injection|product LLM|Scenario [BC]|^\s*\{?\s*both\b/im;
const WIKI_REFUSAL = 'history pages need a developer-only wiki (Scenario A)';
const KIND_HEADINGS = { decision: 'Decisions', rule: 'Rules', term: 'Terms', integration: 'Integrations', defect: 'Defects' };
const CLASS_RANK = { 'prd-conflict': 0, conflict: 1, gap: 2 };
/** A question candidate's key: its class, sorted claim ids and (a PRD conflict) the quote. */
const candId = (cls, claims, quote) => `${cls}|${[...claims].sort().join(',')}|${cls === 'prd-conflict' ? quote : ''}`;
/** The history ref of candidate `id` in `topic` — the ledger line's `ref hq-…`. */
const questionRef = (topic, id) => `hq-${sha256(`${topic}|${id}`).slice(0, 12)}`;

/** The `## Who reads this wiki` section of SCHEMA.md names a runtime reader (Scenario B or C). */
function productWiki(schema) {
  const lines = schema.split('\n');
  const at = lines.findIndex((l) => l.trim() === '## Who reads this wiki');
  if (at < 0) return false;
  const end = lines.findIndex((l, i) => i > at && l.startsWith('## '));
  return RUNTIME_READER.test(lines.slice(at + 1, end < 0 ? undefined : end).join('\n'));
}

/** null when the wiki takes history pages (developer-only, Scenario A); else the refusal [#465 D9]. */
function wikiRefusal(root) {
  const schema = readIf(root, '.agents/wiki/SCHEMA.md');
  if (schema === null || readIf(root, '.agents/wiki/index.md') === null) return 'no wiki — run /setup:createwikillm (Scenario A) first';
  return productWiki(schema) ? WIKI_REFUSAL : null;
}

const PENDING_INVALIDATE = 'interrupted invalidate — rerun /setup:distil-history --refresh';
const PENDING_ANSWER = 'interrupted answer — run node .claude/lib/history-distil.mjs answer --resume';

const oneLine = (s) => String(s).replace(/[\u0000-\u001f\u007f]+/g, ' ').replace(/\s+/g, ' ').trim();
/** An issue-derived span for a ledger line: one physical line, no `"` and no `→`, wrapped in quotes. */
const ledgerSpan = (s) => `"${oneLine(s).replace(/"/g, "'").replace(/→/g, '->')}"`;
const str = (v) => typeof v === 'string' && v.trim().length > 0;
// An optional field the synthesizer filled: a blank string counts as absent.
const filled = (v) => v !== undefined && v !== null && !(typeof v === 'string' && !v.trim());
const version = (v) => typeof v === 'string' && VERSION_RE.test(v);
const secret = (v) => typeof v === 'string' && redactText(v).hit;
const tally = (refused) => {
  const counts = {};
  for (const x of refused) counts[x.reason] = (counts[x.reason] ?? 0) + 1;
  return counts;
};

/** null when `c` is a plain file at a full commit sha under a module root; else the reason code. */
function codeCheck(root, c, modules, cache) {
  if (!c || typeof c !== 'object' || !canonical(c.path)) return 'outside the module roots';
  if (typeof c.sha !== 'string' || !/^[0-9a-f]{40}$/.test(c.sha)) return 'code path not at sha';
  const k = `${c.sha}\0${c.path}`;
  if (!cache.has(k)) {
    let ok = git(root, ['cat-file', '-t', c.sha])?.trim() === 'commit';
    if (ok) {
      const outp = git(root, ['ls-tree', '-z', '--full-tree', c.sha, '--', c.path]);
      const entries = (outp ?? '').split('\0').filter(Boolean);
      const m = entries.length === 1 ? /^(\d{6}) (\w+) [0-9a-f]+\t(.*)$/s.exec(entries[0]) : null;
      ok = !!m && m[2] === 'blob' && (m[1] === '100644' || m[1] === '100755') && m[3] === c.path;
    }
    cache.set(k, ok);
  }
  if (!cache.get(k)) return 'code path not at sha';
  return modules.some((m) => c.path.startsWith(`${m}/`)) ? null : 'outside the module roots';
}

/** The deciding records' fingerprint: PRD, discovery and decisions bytes in that order (absent = empty). */
function decidingSha(root) {
  const h = crypto.createHash('sha256');
  for (const rel of DECIDING) h.update(readIf(root, rel) ?? '').update('\0');
  return h.digest('hex');
}

/** Whether `ref` names a settled record (tracker-history.md → Distillation → Questions). */
function settles(root, ref, inv, entries) {
  if (typeof ref !== 'string') return false;
  const closedQ = (id) => {
    const e = entries.find((x) => x.id === id);
    return !!e && isClosed(e.text);
  };
  const activeId = (id, source) => {
    const def = inv?.ids.get(id);
    return !!def && def.state === 'active' && (!source || def.source === source)
      && !inv.problems.some((p) => p.startsWith(`${id}:`));
  };
  if (/^Q-\d+$/.test(ref)) return closedQ(ref);
  if (/^[A-Z]+-\d+$/.test(ref)) return activeId(ref);
  const m = /^(docs\/PRD\.md|docs\/discovery\.md|\.agents\/memory\/decisions\.md):([1-9][0-9]*)$/.exec(ref);
  if (!m) return false;
  const lines = (readIf(root, m[1]) ?? '').split('\n');
  const n = Number(m[2]);
  const line = lines[n - 1];
  if (line === undefined) return false;
  if (m[1] === '.agents/memory/decisions.md') {
    if (!/^\*\*Chosen(\*\*:|:\*\*)/.test(line)) return false;
    for (let i = n - 2; i >= 0; i -= 1) {
      if (lines[i].startsWith('## ')) return /^## \[\d{4}-\d{2}-\d{2}\] /.test(lines[i]) && !/\(withdrawn\)|superseded/i.test(lines[i]);
    }
    return false;
  }
  if (m[1] === 'docs/discovery.md') {
    const e = entries.find((x) => x.line === n);
    return e ? closedQ(e.id) : false;
  }
  const id = /^\s*[-*]\s+\*\*([A-Z]+-\d+)\*\*/.exec(line)?.[1] ?? /^###\s+(D-\d+)\s+[—-]/.exec(line)?.[1]
    ?? /^\|\s*\**([A-Z]+-\d+)\**\s*\|/.exec(line)?.[1];
  return !!id && activeId(id, 'prd');
}

/** The lines of `## 4. Scope` → `**In scope (slice 1)**`, up to the next bold line or heading. */
function sliceOne(prd) {
  const lines = prd.split('\n');
  const scope = lines.findIndex((l) => /^## 4\. Scope\b/.test(l));
  if (scope < 0) return [];
  const at = lines.findIndex((l, i) => i > scope && l.trim() === '**In scope (slice 1)**');
  if (at < 0) return [];
  const out = [];
  for (let i = at + 1; i < lines.length && !/^(#|\*\*)/.test(lines[i]); i += 1) out.push(lines[i]);
  return out;
}

function renderPage(topic, t, survivors, extra, date) {
  const cited = new Map();
  for (const c of survivors) for (const x of c.citations) cited.set(x.key, x.version);
  const sources = [...cited].map(([k, v]) => (CONF_RE.test(k) ? `${k}@${v}` : `jira:${k}@${v}`)).sort();
  const byKind = KINDS.map((k) => [k, survivors.filter((c) => c.kind === k).length]).filter(([, n]) => n);
  const title = `History: ${topic}`;
  const summary = `${survivors.length} claims from ${cited.size} issue records (inferred) — ${byKind.map(([k, n]) => `${k} ${n}`).join(', ')}`;
  const L = ['---', `title: ${JSON.stringify(title)}`, `keywords: ${JSON.stringify(extra.keywords)}`, `sources: ${JSON.stringify(sources)}`,
    `updated: ${date}`, 'generator: history-distil', 'status: inferred', '---', '', `# ${title}`, '', `**Summary**: ${summary}`,
    `**Sources**: ${cited.size} issue records, cited per claim as KEY@version (date); the material stays outside the repository`,
    `**Last updated**: ${date}`, '', '---', '',
    'Every claim below is `inferred` from the tracker history until the client answers it — never a confirmed fact.', ''];
  for (const kind of KINDS) {
    const cs = survivors.filter((c) => c.kind === kind);
    if (!cs.length) continue;
    L.push(`## ${KIND_HEADINGS[kind]}`, '');
    for (const c of cs) {
      const parts = [`- **${c.id}** · ${c.kind} · ${c.state} · inferred — ${oneLine(c.statement)}`];
      if (kind === 'decision') parts.push(`reason: ${oneLine(c.reason)}`);
      if (kind === 'integration') parts.push(`contract: ${oneLine(c.contract)}`, `owner: ${oneLine(c.owner)}`);
      if (c.state === 'superseded') parts.push(`superseded by ${c.superseded_by}`);
      parts.push(`cites ${c.citations.map((x) => `${x.key}@${x.version} (${x.date})${str(x.quote) ? ` "${oneLine(x.quote).replace(/"/g, "'")}"` : ''}`).join('; ')}`);
      parts.push(`code ${c.code.map((x) => `${x.path}@${x.sha}`).join(', ')}`);
      L.push(parts.join(' · '));
    }
    L.push('');
  }
  // The client's answers outlive a re-distil byte for byte; the fresh claims stay `inferred` [F1].
  if (extra.answers.length) {
    L.push('## Client answers', '');
    for (const a of extra.answers) L.push(answerLine(a));
    L.push('');
  }
  if (extra.handoffs.length) {
    L.push('## Handoffs — technical', '');
    for (const h of extra.handoffs) L.push(`- ${h.claims.join(', ')} — ${h.note} — ${h.basis}`);
    L.push('');
  }
  L.push('## Selection', '');
  L.push(`- Approved by ${t.approved_by} and ${t.client} on ${t.approved_on}; area ${t.area.components.join(', ')}; modules ${t.area.modules.join(', ')}; since ${t.since}`);
  L.push(`- Predicates: ${Object.entries(PREDICATES).map(([k, v]) => `${k} (${v})`).join('; ')}`);
  L.push(`- Read set ${t.read.length} keys; excluded: ${Object.entries(t.excluded).map(([k, v]) => `${k} ${v}`).join(', ') || 'none'}; unread ${t.unread}`);
  L.push(`- Unavailable predicates: ${t.predicates_unavailable.join('; ')}`);
  L.push(`- Reads: read ${extra.reads.read}, failed ${extra.reads.failed}, no result ${extra.reads.no_result}, comments possibly truncated ${extra.reads.comments_truncated}, comments unknown ${extra.reads.comments_unknown}`);
  L.push(`- Follow cap ${t.follow_cap}; allowlist ${[...t.allowlist.jira_projects, ...t.allowlist.confluence_spaces].join(', ')}`);
  return { text: `${L.join('\n')}\n`, title, claims: survivors.length };
}

/** The index of the first `## ` line after `at`, else the line count. */
function sectionEnd(lines, at) {
  const end = lines.findIndex((l, i) => i > at && l.startsWith('## '));
  return end < 0 ? lines.length : end;
}

/** The last non-blank line index in `(from, end)`; `from` when the span is blank. */
function lastFilled(lines, from, end) {
  let last = from;
  for (let i = from + 1; i < end; i += 1) if (lines[i].trim()) last = i;
  return last;
}

function upsertIndex(index, slug, line) {
  const lines = index.replace(/\n$/, '').split('\n');
  const link = `](concepts/${slug}.md)`;
  const at = lines.findIndex((l) => l.trim() === '## Concepts');
  if (at < 0) { lines.push('', '## Concepts', line); return `${lines.join('\n')}\n`; }
  const end = sectionEnd(lines, at);
  const hit = lines.findIndex((l, i) => i > at && i < end && l.includes(link));
  if (hit >= 0) lines[hit] = line;
  else lines.splice(lastFilled(lines, at, end) + 1, 0, line);
  return `${lines.join('\n')}\n`;
}

function insertLog(log, entry) {
  const lines = log.replace(/\n$/, '').split('\n');
  const at = lines.indexOf('---');
  if (at < 0) return `${lines.join('\n')}\n\n${entry}\n`;
  lines.splice(at + 1, 0, '', entry);
  return `${lines.join('\n')}\n`;
}

function render(args) {
  const root = repoRoot();
  const topic = flag(args, '--topic');
  const resultFile = flag(args, '--result');
  const date = dateArg(args);
  if (!resultFile) fail('--result <file> is required');
  const release = lock(root, WIKI_LOCK, 'history-distil write');
  try {
    const { text: covText, cov } = readCoverage(root);
    const t = topicEntry(cov, topic);
    // A render over a pending invalidate would replace its pending hash while the page sits at it.
    if (t.page?.pending_op === 'invalidate') fail(PENDING_INVALIDATE);
    if (t.page?.pending_op === 'answer') fail(PENDING_ANSWER);
    const w = wikiRefusal(root);
    if (w) fail(w);
    let res;
    try { res = JSON.parse(fs.readFileSync(path.resolve(resultFile), 'utf8')); } catch { res = null; }
    if (!res || typeof res !== 'object' || Array.isArray(res)) fail('--result is not a Workflow result object');
    if (entrySha(t) !== t.read_sha256) fail('approved read set changed — restore the coverage record from git');
    const slot = pageSlot(root, topic, t);
    if (slot) fail(slot);
    const prd = readIf(root, 'docs/PRD.md') ?? '';
    const disc = readIf(root, 'docs/discovery.md') ?? '';
    const entries = questionEntries(disc);
    const refused = [];
    const refuse = (id, reason) => refused.push({ id, reason });
    let gen = 0;
    const idOf = (v) => (typeof v === 'string' && ID_RE.test(v) && !secret(v) ? v : `x${++gen}`);
    const list = (v) => (Array.isArray(v) ? v : []);

    // Reads: one result per approved key; a missing or failed key is never read.
    const approved = t.read.map((x) => x.key);
    const approvedSet = new Set(approved);
    const given = new Map();
    for (const r of list(res.reads)) if (r && typeof r.key === 'string' && approvedSet.has(r.key) && !given.has(r.key)) given.set(r.key, r);
    const live = new Map();
    const reads = { read: 0, failed: 0, no_result: 0, comments_truncated: 0, comments_unknown: 0, keys: [] };
    for (const key of approved) {
      const r = given.get(key);
      const cstat = ['complete', 'possibly-truncated', 'unknown'].includes(r?.comments?.status) ? r.comments.status : 'unknown';
      if (!r) { reads.no_result += 1; reads.keys.push({ key, status: 'unread — no reader result' }); continue; }
      if (r.status !== 'read' || !version(r.version) || secret(r.version)) {
        reads.failed += 1; reads.keys.push({ key, status: 'failed' }); continue;
      }
      reads.read += 1;
      if (cstat === 'possibly-truncated') reads.comments_truncated += 1;
      if (cstat === 'unknown') reads.comments_unknown += 1;
      live.set(key, r.version);
      reads.keys.push({ key, status: 'read', version: r.version, comments: cstat });
    }

    // Followed entries, in order: from an approved key, inside the allowlist, within the cap.
    const followedOk = new Map();
    const followedBad = new Map();
    let nFollowed = 0;
    list(res.followed).forEach((x, i) => {
      const id = `f${i + 1}`;
      if (!x || typeof x.key !== 'string' || (!KEY_RE.test(x.key) && !CONF_RE.test(x.key))) { refuse(id, 'citation incomplete'); return; }
      let reason = null;
      if (!approvedSet.has(x.from)) reason = 'followed from unapproved key';
      else if (CONF_RE.test(x.key) && !t.allowlist.confluence_spaces.includes(CONF_RE.exec(x.key)[1])) reason = 'source unsupported';
      else if (KEY_RE.test(x.key) && !t.allowlist.jira_projects.includes(KEY_RE.exec(x.key)[1])) reason = 'outside the allowlist';
      else if (nFollowed >= t.follow_cap) reason = 'follow cap exceeded';
      if (reason) { refuse(id, reason); if (!followedBad.has(x.key)) followedBad.set(x.key, reason); return; }
      nFollowed += 1;
      if (x.status === 'read' && version(x.version) && !secret(x.version)) followedOk.set(x.key, x.version);
    });

    // Claims, against the Claim contract table in its order (first failing code wins).
    const modules = t.area.modules.filter(canonical);
    const gitCache = new Map();
    const raw = list(res.claims).map((c) => ({ c, id: idOf(c?.id) }));
    const ids = new Set(raw.map((x) => x.id));
    const check = (c) => {
      if (!c || typeof c !== 'object' || !KINDS.includes(c.kind) || !str(c.statement)) return 'unknown kind';
      if (!STATES.includes(c.state)) return 'state not allowed';
      const cites = list(c.citations);
      if (!cites.length) return 'uncited';
      if (!cites.every((x) => x && str(x.key) && version(x.version) && realDate(x.date) && (x.quote == null || typeof x.quote === 'string'))) return 'citation incomplete';
      for (const x of cites) {
        const conf = CONF_RE.exec(x.key);
        if (conf && !t.allowlist.confluence_spaces.includes(conf[1])) return 'source unsupported';
        const v = live.get(x.key) ?? followedOk.get(x.key);
        if (v === undefined) {
          const bad = followedBad.get(x.key);
          return bad && bad !== 'followed from unapproved key' ? bad : 'citation outside the selection';
        }
        if (v !== x.version) return 'version mismatch';
      }
      const codes = list(c.code);
      if (!codes.length) return 'no code anchor';
      for (const x of codes) { const bad = codeCheck(root, x, modules, gitCache); if (bad) return bad; }
      if (c.kind === 'decision' && !str(c.reason)) return 'decision without reason';
      if (c.kind === 'integration' && !(str(c.contract) && str(c.owner))) return 'integration incomplete';
      if (c.kind === 'defect' && new Set(cites.map((x) => x.key)).size < 2) return 'defect not recurring';
      if (c.state === 'superseded' && !(typeof c.superseded_by === 'string' && c.superseded_by !== c.id && ids.has(c.superseded_by))) return 'superseded without successor';
      const texts = [c.statement, c.reason, c.contract, c.owner, c.superseded_by, ...cites.flatMap((x) => [x.key, x.version, x.date, x.quote]),
        ...codes.map((x) => x.path)];
      if (texts.some(secret)) return 'secret pattern';
      if (cites.some((x) => typeof x.quote === 'string' && x.quote.length > 200)) return 'quote too long';
      return null;
    };
    const alive = new Map();
    const seen = new Set();
    for (const { c, id } of raw) {
      // A bad or repeated supplied id refuses the item; no closed code names the id itself, so a clean
      // claim with a bad id falls back to `secret pattern` (redaction hit) or `unknown kind`.
      const badId = !(typeof c?.id === 'string' && c.id === id) || seen.has(id);
      seen.add(id);
      const bad = check(c) ?? (badId ? (secret(c?.id) ? 'secret pattern' : 'unknown kind') : null);
      if (bad) refuse(id, bad); else alive.set(id, { ...c, id });
    }
    // A superseded claim needs a surviving successor; dropping one can orphan its own predecessor.
    let orphan;
    while ((orphan = [...alive.values()].find((c) => c.state === 'superseded' && !alive.has(c.superseded_by)))) {
      alive.delete(orphan.id);
      refuse(orphan.id, 'superseded without successor');
    }
    const survivors = [...alive.values()];

    if (!survivors.length) {
      // A stale topic keeps its marked page; the record says the re-distil left nothing.
      if (t.status === 'stale') {
        cov.topics[topic] = { ...t, invalidated: { ...t.invalidated, redistil: { on: date, outcome: 'nothing survived' } } };
        commitFile(safeTarget(root, COVERAGE), covText, coverageText(cov));
      }
      process.stdout.write(`${JSON.stringify({ topic, page: null, claims: 0, refused: tally(refused), questions: 0, held: 0, handoffs: 0, notWritten: 'nothing survived' })}\n`);
      return 0;
    }

    // Conflicts: two surviving claims, or one surviving claim and a PRD quote found verbatim.
    const conflicts = [];
    list(res.conflicts).forEach((k, i) => {
      const id = k?.id === undefined ? `k${i + 1}` : idOf(k.id);
      if (k?.id !== undefined && k.id !== id) { refuse(id, secret(k.id) ? 'secret pattern' : 'conflict claim refused'); return; }
      const cl = list(k?.claims);
      if (str(k?.prd_quote)) {
        if (secret(k.prd_quote)) { refuse(id, 'secret pattern'); return; }
        if (cl.length !== 1 || !alive.has(cl[0])) { refuse(id, 'conflict claim refused'); return; }
        if (!prd.includes(k.prd_quote)) { refuse(id, 'PRD quote not found'); return; }
        conflicts.push({ class: 'prd-conflict', claims: [cl[0]], prd_quote: k.prd_quote });
      } else {
        if (cl.length !== 2 || cl[0] === cl[1] || !cl.every((x) => alive.has(x))) { refuse(id, 'conflict claim refused'); return; }
        conflicts.push({ class: 'conflict', claims: [...cl].sort() });
      }
    });

    // Candidates, keyed by class, claim ids and (a PRD conflict) the quote.
    const cands = new Map();
    const addCand = (cls, claims, extra) => {
      const k = candId(cls, claims, extra.prd_quote);
      if (!cands.has(k)) cands.set(k, { cid: k, class: cls, claims: [...claims].sort(), ...extra, quals: [] });
    };
    for (const c of survivors) {
      if (c.kind === 'decision' && c.reason === 'reason missing') addCand('gap', [c.id], { missing: 'reason missing' });
      if (c.kind === 'integration' && c.owner === 'unknown') addCand('gap', [c.id], { missing: 'owner unknown' });
    }
    for (const k of conflicts) addCand(k.class, k.claims, k.class === 'prd-conflict' ? { prd_quote: k.prd_quote } : {});
    list(res.questions).forEach((q, i) => {
      const id = q?.id === undefined ? `q${i + 1}` : idOf(q.id);
      if (!q || typeof q !== 'object') { refuse(id, 'question without candidate'); return; }
      if (q.id !== undefined && q.id !== id) { refuse(id, secret(q.id) ? 'secret pattern' : 'question without candidate'); return; }
      if ([q.subject, q.settled_by, q.same_as, q.blocks_reason, q.prd_quote].some(secret)) { refuse(id, 'secret pattern'); return; }
      const cand = cands.get(candId(q.class, list(q.for), q.prd_quote));
      if (!cand || !list(q.for).length) { refuse(id, 'question without candidate'); return; }
      cand.quals.push({ ...q, qid: id });
    });

    const inv = (() => { try { return loadInventory(root); } catch { return null; } })();
    const open = openQuestions(disc);
    const slice = sliceOne(prd);
    const firstCite = (id) => alive.get(id).citations[0];
    const prevKeys = (ref) => (t.questions ?? []).find((p) => p?.ref === ref && Array.isArray(p.keys))?.keys;
    const questions = [];
    const handoffs = [];
    for (const cand of cands.values()) {
      const cl = cand.claims.map((id) => alive.get(id));
      const at = (c) => `(${firstCite(c.id).key}@${firstCite(c.id).version})`;
      let text; let basis;
      if (cand.class === 'prd-conflict') {
        text = ledgerSpan(`Which holds for ${topic}: the history (${oneLine(cl[0].statement)}) or the PRD (${oneLine(cand.prd_quote)})?`);
        basis = `history ${topic} ${date} — conflict — ${ledgerSpan(firstCite(cl[0].id).quote ?? cl[0].statement)} ${at(cl[0])} vs PRD ${ledgerSpan(cand.prd_quote)}`;
      } else if (cand.class === 'conflict') {
        text = ledgerSpan(`Which holds for ${topic}: ${oneLine(cl[0].statement)} or ${oneLine(cl[1].statement)}?`);
        basis = `history ${topic} ${date} — conflict — ${ledgerSpan(firstCite(cl[0].id).quote ?? cl[0].statement)} ${at(cl[0])} vs ${ledgerSpan(firstCite(cl[1].id).quote ?? cl[1].statement)} ${at(cl[1])}`;
      } else {
        text = ledgerSpan(cand.missing === 'owner unknown' ? `Who owns this ${topic} integration: ${oneLine(cl[0].statement)}?` : `Why was this ${topic} decision taken: ${oneLine(cl[0].statement)}?`);
        basis = `history ${topic} ${date} — gap — ${cand.missing} ${at(cl[0])}`;
      }
      const ref = questionRef(topic, cand.cid);
      const keys = [...new Set(cl.flatMap((c) => c.citations.map((x) => x.key)))].sort();
      const q = { ref, class: cand.class, claims: cand.claims, text, basis, blocks: 'no', routing: 'held', held: null, id: null, linked: null, settled_by: null, keys };
      // [D-Q]: a ref first bound to other keys names other evidence — never reuse its Q-n.
      const bound = t.question_keys?.[ref] ?? prevKeys(ref);
      if (Array.isArray(bound) && bound.join('\n') !== keys.join('\n')) q.held = 'question evidence changed';
      else if (cand.quals.length > 1) q.held = 'question qualification ambiguous';
      else if (!cand.quals.length || !['business', 'technical'].includes(cand.quals[0].subject)) q.held = 'question unqualified';
      else {
        const qual = cand.quals[0];
        if (filled(qual.settled_by)) {
          if (settles(root, qual.settled_by, inv, entries)) { q.routing = 'settled'; q.settled_by = qual.settled_by; } else {
            refuse(qual.qid, 'settled reference not found');
            q.held = 'settled reference not found';
          }
        } else if (qual.subject === 'technical') {
          q.routing = 'handoff';
          handoffs.push({ claims: cand.claims, note: 'handoff — technical', basis });
        } else if (typeof qual.same_as === 'string' && open.has(qual.same_as)) {
          q.routing = 'linked'; q.linked = qual.same_as;
        } else {
          q.routing = 'ledger';
          q.blocks = typeof qual.blocks_reason === 'string' && qual.blocks_reason.trim() && slice.some((l) => l.includes(qual.blocks_reason)) ? 'yes' : 'no';
        }
      }
      questions.push(q);
    }
    questions.sort((a, b) => CLASS_RANK[a.class] - CLASS_RANK[b.class] || b.keys.length - a.keys.length || (a.claims[0] < b.claims[0] ? -1 : a.claims[0] > b.claims[0] ? 1 : 0));
    const seenRef = new Set();
    const ranked = questions.filter((q) => (seenRef.has(q.ref) ? false : seenRef.add(q.ref))).map((q, i) => {
      const { held, ...rest } = q;
      return { rank: i + 1, ...rest, ...(held ? { held } : {}) };
    });

    // Keywords: only those a surviving claim (or the area) carries; at least five.
    const hay = [...survivors.map((c) => c.statement), topic, ...t.area.components].join('\n');
    const kws = [];
    list(res.keywords).forEach((k, i) => {
      const ok = typeof k === 'string' && k.trim() && !secret(k)
        && new RegExp(`(^|[^\\p{L}\\p{N}])${k.trim().replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}($|[^\\p{L}\\p{N}])`, 'iu').test(hay);
      if (!ok) { refuse(`w${i + 1}`, 'keyword without claim'); return; }
      if (!kws.some((x) => x.toLowerCase() === k.trim().toLowerCase())) kws.push(k.trim());
    });
    if (kws.length < 5) fail(`fewer than 5 keywords survive (${kws.length}) — nothing written`);

    const answers = Array.isArray(t.answers) ? t.answers : [];
    const page = renderPage(topic, t, survivors, { keywords: kws, handoffs, reads, answers }, date);
    const pageSha = sha256(page.text);
    const ledgerBound = ranked.filter((q) => q.routing === 'ledger').length;
    const tokens = Number.isInteger(res.tokens) && res.tokens >= 0 ? res.tokens : null;

    // 1. coverage with the pending page; 2. page, index, log; 3. coverage, final.
    const covAbs = safeTarget(root, COVERAGE);
    const pageAbs = safeTarget(root, pageRel(topic));
    const indexAbs = safeTarget(root, '.agents/wiki/index.md');
    const logAbs = safeTarget(root, '.agents/wiki/log.md');
    // The pending entry names the page now on disk: a second interruption never orphans the page an
    // earlier interrupted render installed.
    const onDisk = readIf(root, pageRel(topic));
    const diskSha = onDisk === null ? null : sha256(onDisk);
    cov.topics[topic] = { ...t, page: { path: `concepts/${topic}.md`, ...(diskSha ? { sha256: diskSha } : {}), pending_sha256: pageSha } };
    const pending = coverageText(cov);
    commitFile(covAbs, covText, pending);
    writeReplace(pageAbs, page.text);
    const index = readIf(root, '.agents/wiki/index.md');
    writeReplace(indexAbs, upsertIndex(index, topic, `- [${page.title}](concepts/${topic}.md) — history topic · ${page.claims} claims · inferred`));
    const log = readIf(root, '.agents/wiki/log.md') ?? '# Wiki Log\n\n---\n';
    writeReplace(logAbs, insertLog(log, `## [${date}] distil | ${topic} — ${page.claims} claims, ${refused.length} refused, ${ledgerBound} questions`));
    const { page: _old, invalidated: _inv, ...base } = t;
    const claims = survivors.map((c) => ({ id: c.id, kind: c.kind, cites: c.citations.map((x) => ({ key: x.key, version: x.version })) }));
    const newRefs = Object.fromEntries(ranked.filter((q) => !Object.hasOwn(t.question_keys ?? {}, q.ref))
      .map((q) => [q.ref, prevKeys(q.ref) ?? q.keys]));
    cov.topics[topic] = {
      ...base, status: 'distilled', page: { path: `concepts/${topic}.md`, sha256: pageSha },
      claims, claims_sha256: sha256(JSON.stringify(claims)), claims_page_sha256: pageSha,
      question_keys: { ...t.question_keys, ...newRefs }, reads, refused, handoffs,
      questions: ranked, deciding_sha256: decidingSha(root),
      measure: { items_read: reads.read, followed: nFollowed, claims: survivors.length, refused: refused.length, pages: 1,
        questions: ranked.length, tokens, client_minutes: t.measure?.client_minutes ?? null, confirmed: 0 },
      distilled_on: date,
    };
    commitFile(covAbs, pending, coverageText(cov));
    process.stdout.write(`${JSON.stringify({
      topic, page: `.agents/wiki/concepts/${topic}.md`, claims: survivors.length, refused: tally(refused),
      questions: ledgerBound, held: ranked.filter((q) => q.routing === 'held').length, handoffs: handoffs.length,
    })}\n`);
    return 0;
  } finally { release(); }
}

// ---- ledger ---------------------------------------------------------------------------------------
const PRD_13 = '## 13. Open questions';
const PRD_13_INTRO = 'Open `Q-n` only — text and closing state live in `docs/discovery.md`; a closed question leaves this\nindex.';

/** `text` with `add` lines after the last non-blank line of section `heading` (up to the next `## `). */
function appendToSection(text, heading, add, whenAbsent) {
  if (!add.length) return text;
  const lines = text.replace(/\n+$/, '').split('\n');
  const at = lines.indexOf(heading);
  if (at < 0) return `${[...lines, '', ...whenAbsent, ...add].join('\n')}\n`;
  const last = lastFilled(lines, at, sectionEnd(lines, at));
  if (last === at) add = ['', ...add];
  lines.splice(last + 1, 0, ...add);
  return `${lines.join('\n')}\n`;
}

function discoveryHeader(prd, date) {
  const name = /^# PRD — (.+)$/m.exec(prd)?.[1]?.trim() || 'Project';
  return [`# Discovery — ${name}`, '', `**Date:** ${date} · **Mode:** fault-lines · **Project type:** existing codebase extension`, '',
    'Other sections: not written yet — a full /discover run writes them.', '', '## Clarifications', '', '## Open questions', ''].join('\n');
}

function ledger(args) {
  const root = repoRoot();
  const topic = flag(args, '--topic');
  const date = dateArg(args);
  if (readIf(root, 'docs/PRD.md') === null) fail('no docs/PRD.md — run /discover first; the ledger mirrors into its section 13');
  const releaseWiki = lock(root, WIKI_LOCK, 'history-distil write');
  try {
    const releaseDiscover = lock(root, DISCOVER_LOCK, '/discover or history-distil ledger');
    try {
      const { text: covText, cov } = readCoverage(root);
      const t = topicEntry(cov, topic);
      if (t.page?.pending_op === 'invalidate') fail(PENDING_INVALIDATE);
      // A pending answer round still writes docs/discovery.md.
      if (t.page?.pending_op === 'answer' || cov.pending_answer !== undefined) fail(PENDING_ANSWER);
      if (t.status !== 'distilled') fail(`topic not distilled — run render for ${topic} first`);
      const discAbs = safeTarget(root, 'docs/discovery.md');
      const prdAbs = safeTarget(root, 'docs/PRD.md');
      const covAbs = safeTarget(root, COVERAGE);
      const prd = readIf(root, 'docs/PRD.md');
      const discBefore = readIf(root, 'docs/discovery.md');
      const disc = discBefore ?? '';
      const questions = (t.questions ?? []).filter((q) => q.routing === 'ledger');
      const entries = questionEntries(disc);
      // The entry's own ref, outside quotes: a parked answer may quote another entry's ref.
      const byRef = (ref) => entries.find((e) => historyEntry(e.text)?.ref === ref);
      const stale = decidingSha(root) !== t.deciding_sha256;
      if (stale && !questions.some((q) => q.id || byRef(q.ref))) {
        fail(`deciding records changed since render — rerun /setup:distil-history --resume ${topic}`);
      }
      const open = openQuestions(disc);
      const parked = parkedQuestions(disc);
      let next = nextQid(disc);
      const written = []; const reused = []; const discAdd = []; const prdAdd = [];
      const prdHas = (id) => prd.split('\n').some((l) => l.startsWith(`- \`${id}\` — `));
      for (const q of questions) {
        const found = byRef(q.ref);
        if (found) {
          q.id = found.id;
          reused.push(found.id);
          if (open.has(found.id) && !parked.has(found.id) && !prdHas(found.id)) {
            prdAdd.push(`- \`${found.id}\` — ${q.text} · owner product owner · blocks slice 1: ${q.blocks}`);
          }
          continue;
        }
        if (stale) continue;
        const id = `Q-${next}`;
        next += 1;
        q.id = id;
        written.push(id);
        discAdd.push(`- **${id}** — ${q.text} · basis: ${q.basis} · ref ${q.ref} · owner product owner · blocks slice 1: ${q.blocks}`);
        prdAdd.push(`- \`${id}\` — ${q.text} · owner product owner · blocks slice 1: ${q.blocks}`);
      }
      const linked = (t.questions ?? []).filter((q) => q.routing === 'linked').map((q) => q.linked);
      if (discAdd.length) {
        let base = discBefore;
        if (base === null) {
          base = discoveryHeader(prd, date);
          commitFile(discAbs, null, base);
        }
        commitFile(discAbs, base, appendToSection(base, '## Open questions', discAdd, ['## Open questions', '']));
      }
      if (prdAdd.length) commitFile(prdAbs, prd, appendToSection(prd, PRD_13, prdAdd, [PRD_13, '', PRD_13_INTRO, '']));
      const nextCov = coverageText(cov);
      if (nextCov !== covText) commitFile(covAbs, covText, nextCov);
      process.stdout.write(`${JSON.stringify({ topic, written, reused, linked })}\n`);
      return 0;
    } finally { releaseDiscover(); }
  } finally { releaseWiki(); }
}

// ---- claim refresh (#466) -------------------------------------------------------------------------
// The citation states, first match wins (tracker-history.md → Claim refresh).
export const CLAIM_STATES = ['unverifiable', 'withdrawn', 'absent', 'changed', 'behind', 'current'];
export const SWEEP_DAYS = 30;
// A claim takes the first of these among its citations; withdrawn and changed make it stale.
const CLAIM_RANK = ['withdrawn', 'changed', 'unverifiable', 'absent', 'behind', 'current'];
export const GAP_KINDS = ['run incomplete', 'not swept', 'unindexed after sweep', 'epic unresolved', 'source unsupported'];
const TOPIC_STATUS = ['selected', 'approved', 'distilled', 'stale'];
const HEX64 = /^[0-9a-f]{64}$/;
const SITE_CHANGED = 'unverifiable — site changed';
const MAP_UNREADABLE = 'claim map unreadable — re-render';
const NOTHING_SURVIVED = 'stale — nothing survived; the marked page stays';
const REFRESH_USAGE = 'usage: history-distil.mjs verify|invalidate [--topic <name>] [--date YYYY-MM-DD]';

/** Compares two versions as instants, or as strings when either does not parse: 1, -1 or 0. */
function cmpVersion(a, b) {
  const x = Date.parse(a);
  const y = Date.parse(b);
  if (!Number.isNaN(x) && !Number.isNaN(y)) return x > y ? 1 : x < y ? -1 : 0;
  return a > b ? 1 : a < b ? -1 : 0;
}

const citeKey = (k) => typeof k === 'string' && (KEY_RE.test(k) || CONF_RE.test(k)) && !secret(k);

/** The claim map of `t` holds only ids, kinds, keys and versions of the closed shapes. */
function validMap(t) {
  if (!Array.isArray(t.claims) || !t.claims.length) return false;
  const ids = new Set();
  for (const c of t.claims) {
    if (!c || typeof c !== 'object' || typeof c.id !== 'string' || !ID_RE.test(c.id) || secret(c.id) || ids.has(c.id)) return false;
    ids.add(c.id);
    if (!KINDS.includes(c.kind) || !Array.isArray(c.cites) || !c.cites.length) return false;
    for (const x of c.cites) {
      if (!x || typeof x !== 'object' || !citeKey(x.key)) return false;
      if (x.version !== null && !(version(x.version) && !secret(x.version))) return false;
    }
  }
  return true;
}

/** The stored invalidation of `t` (absent, or {on, claims: [{id, state, key}], redistil?}) is well formed. */
function validInvalidated(t) {
  const inv = t.invalidated;
  if (inv === undefined) return true;
  if (!inv || typeof inv !== 'object' || !realDate(inv.on) || !Array.isArray(inv.claims)) return false;
  if (inv.redistil !== undefined && !(realDate(inv.redistil?.on) && inv.redistil.outcome === 'nothing survived')) return false;
  const ids = new Set(t.claims.map((c) => c.id));
  return inv.claims.every((x) => x && typeof x === 'object' && ids.has(x.id) && ['changed', 'withdrawn'].includes(x.state) && citeKey(x.key));
}

/** The blocking note of a topic, or null when its claims can be classified. Reads no store. */
export function topicNote(root, topic, t, { projects, siteFp, recover }) {
  if (t.status !== 'distilled' && t.status !== 'stale') return 'not distilled';
  if (typeof t.partition !== 'string' || !/^[0-9a-f]{16}$/.test(t.partition) || siteFp !== t.site_fp) return SITE_CHANGED;
  const keyProject = (k) => (typeof k === 'string' ? KEY_RE.exec(k)?.[1] : undefined);
  const read = Array.isArray(t.read) ? t.read.map((x) => x?.key) : [];
  const cited = (Array.isArray(t.claims) ? t.claims : []).flatMap((c) => (Array.isArray(c?.cites) ? c.cites : []))
    .map((x) => x?.key).filter((k) => typeof k === 'string' && KEY_RE.test(k));
  const approved = Array.isArray(t.allowlist?.jira_projects) ? t.allowlist.jira_projects : [];
  if (![...read, ...cited].every((k) => projects.has(keyProject(k))) || !approved.every((p) => projects.has(p))) {
    return 'unverifiable — outside the current agreement';
  }
  if (t.claims === undefined) return 'claims not recorded — re-render';
  if (!validMap(t)) return MAP_UNREADABLE;
  const pg = t.page && typeof t.page === 'object' ? t.page : {};
  if (pg.pending_op === 'answer') return PENDING_ANSWER;
  const pendingInvalidate = pg.pending_op === 'invalidate';
  if (pendingInvalidate && !recover) return PENDING_INVALIDATE;
  if ((!pendingInvalidate && pg.pending_sha256 !== undefined) || t.claims_page_sha256 !== pg.sha256
    || !HEX64.test(String(pg.sha256)) || (pendingInvalidate && !HEX64.test(String(pg.pending_sha256)))) {
    return `interrupted write — rerun /setup:distil-history --resume ${topic}`;
  }
  const slot = pageSlot(root, topic, t);
  if (slot) return slot;
  if (t.claims_sha256 !== sha256(JSON.stringify(t.claims)) || !validInvalidated(t)) return MAP_UNREADABLE;
  if (readIf(root, pageRel(topic)) === null) return `page missing — rerun /setup:distil-history --resume ${topic}`;
  return null;
}

/** One partition's manifest and the rows of its cited scopes, read after the containment preflight. */
function readPartition(host, fp, scopes) {
  const pf = storePreflight(host, fp, fail);
  if (!pf.exists) return null;
  const mpath = path.join(pf.dir, 'manifest.json');
  const mtext = fs.readFileSync(mpath, 'utf8');
  let manifest;
  try { manifest = JSON.parse(mtext); } catch { manifest = null; }
  if (!manifest || typeof manifest !== 'object') manifest = null;
  const rows = new Map();
  for (const scope of scopes) {
    const P = scope.slice('jira/'.length);
    rows.set(scope, manifest?.scopes?.[scope] ? readRowsStrict(path.join(pf.dir, 'jira', `${P}.jsonl`)) : null);
  }
  // A sync replacing rows before it publishes its gaps: no consistent snapshot, nothing to trust.
  let moved;
  try { moved = fs.existsSync(path.join(path.dirname(pf.dir), '.lock')) || fs.readFileSync(mpath, 'utf8') !== mtext; } catch { moved = true; }
  if (moved) for (const scope of scopes) rows.set(scope, null);
  return { manifest, rows };
}

function citeState(x, part) {
  if (CONF_RE.test(x.key) || typeof x.version !== 'string') return 'unverifiable';
  const scope = `jira/${KEY_RE.exec(x.key)[1]}`;
  const rows = part?.rows.get(scope);
  if (!rows) return 'unverifiable';
  const row = rows.get(x.key);
  if (!row) return 'absent';
  if (row.gone) {
    const unindexed = (part.manifest.gaps ?? []).some((g) => g?.scope === scope && g.kind === 'unindexed after sweep');
    return unindexed ? 'unverifiable' : 'withdrawn';
  }
  if (typeof row.updated !== 'string' || !row.updated) return 'unverifiable';
  const c = cmpVersion(row.updated, x.version);
  return c > 0 ? 'changed' : c < 0 ? 'behind' : 'current';
}

const dayOf = (v) => (typeof v === 'string' && VERSION_RE.test(v) ? v.slice(0, 10) : null);
const daysBetween = (a, b) => (Date.parse(`${b}T00:00:00Z`) - Date.parse(`${a}T00:00:00Z`)) / 86400000;

/** The index line of one cited scope. */
function scopeLine(fp, scope, part, { distilledOn, cites, date }) {
  const sc = part?.manifest?.scopes?.[scope];
  const s = sc && typeof sc === 'object' ? sc : {};
  const gaps = new Set((part?.manifest?.gaps ?? []).filter((g) => g?.scope === scope && GAP_KINDS.includes(g.kind)).map((g) => g.kind));
  if (s.progress) gaps.add('run incomplete');
  if (typeof s.swept_at === 'string' && typeof s.last_run?.started === 'string' && s.last_run.started > s.swept_at) gaps.add('not swept');
  const swept = dayOf(s.swept_at);
  const sweepDue = !swept || gaps.has('not swept') || daysBetween(swept, date) > SWEEP_DAYS || distilledOn.some((d) => swept < d);
  return {
    partition: fp, scope, watermark: dayOf(s.watermark), swept, gaps: [...gaps].sort(), sweep_due: sweepDue,
    sync_due: cites.some((st) => st === 'behind'),
  };
}

/**
 * The reads shared by verify and invalidate — no lock, every refusal a `fail`: the coverage record, the
 * agreement, each topic's blocking note, then the private rows of the topics without one.
 */
function check(root, { topic, date, recover = false }) {
  const { text: covText, cov } = readCoverage(root);
  if (covText === null) fail('no coverage record — run /setup:distil-history first');
  const { rec, agreed } = agreedSite(root);
  let names;
  if (topic !== undefined) { topicEntry(cov, topic); names = [topic]; } else names = Object.keys(cov.topics).sort();
  const ctx = { projects: new Set(rec.access.jira_projects), siteFp: siteFingerprint('jira', agreed.env.JIRA_URL), recover };
  const topics = names.map((name, i) => {
    const t = cov.topics[name];
    const ok = TOPIC_RE.test(name) && t && typeof t === 'object' && !Array.isArray(t);
    const note = ok ? topicNote(root, name, t, ctx) : 'topic record unreadable';
    return { name, ordinal: i + 1, t: ok ? t : null, note, blocked: note !== null };
  });
  const live = topics.filter((x) => !x.blocked);
  const jiraScopes = (t) => [...new Set(t.claims.flatMap((c) => c.cites).filter((x) => KEY_RE.test(x.key)).map((x) => `jira/${KEY_RE.exec(x.key)[1]}`))];
  const parts = new Map();
  for (const fp of [...new Set(live.map((x) => x.t.partition))].sort()) {
    const scopes = [...new Set(live.filter((x) => x.t.partition === fp).flatMap((x) => jiraScopes(x.t)))].sort();
    parts.set(fp, { scopes, part: readPartition(agreed.host, fp, scopes) });
  }
  const scopeCites = new Map();
  for (const x of live) {
    const { part } = parts.get(x.t.partition);
    if (!part) { x.note = SITE_CHANGED; x.blocked = true; continue; }
    x.states = {};
    x.staleCites = [];
    for (const c of x.t.claims) {
      const states = c.cites.map((y) => citeState(y, part));
      c.cites.forEach((y, i) => {
        if (!KEY_RE.test(y.key)) return;
        const k = `${x.t.partition}\0jira/${KEY_RE.exec(y.key)[1]}`;
        if (!scopeCites.has(k)) scopeCites.set(k, { states: [], distilledOn: [] });
        scopeCites.get(k).states.push(states[i]);
        if (realDate(x.t.distilled_on)) scopeCites.get(k).distilledOn.push(x.t.distilled_on);
      });
      const state = CLAIM_RANK.find((s) => states.includes(s));
      x.states[c.id] = state;
      if (state === 'withdrawn' || state === 'changed') x.staleCites.push({ id: c.id, state, key: c.cites[states.indexOf(state)].key });
    }
  }
  const index = [];
  for (const [fp, { scopes, part }] of parts) {
    if (!part) continue;
    for (const scope of scopes) {
      const sc = scopeCites.get(`${fp}\0${scope}`);
      if (sc) index.push(scopeLine(fp, scope, part, { distilledOn: sc.distilledOn, cites: sc.states, date }));
    }
  }
  // `report` is the whole stdout projection of a topic; the issue keys and the entry stay beside it.
  return {
    covText, cov, index,
    topics: topics.map((x) => {
      const classified = !x.blocked;
      const states = classified ? x.states : {};
      const counts = Object.fromEntries(CLAIM_STATES.map((s) => [s, Object.values(states).filter((v) => v === s).length]));
      const note = classified ? (x.t.status === 'stale' && x.t.invalidated?.redistil ? NOTHING_SURVIVED : null) : x.note;
      return {
        report: {
          topic: TOPIC_RE.test(x.name) ? x.name : null, ordinal: x.ordinal,
          status: TOPIC_STATUS.includes(x.t?.status) ? x.t.status : 'unknown', note, claims: states, counts,
          stale: classified ? x.staleCites.map((s) => s.id) : [],
          invalidated: classified ? (x.t.invalidated?.claims ?? []).map((m) => m.id) : [],
        },
        blocked: x.blocked, staleCites: classified ? x.staleCites : [], name: x.name, entry: x.t,
      };
    }),
  };
}

/** Only `--topic <name>` and `--date <value>`, each at most once and with a value. */
function optionGrammar(args) {
  const seen = new Set();
  for (let i = 0; i < args.length; i += 2) {
    const a = args[i];
    if (!['--topic', '--date'].includes(a) || seen.has(a) || i + 1 >= args.length) fail(REFRESH_USAGE);
    if (a === '--topic' && !TOPIC_RE.test(args[i + 1])) fail(REFRESH_USAGE);
    seen.add(a);
  }
}

function verifyOp(args) {
  optionGrammar(args);
  const date = dateArg(args);
  const { index, topics } = check(repoRoot(), { topic: flag(args, '--topic'), date });
  process.stdout.write(`${JSON.stringify({ index, topics: topics.map((x) => x.report) })}\n`);
  return 0;
}

/**
 * The page with each mark's claim line flagged `invalidated (<state> <date>)`, `status: stale` in the
 * frontmatter and one `**Invalidated**:` line; null when a claim line is not exactly one positional match.
 */
function markPage(text, marks, topic, date) {
  const lines = text.split('\n');
  const fmEnd = lines.indexOf('---', 1);
  if (lines[0] !== '---' || fmEnd < 0) return null;
  // A client-confirmed claim keeps its state field; only its marker becomes `invalidated (…)`.
  const states = `${STATES.join('|')}|client-confirmed`;
  for (const m of marks) {
    const re = claimHead(m.id, states, ANY_MARK);
    const hits = [];
    lines.forEach((l, i) => { if (i > fmEnd) { const x = re.exec(l); if (x) hits.push([i, x]); } });
    if (hits.length !== 1) return null;
    const [i, x] = hits[0];
    if (!INVALIDATED_RE.test(x[3])) lines[i] = `${x[1]}${x[2]}invalidated (${m.state} ${date}) — ${lines[i].slice(x[0].length)}`;
  }
  const st = lines.findIndex((l, i) => i > 0 && i < fmEnd && (l === 'status: inferred' || l === 'status: stale'));
  if (st < 0) return null;
  lines[st] = 'status: stale';
  const line = `**Invalidated**: ${marks.length} claims on ${date} — /setup:distil-history --resume ${topic} re-distils the topic`;
  const at = lines.findIndex((l, i) => i > fmEnd && l.startsWith('**Invalidated**:'));
  if (at >= 0) lines[at] = line;
  else {
    const upd = lines.findIndex((l, i) => i > fmEnd && l.startsWith('**Last updated**:'));
    if (upd < 0) return null;
    lines.splice(upd + 1, 0, line);
  }
  return lines.join('\n');
}

function invalidateOp(args) {
  optionGrammar(args);
  const root = repoRoot();
  const date = dateArg(args);
  // Phase 1 — every read and every refusal, before the lock.
  const c = check(root, { topic: flag(args, '--topic'), date, recover: true });
  const w = wikiRefusal(root);
  const out = { invalidated: [], skipped: [], unchanged: [] };
  const plan = [];
  for (const x of c.topics) {
    const skip = (reason) => out.skipped.push({ topic: x.report.topic, reason });
    if (x.blocked) { skip(x.report.note); continue; }
    if (w) { skip(w); continue; }
    const t = x.entry;
    const text = readIf(root, pageRel(x.name));
    if (text === null) { skip(`page missing — rerun /setup:distil-history --resume ${x.name}`); continue; }
    const slot = pageSlot(root, x.name, t);
    if (slot) { skip(slot); continue; }
    const pg = t.page;
    if (pg.pending_op === 'invalidate' && sha256(text) === pg.pending_sha256) {
      plan.push({ x, text, finish: true, payload: t.invalidated, nextSha: pg.pending_sha256 });
      continue;
    }
    const byId = new Map((t.invalidated?.claims ?? []).map((m) => [m.id, m]));
    for (const s of x.staleCites) if (!byId.has(s.id)) byId.set(s.id, s);
    const marks = [...byId.values()].sort((a, b) => (a.id < b.id ? -1 : a.id > b.id ? 1 : 0));
    if (!pg.pending_op && marks.length === (t.invalidated?.claims?.length ?? 0)) { out.unchanged.push(x.name); continue; }
    const next = markPage(text, marks, x.name, date);
    if (next === null) { skip('page does not match the claim map — re-render'); continue; }
    const redistil = t.invalidated?.redistil;
    plan.push({ x, text, finish: false, next, nextSha: sha256(next), payload: { on: date, claims: marks, ...(redistil ? { redistil } : {}) } });
  }
  // Phase 2 — revalidate, then write: 1. coverage pending, 2. page, 3. log line, 4. coverage final.
  if (plan.length) {
    const release = lock(root, WIKI_LOCK, 'history-distil write');
    try {
      if (readIf(root, COVERAGE) !== c.covText) fail('the coverage record changed since the check — rerun', 4);
      if (wikiRefusal(root)) fail('the wiki changed since the check — rerun', 4);
      for (const p of plan) if (readIf(root, pageRel(p.x.name)) !== p.text) fail(`the page of ${p.x.name} changed since the check — rerun`, 4);
      const covAbs = safeTarget(root, COVERAGE);
      const { cov } = c;
      let cur = c.covText;
      const commitCov = () => { const n = coverageText(cov); commitFile(covAbs, cur, n); cur = n; };
      for (const p of plan) {
        const t = p.x.entry;
        const { pending_sha256: _ps, pending_op: _po, ...pg } = t.page;
        if (!p.finish) {
          cov.topics[p.x.name] = { ...t, invalidated: p.payload, page: { ...pg, pending_sha256: p.nextSha, pending_op: 'invalidate' } };
          commitCov();
          commitFile(safeTarget(root, pageRel(p.x.name)), p.text, p.next);
        }
        const entry = `## [${p.payload.on}] invalidate | ${p.x.name} — ${p.payload.claims.length} claims`;
        const logAbs = safeTarget(root, '.agents/wiki/log.md');
        const logNow = readIf(root, '.agents/wiki/log.md');
        if (!(logNow ?? '').split('\n').includes(entry)) commitFile(logAbs, logNow, insertLog(logNow ?? '# Wiki Log\n\n---\n', entry));
        cov.topics[p.x.name] = { ...t, status: 'stale', invalidated: p.payload, page: { ...pg, sha256: p.nextSha }, claims_page_sha256: p.nextSha };
        commitCov();
        out.invalidated.push({ topic: p.x.name, claims: p.payload.claims.length });
      }
    } finally { release(); }
  }
  process.stdout.write(`${JSON.stringify(out)}\n`);
  return 0;
}

// ---- answer (#623) --------------------------------------------------------------------------------
// The closed refusal codes of an answer round, in the order of tracker-history.md → Answers.
export const ANSWER_REASONS = [
  'answer without date', 'answer without respondent', 'minutes missing', 'not a history question', 'question not open',
  'answer not shown', 'answered twice', 'unknown route', 'text missing', 'text too long', 'secret pattern',
  'claim not confirmable', 'topic page not writable', 'reference page not written by history-answers', WIKI_REFUSAL,
  'no decision log',
];
const ROUTES = ['vocabulary', 'rule', 'intent', 'decision'];
const ANSWER_USAGE = 'usage: history-distil.mjs answer --round <file> | answer --resume';
const DECISIONS = '.agents/memory/decisions.md';
const WIKI_INDEX = '.agents/wiki/index.md';
const WIKI_LOG = '.agents/wiki/log.md';
const QID_RE = /^Q-[0-9]+$/;
const CONTROL = /[\u0000-\u001f\u007f]/;
const REF_PAGES = {
  vocabulary: {
    rel: '.agents/wiki/reference/client-vocabulary.md', file: 'client-vocabulary.md', title: 'Client vocabulary', heading: '## Terms',
    what: 'terms', keywords: ['client vocabulary', 'glossary', 'terms', 'client-confirmed', 'history answers'],
  },
  rule: {
    rel: '.agents/wiki/reference/client-rules.md', file: 'client-rules.md', title: 'Client rules', heading: '## Rules',
    what: 'rules', keywords: ['client rules', 'business rules', 'rules', 'client-confirmed', 'history answers'],
  },
};

const qLabel = (q) => (QID_RE.test(q) ? q : 'round');
// realDate throws a RangeError on an impossible month; a refusal code, never an internal error.
const okDate = (s) => { try { return realDate(s); } catch { return false; } };
const answerLine = (a) => `- **${a.q}** · ${a.on} · ${ledgerSpan(a.respondent)} · ${a.route} · confirms ${a.confirms.join(', ') || 'none'} — ${ledgerSpan(a.answer)}`;
const answerSuffix = (a, on) => (a.route === 'intent'
  ? ` · decided in session ${on}: ${ledgerSpan(a.answer)} — a full /discover run writes it`
  : ` → answered in session ${on}`);
const whyLine = (a, on) => `**Why:** ${ledgerSpan(a.answer)} — client answer to ${a.q} by ${ledgerSpan(a.respondent)}, ${on}`;
const refLine = (a, on, topic) => `- **${oneLine(a.subject)}** — ${ledgerSpan(a.answer)} · client-confirmed ${on} by ${ledgerSpan(a.respondent)} · ${a.q} · history ${topic}`;
const refOurs = (text) => frontmatter(text).split('\n').includes('generator: history-answers');
const logLine = (topic, on, answers, confirmed) => `## [${on}] answer | ${topic} — ${answers} answers, ${confirmed} claims confirmed`;

/** The round file holds the documented field types; a missing text field is refused later, by its code. */
function roundShape(raw) {
  const optStr = (v) => v === undefined || typeof v === 'string';
  const strs = (v) => Array.isArray(v) && v.every((x) => typeof x === 'string');
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return false;
  if (![raw.session, raw.on, raw.respondent].every(optStr)) return false;
  if (!(raw.minutes === undefined || raw.minutes === null || typeof raw.minutes === 'number')) return false;
  if (!strs(raw.shown) || !Array.isArray(raw.answers)) return false;
  return raw.answers.every((a) => a && typeof a === 'object' && !Array.isArray(a)
    && [a.q, a.route, a.subject, a.answer, a.respondent].every(optStr) && (a.confirms === undefined || strs(a.confirms)));
}

function normRound(raw) {
  const s = (v) => (typeof v === 'string' ? v.trim() : '');
  const respondent = s(raw.respondent);
  return {
    session: s(raw.session), on: s(raw.on), respondent, minutes: raw.minutes ?? null, shown: [...new Set(raw.shown.map(s))],
    answers: raw.answers.map((a) => ({
      q: s(a.q), route: s(a.route), subject: s(a.subject), answer: s(a.answer),
      confirms: [...new Set((a.confirms ?? []).map(s))].sort(), respondent: s(a.respondent) || respondent,
    })),
  };
}

/** Checks 1–5: dates, respondent, minutes, the texts, the shown set. Pure. */
function checkRound(round) {
  const refuse = (who, code) => fail(`${who}: ${code}`);
  if (!okDate(round.on) || !okDate(round.session)) refuse('round', 'answer without date');
  if (!str(round.respondent) || round.answers.some((a) => !str(a.respondent))) refuse('round', 'answer without respondent');
  if (!Number.isInteger(round.minutes) || round.minutes < 0 || round.minutes > 1440) refuse('round', 'minutes missing');
  // Ids first: a refusal never echoes an id that is not a plain Q-n.
  if (round.shown.some(secret) || round.answers.some((a) => secret(a.q))) refuse('round', 'secret pattern');
  for (const a of round.answers) if (a.confirms.some(secret)) refuse(qLabel(a.q), 'secret pattern');
  const long = (v, max) => v.length > max || CONTROL.test(v);
  if (long(round.respondent, 120)) refuse('round', 'text too long');
  if (secret(round.respondent)) refuse('round', 'secret pattern');
  for (const a of round.answers) {
    const who = qLabel(a.q);
    if (!ROUTES.includes(a.route)) refuse(who, 'unknown route');
    if (!a.answer || (a.route !== 'intent' && !a.subject)) refuse(who, 'text missing');
    if (long(a.answer, 500) || long(a.subject, 120) || long(a.respondent, 120)) refuse(who, 'text too long');
    if ([a.subject, a.answer, a.respondent].some(secret)) refuse(who, 'secret pattern');
  }
  const seen = new Set();
  for (const a of round.answers) {
    if (!round.shown.includes(a.q)) refuse(qLabel(a.q), 'answer not shown');
    if (seen.has(a.q)) refuse(qLabel(a.q), 'answered twice');
    seen.add(a.q);
  }
}

/** Check 10: the wiki takes history pages, the reference pages are ours, a decision has its log. */
function checkTargets(root, round) {
  const w = wikiRefusal(root);
  if (w) fail(`round: ${w}`);
  for (const [route, p] of Object.entries(REF_PAGES)) {
    if (!round.answers.some((a) => a.route === route)) continue;
    const text = readIf(root, p.rel);
    if (text !== null && !refOurs(text)) fail(`${p.rel}: reference page not written by history-answers`);
  }
  const dec = round.answers.find((a) => a.route === 'decision');
  if (dec && readIf(root, DECISIONS) === null) fail(`${dec.q}: no decision log`);
}

/** Check 6: each shown id → its ledger entry, its history ref and the one topic whose question_keys binds it. */
function resolveShown(cov, entries, round) {
  const bound = (t, ref) => !!t && typeof t === 'object' && !!t.question_keys && typeof t.question_keys === 'object'
    && Object.hasOwn(t.question_keys, ref);
  const res = new Map();
  for (const q of round.shown) {
    const entry = QID_RE.test(q) ? entries.find((e) => e.id === q) : undefined;
    const he = entry ? historyEntry(entry.text) : null;
    const names = he ? Object.keys(cov.topics).filter((n) => TOPIC_RE.test(n) && bound(cov.topics[n], he.ref)) : [];
    if (names.length !== 1) fail(`${qLabel(q)}: not a history question`);
    res.set(q, { entry, he, ref: he.ref, topic: names[0] });
  }
  return res;
}

/**
 * Check 8: claim `id` is confirmable through `q` — the current question of that ref and id lists it, the ledger
 * line still words that question, and the question's claims are the set its ref and bound keys came from.
 */
function confirmable(topic, t, q, ref, entry, id) {
  if (t.status !== 'distilled' || !Array.isArray(t.questions) || !Array.isArray(t.claims)) return false;
  const tq = t.questions.find((x) => x && x.ref === ref && x.id === q);
  if (!tq || !Array.isArray(tq.claims) || !tq.claims.includes(id) || typeof tq.text !== 'string') return false;
  if (!entry.text.startsWith(`- **${q}** — ${tq.text} · basis: `)) return false;
  const keys = new Set();
  for (const cid of tq.claims) {
    const c = t.claims.find((x) => x?.id === cid);
    if (!c || !Array.isArray(c.cites)) return false;
    for (const x of c.cites) keys.add(x?.key);
  }
  const bound = t.question_keys?.[ref];
  if (!Array.isArray(bound) || [...keys].sort().join('\n') !== [...bound].sort().join('\n')) return false;
  return tq.class === 'prd-conflict' || ref === questionRef(topic, candId(tq.class, tq.claims));
}

/**
 * Check 9: the page text when the topic page passes verify's integrity checks, else null. `pend` ({from, to})
 * accepts this round's own pending write, the page at either sha.
 */
function answerPage(root, topic, t, pend) {
  const pg = t.page && typeof t.page === 'object' ? t.page : null;
  const text = readIf(root, pageRel(topic));
  if (!pg || text === null || pageSlot(root, topic, t) !== null || !HEX64.test(String(pg.sha256))) return null;
  const sha = sha256(text);
  if (pend) {
    if (pg.pending_op !== 'answer' || pg.pending_sha256 !== pend.to || pg.sha256 !== pend.from || (sha !== pend.from && sha !== pend.to)) return null;
  } else if (pg.pending_sha256 !== undefined || pg.pending_op !== undefined || sha !== pg.sha256) return null;
  if (!validMap(t) || t.claims_sha256 !== sha256(JSON.stringify(t.claims)) || !validInvalidated(t) || t.claims_page_sha256 !== pg.sha256) return null;
  return text;
}

/** The topic page with each `{id, q}` claim marked confirmed and the answer lines under `## Client answers`; null on a mismatch. */
function flipPage(text, flips, add, on) {
  const lines = text.split('\n');
  const fmEnd = lines.indexOf('---', 1);
  if (lines[0] !== '---' || fmEnd < 0) return null;
  const hits = (re) => lines.flatMap((l, i) => (i > fmEnd && re.test(l) ? [i] : []));
  for (const { id, q } of flips) {
    if (hits(claimHead(id, 'client-confirmed', CONFIRMED_MARK)).length === 1) continue;
    const re = claimHead(id, STATES.join('|'), 'inferred');
    const at = hits(re);
    if (at.length !== 1) return null;
    const x = re.exec(lines[at[0]]);
    lines[at[0]] = `${x[1]}client-confirmed · confirmed ${on} (${q}) — ${lines[at[0]].slice(x[0].length)}`;
  }
  const fresh = add.filter((l) => !lines.includes(l));
  if (!fresh.length) return lines.join('\n');
  const at = lines.findIndex((l, i) => i > fmEnd && l === '## Client answers');
  if (at >= 0) {
    const last = lastFilled(lines, at, sectionEnd(lines, at));
    lines.splice(last + 1, 0, ...(last === at ? ['', ...fresh] : fresh));
  } else {
    let before = lines.findIndex((l, i) => i > fmEnd && l === '## Handoffs — technical');
    if (before < 0) before = lines.findIndex((l, i) => i > fmEnd && l === '## Selection');
    if (before < 0) return null;
    lines.splice(before, 0, '## Client answers', '', ...fresh, '');
  }
  return lines.join('\n');
}

/** The count of claims of `claims` whose page line carries the `client-confirmed` state field. */
const confirmedCount = (text, claims) => claims.filter((c) => claimHead(c.id, 'client-confirmed', ANY_MARK, 'm').test(text)).length;

/** `rows` under `## Clarifications` → `### Session <session> (fault-lines)`; block and section created when absent. */
function clarifySession(text, session, rows) {
  const lines = text.replace(/\n+$/, '').split('\n');
  const fresh = rows.filter((r) => !lines.includes(r));
  if (!fresh.length) return text;
  const head = `### Session ${session} (fault-lines)`;
  const sec = lines.indexOf('## Clarifications');
  if (sec < 0) {
    const at = lines.indexOf('## Open questions');
    if (at < 0) lines.push('', '## Clarifications', '', head, '', ...fresh);
    else lines.splice(at, 0, '## Clarifications', '', head, '', ...fresh, '');
    return `${lines.join('\n')}\n`;
  }
  const end = sectionEnd(lines, sec);
  const blk = lines.findIndex((l, i) => i > sec && i < end && l === head);
  const from = blk >= 0 ? blk : sec;
  let stop = blk >= 0 ? lines.findIndex((l, i) => i > blk && i < end && l.startsWith('#')) : end;
  if (stop < 0) stop = end;
  const last = lastFilled(lines, from, stop);
  const add = blk >= 0 ? (last === blk ? ['', ...fresh] : fresh) : ['', head, '', ...fresh];
  if (last + 1 < lines.length && lines[last + 1].trim()) add.push('');
  lines.splice(last + 1, 0, ...add);
  return `${lines.join('\n')}\n`;
}

/** docs/discovery.md with the round's Clarifications rows and each answered entry closed or parked once. */
function discoveryNext(disc, round, res) {
  const rows = round.shown.map((q) => {
    const { he } = res.get(q);
    const a = round.answers.find((x) => x.q === q);
    return a
      ? `- Q: ${he.text} → A: ${ledgerSpan(a.answer)} · respondent ${ledgerSpan(a.respondent)} ${round.on} · route ${a.route} · basis: ${he.basis}`
      : `- Q: ${he.text} → A: not answered — ${q} · basis: ${he.basis}`;
  });
  const text = clarifySession(disc, round.session, rows);
  const lines = text.split('\n');
  const entries = questionEntries(text);
  for (const a of round.answers) {
    const suffix = answerSuffix(a, round.on);
    const e = entries.find((x) => x.id === a.q);
    // The marker is the suffix on the raw entry: `unquoted` would strip the quoted answer of a parking.
    if (!e || e.text.endsWith(suffix)) continue;
    let i = e.line - 1;
    while (i + 1 < lines.length && /^[ \t]+[^ \t]/.test(lines[i + 1])) i += 1;
    lines[i] = `${lines[i]}${suffix}`;
  }
  return lines.join('\n');
}

function refPage(kind, on) {
  const p = REF_PAGES[kind];
  return ['---', `title: ${JSON.stringify(p.title)}`, `keywords: ${JSON.stringify(p.keywords)}`, 'sources: []', `updated: ${on}`,
    'generator: history-answers', 'status: client-confirmed', '---', '', `# ${p.title}`, '',
    '**Summary**: client-confirmed answers to history questions, one line each',
    '**Sources**: /discover --fault-lines rounds, recorded by history-distil.mjs answer', `**Last updated**: ${on}`, '', '---', '',
    p.heading, ''].join('\n');
}

function refNext(text, kind, add, on) {
  const { heading } = REF_PAGES[kind];
  return appendToSection(text, heading, add, [heading, ''])
    .replace(/^updated: ([0-9]{4}-[0-9]{2}-[0-9]{2})$/m, (m, d) => (on > d ? `updated: ${on}` : m))
    .replace(/^\*\*Last updated\*\*: ([0-9]{4}-[0-9]{2}-[0-9]{2})$/m, (m, d) => (on > d ? `**Last updated**: ${on}` : m));
}

/** index.md with the reference page's line under `## Reference` (a sole `(empty —` placeholder replaced). */
function indexRef(index, kind) {
  const p = REF_PAGES[kind];
  const line = `- [${p.title}](reference/${p.file}) — client-confirmed ${p.what} from history answers`;
  const lines = index.replace(/\n+$/, '').split('\n');
  const at = lines.indexOf('## Reference');
  if (at < 0) return `${[...lines, '', '## Reference', line].join('\n')}\n`;
  const body = lines.slice(at + 1, sectionEnd(lines, at));
  if (body.some((l) => l.includes(`](reference/${p.file})`))) return index;
  const filled = body.map((l, i) => [l, at + 1 + i]).filter(([l]) => l.trim());
  if (filled.length === 1 && filled[0][0].startsWith('(empty —')) lines[filled[0][1]] = line;
  else lines.splice(filled.length ? filled[filled.length - 1][1] + 1 : at + 1, 0, line);
  return `${lines.join('\n')}\n`;
}

/** A new file published whole: a same-directory temp file hard-linked into place (never overwriting). */
function publishNew(abs, text) {
  const tmp = path.join(path.dirname(abs), `.${path.basename(abs)}.${process.pid}.${crypto.randomBytes(4).toString('hex')}`);
  fs.writeFileSync(tmp, text, { mode: 0o644, flag: 'wx' });
  try {
    fs.linkSync(tmp, abs);
  } catch (e) {
    if (e.code === 'EEXIST') fail(`${path.basename(abs)} appeared during the write — rerun`, 4);
    throw e;
  } finally { fs.unlinkSync(tmp); }
}

/** Recovery: every shown entry is the bound one, or the bound one plus exactly this round's suffix. */
function checkBindings(pending, round, res) {
  for (const q of round.shown) {
    const b = pending.bindings?.[q];
    const r = res.get(q);
    if (!b || b.ref !== r.ref || b.topic !== r.topic) fail(`${qLabel(q)}: not a history question`);
    const a = round.answers.find((x) => x.q === q);
    const suffix = a ? answerSuffix(a, round.on) : null;
    const text = r.entry.text;
    const ours = sha256(text) === b.entry_sha256
      || (suffix !== null && text.endsWith(suffix) && sha256(text.slice(0, -suffix.length)) === b.entry_sha256);
    if (!ours) fail(`${q}: question not open`);
  }
}

/** Check 7 (a fresh round): every answered Q-n is open and not parked. */
function checkOpen(disc, round) {
  const open = openQuestions(disc);
  const parked = parkedQuestions(disc);
  for (const a of round.answers) if (!open.has(a.q) || parked.has(a.q)) fail(`${a.q}: question not open`);
}

/** Check 9 and the topic page plan: per touched topic its text now, the next text, its sha, answers and flips. */
function planPages(root, cov, round, res, pending) {
  const touched = [...new Set(round.answers.map((a) => res.get(a.q).topic))];
  const pages = new Map();
  for (const topic of touched) {
    const pend = pending ? pending.pages?.[topic] : undefined;
    if (pending && !pend) fail(`${topic}: topic page not writable`);
    const text = answerPage(root, topic, cov.topics[topic], pend);
    if (text === null) fail(`${topic}: topic page not writable`);
    const mine = round.answers.filter((a) => res.get(a.q).topic === topic);
    const flips = mine.flatMap((a) => a.confirms.map((id) => ({ id, q: a.q })));
    const lines = mine.map((a) => answerLine({ ...a, on: round.on }));
    const atTo = pend && sha256(text) === pend.to;
    const next = atTo ? text : flipPage(text, flips, lines, round.on);
    if (next === null || (pend && sha256(next) !== pend.to)) fail(`${topic}: topic page not writable`);
    pages.set(topic, { text, next, to: sha256(next), mine, confirmed: [...new Set(flips.map((x) => x.id))].sort() });
  }
  return { touched, pages };
}

/**
 * Checks and writes one round, fresh or (`pending` set) the recovery of the persisted one: 1. coverage pending,
 * 2. topic pages, 3. reference pages and index.md, 4. decisions.md, 5. docs/discovery.md, 6. PRD §13, 7. log.md,
 * 8. coverage final. Every step after 1 skips by its marker, so a recovery repeats nothing.
 */
function applyRound(root, covText, cov, round, roundSha, pending) {
  const resumed = pending !== null;
  checkRound(round);
  if (pending) checkTargets(root, round);
  const discNow = readIf(root, 'docs/discovery.md') ?? '';
  const res = resolveShown(cov, questionEntries(discNow), round);
  if (pending) checkBindings(pending, round, res);
  else checkOpen(discNow, round);
  for (const a of round.answers) {
    const r = res.get(a.q);
    for (const id of a.confirms) {
      if (!confirmable(r.topic, cov.topics[r.topic], a.q, r.ref, r.entry, id)) fail(`${a.q}: claim not confirmable`);
    }
  }
  const { touched, pages } = planPages(root, cov, round, res, pending);
  if (!pending) checkTargets(root, round);

  const covAbs = safeTarget(root, COVERAGE);
  let cur = covText;
  const commitCov = () => { const n = coverageText(cov); commitFile(covAbs, cur, n); cur = n; };
  const logs = touched.map((topic) => logLine(topic, round.on, pages.get(topic).mine.length, pages.get(topic).confirmed.length));
  // 1. The whole validated round, so a resume needs no round file.
  let rec = pending;
  if (!rec) {
    const logNow = (readIf(root, WIKI_LOG) ?? '').split('\n');
    rec = {
      sha256: roundSha, round,
      bindings: Object.fromEntries([...res].map(([q, r]) => [q, { ref: r.ref, topic: r.topic, entry_sha256: sha256(r.entry.text) }])),
      pages: Object.fromEntries(touched.map((topic) => [topic, { from: sha256(pages.get(topic).text), to: pages.get(topic).to }])),
      log: Object.fromEntries(logs.map((l) => [l, logNow.filter((x) => x === l).length])),
    };
    cov.pending_answer = rec;
    for (const topic of touched) {
      const t = cov.topics[topic];
      cov.topics[topic] = { ...t, page: { ...t.page, pending_sha256: pages.get(topic).to, pending_op: 'answer' } };
    }
    commitCov();
  }
  // 2. Topic pages.
  for (const topic of touched) {
    const p = pages.get(topic);
    if (p.next !== p.text) commitFile(safeTarget(root, pageRel(topic)), p.text, p.next);
  }
  // 3. Reference pages, then their index.md lines (reconciled on every run that routes there).
  for (const kind of Object.keys(REF_PAGES)) {
    const items = round.answers.filter((a) => a.route === kind);
    if (!items.length) continue;
    const { rel } = REF_PAGES[kind];
    const abs = safeTarget(root, rel);
    const add = items.map((a) => refLine(a, round.on, res.get(a.q).topic));
    const now = readIf(root, rel);
    if (now === null) publishNew(abs, refNext(refPage(kind, round.on), kind, add, round.on));
    else {
      if (!refOurs(now)) fail(`${rel}: reference page not written by history-answers`);
      const have = now.split('\n');
      const fresh = add.filter((l) => !have.includes(l));
      if (fresh.length) commitFile(abs, now, refNext(now, kind, fresh, round.on));
    }
    const index = readIf(root, WIKI_INDEX);
    if (index !== null) commitFile(safeTarget(root, WIKI_INDEX), index, indexRef(index, kind));
  }
  // 4. decisions.md — the marker is the whole `**Why:**` line, never a substring of a quoted answer.
  const decs = round.answers.filter((a) => a.route === 'decision');
  if (decs.length) {
    const abs = safeTarget(root, DECISIONS);
    const now = readIf(root, DECISIONS);
    if (now === null) fail(`${decs[0].q}: no decision log`);
    const have = now.split('\n');
    const add = decs.filter((a) => !have.includes(whyLine(a, round.on))).map((a) => {
      const subject = oneLine(a.subject);
      return `\n## ${round.on} — ${subject}\n\n**Decision:** ${subject}\n${whyLine(a, round.on)}\n**Alternatives considered:** not recorded — see ${a.q}\n`
        + `**Impact:** history topic ${res.get(a.q).topic} — .agents/wiki/concepts/${res.get(a.q).topic}.md (claims ${a.confirms.join(', ') || 'none'})\n`;
    });
    if (add.length) commitFile(abs, now, `${now.replace(/\n*$/, '\n')}${add.join('')}`);
  }
  // 5. docs/discovery.md; 6. PRD §13 — a closed Q-n leaves it, a parked one stays.
  const discAbs = safeTarget(root, 'docs/discovery.md');
  const disc = readIf(root, 'docs/discovery.md');
  if (disc !== null) commitFile(discAbs, disc, discoveryNext(disc, round, res));
  const closed = round.answers.filter((a) => a.route !== 'intent').map((a) => a.q);
  const prd = readIf(root, 'docs/PRD.md');
  if (prd !== null && closed.length) {
    commitFile(safeTarget(root, 'docs/PRD.md'), prd, prd.split('\n').filter((l) => !closed.some((q) => l.startsWith(`- \`${q}\` — `))).join('\n'));
  }
  // 7. log.md — one line per topic while its count is still the one recorded before the round.
  for (const line of logs) {
    const now = readIf(root, WIKI_LOG);
    const count = (now ?? '').split('\n').filter((x) => x === line).length;
    if (count === rec.log?.[line]) commitFile(safeTarget(root, WIKI_LOG), now, insertLog(now ?? '# Wiki Log\n\n---\n', line));
  }
  // 8. Coverage final.
  const shownTopics = [...new Set([...res.values()].map((r) => r.topic))];
  for (const topic of shownTopics) {
    const t = cov.topics[topic];
    const prior = Number.isInteger(t.measure?.client_minutes) ? t.measure.client_minutes : 0;
    const measure = { ...(t.measure ?? {}), client_minutes: prior + round.minutes };
    const next = { ...t, measure };
    if (pages.has(topic)) {
      const p = pages.get(topic);
      const { pending_sha256: _ps, pending_op: _po, ...pg } = t.page;
      measure.confirmed = confirmedCount(p.next, t.claims);
      const add = p.mine.map((a) => ({
        q: a.q, ref: res.get(a.q).ref, session: round.session, on: round.on, respondent: a.respondent, route: a.route,
        subject: a.subject, answer: a.answer, confirms: a.confirms,
      }));
      Object.assign(next, { answers: [...(Array.isArray(t.answers) ? t.answers : []), ...add], page: { ...pg, sha256: p.to }, claims_page_sha256: p.to });
    }
    cov.topics[topic] = next;
  }
  const answered = round.answers.map((a) => a.q);
  cov.rounds = [...(Array.isArray(cov.rounds) ? cov.rounds : []), {
    session: round.session, on: round.on, respondent: round.respondent, minutes: round.minutes, shown: round.shown, answered, sha256: roundSha,
  }];
  delete cov.pending_answer;
  commitCov();
  const routes = Object.fromEntries(ROUTES.map((r) => [r, round.answers.filter((a) => a.route === r).length]));
  process.stdout.write(`${JSON.stringify({
    round: roundSha.slice(0, 12), shown: round.shown, answered, closed,
    parked: round.answers.filter((a) => a.route === 'intent').map((a) => a.q),
    confirmed: Object.fromEntries(touched.map((topic) => [topic, pages.get(topic).confirmed])), routes,
    ...(resumed ? { resumed: true } : {}),
  })}\n`);
  return 0;
}

function answerOp(args) {
  const resume = args.length === 1 && args[0] === '--resume';
  const file = args.length === 2 && args[0] === '--round' ? args[1] : undefined;
  if (!resume && !file) fail(ANSWER_USAGE);
  const root = repoRoot();
  let round = null;
  if (file) {
    let raw;
    try { raw = JSON.parse(fs.readFileSync(path.resolve(file), 'utf8')); } catch { fail('--round is not a readable round file'); }
    if (!roundShape(raw)) fail('--round is not a round object');
    round = normRound(raw);
  }
  if (readCoverage(root).text === null) fail('no coverage record — run /setup:distil-history first');
  const releaseWiki = lock(root, WIKI_LOCK, 'history-distil write');
  try {
    const releaseDiscover = lock(root, DISCOVER_LOCK, '/discover or history-distil answer');
    try {
      const { text: covText, cov } = readCoverage(root);
      const pending = cov.pending_answer;
      const roundSha = round && sha256(JSON.stringify(round));
      if (pending !== undefined) {
        if (round && roundSha !== pending?.sha256) fail('an earlier answer round is unfinished — run answer --resume');
        if (!pending || typeof pending !== 'object' || !roundShape(pending.round)
          || sha256(JSON.stringify(pending.round)) !== pending.sha256) {
          fail('the pending answer round is unreadable — restore the coverage record from git');
        }
        return applyRound(root, covText, cov, pending.round, pending.sha256, pending);
      }
      if (resume) fail('no unfinished answer round');
      if (Array.isArray(cov.rounds) && cov.rounds.some((x) => x?.sha256 === roundSha)) {
        process.stdout.write(`${JSON.stringify({ round: roundSha.slice(0, 12), unchanged: true })}\n`);
        return 0;
      }
      return applyRound(root, covText, cov, round, roundSha, null);
    } finally { releaseDiscover(); }
  } finally { releaseWiki(); }
}

// ---- main -----------------------------------------------------------------------------------------
const USAGE = 'usage: history-distil.mjs select|approve|args|render|ledger|verify|invalidate|answer … (see the header)';
export function main(argv) {
  const [cmd, ...args] = argv;
  try {
    if (cmd === 'select') return select(args);
    if (cmd === 'approve') return approve(args);
    if (cmd === 'args') return workflowArgs(args);
    if (cmd === 'render') return render(args);
    if (cmd === 'ledger') return ledger(args);
    if (cmd === 'verify') return verifyOp(args);
    if (cmd === 'invalidate') return invalidateOp(args);
    if (cmd === 'answer') return answerOp(args);
    return fail(USAGE);
  } catch (e) {
    if (e instanceof Exit) { process.stderr.write(`history-distil: ${e.message}\n`); return e.code; }
    process.stderr.write(`history-distil: internal error — ${e?.name ?? 'Error'}\n`);
    return 2;
  }
}

const isMain = (() => {
  try { return fs.realpathSync.native(process.argv[1]) === fs.realpathSync.native(SELF); } catch { return false; }
})();
if (isMain) process.exitCode = main(process.argv.slice(2));
