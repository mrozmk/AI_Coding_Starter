#!/usr/bin/env node
// Local importer of the site owner's files for /seo-geo-audit: a crawler's page and link exports,
// the Search Console Page indexing export (unzipped), PageSpeed / Lighthouse results, URL lists.
// Usage: node owner-data.mjs --out <json> --host <url> [--start <url>] [--strategic <u,u>]
//   [--indexable <u,u>] [--pages <f>] [--links <f>] [--gsc <path>]... [--psi <f>]...
//   [--url-list <f>] [--sitemap-urls <f>]
// Reads only the local files named on its command line and has no network code: the owner's files
// never leave the machine. Writes one summary JSON to --out, which must lie outside the repository.

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { spawnSync } from "node:child_process";

const LIST_SOURCES = 10;
const LIST_TARGETS = 50;
const LIST_URLS = 50;
const LIST_GROUPS = 20;
const PSI_RESOURCES = 5;
const DELIMITERS = [",", ";", "\t"];
const TRACKING = /^(utm_.*|gclid|fbclid|msclkid|mc_cid|mc_eid)$/i;
const LAB_AUDITS = [
  "first-contentful-paint",
  "largest-contentful-paint",
  "total-blocking-time",
  "cumulative-layout-shift",
  "speed-index",
];

// Neutral column name → accepted headers (case-insensitive, trimmed).
const NEUTRAL = {
  url: ["url"],
  status: ["status"],
  indexable: ["indexable"],
  canonical: ["canonical"],
  title: ["title"],
  description: ["description", "meta description"],
  metaRobots: ["meta_robots", "meta robots"],
  contentType: ["content type", "content_type"],
  depth: ["depth"],
  source: ["source", "from"],
  target: ["target", "to"],
  type: ["type"],
  reason: ["reason"],
  pages: ["pages"],
  date: ["date"],
  key: ["property"],
  value: ["value"],
};
// --- Screaming Frog headers (Internal: HTML, All Inlinks) ---
const SCREAMING_FROG = {
  url: ["address"],
  status: ["status code"],
  indexable: ["indexability"],
  canonical: ["canonical link element 1"],
  title: ["title 1"],
  description: ["meta description 1"],
  metaRobots: ["meta robots 1", "x-robots-tag 1"],
  target: ["destination"],
  depth: ["crawl depth"],
};
// --- Polish headers (Search Console UI in Polish; best-effort, unverified against a real export) ---
const POLISH = {
  url: ["adres"],
  status: ["kod stanu"],
  contentType: ["typ treści"],
  source: ["źródło"],
  type: ["typ"],
  reason: ["powód"],
  pages: ["strony"],
  date: ["data"],
  key: ["właściwość"],
  value: ["wartość"],
};
const ALIASES = {};
for (const block of [NEUTRAL, SCREAMING_FROG, POLISH]) {
  for (const [name, headers] of Object.entries(block)) ALIASES[name] = [...(ALIASES[name] ?? []), ...headers];
}

// Search Console reasons, lower-cased. The Polish names follow Google's Polish help page.
const EXPECTED_ALTERNATE = [
  "alternate page with proper canonical tag",
  "page with redirect",
  "alternatywna strona zawierająca prawidłowy tag strony kanonicznej",
  "strona zawierająca przekierowanie",
];
const KNOWN_ISSUE = [
  "crawled - currently not indexed",
  "discovered - currently not indexed",
  "not found (404)",
  "server error (5xx)",
  "excluded by 'noindex' tag",
  "excluded by ‘noindex’ tag",
  "blocked by robots.txt",
  "duplicate without user-selected canonical",
  "duplicate, google chose different canonical than user",
  "soft 404",
];
const GSC_INDEXED = [
  "indexed pages",
  "indexed",
  "page indexed without content",
  "indexed, though blocked by robots.txt",
  "strony zindeksowane",
  "strona zindeksowana bez zawartości",
];

// ---------- CSV ----------

export function parseCsv(text, delimiter = ",", limit = Infinity) {
  const s = String(text).replace(/^﻿/, "");
  const rows = [];
  let row = [];
  let field = "";
  let quoted = false;
  let started = false;
  for (let i = 0; i < s.length; i++) {
    const ch = s[i];
    if (quoted) {
      if (ch !== '"') field += ch;
      else if (s[i + 1] === '"') {
        field += '"';
        i++;
      } else quoted = false;
      continue;
    }
    if (ch === '"' && field === "") {
      quoted = true;
      started = true;
    } else if (ch === delimiter) {
      row.push(field);
      field = "";
      started = true;
    } else if (ch === "\r" || ch === "\n") {
      if (ch === "\r" && s[i + 1] === "\n") i++;
      if (started || field !== "") {
        row.push(field);
        rows.push(row);
        if (rows.length >= limit) return rows;
      }
      row = [];
      field = "";
      started = false;
    } else {
      field += ch;
      started = true;
    }
  }
  if (started || field !== "") {
    row.push(field);
    rows.push(row);
  }
  return rows.slice(0, limit);
}

function mapHeader(cells) {
  const map = {};
  cells.forEach((cell, i) => {
    const h = cell.trim().toLowerCase();
    for (const [name, headers] of Object.entries(ALIASES)) {
      if (map[name] === undefined && headers.includes(h)) map[name] = i;
    }
  });
  return map;
}

// The delimiter is decided together with the header row: the first (delimiter, row) pair among the
// first three records whose cells cover every required column. Never a positional guess.
export function readTable(text, required) {
  for (const d of DELIMITERS) {
    const head = parseCsv(text, d, 3);
    for (let i = 0; i < head.length; i++) {
      const columns = mapHeader(head[i]);
      if (required.every((n) => columns[n] !== undefined)) {
        return { delimiter: d, columns, records: parseCsv(text, d).slice(i + 1) };
      }
    }
  }
  return { refused: true, found: (parseCsv(text, ",", 1)[0] ?? []).map((c) => c.trim()), expected: required };
}

const cell = (table, row, name) => {
  const i = table.columns[name];
  return i === undefined ? undefined : (row[i] ?? "").trim();
};

// ---------- URLs and hosts ----------

function normalizeInput(input) {
  return /^https?:\/\//i.test(input) ? input : `https://${input}`;
}

export function normalizeUrl(raw, base) {
  let u;
  try {
    u = base ? new URL(String(raw).trim(), base) : new URL(String(raw).trim());
  } catch {
    return null;
  }
  if (u.protocol !== "http:" && u.protocol !== "https:") return null;
  u.hash = "";
  const kept = u.search
    .slice(1)
    .split("&")
    .filter((p) => p !== "" && !TRACKING.test(decodeURIComponentSafe(p.split("=")[0])));
  u.search = kept.length ? `?${kept.join("&")}` : "";
  return u.href;
}

function decodeURIComponentSafe(s) {
  try {
    return decodeURIComponent(s);
  } catch {
    return s;
  }
}

// The agreed host and its www/apex twin on the same port (own copy of the probe's rule:
// this file imports nothing that can reach the network).
function hostSet(host) {
  const u = new URL(normalizeInput(host));
  const set = new Set([u.host]);
  const bare = u.hostname === "localhost" || /^\d{1,3}(\.\d{1,3}){3}$/.test(u.hostname) || u.hostname.startsWith("[");
  if (!bare) {
    const twin = u.hostname.startsWith("www.") ? u.hostname.slice(4) : `www.${u.hostname}`;
    set.add(u.port ? `${twin}:${u.port}` : twin);
  }
  return set;
}

const onHost = (url, hosts) => hosts.has(new URL(url).host);
const hostName = (host) => new URL(normalizeInput(host)).hostname;
const normalizeList = (list) => (list ?? []).map((u) => normalizeUrl(normalizeInput(u))).filter(Boolean);

// ---------- input records ----------

function load(file, kind) {
  const base = { kind, file: path.basename(file), path: path.resolve(file) };
  try {
    const st = fs.statSync(file);
    const text = fs.readFileSync(file, "utf8");
    return { text, st, base: { ...base, fingerprint: fingerprint(st) } };
  } catch (e) {
    return { fail: { ...base, unread: true, error: String(e.code ?? e.message) } };
  }
}

const fingerprint = (st) => `${st.size}:${Math.trunc(st.mtimeMs)}`;
const mtimeDate = (st) => new Date(st.mtimeMs).toISOString().slice(0, 10);
const bump = (o, k) => {
  o[k] = (o[k] ?? 0) + 1;
};

function finishInput(base, st, extra) {
  return { ...base, date: mtimeDate(st), dateSource: "mtime", ...extra };
}

const ok = (x) => Boolean(x && x.input && !x.input.unread && !x.input.refused);

// ---------- readers ----------

const INDEXABLE_YES = /^(indexable|true|yes|1|tak)$/i;

export function readPages(file, ctx) {
  const hosts = hostSet(ctx.host);
  const l = load(file, "strony");
  if (l.fail) return { input: l.fail, records: [] };
  const t = readTable(l.text, ["url", "status"]);
  if (t.refused) return { input: { ...l.base, refused: true, found: t.found, expected: t.expected }, records: [] };
  const hasIndexableCol = t.columns.indexable !== undefined;
  const hasRobotsAndCanonical = t.columns.metaRobots !== undefined && t.columns.canonical !== undefined;
  const hasContentType = t.columns.contentType !== undefined;
  const byUrl = new Map();
  const skipped = {};
  let rowsRead = 0;
  let offHost = 0;
  let duplicatesFolded = 0;
  let start = null;
  for (const r of t.records) {
    rowsRead++;
    const url = normalizeUrl(cell(t, r, "url"));
    if (!url) {
      bump(skipped, "unparseable");
      continue;
    }
    if (!onHost(url, hosts)) {
      offHost++;
      continue;
    }
    if (byUrl.has(url)) {
      duplicatesFolded++;
      continue;
    }
    const status = Number.parseInt(cell(t, r, "status"), 10);
    const rec = {
      url,
      status: Number.isNaN(status) ? null : status,
      canonical: cell(t, r, "canonical") ?? "",
      title: cell(t, r, "title") ?? "",
      description: cell(t, r, "description") ?? "",
      metaRobots: cell(t, r, "metaRobots") ?? "",
      contentType: cell(t, r, "contentType") ?? "",
      depth: cell(t, r, "depth") ?? "",
    };
    if (hasIndexableCol) {
      const v = cell(t, r, "indexable");
      rec.indexable = v === "" ? null : INDEXABLE_YES.test(v);
    } else if (hasRobotsAndCanonical) {
      // A present but empty cell is no directive.
      const canon = rec.canonical ? normalizeUrl(rec.canonical, url) : null;
      rec.indexable = rec.status === 200 && !/\b(noindex|none)\b/i.test(rec.metaRobots) && (!rec.canonical || canon === url);
    } else rec.indexable = null;
    if (rec.depth === "0" && !start) start = url;
    byUrl.set(url, rec);
  }
  const records = [...byUrl.values()];
  const scope = [`${hostName(ctx.host)}: ${records.length} adresów`];
  if (start) scope.push(`start ${start}`);
  if (!hasContentType) scope.push("bez kolumny typu treści");
  return {
    input: finishInput(l.base, l.st, {
      scope: scope.join(", "),
      rowsRead,
      rowsKept: records.length,
      duplicatesFolded,
      offHost,
      skipped,
    }),
    records,
    meta: { hasContentType, hasIndexability: hasIndexableCol || hasRobotsAndCanonical },
  };
}

export function readLinks(file, ctx) {
  const hosts = hostSet(ctx.host);
  const l = load(file, "linki");
  if (l.fail) return { input: l.fail, links: [] };
  const t = readTable(l.text, ["source", "target"]);
  if (t.refused) return { input: { ...l.base, refused: true, found: t.found, expected: t.expected }, links: [] };
  const hasType = t.columns.type !== undefined;
  const hasStatus = t.columns.status !== undefined;
  const skipped = {};
  const seen = new Set();
  const links = [];
  let rowsRead = 0;
  let offHost = 0;
  let duplicatesFolded = 0;
  for (const r of t.records) {
    rowsRead++;
    // Canonical, hreflang, image… rows of a crawler export are not links a visitor follows.
    if (hasType && cell(t, r, "type").toLowerCase() !== "hyperlink") {
      bump(skipped, "nonHyperlink");
      continue;
    }
    const source = normalizeUrl(cell(t, r, "source"));
    const target = source && normalizeUrl(cell(t, r, "target"), source);
    if (!source || !target) {
      bump(skipped, "unparseable");
      continue;
    }
    if (!onHost(source, hosts) || !onHost(target, hosts)) {
      offHost++;
      continue;
    }
    const key = `${source}\u0000${target}`;
    if (seen.has(key)) {
      duplicatesFolded++;
      continue;
    }
    seen.add(key);
    const status = hasStatus ? Number.parseInt(cell(t, r, "status"), 10) : NaN;
    links.push({ source, target, status: Number.isNaN(status) ? null : status });
  }
  const sources = new Set(links.map((x) => x.source));
  return {
    input: finishInput(l.base, l.st, {
      scope: `${hostName(ctx.host)}: ${links.length} linków z ${sources.size} stron`,
      rowsRead,
      rowsKept: links.length,
      duplicatesFolded,
      offHost,
      skipped,
    }),
    links,
    hasStatus,
  };
}

export function readUrlList(file, ctx, kind = "lista-url") {
  const hosts = hostSet(ctx.host);
  const l = load(file, kind);
  if (l.fail) return { input: l.fail, urls: [] };
  const urls = new Set();
  const skipped = {};
  let rowsRead = 0;
  let offHost = 0;
  let duplicatesFolded = 0;
  for (const line of l.text.replace(/^﻿/, "").split(/\r?\n/)) {
    const raw = line.trim();
    if (!raw || raw.startsWith("#")) continue;
    rowsRead++;
    const url = normalizeUrl(raw);
    if (!url) bump(skipped, "unparseable");
    else if (!onHost(url, hosts)) offHost++;
    else if (urls.has(url)) duplicatesFolded++;
    else urls.add(url);
  }
  return {
    input: finishInput(l.base, l.st, {
      scope: `${hostName(ctx.host)}: ${urls.size} adresów`,
      rowsRead,
      rowsKept: urls.size,
      duplicatesFolded,
      offHost,
      skipped,
    }),
    urls: [...urls],
  };
}

function csvFiles(dir) {
  const out = [];
  for (const e of fs.readdirSync(dir, { withFileTypes: true }).sort((a, b) => a.name.localeCompare(b.name))) {
    const p = path.join(dir, e.name);
    if (e.isDirectory()) out.push(...csvFiles(p));
    else if (e.isFile() && /\.csv$/i.test(e.name)) out.push(p);
  }
  return out;
}

function classifyReason(reason) {
  const k = (reason ?? "").trim().toLowerCase();
  if (GSC_INDEXED.includes(k)) return { state: "indexed", expectedAlternate: null };
  if (EXPECTED_ALTERNATE.includes(k)) return { state: "not-indexed", expectedAlternate: true };
  if (KNOWN_ISSUE.includes(k)) return { state: "not-indexed", expectedAlternate: false };
  return { state: "unknown", expectedAlternate: null };
}

// Classified by headers, never by file name: the export's file names are undocumented.
export function readGsc(paths, ctx) {
  const hosts = hostSet(ctx.host);
  const list = [].concat(paths);
  const base = {
    kind: "gsc",
    file: list.map((p) => path.basename(p)).join(", "),
    path: path.resolve(list[0]),
    ...(list.length > 1 ? { paths: list.map((p) => path.resolve(p)) } : {}),
  };
  const empty = { examples: [], aggregates: [] };
  const files = [];
  for (const p of list) {
    if (/\.zip$/i.test(p)) return { ...empty, input: { ...base, refused: true, error: "plik .zip — rozpakuj eksport i podaj folder" } };
    let st;
    try {
      st = fs.statSync(p);
    } catch (e) {
      return { ...empty, input: { ...base, unread: true, error: String(e.code ?? e.message) } };
    }
    if (st.isDirectory()) files.push(...csvFiles(p).map((f) => ({ f, root: p })));
    else files.push({ f: p, root: path.dirname(p) });
  }
  if (!files.length) return { ...empty, input: { ...base, unread: true, error: "brak plików CSV" } };

  const tables = [];
  const unrecognised = [];
  let size = 0;
  let mtime = 0;
  for (const { f, root } of files) {
    const st = fs.statSync(f);
    size += st.size;
    mtime = Math.max(mtime, st.mtimeMs);
    const text = fs.readFileSync(f, "utf8");
    const rel = path.relative(root, f) || path.basename(f);
    let found = null;
    for (const [type, required] of [["examples", ["url"]], ["aggregates", ["reason", "pages"]], ["chart", ["date"]], ["metadata", ["key", "value"]]]) {
      const t = readTable(text, required);
      if (!t.refused) {
        found = { type, t, f, rel };
        break;
      }
    }
    if (found) tables.push(found);
    else unrecognised.push(rel);
  }
  if (!tables.length) {
    return {
      ...empty,
      input: { ...base, refused: true, found: unrecognised, expected: ["url", "reason + pages", "date", "property + value"] },
    };
  }

  const issueByDir = new Map();
  for (const { t, f } of tables.filter((x) => x.type === "metadata")) {
    for (const r of t.records) {
      if (["issue", "problem"].includes(cell(t, r, "key").toLowerCase())) issueByDir.set(path.dirname(f), cell(t, r, "value"));
    }
  }
  const examples = new Map();
  const aggregates = [];
  const skipped = {};
  let lastDate = null;
  let rowsRead = 0;
  let offHost = 0;
  let duplicatesFolded = 0;
  for (const { type, t, f, rel } of tables) {
    if (type === "examples") {
      const reason = issueByDir.get(path.dirname(f)) ?? null;
      for (const r of t.records) {
        rowsRead++;
        const url = normalizeUrl(cell(t, r, "url"));
        if (!url) bump(skipped, "unparseable");
        else if (!onHost(url, hosts)) offHost++;
        else if (examples.has(url)) duplicatesFolded++;
        else examples.set(url, { url, ...classifyReason(reason), reason, file: rel });
      }
    } else if (type === "aggregates") {
      for (const r of t.records) {
        const raw = cell(t, r, "pages");
        const n = raw === "~" || raw === "-" ? 0 : Number.parseInt(raw.replace(/[\s,]/g, ""), 10);
        aggregates.push({ reason: cell(t, r, "reason"), pages: Number.isNaN(n) ? null : n, file: rel });
      }
    } else if (type === "chart") {
      for (const r of t.records) {
        const d = cell(t, r, "date");
        if (d && (!lastDate || d > lastDate)) lastDate = d;
      }
    }
  }
  if (unrecognised.length) skipped.unrecognised = unrecognised.length;
  const reasons = [...new Set([...examples.values()].map((e) => e.reason).concat(aggregates.map((a) => a.reason)).filter(Boolean))];
  const input = {
    ...base,
    fingerprint: `${size}:${Math.trunc(mtime)}`,
    date: lastDate ?? new Date(mtime).toISOString().slice(0, 10),
    dateSource: lastDate ? "export" : "mtime",
    scope: `${reasons.length ? reasons.join("; ") : "bez powodów"} · przykłady ≤ 1000 na powód`,
    rowsRead,
    rowsKept: examples.size,
    duplicatesFolded,
    offHost,
    skipped,
    ...(unrecognised.length ? { unrecognisedFiles: unrecognised } : {}),
  };
  return { input, examples: [...examples.values()], aggregates };
}

function resourceUrls(details, out = []) {
  for (const item of details?.items ?? []) {
    if (item && typeof item.url === "string" && !out.includes(item.url)) out.push(item.url);
    if (item && Array.isArray(item.items)) resourceUrls(item, out);
  }
  return out;
}

// Lighthouse ≤ 12 opportunities (details.type "opportunity") and Lighthouse 13 insights
// (*-insight, metricSavings) — savings keep their Lighthouse unit.
function opportunities(audits) {
  const out = [];
  for (const [key, a] of Object.entries(audits ?? {})) {
    const id = a.id ?? key;
    const d = a.details ?? {};
    const savings = {};
    const urls = resourceUrls(d);
    let isOpportunity = false;
    // A passed audit (score 1) can still carry savings: Lighthouse lists it under "Passed audits".
    if (d.type === "opportunity" && !(typeof a.score === "number" && a.score >= 1)) {
      if (d.overallSavingsMs > 0) savings.ms = d.overallSavingsMs;
      if (d.overallSavingsBytes > 0) savings.bytes = d.overallSavingsBytes;
      isOpportunity = Object.keys(savings).length > 0;
    } else if (/-insight$/.test(id) && typeof a.score === "number" && a.score < 1 && a.scoreDisplayMode === "metricSavings") {
      for (const [k, v] of Object.entries(a.metricSavings ?? {})) if (v > 0) savings[k] = v;
      if (!Object.keys(savings).length) {
        if (d.overallSavingsMs > 0) savings.ms = d.overallSavingsMs;
        if (d.overallSavingsBytes > 0) savings.bytes = d.overallSavingsBytes;
      }
      if (!Object.keys(savings).length && a.numericUnit === "byte" && a.numericValue > 0) savings.bytes = a.numericValue;
      isOpportunity = Object.keys(savings).length > 0 || urls.length > 0;
    }
    if (!isOpportunity) continue;
    out.push({ id, title: a.title ?? id, savings, resources: urls.slice(0, PSI_RESOURCES), resourcesTotal: urls.length });
  }
  const time = (o) => Math.max(0, ...["LCP", "FCP", "INP", "TBT", "ms"].map((k) => o.savings[k] ?? 0));
  return out.sort((x, y) => time(y) - time(x) || (y.savings.bytes ?? 0) - (x.savings.bytes ?? 0));
}

function field(x) {
  return { id: x.id ?? null, overall: x.overall_category ?? null, metrics: x.metrics };
}

export function readPsi(files, ctx) {
  const hosts = hostSet(ctx.host);
  const inputs = [];
  const results = [];
  for (const file of [].concat(files)) {
    const l = load(file, "psi");
    if (l.fail) {
      inputs.push(l.fail);
      continue;
    }
    let j;
    try {
      j = JSON.parse(l.text);
    } catch {
      inputs.push({ ...l.base, unread: true, error: "niepoprawny JSON" });
      continue;
    }
    const lhr = j.lighthouseResult ?? (j.audits ? j : null);
    if (!lhr) {
      inputs.push({ ...l.base, refused: true, found: Object.keys(j).slice(0, 10), expected: ["lighthouseResult", "audits"] });
      continue;
    }
    const url = normalizeUrl(j.id ?? lhr.requestedUrl ?? lhr.finalDisplayedUrl ?? lhr.finalUrl ?? "");
    const stamp = j.analysisUTCTimestamp ?? lhr.fetchTime ?? j.fetchTime ?? null;
    const formFactor = lhr.configSettings?.formFactor ?? null;
    const input = {
      ...l.base,
      date: stamp ?? mtimeDate(l.st),
      dateSource: stamp ? "export" : "mtime",
      scope: `${url ?? "brak adresu"} · ${formFactor ?? "nieznany format"}`,
      rowsRead: 1,
      rowsKept: 0,
      duplicatesFolded: 0,
      offHost: 0,
      skipped: {},
    };
    inputs.push(input);
    if (!url) {
      bump(input.skipped, "unparseable");
      continue;
    }
    if (!onHost(url, hosts)) {
      input.offHost = 1;
      continue;
    }
    input.rowsKept = 1;
    if (lhr.runtimeError?.code) {
      results.push({ url, error: lhr.runtimeError.code });
      continue;
    }
    const metrics = {};
    for (const id of LAB_AUDITS) {
      const a = lhr.audits?.[id];
      if (a) metrics[id] = { value: a.numericValue ?? null, display: a.displayValue ?? null };
    }
    const origin = new URL(url).origin;
    const hasMetrics = (x) => Boolean(x?.metrics && Object.keys(x.metrics).length);
    const isOriginData = (x) => x.origin_fallback === true || x.id === origin;
    const le = j.loadingExperience;
    const ole = j.originLoadingExperience;
    let fieldUrl = null;
    let fieldOrigin = null;
    if (hasMetrics(le) && !isOriginData(le)) fieldUrl = field(le);
    if (hasMetrics(ole)) fieldOrigin = { ...field(ole), originFallback: false };
    else if (hasMetrics(le) && isOriginData(le)) fieldOrigin = { ...field(le), originFallback: true };
    results.push({
      url,
      date: input.date,
      formFactor,
      file: l.base.file,
      lab: { score: lhr.categories?.performance?.score ?? null, metrics },
      fieldUrl,
      fieldOrigin,
      opportunities: opportunities(lhr.audits),
    });
  }
  return { inputs, results };
}

// ---------- derivations (checklist section J) ----------

const RANK = { info: 0, pass: 1, warn: 2, fail: 3 };
const worst = (verdicts, none = "info") =>
  verdicts.length ? verdicts.reduce((a, b) => (RANK[b] > RANK[a] ? b : a)) : none;
const sorted = (kinds) => [...new Set(kinds)].sort();
const unknown = (extra) => ({ verdict: "unknown", ...extra });

function median(values) {
  if (!values.length) return null;
  const v = [...values].sort((a, b) => a - b);
  const mid = Math.floor(v.length / 2);
  return v.length % 2 ? v[mid] : (v[mid - 1] + v[mid]) / 2;
}

function groupsBy(records, field) {
  const by = new Map();
  for (const r of records) {
    const text = (r[field] ?? "").trim();
    if (!text) continue;
    if (!by.has(text)) by.set(text, []);
    by.get(text).push(r.url);
  }
  const groups = [...by.entries()]
    .filter(([, urls]) => urls.length >= 2)
    .map(([text, urls]) => ({ text, urls: urls.slice(0, LIST_URLS), count: urls.length }))
    .sort((a, b) => b.count - a.count);
  return { verdict: groups.length ? "warn" : "pass", groups: groups.slice(0, LIST_GROUPS), totalGroups: groups.length };
}

// The shared frame every row reads: the usable inputs and the pages file's population.
function frame(data, ctx) {
  const pages = ok(data.pages) ? data.pages : null;
  // The pages file's population: HTML 200 (every 200 row when the file has no content-type column).
  const population = pages
    ? pages.records.filter((r) => r.status === 200 && (!pages.meta.hasContentType || /text\/html/i.test(r.contentType)))
    : [];
  const hasIndexability = Boolean(pages?.meta.hasIndexability);
  return {
    start: normalizeUrl(normalizeInput(ctx.start ?? ctx.host)),
    strategic: normalizeList(ctx.strategic),
    probeIndexable: new Set(normalizeList(ctx.indexable)),
    pages,
    links: ok(data.links) ? data.links : null,
    gsc: ok(data.gsc) ? data.gsc : null,
    psi: data.psi?.results?.length ? data.psi : null,
    urlList: ok(data.urlList) ? data.urlList : null,
    sitemap: ok(data.sitemap) ? data.sitemap : null,
    population,
    hasIndexability,
    // Only positively indexable pages: without indexability columns there is no population to compare with.
    indexablePop: hasIndexability ? population.filter((r) => r.indexable === true) : [],
    pageByUrl: new Map((pages?.records ?? []).map((r) => [r.url, r])),
  };
}

function indexableShareRow({ pages, hasIndexability, population, indexablePop }) {
  if (!pages) return unknown({ missing: ["pages"] });
  if (!hasIndexability) return unknown({ reason: "brak kolumn indeksowalności", source: ["strony"] });
  if (!population.length) return unknown({ reason: "brak stron HTML 200", source: ["strony"] });
  const n = indexablePop.length;
  return {
    verdict: "pass",
    indexable: n,
    total: population.length,
    share: Math.round((n / population.length) * 1000) / 10,
    scope: pages.input.scope,
    source: ["strony"],
  };
}

function duplicatesRow({ pages, hasIndexability, indexablePop }, fieldName) {
  if (!pages) return unknown({ missing: ["pages"] });
  if (!hasIndexability) return unknown({ reason: "brak kolumn indeksowalności", source: ["strony"] });
  return {
    ...groupsBy(indexablePop, fieldName),
    scope: pages.input.scope,
    source: ["strony"],
  };
}

function linkGraph(links) {
  const out = new Map();
  const inbound = new Map();
  for (const { source, target } of links) {
    if (source === target) continue;
    if (!out.has(source)) out.set(source, []);
    out.get(source).push(target);
    if (!inbound.has(target)) inbound.set(target, new Set());
    inbound.get(target).add(source);
  }
  return { out, inCount: (u) => inbound.get(u)?.size ?? 0 };
}

// Links to redirects and errors: the link file's status, else the pages file's status of the target.
function linksToErrorsRow({ links, pages, pageByUrl }) {
  if (!links.hasStatus && !pages) {
    return unknown({ missing: ["pages"], reason: "plik linków bez statusu celu — dołącz plik stron", source: ["linki"] });
  }
  const byTarget = new Map();
  const known = new Set();
  const noStatus = new Set();
  let joined = false;
  for (const l of links.links) {
    let status = l.status;
    if (status === null && pages) {
      status = pageByUrl.get(l.target)?.status ?? null;
      joined = true;
    }
    if (status === null) {
      noStatus.add(l.target);
      continue;
    }
    known.add(l.target);
    if (status < 300) continue;
    if (!byTarget.has(l.target)) byTarget.set(l.target, { target: l.target, status, sources: [], links: 0 });
    const g = byTarget.get(l.target);
    g.links++;
    if (!g.sources.includes(l.source)) g.sources.push(l.source);
  }
  // A target with no status in either file is unchecked, never a clean link.
  const unresolvedTargets = [...noStatus].filter((t) => !known.has(t)).length;
  const source = sorted(["linki", ...(joined ? ["strony"] : [])]);
  if (!known.size) return unknown({ reason: "żaden cel nie ma znanego statusu", unresolvedTargets, source });
  const all = [...byTarget.values()].sort(
    (a, b) => (b.status >= 400) - (a.status >= 400) || b.sources.length - a.sources.length,
  );
  return {
    verdict: all.some((g) => g.status >= 400) ? "fail" : all.length ? "warn" : unresolvedTargets ? "info" : "pass",
    unresolvedTargets,
    targets: all.slice(0, LIST_TARGETS).map((g) => ({
      target: g.target,
      status: g.status,
      sources: g.sources.slice(0, LIST_SOURCES),
      sourceCount: g.sources.length,
    })),
    totalTargets: all.length,
    totalLinks: all.reduce((n, g) => n + g.links, 0),
    redirects: all.filter((g) => g.status < 400).length,
    errors: all.filter((g) => g.status >= 400).length,
    scope: links.input.scope,
    source,
  };
}

// Click depth: BFS over the link file from the start URL.
function clickDepthRow({ start, strategic, hasIndexability, indexablePop, links }, { out }) {
  const depth = new Map([[start, 0]]);
  const queue = [start];
  while (queue.length) {
    const u = queue.shift();
    for (const v of out.get(u) ?? []) {
      if (!depth.has(v)) {
        depth.set(v, depth.get(u) + 1);
        queue.push(v);
      }
    }
  }
  const distribution = {};
  for (const d of depth.values()) distribution[d] = (distribution[d] ?? 0) + 1;
  const medianDepth = hasIndexability ? median(indexablePop.filter((r) => depth.has(r.url)).map((r) => depth.get(r.url))) : null;
  const strategicDepth = strategic.map((url) => {
    const d = depth.has(url) ? depth.get(url) : null;
    const verdict = d === null ? "fail" : medianDepth === null ? "info" : d > medianDepth ? "warn" : "pass";
    return { url, depth: d, verdict };
  });
  const unreachableAll = (hasIndexability ? indexablePop.map((r) => r.url) : strategic).filter((u) => !depth.has(u));
  return {
    verdict: worst(strategicDepth.map((s) => s.verdict)),
    distribution,
    ...(medianDepth !== null ? { medianDepth } : {}),
    strategic: strategicDepth,
    unreachable: unreachableAll.slice(0, LIST_URLS),
    unreachableTotal: unreachableAll.length,
    scope: links.input.scope,
    source: sorted(["linki", ...(medianDepth !== null ? ["strony"] : [])]),
  };
}

// Inbound: unique source URLs per strategic page; the median needs the pages file's population.
function inboundRow({ strategic, hasIndexability, indexablePop, links }, { inCount }) {
  const med = hasIndexability ? median(indexablePop.map((r) => inCount(r.url))) : null;
  const strategicIn = strategic.map((url) => {
    const n = inCount(url);
    const verdict = n === 0 ? "fail" : med === null ? "info" : n < med ? "warn" : "pass";
    return { url, inbound: n, verdict };
  });
  return {
    verdict: worst(strategicIn.map((s) => s.verdict)),
    ...(med !== null ? { median: med } : {}),
    strategic: strategicIn,
    scope: links.input.scope,
    source: sorted(["linki", ...(med !== null ? ["strony"] : [])]),
  };
}

// Orphans: a member of an independent page list with no inbound link, indexable by evidence.
function orphansRow(f, { inCount }) {
  const lists = [
    ["lista-url", f.urlList?.urls],
    ["mapa", f.sitemap?.urls],
    ["gsc", f.gsc?.examples.map((e) => e.url)],
  ].filter(([, urls]) => urls);
  const candidates = new Set([...lists.flatMap(([, urls]) => urls), ...f.strategic]);
  if (!candidates.size) return unknown({ missing: ["independent-list"], source: ["linki"] });
  const gscState = new Map((f.gsc?.examples ?? []).map((e) => [e.url, e.state]));
  const orphans = [];
  const noEvidence = [];
  for (const u of candidates) {
    if (u === f.start || inCount(u) > 0) continue;
    const rec = f.pageByUrl.get(u);
    const fromPages = f.hasIndexability && rec ? rec.status === 200 && rec.indexable === true : null;
    if (fromPages === true || gscState.get(u) === "indexed" || f.probeIndexable.has(u)) orphans.push(u);
    // A Search Console reason that the page is not indexed is evidence too, not its absence.
    else if (fromPages === null && gscState.get(u) !== "not-indexed") noEvidence.push(u);
  }
  return {
    verdict: orphans.length ? "warn" : "pass",
    orphans: orphans.slice(0, LIST_URLS),
    total: orphans.length,
    noEvidence: noEvidence.slice(0, LIST_URLS),
    noEvidenceTotal: noEvidence.length,
    scope: f.links.input.scope,
    source: sorted(["linki", ...(f.pages ? ["strony"] : []), ...lists.map(([kind]) => kind)]),
  };
}

// Graph rows: only a link file decides them, within that file's coverage.
function graphRows(f) {
  const each = (names, extra) => Object.fromEntries(names.map((r) => [r, unknown(structuredClone(extra))]));
  if (!f.links) return each(["orphans", "clickDepth", "inbound", "linksToErrors"], { missing: ["links"] });
  if (!f.links.links.length) {
    return each(["orphans", "clickDepth", "inbound", "linksToErrors"], { reason: "brak hiperłączy", source: ["linki"] });
  }
  const graph = linkGraph(f.links.links);
  const linksToErrors = linksToErrorsRow(f);
  if (!graph.out.has(f.start)) {
    return {
      linksToErrors,
      ...each(["orphans", "clickDepth", "inbound"], { reason: "eksport nie obejmuje strony startowej", source: ["linki"] }),
    };
  }
  return { linksToErrors, clickDepth: clickDepthRow(f, graph), inbound: inboundRow(f, graph), orphans: orphansRow(f, graph) };
}

// Index state of strategic pages: an absent URL proves nothing (the export lists ≤ 1000 examples per reason).
function gscStrategicRow({ gsc, strategic, pageByUrl }) {
  if (!gsc) return unknown({ missing: ["gsc"] });
  if (!strategic.length) return unknown({ reason: "brak stron strategicznych", source: ["gsc"] });
  const ex = new Map(gsc.examples.map((e) => [e.url, e]));
  const list = strategic.map((url) => {
    const e = ex.get(url);
    const entry = e
      ? { url, state: e.state, reason: e.reason, expectedAlternate: e.expectedAlternate, file: e.file }
      : { url, state: "absent", provesNothing: true };
    const rec = pageByUrl.get(url);
    if (rec) entry.crawl = { status: rec.status, indexable: rec.indexable };
    return entry;
  });
  const v = list.map((p) =>
    p.state === "indexed" ? "pass" : p.state === "not-indexed" && p.expectedAlternate !== true ? "fail" : "info",
  );
  return {
    verdict: worst(v),
    pages: list,
    aggregates: gsc.aggregates,
    scope: gsc.input.scope,
    source: sorted(["gsc", ...(list.some((p) => p.crawl) ? ["strony"] : [])]),
  };
}

function pagespeedRow({ psi }) {
  if (!psi) return unknown({ missing: ["psi"] });
  const ok200 = psi.results.filter((r) => !r.error);
  return {
    verdict: ok200.some((r) => r.opportunities.length) ? "warn" : ok200.length ? "pass" : "unknown",
    results: psi.results,
    source: ["psi"],
  };
}

export function derive(data, ctx) {
  const f = frame(data, ctx);
  return {
    indexableShare: indexableShareRow(f),
    duplicateTitles: duplicatesRow(f, "title"),
    duplicateDescriptions: duplicatesRow(f, "description"),
    ...graphRows(f),
    gscStrategic: gscStrategicRow(f),
    pagespeed: pagespeedRow(f),
  };
}

// ---------- the --out guard ----------

function realpathNearest(p) {
  const missing = [];
  let cur = path.resolve(p);
  while (!fs.existsSync(cur)) {
    missing.unshift(path.basename(cur));
    const parent = path.dirname(cur);
    if (parent === cur) break;
    cur = parent;
  }
  // .native returns the on-disk letter case: on a case-insensitive volume a differently cased
  // path to the repository must still compare as inside it.
  return path.join(fs.realpathSync.native(cur), ...missing);
}

// Not the lexical `startsWith('..')`: a repository directory named "..owner" is inside.
function isInside(child, parent) {
  const rel = path.relative(parent, child);
  return rel === "" || (rel !== ".." && !rel.startsWith('..' + path.sep) && !path.isAbsolute(rel));
}

function repoRoot(cwd) {
  const r = spawnSync("git", ["rev-parse", "--show-toplevel"], { cwd, encoding: "utf8" });
  return r.status === 0 && r.stdout.trim() ? fs.realpathSync.native(r.stdout.trim()) : null;
}

export function assertOutsideRepo(out) {
  const own = repoRoot(path.dirname(fileURLToPath(import.meta.url)));
  if (!own) throw new Error("cannot determine the helper's repository — --out refused");
  const roots = [own];
  const cwdRoot = repoRoot(process.cwd());
  if (cwdRoot && cwdRoot !== own) roots.push(cwdRoot);
  const abs = path.resolve(out);
  let lst = null;
  try {
    lst = fs.lstatSync(abs);
  } catch {}
  if (lst?.isSymbolicLink()) throw new Error(`--out ${out} is a symlink — refused`);
  const real = realpathNearest(abs);
  for (const root of roots) {
    if (isInside(real, root)) throw new Error(`--out ${out} resolves inside the repository (${root}) — write to the session scratchpad`);
  }
}

// ---------- run / CLI ----------

export function run(opts = {}) {
  if (!opts.host) throw new Error("--host is required");
  const host = normalizeInput(opts.host);
  const ctx = { host, start: opts.start ?? host, strategic: opts.strategic ?? [], indexable: opts.indexable ?? [] };
  const data = {};
  const inputs = [];
  if (opts.pages) inputs.push((data.pages = readPages(opts.pages, ctx)).input);
  if (opts.links) inputs.push((data.links = readLinks(opts.links, ctx)).input);
  if (opts.gsc?.length) inputs.push((data.gsc = readGsc(opts.gsc, ctx)).input);
  if (opts.psi?.length) inputs.push(...(data.psi = readPsi(opts.psi, ctx)).inputs);
  if (opts.urlList) inputs.push((data.urlList = readUrlList(opts.urlList, ctx, "lista-url")).input);
  if (opts.sitemapUrls) inputs.push((data.sitemap = readUrlList(opts.sitemapUrls, ctx, "mapa")).input);
  return {
    version: 1,
    host: normalizeUrl(host),
    generatedAt: new Date().toISOString(),
    inputs,
    rows: derive(data, ctx),
  };
}

const USAGE =
  "usage: owner-data.mjs --out <json> --host <url> [--start <url>] [--strategic <u,u>] [--indexable <u,u>] " +
  "[--pages <f>] [--links <f>] [--gsc <path>]... [--psi <f>]... [--url-list <f>] [--sitemap-urls <f>]";
const FLAGS = {
  "--out": "out",
  "--host": "host",
  "--start": "start",
  "--strategic": "strategic",
  "--indexable": "indexable",
  "--pages": "pages",
  "--links": "links",
  "--gsc": "gsc",
  "--psi": "psi",
  "--url-list": "urlList",
  "--sitemap-urls": "sitemapUrls",
};

function parseArgs(argv) {
  const opts = { gsc: [], psi: [] };
  for (let i = 0; i < argv.length; i += 2) {
    const key = FLAGS[argv[i]];
    const value = argv[i + 1];
    if (!key || value === undefined || value.startsWith("--")) return null;
    if (key === "gsc" || key === "psi") opts[key].push(value);
    else if (key === "strategic" || key === "indexable") opts[key] = value.split(",").filter(Boolean);
    else opts[key] = value;
  }
  return opts.out && opts.host ? opts : null;
}

function main() {
  const opts = parseArgs(process.argv.slice(2));
  if (!opts) {
    console.error(USAGE);
    process.exit(2);
  }
  try {
    assertOutsideRepo(opts.out);
  } catch (e) {
    console.error(`owner-data: ${e.message}`);
    process.exit(2);
  }
  const summary = run(opts);
  fs.mkdirSync(path.dirname(path.resolve(opts.out)), { recursive: true });
  fs.writeFileSync(opts.out, JSON.stringify(summary, null, 2));
  console.log(`wrote ${opts.out}`);
}

if (process.argv[1] && import.meta.url === pathToFileURL(fs.realpathSync(process.argv[1])).href) main();
