#!/usr/bin/env node
// Opt-in PageSpeed Insights API v5 caller for /seo-geo-audit (`--psi-api`).
// Usage: node .claude/skills/seo-geo-audit/pagespeed-api.mjs <primary-url> <out-dir> <url>...
// Keyless, strategy MOBILE, category PERFORMANCE, sequential, at most 4 calls and 5 minutes.
// Talks only to the fixed v5 endpoint, never follows a redirect, submits only URLs on the audit's
// agreed host, and saves each raw response to <out-dir> for owner-data.mjs to read.

import fs from "node:fs";
import path from "node:path";
import { pathToFileURL } from "node:url";
import { allowedHosts, normalizeInput } from "./fetch-site.mjs";

const PSI_ENDPOINT = "https://pagespeedonline.googleapis.com/pagespeedonline/v5/runPagespeed";
const PSI_PATH = "/pagespeedonline/v5/runPagespeed";
const PSI_MAX_CALLS = 4;
const PSI_TOTAL_MS = 300000;
const PSI_CALL_MS = 90000;

const slug = (url) =>
  url
    .replace(/^https?:\/\//, "")
    .replace(/[^a-z0-9]+/gi, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, 80) || "root";

// The test override is accepted only for a loopback http base, so it can never redirect the
// run's URLs to another service.
function endpointFor(base) {
  if (!base) return { endpoint: PSI_ENDPOINT };
  let b;
  try {
    b = new URL(base);
  } catch {
    return { refused: "PSI_API_BASE must be a loopback http base" };
  }
  if (b.protocol !== "http:" || b.hostname !== "127.0.0.1") return { refused: "PSI_API_BASE must be a loopback http base" };
  return { endpoint: `${b.origin}${b.pathname.replace(/\/+$/, "")}${PSI_PATH}` };
}

export async function runPsi(
  primary,
  urls,
  { outDir, base = process.env.PSI_API_BASE, maxCalls = PSI_MAX_CALLS, totalMs = PSI_TOTAL_MS, callMs = PSI_CALL_MS } = {},
) {
  const { endpoint, refused } = endpointFor(base);
  if (refused) return { refused, calls: 0, results: [] };
  const hosts = allowedHosts(normalizeInput(primary));
  const started = Date.now();
  const results = [];
  let calls = 0;
  fs.mkdirSync(outDir, { recursive: true });
  for (const raw of urls) {
    let url;
    try {
      url = new URL(normalizeInput(raw)).href;
    } catch {
      results.push({ url: raw, skipped: "niepoprawny adres" });
      continue;
    }
    if (!hosts.has(new URL(url).host)) {
      results.push({ url, skipped: "poza uzgodnionym hostem" });
      continue;
    }
    const remaining = totalMs - (Date.now() - started);
    if (calls >= maxCalls || remaining <= 0) {
      results.push({ url, skipped: "budżet" });
      continue;
    }
    calls++;
    const query = new URLSearchParams({ url, strategy: "MOBILE", category: "PERFORMANCE" });
    try {
      const res = await fetch(`${endpoint}?${query}`, {
        redirect: "manual",
        signal: AbortSignal.timeout(Math.min(callMs, remaining)),
      });
      if (res.status === 200) {
        const file = path.join(outDir, `psi-${calls}-${slug(url)}.json`);
        fs.writeFileSync(file, await res.text());
        results.push({ url, file });
        continue;
      }
      await res.body?.cancel();
      if (res.status === 429 || res.status === 403) results.push({ url, unknown: "limit" });
      else if (res.status >= 300 && res.status < 400) results.push({ url, unknown: "redirect" });
      else results.push({ url, unknown: String(res.status) });
    } catch (e) {
      const timeout = e?.name === "TimeoutError" || e?.name === "AbortError";
      results.push({ url, unknown: timeout ? "timeout" : String(e?.cause?.code ?? e?.message) });
    }
  }
  return { calls, results };
}

async function main() {
  const [primary, outDir, ...urls] = process.argv.slice(2);
  if (!primary || !outDir || !urls.length) {
    console.error("usage: pagespeed-api.mjs <primary-url> <out-dir> <url>...");
    process.exit(2);
  }
  const r = await runPsi(primary, urls, { outDir });
  if (r.refused) {
    console.error(`pagespeed-api: ${r.refused}`);
    process.exit(2);
  }
  for (const x of r.results) {
    console.log(`${x.url} — ${x.file ? `zapisano ${x.file}` : x.skipped ? `pominięto: ${x.skipped}` : `nieznane: ${x.unknown}`}`);
  }
  console.log(`wrote ${r.results.filter((x) => x.file).length} files`);
}

if (process.argv[1] && import.meta.url === pathToFileURL(fs.realpathSync(process.argv[1])).href) {
  main().catch((e) => {
    console.error(e);
    process.exit(1);
  });
}
