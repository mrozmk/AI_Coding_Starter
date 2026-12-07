// Existing-infrastructure facts for /setup:map-codebase. `route` picks the infrastructure files from
// the approved file list (fixed matcher table, never a `.env` or credential file, capped by kind
// priority, skips counted); `render` writes `.agents/memory/domain/infrastructure.md` from the infra
// reader's facts — a ten-item checklist where every fact is `found` (a `path:line` re-checked on disk),
// `stated` (a person or runbook, with a date) or `unknown`. Never overwrites: an existing file gets a
// reconstructed draft beside it under docs/, and an `--update` is bound to the sha of the bytes it
// replaces. Node builtins only.
//
//   node .claude/lib/infra-facts.mjs route --files-from <list> [--repo <dir>] [--cap <n>] [--keep <list>]
//     (a list holding a NUL byte is split on NUL only, otherwise on newlines)
//   node .claude/lib/infra-facts.mjs render --analysis <f> --infra-files <f> --repo <dir> [--out-root <dir>]
//     [--stated <f>] [--update <path> --expect-sha <hex>] [--date YYYY-MM-DD] [--by <command>]
//   stdout: summary JSON
//   exit 2 = usage or refusal (one `infra-facts: <reason>` line), nothing written

import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseRef, writeReplace } from './coding-standards-render.mjs';

export const ITEMS = ['hosting', 'edge', 'packaging', 'local setup', 'delivery pipeline', 'config and secrets', 'operations', 'infrastructure as code', 'ownership and access', 'environments'];
// Also the cap priority: the last kinds are cut first.
export const KINDS = ['ci', 'platform', 'compose', 'container', 'iac', 'k8s', 'webserver', 'env-template', 'script'];

const CANON_REL = '.agents/memory/domain/infrastructure.md';
const DRAFT_REL = 'docs/infrastructure.reconstructed.md';
const ENV_TEMPLATES = new Set(['.env.example', '.env.sample', '.env.template', 'env.example']);
// Mirrors LEAK_FILE_RE of .claude/hooks/lib/leak-patterns.sh (the `.env` part is the rule above it),
// minus `.tfvars` on purpose: it stays routed as `iac` (spec Out of Scope).
const CREDENTIAL = /(^|\/)id_(rsa|dsa|ecdsa|ed25519)$|\.(pem|key|p12|pfx|keystore|jks|ppk)$|(^|\/)\.(npmrc|pypirc|netrc|htpasswd)$|(^|\/)\.aws\/credentials$|(^|\/)kubeconfig$|\.tfstate$|service[_-]?account.*\.json$|(^|\/)local\.env$/;
const PLATFORM = new Set(['vercel.json', 'netlify.toml', 'fly.toml', 'render.yaml', 'Procfile', 'app.yaml', 'wrangler.toml', 'wrangler.json', 'wrangler.jsonc', 'railway.json', 'railway.toml', 'heroku.yml', 'firebase.json', 'amplify.yml']);
const SHELL = /\.(sh|bash|zsh|ps1)$/;
const OPS_WORD = /(^|[/._-])(deploy|release|provision|backup|restore|rollback|migrate|bootstrap|infra|ops)([/._-]|$)/i;
const CONFIG_EXT = /\.(json|jsonc|json5|toml|ya?ml|ini|cfg|conf|properties|xml)$/;
// The directory rules (ansible, k8s, kubernetes, helm, charts) route only manifest-shaped files, so
// `src/components/charts/BarChart.tsx` is not infrastructure.
const MANIFEST = /\.(ya?ml|json|tpl)$/;

const cmp = (a, b) => (a < b ? -1 : a > b ? 1 : 0);
const inside = (realRoot, real) => real === realRoot || real.startsWith(realRoot + path.sep);
const one = (s) => String(s ?? '').replace(/\s*\r?\n\s*/g, ' ').trim();
const cell = (s) => one(s).replace(/\|/g, '\\|');
const tick = (s) => `\`${one(s).replace(/`/g, '')}\``;
export const lstat = (p) => { try { return fs.lstatSync(p); } catch { return null; } };
const linesOf = (text) => { if (text === '') return []; const l = text.split('\n'); if (text.endsWith('\n')) l.pop(); return l; };

// 'secret' | a KINDS entry | 'skip-script' | 'skip-config' | null (not an infrastructure-shaped file)
export function classify(p) {
  const b = p.split('/').pop();
  const dirs = p.split('/').slice(0, -1);
  const isEnv = b.startsWith('.env');
  if ((isEnv && !ENV_TEMPLATES.has(b)) || CREDENTIAL.test(p)) return 'secret';
  if (ENV_TEMPLATES.has(b)) return 'env-template';
  if (/^\.github\/workflows\/[^/]+\.ya?ml$/.test(p) || b === '.gitlab-ci.yml' || /^\.gitlab\/.+\.ya?ml$/.test(p) || b === 'bitbucket-pipelines.yml'
    || /(^|\/)azure-pipelines\.ya?ml$/.test(p) || /^\.azure-pipelines\/.+\.ya?ml$/.test(p) || /^\.circleci\/[^/]+\.ya?ml$/.test(p) || b === 'Jenkinsfile') return 'ci';
  if (PLATFORM.has(b)) return 'platform';
  if (/^(docker-)?compose([.-][\w-]+)?\.ya?ml$/.test(b)) return 'compose';
  if (b === 'Dockerfile' || b === 'Containerfile' || /^Dockerfile\./.test(b) || /\.Dockerfile$/.test(b)) return 'container';
  if (/\.tf(vars)?$/.test(b) || /^Pulumi(\.[\w-]+)?\.ya?ml$/.test(b) || ['serverless.yml', 'serverless.yaml', 'cdk.json'].includes(b)
    || (dirs.includes('ansible') && MANIFEST.test(b)) || /playbook[\w.-]*\.ya?ml$/.test(b)) return 'iac';
  if ((MANIFEST.test(b) && dirs.some((d) => ['k8s', 'kubernetes', 'helm', 'charts'].includes(d))) || ['kustomization.yaml', 'kustomization.yml', 'Chart.yaml'].includes(b)) return 'k8s';
  if (/^nginx[\w.-]*\.conf$/.test(b) || /(^|\/)nginx\/.+\.conf$/.test(p) || ['Caddyfile', '.htaccess', 'httpd.conf', 'supervisord.conf'].includes(b)
    || /^apache[\w.-]*\.conf$/.test(b)) return 'webserver';
  if (SHELL.test(b)) return OPS_WORD.test(p) ? 'script' : 'skip-script';
  if (p === 'Makefile' || p === 'justfile') return 'script';
  if (CONFIG_EXT.test(b) || (b.startsWith('.') && !isEnv && b !== '.gitignore' && b !== '.gitattributes')
    || /\.config\.[cm]?[jt]s$/.test(b) || /^[jt]sconfig.*\.json$/.test(b)) return 'skip-config';
  return null;
}

// True when any component of `rel` under `root` is a symlink.
export function hasLink(root, rel) {
  let cur = root;
  for (const seg of rel.split('/')) {
    cur = path.join(cur, seg);
    const st = lstat(cur);
    if (!st) return false;
    if (st.isSymbolicLink()) return true;
  }
  return false;
}

function notAFile(repo, realRepo, rel) {
  if (path.isAbsolute(rel) || rel.split('/').includes('..')) return 'outside the repository';
  let cur = repo;
  let st = null;
  for (const seg of rel.split('/')) {
    cur = path.join(cur, seg);
    st = lstat(cur);
    if (!st) return 'missing';
    if (st.isSymbolicLink()) return 'symlink';
  }
  if (!st.isFile()) return 'not a file';
  return inside(realRepo, fs.realpathSync(cur)) ? null : 'outside the repository';
}

export function route(list, { repo = null, cap = 60, keep = [] } = {}) {
  const skipped = { secret: 0, config: 0, script: 0 };
  const droppedNotFile = [];
  const routed = [];
  const realRepo = repo ? fs.realpathSync(repo) : null;
  for (const p of [...new Set(list.filter(Boolean))].sort(cmp)) {
    const c = classify(p);
    if (c === 'secret') { skipped.secret++; continue; }
    if (c === 'skip-script') { skipped.script++; continue; }
    if (c === 'skip-config') { skipped.config++; continue; }
    if (!c) continue;
    const why = repo ? notAFile(repo, realRepo, p) : null;
    if (why) droppedNotFile.push({ path: p, reason: why });
    else routed.push({ path: p, kind: c });
  }
  const keepSet = new Set(keep);
  const kept = routed.filter((f) => keepSet.has(f.path));
  if (kept.length > cap) throw new Error(`--keep names ${kept.length} infrastructure files, over the cap ${cap}`);
  const rest = routed.filter((f) => !keepSet.has(f.path)).sort((a, b) => KINDS.indexOf(a.kind) - KINDS.indexOf(b.kind) || cmp(a.path, b.path));
  const ordered = [...kept, ...rest];
  return { infraFiles: ordered.slice(0, cap), truncated: ordered.slice(cap), skipped, droppedNotFile };
}

// Every existing ancestor of `target` below `outRoot` is a real directory inside it; an existing target
// is a regular file. Refuses before anything is read or written. Shared with architecture-keep.mjs.
export function safeTarget(outRoot, target) {
  const root = path.resolve(outRoot);
  const realOut = fs.realpathSync(root);
  const rel = path.relative(root, target);
  if (!rel || rel.startsWith('..') || path.isAbsolute(rel)) throw new Error(`unsafe output: ${target} is outside ${outRoot}`);
  const segs = rel.split(path.sep);
  let cur = root;
  for (let i = 0; i < segs.length; i++) {
    cur = path.join(cur, segs[i]);
    const st = lstat(cur);
    if (!st) return;
    const last = i === segs.length - 1;
    if (st.isSymbolicLink() || (last ? !st.isFile() : !st.isDirectory()) || (!last && !inside(realOut, fs.realpathSync(cur)))) {
      throw new Error(`unsafe output: ${cur} is a symlink, not a ${last ? 'file' : 'directory'} or outside ${outRoot}`);
    }
  }
}

function createExclusive(file, text) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, text, { flag: 'wx' });
}

const sha256 = (bytes) => crypto.createHash('sha256').update(bytes).digest('hex');

function validateStated(stated) {
  if (!Array.isArray(stated)) throw new Error('stated facts: expected an array');
  stated.forEach((s, i) => {
    const n = `stated fact ${i + 1}`;
    if (!s || typeof s !== 'object') throw new Error(`${n}: expected an object`);
    if (!ITEMS.includes(s.item)) throw new Error(`${n}: unknown item ${s.item}`);
    if (!one(s.fact)) throw new Error(`${n}: fact is required`);
    if (!one(s.who)) throw new Error(`${n}: who is required (a person or runbook)`);
    if (!/^\d{4}-\d{2}-\d{2}$/.test(String(s.date ?? ''))) throw new Error(`${n}: date must be YYYY-MM-DD`);
    if (s.answers != null && s.answers !== '' && !/^[ud]\d+$/.test(String(s.answers))) throw new Error(`${n}: answers must be an unknown row id like u1 or d7`);
  });
}

// The file this render writes: the bound `--update` target, else the canonical file, else the draft.
function settleTarget(outRoot, update, expectSha) {
  const canonical = path.resolve(outRoot, CANON_REL);
  const draft = path.resolve(outRoot, DRAFT_REL);
  if (update != null) {
    const target = path.resolve(update);
    if (target !== canonical && target !== draft) throw new Error(`--update ${update} is neither ${CANON_REL} nor ${DRAFT_REL} under ${outRoot}`);
    safeTarget(outRoot, target);
    let bytes;
    try { bytes = fs.readFileSync(target); } catch { throw new Error(`--update ${update} does not exist — nothing written`); }
    if (!/^---\n[\s\S]*?^populated_by: \/setup:map-codebase$[\s\S]*?^---$/m.test(bytes.toString('utf8'))) throw new Error(`--update ${update} was not written by /setup:map-codebase — nothing written`);
    if (sha256(bytes) !== expectSha) throw new Error(`${update} changed since the sha given — nothing written`);
    return { target, reconstructed: target === draft };
  }
  safeTarget(outRoot, canonical);
  if (!lstat(canonical)) return { target: canonical, reconstructed: false };
  safeTarget(outRoot, draft);
  if (lstat(draft)) throw new Error('reconcile docs/infrastructure.reconstructed.md first — nothing written');
  return { target: draft, reconstructed: true };
}

export function render({ analysis, infraFiles, repo, outRoot = repo, stated = [], update = null, expectSha = null, date, by = '/setup:map-codebase' }) {
  validateStated(stated);
  if (!/^\d{4}-\d{2}-\d{2}$/.test(String(date ?? ''))) throw new Error('--date must be YYYY-MM-DD');
  const readerStatus = analysis && typeof analysis === 'object' ? analysis.readerStatus : 'failed';
  if (!['ok', 'skipped', 'failed'].includes(readerStatus)) throw new Error(`analysis: readerStatus must be ok, skipped or failed, got ${readerStatus}`);
  const facts = readerStatus === 'failed' ? [] : (Array.isArray(analysis.facts) ? analysis.facts : []);

  // The target is settled and checked before any repository file is read.
  const { target, reconstructed } = settleTarget(outRoot, update, expectSha);

  const manifest = (Array.isArray(infraFiles) ? infraFiles : [])
    .map((f) => (typeof f === 'string' ? { path: f, kind: 'unknown' } : { path: f && f.path, kind: (f && f.kind) || 'unknown' }))
    .filter((f) => typeof f.path === 'string' && f.path);
  const routed = new Set(manifest.map((f) => f.path));
  const kindOf = new Map(manifest.map((f) => [f.path, f.kind]));
  const realRepo = fs.realpathSync(repo);
  const redirect = realRepo !== fs.realpathSync(outRoot);
  const fileLines = (root, rel) => {
    try {
      const real = fs.realpathSync(path.join(root, rel));
      return fs.statSync(real).isFile() ? linesOf(fs.readFileSync(real, 'utf8')) : null;
    } catch { return null; }
  };
  const checkRef = (ref) => {
    const r = parseRef(ref);
    if (!r) return 'no path:line';
    if (!routed.has(r.path)) return 'not in the routed files';
    if (redirect && hasLink(outRoot, r.path)) return 'symlink';
    const why = notAFile(repo, realRepo, r.path);
    if (why) return why;
    const lines = linesOf(fs.readFileSync(path.join(repo, r.path), 'utf8'));
    if (r.to > lines.length) return 'line past end';
    if (redirect) {
      const dest = fileLines(outRoot, r.path);
      if (!dest || dest.length < r.to) return 'differs in destination';
      for (let i = r.from - 1; i < r.to; i++) if (dest[i] !== lines[i]) return 'differs in destination';
    }
    return null;
  };
  // A fact on an env template may name keys, never quote a value.
  const quotesEnv = (fact, ref) => {
    if (kindOf.get(ref.path) !== 'env-template' && !ENV_TEMPLATES.has(ref.path.split('/').pop())) return false;
    const lines = linesOf(fs.readFileSync(path.join(repo, ref.path), 'utf8')).slice(ref.from - 1, ref.to);
    return lines.some((l) => {
      const m = /^\s*(?:export\s+)?[A-Za-z_][\w.]*\s*=\s*(.*)$/.exec(l);
      // A quoted value ends at its closing quote; an unquoted one at an inline ` #` comment.
      const raw = m ? m[1].trim() : '';
      const q = /^(['"])(.*?)\1/.exec(raw);
      const v = q ? q[2] : raw.replace(/\s+#.*$/, '');
      return v !== '' && String(fact).includes(v);
    });
  };

  const found = new Map(ITEMS.map((i) => [i, []]));
  const unknowns = new Map(ITEMS.map((i) => [i, []]));
  const dropped = [];
  const cites = new Map();
  let un = 0;
  for (const f of facts) {
    if (!f || typeof f !== 'object') continue;
    if (f.status === 'unknown') un++;
    const evidence = one(f.evidence);
    const drop = (reason, fact = one(f.fact)) => dropped.push({ item: f.item, fact, evidence, reason });
    if (!ITEMS.includes(f.item)) { drop('unknown item'); continue; }
    if (f.status === 'found') {
      const why = checkRef(evidence);
      if (why) { drop(why); continue; }
      const ref = parseRef(evidence);
      if (quotesEnv(f.fact, ref)) { drop('quotes an env value', '(withheld — quotes an env value)'); continue; }
      found.get(f.item).push({ fact: one(f.fact), evidence });
      cites.set(ref.path, (cites.get(ref.path) || 0) + 1);
    } else if (f.status === 'unknown') {
      unknowns.get(f.item).push({ id: `u${un}`, item: f.item, fact: one(f.fact), resolveBy: one(f.resolveBy) || 'the Operator', reader: true });
    } else drop('unknown status');
  }
  const defaultFact = readerStatus === 'failed' ? 'not read — infra reader failed; rerun' : 'not visible in the repository';
  ITEMS.forEach((item, k) => {
    if (!found.get(item).length && !unknowns.get(item).length) unknowns.get(item).push({ id: `d${k + 1}`, item, fact: defaultFact, resolveBy: 'the Operator', reader: false });
  });

  const statedBy = new Map(ITEMS.map((i) => [i, []]));
  stated.forEach((s, i) => {
    const n = `stated fact ${i + 1}`;
    const list = unknowns.get(s.item);
    if (s.answers) {
      const owner = [...unknowns.values()].flat().find((u) => u.id === s.answers);
      if (!owner) throw new Error(`${n}: answers ${s.answers} names no unknown row`);
      if (owner.item !== s.item) throw new Error(`${n}: answers ${s.answers} is a ${owner.item} row, not ${s.item}`);
      list.splice(list.indexOf(owner), 1);
    } else {
      const d = list.find((u) => !u.reader);
      if (d) list.splice(list.indexOf(d), 1);
    }
    statedBy.get(s.item).push(s);
  });

  const rows = [];
  for (const item of ITEMS) {
    for (const f of found.get(item)) rows.push(`| ${cell(item)} | found | ${cell(f.fact)} | ${tick(f.evidence)} |`);
    for (const s of statedBy.get(item)) rows.push(`| ${cell(item)} | stated | ${cell(s.fact)} | ${cell(`${one(s.who)}, ${s.date}`)} |`);
    for (const u of unknowns.get(item)) {
      const fact = u.reader ? `${u.fact} — not visible in the repository` : u.fact;
      rows.push(`| ${cell(item)} | unknown | ${cell(fact)} | ${cell(`ask ${u.resolveBy}`)} |`);
    }
  }
  const fileLinesOut = manifest.length
    ? manifest.map((f) => {
      const n = cites.get(f.path) || 0;
      const what = readerStatus === 'failed' ? 'routed — coverage unavailable (reader failed)'
        : n ? `cited by ${n} ${n === 1 ? 'fact' : 'facts'}` : 'routed — no surviving citation';
      return `- ${tick(f.path)} (${f.kind}) — ${what}`;
    })
    : ['- none routed'];
  const reader = readerStatus === 'failed' ? 'failed — rerun' : manifest.length ? `ran over ${manifest.length} files` : 'no infrastructure files routed';
  const text = [
    '---',
    'status: populated',
    `populated_by: ${by}`,
    `render_id: ${crypto.randomBytes(8).toString('hex')}`,
    'description: Existing infrastructure — every fact with its source and status (found / stated / unknown)',
    '---',
    '',
    '# Existing infrastructure',
    '',
    '> Facts, not decisions. `found` — seen in the repository at `path:line`. `stated` — a person\'s',
    '> word or a runbook, with name and date; never verified. `unknown` — not visible in the',
    '> repository (never "absent"); the Source names who could resolve it.',
    '> Local launch proof: `/maintain:checks-verification` — not this file.',
    `> Reader: ${reader}. Written ${date}.`,
    '',
    '## Checklist',
    '| Item | Status | Fact | Source |',
    '|---|---|---|---|',
    ...rows,
    '',
    '## Files read',
    ...fileLinesOut,
    '',
  ].join('\n');

  if (update != null) writeReplace(target, text);
  else createExclusive(target, text);
  const left = [...unknowns.values()].flat();
  return {
    path: target,
    sha256: sha256(Buffer.from(text, 'utf8')),
    reconstructed,
    readerStatus,
    counts: { found: [...found.values()].flat().length, stated: stated.length, unknown: left.length },
    dropped,
    uncited: manifest.filter((f) => !cites.get(f.path)).map((f) => f.path),
    unknownItems: left.map((u) => ({ id: u.id, item: u.item, fact: u.fact, resolveBy: u.resolveBy })),
  };
}

function main(argv) {
  const [cmd, ...rest] = argv;
  const allowed = { route: ['--files-from', '--repo', '--cap', '--keep'], render: ['--analysis', '--infra-files', '--repo', '--out-root', '--stated', '--update', '--expect-sha', '--date', '--by'] }[cmd];
  if (!allowed) throw new Error('usage: route --files-from <list> [--repo <dir>] [--cap <n>] [--keep <list>] | render --analysis <f> --infra-files <f> --repo <dir> [--out-root <dir>] [--stated <f>] [--update <path> --expect-sha <hex>] [--date YYYY-MM-DD] [--by <command>]');
  const opt = {};
  for (let i = 0; i < rest.length; i++) {
    if (!allowed.includes(rest[i]) || rest[i + 1] === undefined) throw new Error(`unknown or incomplete option ${rest[i]}`);
    opt[rest[i].slice(2)] = rest[++i];
  }
  const readText = (f) => { try { return fs.readFileSync(f, 'utf8'); } catch (e) { throw new Error(`cannot read ${f}: ${e.message}`); } };
  const readJson = (f) => { const t = readText(f); try { return JSON.parse(t); } catch (e) { throw new Error(`cannot read ${f}: ${e.message}`); } };
  const readList = (f) => { const t = readText(f); return (t.includes('\0') ? t.split('\0') : t.split(/\r?\n/)).filter(Boolean); };
  let result;
  if (cmd === 'route') {
    if (!opt['files-from']) throw new Error('--files-from is required');
    const cap = opt.cap === undefined ? 60 : Number(opt.cap);
    if (!Number.isInteger(cap) || cap < 1) throw new Error(`--cap must be a positive integer, got ${opt.cap}`);
    result = route(readList(opt['files-from']), { repo: opt.repo || null, cap, keep: opt.keep ? readList(opt.keep) : [] });
  } else {
    if (!opt.analysis || !opt['infra-files'] || !opt.repo) throw new Error('--analysis, --infra-files and --repo are required');
    if (!opt.update !== !opt['expect-sha']) throw new Error('--update and --expect-sha go together');
    const inf = readJson(opt['infra-files']);
    const infraFiles = Array.isArray(inf) ? inf : inf && Array.isArray(inf.infraFiles) ? inf.infraFiles : null;
    if (!infraFiles) throw new Error(`${opt['infra-files']}: expected the route output or an array of files`);
    result = render({
      analysis: readJson(opt.analysis), infraFiles, repo: opt.repo, outRoot: opt['out-root'] || opt.repo,
      stated: opt.stated ? readJson(opt.stated) : [], update: opt.update || null, expectSha: opt['expect-sha'] || null,
      date: opt.date || new Date().toISOString().slice(0, 10), by: opt.by,
    });
  }
  process.stdout.write(`${JSON.stringify(result, null, 2)}\n`);
}

const self = (() => { try { return fs.realpathSync(process.argv[1] || ''); } catch { return ''; } })();
if (self && self === fs.realpathSync(fileURLToPath(import.meta.url))) {
  try { main(process.argv.slice(2)); } catch (e) { process.stderr.write(`infra-facts: ${e.message}\n`); process.exit(2); }
}
