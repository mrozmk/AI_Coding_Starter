// The only write of `.agents/memory/architecture.md` by /setup:create-CLAUDE_MD: takes the new body and
// keeps the four sections /setup:map-codebase owns byte-identical from the existing file (an owned old
// section replaces a same-named new one in place, else it is appended). Headings inside fenced code
// are not headings. Never writes any path but --write. Node builtins only.
//
//   node .claude/lib/architecture-keep.mjs --new <f> --write <path> [--root <dir>]   (--root: the cwd)
//   stdout: summary JSON { path, kept, replaced, appended }
//   exit 2 = usage or refusal (one `architecture-keep: <reason>` line), nothing written

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { writeReplace } from './coding-standards-render.mjs';
import { fenceScanner } from './backlog-check.mjs';

export const OWNED = ['## Topology', '## Service & Integration Map', '## Infrastructure', '## Data Model'];

const inside = (realRoot, real) => real === realRoot || real.startsWith(realRoot + path.sep);
const lstat = (p) => { try { return fs.lstatSync(p); } catch { return null; } };

// `head` = everything before the first `## ` heading outside a fence; each section runs to the next one.
// Slices come from the original text, so line endings and bytes are preserved.
export function sections(text) {
  const lines = text.match(/[^\n]*\n|[^\n]+$/g) || [];
  const scan = fenceScanner();
  const list = [];
  let head = '';
  for (const line of lines) {
    const bare = line.replace(/\r?\n$/, '');
    const fenced = scan(bare);
    if (!fenced && bare.startsWith('## ')) list.push({ heading: bare.trim(), text: line });
    else if (list.length) list[list.length - 1].text += line;
    else head += line;
  }
  return { head, list };
}

export function keepSections(oldText, newText) {
  const old = new Map();
  for (const s of sections(oldText).list) if (OWNED.includes(s.heading) && !old.has(s.heading)) old.set(s.heading, s.text);
  const fresh = sections(newText);
  const list = fresh.list.map((s) => ({ ...s, kept: false }));
  const kept = [];
  const replaced = [];
  const appended = [];
  for (const h of OWNED) {
    if (!old.has(h)) continue;
    kept.push(h);
    const i = list.findIndex((s) => s.heading === h);
    if (i >= 0) { list[i] = { heading: h, text: old.get(h), kept: true }; replaced.push(h); } else appended.push(h);
  }
  // A kept section with no final newline gets one outside its preserved bytes, so the next heading stays one.
  let text = fresh.head + list.map((s, i) => (s.kept && i < list.length - 1 && !s.text.endsWith('\n') ? `${s.text}\n` : s.text)).join('');
  for (const h of appended) {
    if (text && !text.endsWith('\n')) text += '\n';
    if (text && !text.endsWith('\n\n')) text += '\n';
    text += old.get(h);
  }
  return { text, kept, replaced, appended };
}

function safeTarget(root, target) {
  const base = path.resolve(root);
  const realRoot = fs.realpathSync(base);
  const rel = path.relative(base, target);
  if (!rel || rel.startsWith('..') || path.isAbsolute(rel)) throw new Error(`unsafe output: ${target} is outside ${root}`);
  const segs = rel.split(path.sep);
  let cur = base;
  for (let i = 0; i < segs.length; i++) {
    cur = path.join(cur, segs[i]);
    const st = lstat(cur);
    if (!st) return;
    const last = i === segs.length - 1;
    if (st.isSymbolicLink() || (last ? !st.isFile() : !st.isDirectory()) || (!last && !inside(realRoot, fs.realpathSync(cur)))) {
      throw new Error(`unsafe output: ${cur} is a symlink, not a ${last ? 'file' : 'directory'} or outside ${root}`);
    }
  }
}

function main(argv) {
  const opt = {};
  for (let i = 0; i < argv.length; i++) {
    if (!['--new', '--write', '--root'].includes(argv[i]) || argv[i + 1] === undefined) throw new Error(`unknown or incomplete option ${argv[i]} — usage: --new <f> --write <path> [--root <dir>]`);
    opt[argv[i].slice(2)] = argv[++i];
  }
  if (!opt.new || !opt.write) throw new Error('--new and --write are required');
  const target = path.resolve(opt.write);
  safeTarget(opt.root || '.', target);
  let newText;
  try { newText = fs.readFileSync(opt.new, 'utf8'); } catch (e) { throw new Error(`cannot read ${opt.new}: ${e.message}`); }
  const oldText = lstat(target) ? fs.readFileSync(target, 'utf8') : null;
  const res = oldText === null ? { text: newText, kept: [], replaced: [], appended: [] } : keepSections(oldText, newText);
  fs.mkdirSync(path.dirname(target), { recursive: true });
  writeReplace(target, res.text);
  process.stdout.write(`${JSON.stringify({ path: target, kept: res.kept, replaced: res.replaced, appended: res.appended }, null, 2)}\n`);
}

const self = (() => { try { return fs.realpathSync(process.argv[1] || ''); } catch { return ''; } })();
if (self && self === fs.realpathSync(fileURLToPath(import.meta.url))) {
  try { main(process.argv.slice(2)); } catch (e) { process.stderr.write(`architecture-keep: ${e.message}\n`); process.exit(2); }
}
