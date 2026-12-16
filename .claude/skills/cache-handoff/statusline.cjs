#!/usr/bin/env node
'use strict';

/**
 * Claude Code status line (cache-handoff mod): context-window usage and prompt-cache warmth.
 *
 * Wired by `.claude/settings.json → statusLine`; CommonJS on purpose (`.cjs`), so it runs the
 * same under a project whose package.json says `"type": "module"`.
 *
 * Reads the status-line JSON payload from stdin, finds the session transcript,
 * and reports how full the context window is right now — i.e. the token count
 * fed into the most recent assistant turn (input + cached context). This mirrors
 * what `/context` shows; it is a live snapshot, not a session-cumulative sum, so
 * it goes up and down and resets after `/clear` or context compaction.
 *
 * The headline figure is highlighted in bold gold.
 *
 * The transcript repeats each assistant message across several JSONL lines
 * (one per streamed content block); usage is de-duplicated by message.id, and
 * the last unique message determines the current context size.
 *
 * Delegation segment (#616): in the registered Supervisor session only (the payload's session_id
 * is the one in <root>/.agents/team/registry/Supervisor.json and the team layer's
 * team-delegate-status.sh exists), the /delegate grant — its scope and countdown, or why there is
 * none. Render only reads a per-session cache in TMPDIR; a cache older than 20 s starts one
 * detached `--refresh` child (its own process group, a lock dir, a 30 s timeout) that runs the
 * status call and writes the cache. Claude Code cancels a still-running status command on every
 * update, so render never runs or waits for that call itself.
 */

const fs = require('fs');
const os = require('os');
const path = require('path');
const crypto = require('crypto');
const { spawn } = require('child_process');

const GOLD = '\x1b[1;38;2;255;215;0m'; // < 300k — bold gold (RGB 255,215,0)
const ORANGE = '\x1b[1;38;2;255;140;0m'; // ≥ 300k — bold orange
const RED = '\x1b[1;38;2;255;64;64m'; // ≥ 500k — bold red
const GREEN = '\x1b[38;2;80;200;120m';
const YELLOW = '\x1b[38;2;230;200;60m';
const DIM = '\x1b[2m';
const RESET = '\x1b[0m';

// ---- delegation segment ------------------------------------------------------------------------

const REASONS = ['active', 'paused', 'expired', 'revoked', 'previous-session', 'none', 'unknown'];
const CACHE_TTL_MS = 20_000; // older → one refresh
const STALE_MS = 120_000; // older → "stale": refreshes keep failing to land
const LOCK_STALE_MS = 60_000; // a refresh lock older than this is taken over
const ENDED_SHOW_MS = 86_400_000; // an ended grant shows this long, then "no grant"
const ISO_Z = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/;

const safeSid = (s) => String(s).replace(/[^A-Za-z0-9_-]/g, '_');
const cacheFile = (sid) => path.join(os.tmpdir(), `claude-delegation-status-${safeSid(sid)}.json`);
const lockDir = (sid) => path.join(os.tmpdir(), `claude-delegation-status-${safeSid(sid)}.lock`);

function sleepSync(ms) {
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
}

// A lock or mutex dir we may touch: a real directory (no symlink) owned by this user.
function realDirOwned(p) {
  try {
    const st = fs.lstatSync(p);
    return st.isDirectory() && !st.isSymbolicLink() && st.uid === process.getuid();
  } catch {
    return false;
  }
}

function readOwner(dir) {
  try {
    return fs.readFileSync(path.join(dir, 'owner'), 'utf8');
  } catch {
    return null;
  }
}

function removeOwnedDir(dir) {
  try {
    fs.unlinkSync(path.join(dir, 'owner'));
  } catch {
    // Already gone.
  }
  try {
    fs.rmdirSync(dir);
  } catch {
    // Not empty or gone: leave it, it ages out.
  }
}

// The control mutex <cache>.ctl: every lock transition happens while holding it. Reclaimed only
// when its owner pid is dead, or it has had no owner for over 10 s, under a second mkdir.
function ctlDead(ctl) {
  if (!realDirOwned(ctl)) return false;
  const age = Date.now() - fs.lstatSync(ctl).mtimeMs;
  const owner = readOwner(ctl);
  const pid = owner === null ? NaN : Number(owner.split(' ')[0]);
  if (!Number.isInteger(pid) || pid <= 0) return age > 10_000;
  try {
    process.kill(pid, 0);
    return false;
  } catch (e) {
    return e.code === 'ESRCH';
  }
}

function ctlReclaim(ctl) {
  const rc = `${ctl}.reclaim`;
  try {
    if (realDirOwned(rc) && Date.now() - fs.lstatSync(rc).mtimeMs > 5_000) fs.rmdirSync(rc);
  } catch {
    // Someone else is clearing it.
  }
  try {
    fs.mkdirSync(rc, { mode: 0o700 });
  } catch {
    return;
  }
  try {
    if (ctlDead(ctl)) removeOwnedDir(ctl);
  } finally {
    try {
      fs.rmdirSync(rc);
    } catch {
      // Gone already.
    }
  }
}

function ctlTryTake(ctl, token) {
  try {
    fs.mkdirSync(ctl, { mode: 0o700 });
  } catch (e) {
    if (e.code !== 'EEXIST') return false;
    ctlReclaim(ctl);
    try {
      fs.mkdirSync(ctl, { mode: 0o700 });
    } catch {
      return false;
    }
  }
  try {
    fs.writeFileSync(path.join(ctl, 'owner'), `${process.pid} ${token}`, { flag: 'wx', mode: 0o600 });
    return true;
  } catch {
    try {
      fs.rmdirSync(ctl);
    } catch {
      // Leave it: no owner, it is reclaimed after 10 s.
    }
    return false;
  }
}

function ctlTake(ctl, token, waitMs) {
  const until = Date.now() + waitMs;
  for (;;) {
    if (ctlTryTake(ctl, token)) return true;
    if (Date.now() >= until) return false;
    sleepSync(50);
  }
}

function ctlRelease(ctl, token) {
  if (realDirOwned(ctl) && readOwner(ctl) === `${process.pid} ${token}`) removeOwnedDir(ctl);
}

function grantOk(g) {
  if (!g || typeof g !== 'object' || Array.isArray(g)) return false;
  if (typeof g.scope !== 'string' || g.scope === '') return false;
  if (!Array.isArray(g.teams) || !g.teams.every((t) => typeof t === 'string')) return false;
  if (typeof g.standing !== 'boolean') return false;
  if (g.standing) return g.expires_at === null;
  return typeof g.expires_at === 'string' && Number.isFinite(Date.parse(g.expires_at));
}

// The cache {at, session_id, status} of this session, or null when it is missing or malformed.
function readCache(file, sid, now) {
  try {
    if (!fs.lstatSync(file).isFile()) return null;
    const c = JSON.parse(fs.readFileSync(file, 'utf8'));
    if (!c || typeof c !== 'object' || Array.isArray(c) || c.session_id !== sid) return null;
    if (typeof c.at !== 'number' || !Number.isFinite(c.at) || c.at < now - 86_400_000 || c.at > now + 5_000) return null;
    const s = c.status;
    if (!s || typeof s !== 'object' || s.session_id !== sid || !REASONS.includes(s.reason)) return null;
    const needsGrant = s.reason === 'active' || s.reason === 'previous-session';
    if ((needsGrant || (s.grant !== undefined && s.grant !== null)) && !grantOk(s.grant)) return null;
    if (s.reason === 'previous-session' && typeof s.confirmed !== 'boolean') return null;
    if (s.ended_at !== undefined && !(typeof s.ended_at === 'string' && ISO_Z.test(s.ended_at) && Number.isFinite(Date.parse(s.ended_at)))) return null;
    return c;
  } catch {
    return null;
  }
}

// One detached refresh, unless a fresh cache or a live lock says another is not needed.
function startRefresh(root, sid) {
  const file = cacheFile(sid);
  const lock = lockDir(sid);
  const ctl = `${file}.ctl`;
  const token = crypto.randomBytes(8).toString('hex');
  if (!ctlTryTake(ctl, token)) return;
  try {
    const c = readCache(file, sid, Date.now());
    if (c && Date.now() - c.at < CACHE_TTL_MS) return;
    try {
      fs.mkdirSync(lock, { mode: 0o700 });
    } catch (e) {
      if (e.code !== 'EEXIST' || !realDirOwned(lock)) return;
      if (Date.now() - fs.lstatSync(lock).mtimeMs < LOCK_STALE_MS) return;
      removeOwnedDir(lock);
      fs.mkdirSync(lock, { mode: 0o700 });
    }
    fs.writeFileSync(path.join(lock, 'owner'), token, { flag: 'wx', mode: 0o600 });
  } catch {
    return;
  } finally {
    ctlRelease(ctl, token);
  }
  const release = () => {
    if (!ctlTryTake(ctl, token)) return;
    try {
      if (realDirOwned(lock) && readOwner(lock) === token) removeOwnedDir(lock);
    } finally {
      ctlRelease(ctl, token);
    }
  };
  try {
    const child = spawn(process.execPath, [__filename, '--refresh', root, sid, token], {
      detached: true,
      stdio: 'ignore',
    });
    child.on('error', release);
    child.unref();
  } catch {
    release();
  }
}

// --refresh <root> <sid> <token>: run the status call in its own process group, then publish the
// answer under the control mutex — only while the lock still names this worker's token.
function refresh(root, sid, token) {
  const file = cacheFile(sid);
  const lock = lockDir(sid);
  const ctl = `${file}.ctl`;
  const limitMs = (Number(process.env.DELEGATION_STATUS_TIMEOUT_S) || 30) * 1000;
  const failed = { reason: 'unknown', session_id: sid, detail: 'the status call failed' };
  let done = false;
  let timedOut = false;
  let timer = null;

  const finish = (status) => {
    if (done) return;
    done = true;
    let tmp = null;
    if (status) {
      const t = `${file}.${process.pid}.${token}.tmp`;
      try {
        fs.writeFileSync(t, JSON.stringify({ at: Date.now(), session_id: sid, status }), { flag: 'wx', mode: 0o600 });
        tmp = t;
      } catch {
        // A file already there is not ours: never touch it.
      }
    }
    const got = ctlTake(ctl, token, 2_000);
    try {
      if (got && realDirOwned(lock) && readOwner(lock) === token) {
        if (tmp) {
          fs.renameSync(tmp, file);
          tmp = null;
        }
        removeOwnedDir(lock);
      }
    } catch {
      // A status line must never fail over this.
    } finally {
      if (got) ctlRelease(ctl, token);
      if (tmp) {
        try {
          fs.unlinkSync(tmp);
        } catch {
          // Gone already.
        }
      }
    }
  };

  let child;
  try {
    child = spawn('bash', [path.join(root, '.claude', 'lib', 'team-delegate-status.sh')], {
      cwd: root,
      detached: true,
      stdio: ['ignore', 'pipe', 'ignore'],
    });
  } catch {
    finish(failed);
    return;
  }
  const pgid = child.pid;
  let out = '';
  child.stdout.on('data', (d) => {
    out += d;
  });
  child.on('error', () => {
    if (timedOut) return;
    clearTimeout(timer);
    finish(failed);
  });
  // Timeout: TERM the group, then KILL it unconditionally 2 s later — a descendant may have let
  // go of stdout and ignored TERM — and wait up to 2 s for the group to be gone before answering.
  timer = setTimeout(() => {
    timedOut = true;
    try {
      process.kill(-pgid, 'SIGTERM');
    } catch {
      // Already gone.
    }
    setTimeout(() => {
      try {
        process.kill(-pgid, 'SIGKILL');
      } catch {
        // Already gone.
      }
      const until = Date.now() + 2_000;
      const poll = () => {
        let alive = true;
        try {
          process.kill(-pgid, 0);
        } catch {
          alive = false;
        }
        if (alive && Date.now() < until) {
          setTimeout(poll, 50);
          return;
        }
        finish({ reason: 'unknown', session_id: sid, detail: 'the status call timed out' });
      };
      poll();
    }, 2_000);
  }, limitMs);
  child.on('close', (code, signal) => {
    if (timedOut) return;
    clearTimeout(timer);
    if (code !== 0 || signal) {
      finish(failed);
      return;
    }
    let s;
    try {
      s = JSON.parse(out.trim().split('\n').pop());
    } catch {
      finish(failed);
      return;
    }
    if (!s || typeof s !== 'object' || Array.isArray(s)) finish(failed);
    else if (s.session_id !== sid) finish(null);
    else finish(s);
  });
}

const pad2 = (n) => String(n).padStart(2, '0');
const hhmm = (d) => `${pad2(d.getHours())}:${pad2(d.getMinutes())}`;

const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

function endsText(end, now) {
  const d = new Date(end);
  const n = new Date(now);
  const sameDay = d.getFullYear() === n.getFullYear() && d.getMonth() === n.getMonth() && d.getDate() === n.getDate();
  return sameDay ? hhmm(d) : `${d.getDate()} ${MONTHS[d.getMonth()]} ${hhmm(d)}`;
}

// The line word `both` is Questions & permissions; on the status line Q&P.
const scopeName = (s) => (s === 'both' ? 'Q&P' : s);

function countdown(ms) {
  const s = Math.floor(ms / 1000);
  if (s < 60) return '<1m';
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  return h > 0 ? `${h}h${m}m` : `${m}m`;
}

function renderDelegation(cache, now) {
  if (!cache) return `${YELLOW}grant ? checking${RESET}`;
  if (now - cache.at >= STALE_MS) return `${YELLOW}grant ? stale${RESET}`;
  const s = cache.status;
  const g = s.grant;
  const label = g && g.scope ? `grant ${scopeName(g.scope)}` : 'grant';
  const teams = g ? ` · team ${g.teams.length ? g.teams.join(',') : 'all'}` : '';
  const endOf = () =>
    typeof s.ended_at === 'string' ? Date.parse(s.ended_at) : g && g.expires_at ? Date.parse(g.expires_at) : NaN;
  const expired = () => {
    const endMs = endOf();
    if (Number.isFinite(endMs) && now - endMs >= ENDED_SHOW_MS) return `${DIM}no grant${RESET}`;
    return `${ORANGE}${label} expired${Number.isFinite(endMs) ? ` ${endsText(endMs, now)}` : ''}${teams}${RESET}`;
  };
  const ended = () => g && !g.standing && now >= Date.parse(g.expires_at);
  switch (s.reason) {
    case 'active': {
      if (g.standing) return `${GREEN}${label} · standing${teams}${RESET}`;
      if (ended()) return expired();
      const end = Date.parse(g.expires_at);
      const left = end - now;
      return `${left <= 3_600_000 ? ORANGE : GREEN}${label} · ${countdown(left)} left · ends ${endsText(end, now)}${teams}${RESET}`;
    }
    case 'previous-session':
      if (ended()) return expired();
      return s.confirmed === true
        ? `${RED}⚠ ${label} ended with an earlier Supervisor session — type it again${teams}${RESET}`
        : `${RED}⚠ ${label} of an earlier Supervisor session is off here — type it again if wanted${teams}${RESET}`;
    case 'expired':
      return expired();
    case 'paused':
      if (ended()) return expired();
      return `${ORANGE}grant paused${RESET}`;
    case 'revoked':
      if (typeof s.ended_at === 'string' && now - Date.parse(s.ended_at) >= ENDED_SHOW_MS) return `${DIM}no grant${RESET}`;
      return `${DIM}grant revoked${RESET}`;
    case 'unknown': {
      const d = typeof s.detail === 'string' ? s.detail : '';
      let short = 'history unreadable';
      // Whole phrases: "history changed" is not a session change, a failed verification not a
      // failed call.
      if (/session changed during the read/.test(d)) short = 'session changed';
      else if (/history changed during the read/.test(d)) short = 'history changed';
      else if (/status call timed out/.test(d)) short = 'timed out';
      else if (/status call failed/.test(d)) short = 'failed';
      else if (/verification failed/.test(d)) short = 'record unverified';
      else if (/cannot be located/.test(d)) short = 'cannot be located';
      return `${YELLOW}grant ? ${short}${RESET}`;
    }
    case 'none':
      return `${DIM}no grant${RESET}`;
    default:
      return `${YELLOW}grant ?${RESET}`;
  }
}

function delegationSegment(payload) {
  try {
    const sid = payload.session_id;
    const root = (payload.workspace && payload.workspace.project_dir) || payload.cwd || process.env.CLAUDE_PROJECT_DIR;
    if (!root || typeof sid !== 'string' || sid === '') return '';
    let reg;
    try {
      reg = JSON.parse(fs.readFileSync(path.join(root, '.agents', 'team', 'registry', 'Supervisor.json'), 'utf8'));
    } catch {
      return '';
    }
    if (!reg || reg.session_id !== sid) return '';
    if (!fs.existsSync(path.join(root, '.claude', 'lib', 'team-delegate-status.sh'))) return '';
    const now = Date.now();
    const cache = readCache(cacheFile(sid), sid, now);
    if (!cache || now - cache.at >= CACHE_TTL_MS) startRefresh(root, sid);
    return renderDelegation(cache, now);
  } catch {
    return `${YELLOW}grant ?${RESET}`;
  }
}

// ---- render ------------------------------------------------------------------------------------

function readStdin() {
  try {
    return fs.readFileSync(0, 'utf8');
  } catch {
    return '';
  }
}

function main() {
  let payload = {};
  try {
    payload = JSON.parse(readStdin());
  } catch {
    // No / malformed payload — fall back to defaults below.
  }

  // Usage-limit snapshot for dashboards outside Claude Code (e.g. a terminal side panel): one
  // <config dir>/rate-limits.json per profile, written atomically. A project statusLine replaces
  // the user's own, so this mod must write it too or the profile's limits go dark.
  if (payload.rate_limits) {
    const dir = process.env.CLAUDE_CONFIG_DIR || `${os.homedir()}/.claude`;
    const file = `${dir}/rate-limits.json`;
    // Every session in a profile refreshes every 30 s, and an idle one still carries the limits
    // from its last API response. Merge instead of overwrite: within one window usage only grows,
    // so keep the higher figure; a later resets_at means a new window and wins outright.
    let prev = {};
    try {
      prev = JSON.parse(fs.readFileSync(file, 'utf8'));
    } catch {
      // First write, or a torn file: start clean.
    }
    const merged = { ...prev, at: Math.floor(Date.now() / 1000) };
    for (const [key, cur] of Object.entries(payload.rate_limits)) {
      const old = prev[key];
      if (!cur || typeof cur !== 'object' || !old || typeof old !== 'object') {
        merged[key] = cur;
      } else if ((cur.resets_at || 0) > (old.resets_at || 0)) {
        merged[key] = cur;
      } else if ((cur.resets_at || 0) === (old.resets_at || 0)) {
        merged[key] = (cur.used_percentage ?? 0) >= (old.used_percentage ?? 0) ? cur : old;
      }
    }
    try {
      fs.writeFileSync(`${file}.tmp`, JSON.stringify(merged));
      fs.renameSync(`${file}.tmp`, file);
    } catch {
      // A status line must never fail over this.
    }
  }

  const model = payload.model || {};
  const modelName = model.display_name || 'Claude';

  const transcriptPath = payload.transcript_path;

  let context = 0; // tokens loaded into the most recent turn

  // Context loaded for a turn = fresh input + cached context read/created.
  function lastContext(text) {
    const lines = text.split('\n');
    for (let i = lines.length - 1; i >= 0; i--) {
      if (!lines[i].includes('"usage"')) continue;
      try {
        const usage = JSON.parse(lines[i])?.message?.usage;
        if (usage) {
          return (
            (usage.input_tokens || 0) +
            (usage.cache_read_input_tokens || 0) +
            (usage.cache_creation_input_tokens || 0)
          );
        }
      } catch {
        // The first line of a tail chunk is usually cut; skip it.
      }
    }
    return null;
  }

  // Long sessions reach gigabytes: read only the tail, growing it until a usage line appears.
  if (transcriptPath) {
    let fd;
    try {
      fd = fs.openSync(transcriptPath, 'r');
      const { size } = fs.fstatSync(fd);
      for (let chunk = 256 * 1024; ; chunk *= 4) {
        const length = Math.min(chunk, size);
        const buffer = Buffer.alloc(length);
        fs.readSync(fd, buffer, 0, length, size - length);
        const found = lastContext(buffer.toString('utf8'));
        if (found !== null) {
          context = found;
          break;
        }
        if (length === size) break;
      }
    } catch {
      // Transcript not readable yet (very start of a session) — show zero.
    } finally {
      if (fd !== undefined) fs.closeSync(fd);
    }
  }

  const compact = (n) => {
    if (n >= 1_000_000) return (n / 1_000_000).toFixed(2).replace(/\.?0+$/, '') + 'M';
    if (n >= 1_000) return Math.round(n / 1_000) + 'k';
    return String(n);
  };

  // Headline colour escalates as the context window fills up.
  let color = GOLD;
  if (context >= 500_000) color = RED;
  else if (context >= 300_000) color = ORANGE;

  // Prompt-cache warmth, from the payload's prompt_cache (Claude Code ≥ 2.1.251): warm with
  // minutes left, cooling in the last sixth of its TTL, cold once expired. Absent before the
  // first response, so the segment is left out until then.
  const CACHE_WARM = '\x1b[38;2;80;200;120m'; // green
  const CACHE_COOLING = '\x1b[38;2;255;140;0m'; // orange
  const CACHE_COLD = '\x1b[38;2;90;160;255m'; // blue

  function cacheSegment(cache) {
    if (!cache || !cache.caching_observed) return '';
    const ttlSeconds = cache.ttl === '5m' ? 300 : 3600;
    const left = cache.expires_at ? cache.expires_at - Date.now() / 1000 : 0;
    if (!cache.warm || left <= 0) return `${CACHE_COLD}▱▱▱ cold${RESET}`;
    const minutes = Math.ceil(left / 60);
    const isCooling = left <= ttlSeconds / 6;
    const bar = isCooling ? '▰▱▱' : '▰▰▰';
    return `${isCooling ? CACHE_COOLING : CACHE_WARM}${bar} ${minutes} min${RESET}`;
  }

  const cache = cacheSegment(payload.prompt_cache);
  const deleg = delegationSegment(payload);

  process.stdout.write(
    `${color}${compact(context)} tokens${RESET}` +
      (cache ? `${DIM} · ${RESET}${cache}` : '') +
      (deleg ? `${DIM} · ${RESET}${deleg}` : '') +
      `${DIM} · ${modelName}${RESET}`,
  );
}

// Refresh mode never reads stdin (its stdio is ignored) and runs nothing else.
if (process.argv[2] === '--refresh') {
  refresh(process.argv[3], process.argv[4], process.argv[5]);
} else {
  main();
}
