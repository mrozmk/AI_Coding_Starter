// The proof binding of a regression run record: `runEvidence` / `stableEvidence` give run.mjs the
// per-scenario evidence key it writes into `record.json` (schema 2), and `greenRun` gives the
// `--delta … --plan` cross-check (crosscheck.mjs, through catalog.mjs's dynamic import) the run id of
// a GREEN record still bound to what is on disk now — the line `proof <ID> green <run_id>`.
// Read-only; never throws for bad input: every read, parse or git failure means no key / null.
// Contract: .agents/reference/regression.md §12 item 7 (the record) and §16.4 (the ledger rule).

import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { RUNS_DIR, isObject, visualSettings, specDir } from './config.mjs';
import { loadCatalog, blockTexts, specOf, automationState, unobservableOf, posix } from './catalog.mjs';
import { lintSpec, importsOf, resolveModule } from './speclint.mjs';
import { evidenceKey, changedPart, digestFiles, sha256, viewportProjects } from './policy.mjs';

// The producer's grammar of a build sha (run.mjs HEX_SHA): never `HEAD` or a branch name.
const HEX_SHA = /^[0-9a-f]{7,40}$/;
/** The evidence of a record that binds no scenario (a visual run, a run with no case). */
export const emptyEvidence = () => ({ runner_config_sha256: null, scenarios: {} });
/** Two proof keys bind the same scenario: same spec path and the same three digests. */
const sameKey = (a, b) => isObject(a) && isObject(b) && a.spec === b.spec && changedPart(a, b) === null;
const norm = (p) => path.posix.normalize(String(p)).replace(/^\.\//, '');
const attempt = (fn) => { try { return fn(); } catch { return null; } };

function git(root, args) {
  const r = spawnSync('git', ['-C', root, ...args], { encoding: 'utf8' });
  return { ok: r.status === 0, out: r.stdout ?? '' };
}

function runnerConfigDigest(root, cfg) {
  const file = cfg?.runner?.config;
  return typeof file === 'string' ? attempt(() => sha256(fs.readFileSync(path.resolve(root, file)))) : null;
}

function catalogOf(root, cfg) {
  const { files, blocks } = loadCatalog(root, cfg);
  return { files, blocks, texts: blockTexts(root, files) };
}

/** The repo-relative fixtures module of a spec (the module its `test` comes from), or null. */
function fixturesOf(root, specPath) {
  const file = path.resolve(root, specPath);
  const t = importsOf(fs.readFileSync(file, 'utf8')).find((i) => i.bindings.includes('test'));
  const mod = t && t.from.startsWith('.') ? resolveModule(file, t.from) : null;
  return mod ? posix(path.relative(root, mod)) : null;
}

/** `{key, files, fixtures}` of one scenario now — `key` as `record.json` holds it — or null (no spec, a lint violation). */
function scenarioEvidence(root, cfg, cat, id) {
  return attempt(() => {
    const b = cat.blocks.find((x) => x.id === id);
    const spec = b ? specOf(b) : null;
    if (!spec || spec.error) return null;
    const lint = lintSpec(root, cfg, spec.path, id);
    if (lint.violations.length) return null;
    const text = cat.texts.get(id)?.text;
    if (typeof text !== 'string') return null;
    return { key: { spec: spec.path, ...evidenceKey(root, spec.path, lint.files, text) }, files: lint.files, fixtures: fixturesOf(root, spec.path) };
  });
}

/** `{runner_config_sha256, scenarios: {<ID>: {spec, spec_sha256, inputs_sha256, block_sha256}}}` of `ids` now. */
export function runEvidence(root, cfg, ids) {
  try {
    const out = { runner_config_sha256: runnerConfigDigest(root, cfg), scenarios: {} };
    const cat = catalogOf(root, cfg);
    for (const id of new Set(ids)) {
      const e = scenarioEvidence(root, cfg, cat, id);
      if (e) out.scenarios[id] = e.key;
    }
    return out;
  } catch {
    return emptyEvidence();
  }
}

/** The part of `before` that `after` repeats: a key changed during the run proves nothing. */
export function stableEvidence(before, after) {
  const out = emptyEvidence();
  const rc = before?.runner_config_sha256;
  if (typeof rc === 'string' && rc === after?.runner_config_sha256) out.runner_config_sha256 = rc;
  for (const [id, a] of Object.entries(before?.scenarios ?? {})) {
    if (sameKey(a, after?.scenarios?.[id])) out.scenarios[id] = a;
  }
  return out;
}

/**
 * The cache of one gate invocation (never module-global: a later gate must see fresh files). Every
 * expensive read — the records, the catalog, a lint, a git call — runs at most once per context.
 */
export function proofContext(root, { cfg, configPath }) {
  return { root, cfg, configPath, memo: new Map() };
}

const once = (ctx, key, fn) => {
  if (!ctx.memo.has(key)) ctx.memo.set(key, fn());
  return ctx.memo.get(key);
};

/**
 * Every `record.json` under the runs directory, or null when one exists that does not parse or has
 * no `cases` array / parseable `ended_at` — a later run of the scenario could hide in it (fail closed).
 */
function readRecords(root) {
  const dir = path.join(root, RUNS_DIR);
  let entries;
  try { entries = fs.readdirSync(dir, { withFileTypes: true }); } catch (err) { return err.code === 'ENOENT' ? [] : null; }
  const out = [];
  for (const d of entries) {
    if (!d.isDirectory() || d.name.startsWith('.')) continue;
    const file = path.join(dir, d.name, 'record.json');
    if (!fs.existsSync(file)) continue;
    let rec;
    try { rec = JSON.parse(fs.readFileSync(file, 'utf8')); } catch { return null; }
    if (!isObject(rec) || !Array.isArray(rec.cases) || !Number.isFinite(Date.parse(rec.ended_at))) return null;
    out.push(rec);
  }
  return out;
}

/** The full commit id of a SHA-shaped revision, or null. */
function commitOf(ctx, sha) {
  if (typeof sha !== 'string' || !HEX_SHA.test(sha)) return null;
  return once(ctx, `commit:${sha}`, () => {
    const r = git(ctx.root, ['rev-parse', '--verify', '--quiet', `${sha}^{commit}`]);
    const id = r.out.trim();
    return r.ok && /^[0-9a-f]{40,64}$/.test(id) ? id : null;
  });
}

const nulSplit = (s) => s.split('\0').filter((p) => p !== '');

/** Paths that differ between commit `id` and HEAD, or null. */
function diffToHead(ctx, id) {
  return once(ctx, `diff:${id}`, () => {
    const r = git(ctx.root, ['diff', '--name-only', '-z', '--no-renames', id, 'HEAD']);
    return r.ok ? nulSplit(r.out) : null;
  });
}

/** Every uncommitted path (staged, unstaged, untracked; ignored excluded; both sides of a rename), or null. */
function uncommitted(ctx) {
  return once(ctx, 'status', () => {
    const r = git(ctx.root, ['status', '--porcelain=v1', '-z', '--untracked-files=all']);
    if (!r.ok) return null;
    const parts = r.out.split('\0');
    const out = [];
    for (let i = 0; i < parts.length; i += 1) {
      const e = parts[i];
      if (e.length < 4) continue;
      out.push(e.slice(3));
      if (/[RC]/.test(e.slice(0, 2)) && parts[i + 1]) { out.push(parts[i + 1]); i += 1; }
    }
    return out;
  });
}

const blobAt = (ctx, rev, p) => once(ctx, `blob:${rev}:${p}`, () => {
  const r = git(ctx.root, ['rev-parse', '--verify', '--quiet', `${rev}:${p}`]);
  return r.ok ? r.out.trim() : null;
});
const blobOnDisk = (ctx, p) => once(ctx, `disk:${p}`, () => {
  const r = git(ctx.root, ['hash-object', '--', p]);
  return r.ok ? r.out.trim() : null;
});

/**
 * The run id of the record that proves scenario `id` (block `block`) now, or null. The deciding
 * record is the newest one whose cases hold the id; every green condition of regression.md §16.4 must hold.
 */
export function greenRun(ctx, id, block) {
  try {
    return decide(ctx, id, block);
  } catch {
    return null;
  }
}

function decide(ctx, id, block) {
  const { root, cfg, configPath } = ctx;
  const records = once(ctx, 'records', () => readRecords(root));
  if (!records) return null;
  let rec = null;
  for (const r of records) {
    if (r.cases.some((c) => c?.id === id) && (!rec || Date.parse(r.ended_at) > Date.parse(rec.ended_at))) rec = r;
  }
  if (!rec || rec.verdict !== 'GREEN') return null;

  // The catalog, the config and the runner config the run planned with.
  const cat = once(ctx, 'catalog', () => catalogOf(root, cfg));
  if (rec.digests?.catalog !== once(ctx, 'catalog-digest', () => digestFiles(root, cat.files))) return null;
  if (rec.digests?.config !== once(ctx, 'config-digest', () => sha256(fs.readFileSync(path.resolve(root, configPath))))) return null;
  const runnerDigest = once(ctx, 'runner-digest', () => runnerConfigDigest(root, cfg));
  if (runnerDigest === null || rec.evidence?.runner_config_sha256 !== runnerDigest) return null;

  // The scenario's spec, closure and block, and its catalog state.
  const recorded = isObject(rec.evidence?.scenarios) ? rec.evidence.scenarios : {};
  const current = (sid) => once(ctx, `evidence:${sid}`, () => scenarioEvidence(root, cfg, cat, sid));
  const stillBound = (sid) => sameKey(recorded[sid], current(sid)?.key);
  if (!stillBound(id)) return null;
  if (automationState(root, block).state !== 'verified') return null;
  if (unobservableOf(root, block).length) return null;
  const devices = viewportProjects(cfg, block.fields.Viewport?.value);
  if (!devices.length || devices.some((d) => d.project === null)) return null;
  // Two devices on one project name are one run, not two.
  if (new Set(devices.map((d) => d.project)).size !== devices.length) return null;
  if (!devices.every((d) => rec.cases.some((c) => c?.id === id && c.project === d.project && c.result === 'passed'))) return null;

  // The evaluated code is the deployed code: only bound test-side files may differ.
  const boundIds = Object.keys(recorded).filter(stillBound);
  const configRel = norm(configPath);
  const runnerRel = norm(cfg.runner.config);
  const catalogSet = new Set(cat.files);
  const fixtures = new Set(boundIds.map((sid) => current(sid).fixtures).filter(Boolean));
  const bound = new Set([...cat.files, configRel, runnerRel, ...boundIds.flatMap((sid) => current(sid).files)]);
  const dir = specDir(cfg);
  const specPrefix = dir ? `${norm(dir)}/` : null;
  const exempt = (p) => catalogSet.has(p) || p === configRel || p === runnerRel || p.startsWith('.agents/')
    || fixtures.has(p) || (specPrefix !== null && bound.has(p) && p.startsWith(specPrefix));

  const head = commitOf(ctx, once(ctx, 'head', () => git(root, ['rev-parse', 'HEAD']).out.trim()));
  const build = commitOf(ctx, rec.build_sha);
  const from = commitOf(ctx, rec.head_sha);
  if (!head || !build || !from) return null;
  for (const c of [build, from]) {
    const diff = diffToHead(ctx, c);
    if (diff === null || !diff.every(exempt)) return null;
  }
  for (const p of bound) {
    if (exempt(p)) continue;
    const disk = blobOnDisk(ctx, p);
    if (!disk || blobAt(ctx, build, p) !== disk || blobAt(ctx, head, p) !== disk) return null;
  }
  const status = uncommitted(ctx);
  if (status === null) return null;
  const report = typeof cfg.runner.report === 'string' ? norm(cfg.runner.report) : null;
  const visualFile = isObject(cfg.visual) ? visualSettings(cfg).report : null;
  const visualReport = typeof visualFile === 'string' ? norm(visualFile) : null;
  if (!status.every((p) => exempt(p) || p === report || p === visualReport)) return null;
  return typeof rec.run_id === 'string' ? rec.run_id : null;
}
