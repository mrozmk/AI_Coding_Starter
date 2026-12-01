// The browser server of one explore slot (regression.md §18): a stdio MCP server, started by Claude
// Code from the inline `mcpServers` entry of `regression-explorer-<k>` (agents-gen.mjs), that gives
// the slot agent the `@playwright/mcp` browser tools over a context guard.mjs guarded before its
// first navigation. `createConnection(config, contextGetter)` is the seam: the getter refuses outside
// an open explore run, takes the slot's claims (the run's `workers`, one slot per account), signs in
// through the session adapter (on production only with the guard's attestation) and returns
// `newGuardedContext` — never a plain `browser.newContext`. Plain `--allowed-origins` flags were
// rejected: they are no security boundary and do not cover redirects. Budget, pacing and stop are
// the run directory's files, so every slot shares them. stdout is the MCP protocol channel: every
// diagnostic goes to stderr. `@playwright/mcp` and `playwright` come from the project's install.
//
//   node .claude/lib/regression/explore-browser.mjs --slot <k> [--root <dir>]   (Claude Code starts it; not for people)
//   exit 2 = usage / a module not installed in the project

import fs from 'node:fs';
import path from 'node:path';
import { createRequire } from 'node:module';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { execFileSync } from 'node:child_process';
import { newGuardedContext, loadRunManifest, createLedger, stopRun, setCurrentTest, ownerLock, ownerAlive } from './guard.mjs';
import { loadConfig, RUNS_DIR } from './config.mjs';

const MCP_HINT = 'npm i -D --save-exact @playwright/mcp@<version>';

const readJson = (file) => { try { return JSON.parse(fs.readFileSync(file, 'utf8')); } catch { return null; } };
const fail = (msg) => { throw new Error(`explore: ${msg}`); };

/** The open run this slot belongs to and its assignment, or a thrown `explore: …` refusal. */
function openRun(root, slot) {
  const current = readJson(path.resolve(root, RUNS_DIR, 'explore-current.json'));
  if (!current?.run_dir) fail('no open run');
  const runDir = path.resolve(root, current.run_dir);
  const state = readJson(path.join(runDir, 'explore.json'))?.state;
  if (state !== 'open') fail(`no open run (${current.run_id ?? current.run_dir} is ${state ?? 'unreadable'})`);
  if (!ownerAlive(readJson(path.join(runDir, 'hold.json')))) fail('run holder is gone');
  const manifestFile = path.join(runDir, 'manifest.json');
  const manifest = loadRunManifest(manifestFile);
  const a = readJson(path.join(runDir, 'slots', `${slot}.assign.json`));
  if (!a?.spawn) fail(`slot ${slot} has no assignment`);
  return { runDir, manifestFile, manifest, assignment: a };
}

/** Live slot claims of the run (a claim whose owner died does not count). */
function liveSlots(runDir) {
  const dir = path.join(runDir, 'slots');
  return fs.readdirSync(dir).filter((f) => f.endsWith('.live')).filter((f) => ownerAlive(readJson(path.join(dir, f, 'owner.json')))).length;
}

/** `[program, ...args]` of a configured command line (split on whitespace, as the fixture's SESSION_COMMAND). */
const argvOf = (command) => String(command ?? '').trim().split(/\s+/).filter(Boolean);

/** Sign `account` in through the session adapter; the storage-state path it printed. */
function signIn(root, run, account, testId) {
  const { manifest, manifestFile } = run;
  const ledger = createLedger(manifest.run_dir, { nonce: manifest.nonce });
  const loaded = loadConfig(root);
  const [program, ...args] = argvOf(loaded.config?.runner?.test_data?.session);
  if (!program) fail('runner.test_data.session is not configured');
  ledger.record({ kind: 'session-start', account, test: testId });
  let file;
  try {
    file = execFileSync(program, [...args, manifest.env, account], {
      cwd: root, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'],
      env: { ...process.env, REGRESSION_RUN: manifestFile, REGRESSION_ENV: manifest.env, REGRESSION_ENV_KIND: manifest.kind, REGRESSION_TEST_ID: testId },
    }).trim();
  } catch (err) {
    ledger.record({ kind: 'session-failed', account, test: testId });
    fail(`sign-in failed for ${account} (${err.status ?? err.code ?? 'error'})`);
  }
  if (manifest.kind === 'production' && !ledger.events().some((e) => e.kind === 'session' && e.account === account && e.test === testId)) {
    stopRun(`session not guard-attested for ${account}`, manifest);
    throw new Error(`session not guard-attested for ${account}`);
  }
  return file;
}

/**
 * Start the slot's server: `createConnection` gets the context getter and the server connects to
 * `transport`. `{close, getter}` — `close()` closes the browser and releases the slot's claims.
 */
export async function startServer({ root, slot, createConnection, chromium, devices, transport }) {
  let pending = null;
  let browser = null;
  const claims = [];

  const release = () => {
    while (claims.length) { try { claims.pop().release(); } catch { /* the lock keeps its token */ } }
  };
  const close = async () => {
    const b = browser;
    browser = null;
    pending = null;
    release();
    if (b) { try { await b.close(); } catch { /* already gone */ } }
  };

  const open = async () => {
    const run = openRun(root, slot);
    const { runDir, manifest, assignment: a } = run;
    const live = ownerLock(path.join(runDir, 'slots', `${slot}.live`), { pid: process.pid, slot, spawn: a.spawn });
    const got = live.acquire();
    if (!got.ok) fail(`slot ${slot} is already claimed`);
    claims.push(live);
    const workers = manifest.workers ?? 1;
    if (liveSlots(runDir) > workers) fail(`workers reached (${workers})`);
    if (a.account) {
      fs.mkdirSync(path.join(runDir, 'accounts'), { recursive: true });
      const acc = ownerLock(path.join(runDir, 'accounts', a.account), { pid: process.pid, slot });
      const held = acc.acquire();
      if (!held.ok) fail(`account ${a.account} held by slot ${held.holder?.slot ?? '?'}`);
      claims.push(acc);
    }
    const testId = `explore-${a.spawn}`;
    setCurrentTest({ testId, id: null, project: a.project });
    const storageState = a.account ? signIn(root, run, a.account, testId) : null;
    const name = manifest.explore?.devices?.[a.device];
    const descriptor = name ? devices[name] : undefined;
    if (!descriptor) fail(`unknown Playwright device ${name ?? a.device}`);
    const { defaultBrowserType, ...options } = descriptor;
    browser = await chromium.launch({ headless: true });
    const context = await newGuardedContext(browser, manifest, { ...options, ...(storageState ? { storageState } : {}) });
    if (manifest.consent?.cookies?.length) await context.addCookies(manifest.consent.cookies);
    return context;
  };

  const getter = () => {
    pending ??= open().catch(async (err) => {
      await close();
      throw err;
    });
    return pending;
  };

  if (transport) {
    const prev = transport.onclose;
    transport.onclose = () => { prev?.(); close(); };
  }
  const server = await createConnection({ browser: { launchOptions: { headless: true } }, capabilities: [] }, getter);
  await server.connect(transport);
  return { server, getter, close, release };
}

/** Import `spec` as the project resolves it (the project's own install), or null. */
async function importFrom(requireFn, spec) {
  let resolved;
  try { resolved = requireFn.resolve(spec); } catch { return null; }
  const mod = await import(pathToFileURL(resolved).href);
  return mod.default && typeof mod.default === 'object' ? { ...mod.default, ...mod } : mod;
}

export async function main(argv = process.argv.slice(2)) {
  let root = process.cwd();
  let slot = null;
  for (let i = 0; i < argv.length; i += 1) {
    if (argv[i] === '--slot' && i + 1 < argv.length) slot = Number(argv[++i]);
    else if (argv[i] === '--root' && i + 1 < argv.length) root = argv[++i];
    else { process.stderr.write(`explore: unknown argument ${argv[i]}\n`); return 2; }
  }
  if (!(Number.isInteger(slot) && slot > 0)) { process.stderr.write('explore: --slot <k> is required\n'); return 2; }
  root = path.resolve(root);
  const projectRequire = createRequire(path.join(root, 'package.json'));
  const mcp = await importFrom(projectRequire, '@playwright/mcp');
  if (!mcp?.createConnection) { process.stderr.write(`explore: @playwright/mcp not installed in the project — ${MCP_HINT}\n`); return 2; }
  // Its own dependencies resolve from its install: playwright, and the MCP stdio transport (the SDK
  // itself, or the copy bundled in playwright-core since @playwright/mcp stopped depending on it).
  const mcpRequire = createRequire(projectRequire.resolve('@playwright/mcp'));
  const pw = (await importFrom(projectRequire, 'playwright')) ?? (await importFrom(mcpRequire, 'playwright'));
  if (!pw?.chromium) { process.stderr.write(`explore: playwright not installed in the project — ${MCP_HINT}\n`); return 2; }
  const stdio = (await importFrom(projectRequire, '@modelcontextprotocol/sdk/server/stdio.js'))
    ?? (await importFrom(mcpRequire, '@modelcontextprotocol/sdk/server/stdio.js'))
    ?? (await importFrom(createRequire(mcpRequire.resolve('playwright')), 'playwright-core/lib/utilsBundle'));
  if (!stdio?.StdioServerTransport) { process.stderr.write(`explore: the MCP stdio transport not found next to @playwright/mcp — ${MCP_HINT}\n`); return 2; }

  const s = await startServer({ root, slot, createConnection: mcp.createConnection, chromium: pw.chromium, devices: pw.devices, transport: new stdio.StdioServerTransport() });
  const stop = async () => { await s.close(); process.exit(0); };
  process.on('SIGTERM', stop);
  process.on('SIGINT', stop);
  process.on('exit', s.release);
  return null;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  main().then((code) => { if (code !== null) process.exitCode = code; }, (err) => {
    process.stderr.write(`explore: ${err.message}\n`);
    process.exitCode = 2;
  });
}
