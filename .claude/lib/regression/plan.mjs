// The plan of an explore run (regression.md §18): which (scenario, device) pairs the charter agents
// explore, in which batch and wave, and why every other candidate is `not run — <filter>: <reason>`
// (readiness → lane → policy → device; an explicit id never waives a filter). Pure: the same config,
// catalog and arguments always give the same plan and digest — no time, no random value. The
// production confirmation text of the lane. Read-only CLI (a dry run: never a token, never a lock,
// works in a team clone); explore.mjs builds the same plan for its run.
// Node builtins only — ships to every downstream.
//
//   node .claude/lib/regression/plan.mjs plan [<ID>…] [--area C[,C]] [--priority P0[,P1]] [--agents <n>] [--env <name>] [--json] [--root <dir>]
//   exit 0 = at least one pair (or not adopted) · 1 = zero pairs · 2 = usage / config / invalid catalog / unknown id / no target

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { CONFIG_PATH, loadConfig, resolveTarget, exploreSettings, PRIORITIES, VISUAL_DEVICES } from './config.mjs';
import { loadCatalog, validateCatalog, statusOf, specOf, needsKeys, areaOf, accountOf } from './catalog.mjs';
import { targetOf, exclusionReason, viewportProjects, digestJson, digestFiles, sha256, confirmationText } from './policy.mjs';

/**
 * Waves filled greedily in batch order: a batch goes to the first wave with fewer than
 * `concurrency` batches and no batch of the same account (anonymous batches never conflict).
 */
function assignWaves(batches, concurrency) {
  const waves = [];
  for (const b of batches) {
    let w = waves.findIndex((wave) => wave.length < concurrency && (b.account === null || !wave.some((x) => x.account === b.account)));
    if (w === -1) { waves.push([]); w = waves.length - 1; }
    waves[w].push(b);
    b.wave = w + 1;
  }
  return waves.length;
}

/**
 * The explore plan, or `{error}` / `{catalog_errors}`. Pairs `{id, title, device, project, effect,
 * needs, account}`; batches `{batch, wave, device, project, account, pairs: [ids]}`; `not_run`
 * `[{id, filter, reason}]` (`device` added for a device-only filter).
 */
export function buildExplorePlan(root, cfg, envName, { ids: listed = [], areas = [], priorities = null, agents = null } = {}) {
  const ids = [...new Set(listed)];
  const t = targetOf(root, cfg, envName);
  if (t.error) return { error: t.error };
  const { policy, budget } = t;
  const s = exploreSettings(cfg);
  const { settings, files, blocks } = loadCatalog(root, cfg);
  const catalogErrors = validateCatalog(blocks, settings);
  if (catalogErrors.length) return { catalog_errors: catalogErrors };
  const unknown = ids.find((id) => !blocks.some((b) => b.id === id));
  if (unknown) return { error: `unknown scenario ${unknown}` };
  const unknownArea = areas.find((a) => !blocks.some((b) => areaOf(b.id) === a) && !Object.hasOwn(settings.areas, a));
  if (unknownArea) return { error: `unknown area ${unknownArea}` };

  const wanted = priorities ?? PRIORITIES;
  const explicit = ids.length > 0;
  const candidates = explicit ? ids.map((id) => blocks.find((b) => b.id === id))
    : areas.length ? blocks.filter((b) => areas.includes(areaOf(b.id))) : blocks;
  const pairs = [];
  const notRun = [];
  const counted = { ready_without_spec: 0, blocked: 0, dropped: 0 };
  for (const b of candidates) {
    const [, status] = statusOf(b);
    if (status !== 'READY') {
      if (explicit) notRun.push({ id: b.id, filter: 'readiness', reason: b.fields.Status?.value ?? '' });
      else if (status === 'BLOCKED') counted.blocked += 1;
      else counted.dropped += 1;
      continue;
    }
    if (specOf(b) === null) counted.ready_without_spec += 1;
    const priority = b.fields.Priority?.value;
    const needs = needsKeys(b.fields.Needs?.value);
    const accounts = needs.filter((k) => k.startsWith('account:'));
    if (!wanted.includes(priority)) { notRun.push({ id: b.id, filter: 'lane', reason: `priority ${priority} not in ${wanted.join(',')}` }); continue; }
    if (accounts.length > 1) { notRun.push({ id: b.id, filter: 'lane', reason: 'more than one account' }); continue; }
    const effect = b.fields.Effect?.value ?? 'read';
    // The same scenario object buildPlan judges (policy.mjs).
    const reason = exclusionReason({ id: b.id, title: b.title, effect, needs }, policy, envName);
    if (reason) { notRun.push({ id: b.id, filter: 'policy', reason }); continue; }
    for (const { device, project } of viewportProjects(cfg, b.fields.Viewport?.value)) {
      if (project === null || !s.devices[device]) { notRun.push({ id: b.id, filter: 'lane', reason: `no device ${device}`, device }); continue; }
      pairs.push({ id: b.id, title: b.title, device, project, effect, needs, account: accountOf(needs) });
    }
  }
  pairs.sort((a, b) => (a.id < b.id ? -1 : a.id > b.id ? 1 : VISUAL_DEVICES.indexOf(a.device) - VISUAL_DEVICES.indexOf(b.device)));

  const groups = [];
  for (const p of pairs) {
    let g = groups.find((x) => x.device === p.device && x.account === p.account);
    if (!g) { g = { device: p.device, project: p.project, account: p.account, pairs: [] }; groups.push(g); }
    g.pairs.push(p.id);
  }
  const batches = [];
  for (const g of groups) {
    for (let i = 0; i < g.pairs.length; i += s.batch_size) {
      batches.push({ batch: batches.length + 1, wave: null, device: g.device, project: g.project, account: g.account, pairs: g.pairs.slice(i, i + s.batch_size) });
    }
  }
  // Never more agents than generated slots (max_agents) or environment workers.
  const concurrency = Math.min(agents ?? s.max_agents, policy.workers, s.max_agents);
  const waves = assignWaves(batches, concurrency);

  const digests = { config: sha256(fs.readFileSync(path.resolve(root, CONFIG_PATH))), catalog: digestFiles(root, files) };
  digests.plan = digestJson({
    env: envName, base_url: t.base_url, mode: 'explore', args: { ids, areas, priorities, agents: concurrency },
    config: digests.config, catalog: digests.catalog, pairs, batches, budget,
  });
  return {
    env: envName, kind: policy.kind, base_url: t.base_url, mode: 'explore',
    pairs, batches, waves, concurrency, not_run: notRun, counted, budget, digests, policy, devices: s.devices,
  };
}

const scenarioCount = (plan) => new Set(plan.pairs.map((p) => p.id)).size;

/** The production confirmation of an explore run: the run lines plus the lane's own facts. */
export function exploreConfirmationText(plan) {
  const base = confirmationText({ ...plan, cases: plan.pairs, scenarios: scenarioCount(plan), excluded: plan.not_run.filter((n) => n.filter === 'policy') });
  return [
    ...base.split('\n').map((l) => (l === `${plan.pairs.length} cases (${scenarioCount(plan)} scenarios)`
      ? `pairs ${plan.pairs.length} · scenarios ${scenarioCount(plan)} · batches ${plan.batches.length} · waves ${plan.waves} · agents ${plan.concurrency}` : l)),
    'explore is optional and never a gate; reproduction agents of this run are covered by this confirmation',
  ].join('\n');
}

/** The plan as the command relays it: target, pairs in batch order, not-run lines, counts, digest. */
export function printExplorePlan(plan) {
  console.log(`target: ${plan.env} (${plan.kind}) ${plan.base_url} · explore · ${plan.pairs.length} pairs in ${plan.batches.length} batches, ${plan.waves} waves, ${plan.concurrency} agents`);
  for (const b of plan.batches) {
    for (const id of b.pairs) console.log(`pair: ${id} ${b.device} ${b.project} · batch ${b.batch} · wave ${b.wave} · ${b.account ? `account:${b.account}` : 'anonymous'}`);
  }
  for (const n of plan.not_run) console.log(`not run — ${n.filter}: ${n.id} — ${n.reason}`);
  console.log(`counted: ready-without-spec ${plan.counted.ready_without_spec} · blocked ${plan.counted.blocked} · dropped ${plan.counted.dropped}`);
  console.log(`plan: ${plan.digests.plan}`);
}

class UsageError extends Error {}
const USAGE = 'usage: node .claude/lib/regression/plan.mjs plan [<ID>…] [--area C[,C]] [--priority P0[,P1]] [--agents <n>] [--env <name>] [--json] [--root <dir>]';
const list = (v) => v.split(',').map((x) => x.trim()).filter(Boolean);

/** The selection arguments shared by `plan.mjs plan` and `explore.mjs start` (`extra` = more value flags). */
export function parseSelection(argv, extra = []) {
  const args = { root: process.cwd(), env: undefined, ids: [], areas: [], priorities: null, agents: null, json: false };
  const values = ['--env', '--root', '--area', '--priority', '--agents', ...extra];
  for (let i = 0; i < argv.length; i += 1) {
    const a = argv[i];
    if (a === '--json') args.json = true;
    else if (values.includes(a)) {
      if (i + 1 >= argv.length) throw new UsageError(`${a} needs a value`);
      const v = argv[++i];
      if (a === '--area') args.areas.push(...list(v));
      else if (a === '--priority') {
        args.priorities = list(v);
        const bad = args.priorities.find((p) => !PRIORITIES.includes(p));
        if (bad) throw new UsageError(`unknown priority ${bad}`);
      } else if (a === '--agents') {
        args.agents = Number(v);
        if (!(Number.isInteger(args.agents) && args.agents > 0)) throw new UsageError('--agents needs a positive integer');
      } else args[a.slice(2).replace(/-/g, '_')] = v;
    } else if (!a.startsWith('--')) args.ids.push(a);
    else throw new UsageError(`unknown argument ${a}`);
  }
  return args;
}
export { UsageError };

export function main(argv = process.argv.slice(2)) {
  let args;
  try {
    if (argv[0] !== 'plan') throw new UsageError(argv[0] ? `unknown command ${argv[0]}` : 'a command is required');
    args = parseSelection(argv.slice(1));
  } catch (err) {
    if (!(err instanceof UsageError)) throw err;
    console.error(`plan: ${err.message}\n${USAGE}`);
    return 2;
  }
  const root = path.resolve(args.root);
  const loaded = loadConfig(root);
  if (!loaded.adopted) { console.log('regression not adopted'); return 0; }
  if (loaded.errors.length) {
    for (const e of loaded.errors) console.error(`plan: ${CONFIG_PATH}: ${e}`);
    return 2;
  }
  const cfg = loaded.config;
  if (!cfg.runner || !cfg.environments) { console.error('baseline not established — run /setup:regression baseline'); return 2; }
  const target = resolveTarget(cfg, args.env);
  if (target.error) {
    console.error(`plan: ${target.error}`);
    console.log(`environments: ${target.names.join(', ') || '(none)'}`);
    return 2;
  }
  const plan = buildExplorePlan(root, cfg, target.name, { ids: args.ids, areas: args.areas, priorities: args.priorities, agents: args.agents });
  if (plan.catalog_errors) {
    for (const e of plan.catalog_errors) console.error(`${e.file}:${e.line}: ${e.message}`);
    return 2;
  }
  if (plan.error) { console.error(`plan: ${plan.error}`); return 2; }
  if (args.json) console.log(JSON.stringify(plan, null, 2));
  else printExplorePlan(plan);
  return plan.pairs.length ? 0 : 1;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try {
    process.exitCode = main();
  } catch (err) {
    console.error(`plan: ${err.message}`);
    process.exitCode = 2;
  }
}
