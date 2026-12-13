#!/usr/bin/env node
// Backlog drift after landing (#531): what landed on each root's line since its watermark, which
// backlog rows that leaves behind, the model-free Status / Ref sync and the architecture reconcile.
// The contract and the command that drives it: .claude/commands/update-backlog.md → Drift mode;
// design: .agents/specs/2026-12-12-backlog-drift-after-landing.md.
//
// Usage:
//   node .claude/lib/backlog-drift.mjs count  [--root <dir>]
//   node .claude/lib/backlog-drift.mjs report [--root <dir>] [--json] [--out <file>] [--prs off|auto|<file>]
//   node .claude/lib/backlog-drift.mjs sync   [--root <dir>] --from <report.json> [--write]
//   node .claude/lib/backlog-drift.mjs arch   [--root <dir>] [--candidate <dir>] [--json] [--apply]
//   node .claude/lib/backlog-drift.mjs record [--root <dir>] --code-root <name> --rev <sha> [--d <D-n>] [--by <cmd>]
//
// --root is always the checkout (default: cwd); a logical root is --code-root <name> (`.` = the
// records root, else a ba.code_repos name). --prs reads the landing PRs: off (default) reads none,
// auto asks team-pr.sh, <file> is a JSON list [{ merge_commit, number, body, closes? }].
//
// Exit codes: 0 ok · 1 a write refused after reading (the line or the backlog moved, the candidate
// check is red) · 2 usage, team clone · 3 refusal (`backlog-drift: <reason>` on stderr).
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import {
  parseBacklog, readBacklogFiles, loadInventory, loadSystem, deliveryFacts, planRecord, JIRA_CELL_KEY,
  writeAtomic, carryCapture, carryReview, sourcePrdOf, splitCells, findTaskTable, parseTables, cleanId,
  qualitiesRows, fenceMask, EPIC_DIR, within, realPath, listCell, sha256, sha12, rowProtected, ARCH_ID, NFR_ID,
  OUTSIDE_ID, JIRA_ISSUE_KEY_SOURCE, renderEpicFile, sourcesRoot, inSources, pendingUpdate,
  findOutsideTable, supersedesOtherKind,
} from './backlog-check.mjs';
import { globToRegExp } from './arch-assess.mjs';
import { codeRoots } from './prime-ba.mjs';
import { isTeamClone } from './regression/run.mjs';
import { refuseUnlessLocal } from './plan-owner.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const WATERMARK = '.agents/backlog/drift.json';
const NOT_REVIEWED = 'architecture not reviewed — not a source';

class UsageError extends Error {}
class Refusal extends Error {
  constructor(code, line) { super(line); this.code = code; }
}
const refuse = (code, reason) => { throw new Refusal(code, `backlog-drift: ${reason}`); };

function git(root, args) {
  // core.quotePath=false: a non-ASCII path comes back as written, not C-quoted.
  const r = spawnSync('git', ['-C', root, '-c', 'core.quotePath=false', ...args], { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });
  return { ok: r.status === 0, out: (r.stdout ?? '').trim(), err: (r.stderr ?? '').trim() };
}
const lines = (s) => s.split('\n').filter(Boolean);
const sha7 = (s) => s.slice(0, 7);

// ---------------------------------------------------------------------------------------------
// Preflight: owner, team clone, source boundary
// ---------------------------------------------------------------------------------------------

function readProfile(root) {
  try { return JSON.parse(fs.readFileSync(path.join(root, '.claude', 'project-profile.json'), 'utf8')); } catch { return {}; }
}

/** Refuses (exit 3) when `abs` resolves under the real `.agents/sources/` — before anything reads it. */
function sourceGuard(root) {
  const src = sourcesRoot(root);
  return (abs, label) => {
    if (inSources(src, realPath(abs) ?? path.resolve(abs))) refuse(3, `${label} resolves under .agents/sources — the backlog stage never reads the sources`);
  };
}

function preflight(root, op, { write }) {
  if (isTeamClone(root)) refuse(2, 'run from the main checkout, not a team clone or role session');
  // The plan-owner rules (.agents/reference/plan-owner.md): local and legacy own a backlog; the line is #460's.
  const owner = refuseUnlessLocal(root, `backlog-drift ${op}`);
  if (owner) throw new Refusal(3, owner);
  const backlogPath = path.join(root, '.agents', 'backlog.md');
  if (!fs.existsSync(backlogPath)) refuse(3, 'no .agents/backlog.md');
  const pending = op === 'record' || (op === 'sync' && write) ? pendingUpdate(root) : null;
  if (pending) refuse(3, pending);
  const guard = sourceGuard(root);
  guard(backlogPath, '.agents/backlog.md');
  guard(path.join(root, EPIC_DIR), EPIC_DIR);
  const md = fs.readFileSync(backlogPath, 'utf8');
  const prd = sourcePrdOf(md) ?? 'docs/PRD.md';
  guard(path.resolve(root, prd), prd);
  for (const rel of ['docs/discovery.md', 'docs/architecture.md', 'docs/map/system.yaml']) guard(path.join(root, rel), rel);
  const parsed = parseBacklog(md);
  for (const t of parsed.tasks) for (const p of listCell(t.ref)) guard(path.resolve(root, p), `${t.id} Ref ${p}`);
}

// ---------------------------------------------------------------------------------------------
// Roots, watermark, landings
// ---------------------------------------------------------------------------------------------

function readWatermark(root) {
  const file = path.join(root, WATERMARK);
  if (!fs.existsSync(file)) return { schema: 1, roots: {} };
  try {
    const data = JSON.parse(fs.readFileSync(file, 'utf8'));
    return { schema: 1, roots: data?.roots && typeof data.roots === 'object' ? data.roots : {} };
  } catch (e) { return refuse(3, `${WATERMARK} unreadable — ${e.message}`); }
}

function resolveRoots(root) {
  const trunk = readProfile(root)?.workflow?.trunk ?? 'main';
  const out = [{ name: '.', abs: root, ref: `refs/heads/${trunk}`, branch: trunk }];
  const { roots } = codeRoots(root);
  for (const r of roots) {
    if (r.path === '.') continue;
    if (out.some((o) => o.name === r.name)) refuse(3, `two roots named ${r.name} — names in ba.code_repos must be unique`);
    const entry = { name: r.name, abs: r.abs };
    if (git(r.abs, ['rev-parse', '--is-inside-work-tree']).out !== 'true') { out.push({ ...entry, unreadable: `${r.abs} is not a git work tree` }); continue; }
    const origin = git(r.abs, ['symbolic-ref', 'refs/remotes/origin/HEAD']);
    if (origin.ok && origin.out) out.push({ ...entry, ref: origin.out, branch: origin.out.replace(/^refs\/remotes\/origin\//, '') });
    else {
      const cur = git(r.abs, ['symbolic-ref', '--short', 'HEAD']);
      if (!cur.ok) { out.push({ ...entry, unreadable: 'no origin/HEAD and a detached HEAD' }); continue; }
      out.push({ ...entry, ref: `refs/heads/${cur.out}`, branch: cur.out });
    }
  }
  for (const r of out) {
    if (r.unreadable) continue;
    const h = git(r.abs, ['rev-parse', '--verify', '--quiet', `${r.ref}^{commit}`]);
    if (!h.ok || !h.out) r.unreadable = `${r.ref} does not resolve`;
    else r.head = h.out;
  }
  return out;
}

/** The root's interval start: `{ from, since }`, or `{ refused }` for a code root with no watermark. */
function intervalStart(root, r, wm) {
  const rev = wm.roots[r.name]?.rev;
  if (rev) {
    const ok = git(r.abs, ['merge-base', '--is-ancestor', rev, r.head]).ok;
    if (!ok) refuse(3, `the watermark ${sha7(rev)} of ${r.name} is not an ancestor of ${r.branch} — record --code-root ${r.name} --rev <sha on ${r.branch}>`);
    return { from: rev, since: 'watermark' };
  }
  if (r.name !== '.') return { refused: `no watermark — record --code-root ${r.name} --rev <sha>` };
  // --diff-merges implies a diff on some git versions: only the marked hash lines count.
  const added = lines(git(root, ['log', '--first-parent', '--diff-merges=first-parent', '--diff-filter=A', '--name-only', '--format=%x01%H', r.head, '--', '.agents/backlog.md']).out)
    .filter((l) => l.startsWith('\x01')).map((l) => l.slice(1));
  if (!added.length) refuse(3, `no .agents/backlog.md in the history of ${r.branch}`);
  return { from: added[added.length - 1], since: 'backlog-added' };
}

const BOOKKEEPING = (p) => p === '.agents/backlog.md' || p.startsWith('.agents/backlog/') || p === 'docs/PRD.md';
function recordPathTest(claudeClaimed) {
  return (p) => p.startsWith('.agents/') || ['docs/PRD.md', 'docs/discovery.md', 'docs/architecture.md'].includes(p)
    || p.startsWith('docs/map/') || (p.startsWith('.claude/') && !claudeClaimed);
}

/** `{ id, globs: RegExp[] }` per system.yaml node with code globs, or [] (no map, a broken map). */
function nodeGlobs(root) {
  let system = null;
  try { system = loadSystem(root); } catch { return []; }
  return (system?.nodes ?? []).flatMap((n) => {
    const code = n.code === undefined ? [] : [].concat(n.code).map(String);
    return code.length ? [{ id: n.id, raw: code, globs: code.map((g) => globToRegExp(g)) }] : [];
  });
}

/**
 * The revision merge `c` delivered for its QA record: the branch tip, stepped back over merges of the
 * line into the branch (a merge-check resolution changes the tree, not the delivered work).
 */
function deliveredOf(r, c) {
  let rev = git(r.abs, ['rev-parse', `${c}^2`]).out;
  for (;;) {
    const [first, second] = git(r.abs, ['rev-list', '--parents', '-n', '1', rev]).out.split(' ').slice(1);
    if (!second || !git(r.abs, ['merge-base', '--is-ancestor', second, `${c}^1`]).ok) return rev;
    rev = first;
  }
}

/** The counted first-parent landings of `from..head`, each with its paths and added done plans. */
function landingsOf(r, from, isRecord) {
  const out = [];
  for (const c of lines(git(r.abs, ['rev-list', '--first-parent', '--reverse', `${from}..${r.head}`]).out)) {
    const parents = git(r.abs, ['rev-list', '--parents', '-n', '1', c]).out.split(' ').slice(1);
    const status = lines(git(r.abs, ['diff', '--no-renames', '--name-status', `${c}^1`, c]).out).map((l) => l.split('\t'));
    const paths = status.map((s) => s[1]);
    if (paths.length && paths.every(BOOKKEEPING)) continue;
    const plans = status.filter(([s, p]) => s === 'A' && /^\.agents\/plans\/done\/[^/]+\.md$/.test(p)).map(([, p]) => p);
    const records = paths.some((p) => p.startsWith('.agents/plans/done/') || p.startsWith('.agents/specs/') || p === '.agents/memory/decisions.md');
    out.push({
      sha: c, merge: parents.length > 1, delivered: parents.length > 1 ? deliveredOf(r, c) : c,
      subject: git(r.abs, ['log', '-1', '--format=%s', c]).out, paths, plans, records,
      // The landing's own message and, for a merge, every branch commit's: their tracker keys map it.
      messages: git(r.abs, ['log', '--format=%B', `${c}^1..${c}`]).out,
      implementation: paths.filter((p) => !isRecord(p)),
      decision: paths.includes('.agents/memory/decisions.md') || paths.includes('docs/architecture.md'),
    });
  }
  return out;
}

// ---------------------------------------------------------------------------------------------
// PRs (impact / follow-ups) and QA records
// ---------------------------------------------------------------------------------------------

/** The PR reader of root `r`: `--prs <file>` entries match by sha in every root; `auto` reads only the records repo. */
function prReader(root, mode, r, sinceIso) {
  const prSh = path.join(HERE, 'team-pr.sh');
  // Without the team harness no producer writes the Wrap-up line, so a PR left unread is no signal.
  const harness = fs.existsSync(prSh);
  if (mode === 'off') return { lookup: () => (harness ? { unread: 'PRs not read (--prs off)' } : {}) };
  if (mode !== 'auto') {
    let list;
    try { list = JSON.parse(fs.readFileSync(path.resolve(mode), 'utf8')); } catch (e) { return refuse(3, `--prs ${mode} unreadable — ${e.message}`); }
    if (!Array.isArray(list)) refuse(3, `--prs ${mode}: expected a JSON list`);
    return { lookup: (l) => { const e = list.find((x) => x.merge_commit === l.sha); return e ? { pr: e } : { unread: 'no PR for this merge in the --prs file' }; } };
  }
  if (!harness) return { lookup: () => ({}) };
  // team-pr.sh reads the records repo's host only: a code repo's PRs stay unread, never clean.
  if (r.name !== '.') return { lookup: () => ({ unread: `pr unresolved — PRs of ${r.name} not read (team-pr.sh reads the records repo only)`, unresolved: true }) };
  const call = (...args) => spawnSync('bash', [prSh, ...args], { cwd: root, encoding: 'utf8' });
  const merged = call('merged', '--base', r.branch, '--since', sinceIso);
  const NOT_OFFERED = 'error: not offered — ';
  // The actual last stderr line (one trailing newline dropped) — the same line `tail -n 1` gives the claim.
  const err = (merged.stderr ?? '').replace(/\n$/, '');
  const last = err.slice(err.lastIndexOf('\n') + 1);
  const notOffered = merged.status === 5 && last.startsWith(NOT_OFFERED);
  let list = null;
  let why = null;
  if (merged.status === 0) { try { list = JSON.parse(merged.stdout); } catch (e) { why = `team-pr.sh merged: ${e.message}`; } }
  else why = notOffered ? `provider has no PR read (${last.slice(NOT_OFFERED.length)})` : `team-pr.sh merged exit ${merged.status}`;
  return {
    lookup: (l) => {
      // A PR layer that does not offer `merged` does not offer `body-get` either (the not-offered answer); any other failed `merged` keeps the subject fallback.
      if (notOffered) return { unread: why };
      let pr = list?.find((x) => x.merge_commit === l.sha);
      if (!pr) {
        const m = /\(#(\d+)\)$|^Merge pull request #(\d+)/m.exec(l.subject);
        if (m) pr = { number: Number(m[1] ?? m[2]) };
      }
      if (!pr) return { unread: list ? 'pr unresolved — no PR merged as this commit' : `pr unresolved — ${why}` };
      const body = call('body-get', String(pr.number));
      if (body.status !== 0) return { unread: `pr unresolved — body-get #${pr.number} exit ${body.status}` };
      return { pr: { ...pr, body: body.stdout } };
    },
  };
}

/**
 * `## Wrap-up` of a PR body: `{ impact, followUps }`, or null for a body without one (a solo PR).
 * `impact` is null (no `Backlog impact:` line), `{ none: true }`, or `{ none: false, text }`.
 */
function wrapUp(body) {
  const text = String(body ?? '');
  const at = text.search(/^## Wrap-up\s*$/m);
  if (at === -1) return null;
  const rest = text.slice(at).split('\n').slice(1);
  const end = rest.findIndex((l) => /^## /.test(l));
  const section = (end === -1 ? rest : rest.slice(0, end)).join('\n');
  // A wrap-up is often a bullet list (`- Backlog impact: none`); `[ \t]*` keeps an empty value on its line.
  const said = /^\s*(?:[-*]\s+)?Backlog impact:[ \t]*(.*)$/m.exec(section)?.[1].trim() ?? null;
  const impact = said === null ? null : /^none\b/i.test(said) ? { none: true } : { none: false, text: said };
  const fu = /^\s*(?:[-*]\s+)?Follow-ups:[ \t]*(.*)$/m.exec(section)?.[1].trim() ?? '';
  const followUps = /^none\b/i.test(fu) ? [] : fu.split(',').map((s) => s.trim()).filter(Boolean);
  return { impact, followUps };
}

const LEDGER_COUNTS = /^qa-ledger:v1 record .* met=(\d+) unconfirmed=(\d+) deferred=(\d+) unmet=(\d+)$/m;
/** Why the plan's QA record keeps the landing open, or null — always through `qa-ledger.sh check`. */
function qaOpen(r, l, planPath) {
  const base = path.basename(planPath);
  const rel = `.agents/qa/${base}`;
  const shown = git(r.abs, ['show', `${l.sha}:${rel}`]);
  if (!shown.ok) return `qa record missing: ${rel}`;
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'backlog-drift-qa-'));
  try {
    const file = path.join(dir, base);
    fs.writeFileSync(file, `${shown.out}\n`);
    const res = spawnSync('bash', [path.join(HERE, 'qa-ledger.sh'), 'check', file, '--rev', l.delivered, '--plan', base], { cwd: r.abs, encoding: 'utf8' });
    if (res.status !== 0) return `qa record invalid — ${(lines(`${res.stdout ?? ''}\n${res.stderr ?? ''}`)[0] ?? `exit ${res.status}`).replace(/^invalid — /, '')}`;
    const m = LEDGER_COUNTS.exec(shown.out);
    if (m && (Number(m[2]) || Number(m[3]) || Number(m[4]))) return `${rel}: met=${m[1]} unconfirmed=${m[2]} deferred=${m[3]} unmet=${m[4]}`;
    return null;
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
}

// ---------------------------------------------------------------------------------------------
// The report
// ---------------------------------------------------------------------------------------------

function readBacklog(root) {
  const backlogPath = path.join(root, '.agents', 'backlog.md');
  const { md, epicFiles } = readBacklogFiles(backlogPath, path.join(root, EPIC_DIR));
  return { md, epicFiles, parsed: parseBacklog(md, { epicFiles }), sha: sha256(fs.readFileSync(backlogPath)) };
}

/** A spec path is admitted into Ref only when its real path lies under `.agents/specs/`. */
function specAdmitted(root, rel) {
  const specs = realPath(path.join(root, '.agents', 'specs')) ?? path.join(root, '.agents', 'specs');
  const abs = path.resolve(root, rel);
  return within(specs, realPath(abs) ?? abs) && within(path.join(root, '.agents', 'specs'), abs);
}

/** Plans under `.agents/plans/active/` at `head` — the whole-Task rule reads the line, never the tree. */
function activePlansAt(r) {
  return lines(git(r.abs, ['ls-tree', '--name-only', `${r.head}:.agents/plans/active`]).out)
    .filter((f) => f.endsWith('.md'))
    .map((f) => planRecord(`.agents/plans/active/${f}`, git(r.abs, ['show', `${r.head}:.agents/plans/active/${f}`]).out));
}

/** One report signal; `extra` sets its landing, tasks, paths, plans and detail. */
const signal = (kind, root, extra) => ({ kind, root, landing: null, tasks: [], paths: [], plans: [], detail: '', ...extra });
/** The tracker key of a Task row's Jira cell: a Jira key, or the issue number of a GitHub `#n` cell. */
const trackerKey = (t) => jiraKey(t) ?? issueNo(t);
/** The Jira key a Task row's Jira cell leads with, or null. */
const jiraKey = (t) => JIRA_CELL_KEY.exec(t.jira ?? '')?.[1] ?? null;
/** The GitHub issue number of a Task row's `#n` Jira cell, or null. */
const issueNo = (t) => /^#(\d+)\b/.exec(cleanId(t.jira))?.[1] ?? null;
/** A tracker key in a commit message: a Jira key, or the number of a `#n` reference. */
const MESSAGE_KEY = new RegExp(`\\b(${JIRA_ISSUE_KEY_SOURCE})\\b|#(\\d+)\\b`, 'g');

/** The root's interval and its counted landings, with no signals yet (`count` stops here). */
function intervalOf(root, r, wm, globs) {
  const base = { name: r.name, ref: r.ref ?? null, branch: r.branch ?? null, head: r.head ?? null };
  if (r.unreadable) return { ...base, state: 'unreadable', reason: r.unreadable, landings: [], signals: [] };
  const start = intervalStart(root, r, wm);
  if (start.refused) return { ...base, state: 'refused', reason: start.refused, landings: [], signals: [] };
  const claudeClaimed = globs.some((n) => n.raw.some((g) => g.startsWith('.claude/')));
  const landings = landingsOf(r, start.from, r.name === '.' ? recordPathTest(claudeClaimed) : () => false);
  return { ...base, state: 'analysed', from: start.from, since: start.since, landings, signals: [], plans: [] };
}

/** The signals and landed plans of an analysed interval `a`; sets each landing's `tasks`. */
function signalsOf(root, r, a, { prs, backlog, globs }) {
  const signals = [];
  const plans = [];
  const sig = (kind, l, extra) => signals.push(signal(kind, r.name, { landing: l?.sha ?? null, ...extra }));
  const known = new Set(backlog.parsed.tasks.map((t) => t.id));
  const jiraOf = new Map(backlog.parsed.tasks.flatMap((t) => { const k = trackerKey(t); return k ? [[k, t.id]] : []; }));
  const startIso = git(r.abs, ['log', '-1', '--format=%cI', a.from]).out;
  const reader = prReader(root, prs, r, startIso);
  const planUse = new Map();
  for (const l of a.landings) {
    const tasks = new Set();
    for (const p of l.plans) {
      const rec = planRecord(p, git(r.abs, ['show', `${l.sha}:${p}`]).out);
      plans.push({ ...rec, landing: l.sha });
      for (const id of rec.ids) {
        if (!known.has(id)) { sig('untracked', l, { plans: [p], detail: `unknown Task ${id}` }); continue; }
        tasks.add(id);
        planUse.set(id, [...(planUse.get(id) ?? []), p]);
      }
      const why = qaOpen(r, l, p);
      if (why) sig('qa-open', l, { plans: [p], tasks: rec.ids, detail: why });
    }
    // A `#n` names an issue or PR of the records repo only: in a code repo it is that repo's own PR.
    for (const m of l.messages.matchAll(MESSAGE_KEY)) {
      if (m[2] !== undefined && r.name !== '.') continue;
      const id = jiraOf.get(m[1] ?? m[2]);
      if (id) tasks.add(id);
    }
    const got = reader.lookup(l);
    if (got.pr) {
      for (const k of [].concat(got.pr.closes ?? [])) { const id = jiraOf.get(String(k)); if (id) tasks.add(id); }
      const w = wrapUp(got.pr.body);
      if (w && w.impact === null) sig('impact', l, { detail: `#${got.pr.number}: ## Wrap-up without a Backlog impact: line` });
      else if (w && !w.impact.none) sig('impact', l, { detail: `#${got.pr.number}: Backlog impact: ${w.impact.text}` });
      for (const k of w?.followUps ?? []) sig('follow-up', l, { detail: `#${got.pr.number}: follow-up ${k}` });
    } else if (got.unread && l.plans.length) sig('impact unread', l, { plans: l.plans, detail: got.unread });
    else if (got.unresolved) sig('pr unresolved', l, { detail: got.unread });
    for (const n of globs) {
      if (!l.implementation.some((p) => n.globs.some((re) => re.test(p)))) continue;
      for (const t of backlog.parsed.tasks) if (t.node === n.id) tasks.add(t.id);
    }
    if (globs.length) {
      const unmapped = l.implementation.filter((p) => !globs.some((n) => n.globs.some((re) => re.test(p))));
      if (unmapped.length) sig('unmapped-paths', l, { paths: unmapped, detail: `${unmapped.length} implementation path(s) no node claims` });
    }
    if (l.decision) sig('decision', l, { paths: l.paths.filter((p) => p === '.agents/memory/decisions.md' || p === 'docs/architecture.md'), detail: 'a recorded decision changed' });
    if (l.implementation.length && !tasks.size) sig('untracked', l, { paths: l.implementation, detail: `${l.implementation.length} implementation path(s) map to no Task` });
    l.tasks = [...tasks];
  }
  for (const [id, used] of planUse) if (used.length > 1) sig('task-many-plans', null, { tasks: [id], plans: [...used].sort(), detail: `${id} delivered by ${used.length} plans — split in practice` });
  return { signals, plans };
}

/** The proposed Status / Ref cells of the records root's landed `plans` at `head`, and their sync signals. */
function proposeCells(root, { head, plans }, backlog) {
  const skipped = new Map();
  const done = plans.map((p) => {
    if (p.spec && !specAdmitted(root, p.spec)) { skipped.set(p.path, p.spec); return { ...p, spec: null }; }
    return p;
  });
  const facts = deliveryFacts(backlog.parsed.tasks, { done, active: activePlansAt({ abs: root, head }) });
  const cells = [];
  const signals = [];
  for (const f of facts) {
    const t = f.task;
    const was = listCell(t.ref);
    const existing = was.map((e) => (e.startsWith('.agents/plans/active/') && f.donePlans.includes(e.replace('/active/', '/done/')) ? e.replace('/active/', '/done/') : e));
    const ref = [...new Set([...existing, ...f.donePlans, ...f.specs])];
    const refChanged = ref.join(', ') !== was.join(', ');
    const skip = f.donePlans.filter((p) => skipped.has(p)).map((p) => skipped.get(p));
    if (!f.statusDiffers && !refChanged) continue;
    const key = jiraKey(t);
    cells.push({ id: f.id, jira: key, plans: f.donePlans, status: { from: t.status, to: f.expectedStatus }, ref: { from: t.ref ?? '—', to: ref.join(', ') }, skipped: skip });
    signals.push(signal('landed-unsynced', '.', { tasks: [f.id], plans: f.donePlans, detail: `${f.id}: ${t.status || '—'} → ${f.expectedStatus}${key ? ` (${key} — the tracker owns this row)` : ''}` }));
  }
  return { cells, signals };
}

function buildReport(root, { prs }) {
  const backlog = readBacklog(root);
  const wm = readWatermark(root);
  const globs = nodeGlobs(root);
  const roots = resolveRoots(root).map((r) => {
    const a = intervalOf(root, r, wm, globs);
    return a.state === 'analysed' ? { ...a, ...signalsOf(root, r, a, { prs, backlog, globs }) } : a;
  });
  const rr = roots[0];
  let cells = [];
  if (rr.state === 'analysed') {
    const proposed = proposeCells(root, rr, backlog);
    cells = proposed.cells;
    rr.signals.unshift(...proposed.signals);
  }
  const a = archAssess(root);
  if (a.reviewed && a.intents.length) rr.signals.push(signal('architecture', '.', { detail: `${a.intents.length} architecture intent(s) — arch` }));
  for (const e of a.errors) rr.signals.push(signal('architecture', '.', { detail: `architecture error: ${e}` }));
  const analysed = roots.every((r) => r.state === 'analysed');
  const all = roots.flatMap((r) => r.signals);
  // A core-only install has no team-pr.sh: no PR is read, and no producer writes a Wrap-up either.
  const notes = prs === 'auto' && !fs.existsSync(path.join(HERE, 'team-pr.sh')) ? ['prs: team harness not installed — no Wrap-up to read'] : [];
  return {
    schema: 1, notes,
    roots: roots.map(({ plans, ...r }) => ({ ...r, landings: r.landings.map((l) => ({ sha: l.sha, subject: l.subject, plans: l.plans, tasks: l.tasks ?? [], paths: l.paths.length })) })),
    cells, backlogSha: backlog.sha,
    clean: analysed && all.length === 0,
    syncOnly: analysed && all.length > 0 && all.every((s) => s.kind === 'landed-unsynced'),
  };
}

function printReport(rep) {
  for (const n of rep.notes) console.log(n);
  for (const r of rep.roots) {
    if (r.state !== 'analysed') { console.log(`root=${r.name} ${r.state} — ${r.reason}`); continue; }
    console.log(`root=${r.name} ${r.branch} ${sha7(r.from)}..${sha7(r.head)} (${r.since}) — ${r.landings.length} landing(s)`);
    for (const s of r.signals) console.log(`  ${s.kind}: ${s.detail}${s.landing ? ` [${sha7(s.landing)}]` : ''}`);
  }
  for (const c of rep.cells) console.log(`cell: ${c.id} Status ${c.status.from} → ${c.status.to}; Ref ${c.ref.to}${c.jira ? ` (${c.jira} — advisory)` : ''}`);
  console.log(rep.clean ? 'interval: clean' : rep.syncOnly ? 'interval: sync-only' : 'interval: mixed');
}

// ---------------------------------------------------------------------------------------------
// sync
// ---------------------------------------------------------------------------------------------

/**
 * `md` with the `values` ({ <column>: text }) written into row `id` — of the Task table, or for an
 * `X-n` id of the `## Outside the dev backlog` table; nothing else moves. No such row → `md`.
 */
function setRowCells(md, id, values) {
  const tables = parseTables(md);
  const table = OUTSIDE_ID.test(id) ? findOutsideTable(md, tables) : findTaskTable(tables);
  const row = table?.rows.find((x) => cleanId(x.ID) === id);
  if (!row) return md;
  const out = md.split('\n');
  const cells = splitCells(out[row._line - 1]);
  for (const [col, v] of Object.entries(values)) cells[table.header.indexOf(col)] = v;
  // A CRLF backlog keeps its line ending, or the review carry sees a changed row.
  out[row._line - 1] = `| ${cells.join(' | ')} |${out[row._line - 1].endsWith('\r') ? '\r' : ''}`;
  return out.join('\n');
}

/** `md` with the Status / Ref cells of `cells` written into their Task rows. */
const withCells = (md, cells) => cells.reduce((text, c) => setRowCells(text, c.id, { Status: c.status.to, Ref: c.ref.to || '—' }), md);

/** A candidate directory for the checker: `backlog.md`, `backlog/` and the Source PRD as `PRD.md`. */
export function buildCandidate(root, dir) {
  fs.mkdirSync(dir, { recursive: true });
  const md = fs.readFileSync(path.join(root, '.agents', 'backlog.md'), 'utf8');
  fs.writeFileSync(path.join(dir, 'backlog.md'), md);
  const epics = path.join(root, EPIC_DIR);
  if (fs.existsSync(epics)) fs.cpSync(epics, path.join(dir, 'backlog'), { recursive: true });
  const prd = path.resolve(root, sourcePrdOf(md) ?? 'docs/PRD.md');
  if (fs.existsSync(prd)) fs.copyFileSync(prd, path.join(dir, 'PRD.md'));
  return dir;
}

function sync(root, args) {
  let rep;
  try { rep = JSON.parse(fs.readFileSync(path.resolve(args.from), 'utf8')); } catch (e) { return refuse(3, `--from ${args.from} unreadable — ${e.message}`); }
  const now = resolveRoots(root);
  for (const r of rep.roots ?? []) {
    if (r.state !== 'analysed') continue;
    const cur = now.find((x) => x.name === r.name);
    if (!cur || cur.head !== r.head) refuse(1, `${r.name} moved since the report (${sha7(r.head ?? '')} → ${sha7(cur?.head ?? 'gone')}) — run report again`);
  }
  const backlogPath = path.join(root, '.agents', 'backlog.md');
  if (sha256(fs.readFileSync(backlogPath)) !== rep.backlogSha) refuse(1, '.agents/backlog.md changed since the report — run report again');
  const cells = rep.cells ?? [];
  for (const c of cells) for (const s of c.skipped ?? []) console.log(`skipped spec outside .agents/specs/: ${s}`);
  for (const c of cells.filter((x) => x.jira)) {
    console.log(`note: ${c.id} (${c.jira}) landed in ${c.plans.join(', ')} — Status ${c.status.to}, Ref + ${c.ref.to}; the tracker owns this row`);
  }
  const plain = cells.filter((c) => !c.jira);
  for (const c of plain) console.log(`${c.id}: Status ${c.status.from} → ${c.status.to}; Ref ${c.ref.from} → ${c.ref.to}`);
  if (!args.write) return 0;
  if (rep.syncOnly !== true) refuse(3, 'the report is not a sync-only interval — its cells join the /update-backlog candidate (Drift mode)');
  if (!plain.length) { console.log('nothing to write'); return 0; }
  const capture = carryCapture(root);
  const md = fs.readFileSync(backlogPath, 'utf8');
  const next = withCells(md, plain);
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'backlog-drift-cand-'));
  try {
    buildCandidate(root, dir);
    fs.writeFileSync(path.join(dir, 'backlog.md'), next);
    const chk = spawnSync(process.execPath, [path.join(HERE, 'backlog-check.mjs'), '--root', root, '--candidate', dir], { encoding: 'utf8' });
    if (chk.status !== 0) refuse(1, `the synced backlog does not pass the checker — nothing written\n${chk.stdout}${chk.stderr}`);
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
  if (fs.readFileSync(backlogPath, 'utf8') !== md) refuse(1, '.agents/backlog.md changed during the sync — nothing written');
  writeAtomic(backlogPath, next);
  console.log(`synced: ${plain.map((c) => c.id).join(', ')}`);
  console.log(carryReview(root, capture, { kinds: ['status', 'ref'], tasks: plain.map((c) => c.id), by: 'backlog-drift' }).out);
  return 0;
}

// ---------------------------------------------------------------------------------------------
// arch — the architecture reconcile
// ---------------------------------------------------------------------------------------------

const LEGACY_RETIREMENT = /\(supersedes PRD §6 (NFR-\d+), pending retirement/;
const archDigest = (bytes) => `sha256:${sha12(bytes)}`;

/** The header of an architecture text: the lines before its first unfenced `## ` heading. */
function archHeader(text) {
  const ls = text.split(/\r?\n/);
  const fenced = fenceMask(ls);
  const end = ls.findIndex((l, i) => !fenced[i] && /^##\s/.test(l));
  return (end === -1 ? ls : ls.slice(0, end)).filter((_, i) => !fenced[i]).join('\n');
}

/** Why `<candidate>` cannot be read (no PRD.md, or it is / holds the installed `.agents/`), or null. */
function candidateRefusal(root, candidate, named) {
  if (!fs.existsSync(path.join(candidate, 'PRD.md'))) return `--candidate: ${named}/PRD.md not found — a candidate holds backlog.md, backlog/ and PRD.md (/update-backlog builds it)`;
  const agents = path.join(root, '.agents');
  if (within(realPath(candidate) ?? candidate, realPath(agents) ?? agents)) return `--candidate: ${named} is or holds the installed backlog (.agents/) — build the candidate apart from it`;
  return null;
}

/** The terminal of `id`'s superseded chain: `{ id, state }`, or `{ error }`. */
function terminalOf(ids, id) {
  const seen = [id];
  let cur = ids.get(id);
  let at = id;
  while (cur?.state === 'superseded') {
    const next = cur.successor;
    if (seen.includes(next)) return { error: `${id}: superseded chain cycle (${[...seen, next].join(' → ')})` };
    if (!ids.has(next)) return { error: `${id}: superseded by ${next}, which is not defined` };
    if (supersedesOtherKind(at, cur)) return { error: `${at}: superseded by ${next}, a different kind` };
    seen.push(next);
    at = next;
    cur = ids.get(next);
  }
  return { id: at, state: cur?.state ?? 'missing' };
}

/**
 * The reconcile intents of the reviewed architecture against the backlog (or `candidate`), plus
 * `traces` — every live Task's and outside row's traces with the deterministic re-traces applied.
 */
function archAssess(root, { candidate = null } = {}) {
  const archPath = path.join(root, 'docs', 'architecture.md');
  if (!fs.existsSync(archPath)) return { reviewed: false, note: NOT_REVIEWED, intents: [], errors: [] };
  const bytes = fs.readFileSync(archPath);
  const text = bytes.toString('utf8');
  if (!/^\*\*Status:\*\*\s*reviewed\b/m.test(archHeader(text))) return { reviewed: false, note: NOT_REVIEWED, intents: [], errors: [] };
  const digest = archDigest(bytes);
  const backlogPath = candidate ? path.join(candidate, 'backlog.md') : path.join(root, '.agents', 'backlog.md');
  const { md, epicFiles } = readBacklogFiles(backlogPath, candidate ? path.join(candidate, 'backlog') : path.join(root, EPIC_DIR));
  const parsed = parseBacklog(md, { epicFiles });
  const prdPath = candidate ? path.join(candidate, 'PRD.md') : (sourcePrdOf(md) ?? 'docs/PRD.md');
  const { ids } = loadInventory(root, prdPath);
  if (archDigest(fs.readFileSync(archPath)) !== digest) return { reviewed: true, digest, changed: true, intents: [], errors: ['docs/architecture.md changed during the read'] };

  const intents = [];
  const errors = [];
  const live = parsed.tasks.filter((t) => !t.withdrawn);
  const rows = live.map((t) => {
    const protectedRow = rowProtected(t);
    const key = jiraKey(t) ?? (issueNo(t) ? `#${issueNo(t)}` : null);
    return { t, protectedRow, tracker: !protectedRow && key ? { tracker: key } : {} };
  });
  // An outside row has no build history: an inactive trace there re-traces or is asked about, as on
  // an unprotected Task — and its active traces cover a quality as the checker counts them.
  for (const t of parsed.outside) rows.push({ t, protectedRow: false, tracker: {} });
  const traces = new Map(rows.map(({ t }) => [t.id, [...t.traces]]));
  const successors = [];
  for (const { t, protectedRow, tracker } of rows) {
    for (const id of t.traces.filter((x) => ARCH_ID.test(x))) {
      const def = ids.get(id);
      if (!def || def.state === 'active' || def.state === 'n/a') continue;
      if (def.state === 'withdrawn') {
        if (!protectedRow) intents.push({ kind: 'question', target: t.id, id, why: `traces withdrawn ${id}`, ...tracker });
        continue;
      }
      const term = terminalOf(ids, id);
      if (term.error) { errors.push(term.error); continue; }
      if (protectedRow) {
        if (term.state === 'active') successors.push({ relates: t.id, traces: term.id });
        continue;
      }
      const list = traces.get(t.id);
      if (term.state === 'active') {
        intents.push({ kind: 'retrace', target: t.id, from: id, to: term.id, ...tracker });
        traces.set(t.id, [...new Set(list.map((x) => (x === id ? term.id : x)))]);
      } else {
        intents.push({ kind: 'drop-trace', target: t.id, id, ...tracker });
        traces.set(t.id, list.filter((x) => x !== id));
      }
    }
    if (!protectedRow && t.type === 'tech' && t.traces.length && !traces.get(t.id).length) {
      intents.push({ kind: 'question', target: t.id, id: null, why: 'a tech Task left with no trace', ...tracker });
    }
  }
  // Coverage is judged on the re-traced state: a protected Task's successor gets one delta-linked
  // Task only when no live Task or outside row traces it there.
  const covered = new Set([...traces.values()].flat());
  for (const s of successors) {
    if (!covered.has(s.traces)) intents.push({ kind: 'delta-linked', ...s });
    covered.add(s.traces);
  }
  for (const [id, def] of ids) {
    if (NFR_ID.test(id) && def.state === 'active' && !covered.has(id)) intents.push({ kind: 'add', nfr: id });
  }
  for (const { id, row } of qualitiesRows(text)) {
    const m = LEGACY_RETIREMENT.exec(Object.values(row).join(' '));
    const own = ids.get(id);
    const prd = m ? ids.get(m[1]) : null;
    if (m && own && own.source === 'architecture' && (own.state === 'active' || own.state === 'n/a') && prd?.source === 'prd' && prd.state === 'active') {
      intents.push({ kind: 'retire-legacy', prd: m[1], successor: id });
    }
  }
  return { reviewed: true, digest, intents, errors: [...new Set(errors)], traces };
}

/** `traces` written into the row's Traces cell (a Task or an `X-n` row) and a Task's Epic block meta line, in `dir`. */
function applyTraces(dir, id, traces) {
  const file = path.join(dir, 'backlog.md');
  const md = setRowCells(fs.readFileSync(file, 'utf8'), id, { Traces: traces.length ? traces.join(', ') : '—' });
  writeAtomic(file, md);
  const epicDir = path.join(dir, 'backlog');
  if (OUTSIDE_ID.test(id) || !fs.existsSync(epicDir)) return;
  const task = parseBacklog(md).tasks.find((t) => t.id === id);
  if (!task) return;
  // The meta line is the checker's generated line: render it from the re-traced row.
  for (const name of fs.readdirSync(epicDir).filter((n) => /^E\d+-.*\.md$/.test(n))) {
    const p = path.join(epicDir, name);
    const text = fs.readFileSync(p, 'utf8');
    const next = renderEpicFile(text, { tasks: [task] });
    if (next !== text) writeAtomic(p, next);
  }
}

function arch(root, args) {
  let candidate = null;
  if (args.candidate) {
    candidate = path.resolve(root, args.candidate);
    const why = candidateRefusal(root, candidate, args.candidate);
    if (why) refuse(2, why);
  }
  const { traces, ...a } = archAssess(root, { candidate });
  if (a.changed) refuse(1, 'error: docs/architecture.md changed during the read');
  if (args.apply && a.reviewed) {
    // A Task's intents all carry its tracker key or none, so its re-traced list holds only applied changes.
    const touched = [...new Set(a.intents.filter((i) => !i.tracker && (i.kind === 'retrace' || i.kind === 'drop-trace')).map((i) => i.target))];
    for (const id of touched) applyTraces(candidate, id, traces.get(id));
    a.applied = touched;
  }
  if (args.json) { console.log(JSON.stringify(a)); return 0; }
  if (!a.reviewed) { console.log(a.note); return 0; }
  console.log(`architecture: ${a.digest}`);
  for (const e of a.errors) console.log(`error: ${e}`);
  for (const i of a.intents) console.log(`intent: ${JSON.stringify(i)}`);
  if (a.applied) console.log(`applied: ${a.applied.join(', ') || 'none'}`);
  if (!a.intents.length && !a.errors.length) console.log('intents: none');
  return 0;
}

// ---------------------------------------------------------------------------------------------
// count, record, main
// ---------------------------------------------------------------------------------------------

function count(root) {
  const wm = readWatermark(root);
  const globs = nodeGlobs(root);
  for (const r of resolveRoots(root)) {
    const a = intervalOf(root, r, wm, globs);
    if (a.state !== 'analysed') { console.log(`root=${a.name} ${a.state} — ${a.reason}`); continue; }
    console.log(`root=${a.name} merges=${a.landings.length} records=${a.landings.filter((l) => l.records).length} since=${sha7(a.from)} (${a.since})`);
  }
  return 0;
}

function record(root, args) {
  const r = resolveRoots(root).find((x) => x.name === args['code-root']);
  if (!r) refuse(3, `no root named ${args['code-root']} — . or a ba.code_repos name`);
  if (r.unreadable) refuse(3, `${r.name}: ${r.unreadable}`);
  const rev = git(r.abs, ['rev-parse', '--verify', '--quiet', `${args.rev}^{commit}`]).out;
  if (!rev) refuse(3, `${args.rev} is not a commit of ${r.name} — record --code-root ${r.name} --rev <sha on ${r.branch}>`);
  if (!git(r.abs, ['merge-base', '--is-ancestor', rev, r.head]).ok) {
    refuse(3, `${sha7(rev)} is not an ancestor of ${r.branch} (${sha7(r.head)}) — record --code-root ${r.name} --rev <sha on ${r.branch}>`);
  }
  const wm = readWatermark(root);
  wm.roots[r.name] = { rev, line: r.ref, date: new Date().toISOString(), by: args.by ?? '/update-backlog --drift', d: args.d ?? null };
  writeAtomic(path.join(root, WATERMARK), `${JSON.stringify({ schema: 1, roots: wm.roots }, null, 2)}\n`);
  console.log(`recorded: ${r.name} ${sha7(rev)} (${r.branch})`);
  return 0;
}

const OPS = {
  count: { bool: [], value: [] },
  report: { bool: ['json'], value: ['out', 'prs'] },
  sync: { bool: ['write'], value: ['from'] },
  arch: { bool: ['json', 'apply'], value: ['candidate'] },
  record: { bool: [], value: ['code-root', 'rev', 'd', 'by'] },
};
const USAGE = `usage: backlog-drift.mjs count|report|sync|arch|record [--root <dir>] …
  count  [--root <dir>]
  report [--root <dir>] [--json] [--out <file>] [--prs off|auto|<file>]
  sync   [--root <dir>] --from <report.json> [--write]
  arch   [--root <dir>] [--candidate <dir>] [--json] [--apply]
  record [--root <dir>] --code-root <name> --rev <sha> [--d <D-n>] [--by <cmd>]`;

function parseArgs(argv) {
  const [op, ...rest] = argv;
  const spec = OPS[op];
  if (!spec) throw new UsageError(`unknown op ${op ?? '(none)'}`);
  const args = { op };
  for (let i = 0; i < rest.length; i += 1) {
    const a = rest[i];
    const name = a.startsWith('--') ? a.slice(2) : null;
    if (name && (spec.bool.includes(name))) { args[name] = true; continue; }
    if (name && (name === 'root' || spec.value.includes(name))) {
      if (i + 1 >= rest.length) throw new UsageError(`${a} needs a value`);
      args[name] = rest[i += 1];
      continue;
    }
    throw new UsageError(`unknown argument ${a}`);
  }
  if (op === 'sync' && !args.from) throw new UsageError('sync needs --from <report.json>');
  if (op === 'arch' && args.apply && !args.candidate) throw new UsageError('arch --apply needs --candidate <dir>');
  if (op === 'record' && (!args['code-root'] || !args.rev)) throw new UsageError('record needs --code-root <name> --rev <sha>');
  if (op === 'report' && args.prs === undefined) args.prs = 'off';
  return args;
}

export function main(argv = process.argv.slice(2)) {
  let args;
  try { args = parseArgs(argv); } catch (e) {
    if (e instanceof UsageError) { console.error(`backlog-drift: ${e.message}\n${USAGE}`); return 2; }
    throw e;
  }
  const root = path.resolve(args.root ?? process.cwd());
  try {
    preflight(root, args.op, { write: !!args.write });
    switch (args.op) {
      case 'count': return count(root);
      case 'sync': return sync(root, args);
      case 'arch': return arch(root, args);
      case 'record': return record(root, args);
      default: {
        const rep = buildReport(root, { prs: args.prs });
        if (args.out) writeAtomic(path.resolve(args.out), `${JSON.stringify(rep, null, 2)}\n`);
        if (args.json) console.log(JSON.stringify(rep));
        else printReport(rep);
        return 0;
      }
    }
  } catch (e) {
    if (e instanceof Refusal) { console.error(e.message); return e.code; }
    throw e;
  }
}

// Real paths on both sides: run through a symlinked path (`/var/…` on macOS), argv[1] keeps the link.
if (process.argv[1] && realPath(process.argv[1]) === realPath(fileURLToPath(import.meta.url))) {
  process.exitCode = main();
}
