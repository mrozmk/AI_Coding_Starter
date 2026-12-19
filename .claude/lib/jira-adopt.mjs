#!/usr/bin/env node
// Adopting a named Jira slice into the local backlog (#469; contract: .agents/reference/jira-adoption.md
// → Adopting a named slice). Every decision on the saved MCP reads is this script's; the MCP calls,
// the approval and the `D-n` stay the commands' (`/jira adopt` → Flow J, `/update-backlog <staging file>`).
//   stage   — the slice root, its children and their link edges → `.agents/backlog/adoption/<KEY>.md`
//             (the staging file; a rerun keeps the author's cells by immutable id)
//   check   — every candidate decided, every edge resolved (exit 1 lists each problem)
//   keys    — the fresh identity reads verify needs: batches of ≤ 50 keys of the project, other projects apart
//   verify  — identity, project, membership, uniqueness and moved keys against the fresh reads →
//             `.agents/.pending-update/adoption-verified.json`
//   build   — the adoption part of the /update-backlog candidate: rows, Epic binding, Pts, Epic-file
//             headings, appended adoption.md rows, the receipt
//   bound   — every published binding of every receipt (read-only; /jira send reads it)
// Writes only `.agents/backlog/adoption/<KEY>.md` (stage, after the R6 owner re-check) and inside
// `.agents/.pending-update/` (verify, build). Node builtins only.
//
//   node jira-adopt.mjs <stage|check|keys|verify|build|bound> [--root <dir>] …   (usage: --help)
//   exit 0 = done · 1 = refused / problems, one stderr line each, nothing written · 2 = usage or an unreadable input

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  parseBacklog, readBacklogFiles, readAdoption, pendingUpdate, parseTables, splitCells, cleanId, isNone, listCell,
  headerLine, writeAtomic, sha256, jiraKeyOf, JIRA_ISSUE_KEY_SOURCE, SIZE_POINTS, epicFileName, epicOfFile,
  auditGaps, byIdAsc, findTaskTable, findEpicTable, nextEpicId, nextTaskIds, adoptedRowsSpan, relPosix, within,
  ADOPTION_FILE, LEGACY_MESSAGE, PRE_SCOPE_MESSAGE, PRE_DETAIL_MESSAGE,
} from './backlog-check.mjs';
import { refuseUnlessLocal, overlapsInstalledBacklog } from './plan-owner.mjs';

const USAGE = `usage: jira-adopt.mjs stage --slice <f> --types <f> --state <f> --page <f>… [--link <f>…] [--epic-field parent|epic-link] --on <YYYY-MM-DD> --out .agents/backlog/adoption/<KEY>.md [--root <dir>]
       jira-adopt.mjs check --stage <f> [--root <dir>]
       jira-adopt.mjs keys --stage <f> [--root <dir>]
       jira-adopt.mjs verify --stage <f> --types <f> --batch <state> --page <f>… [--batch <state> --page <f>…]… --members <state> --page <f>… [--context <state> --page <f>…]… --out .agents/.pending-update/adoption-verified.json [--root <dir>]
       jira-adopt.mjs build --stage <f> --verified <f> --candidate .agents/.pending-update --on <YYYY-MM-DD> --dn <D-n> [--root <dir>]
       jira-adopt.mjs bound --json [--root <dir>]`;

const FIELDS = 'summary,issuetype,status,project,parent,issuelinks,resolution,updated';
const ALLOWED = { Type: ['story', 'tech'], Size: ['M', 'H', 'XH'], Scope: ['CORE', 'MUST'] };
const COLUMNS = ['Key', 'Id', 'Jira type', 'Jira status', 'Updated', 'Rule', 'Disposition', 'Task', 'Title', 'Epic', 'Type', 'Size', 'Scope', 'Depends on', 'Node', 'Traces', 'Reason'];
const AUTHOR = ['Disposition', 'Title', 'Epic', 'Type', 'Size', 'Scope', 'Depends on', 'Node', 'Traces', 'Reason'];
const PUBLISHED_COLUMNS = ['Key', 'Id', 'Row', 'D-n'];
const HEADER_FIELDS = ['Project', 'Slice', 'Staged on', 'Epic field', 'Local Epic', 'New Epic', 'Moved since last stage', 'Published'];
export const NONE = '—';
export const DONE_RESOLUTION = 'resolved — Done';
const STAGE_TITLE = /^# Adoption stage: (\S+)\s*$/;
const SLICE_LINE = /^(\S+) · id (\S+) · /;
export const ISSUE_KEY = new RegExp(`^${JIRA_ISSUE_KEY_SOURCE}$`);
export const EDGE_LINE = new RegExp(`^- \\[link ([^\\]]+)\\] (${JIRA_ISSUE_KEY_SOURCE}) (.+) (${JIRA_ISSUE_KEY_SOURCE}) \\((.*), (in the slice|outside the slice|unreadable)\\) — resolution: (.*)$`);
const NEW_EPIC = /^(.+?) · Outcome: (.+?) · Key assumption: (.+)$/;
const RESERVED_TITLE = /\(withdrawn\)|^\[(?:audit|upkeep|regression):/i;
const DUPLICATE_DISPOSITION = new RegExp(`^duplicate ${JIRA_ISSUE_KEY_SOURCE}$`);
const DATE = /^\d{4}-\d{2}-\d{2}$/;
export const TASK_ROW = /^E\d+-\d+$/;
export const EPIC_ROW = /^E\d+$/;
const DEFECT = new Set(['bug', 'defect']);
const SUPPORT = new Set(['support', 'service request', 'incident', 'problem']);
const PREFILL = {
  done: ['outside', 'done'],
  defect: ['outside', 'defect — stays Jira-led'],
  support: ['outside', 'support — stays Jira-led'],
  subtask: ['outside', 'subtask — carried by its parent'],
  duplicate: ['outside', 'duplicate'],
  'left the slice': ['outside', 'left the slice'],
};
export const ADOPTION_DIR = '.agents/backlog/adoption';
export const PENDING = '.agents/.pending-update';
export const VERIFIED_REL = `${PENDING}/adoption-verified.json`;

export class Exit extends Error {
  constructor(code, lines) { super(lines[0]); this.code = code; this.lines = lines; }
}
const usage = (msg = USAGE) => { throw new Exit(2, [msg]); };
export const refuse = (lines) => { throw new Exit(1, [...new Set(lines)]); };

// ---------------------------------------------------------------------------------------------
// Inputs
// ---------------------------------------------------------------------------------------------

const VALUE_FLAGS = new Set(['root', 'slice', 'types', 'state', 'out', 'on', 'epic-field', 'stage', 'verified', 'candidate', 'dn']);
const GROUP_FLAGS = new Set(['batch', 'members', 'context']);

/** `{ cmd, <flag>: value, page: [], link: [], groups: [{ kind, state, pages }], json }`; usage error on anything else. */
function parseArgs(argv) {
  const [cmd, ...rest] = argv;
  const a = { cmd, page: [], link: [], groups: [], json: false };
  let group = null;
  for (let i = 0; i < rest.length; i += 1) {
    const f = rest[i];
    if (f === '--json') { a.json = true; continue; }
    const v = rest[i + 1];
    if (!f.startsWith('--') || v === undefined || v.startsWith('--')) usage();
    const k = f.slice(2);
    i += 1;
    if (GROUP_FLAGS.has(k)) { group = { kind: k, state: v, pages: [] }; a.groups.push(group); } else if (k === 'page') (group ? group.pages : a.page).push(v);
    else if (k === 'link') a.link.push(v);
    else if (VALUE_FLAGS.has(k) && !(k in a)) a[k] = v;
    else usage();
  }
  return a;
}
const need = (a, flags) => { if (flags.some((f) => a[f] === undefined)) usage(); };

function readBytes(file, what) {
  try { return fs.readFileSync(path.resolve(file)); } catch { return usage(`${what} ${file} is not readable`); }
}
export const readText = (file, what) => readBytes(file, what).toString('utf8');
/** An MCP result as saved: a JSON value, a JSON string, or a `{ "result": "<json>" }` envelope. */
function unwrap(x) {
  let v = x;
  if (typeof v === 'string') v = JSON.parse(v);
  if (v && typeof v === 'object' && !Array.isArray(v) && typeof v.result === 'string') v = JSON.parse(v.result);
  return v;
}
export function readJson(file, what) {
  const text = readText(file, what);
  try { return unwrap(JSON.parse(text)); } catch { return usage(`${what} ${file} is not readable JSON`); }
}
export function readState(file) {
  const st = readJson(file, 'state');
  if (!st || st.v !== 1 || !Array.isArray(st.keys)) usage(`state ${file} is not a jira-search-read state`);
  return st;
}
export const issuesOf = (pages) => pages.flatMap((p) => (Array.isArray(p?.issues) ? p.issues : []));
export const sameSet = (a, b) => { const x = new Set(a); const y = new Set(b); return x.size === y.size && [...x].every((k) => y.has(k)); };
/** Each key once: the pager accepts a page that partly repeats an earlier one. A key read with two ids is a problem. */
export function uniqueByKey(issues, problems) {
  const byKey = new Map();
  for (const i of issues) {
    const k = String(i?.key ?? '');
    const prev = byKey.get(k);
    if (!prev) byKey.set(k, i);
    else if (idOf(prev) !== idOf(i)) problems.push(`${k} read with two ids (${idOf(prev)}, ${idOf(i)})`);
  }
  return [...byKey.values()];
}
/** Why a saved read cannot be used (`<label> read <status> — nothing <verb>`, pages not the state's keys), or null. */
export function readProblem(state, issues, { label, verb, pron = 'its' }) {
  const status = state.final?.status ?? 'in-progress';
  if (status !== 'complete') return `${label} read ${status} — nothing ${verb}`;
  if (!sameSet(issues.map((i) => String(i?.key ?? '')), state.keys)) return `${label} pages do not match ${pron} read state — nothing ${verb}`;
  return null;
}

// Issue facts — mcp-atlassian 0.23.1 simplified shape, REST `fields` as a fallback.
const fieldsOf = (i) => (i && typeof i.fields === 'object' && i.fields) || {};
export const idOf = (i) => (i?.id === undefined || i?.id === null ? '' : String(i.id));
export const typeName = (i) => String(i?.issue_type?.name ?? i?.issuetype?.name ?? fieldsOf(i).issuetype?.name ?? '');
export const projectOf = (i) => String(i?.project?.key ?? fieldsOf(i).project?.key ?? '');
export const parentOf = (i) => i?.parent ?? fieldsOf(i).parent ?? null;
export const updatedOf = (i) => String(i?.updated ?? fieldsOf(i).updated ?? '');
export const linksOf = (i) => { const l = i?.issuelinks ?? fieldsOf(i).issuelinks; return Array.isArray(l) ? l : []; };
export const resolutionOf = (i) => String(i?.resolution?.name ?? fieldsOf(i).resolution?.name ?? '');
export const summaryOf = (i) => String(i?.summary ?? fieldsOf(i).summary ?? '');
export const projectOfKey = (key) => key.slice(0, key.lastIndexOf('-'));
export function statusOf(i) {
  const s = i?.status ?? fieldsOf(i).status;
  if (!s) return null;
  if (typeof s === 'string') return { name: s, category: '', color: '' };
  return { name: String(s.name ?? ''), category: String(s.category ?? s.statusCategory?.name ?? ''), color: String(s.color ?? s.statusCategory?.colorName ?? '') };
}
/** Done by color first (green), then by category. */
export const isDone = (s) => !!s && (s.color ? s.color === 'green' : s.category ? /^done$/i.test(s.category) : /^done$/i.test(s.name));
/** The /brainstorm a′ mapping: color first, then category; null when neither maps. */
export function localStatus(s) {
  if (!s) return null;
  const byColor = { green: 'DONE', yellow: 'WIP', 'blue-gray': 'TODO' }[s.color];
  return byColor ?? { done: 'DONE', 'in progress': 'WIP', 'to do': 'TODO' }[s.category.toLowerCase()] ?? null;
}

/** Issue type name → its subtask flag (the project's type list is the only source); a name listed with two flags is dropped. */
export function typeIndex(list) {
  const arr = Array.isArray(list) ? list : [];
  const map = new Map();
  const clash = new Set();
  for (const t of arr) {
    const name = String(t?.name ?? '');
    const sub = t?.subtask === true;
    if (map.has(name) && map.get(name) !== sub) clash.add(name);
    map.set(name, sub);
  }
  for (const n of clash) map.delete(n);
  return map;
}

/** The issue `issue` duplicates: its key from a Duplicate link, '' for a Duplicate resolution alone, else null. */
function duplicateOf(issue) {
  const dup = linksOf(issue).find((l) => /^duplicate$/i.test(String(l?.type?.name ?? '')) && l?.outward_issue?.key);
  if (dup) return String(dup.outward_issue.key);
  return /^duplicate$/i.test(resolutionOf(issue)) ? '' : null;
}

/** The rule that keeps an issue outside (spec §7), first match wins, else `—`. */
export function ruleOf(issue, types) {
  const dup = duplicateOf(issue);
  if (dup) return `duplicate of ${dup}`;
  if (dup === '') return 'duplicate';
  const t = typeName(issue);
  if (types.get(t) === true) return 'subtask';
  if (DEFECT.has(t.toLowerCase())) return 'defect';
  if (SUPPORT.has(t.toLowerCase())) return 'support';
  if (isDone(statusOf(issue))) return 'done';
  return NONE;
}
/** The Disposition and Reason a rule pre-fills: a Duplicate link names its target. */
const prefill = (issue, rule) => { const dup = duplicateOf(issue); return dup ? [`duplicate ${dup}`, 'duplicate'] : PREFILL[rule]; };

/** One link of `issue` as a directed edge `<src> <inward phrase> <tgt>` — both endpoint views of a link give the same edge. */
export function edgeOf(issue, link) {
  const id = link?.id === undefined || link?.id === null ? '' : String(link.id);
  const inward = link?.type?.inward;
  const ref = link?.inward_issue ?? link?.outward_issue;
  if (!id || !inward || !ref?.key) return null;
  const self = { key: String(issue.key), id: idOf(issue), status: statusOf(issue) };
  const other = { key: String(ref.key), id: idOf(ref), status: statusOf(ref) };
  const [src, tgt] = link.inward_issue ? [self, other] : [other, self];
  return { link: id, src, tgt, phrase: String(inward) };
}

// ---------------------------------------------------------------------------------------------
// The staging file
// ---------------------------------------------------------------------------------------------

const esc = (v) => { const s = String(v ?? '').replace(/\r?\n/g, ' ').trim().replace(/\|/g, '\\|'); return s === '' ? NONE : s; };
const unesc = (v) => String(v ?? '').replace(/\\\|/g, '|').trim();
export const renderRow = (cells) => `| ${cells.map(esc).join(' | ')} |`;
export const separator = (cols) => `|${cols.map((c) => '-'.repeat(c.length + 2)).join('|')}|`;
const EMPTY_PUBLISHED = `## Published\n${headerLine(PUBLISHED_COLUMNS)}\n${separator(PUBLISHED_COLUMNS)}\n`;
const edgeLine = (e) => `- [link ${e.link}] ${e.src} ${e.phrase} ${e.tgt} (${e.status}, ${e.where}) — resolution: ${e.resolution || NONE}`;

/** The rows of the table right under line `at` (a `## ` heading), when its header is `cols`: `{ ok, rows: [{ cells, line }] }`. */
function tableUnder(lines, at, cols) {
  let i = at + 1;
  while (i < lines.length && lines[i].trim() === '') i += 1;
  const head = (lines[i] ?? '').trim().startsWith('|') ? splitCells(lines[i]).map(unesc) : null;
  if (!head || head.join('|') !== cols.join('|')) return { ok: false, rows: [], end: i };
  const rows = [];
  let j = i + 2;
  for (; j < lines.length && lines[j].trim().startsWith('|'); j += 1) rows.push({ cells: splitCells(lines[j]).map(unesc), line: j });
  return { ok: true, rows, end: j, head: i };
}

/** A staging file (or receipt): header fields, Candidates rows, edges and the Published bindings, with every structural problem. */
export function parseStage(text) {
  const lines = text.split('\n');
  const problems = [];
  const title = STAGE_TITLE.exec(lines[0] ?? '');
  if (!title) problems.push('first line must be `# Adoption stage: <EPIC-KEY>`');
  const header = new Map();
  const section = (name) => lines.findIndex((l) => l.trim() === `## ${name}`);
  const first = lines.findIndex((l) => l.startsWith('## '));
  for (let i = 1; i < (first === -1 ? lines.length : first); i += 1) {
    const m = /^\*\*([^*]+):\*\*[ \t]*(.*)$/.exec(lines[i]);
    if (!m || !HEADER_FIELDS.includes(m[1])) continue;
    if (header.has(m[1])) problems.push(`second **${m[1]}:** line`);
    else header.set(m[1], { value: m[2].trim(), line: i, raw: lines[i] });
  }
  for (const f of HEADER_FIELDS) if (!header.has(f)) problems.push(`no **${f}:** line`);
  const rows = [];
  const cand = section('Candidates');
  const t = cand === -1 ? { ok: false, rows: [] } : tableUnder(lines, cand, COLUMNS);
  if (!t.ok) problems.push(`## Candidates needs the table ${headerLine(COLUMNS)}`);
  for (const r of t.rows) {
    if (r.cells.length !== COLUMNS.length) { problems.push(`Candidates line ${r.line + 1}: ${r.cells.length} cell(s), expected ${COLUMNS.length}`); continue; }
    rows.push({ ...Object.fromEntries(COLUMNS.map((c, k) => [c, r.cells[k]])), _line: r.line });
  }
  const edges = [];
  const at = section('Edges');
  if (at === -1) problems.push('no ## Edges section');
  else {
    for (let i = at + 1; i < lines.length && !lines[i].startsWith('## '); i += 1) {
      if (!lines[i].startsWith('- [link ')) continue;
      const m = EDGE_LINE.exec(lines[i]);
      if (!m) { problems.push(`Edges line ${i + 1} is unreadable`); continue; }
      edges.push({ link: m[1], src: m[2], phrase: m[3], tgt: m[4], status: m[5], where: m[6], resolution: m[7].trim(), _line: i });
    }
  }
  const pub = section('Published');
  const p = pub === -1 ? { ok: false, rows: [] } : tableUnder(lines, pub, PUBLISHED_COLUMNS);
  if (!p.ok) problems.push(`## Published needs the table ${headerLine(PUBLISHED_COLUMNS)}`);
  const published = [];
  for (const r of p.rows) {
    if (r.cells.length !== PUBLISHED_COLUMNS.length) { problems.push(`Published line ${r.line + 1}: ${r.cells.length} cell(s), expected ${PUBLISHED_COLUMNS.length}`); continue; }
    published.push({ key: r.cells[0], id: r.cells[1], row: r.cells[2], dn: r.cells[3], _line: r.line });
  }
  const v = (f) => header.get(f)?.value ?? '';
  const slice = SLICE_LINE.exec(v('Slice'));
  return {
    text, lines, problems, header, v, rows, edges, published, publishedOk: p.ok && published.length === p.rows.length,
    publishedRaw: pub === -1 ? null : lines.slice(pub).join('\n'), publishedEnd: p.end ?? null, publishedHead: p.head ?? null,
    slice: title?.[1] ?? '', rootId: slice?.[2] ?? '',
  };
}

function renderStage(s) {
  const lines = [
    `# Adoption stage: ${s.slice}`,
    `**Project:** ${s.project}`,
    `**Slice:** ${s.slice} · id ${s.rootId} · ${s.rootType} · ${s.rootStatus} · updated ${s.rootUpdated || NONE}`,
    `**Staged on:** ${s.on} · read complete · ${s.count} children · ${s.targets} link targets`,
    `**Epic field:** ${s.epicField}`,
    s.localEpic ?? `**Local Epic:** ${NONE}`,
    s.newEpic ?? `**New Epic:** ${NONE}`,
    `**Moved since last stage:** ${s.moved.length ? s.moved.join(', ') : NONE}`,
    s.publishedLine ?? `**Published:** ${NONE}`,
    '',
    '## Candidates',
    headerLine(COLUMNS),
    separator(COLUMNS),
    ...s.rows.map((r) => renderRow(COLUMNS.map((c) => r[c]))),
    '',
    '## Edges',
    ...(s.edges.length ? s.edges.map(edgeLine) : ['none']),
    '',
  ];
  return `${lines.join('\n')}\n${s.publishedRaw ?? EMPTY_PUBLISHED}`;
}

// ---------------------------------------------------------------------------------------------
// Shared guards
// ---------------------------------------------------------------------------------------------

/**
 * null when `rel` (under `root`) may be written: its nearest existing ancestor resolves inside the
 * real root and no path component below `.agents/` is a symlink; else the refusal.
 */
export function contained(root, rel) {
  const base = path.resolve(root);
  const abs = path.resolve(base, rel);
  const lexical = path.relative(base, abs);
  const bad = `${rel} resolves outside the repo`;
  if (!within(base, abs)) return bad;
  let head = abs;
  while (!fs.existsSync(head) && path.dirname(head) !== head) head = path.dirname(head);
  let realBase;
  let realHead;
  try { realBase = fs.realpathSync.native(base); realHead = fs.realpathSync.native(head); } catch { return bad; }
  if (!within(realBase, realHead)) return bad;
  let cur = base;
  let below = false;
  for (const part of lexical.split(path.sep)) {
    cur = path.join(cur, part);
    let st;
    try { st = fs.lstatSync(cur); } catch { break; }
    if (below && st.isSymbolicLink()) return bad;
    if (cur === path.join(base, '.agents')) below = true;
  }
  return null;
}
const mustContain = (root, rel) => { const why = contained(root, rel); if (why) usage(why); };

/** The adoption preconditions (spec §1): `{ problems }`, or with none the parsed backlog and adoption record. */
function preflight(root, cmd, { pending = false } = {}) {
  const owner = refuseUnlessLocal(root, `jira-adopt ${cmd}`);
  if (owner) return { problems: [owner] };
  const { md, epicFiles } = readBacklogFiles(path.join(root, '.agents', 'backlog.md'));
  if (md === null || md.trim() === '') return { problems: ['no .agents/backlog.md — adoption needs a new-format backlog (/setup:create-backlog)'] };
  const parsed = parseBacklog(md, { epicFiles });
  if (parsed.legacy) return { problems: [LEGACY_MESSAGE] };
  if (parsed.preScope) return { problems: [PRE_SCOPE_MESSAGE] };
  if (parsed.preDetail) return { problems: [PRE_DETAIL_MESSAGE] };
  if (parsed.problems.length) return { problems: [`.agents/backlog.md: ${parsed.problems[0]}`] };
  const adoption = readAdoption(root, parsed);
  if (!adoption.present) return { problems: ['no .agents/backlog/adoption.md — write the agreement first (.agents/reference/jira-adoption.md → The format)'] };
  if (adoption.problems.length) return { problems: [`adoption.md is invalid — ${adoption.problems[0]}`] };
  if (parsed.detail === 'full' && adoption.owners.criteria === 'local') {
    return { problems: ['detail full needs local criteria for every adopted Task — record criteria client, or adopt into a structure-detail backlog and detail it with /setup:create-backlog'] };
  }
  const busy = pending ? pendingUpdate(root) : null;
  if (busy) return { problems: [busy] };
  return { problems: [], parsed, adoption };
}

/** Jira key → the row id whose `Jira` cell it leads (Epic map, Task table), then `adoption.md` rows. */
export function planKeys(parsed, adoption) {
  const plan = new Map();
  for (const x of [...parsed.epics, ...parsed.tasks]) { const k = jiraKeyOf(x); if (k && !plan.has(k)) plan.set(k, x.id); }
  for (const [id, a] of adoption?.rows ?? []) if (!plan.has(a.key)) plan.set(a.key, id);
  return plan;
}

/** Every `*.md` of `<root>/<relDir>` (the receipts), parsed: `[{ name, rel, stage }]` in name order. */
export function receipts(root, relDir = ADOPTION_DIR) {
  const dir = path.join(root, relDir);
  if (!fs.existsSync(dir) || !fs.statSync(dir).isDirectory()) return [];
  return fs.readdirSync(dir).filter((n) => n.endsWith('.md') && fs.statSync(path.join(dir, n)).isFile()).sort()
    .map((n) => ({ name: n, rel: `${relDir}/${n}`, stage: parseStage(fs.readFileSync(path.join(dir, n), 'utf8')) }));
}
const ownPublished = (stage) => new Map(stage.published.filter((p) => TASK_ROW.test(p.row)).map((p) => [p.key, p]));

// ---------------------------------------------------------------------------------------------
// stage
// ---------------------------------------------------------------------------------------------

function cmdStage(a, root) {
  need(a, ['slice', 'types', 'state', 'on', 'out']);
  if (!a.page.length || a.groups.length) usage();
  if (!DATE.test(a.on)) usage('--on must be a date (YYYY-MM-DD)');
  const epicField = a['epic-field'] ?? 'parent';
  if (epicField !== 'parent' && epicField !== 'epic-link') usage('--epic-field is parent or epic-link');
  const slice = readJson(a.slice, 'slice');
  const sliceKey = String(slice?.key ?? '');
  if (!ISSUE_KEY.test(sliceKey)) usage(`slice ${a.slice} holds no issue key`);
  const outRel = `${ADOPTION_DIR}/${sliceKey}.md`;
  const out = path.join(root, outRel);
  if (path.resolve(a.out) !== out) usage(`--out must be ${outRel} (the slice key)`);
  mustContain(root, outRel);
  const types = typeIndex(readJson(a.types, 'types'));
  const state = readState(a.state);
  const read = issuesOf(a.page.map((p) => readJson(p, 'page')));
  const linkStatus = new Map(a.link.map((p) => readJson(p, 'link')).map((l) => [String(l?.key ?? ''), statusOf(l)]));
  const pre = preflight(root, 'stage', { pending: true });
  if (pre.problems.length) refuse(pre.problems);
  const unread = readProblem(state, read, { label: 'children', verb: 'staged', pron: 'their' });
  if (unread) refuse([unread]);
  const project = projectOfKey(sliceKey);
  const problems = [];
  const issues = uniqueByKey(read, problems);
  if (typeName(slice) !== 'Epic') problems.push(`slice root ${sliceKey} is not an Epic (${typeName(slice) || 'no type'})`);
  if (projectOf(slice) !== project) problems.push(`slice root ${sliceKey} is in project ${projectOf(slice) || '(none)'}, not ${project}`);
  for (const i of [slice, ...issues]) if (!idOf(i)) problems.push(`no immutable id — moved keys cannot be checked (${i?.key ?? '(no key)'})`);
  for (const i of issues) if (!types.has(typeName(i))) problems.push(`unresolved issue type ${typeName(i) || '(none)'}`);
  if (problems.length) refuse(problems);

  let old = null;
  if (fs.existsSync(out)) {
    old = parseStage(fs.readFileSync(out, 'utf8'));
    if (old.problems.length) refuse([`${outRel} is unreadable — ${old.problems[0]}; repair it or remove it first`]);
  }
  const oldById = new Map((old?.rows ?? []).map((r) => [r.Id, r]));
  // A published adopt row is an installed Task: its disposition stays `adopt` whatever the issue does next.
  const publishedIds = new Set((old?.published ?? []).filter((p) => TASK_ROW.test(p.row)).map((p) => p.id));
  const oldMoved = old ? old.v('Moved since last stage') : NONE;
  const moved = isNone(oldMoved) ? [] : oldMoved.split(', ').filter(Boolean);
  const renames = new Map();
  const rows = [];
  for (const i of issues) {
    const id = idOf(i);
    const rule = ruleOf(i, types);
    const prev = oldById.get(id);
    const r = {
      Key: String(i.key), Id: id, 'Jira type': typeName(i), 'Jira status': statusOf(i)?.name || NONE, Updated: updatedOf(i) || NONE,
      Rule: rule, Disposition: NONE, Task: NONE, Title: summaryOf(i), Epic: NONE, Type: NONE, Size: NONE, Scope: NONE,
      'Depends on': NONE, Node: NONE, Traces: NONE, Reason: NONE,
    };
    if (prev) {
      for (const c of AUTHOR) r[c] = prev[c];
      r.Task = prev.Task;
      if (prev.Key !== r.Key) { renames.set(prev.Key, r.Key); moved.push(`${prev.Key} → ${r.Key} (id ${id})`); }
      // A row the rules released (reopened, retyped) gets no stale rule disposition.
      if (rule === NONE && prev.Rule !== NONE) { r.Disposition = NONE; r.Reason = NONE; }
    }
    if (rule !== NONE && !publishedIds.has(id)) [r.Disposition, r.Reason] = prefill(i, rule);
    rows.push(r);
  }
  const live = new Set(issues.map(idOf));
  for (const prev of old?.rows ?? []) {
    if (live.has(prev.Id)) continue;
    rows.push(publishedIds.has(prev.Id) ? { ...prev, Rule: 'left the slice' } : { ...prev, Rule: 'left the slice', Disposition: 'outside', Reason: 'left the slice' });
  }
  for (const r of rows) if (!isNone(r['Depends on'])) r['Depends on'] = listCell(r['Depends on']).map((d) => renames.get(d) ?? d).join(', ');
  rows.sort((x, y) => byIdAsc(x.Id, y.Id));

  const byKey = new Map(issues.map((i) => [String(i.key), i]));
  const statusFor = (ref) => (ref.key === sliceKey ? statusOf(slice) : byKey.has(ref.key) ? statusOf(byKey.get(ref.key)) : linkStatus.get(ref.key) ?? ref.status);
  const oldEdges = new Map((old?.edges ?? []).map((e) => [e.link, e]));
  const edges = new Map();
  for (const i of issues) {
    if (ruleOf(i, types) !== NONE) continue;
    for (const l of linksOf(i)) {
      const e = edgeOf(i, l);
      if (!e || edges.has(e.link)) continue;
      const st = statusFor(e.tgt);
      const where = !st ? 'unreadable' : byKey.has(e.tgt.key) || e.tgt.key === sliceKey ? 'in the slice' : 'outside the slice';
      const prev = oldEdges.get(e.link)?.resolution;
      // An author's resolution survives; `resolved — Done` is the script's and follows the live target.
      const resolution = prev && !isNone(prev) && prev !== DONE_RESOLUTION ? prev : isDone(st) ? DONE_RESOLUTION : NONE;
      edges.set(e.link, { link: e.link, src: e.src.key, srcId: e.src.id, tgt: e.tgt.key, phrase: e.phrase, status: st?.name || NONE, where, resolution });
    }
  }
  const edgeList = [...edges.values()].sort((x, y) => byIdAsc(x.srcId, y.srcId) || byIdAsc(x.link, y.link));
  const targets = new Set(edgeList.flatMap((e) => [e.src, e.tgt]).filter((k) => !byKey.has(k) && k !== sliceKey));
  const text = renderStage({
    slice: sliceKey, project, rootId: idOf(slice), rootType: typeName(slice), rootStatus: statusOf(slice)?.name || NONE, rootUpdated: updatedOf(slice),
    on: a.on, count: issues.length, targets: targets.size, epicField,
    localEpic: old?.header.get('Local Epic').raw, newEpic: old?.header.get('New Epic').raw, moved,
    publishedLine: old?.header.get('Published').raw, rows, edges: edgeList, publishedRaw: old?.publishedRaw,
  });
  const refused = refuseUnlessLocal(root, 'jira-adopt stage');
  if (refused) refuse([refused]);
  writeAtomic(out, text);
  const byRule = rows.filter((r) => r.Rule !== NONE).length;
  console.log(`stage: ${issues.length} children · ${byRule} outside by rule · ${edgeList.length} edges → ${outRel}`);
}

// ---------------------------------------------------------------------------------------------
// check
// ---------------------------------------------------------------------------------------------

/** Every problem of a staging file against the backlog `parsed`; `counts` by disposition. */
function checkStage(stage, parsed) {
  const problems = [...stage.problems];
  const counts = { adopt: 0, outside: 0, duplicate: 0 };
  if (problems.length) return { problems, counts };
  const byKey = new Map();
  const ids = new Set();
  for (const r of stage.rows) {
    if (byKey.has(r.Key)) problems.push(`duplicate key ${r.Key}`); else byKey.set(r.Key, r);
    if (ids.has(r.Id)) problems.push(`duplicate id ${r.Id}`);
    ids.add(r.Id);
  }
  const adopt = stage.rows.filter((r) => r.Disposition === 'adopt');
  const adoptKeys = new Set(adopt.map((r) => r.Key));
  const published = ownPublished(stage);
  const liveTasks = new Set(parsed.tasks.filter((t) => !t.withdrawn).map((t) => t.id));
  for (const r of stage.rows) {
    const K = r.Key;
    const d = r.Disposition;
    if (isNone(d)) { problems.push(`${K}: no disposition — adopt, outside or duplicate <KEY>`); continue; }
    if (d === 'adopt') {
      counts.adopt += 1;
      // A rule that came after the publish (the issue closed, left the slice) is a fact, not a refusal.
      if (r.Rule !== NONE && published.get(K)?.id !== r.Id) { problems.push(`${K}: rule ${r.Rule} — cannot be adopted`); continue; }
      for (const cell of ['Title', 'Epic', 'Type', 'Size', 'Scope']) {
        if (isNone(r[cell])) problems.push(`${K}: ${cell} missing`);
        else if (ALLOWED[cell] && !ALLOWED[cell].includes(r[cell])) problems.push(`${K}: ${cell} ${r[cell]} not in ${ALLOWED[cell].join('/')}`);
      }
      if (!isNone(r.Title) && RESERVED_TITLE.test(r.Title)) problems.push(`${K}: title carries a reserved marker — give a local title`);
      for (const dep of listCell(r['Depends on'])) {
        if (dep === K || (!liveTasks.has(dep) && !adoptKeys.has(dep))) problems.push(`${K}: Depends on ${dep} is neither a live Task nor an adopt row here`);
      }
    } else if (d === 'outside') {
      counts.outside += 1;
      if (isNone(r.Reason)) problems.push(`${K}: outside needs a reason`);
    } else if (DUPLICATE_DISPOSITION.test(d)) counts.duplicate += 1;
    else problems.push(`${K}: unknown disposition ${d} — adopt, outside or duplicate <KEY>`);
  }
  if (adopt.length) {
    const local = stage.v('Local Epic');
    const declared = stage.v('New Epic');
    const ok = EPIC_ROW.test(local)
      ? parsed.epics.some((e) => e.id === local) && isNone(declared) && adopt.every((r) => r.Epic === local)
      : local === 'new' && NEW_EPIC.test(declared) && adopt.every((r) => r.Epic === 'new');
    if (!ok) problems.push("Epic: mixed or incomplete — **Local Epic:** E<n> (an Epic of the backlog, every adopt row's Epic, **New Epic:** —) or new (**New Epic:** <title> · Outcome: … · Key assumption: …, every adopt row's Epic new)");
  }
  const links = new Set();
  for (const e of stage.edges) {
    if (links.has(e.link)) problems.push(`duplicate edge link ${e.link}`);
    links.add(e.link);
    if (!isNone(e.resolution)) continue;
    const s = adoptKeys.has(e.src);
    const t = adoptKeys.has(e.tgt);
    if (!s && !t) continue;
    if (s && t && listCell(byKey.get(e.src)['Depends on']).includes(e.tgt)) continue;
    problems.push(`unresolved edge: ${e.src} ${e.phrase} ${e.tgt}`);
  }
  return { problems, counts };
}

function cmdCheck(a, root) {
  need(a, ['stage']);
  const stage = parseStage(readText(a.stage, 'stage'));
  const pre = preflight(root, 'check');
  if (pre.problems.length) refuse(pre.problems);
  const { problems, counts } = checkStage(stage, pre.parsed);
  if (problems.length) refuse(problems);
  console.log(`check: clean — ${counts.adopt} adopt · ${counts.outside} outside · ${counts.duplicate} duplicate`);
}

// ---------------------------------------------------------------------------------------------
// keys
// ---------------------------------------------------------------------------------------------

/** The reads verify needs: `{ project, epicField, fields, batches, context }`. */
function keysOf(stage, parsed) {
  const P = stage.v('Project');
  const published = ownPublished(stage);
  const adopt = new Set(stage.rows.filter((r) => r.Disposition === 'adopt').map((r) => r.Key));
  const list = [stage.slice, ...[...adopt].filter((k) => !published.has(k))];
  const context = {};
  for (const e of stage.edges) {
    if (!adopt.has(e.src) && !adopt.has(e.tgt)) continue;
    for (const k of [e.src, e.tgt]) {
      if (projectOfKey(k) === P) list.push(k);
      else (context[projectOfKey(k)] ??= new Set()).add(k);
    }
  }
  if (parsed) list.push(...[...planKeys(parsed, null).keys()].filter((k) => projectOfKey(k) === P));
  const keys = [...new Set(list)];
  const batches = [];
  for (let i = 0; i < keys.length; i += 50) batches.push(keys.slice(i, i + 50));
  return {
    project: P, epicField: stage.v('Epic field'), fields: FIELDS, batches,
    context: Object.fromEntries(Object.entries(context).sort(([x], [y]) => byIdAsc(x, y)).map(([p, s]) => [p, [...s].sort(byIdAsc)])),
  };
}

function cmdKeys(a, root) {
  need(a, ['stage']);
  const stage = parseStage(readText(a.stage, 'stage'));
  if (stage.problems.length) refuse(stage.problems);
  const { md, epicFiles } = readBacklogFiles(path.join(root, '.agents', 'backlog.md'));
  const parsed = md ? parseBacklog(md, { epicFiles }) : null;
  const ok = parsed && !parsed.legacy && !parsed.preScope && !parsed.preDetail;
  console.log(JSON.stringify(keysOf(stage, ok ? parsed : null)));
}

// ---------------------------------------------------------------------------------------------
// verify
// ---------------------------------------------------------------------------------------------

function cmdVerify(a, root) {
  need(a, ['stage', 'types', 'out']);
  if (a.page.length || a.link.length) usage();
  if (path.resolve(a.out) !== path.join(root, VERIFIED_REL)) usage(`--out must be ${VERIFIED_REL}`);
  mustContain(root, VERIFIED_REL);
  const groups = a.groups.map((g) => {
    if (!g.pages.length) usage();
    return { ...g, st: readState(g.state), issues: issuesOf(g.pages.map((p) => readJson(p, 'page'))) };
  });
  const batches = groups.filter((g) => g.kind === 'batch');
  const members = groups.filter((g) => g.kind === 'members');
  const contexts = groups.filter((g) => g.kind === 'context');
  if (!batches.length || members.length !== 1) usage();
  const stageBytes = readBytes(a.stage, 'stage');
  const stage = parseStage(stageBytes.toString('utf8'));
  const types = typeIndex(readJson(a.types, 'types'));
  const pre = preflight(root, 'verify', { pending: true });
  if (pre.problems.length) refuse(pre.problems);
  const checked = checkStage(stage, pre.parsed);
  if (checked.problems.length) refuse(checked.problems.map((p) => `run check first: ${p}`));

  const labelled = [...batches.map((g, n) => [g, `batch ${n + 1}`]), [members[0], 'slice'], ...contexts.map((g, n) => [g, `context ${n + 1}`])];
  const unread = labelled.map(([g, label]) => readProblem(g.st, g.issues, { label, verb: 'verified' })).filter(Boolean);
  const want = keysOf(stage, pre.parsed).context;
  const ctxKeys = new Set(contexts.flatMap((g) => g.st.keys));
  for (const k of Object.values(want).flat()) if (!ctxKeys.has(k)) unread.push(`context read misses ${k} — nothing verified`);
  if (unread.length) refuse(unread);

  const refusals = [];
  const reported = [];
  // Identity (id ↔ key, type, status, project) from the batches only; membership from the members read only.
  const byKey = new Map();
  const byId = new Map();
  for (const i of batches.flatMap((g) => g.issues)) {
    const k = String(i.key);
    const id = idOf(i);
    if (byKey.has(k) && idOf(byKey.get(k)) !== id) refusals.push(`conflicting identity ${k}`);
    if (!byKey.has(k)) byKey.set(k, i);
    if (!byId.has(id)) byId.set(id, []);
    byId.get(id).push(i);
  }
  const lookup = (id, key) => { const l = byId.get(id) ?? []; return l.find((i) => i.key === key) ?? l[0] ?? null; };
  const ctxByKey = new Map(contexts.flatMap((g) => g.issues).map((i) => [String(i.key), i]));
  const P = stage.v('Project');
  const memberIds = new Set(members[0].issues.map(idOf));
  if (stage.v('Epic field') === 'parent') {
    for (const i of members[0].issues) {
      const p = parentOf(i);
      if (String(p?.id ?? '') !== stage.rootId) refusals.push(`members read is not the slice: ${i.key} under ${p?.key ?? '(no parent)'}`);
    }
  } else reported.push('membership by query only (epic-link)');

  const root0 = lookup(stage.rootId, stage.slice);
  if (!root0) refusals.push(`not found: ${stage.slice}`);
  else if (root0.key !== stage.slice) refusals.push(`moved: ${stage.slice} → ${root0.key} — rerun /jira adopt`);
  else if (typeName(root0) !== 'Epic') refusals.push(`slice root ${stage.slice} is no longer an Epic (${typeName(root0)})`);
  else if (projectOf(root0) !== P) refusals.push(`${stage.slice} moved to project ${projectOf(root0)}`);
  if (root0 && isDone(statusOf(root0))) reported.push(`slice Epic ${stage.slice} is Done in Jira`);

  const stagedIds = new Set(stage.rows.map((r) => r.Id));
  for (const i of members[0].issues) if (!stagedIds.has(idOf(i))) refusals.push(`stage incomplete: ${i.key} — rerun /jira adopt`);

  // A published adopt row is settled only when its whole tuple agrees; then replay is a no-op.
  const own = ownPublished(stage);
  const epicBinding = stage.published.find((p) => EPIC_ROW.test(p.row) && p.key === stage.slice);
  const installed = new Map(pre.parsed.tasks.map((t) => [t.id, t]));
  const adoptRows = stage.rows.filter((r) => r.Disposition === 'adopt');
  const pending = [];
  const settledBy = new Set();
  for (const r of adoptRows) {
    const p = own.get(r.Key);
    if (!p) { pending.push(r); continue; }
    const missing = [];
    if (p.id !== r.Id) missing.push(`its Id ${p.id} is not the staged id ${r.Id}`);
    if (jiraKeyOf(installed.get(p.row)) !== r.Key) missing.push(`${p.row} is not in the Task table with Jira ${r.Key}`);
    if (pre.adoption.rows.get(p.row)?.key !== r.Key) missing.push(`adoption.md does not bind ${p.row} to ${r.Key}`);
    const epic = epicBinding && pre.parsed.epics.find((e) => e.id === epicBinding.row);
    if (!epic || jiraKeyOf(epic) !== stage.slice) missing.push(`the slice Epic binding of ${stage.slice} does not match the Epic map`);
    if (missing.length) refusals.push(`inconsistent receipt ${r.Key} — ${missing.join('; ')}; repair the receipt or the backlog first`);
    else { reported.push(`already adopted ${r.Key} (${p.row})`); settledBy.add(p.dn); }
  }
  const pendingKeys = new Set(pending.map((r) => r.Key));
  const adoptById = new Map(pending.map((r) => [r.Id, r.Key]));
  const verified = [];
  for (const r of pending) {
    const same = byKey.get(r.Key);
    if (same && idOf(same) !== r.Id) { refusals.push(`identity changed: ${r.Key} (${r.Id} → ${idOf(same)}) — rerun /jira adopt`); continue; }
    const i = lookup(r.Id, r.Key);
    if (!i) { refusals.push(`not found: ${r.Key}`); continue; }
    if (i.key !== r.Key) { refusals.push(`moved: ${r.Key} → ${i.key} — rerun /jira adopt`); continue; }
    const rule = ruleOf(i, types);
    let why = null;
    if (projectOf(i) !== P) why = `${r.Key} moved to project ${projectOf(i)}`;
    else if (!memberIds.has(r.Id)) why = `left the slice: ${r.Key} now under ${parentOf(i)?.key ?? '(no parent)'}`;
    else if (rule !== NONE && rule !== 'done') why = `${r.Key} is now ${rule} — rerun /jira adopt`;
    else if (isDone(statusOf(i))) why = `${r.Key} is Done`;
    else if (!localStatus(statusOf(i))) why = `unmapped status ${statusOf(i)?.name || '(none)'} for ${r.Key}`;
    if (why) { refusals.push(why); continue; }
    const changed = updatedOf(i) !== r.Updated;
    if (changed) reported.push(`changed since staging: ${r.Key} (${r.Updated} → ${updatedOf(i)})`);
    verified.push({ key: r.Key, id: r.Id, status: statusOf(i).name, local_status: localStatus(statusOf(i)), updated: updatedOf(i), changed });
  }

  // Edges: every link of an adopt child staged, unchanged; a script `resolved — Done` still Done.
  const staged = new Map(stage.edges.map((e) => [e.link, e]));
  for (const r of pending) {
    const i = byKey.get(r.Key);
    if (!i || idOf(i) !== r.Id) continue;
    for (const l of linksOf(i)) {
      const e = edgeOf(i, l);
      if (!e) continue;
      const s = staged.get(e.link);
      if (!s) refusals.push(`stage incomplete: link ${e.link} — rerun /jira adopt`);
      else if (s.src !== e.src.key || s.tgt !== e.tgt.key) refusals.push(`edge ${e.link} changed — rerun /jira adopt`);
    }
  }
  for (const e of stage.edges) {
    if (e.resolution !== DONE_RESOLUTION || (!pendingKeys.has(e.src) && !pendingKeys.has(e.tgt))) continue;
    const t = byKey.get(e.tgt) ?? ctxByKey.get(e.tgt);
    if (!t) refusals.push(`edge ${e.link}: ${e.tgt} was not read — read every key jira-adopt.mjs keys lists`);
    else if (!isDone(statusOf(t))) refusals.push(`edge ${e.link}: ${e.tgt} reopened — rerun /jira adopt`);
  }

  // Uniqueness against the plan, and the existing bindings' identity.
  const plan = planKeys(pre.parsed, pre.adoption);
  for (const r of pending) if (plan.has(r.Key)) refusals.push(`already in the plan: ${r.Key} (${plan.get(r.Key)})`);
  const movedBinding = (adoptKey, bound, row) => `${adoptKey} is ${bound}, already bound to ${row} — a moved key; rebinding is #470`;
  for (const [k, row] of plan) {
    if (projectOfKey(k) !== P) continue;
    const i = byKey.get(k);
    if (!i) { refusals.push(`unresolved identity ${k} — not returned under its key (moved, deleted or no permission)`); continue; }
    const adoptKey = adoptById.get(idOf(i));
    if (adoptKey && adoptKey !== k) refusals.push(movedBinding(adoptKey, k, row));
  }
  for (const rc of receipts(root)) {
    if (!rc.stage.publishedOk) { refusals.push(`unreadable receipt ${rc.rel}`); continue; }
    for (const p of rc.stage.published) {
      const adoptKey = adoptById.get(p.id);
      if (adoptKey && adoptKey !== p.key) refusals.push(movedBinding(adoptKey, p.key, p.row));
      // The slice Epic itself, published before under another key (it moved project).
      else if (EPIC_ROW.test(p.row) && p.id === stage.rootId && p.key !== stage.slice) refusals.push(movedBinding(stage.slice, p.key, p.row));
    }
  }

  for (const line of reported) console.log(line);
  if (refusals.length) refuse(refusals);
  const result = {
    v: 1, stage: relPosix(root, path.resolve(a.stage)), stage_sha256: sha256(stageBytes), project: P,
    root: { key: stage.slice, id: stage.rootId, status: statusOf(root0)?.name ?? '' },
    inventory: stage.rows.map((r) => ({ key: r.Key, id: r.Id, disposition: r.Disposition })),
    edges: stage.edges.map((e) => ({ link: e.link, source: e.src, target: e.tgt, resolution: e.resolution })),
    adopt: verified, reported,
  };
  writeAtomic(path.join(root, VERIFIED_REL), `${JSON.stringify(result, null, 2)}\n`);
  if (verified.length) console.log(`verify: ${verified.length} adopt verified`);
  else if (adoptRows.length) console.log(`nothing to adopt — every adopt row is published (${[...settledBy].sort(byIdAsc).join(', ')})`);
  else console.log('nothing to adopt — no adopt row in the staging file');
}

// ---------------------------------------------------------------------------------------------
// build
// ---------------------------------------------------------------------------------------------

/** The first key (or link id) where the stage and the verified result disagree, else null. */
function stageDiff(stage, verified) {
  const inv = new Map((verified.inventory ?? []).map((x) => [x.key, x]));
  for (const r of stage.rows) {
    const x = inv.get(r.Key);
    if (!x || x.id !== r.Id || x.disposition !== r.Disposition) return r.Key;
  }
  const keys = new Set(stage.rows.map((r) => r.Key));
  for (const k of inv.keys()) if (!keys.has(k)) return k;
  const edges = new Map((verified.edges ?? []).map((e) => [e.link, e]));
  for (const e of stage.edges) {
    const x = edges.get(e.link);
    if (!x || x.source !== e.src || x.target !== e.tgt || x.resolution !== e.resolution) return e.link;
  }
  const links = new Set(stage.edges.map((e) => e.link));
  for (const l of edges.keys()) if (!links.has(l)) return l;
  return null;
}

/** `line` (a table row) with the cells `set` ({ index: value }) replaced. */
function withCells(line, set) {
  const c = splitCells(line);
  for (const [k, v] of Object.entries(set)) c[k] = v;
  return `| ${c.join(' | ')} |`;
}

function cmdBuild(a, root) {
  need(a, ['stage', 'verified', 'candidate', 'on', 'dn']);
  if (a.page.length || a.groups.length) usage();
  if (!DATE.test(a.on)) usage('--on must be a date (YYYY-MM-DD)');
  if (!/^D-\d+$/.test(a.dn)) usage('--dn must be a decision id (D-<n>)');
  const dir = path.resolve(a.candidate);
  if (dir !== path.join(root, PENDING)) usage(`--candidate must be ${PENDING}`);
  if (overlapsInstalledBacklog(root, dir)) usage('--candidate overlaps the installed backlog');
  const stageBytes = readBytes(a.stage, 'stage');
  const stageText = stageBytes.toString('utf8');
  const stage = parseStage(stageText);
  if (!ISSUE_KEY.test(stage.slice)) usage(`stage ${a.stage} is no staging file (# Adoption stage: <KEY>)`);
  const K = stage.slice;
  const rel = { backlog: `${PENDING}/backlog.md`, adoption: `${PENDING}/backlog/adoption.md`, receipt: `${PENDING}/backlog/adoption/${K}.md` };
  for (const r of Object.values(rel)) mustContain(root, r);
  if (!fs.existsSync(path.join(root, rel.backlog))) usage('candidate set missing — copy the backlog set first (Phase 6)');
  const verified = readJson(a.verified, 'verified result');
  const pre = preflight(root, 'build');
  if (pre.problems.length) refuse(pre.problems);
  if (stage.problems.length) refuse(stage.problems);
  if (sha256(stageBytes) !== verified?.stage_sha256) refuse([`staging file changed since verify — run verify again (delete ${PENDING}/ first)`]);
  const diff = stageDiff(stage, verified);
  if (diff) refuse([`stage and verified result differ: ${diff}`]);
  const own = ownPublished(stage);
  const adopt = stage.rows.filter((r) => r.Disposition === 'adopt' && !own.has(r.Key));
  const vAdopt = new Map((verified.adopt ?? []).map((x) => [x.key, x]));
  for (const r of adopt) if (vAdopt.get(r.Key)?.id !== r.Id) refuse([`stage and verified result differ: ${r.Key}`]);
  for (const k of vAdopt.keys()) if (!adopt.some((r) => r.Key === k)) refuse([`stage and verified result differ: ${k}`]);
  if (!adopt.length) refuse(['nothing to adopt — every adopt row is published']);

  const receiptPath = path.join(root, rel.receipt);
  if (fs.existsSync(receiptPath) && parseStage(fs.readFileSync(receiptPath, 'utf8')).v('Published').split(', ').includes(a.dn)) {
    refuse(['candidate already built — rebuild from a fresh copy']);
  }
  const candDir = path.join(root, PENDING);
  const { md, epicFiles } = readBacklogFiles(path.join(candDir, 'backlog.md'), path.join(candDir, 'backlog'));
  const cand = parseBacklog(md, { epicFiles });
  if (cand.legacy || cand.preScope || cand.preDetail || cand.problems.length) refuse([`candidate backlog.md is not a new-format backlog${cand.problems.length ? ` — ${cand.problems[0]}` : ''}`]);

  // The Epic mapping first.
  const local = stage.v('Local Epic');
  let epicId;
  let declared = null;
  if (EPIC_ROW.test(local)) {
    const e = cand.epics.find((x) => x.id === local);
    if (!e) refuse([`${local} is not in the candidate Epic map`]);
    if (e.jira && jiraKeyOf(e) !== K) refuse([`${local} is bound to ${jiraKeyOf(e) ?? e.jira}, not ${K}`]);
    epicId = local;
  } else if (local === 'new') {
    const m = NEW_EPIC.exec(stage.v('New Epic'));
    if (!m) refuse(['Epic: mixed or incomplete — run jira-adopt.mjs check']);
    // A later batch of a slice whose first batch declared the Epic goes into that Epic.
    const bound = stage.published.find((p) => EPIC_ROW.test(p.row) && p.key === K && cand.epics.some((e) => e.id === p.row && jiraKeyOf(e) === K));
    if (bound) epicId = bound.row;
    else {
      epicId = nextEpicId(cand);
      declared = { title: m[1].trim(), outcome: m[2].trim(), assumption: m[3].trim() };
    }
  } else refuse(['Epic: mixed or incomplete — run jira-adopt.mjs check']);
  const other = cand.epics.find((x) => x.id !== epicId && jiraKeyOf(x) === K);
  if (other) refuse([`${K} already binds ${other.id}`]);

  const ids = nextTaskIds(cand, epicId, adopt.length);
  const taskOf = new Map(adopt.map((r, i) => [r.Key, ids[i]]));
  // A dependency on an adopt row published by an earlier batch names that row's Task.
  const depOf = (d) => taskOf.get(d) ?? own.get(d)?.row ?? d;

  // Task rows, in the candidate's own column order, after the Epic's last row.
  let lines = md.split('\n');
  const taskTable = findTaskTable(parseTables(md));
  const value = (r) => ({
    ID: taskOf.get(r.Key), Epic: epicId, Task: r.Title.replace(/\|/g, '\\|'), Type: r.Type, Size: r.Size, Pts: String(SIZE_POINTS[r.Size]),
    'Depends on': listCell(r['Depends on']).map(depOf).join(', ') || NONE,
    Scope: r.Scope, Node: r.Node, Traces: r.Traces, Status: vAdopt.get(r.Key).local_status, Jira: r.Key, Ref: NONE,
  });
  const newRows = adopt.map((r) => { const v = value(r); return `| ${taskTable.header.map((h) => (isNone(v[h]) ? NONE : v[h])).join(' | ')} |`; });
  const epicRows = taskTable.rows.filter((r) => cleanId(r.Epic) === epicId);
  const last = epicRows.length ? epicRows[epicRows.length - 1] : taskTable.rows[taskTable.rows.length - 1];
  lines.splice(last ? last._line : taskTable.line + 1, 0, ...newRows);

  // The Epic map: a declared Epic before `Quality & upkeep` (it stays last); then the binding and Pts.
  const epicTable = () => findEpicTable(parseTables(lines.join('\n')));
  if (declared) {
    const t = epicTable();
    const v = { Epic: epicId, Title: declared.title, Outcome: declared.outcome, 'Key assumption': declared.assumption, Pts: '0', 'Depends on': NONE, Jira: K };
    const quality = t.rows.find((r) => /^quality & upkeep$/i.test(cleanId(r.Title)));
    const at = quality ? quality._line - 1 : t.rows.length ? t.rows[t.rows.length - 1]._line : t.line + 1;
    lines.splice(at, 0, `| ${t.header.map((h) => v[h] ?? NONE).join(' | ')} |`);
  }
  const parsedNow = parseBacklog(lines.join('\n'));
  const t = epicTable();
  const row = t.rows.find((r) => cleanId(r.Epic) === epicId);
  const pts = parsedNow.tasks.filter((x) => x.epic === epicId && SIZE_POINTS[x.size] !== undefined).reduce((s, x) => s + SIZE_POINTS[x.size], 0);
  lines[row._line - 1] = withCells(lines[row._line - 1], { [t.header.indexOf('Pts')]: String(pts), [t.header.indexOf('Jira')]: K });
  const backlogOut = lines.join('\n');

  // Epic file: a heading and a Summary line per new Task (never a Goal, scope line or criterion).
  const blocks = adopt.map((r) => `\n## ${taskOf.get(r.Key)} — ${r.Title}\n**Summary:** ${r.Title}\n`).join('');
  const existing = epicFiles.find((f) => epicOfFile(f.name) === epicId);
  const epicName = existing?.name ?? epicFileName(epicId, declared?.title ?? epicId);
  const epicRel = `${PENDING}/backlog/${epicName}`;
  mustContain(root, epicRel);
  const epicBase = existing ? (existing.text.endsWith('\n') ? existing.text : `${existing.text}\n`) : `# ${epicId} — ${declared.title}\n`;
  const epicOut = `${epicBase}${blocks}`;

  // adoption.md: the installed record plus one row per adopted Task after its table's last row.
  const adoptionLines = fs.readFileSync(path.join(root, ADOPTION_FILE), 'utf8').split('\n');
  adoptionLines.splice(adoptedRowsSpan(adoptionLines).end, 0, ...adopt.map((r) => `| ${taskOf.get(r.Key)} | ${r.Key} | ${a.on} |`));
  const adoptionOut = adoptionLines.join('\n');

  // The receipt: Task cells, the new bindings, `**Published:**`.
  const rl = stageText.split('\n');
  for (const r of adopt) rl[r._line] = renderRow(COLUMNS.map((c) => (c === 'Task' ? taskOf.get(r.Key) : r[c])));
  const binding = adopt.map((r) => [r.Key, r.Id, taskOf.get(r.Key)]);
  if (!stage.published.some((p) => p.key === K && p.row === epicId)) binding.push([K, stage.rootId, epicId]);
  rl.splice(stage.publishedEnd, 0, ...binding.map((b) => renderRow([...b, a.dn])));
  const pubLine = stage.header.get('Published');
  rl[pubLine.line] = `**Published:** ${isNone(pubLine.value) ? a.dn : `${pubLine.value}, ${a.dn}`}`;
  const receiptOut = rl.join('\n');

  // Reconcile the rendered receipt with the verified result before anything is written.
  const back = parseStage(receiptOut);
  const again = stageDiff(back, verified);
  if (back.problems.length || again) refuse([`stage and verified result differ: ${again ?? back.problems[0]}`]);
  const fresh = back.published.filter((p) => p.dn === a.dn);
  const expected = binding.map(([key, id, r]) => `${key}|${id}|${r}`);
  const got = fresh.map((p) => `${p.key}|${p.id}|${p.row}`);
  const stray = got.find((x) => !expected.includes(x)) ?? expected.find((x) => !got.includes(x));
  if (stray) refuse([`stage and verified result differ: ${stray.split('|')[0]}`]);

  const notes = auditGaps(parseBacklog(backlogOut).tasks.filter((x) => !x.withdrawn))
    .map((g) => `note: closing audit ${g.id} [${g.marker}] — add ${g.missing.join(', ')} to Depends on (Phase 3)`);
  writeAtomic(path.join(root, rel.backlog), backlogOut);
  writeAtomic(path.join(root, epicRel), epicOut);
  writeAtomic(path.join(root, rel.adoption), adoptionOut);
  writeAtomic(receiptPath, receiptOut);
  for (const line of notes) console.log(line);
  console.log(`build: ${ids.length} Task(s) added (${ids.join(', ')}), ${epicId} bound to ${K}`);
}

// ---------------------------------------------------------------------------------------------
// bound
// ---------------------------------------------------------------------------------------------

function cmdBound(a, root) {
  if (!a.json || a.page.length || a.groups.length) usage();
  const tasks = [];
  const epics = [];
  for (const rc of receipts(root)) {
    if (!rc.stage.publishedOk) refuse([`unreadable receipt ${rc.rel}`]);
    for (const p of rc.stage.published) {
      if (TASK_ROW.test(p.row)) tasks.push({ key: p.key, id: p.id, task: p.row });
      else if (EPIC_ROW.test(p.row)) epics.push({ key: p.key, id: p.id, epic: p.row });
    }
  }
  const byKey = (x, y) => byIdAsc(x.key, y.key);
  console.log(JSON.stringify({ tasks: tasks.sort(byKey), epics: epics.sort(byKey) }));
}

// ---------------------------------------------------------------------------------------------
// CLI
// ---------------------------------------------------------------------------------------------

const COMMANDS = { stage: cmdStage, check: cmdCheck, keys: cmdKeys, verify: cmdVerify, build: cmdBuild, bound: cmdBound };

export function main(argv = process.argv.slice(2)) {
  try {
    if (argv.includes('--help')) usage();
    const a = parseArgs(argv);
    const cmd = COMMANDS[a.cmd];
    if (!cmd) usage();
    cmd(a, path.resolve(a.root ?? process.cwd()));
    return 0;
  } catch (err) {
    if (!(err instanceof Exit)) throw err;
    for (const line of err.lines) console.error(`jira-adopt: ${line}`);
    return err.code;
  }
}

if (process.argv[1] && fs.realpathSync(process.argv[1]) === fs.realpathSync(fileURLToPath(import.meta.url))) {
  try {
    process.exitCode = main();
  } catch (err) {
    console.error(`jira-adopt: ${err.message}`);
    process.exitCode = 1;
  }
}
