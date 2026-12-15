#!/usr/bin/env node
// The tracker-history readiness line for /prime and the /prime-ba OWNER row (#465): the first matching
// row of the Readiness table (tracker-history.md → Distillation). Reads the committed record, the wiki's
// SCHEMA.md / index.md existence, the coverage record and the `hq-` lines of docs/discovery.md — never
// a wiki page body, never the private index store. Imports only node built-ins and discovery-ledger.mjs
// (tracker-history.mjs exits on a bad record; this line must print instead).
import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { questionEntries, openQuestions, parkedQuestions, shownQuestions, unquoted } from './discovery-ledger.mjs';

const RECORD = '.agents/tracker-history.json';
const COVERAGE = '.agents/wiki/meta/history-coverage.json';
const HISTORY_REF = /· ref hq-[0-9a-f]{12}\b/;

const readIf = (root, rel) => { try { return fs.readFileSync(path.join(root, rel), 'utf8'); } catch { return null; } };
const has = (root, rel) => fs.existsSync(path.join(root, rel));

export function readiness(root) {
  const wiki = has(root, '.agents/wiki/index.md') ? 'knowledge: wiki present' : 'knowledge: no wiki (/setup:createwikillm)';
  const recText = readIf(root, RECORD);
  if (recText === null) return wiki;
  let rec;
  try { rec = JSON.parse(recText); } catch { rec = null; }
  if (!rec || typeof rec !== 'object' || rec.schema !== 1) {
    return 'knowledge: history record unreadable — restore it from git or remove it, then /setup:start --rerun';
  }
  if (rec.state !== 'required' && rec.state !== 'optional') return 'knowledge: history count unknown · next: /setup:start --rerun (recount)';
  const head = `knowledge: history ${rec.state}`;
  if (!has(root, '.agents/wiki/SCHEMA.md') || !has(root, '.agents/wiki/index.md')) return `${head} · no wiki · next: /setup:createwikillm`;
  if (!rec.access || typeof rec.access !== 'object') return `${head} · next: record the client agreement (tracker-history.mjs consent)`;
  const covText = readIf(root, COVERAGE);
  let topics = {};
  if (covText !== null) {
    let cov;
    try { cov = JSON.parse(covText); } catch { cov = null; }
    if (!cov || typeof cov !== 'object' || !cov.topics || typeof cov.topics !== 'object') {
      return 'knowledge: history coverage record unreadable — restore it from git';
    }
    // An interrupted answer round goes first: a full /discover run must not finalize a parking it has not recorded.
    if (cov.pending_answer !== undefined) return `${head} · next: ! node .claude/lib/history-distil.mjs answer --resume`;
    topics = cov.topics;
  }
  const names = Object.keys(topics).sort();
  if (!names.length) return `${head} · next: ! node .claude/lib/history-index.mjs sync, then /setup:distil-history`;
  const distilled = names.filter((n) => topics[n]?.status === 'distilled');
  const claims = distilled.reduce((s, n) => s + (Number.isInteger(topics[n].measure?.claims) ? topics[n].measure.claims : 0), 0);
  const confirmed = distilled.reduce((s, n) => s + (Number.isInteger(topics[n].measure?.confirmed) ? topics[n].measure.confirmed : 0), 0);
  const disc = readIf(root, 'docs/discovery.md') ?? '';
  const history = new Set(questionEntries(disc).filter((e) => HISTORY_REF.test(unquoted(e.text))).map((e) => e.id));
  const open = [...openQuestions(disc)].filter((id) => history.has(id));
  const parked = parkedQuestions(disc);
  const asking = open.filter((id) => !parked.has(id));
  const states = confirmed > 0 ? `${claims - confirmed} inferred, ${confirmed} client-confirmed` : 'inferred';
  const counts = `${head} · ${distilled.length} topics, ${claims} claims (${states}), ${asking.length} open questions`;
  const selected = names.find((n) => topics[n]?.status !== 'distilled');
  if (selected) return `${counts} · next: /setup:distil-history --resume ${selected}`;
  const unwritten = distilled.find((n) => (topics[n].questions ?? []).some((q) => q?.routing === 'ledger' && !q.id));
  if (unwritten) return `${counts} · next: /setup:distil-history --resume ${unwritten} (ledger)`;
  const shown = shownQuestions(disc);
  if (asking.some((id) => !shown.has(id))) return `${counts} · next: /discover --fault-lines`;
  if (asking.length) return `${counts} · next: waiting for the client's answer (shown in /discover)`;
  if (open.length) return `${counts} · next: /discover (a full run writes the parked answers)`;
  return `${counts} · next: /setup:distil-history <next area>`;
}

function repoRoot() {
  const env = Object.fromEntries(Object.entries(process.env).filter(([k]) => !k.startsWith('GIT_')));
  try {
    return execFileSync('git', ['rev-parse', '--show-toplevel'], { env, encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim();
  } catch { return process.cwd(); }
}

const isMain = (() => {
  try { return fs.realpathSync.native(process.argv[1]) === fs.realpathSync.native(fileURLToPath(import.meta.url)); } catch { return false; }
})();
if (isMain) process.stdout.write(`${readiness(repoRoot())}\n`);
