#!/usr/bin/env node
// Extract the Jira creates of an approved /brainstorm-ba requirements spec: one jira_create_issue
// payload per ready Task block of its `## Tasks`, the description being the bytes between the
// block's body markers, unchanged (#462). Read by /jira create --ba-spec (references/ba-create-pattern.md).
//
//   node ba-tasks.mjs <spec> [--task <id>]
//
// Exits 0 ok (JSON {spec, tasks, held} on stdout) · 1 refusal (every problem on stderr, nothing on
// stdout) · 2 usage / unreadable spec. Read-only: no network, no write.
import { readFileSync } from 'node:fs';
import { fenceScanner, JIRA_ISSUE_KEY_SOURCE } from '../../../lib/backlog-check.mjs';

const usage = 'usage: node ba-tasks.mjs <spec> [--task <id>]';
const die = (msg) => { process.stderr.write(`ba-tasks: ${msg}\n`); process.exit(2); };

const args = process.argv.slice(2);
let specPath;
let only;
for (let i = 0; i < args.length; i += 1) {
  if (args[i] === '--task') {
    only = args[i + 1];
    if (!/^T\d+$/.test(only ?? '')) die(usage);
    i += 1;
  } else if (args[i].startsWith('-') || specPath !== undefined) {
    die(usage);
  } else {
    specPath = args[i];
  }
}
if (specPath === undefined) die(usage);
let text;
try { text = readFileSync(specPath, 'utf8'); } catch { die(`cannot read ${specPath}`); }

const refuse = (problems) => {
  for (const p of problems) process.stderr.write(`ba-tasks: ${p}\n`);
  process.exit(1);
};

const raw = text.split('\n');
const starts = [];
for (let i = 0, off = 0; i < raw.length; off += raw[i].length + 1, i += 1) starts.push(off);
const lines = raw.map((l) => l.replace(/\r$/, ''));

const HEADING = /^### (T\d+) — (.+)$/;
const FIELD = /^- \*\*(State|Size|Target):\*\* ?(.*)$/;
const BODY_FIELD = /^- \*\*Body:\*\*\s*$/;
const problems = [];
const blocks = [];
const scan = fenceScanner();
let headerEnd = lines.length;
let tasksSections = 0;
let inTasks = false;
let cur = null;
let body = null; // { block, start } while inside an open body

for (let i = 0; i < lines.length; i += 1) {
  const line = lines[i];
  const fenced = scan(raw[i]);
  if (body) {
    if (!fenced && line === `<!-- /body:${body.block.id} -->`) {
      body.block.description = text.slice(body.start, starts[i]);
      body.block.closed = true;
      body = null;
    }
    continue;
  }
  if (!fenced && inTasks && /^## T\d+\b/.test(line)) {
    // a Task heading one level too high must not end ## Tasks and drop the Tasks after it
    problems.push(`stray line ${i + 1}: "${line.slice(0, 40)}"`);
    cur = null;
    continue;
  }
  if (!fenced && /^## /.test(line)) {
    if (headerEnd === lines.length) headerEnd = i;
    inTasks = /^## Tasks\s*$/.test(line);
    if (inTasks) {
      tasksSections += 1;
      if (tasksSections > 1) inTasks = false;
    }
    cur = null;
    continue;
  }
  if (!inTasks || line.trim() === '') continue;
  const stray = () => problems.push(`stray line ${i + 1}: "${line.slice(0, 40)}"`);
  if (fenced) { stray(); continue; }
  const h = HEADING.exec(line);
  if (h) {
    cur = { id: h[1], title: h[2].trimEnd(), State: [], Size: [], Target: [], Body: 0, opened: false, closed: false };
    blocks.push(cur);
    continue;
  }
  if (!cur || cur.opened) { stray(); continue; }
  const f = FIELD.exec(line);
  if (f) { cur[f[1]].push(f[2].trimEnd()); continue; }
  if (BODY_FIELD.test(line)) { cur.Body += 1; continue; }
  if (line === `<!-- body:${cur.id} -->`) {
    cur.opened = true;
    body = { block: cur, start: i + 1 < starts.length ? starts[i + 1] : text.length };
    continue;
  }
  stray();
}

// Header: everything before the first section heading.
const header = lines.slice(0, headerEnd);
const kinds = header.filter((l) => l.startsWith('**Kind:** '));
const statuses = header.filter((l) => l.startsWith('**Status:** '));
const headerProblems = [];
if (kinds.length !== 1 || !/^\*\*Kind:\*\* requirements\s*$/.test(kinds[0])) {
  headerProblems.push('not a requirements spec (no single **Kind:** requirements in the header)');
}
if (statuses.length !== 1 || !/^\*\*Status:\*\* Approved\b/.test(statuses[0])) {
  headerProblems.push('status is not Approved (or not a single **Status:** line) — approve it in /brainstorm-ba first');
}
if (headerProblems.length) refuse(headerProblems);

if (tasksSections === 0) problems.push('no ## Tasks section');
if (tasksSections > 1) problems.push('more than one ## Tasks section');
if (tasksSections > 0 && blocks.length === 0) {
  problems.push('## Tasks has no "### T<n> — <title>" block — not a Task-block spec (written before #462 or with a backlog)');
}

const TARGET = new RegExp(`^jira (Task|Bug) · parent (${JIRA_ISSUE_KEY_SOURCE}) · labels (.+)$`);
const seen = new Set();
const tasks = [];
const held = [];
for (const b of blocks) {
  const p = (msg) => problems.push(`${b.id}: ${msg}`);
  if (seen.has(b.id)) p('duplicate id');
  seen.add(b.id);
  if (b.title === '') p('empty title');
  for (const k of ['State', 'Size', 'Target']) {
    if (b[k].length === 0) p(`missing - **${k}:** line`);
    if (b[k].length > 1) p(`more than one - **${k}:** line`);
  }
  if (b.Body === 0) p('missing - **Body:** line');
  if (b.Body > 1) p('more than one - **Body:** line');
  if (!b.opened) p(`no <!-- body:${b.id} --> marker`);
  else if (!b.closed) p(`no closing <!-- /body:${b.id} --> marker`);
  else if (b.description.trim() === '') p('empty body');
  const size = b.Size.length === 1 ? b.Size[0] : null;
  if (size !== null && !/^(M|H|XH)$/.test(size)) p(`size "${size}" is not M, H or XH`);
  let ready = false;
  let ref = null;
  if (b.State.length === 1) {
    const s = b.State[0];
    const hm = /^held — (.+)$/.exec(s);
    if (s === 'ready') ready = true;
    else if (hm) ref = hm[1];
    else p(`state "${s}" is not "ready" or "held — <ref>"`);
  }
  if (ref !== null) { held.push({ id: b.id, title: b.title, size, held: ref }); continue; }
  if (!ready || b.Target.length !== 1) continue;
  const t = TARGET.exec(b.Target[0]);
  if (!t) { p('target is not "jira Task|Bug · parent <KEY> · labels …"'); continue; }
  const labels = t[3].trim() === '—' ? [] : t[3].split(',').map((l) => l.trim());
  const bad = labels.filter((l) => !/^\S+$/.test(l));
  for (const l of bad) p(`bad label "${l}"`);
  if (bad.length) continue;
  const parent = t[2];
  tasks.push({
    id: b.id,
    title: b.title,
    size,
    create: {
      project_key: parent.slice(0, parent.lastIndexOf('-')),
      summary: b.title,
      issue_type: t[1],
      description: b.description,
      additional_fields: JSON.stringify({ parent, ...(labels.length ? { labels } : {}) }),
    },
  });
}

let picked = tasks;
if (only !== undefined) {
  const h = held.find((x) => x.id === only);
  if (h) problems.push(`${only} is held — ${h.held}`);
  else if (!seen.has(only)) problems.push(`--task ${only}: no such Task in ## Tasks`);
  picked = tasks.filter((x) => x.id === only);
}
if (problems.length) refuse(problems);
process.stdout.write(`${JSON.stringify({ spec: specPath, tasks: picked, held }, null, 2)}\n`);
