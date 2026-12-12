// The Node face of `backlog-source.sh owner` (rules: .agents/reference/plan-owner.md). It never reads
// workflow.backlog_source itself — the resolver next to this module is the key's only reader — and it
// never caches: every call is a fresh read, so a write-time re-check (R6) sees the current owner.
// Node builtins only — ships to every downstream.

import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

// Physical, so a symlinked lib still finds its resolver.
const HERE = path.dirname(fs.realpathSync(fileURLToPath(import.meta.url)));
const OWNERS = ['local', 'tracker', 'none', 'legacy', 'invalid'];
const KEYS = ['owner', 'backlog_file', 'repair'];

export const RESOLVER_REPAIR = 'plan-owner resolver missing or older than this command — run /maintain:sync-from-starter';

function backlogFileOf(root) {
  try { return fs.statSync(path.join(root, '.agents', 'backlog.md')).size > 0 ? 'present' : 'absent'; } catch { return 'absent'; }
}

/** The three records of a well-formed answer, or null on any protocol violation. */
function parseOwner(stdout) {
  const lines = stdout.replace(/\n$/, '').split('\n');
  if (lines.length !== KEYS.length) return null;
  const rec = {};
  for (let i = 0; i < lines.length; i += 1) {
    const eq = lines[i].indexOf('=');
    if (eq < 0 || lines[i].slice(0, eq) !== KEYS[i]) return null;
    rec[KEYS[i]] = lines[i].slice(eq + 1);
  }
  if (!OWNERS.includes(rec.owner) || !['present', 'absent'].includes(rec.backlog_file) || rec.repair === '') return null;
  const quiet = ['local', 'none', 'legacy'].includes(rec.owner);
  if (quiet !== (rec.repair === 'none') && rec.owner !== 'tracker') return null;
  return { owner: rec.owner, backlogFile: rec.backlog_file, repair: rec.repair === 'none' ? null : rec.repair };
}

/** The plan owner of `root` → {owner, backlogFile, repair|null}; anything but a well-formed answer is `invalid`. */
export function planOwner(root) {
  const abs = path.resolve(root);
  const script = path.join(HERE, 'backlog-source.sh');
  const fail = { owner: 'invalid', backlogFile: backlogFileOf(abs), repair: RESOLVER_REPAIR };
  if (!fs.existsSync(script)) return fail;
  const r = spawnSync('bash', [script, 'owner', '--root', abs], { encoding: 'utf8' });
  if (r.error || r.status !== 0) return fail;
  return parseOwner(r.stdout ?? '') ?? fail;
}

/** True when the owner makes `.agents/backlog.md` the plan (`local`, `legacy` — R1, R3). */
export const backlogIsPlan = (owner) => owner === 'local' || owner === 'legacy';

/** null when the backlog may be written (`local`, `legacy`), else the one-line refusal for stderr. */
export function refuseUnlessLocal(root, what) {
  const { owner, repair } = planOwner(root);
  if (backlogIsPlan(owner)) return null;
  return `refused: plan owner ${owner} — no backlog write (${what})${repair ? `; repair: ${repair}` : ''}`;
}

// The physical path of `p`, or of its nearest existing ancestor joined with the rest.
function physical(p) {
  const abs = path.resolve(p);
  let head = abs;
  const tail = [];
  for (;;) {
    try { return path.join(fs.realpathSync.native(head), ...tail); } catch { /* climb */ }
    const up = path.dirname(head);
    if (up === head) return abs;
    tail.unshift(path.basename(head));
    head = up;
  }
}

const inside = (base, p) => { const rel = path.relative(base, p); return rel === '' || (rel.split(path.sep)[0] !== '..' && !path.isAbsolute(rel)); };
const overlaps = (a, b) => inside(a, b) || inside(b, a);

/** True when `p` lies inside the installed `.agents/backlog.md` or `.agents/backlog/` of `root`. */
export function insideInstalledBacklog(root, p) {
  const agents = physical(path.join(root, '.agents'));
  const target = physical(p);
  return inside(path.join(agents, 'backlog.md'), target) || inside(path.join(agents, 'backlog'), target);
}

/** True when a candidate's backlog.md or backlog/ (physical, both directions) meets the installed backlog. */
export function overlapsInstalledBacklog(root, candidateDir) {
  const agents = physical(path.join(root, '.agents'));
  const installed = [path.join(agents, 'backlog.md'), path.join(agents, 'backlog')];
  const parts = [physical(path.join(candidateDir, 'backlog.md')), physical(path.join(candidateDir, 'backlog'))];
  return parts.some((c) => installed.some((i) => overlaps(c, i)));
}
