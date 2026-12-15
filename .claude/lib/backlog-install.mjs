#!/usr/bin/env node
// The install transaction of an /update-backlog adoption run (#469; contract: .claude/commands/update-backlog.md
// Phase 0 step 1, Phase 6 and Phase 8). Makes the hash bookkeeping deterministic — the command keeps the
// decisions, the preview and the after-actions:
//   snapshot — Phase 2: sha256 (or absence) of every file the run may replace → a file outside the repo
//   manifest — Phase 6: `.agents/.pending-update/manifest.json` from the candidate set and that snapshot;
//              only the verified bindings may change
//   discard  — Phase 7: remove an untouched candidate set before a staging-file patch
//   install  — Phase 8 steps 1–5: re-check, replace in order, verify, run the checker once
//   recover  — Phase 0 step 1: classify an interrupted install and roll it forward
// Writes only the manifest's targets (install, recover), the manifest and the pending directory's removal.
// Node builtins only.
//
//   node backlog-install.mjs <snapshot|manifest|discard|install|recover> [--root <dir>] …   (usage: --help)
//   exit 0 = done · 1 = refused, one stderr line each · 2 = usage, an unreadable input or a malformed manifest

import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { sha256, parseBacklog, sourcePrdOf, writeAtomic, within, JIRA_CELL_KEY, splitCells, cleanId } from './backlog-check.mjs';
import { refuseUnlessLocal } from './plan-owner.mjs';
import { contained, parseStage } from './jira-adopt.mjs';

const USAGE = `usage: backlog-install.mjs snapshot --stage <f> --out <file outside the repo> [--root <dir>]
       backlog-install.mjs manifest --stage <f> --originals <snapshot> [--after <json file>] [--root <dir>]
       backlog-install.mjs discard|install|recover [--root <dir>]`;

const LIB = path.dirname(fileURLToPath(import.meta.url));
const PENDING = '.agents/.pending-update';
const MANIFEST = `${PENDING}/manifest.json`;
const METADATA = new Set(['manifest.json', 'mockups.json', 'carry.json', 'adoption-verified.json']);
const ABSENT = 'absent';
const ADOPTION_FILE = '.agents/backlog/adoption.md';
const RECEIPT_DIR = '.agents/backlog/adoption/';
const EPIC_FROM = /^backlog\/E\d+-[^/]+\.md$/;
const RECEIPT_FROM = /^backlog\/adoption\/[^/]+\.md$/;

class Exit extends Error {
  constructor(code, lines) { super(lines[0]); this.code = code; this.lines = lines; }
}
const usage = (msg = USAGE) => { throw new Exit(2, [msg]); };
const refuse = (lines) => { throw new Exit(1, [...new Set([].concat(lines))]); };

function parseArgs(argv) {
  const [cmd, ...rest] = argv;
  const a = { cmd };
  for (let i = 0; i < rest.length; i += 2) {
    const f = rest[i];
    const v = rest[i + 1];
    if (!f.startsWith('--') || v === undefined || v.startsWith('--')) usage();
    const k = f.slice(2);
    if (!['root', 'stage', 'out', 'originals', 'after'].includes(k) || k in a) usage();
    a[k] = v;
  }
  return a;
}

const abs = (root, rel) => path.join(root, rel);
const hashOf = (file) => (fs.existsSync(file) ? sha256(fs.readFileSync(file)) : ABSENT);
const rel = (root, p) => path.relative(root, path.resolve(p)).split(path.sep).join('/');
function readJsonFile(file, what) {
  try { return JSON.parse(fs.readFileSync(file, 'utf8')); } catch { return usage(`${what} ${file} is not readable JSON`); }
}
const sourcePrd = (root) => {
  const md = fs.existsSync(abs(root, '.agents/backlog.md')) ? fs.readFileSync(abs(root, '.agents/backlog.md'), 'utf8') : '';
  return sourcePrdOf(md) ?? 'docs/PRD.md';
};
/** The catalog directory of `.claude/regression.json`, or null. */
function catalogDir(root) {
  const f = abs(root, '.claude/regression.json');
  if (!fs.existsSync(f)) return null;
  try { return JSON.parse(fs.readFileSync(f, 'utf8'))?.catalog?.path ?? null; } catch { return null; }
}
const filesUnder = (dir) => (fs.existsSync(dir) ? fs.readdirSync(dir, { recursive: true }).map(String).filter((n) => fs.statSync(path.join(dir, n)).isFile()) : []);

/** The installed path a candidate file `from` stands for, or null when it has no class. */
function pathOf(root, from) {
  if (from === 'PRD.md') return sourcePrd(root);
  if (from === 'backlog.md') return '.agents/backlog.md';
  if (EPIC_FROM.test(from) || from === 'backlog/adoption.md' || RECEIPT_FROM.test(from)) return `.agents/${from}`;
  if (from.startsWith('regression/')) { const c = catalogDir(root); return c ? `${c.replace(/\/$/, '')}/${from.slice('regression/'.length)}` : null; }
  return null;
}
/** Install order: PRD → Epic files (installs, then removals) → catalog → backlog.md → adoption.md → receipts. */
function rank(t) {
  if (t.from === 'PRD.md') return 0;
  if (EPIC_FROM.test(t.from)) return t.candidate === ABSENT ? 2 : 1;
  if (t.from.startsWith('regression/')) return 3;
  if (t.from === 'backlog.md') return 4;
  if (t.from === 'backlog/adoption.md') return 5;
  return 6;
}
const ordered = (targets) => [...targets].sort((x, y) => rank(x) - rank(y) || (x.from < y.from ? -1 : x.from > y.from ? 1 : 0));

/** The shape problems of a manifest (exit 2 for an unknown class, exit 1 for an incomplete or ambiguous set). */
function checkShape(root, m) {
  if (!m || m.v !== 1 || !Array.isArray(m.targets) || !Array.isArray(m.inputs ?? []) || !Array.isArray(m.after ?? [])) usage('manifest.json is malformed');
  const hex = (h) => h === ABSENT || /^[0-9a-f]{64}$/.test(h);
  for (const t of m.targets) {
    if (typeof t?.path !== 'string' || typeof t?.from !== 'string' || !hex(t.original) || !hex(t.candidate)) usage('manifest.json is malformed');
    if (pathOf(root, t.from) === null) usage(`unknown target ${t.from}`);
    const adoptionTarget = t.path === ADOPTION_FILE || t.path.startsWith(RECEIPT_DIR);
    if (adoptionTarget && !m.adoption) usage('adoption targets need an adoption run');
  }
  const problems = [];
  const seen = new Set();
  for (const t of m.targets) {
    if (seen.has(t.path)) problems.push(`two targets on ${t.path}`);
    seen.add(t.path);
    if (pathOf(root, t.from) !== t.path) problems.push(`target ${t.from} does not map to ${t.path}`);
  }
  if (m.adoption) {
    if (typeof m.adoption.stage !== 'string') usage('manifest.json is malformed');
    const froms = new Set(m.targets.map((t) => t.from));
    const receipt = `backlog/adoption/${path.basename(m.adoption.stage)}`;
    for (const f of ['PRD.md', 'backlog.md', 'backlog/adoption.md', receipt]) if (!froms.has(f)) problems.push(`missing target ${f}`);
    for (const t of m.targets) if (t.candidate === ABSENT) problems.push(`an adoption run removes no file: ${t.path}`);
  }
  if (problems.length) refuse(problems);
}

function readManifest(root) {
  const f = abs(root, MANIFEST);
  if (!fs.existsSync(f)) usage(`no ${MANIFEST}`);
  const m = readJsonFile(f, 'manifest');
  checkShape(root, m);
  return m;
}
const ownerGate = (root, what) => { const r = refuseUnlessLocal(root, what); if (r) refuse(r); };
const inputsChanged = (root, m) => (m.inputs ?? []).filter((i) => hashOf(abs(root, i.path)) !== i.sha256).map((i) => i.path);
const candidateFile = (root, t) => abs(root, `${PENDING}/${t.from}`);
function damaged(root, targets) {
  const bad = targets.filter((t) => hashOf(candidateFile(root, t)) !== t.candidate).map((t) => `damaged candidate: ${t.from}`);
  if (bad.length) refuse(bad);
}
/** Replace `targets` in install order, the owner re-checked before each; then every target equals its candidate. */
function replace(root, m, targets, what) {
  for (const t of ordered(targets)) {
    const why = contained(root, t.path);
    if (why) usage(why);
    ownerGate(root, what);
    const file = abs(root, t.path);
    if (t.candidate === ABSENT) fs.rmSync(file, { force: true });
    else writeAtomic(file, fs.readFileSync(candidateFile(root, t)));
  }
  const off = m.targets.filter((t) => hashOf(abs(root, t.path)) !== t.candidate).map((t) => `target mismatch after install: ${t.path}`);
  if (off.length) refuse(off);
}
function checker(root) {
  const r = spawnSync(process.execPath, [path.join(LIB, 'backlog-check.mjs'), '--root', root], { encoding: 'utf8' });
  if (r.status !== 0) { if (r.stdout) process.stdout.write(r.stdout); refuse(`backlog-check failed after install (exit ${r.status})`); }
}

// ---------------------------------------------------------------------------------------------
// snapshot / manifest / discard
// ---------------------------------------------------------------------------------------------

/** Every installed path an adoption run may replace or read. */
function runFiles(root, stageRel) {
  const epics = filesUnder(abs(root, '.agents/backlog')).filter((n) => /^E\d+-[^/]+\.md$/.test(n)).map((n) => `.agents/backlog/${n}`);
  const c = catalogDir(root);
  const catalog = c ? filesUnder(abs(root, c)).map((n) => `${c.replace(/\/$/, '')}/${n.split(path.sep).join('/')}`) : [];
  return [sourcePrd(root), '.agents/backlog.md', ...epics.sort(), ADOPTION_FILE, stageRel, ...catalog, 'docs/architecture.md'];
}
const stageRelOf = (root, f) => {
  const r = rel(root, f);
  if (!/^\.agents\/backlog\/adoption\/[^/]+\.md$/.test(r)) usage('--stage must be a staging file under .agents/backlog/adoption/');
  return r;
};

function cmdSnapshot(a, root) {
  if (!a.stage || !a.out) usage();
  const stageRel = stageRelOf(root, a.stage);
  const out = path.resolve(a.out);
  let head = out;
  while (!fs.existsSync(head) && path.dirname(head) !== head) head = path.dirname(head);
  if (within(fs.realpathSync.native(root), fs.realpathSync.native(head))) usage('--out must be outside the repository');
  const files = Object.fromEntries(runFiles(root, stageRel).map((p) => [p, hashOf(abs(root, p))]));
  writeAtomic(out, `${JSON.stringify({ v: 1, files }, null, 2)}\n`);
  console.log(`snapshot: ${Object.keys(files).length} file(s) → ${out}`);
}

/** The bindings of one tree: `[{ id, key }]` — Jira cells, adoption.md rows, every receipt's Published rows. */
function bindings(md, adoptionMd, receipts) {
  const out = [];
  if (md) {
    const b = parseBacklog(md);
    for (const x of [...b.epics, ...b.tasks]) { const k = JIRA_CELL_KEY.exec(x.jira ?? '')?.[1]; if (k) out.push({ id: `cell ${x.id}=${k}`, key: k }); }
  }
  if (adoptionMd) {
    const lines = adoptionMd.split('\n');
    const h = lines.findIndex((l) => /^##\s+Adopted rows\s*$/i.test(l));
    if (h !== -1) {
      let i = h + 1;
      while (i < lines.length && !lines[i].trim().startsWith('|')) i += 1;
      for (i += 2; i < lines.length && lines[i].trim().startsWith('|'); i += 1) {
        const c = splitCells(lines[i]).map(cleanId);
        out.push({ id: `adoption ${c[0]}=${c[1]}`, key: c[1] });
      }
    }
  }
  for (const [name, text] of receipts) {
    for (const p of parseStage(text).published) out.push({ id: `published ${name} ${p.key}|${p.id}|${p.row}|${p.dn}`, key: p.key });
  }
  return out;
}
const readOr = (f) => (fs.existsSync(f) ? fs.readFileSync(f, 'utf8') : null);
const receiptsIn = (dir) => filesUnder(dir).filter((n) => n.endsWith('.md') && !n.includes(path.sep)).sort().map((n) => [n, fs.readFileSync(path.join(dir, n), 'utf8')]);

function cmdManifest(a, root) {
  if (!a.stage || !a.originals) usage();
  const stageRel = stageRelOf(root, a.stage);
  const snap = readJsonFile(path.resolve(a.originals), 'snapshot');
  if (snap?.v !== 1 || typeof snap.files !== 'object') usage(`snapshot ${a.originals} is malformed`);
  const after = a.after === undefined ? [] : readJsonFile(path.resolve(a.after), 'after');
  if (!Array.isArray(after)) usage('--after must hold a JSON array');
  const pend = abs(root, PENDING);
  if (!fs.existsSync(pend)) usage(`no ${PENDING}`);
  const verified = readJsonFile(abs(root, `${PENDING}/adoption-verified.json`), 'verified result');
  const froms = filesUnder(pend).map((n) => n.split(path.sep).join('/')).filter((n) => !METADATA.has(n)).sort();
  const problems = [];
  const targets = [];
  for (const from of froms) {
    const p = pathOf(root, from);
    if (p === null) usage(`unknown target ${from}`);
    const original = snap.files[p] ?? ABSENT;
    if (hashOf(abs(root, p)) !== original) problems.push(`${p} changed since Phase 2 — re-run /update-backlog`);
    targets.push({ path: p, from, original, candidate: hashOf(path.join(pend, from)) });
  }
  if (problems.length) refuse(problems);
  if ((snap.files[stageRel] ?? ABSENT) !== verified.stage_sha256) refuse(`${stageRel} changed since verify — re-run /update-backlog`);
  const listed = new Set(targets.map((t) => t.path));
  for (const p of Object.keys(snap.files)) if (/^\.agents\/backlog\/E\d+-[^/]+\.md$/.test(p) && snap.files[p] !== ABSENT && !listed.has(p)) problems.push(`missing target ${p.slice('.agents/'.length)}`);
  const m = {
    v: 1, adoption: { stage: stageRel }, targets,
    inputs: 'docs/architecture.md' in snap.files ? [{ path: 'docs/architecture.md', sha256: snap.files['docs/architecture.md'] }] : [],
    after,
  };
  if (problems.length) refuse(problems);
  checkShape(root, m);

  // Only the verified bindings may change: candidate − installed = expected, installed − candidate = ∅.
  const installed = bindings(readOr(abs(root, '.agents/backlog.md')), readOr(abs(root, ADOPTION_FILE)), receiptsIn(abs(root, RECEIPT_DIR)));
  const cand = bindings(readOr(path.join(pend, 'backlog.md')), readOr(path.join(pend, 'backlog/adoption.md')), receiptsIn(path.join(pend, 'backlog/adoption')));
  const name = path.basename(stageRel);
  const receipt = parseStage(readOr(path.join(pend, 'backlog/adoption', name)) ?? '');
  const expected = new Set();
  for (const v of verified.adopt ?? []) {
    const p = receipt.published.find((x) => x.key === v.key && x.id === v.id && /^E\d+-\d+$/.test(x.row));
    if (!p) continue;
    expected.add(`cell ${p.row}=${v.key}`).add(`adoption ${p.row}=${v.key}`).add(`published ${name} ${p.key}|${p.id}|${p.row}|${p.dn}`);
  }
  const root0 = verified.root ?? {};
  const epic = receipt.published.find((x) => x.key === root0.key && x.id === root0.id && /^E\d+$/.test(x.row));
  if (epic) expected.add(`cell ${epic.row}=${epic.key}`).add(`published ${name} ${epic.key}|${epic.id}|${epic.row}|${epic.dn}`);
  const inst = new Set(installed.map((b) => b.id));
  const candSet = new Set(cand.map((b) => b.id));
  const bad = [
    ...cand.filter((b) => !inst.has(b.id) && !expected.has(b.id)),
    ...installed.filter((b) => !candSet.has(b.id)),
  ].map((b) => `unverified binding change: ${b.key}`);
  const keyOf = (id) => /[ =]([A-Z][A-Z0-9_]*-\d+)/.exec(id.replace(/^published \S+ /, ' '))?.[1] ?? id;
  for (const id of expected) if (!candSet.has(id)) bad.push(`unverified binding change: ${keyOf(id)}`);
  if (bad.length) refuse(bad);
  writeAtomic(abs(root, MANIFEST), `${JSON.stringify(m, null, 2)}\n`);
  console.log(`manifest: ${targets.length} target(s)`);
}

function cmdDiscard(root) {
  const m = readManifest(root);
  if (!m.adoption) refuse('discard needs an adoption run — the command discards this set itself');
  const touched = m.targets.filter((t) => hashOf(abs(root, t.path)) !== t.original).map((t) => `${t.path} is installed — run recover instead`);
  if (touched.length) refuse(touched);
  fs.rmSync(abs(root, PENDING), { recursive: true });
  console.log(`discarded ${PENDING}`);
}

// ---------------------------------------------------------------------------------------------
// install / recover
// ---------------------------------------------------------------------------------------------

function cmdInstall(root) {
  const m = readManifest(root);
  ownerGate(root, 'backlog-install install');
  const changed = m.targets.filter((t) => hashOf(abs(root, t.path)) !== t.original).map((t) => `changed during the run: ${t.path}`);
  if (changed.length) refuse(changed);
  const inputs = inputsChanged(root, m).map((p) => `input changed during the run: ${p}`);
  if (inputs.length) refuse(inputs);
  damaged(root, m.targets);
  replace(root, m, m.targets, 'backlog-install install');
  checker(root);
  console.log(`installed ${m.targets.length} target(s)`);
}

function cmdRecover(root) {
  const m = readManifest(root);
  ownerGate(root, 'backlog-install recover');
  for (const t of m.targets) {
    const file = abs(root, t.path);
    const dir = path.dirname(file);
    if (!fs.existsSync(dir)) continue;
    const own = new RegExp(`^${path.basename(file).replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}\\.tmp\\.\\d+$`);
    for (const n of fs.readdirSync(dir)) if (own.test(n)) fs.rmSync(path.join(dir, n));
  }
  const state = m.targets.map((t) => {
    const h = hashOf(abs(root, t.path));
    if (h === t.original && h === t.candidate) return 'either';
    return h === t.original ? 'original' : h === t.candidate ? 'candidate' : 'unexpected';
  });
  const unexpected = m.targets.filter((_, i) => state[i] === 'unexpected').map((t) => t.path);
  if (unexpected.length) refuse(`unexpected: ${unexpected.join(', ')}`);
  const arch = inputsChanged(root, m).length > 0;
  const tail = arch ? ' — architecture changed: close, then the architecture reconcile' : ' — finish from Phase 8 step 6';
  if (state.every((s) => s !== 'candidate')) {
    if (arch) refuse('architecture changed — discard and re-run /update-backlog');
    console.log('untouched — discard or redo');
    return;
  }
  const pendingTargets = m.targets.filter((_, i) => state[i] === 'original');
  if (!pendingTargets.length) {
    if (!arch) checker(root);
    console.log(`installed${tail}`);
    return;
  }
  damaged(root, pendingTargets);
  ownerGate(root, 'backlog-install recover');
  replace(root, m, pendingTargets, 'backlog-install recover');
  if (!arch) checker(root);
  console.log(`rolled-forward ${pendingTargets.length} target(s)${tail}`);
}

// ---------------------------------------------------------------------------------------------
// CLI
// ---------------------------------------------------------------------------------------------

export function main(argv = process.argv.slice(2)) {
  try {
    if (argv.includes('--help')) usage();
    const a = parseArgs(argv);
    const root = path.resolve(a.root ?? process.cwd());
    if (a.cmd === 'snapshot') cmdSnapshot(a, root);
    else if (a.cmd === 'manifest') cmdManifest(a, root);
    else if (['discard', 'install', 'recover'].includes(a.cmd)) {
      if (a.stage || a.out || a.originals || a.after) usage();
      ({ discard: cmdDiscard, install: cmdInstall, recover: cmdRecover })[a.cmd](root);
    } else usage();
    return 0;
  } catch (err) {
    if (!(err instanceof Exit)) throw err;
    for (const line of err.lines) console.error(`backlog-install: ${line}`);
    return err.code;
  }
}

if (process.argv[1] && fs.realpathSync(process.argv[1]) === fs.realpathSync(fileURLToPath(import.meta.url))) {
  try {
    process.exitCode = main();
  } catch (err) {
    console.error(`backlog-install: ${err.message}`);
    process.exitCode = 1;
  }
}
