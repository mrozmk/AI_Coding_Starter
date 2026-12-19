// The Jira issue reader of an adopted row (#468, .agents/reference/jira-adoption.md): reads one
// issue as the Jira MCP (`jira_get_issue`) or the REST API returns it — flat, `fields`-nested or an
// MCP `{ "result": "<json>" }` envelope; the description as Markdown or ADF — and prints its
// acceptance criteria (the top-level bullets under the first unfenced `## Acceptance` /
// `## Acceptance Criteria` heading, any level and case), the description outside that section and
// the agreed revision `<KEY> rev <updated> · criteria sha <sha12 of the criteria joined by \n>`.
// `--description-only` reads only the description (no acceptance section needed) — the read when
// the criteria are local-owned and the description client-owned. The exported `extract` (#470,
// `/jira triage`) reads prose and criteria apart and never throws for content.
// Node builtins only — standalone: it imports neither the checker nor the Jira skill scripts.
//
//   node .claude/lib/jira-criteria.mjs --issue <file> --key <KEY> [--description-only]
//   stdout: { key, updated, sha, criteria, description, dropped, revision } (default)
//           { key, updated, description } (--description-only)
//   exit 0 = read · 1 = the issue cannot be read (one stderr line) · 2 = usage

import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const USAGE = 'usage: jira-criteria.mjs --issue <file> --key <KEY> [--description-only]';
const ACCEPTANCE = /^(#{1,6})\s+acceptance(\s+criteria)?\s*:?\s*$/i;
const HEADING = /^(#{1,6})\s/;
const MARKER = /^(\s*)(?:[-*+]|\d+[.)])\s+/;
const FENCE_OPEN = /^ {0,3}(`{3,}|~{3,})/;
const FENCE_CLOSE = /^ {0,3}(`{3,}|~{3,})\s*$/;
const LISTS = new Set(['bulletList', 'orderedList']);

class ReadError extends Error {}
const fail = (msg) => { throw new ReadError(msg); };

function parseArgs(argv) {
  const args = {};
  for (let i = 0; i < argv.length; i += 1) {
    const a = argv[i];
    if (a === '--description-only') { args.descriptionOnly = true; continue; }
    if ((a === '--issue' || a === '--key') && i + 1 < argv.length) { args[a.slice(2)] = argv[i + 1]; i += 1; continue; }
    return null;
  }
  return args.issue && args.key ? args : null;
}

/** Per line: true when it is a fence line or inside a fenced code block (CommonMark fences). */
function fenceMask(lines) {
  let open = null;
  return lines.map((line) => {
    if (open) {
      const c = FENCE_CLOSE.exec(line);
      if (c && c[1][0] === open.ch && c[1].length >= open.len) open = null;
      return true;
    }
    const o = FENCE_OPEN.exec(line);
    if (!o || (o[1][0] === '`' && line.slice(o[0].length).includes('`'))) return false;
    open = { ch: o[1][0], len: o[1].length };
    return true;
  });
}

// ---- ADF → Markdown lines ------------------------------------------------------------------------
function inlineText(node) {
  if (node.type === 'text') {
    const text = node.text ?? '';
    // A code mark is literal: hand it on as a code span, so the emphasis rules skip it.
    return (node.marks ?? []).some((m) => m?.type === 'code') ? codeSpan(text) : text;
  }
  if (node.type === 'hardBreak') return ' ';
  return null;
}
/** `text` as a Markdown code span: a backtick run longer than any inside it, padded when it touches one. */
function codeSpan(text) {
  if (!text) return text;
  const run = '`'.repeat(Math.max(0, ...(text.match(/`+/g) ?? []).map((r) => r.length)) + 1);
  const pad = text.startsWith('`') || text.endsWith('`') ? ' ' : '';
  return `${run}${pad}${text}${pad}${run}`;
}
function inlines(nodes) {
  let out = '';
  for (const n of nodes ?? []) {
    const t = inlineText(n);
    if (t === null) return { bad: n.type ?? 'unknown' };
    out += t;
  }
  return { text: out };
}
function listLines(node, depth) {
  const out = [];
  for (const item of node.content ?? []) {
    if (item.type !== 'listItem') return { bad: item.type ?? 'unknown' };
    const parts = [];
    const nested = [];
    for (const c of item.content ?? []) {
      if (c.type === 'paragraph') {
        const r = inlines(c.content);
        if (r.bad) return r;
        parts.push(r.text);
      } else if (LISTS.has(c.type)) {
        const r = listLines(c, depth + 1);
        if (r.bad) return r;
        nested.push(...r.lines);
      } else return { bad: c.type ?? 'unknown' };
    }
    out.push(`${'  '.repeat(depth)}- ${parts.join(' ')}`, ...nested);
  }
  return { lines: out };
}
function blockLines(node) {
  if (node.type === 'paragraph') { const r = inlines(node.content); return r.bad ? r : { lines: [r.text] }; }
  if (node.type === 'heading') {
    const r = inlines(node.content);
    const level = Math.min(Math.max(Number(node.attrs?.level) || 1, 1), 6);
    return r.bad ? r : { lines: [`${'#'.repeat(level)} ${r.text}`] };
  }
  if (LISTS.has(node.type)) return listLines(node, 0);
  return { bad: node.type ?? 'unknown' };
}
/** ADF `doc` → `{ lines, bad }`; an undecodable block becomes an empty line, listed in `bad` by index. */
function adfLines(doc, key) {
  if (!Array.isArray(doc.content)) fail(`jira-criteria: ${key} has a description that is neither Markdown nor ADF`);
  const lines = [];
  const bad = [];
  doc.content.forEach((node, i) => {
    if (i) lines.push('');
    const r = blockLines(node ?? {});
    if (r.bad) { bad.push({ i: lines.length, type: r.bad }); lines.push(''); } else lines.push(...r.lines);
  });
  return { lines, bad };
}

// ---- criteria ------------------------------------------------------------------------------------
function normalise(text) {
  // A code span is literal: set it aside so the emphasis rules never touch its `*` or `_`.
  const code = [];
  return text
    .replace(/^\[[ xX]\]\s+/, '')
    // Opening and closing backtick runs of equal length; one padding space each side is dropped.
    .replace(/(?<!`)(`+)(?!`)([\s\S]*?[^`])\1(?!`)/g, (_, run, c) => {
      const body = c.length > 1 && c.startsWith(' ') && c.endsWith(' ') && c.trim() ? c.slice(1, -1) : c;
      return `\u0000${code.push(body) - 1}\u0000`;
    })
    .replace(/\[([^\]]*)\]\([^)]*\)/g, '$1')
    // Asterisk emphasis only between flanking delimiters: `*.pdf and *.png`, `2**10` stay literal.
    .replace(/(^|[^\w*])\*\*(?=\S)([^*]*?\S)\*\*(?![\w*])/g, '$1$2')
    .replace(/__([^_]+)__/g, '$1')
    .replace(/(^|[^\w*])\*(?=\S)([^*]*?\S)\*(?![\w*])/g, '$1$2')
    .replace(/(^|[^\w])_([^_\s][^_]*)_(?![\w])/g, '$1$2')
    .replace(/\u0000(\d+)\u0000/g, (_, i) => code[Number(i)])
    .replace(/\s+/g, ' ')
    .trim();
}

/** The acceptance section `[start, end)` of `lines` (start = the heading), or null. */
function sectionOf(lines, fenced) {
  const start = lines.findIndex((l, i) => !fenced[i] && ACCEPTANCE.test(l));
  if (start < 0) return null;
  const level = ACCEPTANCE.exec(lines[start])[1].length;
  let end = start + 1;
  while (end < lines.length && (fenced[end] || !(HEADING.test(lines[end]) && HEADING.exec(lines[end])[1].length <= level))) end += 1;
  return { start, end };
}

function criteriaOf(lines, fenced, { start, end }) {
  const idx = [];
  for (let i = start + 1; i < end; i += 1) idx.push(i);
  const indents = idx.filter((i) => !fenced[i]).map((i) => MARKER.exec(lines[i])?.[1].length).filter((n) => n !== undefined);
  if (!indents.length) return [];
  const top = Math.min(...indents);
  const items = [];
  let cur = null;
  let blank = false;
  for (const i of idx) {
    const l = lines[i];
    if (l.trim() === '') { blank = true; continue; }
    const afterBlank = blank;
    blank = false;
    if (!fenced[i] && HEADING.test(l)) { cur = null; continue; }
    const m = fenced[i] ? null : MARKER.exec(l);
    if (m && m[1].length === top) { cur = [l.slice(m[0].length)]; items.push(cur); continue; }
    // Text at the list's own indent after a blank line is prose that follows the list, not the item.
    if (afterBlank && !m && l.length - l.trimStart().length <= top) { cur = null; continue; }
    if (cur) cur.push(l.trim().replace(MARKER, ''));
  }
  return items.map((parts) => normalise(parts.join(' '))).filter((c) => c !== '');
}

// ---- issue ---------------------------------------------------------------------------------------
function unwrap(raw) {
  let x = raw;
  if (x && typeof x === 'object' && typeof x.result === 'string') {
    try { x = JSON.parse(x.result); } catch { fail('jira-criteria: the issue wraps a result that is not JSON'); }
  }
  if (!x || typeof x !== 'object') fail('jira-criteria: the input is not an issue');
  const f = x.fields && typeof x.fields === 'object' ? x.fields : {};
  return { key: x.key, updated: f.updated ?? x.updated, description: f.description ?? x.description, summary: x.summary ?? f.summary };
}

const sha12 = (text) => crypto.createHash('sha256').update(text).digest('hex').slice(0, 12);
const hasDescription = (d) => d !== undefined && d !== null && (typeof d === 'string' || typeof d === 'object');

/** The issue's identity (key must be `wantKey` — throws otherwise) and its raw fields. */
function identify(raw, wantKey) {
  const issue = unwrap(raw);
  const key = typeof issue.key === 'string' ? issue.key.trim() : '';
  if (!key) fail('jira-criteria: the issue has no key');
  if (key !== wantKey) fail(`jira-criteria: the issue key ${key} is not --key ${wantKey}`);
  const updated = typeof issue.updated === 'string' ? issue.updated.trim() : '';
  return { issue, key, updated };
}

/** A description split at its acceptance section: the text outside it, the dropped ADF nodes, and the criteria or why there are none. */
function split(d, key) {
  const { lines, bad } = typeof d === 'string'
    ? { lines: d.split('\n').map((l) => l.replace(/\r$/, '')), bad: [] }
    : adfLines(d, key);
  const fenced = fenceMask(lines);
  const section = sectionOf(lines, fenced);
  const inSection = (i) => section !== null && i >= section.start && i < section.end;
  const badAt = new Set(bad.map((b) => b.i));
  const description = lines.filter((l, i) => !inSection(i) && !badAt.has(i)).join('\n').trim();
  const dropped = bad.filter((b) => !inSection(b.i)).map((b) => b.type);
  let error = null;
  let criteria = [];
  const inner = bad.find((b) => inSection(b.i));
  if (!section) error = `jira-criteria: ${key} has no acceptance heading (## Acceptance or ## Acceptance Criteria)`;
  else if (inner) error = `jira-criteria: undecodable ADF node ${inner.type} in the acceptance section`;
  else {
    criteria = criteriaOf(lines, fenced, section);
    if (!criteria.length) error = `jira-criteria: ${key} has no acceptance bullet under its heading`;
  }
  return { description, dropped, error, criteria };
}

export function readIssue(raw, wantKey, { descriptionOnly = false } = {}) {
  const { issue, key, updated } = identify(raw, wantKey);
  if (!updated) fail(`jira-criteria: ${key} has no updated`);
  const d = issue.description;
  if (!hasDescription(d)) fail(`jira-criteria: ${key} has no description`);
  const { description, dropped, error, criteria } = split(d, key);
  if (descriptionOnly) {
    if (dropped.length) fail(`jira-criteria: undecodable ADF node ${dropped[0]} in the description`);
    if (!description) fail(`jira-criteria: ${key} has no description outside the acceptance section`);
    return { key, updated, description };
  }
  if (error) fail(error);
  const sha = sha12(criteria.join('\n'));
  return { key, updated, sha, criteria, description, dropped, revision: `${key} rev ${updated} · criteria sha ${sha}` };
}

/**
 * Prose and criteria of an issue apart (#470 triage): `{ key, updated, prose: { sha, partial },
 * criteria: { sha, criteria } | { error } }`. Throws only for identity (no key, another key); a
 * content problem is a criteria `error` or a `partial` prose, never a throw.
 */
export function extract(raw, wantKey) {
  const { issue, key, updated } = identify(raw, wantKey);
  const summary = typeof issue.summary === 'string' ? issue.summary : '';
  const d = issue.description;
  let parts;
  if (!hasDescription(d)) parts = { description: '', dropped: [], error: `jira-criteria: ${key} has no description`, criteria: [] };
  else {
    try { parts = split(d, key); } catch (err) {
      if (!(err instanceof ReadError)) throw err;
      parts = { description: '', dropped: ['doc'], error: err.message, criteria: [] };
    }
  }
  const prose = { sha: sha12(`${summary}\n${parts.description}`), partial: parts.dropped.length > 0 };
  const criteria = parts.error ? { error: parts.error } : { sha: sha12(parts.criteria.join('\n')), criteria: parts.criteria };
  return { key, updated, prose, criteria };
}

export function main(argv = process.argv.slice(2)) {
  const args = parseArgs(argv);
  if (!args) { console.error(USAGE); return 2; }
  try {
    let raw;
    try { raw = JSON.parse(fs.readFileSync(path.resolve(args.issue), 'utf8')); } catch (err) { fail(`jira-criteria: ${args.issue} is not a readable JSON issue (${err.message.split('\n')[0]})`); }
    console.log(JSON.stringify(readIssue(raw, args.key, { descriptionOnly: args.descriptionOnly === true })));
    return 0;
  } catch (err) {
    if (!(err instanceof ReadError)) throw err;
    console.error(err.message);
    return 1;
  }
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try {
    process.exitCode = main();
  } catch (err) {
    console.error(`jira-criteria: ${err.message}`);
    process.exitCode = 1;
  }
}
