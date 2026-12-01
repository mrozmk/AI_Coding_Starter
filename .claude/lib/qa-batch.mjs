// The batch resolver of `/qa-verify batch` (the feature check): reads, from git only, the
// first-parent commits of `<from>..HEAD` as batch units — a merge (its second parent is what it
// delivered) or a direct commit — with the files each unit brought in, the plans it added under
// `.agents/plans/done/`, each plan's source spec, `## RUNTIME WALK` state and pre-merge record. It
// writes nothing to git and spawns no shell. Node builtins, `./runtime-walk/walk.mjs` and the
// team-clone check of `./regression/run.mjs` only.
// Contract: .agents/reference/qa-evidence-families.md §7e and .claude/commands/qa-verify.md → Batch mode.
//
//   node .claude/lib/qa-batch.mjs resolve [--root <dir>] [--from <rev>] [--spec <path>]
//                                         [--records <dir>] [--count] [--out <file>]
//
//   `from`: --from, else (with --spec) the whole first-parent history, else the `to=` of the newest
//   complete feature run in --records (default <root>/.agents/handoffs) — a run with a record for
//   each of its approved groups and not a --spec run (`from=-`) —, else the newest tag of HEAD.
//   --count prints `units=<n> walk=<k> since=<sha7|-> (<from_source>)`; the JSON goes to --out,
//   else (without --count) to stdout.
//
// exit: 0 ok · 2 usage, not a work tree, a team clone · 3 a refusal (`qa-batch: <reason>` on stderr)

import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { sectionOf, parseSection } from './runtime-walk/walk.mjs';
import { isTeamClone } from './regression/run.mjs';

class UsageError extends Error {}
class Refusal extends Error {
  constructor(code, line) { super(line); this.code = code; }
}

// A --spec run writes `from=-`, so only a range run's marker matches.
const FEATURE_MARKER = /^qa-verify:v1 feature run=([0-9]{8}T[0-9]{6}Z) .* from=[0-9a-f]{40} to=([0-9a-f]{40})(?= |$)/;
const GROUP_LINE = /^- Run: .* · group ([0-9]+) of ([0-9]+)$/m;
// The run's own records: the clean-tree check never counts them (a clone without the handoffs exclude).
const OWN_RECORDS = ':(exclude,glob).agents/handoffs/qa-feature-*.md';

function git(root, args) {
  const r = spawnSync('git', ['-C', root, ...args], { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });
  return { ok: r.status === 0, out: (r.stdout ?? '').trim() };
}
const lines = (s) => s.split('\n').filter(Boolean);
const isAncestor = (root, a, b) => git(root, ['merge-base', '--is-ancestor', a, b]).ok;

function preflight(root) {
  if (isTeamClone(root)) throw new Refusal(2, 'qa-batch: run the feature check from the main checkout');
  const inside = git(root, ['rev-parse', '--is-inside-work-tree']);
  if (!inside.ok || inside.out !== 'true') throw new Refusal(2, `qa-batch: ${root} is not a git work tree`);
  const status = git(root, ['status', '--porcelain', '--untracked-files=all', '--', '.', OWN_RECORDS]);
  if (!status.ok || status.out) {
    throw new Refusal(3, 'qa-batch: the feature check reads the checkout — commit or stash first');
  }
}

function commitOf(root, rev) {
  const r = git(root, ['rev-parse', '--verify', '--quiet', `${rev}^{commit}`]);
  if (!r.ok || !r.out) throw new Refusal(3, `qa-batch: ${rev} is not a commit`);
  return r.out;
}

/**
 * The `to=` of the newest complete feature run that HEAD contains, or null. A run is complete when
 * it holds a record for each group 1..m of its `group <n> of <m>` lines, all with one `to=` — an
 * interrupted run, or one whose group records disagree, leaves the baseline where it was.
 */
function fromRecords(root, dir) {
  let names;
  try { names = fs.readdirSync(dir); } catch { return null; }
  const runs = new Map();
  for (const name of names) {
    if (!/^qa-feature-.*\.md$/.test(name)) continue;
    let text;
    try { text = fs.readFileSync(path.join(dir, name), 'utf8'); } catch { continue; }
    const m = FEATURE_MARKER.exec(text.trimEnd().split('\n').at(-1));
    const g = GROUP_LINE.exec(text);
    if (!m || !g) continue;
    const [, run, to] = m;
    const [n, of] = [Number(g[1]), Number(g[2])];
    const r = runs.get(run) ?? { to, of, groups: new Set(), mixed: false };
    if (r.to !== to || r.of !== of) r.mixed = true;
    r.groups.add(n);
    runs.set(run, r);
  }
  let best = null;
  for (const [run, r] of runs) {
    const complete = !r.mixed && r.of > 0 && r.groups.size === r.of && [...r.groups].every((n) => n >= 1 && n <= r.of);
    if (!complete || (best && best.run >= run)) continue;
    if (!isAncestor(root, r.to, 'HEAD')) continue;
    best = { run, to: r.to };
  }
  return best ? best.to : null;
}

function baseline(root, a) {
  if (a.from !== undefined) {
    const from = commitOf(root, a.from);
    if (!isAncestor(root, from, 'HEAD')) throw new Refusal(3, `qa-batch: ${a.from} is not in HEAD's history`);
    return { from, from_source: 'arg' };
  }
  if (a.spec !== undefined) return { from: null, from_source: 'spec' };
  const record = fromRecords(root, a.records ?? path.join(root, '.agents/handoffs'));
  if (record) return { from: record, from_source: 'record' };
  const tag = git(root, ['describe', '--tags', '--abbrev=0', 'HEAD']);
  if (tag.ok && tag.out) return { from: commitOf(root, tag.out), from_source: 'tag' };
  throw new Refusal(3, 'qa-batch: no baseline — give a revision: /qa-verify batch <rev>');
}

function walkOf(text) {
  const section = sectionOf(text);
  if (section === null) return { walk: 'absent' };
  try {
    const parsed = parseSection(section);
    if (parsed.none !== undefined) return { walk: 'none' };
    return { walk: 'present', walk_entries: parsed.entries.filter((e) => e.kind === 'flow' || e.kind === 'repro').length };
  } catch (err) {
    return { walk: 'malformed', walk_error: err.message };
  }
}

function planOf(root, delivered, file) {
  const text = git(root, ['show', `${delivered}:${file}`]).out;
  const spec = /^\*\*Source spec:\*\*\s*`([^`]+)`/m.exec(text);
  const record = `.agents/qa/${path.basename(file)}`;
  return {
    path: file,
    spec: spec ? spec[1] : null,
    ...walkOf(text),
    record: git(root, ['cat-file', '-e', `${delivered}:${record}`]).ok ? record : null,
  };
}

function units(root, from) {
  const range = from ? `${from}..HEAD` : 'HEAD';
  // One read for every unit: what each first-parent commit brought onto the line (its first parent
  // against the commit itself), with its parents and date.
  const log = git(root, ['log', '--first-parent', '--reverse', '--no-renames', '--diff-merges=first-parent',
    '--name-status', '--format=%x01%H %P %cI', range]).out;
  const list = [];
  for (const block of log.split('\x01').filter(Boolean)) {
    const [head, ...rows] = lines(block);
    const fields = head.split(' ');
    const date = fields.pop();
    const [commit, parent, second] = fields;
    if (!parent) continue; // a root commit delivered nothing to compare against
    const kind = second ? 'merge' : 'direct';
    const delivered = second ?? commit;
    const status = rows.map((row) => row.split('\t'));
    const files = status.map(([, f]) => f);
    const plans = status
      .filter(([s, f]) => s === 'A' && f.startsWith('.agents/plans/done/') && f.endsWith('.md'))
      .map(([, f]) => planOf(root, delivered, f));
    list.push({ commit, kind, parent, delivered, date, files, plans });
  }
  return list;
}

function cmdResolve(a) {
  const root = path.resolve(a.root ?? process.cwd());
  preflight(root);
  const head = commitOf(root, 'HEAD');
  const { from, from_source } = baseline(root, a);
  let list = units(root, from);
  if (a.spec !== undefined) {
    list = list.filter((u) => u.plans.some((p) => p.spec === a.spec));
    if (!list.length) throw new Refusal(3, `qa-batch: no merged plan names ${a.spec}`);
  }
  const result = { schema: 1, root, head, from, from_source, units: list };
  const json = `${JSON.stringify(result, null, 2)}\n`;
  if (a.out !== undefined) {
    fs.mkdirSync(path.dirname(path.resolve(a.out)), { recursive: true });
    fs.writeFileSync(a.out, json);
  }
  if (a.count) {
    // Screen entries are skipped by the feature check (B5), so only flows and repros count.
    const walk = list.filter((u) => u.plans.some((p) => p.walk === 'present' && p.walk_entries > 0)).length;
    process.stdout.write(`units=${list.length} walk=${walk} since=${from ? from.slice(0, 7) : '-'} (${from_source})\n`);
  } else if (a.out === undefined) process.stdout.write(json);
  return 0;
}

const COMMANDS = { resolve: cmdResolve };
const FLAGS = ['root', 'from', 'spec', 'records', 'out'];

function parseArgs(argv) {
  const [cmd, ...rest] = argv;
  if (!Object.hasOwn(COMMANDS, cmd ?? '')) throw new UsageError(cmd ? `unknown command ${cmd}` : 'a command is required');
  const a = { cmd };
  for (let i = 0; i < rest.length; i += 1) {
    if (rest[i] === '--count') { a.count = true; continue; }
    const flag = rest[i].startsWith('--') ? rest[i].slice(2) : null;
    if (!flag || !FLAGS.includes(flag)) throw new UsageError(`unknown argument ${rest[i]}`);
    if (i + 1 >= rest.length) throw new UsageError(`--${flag} needs a value`);
    a[flag] = rest[++i];
  }
  return a;
}

export function main(argv = process.argv.slice(2)) {
  try {
    const a = parseArgs(argv);
    return COMMANDS[a.cmd](a);
  } catch (err) {
    if (err instanceof UsageError) {
      process.stderr.write(`usage: qa-batch.mjs ${err.message} — see the header of ${fileURLToPath(import.meta.url)}\n`);
      return 2;
    }
    if (err instanceof Refusal) { process.stderr.write(`${err.message}\n`); return err.code; }
    throw err;
  }
}

const self = (p) => { try { return fs.realpathSync(p); } catch { return path.resolve(p); } };
if (process.argv[1] && self(process.argv[1]) === self(fileURLToPath(import.meta.url))) {
  try {
    process.exitCode = main();
  } catch (err) {
    process.stderr.write(`qa-batch: ${err.message}\n`);
    process.exitCode = 2;
  }
}
