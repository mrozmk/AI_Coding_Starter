// Delivery plan for `.agents/backlog.md`: the only scheduler of the harness. Agent teams on
// machines: every team is a full-rate slot; CORE runs on the one CORE machine, then MUST on every
// machine (strict phases), event-driven, in velocity-independent units (1 unit = the time one team
// needs for 1 point), scaled to a pessimistic and an optimal velocity per team — labelled as an
// assumption until calibrated. The main output is the waves: Tasks with the same planned start.
// Writes `.agents/backlog/delivery-plan.md` (or prints it). No calendar dates, no money.
// Node builtins only — ships to every downstream.
//
//   node .claude/lib/delivery-plan.mjs [--root <dir>] [--machines <n[,n…]>] [--compare-core] [--json] [--write]
//   node .claude/lib/delivery-plan.mjs [--root <dir>] --print-profile | --set-profile <answers.json>
//   exit 0 = plan computed · 1 = the backlog has errors / legacy backlog · 2 = usage, missing
//   backlog, invalid profile or config value, retired flag

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  backlogFingerprint, byIdAsc, chainPaths, checkAgainstRoot, collidingPlaces, NO_CORE_WARNING, NO_PLACES, parseBacklog,
  readBacklogFiles, qualityMarker, readIfExists, SCOPES, SIZE_POINTS, writeAtomic,
} from './backlog-check.mjs';
import { refuseUnlessLocal } from './plan-owner.mjs';

export const DEFAULTS = {
  velocity: { pessimistic: 64, optimal: 96, sprint_days: 10, basis: 'assumption' },
  machines: [{ id: 'M1', role: 'tech-lead', teams: 3, core: true, confirmed: false }],
};

// Machine ids are neutral: private machine and team names stay in each clone's user-profile.md.
const MACHINE_ID = /^M[1-9][0-9]?$/;
const DATE = /^\d{4}-\d{2}-\d{2}$/;
const MAX_TEAMS = 12;
const MAX_MACHINES = 99;
const LEGACY_KEYS = ['mode', 'solo', 'team'];
const MACHINE_KEYS = new Set(['id', 'role', 'teams', 'core', 'confirmed']);
const VELOCITY_KEYS = new Set(['pessimistic', 'optimal', 'sprint_days', 'basis', 'calibrated_from']);
const LEGACY_DROPPED = ['tl_scale_sessions', 'tl_scale_share', 'core_developers'];

const EPS = 1e-9;
// CORE on two machines is recommended when it ends CORE at or below this share of one machine.
const PLUS_ONE_SHARE = 0.8;
const FIRST_SCALE_SPRINT_MIN = 0.7;
const LONGEST_CHAIN_SHARE = 0.6;
const PLAN_FILE = path.join('.agents', 'backlog', 'delivery-plan.md');
const VARIANTS = ['optimal', 'pessimistic'];
// When an outside row is needed — a group heading in the plan and the `when` value of `--json`.
const OUTSIDE_WHEN = { core: 'before CORE', inCore: 'during CORE', solo: 'after CORE', scale: 'during scale', follows: 'follows developer work', none: 'no Task named' };

const round3 = (x) => Math.round(x * 1000) / 1000;
const fmt1 = (x) => (Math.abs(x) < 0.05 ? 0 : x).toFixed(1);
const taskPts = (t) => (Number.isFinite(t.pts) ? t.pts : SIZE_POINTS[t.size] ?? 0);

// ---------------------------------------------------------------------------------------------
// Config
// ---------------------------------------------------------------------------------------------

const isMap = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);

const bad = (key, value, rule) => `invalid delivery.${key}: ${JSON.stringify(value)} — ${rule}`;

/** Fills `core` (none true → the first machine), `role` (core → tech-lead) and `confirmed` (false). */
function normalizeMachines(list) {
  if (!Array.isArray(list)) return list;
  const anyCore = list.some((m) => isMap(m) && m.core === true);
  return list.map((m, i) => {
    if (!isMap(m)) return m;
    // An explicit `core: false` on every machine still leaves the first one building CORE.
    const core = !anyCore && i === 0 && (m.core ?? false) === false ? true : m.core ?? false;
    return { id: m.id, role: m.role ?? (core === true ? 'tech-lead' : 'developer'), teams: m.teams, core, confirmed: m.confirmed ?? false, ...Object.fromEntries(Object.entries(m).filter(([k]) => !MACHINE_KEYS.has(k))) };
  });
}

function validateConfig(c) {
  const v = c.velocity;
  if (!isMap(v)) return bad('velocity', v, 'must be an object');
  for (const k of Object.keys(v)) if (!VELOCITY_KEYS.has(k)) return bad(`velocity.${k}`, v[k], 'unknown key');
  for (const k of ['pessimistic', 'optimal', 'sprint_days']) {
    if (typeof v[k] !== 'number' || !Number.isFinite(v[k]) || v[k] <= 0) return bad(`velocity.${k}`, v[k], 'must be a positive number');
  }
  if (v.pessimistic > v.optimal) return bad('velocity.pessimistic', v.pessimistic, 'must not exceed velocity.optimal');
  if (!['assumption', 'calibrated'].includes(v.basis)) return bad('velocity.basis', v.basis, 'must be assumption or calibrated');
  if (v.basis === 'calibrated') {
    const note = v.calibrated_from;
    if (typeof note !== 'string' || note.length < 1 || note.length > 200) return bad('velocity.calibrated_from', note, 'a calibrated velocity names the finished batches it came from (1–200 characters)');
  } else if (v.calibrated_from !== undefined) return bad('velocity.calibrated_from', v.calibrated_from, 'only a calibrated velocity has a calibrated_from note');
  const ms = c.machines;
  if (!Array.isArray(ms) || ms.length < 1 || ms.length > MAX_MACHINES) return bad('machines', ms, `must be a list of 1 to ${MAX_MACHINES} machines`);
  const seen = new Set();
  for (const [i, m] of ms.entries()) {
    const key = `machines[${i}]`;
    if (!isMap(m)) return bad(key, m, 'must be an object');
    for (const k of Object.keys(m)) if (!MACHINE_KEYS.has(k)) return bad(`${key}.${k}`, m[k], 'unknown key');
    if (typeof m.id !== 'string' || !MACHINE_ID.test(m.id)) return bad(`${key}.id`, m.id, 'machine ids are neutral (M1, M2 …) — private names stay in user-profile.md');
    if (seen.has(m.id)) return bad(`${key}.id`, m.id, 'duplicate machine id');
    seen.add(m.id);
    if (!Number.isInteger(m.teams) || m.teams < 1 || m.teams > MAX_TEAMS) return bad(`${key}.teams`, m.teams, `must be an integer from 1 to ${MAX_TEAMS}`);
    if (!['tech-lead', 'developer'].includes(m.role)) return bad(`${key}.role`, m.role, 'must be tech-lead or developer');
    if (typeof m.core !== 'boolean') return bad(`${key}.core`, m.core, 'must be true or false');
    if (!(m.confirmed === false || (typeof m.confirmed === 'string' && DATE.test(m.confirmed)))) return bad(`${key}.confirmed`, m.confirmed, 'must be false or a YYYY-MM-DD date');
  }
  if (ms.filter((m) => m.core).length > 1) return bad('machines', ms.filter((m) => m.core).map((m) => m.id), 'at most one machine has core: true');
  return null;
}

/**
 * A legacy `delivery` block (people and sessions: `mode`, `solo`, `team`, or only `velocity`) in the
 * machines shape → `{ delivery: { velocity, machines }, dropped }` or `{ error }`. Every converted
 * machine is unconfirmed; the keys with no machine meaning are dropped and named.
 */
export function fromLegacy(d) {
  if (d.mode !== undefined && !['solo', 'team'].includes(d.mode)) return { error: bad('mode', d.mode, 'must be solo or team (legacy block)') };
  for (const group of ['velocity', 'solo', 'team']) if (d[group] !== undefined && !isMap(d[group])) return { error: bad(group, d[group], 'must be an object') };
  const sessions = [['solo.sessions', d.solo?.sessions], ['team.developer_sessions', d.team?.developer_sessions],
    ['team.tl_core_sessions', d.team?.tl_core_sessions], ['team.tl_scale_sessions', d.team?.tl_scale_sessions]];
  for (const [k, v] of sessions) if (v !== undefined && (!Number.isInteger(v) || v < 1)) return { error: bad(k, v, 'must be an integer ≥ 1') };
  const developers = d.team?.developers;
  if (developers !== undefined && (!Number.isInteger(developers) || developers < 1 || developers > MAX_MACHINES - 1)) return { error: bad('team.developers', developers, `must be an integer from 1 to ${MAX_MACHINES - 1}`) };
  let machines;
  if (d.mode === 'solo') machines = [{ id: 'M1', role: 'tech-lead', teams: d.solo?.sessions ?? 3, core: true, confirmed: false }];
  else {
    machines = [{ id: 'M1', role: 'tech-lead', teams: d.team?.tl_core_sessions ?? 3, core: true, confirmed: false }];
    for (let i = 0; i < (developers ?? 2); i += 1) machines.push({ id: `M${i + 2}`, role: 'developer', teams: d.team?.developer_sessions ?? 3, core: false, confirmed: false });
  }
  const velocity = { ...DEFAULTS.velocity, ...d.velocity, basis: 'assumption' };
  delete velocity.calibrated_from;
  const dropped = LEGACY_DROPPED.filter((k) => d.team?.[k] !== undefined);
  return { delivery: { velocity, machines }, dropped };
}

/** The `delivery` block of the profile text: `{ delivery }` (undefined when absent) or `{ error }`. */
function profileDelivery(text) {
  if (text === null) return { delivery: undefined };
  let profile;
  try { profile = JSON.parse(text); } catch (err) { return { error: `.claude/project-profile.json is not valid JSON: ${err.message}` }; }
  return { delivery: isMap(profile) ? profile.delivery : undefined };
}

/** `{ velocity, machines, source, legacy? }` from a stored block, before flags and validation. */
function configOf(d) {
  if (d === undefined) return { ...structuredClone(DEFAULTS), source: 'default' };
  if (!isMap(d)) return { error: `invalid delivery: ${JSON.stringify(d)} — must be an object` };
  const legacyKeys = LEGACY_KEYS.filter((k) => d[k] !== undefined);
  if (d.machines !== undefined && legacyKeys.length) return { error: 'invalid delivery: both the legacy keys (mode, solo, team) and machines — keep machines' };
  if (d.machines === undefined) {
    const conv = fromLegacy(d);
    if (conv.error) return { error: conv.error };
    return { ...conv.delivery, source: 'legacy', legacy: { dropped: conv.dropped } };
  }
  if (d.velocity !== undefined && !isMap(d.velocity)) return { error: bad('velocity', d.velocity, 'must be an object') };
  return { velocity: { ...DEFAULTS.velocity, ...d.velocity }, machines: d.machines, source: 'profile' };
}

/** `--machines 3,2` → machines M1…Mk (the first is CORE), all unconfirmed — or `{ error }`. */
function machinesFlag(value) {
  if (!/^\d+(,\d+)*$/.test(value)) return { error: `invalid --machines: ${JSON.stringify(value)} — team counts per machine, e.g. 3,2` };
  return { machines: value.split(',').map((n, i) => ({ id: `M${i + 1}`, teams: Number(n), core: i === 0, confirmed: false })) };
}

/**
 * `DEFAULTS` ⊕ `.claude/project-profile.json` → `delivery` (a legacy block converted) ⊕ flags
 * (`{ machines: '3,2' }`). Returns `{ config }` with `config = { velocity, machines, source, legacy? }`,
 * or `{ error }` (exit 2).
 */
export function loadConfig(root, flags = {}) {
  return configFromText(readIfExists(path.join(root, '.claude', 'project-profile.json')), flags);
}

/** `loadConfig` on the profile text already read (null = no profile). */
function configFromText(text, flags = {}) {
  const read = profileDelivery(text);
  if (read.error) return { error: read.error };
  const config = configOf(read.delivery);
  if (config.error) return { error: config.error };
  if (flags.machines !== undefined) {
    const m = machinesFlag(flags.machines);
    if (m.error) return { error: m.error };
    config.machines = m.machines;
    config.source = 'flags';
    delete config.legacy;
  }
  config.machines = normalizeMachines(config.machines);
  const error = validateConfig(config);
  return error ? { error } : { config };
}

/**
 * Replaces the value of the top-level member `key` in a JSON object text with `valueText` (or inserts
 * the member before the closing brace) — every other byte of the text is kept.
 */
function replaceMember(text, key, valueText) {
  let depth = 0;
  let i = 0;
  let lastValueEnd = -1;
  let closing = -1;
  let target = null;
  const skipString = (at) => { let j = at + 1; while (j < text.length && text[j] !== '"') j += text[j] === '\\' ? 2 : 1; return j + 1; };
  const skipValue = (at) => {
    let j = at;
    let d = 0;
    for (; j < text.length; j += 1) {
      const ch = text[j];
      if (ch === '"') { j = skipString(j) - 1; if (d === 0) return j + 1; continue; }
      if (ch === '{' || ch === '[') d += 1;
      else if (ch === '}' || ch === ']') { d -= 1; if (d === 0) return j + 1; if (d < 0) return j; }
      else if (d === 0 && (ch === ',' || /\s/.test(ch))) return j;
    }
    return j;
  };
  while (i < text.length) {
    const ch = text[i];
    if (ch === '"') {
      const end = skipString(i);
      if (depth === 1) {
        const name = JSON.parse(text.slice(i, end));
        let j = end;
        while (/\s/.test(text[j])) j += 1;
        j += 1; // the colon
        while (/\s/.test(text[j])) j += 1;
        const valueEnd = skipValue(j);
        if (name === key) target = { start: j, end: valueEnd };
        lastValueEnd = valueEnd;
        i = valueEnd;
        continue;
      }
      i = end;
      continue;
    }
    if (ch === '{' || ch === '[') depth += 1;
    else if (ch === '}' || ch === ']') { depth -= 1; if (depth === 0) { closing = i; break; } }
    i += 1;
  }
  if (target) return text.slice(0, target.start) + valueText + text.slice(target.end);
  if (closing < 0) throw new Error('the profile is not a JSON object');
  const member = `"${key}": ${valueText}`;
  if (lastValueEnd < 0) return `${text.slice(0, closing).replace(/\s*$/, '')}\n  ${member}\n${text.slice(closing)}`;
  return `${text.slice(0, lastValueEnd)},\n  ${member}${text.slice(lastValueEnd)}`;
}

/**
 * `--set-profile`: the one writer of the profile's `delivery` block. `answers` = `{ machines: [{ id,
 * role?, teams, core? }], velocity?, confirm?, today }`. A machine keeps its stored confirmation only
 * while its id and team count are unchanged; the `confirm` machine is dated `today`. Returns
 * `{ delivery }` (written) or `{ error }` (nothing written).
 */
export function setProfile(root, answers) {
  const file = path.join(root, '.claude', 'project-profile.json');
  const text = readIfExists(file);
  const { config: current, error: currentError } = configFromText(text);
  if (currentError) return { error: currentError };
  if (text !== null && !isMap(JSON.parse(text))) return { error: '.claude/project-profile.json is not a JSON object' };
  if (!isMap(answers) || !Array.isArray(answers.machines)) return { error: 'invalid answers: machines must be a list' };
  if (answers.velocity !== undefined && !isMap(answers.velocity)) return { error: 'invalid answers: velocity must be an object' };
  const previous = new Map(current.machines.map((m) => [m.id, m]));
  const machines = normalizeMachines(answers.machines.map((m) => {
    if (!isMap(m)) return m;
    const prev = previous.get(m.id);
    const out = { id: m.id, teams: m.teams };
    if (m.role !== undefined) out.role = m.role;
    if (m.core !== undefined) out.core = m.core;
    out.confirmed = prev && prev.teams === m.teams ? prev.confirmed : false;
    return out;
  }));
  if (answers.confirm !== undefined) {
    if (!DATE.test(String(answers.today ?? ''))) return { error: `invalid answers: today ${JSON.stringify(answers.today)} — must be a YYYY-MM-DD date` };
    const target = machines.find((m) => isMap(m) && m.id === answers.confirm);
    if (!target) return { error: `invalid answers: confirm ${JSON.stringify(answers.confirm)} — not among the answered machines` };
    target.confirmed = answers.today;
  }
  const velocity = { ...current.velocity };
  if (answers.velocity?.basis === 'assumption' && answers.velocity.calibrated_from === undefined) delete velocity.calibrated_from;
  Object.assign(velocity, answers.velocity ?? {});
  const delivery = { velocity, machines };
  const error = validateConfig(delivery);
  if (error) return { error };
  const valueText = JSON.stringify(delivery, null, 2).replace(/\n/g, '\n  ');
  const next = text === null ? `${JSON.stringify({ schema: 1, delivery }, null, 2)}\n` : replaceMember(text, 'delivery', valueText);
  JSON.parse(next);
  writeAtomic(file, next);
  return { delivery };
}

// ---------------------------------------------------------------------------------------------
// Engine
// ---------------------------------------------------------------------------------------------

/**
 * Ready-Task order: work under way (WIP) first — it holds its Node and its slot from the phase start —,
 * then a numbered upkeep occurrence (quality-tasks.md), then critical, then the longest chain, then id.
 */
const priority = (a, b) => Number(b.status === 'WIP') - Number(a.status === 'WIP') || Number(Boolean(b.occurrence)) - Number(Boolean(a.occurrence)) || Number(b.critical) - Number(a.critical) || b.chain - a.chain || byIdAsc(a.id, b.id);

/**
 * Event-driven simulation of one phase set. `tasks` = `[{ id, pts, deps, node, places, critical, chain, status }]`,
 * `people` = `[{ name, share, sessions }]` (a team slot: share 1, sessions 1), `t0` = start in units.
 * An actor's share is split evenly over its busy sessions. Two Tasks on one Node never run at once:
 * when every ready Task collides, the free slots idle until the next completion and each held Task is
 * recorded once per Task it waits for. A shared place collides softly. The pick order is a WIP Task
 * free of Nodes, then a Task free of Nodes and places, then a Task free of Nodes. Returns
 * `{ end, records, holds, shares, intervals }` — records `{ id, person, session, start, end }`
 * (session 1-based), holds `{ node, id, behind }`, shares (a Task started next to a running one on the
 * same place) `{ place, id, alongside, wip: [<id WIP>, <alongside WIP>] }`, intervals
 * `{ start, end, load }` where load = Σ share of the actors with at least one busy session.
 */
export function simulate(tasks, people, t0 = 0) {
  const ids = new Set(tasks.map((t) => t.id));
  const order = [...tasks].sort(priority);
  const sessions = [];
  people.forEach((p, pi) => { for (let s = 0; s < p.sessions; s += 1) sessions.push({ person: pi, index: s, run: null }); });
  const busy = people.map(() => 0);
  const started = new Set();
  const done = new Set();
  const records = [];
  const holds = [];
  const held = new Set();
  const shares = [];
  const intervals = [];
  const rateIf = (s) => people[s.person].share / (busy[s.person] + 1);
  let t = t0;
  while (done.size < tasks.length) {
    // Assign one Task at a time; speeds change only here and at completion.
    for (;;) {
      const ready = order.filter((x) => !started.has(x.id) && x.deps.every((d) => !ids.has(d) || done.has(d)));
      const idle = sessions.filter((s) => !s.run);
      if (!ready.length || !idle.length) break;
      idle.sort((a, b) => (rateIf(b) - rateIf(a) > EPS ? 1 : rateIf(a) - rateIf(b) > EPS ? -1 : 0) || a.person - b.person || a.index - b.index);
      const session = idle[0];
      const running = sessions.filter((s) => s.run);
      const nodeHit = (x) => x.node !== null && running.some((s) => s.run.task.node === x.node);
      const placeHits = (x) => running.flatMap((s) => (s.run.task.places ?? []).filter((p) => (x.places ?? []).includes(p)).map((p) => ({ place: p, behind: s.run.task })));
      const pick = ready.find((x) => x.status === 'WIP' && !nodeHit(x))
        ?? ready.find((x) => !nodeHit(x) && !placeHits(x).length)
        ?? ready.find((x) => !nodeHit(x));
      if (!pick) {
        for (const x of ready) {
          for (const s of running) {
            const key = `${x.id} ${s.run.task.id}`;
            if (s.run.task.node !== x.node || held.has(key)) continue;
            held.add(key);
            holds.push({ node: x.node, id: x.id, behind: s.run.task.id });
          }
        }
        break;
      }
      for (const { place, behind } of placeHits(pick)) {
        shares.push({ place, id: pick.id, alongside: behind.id, wip: [pick.status === 'WIP', behind.status === 'WIP'] });
      }
      session.run = { task: pick, remaining: pick.pts, start: t };
      busy[session.person] += 1;
      started.add(pick.id);
    }
    const running = sessions.filter((s) => s.run);
    if (!running.length) throw new Error(`no runnable Task among ${[...ids].filter((i) => !done.has(i)).join(', ')} — dependency cycle?`);
    const rate = (s) => people[s.person].share / busy[s.person];
    const dt = Math.min(...running.map((s) => s.run.remaining / rate(s)));
    if (dt > 0) intervals.push({ start: t, end: t + dt, load: people.reduce((a, p, i) => a + (busy[i] > 0 ? p.share : 0), 0) });
    for (const s of running) s.run.remaining -= rate(s) * dt;
    t += dt;
    for (const s of running) {
      if (s.run.remaining > EPS) continue;
      records.push({ id: s.run.task.id, person: people[s.person].name, session: s.index + 1, start: s.run.start, end: t });
      done.add(s.run.task.id);
      busy[s.person] -= 1;
      s.run = null;
    }
  }
  return { end: t, records, holds, shares, intervals };
}

// ---------------------------------------------------------------------------------------------
// Plan
// ---------------------------------------------------------------------------------------------

/** `chain` (own points + the longest chain of dependents inside the set) for every Task of `set`. */
function chainValues(set) {
  const ids = new Set(set.map((t) => t.id));
  const succ = new Map(set.map((t) => [t.id, []]));
  for (const t of set) for (const d of t.deps) if (ids.has(d)) succ.get(d).push(t.id);
  const byId = new Map(set.map((t) => [t.id, t]));
  const memo = new Map();
  const longest = (id) => {
    if (memo.has(id)) return memo.get(id);
    const v = byId.get(id).pts + Math.max(0, ...succ.get(id).map(longest));
    memo.set(id, v);
    return v;
  };
  set.forEach((t) => longest(t.id));
  return { memo, succ };
}

/** The longest chain of a set: the head with the highest `chain` (ties → lowest id), walked down. */
function longestChain(set, { memo, succ }) {
  let head = null;
  for (const t of set) if (!head || memo.get(t.id) > memo.get(head) || (memo.get(t.id) === memo.get(head) && byIdAsc(t.id, head) < 0)) head = t.id;
  const byId = new Map(set.map((t) => [t.id, t]));
  const ids = [];
  for (let cur = head; cur;) {
    ids.push(cur);
    const want = memo.get(cur) - byId.get(cur).pts;
    cur = succ.get(cur).filter((s) => memo.get(s) === want).sort(byIdAsc)[0] ?? null;
  }
  return { ids, pts: head ? memo.get(head) : 0 };
}

/** Tasks tracing an activity of a live critical flow, plus everything they transitively depend on. */
function criticalIds(live, flows) {
  const acts = new Set((flows ?? []).filter((f) => f.critical && !f.withdrawn).flatMap((f) => f.activities.filter((a) => !a.withdrawn).map((a) => a.id)));
  const byId = new Map(live.map((t) => [t.id, t]));
  const out = new Set();
  const walk = (t) => { if (out.has(t.id)) return; out.add(t.id); for (const d of t.deps) if (byId.has(d)) walk(byId.get(d)); };
  live.filter((t) => t.traces.some((x) => acts.has(x))).forEach(walk);
  return out;
}

const scaleDays = (units, v, sprintDays) => (units * sprintDays) / v;

/** `fn(points per team per sprint)` for both velocities → `{ optimal, pessimistic }`. */
const perVariant = (velocity, fn) => Object.fromEntries(VARIANTS.map((k) => [k, fn(velocity[k])]));

/** `{ days, weeks, sprints, sprint }` of a duration; `sprint` = the sprint in which it ends. */
function scaled(units, v, sprintDays) {
  const days = scaleDays(units, v, sprintDays);
  return {
    units: round3(units), days: round3(days), weeks: round3(days / 5), sprints: round3(days / sprintDays),
    sprint: units > EPS ? Math.ceil(days / sprintDays - EPS) : 0,
  };
}

const overlap = (s, e, from, to) => Math.max(0, Math.min(e, to) - Math.max(s, from));
const capacityIn = (membership, s, e) => membership.reduce((a, m) => a + m.share * overlap(s, e, m.from, m.to), 0);

/** Per Scope: the Tasks still to do in the simulator's shape, with their chain values. */
function phaseSets(work, critical, colliding) {
  const sets = {};
  for (const scope of SCOPES) {
    const raw = work.filter((t) => t.scope === scope).map((t) => ({ ...t, pts: taskPts(t) }));
    const cv = chainValues(raw);
    sets[scope] = {
      tasks: raw.map((t) => {
        const qm = qualityMarker(t.title);
        return { id: t.id, pts: t.pts, deps: t.deps, node: t.node, places: colliding.get(t.id) ?? [], status: t.status, critical: critical.has(t.id), chain: cv.memo.get(t.id), occurrence: qm?.kind === 'recurring' && qm.occurrence !== null, quality: Boolean(qm?.known) };
      }),
      cv, raw,
    };
  }
  return sets;
}

/**
 * Team slots of `machines` (full rate each), interleaved by team index in list order:
 * `M1 · 1, M2 · 1, M1 · 2, M2 · 2, M1 · 3` — the first starts spread across machines.
 */
function slotList(machines) {
  const out = [];
  const most = Math.max(0, ...machines.map((m) => m.teams));
  for (let k = 1; k <= most; k += 1) {
    for (const m of machines) if (k <= m.teams) out.push({ name: `${m.id} · ${k}`, share: 1, sessions: 1, machine: m.id, team: k, whatIf: m.confirmed === false });
  }
  return out;
}

const coreFirst = (machines) => [...machines.filter((m) => m.core), ...machines.filter((m) => !m.core)];

/**
 * The slots, the two simulated phases (CORE on the CORE machine, then MUST on every machine), the
 * one-or-two CORE comparison (`--compare-core` only) and the holds across the phase boundary.
 */
function runPhases(sets, config, compareCore) {
  const { velocity, machines } = config;
  const sd = velocity.sprint_days;
  const core = machines.find((m) => m.core);
  const coreSlots = slotList([core]);
  const allSlots = slotList(coreFirst(machines));
  const coreRun = simulate(sets.CORE.tasks, coreSlots, 0);
  const mustRun = simulate(sets.MUST.tasks, allSlots, coreRun.end);

  // A WIP MUST Task on the Node of an open CORE Task breaks the strict phases: reported, not scheduled.
  const crossHolds = [];
  for (const w of sets.MUST.tasks.filter((t) => t.status === 'WIP' && t.node !== null).sort((a, b) => byIdAsc(a.id, b.id))) {
    for (const c of sets.CORE.tasks.filter((t) => t.node === w.node).sort((a, b) => byIdAsc(a.id, b.id))) crossHolds.push({ node: w.node, id: c.id, behind: w.id });
  }

  let coreCompare = null;
  if (compareCore) {
    const variant = (run) => ({ units: round3(run.end), ...perVariant(velocity, (v) => scaled(run.end, v, sd)) });
    const next = machines.find((m) => !m.core);
    const twoRun = next ? simulate(sets.CORE.tasks, slotList([core, next]), 0) : null;
    let recommendation = 'one';
    let reason;
    if (!sets.CORE.tasks.length) reason = 'no CORE Task left — nothing to split';
    else if (!twoRun) reason = 'only one machine — nothing to compare';
    else if (twoRun.end <= PLUS_ONE_SHARE * coreRun.end + EPS) {
      recommendation = 'two';
      reason = `two machines end CORE at ≤ ${PLUS_ONE_SHARE * 100} % of one machine`;
    } else reason = `two machines do not cut CORE by ${Math.round((1 - PLUS_ONE_SHARE) * 100)} % or more`;
    coreCompare = { one: variant(coreRun), two: twoRun ? variant(twoRun) : null, recommendation, reason };
  }
  return { core, coreSlots, allSlots, crossHolds, coreCompare, runs: { CORE: coreRun, MUST: mustRun } };
}

/**
 * Development done on the confirmed machines alone: `null` when every machine is confirmed; CORE never
 * moves, so the row is unavailable while CORE work remains on an unconfirmed CORE machine.
 */
function confirmedOnlyOf(sets, config, core, coreRun) {
  const { velocity, machines } = config;
  const confirmed = machines.filter((m) => m.confirmed !== false);
  if (confirmed.length === machines.length) return null;
  const unavailable = (reason) => ({ machines: confirmed.map((m) => m.id), reason, pessimistic: null, optimal: null });
  if (!confirmed.length) return unavailable('no machine is confirmed');
  if (sets.CORE.tasks.length && core.confirmed === false) return unavailable(`CORE machine ${core.id} is not confirmed`);
  const end = simulate(sets.MUST.tasks, slotList(coreFirst(confirmed)), coreRun.end).end;
  return { machines: confirmed.map((m) => m.id), reason: null, ...perVariant(velocity, (v) => ({ development: scaled(end, v, velocity.sprint_days) })) };
}

/** One row per Task: which team slot runs it, when (units and days per velocity). Sorted by start, then id. */
function scheduleOf(records, byId, critical, velocity, slots) {
  const slotByName = new Map(slots.map((s) => [s.name, s]));
  return records.map((r) => {
    const t = byId.get(r.id);
    const slot = slotByName.get(r.person);
    return {
      id: r.id, title: t.title, scope: t.scope, pts: taskPts(t), node: t.node, critical: critical.has(r.id),
      machine: slot.machine, team: slot.team, whatIf: slot.whatIf, start: round3(r.start), end: round3(r.end),
      ...perVariant(velocity, (v) => ({ start: round3(scaleDays(r.start, v, velocity.sprint_days)), end: round3(scaleDays(r.end, v, velocity.sprint_days)) })),
    };
  }).sort((a, b) => a.start - b.start || byIdAsc(a.id, b.id));
}

/**
 * Per velocity, one record per sprint: capacity by team membership, progress by busy intervals,
 * done by the Tasks finishing in it. One sprint = `v` units.
 */
function sprintsOf({ membership, intervals, records, byId, velocity, end }) {
  return perVariant(velocity, (len) => {
    const n = end > EPS ? Math.ceil(end / len - EPS) : 0;
    const sprintOf = (units) => Math.max(1, Math.ceil(units / len - EPS));
    return Array.from({ length: n }, (_, i) => {
      const s = i * len;
      const e = s + len;
      const capacity = capacityIn(membership, s, e);
      const progress = intervals.reduce((a, x) => a + x.load * overlap(s, e, x.start, x.end), 0);
      const finishing = records.filter((r) => sprintOf(r.end) === i + 1);
      return {
        sprint: i + 1, capacity: round3(capacity), progress: round3(progress),
        done: finishing.reduce((a, r) => a + taskPts(byId.get(r.id)), 0),
        utilisation: capacity > EPS ? round3(progress / capacity) : 0,
        ids: finishing.map((r) => r.id).sort(byIdAsc),
      };
    });
  });
}

/**
 * Outside rows that still gate live, not-done work: the first day one of their `Needed by` Tasks
 * starts, and the day the last open `Starts after` Task ends — from then the other team can begin
 * (`canStart` 0 = every Task it waited for is done; `null` = the row names none).
 */
function outsideRows(rows, schedule, byId, solo, daysOf) {
  const slot = new Map(schedule.map((s) => [s.id, s]));
  return rows.map((x) => {
    const tasks = x.neededBy.filter((id) => slot.has(id)).sort(byIdAsc);
    if (x.neededBy.length > 0 && tasks.length === 0) return null;
    const first = tasks.length ? Math.min(...tasks.map((id) => slot.get(id).start)) : null;
    const named = x.startsAfter ?? [];
    const waits = named.filter((id) => slot.has(id)).sort(byIdAsc);
    const canStart = waits.length ? Math.max(...waits.map((id) => slot.get(id).end)) : named.length ? 0 : null;
    let when = OUTSIDE_WHEN.none;
    // Needed by CORE: before CORE starts, unless the item itself waits for a CORE Task still open.
    if (tasks.some((id) => byId.get(id).scope === 'CORE')) when = waits.length ? OUTSIDE_WHEN.inCore : OUTSIDE_WHEN.core;
    else if (tasks.length) when = solo ? OUTSIDE_WHEN.solo : OUTSIDE_WHEN.scale;
    else if (named.length) when = OUTSIDE_WHEN.follows;
    return {
      id: x.id, owner: x.owner, item: x.item, neededBy: tasks, when,
      firstStart: first === null ? null : round3(first), firstDay: first === null ? null : daysOf(first),
      startsAfter: waits, canStart: canStart === null ? null : round3(canStart), canStartDay: canStart === null ? null : daysOf(canStart),
    };
  }).filter(Boolean).sort((a, b) => byIdAsc(a.id, b.id));
}

/**
 * The width at the join: the ready product MUST Tasks (no open MUST dependency), how many of them a
 * greedy pick in `priority` order can start together without a Node or place collision, the team
 * slots, and every colliding pair (`a` < `b`, sorted).
 */
function widthOf(sets, allSlots) {
  const mustIds = new Set(sets.MUST.tasks.map((t) => t.id));
  const ready = sets.MUST.tasks.filter((t) => !t.quality && t.deps.every((d) => !mustIds.has(d))).sort(priority);
  const sameNode = (x, y) => x.node !== null && x.node === y.node;
  const sharedPlaces = (x, y) => x.places.filter((p) => y.places.includes(p)).sort();
  const collide = (x, y) => sameNode(x, y) || sharedPlaces(x, y).length > 0;
  const kept = [];
  for (const x of ready) if (!kept.some((y) => collide(x, y))) kept.push(x);
  const pairs = [];
  for (let i = 0; i < ready.length; i += 1) {
    for (let j = i + 1; j < ready.length; j += 1) {
      const [x, y] = [ready[i], ready[j]].sort((p, q) => byIdAsc(p.id, q.id));
      if (collide(x, y)) pairs.push({ a: x.id, b: y.id, nodes: sameNode(x, y) ? [x.node] : [], places: sharedPlaces(x, y) });
    }
  }
  pairs.sort((p, q) => byIdAsc(p.a, q.a) || byIdAsc(p.b, q.b));
  return { ready: ready.length, together: kept.length, slots: allSlots.length, pairs };
}

/** `E1-1 × E2-1 (Node orders, place router)` — one formatter for the width warning and the Markdown line. */
const pairText = (p) => `${p.a} × ${p.b} (${[...p.nodes.map((n) => `Node ${n}`), ...p.places.map((x) => `place ${x}`)].join(', ')})`;
const widthText = (w) => `${w.together} collision-free of ${w.ready} ready product Tasks for ${w.slots} team slots`;
const COVERAGE_NOTE = {
  register: () => '',
  'no register': () => ' (shared places not recorded — no ## Shared places register)',
  incomplete: (n) => ` (incomplete — ${n} Task(s) without **Touches:**)`,
};

/** One warning per Task pair that shares places: every shared place and its path, worded by who is WIP. */
function shareWarnings(shares, places) {
  const groups = new Map();
  for (const s of shares) {
    const key = [s.id, s.alongside].sort(byIdAsc).join(' ');
    if (!groups.has(key)) groups.set(key, { ...s, places: [] });
    if (!groups.get(key).places.includes(s.place)) groups.get(key).places.push(s.place);
  }
  return [...groups.values()].map((g) => {
    const names = g.places.join(', ');
    const paths = g.places.map((p) => places.places.get(p)?.path ?? `the ${p} files`).join(', ');
    const [selfWip, otherWip] = g.wip;
    if (selfWip && otherWip) return `shared place ${names}: ${g.id} and ${g.alongside} are both under way (WIP) — expect a merge conflict in ${paths}`;
    if (selfWip || otherWip) {
      const [wip, other] = selfWip ? [g.id, g.alongside] : [g.alongside, g.id];
      return `shared place ${names}: ${wip} is under way (WIP) and ${other} starts alongside it — expect a merge conflict in ${paths}`;
    }
    return `shared place ${names}: ${g.id} runs alongside ${g.alongside} because nothing else was ready — expect a merge conflict in ${paths}; make ${names} per module in CORE (an AD-n)`;
  });
}

function planWarnings({ config, live, work, byId, outside, sets, phases, runs, crossHolds, sprints, membership, allSlots, solo, velocity, coreEnd, planEnd, width, widthNote, places }) {
  const warnings = [];
  if (live.length && !live.some((t) => t.scope === 'CORE')) warnings.push(NO_CORE_WARNING);
  for (const x of outside.filter((o) => o.when === OUTSIDE_WHEN.core)) {
    const coreTasks = x.neededBy.filter((id) => byId.get(id).scope === 'CORE');
    warnings.push(`outside ${x.id} (${x.owner}: ${x.item}) is needed by CORE Task${coreTasks.length > 1 ? 's' : ''} ${coreTasks.join(', ')} — it must be ready before CORE starts`);
  }
  // The schedule does not wait for other teams: an item that can begin only when (or after) the
  // first Task needing it starts has no time left to be done.
  const days = (d) => `day ${fmt1(d.pessimistic)} / ${fmt1(d.optimal)}`;
  for (const x of outside) {
    if (!x.startsAfter.length || x.firstStart === null) continue;
    if (x.canStart < x.firstStart - EPS) {
      if (x.when === OUTSIDE_WHEN.inCore) warnings.push(`outside ${x.id} (${x.owner}: ${x.item}) is needed by CORE work (${x.neededBy.join(', ')}) from ${days(x.firstDay)} and can start on ${days(x.canStartDay)} (pessimistic / optimal — after ${x.startsAfter.join(', ')}) — it must be done in between`);
      continue;
    }
    warnings.push(`outside ${x.id} (${x.owner}: ${x.item}) can start only on ${days(x.canStartDay)} (pessimistic / optimal — after ${x.startsAfter.join(', ')}), yet ${x.neededBy.join(', ')} need${x.neededBy.length > 1 ? '' : 's'} it from ${days(x.firstDay)} — no time left for it; the plan does not wait for other teams`);
  }
  const blocked = work.filter((t) => t.status === 'BLOCKED').map((t) => t.id).sort(byIdAsc);
  if (blocked.length) warnings.push(`${blocked.length} BLOCKED Task${blocked.length > 1 ? 's are' : ' is'} scheduled as if unblocked: ${blocked.join(', ')} — the plan assumes each blocker is cleared before the Task's start day`);
  if (!solo && sets.MUST.tasks.length && width.ready < width.slots) {
    warnings.push(`CORE unlocks too little parallel work: ${width.ready} ready for ${width.slots} team slots at the join — teams will idle`);
  }
  if (!solo && planEnd > coreEnd + EPS) {
    const len = velocity.optimal;
    const k = Math.floor(coreEnd / len + EPS) + 1;
    const sp = sprints.optimal[k - 1];
    // Capacity only up to the end of the plan: time after the last Task is not idle scale capacity.
    const capacity = capacityIn(membership, (k - 1) * len, Math.min(k * len, planEnd));
    if (sp && capacity > EPS && sp.progress / capacity < FIRST_SCALE_SPRINT_MIN) {
      warnings.push(`first scale sprint (sprint ${k}, optimal) is ${Math.round((100 * sp.progress) / capacity)} % used — progress ${fmt1(sp.progress)} of capacity ${fmt1(capacity)} pts`);
    }
  }
  const mustPts = phases[1].points;
  const mustChain = sets.MUST.tasks.length ? longestChain(sets.MUST.raw, sets.MUST.cv) : { ids: [], pts: 0 };
  if (mustPts > 0 && mustChain.pts > LONGEST_CHAIN_SHARE * mustPts) {
    warnings.push(`longest MUST chain ${mustChain.ids.join(' → ')} = ${mustChain.pts} pts, ${Math.round((100 * mustChain.pts) / mustPts)} % of ${mustPts} MUST pts — too sequential for parallel sessions`);
  }
  for (const name of SCOPES) for (const h of runs[name].holds) warnings.push(`Node ${h.node}: ${h.id} waits for ${h.behind} (same Node) while a team slot is free — split the Node or add a dependency`);
  for (const h of crossHolds) warnings.push(`Node ${h.node}: CORE Task ${h.id} shares its Node with ${h.behind}, which is WIP in MUST — finish or pause ${h.behind} before ${h.id} starts`);
  if (width.pairs.length) warnings.push(`width at the join: ${widthText(width)} — collision pairs: ${width.pairs.map(pairText).join(', ')}${widthNote}`);
  warnings.push(...shareWarnings(SCOPES.flatMap((name) => runs[name].shares), places));
  if (config.machines.every((m) => m.confirmed === false)) warnings.push("no machine's team limit is confirmed — every duration is a what-if; run /setup:delivery-plan on each machine to confirm its limit");
  if (config.source === 'legacy') warnings.push(`legacy delivery profile (people and sessions) read as ${config.machines.length} machines — run /setup:delivery-plan to convert it; dropped: ${config.legacy.dropped.join(', ') || 'none'}`);
  return warnings;
}

/**
 * The whole plan from a parsed (and checked) backlog, the discovery flows, the architecture's
 * `## Shared places` register (`places`, absent by default) and a validated config.
 * Pure: no I/O. Everything time-like is in units, plus days per velocity.
 */
export function buildPlan({ backlog, flows, places = NO_PLACES, config, compareCore = false }) {
  const { velocity } = config;
  const sd = velocity.sprint_days;
  const live = backlog.tasks.filter((t) => !t.withdrawn);
  const work = live.filter((t) => t.status !== 'DONE');
  const byId = new Map(work.map((t) => [t.id, t]));
  const critical = criticalIds(work, flows);
  const colliding = collidingPlaces(backlog, places);
  const sets = phaseSets(work, critical, colliding);
  const { core, coreSlots, allSlots, crossHolds, coreCompare, runs } = runPhases(sets, config, compareCore);
  const solo = config.machines.length === 1;
  const coreEnd = runs.CORE.end;
  const mustEnd = runs.MUST.end;
  const daysOf = (units) => perVariant(velocity, (v) => round3(scaleDays(units, v, sd)));

  const slots = { CORE: coreSlots, MUST: allSlots };
  const starts = { CORE: 0, MUST: coreEnd };
  const holds = { CORE: [...runs.CORE.holds, ...crossHolds], MUST: runs.MUST.holds };
  const phases = SCOPES.map((name) => ({
    name,
    team: slots[name].map((p) => ({ ...p })),
    start: round3(starts[name]),
    end: round3(runs[name].end),
    days: { start: daysOf(starts[name]), end: daysOf(runs[name].end) },
    tasks: sets[name].tasks.map((t) => t.id).sort(byIdAsc),
    points: sets[name].tasks.reduce((a, t) => a + t.pts, 0),
    holds: holds[name],
    shares: runs[name].shares,
  }));

  const records = SCOPES.flatMap((name) => runs[name].records);
  const schedule = scheduleOf(records, byId, critical, velocity, allSlots);
  // The CORE machine's slots from day 0, every other machine's from the join.
  const membership = allSlots.map((s) => ({ share: s.share, from: s.machine === core.id ? 0 : coreEnd, to: Infinity }));
  const sprints = sprintsOf({ membership, intervals: SCOPES.flatMap((name) => runs[name].intervals), records, byId, velocity, end: mustEnd });
  const outside = outsideRows(backlog.outside ?? [], schedule, byId, solo, daysOf);
  // An absent register is never presented like an empty one; a register with product MUST Tasks
  // still missing their Touches line is incomplete (`colliding` holds exactly the Tasks with one).
  const untouched = sets.MUST.tasks.filter((t) => !t.quality && !colliding.has(t.id)).length;
  const coverage = !places.present ? 'no register' : untouched ? 'incomplete' : 'register';
  const width = { ...widthOf(sets, allSlots), coverage, untouched };
  const widthNote = COVERAGE_NOTE[coverage](untouched);
  const warnings = planWarnings({ config, live, work, byId, outside, sets, phases, runs, crossHolds, sprints, membership, allSlots, solo, velocity, coreEnd, planEnd: mustEnd, width, widthNote, places });

  const confirmedOnly = confirmedOnlyOf(sets, config, core, runs.CORE);
  const summary = { units: { core: round3(coreEnd), development: round3(mustEnd), total: round3(mustEnd) }, coreCompare, confirmedOnly };
  Object.assign(summary, perVariant(velocity, (v) => ({
    core: scaled(coreEnd, v, sd), development: scaled(mustEnd, v, sd),
    total: scaled(mustEnd, v, sd),
    join: solo ? null : scaled(coreEnd, v, sd),
  })));

  // --- render-only data
  const order = [];
  for (const m of config.machines) {
    for (let k = 1; k <= m.teams; k += 1) {
      const ids = schedule.filter((s) => s.machine === m.id && s.team === k).map((s) => s.id);
      if (ids.length) order.push({ machine: m.id, team: k, ids });
    }
  }
  const waves = wavesOf(schedule, work, velocity);
  const anyById = new Map(backlog.tasks.map((t) => [t.id, t]));
  const chains = [...chainPaths(backlog.tasks)].map(([token, ch]) => ({
    token, ids: ch.ids,
    pts: ch.ids.filter((id) => !anyById.get(id)?.withdrawn).reduce((a, id) => a + taskPts(anyById.get(id)), 0),
  }));

  return {
    config, summary, warnings, phases, schedule, sprints, outside, waves, width,
    meta: { backlogSha: backlogFingerprint(backlog.raw ?? '', backlog.files ?? []), order, chains, widthNote },
  };
}

/**
 * Waves: the schedule rows grouped by equal planned start, in start order — the Tasks that can start
 * together, a proposal for the Supervisor's batches. Inside a wave `merge` ranks the earlier planned
 * end first, then the Task more not-done Tasks directly depend on, then the id.
 */
export function wavesOf(schedule, work, velocity) {
  const byId = new Map(work.map((t) => [t.id, t]));
  const inPlan = new Set(schedule.map((s) => s.id));
  const dependents = new Map();
  for (const t of work) for (const d of t.deps) dependents.set(d, (dependents.get(d) ?? 0) + 1);
  const groups = [];
  for (const s of [...schedule].sort((a, b) => a.start - b.start || byIdAsc(a.id, b.id))) {
    const last = groups.at(-1);
    if (last && Math.abs(last[0].start - s.start) <= EPS) last.push(s);
    else groups.push([s]);
  }
  return groups.map((rows, i) => {
    const ranked = [...rows].sort((a, b) => a.end - b.end || (dependents.get(b.id) ?? 0) - (dependents.get(a.id) ?? 0) || byIdAsc(a.id, b.id));
    const tasks = ranked.map((s, k) => {
      const t = byId.get(s.id);
      return {
        id: s.id, ticket: t.jira ?? null, title: t.title, status: t.status, pts: s.pts, machine: s.machine, team: s.team, whatIf: s.whatIf,
        after: t.deps.filter((d) => inPlan.has(d)).sort(byIdAsc), merge: k + 1,
      };
    });
    const start = rows[0].start;
    return {
      wave: i + 1, phase: rows[0].scope, start,
      days: perVariant(velocity, (v) => round3(scaleDays(start, v, velocity.sprint_days))),
      after: [...new Set(tasks.flatMap((t) => t.after))].sort(byIdAsc), tasks,
    };
  });
}

/** The `--json` view: the analyst's input. */
export const planJson = (plan) => {
  const { config, summary, warnings, phases, schedule, sprints, outside, waves, width } = plan;
  return { config, summary, warnings, phases, schedule, sprints, outside, waves, width };
};

// ---------------------------------------------------------------------------------------------
// Rendering
// ---------------------------------------------------------------------------------------------

const cellText = (s) => String(s ?? '').replace(/\|/g, '\\|');
const durText = (d) => `${fmt1(d.days)} d · ${fmt1(d.weeks)} wk · ${fmt1(d.sprints)} sprints${d.sprint ? ` (sprint ${d.sprint})` : ''}`;
const span = (x) => `${fmt1(x.start)}–${fmt1(x.end)}`;
const machineText = (m) => `${m.id} (${m.role === 'tech-lead' ? 'Tech Lead' : 'developer'}${m.core ? ', CORE' : ''}) × ${m.teams} team${m.teams > 1 ? 's' : ''} — ${m.confirmed === false ? 'what-if' : 'confirmed'}`;
const MACHINES_LABEL = { one: 'one machine', two: 'two machines' };
const WAVES_PROPOSAL = "A proposal for the Supervisor's batches: the TODO Tasks of one wave can start together; a WIP row is already under way, a BLOCKED row starts only once unblocked. Claims and team availability are checked again at each start; a what-if machine's limit is not confirmed by its owner.";

/** Markdown of `.agents/backlog/delivery-plan.md`. A `confirmed` date or a calibration note is never rendered. */
export function renderPlan(plan) {
  const { config, summary, warnings, schedule, sprints, outside, waves, meta } = plan;
  const v = config.velocity;
  const calibrated = v.basis === 'calibrated';
  const core = config.machines.find((m) => m.core);
  const out = [];
  out.push('# Delivery plan', '', '> Generated by delivery-plan.mjs — do not edit; rerun /setup:delivery-plan.', '');
  out.push(`**Backlog:** sha256 ${meta.backlogSha} · **Velocity:** ${v.pessimistic} / ${v.optimal} pts per team per sprint (${v.sprint_days} working days) — ${calibrated ? 'calibrated' : 'assumption, not calibrated'}`, '');
  out.push(`**Machines:** ${config.machines.map(machineText).join(' · ')}`, '');
  out.push(`**Phases:** CORE on ${core.id}, then ${config.machines.map((m) => m.id).join(' + ')}`, '');

  out.push('## Summary', '', `| | Pessimistic (${v.pessimistic}) | Optimal (${v.optimal}) |`, '|---|---|---|');
  out.push(`| CORE | ${durText(summary.pessimistic.core)} | ${durText(summary.optimal.core)} |`);
  out.push(`| Development done (CORE + MUST) | ${durText(summary.pessimistic.development)} | ${durText(summary.optimal.development)} |`);
  const co = summary.confirmedOnly;
  if (co) {
    const cell = (k) => (co.reason ? `unavailable — ${co.reason}` : durText(co[k].development));
    out.push(`| Development done — confirmed machines only | ${cell('pessimistic')} | ${cell('optimal')} |`);
  }
  const cc = summary.coreCompare;
  if (cc) {
    out.push(`| CORE — one machine | ${durText(cc.one.pessimistic)} | ${durText(cc.one.optimal)} |`);
    out.push(`| CORE — two machines | ${cc.two ? durText(cc.two.pessimistic) : '—'} | ${cc.two ? durText(cc.two.optimal) : '—'} |`);
  }
  out.push('');
  if (cc) out.push(`**CORE comparison:** ${MACHINES_LABEL[cc.recommendation]} — ${cc.reason}.`, '');
  if (summary.optimal.join) out.push(`**Join:** the other machines start on day ${fmt1(summary.pessimistic.join.days)} (pessimistic) / ${fmt1(summary.optimal.join.days)} (optimal).`, '');
  else out.push('**Join:** — (one machine: no join point).', '');
  const wd = plan.width;
  out.push(`**Width at the join:** ${widthText(wd)}${wd.pairs.length ? `; pairs: ${wd.pairs.map(pairText).join(', ')}` : ''}${meta.widthNote ?? ''}.`, '');
  if (!calibrated) out.push('Durations are an assumption until calibrated from finished batches.', '');

  out.push('## Waves', '');
  if (!waves.length) out.push('_Nothing left to schedule._', '');
  else out.push(WAVES_PROPOSAL, '');
  for (const w of waves) {
    out.push(`### Wave ${w.wave} — ${w.phase} · day ${fmt1(w.days.pessimistic)} / ${fmt1(w.days.optimal)} (pessimistic / optimal)`, '');
    out.push('| Merge | Task | Ticket | Status | Title | Pts | Machine · team | After |', '|---|---|---|---|---|---|---|---|');
    for (const t of w.tasks) {
      out.push(`| ${t.merge} | ${t.id} | ${cellText(t.ticket ?? '—')} | ${t.status} | ${cellText(t.title)} | ${t.pts} | ${t.machine} · ${t.team}${t.whatIf ? ' (what-if)' : ''} | ${t.after.join(', ') || '—'} |`);
    }
    out.push('');
  }

  out.push('## Warnings', '');
  if (warnings.length) warnings.forEach((w) => out.push(`- ${w}`));
  else out.push('_None._');
  out.push('');

  out.push('## Needed from other teams', '');
  if (outside.length) out.push('_First start_: the day the first Task that needs the item begins. _Can start_: the day the last Task the item waits for ends.', '');
  if (!outside.length) out.push('_Nothing — no open row in `## Outside the dev backlog`._', '');
  for (const group of Object.values(OUTSIDE_WHEN)) {
    const rows = outside.filter((x) => x.when === group);
    if (!rows.length) continue;
    out.push(`### ${group[0].toUpperCase()}${group.slice(1)}`, '', '| ID | Owner | Item | Needed by | First start — pessimistic | First start — optimal | Starts after | Can start — pessimistic | Can start — optimal |', '|---|---|---|---|---|---|---|---|---|');
    for (const x of rows) {
      const day = (k) => (x.firstDay ? `day ${fmt1(x.firstDay[k])}` : '—');
      const can = (k) => (x.canStartDay === null ? '—' : x.canStart === 0 ? 'now' : `day ${fmt1(x.canStartDay[k])}`);
      out.push(`| ${x.id} | ${cellText(x.owner)} | ${cellText(x.item)} | ${x.neededBy.join(', ') || '—'} | ${day('pessimistic')} | ${day('optimal')} | ${x.startsAfter.join(', ') || '—'} | ${can('pessimistic')} | ${can('optimal')} |`);
    }
    out.push('');
  }

  out.push('## Sprints', '');
  for (const k of VARIANTS) {
    out.push(`### ${k[0].toUpperCase()}${k.slice(1)} (${v[k]} pts per team per sprint)`, '');
    if (!sprints[k].length) { out.push('_Nothing left to schedule._', ''); continue; }
    out.push('| Sprint | Capacity | Progress | Use | Done pts | Tasks finished |', '|---|---|---|---|---|---|');
    for (const s of sprints[k]) out.push(`| ${s.sprint} | ${fmt1(s.capacity)} | ${fmt1(s.progress)} | ${Math.round(s.utilisation * 100)} % | ${s.done} | ${s.ids.join(', ') || '—'} |`);
    out.push('');
  }

  out.push('## Order per machine and team', '');
  if (!meta.order.length) out.push('_Nothing left to schedule._');
  else {
    out.push('| Machine · team | Tasks (start order) |', '|---|---|');
    for (const o of meta.order) out.push(`| ${o.machine} · team ${o.team} | ${o.ids.join(' → ')} |`);
  }
  out.push('');

  out.push('## Task schedule', '');
  if (!schedule.length) out.push('_Nothing left to schedule._');
  else {
    out.push('| Task | Title | Scope | Pts | Machine · team | Days — optimal | Days — pessimistic |', '|---|---|---|---|---|---|---|');
    for (const s of schedule) out.push(`| ${s.id} | ${cellText(s.title)} | ${s.scope} | ${s.pts} | ${s.machine} · ${s.team}${s.whatIf ? ' (what-if)' : ''} | ${span(s.optimal)} | ${span(s.pessimistic)} |`);
  }
  out.push('');

  out.push('## Chains', '');
  if (!meta.chains.length) out.push('_No chains in the backlog._');
  else {
    out.push('Advisory — one developer, in order.', '', '| Chain | Order | Pts |', '|-------|-------|-----|');
    for (const c of meta.chains) out.push(`| ${c.token} | ${c.ids.join(' → ')} | ${c.pts} |`);
  }
  out.push('');

  out.push('## Analysis', '', '<!-- analysis:begin -->', '_Not written — run /setup:delivery-plan._', '<!-- analysis:end -->', '');
  return out.join('\n');
}

// ---------------------------------------------------------------------------------------------
// CLI
// ---------------------------------------------------------------------------------------------

const BOOL_FLAGS = new Set(['write', 'json', 'help', 'compare-core', 'print-profile']);
const VALUE_FLAGS = new Set(['root', 'machines', 'set-profile']);
// The people-and-sessions flags (before #530) and what replaces each.
const RETIRED = { mode: '--machines', developers: '--machines', sessions: '--machines', 'tl-share': '--machines', 'core-developers': '--compare-core' };

/** `{ _: positionals, <flag>: true | value }`, or `null` on an unknown flag / value flag without a value. */
function parseArgs(argv) {
  const args = { _: [] };
  for (let i = 0; i < argv.length; i += 1) {
    const a = argv[i];
    if (!a.startsWith('--')) { args._.push(a); continue; }
    const key = a.slice(2);
    const next = argv[i + 1];
    if (BOOL_FLAGS.has(key)) args[key] = true;
    else if (VALUE_FLAGS.has(key) && next !== undefined && !next.startsWith('--')) { args[key] = next; i += 1; }
    else return null;
  }
  return args;
}

const USAGE = `usage: delivery-plan.mjs [--root <dir>] [--machines <n[,n…]>] [--compare-core] [--json] [--write]
       delivery-plan.mjs [--root <dir>] --print-profile | --set-profile <answers.json>
  --root             project root (default: cwd); reads .agents/backlog.md + its Epic files (.agents/backlog/E*.md), docs/PRD.md, docs/discovery.md, docs/architecture.md (its ## Shared places register), docs/map/system.yaml, .claude/project-profile.json → delivery
  --machines         team counts per machine, e.g. 3,2 — machines M1, M2 … (the first builds CORE), every one what-if; overrides delivery.machines
  --compare-core     also simulate CORE on one machine and on two, with the 0.8-rule recommendation (reported, never applied)
  --json             print { config, summary, warnings, phases, schedule, sprints, outside, waves, width }
  --write            write .agents/backlog/delivery-plan.md (creates the directory); without it the plan is printed
  --print-profile    print the effective delivery block in the machines shape (a legacy block converted); reads no backlog, writes nothing
  --set-profile      write the delivery block from an answers file { machines, velocity?, confirm?, today }; reads no backlog
exit 0 = plan computed · 1 = the backlog has errors or is a legacy WP backlog (nothing written) · 2 = usage / missing backlog / invalid profile or config`;

/** `--print-profile` / `--set-profile`: never read the backlog, so they work while it still has errors. */
function profileOperation(root, args) {
  if (args['print-profile']) {
    const { config, error } = loadConfig(root, {});
    if (error) { console.error(`delivery-plan: ${error}`); return 2; }
    if (config.source === 'legacy') console.error(`delivery-plan: legacy delivery block (people and sessions) converted — dropped: ${config.legacy.dropped.join(', ') || 'none'}`);
    console.log(JSON.stringify({ velocity: config.velocity, machines: config.machines }, null, 2));
    return 0;
  }
  const file = args['set-profile'];
  let text;
  try { text = fs.readFileSync(file, 'utf8'); } catch (err) { console.error(`delivery-plan: cannot read ${file}: ${err.message}`); return 2; }
  let answers;
  try { answers = JSON.parse(text); } catch { console.error(`delivery-plan: ${file} is not JSON`); return 2; }
  const refused = refuseUnlessLocal(root, 'delivery-plan --set-profile');
  if (refused) { console.error(refused); return 1; }
  let res;
  try { res = setProfile(root, answers); } catch (err) { console.error(`delivery-plan: cannot write .claude/project-profile.json: ${err.message}`); return 1; }
  if (res.error) { console.error(`delivery-plan: ${res.error}`); return 2; }
  console.log(JSON.stringify(res.delivery, null, 2));
  return 0;
}

export function main(argv = process.argv.slice(2)) {
  const retired = argv.find((a) => a.startsWith('--') && Object.hasOwn(RETIRED, a.slice(2)));
  if (retired) { console.error(`delivery-plan: ${retired} is retired — use ${RETIRED[retired.slice(2)]} (machines and teams, see /setup:delivery-plan)`); return 2; }
  const args = parseArgs(argv);
  if (!args || args.help || args._.length) { console.error(USAGE); return 2; }
  const root = path.resolve(args.root ?? process.cwd());
  // R6 (.agents/reference/plan-owner.md): refused before any read, re-checked right before the write.
  const guarded = args.write ? 'delivery-plan --write' : !args['print-profile'] && args['set-profile'] !== undefined ? 'delivery-plan --set-profile' : null;
  const early = guarded && refuseUnlessLocal(root, guarded);
  if (early) { console.error(early); return 1; }
  if (args['print-profile'] || args['set-profile'] !== undefined) return profileOperation(root, args);
  const json = args.json === true;
  const fail = (errors, extra = {}) => {
    if (json) console.log(JSON.stringify({ errors, ...extra }));
    else console.log(`delivery-plan: the backlog has errors — fix them first:\n${errors.map((e) => `error: ${e}`).join('\n')}`);
    return 1;
  };

  const { md, epicFiles } = readBacklogFiles(path.join(root, '.agents', 'backlog.md'));
  if (md === null || md.trim() === '') { console.error(`delivery-plan: .agents/backlog.md not found under ${root}\n${USAGE}`); return 2; }
  const parsed = parseBacklog(md, { epicFiles });
  if (parsed.legacy) {
    const msg = 'legacy WP backlog — regenerate with /setup:create-backlog';
    if (json) console.log(JSON.stringify({ errors: [msg], legacy: true })); else console.log(`delivery-plan: ${msg}`);
    return 1;
  }
  const prdNamed = parsed.sourcePrd;
  if (prdNamed && !fs.existsSync(path.resolve(root, prdNamed))) { console.error(`delivery-plan: PRD not found at ${prdNamed} (named by the backlog header)`); return 2; }
  const res = checkAgainstRoot(root, parsed);
  if (res.errors.length) return fail(res.errors, res.preScope ? { preScope: true } : res.preDetail ? { preDetail: true } : {});

  const { config, error } = loadConfig(root, { machines: args.machines });
  if (error) { console.error(`delivery-plan: ${error}`); return 2; }

  let plan;
  try { plan = buildPlan({ backlog: parsed, flows: res.inventory.flows, places: res.inventory.places, config, compareCore: args['compare-core'] === true }); } catch (err) { console.error(`delivery-plan: ${err.message}`); return 1; }
  const text = args.write || !json ? renderPlan(plan) : null;
  if (args.write) {
    const refused = refuseUnlessLocal(root, 'delivery-plan --write');
    if (refused) { console.error(refused); return 1; }
    try { writeAtomic(path.join(root, PLAN_FILE), text); } catch (err) { console.error(`delivery-plan: cannot write ${PLAN_FILE}: ${err.message}`); return 1; }
  }
  if (json) console.log(JSON.stringify(planJson(plan)));
  else if (args.write) {
    console.log(`delivery-plan: wrote ${PLAN_FILE}`);
    for (const w of plan.warnings) console.log(`warning: ${w}`);
  } else process.stdout.write(text);
  return 0;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try {
    process.exitCode = main();
  } catch (err) {
    console.error(`delivery-plan: ${err.message}`);
    process.exitCode = 1;
  }
}
