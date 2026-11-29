#!/usr/bin/env node
// Deterministic on-site probe for /seo-geo-audit.
// Usage: node .claude/skills/seo-geo-audit/fetch-site.mjs <url> [out.json] [--page]
// Pulls robots.txt, sitemap, llms.txt, headers, the HTML, the redirect round
// (http/https × www/apex, hop by hop) and the SEO/GEO signals the checklist needs.
// GET/HEAD probe, no JS rendering — JS-injected JSON-LD is NOT visible here
// (use Playwright for that). Requests stay on the agreed host (the input host
// and its www/apex twin); an off-host target is recorded as `offHost`, never requested.
// `--page` collects page evidence only (no robots/sitemap/llms/bot probes) —
// host evidence is collected once per audit, by the primary page's full run.
// With out.json it also writes <out>.txt (visible text) and <out>.html (raw HTML).
// Bot roles (retrieval / training / opt-out) follow the Audit AI
// AI_BOT_REGISTRY (source of truth: Audit AI) — keep in sync.

import { writeFileSync, realpathSync } from "node:fs";
import { pathToFileURL } from "node:url";

const RETRIEVAL_BOTS = [
  "OAI-SearchBot",
  "Claude-SearchBot",
  "Claude-User",
  "PerplexityBot",
];
const TRAINING_BOTS = ["GPTBot", "ClaudeBot", "CCBot", "Meta-ExternalAgent"];
const OPT_OUT_TOKENS = ["Google-Extended", "Applebot-Extended"];
const SEARCH_BOTS = ["Googlebot", "Bingbot"];
const UA =
  "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 " +
  "(KHTML, like Gecko) Chrome/130.0 Safari/537.36";
const TIMEOUT_MS = 15000;
export const MAX_HOPS = 5;
// The head window analyzeHtml reads; a page whose </head> lies past it has an incomplete head.
export const HEAD_CHARS = 200000;
export const LOC_RE = /<loc>\s*([^<\s]+)\s*<\/loc>/gi;
const LINK_CAP = 150;
const FOOTER_LINK_CAP = 50;
const TEXT_CAP = 100000;
const HREFLANG_FETCH = 3;

export function normalizeInput(input) {
  const withScheme = /^https?:\/\//i.test(input) ? input : `https://${input}`;
  return stripHash(withScheme);
}

// An IP literal or localhost has no www twin.
const isBareHost = (hostname) =>
  hostname === "localhost" || /^\d{1,3}(\.\d{1,3}){3}$/.test(hostname) || hostname.startsWith("[");

function twinHostname(hostname) {
  return hostname.startsWith("www.") ? hostname.slice(4) : `www.${hostname}`;
}

// URL.host keeps an explicit port: another port on the same machine is another service.
export function allowedHosts(input) {
  const u = new URL(input);
  const hosts = new Set([u.host]);
  if (!isBareHost(u.hostname)) {
    const twin = twinHostname(u.hostname);
    hosts.add(u.port ? `${twin}:${u.port}` : twin);
  }
  return hosts;
}

export function isAllowed(url, hosts) {
  try {
    return hosts.has(new URL(url).host);
  } catch {
    return false;
  }
}

export function hostVariants(url) {
  const u = new URL(url);
  const names = isBareHost(u.hostname) ? [u.hostname] : [u.hostname, twinHostname(u.hostname)];
  const out = [];
  for (const scheme of ["http:", "https:"]) {
    for (const name of names) {
      const v = new URL(u.href);
      v.protocol = scheme;
      v.hostname = name;
      out.push(v.href);
    }
  }
  return out;
}

export function hopChanges(from, to) {
  const a = new URL(from);
  const b = new URL(to);
  const changes = [];
  if (a.protocol !== b.protocol) changes.push("scheme");
  if (a.hostname !== b.hostname || a.port !== b.port) changes.push("host");
  if (a.pathname !== b.pathname || a.search !== b.search) changes.push("path");
  return changes;
}

// The one hop loop of the probe: every redirect is followed by hand so each hop is
// recorded and checked against the agreed host before it is requested.
export async function request(
  url,
  { method = "GET", headers = {}, hosts, follow = true, headersOnly = false, timeoutMs = TIMEOUT_MS, maxBytes = 0 } = {},
) {
  const hops = [];
  const visited = new Set();
  const ctrl = new AbortController();
  // The timer spans the body read too: it is cleared only in `finally`.
  const t = setTimeout(() => ctrl.abort(), timeoutMs);
  const started = Date.now();
  let current = url;
  try {
    for (;;) {
      if (!isAllowed(current, hosts)) return { ok: false, status: 0, offHost: current, hops };
      visited.add(current);
      const res = await fetch(current, {
        method,
        headers: { "user-agent": UA, accept: "*/*", ...headers },
        redirect: "manual",
        signal: ctrl.signal,
      });
      const location = res.headers.get("location");
      if (follow && res.status >= 300 && res.status < 400 && location) {
        // An unread body keeps the socket open.
        await res.body?.cancel();
        const next = new URL(location, current).href;
        hops.push({ url: current, status: res.status, location: next, changes: hopChanges(current, next) });
        if (visited.has(next)) return { ok: false, status: 0, loop: true, hops };
        if (hops.length > MAX_HOPS) return { ok: false, status: 0, truncated: true, hops };
        current = next;
        continue;
      }
      // Headers are in once fetch resolves — measure TTFB before reading the body.
      const ttfbMs = Date.now() - started;
      let text = "";
      let bodyTruncated = false;
      if (method === "HEAD" || headersOnly) await res.body?.cancel();
      else if (maxBytes > 0) ({ text, bodyTruncated } = await readCapped(res, maxBytes));
      else text = await res.text();
      return {
        ok: res.ok,
        status: res.status,
        finalUrl: current,
        ttfbMs,
        downloadMs: Date.now() - started,
        headers: Object.fromEntries(res.headers.entries()),
        text,
        ...(bodyTruncated ? { bodyTruncated: true } : {}),
        hops,
      };
    }
  } catch (e) {
    if (e?.name === "AbortError") return { ok: false, status: 0, error: "timeout", hops };
    return { ok: false, status: 0, error: String(e?.cause?.code ?? e.message), hops };
  } finally {
    clearTimeout(t);
  }
}

// Reads at most maxBytes of the body and cancels the rest.
async function readCapped(res, maxBytes) {
  if (!res.body) return { text: "", bodyTruncated: false };
  const reader = res.body.getReader();
  const decoder = new TextDecoder();
  let text = "";
  let read = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) return { text: text + decoder.decode(), bodyTruncated: false };
    const room = maxBytes - read;
    if (value.byteLength >= room) {
      text += decoder.decode(value.subarray(0, room));
      await reader.cancel();
      return { text, bodyTruncated: true };
    }
    read += value.byteLength;
    text += decoder.decode(value, { stream: true });
  }
}

// Why a response was not read — kept on every projection so "unread" never reads as "missing".
function why(r) {
  const o = {};
  for (const k of ["offHost", "error", "loop", "truncated"]) if (r[k] !== undefined) o[k] = r[k];
  return o;
}

function chainFrom(url, res) {
  return {
    start: url,
    hops: res.hops ?? [],
    final: res.status ? { url: res.finalUrl, status: res.status } : null,
    ...why(res),
  };
}

export async function redirectChain(url, hosts) {
  return chainFrom(url, await request(url, { hosts, headersOnly: true }));
}

function parseRobots(text) {
  const groups = [];
  let current = null;
  for (const raw of text.split(/\r?\n/)) {
    const line = raw.replace(/#.*$/, "").trim();
    if (!line) continue;
    const [key, ...rest] = line.split(":");
    const value = rest.join(":").trim();
    const k = key.trim().toLowerCase();
    if (k === "user-agent") {
      if (!current || current.rules.length) {
        current = { agents: [], rules: [] };
        groups.push(current);
      }
      current.agents.push(value.toLowerCase());
    } else if ((k === "disallow" || k === "allow") && current) {
      current.rules.push({ type: k, path: value });
    }
  }
  const sitemaps = [...text.matchAll(/^\s*sitemap:\s*(\S+)/gim)].map((m) => m[1]);
  const contentSignal = /content-signal/i.test(text);
  return { groups, sitemaps, contentSignal };
}

// RFC 9309 group precedence: a bot's own named groups win (all of them,
// merged — a UA may appear in several groups); "*" applies only to bots
// that have no named group. "Blocked" = site root disallowed.
const ROOT_BLOCK = /^\/(\*|\$)?$/;
function botVerdict(robots, bot) {
  const ua = bot.toLowerCase();
  const named = robots.groups.filter((g) => g.agents.includes(ua));
  const groups = named.length ? named : robots.groups.filter((g) => g.agents.includes("*"));
  if (!groups.length) return "allowed";
  const rules = groups.flatMap((g) => g.rules);
  const rootBlocked = rules.some((r) => r.type === "disallow" && ROOT_BLOCK.test(r.path));
  const rootAllowed = rules.some((r) => r.type === "allow" && ROOT_BLOCK.test(r.path));
  if (rootBlocked && !rootAllowed) return named.length ? "blocked" : "blocked-via-wildcard";
  return "allowed";
}

function pick(re, html, flags = "i") {
  const m = html.match(new RegExp(re, flags));
  return m ? m[1].trim() : null;
}

const blank = (s) => " ".repeat(s.length);

// Comments and script/style/noscript/template bodies blanked to spaces, so offsets stay valid
// and markup quoted inside them is never read as a link or a form.
function activeMarkup(html) {
  return (html ?? "")
    .replace(/<!--[\s\S]*?-->/g, blank)
    .replace(
      /(<(script|style|noscript|template)\b[^>]*>)([\s\S]*?)(<\/\2\s*>)/gi,
      (m, open, tag, body, close) => open + blank(body) + close,
    );
}

const stripHash = (href) => {
  const u = new URL(href);
  u.hash = "";
  return u.href;
};

// Character references decoded once — &amp; last, so "&amp;lt;" stays "&lt;".
// WordPress writes "&" in an href as "&#038;" and dashes in text as "&#8211;".
export function decodeEntities(s) {
  const code = (m, n) => (n <= 0x10ffff ? String.fromCodePoint(n) : m);
  return s
    .replace(/&#x([0-9a-f]+);/gi, (m, h) => code(m, parseInt(h, 16)))
    .replace(/&#(\d+);/g, (m, d) => code(m, Number(d)))
    .replace(/&nbsp;/g, " ")
    .replace(/&quot;/g, '"')
    .replace(/&apos;/g, "'")
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&amp;/g, "&");
}

// One attribute of a tag, quoted or not (minified HTML drops the quotes), entities decoded.
function attr(tag, name) {
  const m = tag.match(new RegExp(`(?:^|\\s)${name}\\s*=\\s*(?:"([^"]*)"|'([^']*)'|([^\\s"'>]+))`, "i"));
  return m ? decodeEntities(m[1] ?? m[2] ?? m[3]).trim() : undefined;
}

export function extractLinks(html, baseUrl, hosts) {
  const active = activeMarkup(html);
  let base = baseUrl;
  const baseTag = active.match(/<base\b[^>]*>/i)?.[0];
  const baseHref = baseTag && attr(baseTag, "href");
  if (baseHref) {
    try {
      base = new URL(baseHref, baseUrl).href;
    } catch {}
  }
  const footers = [...active.matchAll(/<footer\b/gi)];
  const fStart = footers.length ? footers.at(-1).index : -1;
  const fEnd = fStart >= 0 ? active.toLowerCase().indexOf("</footer>", fStart) : -1;
  const pageUrl = stripHash(baseUrl);
  const byKey = new Map();
  for (const m of active.matchAll(/<a\b([^>]*)>([\s\S]*?)<\/a>/gi)) {
    const raw = attr(m[1], "href");
    if (!raw || /^(javascript|mailto|tel):/i.test(raw)) continue;
    let href;
    try {
      href = stripHash(new URL(raw, base).href);
    } catch {
      continue;
    }
    if (raw.startsWith("#") && href === pageUrl) continue;
    if (!isAllowed(href, hosts)) continue;
    let anchor = decodeEntities(m[2].replace(/<[^>]+>/g, " ")).replace(/\s+/g, " ").trim().slice(0, 100);
    if (!anchor) anchor = (attr(m[0], "aria-label") || attr(m[0], "alt") || "").slice(0, 100);
    const inFooter = fStart >= 0 && fEnd >= 0 && m.index >= fStart && m.index < fEnd;
    const key = href + "\u0000" + anchor;
    const seen = byKey.get(key);
    if (seen) seen.inFooter ||= inFooter;
    else byKey.set(key, { href, anchor, inFooter });
  }
  const all = [...byKey.values()];
  const footer = all.filter((l) => l.inFooter);
  const other = all.filter((l) => !l.inFooter);
  return {
    links: [...footer.slice(0, FOOTER_LINK_CAP), ...other.slice(0, LINK_CAP)],
    truncated: footer.length > FOOTER_LINK_CAP || other.length > LINK_CAP,
  };
}

function hreflangLinks(html, baseUrl) {
  const out = [];
  for (const m of (html ?? "").slice(0, HEAD_CHARS).matchAll(/<link\b[^>]*>/gi)) {
    const lang = attr(m[0], "hreflang");
    const href = attr(m[0], "href");
    if (!lang || !href) continue;
    try {
      out.push({ lang, href: new URL(href, baseUrl).href });
    } catch {}
  }
  return out;
}

function visibleText(html) {
  return decodeEntities(
    activeMarkup(html)
      .replace(/\s+/g, " ")
      .replace(/<\/(p|h[1-6]|li|div|section|article|tr|footer|header)\s*>|<br\s*\/?>/gi, "\n")
      .replace(/<[^>]+>/g, " "),
  )
    .split("\n")
    .map((l) => l.replace(/\s+/g, " ").trim())
    .filter(Boolean)
    .join("\n")
    .slice(0, TEXT_CAP);
}

export function analyzeHtml(html, finalUrl, hosts) {
  const head = html.slice(0, HEAD_CHARS);
  const active = activeMarkup(html);
  const metaContent = (name) =>
    pick(`<meta[^>]+(?:name|property)=["']${name}["'][^>]+content=["']([^"']*)["']`, head) ??
    pick(`<meta[^>]+content=["']([^"']*)["'][^>]+(?:name|property)=["']${name}["']`, head);
  const headings = [...html.matchAll(/<h([1-6])[^>]*>([\s\S]*?)<\/h\1>/gi)].map((m) => ({
    level: Number(m[1]),
    text: m[2].replace(/<[^>]+>/g, "").replace(/\s+/g, " ").trim().slice(0, 120),
  }));
  const imgs = [...html.matchAll(/<img\b[^>]*>/gi)].map((m) => m[0]);
  const imgsWithAlt = imgs.filter((t) => /\balt=["'][^"']+["']/i.test(t)).length;
  const jsonLdErrors = [];
  const jsonLd = [...html.matchAll(
    /<script[^>]+type=["']application\/ld\+json["'][^>]*>([\s\S]*?)<\/script>/gi,
  )].map((m) => {
    try {
      return JSON.parse(m[1]);
    } catch (e) {
      jsonLdErrors.push({ error: e.message, head: m[1].trim().slice(0, 160) });
      return null;
    }
  });
  const schemaTypes = [];
  const walk = (n) => {
    if (Array.isArray(n)) return n.forEach(walk);
    if (n && typeof n === "object") {
      if (n["@type"]) schemaTypes.push(String(n["@type"]));
      Object.values(n).forEach(walk);
    }
  };
  walk(jsonLd);
  const links = [...html.matchAll(/<a\b[^>]*href=["']([^"'#]+)["'][^>]*>([\s\S]*?)<\/a>/gi)];
  const origin = new URL(finalUrl).origin;
  const internal = links.filter((m) => {
    try {
      return new URL(m[1], finalUrl).origin === origin;
    } catch {
      return false;
    }
  });
  const weakAnchors = internal.filter((m) =>
    /^(kliknij|click here|tutaj|więcej|more|read more|czytaj więcej|link)\s*$/i.test(
      m[2].replace(/<[^>]+>/g, "").trim(),
    ),
  ).length;
  const extracted = extractLinks(html, finalUrl, hosts);
  const alternates = hreflangLinks(html, finalUrl);
  const bodyText = html
    .replace(/<script[\s\S]*?<\/script>/gi, "")
    .replace(/<style[\s\S]*?<\/style>/gi, "")
    .replace(/<[^>]+>/g, " ")
    .replace(/\s+/g, " ")
    .trim();
  const noscriptMarkers = /<div id=["'](root|app|__next)["']>\s*<\/div>/i.test(html);
  return {
    lang: pick(`<html[^>]+lang=["']([^"']+)["']`, head),
    title: pick(`<title[^>]*>([^<]*)</title>`, head),
    metaDescription: metaContent("description"),
    metaRobots: metaContent("robots"),
    canonical: pick(`<link[^>]+rel=["']canonical["'][^>]+href=["']([^"']+)["']`, head) ??
      pick(`<link[^>]+href=["']([^"']+)["'][^>]+rel=["']canonical["']`, head),
    viewport: metaContent("viewport"),
    ogTitle: metaContent("og:title"),
    ogImage: metaContent("og:image"),
    hreflang: alternates.map((l) => l.lang),
    hreflangLinks: alternates,
    headings,
    h1Count: headings.filter((h) => h.level === 1).length,
    images: { total: imgs.length, withAlt: imgsWithAlt },
    semanticTags: {
      header: /<header\b/i.test(html),
      nav: /<nav\b/i.test(html),
      main: /<main\b/i.test(html),
      footer: /<footer\b/i.test(html),
      article: /<article\b/i.test(html),
    },
    ariaLandmarks: (html.match(/\brole=["'](banner|navigation|main|contentinfo)["']/gi) ?? []).length,
    jsonLdBlocks: jsonLd.length,
    jsonLdValid: jsonLd.filter(Boolean).length,
    jsonLdErrors,
    schemaTypes: [...new Set(schemaTypes)],
    microdata: /\bitemtype=["']https?:\/\/schema\.org/i.test(html),
    webmcpDeclarative: /\btoolname=|\btooldescription=/i.test(html),
    webmcpImperative: /navigator\.modelContext/i.test(html),
    internalLinks: internal.length,
    weakAnchors,
    links: extracted.links,
    linksTruncated: extracted.truncated,
    cta: {
      forms: (active.match(/<form\b/gi) ?? []).length,
      telLinks: (active.match(/href=["']tel:/gi) ?? []).length,
      mailtoLinks: (active.match(/href=["']mailto:/gi) ?? []).length,
    },
    cmsHints: { generator: metaContent("generator"), wpContent: /\/wp-content\//i.test(html) },
    bodyTextChars: bodyText.length,
    bodyTextSample: bodyText.slice(0, 600),
    emptyAppShell: noscriptMarkers && bodyText.length < 500,
    mixedContent: /<(img|script|link|iframe)[^>]+(src|href)=["']http:\/\//i.test(html),
    faqMarkup: schemaTypes.includes("FAQPage") || /<details\b/i.test(html),
  };
}

// Google AI features need a page that is indexable AND snippet-eligible.
// Directives may sit in meta robots, meta googlebot, or X-Robots-Tag
// (optionally bot-prefixed: "googlebot: noindex").
function snippetEligibility(html, headers) {
  const head = html.slice(0, HEAD_CHARS);
  const metas = [...head.matchAll(
    /<meta[^>]+name=["'](robots|googlebot|bingbot)["'][^>]+content=["']([^"']*)["']/gi,
  )].map((m) => `${m[1]}: ${m[2]}`);
  const xRobots = headers["x-robots-tag"] ? [`x-robots-tag: ${headers["x-robots-tag"]}`] : [];
  const all = [...metas, ...xRobots].map((s) => s.toLowerCase());
  const has = (re) => all.filter((s) => re.test(s));
  return {
    sources: all,
    noindex: has(/\bnoindex\b|\bnone\b/),
    nosnippet: has(/\bnosnippet\b|max-snippet:\s*0\b/),
    dataNosnippetElements: (html.match(/\bdata-nosnippet\b/gi) ?? []).length,
  };
}

function textLen(html) {
  return (html ?? "")
    .replace(/<script[\s\S]*?<\/script>/gi, "")
    .replace(/<style[\s\S]*?<\/style>/gi, "")
    .replace(/<[^>]+>/g, " ")
    .replace(/\s+/g, " ")
    .trim().length;
}

function securityHeaders(h) {
  return {
    xRobotsTag: h["x-robots-tag"] ?? null,
    hsts: h["strict-transport-security"] ?? null,
    csp: h["content-security-policy"] ? "present" : null,
    xContentTypeOptions: h["x-content-type-options"] ?? null,
    xFrameOptions: h["x-frame-options"] ?? null,
    referrerPolicy: h["referrer-policy"] ?? null,
    linkHeader: h["link"] ?? null,
    cacheControl: h["cache-control"] ?? null,
    server: h["server"] ?? null,
    poweredBy: h["x-powered-by"] ?? null,
    cfRay: h["cf-ray"] ? "cloudflare" : null,
  };
}

const isHtml = (r) => /html/i.test(r.headers?.["content-type"] ?? "");

// Return links of same-host hreflang alternates; other hosts are listed, never fetched.
async function hreflangReturn(info, page, hosts) {
  if (!info) return [];
  const self = page.finalUrl;
  const ourLang = info.hreflangLinks.find((l) => l.href === self)?.lang ?? info.lang;
  const seen = new Set();
  const out = [];
  let fetchable = 0;
  for (const { href } of info.hreflangLinks) {
    if (href === self || seen.has(href)) continue;
    seen.add(href);
    if (!isAllowed(href, hosts)) out.push({ href, notFetched: "other host" });
    else if (fetchable >= HREFLANG_FETCH) out.push({ href, notFetched: "limit" });
    else {
      fetchable++;
      out.push({ href, pending: true });
    }
  }
  return Promise.all(
    out.map(async (e) => {
      if (!e.pending) return e;
      const r = await request(e.href, { hosts });
      if (r.status !== 200 || !isHtml(r)) {
        return { href: e.href, status: r.status, ...why(r), returnLink: null };
      }
      const theirs = hreflangLinks(r.text, r.finalUrl);
      return {
        href: e.href,
        status: r.status,
        returnLink: theirs.some((l) => l.href === self),
        ourLangHref: theirs.find((l) => l.lang === ourLang)?.href ?? null,
      };
    }),
  );
}

async function canonicalCheck(info, page, hosts) {
  if (!info?.canonical) return null;
  let abs;
  try {
    abs = new URL(info.canonical, page.finalUrl).href;
  } catch {
    return { href: info.canonical, invalid: true };
  }
  const r = await request(abs, { method: "HEAD", hosts, follow: false });
  return {
    href: abs,
    selfReferencing: abs === page.finalUrl,
    status: r.status,
    location: r.headers?.location ?? null,
    ...why(r),
  };
}

function pageObject(page, info) {
  if (!page.ok) {
    return page.status ? { status: page.status, error: "non-2xx" } : { status: 0, ...why(page) };
  }
  return {
    status: page.status,
    finalUrl: page.finalUrl,
    ttfbMs: page.ttfbMs,
    htmlBytes: page.text.length,
    contentType: page.headers["content-type"] ?? null,
    security: securityHeaders(page.headers),
    snippetEligibility: snippetEligibility(page.text, page.headers),
    ...info,
  };
}

const finalsOf = (variants) => [...new Set(variants.filter((v) => v.final).map((v) => v.final.url))];

export async function run(input, { page: pageMode = false, out = null } = {}) {
  const url = normalizeInput(input);
  const hosts = allowedHosts(url);
  const origin = new URL(url).origin;
  const get = (u, extraHeaders = {}) => request(u, { headers: extraHeaders, hosts });
  // The page evidence both modes share.
  const pageEvidence = async (fields, page, info, variants) => ({
    input: url,
    fetchedAt: new Date().toISOString(),
    ...fields,
    page: pageObject(page, info),
    redirects: { variants, finals: finalsOf(variants) },
    canonicalTarget: await canonicalCheck(info, page, hosts),
    hreflangReturn: await hreflangReturn(info, page, hosts),
  });

  if (pageMode) {
    const page = await get(url);
    const info = page.ok ? analyzeHtml(page.text, page.finalUrl, hosts) : null;
    return finish(await pageEvidence({ mode: "page" }, page, info, [chainFrom(url, page)]), page, out);
  }

  const [page, robotsRes, llms, otherVariants] = await Promise.all([
    get(url),
    get(`${origin}/robots.txt`),
    get(`${origin}/llms.txt`),
    Promise.all(hostVariants(url).filter((v) => v !== url).map((v) => redirectChain(v, hosts))),
  ]);
  const info = page.ok ? analyzeHtml(page.text, page.finalUrl, hosts) : null;
  const variants = [chainFrom(url, page), ...otherVariants];
  // The http variant of the input host is one of the chains just walked.
  const httpChain = variants.find((v) => v.start === url.replace(/^https:/, "http:"));
  const httpToHttps = { status: httpChain.final?.status ?? 0, finalUrl: httpChain.final?.url, ...why(httpChain) };

  const robots = robotsRes.ok ? parseRobots(robotsRes.text) : null;
  const sitemapUrls = robots?.sitemaps?.length
    ? robots.sitemaps
    : [`${origin}/sitemap.xml`, `${origin}/sitemap_index.xml`];
  const sitemaps = [];
  const describeSitemap = (s, r) => {
    if (!r.status) return { url: s, status: 0, ...why(r) };
    const locs = [...(r.text ?? "").matchAll(LOC_RE)].map((m) => m[1]);
    const onHost = locs.filter((l) => isAllowed(l, hosts));
    return {
      url: s,
      status: r.status,
      isIndex: /<sitemapindex\b/i.test(r.text ?? ""),
      valid: r.ok && /<(urlset|sitemapindex)\b/i.test(r.text ?? ""),
      urlCount: (r.text?.match(/<loc>/gi) ?? []).length,
      hasLastmod: /<lastmod>/i.test(r.text ?? ""),
      hasXhtmlLink: /xhtml:link/i.test(r.text ?? ""),
      sampleUrls: onHost.slice(0, 8),
      sampleOffHost: locs.length - onHost.length,
    };
  };
  for (const s of sitemapUrls.slice(0, 3)) {
    const entry = describeSitemap(s, await get(s));
    sitemaps.push(entry);
    // Follow a sitemap index one level down so urlCount reflects real pages.
    if (entry.isIndex) {
      for (const child of entry.sampleUrls.slice(0, 3)) {
        sitemaps.push(describeSitemap(child, await get(child)));
      }
    }
  }

  // Bot-UA probes show WAF-level blocking and cloaking that robots.txt hides.
  // The AuditAI UA probe tells whether the engine report can be trusted at
  // all — a 403/429/challenge page here means a D/F grade is a block, not a verdict.
  // Heuristic: real bots are also IP-verified, so a spoofed UA can be treated
  // differently from the genuine crawler — report as indication, not proof.
  const BOT_UAS = {
    "OAI-SearchBot": "OAI-SearchBot/1.0; +https://openai.com/searchbot",
    GPTBot: "Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko; compatible; GPTBot/1.2; +https://openai.com/gptbot)",
    PerplexityBot: "Mozilla/5.0 (compatible; PerplexityBot/1.0; +https://perplexity.ai/perplexitybot)",
    Googlebot: "Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)",
    AuditAI: "Mozilla/5.0 (compatible; AuditAI/1.0; +https://auditai.cc/bot)",
  };
  const uaResults = await Promise.all(
    Object.entries(BOT_UAS).map(async ([name, ua]) => [name, await get(url, { "user-agent": ua })]),
  );
  const looksChallenged = (r) =>
    r.status === 403 || r.status === 429 || r.status === 503 ||
    /cf-chl|challenge-platform|Just a moment|Attention Required/i.test(r.text ?? "");
  const browserTextChars = page.ok ? textLen(page.text) : 0;
  const uaDifferential = Object.fromEntries(
    uaResults.map(([name, r]) => {
      const chars = textLen(r.text);
      return [name, {
        status: r.status,
        ...why(r),
        blocked: looksChallenged(r),
        title: pick(`<title[^>]*>([^<]*)</title>`, r.text ?? ""),
        textChars: chars,
        textRatioVsBrowser: browserTextChars ? Number((chars / browserTextChars).toFixed(2)) : null,
        noindex: /<meta[^>]+name=["']robots["'][^>]+noindex/i.test(r.text ?? "") ||
          /noindex/i.test(r.headers?.["x-robots-tag"] ?? ""),
      }];
    }),
  );
  const botProbe = uaResults.find(([n]) => n === "OAI-SearchBot")[1];
  const engineProbe = uaResults.find(([n]) => n === "AuditAI")[1];

  // Soft-404: a random path must not answer 200. Links are counted only on a real 404/410 page —
  // a 403/5xx is a WAF or outage page that says nothing about the site's 404 template.
  const s404 = await get(`${origin}/seo-geo-probe-${Math.random().toString(36).slice(2, 10)}`);
  const soft404Path = "/seo-geo-probe-<random>";
  let soft404;
  if (!s404.status) soft404 = { path: soft404Path, status: 0, ...why(s404), unread: true };
  else if (s404.status === 200) soft404 = { path: soft404Path, status: 200, isSoft404: true };
  else if (s404.status === 404 || s404.status === 410) {
    const back = extractLinks(s404.text, s404.finalUrl, hosts).links;
    soft404 = {
      path: soft404Path,
      status: s404.status,
      isSoft404: false,
      internalLinks: back.length,
      linksHome: back.some((l) => new URL(l.href).pathname === "/"),
    };
  } else soft404 = { path: soft404Path, status: s404.status, isSoft404: false, linksUnknown: true };

  // llms.txt hygiene: robots must not disallow it; sampled links must resolve.
  const llmsLinks = llms.ok
    ? [...llms.text.matchAll(/\((https?:\/\/[^)\s]+)\)|^(https?:\/\/\S+)$/gim)]
        .map((m) => m[1] ?? m[2]).filter(Boolean).slice(0, 5)
    : [];
  const llmsLinkStatus = await Promise.all(
    llmsLinks.map(async (l) => {
      const r = await request(l, { method: "HEAD", hosts });
      return { url: l, status: r.status, ...why(r) };
    }),
  );
  const llmsDisallowed = robots
    ? robots.groups.some((g) =>
        (g.agents.includes("*") || RETRIEVAL_BOTS.some((b) => g.agents.includes(b.toLowerCase()))) &&
        g.rules.some((r) => r.type === "disallow" && r.path && "/llms.txt".startsWith(r.path.replace(/\*$/, ""))))
    : false;

  // Markdown for agents (Cloudflare / Vercel style content negotiation).
  const mdNeg = await get(url, { accept: "text/markdown" });
  const mdPath = new URL(url).pathname === "/" ? "/index.md" : `${new URL(url).pathname.replace(/\/$/, "")}.md`;
  const mdMirror = await get(`${origin}${mdPath}`);
  const markdownForAgents = {
    negotiation: {
      status: mdNeg.status,
      ...why(mdNeg),
      contentType: mdNeg.headers?.["content-type"] ?? null,
      servesMarkdown: /text\/markdown/i.test(mdNeg.headers?.["content-type"] ?? ""),
      vary: mdNeg.headers?.["vary"] ?? null,
      varyAcceptMissing: /text\/markdown/i.test(mdNeg.headers?.["content-type"] ?? "") &&
        !/\baccept\b/i.test(mdNeg.headers?.["vary"] ?? ""),
    },
    alternateLink: page.ok && /<link[^>]+type=["']text\/markdown["']/i.test(page.text),
    mirror: {
      path: mdPath,
      status: mdMirror.status,
      ...why(mdMirror),
      isMarkdown: /text\/markdown|text\/plain/i.test(mdMirror.headers?.["content-type"] ?? ""),
    },
  };

  const wellKnown = {};
  for (const p of ["/.well-known/ai-catalog.json", "/.well-known/agent-card.json", "/openapi.json", "/agents.json", "/pricing.md"]) {
    const r = await get(`${origin}${p}`);
    wellKnown[p] = r.status ? r.status : { status: 0, ...why(r) };
  }

  let robotsOut;
  if (robots) {
    robotsOut = {
      status: robotsRes.status,
      sitemapsDeclared: robots.sitemaps,
      contentSignal: robots.contentSignal,
      retrieval: Object.fromEntries(RETRIEVAL_BOTS.map((b) => [b, botVerdict(robots, b)])),
      training: Object.fromEntries(TRAINING_BOTS.map((b) => [b, botVerdict(robots, b)])),
      optOut: Object.fromEntries(OPT_OUT_TOKENS.map((b) => [b, botVerdict(robots, b)])),
      search: Object.fromEntries(SEARCH_BOTS.map((b) => [b, botVerdict(robots, b)])),
      raw: robotsRes.text.slice(0, 3000),
    };
  } else if (!robotsRes.status) robotsOut = { status: 0, ...why(robotsRes), unread: true };
  else robotsOut = { status: robotsRes.status, missing: true };

  let llmsOut;
  if (llms.ok) {
    llmsOut = {
      status: llms.status,
      chars: llms.text.length,
      head: llms.text.slice(0, 500),
      disallowedInRobots: llmsDisallowed,
      sampledLinks: llmsLinkStatus,
    };
  } else if (!llms.status) llmsOut = { status: 0, ...why(llms), unread: true, disallowedInRobots: llmsDisallowed };
  else llmsOut = { status: llms.status, missing: true, disallowedInRobots: llmsDisallowed };

  const result = {
    ...(await pageEvidence({ mode: "full" }, page, info, variants)),
    httpToHttps,
    robots: robotsOut,
    sitemaps,
    llmsTxt: llmsOut,
    wafProbeAsRetrievalBot: { status: botProbe.status, ...why(botProbe), blocked: looksChallenged(botProbe) },
    wafProbeAsAuditAiBot: {
      status: engineProbe.status,
      ...why(engineProbe),
      blocked: looksChallenged(engineProbe),
      textChars: textLen(engineProbe.text),
    },
    uaDifferential,
    soft404,
    markdownForAgents,
    wellKnown,
  };
  return finish(result, page, out);
}

function finish(result, page, out) {
  if (out) {
    writeFileSync(out, JSON.stringify(result, null, 2));
    if (page.ok) {
      const base = out.replace(/\.json$/i, "");
      writeFileSync(`${base}.html`, page.text);
      writeFileSync(`${base}.txt`, visibleText(page.text));
    }
  }
  return result;
}

async function main() {
  const args = process.argv.slice(2);
  const pageMode = args.includes("--page");
  const [input, out] = args.filter((a) => !a.startsWith("--"));
  if (!input) {
    console.error("usage: fetch-site.mjs <url> [out.json] [--page]");
    process.exit(2);
  }
  const result = await run(input, { page: pageMode, out: out ?? null });
  const json = JSON.stringify(result, null, 2);
  if (out) console.log(`written ${out} (${json.length} bytes)`);
  else console.log(json);
}

if (process.argv[1] && import.meta.url === pathToFileURL(realpathSync(process.argv[1])).href) {
  main().catch((e) => {
    console.error(e);
    process.exit(1);
  });
}
