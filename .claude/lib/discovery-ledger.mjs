// The `/discover` question ledger parser — the one reading of `docs/discovery.md` → `## Open questions`
// that `/discover` (through discover-coverage.mjs), `history-distil.mjs ledger` and
// `history-readiness.mjs` share. Kept apart from discover-coverage.mjs, which imports prime-ba.mjs:
// prime-ba.mjs reads readiness, and readiness reads this file.
import { fenceMask } from './backlog-check.mjs';

const CLOSED = [' → D-', ' → answered in session ', ' → resolved by '];
const PARKED = ' · decided in session ';

/** Every `## Open questions` entry `{id, text, line}` (1-based start line), continuation lines joined. */
export function questionEntries(text) {
  const lines = text.split('\n');
  const fenced = fenceMask(lines);
  const out = [];
  let inSection = false;
  let cur = null;
  const flush = () => { if (cur) out.push(cur); cur = null; };
  lines.forEach((l, i) => {
    if (fenced[i]) { flush(); return; }
    if (l.startsWith('#')) { flush(); inSection = l === '## Open questions'; return; }
    if (cur && /^[ \t]+[^ \t]/.test(l)) { cur.text += ` ${l.replace(/^[ \t]+/, '')}`; return; }
    flush();
    const m = /^- \*\*Q-(\d+)\*\* — /.exec(l);
    if (inSection && m) cur = { id: `Q-${m[1]}`, text: l, line: i + 1 };
  });
  flush();
  return out;
}

// Quoted spans never close or park an entry: issue wording rides in quotes.
export const unquoted = (s) => s.replace(/"[^"]*"/g, '');
const isOpen = (entry) => {
  const l = unquoted(entry);
  return !(CLOSED.some((c) => l.includes(c)) || l.includes('(withdrawn)'));
};
/** An entry closed by a decision, an answer or a resolution — a withdrawn entry is not closed. */
export const isClosed = (entry) => {
  const l = unquoted(entry);
  return !l.includes('(withdrawn)') && CLOSED.some((c) => l.includes(c));
};

/** The open `Q-n` of `## Open questions` — the predicate of discover.md `open_q()`. */
export function openQuestions(text) {
  return new Set(questionEntries(text).filter((e) => isOpen(e.text)).map((e) => e.id));
}

/** The open `Q-n` parked by a `--fault-lines` answer (` · decided in session …`, coverage.md §5 item 6). */
export function parkedQuestions(text) {
  return new Set(questionEntries(text).filter((e) => isOpen(e.text) && unquoted(e.text).includes(PARKED)).map((e) => e.id));
}

/** The `Q-n` a round already showed unanswered: `→ A: not answered — Q-n` under `## Clarifications`. */
export function shownQuestions(text) {
  const lines = text.split('\n');
  const fenced = fenceMask(lines);
  const shown = new Set();
  let inSection = false;
  lines.forEach((l, i) => {
    if (fenced[i]) return;
    if (/^## /.test(l)) { inSection = l === '## Clarifications'; return; }
    if (!inSection) return;
    for (const m of l.matchAll(/→ A: not answered — (Q-\d+)\b/g)) shown.add(m[1]);
  });
  return shown;
}

/** The next free id number: one above the highest `Q-<n>` anywhere in the unfenced text (never reused). */
export function nextQid(text) {
  const lines = text.split('\n');
  const fenced = fenceMask(lines);
  let max = 0;
  lines.forEach((l, i) => {
    if (fenced[i]) return;
    for (const m of l.matchAll(/\bQ-(\d+)\b/g)) max = Math.max(max, Number(m[1]));
  });
  return max + 1;
}
