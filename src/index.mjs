// render-service: URL in -> headless-chromium-rendered text/html out.
// ESM throughout — puppeteer-core v25+ and @sparticuz/chromium v149+ are ESM-only.
import puppeteer from "puppeteer-core";
import net from "node:net";
import dns from "node:dns/promises";
import { S3Client, GetObjectCommand } from "@aws-sdk/client-s3"; // provided by the lambda runtime

// chromium lives in the LAYER at /opt; bare-name ESM resolution only searches
// /var/task/node_modules, so import it by absolute path. cached per warm container.
let chromiumPromise;
const loadChromium = () =>
  (chromiumPromise ??= import("/opt/nodejs/node_modules/@sparticuz/chromium/build/index.js").then(
    (m) => m.default ?? m
  ));

const SECRET = process.env.RENDER_SECRET;
const NAV_TIMEOUT_MS = 20_000;
const MAX_HTML_BYTES = 1_500_000; // response size cap

// --- SSRF guard (Day-3). a URL-fetcher is a textbook SSRF target: the whole
// product is "fetch an attacker-supplied URL", so the input is hostile by design.
// net.BlockList gives real CIDR matching (incl. IPv4-mapped IPv6) — far better
// than a regex on the hostname string, which never sees the resolved IP.
const BLOCKED = new net.BlockList();
// IPv4: loopback, RFC1918 private, link-local (169.254.169.254 = cloud metadata),
// CGNAT, and 0.0.0.0/8
BLOCKED.addSubnet("0.0.0.0", 8, "ipv4");
BLOCKED.addSubnet("10.0.0.0", 8, "ipv4");
BLOCKED.addSubnet("100.64.0.0", 10, "ipv4"); // carrier-grade NAT
BLOCKED.addSubnet("127.0.0.0", 8, "ipv4"); // loopback
BLOCKED.addSubnet("169.254.0.0", 16, "ipv4"); // link-local + IMDS
BLOCKED.addSubnet("172.16.0.0", 12, "ipv4"); // 172.16–31 private
BLOCKED.addSubnet("192.168.0.0", 16, "ipv4"); // private
// IPv6: loopback, unspecified, unique-local (fc00::/7), link-local (fe80::/10)
BLOCKED.addAddress("::1", "ipv6");
BLOCKED.addAddress("::", "ipv6");
BLOCKED.addSubnet("fc00::", 7, "ipv6");
BLOCKED.addSubnet("fe80::", 10, "ipv6");

// a single IP → blocked? unparseable counts as blocked (fail closed).
function ipBlocked(ip) {
  const type = net.isIPv6(ip) ? "ipv6" : net.isIPv4(ip) ? "ipv4" : null;
  if (!type) return true;
  return BLOCKED.check(ip, type);
}

// Resolve a hostname and reject if ANY resolved IP is blocked — this is what
// closes the DNS gap: evil.com that resolves to 169.254.169.254 is now caught.
// cache is per-invocation (passed in) so warm containers don't reuse stale/poisoned answers.
async function hostReject(hostname, cache) {
  const h = hostname.toLowerCase();
  if (h === "localhost" || h.endsWith(".internal") || h.endsWith(".local"))
    return "host not allowed";
  if (net.isIP(hostname)) // already a literal IP — check directly, no DNS
    return ipBlocked(hostname) ? "private address blocked" : null;
  if (cache.has(h)) return cache.get(h);

  let reason = null;
  try {
    const addrs = await dns.lookup(hostname, { all: true });
    if (addrs.length === 0 || addrs.some((a) => ipBlocked(a.address)))
      reason = "resolves to a private address";
  } catch {
    reason = "dns resolution failed";
  }
  cache.set(h, reason);
  return reason;
}

async function ssrfReject(url, cache) {
  if (!["http:", "https:"].includes(url.protocol)) return "scheme not allowed";
  return hostReject(url.hostname, cache);
}

// --- reputation blocklist (known-malware domains). Loaded ONCE per warm container
// from S3 (written on a schedule by blocklist-refresh). This is an ABUSE filter,
// distinct from the SSRF guard above, so it FAILS OPEN: if the list can't load we
// lose reputation filtering but keep SSRF protection — a feed must never take the
// service down. Different threat model => different failure policy.
const s3 = new S3Client({});
let badDomainsPromise;
const loadBadDomains = () =>
  (badDomainsPromise ??= (async () => {
    if (!process.env.BLOCKLIST_BUCKET) return new Set();
    try {
      const obj = await s3.send(
        new GetObjectCommand({
          Bucket: process.env.BLOCKLIST_BUCKET,
          Key: process.env.BLOCKLIST_KEY,
        })
      );
      return new Set(JSON.parse(await obj.Body.transformToString()));
    } catch {
      return new Set(); // fail open
    }
  })());

// hostname or any parent domain on the list? (a.b.evil.com matches evil.com)
function domainListed(hostname, badSet) {
  if (badSet.size === 0) return false;
  const labels = hostname.toLowerCase().split(".");
  for (let i = 0; i < labels.length - 1; i++) {
    if (badSet.has(labels.slice(i).join("."))) return true;
  }
  return false;
}

const resp = (statusCode, body) => ({
  statusCode,
  headers: { "content-type": "application/json" },
  body: JSON.stringify(body),
});

export const handler = async (event) => {
  // internal-phase auth: shared secret header
  if (!SECRET || event.headers?.["x-render-secret"] !== SECRET)
    return resp(401, { error: "unauthorized" });

  let url;
  try {
    // function URLs base64-encode bodies with non-text content-types
    const raw = event.isBase64Encoded
      ? Buffer.from(event.body ?? "", "base64").toString("utf8")
      : event.body ?? "{}";
    url = new URL(JSON.parse(raw).url);
  } catch {
    return resp(400, { error: 'body must be JSON: { "url": "https://..." }' });
  }

  // per-invocation DNS cache shared by the pre-flight check and the request interceptor
  const dnsCache = new Map();

  // pre-flight: reject obvious/static cases before paying for a browser cold start
  const rejected = await ssrfReject(url, dnsCache);
  if (rejected) return resp(403, { error: rejected });

  // reputation check (abuse filter, fail-open)
  const badDomains = await loadBadDomains();
  if (domainListed(url.hostname, badDomains))
    return resp(403, { error: "host on threat blocklist" });

  const chromium = await loadChromium();
  const browser = await puppeteer.launch({
    args: chromium.args, // sparticuz's sandbox-friendly flags for lambda
    executablePath: await chromium.executablePath(),
    headless: chromium.headless,
  });
  try {
    const page = await browser.newPage();
    await page.setUserAgent(
      "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36"
    );

    // re-validate EVERY request the browser makes — this closes redirect-based
    // SSRF (a 302 to a private host after the pre-flight passed) and sub-resource
    // fetches. data:/blob:/about: are inline/local, not network SSRF vectors.
    await page.setRequestInterception(true);
    page.on("request", async (req) => {
      try {
        const u = new URL(req.url());
        if (u.protocol === "http:" || u.protocol === "https:") {
          const reason = await hostReject(u.hostname, dnsCache);
          if (reason || domainListed(u.hostname, badDomains)) return req.abort("addressunreachable");
          return req.continue();
        }
        if (["data:", "blob:", "about:"].includes(u.protocol)) return req.continue();
        return req.abort("blockedbyclient"); // file:, ftp:, gopher:, ...
      } catch {
        return req.abort("failed");
      }
    });

    await page.goto(url.href, { waitUntil: "networkidle2", timeout: NAV_TIMEOUT_MS });
    const text = await page.evaluate(() => document.body?.innerText ?? "");
    const html = (await page.content()).slice(0, MAX_HTML_BYTES);
    return resp(200, { url: url.href, title: await page.title(), text, html });
  } catch (err) {
    return resp(502, { error: `render failed: ${err.message}` });
  } finally {
    await browser.close();
  }
};
