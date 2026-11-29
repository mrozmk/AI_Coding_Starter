// Offline tests of the /seo-geo-audit owner-file importer (owner-data.mjs) on hand-written fixtures.
// Every expected number is counted by hand from the fixture files, never pasted from a run.
import { test, after } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

import * as od from '../../skills/seo-geo-audit/owner-data.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(HERE, '../../..');
const HELPER = path.join(ROOT, '.claude/skills/seo-geo-audit/owner-data.mjs');
const FIX = path.join(HERE, 'fixtures/seo-geo-audit');
const fx = (name) => path.join(FIX, name);

// The importer must never reach the network: every fetch throws and is counted.
let fetchCalls = 0;
const realFetch = globalThis.fetch;
globalThis.fetch = async (url) => {
  fetchCalls += 1;
  throw new Error('test: owner-data must not fetch ' + String(url));
};
after(() => {
  globalThis.fetch = realFetch;
});

const HOST = 'https://www.example.test/';
const W = (p) => `https://www.example.test${p}`;

function tmpFile(name, content) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'owner-data-'));
  const p = path.join(dir, name);
  fs.writeFileSync(p, content);
  return p;
}

test('parseCsv reads quoted fields, embedded newlines, BOM and semicolons', () => {
  const rows = od.parseCsv('﻿a;"b;c";"say ""hi"""\r\n1;"two\nlines";3\n', ';');
  assert.deepEqual(rows, [
    ['a', 'b;c', 'say "hi"'],
    ['1', 'two\nlines', '3'],
  ]);
  assert.deepEqual(od.parseCsv('x,y\n,\n', ','), [['x', 'y'], ['', '']]);
});

test('header aliases map neutral and Screaming Frog columns, skipping a title line', () => {
  const sf = od.readPages(fx('pages-sf.csv'), { host: HOST });
  const comma = od.readPages(fx('pages-title-comma.csv'), { host: HOST });
  const neutral = od.readPages(fx('pages-neutral.csv'), { host: HOST });
  for (const r of [sf, comma, neutral]) assert.equal(r.input.refused, undefined);
  const pick = (rec) => ({ url: rec.url, status: rec.status, title: rec.title, canonical: rec.canonical });
  const byUrl = (r) => new Map(r.records.map((rec) => [rec.url, pick(rec)]));
  const a = byUrl(sf);
  const b = byUrl(comma);
  const c = byUrl(neutral);
  assert.equal(b.size, 4);
  for (const url of b.keys()) {
    assert.deepEqual(a.get(url), b.get(url), url);
    assert.deepEqual(c.get(url), b.get(url), url);
  }
  assert.equal(a.get(W('/oferta/')).title, 'Oferta, cennik — Example');
  assert.equal(a.get(W('/stara-oferta/')).status, 301);
  const pdf = sf.records.find((rec) => rec.url === W('/cennik.pdf'));
  assert.equal(pdf.status, 200);
  assert.equal(pdf.title, 'Cennik\n2026');
});

test('only hyperlink rows of a link export form the graph', () => {
  const links = od.readLinks(fx('links-sf.csv'), { host: HOST });
  assert.equal(links.links.length, 14);
  assert.equal(links.input.skipped.nonHyperlink, 2);
  const pages = od.readPages(fx('pages-neutral.csv'), { host: HOST });
  const list = od.readUrlList(fx('url-list.txt'), { host: HOST });
  const rows = od.derive({ pages, links, urlList: list }, { host: HOST, start: HOST, strategic: [] });
  assert.deepEqual(rows.orphans.orphans, [W('/blog/post-3/')]);
  assert.deepEqual(rows.clickDepth.distribution, { 0: 1, 1: 5, 2: 3, 3: 1 });
  assert.equal(rows.clickDepth.unreachable.includes(W('/blog/post-3/')), true);
});

test('unrecognised headers are refused with the expected columns', () => {
  const r = od.readTable('foo,bar\n1,2\n', ['url']);
  assert.equal(r.refused, true);
  assert.deepEqual(r.found, ['foo', 'bar']);
  assert.ok(r.expected.includes('url'));
  const p = tmpFile('weird.csv', 'foo,bar\n1,2\n');
  const pages = od.readPages(p, { host: HOST });
  assert.equal(pages.input.refused, true);
  assert.deepEqual(pages.input.found, ['foo', 'bar']);
});

test('normalizeUrl drops tracking parameters and keeps meaningful ones', () => {
  assert.equal(
    od.normalizeUrl('https://www.example.test/x?utm_source=a&utm_medium=b&gclid=1&fbclid=2&msclkid=3&mc_cid=4&mc_eid=5'),
    'https://www.example.test/x',
  );
  assert.equal(od.normalizeUrl('https://www.example.test/x?utm_source=a&id=7'), 'https://www.example.test/x?id=7');
  assert.notEqual(od.normalizeUrl(W('/sklep/?page=2')), od.normalizeUrl(W('/sklep/?page=3')));
  assert.equal(od.normalizeUrl(W('/q?b=1&a=2')), W('/q?b=1&a=2'));
  assert.notEqual(od.normalizeUrl(W('/a')), od.normalizeUrl(W('/a/')));
  assert.equal(od.normalizeUrl('HTTPS://WWW.Example.TEST:443/Path#frag'), 'https://www.example.test/Path');
  assert.equal(od.normalizeUrl('http://www.example.test:80/'), 'http://www.example.test/');
  assert.equal(od.normalizeUrl('../kontakt/', W('/blog/')), W('/kontakt/'));
  assert.equal(od.normalizeUrl('http://['), null);
});

test('pages file gives indexable share and duplicate titles with scope and date', () => {
  const neutral = od.readPages(fx('pages-neutral.csv'), { host: HOST });
  assert.equal(neutral.input.kind, 'strony');
  assert.equal(neutral.input.file, 'pages-neutral.csv');
  assert.equal(neutral.input.dateSource, 'mtime');
  assert.ok(neutral.input.date);
  assert.equal(neutral.input.rowsRead, 17);
  assert.equal(neutral.input.rowsKept, 15);
  assert.equal(neutral.input.duplicatesFolded, 1);
  assert.equal(neutral.input.offHost, 1);
  assert.ok(neutral.input.scope.includes('www.example.test: 15 adresów'), neutral.input.scope);
  assert.ok(neutral.input.scope.includes('bez kolumny typu treści'), neutral.input.scope);
  const rn = od.derive({ pages: neutral }, { host: HOST, start: HOST, strategic: [] });
  assert.equal(rn.indexableShare.indexable, 12);
  assert.equal(rn.indexableShare.total, 13);
  assert.equal(rn.indexableShare.verdict, 'pass');
  assert.deepEqual(rn.indexableShare.source, ['strony']);
  assert.equal(rn.duplicateTitles.groups.length, 1);
  assert.equal(rn.duplicateTitles.groups[0].text, 'Blog — Example');
  assert.deepEqual(rn.duplicateTitles.groups[0].urls, [W('/blog/post-1/'), W('/blog/post-2/')]);
  assert.equal(rn.duplicateDescriptions.groups.length, 0);

  const sf = od.readPages(fx('pages-sf.csv'), { host: HOST });
  assert.equal(sf.input.rowsRead, 18);
  assert.equal(sf.input.rowsKept, 16);
  assert.ok(sf.input.scope.includes('www.example.test: 16 adresów'), sf.input.scope);
  assert.ok(sf.input.scope.includes(`start ${HOST}`), sf.input.scope);
  assert.equal(sf.input.scope.includes('bez kolumny typu treści'), false);
  const rs = od.derive({ pages: sf }, { host: HOST, start: HOST, strategic: [] });
  assert.equal(rs.indexableShare.indexable, 12);
  assert.equal(rs.indexableShare.total, 13);
});

test('links to redirects and errors are listed source to target', () => {
  const links = od.readLinks(fx('links-neutral.csv'), { host: HOST });
  assert.ok(links.links.some((l) => l.source === W('/blog/') && l.target === W('/kontakt/')));
  assert.equal(links.input.offHost, 1);
  const rows = od.derive({ links }, { host: HOST, start: HOST, strategic: [] });
  const le = rows.linksToErrors;
  assert.equal(le.verdict, 'fail');
  assert.deepEqual(le.source, ['linki']);
  assert.deepEqual(
    le.targets.map((t) => ({ target: t.target, status: t.status, sources: t.sources })),
    [
      { target: W('/usunieta/'), status: 404, sources: [W('/blog/post-2/')] },
      { target: W('/stara-oferta/'), status: 301, sources: [W('/'), W('/blog/post-1/')] },
    ],
  );
  assert.equal(le.totalTargets, 2);
  assert.equal(le.totalLinks, 3);
});

test('links without target status and no pages file leave the row unknown', () => {
  const links = od.readLinks(fx('links-nostatus.csv'), { host: HOST });
  const alone = od.derive({ links }, { host: HOST, start: HOST, strategic: [] });
  assert.equal(alone.linksToErrors.verdict, 'unknown');
  assert.deepEqual(alone.linksToErrors.missing, ['pages']);
  const pages = od.readPages(fx('pages-neutral.csv'), { host: HOST });
  const joined = od.derive({ links, pages }, { host: HOST, start: HOST, strategic: [] });
  assert.deepEqual(
    joined.linksToErrors.targets.map((t) => [t.target, t.status, t.sources]),
    [
      [W('/usunieta/'), 404, [W('/oferta/')]],
      [W('/stara-oferta/'), 301, [W('/')]],
    ],
  );
  assert.deepEqual(joined.linksToErrors.source, ['linki', 'strony']);
});

test('link targets without a known status are never a clean pass', () => {
  const none = od.readLinks(tmpFile('empty-status.csv', `source,target,status\n${W('/')},${W('/x/')},\n`), { host: HOST });
  const r1 = od.derive({ links: none }, { host: HOST, start: HOST, strategic: [] });
  assert.equal(r1.linksToErrors.verdict, 'unknown');
  assert.equal(r1.linksToErrors.unresolvedTargets, 1);
  const part = od.readLinks(
    tmpFile('part-status.csv', `source,target,status\n${W('/')},${W('/ok/')},200\n${W('/')},${W('/x/')},\n`),
    { host: HOST },
  );
  const r2 = od.derive({ links: part }, { host: HOST, start: HOST, strategic: [] });
  assert.equal(r2.linksToErrors.verdict, 'info');
  assert.equal(r2.linksToErrors.unresolvedTargets, 1);
  const full = od.readLinks(tmpFile('full-status.csv', `source,target,status\n${W('/')},${W('/ok/')},200\n`), { host: HOST });
  assert.equal(od.derive({ links: full }, { host: HOST, start: HOST, strategic: [] }).linksToErrors.verdict, 'pass');
});

test('orphans need a link file, an independent list and indexability evidence', () => {
  const links = od.readLinks(fx('links-neutral.csv'), { host: HOST });
  const pages = od.readPages(fx('pages-neutral.csv'), { host: HOST });
  const list = od.readUrlList(fx('url-list.txt'), { host: HOST });
  const rows = od.derive({ links, pages, urlList: list }, { host: HOST, start: HOST, strategic: [] });
  assert.deepEqual(rows.orphans.orphans, [W('/blog/post-3/')]);
  assert.deepEqual(rows.orphans.noEvidence, [W('/nowa-strona/')]);
  assert.equal(rows.orphans.total, 1);
  const noList = od.derive({ links, pages }, { host: HOST, start: HOST, strategic: [] });
  assert.equal(noList.orphans.verdict, 'unknown');
  assert.deepEqual(noList.orphans.missing, ['independent-list']);
  assert.equal('orphans' in noList.orphans, false);
});

test('no link file leaves every graph row unknown', () => {
  const pages = od.readPages(fx('pages-sf.csv'), { host: HOST });
  const rows = od.derive({ pages }, { host: HOST, start: HOST, strategic: [W('/oferta/')] });
  for (const name of ['orphans', 'clickDepth', 'inbound', 'linksToErrors']) {
    assert.equal(rows[name].verdict, 'unknown', name);
    assert.deepEqual(rows[name].missing, ['links'], name);
  }
  const noHyper = od.readLinks(
    tmpFile('canon.csv', `type,source,target\nCanonical,${W('/')},${W('/oferta/')}\n`),
    { host: HOST },
  );
  const r1 = od.derive({ links: noHyper, pages }, { host: HOST, start: HOST, strategic: [W('/oferta/')] });
  for (const name of ['orphans', 'clickDepth', 'inbound', 'linksToErrors']) {
    assert.equal(r1[name].verdict, 'unknown', name);
    assert.equal(r1[name].reason, 'brak hiperłączy', name);
  }
  const noStart = od.readLinks(tmpFile('nostart.csv', `source,target\n${W('/oferta/')},${W('/kontakt/')}\n`), { host: HOST });
  const r2 = od.derive({ links: noStart, pages }, { host: HOST, start: HOST, strategic: [W('/oferta/')] });
  for (const name of ['orphans', 'clickDepth', 'inbound']) {
    assert.equal(r2[name].verdict, 'unknown', name);
    assert.equal(r2[name].reason, 'eksport nie obejmuje strony startowej', name);
  }
  assert.notEqual(r2.linksToErrors.reason, 'eksport nie obejmuje strony startowej');
});

test('indexability needs positive evidence', () => {
  const bare = od.readPages(tmpFile('bare.csv', `url,status\n${W('/')},200\n${W('/x/')},200\n`), { host: HOST });
  const links = od.readLinks(tmpFile('l.csv', `source,target\n${W('/')},${W('/y/')}\n`), { host: HOST });
  const list = od.readUrlList(tmpFile('list.txt', `${W('/x/')}\n`), { host: HOST });
  const rows = od.derive({ pages: bare, links, urlList: list }, { host: HOST, start: HOST, strategic: [] });
  assert.equal(rows.indexableShare.verdict, 'unknown');
  assert.equal(rows.indexableShare.reason, 'brak kolumn indeksowalności');
  assert.deepEqual(rows.orphans.orphans, []);
  assert.deepEqual(rows.orphans.noEvidence, [W('/x/')]);
  assert.equal(rows.duplicateTitles.verdict, 'unknown');
  assert.equal(rows.duplicateTitles.reason, 'brak kolumn indeksowalności');
  assert.equal('medianDepth' in rows.clickDepth, false);
  assert.equal('median' in rows.inbound, false);
  const robots = od.readPages(tmpFile('mr.csv', `url,status,meta_robots,canonical\n${W('/')},200,,${W('/')}\n`), { host: HOST });
  const r2 = od.derive({ pages: robots }, { host: HOST, start: HOST, strategic: [] });
  assert.equal(r2.indexableShare.indexable, 1);
  assert.equal(r2.indexableShare.total, 1);
});

test('a Search Console not-indexed example is no orphan candidate without evidence', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'owner-gsc-'));
  fs.mkdirSync(path.join(dir, 'gone'));
  fs.writeFileSync(path.join(dir, 'gone', 'Metadata.csv'), 'Property,Value\nIssue,Not found (404)\n');
  fs.writeFileSync(path.join(dir, 'gone', 'Table.csv'), `URL,Last crawled\n${W('/gone/')},2026-11-12\n`);
  const gsc = od.readGsc([dir], { host: HOST });
  const links = od.readLinks(tmpFile('l.csv', `source,target\n${W('/')},${W('/y/')}\n`), { host: HOST });
  const list = od.readUrlList(tmpFile('list.txt', `${W('/x/')}\n`), { host: HOST });
  const rows = od.derive({ links, gsc, urlList: list }, { host: HOST, start: HOST, strategic: [] });
  assert.deepEqual(rows.orphans.orphans, []);
  assert.deepEqual(rows.orphans.noEvidence, [W('/x/')]);
  assert.deepEqual(rows.orphans.source, ['gsc', 'linki', 'lista-url']);
});

test('click depth comes from a BFS over the link file from the start URL', () => {
  const links = od.readLinks(fx('links-neutral.csv'), { host: HOST });
  const pages = od.readPages(fx('pages-neutral.csv'), { host: HOST });
  const strategic = [W('/oferta/'), W('/uslugi/audyt/')];
  const rows = od.derive({ links, pages }, { host: HOST, start: W('/'), strategic });
  const cd = rows.clickDepth;
  assert.deepEqual(cd.distribution, { 0: 1, 1: 5, 2: 3, 3: 1 });
  assert.equal(cd.medianDepth, 1);
  assert.deepEqual(cd.strategic, [
    { url: W('/oferta/'), depth: 1, verdict: 'pass' },
    { url: W('/uslugi/audyt/'), depth: 2, verdict: 'warn' },
  ]);
  assert.equal(cd.verdict, 'warn');
  const apex = od.derive({ links, pages }, { host: 'https://example.test/', start: 'https://example.test/', strategic });
  assert.equal(apex.clickDepth.verdict, 'unknown');
  assert.equal(apex.clickDepth.reason, 'eksport nie obejmuje strony startowej');
  const probeFinal = od.derive({ links, pages }, { host: 'https://example.test/', start: W('/'), strategic });
  assert.deepEqual(probeFinal.clickDepth.distribution, { 0: 1, 1: 5, 2: 3, 3: 1 });
});

test('inbound links compare a strategic page with the median only with a pages file', () => {
  const links = od.readLinks(fx('links-neutral.csv'), { host: HOST });
  const pages = od.readPages(fx('pages-neutral.csv'), { host: HOST });
  const strategic = [W('/oferta/'), W('/uslugi/audyt/')];
  const withPages = od.derive({ links, pages }, { host: HOST, start: HOST, strategic });
  assert.equal(withPages.inbound.median, 0.5);
  assert.deepEqual(withPages.inbound.strategic, [
    { url: W('/oferta/'), inbound: 4, verdict: 'pass' },
    { url: W('/uslugi/audyt/'), inbound: 1, verdict: 'pass' },
  ]);
  assert.deepEqual(withPages.inbound.source, ['linki', 'strony']);
  const linksOnly = od.derive({ links }, { host: HOST, start: HOST, strategic: [...strategic, W('/cennik/')] });
  assert.equal('median' in linksOnly.inbound, false);
  assert.deepEqual(linksOnly.inbound.strategic.map((s) => [s.inbound, s.verdict]), [
    [4, 'info'],
    [1, 'info'],
    [0, 'fail'],
  ]);
  assert.ok(linksOnly.inbound.strategic.every((s) => s.verdict !== 'warn'));
});

test('a strategic URL absent from the Search Console export proves nothing', () => {
  const gsc = od.readGsc([fx('gsc')], { host: HOST });
  const rows = od.derive({ gsc }, { host: HOST, start: HOST, strategic: [W('/cennik/')] });
  assert.deepEqual(rows.gscStrategic.pages, [
    { url: W('/cennik/'), state: 'absent', provesNothing: true },
  ]);
  assert.deepEqual(rows.gscStrategic.source, ['gsc']);
});

test('Search Console reasons mark expected alternates', () => {
  const gsc = od.readGsc([fx('gsc')], { host: HOST });
  assert.equal(gsc.input.date, '2026-11-20');
  assert.equal(gsc.input.dateSource, 'export');
  const ex = new Map(gsc.examples.map((e) => [e.url, e]));
  assert.equal(ex.get(W('/oferta/?color=red')).expectedAlternate, true);
  assert.equal(ex.get(W('/oferta/?color=red')).state, 'not-indexed');
  assert.equal(ex.get(W('/uslugi/audyt/')).state, 'not-indexed');
  assert.equal(ex.get(W('/uslugi/audyt/')).reason, 'Crawled - currently not indexed');
  assert.equal(ex.get(W('/uslugi/audyt/')).expectedAlternate, false);
  assert.equal(ex.get(W('/oferta/')).state, 'indexed');
  assert.equal(ex.get(W('/kontakt/')).state, 'indexed');
  assert.equal(ex.get(W('/kontakt/')).reason, 'Page indexed without content');
  assert.equal(ex.get(W('/blog/')).state, 'unknown');
  assert.equal(ex.get(W('/blog/')).reason, 'Something Google adds later');
  assert.equal(gsc.examples.length, 5);
  const agg = new Map(gsc.aggregates.map((a) => [a.reason, a.pages]));
  assert.equal(agg.get('Alternate page with proper canonical tag'), 0);
  assert.equal(agg.get('Crawled - currently not indexed'), 5);
  assert.equal(agg.get('Page with redirect'), 3);
  const rows = od.derive({ gsc }, { host: HOST, start: HOST, strategic: [W('/oferta/'), W('/uslugi/audyt/')] });
  assert.equal(rows.gscStrategic.pages[0].state, 'indexed');
  assert.equal(rows.gscStrategic.pages[1].state, 'not-indexed');
  assert.equal(rows.gscStrategic.pages[1].reason, 'Crawled - currently not indexed');
  assert.equal(rows.gscStrategic.pages[1].expectedAlternate, false);
  assert.equal(rows.gscStrategic.pages[1].file, 'not-indexed-crawled/Table.csv');

  const pl = od.readGsc([fx('gsc-pl')], { host: HOST });
  assert.equal(pl.input.refused, undefined);
  const exPl = new Map(pl.examples.map((e) => [e.url, e]));
  assert.equal(exPl.get(W('/oferta/?color=red')).expectedAlternate, true);
  assert.equal(exPl.get(W('/stara-oferta/')).reason, 'Strona zawierająca przekierowanie');
  assert.equal(exPl.get(W('/stara-oferta/')).expectedAlternate, true);
  assert.equal(exPl.get(W('/stara-oferta/')).state, 'not-indexed');
  assert.equal(pl.input.dateSource, 'mtime');

  const zip = od.readGsc([tmpFile('export.zip', 'PK')], { host: HOST });
  assert.equal(zip.input.refused, true);
  assert.ok(zip.input.error.includes('rozpakuj eksport'));
});

test('PageSpeed API v5 result keeps lab, URL field and origin field apart', () => {
  const r = od.readPsi([fx('psi-v5.json')], { host: HOST }).results[0];
  assert.equal(r.url, W('/oferta/'));
  assert.equal(r.formFactor, 'mobile');
  assert.equal(r.lab.score, 0.62);
  assert.equal(r.lab.metrics['largest-contentful-paint'].value, 4100);
  assert.equal(r.lab.metrics['largest-contentful-paint'].display, '4.1 s');
  assert.equal(Object.keys(r.lab.metrics).length, 5);
  assert.equal(r.fieldUrl.metrics.LARGEST_CONTENTFUL_PAINT_MS.category, 'SLOW');
  assert.equal(r.fieldUrl.metrics.LARGEST_CONTENTFUL_PAINT_MS.percentile, 4200);
  assert.equal(r.fieldOrigin.id, 'https://www.example.test');
  assert.equal(r.fieldOrigin.originFallback, false);
  assert.equal(r.fieldOrigin.metrics.LARGEST_CONTENTFUL_PAINT_MS.percentile, 2900);
  assert.equal('metrics' in r.lab && 'LARGEST_CONTENTFUL_PAINT_MS' in r.lab.metrics, false);

  const fb = od.readPsi([fx('psi-v5-origin-fallback.json')], { host: HOST });
  const f = fb.results[0];
  assert.equal(f.fieldUrl, null);
  assert.equal(f.fieldOrigin.originFallback, true);
  assert.equal(f.fieldOrigin.metrics.LARGEST_CONTENTFUL_PAINT_MS.percentile, 2900);
  assert.equal(fb.inputs[0].date, '2026-11-22T09:00:00.000Z');
  assert.equal(fb.inputs[0].dateSource, 'export');
  assert.equal(fb.inputs[0].scope, `${W('/kontakt/')} · mobile`);
});

test('Lighthouse 13 insights and older opportunities both list savings and resources', () => {
  const v13 = od.readPsi([fx('psi-v5.json')], { host: HOST }).results[0];
  assert.deepEqual(
    v13.opportunities.map((o) => ({ id: o.id, savings: o.savings, resources: o.resources })),
    [
      {
        id: 'image-delivery-insight',
        savings: { LCP: 1200 },
        resources: [W('/img/hero.jpg'), W('/img/team.png')],
      },
      { id: 'cache-insight', savings: { bytes: 34000 }, resources: [W('/js/app.js')] },
    ],
  );
  const v12 = od.readPsi([fx('lighthouse-12.json')], { host: HOST }).results[0];
  assert.equal(v12.fieldUrl, null);
  assert.equal(v12.fieldOrigin, null);
  assert.equal(v12.opportunities.length, 1);
  const o = v12.opportunities[0];
  assert.equal(o.id, 'render-blocking-resources');
  assert.deepEqual(o.savings, { ms: 450, bytes: 12000 });
  assert.deepEqual(o.resources, ['a.css', 'b.css', 'c.css', 'd.js', 'e.js'].map((f) => W(`/${f.endsWith('.css') ? 'css' : 'js'}/${f}`)));
  assert.equal(o.resourcesTotal, 6);
  const err = od.readPsi([fx('lighthouse-error.json')], { host: HOST }).results[0];
  assert.deepEqual(err, { url: W('/uslugi/audyt/'), error: 'NO_FCP' });
});

test('a passed Lighthouse 12 opportunity with savings is not listed', () => {
  const lhr = {
    requestedUrl: W('/'),
    audits: {
      'uses-text-compression': {
        id: 'uses-text-compression',
        score: 1,
        details: { type: 'opportunity', overallSavingsMs: 0, overallSavingsBytes: 4000, items: [{ url: W('/a.js') }] },
      },
    },
  };
  const r = od.readPsi([tmpFile('lh12-passed.json', JSON.stringify(lhr))], { host: HOST }).results[0];
  assert.deepEqual(r.opportunities, []);
  const rows = od.derive({ psi: { results: [r] } }, { host: HOST, start: HOST, strategic: [] });
  assert.equal(rows.pagespeed.verdict, 'pass');
});

test('importer makes no network request', () => {
  const before = fetchCalls;
  const summary = od.run({
    host: HOST,
    start: HOST,
    strategic: [W('/oferta/')],
    pages: fx('pages-sf.csv'),
    links: fx('links-sf.csv'),
    gsc: [fx('gsc')],
    psi: [fx('psi-v5.json'), fx('lighthouse-12.json')],
    urlList: fx('url-list.txt'),
  });
  assert.equal(summary.version, 1);
  assert.equal(summary.inputs.length, 6);
  assert.equal(fetchCalls, before);
  const src = fs.readFileSync(HELPER, 'utf8');
  assert.equal(/\bfetch\(|node:https?|node:net/.test(src), false);
});

test('out inside the repository is refused and nothing is created', (t) => {
  const run = (out, opts = {}) =>
    spawnSync(process.execPath, [HELPER, '--out', out, '--host', HOST, '--pages', fx('pages-neutral.csv')], {
      encoding: 'utf8',
      cwd: opts.cwd ?? ROOT,
    });
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'owner-out-'));
  const trap = fs.mkdtempSync(path.join(ROOT, '..owner-'));
  t.after(() => fs.rmSync(trap, { recursive: true, force: true }));

  const inside = path.join(ROOT, '.claude', 'owner-data-out-test.json');
  let r = run(inside);
  assert.equal(r.status, 2, r.stderr);
  assert.equal(fs.existsSync(inside), false);

  const dotdot = path.join(trap, 'out.json');
  r = run(dotdot);
  assert.equal(r.status, 2, r.stderr);
  assert.equal(fs.existsSync(dotdot), false);

  const link = path.join(tmp, 'into-repo');
  fs.symlinkSync(ROOT, link);
  const viaLink = path.join(link, 'owner-new-dir', 'out.json');
  r = run(viaLink);
  assert.equal(r.status, 2, r.stderr);
  assert.equal(fs.existsSync(path.join(ROOT, 'owner-new-dir')), false);

  const leaf = path.join(tmp, 'leaf.json');
  const leafTarget = path.join(tmp, 'leaf-target.json');
  fs.symlinkSync(leafTarget, leaf);
  r = run(leaf);
  assert.equal(r.status, 2, r.stderr);
  assert.equal(fs.existsSync(leafTarget), false);

  r = run(inside, { cwd: os.tmpdir() });
  assert.equal(r.status, 2, r.stderr);
  assert.equal(fs.existsSync(inside), false);

  const ok = path.join(tmp, 'owner-data.json');
  r = run(ok);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(JSON.parse(fs.readFileSync(ok, 'utf8')).version, 1);
  assert.equal(r.stdout.trim(), `wrote ${ok}`);
});

test('out inside the repository in another letter case is refused on a case-insensitive volume', (t) => {
  const swapped = ROOT.replace(/[a-z]/gi, (c) => (c === c.toLowerCase() ? c.toUpperCase() : c.toLowerCase()));
  if (!fs.existsSync(swapped)) {
    t.skip('case-sensitive volume');
    return;
  }
  assert.throws(() => od.assertOutsideRepo(path.join(swapped, 'owner-case-out.json')), /inside the repository/);
});

test('inputs record full paths, fingerprints and the kinds each row used', () => {
  const s = od.run({
    host: HOST,
    start: HOST,
    pages: fx('pages-neutral.csv'),
    links: fx('links-neutral.csv'),
    urlList: fx('url-list.txt'),
  });
  for (const input of s.inputs) {
    assert.ok(path.isAbsolute(input.path), input.path);
    assert.match(input.fingerprint, /^\d+:\d+$/);
  }
  assert.deepEqual(s.inputs.map((i) => i.kind).sort(), ['linki', 'lista-url', 'strony']);
  assert.deepEqual(s.rows.orphans.source, ['linki', 'lista-url', 'strony']);

  const sm = tmpFile('sitemap-urls.txt', `${W('/sklep/?page=2')}\n`);
  const s2 = od.run({ host: HOST, start: HOST, pages: fx('pages-neutral.csv'), links: fx('links-neutral.csv'), sitemapUrls: sm });
  const mapa = s2.inputs.find((i) => i.kind === 'mapa');
  assert.equal(mapa.path, path.resolve(sm));
  assert.match(mapa.fingerprint, /^\d+:\d+$/);
  assert.deepEqual(s2.rows.orphans.orphans, [W('/sklep/?page=2')]);
  assert.ok(s2.rows.orphans.source.includes('mapa'));
});

test('each input works alone and an unreadable file is recorded', () => {
  const strategic = [W('/oferta/')];
  const onlyPsi = od.run({ host: HOST, psi: [fx('psi-v5.json')] });
  assert.notEqual(onlyPsi.rows.pagespeed.verdict, 'unknown');
  assert.deepEqual(onlyPsi.rows.pagespeed.source, ['psi']);
  assert.deepEqual(onlyPsi.rows.indexableShare.missing, ['pages']);
  assert.deepEqual(onlyPsi.rows.gscStrategic.missing, ['gsc']);
  assert.deepEqual(onlyPsi.rows.linksToErrors.missing, ['links']);

  const onlyGsc = od.run({ host: HOST, strategic, gsc: [fx('gsc')] });
  assert.equal(onlyGsc.rows.gscStrategic.pages[0].state, 'indexed');
  assert.deepEqual(onlyGsc.rows.pagespeed.missing, ['psi']);
  assert.deepEqual(onlyGsc.rows.duplicateTitles.missing, ['pages']);

  const onlyLinks = od.run({ host: HOST, links: fx('links-neutral.csv') });
  assert.equal(onlyLinks.rows.linksToErrors.verdict, 'fail');
  assert.deepEqual(onlyLinks.rows.indexableShare.missing, ['pages']);

  const onlyPages = od.run({ host: HOST, pages: fx('pages-neutral.csv') });
  assert.equal(onlyPages.rows.indexableShare.verdict, 'pass');
  assert.deepEqual(onlyPages.rows.linksToErrors.missing, ['links']);
  assert.deepEqual(onlyPages.rows.pagespeed.missing, ['psi']);

  const missing = od.run({ host: HOST, pages: path.join(FIX, 'no-such-file.csv'), links: fx('links-neutral.csv') });
  const pagesInput = missing.inputs.find((i) => i.kind === 'strony');
  assert.equal(pagesInput.unread, true);
  assert.ok(pagesInput.error);
  assert.equal(missing.rows.linksToErrors.verdict, 'fail');
  assert.deepEqual(missing.rows.indexableShare.missing, ['pages']);
});

test('rows of another host are counted and left out', () => {
  const s = od.run({ host: HOST, pages: fx('pages-neutral.csv'), links: fx('links-neutral.csv') });
  assert.equal(s.inputs.find((i) => i.kind === 'strony').offHost, 1);
  assert.equal(s.inputs.find((i) => i.kind === 'linki').offHost, 1);
  assert.equal(JSON.stringify(s.rows).includes('other.example.test'), false);
});
