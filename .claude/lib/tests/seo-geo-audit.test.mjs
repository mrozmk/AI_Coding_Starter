// Offline tests of the /seo-geo-audit probe (fetch-site.mjs) and its command/checklist text.
// Every request goes to a loopback server on 127.0.0.1; a fetch recorder refuses anything else.
import { test, after } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import http from 'node:http';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';

import * as probe from '../../skills/seo-geo-audit/fetch-site.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(HERE, '../../..');
const SKILL = path.join(ROOT, '.claude/skills/seo-geo-audit');
const COMMAND = path.join(ROOT, '.claude/commands/seo-geo-audit.md');

// Fetch recorder: the offline proof. Only loopback with manual redirects reaches the network.
const attempts = [];
const realFetch = globalThis.fetch;
globalThis.fetch = async (url, init = {}) => {
  const u = String(url);
  attempts.push({ url: u, method: init.method ?? 'GET', headers: init.headers ?? {} });
  if (new URL(u).hostname === '127.0.0.1' && init.redirect === 'manual') return realFetch(url, init);
  throw new Error('test: off-loopback fetch ' + u);
};
after(() => {
  globalThis.fetch = realFetch;
});

const NOT_FOUND = '<html><body><h1>Nie znaleziono</h1><a href="/">Strona główna</a></body></html>';

function html(body, status = 200, headers = {}) {
  return (req, res) => {
    res.writeHead(status, { 'content-type': 'text/html; charset=utf-8', ...headers });
    res.end(body);
  };
}
function redirect(status, location) {
  return (req, res) => {
    res.writeHead(status, { location });
    res.end();
  };
}
function text(body, status = 200, type = 'text/plain') {
  return (req, res) => {
    res.writeHead(status, { 'content-type': type });
    res.end(body);
  };
}

// routes: path → handler, or (base, port) => that table when a route names the server's own
// address; "/seo-geo-probe-*" matches the probe's random 404 path.
async function startServer(routes = {}) {
  const log = [];
  let table = {};
  const server = http.createServer((req, res) => {
    log.push({ method: req.method, url: req.url, headers: req.headers });
    const p = new URL(req.url, 'http://x').pathname;
    const h = table[p] ?? (p.startsWith('/seo-geo-probe-') ? table['/seo-geo-probe-*'] : undefined);
    (h ?? html(NOT_FOUND, 404))(req, res);
  });
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  const base = `http://127.0.0.1:${server.address().port}`;
  table = typeof routes === 'function' ? routes(base, server.address().port) : routes;
  const close = () =>
    new Promise((r) => {
      server.closeAllConnections?.();
      server.close(() => r());
    });
  return { base, port: server.address().port, log, close };
}

async function closedPort() {
  const s = http.createServer();
  await new Promise((r) => s.listen(0, '127.0.0.1', r));
  const port = s.address().port;
  await new Promise((r) => s.close(r));
  return port;
}

const page = (inner, head = '') =>
  `<!doctype html><html lang="pl"><head><title>Strona testowa</title>${head}</head><body>${inner}</body></html>`;

const noLocalhost = (from) =>
  assert.equal(attempts.slice(from).filter((a) => new URL(a.url).hostname !== '127.0.0.1').length, 0);

test('hostVariants builds scheme x www/apex variants', () => {
  assert.deepEqual(
    probe.hostVariants('https://www.example.com/a?b=1').sort(),
    [
      'http://example.com/a?b=1',
      'http://www.example.com/a?b=1',
      'https://example.com/a?b=1',
      'https://www.example.com/a?b=1',
    ].sort(),
  );
  assert.equal(probe.hostVariants('http://127.0.0.1:8080/').length, 2);
});

test('hopChanges classifies scheme, host and path changes', () => {
  assert.deepEqual(probe.hopChanges('http://a.com/x', 'https://a.com/x'), ['scheme']);
  assert.deepEqual(probe.hopChanges('https://a.com/', 'https://www.a.com/'), ['host']);
  assert.deepEqual(probe.hopChanges('https://a.com/', 'https://a.com/pl/'), ['path']);
  assert.deepEqual(probe.hopChanges('https://a.com/x', 'https://a.com/x?y=1'), ['path']);
});

test('redirectChain records a second permanent hop', async (t) => {
  const s = await startServer({ '/a': redirect(301, '/b'), '/b': redirect(301, '/c'), '/c': html(page('c')) });
  t.after(s.close);
  const r = await probe.redirectChain(s.base + '/a', probe.allowedHosts(s.base + '/'));
  assert.equal(r.hops.length, 2);
  assert.deepEqual(r.hops.map((h) => h.status), [301, 301]);
  assert.equal(r.final.status, 200);
});

test('redirectChain passes a single 301', async (t) => {
  const s = await startServer({ '/one': redirect(308, '/c'), '/c': html(page('c')) });
  t.after(s.close);
  const r = await probe.redirectChain(s.base + '/one', probe.allowedHosts(s.base + '/'));
  assert.equal(r.hops.length, 1);
  assert.equal(r.final.status, 200);
});

test('redirectChain marks a temporary path redirect as a path change', async (t) => {
  const s = await startServer({ '/': redirect(302, '/pl/'), '/pl/': html(page('pl')) });
  t.after(s.close);
  const r = await probe.redirectChain(s.base + '/', probe.allowedHosts(s.base + '/'));
  assert.equal(r.hops[0].status, 302);
  assert.deepEqual(r.hops[0].changes, ['path']);
});

test('redirectChain reports a connection failure as an error', async () => {
  const port = await closedPort();
  const url = `http://127.0.0.1:${port}/`;
  const r = await probe.redirectChain(url, probe.allowedHosts(url));
  assert.equal(r.final, null);
  assert.ok(r.error);
  assert.equal(r.hops.length, 0);
});

test('redirectChain stops on a loop', async (t) => {
  const routes = { '/l1': redirect(301, '/l2'), '/l2': redirect(301, '/l1'), '/end': html(page('end')) };
  for (let i = 1; i <= 5; i++) routes[`/five${i}`] = redirect(301, i < 5 ? `/five${i + 1}` : '/end');
  for (let i = 1; i <= 6; i++) routes[`/six${i}`] = redirect(301, i < 6 ? `/six${i + 1}` : '/end');
  const s = await startServer(routes);
  t.after(s.close);
  const hosts = probe.allowedHosts(s.base + '/');
  const loop = await probe.redirectChain(s.base + '/l1', hosts);
  assert.equal(loop.loop, true);
  assert.equal(loop.final, null);
  const five = await probe.redirectChain(s.base + '/five1', hosts);
  assert.equal(five.final.status, 200);
  assert.equal(five.truncated, undefined);
  const six = await probe.redirectChain(s.base + '/six1', hosts);
  assert.equal(six.truncated, true);
  assert.equal(six.final, null);
});

test('off-host redirect is recorded and never requested', async (t) => {
  const s = await startServer((base, port) => ({ '/away': redirect(302, `http://localhost:${port}/x`) }));
  t.after(s.close);
  const target = `http://localhost:${s.port}/x`;
  const from = attempts.length;
  const r = await probe.request(s.base + '/away', { hosts: probe.allowedHosts(s.base + '/') });
  assert.equal(r.offHost, target);
  assert.equal(r.status, 0);
  assert.equal(attempts.slice(from).filter((a) => a.url.includes('localhost')).length, 0);
});

test('off-host sitemap is recorded and never requested', async (t) => {
  const s = await startServer((base, port) => ({
    '/': html(page('<p>Strona główna</p>')),
    '/robots.txt': text(`User-agent: *\nAllow: /\nSitemap: http://localhost:${port}/sm.xml\nSitemap: http://127.0.0.1:${port}/sm-moved.xml\n`),
    '/sm-moved.xml': redirect(301, `http://localhost:${port}/sm2.xml`),
  }));
  const port = s.port;
  t.after(s.close);
  const from = attempts.length;
  const r = await probe.run(s.base + '/', {});
  assert.equal(r.sitemaps[0].offHost, `http://localhost:${port}/sm.xml`);
  assert.equal(r.sitemaps[1].url, `${s.base}/sm-moved.xml`);
  assert.equal(r.sitemaps[1].offHost, `http://localhost:${port}/sm2.xml`);
  for (const e of r.sitemaps.slice(0, 2)) {
    assert.equal('valid' in e || 'urlCount' in e || 'hasLastmod' in e, false);
  }
  noLocalhost(from);
});

test('off-host canonical and llms.txt links are never requested', async (t) => {
  const s = await startServer((base, port) => ({
    '/': html(page('<p>x</p>', `<link rel="canonical" href="http://localhost:${port}/c">`)),
    '/llms.txt': text(`# Site\n\n- [Link](http://localhost:${port}/l)\n`),
  }));
  const port = s.port;
  t.after(s.close);
  const from = attempts.length;
  const r = await probe.run(s.base + '/', {});
  assert.equal(r.canonicalTarget.offHost, `http://localhost:${port}/c`);
  assert.equal(r.llmsTxt.sampledLinks[0].offHost, `http://localhost:${port}/l`);
  noLocalhost(from);
});

test('off-host sitemap loc is not offered as a candidate', async (t) => {
  const s = await startServer((base, port) => ({
    '/': html(page('<p>x</p>')),
    '/sitemap.xml': text(
      `<?xml version="1.0"?><urlset><url><loc>http://localhost:${port}/p</loc></url><url><loc>http://127.0.0.1:${port}/svc</loc></url></urlset>`,
      200,
      'application/xml',
    ),
  }));
  t.after(s.close);
  const r = await probe.run(s.base + '/', {});
  const sm = r.sitemaps.find((e) => e.url === `${s.base}/sitemap.xml`);
  assert.deepEqual(sm.sampleUrls, [`${s.base}/svc`]);
  assert.equal(sm.sampleOffHost, 1);
});

test('extractLinks keeps footer links past the cap and ORs inFooter', () => {
  const base = 'http://127.0.0.1:8080/';
  const hosts = probe.allowedHosts(base);
  let nav = '';
  for (let i = 0; i < 200; i++) nav += `<a href="/n${i}">Link ${i}</a>`;
  nav += '<a href="/n0">x</a>';
  const doc = page(
    `<nav>${nav}</nav><main>tekst</main><footer><a href="/privacy">Polityka prywatności</a><a href="/n0">x</a></footer>`,
  );
  const { links, truncated } = probe.extractLinks(doc, base, hosts);
  const privacy = links.find((l) => l.href === 'http://127.0.0.1:8080/privacy');
  assert.equal(privacy.inFooter, true);
  const n0x = links.filter((l) => l.href === 'http://127.0.0.1:8080/n0' && l.anchor === 'x');
  assert.equal(n0x.length, 1);
  assert.equal(n0x[0].inFooter, true);
  assert.ok(links.filter((l) => !l.inFooter).length <= 150);
  assert.equal(truncated, true);
});

test('soft404 records links back into the site', async (t) => {
  const s = await startServer({ '/': html(page('<p>x</p>')) });
  t.after(s.close);
  const r = await probe.run(s.base + '/', {});
  assert.equal(r.soft404.status, 404);
  assert.ok(r.soft404.internalLinks >= 1);
  assert.equal(r.soft404.linksHome, true);
});

test('hreflang return links are checked on same-host alternates only', async (t) => {
  const s = await startServer((base) => ({
    '/': html(
      page(
        '<p>pl</p>',
        `<link rel="alternate" hreflang="pl" href="${base}/"><link rel="alternate" hreflang="en" href="${base}/en/"><link rel="alternate" hreflang="de" href="https://example.de/">`,
      ),
    ),
    '/en/': html(page('<p>en</p>', `<link rel="alternate" hreflang="pl" href="${base}/">`)),
  }));
  const base = s.base;
  t.after(s.close);
  const from = attempts.length;
  const r = await probe.run(base + '/', {});
  assert.equal(r.page.hreflangLinks.length, 3);
  assert.deepEqual(Object.keys(r.page.hreflangLinks[0]).sort(), ['href', 'lang']);
  const en = r.hreflangReturn.find((e) => e.href === `${base}/en/`);
  assert.equal(en.returnLink, true);
  const de = r.hreflangReturn.find((e) => e.href === 'https://example.de/');
  assert.equal(de.notFetched, 'other host');
  assert.equal(attempts.slice(from).filter((a) => a.url.includes('example.de')).length, 0);
});

test('hreflang alternate that cannot be read is unknown, not a missing return link', async (t) => {
  const ext = ['https://a.example/', 'https://b.example/', 'https://c.example/', 'https://d.example/'];
  const s = await startServer((base) => ({
    '/': html(
      page(
        '<p>pl</p>',
        ext.map((h, i) => `<link rel="alternate" hreflang="x${i}" href="${h}">`).join('') +
          `<link rel="alternate" hreflang="fr" href="${base}/fr/"><link rel="alternate" hreflang="it" href="${base}/it/">`,
      ),
    ),
    '/fr/': html('<html><body>forbidden</body></html>', 403),
    '/it/': html(page('<p>it</p>')),
  }));
  const base = s.base;
  t.after(s.close);
  const r = await probe.run(base + '/', {});
  const fr = r.hreflangReturn.find((e) => e.href === `${base}/fr/`);
  const it = r.hreflangReturn.find((e) => e.href === `${base}/it/`);
  assert.equal(fr.returnLink, null);
  assert.equal(fr.status, 403);
  assert.equal(it.returnLink, false);
  for (const h of ext) assert.equal(r.hreflangReturn.find((e) => e.href === h).notFetched, 'other host');
  assert.ok(s.log.some((l) => l.url === '/fr/'));
  assert.ok(s.log.some((l) => l.url === '/it/'));
});

test('extractLinks keeps hrefs with a fragment', () => {
  const base = 'http://127.0.0.1:8080/';
  const { links } = probe.extractLinks(
    page('<a href="/oferta#cennik">Cennik usług</a><a href="#top">Do góry</a>'),
    base,
    probe.allowedHosts(base),
  );
  assert.ok(links.some((l) => l.href === 'http://127.0.0.1:8080/oferta' && l.anchor === 'Cennik usług'));
  assert.equal(links.some((l) => l.anchor === 'Do góry'), false);
});

test('extractLinks reads the href attribute under the document base', () => {
  const base = 'http://127.0.0.1:8080/';
  const hosts = probe.allowedHosts(base);
  const a = probe.extractLinks(page('<a data-href="/tracking" href="/oferta">Oferta</a>'), base, hosts);
  assert.deepEqual(a.links.map((l) => l.href), ['http://127.0.0.1:8080/oferta']);
  const b = probe.extractLinks(page('<a href="uslugi">Usługi</a>', '<base href="/pl/">'), base, hosts);
  assert.deepEqual(b.links.map((l) => l.href), ['http://127.0.0.1:8080/pl/uslugi']);
});

test('extractLinks reads unquoted and entity-encoded hrefs', () => {
  const base = 'http://127.0.0.1:8080/';
  const { links } = probe.extractLinks(
    page(
      '<a href=/oferta/>Oferta</a><a href="/szukaj?a=1&#038;b=2">Szukaj</a><a href=\'/k?x=1&amp;y=2\'>Kontakt</a><a href=uslugi>Usługi</a>',
      '<base href=/pl/>',
    ),
    base,
    probe.allowedHosts(base),
  );
  assert.deepEqual(links.map((l) => l.href), [
    'http://127.0.0.1:8080/oferta/',
    'http://127.0.0.1:8080/szukaj?a=1&b=2',
    'http://127.0.0.1:8080/k?x=1&y=2',
    'http://127.0.0.1:8080/pl/uslugi',
  ]);
});

test('unquoted hreflang alternates are read', async (t) => {
  const s = await startServer({
    '/pl/': html(page('<p>pl</p>', '<link rel=alternate hreflang=en href=/en/>')),
  });
  t.after(s.close);
  const r = await probe.run(s.base + '/pl/', { page: true });
  assert.deepEqual(r.page.hreflangLinks, [{ lang: 'en', href: `${s.base}/en/` }]);
  assert.deepEqual(r.page.hreflang, ['en']);
});

test('the text side file decodes numeric character references', async (t) => {
  const s = await startServer({ '/': html(page('<p>Oferta &#8211; cennik &#x201E;Pro&#8221;</p>')) });
  t.after(s.close);
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'seogeo-'));
  await probe.run(s.base + '/', { page: true, out: path.join(dir, 'p.json') });
  const txt = fs.readFileSync(path.join(dir, 'p.txt'), 'utf8');
  assert.ok(txt.includes('Oferta – cennik „Pro”'), txt);
});

test('a different port on the same address is off-host', async (t) => {
  const other = await startServer({ '/': html(page('other')) });
  t.after(other.close);
  const s = await startServer({
    '/to2': redirect(302, `${other.base}/`),
    '/': html(page(`<a href="${other.base}/x">Inny serwis</a><a href="/ok">Ok</a>`)),
  });
  t.after(s.close);
  const hosts = probe.allowedHosts(s.base + '/');
  const r = await probe.request(s.base + '/to2', { hosts });
  assert.equal(r.offHost, `${other.base}/`);
  const { links } = probe.extractLinks(page(`<a href="${other.base}/x">Inny</a>`), s.base + '/', hosts);
  assert.equal(links.length, 0);
  await probe.run(s.base + '/', { page: true });
  assert.equal(other.log.length, 0);
  assert.deepEqual([...probe.allowedHosts('http://127.0.0.1:8080/')], ['127.0.0.1:8080']);
});

test('an unread response is unknown, not missing', async (t) => {
  const s = await startServer((base, port) => ({
    '/': html(page('<p>x</p>')),
    '/robots.txt': redirect(301, `http://localhost:${port}/robots.txt`),
    '/seo-geo-probe-*': redirect(302, `http://localhost:${port}/gone`),
  }));
  const port = s.port;
  t.after(s.close);
  const r = await probe.run(s.base + '/', {});
  assert.equal(r.robots.unread, true);
  assert.equal(r.robots.offHost, `http://localhost:${port}/robots.txt`);
  assert.equal('missing' in r.robots, false);
  assert.equal(r.soft404.unread, true);
  assert.equal('internalLinks' in r.soft404, false);
});

test('a bare domain yields one input variant', async (t) => {
  assert.equal(probe.normalizeInput('example.com/oferta#kontakt'), 'https://example.com/oferta');
  const s = await startServer((base) => ({ '/': html(page('<p>x</p>', `<link rel="canonical" href="${base}/">`)) }));
  t.after(s.close);
  const r = await probe.run(s.base, {});
  assert.equal(r.redirects.variants.length, 2);
  assert.deepEqual(r.redirects.variants.map((v) => new URL(v.start).protocol).sort(), ['http:', 'https:']);
  assert.equal(r.canonicalTarget.selfReferencing, true);
});

test('links in comments and scripts are ignored', () => {
  const base = 'http://127.0.0.1:8080/';
  const { links } = probe.extractLinks(
    page(
      `<!-- <a href="/oferta">Rezerwuj</a> --><script>const s='<a href="/oferta">Rezerwuj</a>'</script><a href="/kontakt">Kontakt</a>`,
    ),
    base,
    probe.allowedHosts(base),
  );
  assert.deepEqual(links.map((l) => l.href), ['http://127.0.0.1:8080/kontakt']);
});

test('a canonical alternate is still checked for its return link', async (t) => {
  const s = await startServer((base) => ({
    '/pl/': html(
      page('<p>pl</p>', `<link rel="canonical" href="${base}/en/"><link rel="alternate" hreflang="en" href="${base}/en/">`),
    ),
    '/en/': html(page('<p>en</p>')),
  }));
  const base = s.base;
  t.after(s.close);
  const r = await probe.run(base + '/pl/', { page: true });
  const en = r.hreflangReturn.find((e) => e.href === `${base}/en/`);
  assert.equal(en.returnLink, false);
});

test('a 403 on the random path leaves 404 links unknown', async (t) => {
  const s = await startServer({
    '/': html(page('<p>x</p>')),
    '/seo-geo-probe-*': html('<html><body>blocked</body></html>', 403),
  });
  t.after(s.close);
  const r = await probe.run(s.base + '/', {});
  assert.equal(r.soft404.linksUnknown, true);
  assert.equal('internalLinks' in r.soft404, false);
});

test('variant chains do not wait for the body', async (t) => {
  const s = await startServer({
    '/slow': (req, res) => {
      res.writeHead(200, { 'content-type': 'text/html' });
      res.write('<html>');
    },
  });
  t.after(s.close);
  const started = Date.now();
  const r = await probe.redirectChain(s.base + '/slow', probe.allowedHosts(s.base + '/'));
  assert.equal(r.final.status, 200);
  assert.ok(Date.now() - started < 5000);
});

test('page mode requests no host-level endpoint', async (t) => {
  const s = await startServer({ '/svc': html(page('<p>Usługa</p><a href="/kontakt">Kontakt</a>')) });
  t.after(s.close);
  const from = attempts.length;
  const r = await probe.run(s.base + '/svc', { page: true });
  assert.equal(r.mode, 'page');
  const mine = attempts.slice(from);
  for (const p of ['/robots.txt', '/llms.txt', '/sitemap', '/seo-geo-probe-', '/.well-known', '/index.md', '/svc.md']) {
    assert.equal(mine.some((a) => new URL(a.url).pathname.startsWith(p)), false, p);
  }
  const hdr = (a, k) => String(a.headers[k] ?? '');
  assert.equal(mine.some((a) => /text\/markdown/.test(hdr(a, 'accept'))), false);
  assert.equal(mine.some((a) => /OAI-SearchBot|GPTBot|PerplexityBot|Googlebot|AuditAI/.test(hdr(a, 'user-agent'))), false);
  assert.equal(r.redirects.variants.length, 1);
});

test('fetch-site.mjs --page CLI writes a page-mode file', async (t) => {
  const other = await startServer();
  t.after(other.close);
  const s = await startServer((base) => ({
    '/svc': html(
      page(
        `<p>Usługa testowa.</p><a href="${other.base}/x">Inny</a>`,
        `<link rel="alternate" hreflang="en" href="${base}/svc-en">`,
      ),
    ),
    '/svc-en': redirect(302, `${other.base}/en`),
  }));
  const base = s.base;
  t.after(s.close);
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'seogeo-'));
  const out = path.join(dir, 'svc.json');
  const code = await new Promise((resolve) => {
    const c = spawn(process.execPath, [path.join(SKILL, 'fetch-site.mjs'), `${base}/svc`, out, '--page'], {
      stdio: 'ignore',
    });
    c.on('exit', resolve);
  });
  assert.equal(code, 0);
  const r = JSON.parse(fs.readFileSync(out, 'utf8'));
  assert.equal(r.mode, 'page');
  assert.ok(fs.existsSync(path.join(dir, 'svc.txt')));
  assert.ok(s.log.length > 0);
  assert.ok(s.log.every((l) => l.url.startsWith('/svc')));
  assert.equal(other.log.length, 0);
});

test('the page fetch and its redirect chain are one traversal', async (t) => {
  let n = 0;
  const s = await startServer({
    '/hop': (req, res) => redirect(302, n++ === 0 ? '/t1' : '/t2')(req, res),
    '/t1': html(page('t1')),
    '/t2': html(page('t2')),
  });
  t.after(s.close);
  const r = await probe.run(s.base + '/hop', { page: true });
  assert.ok(r.page.finalUrl.endsWith('/t1'));
  assert.ok(r.redirects.variants[0].final.url.endsWith('/t1'));
  assert.equal(s.log.filter((l) => l.url === '/hop').length, 1);
});

test('probe writes txt and html side files', async (t) => {
  const body = page('<h1>Nagłówek</h1><p>To jest zdanie z treści strony.</p><p>Drugi akapit &amp; więcej.</p>');
  const s = await startServer({ '/': html(body) });
  t.after(s.close);
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'seogeo-'));
  await probe.run(s.base + '/', { out: path.join(dir, 'home.json') });
  const txt = fs.readFileSync(path.join(dir, 'home.txt'), 'utf8');
  assert.ok(txt.split('\n').includes('To jest zdanie z treści strony.'));
  assert.ok(txt.includes('Drugi akapit & więcej.'));
  assert.equal(fs.readFileSync(path.join(dir, 'home.html'), 'utf8'), body);
  assert.ok(fs.existsSync(path.join(dir, 'home.json')));
});

test('probe sends only GET and HEAD', async (t) => {
  const s = await startServer((base) => ({
    '/': html(page('<p>x</p>', `<link rel="canonical" href="${base}/">`)),
    '/llms.txt': text(`# Site\n\n- [Home](${base}/)\n`),
  }));
  t.after(s.close);
  await probe.run(s.base + '/', {});
  assert.ok(s.log.length > 5);
  assert.ok(s.log.every((l) => l.method === 'GET' || l.method === 'HEAD'));
  assert.ok(s.log.some((l) => l.method === 'HEAD'));
});

test('command text states GET/HEAD and the business frame', () => {
  const cmd = fs.readFileSync(COMMAND, 'utf8');
  assert.ok(cmd.includes('GET/HEAD'));
  assert.ok(cmd.includes('Rama biznesowa'));
  assert.ok(cmd.includes('--page'));
  assert.equal(cmd.includes('GET-only'), false);
});

test('checklist has the trust section and renumbered protocols', () => {
  const cl = fs.readFileSync(path.join(SKILL, 'checklist.md'), 'utf8');
  assert.ok(cl.includes('## F. Trust (E-E-A-T)'));
  assert.ok(cl.includes('## I. Agent protocols'));
  assert.equal(cl.includes('## H. Agent protocols'), false);
});

test('checklist puts login, cart, account and search results in legal-or-generated', () => {
  const cl = fs.readFileSync(path.join(SKILL, 'checklist.md'), 'utf8');
  const legal = cl.split('\n').find((l) => l.startsWith('- `legal-or-generated`'));
  for (const w of ['login', 'cart', 'account', 'search results', 'feeds']) assert.ok(legal.includes(w), w);
  assert.equal(/search/.test(cl.split('\n').find((l) => l.startsWith('- `utility`'))), false);
});

test('report template ends with the closing block', () => {
  const cmd = fs.readFileSync(COMMAND, 'utf8');
  const step5 = cmd.slice(cmd.indexOf('### 5. Write the report'));
  const fence = step5.match(/```markdown\n([\s\S]*?)\n```/);
  assert.ok(fence, 'Step 5 template fence');
  const headings = fence[1].split('\n').filter((l) => l.startsWith('## '));
  assert.equal(headings.at(-1), '## Co rozstrzygnie otwarte punkty');
});
