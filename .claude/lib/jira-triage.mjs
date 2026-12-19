#!/usr/bin/env node
// Triage of adopted backlog rows against the client's live Jira (#470; contract:
// .agents/specs/2026-12-16-triage-jira-drift-adopted-rows.md, .agents/reference/jira-adoption.md →
// Triage after adoption). The MCP reads and the owner's questions stay `/jira triage` (Flow K) and
// `/jira send`; every classification and write decision on the saved reads is this script's.
//   keys    — the bound keys (receipt bindings, adoption.md rows) and watched dependency keys to read
//   triage  — classify each binding against the reviewed baseline → `.agents/jira/triage/<UTC>.md`
//             (the report, ending in its `triage-observations` payload); never written over
//   accept  — `--record` the report's observations, or `--decision <id>` close one occurrence
//             → `.agents/backlog/adoption-reviewed.json` (the committed reviewed baseline)
//   seeded  — a slice's bindings and dependencies are in the baseline (the restage precondition)
//   stats   — the reconciliation line over the ledger (raised → closed)
//   compare — /jira send: Task drafts against fresh unbound client tickets under their Epic
//   hold    — /jira send: write `held_by` into a confirmed held draft
// Writes only the report (triage), the baseline (accept, after the R6 owner re-check, under a lock,
// compare-and-swap) and a draft's `held_by` line (hold). Never calls Jira. Node builtins only.
//
//   node jira-triage.mjs <keys|triage|accept|seeded|stats|compare|hold> [--root <dir>] …   (usage: --help)
//   exit 0 = done · 1 = refused / problems, one stderr line each, nothing written · 2 = usage or an unreadable input

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  NONE, DONE_RESOLUTION, TASK_ROW, EPIC_ROW, receipts, contained, readProblem, uniqueByKey, idOf, parentOf,
  updatedOf, linksOf, resolutionOf, summaryOf, statusOf, localStatus, typeIndex, ruleOf, edgeOf, planKeys, typeName,
  readText, readJson, readState, issuesOf, sameSet, projectOfKey, renderRow, separator, Exit, refuse, ISSUE_KEY,
} from './jira-adopt.mjs';
import { extract } from './jira-criteria.mjs';
import {
  parseBacklog, readBacklogFiles, readAdoption, refSpecs, approvedSpecs, pendingUpdate, writeAtomic, sha256, jiraKeyOf,
  byIdAsc, rowProtected, relPosix, within, JIRA_ISSUE_KEY_SOURCE, LEGACY_MESSAGE, PRE_SCOPE_MESSAGE, PRE_DETAIL_MESSAGE,
} from './backlog-check.mjs';
import { planOwner, backlogIsPlan, refuseUnlessLocal } from './plan-owner.mjs';

const USAGE = `usage: jira-triage.mjs keys --json [--slice <EPIC>]… [--root <dir>]
       jira-triage.mjs triage --types <P>=<f>… --batch <state> --page <f>…[ --batch …] [--issue <KEY>=<f>]… [--missing <KEY>=<reason>]… [--slice <EPIC>=<state> --page <f>…]… [--rank <EPIC>=<state> --page <f>…] [--rank-unavailable <EPIC>=<reason>] [--baseline-sha <sha>] --now <UTC> --out <file> [--root <dir>]
       jira-triage.mjs accept --report <f> (--record | --decision <id> --by <name> --ref <ref> --now <UTC>) [--root <dir>]
       jira-triage.mjs seeded --slice <EPIC> [--root <dir>]
       jira-triage.mjs stats --now <UTC> [--root <dir>]
       jira-triage.mjs compare --drafts <f>… --state <state> --page <f>… [--epic-key <KEY>] [--recovered <row>=<KEY>]… [--root <dir>]
       jira-triage.mjs hold --draft <f> --key <KEY> [--root <dir>]`;

export const BASELINE_REL = '.agents/backlog/adoption-reviewed.json';
const LOCK_REL = '.agents/backlog/.adoption-reviewed.lock';
const TRIAGE_DIR = '.agents/jira/triage';
const FENCE_OPEN = '```triage-observations';
const UTC = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z$/;
const CANCELLATION = new Set(["won't do", "won't fix", 'cancelled', 'canceled', 'declined', 'duplicate', 'rejected']);
const LABEL = {
  criteria: 'criteria', 'criteria-unreadable': 'criteria unreadable', parent: 'parent', closed: 'closed',
  'new-prerequisite': 'new prerequisite', 'reopened-dependency': 'reopened dependency', moved: 'moved', identity: 'identity', unreadable: 'unreadable',
};
const TARGETED = new Set(['new-prerequisite', 'reopened-dependency']);
/** A decision id `<issue id>:<slug>[:<target key>]` taken apart. */
const idParts = (id) => { const [iid, slug, ...t] = id.split(':'); return { iid, slug, target: t.join(':') }; };
const PROTECTED = '/update-backlog — protected: decide at its Phase 3 (delta-linked)';
// The compare stop list (spec §6): fixed, never tuned per project.
const STOP = new Set('the and for with from into onto this that when then are was were has have not but per via'.split(' '));
const CONTROL = ['backlog_row', 'summary', 'parent_epic_key', 'held_by', 'duplicate_waivers', 'jira_key'];

const usage = (msg = USAGE) => { throw new Exit(2, [msg]); };

// ---------------------------------------------------------------------------------------------
// Inputs
// ---------------------------------------------------------------------------------------------

const VALUE_FLAGS = new Set(['root', 'now', 'out', 'report', 'decision', 'by', 'ref', 'baseline-sha', 'state', 'epic-key', 'draft', 'key']);
const PAIR_FLAGS = { types: 'types', issue: 'issue', missing: 'missing', recovered: 'recovered', 'rank-unavailable': 'rankUnavailable' };

/** `{ cmd, <flag>: value, groups: [{ kind, epic, state, pages }], page: [], select: [], drafts: [], <pairs>: [[k, v]] }`. */
function parseArgs(argv) {
  const [cmd, ...rest] = argv;
  const a = { cmd, json: false, record: false, groups: [], page: [], select: [], drafts: [] };
  for (const p of Object.values(PAIR_FLAGS)) a[p] = [];
  let group = null;
  const pair = (v) => { const i = v.indexOf('='); if (i <= 0) usage(); return [v.slice(0, i), v.slice(i + 1)]; };
  for (let i = 0; i < rest.length; i += 1) {
    const f = rest[i];
    if (f === '--json') { a.json = true; continue; }
    if (f === '--record') { a.record = true; continue; }
    const v = rest[i + 1];
    if (!f.startsWith('--') || v === undefined || v.startsWith('--')) usage();
    const k = f.slice(2);
    i += 1;
    if (k === 'batch') { group = { kind: 'batch', state: v, pages: [] }; a.groups.push(group); } else if (k === 'slice' || k === 'rank') {
      if (a.cmd !== 'triage') { if (k === 'rank') usage(); a.select.push(v); group = null; continue; }
      const [epic, state] = v.includes('=') ? pair(v) : [v, null];
      if (k === 'rank' && !state) usage();
      group = { kind: k, epic, state, pages: [] };
      a.groups.push(group);
    } else if (k === 'page') (group ? group.pages : a.page).push(v);
    else if (k === 'drafts') a.drafts.push(v);
    else if (k in PAIR_FLAGS) a[PAIR_FLAGS[k]].push(pair(v));
    else if (VALUE_FLAGS.has(k) && !(k in a)) a[k] = v;
    else usage();
  }
  return a;
}
const need = (a, flags) => { if (flags.some((f) => a[f] === undefined)) usage(); };
const needNow = (v) => { if (!UTC.test(v ?? '')) usage('--now must be a UTC time (YYYY-MM-DDTHH:MM:SSZ)'); return v; };

/** Every object with its keys sorted, so equal data always serialises to equal bytes. */
function canon(v) {
  if (Array.isArray(v)) return v.map(canon);
  if (v && typeof v === 'object') return Object.fromEntries(Object.keys(v).sort().map((k) => [k, canon(v[k])]));
  return v;
}
const pretty = (v) => `${JSON.stringify(canon(v), null, 2)}\n`;
const same = (x, y) => JSON.stringify(canon(x ?? null)) === JSON.stringify(canon(y ?? null));
const isCancellation = (r) => CANCELLATION.has(String(r ?? '').replace(/’/g, "'").trim().toLowerCase());
/** A Jira or an ISO time → epoch ms (`2026-12-14 09:30:00 UTC`, `…T…+0000`), NaN when unreadable. */
function timeOf(s) {
  const t = String(s ?? '').trim().replace(/^(\d{4}-\d{2}-\d{2}) (\d{2}:\d{2}(?::\d{2})?) UTC$/, '$1T$2Z').replace(/([+-]\d{2})(\d{2})$/, '$1:$2');
  return Date.parse(t);
}
const daysBetween = (from, to) => Math.floor((timeOf(to) - timeOf(from)) / 86400000);

// ---------------------------------------------------------------------------------------------
// Preconditions, the adoption model, the baseline
// ---------------------------------------------------------------------------------------------

/** The plan owner, the parsed backlog and the adoption record — refused unless triage may run (spec §1). */
function preflight(root, { pending = false } = {}) {
  const { owner } = planOwner(root);
  if (!backlogIsPlan(owner)) refuse([`plan owner ${owner} — nothing adopted to triage`]);
  const { md, epicFiles } = readBacklogFiles(path.join(root, '.agents', 'backlog.md'));
  if (md === null || md.trim() === '') refuse(['no .agents/backlog.md — nothing adopted to triage']);
  const parsed = parseBacklog(md, { epicFiles });
  if (parsed.legacy) refuse([LEGACY_MESSAGE]);
  if (parsed.preScope) refuse([PRE_SCOPE_MESSAGE]);
  if (parsed.preDetail) refuse([PRE_DETAIL_MESSAGE]);
  if (parsed.problems.length) refuse([`.agents/backlog.md: ${parsed.problems[0]}`]);
  const adoption = readAdoption(root, parsed);
  if (!adoption.present) refuse(['no .agents/backlog/adoption.md — nothing adopted to triage']);
  if (adoption.problems.length) refuse([`adoption.md is invalid — ${adoption.problems[0]}; repair it first (.agents/reference/jira-adoption.md)`]);
  if (pending) { const busy = pendingUpdate(root); if (busy) refuse([`an install is in flight — finish /update-backlog first (${busy})`]); }
  return { owner, parsed, adoption };
}

/** The baseline bytes' sha and data (an absent file is the empty baseline, sha `none`). */
function loadBaseline(root) {
  const file = path.join(root, BASELINE_REL);
  if (!fs.existsSync(file)) return { sha: 'none', data: { v: 1, keys: {}, deps: [], decisions: [] } };
  const bytes = fs.readFileSync(file);
  let data;
  try { data = JSON.parse(bytes.toString('utf8')); } catch { return usage(`${BASELINE_REL} is not readable JSON`); }
  if (!data || data.v !== 1 || typeof data.keys !== 'object' || !Array.isArray(data.deps) || !Array.isArray(data.decisions)) usage(`${BASELINE_REL} is not a triage baseline (v 1)`);
  return { sha: sha256(bytes), data };
}

/**
 * The adopted slices and bindings: `{ slices, chosen, bindings, tasks }` — `bindings` a Map key →
 * `{ key, id, row, kind: task|epic, slice }`; a receipt-less adoption.md row has no slice and takes its
 * id from the baseline (null before its first read).
 */
function model(root, pre, base, select) {
  const slices = [];
  for (const rc of receipts(root)) {
    if (!rc.stage.publishedOk || rc.stage.problems.length) refuse([`unreadable receipt ${rc.rel} — ${rc.stage.problems[0] ?? 'its ## Published table'}`]);
    slices.push({ key: rc.stage.slice, project: rc.stage.v('Project'), epicField: rc.stage.v('Epic field'), receipt: rc.rel, name: rc.name, stage: rc.stage, rootId: rc.stage.rootId });
  }
  const unknown = (select ?? []).filter((k) => !slices.some((s) => s.key === k));
  if (unknown.length) refuse([`no receipt for ${unknown[0]} — slices: ${slices.map((s) => s.key).join(', ') || 'none'}`]);
  const chosen = select && select.length ? slices.filter((s) => select.includes(s.key)) : slices;
  const bindings = new Map();
  for (const s of chosen) {
    for (const p of s.stage.published) {
      const kind = TASK_ROW.test(p.row) ? 'task' : EPIC_ROW.test(p.row) ? 'epic' : null;
      if (kind && !bindings.has(p.key)) bindings.set(p.key, { key: p.key, id: p.id, row: p.row, kind, slice: s });
    }
  }
  const published = new Set(slices.flatMap((s) => s.stage.published.map((p) => p.key)));
  const byKey = new Map(Object.entries(base.keys).map(([id, e]) => [e.key, id]));
  for (const [row, r] of pre.adoption.rows) {
    if (published.has(r.key) || bindings.has(r.key)) continue;
    bindings.set(r.key, { key: r.key, id: byKey.get(r.key) ?? null, row, kind: 'task', slice: null });
  }
  const anyBinding = slices.some((s) => s.stage.published.length) || pre.adoption.rows.size > 0;
  if (!anyBinding) refuse(['nothing adopted — nothing to triage']);
  // Every adopted Task, selected slice or not: a route to a blocker bound elsewhere is a Depends on edit.
  const boundTasks = new Map([...bindings].filter(([, b]) => b.kind === 'task'));
  for (const s of slices) for (const p of s.stage.published) if (TASK_ROW.test(p.row) && !boundTasks.has(p.key)) boundTasks.set(p.key, { key: p.key, row: p.row, kind: 'task' });
  return { slices, chosen, bindings, boundTasks, tasks: new Map(pre.parsed.tasks.map((t) => [t.id, t])) };
}

const isBlockedBy = (phrase) => /^is blocked by$/i.test(String(phrase).trim());
const notADependency = (resolution) => /^not a dependency/i.test(String(resolution).trim());

/**
 * The dependencies to watch for the bound Tasks: the baseline's, every blocked-by receipt edge (not
 * resolved `not a dependency`) and every local `Depends on` with a Jira key. `{ deps, watchOnly }` —
 * `watchOnly` the targets read for status only (non-blocking or `not a dependency` edges).
 */
function plannedDeps(m, base) {
  const deps = new Map();
  const watchOnly = new Set();
  const add = (d) => { const k = `${d.dependent}>${d.target}`; const prev = deps.get(k); if (!prev) deps.set(k, d); else prev.firstDone ??= d.firstDone; };
  for (const d of base.deps) if (m.bindings.get(d.dependent)?.kind === 'task') add({ dependent: d.dependent, target: d.target, target_id: d.target_id ?? null, relation: d.relation, source: d.source, firstDone: null });
  for (const s of m.chosen) {
    for (const e of s.stage.edges) {
      if (!isBlockedBy(e.phrase) || notADependency(e.resolution) || m.bindings.get(e.src)?.kind !== 'task') {
        for (const k of [e.src, e.tgt]) if (!m.bindings.has(k)) watchOnly.add(k);
        continue;
      }
      add({ dependent: e.src, target: e.tgt, target_id: null, relation: 'blocks:in', source: `receipt ${s.name}`, firstDone: e.resolution === DONE_RESOLUTION });
    }
  }
  // A reviewed inward blocking link is a dependency too, unless the owner acknowledged it as none.
  const rejected = new Set((base.decisions ?? []).filter((d) => d.closed_at && /^ack: not a dependency/i.test(d.ref ?? '')).map((d) => d.id));
  const edgeNotDep = new Set(m.slices.flatMap((s) => s.stage.edges).filter((e) => notADependency(e.resolution)).map((e) => `${e.src}>${e.tgt}`));
  for (const [id, e] of Object.entries(base.keys ?? {})) {
    if (m.bindings.get(e.key)?.kind !== 'task') continue;
    for (const t of prereqTargets(e.links ?? [])) {
      if (!rejected.has(`${id}:new-prerequisite:${t}`) && !edgeNotDep.has(`${e.key}>${t}`)) add({ dependent: e.key, target: t, target_id: null, relation: 'blocks:in', source: 'reviewed link', firstDone: null });
    }
  }
  for (const b of m.bindings.values()) {
    if (b.kind !== 'task') continue;
    for (const depId of m.tasks.get(b.row)?.deps ?? []) {
      const dt = m.tasks.get(depId);
      const k = jiraKeyOf(dt);
      if (k) add({ dependent: b.key, target: k, target_id: null, relation: 'depends on', source: `${b.row} Depends on ${depId}`, firstDone: dt.status === 'DONE' });
    }
  }
  return { deps: [...deps.values()], watchOnly };
}

/** Bound keys plus watched keys (the targets that are no binding), each set sorted. */
function inventory(m, base) {
  const planned = plannedDeps(m, base);
  const watched = new Set([...planned.deps.map((d) => d.target), ...planned.watchOnly].filter((k) => !m.bindings.has(k)));
  return { planned, bound: [...m.bindings.keys()].sort(byIdAsc), watched: [...watched].sort(byIdAsc) };
}

// ---------------------------------------------------------------------------------------------
// keys · seeded
// ---------------------------------------------------------------------------------------------

function cmdKeys(a, root) {
  if (!a.json || a.page.length || a.groups.length) usage();
  const pre = preflight(root);
  const base = loadBaseline(root);
  const m = model(root, pre, base.data, a.select);
  const inv = inventory(m, base.data);
  const projects = {};
  for (const k of [...inv.bound, ...inv.watched].sort(byIdAsc)) (projects[projectOfKey(k)] ??= []).push(k);
  const out = {
    projects: Object.fromEntries(Object.entries(projects).sort(([x], [y]) => byIdAsc(x, y)).map(([p, ks]) => {
      const batches = [];
      for (let i = 0; i < ks.length; i += 50) batches.push(ks.slice(i, i + 50));
      return [p, { batches }];
    })),
    ids: Object.fromEntries(inv.bound.map((k) => [k, m.bindings.get(k).id])),
    slices: m.chosen.map((s) => ({ key: s.key, project: s.project, epicField: s.epicField, receipt: s.receipt })),
    watched: inv.watched,
    baseline_sha: base.sha,
  };
  console.log(JSON.stringify(out));
}

function cmdSeeded(a, root) {
  if (a.select.length !== 1 || a.groups.length || a.page.length) usage();
  const pre = preflight(root);
  const base = loadBaseline(root).data;
  const m = model(root, pre, base, a.select);
  const s = m.chosen[0];
  const ids = new Set(Object.keys(base.keys));
  const deps = new Set(base.deps.map((d) => `${d.dependent}>${d.target}`));
  const ownBindings = [...m.bindings.values()].filter((b) => b.slice === s);
  const missing = ownBindings.some((b) => !ids.has(b.id));
  const planned = plannedDeps({ ...m, bindings: new Map(ownBindings.map((b) => [b.key, b])) }, { deps: [] }).deps;
  if (missing || planned.some((d) => !deps.has(`${d.dependent}>${d.target}`))) refuse([`run /jira triage ${s.key} first: a restage rewrites ## Edges`]);
  console.log(`seeded: ${s.key} — ${ownBindings.length} binding(s) and ${planned.length} dependency(ies) in the baseline`);
}

// ---------------------------------------------------------------------------------------------
// triage
// ---------------------------------------------------------------------------------------------

/** The `<type>:<in|out>:<other key>` signature of one link of `issue` (in = the issue is the edge's source). */
function linkSig(issue, link) {
  const e = edgeOf(issue, link);
  if (!e) return null;
  const selfSrc = e.src.key === String(issue.key);
  return `${String(link?.type?.name ?? '').toLowerCase()}:${selfSrc ? 'in' : 'out'}:${selfSrc ? e.tgt.key : e.src.key}`;
}
/** The link signature of an inbound `blocks` link (the issue is blocked by `target`). */
const BLOCKED_BY = 'blocks:in:';
const blockedBySig = (target) => `${BLOCKED_BY}${target}`;
const prereqTargets = (links) => links.filter((l) => l.startsWith(BLOCKED_BY)).map((l) => l.slice(BLOCKED_BY.length));

/** The criteria sha the Task's newest approved spec records for `key` (its `Source:` line in `## Acceptance Criteria`), or null. */
function specSha(root, task, key) {
  if (!task) return null;
  const specs = approvedSpecs(refSpecs(root, task));
  const newest = specs[specs.length - 1];
  if (!newest) return null;
  const lines = newest.md.split(/\r?\n/);
  const start = lines.findIndex((l) => /^##\s+Acceptance criteria\b/i.test(l));
  const line = new RegExp(`^(?:[-*]\\s+)?(?:\\*\\*)?Source:(?:\\*\\*)?\\s*(${JIRA_ISSUE_KEY_SOURCE}) rev .*? · criteria sha ([0-9a-f]{12})\\b`);
  for (let i = start + 1; i < lines.length && !/^##\s/.test(lines[i]); i += 1) {
    const mm = line.exec(lines[i].trim());
    if (mm && mm[1] === key) return mm[2];
  }
  return null;
}

/** One observation of a bound issue — the fields the baseline keeps. */
function observe(issue, b) {
  const st = statusOf(issue);
  const local = localStatus(st);
  const x = extract(issue, String(issue.key));
  return {
    key: b.key, live_key: String(issue.key), row: b.row, kind: b.kind, slice: b.slice?.key ?? null,
    updated: updatedOf(issue), status: local === null ? null : st.name, status_done: local === null ? null : local === 'DONE', local,
    resolution: resolutionOf(issue), parent: String(parentOf(issue)?.key ?? ''),
    criteria_sha: x.criteria.sha ?? null, criteria_error: x.criteria.error ?? null, prose_sha: x.prose.sha, prose_partial: x.prose.partial,
    links: [...new Set(linksOf(issue).map((l) => linkSig(issue, l)).filter(Boolean))].sort(byIdAsc),
  };
}
const statusText = (o) => `${o.status ?? 'unknown'}${o.resolution ? ` (${o.resolution})` : ''}`;

/** Read groups and direct answers → the answer per requested key: `{ issue } | { missing }`. */
function answers(a, required) {
  const batches = a.groups.filter((g) => g.kind === 'batch');
  const unread = [];
  const found = [];
  batches.forEach((g, n) => {
    if (!g.pages.length) usage();
    const st = readState(g.state);
    const issues = issuesOf(g.pages.map((p) => readJson(p, 'page')));
    const why = readProblem(st, issues, { label: `batch ${n + 1}`, verb: 'triaged' });
    if (why) unread.push(`incomplete read — nothing triaged (${why})`);
    found.push(...issues);
  });
  if (unread.length) refuse(unread);
  const dup = [];
  const byKey = new Map(uniqueByKey(found, dup).map((i) => [String(i.key), i]));
  if (dup.length) refuse(dup.map((d) => `incomplete read — nothing triaged (${d})`));
  const direct = new Map(a.issue.map(([k, f]) => [k, readJson(f, 'issue')]));
  const missing = new Map(a.missing);
  const out = new Map();
  const problems = [];
  for (const k of required) {
    const n = (byKey.has(k) ? 1 : 0) + (direct.has(k) ? 1 : 0) + (missing.has(k) ? 1 : 0);
    if (n === 0) problems.push(`${k} not read — read it directly (jira_get_issue)`);
    else if (n > 1) problems.push(`${k} read twice — give it one answer (a batch page, --issue or --missing)`);
    else out.set(k, missing.has(k) ? { missing: missing.get(k) } : { issue: byKey.get(k) ?? direct.get(k) });
  }
  for (const [k, i] of direct) if (out.get(k)?.issue === i && (!i || typeof i !== 'object' || !i.key)) problems.push(`--issue ${k}: the answer holds no issue`);
  if (problems.length) refuse(problems);
  return out;
}

/** Each `--slice` / `--rank` group: `{ epic, issues, problem }`; a slice read that is not complete refuses the run. */
function sliceReads(a, m, movedEpics) {
  const slices = new Map();
  const ranks = new Map();
  const problems = [];
  for (const g of a.groups.filter((x) => x.kind === 'slice' || x.kind === 'rank')) {
    const s = m.slices.find((x) => x.key === g.epic);
    if (!s) refuse([`no receipt for ${g.epic} — slices: ${m.slices.map((x) => x.key).join(', ') || 'none'}`]);
    if (g.kind === 'slice' && !g.state) {
      if (g.pages.length) usage();
      slices.set(g.epic, null);
      continue;
    }
    if (!g.pages.length) usage();
    const st = readState(g.state);
    const issues = issuesOf(g.pages.map((p) => readJson(p, 'page')));
    if (g.kind === 'rank') {
      ranks.set(g.epic, { st, issues, problem: readProblem(st, issues, { label: `rank ${g.epic}`, verb: 'ordered' }) ?? (st.overlap > 0 ? 'pages overlap' : null) });
      continue;
    }
    if (movedEpics.has(g.epic)) { slices.set(g.epic, null); continue; }
    const why = readProblem(st, issues, { label: `slice ${g.epic} children`, verb: 'triaged', pron: 'their' });
    if (why) { problems.push(`incomplete read — nothing triaged (${why})`); continue; }
    if (s.epicField === 'parent') {
      const off = issues.find((i) => { const p = parentOf(i); return !p || (String(p.id ?? '') !== s.rootId && String(p.key ?? '') !== s.key); });
      if (off) { problems.push(`incomplete read — nothing triaged (slice ${g.epic} children read holds ${off.key} under ${parentOf(off)?.key ?? '(no parent)'})`); continue; }
    }
    const dup = [];
    slices.set(g.epic, uniqueByKey(issues, dup));
    problems.push(...dup.map((d) => `incomplete read — nothing triaged (${d})`));
  }
  if (problems.length) refuse(problems);
  for (const s of m.chosen) if (!slices.has(s.key)) refuse([`children of ${s.key} not read — pass --slice ${s.key}=<state> with its pages`]);
  for (const [epic, v] of slices) if (v === null && !movedEpics.has(epic)) refuse([`children of ${epic} not read — pass --slice ${epic}=<state> with its pages`]);
  return { slices, ranks };
}

function routesOf(o, ctx) {
  const T = o.row;
  const task = ctx.m.tasks.get(T);
  const { iid, slug, target } = idParts(o.id);
  const obs = ctx.obsById.get(iid);
  const live = obs?.local ?? null;
  const prot = !!task && (rowProtected(task) || live !== 'TODO');
  switch (slug) {
    case 'criteria':
      return ctx.owners.criteria === 'client'
        ? [`/brainstorm ${T}`, 'ack: no impact', 'defer']
        : [prot ? PROTECTED : `/update-backlog — withdraw the changed criterion of ${T} and add a new id (D-n)`, 'ack: no impact', 'defer'];
    case 'parent': return [`/update-backlog move-outside ${T} or withdraw-task ${T}`, `ack: stays in our plan under ${task?.epic ?? 'its Epic'}`, 'defer'];
    case 'closed': return o.context?.cancellation ? [`/update-backlog withdraw-task ${T}`, 'ack', 'defer'] : ['ack: done (the status refresh marks it)', 'defer'];
    case 'new-prerequisite': {
      const bound = ctx.m.boundTasks.get(target);
      const first = bound?.kind === 'task'
        ? (prot ? PROTECTED : `/update-backlog Depends on edit of ${T} (add ${bound.row})`)
        : `/update-backlog outside-add — Needed by ${T}`;
      return [first, 'ack: not a dependency — <why>', 'defer'];
    }
    case 'reopened-dependency': return [prot ? PROTECTED : `/update-backlog re-sequence ${T} (Depends on edit) or outside-add — Needed by ${T}`, 'ack', 'defer'];
    case 'moved': return [`ack: moved to ${o.now} (rebinding is a follow-up)`, 'defer'];
    default: return ['ask the client (permission, key or text)', 'ack', 'defer'];
  }
}

function cmdTriage(a, root) {
  need(a, ['now', 'out']);
  needNow(a.now);
  if (a.page.length) usage();
  const pre = preflight(root, { pending: true });
  const base = loadBaseline(root);
  if (a['baseline-sha'] && a['baseline-sha'] !== base.sha) refuse(['baseline changed since keys — run /jira triage again']);
  const B = base.data;
  const select = [...new Set(a.groups.filter((g) => g.kind === 'slice').map((g) => g.epic))];
  const m = model(root, pre, B, select);
  // adoption.md rows without a slice receipt need no children read; a receipt does.
  if (!select.length && m.slices.length) usage('triage needs a --slice group per covered slice');
  const inProgress = (row) => { const t = m.tasks.get(row); return !!t && (t.status === 'WIP' || !!t.ref); };
  const outAbs = reportPath(root, a.out);
  const types = new Map(a.types.map(([p, f]) => [p, typeIndex(readJson(f, 'types'))]));
  for (const s of m.chosen) if (!types.has(s.project)) usage(`--types ${s.project}=<file> is required`);
  const inv = inventory(m, B);
  const ans = answers(a, [...inv.bound, ...inv.watched]);
  const owners = pre.adoption.owners;
  const author = pre.adoption.orderAuthor ?? '(no Order author)';

  // Identity first: which bindings are classified, which epics moved.
  const raised = [];
  const notes = [];
  const firstRead = [];
  const obsById = new Map();
  const observedIds = new Set();
  const movedEpics = new Map();
  const live = new Map();
  for (const k of inv.bound) {
    const b = m.bindings.get(k);
    const x = ans.get(k);
    const push = (id, signal, was, now, extra = {}) => raised.push({ id: `${id}:${signal}`, signal: LABEL[signal], key: k, row: b.row, was, now, context: {}, in_progress: false, ...extra });
    if (x.missing !== undefined) {
      if (b.id) { observedIds.add(b.id); push(b.id, 'unreadable', k, x.missing); } else notes.push(`${k} unreadable — first read not possible (${x.missing})`);
      continue;
    }
    const liveId = idOf(x.issue);
    const id = b.id ?? liveId;
    observedIds.add(id);
    if (b.id && liveId !== b.id) { push(b.id, 'identity', b.id, liveId); continue; }
    if (!liveId) { notes.push(`${k} answered without an id — not classified`); continue; }
    const o = observe(x.issue, b);
    o.id = id;
    obsById.set(id, o);
    live.set(k, x.issue);
    if (o.live_key !== k) {
      push(id, 'moved', k, o.live_key);
      if (b.kind === 'epic') movedEpics.set(b.slice.key, o.live_key);
    }
    if (!B.keys[id]) firstRead.push(`${k} (${id}, ${b.row})${b.id ? '' : ' — id from this read'}`);
  }
  // Watched targets: status_done by key, or why it is not observed.
  const targetDone = new Map();
  const targetId = new Map();
  for (const k of [...inv.bound, ...inv.watched]) {
    const x = ans.get(k);
    if (x.missing !== undefined) { if (!m.bindings.has(k)) notes.push(`${k} unreadable — dependency not observed`); continue; }
    const st = localStatus(statusOf(x.issue));
    targetId.set(k, idOf(x.issue));
    if (st === null) notes.push(`${k} status unavailable`);
    else targetDone.set(k, st === 'DONE');
  }
  const reads = sliceReads(a, m, movedEpics);

  // Signals per classified Task binding.
  const refresh = [];
  const deps = [];
  const baseDeps = new Map(B.deps.map((d) => [`${d.dependent}>${d.target}`, d]));
  const unobservedTargets = new Set();
  const idByKey = new Map([...obsById.values()].map((o) => [o.key, o.id]));
  for (const d of inv.planned.deps) {
    const dependentId = idByKey.get(d.dependent);
    if (!dependentId) continue;
    const bd = baseDeps.get(`${d.dependent}>${d.target}`);
    const want = bd?.target_id ?? m.bindings.get(d.target)?.id ?? null;
    const gotId = targetId.get(d.target);
    if (gotId === undefined || !targetDone.has(d.target)) { unobservedTargets.add(`${dependentId}:${d.target}`); continue; }
    if (want && gotId !== want) { notes.push(`${d.target} identity mismatch — dependency not observed`); unobservedTargets.add(`${dependentId}:${d.target}`); continue; }
    const done = targetDone.get(d.target);
    deps.push({ dependent: d.dependent, dependent_id: dependentId, target: d.target, target_id: gotId, relation: bd?.relation ?? d.relation, source: bd?.source ?? d.source, status_done: done });
    const reopened = bd ? bd.status_done === true && !done : d.firstDone === true && !done;
    const o = obsById.get(dependentId);
    if (reopened) {
      raised.push({ id: `${dependentId}:reopened-dependency:${d.target}`, signal: LABEL['reopened-dependency'], key: d.dependent, row: o.row, was: 'Done', now: ans.get(d.target).issue ? statusOf(ans.get(d.target).issue).name : 'not Done', context: {}, in_progress: inProgress(o.row) });
    } else if (bd && bd.status_done !== done) refresh.push(`dep ${d.dependent} → ${d.target} ${bd.status_done ? 'Done' : 'not Done'} → ${done ? 'Done' : 'not Done'}`);
  }
  const depKeysOf = (k) => new Set(inv.planned.deps.filter((d) => d.dependent === k).map((d) => d.target));
  for (const o of obsById.values()) {
    const prev = B.keys[o.id];
    const task = m.tasks.get(o.row);
    const wip = inProgress(o.row);
    const s = m.bindings.get(o.key).slice;
    if (prev && prev.prose_sha !== o.prose_sha) refresh.push(`${o.key} prose ${prev.prose_sha} → ${o.prose_sha}${o.prose_partial ? ' (partial)' : ''}`);
    if (o.kind === 'epic') continue;
    const push = (signal, was, now, extra = {}) => raised.push({
      id: `${o.id}:${signal}${extra.target ? `:${extra.target}` : ''}`, signal: LABEL[signal], key: o.key, row: o.row, was, now,
      context: extra.context ?? {}, in_progress: wip, base: extra.base,
    });
    // criteria
    if (o.criteria_error) {
      if (owners.criteria === 'client') push('criteria-unreadable', prev?.criteria_sha ?? NONE, `unreadable — ${o.criteria_error.replace(/^jira-criteria: /, '')}`);
    } else {
      const spec = specSha(root, task, o.key);
      const vsBase = !!prev && prev.criteria_sha !== o.criteria_sha;
      if (vsBase || (spec && spec !== o.criteria_sha)) {
        push('criteria', (vsBase ? prev.criteria_sha : spec) ?? NONE, o.criteria_sha, { context: { spec_sha: spec ?? null }, base: { criteria_sha: prev ? prev.criteria_sha : spec } });
      }
    }
    // parent
    if (s && !movedEpics.has(s.key)) {
      const kids = reads.slices.get(s.key);
      const p = parentOf(live.get(o.key));
      const ok = s.epicField === 'epic-link'
        ? kids.some((i) => idOf(i) === o.id)
        : !!p && (String(p.id ?? '') === s.rootId || String(p.key ?? '') === s.key);
      if (s.epicField === 'epic-link') o.parent = ok ? s.key : '';
      if (!ok) push('parent', s.key, o.parent || '(none)');
    }
    // closed / status
    let closed = false;
    if (o.status_done !== null) {
      const cancel = isCancellation(o.resolution);
      if (prev && prev.status_done !== null && prev.status_done !== undefined) {
        closed = (o.status_done && !prev.status_done) || (cancel && o.resolution !== prev.resolution);
        if (closed) push('closed', statusText(prev), statusText(o), { context: { cancellation: cancel }, base: { status: prev.status, status_done: prev.status_done, resolution: prev.resolution } });
        else if (o.status !== prev.status || o.status_done !== prev.status_done) refresh.push(`${o.key} status ${prev.status} → ${o.status}${prev.status_done && !o.status_done ? ' (reviewed Done flag reset)' : ''}`);
      } else {
        // First status seen (no entry, or one recorded while the status was unavailable).
        closed = o.status_done && (cancel || task?.status !== 'DONE');
        if (closed) push('closed', `local ${task?.status ?? NONE}`, statusText(o), { context: { cancellation: cancel }, base: { status: null, status_done: false, resolution: '' } });
      }
    } else notes.push(`${o.key} status unavailable`);
    // new prerequisite
    const known = prev ? new Set([...prev.links, ...B.deps.filter((d) => d.dependent === o.key).map((d) => blockedBySig(d.target))]) : null;
    const receiptEdges = new Set(m.slices.flatMap((x) => x.stage.edges).filter((e) => e.src === o.key && isBlockedBy(e.phrase)).map((e) => e.tgt));
    const local = depKeysOf(o.key);
    const raisedLinks = new Set();
    for (const t of prereqTargets(o.links)) {
      const isNew = prev ? !known.has(blockedBySig(t)) : !receiptEdges.has(t) && !local.has(t);
      if (isNew) { push('new-prerequisite', NONE, t, { target: t, base: { link: blockedBySig(t) } }); raisedLinks.add(blockedBySig(t)); }
    }
    if (prev) {
      const add = o.links.filter((l) => !prev.links.includes(l) && !raisedLinks.has(l));
      const gone = prev.links.filter((l) => !o.links.includes(l));
      if (add.length || gone.length) refresh.push(`${o.key} links ${[...add.map((l) => `+${l}`), ...gone.map((l) => `−${l}`)].join(' ')}`);
    }
  }

  // Occurrences: suppress acknowledged values, carry open ones, number new ones.
  const ledger = B.decisions;
  const lastOf = (id) => { const l = ledger.filter((d) => d.id === id); return l[l.length - 1] ?? null; };
  const open = new Map(ledger.filter((d) => !d.closed_at).map((d) => [d.id, d]));
  const suppressed = [];
  const occurrences = [];
  const seen = new Set();
  for (const r of raised) {
    if (seen.has(r.id)) continue;
    seen.add(r.id);
    const o = open.get(r.id);
    const last = lastOf(r.id);
    if (!o && last && last.closed_at && !last.superseded && last.accepted === r.now && same(last.context ?? {}, r.context)) { suppressed.push(r.id); continue; }
    const history = o ? [...(o.history ?? [o.now])] : [];
    if (history[history.length - 1] !== r.now) history.push(r.now);
    occurrences.push({
      id: r.id, occurrence: o ? o.occurrence : (last?.occurrence ?? 0) + 1, key: r.key, row: r.row, signal: r.signal,
      was: o ? o.was : r.was, now: r.now, context: r.context, in_progress: r.in_progress, raised_at: o ? o.raised_at : a.now,
      history, observed: true, reverted: false, base: o ? o.base ?? null : r.base ?? null,
    });
  }
  // Whether this read evaluated the signal at all: an unknown status, unreadable criteria or a moved
  // slice Epic leave an open occurrence as it was, never "as reviewed".
  const evaluated = (iid, slug, target) => {
    const ob = obsById.get(iid);
    if (!ob) return false;
    if (slug === 'reopened-dependency') return !unobservedTargets.has(`${iid}:${target}`);
    if (slug === 'closed') return ob.status_done !== null;
    if (slug === 'criteria') return !ob.criteria_error;
    if (slug === 'parent') return !(ob.slice && movedEpics.has(ob.slice));
    return true;
  };
  for (const o of open.values()) {
    const { iid, slug, target } = idParts(o.id);
    if (seen.has(o.id) || !observedIds.has(iid)) continue;
    const classified = evaluated(iid, slug, target);
    occurrences.push({
      id: o.id, occurrence: o.occurrence, key: o.key, row: o.row, signal: o.signal, was: o.was, now: o.now, context: o.context ?? {},
      in_progress: o.in_progress, raised_at: o.raised_at, history: o.history ?? [o.now], observed: false,
      reverted: classified ? true : !!o.reverted, base: o.base ?? null, ...(classified && TARGETED.has(slug) ? { gone: true } : {}),
    });
  }
  occurrences.sort((x, y) => (x.raised_at < y.raised_at ? -1 : x.raised_at > y.raised_at ? 1 : byIdAsc(x.id, y.id)));
  const ctx = { m, owners, obsById };
  for (const o of occurrences) o.routes = routesOf(o, ctx);

  const payload = {
    v: 1, read_at: a.now, baseline_sha: base.sha, slices: m.chosen.map((s) => s.key),
    observed: [...observedIds].sort(byIdAsc),
    keys: Object.fromEntries([...obsById].sort(([x], [y]) => byIdAsc(x, y)).map(([id, o]) => [id, o])),
    deps: deps.sort((x, y) => byIdAsc(x.dependent, y.dependent) || byIdAsc(x.target, y.target)),
    occurrences, suppressed: suppressed.sort(byIdAsc),
  };
  const text = renderReport({
    a, pre, author, base, m, payload, refresh, notes: [...new Set(notes)], firstRead,
    intake: intakeOf(m, pre, reads, types, movedEpics, author, a.now), order: orderOf(m, reads, a, movedEpics),
  });
  const written = publish(outAbs, text);
  console.log(JSON.stringify({ report: written, decisions: occurrences.map((o) => o.id) }));
}

/** The report destination: inside the repo only under `.agents/jira/triage/`; anywhere outside it. */
function reportPath(root, out) {
  const abs = path.resolve(out);
  let head = abs;
  while (!fs.existsSync(head) && path.dirname(head) !== head) head = path.dirname(head);
  let realRoot = root;
  let realHead = head;
  try { realRoot = fs.realpathSync.native(root); realHead = fs.realpathSync.native(head); } catch { /* lexical */ }
  if (!within(root, abs) && !within(realRoot, realHead)) return abs;
  const rel = relPosix(root, abs);
  if (!rel.startsWith(`${TRIAGE_DIR}/`) || contained(root, rel)) refuse([`report path outside ${TRIAGE_DIR}/ — ${rel}`]);
  return abs;
}

/** Write `text` at `out` without replacing anything: `-2`, `-3`, … when the path exists. */
function publish(out, text) {
  fs.mkdirSync(path.dirname(out), { recursive: true });
  const ext = path.extname(out);
  const stem = out.slice(0, out.length - ext.length);
  const tmp = `${out}.tmp.${process.pid}`;
  fs.writeFileSync(tmp, text);
  try {
    for (let n = 1; ; n += 1) {
      const dest = n === 1 ? out : `${stem}-${n}${ext}`;
      try { fs.linkSync(tmp, dest); return dest; } catch (err) { if (err.code !== 'EEXIST') throw err; }
    }
  } finally { fs.rmSync(tmp, { force: true }); }
}

/** The intake queue (spec §4): `{ rows, lines }` — rows per new or staged child, lines per unavailable slice. */
function intakeOf(m, pre, reads, types, movedEpics, author, now) {
  const plan = planKeys(pre.parsed, pre.adoption);
  const boundIds = new Set(m.slices.flatMap((s) => s.stage.published.map((p) => p.id)));
  const rows = [];
  const lines = [];
  for (const s of m.chosen) {
    if (movedEpics.has(s.key)) { lines.push(`- ${s.key}: unavailable — Epic moved to ${movedEpics.get(s.key)}`); continue; }
    const staged = new Map(s.stage.rows.map((r) => [r.Id, r]));
    const published = new Set(s.stage.published.map((p) => p.id));
    for (const i of reads.slices.get(s.key) ?? []) {
      const key = String(i.key);
      const id = idOf(i);
      if (plan.has(key) || boundIds.has(id)) continue;
      const r = staged.get(id);
      let queue;
      let next;
      const rule = ruleOf(i, types.get(s.project));
      if (r) {
        if (r.Disposition === NONE) { queue = 'staged — awaiting disposition'; next = `decide it in ${s.receipt}`; } else if (r.Disposition === 'adopt' && r.Task === NONE && !published.has(id)) { queue = `staged — adopt, publish with /update-backlog ${s.receipt}`; next = `/update-backlog ${s.receipt}`; } else continue;
      } else if (rule !== NONE) { queue = `ad-hoc — ${rule}`; next = NONE; } else { queue = `pending — ${author}`; next = `/jira adopt ${s.key}`; }
      const created = String(i.created ?? i.fields?.created ?? '');
      const age = Number.isNaN(timeOf(created)) ? NONE : String(daysBetween(created, now));
      rows.push([key, id, typeName(i) || NONE, statusOf(i)?.name || NONE, created || NONE, age, s.key, rule, queue, next]);
    }
  }
  rows.sort((x, y) => byIdAsc(x[0], y[0]));
  return { rows, lines };
}

/** The order view (spec §4): per slice, the board order beside the local order — evidence, never a decision. */
function orderOf(m, reads, a, movedEpics) {
  const unavailable = new Map(a.rankUnavailable);
  const out = [];
  const scopeRank = (t) => (t?.scope === 'CORE' ? 0 : 1);
  for (const s of m.chosen) {
    out.push(`### ${s.key}`);
    if (movedEpics.has(s.key)) { out.push(`board order unavailable — Epic moved to ${movedEpics.get(s.key)}`); continue; }
    const own = s.stage.published.filter((p) => TASK_ROW.test(p.row) && m.tasks.has(p.row));
    const tableOrder = new Map([...m.tasks.keys()].map((id, n) => [id, n]));
    const local = [...own].sort((x, y) => scopeRank(m.tasks.get(x.row)) - scopeRank(m.tasks.get(y.row)) || tableOrder.get(x.row) - tableOrder.get(y.row));
    out.push(`Local: ${local.map((p) => `${p.key} (${p.row})`).join(', ') || 'none'}`);
    if (unavailable.has(s.key)) { out.push(`board order unavailable — ${unavailable.get(s.key)}`); continue; }
    const rank = reads.ranks.get(s.key);
    if (!rank) { out.push('board order not read'); continue; }
    const kids = reads.slices.get(s.key) ?? [];
    const rankKeys = [...new Set(rank.issues.map((i) => String(i.key)))];
    if (rank.problem || !sameSet(rankKeys, kids.map((i) => String(i.key)))) { out.push('board order unverified — the rank read did not match the children read'); continue; }
    const ids = new Set(own.map((p) => p.id));
    const board = [];
    for (const i of rank.issues) { const k = String(i.key); if (ids.has(idOf(i)) && !board.includes(k)) board.push(k); }
    out.push(`Board: ${board.join(', ') || 'none'}`);
    const localKeys = local.map((p) => p.key);
    const at = localKeys.findIndex((k, n) => board[n] !== k);
    out.push(at === -1 && board.length === localKeys.length ? 'same' : `differs — first at position ${(at === -1 ? localKeys.length : at) + 1}`);
  }
  return out;
}

const table = (head, rows) => [renderRow(head), separator(head), ...rows.map(renderRow)];

function renderReport(r) {
  const { a, author, base, payload } = r;
  const nowCell = (o) => (o.observed ? o.now : o.gone ? 'no longer observed' : o.reverted ? 'as reviewed' : o.now);
  const L = [
    `# Jira triage — ${a.now}`,
    '',
    `Read at: ${a.now}`,
    `Plan owner: ${r.pre.owner}`,
    `Owner of decisions: ${author}`,
    `Order: local — board rank is evidence for ${author}, never adopted (adoption.md)`,
    `Baseline: ${base.sha}`,
    `Slices: ${payload.slices.join(', ') || 'none'}`,
    '',
    '## Intake',
    ...(r.intake.rows.length ? table(['Key', 'Id', 'Type', 'Status', 'Created', 'Age (days)', 'Slice', 'Rule', 'Queue', 'Next'], r.intake.rows) : r.intake.lines.length ? [] : ['none']),
    ...r.intake.lines,
    '',
    '## Decisions',
    ...(payload.occurrences.length
      ? table(['Id', 'Key', 'Task', 'Signal', 'Was', 'Now', 'In progress', 'Raised (age)', 'Routes'], payload.occurrences.map((o) => [
        o.id, o.key, o.row, `${o.signal} · occurrence ${o.occurrence}`, o.was, nowCell(o), o.in_progress ? 'yes' : 'no',
        `${o.raised_at} (${daysBetween(o.raised_at, a.now)}d)`, o.routes.join(' · '),
      ]))
      : ['none']),
    '',
    '## Refresh',
    ...(r.refresh.length ? r.refresh.map((x) => `- ${x}`) : ['none']),
    '',
    '## Order',
    ...(r.order.length ? r.order : ['none']),
    '',
    '## First read',
    ...(r.firstRead.length ? r.firstRead.map((x) => `- ${x}`) : ['none']),
    '',
    '## Not observed',
    ...(r.notes.length ? r.notes.map((x) => `- ${x}`) : ['none']),
    '',
    FENCE_OPEN,
    JSON.stringify(canon(payload), null, 2),
    '```',
    '',
  ];
  return L.join('\n');
}

// ---------------------------------------------------------------------------------------------
// accept
// ---------------------------------------------------------------------------------------------

/** The report's payload and its sha; an unreadable or malformed payload is a usage error. */
function readPayload(file) {
  const text = readText(file, 'report');
  const mm = new RegExp(`${FENCE_OPEN}\\n([\\s\\S]*?)\\n\`\`\``).exec(text);
  if (!mm) usage(`unreadable report payload — ${file} has no ${FENCE_OPEN} block`);
  let p;
  try { p = JSON.parse(mm[1]); } catch { return usage(`unreadable report payload — ${file}`); }
  const str = (v) => typeof v === 'string';
  const okShape = p && p.v === 1 && str(p.read_at) && str(p.baseline_sha) && p.keys && typeof p.keys === 'object' && !Array.isArray(p.keys)
    && Array.isArray(p.deps) && Array.isArray(p.occurrences) && Array.isArray(p.observed) && Array.isArray(p.suppressed)
    && p.observed.every(str) && p.suppressed.every(str) && p.occurrences.every((o) => o && str(o.id) && str(o.key) && str(o.signal) && Number.isInteger(o.occurrence))
    && Object.entries(p.keys).every(([id, o]) => o && o.id === id && str(o.key)) && p.deps.every((d) => d && str(d.dependent) && str(d.target) && str(d.dependent_id));
  if (!okShape) usage(`unreadable report payload — ${file}`);
  return { payload: p, sha: sha256(mm[1]) };
}

/** Run `mutate(data)` on the baseline and write it — owner re-check, lock, compare-and-swap (spec §2). */
function writeBaseline(root, before, mutate) {
  const busy = pendingUpdate(root);
  if (busy) refuse([`an install is in flight — finish /update-backlog first (${busy})`]);
  const why = refuseUnlessLocal(root, 'jira-triage accept');
  if (why) refuse([why]);
  const outside = contained(root, BASELINE_REL) ?? contained(root, LOCK_REL);
  if (outside) refuse([outside]);
  const lock = path.join(root, LOCK_REL);
  let fd;
  try { fd = fs.openSync(lock, 'wx'); } catch (err) {
    if (err.code === 'EEXIST') refuse([`another accept is running — retry when it ends (or remove ${LOCK_REL} once none runs)`]);
    throw err;
  }
  try {
    const now = loadBaseline(root);
    if (now.sha !== before.sha) refuse(['baseline changed since this read — run /jira triage again']);
    const data = structuredClone(now.data);
    mutate(data);
    writeAtomic(path.join(root, BASELINE_REL), pretty(data));
  } finally {
    fs.closeSync(fd);
    fs.rmSync(lock, { force: true });
  }
}

const reportRel = (root, file) => { const abs = path.resolve(file); return within(root, abs) ? relPosix(root, abs) : abs; };
const FIELDS = ['key', 'row', 'updated', 'status', 'status_done', 'resolution', 'parent', 'criteria_sha', 'prose_sha', 'links'];

function applyRecord(data, p, rel, sha) {
  const openById = new Map(data.decisions.filter((d) => !d.closed_at).map((d) => [d.id, d]));
  // Occurrences first: the open ones decide which fields stay at their reviewed value.
  for (const o of p.occurrences) {
    const cur = openById.get(o.id);
    const fields = { now: o.now, history: o.history, reverted: o.reverted, last_read_at: p.read_at, last_report: rel, last_report_sha: sha };
    if (cur) Object.assign(cur, fields);
    else {
      const fresh = {
        id: o.id, occurrence: o.occurrence, key: o.key, row: o.row, signal: o.signal, was: o.was, context: o.context, in_progress: o.in_progress,
        raised_at: o.raised_at, base: o.base, ...fields, closed_at: null, by: null, ref: null, accepted: null,
      };
      data.decisions.push(fresh);
      openById.set(o.id, fresh);
    }
  }
  const openOf = (iid) => [...openById.values()].filter((d) => idParts(d.id).iid === iid);
  for (const [id, o] of Object.entries(p.keys)) {
    const prev = data.keys[id];
    const next = Object.fromEntries(FIELDS.map((f) => [f, o[f]]));
    next.key = prev ? prev.key : o.key;
    if (o.status_done === null && prev) { next.status = prev.status; next.status_done = prev.status_done; next.resolution = prev.resolution; }
    // Unreadable criteria observe nothing: the reviewed sha stays.
    if (o.criteria_error && prev) next.criteria_sha = prev.criteria_sha;
    for (const d of openOf(id)) {
      const { slug } = idParts(d.id);
      if (slug === 'criteria') next.criteria_sha = prev ? prev.criteria_sha : d.base?.criteria_sha ?? null;
      else if (slug === 'closed') Object.assign(next, prev ? { status: prev.status, status_done: prev.status_done, resolution: prev.resolution } : d.base ?? {});
      else if (slug === 'parent' && prev) next.parent = prev.parent;
      else if (slug === 'new-prerequisite') next.links = next.links.filter((l) => l !== d.base?.link);
    }
    if (prev && FIELDS.every((f) => same(prev[f], next[f]))) continue;
    data.keys[id] = { ...next, reviewed_at: p.read_at, ref: prev ? `refresh ${rel}` : 'first read' };
  }
  const openDep = new Set([...openById.values()].map((d) => idParts(d.id)).filter((x) => x.slug === 'reopened-dependency').map((x) => `${x.iid}:${x.target}`));
  for (const d of p.deps) {
    if (openDep.has(`${d.dependent_id}:${d.target}`)) {
      // An open reopened dependency keeps its reviewed Done; raised on a first read, that Done is written now.
      if (!data.deps.some((x) => x.dependent === d.dependent && x.target === d.target)) upsertDep(data, { ...d, status_done: true }, p.read_at);
      continue;
    }
    upsertDep(data, d, p.read_at);
  }
  // A closed signal whose observation is gone (recovered) no longer suppresses its next occurrence —
  // only when this read observed that signal's field.
  const raised = new Set([...p.occurrences.map((o) => o.id), ...p.suppressed]);
  const observedSignal = (id) => {
    const { iid, slug, target } = idParts(id);
    const o = p.keys[iid];
    if (!o) return false;
    if (slug === 'criteria') return !o.criteria_error;
    if (slug === 'closed') return o.status_done !== null;
    if (slug === 'reopened-dependency') return p.deps.some((d) => d.dependent_id === iid && d.target === target);
    return true;
  };
  const lastById = new Map();
  for (const d of data.decisions) lastById.set(d.id, d);
  for (const d of lastById.values()) {
    if (d.closed_at && !d.superseded && !raised.has(d.id) && observedSignal(d.id)) d.superseded = true;
  }
}

function upsertDep(data, d, at) {
  const entry = { dependent: d.dependent, target: d.target, target_id: d.target_id, relation: d.relation, status_done: d.status_done, source: d.source };
  const i = data.deps.findIndex((x) => x.dependent === d.dependent && x.target === d.target);
  if (i === -1) data.deps.push({ ...entry, reviewed_at: at });
  else if (!['target_id', 'relation', 'status_done', 'source'].every((f) => same(data.deps[i][f], entry[f]))) data.deps[i] = { ...entry, reviewed_at: at };
  data.deps.sort((x, y) => byIdAsc(x.dependent, y.dependent) || byIdAsc(x.target, y.target));
}

function applyDecision(data, p, o, a) {
  const { iid, slug, target } = idParts(o.id);
  const occ = data.decisions.find((d) => d.id === o.id && !d.closed_at);
  Object.assign(occ, { closed_at: a.now, by: a.by, ref: a.ref, accepted: o.reverted ? 'as reviewed' : o.now, context: o.context });
  const obs = p.keys[iid];
  const entry = data.keys[iid];
  if (!obs || !entry) return;
  // A field this read did not observe (unreadable criteria, unknown status) keeps its reviewed value.
  if (slug === 'criteria' && !obs.criteria_error) entry.criteria_sha = obs.criteria_sha;
  else if (slug === 'closed' && obs.status_done !== null) Object.assign(entry, { status: obs.status, status_done: obs.status_done, resolution: obs.resolution });
  else if (slug === 'parent') entry.parent = obs.parent;
  else if (slug === 'new-prerequisite' && obs.links.includes(blockedBySig(target)) && !entry.links.includes(blockedBySig(target))) entry.links = [...entry.links, blockedBySig(target)].sort(byIdAsc);
  else if (slug === 'reopened-dependency') { const d = p.deps.find((x) => x.dependent_id === iid && x.target === target); if (d) upsertDep(data, d, a.now); }
  // `moved` keeps the bound key: the binding (adoption.md, receipt) still names it until rebinding.
  else return;
  Object.assign(entry, { reviewed_at: a.now, ref: a.ref });
}

function cmdAccept(a, root) {
  need(a, ['report']);
  if (a.record === (a.decision !== undefined)) usage();
  const { payload, sha } = readPayload(a.report);
  const rel = reportRel(root, a.report);
  const { owner } = planOwner(root);
  if (!backlogIsPlan(owner)) refuse([`refused: plan owner ${owner} — no baseline write (jira-triage accept)`]);
  const before = loadBaseline(root);
  if (a.record) {
    if (payload.baseline_sha !== before.sha) refuse(['baseline changed since this read — run /jira triage again']);
    writeBaseline(root, before, (data) => applyRecord(data, payload, rel, sha));
    console.log(`record: ${Object.keys(payload.keys).length} key(s) observed · ${payload.occurrences.length} open decision(s) · ${payload.deps.length} dependency(ies)`);
    return;
  }
  need(a, ['by', 'ref', 'now']);
  needNow(a.now);
  if (fs.existsSync(path.join(root, '.agents', 'team', 'session.json'))) refuse(['a team role session never closes decisions — print the closing command for the Order author']);
  const pre = preflight(root);
  const author = pre.adoption.orderAuthor;
  if (!author || a.by !== author) refuse([`only ${author ?? 'the Order author'} closes decisions (adoption.md **Order author:**)`]);
  const occ = before.data.decisions.find((d) => d.id === a.decision && !d.closed_at);
  if (!occ) refuse([`no open decision ${a.decision}`]);
  if (occ.last_report !== rel) refuse([`a newer triage read ${occ.key} — accept from ${occ.last_report}`]);
  if (occ.last_report_sha !== sha) refuse(['report changed since it was recorded — run /jira triage again']);
  const o = payload.occurrences.find((x) => x.id === a.decision);
  if (!o) refuse([`no open decision ${a.decision} in ${rel}`]);
  writeBaseline(root, before, (data) => applyDecision(data, payload, o, a));
  console.log(`closed ${a.decision} (occurrence ${occ.occurrence}) — ${a.ref}`);
}

// ---------------------------------------------------------------------------------------------
// stats
// ---------------------------------------------------------------------------------------------

function cmdStats(a, root) {
  need(a, ['now']);
  needNow(a.now);
  const { owner } = planOwner(root);
  if (!backlogIsPlan(owner)) refuse([`plan owner ${owner} — nothing adopted to triage`]);
  const ledger = loadBaseline(root).data.decisions;
  const closed = ledger.filter((d) => d.closed_at).map((d) => (timeOf(d.closed_at) - timeOf(d.raised_at)) / 3600000).sort((x, y) => x - y);
  const open = ledger.filter((d) => !d.closed_at);
  const h = (x) => `${Math.round(x * 10) / 10}h`;
  const oldest = open.length ? ` (oldest ${Math.max(...open.map((d) => daysBetween(d.raised_at, a.now)))}d)` : '';
  if (!closed.length) { console.log(`reconciliation: closed 0 · open ${open.length}${oldest}`); return; }
  const mid = closed.length / 2;
  const median = closed.length % 2 ? closed[Math.floor(mid)] : (closed[mid - 1] + closed[mid]) / 2;
  console.log(`reconciliation: closed ${closed.length} · median ${h(median)} · max ${h(closed[closed.length - 1])} · open ${open.length}${oldest}`);
}

// ---------------------------------------------------------------------------------------------
// compare · hold (/jira send)
// ---------------------------------------------------------------------------------------------

/** One frontmatter value: a double-quoted string (`\"` escapes, `#` literal inside), a flat list, or a bare token. */
function fmValue(raw) {
  const rest = (s) => { const t = s.trim(); return t === '' || t.startsWith('#'); };
  if (raw.startsWith('"')) {
    let out = '';
    for (let i = 1; i < raw.length; i += 1) {
      const c = raw[i];
      if (c === '\\') { const n = raw[i + 1]; if (n === undefined) return undefined; out += n; i += 1; continue; }
      if (c === '"') return rest(raw.slice(i + 1)) ? out : undefined;
      out += c;
    }
    return undefined;
  }
  if (raw.startsWith('[')) {
    const close = raw.indexOf(']');
    if (close === -1 || !rest(raw.slice(close + 1))) return undefined;
    const body = raw.slice(1, close).trim();
    if (!body) return [];
    const items = body.split(',').map((x) => x.trim()).map((x) => (x.startsWith('"') ? fmValue(x) : x));
    return items.some((x) => x === undefined || x === '') ? undefined : items;
  }
  const hash = raw.search(/\s#/);
  return (hash >= 0 ? raw.slice(0, hash) : raw).trim();
}

/** The draft's control fields (spec §6), validated: `{ fm, lines, at, end }`; refused naming the draft. */
function readDraft(file) {
  const text = readText(file, 'draft');
  const lines = text.split('\n');
  const end = lines.findIndex((l, i) => i > 0 && l.trim() === '---');
  if ((lines[0] ?? '').trim() !== '---' || end === -1) refuse([`${file}: no frontmatter`]);
  const fm = {};
  const at = {};
  for (let i = 1; i < end; i += 1) {
    const mm = /^([A-Za-z_][\w-]*):(.*)$/.exec(lines[i]);
    if (!mm || !CONTROL.includes(mm[1])) continue;
    if (mm[1] in fm) refuse([`${file}: ${mm[1]} appears twice`]);
    const v = fmValue(mm[2].trim());
    if (v === undefined) refuse([`${file}: ${mm[1]} is not a readable value`]);
    fm[mm[1]] = v;
    at[mm[1]] = i;
  }
  fm.held_by ??= '';
  fm.duplicate_waivers ??= [];
  fm.jira_key ??= '';
  fm.parent_epic_key ??= '';
  if (typeof fm.held_by !== 'string' || (fm.held_by && !ISSUE_KEY.test(fm.held_by))) refuse([`${file}: held_by must be one Jira key or ""`]);
  if (!Array.isArray(fm.duplicate_waivers) || !fm.duplicate_waivers.every((k) => ISSUE_KEY.test(k))) refuse([`${file}: duplicate_waivers must be a list of Jira keys`]);
  for (const f of ['backlog_row', 'summary', 'jira_key', 'parent_epic_key']) if (fm[f] !== undefined && typeof fm[f] !== 'string') refuse([`${file}: ${f} must be one value`]);
  if (!fm.backlog_row) refuse([`${file}: no backlog_row`]);
  return { fm, lines, at, end, text };
}

const normal = (s) => String(s ?? '').normalize('NFKD').replace(/[̀-ͯ]/g, '').toLowerCase().replace(/[^a-z0-9]+/g, ' ').trim();
const tokens = (n) => new Set(n.split(' ').filter((t) => t.length >= 3 && !STOP.has(t)));
/** The deterministic duplicate rule (spec §6): equal normalised summaries, or ≥ 2 shared tokens and overlap ≥ 0.75. */
export function matches(a, b) {
  const x = normal(a);
  const y = normal(b);
  if (!x || !y) return false;
  if (x === y) return true;
  const A = tokens(x);
  const B = tokens(y);
  const shared = [...A].filter((t) => B.has(t)).length;
  return shared >= 2 && shared / Math.min(A.size, B.size) >= 0.75;
}

function cmdCompare(a, root) {
  need(a, ['state']);
  if (!a.drafts.length || !a.page.length || a.groups.length) usage();
  const recovered = new Map(a.recovered);
  const drafts = a.drafts.map((f) => ({ file: f, ...readDraft(f) }));
  for (const d of drafts) if (d.fm.jira_key) refuse([`${d.file}: already sent (jira_key ${d.fm.jira_key})`]);
  const epics = new Set(drafts.map((d) => d.fm.parent_epic_key || a['epic-key'] || ''));
  if (epics.size !== 1 || epics.has('')) usage('compare takes the drafts of one Epic group (parent_epic_key, or --epic-key for an Epic resolved at send)');
  const epic = [...epics][0];
  const { md, epicFiles } = readBacklogFiles(path.join(root, '.agents', 'backlog.md'));
  const parsed = md ? parseBacklog(md, { epicFiles }) : { epics: [], tasks: [] };
  const plan = new Set(planKeys(parsed, readAdoption(root, parsed)).keys());
  for (const k of recovered.values()) plan.add(k);
  const rcs = receipts(root);
  const bound = new Set(rcs.flatMap((rc) => rc.stage.published.map((p) => p.key)));
  const staged = new Set(rcs.flatMap((rc) => rc.stage.rows.map((r) => r.Key)));
  const st = readState(a.state);
  const issues = issuesOf(a.page.map((p) => readJson(p, 'page')));
  const dup = [];
  const kids = uniqueByKey(issues, dup);
  const unresolved = !!readProblem(st, issues, { label: 'children', verb: 'compared', pron: 'their' }) || dup.length > 0
    || kids.some((i) => (parentOf(i) && String(parentOf(i).key ?? '') !== epic) || !summaryOf(i).trim());
  const candidates = kids.filter((i) => !plan.has(String(i.key)) && !bound.has(String(i.key))).sort((x, y) => byIdAsc(String(x.key), String(y.key)));
  const matched = new Set();
  const out = [];
  for (const d of drafts) {
    const r = d.fm.backlog_row;
    if (recovered.has(r)) continue;
    const waived = new Set(d.fm.duplicate_waivers);
    if (d.fm.held_by && !waived.has(d.fm.held_by)) { out.push(`hold ${r} ${d.fm.held_by} — held_by`); matched.add(d.fm.held_by); continue; }
    if (unresolved) { out.push(`unresolved ${r}`); continue; }
    const hit = candidates.find((i) => !waived.has(String(i.key)) && matches(d.fm.summary, summaryOf(i)));
    if (hit) { matched.add(String(hit.key)); out.push(`hold ${r} ${hit.key} — ${summaryOf(hit)} (created ${String(hit.created ?? hit.fields?.created ?? NONE)})`); } else out.push(`create ${r}`);
  }
  const unmatched = unresolved ? null : candidates.filter((i) => !matched.has(String(i.key)) && !staged.has(String(i.key))).length;
  out.push(unmatched === null ? 'unmatched unknown — read unresolved' : `unmatched ${unmatched} — /jira triage`);
  console.log(out.join('\n'));
}

function cmdHold(a) {
  need(a, ['draft', 'key']);
  if (!ISSUE_KEY.test(a.key)) usage('--key must be a Jira key');
  const d = readDraft(a.draft);
  if (d.fm.jira_key) refuse([`${a.draft}: already sent (jira_key ${d.fm.jira_key}) — nothing to hold`]);
  if (d.fm.held_by === a.key) { console.log(`hold: ${d.fm.backlog_row} already held by ${a.key}`); return; }
  if (d.fm.held_by && !d.fm.duplicate_waivers.includes(d.fm.held_by)) refuse([`${a.draft}: already held by ${d.fm.held_by} — waive it in duplicate_waivers first`]);
  const lines = [...d.lines];
  const line = `held_by: "${a.key}"`;
  if (d.at.held_by !== undefined) lines[d.at.held_by] = line; else lines.splice(d.end, 0, line);
  writeAtomic(path.resolve(a.draft), lines.join('\n'));
  console.log(`hold: ${d.fm.backlog_row} held by ${a.key}`);
}

// ---------------------------------------------------------------------------------------------
// CLI
// ---------------------------------------------------------------------------------------------

const COMMANDS = { keys: cmdKeys, triage: cmdTriage, accept: cmdAccept, seeded: cmdSeeded, stats: cmdStats, compare: cmdCompare, hold: cmdHold };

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
    for (const line of err.lines) console.error(`jira-triage: ${line}`);
    return err.code;
  }
}

if (process.argv[1] && fs.realpathSync(process.argv[1]) === fs.realpathSync(fileURLToPath(import.meta.url))) {
  try {
    process.exitCode = main();
  } catch (err) {
    console.error(`jira-triage: ${err.message}`);
    process.exitCode = 1;
  }
}
