#!/usr/bin/env node
// Bounded sitemap sample for /seo-geo-audit.
// Usage: node .claude/skills/seo-geo-audit/sitemap-sample.mjs <home.json> <out.json>
// Re-reads the sitemaps the probe found (home.json), collects their on-host <loc> list (M), picks
// N ≤ 25 URLs by an even stride and GETs each one without following redirects. Every HTTP attempt
// is debited from one budget (pages, requests, map requests, wall time); GET only, agreed host only,
// sequential. Writes <out.json> and sitemap-urls.txt (the full loc list) next to it.

import fs from "node:fs";
import path from "node:path";
import { pathToFileURL } from "node:url";
import {
  request,
  allowedHosts,
  analyzeHtml,
  decodeEntities,
  isAllowed,
  MAX_HOPS,
  HEAD_CHARS,
  LOC_RE,
} from "./fetch-site.mjs";

const SAMPLE_PAGES = 25;
const SAMPLE_REQUESTS = 40;
const SAMPLE_MAP_REQUESTS = 15;
const SAMPLE_TIME_MS = 60000;
const SAMPLE_REQUEST_MS = 10000;
const SAMPLE_CHILD_MAPS = 5;
const SAMPLE_MAP_BYTES = 10485760;
const SAMPLE_PAGE_BYTES = 262144;
const SAMPLE_LOCS = 50000;

const NOINDEX = /\b(noindex|none)\b/i;

function groups(records, field) {
  const by = new Map();
  for (const r of records) {
    const t = (r[field] ?? "").trim();
    if (!t) continue;
    if (!by.has(t)) by.set(t, []);
    by.get(t).push(r.url);
  }
  return [...by.entries()].filter(([, urls]) => urls.length >= 2).map(([text, urls]) => ({ text, urls, count: urls.length }));
}

function mapList(home, onHost) {
  const declared = home.robots?.sitemapsDeclared ?? [];
  if (declared.length) return declared;
  // Child maps of an index the probe already followed are not top-level maps.
  const children = new Set((home.sitemaps ?? []).filter((s) => s.isIndex).flatMap((s) => s.sampleUrls ?? []));
  return (home.sitemaps ?? []).filter((s) => s.valid === true && !children.has(s.url)).map((s) => s.url).filter(onHost);
}

export async function sample(home, { caps = {}, out = null } = {}) {
  const c = {
    pages: SAMPLE_PAGES,
    requests: SAMPLE_REQUESTS,
    mapRequests: SAMPLE_MAP_REQUESTS,
    timeMs: SAMPLE_TIME_MS,
    requestMs: SAMPLE_REQUEST_MS,
    childMaps: SAMPLE_CHILD_MAPS,
    mapBytes: SAMPLE_MAP_BYTES,
    pageBytes: SAMPLE_PAGE_BYTES,
    locs: SAMPLE_LOCS,
    ...caps,
  };
  // A --page run's home.json carries no host evidence (no `sitemaps` key).
  if (!home?.input || !("sitemaps" in home)) return { unknown: "home.json bez danych hosta" };
  const hosts = allowedHosts(home.input);
  const onHost = (u) => isAllowed(u, hosts);
  const started = Date.now();
  const deadline = started + c.timeMs;
  const budget = { requests: 0, mapRequests: 0 };
  let offHost = 0;
  let capHit = null;

  // One HTTP attempt = one debit; request() with follow: false never follows on its own.
  async function attempt(url, isMap) {
    if (!onHost(url)) {
      offHost++;
      return { offHost: url };
    }
    const left = deadline - Date.now();
    if (left <= 0) return { stop: "time" };
    if (budget.requests >= c.requests) return { stop: "requests" };
    if (isMap && budget.mapRequests >= c.mapRequests) return { stop: "mapRequests" };
    budget.requests++;
    if (isMap) budget.mapRequests++;
    return request(url, {
      hosts,
      follow: false,
      timeoutMs: Math.min(c.requestMs, left),
      maxBytes: isMap ? c.mapBytes : c.pageBytes,
    });
  }

  async function readMap(url) {
    let current = url;
    for (let hop = 0; hop <= MAX_HOPS; hop++) {
      const r = await attempt(current, true);
      if (r.stop || r.offHost) return r;
      const location = r.headers?.location;
      if (r.status >= 300 && r.status < 400 && location) {
        try {
          current = new URL(location, current).href;
        } catch {
          return { status: r.status, error: "invalid Location" };
        }
        continue;
      }
      return r;
    }
    return { status: 0, error: "too many hops" };
  }

  const maps = mapList(home, onHost);
  const queue = [...maps];
  const locs = [];
  const seen = new Set();
  const mapErrors = [];
  let mapsRead = 0;
  let mapsTotal = maps.length;
  let mLowerBound = false;
  let childBudget = c.childMaps;
  while (queue.length) {
    const m = queue.shift();
    const r = await readMap(m);
    if (r.stop) {
      mLowerBound = true;
      if (r.stop !== "mapRequests") capHit = r.stop;
      break;
    }
    // A map that could not be read leaves M incomplete.
    if (r.offHost) {
      mLowerBound = true;
      continue;
    }
    if (r.status !== 200) {
      mapErrors.push({ url: m, status: r.status, ...(r.error ? { error: r.error } : {}) });
      mLowerBound = true;
      continue;
    }
    mapsRead++;
    if (r.bodyTruncated) mLowerBound = true;
    const values = [...(r.text ?? "").matchAll(LOC_RE)].map((x) => decodeEntities(x[1]));
    if (/<sitemapindex\b/i.test(r.text ?? "")) {
      const children = values.filter(onHost);
      offHost += values.length - children.length;
      mapsTotal += children.length;
      const take = children.slice(0, Math.max(0, childBudget));
      childBudget -= take.length;
      if (take.length < children.length) mLowerBound = true;
      queue.push(...take);
      continue;
    }
    for (const v of values) {
      if (!onHost(v)) {
        offHost++;
        continue;
      }
      if (seen.has(v)) continue;
      if (locs.length >= c.locs) {
        mLowerBound = true;
        break;
      }
      seen.add(v);
      locs.push(v);
    }
  }
  if (queue.length) mLowerBound = true;

  let sitemapUrlsFile = null;
  if (out && locs.length) {
    sitemapUrlsFile = path.join(path.dirname(path.resolve(out)), "sitemap-urls.txt");
    fs.writeFileSync(sitemapUrlsFile, `${locs.join("\n")}\n`);
  }
  const counts = () => ({ mapsRead, mapsTotal, requests: budget.requests, mapRequests: budget.mapRequests, offHost, mapErrors });
  if (!locs.length) {
    const reason = !maps.length
      ? "brak mapy witryny w home.json"
      : mapsRead
        ? "mapa bez adresów na uzgodnionym hoście"
        : `mapa nieczytelna: ${mapErrors.map((e) => `${e.url} → ${e.status || e.error}`).join(", ") || capHit}`;
    return { unknown: reason, M: 0, N: 0, capHit, ...counts() };
  }

  const M = locs.length;
  const want = Math.min(c.pages, M);
  const picks = Array.from({ length: want }, (_, i) => locs[Math.floor((i * M) / want)]);
  const pages = [];
  for (let i = 0; i < picks.length; i++) {
    const url = picks[i];
    const r = await attempt(url, false);
    if (r.stop) {
      capHit = r.stop;
      break;
    }
    if (!r.status) pages.push({ url, unread: true, reason: r.error ?? "error" });
    else {
      const rec = { url, status: r.status };
      if (r.status >= 300 && r.status < 400) {
        const loc = r.headers?.location;
        try {
          rec.location = loc ? new URL(loc, url).href : null;
        } catch {
          rec.location = null;
          rec.locationInvalid = loc;
        }
      } else if (r.status === 200 && /html/i.test(r.headers?.["content-type"] ?? "")) {
        const html = r.text;
        const info = analyzeHtml(html, r.finalUrl ?? url, hosts);
        const headComplete = /<\/head>/i.test(html.slice(0, HEAD_CHARS));
        const headerNoindex = NOINDEX.test(r.headers?.["x-robots-tag"] ?? "");
        rec.title = info.title;
        rec.description = info.metaDescription;
        rec.headComplete = headComplete;
        // A head cut before </head> may hide a later robots meta or canonical: unknown, not absent.
        rec.noindex = headerNoindex ? true : headComplete ? NOINDEX.test(info.metaRobots ?? "") : null;
        rec.canonical = headComplete ? info.canonical : null;
      }
      pages.push(rec);
    }
    if (Date.now() >= deadline && i < picks.length - 1) {
      capHit = "time";
      break;
    }
  }
  if (!capHit && want < M && pages.length === want) capHit = "pages";

  const got = pages.filter((p) => !p.unread);
  const html200 = got.filter((p) => p.status === 200 && "headComplete" in p);
  const elsewhere = (p) => {
    if (!p.canonical) return false;
    try {
      // The raw <loc> is compared in its URL form: "https://example.com" is "https://example.com/".
      const self = new URL(p.url).href;
      return new URL(p.canonical, self).href !== self;
    } catch {
      return false;
    }
  };
  const canonicalElsewhere = html200.filter(elsewhere);
  // A page canonicalised to another URL is not indexed itself: no duplicate of its canonical.
  const indexable = html200.filter((p) => p.headComplete && p.noindex === false && !elsewhere(p));
  return {
    N: pages.length,
    M,
    mLowerBound,
    capHit,
    ...counts(),
    elapsedMs: Date.now() - started,
    sitemapUrlsFile,
    aggregates: {
      redirecting: got.filter((p) => p.status >= 300 && p.status < 400).length,
      failing: got.filter((p) => p.status >= 400).length,
      unread: pages.length - got.length,
      noindex: html200.filter((p) => p.noindex === true).length,
      headIncomplete: html200.filter((p) => p.headComplete === false).length,
      canonicalElsewhere: canonicalElsewhere.length,
      duplicateTitles: groups(indexable, "title"),
      duplicateDescriptions: groups(indexable, "description"),
    },
    pages,
  };
}

async function main() {
  const [homeFile, out] = process.argv.slice(2);
  if (!homeFile || !out) {
    console.error("usage: sitemap-sample.mjs <home.json> <out.json>");
    process.exit(2);
  }
  const home = JSON.parse(fs.readFileSync(homeFile, "utf8"));
  const result = await sample(home, { out });
  fs.writeFileSync(out, JSON.stringify(result, null, 2));
  console.log(`wrote ${out}`);
}

if (process.argv[1] && import.meta.url === pathToFileURL(fs.realpathSync(process.argv[1])).href) {
  main().catch((e) => {
    console.error(e);
    process.exit(1);
  });
}
