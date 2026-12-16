// Validator + generator for `.agents/backlog.md` (Epics + Tasks), its Epic files
// (`.agents/backlog/E<n>-<slug>.md` — per-Task Summary / Goal / scope and acceptance criteria) and
// `docs/map/system.yaml`. Owns every check a model must not self-grade: ids, DAG, sizes, trace
// coverage, system-tree integrity, Scope (CORE / MUST; a live COULD is retired) and its order, quality Tasks, regression markers and criterion tags, the `## Outside the dev backlog` rows, where each
// criterion lives, and the derived story map + Epic-file meta lines it writes back (`--write`).
// Scheduling lives in `delivery-plan.mjs`, not here. Also warns on a Task delivered by a done plan
// whose Status / Ref was never written back. `--candidate <dir>` validates `<dir>/PRD.md` +
// `<dir>/backlog.md` + `<dir>/backlog/E*.md`; `--fingerprint` prints the review hash of the backlog
// set; `--review-gate <command>` refuses a backlog without a fresh review baseline
// (`.agents/backlog/review-baseline.json`), which `--record-review` writes from a review run and
// `--review-snapshot` the inputs it is checked against; `--carry-capture` / `--carry-review` keep a
// fresh review fresh across a light write (a Status / Ref sync, a retag, a link — #531).
// `--mockups` prints the design set /check-backlog K13 reviews (the mockup dir + `**Mockups:**` ties).
// `.agents/backlog/adoption.md` records Jira work adopted into the backlog: each adopted row takes its
// criteria and description from their owner (contract: .agents/reference/jira-adoption.md, #468).
// Node builtins only — ships to every downstream (umbrella D4).
//
//   node .claude/lib/backlog-check.mjs [--root <dir>] [--prd <path>] [--write] [--json] [--system-only] [--candidate <dir>] [--fingerprint] [--review-gate <command> [--unchecked]] [--mockups [--dir <path>]] [--mapped]
//   node .claude/lib/backlog-check.mjs [--root <dir>] --review-snapshot [--dir <path>] --out <file>
//   node .claude/lib/backlog-check.mjs [--root <dir>] --record-review --mode <m> --scope <s> --verdict <v> --design <d> [--tasks <ids>] [--dir <path>] --snapshot <file> --by <command>
//   node .claude/lib/backlog-check.mjs [--root <dir>] --carry-capture --out <file>
//   node .claude/lib/backlog-check.mjs [--root <dir>] --carry-review --from <file> --kinds <csv> --tasks <ids> --by <command>
//   exit 0 = no errors · 1 = errors · 2 = usage / missing backlog or system.yaml

import { execFileSync } from 'node:child_process';
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseYaml } from './yaml-subset.mjs';
import { backlogIsPlan, insideInstalledBacklog, overlapsInstalledBacklog, planOwner, refuseUnlessLocal } from './plan-owner.mjs';

export const SIZE_POINTS = { M: 4, H: 8, XH: 16 };
const TASK_TYPES = new Set(['story', 'tech']);
const TASK_STATUSES = new Set(['TODO', 'WIP', 'DONE', 'BLOCKED']);
const NODE_KINDS = new Set(['trunk', 'branch', 'twig', 'leaf', 'root']);
const SUBDOMAINS = new Set(['core', 'supporting', 'generic']);
const CRITICALITIES = new Set(['critical', 'normal']);
const LINK_KINDS = new Set(['calls', 'events', 'acl', 'ohs', 'customer-supplier', 'conformist', 'realizedBy']);
const FORBIDDEN_SYSTEM_KEYS = new Set(['status', 'progress', 'done', 'completed']);

const TASK_ID = /^E\d+-\d+$/;
// The Jira key shape — one rule for the harness (#476, #478); shell, Python and prose sites state it literally.
// Unanchored; the project key may hold `_` after its first letter. ba-tasks.mjs builds its Target pattern from it.
export const JIRA_PROJECT_KEY_SOURCE = '[A-Z][A-Z0-9_]*';
export const JIRA_ISSUE_KEY_SOURCE = `${JIRA_PROJECT_KEY_SOURCE}-\\d+`;
const JIRA_KEY = new RegExp(`^${JIRA_ISSUE_KEY_SOURCE}`);
const EPIC_ID = /^E\d+$/;
const AC_ID = /^E\d+-\d+\.AC\d+$/;
export const SCOPES = ['CORE', 'MUST'];

/** The live Tasks whose Scope is still `COULD` (a withdrawn row keeps `COULD` as history). */
export const liveCould = (tasks) => tasks.filter((t) => !t.withdrawn && t.scope === 'COULD');

/**
 * The one error for every live Task whose Scope is still `COULD` (retired 2026-12-06, #525), or null.
 * A withdrawn row keeps `COULD` as history. Shared by the checker, the review gate and the migrator.
 */
export function couldRetiredError(tasks) {
  const ids = liveCould(tasks).map((t) => t.id);
  if (!ids.length) return null;
  const list = ids.length > 10 ? `${ids.slice(0, 10).join(', ')}, +${ids.length - 10}` : ids.join(', ');
  return `COULD is retired: ${list} — run /update-backlog (started Tasks become MUST; it asks in or out per Epic for the rest)`;
}

const INTERNAL_TOKEN = '[internal]';

/** One source line without its `[internal]` span (to the end of the line, prd-template.md), trailing whitespace dropped. */
export function stripInternal(line) {
  const at = line.indexOf(INTERNAL_TOKEN);
  return at === -1 ? line : line.slice(0, at).trimEnd();
}
export const NO_CORE_WARNING = 'no CORE Task — the delivery plan starts every session on day 0; mark the Tasks that must exist before parallel work';
// Quality Tasks — .claude/skills/backlog/quality-tasks.md (keep the two tables in step).
// `planned: false` marks a reminder-only marker: added by /check-backlog when an upkeep item is due, never required on a backlog, never counted.
// The `regression` kind is planned by `regressionChecks` (only with .claude/regression.json), never by the generic missing list.
export const QUALITY_MARKERS = {
  'audit:security': { kind: 'closing', command: '/audit-security', size: 'H', conditional: false, planned: true },
  'audit:seo-geo': { kind: 'closing', command: '/seo-geo-audit', size: 'H', conditional: true, planned: true },
  'audit:wcag': { kind: 'closing', command: '/wcag-audit', size: 'H', conditional: true, planned: true },
  'upkeep:architecture-review': { kind: 'recurring', command: '/architecture-review', size: 'M', conditional: false, planned: true },
  'upkeep:cleanup-workflow': { kind: 'recurring', command: '/maintain:cleanup-workflow', size: 'M', conditional: false, planned: true },
  'upkeep:refresh-brief': { kind: 'reminder', command: '/maintain:refresh-brief', size: 'M', conditional: false, planned: false },
  'regression:foundation': { kind: 'regression', command: '/setup:regression', size: 'H', sizes: ['H', 'XH'], conditional: false, planned: false },
  'regression:baseline': { kind: 'regression', command: '—', size: 'H', conditional: false, planned: false },
  'regression:smoke': { kind: 'regression', command: '—', size: 'M', conditional: false, planned: false },
};
export const QUALITY_CADENCE_POINTS = 160;
export const QUALITY_MIN_OCCURRENCES = 2;
const QUALITY_PREFIX = /^\[((?:audit|upkeep|regression):[a-z0-9-]+)\]/;
const QUALITY_TOKEN = /\[((?:audit|upkeep|regression):[a-z0-9-]+)\]/g;
const OCCURRENCE = /[—-]\s*occurrence\s+(\d+)\b/i;
const OUT_OF_SCOPE_HEADING = /^##\s+Consciously out of scope\b/i;
/** `{ marker, known, kind?, command?, size?, conditional?, occurrence }` for a Task cell that begins with a quality marker, else null. */
export function qualityMarker(title) {
  const m = QUALITY_PREFIX.exec(title ?? '');
  if (!m) return null;
  const occ = OCCURRENCE.exec(title);
  return { marker: m[1], known: Object.hasOwn(QUALITY_MARKERS, m[1]), ...(QUALITY_MARKERS[m[1]] ?? {}), occurrence: occ ? Number(occ[1]) : null };
}

// Regression tags on criteria — .claude/skills/backlog/quality-tasks.md → Regression.
export const REGRESSION_TAG_PREFIX = 'regression tag:';
const REGRESSION_TAG = /^\[reg (P[0-2])\]$/;
// Anything that reads as a tag (`[reg …]`, `[reg:P0]`, `[reg: P0]`, `[regression P0]`), but not the
// `[regression:<id>]` marker syntax and not a Markdown link label (`[regression report](…)` is prose).
const REGRESSION_TAG_TOKEN = /\[\s*(?:regression\b(?!:[a-z0-9-]+\])|reg\b)[^\]]*\](?!\()/gi;
const LEADING_REGRESSION_TAG = new RegExp(`^(?:${REGRESSION_TAG_TOKEN.source})\\s*`, 'i');

/** The text outside code spans, by the §7c step-5 rule: a run of N backticks is closed only by a run of exactly N; an unclosed run makes the rest a span. */
function outsideCodeSpans(s) {
  let out = '';
  let i = 0;
  const runEnd = (k) => { while (k < s.length && s[k] === '`') k++; return k; };
  while (i < s.length) {
    if (s[i] !== '`') { out += s[i++]; continue; }
    const open = runEnd(i);
    const len = open - i;
    let j = open;
    let close = -1;
    while (j < s.length) {
      if (s[j] !== '`') { j++; continue; }
      const k = runEnd(j);
      if (k - j === len) { close = k; break; }
      j = k;
    }
    if (close === -1) return out;
    out += ' ';
    i = close;
  }
  return out;
}

/**
 * The regression tag of one criterion text (after its id): `{ priority, problem, withdrawn }`.
 * `priority` is `P0`/`P1`/`P2` for a valid leading tag, else null; `problem` names a form error.
 */
export function regressionTag(text) {
  const stripped = String(text ?? '').replace(/^\s*[—–\-:.]?\s*/, '');
  if (isWithdrawnText(stripped)) return { priority: null, problem: null, withdrawn: true };
  const tokens = outsideCodeSpans(stripped).match(REGRESSION_TAG_TOKEN) ?? [];
  const result = (priority, problem) => ({ priority, problem, withdrawn: false });
  if (!tokens.length) return result(null, null);
  if (tokens.length > 1) return result(null, 'more than one regression tag');
  const [token] = tokens;
  const valid = REGRESSION_TAG.exec(token);
  if (!valid) return result(null, `malformed tag "${token}" — use [reg P0], [reg P1] or [reg P2]`);
  if (!stripped.startsWith(token)) return result(null, 'the tag must lead the criterion text');
  const rest = stripped.slice(token.length);
  if (rest.trim() === '') return result(null, 'a tag with no criterion text');
  // §7c step 4b strips the tag only before a space: glued to the text it would stay in the fingerprint.
  if (rest[0] !== ' ') return result(null, 'the tag must be followed by a space');
  return result(valid[1], null);
}

/** Regression adoption (`.claude/regression.json` exists) and the profile's `app_surface` (`unknown` when absent or unreadable). */
export function readRegressionState(root) {
  const adopted = fs.existsSync(path.join(root, '.claude', 'regression.json'));
  let surface = 'unknown';
  try {
    const value = JSON.parse(fs.readFileSync(path.join(root, '.claude', 'project-profile.json'), 'utf8')).app_surface;
    if (typeof value === 'string') surface = value;
  } catch { /* no or invalid profile → unknown */ }
  return { adopted, surface };
}

export const OUTSIDE_ID = /^X-\d+$/;
export const OUTSIDE_HEADING = /^##\s+Outside the dev backlog\b/;
export const PRE_SCOPE_MESSAGE = 'pre-Scope backlog (Wave / Slice columns) — run: node .claude/lib/backlog-migrate.mjs --write';
const INVENTORY_ID = /^(G|R|NFR|BR|A|Q|AD|FL|D)-\d+(\.A\d+)?$/;
const REGISTER_ID = /^(G|R|NFR)-\d+$/;
const BOLD_LIST_ID = /^\s*[-*]\s+\*\*([A-Za-z]+-\d+(?:\.A\d+)?)\*\*/;
const FLOW_HEADING = /^###\s+(FL-\d+)\b(.*)$/;
const DECISION_HEADING = /^###\s+(D-\d+)\s+[—-]/;
// A state marker counts only right after the `**ID** — ` prefix, so the same words inside a client
// `Quote:` stay content.
const STATE_MARKER = /^\s*[-*]\s+\*\*[A-Za-z]+-\d+(?:\.A\d+)?\*\*\s*[—-]\s*\((withdrawn|superseded by ([A-Z]+-\d+))(?:\s+per\s+(D-\d+))?\)/i;
const STATUS_SUPERSEDED = /^superseded by\s+([A-Z]+-\d+)(?:\s+per\s+(D-\d+))?$/i;
const STATUS_WITHDRAWN = /^withdrawn(?:\s+per\s+(D-\d+))?$/i;
const CHAIN_TOKEN = /^[a-z0-9]+(-[a-z0-9]+)*$/;
const SCOPE_REV = /\*\*Scope rev:\*\*\s*(v\d+\.\d+)/;
const PRD_CURRENT = /\*\*Current:\*\*\s*(v\d+\.\d+)/;
export const AC_SECTION_HEADING = /^##\s+Acceptance criteria\b/i;
export const AC_BLOCK_HEADING = /^###\s+(E\d+-\d+)\b/;
export const AC_DEFINITION = /^\s*[-*]\s+\*\*(E\d+-\d+\.AC[^*]*)\*\*/;
// Epic files (`.agents/backlog/E<n>-<slug>.md`): the one home of a Task's detail and criteria.
const DETAIL = /\*\*Detail:\*\*\s*(\S+)/;
const DETAILS = ['structure', 'full'];
const EPIC_FILE = /^(E\d+)-.+\.md$/;
const EPIC_HEADING = /^#\s+(E\d+)\b/;
const TASK_HEADING = /^##\s+(E\d+-\d+)\b(.*)$/;
const CRITERIA_HEADING = /^###\s+Acceptance criteria\b/i;
const DETAIL_LABELS = { summary: 'Summary', goal: 'Goal', inScope: 'In scope', outOfScope: 'Out of scope', mockups: 'Mockups', touches: 'Touches' };
const LABEL_LINE = new RegExp(`^\\*\\*(${Object.values(DETAIL_LABELS).join('|')}):\\*\\*\\s*(.*)$`);
const LABEL_KEY = Object.fromEntries(Object.entries(DETAIL_LABELS).map(([k, v]) => [v, k]));
// The shape of a generated meta line (`renderMeta`): anything else under a Task heading is content.
const META_LINE = /^> (Withdrawn · )?Size \S+ \(/;
export const EPIC_DIR = '.agents/backlog';
export const PRE_DETAIL_MESSAGE = 'acceptance criteria still in .agents/backlog.md — run: node .claude/lib/backlog-migrate.mjs --write';
export const LEGACY_MESSAGE = 'legacy WP backlog — regenerate with /setup:create-backlog to use Task checks';
// A PRD NFR row whose Requirement cell starts with this is a declared non-applicable characteristic.
const NFR_NOT_APPLICABLE = /^N\/A\b/;
const ARCHITECTURE_DRAFT = /^\*\*Status:\*\*\s*draft\b/im;

// ---------------------------------------------------------------------------------------------
// Markdown helpers
// ---------------------------------------------------------------------------------------------

export const splitCells = (line) => line.trim().replace(/^\|/, '').replace(/\|$/, '').split(/(?<!\\)\|/).map((c) => c.trim());
const isSeparator = (line) => /^\s*\|?\s*:?-{3,}/.test(line) && !/[^\s|:-]/.test(line);
export const cleanId = (cell) => (cell ?? '').replace(/[`*]/g, '').trim();
export const isNone = (cell) => { const c = cleanId(cell); return c === '' || c === '—' || c === '-'; };
export const listCell = (cell) => (isNone(cell) ? [] : cleanId(cell).split(',').map((s) => s.trim()).filter(Boolean));

const FENCE_OPEN = /^ {0,3}(`{3,}|~{3,})/;
const FENCE_CLOSE = /^ {0,3}(`{3,}|~{3,})\s*$/;
/**
 * A fenced-code tracker (CommonMark): fed one line at a time, returns true for a fence line or a
 * line inside a fence. A fence opens on ≥ 3 identical backticks or tildes after ≤ 3 spaces (a
 * backtick fence's info string holds no backtick) and closes only on the same character, at least as
 * many, and nothing but whitespace after. `scan.openedAt()` is the 1-based number (count of lines
 * fed) of the line that opened a still-open fence, else null.
 */
export function fenceScanner() {
  let open = null;
  let fed = 0;
  const scan = (line) => {
    fed += 1;
    if (open) {
      const c = FENCE_CLOSE.exec(line);
      if (c && c[1][0] === open.ch && c[1].length >= open.len) open = null;
      return true;
    }
    const o = FENCE_OPEN.exec(line);
    if (!o || (o[1][0] === '`' && line.slice(o[0].length).includes('`'))) return false;
    open = { ch: o[1][0], len: o[1].length, line: fed };
    return true;
  };
  scan.openedAt = () => open?.line ?? null;
  return scan;
}
/** Per line of `lines`: true when it is a fence line or inside a fenced code block. */
export const fenceMask = (lines) => { const scan = fenceScanner(); return lines.map((l) => scan(l)); };

/** Every pipe table in `md`: `{ header, rows }`, each row keyed by its header cell (plus `_line`). */
export function parseTables(md) {
  const lines = md.split(/\r?\n/);
  const tables = [];
  for (let i = 0; i + 1 < lines.length; i += 1) {
    if (!lines[i].trim().startsWith('|') || !isSeparator(lines[i + 1])) continue;
    const header = splitCells(lines[i]).map(cleanId);
    const rows = [];
    let j = i + 2;
    for (; j < lines.length && lines[j].trim().startsWith('|'); j += 1) {
      const cells = splitCells(lines[j]);
      const row = { _line: j + 1 };
      header.forEach((h, k) => { row[h] = cells[k] ?? ''; });
      rows.push(row);
    }
    tables.push({ header, rows, line: i + 1 });
    i = j - 1;
  }
  return tables;
}

const findTable = (tables, ...needed) => tables.find((t) => needed.every((h) => t.header.includes(h)));
/** The Task table is the one carrying these key columns — whatever else its header holds. */
export const findTaskTable = (tables) => findTable(tables, 'ID', 'Epic', 'Size', 'Pts');
/** The Epic map, located the same way. */
export const findEpicTable = (tables) => findTable(tables, 'Epic', 'Title', 'Pts');

// Every column the checker reads. A table located by its key columns must carry all of them — a
// renamed `Depends on` would otherwise silently turn every dependency into an empty list.
const EPIC_COLUMNS = ['Epic', 'Title', 'Outcome', 'Key assumption', 'Pts', 'Depends on', 'Jira'];
const TASK_COLUMNS = ['ID', 'Epic', 'Task', 'Type', 'Size', 'Pts', 'Depends on', 'Scope', 'Node', 'Traces', 'Status', 'Jira', 'Ref'];
export const OUTSIDE_COLUMNS = ['ID', 'Owner', 'Item', 'Needed by', 'Starts after', 'Traces', 'Notes'];
export const headerLine = (cols) => `| ${cols.join(' | ')} |`;

// ---------------------------------------------------------------------------------------------
// Backlog
// ---------------------------------------------------------------------------------------------

/**
 * The first table between the `## Outside the dev backlog` heading and the next `## ` heading;
 * `undefined` when the section holds none, `null` when there is no such heading.
 */
export function findOutsideTable(md, tables) {
  const lines = md.split(/\r?\n/);
  const start = lines.findIndex((l) => OUTSIDE_HEADING.test(l));
  if (start === -1) return null;
  let stop = lines.findIndex((l, i) => i > start && /^##\s/.test(l));
  if (stop === -1) stop = lines.length;
  // `line` is 1-based: the heading sits on line start + 1, the next heading on stop + 1.
  return tables.find((t) => t.line > start + 1 && t.line < stop + 1);
}

/**
 * Rows of `## Outside the dev backlog` (`Needed by` = the Tasks that need the item, `Starts after` =
 * the Tasks the item waits for), found by the section heading — never by columns. No heading →
 * `[]` (the section is optional); a heading whose first table lacks a column, or with no table
 * before the next `## ` heading, is a structural problem so a renamed column never reads as "no rows".
 */
function parseOutside(md, tables, requireTable) {
  const table = findOutsideTable(md, tables);
  if (table === null) return [];
  const found = requireTable('Outside the dev backlog table', table, OUTSIDE_COLUMNS);
  return (found?.rows ?? []).map((r) => ({
    id: cleanId(r.ID), owner: cleanId(r.Owner), item: cleanId(r.Item),
    neededBy: listCell(r['Needed by']), startsAfter: listCell(r['Starts after']), traces: listCell(r.Traces), line: r._line,
  // Only a wholly empty row is dropped: a filled row with a blank ID must fail the id check, not vanish.
  })).filter((x) => x.id !== '' || x.owner !== '' || x.item !== '' || x.neededBy.length || x.startsAfter.length || x.traces.length);
}

const acText = (line) => line.replace(AC_DEFINITION, '').replace(/^\s*[—-]\s*/, '').trim();
const EMPTY_DETAIL = () => ({ detail: null, details: new Map(), files: [] });

/** The id slug of an Epic file name (`E5-checkout-payment.md`): lowercase ASCII, ≤ 40 chars at a `-` boundary. */
export function epicSlug(title) {
  const slug = String(title ?? '').toLowerCase().replace(/ł/g, 'l').normalize('NFKD').replace(/[\u0300-\u036f]/g, '')
    .replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '');
  if (slug.length <= 40) return slug || 'epic';
  const cut = slug.slice(0, 41).lastIndexOf('-');
  return (cut > 0 ? slug.slice(0, cut) : slug.slice(0, 40)).replace(/-+$/, '') || 'epic';
}
export const epicFileName = (id, title) => `${id}-${epicSlug(title)}.md`;
/** The Epic id of an Epic file name (`E5-checkout.md` → `E5`), or null when the name is no Epic file. */
export const epicOfFile = (name) => EPIC_FILE.exec(name)?.[1] ?? null;

/**
 * One Epic file: its Task blocks (`## E<n>-<m> — …` up to the next `## `), their label paragraphs
 * and every criterion definition with where it sits — `block` (the open Task heading, or null) and
 * `inCriteria` (under that block's `### Acceptance criteria`; only a level-3 heading changes it, a
 * `####` sub-heading keeps it), so the check can reject one written anywhere else. A fenced code
 * block is text: nothing inside it is a heading, label or criterion. Structural faults are
 * `problems`, never skipped.
 */
function parseEpicFile({ name, text }) {
  const epic = epicOfFile(name);
  const problems = [];
  const tasks = [];
  const acs = [];
  const lines = text.split(/\r?\n/);
  const first = lines.findIndex((l) => l.trim() !== '');
  const head = first === -1 ? null : EPIC_HEADING.exec(lines[first]);
  if (!epic || !head || head[1] !== epic) problems.push(`Epic file ${name}: first line must be \`# ${epic ?? 'E<n>'} — <title>\``);
  let block = null;
  let inCriteria = false;
  let label = null;
  let last = null;
  const scan = fenceScanner();
  // An indented continuation line belongs to the criterion above it.
  const continues = (line) => last && /^\s+\S/.test(line);
  // The publishable twin of a folded text: each source line cut at `[internal]` before it joins.
  const fold = (text, line) => `${text} ${stripInternal(line).trim()}`.trim();
  const extend = (line) => { last.text = `${last.text} ${line.trim()}`; last.outText = fold(last.outText, line); };
  // The block text `changedMockups` compares: the lines [from, to) up to the next `#` / `##` heading
  // outside a fence, normalised as `renderEpicFile` renders — the run of blank and meta lines right
  // under the heading is dropped, so a `--write` re-render is no change.
  let from = 0;
  const close = (to) => {
    if (!block) return;
    let k = from + 1;
    while (k < to && (lines[k].trim() === '' || META_LINE.test(lines[k]))) k += 1;
    block.text = [lines[from], ...lines.slice(k, to)].join('\n');
  };
  lines.forEach((line, idx) => {
    const inFence = scan(line);
    if (idx === first && /^#\s/.test(line)) return;
    if (inFence) {
      if (continues(line)) extend(line);
      else { last = null; label = null; }
      return;
    }
    const t = TASK_HEADING.exec(line);
    if (t) {
      if (tasks.some((x) => x.id === t[1])) problems.push(`Epic file ${name}: duplicate Task heading ${t[1]} (line ${idx + 1})`);
      close(idx);
      block = {
        id: t[1], title: t[2].replace(/^\s*[—-]\s*/, '').trim(), summary: '', goal: '', inScope: '', outOfScope: '', mockups: '', touches: null,
        outbound: { summary: '', goal: '', inScope: '', outOfScope: '', mockups: '', touches: null },
        // Every label written (a blank one too) and every unnumbered list item under the criteria
        // heading — what the adoption write guard reads for a client-owned field.
        labels: new Set(), looseCriteria: 0,
      };
      from = idx;
      tasks.push(block);
      inCriteria = false; label = null; last = null;
      return;
    }
    if (/^#{1,2}\s/.test(line)) {
      close(idx);
      problems.push(`Epic file ${name} line ${idx + 1}: unexpected heading \`${line.trim()}\` — only \`## <Task id> — …\` blocks`);
      block = null; inCriteria = false; label = null; last = null;
      return;
    }
    if (/^###\s/.test(line)) { inCriteria = block !== null && CRITERIA_HEADING.test(line); label = null; last = null; return; }
    // A deeper sub-heading groups criteria: it ends the one above, the block and its section stay.
    if (/^#{4,}\s/.test(line)) { label = null; last = null; return; }
    const d = AC_DEFINITION.exec(line);
    if (d) {
      last = { id: d[1].trim(), task: d[1].split('.')[0], block: block?.id ?? null, file: name, inCriteria, line: idx + 1, text: acText(line), outText: acText(stripInternal(line)) };
      acs.push(last); label = null;
      return;
    }
    if (continues(line) && !/^\s*[-*]\s+\*\*/.test(line)) { extend(line); return; }
    last = null;
    if (block && inCriteria && /^\s*(?:[-*+]|\d+[.)])\s+/.test(line)) { block.looseCriteria += 1; label = null; return; }
    const l = LABEL_LINE.exec(line);
    if (l && block) {
      label = LABEL_KEY[l[1]];
      block.labels.add(label);
      // A second Touches line is a fault, never an overwrite: the plan would read only one of them.
      if (label === 'touches' && block.touches !== null) problems.push(`Epic file ${name}: Task ${block.id} has a second **Touches:** line (line ${idx + 1})`);
      block[label] = l[2].trim(); block.outbound[label] = stripInternal(l[2]).trim();
      // The Mockups and Touches lines are one line each: never a paragraph.
      if (label === 'mockups' || label === 'touches') label = null;
      return;
    }
    // A label paragraph runs on over non-blank lines that are no label, heading, list item or `>` line.
    if (label && line.trim() !== '' && !/^\s*([-*]|\d+\.)\s/.test(line) && !/^>/.test(line)) {
      block[label] = `${block[label]} ${line.trim()}`.trim();
      block.outbound[label] = fold(block.outbound[label], line);
      return;
    }
    label = null;
  });
  close(lines.length);
  if (scan.openedAt() !== null) problems.push(`Epic file ${name}: unclosed code fence opened on line ${scan.openedAt()}`);
  return { name, epic, tasks, acs, problems };
}

/**
 * The paths of a `**Mockups:**` line, as written: comma-split, each entry cut at `[internal]` (its
 * note is no path; a path in a later entry stays a private tie), one pair of backticks stripped.
 * A `none — <reason>` line (also `–` / `-`) says why a Task has no screen: zero ties.
 */
function mockupPaths(value) {
  if (/^none\s+[—–-]\s+\S/.test(stripInternal(value ?? '').trim())) return [];
  return (value ?? '').split(',').map((s) => stripInternal(s).trim().replace(/^`(.*)`$/, '$1').trim())
    .filter((s) => s !== '' && s !== '—' && s !== '-');
}

/** The `**Source PRD:**` path of a backlog header, or null — read from the raw text, any backlog shape. */
export function sourcePrdOf(md) {
  return /\*\*Source PRD:\*\*\s*`([^`]+)`/.exec(md)?.[1].trim() ?? null;
}

/** Parse `.agents/backlog.md` (+ the Epic-file texts) into epics, tasks, criteria and header fields. Pure. */
export function parseBacklog(md, { epicFiles = [] } = {}) {
  const tables = parseTables(md);
  const hasSize = tables.some((t) => t.header.includes('Size'));
  if (/^##\s+Work packages/m.test(md) && !hasSize) return { legacy: true, preDetail: false, epics: [], tasks: [], acs: [], outside: [], problems: [], ...EMPTY_DETAIL() };
  // A Task table still on Wave / Slice (and without Scope) is migrated, never half-checked.
  const keyed = findTaskTable(tables);
  if (keyed && !keyed.header.includes('Scope') && (keyed.header.includes('Wave') || keyed.header.includes('Slice'))) {
    return { legacy: false, preScope: true, preDetail: false, epics: [], tasks: [], acs: [], outside: [], problems: [], ...EMPTY_DETAIL() };
  }
  // Criteria still in a `## Acceptance criteria` section of backlog.md: migrated, never half-checked.
  const mdLines = md.split(/\r?\n/);
  const fenced = fenceMask(mdLines);
  if (mdLines.some((l, i) => !fenced[i] && AC_SECTION_HEADING.test(l))) {
    return { legacy: false, preScope: false, preDetail: true, epics: [], tasks: [], acs: [], outside: [], problems: [], ...EMPTY_DETAIL(), raw: md };
  }

  const problems = [];
  // Locate by key columns, then demand the full header; a table missing a column is dropped so no
  // row is read through a wrong key.
  const requireTable = (label, table, cols) => {
    if (!table) { problems.push(`${label} not found (header \`${headerLine(cols)}\`)`); return null; }
    const missing = cols.filter((c) => !table.header.includes(c));
    if (!missing.length) return table;
    problems.push(`${label} (line ${table.line}): missing column(s) ${missing.map((c) => `\`${c}\``).join(', ')} — expected header \`${headerLine(cols)}\``);
    return null;
  };
  const epicTable = requireTable('Epic map table', findTable(tables, 'Epic', 'Title', 'Pts'), EPIC_COLUMNS);
  const taskTable = requireTable('Task table', keyed, TASK_COLUMNS);

  const epics = (epicTable?.rows ?? []).map((r) => ({
    id: cleanId(r.Epic), title: cleanId(r.Title), pts: Number(cleanId(r.Pts)), deps: listCell(r['Depends on']),
    jira: isNone(r.Jira) ? null : cleanId(r.Jira), line: r._line,
  })).filter((e) => e.id !== '');

  // A withdrawn Task keeps its row (ids are append-only) but is no longer planned work.
  const tasks = (taskTable?.rows ?? []).map((r) => ({
    id: cleanId(r.ID), epic: cleanId(r.Epic), title: cleanId(r.Task), type: cleanId(r.Type), size: cleanId(r.Size),
    pts: Number(cleanId(r.Pts)), deps: listCell(r['Depends on']), scope: cleanId(r.Scope),
    node: isNone(r.Node) ? null : cleanId(r.Node), traces: listCell(r.Traces), status: cleanId(r.Status),
    jira: isNone(r.Jira) ? null : cleanId(r.Jira), ref: isNone(r.Ref) ? null : cleanId(r.Ref),
    // Optional columns: a table without them reads as `—` everywhere.
    relates: listCell(r.Relates), chain: isNone(r.Chain) ? null : cleanId(r.Chain),
    withdrawn: /\(withdrawn\)/i.test(r.Task ?? ''), line: r._line,
  })).filter((t) => t.id !== '');

  // /qa-verify reads criteria only from an Epic file's `## <Task id>` → `### Acceptance criteria`.
  const parsedFiles = epicFiles.map(parseEpicFile);
  const acs = parsedFiles.flatMap((f) => f.acs);
  const epicOf = new Map(tasks.map((t) => [t.id, t.epic]));
  const details = new Map();
  for (const f of parsedFiles) {
    problems.push(...f.problems);
    for (const t of f.tasks) {
      // A Task with a block in its own Epic's file and another elsewhere resolves to its own file.
      const own = f.epic === (epicOf.get(t.id) ?? t.id.split('-')[0]);
      if (details.has(t.id) && !own) continue;
      // `outbound`: the same lines with every `[internal]` span cut per source line — what a tracker body may carry.
      const outbound = { ...t.outbound, mockups: mockupPaths(t.outbound.mockups) };
      details.set(t.id, { file: f.name, summary: t.summary, goal: t.goal, inScope: t.inScope, outOfScope: t.outOfScope, mockups: mockupPaths(t.mockups), touches: t.touches, text: t.text, outbound, labels: t.labels, looseCriteria: t.looseCriteria });
    }
  }
  const files = parsedFiles.map((f, i) => ({ name: f.name, epic: f.epic, taskIds: f.tasks.map((t) => t.id), text: epicFiles[i].text }));

  const outside = parseOutside(md, tables, requireTable);
  // A criterion definition anywhere else in backlog.md (outside a fenced example) is misplaced.
  const strayAcs = mdLines.flatMap((l, i) => {
    const d = fenced[i] ? null : AC_DEFINITION.exec(l);
    return d ? [{ id: d[1].trim(), task: d[1].split('.')[0], line: i + 1 }] : [];
  });

  const lines = md.split(/\r?\n/);
  // Quality markers ruled out under `## Consciously out of scope` (up to the next `## ` heading).
  const ruledOut = [];
  const outStart = lines.findIndex((l, i) => !fenced[i] && OUT_OF_SCOPE_HEADING.test(l));
  if (outStart !== -1) {
    for (let i = outStart + 1; i < lines.length && !lines[i].startsWith('## '); i++) {
      for (const m of lines[i].matchAll(QUALITY_TOKEN)) ruledOut.push(m[1]);
    }
  }
  const firstSection = lines.findIndex((l) => l.startsWith('## '));
  const header = (firstSection === -1 ? lines : lines.slice(0, firstSection)).join('\n');
  return {
    legacy: false, preScope: false, preDetail: false, epics, tasks, acs, strayAcs, outside, problems,
    detail: DETAIL.exec(header)?.[1] ?? null, details, files, ruledOut,
    sourcePrd: sourcePrdOf(md), scopeRev: SCOPE_REV.exec(md)?.[1] ?? null, raw: md,
  };
}

/**
 * `.agents/backlog.md` and its Epic files: `{ md, epicFiles: [{ name, text }] }`. Epic files are the
 * regular files in `epicDir` named `E<n>-….md` (so `delivery-plan.md` never is one), in id order; a
 * missing backlog is `md: null`, a missing directory no Epic files.
 */
export function readBacklogFiles(backlogPath, epicDir = path.join(path.dirname(backlogPath), 'backlog')) {
  const md = readIfExists(backlogPath);
  let epicFiles = [];
  if (fs.existsSync(epicDir) && fs.statSync(epicDir).isDirectory()) {
    epicFiles = fs.readdirSync(epicDir, { withFileTypes: true })
      .filter((d) => d.isFile() && EPIC_FILE.test(d.name)).map((d) => d.name).sort(byIdAsc)
      .map((name) => ({ name, text: fs.readFileSync(path.join(epicDir, name), 'utf8') }));
  }
  return { md, epicFiles };
}

export const sha256 = (data) => crypto.createHash('sha256').update(data).digest('hex');
export const sha12 = (data) => sha256(data).slice(0, 12);

/**
 * sha256 (12 hex) of the backlog set: `backlog.md` without its `**Last check:**` line, then every
 * Epic file in id order behind a `--- <name> ---` separator. With no Epic files it equals the old
 * backlog-only hash. The plan header's status-sensitive hash (the delivery plan cites it); the
 * review /check-backlog records and the review gate checks is `reviewFingerprint`.
 */
export function backlogFingerprint(md, epicFiles = []) {
  const lines = (md ?? '').split('\n');
  if (lines[lines.length - 1] === '') lines.pop();
  const kept = lines.filter((l) => !l.startsWith('**Last check:**'));
  let text = kept.length ? `${kept.join('\n')}\n` : '';
  for (const f of [...epicFiles].sort((a, b) => byIdAsc(a.name, b.name))) text += `\n--- ${f.name} ---\n${f.text}`;
  return sha12(text);
}

/** Index of the header review line: the first unfenced `**Last check:**` line before the first `## ` heading, else -1. */
function reviewLineIndex(lines) {
  const fenced = fenceMask(lines);
  for (let i = 0; i < lines.length; i += 1) {
    if (fenced[i]) continue;
    if (lines[i].startsWith('## ')) return -1;
    if (lines[i].startsWith('**Last check:**')) return i;
  }
  return -1;
}

/**
 * sha256 (12 hex) of what a review judges: `backlog.md` without its header `**Last check:**` line
 * and with the pipeline-written tracking cells blanked (the Task table's Status / Jira / Ref, the
 * Epic map's Jira), plus the Epic files as in `backlogFingerprint`. So /plan-feature, /execute and
 * the syncs never invalidate a review. The value /check-backlog records and the review gate checks.
 */
export function reviewFingerprint(md, epicFiles = []) {
  const lines = (md ?? '').split('\n');
  if (lines[lines.length - 1] === '') lines.pop();
  const drop = reviewLineIndex(lines);
  const kept = lines.filter((_, i) => i !== drop);
  const tables = parseTables(kept.join('\n'));
  blankCells(kept, findTaskTable(tables), ['Status', 'Jira', 'Ref']);
  blankCells(kept, findTable(tables, 'Epic', 'Title', 'Pts'), ['Jira']);
  let text = kept.length ? `${kept.join('\n')}\n` : '';
  for (const f of [...epicFiles].sort((a, b) => byIdAsc(a.name, b.name))) text += `\n--- ${f.name} ---\n${f.text}`;
  return sha12(text);
}

/** Blank the cells `cols` of every row of `table` in `lines` (in place; a row keeps its CR). */
function blankCells(lines, table, cols) {
  const idx = table ? cols.map((c) => table.header.indexOf(c)).filter((k) => k !== -1) : [];
  for (const row of idx.length ? table.rows : []) {
    const i = row._line - 1;
    const cells = splitCells(lines[i]);
    for (const k of idx) if (k < cells.length) cells[k] = '';
    lines[i] = `| ${cells.join(' | ')} |${lines[i].endsWith('\r') ? '\r' : ''}`;
  }
}

const UNCHECKED_TAIL = / · unchecked: .*$/;
const REVIEW_HASH = /(?:^|· )backlog sha256: ([0-9a-f]{12})(?= ·|$)/;
const reviewField = (fields, name) => new RegExp(`(?:^|· )${name}: ([^·]+?)(?= ·|$)`).exec(fields)?.[1].trim() ?? null;
/** The commands that refuse an unreviewed backlog — the only `--review-gate` values. */
export const REVIEW_CONSUMERS = ['/setup:delivery-plan', '/jira sync', '/jira send', '/github-sync'];
/** The review baseline (relative to the root): the gate's authority; the `**Last check:**` line is the human record. */
export const REVIEW_BASELINE = '.agents/backlog/review-baseline.json';
/** The commands that record a review run (`--record-review --by`). */
const REVIEW_WRITERS = ['/check-backlog', '/setup:create-backlog'];
const REVIEW_MODES = ['structure', 'detail'];
const GLOBAL_INPUTS = ['docs/architecture.md', 'docs/map/system.yaml'];
// An older inline review field on the `**Date:**` line, up to the next ` · **` field or the end.
const INLINE_REVIEW = / · \*\*Last check:\*\*[^\r]*?(?= · \*\*|\r|$)/;
const isMap = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);

const hashFile = (abs) => {
  try { return fs.statSync(abs).isFile() ? sha12(fs.readFileSync(abs)) : 'absent'; } catch { return 'absent'; }
};
const sortedObject = (obj) => Object.fromEntries(Object.entries(obj).sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)));

/** The text of an Epic file before its first unfenced Task heading (title, preamble). */
function epicPreamble(text) {
  const lines = text.split(/\r?\n/);
  const fenced = fenceMask(lines);
  const at = lines.findIndex((l, i) => !fenced[i] && TASK_HEADING.test(l));
  return (at === -1 ? lines : lines.slice(0, at)).join('\n');
}

/**
 * A missing tied mockup, as the repo-relative POSIX path it would hold — only for a relative path
 * of a mockup type (or a PDF page tie, as its file) inside `root`, so a tie's disappearance is an
 * input change. Else null.
 */
function missingTie(root, p) {
  const page = PDF_PAGE.exec(p);
  const file = page ? page[1] : p;
  if (path.isAbsolute(file) || UNSUPPORTED_NAME.test(file) || !(page || isMockupType(file))) return null;
  const abs = path.resolve(root, file);
  return within(root, abs) && abs !== root ? path.relative(root, abs).split(path.sep).join('/') : null;
}

/**
 * The review units of the backlog set (spec #526 item 1): per Task its row (Status / Jira / Ref
 * blanked), Epic-file block, resolved criteria and approved specs; per Epic its map row (Jira /
 * Pts blanked) and file preamble; `global` = the rest of `backlog.md` (no review line, rows, story
 * map, `**Scope rev:**` value) plus the architecture, system map and design set. `{ order, units:
 * { tasks, epics, global }, inputs, mockups }` — `inputs` maps every hashed file to its hash or
 * `absent`, `mockups` is the size of the design set (not stored).
 */
export function reviewUnits(root, md, epicFiles, { dir = MOCKUP_DIR } = {}) {
  const parsed = parseBacklog(md, { epicFiles });
  const lines = md.split('\n');
  const tables = parseTables(md);
  const taskTable = findTaskTable(tables);
  const epicTable = findTable(tables, 'Epic', 'Title', 'Pts');
  const taskRows = [...lines];
  blankCells(taskRows, taskTable, ['Status', 'Jira', 'Ref']);
  const epicRows = [...lines];
  blankCells(epicRows, epicTable, ['Jira', 'Pts']);
  const row = (rows, n) => (rows[n - 1] ?? '').replace(/\r$/, '');

  const inputs = {};
  const tasks = {};
  for (const t of parsed.tasks) {
    const specs = refSpecs(root, t);
    const r = resolveTask(root, parsed, t, specs);
    const pairs = approvedSpecs(specs).map((s) => {
      const h = sha12(s.bytes);
      inputs[s.path] = h;
      return `${s.path}:${h}`;
    }).sort();
    // An explicit field list: a field added to `current` later (outText) must not stale stored baselines.
    const reviewed = r.current.map(({ id, text, withdrawn }) => ({ id, text, withdrawn }));
    tasks[t.id] = sha12([row(taskRows, t.line), parsed.details?.get(t.id)?.text ?? '', `source:${r.source}`, JSON.stringify(reviewed), ...pairs].join('\n'));
  }

  const epics = {};
  for (const e of parsed.epics) {
    const preamble = epicFiles.filter((f) => epicOfFile(f.name) === e.id).map((f) => epicPreamble(f.text)).join('\n');
    epics[e.id] = sha12(`${row(epicRows, e.line)}\n${preamble}`);
  }

  const drop = new Set();
  const at = reviewLineIndex(lines);
  if (at !== -1) drop.add(at);
  for (const r of taskTable?.rows ?? []) if (cleanId(r.ID) !== '') drop.add(r._line - 1);
  for (const r of epicTable?.rows ?? []) if (cleanId(r.Epic) !== '') drop.add(r._line - 1);
  const begin = lines.findIndex((l) => l.trim() === REGIONS.storymap.begin);
  const end = begin === -1 ? -1 : lines.findIndex((l, i) => i > begin && l.trim() === REGIONS.storymap.end);
  for (let i = begin + 1; end !== -1 && i < end; i += 1) drop.add(i);
  const firstSection = lines.findIndex((l) => l.startsWith('## '));
  const globalText = lines
    .map((l, i) => (firstSection === -1 || i < firstSection ? l.replace(/(\*\*Scope rev:\*\*)[^·\r\n]*/, '$1 ') : l))
    .filter((_, i) => !drop.has(i)).map((l) => l.replace(/\r$/, '')).join('\n');

  const set = mockupSet(root, parsed, { dir });
  const globalInputs = {};
  for (const p of GLOBAL_INPUTS) globalInputs[p] = hashFile(path.join(root, p));
  for (const m of set.mockups) {
    const file = PDF_PAGE.exec(m.path)?.[1] ?? m.path;
    globalInputs[file] = hashFile(path.join(root, file));
  }
  for (const r of set.rejected) {
    const p = r.reason === 'not found' ? missingTie(root, r.path) : null;
    if (p && !(p in globalInputs)) globalInputs[p] = 'absent';
  }
  const global = sha12(`${globalText}\n${Object.entries(sortedObject(globalInputs)).map(([p, h]) => `${p}:${h}`).join('\n')}`);
  Object.assign(inputs, globalInputs);
  return { order: parsed.tasks.map((t) => t.id), units: { tasks, epics, global }, inputs: sortedObject(inputs), mockups: set.mockups.length };
}

/** The inputs a review saw (`--review-snapshot`): `reviewUnits(...).inputs`. */
export function reviewSnapshot(root, md, epicFiles, { dir = MOCKUP_DIR } = {}) {
  return reviewUnits(root, md, epicFiles, { dir }).inputs;
}

/** The review baseline of `root`: `{ data }` (`null` when there is none) or `{ why }` when it is unreadable. */
export function readBaseline(root) {
  const file = path.join(root, REVIEW_BASELINE);
  if (!fs.existsSync(file)) return { data: null };
  let data;
  try { data = JSON.parse(fs.readFileSync(file, 'utf8')); } catch { return { why: 'not JSON' }; }
  if (!isMap(data)) return { why: 'not an object' };
  if (data.schema !== 1) return { why: `schema ${data.schema}` };
  const b = data.baseline;
  if (b !== null && b !== undefined) {
    const ok = isMap(b) && typeof b.date === 'string' && REVIEW_MODES.includes(b.mode) && isMap(data.units) && isMap(data.units.tasks)
      && isMap(data.units.epics) && typeof data.units.global === 'string' && Array.isArray(data.order) && isMap(data.inputs);
    if (!ok) return { why: 'malformed baseline' };
  }
  return { data };
}

/** What differs between a baseline and the current units: changed / added / removed ids and paths. */
function compareBaseline(base, cur) {
  const diff = (a = {}, b = {}) => [...new Set([...Object.keys(a), ...Object.keys(b)])].filter((k) => a[k] !== b[k]);
  const was = new Set(base.order);
  const now = new Set(cur.order);
  const order = JSON.stringify(base.order.filter((id) => now.has(id))) !== JSON.stringify(cur.order.filter((id) => was.has(id)));
  return {
    tasks: diff(base.units.tasks, cur.units.tasks).sort(byIdAsc),
    epics: diff(base.units.epics, cur.units.epics).sort(byIdAsc),
    global: base.units.global !== cur.units.global,
    order,
    inputs: diff(base.inputs, cur.inputs).sort(),
  };
}
const changedList = (c) => [...c.tasks, ...c.epics, ...(c.order ? ['order'] : []), ...(c.global ? ['global'] : []), ...c.inputs];
const nameList = (items) => (items.length > 8 ? `${items.slice(0, 8).join(', ')}, +${items.length - 8} more` : items.join(', '));

/**
 * The review state of the backlog set: `{ state, reason, line, run, baseline, recorded, current,
 * changed }`. `state` is `none` (no readable review baseline under `root`, or the last review
 * cleared it, or a `**Detail:** structure` backlog — not detailed yet, whatever the baseline),
 * `stale` (a `structure` baseline, or a unit, the Task order or an input changed since) or `fresh`;
 * every consumer needs a `detail` baseline. `recovery` = the command that makes it fresh
 * (`/setup:create-backlog` on a structure backlog, else `/check-backlog`). `run` is the
 * scope / mode / verdict of the `**Last check:**` line (audit); `recorded` its hash, `current` =
 * `reviewFingerprint`. An ` · unchecked: …` tail is audit text, never read as a field.
 */
export function reviewState(md, epicFiles = [], { root = null, command = null } = {}) {
  const lines = (md ?? '').split('\n');
  const at = reviewLineIndex(lines);
  const line = at === -1 ? null : lines[at].replace(/\r$/, '');
  const fields = (line ?? '').replace(UNCHECKED_TAIL, '');
  const recorded = REVIEW_HASH.exec(fields)?.[1] ?? null;
  const run = { scope: reviewField(fields, 'scope'), mode: reviewField(fields, 'mode'), verdict: reviewField(fields, 'verdict') };
  const current = reviewFingerprint(md, epicFiles);
  const result = (state, reason, extra = {}) => ({ state, reason, line, run, baseline: null, recorded, current, changed: [], recovery: '/check-backlog', ...extra });
  if (root === null) return result('none', 'no review baseline');
  const parsed = parseBacklog(md ?? '', { epicFiles });
  if (parsed.detail === 'structure') {
    return result('none', 'the backlog is not detailed yet — rerun /setup:create-backlog (it resumes at the criteria)', { recovery: '/setup:create-backlog' });
  }
  const read = readBaseline(root);
  if (read.why) return result('none', `unreadable review baseline (${read.why})`);
  const data = read.data;
  if (!data?.baseline) {
    const c = data?.cleared;
    return result('none', c?.verdict ? `the last review ended ${c.verdict} (${c.date})` : 'no review baseline');
  }
  const b = data.baseline;
  if (b.mode !== 'detail') {
    return result('stale', `the baseline is a ${b.mode} review; ${command ?? 'publication'} needs a detail review`, { baseline: b });
  }
  const dir = typeof data.mockup_dir === 'string' ? data.mockup_dir : MOCKUP_DIR;
  const changed = changedList(compareBaseline(data, reviewUnits(root, md ?? '', epicFiles, { dir })));
  if (changed.length) return result('stale', `changed since the baseline: ${nameList(changed)}`, { baseline: b, changed });
  const m = b.maintained;
  return result('fresh', `baseline ${b.date}${m ? `, maintained ${m.date} (${m.scope})` : ''}`, { baseline: b });
}

/** The one state line of the review gate and its consumers (`review` = `reviewState`'s result). */
export const reviewStateMessage = (review) => `backlog review: ${review.state} — ${review.reason}`;

/** The one refusal message of the review gate; `recovery` = `reviewState`'s, the command that makes it fresh. */
export const reviewGateMessage = (state, command, recovery = '/check-backlog') => `backlog review: ${state} — run ${recovery} before ${command}, or rerun the same command with --unchecked appended to proceed and record the skip`;

/** The one report line of a recorded skip (`skip` = `skipReview`'s `{ date, who }`). */
export const reviewSkipMessage = (state, { date, who }, command) => `backlog review: ${state} — skipped on record: unchecked: ${date} by ${who} via ${command}`;

/**
 * `md` with ` · unchecked: <date> by <who> via <command>` as the last field of its header
 * `**Last check:**` line (an older skip field replaced); with no such line, `**Last check:** —` plus
 * the field is inserted under the first `**Date:**` line (else under line 1). Keeps the EOL. Pure.
 */
export function recordUnchecked(md, { date, who, command }) {
  const lines = md.split('\n');
  const field = ` · unchecked: ${date} by ${who} via ${command}`;
  const at = reviewLineIndex(lines);
  if (at !== -1) {
    const cr = lines[at].endsWith('\r') ? '\r' : '';
    lines[at] = `${lines[at].replace(/\r$/, '').replace(UNCHECKED_TAIL, '')}${field}${cr}`;
  } else {
    insertReviewLine(lines, `**Last check:** —${field}`, md.includes('\r\n'));
  }
  return lines.join('\n');
}

/** Insert `line` under the first `**Date:**` line of `lines` (else under line 1), in place. */
function insertReviewLine(lines, line, crlf) {
  const dateAt = lines.findIndex((l) => l.startsWith('**Date:**'));
  lines.splice(dateAt === -1 ? 1 : dateAt + 1, 0, `${line}${crlf ? '\r' : ''}`);
}

/** `md` without an older inline ` · **Last check:** …` field on its first `**Date:**` line (other fields and the EOL kept). Pure. */
function dropInlineReviewField(md) {
  const lines = md.split('\n');
  const at = lines.findIndex((l) => l.startsWith('**Date:**'));
  if (at !== -1) lines[at] = lines[at].replace(INLINE_REVIEW, '');
  return lines.join('\n');
}

/** `md` with `line` as its header review line: the old line replaced whole (a skip field with it), else inserted under `**Date:**`. Pure. */
function placeReviewLine(md, line) {
  const lines = md.split('\n');
  const at = reviewLineIndex(lines);
  if (at !== -1) lines[at] = `${line}${lines[at].endsWith('\r') ? '\r' : ''}`;
  else insertReviewLine(lines, line, md.includes('\r\n'));
  return lines.join('\n');
}

/** Why a backlog write must wait for /update-backlog under `root`, else null. */
export function pendingUpdate(root) {
  const pending = path.join(root, '.agents', '.pending-update');
  if (!fs.existsSync(pending)) return null;
  return fs.existsSync(path.join(pending, 'manifest.json'))
    ? 'an interrupted /update-backlog is pending — rerun /update-backlog first'
    : 'an /update-backlog candidate build is in progress or was interrupted before its manifest — let it finish, or remove .agents/.pending-update/ once no /update-backlog is running';
}

/**
 * The one recorder of a review run (spec #526 item 3): writes the `**Last check:**` line and,
 * when the run earns it, the review baseline. `opts` = `{ mode, scope, verdict, design, tasks,
 * dir, snapshot, by }` (validated by the CLI; `tasks` an id list). Returns `{ code, out }` — `out`
 * the `Baseline:` line for stdout, or with code 2 a usage message for stderr.
 */
export function recordReview(root, backlogPath, md, epicFiles, opts) {
  const parsed = parseBacklog(md, { epicFiles });
  if (parsed.legacy) return { code: 1, out: `backlog-check: ${LEGACY_MESSAGE}` };
  if (parsed.preScope) return { code: 1, out: `backlog-check: ${PRE_SCOPE_MESSAGE}` };
  if (parsed.preDetail) return { code: 1, out: `backlog-check: ${PRE_DETAIL_MESSAGE}` };
  const level = { full: 'detail', structure: 'structure' }[parsed.detail];
  if (level !== opts.mode) {
    return { code: 2, out: `backlog-check: --mode ${opts.mode} does not match the backlog's detail level (${parsed.detail ?? 'no **Detail:** field'})` };
  }
  const pending = pendingUpdate(root);
  if (pending) return { code: 1, out: `backlog-check: ${pending}` };
  let snap;
  try { snap = JSON.parse(fs.readFileSync(opts.snapshot, 'utf8')); } catch (err) {
    return { code: 2, out: `backlog-check: --snapshot ${opts.snapshot} is unreadable (${err.message})` };
  }
  if (!isMap(snap)) return { code: 2, out: `backlog-check: --snapshot ${opts.snapshot} is not an inputs object` };

  const sidecar = path.join(root, REVIEW_BASELINE);
  const sideBefore = fs.existsSync(sidecar) ? fs.readFileSync(sidecar) : null;
  const prev = readBaseline(root);
  const dir = opts.dir ?? MOCKUP_DIR;
  const normalized = dropInlineReviewField(md);
  const cur = reviewUnits(root, normalized, epicFiles, { dir });
  const date = new Date().toISOString().slice(0, 10);
  const ran = /^ran:(\d+)$/.exec(opts.design);
  const designText = ran ? `ran (${ran[1]} mockups)` : cur.mockups ? 'skipped — not reviewed' : 'skipped — no mockups';
  const lineWith = (design) => `**Last check:** ${date} · mode: ${opts.mode} · scope: ${opts.scope} · verdict: ${opts.verdict} · design: ${design} · backlog sha256: ${reviewFingerprint(normalized, epicFiles)}`;
  const stored = { order: cur.order, units: cur.units, inputs: cur.inputs };
  const json = (data) => `${JSON.stringify(data, null, 2)}\n`;

  // Every write goes through here: one re-read right before it, so a concurrent change is refused, not overwritten.
  const write = (steps, message) => {
    const refused = refuseUnlessLocal(root, 'backlog-check --record-review');
    if (refused) return { code: 1, out: refused, refused: true };
    const sideNow = fs.existsSync(sidecar) ? fs.readFileSync(sidecar) : null;
    const moved = fs.readFileSync(backlogPath, 'utf8') !== md || (sideNow === null ? sideBefore !== null : sideBefore === null || !sideNow.equals(sideBefore));
    if (moved || pendingUpdate(root)) return { code: 1, out: 'Baseline: not recorded — the backlog or its baseline changed while recording; rerun the same call' };
    for (const [file, text] of steps) {
      try { writeAtomic(file, text); } catch (err) {
        return { code: 1, out: `Baseline: write failed — ${path.relative(root, file).split(path.sep).join('/')}: ${err.message}; rerun the same call` };
      }
    }
    return { code: 0, out: message };
  };
  const lineOnly = (message, design = designText) => write([[backlogPath, placeReviewLine(normalized, lineWith(design))]], message);

  if (opts.verdict !== 'ship') {
    const data = { schema: 1, baseline: null, cleared: { date, scope: opts.scope, verdict: opts.verdict, by: opts.by }, mockup_dir: dir, ...stored };
    return write([[sidecar, json(data)], [backlogPath, placeReviewLine(normalized, lineWith(designText))]], `Baseline: cleared — the review ended ${opts.verdict}`);
  }
  const moved = [...new Set([...Object.keys(snap), ...Object.keys(cur.inputs)])].filter((p) => snap[p] !== cur.inputs[p]).sort();
  if (moved.length) return lineOnly(`Baseline: not recorded — changed during the review: ${moved.join(', ')}; rerun the review`);

  if (opts.scope === 'all') {
    if (cur.mockups && (!ran || Number(ran[1]) !== cur.mockups)) {
      return lineOnly('Baseline: not recorded — the design set was not reviewed (K13)', 'skipped — not reviewed');
    }
    const data = { schema: 1, baseline: { date, mode: opts.mode, design: designText, by: opts.by, maintained: null }, cleared: null, mockup_dir: dir, ...stored };
    return write([[backlogPath, placeReviewLine(normalized, lineWith(designText))], [sidecar, json(data)]], 'Baseline: recorded');
  }

  const base = prev.data;
  if (!base?.baseline || base.baseline.mode !== opts.mode) return lineOnly('Baseline: none — a scoped review never creates one; run /check-backlog');
  const c = compareBaseline(base, cur);
  const epicScope = EPIC_ID.test(opts.scope) ? opts.scope : null;
  const inScope = epicScope
    ? new Set([...base.order, ...Object.keys(base.units.tasks), ...cur.order].filter((id) => id.split('-')[0] === epicScope))
    : new Set(opts.tasks);
  const uncovered = [...c.tasks.filter((id) => !inScope.has(id)), ...c.epics.filter((e) => e !== epicScope), ...(c.order ? ['order'] : []), ...(c.global ? ['global'] : [])];
  if (uncovered.length) return lineOnly(`Baseline: kept — changed outside the scope: ${nameList(uncovered)}; run /check-backlog`);
  // Scoped K13 judges kind 2 only on in-scope screens (design-review.md), so a held Task's change can drop a screen's only coverage unseen.
  const held = cur.mockups ? c.tasks.filter((id) => Object.hasOwn(base.units.tasks, id)) : [];
  if (held.length) return lineOnly(`Baseline: kept — Tasks changed over a non-empty design set: ${nameList(held)}; a scoped K13 judges only in-scope screens; run /check-backlog`);
  const data = { ...base, ...stored, baseline: { ...base.baseline, maintained: { date, scope: opts.scope, by: opts.by } } };
  return write([[backlogPath, placeReviewLine(normalized, lineWith(designText))], [sidecar, json(data)]], 'Baseline: maintained');
}

// ---------------------------------------------------------------------------------------------
// Light-write carry (#531): a Status / Ref sync, a retag or a link keeps a fresh review fresh
// ---------------------------------------------------------------------------------------------

export const CARRY_KINDS = ['status', 'ref', 'retag', 'link'];
export const CARRY_WRITERS = ['/update-backlog', 'backlog-drift'];
const CRITERION_LINE = /^(\s*[-*]\s+\*\*E\d+-\d+\.AC[^*]*\*\*\s*[—–-]?\s*)(.*)$/;

/** The pre-write state a carry compares against: baseline hash, mockup dir, the backlog set's texts, units, state and every Task's criteria. */
export function carryCapture(root) {
  const backlogPath = path.join(root, '.agents', 'backlog.md');
  const { md, epicFiles } = readBacklogFiles(backlogPath, path.join(root, EPIC_DIR));
  if (md === null) throw new Error('.agents/backlog.md not found');
  const sidecar = path.join(root, REVIEW_BASELINE);
  const read = readBaseline(root);
  const mockupDir = typeof read.data?.mockup_dir === 'string' ? read.data.mockup_dir : MOCKUP_DIR;
  const parsed = parseBacklog(md, { epicFiles });
  const units = reviewUnits(root, md, epicFiles, { dir: mockupDir });
  return {
    schema: 1,
    baselineSha: fs.existsSync(sidecar) ? sha256(fs.readFileSync(sidecar)) : null,
    mockupDir,
    files: { 'backlog.md': md, ...Object.fromEntries(epicFiles.map((f) => [f.name, f.text])) },
    order: units.order, units: units.units, inputs: units.inputs,
    state: reviewState(md, epicFiles, { root }).state,
    criteria: Object.fromEntries(parsed.tasks.map((t) => [t.id, resolveTask(root, parsed, t).current])),
  };
}

/** `text` with the named blocks' leading criterion tags stripped (retag) and their `**Mockups:**` lines dropped (link). */
function normalizeEpicText(text, tasks, kinds) {
  const lines = text.split('\n');
  const scan = fenceScanner();
  let inNamed = false;
  const out = [];
  for (const raw of lines) {
    // A CRLF line is matched without its `\r` (`.` stops at it) and written back with it.
    const cr = raw.endsWith('\r') ? '\r' : '';
    const line = cr ? raw.slice(0, -1) : raw;
    if (scan(line)) { out.push(raw); continue; }
    const h = TASK_HEADING.exec(line);
    if (h) inNamed = tasks.has(h[1]);
    else if (/^#{1,2}\s/.test(line)) inNamed = false;
    if (inNamed && kinds.has('link') && /^\*\*Mockups:\*\*/.test(line)) continue;
    const c = inNamed && kinds.has('retag') ? CRITERION_LINE.exec(line) : null;
    out.push(c ? `${c[1]}${c[2].replace(LEADING_REGRESSION_TAG, '')}${cr}` : raw);
  }
  return out.join('\n');
}

/** `md` with the named rows' Status (kind status) and Ref (kind ref) cells blanked. */
function normalizeBacklogText(md, tasks, kinds) {
  const lines = md.split('\n');
  const table = findTaskTable(parseTables(md));
  const cols = [kinds.has('status') && 'Status', kinds.has('ref') && 'Ref'].filter(Boolean);
  if (table && cols.length) blankCells(lines, { header: table.header, rows: table.rows.filter((r) => tasks.has(cleanId(r.ID))) }, cols);
  return lines.join('\n');
}

const stripTagged = (list) => list.map((c) => ({ ...c, text: String(c.text).replace(LEADING_REGRESSION_TAG, ''), outText: String(c.outText).replace(LEADING_REGRESSION_TAG, '') }));
/** The input keys a mockup tie names (a PDF page as its file), POSIX-normalised. */
const tieKey = (p) => path.posix.normalize(PDF_PAGE.exec(p)?.[1] ?? p);

/**
 * Carry a fresh detail review across a light write (spec #531 §10): checks, in order, the baseline
 * and the captured state, the byte delta, the inputs and (kind `ref`) the effective criteria; the
 * first failure returns `{ code: 1, out: 'Review: not carried — <reason>' }`. Otherwise stores the
 * new units / inputs / order with `baseline.maintained` (scope `light: <kinds> <tasks>`), through a
 * re-read guard, and returns `{ code: 0, out: 'Review: carried (light: …)' }`.
 */
export function carryReview(root, capture, { kinds, tasks, by }) {
  const no = (reason) => ({ code: 1, out: `Review: not carried — ${reason}` });
  const kindSet = new Set(kinds);
  const taskSet = new Set(tasks);
  const pending = pendingUpdate(root);
  if (pending) return no(pending);
  // 1. Baseline: a fresh detail review, the same bytes and units as at the capture.
  const sidecar = path.join(root, REVIEW_BASELINE);
  const read = readBaseline(root);
  if (read.why) return no(`unreadable review baseline (${read.why})`);
  const base = read.data;
  if (!base?.baseline) return no('no review baseline');
  if (base.baseline.mode !== 'detail') return no(`the baseline is a ${base.baseline.mode} review`);
  if (sha256(fs.readFileSync(sidecar)) !== capture.baselineSha) return no('the review changed since the capture');
  if (capture.state !== 'fresh') return no(`the review was ${capture.state} before the write`);
  if (JSON.stringify(capture.units) !== JSON.stringify(base.units) || JSON.stringify(capture.order) !== JSON.stringify(base.order)) return no('the captured units differ from the baseline');

  // 2. Bytes: only the declared deltas, nothing else in any file, the Task order unchanged.
  const backlogPath = path.join(root, '.agents', 'backlog.md');
  const { md, epicFiles } = readBacklogFiles(backlogPath, path.join(root, EPIC_DIR));
  if (md === null) return no('.agents/backlog.md is gone');
  const after = { 'backlog.md': md, ...Object.fromEntries(epicFiles.map((f) => [f.name, f.text])) };
  const names = Object.keys(capture.files).sort();
  if (JSON.stringify(names) !== JSON.stringify(Object.keys(after).sort())) return no('the set of backlog files changed');
  for (const name of names) {
    const norm = (t) => (name === 'backlog.md' ? normalizeBacklogText(t, taskSet, kindSet) : normalizeEpicText(t, taskSet, kindSet));
    if (norm(capture.files[name]) !== norm(after[name])) return no(`${name === 'backlog.md' ? '.agents/backlog.md' : `${EPIC_DIR}/${name}`} changed beyond the declared ${kinds.join(',')} of ${tasks.join(',')}`);
  }
  const was = parseBacklog(capture.files['backlog.md'], { epicFiles: epicFiles.map((f) => ({ name: f.name, text: capture.files[f.name] })) });
  const now = parseBacklog(md, { epicFiles });
  if (JSON.stringify(was.tasks.map((t) => t.id)) !== JSON.stringify(now.tasks.map((t) => t.id))) return no('the Task order changed');

  // 3. Inputs: equal where present on both sides; only the line / cell delta may add or drop one.
  const cur = reviewUnits(root, md, epicFiles, { dir: capture.mockupDir });
  const mayAppear = new Set();
  const mayGo = new Set();
  for (const id of taskSet) {
    const a = (was.details.get(id)?.mockups ?? []).map(tieKey);
    const b = (now.details.get(id)?.mockups ?? []).map(tieKey);
    if (kindSet.has('link')) { b.filter((p) => !a.includes(p)).forEach((p) => mayAppear.add(p)); a.filter((p) => !b.includes(p)).forEach((p) => mayGo.add(p)); }
    if (kindSet.has('ref')) {
      const old = listCell(was.tasks.find((t) => t.id === id)?.ref);
      listCell(now.tasks.find((t) => t.id === id)?.ref).filter((p) => !old.includes(p)).forEach((p) => mayAppear.add(p));
    }
  }
  for (const p of [...new Set([...Object.keys(capture.inputs), ...Object.keys(cur.inputs)])].sort()) {
    const a = capture.inputs[p];
    const b = cur.inputs[p];
    if (a === b) continue;
    if (a === undefined || a === 'absent' ? mayAppear.has(p) : b === undefined || b === 'absent' ? mayGo.has(p) : false) continue;
    return no(`review input changed: ${p}`);
  }

  // 4. A Ref delta must not change the effective criteria (a newly winning approved spec is not light).
  if (kindSet.has('ref')) {
    for (const id of taskSet) {
      const t = now.tasks.find((x) => x.id === id);
      if (!t) return no(`unknown Task ${id}`);
      const strip = kindSet.has('retag') ? stripTagged : (l) => l;
      if (JSON.stringify(strip(capture.criteria[id] ?? [])) !== JSON.stringify(strip(resolveTask(root, now, t).current))) {
        return no(`${id}: the new Ref changes its effective criteria — run /check-backlog --since`);
      }
    }
  }

  const date = new Date().toISOString().slice(0, 10);
  const data = {
    ...base, mockup_dir: capture.mockupDir, order: cur.order, units: cur.units, inputs: cur.inputs,
    baseline: { ...base.baseline, maintained: { date, scope: `light: ${kinds.join(',')} ${tasks.join(',')}`, by } },
  };
  // The re-read guard of recordReview: a baseline written since the capture is never overwritten.
  if (pendingUpdate(root) || !fs.existsSync(sidecar) || sha256(fs.readFileSync(sidecar)) !== capture.baselineSha) return no('the review changed since the capture');
  const refused = refuseUnlessLocal(root, 'backlog-check --carry-review');
  if (refused) return { code: 1, out: refused, refused: true };
  try { writeAtomic(sidecar, `${JSON.stringify(data, null, 2)}\n`); } catch (err) { return no(`write failed — ${err.message}`); }
  return { code: 0, out: `Review: carried (light: ${kinds.join(',')} ${tasks.join(',')})` };
}

/** Who skipped the review: `git config user.name` under `root`, else `$USER`, else `unknown`; one line. */
export function reviewSkipper(root) {
  let who = '';
  try {
    who = execFileSync('git', ['-C', root, 'config', 'user.name'], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim();
  } catch { /* no git or no name → $USER */ }
  if (!who) who = (process.env.USER ?? '').trim() || 'unknown';
  return who.replace(/\s*[\r\n]+\s*/g, ' ');
}

/**
 * The one writer of the skip field. Refuses (`{ ok: false, message }`, nothing written) while an
 * /update-backlog is pending under `root`; otherwise re-reads `backlogPath` right before the write,
 * so a tracking cell written since the caller read it survives, and returns `{ ok: true, date, who }`.
 */
export function skipReview(root, backlogPath, command) {
  if (!REVIEW_CONSUMERS.includes(command)) throw new Error(`skipReview: unknown command ${JSON.stringify(command)}`);
  const message = pendingUpdate(root);
  if (message) return { ok: false, message };
  const refused = refuseUnlessLocal(root, `skip of the review via ${command}`);
  if (refused) return { ok: false, message: refused, refused: true };
  const who = reviewSkipper(root);
  const date = new Date().toISOString().slice(0, 10);
  writeAtomic(backlogPath, recordUnchecked(fs.readFileSync(backlogPath, 'utf8'), { date, who, command }));
  return { ok: true, date, who };
}

// ---------------------------------------------------------------------------------------------
// Inventory (PRD + discovery + architecture ids, flows) and system.yaml
// ---------------------------------------------------------------------------------------------

export const readIfExists = (p) => (fs.existsSync(p) ? fs.readFileSync(p, 'utf8') : null);

const TMP_SUFFIX = '.tmp.';
/** True when directory entry `name` is a temp file `writeAtomic(file, …)` left behind. */
export const isAtomicTempOf = (file, name) => {
  const prefix = `${path.basename(file)}${TMP_SUFFIX}`;
  return name.startsWith(prefix) && /^\d+$/.test(name.slice(prefix.length));
};

/** Write through a temp file + rename, creating the directory: a reader never sees a half-written file. */
export function writeAtomic(file, text) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const tmp = `${file}${TMP_SUFFIX}${process.pid}`;
  fs.writeFileSync(tmp, text);
  fs.renameSync(tmp, file);
}

// Verbatim provenance (`Quote: "…"`, a quoted `Source` cell) is content: markers inside it are not state.
const unquoted = (text) => text.replace(/Quote:\s*"[^"]*"/g, '').replace(/·\s*"[^"]*"/g, '');

/** State of a definition line: the anchored marker, else the legacy bare `(withdrawn)` outside quoted text. */
function lineState(line) {
  const m = STATE_MARKER.exec(line);
  if (m) {
    if (m[2]) return { state: 'superseded', successor: m[2].toUpperCase(), ...(m[3] ? { decision: m[3] } : {}) };
    return { state: 'withdrawn', ...(m[3] ? { decision: m[3] } : {}) };
  }
  if (/\(withdrawn\)/i.test(unquoted(line))) return { state: 'withdrawn' };
  return { state: 'active' };
}

/** State of a table row. A `Status` column is authoritative; a malformed value on a register row is a problem. */
function rowState(table, row, id, problems) {
  if (!table.header.includes('Status')) {
    return /\(withdrawn\)/i.test(unquoted(Object.values(row).join(' '))) ? { state: 'withdrawn' } : { state: 'active' };
  }
  const status = cleanId(row.Status ?? '');
  const sup = STATUS_SUPERSEDED.exec(status);
  if (sup) return { state: 'superseded', successor: sup[1].toUpperCase(), ...(sup[2] ? { decision: sup[2] } : {}) };
  const wd = STATUS_WITHDRAWN.exec(status);
  if (wd) return { state: 'withdrawn', ...(wd[1] ? { decision: wd[1] } : {}) };
  if (!/^active$/i.test(status) && REGISTER_ID.test(id)) {
    problems.push(`${id}: malformed Status "${status}" (expected active | withdrawn [per D-n] | superseded by <id> [per D-n])`);
  }
  return { state: 'active' };
}

export const NFR_ID = /^NFR-\d+$/;
export const AD_ID = /^AD-\d+$/;
export const ARCH_ID = /^(NFR|AD)-\d+$/;
/** A superseded architecture row whose successor is another kind (#531); a PRD line may name any kind (prd-template.md). */
export const supersedesOtherKind = (id, def) => def.source === 'architecture' && id.split('-')[0] !== def.successor.split('-')[0];

/**
 * Ids defined by `md` into `ids` (first definition wins). A fenced line never defines (an example
 * stays an example); an `NFR-n` defines only where `nfrDefines(lineNo)` (1-based) says so.
 */
function collectIds(md, source, ids, problems, { nfrDefines = () => true } = {}) {
  const define = (id, state) => {
    if (ids.has(id)) return;
    ids.set(id, { source, ...state });
  };
  const lines = md.split(/\r?\n/);
  const fenced = fenceMask(lines);
  const excluded = (id, lineNo) => fenced[lineNo - 1] || (NFR_ID.test(id) && !nfrDefines(lineNo));
  lines.forEach((line, i) => {
    if (fenced[i]) return;
    const h = FLOW_HEADING.exec(line);
    if (h) define(h[1], lineState(line));
    const d = DECISION_HEADING.exec(line);
    if (d) define(d[1], { state: 'active' });
    const m = BOLD_LIST_ID.exec(line);
    if (m && INVENTORY_ID.test(m[1]) && !excluded(m[1], i + 1)) define(m[1], lineState(line));
  });
  for (const table of parseTables(md)) {
    for (const row of table.rows) {
      const first = cleanId(row[table.header[0]]);
      if (!INVENTORY_ID.test(first)) continue;
      // Before rowState: an excluded row neither defines nor reports a malformed Status.
      if (excluded(first, row._line)) continue;
      const notApplicable = /^NFR-/.test(first) && NFR_NOT_APPLICABLE.test(cleanId(row.Requirement ?? ''));
      // Without a Status column `N/A` wins over a row-wide `(withdrawn)`, as before the register.
      if (notApplicable && !table.header.includes('Status')) { define(first, { state: 'n/a' }); continue; }
      const state = rowState(table, row, first, problems);
      define(first, state.state === 'active' && notApplicable ? { state: 'n/a' } : state);
    }
  }
}

function collectFlows(md) {
  const flows = [];
  const byId = new Map();
  const lines = md.split(/\r?\n/);
  // A fenced example flow is no flow, as collectIds does not define its ids.
  const fenced = fenceMask(lines);
  let current = null;
  for (const [i, line] of lines.entries()) {
    if (fenced[i]) continue;
    const h = FLOW_HEADING.exec(line);
    if (h) {
      current = { id: h[1], name: h[2].replace(/^\s*[—-]\s*/, '').trim(), critical: false, withdrawn: /\(withdrawn\)/i.test(line), activities: [] };
      flows.push(current);
      byId.set(current.id, current);
      continue;
    }
    if (/^##\s/.test(line)) current = null;
    const c = /^\*\*Critical:\*\*\s*(yes|no)/i.exec(line.trim());
    if (c && current) current.critical = c[1].toLowerCase() === 'yes';
    const a = /^\s*[-*]\s+\*\*(FL-\d+)\.(A\d+)\*\*\s*[—-]?\s*(.*)$/.exec(line);
    if (a) {
      const owner = byId.get(a[1]);
      if (owner) owner.activities.push({ id: `${a[1]}.${a[2]}`, name: a[3].replace(/\s*\(withdrawn\).*$/i, '').trim(), withdrawn: /\(withdrawn\)/i.test(line) });
    }
  }
  return flows;
}

const QUALITIES_HEADING = /^##\s+Qualities\b/i;
const NFR_MAP_HEADING = /^##\s+NFR\s*(→|->)\s*decision map\b/i;

/** Per line of `lines`: true inside the unfenced `heading` section, up to the next unfenced `## ` line. */
function sectionMask(lines, heading) {
  const fenced = fenceMask(lines);
  let inside = false;
  return lines.map((line, i) => {
    if (fenced[i]) return false;
    if (/^##\s/.test(line)) inside = heading.test(line);
    return inside;
  });
}

/** Unfenced table rows of `md` whose 1-based line `inside` accepts: `{ id, row }`, first per id. */
function rowsWhere(md, inside) {
  const seen = new Map();
  for (const table of parseTables(md)) {
    for (const row of table.rows) {
      const id = cleanId(row[table.header[0]]);
      if (inside(row._line) && !seen.has(id)) seen.set(id, { id, row });
    }
  }
  return [...seen.values()];
}

/** The `NFR-n` table rows under `## Qualities` of an architecture text — the section the checker reads (same `sectionMask`), for BA priming. */
export function qualitiesRows(md) {
  const inQ = sectionMask(md.split(/\r?\n/), QUALITIES_HEADING);
  return rowsWhere(md, (n) => inQ[n - 1]).filter((r) => NFR_ID.test(r.id));
}

// Shared places — docs/architecture.md `## Shared places` (architecture-template.md) and the
// per-Task `**Touches:**` line. The header is byte-exact, as the `## Decisions` header is.
const SHARED_PLACES_HEADING = /^##\s+Shared places\b/i;
const DECISIONS_HEADING = /^##\s+Decisions\b/i;
const PLACE_ID = /^[a-z][a-z0-9-]*$/;
const PLACE_RULES = ['one file', 'per module', 'generated'];
const PLACES_COLUMNS = ['Place', 'Path', 'Rule', 'Decided by', 'Note'];
export const NO_PLACES = Object.freeze({ present: false, places: new Map(), warnings: [] });

/**
 * The `## Shared places` register of an architecture text: `{ present: true, places: Map<id,
 * { id, path, rule, declared, decidedBy, line }>, warnings }`. `rule` is the effective rule — a
 * faulty row (unknown rule, `per module` / `generated` citing no active `AD-n` of this text's own
 * `## Decisions`, a duplicated id) warns and reads as `one file`; a row whose id is no place id (or
 * the reserved `none`) is skipped. `decidedBy` holds the cited `AD-n` that are active. A section
 * with a `None — ` line in place of the table (the template's prose may precede it) is an explicitly
 * empty register. `NO_PLACES` when the text has no such section. Never throws.
 */
export function sharedPlacesOf(md) {
  const lines = md.split(/\r?\n/);
  const inPlaces = sectionMask(lines, SHARED_PLACES_HEADING);
  if (!inPlaces.some(Boolean)) return NO_PLACES;
  const inDecisions = sectionMask(lines, DECISIONS_HEADING);
  // Only an explicit `active` Status row of this text's own ## Decisions decides a place.
  const active = new Set(rowsWhere(md, (n) => inDecisions[n - 1])
    .filter((r) => /^AD-\d+$/.test(r.id) && cleanId(r.row.Status ?? '').toLowerCase() === 'active').map((r) => r.id));
  const places = new Map();
  const warnings = [];
  const table = parseTables(md).find((t) => inPlaces[t.line - 1] && t.header[0] === 'Place');
  if (!table || table.header.join('|') !== PLACES_COLUMNS.join('|')) {
    if (!table && lines.some((l, i) => inPlaces[i] && /^None — /.test(l.trim()))) return { present: true, places, warnings };
    warnings.push(`docs/architecture.md ## Shared places: no table with the header \`${headerLine(PLACES_COLUMNS)}\` — no place read`);
    return { present: true, places, warnings };
  }
  for (const row of table.rows) {
    const id = cleanId(row.Place);
    if (!PLACE_ID.test(id) || id === 'none') {
      warnings.push(`shared place row (line ${row._line}): "${id}" is not a place id — row skipped`);
      continue;
    }
    const declared = cleanId(row.Rule).toLowerCase();
    const decidedBy = listCell(row['Decided by']).filter((ad) => active.has(ad));
    let rule = declared;
    if (!PLACE_RULES.includes(declared)) {
      warnings.push(`shared place ${id}: unknown rule "${declared}" (expected ${PLACE_RULES.join(' | ')}) — read as one file`);
      rule = 'one file';
    } else if (declared !== 'one file' && !decidedBy.length) {
      warnings.push(`shared place ${id}: ${declared} names no active AD-n in Decided by — read as one file`);
      rule = 'one file';
    }
    if (places.has(id)) {
      warnings.push(`shared place ${id}: defined twice — read as one file`);
      places.get(id).rule = 'one file';
      continue;
    }
    places.set(id, { id, path: row.Path.trim().replace(/^`(.*)`$/, '$1'), rule, declared, decidedBy, line: row._line });
  }
  return { present: true, places, warnings };
}

/** A `**Touches:**` value: `{ ids, problems }` — comma-split place ids, `none` alone for no place. */
export function parseTouches(value) {
  const parts = String(value ?? '').split(',').map((s) => s.trim().replace(/`/g, '')).filter((s) => s !== '');
  if (!parts.length) return { ids: [], problems: ['empty — write the places or none'] };
  const problems = [];
  if (parts.includes('none') && parts.length > 1) problems.push('none beside a place id');
  const ids = [];
  for (const p of parts) {
    if (p === 'none') continue;
    if (PLACE_ID.test(p)) ids.push(p);
    else problems.push(`${p} is not a place id (kebab, or none)`);
  }
  return { ids, problems };
}

/** True when a live CORE or DONE Task traces one of the place's deciding `AD-n` (the registration is set up). */
function placeSetUp(parsed) {
  const traced = new Set(parsed.tasks.filter((t) => !t.withdrawn && (t.scope === 'CORE' || t.status === 'DONE')).flatMap((t) => t.traces));
  return (place) => place.decidedBy.some((ad) => traced.has(ad));
}

const touchesOf = (parsed, t) => parsed.details?.get(t.id)?.touches ?? null;

/**
 * Per live Task with a `**Touches:**` line, the sorted place ids it collides on — the one effective
 * rule the checker, the delivery plan's pick and its width read. A place collides when there is no
 * register, it is unknown, it is `one file`, or it is `per module` and no live CORE or DONE Task
 * traces its deciding `AD-n` yet; `generated` never collides.
 */
export function collidingPlaces(parsed, register = NO_PLACES) {
  const setUp = placeSetUp(parsed);
  const out = new Map();
  for (const t of parsed.tasks) {
    const value = touchesOf(parsed, t);
    if (t.withdrawn || value === null) continue;
    const hits = parseTouches(value).ids.filter((id) => {
      const p = register.places.get(id);
      return !register.present || !p || p.rule === 'one file' || (p.rule === 'per module' && !setUp(p));
    });
    out.set(t.id, [...new Set(hits)].sort());
  }
  return out;
}

/**
 * The shared-place rules of a parsed backlog against the inventory's register: `**Touches:**`
 * syntax and unknown place ids are errors; the register's own faults, live product Tasks without
 * the line, a `per module` place no CORE or DONE Task sets up, and place names without any register
 * are warnings. Live Tasks only, in table order.
 */
export function placeChecks(parsed, inventory) {
  const register = inventory?.places ?? NO_PLACES;
  const errors = [];
  const warnings = [];
  const live = parsed.tasks.filter((t) => !t.withdrawn);
  const idsOf = (t) => { const v = touchesOf(parsed, t); return v === null ? [] : parseTouches(v).ids; };
  let naming = 0;
  for (const t of live) {
    const value = touchesOf(parsed, t);
    if (value === null) continue;
    const { ids, problems } = parseTouches(value);
    for (const p of problems) errors.push(`Task ${t.id}: **Touches:** ${p}`);
    if (ids.length) naming += 1;
    if (!register.present) continue;
    for (const id of ids) {
      if (!register.places.has(id)) errors.push(`Task ${t.id}: unknown shared place ${id} (not in docs/architecture.md ## Shared places)`);
    }
  }
  if (!register.present) {
    if (naming) warnings.push(`${naming} Task(s) name shared places but docs/architecture.md has no ## Shared places — every named place is read as one file`);
    return { errors, warnings };
  }
  warnings.push(...register.warnings);
  const missing = live.filter((t) => t.status !== 'DONE' && !qualityMarker(t.title)?.known && touchesOf(parsed, t) === null).map((t) => t.id);
  if (missing.length) {
    warnings.push(`${missing.length} live Task(s) without a **Touches:** line while docs/architecture.md has ## Shared places (${missing.join(', ')}) — write the places each edits, or none`);
  }
  const setUp = placeSetUp(parsed);
  for (const place of register.places.values()) {
    if (place.rule !== 'per module' || setUp(place)) continue;
    if (!live.some((t) => t.scope === 'MUST' && t.status !== 'DONE' && idsOf(t).includes(place.id))) continue;
    const ads = place.decidedBy.join(', ');
    warnings.push(`shared place ${place.id} is per module (${ads}) but no CORE or DONE Task traces ${ads} — set the registration up in CORE; until then the plan reads it as one file`);
  }
  return { errors, warnings };
}

/**
 * Ids defined by the PRD, `docs/discovery.md` and `docs/architecture.md` (umbrella D5 syntax),
 * with `active` / `withdrawn` / `superseded` / `n/a` states, plus the discovery flows for the story
 * map. A draft architecture (`**Status:** draft`, i.e. /architect's publication gate still holds)
 * contributes no ids — `architectureDraft` tells the caller to warn. An `NFR-n` is defined by the
 * PRD or by the `## Qualities` section of a reviewed architecture (prd-contract.md §7): discovery
 * and the `## NFR → decision map` only cite it, and one defined in both homes is a problem. A fenced
 * line defines nothing. `D-n` change-log headings are ids too; `scopeRev` is the PRD's
 * `**Current:**` version; `problems` lists malformed register Status cells, NFR collisions and map
 * citations of undefined ids (the caller reports them as errors). `places` is the reviewed
 * architecture's `## Shared places` register (`sharedPlacesOf`), else `NO_PLACES`.
 */
export function loadInventory(root, prdPath = 'docs/PRD.md') {
  const ids = new Map();
  const problems = [];
  const prdAbs = path.resolve(root, prdPath);
  const prd = readIfExists(prdAbs);
  const discovery = readIfExists(path.join(root, 'docs', 'discovery.md'));
  const architecture = readIfExists(path.join(root, 'docs', 'architecture.md'));
  const architectureDraft = architecture !== null && ARCHITECTURE_DRAFT.test(architecture);
  if (prd) collectIds(prd, 'prd', ids, problems);
  if (discovery) collectIds(discovery, 'discovery', ids, problems, { nfrDefines: () => false });
  let places = NO_PLACES;
  if (architecture && !architectureDraft) {
    const lines = architecture.split(/\r?\n/);
    const inQ = sectionMask(lines, QUALITIES_HEADING);
    const arch = new Map();
    collectIds(architecture, 'architecture', arch, problems, { nfrDefines: (n) => inQ[n - 1] });
    for (const [id, def] of arch) {
      if (!ids.has(id)) { ids.set(id, def); continue; }
      if (NFR_ID.test(id) && ids.get(id).source === 'prd') {
        problems.push(`${id}: defined in both ${prdPath} and docs/architecture.md ## Qualities — one definition per NFR-n (prd-contract.md §7); the PRD row is read`);
      }
    }
    const inMap = sectionMask(lines, NFR_MAP_HEADING);
    for (const { id } of rowsWhere(architecture, (n) => inMap[n - 1])) {
      if (NFR_ID.test(id) && !ids.has(id)) {
        problems.push(`${id}: cited by docs/architecture.md ## NFR → decision map but defined in neither ${prdPath} §6 nor ## Qualities`);
      }
    }
    places = sharedPlacesOf(architecture);
  }
  return {
    ids, flows: discovery ? collectFlows(discovery) : [], prdPath, prdExists: prd !== null, architectureDraft,
    scopeRev: prd ? (PRD_CURRENT.exec(prd)?.[1] ?? null) : null, problems, places,
  };
}

/** `docs/map/system.yaml` parsed, or `null` when absent. A parse failure throws (`system.yaml: …`). */
export function loadSystem(root) {
  const file = path.join(root, 'docs', 'map', 'system.yaml');
  const text = readIfExists(file);
  if (text === null) return null;
  try {
    return parseYaml(text);
  } catch (err) {
    throw new Error(`docs/map/system.yaml: ${err.message}`);
  }
}

const PLAN_TASKS_LINE = /^\*\*Tasks:\*\*(.*)$/m;
const PLAN_SPEC_LINE = /^\*\*Source spec:\*\*[ \t]*`([^`]+)`/m;
const LEADING_TASK_ID = /^E\d+-\d+\b/;

/** One plan text as `{ path, ids, spec }` — its `**Tasks:**` ids and backticked `**Source spec:**`. */
export function planRecord(rel, md) {
  // An annotated entry (`E0-1 (umbrella)`) still counts: a dropped active id reads as delivered.
  const ids = listCell(PLAN_TASKS_LINE.exec(md)?.[1] ?? '').map((e) => LEADING_TASK_ID.exec(e)?.[0]).filter(Boolean);
  return { path: rel, ids, spec: PLAN_SPEC_LINE.exec(md)?.[1] ?? null };
}

function readPlans(root, sub) {
  const dir = path.join(root, '.agents', 'plans', sub);
  if (!fs.existsSync(dir)) return [];
  return fs.readdirSync(dir).filter((f) => f.endsWith('.md')).sort()
    .map((f) => planRecord(`.agents/plans/${sub}/${f}`, fs.readFileSync(path.join(dir, f), 'utf8')));
}

/** `**Tasks:**` ids and the backticked `**Source spec:**` of every done / active plan. */
export function loadPlanTasks(root) {
  return { done: readPlans(root, 'done'), active: readPlans(root, 'active') };
}

// ---------------------------------------------------------------------------------------------
// Checks
// ---------------------------------------------------------------------------------------------

function findCycle(ids, depsOf) {
  const state = new Map();
  const stack = [];
  const visit = (id) => {
    state.set(id, 1);
    stack.push(id);
    for (const d of depsOf(id)) {
      if (!ids.has(d)) continue;
      if (state.get(d) === 1) return [...stack.slice(stack.indexOf(d)), d];
      if (!state.has(d)) { const c = visit(d); if (c) return c; }
    }
    stack.pop();
    state.set(id, 2);
    return null;
  };
  for (const id of ids) if (!state.has(id)) { const c = visit(id); if (c) return c; }
  return null;
}

/** Integrity of a parsed `system.yaml` (schema §5). Returns `{ errors, warnings }`. */
export function checkSystem(system) {
  const errors = [];
  const warnings = [];
  const err = (m) => errors.push(`system.yaml: ${m}`);
  if (!system || typeof system !== 'object' || Array.isArray(system)) { err('top level must be a map with nodes / links / flows'); return { errors, warnings }; }
  if (system.schema !== 1) err(`schema must be 1 (got ${JSON.stringify(system.schema ?? null)})`);
  // Shape errors are reported, never filtered away: `--system-only` must judge the file as written.
  const listOfMaps = (key, { required }) => {
    const value = system[key];
    if (value === undefined && !required) return [];
    if (!Array.isArray(value)) { err(`${key} must be a ${required ? 'non-empty ' : ''}list of maps`); return []; }
    if (required && value.length === 0) err(`${key} must be a non-empty list of maps`);
    const bad = value.map((v, i) => (isMap(v) ? null : i)).filter((i) => i !== null);
    for (const i of bad) err(`${key}[${i}] must be a map`);
    return bad.length ? value.filter(isMap) : value;
  };
  const nodes = listOfMaps('nodes', { required: true });
  const links = listOfMaps('links', { required: false });
  const flows = listOfMaps('flows', { required: false });

  const walk = (value, where) => {
    if (Array.isArray(value)) value.forEach((v, i) => walk(v, `${where}[${i}]`));
    else if (value && typeof value === 'object') {
      for (const k of Object.keys(value)) {
        if (FORBIDDEN_SYSTEM_KEYS.has(k.toLowerCase())) err(`${where}.${k}: status / progress keys are not stored in the map — they live in .agents/backlog.md`);
        walk(value[k], `${where}.${k}`);
      }
    }
  };
  walk({ nodes, links, flows }, '');

  const byId = new Map();
  for (const n of nodes) {
    const id = String(n.id ?? '');
    if (id === '') { err('node without id'); continue; }
    if (!/^[a-z][a-z0-9-]*$/.test(id)) err(`node ${id}: id must be kebab-case`);
    if (byId.has(id)) err(`duplicate node id ${id}`);
    byId.set(id, n);
    if (!NODE_KINDS.has(n.kind)) err(`node ${id}: kind ${JSON.stringify(n.kind ?? null)} not in trunk/branch/twig/leaf/root`);
    if (n.subdomain !== undefined && !SUBDOMAINS.has(n.subdomain)) err(`node ${id}: subdomain ${JSON.stringify(n.subdomain)} not in core/supporting/generic`);
    if (n.kind === 'branch' && n.subdomain === undefined) err(`node ${id}: branch without subdomain`);
    if (n.criticality !== undefined && !CRITICALITIES.has(n.criticality)) err(`node ${id}: criticality ${JSON.stringify(n.criticality)} not in critical/normal`);
  }
  const trunks = nodes.filter((n) => n.kind === 'trunk').map((n) => n.id);
  if (trunks.length !== 1) err(`exactly one trunk required (found ${trunks.length}${trunks.length ? `: ${trunks.join(', ')}` : ''})`);

  for (const [id, n] of byId) {
    const noParent = n.kind === 'trunk' || n.kind === 'root';
    if (noParent && n.parent !== undefined) err(`node ${id}: ${n.kind} must not have a parent`);
    if (!noParent && NODE_KINDS.has(n.kind) && n.parent === undefined) err(`node ${id}: ${n.kind} requires a parent`);
    if (n.parent !== undefined) {
      if (n.parent === id) err(`node ${id}: self-parent`);
      else if (!byId.has(n.parent)) err(`node ${id}: unknown parent ${n.parent}`);
    }
  }
  const cycle = findCycle(new Set(byId.keys()), (id) => { const p = byId.get(id).parent; return p !== undefined && p !== id ? [p] : []; });
  if (cycle) err(`parent cycle: ${cycle.join(' → ')}`);
  if (trunks.length === 1 && !cycle) {
    const reach = (id, seen = new Set()) => {
      if (seen.has(id)) return false;
      seen.add(id);
      const n = byId.get(id);
      if (!n) return false;
      if (n.id === trunks[0]) return true;
      return n.parent !== undefined && reach(n.parent, seen);
    };
    for (const [id, n] of byId) if (n.kind !== 'root' && n.kind !== 'trunk' && !reach(id)) err(`node ${id}: not reachable from trunk ${trunks[0]} by parent links`);
  }

  links.forEach((l, i) => {
    for (const side of ['from', 'to']) if (!byId.has(l[side])) err(`links[${i}].${side}: unknown node ${JSON.stringify(l[side] ?? null)}`);
    if (!LINK_KINDS.has(l.kind)) err(`links[${i}] ${l.from ?? '?'} → ${l.to ?? '?'}: kind ${JSON.stringify(l.kind ?? null)} not in ${[...LINK_KINDS].join('/')}`);
  });
  const flowIds = new Set();
  flows.forEach((f, i) => {
    const id = String(f.id ?? `flows[${i}]`);
    if (flowIds.has(id)) err(`duplicate flow id ${id}`);
    flowIds.add(id);
    if (f.critical !== undefined && typeof f.critical !== 'boolean') err(`flow ${id}: critical must be true/false`);
    const steps = Array.isArray(f.steps) ? f.steps : [];
    if (steps.length < 2) err(`flow ${id}: needs at least two steps`);
    for (const s of steps) if (!byId.has(s)) err(`flow ${id}: unknown step node ${s}`);
  });
  return { errors, warnings, nodes: byId, flows };
}

const pointsOf = (size) => SIZE_POINTS[size];

/** Repo-relative path of an Epic's file: the one on disk, else the name `epicFileName` would give it. */
function epicFilePath(b, epic) {
  const name = (b.files ?? []).find((f) => f.epic === epic)?.name ?? epicFileName(epic, b.epics.find((e) => e.id === epic)?.title ?? '');
  return path.posix.join(EPIC_DIR, name);
}

/**
 * Every backlog check. `backlog` is the markdown or the `parseBacklog` result. `regression`
 * (`readRegressionState`) switches the regression marker rules on; absent → not adopted, surface
 * `unknown`, so none of them fires.
 */
export function checkBacklog({ backlog, inventory, system, regression = { adopted: false, surface: 'unknown' }, adoption = NO_ADOPTION }) {
  const b = typeof backlog === 'string' ? parseBacklog(backlog) : backlog;
  if (b.legacy) return { errors: [], warnings: [], legacy: true };
  if (b.preScope) return { errors: [PRE_SCOPE_MESSAGE], warnings: [], legacy: false, preScope: true };
  if (b.preDetail) return { errors: [PRE_DETAIL_MESSAGE], warnings: [], legacy: false, preDetail: true };
  // A dropped table (missing column) would make every check below fail on an empty list — report
  // the structural problem alone instead of that cascade.
  if (b.problems.length) return { errors: [...b.problems], warnings: [] };
  const errors = [];
  const warnings = [];
  const inv = inventory ?? { ids: new Map(), flows: [] };

  // --- system integrity first: Node resolution below needs a sane node set
  let sys = null;
  if (system) {
    sys = checkSystem(system);
    errors.push(...sys.errors);
    warnings.push(...sys.warnings);
  }

  // --- epics
  const epicIds = new Set(b.epics.map((e) => e.id));
  const seenEpic = new Set();
  for (const e of b.epics) {
    if (seenEpic.has(e.id)) errors.push(`duplicate Epic id ${e.id}`);
    seenEpic.add(e.id);
    if (!EPIC_ID.test(e.id)) errors.push(`Epic ${e.id}: id must match E<n>`);
    for (const d of e.deps) if (!epicIds.has(d)) errors.push(`Epic ${e.id}: unknown dependency ${d}`);
  }
  const epicCycle = findCycle(epicIds, (id) => b.epics.find((e) => e.id === id)?.deps ?? []);
  if (epicCycle) errors.push(`Epic dependency cycle: ${epicCycle.join(' → ')}`);

  // --- tasks: cells
  const taskIds = new Set();
  const byId = new Map();
  for (const t of b.tasks) {
    if (taskIds.has(t.id)) errors.push(`duplicate Task id ${t.id}`);
    taskIds.add(t.id);
    byId.set(t.id, t);
    if (!TASK_ID.test(t.id)) errors.push(`Task ${t.id}: id must match E<n>-<m>`);
    else if (t.id.split('-')[0] !== t.epic) errors.push(`Task ${t.id}: Epic cell ${t.epic || '(empty)'} does not match the id prefix`);
    if (!epicIds.has(t.epic)) errors.push(`Task ${t.id}: Epic ${t.epic || '(empty)'} not in Epic map`);
    if (!TASK_TYPES.has(t.type)) errors.push(`Task ${t.id}: Type ${t.type || '(empty)'} not in story/tech`);
    if (pointsOf(t.size) === undefined) errors.push(`Task ${t.id}: Size ${t.size || '(empty)'} not in M/H/XH`);
    else if (t.pts !== pointsOf(t.size)) errors.push(`Task ${t.id}: Pts ${Number.isNaN(t.pts) ? '(not a number)' : t.pts} ≠ ${pointsOf(t.size)} for Size ${t.size}`);
    // A live COULD goes to the one aggregated retirement error below; a withdrawn one is history.
    if (!SCOPES.includes(t.scope) && t.scope !== 'COULD') errors.push(`Task ${t.id}: Scope ${t.scope || '(empty)'} must be CORE or MUST`);
    if (!TASK_STATUSES.has(t.status)) errors.push(`Task ${t.id}: Status ${t.status || '(empty)'} not in TODO/WIP/DONE/BLOCKED`);
    if (sys && t.node && !sys.nodes.has(t.node)) errors.push(`Task ${t.id}: unknown Node ${t.node} (not in docs/map/system.yaml)`);
  }

  // --- tasks: DAG
  for (const t of b.tasks) {
    for (const d of t.deps) {
      if (!taskIds.has(d)) { errors.push(`Task ${t.id}: unknown dependency ${d}`); continue; }
      // Scope order binds planned work only: a withdrawn Task on either side raises nothing.
      const dep = byId.get(d);
      if (t.withdrawn || dep.withdrawn || !SCOPES.includes(t.scope) || !SCOPES.includes(dep.scope)) continue;
      if (t.scope === 'CORE' && dep.scope !== 'CORE') errors.push(`Task ${t.id}: CORE Task depends on ${d} (${dep.scope}) — CORE cannot wait on later work`);
    }
  }
  const retired = couldRetiredError(b.tasks);
  if (retired) errors.push(retired);
  const taskCycle = findCycle(taskIds, (id) => byId.get(id).deps);
  if (taskCycle) errors.push(`dependency cycle: ${taskCycle.join(' → ')}`);

  // --- Relates: one canonical unordered pair however it is declared
  const pairs = new Map();
  for (const t of b.tasks) {
    for (const x of t.relates) {
      if (x === t.id) { errors.push(`Task ${t.id}: Relates itself`); continue; }
      if (!taskIds.has(x)) { errors.push(`Task ${t.id}: unknown Relates target ${x}`); continue; }
      const [a, c] = t.id < x ? [t.id, x] : [x, t.id];
      pairs.set(`${a}|${c}`, [a, c]);
    }
  }
  for (const [a, c] of pairs.values()) {
    const A = byId.get(a);
    const C = byId.get(c);
    if (A.deps.includes(c) || C.deps.includes(a)) errors.push(`Tasks ${a} and ${c}: both Depends on and Relates — one relation per pair`);
    const gone = [A, C].filter((t) => t.withdrawn).map((t) => t.id);
    if (gone.length) warnings.push(`Relates ${a} ↔ ${c}: ${gone.join(' and ')} ${gone.length > 1 ? 'are' : 'is'} withdrawn`);
  }

  // --- Chain: advisory, validated, never scheduled
  for (const t of b.tasks) if (t.chain && !CHAIN_TOKEN.test(t.chain)) errors.push(`Task ${t.id}: Chain ${t.chain} must be a kebab token`);
  for (const [token, ch] of chainPaths(b.tasks.filter((t) => !t.chain || CHAIN_TOKEN.test(t.chain)))) {
    for (const p of ch.problems) errors.push(`chain ${token}: ${p}`);
    if (ch.members.length === 1) warnings.push(`chain ${token}: single member`);
    if (ch.members.length > 4) warnings.push(`chain ${token}: ${ch.members.length} members — consider one Task or a split`);
    for (const id of ch.members) if (byId.get(id)?.withdrawn) warnings.push(`chain ${token}: broken by withdrawal of ${id}`);
  }

  // --- epic points = sum of tasks
  for (const e of b.epics) {
    const sum = b.tasks.filter((t) => t.epic === e.id && pointsOf(t.size) !== undefined).reduce((a, t) => a + pointsOf(t.size), 0);
    if (Number.isNaN(e.pts)) errors.push(`Epic ${e.id}: Pts is not a number`);
    else if (e.pts !== sum) errors.push(`Epic ${e.id}: Pts ${e.pts} ≠ ${sum} (sum of its Tasks)`);
  }

  // --- one Jira key, one row: Epic map and Task table together, withdrawn rows included (a
  // withdrawn row still owns its issue); create-only sync is idempotent by the row's cell
  const keyRow = new Map();
  for (const row of [...b.epics, ...b.tasks]) {
    const key = jiraKeyOf(row);
    if (!key) continue;
    if (keyRow.has(key)) errors.push(`Jira key ${key} leads the Jira cells of ${keyRow.get(key)} and ${row.id} (one key, one row)`);
    else keyRow.set(key, row.id);
  }

  // --- Epic files: one per Epic, a block per live Task in its own Epic's file
  const { detail, files, details } = b;
  if (!DETAILS.includes(detail)) errors.push('backlog header: **Detail:** must be `structure` or `full`');
  const fileOf = new Map();
  for (const f of files) {
    if (fileOf.has(f.epic)) errors.push(`Epic ${f.epic}: two Epic files (${fileOf.get(f.epic)}, ${f.name})`);
    else fileOf.set(f.epic, f.name);
    if (!epicIds.has(f.epic)) errors.push(`Epic file ${f.name}: Epic ${f.epic} not in the Epic map`);
  }
  const hasBlock = new Set();
  for (const f of files) {
    for (const id of f.taskIds) {
      const t = byId.get(id);
      if (!t) { errors.push(`${f.name}: Task ${id} not in the Task table`); continue; }
      if (t.epic !== f.epic) errors.push(`${f.name}: Task ${id} belongs to Epic ${t.epic}`);
      else hasBlock.add(id);
    }
  }
  const epicPath = (epic) => epicFilePath(b, epic);
  for (const t of b.tasks) {
    if (!t.withdrawn && !hasBlock.has(t.id)) errors.push(`Task ${t.id}: no \`## ${t.id} — …\` block in the Epic file of ${t.epic} (${epicPath(t.epic)})`);
  }

  // --- acceptance criteria
  const acCount = new Map();
  const seenAc = new Set();
  for (const ac of b.acs) {
    if (!AC_ID.test(ac.id)) { errors.push(`malformed AC id ${ac.id} (expected E<n>-<m>.AC<k>)`); continue; }
    if (seenAc.has(ac.id)) errors.push(`duplicate AC definition ${ac.id} (${ac.file} line ${ac.line}) — /qa-verify keys criteria by id`);
    seenAc.add(ac.id);
    if (!taskIds.has(ac.task)) errors.push(`AC ${ac.id}: Task ${ac.task} not in Task table`);
    // Only a criterion where /qa-verify will find it counts toward "Task has ≥1 AC".
    if (ac.block === null || !ac.inCriteria) { errors.push(`${ac.id} defined outside a Task's ### Acceptance criteria (${ac.file} line ${ac.line})`); continue; }
    if (ac.block !== ac.task) { errors.push(`AC ${ac.id} defined under ## ${ac.block} — expected ## ${ac.task} (${ac.file})`); continue; }
    acCount.set(ac.task, (acCount.get(ac.task) ?? 0) + 1);
  }
  for (const ac of b.strayAcs) {
    const where = byId.has(ac.task) ? epicPath(byId.get(ac.task).epic) : '.agents/backlog/E<n>-<slug>.md';
    errors.push(`${ac.id} defined in .agents/backlog.md (line ${ac.line}) — criteria live in the Task's block of its Epic file (${where})`);
  }
  // "≥ 1 criterion under `full`" is judged by checkAgainstRoot: only the resolver knows whether an
  // approved spec in Ref owns a Task's criteria.
  const undetailed = [];
  for (const t of b.tasks) {
    const n = acCount.get(t.id) ?? 0;
    if (!t.withdrawn && hasBlock.has(t.id)) {
      const where = epicPath(t.epic);
      const d = details.get(t.id) ?? {};
      if (detail === 'structure' && n === 0 && !d.summary) errors.push(`Task ${t.id}: no **Summary:** line (${where})`);
      // A client-owned description is read from the issue, never detailed here; under an invalid
      // record a keyed Task's description may be client-owned, so no local text is asked for.
      const clientDescription = adoption.rows.get(t.id)?.description === 'client';
      const blocked = blockedByRecord(adoption, t);
      if (detail === 'full' && !clientDescription && !blocked && (!d.goal || !d.inScope || !d.outOfScope)) undetailed.push(t.id);
    }
    if (t.size === 'XH' && t.type === 'story' && n > 5) warnings.push(`Task ${t.id}: XH story with ${n} criteria — split it (workflow steps, business-rule variations, …)`);
  }
  if (undetailed.length) {
    const rest = undetailed.length - 5;
    warnings.push(`${undetailed.length} Task(s) without Goal / In scope / Out of scope (${undetailed.slice(0, 5).join(', ')}${rest > 0 ? `, +${rest}` : ''}) — /setup:create-backlog details them`);
  }

  // --- traces (withdrawn Tasks keep valid ids but no longer cover anything)
  const live = b.tasks.filter((t) => !t.withdrawn);
  const traced = new Set();
  for (const t of b.tasks) {
    for (const id of t.traces) {
      const def = inv.ids.get(id);
      if (!def) { errors.push(`Task ${t.id}: unknown trace ${id}`); continue; }
      if (t.withdrawn) continue;
      // History rule (#531): a Task protected by its row keeps an inactive architecture trace; coverage moves to the successor.
      if (ARCH_ID.test(id) && rowProtected(t) && (def.state === 'withdrawn' || def.state === 'superseded')) {
        warnings.push(`Task ${t.id} (${t.status || '—'}) traces ${id} (${def.state}) — history; coverage comes from ${def.successor ?? 'none'}`);
        continue;
      }
      if (def.state === 'withdrawn') errors.push(`Task ${t.id}: traces withdrawn ${id}`);
      // A superseded requirement is protected history for work already built on it; an AD on an unprotected row is not.
      else if (def.state === 'superseded' && REGISTER_ID.test(id)) warnings.push(`Task ${t.id} traces ${id} (superseded by ${def.successor}${def.decision ? ` per ${def.decision}` : ''}) — protected history or stale trace?`);
      else if (def.state === 'superseded') errors.push(`Task ${t.id}: traces ${id}, superseded by ${def.successor} — trace ${def.successor} instead`);
      traced.add(id);
    }
    if (!t.withdrawn && t.type === 'tech' && t.traces.length === 0 && !qualityMarker(t.title)?.known) warnings.push(`Task ${t.id}: tech Task with no trace (AD-n / NFR-n)`);
  }
  if (!taskCycle) { const q = qualityChecks(b, live, regression); errors.push(...q.errors); warnings.push(...q.warnings); }
  warnings.push(...regressionChecks(b, live, regression));
  // --- outside rows: work the dev team needs but does not do; their traces count for coverage
  const tracedOutside = new Set();
  const seenOutside = new Set();
  for (const x of b.outside) {
    if (!OUTSIDE_ID.test(x.id)) errors.push(`outside ${x.id || `row (line ${x.line})`}: id must match X-<n>`);
    if (seenOutside.has(x.id)) errors.push(`duplicate outside id ${x.id}`);
    seenOutside.add(x.id);
    for (const [cell, ids] of [['Needed by', x.neededBy], ['Starts after', x.startsAfter]]) {
      for (const id of ids) {
        if (!taskIds.has(id)) errors.push(`outside ${x.id}: ${cell} ${id} is not a Task`);
        // The plan reads a withdrawn Task as gone: the row would silently stop gating or waiting.
        else if (byId.get(id).withdrawn) warnings.push(`outside ${x.id}: ${cell} ${id} is withdrawn — name the Task that replaces it, or drop the id`);
      }
    }
    for (const id of x.traces) {
      const def = inv.ids.get(id);
      if (!def) { errors.push(`outside ${x.id}: unknown trace ${id}`); continue; }
      // No build history to protect: anything but an active id is an error here.
      if (def.state !== 'active') { errors.push(`outside ${x.id}: traces ${def.state} ${id}`); continue; }
      tracedOutside.add(id);
    }
  }
  // One wait graph: a Task waits for its prerequisites and for the outside items it needs, an item
  // for its `Starts after` Tasks. Withdrawn Tasks are out, as in the plan. The Task DAG alone is
  // acyclic here, so a cycle always runs through an outside row.
  if (!taskCycle) {
    const liveTask = (id) => byId.has(id) && !byId.get(id).withdrawn;
    const rows = new Map(b.outside.filter((x) => OUTSIDE_ID.test(x.id)).map((x) => [x.id, x]));
    const itemsOf = new Map();
    for (const x of rows.values()) for (const n of x.neededBy) itemsOf.set(n, [...(itemsOf.get(n) ?? []), x.id]);
    const nodes = new Set([...b.tasks.filter((t) => !t.withdrawn).map((t) => t.id), ...rows.keys()]);
    const waitsFor = (id) => (rows.has(id) ? rows.get(id).startsAfter.filter(liveTask) : [...byId.get(id).deps.filter(liveTask), ...(itemsOf.get(id) ?? [])]);
    const loop = findCycle(nodes, waitsFor);
    if (loop) errors.push(`outside rows: wait cycle ${loop.join(' → ')} — an item and the Tasks around it wait for each other`);
  }
  errors.push(...(inv.problems ?? []));
  for (const [id, def] of inv.ids) {
    if (!(REGISTER_ID.test(id) || AD_ID.test(id)) || def.state !== 'superseded') continue;
    if (def.successor === id) errors.push(`${id}: superseded by itself`);
    else if (!inv.ids.has(def.successor)) errors.push(`${id}: superseded by ${def.successor}, which is not defined`);
    else if (supersedesOtherKind(id, def)) errors.push(`${id}: superseded by ${def.successor}, a different kind`);
  }
  if (b.scopeRev && inv.scopeRev && b.scopeRev !== inv.scopeRev) {
    warnings.push(`backlog generated at scope ${b.scopeRev}, register is ${inv.scopeRev} — reconcile the backlog (/update-backlog)`);
  }
  const hasRequirements = [...inv.ids.keys()].some((id) => id.startsWith('R-'));
  if (hasRequirements) {
    for (const [id, def] of inv.ids) {
      if (def.state === 'active' && /^(R|NFR)-\d+$/.test(id) && !traced.has(id) && !tracedOutside.has(id)) errors.push(`${id}: no Task and no outside row traces it`);
    }
  }
  const liveFlows = inv.flows.filter((f) => !f.withdrawn);
  for (const f of liveFlows.filter((x) => x.critical)) {
    for (const a of f.activities.filter((x) => !x.withdrawn)) {
      if (!live.some((t) => (t.scope === 'CORE' || t.scope === 'MUST') && t.traces.includes(a.id))) errors.push(`${a.id} (critical flow ${f.id}): no CORE or MUST Task traces it`);
    }
  }
  if (sys && liveFlows.length) {
    const flowIds = new Set(liveFlows.map((f) => f.id));
    for (const f of sys.flows) if (f.fl !== undefined && !flowIds.has(f.fl)) errors.push(`system.yaml: flow ${f.id}: fl ${f.fl} not in docs/discovery.md`);
    for (const f of liveFlows.filter((x) => x.critical)) {
      if (!sys.flows.some((s) => s.fl === f.id && s.critical === true)) errors.push(`system.yaml: critical ${f.id} has no flow with critical: true`);
    }
  }

  if (sys) {
    const used = new Set(live.map((t) => t.node).filter(Boolean));
    for (const [id, n] of sys.nodes) if (n.kind === 'leaf' && !used.has(id)) warnings.push(`leaf ${id}: no Task targets it`);
  }
  if (!errors.length && live.length) warnings.push(...scopeWarnings(live));
  const outsideCovered = [...tracedOutside].filter((id) => !traced.has(id)).sort(byIdAsc);
  return { errors, warnings, legacy: false, outsideCovered };
}

/** Scope advisories over a valid DAG of live Tasks: no CORE at all, and CORE Tasks nothing later needs. */
function scopeWarnings(live) {
  const core = live.filter((t) => t.scope === 'CORE');
  if (!core.length) return [NO_CORE_WARNING];
  const later = live.filter((t) => t.scope !== 'CORE' && !qualityMarker(t.title)?.known);
  if (!later.length) return [];
  // Every Task some live non-CORE product Task needs, directly or transitively.
  const byId = new Map(live.map((t) => [t.id, t]));
  const needed = new Set();
  const walk = (t) => { for (const d of t.deps) if (byId.has(d) && !needed.has(d)) { needed.add(d); walk(byId.get(d)); } };
  later.forEach(walk);
  return core.filter((t) => !needed.has(t.id)).map((t) => `Task ${t.id}: CORE, but nothing outside CORE depends on it — candidate to leave CORE`);
}

/** The quality marker of every live Task (`q`) and the product Tasks — live CORE/MUST rows that carry no marker. */
function qualityIndex(live) {
  const q = new Map(live.map((t) => [t.id, qualityMarker(t.title)]));
  return { q, product: live.filter((t) => !q.get(t.id) && (t.scope === 'CORE' || t.scope === 'MUST')) };
}

/**
 * The closing audits that do not yet wait for every open CORE/MUST product Task: per closing marker
 * the newest live audit (any status — a re-audit supersedes an earlier one), when its Status is TODO
 * or BLOCKED. `[{ id, marker, status, missing }]` in table order, `missing` = the sinks of the
 * product Tasks it cannot reach. Shared by `qualityChecks` and backlog-migrate.mjs.
 */
export function auditGaps(live) {
  const { q, product } = qualityIndex(live);
  if (!product.length) return [];
  const byId = new Map(live.map((t) => [t.id, t]));
  // "Waits for" walks open Tasks only, as delivery-plan.mjs does (a DONE Task is dropped there, so a path through it is no wait).
  const open = (t) => t.status !== 'DONE';
  const ancestors = (t) => { const seen = new Set(); const walk = (x) => { for (const d of x.deps) { const y = byId.get(d); if (y && open(y) && !seen.has(d)) { seen.add(d); walk(y); } } }; walk(t); return seen; };
  const sinks = (ids) => [...ids].filter((id) => !product.some((t) => ids.has(t.id) && t.deps.includes(id))).sort(byIdAsc);
  const newest = new Map();
  for (const t of live) {
    const m = q.get(t.id);
    if (m?.known && m.kind === 'closing' && (!newest.has(m.marker) || byIdAsc(t.id, newest.get(m.marker)) > 0)) newest.set(m.marker, t.id);
  }
  const gaps = [];
  for (const t of live) {
    const m = q.get(t.id);
    if (!m?.known || m.kind !== 'closing' || newest.get(m.marker) !== t.id || (t.status !== 'TODO' && t.status !== 'BLOCKED')) continue;
    const anc = ancestors(t);
    const missing = new Set(product.filter(open).map((p) => p.id).filter((id) => !anc.has(id)));
    if (missing.size) gaps.push({ id: t.id, marker: m.marker, status: t.status, missing: sinks(missing) });
  }
  return gaps;
}

/** Quality Tasks (quality-tasks.md) over a valid DAG: closing audits wait for all product work, the recurring cadence, and nothing left unplanned. */
function qualityChecks(b, live, regression) {
  const errors = [];
  const warnings = [];
  const { q, product } = qualityIndex(live);
  if (!product.length) return { errors, warnings };
  const gaps = new Map(auditGaps(live).map((g) => [g.id, g]));
  const points = product.reduce((a, t) => a + (pointsOf(t.size) ?? 0), 0);
  const n = Math.max(QUALITY_MIN_OCCURRENCES, Math.ceil(points / QUALITY_CADENCE_POINTS));
  const known = Object.keys(QUALITY_MARKERS).map((k) => `[${k}]`).join(', ');
  const conditional = Object.entries(QUALITY_MARKERS).filter(([, d]) => d.conditional).map(([k]) => `[${k}]`).join(' and ');
  for (const t of live) {
    const m = q.get(t.id);
    if (!m) continue;
    if (!m.known) { warnings.push(`Task ${t.id}: unknown quality marker [${m.marker}] — use one of ${known}`); continue; }
    // Without .claude/regression.json no regression rule fires (quality-tasks.md → Regression).
    if (m.kind === 'regression' && !regression.adopted) continue;
    const sizes = m.sizes ?? [m.size];
    if (t.type !== 'tech' || t.scope !== 'MUST' || !sizes.includes(t.size)) warnings.push(`Task ${t.id} [${m.marker}]: expected tech · ${sizes.join(' or ')} · MUST, found ${t.type} · ${t.size} · ${t.scope}`);
    const gap = gaps.get(t.id);
    if (gap) errors.push(`Task ${t.id} [${m.marker}]: a closing audit must wait for every live CORE/MUST product Task — add ${gap.missing.join(', ')} to Depends on`);
    if (m.kind === 'recurring' && m.occurrence !== null && t.status !== 'DONE' && !t.deps.length) warnings.push(`Task ${t.id} [${m.marker}]: occurrence ${m.occurrence} has no Depends on — it would be free on day one; place it after its share of the product work`);
  }
  for (const [marker, def] of Object.entries(QUALITY_MARKERS)) {
    if (def.kind !== 'recurring' || !def.planned) continue;
    const k = live.filter((t) => q.get(t.id)?.marker === marker && q.get(t.id).occurrence !== null).length;
    if (k > 0 && k !== n) warnings.push(`[${marker}]: ${k} occurrence(s) planned, ${n} expected for ${points} CORE/MUST product points (one per ${QUALITY_CADENCE_POINTS}, at least ${QUALITY_MIN_OCCURRENCES}) — add or withdraw one with /update-backlog`);
  }
  // A reminder's unnumbered Task does not plan a recurring command; a numbered occurrence does.
  const planned = new Set([...q.values()].filter((m) => m?.known && (m.kind !== 'recurring' || m.occurrence !== null)).map((m) => m.marker));
  const ruledOut = new Set(b.ruledOut ?? []);
  const missing = Object.entries(QUALITY_MARKERS).filter(([marker, def]) => def.planned && !planned.has(marker) && !(def.conditional && ruledOut.has(marker))).map(([marker]) => `[${marker}]`);
  if (missing.length) warnings.push(`quality Tasks not planned: ${missing.join(', ')} — add them with /update-backlog (.claude/skills/backlog/quality-tasks.md); only ${conditional} may be ruled out under ## Consciously out of scope`);
  return { errors, warnings };
}

/** The regression Tasks (quality-tasks.md → Regression): planned when adopted, else ruled out on a web surface. Warnings only. */
function regressionChecks(b, live, regression) {
  const warnings = [];
  const markerOf = (t) => qualityMarker(t.title)?.marker;
  const has = (marker) => live.some((t) => markerOf(t) === marker);
  const ruledOut = (b.ruledOut ?? []).includes('regression:foundation');
  if (regression.adopted) {
    const missing = ['regression:foundation', 'regression:baseline'].filter((m) => !has(m)).map((m) => `[${m}]`);
    if (missing.length) warnings.push(`regression Tasks not planned: ${missing.join(', ')} — add them with /update-backlog (.claude/skills/backlog/quality-tasks.md → Regression)`);
    if (ruledOut) warnings.push('regression adopted (.claude/regression.json): the rule-out of [regression:foundation] under ## Consciously out of scope does not count — plan the regression Tasks');
    const baselines = live.filter((t) => markerOf(t) === 'regression:baseline').length;
    if (baselines > 3) warnings.push(`[regression:baseline]: ${baselines} live Tasks planned, at most 3`);
  } else if (regression.surface === 'web' && !has('regression:foundation') && !has('regression:baseline') && !ruledOut) {
    warnings.push('regression neither planned nor ruled out — app_surface web and no .claude/regression.json: plan [regression:foundation] and [regression:baseline], or rule out [regression:foundation] under ## Consciously out of scope (.claude/skills/backlog/quality-tasks.md → Regression)');
  }
  return warnings;
}

/**
 * The tag rules on the current criteria (`resolveTask`), only when regression is adopted: every
 * tag-form problem is an error naming the criterion; under `**Detail:** full` every live critical
 * flow needs a `[reg P0]` criterion on the Tasks that trace it, and a backlog with no tag at all warns.
 */
export function regressionTagChecks(root, parsed, inventory, regression) {
  const errors = [];
  const warnings = [];
  if (!regression?.adopted) return { errors, warnings };
  const live = parsed.tasks.filter((t) => !t.withdrawn);
  const p0 = new Set();
  let valid = 0;
  for (const t of live) {
    for (const c of resolveTask(root, parsed, t).current) {
      const tag = regressionTag(c.text);
      if (c.withdrawn || tag.withdrawn) continue;
      if (tag.problem) { errors.push(`${REGRESSION_TAG_PREFIX} ${c.id}: ${tag.problem}`); continue; }
      if (!tag.priority) continue;
      valid += 1;
      if (tag.priority === 'P0') p0.add(t.id);
    }
  }
  if (parsed.detail !== 'full') return { errors, warnings };
  if (valid === 0) warnings.push('regression adopted (.claude/regression.json) but no criterion carries a [reg P0|P1|P2] tag — /setup:create-backlog tags them');
  const { rows } = adoptionFor(root, parsed);
  for (const f of (inventory?.flows ?? []).filter((x) => x.critical && !x.withdrawn)) {
    const ids = new Set([f.id, ...f.activities.filter((a) => !a.withdrawn).map((a) => a.id)]);
    const tracing = live.filter((t) => t.traces.some((id) => ids.has(id))).map((t) => t.id).sort(byIdAsc);
    if (!tracing.length || tracing.some((id) => p0.has(id))) continue;
    // Client-owned criteria are tagged in Jira, if at all: not checkable here.
    const keys = tracing.map((id) => (rows.get(id)?.criteria === 'client' ? rows.get(id).key : null));
    if (keys.every(Boolean)) warnings.push(`${REGRESSION_TAG_PREFIX} ${f.id} carried by client-owned criteria of ${keys.join(', ')} — not checked locally`);
    else errors.push(`${REGRESSION_TAG_PREFIX} ${f.id} (critical flow): no [reg P0] criterion on the Tasks that trace it (${tracing.join(', ')})`);
  }
  return { errors, warnings };
}

/**
 * Chains by token: `members` (id order), `ids` (the walked `Depends on` path — order is the DAG's,
 * never the table's) and `problems` (span / linearity). Withdrawn members stay in, so a withdrawal
 * does not reshape the path.
 */
export function chainPaths(tasks) {
  const groups = new Map();
  for (const t of tasks) if (t.chain) groups.set(t.chain, [...(groups.get(t.chain) ?? []), t]);
  const out = new Map();
  for (const [token, members] of [...groups].sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0))) {
    const ids = new Set(members.map((t) => t.id));
    const sorted = members.map((t) => t.id).sort(byIdAsc);
    const problems = [];
    const epics = [...new Set(members.map((t) => t.epic))];
    if (epics.length > 1) problems.push(`members span Epics ${epics.join(', ')}`);
    const nodes = [...new Set(members.map((t) => t.node ?? '—'))];
    if (nodes.length > 1) problems.push(`members span Nodes ${nodes.join(', ')}`);
    const inner = new Map(members.map((t) => [t.id, t.deps.filter((d) => ids.has(d))]));
    const heads = sorted.filter((id) => inner.get(id).length === 0);
    const multiDep = sorted.filter((id) => inner.get(id).length > 1);
    const fanOut = sorted.filter((id) => sorted.filter((o) => inner.get(o).includes(id)).length > 1);
    const path = [];
    if (heads.length === 1) {
      const seen = new Set();
      for (let cur = heads[0]; cur && !seen.has(cur); cur = sorted.find((o) => inner.get(o).includes(cur))) { seen.add(cur); path.push(cur); }
    }
    const detail = [];
    if (heads.length !== 1) detail.push(`${heads.length} heads`);
    if (multiDep.length) detail.push(`${multiDep.join(', ')} depends on more than one member`);
    if (fanOut.length) detail.push(`${fanOut.join(', ')} is depended on by more than one member`);
    if (!detail.length && path.length !== sorted.length) detail.push(`path reaches ${path.length} of ${sorted.length} members`);
    if (detail.length && sorted.length > 1) problems.push(`not one linear Depends on path (${detail.join('; ')})`);
    out.set(token, { members: sorted, ids: path.length ? path : sorted, problems });
  }
  return out;
}

/**
 * A Task on a done plan's `**Tasks:**` line and on no active plan's is delivered: it must be
 * `DONE` with one of those plans (and its spec, when named) in `Ref`. Advisory only. A Task with a
 * `Jira` key skips the Status part — a reopen refreshed from Jira legitimately overrides the plan. A
 * GitHub issue number in that cell (`#42`, written by /github-sync) does not: nothing refreshes it.
 */
export function staleTaskWarnings(tasks, plans) {
  const warnings = [];
  for (const f of deliveryFacts(tasks, plans)) {
    if (f.activePlans.length) continue;
    const ref = f.task.ref ?? '';
    const paths = f.donePlans;
    const problems = [];
    if (f.task.status !== 'DONE' && !JIRA_KEY.test(f.task.jira ?? '')) problems.push(`Status ${f.task.status || '(empty)'}, not DONE`);
    if (!paths.some((p) => ref.includes(p))) problems.push(`Ref lacks a done plan (${paths.join(', ')})`);
    if (f.specs.length && !f.specs.some((s) => ref.includes(s))) problems.push(`Ref lacks its spec (${f.specs.join(', ')})`);
    if (problems.length) warnings.push(`Task ${f.id}: delivered by ${paths[0]} but ${problems.join('; ')}`);
  }
  return warnings;
}

/**
 * The delivery facts of every live Task at least one done plan lists — no skip rules (the drift
 * sync and `staleTaskWarnings` filter them their own way): `{ id, task, activePlans, donePlans,
 * specs, expectedStatus, statusDiffers }`; `expectedStatus` follows /execute's whole-Task rule
 * (`WIP` while an active plan still lists the Task, else `DONE`).
 */
export function deliveryFacts(tasks, plans) {
  const facts = [];
  for (const t of tasks) {
    if (t.withdrawn) continue;
    const delivered = plans.done.filter((p) => p.ids.includes(t.id));
    if (!delivered.length) continue;
    const donePlans = delivered.map((p) => p.path);
    const activePlans = plans.active.filter((p) => p.ids.includes(t.id)).map((p) => p.path);
    const specs = [...new Set(delivered.map((p) => p.spec).filter(Boolean))];
    const expectedStatus = activePlans.length ? 'WIP' : 'DONE';
    facts.push({ id: t.id, task: t, activePlans, donePlans, specs, expectedStatus, statusDiffers: t.status !== expectedStatus });
  }
  return facts;
}

// ---------------------------------------------------------------------------------------------
// Rendering
// ---------------------------------------------------------------------------------------------

// Numeric-aware so E1-2 sorts before E1-10.
export const byIdAsc = new Intl.Collator('en', { numeric: true }).compare;

/** Markdown for the `storymap` region: one table per flow (critical first), Scopes × activities. */
export function renderStoryMap(tasks, flows) {
  const live = (flows ?? []).filter((f) => !f.withdrawn);
  if (!live.length) return '';
  const planned = tasks.filter((t) => !t.withdrawn);
  const ordered = [...live.filter((f) => f.critical), ...live.filter((f) => !f.critical)];
  const scopes = SCOPES.filter((s) => planned.some((t) => t.scope === s));
  const out = [];
  for (const f of ordered) {
    const acts = f.activities.filter((a) => !a.withdrawn);
    out.push(`### ${f.id} — ${f.name || f.id}${f.critical ? ' (critical)' : ''}`, '');
    if (!acts.length) { out.push('_No backbone activities in docs/discovery.md._', ''); continue; }
    out.push(`| Scope | ${acts.map((a) => (a.name ? `${a.id} ${a.name}` : a.id)).join(' | ')} |`);
    out.push(`|-------|${acts.map(() => '---').join('|')}|`);
    for (const s of scopes) {
      const cells = acts.map((a) => planned.filter((t) => t.scope === s && t.traces.includes(a.id)).map((t) => t.id).join(', ') || '—');
      out.push(`| ${s} | ${cells.join(' | ')} |`);
    }
    out.push('');
  }
  return out.join('\n').trimEnd();
}

const escapeRegExp = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

/** The region `--write` regenerates in `.agents/backlog.md`, with its literal markers. */
export const REGIONS = {
  storymap: { begin: '<!-- storymap:begin -->', end: '<!-- storymap:end -->' },
};

/**
 * Offsets of every `<!-- name:begin -->` / `<!-- name:end -->` pair in `md`, keyed by name. Throws
 * when a marker is missing or duplicated, not alone on its line, `end` precedes `begin`, or two
 * regions overlap — the caller must not write anything in those cases.
 */
export function locateRegions(md, names) {
  const regions = {};
  for (const name of names) {
    const at = {};
    for (const side of ['begin', 'end']) {
      const marker = REGIONS[name]?.[side] ?? `<!-- ${name}:${side} -->`;
      const hits = [...md.matchAll(new RegExp(`^[ \\t]*${escapeRegExp(marker)}[ \\t]*$`, 'gm'))];
      const anywhere = md.split(marker).length - 1;
      if (anywhere === 0) throw new Error(`markers missing: ${marker}`);
      if (anywhere > 1) throw new Error(`marker ${marker} appears ${anywhere} times — expected exactly once`);
      if (hits.length !== 1) throw new Error(`marker ${marker} must be alone on its own line`);
      const start = hits[0].index + hits[0][0].indexOf(marker);
      at[side] = { start, end: start + marker.length };
    }
    if (at.end.start <= at.begin.start) throw new Error(`marker <!-- ${name}:end --> appears before <!-- ${name}:begin -->`);
    regions[name] = { begin: at.begin.end, end: at.end.start };
  }
  const list = Object.entries(regions);
  for (let i = 0; i < list.length; i += 1) {
    for (let j = i + 1; j < list.length; j += 1) {
      const [a, ra] = list[i]; const [b, rb] = list[j];
      if (ra.begin < rb.end && rb.begin < ra.end) throw new Error(`regions ${a} and ${b} overlap — each must be a separate block`);
    }
  }
  return regions;
}

/** Replace the body between `<!-- name:begin -->` and `<!-- name:end -->`; invalid markers throw (see `locateRegions`). */
export function replaceRegion(md, name, body) {
  const { begin, end } = locateRegions(md, [name])[name];
  return `${md.slice(0, begin)}\n${body}\n${md.slice(end)}`;
}

/** The generated `>` meta line under a Task heading in its Epic file — derived from the Task table row. */
export function renderMeta(task) {
  const pts = SIZE_POINTS[task.size] ?? task.pts;
  const line = `Size ${task.size} (${pts}) · Scope ${task.scope} · Depends on ${task.deps.join(', ') || '—'} · Traces ${task.traces.join(', ') || '—'}`;
  return `> ${task.withdrawn ? 'Withdrawn · ' : ''}${line}`;
}

/**
 * An Epic file with exactly one meta line directly under every Task heading the table knows: the
 * generated meta lines (`META_LINE`) right under the heading — blank lines between them included —
 * are replaced, none → one inserted. A `>` quote of another shape is content and stays, and so does
 * a blank line before non-meta content; a heading inside a fenced code block is no Task heading.
 * Everything else, and the file's line endings, stay as they are.
 */
export function renderEpicFile(text, backlog) {
  const eol = text.includes('\r\n') ? '\r\n' : '\n';
  const byId = new Map(backlog.tasks.map((t) => [t.id, t]));
  const lines = text.split(/\r?\n/);
  const out = [];
  const scan = fenceScanner();
  for (let i = 0; i < lines.length; i += 1) {
    out.push(lines[i]);
    if (scan(lines[i])) continue;
    const h = TASK_HEADING.exec(lines[i]);
    const task = h && byId.get(h[1]);
    if (!task) continue;
    // Drop every meta line in the run of blank / meta lines below the heading, with the blanks before it.
    let end = i;
    for (let j = i + 1; j < lines.length && (lines[j].trim() === '' || META_LINE.test(lines[j])); j += 1) {
      if (META_LINE.test(lines[j])) end = j;
    }
    i = end;
    out.push(renderMeta(task));
  }
  return out.join(eol);
}

// ---------------------------------------------------------------------------------------------
// Helpers for the writers: next free ids + the AC resolver, impact, candidate validation
// ---------------------------------------------------------------------------------------------

const SPEC_DATE = /(\d{4}-\d{2}-\d{2})-[^/]*\.md$/;
const maxNum = (ids, re) => Math.max(0, ...ids.map((id) => re.exec(id)).filter(Boolean).map((m) => Number(m[1])));

/**
 * One criterion's text from its bullet line and the continuation lines that belong to it: the
 * bullet after its id and separator, then each continuation trimmed. The one join every reader
 * hashes (the resolver here, regression/crosscheck.mjs for specs and plans).
 */
export function criterionText(lines) {
  return [acText(lines[0]), ...lines.slice(1).map((l) => l.trim())].join(' ');
}

/** AC definitions of `taskId` inside a spec's `## Acceptance Criteria` section only. */
function specCriteria(md, taskId) {
  const out = [];
  let inCriteria = false;
  let last = null;
  for (const line of md.split(/\r?\n/)) {
    if (/^##\s/.test(line)) { inCriteria = /^##\s+Acceptance criteria\b/i.test(line); last = null; continue; }
    if (!inCriteria) continue;
    const d = AC_DEFINITION.exec(line);
    if (d) {
      last = d[1].trim().split('.')[0] === taskId ? { id: d[1].trim(), lines: [line] } : null;
      if (last) out.push(last);
      continue;
    }
    if (last && /^\s+\S/.test(line) && !/^\s*[-*]\s+\*\*/.test(line)) last.lines.push(line);
    else last = null;
  }
  return out.map((a) => ({ id: a.id, text: criterionText(a.lines), outText: outboundText(a.lines) }));
}

/** `criterionText` of the same lines with each `[internal]` span cut per source line (empty parts add nothing). */
function outboundText(lines) {
  return [acText(stripInternal(lines[0])), ...lines.slice(1).map((l) => stripInternal(l).trim())].filter(Boolean).join(' ');
}

/** The existing `.md` files a Task's `Ref` cell names, in cell order: `{ path, bytes, md }` — each read once. */
export function refSpecs(root, task) {
  return (task.ref ?? '').split(',').map((s) => cleanId(s)).filter((p) => p.endsWith('.md')).map((p) => {
    const abs = path.resolve(root, p);
    const bytes = fs.existsSync(abs) ? fs.readFileSync(abs) : null;
    return { path: p, bytes, md: bytes?.toString('utf8') ?? null };
  }).filter((s) => s.md !== null);
}

/** The approved, dated specs with an `## Acceptance Criteria` section, by filename date (a stable sort: same-day specs keep `Ref` order, the last one wins). */
export function approvedSpecs(specs) {
  const day = (s) => SPEC_DATE.exec(s.path)[1];
  return specs
    .filter((s) => /^\*\*Status:\*\*\s*Approved/im.test(s.md) && /^##\s+Acceptance criteria\b/im.test(s.md) && SPEC_DATE.test(s.path))
    .sort((a, b) => (day(a) < day(b) ? -1 : day(a) > day(b) ? 1 : 0));
}

/** A criterion text that records a withdrawal — history, never a live criterion. */
export const isWithdrawnText = (text) => /^\(withdrawn\)/i.test(text);

// ---------------------------------------------------------------------------------------------
// Adoption — Jira work adopted into a local backlog (.agents/reference/jira-adoption.md, #468)
// ---------------------------------------------------------------------------------------------

export const ADOPTION_FILE = '.agents/backlog/adoption.md';
const ADOPTION_HEADER_FIELDS = ['Agreed with', 'Agreed on', 'Order author', 'Record'];
const ADOPTION_HEADER_LINE = new RegExp(`^\\*\\*(${ADOPTION_HEADER_FIELDS.join('|')}):\\*\\*[ \\t]*(.*)$`);
const OWNERSHIP_FIELDS = { criteria: ['client', 'local'], description: ['client', 'local'], order: ['local'], status: ['jira'] };
const OWNERSHIP_HEADING = /^##\s+Ownership\s*$/i;
const ADOPTED_HEADING = /^##\s+Adopted rows\s*$/i;
const NO_ADOPTION = Object.freeze({ present: false, problems: [], rows: new Map(), owners: Object.freeze({}), orderAuthor: null });

/**
 * `.agents/backlog/adoption.md` of `root` (or `file` — a candidate's record), validated against
 * `backlog`'s Task table: `{ present, problems, rows, owners }` — `rows` a Map of Task id →
 * `{ key, criteria, description, line }`, empty whenever there is a problem; `owners` the valid
 * `## Ownership` rows, whatever the rows table holds. Read only under plan owner `local` /
 * `legacy`; a record that resolves inside `.agents/sources` is a problem, never read. Validated
 * line by line, so a row cut off its table (a blank line before it) is a problem, not a silently
 * dropped row.
 */
export function readAdoption(root, backlog, file = path.join(root, ADOPTION_FILE)) {
  if (!fs.existsSync(file) || !backlogIsPlan(planOwner(root).owner)) return NO_ADOPTION;
  const realRoot = realPath(root) ?? path.resolve(root);
  if (inSources(sourcesRoot(realRoot), realPath(file))) {
    return { present: true, problems: ['adoption.md line 0: resolves inside .agents/sources — the backlog never reads the sources'], rows: new Map(), owners: {}, orderAuthor: null };
  }
  const lines = fs.readFileSync(file, 'utf8').split(/\r?\n/);
  const problems = [];
  const at = (i, what) => problems.push(`adoption.md line ${i}: ${what}`);
  const header = new Map();
  const tables = { ownership: null, adopted: null };
  let section = null;
  for (let i = 0; i < lines.length; i += 1) {
    const line = lines[i];
    const h = ADOPTION_HEADER_LINE.exec(line);
    if (h) {
      if (header.has(h[1])) at(i + 1, `second **${h[1]}:** line`);
      else header.set(h[1], { value: h[2].trim(), line: i + 1 });
      continue;
    }
    if (/^##\s/.test(line)) { section = OWNERSHIP_HEADING.test(line) ? 'ownership' : ADOPTED_HEADING.test(line) ? 'adopted' : 'other'; continue; }
    if (!line.trim().startsWith('|')) continue;
    if (!isSeparator(lines[i + 1] ?? '')) { at(i + 1, 'table row outside a table (rows sit right under their table\'s header and separator)'); continue; }
    // A table: its header, separator and the contiguous rows after them.
    const cells = splitCells(line).map(cleanId);
    const rows = [];
    let j = i + 2;
    for (; j < lines.length && lines[j].trim().startsWith('|'); j += 1) rows.push({ cells: splitCells(lines[j]), line: j + 1 });
    if (section !== 'ownership' && section !== 'adopted') at(i + 1, 'a table outside ## Ownership and ## Adopted rows');
    else if (tables[section]) at(i + 1, `a second table under ## ${section === 'ownership' ? 'Ownership' : 'Adopted rows'}`);
    else tables[section] = { cells, rows, line: i + 1 };
    i = j - 1;
  }
  for (const f of ADOPTION_HEADER_FIELDS) {
    const h = header.get(f);
    if (!h) at(0, `no **${f}:** line (${ADOPTION_HEADER_FIELDS.map((x) => `**${x}:**`).join(', ')})`);
    else if (h.value === '') at(h.line, `empty **${f}:** line`);
    else if (f === 'Agreed on' && !/^\d{4}-\d{2}-\d{2}$/.test(h.value)) at(h.line, `**Agreed on:** ${h.value} is not a date (YYYY-MM-DD)`);
  }
  const width = (t, n) => t.rows.filter((r) => r.cells.length !== n).forEach((r) => at(r.line, `row has ${r.cells.length} cell(s) (expected ${n})`));
  const own = tables.ownership;
  const owners = {};
  if (!own) at(0, 'no ## Ownership table (| Field | Owner |)');
  else if (own.cells.join('|') !== 'Field|Owner') at(own.line, '## Ownership header must be | Field | Owner |');
  else {
    width(own, 2);
    for (const r of own.rows.filter((x) => x.cells.length === 2)) {
      const field = cleanId(r.cells[0]).toLowerCase();
      const owner = cleanId(r.cells[1]).toLowerCase();
      const allowed = OWNERSHIP_FIELDS[field];
      if (!allowed) at(r.line, `unknown field ${field || '(empty)'} (${Object.keys(OWNERSHIP_FIELDS).join(', ')})`);
      else if (field in owners) at(r.line, `field ${field} twice`);
      else if (!allowed.includes(owner)) at(r.line, `${field} owner ${owner || '(empty)'} (${allowed.join(', ')})`);
      if (allowed && !(field in owners)) owners[field] = owner;
    }
    for (const f of Object.keys(OWNERSHIP_FIELDS)) if (!(f in owners)) at(0, `no ${f} row in ## Ownership (${Object.keys(OWNERSHIP_FIELDS).join(', ')})`);
  }
  const rows = new Map();
  const adopted = tables.adopted;
  if (!adopted) at(0, 'no ## Adopted rows table (| Task | Jira | Adopted on |)');
  else if (adopted.cells.join('|') !== 'Task|Jira|Adopted on') at(adopted.line, '## Adopted rows header must be | Task | Jira | Adopted on |');
  else {
    width(adopted, 3);
    const tasks = new Map(backlog.tasks.map((t) => [t.id, t]));
    const seen = new Set();
    const keys = new Set();
    const issueKey = new RegExp(`^${JIRA_ISSUE_KEY_SOURCE}$`);
    // One problem per row: the first rule it breaks.
    for (const r of adopted.rows.filter((x) => x.cells.length === 3)) {
      const id = cleanId(r.cells[0]);
      const key = cleanId(r.cells[1]);
      const task = tasks.get(id);
      const other = backlog.tasks.find((t) => t.id !== id && jiraKeyOf(t) === key);
      if (!task) at(r.line, `Task ${id || '(empty)'} not in the Task table`);
      else if (!issueKey.test(key)) at(r.line, `${key || '(empty)'} is not a Jira key (KEY-n)`);
      else if (seen.has(id)) at(r.line, `Task ${id} adopted twice`);
      else if (keys.has(key)) at(r.line, `key ${key} adopted twice`);
      else if (jiraKeyOf(task) !== key) at(r.line, `key ${key} is not the Jira cell of ${id} (${jiraKeyOf(task) ?? '—'})`);
      else if (other) at(r.line, `key ${key} also leads the Jira cell of ${other.id} (one key, one Task)`);
      else rows.set(id, { key, criteria: owners.criteria, description: owners.description, line: r.line });
      seen.add(id);
      keys.add(key);
    }
  }
  const orderAuthor = header.get('Order author')?.value || null;
  return { present: true, problems, rows: problems.length ? new Map() : rows, owners, orderAuthor };
}

/**
 * The `## Adopted rows` table of an adoption.md split into `lines`: `{ head, end }` — the index of
 * its header line and the index right after its last row (where appended rows go) — or null with
 * no such heading. The header is looked for up to the next `## ` heading.
 */
export function adoptedRowsSpan(lines) {
  const heading = lines.findIndex((l) => ADOPTED_HEADING.test(l));
  if (heading === -1) return null;
  let head = heading + 1;
  while (head < lines.length && !lines[head].trim().startsWith('|') && !/^##\s/.test(lines[head])) head += 1;
  let end = head;
  while (end < lines.length && lines[end].trim().startsWith('|')) end += 1;
  return { head, end };
}

/**
 * Why `<dir>/backlog/adoption.md` (a candidate's record) is more than the installed record plus
 * rows appended right after its `## Adopted rows` table's last row: `[]`, or the one problem
 * `adoption candidate changes the agreement — <what>; a candidate may only add adopted rows`.
 */
export function adoptionCandidateProblems(root, dir) {
  const fail = (what) => [`adoption candidate changes the agreement — ${what}; a candidate may only add adopted rows`];
  const installed = readIfExists(path.join(root, ADOPTION_FILE));
  const candidate = readIfExists(path.join(dir, 'backlog', 'adoption.md'));
  if (installed === null) return candidate === null ? [] : fail('no installed adoption.md');
  if (candidate === null) return fail('no backlog/adoption.md in the candidate');
  const I = installed.split('\n');
  const C = candidate.split('\n');
  // k = the line count up to the installed table's last row: appended rows go right after it.
  const k = adoptedRowsSpan(I)?.end ?? I.length;
  const added = C.length - I.length;
  for (let i = 0; i < Math.max(C.length, I.length); i += 1) {
    if (added > 0 && i >= k && i < k + added) {
      if (!(C[i] ?? '').trim().startsWith('|')) return fail(`line ${i + 1} differs from the installed record`);
      continue;
    }
    const expected = i < k ? I[i] : I[i - Math.max(added, 0)];
    if (C[i] !== expected) return fail(`line ${i + 1} differs from the installed record`);
  }
  return [];
}

const adoptionMemo = new WeakMap();
/** `readAdoption(root, backlog)`, read once per parsed backlog and root. */
export function adoptionFor(root, backlog) {
  const key = path.resolve(root);
  let byRoot = adoptionMemo.get(backlog);
  if (!byRoot) { byRoot = new Map(); adoptionMemo.set(backlog, byRoot); }
  if (!byRoot.has(key)) byRoot.set(key, readAdoption(key, backlog));
  return byRoot.get(key);
}
/** Make `record` the one `adoptionFor(root, backlog)` returns (a candidate's record, `--adoption`). */
function seedAdoption(root, backlog, record) {
  if (!adoptionMemo.has(backlog)) adoptionMemo.set(backlog, new Map());
  adoptionMemo.get(backlog).set(path.resolve(root), record);
}

/** True when the record is invalid and `task`'s Jira cell leads with a key. */
function blockedByRecord(adoption, task) {
  return adoption.problems.length > 0 && JIRA_CELL_KEY.test(task.jira ?? '');
}

/**
 * The failure contract for a direct `resolveTask` consumer: `adoption.md is invalid — <first
 * problem>` when the record is invalid and `task`'s Jira cell leads with a key (its criteria may be
 * client-owned, so its local ones are no answer), else null — a keyless Task proceeds.
 */
export function adoptionBlock(root, backlog, task) {
  const adoption = adoptionFor(root, backlog);
  return blockedByRecord(adoption, task) ? `adoption.md is invalid — ${adoption.problems[0]}` : null;
}

/**
 * The write guard: a client-owned field of a live adopted Task written locally is an error — a live
 * criterion (numbered or a loose bullet) in its Epic block or in an approved spec in its Ref, a
 * Goal / In scope / Out of scope line (a blank one too). A withdrawn criterion is history.
 */
function adoptionGuard(root, parsed, adoption) {
  const errors = [];
  for (const t of parsed.tasks) {
    const a = adoption.rows.get(t.id);
    if (!a || t.withdrawn) continue;
    const epic = epicFilePath(parsed, t.epic);
    const d = parsed.details?.get(t.id);
    if (a.criteria === 'client') {
      const owned = (where) => `Task ${t.id}: criteria are client-owned (adoption.md, ${a.key}) — remove the live criteria in ${where}, or record criteria local`;
      const local = parsed.acs.some((x) => x.task === t.id && x.block === t.id && !isWithdrawnText(x.text));
      if (local || (d?.looseCriteria ?? 0) > 0) errors.push(owned(epic));
      for (const s of approvedSpecs(refSpecs(root, t))) {
        if (specCriteria(s.md, t.id).some((x) => !isWithdrawnText(x.text))) errors.push(owned(s.path));
      }
    }
    if (a.description === 'client' && ['goal', 'inScope', 'outOfScope'].some((k) => d?.labels?.has(k))) {
      errors.push(`Task ${t.id}: description is client-owned (adoption.md, ${a.key}) — remove the Goal / In scope / Out of scope lines in ${epic}, or record description local`);
    }
  }
  return errors;
}

/**
 * The AC resolver `brainstorm.md` Step 5 and `qa-verify.md` define, made mechanical: `current` =
 * the Task-filtered `## Acceptance Criteria` of the approved spec in `Ref` with the newest
 * `YYYY-MM-DD` filename prefix, else the Task's block in its Epic file; `nextAc` = 1 + the highest
 * AC number in **any** definition the Task ever had (Epic file + every spec in `Ref`, withdrawn
 * included). Each `current` entry is `{ id, text, outText, withdrawn }` — `outText` is the text
 * with every `[internal]` span cut per source line, the only wording a tracker may carry.
 * `summary` is the block's Summary line; `missing` lists what the detail step still owes
 * (`goal`, `inScope`, `outOfScope`, `criteria` = no active resolved criterion from either source).
 * `mockups` are the block's ties as written; `publicMockups` the ones a tracker may carry — before
 * any `[internal]` span, admitted, canonical (`publicTies`).
 */
export function resolveTask(root, backlog, task, specs = refSpecs(root, task)) {
  const fromBacklog = backlog.acs.filter((a) => a.task === task.id && a.inCriteria && a.block === a.task).map((a) => ({ id: a.id, text: a.text, outText: a.outText }));
  const block = backlog.details?.get(task.id) ?? null;
  const approved = approvedSpecs(specs);
  const owner = approved.length ? approved[approved.length - 1] : null;
  const fromSpec = owner ? specCriteria(owner.md, task.id) : [];
  const currentList = owner && fromSpec.length ? fromSpec : fromBacklog;
  // A misplaced definition in backlog.md still holds its id until it is moved: never re-issued.
  const stray = (backlog.strayAcs ?? []).filter((a) => a.task === task.id);
  const all = [...fromBacklog, ...stray, ...specs.flatMap((s) => specCriteria(s.md, task.id))].map((a) => a.id);
  const k = maxNum(all, /\.AC(\d+)$/);
  let current = currentList.map((a) => ({ ...a, withdrawn: isWithdrawnText(a.text) }));
  let source = owner && fromSpec.length ? owner.path : epicFilePath(backlog, task.epic);
  // An adopted row takes each field from its owner; a withdrawn one keeps its local history.
  const a = adoptionFor(root, backlog).rows.get(task.id);
  const clientCriteria = a && !task.withdrawn && a.criteria === 'client';
  if (clientCriteria) { current = []; source = `jira:${a.key}`; }
  const missing = a?.description === 'client' ? [] : ['goal', 'inScope', 'outOfScope'].filter((key) => !block?.[key]);
  if (!clientCriteria && !current.some((x) => !x.withdrawn)) missing.push('criteria');
  return {
    current,
    source,
    nextAc: `${task.id}.AC${k + 1}`,
    summary: block?.summary ?? '',
    missing,
    mockups: block?.mockups ?? [],
    publicMockups: publicTies(root, block?.outbound?.mockups),
    ...(a ? { adopted: { key: a.key, criteria: a.criteria, description: a.description } } : {}),
  };
}

/**
 * Every `NFR-n` number taken in the PRD, `docs/architecture.md` (draft or not) and a held
 * `docs/architecture.draft.md` — definitions, `superseded by` successors and any architecture table
 * cell citing one — so `next.NFR` is one sequence across both homes (prd-contract.md §7). Quoted
 * provenance and free text outside tables reserve nothing; reservations never define an id.
 */
function nfrReservations(root, prdPath) {
  const out = [];
  const take = (text) => { for (const m of unquoted(text).matchAll(/\bNFR-\d+\b/g)) out.push(m[0]); };
  const read = (rel, architecture) => {
    const md = readIfExists(path.resolve(root, rel));
    if (md === null) return;
    for (const table of parseTables(md)) {
      for (const row of table.rows) {
        const first = cleanId(row[table.header[0]]);
        if (NFR_ID.test(first)) out.push(first);
        const sup = STATUS_SUPERSEDED.exec(cleanId(row.Status ?? ''));
        if (sup) out.push(sup[1].toUpperCase());
        if (architecture) for (const h of table.header) take(row[h] ?? '');
      }
    }
    for (const line of md.split(/\r?\n/)) {
      const m = BOLD_LIST_ID.exec(line);
      if (m && NFR_ID.test(m[1])) out.push(m[1]);
      const s = STATE_MARKER.exec(line);
      if (s?.[2]) out.push(s[2].toUpperCase());
    }
  };
  read(prdPath, false);
  read('docs/architecture.md', true);
  read('docs/architecture.draft.md', true);
  return out.filter((id) => NFR_ID.test(id));
}

/** The next free Epic id of a parsed backlog (`E<max + 1>`). */
export const nextEpicId = (backlog) => `E${maxNum(backlog.epics.map((e) => e.id), /^E(\d+)$/) + 1}`;
/** The next `count` free Task ids of Epic `epicId`, in order. */
export function nextTaskIds(backlog, epicId, count) {
  const n = maxNum(backlog.tasks.filter((t) => t.epic === epicId).map((t) => t.id), /^E\d+-(\d+)$/);
  return Array.from({ length: count }, (_, i) => `${epicId}-${n + i + 1}`);
}

/** Next free register / decision / Epic / Task ids, and every Task's resolved AC. */
export function nextIds(root, backlog, inventory) {
  const ids = [...inventory.ids.keys(), ...nfrReservations(root, inventory.prdPath)];
  const next = Object.fromEntries(['G', 'R', 'NFR', 'D'].map((p) => [p, `${p}-${maxNum(ids, new RegExp(`^${p}-(\\d+)$`)) + 1}`]));
  next.epic = nextEpicId(backlog);
  const taskNext = {};
  for (const e of backlog.epics) taskNext[e.id] = nextTaskIds(backlog, e.id, 1)[0];
  const tasks = Object.fromEntries(backlog.tasks.map((t) => [t.id, resolveTask(root, backlog, t)]));
  const { problems } = adoptionFor(root, backlog);
  return { next, taskNext, tasks, ...(problems.length ? { adoption: { problems } } : {}) };
}

// ---------------------------------------------------------------------------------------------
// Mockups — the design set /check-backlog K13 reviews (.claude/skills/backlog/design-review.md)
// ---------------------------------------------------------------------------------------------

export const MOCKUP_DIR = '.agents/specs/design/Ready';
export const MOCKUP_EXT = ['.html', '.htm', '.png', '.jpg', '.jpeg', '.webp'];
// Mirrored from regression/crosscheck.mjs (module-private there).
export const within = (base, p) => { const rel = path.relative(base, p); return rel === '' || (rel.split(path.sep)[0] !== '..' && !path.isAbsolute(rel)); };
// `.native`: the plain call keeps the caller's letter case on a case-insensitive volume, so a
// containment check would compare two spellings of one path (domain/harness.md, #389).
export const realPath = (p) => { try { return fs.realpathSync.native(p); } catch { return null; } };
export const relPosix = (base, p) => path.relative(base, p).split(path.sep).join('/');
// A newline would split the IMAGES handoff to Codex, a comma the `**Mockups:**` line.
const UNSUPPORTED_NAME = /[\x00-\x1f,]/;
const isMockupType = (p) => MOCKUP_EXT.includes(path.extname(p).toLowerCase());
const byPath = (a, b) => (a.path < b.path ? -1 : a.path > b.path ? 1 : 0);
// A PDF page tie: the file, then its 1-based page. The dir walk never adds a PDF.
const PDF_PAGE = /^(.+\.pdf)#page=([1-9]\d*)$/i;
const SOURCES_REASON = 'inside .agents/sources — the backlog never reads the sources';
// The canonical real path of `.agents/sources` (null when absent): the backlog never reads, hashes or ties it.
export const sourcesRoot = (realRoot) => realPath(path.join(realRoot, '.agents', 'sources'));
export const inSources = (src, real) => src !== null && within(src, real);

/**
 * The design set: every mockup-type regular file under `dir` (when it resolves inside `root`) and
 * every path a live Task ties on its `**Mockups:**` line, each with the live Tasks tying it; a
 * Figma frame tie goes to `external` (never read, never hashed), nothing under `.agents/sources`
 * is listed. `{ dir, mockups: [{ path, tasks }], external: [{ locator, tasks }], rejected:
 * [{ task, path, reason }], skipped: [{ path, reason }] }` — paths repo-relative POSIX in their
 * on-disk spelling (a PDF page keeps its `#page=<n>`), sorted; never throws on a missing dir.
 */
export function mockupSet(root, parsed, { dir = MOCKUP_DIR } = {}) {
  const out = { dir, mockups: [], external: [], rejected: [], skipped: [] };
  const realRoot = realPath(root);
  if (!realRoot) return out;
  const src = sourcesRoot(realRoot);
  const set = new Map();
  const external = new Map();
  const walk = (d) => {
    for (const e of fs.readdirSync(d, { withFileTypes: true })) {
      const full = path.join(d, e.name);
      if (e.isDirectory()) {
        const real = realPath(full);
        if (real && !inSources(src, real)) walk(full);
        continue;
      }
      if (!isMockupType(e.name)) continue;
      const real = realPath(full);
      if (!real || !within(realRoot, real) || inSources(src, real) || !isMockupType(real) || !fs.statSync(real).isFile()) continue;
      const p = relPosix(realRoot, real);
      if (UNSUPPORTED_NAME.test(p)) out.skipped.push({ path: p, reason: 'unsupported name' });
      else if (!set.has(p)) set.set(p, new Set());
    }
  };
  const base = realPath(path.resolve(root, dir));
  if (base && within(realRoot, base) && !inSources(src, base) && fs.statSync(base).isDirectory()) walk(base);
  const add = (map, key, id) => { if (!map.has(key)) map.set(key, new Set()); map.get(key).add(id); };
  for (const t of parsed.tasks ?? []) {
    if (t.withdrawn) continue;
    for (const p of parsed.details?.get(t.id)?.mockups ?? []) {
      const tie = admitTie(realRoot, root, p);
      if (tie.reason) out.rejected.push({ task: t.id, path: p, reason: tie.reason });
      else if (tie.external) add(external, tie.external, t.id);
      else add(set, tie.path, t.id);
    }
  }
  out.mockups = [...set].map(([p, ids]) => ({ path: p, tasks: [...ids].sort(byIdAsc) })).sort(byPath);
  out.external = [...external].map(([locator, ids]) => ({ locator, tasks: [...ids].sort(byIdAsc) }))
    .sort((a, b) => (a.locator < b.locator ? -1 : a.locator > b.locator ? 1 : 0));
  out.skipped.sort(byPath);
  return out;
}

/** A URL tie: a Figma frame link → `{ external }` in canonical form; anything else → `{ reason }`. */
function admitUrl(p) {
  let url;
  try { url = new URL(p); } catch { return { reason: 'not a mockup type' }; }
  const [, kind, fileKey] = url.pathname.split('/');
  const figma = url.protocol === 'https:' && ['figma.com', 'www.figma.com'].includes(url.hostname)
    && ['design', 'file', 'proto'].includes(kind) && /^[0-9A-Za-z]+$/.test(fileKey ?? '');
  if (!figma) return { reason: 'not a mockup type' };
  const node = url.searchParams.get('node-id');
  if (node === null || !/^[0-9A-Za-z:;-]+$/.test(node)) return { reason: 'a Figma tie needs a frame (node-id)' };
  const canonical = new URL(`https://www.figma.com/design/${fileKey}`);
  canonical.searchParams.set('node-id', node.replace(/:/g, '-'));
  return { external: canonical.href };
}

/**
 * One `**Mockups:**` tie resolved: `{ path }` = its canonical repo-relative path (a PDF page with
 * its `#page=<n>`), `{ external }` = a canonical Figma frame locator, or `{ reason }` it is rejected.
 */
function admitTie(realRoot, root, p) {
  if (/^[a-z][a-z0-9+.-]*:\/\//i.test(p)) return UNSUPPORTED_NAME.test(p) ? { reason: 'unsupported name' } : admitUrl(p);
  let file = p;
  let page = null;
  if (/\.pdf$/i.test(p.split('#')[0])) {
    const m = PDF_PAGE.exec(p);
    if (!m) return { reason: 'a PDF tie needs #page=<n>' };
    [, file, page] = m;
  }
  const real = realPath(path.resolve(root, file));
  if (!real) return { reason: 'not found' };
  if (!within(realRoot, real)) return { reason: 'outside the repo' };
  if (!fs.statSync(real).isFile()) return { reason: 'not a regular file' };
  const r = relPosix(realRoot, real);
  if (UNSUPPORTED_NAME.test(p) || UNSUPPORTED_NAME.test(r)) return { reason: 'unsupported name' };
  if (inSources(sourcesRoot(realRoot), real)) return { reason: SOURCES_REASON };
  if (page !== null) return /\.pdf$/i.test(r) ? { path: `${r}#page=${page}` } : { reason: 'not a mockup type' };
  if (!isMockupType(r)) return { reason: 'not a mockup type' };
  return { path: r };
}

/**
 * The admitted ties of `ties` (a Task's outbound Mockups paths), canonical — repo-relative files
 * and PDF pages, Figma frame locators — deduplicated in tie order.
 */
export function publicTies(root, ties) {
  const realRoot = realPath(root);
  if (!realRoot) return [];
  return [...new Set((ties ?? []).map((p) => { const tie = admitTie(realRoot, root, p); return tie.path ?? tie.external; }).filter(Boolean))];
}

/** A criterion's `outText` without a leading regression tag: the public wording; '' = none (a tag alone is no wording). */
export function publicWording(outText) {
  return String(outText ?? '').trim().replace(LEADING_REGRESSION_TAG, '').trim();
}

/**
 * The mockups a candidate's write touches: every admitted path or external locator (either side) tied to a Task the
 * candidate changes — its Task-table row, its normalised Epic-file block, or its presence differs.
 * `[{ path, tasks }]`, `tasks` = the changed Tasks tying it on either side.
 */
export function changedMockups(repoParsed, candParsed, repoSet, candSet) {
  const shape = (parsed) => {
    const lines = (parsed.raw ?? '').split(/\r?\n/);
    return new Map((parsed.tasks ?? []).map((t) => [t.id, `${splitCells(lines[t.line - 1] ?? '').join('|')}\n${parsed.details?.get(t.id)?.text ?? ''}`]));
  };
  const a = shape(repoParsed);
  const b = shape(candParsed);
  const changed = new Set([...a.keys(), ...b.keys()].filter((id) => a.get(id) !== b.get(id)));
  const tied = new Map();
  const externals = [...repoSet.external, ...candSet.external].map((x) => ({ path: x.locator, tasks: x.tasks }));
  for (const m of [...repoSet.mockups, ...candSet.mockups, ...externals]) {
    const ids = tied.get(m.path) ?? new Set();
    for (const id of m.tasks) if (changed.has(id)) ids.add(id);
    tied.set(m.path, ids);
  }
  return [...tied].filter(([, ids]) => ids.size).map(([p, ids]) => ({ path: p, tasks: [...ids].sort(byIdAsc) })).sort(byPath);
}

/** Why a Task is protected from in-place edits (`/update-backlog`); empty = unprotected. Jira status is not read here. */
const protection = (t) => [t.status !== 'TODO' && `status ${t.status}`, t.ref && 'ref', t.jira && 'jira key'].filter(Boolean);
/** Protected by its row alone (started, or holding a `Ref`) — the history rule's protection; a Jira key is not read. */
export const rowProtected = (t) => t.status !== 'TODO' || !!t.ref;

/**
 * The PRD's requirement edges (prd-contract.md §5): `R-n` → `{ active, targets: [{ id, traces }] }`
 * from unfenced bold lines, first line per id; `Traces:` targets carry `traces: true`, the legacy
 * `Flow:` / `Rule:` fields `traces: false`. Quoted provenance is no edge.
 */
export function requirementEdges(prdMd) {
  const lines = (prdMd ?? '').split(/\r?\n/);
  const fenced = fenceMask(lines);
  const list = (s) => s.split(',').map((x) => x.trim()).filter(Boolean);
  const reqs = new Map();
  lines.forEach((line, i) => {
    const m = /^\s*[-*]\s+\*\*(R-\d+)\*\*/.exec(line);
    if (fenced[i] || !m || reqs.has(m[1])) return;
    const text = unquoted(line);
    const targets = list(/Traces:\s*([^·]+)/.exec(text)?.[1] ?? '').map((id) => ({ id, traces: true }));
    for (const f of text.matchAll(/(?:^|·)\s*(Flow|Rule):\s*([^·]+)/g)) targets.push(...list(f[2]).map((id) => ({ id, traces: false })));
    reqs.set(m[1], { active: lineState(line).state === 'active', targets });
  });
  return reqs;
}

/** Does a change to `x` reach the trace target `t`: the id itself, a flow's activity, or an activity's whole-flow `Traces:`. */
export const covers = (x, t) => t.id === x
  || (/^FL-\d+$/.test(x) && t.id.startsWith(`${x}.`))
  || (/^FL-\d+\.A\d+$/.test(x) && t.traces && t.id === x.split('.')[0]);

/**
 * What a change to each id touches: tracing Tasks (+ protection, + `via`: the input id for a direct
 * trace and the requirements it reaches them through), transitive dependents, scopes, goals, the
 * Epics touched (`{ id }`), and the `## Outside the dev backlog` rows tracing it (`outside`) — their `Needed by`
 * Tasks join the affected Tasks. A `BR-n` / `FL-n` / `FL-n.Ak` also reaches the Tasks of the active
 * `R-n` that trace it (`requirements`; a flow covers its activities, an activity a whole-flow
 * `Traces:` but never a legacy `Flow:`); an `R-n` reports its `flows` and `rules`. An `X-n` id
 * targets its own `Needed by` Tasks; a Task id lists the rows that name it in `Needed by` or
 * `Starts after`.
 */
export function impactOf(ids, backlog, prdMd) {
  const byId = new Map(backlog.tasks.map((t) => [t.id, t]));
  const succ = new Map(backlog.tasks.map((t) => [t.id, []]));
  for (const t of backlog.tasks) for (const d of t.deps) succ.get(d)?.push(t.id);
  const dependents = (id) => {
    const out = new Set();
    const walk = (x) => { for (const s of succ.get(x) ?? []) if (!out.has(s)) { out.add(s); walk(s); } };
    walk(id);
    return [...out].sort(byIdAsc);
  };
  const goalsOf = (id) => {
    const line = (prdMd ?? '').split(/\r?\n/).find((l) => new RegExp(`^\\s*[-*]\\s+\\*\\*${id}\\*\\*`).test(l));
    const m = line && /Traces:\s*([^·]+)/.exec(line);
    return m ? m[1].split(',').map((s) => s.trim()).filter((s) => /^G-\d+$/.test(s)) : [];
  };
  const detail = (t) => ({ id: t.id, epic: t.epic, scope: t.scope, jira: t.jira, withdrawn: t.withdrawn, protected: protection(t) });
  const outsideRows = backlog.outside ?? [];
  const reqs = requirementEdges(prdMd);
  return ids.map((id) => {
    let tasks;
    let rows = [];
    let requirements = [];
    const viaOf = new Map();
    const addVia = (taskId, via) => viaOf.set(taskId, new Set([...(viaOf.get(taskId) ?? []), ...via]));
    if (TASK_ID.test(id)) {
      tasks = [byId.get(id)].filter(Boolean);
      rows = outsideRows.filter((x) => x.neededBy.includes(id) || (x.startsAfter ?? []).includes(id));
      for (const t of tasks) addVia(t.id, [id]);
    } else if (OUTSIDE_ID.test(id)) {
      rows = outsideRows.filter((x) => x.id === id);
      const needed = new Set(rows.flatMap((x) => x.neededBy));
      tasks = backlog.tasks.filter((t) => needed.has(t.id));
      for (const t of tasks) addVia(t.id, [id]);
    } else {
      if (/^(FL|BR)-/.test(id)) {
        requirements = [...reqs].filter(([, r]) => r.active && r.targets.some((t) => covers(id, t))).map(([r]) => r).sort(byIdAsc);
      }
      const reqSet = new Set(requirements);
      const matched = (traces) => [
        ...(traces.some((tr) => covers(id, { id: tr, traces: true })) ? [id] : []),
        ...traces.filter((tr) => reqSet.has(tr)),
      ];
      rows = outsideRows.filter((x) => matched(x.traces).length);
      for (const x of rows) for (const n of x.neededBy) addVia(n, matched(x.traces));
      for (const t of backlog.tasks) { const v = matched(t.traces); if (v.length) addVia(t.id, v); }
      tasks = backlog.tasks.filter((t) => viaOf.has(t.id));
    }
    // The input id first, then the requirements by number.
    const via = (taskId) => [...viaOf.get(taskId)].sort((a, b) => (a === id ? -1 : b === id ? 1 : byIdAsc(a, b)));
    const own = /^R-\d+$/.test(id) ? (reqs.get(id)?.targets ?? []) : [];
    const targetsOf = (re) => [...new Set(own.map((t) => t.id).filter((t) => re.test(t)))];
    const deps = [...new Set(tasks.flatMap((t) => dependents(t.id)))].sort(byIdAsc).map((d) => byId.get(d));
    const all = [...tasks, ...deps];
    return {
      id,
      goals: goalsOf(id),
      flows: targetsOf(/^FL-/),
      rules: targetsOf(/^BR-/),
      requirements,
      tasks: tasks.map((t) => ({ ...detail(t), via: via(t.id) })),
      dependents: deps.map(detail),
      outside: rows.map((x) => ({ id: x.id, owner: x.owner, neededBy: x.neededBy, startsAfter: x.startsAfter ?? [] })),
      scopes: SCOPES.filter((s) => all.some((t) => t.scope === s)),
      epics: [...new Set(all.map((t) => t.epic))].sort(byIdAsc).map((e) => ({ id: e })),
      jira: [...new Set(all.map((t) => t.jira).filter(Boolean))],
    };
  });
}

// ---------------------------------------------------------------------------------------------
// CLI
// ---------------------------------------------------------------------------------------------

const BOOL_FLAGS = new Set(['write', 'json', 'system-only', 'chains', 'next-ids', 'fingerprint', 'help', 'unchecked', 'mockups', 'mapped', 'record-review', 'review-snapshot', 'carry-capture', 'carry-review', 'adoption']);
const VALUE_FLAGS = new Set(['root', 'prd', 'impact', 'candidate', 'review-gate', 'dir', 'mode', 'scope', 'verdict', 'design', 'tasks', 'snapshot', 'by', 'out', 'from', 'kinds']);
const RECORD_FLAGS = ['mode', 'scope', 'verdict', 'design', 'tasks', 'snapshot', 'by'];
const REVIEW_SCOPE_VALUE = /^(all|E\d+|since D-\d+)$/;

/** Usage problems of `--record-review` / `--review-snapshot`, or null (`tasks` = `--tasks` split on commas). */
function reviewArgProblem(args, tasks) {
  if (args['review-snapshot']) {
    if (Object.keys(args).some((k) => !['_', 'root', 'review-snapshot', 'dir', 'out'].includes(k))) return '--review-snapshot takes only --root, --dir and --out';
    if (args.out === undefined) return '--review-snapshot needs --out <file>';
    return null;
  }
  if (Object.keys(args).some((k) => !['_', 'root', 'record-review', 'dir', ...RECORD_FLAGS].includes(k))) return `--record-review takes only --root, --dir, --${RECORD_FLAGS.join(', --')}`;
  const missing = RECORD_FLAGS.filter((k) => k !== 'tasks' && args[k] === undefined);
  if (missing.length) return `--record-review needs --${missing.join(', --')}`;
  if (!REVIEW_MODES.includes(args.mode)) return `--mode must be one of ${REVIEW_MODES.join(', ')}`;
  if (!['ship', 'revise', 'rethink'].includes(args.verdict)) return '--verdict must be one of ship, revise, rethink';
  if (!/^(skipped|ran:\d+)$/.test(args.design)) return '--design must be skipped or ran:<n>';
  if (!REVIEW_SCOPE_VALUE.test(args.scope)) return '--scope must be all, E<n> or "since D-<k>"';
  if (!REVIEW_WRITERS.includes(args.by)) return `--by must be one of ${REVIEW_WRITERS.join(', ')}`;
  const since = args.scope.startsWith('since ');
  if (since !== (args.tasks !== undefined)) return since ? '--scope "since D-<k>" needs --tasks <ids>' : '--tasks goes only with --scope "since D-<k>"';
  if (since) {
    const bad = tasks.filter((id) => !TASK_ID.test(id));
    if (!tasks.length || bad.length) return `--tasks must list Task ids (E<n>-<m>), comma-separated${bad.length ? ` — not: ${bad.join(', ')}` : ''}`;
  }
  return null;
}

/** `{ _: positionals, <flag>: true | value }`, or `null` on an unknown flag / value flag without a value. */
function parseArgs(argv) {
  const args = { _: [] };
  for (let i = 0; i < argv.length; i += 1) {
    const a = argv[i];
    if (!a.startsWith('--')) { args._.push(a); continue; }
    const key = a.slice(2);
    const next = argv[i + 1];
    if (BOOL_FLAGS.has(key)) args[key] = true;
    else if (VALUE_FLAGS.has(key) && next !== undefined && !next.startsWith('--')) { args[key] = next; i += 1; }
    else return null;
  }
  return args;
}

const USAGE = `usage: backlog-check.mjs [--root <dir>] [--prd <path>] [--write] [--json] [--system-only] [--chains] [--next-ids] [--impact <ids>] [--candidate <dir> [--adoption]] [--fingerprint] [--review-gate <command> [--unchecked]] [--mockups [--dir <path>]] [--mapped]
       backlog-check.mjs [--root <dir>] --review-snapshot [--dir <path>] --out <file>
       backlog-check.mjs [--root <dir>] --record-review --mode structure|detail --scope all|E<n>|"since D-<k>" --verdict ship|revise|rethink --design skipped|ran:<n> [--tasks <ids>] [--dir <path>] --snapshot <file> --by <command>
       backlog-check.mjs [--root <dir>] --carry-capture --out <file>
       backlog-check.mjs [--root <dir>] --carry-review --from <file> --kinds status,ref,retag,link --tasks <ids> --by /update-backlog|backlog-drift
  --root         project root (default: cwd); reads .agents/backlog.md, .agents/backlog/E*.md, docs/PRD.md, docs/discovery.md, docs/architecture.md (its ## Shared places register), docs/map/system.yaml, .claude/regression.json (existence) and .claude/project-profile.json (app_surface)
  --prd          PRD path override (default: the backlog header's **Source PRD:**, else docs/PRD.md)
  --write        regenerate the storymap marker region in .agents/backlog.md and the \`>\` meta line under every Task heading of the Epic files (only when there are no errors)
  --json         print { errors, warnings, notes, outsideCovered } instead of text
  --system-only  validate docs/map/system.yaml alone (used by /architect)
  --chains       print { chains: { <token>: { ids, members, problems } } } as JSON — the Depends-on order /jira sync numbers "k of n" by (read-only)
  --next-ids     print { next, taskNext, tasks: { <id>: { current, source, nextAc, summary, missing, mockups, publicMockups } } } as JSON — next free ids + the AC resolver; optional Task ids as positionals filter tasks (read-only); runs without a backlog (next ids only)
  --impact       print the impact of changing the comma-separated ids (R-/G-/NFR-/AD-/BR-/FL-/Task/X-) as JSON — goals, flows, rules, requirements, tasks (with via), dependents, outside, scopes, epics, jira (read-only)
  --candidate    validate <dir>/PRD.md + <dir>/backlog.md + <dir>/backlog/E*.md instead of the repo's (also checks the storymap region and renders it in memory); with --write, renders inside <dir> only
  --adoption     with --candidate: judge <dir>/backlog/adoption.md — only the installed record plus appended adopted rows (an adoption run, /update-backlog); anything else is the error "adoption candidate changes the agreement — …"
  --fingerprint  print the review sha256 (12 hex) of .agents/backlog.md (minus its **Last check:** line, the Task table's Status/Jira/Ref and the Epic map's Jira cells) + the Epic files, then exit 0 — any backlog generation; refused with --candidate
  --review-gate <command> [--unchecked]  print "backlog review: <none|stale|fresh> — <reason>"; refuse (exit 1) a backlog without a fresh review baseline (${REVIEW_BASELINE}), naming the recovery command (/setup:create-backlog on a **Detail:** structure backlog, else /check-backlog); fresh → exit 0; --unchecked proceeds and records " · unchecked: <date> by <who> via <command>" on that line; legacy / pre-Scope / pre-detail / a live COULD Task → their message, exit 1, never writes; <command> is one of ${REVIEW_CONSUMERS.join(', ')}; takes only --root and --unchecked
  --mockups [--dir <path>]  print the design set { dir, mockups: [{ path, tasks }], external: [{ locator, tasks }], rejected: [{ task, path, reason }], skipped } as JSON — every ${MOCKUP_EXT.join(' ')} regular file under <path> (default ${MOCKUP_DIR}) and every path a live Task ties on its **Mockups:** line, all inside the repo and outside .agents/sources (read-only); a tie <file>.pdf#page=<n> is a PDF page, a Figma link with node-id goes to external (canonical, never read), a "none — <reason>" line ties nothing; with --candidate adds "changed" — the mockups of Tasks the candidate changes; refused with --next-ids, --impact, --write, --fingerprint, --chains, --review-gate
  --review-snapshot  write the hashes of every input a review reads (architecture, system map, design set under --dir, approved specs in Ref) as JSON to --out <file> (/dev/stdout works), then exit 0
  --record-review    record a review run after its last write: the **Last check:** line, and the review baseline when a whole ship review (design set reviewed when non-empty, no input changed since --snapshot) records it, a scoped ship review maintains it (not over a non-empty design set once a Task of the baseline changed or went away), or a revise / rethink review clears it; prints one "Baseline: …" line; --tasks (the --since Task set) only with --scope "since D-<k>"; --by is /check-backlog or /setup:create-backlog; refused (exit 2) when --mode is not the backlog's **Detail:** level, (exit 1) while an /update-backlog is pending
  --carry-capture  write the pre-write state of a light write (baseline hash, mockup dir, the backlog set's texts, units, review state, every Task's criteria) as JSON to --out <file>, then exit 0
  --carry-review   after a light write (a Status / Ref sync, a leading criterion tag, a **Mockups:** line) of the named Tasks, keep a fresh detail review fresh: checks the baseline against the capture, the byte delta, the review inputs and (kind ref) the effective criteria, then stores the new units with baseline.maintained; prints "Review: carried (light: …)" (exit 0) or "Review: not carried — <reason>" (exit 1, nothing written); refused while an /update-backlog is pending
  --mapped       print { epics, tasks, reason } as JSON — the Epic-map and Task rows of .agents/backlog.md whose Jira cell holds a key (KEY, #n, either with " (unverified)"); reads backlog.md only, never the Epic files; null + reason when the backlog is legacy, pre-Scope, pre-detail or has no table with a Jira column; takes only --root (read-only)
.agents/backlog/adoption.md (plan owner local / legacy only) binds adopted Jira rows: --next-ids adds "adopted" { key, criteria, description } to such a Task (client criteria → current [], source jira:<KEY>) and "adoption" { problems } for an invalid record; the check refuses a client-owned field written locally (.agents/reference/jira-adoption.md); one Jira key leads at most one row (Epic map and Task table, withdrawn included)
a pre-Scope backlog (Wave / Slice columns) or one with criteria still in .agents/backlog.md exits 1 in every mode until it is migrated (backlog-migrate.mjs)
Scope is CORE or MUST; a live COULD Task is an error (retired — /update-backlog migrates it), a withdrawn COULD row is history; --next-ids, --impact and --mockups still answer
exit 0 = no errors · 1 = errors · 2 = usage / missing input`;

function report(result, { json, notes = [] }) {
  const outsideCovered = result.outsideCovered ?? [];
  if (json) { console.log(JSON.stringify({ errors: result.errors, warnings: result.warnings, notes, outsideCovered })); return; }
  for (const e of result.errors) console.log(`error: ${e}`);
  for (const w of result.warnings) console.log(`warning: ${w}`);
  if (outsideCovered.length) console.log(`covered outside the dev backlog: ${outsideCovered.join(', ')}`);
  for (const n of notes) console.log(`note: ${n}`);
  console.log(`backlog-check: ${result.errors.length} error(s), ${result.warnings.length} warning(s)`);
}

/**
 * `checkBacklog` against the project's own sources: the inventory of `root` (loaded here unless the
 * caller already has it) and `docs/map/system.yaml`. A broken system.yaml is an error, not a throw.
 * Adds the root-aware rules: under `**Detail:** full` every live Task resolves (`resolveTask`)
 * to at least one active criterion, with regression adopted the tag rules
 * (`regressionTagChecks`), and the shared-place rules (`placeChecks`). Returns the `checkBacklog`
 * result plus `inventory`.
 */
export function checkAgainstRoot(root, parsed, inventory = loadInventory(root, parsed.sourcePrd ?? 'docs/PRD.md'), { adoptionDir = null } = {}) {
  const errors = [];
  let system = null;
  try { system = loadSystem(root); } catch (err) { errors.push(err.message); }
  const regression = readRegressionState(root);
  const wellFormed = !parsed.legacy && !parsed.preScope && !parsed.preDetail && !(parsed.problems ?? []).length;
  // The installed record judges a candidate too: a candidate never brings its own agreement. With
  // `adoptionDir` (an adoption run, `--adoption`) the candidate's record judges it, once it is the
  // installed record plus appended rows; seeded into the memo, so every nested `adoptionFor` caller
  // (`resolveTask`, `regressionTagChecks`) reads the same record.
  if (wellFormed && adoptionDir) {
    const changed = adoptionCandidateProblems(root, adoptionDir);
    errors.push(...changed);
    if (!changed.length) seedAdoption(root, parsed, readAdoption(root, parsed, path.join(adoptionDir, 'backlog', 'adoption.md')));
  }
  const adoption = wellFormed ? adoptionFor(root, parsed) : NO_ADOPTION;
  const res = checkBacklog({ backlog: parsed, inventory, system, regression, adoption });
  // Under `full` every live Task resolves to ≥ 1 active criterion — from its Epic file or from the
  // approved spec in its Ref (a missing, Draft or criterion-less spec exempts nothing).
  const criteria = [...adoption.problems];
  const tags = { errors: [], warnings: [] };
  const places = { errors: [], warnings: [] };
  const mockups = [];
  if (wellFormed) {
    criteria.push(...adoptionGuard(root, parsed, adoption));
    if (parsed.detail === 'full') {
      for (const t of parsed.tasks) {
        // Client-owned criteria, or a keyed Task under an invalid record: never local text.
        if (adoption.rows.get(t.id)?.criteria === 'client' || blockedByRecord(adoption, t)) continue;
        if (t.withdrawn || resolveTask(root, parsed, t).current.some((a) => !a.withdrawn)) continue;
        criteria.push(`Task ${t.id}: no acceptance criterion (expected - **${t.id}.AC1** — … in ${epicFilePath(parsed, t.epic)}, or an approved spec in Ref)`);
      }
    }
    Object.assign(tags, regressionTagChecks(root, parsed, inventory, regression));
    Object.assign(places, placeChecks(parsed, inventory));
    mockups.push(...mockupSet(root, parsed).rejected.map((r) => `Task ${r.task}: mockup ${r.path} ${r.reason}`));
  }
  return {
    ...res, errors: [...errors, ...res.errors, ...criteria, ...tags.errors, ...places.errors],
    warnings: [...res.warnings, ...tags.warnings, ...places.warnings, ...mockups], inventory,
  };
}

/** `--review-gate <command> [--unchecked]`: 0 = fresh or skip recorded · 1 = refused (never writes then). */
function reviewGate(root, backlogPath, md, epicFiles, command, unchecked) {
  const parsed = parseBacklog(md, { epicFiles });
  if (parsed.legacy) { console.log(`backlog-check: ${LEGACY_MESSAGE}`); return 1; }
  if (parsed.preScope) { console.log(`backlog-check: ${PRE_SCOPE_MESSAGE}`); return 1; }
  if (parsed.preDetail) { console.log(`backlog-check: ${PRE_DETAIL_MESSAGE}`); return 1; }
  // Before freshness and before --unchecked records a skip: a fresh baseline never lets it through.
  const retired = couldRetiredError(parsed.tasks);
  if (retired) { console.log(`backlog-check: ${retired}`); return 1; }
  const review = reviewState(md, epicFiles, { root, command });
  console.log(reviewStateMessage(review));
  if (review.state === 'fresh') return 0;
  if (!unchecked) { console.log(reviewGateMessage(review.state, command, review.recovery)); return 1; }
  const r = skipReview(root, backlogPath, command);
  if (r.refused) { console.error(r.message); return 1; }
  if (!r.ok) { console.log(`backlog review: ${review.state} — ${r.message}`); return 1; }
  console.log(reviewSkipMessage(review.state, r, command));
  return 0;
}

/** A Jira key leading a Task's `Jira` cell (`APP2-17`, `PAY_CORE-3 (unverified)`) — never a GitHub `#n`. */
export const JIRA_CELL_KEY = new RegExp(`^(${JIRA_ISSUE_KEY_SOURCE})(?: \\(unverified\\))?`);
/** The Jira key leading a row's `Jira` cell (Epic map or Task table), or null. */
export const jiraKeyOf = (row) => JIRA_CELL_KEY.exec(row?.jira ?? '')?.[1] ?? null;

// A tracker key in a Jira cell: KEY-n or #n, optionally " (unverified)" (github-sync.mjs CELL + the Jira form).
const MAPPED = new RegExp(`^(?:${JIRA_ISSUE_KEY_SOURCE}|#\\d+)(?: \\(unverified\\))?$`);

/** `--mapped`: the mapped Epic-map and Task rows of backlog.md alone — an unreadable Epic file never aborts it. */
function printMapped(root) {
  const md = readIfExists(path.join(root, '.agents', 'backlog.md'));
  let obj;
  if (md === null || md.trim() === '') obj = { epics: 0, tasks: 0, reason: null };
  else {
    const p = parseBacklog(md);
    if (p.legacy || p.preScope || p.preDetail) obj = { epics: null, tasks: null, reason: 'legacy, pre-Scope or pre-detail backlog' };
    else {
      const t = parseTables(md);
      const count = (table) => (table ? table.rows.filter((r) => MAPPED.test(cleanId(r.Jira ?? ''))).length : null);
      const epics = count(findTable(t, 'Epic', 'Title', 'Pts', 'Jira'));
      const tasks = count(findTable(t, 'ID', 'Epic', 'Size', 'Pts', 'Jira'));
      obj = { epics, tasks, reason: epics === null || tasks === null ? 'no Epic map / Task table with a Jira column' : null };
    }
  }
  console.log(JSON.stringify(obj));
  return 0;
}

/** `--carry-capture --out <file>` / `--carry-review --from <file> --kinds <csv> --tasks <csv> --by <cmd>`: 0 · 1 not carried · 2 usage. */
function carryMain(args) {
  const usage = (m) => { console.error(`backlog-check: ${m}\n${USAGE}`); return 2; };
  const root = path.resolve(args.root ?? process.cwd());
  if (args['carry-capture']) {
    if (args['carry-review'] || Object.keys(args).some((k) => !['_', 'root', 'carry-capture', 'out'].includes(k))) return usage('--carry-capture takes only --root and --out');
    if (args.out === undefined) return usage('--carry-capture needs --out <file>');
    try { writeAtomic(path.resolve(args.out), `${JSON.stringify(carryCapture(root), null, 2)}\n`); } catch (err) { console.error(`backlog-check: --carry-capture: ${err.message}`); return 2; }
    return 0;
  }
  const allowed = ['_', 'root', 'carry-review', 'from', 'kinds', 'tasks', 'by'];
  if (Object.keys(args).some((k) => !allowed.includes(k))) return usage('--carry-review takes only --root, --from, --kinds, --tasks and --by');
  const missing = ['from', 'kinds', 'tasks', 'by'].filter((k) => args[k] === undefined);
  if (missing.length) return usage(`--carry-review needs --${missing.join(', --')}`);
  const kinds = args.kinds.split(',').map((s) => s.trim()).filter(Boolean);
  const tasks = args.tasks.split(',').map((s) => s.trim()).filter(Boolean);
  const badKinds = kinds.filter((k) => !CARRY_KINDS.includes(k));
  if (!kinds.length || badKinds.length) return usage(`--carry-review --kinds must list ${CARRY_KINDS.join(', ')}${badKinds.length ? ` — not: ${badKinds.join(', ')}` : ''}`);
  const badTasks = tasks.filter((id) => !TASK_ID.test(id));
  if (!tasks.length || badTasks.length) return usage(`--carry-review --tasks must list Task ids (E<n>-<m>)${badTasks.length ? ` — not: ${badTasks.join(', ')}` : ''}`);
  if (!CARRY_WRITERS.includes(args.by)) return usage(`--carry-review --by must be one of ${CARRY_WRITERS.join(', ')}`);
  let capture;
  try { capture = JSON.parse(fs.readFileSync(path.resolve(args.from), 'utf8')); } catch (err) { return usage(`--carry-review --from ${args.from} is unreadable (${err.message})`); }
  if (!isMap(capture) || capture.schema !== 1 || !isMap(capture.files)) return usage(`--carry-review --from ${args.from} is not a carry capture`);
  const r = carryReview(root, capture, { kinds, tasks, by: args.by });
  console.log(r.out);
  return r.code;
}

export function main(argv = process.argv.slice(2)) {
  const args = parseArgs(argv);
  if (!args || args.help || (args._.length && !args['next-ids'])) { console.error(USAGE); return 2; }
  if (args.adoption && !args.candidate) { console.error('backlog-check: --adoption needs --candidate <dir>'); return 2; }
  // R6 (.agents/reference/plan-owner.md): every write that can reach the installed backlog needs a
  // local (or legacy) owner — refused here, before any other check, and again right before the write.
  const root = path.resolve(args.root ?? process.cwd());
  // An empty --candidate selects the installed files below (`args.candidate ? … : null`), so it is guarded as none.
  const ownerGuardedWrite = args.write === true && (!args.candidate || overlapsInstalledBacklog(root, path.resolve(root, args.candidate)));
  const guardedSnapshot = args['review-snapshot'] && !args.candidate && typeof args.out === 'string' && insideInstalledBacklog(root, path.resolve(args.out));
  const ownerWhat = ownerGuardedWrite ? 'backlog-check --write'
    : args['record-review'] ? 'backlog-check --record-review'
      : args['review-gate'] !== undefined && args.unchecked ? 'backlog-check --review-gate --unchecked'
        : guardedSnapshot ? 'backlog-check --review-snapshot --out'
          : args['carry-review'] ? 'backlog-check --carry-review'
            : args['carry-capture'] ? 'backlog-check --carry-capture'
              : null;
  const ownerRefusal = ownerWhat && refuseUnlessLocal(root, ownerWhat);
  if (ownerRefusal) { console.error(ownerRefusal); return 1; }
  if (args['carry-capture'] || args['carry-review']) return carryMain(args);
  const gate = args['review-gate'];
  if (args.unchecked && gate === undefined) { console.error(`backlog-check: --unchecked needs --review-gate\n${USAGE}`); return 2; }
  const review = args['record-review'] || args['review-snapshot'];
  if (args.dir !== undefined && !args.mockups && !review) { console.error(`backlog-check: --dir needs --mockups, --review-snapshot or --record-review\n${USAGE}`); return 2; }
  const orphan = [...RECORD_FLAGS, 'out'].filter((k) => args[k] !== undefined);
  if (orphan.length && !review) { console.error(`backlog-check: --${orphan.join(', --')} needs --record-review or --review-snapshot\n${USAGE}`); return 2; }
  if (args['record-review'] && args['review-snapshot']) { console.error(`backlog-check: --record-review and --review-snapshot are separate calls\n${USAGE}`); return 2; }
  const tasks = args.tasks?.split(',').map((s) => s.trim()).filter(Boolean);
  if (review) {
    const problem = reviewArgProblem(args, tasks);
    if (problem) { console.error(`backlog-check: ${problem}\n${USAGE}`); return 2; }
  }
  const clash = ['next-ids', 'impact', 'write', 'fingerprint', 'chains', 'review-gate'].filter((k) => args.mockups && args[k] !== undefined);
  if (clash.length) { console.error(`backlog-check: --mockups is refused with --${clash.join(', --')}\n${USAGE}`); return 2; }
  if (gate !== undefined) {
    if (Object.keys(args).some((k) => !['_', 'root', 'review-gate', 'unchecked'].includes(k))) { console.error('backlog-check: --review-gate takes only --root and --unchecked'); return 2; }
    if (!REVIEW_CONSUMERS.includes(gate)) { console.error(`backlog-check: --review-gate: unknown command ${JSON.stringify(gate)} (one of ${REVIEW_CONSUMERS.join(', ')})\n${USAGE}`); return 2; }
  }
  if (args.mapped) {
    if (Object.keys(args).some((k) => !['_', 'root', 'mapped'].includes(k))) { console.error('backlog-check: --mapped takes only --root'); return 2; }
    return printMapped(root);
  }
  const json = args.json === true;

  if (args['system-only']) {
    let system;
    try { system = loadSystem(root); } catch (err) { report({ errors: [err.message], warnings: [] }, { json }); return 1; }
    if (system === null) { console.error(`backlog-check: docs/map/system.yaml not found under ${root}`); return 2; }
    const res = checkSystem(system);
    report(res, { json });
    return res.errors.length ? 1 : 0;
  }

  if (args.candidate && args.fingerprint) { console.error('backlog-check: --fingerprint is refused with --candidate (fingerprint the installed set)'); return 2; }
  const candidate = args.candidate ? path.resolve(root, args.candidate) : null;
  const backlogPath = candidate ? path.join(candidate, 'backlog.md') : path.join(root, '.agents', 'backlog.md');
  const epicDir = candidate ? path.join(candidate, 'backlog') : path.join(root, EPIC_DIR);
  const { md, epicFiles } = readBacklogFiles(backlogPath, epicDir);
  // Allow-list, so a mode flag added later is never "allocation only" by default.
  const allocationOnly = args['next-ids'] && Object.keys(args).every((k) => ['_', 'root', 'prd', 'json', 'next-ids'].includes(k));
  // A genuinely pre-backlog project (no index, no Epic file) still gets its next register ids;
  // a blank index or Epic files without one keep the refusal, so no occupied E<n> is advertised.
  const preBacklog = allocationOnly && md === null && !epicFiles.length;
  if (!preBacklog && (md === null || md.trim() === '')) { console.error(`backlog-check: ${candidate ? `${backlogPath}` : '.agents/backlog.md'} not found under ${root}\n${USAGE}`); return 2; }
  if (gate !== undefined) return reviewGate(root, backlogPath, md, epicFiles, gate, args.unchecked === true);
  if (args['review-snapshot']) {
    const refused = guardedSnapshot && refuseUnlessLocal(root, 'backlog-check --review-snapshot --out');
    if (refused) { console.error(refused); return 1; }
    fs.writeFileSync(path.resolve(args.out), `${JSON.stringify(reviewSnapshot(root, md, epicFiles, { dir: args.dir }), null, 2)}\n`);
    return 0;
  }
  if (args['record-review']) {
    const r = recordReview(root, backlogPath, md, epicFiles, { ...args, tasks, snapshot: path.resolve(args.snapshot) });
    if (r.code === 2 || r.refused) console.error(r.out); else console.log(r.out);
    return r.code;
  }
  if (args.fingerprint) { console.log(reviewFingerprint(md, epicFiles)); return 0; }
  const parsed = parseBacklog(md ?? '', { epicFiles });
  if (parsed.legacy && candidate) { console.error('backlog-check: --candidate: legacy WP backlog — a candidate must be a new-format backlog'); return 1; }
  if (parsed.legacy) {
    const msg = LEGACY_MESSAGE;
    if (json) console.log(JSON.stringify({ errors: [], warnings: [msg], legacy: true })); else console.log(`backlog-check: ${msg}`);
    return 0;
  }
  if (parsed.preScope) {
    if (json) console.log(JSON.stringify({ errors: [PRE_SCOPE_MESSAGE], warnings: [], preScope: true })); else console.log(`backlog-check: ${PRE_SCOPE_MESSAGE}`);
    return 1;
  }
  if (parsed.preDetail) {
    if (json) console.log(JSON.stringify({ errors: [PRE_DETAIL_MESSAGE], warnings: [], preDetail: true })); else console.log(`backlog-check: ${PRE_DETAIL_MESSAGE}`);
    return 1;
  }

  if (args.mockups) {
    // A candidate's ties resolve against the repo root, which holds the mockup files.
    const set = mockupSet(root, parsed, { dir: args.dir });
    if (!candidate) { console.log(JSON.stringify(set)); return 0; }
    const repo = readBacklogFiles(path.join(root, '.agents', 'backlog.md'), path.join(root, EPIC_DIR));
    const repoParsed = parseBacklog(repo.md ?? '', { epicFiles: repo.epicFiles });
    const repoSet = mockupSet(root, repoParsed, { dir: args.dir });
    console.log(JSON.stringify({ ...set, changed: changedMockups(repoParsed, parsed, repoSet, set) }));
    return 0;
  }

  if (args.chains) {
    console.log(JSON.stringify({ chains: Object.fromEntries(chainPaths(parsed.tasks)) }));
    return 0;
  }

  const prdNamed = candidate ? path.join(candidate, 'PRD.md') : args.prd ?? parsed.sourcePrd;
  const prdPath = prdNamed ?? 'docs/PRD.md';
  if (prdNamed && !fs.existsSync(path.resolve(root, prdNamed))) { console.error(`backlog-check: PRD not found at ${prdNamed} (named by ${args.prd ? '--prd' : 'the backlog header'})`); return 2; }

  const inventory = loadInventory(root, prdPath);
  if (args['next-ids']) {
    const out = nextIds(root, parsed, inventory);
    const unknown = args._.filter((id) => !out.tasks[id]);
    if (unknown.length) { console.error(`backlog-check: --next-ids: unknown Task id(s) ${unknown.join(', ')}`); return 2; }
    if (args._.length) out.tasks = Object.fromEntries(args._.map((id) => [id, out.tasks[id]]));
    console.log(JSON.stringify(out));
    return 0;
  }
  if (args.impact) {
    const ids = args.impact.split(',').map((s) => s.trim()).filter(Boolean);
    console.log(JSON.stringify({ impact: impactOf(ids, parsed, readIfExists(path.resolve(root, prdPath))) }));
    return 0;
  }
  const warnings = [];
  if (!inventory.prdExists) warnings.push(`PRD not found at ${prdPath} — requirement coverage not checked`);
  if (inventory.architectureDraft) warnings.push('docs/architecture.md is draft — AD ids not loaded');
  const res = checkAgainstRoot(root, parsed, inventory, { adoptionDir: args.adoption ? candidate : null });
  res.warnings.unshift(...warnings);
  if (!candidate) res.warnings.push(...staleTaskWarnings(parsed.tasks, loadPlanTasks(root)));

  if (candidate && !res.errors.length) {
    // A candidate must be installable: --write would otherwise fail only after the swap.
    try {
      locateRegions(md, ['storymap']);
      replaceRegion(md, 'storymap', renderStoryMap(parsed.tasks, inventory.flows) || '_No flows in docs/discovery.md — no story map._');
    } catch (err) { res.errors.push(`candidate: ${err.message}`); }
  }

  const notes = [];
  if (!res.errors.length && parsed.tasks.length) {
    if (args.write) {
      // Candidate mode renders inside the candidate directory only — the repo files are never touched.
      try {
        locateRegions(md, Object.keys(REGIONS));
        const storyMap = renderStoryMap(parsed.tasks, inventory.flows);
        const next = replaceRegion(md, 'storymap', storyMap || '_No flows in docs/discovery.md — no story map._');
        const changed = epicFiles.map((f) => ({ name: f.name, next: renderEpicFile(f.text, parsed), text: f.text })).filter((f) => f.next !== f.text);
        const refused = ownerGuardedWrite && refuseUnlessLocal(root, 'backlog-check --write');
        if (refused) { console.error(refused); return 1; }
        // Epic files first, backlog.md last: an interrupted write leaves the index stale, never the details.
        for (const f of changed) writeAtomic(path.join(epicDir, f.name), f.next);
        if (next !== md) writeAtomic(backlogPath, next);
        const label = path.relative(root, backlogPath).split(path.sep).join('/');
        notes.push(`wrote the story map into ${label} and the meta lines of ${changed.length} Epic file(s)${next === md && !changed.length ? ' (unchanged)' : ''}`);
      } catch (err) {
        res.errors.push(err.message);
      }
    }
  } else if (args.write && res.errors.length) {
    notes.push('--write skipped: fix the errors first');
  }
  report(res, { json, notes });
  return res.errors.length ? 1 : 0;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try {
    process.exitCode = main();
  } catch (err) {
    console.error(`backlog-check: ${err.message}`);
    process.exitCode = 1;
  }
}
