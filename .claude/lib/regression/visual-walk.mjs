// The look of a runtime walk: the screens a plan's `## RUNTIME WALK` names, captured on the base
// revision's slot and compared on the head's, through the project's adopted visual runner
// (`visual.command` with the copied `visual.config` / `visual.spec`, `renderTarget`, the lane's
// tolerance and masks). Each pass is reconciled with the runner report, the guard events and the
// renderer fingerprints (`classifyPass`, `fingerprintDiff`) before a pixel outcome is read.
// Contract: .agents/reference/regression.md §13 and .agents/reference/runtime-smoke.md → The walk.
//
// Why it may run in a team clone, unlike run.mjs: it targets only a loopback slot URL with an
// explicit port (one reserved env-pool slot, exact origin enforced by the guard's `policy.origins`),
// writes no baselines, no index and no run record under .agents/regression/runs, never reads
// `environments`, and holds the regression checkout lock while it runs.
// Node builtins and the lane's own modules only.
//
//   node .claude/lib/regression/visual-walk.mjs key --base <sha> --walk <w> [--root <dir>]
//   node .claude/lib/regression/visual-walk.mjs capture --url <slot url> --walk <w> --out <dir> --slot <n> [--qa-env <f>] [--root <dir>]
//   node .claude/lib/regression/visual-walk.mjs compare --url <slot url> --walk <w> --out <dir> --results <dir> --slot <n> [--qa-env <f>] [--root <dir>]
//
// Case ids are fixed: screen S<n> renders as target `walk-s<n>` on every `runner.devices` project.
// exit: 0 done · 2 usage · 3 `SKIPPED — <reason>` · 5 regression checkout lock held

import fs from 'node:fs';
import path from 'node:path';
import { randomBytes } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { loadConfig, visualSettings, runnerDevices } from './config.mjs';
import { classifyPass, readEvidence, readVisualReport, fingerprintDiff } from './visual.mjs';
import { createLedger } from './guard.mjs';
import { canonicalJson, digestJson, expandTargets } from './policy.mjs';
import { runPass, acquireLock, checkoutLockName } from './run.mjs';

class UsageError extends Error {}
class Stop extends Error {
  constructor(code, line) { super(line); this.code = code; }
}

const out = (line) => process.stdout.write(`${line}\n`);
const readJson = (file) => { try { return JSON.parse(fs.readFileSync(file, 'utf8')); } catch { return null; } };
const writeJson = (file, value) => { fs.mkdirSync(path.dirname(file), { recursive: true }); fs.writeFileSync(file, `${JSON.stringify(value, null, 2)}\n`); };
const caseKey = (c) => `${c.id}/${c.project}`;

function loadWalk(file) {
  const w = readJson(file);
  if (!w || w.schema !== 1 || !Array.isArray(w.entries)) throw new Stop(3, `SKIPPED — walk file unreadable: ${file}`);
  return w;
}
const screensOf = (walk) => walk.entries.filter((e) => e.kind === 'screen');
const targetId = (screen) => `walk-${screen.id.toLowerCase()}`;

/** The lane settings, or Stop(3) when the visual lane is not adopted. */
function lane(root) {
  const loaded = loadConfig(root);
  const cfg = loaded.adopted ? loaded.config : null;
  const v = cfg?.visual;
  if (!v || !v.config || !v.spec || !v.command) throw new Stop(3, 'SKIPPED — visual lane not adopted (/setup:regression --visual)');
  return { cfg, s: visualSettings(cfg) };
}

function cmdKey(a) {
  need(a, 'base', 'walk');
  const root = path.resolve(a.root ?? process.cwd());
  const walk = loadWalk(a.walk);
  const { s } = lane(root);
  const pick = ['config', 'spec', 'command', 'tolerance', 'mask', 'max_mask_ratio', 'timezone'];
  const doc = {
    base: a.base,
    screens: screensOf(walk).map((e) => ({ id: e.id, path: e.path, changed: e.changed ?? null })),
    lane: Object.fromEntries(pick.map((k) => [k, s[k] ?? null])),
  };
  out(digestJson(doc).slice(0, 16));
  return 0;
}

/** A loopback slot URL with an explicit port, else Stop(3). */
function slotOrigin(url) {
  let u;
  try { u = new URL(url); } catch { throw new Stop(3, 'SKIPPED — not a loopback slot URL'); }
  const loopback = ['localhost', '127.0.0.1', '[::1]'].includes(u.hostname);
  if (!['http:', 'https:'].includes(u.protocol) || !loopback || !u.port) throw new Stop(3, 'SKIPPED — not a loopback slot URL');
  return u.origin;
}

/** The checks both passes make before anything runs (URL, lane, report — in that order), else Stop(3). */
function prepare(a) {
  const root = path.resolve(a.root ?? process.cwd());
  const origin = slotOrigin(a.url);
  const { cfg, s } = lane(root);
  const reportFile = path.resolve(root, s.report);
  if (spawnSync('git', ['-C', root, 'check-ignore', '-q', reportFile]).status !== 0) throw new Stop(3, `SKIPPED — visual report ${s.report} is committable`);
  return { root, origin, cfg, s, reportFile, walk: loadWalk(a.walk), outDir: path.resolve(a.out), slot: String(a.slot) };
}

/** One visual pass over the walk's screens under the regression checkout lock; the project report is kept aside and restored. */
async function runLook(a, ctx, pass) {
  const { root, origin, cfg, s, reportFile, walk, outDir } = ctx;
  const lock = acquireLock(checkoutLockName(root), { pid: process.pid, pgid: null, run_id: `walk-${pass}` });
  if (lock.error) throw new Stop(5, 'SKIPPED — regression checkout lock held');
  const pdir = path.join(outDir, pass);
  const kept = path.join(pdir, 'project-report.json.keep');
  let moved = false;
  try {
    fs.mkdirSync(pdir, { recursive: true });
    if (fs.existsSync(reportFile)) { fs.renameSync(reportFile, kept); moved = true; }
    const devices = Object.keys(runnerDevices(cfg));
    const targets = screensOf(walk).map((e) => ({
      id: targetId(e), source: 'routes', title: e.path, file: `${targetId(e)}.png`, url: new URL(e.path, a.url).href, devices,
      full_page: false, mask: [], wait_for: null, ready: null, error: null, ...(e.changed ? { changed: e.changed } : {}),
    }));
    const { cases } = expandTargets(cfg, targets);
    const snapshot = pass === 'capture' ? path.join(outDir, 'capture', 'snapshots') : path.join(pdir, 'expected');
    if (pass === 'compare') {
      fs.rmSync(snapshot, { recursive: true, force: true });
      fs.cpSync(path.join(outDir, 'capture', 'snapshots'), snapshot, { recursive: true });
    } else fs.mkdirSync(snapshot, { recursive: true });
    const nonce = randomBytes(8).toString('hex');
    const qaEnv = a['qa-env'] ? readJson(a['qa-env']) : null;
    const manifest = {
      run_id: `walk-${pass}-${new Date().toISOString().replace(/[-:.]/g, '')}`, nonce, env: 'walk', kind: 'test', base_url: origin, mode: 'visual',
      workers: 1, pacing: {}, consent: {}, selection: cases,
      policy: { hosts: Array.isArray(qaEnv?.runtime_walk?.asset_hosts) ? qaEnv.runtime_walk.asset_hosts : [], origins: [origin] },
      run_dir: pdir, accounts: [], root,
      visual: {
        pass, repeat_each: 1, targets, tolerance: s.tolerance, mask: s.mask, max_mask_ratio: s.max_mask_ratio, timezone: s.timezone,
        policy: 'block', snapshot_dir: snapshot, output_dir: path.join(pdir, 'output'),
        config_dir: path.dirname(path.resolve(root, s.config)), spec_abs: path.resolve(root, s.spec),
      },
    };
    const r = await runPass({
      root, plan: { env: 'walk', kind: 'test', base_url: origin }, manifest, manifestFile: path.join(pdir, 'manifest.json'),
      command: s.command, reportFile, locks: [lock.lock],
    });
    const evidence = readEvidence(pdir, nonce);
    const classified = classifyPass({ pass, cases, repeat: 1, evidence, report: readVisualReport(reportFile), events: createLedger(pdir, { nonce }).events() });
    const boxes = {};
    for (const e of evidence) if (e.kind === 'outcome' && e.pass === pass) boxes[caseKey(e)] = e.changed_box ?? null;
    return { cases, r, classified, boxes };
  } finally {
    fs.rmSync(reportFile, { force: true });
    if (moved) fs.renameSync(kept, reportFile);
    try { lock.lock.release(); } catch { /* the lock holds its token */ }
  }
}

async function cmdCapture(a) {
  need(a, 'url', 'walk', 'out', 'slot');
  const ctx = prepare(a);
  const { cases, r, classified, boxes } = await runLook(a, ctx, 'capture');
  const complete = !r.runner.signal && classified.report_valid && !classified.interrupted && !classified.guard_red.length
    && !classified.renderer_conflicts.length && cases.length > 0
    && [...classified.results.values()].every((x) => x.reps.every((rep) => rep.outcome === 'captured' && rep.attested));
  writeJson(path.join(ctx.outDir, 'capture.json'), { schema: 1, complete, slot: ctx.slot, renderers: classified.renderers, boxes, at: new Date().toISOString() });
  out(`capture: ${complete ? 'complete' : 'incomplete'} — ${cases.length} cases on slot ${ctx.slot}`);
  return 0;
}

/** The compare pass; screens it cannot compare get a result file naming the reason. */
async function cmdCompare(a) {
  need(a, 'url', 'walk', 'out', 'slot', 'results');
  const ctx = prepare(a);
  const { walk, outDir, slot } = ctx;
  const skipAll = (reason) => {
    for (const e of screensOf(walk)) writeJson(path.join(a.results, `${e.id}.json`), { schema: 1, walk: walk.id, key: e.id, skipped: reason });
    return new Stop(3, `SKIPPED — ${reason}`);
  };
  const capture = readJson(path.join(outDir, 'capture.json'));
  if (!capture || capture.complete !== true) throw skipAll('base capture incomplete');
  if (String(capture.slot) !== slot) throw skipAll(`base captured on slot ${capture.slot}, head on slot ${slot}`);
  const { r, classified, boxes } = await runLook(a, ctx, 'compare');
  // A pixel outcome counts only from a sound pass — the same reasons the capture's `complete` checks.
  const unsound = r.runner.signal ? `visual runner ended by ${r.runner.signal}`
    : !classified.report_valid ? 'visual report missing or unparseable'
      : classified.interrupted ? 'visual pass interrupted' : null;
  for (const e of screensOf(walk)) {
    const devicesOut = {};
    for (const { case: c, reps } of [...classified.results.values()].filter((x) => x.case.id === targetId(e))) {
      const rep = reps[0] ?? { outcome: 'error', reason: 'no outcome' };
      const fp = fingerprintDiff(capture.renderers?.[c.project], classified.renderers[c.project]);
      const before = capture.boxes?.[caseKey(c)] ?? null;
      const now = boxes[caseKey(c)] ?? null;
      let d;
      if (unsound) d = { outcome: 'not-comparable', reason: unsound };
      else if (classified.renderer_conflicts.includes(c.project)) d = { outcome: 'not-comparable', reason: `renderer differs between workers of ${c.project}` };
      else if (rep.outcome === 'error' || rep.outcome === 'missing') d = { outcome: rep.outcome, reason: rep.reason ?? rep.outcome };
      else if (!rep.attested) d = { outcome: 'not-comparable', reason: 'guard not attested' };
      else if (fp.length) d = { outcome: 'not-comparable', reason: `renderer differs: ${fp.join(', ')}` };
      else if (e.changed && (!before || !now || canonicalJson(before) !== canonicalJson(now))) d = { outcome: 'not-comparable', reason: 'planned-change container moved' };
      else d = { outcome: rep.outcome, reason: rep.reason ?? null, diff: rep.diff ?? null, diff_pixels: rep.diff_pixels ?? null };
      devicesOut[c.project] = d;
    }
    writeJson(path.join(a.results, `${e.id}.json`), { schema: 1, walk: walk.id, key: e.id, devices: devicesOut });
  }
  out(`compare: ${screensOf(walk).length} screens on slot ${slot}`);
  return 0;
}

// ---------------------------------------------------------------------------------------------
// CLI

function need(a, ...keys) {
  for (const k of keys) if (a[k] === undefined) throw new UsageError(`${a.cmd} needs --${k}`);
}

const COMMANDS = { key: cmdKey, capture: cmdCapture, compare: cmdCompare };
const FLAGS = ['base', 'walk', 'root', 'url', 'out', 'results', 'slot', 'qa-env'];

function parseArgs(argv) {
  const [cmd, ...rest] = argv;
  if (!Object.hasOwn(COMMANDS, cmd ?? '')) throw new UsageError(cmd ? `unknown command ${cmd}` : 'a command is required');
  const a = { cmd };
  for (let i = 0; i < rest.length; i += 1) {
    const flag = rest[i].startsWith('--') ? rest[i].slice(2) : null;
    if (!flag || !FLAGS.includes(flag)) throw new UsageError(`unknown argument ${rest[i]}`);
    if (i + 1 >= rest.length) throw new UsageError(`--${flag} needs a value`);
    a[flag] = rest[++i];
  }
  return a;
}

export async function main(argv = process.argv.slice(2)) {
  try {
    const a = parseArgs(argv);
    return await COMMANDS[a.cmd](a);
  } catch (err) {
    if (err instanceof UsageError) {
      process.stderr.write(`usage: visual-walk.mjs ${err.message} — see the header of ${fileURLToPath(import.meta.url)}\n`);
      return 2;
    }
    if (err instanceof Stop) { out(err.message); return err.code; }
    throw err;
  }
}

const self = (p) => { try { return fs.realpathSync(p); } catch { return path.resolve(p); } };
if (process.argv[1] && self(process.argv[1]) === self(fileURLToPath(import.meta.url))) {
  try {
    process.exitCode = await main();
  } catch (err) {
    process.stderr.write(`visual-walk: ${err.message}\n`);
    process.exitCode = 2;
  }
}
