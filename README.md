# browser-render

An SSRF-hardened, headless-Chromium rendering service on AWS. A URL goes in; clean,
JS-rendered text and HTML come out. Built to fetch JavaScript-rendered, bot-blocked pages
(job postings on JS-rendered boards like Indeed and LinkedIn) that a plain HTTP fetch or a Cloudflare Worker
cannot — a Worker physically cannot run a browser; AWS Lambda can.

## Architecture

```
caller ──POST { url } + x-render-secret──►  Lambda Function URL (public HTTPS)
                                                  │
                                                  ▼
                                        Lambda "render-service"
                                        ├─ handler (Node 22, ESM)
                                        ├─ @sparticuz/chromium  (layer, mounted at /opt)
                                        ├─ runs as a logs-only IAM execution role
                                        └─ logs → CloudWatch (14-day retention)

GitHub Actions ──OIDC, no stored keys──►  deploy role ──only──► lambda:UpdateFunctionCode
```

- **Compute:** AWS Lambda + `@sparticuz/chromium` (zip + layer). Scales to zero; sits in the free tier.
- **Invocation:** direct HTTPS via a Lambda Function URL, authenticated by a shared-secret header.
- **No VPC by design:** Lambda's default networking is egress-only, so a VPC would force a
  ~$32/mo NAT Gateway for no security gain here.
- **Everything is Terraform.** State is local; CI deploys code only.

## Security

A URL-fetcher is a textbook SSRF target, so the service is built defensively:

- **SSRF guard** — scheme allowlist (http/https), and blocks private / link-local / loopback
  and the cloud metadata address `169.254.169.254` (IMDS credential-theft vector).
- **Least-privilege execution role** — the running function can write its own logs and nothing
  else. A fully compromised renderer yields no useful AWS credentials.
- **Keyless CI** — GitHub Actions federates into AWS via OIDC (no static keys in the repo);
  the deploy role is scoped to this repo's `main` branch and can only update this one function.
- **Cost / abuse guard** — reserved concurrency caps parallel browsers; response size and
  navigation timeouts are bounded.

> Current SSRF guard validates literal addresses only. DNS-rebinding protection (resolve →
> validate resolved IP → pin) and redirect re-validation are the next hardening step.

## Layout

| Path | What |
|------|------|
| `terraform/` | All infrastructure — Lambda, layer, Function URL, IAM roles, OIDC provider, S3 layer staging, logs |
| `src/index.mjs` | The request handler: auth → SSRF guard → render → JSON |
| `scripts/fetch-layer.sh` | Downloads the prebuilt Chromium Lambda layer |
| `scripts/build.sh` | Bundles the function into `dist/function.zip` |
| `.github/workflows/deploy.yml` | Keyless OIDC deploy on push to `main` |

## Deploy

```bash
./scripts/fetch-layer.sh          # get the chromium layer
./scripts/build.sh                # bundle the function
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

## License

MIT
