// The explore run (regression.md §18): an optional, never-gating lane in which charter agents
// explore the live app around READY scenarios through their own guarded browsers. This script
// owns every mechanical decision — the refusals, the plan (plan.mjs), the production confirmation,
// the environment lock (held by a detached `hold` process for the run's lifetime, the same lock a
// deterministic run takes), which slot and spawn get which batch, whether a result is accepted
// (each planned pair exactly once, only its own batch), whether a FAIL claim was reproduced by a
// fresh spawn, the outcome and the cost block. Agent text is stored only after redaction. It never
// writes a run record, the catalog, a spec or a ticket: `run.mjs status` and the release gate
// never see an explore run.
// Node builtins only — ships to every downstream.
//
//   node .claude/lib/regression/explore.mjs start [<ID>…] [--area C] [--priority P] [--agents <n>] [--env <name>] [--confirm <token>] [--max-minutes <n>] [--root <dir>]
//   node .claude/lib/regression/explore.mjs assign --run <dir> --wave <w> [--root <dir>]
//   node .claude/lib/regression/explore.mjs result --run <dir> --spawn <id> --file <json> [--root <dir>]
//   node .claude/lib/regression/explore.mjs repro --run <dir> [--root <dir>]
//   node .claude/lib/regression/explore.mjs report --run <dir> [--usage <spawn>=<tokens>:<ms>]… [--root <dir>]
//   node .claude/lib/regression/explore.mjs finish --run <dir> [--root <dir>]
//   node .claude/lib/regression/explore.mjs status [--root <dir>]
//   exit 0 ok / COMPLETE · 1 nothing to explore / refused result / wave already assigned · 2 usage / config /
//        invalid catalog / no target · 3 refused (team clone, open run, lock held, confirmation, agents drifted,
//        @playwright/mcp missing or not pinned, run not open or stopped) · 4 INCOMPLETE · 5 BLOCKED/ENV

import fs from 'node:fs';
import path from 'node:path';
import { randomBytes } from 'node:crypto';
import { spawn } from 'node:child_process';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
import { loadForRun, confirmProduction, ensureRunsDir, acquireLock, envLockName, manifestOf, readGuard, newRunDir, guardFacts } from './run.mjs';
import { buildExplorePlan, exploreConfirmationText, printExplorePlan, parseSelection, UsageError } from './plan.mjs';
import { checkAgents } from './agents-gen.mjs';
import { loadConfig, resolveTarget, RUNS_DIR } from './config.mjs';
import { loadCatalog, blockTexts, areaOf, posix } from './catalog.mjs';
import { createLedger, ownerAlive } from './guard.mjs';

const SELF = fileURLToPath(import.meta.url);
const TEMPLATE = fileURLToPath(new URL('../../skills/regression/references/report-template.md', import.meta.url));
const CURRENT = 'explore-current.json';
const EXACT = /^\d+\.\d+\.\d+$/;
const OUTCOMES = ['pass', 'fail', 'blocked', 'not-run'];
const EXIT = { COMPLETE: 0, INCOMPLETE: 4, 'BLOCKED/ENV': 5 };
const NOTES_MAX = 400;
const MAX_MINUTES = 120;
// The stop the holder writes when it releases the environment lock: every slot browser stops with
// it, so no explore traffic outlives the lock. Not an environment block — the report keeps its outcome.
const LOCK_RELEASED = 'explore run ended — environment lock released';
const SLEEPER = new Int32Array(new SharedArrayBuffer(4));
const sleepSync = (ms) => Atomics.wait(SLEEPER, 0, 0, ms);
const now = () => new Date().toISOString();

const readJson = (file) => { try { return JSON.parse(fs.readFileSync(file, 'utf8')); } catch { return null; } };
function writeJson(file, value) {
  const tmp = `${file}.tmp`;
  fs.writeFileSync(tmp, `${JSON.stringify(value, null, 2)}\n`);
  fs.renameSync(tmp, file);
}

class Refusal extends Error {
  constructor(code, message) { super(message); this.code = code; }
}
const refuse = (code, message) => { throw new Refusal(code, message); };

// ---------------------------------------------------------------------------------------------
// Run directory state

/** `{dir, plan, manifest, state, file}` of `--run <dir>`, or a refusal (exit 2). */
function loadRun(root, run) {
  const dir = path.resolve(root, run);
  const file = path.join(dir, 'explore.json');
  const state = readJson(file);
  const plan = readJson(path.join(dir, 'plan.json'));
  const manifest = readJson(path.join(dir, 'manifest.json'));
  if (!state || !plan || !manifest) refuse(2, `explore: ${run} is not an explore run directory`);
  return { dir, file, state, plan, manifest, rel: run };
}

const holderAlive = (dir) => ownerAlive(readJson(path.join(dir, 'hold.json')));
const stopped = (run) => createLedger(run.dir, { nonce: run.manifest.nonce }).stopped();

function requireOpen(run) {
  if (run.state.state !== 'open' || !holderAlive(run.dir)) refuse(3, `refused: the run is not open (${run.state.state}${run.state.state === 'open' ? ', holder gone' : ''})`);
  if (stopped(run)) refuse(3, 'refused: the run is stopped');
}

/** The pairs of a batch as `{id, device}`. */
const batchPairs = (b) => b.pairs.map((id) => ({ id, device: b.device }));
const pairKey = (p) => `${p.id} ${p.device}`;

// ---------------------------------------------------------------------------------------------
// start / hold / finish

/** Why `@playwright/mcp` cannot serve the slots, or null. */
function mcpProblem(root) {
  try { createRequire(path.join(root, 'package.json')).resolve('@playwright/mcp/package.json'); } catch {
    return '@playwright/mcp not installed in the project — npm i -D --save-exact @playwright/mcp@<version>';
  }
  const pkg = readJson(path.join(root, 'package.json')) ?? {};
  const v = pkg.devDependencies?.['@playwright/mcp'] ?? pkg.dependencies?.['@playwright/mcp'];
  return EXACT.test(String(v ?? '')) ? null : '@playwright/mcp must be pinned to an exact version in package.json';
}

/** The open explore run of this checkout (its holder alive), or null. */
function openRunOf(root) {
  const cur = readJson(path.resolve(root, RUNS_DIR, CURRENT));
  if (!cur?.run_dir) return null;
  const dir = path.resolve(root, cur.run_dir);
  return readJson(path.join(dir, 'explore.json'))?.state === 'open' && holderAlive(dir) ? cur : null;
}

function cmdStart(args) {
  const root = path.resolve(args.root);
  const pre = loadForRun(root);
  if (pre.exit !== undefined) return pre.exit;
  const { cfg } = pre;
  const target = resolveTarget(cfg, args.env);
  if (target.error) {
    console.error(`explore: ${target.error}`);
    console.log(`environments: ${target.names.join(', ') || '(none)'}`);
    return 2;
  }
  const open = openRunOf(root);
  if (open) refuse(3, `refused: explore run ${open.run_id} is open — finish it first`);
  const mcp = mcpProblem(root);
  if (mcp) refuse(3, `refused: ${mcp}`);
  const drift = checkAgents(root, cfg);
  if (drift.length) refuse(3, `refused: ${drift[0]} — run agents-gen.mjs write`);
  const plan = buildExplorePlan(root, cfg, target.name, {
    ids: args.ids, areas: args.areas, priorities: args.priorities, agents: args.agents,
  });
  if (plan.catalog_errors) {
    for (const e of plan.catalog_errors) console.error(`${e.file}:${e.line}: ${e.message}`);
    console.error('explore: the catalog is invalid — refusing to explore');
    return 2;
  }
  if (plan.error) { console.error(`explore: ${plan.error}`); return 2; }
  if (!plan.pairs.length) {
    printExplorePlan(plan);
    console.log('explore: nothing to explore');
    return 1;
  }
  let confirmed = false;
  if (plan.kind === 'production') {
    const c = confirmProduction(root, { ...plan, textFn: exploreConfirmationText, summaryFn: printExplorePlan }, args.confirm);
    if (c.exit !== undefined) return c.exit;
    confirmed = true;
  }

  const { runId, dir } = newRunDir(root, `explore-${plan.env}`);
  const rel = posix(path.relative(root, dir));
  writeJson(path.join(dir, 'plan.json'), plan);
  const nonce = randomBytes(16).toString('hex');
  writeJson(path.join(dir, 'manifest.json'), manifestOf(root, plan, dir, runId, nonce, [], { mode: 'explore', explore: { devices: plan.devices } }));
  writeJson(path.join(dir, 'explore.json'), {
    schema: 1, run_id: runId, env: plan.env, kind: plan.kind, base_url: plan.base_url, state: 'opening', started_at: now(),
    plan_digest: plan.digests.plan, confirmed, spawns: [], waves_assigned: [], findings: [], usage: {},
  });
  fs.mkdirSync(path.join(dir, 'slots'));
  fs.mkdirSync(path.join(dir, 'results'));
  const child = spawn(process.execPath, [SELF, 'hold', '--run', rel, '--root', root, '--max-minutes', String(args.max_minutes)], { detached: true, stdio: 'ignore' });
  child.unref();
  for (let waited = 0; waited < 10000; waited += 50) {
    if (fs.existsSync(path.join(dir, 'hold-error.txt'))) {
      const why = fs.readFileSync(path.join(dir, 'hold-error.txt'), 'utf8').trim();
      fs.rmSync(dir, { recursive: true, force: true });
      refuse(3, `refused: ${why}`);
    }
    if (fs.existsSync(path.join(dir, 'hold.json'))) {
      writeJson(path.join(ensureRunsDir(root), CURRENT), { run_dir: rel, run_id: runId });
      printExplorePlan(plan);
      console.log(`run: ${rel}`);
      return 0;
    }
    sleepSync(50);
  }
  try { process.kill(child.pid, 'SIGTERM'); } catch { /* gone */ }
  fs.rmSync(dir, { recursive: true, force: true });
  refuse(3, 'refused: the run holder did not start');
}

/** Internal: hold the environment lock until `finish` or the deadline. */
function cmdHold(args) {
  const root = path.resolve(args.root);
  const run = loadRun(root, args.run);
  const lock = acquireLock(envLockName(run.state.base_url), { pid: process.pid, pgid: null, run_id: run.state.run_id });
  if (lock.error) { fs.writeFileSync(path.join(run.dir, 'hold-error.txt'), `${lock.error}\n`); return 3; }
  const ms = process.env.REGRESSION_EXPLORE_HOLD_MS ? Number(process.env.REGRESSION_EXPLORE_HOLD_MS) : Number(args.max_minutes) * 60000;
  const deadline = Date.now() + ms;
  writeJson(run.file, { ...readJson(run.file), state: 'open' });
  writeJson(path.join(run.dir, 'hold.json'), { pid: process.pid, deadline: new Date(deadline).toISOString() });
  return new Promise((resolve) => {
    let done = false;
    const end = (interrupted) => {
      if (done) return;
      done = true;
      clearInterval(timer);
      if (interrupted) {
        const s = readJson(run.file);
        if (s?.state === 'open') writeJson(run.file, { ...s, state: 'interrupted', interrupted_at: now() });
      }
      createLedger(run.dir, { nonce: run.manifest.nonce }).stop(LOCK_RELEASED);
      try { lock.lock.release(); } catch { /* the lock keeps its token */ }
      resolve(0);
    };
    const timer = setInterval(() => {
      if (fs.existsSync(path.join(run.dir, 'finish'))) end(false);
      else if (Date.now() >= deadline) end(true);
    }, 500);
    process.on('SIGTERM', () => end(true));
  });
}

function cmdFinish(args) {
  const root = path.resolve(args.root);
  const run = loadRun(root, args.run);
  const hold = readJson(path.join(run.dir, 'hold.json'));
  const wasDead = !ownerAlive(hold);
  fs.writeFileSync(path.join(run.dir, 'finish'), `${now()}\n`);
  for (let waited = 0; waited < 5000 && ownerAlive(hold); waited += 50) sleepSync(50);
  if (ownerAlive(hold)) { try { process.kill(hold.pid, 'SIGTERM'); } catch { /* gone */ } }
  const s = readJson(run.file);
  const interrupted = s.interrupted_at ?? (s.state === 'open' && wasDead ? now() : undefined);
  writeJson(run.file, { ...s, state: 'closed', ended_at: s.ended_at ?? now(), ...(interrupted ? { interrupted_at: interrupted } : {}) });
  const curFile = path.resolve(root, RUNS_DIR, CURRENT);
  if (readJson(curFile)?.run_id === s.run_id) fs.rmSync(curFile, { force: true });
  console.log(`finished: ${s.run_id}`);
  return 0;
}

// ---------------------------------------------------------------------------------------------
// assign / repro — the prompts

function promptHeader(run, spawnId, a, task) {
  const p = run.plan;
  return [
    `# Explore assignment — spawn ${spawnId}`,
    '',
    `- run: ${run.state.run_id}`,
    `- spawn: ${spawnId}`,
    `- environment: ${p.env} (${p.kind}) — ${p.base_url}`,
    `- device: ${a.device} (runner project ${a.project})`,
    `- account: ${a.account ? `${a.account} (your browser server signs you in)` : 'anonymous'}`,
    `- task: ${task}`,
    '',
    `Follow your run contract and charters. End with one fenced json block with "spawn": "${spawnId}".`,
    '',
  ];
}

/** The catalog's block texts by id (the verbatim scenario text a prompt carries). */
const catalogTexts = (root) => blockTexts(root, loadCatalog(root, loadConfig(root).config).files);

function cmdAssign(args) {
  const root = path.resolve(args.root);
  const run = loadRun(root, args.run);
  requireOpen(run);
  const w = Number(args.wave);
  if (!(Number.isInteger(w) && w >= 1 && w <= run.plan.waves)) refuse(2, `explore: wave ${args.wave} out of range (1..${run.plan.waves})`);
  const s = run.state;
  if (s.waves_assigned.includes(w)) { console.log(`explore: wave ${w} already assigned`); return 1; }
  const texts = catalogTexts(root);
  run.plan.batches.filter((b) => b.wave === w).forEach((b, i) => {
    const slot = i + 1;
    const spawnId = `s${s.spawns.length + 1}`;
    const a = { spawn: spawnId, kind: 'charter', batch: b.batch, device: b.device, project: b.project, account: b.account };
    const prompt = [
      ...promptHeader(run, spawnId, a, `charter — explore each scenario below on ${b.device}`),
      '## Scenarios',
      '',
      ...b.pairs.map((id) => `${texts.get(id)?.text ?? `### ${id}`}\n`),
    ].join('\n');
    writeJson(path.join(run.dir, 'slots', `${slot}.assign.json`), a);
    fs.writeFileSync(path.join(run.dir, 'slots', `${slot}.prompt.md`), prompt);
    s.spawns.push({ ...a, slot, wave: w, pairs: batchPairs(b), assigned_at: now() });
    console.log(`assign: slot ${slot} · spawn ${spawnId} · batch ${b.batch} · ${b.device} · ${b.account ? `account:${b.account}` : 'anonymous'} · prompt ${run.rel}/slots/${slot}.prompt.md`);
  });
  s.waves_assigned.push(w);
  writeJson(run.file, s);
  return 0;
}

function cmdRepro(args) {
  const root = path.resolve(args.root);
  const run = loadRun(root, args.run);
  requireOpen(run);
  const s = run.state;
  const todo = s.findings.filter((f) => f.kind === 'bug' && !f.repro_spawn);
  if (!todo.length) { console.log('repro: none'); return 0; }
  const texts = catalogTexts(root);
  const taken = [];
  for (const f of todo) {
    if (taken.length >= run.plan.concurrency) break;
    const finder = s.spawns.find((x) => x.spawn === f.found_by);
    if (finder.account && taken.some((t) => t.account === finder.account)) continue;
    const slot = taken.length + 1;
    const spawnId = `s${s.spawns.length + 1}`;
    const a = { spawn: spawnId, kind: 'repro', finding: f.id, batch: finder.batch, device: finder.device, project: finder.project, account: finder.account };
    // The claim only: never what the finder observed, its notes or its spawn.
    const prompt = [
      ...promptHeader(run, spawnId, a, `reproduce claim ${f.id} — follow its steps yourself and report "finding": "${f.id}" with "reproduced" true or false`),
      '## Scenario',
      '',
      `${texts.get(f.pair.id)?.text ?? `### ${f.pair.id}`}\n`,
      `## Claim ${f.id} — ${f.title}`,
      '',
      'Steps:',
      ...f.steps.map((st, i) => `${i + 1}. ${st}`),
      '',
      `Expected: ${f.expected}`,
      '',
    ].join('\n');
    writeJson(path.join(run.dir, 'slots', `${slot}.assign.json`), a);
    fs.writeFileSync(path.join(run.dir, 'slots', `${slot}.prompt.md`), prompt);
    s.spawns.push({ ...a, slot, wave: null, pairs: [f.pair], assigned_at: now() });
    f.repro_spawn = spawnId;
    taken.push(a);
    console.log(`repro: ${f.id} · ${pairKey(f.pair)} · from ${f.found_by} · spawn ${spawnId} · slot ${slot} · prompt ${run.rel}/slots/${slot}.prompt.md`);
  }
  writeJson(run.file, s);
  return 0;
}

// ---------------------------------------------------------------------------------------------
// result

const isStr = (v) => typeof v === 'string';
const isStrList = (v) => Array.isArray(v) && v.every(isStr);

/** Every string of `value` with the environment's redact patterns replaced. */
function redactAll(value, patterns) {
  const res = patterns.map((p) => new RegExp(p, 'g'));
  const walk = (v) => {
    if (isStr(v)) return res.reduce((t, r) => t.replace(r, '‹redacted›'), v);
    if (Array.isArray(v)) return v.map(walk);
    if (v && typeof v === 'object') return Object.fromEntries(Object.entries(v).map(([k, x]) => [k, walk(x)]));
    return v;
  };
  return walk(value);
}

function findingProblem(f) {
  if (!f || typeof f !== 'object') return 'not an object';
  if (!isStr(f.title) || !isStrList(f.steps) || !isStr(f.observed)) return 'needs title, steps[] and observed';
  if (f.kind === 'bug') return isStr(f.expected) ? null : 'a bug needs expected';
  if (f.kind === 'path') return ['read', 'write'].includes(f.effect) ? null : 'a path needs effect read|write';
  return `unknown kind ${f.kind}`;
}

/** The validated charter pairs, or a refusal (exit 1). */
function charterPairs(spawnRec, parsed) {
  if (!Array.isArray(parsed.pairs)) refuse(1, 'refused: the result has no pairs[]');
  const want = new Map(spawnRec.pairs.map((p) => [pairKey(p), p]));
  const seen = new Set();
  for (const p of parsed.pairs) {
    if (!p || !isStr(p.id) || !isStr(p.device)) refuse(1, 'refused: a pair needs id and device');
    const key = pairKey(p);
    if (!want.has(key)) refuse(1, `refused: ${key} is not in batch ${spawnRec.batch}`);
    if (seen.has(key)) refuse(1, `refused: ${key} twice`);
    seen.add(key);
    if (!OUTCOMES.includes(p.outcome)) refuse(1, `refused: ${key}: outcome must be ${OUTCOMES.join('|')}`);
    if (p.notes !== undefined && !isStr(p.notes)) refuse(1, `refused: ${key}: notes must be a string`);
    if (p.findings !== undefined && !Array.isArray(p.findings)) refuse(1, `refused: ${key}: findings must be an array`);
    (p.findings ?? []).forEach((f, i) => {
      const why = findingProblem(f);
      if (why) refuse(1, `refused: ${key}: finding ${i + 1}: ${why}`);
    });
    if (p.outcome === 'fail' && !(p.findings ?? []).some((f) => f.kind === 'bug')) refuse(1, `refused: ${key}: fail without a bug finding`);
  }
  const missing = [...want.keys()].find((k) => !seen.has(k));
  if (missing) refuse(1, `refused: ${missing} missing from the result`);
  // Only the fields the run contract names: a finding never carries a key the script owns (id, repro, …).
  const finding = ({ kind, title, steps, observed, expected, effect }) => ({ kind, title, steps, observed, ...(kind === 'bug' ? { expected } : { effect }) });
  return parsed.pairs.map((p) => ({ id: p.id, device: p.device, outcome: p.outcome, notes: p.notes ?? '', findings: (p.findings ?? []).map(finding) }));
}

function cmdResult(args) {
  const root = path.resolve(args.root);
  const run = loadRun(root, args.run);
  const s = run.state;
  const rec = s.spawns.find((x) => x.spawn === args.spawn);
  if (!rec) refuse(1, `refused: unknown spawn ${args.spawn}`);
  let parsed;
  try { parsed = JSON.parse(fs.readFileSync(path.resolve(root, args.file), 'utf8')); } catch (err) { refuse(1, `refused: the result is not valid JSON (${err.message})`); }
  if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) refuse(1, 'refused: the result must be a JSON object');
  if (parsed.spawn !== args.spawn) refuse(1, `refused: the result names spawn ${parsed.spawn}, not ${args.spawn}`);
  const out = path.join(run.dir, 'results', `${args.spawn}.json`);
  const redact = run.plan.policy?.redact ?? [];

  if ('finding' in parsed) {
    const f = s.findings.find((x) => x.id === parsed.finding);
    if (!f || f.kind !== 'bug') refuse(1, `refused: no bug finding ${parsed.finding}`);
    if (f.found_by === args.spawn) refuse(1, `refused: ${f.id} must be reproduced by a fresh spawn (found by ${f.found_by})`);
    if (rec.kind !== 'repro' || rec.finding !== f.id) refuse(1, `refused: ${args.spawn} is not the reproduction spawn of ${f.id}`);
    if (fs.existsSync(out)) refuse(1, `refused: ${args.spawn} already recorded`);
    if (typeof parsed.reproduced !== 'boolean') refuse(1, 'refused: reproduced must be true or false');
    if (parsed.observed !== undefined && !isStr(parsed.observed)) refuse(1, 'refused: observed must be a string');
    const result = redactAll({ spawn: args.spawn, finding: f.id, reproduced: parsed.reproduced, observed: parsed.observed ?? '' }, redact);
    writeJson(out, result);
    f.repro = { spawn: args.spawn, reproduced: result.reproduced, observed: result.observed };
    rec.recorded_at = now();
    writeJson(run.file, s);
    console.log(`recorded: ${args.spawn} · ${f.id} ${result.reproduced ? 'reproduced' : 'not reproduced'}`);
    return 0;
  }

  if (fs.existsSync(out)) refuse(1, `refused: ${args.spawn} already recorded`);
  if (rec.kind !== 'charter') refuse(1, `refused: ${args.spawn} is a reproduction spawn — its result names a finding`);
  // Redact before the cut, so a secret across the limit never leaves a prefix behind.
  const pairs = redactAll(charterPairs(rec, parsed), redact).map((p) => ({ ...p, notes: p.notes.slice(0, NOTES_MAX) }));
  writeJson(out, { spawn: args.spawn, pairs });
  for (const p of pairs) {
    for (const f of p.findings) {
      const n = s.findings.filter((x) => x.kind === f.kind).length + 1;
      s.findings.push({ ...f, id: `${f.kind === 'bug' ? 'F' : 'P'}${n}`, pair: { id: p.id, device: p.device }, found_by: args.spawn });
    }
  }
  rec.recorded_at = now();
  writeJson(run.file, s);
  console.log(`recorded: ${args.spawn} · ${pairs.length} pairs`);
  return 0;
}

// ---------------------------------------------------------------------------------------------
// report

/** A path finding as a draft catalog block — for a human; never written to the catalog. */
function candidateBlock(f) {
  return [
    `### ${areaOf(f.pair.id)}-??? — ${f.title}`,
    `- **Priority:** P2 · **Viewport:** ${f.pair.device} · **Status:** READY · **Effect:** ${f.effect}`,
    `- **Goal:** ${f.title}`,
    '- **Steps:**',
    ...f.steps.map((st, i) => `  ${i + 1}. ${st}`),
    `- **Expected:** ${f.observed}`,
    '- **Source:** live · **Spec:** —',
  ].join('\n');
}

function parseUsage(list) {
  const out = {};
  for (const u of list) {
    const m = /^(s\d+)=(\d+):(\d+)$/.exec(u);
    if (!m) throw new UsageError(`--usage needs <spawn>=<tokens>:<ms>, got ${u}`);
    out[m[1]] = { tokens: Number(m[2]), duration_ms: Number(m[3]) };
  }
  return out;
}

export function buildReport(run) {
  const s = run.state;
  const guard = readGuard(run.dir, run.manifest.nonce, []);
  const facts = guardFacts(guard, run.plan);
  const { stop } = facts;
  // The holder's own stop at the lock release ends the browsing; it is no environment block.
  const blocking = stop && stop.reason !== LOCK_RELEASED;
  const results = new Map();
  for (const sp of s.spawns.filter((x) => x.kind === 'charter')) {
    const r = readJson(path.join(run.dir, 'results', `${sp.spawn}.json`));
    for (const p of r?.pairs ?? []) results.set(pairKey(p), { ...p, spawn: sp.spawn });
  }
  const assigned = new Map(s.spawns.filter((x) => x.kind === 'charter').flatMap((sp) => sp.pairs.map((p) => [pairKey(p), sp.spawn])));
  const pairs = run.plan.pairs.map((p) => {
    const key = pairKey(p);
    const base = { id: p.id, device: p.device, project: p.project, batch: run.plan.batches.find((b) => b.device === p.device && b.pairs.includes(p.id))?.batch ?? null };
    const r = results.get(key);
    if (r) return { ...base, spawn: r.spawn, outcome: r.outcome, notes: r.notes, not_run: null };
    const why = blocking ? 'stopped' : assigned.has(key) ? 'agent result missing' : 'not assigned';
    return { ...base, spawn: assigned.get(key) ?? null, outcome: null, notes: '', not_run: why };
  });

  const bugs = s.findings.filter((f) => f.kind === 'bug').map((f) => ({
    id: f.id, pair: f.pair, title: f.title, steps: f.steps, expected: f.expected, observed: f.observed, found_by: f.found_by,
    reproduced_by: f.repro?.reproduced && f.repro.spawn !== f.found_by ? f.repro.spawn : null, reproduced_observed: f.repro?.observed ?? null,
  }));
  const holderDead = s.state === 'open' && !holderAlive(run.dir);
  const interrupted = Boolean(s.interrupted_at) || s.state === 'interrupted' || holderDead || s.state === 'opening';
  const sessionGap = run.plan.kind === 'production' && guard.session.length > 0;
  const outcome = blocking || sessionGap ? 'BLOCKED/ENV' : pairs.some((p) => p.not_run) || interrupted ? 'INCOMPLETE' : 'COMPLETE';
  const ended = s.ended_at ?? now();
  const spawns = s.spawns.map((sp) => ({ spawn: sp.spawn, tokens: s.usage[sp.spawn]?.tokens ?? null, duration_ms: s.usage[sp.spawn]?.duration_ms ?? null }));
  const blockedBy = guard.blocked.reduce((acc, e) => { acc[e.reason] = (acc[e.reason] ?? 0) + 1; return acc; }, {});
  return {
    schema: 1, run_id: s.run_id, env: s.env, kind: s.kind, base_url: s.base_url, plan_digest: s.plan_digest,
    started_at: s.started_at, ended_at: s.ended_at ?? null, state: s.state, interrupted, outcome,
    pairs, not_run: run.plan.not_run,
    bug_candidates: bugs.filter((b) => b.reproduced_by),
    unconfirmed: bugs.filter((b) => !b.reproduced_by),
    scenario_candidates: s.findings.filter((f) => f.kind === 'path').map((f) => ({ id: f.id, pair: f.pair, title: f.title, found_by: f.found_by, block: candidateBlock(f) })),
    guard: {
      blocked: blockedBy, budget: facts.budget,
      stop, session: guard.session,
    },
    cost: {
      spawns, total_tokens: spawns.reduce((n, x) => n + (x.tokens ?? 0), 0),
      total_duration_ms: spawns.reduce((n, x) => n + (x.duration_ms ?? 0), 0),
      complete: spawns.every((x) => x.tokens !== null), wall_ms: Math.max(0, Date.parse(ended) - Date.parse(s.started_at)),
    },
  };
}

function claimText(b, reproduced) {
  return [
    `### ${b.id} — ${b.title} (${pairKey(b.pair)}, found by ${b.found_by})`,
    '',
    ...b.steps.map((st, i) => `${i + 1}. ${st}`),
    '',
    `- Expected: ${b.expected}`,
    `- Observed by the finder: ${b.observed}`,
    ...(reproduced ? [`- Observed by the reproducer (${b.reproduced_by}): ${b.reproduced_observed}`] : []),
  ].join('\n');
}

export function renderReport(rep) {
  const template = fs.readFileSync(TEMPLATE, 'utf8').replace(/^<!--[\s\S]*?-->\n/, '');
  const g = rep.guard;
  const blocked = Object.entries(g.blocked);
  const values = {
    run_id: rep.run_id, env: rep.env, kind: rep.kind, base_url: rep.base_url, plan_digest: rep.plan_digest,
    started_at: rep.started_at, ended_at: rep.ended_at ?? 'not finished', interrupted: rep.interrupted ? 'yes' : 'no', outcome: rep.outcome,
    pairs: rep.pairs.map((p) => `| ${p.id} | ${p.device} | ${p.project} | ${p.spawn ?? '—'} | ${p.not_run ? `not run — ${p.not_run}` : p.outcome} |`).join('\n'),
    not_run: rep.not_run.length ? rep.not_run.map((n) => `${n.id} (${n.filter}: ${n.reason})`).join(' · ') : 'none',
    bug_candidates: rep.bug_candidates.length ? rep.bug_candidates.map((b) => claimText(b, true)).join('\n\n') : 'none',
    unconfirmed: rep.unconfirmed.length ? rep.unconfirmed.map((b) => claimText(b, false)).join('\n\n') : 'none',
    scenario_candidates: rep.scenario_candidates.length ? rep.scenario_candidates.map((c) => `${c.id} (${pairKey(c.pair)}, found by ${c.found_by}):\n\n\`\`\`markdown\n${c.block}\n\`\`\``).join('\n\n') : 'none',
    guard: [
      `- Blocked requests: ${blocked.length ? blocked.map(([r, n]) => `${r} ${n}`).join(' · ') : 'none'}`,
      `- Budget: reserved ${g.budget.reserved} of ${g.budget.ceiling ?? 'no ceiling'}`,
      `- Stop: ${g.stop ? g.stop.reason : 'none'}`,
      ...(g.session.length ? [`- Sign-in: ${g.session.join(' · ')}`] : []),
    ].join('\n'),
    cost: [
      '| Spawn | Tokens | Duration (ms) |',
      '|---|---|---|',
      ...rep.cost.spawns.map((x) => `| ${x.spawn} | ${x.tokens ?? 'unknown'} | ${x.duration_ms ?? 'unknown'} |`),
      '',
      `- Total tokens (known): ${rep.cost.total_tokens} · agent time ${rep.cost.total_duration_ms} ms · complete: ${rep.cost.complete ? 'yes' : 'no'}`,
      `- Wall time: ${rep.cost.wall_ms} ms`,
    ].join('\n'),
  };
  return template.replace(/\{\{(\w+)\}\}/g, (m, k) => (Object.hasOwn(values, k) ? String(values[k]) : m));
}

function cmdReport(args) {
  const root = path.resolve(args.root);
  const run = loadRun(root, args.run);
  run.state.usage = { ...(run.state.usage ?? {}), ...args.usage };
  writeJson(run.file, run.state);
  const rep = buildReport(run);
  writeJson(path.join(run.dir, 'report.json'), rep);
  const md = path.join(run.dir, 'report.md');
  fs.writeFileSync(`${md}.tmp`, renderReport(rep));
  fs.renameSync(`${md}.tmp`, md);
  console.log(`outcome: ${rep.outcome}`);
  console.log(`report: ${run.rel}/report.md`);
  return EXIT[rep.outcome];
}

function cmdStatus(args) {
  const root = path.resolve(args.root);
  const runs = path.resolve(root, RUNS_DIR);
  const newest = new Map();
  if (fs.existsSync(runs)) {
    for (const d of fs.readdirSync(runs, { withFileTypes: true })) {
      if (!d.isDirectory() || !d.name.startsWith('explore-')) continue;
      const s = readJson(path.join(runs, d.name, 'explore.json'));
      if (!s?.env) continue;
      const prev = newest.get(s.env);
      if (!prev || String(s.started_at) > String(prev.s.started_at)) newest.set(s.env, { s, rep: readJson(path.join(runs, d.name, 'report.json')) });
    }
  }
  if (!newest.size) console.log('no explore run on this machine');
  for (const [env, { s, rep }] of [...newest].sort()) console.log(`${env} explore ${rep?.outcome ?? s.state} ${s.run_id}`);
  return 0;
}

// ---------------------------------------------------------------------------------------------
// CLI

const USAGE = [
  'usage: node .claude/lib/regression/explore.mjs start [<ID>…] [--area C] [--priority P] [--agents <n>] [--env <name>] [--confirm <token>] [--max-minutes <n>] [--root <dir>]',
  '       node .claude/lib/regression/explore.mjs assign --run <dir> --wave <w> [--root <dir>]',
  '       node .claude/lib/regression/explore.mjs result --run <dir> --spawn <id> --file <json> [--root <dir>]',
  '       node .claude/lib/regression/explore.mjs repro|finish --run <dir> [--root <dir>]',
  '       node .claude/lib/regression/explore.mjs report --run <dir> [--usage <spawn>=<tokens>:<ms>]… [--root <dir>]',
  '       node .claude/lib/regression/explore.mjs status [--root <dir>]',
].join('\n');

const FLAGS = {
  hold: ['--run', '--max-minutes'], assign: ['--run', '--wave'], result: ['--run', '--spawn', '--file'],
  repro: ['--run'], report: ['--run', '--usage'], finish: ['--run'], status: [],
};
const COMMANDS = { start: cmdStart, hold: cmdHold, assign: cmdAssign, result: cmdResult, repro: cmdRepro, report: cmdReport, finish: cmdFinish, status: cmdStatus };

function parseArgs(argv) {
  const [cmd, ...rest] = argv;
  if (!Object.hasOwn(COMMANDS, cmd ?? '')) throw new UsageError(cmd ? `unknown command ${cmd}` : 'a command is required');
  if (cmd === 'start') {
    const args = { cmd, ...parseSelection(rest, ['--confirm', '--max-minutes']) };
    args.max_minutes = Number(args.max_minutes ?? MAX_MINUTES);
    if (!(Number.isInteger(args.max_minutes) && args.max_minutes > 0 && args.max_minutes <= 1440)) throw new UsageError('--max-minutes needs a whole number of minutes from 1 to 1440');
    return args;
  }
  const args = { cmd, root: process.cwd(), usage: [] };
  const flags = [...FLAGS[cmd], '--root'];
  const keyOf = (flag) => flag.slice(2).replace(/-/g, '_');
  for (let i = 0; i < rest.length; i += 1) {
    const a = rest[i];
    if (!flags.includes(a) || i + 1 >= rest.length) throw new UsageError(`unknown argument ${a}`);
    const v = rest[++i];
    if (a === '--usage') args.usage.push(v);
    else args[keyOf(a)] = v;
  }
  const missing = FLAGS[cmd].filter((f) => f !== '--usage').find((f) => args[keyOf(f)] === undefined);
  if (missing) throw new UsageError(`${cmd} needs ${missing}`);
  args.usage = parseUsage(args.usage);
  return args;
}

export async function main(argv = process.argv.slice(2)) {
  let args;
  try { args = parseArgs(argv); } catch (err) {
    if (!(err instanceof UsageError)) throw err;
    console.error(`explore: ${err.message}\n${USAGE}`);
    return 2;
  }
  try {
    return await COMMANDS[args.cmd](args);
  } catch (err) {
    if (err instanceof Refusal) {
      console.error(err.message);
      return err.code;
    }
    throw err;
  }
}

if (process.argv[1] && path.resolve(process.argv[1]) === SELF) {
  try {
    process.exitCode = await main();
  } catch (err) {
    console.error(`explore: ${err.message}`);
    process.exitCode = 2;
  }
}
