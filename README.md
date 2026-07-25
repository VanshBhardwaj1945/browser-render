# browser-render

An SSRF-hardened, headless-Chromium rendering service on AWS. A URL goes in; clean,
JS-rendered text and HTML come out.

Built to fetch JavaScript-rendered pages that a plain HTTP fetch can't — the last-resort
enrichment fallback for a job tracker whose Cloudflare Worker *physically cannot run a
browser*. A Worker can't; AWS Lambda can.

## Architecture

```mermaid
flowchart LR
  caller["caller<br/>(job tracker)"] -- "POST {url}<br/>x-render-secret" --> furl["Lambda Function URL<br/>(public HTTPS)"]
  furl --> fn["Lambda: render-service<br/>Node 22 · @sparticuz/chromium"]
  fn -- "SSRF guard + reputation check" --> render["headless Chromium<br/>renders JS page"]
  render --> out["{ url, title, text, html }"]
  fn -. "cold start: load list" .-> s3[("S3<br/>malware-domains.json")]
  cron["EventBridge cron<br/>(every 6h)"] --> refresh["Lambda: blocklist-refresh"]
  refresh -- "writes list" --> s3
  gha["GitHub Actions"] -- "OIDC, no stored keys" --> role["deploy role<br/>UpdateFunctionCode only"]
  role --> fn
```

- **Compute:** AWS Lambda + `@sparticuz/chromium` (zip + layer). Scales to zero; free-tier.
- **Invocation:** direct HTTPS via a Lambda Function URL, authenticated by a shared-secret header.
- **No VPC by design:** Lambda's default networking is egress-only, so a VPC would force a
  ~$32/mo NAT Gateway for no security gain here.
- **Everything is Terraform.** State is local; CI deploys code only, keylessly.

## Security

A URL-fetcher is a textbook SSRF target — fetching an attacker-supplied URL is the whole
product — so the service is built defensively.

**SSRF guard (fail-closed).**
- Scheme allowlist (`http`/`https` only — no `file:`, `gopher:`, …).
- Real CIDR matching via Node's `net.BlockList` (IPv4, IPv6, and IPv4-mapped) for private,
  loopback, link-local, CGNAT ranges and the cloud metadata address `169.254.169.254`.
- **DNS-resolution guard:** the hostname is *resolved* and every returned IP is validated —
  so `evil.com` that resolves to a private address is blocked (closes DNS rebinding).
- **In-browser request interception:** every navigation, redirect, and sub-resource the
  browser fetches is re-validated, closing redirect-to-private and sub-resource SSRF.

**Reputation blocklist (fail-open).** A scheduled Lambda pulls a known-malware-domain feed
(abuse.ch URLhaus) into S3; the renderer loads it into memory on cold start and refuses to
render listed hosts. Distinct from the SSRF guard — an abuse filter must never take the
service down, so it fails *open* while the SSRF guard fails *closed*.

**Least privilege.** The renderer's execution role can write its own logs and read one S3
object — nothing else. A fully compromised renderer yields no useful AWS credentials.

**Keyless CI.** GitHub Actions federates into AWS via OIDC (no static keys in the repo); the
deploy role is scoped to this repo's `main` branch and can only update this one function.

**Cost / abuse guard.** Reserved concurrency caps parallel browsers; response size and
navigation timeouts are bounded.

## Layout

| Path | What |
|------|------|
| `terraform/` | All infrastructure — Lambda, layer, Function URL, IAM roles, OIDC provider, S3, EventBridge, logs |
| `src/index.mjs` | The request handler: auth → SSRF guard → reputation check → render → JSON |
| `src/blocklist-refresh.mjs` | Scheduled fetcher: malware-domain feed → S3 |
| `terraform/reputation.tf` | The cron Lambda, its role, and the EventBridge schedule |
| `scripts/fetch-layer.sh` | Downloads the prebuilt Chromium Lambda layer |
| `scripts/build.sh` | Bundles the functions into `dist/*.zip` |
| `.github/workflows/deploy.yml` | Keyless OIDC deploy on push to `main` |

## Deploy

```bash
./scripts/fetch-layer.sh          # get the chromium layer
./scripts/build.sh                # bundle the functions
cd terraform
terraform init
terraform plan -out=tfplan        # review
terraform apply tfplan            # create/update
```

`terraform/terraform.tfvars` (git-ignored) supplies the shared secret:

```hcl
render_secret = "…"               # openssl rand -hex 32
```

## Usage

```bash
curl -X POST "$FUNCTION_URL" \
  -H "content-type: application/json" \
  -H "x-render-secret: $SECRET" \
  -d '{"url":"https://example.com"}'
# → { "url", "title", "text", "html" }
```

Responses: `401` (bad/missing secret), `403` (`private address blocked` /
`resolves to a private address` / `host on threat blocklist`), `200` (rendered), `502`
(render failed).

## Notes & limits

- Headless Chromium from a datacenter IP does **not** defeat enterprise bot management
  (Cloudflare / Akamai challenge pages). It renders genuinely JS-rendered pages that aren't
  aggressively bot-walled.
- Phase-2 ideas: SQS async path, per-key auth + rate limits, IP-reputation feeds, version-pinned layer.

## License

MIT
