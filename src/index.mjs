// render-service: URL in -> headless-chromium-rendered text/html out.
// ESM throughout — puppeteer-core v25+ and @sparticuz/chromium v149+ are ESM-only.
import puppeteer from "puppeteer-core";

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

// --- SSRF guard, phase 1 (literal checks). day 3 adds DNS resolve + post-resolution
// IP validation (rebinding guard). a URL-fetcher is a textbook SSRF target.
function ssrfReject(url) {
  if (!["http:", "https:"].includes(url.protocol)) return "scheme not allowed";
  const host = url.hostname;
  if (host === "localhost" || host.endsWith(".internal") || host.endsWith(".local"))
    return "host not allowed";
  // literal private/link-local/metadata IPs (169.254.169.254 = IMDS credential theft)
  if (/^(127\.|10\.|192\.168\.|169\.254\.|0\.|172\.(1[6-9]|2\d|3[01])\.)/.test(host))
    return "private address blocked";
  if (host === "::1" || host.startsWith("fd") || host.startsWith("fe80")) return "private address blocked";
  return null;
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
  const rejected = ssrfReject(url);
  if (rejected) return resp(403, { error: rejected });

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
