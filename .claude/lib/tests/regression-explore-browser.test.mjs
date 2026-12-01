// Unit tests of the explore lane's per-slot browser server (.claude/lib/regression/explore-browser.mjs)
// through `startServer` with injected fakes: `createConnection` (stores the context getter),
// `chromium` and `devices` (duck-typed Playwright objects, as in regression-guard.test.mjs). No
// browser, no MCP client, no network: a team clone never starts a browser against an environment.
// Every run directory is a temp copy of the run fixture root.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath, pathToFileURL } from 'node:url';

import { startServer } from '../regression/explore-browser.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const FIX = path.join(HERE, 'fixtures/regression/run');
const GUARD_URL = pathToFileURL(path.join(HERE, '../regression/guard.mjs')).href;
const RUNS = '.agents/regression/runs';

// ---------------------------------------------------------------------------------------------
// Fakes

const fakeDevices = {
  'Desktop Chrome': { viewport: { width: 1280, height: 720 }, defaultBrowserType: 'chromium' },
  'Pixel 7': { viewport: { width: 412, height: 915 }, isMobile: true, defaultBrowserType: 'chromium' },
};

function fakeChromium() {
  const chromium = { launched: 0, contexts: [] };
  chromium.launch = async (opts) => {
    chromium.launched += 1;
    chromium.launchOptions = opts;
    return {
      closed: false,
      async newContext(o) {
        const ctx = {
          options: o, routes: [], wsRoutes: [], cookies: [], closed: false,
          route: async (pattern, h) => { ctx.routes.push({ pattern, h }); },
          routeWebSocket: async (pattern, h) => { ctx.wsRoutes.push(h); },
          addCookies: async (c) => { ctx.cookies.push(...c); },
          request: { fetch: async () => fakeResponse(200) },
          close: async () => { ctx.closed = true; },
        };
        chromium.contexts.push(ctx);
        return ctx;
      },
      async close() { this.closed = true; },
    };
  };
  return chromium;
}

function fakeResponse(status) {
  return { status: () => status, headers: () => ({}), body: async () => Buffer.from(''), text: async () => '' };
}

function fakeConnect() {
  const c = { getter: null, config: null, connected: null };
  c.createConnection = async (config, getter) => {
    c.config = config;
    c.getter = getter;
    return { connect: async (transport) => { c.connected = transport; } };
  };
  return c;
}

/** One request through a guarded context's route: `{fulfilled}` or `{aborted}`. */
async function send(ctx, { method = 'GET', url }) {
  const outcome = {};
  const req = { method: () => method, url: () => url, headers: () => ({}), postData: () => null, postDataBuffer: () => null, isNavigationRequest: () => false };
  const route = {
    request: () => req,
    fetch: async () => fakeResponse(200),
    fulfill: async (o) => { outcome.fulfilled = o; },
    abort: async (code) => { outcome.aborted = code; },
  };
  const r = ctx.routes.find((x) => x.pattern === '**/*');
  assert.ok(r, 'the guard installed a route');
  await r.h(route);
  return outcome;
}

// ---------------------------------------------------------------------------------------------
// A run directory as explore.mjs start leaves it

function copyRoot() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'regression-explore-browser-'));
  fs.cpSync(path.join(FIX, 'root'), root, { recursive: true });
  return root;
}

function editConfig(root, fn) {
  const file = path.join(root, '.claude/regression.json');
  const cfg = JSON.parse(fs.readFileSync(file, 'utf8'));
  fn(cfg);
  fs.writeFileSync(file, `${JSON.stringify(cfg, null, 2)}\n`);
}

let seq = 0;
function openRun(root, { kind = 'test', workers = 2, operations = {}, budget = null } = {}) {
  seq += 1;
  const runId = `explore-${kind === 'test' ? 'test' : 'prod'}-20261201T120000Z-${String(seq).padStart(4, '0')}`;
  const runDir = path.join(root, RUNS, runId);
  fs.mkdirSync(path.join(runDir, 'slots'), { recursive: true });
  const host = kind === 'test' ? 'test.shop.example.com' : 'shop.example.com';
  const manifest = {
    run_id: runId, nonce: `nonce-${seq}`, env: kind === 'test' ? 'test' : 'prod', kind, base_url: `https://${host}`, mode: 'explore',
    workers, pacing: { action_delay_ms: 0, requests_per_minute: 0 },
    consent: { strategy: 'decline', cookies: [{ name: 'consent', value: 'no', domain: '.shop.example.com', path: '/' }] },
    selection: [], run_dir: runDir, accounts: [], root,
    policy: { hosts: [host], header: null, operations, rpc: [], budget, stop: { statuses: [403, 429], watch_4xx: [], challenge: [], error_signals: [] } },
    explore: { devices: { desktop: 'Desktop Chrome', mobile: 'Pixel 7' } },
  };
  fs.writeFileSync(path.join(runDir, 'manifest.json'), `${JSON.stringify(manifest, null, 2)}\n`);
  fs.writeFileSync(path.join(runDir, 'explore.json'), `${JSON.stringify({ schema: 1, run_id: runId, state: 'open' })}\n`);
  fs.writeFileSync(path.join(runDir, 'hold.json'), `${JSON.stringify({ pid: process.pid })}\n`);
  fs.writeFileSync(path.join(root, RUNS, 'explore-current.json'), `${JSON.stringify({ run_dir: path.relative(root, runDir), run_id: runId })}\n`);
  return { runDir, manifest };
}

function assign(runDir, k, { device = 'desktop', account = null, spawn = `s${k}` } = {}) {
  const project = device === 'desktop' ? 'desktop-chrome' : 'mobile-safari';
  fs.writeFileSync(path.join(runDir, 'slots', `${k}.assign.json`), `${JSON.stringify({ spawn, kind: 'charter', batch: k, device, project, account })}\n`);
}

async function server(root, slot, chromium = fakeChromium()) {
  const c = fakeConnect();
  const s = await startServer({ root, slot, createConnection: c.createConnection, chromium, devices: fakeDevices, transport: {} });
  return { ...s, getter: c.getter, conn: c, chromium };
}

const readJson = (f) => JSON.parse(fs.readFileSync(f, 'utf8'));

// ---------------------------------------------------------------------------------------------
// Cases

test('explore browser: the context is guarded before the first navigation', async () => {
  const root = copyRoot();
  const { runDir } = openRun(root);
  assign(runDir, 1);
  const s = await server(root, 1);
  assert.ok(s.conn.connected, 'the server connected its transport');
  assert.ok(typeof s.getter === 'function', 'createConnection got a context getter');
  assert.equal(s.chromium.launched, 0, 'no browser before the first tool call');
  const ctx = await s.getter();
  assert.equal(s.chromium.launchOptions.headless, true);
  assert.equal(ctx.options.serviceWorkers, 'block');
  assert.deepEqual(ctx.options.viewport, { width: 1280, height: 720 });
  assert.equal(ctx.options.defaultBrowserType, undefined);
  assert.ok(ctx.routes.some((r) => r.pattern === '**/*'), 'every request routed through the guard');
  assert.deepEqual(ctx.cookies.map((c) => c.name), ['consent']);
  assert.equal(await s.getter(), ctx, 'one context per slot');
  assert.equal(s.chromium.launched, 1);
  assert.ok(fs.existsSync(path.join(runDir, 'slots/1.live/owner.json')), 'the slot claim is held');
  await s.close();
  assert.ok(!fs.existsSync(path.join(runDir, 'slots/1.live')), 'close releases the claim');
});

test('explore browser: refuses outside an open run', async () => {
  const root = copyRoot();
  const none = await server(root, 1);
  await assert.rejects(none.getter(), /explore: no open run/);
  assert.equal(none.chromium.launched, 0);

  const { runDir } = openRun(root);
  const unassigned = await server(root, 1);
  await assert.rejects(unassigned.getter(), /explore: slot 1 has no assignment/);

  assign(runDir, 1);
  const dead = spawnSync(process.execPath, ['-e', '0']).pid;
  fs.writeFileSync(path.join(runDir, 'hold.json'), `${JSON.stringify({ pid: dead })}\n`);
  const gone = await server(root, 1);
  await assert.rejects(gone.getter(), /explore: run holder is gone/);

  fs.writeFileSync(path.join(runDir, 'hold.json'), `${JSON.stringify({ pid: process.pid })}\n`);
  fs.writeFileSync(path.join(runDir, 'explore.json'), `${JSON.stringify({ state: 'closed' })}\n`);
  const closed = await server(root, 1);
  await assert.rejects(closed.getter(), /explore: no open run/);
  assert.equal(closed.chromium.launched, 0, 'never a browser outside an open run');
});

test('explore browser: worker limit holds across slots', async () => {
  const root = copyRoot();
  const { runDir } = openRun(root, { workers: 1 });
  assign(runDir, 1);
  assign(runDir, 2);
  const one = await server(root, 1);
  const two = await server(root, 2);
  await one.getter();
  await assert.rejects(two.getter(), /explore: workers reached \(1\)/);
  assert.equal(two.chromium.launched, 0);
  assert.ok(!fs.existsSync(path.join(runDir, 'slots/2.live')), 'a refused slot keeps no claim');
  await one.close();
  await two.getter();
  assert.equal(two.chromium.launched, 1);
  await two.close();
});

test('explore browser: slots share the run\'s budget', async () => {
  const root = copyRoot();
  const { runDir } = openRun(root, {
    kind: 'production', workers: 2, budget: 1,
    operations: { 'price-call': { method: 'GET', url: '^https://shop\\.example\\.com/api/price', cost: 1, backend_calls: 4 } },
  });
  assign(runDir, 1);
  assign(runDir, 2);
  const one = await server(root, 1);
  const two = await server(root, 2);
  const c1 = await one.getter();
  const c2 = await two.getter();
  assert.ok((await send(c1, { url: 'https://shop.example.com/api/price?sku=1' })).fulfilled, 'slot 1 within the budget');
  assert.equal((await send(c2, { url: 'https://shop.example.com/api/price?sku=2' })).aborted, 'blockedbyclient', 'slot 2 over the run\'s budget');
  assert.equal(readJson(path.join(runDir, 'stop.json')).reason, 'budget reached');
  assert.equal(readJson(path.join(runDir, 'budget.json')).reserved, 1, 'one ledger in the run directory');
  await one.close();
  await two.close();
});

test('explore browser: two slots never share an account', async () => {
  const root = copyRoot();
  const { runDir } = openRun(root, { workers: 2 });
  const state = path.join(root, 'state.json');
  fs.writeFileSync(state, '{}\n');
  fs.writeFileSync(path.join(root, 'session.mjs'), `console.log(${JSON.stringify(state)});\n`);
  editConfig(root, (cfg) => { cfg.runner.test_data.session = `${process.execPath} session.mjs session`; });
  assign(runDir, 1, { account: 'shopper' });
  assign(runDir, 2, { account: 'shopper' });
  const one = await server(root, 1);
  const two = await server(root, 2);
  const ctx = await one.getter();
  assert.equal(ctx.options.storageState, state, 'signed in through the session adapter');
  await assert.rejects(two.getter(), /explore: account shopper held by slot 1/);
  assert.ok(!fs.existsSync(path.join(runDir, 'slots/2.live')), 'the refused slot released its own claim');
  await one.close();
  assert.ok(!fs.existsSync(path.join(runDir, 'accounts/shopper')), 'close releases the account');
});

test('explore browser: production sign-in needs the attestation', async () => {
  const root = copyRoot();
  const { runDir } = openRun(root, { kind: 'production', workers: 2 });
  const state = path.join(root, 'state.json');
  fs.writeFileSync(state, '{}\n');
  // No attestation: the adapter prints the state path without signing in through the guard.
  fs.writeFileSync(path.join(root, 'plain.mjs'), `console.log(${JSON.stringify(state)});\n`);
  fs.writeFileSync(path.join(root, 'attested.mjs'), [
    `import { attestSession, loadRunManifest } from ${JSON.stringify(GUARD_URL)};`,
    'attestSession(loadRunManifest(), process.argv[4]);',
    `console.log(${JSON.stringify(state)});`,
  ].join('\n'));
  editConfig(root, (cfg) => { cfg.runner.test_data.session = `${process.execPath} plain.mjs session`; });
  assign(runDir, 1, { account: 'shopper' });
  const plain = await server(root, 1);
  await assert.rejects(plain.getter(), /session not guard-attested for shopper/);
  assert.equal(plain.chromium.launched, 0);
  assert.equal(readJson(path.join(runDir, 'stop.json')).reason, 'session not guard-attested for shopper');

  const fresh = openRun(root, { kind: 'production', workers: 2 });
  editConfig(root, (cfg) => { cfg.runner.test_data.session = `${process.execPath} attested.mjs session`; });
  assign(fresh.runDir, 1, { account: 'shopper' });
  const ok = await server(root, 1);
  const ctx = await ok.getter();
  assert.equal(ctx.options.storageState, state);
  const events = fs.readFileSync(path.join(fresh.runDir, 'guard.jsonl'), 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l));
  assert.ok(events.some((e) => e.kind === 'session-start' && e.account === 'shopper' && e.test === 'explore-s1'));
  assert.ok(events.some((e) => e.kind === 'session' && e.account === 'shopper' && e.test === 'explore-s1'));
  await ok.close();
});
