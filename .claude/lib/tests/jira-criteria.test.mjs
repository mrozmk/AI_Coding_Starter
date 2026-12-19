// Tests of the Jira issue reader (#468): jira-criteria.mjs on the fixtures/adoption/client issue
// files and scratch copies of them. Every case spawns the real CLI; expected criteria are literals.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const LIB = path.resolve(HERE, '..');
const FIX = path.join(HERE, 'fixtures/adoption/client');
const KEY = 'PAY_CORE-3';
const UPDATED = '2026-12-01T10:00:00.000+0000';
const CRITERIA = ['A card payment of 20 units succeeds.', 'A declined card shows the decline reason.'];
const SHA = crypto.createHash('sha256').update(CRITERIA.join('\n')).digest('hex').slice(0, 12);

const run = (...args) => spawnSync(process.execPath, ['jira-criteria.mjs', ...args], { cwd: LIB, encoding: 'utf8' });
const read = (file, ...extra) => run('--issue', file, '--key', KEY, ...extra);
const fix = (name) => path.join(FIX, `${name}.json`);
const scratch = () => fs.mkdtempSync(path.join(os.tmpdir(), 'jira-criteria-'));
function write(obj) {
  const p = path.join(scratch(), 'issue.json');
  fs.writeFileSync(p, JSON.stringify(obj));
  return p;
}
const mdIssue = () => JSON.parse(fs.readFileSync(fix('issue-md'), 'utf8'));
const adfIssue = () => JSON.parse(fs.readFileSync(fix('issue-adf'), 'utf8'));
function ok(res) {
  assert.equal(res.status, 0, res.stdout + res.stderr);
  return JSON.parse(res.stdout);
}
function failsWith(res, text) {
  assert.equal(res.status, 1, res.stdout + res.stderr);
  assert.equal(res.stdout, '');
  const lines = res.stderr.trim().split('\n');
  assert.equal(lines.length, 1, res.stderr);
  if (text) assert.ok(lines[0].includes(text), res.stderr);
}
const TABLE = { type: 'table', content: [] };

test('a markdown issue prints criteria, description and the revision', () => {
  const out = ok(read(fix('issue-md')));
  assert.equal(out.key, KEY);
  assert.equal(out.updated, UPDATED);
  assert.deepEqual(out.criteria, CRITERIA);
  assert.equal(out.sha, SHA);
  assert.equal(out.description, 'Card payments for the shop.');
  assert.deepEqual(out.dropped, []);
  assert.equal(out.revision, `${KEY} rev ${UPDATED} · criteria sha ${SHA}`);
});

test('ADF, fields-nested and MCP-envelope issues give the markdown sha', () => {
  for (const name of ['issue-adf', 'issue-fields', 'issue-envelope']) {
    const out = ok(read(fix(name)));
    assert.equal(out.sha, SHA, name);
    assert.deepEqual(out.criteria, CRITERIA, name);
    assert.equal(out.description, 'Card payments for the shop.', name);
  }
});

test('a continuation-only edit changes the sha', () => {
  const issue = mdIssue();
  issue.description = issue.description.replace('the decline reason.', 'the decline code.');
  const out = ok(read(write(issue)));
  assert.notEqual(out.sha, SHA);
  assert.equal(out.criteria[1], 'A declined card shows the decline code.');
});

test('an issue without an acceptance heading exits 1 with one line', () => {
  failsWith(read(fix('issue-no-ac')), 'no acceptance heading');
});

test('--description-only reads the description of an issue without criteria', () => {
  const out = ok(read(fix('issue-no-ac'), '--description-only'));
  assert.deepEqual(out, { key: KEY, updated: UPDATED, description: 'Card payments for the shop.' });
  const md = ok(read(fix('issue-md'), '--description-only'));
  assert.equal(md.description, 'Card payments for the shop.');
  assert.equal('criteria' in md, false);
});

test('a missing key or updated, or a key other than --key, exits 1', () => {
  const noKey = mdIssue(); delete noKey.key;
  failsWith(read(write(noKey)), 'key');
  const noUpdated = mdIssue(); delete noUpdated.updated;
  failsWith(read(write(noUpdated)), 'updated');
  failsWith(run('--issue', fix('issue-md'), '--key', 'PAY_CORE-4'), 'PAY_CORE-4');
});

test('an undecodable ADF node in the acceptance section exits 1', () => {
  const inside = adfIssue();
  inside.description.content.push(TABLE);
  failsWith(read(write(inside)), 'undecodable ADF node table');
  const before = adfIssue();
  before.description.content.splice(1, 0, TABLE);
  const out = ok(read(write(before)));
  assert.deepEqual(out.criteria, CRITERIA);
  assert.deepEqual(out.dropped, ['table']);
});

test('a heading named Acceptance in any case is read and a heading with no bullet exits 1', () => {
  const lower = mdIssue();
  lower.description = lower.description.replace('## Acceptance Criteria', '### acceptance');
  assert.deepEqual(ok(read(write(lower))).criteria, CRITERIA);
  const prose = mdIssue();
  prose.description = 'Card payments for the shop.\n\n## Acceptance\nEverything works.\n';
  failsWith(read(write(prose)), 'no acceptance bullet');
});

test('usage errors exit 2', () => {
  assert.equal(run().status, 2);
  assert.equal(run('--issue', fix('issue-md')).status, 2);
});

test('a fenced acceptance example is ignored', () => {
  const fenced = mdIssue();
  fenced.description = `Card payments for the shop.\n\n\`\`\`\n## Acceptance\n- A limit of 10 units.\n\`\`\`\n\n${fenced.description.slice(fenced.description.indexOf('## Acceptance Criteria'))}`;
  assert.deepEqual(ok(read(write(fenced))).criteria, CRITERIA);
  const only = mdIssue();
  only.description = 'Card payments for the shop.\n\n```\n## Acceptance\n- A limit of 10 units.\n```\n';
  failsWith(read(write(only)), 'no acceptance heading');
});

test('--description-only fails on dropped or empty framing', () => {
  const tableOnly = adfIssue();
  tableOnly.description.content.splice(0, 1, TABLE);
  const file = write(tableOnly);
  failsWith(read(file, '--description-only'), 'undecodable ADF node table in the description');
  const out = ok(read(file));
  assert.deepEqual(out.dropped, ['table']);
  assert.deepEqual(out.criteria, CRITERIA);
  const acOnly = mdIssue();
  acOnly.description = acOnly.description.replace('Card payments for the shop.\n\n', '');
  failsWith(read(write(acOnly), '--description-only'), 'no description outside the acceptance section');
});

test('--description-only ignores an undecodable ADF node inside the acceptance section', () => {
  const inside = adfIssue();
  inside.description.content.push(TABLE);
  const out = ok(read(write(inside), '--description-only'));
  assert.equal(out.description, 'Card payments for the shop.');
});

test('prose after the acceptance list is not part of the last criterion', () => {
  const trailing = mdIssue();
  trailing.description += '\nNotes: ask the owner before the release.\n\n---\nFooter text\n';
  const out = ok(read(write(trailing)));
  assert.deepEqual(out.criteria, CRITERIA);
  assert.equal(out.sha, SHA);
  const indented = mdIssue();
  indented.description = indented.description.replace('the decline reason.\n', 'the decline reason.\n\n  Shown in the checkout.\n');
  assert.deepEqual(ok(read(write(indented))).criteria, [CRITERIA[0], 'A declined card shows the decline reason. Shown in the checkout.']);
});

test('a code span keeps its emphasis characters and its own sha', () => {
  const withCode = (code) => {
    const issue = mdIssue();
    issue.description = issue.description.replace('the decline reason.', `the decline reason as \`${code}\`.`);
    return ok(read(write(issue)));
  };
  const star = withCode('a*b*c');
  assert.equal(star.criteria[1], 'A declined card shows the decline reason as a*b*c.');
  assert.equal(withCode('__init__').criteria[1], 'A declined card shows the decline reason as __init__.');
  assert.notEqual(star.sha, withCode('abc').sha);
  const issue = mdIssue();
  issue.description = issue.description.replace('the decline reason.', 'the decline reason as ``a`b``.');
  assert.equal(ok(read(write(issue))).criteria[1], 'A declined card shows the decline reason as a`b.');
});

test('an ADF code mark keeps its emphasis characters and the markdown sha', () => {
  const withMark = (code) => {
    const issue = adfIssue();
    const list = issue.description.content.find((n) => n.type === 'bulletList');
    list.content[1].content[0].content = [
      { type: 'text', text: 'A declined card shows the decline reason as ' },
      { type: 'text', text: code, marks: [{ type: 'code' }] },
      { type: 'text', text: '.' },
    ];
    return ok(read(write(issue)));
  };
  const md = mdIssue();
  md.description = md.description.replace('the decline reason.', 'the decline reason as `__init__`.');
  const init = withMark('__init__');
  assert.equal(init.criteria[1], 'A declined card shows the decline reason as __init__.');
  assert.equal(init.sha, ok(read(write(md))).sha);
  assert.equal(withMark('a`b').criteria[1], 'A declined card shows the decline reason as a`b.');
});

test('a literal asterisk outside emphasis stays in the criterion', () => {
  const withText = (text) => {
    const issue = mdIssue();
    issue.description = issue.description.replace('the decline reason.', text);
    return ok(read(write(issue))).criteria[1];
  };
  assert.equal(withText('*.pdf and *.png files.'), 'A declined card shows *.pdf and *.png files.');
  assert.equal(withText('2**10 and 3**2 items.'), 'A declined card shows 2**10 and 3**2 items.');
  assert.equal(withText('the *decline* reason.'), 'A declined card shows the decline reason.');
});

test('an ADF ordered list reads like a bullet list', () => {
  const ordered = adfIssue();
  const list = ordered.description.content.find((n) => n.type === 'bulletList');
  list.type = 'orderedList';
  const out = ok(read(write(ordered)));
  assert.deepEqual(out.criteria, CRITERIA);
  assert.equal(out.sha, SHA);
});

// ---- extract (#470): prose and criteria apart, never a throw for content -------------------------
const { extract } = await import('../jira-criteria.mjs');
const sha12 = (lines) => crypto.createHash('sha256').update(lines.join('\n')).digest('hex').slice(0, 12);

test('extract keeps criteria when prose has an undecodable node', () => {
  const issue = adfIssue();
  issue.description.content.unshift({ type: 'paragraph', content: [{ type: 'mediaInline', attrs: { id: 'x' } }] });
  const x = extract(issue, KEY);
  assert.equal(x.prose.partial, true);
  assert.match(x.prose.sha, /^[0-9a-f]{12}$/);
  assert.equal(x.criteria.sha, sha12(CRITERIA));
  assert.deepEqual(x.criteria.criteria, CRITERIA);
});

test('extract reports a criteria error without throwing', () => {
  const issue = mdIssue();
  issue.description = 'Card payments for the shop.\n\nNo section here.';
  const x = extract(issue, KEY);
  assert.match(x.criteria.error, /no acceptance heading/);
  assert.match(x.prose.sha, /^[0-9a-f]{12}$/);
  assert.equal(x.prose.partial, false);
});

test('extract prose sha changes with the summary only', () => {
  const a = mdIssue();
  const b = mdIssue();
  a.summary = 'Pay by card';
  b.summary = 'Pay by card or wallet';
  const xa = extract(a, KEY);
  const xb = extract(b, KEY);
  assert.notEqual(xa.prose.sha, xb.prose.sha);
  assert.equal(xa.criteria.sha, xb.criteria.sha);
  assert.equal(xa.criteria.sha, SHA);
});
