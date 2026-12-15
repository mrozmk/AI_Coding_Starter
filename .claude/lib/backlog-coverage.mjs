// Discovery coverage gate (#528): does the discovery output reach the backlog? Every active `BR-n`,
// every PRD non-goal and every feeding screen must be carried (or, for a rule or a screen, excluded
// with a reason under `## Consciously out of scope`); the critical flow (per id and per activity)
// and every flow's stated exceptions must have a CORE/MUST carrier and — when cites are checked — a
// criterion citing their ids; no live Task may be unsupported. Prints the gaps and the `cite` map
// (the ids each Task's criteria must cite). Reads the PRD, docs/discovery.md, docs/architecture.md
// and the backlog only; never `.agents/sources/` (a path resolving there exits 2 before any read).
// With an adoption record (.agents/backlog/adoption.md, #468) an obligation carried only by Tasks
// adopted with client-owned criteria is a warning, not a gap, and such a Task leaves the cite map.
//
//   node .claude/lib/backlog-coverage.mjs [--root <dir>] [--prd <path>] [--criteria | --cut] [--json]
//
// Cites are checked under `**Detail:** full` or with --criteria; --cut checks carriers only,
// whatever the header says. Exit 0 = no gap · 1 = gaps · 2 = usage, missing input, a sources path,
// a legacy / pre-Scope / pre-detail backlog, or an unexpected error.

import path from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  readBacklogFiles, parseBacklog, mockupSet, loadInventory, resolveTask, adoptionFor, adoptionBlock, requirementEdges, covers, qualityMarker,
  parseTables, cleanId, isNone, fenceMask, realPath, within, readIfExists, byIdAsc,
  LEGACY_MESSAGE, PRE_SCOPE_MESSAGE, PRE_DETAIL_MESSAGE,
} from './backlog-check.mjs';

const USAGE = `usage: backlog-coverage.mjs [--root <dir>] [--prd <path>] [--criteria | --cut] [--json]
  --root      project root (default: cwd)
  --prd       PRD path (default: the backlog header's **Source PRD:**, else docs/PRD.md)
  --criteria  check criterion cites whatever the **Detail:** header says
  --cut       check carriers only, whatever the header says (refused with --criteria)
  --json      print { gaps, cite, excluded, skipped } instead of text (plus warnings when .agents/backlog/adoption.md is present)
exit 0 = no gap · 1 = gaps · 2 = usage / missing input / a path under .agents/sources / legacy backlog`;
const BOOL_FLAGS = new Set(['criteria', 'cut', 'json', 'help']);
const VALUE_FLAGS = new Set(['root', 'prd']);
const KIND_ORDER = ['adoption', 'rule', 'non-goal', 'screen', 'exception', 'criterion', 'unsupported', 'exclusion'];
const SUPPORT = /^(R|G|FL|BR|AD|NFR)-\d+(\.A\d+)?$/;
const OUT_OF_SCOPE = /^##\s+Consciously out of scope\b/i;
const NON_GOAL_PREFIX = '- non-goal (PRD §4: ';
const MAPPED_ID = /\b(?:FL-\d+(?:\.A\d+)?|R-\d+|BR-\d+)\b/g;
// Mirrored from backlog-check.mjs (module-private there): quoted provenance is content, never a field.
const unquoted = (text) => text.replace(/Quote:\s*"[^"]*"/g, '').replace(/·\s*"[^"]*"/g, '');

class Exit extends Error {
  constructor(code, msg) { super(msg); this.code = code; }
}
const die = (code, msg) => { throw new Exit(code, msg); };

function parseArgs(argv) {
  const args = {};
  for (let i = 0; i < argv.length; i += 1) {
    const key = argv[i].startsWith('--') ? argv[i].slice(2) : null;
    const next = argv[i + 1];
    if (key && BOOL_FLAGS.has(key)) args[key] = true;
    else if (key && VALUE_FLAGS.has(key) && next !== undefined && !next.startsWith('--')) { args[key] = next; i += 1; } else return null;
  }
  return args;
}

const escapeRe = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
// `R-1` matches neither `BR-1` nor `R-12`; `FL-1` never matches inside `FL-1.A2`; a sentence period may follow.
const citeRe = (id) => new RegExp(`(?<![\\w-])${escapeRe(id)}(?!\\w|\\.\\w)`);
const uniqSorted = (ids) => [...new Set(ids)].sort(byIdAsc);
const normKey = (s) => s.replace(/[`*]/g, '').replace(/\s+/g, ' ').trim();

/** Per line: true inside the unfenced section whose `## ` heading matches `heading`. */
function sectionMask(lines, heading) {
  const fenced = fenceMask(lines);
  let inside = false;
  return lines.map((line, i) => {
    if (fenced[i]) return false;
    if (/^##\s/.test(line)) inside = heading.test(line);
    return inside;
  });
}

/** The `## Consciously out of scope` lines: id and screen exclusions, non-goal carriers. */
function outOfScopeLines(md) {
  const lines = md.split(/\r?\n/);
  const inside = sectionMask(lines, OUT_OF_SCOPE);
  const out = { ids: [], screens: [], nonGoals: [] };
  lines.forEach((raw, i) => {
    if (!inside[i]) return;
    const line = raw.trim();
    if (line.startsWith(NON_GOAL_PREFIX)) {
      const rest = line.slice(NON_GOAL_PREFIX.length);
      const cut = rest.indexOf(' — ');
      const head = (cut === -1 ? rest : rest.slice(0, cut)).trimEnd();
      if (head.endsWith(')')) out.nonGoals.push(normKey(head.slice(0, -1)));
      return;
    }
    const s = /^- screen: (.+?)(?: — (.+))?$/.exec(line);
    if (s) { out.screens.push({ name: s[1].trim(), reason: s[2]?.trim() ?? '' }); return; }
    const m = /^- ([A-Z]+-\d+(?:\.A\d+)?)(?: — (.+))?$/.exec(line);
    if (m) out.ids.push({ id: m[1], reason: m[2]?.trim() ?? '' });
  });
  return out;
}

/** The PRD `## 4.` non-goal bullets: the text before the first ` — `, normalised. */
function prdNonGoals(prdMd) {
  const lines = prdMd.split(/\r?\n/);
  const inside = sectionMask(lines, /^##\s+4\./);
  const keys = [];
  let open = false;
  lines.forEach((line, i) => {
    if (!inside[i]) { open = false; return; }
    if (/^#/.test(line)) { open = false; return; }
    if (/^\*\*/.test(line.trim())) { open = /out of scope|non-goals/i.test(line); return; }
    const b = open ? /^\s*[-*]\s+(.+)$/.exec(line) : null;
    if (!b) return;
    const cut = b[1].indexOf(' — ');
    const key = normKey(cut === -1 ? b[1] : b[1].slice(0, cut));
    if (key) keys.push(key);
  });
  return keys;
}

/** Screen name → active `R-n` ids whose PRD line carries `Design: …#<Screen>` (quoted provenance stripped). */
function designFields(prdMd, edges) {
  const lines = prdMd.split(/\r?\n/);
  const fenced = fenceMask(lines);
  const byScreen = new Map();
  lines.forEach((line, i) => {
    const m = /^\s*[-*]\s+\*\*(R-\d+)\*\*/.exec(line);
    if (fenced[i] || !m || !edges.get(m[1])?.active) return;
    const field = /Design:\s*([^·]+)/.exec(unquoted(line));
    if (!field) return;
    for (const part of field[1].split(',')) {
      const hash = part.lastIndexOf('#');
      if (hash === -1) continue;
      const name = part.slice(hash + 1).trim();
      if (!byScreen.has(name)) byScreen.set(name, []);
      byScreen.get(name).push(m[1]);
    }
  });
  return byScreen;
}

// A wrapped `Exceptions:` line ends at a blank line, a heading, a list item, a table row, a bold
// label or another `Label:` line.
const ENDS_PARAGRAPH = /^\s*$|^\s*(?:#|[-*+]\s|\d+\.\s|\||\*\*[^*]+:\*\*|[A-Z][A-Za-z-]*:\s)/;

/** Live flows' `Exceptions:` lines in discovery, continuation lines included: `[{ flow, tokens }]` (unfenced, inside the flow's `### FL-n` section). */
function exceptionLines(disc, liveFlows) {
  const lines = disc.split(/\r?\n/);
  const fenced = fenceMask(lines);
  const out = [];
  let flow = null;
  let open = null;
  lines.forEach((line, i) => {
    if (fenced[i]) { open = null; return; }
    if (open && !ENDS_PARAGRAPH.test(line)) { open.text += ` ${line.trim()}`; return; }
    open = null;
    const h = /^###\s+(FL-\d+)\b/.exec(line);
    if (h) { flow = liveFlows.has(h[1]) ? h[1] : null; return; }
    if (/^#{1,3}\s/.test(line)) { flow = null; return; }
    const e = /^\s*Exceptions:\s*(.*)$/.exec(line);
    if (e && flow) { open = { flow, text: e[1] }; out.push(open); }
  });
  // A line that states no exception (`none`, any case, optional period) carries nothing to check.
  return out.filter(({ text }) => !/^\s*none\.?\s*$/i.test(text))
    .map(({ flow, text }) => ({ flow, tokens: text.match(/\b(?:BR|R)-\d+\b/g) ?? [] }));
}

function refuseSources(src, abs, label) {
  if (src === null) return;
  const real = realPath(abs) ?? abs;
  if (within(src, real)) die(2, `${label} is under .agents/sources — the backlog stage never reads the sources`);
}

export function coverage(root, { prd = null, criteria = false, cut = false } = {}) {
  const realRoot = realPath(root) ?? root;
  const src = realPath(path.join(realRoot, '.agents', 'sources'));
  const backlogPath = path.join(root, '.agents', 'backlog.md');
  const epicDir = path.join(root, '.agents', 'backlog');
  // Read boundary, fixed inputs — before any read.
  for (const [abs, label] of [[backlogPath, '.agents/backlog.md'], [epicDir, '.agents/backlog'],
    [path.join(root, 'docs', 'discovery.md'), 'docs/discovery.md'], [path.join(root, 'docs', 'architecture.md'), 'docs/architecture.md'],
    [path.join(root, '.agents', 'backlog', 'adoption.md'), '.agents/backlog/adoption.md']]) {
    if (realPath(abs)) refuseSources(src, abs, label);
  }
  const { md, epicFiles } = readBacklogFiles(backlogPath, epicDir);
  if (md === null) die(2, 'no .agents/backlog.md');
  const parsed = parseBacklog(md, { epicFiles });
  if (parsed.legacy) die(2, LEGACY_MESSAGE);
  if (parsed.preScope) die(2, PRE_SCOPE_MESSAGE);
  if (parsed.preDetail) die(2, PRE_DETAIL_MESSAGE);
  const live = parsed.tasks.filter((t) => !t.withdrawn);
  // Read boundary, named inputs: the PRD and every Ref spec a live Task names.
  const prdPath = prd ?? parsed.sourcePrd ?? 'docs/PRD.md';
  // Resolved against `root`, as the readers resolve them, so the path checked is the path opened.
  refuseSources(src, path.resolve(root, prdPath), prdPath);
  for (const t of live) {
    for (const p of (t.ref ?? '').split(',').map((s) => cleanId(s)).filter((s) => s.endsWith('.md'))) {
      refuseSources(src, path.resolve(root, p), `${t.id} Ref ${p}`);
    }
  }
  const prdMd = readIfExists(path.resolve(root, prdPath));
  if (prdMd === null) die(2, `no PRD at ${prdPath}`);

  const inventory = loadInventory(root, prdPath);
  const disc = readIfExists(path.join(root, 'docs', 'discovery.md'));
  const edges = requirementEdges(prdMd);
  const active = (id) => inventory.ids.get(id)?.state === 'active';
  const carries = (holder, id) => holder.traces.includes(id)
    || holder.traces.some((r) => { const e = edges.get(r); return e?.active && e.targets.some((t) => covers(id, t)); });
  const eligible = live.filter((t) => t.scope === 'CORE' || t.scope === 'MUST');
  const checkCites = criteria || (parsed.detail === 'full' && !cut);
  // A keyed Task under an invalid adoption record: a gap of its own, and its local criteria cite nothing.
  const blocked = new Map(live.flatMap((t) => { const why = adoptionBlock(root, parsed, t); return why ? [[t.id, why]] : []; }));
  const resolved = new Map(live.map((t) => [t.id, resolveTask(root, parsed, t)]));
  const cites = (t, ids) => !blocked.has(t.id) && resolved.get(t.id).current.some((c) => !c.withdrawn && ids.some((id) => citeRe(id).test(c.text)));
  // Eligible Tasks adopted with client-owned criteria (→ key): their criteria live in Jira, never cited here.
  const adoption = adoptionFor(root, parsed);
  const client = new Map(eligible.flatMap((t) => (adoption.rows.get(t.id)?.criteria === 'client' ? [[t.id, adoption.rows.get(t.id).key]] : [])));
  const warnings = [];
  const allClient = (holders) => holders.every((t) => client.has(t.id));
  const warnClient = (x, holders) => {
    warnings.push(`${x} carried by client-owned criteria of ${holders.map((t) => client.get(t.id)).join(', ')} — not checked locally`);
  };

  const gaps = [];
  const gap = (kind, key, need) => gaps.push({ kind, key, need });
  for (const [id, why] of blocked) gap('adoption', id, why);
  const skipped = disc === null
    ? ['rule', 'screen', 'exception', 'discovery obligations'].map((what) => ({ what, reason: 'no docs/discovery.md' }))
    : [];

  // Exclusions.
  const oos = outOfScopeLines(md);
  const excluded = [];
  const excludedIds = new Set();
  for (const { id, reason } of oos.ids) {
    if (!reason) gap('exclusion', id, 'no reason');
    else if (!/^BR-\d+$/.test(id) || !active(id)) gap('exclusion', id, 'only an active BR-n can be excluded');
    else { excluded.push({ key: id, reason }); excludedIds.add(id); }
  }

  // rule
  for (const [id, def] of inventory.ids) {
    if (!/^BR-\d+$/.test(id) || def.source !== 'discovery' || def.state !== 'active' || excludedIds.has(id)) continue;
    if (!live.some((t) => carries(t, id)) && !parsed.outside.some((x) => carries(x, id))) {
      gap('rule', id, 'a Task or outside row that traces it (or an R-n it traces), or an exclusion line');
    }
  }

  // non-goal
  const carried = new Set(oos.nonGoals.map((k) => k.toLowerCase()));
  for (const key of prdNonGoals(prdMd)) {
    if (!carried.has(key.toLowerCase())) gap('non-goal', key, `a "- non-goal (PRD §4: ${key})" line under ## Consciously out of scope`);
  }

  // screen
  if (disc !== null) {
    const lines = disc.split(/\r?\n/);
    const inDesigns = sectionMask(lines, /^##\s+Designs\b/);
    const rowsOf = (...cols) => parseTables(disc).filter((t) => cols.every((c) => t.header.includes(c)))
      .flatMap((t) => t.rows.filter((r) => inDesigns[r._line - 1]));
    const extension = /\*\*Project type:\*\*\s*existing codebase extension/i.test(disc);
    const groups = new Map();
    for (const row of rowsOf('Design', 'Status', 'Screen', 'Serves')) {
      const status = cleanId(row.Status).toLowerCase();
      const screen = cleanId(row.Screen);
      if (isNone(screen) || !(status === 'target' || (extension && status === 'current'))) continue;
      if (!groups.has(screen)) groups.set(screen, []);
      groups.get(screen).push(row);
    }
    const actions = rowsOf('Screen', 'Element or action', 'Maps to');
    const design = designFields(prdMd, edges);
    const rejected = mockupSet(root, parsed).rejected;
    const tied = (locator) => live.some((t) => resolved.get(t.id).mockups.some((m) => m === locator
      && !rejected.some((r) => r.task === t.id && r.path === m)));
    const screenExcluded = new Set();
    for (const { name, reason } of oos.screens) {
      if (!groups.has(name)) gap('exclusion', `screen: ${name}`, 'no feeding design row has this screen');
      else if (!reason) gap('exclusion', `screen: ${name}`, 'no reason');
      else { excluded.push({ key: `screen: ${name}`, reason }); screenExcluded.add(name); }
    }
    for (const [screen, rows] of groups) {
      const mapped = [
        ...rows.flatMap((r) => cleanId(r.Serves).match(MAPPED_ID) ?? []),
        ...actions.filter((a) => cleanId(a.Screen) === screen).flatMap((a) => cleanId(a['Maps to']).match(MAPPED_ID) ?? []),
        ...(design.get(screen) ?? []),
      ];
      const ok = screenExcluded.has(screen) || mapped.some((id) => live.some((t) => carries(t, id)))
        || rows.some((r) => tied(cleanId(r.Design)));
      if (!ok) gap('screen', screen, 'a live Task that serves it (an id its row, a Screen actions row or a Design field maps), ties its design, or a "- screen: <Screen> — <reason>" line');
    }
  }

  // Obligations: the critical set (per id and per activity) and every live flow's exception ids.
  const liveFlows = inventory.flows.filter((f) => !f.withdrawn);
  const critical = liveFlows.filter((f) => f.critical);
  const activities = critical.flatMap((f) => f.activities.filter((a) => !a.withdrawn && active(a.id)).map((a) => ({ flow: f.id, id: a.id })));
  const idObligations = new Set();
  for (const [r, e] of edges) {
    if (!e.active) continue;
    const delivers = e.targets.some((t) => activities.some((a) => covers(a.id, t)) || critical.some((f) => t.id === f.id));
    if (!delivers) continue;
    idObligations.add(r);
    for (const t of e.targets) if (/^BR-\d+$/.test(t.id) && active(t.id)) idObligations.add(t.id);
  }
  if (disc !== null) {
    for (const { flow, tokens } of exceptionLines(disc, new Set(liveFlows.map((f) => f.id)))) {
      if (!tokens.length) { gap('exception', flow, 'an id (BR-n or R-n) for each stated exception — /discover gives it one'); continue; }
      for (const id of tokens) if (active(id)) idObligations.add(id);
    }
  }
  for (const id of excludedIds) idObligations.delete(id);
  for (const x of [...idObligations].sort(byIdAsc)) {
    const holders = eligible.filter((t) => carries(t, x));
    if (!holders.length) gap('criterion', x, 'a CORE/MUST Task that carries it');
    else if (checkCites && !holders.some((t) => cites(t, [x]))) {
      if (allClient(holders)) warnClient(x, holders);
      else gap('criterion', x, `a criterion citing it on one of ${holders.map((t) => t.id).join(', ')}`);
    }
  }
  // An activity's cite set on one holder: the active R-n it traces that deliver the activity, plus the activity.
  const deliverers = (t, a) => t.traces.filter((r) => edges.get(r)?.active && edges.get(r).targets.some((tt) => covers(a, tt)));
  for (const { id: a } of activities) {
    // Direct traces only: a whole-flow R-n must not make every Task tracing it a holder of every activity.
    const holders = eligible.filter((t) => t.traces.includes(a));
    if (!holders.length) { gap('criterion', a, 'a CORE/MUST Task that traces it'); continue; }
    if (checkCites && !holders.some((t) => cites(t, [...deliverers(t, a), a]))) {
      if (allClient(holders)) { warnClient(a, holders); continue; }
      const ids = uniqSorted(holders.flatMap((t) => [...deliverers(t, a), a]));
      gap('criterion', a, `a criterion on one of ${holders.map((t) => t.id).join(', ')} citing one of ${ids.join(', ')}`);
    }
  }
  const cite = {};
  for (const t of eligible) {
    if (client.has(t.id)) continue;
    const ids = [...idObligations].filter((x) => carries(t, x));
    for (const { id: a } of activities) {
      if (!t.traces.includes(a)) continue;
      const d = deliverers(t, a);
      ids.push(...(d.length ? d : [a]));
    }
    if (ids.length) cite[t.id] = uniqSorted(ids);
  }

  // unsupported
  for (const t of live) {
    if (qualityMarker(t.title)?.known) continue;
    if (!t.traces.some((id) => SUPPORT.test(id) && active(id))) gap('unsupported', t.id, 'a trace to an active R-/G-/FL-/BR-/AD-/NFR- id');
  }

  gaps.sort((a, b) => KIND_ORDER.indexOf(a.kind) - KIND_ORDER.indexOf(b.kind) || byIdAsc(a.key, b.key));
  return { gaps, cite, excluded, skipped, ...(adoption.present ? { warnings } : {}) };
}

export function main(argv = process.argv.slice(2)) {
  const args = parseArgs(argv);
  if (!args || args.help || (args.criteria && args.cut)) { console.error(USAGE); return 2; }
  const root = path.resolve(args.root ?? process.cwd());
  let result;
  try {
    result = coverage(root, { prd: args.prd ?? null, criteria: args.criteria === true, cut: args.cut === true });
  } catch (err) {
    if (!(err instanceof Exit)) throw err;
    console.error(`backlog-coverage: ${err.message}`);
    return err.code;
  }
  if (args.json) console.log(JSON.stringify(result));
  else {
    for (const g of result.gaps) console.log(`gap: ${g.kind} ${g.key} — ${g.need}`);
    for (const s of result.skipped) console.log(`skipped: ${s.what} — ${s.reason}`);
    for (const [id, ids] of Object.entries(result.cite)) console.log(`cite: ${id} ${ids.join(', ')}`);
    for (const w of result.warnings ?? []) console.log(`warning: ${w}`);
    console.log(`backlog-coverage: ${result.gaps.length} gap(s)`);
  }
  return result.gaps.length ? 1 : 0;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try {
    process.exitCode = main();
  } catch (err) {
    console.error(`backlog-coverage: ${err.message}`);
    process.exitCode = 2;
  }
}
