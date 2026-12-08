// The architecture's environments as a proposal for the setup commands (#523). Reads
// `docs/architecture.md` → `## Environments` and the `local setup` row of `## Infrastructure and
// delivery`; a `**Status:** draft` architecture proposes nothing. Node builtins only.
//
//   node .claude/lib/arch-environments.mjs [show] [--root <dir>]
//     stdout: { source, state, environments, local, qa_env, regression_environments, unresolved
//               [, no_target_reason] }   state: target | no-target | unknown | draft | absent
//   node .claude/lib/arch-environments.mjs fill-qa-env [--root <dir>] [--base-url <url>]
//     fills only an empty `base_url` / `deployed_branch` of .claude/qa-env.json, one line per key
//   node .claude/lib/arch-environments.mjs check-environments --fragment <file> [--root <dir>]
//     every final `kind: test` entry of a regression fragment: not production, a usable address
//   exit 0 ok · 1 no .claude/qa-env.json · 2 usage · 3 refused (the supplied value is never printed)

import fs from 'node:fs';
import path from 'node:path';
import { isBaseUrl, isLoopbackHost, envKind, QA_ENV_PATH } from './regression/config.mjs';

const SOURCE = 'docs/architecture.md';
// Same test as ARCHITECTURE_DRAFT in .claude/lib/backlog-check.mjs:170 (the checker stays unchanged).
const ARCHITECTURE_DRAFT = /^\*\*Status:\*\*\s*draft\b/im;
const PROD_NAME = /^(production|prod)$/i;
const USAGE = 'usage: [show] [--root <dir>] | fill-qa-env [--root <dir>] [--base-url <url>] | check-environments --fragment <file> [--root <dir>]';

class Exit extends Error { constructor(code, msg) { super(msg); this.code = code; } }

const strip = (s) => String(s ?? '').trim().replace(/^`(.*)`$/, '$1').trim();
const cellsOf = (line) => line.trim().replace(/^\|/, '').replace(/\|$/, '').split(/(?<!\\)\|/).map((c) => c.trim());

// The first table under `## <heading>`, as row objects keyed by the lower-cased header text.
function table(text, heading) {
  const lines = text.split(/\r?\n/);
  const at = lines.findIndex((l) => l.trim() === `## ${heading}`);
  if (at < 0) return null;
  const rows = [];
  let head = null;
  for (const l of lines.slice(at + 1)) {
    if (/^#{1,2} /.test(l)) break;
    if (!l.trim().startsWith('|')) { if (head) break; continue; }
    const c = cellsOf(l);
    if (!head) { head = c.map((h) => h.toLowerCase()); continue; }
    if (c.every((x) => /^:?-+:?$/.test(x))) continue;
    rows.push(Object.fromEntries(head.map((h, i) => [h, c[i] ?? ''])));
  }
  return head ? rows : null;
}

const parse = (s) => { try { return new URL(s); } catch { return null; } };
function isLocalHost(hostname) {
  const h = hostname.toLowerCase().replace(/^\[|\]$/g, '');
  // URL canonicalises ::ffff:127.0.0.1 to ::ffff:7f00:1, which isLoopbackHost does not read.
  const mapped = /^::ffff:([0-9a-f]{1,4}):[0-9a-f]{1,4}$/.exec(h);
  return isLoopbackHost(hostname) || (mapped !== null && parseInt(mapped[1], 16) >> 8 === 127);
}
// Why an address is not usable as a deployed host, or null when it is; `shown` names it in the reason.
function unusable(raw, shown = raw) {
  const u = parse(raw);
  if (u && (u.username || u.password)) return 'carries credentials';
  if (/<[^>]*>/.test(raw)) return `${shown} holds a placeholder`;
  if (!isBaseUrl(raw)) return `${shown} is not an http(s) URL without a trailing /`;
  if (isLocalHost(u.hostname)) return `${shown} is a local host`;
  return null;
}
const canon = (s) => {
  const u = parse(s);
  return u ? `${u.protocol}//${u.hostname.toLowerCase().replace(/\.$/, '')}:${u.port}${u.pathname.replace(/\/+$/, '')}` : null;
};
// A production address the guard compares against: any http(s) URL without a placeholder, also one
// the writer refuses (a trailing /), so a test address equal to it is never let through.
const prodKey = (raw) => { const u = parse(raw); return u && /^https?:$/.test(u.protocol) && !/<[^>]*>/.test(raw) ? canon(raw) : null; };
const targetCell = (s) => { const v = strip(s).toLowerCase(); return v === 'yes' ? true : v === 'no' ? false : null; };

function read(root) {
  const out = { source: SOURCE, state: 'absent', environments: [], local: null, qa_env: {}, regression_environments: {}, unresolved: [], prodKeys: [] };
  let text;
  try { text = fs.readFileSync(path.join(root, SOURCE), 'utf8'); } catch { return out; }
  const rows = table(text, 'Environments');
  if (!rows) return out;
  const envs = rows.map((r) => {
    const name = strip(r.environment);
    const address = strip(r.address);
    const target = targetCell(r['test target']);
    const u = parse(address);
    const local = /^local$/i.test(name) || (target !== true && u !== null && isLocalHost(u.hostname));
    return { name, address, deploys_from: r['deploys from'] ?? '', deploy_method: r['deploy method'] ?? '', test_target: target,
      targetRaw: strip(r['test target']), kind: local ? 'local' : PROD_NAME.test(name) ? 'production' : 'other' };
  });
  // The production guard needs the published production addresses even from a draft.
  out.prodKeys = envs.filter((e) => e.kind === 'production').map((e) => prodKey(e.address)).filter(Boolean);
  if (ARCHITECTURE_DRAFT.test(text)) { out.state = 'draft'; return out; }

  const infra = table(text, 'Infrastructure and delivery') || [];
  const setup = infra.find((r) => strip(r.item).toLowerCase() === 'local setup');
  const localRow = envs.find((e) => e.kind === 'local');
  if (localRow || setup) out.local = { address: localRow?.address ?? null, deploy_method: localRow?.deploy_method ?? null, local_setup_note: setup?.note ?? null };

  if (envs.length === 1 && /^unknown\b/i.test(envs[0].name)) {
    out.state = 'unknown';
    out.unresolved.push(`environments — ${envs[0].name}`);
    out.environments = envs.map(publicEnv);
    return out;
  }
  const deployed = envs.filter((e) => e.kind !== 'local');
  const candidates = deployed.filter((e) => e.kind !== 'production');
  const yes = deployed.filter((e) => e.test_target === true);
  let target = null;
  if (yes.some((e) => e.kind === 'production')) {
    out.state = 'unknown';
    out.unresolved.push('test target — the production row reads yes');
  } else if (yes.length > 1) {
    out.state = 'unknown';
    out.unresolved.push(`test target — ${yes.length} rows read yes`);
  } else if (yes.length === 1) {
    out.state = 'target';
    [target] = yes;
  } else if (candidates.some((e) => e.test_target === null)) {
    out.state = 'unknown';
    out.unresolved.push(`test target — ${candidates.find((e) => e.test_target === null).targetRaw || 'empty'}`);
  } else if (candidates.length > 0) {
    out.state = 'unknown';
    out.unresolved.push('test target — no deployed non-production row reads yes');
  } else {
    out.state = 'no-target';
    out.no_target_reason = deployed.some((e) => e.kind === 'production') ? 'local + production' : 'nothing deployed';
  }

  for (const e of deployed) {
    if (e === target) e.kind = 'test'; // the designated role holds even while its address is unresolved
    const why = unusable(e.address);
    if (why) { out.unresolved.push(`${e.name} address — ${why}`); continue; }
    if (e === target) {
      if (out.prodKeys.includes(canon(e.address))) { out.unresolved.push(`${e.name} address equals production`); continue; }
      out.qa_env.base_url = e.address;
      const branches = [...e.deploys_from.matchAll(/`([^`]+)`/g)].map((m) => m[1]);
      if (branches.length === 1) out.qa_env.deployed_branch = branches[0];
    }
    out.regression_environments[e.name] = { host: e.address, kind: e.kind === 'test' ? 'test' : 'production' };
  }
  out.environments = envs.map(publicEnv);
  return out;
}
function publicEnv(e) {
  const { targetRaw, ...rest } = e;
  return { ...rest, kind: rest.kind === 'other' ? 'production' : rest.kind };
}

// Why a value a caller took from the user cannot be a test host, or null.
function refuseTest(value, prodKeys) {
  return unusable(value, 'the address') ?? (prodKeys.includes(canon(value)) ? 'equals a production address' : null);
}

function writeAtomic(file, text) {
  const tmp = path.join(path.dirname(file), `.${path.basename(file)}.${process.pid}.tmp`);
  fs.writeFileSync(tmp, text);
  fs.renameSync(tmp, file);
}

// Replace the empty literals in place so the `_doc` keys, blank lines and order survive; null when
// a literal is not there exactly once or the result does not read back with the new values.
function patchEmpty(text, set) {
  let next = text;
  for (const [k, v] of Object.entries(set)) {
    const lit = `"${k}": ""`;
    if (next.split(lit).length !== 2) return null;
    next = next.replace(lit, `"${k}": ${JSON.stringify(v)}`);
  }
  try {
    const p = JSON.parse(next);
    return Object.entries(set).every(([k, v]) => p[k] === v) ? next : null;
  } catch { return null; }
}

function fillQaEnv(root, typed) {
  const file = path.join(root, QA_ENV_PATH);
  let text;
  try { text = fs.readFileSync(file, 'utf8'); } catch { throw new Exit(1, `no ${QA_ENV_PATH}`); }
  const obj = JSON.parse(text);
  const r = read(root);
  const lines = [];
  const set = {};
  if (obj.base_url) lines.push('base_url: kept');
  else if (typed !== undefined) {
    const why = refuseTest(typed, r.prodKeys);
    if (why) throw new Exit(3, `refused: base_url — ${why}`);
    set.base_url = typed;
    lines.push(`base_url: set ${typed} (typed)`);
  } else if (r.state === 'target' && r.qa_env.base_url) {
    set.base_url = r.qa_env.base_url;
    lines.push(`base_url: set ${set.base_url} (from ${SOURCE})`);
  } else if (r.state === 'no-target') {
    lines.push(`base_url: skipped(no test environment — ${SOURCE} records ${r.no_target_reason})`);
  } else {
    const reason = { draft: `${SOURCE} is a draft`, absent: `no environments in ${SOURCE}` }[r.state] ?? r.unresolved[0] ?? 'no usable test target';
    lines.push(`base_url: ask — ${reason}`);
  }
  if (obj.deployed_branch) lines.push('deployed_branch: kept');
  else {
    const base = set.base_url ?? obj.base_url;
    if (r.qa_env.deployed_branch && base && canon(base) === canon(r.qa_env.base_url)) {
      set.deployed_branch = r.qa_env.deployed_branch;
      lines.push(`deployed_branch: set ${set.deployed_branch} (from ${SOURCE})`);
    } else lines.push('deployed_branch: empty');
  }
  if (Object.keys(set).length) writeAtomic(file, patchEmpty(text, set) ?? `${JSON.stringify({ ...obj, ...set }, null, 2)}\n`);
  return `${lines.join('\n')}\n`;
}

function checkEnvironments(root, fragment) {
  let frag;
  try { frag = JSON.parse(fs.readFileSync(fragment, 'utf8')); } catch { throw new Exit(2, `usage: cannot read the fragment ${fragment}`); }
  const entries = Object.entries(frag?.environments ?? {});
  const r = read(root);
  const prodKeys = [...r.prodKeys];
  let qaBase;
  try { qaBase = JSON.parse(fs.readFileSync(path.join(root, QA_ENV_PATH), 'utf8')).base_url; } catch { qaBase = undefined; }
  for (const [, e] of entries) {
    const host = e?.host === 'qa-env' ? qaBase : e?.host;
    const key = envKind(e) === 'production' && typeof host === 'string' ? prodKey(host) : null;
    if (key) prodKeys.push(key);
  }
  const refusals = [];
  for (const [name, e] of entries) {
    if (e?.kind !== 'test') continue;
    let why;
    if (PROD_NAME.test(name)) why = 'a production environment is never a test target';
    else if (e.host === 'qa-env') why = qaBase ? refuseTest(qaBase, prodKeys) : `${QA_ENV_PATH} base_url is empty`;
    else why = typeof e.host === 'string' ? refuseTest(e.host, prodKeys) : 'no host';
    if (why) refusals.push(`refused: ${name} — ${why}`);
  }
  if (refusals.length) throw new Exit(3, refusals.join('\n'));
  return 'ok\n';
}

function main(argv) {
  const cmd = argv[0] && !argv[0].startsWith('--') ? argv[0] : 'show';
  const rest = argv[0] === cmd ? argv.slice(1) : argv;
  const allowed = { show: ['--root'], 'fill-qa-env': ['--root', '--base-url'], 'check-environments': ['--root', '--fragment'] }[cmd];
  if (!allowed) throw new Exit(2, USAGE);
  const opt = {};
  for (let i = 0; i < rest.length; i++) {
    if (!allowed.includes(rest[i]) || rest[i + 1] === undefined) throw new Exit(2, USAGE);
    opt[rest[i].slice(2)] = rest[++i];
  }
  const root = path.resolve(opt.root ?? '.');
  if (cmd === 'fill-qa-env') return fillQaEnv(root, opt['base-url']);
  if (cmd === 'check-environments') {
    if (!opt.fragment) throw new Exit(2, USAGE);
    return checkEnvironments(root, opt.fragment);
  }
  const { prodKeys, ...shown } = read(root);
  return `${JSON.stringify(shown, null, 2)}\n`;
}

try {
  process.stdout.write(main(process.argv.slice(2)));
} catch (e) {
  const msg = e instanceof Exit ? e.message : `error: ${e.message}`;
  process.stderr.write(`${msg.split('\n').map((l) => `arch-environments: ${l}`).join('\n')}\n`);
  process.exitCode = e instanceof Exit ? e.code : 2;
}
